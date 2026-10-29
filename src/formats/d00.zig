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

pub const format_name = "D00";
pub const invalid_file = fmt.invalidFile(error.InvalidD00, format_name);
pub const extensions = &.{".d00"};
pub const visualizer_name = "sequence";
pub const view_caps = view.ViewCaps.forSource(D00Source);

const magic = "JCH\x26\x02\x66";
const header_len = 119;
const old_header_len = 15;
const reheader_offset = 0x6b;
const channel_count = 9;
const subsong_len = 32;
const instrument_len = 16;
const special_fx_len = 8;
const level_pulse_len = 4;
const info_scan_len = 256;
const none: u16 = 0xffff;
const no_pulse: u8 = 0xff;
const keep_level: u8 = 0xff;
const order_end: u16 = 0xfffe;
const order_jump: u16 = 0xffff;
const pattern_end: u16 = 0xffff;
const tie_rows: u8 = 0x20;
const effect_rows: u8 = 0x40;
const max_hops_per_row = 512;
const max_song_seconds = 30 * 60;
const max_analysis_events = 1 << 20;
const max_analysis_work = 1 << 24;

const note_table = fm.fnum_notes_340;
const instrument_registers = [_]struct { u16, u4 }{
    .{ 0x63, 0 }, .{ 0x83, 1 }, .{ 0x23, 3 }, .{ 0xe3, 4 },
    .{ 0x60, 5 }, .{ 0x80, 6 }, .{ 0x20, 8 }, .{ 0xe0, 9 },
};

const Version = enum(u8) {
    v0,
    v1,
    v2,
    v3,
    v4,

    fn accumulatesSpeed(self: Version) bool {
        return @backingInt(self) >= 3;
    }

    fn hasLevelPulses(self: Version) bool {
        return self == .v1 or self == .v2;
    }

    fn hasFxTable(self: Version) bool {
        return self.hasLevelPulses() or self == .v4;
    }
};

const Command = enum(u8) {
    cut = 0x6,
    vibrato = 0x7,
    duration = 0x8,
    level = 0x9,
    special_fx = 0xb,
    instrument = 0xc,
    slide_up = 0xd,
    slide_down = 0xe,
    pattern = 0x80,
    transpose_up = 0x81,
    transpose_down = 0x82,
    speed = 0x83,
    _,

    fn label(self: Command) []const u8 {
        return switch (self) {
            .cut => "Cut",
            .vibrato => "Vibrato",
            .duration => "Duration",
            .level => "Level",
            .special_fx => "SpFX",
            .slide_up => "Slide up",
            .slide_down => "Slide down",
            .pattern => "Pattern",
            .transpose_up => "Transpose up",
            .transpose_down => "Transpose down",
            .speed => "Speed",
            .instrument, _ => "",
        };
    }
};

const Instrument = struct {
    regs: [11]u8,
    tune: u8,
    timer: u8,
    release: u8,

    fn modLevel(self: Instrument) u8 {
        return self.regs[7] & 63;
    }

    fn connection(self: Instrument, version: Version) u8 {
        return if (version == .v0) (self.regs[10] << 1) +% (self.tune & 1) else self.regs[10];
    }

    fn oplPatch(self: Instrument, version: Version) view.OplPatch {
        const c0 = self.connection(version);
        return .{
            .ops = .{
                fmt.operatorParams(self.regs[8], self.regs[7], self.regs[5], self.regs[6], self.regs[9]),
                fmt.operatorParams(self.regs[3], self.regs[2], self.regs[0], self.regs[1], self.regs[4]),
                .{},
                .{},
            },
            .feedback = @truncate(c0 >> 1),
            .additive = c0 & 1 != 0,
        };
    }
};

const SpecialFx = struct {
    instrument: u16,
    half_note: i8,
    mod_level: u8,
    mod_level_add: i8,
    duration: u8,
    next: u16,

    fn locked(self: SpecialFx) bool {
        return self.instrument & 0x8000 != 0;
    }

    fn instrumentIndex(self: SpecialFx) u16 {
        return self.instrument & 0x0fff;
    }
};

const LevelPulse = struct {
    level: u8,
    volume_add: i8,
    duration: u8,
    next: u8,
};

const Track = struct {
    order: usize,
    speed: u16,
    volume: u8,
};

const Header = struct {
    base: usize,
    version: Version,
    rate: u8,
    subsongs: u8,
    subsong_table: u16,
    pattern_table: u16,
    instrument_table: u16,
    info: u16,
    fx_table: u16,
    title: []const u8 = "",
    author: []const u8 = "",
};

const Song = struct {
    data: []const u8,
    version: Version,
    rate: u8,
    subsongs: u8,
    subsong_table: usize,
    pattern_table: usize,
    instrument_table: usize,
    fx_table: usize,

    fn record(self: *const Song, comptime len: usize, offset: usize) ?*const [len]u8 {
        if (offset > self.data.len or self.data.len - offset < len) return null;
        return self.data[offset..][0..len];
    }

    fn word(self: *const Song, offset: usize) ?u16 {
        const bytes = self.record(2, offset) orelse return null;
        return std.mem.readInt(u16, bytes, .little);
    }

    fn track(self: *const Song, subsong: u8, channel: usize) ?Track {
        const row = self.record(subsong_len, self.subsong_table + @as(usize, subsong) * subsong_len) orelse return null;
        const at = std.mem.readInt(u16, row[channel * 2 ..][0..2], .little);
        if (at == 0) return null;
        const speed = self.word(at) orelse return null;
        if (self.word(@as(usize, at) + 2) == null) return null;
        return .{ .order = @as(usize, at) + 2, .speed = speed, .volume = row[18 + channel] & 0x7f };
    }

    fn pattern(self: *const Song, index: u16) ?usize {
        const at = self.word(self.pattern_table + @as(usize, index) * 2) orelse return null;
        if (self.word(at) == null) return null;
        return at;
    }

    fn instrument(self: *const Song, index: u16) ?Instrument {
        const bytes = self.record(instrument_len, self.instrument_table + @as(usize, index) * instrument_len) orelse return null;
        return .{ .regs = bytes[0..11].*, .tune = bytes[11], .timer = bytes[12], .release = bytes[13] };
    }

    fn instrumentCapacity(self: *const Song) usize {
        return (self.data.len - self.instrument_table) / instrument_len;
    }

    fn specialFx(self: *const Song, index: u16) ?SpecialFx {
        if (self.version != .v4 or index == none) return null;
        const bytes = self.record(special_fx_len, self.fx_table + @as(usize, index) * special_fx_len) orelse return null;
        return .{
            .instrument = std.mem.readInt(u16, bytes[0..2], .little),
            .half_note = @bitCast(bytes[2]),
            .mod_level = bytes[3],
            .mod_level_add = @bitCast(bytes[4]),
            .duration = bytes[5],
            .next = std.mem.readInt(u16, bytes[6..8], .little),
        };
    }

    fn levelPulse(self: *const Song, index: u8) ?LevelPulse {
        if (!self.version.hasLevelPulses() or index == no_pulse) return null;
        const bytes = self.record(level_pulse_len, self.fx_table + @as(usize, index) * level_pulse_len) orelse return null;
        return .{ .level = bytes[0], .volume_add = @bitCast(bytes[1]), .duration = bytes[2], .next = bytes[3] };
    }

    fn playable(self: *const Song) bool {
        for (0..self.subsongs) |s| {
            for (0..channel_count) |c| if (self.track(@intCast(s), c) != null) return true;
        }
        return false;
    }
};

fn noteFreq(note: u8) u16 {
    return note_table[note % 12] + (@as(u16, note / 12) << 10);
}

fn transposeOffset(transpose: i16) u8 {
    return @truncate(@as(u16, @bitCast(transpose)));
}

fn scaleLevel(level: u8, attenuation: u8) i32 {
    return @divTrunc(63 * 63 - (63 - @as(i32, level)) * (63 - @as(i32, attenuation)), 63);
}

fn levelByte(value: i32) u8 {
    return @truncate(@as(u32, @bitCast(value)));
}

fn emit(sink: anytype, ev: view.SequenceEvent) !void {
    if (@TypeOf(sink) != void) try sink.add(ev);
}

const Effects = struct {
    vibrato: bool = false,
    slide: bool = false,
};

const Channel = struct {
    used: bool = false,
    halted: bool = false,
    pass_done: bool = false,
    looped: bool = false,
    order: usize = 0,
    order_pos: u16 = 0,
    loop_entry: usize = 0,
    pattern: ?usize = null,
    pattern_pos: u32 = 0,
    word_at: usize = 0,
    speed: u16 = 0,
    delay: u16 = 0,
    rest_rows: u16 = 0,
    duration_rows: u16 = 0,
    key: bool = false,
    cut: bool = false,
    freq: u16 = 0,
    note: u8 = 0,
    pitch: u8 = 0,
    next_note: u8 = 0,
    instrument: u16 = 0,
    special_fx: u16 = none,
    special_fx_start: u16 = none,
    level_pulse: u8 = no_pulse,
    level_pulse_start: u8 = no_pulse,
    fx_delay: u8 = 0,
    frame_skip: u8 = 0,
    transpose: i16 = 0,
    slide: i16 = 0,
    slide_value: i16 = 0,
    vib_speed: i16 = 0,
    vib_depth: u8 = 0,
    vib_trigger: u8 = 0,
    volume: u8 = 0,
    channel_volume: u8 = 0,
    mod_level: u8 = 0,
    effects: Effects = .{},

    fn entryOffset(self: *const Channel) usize {
        return self.order + @as(usize, self.order_pos) * 2;
    }

    fn halt(self: *Channel) void {
        self.halted = true;
        self.pass_done = true;
    }

    fn looping(self: *const Channel) bool {
        return self.looped and !self.halted and self.speed != 0;
    }
};

