//
// Copyright (c) 2026 Bitdancer (github.com/RealBitdancer).
// SPDX-License-Identifier: MIT
//

const std = @import("std");
const fmt = @import("../format.zig");
const view = @import("../view.zig");
const protrack = @import("../protrack.zig");

pub const format_name = "MAD";
pub const invalid_file = fmt.invalidFile(error.InvalidMad, "Mlat Adlib Tracker");
pub const extensions = &.{".mad"};
pub const visualizer_name = protrack.visualizer_name;
pub const view_caps = view.ViewCaps.forSource(Source);
pub const format = fmt.Format.init(@This());

const channel_count = protrack.channel_count;
const rows = 32;
const pattern_len = rows * channel_count;
const name_len = 8;
const signature = "MAD+";
const release_event = 0xff;
const break_event = 0xfe;
const break_letter = 'D';

const Pair = protrack.CarrierFirst;

const Instrument = extern struct {
    name: [name_len]u8,
    character: Pair,
    level: Pair,
    attack_decay: Pair,
    sustain_release: Pair,
    wave: Pair,
    unused: [2]u8,

    fn patch(self: *const Instrument) protrack.Patch {
        return .fromInterleaved(self, 0);
    }
};

const Header = extern struct {
    signature: [signature.len]u8,
    instruments: [channel_count]Instrument,
    reserved: u8,
    order_len: u8,
    pattern_count: u8,
    timer: u8,

    comptime {
        if (@sizeOf(Header) != 188) @compileError("Header must match the on-disk layout");
    }
};

const Cell = struct {
    event: u8 = 0,

    fn note(self: Cell) u8 {
        return if (self.event <= protrack.max_note) self.event else 0;
    }

    fn effect(self: Cell) protrack.Effect {
        return switch (self.event) {
            release_event => .release,
            break_event => .{ .pattern_break = 0 },
            else => .none,
        };
    }

    pub fn display(self: Cell) view.Cell {
        var out: view.Cell = .{};
        switch (self.event) {
            1...protrack.max_note => out.note = protrack.noteView(self.event),
            release_event => out.note = .off,
            break_event => out.effects[0] = .{ .cmd = break_letter },
            else => {},
        }
        return out;
    }
};

const Tracks = protrack.Tracks(Cell, rows);

const Song = struct {
    patches: [channel_count]protrack.Patch,
    tracks: Tracks,

    pub const config: protrack.Config = .{ .rows = rows, .default_instruments = true };

    pub fn cell(self: *const Song, pattern: u8, voice: u8, row: u16) ?protrack.Cell {
        const stored = self.tracks.cellAt(pattern, voice, row) orelse return null;
        return .{ .note = stored.note(), .effect = stored.effect() };
    }

    pub fn instrument(self: *const Song, index: u8) protrack.Instrument {
        return .{ .patch = if (index < channel_count) self.patches[index] else .{} };
    }
};

const Source = protrack.Source(Song, .{
    .format_name = format_name,
    .instrument_count = channel_count,
    .name_len = name_len,
    .columns = &.{ .note, .effect },
    .width = 7,
    .inst_digits = .hex,
    .lexicon = lexicon,
});

fn lexicon(cmd: u8, _: u16) view.EffectDesc {
    return .{ .text = if (cmd == break_letter) "pattern break" else "" };
}

fn readTracks(gpa: std.mem.Allocator, events: []const u8, patterns: u8) error{OutOfMemory}!Tracks {
    var tracks: Tracks = try .allocate(gpa, patterns, channel_count);
    for (0..@min(patterns, protrack.pattern_capacity)) |p| {
        const block = events[p * pattern_len ..][0..pattern_len];
        for (0..channel_count) |voice| {
            for (tracks.track(@intCast(p), voice), 0..) |*cell, row| cell.* = .{ .event = block[row * channel_count + voice] };
        }
    }
    return tracks;
}

