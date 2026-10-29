//
// Copyright (c) 2026 Bitdancer (github.com/RealBitdancer).
// SPDX-License-Identifier: MIT
//

const std = @import("std");
const fmt = @import("../format.zig");
const fm = @import("../fm.zig");
const view = @import("../view.zig");

pub const format_name = "PIS";
pub const invalid_file = fmt.invalidFile(error.InvalidPis, "Beni Tracker");
pub const extensions = &.{".pis"};
pub const visualizer_name = "tracker";
pub const view_caps = view.ViewCaps.forSource(Source);
pub const format = fmt.Format.init(@This());

const channels = 9;
const rows = 64;
const max_columns = 204;
const max_instruments = 31;
const frequencies = fm.fnum_notes_343;
const footer = "B.J.";
const Version = enum { v13, v18 };

const Command = enum(u4) {
    arpeggio = 0,
    slide_up = 1,
    slide_down = 2,
    portamento = 3,
    jump = 0xb,
    volume = 0xc,
    pattern_break = 0xd,
    extended = 0xe,
    speed = 0xf,
    _,
};

const Cell = packed struct(u24) {
    param: u8 = 0,
    command: Command = .arpeggio,
    instrument: u5 = 0,
    octave: u3 = 0,
    note: u4 = 12,

    fn pitched(self: Cell) bool {
        return self.note < frequencies.len;
    }

    fn arpeggio(self: Cell) bool {
        return self.command == .arpeggio and self.param != 0;
    }

    fn effect(self: Cell) view.Effect {
        return .{ .cmd = @backingInt(self.command), .param = self.param };
    }
};

const Instrument = extern struct {
    character: [2]u8,
    levels: [2]u8,
    attack_decay: [2]u8,
    sustain_release: [2]u8,
    waveform: [2]u8,
    connection: u8,

    fn program(self: Instrument, chip: fmt.Chip, channel: u8) void {
        const offset = fm.operator_offsets[channel];
        const pairs = [_][2]u8{ self.character, self.levels, self.attack_decay, self.sustain_release, self.waveform };
        for ([_]u16{ 0x20, 0x40, 0x60, 0x80, 0xe0 }, pairs) |reg, pair| {
            chip.writeReg(reg + offset, pair[0]);
            chip.writeReg(reg + offset + 3, pair[1]);
        }
        chip.writeReg(0xc0 + channel, self.connection);
    }

    fn patch(self: Instrument) view.OplPatch {
        var result = view.OplPatch{ .feedback = @truncate(self.connection >> 1), .additive = self.connection & 1 != 0 };
        for (0..2) |op| {
            result.ops[op] = fmt.operatorParams(
                self.character[op],
                self.levels[op],
                self.attack_decay[op],
                self.sustain_release[op],
                self.waveform[op],
            );
        }
        return result;
    }
};

const Song = struct {
    version: Version,
    order_count: u8,
    orders: [255][channels]u8 = undefined,
    columns: [max_columns][rows]Cell = undefined,
    instruments: [max_instruments + 1]?Instrument = @splat(null),
    bank_size: u8 = 0,

    fn read(self: *Song, data: []const u8, column_count: u8, instrument_count: u8) !void {
        var r: std.Io.Reader = .fixed(data);
        const columns = try r.take(column_count);
        const instruments = try r.take(instrument_count);
        var present: [max_columns]bool = @splat(false);
        for (columns) |id| {
            if (id >= max_columns or present[id]) return error.InvalidPis;
            present[id] = true;
        }
        var mapped: [max_instruments + 1]bool = @splat(false);
        for (instruments) |id| {
            if (id == 0 or id > max_instruments or mapped[id]) return error.InvalidPis;
            mapped[id] = true;
            self.bank_size = @max(self.bank_size, id + 1);
        }
        for (self.orders[0..self.order_count]) |*order| {
            order.* = (try r.takeArray(channels)).*;
            for (order) |id| {
                if (id >= max_columns or !present[id]) return error.InvalidPis;
            }
        }
        for (columns) |id| {
            for (&self.columns[id]) |*cell| {
                cell.* = @bitCast(try r.takeInt(u24, .big));
                if (cell.note > 12 or (cell.instrument != 0 and !mapped[cell.instrument])) return error.InvalidPis;
                switch (cell.command) {
                    .jump => if (cell.param >= self.order_count) return error.InvalidPis,
                    .pattern_break => if (cell.param >= rows) return error.InvalidPis,
                    else => {},
                }
            }
        }
        for (instruments) |id| self.instruments[id] = try r.takeStruct(Instrument, .little);
    }
};

