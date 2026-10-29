//
// Copyright (c) 2026 Bitdancer (github.com/RealBitdancer).
// SPDX-License-Identifier: MIT
//

const std = @import("std");
const fmt = @import("../format.zig");
const view = @import("../view.zig");
const protrack = @import("../protrack.zig");

pub const format_name = "FMC";
pub const invalid_file = fmt.invalidFile(error.InvalidFmc, "Faust Music Creator");
pub const extensions = &.{".sng"};
pub const visualizer_name = protrack.visualizer_name;
pub const view_caps = view.ViewCaps.forSource(Source);
pub const format = fmt.Format.init(@This());

const rows = protrack.rows_per_pattern;
const signature = "FMC!";
const title_len = 20;
const name_len = 20;
const max_channels = 32;
const instrument_count = 32;
const max_patterns = 64;
const order_capacity = 256;
const order_end = 0xfe;
const cell_len = 3;
const refresh_hz = 50;

const Operator = extern struct {
    attack: u8,
    decay: u8,
    sustain: u8,
    release: u8,
    volume: u8,
    ksl: u8,
    multiplier: u8,
    waveform: u8,
    sustain_sound: u8,
    ksr: u8,
    vibrato: u8,
    tremolo: u8,

    fn registers(self: Operator) protrack.Operator {
        return .{
            .character = (self.tremolo & 1) << 7 | (self.vibrato & 1) << 6 | (self.sustain_sound & 1) << 5 | (self.ksr & 1) << 4 | (self.multiplier & 0x0f),
            .level = (self.ksl & 3) << 6 | (protrack.max_level - (self.volume & protrack.max_level)),
            .attack_decay = (self.attack & 0x0f) << 4 | (self.decay & 0x0f),
            .sustain_release = (0x0f - (self.sustain & 0x0f)) << 4 | (self.release & 0x0f),
            .wave = self.waveform & 3,
        };
    }
};

const Instrument = extern struct {
    synthesis: u8,
    feedback: u8,
    modulator: Operator,
    carrier: Operator,
    pitch_shift: i8,
    name: [name_len + 1]u8,

    comptime {
        if (@sizeOf(Instrument) != 48) @compileError("Instrument must match the on-disk layout");
    }

    fn instrument(self: *const Instrument) protrack.Instrument {
        return .{
            .patch = .{
                .modulator = self.modulator.registers(),
                .carrier = self.carrier.registers(),
                .connection = (self.feedback & 7) << 1 | ((self.synthesis & 1) ^ 1),
            },
            .slide = self.pitch_shift,
        };
    }
};

const Header = extern struct {
    signature: [signature.len]u8,
    title: [title_len + 1]u8,
    channels: u8,
    order: [order_capacity]u8,
    reserved: [2]u8,
    instruments: [instrument_count]Instrument,

    comptime {
        if (@sizeOf(Header) != 1820) @compileError("Header must match the on-disk layout");
    }
};

const Cell = struct {
    bytes: [cell_len]u8 = @splat(0),

    fn note(self: Cell) u8 {
        return self.bytes[0] & 0x7f;
    }

    fn instrumentBits(self: Cell) u8 {
        return (self.bytes[0] & 0x80) >> 3 | self.bytes[1] >> 4;
    }

    fn command(self: Cell) u4 {
        return @truncate(self.bytes[1]);
    }

    fn effect(self: Cell) protrack.Effect {
        const param = self.bytes[2];
        const high = param >> 4;
        const low = param & 0x0f;
        return switch (self.command()) {
            0x0 => if (param == 0) .none else .{ .arpeggio = .{ high, low } },
            0x1 => .{ .slide_up = param },
            0x2 => .{ .slide_down = param },
            0x3 => .{ .tone_portamento = param },
            0x4 => .{ .vibrato = .{ .speed = high, .depth = low } },
            0x5 => .release,
            0xa => .{ .fast_volume_slide = if (high > low) .{ .up = high - low } else .{ .down = low - high } },
            0xb => .{ .position_jump = param },
            0xc => .{ .volume = @min(param, protrack.max_level) },
            0xd => .{ .pattern_break = param },
            0xe => .{ .retrigger = low },
            0xf => switch (param) {
                0 => .stop,
                1...0x1f => .{ .speed = param },
                else => .none,
            },
            0x6...0x9 => .none,
        };
    }

    pub fn display(self: Cell) view.Cell {
        const number = self.note();
        var out: view.Cell = .{ .note = protrack.noteView(number) };
        if (number != 0 or self.instrumentBits() != 0) out.instrument = @as(u16, self.instrumentBits()) + 1;
        if (self.command() != 0 or self.bytes[2] != 0) out.effects[0] = .{ .cmd = std.fmt.digitToChar(self.command(), .upper), .param = self.bytes[2] };
        return out;
    }
};

