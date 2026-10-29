//
// Copyright (c) 2026 Bitdancer (github.com/RealBitdancer).
// SPDX-License-Identifier: MIT
//

const std = @import("std");
const fmt = @import("../format.zig");
const fm = @import("../fm.zig");
const view = @import("../view.zig");
const binary = @import("../binary.zig");
const cp437 = @import("../cp437.zig");

pub const format_name = "BMF";
pub const invalid_file = fmt.invalidFile(error.InvalidBmf, "Easy AdLib");
pub const format = fmt.Format.init(@This());
pub const extensions = &.{ ".bmf", ".xad" };
pub const visualizer_name = "tracker";
pub const view_caps = view.ViewCaps.forSource(Source);

const tuning = fm.fnum_notes_343;
const tuning_11 = [12]u16{ 345, 365, 387, 410, 434, 460, 488, 517, 547, 580, 615, 651 };
const silent = [13]u8{ 1, 1, 63, 63, 0, 0, 0xf0, 0xf0, 0, 0, 0, 0, 0 };
const Version = enum {
    legacy,
    v11,
    v12,

    fn notes(self: Version) *const [12]u16 {
        return if (self == .v11) &tuning_11 else &tuning;
    }

    fn frames(self: Version, speed: u16, rate: u32, frac: *u32) u64 {
        return switch (self) {
            .legacy => fmt.rescale(@as(u64, speed) * 5, 91, rate, frac),
            .v11 => fmt.rescale(@as(u64, speed) * 2, 137, rate, frac),
            .v12 => fmt.rescale(speed, 70, rate, frac),
        };
    }
};

const Instrument = struct {
    name: cp437.Text(11) = .{},
    data: [13]u8 = @splat(0),
    present: bool = false,

    fn info(self: *const Instrument) view.InstrumentInfo {
        if (!self.present) return .{};
        const d = self.data;
        var patch = view.OplPatch{ .feedback = @truncate(d[10] >> 1), .additive = d[10] & 1 != 0 };
        for (0..2) |i| patch.ops[i] = fmt.operatorParams(d[i], d[i + 2], d[i + 4], d[i + 6], d[i + 11]);
        return .{ .name = self.name.slice(), .patch = .{ .opl_2op = patch } };
    }
};

const Event = struct {
    note: u8,
    delay: u8 = 0,
    command: union(enum) {
        none,
        instrument: u5,
        volume: u6,
        mod_volume: u6,
        speed: u8,
    } = .none,
    loop_to: u16 = 0,
    repeats: u8 = 0,

    fn parse(reader: *std.Io.Reader, first: u8, version: Version) !Event {
        var event = Event{ .note = first & 0x7f };
        if (version == .v11 and event.note > 96) event.note = 127;
        if (first & 0x80 == 0) return event;
        var cmd = try reader.takeByte();
        if (cmd & 0x80 != 0) {
            event.delay = cmd & 0x3f;
            if (cmd & 0x40 == 0) return event;
            cmd = try reader.takeByte();
        }
        if (cmd >= 0x40) {
            event.command = .{ .volume = @truncate(cmd) };
        } else if (cmd >= 0x20) {
            event.command = .{ .instrument = @truncate(cmd) };
        } else if (version == .v12 and cmd >= 1 and cmd <= 6) {
            const value = try reader.takeByte();
            event.command = switch (cmd) {
                1 => .{ .mod_volume = @truncate(value) },
                4 => .{ .speed = value },
                5, 6 => .{ .volume = @truncate(value) },
                else => .none,
            };
        }
        return event;
    }

    fn cell(self: Event) view.Cell {
        var result = view.Cell{
            .note = switch (self.note) {
                0 => .none,
                127 => .off,
                else => .{ .pitch = .{ .semitone = (self.note - 1) % 12, .octave = ((self.note - 1) / 12) & 7 } },
            },
        };
        switch (self.command) {
            .none => {},
            .instrument => |index| result.instrument = index,
            .volume => |volume| result.volume = volume,
            .mod_volume => |amplitude| result.effects[0] = .{ .cmd = 'M', .param = amplitude },
            .speed => |speed| result.effects[0] = .{ .cmd = 'S', .param = speed },
        }
        if (self.repeats != 0) result.effects[1] = .{ .cmd = 'L', .param = self.repeats };
        if (self.delay != 0) result.extra = .{ .delay = self.delay };
        return result;
    }
};

