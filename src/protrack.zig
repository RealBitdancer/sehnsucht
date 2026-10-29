//
// Copyright (c) 2026 Bitdancer (github.com/RealBitdancer).
// SPDX-License-Identifier: MIT
//

const std = @import("std");
const fmt = @import("format.zig");
const view = @import("view.zig");
const fm = @import("fm.zig");
const cp437 = @import("cp437.zig");

pub const visualizer_name = "tracker";
pub const channel_count = 9;
pub const rows_per_pattern = 64;
pub const jump_marker = 0x80;
pub const pattern_capacity = jump_marker;
pub const order_capacity = 256;
pub const max_note = 96;
pub const key_off = 127;
pub const max_level = 63;
pub const default_speed = 6;

pub const NoteTable = [12]u16;
pub const note_fnum: NoteTable = fm.fnum_notes_340;

pub fn noteView(note: u8) view.Note {
    if (note == 0) return .none;
    if (note == key_off) return .off;
    const index = @min(note, max_note) - 1;
    return .fromIndex(index);
}

pub const ChannelSet = std.StaticBitSet(channel_count);

const min_fnum = 342;
const max_fnum = 686;
const max_octave = 7;
const key_on: u8 = 0x20;
const ksl_mask: u8 = 0xc0;
const tremolo_bit: u8 = 0x80;
const vibrato_bit: u8 = 0x40;
const volume_slide_period = 4;
const arpeggio_steps = 3;
const vibrato_cycle = 64;
const max_vibrato_depth = 14;
const vibrato_table = [32]u8{ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 16, 15, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1 };

pub const Operator = extern struct {
    character: u8 = 0,
    level: u8 = 0,
    attack_decay: u8 = 0,
    sustain_release: u8 = 0,
    wave: u8 = 0,

    fn params(self: Operator) view.OperatorParams {
        return fmt.operatorParams(self.character, self.level, self.attack_decay, self.sustain_release, self.wave);
    }

    fn volume(self: Operator) u8 {
        return max_level - (self.level & max_level);
    }
};

pub const Patch = extern struct {
    modulator: Operator = .{},
    carrier: Operator = .{},
    connection: u8 = 0,

    pub fn fromInterleaved(registers: anytype, connection: u8) Patch {
        var result: Patch = .{ .connection = connection };
        inline for (@typeInfo(Operator).@"struct".field_names) |name| {
            const pair = @field(registers, name);
            @field(result.modulator, name) = pair.modulator;
            @field(result.carrier, name) = pair.carrier;
        }
        return result;
    }

    pub fn additive(self: *const Patch) bool {
        return self.connection & 1 != 0;
    }

    pub fn silent(self: *const Patch) bool {
        return std.mem.allEqual(u8, std.mem.asBytes(self), 0);
    }

    pub fn opl(self: *const Patch) view.OplPatch {
        return .{
            .ops = .{ self.modulator.params(), self.carrier.params(), .{}, .{} },
            .feedback = @truncate(self.connection >> 1),
            .additive = self.additive(),
        };
    }
};

pub const CarrierFirst = extern struct { carrier: u8, modulator: u8 };
pub const ModulatorFirst = extern struct { modulator: u8, carrier: u8 };

pub const CarrierFirstPatch = extern struct {
    character: CarrierFirst,
    level: CarrierFirst,
    attack_decay: CarrierFirst,
    sustain_release: CarrierFirst,
    connection: u8,
    wave: CarrierFirst,
    unused: u8,

    pub fn patch(self: *const CarrierFirstPatch) Patch {
        return .fromInterleaved(self, self.connection);
    }
};

pub const Instrument = struct {
    patch: Patch = .{},
    slide: i8 = 0,
    arpeggio_start: u8 = 0,
    arpeggio_speed: u8 = 0,
};

pub const ArpeggioTable = struct {
    values: [256]u8,
    commands: [256]u8,

    const Command = enum(u8) { none = 0, set_volume = 252, release = 253, jump = 254, hold = 255, _ };

    fn command(self: *const ArpeggioTable, pos: u8) Command {
        return @fromBackingInt(self.commands[pos]);
    }
};

pub const VolumeSlide = union(enum) { up: u8, down: u8 };

pub const Vibrato = struct { speed: u8 = 0, depth: u8 = 0 };

pub const CountedSlide = struct { up: u8 = 0, down: u8 = 0 };

pub const Waveforms = struct { carrier: ?u8 = null, modulator: ?u8 = null };

pub const ChipDepth = struct { tremolo: bool, vibrato: bool };

pub const Effect = union(enum) {
    none,
    arpeggio: [2]u8,
    slide_up: u8,
    slide_down: u8,
    counted_slide: CountedSlide,
    tone_portamento: u8,
    vibrato: Vibrato,
    portamento_volume_slide: VolumeSlide,
    vibrato_volume_slide: VolumeSlide,
    volume_slide: VolumeSlide,
    fast_volume_slide: VolumeSlide,
    release,
    retrigger: u8,
    carrier_volume: u8,
    modulator_volume: u8,
    volume: u8,
    output_volume: u8,
    position_jump: u8,
    pattern_break: u8,
    speed: u8,
    tempo: u8,
    stop,
    tremolo_depth: bool,
    vibrato_depth: bool,
    chip_depth: ChipDepth,
    waveform: Waveforms,
    fine_volume_up: u8,
    fine_volume_down: u8,
    fine_slide_up: u8,
    fine_slide_down: u8,
    pattern_delay: u8,
};