fn describe(cmd: u8) []const u8 {
    return switch (cmd) {
        '0' => "arpeggio",
        '1' => "pitch up",
        '2' => "pitch down",
        '3' => "portamento",
        '4' => "vibrato",
        '5' => "release",
        'A' => "volume slide",
        'B' => "order jump",
        'C' => "volume",
        'D' => "pattern break",
        'E' => "retrigger",
        'F' => "speed",
        else => "",
    };
}

const Tracks = protrack.Tracks(Cell, rows);

fn patternCount(body_len: usize, channels: u8) u8 {
    const pattern_len = @as(usize, channels) * rows * cell_len;
    return @intCast(@min((body_len + pattern_len - 1) / pattern_len, max_patterns));
}

fn readTracks(gpa: std.mem.Allocator, body: []const u8, patterns: u8, channels: u8) error{OutOfMemory}!Tracks {
    var tracks: Tracks = try .allocate(gpa, patterns, channels);
    const stored = @min(body.len / cell_len, tracks.cells.len);
    for (tracks.cells[0..stored], 0..) |*cell, i| cell.* = .{ .bytes = body[i * cell_len ..][0..cell_len].* };
    return tracks;
}

fn orderLen(entries: *const [order_capacity]u8, patterns: u8) error{InvalidFmc}!u16 {
    for (entries, 0..) |entry, i| {
        if (entry >= order_end) return @intCast(i);
        if (entry >= patterns) return error.InvalidFmc;
    }
    return order_capacity;
}

const Song = struct {
    instruments: [instrument_count]protrack.Instrument,
    tracks: Tracks,

    pub const config: protrack.Config = .{ .volume = .faust };

    pub fn cell(self: *const Song, pattern: u8, voice: u8, row: u16) ?protrack.Cell {
        const stored = self.tracks.cellAt(pattern, voice, row) orelse return null;
        return .{ .note = stored.note(), .instrument = stored.instrumentBits() + 1, .effect = stored.effect() };
    }

    pub fn instrument(self: *const Song, index: u8) protrack.Instrument {
        return if (index < instrument_count) self.instruments[index] else .{};
    }
};

const Source = protrack.Source(Song, .{
    .format_name = format_name,
    .instrument_count = instrument_count,
    .name_len = name_len,
    .title_len = title_len,
    .max_patterns = max_patterns,
    .lexicon = lexicon,
});

fn lexicon(cmd: u8, _: u16) view.EffectDesc {
    return .{ .text = describe(cmd) };
}

