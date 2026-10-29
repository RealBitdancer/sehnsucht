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
const pcm = @import("../pcm.zig");
const chip_adapter = @import("../chip.zig");

pub const format_name = "SOP";
pub const invalid_file = fmt.invalidFile(error.InvalidSop, "Note Sequencer");
pub const extensions = &.{".sop"};
pub const visualizer_name = "sequence";
pub const view_caps = view.ViewCaps.forSource(Source);
pub const format = fmt.Format.init(@This());

const max_tracks = 24;
const max_instruments = 128;
const first_sample = 20;
const pitch_center = 100;
const pitch_steps = 32;
const octave = pitch_steps * 12;
const fnums: [octave]u16 = blk: {
    @setEvalBranchQuota(10000);
    var table: [octave]u16 = undefined;
    for (&table, 0..) |*entry, i| {
        const semitones: f64 = @floatFromInt(i);
        entry.* = @intFromFloat(@round(345 * @exp2(semitones / octave)));
    }
    break :blk table;
};

fn frequency(note: u8, bend: u8) u16 {
    const step = (@as(i16, note) - 12) * pitch_steps + @divTrunc((@as(i16, bend) - pitch_center) * pitch_steps, 100);
    const index: u16 = @intCast(std.math.clamp(step, 0, 8 * octave - 1));
    return (index / octave) << 10 | fnums[index % octave];
}

fn physical(track: u8) u8 {
    return switch (track) {
        0...8 => track,
        9, 10 => 17 - track,
        11...19 => track - 2,
        else => 0xff,
    };
}

fn pairBit(track: u8) u8 {
    return switch (track) {
        0...2 => @as(u8, 1) << @intCast(track),
        11...13 => @as(u8, 8) << @intCast(track - 11),
        else => 0,
    };
}

fn drumSlot(track: u8) u16 {
    return switch (track) {
        7 => 20,
        8 => 18,
        9 => 21,
        10 => 17,
        else => unreachable,
    };
}

fn drumBit(track: u8) u8 {
    return @as(u8, 0x10) >> @intCast(track - 6);
}

fn writePitch(chip: fmt.Chip, ch: u8, note: u8, bend: u8, keyed: bool) void {
    const word = frequency(note, bend);
    chip.writeReg(fm.channelRegister(ch, 0xa0), @truncate(word));
    chip.writeReg(fm.channelRegister(ch, 0xb0), @as(u8, @truncate(word >> 8)) | if (keyed) @as(u8, 0x20) else 0);
}

fn level(chip: fmt.Chip, slot: u16, op: view.OperatorParams, volume: u8) void {
    const amplitude: u8 = @intCast((@as(u16, 63 - op.level) * volume + 64) >> 7);
    chip.writeReg(0x40 + slot, @as(u8, op.ksl) << 6 | (63 - amplitude));
}

fn operator(d: []const u8) view.OperatorParams {
    return fmt.operatorParams(d[0], d[1], d[2], d[3], d[4]);
}

const Instrument = struct {
    name: cp437.Text(19) = .{},
    patch: union(enum) {
        empty,
        opl: view.OplPatch,
        sample: struct { data: []const i16, rate: u16 },
    } = .empty,

    fn parse(gpa: std.mem.Allocator, reader: *std.Io.Reader) !Instrument {
        const kind = try reader.takeByte();
        const short = binary.text(try reader.take(8));
        const name = binary.text(try reader.take(19));
        var ins = Instrument{ .name = .init(if (name.len != 0) name else short) };
        switch (kind) {
            12 => {},
            11 => {
                const header = try reader.take(19);
                const bytes = try reader.take(fmt.readU16Le(header, 4));
                const rate = fmt.readU16Le(header, 8);
                if (header[0] != 8 or header[1] != 1 or rate == 0) return error.InvalidSop;
                const samples = try gpa.alloc(i16, bytes.len);
                for (samples, bytes) |*sample, byte| sample.* = @as(i16, @as(i8, @bitCast(byte))) * 256;
                ins.patch = .{ .sample = .{ .data = samples, .rate = rate } };
            },
            0...10 => {
                const bytes = try reader.take(if (kind == 0) 22 else 11);
                var patch = view.OplPatch{
                    .feedback = @truncate(bytes[5] >> 1),
                    .additive = bytes[5] & 1 != 0,
                    .perc_voice = if (kind >= 6) kind else 0,
                };
                patch.ops[0] = operator(bytes);
                patch.ops[1] = operator(bytes[6..]);
                if (kind == 0) {
                    patch.op_count = 4;
                    patch.ops[2] = operator(bytes[11..]);
                    patch.ops[3] = operator(bytes[17..]);
                    patch.feedback2 = @truncate(bytes[16] >> 1);
                    patch.algorithm = (bytes[5] & 1) << 1 | (bytes[16] & 1);
                }
                ins.patch = .{ .opl = patch };
            },
            else => return error.InvalidSop,
        }
        return ins;
    }

    fn info(self: *const Instrument) view.InstrumentInfo {
        return .{
            .name = self.name.slice(),
            .patch = switch (self.patch) {
                .empty => .empty,
                .sample => |s| .{ .sample = .{ .bytes = @intCast(s.data.len), .c2spd = s.rate, .default_volume = 127 } },
                .opl => |p| if (p.op_count == 4) .{ .opl_4op = p } else .{ .opl_2op = p },
            },
        };
    }

    fn deinit(self: *const Instrument, gpa: std.mem.Allocator) void {
        if (self.patch == .sample) gpa.free(self.patch.sample.data);
    }
};

