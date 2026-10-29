//
// Copyright (c) 2026 Bitdancer (github.com/RealBitdancer).
// SPDX-License-Identifier: MIT
//

const std = @import("std");
const fmt = @import("../format.zig");
const view = @import("../view.zig");
const protrack = @import("../protrack.zig");

pub const format_name = "MTR";
pub const invalid_file = fmt.invalidFile(error.InvalidMtr, "Master Tracker");
pub const extensions = &.{".mtr"};
pub const visualizer_name = protrack.visualizer_name;
pub const view_caps = view.ViewCaps.forSource(Source);
pub const format = fmt.Format.init(@This());

const rows = protrack.rows_per_pattern;
const max_instruments = 64;
const name_len = 20;
const title_len = 20;
const header_len = 50;
const order_area = 256;
const cell_len = 4;
const used_marker = 2;
const pit_hz = 1193180;
const default_timer = 0x428f;

const Version = enum(u8) {
    one = 1,
    two = 2,

    const signatures = [_]struct { Version, []const u8 }{ .{ .one, "MTRAC " }, .{ .two, "MTRACK NC" } };

    fn detect(data: []const u8) ?Version {
        for (signatures) |entry| if (std.mem.startsWith(u8, data, entry[1])) return entry[0];
        return null;
    }

    fn fieldsAt(self: Version) usize {
        return switch (self) {
            .one => 26,
            .two => 10,
        };
    }
};

fn scanHex(comptime widths: []const u8, text: []const u8) ?[widths.len]u32 {
    var fields: [widths.len]u32 = undefined;
    var pos: usize = 0;
    for (widths, &fields) |width, *field| {
        while (pos < text.len and std.ascii.isWhitespace(text[pos])) pos += 1;
        const start = pos;
        while (pos < text.len and pos - start < width and std.ascii.isHex(text[pos])) pos += 1;
        if (pos == start) return null;
        field.* = std.fmt.parseInt(u32, text[start..pos], 16) catch unreachable;
    }
    return fields;
}

const Header = struct {
    voices: u16,
    patterns: u16,
    order_len: u16,
    instruments: u16,
    restart: u16,
    rate: u16,
    title: []const u8,
    len: usize,

    fn parse(data: []const u8, version: Version) !Header {
        if (data.len < header_len) return error.InvalidMtr;
        const text = data[version.fieldsAt()..header_len];
        const fields = text[0 .. std.mem.findScalar(u8, text, 0) orelse text.len];
        var timer: u32 = undefined;
        var header: Header = switch (version) {
            .one => one: {
                const v = scanHex(&.{ 2, 2, 2, 2, 8 }, fields) orelse return error.InvalidMtr;
                if (data.len < header_len + 3) return error.InvalidMtr;
                timer = std.mem.readInt(u16, data[header_len..][0..2], .little);
                break :one .{
                    .voices = @intCast(v[0] + 1),
                    .patterns = @intCast(v[1] + 1),
                    .order_len = @intCast(v[2] + 1),
                    .instruments = max_instruments,
                    .restart = @intCast(v[3]),
                    .rate = 0,
                    .title = data[6..][0..title_len],
                    .len = header_len + 3,
                };
            },
            .two => two: {
                const v = scanHex(&.{ 2, 2, 2, 2, 2, 2, 4, 8 }, fields) orelse return error.InvalidMtr;
                if (data.len < header_len + title_len) return error.InvalidMtr;
                timer = v[6];
                break :two .{
                    .voices = @intCast(v[0] + 1),
                    .patterns = @intCast(v[2] + 1),
                    .order_len = @intCast(v[3] + 1),
                    .instruments = @intCast(v[4]),
                    .restart = @intCast(v[5]),
                    .rate = 0,
                    .title = data[header_len..][0..title_len],
                    .len = header_len + title_len,
                };
            },
        };
        header.rate = std.math.cast(u16, pit_hz / if (timer == 0) default_timer else timer) orelse return error.InvalidMtr;
        if (header.instruments > max_instruments or header.restart >= header.order_len) return error.InvalidMtr;
        if (header.voices > protrack.channel_count) return error.TooManyChannels;
        return header;
    }
};

const Side = extern struct { character: u8, level: u8, attack_decay: u8, sustain_release: u8 };

