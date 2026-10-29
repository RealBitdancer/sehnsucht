//
// Copyright (c) 2026 Bitdancer (github.com/RealBitdancer).
// SPDX-License-Identifier: MIT
//

const std = @import("std");
const binary = @import("../binary.zig");
const cp437 = @import("../cp437.zig");
const fm = @import("../fm.zig");
const fmt = @import("../format.zig");
const view = @import("../view.zig");

pub const format_name = "FMK";
pub const invalid_file = fmt.invalidFile(error.InvalidFmk, "FM-Kingtracker");
pub const extensions = &.{".fmk"};
pub const visualizer_name = "tracker";
pub const view_caps = view.ViewCaps.forSource(Source);
pub const format = fmt.Format.init(@This());

const max_tracks = 20;
const max_patterns = 64;
const max_instruments = 99;
const rows = 64;
const columns = [_]view.ColumnId{ .note, .instrument, .volume, .effect };
const fnums = [12]u16{ 345, 365, 387, 410, 435, 460, 488, 517, 547, 580, 615, 651 };
const octave_span = fnums[0];

const Flags = packed struct(u8) {
    stereo: bool,
    opl3: bool,
    rhythm: bool,
    deep_tremolo: bool,
    deep_vibrato: bool,
    reserved: u3,

    fn rhythmReg(self: Flags) u8 {
        return @as(u8, @intFromBool(self.rhythm)) << 5 |
            @as(u8, @intFromBool(self.deep_vibrato)) << 6 |
            @as(u8, @intFromBool(self.deep_tremolo)) << 7;
    }
};

const Pan = enum(u2) {
    left = 1,
    right = 2,
    center = 3,

    fn fromCode(value: u8) Pan {
        return switch (value) {
            0 => .left,
            2 => .right,
            else => .center,
        };
    }

    fn position(self: Pan) u8 {
        return switch (self) {
            .left => 0,
            .right => 255,
            .center => 128,
        };
    }
};

const Kind = enum(u3) {
    normal,
    hi_hat,
    cymbal,
    tom,
    snare,
    bass_drum,
    four_op,
    unused,

    fn keyMask(self: Kind) u8 {
        return switch (self) {
            .hi_hat => 1,
            .cymbal => 2,
            .tom => 4,
            .snare => 8,
            .bass_drum => 16,
            else => 0,
        };
    }

    fn accepts(self: Kind, operator: usize) bool {
        return switch (self) {
            .hi_hat, .tom => operator == 0,
            .cymbal, .snare => operator == 1,
            else => true,
        };
    }
};

const Track = struct {
    kind: Kind = .unused,
    voice: u8 = 0,
    pan: Pan = .center,
    partner: ?u8 = null,

    fn parse(value: u8, pan: u8, flags: Flags) !Track {
        const kind: Kind = @fromBackingInt(@as(u3, @truncate(value)));
        const number = value >> 3;
        if (kind == .unused or number == 0 or number == 21) return .{};
        if (number > 18) return error.InvalidFmk;
        const voice = switch (kind) {
            .hi_hat, .snare => 7,
            .tom, .cymbal => 8,
            .bass_drum => 6,
            else => number - 1,
        };
        if (!flags.opl3 and voice >= 9) return error.InvalidFmk;
        if (kind == .four_op and (!flags.opl3 or voice % 9 >= 6)) return error.InvalidFmk;
        if (kind.keyMask() != 0 and !flags.rhythm) return error.InvalidFmk;
        return .{ .voice = voice, .kind = kind, .pan = if (flags.stereo) Pan.fromCode(pan) else .center };
    }

    fn secondary(self: Track) bool {
        return self.kind == .four_op and self.voice % 9 >= 3;
    }

    fn write(self: Track, chip: fmt.Chip, base: u16, value: u8) void {
        chip.writeReg(fm.channelRegister(self.voice, base), value);
    }

    fn writeOp(self: Track, chip: fmt.Chip, op: usize, base: u16, value: u8) void {
        if (self.kind.accepts(op)) chip.writeReg(base + fm.operatorOffset(self.voice) + @as(u16, @intCast(3 * op)), value);
    }
};

const Operator = struct {
    flags: u8 = 1,
    level: u8 = 0,
    attack_decay: u8 = 0xf0,
    sustain_release: u8 = 0x77,
    wave: u8 = 1,

    fn info(self: Operator) view.OperatorParams {
        return fmt.operatorParams(self.flags, self.level, self.attack_decay, self.sustain_release, self.wave);
    }
};

const Patch = struct {
    ops: [2]Operator = .{ .{ .level = 16 }, .{} },
    connection: u8 = 1,

    fn info(self: Patch) view.OplPatch {
        return .{
            .ops = .{ self.ops[0].info(), self.ops[1].info(), .{}, .{} },
            .feedback = @truncate(self.connection >> 1),
            .additive = self.connection & 1 != 0,
        };
    }
};

const Instrument = struct {
    name: cp437.Text(27) = .{},
    patch: Patch = .{},

    fn parse(data: []const u8, opl3: bool) Instrument {
        const name = binary.text(data[12..39]);
        var result = Instrument{ .name = .init(if (name.len > 0) name else binary.text(data[0..12])) };
        for (&result.patch.ops, 0..) |*op, i| {
            op.* = .{
                .flags = data[39 + i],
                .level = data[41 + i],
                .attack_decay = data[43 + i],
                .sustain_release = data[45 + i],
                .wave = data[47 + i] & @as(u8, if (opl3) 7 else 3),
            };
        }
        result.patch.connection = data[49] & 15;
        return result;
    }
};