fn readStream(gpa: std.mem.Allocator, reader: *std.Io.Reader, version: Version) ![]Event {
    var events: std.ArrayList(Event) = .empty;
    defer events.deinit(gpa);
    var begin: ?u16 = null;
    var repeats: u8 = 0;
    while (true) {
        const byte = try reader.takeByte();
        switch (byte) {
            0xfe => break,
            0xfc => {
                if (begin != null) return error.InvalidBmf;
                begin = @intCast(events.items.len);
                const mask: u8 = if (version == .legacy) 0x7f else 0x3f;
                const passes = counterValue((try reader.takeByte()) & mask);
                repeats = @intCast(passes - 1);
            },
            0x7d => {
                const start = begin orelse return error.InvalidBmf;
                if (start == events.items.len) return error.InvalidBmf;
                const last = &events.items[events.items.len - 1];
                last.loop_to = start;
                last.repeats = repeats;
                begin = null;
            },
            else => {
                if (events.items.len >= std.math.maxInt(u16)) return error.InvalidBmf;
                try events.append(gpa, try Event.parse(reader, byte, version));
            },
        }
    }
    if (begin != null) return error.InvalidBmf;
    return events.toOwnedSlice(gpa);
}

const Channel = struct {
    next: u16 = 0,
    row: u16 = 0,
    delay: u8 = 0,
    passes: u8 = 0,
    instrument: u16 = view.instrument_none,
    note: u8 = 0,
    b0: u8 = 0,
    levels: [2]u8 = .{ 63, 63 },

    fn writePatch(self: *Channel, chip: fmt.Chip, ch: u8, patch: [13]u8) void {
        const op = fm.operatorOffset(ch);
        for ([_]u16{ 0x20, 0x40, 0x60, 0x80 }, 0..) |base, i| {
            chip.writeReg(base + op, patch[i * 2]);
            chip.writeReg(base + op + 3, patch[i * 2 + 1]);
        }
        chip.writeReg(0xa0 + ch, patch[8]);
        chip.writeReg(0xb0 + ch, patch[9]);
        chip.writeReg(0xc0 + ch, patch[10]);
        chip.writeReg(0xe0 + op, patch[11]);
        chip.writeReg(0xe3 + op, patch[12]);
        self.levels = patch[2..4].*;
        self.b0 = patch[9];
    }

    fn level(self: *Channel, chip: fmt.Chip, ch: u8, index: u1, volume: u8) void {
        self.levels[index] = (self.levels[index] & 0xc0) | (63 - volume);
        chip.writeReg(0x40 + fm.operatorOffset(ch) + 3 * @as(u16, index), self.levels[index]);
    }

    fn off(self: *Channel, chip: fmt.Chip, ch: u8) void {
        self.b0 &= 0xdf;
        chip.writeReg(0xb0 + ch, self.b0);
    }

    fn play(self: *Channel, chip: fmt.Chip, ch: u8, song: *Source, event: Event) void {
        self.row = self.next;
        if (self.passes < event.repeats) {
            self.next = event.loop_to;
            self.passes += 1;
        } else {
            self.next += 1;
            if (event.repeats != 0) self.passes = 0;
        }
        self.delay = event.delay;
        switch (event.command) {
            .none => {},
            .speed => |speed| song.speed = counterValue(speed),
            .mod_volume => |vol| self.level(chip, ch, 0, vol),
            .volume => |vol| self.level(chip, ch, 1, vol),
            .instrument => |index| {
                if (song.version != .v11) self.off(chip, ch);
                self.instrument = index;
                song.last_instrument = index;
                self.writePatch(chip, ch, song.instruments[index].data);
            },
        }
        if (event.note == 0) return;
        self.off(chip, ch);
        self.note = event.note;
        if (event.note == 127) return;
        const key = event.note - 1;
        const freq = song.version.notes()[key % 12];
        self.b0 = @as(u8, @truncate(freq >> 8)) | (key / 12) << 2 | 0x20;
        chip.writeReg(0xb0 + ch, self.b0);
        chip.writeReg(0xa0 + ch, @truncate(freq));
    }
};

fn counterValue(value: u8) u16 {
    return if (value == 0) 256 else value;
}

