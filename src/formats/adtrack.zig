//
// Copyright (c) 2026 Bitdancer (github.com/RealBitdancer).
// SPDX-License-Identifier: MIT
//

const std = @import("std");
const fmt = @import("../format.zig");
const view = @import("../view.zig");
const protrack = @import("../protrack.zig");

pub const format_name = "AdTrack";
pub const invalid_file = fmt.invalidFile(error.InvalidAdtrack, "Adlib Tracker");
pub const extensions = &.{".sng"};
pub const visualizer_name = protrack.visualizer_name;
pub const view_caps = view.ViewCaps.forSource(Source);
pub const format = fmt.Format.init(@This());

const channel_count = protrack.channel_count;
const rows = 1000;
const record_len = 4;
const song_len = rows * channel_count * record_len;
const bank_len = channel_count * @sizeOf(Instrument);
const bank_resource = "adtrack.instruments";

const Operator = extern struct {
    amplitude_modulation: u16,
    vibrato: u16,
    sustaining: u16,
    key_scaling: u16,
    multiplier: u16,
    key_scale_level: u16,
    level: u16,
    attack: u16,
    decay: u16,
    release: u16,
    sustain: u16,
    feedback: u16,
    waveform: u16,

    fn flag(value: u16, bit: u3) u8 {
        return if (value != 0) @as(u8, 1) << bit else 0;
    }

    fn registers(self: Operator) protrack.Operator {
        const flags = flag(self.amplitude_modulation, 7) | flag(self.vibrato, 6) | flag(self.sustaining, 5) | flag(self.key_scaling, 4);
        return .{
            .character = flags +% @as(u8, @truncate(self.multiplier +% 1)),
            .level = @truncate((self.key_scale_level & 3) << 6 | (self.level & protrack.max_level)),
            .attack_decay = @truncate((self.attack & 0x0f) << 4 | (self.decay & 0x0f)),
            .sustain_release = @truncate((self.release & 0x0f) << 4 | (self.sustain & 0x0f)),
            .wave = @truncate(self.waveform & 3),
        };
    }
};

const Instrument = extern struct {
    modulator: Operator,
    carrier: Operator,

    fn patch(self: Instrument) protrack.Patch {
        return .{
            .modulator = self.modulator.registers(),
            .carrier = self.carrier.registers(),
            .connection = @truncate((self.carrier.feedback & 7) << 1),
        };
    }
};

const Cell = struct {
    note: u8 = 0,
    instrument: u8 = 0,

    fn decode(record: [record_len]u8, voice: u8) ?Cell {
        const sharp = record[1] == '#';
        const semitone: u8 = switch (record[0]) {
            'C' => if (sharp) 2 else 1,
            'D' => if (sharp) 4 else 3,
            'E' => 5,
            'F' => if (sharp) 7 else 6,
            'G' => if (sharp) 9 else 8,
            'A' => if (sharp) 11 else 10,
            'B' => 12,
            0 => return if (record[1] == 0) .{ .note = protrack.key_off } else null,
            else => return null,
        };
        return .{ .note = semitone +% record[2] *% 12, .instrument = voice + 1 };
    }

    pub fn display(self: Cell) view.Cell {
        return if (self.instrument == 0) .{} else .{ .note = protrack.noteView(self.note) };
    }
};

const Tracks = protrack.Tracks(Cell, rows);

fn validSong(data: []const u8) bool {
    if (data.len != song_len) return false;
    for (0..rows * channel_count) |i| {
        _ = Cell.decode(data[i * record_len ..][0..record_len].*, 0) orelse return false;
    }
    return true;
}

fn readTracks(gpa: std.mem.Allocator, data: []const u8) error{OutOfMemory}!Tracks {
    var tracks: Tracks = try .allocate(gpa, 1, channel_count);
    for (0..channel_count) |voice| for (tracks.track(0, voice), 0..) |*cell, row| {
        cell.* = Cell.decode(data[(row * channel_count + voice) * record_len ..][0..record_len].*, @intCast(voice)).?;
    };
    return tracks;
}

