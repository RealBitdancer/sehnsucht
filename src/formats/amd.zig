//
// Copyright (c) 2026 Bitdancer (github.com/RealBitdancer).
// SPDX-License-Identifier: MIT
//

const std = @import("std");
const fmt = @import("../format.zig");
const view = @import("../view.zig");
const binary = @import("../binary.zig");
const cp437 = @import("../cp437.zig");
const protrack = @import("../protrack.zig");

pub const format_name = "AMD";
pub const invalid_file = fmt.invalidFile(error.InvalidAmd, "AMUSIC");
pub const extensions = &.{ ".amd", ".xms" };
pub const visualizer_name = protrack.visualizer_name;
pub const view_caps = view.ViewCaps.forSource(Source);
pub const format = fmt.Format.init(@This());

const channel_count = protrack.channel_count;
const rows_per_pattern = protrack.rows_per_pattern;
const max_patterns = 64;
const max_tracks = max_patterns * channel_count;
const instrument_count = 26;
const order_capacity = 128;
const name_len = 23;
const title_len = 24;
const cell_len = 3;
const jump_marker = protrack.jump_marker;
const empty_run = 0x80;
const unpacked_version = 0x10;
const signatures = [_]*const [9]u8{ "<o\xefQU\xeeRoR", "MaDoKaN96" };

const default_tempo = 50;
const max_speed = 31;
const max_note = protrack.max_note;
const max_level = protrack.max_level;
const operator_volume_step = 7;

const volume_curve = [64]u8{
    0x00, 0x00, 0x00, 0x01, 0x01, 0x02, 0x02, 0x03,
    0x03, 0x04, 0x04, 0x05, 0x05, 0x06, 0x06, 0x07,
    0x07, 0x08, 0x09, 0x09, 0x0a, 0x0a, 0x0b, 0x0c,
    0x0c, 0x0d, 0x0e, 0x0e, 0x0f, 0x10, 0x10, 0x11,
    0x12, 0x13, 0x14, 0x14, 0x15, 0x16, 0x17, 0x18,
    0x19, 0x1a, 0x1b, 0x1c, 0x1d, 0x1e, 0x1f, 0x21,
    0x22, 0x23, 0x25, 0x26, 0x28, 0x29, 0x2b, 0x2d,
    0x2e, 0x30, 0x32, 0x35, 0x37, 0x3a, 0x3c, 0x3f,
};

fn plainText(comptime len: usize, raw: *const [len]u8) cp437.Text(len) {
    var plain = raw.*;
    std.mem.replaceScalar(u8, &plain, 0xff, ' ');
    return .init(binary.text(&plain));
}

const Instrument = extern struct {
    name: [name_len]u8,
    patch: protrack.Patch,
};

const Header = extern struct {
    title: [title_len]u8,
    author: [title_len]u8,
    instruments: [instrument_count]Instrument,
    order_len: u8,
    last_pattern: u8,
    order: [order_capacity]u8,
    signature: [9]u8,
    version: u8,

    comptime {
        if (@sizeOf(Header) != 1072) @compileError("Header must match the on-disk layout");
    }

    fn signed(self: *const Header) bool {
        for (signatures) |signature| {
            if (std.mem.eql(u8, &self.signature, signature)) return true;
        }
        return false;
    }

    fn patternCount(self: *const Header) u16 {
        return @as(u16, self.last_pattern) + 1;
    }

    fn validate(self: *const Header) error{InvalidAmd}!void {
        if (self.order_len == 0 or self.order_len > order_capacity or self.patternCount() > max_patterns) return error.InvalidAmd;
        for (self.order[0..self.order_len]) |entry| {
            if ((entry & 0x7f) >= max_patterns) return error.InvalidAmd;
        }
    }
};

const Command = enum(u4) {
    arpeggio,
    slide_up,
    slide_down,
    operator_volume,
    volume,
    position_jump,
    pattern_break,
    speed,
    tone_portamento,
    extended,
    _,

    fn describe(self: Command, sub: u8) []const u8 {
        return switch (self) {
            .arpeggio => "arpeggio",
            .slide_up => "pitch up",
            .slide_down => "pitch down",
            .operator_volume => "carrier or modulator volume",
            .volume => "volume",
            .position_jump => "order jump",
            .pattern_break => "pattern break",
            .speed => "speed or tempo",
            .tone_portamento => "portamento",
            .extended => switch (sub) {
                0 => "tremolo depth",
                1 => "vibrato depth",
                2 => "volume slide up",
                3 => "volume slide down",
                4 => "fine volume up",
                5 => "fine volume down",
                6 => "fine pitch up",
                7 => "fine pitch down",
                8 => "pattern delay",
                else => "extended",
            },
            _ => "",
        };
    }
};