const Command = enum(u8) {
    none = 0,
    speed = 1,
    jump = 2,
    carrier = 3,
    volume_slide = 4,
    slide_down = 5,
    slide_up = 6,
    portamento = 7,
    vibrato = 8,
    retrigger = 9,
    arpeggio = 10,
    modulator = 13,
    waveform = 14,
    pattern_break = 16,
    tremolo = 18,
    pan = 19,
    mod_level = 20,
    car_level = 21,
    _,

    fn remembers(self: Command) bool {
        return switch (self) {
            .volume_slide, .slide_down, .slide_up, .portamento, .vibrato, .retrigger, .arpeggio, .tremolo => true,
            else => false,
        };
    }

    fn description(self: Command) []const u8 {
        return switch (self) {
            .speed => "speed",
            .jump => "order jump",
            .carrier => "carrier parameter",
            .volume_slide => "volume slide",
            .slide_down => "pitch down",
            .slide_up => "pitch up",
            .portamento => "portamento",
            .vibrato => "vibrato",
            .retrigger => "retrigger",
            .arpeggio => "arpeggio",
            .modulator => "modulator parameter",
            .waveform => "LFO waveform",
            .pattern_break => "pattern break",
            .tremolo => "tremolo",
            .pan => "stereo",
            .mod_level => "modulator volume",
            .car_level => "carrier volume",
            else => "",
        };
    }
};

const Effect = struct {
    cmd: Command = .none,
    param: u8 = 0,

    fn display(self: Effect) view.Effect {
        if (self.cmd == .none) return .{};
        return .{ .cmd = 'A' - 1 + @backingInt(self.cmd), .param = self.param };
    }
};

const Note = union(enum) {
    none,
    cut,
    pitch: u8,

    fn parse(value: u8) !Note {
        switch (value) {
            0, 0xff => return .none,
            0xfe => return .cut,
            else => {
                const key = value & 15;
                if (key == 0 or key > 12 or value > 0x7c) return error.InvalidFmk;
                return .{ .pitch = (value >> 4) * 12 + key - 1 };
            },
        }
    }
};

const Cell = struct {
    note: Note = .none,
    instrument: ?u8 = null,
    volume: ?u8 = null,
    effect: Effect = .{},

    fn display(self: Cell) view.Cell {
        return .{
            .note = switch (self.note) {
                .none => .none,
                .cut => .cut,
                .pitch => |n| .fromIndex(n),
            },
            .instrument = if (self.instrument) |number| number else null,
            .volume = self.volume,
            .effects = .{ self.effect.display(), .{} },
        };
    }
};

const Position = struct {
    order: u8 = 0,
    row: u6 = 0,
};

const Row = struct {
    cells: [max_tracks]Cell = @splat(.{}),
    jump: ?u8 = null,
    start_row: ?u6 = null,
    speed: ?u8 = null,

    fn next(self: *const Row, pos: Position, count: u8) ?Position {
        if (self.jump == null and self.start_row == null and pos.row < rows - 1)
            return .{ .order = pos.order, .row = pos.row + 1 };
        const order = self.jump orelse pos.order + 1;
        return if (order < count) .{ .order = order, .row = self.start_row orelse 0 } else null;
    }
};

const Pattern = [rows]Row;

const Song = struct {
    title: cp437.Text(28),
    author: cp437.Text(28),
    flags: Flags,
    rate: u8,
    initial_speed: u8,
    track_count: u8,
    tracks: [max_tracks]Track = @splat(.{}),
    pair_mask: u8 = 0,
    orders: []const u8,
    instruments: []const Instrument,
    patterns: []const Pattern,
    last: Position = .{},
    ticks: u32 = 0,

    fn row(self: *const Song, pos: Position) *const Row {
        return &self.patterns[self.orders[pos.order]][pos.row];
    }

    fn linkPairs(self: *Song) !void {
        for (self.tracks[0..self.track_count], 0..) |*t, i| {
            if (t.kind != .four_op) continue;
            const primary = if (t.secondary()) t.voice - 3 else t.voice;
            const second = primary + 3;
            self.pair_mask |= @as(u8, 1) << @intCast(primary / 9 * 3 + primary % 9);
            for (self.tracks[0..self.track_count], 0..) |other, j| {
                if (other.kind == .four_op and i != j and other.voice == (if (t.secondary()) primary else second)) {
                    t.partner = @intCast(j);
                    break;
                }
            } else return error.InvalidFmk;
        }
    }

    fn measure(self: *Song) void {
        var seen: std.bit_set.Static(255 * rows) = .empty;
        var pos = Position{};
        var speed = self.initial_speed;
        while (true) {
            const index = @as(usize, pos.order) * rows + pos.row;
            if (seen.isSet(index)) break;
            seen.set(index);
            const current = self.row(pos);
            speed = current.speed orelse speed;
            self.ticks += speed;
            self.last = pos;
            pos = current.next(pos, @intCast(self.orders.len)) orelse break;
        }
    }

    fn deinit(self: *const Song, gpa: std.mem.Allocator) void {
        gpa.free(self.orders);
        gpa.free(self.instruments);
        gpa.free(self.patterns);
    }
};

fn readPattern(dest: *Pattern, bytes: []const u8, track_count: u8, instrument_count: u8) !void {
    var reader: std.Io.Reader = .fixed(bytes);
    for (dest) |*row| {
        while (true) {
            const flags = try reader.takeByte();
            if (flags == 0) break;
            const track = flags & 31;
            if (track == 0 or track > track_count or flags < 32) return error.InvalidFmk;
            const cell = &row.cells[track - 1];
            if (flags & 32 != 0) {
                cell.note = try Note.parse(try reader.takeByte());
                const inst = try reader.takeByte();
                if (inst != 0 and inst != 255) {
                    if (inst > instrument_count) return error.InvalidFmk;
                    cell.instrument = inst;
                }
            }
            if (flags & 64 != 0) {
                const volume = try reader.takeByte();
                if (volume > 63) return error.InvalidFmk;
                cell.volume = volume;
            }
            if (flags & 128 != 0) {
                const command = try reader.takeByte();
                const param = try reader.takeByte();
                if (command > 26) return error.InvalidFmk;
                cell.effect = .{ .cmd = @fromBackingInt(command), .param = param };
                switch (cell.effect.cmd) {
                    .speed => if (param != 0) {
                        row.speed = param;
                    },
                    .jump => row.jump = param,
                    .pattern_break => {
                        if (param >= rows) return error.InvalidFmk;
                        row.start_row = @intCast(param);
                    },
                    else => {},
                }
            }
        }
    }
    if (reader.bufferedLen() != 0) return error.InvalidFmk;
}