pub const Cell = struct {
    note: u8 = 0,
    instrument: u8 = 0,
    effect: Effect = .none,
};

pub const Volume = enum { standard, faust };

pub const Config = struct {
    rows: u16 = rows_per_pattern,
    notes: NoteTable = note_fnum,
    volume: Volume = .standard,
    silence_before_note: bool = true,
    default_instruments: bool = false,
};

pub fn Tracks(comptime Stored: type, comptime rows: u16) type {
    return struct {
        const Self = @This();

        cells: []Stored = &.{},
        assigned: [pattern_capacity][channel_count]?u16 = @splat(@splat(null)),

        pub fn sequential(channels: u8) Self {
            var tracks: Self = .{};
            for (&tracks.assigned, 0..) |*pattern, p| {
                for (pattern[0..channels], 0..) |*slot, voice| slot.* = @intCast(p * channels + voice);
            }
            return tracks;
        }

        pub fn allocate(gpa: std.mem.Allocator, patterns: u16, channels: u8) error{OutOfMemory}!Self {
            var tracks: Self = .sequential(channels);
            tracks.cells = try gpa.alloc(Stored, @as(usize, @min(patterns, pattern_capacity)) * channels * rows);
            @memset(tracks.cells, .{});
            return tracks;
        }

        pub fn of(self: *const Self, pattern: u8, voice: usize) ?u16 {
            return if (pattern < pattern_capacity) self.assigned[pattern][voice] else null;
        }

        pub fn at(self: *const Self, number: u16, row: u16) Stored {
            const index = @as(usize, number) * rows + row;
            return if (index < self.cells.len) self.cells[index] else .{};
        }

        pub fn cellAt(self: *const Self, pattern: u8, voice: usize, row: u16) ?Stored {
            return self.at(self.of(pattern, voice) orelse return null, row);
        }

        pub fn track(self: *const Self, pattern: u8, voice: usize) []Stored {
            return self.cells[@as(usize, self.of(pattern, voice).?) * rows ..][0..rows];
        }

        pub fn deinit(self: *Self, gpa: std.mem.Allocator) void {
            gpa.free(self.cells);
        }
    };
}

pub const Order = struct {
    entries: [order_capacity]u8 = @splat(0),
    len: u16,
    restart: u8 = 0,

    pub const Resolved = struct { index: u8, wrapped: bool };

    pub fn init(stored: []const u8, len: u16, restart: u8) Order {
        if (len > stored.len or len > order_capacity) return .{ .len = 0 };
        var order: Order = .{ .len = len, .restart = restart };
        @memcpy(order.entries[0..len], stored[0..len]);
        return order;
    }

    pub fn follow(self: *const Order, start: u8) ?Resolved {
        var index = start;
        var wrapped = false;
        for (0..self.len) |_| {
            if (index >= self.len) return null;
            const entry = self.entries[index];
            if (entry < jump_marker) return .{ .index = index, .wrapped = wrapped };
            const target = entry - jump_marker;
            wrapped = wrapped or target <= index;
            index = target;
        }
        return null;
    }

    pub fn visiblePatterns(self: *const Order, stored: u16, limit: u8) u8 {
        var count: u8 = @intCast(@min(stored, limit));
        for (self.entries[0..self.len]) |entry| {
            if (entry < limit) count = @max(count, entry + 1);
        }
        return count;
    }

    pub fn viewEntry(self: *const Order, index: u16) view.OrderEntry {
        if (index >= self.len) return .{ .kind = .end };
        const entry = self.entries[index];
        if (entry >= jump_marker) return .{ .kind = .jump, .jump_to = entry - jump_marker };
        return .{ .kind = .pattern, .pattern = entry };
    }
};

pub const Clock = union(enum) {
    hertz,
    bpm,
    fixed: u16,

    fn period(self: Clock, tempo: u16) [2]u32 {
        return switch (self) {
            .hertz => timer(tempo),
            .fixed => |rate| timer(rate),
            .bpm => .{ 5, @as(u32, tempo) * 2 },
        };
    }

    fn timer(rate: u16) [2]u32 {
        return if (rate == 0) .{ 5, 91 } else .{ 1, rate };
    }
};

const Pitch = struct {
    fnum: u16 = 0,
    octave: u8 = 0,

    fn ofNote(note: u16, notes: *const NoteTable) Pitch {
        return target(@intCast(std.math.clamp(note, 1, max_note)), notes);
    }

    fn target(note: u8, notes: *const NoteTable) Pitch {
        const index = note - 1;
        return .{ .fnum = notes[index % 12], .octave = index / 12 };
    }

    fn height(self: Pitch) u32 {
        return self.fnum + (@as(u32, self.octave) << 10);
    }

    fn block(self: Pitch) u8 {
        return @as(u8, @truncate(self.fnum >> 8 & 3)) + (self.octave << 2);
    }

    fn up(self: *Pitch, amount: u8) void {
        self.fnum +%= amount;
        if (self.fnum < max_fnum) return;
        if (self.octave < max_octave) {
            self.octave += 1;
            self.fnum >>= 1;
        } else self.fnum = max_fnum;
    }

    fn down(self: *Pitch, amount: u8) void {
        self.fnum -%= amount;
        if (self.fnum > min_fnum) return;
        if (self.octave > 0) {
            self.octave -= 1;
            self.fnum <<= 1;
        } else self.fnum = min_fnum;
    }
};

