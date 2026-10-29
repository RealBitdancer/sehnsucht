//
// Copyright (c) 2026 Bitdancer (github.com/RealBitdancer).
// SPDX-License-Identifier: MIT
//

const std = @import("std");
const fmt = @import("../format.zig");
const view = @import("../view.zig");
const fm = @import("../fm.zig");
const binary = @import("../binary.zig");

pub const format_name = "HERAD";
pub const invalid_file = fmt.invalidFile(error.InvalidHerad, format_name);
pub const extensions = &.{ ".agd", ".sdb", ".ha2", ".hsq", ".sqx", ".sqz" };
pub const visualizer_name = "sequence";
pub const view_caps = view.ViewCaps.forSource(Source);
pub const format = fmt.Format.init(@This());

const header_size = 52;
const track_slots = 21;
const max_channels = 18;
const patch_size = 40;
const max_size = 0xffff + 256 * patch_size;
const refresh_millihz = 200_299;
const ticks_per_measure = 96;
const max_events_per_tick = 4096;
const centered = 64;

const Packing = enum { hsq, sqx };

const PackedStream = struct {
    reader: std.Io.Reader,
    control: u16 = 0,
    left: u8 = 0,

    fn bit(self: *PackedStream) !u1 {
        if (self.left == 0) {
            self.control = try self.reader.takeInt(u16, .little);
            self.left = 16;
        }
        const b: u1 = @truncate(self.control);
        self.control >>= 1;
        self.left -= 1;
        return b;
    }

    fn token(self: *PackedStream, packing: Packing) !usize {
        const first = try self.bit();
        if (packing == .hsq) {
            if (first != 0) return 0;
            return if (try self.bit() == 0) 1 else 2;
        }
        const index: usize = if (first == 0) 2 else if (try self.bit() == 0) 3 else 4;
        return self.reader.buffer[index];
    }

    fn unpack(self: *PackedStream, packing: Packing, dest: []u8) ![]const u8 {
        const length_bits: u4 = if (packing == .hsq) 3 else @intCast(self.reader.buffer[5]);
        const mask = (@as(u16, 1) << length_bits) - 1;
        const window = @as(usize, 0x10000) >> length_bits;
        var size: usize = 0;
        while (true) {
            var distance: usize = undefined;
            var count: usize = undefined;
            switch (try self.token(packing)) {
                0 => {
                    if (size == dest.len) return error.InvalidHerad;
                    dest[size] = try self.reader.takeByte();
                    size += 1;
                    continue;
                },
                1 => {
                    const high: usize = try self.bit();
                    count = high * 2 + try self.bit();
                    distance = 256 - @as(usize, try self.reader.takeByte());
                },
                2 => {
                    const word = try self.reader.takeInt(u16, .little);
                    distance = window - (word >> length_bits);
                    count = word & mask;
                    if (count == 0) count = try self.reader.takeByte();
                    if (count == 0) break;
                },
                else => return error.InvalidHerad,
            }
            count += 2;
            if (distance > size or count > dest.len - size) return error.InvalidHerad;
            for (size..size + count) |i| dest[i] = dest[i - distance];
            size += count;
        }
        if (packing == .hsq and size != dest.len) return error.InvalidHerad;
        return dest[0..size];
    }
};

fn packingOf(bytes: []const u8) ?Packing {
    if (bytes.len < 6) return null;
    if (bytes[2] == 0 and fmt.readU16Le(bytes, 3) == bytes.len) {
        var sum: u8 = 0;
        for (bytes[0..6]) |byte| sum +%= byte;
        if (sum == 0xab) return .hsq;
    }
    if (bytes[5] == 0 or bytes[5] > 15) return null;
    var flags: u8 = 0;
    for (bytes[2..5]) |code| {
        if (code > 2) return null;
        flags |= @as(u8, 1) << @intCast(code);
    }
    return if (flags == 7) .sqx else null;
}

const Keymap = struct {
    first: u16,
    programs: [36]u8,

    fn mapped(self: *const Keymap, note: u8) ?u8 {
        if (note < self.first or note >= self.first + self.programs.len) return null;
        return self.programs[note - self.first];
    }
};

const Sensitivity = struct {
    modulator: i8,
    carrier: i8,
    feedback: i8,

    fn scaled(base: u8, level: u8, sensitivity: i8, comptime limit: i8) ?u8 {
        if (sensitivity == 0 or sensitivity < -limit or sensitivity > limit) return null;
        const amount = if (sensitivity < 0) level else 128 - level;
        const shift: u3 = @intCast((if (limit == 4) @as(u8, 4) else 7) - @abs(sensitivity));
        const max: u8 = if (limit == 4) 63 else 7;
        return @min(max, base +| (amount >> shift));
    }
};

const PitchPhase = enum { note, update };

