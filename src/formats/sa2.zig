//
// Copyright (c) 2026 Bitdancer (github.com/RealBitdancer).
// SPDX-License-Identifier: MIT
//

const std = @import("std");
const fmt = @import("../format.zig");
const view = @import("../view.zig");
const cp437 = @import("../cp437.zig");
const protrack = @import("../protrack.zig");

pub const format_name = "SA2";
pub const invalid_file = fmt.invalidFile(error.InvalidSa2, "Surprise! Adlib Tracker");
pub const extensions = &.{ ".sa2", ".sat" };
pub const visualizer_name = protrack.visualizer_name;
pub const view_caps = view.ViewCaps.forSource(Source);
pub const format = fmt.Format.init(@This());

const channel_count = protrack.channel_count;
const rows_per_pattern = protrack.rows_per_pattern;
const max_patterns = 64;
const max_tracks = max_patterns * channel_count;
const order_capacity = 128;
const signature = "SAdT";
const instrument_count = 31;
const named_instruments = 29;
const name_len = 16;
const title_capacity = named_instruments * (name_len + 1);
const gap_len = 3;
const filler_len = 127;
const table_len = 256;
const max_speed = 0x1f;
const min_tempo = 0x32;
const quote = '"';

const Layout = enum {
    wide_rows,
    narrow_rows,
    tracks,

    fn cellLen(self: Layout) usize {
        return switch (self) {
            .wide_rows => 5,
            .narrow_rows, .tracks => 3,
        };
    }

    fn blockCells(self: Layout) usize {
        return switch (self) {
            .wide_rows, .narrow_rows => rows_per_pattern * channel_count,
            .tracks => rows_per_pattern,
        };
    }

    fn maxBlocks(self: Layout) usize {
        return switch (self) {
            .wide_rows, .narrow_rows => max_patterns,
            .tracks => max_tracks,
        };
    }

    fn slot(self: Layout, index: usize) usize {
        if (self == .tracks) return index;
        const voice = index % channel_count;
        const row = index / channel_count % rows_per_pattern;
        const pattern = index / (channel_count * rows_per_pattern);
        return (pattern * channel_count + voice) * rows_per_pattern + row;
    }
};

const Version = struct {
    note_offset: u8 = 0,
    filler: bool = false,
    arpeggio: bool = true,
    arpeggio_table: bool = true,
    layout: Layout = .wide_rows,
    hertz_tempo: bool = true,
    track_order: bool = false,
    channel_mask: bool = false,
};

const versions = [_]Version{
    .{ .note_offset = 24, .filler = true, .arpeggio = false, .arpeggio_table = false },
    .{ .note_offset = 24, .arpeggio = false, .arpeggio_table = false },
    .{ .note_offset = 12, .arpeggio = false, .arpeggio_table = false },
    .{ .note_offset = 12, .arpeggio_table = false },
    .{ .note_offset = 12 },
    .{},
    .{ .layout = .narrow_rows, .hertz_tempo = false },
    .{ .layout = .tracks, .hertz_tempo = false, .track_order = true },
    .{ .layout = .tracks, .hertz_tempo = false, .track_order = true, .channel_mask = true },
};

const Pair = protrack.ModulatorFirst;

const Registers = extern struct {
    connection: u8,
    character: Pair,
    attack_decay: Pair,
    sustain_release: Pair,
    wave: Pair,
    level: Pair,

    fn patch(self: Registers) protrack.Patch {
        return .fromInterleaved(self, self.connection);
    }
};

const Command = enum(u4) {
    arpeggio = 0x0,
    slide_up = 0x1,
    slide_down = 0x2,
    tone_portamento = 0x3,
    vibrato = 0x4,
    portamento_volume_slide = 0x5,
    vibrato_volume_slide = 0x6,
    release = 0x8,
    volume_slide = 0xa,
    position_jump = 0xb,
    volume = 0xc,
    pattern_break = 0xd,
    speed = 0xf,
    _,

    fn of(byte: u8) Command {
        return @fromBackingInt(@as(u4, @truncate(byte)));
    }

    fn describe(self: Command, param: u8) []const u8 {
        return switch (self) {
            .arpeggio => "arpeggio",
            .slide_up => "pitch up",
            .slide_down => "pitch down",
            .tone_portamento => "portamento",
            .vibrato => "vibrato",
            .portamento_volume_slide => "portamento and volume slide",
            .vibrato_volume_slide => "vibrato and volume slide",
            .release => "release",
            .volume_slide => "volume slide",
            .position_jump => "order jump",
            .volume => "volume",
            .pattern_break => "pattern break",
            .speed => switch (param) {
                0 => "stop",
                1...max_speed => "speed",
                min_tempo...0xff => "tempo",
                else => "",
            },
            _ => "",
        };
    }
};