const Channel = struct {
    instrument: u8 = 0,
    note: u8 = 0,
    pitch: Pitch = .{},
    target: Pitch = .{},
    carrier_volume: u8 = 0,
    modulator_volume: u8 = 0,
    keyed: bool = false,
    effect: Effect = .none,
    portamento: u8 = 0,
    vibrato: Vibrato = .{},
    trigger: u8 = 0,
    arpeggio_pos: u8 = 0,
    arpeggio_wait: u8 = 0,

    fn glide(self: *Channel) void {
        if (self.pitch.height() < self.target.height()) {
            self.pitch.up(self.portamento);
            if (self.pitch.height() > self.target.height()) self.pitch = self.target;
        }
        if (self.pitch.height() > self.target.height()) {
            self.pitch.down(self.portamento);
            if (self.pitch.height() < self.target.height()) self.pitch = self.target;
        }
    }

    fn setVolumes(self: *Channel, level: u8) void {
        self.carrier_volume = level;
        self.modulator_volume = level;
    }

    fn raiseVolume(self: *Channel, amount: u8, both: bool) void {
        self.carrier_volume = @min(self.carrier_volume +| amount, max_level);
        if (both) self.modulator_volume = @min(self.modulator_volume +| amount, max_level);
    }

    fn lowerVolume(self: *Channel, amount: u8, both: bool) void {
        self.carrier_volume -|= amount;
        if (both) self.modulator_volume -|= amount;
    }

    fn slideVolume(self: *Channel, slide: VolumeSlide) void {
        switch (slide) {
            .up => |amount| self.raiseVolume(amount, true),
            .down => |amount| self.lowerVolume(amount, true),
        }
    }
};

const Position = struct { order: u16 = 0, row: u16 = 0, pattern: u8 = 0 };

const Flow = struct { jumped: bool = false, delay: u8 = 0 };

pub const Options = struct {
    sample_rate: u32,
    clock: Clock,
    tempo: u16 = 0,
    speed: u8 = default_speed,
    active: ChannelSet = .full,
};