const Sequencer = struct {
    song: *const Song,
    subsong: u8 = 0,
    channels: [channel_count]Channel = @splat(.{}),
    tick: u32 = 0,
    work: u32 = 0,

    fn start(self: *Sequencer, chip: fmt.Chip) void {
        for (&self.channels, 0..) |*ch, i| {
            chip.writeReg(0xb0 + @as(u16, @intCast(i)), 0);
            if (self.song.track(self.subsong, i)) |t| {
                ch.* = .{ .used = true, .order = t.order, .speed = t.speed, .channel_volume = t.volume, .volume = t.volume };
            } else {
                ch.* = .{ .halted = true, .pass_done = true };
            }
        }
        fm.enableWaveSelect(chip);
        chip.flush();
        self.tick = 0;
    }

    fn newPass(self: *Sequencer) void {
        for (&self.channels) |*ch| ch.pass_done = ch.halted;
    }

    fn looping(self: *const Sequencer) bool {
        for (&self.channels) |*ch| if (ch.looping()) return true;
        return false;
    }

    fn step(self: *Sequencer, chip: fmt.Chip, sink: anytype) !bool {
        for (&self.channels, 0..) |*ch, i| if (ch.used) self.effects(ch, @intCast(i), chip);
        for (&self.channels, 0..) |*ch, i| if (ch.used) try self.advance(ch, @intCast(i), chip, sink);
        self.tick +%= 1;
        for (self.channels) |ch| if (!ch.pass_done) return false;
        return true;
    }

    fn setFreq(self: *const Sequencer, ch: *const Channel, c: u8, chip: fmt.Chip) void {
        var freq = ch.freq;
        if (self.song.version == .v4) {
            if (self.song.instrument(ch.instrument)) |inst| freq +%= inst.tune;
        }
        freq +%= @bitCast(ch.slide_value);
        chip.writeReg(0xa0 + @as(u16, c), @truncate(freq));
        chip.writeReg(0xb0 + @as(u16, c), (@as(u8, @truncate(freq >> 8)) & 0x1f) | @as(u8, if (ch.key) 0x20 else 0));
    }

    fn setVolume(self: *const Sequencer, ch: *const Channel, c: u8, chip: fmt.Chip) void {
        const inst = self.song.instrument(ch.instrument) orelse return;
        const op = fm.operatorOffset(c);
        chip.writeReg(0x43 + op, levelByte(scaleLevel(inst.regs[2] & 63, ch.volume) + (inst.regs[2] & 0xc0)));
        const modulator: i32 = if (inst.regs[10] & 1 != 0) scaleLevel(ch.mod_level, ch.volume) else ch.mod_level;
        chip.writeReg(0x40 + op, levelByte(modulator + (inst.regs[7] & 0xc0)));
    }

    fn setInstrument(self: *const Sequencer, ch: *const Channel, c: u8, chip: fmt.Chip) void {
        const inst = self.song.instrument(ch.instrument) orelse return;
        const op = fm.operatorOffset(c);
        for (instrument_registers) |entry| chip.writeReg(entry[0] + op, inst.regs[entry[1]]);
        chip.writeReg(0xc0 + @as(u16, c), inst.connection(self.song.version));
    }

    fn playNote(self: *const Sequencer, ch: *Channel, c: u8, chip: fmt.Chip) void {
        chip.writeReg(0xb0 + @as(u16, c), 0);
        self.setInstrument(ch, c, chip);
        ch.key = true;
        ch.cut = false;
        self.setFreq(ch, c, chip);
        self.setVolume(ch, c, chip);
    }

    fn effects(self: *const Sequencer, ch: *Channel, c: u8, chip: fmt.Chip) void {
        ch.slide_value +%= ch.slide;
        self.setFreq(ch, c, chip);
        if (ch.vib_depth != 0) {
            if (ch.vib_trigger != 0) {
                ch.vib_trigger -= 1;
            } else {
                ch.vib_trigger = ch.vib_depth;
                ch.vib_speed = -ch.vib_speed;
            }
            ch.freq +%= @bitCast(ch.vib_speed);
            self.setFreq(ch, c, chip);
        }
        self.specialFxTick(ch, c, chip);
        self.levelPulseTick(ch, c, chip);
    }

    fn specialFxTick(self: *const Sequencer, ch: *Channel, c: u8, chip: fmt.Chip) void {
        if (ch.special_fx == none) return;
        if (ch.fx_delay != 0) {
            ch.fx_delay -= 1;
        } else {
            const current = self.song.specialFx(ch.special_fx) orelse {
                ch.special_fx = none;
                return;
            };
            const next = self.song.specialFx(current.next) orelse {
                ch.special_fx = none;
                return;
            };
            ch.special_fx = current.next;
            ch.fx_delay = next.duration;
            ch.instrument = next.instrumentIndex();
            if (next.mod_level != keep_level) ch.mod_level = next.mod_level;
            self.setInstrument(ch, c, chip);
            ch.cut = false;
            ch.pitch = if (next.locked()) @bitCast(next.half_note) else ch.note +% @as(u8, @bitCast(next.half_note));
            ch.freq = noteFreq(ch.pitch);
            self.setFreq(ch, c, chip);
        }
        const fx = self.song.specialFx(ch.special_fx) orelse return;
        ch.mod_level = (ch.mod_level +% @as(u8, @bitCast(fx.mod_level_add))) & 63;
        self.setVolume(ch, c, chip);
    }

    fn levelPulseTick(self: *const Sequencer, ch: *Channel, c: u8, chip: fmt.Chip) void {
        if (ch.level_pulse == no_pulse) return;
        if (ch.frame_skip != 0) {
            ch.frame_skip -= 1;
            return;
        }
        const inst = self.song.instrument(ch.instrument) orelse return;
        ch.frame_skip = inst.timer;
        if (ch.fx_delay != 0) {
            ch.fx_delay -= 1;
        } else if (self.song.levelPulse(ch.level_pulse)) |current| {
            ch.level_pulse = current.next -% 1;
            const next = self.song.levelPulse(ch.level_pulse) orelse {
                ch.level_pulse = no_pulse;
                return;
            };
            ch.fx_delay = next.duration;
            if (next.level != keep_level) ch.mod_level = next.level;
        }
        const pulse = self.song.levelPulse(ch.level_pulse) orelse return;
        ch.mod_level = (ch.mod_level +% @as(u8, @bitCast(pulse.volume_add))) & 63;
        self.setVolume(ch, c, chip);
    }

    fn hardRestart(self: *const Sequencer, ch: *const Channel, c: u8, chip: fmt.Chip) void {
        if (self.song.version != .v4 or ch.next_note == 0) return;
        const inst = self.song.instrument(ch.instrument) orelse return;
        if (ch.delay == inst.timer) chip.writeReg(0x83 + fm.operatorOffset(c), inst.release);
    }

    fn advance(self: *Sequencer, ch: *Channel, c: u8, chip: fmt.Chip, sink: anytype) !void {
        const accumulates = self.song.version.accumulatesSpeed();
        const due = if (accumulates) ch.delay > 0x7f else ch.delay == 0;
        if (!due) {
            self.hardRestart(ch, c, chip);
            if (!accumulates) {
                ch.delay -= 1;
            } else if (ch.speed == 0) {
                ch.pass_done = true;
            } else {
                ch.delay +%= ch.speed;
            }
            return;
        }
        if (ch.speed == 0) {
            ch.pass_done = true;
            return;
        }
        ch.delay = if (accumulates) (ch.delay & 0x7f) +% ch.speed else ch.speed;
        if (ch.rest_rows != 0) {
            ch.rest_rows -= 1;
            return;
        }
        if (ch.halted) return;
        try self.row(ch, c, chip, sink);
    }

    fn row(self: *Sequencer, ch: *Channel, c: u8, chip: fmt.Chip, sink: anytype) !void {
        ch.effects = .{};
        var budget: u32 = max_hops_per_row;
        while (budget != 0) {
            if (ch.pattern == null) {
                if (!try self.readOrder(ch, c, &budget, sink)) return;
                ch.effects = .{};
                continue;
            }
            budget -= 1;
            self.work +|= 1;
            const at = ch.pattern.? + @as(usize, ch.pattern_pos) * 2;
            const value = self.song.word(at) orelse pattern_end;
            if (value == pattern_end) {
                ch.pattern = null;
                ch.pattern_pos = 0;
                ch.order_pos +%= 1;
                continue;
            }
            if (self.song.version == .v0) ch.rest_rows = ch.duration_rows;
            ch.pattern_pos += 1;
            ch.word_at = at;
            ch.next_note = if (self.song.word(at + 2)) |next| @as(u8, @truncate(next)) & 0x7f else 0;
            if (try self.event(ch, c, value, at, chip, sink)) return;
        }
        ch.halt();
    }

    fn readOrder(self: *Sequencer, ch: *Channel, c: u8, budget: *u32, sink: anytype) !bool {
        while (budget.* != 0) {
            budget.* -= 1;
            self.work +|= 1;
            const at = ch.entryOffset();
            const entry = self.song.word(at) orelse break;
            switch (entry) {
                order_end => {
                    try self.record(sink, c, at, .end, .none);
                    break;
                },
                order_jump => {
                    const target = self.song.word(at + 2) orelse break;
                    try self.record(sink, c, at, .jump, .{ .jump = target });
                    ch.order_pos = target;
                    ch.looped = true;
                    ch.pass_done = true;
                    ch.loop_entry = ch.entryOffset();
                },
                0x9000...0xfffd => {
                    ch.speed = entry & 0xff;
                    try self.command(sink, c, at, .speed, ch.speed);
                    ch.order_pos +%= 1;
                },
                0x8000...0x8fff => {
                    const amount: i16 = @intCast(entry & 0xff);
                    const down = entry & 0x100 != 0;
                    ch.transpose = if (down) -amount else amount;
                    try self.command(sink, c, at, if (down) .transpose_down else .transpose_up, entry & 0xff);
                    ch.order_pos +%= 1;
                    const index_at = ch.entryOffset();
                    const index = self.song.word(index_at) orelse break;
                    return self.enterPattern(ch, c, index, index_at, sink);
                },
                else => return self.enterPattern(ch, c, entry, at, sink),
            }
        }
        ch.halt();
        return false;
    }

    fn enterPattern(self: *Sequencer, ch: *Channel, c: u8, index: u16, index_at: usize, sink: anytype) !bool {
        const at = self.song.pattern(index) orelse {
            ch.halt();
            return false;
        };
        try self.command(sink, c, index_at, .pattern, index);
        ch.pattern = at;
        ch.pattern_pos = 0;
        return true;
    }

    fn event(self: *Sequencer, ch: *Channel, c: u8, value: u16, at: usize, chip: fmt.Chip, sink: anytype) !bool {
        const count: u8 = @truncate(value >> 8);
        const param = value & 0x0fff;
        const is_note = if (self.song.version == .v0) value >> 12 == 0 else count < effect_rows;
        if (is_note) {
            try self.noteEvent(ch, c, count, @truncate(value), at, chip, sink);
            return true;
        }
        const cmd: Command = @fromBackingInt(@as(u8, @intCast(value >> 12)));
        switch (cmd) {
            .cut => {
                const kept = ch.instrument;
                ch.instrument = 0;
                self.playNote(ch, c, chip);
                ch.instrument = kept;
                ch.cut = true;
                ch.rest_rows = param;
                try self.command(sink, c, at, .cut, param);
                return true;
            },
            .vibrato => {
                ch.vib_speed = @intCast(param & 0xff);
                ch.vib_depth = @intCast(param >> 8);
                ch.vib_trigger = @intCast(param >> 9);
                ch.effects.vibrato = true;
            },
            .duration => {
                if (self.song.version != .v0) return false;
                ch.duration_rows = param;
            },
            .level => {
                ch.volume = @min(@as(u8, @intCast(param & 63)) + ch.channel_volume, 63);
                self.setVolume(ch, c, chip);
            },
            .special_fx => {
                if (self.song.version != .v4) return false;
                ch.special_fx_start = param;
            },
            .instrument => {
                self.selectInstrument(ch, param);
                try self.record(sink, c, at, .program, .{ .program = param });
                return false;
            },
            .slide_up, .slide_down => {
                const amount: i16 = @intCast(param);
                ch.slide = if (cmd == .slide_down) -amount else amount;
                ch.effects.slide = true;
            },
            else => return false,
        }
        try self.command(sink, c, at, cmd, param);
        return false;
    }

    fn selectInstrument(self: *const Sequencer, ch: *Channel, index: u16) void {
        ch.special_fx_start = none;
        ch.special_fx = none;
        ch.instrument = index;
        const inst = self.song.instrument(index) orelse {
            ch.mod_level = 0;
            ch.level_pulse = no_pulse;
            ch.level_pulse_start = no_pulse;
            return;
        };
        ch.mod_level = inst.modLevel();
        if (self.song.version.hasLevelPulses() and inst.tune != 0) {
            ch.level_pulse_start = inst.tune - 1;
        } else {
            ch.level_pulse_start = no_pulse;
            ch.level_pulse = no_pulse;
        }
    }

    fn noteEvent(self: *Sequencer, ch: *Channel, c: u8, count: u8, note: u8, at: usize, chip: fmt.Chip, sink: anytype) !void {
        const v0 = self.song.version == .v0;
        switch (note) {
            0, 0x80 => {
                if (note == 0 or !v0) {
                    ch.key = false;
                    self.setFreq(ch, c, chip);
                    try self.record(sink, c, at, .note_off, .{ .note = .{ .note = 255, .velocity = 0 } });
                }
                if (!v0) ch.rest_rows = count;
                ch.next_note = 0;
                return;
            },
            0x7e => {
                if (!v0) ch.rest_rows = count;
                ch.next_note = 0;
                return;
            },
            else => {},
        }
        if (!ch.effects.vibrato) ch.vib_depth = 0;
        if (!ch.effects.slide) {
            ch.slide_value = 0;
            ch.slide = 0;
        }
        if (v0) {
            ch.note = if (count < 2) note +% transposeOffset(ch.transpose) else note;
            ch.pitch = ch.note;
            ch.freq = noteFreq(ch.pitch);
            if (count == 1) self.setFreq(ch, c, chip) else self.playNote(ch, c, chip);
            try self.recordNote(sink, ch, c, at);
            return;
        }
        ch.note = if (note > 0x80) note - 0x80 else note +% transposeOffset(ch.transpose);
        const fresh = count < tie_rows;
        ch.pitch = if (fresh) self.restartMacros(ch) else ch.note;
        ch.freq = noteFreq(ch.pitch);
        if (fresh) {
            self.playNote(ch, c, chip);
            ch.rest_rows = count;
        } else {
            self.setFreq(ch, c, chip);
            ch.rest_rows = count - tie_rows;
        }
        try self.recordNote(sink, ch, c, at);
    }

    fn restartMacros(self: *const Sequencer, ch: *Channel) u8 {
        var pitch = ch.note;
        if (self.song.specialFx(ch.special_fx_start)) |fx| {
            ch.special_fx = ch.special_fx_start;
            pitch = if (fx.locked()) @bitCast(fx.half_note) else pitch +% @as(u8, @bitCast(fx.half_note));
            ch.instrument = fx.instrumentIndex();
            ch.fx_delay = fx.duration;
            ch.mod_level = if (fx.mod_level != keep_level)
                fx.mod_level
            else if (self.song.instrument(ch.instrument)) |inst|
                inst.modLevel()
            else
                0;
        }
        if (self.song.levelPulse(ch.level_pulse_start)) |pulse| {
            if (self.song.instrument(ch.instrument)) |inst| {
                ch.level_pulse = ch.level_pulse_start;
                ch.fx_delay = pulse.duration;
                ch.frame_skip = inst.timer;
                ch.mod_level = if (pulse.level != keep_level) pulse.level else inst.modLevel();
            }
        }
        return pitch;
    }

    fn record(self: *const Sequencer, sink: anytype, c: u8, at: usize, kind: view.SequenceEventKind, payload: view.EventPayload) !void {
        try emit(sink, .{ .tick = self.tick, .instr_index = @intCast(at), .track = c, .channel = c, .kind = kind, .payload = payload });
    }

    fn command(self: *const Sequencer, sink: anytype, c: u8, at: usize, cmd: Command, value: u16) !void {
        try self.record(sink, c, at, .control, .{ .control = .{ .cc = @backingInt(cmd), .value = value } });
    }

    fn recordNote(self: *const Sequencer, sink: anytype, ch: *const Channel, c: u8, at: usize) !void {
        try self.record(sink, c, at, .duration_note, .{ .note = .{ .note = ch.pitch, .velocity = 63 - @min(ch.volume, 63), .duration_ticks = 0 } });
    }
};

