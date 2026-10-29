//
// Copyright (c) 2026 Bitdancer (github.com/RealBitdancer).
// SPDX-License-Identifier: MIT
//

const std = @import("std");
const fmt = @import("../format.zig");
const binary = @import("../binary.zig");
const cp437 = @import("../cp437.zig");
const fm = @import("../fm.zig");
const pcm = @import("../pcm.zig");
const view = @import("../view.zig");

pub const format_name = "S3M";
pub const invalid_file = fmt.invalidFile(error.InvalidS3m, "Scream Tracker 3");
pub const extensions = &.{ ".s3m", ".as3m" };
pub const visualizer_name = "tracker";
pub const view_caps = view.ViewCaps.forSource(Source);
pub const format = fmt.Format.init(@This());

const rows = 64;
const tracks = 32;
const pcm_count = 16;
const voice_count = pcm_count + 9;
const end_order = 255;
const skip_order = 254;
const empty = 255;
const key_off = 254;
const columns = [_]view.ColumnId{ .note, .instrument, .volume, .effect };
const c4_rate = 8363;
const periods = [_]u32{ 1712, 1616, 1524, 1440, 1356, 1280, 1208, 1140, 1076, 1016, 960, 907 };
const rate_numerator = c4_rate * periods[0];
const opl_numerator = @as(u32, @intFromFloat(@round(261.626 * @as(f64, @floatFromInt(periods[0])) * 1048576.0 / 49716.0)));
const fnums = blk: {
    var values: [12]u16 = undefined;
    for (&values, periods) |*v, p| v.* = @intCast((opl_numerator + p * 8) / (p * 16));
    break :blk values;
};

const Special = enum(u4) {
    glissando = 1,
    finetune = 2,
    vibrato_wave = 3,
    tremolo_wave = 4,
    pan = 8,
    loop = 11,
    cut = 12,
    note_delay = 13,
    pattern_delay = 14,
    _,

    fn fromParam(param: u8) Special {
        return @fromBackingInt(@truncate(param >> 4));
    }
};

const Cell = struct {
    note: u8 = empty,
    instrument: u8 = 0,
    volume: u8 = empty,
    command: u8 = 0,
    param: u8 = 0,

    fn merge(self: *Cell, cell: Cell) void {
        if (cell.note != empty) self.note = cell.note;
        if (cell.instrument != 0) self.instrument = cell.instrument;
        if (cell.volume != empty) self.volume = cell.volume;
        self.command = cell.command;
        self.param = cell.param;
    }

    fn effect(self: Cell) view.Effect {
        return .{ .cmd = self.command, .param = self.param };
    }

    fn special(self: Cell) ?Special {
        return if (self.command == 'S') Special.fromParam(self.param) else null;
    }
};

const Pattern = [rows][tracks]Cell;

const Token = packed struct(u8) {
    track: u5,
    note: bool,
    volume: bool,
    effect: bool,
};

fn patternBytes(data: []const u8, offset: usize) !?[]const u8 {
    if (offset == 0) return null;
    if (offset + 2 > data.len) return error.InvalidS3m;
    const length = fmt.readU16Le(data, offset);
    if (length < 2 or offset + length > data.len) return error.InvalidS3m;
    return data[offset + 2 .. offset + length];
}

fn unpackPattern(pattern: *Pattern, bytes: ?[]const u8) !void {
    pattern.* = @splat(@splat(.{}));
    var reader: std.Io.Reader = .fixed(bytes orelse return);
    for (pattern) |*row| {
        while (true) {
            const raw = try reader.takeByte();
            if (raw == 0) break;
            const token: Token = @bitCast(raw);
            const cell = &row[token.track];
            if (token.note) {
                cell.note = try reader.takeByte();
                cell.instrument = try reader.takeByte();
                if (cell.note < key_off and (cell.note & 15 >= 12 or cell.note >= 0xa0)) return error.InvalidS3m;
            }
            if (token.volume) cell.volume = try reader.takeByte();
            if (token.effect) {
                const cmd = try reader.takeByte();
                cell.command = if (cmd >= 1 and cmd <= 26) cmd + 'A' - 1 else 0;
                const param = try reader.takeByte();
                cell.param = if (cell.command != 0) param else 0;
            }
        }
    }
}

const SampleData = struct {
    sample: pcm.Sample,
    bytes: u32,

    const Flags = packed struct(u8) {
        looping: bool,
        stereo: bool,
        wide: bool,
        reserved: u5,
    };

    fn read(gpa: std.mem.Allocator, data: []const u8, h: *const [80]u8, signed: bool, budget: *usize) !?SampleData {
        if (h[30] != 0) return error.UnsupportedS3mPacking;
        const frames = fmt.readU32Le(h, 16);
        if (frames == 0) return null;
        const flags: Flags = @bitCast(h[31]);
        const channels: u2 = if (flags.stereo) 2 else 1;
        const width: usize = if (flags.wide) 2 else 1;
        const start = (@as(usize, h[13]) << 16 | fmt.readU16Le(h, 14)) * 16;
        if (start == 0 or frames > budget.* / channels / width) return error.InvalidS3m;
        const count = @as(usize, frames) * channels;
        const size = count * width;
        if (start + size > data.len) return error.InvalidS3m;
        const loop_start = if (flags.looping) fmt.readU32Le(h, 20) else 0;
        const loop_end = if (flags.looping) fmt.readU32Le(h, 24) else 0;
        if (flags.looping and (loop_start >= loop_end or loop_end > frames)) return error.InvalidS3m;

        const decoded = try gpa.alloc(i16, count);
        const sign_mask: u16 = if (signed) 0 else 0x8000;
        for (0..channels) |side| {
            var pos = start + side * frames * width;
            for (0..frames) |frame| {
                const bits = if (flags.wide) fmt.readU16Le(data, pos) else @as(u16, data[pos]) << 8;
                decoded[frame * channels + side] = @bitCast(bits ^ sign_mask);
                pos += width;
            }
        }
        budget.* -= size;
        return .{
            .sample = .{ .data = decoded, .channels = channels, .loop_start = loop_start, .loop_end = loop_end },
            .bytes = @intCast(size),
        };
    }
};

fn adlibPatch(regs: *const [11]u8) view.OplPatch {
    var patch = view.OplPatch{ .feedback = @truncate(regs[10] >> 1), .additive = regs[10] & 1 != 0 };
    for (0..2) |i| patch.ops[i] = fmt.operatorParams(regs[i], regs[2 + i], regs[4 + i], regs[6 + i], regs[8 + i]);
    return patch;
}