pub fn Player(comptime Song: type) type {
    return struct {
        const Self = @This();
        const config: Config = if (@hasDecl(Song, "config")) Song.config else .{};
        const has_table = @hasDecl(Song, "arpeggioTable");

        song: Song,
        order: Order,
        start_order: u8,
        active: ChannelSet,
        clock: Clock,
        initial_tempo: u16,
        initial_speed: u8,
        sample_rate: u32,
        tempo: u16,
        speed: u8,
        frac: u32 = 0,
        channels: [channel_count]Channel = @splat(.{}),
        delay: u8 = 0,
        order_index: u16 = 0,
        row: u16 = 0,
        depth: u8 = 0,
        song_end: bool = false,
        shown: Position = .{},
        last_instrument: u8 = 0,

        pub fn init(song: Song, order: Order, options: Options) ?Self {
            if (options.clock == .bpm and options.tempo == 0) return null;
            const start = order.follow(0) orelse return null;
            var self: Self = .{
                .song = song,
                .order = order,
                .start_order = start.index,
                .active = options.active,
                .clock = options.clock,
                .initial_tempo = options.tempo,
                .initial_speed = options.speed,
                .sample_rate = options.sample_rate,
                .tempo = options.tempo,
                .speed = options.speed,
            };
            self.resetChannels();
            return self;
        }

        fn advance(self: *Self, ticks: u16) u64 {
            const num, const den = self.clock.period(self.tempo);
            return fmt.rescale(num * ticks, den, self.sample_rate, &self.frac);
        }

        fn setTempo(self: *Self, tempo: u16) void {
            if (self.clock == .bpm and tempo == 0) return;
            const old = self.clock.period(self.tempo)[1];
            self.tempo = tempo;
            self.frac = @intCast(@as(u64, self.frac) * self.clock.period(tempo)[1] / old);
        }

        fn resetChannels(self: *Self) void {
            self.channels = @splat(.{});
            if (!config.default_instruments) return;
            for (&self.channels, 0..) |*ch, voice| {
                ch.instrument = @intCast(voice);
                const p = self.song.instrument(ch.instrument).patch;
                ch.carrier_volume = p.carrier.volume();
                ch.modulator_volume = p.modulator.volume();
            }
        }

        fn patch(self: *const Self, voice: u8) Patch {
            return self.song.instrument(self.channels[voice].instrument).patch;
        }

        fn attenuation(volume: u8, level: u8) u8 {
            const quiet = max_level - (volume & max_level);
            return switch (config.volume) {
                .standard => quiet,
                .faust => (quiet + (level & max_level)) >> 1,
            } + (level & ksl_mask);
        }

        fn setVolume(self: *Self, chip: fmt.Chip, voice: u8) void {
            const ch = &self.channels[voice];
            const p = self.patch(voice);
            const op = fm.operator_offsets[voice];
            chip.writeReg(0x40 + op, attenuation(ch.modulator_volume, p.modulator.level));
            chip.writeReg(0x43 + op, attenuation(ch.carrier_volume, p.carrier.level));
        }

        fn setFreq(self: *Self, chip: fmt.Chip, voice: u8) void {
            const ch = &self.channels[voice];
            chip.writeReg(0xa0 + @as(u16, voice), @truncate(ch.pitch.fnum));
            chip.writeReg(0xb0 + @as(u16, voice), ch.pitch.block() | if (ch.keyed) key_on else 0);
        }

        fn release(self: *Self, chip: fmt.Chip, voice: u8) void {
            self.channels[voice].keyed = false;
            self.setFreq(chip, voice);
        }

        fn setPitch(self: *Self, voice: u8, note: u16) void {
            const ch = &self.channels[voice];
            ch.pitch = .ofNote(note, &config.notes);
            ch.pitch.fnum +%= @bitCast(@as(i16, self.song.instrument(ch.instrument).slide));
        }

        fn setDepth(self: *Self, chip: fmt.Chip, bit: u8, on: bool) void {
            if (on) self.depth |= bit else self.depth &= ~bit;
            chip.writeReg(0xbd, self.depth);
        }

        fn playNote(self: *Self, chip: fmt.Chip, voice: u8) void {
            const ch = &self.channels[voice];
            const p = self.patch(voice);
            const op = fm.operator_offsets[voice];
            if (config.silence_before_note) chip.writeReg(0xb0 + @as(u16, voice), 0);
            inline for (.{ .{ 0x20, "character" }, .{ 0x60, "attack_decay" }, .{ 0x80, "sustain_release" }, .{ 0xe0, "wave" } }) |reg| {
                chip.writeReg(reg[0] + op, @field(p.modulator, reg[1]));
                chip.writeReg(reg[0] + 3 + op, @field(p.carrier, reg[1]));
            }
            chip.writeReg(0xc0 + @as(u16, voice), p.connection);
            chip.writeReg(0xbd, 0);
            ch.keyed = true;
            self.setFreq(chip, voice);
            if (config.volume == .faust) ch.setVolumes(max_level);
            self.setVolume(chip, voice);
            self.last_instrument = ch.instrument +% 1;
        }

        fn glide(self: *Self, chip: fmt.Chip, voice: u8) void {
            self.channels[voice].glide();
            self.setFreq(chip, voice);
        }

        fn vibrato(self: *Self, chip: fmt.Chip, voice: u8) void {
            const ch = &self.channels[voice];
            const v = ch.vibrato;
            if (v.speed == 0 or v.depth == 0) return;
            const divisor: u8 = 16 - @as(u8, @min(v.depth, max_vibrato_depth));
            for (0..v.speed) |_| {
                ch.trigger = (ch.trigger + 1) % vibrato_cycle;
                switch (ch.trigger) {
                    0...15 => ch.pitch.up(vibrato_table[ch.trigger + 16] / divisor),
                    16...47 => ch.pitch.down(vibrato_table[ch.trigger - 16] / divisor),
                    else => ch.pitch.up(vibrato_table[ch.trigger - 48] / divisor),
                }
            }
            self.setFreq(chip, voice);
        }

        fn slideVolume(self: *Self, chip: fmt.Chip, voice: u8, slide: VolumeSlide) void {
            if (self.delay % volume_slide_period != 0) return;
            self.channels[voice].slideVolume(slide);
            self.setVolume(chip, voice);
        }

        fn arpeggioStep(self: *Self, chip: fmt.Chip, voice: u8, table: *const ArpeggioTable) void {
            const ch = &self.channels[voice];
            const ins = self.song.instrument(ch.instrument);
            if (ins.arpeggio_start == 0) return;
            if (ch.arpeggio_wait != 0) {
                ch.arpeggio_wait -= 1;
                return;
            }
            const action = table.command(ch.arpeggio_pos);
            switch (action) {
                .hold => return,
                .none => {},
                .set_volume => {
                    ch.setVolumes(@min(table.values[ch.arpeggio_pos], max_level));
                    self.setVolume(chip, voice);
                },
                .release => self.release(chip, voice),
                .jump => ch.arpeggio_pos = table.values[ch.arpeggio_pos],
                _ => {
                    const op = fm.operator_offsets[voice];
                    const waves = @backingInt(action);
                    if (waves / 10 != 0) chip.writeReg(0xe3 + op, waves / 10 - 1);
                    if (waves % 10 != 0) chip.writeReg(0xe0 + op, waves % 10 - 1);
                    if (waves < 10) chip.writeReg(0xe0 + op, waves - 1);
                },
            }
            const value = table.values[ch.arpeggio_pos];
            const command = table.command(ch.arpeggio_pos);
            if (command == .set_volume) {
                self.setPitch(voice, ch.note);
            } else if (value <= max_note) {
                self.setPitch(voice, @as(u16, ch.note) + value);
            } else if (value >= 100) {
                self.setPitch(voice, value - 100);
            }
            self.setFreq(chip, voice);
            if (command != .hold) ch.arpeggio_pos +%= 1;
            ch.arpeggio_wait = ins.arpeggio_speed -% 1;
        }

        fn tick(self: *Self, chip: fmt.Chip, voice: u8) void {
            if (has_table) {
                if (self.song.arpeggioTable()) |table| self.arpeggioStep(chip, voice, table);
            }
            const ch = &self.channels[voice];
            switch (ch.effect) {
                .arpeggio => |offsets| {
                    ch.trigger = if (ch.trigger < arpeggio_steps - 1) ch.trigger + 1 else 0;
                    self.setPitch(voice, @as(u16, ch.note) + if (ch.trigger == 0) 0 else offsets[ch.trigger - 1]);
                    self.setFreq(chip, voice);
                },
                .slide_up => |amount| {
                    ch.pitch.up(amount);
                    self.setFreq(chip, voice);
                },
                .slide_down => |amount| {
                    ch.pitch.down(amount);
                    self.setFreq(chip, voice);
                },
                .counted_slide => |*steps| {
                    if (steps.up != 0) {
                        ch.pitch.up(1);
                        steps.up -= 1;
                    }
                    if (steps.down != 0) {
                        ch.pitch.down(1);
                        steps.down -= 1;
                    }
                    self.setFreq(chip, voice);
                },
                .tone_portamento => self.glide(chip, voice),
                .vibrato => self.vibrato(chip, voice),
                .portamento_volume_slide => |slide| {
                    self.glide(chip, voice);
                    self.slideVolume(chip, voice, slide);
                },
                .vibrato_volume_slide => |slide| {
                    self.vibrato(chip, voice);
                    self.slideVolume(chip, voice, slide);
                },
                .volume_slide => |slide| self.slideVolume(chip, voice, slide),
                .fast_volume_slide => |slide| {
                    ch.slideVolume(slide);
                    self.setVolume(chip, voice);
                },
                .retrigger => |interval| if (self.delay % (@as(u16, interval) + 1) == 0) self.playNote(chip, voice),
                else => {},
            }
        }

        fn playCell(self: *Self, chip: fmt.Chip, voice: u8, cell: Cell) void {
            const ch = &self.channels[voice];
            if (cell.instrument != 0) {
                ch.instrument = cell.instrument - 1;
                if (config.volume == .standard) {
                    const p = self.patch(voice);
                    ch.carrier_volume = p.carrier.volume();
                    ch.modulator_volume = p.modulator.volume();
                    self.setVolume(chip, voice);
                }
            }
            const strike = cell.note != 0 and cell.effect != .tone_portamento;
            if (strike) {
                ch.note = cell.note;
                if (cell.note == key_off) self.release(chip, voice) else self.setPitch(voice, cell.note);
                ch.target = ch.pitch;
                ch.arpeggio_pos = self.song.instrument(ch.instrument).arpeggio_start;
                ch.arpeggio_wait = 0;
            }
            ch.effect = cell.effect;
            if (strike and cell.note != key_off) self.playNote(chip, voice);
            switch (cell.effect) {
                .tone_portamento => |speed| {
                    if (cell.note != 0) ch.target = if (cell.note == key_off) ch.pitch else .target(cell.note, &config.notes);
                    if (speed != 0) ch.portamento = speed;
                },
                .vibrato => |v| if (v.speed != 0 or v.depth != 0) {
                    ch.vibrato = v;
                },
                .release => self.release(chip, voice),
                .carrier_volume => |level| {
                    ch.carrier_volume = @min(level, max_level);
                    self.setVolume(chip, voice);
                },
                .modulator_volume => |level| {
                    ch.modulator_volume = @min(level, max_level);
                    self.setVolume(chip, voice);
                },
                .volume => |level| {
                    ch.setVolumes(@min(level, max_level));
                    self.setVolume(chip, voice);
                },
                .output_volume => |level| {
                    ch.carrier_volume = @min(level, max_level);
                    if (self.patch(voice).additive()) ch.modulator_volume = ch.carrier_volume;
                    self.setVolume(chip, voice);
                },
                .tremolo_depth => |on| self.setDepth(chip, tremolo_bit, on),
                .vibrato_depth => |on| self.setDepth(chip, vibrato_bit, on),
                .chip_depth => |depth| {
                    self.depth = (if (depth.tremolo) tremolo_bit else 0) | (if (depth.vibrato) vibrato_bit else 0);
                    chip.writeReg(0xbd, self.depth);
                },
                .waveform => |waves| {
                    const op = fm.operator_offsets[voice];
                    if (waves.carrier) |wave| chip.writeReg(0xe3 + op, wave);
                    if (waves.modulator) |wave| chip.writeReg(0xe0 + op, wave);
                },
                .fine_volume_up => |amount| {
                    ch.raiseVolume(amount, self.patch(voice).additive());
                    self.setVolume(chip, voice);
                },
                .fine_volume_down => |amount| {
                    ch.lowerVolume(amount, self.patch(voice).additive());
                    self.setVolume(chip, voice);
                },
                .fine_slide_up => |amount| {
                    ch.pitch.up(amount);
                    self.setFreq(chip, voice);
                },
                .fine_slide_down => |amount| {
                    ch.pitch.down(amount);
                    self.setFreq(chip, voice);
                },
                else => {},
            }
        }

        fn applyFlow(self: *Self, effect: Effect, flow: *Flow) void {
            switch (effect) {
                .position_jump => |target| {
                    flow.jumped = true;
                    self.row = 0;
                    if (target <= self.order_index) self.song_end = true;
                    self.order_index = target;
                },
                .pattern_break => |row| if (!flow.jumped) {
                    flow.jumped = true;
                    self.row = if (row < config.rows) row else 0;
                    self.order_index += 1;
                },
                .speed => |value| self.speed = value,
                .tempo => |value| self.setTempo(value),
                .stop => {
                    self.speed = 0;
                    self.song_end = true;
                },
                .pattern_delay => |rows| flow.delay = rows *% self.speed,
                else => {},
            }
        }

        fn resolveOrder(self: *Self) void {
            if (self.order_index >= self.order.len) {
                self.song_end = true;
                self.order_index = self.order.restart;
            }
            if (self.order.follow(@intCast(self.order_index))) |resolved| {
                self.order_index = resolved.index;
                if (resolved.wrapped) self.song_end = true;
            } else {
                self.song_end = true;
                self.order_index = self.start_order;
            }
        }

        fn playRow(self: *Self, chip: ?fmt.Chip) void {
            self.resolveOrder();
            const pattern = self.order.entries[self.order_index];
            const row = self.row;
            self.shown = .{ .order = self.order_index, .row = row, .pattern = pattern };
            var flow: Flow = .{};
            for (0..channel_count) |voice| {
                if (!self.active.isSet(voice)) continue;
                const cell = self.song.cell(pattern, @intCast(voice), row) orelse continue;
                if (chip) |out| self.playCell(out, @intCast(voice), cell);
                self.applyFlow(cell.effect, &flow);
            }
            self.delay = self.speed -% 1 +% flow.delay;
            if (!flow.jumped) {
                self.row += 1;
                if (self.row >= config.rows) {
                    self.row = 0;
                    self.order_index += 1;
                }
            }
            self.resolveOrder();
        }

        fn update(self: *Self, chip: fmt.Chip) void {
            for (0..channel_count) |voice| self.tick(chip, @intCast(voice));
            if (self.delay != 0) {
                self.delay -= 1;
                return;
            }
            self.playRow(chip);
        }

        fn measure(self: *const Self) u64 {
            var probe = self.*;
            var frames: u64 = 0;
            const max_rows = @as(usize, self.order.len) * config.rows;
            for (0..max_rows) |_| {
                probe.playRow(null);
                const ticks = if (probe.speed == 0) 1 else @as(u16, probe.delay) + 1;
                frames += probe.advance(ticks);
                if (probe.speed == 0 or probe.song_end) return frames;
            }
            return 0;
        }

        fn rewind(self: *Self, chip: fmt.Chip) void {
            for (0..channel_count) |voice| chip.writeReg(0xb0 + @as(u16, @intCast(voice)), 0);
            chip.writeReg(0xbd, 0);
            self.resetChannels();
            self.speed = self.initial_speed;
            self.delay = 0;
            self.order_index = 0;
            self.row = 0;
            self.depth = 0;
            self.song_end = false;
            self.setTempo(self.initial_tempo);
        }

        pub fn step(self: *Self, chip: fmt.Chip) fmt.StepResult {
            if (self.speed == 0) self.rewind(chip);
            self.update(chip);
            const done = self.speed == 0 or (self.song_end and self.delay == 0);
            if (done) self.song_end = false;
            return .{ .frames = self.advance(1), .done = done };
        }

        pub fn playhead(self: *const Self) view.Playhead {
            var head: view.Playhead = .{
                .order = self.shown.order,
                .row = self.shown.row,
                .pattern = self.shown.pattern,
                .speed = self.speed,
                .last_instrument = self.last_instrument,
                .flags = .{ .has_order = true, .has_row = true, .has_pattern = true, .has_speed = true },
            };
            switch (self.clock) {
                .hertz => {
                    head.tempo = self.tempo;
                    head.flags.has_tempo = true;
                },
                .fixed => |rate| {
                    head.tempo = rate;
                    head.flags.has_tempo = true;
                },
                .bpm => {
                    head.bpm = self.tempo;
                    head.flags.has_bpm = true;
                },
            }
            return head;
        }

        pub fn channelState(self: *const Self) view.ChannelStateBank {
            var bank: view.ChannelStateBank = .{ .channels = channel_count };
            for (&self.channels, bank.slots[0..channel_count]) |*ch, *slot| slot.* = .{
                .instrument = @as(u16, ch.instrument) + 1,
                .note_code = ch.note,
                .keyed = ch.keyed,
                .vol_mod = ch.modulator_volume,
                .vol_car = ch.carrier_volume,
            };
            return bank;
        }
    };
}

