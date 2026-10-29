//
// Copyright (c) 2026 Bitdancer (github.com/RealBitdancer).
// SPDX-License-Identifier: MIT
//

const std = @import("std");
const fmt = @import("../format.zig");
const fm = @import("../fm.zig");
const view = @import("../view.zig");
const binary = @import("../binary.zig");

pub const format_name = "MKJ";
pub const invalid_file = fmt.invalidFile(error.InvalidMkj, "MKJamz");
pub const extensions = &.{".mkj"};
pub const visualizer_name = "tracker";
pub const view_caps = view.ViewCaps.forSource(Source);
pub const format = fmt.Format.init(@This());

const tick_hz = 100;
const Patch = [8]u8;

const Event = struct {
    ticks: u16 = 0,
    pitch: ?u8 = null,
    waveform: ?u8 = null,
    feedback: ?u8 = null,

    fn cell(self: Event, channel: u16) view.Cell {
        var result = view.Cell{
            .note = if (self.pitch) |p| .fromIndex(p) else .rest,
            .instrument = channel,
        };
        result.effects[0] = .{ .cmd = 'D', .param = self.ticks - 1 };
        if (self.feedback) |feedback| {
            result.effects[1] = if (self.waveform) |wave|
                .{ .cmd = 'T', .param = @as(u16, wave) << 8 | feedback }
            else
                .{ .cmd = 'F', .param = feedback };
        } else if (self.waveform) |wave| {
            result.effects[1] = .{ .cmd = 'W', .param = wave };
        }
        return result;
    }
};

fn semitone(value: u16) !u8 {
    return switch (value) {
        17 => 1,
        'D' => 2,
        18 => 3,
        'E' => 4,
        'F' => 5,
        20 => 6,
        'G' => 7,
        21 => 8,
        'A' => 9,
        15 => 10,
        'B' => 11,
        'C' => 12,
        else => error.InvalidMkj,
    };
}

const Column = struct {
    bytes: []const u8,
    stride: usize,

    fn next(self: *Column) ?u16 {
        if (self.bytes.len < 2) return null;
        const value = fmt.readU16Le(self.bytes, 0);
        self.bytes = self.bytes[@min(self.bytes.len, self.stride)..];
        return value;
    }
};

const Track = struct {
    patch: Patch = @splat(0),
    events: []const Event = &.{},
    ticks: u64 = 0,
    ends_song: bool = false,

    fn decode(self: *Track, gpa: std.mem.Allocator, column: Column) !void {
        var input = column;
        var events: std.ArrayList(Event) = .empty;
        defer events.deinit(gpa);
        var speed: u16 = 0;
        var octave: u8 = 4;
        var event: Event = .{};
        while (input.next()) |word| {
            if (word == 0) continue;
            if (word == 251) {
                self.ends_song = true;
                break;
            }
            var delay = speed;
            if (word >= 250) {
                const param = input.next() orelse return error.InvalidMkj;
                if (param > 0x7fff) return error.InvalidMkj;
                switch (word) {
                    250, 252 => {
                        if (param < 300 or param > 555) return error.InvalidMkj;
                        const value: u8 = @intCast(param - 300);
                        if (word == 250) event.feedback = value else event.waveform = value;
                        continue;
                    },
                    253 => {
                        speed = param;
                        continue;
                    },
                    254 => {
                        if (param > 7) return error.InvalidMkj;
                        octave = @intCast(param);
                        continue;
                    },
                    255 => delay = param,
                    else => return error.InvalidMkj,
                }
            } else {
                event.pitch = octave * 12 + try semitone(word);
            }
            if (delay == 0) continue;
            event.ticks = delay + 1;
            try events.append(gpa, event);
            self.ticks += event.ticks;
            event = .{};
        }
        self.events = try events.toOwnedSlice(gpa);
    }
};

const Voice = struct {
    row: u16 = 0,
    remaining: u16 = 0,
    note: u8 = 0,

    fn advance(self: *Voice, chip: fmt.Chip, channel: u8, events: []const Event) void {
        if (self.remaining > 0) {
            self.remaining -= 1;
            return;
        }
        fm.off(chip, channel);
        if (self.row == events.len) self.row = 0;
        const event = events[self.row];
        self.row += 1;
        self.remaining = event.ticks - 1;
        self.note = 0;
        if (event.feedback) |feedback| chip.writeReg(0xc0 + channel, feedback);
        if (event.waveform) |wave| chip.writeReg(0xe0 + fm.operatorOffset(channel), wave);
        if (event.pitch) |p| {
            const frequency = view.standard_fnum_notes[(p - 1) % 12];
            const block = (p - 1) / 12;
            chip.writeReg(0xa0 + channel, @truncate(frequency));
            chip.writeReg(0xb0 + channel, 0x20 | block << 2 | @as(u8, @intCast(frequency >> 8)));
            self.note = p + 1;
        }
    }
};