const Recorder = struct {
    gpa: std.mem.Allocator,
    events: std.ArrayList(view.SequenceEvent) = .empty,
    open: [channel_count]?usize = @splat(null),

    fn add(self: *Recorder, ev: view.SequenceEvent) !void {
        const ends_note = switch (ev.kind) {
            .duration_note, .note_off => true,
            .control => ev.payload.control.cc == @backingInt(Command.cut),
            else => false,
        };
        if (ends_note) self.close(ev.channel, ev.tick);
        try self.events.append(self.gpa, ev);
        if (ev.kind == .duration_note) self.open[ev.channel] = self.events.items.len - 1;
    }

    fn close(self: *Recorder, c: u8, tick: u32) void {
        const index = self.open[c] orelse return;
        self.open[c] = null;
        const ev = &self.events.items[index];
        ev.payload.note.duration_ticks = tick - ev.tick;
    }

    fn finish(self: *Recorder, tick: u32) void {
        for (0..channel_count) |c| self.close(@intCast(c), tick);
    }
};

const Analysis = struct {
    events: []view.SequenceEvent,
    ticks: u32,
    loop_tick: u32,
    loops: bool,
    instrument_count: u16,
};

fn analyze(gpa: std.mem.Allocator, song: *const Song, subsong: u8) !Analysis {
    var recorder: Recorder = .{ .gpa = gpa };
    errdefer recorder.events.deinit(gpa);
    var seq: Sequencer = .{ .song = song, .subsong = subsong };
    seq.start(fmt.noop_chip);
    var highest: u16 = 0;
    const limit = @as(u32, song.rate) * max_song_seconds;
    while (seq.tick < limit) {
        const boundary = try seq.step(fmt.noop_chip, &recorder);
        if (recorder.events.items.len > max_analysis_events or seq.work > max_analysis_work) return error.InvalidD00;
        for (seq.channels) |ch| {
            if (ch.used) highest = @max(highest, ch.instrument);
        }
        if (boundary) break;
    }
    recorder.finish(seq.tick);
    const events = try recorder.events.toOwnedSlice(gpa);
    return .{
        .events = events,
        .ticks = seq.tick,
        .loop_tick = loopTick(events, &seq),
        .loops = seq.looping(),
        .instrument_count = @intCast(@min(@as(usize, highest) + 1, song.instrumentCapacity())),
    };
}