pub const Layout = struct {
    format_name: []const u8,
    instrument_count: u16,
    name_len: usize = 0,
    title_len: usize = 0,
    author_len: usize = 0,
    max_patterns: u8 = pattern_capacity,
    has_restart: bool = false,
    columns: []const view.ColumnId = &.{ .note, .instrument, .effect },
    width: u16 = 10,
    inst_digits: view.DigitStyle = .decimal,
    lexicon: ?*const fn (u8, u16) view.EffectDesc = null,
};

pub fn Source(comptime Song: type, comptime layout: Layout) type {
    return struct {
        const Self = @This();
        const config = Player(Song).config;

        player: Player(Song),
        duration: u64,
        label: []const u8 = layout.format_name,
        channels: u8 = channel_count,
        patterns: u16,
        instruments: u16 = layout.instrument_count,
        title: cp437.Text(layout.title_len) = .{},
        author: cp437.Text(layout.author_len) = .{},
        names: [layout.instrument_count]cp437.Text(layout.name_len) = @splat(.{}),
        rate_text: []const u8 = "",

        pub fn create(gpa: std.mem.Allocator, song: Song, order: Order, patterns: u16, options: Options) error{OutOfMemory}!?*Self {
            const player = Player(Song).init(song, order, options) orelse return null;
            const self = try gpa.create(Self);
            self.* = .{
                .player = player,
                .duration = player.measure(),
                .patterns = order.visiblePatterns(patterns, layout.max_patterns),
            };
            return self;
        }

        pub fn start(self: *Self, chip: fmt.Chip) fmt.MusicSource {
            fm.enableWaveSelect(chip);
            chip.flush();
            return .init(self, visualizer_name);
        }

        pub fn deinit(self: *Self, gpa: std.mem.Allocator) void {
            self.player.song.tracks.deinit(gpa);
            gpa.destroy(self);
        }

        pub fn step(self: *Self, chip: fmt.Chip) fmt.StepResult {
            return self.player.step(chip);
        }

        pub fn durationFrames(self: *const Self) u64 {
            return self.duration;
        }

        pub fn info(self: *const Self) fmt.TrackInfo {
            const title = self.title.slice();
            const author = self.author.slice();
            return .{
                .title = if (title.len != 0) title else null,
                .title_embedded = title.len != 0,
                .artist = if (author.len != 0) author else null,
                .format_name = self.label,
                .system = "OPL2",
                .loop = true,
            };
        }

        pub fn playhead(self: *const Self) view.Playhead {
            var head = self.player.playhead();
            if (self.rate_text.len != 0) head.flags.has_tempo = false;
            return head;
        }

        pub fn channelState(self: *const Self) view.ChannelStateBank {
            var bank = self.player.channelState();
            bank.channels = self.channels;
            return bank;
        }

        pub fn patternView(self: *Self) view.PatternView {
            var pattern = view.PatternView.init(self, .{
                .grid = .shared_pattern,
                .occupancy = .independent,
                .columns = layout.columns,
                .effect_style = .letter_param,
                .inst_digits = layout.inst_digits,
                .cell_template = .{ .width = layout.width },
                .channels = self.channels,
                .rows_per_pattern = config.rows,
                .num_patterns = self.patterns,
                .rate_text = self.rate_text,
                .fnum_notes = &config.notes,
            });
            if (layout.lexicon == null) pattern.effectLexicon = null;
            return pattern;
        }

        pub fn cellAt(self: *const Self, pattern: u16, row: u16, chan: u16) view.Cell {
            if (pattern >= layout.max_patterns or row >= config.rows or chan >= self.channels) return .{};
            const cell = self.player.song.tracks.cellAt(@intCast(pattern), chan, row) orelse return .{};
            return cell.display();
        }

        pub fn effectLexicon(_: *const Self, cmd: u8, param: u16) view.EffectDesc {
            const describe = layout.lexicon orelse return .{};
            return describe(cmd, param);
        }

        pub fn orderView(self: *Self) view.OrderView {
            const order = &self.player.order;
            return .init(self, .{
                .len = order.len,
                .kind = .shared_index,
                .restart = if (layout.has_restart) order.restart else null,
            });
        }

        pub fn orderEntry(self: *const Self, index: u16) view.OrderEntry {
            return self.player.order.viewEntry(index);
        }

        pub fn instrumentBank(self: *Self) view.InstrumentBank {
            return .init(self, .{ .count = self.instruments + 1 });
        }

        pub fn instrumentAt(self: *const Self, index: u16) view.InstrumentInfo {
            if (index == 0 or index > self.instruments) return .{};
            const patch = self.player.song.instrument(@intCast(index - 1)).patch;
            const name = self.names[index - 1].slice();
            if (name.len == 0 and patch.silent()) return .{};
            return .{ .name = name, .patch = .{ .opl_2op = patch.opl() } };
        }
    };
}