const Instrument = struct {
    keymap: ?Keymap = null,
    patch: view.OplPatch,
    velocity: Sensitivity,
    pressure: Sensitivity,
    coarse: bool,
    transpose: u8,
    slide_ticks: u8,
    slide_step: u8,

    fn readOperator(data: *const [12]u8, wave: u8) view.OperatorParams {
        var op = fm.bankOperator(data, wave);
        op.tremolo = data[9] & 1 != 0;
        op.vibrato = data[10] & 1 != 0;
        op.ksr = data[11] & 1 != 0;
        return op;
    }

    fn parse(data: *const [patch_size]u8, gold: bool) Instrument {
        const wave_mask: u8 = if (gold) 7 else 3;
        return .{
            .keymap = if (data[0] == 0xff) .{ .first = 24 + @as(u16, data[2]), .programs = data[4..40].* } else null,
            .patch = .{
                .ops = .{
                    readOperator(data[2..14], data[28] & wave_mask),
                    readOperator(data[15..27], data[29] & wave_mask),
                    .{},
                    .{},
                },
                .feedback = @truncate(data[4]),
                .additive = data[14] == 0,
                .panning = if (!gold) 0 else switch (data[17]) {
                    1, 2 => |s| s,
                    else => 3,
                },
            },
            .velocity = .{ .modulator = @bitCast(data[30]), .carrier = @bitCast(data[31]), .feedback = @bitCast(data[32]) },
            .pressure = .{ .modulator = @bitCast(data[38]), .carrier = if (data[31] != 0) @bitCast(data[39]) else 0, .feedback = @bitCast(data[27]) },
            .coarse = data[33] & 1 != 0,
            .transpose = data[34],
            .slide_ticks = data[35],
            .slide_step = data[36],
        };
    }

    fn pitchNote(self: *const Instrument, note: u8, v2: bool, phase: PitchPhase) u8 {
        if (v2 and self.transpose >= 0x31 and self.transpose <= 0x90) return self.transpose - 0x31 + 24;
        const shifted = note +% self.transpose;
        return if (phase == .update or (shifted >= 24 and shifted < 120)) shifted else 24;
    }

    fn writeFeedback(self: *const Instrument, chip: fmt.Chip, ch: u8, feedback: u8) void {
        const value = (self.patch.panning << 4) | (feedback << 1) | @as(u8, @intFromBool(self.patch.additive));
        chip.writeReg(fm.channelRegister(ch, 0xc0), value);
    }

    fn write(self: *const Instrument, chip: fmt.Chip, ch: u8) void {
        const offset = fm.operatorOffset(ch);
        const ops = self.patch.ops[0..2];
        const offsets = [_]u16{ offset, offset + 3 };
        inline for (ops, offsets) |op, i| {
            const flags = @as(u8, @intFromBool(op.tremolo)) << 7 | @as(u8, @intFromBool(op.vibrato)) << 6 |
                @as(u8, @intFromBool(op.sustaining)) << 5 | @as(u8, @intFromBool(op.ksr)) << 4;
            chip.writeReg(0x20 + i, flags | op.mult);
        }
        inline for (ops, offsets) |op, i| chip.writeReg(0x40 + i, @as(u8, op.ksl) << 6 | op.level);
        inline for (ops, offsets) |op, i| chip.writeReg(0x60 + i, @as(u8, op.attack) << 4 | op.decay);
        inline for (ops, offsets) |op, i| chip.writeReg(0x80 + i, @as(u8, op.sustain) << 4 | op.release);
        self.writeFeedback(chip, ch, self.patch.feedback);
        inline for (ops, offsets) |op, i| chip.writeReg(0xe0 + i, op.wave);
    }

    fn dynamics(self: *const Instrument, chip: fmt.Chip, ch: u8, value: u8, sensitivity: Sensitivity) void {
        const offset = fm.operatorOffset(ch);
        inline for (self.patch.ops[0..2], [_]i8{ sensitivity.modulator, sensitivity.carrier }, [_]u16{ 0, 3 }) |op, amount, i| {
            if (Sensitivity.scaled(op.level, value, amount, 4)) |level|
                chip.writeReg(0x40 + offset + i, @as(u8, op.ksl) << 6 | level);
        }
        if (Sensitivity.scaled(self.patch.feedback, value, sensitivity.feedback, 6)) |feedback|
            self.writeFeedback(chip, ch, feedback);
    }
};

const Action = enum(u4) {
    note_off = 8,
    note_on,
    poly_pressure,
    control,
    program,
    pressure,
    bend,
    end,
};

const Event = struct {
    tick: u32,
    offset: u16,
    channel: u8,
    action: Action,
    a: u8 = 0,
    b: u8 = 0,

    fn earlier(_: void, a: Event, b: Event) bool {
        return if (a.tick == b.tick) a.offset < b.offset else a.tick < b.tick;
    }

    fn order(tick: u32, event: Event) std.math.Order {
        return std.math.order(tick, event.tick);
    }

    fn display(self: Event) view.SequenceEvent {
        var ev = view.SequenceEvent{ .tick = self.tick, .track = self.channel, .channel = self.channel, .instr_index = self.offset };
        switch (self.action) {
            .note_on, .note_off => {
                ev.kind = if (self.action == .note_on) .note_on else .note_off;
                ev.payload = .{ .note = .{ .note = self.a, .velocity = self.b } };
            },
            .program => {
                ev.kind = .program;
                ev.payload = .{ .program = self.a };
            },
            .bend => {
                ev.kind = .pitch_bend;
                ev.payload = .{ .pitch_bend = @as(u16, self.a) << 7 };
            },
            .pressure, .poly_pressure => {
                ev.kind = .aftertouch;
                ev.payload = .{ .aftertouch = if (self.action == .pressure) self.a else self.b };
            },
            .control => {
                ev.kind = .control;
                ev.payload = .{ .control = .{ .cc = self.a, .value = self.b } };
            },
            .end => ev.kind = .end,
        }
        return ev;
    }
};