fn loopTick(events: []const view.SequenceEvent, seq: *const Sequencer) u32 {
    var entries: [channel_count]u32 = @splat(0);
    var since: [channel_count]u32 = @splat(0);
    for (events) |ev| {
        if (!isLoopEntry(seq, ev)) continue;
        entries[ev.track] += 1;
        since[ev.track] = seq.tick - ev.tick;
    }
    var lead: ?u8 = null;
    for (seq.channels, 0..) |ch, c| {
        if (!ch.looping()) continue;
        if (entries[c] == 0) return 0;
        if (lead == null or entries[c] < entries[lead.?]) lead = @intCast(c);
    }
    const first = lead orelse return 0;
    var found: u32 = 0;
    for (events) |ev| {
        if (ev.track != first or !isLoopEntry(seq, ev)) continue;
        const tick = ev.tick + since[first];
        if (tick >= seq.tick) break;
        for (seq.channels, 0..) |ch, c| {
            if (ch.looping() and (tick < since[c] or !enteredAt(events, seq, @intCast(c), tick - since[c]))) break;
        } else found = tick;
    }
    return found;
}

fn isLoopEntry(seq: *const Sequencer, ev: view.SequenceEvent) bool {
    const ch = seq.channels[ev.track];
    return ch.looping() and ev.kind == .control and ev.instr_index == ch.loop_entry and ev.payload.control.cc >= @backingInt(Command.pattern);
}

fn enteredAt(events: []const view.SequenceEvent, seq: *const Sequencer, c: u8, tick: u32) bool {
    var i = firstAt(events, tick);
    while (i < events.len and events[i].tick == tick) : (i += 1) {
        if (events[i].track == c and isLoopEntry(seq, events[i])) return true;
    }
    return false;
}

fn firstAt(events: []const view.SequenceEvent, tick: u32) usize {
    var lo: usize = 0;
    var hi = events.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        if (events[mid].tick < tick) lo = mid + 1 else hi = mid;
    }
    return lo;
}

const D00Source = struct {
    song: Song,
    seq: Sequencer,
    title: ?[]const u8,
    artist: ?[]const u8,
    sample_rate: u32,
    frac: u32 = 0,
    analysis: Analysis,
    restart_pending: bool = false,

    pub fn step(self: *D00Source, chip: fmt.Chip) fmt.StepResult {
        if (self.restart_pending) {
            self.restart_pending = false;
            self.seq.start(chip);
        }
        const boundary = self.seq.step(chip, {}) catch |err| switch (err) {};
        const frames = fmt.rescale(1, self.song.rate, self.sample_rate, &self.frac);
        if (!boundary) return .{ .frames = frames };
        if (self.seq.looping()) {
            self.seq.newPass();
            self.seq.tick = self.analysis.loop_tick;
        } else {
            self.restart_pending = true;
        }
        return .{ .frames = frames, .done = true };
    }

    pub fn info(self: *D00Source) fmt.TrackInfo {
        return .{
            .title = self.title,
            .title_embedded = self.title != null,
            .artist = self.artist,
            .format_name = format_name,
            .system = "OPL2",
            .loop = self.analysis.loops,
            .archive_track_count = self.song.subsongs,
            .archive_track_index = self.seq.subsong,
        };
    }

    pub fn durationFrames(self: *D00Source) u64 {
        return @intCast(@as(u128, self.analysis.ticks) * self.sample_rate / self.song.rate);
    }

    pub fn selectArchiveTrack(self: *D00Source, gpa: std.mem.Allocator, index: u32, chip: fmt.Chip) !void {
        const subsong: u8 = @intCast(@min(index, self.song.subsongs - 1));
        const analysis = try analyze(gpa, &self.song, subsong);
        gpa.free(self.analysis.events);
        self.analysis = analysis;
        self.seq.subsong = subsong;
        self.seq.start(chip);
        self.frac = 0;
        self.restart_pending = false;
    }

    pub fn playhead(self: *D00Source) view.Playhead {
        return .{ .tick = self.seq.tick, .flags = .{ .has_tick = true } };
    }

    pub fn sequenceState(self: *D00Source) view.SequenceStateBank {
        var bank = view.SequenceStateBank{ .channels = channel_count };
        for (self.seq.channels, 0..) |ch, i| {
            bank.slots[i] = .{
                .program = if (ch.used) ch.instrument else view.sequence_unassigned,
                .note = ch.pitch,
                .keyed = ch.key and !ch.cut,
                .transpose = std.math.lossyCast(i8, ch.transpose),
                .opl_voice = @intCast(i),
                .pc = if (ch.used) @intCast(ch.word_at) else view.sequence_pc_none,
                .duration = @intCast(@min(ch.rest_rows, 255)),
                .chan_tempo = @truncate(ch.speed),
                .fx = .{
                    .slide = ch.slide != 0,
                    .vibrato = ch.vib_depth != 0,
                    .modulate = ch.special_fx != none or ch.level_pulse != no_pulse,
                },
            };
        }
        return bank;
    }

    pub fn sequenceView(self: *D00Source) view.SequenceView {
        return .init(self, .{
            .kind = .event_stream,
            .track_count = channel_count,
            .channel_count = channel_count,
            .tick_rate = self.song.rate,
            .length_ticks = self.analysis.ticks,
            .event_count = @intCast(self.analysis.events.len),
        });
    }

    pub fn instrumentBank(self: *D00Source) view.InstrumentBank {
        return .init(self, .{
            .count = self.analysis.instrument_count,
        });
    }

    pub fn deinit(self: *D00Source, gpa: std.mem.Allocator) void {
        gpa.free(self.analysis.events);
        if (self.title) |t| gpa.free(t);
        if (self.artist) |a| gpa.free(a);
        gpa.free(self.song.data);
        gpa.destroy(self);
    }

    pub fn trackAt(self: *D00Source, index: u16) view.SequenceTrack {
        if (index >= channel_count) return .{};
        return .{ .channel = @intCast(index), .in_use = self.seq.channels[index].used };
    }

    pub fn eventLexicon(_: *D00Source, ev: view.SequenceEvent) view.EffectDesc {
        if (ev.payload != .control) return .{};
        const cmd: Command = @fromBackingInt(ev.payload.control.cc);
        return .{ .text = cmd.label() };
    }

    pub fn eventAt(self: *D00Source, index: u32) view.SequenceEvent {
        const events = self.analysis.events;
        return if (index < events.len) events[index] else .{};
    }

    pub fn instrumentAt(self: *D00Source, index: u16) view.InstrumentInfo {
        if (index >= self.analysis.instrument_count) return .{};
        const inst = self.song.instrument(index) orelse return .{};
        return .{ .patch = .{ .opl_2op = inst.oplPatch(self.song.version) } };
    }
};

fn isD00(ext: []const u8) bool {
    return std.ascii.eqlIgnoreCase(ext, ".d00");
}

fn readOldHeader(data: []const u8, base: usize) ?Header {
    if (data.len < base + old_header_len) return null;
    const h = data[base..];
    if (h[0] > 1 or h[2] == 0) return null;
    return .{
        .base = base,
        .version = @fromBackingInt(h[0]),
        .rate = if (h[0] == 0) 70 else h[1],
        .subsongs = h[2],
        .subsong_table = fmt.readU16Le(h, 3),
        .pattern_table = fmt.readU16Le(h, 5),
        .instrument_table = fmt.readU16Le(h, 7),
        .info = fmt.readU16Le(h, 9),
        .fx_table = fmt.readU16Le(h, 11),
    };
}