const Cell = struct {
    note: u7 = 0,
    instrument: u5 = 0,
    command: Command = .arpeggio,
    param: u7 = 0,

    fn decode(bytes: [cell_len]u8) Cell {
        const semitone = bytes[2] >> 4;
        return .{
            .note = if (semitone == 0) 0 else @intCast(@min(((bytes[2] >> 1) & 7) * 12 + semitone, max_note)),
            .instrument = @intCast(bytes[1] >> 4 | (bytes[2] & 1) << 4),
            .command = @fromBackingInt(@as(u4, @truncate(bytes[1]))),
            .param = @truncate(bytes[0]),
        };
    }

    fn effect(self: Cell) protrack.Effect {
        const tens: u8 = self.param / 10;
        const units: u8 = self.param % 10;
        return switch (self.command) {
            .arpeggio => if (self.param == 0) .none else .{ .arpeggio = .{ tens, units } },
            .slide_up => .{ .slide_up = self.param },
            .slide_down => .{ .slide_down = self.param },
            .operator_volume => if (tens != 0)
                .{ .carrier_volume = @min(tens * operator_volume_step, max_level) }
            else
                .{ .modulator_volume = units * operator_volume_step },
            .volume => .{ .output_volume = if (self.param < volume_curve.len) volume_curve[self.param] else max_level },
            .position_jump => .{ .position_jump = self.param },
            .pattern_break => .{ .pattern_break = self.param },
            .speed => if (self.param >= 1 and self.param <= max_speed) .{ .speed = self.param } else .{ .tempo = self.param },
            .tone_portamento => .{ .tone_portamento = self.param },
            .extended => switch (tens) {
                0 => .{ .tremolo_depth = units != 0 },
                1 => .{ .vibrato_depth = units != 0 },
                2 => .{ .volume_slide = .{ .up = units } },
                3 => .{ .volume_slide = .{ .down = units } },
                4 => .{ .fine_volume_up = units },
                5 => .{ .fine_volume_down = units },
                6 => .{ .fine_slide_up = units },
                7 => .{ .fine_slide_down = units },
                8 => .{ .pattern_delay = units },
                else => .none,
            },
            _ => .none,
        };
    }

    pub fn display(self: Cell) view.Cell {
        var out: view.Cell = .{ .note = protrack.noteView(self.note) };
        if (self.instrument != 0) out.instrument = self.instrument;
        if (self.command != .arpeggio or self.param != 0) out.effects[0] = .{
            .cmd = '0' + @as(u8, @backingInt(self.command)),
            .param = @as(u16, self.param / 10) << 4 | self.param % 10,
        };
        return out;
    }
};

const Tracks = protrack.Tracks(Cell, rows_per_pattern);

fn readUnpacked(gpa: std.mem.Allocator, body: []const u8, patterns: u8) error{ OutOfMemory, InvalidAmd }!Tracks {
    const count = @as(usize, patterns) * channel_count * rows_per_pattern;
    if (body.len < count * cell_len) return error.InvalidAmd;
    var tracks: Tracks = .sequential(channel_count);
    tracks.cells = try gpa.alloc(Cell, count);
    for (0..count) |i| {
        const voice = i % channel_count;
        const row = i / channel_count % rows_per_pattern;
        const pattern = i / (channel_count * rows_per_pattern);
        tracks.cells[(pattern * channel_count + voice) * rows_per_pattern + row] = .decode(body[i * cell_len ..][0..cell_len].*);
    }
    return tracks;
}

const PackedLayout = struct {
    const TrackSet = std.StaticBitSet(max_tracks);

    remaining: TrackSet = .empty,
    played: TrackSet = .empty,

    fn init(assignments: []const [channel_count]?u16, order: []const u8) PackedLayout {
        var layout: PackedLayout = .{};
        for (assignments, 0..) |pattern, p| {
            const played = std.mem.findScalar(u8, order, @intCast(p)) != null;
            for (pattern) |slot| {
                const index = slot orelse continue;
                layout.remaining.set(index);
                if (played) layout.played.set(index);
            }
        }
        return layout;
    }
};

fn unusedTrackSize(data: []const u8, next: usize) ?usize {
    const RowCounts = @Int(.unsigned, rows_per_pattern + 1);
    var reachable: [rows_per_pattern * cell_len + 1]RowCounts = @splat(0);
    reachable[0] = 1;
    for (0..reachable.len) |pos| {
        if (pos + 2 > data.len) break;
        const counts = reachable[pos];
        if (counts == 0) continue;
        if (counts >> rows_per_pattern != 0 and fmt.readU16Le(data, pos) == next) return pos;
        if (pos + cell_len < reachable.len) reachable[pos + cell_len] |= counts << 1;
        const run = data[pos] & 0x7f;
        if (data[pos] & empty_run != 0 and run > 0 and run <= rows_per_pattern and pos + 1 < reachable.len) {
            reachable[pos + 1] |= counts << @intCast(run);
        }
    }
    return null;
}