const Source = struct {
    version: Version,
    sample_rate: u32,
    title: cp437.Text(128) = .{},
    author: cp437.Text(128) = .{},
    instruments: [32]Instrument = @splat(.{}),
    streams: [9][]const Event = @splat(&.{}),
    channels: [9]Channel = @splat(.{}),
    rows: u16 = 0,
    speed: u16 = 0,
    initial_speed: u16 = 0,
    frac: u32 = 0,
    last_instrument: u16 = 0,
    restart: bool = false,

    fn reset(self: *Source, chip: fmt.Chip) void {
        self.channels = @splat(.{});
        self.speed = self.initial_speed;
        self.last_instrument = 0;
        self.restart = false;
        if (self.version != .legacy) fm.enableWaveSelect(chip);
        switch (self.version) {
            .legacy => for (0..9) |ch| fm.off(chip, @intCast(ch)),
            .v11 => for (&self.channels, 0..) |*channel, ch| channel.writePatch(chip, @intCast(ch), silent),
            .v12 => {
                for (0x20..0x100) |reg| chip.writeReg(@intCast(reg), 0xff);
                for (&self.channels) |*channel| {
                    channel.b0 = 0xff;
                    channel.levels = @splat(0xff);
                }
            },
        }
        chip.writeReg(8, 0);
        chip.writeReg(0xbd, 0xc0);
        chip.flush();
    }

    pub fn step(self: *Source, chip: fmt.Chip) fmt.StepResult {
        if (self.restart) self.reset(chip);
        var active = false;
        for (self.streams, &self.channels, 0..) |events, *channel, ch| {
            if (channel.delay > 0) {
                channel.delay -= 1;
            } else if (channel.next < events.len) {
                channel.play(chip, @intCast(ch), self, events[channel.next]);
            } else continue;
            active = true;
        }
        if (!active) {
            self.restart = true;
            return .{ .frames = 0, .done = true };
        }
        return .{ .frames = self.version.frames(self.speed, self.sample_rate, &self.frac) };
    }

    pub fn info(self: *Source) fmt.TrackInfo {
        return .{
            .format_name = format_name,
            .system = "OPL2",
            .title = if (self.title.len != 0) self.title.slice() else null,
            .title_embedded = self.title.len != 0,
            .artist = if (self.author.len != 0) self.author.slice() else null,
            .loop = true,
        };
    }

    pub fn patternView(self: *Source) view.PatternView {
        return .init(self, .{
            .grid = .per_channel_stream,
            .occupancy = .independent,
            .columns = &.{ .note, .instrument, .volume, .effect, .effect2, .extra },
            .effect_style = .letter_param,
            .cell_template = .{ .width = 22, .extra_w = 3 },
            .channels = 9,
            .num_patterns = 1,
            .rows_per_pattern = self.rows,
            .rate_text = switch (self.version) {
                .legacy => "18.2 Hz",
                .v11 => "68.5 Hz",
                .v12 => "70 Hz",
            },
            .fnum_notes = self.version.notes(),
        });
    }

    pub fn cellAt(self: *const Source, pattern: u16, row: u16, ch: u16) view.Cell {
        if (pattern != 0 or ch >= self.streams.len or row >= self.streams[ch].len) return .{};
        return self.streams[ch][row].cell();
    }

    pub fn patternCursors(self: *Source) view.PatternCursorBank {
        var bank = view.PatternCursorBank{ .channels = 9 };
        for (self.streams, self.channels, 0..) |events, channel, ch| {
            bank.slots[ch] = .{ .active = events.len != 0, .row = channel.row };
        }
        return bank;
    }

    pub fn playhead(self: *Source) view.Playhead {
        var head = view.Playhead{ .speed = self.speed, .last_instrument = self.last_instrument, .flags = .{ .has_row = true, .has_speed = true } };
        for (self.streams, self.channels) |events, channel| {
            if (events.len != 0) {
                head.row = channel.row;
                break;
            }
        }
        return head;
    }

    pub fn instrumentBank(self: *Source) view.InstrumentBank {
        return .init(self, .{
            .count = self.instruments.len,
        });
    }

    pub fn instrumentAt(self: *const Source, index: u16) view.InstrumentInfo {
        if (index >= self.instruments.len) return .{};
        return self.instruments[index].info();
    }

    pub fn channelState(self: *Source) view.ChannelStateBank {
        var bank = view.ChannelStateBank{ .channels = 9 };
        for (self.channels, 0..) |ch, i| bank.slots[i] = .{
            .instrument = ch.instrument,
            .note_code = ch.note,
            .keyed = ch.b0 & 0x20 != 0 and ch.note != 0,
            .vol_mod = 63 - (ch.levels[0] & 63),
            .vol_car = 63 - (ch.levels[1] & 63),
        };
        return bank;
    }

    pub fn deinit(self: *Source, gpa: std.mem.Allocator) void {
        for (self.streams) |events| gpa.free(events);
        gpa.destroy(self);
    }
};

fn readText(reader: *std.Io.Reader) !cp437.Text(128) {
    return .init(reader.takeSentinel(0) catch return error.InvalidBmf);
}