const Header = struct {
    bank: u16,
    starts: [track_slots + 1]u16 = @splat(0),
    tracks: u8 = 0,
    gold: bool,
    speed: u16,
    loop_start: u16,
    loop_end: u16,
    loop_count: u16,

    fn parse(data: []const u8) !?Header {
        if (data.len < 4) return null;
        const first = fmt.readU16Le(data, 2);
        if (first != header_size - 2 and first != header_size + 30) return null;
        if (data.len < header_size) return error.InvalidHerad;
        const bank = fmt.readU16Le(data, 0);
        if (bank == data.len) return null;
        if (bank > data.len or bank <= first + 2) return error.InvalidHerad;
        const count = (data.len - bank) / patch_size;
        if (count == 0 or count > 256) return error.InvalidHerad;
        const padding = data[bank + count * patch_size ..];
        if (padding.len != 0 and (padding.len != 8 or !std.mem.allEqual(u8, padding, 0))) return error.InvalidHerad;
        var header = Header{
            .bank = bank,
            .gold = first == header_size + 30,
            .speed = fmt.readU16Le(data, 50),
            .loop_start = fmt.readU16Le(data, 44),
            .loop_end = fmt.readU16Le(data, 46),
            .loop_count = fmt.readU16Le(data, 48),
        };
        if (header.speed < 0x100 or header.speed > 0x8100) return error.InvalidHerad;
        for (0..track_slots) |i| {
            const relative = fmt.readU16Le(data, 2 + 2 * i);
            if (relative == 0) break;
            const start = @as(u32, relative) + 2;
            if (start >= bank or (i > 0 and start <= header.starts[i - 1])) return error.InvalidHerad;
            header.starts[i] = @intCast(start);
            header.tracks += 1;
        }
        header.starts[header.tracks] = bank;
        return header;
    }

    fn channels(self: *const Header) u8 {
        return @min(self.tracks, if (self.gold) @as(u8, 18) else 9);
    }

    fn repeat(self: *const Header, last: u32, v2: bool) ?Repeat {
        if (last == 0) return null;
        if (v2 and (self.loop_count > 0 or self.loop_start == 0 or self.loop_end == 0)) {
            return .{ .start = 0, .end = last, .count = 0 };
        }
        if (self.loop_start == 0 or self.loop_start >= self.loop_end) return null;
        const start = (@as(u32, self.loop_start) - 1) * ticks_per_measure;
        const end = @min(last, (@as(u32, self.loop_end) - 1) * ticks_per_measure);
        if (start >= end) return null;
        return .{ .start = start, .end = end, .count = self.loop_count };
    }
};

const Repeat = struct {
    start: u32,
    end: u32,
    count: u16,
};

fn decodeTrack(gpa: std.mem.Allocator, list: *std.ArrayList(Event), reader: *std.Io.Reader, channel: u8, v2: bool) !void {
    var tick: u32 = 0;
    while (reader.bufferedLen() > 0) {
        const delta = try binary.vlq(reader);
        const offset: u16 = @intCast(reader.seek);
        const status = try reader.takeByte();
        if (status < 0x80 or (status >= 0xf0 and status != 0xff)) return error.InvalidHerad;
        if (delta < 0x8000) {
            tick += delta;
        } else if (status != 0xff) return error.InvalidHerad;
        var ev = Event{ .tick = tick, .offset = offset, .channel = channel, .action = @fromBackingInt(@as(u4, @truncate(status >> 4))) };
        switch (ev.action) {
            .note_off, .note_on, .poly_pressure, .control => {
                ev.a = try binary.midiParameter(reader);
                if (ev.action != .note_off or !v2) ev.b = try binary.midiParameter(reader);
            },
            .pressure, .program => ev.a = try binary.midiParameter(reader),
            .bend => ev.a = try reader.takeByte(),
            .end => {
                try list.append(gpa, ev);
                return;
            },
        }
        try list.append(gpa, ev);
    }
    return error.InvalidHerad;
}

fn decodeEvents(gpa: std.mem.Allocator, data: []const u8, header: *const Header, v2: bool) ![]Event {
    var list: std.ArrayList(Event) = .empty;
    defer list.deinit(gpa);
    for (0..header.tracks) |i| {
        var reader: std.Io.Reader = .fixed(data[0..header.starts[i + 1]]);
        reader.toss(header.starts[i]);
        const from = list.items.len;
        try decodeTrack(gpa, &list, &reader, @intCast(i), v2);
        if (i >= header.channels()) {
            if (list.items.len != from + 1) return error.InvalidHerad;
            list.items.len = from;
        }
    }
    std.mem.sort(Event, list.items, {}, Event.earlier);
    for (list.items, 0..) |ev, i| {
        if (i >= max_events_per_tick and list.items[i - max_events_per_tick].tick == ev.tick) return error.InvalidHerad;
    }
    if (list.items.len == 0 or list.items[list.items.len - 1].tick == 0) return error.InvalidHerad;
    return list.toOwnedSlice(gpa);
}