fn unpackTracks(cells: []Cell, data: []const u8, count: u16, recovery: ?*PackedLayout) error{InvalidAmd}!usize {
    var reader: std.Io.Reader = .fixed(data);
    @memset(cells, .{});
    var used: usize = 0;
    for (0..count) |_| {
        const index = reader.takeInt(u16, .little) catch return error.InvalidAmd;
        if (index >= max_tracks) return error.InvalidAmd;
        const start = reader.seek;
        used = @max(used, @as(usize, index) + 1);
        const track = cells[@as(usize, index) * rows_per_pattern ..][0..rows_per_pattern];
        var row: usize = 0;
        while (row < rows_per_pattern) {
            const lead = reader.takeByte() catch return error.InvalidAmd;
            if (lead & empty_run != 0) {
                const run = @min(lead & ~@as(u8, empty_run), rows_per_pattern - row);
                @memset(track[row..][0..run], .{});
                row += run;
                continue;
            }
            const rest = reader.takeArray(2) catch return error.InvalidAmd;
            track[row] = .decode(.{ lead, rest[0], rest[1] });
            row += 1;
        }
        if (recovery) |layout| {
            if (layout.remaining.findFirstSet() != index) return error.InvalidAmd;
            layout.remaining.unset(index);
            const next = layout.remaining.findFirstSet() orelse continue;
            if (layout.played.isSet(index) or (reader.peekInt(u16, .little) catch return error.InvalidAmd) == next) continue;
            const size = unusedTrackSize(data[start..], next) orelse return error.InvalidAmd;
            reader.seek = start + size;
            @memset(track, .{});
        }
    }
    return used;
}

fn readPacked(gpa: std.mem.Allocator, body: []const u8, patterns: u8, order: []const u8) error{ OutOfMemory, InvalidAmd }!Tracks {
    var reader: std.Io.Reader = .fixed(body);
    var tracks: Tracks = .{};
    const assignments = tracks.assigned[0..patterns];
    for (assignments) |*pattern| {
        for (pattern) |*slot| {
            const raw = reader.takeInt(u16, .little) catch return error.InvalidAmd;
            slot.* = if (raw < max_tracks) raw else null;
        }
    }
    const count = reader.takeInt(u16, .little) catch return error.InvalidAmd;
    const cells = try gpa.alloc(Cell, max_tracks * rows_per_pattern);
    errdefer gpa.free(cells);
    const used = unpackTracks(cells, reader.buffered(), count, null) catch |err| recover: {
        var layout = PackedLayout.init(assignments, order);
        if (layout.remaining.count() != count) return err;
        break :recover try unpackTracks(cells, reader.buffered(), count, &layout);
    };
    tracks.cells = try gpa.realloc(cells, used * rows_per_pattern);
    return tracks;
}

const Song = struct {
    header: Header,
    tracks: Tracks,

    pub fn cell(self: *const Song, pattern: u8, voice: u8, row: u16) ?protrack.Cell {
        const stored = self.tracks.cellAt(pattern, voice, row) orelse return null;
        return .{ .note = stored.note, .instrument = stored.instrument, .effect = stored.effect() };
    }

    pub fn instrument(self: *const Song, index: u8) protrack.Instrument {
        return .{ .patch = if (index < instrument_count) self.header.instruments[index].patch else .{} };
    }
};

const Source = protrack.Source(Song, .{
    .format_name = format_name,
    .instrument_count = instrument_count,
    .name_len = name_len,
    .title_len = title_len,
    .author_len = title_len,
    .max_patterns = max_patterns,
    .lexicon = lexicon,
});

fn lexicon(cmd: u8, param: u16) view.EffectDesc {
    const command: Command = @fromBackingInt(@as(u4, @truncate(cmd)));
    return .{ .letter = std.fmt.digitToChar(@backingInt(command), .upper), .text = command.describe(@truncate(param >> 4)) };
}

fn nameForExt(ext: []const u8) []const u8 {
    return if (std.ascii.eqlIgnoreCase(ext, ".xms")) "XMS" else "AMD";
}

pub fn labelForPath(path: []const u8) []const u8 {
    return nameForExt(fmt.extensionOf(path));
}