fn readHeader(data: []const u8, ext: []const u8) error{InvalidD00}!?Header {
    if (!std.mem.startsWith(u8, data, magic)) return if (isD00(ext)) readOldHeader(data, 0) else null;
    if (data.len < header_len) return error.InvalidD00;
    const version = data[7];
    if (version & 0x80 != 0) {
        if (!isD00(ext)) return null;
        var old = readOldHeader(data, reheader_offset) orelse return error.InvalidD00;
        old.title = data[11..43];
        old.author = data[43..75];
        return old;
    }
    if (data[6] != 0 or data[9] == 0 or data[10] != 0 or version < 2 or version > 4) return error.InvalidD00;
    return .{
        .base = 0,
        .version = @fromBackingInt(version),
        .rate = data[8],
        .subsongs = data[9],
        .subsong_table = fmt.readU16Le(data, 107),
        .pattern_table = fmt.readU16Le(data, 109),
        .instrument_table = fmt.readU16Le(data, 111),
        .info = fmt.readU16Le(data, 113),
        .fx_table = fmt.readU16Le(data, 115),
        .title = data[11..43],
        .author = data[43..75],
    };
}

fn validate(body: []const u8, header: Header) error{InvalidD00}!void {
    if (header.rate == 0) return error.InvalidD00;
    const table_end = header.subsong_table + @as(usize, header.subsongs) * subsong_len;
    if (table_end > body.len) return error.InvalidD00;
    for ([_]u16{ header.pattern_table, header.instrument_table }) |at| {
        if (at >= body.len) return error.InvalidD00;
    }
    if (header.info > body.len) return error.InvalidD00;
    if (header.version.hasFxTable() and header.fx_table >= body.len) return error.InvalidD00;
}

fn infoText(body: []const u8, offset: usize) []const u8 {
    if (offset >= body.len) return "";
    const window = body[offset..@min(body.len, offset + info_scan_len)];
    var line = window[0 .. std.mem.find(u8, window, "\xff\xff") orelse window.len];
    if (std.mem.findAny(u8, line, "\r\n\x00")) |cut| line = line[0..cut];
    return std.mem.trim(u8, line, " \xff");
}

pub fn load(
    gpa: std.mem.Allocator,
    data: []const u8,
    ctx: fmt.LoadContext,
) anyerror!?fmt.MusicSource {
    const header = (try readHeader(data, ctx.ext)) orelse return null;
    const body = data[header.base..];
    try validate(body, header);

    const copy = try gpa.dupe(u8, body);
    errdefer gpa.free(copy);
    const title: ?[]const u8 = (try cp437.decodeOptional(gpa, binary.text(header.title))) orelse
        try cp437.decodeOptional(gpa, infoText(body, header.info));
    errdefer if (title) |t| gpa.free(t);
    const artist: ?[]const u8 = try cp437.decodeOptional(gpa, binary.text(header.author));
    errdefer if (artist) |a| gpa.free(a);

    const src = try gpa.create(D00Source);
    errdefer gpa.destroy(src);
    src.* = .{
        .song = .{
            .data = copy,
            .version = header.version,
            .rate = header.rate,
            .subsongs = header.subsongs,
            .subsong_table = header.subsong_table,
            .pattern_table = header.pattern_table,
            .instrument_table = header.instrument_table,
            .fx_table = header.fx_table,
        },
        .seq = undefined,
        .title = title,
        .artist = artist,
        .sample_rate = ctx.sample_rate,
        .analysis = undefined,
    };
    if (!src.song.playable()) return error.InvalidD00;
    const subsong: u8 = @intCast(@min(ctx.track_index, header.subsongs - 1));
    src.analysis = try analyze(gpa, &src.song, subsong);
    src.seq = .{ .song = &src.song, .subsong = subsong };
    src.seq.start(ctx.chip);
    return fmt.MusicSource.init(src, visualizer_name);
}

pub const format = fmt.Format.init(@This());

// --- tests -------------------------------------------------------------------

const TrackSpec = struct {
    speed: u16,
    orders: []const u16,
    volume: u8 = 0,
};

const Spec = struct {
    version: u8 = 4,
    rate: u8 = 70,
    title: []const u8 = "",
    author: []const u8 = "",
    subsongs: []const [channel_count]?TrackSpec,
    patterns: []const []const u16,
    instruments: []const [instrument_len]u8 = &.{test_instrument},
    fx: []const []const u8 = &.{},
    info: []const u8 = "",
    reheader: bool = false,
};

const test_instrument = [instrument_len]u8{ 0xf2, 0x77, 0x00, 0x01, 0x00, 0xf2, 0x77, 0x10, 0x01, 0x00, 0x00, 0x00, 0x00, 0x0f, 0x00, 0x00 };

fn appendWord(out: *std.ArrayList(u8), gpa: std.mem.Allocator, value: u16) !void {
    var bytes: [2]u8 = undefined;
    std.mem.writeInt(u16, &bytes, value, .little);
    try out.appendSlice(gpa, &bytes);
}

fn putWord(buf: []u8, at: usize, value: u16) void {
    std.mem.writeInt(u16, buf[at..][0..2], value, .little);
}

fn pack(gpa: std.mem.Allocator, spec: Spec) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    const tagged = spec.version >= 2;
    const prefix: usize = if (spec.reheader) reheader_offset else 0;
    try out.appendNTimes(gpa, 0, prefix + @as(usize, if (tagged) header_len else old_header_len));
    const subsong_table = out.items.len - prefix;
    try out.appendNTimes(gpa, 0, spec.subsongs.len * subsong_len);
    for (spec.subsongs, 0..) |channels, s| {
        for (channels, 0..) |maybe, c| {
            const t = maybe orelse continue;
            const row = prefix + subsong_table + s * subsong_len;
            putWord(out.items, row + c * 2, @intCast(out.items.len - prefix));
            out.items[row + 18 + c] = t.volume;
            try appendWord(&out, gpa, t.speed);
            for (t.orders) |w| try appendWord(&out, gpa, w);
        }
    }
    const pattern_table = out.items.len - prefix;
    try out.appendNTimes(gpa, 0, spec.patterns.len * 2);
    for (spec.patterns, 0..) |words, i| {
        putWord(out.items, prefix + pattern_table + i * 2, @intCast(out.items.len - prefix));
        for (words) |w| try appendWord(&out, gpa, w);
        try appendWord(&out, gpa, pattern_end);
    }
    const instrument_table = out.items.len - prefix;
    for (spec.instruments) |inst| try out.appendSlice(gpa, &inst);
    const fx_table = out.items.len - prefix;
    for (spec.fx) |rec| try out.appendSlice(gpa, rec);
    const info = out.items.len - prefix;
    try out.appendSlice(gpa, spec.info);
    try out.appendSlice(gpa, "\xff\xff");

    const buf = out.items;
    const offsets = [_]usize{ subsong_table, pattern_table, instrument_table, info, fx_table };
    if (tagged or spec.reheader) {
        @memcpy(buf[0..magic.len], magic);
        buf[7] = if (spec.reheader) 0x80 else spec.version;
        buf[8] = spec.rate;
        buf[9] = @intCast(spec.subsongs.len);
        @memset(buf[11..reheader_offset], ' ');
        @memcpy(buf[11..][0..spec.title.len], spec.title);
        @memcpy(buf[43..][0..spec.author.len], spec.author);
    }
    if (tagged) {
        for (offsets, 0..) |at, i| putWord(buf, 107 + i * 2, @intCast(at));
    } else {
        buf[prefix] = spec.version;
        buf[prefix + 1] = spec.rate;
        buf[prefix + 2] = @intCast(spec.subsongs.len);
        for (offsets, 0..) |at, i| putWord(buf, prefix + 3 + i * 2, @intCast(at));
    }
    return out.toOwnedSlice(gpa);
}

fn noteWord(rows: u8, note: u8) u16 {
    return @as(u16, rows) << 8 | note;
}

fn fxWord(cmd: Command, param: u12) u16 {
    return @as(u16, @backingInt(cmd)) << 12 | param;
}

fn oneChannel(t: TrackSpec) [1][channel_count]?TrackSpec {
    var channels: [channel_count]?TrackSpec = @splat(null);
    channels[0] = t;
    return .{channels};
}

const Probe = struct {
    regs: [0x100]u8 = @splat(0),
    key_ons: [channel_count]u32 = @splat(0),

    fn write(ptr: *anyopaque, reg: u16, value: u8) void {
        const self: *Probe = @ptrCast(@alignCast(ptr));
        const r: u8 = @truncate(reg);
        if (r >= 0xb0 and r < 0xb0 + channel_count and value & 0x20 != 0 and self.regs[r] & 0x20 == 0) {
            self.key_ons[r - 0xb0] += 1;
        }
        self.regs[r] = value;
    }

    fn flush(_: *anyopaque) void {}

    fn chip(self: *Probe) fmt.Chip {
        return .{ .ptr = self, .vtable = &.{ .writeReg = write, .flush = flush } };
    }

    fn keyed(self: *const Probe, c: u8) bool {
        return self.regs[0xb0 + c] & 0x20 != 0;
    }

    fn freq(self: *const Probe, c: u8) u16 {
        return self.regs[0xa0 + c] | (@as(u16, self.regs[0xb0 + c] & 0x1f) << 8);
    }
};

