//
// Copyright (c) 2026 Bitdancer (github.com/RealBitdancer).
// SPDX-License-Identifier: MIT
//

const std = @import("std");
const fmt = @import("../format.zig");
const view = @import("../view.zig");
const protrack = @import("../protrack.zig");

pub const format_name = "DFM";
pub const invalid_file = fmt.invalidFile(error.InvalidDfm, "Digital-FM");
pub const extensions = &.{".dfm"};
pub const visualizer_name = protrack.visualizer_name;
pub const view_caps = view.ViewCaps.forSource(Source);
pub const format = fmt.Format.init(@This());

const channel_count = protrack.channel_count;
const rows = protrack.rows_per_pattern;
const signature = "DFM\x1a";
const max_major = 1;
const instrument_count = 32;
const max_patterns = 64;
const order_capacity = 128;
const order_end = 0x80;
const info_capacity = 32;
const name_capacity = 11;
const refresh_hz = 125;
const key_off_semitone = 15;

const Pair = protrack.ModulatorFirst;

const Registers = extern struct {
    character: Pair,
    level: Pair,
    attack_decay: Pair,
    sustain_release: Pair,
    wave: Pair,
    connection: u8,

    fn patch(self: *const Registers) protrack.Patch {
        return .fromInterleaved(self, self.connection);
    }
};

fn PascalString(comptime capacity: usize) type {
    return extern struct {
        len: u8,
        bytes: [capacity]u8,

        fn slice(self: *const @This()) ?[]const u8 {
            return if (self.len <= capacity) self.bytes[0..self.len] else null;
        }
    };
}

const Header = extern struct {
    signature: [signature.len]u8,
    major: u8,
    minor: u8,
    info: PascalString(info_capacity),
    speed: u8,
    names: [instrument_count]PascalString(name_capacity),
    instruments: [instrument_count]Registers,
    order: [order_capacity]u8,
    pattern_count: u8,

    comptime {
        if (@sizeOf(Header) != 905) @compileError("Header must match the on-disk layout");
    }

    fn orderLen(self: *const Header) u8 {
        return @intCast(std.mem.findScalar(u8, &self.order, order_end) orelse order_capacity);
    }

    fn validate(self: *const Header) error{InvalidDfm}!void {
        if (self.major > max_major or self.speed == 0 or self.pattern_count > max_patterns) return error.InvalidDfm;
        if (self.info.slice() == null) return error.InvalidDfm;
        for (&self.names) |*name| if (name.slice() == null) return error.InvalidDfm;
    }
};

const Command = enum(u3) {
    none,
    instrument,
    volume,
    speed,
    fine_slide_up,
    fine_slide_down,
    unused,
    pattern_break,

    fn describe(self: Command) []const u8 {
        return switch (self) {
            .volume => "volume",
            .speed => "speed",
            .fine_slide_up => "fine pitch up",
            .fine_slide_down => "fine pitch down",
            .pattern_break => "pattern break",
            .none, .instrument, .unused => "",
        };
    }
};

const Cell = struct {
    note: u8 = 0,
    command: Command = .none,
    param: u5 = 0,

    fn decode(note: u8, fx: ?u8) Cell {
        const semitone = note & 0x0f;
        const byte = fx orelse 0;
        return .{
            .note = if (semitone == key_off_semitone) protrack.key_off else (note & 0x7f) / 16 * 12 + semitone,
            .command = @fromBackingInt(@as(u3, @truncate(byte >> 5))),
            .param = @truncate(byte),
        };
    }

    fn instrument(self: Cell) u8 {
        return if (self.command == .instrument) @as(u8, self.param) + 1 else 0;
    }

    fn effect(self: Cell) protrack.Effect {
        return switch (self.command) {
            .volume => .{ .output_volume = protrack.max_level - @as(u8, self.param) * 2 },
            .speed => .{ .speed = @max(self.param, 1) },
            .fine_slide_up => .{ .fine_slide_up = self.param },
            .fine_slide_down => .{ .fine_slide_down = self.param },
            .pattern_break => .{ .pattern_break = self.param },
            .none, .instrument, .unused => .none,
        };
    }

    pub fn display(self: Cell) view.Cell {
        var out: view.Cell = .{ .note = protrack.noteView(self.note) };
        switch (self.command) {
            .none => {},
            .instrument => out.instrument = self.instrument(),
            else => out.effects[0] = .{ .cmd = @backingInt(self.command), .param = self.param },
        }
        return out;
    }
};

const Tracks = protrack.Tracks(Cell, rows);

fn readPatterns(gpa: std.mem.Allocator, body: []const u8, patterns: u8) error{ OutOfMemory, InvalidDfm }!Tracks {
    var tracks: Tracks = try .allocate(gpa, max_patterns, channel_count);
    errdefer tracks.deinit(gpa);
    var r: std.Io.Reader = .fixed(body);
    for (0..patterns) |_| {
        const number = r.takeByte() catch return error.InvalidDfm;
        if (number >= patterns) return error.InvalidDfm;
        for (0..rows) |row| for (0..channel_count) |voice| {
            const note = r.takeByte() catch return error.InvalidDfm;
            const fx: ?u8 = if (note & 0x80 != 0) r.takeByte() catch return error.InvalidDfm else null;
            tracks.track(number, voice)[row] = .decode(note, fx);
        };
    }
    return tracks;
}