pub fn load(gpa: std.mem.Allocator, data: []const u8, ctx: fmt.LoadContext) !?fmt.MusicSource {
    if (data.len < @sizeOf(Header)) return null;
    const header = std.mem.bytesToValue(Header, data[0..@sizeOf(Header)]);
    if (!header.signed()) return null;
    try header.validate();
    const body = data[@sizeOf(Header)..];
    const patterns: u8 = @intCast(header.patternCount());
    var tracks = try if (header.version == unpacked_version)
        readUnpacked(gpa, body, patterns)
    else
        readPacked(gpa, body, patterns, header.order[0..header.order_len]);
    errdefer tracks.deinit(gpa);
    const order: protrack.Order = .init(&header.order, header.order_len, 0);
    const self = try Source.create(gpa, .{ .header = header, .tracks = tracks }, order, patterns, .{
        .sample_rate = ctx.sample_rate,
        .clock = .hertz,
        .tempo = default_tempo,
    }) orelse return error.InvalidAmd;
    self.label = nameForExt(ctx.ext);
    self.title = plainText(title_len, &header.title);
    self.author = plainText(title_len, &header.author);
    for (&self.names, &header.instruments) |*name, *ins| name.* = plainText(name_len, &ins.name);
    return self.start(ctx.chip);
}

// --- tests -------------------------------------------------------------------

const none = 0xffff;
const solo = [channel_count]u16{ 0, none, none, none, none, none, none, none, none };

fn padded(comptime len: usize, text: []const u8) [len]u8 {
    var out: [len]u8 = @splat(0);
    @memcpy(out[0..text.len], text);
    return out;
}

const test_instrument: Instrument = .{
    .name = padded(name_len, "Bass\xffdrum"),
    .patch = .{
        .modulator = .{ .character = 0x21, .level = 0x8a, .attack_decay = 0xf2, .sustain_release = 0x74, .wave = 1 },
        .carrier = .{ .character = 0x01, .level = 0x45, .attack_decay = 0xf3, .sustain_release = 0x75, .wave = 2 },
        .connection = 0x06,
    },
};

fn testHeader(version: u8, order: []const u8, last_pattern: u8) Header {
    var header = std.mem.zeroes(Header);
    header.title = padded(title_len, "Test tune");
    header.author = padded(title_len, "Tester");
    header.instruments[0] = test_instrument;
    header.order_len = @intCast(order.len);
    @memcpy(header.order[0..order.len], order);
    header.last_pattern = last_pattern;
    header.signature = signatures[0].*;
    header.version = version;
    return header;
}

fn testModule(buf: []u8, header: Header, body: []const u8) []const u8 {
    const head = std.mem.asBytes(&header);
    @memcpy(buf[0..head.len], head);
    @memcpy(buf[head.len..][0..body.len], body);
    return buf[0 .. head.len + body.len];
}

fn cellBytes(octave: u3, semitone: u4, instrument: u5, command: u4, param: u7) [cell_len]u8 {
    return .{ param, @as(u8, instrument & 0xf) << 4 | command, @as(u8, semitone) << 4 | @as(u8, octave) << 1 | instrument >> 4 };
}

const TestRow = struct { u8, [cell_len]u8 };
const TestTrack = struct { index: u16, rows: []const TestRow };

fn packedBody(buf: []u8, assigned: []const [channel_count]u16, tracks: []const TestTrack) ![]const u8 {
    var w: std.Io.Writer = .fixed(buf);
    for (assigned) |pattern| for (pattern) |index| try w.writeInt(u16, index, .little);
    try w.writeInt(u16, @intCast(tracks.len), .little);
    for (tracks) |t| {
        try w.writeInt(u16, t.index, .little);
        var next: u8 = 0;
        for (t.rows) |entry| {
            const row, const bytes = entry;
            if (row > next) try w.writeByte(empty_run | (row - next));
            try w.writeAll(&bytes);
            next = row + 1;
        }
        if (next < rows_per_pattern) try w.writeByte(empty_run | (rows_per_pattern - next));
    }
    return w.buffered();
}

fn loadPacked(gpa: std.mem.Allocator, rec: *fmt.TestChip, order: []const u8, assigned: []const [channel_count]u16, tracks: []const TestTrack) !fmt.MusicSource {
    var body_buf: [4096]u8 = undefined;
    var file_buf: [8192]u8 = undefined;
    const body = try packedBody(&body_buf, assigned, tracks);
    const data = testModule(&file_buf, testHeader(0x11, order, @intCast(assigned.len - 1)), body);
    return (try load(gpa, data, .{ .sample_rate = 44100, .chip = rec.chip(), .ext = ".amd" })).?;
}

fn stepTimes(src: fmt.MusicSource, chip: fmt.Chip, count: usize) void {
    for (0..count) |_| _ = src.step(chip);
}