pub fn load(gpa: std.mem.Allocator, data: []const u8, ctx: fmt.LoadContext) !?fmt.MusicSource {
    if (data.len < 3) return null;
    const orders, const columns, const instruments = data[0..3].*;
    if (orders == 0 or columns == 0 or columns > max_columns or instruments > max_instruments) return null;
    const len = 3 + @as(usize, orders) * channels +
        @as(usize, columns) * (1 + rows * 3) +
        @as(usize, instruments) * (1 + @sizeOf(Instrument));
    const version: Version = if (data.len == len)
        .v13
    else if (data.len == len + footer.len and std.mem.endsWith(u8, data, footer))
        .v18
    else
        return null;

    const self = try gpa.create(Source);
    errdefer gpa.destroy(self);
    self.* = .{ .sample_rate = ctx.sample_rate, .song = .{ .version = version, .order_count = orders } };
    try self.song.read(data[3..len], columns, instruments);
    fm.enableWaveSelect(ctx.chip);
    ctx.chip.flush();
    return fmt.MusicSource.init(self, visualizer_name);
}

const Pitch = struct {
    fnum: u16,
    block: u8,

    fn write(self: Pitch, chip: fmt.Chip, channel: u8) void {
        chip.writeReg(0xa0 + channel, @truncate(self.fnum));
        chip.writeReg(0xb0 + channel, 0x20 | (self.block << 2) | @as(u8, @intCast(self.fnum >> 8)));
    }

    fn below(self: Pitch, other: Pitch) bool {
        return if (self.block == other.block) self.fnum < other.fnum else self.block < other.block;
    }

    fn glide(self: Pitch, target: Pitch, amount: u8) Pitch {
        var next = self;
        if (self.below(target)) {
            next.fnum += amount;
            if (next.block < target.block and next.fnum > 647) {
                next.fnum -= 324;
                next.block += 1;
                return next;
            }
            return if (next.below(target)) next else target;
        }
        next.fnum -|= amount;
        if (next.block > target.block and next.fnum < 343) {
            next.fnum += 343;
            next.block -= 1;
            return next;
        }
        return if (target.below(next)) next else target;
    }
};