const Instrument = struct {
    name: cp437.Text(28) = .{},
    filename: cp437.Text(12) = .{},
    volume: u8 = 0,
    rate: u32 = c4_rate,
    sound: union(enum) {
        none,
        adlib: view.OplPatch,
        sampled: SampleData,
    } = .none,

    fn init(name: []const u8, volume: u8, rate: u32) Instrument {
        return .{
            .name = .init(binary.text(name)),
            .volume = @min(volume, 64),
            .rate = if (rate == 0) c4_rate else rate,
        };
    }

    fn read(gpa: std.mem.Allocator, data: []const u8, offset: usize, signed: bool, budget: *usize) !Instrument {
        if (offset == 0) return .{};
        if (offset + 80 > data.len) return error.InvalidS3m;
        const h = data[offset..][0..80];
        var ins = Instrument.init(h[48..76], h[28], fmt.readU32Le(h, 32));
        ins.filename = .init(binary.text(h[1..13]));
        const scrs = std.mem.eql(u8, h[76..], "SCRS");
        switch (h[0]) {
            0, 3...7 => {},
            1 => {
                if (!scrs) return error.InvalidS3m;
                if (try SampleData.read(gpa, data, h, signed, budget)) |sample| ins.sound = .{ .sampled = sample };
            },
            2 => {
                if (!scrs and !std.mem.eql(u8, h[76..], "SCRI")) return error.InvalidS3m;
                ins.sound = .{ .adlib = adlibPatch(h[16..27]) };
            },
            else => return error.InvalidS3m,
        }
        return ins;
    }

    fn deinit(self: *const Instrument, gpa: std.mem.Allocator) void {
        if (self.sound == .sampled) gpa.free(self.sound.sampled.sample.data);
    }

    fn describe(self: *const Instrument) view.InstrumentInfo {
        return .{
            .name = self.name.slice(),
            .patch = switch (self.sound) {
                .none => .empty,
                .adlib => |patch| .{ .opl_2op = patch },
                .sampled => |s| .{ .sample = .{
                    .bytes = s.bytes,
                    .c2spd = self.rate,
                    .default_volume = self.volume,
                    .loop_start = s.sample.loop_start,
                    .loop_end = s.sample.loop_end,
                    .loop_on = s.sample.loop_end != 0,
                    .filename = self.filename.slice(),
                } },
            },
        };
    }
};

fn notePeriod(note: u8, rate: u32) u32 {
    const period = (periods[note % 12] * 16 * c4_rate >> @as(u5, @intCast(note / 12))) / rate;
    return std.math.clamp(period, 1, 32767);
}

fn oplPitch(period: u32) u16 {
    var divisor = @max(period, 64);
    var block: u16 = 0;
    while (block < 7 and opl_numerator / divisor >= 672) : (block += 1) divisor *= 2;
    return block << 10 | @as(u16, @intCast(@min(1023, (opl_numerator + divisor / 2) / divisor)));
}

fn slideVolume(volume: u8, param: u8, first: bool, fast: bool) u8 {
    const up = param >> 4;
    const down = param & 15;
    if (down == 0) return if (!first or fast or up == 15) @min(64, volume + up) else volume;
    if (up == 0) return if (!first or fast or down == 15) volume -| down else volume;
    if (first and down == 15) return @min(64, volume + up);
    if (first and up == 15) return volume -| down;
    return volume;
}

fn slideAmount(param: u8, first: bool) u32 {
    const fine: u32 = param & 15;
    return switch (param >> 4) {
        15 => if (first) fine * 4 else 0,
        14 => if (first) fine else 0,
        else => if (first) 0 else @as(u32, param) * 4,
    };
}

fn slidePan(pan: u8, param: u8, first: bool) u8 {
    const left = param >> 4;
    const right = param & 15;
    const selector: u8 = if (first) 15 else 0;
    if (left == 15 and right == 15) return pan;
    if (left == selector) return pan +| right * 4;
    if (right == selector) return pan -| left * 4;
    return pan;
}

fn retriggerVolume(volume: u8, change: u8) u8 {
    const vol: u16 = volume;
    return @intCast(@min(64, switch (change) {
        1...5 => vol -| (@as(u16, 1) << @as(u4, @intCast(change - 1))),
        6 => vol * 5 / 8,
        7 => vol / 2,
        9...13 => vol + (@as(u16, 1) << @as(u4, @intCast(change - 9))),
        14 => vol * 3 / 2,
        15 => vol * 2,
        else => vol,
    }));
}

const Lfo = struct {
    shape: u8 = 0,
    phase: u6 = 0,
    param: u8 = 0,

    fn reset(self: *Lfo) void {
        if (self.shape & 4 == 0) self.phase = 0;
    }

    fn next(self: *Lfo, scale: i32) i32 {
        const angle: i32 = self.phase;
        const sine = comptime blk: {
            var table: [64]i16 = undefined;
            for (&table, 0..) |*v, i| v.* = @intFromFloat(@round(255 * @sin(2 * std.math.pi * @as(f64, @floatFromInt(i)) / 64)));
            break :blk table;
        };
        const wave: i32 = switch (self.shape & 3) {
            0 => sine[self.phase],
            1 => angle * 8 - 256,
            2 => if (angle < 32) 255 else 0,
            else => sine[self.phase],
        };
        self.phase +%= @intCast(self.param >> 4);
        if (self.shape & 3 == 3) self.phase +%= 14;
        return @divTrunc(wave * (self.param & 15) * scale, 256);
    }
};

