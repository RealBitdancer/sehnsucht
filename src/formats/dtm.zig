//
// Copyright (c) 2026 Bitdancer (github.com/RealBitdancer).
// SPDX-License-Identifier: MIT
//

const std = @import("std");
const fmt = @import("../format.zig");
const view = @import("../view.zig");
const cp437 = @import("../cp437.zig");
const protrack = @import("../protrack.zig");

pub const format_name = "DTM";
pub const invalid_file = fmt.invalidFile(error.InvalidDtm, "DeFy Adlib Tracker");
pub const extensions = &.{".dtm"};
pub const visualizer_name = protrack.visualizer_name;
pub const view_caps = view.ViewCaps.forSource(Source);
pub const format = fmt.Format.init(@This());

const channel_count = protrack.channel_count;
const rows = protrack.rows_per_pattern;
const signature = "DeFy DTM ";
const id_len = 12;
const supported_version = 0x10;
const text_len = 20;
const description_lines = 16;
const max_line_len = 80;
const max_instruments = 128;
const max_name_len = 12;
const order_capacity = 100;
const order_end = 0x80;
const order_loop_start = 0xff;
const event_len = 2;
const pattern_len = rows * channel_count * event_len;
const run_marker = 0xd0;
const instrument_marker = 0x80;

const notes = view.standard_fnum_notes;
const Registers = protrack.CarrierFirstPatch;

const Header = extern struct {
    id: [id_len]u8,
    version: u8,
    title: [text_len]u8,
    author: [text_len]u8,
    pattern_count: u8,
    last_instrument: u8,

    fn instrumentCount(self: *const Header) u16 {
        return @as(u16, self.last_instrument) + 1;
    }

    fn validate(self: *const Header) error{InvalidDtm}!void {
        const count = self.instrumentCount();
        if (self.version != supported_version or self.pattern_count == 0) return error.InvalidDtm;
        if (count < channel_count or count > max_instruments) return error.InvalidDtm;
    }
};

const Command = enum(u4) {
    pattern_break = 0x0,
    slide_up = 0x1,
    slide_down = 0x2,
    carrier_volume = 0xa,
    modulator_volume = 0xb,
    volume = 0xc,
    panning = 0xe,
    speed = 0xf,
    _,

    fn describe(self: Command, param: u16) []const u8 {
        return switch (self) {
            .pattern_break => if (param == 1) "pattern break" else "",
            .slide_up => "pitch up",
            .slide_down => "pitch down",
            .carrier_volume => "carrier volume",
            .modulator_volume => "modulator volume",
            .volume => "volume",
            .panning => "panning",
            .speed => "speed",
            _ => "",
        };
    }
};

const Cell = struct {
    note: u8 = 0,
    instrument: u8 = 0,
    command: Command = .pattern_break,
    param: u4 = 0,

    fn decode(event: [event_len]u8, instruments: u16) Cell {
        if (event[0] == instrument_marker) {
            return .{ .instrument = if (event[1] < instruments) event[1] + 1 else 0 };
        }
        return .{
            .note = switch (event[0]) {
                0, protrack.key_off => event[0],
                else => event[0] +% 1,
            },
            .command = @fromBackingInt(@as(u4, @truncate(event[1] >> 4))),
            .param = @truncate(event[1]),
        };
    }

    fn effect(self: Cell) protrack.Effect {
        const level = protrack.max_level - @as(u8, self.param);
        return switch (self.command) {
            .pattern_break => if (self.param == 1) .{ .pattern_break = 0 } else .none,
            .slide_up => .{ .counted_slide = .{ .up = self.param } },
            .slide_down => .{ .counted_slide = .{ .down = self.param } },
            .carrier_volume, .volume => .{ .carrier_volume = level },
            .modulator_volume => .{ .modulator_volume = level },
            .speed => if (self.param != 0) .{ .speed = self.param } else .none,
            .panning, _ => .none,
        };
    }

    pub fn display(self: Cell) view.Cell {
        var out: view.Cell = .{ .note = protrack.noteView(self.note) };
        if (self.instrument != 0) out.instrument = self.instrument;
        if (self.command != .pattern_break or self.param != 0) {
            out.effects[0] = .{ .cmd = std.fmt.digitToChar(@backingInt(self.command), .upper), .param = self.param };
        }
        return out;
    }
};