const Registers = extern struct {
    modulator: Side,
    connection: u8,
    modulator_wave: u8,
    carrier: Side,
    unused: u8,
    carrier_wave: u8,

    fn patch(self: *const Registers) protrack.Patch {
        return .{
            .modulator = operator(self.modulator, self.modulator_wave),
            .carrier = operator(self.carrier, self.carrier_wave),
            .connection = self.connection,
        };
    }

    fn operator(side: Side, wave: u8) protrack.Operator {
        return .{
            .character = side.character,
            .level = side.level,
            .attack_decay = side.attack_decay,
            .sustain_release = side.sustain_release,
            .wave = wave,
        };
    }
};

const Instrument = extern struct {
    name: [name_len]u8,
    used: u8,
    registers: Registers,
    reserved: [31]u8,

    comptime {
        if (@sizeOf(Instrument) != 64) @compileError("Instrument must match the on-disk layout");
    }
};

const Cell = struct {
    note: u8 = 0,
    instrument: u6 = 0,
    command: u4 = 0,
    param: u8 = 0,

    fn decode(bytes: [cell_len]u8) Cell {
        const octave: i16 = @as(i8, @bitCast(bytes[0])) >> 4;
        return .{
            .note = if (bytes[0] == 0) 0 else @truncate(@as(u16, @bitCast((bytes[0] & 0x0f) + octave * 12))),
            .instrument = @truncate(bytes[1]),
            .command = @truncate(bytes[2]),
            .param = bytes[3],
        };
    }

    fn released(self: Cell) bool {
        return self.command == 0xf and self.param == 2;
    }

    fn playedNote(self: Cell) u8 {
        return if (self.released()) protrack.key_off else self.note;
    }

    fn playedInstrument(self: Cell) u8 {
        return if (self.released()) 0 else self.instrument;
    }

    fn effect(self: Cell) protrack.Effect {
        const high: u8 = @bitCast(@as(i8, @bitCast(self.param)) >> 4);
        return switch (self.command) {
            0x0 => if (self.param == 0) .none else .{ .arpeggio = .{ high, self.param & 0x0f } },
            0x1 => .{ .slide_up = self.param },
            0x2 => .{ .slide_down = self.param },
            0x3 => .{ .fine_slide_up = self.param },
            0x4 => .{ .fine_slide_down = self.param },
            0x5 => .{ .volume = if (self.param <= protrack.max_level) protrack.max_level - self.param else protrack.max_level },
            0xb => switch (self.param) {
                0 => .stop,
                1...0x1f => .{ .speed = self.param },
                0x32...0xff => .{ .tempo = self.param },
                else => .none,
            },
            0xf => if (self.param == 1) .{ .pattern_break = 0 } else .none,
            else => .none,
        };
    }

    pub fn display(self: Cell) view.Cell {
        var out: view.Cell = .{ .note = protrack.noteView(self.playedNote()) };
        if (self.playedInstrument() != 0) out.instrument = self.instrument;
        if (self.command != 0 or self.param != 0) out.effects[0] = .{ .cmd = std.fmt.digitToChar(self.command, .upper), .param = self.param };
        return out;
    }
};

fn describe(cmd: u8, param: u16) []const u8 {
    return switch (cmd) {
        '0' => "arpeggio",
        '1' => "pitch up",
        '2' => "pitch down",
        '3' => "fine pitch up",
        '4' => "fine pitch down",
        '5' => "volume",
        'B' => "speed",
        'F' => switch (param) {
            1 => "pattern break",
            2 => "note off",
            else => "",
        },
        else => "",
    };
}

const Tracks = protrack.Tracks(Cell, rows);

fn readPatterns(gpa: std.mem.Allocator, body: []const u8, patterns: u16, voices: u8) error{ OutOfMemory, InvalidMtr }!Tracks {
    if (body.len < @as(usize, patterns) * rows * voices * cell_len) return error.InvalidMtr;
    var tracks: Tracks = try .allocate(gpa, patterns, voices);
    var offset: usize = 0;
    for (0..@min(patterns, protrack.pattern_capacity)) |p| for (0..rows) |row| for (0..voices) |voice| {
        tracks.track(@intCast(p), voice)[row] = .decode(body[offset..][0..cell_len].*);
        offset += cell_len;
    };
    return tracks;
}

const Song = struct {
    patches: [max_instruments]protrack.Patch,
    tracks: Tracks,

    pub fn cell(self: *const Song, pattern: u8, voice: u8, row: u16) ?protrack.Cell {
        const stored = self.tracks.cellAt(pattern, voice, row) orelse return null;
        return .{ .note = stored.playedNote(), .instrument = stored.playedInstrument(), .effect = stored.effect() };
    }

    pub fn instrument(self: *const Song, index: u8) protrack.Instrument {
        return .{ .patch = if (index < max_instruments) self.patches[index] else .{} };
    }
};