const Kind = enum(u8) {
    special = 1,
    note = 2,
    tempo = 3,
    volume = 4,
    bend = 5,
    instrument = 6,
    pan = 7,
    master = 8,
};

const Event = struct {
    tick: u32,
    duration: u16 = 0,
    velocity: u8 = 0,
    track: u8,
    kind: Kind,
    value: u8,

    fn less(_: void, a: Event, b: Event) bool {
        return a.tick < b.tick;
    }
};

const Version = enum(u8) { v1 = 1, v2 = 2 };

const Pan = enum(u8) {
    left = 0x50,
    center = 0x30,
    right = 0xa0,

    fn parse(version: Version, value: u8) ?Pan {
        return switch (version) {
            .v1 => switch (value) {
                0 => .right,
                1 => .center,
                2 => .left,
                else => null,
            },
            .v2 => switch (value) {
                0 => .left,
                64 => .center,
                128 => .right,
                else => null,
            },
        };
    }

    fn position(self: Pan) u8 {
        return switch (self) {
            .left => 0,
            .center => 128,
            .right => 255,
        };
    }
};

const Voice = struct {
    program: ?u8 = null,
    volume: u8 = 0,
    bend: u8 = pitch_center,
    note: u8 = 60,
    pan: Pan = .center,
    end: u32 = 0,

    fn amplitude(self: Voice, master: u8) u8 {
        return @intCast(@as(u16, self.volume) * master / 127);
    }
};