fn orderLength(entries: []const u8, pattern_ptrs: []const u8) !usize {
    const count = pattern_ptrs.len / 4;
    for (entries, 0..) |pattern, i| {
        if (pattern < count) {
            if (fmt.readU32Le(pattern_ptrs, @as(usize, pattern) * 4) != 0) continue;
        } else if (pattern != 255) {
            if (i == 0 or entries.len - i < 2 or pattern != count or entries[i - 1] + 1 != pattern) return error.InvalidFmk;
            for (entries[i..], count..) |missing, next| {
                if (missing != next) return error.InvalidFmk;
            }
        }
        if (i == 0) return error.InvalidFmk;
        return i;
    }
    return entries.len;
}

fn parse(gpa: std.mem.Allocator, bytes: []const u8) !Song {
    if (bytes.len < 100 or bytes[60] != 0xf4) return error.InvalidFmk;
    const flags: Flags = @bitCast(bytes[62]);
    const track_count: u8 = switch (bytes[61]) {
        1 => 20,
        2 => 18,
        else => return error.InvalidFmk,
    };
    const order_count = bytes[74];
    const instrument_count = bytes[75];
    const pattern_count = bytes[76];
    if (order_count == 0 or instrument_count > max_instruments or pattern_count == 0 or pattern_count > max_patterns)
        return error.InvalidFmk;
    var reader: std.Io.Reader = .fixed(bytes);
    _ = try reader.take(82 + track_count);
    const entries = try reader.take(order_count);
    const message = try reader.takeInt(u16, .little);
    const instrument_ptrs = try reader.take(2 * @as(usize, instrument_count));
    const pattern_ptrs = try reader.take(4 * @as(usize, pattern_count));
    if (message != 0) {
        if (message < reader.seek or message >= bytes.len) return error.InvalidFmk;
        const lines: usize = bytes[message];
        if (lines > 24 or @as(usize, message) + 1 + lines * 20 > bytes.len) return error.InvalidFmk;
    }
    const order_len = try orderLength(entries, pattern_ptrs);
    const orders = try gpa.dupe(u8, entries[0..order_len]);
    errdefer gpa.free(orders);
    const instruments = try gpa.alloc(Instrument, instrument_count);
    errdefer gpa.free(instruments);
    for (instruments, 0..) |*instrument, i| {
        const start: usize = fmt.readU16Le(instrument_ptrs, i * 2);
        if (start == 0) {
            instrument.* = .{};
            continue;
        }
        if (start < reader.seek or start + 50 > bytes.len) return error.InvalidFmk;
        instrument.* = Instrument.parse(bytes[start..][0..50], flags.opl3);
    }
    const patterns = try gpa.alloc(Pattern, pattern_count);
    errdefer gpa.free(patterns);
    for (patterns, 0..) |*pattern, i| {
        @memset(pattern, .{});
        const start: usize = fmt.readU32Le(pattern_ptrs, i * 4);
        if (start == 0) continue;
        if (start < reader.seek or start > bytes.len - 2) return error.InvalidFmk;
        const size: usize = fmt.readU16Le(bytes, start);
        if (size > bytes.len - start - 2) return error.InvalidFmk;
        try readPattern(pattern, bytes[start + 2 ..][0..size], track_count, instrument_count);
        for (pattern) |r| if (r.jump) |order| {
            if (order >= order_len) return error.InvalidFmk;
        };
    }
    var song = Song{
        .title = .init(binary.text(bytes[4..32])),
        .author = .init(binary.text(bytes[32..60])),
        .flags = flags,
        .rate = if (bytes[63] == 0) 50 else bytes[63],
        .initial_speed = if (bytes[64] == 0) 6 else bytes[64],
        .track_count = track_count,
        .orders = orders,
        .instruments = instruments,
        .patterns = patterns,
    };
    var used = false;
    for (song.tracks[0..track_count], 0..) |*track, i| {
        const pan = (bytes[77 + i / 4] >> @intCast(2 * (i % 4))) & 3;
        track.* = try Track.parse(bytes[82 + i], pan, flags);
        if (track.kind != .unused) used = true;
    }
    if (!used) return error.InvalidFmk;
    try song.linkPairs();
    song.measure();
    return song;
}

fn pitchFor(note: u8) u16 {
    return @as(u16, @min(note / 12, 7)) * octave_span + fnums[note % 12];
}

const Wave = enum(u8) {
    sine = 1,
    ramp,
    square,
    absolute,
    pulse,

    const sine_table = blk: {
        @setEvalBranchQuota(3000);
        var result: [256]i8 = undefined;
        for (&result, 0..) |*v, i| {
            const angle = (@as(f64, @floatFromInt(i)) + 0.29) * std.math.tau / 256;
            v.* = @intFromFloat(@round(127 * @sin(angle)));
        }
        break :blk result;
    };

    fn offset(self: Wave, phase: *u8, param: u8, divisor: i16) i16 {
        const speed = param >> 4;
        const depth = param & 15;
        if (depth == 0) return 0;
        const value: i16 = switch (self) {
            .sine => sine_table[phase.*],
            .ramp => 127 - @as(i16, phase.*),
            .square => if (phase.* < 128) 127 else -127,
            .absolute => @abs(sine_table[phase.*]),
            .pulse => @max(0, sine_table[phase.*]),
        };
        phase.* +%= (speed * 2) -| 1;
        return @divTrunc(value, divisor - depth);
    }
};