const Source = struct {
    tracks: [9]Track = @splat(.{}),
    voices: [9]Voice = @splat(.{}),
    channels: u8,
    rows: u16 = 0,
    sample_rate: u32,
    fraction: u32 = 0,
    total_ticks: u64 = 0,
    tick: u64 = 0,
    restart: bool = false,

    fn reset(self: *Source, chip: fmt.Chip) void {
        if (self.restart) {
            for (fm.operator_offsets[0..self.channels], 0..) |offset, ch| {
                chip.writeReg(0xc0 + @as(u16, @intCast(ch)), 0);
                chip.writeReg(0xe0 + offset, 0);
            }
        }
        self.restart = false;
        self.tick = 0;
        self.fraction = 0;
        self.voices = @splat(.{});
        fm.enableWaveSelect(chip);
        for (self.tracks[0..self.channels], fm.operator_offsets[0..self.channels]) |track, offset| {
            for ([_]u16{ 0x20, 0x40, 0x60, 0x80 }, 0..) |reg, i| {
                chip.writeReg(reg + offset, track.patch[i + 4]);
                chip.writeReg(reg + offset + 3, track.patch[i]);
            }
        }
        chip.flush();
    }

    pub fn step(self: *Source, chip: fmt.Chip) fmt.StepResult {
        if (self.restart) self.reset(chip);
        if (self.tick == self.total_ticks) {
            self.restart = true;
            for (self.tracks[0..self.channels], 0..) |track, ch| {
                if (track.events.len != 0) fm.off(chip, @intCast(ch));
                self.voices[ch].note = 0;
            }
            return .{ .frames = 0, .done = true };
        }
        for (self.tracks[0..self.channels], 0..) |track, ch| {
            if (track.events.len != 0) self.voices[ch].advance(chip, @intCast(ch), track.events);
        }
        self.tick += 1;
        return .{ .frames = fmt.rescale(1, tick_hz, self.sample_rate, &self.fraction) };
    }

    pub fn durationFrames(self: *Source) u64 {
        return self.total_ticks * self.sample_rate / tick_hz;
    }

    pub fn info(_: *Source) fmt.TrackInfo {
        return .{ .format_name = format_name, .system = "OPL2", .loop = true };
    }

    pub fn patternView(self: *Source) view.PatternView {
        return .init(self, .{
            .grid = .per_channel_stream,
            .occupancy = .independent,
            .columns = &.{ .note, .instrument, .effect, .effect2 },
            .effect_style = .letter_param,
            .cell_template = .{ .width = 18, .fx_w = 5 },
            .channels = self.channels,
            .num_patterns = 1,
            .rows_per_pattern = self.rows,
            .rate_text = "100 Hz",
            .fnum_notes = &fm.fnum_notes_343,
        });
    }

    pub fn cellAt(self: *const Source, pattern: u16, row: u16, channel: u16) view.Cell {
        if (pattern != 0 or channel >= self.channels) return .{};
        const events = self.tracks[channel].events;
        return if (row < events.len) events[row].cell(channel) else .{};
    }

    pub fn effectLexicon(_: *Source, cmd: u8, _: u16) view.EffectDesc {
        return switch (cmd) {
            'D' => .{ .letter = 'D', .text = "delay in ticks" },
            'F' => .{ .letter = 'F', .text = "feedback and connection" },
            'W' => .{ .letter = 'W', .text = "modulator waveform" },
            'T' => .{ .letter = 'T', .text = "waveform and feedback register" },
            else => .{},
        };
    }

    pub fn patternCursors(self: *Source) view.PatternCursorBank {
        var bank = view.PatternCursorBank{ .channels = self.channels };
        for (self.tracks[0..self.channels], 0..) |track, i| {
            bank.slots[i] = .{ .active = track.events.len != 0, .row = self.voices[i].row -| 1 };
        }
        return bank;
    }

    pub fn playhead(self: *Source) view.Playhead {
        for (self.tracks[0..self.channels], 0..) |track, i| {
            if (track.events.len != 0) return .{
                .row = self.voices[i].row -| 1,
                .last_instrument = @intCast(i),
                .flags = .{ .has_row = true },
            };
        }
        return .{};
    }

    pub fn channelState(self: *Source) view.ChannelStateBank {
        var bank = view.ChannelStateBank{ .channels = self.channels };
        for (self.tracks[0..self.channels], 0..) |track, i| {
            if (track.events.len == 0) continue;
            bank.slots[i] = .{
                .instrument = @intCast(i),
                .note_code = self.voices[i].note,
                .keyed = self.voices[i].note != 0,
                .vol_mod = 63 - (track.patch[5] & 63),
                .vol_car = 63 - (track.patch[1] & 63),
            };
        }
        return bank;
    }

    pub fn instrumentBank(self: *Source) view.InstrumentBank {
        return .init(self, .{
            .count = self.channels,
        });
    }

    pub fn instrumentAt(self: *const Source, index: u16) view.InstrumentInfo {
        if (index >= self.channels) return .{};
        const p = self.tracks[index].patch;
        return .{ .patch = .{ .opl_2op = .{
            .ops = .{ fmt.operatorParams(p[4], p[5], p[6], p[7], 0), fmt.operatorParams(p[0], p[1], p[2], p[3], 0), .{}, .{} },
            .op_count = 2,
        } } };
    }

    pub fn deinit(self: *Source, gpa: std.mem.Allocator) void {
        for (self.tracks) |track| gpa.free(track.events);
        gpa.destroy(self);
    }
};