const Cell = struct {
    note: u8 = 0,
    instrument: u8 = 0,
    command: Command = .arpeggio,
    params: [2]u8 = .{ 0, 0 },

    fn decode(layout: Layout, bytes: [5]u8, note_offset: u8) Cell {
        return switch (layout) {
            .wide_rows => .{
                .note = if (bytes[0] == 0) 0 else bytes[0] +% note_offset,
                .instrument = bytes[1],
                .command = .of(bytes[2]),
                .params = .{ bytes[3], bytes[4] },
            },
            .narrow_rows, .tracks => .{
                .note = bytes[0] >> 1,
                .instrument = (bytes[0] & 1) << 4 | bytes[1] >> 4,
                .command = .of(bytes[1]),
                .params = .{ bytes[2] >> 4, bytes[2] & 0x0f },
            },
        };
    }

    fn param(self: Cell) u8 {
        return (self.params[0] << 4) +% self.params[1];
    }

    fn effect(self: Cell) protrack.Effect {
        const high, const low = self.params;
        const value = self.param();
        const slide: protrack.VolumeSlide = if (high != 0) .{ .up = high } else .{ .down = low };
        return switch (self.command) {
            .arpeggio => if (value == 0) .none else .{ .arpeggio = self.params },
            .slide_up => .{ .slide_up = value },
            .slide_down => .{ .slide_down = value },
            .tone_portamento => .{ .tone_portamento = value },
            .vibrato => .{ .vibrato = if (value == 0) .{} else .{ .speed = high, .depth = low } },
            .portamento_volume_slide => .{ .portamento_volume_slide = slide },
            .vibrato_volume_slide => .{ .vibrato_volume_slide = slide },
            .release => .release,
            .volume_slide => .{ .volume_slide = slide },
            .position_jump => .{ .position_jump = value },
            .volume => .{ .volume = @min(value, protrack.max_level) },
            .pattern_break => .{ .pattern_break = value },
            .speed => switch (value) {
                0 => .stop,
                1...max_speed => .{ .speed = value },
                min_tempo...0xff => .{ .tempo = value },
                else => .none,
            },
            _ => .none,
        };
    }

    pub fn display(self: Cell) view.Cell {
        var out: view.Cell = .{ .note = protrack.noteView(self.note) };
        if (self.instrument != 0) out.instrument = self.instrument;
        if (self.command != .arpeggio or self.param() != 0) out.effects[0] = .{ .cmd = @backingInt(self.command), .param = self.param() };
        return out;
    }
};

const Tracks = protrack.Tracks(Cell, rows_per_pattern);

const RawName = [name_len + 1]u8;

fn nameText(raw: *const RawName) []const u8 {
    return raw[1..][0..@min(raw[0], name_len)];
}

fn quotedTitle(names: *const [named_instruments]RawName) cp437.Text(title_capacity) {
    var joined: [title_capacity]u8 = undefined;
    var len: usize = 0;
    for (names) |*raw| {
        const name = std.mem.trimEnd(u8, nameText(raw), " \x00");
        if (name.len == 0) continue;
        if (len != 0) {
            joined[len] = ' ';
            len += 1;
        }
        @memcpy(joined[len..][0..name.len], name);
        len += name.len;
    }
    const text = joined[0..len];
    const first = std.mem.findScalar(u8, text, quote) orelse return .{};
    const last = std.mem.findScalarLast(u8, text, quote).?;
    if (last == first) return .{};
    return .init(std.mem.trim(u8, text[first + 1 .. last], " "));
}

const Header = struct {
    instruments: [instrument_count]protrack.Instrument,
    names: [named_instruments]RawName,
    order: protrack.Order,
    pattern_count: u8,
    tempo: u16,
    table: ?protrack.ArpeggioTable,
    assigned: [max_patterns][channel_count]?u16,
    active: protrack.ChannelSet,
};

