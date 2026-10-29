//
// Copyright (c) 2026 Bitdancer (github.com/RealBitdancer).
// SPDX-License-Identifier: MIT
//

const std = @import("std");
const fmt = @import("../format.zig");
const view = @import("../view.zig");
const fm = @import("../fm.zig");
const binary = @import("../binary.zig");
const cp437 = @import("../cp437.zig");

pub const format_name = "MUS";
pub const invalid_file = fmt.invalidFile(error.InvalidMus, "AdLib MUS");
pub const extensions = &.{ ".mus", ".mdy", ".ims" };
pub const visualizer_name = "sequence";
pub const view_caps = view.ViewCaps.forSource(Source);
pub const format = fmt.Format.init(@This());

const header_len = 70;
const voice_count: u8 = 11;
const melodic_voice_count: u8 = 9;
const max_events_per_step: u32 = 4096;
const ims_signature: u16 = 0x7777;
const timbre_name_len = 9;
const snd_header_len = 6;
const snd_record_len = 56;
const bnk_header_len = 28;
const bnk_name_len = 12;
const bnk_record_len = 30;
const timbre_params = 28;

const overflow_byte = 0xf8;
const overflow_ticks = 240;
const max_delay_seconds = 10;
const stop_byte = 0xfc;
const sysex_byte = 0xf0;
const eox_byte = 0xf7;
const tempo_sysex = [_]u8{ 0x7f, 0x00 };

const pitch_steps = 25;
const mid_pitch = 0x2000;
const max_note = 95;
const silence: i16 = -12;
const tom_pitch = 24;
const snare_pitch = 31;
const tom_to_snare = 7;
const key_on: u8 = 0x20;
const rhythm_enable: u8 = 0x20;

const fnum_table: [pitch_steps][12]u16 = blk: {
    @setEvalBranchQuota(10_000);
    var table: [pitch_steps][12]u16 = undefined;
    for (&table, 0..) |*row, step| {
        const f8 = (10_000 + 24 * step) * 52_088 / 250_000;
        var value = f8 * 16_384 * 9 / 111_875;
        for (row) |*fnum| {
            fnum.* = @intCast((value + 4) >> 3);
            value = value * 106 / 100;
        }
    }
    break :blk table;
};

const Encoding = enum { cp437, johab };

const johab = struct {
    const Code = packed struct(u16) { final: u5, medial: u5, initial: u5, hangul: bool };
    const first_initial = 2;
    const initial_count = 19;
    const medials = [_]u5{ 3, 4, 5, 6, 7, 10, 11, 12, 13, 14, 15, 18, 19, 20, 21, 22, 23, 26, 27, 28, 29 };
    const medial_count: u21 = medials.len;
    const final_count = 28;
    const syllable_base = 0xac00;
    const replacement = std.unicode.replacement_character;

    fn syllable(pair: [2]u8) ?u21 {
        const code: Code = @bitCast(std.mem.readInt(u16, &pair, .big));
        if (!code.hangul) return null;
        const initial = std.math.sub(u5, code.initial, first_initial) catch return null;
        if (initial >= initial_count) return null;
        const medial: u21 = @intCast(std.mem.findScalar(u5, &medials, code.medial) orelse return null);
        const final: u21 = switch (code.final) {
            1...17 => |f| f - 1,
            19...29 => |f| f - 2,
            else => return null,
        };
        return syllable_base + (initial * medial_count + medial) * final_count + final;
    }

    fn next(src: []const u8) struct { u21, usize } {
        if (src[0] < 0x80) return .{ cp437.codepoint(src[0]), 1 };
        if (src.len < 2) return .{ replacement, 1 };
        return .{ syllable(src[0..2].*) orelse replacement, 2 };
    }

    fn decode(dest: []u8, src: []const u8) []const u8 {
        var len: usize = 0;
        var rest = src;
        while (rest.len != 0) {
            const cp, const used = next(rest);
            rest = rest[used..];
            var encoded: [4]u8 = undefined;
            const n = std.unicode.utf8Encode(cp, &encoded) catch unreachable;
            if (n > dest.len - len) break;
            @memcpy(dest[len..][0..n], encoded[0..n]);
            len += n;
        }
        return std.mem.trimEnd(u8, dest[0..len], " ");
    }
};

fn Text(comptime capacity: usize) type {
    return struct {
        bytes: [capacity * cp437.max_utf8_per_byte]u8 = undefined,
        len: u8 = 0,

        fn parse(raw: []const u8, encoding: Encoding) @This() {
            var t: @This() = .{};
            const text = binary.text(raw[0..@min(raw.len, capacity)]);
            t.len = @intCast(switch (encoding) {
                .cp437 => cp437.decode(&t.bytes, text),
                .johab => johab.decode(&t.bytes, text),
            }.len);
            return t;
        }

        fn slice(self: *const @This()) []const u8 {
            return self.bytes[0..self.len];
        }
    };
}

const Drum = enum(u3) {
    bass_drum,
    snare,
    tom,
    cymbal,
    hi_hat,

    const first_voice = 6;

    fn voice(self: Drum) u8 {
        return first_voice + @as(u8, @backingInt(self));
    }

    fn bit(self: Drum) u8 {
        return @as(u8, 0x10) >> @backingInt(self);
    }

    fn operator(self: Drum) ?u16 {
        return switch (self) {
            .bass_drum => null,
            .snare => 0x14,
            .tom => 0x12,
            .cymbal => 0x15,
            .hi_hat => 0x11,
        };
    }

    fn oplVoice(self: Drum) u8 {
        return switch (self) {
            .bass_drum => 6,
            .snare, .hi_hat => 7,
            .tom, .cymbal => 8,
        };
    }

    fn label(self: Drum) []const u8 {
        return switch (self) {
            .bass_drum => "Bass drum",
            .snare => "Snare",
            .tom => "Tom",
            .cymbal => "Cymbal",
            .hi_hat => "Hi-hat",
        };
    }
};

fn timbrePatch(params: *const [timbre_params]u8) view.OplPatch {
    return .{
        .ops = .{ fm.bankOperator(params[0..13], params[26]), fm.bankOperator(params[13..26], params[27]), .{}, .{} },
        .feedback = @truncate(params[2]),
        .additive = params[12] == 0,
    };
}

fn builtIn(comptime modulator: [13]u8, comptime carrier: [13]u8) view.OplPatch {
    return timbrePatch(&(modulator ++ carrier ++ [2]u8{ 0, 0 }));
}

const piano = builtIn(.{ 1, 1, 3, 15, 5, 0, 1, 3, 15, 0, 0, 0, 1 }, .{ 0, 1, 1, 15, 7, 0, 2, 4, 0, 0, 0, 1, 0 });

const drum_kit = std.enums.EnumArray(Drum, view.OplPatch).init(.{
    .bass_drum = builtIn(.{ 0, 0, 0, 10, 4, 0, 8, 12, 11, 0, 0, 0, 1 }, .{ 0, 0, 0, 13, 4, 0, 6, 15, 0, 0, 0, 0, 1 }),
    .snare = builtIn(.{ 0, 12, 0, 15, 11, 0, 8, 5, 0, 0, 0, 0, 0 }, @splat(0)),
    .tom = builtIn(.{ 0, 4, 0, 15, 11, 0, 7, 5, 0, 0, 0, 0, 0 }, @splat(0)),
    .cymbal = builtIn(.{ 0, 1, 0, 15, 11, 0, 5, 5, 0, 0, 0, 0, 0 }, @splat(0)),
    .hi_hat = builtIn(.{ 0, 1, 0, 15, 11, 0, 7, 5, 0, 0, 0, 0, 0 }, @splat(0)),
});