const Source = struct {
    version: Version,
    title: cp437.Text(31),
    rhythm: bool,
    tracks: u8,
    count: u8,
    ticks_per_beat: u8,
    initial_tempo: u8,
    sample_rate: u32,
    instruments: [max_instruments]Instrument = @splat(.{}),
    mixed: bool = false,
    used: [max_tracks]bool = @splat(false),
    pairs: u8 = 0,
    events: []const Event = &.{},
    length: u32 = 0,
    voices: [max_tracks]Voice = @splat(.{}),
    samples: [max_tracks - first_sample]pcm.Voice = @splat(.{}),
    cursor: usize = 0,
    tick: u32 = 0,
    now: u32 = 0,
    fraction: u32 = 0,
    tempo: u8 = 0,
    master: u8 = 127,
    drums: u8 = 0,
    last_program: u16 = 0,
    restart: bool = false,

    fn reset(self: *Source, chip: fmt.Chip) void {
        self.voices = @splat(.{});
        self.samples = @splat(.{});
        self.cursor = 0;
        self.tick = 0;
        self.now = 0;
        self.fraction = 0;
        self.tempo = self.initial_tempo;
        self.master = 127;
        self.last_program = 0;
        self.restart = false;
        self.drums = if (self.rhythm) 0x20 else 0;
        chip_adapter.enableNew(chip);
        chip.writeReg(0x104, self.pairs);
        fm.enableWaveSelect(chip);
        for (0..18) |ch| fm.off(chip, @intCast(ch));
        if (self.rhythm) {
            writePitch(chip, 8, 36, pitch_center, false);
            writePitch(chip, 7, 43, pitch_center, false);
        }
        chip.writeReg(0xbd, self.drums);
        chip.flush();
    }

    fn drum(self: *const Source, track: u8) bool {
        return self.rhythm and track >= 6 and track <= 10;
    }

    fn disabled(self: *const Source, track: u8) bool {
        if (!self.rhythm and (track == 9 or track == 10)) return true;
        return track >= 3 and self.pairs & pairBit(track - 3) != 0;
    }

    fn pair(self: *const Source, track: u8) bool {
        return self.pairs & pairBit(track) != 0;
    }

    fn pan(self: *Source, chip: fmt.Chip, track: u8) void {
        const voice = self.voices[track];
        if (track >= first_sample) {
            self.samples[track - first_sample].pan = voice.pan.position();
            return;
        }
        const index = voice.program orelse return;
        const p = self.instruments[index].patch.opl;
        const ch = physical(track);
        const primary: u8 = @as(u8, p.feedback) << 1 | @as(u8, @intFromBool(p.additive));
        if (self.pair(track)) {
            const secondary = @as(u8, p.feedback2) << 1 | (p.algorithm & 1);
            chip.writeReg(fm.channelRegister(ch + 3, 0xc0), @backingInt(voice.pan) | secondary);
        }
        chip.writeReg(fm.channelRegister(ch, 0xc0), @backingInt(voice.pan) | primary);
    }

    fn setLevel(self: *Source, chip: fmt.Chip, track: u8) void {
        const voice = self.voices[track];
        const index = voice.program orelse return;
        const amp = voice.amplitude(self.master);
        if (track >= first_sample) {
            self.samples[track - first_sample].volume = @as(u16, amp) * 256 / 127;
            return;
        }
        var p = self.instruments[index].patch.opl;
        if (self.drum(track) and track != 6) {
            level(chip, drumSlot(track), p.ops[0], amp);
            return;
        }
        const ch = physical(track);
        p.op_count = if (self.pair(track)) 4 else 2;
        if (p.additive) p.algorithm |= 2;
        for (0..p.op_count) |i| {
            if (!fm.carrier(p, i)) continue;
            const offset = fm.operatorOffset(ch + @as(u8, if (i >= 2) 3 else 0));
            level(chip, offset + @as(u16, if (i & 1 != 0) 3 else 0), p.ops[i], amp);
        }
    }

    fn select(self: *Source, chip: fmt.Chip, track: u8, index: u8) void {
        if (index >= self.count) return;
        switch (self.instruments[index].patch) {
            .empty => return,
            .sample => if (track < first_sample) return,
            .opl => |patch| {
                if (track >= first_sample) return;
                if (self.drum(track) and track != 6) {
                    fm.operator(chip, drumSlot(track), patch.ops[0], 127);
                } else {
                    const offset = fm.operatorOffset(physical(track));
                    fm.operator(chip, offset, patch.ops[0], 127);
                    fm.operator(chip, offset + 3, patch.ops[1], 127);
                    if (self.pair(track)) {
                        fm.operator(chip, offset + 8, patch.ops[2], 127);
                        fm.operator(chip, offset + 11, patch.ops[3], 127);
                    }
                }
            },
        }
        self.voices[track].program = index;
        self.last_program = index;
        self.setLevel(chip, track);
        self.pan(chip, track);
    }

    fn start(self: *Source, chip: fmt.Chip, event: Event) void {
        if (event.duration == 0) return;
        const t = event.track;
        const voice = &self.voices[t];
        if (voice.program == null) self.select(chip, t, 0);
        const index = voice.program orelse return;
        voice.note = event.value;
        voice.end = event.tick + event.duration;
        if (t >= first_sample) {
            const sample = self.instruments[index].patch.sample;
            self.samples[t - first_sample].start(.{ .data = sample.data }, sample.rate, self.sample_rate);
        } else if (self.drum(t)) {
            if (t == 6) writePitch(chip, 6, event.value, voice.bend, false);
            if (t == 8) {
                writePitch(chip, 8, event.value, pitch_center, false);
                writePitch(chip, 7, event.value +| 7, pitch_center, false);
            }
            self.drums |= drumBit(t);
            chip.writeReg(0xbd, self.drums);
        } else writePitch(chip, physical(t), event.value, voice.bend, true);
    }

    fn stop(self: *Source, chip: fmt.Chip, t: u8) void {
        const voice = &self.voices[t];
        voice.end = 0;
        if (t >= first_sample) {
            self.samples[t - first_sample].active = false;
        } else if (self.drum(t)) {
            self.drums &= ~drumBit(t);
            chip.writeReg(0xbd, self.drums);
        } else {
            chip.writeReg(fm.channelRegister(physical(t), 0xb0), @truncate(frequency(voice.note, voice.bend) >> 8));
        }
    }

    fn execute(self: *Source, chip: fmt.Chip, ev: Event) void {
        const t = ev.track;
        if (t == self.tracks) {
            switch (ev.kind) {
                .tempo => {
                    const tempo = if (ev.value == 0) self.initial_tempo else ev.value;
                    self.fraction = @intCast(@as(u64, self.fraction) * tempo / self.tempo);
                    self.tempo = tempo;
                },
                .master => {
                    self.master = @min(ev.value, 127);
                    for (0..self.tracks) |i| self.setLevel(chip, @intCast(i));
                },
                else => {},
            }
            return;
        }
        if (self.disabled(t)) return;
        const voice = &self.voices[t];
        switch (ev.kind) {
            .note => self.start(chip, ev),
            .instrument => self.select(chip, t, ev.value),
            .volume => {
                voice.volume = @min(ev.value, 127);
                self.setLevel(chip, t);
            },
            .pan => {
                voice.pan = Pan.parse(self.version, ev.value) orelse return;
                self.pan(chip, t);
            },
            .bend => {
                if (ev.value > 200) return;
                voice.bend = ev.value;
                if (t >= first_sample or (self.drum(t) and t != 6)) return;
                writePitch(chip, physical(t), voice.note, voice.bend, voice.end != 0 and !self.drum(t));
            },
            else => {},
        }
    }

    pub fn step(self: *Source, chip: fmt.Chip) fmt.StepResult {
        if (self.restart) self.reset(chip);
        self.now = self.tick;
        for (self.voices[0..self.tracks], 0..) |voice, i| {
            if (voice.end != 0 and voice.end == self.tick) self.stop(chip, @intCast(i));
        }
        const first = self.cursor;
        while (self.cursor < self.events.len and self.events[self.cursor].tick == self.tick) : (self.cursor += 1) {
            if (self.cursor - first == 256) return .{ .frames = 0 };
            self.execute(chip, self.events[self.cursor]);
        }
        var next = if (self.cursor < self.events.len) self.events[self.cursor].tick else self.length;
        for (self.voices[0..self.tracks]) |voice| {
            if (voice.end != 0) next = @min(next, voice.end);
        }
        const ticks_per_minute = @as(u32, self.tempo) * self.ticks_per_beat;
        const frames = fmt.rescale(@as(u64, next - self.tick) * 60, ticks_per_minute, self.sample_rate, &self.fraction);
        self.tick = next;
        self.restart = next == self.length;
        return .{ .frames = frames, .done = self.restart };
    }

    pub fn renderPcm(self: *Source, stereo: []i32) void {
        for (&self.samples) |*voice| voice.mix(stereo);
    }

    pub fn info(self: *Source) fmt.TrackInfo {
        const title = self.title.slice();
        return .{
            .title = if (title.len != 0) title else null,
            .title_embedded = title.len != 0,
            .format_name = format_name,
            .system = if (self.mixed) "OPL3 + PCM" else "OPL3",
            .chip = .opl3,
            .loop = true,
        };
    }

    pub fn playhead(self: *Source) view.Playhead {
        return .{
            .tick = self.now,
            .tempo = self.tempo,
            .last_instrument = self.last_program,
            .global_volume = self.master,
            .flags = .{ .has_tick = true, .has_tempo = true, .has_global_volume = true },
        };
    }

    pub fn sequenceState(self: *Source) view.SequenceStateBank {
        var bank = view.SequenceStateBank{ .channels = self.tracks };
        for (self.voices[0..self.tracks], 0..) |voice, i| {
            const t: u8 = @intCast(i);
            const keyed = voice.end != 0 and (i < first_sample or self.samples[i - first_sample].active);
            bank.slots[i] = .{
                .program = if (voice.program) |program| program else view.instrument_none,
                .note = voice.note,
                .keyed = keyed,
                .bend = bendValue(voice.bend),
                .opl_voice = physical(t),
            };
            if (!keyed) continue;
            bank.voices[bank.voice_count] = .{
                .channel = t,
                .program = bank.slots[i].program,
                .note = voice.note,
                .velocity = voice.amplitude(self.master),
                .opl_voice = physical(t),
                .kind = if (i >= first_sample) .pcm else if (self.drum(t)) .drum else .fm,
                .keyed = true,
            };
            bank.voice_count += 1;
        }
        return bank;
    }

    pub fn sequenceView(self: *Source) view.SequenceView {
        return .init(self, .{
            .kind = .linear_midi,
            .track_count = self.tracks + 1,
            .channel_count = self.tracks,
            .tick_rate = @max(1, @as(u32, self.initial_tempo) * self.ticks_per_beat / 60),
            .length_ticks = self.length,
            .event_count = @intCast(self.events.len),
        });
    }

    pub fn instrumentBank(self: *Source) view.InstrumentBank {
        return .init(self, .{
            .count = self.count,
        });
    }

    pub fn deinit(self: *Source, gpa: std.mem.Allocator) void {
        for (self.instruments[0..self.count]) |*ins| ins.deinit(gpa);
        gpa.free(self.events);
        gpa.destroy(self);
    }

    pub fn trackAt(self: *const Source, index: u16) view.SequenceTrack {
        if (index > self.tracks) return .{};
        if (index == self.tracks) return .{ .kind = .control, .name = "Control" };
        const t: u8 = @intCast(index);
        const names = [_][]const u8{ "Bass drum", "Snare", "Tom", "Cymbal", "Hi-hat" };
        return .{
            .name = if (self.drum(t)) names[t - 6] else "",
            .channel = t,
            .kind = if (t >= first_sample) .pcm else if (self.drum(t)) .drum else .melodic,
            .in_use = self.used[t] and !self.disabled(t),
        };
    }

    pub fn eventAt(self: *const Source, index: u32) view.SequenceEvent {
        if (index >= self.events.len) return .{};
        const ev = self.events[index];
        var out = view.SequenceEvent{ .tick = ev.tick, .instr_index = index, .track = ev.track, .channel = ev.track };
        switch (ev.kind) {
            .note => {
                out.kind = .duration_note;
                out.payload = .{ .note = .{ .note = ev.value, .velocity = ev.velocity, .duration_ticks = ev.duration } };
            },
            .instrument => {
                out.kind = .program;
                out.payload = .{ .program = ev.value };
            },
            .bend => {
                out.kind = .pitch_bend;
                out.payload = .{ .pitch_bend = bendValue(ev.value) };
            },
            .tempo => {
                out.kind = .tempo;
                out.payload = .{ .tempo = if (ev.value == 0) self.initial_tempo else ev.value };
            },
            .volume, .pan, .master, .special => {
                out.kind = .control;
                out.payload = .{ .control = .{ .cc = switch (ev.kind) {
                    .volume => 7,
                    .pan => 10,
                    .master => 0x80,
                    else => 0x81,
                }, .value = ev.value } };
            },
        }
        return out;
    }

    pub fn instrumentAt(self: *const Source, index: u16) view.InstrumentInfo {
        if (index >= self.count) return .{};
        return self.instruments[index].info();
    }
};