fn readHeader(r: *std.Io.Reader, version: Version) !Header {
    var header: Header = undefined;
    for (&header.instruments) |*ins| {
        const registers = std.mem.bytesToValue(Registers, try r.takeArray(@sizeOf(Registers)));
        ins.* = .{ .patch = registers.patch() };
        if (version.arpeggio) {
            const arpeggio = try r.takeArray(4);
            ins.arpeggio_start = arpeggio[0];
            ins.arpeggio_speed = arpeggio[1];
        }
    }
    for (&header.names) |*name| name.* = (try r.takeArray(name_len + 1)).*;
    _ = try r.takeArray(gap_len);
    const entries = (try r.takeArray(order_capacity)).*;
    if (version.filler) _ = try r.takeArray(filler_len);
    const pattern_count = try r.takeInt(u16, .little);
    const len = try r.takeByte();
    const restart = try r.takeByte();
    if (pattern_count == 0 or pattern_count > max_patterns) return error.InvalidSa2;
    if (len == 0 or len > order_capacity or restart >= len) return error.InvalidSa2;
    for (entries[0..len]) |entry| {
        if (entry >= pattern_count) return error.InvalidSa2;
    }
    header.order = .init(&entries, len, restart);
    header.pattern_count = @intCast(pattern_count);
    const tempo = try r.takeInt(u16, .little);
    header.tempo = if (version.hertz_tempo)
        std.math.cast(u16, @as(u32, tempo) * 125 / 50) orelse return error.InvalidSa2
    else
        tempo;
    if (header.tempo == 0) return error.InvalidSa2;
    header.table = null;
    if (version.arpeggio_table) {
        const values = (try r.takeArray(table_len)).*;
        header.table = .{ .values = values, .commands = (try r.takeArray(table_len)).* };
    }
    header.assigned = Tracks.sequential(channel_count).assigned[0..max_patterns].*;
    if (version.track_order) {
        for (&header.assigned) |*pattern| {
            for (pattern) |*slot| {
                const track = try r.takeByte();
                slot.* = if (track == 0) null else @as(u16, track) - 1;
            }
        }
    }
    header.active = .full;
    if (version.channel_mask) {
        const mask = try r.takeInt(u16, .little);
        for (0..channel_count) |voice| header.active.setValue(voice, mask >> @intCast(15 - voice) & 1 != 0);
    }
    return header;
}

fn readCells(gpa: std.mem.Allocator, body: []const u8, version: Version) error{OutOfMemory}![]Cell {
    const layout = version.layout;
    const cell_len = layout.cellLen();
    const block_len = layout.blockCells() * cell_len;
    const blocks = @min((body.len + block_len - 1) / block_len, layout.maxBlocks());
    const cells = try gpa.alloc(Cell, blocks * layout.blockCells());
    @memset(cells, .{});
    for (0..cells.len) |i| {
        const start = i * cell_len;
        if (start >= body.len) break;
        const stored = body[start..@min(start + cell_len, body.len)];
        var bytes: [5]u8 = @splat(0);
        @memcpy(bytes[0..stored.len], stored);
        cells[layout.slot(i)] = .decode(layout, bytes, version.note_offset);
    }
    return cells;
}

const Song = struct {
    instruments: [instrument_count]protrack.Instrument,
    table: ?protrack.ArpeggioTable,
    tracks: Tracks,

    pub fn cell(self: *const Song, pattern: u8, voice: u8, row: u16) ?protrack.Cell {
        const stored = self.tracks.cellAt(pattern, voice, row) orelse return null;
        return .{ .note = stored.note, .instrument = stored.instrument, .effect = stored.effect() };
    }

    pub fn instrument(self: *const Song, index: u8) protrack.Instrument {
        return if (index < instrument_count) self.instruments[index] else .{};
    }

    pub fn arpeggioTable(self: *const Song) ?*const protrack.ArpeggioTable {
        return if (self.table) |*table| table else null;
    }
};

const Source = protrack.Source(Song, .{
    .format_name = format_name,
    .instrument_count = instrument_count,
    .name_len = name_len,
    .title_len = title_capacity,
    .max_patterns = max_patterns,
    .has_restart = true,
    .inst_digits = .hex,
    .lexicon = lexicon,
});

fn lexicon(cmd: u8, param: u16) view.EffectDesc {
    return .{ .text = Command.of(cmd).describe(@truncate(param)) };
}

fn nameForExt(ext: []const u8) []const u8 {
    return if (std.ascii.eqlIgnoreCase(ext, ".sat")) "SAT" else "SA2";
}