const built_in_names = [_][]const u8{ "Default piano", "Default bass drum", "Default snare", "Default tom", "Default cymbal", "Default hi-hat" };

const Header = struct {
    title: []const u8,
    ticks_per_beat: u8,
    rhythm: bool,
    pitch_range: u8,
    basic_tempo: u16,
    music: []const u8,
    tail: []const u8,

    fn parse(data: []const u8) ?Header {
        if (data.len < header_len) return null;
        if (data[0] != 1 or data[1] != 0 or fmt.readU32Le(data, 2) != 0) return null;
        if (data[36] == 0 or data[37] == 0 or fmt.readU32Le(data, 38) == 0 or fmt.readU32Le(data, 46) == 0) return null;
        const size = fmt.readU32Le(data, 42);
        if (size == 0 or size > data.len - header_len) return null;
        return .{
            .title = data[6..36],
            .ticks_per_beat = data[36],
            .rhythm = data[58] != 0,
            .pitch_range = data[59],
            .basic_tempo = fmt.readU16Le(data, 60),
            .music = data[header_len..][0..size],
            .tail = data[header_len + size ..],
        };
    }

    fn imsSigned(self: Header) bool {
        return self.tail.len >= 4 and fmt.readU16Le(self.tail, 0) == ims_signature;
    }

    fn textEncoding(self: Header) Encoding {
        return if (self.imsSigned()) .johab else .cp437;
    }

    fn timbreNames(self: Header) ?[]const u8 {
        if (!self.imsSigned()) return null;
        const count: usize = fmt.readU16Le(self.tail, 2);
        if (self.tail.len - 4 < count * timbre_name_len) return null;
        return self.tail[4..][0 .. count * timbre_name_len];
    }
};

const Timbre = struct {
    name: Text(8),
    patch: ?view.OplPatch,
};

fn readSnd(gpa: std.mem.Allocator, data: []const u8) ![]Timbre {
    if (data.len < snd_header_len or data[0] != 1 or data[1] != 0) return error.InvalidMusBank;
    const count: usize = fmt.readU16Le(data, 2);
    const records = snd_header_len + count * timbre_name_len;
    if (fmt.readU16Le(data, 4) != records or data.len < records + count * snd_record_len) return error.InvalidMusBank;
    const timbres = try gpa.alloc(Timbre, count);
    for (timbres, 0..) |*timbre, i| {
        const record = data[records + i * snd_record_len ..][0..snd_record_len];
        var params: [timbre_params]u8 = undefined;
        for (&params, 0..) |*param, j| param.* = record[j * 2];
        timbre.* = .{ .name = .parse(data[snd_header_len + i * timbre_name_len ..][0..8], .cp437), .patch = timbrePatch(&params) };
    }
    return timbres;
}

const Bnk = struct {
    data: []const u8,
    names: []const u8,
    records: usize,

    fn parse(data: []const u8) !Bnk {
        if (data.len < bnk_header_len or !std.mem.eql(u8, data[2..8], "ADLIB-")) return error.InvalidMusBank;
        const count: usize = fmt.readU16Le(data, 10);
        const names = fmt.readU32Le(data, 12);
        if (names > data.len or data.len - names < count * bnk_name_len) return error.InvalidMusBank;
        return .{ .data = data, .names = data[names..][0 .. count * bnk_name_len], .records = fmt.readU32Le(data, 16) };
    }

    fn find(self: Bnk, name: []const u8) !?view.OplPatch {
        var entries = std.mem.window(u8, self.names, bnk_name_len, bnk_name_len);
        while (entries.next()) |entry| {
            if (entry[2] == 0 or !std.ascii.eqlIgnoreCase(std.mem.sliceTo(entry[3..11], 0), name)) continue;
            const index: usize = fmt.readU16Le(entry, 0);
            const offset = std.math.add(usize, self.records, index * bnk_record_len) catch return error.InvalidMusBank;
            if (offset > self.data.len or self.data.len - offset < bnk_record_len) return error.InvalidMusBank;
            return timbrePatch(self.data[offset + 2 ..][0..timbre_params]);
        }
        return null;
    }
};

const bnk_resources = [_][]const u8{ "mus.song_bank", "mus.implay_bank", "mus.standard_bank" };

fn readImsTimbres(gpa: std.mem.Allocator, names: []const u8, ctx: fmt.LoadContext) ![]Timbre {
    var banks: [bnk_resources.len]?Bnk = @splat(null);
    for (&banks, bnk_resources) |*bank, resource| {
        if (ctx.resource(resource)) |bytes| bank.* = try Bnk.parse(bytes);
    }
    const program_count = 1 << @bitSizeOf(u8);
    const timbres = try gpa.alloc(Timbre, @min(names.len / timbre_name_len, program_count));
    errdefer gpa.free(timbres);
    for (timbres, 0..) |*timbre, i| {
        const raw = std.mem.sliceTo(names[i * timbre_name_len ..][0..8], 0);
        timbre.* = .{ .name = .parse(raw, .cp437), .patch = null };
        for (banks) |maybe| {
            const bank = maybe orelse continue;
            timbre.patch = try bank.find(raw) orelse continue;
            break;
        }
    }
    return timbres;
}

fn readTimbres(gpa: std.mem.Allocator, header: Header, ctx: fmt.LoadContext) !?[]Timbre {
    if (header.timbreNames()) |names| return try readImsTimbres(gpa, names, ctx);
    const bank = ctx.resource("mus.timbres") orelse return null;
    return try readSnd(gpa, bank);
}

const Lookup = struct { name: []const u8, candidates: []const []const u8 };

fn optionalRequests(gpa: std.mem.Allocator, path: []const u8, lookups: []const Lookup) ![]fmt.ResourceRequest {
    const requests = try gpa.alloc(fmt.ResourceRequest, lookups.len);
    var made: usize = 0;
    errdefer {
        for (requests[0..made]) |request| request.deinit(gpa);
        gpa.free(requests);
    }
    for (requests, lookups) |*request, lookup| {
        request.* = try .init(gpa, path, lookup.name, lookup.candidates);
        request.on_failure = .ignore;
        made += 1;
    }
    return requests;
}

const snd_extensions = [_][2][]const u8{ .{ "snd", "SND" }, .{ "tim", "TIM" }, .{ "tbr", "TBR" } };

pub fn resourceRequests(gpa: std.mem.Allocator, path: []const u8, data: []const u8) ![]fmt.ResourceRequest {
    const header = Header.parse(data) orelse return gpa.alloc(fmt.ResourceRequest, 0);
    const stem = fmt.stemOf(fmt.basenameOf(path));
    if (header.timbreNames() != null) {
        const lower = try gpa.print("{s}.bnk", .{stem});
        defer gpa.free(lower);
        const upper = try gpa.print("{s}.BNK", .{stem});
        defer gpa.free(upper);
        return optionalRequests(gpa, path, &.{
            .{ .name = bnk_resources[0], .candidates = &.{ lower, upper } },
            .{ .name = bnk_resources[1], .candidates = &.{ "implay.bnk", "IMPLAY.BNK" } },
            .{ .name = bnk_resources[2], .candidates = &.{ "standard.bnk", "STANDARD.BNK" } },
        });
    }
    var candidates: [snd_extensions.len * 4][]const u8 = undefined;
    var named: [snd_extensions.len * 2][]u8 = undefined;
    var made: usize = 0;
    defer for (named[0..made]) |name| gpa.free(name);
    for (snd_extensions, 0..) |pair, i| {
        for (pair, 0..) |ext, case| {
            named[made] = try gpa.print("{s}.{s}", .{ stem, ext });
            candidates[i * 2 + case] = named[made];
            made += 1;
        }
    }
    const shared = [_][]const u8{ "timbres.snd", "TIMBRES.SND", "timbres.tim", "TIMBRES.TIM", "timbres.tbr", "TIMBRES.TBR" };
    @memcpy(candidates[named.len..], &shared);
    return optionalRequests(gpa, path, &.{.{ .name = "mus.timbres", .candidates = &candidates }});
}