fn bendValue(value: u8) u16 {
    return @intCast(@min(16383, @as(u32, value) * 8192 / pitch_center));
}

fn readTrack(gpa: std.mem.Allocator, reader: *std.Io.Reader, events: *std.ArrayList(Event), index: u8, control: bool) !u32 {
    const count = try reader.takeInt(u16, .little);
    const size = try reader.takeInt(u32, .little);
    if (size > reader.bufferedLen()) return error.EndOfStream;
    var block: std.Io.Reader = .fixed(try reader.take(size));
    var tick: u32 = 0;
    var end: u32 = 0;
    var volume: u8 = 0;
    for (0..count) |_| {
        tick += try block.takeInt(u16, .little);
        const code = try block.takeByte();
        if (code < 1 or code > 8) return error.InvalidSop;
        var event = Event{ .tick = tick, .track = index, .kind = @fromBackingInt(code), .value = try block.takeByte() };
        if (event.kind == .volume) volume = @min(event.value, 127);
        if (event.kind == .note) {
            event.velocity = volume;
            event.duration = try block.takeInt(u16, .little);
            if (!control and event.duration != 0) end = tick + event.duration;
        }
        try events.append(gpa, event);
    }
    if (block.bufferedLen() != 0) return error.InvalidSop;
    return @max(tick, end) + 1;
}