const Voice = struct {
    cell: Cell = .{},
    active: Cell = .{},
    instrument: u5 = 0,
    gain: u8 = 64,
    levels: [2]u8 = .{ 63, 63 },
    pitch: ?Pitch = null,
    target: ?Pitch = null,
    note: u8 = 0,

    fn volume(self: *Voice, chip: fmt.Chip, channel: u8, ins: Instrument, base: u8, gain: u8) void {
        for (&self.levels, ins.levels, [_]u16{ 0x40, 0x43 }) |*level, original, reg| {
            const amplitude = @as(u16, gain) * (64 - (original & 63)) / 64;
            level.* = @min(63, base -| amplitude);
            chip.writeReg(reg + fm.operator_offsets[channel], (original & 0xc0) | level.*);
        }
    }

    fn applyVolume(self: *Voice, chip: fmt.Chip, channel: u8, song: *const Song, changed: bool) void {
        const ins = song.instruments[self.instrument] orelse return;
        const cell = self.cell;
        const legacy = song.version == .v13;
        if (cell.command == .volume) {
            self.gain = if (legacy) std.math.clamp(cell.param, 2, 64) else @min(cell.param, 63);
            self.volume(chip, channel, ins, if (legacy) 64 else 62, self.gain);
            return;
        }
        const full: u8 = if (legacy) 64 else 63;
        if (cell.instrument != 0 and (cell.pitched() or cell.command == .portamento)) {
            if (self.gain < full and (!changed or cell.command == .portamento)) {
                self.volume(chip, channel, ins, 64, if (legacy) 64 else 62);
            }
            self.gain = full;
        } else if (self.gain < full and (changed or (cell.pitched() and !legacy and cell.command != .portamento))) {
            self.volume(chip, channel, ins, 64, self.gain);
        }
        if (cell.command == .extended) {
            const amount = cell.param & 15;
            self.gain = switch (cell.param >> 4) {
                0xa => @min(self.gain + amount, 63),
                0xb => @max(self.gain -| amount, 2),
                else => return,
            };
            self.volume(chip, channel, ins, 64, self.gain);
        }
    }

    fn start(self: *Voice, chip: fmt.Chip, channel: u8, song: *const Song, cell: Cell) void {
        const restore = self.active.arpeggio();
        self.cell = cell;
        if (cell.command != .volume or song.version == .v13) self.active = cell;
        const strike = cell.pitched() and cell.command != .portamento;
        if (strike and (cell.instrument != 0 or song.version == .v13)) fm.off(chip, channel);
        const changed = cell.instrument != 0 and cell.instrument != self.instrument;
        if (changed) {
            self.instrument = cell.instrument;
            const ins = song.instruments[cell.instrument].?;
            ins.program(chip, channel);
            for (&self.levels, ins.levels) |*level, byte| level.* = byte & 63;
        }
        self.applyVolume(chip, channel, song, changed);
        if (cell.pitched()) {
            const pitch = Pitch{ .fnum = frequencies[cell.note], .block = cell.octave };
            self.note = @as(u8, cell.octave) * 12 + cell.note;
            if (strike) {
                self.pitch = pitch;
                self.target = null;
            } else self.target = pitch;
        }
        if (strike or restore) {
            if (self.pitch) |pitch| pitch.write(chip, channel);
        }
    }

    fn tick(self: *Voice, chip: fmt.Chip, channel: u8, phase: u8, legacy: bool, first: bool) void {
        const pitch = if (self.pitch) |*p| p else return;
        const param = self.active.param;
        if (param == 0) return;
        switch (self.active.command) {
            .arpeggio => {
                const base = self.note % 12;
                const semitone = base + switch (phase) {
                    1 => param >> 4,
                    2 => param & 15,
                    else => @as(u8, 0),
                };
                const offset = if (legacy) @as(i32, pitch.fnum) - frequencies[base] else 0;
                const tone = Pitch{
                    .fnum = @intCast(std.math.clamp(frequencies[semitone % 12] + offset, 0, 1023)),
                    .block = @min(7, pitch.block + semitone / 12),
                };
                tone.write(chip, channel);
                return;
            },
            .slide_up => if (!legacy or first) {
                pitch.fnum = @min(pitch.fnum + param, 1023);
            } else return,
            .slide_down => if (!legacy or first) {
                pitch.fnum -|= param;
            } else return,
            .portamento => pitch.* = pitch.glide(self.target orelse return, param),
            else => return,
        }
        pitch.write(chip, channel);
    }
};

const Flow = struct {
    jump: ?u8 = null,
    break_row: ?u8 = null,
    repeat: ?u8 = null,
};

const PatternLoop = struct {
    start: u8 = 0,
    end: u8 = 0,
    remaining: ?u8 = null,

    fn run(self: *PatternLoop, row: u8, count: u8) ?u8 {
        if (count == 0) {
            if (self.remaining == null) self.start = row;
            return null;
        }
        if (self.remaining != null and self.end != row) return null;
        self.end = row;
        const remaining = self.remaining orelse count;
        if (remaining == 0) {
            self.remaining = null;
            return null;
        }
        self.remaining = remaining - 1;
        return self.start;
    }
};