pub fn labelForPath(path: []const u8) []const u8 {
    return nameForExt(fmt.extensionOf(path));
}

pub fn load(gpa: std.mem.Allocator, data: []const u8, ctx: fmt.LoadContext) !?fmt.MusicSource {
    if (data.len <= signature.len or !std.mem.eql(u8, data[0..signature.len], signature)) return null;
    const number = data[signature.len];
    if (number == 0 or number > versions.len) return null;
    const version = versions[number - 1];
    var r: std.Io.Reader = .fixed(data[signature.len + 1 ..]);
    const header = readHeader(&r, version) catch return error.InvalidSa2;
    var tracks: Tracks = .{ .cells = try readCells(gpa, r.buffered(), version) };
    errdefer tracks.deinit(gpa);
    tracks.assigned[0..max_patterns].* = header.assigned;
    const song: Song = .{ .instruments = header.instruments, .table = header.table, .tracks = tracks };
    const self = try Source.create(gpa, song, header.order, header.pattern_count, .{
        .sample_rate = ctx.sample_rate,
        .clock = .bpm,
        .tempo = header.tempo,
        .active = header.active,
    }) orelse return error.InvalidSa2;
    self.label = nameForExt(ctx.ext);
    self.title = quotedTitle(&header.names);
    for (self.names[0..named_instruments], &header.names) |*name, *raw| name.* = .init(nameText(raw));
    return self.start(ctx.chip);
}

// --- tests -------------------------------------------------------------------

const silent_registers = std.mem.zeroes(Registers);

const test_registers: Registers = .{
    .connection = 0x06,
    .character = .{ .modulator = 0x21, .carrier = 0x01 },
    .attack_decay = .{ .modulator = 0xf2, .carrier = 0xf3 },
    .sustain_release = .{ .modulator = 0x74, .carrier = 0x75 },
    .wave = .{ .modulator = 1, .carrier = 2 },
    .level = .{ .modulator = 0x8a, .carrier = 0x45 },
};

const Fixture = struct {
    version: u8 = 9,
    registers: [instrument_count]Registers = @splat(silent_registers),
    arpeggio: [instrument_count][2]u8 = @splat(.{ 0, 0 }),
    names: [named_instruments][]const u8 = @splat(""),
    order: []const u8 = &.{0},
    pattern_count: u16 = 1,
    restart: u8 = 0,
    tempo: u16 = 125,
    values: [table_len]u8 = @splat(0),
    commands: [table_len]u8 = @splat(0),
    track_order: [max_patterns][channel_count]u8 = @splat(@splat(0)),
    channel_mask: u16 = 0xffff,
    body: []const u8 = &.{},

    fn write(self: *const Fixture, buf: []u8) ![]const u8 {
        const version = versions[self.version - 1];
        var w: std.Io.Writer = .fixed(buf);
        try w.writeAll(signature);
        try w.writeByte(self.version);
        for (self.registers, self.arpeggio) |registers, arpeggio| {
            try w.writeAll(std.mem.asBytes(&registers));
            if (version.arpeggio) try w.writeAll(&.{ arpeggio[0], arpeggio[1], 0, 0 });
        }
        for (self.names) |name| {
            try w.writeByte(@intCast(name.len));
            try w.writeAll(name);
            try w.splatByteAll(0, name_len - name.len);
        }
        try w.splatByteAll(0, gap_len);
        try w.writeAll(self.order);
        try w.splatByteAll(0, order_capacity - self.order.len);
        if (version.filler) try w.splatByteAll(0, filler_len);
        try w.writeInt(u16, self.pattern_count, .little);
        try w.writeByte(@intCast(self.order.len));
        try w.writeByte(self.restart);
        try w.writeInt(u16, self.tempo, .little);
        if (version.arpeggio_table) {
            try w.writeAll(&self.values);
            try w.writeAll(&self.commands);
        }
        if (version.track_order) for (self.track_order) |pattern| try w.writeAll(&pattern);
        if (version.channel_mask) try w.writeInt(u16, self.channel_mask, .little);
        try w.writeAll(self.body);
        return w.buffered();
    }

    fn open(self: *const Fixture, buf: []u8, rec: *fmt.TestChip, ext: []const u8) !fmt.MusicSource {
        return (try openData(try self.write(buf), rec, ext)).?;
    }

    fn openData(data: []const u8, rec: *fmt.TestChip, ext: []const u8) !?fmt.MusicSource {
        return load(std.testing.allocator, data, .{ .sample_rate = 44100, .chip = rec.chip(), .ext = ext });
    }
};