pub fn load(gpa: std.mem.Allocator, data: []const u8, ctx: fmt.LoadContext) !?fmt.MusicSource {
    if (!std.mem.startsWith(u8, data, "MKJamz")) return null;
    return decode(gpa, data[6..], ctx) catch |err| return binary.musicError(err);
}

fn decode(gpa: std.mem.Allocator, data: []const u8, ctx: fmt.LoadContext) !fmt.MusicSource {
    var reader: std.Io.Reader = .fixed(data);
    const version = try binary.finiteFloat(&reader);
    const count = try reader.takeInt(u16, .little);
    if (version <= 0 or version > 1.12 or count == 0 or count > 9) return error.InvalidMkj;
    const self = try gpa.create(Source);
    self.* = .{ .channels = @intCast(count), .sample_rate = ctx.sample_rate };
    errdefer self.deinit(gpa);

    for (self.tracks[0..count]) |*track| {
        for (&track.patch) |*byte| byte.* = @truncate(try reader.takeInt(u16, .little));
    }
    const rows: usize = try reader.takeInt(u16, .little);
    if (rows == 0 or rows > 0x7fff / (count + 1)) return error.InvalidMkj;
    const enabled = try reader.take(2 * count);
    const grid = try reader.take(2 * rows * (count + 1));
    var boundary: ?u64 = null;
    for (self.tracks[0..count], 0..) |*track, i| {
        if (fmt.readU16Le(enabled, i * 2) == 0) continue;
        try track.decode(gpa, .{ .bytes = grid[i * 2 .. rows * count * 2], .stride = count * 2 });
        self.rows = @max(self.rows, @as(u16, @intCast(track.events.len)));
        self.total_ticks = @max(self.total_ticks, track.ticks);
        if (track.ends_song) boundary = @min(boundary orelse track.ticks, track.ticks);
    }
    if (boundary) |ticks| self.total_ticks = ticks;
    if (self.total_ticks == 0) return error.InvalidMkj;
    self.reset(ctx.chip);
    return fmt.MusicSource.init(self, visualizer_name);
}

const test_context = fmt.LoadContext{ .sample_rate = 1000, .chip = fmt.noop_chip };

fn testSong(comptime grid: []const u16) [50 + grid.len * 3]u8 {
    var bytes: [50 + grid.len * 3]u8 = @splat(0);
    @memcpy(bytes[0..12], "MKJamz\x00\x00\x80\x3f\x02\x00");
    bytes[12] = 2;
    bytes[20] = 3;
    bytes[44] = grid.len / 2;
    bytes[46] = 1;
    bytes[48] = 1;
    for (grid, 0..) |word, i| std.mem.writeInt(u16, bytes[50 + i * 2 ..][0..2], word, .little);
    return bytes;
}