// --- tests -------------------------------------------------------------------

test "the pattern view includes unstored patterns but skips jump targets and padding" {
    const order: Order = .init(&.{ 0, 3, 0x88, 12 }, 3, 0);
    try std.testing.expectEqual(4, order.visiblePatterns(2, pattern_capacity));
    try std.testing.expectEqual(6, order.visiblePatterns(6, pattern_capacity));
    try std.testing.expectEqual(2, order.visiblePatterns(2, 3));
}

test "order jumps resolve to a pattern and flag a backward jump" {
    var order: Order = .{ .len = 4 };
    order.entries[0..4].* = .{ 0x82, 5, 0x81, 0x83 };
    try std.testing.expectEqual(Order.Resolved{ .index = 1, .wrapped = true }, order.follow(0).?);
    try std.testing.expectEqual(Order.Resolved{ .index = 1, .wrapped = false }, order.follow(1).?);
    try std.testing.expectEqual(@as(?Order.Resolved, null), order.follow(3));
    try std.testing.expectEqual(view.OrderEntry{ .kind = .jump, .jump_to = 2 }, order.viewEntry(0));
    try std.testing.expectEqual(view.OrderEntry{ .kind = .end }, order.viewEntry(4));
}

test "order jumps stay within the declared list, including at startup" {
    const empty: Order = .init(&.{ 0xfe, 0 }, 0, 0);
    try std.testing.expect(empty.follow(0) == null);
    const padded: Order = .init(&.{ 0x81, 0x82, 5 }, 2, 0);
    try std.testing.expect(padded.follow(0) == null);
    try std.testing.expect(padded.follow(2) == null);
    const missing: Order = .init(&.{0}, 2, 0);
    try std.testing.expect(missing.follow(0) == null);
    const bytes: [order_capacity + 1]u8 = @splat(0);
    const oversized: Order = .init(&bytes, bytes.len, 0);
    try std.testing.expect(oversized.follow(0) == null);

    const TestPlayer = Player(struct {});
    const options: Options = .{ .sample_rate = 44100, .clock = .hertz };
    try std.testing.expect(TestPlayer.init(.{}, empty, options) == null);
    const bad_jump: Order = .init(&.{ 0, 0x82, 3 }, 2, 0);
    var player = TestPlayer.init(.{}, bad_jump, options).?;
    player.order_index = 1;
    player.resolveOrder();
    try std.testing.expect(player.song_end);
    try std.testing.expectEqual(0, player.order_index);
}