const Command = union(enum) {
    note_on: struct { key: u8, velocity: u8 },
    note_off: u8,
    volume: u8,
    program: u8,
    pitch_bend: u16,
    tempo: u16,
};

const Event = struct {
    tick: u32,
    voice: u8,
    command: Command,
};

fn tempoMultiple(basic: u16, integer: u8, fraction: u8) u16 {
    const tempo: u16 = @truncate(@as(u32, basic) * integer + (@as(u32, basic) * fraction >> 7));
    return if (tempo == 0) basic else tempo;
}

const Parser = struct {
    music: []const u8,
    pos: usize = 0,
    tick: u32 = 0,
    status: u8 = 0,
    tempo: u16,
    basic_tempo: u16,
    ticks_per_beat: u8,
    voices: u8,
    ims: bool,
    events: std.ArrayList(Event) = .empty,
    used: [voice_count]bool = @splat(false),

    fn init(header: Header) Parser {
        return .{
            .music = header.music,
            .tempo = header.basic_tempo,
            .basic_tempo = header.basic_tempo,
            .ticks_per_beat = header.ticks_per_beat,
            .voices = if (header.rhythm) voice_count else melodic_voice_count,
            .ims = header.imsSigned(),
        };
    }

    fn next(self: *Parser) ?u8 {
        if (self.pos >= self.music.len) return null;
        defer self.pos += 1;
        return self.music[self.pos];
    }

    fn delay(self: *Parser) u32 {
        var ticks: u64 = 0;
        while (self.pos < self.music.len and self.music[self.pos] == overflow_byte) : (self.pos += 1) ticks += overflow_ticks;
        ticks += self.next() orelse 0;
        const per_minute = @as(u64, self.tempo) * self.ticks_per_beat;
        if (ticks * 60 > per_minute * max_delay_seconds) return @intCast(per_minute * max_delay_seconds / 60);
        return @intCast(ticks);
    }

    fn add(self: *Parser, gpa: std.mem.Allocator, voice: u8, command: Command) !void {
        if (voice >= self.voices) return;
        if (command == .note_on) self.used[voice] = true;
        try self.events.append(gpa, .{ .tick = self.tick, .voice = voice, .command = command });
    }

    fn run(self: *Parser, gpa: std.mem.Allocator) !void {
        var first = true;
        while (self.pos < self.music.len) : (first = false) {
            if (first or self.music[self.pos] != 0) {
                self.tick +|= @max(self.delay(), 1);
            } else self.pos += 1;
            if (self.pos >= self.music.len or !try self.execute(gpa)) return;
        }
    }

    fn execute(self: *Parser, gpa: std.mem.Allocator) !bool {
        const status = if (self.music[self.pos] < 0x80) self.status else self.next().?;
        switch (status) {
            stop_byte => return false,
            sysex_byte => return self.sysex(gpa),
            else => self.status = status,
        }
        const voice = status & 0x0f;
        switch (status >> 4) {
            0x8 => {
                const key = self.next() orelse return false;
                const velocity = self.next() orelse return false;
                try self.add(gpa, voice, .{ .note_off = key });
                if (self.ims and velocity != 0) try self.add(gpa, voice, .{ .note_on = .{ .key = key, .velocity = @min(velocity, 127) } });
            },
            0x9 => {
                const key = self.next() orelse return false;
                const velocity = self.next() orelse return false;
                try self.add(gpa, voice, if (velocity == 0) .{ .note_off = key } else .{ .note_on = .{ .key = key, .velocity = @min(velocity, 127) } });
            },
            0xa => try self.add(gpa, voice, .{ .volume = @min(self.next() orelse return false, 127) }),
            0xb => for (0..2) |_| {
                _ = self.next() orelse return false;
            },
            0xc => try self.add(gpa, voice, .{ .program = self.next() orelse return false }),
            0xd => _ = self.next() orelse return false,
            0xe => {
                const lsb = self.next() orelse return false;
                const msb = self.next() orelse return false;
                try self.add(gpa, voice, .{ .pitch_bend = lsb | @as(u16, msb) << 7 });
            },
            else => return self.resync(),
        }
        return true;
    }

    fn sysex(self: *Parser, gpa: std.mem.Allocator) !bool {
        const rest = self.music[self.pos..];
        const end = std.mem.findScalar(u8, rest, eox_byte) orelse return false;
        self.pos += end + 1;
        if (end == 4 and std.mem.startsWith(u8, rest, &tempo_sysex)) {
            self.tempo = tempoMultiple(self.basic_tempo, rest[2], rest[3]);
            try self.events.append(gpa, .{ .tick = self.tick, .voice = 0, .command = .{ .tempo = self.tempo } });
        }
        return true;
    }

    fn resync(self: *Parser) bool {
        const found = for (self.music[self.pos..], self.pos..) |byte, at| {
            if (byte >= 0x80) break at;
        } else return false;
        if (found + 1 >= self.music.len) return false;
        self.pos = if (self.music[found + 1] == overflow_byte) found + 1 else found;
        return true;
    }
};