const Channel = struct {
    cell: Cell = .{},
    instrument: u8 = 0,
    keyed: bool = false,
    note: u8 = 0,
    period: u32 = 0,
    target: u32 = 0,
    rate: u32 = c4_rate,
    volume: u8 = 0,
    gain: u8 = 64,
    pan: u8 = 128,
    memory: u8 = 0,
    portamento: u8 = 0,
    glissando: bool = false,
    vibrato: Lfo = .{},
    tremolo: Lfo = .{},
    tremor_tick: u8 = 0,
    retrigger: u8 = 0,
    retrigger_tick: u8 = 0,
    offset: u8 = 0,
    sample_start: u32 = 0,
    sample: pcm.Voice = .{},
    sent_volume: ?u8 = null,
    sent_pitch: u16 = 0,

    fn prepare(self: *Channel) void {
        const p = self.cell.param;
        if (p != 0) self.memory = p;
        switch (self.cell.command) {
            'D', 'E', 'F', 'I', 'J', 'K', 'L', 'N', 'P', 'R', 'S', 'W' => self.cell.param = self.memory,
            'G' => if (p != 0) {
                self.portamento = p;
            },
            'H', 'U' => if (p != 0) {
                self.vibrato.param = p;
            },
            'Q' => if (p != 0) {
                self.retrigger = p;
            },
            'O' => if (p != 0) {
                self.offset = p;
            },
            'X' => if (p <= 128) {
                self.pan = @intCast(@as(u16, p) * 255 / 128);
            },
            'M' => if (p <= 64) {
                self.gain = p;
            },
            else => {},
        }
        if (self.cell.command == 'R') self.tremolo.param = self.cell.param;
        if (self.cell.command != 'Q') self.retrigger_tick = 0;
        if (self.cell.special()) |special| {
            const value = self.cell.param & 15;
            switch (special) {
                .glissando => self.glissando = value != 0,
                .vibrato_wave => self.vibrato.shape = value,
                .tremolo_wave => self.tremolo.shape = value,
                .pan => self.pan = value * 17,
                else => {},
            }
        }
    }

    fn release(self: *Channel, chip: fmt.Chip, bus: u8) void {
        if (bus >= pcm_count and self.keyed)
            chip.writeReg(0xb0 + @as(u16, bus - pcm_count), @truncate(self.sent_pitch >> 8));
        self.keyed = false;
        self.sample.active = false;
    }

    fn start(self: *Channel, chip: fmt.Chip, bus: u8, ins: *const Instrument, rate: u32, offset: u32) void {
        self.release(chip, bus);
        if (bus < pcm_count) {
            const sample = ins.sound.sampled.sample;
            self.sample.start(sample, rate_numerator / @max(self.period, 64), rate);
            self.sample.position = @as(u64, offset) << 32;
            if (offset >= sample.frames()) self.sample.active = false;
        } else {
            self.sent_pitch = 0;
        }
        self.keyed = true;
        self.retrigger_tick = 0;
        self.vibrato.reset();
        self.tremolo.reset();
    }

    fn trigger(self: *Channel, source: *Source, chip: fmt.Chip, bus: u8) void {
        const cell = self.cell;
        const glide = cell.command == 'G' or cell.command == 'L';
        if (cell.instrument != 0 and cell.instrument < source.instruments.len) {
            const ins = &source.instruments[cell.instrument];
            const compatible = if (bus < pcm_count) ins.sound == .sampled else ins.sound == .adlib;
            if (compatible) {
                if (self.instrument != cell.instrument) {
                    self.instrument = cell.instrument;
                    self.sent_volume = null;
                }
                self.sample_start = 0;
                self.volume = ins.volume;
                self.rate = ins.rate;
                source.last_instrument = self.instrument;
            }
        }
        if (cell.command == 'O') self.sample_start = @as(u32, self.offset) * 256;
        if (cell.special() == .finetune) {
            const fine_tunes = [_]u16{ 7895, 7941, 7985, 8046, 8107, 8169, 8232, 8280, 8363, 8413, 8463, 8529, 8581, 8651, 8723, 8757 };
            self.rate = fine_tunes[cell.param & 15];
        }
        if (cell.note == key_off) {
            self.release(chip, bus);
        } else if (cell.note != empty and self.instrument != 0) {
            self.note = (cell.note >> 4) * 12 + (cell.note & 15);
            self.target = notePeriod(self.note, self.rate);
            if (!glide or !self.keyed) {
                self.period = self.target;
                self.start(chip, bus, &source.instruments[self.instrument], source.sample_rate, self.sample_start);
            }
        }
        if (cell.volume <= 64) self.volume = cell.volume;
        if (cell.volume >= 128 and cell.volume <= 192) self.pan = @intCast(@as(u16, cell.volume - 128) * 255 / 64);
    }

    fn glidePeriod(self: *Channel) u32 {
        const change = @as(u32, self.portamento) * 4;
        if (self.period > self.target) {
            self.period = @max(self.period -| change, self.target);
        } else {
            self.period = @min(self.period + change, self.target);
        }
        if (!self.glissando) return self.period;
        var current = notePeriod(0, self.rate);
        for (1..120) |n| {
            const next = notePeriod(@intCast(n), self.rate);
            if (self.period * 2 >= current + next) break;
            current = next;
        }
        return current;
    }

    fn applyTick(self: *Channel, source: *Source, chip: fmt.Chip, bus: u8) void {
        const tick = source.tick;
        const first = tick == 0;
        const cmd = self.cell.command;
        const p = self.cell.param;
        const lo = p & 15;
        const hi = p >> 4;
        const delay = if (self.cell.special() == .note_delay) lo else 0;
        if (tick == delay) self.trigger(source, chip, bus);
        if (self.cell.special() == .cut and lo != 0 and tick == lo) self.release(chip, bus);
        switch (cmd) {
            'D', 'K', 'L' => self.volume = slideVolume(self.volume, p, first, source.fast_slides),
            'N' => self.gain = slideVolume(self.gain, p, first, source.fast_slides),
            'P' => self.pan = slidePan(self.pan, p, first),
            else => {},
        }
        if (self.instrument == 0) return;
        const ins = &source.instruments[self.instrument];
        var volume = self.volume;
        var period = self.period;
        switch (cmd) {
            'E', 'F' => if (self.period != 0) {
                const amount = slideAmount(p, first);
                self.period = if (cmd == 'F') self.period -| amount else @min(32767, self.period + amount);
                period = self.period;
                if (period == 0) self.release(chip, bus);
            },
            'G', 'L' => if (!first and self.target != 0) {
                period = self.glidePeriod();
            },
            'H', 'K', 'U' => if (!first) {
                const delta = self.vibrato.next(if (cmd == 'U') 2 else 8);
                period = @intCast(std.math.clamp(@as(i32, @intCast(period)) + delta, 1, 32767));
            },
            'I' => {
                if (self.tremor_tick > hi) volume = 0;
                self.tremor_tick = (self.tremor_tick + 1) % (hi + lo + 2);
            },
            'J' => {
                const extra: u8 = switch (tick % 3) {
                    1 => hi,
                    2 => lo,
                    else => 0,
                };
                period = notePeriod(self.note + extra, self.rate);
            },
            'Q' => {
                const interval = self.retrigger & 15;
                if (interval != 0 and self.retrigger_tick >= interval and self.keyed) {
                    self.volume = retriggerVolume(self.volume, self.retrigger >> 4);
                    volume = self.volume;
                    self.start(chip, bus, ins, source.sample_rate, 0);
                }
                self.retrigger_tick +|= 1;
            },
            'R' => if (!first) {
                volume = @intCast(std.math.clamp(@as(i32, volume) + self.tremolo.next(2), 0, 64));
            },
            else => {},
        }

        const gain: u8 = @intCast(@as(u32, volume) * self.gain * source.global_volume / (64 * 64));
        if (bus < pcm_count) {
            self.sample.setRate(rate_numerator / @max(period, 64), source.sample_rate);
            self.sample.pan = if (source.stereo) self.pan else 128;
            self.sample.volume = @as(u16, gain) * source.master_volume / 32;
        } else {
            self.updateFm(chip, bus - pcm_count, ins.sound.adlib, gain, period);
        }
    }

    fn updateFm(self: *Channel, chip: fmt.Chip, voice: u8, patch: view.OplPatch, gain: u8, period: u32) void {
        if (self.sent_volume != gain) {
            var adjusted = patch;
            for (adjusted.ops[0..2], 0..) |*op, i| {
                if (fm.carrier(patch, i)) op.level +|= @intCast(63 -| gain);
            }
            if (self.sent_volume == null) {
                fm.patch(chip, voice, adjusted, 127);
            } else {
                fm.patchLevel(chip, voice, adjusted, 127);
            }
            self.sent_volume = gain;
        }
        const pitch = oplPitch(period);
        if (self.keyed and pitch != self.sent_pitch) {
            chip.writeReg(0xa0 + @as(u16, voice), @truncate(pitch));
            chip.writeReg(0xb0 + @as(u16, voice), @as(u8, @intCast(pitch >> 8)) | 0x20);
            self.sent_pitch = pitch;
        }
    }
};