test "AMD declines foreign data and rejects claimed modules with impossible orders" {
    const gpa = std.testing.allocator;
    const ctx: fmt.LoadContext = .{ .sample_rate = 44100, .chip = fmt.noop_chip };
    var buf: [2048]u8 = undefined;
    try std.testing.expect((try load(gpa, "AMD", ctx)) == null);
    var foreign = testHeader(0x11, &.{0}, 0);
    foreign.signature = padded(9, "NotAMusic");
    try std.testing.expect((try load(gpa, testModule(&buf, foreign, &.{}), ctx)) == null);
    try std.testing.expectError(error.InvalidAmd, load(gpa, testModule(&buf, testHeader(0x11, &.{}, 0), &.{}), ctx));
    try std.testing.expectError(error.InvalidAmd, load(gpa, testModule(&buf, testHeader(0x11, &.{ 0, 0x40 }, 0), &.{}), ctx));
    try std.testing.expectError(error.InvalidAmd, load(gpa, testModule(&buf, testHeader(0x11, &.{0}, 64), &.{}), ctx));
    var body: [32]u8 = undefined;
    const empty = try packedBody(&body, &.{solo}, &.{});
    try std.testing.expectError(error.InvalidAmd, load(gpa, testModule(&buf, testHeader(0x11, &.{ 0x81, 0x80 }, 0), empty), ctx));

    var xms = testHeader(0x11, &.{0}, 0);
    xms.signature = signatures[1].*;
    var rec: fmt.TestChip = .{};
    const src = (try load(gpa, testModule(&buf, xms, empty), .{ .sample_rate = 44100, .chip = rec.chip(), .ext = ".xms" })).?;
    defer src.deinit(gpa);
    try std.testing.expectEqualStrings("XMS", src.info().format_name);
    try std.testing.expectEqual(@as(u8, 0x20), rec.regs[0x01]);
    try std.testing.expectEqual(@as(u64, 882), src.step(rec.chip()).frames);
    try std.testing.expectEqual(@as(u8, 0), rec.regs[0xb0]);
}

test "AMD rejects short pattern data and out-of-range stored track numbers" {
    const gpa = std.testing.allocator;
    const short: [rows_per_pattern * channel_count * cell_len - 1]u8 = @splat(0);
    try std.testing.expectError(error.InvalidAmd, readUnpacked(gpa, &short, 1));

    var buf: [64]u8 = undefined;
    const body = try packedBody(&buf, &.{solo}, &.{.{ .index = 0, .rows = &.{.{ 0, cellBytes(4, 1, 1, 0, 0) }} }});
    for (0..body.len) |end| try std.testing.expectError(error.InvalidAmd, readPacked(gpa, body[0..end], 1, &.{0}));
    const invalid = try packedBody(&buf, &.{solo}, &.{.{ .index = max_tracks, .rows = &.{} }});
    try std.testing.expectError(error.InvalidAmd, readPacked(gpa, invalid, 1, &.{0}));
}

test "AMD recovers a high-bit parameter only in an unused track before a known track" {
    const gpa = std.testing.allocator;
    var buf: [96]u8 = undefined;
    var second = solo;
    second[0] = 1;
    var third = solo;
    third[0] = 2;
    const body = try packedBody(&buf, &.{ solo, second, third }, &.{
        .{ .index = 0, .rows = &.{.{ 0, cellBytes(3, 1, 1, 0, 0) }} },
        .{ .index = 1, .rows = &.{.{ 51, .{ 0xbf, 0x35, 0x37 } }} },
        .{ .index = 2, .rows = &.{.{ 0, cellBytes(4, 1, 1, 0, 0) }} },
    });
    var tracks = try readPacked(gpa, body, 3, &.{2});
    defer tracks.deinit(gpa);
    try std.testing.expectEqual(@as(u7, 37), tracks.cellAt(0, 0, 0).?.note);
    try std.testing.expectEqual(@as(u7, 49), tracks.cellAt(2, 0, 0).?.note);
    try std.testing.expectError(error.InvalidAmd, readPacked(gpa, body, 3, &.{ 1, 2 }));
    try std.testing.expectError(error.InvalidAmd, readPacked(gpa, body[0 .. body.len - 1], 3, &.{2}));
}

test "AMD plays a note with the instrument patch, levels and frequency" {
    const gpa = std.testing.allocator;
    var rec: fmt.TestChip = .{};
    const src = try loadPacked(gpa, &rec, &.{0}, &.{solo}, &.{.{ .index = 0, .rows = &.{.{ 0, cellBytes(4, 1, 1, 0, 0) }} }});
    defer src.deinit(gpa);
    try std.testing.expectEqual(@as(u64, 882), src.step(rec.chip()).frames);
    const expected = [_][2]u8{
        .{ 0x20, 0x21 }, .{ 0x23, 0x01 }, .{ 0x60, 0xf2 }, .{ 0x63, 0xf3 }, .{ 0x80, 0x74 }, .{ 0x83, 0x75 },
        .{ 0xe0, 0x01 }, .{ 0xe3, 0x02 }, .{ 0xc0, 0x06 }, .{ 0x40, 0x8a }, .{ 0x43, 0x45 }, .{ 0xa0, 0x54 },
        .{ 0xb0, 0x31 },
    };
    for (expected) |pair| try std.testing.expectEqual(pair[1], rec.regs[pair[0]]);
    const slot = src.channelState().?.slots[0];
    try std.testing.expectEqual(@as(u16, 1), slot.instrument);
    try std.testing.expect(slot.keyed);
    try std.testing.expectEqual(@as(u8, 58), slot.vol_car);
    try std.testing.expectEqual(@as(u8, 53), slot.vol_mod);
    const head = src.playhead().?;
    try std.testing.expectEqual(@as(u16, 6), head.speed);
    try std.testing.expectEqual(@as(u16, 50), head.tempo);
    try std.testing.expectEqual(@as(u16, 1), head.last_instrument);
}