pub fn load(gpa: std.mem.Allocator, data: []const u8, ctx: fmt.LoadContext) !?fmt.MusicSource {
    const wrapped = std.mem.startsWith(u8, data, "XAD!");
    if (wrapped and (data.len < 78 or fmt.readU16Le(data, 76) != 4)) return null;
    if (wrapped and data.len < 80) return error.InvalidBmf;
    const song = if (wrapped) data[80..] else data;
    const version: Version = if (std.mem.startsWith(u8, song, "BMF1.1"))
        .v11
    else if (std.mem.startsWith(u8, song, "BMF1.2"))
        .v12
    else if (std.mem.startsWith(u8, song, "BMF"))
        return error.InvalidBmf
    else if (wrapped)
        .legacy
    else
        return null;
    return decode(gpa, data, song, version, ctx) catch |err| return binary.musicError(err);
}

fn decode(gpa: std.mem.Allocator, data: []const u8, song: []const u8, version: Version, ctx: fmt.LoadContext) !fmt.MusicSource {
    const self = try gpa.create(Source);
    self.* = .{ .version = version, .sample_rate = ctx.sample_rate };
    errdefer self.deinit(gpa);
    var reader: std.Io.Reader = .fixed(song);
    const header = try reader.take(6);
    var streams: u32 = 0;
    if (version == .legacy) {
        self.title = .init(binary.text(data[4..40]));
        self.author = .init(binary.text(data[40..76]));
        self.initial_speed = counterValue(header[0] / 3);
        if (header[5] == 0 or header[5] > 9) return error.InvalidBmf;
        streams = @as(u32, std.math.maxInt(u32)) << @as(u5, @intCast(32 - header[5]));
        var ended = false;
        for (0..32) |_| {
            const entry = try reader.take(15);
            if (entry[0] >= 32) ended = true;
            if (!ended) self.instruments[entry[0]] = .{ .present = true, .data = entry[2..15].* };
        }
    } else {
        self.title = try readText(&reader);
        self.author = try readText(&reader);
        self.initial_speed = counterValue(try reader.takeByte());
        const mask = try reader.takeInt(u32, .big);
        for (&self.instruments, 0..) |*ins, i| {
            if ((mask << @as(u5, @intCast(i))) & 0x80000000 != 0) {
                ins.name = .init(binary.text(try reader.take(11)));
                ins.data = (try reader.takeArray(13)).*;
                ins.present = true;
            } else if (version == .v11) ins.data = silent;
        }
        streams = try reader.takeInt(u32, .big);
    }
    for (&self.streams, 0..) |*events, i| {
        if ((streams << @as(u5, @intCast(i))) & 0x80000000 == 0) continue;
        events.* = try readStream(gpa, &reader, version);
        self.rows = @max(self.rows, @as(u16, @intCast(events.len)));
    }
    if (self.rows == 0) return error.InvalidBmf;
    self.reset(ctx.chip);
    return fmt.MusicSource.init(self, visualizer_name);
}

const test_song = "BMF1.2Grid\x00Alice\x00\x02" ++
    "\x80\x00\x00\x00Piano     \x00" ++
    "\x21\x22\x84\x05\xf1\xf2\x45\x46\x00\x00\x07\x02\x03" ++
    "\xc0\x00\x00\x00" ++
    "\xfc\x82\xb1\xc1\x20\x80\x01\x1f\x7d\x7f\xfe" ++
    "\x82\x04\x03\x80\x05\x24\xfe";