fn unpack(r: *std.Io.Reader, out: *[pattern_len]u8) error{InvalidDtm}!void {
    const len = r.takeInt(u16, .little) catch return error.InvalidDtm;
    var input: std.Io.Reader = .fixed(r.take(len) catch return error.InvalidDtm);
    var filled: usize = 0;
    while (input.takeByte()) |lead| {
        var count: usize = 1;
        var value = lead;
        if (lead & 0xf0 == run_marker) {
            count = lead & 0x0f;
            value = input.takeByte() catch return error.InvalidDtm;
        }
        const run = @min(count, out.len - filled);
        @memset(out[filled..][0..run], value);
        filled += run;
    } else |_| {}
    if (filled != out.len) return error.InvalidDtm;
}

const Tracks = protrack.Tracks(Cell, rows);

fn readPatterns(gpa: std.mem.Allocator, r: *std.Io.Reader, patterns: u8, instruments: u16) error{ OutOfMemory, InvalidDtm }!Tracks {
    var tracks: Tracks = try .allocate(gpa, patterns, channel_count);
    errdefer tracks.deinit(gpa);
    var events: [pattern_len]u8 = undefined;
    for (0..patterns) |p| {
        try unpack(r, &events);
        if (p >= protrack.pattern_capacity) continue;
        for (0..channel_count) |voice| for (tracks.track(@intCast(p), voice), 0..) |*cell, row| {
            cell.* = .decode(events[(row * channel_count + voice) * event_len ..][0..event_len].*, instruments);
        };
    }
    return tracks;
}

fn readOrder(entries: *const [order_capacity]u8, patterns: u8) error{InvalidDtm}!protrack.Order {
    for (entries, 0..) |entry, i| {
        if (entry & order_end != 0) {
            const restart = if (entry == order_loop_start) 0 else entry - order_end;
            if (restart >= i) return error.InvalidDtm;
            return .init(entries[0..i], @intCast(i), restart);
        }
        if (entry >= patterns) return error.InvalidDtm;
    }
    return .init(entries, order_capacity, 0);
}

const Song = struct {
    patches: [max_instruments]protrack.Patch,
    tracks: Tracks,

    pub const config: protrack.Config = .{ .notes = notes, .default_instruments = true };

    pub fn cell(self: *const Song, pattern: u8, voice: u8, row: u16) ?protrack.Cell {
        const stored = self.tracks.cellAt(pattern, voice, row) orelse return null;
        return .{ .note = stored.note, .instrument = stored.instrument, .effect = stored.effect() };
    }

    pub fn instrument(self: *const Song, index: u8) protrack.Instrument {
        return .{ .patch = if (index < max_instruments) self.patches[index] else .{} };
    }
};

const Source = protrack.Source(Song, .{
    .format_name = format_name,
    .instrument_count = max_instruments,
    .name_len = max_name_len,
    .title_len = text_len - 1,
    .author_len = text_len - 1,
    .has_restart = true,
    .lexicon = lexicon,
});

fn lexicon(cmd: u8, param: u16) view.EffectDesc {
    const digit = std.mem.findScalar(u8, std.ascii.HexEscape.upper_charset, cmd) orelse return .{};
    const command: Command = @fromBackingInt(@as(u4, @intCast(digit)));
    return .{ .text = command.describe(param) };
}

fn skipDescription(r: *std.Io.Reader) error{InvalidDtm}!void {
    for (0..description_lines) |_| {
        const len = r.takeByte() catch return error.InvalidDtm;
        if (len > max_line_len) return error.InvalidDtm;
        _ = r.take(len) catch return error.InvalidDtm;
    }
}