const Flow = struct {
    jump: ?u8 = null,
    break_row: ?u8 = null,
    repeat_row: ?u8 = null,
    delay: u8 = 0,
};

const Source = struct {
    label: []const u8 = format_name,
    title: cp437.Text(28),
    instruments: []Instrument = &.{},
    patterns: []Pattern = &.{},
    orders: [256]u8 = @splat(end_order),
    order_count: u16,
    routing: [tracks]u8,
    track_count: u16,
    active: [voice_count]bool = @splat(false),
    initial_pan: [voice_count]u8 = @splat(128),
    initial_speed: u8,
    initial_tempo: u8,
    initial_volume: u8,
    sample_rate: u32,
    master_volume: u8,
    stereo: bool,
    fast_slides: bool,
    mixed: bool = false,

    voices: [voice_count]Channel = @splat(.{}),
    order: u16 = 0,
    row: u8 = 0,
    tick: u16 = 0,
    speed: u8 = 0,
    tempo: u8 = 0,
    global_volume: u8 = 0,
    fraction: u32 = 0,
    loop_count: u8 = 0,
    loop_start: u8 = 0,
    flow: Flow = .{},
    last_instrument: u8 = 0,
    shown: view.Playhead = .{},
    restart_pending: bool = false,

    fn start(self: *Source, chip: fmt.Chip) !fmt.MusicSource {
        self.order = self.nextOrder(0) orelse return error.InvalidS3m;
        if (self.initial_speed == 0) self.initial_speed = 6;
        if (self.initial_tempo < 32) self.initial_tempo = 125;
        self.restart(chip);
        fm.enableWaveSelect(chip);
        chip.flush();
        return fmt.MusicSource.init(self, visualizer_name);
    }

    fn nextOrder(self: *const Source, from: u16) ?u16 {
        var next = from;
        while (next < self.order_count) : (next += 1) {
            const pattern = self.orders[next];
            if (pattern == end_order) return null;
            if (pattern < self.patterns.len) return next;
        }
        return null;
    }

    fn restart(self: *Source, chip: fmt.Chip) void {
        for (&self.voices, self.initial_pan, 0..) |*ch, pan, bus| {
            ch.release(chip, @intCast(bus));
            ch.* = .{ .pan = pan };
        }
        self.restart_pending = false;
        self.speed = self.initial_speed;
        self.tempo = self.initial_tempo;
        self.global_volume = self.initial_volume;
        self.fraction = 0;
        self.last_instrument = 0;
    }

    fn globalEffect(self: *Source, cell: Cell) void {
        const p = cell.param;
        const lo = p & 15;
        const hi = p >> 4;
        switch (cell.command) {
            'A' => if (p != 0) {
                self.speed = p;
            },
            'B' => self.flow.jump = p,
            'C' => {
                const target = hi * 10 + lo;
                self.flow.break_row = if (target < rows) target else 0;
            },
            'S' => switch (Special.fromParam(p)) {
                .loop => {
                    if (lo == 0) {
                        self.loop_start = self.row;
                    } else if (self.flow.repeat_row == null) {
                        if (self.loop_count == 0) self.loop_count = lo else self.loop_count -= 1;
                        if (self.loop_count != 0) {
                            self.flow.repeat_row = self.loop_start;
                        } else self.loop_start = (self.row + 1) % rows;
                    }
                },
                .pattern_delay => if (self.flow.delay == 0) {
                    self.flow.delay = lo;
                },
                else => {},
            },
            'T' => if (p >= 32) {
                self.fraction = self.fraction * p / self.tempo;
                self.tempo = p;
            },
            'V' => if (p <= 64) {
                self.global_volume = p;
            },
            else => {},
        }
    }

    fn beginRow(self: *Source) void {
        self.flow = .{};
        for (&self.voices) |*ch| ch.cell = .{};
        const cells = &self.patterns[self.orders[self.order]][self.row];
        for (cells, self.routing) |cell, bus| {
            if (bus < voice_count) self.voices[bus].cell.merge(cell);
        }
        for (&self.voices, self.active) |*ch, enabled| {
            if (!enabled) continue;
            ch.prepare();
            self.globalEffect(ch.cell);
        }
    }

    fn advanceRow(self: *Source) bool {
        self.tick = 0;
        if (self.flow.jump == null and self.flow.break_row == null) {
            if (self.flow.repeat_row) |target| {
                self.row = target;
                return false;
            }
            self.row += 1;
            if (self.row < rows) return false;
        }
        self.loop_count = 0;
        self.loop_start = 0;
        self.row = self.flow.break_row orelse 0;
        const target: u16 = if (self.flow.jump) |jump| jump else self.order + 1;
        const next = self.nextOrder(target) orelse {
            self.order = self.nextOrder(0).?;
            self.restart_pending = true;
            return true;
        };
        const wrapped = next <= self.order;
        self.order = next;
        return wrapped;
    }

    pub fn step(self: *Source, chip: fmt.Chip) fmt.StepResult {
        if (self.restart_pending) self.restart(chip);
        if (self.tick == 0) self.beginRow();
        for (&self.voices, self.active) |*ch, enabled| {
            if (enabled and ch.cell.command == 'W') self.global_volume = slideVolume(self.global_volume, ch.cell.param, self.tick == 0, self.fast_slides);
        }
        for (&self.voices, self.active, 0..) |*ch, enabled, bus| {
            if (enabled) ch.applyTick(self, chip, @intCast(bus));
        }
        self.shown = .{
            .order = self.order,
            .pattern = self.orders[self.order],
            .row = self.row,
            .tick = self.tick,
            .speed = self.speed,
            .bpm = self.tempo,
            .global_volume = self.global_volume,
            .last_instrument = self.last_instrument,
            .flags = .{ .has_order = true, .has_pattern = true, .has_row = true, .has_tick = true, .has_speed = true, .has_bpm = true, .has_global_volume = true },
        };
        const frames = fmt.rescale(5, @as(u32, self.tempo) * 2, self.sample_rate, &self.fraction);
        self.tick += 1;
        const done = self.tick >= @as(u16, self.speed) * (self.flow.delay + 1) and self.advanceRow();
        return .{ .frames = frames, .done = done };
    }

    pub fn renderPcm(self: *Source, stereo: []i32) void {
        if (!self.mixed) return;
        for (self.voices[0..pcm_count]) |*ch| ch.sample.mix(stereo);
    }

    pub fn info(self: *const Source) fmt.TrackInfo {
        const title = self.title.slice();
        return .{
            .title = if (title.len != 0) title else null,
            .title_embedded = title.len != 0,
            .format_name = self.label,
            .system = if (self.mixed) "OPL2 + PCM" else "OPL2",
            .loop = true,
        };
    }

    pub fn playhead(self: *const Source) view.Playhead {
        return self.shown;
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
            .channels = self.track_count,
            .rows_per_pattern = rows,
            .num_patterns = @intCast(self.patterns.len),
            .mixed_pcm = self.mixed,
            .fnum_notes = &fnums,
        });
    }

    pub fn orderView(self: *Source) view.OrderView {
        return .init(self, .{
            .len = self.order_count,
            .kind = .shared_index,
        });
    }

    pub fn instrumentBank(self: *Source) view.InstrumentBank {
        return .init(self, .{
            .count = @intCast(self.instruments.len),
        });
    }

    pub fn channelState(self: *const Source) view.ChannelStateBank {
        var result = view.ChannelStateBank{ .channels = self.track_count };
        for (&result.slots, self.routing) |*slot, bus| {
            if (bus >= voice_count) continue;
            const ch = &self.voices[bus];
            slot.* = .{
                .instrument = if (ch.instrument == 0) view.instrument_none else ch.instrument,
                .note_code = if (ch.period == 0) 0 else ch.note + 1,
                .keyed = if (bus < pcm_count) ch.sample.active else ch.keyed,
                .panning = if (bus < pcm_count and self.stereo) ch.pan else 128,
                .vol_car = @min(63, ch.volume),
                .effects = .{ ch.cell.effect(), .{} },
            };
        }
        return result;
    }

    pub fn deinit(self: *Source, gpa: std.mem.Allocator) void {
        gpa.free(self.patterns);
        for (self.instruments) |*ins| ins.deinit(gpa);
        gpa.free(self.instruments);
        gpa.destroy(self);
    }

    pub fn cellAt(src: *Source, pattern: u16, row: u16, track: u16) view.Cell {
        if (pattern >= src.patterns.len or row >= rows or track >= src.track_count) return .{};
        const cell = src.patterns[pattern][row][track];
        return .{
            .note = switch (cell.note) {
                empty => .none,
                key_off => .off,
                else => .{ .pitch = .{ .semitone = cell.note & 15, .octave = cell.note >> 4 } },
            },
            .instrument = if (cell.instrument == 0) null else cell.instrument,
            .volume = if (cell.volume <= 64) cell.volume else null,
            .effects = .{ cell.effect(), .{} },
        };
    }

    pub fn channelInfo(src: *Source, track: u16) view.ChannelInfo {
        if (track >= src.track_count) return .{ .present = false };
        const raw = src.routing[track];
        const bus = raw & 127;
        if (bus >= voice_count) return .{ .present = false, .kind = .control };
        const sampled = bus < pcm_count;
        return .{
            .kind = if (sampled) .pcm else .fm,
            .opl_voice = if (!sampled and raw == bus) bus - pcm_count else null,
            .muted = raw != bus,
            .pan = src.initial_pan[bus],
        };
    }

    pub fn effectLexicon(_: *Source, cmd: u8, param: u16) view.EffectDesc {
        const text: []const u8 = switch (cmd) {
            'A' => "speed",
            'B' => "order jump",
            'C' => "pattern break",
            'D' => "volume slide",
            'E' => "slide down",
            'F' => "slide up",
            'G' => "tone portamento",
            'H' => "vibrato",
            'I' => "tremor",
            'J' => "arpeggio",
            'K' => "vibrato and volume slide",
            'L' => "portamento and volume slide",
            'M' => "channel volume",
            'N' => "channel volume slide",
            'O' => "sample offset",
            'P' => "pan slide",
            'Q' => "retrigger",
            'R' => "tremolo",
            'S' => switch (Special.fromParam(@truncate(param))) {
                .glissando => "glissando",
                .finetune => "fine tune",
                .vibrato_wave => "vibrato waveform",
                .tremolo_wave => "tremolo waveform",
                .pan => "pan",
                .loop => "pattern loop",
                .cut => "note cut",
                .note_delay => "note delay",
                .pattern_delay => "pattern delay",
                else => "special",
            },
            'T' => "tempo",
            'U' => "fine vibrato",
            'V' => "global volume",
            'W' => "global volume slide",
            'X' => "pan",
            else => "",
        };
        return .{ .letter = cmd, .text = text };
    }

    pub fn orderEntry(src: *Source, index: u16) view.OrderEntry {
        if (index >= src.order_count or src.orders[index] == end_order) return .{ .kind = .end };
        if (src.orders[index] >= src.patterns.len) return .{ .kind = .skip };
        return .{ .kind = .pattern, .pattern = src.orders[index] };
    }

    pub fn instrumentAt(src: *Source, index: u16) view.InstrumentInfo {
        return if (index < src.instruments.len) src.instruments[index].describe() else .{};
    }
};