const Song = struct {
    patches: [instrument_count]protrack.Patch,
    tracks: Tracks,

    pub fn cell(self: *const Song, pattern: u8, voice: u8, row: u16) ?protrack.Cell {
        const stored = self.tracks.cellAt(pattern, voice, row) orelse return null;
        return .{ .note = stored.note, .instrument = stored.instrument(), .effect = stored.effect() };
    }

    pub fn instrument(self: *const Song, index: u8) protrack.Instrument {
        return .{ .patch = if (index < instrument_count) self.patches[index] else .{} };
    }
};

const Source = protrack.Source(Song, .{
    .format_name = format_name,
    .instrument_count = instrument_count,
    .name_len = name_capacity,
    .title_len = info_capacity,
    .max_patterns = max_patterns,
    .lexicon = lexicon,
});

fn lexicon(cmd: u8, _: u16) view.EffectDesc {
    return .{ .text = if (std.math.cast(u3, cmd)) |raw| @as(Command, @fromBackingInt(raw)).describe() else "" };
}

pub fn load(gpa: std.mem.Allocator, data: []const u8, ctx: fmt.LoadContext) !?fmt.MusicSource {
    if (!std.mem.startsWith(u8, data, signature)) return null;
    if (data.len < @sizeOf(Header)) return error.InvalidDfm;
    const header = std.mem.bytesToValue(Header, data[0..@sizeOf(Header)]);
    try header.validate();
    var song: Song = .{ .patches = undefined, .tracks = try readPatterns(gpa, data[@sizeOf(Header)..], header.pattern_count) };
    errdefer song.tracks.deinit(gpa);
    for (&song.patches, &header.instruments) |*patch, *registers| patch.* = registers.patch();
    const order: protrack.Order = .init(&header.order, header.orderLen(), 0);
    const self = try Source.create(gpa, song, order, header.pattern_count, .{
        .sample_rate = ctx.sample_rate,
        .clock = .{ .fixed = refresh_hz },
        .speed = header.speed,
    }) orelse return error.InvalidDfm;
    self.title = .init(header.info.slice().?);
    for (&self.names, &header.names) |*name, *raw| name.* = .init(raw.slice().?);
    return self.start(ctx.chip);
}

// --- tests -------------------------------------------------------------------

fn pascal(comptime capacity: usize, text: []const u8) PascalString(capacity) {
    var out: PascalString(capacity) = .{ .len = @intCast(text.len), .bytes = @splat(0) };
    @memcpy(out.bytes[0..text.len], text);
    return out;
}

fn testHeader(order: []const u8, patterns: u8) Header {
    var header = std.mem.zeroes(Header);
    header.signature = signature.*;
    header.major = 1;
    header.info = pascal(info_capacity, "Moonlight - Tester");
    header.speed = 3;
    header.names[0] = pascal(name_capacity, "Flute");
    header.instruments[0] = .{
        .character = .{ .modulator = 0x21, .carrier = 0x01 },
        .level = .{ .modulator = 0x8a, .carrier = 0x45 },
        .attack_decay = .{ .modulator = 0xf2, .carrier = 0xf3 },
        .sustain_release = .{ .modulator = 0x74, .carrier = 0x75 },
        .wave = .{ .modulator = 1, .carrier = 2 },
        .connection = 0x07,
    };
    @memset(&header.order, order_end);
    @memcpy(header.order[0..order.len], order);
    header.pattern_count = patterns;
    return header;
}

fn testModule(buf: []u8, header: Header, body: []const u8) []const u8 {
    const head = std.mem.asBytes(&header);
    @memcpy(buf[0..head.len], head);
    @memcpy(buf[head.len..][0..body.len], body);
    return buf[0 .. head.len + body.len];
}

fn patternBody(buf: []u8, number: u8, events: []const struct { usize, []const u8 }) []const u8 {
    buf[0] = number;
    var len: usize = 1;
    var next: usize = 0;
    for (events) |event| {
        const slot, const bytes = event;
        @memset(buf[len..][0 .. slot - next], 0);
        len += slot - next;
        @memcpy(buf[len..][0..bytes.len], bytes);
        len += bytes.len;
        next = slot + 1;
    }
    @memset(buf[len..][0 .. rows * channel_count - next], 0);
    return buf[0 .. len + rows * channel_count - next];
}