pub fn load(gpa: std.mem.Allocator, data: []const u8, ctx: fmt.LoadContext) !?fmt.MusicSource {
    const signature = "sopepos";
    if (!std.mem.startsWith(u8, data, signature)) return null;
    if (data.len < 76) return error.InvalidSop;
    return decode(gpa, data[signature.len..], ctx) catch |err| return binary.musicError(err);
}

fn decode(gpa: std.mem.Allocator, data: []const u8, ctx: fmt.LoadContext) !fmt.MusicSource {
    var reader: std.Io.Reader = .fixed(data);
    const major = try reader.takeByte();
    const minor = try reader.takeByte();
    if (major != 0 or (minor != 1 and minor != 2) or try reader.takeByte() != 0) return error.InvalidSop;
    const filename = binary.text(try reader.take(13));
    const title = binary.text(try reader.take(31));
    const rhythm = try reader.takeByte();
    if (rhythm > 1 or try reader.takeByte() != 0) return error.InvalidSop;
    const ticks_per_beat = try reader.takeByte();
    if (ticks_per_beat == 0 or try reader.takeByte() != 0) return error.InvalidSop;
    const beats_per_measure = try reader.takeByte();
    const tempo = try reader.takeByte();
    if (beats_per_measure == 0) return error.InvalidSop;
    _ = try reader.take(13);
    const tracks = try reader.takeByte();
    const count = try reader.takeByte();
    if (tracks == 0 or tracks > max_tracks or count == 0 or count > max_instruments) return error.InvalidSop;
    if (try reader.takeByte() != 0) return error.InvalidSop;
    const self = try gpa.create(Source);
    self.* = .{
        .version = @fromBackingInt(minor),
        .title = .init(if (title.len != 0 and title[0] >= 32) title else filename),
        .rhythm = rhythm != 0,
        .tracks = tracks,
        .count = count,
        .ticks_per_beat = ticks_per_beat,
        .initial_tempo = if (tempo == 0) 120 else tempo,
        .sample_rate = ctx.sample_rate,
    };
    errdefer self.deinit(gpa);
    for (try reader.take(tracks), 0..) |mode, i| {
        if (mode & 1 != 0) self.pairs |= pairBit(@intCast(i));
    }
    for (self.instruments[0..count]) |*ins| {
        ins.* = try Instrument.parse(gpa, &reader);
        if (ins.patch == .sample and tracks > first_sample) self.mixed = true;
    }
    var events: std.ArrayList(Event) = .empty;
    defer events.deinit(gpa);
    for (0..tracks + 1) |i| {
        const start = events.items.len;
        const length = try readTrack(gpa, &reader, &events, @intCast(i), i == tracks);
        if (i < tracks) self.used[i] = events.items.len != start;
        self.length = @max(self.length, length);
    }
    if (events.items.len == 0) return error.InvalidSop;
    std.mem.sort(Event, events.items, {}, Event.less);
    self.events = try events.toOwnedSlice(gpa);
    self.reset(ctx.chip);
    return fmt.MusicSource.init(self, visualizer_name);
}