pub fn load(gpa: std.mem.Allocator, data: []const u8, ctx: fmt.LoadContext) !?fmt.MusicSource {
    if (data.len < 48 or !std.mem.eql(u8, data[44..48], "SCRM")) return null;
    if (data.len < 96 or data.len > fmt.max_input_bytes or data[29] != 16 or (data[28] != 26 and data[28] != 10)) return error.InvalidS3m;
    const order_count = fmt.readU16Le(data, 32);
    const ins_count = fmt.readU16Le(data, 34);
    const pattern_count = fmt.readU16Le(data, 36);
    const flags = fmt.readU16Le(data, 38);
    const version = fmt.readU16Le(data, 40);
    const signed = fmt.readU16Le(data, 42) == 1;
    if (order_count == 0 or order_count > 256 or ins_count > 255 or pattern_count == 0 or pattern_count > skip_order) return error.InvalidS3m;
    const ins_table = 96 + @as(usize, order_count);
    const pattern_table = ins_table + ins_count * 2;
    const pan_table = pattern_table + pattern_count * 2;
    const has_pan = data[53] == 252;
    if (pan_table + @as(usize, if (has_pan) tracks else 0) > data.len) return error.InvalidS3m;
    const src = try gpa.create(Source);
    errdefer src.deinit(gpa);
    src.* = .{
        .title = .init(binary.text(data[0..28])),
        .order_count = order_count,
        .routing = data[64..96].*,
        .track_count = tracks,
        .initial_speed = data[49],
        .initial_tempo = data[50],
        .initial_volume = @min(data[48], 64),
        .sample_rate = ctx.sample_rate,
        .master_volume = data[51] & 127,
        .stereo = data[51] & 128 != 0,
        .fast_slides = flags & 64 != 0 or version == 0x1300,
    };
    @memcpy(src.orders[0..order_count], data[96..ins_table]);
    while (src.track_count != 0 and src.routing[src.track_count - 1] == empty) src.track_count -= 1;
    var opl_channels = false;
    for (src.routing, 0..) |bus, track| {
        if (bus >= voice_count) continue;
        src.active[bus] = true;
        if (bus >= pcm_count) {
            opl_channels = true;
        } else if (src.stereo) {
            const pan: u8 = if (has_pan) data[pan_table + track] else 0;
            src.initial_pan[bus] = if (pan & 32 != 0) (pan & 15) * 17 else if (bus < 8) 51 else 204;
        }
    }
    if (!opl_channels) return error.NonOplS3m;

    src.instruments = try gpa.alloc(Instrument, ins_count + 1);
    @memset(src.instruments, .{});
    var budget: usize = fmt.max_input_bytes;
    var opl_instruments = false;
    for (src.instruments[1..], 0..) |*ins, i| {
        const offset = @as(usize, fmt.readU16Le(data, ins_table + i * 2)) * 16;
        ins.* = try Instrument.read(gpa, data, offset, signed, &budget);
        switch (ins.sound) {
            .none => {},
            .adlib => opl_instruments = true,
            .sampled => src.mixed = true,
        }
    }
    if (!opl_instruments) return error.NonOplS3m;
    src.patterns = try gpa.alloc(Pattern, pattern_count);
    for (src.patterns, 0..) |*pattern, i| {
        const offset = @as(usize, fmt.readU16Le(data, pattern_table + i * 2)) * 16;
        unpackPattern(pattern, try patternBytes(data, offset)) catch return error.InvalidS3m;
    }
    return try src.start(ctx.chip);
}