const Driver = struct {
    rhythm: bool,
    pitch_step: i32,
    bd: u8 = 0,
    voices: [voice_count]Voice = @splat(.{}),

    const Voice = struct {
        patch: view.OplPatch = .{},
        volume: u8 = 127,
        note: i16 = 0,
        keyed: bool = false,
        semitones: i16 = 0,
        fine: u8 = 0,
        block_fnum: u8 = 0,
    };

    fn init(chip: fmt.Chip, rhythm: bool, pitch_range: u8) Driver {
        var self: Driver = .{ .rhythm = rhythm, .pitch_step = @as(i32, std.math.clamp(pitch_range, 1, 12)) * pitch_steps };
        fm.enableWaveSelect(chip);
        if (rhythm) self.bd = rhythm_enable;
        chip.writeReg(0xbd, self.bd);
        if (rhythm) {
            self.setFreq(chip, Drum.tom.voice(), tom_pitch, false);
            self.setFreq(chip, Drum.snare.voice(), snare_pitch, false);
        }
        for (0..voice_count) |v| self.setPatch(chip, @intCast(v), self.defaultPatch(@intCast(v)));
        return self;
    }

    fn drum(self: *const Driver, voice: u8) ?Drum {
        if (!self.rhythm or voice < Drum.first_voice) return null;
        return @fromBackingInt(@intCast(voice - Drum.first_voice));
    }

    fn usable(self: *const Driver, voice: u8) bool {
        return voice < if (self.rhythm) voice_count else melodic_voice_count;
    }

    fn singleOperator(self: *const Driver, voice: u8) ?u16 {
        const d = self.drum(voice) orelse return null;
        return d.operator();
    }

    fn defaultPatch(self: *const Driver, voice: u8) view.OplPatch {
        return if (self.drum(voice)) |d| drum_kit.get(d) else piano;
    }

    fn sounding(self: *const Driver, voice: u8) bool {
        if (self.drum(voice)) |d| return self.bd & d.bit() != 0;
        return self.voices[voice].keyed;
    }

    fn setPatch(self: *Driver, chip: fmt.Chip, voice: u8, patch: view.OplPatch) void {
        if (!self.usable(voice)) return;
        const state = &self.voices[voice];
        state.patch = patch;
        if (self.singleOperator(voice)) |offset| return fm.operator(chip, offset, patch.ops[0], state.volume);
        const offset = fm.operator_offsets[voice];
        fm.operator(chip, offset, patch.ops[0], 127);
        chip.writeReg(0xc0 + @as(u16, voice), @as(u8, patch.feedback) << 1 | @intFromBool(patch.additive));
        fm.operator(chip, offset + 3, patch.ops[1], state.volume);
    }

    fn setVolume(self: *Driver, chip: fmt.Chip, voice: u8, volume: u8) void {
        if (!self.usable(voice)) return;
        const state = &self.voices[voice];
        state.volume = volume;
        if (self.singleOperator(voice)) |offset| return fm.level(chip, offset, state.patch.ops[0], volume);
        fm.level(chip, fm.operator_offsets[voice] + 3, state.patch.ops[1], volume);
    }

    fn noteOn(self: *Driver, chip: fmt.Chip, voice: u8, key: u8) void {
        self.setNote(chip, voice, @as(i16, key) + silence);
    }

    fn noteOff(self: *Driver, chip: fmt.Chip, voice: u8) void {
        self.setNote(chip, voice, silence);
    }

    fn setNote(self: *Driver, chip: fmt.Chip, voice: u8, note: i16) void {
        if (self.drum(voice)) |d| return self.strike(chip, d, note);
        if (voice >= melodic_voice_count) return;
        chip.writeReg(0xb0 + @as(u16, voice), self.voices[voice].block_fnum);
        self.voices[voice].keyed = false;
        if (note != silence) self.setFreq(chip, voice, note, true);
    }

    fn strike(self: *Driver, chip: fmt.Chip, d: Drum, note: i16) void {
        self.bd &= ~d.bit();
        chip.writeReg(0xbd, self.bd);
        self.voices[d.voice()].keyed = false;
        if (note == silence) return;
        switch (d) {
            .bass_drum => self.setFreq(chip, d.voice(), note, false),
            .tom => {
                self.setFreq(chip, d.voice(), note, false);
                self.setFreq(chip, Drum.snare.voice(), note + tom_to_snare, false);
            },
            else => {},
        }
        self.voices[d.voice()].keyed = true;
        self.bd |= d.bit();
        chip.writeReg(0xbd, self.bd);
    }

    fn bend(self: *Driver, chip: fmt.Chip, voice: u8, value: u16) void {
        if (self.drum(voice) != null) return;
        const steps = @divFloor((@as(i32, value) - mid_pitch) * self.pitch_step, mid_pitch);
        const state = &self.voices[voice];
        state.semitones = @intCast(@divFloor(steps, pitch_steps));
        state.fine = @intCast(@mod(steps, pitch_steps));
        self.setFreq(chip, voice, state.note, state.keyed);
    }

    fn setFreq(self: *Driver, chip: fmt.Chip, voice: u8, note: i16, keyed: bool) void {
        const state = &self.voices[voice];
        const biased: u8 = @intCast(std.math.clamp(@as(i32, note) + state.semitones, 0, max_note));
        const fnum = fnum_table[state.fine][biased % 12];
        state.note = note;
        state.keyed = keyed;
        state.block_fnum = (biased / 12) << 2 | @as(u8, @intCast(fnum >> 8));
        chip.writeReg(0xa0 + @as(u16, voice), @truncate(fnum));
        chip.writeReg(0xb0 + @as(u16, voice), state.block_fnum | if (keyed) key_on else 0);
    }
};

const Clock = struct {
    ticks_per_beat: u8,
    tempo: u16,
    sample_rate: u32,
    frac: u32 = 0,

    fn perMinute(self: Clock) u32 {
        return @as(u32, self.tempo) * self.ticks_per_beat;
    }

    fn advance(self: *Clock, ticks: u32) u64 {
        return fmt.rescale(@as(u64, ticks) * 60, self.perMinute(), self.sample_rate, &self.frac);
    }

    fn setTempo(self: *Clock, tempo: u16) void {
        const old = self.perMinute();
        self.tempo = tempo;
        self.frac = @intCast(@as(u64, self.frac) * self.perMinute() / old);
    }
};