fn narrowCell(note: u7, instrument: u5, command: u4, high: u4, low: u4) [3]u8 {
    return .{ @as(u8, note) << 1 | instrument >> 4, @as(u8, instrument & 0xf) << 4 | command, @as(u8, high) << 4 | low };
}

const TrackCell = struct { track: u16, row: u8, bytes: [3]u8 };

fn trackBody(comptime tracks: usize, cells: []const TrackCell) [tracks * rows_per_pattern * 3]u8 {
    var body: [tracks * rows_per_pattern * 3]u8 = @splat(0);
    for (cells) |c| body[(@as(usize, c.track) * rows_per_pattern + c.row) * 3 ..][0..3].* = c.bytes;
    return body;
}

fn soloOrder() [max_patterns][channel_count]u8 {
    var order: [max_patterns][channel_count]u8 = @splat(@splat(0));
    order[0][0] = 1;
    return order;
}

fn stepTimes(src: fmt.MusicSource, chip: fmt.Chip, count: usize) void {
    for (0..count) |_| _ = src.step(chip);
}

test "SA2 declines foreign data and rejects impossible headers" {
    var buf: [8192]u8 = undefined;
    var rec: fmt.TestChip = .{};
    try std.testing.expect((try Fixture.openData("SAdT", &rec, ".sa2")) == null);
    try std.testing.expect((try Fixture.openData("SAdX\x09", &rec, ".sa2")) == null);
    try std.testing.expect((try Fixture.openData("SAdT\x00", &rec, ".sa2")) == null);
    try std.testing.expect((try Fixture.openData("SAdT\x0a", &rec, ".sa2")) == null);
    try std.testing.expectError(error.InvalidSa2, Fixture.openData("SAdT\x09\x00", &rec, ".sa2"));
    const bad = [_]Fixture{
        .{ .pattern_count = 0 },
        .{ .pattern_count = 65 },
        .{ .order = &.{} },
        .{ .order = &.{0}, .restart = 1 },
        .{ .order = &.{ 0, 1 } },
        .{ .tempo = 0 },
        .{ .version = 1, .tempo = 0 },
        .{ .version = 6, .tempo = 26215 },
    };
    for (bad) |fixture| {
        try std.testing.expectError(error.InvalidSa2, Fixture.openData(try fixture.write(&buf), &rec, ".sa2"));
    }
}

test "SA2 plays a note with the instrument registers, levels and frequency" {
    var buf: [8192]u8 = undefined;
    var rec: fmt.TestChip = .{};
    var fixture: Fixture = .{ .track_order = soloOrder() };
    fixture.registers[0] = test_registers;
    const body = trackBody(1, &.{.{ .track = 0, .row = 0, .bytes = narrowCell(49, 1, 0, 0, 0) }});
    fixture.body = &body;
    const src = try fixture.open(&buf, &rec, ".sa2");
    defer src.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(u8, 0x20), rec.regs[0x01]);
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
    try std.testing.expectEqual(@as(u16, 125), head.bpm);
    try std.testing.expect(head.flags.has_bpm and !head.flags.has_tempo);
    try std.testing.expectEqual(@as(u16, 6), head.speed);
}

test "SA2 track orders pick tracks per channel and the channel mask mutes voices" {
    var buf: [8192]u8 = undefined;
    var rec: fmt.TestChip = .{};
    var fixture: Fixture = .{ .channel_mask = 0xdfff };
    fixture.track_order[0] = .{ 3, 0, 2, 0, 0, 0, 0, 0, 0 };
    fixture.registers[0] = test_registers;
    const body = trackBody(3, &.{
        .{ .track = 1, .row = 0, .bytes = narrowCell(51, 1, 0, 0, 0) },
        .{ .track = 2, .row = 0, .bytes = narrowCell(49, 1, 0, 0, 0) },
    });
    fixture.body = &body;
    const src = try fixture.open(&buf, &rec, ".sa2");
    defer src.deinit(std.testing.allocator);
    _ = src.step(rec.chip());
    try std.testing.expectEqual(@as(u8, 0x54), rec.regs[0xa0]);
    try std.testing.expectEqual(@as(u8, 0x31), rec.regs[0xb0]);
    try std.testing.expectEqual(@as(u8, 0), rec.regs[0xb2]);
    const pv = src.views().pattern.?;
    try std.testing.expectEqual(view.Note{ .pitch = .{ .semitone = 2, .octave = 4 } }, pv.cell(pv.ctx, 0, 0, 2).note);
    try std.testing.expectEqual(view.Cell{}, pv.cell(pv.ctx, 0, 0, 1));
}