pub const FmModule = struct {
    title: []const u8,
    orders: []const u8,
    speed: u8,
    tempo: u8,
    instruments: []const FmInstrument,
    patterns: []const []const u8,

    pub const FmInstrument = struct {
        name: []const u8,
        volume: u8,
        rate: u32,
        registers: ?*const [11]u8,
    };

    pub fn create(self: FmModule, comptime label: []const u8, gpa: std.mem.Allocator, ctx: fmt.LoadContext) !fmt.MusicSource {
        if (self.orders.len > 256 or self.instruments.len > 255 or self.patterns.len > skip_order) return error.InvalidS3m;
        const src = try gpa.create(Source);
        errdefer src.deinit(gpa);
        src.* = .{
            .label = label,
            .title = .init(binary.text(self.title)),
            .order_count = @intCast(self.orders.len),
            .routing = @splat(empty),
            .track_count = voice_count - pcm_count,
            .initial_speed = self.speed,
            .initial_tempo = self.tempo,
            .initial_volume = 64,
            .sample_rate = ctx.sample_rate,
            .master_volume = 0,
            .stereo = false,
            .fast_slides = false,
        };
        @memcpy(src.orders[0..self.orders.len], self.orders);
        for (src.routing[0..src.track_count], pcm_count..) |*bus, i| {
            bus.* = @intCast(i);
            src.active[i] = true;
        }
        src.instruments = try gpa.alloc(Instrument, self.instruments.len + 1);
        src.instruments[0] = .{};
        for (src.instruments[1..], self.instruments) |*ins, item| {
            ins.* = Instrument.init(item.name, item.volume, item.rate);
            if (item.registers) |regs| ins.sound = .{ .adlib = adlibPatch(regs) };
        }
        src.patterns = try gpa.alloc(Pattern, self.patterns.len);
        for (src.patterns, self.patterns) |*pattern, bytes| {
            unpackPattern(pattern, bytes) catch return error.InvalidS3m;
        }
        return try src.start(ctx.chip);
    }
};

const TestChip = struct {
    regs: [256]u8 = @splat(0),
    keys: u16 = 0,

    fn write(ptr: *anyopaque, reg: u16, value: u8) void {
        const self: *@This() = @ptrCast(@alignCast(ptr));
        self.regs[reg] = value;
        if (reg == 0xb2 and value & 32 != 0) self.keys += 1;
    }

    fn flush(_: *anyopaque) void {}

    fn chip(self: *@This()) fmt.Chip {
        return .{ .ptr = self, .vtable = &.{ .writeReg = write, .flush = flush } };
    }
};