const Source = protrack.Source(Song, .{
    .format_name = format_name,
    .instrument_count = max_instruments,
    .name_len = name_len,
    .title_len = title_len,
    .has_restart = true,
    .lexicon = lexicon,
});

fn lexicon(cmd: u8, param: u16) view.EffectDesc {
    return .{ .text = describe(cmd, param) };
}

pub fn load(gpa: std.mem.Allocator, data: []const u8, ctx: fmt.LoadContext) !?fmt.MusicSource {
    const version = Version.detect(data) orelse return null;
    const header = try Header.parse(data, version);
    const instruments_at = header.len + order_area;
    const patterns_at = instruments_at + @as(usize, header.instruments) * @sizeOf(Instrument);
    if (data.len < patterns_at) return error.InvalidMtr;
    const order: protrack.Order = .init(data[header.len..][0..header.order_len], header.order_len, @intCast(header.restart));
    const voices: u8 = @intCast(header.voices);
    var song: Song = .{ .patches = @splat(.{}), .tracks = try readPatterns(gpa, data[patterns_at..], header.patterns, voices) };
    errdefer song.tracks.deinit(gpa);
    const stored = std.mem.bytesAsSlice(Instrument, data[instruments_at..patterns_at]);
    for (song.patches[0..stored.len], stored) |*patch, *ins| {
        if (ins.used == used_marker) patch.* = ins.registers.patch();
    }
    const self = try Source.create(gpa, song, order, header.patterns, .{
        .sample_rate = ctx.sample_rate,
        .clock = .{ .fixed = header.rate },
    }) orelse return error.InvalidMtr;
    self.channels = voices;
    self.instruments = header.instruments;
    self.title = .init(header.title);
    for (self.names[0..stored.len], stored) |*name, *ins| name.* = .init(&ins.name);
    return self.start(ctx.chip);
}

// --- tests -------------------------------------------------------------------

const test_instrument: Instrument = .{
    .name = "Lead".* ++ @as([name_len - 4]u8, @splat(0)),
    .used = used_marker,
    .registers = .{
        .modulator = .{ .character = 0x21, .level = 0x8a, .attack_decay = 0xf2, .sustain_release = 0x74 },
        .connection = 0x06,
        .modulator_wave = 1,
        .carrier = .{ .character = 0x01, .level = 0x45, .attack_decay = 0xf3, .sustain_release = 0x75 },
        .unused = 0,
        .carrier_wave = 2,
    },
    .reserved = @splat(0),
};

const TestCell = struct { pattern: u8 = 0, row: u8, voice: u8 = 0, bytes: [cell_len]u8 };

fn testModuleV2(buf: []u8, voices: u8, order: []const u8, patterns: u8, cells: []const TestCell) []const u8 {
    var w: std.Io.Writer = .fixed(buf);
    var head: [header_len]u8 = @splat(' ');
    _ = std.fmt.bufPrint(&head, "MTRACK NC {x:0>2} 00 {x:0>2} {x:0>2} 01 00 0000 00000000", .{ voices - 1, patterns - 1, order.len - 1 }) catch unreachable;
    w.writeAll(&head) catch unreachable;
    w.writeAll(&("Test Song".* ++ @as([title_len - 9]u8, @splat(0)))) catch unreachable;
    w.writeAll(order) catch unreachable;
    w.splatByteAll(0, order_area - order.len) catch unreachable;
    w.writeAll(std.mem.asBytes(&test_instrument)) catch unreachable;
    const used = w.buffered().len;
    const body = buf[used..][0 .. @as(usize, patterns) * rows * voices * cell_len];
    @memset(body, 0);
    for (cells) |c| body[((@as(usize, c.pattern) * rows + c.row) * voices + c.voice) * cell_len ..][0..cell_len].* = c.bytes;
    return buf[0 .. used + body.len];
}

test "MTR declines foreign data and rejects impossible headers" {
    const gpa = std.testing.allocator;
    const ctx: fmt.LoadContext = .{ .sample_rate = 44100, .chip = fmt.noop_chip };
    var buf: [8192]u8 = undefined;
    try std.testing.expect((try load(gpa, "MTRACKER", ctx)) == null);
    try std.testing.expectError(error.InvalidMtr, load(gpa, "MTRACK NC zz", ctx));
    const wide = testModuleV2(&buf, 10, &.{0}, 1, &.{});
    try std.testing.expectError(error.TooManyChannels, load(gpa, wide, ctx));
    const whole = testModuleV2(&buf, 4, &.{0}, 1, &.{});
    try std.testing.expectError(error.InvalidMtr, load(gpa, whole[0 .. header_len + title_len + order_area], ctx));
    try std.testing.expectError(error.InvalidMtr, load(gpa, whole[0 .. whole.len - 1], ctx));
}