test "SA2 version 1 shifts notes, converts the hertz tempo and keeps tracks on their channels" {
    var buf: [8192]u8 = undefined;
    var rec: fmt.TestChip = .{};
    var fixture: Fixture = .{ .version = 1, .tempo = 50 };
    fixture.registers[0] = test_registers;
    var body: [rows_per_pattern * channel_count * 5]u8 = @splat(0);
    body[0..5].* = .{ 25, 1, 0, 0, 0 };
    body[(channel_count + 8) * 5 ..][0..5].* = .{ 25, 1, 0x1f, 0, 3 };
    fixture.body = &body;
    const src = try fixture.open(&buf, &rec, ".sat");
    defer src.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(u64, 882), src.step(rec.chip()).frames);
    try std.testing.expectEqual(@as(u8, 0x54), rec.regs[0xa0]);
    try std.testing.expectEqual(@as(u8, 0x31), rec.regs[0xb0]);
    try std.testing.expectEqual(@as(u8, 0), rec.regs[0xb1]);
    stepTimes(src, rec.chip(), 6);
    try std.testing.expectEqual(@as(u8, 0x31), rec.regs[0xb8]);
    try std.testing.expectEqual(@as(u16, 3), src.playhead().?.speed);
    try std.testing.expectEqualStrings("SAT", src.info().format_name);
}

test "SA2 arpeggio tables step notes, volumes, waveforms, jumps and holds" {
    var buf: [8192]u8 = undefined;
    var rec: fmt.TestChip = .{};
    var fixture: Fixture = .{ .track_order = soloOrder() };
    fixture.registers[1] = test_registers;
    fixture.arpeggio[1] = .{ 1, 2 };
    const steps = [_][2]u8{ .{ 0, 0 }, .{ 12, 23 }, .{ 40, 252 }, .{ 101, 253 }, .{ 7, 254 }, .{ 24, 0 }, .{ 0, 255 } };
    for (steps, 1..) |entry, pos| {
        fixture.values[pos] = entry[0];
        fixture.commands[pos] = entry[1];
    }
    const body = trackBody(1, &.{.{ .track = 0, .row = 0, .bytes = narrowCell(49, 2, 0, 0, 0) }});
    fixture.body = &body;
    const src = try fixture.open(&buf, &rec, ".sa2");
    defer src.deinit(std.testing.allocator);
    stepTimes(src, rec.chip(), 4);
    try std.testing.expectEqual(@as(u8, 1), rec.regs[0xe3]);
    try std.testing.expectEqual(@as(u8, 2), rec.regs[0xe0]);
    try std.testing.expectEqual(@as(u8, 0x35), rec.regs[0xb0]);
    stepTimes(src, rec.chip(), 2);
    try std.testing.expectEqual(@as(u8, 0x57), rec.regs[0x43]);
    try std.testing.expectEqual(@as(u8, 0x97), rec.regs[0x40]);
    try std.testing.expectEqual(@as(u8, 0x31), rec.regs[0xb0]);
    stepTimes(src, rec.chip(), 2);
    try std.testing.expectEqual(@as(u8, 0x01), rec.regs[0xb0]);
    stepTimes(src, rec.chip(), 2);
    try std.testing.expectEqual(@as(u8, 0x11), rec.regs[0xb0]);
    rec.regs[0xb0] = 0xee;
    stepTimes(src, rec.chip(), 4);
    try std.testing.expectEqual(@as(u8, 0xee), rec.regs[0xb0]);
}