fn fixture(events: []const u8) [640]u8 {
    var d: [640]u8 = @splat(0);
    @memcpy(d[0..4], "Caf\x82");
    d[28] = 0x1a;
    d[29] = 16;
    d[32] = 4;
    d[34] = 2;
    d[36] = 2;
    d[42] = 2;
    @memcpy(d[44..48], "SCRM");
    d[48..52].* = .{ 64, 2, 125, 0xc0 };
    @memset(d[64..96], empty);
    d[64..67].* = .{ 18, 0, 0x90 };
    d[96..100].* = .{ 0, skip_order, 1, end_order };
    d[100] = 8;
    d[102] = 13;
    d[104] = 20;
    d[106] = 32;
    const adlib = d[128..208];
    adlib[0] = 2;
    adlib[16..27].* = .{ 0x21, 0x21, 0x14, 0, 0xf0, 0xf0, 7, 7, 0, 0, 4 };
    adlib[28] = 63;
    @memcpy(adlib[48..52], "Lead");
    @memcpy(adlib[76..80], "SCRI");
    const digital = d[208..288];
    digital[0] = 1;
    digital[14] = 18;
    digital[16] = 4;
    digital[20] = 1;
    digital[24] = 3;
    digital[28] = 64;
    digital[31] = 1;
    @memcpy(digital[48..52], "Bass");
    @memcpy(digital[76..80], "SCRS");
    d[288..292].* = .{ 128, 255, 0, 64 };
    std.mem.writeInt(u16, d[320..322], @intCast(events.len + 66), .little);
    @memcpy(d[322..][0..events.len], events);
    d[512] = 66;
    return d;
}

test "S3M borrows no input and plays a mapped FM voice beside looping unsigned PCM" {
    var d = fixture(&.{ 0x60, 0x40, 1, 43, 0xa1, 0x40, 2, 19, 0x80, 0x82, 1, 8, 0, 0x20, key_off, 0 });
    var recorder: TestChip = .{};
    const src = (try load(std.testing.allocator, &d, .{ .chip = recorder.chip(), .sample_rate = c4_rate })).?;
    defer src.deinit(std.testing.allocator);
    @memset(&d, 0);
    try std.testing.expectEqualStrings("Café", src.info().title.?);
    const pv = src.views().pattern.?;
    try std.testing.expect(pv.mixed_pcm);
    try std.testing.expectEqual(@as(u8, 2), pv.channelInfo.?(pv.ctx, 0).opl_voice.?);
    try std.testing.expect(pv.channelInfo.?(pv.ctx, 1).kind == .pcm);
    try std.testing.expect(pv.channelInfo.?(pv.ctx, 2).muted);
    try std.testing.expectEqual(@as(u8, 4), pv.cell(pv.ctx, 0, 0, 0).note.pitch.octave);
    try std.testing.expectEqual(@as(u8, 'S'), pv.cell(pv.ctx, 0, 0, 1).effects[0].cmd);
    const bank = src.views().instruments.?;
    try std.testing.expectEqualStrings("Lead", bank.get(bank.ctx, 1).name);
    try std.testing.expect(bank.get(bank.ctx, 2).patch.sample.loop_on);
    const orders = src.views().order.?;
    try std.testing.expect(orders.entry(orders.ctx, 1).kind == .skip);
    try std.testing.expect(orders.entry(orders.ctx, 3).kind == .end);

    _ = src.step(recorder.chip());
    try std.testing.expectEqual(@as(u16, 2), src.playhead().?.speed);
    try std.testing.expectEqual(@as(u8, 0x21), recorder.regs[0x22]);
    try std.testing.expectEqual(@as(u8, 20), recorder.regs[0x45]);
    try std.testing.expectEqual(43, src.channelState().?.slots[0].vol_car);
    try std.testing.expectEqual(63, src.channelState().?.slots[1].vol_car);
    try std.testing.expectEqual(@as(u8, 0x14), recorder.regs[0x42]);
    try std.testing.expectEqual(@as(u8, 0x31), recorder.regs[0xb2]);
    try std.testing.expect(recorder.regs[0xa2] >= 87 and recorder.regs[0xa2] <= 90);
    try std.testing.expect(src.channelState().?.slots[0].keyed);
    var out: [10]i32 = undefined;
    src.renderPcm(&out);
    try std.testing.expectEqualSlices(i32, &.{ 0, 0, 16256, 0, -16384, 0, 16256, 0, -16384, 0 }, &out);
    _ = src.step(recorder.chip());
    _ = src.step(recorder.chip());
    try std.testing.expect(recorder.regs[0xb2] & 32 == 0);
    try std.testing.expect(src.channelState().?.slots[1].keyed);
}

test "S3M ignores the parameters of missing and unknown commands" {
    const data = fixture(&.{ 0x80, 0, 0x3f, 0, 0x80, 27, 0x12, 0, 0x80, 1, 6 });
    const src = (try load(std.testing.allocator, &data, test_context)).?;
    defer src.deinit(std.testing.allocator);
    const pv = src.views().pattern.?;
    try std.testing.expectEqual(view.Effect{}, pv.cell(pv.ctx, 0, 0, 0).effects[0]);
    try std.testing.expectEqual(view.Effect{}, pv.cell(pv.ctx, 0, 1, 0).effects[0]);
    try std.testing.expectEqual(view.Effect{ .cmd = 'A', .param = 6 }, pv.cell(pv.ctx, 0, 2, 0).effects[0]);
}

test "S3M delayed note, note cut and fine slide run on the prescribed ticks" {
    const d = fixture(&.{ 0xa0, 0x40, 1, 19, 0xd1, 0, 0x80, 4, 0xf3, 0, 0x80, 19, 0xc1 });
    var recorder: TestChip = .{};
    const src = (try load(std.testing.allocator, &d, .{ .chip = recorder.chip(), .sample_rate = 44100 })).?;
    defer src.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(u64, 882), src.step(recorder.chip()).frames);
    try std.testing.expectEqual(@as(u16, 0), recorder.keys);
    _ = src.step(recorder.chip());
    try std.testing.expectEqual(@as(u16, 1), recorder.keys);
    for (0..3) |_| {
        _ = src.step(recorder.chip());
        try std.testing.expectEqual(@as(u8, 3), recorder.regs[0x45]);
        try std.testing.expect(recorder.regs[0xb2] & 32 != 0);
    }
    _ = src.step(recorder.chip());
    try std.testing.expect(recorder.regs[0xb2] & 32 == 0);
}