fn loadSong(gpa: std.mem.Allocator, data: []const u8, chip: fmt.Chip) !fmt.MusicSource {
    return (try load(gpa, data, .{ .sample_rate = 44100, .chip = chip, .ext = ".d00", .name = "tune.d00" })).?;
}

fn steps(src: fmt.MusicSource, chip: fmt.Chip, n: usize) void {
    for (0..n) |_| _ = src.step(chip);
}

test "d00 v4 names itself from the header and keys its first note when the speed accumulator overflows" {
    const gpa = std.testing.allocator;
    const data = try pack(gpa, .{
        .title = "Beyond Minds",
        .author = "Drax",
        .subsongs = &oneChannel(.{ .speed = 0x40, .orders = &.{ 0, order_jump, 0 } }),
        .patterns = &.{&.{ fxWord(.instrument, 0), noteWord(1, 48) }},
    });
    defer gpa.free(data);
    var probe: Probe = .{};
    const src = try loadSong(gpa, data, probe.chip());
    defer src.deinit(gpa);

    const track_info = src.info();
    try std.testing.expectEqualStrings("D00", track_info.format_name);
    try std.testing.expectEqualStrings("sequence", track_info.visualizer);
    try std.testing.expectEqualStrings("Beyond Minds", track_info.title.?);
    try std.testing.expectEqualStrings("Drax", track_info.artist.?);
    try std.testing.expect(track_info.loop);
    try std.testing.expectEqual(@as(u16, 1), src.views().instruments.?.count);

    steps(src, probe.chip(), 2);
    try std.testing.expect(!probe.keyed(0));
    steps(src, probe.chip(), 1);
    try std.testing.expect(probe.keyed(0));
    try std.testing.expectEqual(noteFreq(48), probe.freq(0));

    const sv = src.views().sequence.?;
    var dest: [8]view.SequenceEvent = undefined;
    const first_row = sv.readTicks(2, 3, &dest);
    try std.testing.expectEqual(@as(u16, 3), first_row.written);
    try std.testing.expectEqual(view.SequenceEventKind.control, dest[0].kind);
    try std.testing.expectEqual(view.SequenceEventKind.program, dest[1].kind);
    try std.testing.expectEqual(view.SequenceEventKind.duration_note, dest[2].kind);
    try std.testing.expectEqual(@as(?u32, 4), dest[2].payload.note.duration_ticks);
}

test "d00 countdown speeds in versions 1 and 2 play a row every speed plus one ticks" {
    const gpa = std.testing.allocator;
    for ([_]u8{ 1, 2 }) |version| {
        const data = try pack(gpa, .{
            .version = version,
            .subsongs = &oneChannel(.{ .speed = 2, .orders = &.{ 0, order_end } }),
            .patterns = &.{&.{ noteWord(0, 48), noteWord(0, 50) }},
        });
        defer gpa.free(data);
        const other = fmt.LoadContext{ .sample_rate = 44100, .chip = fmt.noop_chip, .ext = ".bin", .name = "tune.bin" };
        if (version < 2) try std.testing.expect(try load(gpa, data, other) == null);

        var probe: Probe = .{};
        const src = try loadSong(gpa, data, probe.chip());
        defer src.deinit(gpa);
        steps(src, probe.chip(), 1);
        try std.testing.expectEqual(@as(u32, 1), probe.key_ons[0]);
        steps(src, probe.chip(), 2);
        try std.testing.expectEqual(@as(u32, 1), probe.key_ons[0]);
        steps(src, probe.chip(), 1);
        try std.testing.expectEqual(@as(u32, 2), probe.key_ons[0]);
        try std.testing.expectEqual(noteFreq(50), probe.freq(0));
    }
}

test "d00 order lists transpose, change speed in place and loop to their jump target" {
    const gpa = std.testing.allocator;
    const data = try pack(gpa, .{
        .subsongs = &oneChannel(.{ .speed = 0x80, .orders = &.{ 0x8102, 0, 0x9080, 0x8003, 0, 0, order_jump, 2 } }),
        .patterns = &.{&.{noteWord(0, 48)}},
    });
    defer gpa.free(data);
    var probe: Probe = .{};
    const src = try loadSong(gpa, data, probe.chip());
    defer src.deinit(gpa);

    steps(src, probe.chip(), 2);
    try std.testing.expectEqual(noteFreq(46), probe.freq(0));
    steps(src, probe.chip(), 2);
    try std.testing.expectEqual(noteFreq(51), probe.freq(0));
    try std.testing.expect(src.step(probe.chip()).done);
    try std.testing.expectEqual(@as(u32, 3), src.playhead().?.tick);
    try std.testing.expectEqual(@as(u32, 4), probe.key_ons[0]);
    try std.testing.expect(!src.step(probe.chip()).done);
    try std.testing.expectEqual(noteFreq(51), probe.freq(0));
    try std.testing.expectEqual(@as(u32, 5), probe.key_ons[0]);
    try std.testing.expect(src.step(probe.chip()).done);
}

test "d00 stopped songs end without looping and restart on the next step" {
    const gpa = std.testing.allocator;
    const data = try pack(gpa, .{
        .subsongs = &oneChannel(.{ .speed = 0x80, .orders = &.{ 0, order_end } }),
        .patterns = &.{&.{noteWord(0, 48)}},
    });
    defer gpa.free(data);
    var probe: Probe = .{};
    const src = try loadSong(gpa, data, probe.chip());
    defer src.deinit(gpa);

    try std.testing.expect(!src.info().loop);
    steps(src, probe.chip(), 2);
    try std.testing.expect(probe.keyed(0));
    try std.testing.expect(src.step(probe.chip()).done);
    try std.testing.expect(probe.keyed(0));
    steps(src, probe.chip(), 1);
    try std.testing.expect(!probe.keyed(0));
    steps(src, probe.chip(), 1);
    try std.testing.expect(probe.keyed(0));
}

test "d00 songs restart once no channel keeps looping" {
    const gpa = std.testing.allocator;
    const lists = [_][]const u16{
        &.{ 0, order_jump, 3, order_end },
        &.{ 0, order_jump, 3, 0x9000, 0 },
        &.{ 0, order_jump, 3, 0, order_end },
    };
    for (lists, [_]bool{ false, false, true }) |orders, loops| {
        const data = try pack(gpa, .{
            .subsongs = &oneChannel(.{ .speed = 0x80, .orders = orders }),
            .patterns = &.{&.{noteWord(0, 48)}},
        });
        defer gpa.free(data);
        var probe: Probe = .{};
        const src = try loadSong(gpa, data, probe.chip());
        defer src.deinit(gpa);

        try std.testing.expectEqual(loops, src.info().loop);
        steps(src, probe.chip(), 2);
        try std.testing.expect(src.step(probe.chip()).done);
        if (loops) try std.testing.expect(src.step(probe.chip()).done);
        steps(src, probe.chip(), 1);
        try std.testing.expect(!probe.keyed(0));
        steps(src, probe.chip(), 1);
        try std.testing.expect(probe.keyed(0));
    }
}

test "d00 rests release, holds sustain and tied notes glide without a retrigger" {
    const gpa = std.testing.allocator;
    const data = try pack(gpa, .{
        .subsongs = &oneChannel(.{ .speed = 0x80, .orders = &.{ 0, order_end } }),
        .patterns = &.{&.{ noteWord(0, 48), noteWord(tie_rows, 50), noteWord(0, 0x7e), noteWord(0, 0) }},
    });
    defer gpa.free(data);
    var probe: Probe = .{};
    const src = try loadSong(gpa, data, probe.chip());
    defer src.deinit(gpa);

    steps(src, probe.chip(), 2);
    try std.testing.expectEqual(@as(u32, 1), probe.key_ons[0]);
    steps(src, probe.chip(), 1);
    try std.testing.expectEqual(@as(u32, 1), probe.key_ons[0]);
    try std.testing.expectEqual(noteFreq(50), probe.freq(0));
    steps(src, probe.chip(), 1);
    try std.testing.expect(probe.keyed(0));
    steps(src, probe.chip(), 1);
    try std.testing.expect(!probe.keyed(0));
}

test "d00 level, slide and vibrato effects shape the voice tick by tick" {
    const gpa = std.testing.allocator;
    var channels: [channel_count]?TrackSpec = @splat(null);
    channels[0] = .{ .speed = 0x80, .orders = &.{ 0, order_end } };
    channels[1] = .{ .speed = 0x80, .orders = &.{ 1, order_end } };
    const data = try pack(gpa, .{
        .subsongs = &.{channels},
        .patterns = &.{
            &.{ fxWord(.level, 32), fxWord(.slide_up, 4), noteWord(8, 48) },
            &.{ fxWord(.vibrato, 0x203), noteWord(8, 48) },
        },
    });
    defer gpa.free(data);
    var probe: Probe = .{};
    const src = try loadSong(gpa, data, probe.chip());
    defer src.deinit(gpa);

    steps(src, probe.chip(), 2);
    const base = noteFreq(48);
    try std.testing.expectEqual(@as(u8, 32), probe.regs[0x43]);
    try std.testing.expectEqual(base, probe.freq(0));
    try std.testing.expectEqual(base, probe.freq(1));
    steps(src, probe.chip(), 1);
    try std.testing.expectEqual(base + 4, probe.freq(0));
    try std.testing.expectEqual(base + 3, probe.freq(1));
    steps(src, probe.chip(), 1);
    try std.testing.expectEqual(base + 8, probe.freq(0));
    try std.testing.expectEqual(base, probe.freq(1));
    steps(src, probe.chip(), 1);
    try std.testing.expectEqual(base - 3, probe.freq(1));
}