const TestChip = struct {
    regs: [512]u8 = @splat(0),
    key_edges: usize = 0,
    fn writeReg(ptr: *anyopaque, reg: u16, value: u8) void {
        const self: *TestChip = @ptrCast(@alignCast(ptr));
        if (reg == 0xb0 and (self.regs[reg] ^ value) & 0x20 != 0) self.key_edges += 1;
        self.regs[reg] = value;
    }
    fn flush(_: *anyopaque) void {}
    fn chip(self: *TestChip) fmt.Chip {
        return .{ .ptr = self, .vtable = &.{ .writeReg = writeReg, .flush = flush } };
    }
};

fn testHeader(version: u8, tracks: u8, rhythm: bool) [76]u8 {
    var bytes: [76]u8 = @splat(0);
    @memcpy(bytes[0..7], "sopepos");
    bytes[8] = version;
    @memcpy(bytes[23..28], "Dance");
    bytes[54] = @intFromBool(rhythm);
    bytes[56] = 4;
    bytes[58] = 4;
    bytes[59] = 120;
    bytes[73] = tracks;
    bytes[74] = 1;
    return bytes;
}

const test_names = "HORN\x00\x00\x00\x00French horn" ++ @as([8]u8, @splat(0));
const test_pair = "\x21\x04\xf3\x32\x01\x04\x22\x08\xf6\x34\x02";
const test_note = "\x00\x00\x06\x00\x00\x00\x04\x7f\x00\x00\x02\x3c\x04\x00";
const test_empty: [6]u8 = @splat(0);
const test_song = testHeader(1, 1, false) ++ "\x01\x00" ++ test_names ++ test_pair ++
    "\x23\x08\xf5\x36\x02\x03\x24\x00\xf6\x36\x03" ++
    "\x04\x00\x12\x00\x00\x00\x00\x00\x07\x02" ++ test_note ++
    "\x02\x00\x08\x00\x00\x00\x02\x00\x03\xf0\x00\x00\x08\x40";