const Source = struct {
    events: []const Event,
    end_tick: u32,
    timbres: ?[]const Timbre,
    title: Text(30),
    label: []const u8,
    used: [voice_count]bool,
    driver: Driver,
    clock: Clock,
    duration: u64 = 0,
    cursor: usize = 0,
    tick: u32 = 1,
    now: u32 = 0,
    volumes: [voice_count]u8 = @splat(0),
    programs: [voice_count]u16 = undefined,
    keys: [voice_count]u8 = @splat(0),
    bends: [voice_count]u16 = @splat(mid_pitch),
    last_program: u16 = 0,

    fn trackCount(self: *const Source) u8 {
        return if (self.driver.rhythm) voice_count else melodic_voice_count;
    }

    fn timbreCount(self: *const Source) u16 {
        return if (self.timbres) |t| @intCast(t.len) else 0;
    }

    fn defaultProgram(self: *const Source, voice: u8) u16 {
        const d = self.driver.drum(voice) orelse return self.timbreCount();
        return self.timbreCount() + 1 + @backingInt(d);
    }

    fn setVolume(self: *Source, chip: fmt.Chip, voice: u8, volume: u8) void {
        if (self.volumes[voice] == volume) return;
        self.volumes[voice] = volume;
        self.driver.setVolume(chip, voice, volume);
    }

    fn selectTimbre(self: *Source, chip: fmt.Chip, voice: u8, index: u8) void {
        const timbres = self.timbres orelse return;
        const chosen = if (index < timbres.len) timbres[index].patch else null;
        self.driver.setPatch(chip, voice, chosen orelse self.driver.defaultPatch(voice));
        self.programs[voice] = if (chosen != null) index else self.defaultProgram(voice);
        self.last_program = self.programs[voice];
    }

    fn play(self: *Source, chip: fmt.Chip, event: Event) void {
        const voice = event.voice;
        switch (event.command) {
            .note_on => |note| {
                self.setVolume(chip, voice, note.velocity);
                self.driver.noteOn(chip, voice, note.key);
                self.keys[voice] = note.key;
                self.last_program = self.programs[voice];
            },
            .note_off => self.driver.noteOff(chip, voice),
            .volume => |volume| self.setVolume(chip, voice, volume),
            .program => |index| self.selectTimbre(chip, voice, index),
            .pitch_bend => |value| {
                self.bends[voice] = value;
                self.driver.bend(chip, voice, value);
            },
            .tempo => |tempo| self.clock.setTempo(tempo),
        }
    }

    pub fn step(self: *Source, chip: fmt.Chip) fmt.StepResult {
        self.now = self.tick;
        var handled: u32 = 0;
        while (self.cursor < self.events.len and self.events[self.cursor].tick == self.tick) : (self.cursor += 1) {
            if (handled == max_events_per_step) return .{ .frames = 0 };
            handled += 1;
            self.play(chip, self.events[self.cursor]);
        }
        if (self.cursor == self.events.len and self.tick >= self.end_tick) {
            self.cursor = 0;
            self.tick = 0;
            return .{ .frames = 0, .done = true };
        }
        const next = if (self.cursor < self.events.len) self.events[self.cursor].tick else self.end_tick;
        defer self.tick = next;
        return .{ .frames = self.clock.advance(next - self.tick) };
    }

    fn passFrames(self: *const Source) u64 {
        var clock = self.clock;
        var frames: u64 = 0;
        var tick: u32 = 1;
        for (self.events) |event| {
            frames += clock.advance(event.tick - tick);
            tick = event.tick;
            if (event.command == .tempo) clock.setTempo(event.command.tempo);
        }
        return frames + clock.advance(self.end_tick - tick);
    }

    pub fn durationFrames(self: *Source) u64 {
        return self.duration;
    }

    pub fn info(self: *Source) fmt.TrackInfo {
        const title = self.title.slice();
        return .{
            .title = if (title.len != 0) title else null,
            .title_embedded = title.len != 0,
            .format_name = self.label,
            .system = "OPL2",
            .loop = true,
        };
    }

    pub fn playhead(self: *Source) view.Playhead {
        return .{ .tick = self.now, .tempo = self.clock.tempo, .last_instrument = self.last_program, .flags = .{ .has_tick = true, .has_tempo = true } };
    }

    pub fn sequenceState(self: *Source) view.SequenceStateBank {
        var bank = view.SequenceStateBank{ .channels = self.trackCount() };
        for (0..self.trackCount()) |i| {
            const voice: u8 = @intCast(i);
            const drum = self.driver.drum(voice);
            const keyed = self.driver.sounding(voice);
            const opl_voice = if (drum) |d| d.oplVoice() else voice;
            bank.slots[i] = .{ .program = self.programs[i], .note = self.keys[i], .keyed = keyed, .bend = self.bends[i], .opl_voice = opl_voice };
            if (!keyed) continue;
            bank.voices[bank.voice_count] = .{ .channel = voice, .program = self.programs[i], .note = self.keys[i], .velocity = self.volumes[i], .opl_voice = opl_voice, .kind = if (drum != null) .drum else .fm, .keyed = true };
            bank.voice_count += 1;
        }
        return bank;
    }

    pub fn sequenceView(self: *Source) view.SequenceView {
        return .init(self, .{
            .kind = .linear_midi,
            .track_count = self.trackCount(),
            .channel_count = self.trackCount(),
            .tick_rate = @max(1, self.clock.perMinute() / 60),
            .length_ticks = self.end_tick,
            .event_count = @intCast(self.events.len),
        });
    }

    pub fn instrumentBank(self: *Source) view.InstrumentBank {
        const built_in: u16 = if (self.driver.rhythm) built_in_names.len else 1;
        return .init(self, .{
            .count = self.timbreCount() + built_in,
        });
    }

    pub fn deinit(self: *Source, gpa: std.mem.Allocator) void {
        gpa.free(self.events);
        if (self.timbres) |timbres| gpa.free(timbres);
        gpa.destroy(self);
    }

    pub fn trackAt(self: *Source, index: u16) view.SequenceTrack {
        if (index >= self.trackCount()) return .{};
        const voice: u8 = @intCast(index);
        const drum = self.driver.drum(voice);
        return .{
            .name = if (drum) |d| d.label() else "",
            .channel = voice,
            .program = self.programs[voice],
            .kind = if (drum != null) .drum else .melodic,
            .in_use = self.used[voice],
        };
    }

    pub fn eventAt(self: *Source, index: u32) view.SequenceEvent {
        if (index >= self.events.len) return .{};
        const event = self.events[index];
        var out = view.SequenceEvent{ .tick = event.tick, .instr_index = index, .track = event.voice, .channel = event.voice };
        switch (event.command) {
            .note_on => |note| {
                out.kind = .note_on;
                out.payload = .{ .note = .{ .note = note.key, .velocity = note.velocity } };
            },
            .note_off => |key| {
                out.kind = .note_off;
                out.payload = .{ .note = .{ .note = key, .velocity = 0 } };
            },
            .volume => |volume| {
                out.kind = .control;
                out.payload = .{ .control = .{ .cc = 7, .value = volume } };
            },
            .program => |program| {
                out.kind = .program;
                out.payload = .{ .program = program };
            },
            .pitch_bend => |value| {
                out.kind = .pitch_bend;
                out.payload = .{ .pitch_bend = value };
            },
            .tempo => |tempo| {
                out.track = view.sequence_unassigned;
                out.kind = .tempo;
                out.payload = .{ .tempo = tempo };
            },
        }
        return out;
    }

    pub fn instrumentAt(self: *Source, index: u16) view.InstrumentInfo {
        const count = self.timbreCount();
        if (index < count) {
            const timbre = &self.timbres.?[index];
            return .{ .name = timbre.name.slice(), .patch = if (timbre.patch) |patch| .{ .opl_2op = patch } else .empty };
        }
        const slot = index - count;
        if (slot >= built_in_names.len or (slot > 0 and !self.driver.rhythm)) return .{};
        const patch = if (slot == 0) piano else drum_kit.get(@fromBackingInt(@intCast(slot - 1)));
        return .{ .name = built_in_names[slot], .patch = .{ .opl_2op = patch } };
    }
};

fn nameForExt(ext: []const u8) []const u8 {
    if (std.ascii.eqlIgnoreCase(ext, ".mdy")) return "MDY";
    if (std.ascii.eqlIgnoreCase(ext, ".ims")) return "IMS";
    return format_name;
}

pub fn labelForPath(path: []const u8) []const u8 {
    return nameForExt(fmt.extensionOf(path));
}

pub fn load(gpa: std.mem.Allocator, data: []const u8, ctx: fmt.LoadContext) !?fmt.MusicSource {
    const header = Header.parse(data) orelse return null;
    if (header.basic_tempo == 0) return error.InvalidMus;
    const timbres = try readTimbres(gpa, header, ctx);
    errdefer if (timbres) |t| gpa.free(t);
    var parser = Parser.init(header);
    defer parser.events.deinit(gpa);
    try parser.run(gpa);
    const events = try parser.events.toOwnedSlice(gpa);
    errdefer gpa.free(events);
    const self = try gpa.create(Source);
    self.* = .{
        .events = events,
        .end_tick = parser.tick,
        .timbres = timbres,
        .title = .parse(header.title, header.textEncoding()),
        .label = nameForExt(ctx.ext),
        .used = parser.used,
        .driver = Driver.init(ctx.chip, header.rhythm, header.pitch_range),
        .clock = .{ .ticks_per_beat = header.ticks_per_beat, .tempo = header.basic_tempo, .sample_rate = ctx.sample_rate },
    };
    for (&self.programs, 0..) |*program, voice| program.* = self.defaultProgram(@intCast(voice));
    self.duration = self.passFrames();
    return fmt.MusicSource.init(self, visualizer_name);
}

// --- tests -------------------------------------------------------------------

const RegRec = struct {
    regs: [256]u8 = @splat(0),
    writes: [256]struct { reg: u16, value: u8 } = undefined,
    count: usize = 0,

    fn write(ptr: *anyopaque, reg: u16, value: u8) void {
        const self: *@This() = @ptrCast(@alignCast(ptr));
        if (reg < self.regs.len) self.regs[reg] = value;
        if (self.count < self.writes.len) self.writes[self.count] = .{ .reg = reg, .value = value };
        self.count += 1;
    }
    fn flush(_: *anyopaque) void {}
    fn chip(self: *@This()) fmt.Chip {
        return .{ .ptr = self, .vtable = &.{ .writeReg = write, .flush = flush } };
    }
};

const SongOptions = struct {
    rhythm: bool = false,
    tempo: u16 = 120,
    ticks_per_beat: u8 = 48,
    pitch_range: u8 = 2,
    title: []const u8 = "Test tune",
};