pub fn load(gpa: std.mem.Allocator, data: []const u8, ctx: fmt.LoadContext) !?fmt.MusicSource {
    if (!std.mem.startsWith(u8, data, signature)) return null;
    if (data.len < @sizeOf(Header)) return error.InvalidFmc;
    const header = std.mem.bytesToValue(Header, data[0..@sizeOf(Header)]);
    if (header.channels == 0 or header.channels > max_channels) return error.InvalidFmc;
    if (header.channels > protrack.channel_count) return error.TooManyChannels;
    const body = data[@sizeOf(Header)..];
    const patterns = patternCount(body.len, header.channels);
    if (patterns == 0) return error.InvalidFmc;
    const order: protrack.Order = .init(&header.order, try orderLen(&header.order, patterns), 0);
    var song: Song = .{ .instruments = undefined, .tracks = try readTracks(gpa, body, patterns, header.channels) };
    errdefer song.tracks.deinit(gpa);
    for (&song.instruments, &header.instruments) |*ins, *raw| ins.* = raw.instrument();
    var active: protrack.ChannelSet = .empty;
    active.setRangeValue(.{ .start = 0, .end = header.channels }, true);
    const self = try Source.create(gpa, song, order, patterns, .{
        .sample_rate = ctx.sample_rate,
        .clock = .{ .fixed = refresh_hz },
        .active = active,
    }) orelse return error.InvalidFmc;
    self.channels = header.channels;
    self.title = .init(header.title[0..title_len]);
    for (&self.names, &header.instruments) |*name, *raw| name.* = .init(raw.name[0..name_len]);
    return self.start(ctx.chip);
}

// --- tests -------------------------------------------------------------------

fn padded(comptime len: usize, text: []const u8) [len]u8 {
    var out: [len]u8 = @splat(0);
    @memcpy(out[0..text.len], text);
    return out;
}

const test_operator: Operator = .{
    .attack = 15,
    .decay = 2,
    .sustain = 8,
    .release = 4,
    .volume = 53,
    .ksl = 2,
    .multiplier = 1,
    .waveform = 1,
    .sustain_sound = 1,
    .ksr = 0,
    .vibrato = 0,
    .tremolo = 0,
};

fn testHeader(channels: u8, order: []const u8) Header {
    var header = std.mem.zeroes(Header);
    header.signature = signature.*;
    header.title = padded(title_len + 1, "Faustian");
    header.channels = channels;
    @memset(&header.order, 0xff);
    @memcpy(header.order[0..order.len], order);
    header.instruments[1] = .{
        .synthesis = 1,
        .feedback = 3,
        .modulator = test_operator,
        .carrier = test_operator,
        .pitch_shift = -2,
        .name = padded(name_len + 1, "Horn"),
    };
    return header;
}

const TestCell = struct { pattern: u8 = 0, voice: u8 = 0, row: u8, bytes: [cell_len]u8 };

fn testModule(buf: []u8, channels: u8, patterns: u8, order: []const u8, cells: []const TestCell) []const u8 {
    const header = testHeader(channels, order);
    @memcpy(buf[0..@sizeOf(Header)], std.mem.asBytes(&header));
    const body = buf[@sizeOf(Header)..][0 .. @as(usize, patterns) * channels * rows * cell_len];
    @memset(body, 0);
    for (cells) |c| body[((@as(usize, c.pattern) * channels + c.voice) * rows + c.row) * cell_len ..][0..cell_len].* = c.bytes;
    return buf[0 .. @sizeOf(Header) + body.len];
}

test "FMC declines foreign data and rejects impossible modules" {
    const gpa = std.testing.allocator;
    const ctx: fmt.LoadContext = .{ .sample_rate = 44100, .chip = fmt.noop_chip };
    var buf: [16384]u8 = undefined;
    try std.testing.expect((try load(gpa, "ObsM data", ctx)) == null);
    try std.testing.expectError(error.InvalidFmc, load(gpa, "FMC!", ctx));
    try std.testing.expectError(error.InvalidFmc, load(gpa, testModule(&buf, 4, 0, &.{0}, &.{}), ctx));
    try std.testing.expectError(error.InvalidFmc, load(gpa, testModule(&buf, 4, 1, &.{ 0, 1 }, &.{}), ctx));
    try std.testing.expectError(error.TooManyChannels, load(gpa, testModule(&buf, 12, 1, &.{0}, &.{}), ctx));
}