test "BMF and XAD type 4 use the same channels, delays, volume and loop" {
    const gpa = std.testing.allocator;
    var wrapped: [80 + test_song.len]u8 = @splat(0);
    @memcpy(wrapped[0..4], "XAD!");
    wrapped[76] = 4;
    @memcpy(wrapped[80..], test_song);
    var a = fmt.TestChip{};
    var b = fmt.TestChip{};
    const raw = (try load(gpa, test_song, .{ .sample_rate = 700, .chip = a.chip() })).?;
    defer raw.deinit(gpa);
    const xad = (try load(gpa, &wrapped, .{ .sample_rate = 700, .chip = b.chip() })).?;
    defer xad.deinit(gpa);
    try std.testing.expectEqualStrings("Grid", xad.info().title.?);
    try std.testing.expectEqualStrings("Alice", raw.info().artist.?);
    const bank = raw.views().instruments.?;
    try std.testing.expectEqualStrings("Piano", bank.get(bank.ctx, 0).name);
    try std.testing.expectEqual(@as(u3, 3), bank.get(bank.ctx, 0).opl().feedback);
    const pattern = xad.views().pattern.?;
    try std.testing.expectEqual(@as(?u16, 0), pattern.cell(pattern.ctx, 0, 0, 0).instrument);
    try std.testing.expectEqual(view.Cell{}, pattern.cell(pattern.ctx, 0, 99, 0));
    for (0..8) |step| {
        const result = raw.step(a.chip());
        try std.testing.expectEqual(result, xad.step(b.chip()));
        try std.testing.expectEqual(a, b);
        if (step == 0) {
            try std.testing.expectEqual(@as(u8, 0x57), a.regs[0xa0]);
            try std.testing.expectEqual(@as(u8, 0x31), a.regs[0xb0]);
        }
        if (step == 1) {
            try std.testing.expectEqual(@as(u8, 0xdb), a.regs[0x44]);
            try std.testing.expectEqual(@as(u16, 0), raw.patternCursors().slots[0].row);
            try std.testing.expectEqual(@as(u16, 1), raw.patternCursors().slots[1].row);
        }
        if (step == 2) try std.testing.expectEqual(@as(u8, 0xa0), a.regs[0x40]);
        if (step == 6) try std.testing.expect(!raw.channelState().?.slots[0].keyed);
        try std.testing.expectEqual(step == 7, result.done);
        try std.testing.expectEqual(@as(u64, if (step == 7) 0 else 30), result.frames);
    }
    try std.testing.expectEqual(@as(u64, 30), raw.step(a.chip()).frames);
}

test "BMF 1.1 uses its own tuning and 68.5 Hz clock" {
    const gpa = std.testing.allocator;
    var out = fmt.TestChip{};
    const song = "BMF1.1\x00\x00\x08\x00\x00\x00\x00\x80\x00\x00\x00\x01\xfe";
    const src = (try load(gpa, song, .{ .sample_rate = 13700, .chip = out.chip() })).?;
    defer src.deinit(gpa);
    try std.testing.expectEqual(@as(u64, 1600), src.step(out.chip()).frames);
    try std.testing.expectEqual(@as(u8, 0x59), out.regs[0xa0]);
    try std.testing.expect(src.step(out.chip()).done);
}

test "BMF legacy XAD carries names and divides the speed by three" {
    const gpa = std.testing.allocator;
    var bytes: [80 + 486 + 3]u8 = @splat(0);
    @memcpy(bytes[0..8], "XAD!Tune");
    bytes[76] = 4;
    bytes[80] = 7;
    bytes[85] = 1;
    bytes[88] = 0x61;
    bytes[101] = 0xff;
    bytes[566..].* = .{ 0x81, 0x20, 0xfe };
    var out = fmt.TestChip{};
    const src = (try load(gpa, &bytes, .{ .sample_rate = 9100, .chip = out.chip() })).?;
    defer src.deinit(gpa);
    try std.testing.expectEqualStrings("Tune", src.info().title.?);
    try std.testing.expectEqual(@as(u64, 1000), src.step(out.chip()).frames);
    try std.testing.expectEqual(@as(u8, 0x61), out.regs[0x20]);
    bytes[76] = 1;
    try std.testing.expect((try load(gpa, &bytes, .{ .sample_rate = 9100, .chip = out.chip() })) == null);
}

test "BMF repeat counters count the first pass and wrap zero to 256" {
    const gpa = std.testing.allocator;
    for ([_]Version{ .legacy, .v11, .v12 }) |version| {
        for ([_]u8{ 0x80, 0x81, 0x82 }, [_]u8{ 255, 0, 1 }) |count, repeats| {
            var reader: std.Io.Reader = .fixed(&.{ 0xfc, count, 1, 0x7d, 0xfe });
            const events = try readStream(gpa, &reader, version);
            defer gpa.free(events);
            try std.testing.expectEqual(repeats, events[0].repeats);
        }
    }
}

test "BMF rejects truncated streams and loops with no events before writing registers" {
    var out = fmt.TestChip{};
    const ctx = fmt.LoadContext{ .sample_rate = 44100, .chip = out.chip() };
    try std.testing.expectError(error.InvalidMusicData, load(std.testing.allocator, test_song[0 .. test_song.len - 1], ctx));
    try std.testing.expectError(error.InvalidBmf, load(std.testing.allocator, "BMF1.2\x00\x00\x04\x00\x00\x00\x00\x80\x00\x00\x00\xfc\x04\x7d\xfe", ctx));
    try std.testing.expectEqual(@as(usize, 0), out.writes);
}