const Voice = struct {
    patch: Patch = .{},
    pan: Pan = .center,
    instrument: u8 = 0,
    note: u8 = 0,
    keyed: bool = false,
    pitch: u16 = 0,
    target: u16 = 0,
    volume: u8 = 0,
    levels: [2]u8 = .{ 16, 0 },
    wave: Wave = .sine,
    vib_phase: u8 = 0,
    trem_phase: u8 = 0,
    memory: u8 = 0,
    retrig_wait: u8 = 0,
    effect: Effect = .{},

    fn volumeLevel(self: *const Voice, op: usize, change: i16) u8 {
        const base: i16 = self.patch.ops[op].level & 63;
        return @intCast(std.math.clamp(base + self.volume + change, 0, 63));
    }

    fn setLevel(self: *Voice, chip: fmt.Chip, t: Track, op: usize, level: u8) void {
        self.levels[op] = level;
        t.writeOp(chip, op, 0x40, (self.patch.ops[op].level & 0xc0) | level);
    }

    fn writeLevels(self: *Voice, chip: fmt.Chip, t: Track) void {
        for (0..2) |op| self.setLevel(chip, t, op, self.volumeLevel(op, 0));
    }

    fn writeControl(self: *const Voice, chip: fmt.Chip, t: Track, flags: Flags) void {
        const pan: u8 = if (!flags.opl3) 0 else if (!flags.stereo) 0x30 else @as(u8, @backingInt(self.pan)) << 4;
        t.write(chip, 0xc0, self.patch.connection | pan);
    }

    fn program(self: *Voice, chip: fmt.Chip, t: Track, flags: Flags) void {
        for (self.patch.ops, 0..) |op, i| {
            t.writeOp(chip, i, 0x20, op.flags);
            self.setLevel(chip, t, i, self.volumeLevel(i, 0));
            t.writeOp(chip, i, 0x60, op.attack_decay);
            t.writeOp(chip, i, 0x80, op.sustain_release);
            t.writeOp(chip, i, 0xe0, op.wave);
        }
        self.writeControl(chip, t, flags);
    }

    fn writePitch(self: *const Voice, chip: fmt.Chip, t: Track, value: u16) void {
        if (t.secondary()) return;
        const block: u8 = @intCast(@min((value -| octave_span) / octave_span, 7));
        const fnum = @min(1023, value - @as(u16, block) * octave_span);
        const key: u8 = if (self.keyed and t.kind.keyMask() == 0) 0x20 else 0;
        t.write(chip, 0xa0, @truncate(fnum));
        t.write(chip, 0xb0, key | (block << 2) | @as(u8, @intCast(fnum >> 8)));
    }

    fn release(self: *Voice, chip: fmt.Chip, t: Track, rhythm: *u8) void {
        self.keyed = false;
        if (t.kind.keyMask() != 0) {
            rhythm.* &= ~t.kind.keyMask();
            chip.writeReg(0xbd, rhythm.*);
        } else if (!t.secondary()) t.write(chip, 0xb0, 0x1c);
    }

    fn strike(self: *Voice, chip: fmt.Chip, t: Track, rhythm: *u8) void {
        self.release(chip, t, rhythm);
        self.keyed = true;
        self.writePitch(chip, t, self.pitch);
        if (t.kind.keyMask() != 0) {
            rhythm.* |= t.kind.keyMask();
            chip.writeReg(0xbd, rhythm.*);
        }
    }

    fn edit(self: *Voice, chip: fmt.Chip, t: Track, flags: Flags, index: usize, param: u8) void {
        const op = &self.patch.ops[index];
        const field = param >> 4;
        const value = param & 15;
        switch (field) {
            1 => {
                op.flags = (op.flags & 0xf0) | value;
                t.writeOp(chip, index, 0x20, op.flags);
            },
            2 => {
                op.level = (op.level & 63) | (value << 6);
                self.setLevel(chip, t, index, self.levels[index]);
            },
            3, 4 => {
                op.attack_decay = if (field == 3) (op.attack_decay & 15) | (value << 4) else (op.attack_decay & 0xf0) | value;
                t.writeOp(chip, index, 0x60, op.attack_decay);
            },
            5, 6 => {
                op.sustain_release = if (field == 5) (op.sustain_release & 15) | (value << 4) else (op.sustain_release & 0xf0) | value;
                t.writeOp(chip, index, 0x80, op.sustain_release);
            },
            7 => {
                op.wave = value & @as(u8, if (flags.opl3) 7 else 3);
                t.writeOp(chip, index, 0xe0, op.wave);
            },
            8 => {
                self.patch.connection = (self.patch.connection & 1) | ((value & 7) << 1);
                self.writeControl(chip, t, flags);
            },
            else => {},
        }
    }

    fn beginRow(self: *Voice, chip: fmt.Chip, t: Track, song: *const Song, cell: Cell, rhythm: *u8) void {
        const previous = self.effect.cmd;
        self.effect = cell.effect;
        const cmd = self.effect.cmd;
        if (cmd.remembers()) {
            if (self.effect.param != 0) self.memory = self.effect.param;
            self.effect.param = self.memory;
        }
        const param = self.effect.param;
        if (cell.volume) |value| self.volume = value;
        const instrument = cell.instrument orelse self.instrument;
        if (self.instrument != instrument) {
            self.instrument = instrument;
            self.patch = song.instruments[self.instrument - 1].patch;
            self.program(chip, t, song.flags);
        } else if (cell.volume != null or (previous == .tremolo and cmd != .tremolo)) {
            self.writeLevels(chip, t);
        }
        if (!t.secondary()) switch (cell.note) {
            .none => if (self.keyed and (previous == .vibrato or previous == .arpeggio) and cmd != previous) self.writePitch(chip, t, self.pitch),
            .cut => self.release(chip, t, rhythm),
            .pitch => |note| {
                self.note = note;
                self.target = pitchFor(note);
                if (cmd != .portamento or !self.keyed) {
                    self.pitch = self.target;
                    self.strike(chip, t, rhythm);
                }
            },
        };
        switch (cmd) {
            .modulator, .carrier => self.edit(chip, t, song.flags, @intFromBool(cmd == .carrier), param),
            .mod_level, .car_level => self.setLevel(chip, t, @intFromBool(cmd == .car_level), 63 - @min(param, 63)),
            .pan => if (song.flags.stereo) {
                self.pan = Pan.fromCode((param & 15) -% 1);
                self.writeControl(chip, t, song.flags);
            },
            .waveform => if (param >= 1 and param <= 5) {
                self.wave = @fromBackingInt(param);
            },
            .retrigger => if (previous != .retrigger or cell.note == .pitch) {
                self.retrig_wait = if (cell.note == .pitch) param else 0;
            },
            else => {},
        }
    }

    fn slideVolume(self: *Voice, chip: fmt.Chip, t: Track, tick: u8, param: u8) void {
        const x = param >> 4;
        const y = param & 15;
        const fine = x == 15 or y == 15;
        if (tick != 0 and (fine or tick % 5 != 0)) return;
        if (y == 15 or (y == 0 and x != 15)) {
            self.volume -|= x;
        } else if (x == 15 or x == 0) {
            self.volume = @min(63, self.volume + y);
        } else return;
        self.writeLevels(chip, t);
    }

    fn advance(self: *Voice, chip: fmt.Chip, t: Track, rhythm: *u8, tick: u8) void {
        const cmd = self.effect.cmd;
        const param = self.effect.param;
        const x = param >> 4;
        const y = param & 15;
        switch (cmd) {
            .volume_slide => self.slideVolume(chip, t, tick, param),
            .tremolo => {
                const delta = self.wave.offset(&self.trem_phase, param, 17);
                const op: usize = if (t.kind.accepts(1)) 1 else 0;
                self.setLevel(chip, t, op, self.volumeLevel(op, delta));
            },
            else => {},
        }
        if (!self.keyed or t.secondary()) return;
        switch (cmd) {
            .slide_down, .slide_up => {
                if ((x == 15 or y == 15) and tick != 0) return;
                const amount = if (x == 15) y else if (y == 15) x else param;
                self.pitch = if (cmd == .slide_up) @min(9 * octave_span - 1, self.pitch + amount) else self.pitch -| amount;
            },
            .portamento => {
                if (self.pitch == self.target) return;
                self.pitch = if (self.pitch < self.target) @min(self.target, self.pitch + param) else @max(self.target, self.pitch -| param);
            },
            .vibrato => {
                const delta = self.wave.offset(&self.vib_phase, param, 16);
                return self.writePitch(chip, t, @intCast(@max(0, @as(i32, self.pitch) + delta)));
            },
            .retrigger => {
                if (param == 0) return;
                if (self.retrig_wait == 0) {
                    self.strike(chip, t, rhythm);
                    self.retrig_wait = param;
                }
                self.retrig_wait -= 1;
                return;
            },
            .arpeggio => {
                const step = switch (tick % 3) {
                    1 => x,
                    2 => y,
                    else => 0,
                };
                return self.writePitch(chip, t, pitchFor(@min(95, self.note + step)));
            },
            else => return,
        }
        self.writePitch(chip, t, self.pitch);
    }
};