const Source = struct {
    song: Song,
    sample_rate: u32,
    fraction: u32 = 0,
    order: u8 = 0,
    row: u8 = 0,
    tick: u8 = 0,
    speed: u8 = 6,
    phase: u8 = 0,
    flow: Flow = .{},
    pattern_loop: PatternLoop = .{},
    voices: [channels]Voice = @splat(.{}),
    shown: view.Playhead = .{
        .speed = 6,
        .flags = .{ .has_order = true, .has_row = true, .has_pattern = true, .has_speed = true },
    },

    pub fn deinit(self: *Source, gpa: std.mem.Allocator) void {
        gpa.destroy(self);
    }

    pub fn info(_: *Source) fmt.TrackInfo {
        return .{ .format_name = format_name, .system = "OPL2", .loop = true };
    }

    fn startRow(self: *Source, chip: fmt.Chip) void {
        self.flow = .{};
        self.shown.order = self.order;
        self.shown.pattern = self.order;
        self.shown.row = self.row;
        for (&self.voices, self.song.orders[self.order], 0..) |*voice, id, channel| {
            const cell = self.song.columns[id][self.row];
            voice.start(chip, @intCast(channel), &self.song, cell);
            if (cell.instrument != 0) self.shown.last_instrument = cell.instrument;
            switch (cell.command) {
                .jump => self.flow.jump = cell.param,
                .pattern_break => self.flow.break_row = cell.param,
                .speed => self.speed = cell.param,
                .extended => if (cell.param >> 4 == 6) {
                    self.flow.repeat = cell.param & 15;
                },
                else => {},
            }
        }
        self.shown.speed = self.speed;
    }

    fn advance(self: *Source) bool {
        if (self.flow.jump == null and self.flow.break_row == null) {
            if (self.flow.repeat) |count| {
                if (self.pattern_loop.run(self.row, count)) |start| {
                    self.row = start;
                    return false;
                }
            }
            if (self.row + 1 < rows) {
                self.row += 1;
                return false;
            }
        }
        self.pattern_loop = .{};
        const next = self.flow.jump orelse self.order + 1;
        const row = self.flow.break_row orelse 0;
        const done = next == self.song.order_count or next < self.order or (next == self.order and row <= self.row);
        self.order = if (next == self.song.order_count) 0 else next;
        self.row = row;
        return done;
    }

    pub fn step(self: *Source, chip: fmt.Chip) fmt.StepResult {
        const legacy = self.song.version == .v13;
        if (self.tick == 0) {
            self.startRow(chip);
            if (self.speed == 0) {
                self.order = 0;
                self.row = 0;
                self.speed = 6;
                self.phase = 0;
                self.pattern_loop = .{};
                self.voices = @splat(.{});
                for (0..channels) |ch| fm.off(chip, @intCast(ch));
                return .{ .done = true, .frames = 0 };
            }
        }
        if (legacy or self.tick != 0) {
            if (!legacy) self.phase = (self.phase + 1) % 3;
            for (&self.voices, 0..) |*voice, ch| voice.tick(chip, @intCast(ch), self.phase, legacy, self.tick == 0);
            if (legacy) self.phase = (self.phase + 1) % 3;
        }
        self.tick += 1;
        const end_row = self.tick == self.speed;
        if (end_row) self.tick = 0;
        return .{
            .frames = fmt.rescale(1, 50, self.sample_rate, &self.fraction),
            .done = end_row and self.advance(),
        };
    }

    pub fn playhead(self: *Source) view.Playhead {
        return self.shown;
    }

    pub fn patternView(self: *Source) view.PatternView {
        return .init(self, .{
            .grid = .shared_pattern,
            .occupancy = .independent,
            .columns = &.{ .note, .instrument, .effect },
            .cell_template = .{ .width = 10 },
            .effect_style = .letter_param,
            .channels = channels,
            .num_patterns = self.song.order_count,
            .rows_per_pattern = rows,
            .rate_text = "50 Hz",
            .fnum_notes = &frequencies,
        });
    }

    pub fn orderView(self: *Source) view.OrderView {
        return .init(self, .{
            .kind = .per_channel_index,
            .len = self.song.order_count,
        });
    }

    pub fn instrumentBank(self: *Source) view.InstrumentBank {
        return .init(self, .{
            .count = self.song.bank_size,
        });
    }

    pub fn channelState(self: *Source) view.ChannelStateBank {
        var bank = view.ChannelStateBank{ .channels = channels };
        for (self.voices, 0..) |voice, ch| {
            bank.slots[ch] = .{
                .instrument = if (voice.instrument == 0) view.instrument_none else voice.instrument,
                .keyed = voice.pitch != null,
                .note_code = if (voice.pitch != null) voice.note + 1 else 0,
                .vol_mod = 63 - voice.levels[0],
                .vol_car = 63 - voice.levels[1],
                .effects = .{ voice.cell.effect(), .{} },
            };
        }
        return bank;
    }

    pub fn cellAt(self: *const Source, pattern: u16, row: u16, ch: u16) view.Cell {
        if (pattern >= self.song.order_count or row >= rows or ch >= channels) return .{};
        const cell = self.song.columns[self.song.orders[pattern][ch]][row];
        return .{
            .note = if (cell.pitched()) .{ .pitch = .{ .semitone = cell.note, .octave = cell.octave } } else .none,
            .instrument = if (cell.instrument != 0) cell.instrument else null,
            .effects = .{ cell.effect(), .{} },
        };
    }

    pub fn orderEntry(self: *const Source, index: u16) view.OrderEntry {
        if (index >= self.song.order_count) return .{ .kind = .end };
        return .{ .kind = .pattern, .pattern = index };
    }

    pub fn channelRef(self: *const Source, index: u16, ch: u16) view.ChannelRef {
        if (index >= self.song.order_count or ch >= channels) return .{};
        return .{ .pattern = self.song.orders[index][ch] };
    }

    pub fn instrumentAt(self: *const Source, index: u16) view.InstrumentInfo {
        if (index >= self.song.bank_size) return .{};
        const ins = self.song.instruments[index] orelse return .{};
        return .{ .patch = .{ .opl_2op = ins.patch() } };
    }

    pub fn effectLexicon(_: *Source, cmd: u8, param: u16) view.EffectDesc {
        if (cmd > 15) return .{};
        return .{ .text = switch (@as(Command, @fromBackingInt(@intCast(cmd)))) {
            .arpeggio => if (param != 0) "Arpeggio" else "",
            .slide_up => "Pitch slide up",
            .slide_down => "Pitch slide down",
            .portamento => "Tone portamento",
            .jump => "Order jump",
            .volume => "Set volume",
            .pattern_break => "Pattern break",
            .extended => switch (param >> 4) {
                6 => if (param == 0x60) "Loop start" else "Repeat rows",
                0xa => "Volume slide up",
                0xb => "Volume slide down",
                else => "",
            },
            .speed => if (param == 0) "Stop" else "Set speed",
            else => "",
        } };
    }
};