fn testSong(buf: []u8, options: SongOptions, music: []const u8, tail: []const u8) []const u8 {
    @memset(buf[0..header_len], 0);
    buf[0] = 1;
    @memcpy(buf[6..][0..options.title.len], options.title);
    buf[36] = options.ticks_per_beat;
    buf[37] = 4;
    std.mem.writeInt(u32, buf[38..42], 1000, .little);
    std.mem.writeInt(u32, buf[42..46], @intCast(music.len), .little);
    std.mem.writeInt(u32, buf[46..50], 1, .little);
    buf[58] = @intFromBool(options.rhythm);
    buf[59] = options.pitch_range;
    std.mem.writeInt(u16, buf[60..62], options.tempo, .little);
    @memcpy(buf[header_len..][0..music.len], music);
    @memcpy(buf[header_len + music.len ..][0..tail.len], tail);
    return buf[0 .. header_len + music.len + tail.len];
}

fn testParams(feedback: u8, modulator_level: u8, carrier_mult: u8) [timbre_params]u8 {
    var params: [timbre_params]u8 = @splat(0);
    params[1] = 1;
    params[2] = feedback;
    params[3] = 15;
    params[8] = modulator_level;
    params[12] = 1;
    params[13 + 1] = carrier_mult;
    params[13 + 3] = 15;
    return params;
}

fn testSnd(buf: []u8, name: []const u8, params: [timbre_params]u8) []const u8 {
    @memset(buf, 0);
    buf[0] = 1;
    std.mem.writeInt(u16, buf[2..4], 1, .little);
    std.mem.writeInt(u16, buf[4..6], snd_header_len + timbre_name_len, .little);
    @memcpy(buf[snd_header_len..][0..name.len], name);
    for (params, 0..) |param, i| buf[snd_header_len + timbre_name_len + i * 2] = param;
    return buf[0 .. snd_header_len + timbre_name_len + snd_record_len];
}

fn testBnk(buf: []u8, names: []const []const u8, params: []const [timbre_params]u8) []const u8 {
    @memset(buf, 0);
    @memcpy(buf[2..8], "ADLIB-");
    std.mem.writeInt(u16, buf[8..10], @intCast(names.len), .little);
    std.mem.writeInt(u16, buf[10..12], @intCast(names.len), .little);
    std.mem.writeInt(u32, buf[12..16], bnk_header_len, .little);
    const records = bnk_header_len + names.len * bnk_name_len;
    std.mem.writeInt(u32, buf[16..20], @intCast(records), .little);
    for (names, params, 0..) |name, record, i| {
        const entry = buf[bnk_header_len + i * bnk_name_len ..][0..bnk_name_len];
        std.mem.writeInt(u16, entry[0..2], @intCast(i), .little);
        entry[2] = 1;
        @memcpy(entry[3..][0..name.len], name);
        @memcpy(buf[records + i * bnk_record_len + 2 ..][0..timbre_params], &record);
    }
    return buf[0 .. records + names.len * bnk_record_len];
}

test "MUS declines foreign files and rejects a zero tempo" {
    const gpa = std.testing.allocator;
    var buf: [128]u8 = undefined;
    const doom = "MUS\x1a" ++ @as([80]u8, @splat(0));
    try std.testing.expect(try load(gpa, doom, .{ .sample_rate = 9600, .chip = fmt.noop_chip }) == null);
    const song = testSong(&buf, .{}, &.{ 0, 0xfc }, "");
    try std.testing.expect(try load(gpa, song[0 .. song.len - 1], .{ .sample_rate = 9600, .chip = fmt.noop_chip }) == null);
    const silent = testSong(&buf, .{ .tempo = 0 }, &.{ 0, 0xfc }, "");
    try std.testing.expectError(error.InvalidMus, load(gpa, silent, .{ .sample_rate = 9600, .chip = fmt.noop_chip }));
}

test "MUS asks for SND banks and IMPlay songs ask for BNK banks" {
    const gpa = std.testing.allocator;
    var buf: [128]u8 = undefined;
    const mus = testSong(&buf, .{}, &.{ 0, 0xfc }, "");
    const snd = try resourceRequests(gpa, "music/song.mus", mus);
    defer {
        for (snd) |request| request.deinit(gpa);
        gpa.free(snd);
    }
    try std.testing.expectEqual(@as(usize, 1), snd.len);
    try std.testing.expectEqualStrings("mus.timbres", snd[0].name);
    try std.testing.expect(snd[0].on_failure == .ignore);
    try std.testing.expectEqual(@as(usize, 12), snd[0].paths.len);
    try std.testing.expectEqualStrings("music/song.snd", snd[0].paths[0]);
    try std.testing.expectEqualStrings("music/TIMBRES.TBR", snd[0].paths[11]);

    const ims = testSong(&buf, .{}, &.{ 0, 0xfc }, &.{ 0x77, 0x77, 0, 0 });
    const bnk = try resourceRequests(gpa, "music/song.ims", ims);
    defer {
        for (bnk) |request| request.deinit(gpa);
        gpa.free(bnk);
    }
    try std.testing.expectEqual(@as(usize, 3), bnk.len);
    try std.testing.expectEqualStrings("music/song.bnk", bnk[0].paths[0]);
    try std.testing.expectEqualStrings("music/IMPLAY.BNK", bnk[1].paths[1]);
    try std.testing.expectEqualStrings("music/standard.bnk", bnk[2].paths[0]);

    const other = try resourceRequests(gpa, "doom.mus", "MUS\x1a");
    defer gpa.free(other);
    try std.testing.expectEqual(@as(usize, 0), other.len);
}

test "MUS plays SND timbres through the AdLib driver" {
    const gpa = std.testing.allocator;
    var song_buf: [128]u8 = undefined;
    var bank_buf: [128]u8 = undefined;
    const bank = testSnd(&bank_buf, "PIANO1", testParams(5, 20, 2));
    const song = testSong(&song_buf, .{}, &.{ 0, 0xc0, 0, 0, 0x90, 60, 100, 10, 0x80, 60, 0, 5, 0xfc }, "");
    var rec: RegRec = .{};
    const src = (try load(gpa, song, .{ .sample_rate = 9600, .chip = rec.chip(), .ext = ".mus", .resources = &.{.{ .name = "mus.timbres", .data = bank }} })).?;
    defer src.deinit(gpa);
    try std.testing.expectEqual(@as(u8, 0x20), rec.regs[0x01]);
    try std.testing.expectEqual(@as(u8, 0x06), rec.regs[0xc0]);

    try std.testing.expectEqual(@as(u64, 1000), src.step(rec.chip()).frames);
    try std.testing.expectEqual(@as(u8, 0x0a), rec.regs[0xc0]);
    try std.testing.expectEqual(@as(u8, 0x14), rec.regs[0x40]);
    try std.testing.expectEqual(@as(u8, 0x02), rec.regs[0x23]);
    try std.testing.expectEqual(@as(u8, 0x0d), rec.regs[0x43]);
    try std.testing.expectEqual(@as(u8, 0x57), rec.regs[0xa0]);
    try std.testing.expectEqual(@as(u8, 0x31), rec.regs[0xb0]);
    try std.testing.expect(src.sequenceState().?.slots[0].keyed);

    try std.testing.expectEqual(@as(u64, 500), src.step(rec.chip()).frames);
    try std.testing.expectEqual(@as(u8, 0x11), rec.regs[0xb0]);
    try std.testing.expect(!src.sequenceState().?.slots[0].keyed);
    try std.testing.expect(src.step(rec.chip()).done);
    try std.testing.expectEqual(@as(u64, 100), src.step(rec.chip()).frames);

    try std.testing.expectEqual(@as(?u64, 1500), src.durationFrames());
    try std.testing.expectEqualStrings("Test tune", src.info().title.?);
    const bank_view = src.views().instruments.?;
    try std.testing.expectEqual(@as(u16, 2), bank_view.count);
    try std.testing.expectEqualStrings("PIANO1", bank_view.get(bank_view.ctx, 0).name);
    try std.testing.expectEqualStrings("Default piano", bank_view.get(bank_view.ctx, 1).name);
}