pub fn load(gpa: std.mem.Allocator, data: []const u8, ctx: fmt.LoadContext) !?fmt.MusicSource {
    if (!std.mem.startsWith(u8, data, signature)) return null;
    var r: std.Io.Reader = .fixed(data);
    const header = std.mem.bytesToValue(Header, r.takeArray(@sizeOf(Header)) catch return error.InvalidDtm);
    try header.validate();
    try skipDescription(&r);
    const instruments = header.instrumentCount();
    var patches: [max_instruments]protrack.Patch = @splat(.{});
    var names: [max_instruments]cp437.Text(max_name_len) = @splat(.{});
    for (patches[0..instruments], names[0..instruments]) |*patch, *name| {
        const len = r.takeByte() catch return error.InvalidDtm;
        if (len > max_name_len) return error.InvalidDtm;
        name.* = .init(r.take(len) catch return error.InvalidDtm);
        const registers = std.mem.bytesToValue(Registers, r.takeArray(@sizeOf(Registers)) catch return error.InvalidDtm);
        patch.* = registers.patch();
    }
    const order_bytes = r.takeArray(order_capacity) catch return error.InvalidDtm;
    var tracks = try readPatterns(gpa, &r, header.pattern_count, instruments);
    errdefer tracks.deinit(gpa);
    const order = try readOrder(order_bytes, header.pattern_count);
    const self = try Source.create(gpa, .{ .patches = patches, .tracks = tracks }, order, header.pattern_count, .{
        .sample_rate = ctx.sample_rate,
        .clock = .{ .fixed = 0 },
        .speed = 2,
    }) orelse return error.InvalidDtm;
    self.instruments = instruments;
    self.title = .init(header.title[0 .. text_len - 1]);
    self.author = .init(header.author[0 .. text_len - 1]);
    self.names = names;
    return self.start(ctx.chip);
}

// --- tests -------------------------------------------------------------------

const test_registers: Registers = .{
    .character = .{ .carrier = 0x01, .modulator = 0x21 },
    .level = .{ .carrier = 0x45, .modulator = 0x8a },
    .attack_decay = .{ .carrier = 0xf3, .modulator = 0xf2 },
    .sustain_release = .{ .carrier = 0x75, .modulator = 0x74 },
    .connection = 0x06,
    .wave = .{ .carrier = 2, .modulator = 1 },
    .unused = 0,
};

fn padded(comptime len: usize, text: []const u8) [len]u8 {
    var out: [len]u8 = @splat(0);
    @memcpy(out[0..text.len], text);
    return out;
}

const TestEvent = struct { row: u8, voice: u8 = 0, bytes: [event_len]u8 };

fn testModule(buf: []u8, order: []const u8, events: []const TestEvent) []const u8 {
    var w: std.Io.Writer = .fixed(buf);
    const header: Header = .{
        .id = padded(id_len, signature),
        .version = supported_version,
        .title = padded(text_len, "Defiance"),
        .author = padded(text_len, "Tester"),
        .pattern_count = 1,
        .last_instrument = channel_count - 1,
    };
    w.writeAll(std.mem.asBytes(&header)) catch unreachable;
    w.writeAll("\x05hello") catch unreachable;
    w.splatByteAll(0, description_lines - 1) catch unreachable;
    for (0..channel_count) |i| {
        if (i == 0) w.writeAll("\x04Bass") catch unreachable else w.writeByte(0) catch unreachable;
        w.writeAll(std.mem.asBytes(&test_registers)) catch unreachable;
    }
    w.writeAll(order) catch unreachable;
    w.splatByteAll(0, order_capacity - order.len) catch unreachable;
    var pattern: [pattern_len]u8 = @splat(0);
    for (events) |e| pattern[(@as(usize, e.row) * channel_count + e.voice) * event_len ..][0..event_len].* = e.bytes;
    var packed_buf: [pattern_len * 2]u8 = undefined;
    var packed_len: usize = 0;
    var i: usize = 0;
    while (i < pattern.len) {
        var run: usize = 1;
        while (i + run < pattern.len and run < 15 and pattern[i + run] == pattern[i]) run += 1;
        if (run > 1 or pattern[i] & 0xf0 == run_marker) {
            packed_buf[packed_len..][0..2].* = .{ run_marker | @as(u8, @intCast(run)), pattern[i] };
            packed_len += 2;
        } else {
            packed_buf[packed_len] = pattern[i];
            packed_len += 1;
        }
        i += run;
    }
    w.writeInt(u16, @intCast(packed_len), .little) catch unreachable;
    w.writeAll(packed_buf[0..packed_len]) catch unreachable;
    return w.buffered();
}