const TestSong = extern struct {
    counts: [3]u8 = .{ 2, 2, 1 },
    columns: [2]u8 = .{ 0, 203 },
    instruments: [1]u8 = .{17},
    orders: [2][channels]u8 = .{ .{ 0, 0, 0, 0, 0, 0, 0, 0, 203 }, @splat(0) },
    data: [2][rows][3]u8 = @splat(@splat(.{ 0xc0, 0, 0 })),
    patch: [11]u8 = .{ 0x21, 0x42, 0x90, 0, 0xf4, 0xa2, 0xaa, 0x99, 1, 2, 7 },
    mark: [4]u8 = footer.*,

    fn open(self: *const TestSong, chip: fmt.Chip, version: Version) !fmt.MusicSource {
        const len = @sizeOf(TestSong) - @as(usize, if (version == .v13) footer.len else 0);
        const ctx = fmt.LoadContext{ .sample_rate = 44101, .chip = chip };
        return try load(std.testing.allocator, std.mem.asBytes(self)[0..len], ctx) orelse error.Declined;
    }
};

test "pis owns sparse maps and exposes the complete ninth channel in the tracker" {
    var song: TestSong = .{};
    song.data[1][0] = .{ 0x09, 0x10, 0x37 };
    var regs: fmt.TestChip = .{};
    const src = try song.open(regs.chip(), .v18);
    defer src.deinit(std.testing.allocator);
    @memset(std.mem.asBytes(&song), 0);
    try std.testing.expectEqual(0x20, regs.regs[1]);
    const views = src.views();
    const patterns = views.pattern.?;
    const orders = views.order.?;
    const bank = views.instruments.?;
    try std.testing.expectEqual(203, orders.channelRef.?(orders.ctx, 0, 8).pattern);
    try std.testing.expectEqual(.end, orders.entry(orders.ctx, 2).kind);
    const cell = patterns.cell(patterns.ctx, 0, 0, 8);
    try std.testing.expectEqual(4, cell.note.pitch.octave);
    try std.testing.expectEqual(17, cell.instrument.?);
    try std.testing.expectEqual(.letter_param, patterns.effect_style);
    try std.testing.expectEqual(0, cell.effects[0].cmd);
    try std.testing.expectEqual(0x37, cell.effects[0].param);
    try std.testing.expect(patterns.cell(patterns.ctx, 0, 64, 8).note == .none);
    try std.testing.expectEqual(18, bank.count);
    try std.testing.expect(bank.get(bank.ctx, 16).patch == .empty);
    const ins = bank.get(bank.ctx, 17).opl();
    try std.testing.expect(ins.additive);
    try std.testing.expectEqual(3, ins.feedback);
    try std.testing.expectEqual(2, ins.ops[0].ksl);
    for ([_]u16{ 343, 408, 514, 343, 408, 514, 343 }) |fnum| {
        _ = src.step(regs.chip());
        try std.testing.expectEqual(fnum, (regs.frequency(8) & 0x3ff));
    }
    try std.testing.expectEqual(0, regs.regs[0xb0]);
    try std.testing.expectEqual(0x31, regs.regs[0xb8]);
    try std.testing.expectEqual(0x21, regs.regs[0x32]);
    try std.testing.expectEqual(0x42, regs.regs[0x35]);
    try std.testing.expectEqual(7, regs.regs[0xc8]);
    try std.testing.expectEqual(1, src.playhead().?.row);
    const state = src.channelState().?.slots[8];
    try std.testing.expect(state.keyed);
    try std.testing.expectEqual(17, state.instrument);
    try std.testing.expectEqual(49, state.note_code);
}