test "S3M sample offset persists until the next instrument and O00 recalls it" {
    const d = fixture(&.{ 0xa1, 0x40, 2, 15, 1, 0, 0x21, 0x41, 0, 0, 0x21, 0x42, 2, 0, 0xa1, 0x43, 2, 15, 0 });
    const src = (try load(std.testing.allocator, &d, test_context)).?;
    defer src.deinit(std.testing.allocator);
    for ([_]bool{ false, false, true, false }) |active| {
        _ = src.step(fmt.noop_chip);
        try std.testing.expectEqual(active, src.channelState().?.slots[1].keyed);
        _ = src.step(fmt.noop_chip);
    }
}

test "S3M PCM pan slides use opposite nibbles for left and right" {
    const d = fixture(&.{ 0xa1, 0x40, 2, 16, 0x10, 0, 0x81, 16, 0xf2 });
    const src = (try load(std.testing.allocator, &d, test_context)).?;
    defer src.deinit(std.testing.allocator);
    for ([_]u8{ 51, 47, 55, 55 }) |pan| {
        _ = src.step(fmt.noop_chip);
        try std.testing.expectEqual(pan, src.channelState().?.slots[1].panning);
    }
}

test "S3M additive volume preserves key scaling and pitch slides recall the last parameter" {
    var d = fixture(&.{ 0xe0, 0x40, 1, 50, 6, 4, 0, 0x80, 5, 0 });
    d[146] = 0x94;
    d[154] = 5;
    var recorder: TestChip = .{};
    const src = (try load(std.testing.allocator, &d, .{ .chip = recorder.chip(), .sample_rate = 44100 })).?;
    defer src.deinit(std.testing.allocator);
    _ = src.step(recorder.chip());
    const pitch = recorder.regs[0xa2];
    try std.testing.expectEqual(@as(u8, 0xa1), recorder.regs[0x42]);
    try std.testing.expectEqual(@as(u8, 13), recorder.regs[0x45]);
    _ = src.step(recorder.chip());
    try std.testing.expect(recorder.regs[0xa2] > pitch);
    _ = src.step(recorder.chip());
    _ = src.step(recorder.chip());
    try std.testing.expectEqual(pitch, recorder.regs[0xa2]);
}

test "S3M pattern loops, row delay and decimal pattern break skip the separator" {
    const d = fixture(&.{ 0x80, 19, 0xb0, 0, 0x80, 19, 0xb1, 0, 0x80, 19, 0xe2, 0, 0x80, 3, 0x12 });
    const src = (try load(std.testing.allocator, &d, .{ .chip = fmt.noop_chip, .sample_rate = 44100 })).?;
    defer src.deinit(std.testing.allocator);
    for ([_]u8{ 0, 1, 0, 1, 2, 2, 2, 3, 12 }) |row| {
        for (0..2) |_| {
            try std.testing.expect(!src.step(fmt.noop_chip).done);
            try std.testing.expectEqual(@as(u16, row), src.playhead().?.row);
        }
    }
    try std.testing.expectEqual(@as(u16, 2), src.playhead().?.order);
    const rest = fmt.testDrain(src, fmt.noop_chip, 102);
    try std.testing.expect(rest.done);
    try std.testing.expectEqual(@as(u64, 102 * 882), rest.frames);
    _ = src.step(fmt.noop_chip);
    try std.testing.expectEqual(@as(u16, 0), src.playhead().?.order);
}

test "S3M combines jump and break and reports a backward jump after the last tick" {
    var d = fixture(&.{ 0x80, 2, 1, 0x81, 3, 0x10 });
    d[512] = 69;
    d[524..527].* = .{ 0x80, 2, 0 };
    const src = (try load(std.testing.allocator, &d, .{ .chip = fmt.noop_chip, .sample_rate = 44100 })).?;
    defer src.deinit(std.testing.allocator);
    for (0..3) |_| try std.testing.expect(!src.step(fmt.noop_chip).done);
    try std.testing.expectEqual(@as(u16, 10), src.playhead().?.row);
    try std.testing.expectEqual(@as(u16, 2), src.playhead().?.order);
    try std.testing.expect(src.step(fmt.noop_chip).done);
}

test "S3M C4 speed controls FM octave and signed stereo planes are interleaved" {
    var d = fixture(&.{ 0x20, 0x40, 1 });
    d[42] = 1;
    std.mem.writeInt(u32, d[160..164], c4_rate * 2, .little);
    d[239] = 6;
    d[288..304].* = .{ 1, 0, 2, 0, 3, 0, 4, 0, 255, 255, 254, 255, 253, 255, 252, 255 };
    var recorder: TestChip = .{};
    const src = (try load(std.testing.allocator, &d, .{ .chip = recorder.chip(), .sample_rate = 44100 })).?;
    defer src.deinit(std.testing.allocator);
    _ = src.step(recorder.chip());
    try std.testing.expectEqual(@as(u8, 0x35), recorder.regs[0xb2]);
    const state: *const Source = @ptrCast(@alignCast(src.ptr));
    try std.testing.expectEqualSlices(i16, &.{ 1, -1, 2, -2, 3, -3, 4, -4 }, state.instruments[2].sound.sampled.sample.data);
}

const test_context = fmt.LoadContext{ .chip = fmt.noop_chip, .sample_rate = 44100 };

test "S3M declines foreign bytes and rejects samples alone, bad pointers, packing and short patterns" {
    var d = fixture(&.{});
    const gpa = std.testing.allocator;
    try std.testing.expect((try load(gpa, d[0..44], test_context)) == null);
    d[64] = 0;
    try std.testing.expectError(error.NonOplS3m, load(gpa, &d, test_context));
    d[64] = 18;
    d[238] = 1;
    try std.testing.expectError(error.UnsupportedS3mPacking, load(gpa, &d, test_context));
    d[238] = 0;
    d[221] = 255;
    try std.testing.expectError(error.InvalidS3m, load(gpa, &d, test_context));
    d[221] = 0;
    d[320] = 65;
    try std.testing.expectError(error.InvalidS3m, load(gpa, &d, test_context));
    d[320] = 66;
    @memset(d[96..100], skip_order);
    try std.testing.expectError(error.InvalidS3m, load(gpa, &d, test_context));
}

fn loadAndRelease(gpa: std.mem.Allocator, d: []const u8) !void {
    const src = (try load(gpa, d, test_context)).?;
    src.deinit(gpa);
}

test "S3M load releases partial instruments and patterns on allocation failure" {
    const d = fixture(&.{});
    try std.testing.checkAllAllocationFailures(std.testing.allocator, loadAndRelease, .{&d});
}