test "SOP keeps the note duration across control track tempo and volume changes" {
    var out = TestChip{};
    const src = (try load(std.testing.allocator, test_song, .{ .sample_rate = 48000, .chip = out.chip() })).?;
    defer src.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings("Dance", src.info().title.?);
    try std.testing.expectEqualStrings("OPL3", src.info().system.?);
    const bank = src.views().instruments.?;
    try std.testing.expectEqualStrings("French horn", bank.get(bank.ctx, 0).name);
    try std.testing.expectEqual(@as(u8, 4), bank.get(bank.ctx, 0).opl().op_count);
    const seq = src.views().sequence.?;
    try std.testing.expectEqual(@as(u32, 5), seq.length_ticks);
    try std.testing.expectEqual(@as(u16, 2), seq.track_count);
    var slice: [1]view.SequenceEvent = undefined;
    const range = seq.readTicks(1, 3, &slice);
    try std.testing.expectEqual(view.EventRange{ .written = 1, .total_in_range = 2 }, range);
    try std.testing.expectEqual(@as(u32, 240), slice[0].payload.tempo);
    try std.testing.expectEqual(@as(?u32, 4), seq.eventAt.?(seq.ctx, 3).payload.note.duration_ticks);

    try std.testing.expectEqual(@as(u8, 1), out.regs[0x104]);
    try std.testing.expectEqual(@as(u64, 12000), src.step(out.chip()).frames);
    try std.testing.expectEqual(@as(u8, 0x24), out.regs[0x2b]);
    try std.testing.expectEqual(@as(u8, 0x54), out.regs[0xc0]);
    try std.testing.expectEqual(@as(u8, 0x53), out.regs[0xc3]);
    try std.testing.expectEqual(@as(u8, 0x59), out.regs[0xa0]);
    try std.testing.expectEqual(@as(u8, 0x31), out.regs[0xb0]);
    try std.testing.expectEqual(@as(u64, 6000), src.step(out.chip()).frames);
    try std.testing.expectEqual(@as(u8, 31), out.regs[0x4b]);
    try std.testing.expectEqual(@as(u8, 64), src.sequenceState().?.voices[0].velocity);
    try std.testing.expectEqual(fmt.StepResult{ .frames = 3000, .done = true }, src.step(out.chip()));
    try std.testing.expectEqual(@as(u8, 0x11), out.regs[0xb0]);
    try std.testing.expectEqual(@as(u64, 12000), src.step(out.chip()).frames);
}

test "SOP volume follows the track pairing when instrument and track widths differ" {
    const events = "\x03\x00\x0e\x00\x00\x00" ++ test_note ++ "\x01\x00\x04\x00\x00\x00\x02\x00\x08\x40";
    const header = comptime testHeader(1, 1, false);
    const unpaired = header ++ "\x02\x00" ++ test_names;
    const paired = header ++ "\x01\x01" ++ test_names;
    const additive = test_pair[0..5] ++ "\x05" ++ test_pair[6..];
    const Case = struct { song: []const u8, levels: [4]u8 };
    const cases = [_]Case{
        .{ .song = unpaired ++ test_pair ++ test_pair ++ events, .levels = .{ 4, 35, 0, 0 } },
        .{ .song = paired ++ test_pair ++ events, .levels = .{ 4, 8, 0, 31 } },
        .{ .song = paired ++ additive ++ events, .levels = .{ 33, 8, 0, 31 } },
    };
    for (cases) |case| {
        var out = TestChip{};
        const src = (try load(std.testing.allocator, case.song, .{ .sample_rate = 48000, .chip = out.chip() })).?;
        defer src.deinit(std.testing.allocator);
        _ = src.step(out.chip());
        _ = src.step(out.chip());
        try std.testing.expectEqual(case.levels, [4]u8{ out.regs[0x40], out.regs[0x43], out.regs[0x48], out.regs[0x4b] });
    }
}

test "SOP overlapping notes change pitch without restarting the envelope" {
    const song = comptime testHeader(1, 1, false) ++ "\x02\x01" ++ test_names ++ test_pair ++
        "\x04\x00\x14\x00\x00\x00" ++ test_note ++ "\x01\x00\x02\x39\x03\x00" ++ test_empty;
    var out = TestChip{};
    const src = (try load(std.testing.allocator, song, .{ .sample_rate = 48000, .chip = out.chip() })).?;
    defer src.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(u64, 6000), src.step(out.chip()).frames);
    const pitch = out.regs[0xa0];
    try std.testing.expectEqual(@as(u64, 18000), src.step(out.chip()).frames);
    try std.testing.expect(out.regs[0xa0] != pitch);
    try std.testing.expectEqual(@as(usize, 1), out.key_edges);
    try std.testing.expect(src.step(out.chip()).done);
    try std.testing.expectEqual(@as(usize, 2), out.key_edges);
}