test "MTR v2 plays signed octaves, converted instruments and the PIT timer rate" {
    const gpa = std.testing.allocator;
    var buf: [8192]u8 = undefined;
    var rec: fmt.TestChip = .{};
    const data = testModuleV2(&buf, 4, &.{0}, 1, &.{
        .{ .row = 0, .bytes = .{ 0x41, 1, 0, 0 } },
        .{ .row = 1, .bytes = .{ 0, 0, 5, 23 } },
        .{ .row = 2, .bytes = .{ 0, 0, 0xf, 2 } },
        .{ .row = 3, .bytes = .{ 0, 0, 0xb, 3 } },
    });
    const src = (try load(gpa, data, .{ .sample_rate = 44100, .chip = rec.chip() })).?;
    defer src.deinit(gpa);
    try std.testing.expectEqualStrings("Test Song", src.info().title.?);
    try std.testing.expectEqual(@as(u64, 630), src.step(rec.chip()).frames);
    try std.testing.expectEqual(@as(u8, 0x21), rec.regs[0x20]);
    try std.testing.expectEqual(@as(u8, 0x06), rec.regs[0xc0]);
    try std.testing.expectEqual(@as(u8, 0x02), rec.regs[0xe3]);
    try std.testing.expectEqual(@as(u8, 0x31), rec.regs[0xb0]);
    try std.testing.expectEqual(@as(u16, 70), src.playhead().?.tempo);
    for (0..6) |_| _ = src.step(rec.chip());
    try std.testing.expectEqual(@as(u8, 23 + 0x40), rec.regs[0x43]);
    for (0..6) |_| _ = src.step(rec.chip());
    try std.testing.expectEqual(@as(u8, 0x11), rec.regs[0xb0]);
    for (0..6) |_| _ = src.step(rec.chip());
    try std.testing.expectEqual(@as(u16, 3), src.playhead().?.speed);
    const pv = src.views().pattern.?;
    try std.testing.expectEqual(@as(u16, 4), pv.channels);
    try std.testing.expect(pv.cell(pv.ctx, 0, 2, 0).note == .off);
    try std.testing.expectEqual(view.Effect{ .cmd = 'F', .param = 2 }, pv.cell(pv.ctx, 0, 2, 0).effects[0]);
    try std.testing.expectEqualStrings("note off", pv.effectLexicon.?(pv.ctx, 'F', 2).text);
}

test "MTR cells keep AdPlug's signed octave and parameter arithmetic" {
    try std.testing.expectEqual(@as(u8, 160), Cell.decode(.{ 0x80, 0, 0, 0 }).note);
    try std.testing.expectEqual(protrack.Effect{ .arpeggio = .{ 0xf9, 0 } }, Cell.decode(.{ 0, 0, 0, 0x90 }).effect());
    try std.testing.expectEqual(protrack.Effect{ .volume = 63 }, Cell.decode(.{ 0, 0, 5, 0x90 }).effect());
    try std.testing.expectEqual(@as(protrack.Effect, .stop), Cell.decode(.{ 0, 0, 0xb, 0 }).effect());
    try std.testing.expectEqual([5]u32{ 3, 0x10, 0xb, 0, 0x310e }, scanHex(&.{ 2, 2, 2, 2, 8 }, " 03 10 0B 00 0000310E").?);
}

test "MTR high arpeggio offsets reach the highest playable note" {
    var buf: [1024]u8 = undefined;
    var rec: fmt.TestChip = .{};
    const data = testModuleV2(&buf, 1, &.{0}, 1, &.{.{ .row = 0, .bytes = .{ 0x41, 1, 0, 0x90 } }});
    const src = (try load(std.testing.allocator, data, .{ .sample_rate = 44100, .chip = rec.chip() })).?;
    defer src.deinit(std.testing.allocator);
    _ = src.step(rec.chip());
    _ = src.step(rec.chip());
    try std.testing.expectEqual(@as(u8, 0x87), rec.regs[0xa0]);
    try std.testing.expectEqual(@as(u8, 0x3e), rec.regs[0xb0]);
    _ = src.step(rec.chip());
    try std.testing.expectEqual(@as(u8, 0x31), rec.regs[0xb0]);
}