test "pis slides once per row in version 1.3 and between row ticks in version 1.8" {
    var song: TestSong = .{};
    song.data[1][0] = .{ 0x09, 0x11, 4 };
    song.data[1][1] = .{ 0xc0, 0x02, 2 };
    for ([_]Version{ .v13, .v18 }) |version| {
        var regs: fmt.TestChip = .{};
        const src = try song.open(regs.chip(), version);
        defer src.deinit(std.testing.allocator);
        _ = src.step(regs.chip());
        try std.testing.expectEqual(@as(u16, if (version == .v13) 347 else 343), (regs.frequency(8) & 0x3ff));
        _ = fmt.testDrain(src, regs.chip(), 11);
        try std.testing.expectEqual(@as(u16, if (version == .v13) 345 else 353), (regs.frequency(8) & 0x3ff));
    }
}

test "pis version 1.8 keeps sliding through a volume command without wrapping the frequency" {
    var song: TestSong = .{};
    song.data[1][0] = .{ 0x09, 0x12, 40 };
    song.data[1][1] = .{ 0xc0, 0x0c, 48 };
    var regs: fmt.TestChip = .{};
    const src = try song.open(regs.chip(), .v18);
    defer src.deinit(std.testing.allocator);
    _ = fmt.testDrain(src, regs.chip(), 7);
    try std.testing.expectEqual(143, (regs.frequency(8) & 0x3ff));
    try std.testing.expectEqual(14, regs.regs[0x55]);
    _ = src.step(regs.chip());
    try std.testing.expectEqual(103, (regs.frequency(8) & 0x3ff));
    _ = fmt.testDrain(src, regs.chip(), 4);
    try std.testing.expectEqual(0, (regs.frequency(8) & 0x3ff));
    try std.testing.expectEqual(0x30, regs.regs[0xb8]);
}

test "pis glides across a block boundary, stops on the target and scales both operators" {
    var song: TestSong = .{};
    song.data[1][0] = .{ 0xb7, 0x1c, 32 };
    song.data[1][1] = .{ 0x08, 0x03, 16 };
    song.data[1][2] = .{ 0xc0, 0x0e, 0xb4 };
    song.data[1][3] = .{ 0xc0, 0x0e, 0xa8 };
    var regs: fmt.TestChip = .{};
    const src = try song.open(regs.chip(), .v18);
    defer src.deinit(std.testing.allocator);
    _ = fmt.testDrain(src, regs.chip(), 6);
    try std.testing.expectEqual(647, (regs.frequency(8) & 0x3ff));
    try std.testing.expectEqual(0x80 | 38, regs.regs[0x52]);
    try std.testing.expectEqual(30, regs.regs[0x55]);
    _ = src.step(regs.chip());
    try std.testing.expectEqual(647, (regs.frequency(8) & 0x3ff));
    try std.testing.expectEqual(0x80 | 38, regs.regs[0x52]);
    _ = src.step(regs.chip());
    try std.testing.expectEqual(339, (regs.frequency(8) & 0x3ff));
    try std.testing.expectEqual(0x31, regs.regs[0xb8]);
    _ = fmt.testDrain(src, regs.chip(), 5);
    try std.testing.expectEqual(343, (regs.frequency(8) & 0x3ff));
    try std.testing.expectEqual(49, src.channelState().?.slots[8].note_code);
    try std.testing.expectEqual(36, regs.regs[0x55]);
    _ = fmt.testDrain(src, regs.chip(), 6);
    try std.testing.expectEqual(28, regs.regs[0x55]);
}