const Voice = struct {
    program: u8 = 0,
    patch: u8 = 0,
    key: u8 = 0,
    velocity: u8 = 0,
    on: bool = false,
    bend: u8 = centered,
    slide: u8 = 0,

    fn pitch(self: *const Voice, chip: fmt.Chip, channel: u8, instrument: *const Instrument, v2: bool, phase: PitchPhase) void {
        const fnum = [_]u16{ 343, 364, 385, 408, 433, 459, 486, 515, 546, 579, 614, 650 };
        const spacing = [_]u16{ 19, 21, 21, 23, 25, 26, 27, 29, 31, 33, 35, 36, 37 };
        const coarse = instrument.coarse;
        const per_note: u8 = if (coarse) 5 else 32;
        const down = self.bend < centered;
        const amount = if (down) centered - self.bend else self.bend - centered;
        const note: u16 = instrument.pitchNote(self.key, v2, phase) -% 24;
        const steps = amount / per_note;
        const shifted = if (down) note -| steps else note + steps;
        const key = shifted % 12;
        const octave: u8 = @intCast((shifted / 12) & 7);
        const remainder: u16 = amount % per_note;
        const fine = if (coarse) remainder * (if (key < 6) @as(u16, 5) else 6) else spacing[key + @as(u8, @intFromBool(!down))] * remainder / 32;
        const frequency = if (down) fnum[key] - fine else fnum[key] + fine;
        chip.writeReg(fm.channelRegister(channel, 0xa0), @truncate(frequency));
        chip.writeReg(fm.channelRegister(channel, 0xb0), (octave << 2) | @as(u8, @intCast(frequency >> 8)) | (@as(u8, @intFromBool(self.on)) << 5));
    }

    fn release(self: *Voice, chip: fmt.Chip, channel: u8, instrument: *const Instrument, v2: bool) void {
        self.on = false;
        self.slide = 0;
        self.pitch(chip, channel, instrument, v2, .note);
    }
};