test "d00 SpFX chains and level pulses rewrite instrument, pitch and level" {
    const gpa = std.testing.allocator;
    var second = test_instrument;
    second[0] = 0x81;
    const spfx = try pack(gpa, .{
        .subsongs = &oneChannel(.{ .speed = 0x80, .orders = &.{ 0, order_end } }),
        .patterns = &.{&.{ fxWord(.special_fx, 0), noteWord(8, 48) }},
        .instruments = &.{ test_instrument, second },
        .fx = &.{
            &.{ 0x01, 0x00, 12, 0x20, 0, 0, 0x01, 0x00 },
            &.{ 0x00, 0x80, 36, 0xff, 1, 5, 0xff, 0xff },
        },
    });
    defer gpa.free(spfx);
    var probe: Probe = .{};
    const src = try loadSong(gpa, spfx, probe.chip());
    defer src.deinit(gpa);
    steps(src, probe.chip(), 2);
    try std.testing.expectEqual(noteFreq(60), probe.freq(0));
    try std.testing.expectEqual(@as(u8, 60), src.sequenceState().?.slots[0].note);
    try std.testing.expectEqual(@as(u8, 0x81), probe.regs[0x63]);
    try std.testing.expectEqual(@as(u8, 0x20), probe.regs[0x40]);
    steps(src, probe.chip(), 1);
    try std.testing.expectEqual(noteFreq(36), probe.freq(0));
    try std.testing.expectEqual(@as(u8, 36), src.sequenceState().?.slots[0].note);
    try std.testing.expectEqual(@as(u8, 0xf2), probe.regs[0x63]);
    try std.testing.expectEqual(@as(u8, 0x21), probe.regs[0x40]);
    try std.testing.expect(src.sequenceState().?.slots[0].fx.modulate);

    var pulsing = test_instrument;
    pulsing[11] = 1;
    const pulses = try pack(gpa, .{
        .version = 1,
        .subsongs = &oneChannel(.{ .speed = 1, .orders = &.{ 0, order_end } }),
        .patterns = &.{&.{ fxWord(.instrument, 0), noteWord(8, 48) }},
        .instruments = &.{pulsing},
        .fx = &.{&.{ 0x10, 2, 0, 1 }},
    });
    defer gpa.free(pulses);
    var pulse_probe: Probe = .{};
    const pulse_src = try loadSong(gpa, pulses, pulse_probe.chip());
    defer pulse_src.deinit(gpa);
    steps(pulse_src, pulse_probe.chip(), 1);
    try std.testing.expectEqual(@as(u8, 0x10), pulse_probe.regs[0x40]);
    steps(pulse_src, pulse_probe.chip(), 1);
    try std.testing.expectEqual(@as(u8, 0x12), pulse_probe.regs[0x40]);
}

test "d00 subsongs select by index, clamp past the last and tolerate empty slots" {
    const gpa = std.testing.allocator;
    var first: [channel_count]?TrackSpec = @splat(null);
    first[0] = .{ .speed = 0x80, .orders = &.{ 0, order_end } };
    var third: [channel_count]?TrackSpec = @splat(null);
    third[1] = .{ .speed = 0x80, .orders = &.{ 0, order_end } };
    const data = try pack(gpa, .{
        .subsongs = &.{ first, @splat(null), third },
        .patterns = &.{&.{noteWord(0, 48)}},
    });
    defer gpa.free(data);
    var probe: Probe = .{};
    const src = (try load(gpa, data, .{ .sample_rate = 44100, .chip = probe.chip(), .ext = ".d00", .track_index = 9 })).?;
    defer src.deinit(gpa);

    try std.testing.expectEqual(@as(u32, 3), src.info().archive_track_count);
    try std.testing.expectEqual(@as(u32, 2), src.info().archive_track_index);
    steps(src, probe.chip(), 2);
    try std.testing.expect(probe.keyed(1) and !probe.keyed(0));

    try std.testing.expect(try src.selectArchiveTrack(gpa, 1, probe.chip()));
    try std.testing.expectEqual(@as(u32, 1), src.info().archive_track_index);
    try std.testing.expect(src.step(probe.chip()).done);
    try std.testing.expect(!probe.keyed(1));

    try std.testing.expect(try src.selectArchiveTrack(gpa, 0, probe.chip()));
    steps(src, probe.chip(), 2);
    try std.testing.expect(probe.keyed(0));
}

test "d00 rejects malformed headers and survives hostile tables" {
    const gpa = std.testing.allocator;
    const good = try pack(gpa, .{
        .subsongs = &oneChannel(.{ .speed = 0x80, .orders = &.{ 0, order_end } }),
        .patterns = &.{&.{noteWord(0, 48)}},
    });
    defer gpa.free(good);
    const ctx = fmt.LoadContext{ .sample_rate = 44100, .chip = fmt.noop_chip, .ext = ".d00", .name = "x.d00" };

    const bad = try gpa.dupe(u8, good);
    defer gpa.free(bad);
    bad[7] = 5;
    try std.testing.expectError(error.InvalidD00, load(gpa, bad, ctx));
    bad[7] = 4;
    bad[8] = 0;
    try std.testing.expectError(error.InvalidD00, load(gpa, bad, ctx));
    bad[8] = 70;
    bad[9] = 255;
    try std.testing.expectError(error.InvalidD00, load(gpa, bad, ctx));
    bad[9] = 1;
    putWord(bad, 109, @intCast(bad.len));
    try std.testing.expectError(error.InvalidD00, load(gpa, bad, ctx));
    try std.testing.expectError(error.InvalidD00, load(gpa, good[0..100], ctx));
    try std.testing.expect(try load(gpa, "plain bytes", ctx) == null);

    const silent = try pack(gpa, .{ .subsongs = &.{@splat(null)}, .patterns = &.{&.{}} });
    defer gpa.free(silent);
    try std.testing.expectError(error.InvalidD00, load(gpa, silent, ctx));

    for ([_][]const u16{ &.{ 0x7fff, order_end }, &.{ 0, order_jump, 0 }, &.{0x8001} }) |orders| {
        const hostile = try pack(gpa, .{
            .subsongs = &oneChannel(.{ .speed = 0xffff, .orders = orders }),
            .patterns = &.{&.{}},
        });
        defer gpa.free(hostile);
        const src = (try load(gpa, hostile, ctx)).?;
        defer src.deinit(gpa);
        var guard: u32 = 0;
        while (!src.step(fmt.noop_chip).done) : (guard += 1) try std.testing.expect(guard < 64);
    }
}

test "d00 old songs take their title from the info text or the new header" {
    const gpa = std.testing.allocator;
    const plain = try pack(gpa, .{
        .version = 0,
        .rate = 1,
        .subsongs = &oneChannel(.{ .speed = 1, .orders = &.{ 0, order_end } }),
        .patterns = &.{&.{noteWord(0, 48)}},
        .info = "Title music by DRAX\r\nconverted by JCH",
    });
    defer gpa.free(plain);
    const src = try loadSong(gpa, plain, fmt.noop_chip);
    defer src.deinit(gpa);
    try std.testing.expectEqualStrings("Title music by DRAX", src.info().title.?);
    try std.testing.expectEqual(@as(u32, 70), src.views().sequence.?.tick_rate);

    const tagged = try pack(gpa, .{
        .version = 1,
        .reheader = true,
        .title = "Gone",
        .subsongs = &oneChannel(.{ .speed = 1, .orders = &.{ 0, order_end } }),
        .patterns = &.{&.{noteWord(0, 48)}},
    });
    defer gpa.free(tagged);
    const old = try loadSong(gpa, tagged, fmt.noop_chip);
    defer old.deinit(gpa);
    try std.testing.expectEqualStrings("Gone", old.info().title.?);
}

test "d00 channel volumes above 63 scale past the level range as AdPlug does" {
    const gpa = std.testing.allocator;
    const data = try pack(gpa, .{
        .subsongs = &oneChannel(.{ .speed = 0x80, .orders = &.{ 0, order_end }, .volume = 0x40 }),
        .patterns = &.{&.{noteWord(8, 48)}},
    });
    defer gpa.free(data);
    var probe: Probe = .{};
    const src = try loadSong(gpa, data, probe.chip());
    defer src.deinit(gpa);
    steps(src, probe.chip(), 2);
    try std.testing.expectEqual(@as(u8, 0x40), probe.regs[0x43]);
}