test "DTM declines foreign data and rejects malformed modules" {
    const gpa = std.testing.allocator;
    const ctx: fmt.LoadContext = .{ .sample_rate = 44100, .chip = fmt.noop_chip };
    var buf: [8192]u8 = undefined;
    try std.testing.expect((try load(gpa, "Digital Tracker", ctx)) == null);
    try std.testing.expectError(error.InvalidDtm, load(gpa, "DeFy DTM \x00\x00\x00\x11", ctx));
    try std.testing.expectError(error.InvalidDtm, load(gpa, testModule(&buf, &.{ 0, 0x81 }, &.{}), ctx));
    try std.testing.expectError(error.InvalidDtm, load(gpa, testModule(&buf, &.{ 1, 0xff }, &.{}), ctx));
    const whole = testModule(&buf, &.{ 0, 0xff }, &.{});
    try std.testing.expectError(error.InvalidDtm, load(gpa, whole[0 .. whole.len - 1], ctx));
}

test "DTM plays default instruments, counted slides and real speed changes" {
    const gpa = std.testing.allocator;
    var buf: [8192]u8 = undefined;
    var rec: fmt.TestChip = .{};
    const data = testModule(&buf, &.{ 0, 0xff }, &.{
        .{ .row = 0, .bytes = .{ 48, 0x13 } },
        .{ .row = 1, .bytes = .{ 0, 0xb0 | 7 } },
        .{ .row = 2, .bytes = .{ 0, 0xf4 } },
        .{ .row = 3, .voice = 1, .bytes = .{ instrument_marker, 0 } },
    });
    const src = (try load(gpa, data, .{ .sample_rate = 44100, .chip = rec.chip() })).?;
    defer src.deinit(gpa);
    try std.testing.expectEqualStrings("Defiance", src.info().title.?);
    try std.testing.expectEqualStrings("Tester", src.info().artist.?);
    try std.testing.expectEqual(@as(u64, 2423), src.step(rec.chip()).frames);
    try std.testing.expectEqual(@as(u8, 0x6b), rec.regs[0xa0]);
    try std.testing.expectEqual(@as(u8, 0x31), rec.regs[0xb0]);
    try std.testing.expectEqual(@as(u8, 0x45), rec.regs[0x43]);
    _ = src.step(rec.chip());
    try std.testing.expectEqual(@as(u8, 0x6c), rec.regs[0xa0]);
    _ = src.step(rec.chip());
    try std.testing.expectEqual(@as(u8, 7 + 0x80), rec.regs[0x40]);
    for (0..2) |_| _ = src.step(rec.chip());
    try std.testing.expectEqual(@as(u16, 4), src.playhead().?.speed);
    const pv = src.views().pattern.?;
    try std.testing.expectEqual(@as(?u16, 1), pv.cell(pv.ctx, 0, 3, 1).instrument);
    try std.testing.expectEqual(view.Effect{ .cmd = '1', .param = 3 }, pv.cell(pv.ctx, 0, 0, 0).effects[0]);
    try std.testing.expectEqualStrings("speed", pv.effectLexicon.?(pv.ctx, 'F', 4).text);
    try std.testing.expectEqualStrings("Bass", src.views().instruments.?.get(src.views().instruments.?.ctx, 1).name);
}

test "DTM runs expand into the fixed pattern size and drop the excess" {
    var events: [pattern_len]u8 = undefined;
    const pairs: [pattern_len / 15 + 1][2]u8 = @splat(.{ run_marker | 0x0f, 0x07 });
    const runs: [pairs.len * 2]u8 = @bitCast(pairs);
    var input: std.Io.Reader = .fixed(&(std.mem.toBytes(@as(u16, runs.len)) ++ runs));
    try unpack(&input, &events);
    try std.testing.expect(std.mem.allEqual(u8, &events, 0x07));
    var short: std.Io.Reader = .fixed(&[_]u8{ 0x02, 0x00, 0xd5, 0x01 });
    try std.testing.expectError(error.InvalidDtm, unpack(&short, &events));
}