pub fn resourceRequests(gpa: std.mem.Allocator, path: []const u8, data: []const u8) ![]fmt.ResourceRequest {
    if (!validSong(data)) return gpa.alloc(fmt.ResourceRequest, 0);
    const stem = fmt.stemOf(fmt.basenameOf(path));
    const lower = try gpa.print("{s}.ins", .{stem});
    defer gpa.free(lower);
    const upper = try gpa.print("{s}.INS", .{stem});
    defer gpa.free(upper);
    const requests = try gpa.alloc(fmt.ResourceRequest, 1);
    errdefer gpa.free(requests);
    requests[0] = try .init(gpa, path, bank_resource, &.{ lower, upper });
    return requests;
}

const Song = struct {
    patches: [channel_count]protrack.Patch,
    tracks: Tracks,

    pub const config: protrack.Config = .{ .rows = rows, .silence_before_note = false };

    pub fn cell(self: *const Song, pattern: u8, voice: u8, row: u16) ?protrack.Cell {
        const stored = self.tracks.cellAt(pattern, voice, row) orelse return null;
        return .{ .note = stored.note, .instrument = stored.instrument };
    }

    pub fn instrument(self: *const Song, index: u8) protrack.Instrument {
        return .{ .patch = if (index < channel_count) self.patches[index] else .{} };
    }
};

const Source = protrack.Source(Song, .{
    .format_name = format_name,
    .instrument_count = channel_count,
    .max_patterns = 1,
    .columns = &.{.note},
    .width = 4,
    .inst_digits = .hex,
});

pub fn load(gpa: std.mem.Allocator, data: []const u8, ctx: fmt.LoadContext) !?fmt.MusicSource {
    if (!validSong(data)) return null;
    const bank = ctx.resource(bank_resource) orelse return error.MissingResource;
    if (bank.len != bank_len) return error.InvalidAdtrackBank;
    var r: std.Io.Reader = .fixed(bank);
    var patches: [channel_count]protrack.Patch = undefined;
    for (&patches) |*patch| {
        const instrument = r.takeStruct(Instrument, .little) catch return error.InvalidAdtrackBank;
        patch.* = instrument.patch();
    }
    var tracks = try readTracks(gpa, data);
    errdefer tracks.deinit(gpa);
    const self = try Source.create(gpa, .{ .patches = patches, .tracks = tracks }, .init(&.{0}, 1, 0), 1, .{
        .sample_rate = ctx.sample_rate,
        .clock = .{ .fixed = 0 },
        .speed = 3,
    }) orelse return error.InvalidAdtrack;
    return self.start(ctx.chip);
}

// --- tests -------------------------------------------------------------------

const test_operator: Operator = .{
    .amplitude_modulation = 0,
    .vibrato = 1,
    .sustaining = 1,
    .key_scaling = 0,
    .multiplier = 0,
    .key_scale_level = 1,
    .level = 12,
    .attack = 15,
    .decay = 3,
    .release = 7,
    .sustain = 5,
    .feedback = 3,
    .waveform = 2,
};

fn testBank() [bank_len]u8 {
    var bank: [bank_len]u8 = undefined;
    var w: std.Io.Writer = .fixed(&bank);
    for (0..channel_count) |_| w.writeStruct(Instrument{ .modulator = test_operator, .carrier = test_operator }, .little) catch unreachable;
    return bank;
}

fn testSong(buf: *[song_len]u8, notes: []const struct { row: u16, voice: u8 = 0, text: *const [3]u8 }) []const u8 {
    @memset(buf, 0);
    for (notes) |n| buf[(@as(usize, n.row) * channel_count + n.voice) * record_len ..][0..3].* = n.text.*;
    return buf;
}