test "SA2 arpeggios clamp pitch 127 and only a key-off cell releases the note" {
    var buf: [8192]u8 = undefined;
    var rec: fmt.TestChip = .{};
    var fixture: Fixture = .{ .track_order = soloOrder() };
    fixture.arpeggio[1] = .{ 1, 1 };
    fixture.values[1] = 67;
    fixture.values[2] = 227;
    fixture.commands[3] = 255;
    const body = trackBody(1, &.{
        .{ .track = 0, .row = 0, .bytes = narrowCell(60, 2, 0, 0, 0) },
        .{ .track = 0, .row = 1, .bytes = narrowCell(120, 1, 0, 7, 0) },
        .{ .track = 0, .row = 2, .bytes = narrowCell(protrack.key_off, 0, 0, 0, 0) },
    });
    fixture.body = &body;
    const src = try fixture.open(&buf, &rec, ".sa2");
    defer src.deinit(std.testing.allocator);
    for ([_]usize{ 2, 1, 5 }) |ticks| {
        stepTimes(src, rec.chip(), ticks);
        try std.testing.expectEqual(@as(u8, 0x87), rec.regs[0xa0]);
        try std.testing.expectEqual(@as(u8, 0x3e), rec.regs[0xb0]);
        try std.testing.expect(src.channelState().?.slots[0].keyed);
    }
    stepTimes(src, rec.chip(), 5);
    try std.testing.expect(!src.channelState().?.slots[0].keyed);
}

test "SA2 volume slides run every fourth tick and vibrato remembers its parameters" {
    var buf: [8192]u8 = undefined;
    var rec: fmt.TestChip = .{};
    var fixture: Fixture = .{ .track_order = soloOrder() };
    fixture.registers[0] = test_registers;
    const body = trackBody(1, &.{
        .{ .track = 0, .row = 0, .bytes = narrowCell(49, 1, 0xa, 0, 4) },
        .{ .track = 0, .row = 1, .bytes = narrowCell(0, 0, 0x6, 3, 0) },
        .{ .track = 0, .row = 2, .bytes = narrowCell(0, 0, 0x4, 2, 8) },
    });
    fixture.body = &body;
    const src = try fixture.open(&buf, &rec, ".sa2");
    defer src.deinit(std.testing.allocator);
    stepTimes(src, rec.chip(), 3);
    try std.testing.expectEqual(@as(u8, 0x49), rec.regs[0x43]);
    try std.testing.expectEqual(@as(u8, 0x8e), rec.regs[0x40]);
    stepTimes(src, rec.chip(), 4);
    try std.testing.expectEqual(@as(u8, 0x4d), rec.regs[0x43]);
    stepTimes(src, rec.chip(), 2);
    try std.testing.expectEqual(@as(u8, 0x4a), rec.regs[0x43]);
    stepTimes(src, rec.chip(), 5);
    try std.testing.expectEqual(@as(u8, 0x56), rec.regs[0xa0]);
    _ = src.step(rec.chip());
    try std.testing.expectEqual(@as(u8, 0x58), rec.regs[0xa0]);
}

test "SA2 speed commands set the tempo, the speed, and a stop that restarts the song" {
    var buf: [8192]u8 = undefined;
    var rec: fmt.TestChip = .{};
    var fixture: Fixture = .{ .track_order = soloOrder() };
    const body = trackBody(1, &.{
        .{ .track = 0, .row = 0, .bytes = narrowCell(0, 0, 0xf, 5, 0) },
        .{ .track = 0, .row = 1, .bytes = narrowCell(0, 0, 0xf, 0, 3) },
        .{ .track = 0, .row = 2, .bytes = narrowCell(0, 0, 0xf, 0, 0) },
    });
    fixture.body = &body;
    const probe = try fixture.open(&buf, &rec, ".sa2");
    defer probe.deinit(std.testing.allocator);
    try std.testing.expectEqual(13781, probe.durationFrames().?);
    try std.testing.expectEqual(probe.durationFrames(), fmt.measureByStepping(probe, fmt.noop_chip, 44100));
    const src = try fixture.open(&buf, &rec, ".sa2");
    defer src.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(u64, 1378), src.step(rec.chip()).frames);
    try std.testing.expectEqual(@as(u16, 80), src.playhead().?.bpm);
    for (2..10) |_| try std.testing.expect(!src.step(rec.chip()).done);
    try std.testing.expectEqual(@as(u16, 3), src.playhead().?.speed);
    try std.testing.expect(src.step(rec.chip()).done);
    rec.regs[0xb0] = 0x31;
    try std.testing.expect(!src.step(rec.chip()).done);
    try std.testing.expectEqual(@as(u8, 0), rec.regs[0xb0]);
    const head = src.playhead().?;
    try std.testing.expectEqual(@as(u16, 0), head.row);
    try std.testing.expectEqual(@as(u16, 6), head.speed);
    try std.testing.expectEqual(@as(u16, 80), head.bpm);
}