const Source = struct {
    song: Song,
    sample_rate: u32,
    fraction: u32 = 0,
    voices: [max_tracks]Voice = @splat(.{}),
    rhythm: u8 = 0,
    position: Position = .{},
    speed: u8 = 0,
    tick: u8 = 0,
    elapsed: u32 = 0,
    initialized: bool = false,
    shown: view.Playhead = .{},

    fn begin(self: *Source, chip: fmt.Chip) void {
        const song = &self.song;
        self.speed = song.initial_speed;
        self.rhythm = song.flags.rhythmReg();
        self.position = .{};
        self.voices = @splat(.{});
        self.shown = .{};
        if (song.flags.opl3) {
            chip.writeReg(0x105, 1);
            chip.writeReg(0x104, song.pair_mask);
        }
        fm.enableWaveSelect(chip);
        chip.writeReg(8, 0x40);
        chip.writeReg(0xbd, self.rhythm);
        for (song.tracks[0..song.track_count], 0..) |t, i| {
            if (t.kind == .unused) continue;
            t.write(chip, 0xb0, 0);
            self.voices[i].pan = t.pan;
            self.voices[i].program(chip, t, song.flags);
        }
        self.initialized = true;
    }

    pub fn step(self: *Source, chip: fmt.Chip) fmt.StepResult {
        if (!self.initialized) self.begin(chip);
        const song = &self.song;
        const row = song.row(self.position);
        if (self.tick == 0) {
            self.speed = row.speed orelse self.speed;
            self.shown = .{
                .order = self.position.order,
                .pattern = song.orders[self.position.order],
                .row = self.position.row,
                .speed = self.speed,
                .tempo = song.rate,
                .last_instrument = self.shown.last_instrument,
                .flags = .{ .has_order = true, .has_pattern = true, .has_row = true, .has_speed = true, .has_tempo = true, .has_tick = true },
            };
            for (song.tracks[0..song.track_count], 0..) |t, i| {
                if (t.kind == .unused) continue;
                const cell = row.cells[i];
                if (cell.instrument) |number| self.shown.last_instrument = number;
                self.voices[i].beginRow(chip, t, song, cell, &self.rhythm);
            }
        }
        for (song.tracks[0..song.track_count], 0..) |t, i| {
            if (t.kind != .unused) self.voices[i].advance(chip, t, &self.rhythm, self.tick);
        }
        self.shown.tick = self.elapsed;
        self.elapsed +%= 1;
        const frames = fmt.rescale(1, song.rate, self.sample_rate, &self.fraction);
        self.tick += 1;
        if (self.tick < self.speed) return .{ .frames = frames };
        self.tick = 0;
        const done = std.meta.eql(self.position, song.last);
        if (row.next(self.position, @intCast(song.orders.len))) |next| self.position = next else self.initialized = false;
        if (done) self.elapsed = 0;
        return .{ .frames = frames, .done = done };
    }

    pub fn info(self: *Source) fmt.TrackInfo {
        const song = &self.song;
        return .{
            .format_name = format_name,
            .title = if (song.title.len == 0) null else song.title.slice(),
            .title_embedded = song.title.len != 0,
            .artist = if (song.author.len == 0) null else song.author.slice(),
            .chip = if (song.flags.opl3) .opl3 else .opl2,
            .system = if (song.flags.opl3) "OPL3" else "OPL2",
            .loop = true,
        };
    }

    pub fn durationFrames(self: *Source) u64 {
        return @as(u64, self.song.ticks) * self.sample_rate / self.song.rate;
    }

    pub fn playhead(self: *Source) view.Playhead {
        return self.shown;
    }

    pub fn channelState(self: *Source) view.ChannelStateBank {
        var result: view.ChannelStateBank = .{ .channels = self.song.track_count };
        for (self.song.tracks[0..self.song.track_count], 0..) |t, i| {
            if (t.kind == .unused) continue;
            const v = &self.voices[i];
            const lead = if (t.secondary()) &self.voices[t.partner.?] else v;
            result.slots[i] = .{
                .instrument = if (v.instrument == 0) view.instrument_none else v.instrument,
                .note_code = if (lead.keyed) lead.note + 1 else 0,
                .keyed = lead.keyed,
                .vol_mod = if (t.kind.accepts(0)) 63 - v.levels[0] else 0,
                .vol_car = if (t.kind.accepts(1)) 63 - v.levels[1] else 0,
                .panning = if (v.pan == .center) 0 else @backingInt(v.pan),
                .effects = .{ v.effect.display(), .{} },
            };
        }
        return result;
    }

    pub fn patternView(self: *Source) view.PatternView {
        return .init(self, .{
            .grid = .shared_pattern,
            .occupancy = .independent,
            .columns = &columns,
            .effect_style = .letter_param,
            .inst_digits = .decimal,
            .vol_digits = .decimal,
            .cell_template = .{ .width = 13 },
            .channels = self.song.track_count,
            .rows_per_pattern = rows,
            .num_patterns = @intCast(self.song.patterns.len),
            .rate_text = if (self.song.rate == 50) "50 Hz" else "",
            .fnum_notes = &fnums,
        });
    }

    pub fn orderView(self: *Source) view.OrderView {
        return .init(self, .{
            .len = @intCast(self.song.orders.len),
            .kind = .shared_index,
        });
    }

    pub fn instrumentBank(self: *Source) view.InstrumentBank {
        return .init(self, .{
            .count = @intCast(self.song.instruments.len + 1),
        });
    }

    pub fn cellAt(self: *Source, pattern: u16, row: u16, channel: u16) view.Cell {
        if (pattern >= self.song.patterns.len or row >= rows or channel >= self.song.track_count) return .{};
        return self.song.patterns[pattern][row].cells[channel].display();
    }

    pub fn channelInfo(self: *Source, channel: u16) view.ChannelInfo {
        if (channel >= self.song.track_count) return .{ .present = false };
        const t = self.song.tracks[channel];
        if (t.kind == .unused) return .{ .present = false };
        return .{
            .kind = if (t.kind.keyMask() != 0) .drum else .fm,
            .opl_voice = t.voice,
            .four_op_pair = t.partner,
            .four_op_role = if (t.secondary()) .hi else if (t.partner != null) .lo else .none,
            .pan = t.pan.position(),
        };
    }

    pub fn effectLexicon(_: *Source, cmd: u8, _: u16) view.EffectDesc {
        if (cmd < 'A' or cmd > 'Z') return .{};
        const code: Command = @fromBackingInt(cmd - 'A' + 1);
        return .{ .text = code.description() };
    }

    pub fn orderEntry(self: *Source, index: u16) view.OrderEntry {
        if (index >= self.song.orders.len) return .{ .kind = .end };
        return .{ .kind = .pattern, .pattern = self.song.orders[index] };
    }

    pub fn instrumentAt(self: *Source, index: u16) view.InstrumentInfo {
        if (index == 0 or index > self.song.instruments.len) return .{};
        const instrument = &self.song.instruments[index - 1];
        return .{ .name = instrument.name.slice(), .patch = .{ .opl_2op = instrument.patch.info() } };
    }

    pub fn deinit(self: *Source, gpa: std.mem.Allocator) void {
        self.song.deinit(gpa);
        gpa.destroy(self);
    }
};