pub fn load(gpa: std.mem.Allocator, data: []const u8, ctx: fmt.LoadContext) !?fmt.MusicSource {
    if (!std.mem.startsWith(u8, data, signature)) return null;
    if (data.len < @sizeOf(Header)) return error.InvalidMad;
    const header = std.mem.bytesToValue(Header, data[0..@sizeOf(Header)]);
    if (header.order_len == 0 or header.pattern_count == 0) return error.InvalidMad;
    const events = data[@sizeOf(Header)..];
    const events_len = @as(usize, header.pattern_count) * pattern_len;
    if (events.len < events_len + header.order_len) return error.InvalidMad;
    var order: protrack.Order = .{ .len = header.order_len };
    for (order.entries[0..header.order_len], events[events_len..][0..header.order_len]) |*entry, number| entry.* = number -% 1;
    var song: Song = .{ .patches = undefined, .tracks = try readTracks(gpa, events, header.pattern_count) };
    errdefer song.tracks.deinit(gpa);
    for (&song.patches, &header.instruments) |*patch, *ins| patch.* = ins.patch();
    const self = try Source.create(gpa, song, order, header.pattern_count, .{
        .sample_rate = ctx.sample_rate,
        .clock = .{ .fixed = header.timer },
        .speed = 1,
    }) orelse return error.InvalidMad;
    if (header.timer == 0) self.rate_text = "18.2 Hz";
    for (&self.names, &header.instruments) |*name, *ins| name.* = .init(&ins.name);
    return self.start(ctx.chip);
}

// --- tests -------------------------------------------------------------------

const test_instrument: Instrument = .{
    .name = "Organ\x00\x00\x00".*,
    .character = .{ .carrier = 0x01, .modulator = 0x21 },
    .level = .{ .carrier = 0x45, .modulator = 0x8a },
    .attack_decay = .{ .carrier = 0xf3, .modulator = 0xf2 },
    .sustain_release = .{ .carrier = 0x75, .modulator = 0x74 },
    .wave = .{ .carrier = 2, .modulator = 1 },
    .unused = .{ 0, 0 },
};

const TestEvent = struct { pattern: u8 = 0, row: u8, voice: u8 = 0, event: u8 };

fn testModule(buf: []u8, timer: u8, order: []const u8, patterns: u8, events: []const TestEvent) []const u8 {
    var header = std.mem.zeroes(Header);
    header.signature = signature.*;
    header.instruments[0] = test_instrument;
    header.order_len = @intCast(order.len);
    header.pattern_count = patterns;
    header.timer = timer;
    @memcpy(buf[0..@sizeOf(Header)], std.mem.asBytes(&header));
    const body = buf[@sizeOf(Header)..][0 .. @as(usize, patterns) * pattern_len];
    @memset(body, 0);
    for (events) |e| body[@as(usize, e.pattern) * pattern_len + @as(usize, e.row) * channel_count + e.voice] = e.event;
    const tail = buf[@sizeOf(Header) + body.len ..][0..order.len];
    for (tail, order) |*byte, entry| byte.* = entry +% 1;
    return buf[0 .. @sizeOf(Header) + body.len + order.len];
}

test "MAD declines foreign data and rejects empty or truncated modules" {
    const gpa = std.testing.allocator;
    const ctx: fmt.LoadContext = .{ .sample_rate = 44100, .chip = fmt.noop_chip };
    var buf: [4096]u8 = undefined;
    try std.testing.expect((try load(gpa, "MOD+ data", ctx)) == null);
    try std.testing.expectError(error.InvalidMad, load(gpa, "MAD+", ctx));
    try std.testing.expectError(error.InvalidMad, load(gpa, testModule(&buf, 50, &.{}, 1, &.{}), ctx));
    try std.testing.expectError(error.InvalidMad, load(gpa, testModule(&buf, 50, &.{0}, 0, &.{}), ctx));
    const whole = testModule(&buf, 50, &.{0}, 1, &.{});
    try std.testing.expectError(error.InvalidMad, load(gpa, whole[0 .. whole.len - 1], ctx));
}