test "AMD tempo commands switch between hertz rates and the 18.2 Hz timer" {
    const gpa = std.testing.allocator;
    var rec: fmt.TestChip = .{};
    const src = try loadPacked(gpa, &rec, &.{0}, &.{.{ 0, 1, none, none, none, none, none, none, none }}, &.{
        .{ .index = 0, .rows = &.{ .{ 0, cellBytes(0, 0, 0, 7, 1) }, .{ 1, cellBytes(0, 0, 0, 7, 0) } } },
        .{ .index = 1, .rows = &.{.{ 0, cellBytes(0, 0, 0, 7, 70) }} },
    });
    defer src.deinit(gpa);
    try std.testing.expectEqual(@as(u64, 630), src.step(rec.chip()).frames);
    try std.testing.expectEqual(@as(u16, 1), src.playhead().?.speed);
    try std.testing.expectEqual(@as(u64, 2423), src.step(rec.chip()).frames);
    try std.testing.expectEqual(@as(u16, 0), src.playhead().?.tempo);
}

test "AMD volume commands follow the AMUSIC curve and slides run every fourth tick" {
    const gpa = std.testing.allocator;
    var rec: fmt.TestChip = .{};
    const src = try loadPacked(gpa, &rec, &.{0}, &.{solo}, &.{.{ .index = 0, .rows = &.{
        .{ 0, cellBytes(4, 1, 1, 4, 30) },
        .{ 1, cellBytes(0, 0, 0, 9, 32) },
        .{ 2, cellBytes(0, 0, 0, 9, 54) },
        .{ 3, cellBytes(0, 0, 0, 3, 50) },
        .{ 4, cellBytes(0, 0, 0, 3, 5) },
    } }});
    defer src.deinit(gpa);
    _ = src.step(rec.chip());
    try std.testing.expectEqual(@as(u8, 0x6f), rec.regs[0x43]);
    stepTimes(src, rec.chip(), 8);
    try std.testing.expectEqual(@as(u8, 0x71), rec.regs[0x43]);
    try std.testing.expectEqual(@as(u8, 0x8c), rec.regs[0x40]);
    stepTimes(src, rec.chip(), 4);
    try std.testing.expectEqual(@as(u8, 0x77), rec.regs[0x43]);
    try std.testing.expectEqual(@as(u8, 0x8e), rec.regs[0x40]);
    stepTimes(src, rec.chip(), 6);
    try std.testing.expectEqual(@as(u8, 0x5c), rec.regs[0x43]);
    stepTimes(src, rec.chip(), 6);
    try std.testing.expectEqual(@as(u8, 0x9c), rec.regs[0x40]);
}

test "AMD arpeggios cycle per tick and pitch slides cross octaves" {
    const gpa = std.testing.allocator;
    var rec: fmt.TestChip = .{};
    const src = try loadPacked(gpa, &rec, &.{0}, &.{solo}, &.{.{ .index = 0, .rows = &.{
        .{ 0, cellBytes(4, 1, 1, 0, 47) },
        .{ 1, cellBytes(0, 0, 0, 1, 20) },
        .{ 2, cellBytes(0, 0, 0, 2, 30) },
    } }});
    defer src.deinit(gpa);
    const expected = [_][2]u8{ .{ 0x54, 0x31 }, .{ 0xb0, 0x31 }, .{ 0x02, 0x32 }, .{ 0x54, 0x31 } };
    for (expected) |pair| {
        _ = src.step(rec.chip());
        try std.testing.expectEqual(pair[0], rec.regs[0xa0]);
        try std.testing.expectEqual(pair[1], rec.regs[0xb0]);
    }
    stepTimes(src, rec.chip(), 4);
    try std.testing.expectEqual(@as(u8, 0x68), rec.regs[0xa0]);
    stepTimes(src, rec.chip(), 9);
    try std.testing.expectEqual(@as(u8, 0xa8), rec.regs[0xa0]);
    try std.testing.expectEqual(@as(u8, 0x2e), rec.regs[0xb0]);
}