pub fn load(gpa: std.mem.Allocator, data: []const u8, ctx: fmt.LoadContext) anyerror!?fmt.MusicSource {
    if (!std.mem.startsWith(u8, data, "FMK!")) return null;
    const song = parse(gpa, data) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidFmk,
    };
    errdefer song.deinit(gpa);
    const source = try gpa.create(Source);
    source.* = .{ .song = song, .sample_rate = ctx.sample_rate };
    return fmt.MusicSource.init(source, visualizer_name);
}

const Fixture = struct {
    version: u8 = 2,
    flags: u8 = 0,
    speed: u8 = 1,
    tracks: []const u8 = &.{8},
    orders: []const u8 = &.{0},

    fn write(self: Fixture, storage: *[512]u8, events: []const u8, row_count: u8) []u8 {
        const header: usize = if (self.version == 1) 102 else 100;
        const table = header + self.orders.len;
        const instrument = table + 8;
        const pattern = instrument + 50;
        const length = events.len + rows - row_count;
        const file = storage[0 .. pattern + 2 + length];
        @memset(file, 0);
        @memcpy(file[0..8], "FMK!Test");
        @memcpy(file[32..36], "Caf\x82");
        @memcpy(file[60..65], &[_]u8{ 0xf4, self.version, self.flags, 50, self.speed });
        @memcpy(file[74..77], &[_]u8{ @intCast(self.orders.len), 1, 1 });
        @memset(file[82..header], 255);
        @memcpy(file[82..][0..self.tracks.len], self.tracks);
        @memcpy(file[header..table], self.orders);
        std.mem.writeInt(u16, file[table + 2 ..][0..2], @intCast(instrument), .little);
        std.mem.writeInt(u32, file[table + 4 ..][0..4], @intCast(pattern), .little);
        @memcpy(file[instrument + 12 ..][0..4], "Lead");
        @memcpy(file[instrument + 39 .. pattern], &[_]u8{ 0xa1, 0xc2, 0x84, 0x41, 0xf3, 0xd4, 0x76, 0x59, 7, 5, 9 });
        std.mem.writeInt(u16, file[pattern..][0..2], @intCast(length), .little);
        @memcpy(file[pattern + 2 ..][0..events.len], events);
        return file;
    }

    fn source(self: Fixture, events: []const u8, row_count: u8) !fmt.MusicSource {
        var storage: [512]u8 = undefined;
        return (try load(std.testing.allocator, self.write(&storage, events, row_count), test_context)).?;
    }
};