test "MAD channels start on their own instrument and play at the module's timer rate" {
    const gpa = std.testing.allocator;
    var buf: [4096]u8 = undefined;
    var rec: fmt.TestChip = .{};
    const data = testModule(&buf, 50, &.{0}, 1, &.{.{ .row = 0, .event = 49 }});
    const src = (try load(gpa, data, .{ .sample_rate = 44100, .chip = rec.chip() })).?;
    defer src.deinit(gpa);
    try std.testing.expectEqual(@as(u64, 882), src.step(rec.chip()).frames);
    try std.testing.expectEqual(@as(u8, 0x21), rec.regs[0x20]);
    try std.testing.expectEqual(@as(u8, 0x45), rec.regs[0x43]);
    try std.testing.expectEqual(@as(u8, 0x8a), rec.regs[0x40]);
    try std.testing.expectEqual(@as(u8, 0x54), rec.regs[0xa0]);
    try std.testing.expectEqual(@as(u8, 0x31), rec.regs[0xb0]);
    try std.testing.expectEqual(@as(u8, 0), rec.regs[0xc0]);
    const head = src.playhead().?;
    try std.testing.expectEqual(@as(u16, 1), head.speed);
    try std.testing.expectEqual(@as(u16, 50), head.tempo);
    try std.testing.expectEqualStrings("Organ", src.views().instruments.?.get(src.views().instruments.?.ctx, 1).name);
}

test "MAD release and break events end notes and patterns early" {
    const gpa = std.testing.allocator;
    var buf: [4096]u8 = undefined;
    var rec: fmt.TestChip = .{};
    const data = testModule(&buf, 0, &.{ 0, 1 }, 2, &.{
        .{ .row = 0, .event = 49 },
        .{ .row = 1, .event = release_event },
        .{ .row = 2, .event = break_event },
        .{ .pattern = 1, .row = 0, .event = 13 },
    });
    const src = (try load(gpa, data, .{ .sample_rate = 44100, .chip = rec.chip() })).?;
    defer src.deinit(gpa);
    try std.testing.expectEqual(44100 * (rows + 3) * 5 / 91, src.durationFrames().?);
    try std.testing.expectEqual(@as(u64, 2423), src.step(rec.chip()).frames);
    try std.testing.expect(!src.playhead().?.flags.has_tempo);
    try std.testing.expectEqualStrings("18.2 Hz", src.views().pattern.?.rate_text);
    try std.testing.expectEqual(@as(u8, 0x31), rec.regs[0xb0]);
    _ = src.step(rec.chip());
    try std.testing.expectEqual(@as(u8, 0x11), rec.regs[0xb0]);
    _ = src.step(rec.chip());
    _ = src.step(rec.chip());
    const head = src.playhead().?;
    try std.testing.expectEqual(@as(u16, 1), head.order);
    try std.testing.expectEqual(@as(u16, 0), head.row);
    try std.testing.expectEqual(@as(u8, 0x25), rec.regs[0xb0]);
    const pv = src.views().pattern.?;
    try std.testing.expect(pv.cell(pv.ctx, 0, 1, 0).note == .off);
    try std.testing.expectEqual(@as(u8, break_letter), pv.cell(pv.ctx, 0, 2, 0).effects[0].cmd);
}

test "MAD orders wrap order numbers below one into jumps" {
    const gpa = std.testing.allocator;
    var buf: [4096]u8 = undefined;
    const data = testModule(&buf, 50, &.{ 0, 0xff }, 1, &.{});
    const src = (try load(gpa, data, .{ .sample_rate = 44100, .chip = fmt.noop_chip })).?;
    defer src.deinit(gpa);
    const ov = src.views().order.?;
    try std.testing.expectEqual(view.OrderEntry{ .kind = .jump, .jump_to = 0x7f }, ov.entry(ov.ctx, 1));
}