test "AMD tone portamento glides to the new note without striking it" {
    const gpa = std.testing.allocator;
    var rec: fmt.TestChip = .{};
    const src = try loadPacked(gpa, &rec, &.{0}, &.{solo}, &.{.{ .index = 0, .rows = &.{
        .{ 0, cellBytes(4, 1, 1, 0, 0) },
        .{ 1, cellBytes(4, 3, 0, 8, 40) },
    } }});
    defer src.deinit(gpa);
    stepTimes(src, rec.chip(), 7);
    try std.testing.expectEqual(@as(u8, 0x54), rec.regs[0xa0]);
    _ = src.step(rec.chip());
    try std.testing.expectEqual(@as(u8, 0x7c), rec.regs[0xa0]);
    _ = src.step(rec.chip());
    try std.testing.expectEqual(@as(u8, 0x81), rec.regs[0xa0]);
    try std.testing.expectEqual(@as(u8, 0x31), rec.regs[0xb0]);
}

test "AMD pattern breaks, pattern delays and depth bits" {
    const gpa = std.testing.allocator;
    var rec: fmt.TestChip = .{};
    const src = try loadPacked(gpa, &rec, &.{ 0, 1 }, &.{
        .{ 0, 1, 2, 3, none, none, none, none, none },
        @splat(none),
    }, &.{
        .{ .index = 0, .rows = &.{.{ 0, cellBytes(0, 0, 0, 9, 82) }} },
        .{ .index = 1, .rows = &.{.{ 0, cellBytes(0, 0, 0, 6, 10) }} },
        .{ .index = 2, .rows = &.{.{ 0, cellBytes(0, 0, 0, 9, 1) }} },
        .{ .index = 3, .rows = &.{.{ 0, cellBytes(0, 0, 0, 9, 11) }} },
    });
    defer src.deinit(gpa);
    _ = src.step(rec.chip());
    try std.testing.expectEqual(@as(u8, 0xc0), rec.regs[0xbd]);
    stepTimes(src, rec.chip(), 17);
    try std.testing.expectEqual(@as(u16, 0), src.playhead().?.order);
    _ = src.step(rec.chip());
    const head = src.playhead().?;
    try std.testing.expectEqual(@as(u16, 1), head.order);
    try std.testing.expectEqual(@as(u16, 10), head.row);
    try std.testing.expectEqual(@as(u16, 1), head.pattern);
}

test "AMD row timing matches playback through fractional rates, delayed rows and a pattern break" {
    const gpa = std.testing.allocator;
    var rec: fmt.TestChip = .{};
    const src = try loadPacked(gpa, &rec, &.{ 0, 1 }, &.{
        .{ 0, 1, none, none, none, none, none, none, none },
        .{ 2, 3, none, none, none, none, none, none, none },
    }, &.{
        .{ .index = 0, .rows = &.{ .{ 0, cellBytes(0, 0, 0, 7, 71) }, .{ 1, cellBytes(0, 0, 0, 7, 3) } } },
        .{ .index = 1, .rows = &.{ .{ 1, cellBytes(0, 0, 0, 9, 82) }, .{ 2, cellBytes(0, 0, 0, 6, 13) } } },
        .{ .index = 2, .rows = &.{ .{ 13, cellBytes(0, 0, 0, 7, 0) }, .{ 14, cellBytes(0, 0, 0, 7, 67) } } },
        .{ .index = 3, .rows = &.{.{ 15, cellBytes(0, 0, 0, 5, 0) }} },
    });
    defer src.deinit(gpa);
    const duration = src.durationFrames().?;
    try std.testing.expectEqual(1, rec.writes);
    try std.testing.expectEqual(duration, fmt.measureByStepping(src, fmt.noop_chip, 44100).?);
    try std.testing.expectEqual(duration, src.durationFrames().?);
}

test "AMD reports the loop after the last row and restarts at the jump target" {
    const gpa = std.testing.allocator;
    const Case = struct { order: []const u8, rows: []const TestRow, steps: usize };
    const cases = [_]Case{
        .{ .order = &.{ 0, 0x80 }, .rows = &.{.{ 0, cellBytes(0, 0, 0, 7, 2) }}, .steps = 128 },
        .{ .order = &.{ 0, 0x82, 0x81 }, .rows = &.{.{ 0, cellBytes(0, 0, 0, 7, 1) }}, .steps = 64 },
        .{ .order = &.{0}, .rows = &.{ .{ 0, cellBytes(0, 0, 0, 7, 1) }, .{ 1, cellBytes(0, 0, 0, 5, 0) } }, .steps = 2 },
    };
    for (cases) |case| {
        var rec: fmt.TestChip = .{};
        const tracks = [_]TestTrack{.{ .index = 0, .rows = case.rows }};
        const probe = try loadPacked(gpa, &rec, case.order, &.{solo}, &tracks);
        defer probe.deinit(gpa);
        try std.testing.expectEqual(case.steps * 882, probe.durationFrames().?);
        try std.testing.expectEqual(probe.durationFrames(), fmt.measureByStepping(probe, fmt.noop_chip, 44100));
        const src = try loadPacked(gpa, &rec, case.order, &.{solo}, &tracks);
        defer src.deinit(gpa);
        for (1..case.steps) |_| try std.testing.expect(!src.step(rec.chip()).done);
        try std.testing.expect(src.step(rec.chip()).done);
        _ = src.step(rec.chip());
        try std.testing.expectEqual(@as(u16, 0), src.playhead().?.order);
        try std.testing.expectEqual(@as(u16, 0), src.playhead().?.row);
    }
}