const Source = struct {
    events: []const Event,
    bank: []const Instrument,
    sample_rate: u32,
    speed: u16,
    gold: bool,
    v2: bool,
    channels: u8,
    repeat: ?Repeat,
    initial_program: [max_channels]u8 = @splat(0),
    used: [max_channels]bool = @splat(false),
    voices: [max_channels]Voice = @splat(.{}),
    cursor: usize = 0,
    tick: u32 = 0,
    now: u32 = 0,
    passes: u16 = 1,
    last_patch: u8 = 0,
    timer_fraction: u8 = 0,
    frame_fraction: u32 = 0,

    fn apply(self: *Source, chip: fmt.Chip, ev: Event) void {
        const ch = ev.channel;
        const voice = &self.voices[ch];
        const current = &self.bank[voice.patch];
        switch (ev.action) {
            .program => {
                voice.program = ev.a;
                if (self.bank[ev.a].keymap != null) return;
                voice.patch = ev.a;
                self.bank[ev.a].write(chip, ch);
            },
            .note_on => {
                if (voice.on) voice.release(chip, ch, current, self.v2);
                const program = &self.bank[voice.program];
                if (program.keymap) |keymap| {
                    const mapped = keymap.mapped(ev.a) orelse return;
                    if (mapped >= self.bank.len or self.bank[mapped].keymap != null) return;
                    voice.patch = mapped;
                    self.bank[mapped].write(chip, ch);
                }
                const patch = &self.bank[voice.patch];
                self.last_patch = voice.patch;
                voice.key = ev.a;
                voice.velocity = ev.b;
                voice.bend = centered;
                voice.on = true;
                voice.slide = patch.slide_ticks;
                voice.pitch(chip, ch, patch, self.v2, .note);
                patch.dynamics(chip, ch, ev.b, patch.velocity);
            },
            .note_off => if (voice.on and ev.a == voice.key) voice.release(chip, ch, current, self.v2),
            .pressure => if (!self.v2) current.dynamics(chip, ch, ev.a, current.pressure),
            .bend => {
                voice.bend = ev.a;
                if (voice.on) voice.pitch(chip, ch, current, self.v2, .update);
            },
            .poly_pressure, .control, .end => {},
        }
    }

    fn endTick(self: *const Source) u32 {
        return self.events[self.events.len - 1].tick;
    }

    pub fn step(self: *Source, chip: fmt.Chip) fmt.StepResult {
        if (self.repeat) |loop| {
            if (self.tick == loop.end and (loop.count == 0 or self.passes < loop.count) and
                !(loop.count == 0 and loop.start == 0 and loop.end == self.endTick()))
            {
                self.tick = loop.start;
                self.cursor = std.sort.lowerBound(Event, self.events, self.tick, Event.order);
                if (loop.count == 0) return .{ .done = true, .frames = 0 };
                self.passes += 1;
            }
        }
        self.now = self.tick;
        for (self.voices[0..self.channels], 0..) |*voice, i| {
            if (voice.on and voice.slide != 0) {
                const patch = &self.bank[voice.patch];
                voice.bend +%= patch.slide_step;
                voice.slide -= 1;
                voice.pitch(chip, @intCast(i), patch, self.v2, .update);
            }
            while (self.cursor < self.events.len) {
                const ev = self.events[self.cursor];
                if (ev.tick != self.tick or ev.channel != i) break;
                self.apply(chip, ev);
                self.cursor += 1;
            }
        }
        if (self.cursor == self.events.len) {
            for (self.voices[0..self.channels], 0..) |*voice, i| {
                if (voice.on) voice.release(chip, @intCast(i), &self.bank[voice.patch], self.v2);
            }
            self.tick = 0;
            self.cursor = 0;
            self.passes = 1;
            self.voices = @splat(.{});
            self.timer_fraction = 0;
            self.frame_fraction = 0;
            return .{ .done = true, .frames = 0 };
        }
        self.tick += 1;
        const elapsed = self.speed + self.timer_fraction;
        self.timer_fraction = @truncate(elapsed);
        return .{ .frames = fmt.rescale(@as(u64, elapsed >> 8) * 1000, refresh_millihz, self.sample_rate, &self.frame_fraction) };
    }

    pub fn durationFrames(self: *Source) u64 {
        var ticks: u64 = self.endTick();
        if (self.repeat) |loop| {
            if (loop.count == 0) {
                ticks = loop.end;
            } else {
                ticks += @as(u64, loop.end - loop.start) * (loop.count - 1);
            }
        }
        const interrupts = ticks * self.speed / 256;
        const frames = @as(u128, interrupts) * 1000 * self.sample_rate / refresh_millihz;
        return @intCast(@min(frames, std.math.maxInt(u64)));
    }

    pub fn info(self: *Source) fmt.TrackInfo {
        return .{
            .format_name = format_name,
            .system = if (self.gold) "AdLib Gold / OPL3" else "OPL2",
            .chip = if (self.gold) .opl3 else .opl2,
            .loop = if (self.repeat) |loop| loop.count == 0 else false,
        };
    }

    pub fn playhead(self: *Source) view.Playhead {
        return .{
            .tick = self.now,
            .tempo = @intCast((500 * 256 + @as(u32, self.speed) / 2) / self.speed),
            .last_instrument = self.last_patch,
            .flags = .{ .has_tick = true, .has_tempo = true },
        };
    }

    pub fn sequenceState(self: *Source) view.SequenceStateBank {
        var state = view.SequenceStateBank{ .channels = self.channels };
        for (self.voices[0..self.channels], 0..) |voice, i| {
            const patch = &self.bank[voice.patch];
            const note = if (voice.on) patch.pitchNote(voice.key, self.v2, .note) else voice.key;
            state.slots[i] = .{
                .program = voice.patch,
                .note = note,
                .keyed = voice.on,
                .bend = @as(u16, voice.bend) << 7,
                .opl_voice = @intCast(i),
                .fx = .{ .slide = voice.slide != 0 },
            };
            if (!voice.on) continue;
            state.voices[state.voice_count] = .{
                .channel = @intCast(i),
                .program = voice.patch,
                .note = note,
                .velocity = voice.velocity,
                .opl_voice = @intCast(i),
                .keyed = true,
                .kind = if (self.bank[voice.program].keymap != null) .drum else .fm,
            };
            state.voice_count += 1;
        }
        return state;
    }

    pub fn sequenceView(self: *Source) view.SequenceView {
        const divisor = @as(u32, self.speed) * 1000;
        return .init(self, .{
            .kind = .linear_midi,
            .track_count = self.channels,
            .channel_count = self.channels,
            .tick_rate = (refresh_millihz * 256 + divisor / 2) / divisor,
            .length_ticks = self.endTick(),
            .event_count = @intCast(self.events.len),
        });
    }

    pub fn instrumentBank(self: *Source) view.InstrumentBank {
        return .init(self, .{
            .count = @intCast(self.bank.len),
        });
    }

    pub fn deinit(self: *Source, gpa: std.mem.Allocator) void {
        gpa.free(self.events);
        gpa.free(self.bank);
        gpa.destroy(self);
    }

    pub fn trackAt(self: *Source, index: u16) view.SequenceTrack {
        if (index >= self.channels) return .{};
        const program = self.initial_program[index];
        return .{ .channel = @intCast(index), .program = program, .in_use = self.used[index], .kind = if (self.bank[program].keymap != null) .drum else .melodic };
    }

    pub fn eventAt(self: *Source, index: u32) view.SequenceEvent {
        const events = self.events;
        return if (index < events.len) events[index].display() else .{};
    }

    pub fn instrumentAt(self: *Source, index: u16) view.InstrumentInfo {
        if (index >= self.bank.len) return .{};
        const instrument = &self.bank[index];
        if (instrument.keymap != null) return .{ .name = "Keymap" };
        return .{ .patch = .{ .opl_2op = instrument.patch } };
    }
};