test "pis counts pattern repeats and combines an order jump with a row break" {
    var song: TestSong = .{};
    song.data[1][0] = .{ 0xc0, 0x0f, 2 };
    song.data[1][1] = .{ 0xc0, 0x0e, 0x60 };
    song.data[1][2] = .{ 0xc0, 0x0e, 0x62 };
    song.data[1][3] = .{ 0xc0, 0x0b, 1 };
    song.data[0][3] = .{ 0xc0, 0x0d, 0x20 };
    const src = try song.open(fmt.noop_chip, .v18);
    defer src.deinit(std.testing.allocator);
    const pass = fmt.testDrain(src, fmt.noop_chip, 80);
    try std.testing.expect(pass.done);
    try std.testing.expectEqual(80 * 44101 / 50, pass.frames);
    try std.testing.expectEqual(1, src.playhead().?.order);
    try std.testing.expectEqual(63, src.playhead().?.row);
    _ = src.step(fmt.noop_chip);
    try std.testing.expectEqual(0, src.playhead().?.order);
}

test "pis stops on F00 and marks a backward jump after its final tick" {
    var song: TestSong = .{};
    song.data[1][0] = .{ 0xc0, 0x0f, 0 };
    const stop = try song.open(fmt.noop_chip, .v18);
    defer stop.deinit(std.testing.allocator);
    const result = stop.step(fmt.noop_chip);
    try std.testing.expect(result.done);
    try std.testing.expectEqual(0, result.frames);
    song.data[1][0] = .{ 0xc0, 0x0b, 0 };
    const jump = try song.open(fmt.noop_chip, .v18);
    defer jump.deinit(std.testing.allocator);
    try std.testing.expect(!fmt.testDrain(jump, fmt.noop_chip, 5).done);
    try std.testing.expect(jump.step(fmt.noop_chip).done);
}

test "pis consecutive repeats sharing a start finish at their own end rows" {
    var song: TestSong = .{};
    song.data[1][0] = .{ 0xc0, 0x0e, 0x60 };
    song.data[1][1] = .{ 0xc0, 0x0e, 0x61 };
    song.data[1][2] = .{ 0xc0, 0x0e, 0x61 };
    song.data[1][3] = .{ 0xc0, 0x0f, 0 };
    const src = try song.open(fmt.noop_chip, .v18);
    defer src.deinit(std.testing.allocator);
    const pass = fmt.testDrain(src, fmt.noop_chip, 49);
    try std.testing.expect(pass.done);
    try std.testing.expectEqual(48 * 44101 / 50, pass.frames);
}

test "pis rejects invalid lengths, maps, cells and destinations before chip setup" {
    var song: TestSong = .{};
    var regs: fmt.TestChip = .{};
    const data = std.mem.asBytes(&song);
    for (0..data.len) |len| {
        if (len == data.len - footer.len) continue;
        try std.testing.expect(try load(std.testing.allocator, data[0..len], .{ .sample_rate = 44100, .chip = regs.chip() }) == null);
    }
    song.mark = "oops".*;
    try std.testing.expectError(error.Declined, song.open(regs.chip(), .v18));
    song.columns[1] = 0;
    try std.testing.expectError(error.InvalidPis, song.open(regs.chip(), .v13));
    song.columns[1] = 202;
    try std.testing.expectError(error.InvalidPis, song.open(regs.chip(), .v13));
    song.columns[1] = 203;
    for ([_][3]u8{ .{ 0xd0, 0, 0 }, .{ 0x08, 0x10, 0 }, .{ 0xc0, 0x0d, 64 }, .{ 0xc0, 0x0b, 2 } }) |cell| {
        song.data[1][63] = cell;
        try std.testing.expectError(error.InvalidPis, song.open(regs.chip(), .v13));
    }
    try std.testing.expectEqual(0, regs.regs[1]);
}