test "DFM declines foreign data and rejects malformed headers" {
    const gpa = std.testing.allocator;
    const ctx: fmt.LoadContext = .{ .sample_rate = 44100, .chip = fmt.noop_chip };
    var buf: [2048]u8 = undefined;
    try std.testing.expect((try load(gpa, "DFM!", ctx)) == null);
    try std.testing.expectError(error.InvalidDfm, load(gpa, "DFM\x1a\x01\x00", ctx));
    var future = testHeader(&.{0}, 0);
    future.major = 2;
    try std.testing.expectError(error.InvalidDfm, load(gpa, testModule(&buf, future, &.{}), ctx));
    var long_name = testHeader(&.{0}, 0);
    long_name.names[3].len = name_capacity + 1;
    try std.testing.expectError(error.InvalidDfm, load(gpa, testModule(&buf, long_name, &.{}), ctx));
    try std.testing.expectError(error.InvalidDfm, load(gpa, testModule(&buf, testHeader(&.{0}, 1), &.{1}), ctx));
}

test "DFM rejects a missing stored pattern, note or effect byte" {
    const gpa = std.testing.allocator;
    var buf: [1024]u8 = undefined;
    const body = patternBody(&buf, 0, &.{.{ rows * channel_count - 1, &.{ 0x80, 0x20 } }});
    try std.testing.expectError(error.InvalidDfm, readPatterns(gpa, body, 2));
    try std.testing.expectError(error.InvalidDfm, readPatterns(gpa, body[0 .. body.len - 2], 1));
    try std.testing.expectError(error.InvalidDfm, readPatterns(gpa, body[0 .. body.len - 1], 1));
}

test "DFM cells carry either an instrument or an effect and play at 125 Hz" {
    const gpa = std.testing.allocator;
    var body: [2048]u8 = undefined;
    var buf: [4096]u8 = undefined;
    var rec: fmt.TestChip = .{};
    const pattern = patternBody(&body, 0, &.{
        .{ 0, &.{ 0x80 | 0x41, 0x20 } },
        .{ channel_count, &.{ 0x80, 0x40 | 10 } },
        .{ 2 * channel_count, &.{ 0x80 | 0x0f, 0xe0 | 5 } },
    });
    const src = (try load(gpa, testModule(&buf, testHeader(&.{0}, 1), pattern), .{ .sample_rate = 44100, .chip = rec.chip() })).?;
    defer src.deinit(gpa);
    try std.testing.expectEqualStrings("Moonlight - Tester", src.info().title.?);
    try std.testing.expectEqual(@as(u64, 352), src.step(rec.chip()).frames);
    try std.testing.expectEqual(@as(u8, 0x07), rec.regs[0xc0]);
    try std.testing.expectEqual(@as(u8, 0x54), rec.regs[0xa0]);
    try std.testing.expectEqual(@as(u8, 0x31), rec.regs[0xb0]);
    try std.testing.expectEqual(@as(u8, 0x45), rec.regs[0x43]);
    for (0..3) |_| _ = src.step(rec.chip());
    try std.testing.expectEqual(@as(u8, 20 + 0x40), rec.regs[0x43]);
    try std.testing.expectEqual(@as(u8, 20 + 0x80), rec.regs[0x40]);
    for (0..3) |_| _ = src.step(rec.chip());
    try std.testing.expectEqual(@as(u8, 0x11), rec.regs[0xb0]);
    for (0..3) |_| _ = src.step(rec.chip());
    try std.testing.expectEqual(@as(u16, 5), src.playhead().?.row);
    const pv = src.views().pattern.?;
    try std.testing.expectEqual(@as(?u16, 1), pv.cell(pv.ctx, 0, 0, 0).instrument);
    try std.testing.expectEqual(view.Effect{ .cmd = 2, .param = 10 }, pv.cell(pv.ctx, 0, 1, 0).effects[0]);
    try std.testing.expectEqualStrings("pattern break", pv.effectLexicon.?(pv.ctx, 7, 5).text);
    try std.testing.expectEqualStrings("Flute", src.views().instruments.?.get(src.views().instruments.?.ctx, 1).name);
}

test "DFM note bytes pack an octave and a one-based semitone" {
    try std.testing.expectEqual(@as(u8, 49), Cell.decode(0x41, null).note);
    try std.testing.expectEqual(@as(u8, 48), Cell.decode(0x40, null).note);
    try std.testing.expectEqual(@as(u8, protrack.key_off), Cell.decode(0x3f, null).note);
    try std.testing.expectEqual(protrack.Effect{ .speed = 1 }, Cell.decode(0x80, 0x60).effect());
}

test "DFM exposes empty patterns named by the order list" {
    var buf: [2048]u8 = undefined;
    const body: [1 + rows * channel_count]u8 = @splat(0);
    const data = testModule(&buf, testHeader(&.{ 0, 1, 0x81 }, 1), &body);
    const src = (try load(std.testing.allocator, data, .{ .sample_rate = 44100, .chip = fmt.noop_chip })).?;
    defer src.deinit(std.testing.allocator);
    const pv = src.views().pattern.?;
    try std.testing.expectEqual(@as(u16, 2), pv.num_patterns);
    for (0..rows * 3 + 1) |_| _ = src.step(fmt.noop_chip);
    const pattern = src.playhead().?.pattern;
    try std.testing.expectEqual(@as(u16, 1), pattern);
    try std.testing.expect(pv.cell(pv.ctx, pattern, 0, 0).note == .none);
}