test "MUS rejects a malformed SND bank and plays the default piano without one" {
    const gpa = std.testing.allocator;
    var song_buf: [128]u8 = undefined;
    const song = testSong(&song_buf, .{}, &.{ 0, 0xc0, 3, 0, 0x90, 60, 127, 5, 0xfc }, "");
    try std.testing.expectError(error.InvalidMusBank, load(gpa, song, .{ .sample_rate = 9600, .chip = fmt.noop_chip, .resources = &.{.{ .name = "mus.timbres", .data = "\x01\x00\x01\x00" }} }));
    var rec: RegRec = .{};
    const src = (try load(gpa, song, .{ .sample_rate = 9600, .chip = rec.chip() })).?;
    defer src.deinit(gpa);
    _ = src.step(rec.chip());
    try std.testing.expectEqual(@as(u8, 0x06), rec.regs[0xc0]);
    try std.testing.expectEqual(@as(u8, 0x31), rec.regs[0xb0]);
    try std.testing.expectEqual(@as(u16, 1), src.views().instruments.?.count);
}

test "IMPlay songs take each timbre from the first bank that holds it" {
    const gpa = std.testing.allocator;
    var song_buf: [160]u8 = undefined;
    var song_bank_buf: [128]u8 = undefined;
    var standard_buf: [160]u8 = undefined;
    const song_bank = testBnk(&song_bank_buf, &.{"BASS"}, &.{testParams(3, 0, 1)});
    const standard = testBnk(&standard_buf, &.{ "bass", "piano1" }, &.{ testParams(1, 0, 1), testParams(6, 0, 1) });
    const names = [_]u8{ 0x77, 0x77, 3, 0 } ++ "PIANO1\x00\x00\x00".* ++ "BASS\x00\x00\x00\x00\x00".* ++ "LOST\x00\x00\x00\x00\x00".*;
    const music = [_]u8{ 0, 0xc0, 0, 0, 0xc1, 1, 0, 0xc2, 2, 0, 0x90, 60, 100, 4, 0x80, 62, 90, 4, 0xfc };
    const song = testSong(&song_buf, .{}, &music, &names);
    var rec: RegRec = .{};
    const src = (try load(gpa, song, .{ .sample_rate = 9600, .chip = rec.chip(), .ext = ".ims", .resources = &.{
        .{ .name = "mus.song_bank", .data = song_bank },
        .{ .name = "mus.standard_bank", .data = standard },
    } })).?;
    defer src.deinit(gpa);
    _ = src.step(rec.chip());
    try std.testing.expectEqual(@as(u8, 0x0c), rec.regs[0xc0]);
    try std.testing.expectEqual(@as(u8, 0x06), rec.regs[0xc1]);
    try std.testing.expectEqual(@as(u8, 0x06), rec.regs[0xc2]);
    try std.testing.expectEqual(@as(u8, 0x31), rec.regs[0xb0]);
    _ = src.step(rec.chip());
    try std.testing.expectEqual(@as(u8, 0x31), rec.regs[0xb0]);
    try std.testing.expectEqual(@as(u8, 0x81), rec.regs[0xa0]);
    try std.testing.expect(src.sequenceState().?.slots[0].keyed);
    try std.testing.expectEqualStrings("IMS", src.info().format_name);
    const bank_view = src.views().instruments.?;
    try std.testing.expectEqualStrings("LOST", bank_view.get(bank_view.ctx, 2).name);
    try std.testing.expect(bank_view.get(bank_view.ctx, 2).patch == .empty);
    try std.testing.expectEqual(@as(u16, 3), src.sequenceState().?.slots[2].program);
}

test "IMPlay rejects a matching bank record past the end of the file" {
    var buf: [128]u8 = undefined;
    const bank = testBnk(&buf, &.{ "BASS", "PIANO" }, &.{ testParams(1, 0, 1), testParams(2, 0, 1) });
    std.mem.writeInt(u32, buf[16..20], std.math.maxInt(u32), .little);
    try std.testing.expectError(error.InvalidMusBank, readImsTimbres(std.testing.allocator, "PIANO\x00\x00\x00\x00", .{
        .sample_rate = 44100,
        .chip = fmt.noop_chip,
        .resources = &.{.{ .name = "mus.standard_bank", .data = bank }},
    }));
}

test "IMPlay titles decode Johab Hangul while MUS titles stay CP437" {
    const gpa = std.testing.allocator;
    var buf: [128]u8 = undefined;
    const title = "\xac\x61\x9c\x77\xd0\x69\xae\x81\x9d\xa2 - \xa6\x81\xd1\xc9\xdb\x42";
    const ims = testSong(&buf, .{ .title = title }, &.{ 0, stop_byte }, &.{ 0x77, 0x77, 0, 0 });
    const korean = (try load(gpa, ims, .{ .sample_rate = 9600, .chip = fmt.noop_chip, .ext = ".ims" })).?;
    defer korean.deinit(gpa);
    try std.testing.expectEqualStrings("사랑할수록 - 부활\u{fffd}", korean.info().title.?);
    const mus = testSong(&buf, .{ .title = "Caf\x82" }, &.{ 0, stop_byte }, "");
    const plain = (try load(gpa, mus, .{ .sample_rate = 9600, .chip = fmt.noop_chip })).?;
    defer plain.deinit(gpa);
    try std.testing.expectEqualStrings("Café", plain.info().title.?);
}

test "MUS rhythm mode strikes drums through the BD register" {
    const gpa = std.testing.allocator;
    var song_buf: [128]u8 = undefined;
    const song = testSong(&song_buf, .{ .rhythm = true }, &.{ 0, 0x96, 60, 127, 0, 0x98, 48, 127, 3, 0x86, 60, 0, 1, 0xfc }, "");
    var rec: RegRec = .{};
    const src = (try load(gpa, song, .{ .sample_rate = 9600, .chip = rec.chip() })).?;
    defer src.deinit(gpa);
    try std.testing.expectEqual(@as(u8, 0x20), rec.regs[0xbd]);
    try std.testing.expectEqual(@as(u8, 0x09), rec.regs[0xb8]);
    try std.testing.expectEqual(@as(u8, 0x0a), rec.regs[0xb7]);
    _ = src.step(rec.chip());
    try std.testing.expectEqual(@as(u8, 0x34), rec.regs[0xbd]);
    try std.testing.expectEqual(@as(u8, 0x57), rec.regs[0xa6]);
    try std.testing.expectEqual(@as(u8, 0x11), rec.regs[0xb6]);
    try std.testing.expectEqual(@as(u8, 0x0d), rec.regs[0xb8]);
    const state = src.sequenceState().?;
    try std.testing.expectEqual(@as(u16, 11), state.channels);
    try std.testing.expectEqual(@as(u16, 2), state.voice_count);
    try std.testing.expectEqual(@as(u8, 8), state.slots[8].opl_voice);
    _ = src.step(rec.chip());
    try std.testing.expectEqual(@as(u8, 0x24), rec.regs[0xbd]);
    const sequence = src.views().sequence.?;
    try std.testing.expectEqualStrings("Bass drum", sequence.track(sequence.ctx, 6).name);
    try std.testing.expect(!sequence.track(sequence.ctx, 9).in_use);
}