fn parse(gpa: std.mem.Allocator, data: []const u8, ctx: fmt.LoadContext) !?fmt.MusicSource {
    const header = try Header.parse(data) orelse return null;
    const bank = try gpa.alloc(Instrument, (data.len - header.bank) / patch_size);
    errdefer gpa.free(bank);
    var v2 = std.ascii.eqlIgnoreCase(ctx.ext, ".ha2");
    for (bank, 0..) |*instrument, i| {
        instrument.* = Instrument.parse(data[header.bank + i * patch_size ..][0..patch_size], header.gold);
        if (instrument.keymap != null) v2 = true;
    }
    const events = decodeEvents(gpa, data, &header, v2) catch |err| retry: {
        if (err == error.OutOfMemory or v2) return err;
        v2 = true;
        break :retry try decodeEvents(gpa, data, &header, true);
    };
    errdefer gpa.free(events);
    const self = try gpa.create(Source);
    errdefer gpa.destroy(self);
    self.* = .{
        .events = events,
        .bank = bank,
        .sample_rate = ctx.sample_rate,
        .gold = header.gold,
        .channels = header.channels(),
        .speed = header.speed,
        .v2 = v2,
        .repeat = header.repeat(events[events.len - 1].tick, v2),
    };
    for (events) |ev| {
        if (ev.action == .program) {
            if (ev.a >= bank.len) return error.InvalidHerad;
            if (!self.used[ev.channel]) self.initial_program[ev.channel] = ev.a;
        } else if (ev.action == .note_on) self.used[ev.channel] = true;
    }
    fm.enableWaveSelect(ctx.chip);
    ctx.chip.writeReg(0xbd, 0);
    ctx.chip.writeReg(8, 0x40);
    if (header.gold) {
        ctx.chip.writeReg(0x105, 1);
        ctx.chip.writeReg(0x104, 0);
    }
    return fmt.MusicSource.init(self, visualizer_name);
}

pub fn load(gpa: std.mem.Allocator, bytes: []const u8, ctx: fmt.LoadContext) anyerror!?fmt.MusicSource {
    if (bytes.len > max_size) return null;
    var unpacked: ?[]u8 = null;
    defer if (unpacked) |buf| gpa.free(buf);
    const data = if (packingOf(bytes)) |packing| blk: {
        const capacity = if (packing == .hsq) @as(usize, fmt.readU16Le(bytes, 0)) else max_size;
        unpacked = try gpa.alloc(u8, capacity);
        var stream = PackedStream{ .reader = .fixed(bytes) };
        stream.reader.toss(6);
        break :blk stream.unpack(packing, unpacked.?) catch return error.InvalidHeradCompression;
    } else bytes;
    return parse(gpa, data, ctx) catch |err| return if (err == error.OutOfMemory) err else error.InvalidHerad;
}

fn testSong(buf: []u8, tracks: []const []const u8, gold: bool, patches: u8) []u8 {
    @memset(buf, 0);
    std.mem.writeInt(u16, buf[50..52], 0x180, .little);
    var pos: usize = if (gold) 84 else 52;
    for (tracks, 0..) |data, i| {
        std.mem.writeInt(u16, buf[2 + 2 * i ..][0..2], @intCast(pos - 2), .little);
        @memcpy(buf[pos..][0..data.len], data);
        pos += data.len;
    }
    std.mem.writeInt(u16, buf[0..2], @intCast(pos), .little);
    return buf[0 .. pos + @as(usize, patches) * patch_size];
}

test "HERAD plays one voice per track with velocity, pressure, bend and fractional timing" {
    const gpa = std.testing.allocator;
    var buf: [128]u8 = undefined;
    const song = testSong(&buf, &.{&.{
        0, 0xc7, 0,    0, 0x97, 60, 96,
        1, 0xd7, 64,   0, 0x87, 61, 96,
        1, 0xe7, 0x80, 1, 0x87, 60, 96,
        1, 0xff,
    }}, false, 1);
    const patch = song[fmt.readU16Le(song, 0)..];
    patch[31] = 2;
    patch[39] = 1;
    patch[38] = 0xff;
    var rec = fmt.TestChip{};
    const src = (try load(gpa, song, .{ .sample_rate = refresh_millihz, .chip = rec.chip() })).?;
    defer src.deinit(gpa);

    try std.testing.expect(src.info().chip == .opl2);
    try std.testing.expectEqual(@as(u64, 1000), src.step(rec.chip()).frames);
    try std.testing.expectEqual(@as(u8, 0x57), rec.regs[0xa0]);
    try std.testing.expectEqual(@as(u8, 0x2d), rec.regs[0xb0]);
    try std.testing.expectEqual(@as(u8, 8), rec.regs[0x43]);
    try std.testing.expectEqual(@as(u64, 2000), src.step(rec.chip()).frames);
    try std.testing.expect(src.sequenceState().?.slots[0].keyed);
    try std.testing.expectEqual(@as(u8, 8), rec.regs[0x40]);
    try std.testing.expectEqual(@as(u8, 8), rec.regs[0x43]);
    try std.testing.expectEqual(@as(u64, 1000), src.step(rec.chip()).frames);
    try std.testing.expectEqual(@as(u8, 0x81), rec.regs[0xa0]);
    try std.testing.expectEqual(@as(u64, 2000), src.step(rec.chip()).frames);
    try std.testing.expectEqual(@as(u8, 0x0d), rec.regs[0xb0]);
    try std.testing.expect(src.step(rec.chip()).done);
    try std.testing.expectEqual(@as(?u64, 6000), src.durationFrames());

    const sequence = src.views().sequence.?;
    try std.testing.expect(sequence.track(sequence.ctx, 0).in_use);
    var dest: [1]view.SequenceEvent = undefined;
    const range = sequence.readTicks(0, 1, &dest);
    try std.testing.expectEqual(@as(u32, 2), range.total_in_range);
    try std.testing.expectEqual(.program, dest[0].kind);
    try std.testing.expectEqual(.pitch_bend, sequence.eventAt.?(sequence.ctx, 4).kind);
}