test "SOP plays a first note without an explicit instrument on slot zero" {
    const song = comptime testHeader(2, 1, false) ++ "\x02\x01" ++ test_names ++ test_pair ++
        "\x02\x00\x0a\x00\x00\x00\x00\x00\x04\x60\x01\x00\x02\x51\x06\x00" ++ test_empty;
    var out = TestChip{};
    const src = (try load(std.testing.allocator, song, .{ .sample_rate = 48000, .chip = out.chip() })).?;
    defer src.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(u64, 6000), src.step(out.chip()).frames);
    try std.testing.expectEqual(@as(u8, 0), out.regs[0x20]);
    try std.testing.expectEqual(@as(u64, 36000), src.step(out.chip()).frames);
    try std.testing.expectEqual(@as(u8, 0x21), out.regs[0x20]);
    try std.testing.expectEqual(@as(u16, 0), src.sequenceState().?.slots[0].program);
    const seq = src.views().sequence.?;
    try std.testing.expectEqual(@as(u8, 96), seq.eventAt.?(seq.ctx, 1).payload.note.velocity);
}

test "SOP drums key independently and the upper bank starts at track eleven" {
    const song = comptime testHeader(1, 12, true) ++ @as([12]u8, @splat(2)) ++ "\x01" ++ test_names ++ test_pair ++
        @as([6 * 7]u8, @splat(0)) ++ "\x03\x00\x0e\x00\x00\x00" ++ test_note ++
        @as([6 * 2]u8, @splat(0)) ++ "\x03\x00\x0e\x00\x00\x00" ++ test_note ++
        "\x04\x00\x12\x00\x00\x00" ++ test_note ++ "\x01\x00\x05\xc8" ++ test_empty;
    var out = TestChip{};
    const src = (try load(std.testing.allocator, song, .{ .sample_rate = 48000, .chip = out.chip() })).?;
    defer src.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(u64, 6000), src.step(out.chip()).frames);
    try std.testing.expectEqual(@as(u8, 0x29), out.regs[0xbd]);
    try std.testing.expectEqual(@as(u8, 0x21), out.regs[0x34]);
    try std.testing.expectEqual(@as(u8, 0x21), out.regs[0x31]);
    try std.testing.expectEqual(@as(u8, 0x59), out.regs[0x1a0]);
    try std.testing.expectEqual(@as(u64, 18000), src.step(out.chip()).frames);
    try std.testing.expectEqual(@as(u8, 0x6e), out.regs[0x1a0]);
    try std.testing.expect(src.step(out.chip()).done);
    try std.testing.expectEqual(@as(u8, 0x20), out.regs[0xbd]);
}

test "SOP version two plays signed sample data with its own channel pan" {
    const song = comptime testHeader(2, 21, false) ++ @as([21]u8, @splat(2)) ++ "\x0b" ++ test_names ++
        "\x08\x01\x00\x00\x02\x00\x00\x00\x11\x2b" ++ @as([9]u8, @splat(0)) ++ "\x7f\x80" ++
        @as([6 * 20]u8, @splat(0)) ++ "\x04\x00\x12\x00\x00\x00\x00\x00\x07\x80" ++ test_note ++ test_empty;
    const src = (try load(std.testing.allocator, song, .{ .sample_rate = 11025, .chip = fmt.noop_chip })).?;
    defer src.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings("OPL3 + PCM", src.info().system.?);
    _ = src.step(fmt.noop_chip);
    var samples: [6]i32 = undefined;
    src.renderPcm(&samples);
    try std.testing.expectEqualSlices(i32, &.{ 0, 32512, 0, -32768, 0, 0 }, &samples);
    try std.testing.expectEqual(@as(u16, 0), src.sequenceState().?.voice_count);
}

test "SOP rejects inconsistent event counts, unknown opcodes and a truncated control track before reset" {
    var out = TestChip{};
    const ctx = fmt.LoadContext{ .sample_rate = 44100, .chip = out.chip() };
    var broken = test_song.*;
    broken[127] = 3;
    try std.testing.expectError(error.InvalidSop, load(std.testing.allocator, &broken, ctx));
    broken = test_song.*;
    broken[135] = 0x20;
    try std.testing.expectError(error.InvalidSop, load(std.testing.allocator, &broken, ctx));
    try std.testing.expectError(error.InvalidMusicData, load(std.testing.allocator, test_song[0 .. test_song.len - 1], ctx));
    try std.testing.expectEqual(@as(u8, 0), out.regs[0x105]);
}