test "Adlib Tracker songs need an exact size, valid notes and their instrument file" {
    const gpa = std.testing.allocator;
    const ctx: fmt.LoadContext = .{ .sample_rate = 44100, .chip = fmt.noop_chip };
    const buf = try gpa.create([song_len]u8);
    defer gpa.destroy(buf);
    try std.testing.expect((try load(gpa, "ObsM", ctx)) == null);
    try std.testing.expect((try load(gpa, testSong(buf, &.{.{ .row = 4, .text = "H-\x03" }}), ctx)) == null);
    try std.testing.expect((try load(gpa, testSong(buf, &.{.{ .row = 4, .text = "\x00#\x03" }}), ctx)) == null);
    const song = testSong(buf, &.{});
    try std.testing.expectError(error.MissingResource, load(gpa, song, ctx));
    const bank = testBank();
    try std.testing.expectError(error.InvalidAdtrackBank, load(gpa, song, .{ .sample_rate = 44100, .chip = fmt.noop_chip, .resources = &.{.{ .name = bank_resource, .data = bank[0..100] }} }));
    const requests = try resourceRequests(gpa, "music/song1.sng", song);
    defer {
        for (requests) |request| request.deinit(gpa);
        gpa.free(requests);
    }
    try std.testing.expectEqual(@as(usize, 1), requests.len);
    try std.testing.expectEqualStrings("music/song1.ins", requests[0].paths[0]);
    try std.testing.expectEqualStrings("music/song1.INS", requests[0].paths[1]);
    const none = try resourceRequests(gpa, "music/other.sng", "ObsM");
    defer gpa.free(none);
    try std.testing.expectEqual(@as(usize, 0), none.len);
}

test "Adlib Tracker releases on every blank row and uses the channel instrument" {
    const gpa = std.testing.allocator;
    const buf = try gpa.create([song_len]u8);
    defer gpa.destroy(buf);
    const bank = testBank();
    var rec: fmt.TestChip = .{};
    const song = testSong(buf, &.{
        .{ .row = 0, .voice = 2, .text = "C#\x04" },
        .{ .row = 1, .voice = 2, .text = "E \x04" },
    });
    const src = (try load(gpa, song, .{ .sample_rate = 44100, .chip = rec.chip(), .resources = &.{.{ .name = bank_resource, .data = &bank }} })).?;
    defer src.deinit(gpa);
    try std.testing.expectEqual(1, rec.writes);
    try std.testing.expectEqual(44100 * rows * 3 * 5 / 91, src.durationFrames().?);
    try std.testing.expect(src.views().pattern.?.effectLexicon == null);
    try std.testing.expectEqual(@as(u64, 2423), src.step(rec.chip()).frames);
    try std.testing.expectEqual(@as(u8, 0x61), rec.regs[0x22]);
    try std.testing.expectEqual(@as(u8, 0x4c), rec.regs[0x45]);
    try std.testing.expectEqual(@as(u8, 0xf3), rec.regs[0x65]);
    try std.testing.expectEqual(@as(u8, 0x75), rec.regs[0x85]);
    try std.testing.expectEqual(@as(u8, 0x06), rec.regs[0xc2]);
    try std.testing.expectEqual(@as(u8, 0x6b), rec.regs[0xa2]);
    try std.testing.expectEqual(@as(u8, 0x31), rec.regs[0xb2]);
    for (0..3) |_| _ = src.step(rec.chip());
    try std.testing.expectEqual(@as(u8, 0xb0), rec.regs[0xa2]);
    for (0..3) |_| _ = src.step(rec.chip());
    try std.testing.expectEqual(@as(u8, 0x11), rec.regs[0xb2]);
    const pv = src.views().pattern.?;
    try std.testing.expectEqual(@as(u16, 1000), pv.rows_per_pattern);
    const cell = pv.cell(pv.ctx, 0, 0, 2);
    try std.testing.expectEqual(view.Note{ .pitch = .{ .semitone = 1, .octave = 4 } }, cell.note);
    try std.testing.expect(pv.cell(pv.ctx, 0, 2, 2).note == .none);
}