test "HERAD Gold sends panned OPL3 patches and slide updates to the second bank" {
    const gpa = std.testing.allocator;
    var buf: [160]u8 = undefined;
    var tracks: [10][]const u8 = @splat(&.{ 0, 0xff });
    tracks[9] = &.{ 0, 0xc0, 0, 0, 0x90, 39, 127, 2, 0xff };
    const song = testSong(&buf, &tracks, true, 1);
    const patch = song[fmt.readU16Le(song, 0)..];
    patch[17] = 2;
    patch[29] = 7;
    patch[33] = 1;
    patch[34] = 220;
    patch[35] = 1;
    patch[36] = 253;
    var rec = fmt.TestChip{};
    const src = (try load(gpa, song, .{ .sample_rate = 44100, .chip = rec.chip() })).?;
    defer src.deinit(gpa);
    try std.testing.expect(src.info().chip == .opl3);
    try std.testing.expectEqual(@as(u8, 1), rec.regs[0x105]);
    _ = src.step(rec.chip());
    try std.testing.expectEqual(@as(u8, 0x21), rec.regs[0x1c0]);
    try std.testing.expectEqual(@as(u8, 7), rec.regs[0x1e3]);
    try std.testing.expectEqual(@as(u8, 0x21), rec.regs[0x1b0]);
    try std.testing.expect(src.sequenceState().?.slots[9].fx.slide);
    _ = src.step(rec.chip());
    try std.testing.expectEqual(@as(u8, 0xf1), rec.regs[0x1a0]);
    try std.testing.expectEqual(@as(u8, 0x2d), rec.regs[0x1b0]);
    try std.testing.expect(src.step(rec.chip()).done);
    try std.testing.expectEqual(@as(u8, 1), rec.regs[0x1b0]);
}

test "HERAD 2 resolves drum keymaps, skips invalid entries and releases on the final tick" {
    const gpa = std.testing.allocator;
    var buf: [160]u8 = undefined;
    const song = testSong(&buf, &.{&.{
        0, 0xc0, 0,  0,  0x90, 24,   64,
        1, 0x90, 25, 64, 1,    0x80, 25,
        0, 0xff,
    }}, false, 2);
    const bank = song[fmt.readU16Le(song, 0)..];
    bank[0] = 0xff;
    bank[4] = 0xff;
    bank[5] = 1;
    bank[patch_size + 34] = 0x31;
    var rec = fmt.TestChip{};
    const src = (try load(gpa, song, .{ .sample_rate = 44100, .chip = rec.chip() })).?;
    defer src.deinit(gpa);
    try std.testing.expect(src.info().loop);
    const instruments = src.views().instruments.?;
    try std.testing.expectEqualStrings("Keymap", instruments.get(instruments.ctx, 0).name);
    _ = src.step(rec.chip());
    try std.testing.expect(!src.sequenceState().?.slots[0].keyed);
    _ = src.step(rec.chip());
    const state = src.sequenceState().?;
    try std.testing.expectEqual(.drum, state.voices[0].kind);
    try std.testing.expectEqual(@as(u8, 1), state.voices[0].program);
    try std.testing.expectEqual(@as(u8, 24), state.voices[0].note);
    try std.testing.expectEqual(@as(u8, 0x21), rec.regs[0xb0]);
    try std.testing.expect(src.step(rec.chip()).done);
    try std.testing.expectEqual(@as(u8, 1), rec.regs[0xb0]);
}