test "MKJamz follows independent channels and the end marker past the first column length" {
    const gpa = std.testing.allocator;
    var data = testSong(&.{
        253, 253,
        1,   2,
        254, 255,
        2,   1,
        'C', 'A',
        'D', 'B',
        'E', 'C',
        251, 0,
    });
    const src = (try load(gpa, &data, test_context)).?;
    defer src.deinit(gpa);
    @memset(&data, 0);
    try std.testing.expectEqual(@as(u64, 60), src.durationFrames().?);
    const pv = src.views().pattern.?;
    try std.testing.expectEqual(@as(u16, 4), pv.rows_per_pattern);
    try std.testing.expectEqual(@as(u8, 3), pv.cell(pv.ctx, 0, 0, 0).note.pitch.octave);
    try std.testing.expect(pv.cell(pv.ctx, 0, 0, 1).note == .rest);
    try std.testing.expectEqual(view.Cell{}, pv.cell(pv.ctx, 0, 4, 0));
    const bank = src.views().instruments.?;
    const patch = bank.get(bank.ctx, 0).opl();
    try std.testing.expectEqual(@as(u4, 3), patch.ops[0].mult);
    try std.testing.expectEqual(@as(u4, 2), patch.ops[1].mult);
    for (0..6) |tick| {
        try std.testing.expectEqual(@as(u64, 10), src.step(fmt.noop_chip).frames);
        if (tick == 4) {
            const cursors = src.patternCursors();
            try std.testing.expectEqual(@as(u16, 2), cursors.slots[0].row);
            try std.testing.expectEqual(@as(u16, 1), cursors.slots[1].row);
            try std.testing.expect(src.channelState().?.slots[1].keyed);
        }
    }
    try std.testing.expect(src.step(fmt.noop_chip).done);
    try std.testing.expect(!src.channelState().?.slots[0].keyed);
    try std.testing.expect(!src.step(fmt.noop_chip).done);
    try std.testing.expectEqual(@as(u16, 0), src.playhead().?.row);
}

test "MKJamz rejects empty and broken channel programs and ignores disabled tracks" {
    const gpa = std.testing.allocator;
    try std.testing.expect(try load(gpa, "other", test_context) == null);
    try std.testing.expectError(error.InvalidMkj, load(gpa, &testSong(&.{ 0, 0, 0, 0 }), test_context));
    try std.testing.expectError(error.InvalidMkj, load(gpa, &testSong(&.{ 0, 0, 255, 0 }), test_context));
    var song = testSong(&.{ 255, 254, 2, 8, 251, 0 });
    try std.testing.expectError(error.InvalidMkj, load(gpa, &song, test_context));
    song[48] = 0;
    const src = (try load(gpa, &song, test_context)).?;
    defer src.deinit(gpa);
    try std.testing.expect(!src.patternCursors().slots[1].active);
    try std.testing.expectError(error.InvalidMusicData, load(gpa, song[0 .. song.len - 3], test_context));
}

fn loadAndRelease(gpa: std.mem.Allocator) !void {
    const bytes = testSong(&.{ 253, 253, 2, 4, 15, 20, 251, 0 });
    const src = (try load(gpa, &bytes, test_context)).?;
    src.deinit(gpa);
}

test "MKJamz frees partial tracks on allocation failure" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, loadAndRelease, .{});
}

test "MKJamz delays hold a preceding note when the speed is zero" {
    const data = testSong(&.{ 254, 0, 4, 0, 'D', 0, 255, 0, 2, 0, 251, 0 });
    const src = (try load(std.testing.allocator, &data, test_context)).?;
    defer src.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(u64, 30), src.durationFrames().?);
    _ = src.step(fmt.noop_chip);
    try std.testing.expect(src.channelState().?.slots[0].keyed);
}

test "MKJamz feedback uses the channel register and waveform uses the modulator offset" {
    var registers: fmt.TestChip = .{};
    const chip = registers.chip();
    const data = testSong(&.{ 253, 0, 1, 0, 'A', 0, 250, 0, 314, 0, 252, 0, 303, 0, 'B', 0, 251, 0 });
    var source: Source = .{ .channels = 5, .sample_rate = 1000 };
    const track = &source.tracks[4];
    try track.decode(std.testing.allocator, .{ .bytes = data[50..], .stride = 4 });
    defer std.testing.allocator.free(track.events);
    source.total_ticks = track.ticks;
    const cell = track.events[1].cell(4);
    try std.testing.expectEqual(view.Effect{ .cmd = 'T', .param = 0x030e }, cell.effects[1]);
    for (0..3) |_| _ = source.step(chip);
    try std.testing.expectEqual(14, registers.regs[0xc4]);
    try std.testing.expectEqual(3, registers.regs[0xe9]);
    _ = source.step(chip);
    try std.testing.expect(source.step(chip).done);
    _ = source.step(chip);
    try std.testing.expectEqual(0, registers.regs[0xc4]);
    try std.testing.expectEqual(0, registers.regs[0xe9]);
}