test "SA2 views publish cells, the order with its restart, instruments and the quoted title" {
    var buf: [8192]u8 = undefined;
    var rec: fmt.TestChip = .{};
    var fixture: Fixture = .{ .order = &.{ 0, 1 }, .pattern_count = 2, .restart = 1, .track_order = soloOrder() };
    fixture.registers[0] = test_registers;
    fixture.registers[30] = test_registers;
    fixture.names[0] = "\"Test";
    fixture.names[1] = "tune\" by me";
    fixture.names[3] = "Lead";
    const body = trackBody(1, &.{
        .{ .track = 0, .row = 0, .bytes = narrowCell(49, 17, 0xc, 3, 0xf) },
        .{ .track = 0, .row = 1, .bytes = narrowCell(protrack.key_off, 0, 0xf, 0, 0) },
    });
    fixture.body = &body;
    const src = try fixture.open(&buf, &rec, ".sa2");
    defer src.deinit(std.testing.allocator);

    const pv = src.views().pattern.?;
    try std.testing.expectEqual(@as(u16, 2), pv.num_patterns);
    try std.testing.expectEqual(@as(u16, 340), pv.fnum_notes[0]);
    const cell = pv.cell(pv.ctx, 0, 0, 0);
    try std.testing.expectEqual(view.Note{ .pitch = .{ .semitone = 0, .octave = 4 } }, cell.note);
    try std.testing.expectEqual(@as(?u16, 17), cell.instrument);
    try std.testing.expectEqual(view.Effect{ .cmd = 0xc, .param = 0x3f }, cell.effects[0]);
    try std.testing.expectEqualStrings("volume", pv.effectLexicon.?(pv.ctx, 0xc, 0x3f).text);
    const off = pv.cell(pv.ctx, 0, 1, 0);
    try std.testing.expect(off.note == .off);
    try std.testing.expectEqualStrings("stop", pv.effectLexicon.?(pv.ctx, off.effects[0].cmd, off.effects[0].param).text);
    try std.testing.expectEqual(view.Cell{}, pv.cell(pv.ctx, 1, 0, 0));

    const ov = src.views().order.?;
    try std.testing.expectEqual(@as(u16, 2), ov.len);
    try std.testing.expectEqual(@as(?u16, 1), ov.restart);
    try std.testing.expectEqual(view.OrderEntry{ .kind = .pattern, .pattern = 1 }, ov.entry(ov.ctx, 1));

    const bank = src.views().instruments.?;
    try std.testing.expectEqual(@as(u16, 32), bank.count);
    try std.testing.expectEqualStrings("\"Test", bank.get(bank.ctx, 1).name);
    try std.testing.expectEqual(@as(u6, 5), bank.get(bank.ctx, 1).opl().ops[1].level);
    try std.testing.expect(bank.get(bank.ctx, 3).patch == .empty);
    try std.testing.expectEqualStrings("Lead", bank.get(bank.ctx, 4).name);
    try std.testing.expect(bank.get(bank.ctx, 30).patch == .empty);
    try std.testing.expect(bank.get(bank.ctx, 31).patch == .opl_2op);

    const track = src.info();
    try std.testing.expectEqualStrings("Test tune", track.title.?);
    try std.testing.expect(track.title_embedded);
    try std.testing.expectEqualStrings("SA2", track.format_name);
}

test "SA2 titles need two quotes" {
    var names: [named_instruments]RawName = @splat(@splat(0));
    names[2] = .{ 7, '"', 'S', 'o', 'l', 'o', ' ', ' ' } ++ @as([9]u8, @splat(0));
    try std.testing.expectEqualStrings("", quotedTitle(&names).slice());
    names[5] = .{ 3, 'e', 'n', '"' } ++ @as([13]u8, @splat(0));
    try std.testing.expectEqualStrings("Solo en", quotedTitle(&names).slice());
}

test "SA2 playlist labels follow the path extension" {
    try std.testing.expectEqualStrings("SA2", labelForPath("tune.sa2"));
    try std.testing.expectEqualStrings("SAT", labelForPath("TUNE.SAT"));
    try std.testing.expectEqualStrings("SAT", labelForPath("http://x/magic tubes.sat"));
}