const test_context = fmt.LoadContext{ .sample_rate = 44100, .chip = fmt.noop_chip };

const Trace = struct {
    registers: [512]u8 = @splat(0),
    strikes: usize = 0,

    fn write(ptr: *anyopaque, address: u16, value: u8) void {
        const self: *Trace = @ptrCast(@alignCast(ptr));
        const reg = address & 255;
        if (reg >= 0xb0 and reg <= 0xb8 and self.registers[address] & 0x20 == 0 and value & 0x20 != 0) self.strikes += 1;
        self.registers[address] = value;
    }

    fn flush(_: *anyopaque) void {}

    fn step(self: *Trace, source: fmt.MusicSource) void {
        _ = source.step(.{ .ptr = self, .vtable = &.{ .writeReg = write, .flush = flush } });
    }

    fn fnum(self: *const Trace) u16 {
        return @as(u16, self.registers[0xb0] & 3) << 8 | self.registers[0xa0];
    }
};

test "FMK pairs follow physical voices and keep independent operators and stereo positions" {
    const fixture = Fixture{ .flags = 3, .tracks = &.{ 13 * 8 + 6, 10 * 8 + 6 } };
    const src = try fixture.source(&.{
        0xe1, 0x23, 1,    5,    19, 3,    0x22, 0x31, 1,    0,
        0x81, 13,   0x17, 0x82, 3,  0x83, 0,    0x22, 0xfe, 255,
        0,
    }, 3);
    defer src.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings("Test", src.info().title.?);
    try std.testing.expectEqualStrings("Café", src.info().artist.?);
    try std.testing.expect(src.info().chip == .opl3);
    const views = src.views();
    const p = views.pattern.?;
    try std.testing.expectEqual(18, p.channels);
    try std.testing.expectEqual(1, p.channelInfo.?(p.ctx, 0).four_op_pair.?);
    try std.testing.expect(p.channelInfo.?(p.ctx, 0).four_op_role == .hi);
    try std.testing.expectEqual(9, p.channelInfo.?(p.ctx, 1).opl_voice.?);
    try std.testing.expect(!p.channelInfo.?(p.ctx, 2).present);
    const event = p.cell(p.ctx, 0, 0, 0);
    try std.testing.expectEqual(5, event.volume.?);
    try std.testing.expectEqual(1, event.instrument.?);
    try std.testing.expectEqual('S', event.effects[0].cmd);
    try std.testing.expectEqualStrings("stereo", p.effectLexicon.?(p.ctx, 'S', 3).text);
    try std.testing.expect(p.cell(p.ctx, 0, 2, 1).note == .cut);
    try std.testing.expectEqual(0, views.order.?.entry(views.order.?.ctx, 0).pattern);
    const bank = views.instruments.?;
    try std.testing.expectEqualStrings("Lead", bank.get(bank.ctx, 1).name);
    try std.testing.expectEqual(7, bank.get(bank.ctx, 1).patch.opl_2op.ops[0].wave);
    var trace = Trace{};
    trace.step(src);
    const r = &trace.registers;
    try std.testing.expectEqual(1, r[0x105]);
    try std.testing.expectEqual(8, r[0x104]);
    try std.testing.expectEqual(0x19, r[0x1c0]);
    try std.testing.expectEqual(0x29, r[0x1c3]);
    try std.testing.expectEqual(0x89, r[0x148]);
    try std.testing.expectEqual(0x46, r[0x14b]);
    try std.testing.expectEqual(0x2d, r[0x1b0]);
    try std.testing.expectEqual(0, r[0x1b3]);
    try std.testing.expectEqual(1, trace.strikes);
    try std.testing.expectEqual(37, src.channelState().?.slots[0].note_code);
    try std.testing.expectEqual(57, src.channelState().?.slots[0].vol_car);
    trace.step(src);
    try std.testing.expectEqual(0xa7, r[0x128]);
    try std.testing.expectEqual(0x17, r[0x1c0]);
    trace.step(src);
    try std.testing.expect(!src.channelState().?.slots[0].keyed);
    try std.testing.expectEqual(0x1c, r[0x1b0]);
}

test "FMK type 1 rhythm tracks share operators and release individual percussion keys" {
    const fixture = Fixture{ .version = 1, .flags = 0x1c, .tracks = &.{ 65, 74, 75, 68, 61 } };
    const src = try fixture.source(&.{
        0x21, 0x21, 1,   0x22, 0x32, 1,   0x23, 0x43, 1, 0x24, 0x54, 1, 0x25, 0x12, 1, 0,
        0x21, 0xfe, 255, 0x24, 0xfe, 255, 0,
    }, 2);
    defer src.deinit(std.testing.allocator);
    const p = src.views().pattern.?;
    try std.testing.expectEqual(20, p.channels);
    try std.testing.expect(p.channelInfo.?(p.ctx, 0).kind == .drum);
    try std.testing.expect(src.info().chip == .opl2);
    var trace = Trace{};
    trace.step(src);
    const r = &trace.registers;
    try std.testing.expectEqual(0xff, r[0xbd]);
    try std.testing.expectEqual(0xa1, r[0x31]);
    try std.testing.expectEqual(0xc2, r[0x34]);
    try std.testing.expectEqual(3, r[0xf2]);
    try std.testing.expectEqual(0, trace.strikes);
    trace.step(src);
    try std.testing.expectEqual(0xf6, r[0xbd]);
}