test "pitch slides fold into the neighbouring octave and stop at the range ends" {
    var pitch: Pitch = .ofNote(12, &note_fnum);
    try std.testing.expectEqual(Pitch{ .fnum = 647, .octave = 0 }, pitch);
    pitch.up(40);
    try std.testing.expectEqual(Pitch{ .fnum = 343, .octave = 1 }, pitch);
    pitch.down(1);
    try std.testing.expectEqual(Pitch{ .fnum = 684, .octave = 0 }, pitch);
    pitch = .ofNote(200, &note_fnum);
    try std.testing.expectEqual(Pitch{ .fnum = 647, .octave = 7 }, pitch);
    pitch.up(100);
    try std.testing.expectEqual(Pitch{ .fnum = 686, .octave = 7 }, pitch);
    pitch = .ofNote(0, &note_fnum);
    pitch.down(5);
    try std.testing.expectEqual(Pitch{ .fnum = 342, .octave = 0 }, pitch);
    try std.testing.expectEqual(Pitch{ .fnum = 340, .octave = 10 }, Pitch.target(121, &note_fnum));
}

test "sequential tracks leave channels past the song's width unassigned" {
    const Narrow = Tracks(Cell, 2);
    var tracks: Narrow = try .allocate(std.testing.allocator, 3, 4);
    defer tracks.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 3 * 4 * 2), tracks.cells.len);
    try std.testing.expectEqual(@as(?u16, 9), tracks.of(2, 1));
    try std.testing.expectEqual(@as(?u16, null), tracks.of(2, 4));
    tracks.track(2, 1)[1] = .{ .note = 5 };
    try std.testing.expectEqual(@as(u8, 5), tracks.cellAt(2, 1, 1).?.note);
    try std.testing.expectEqual(Cell{}, tracks.cellAt(100, 0, 0).?);
}

test "fixed clocks report their rate and ignore tempo changes" {
    const default_timer: Clock = .{ .fixed = 0 };
    const dfm_timer: Clock = .{ .fixed = 125 };
    const beats: Clock = .bpm;
    try std.testing.expectEqual([2]u32{ 5, 91 }, default_timer.period(200));
    try std.testing.expectEqual([2]u32{ 1, 125 }, dfm_timer.period(0));
    try std.testing.expectEqual([2]u32{ 5, 250 }, beats.period(125));
}

test "zero BPM cannot start playback or replace a running tempo" {
    const TestPlayer = Player(struct {});
    const order: Order = .init(&.{0}, 1, 0);
    const options: Options = .{ .sample_rate = 44100, .clock = .bpm };
    try std.testing.expect(TestPlayer.init(.{}, order, options) == null);
    var player = TestPlayer.init(.{}, order, .{ .sample_rate = 44100, .clock = .bpm, .tempo = 125 }).?;
    player.setTempo(0);
    try std.testing.expectEqual(125, player.playhead().bpm);
    try std.testing.expectEqual(882, player.advance(1));
    player.setTempo(100);
    try std.testing.expectEqual(1102, player.advance(1));
}