test "d00 loop start is found when the jump lands on the pattern word of a transpose pair" {
    const gpa = std.testing.allocator;
    const data = try pack(gpa, .{
        .subsongs = &oneChannel(.{ .speed = 0x80, .orders = &.{ 0x8003, 0, order_jump, 1 } }),
        .patterns = &.{&.{ noteWord(0, 48), noteWord(0, 50), noteWord(0, 52), noteWord(0, 53) }},
    });
    defer gpa.free(data);
    const src = try loadSong(gpa, data, fmt.noop_chip);
    defer src.deinit(gpa);
    var guard: u32 = 0;
    while (!src.step(fmt.noop_chip).done) : (guard += 1) try std.testing.expect(guard < 16);
    try std.testing.expectEqual(@as(u32, 2), src.playhead().?.tick);
}

test "d00 loop playhead follows channels that jumped on earlier ticks" {
    const gpa = std.testing.allocator;
    var tracks: [channel_count]?TrackSpec = @splat(null);
    tracks[0] = .{ .speed = 0x80, .orders = &.{ 0, 1, order_jump, 1 } };
    tracks[1] = .{ .speed = 0x80, .orders = &.{ 2, 1, order_jump, 1 } };
    const data = try pack(gpa, .{
        .subsongs = &.{tracks},
        .patterns = &.{
            &.{ noteWord(0, 48), noteWord(0, 50) },
            &.{ noteWord(0, 52), noteWord(0, 53), noteWord(0, 55), noteWord(0, 57), noteWord(0, 59), noteWord(0, 60) },
            &.{ noteWord(0, 36), noteWord(0, 38), noteWord(0, 40), noteWord(0, 41) },
        },
    });
    defer gpa.free(data);
    const src = try loadSong(gpa, data, fmt.noop_chip);
    defer src.deinit(gpa);
    var guard: u32 = 0;
    while (!src.step(fmt.noop_chip).done) : (guard += 1) try std.testing.expect(guard < 32);
    try std.testing.expectEqual(@as(u32, 6), src.playhead().?.tick);
}

test "d00 loop playhead finds the first-pass tick every looping channel shares" {
    const gpa = std.testing.allocator;
    const Case = struct { speed: u16, orders: [2][]const u16, playhead: u32 };
    const cases = [_]Case{
        .{ .speed = 0x80, .orders = .{ &.{ 0, 1, order_jump, 1 }, &.{ 2, order_jump, 0 } }, .playhead = 6 },
        .{ .speed = 0x80, .orders = .{ &.{ 2, order_jump, 3, 3, order_jump, 3 }, &.{ 0, 3, order_jump, 1 } }, .playhead = 6 },
        .{ .speed = 6, .orders = .{ &.{ 0, 0, 0, 1, order_jump, 3 }, &.{ 1, order_jump, 0 } }, .playhead = 279 },
        .{ .speed = 0x80, .orders = .{ &.{ 0, order_jump, 3, 1, order_end }, &.{ 0, 0, 1, order_jump, 2 } }, .playhead = 10 },
        .{ .speed = 0x80, .orders = .{ &.{ 1, 1, 1, 1, 1, 1, order_end }, &.{ 0, 0x9040, 2, order_jump, 0 } }, .playhead = 14 },
    };
    for (cases) |case| {
        var tracks: [channel_count]?TrackSpec = @splat(null);
        tracks[0] = .{ .speed = case.speed, .orders = case.orders[0] };
        tracks[1] = .{ .speed = case.speed, .orders = case.orders[1] };
        const data = try pack(gpa, .{
            .subsongs = &.{tracks},
            .patterns = &.{
                &.{ noteWord(0, 48), noteWord(0, 50), noteWord(0, 52), noteWord(0, 53) },
                &.{ noteWord(0, 55), noteWord(0, 57), noteWord(0, 59), noteWord(0, 60) },
                &.{ noteWord(0, 36), noteWord(0, 38) },
                &.{ noteWord(0, 40), noteWord(0, 41), noteWord(0, 43) },
            },
        });
        defer gpa.free(data);
        const src = try loadSong(gpa, data, fmt.noop_chip);
        defer src.deinit(gpa);
        var guard: u32 = 0;
        while (!src.step(fmt.noop_chip).done) : (guard += 1) try std.testing.expect(guard < 512);
        try std.testing.expectEqual(case.playhead, src.playhead().?.tick);
    }
}

test "d00 loop playhead returns to the loop point when passes vary by a tick" {
    const gpa = std.testing.allocator;
    const data = try pack(gpa, .{
        .subsongs = &oneChannel(.{ .speed = 0x30, .orders = &.{ 0, order_jump, 0 } }),
        .patterns = &.{&.{ noteWord(0, 48), noteWord(0, 50), noteWord(0, 52), noteWord(0, 53) }},
    });
    defer gpa.free(data);
    const src = try loadSong(gpa, data, fmt.noop_chip);
    defer src.deinit(gpa);
    var guard: u32 = 0;
    while (!src.step(fmt.noop_chip).done) : (guard += 1) try std.testing.expect(guard < 64);
    const loop_point = src.playhead().?.tick;
    var passes: u32 = 0;
    while (passes < 40) : (guard += 1) {
        try std.testing.expect(guard < 1024);
        if (!src.step(fmt.noop_chip).done) continue;
        try std.testing.expectEqual(loop_point, src.playhead().?.tick);
        passes += 1;
    }
}

test "d00 cut voices show as released" {
    const gpa = std.testing.allocator;
    const data = try pack(gpa, .{
        .subsongs = &oneChannel(.{ .speed = 0x80, .orders = &.{ 0, order_end } }),
        .patterns = &.{&.{ noteWord(0, 48), fxWord(.cut, 3), noteWord(0, 50) }},
    });
    defer gpa.free(data);
    const src = try loadSong(gpa, data, fmt.noop_chip);
    defer src.deinit(gpa);
    steps(src, fmt.noop_chip, 2);
    try std.testing.expect(src.sequenceState().?.slots[0].keyed);
    steps(src, fmt.noop_chip, 1);
    try std.testing.expect(!src.sequenceState().?.slots[0].keyed);
    steps(src, fmt.noop_chip, 4);
    try std.testing.expect(src.sequenceState().?.slots[0].keyed);
}

test "d00 analysis refuses songs that flood the event index" {
    const gpa = std.testing.allocator;
    var flood: [500]u16 = @splat(fxWord(.level, 0));
    flood[flood.len - 1] = noteWord(0, 48);
    var channels: [channel_count]?TrackSpec = @splat(null);
    channels[0] = .{ .speed = 1, .orders = &.{ 0, order_end } };
    channels[1] = .{ .speed = 0x80, .orders = &.{ 1, order_jump, 0 } };
    const data = try pack(gpa, .{
        .subsongs = &.{channels},
        .patterns = &.{ &.{fxWord(.cut, 0xfff)}, &flood },
    });
    defer gpa.free(data);
    try std.testing.expectError(error.InvalidD00, load(gpa, data, .{ .sample_rate = 44100, .chip = fmt.noop_chip, .ext = ".d00" }));
}

test "d00 a subsong that floods the index fails to select and keeps the current one" {
    const gpa = std.testing.allocator;
    var flood: [500]u16 = @splat(fxWord(.level, 0));
    flood[flood.len - 1] = noteWord(0, 48);
    var calm: [channel_count]?TrackSpec = @splat(null);
    calm[0] = .{ .speed = 0x80, .orders = &.{ 0, order_end } };
    var hostile: [channel_count]?TrackSpec = @splat(null);
    hostile[0] = .{ .speed = 1, .orders = &.{ 1, order_end } };
    hostile[1] = .{ .speed = 0x80, .orders = &.{ 2, order_jump, 0 } };
    const data = try pack(gpa, .{
        .subsongs = &.{ calm, hostile },
        .patterns = &.{ &.{noteWord(0, 48)}, &.{fxWord(.cut, 0xfff)}, &flood },
    });
    defer gpa.free(data);
    const src = try loadSong(gpa, data, fmt.noop_chip);
    defer src.deinit(gpa);
    try std.testing.expectError(error.InvalidD00, src.selectArchiveTrack(gpa, 1, fmt.noop_chip));
    try std.testing.expectEqual(@as(u32, 0), src.info().archive_track_index);
    steps(src, fmt.noop_chip, 2);
    try std.testing.expect(src.sequenceState().?.slots[0].keyed);
}

fn loadAndRelease(gpa: std.mem.Allocator, data: []const u8) !void {
    const src = try loadSong(gpa, data, fmt.noop_chip);
    src.deinit(gpa);
}

test "d00 load releases everything when an allocation fails" {
    const gpa = std.testing.allocator;
    const data = try pack(gpa, .{
        .title = "Fis3",
        .author = "Drax and Metal",
        .subsongs = &oneChannel(.{ .speed = 0x40, .orders = &.{ 0, order_jump, 0 } }),
        .patterns = &.{&.{ fxWord(.instrument, 0), noteWord(1, 48), noteWord(0, 50) }},
    });
    defer gpa.free(data);
    try std.testing.checkAllAllocationFailures(gpa, loadAndRelease, .{data});
}