test "MUS pitch bends round down to 25 steps per semitone of the header range" {
    const gpa = std.testing.allocator;
    var song_buf: [128]u8 = undefined;
    const song = testSong(&song_buf, .{}, &.{ 0, 0x90, 60, 127, 2, 0xe0, 0x7f, 0x7f, 2, 0xe0, 1, 0x20, 2, 0xfc }, "");
    var rec: RegRec = .{};
    const src = (try load(gpa, song, .{ .sample_rate = 9600, .chip = rec.chip() })).?;
    defer src.deinit(gpa);
    try std.testing.expectEqual(@as(u16, 385), fnum_table[24][1]);
    try std.testing.expectEqual(@as(u16, 343), fnum_table[0][0]);
    try std.testing.expectEqual(@as(u16, 344), fnum_table[1][0]);
    _ = src.step(rec.chip());
    _ = src.step(rec.chip());
    try std.testing.expectEqual(@as(u8, 0x81), rec.regs[0xa0]);
    try std.testing.expectEqual(@as(u8, 0x31), rec.regs[0xb0]);
    _ = src.step(rec.chip());
    try std.testing.expectEqual(@as(u8, 0x8a), rec.regs[0xa0]);
    try std.testing.expectEqual(@as(u8, 0x2e), rec.regs[0xb0]);
    try std.testing.expectEqual(@as(u16, 0x1001), src.sequenceState().?.slots[0].bend);
}

test "IMPlay resolves only timbres addressable by a program byte" {
    const gpa = std.testing.allocator;
    const names = try gpa.alloc(u8, std.math.maxInt(u16) * timbre_name_len);
    defer gpa.free(names);
    @memset(names, 0);
    @memcpy(names[255 * timbre_name_len ..][0..4], "Last");
    const timbres = try readImsTimbres(gpa, names, .{ .sample_rate = 44100, .chip = fmt.noop_chip });
    defer gpa.free(timbres);
    try std.testing.expectEqual(@as(usize, 256), timbres.len);
    try std.testing.expectEqualStrings("Last", timbres[255].name.slice());
}

test "MUS requires a complete tempo SysEx before changing the clock" {
    const gpa = std.testing.allocator;
    for ([_][]const u8{ "\x7f\x00\x02\x40", "\x7f\x00\x02\x40\x00\xf7", "\x7f\x00\x02\xf7" }) |message| {
        var parser = Parser{ .music = message, .basic_tempo = 100, .tempo = 100, .ticks_per_beat = 30, .voices = 9, .ims = false };
        defer parser.events.deinit(gpa);
        try std.testing.expectEqual(message[message.len - 1] == eox_byte, try parser.sysex(gpa));
        try std.testing.expectEqual(@as(u16, 100), parser.tempo);
        try std.testing.expectEqual(@as(usize, 0), parser.events.items.len);
    }
}

test "MUS tempo SysEx rescales the clock and the duration matches stepping" {
    const gpa = std.testing.allocator;
    var song_buf: [128]u8 = undefined;
    const music = [_]u8{ 3, 0x90, 60, 100, 7, 0xf0, 0x7f, 0x00, 2, 64, 0xf7, 0, 0x80, 60, 0, 9, 0xf0, 1, 2, 0xf7, 13, 0xfc };
    const song = testSong(&song_buf, .{ .tempo = 100, .ticks_per_beat = 30 }, &music, "");
    const src = (try load(gpa, song, .{ .sample_rate = 44100, .chip = fmt.noop_chip })).?;
    defer src.deinit(gpa);
    const probe = (try load(gpa, song, .{ .sample_rate = 44100, .chip = fmt.noop_chip })).?;
    defer probe.deinit(gpa);
    try std.testing.expectEqual(fmt.measureByStepping(probe, fmt.noop_chip, 44100), src.durationFrames());
    try std.testing.expectEqual(@as(u64, 2 * 882), src.step(fmt.noop_chip).frames);
    try std.testing.expectEqual(@as(u64, 7 * 882), src.step(fmt.noop_chip).frames);
    try std.testing.expectEqual(@as(u64, 22 * 60 * 44100 / 7500), src.step(fmt.noop_chip).frames);
    try std.testing.expectEqual(@as(u16, 250), src.playhead().?.tempo);
    try std.testing.expectEqual(@as(u32, 10), src.playhead().?.tick);
    const sequence = src.views().sequence.?;
    try std.testing.expectEqual(@as(u32, 3), sequence.event_count);
    try std.testing.expectEqual(view.sequence_unassigned, sequence.eventAt.?(sequence.ctx, 1).track);
    var events: [8]view.SequenceEvent = undefined;
    const range = sequence.readTicks(10, 11, &events);
    try std.testing.expectEqual(@as(u32, 2), range.total_in_range);
    try std.testing.expectEqual(view.SequenceEventKind.note_off, events[1].kind);
}

test "MUS caps long delays at ten seconds of the current tempo" {
    const gpa = std.testing.allocator;
    var song_buf: [128]u8 = undefined;
    const song = testSong(&song_buf, .{ .tempo = 60, .ticks_per_beat = 1 }, &.{ 0xf8, 0xf8, 0x10, 0xfc }, "");
    const src = (try load(gpa, song, .{ .sample_rate = 100, .chip = fmt.noop_chip })).?;
    defer src.deinit(gpa);
    try std.testing.expectEqual(@as(u32, 10), src.views().sequence.?.length_ticks);
}

test "MUS running status reuses the last command and bad status bytes resync" {
    const gpa = std.testing.allocator;
    var song_buf: [128]u8 = undefined;
    const music = [_]u8{ 0, 0x91, 60, 100, 0, 62, 90, 4, 0xf5, 1, 2, 0x81, 0x95, 67, 100, 4, 0xfc };
    const song = testSong(&song_buf, .{}, &music, "");
    const src = (try load(gpa, song, .{ .sample_rate = 9600, .chip = fmt.noop_chip })).?;
    defer src.deinit(gpa);
    const sequence = src.views().sequence.?;
    try std.testing.expectEqual(@as(u32, 3), sequence.event_count);
    try std.testing.expectEqual(@as(u8, 62), sequence.eventAt.?(sequence.ctx, 1).payload.note.note);
    const resumed = sequence.eventAt.?(sequence.ctx, 2);
    try std.testing.expectEqual(@as(u16, 5), resumed.track);
    try std.testing.expectEqual(@as(u32, 1 + 4 + 0x81), resumed.tick);
}

test "MUS yields before the step budget on dense ticks" {
    const gpa = std.testing.allocator;
    const music = try gpa.alloc(u8, 5 + 2 * max_events_per_step);
    defer gpa.free(music);
    music[0] = 0;
    music[1] = 0xa0;
    for (0..max_events_per_step + 1) |i| music[2 + 2 * i] = @intCast(i % 100);
    for (0..max_events_per_step) |i| music[3 + 2 * i] = 0;
    music[music.len - 2] = 4;
    music[music.len - 1] = 0xfc;
    const buf = try gpa.alloc(u8, header_len + music.len);
    defer gpa.free(buf);
    const song = testSong(buf, .{}, music, "");
    const src = (try load(gpa, song, .{ .sample_rate = 9600, .chip = fmt.noop_chip })).?;
    defer src.deinit(gpa);
    const first = src.step(fmt.noop_chip);
    try std.testing.expectEqual(@as(u64, 0), first.frames);
    try std.testing.expect(!first.done);
    try std.testing.expectEqual(@as(u64, 400), src.step(fmt.noop_chip).frames);
}

test "MUS playlist labels follow the path extension" {
    try std.testing.expectEqualStrings("MUS", labelForPath("tune.mus"));
    try std.testing.expectEqualStrings("MDY", labelForPath("tune.MDY"));
    try std.testing.expectEqualStrings("IMS", labelForPath("http://x/SONG.IMS"));
}