test "FMC halves volumes against the patch level and applies the pitch shift" {
    const gpa = std.testing.allocator;
    var buf: [16384]u8 = undefined;
    var rec: fmt.TestChip = .{};
    const data = testModule(&buf, 2, 1, &.{0}, &.{
        .{ .row = 0, .bytes = .{ 49, 0x10, 0 } },
        .{ .row = 1, .bytes = .{ 0, 0x1c, 31 } },
        .{ .row = 2, .bytes = .{ 0, 0x1e, 0x01 } },
    });
    const src = (try load(gpa, data, .{ .sample_rate = 44100, .chip = rec.chip() })).?;
    defer src.deinit(gpa);
    try std.testing.expectEqualStrings("Faustian", src.info().title.?);
    try std.testing.expectEqual(@as(u64, 882), src.step(rec.chip()).frames);
    try std.testing.expectEqual(@as(u8, 0x21), rec.regs[0x20]);
    try std.testing.expectEqual(@as(u8, 0x74), rec.regs[0x80]);
    try std.testing.expectEqual(@as(u8, 0x06), rec.regs[0xc0]);
    try std.testing.expectEqual(@as(u8, 0x52), rec.regs[0xa0]);
    try std.testing.expectEqual(@as(u8, 0x31), rec.regs[0xb0]);
    try std.testing.expectEqual(@as(u8, 5 + 0x80), rec.regs[0x43]);
    for (0..6) |_| _ = src.step(rec.chip());
    try std.testing.expectEqual(@as(u8, 21 + 0x80), rec.regs[0x43]);
    for (0..6) |_| _ = src.step(rec.chip());
    rec.regs[0xb0] = 0;
    _ = src.step(rec.chip());
    try std.testing.expectEqual(@as(u8, 0), rec.regs[0xb0]);
    _ = src.step(rec.chip());
    try std.testing.expectEqual(@as(u8, 0x31), rec.regs[0xb0]);
    const pv = src.views().pattern.?;
    try std.testing.expectEqual(@as(u16, 2), pv.channels);
    try std.testing.expectEqual(@as(?u16, 2), pv.cell(pv.ctx, 0, 0, 0).instrument);
    try std.testing.expectEqual(@as(?u16, null), pv.cell(pv.ctx, 0, 3, 0).instrument);
    try std.testing.expectEqual(view.Effect{ .cmd = 'E', .param = 1 }, pv.cell(pv.ctx, 0, 2, 0).effects[0]);
}

test "FMC volume slides keep the difference of their nibbles" {
    try std.testing.expectEqual(protrack.Effect{ .fast_volume_slide = .{ .up = 3 } }, (Cell{ .bytes = .{ 0, 0x0a, 0x52 } }).effect());
    try std.testing.expectEqual(protrack.Effect{ .fast_volume_slide = .{ .down = 0 } }, (Cell{ .bytes = .{ 0, 0x0a, 0x44 } }).effect());
    try std.testing.expectEqual(@as(u8, 32), (Cell{ .bytes = .{ 0x80, 0xf0, 0 } }).instrumentBits() + 1);
}

test "FMC changes the row speed but keeps the 50 Hz clock through FFF" {
    const gpa = std.testing.allocator;
    var buf: [2048]u8 = undefined;
    const data = testModule(&buf, 1, 1, &.{0}, &.{
        .{ .row = 0, .bytes = .{ 49, 0x1f, 2 } },
        .{ .row = 1, .bytes = .{ 0, 0x0f, 0xff } },
        .{ .row = 2, .bytes = .{ 0, 0x0f, 0 } },
    });
    const src = (try load(gpa, data, .{ .sample_rate = 44100, .chip = fmt.noop_chip })).?;
    defer src.deinit(gpa);
    for ([_]u16{ 0, 0, 1, 1, 2 }) |row| {
        const step = src.step(fmt.noop_chip);
        try std.testing.expectEqual(@as(u64, 882), step.frames);
        try std.testing.expectEqual(row == 2, step.done);
        const head = src.playhead().?;
        try std.testing.expectEqual(row, head.row);
        try std.testing.expect(head.flags.has_tempo and !head.flags.has_bpm);
        try std.testing.expectEqual(refresh_hz, head.tempo);
    }
}