test "HERAD counts passes through a measure and preserves the intro on infinite repeat" {
    const gpa = std.testing.allocator;
    var buf: [128]u8 = undefined;
    const song = testSong(&buf, &.{&.{ 96, 0x90, 60, 80, 64, 0x80, 60, 80, 0x81, 0, 0xff }}, false, 1);
    song[44] = 2;
    song[46] = 3;
    song[48] = 3;
    const ctx = fmt.LoadContext{ .chip = fmt.noop_chip, .sample_rate = refresh_millihz };
    const finite = (try load(gpa, song, ctx)).?;
    defer finite.deinit(gpa);
    try std.testing.expect(!finite.info().loop);
    const result = fmt.testDrain(finite, ctx.chip, 481);
    try std.testing.expect(result.done);
    try std.testing.expectEqual(@as(u64, 720000), result.frames);
    try std.testing.expectEqual(result.frames, finite.durationFrames().?);
    song[48] = 0;
    const infinite = (try load(gpa, song, ctx)).?;
    defer infinite.deinit(gpa);
    try std.testing.expect(infinite.info().loop);
    try std.testing.expectEqual(@as(u64, 288000), fmt.testDrain(infinite, ctx.chip, 193).frames);
    try std.testing.expectEqual(@as(u64, 144000), fmt.testDrain(infinite, ctx.chip, 97).frames);
}

test "HERAD decodes HSQ and SQX controls across word boundaries" {
    const gpa = std.testing.allocator;
    var buf: [100]u8 = undefined;
    const song = testSong(&buf, &.{&.{ 0, 0xc0, 0, 0, 0xe0, 64, 1, 0xff }}, false, 1);
    const ctx = fmt.LoadContext{ .chip = fmt.noop_chip, .sample_rate = 44100 };
    for ([_]Packing{ .hsq, .sqx }) |packing| {
        var data: [123]u8 = @splat(0);
        data[0..6].* = if (packing == .hsq) .{ 100, 0, 0, 123, 0, 0xcc } else .{ 0, 0, 0, 1, 2, 4 };
        for (0..6) |i| {
            const block = data[6 + 18 * i ..][0..18];
            @memset(block[0..2], if (packing == .hsq) 0xff else 0);
            @memcpy(block[2..], song[i * 16 ..][0..16]);
        }
        data[114] = if (packing == .hsq) 0x2f else 0x30;
        @memcpy(data[116..120], song[96..]);
        const src = (try load(gpa, &data, ctx)).?;
        defer src.deinit(gpa);
        try std.testing.expectEqual(@as(u32, 1), src.views().sequence.?.length_ticks);
        data[120] = 1;
        try std.testing.expectError(error.InvalidHeradCompression, load(gpa, &data, ctx));
    }
}

test "HERAD permits overlapping HSQ copies within the output bounds" {
    const data = [_]u8{ 0x41, 1, 'A', 0xff, 0xf9, 0xff, 0, 0, 0 };
    var stream = PackedStream{ .reader = .fixed(&data) };
    var out: [6]u8 = undefined;
    try std.testing.expectEqualStrings("AAAAAA", try stream.unpack(.hsq, &out));
    stream = .{ .reader = .fixed(&data) };
    try std.testing.expectError(error.InvalidHerad, stream.unpack(.hsq, out[0..5]));
    stream = .{ .reader = .fixed(&.{ 0, 0, 0xff }) };
    try std.testing.expectError(error.InvalidHerad, stream.unpack(.hsq, &out));
}

test "HERAD checks track bounds, program indices and KGB bank padding" {
    const gpa = std.testing.allocator;
    var buf: [128]u8 = undefined;
    const ctx = fmt.LoadContext{ .chip = fmt.noop_chip, .sample_rate = 44100 };
    try std.testing.expect(try load(gpa, "unrelated", ctx) == null);
    const song = testSong(&buf, &.{&.{ 0, 0xc0, 0, 1, 0x90, 60, 96, 0x83, 0xf2, 0x6f, 0xff }}, false, 1);
    const padded = buf[0 .. song.len + 8];
    const src = (try load(gpa, padded, ctx)).?;
    defer src.deinit(gpa);
    try std.testing.expectEqual(@as(u32, 1), src.views().sequence.?.length_ticks);
    padded[song.len] = 1;
    try std.testing.expectError(error.InvalidHerad, load(gpa, padded, ctx));
    try std.testing.expectError(error.InvalidHerad, load(gpa, song[0 .. song.len - 1], ctx));
    song[54] = 1;
    try std.testing.expectError(error.InvalidHerad, load(gpa, song, ctx));
    song[54] = 0;
    song[4] = song[2];
    try std.testing.expectError(error.InvalidHerad, load(gpa, song, ctx));
    const truncated = testSong(&buf, &.{&.{ 1, 0x90, 60 }}, false, 1);
    try std.testing.expectError(error.InvalidHerad, load(gpa, truncated, ctx));
}

fn testShortNoteOff(gpa: std.mem.Allocator, bytes: []const u8) !void {
    const src = (try load(gpa, bytes, .{ .sample_rate = 44100, .chip = fmt.noop_chip, .ext = ".sdb" })).?;
    defer src.deinit(gpa);
    try std.testing.expect(src.info().loop);
    try std.testing.expectEqual(@as(u32, 3), src.views().sequence.?.event_count);
}

test "HERAD detects short note-offs without a keymap and frees both decoding attempts" {
    var buf: [112]u8 = undefined;
    const song = testSong(&buf, &.{&.{ 0, 0x90, 60, 64, 12, 0x80, 60, 0, 0xff }}, false, 1);
    try std.testing.checkAllAllocationFailures(std.testing.allocator, testShortNoteOff, .{song});
}