test "FMK pitch effects reuse parameters, glide across octaves and retrigger at the given interval" {
    const src = try (Fixture{ .speed = 3 }).source(&.{
        0xa1, 0x3c, 1,    5,  2,    0,
        0x81, 6,    0,    0,  0xa1, 0x41,
        255,  7,    8,    0,  0x81, 7,
        0,    0,    0x81, 10, 0x47, 0,
        0xa1, 0x31, 1,    9,  2,    0,
        0x81, 9,    0,    0,
    }, 7);
    defer src.deinit(std.testing.allocator);
    var trace = Trace{};
    for ([_]u16{ 649, 647, 645, 647, 649, 651, 659, 667, 675, 683, 345, 345, 345, 435, 517 }) |expected| {
        trace.step(src);
        try std.testing.expectEqual(expected, trace.fnum());
    }
    try std.testing.expectEqual(1, trace.strikes);
    try std.testing.expectEqual(4, (trace.registers[0xb0] >> 2) & 7);
    for (0..6) |_| trace.step(src);
    try std.testing.expectEqual(4, trace.strikes);
}

test "FMK volume, LFO and operator commands preserve the other register fields" {
    const src = try (Fixture{}).source(&.{
        0xe1, 0x31, 1,    6,    14,   3,    0,
        0x81, 8,    0x18, 0,    0x81, 18,   0x19,
        0,    0x81, 4,    0xf2, 0,    0x81, 4,
        0x1f, 0,    0x81, 20,   60,   0,    0x81,
        21,   63,   0,    0x81, 13,   0x21, 0,
        0x81, 3,    0x42, 0,    0x41, 63,   0,
    }, 10);
    defer src.deinit(std.testing.allocator);
    var trace = Trace{};
    const r = &trace.registers;
    trace.step(src);
    try std.testing.expectEqual(1, r[0xe3]);
    trace.step(src);
    try std.testing.expectEqual(360, trace.fnum());
    trace.step(src);
    try std.testing.expectEqual(345, trace.fnum());
    try std.testing.expectEqual(0x56, r[0x43]);
    trace.step(src);
    try std.testing.expectEqual(0x49, r[0x43]);
    trace.step(src);
    try std.testing.expectEqual(0x48, r[0x43]);
    trace.step(src);
    try std.testing.expectEqual(0x83, r[0x40]);
    trace.step(src);
    try std.testing.expectEqual(0x40, r[0x43]);
    trace.step(src);
    try std.testing.expectEqual(0x43, r[0x40]);
    trace.step(src);
    try std.testing.expectEqual(0xd2, r[0x63]);
    trace.step(src);
    try std.testing.expectEqual(0x7f, r[0x40]);
    try std.testing.expectEqual(0x7f, r[0x43]);
}

test "FMK pattern breaks and jumps share duration and playback order" {
    const fixture = Fixture{ .tracks = &.{ 8, 16 }, .orders = &.{ 0, 0 } };
    const src = try fixture.source(&.{
        0x81, 1,    2, 0x82, 16,   2, 0,
        0,    0x81, 1, 3,    0x82, 2, 0,
        0,
    }, 3);
    defer src.deinit(std.testing.allocator);
    try std.testing.expectEqual(5 * 882, src.durationFrames().?);
    for (0..2) |_| {
        const result = fmt.testDrain(src, fmt.noop_chip, 5);
        try std.testing.expect(result.done);
        try std.testing.expectEqual(src.durationFrames().?, result.frames);
        const head = src.playhead().?;
        try std.testing.expectEqual(1, head.order);
        try std.testing.expectEqual(2, head.row);
        try std.testing.expectEqual(3, head.speed);
        try std.testing.expectEqual(4, head.tick);
    }
}

fn loadAndRelease(gpa: std.mem.Allocator, file: []const u8) !void {
    const src = (try load(gpa, file, test_context)).?;
    src.deinit(gpa);
}

test "FMK declines unrelated files and fails cleanly on truncated pointers, malformed events and allocation failures" {
    var storage: [512]u8 = undefined;
    const fixture = Fixture{};
    const file = fixture.write(&storage, &.{ 0x21, 0x31, 1, 0 }, 1);
    const gpa = std.testing.allocator;
    try std.testing.expect((try load(gpa, "FMC!", test_context)) == null);
    try std.testing.checkAllAllocationFailures(gpa, loadAndRelease, .{file});
    for ([_]usize{ 4, 60, 99, 100, 104, 108, 158, 160, file.len - 1 }) |length| {
        try std.testing.expectError(error.InvalidFmk, load(gpa, file[0..length], test_context));
    }
    const Change = struct { usize, u8 };
    for ([_]Change{ .{ 60, 0 }, .{ 61, 3 }, .{ 76, 65 }, .{ 82, 14 }, .{ 100, 1 }, .{ 101, 1 }, .{ 103, 250 }, .{ 108, 255 }, .{ 159, 1 }, .{ 161, 0x33 }, .{ 162, 0x1d }, .{ 163, 2 } }) |change| {
        const offset, const value = change;
        const old = file[offset];
        file[offset] = value;
        try std.testing.expectError(error.InvalidFmk, load(gpa, file, test_context));
        file[offset] = old;
    }
    try std.testing.expectError(error.InvalidFmk, (Fixture{ .flags = 3, .tracks = &.{14} }).source(&.{}, 0));
    try std.testing.expectError(error.InvalidFmk, fixture.source(&.{ 0x81, 2, 1, 0 }, 1));
    try std.testing.expectError(error.InvalidFmk, fixture.source(&.{ 0x81, 16, 64, 0 }, 1));
}

test "FMK ends at a null pattern pointer or consecutive missing tail patterns" {
    const table = &[_]u8{ 50, 0, 0, 0, 100, 0, 0, 0, 0, 0, 0, 0 };
    try std.testing.expectEqual(2, try orderLength(&.{ 0, 1, 2, 0 }, table));
    try std.testing.expectEqual(2, try orderLength(&.{ 0, 1, 2, 3 }, table[0..8]));
    try std.testing.expectError(error.InvalidFmk, orderLength(&.{ 0, 1, 2, 0 }, table[0..8]));
    try std.testing.expectError(error.InvalidFmk, orderLength(&.{ 0, 1, 2 }, table[0..8]));
}