test "AMD unpacked modules feed the pattern, order and instrument views" {
    const gpa = std.testing.allocator;
    var body: [rows_per_pattern * channel_count * cell_len]u8 = @splat(0);
    body[0..cell_len].* = cellBytes(4, 1, 1, 0, 0);
    body[(2 * channel_count + 4) * cell_len ..][0..cell_len].* = cellBytes(3, 11, 17, 9, 34);
    var buf: [2048 + body.len]u8 = undefined;
    var rec: fmt.TestChip = .{};
    const src = (try load(gpa, testModule(&buf, testHeader(unpacked_version, &.{ 0, 0x80 }, 0), &body), .{ .sample_rate = 44100, .chip = rec.chip(), .ext = ".amd" })).?;
    defer src.deinit(gpa);
    _ = src.step(rec.chip());
    try std.testing.expectEqual(@as(u8, 0x54), rec.regs[0xa0]);

    const pv = src.views().pattern.?;
    try std.testing.expectEqual(@as(u16, 1), pv.num_patterns);
    try std.testing.expectEqual(view.Note{ .pitch = .{ .semitone = 0, .octave = 4 } }, pv.cell(pv.ctx, 0, 0, 0).note);
    try std.testing.expectEqual(@as(u16, rec.regs[0xa0]) | @as(u16, rec.regs[0xb0] & 3) << 8, pv.fnum_notes[0]);
    const cell = pv.cell(pv.ctx, 0, 2, 4);
    try std.testing.expectEqual(view.Note{ .pitch = .{ .semitone = 10, .octave = 3 } }, cell.note);
    try std.testing.expectEqual(@as(?u16, 17), cell.instrument);
    try std.testing.expectEqual(view.Effect{ .cmd = '9', .param = 0x34 }, cell.effects[0]);
    const desc = pv.effectLexicon.?(pv.ctx, cell.effects[0].cmd, cell.effects[0].param);
    try std.testing.expectEqual(@as(?u8, '9'), desc.letter);
    try std.testing.expectEqualStrings("volume slide down", desc.text);
    try std.testing.expectEqual(view.Cell{}, pv.cell(pv.ctx, 0, 3, 4));
    try std.testing.expectEqual(view.Cell{}, pv.cell(pv.ctx, 5, 0, 0));

    const ov = src.views().order.?;
    try std.testing.expectEqual(@as(u16, 2), ov.len);
    try std.testing.expectEqual(view.OrderEntry{ .kind = .pattern, .pattern = 0 }, ov.entry(ov.ctx, 0));
    try std.testing.expectEqual(view.OrderEntry{ .kind = .jump, .jump_to = 0 }, ov.entry(ov.ctx, 1));

    const bank = src.views().instruments.?;
    try std.testing.expectEqual(@as(u16, 27), bank.count);
    try std.testing.expect(bank.get(bank.ctx, 0).patch == .empty);
    try std.testing.expect(bank.get(bank.ctx, 2).patch == .empty);
    const bass = bank.get(bank.ctx, 1);
    try std.testing.expectEqualStrings("Bass drum", bass.name);
    try std.testing.expectEqual(@as(u6, 10), bass.opl().ops[0].level);
    try std.testing.expectEqual(@as(u6, 5), bass.opl().ops[1].level);
    try std.testing.expectEqual(@as(u3, 3), bass.opl().feedback);
    try std.testing.expect(!bass.opl().additive);

    const track = src.info();
    try std.testing.expectEqualStrings("Test tune", track.title.?);
    try std.testing.expect(track.title_embedded);
    try std.testing.expectEqualStrings("Tester", track.artist.?);
    try std.testing.expectEqualStrings("AMD", track.format_name);
}

test "AMD playlist labels follow the path extension" {
    try std.testing.expectEqualStrings("AMD", labelForPath("tune.amd"));
    try std.testing.expectEqualStrings("XMS", labelForPath("tune.XMS"));
    try std.testing.expectEqualStrings("XMS", labelForPath("http://x/TUNE.XMS"));
}
