//
// Copyright (c) 2026 Bitdancer (github.com/RealBitdancer).
// SPDX-License-Identifier: MIT
//

const std = @import("std");
const fmt = @import("../format.zig");
const view = @import("../view.zig");
const protrack = @import("../protrack.zig");

pub const format_name = "CFF";
pub const invalid_file = fmt.invalidFile(error.InvalidCff, "BoomTracker");
pub const extensions = &.{".cff"};
pub const visualizer_name = protrack.visualizer_name;
pub const view_caps = view.ViewCaps.forSource(Source);
pub const format = fmt.Format.init(@This());

const channel_count = protrack.channel_count;
const rows = protrack.rows_per_pattern;
const signature = "<CUD-FM-File>\x1a\xde\xe0";
const postcard = "CUD-FM-File - SEND A POSTCARD -";
const packed_signature = "YsComp\x07CUD1997\x1a\x04";
const file_header_len = 32;
const instrument_count = 47;
const name_len = 20;
const text_len = 20;
const max_patterns = 36;
const order_capacity = 64;
const order_end = 0x80;
const event_len = 3;
const pattern_len = rows * channel_count * event_len;
const key_off_event = 0x6d;
const default_tempo = 0x7d;
const tempo_limit = 16;

const notes = view.standard_fnum_notes;
const Registers = protrack.CarrierFirstPatch;

const Instrument = extern struct {
    registers: Registers,
    name: [name_len]u8,
};

const Module = extern struct {
    instruments: [instrument_count]Instrument,
    pattern_count: u8,
    postcard: [postcard.len]u8,
    author: [text_len]u8,
    title: [text_len]u8,
    order: [order_capacity]u8,
    reserved: u8,

    comptime {
        if (@sizeOf(Module) != 0x669) @compileError("Module must match the on-disk layout");
    }
};

const unpacked_capacity = 0x10000;
const first_entry = 0x104;
const initial_code_length = 9;
const max_code_length = 16;
const max_entry_len = 0xf0;

const Entry = struct { start: u16, len: u8 };

const Unpacker = struct {
    input: []const u8,
    pos: usize = 0,
    bits: u64 = 0,
    bits_left: u6 = 0,
    code_length: u6 = initial_code_length,
    out: [unpacked_capacity]u8 = undefined,
    out_len: usize = 0,
    heap: [unpacked_capacity]u8 = undefined,
    heap_len: usize = 0,
    entries: [unpacked_capacity / 2]Entry = undefined,
    entry_count: usize = 0,
    previous_len: usize = 0,

    fn code(self: *Unpacker, width: u6) u32 {
        while (self.bits_left < width) {
            const byte: u64 = if (self.pos < self.input.len) self.input[self.pos] else 0;
            self.pos += 1;
            self.bits |= byte << self.bits_left;
            self.bits_left += 8;
        }
        const value: u32 = @truncate(self.bits & ((@as(u64, 1) << width) - 1));
        self.bits >>= width;
        self.bits_left -= width;
        return value;
    }

    fn lookup(self: *const Unpacker, value: u32) []const u8 {
        if (value >= first_entry + self.entry_count) return "";
        const entry = self.entries[value - first_entry];
        return self.heap[entry.start..][0..entry.len];
    }

    fn put(self: *Unpacker, bytes: []const u8) error{InvalidCff}!void {
        if (self.out_len + bytes.len > self.out.len) return error.InvalidCff;
        @memcpy(self.out[self.out_len..][0..bytes.len], bytes);
        self.out_len += bytes.len;
    }

    fn expand(self: *Unpacker, prefix: []const u8, suffix: u8) void {
        const len = prefix.len + 1;
        if (len >= max_entry_len or self.heap_len + len + 1 > self.heap.len) return;
        self.entries[self.entry_count] = .{ .start = @intCast(self.heap_len), .len = @intCast(len) };
        @memcpy(self.heap[self.heap_len..][0..prefix.len], prefix);
        self.heap[self.heap_len + prefix.len] = suffix;
        self.entry_count += 1;
        self.heap_len += len + 1;
    }

    fn emit(self: *Unpacker, value: u32, comptime mode: enum { initial, extend }) error{InvalidCff}!void {
        const literal = [1]u8{@truncate(value -% 4)};
        var bytes: []const u8 = if (value < first_entry) &literal else self.lookup(value);
        if (mode == .extend) {
            const previous = self.out[self.out_len - self.previous_len .. self.out_len];
            const next = if (bytes.len != 0) bytes[0] else if (previous.len != 0) previous[0] else 0;
            self.expand(previous, next);
            if (bytes.len == 0) bytes = self.lookup(value);
        }
        try self.put(bytes);
        self.previous_len = bytes.len;
    }

    fn startBlock(self: *Unpacker) error{InvalidCff}!void {
        self.code_length = initial_code_length;
        self.bits = 0;
        self.bits_left = 0;
        self.heap_len = 0;
        self.entry_count = 0;
        try self.emit(self.code(self.code_length), .initial);
    }

    fn repeat(self: *Unpacker) error{InvalidCff}!void {
        const len = self.code(2) + 1;
        const counter = self.code(@as(u6, 4) << @intCast(self.code(2)));
        if (len > self.out_len or counter > unpacked_capacity) return error.InvalidCff;
        const end = self.out_len + @as(usize, counter) * len;
        if (end > unpacked_capacity) return error.InvalidCff;
        while (self.out_len < end) {
            const start = self.out_len - len;
            try self.put(self.out[start..][0..len]);
        }
        try self.emit(self.code(self.code_length), .initial);
    }

    fn run(self: *Unpacker) error{InvalidCff}![]const u8 {
        try self.startBlock();
        while (true) {
            const value = self.code(self.code_length);
            switch (value) {
                0 => return self.out[0..self.out_len],
                1 => try self.startBlock(),
                2 => {
                    self.code_length += 1;
                    if (self.code_length > max_code_length) return error.InvalidCff;
                },
                3 => try self.repeat(),
                else => try self.emit(value, .extend),
            }
        }
    }
};

fn unpack(gpa: std.mem.Allocator, input: []const u8) error{ OutOfMemory, InvalidCff }![]u8 {
    if (!std.mem.startsWith(u8, input, packed_signature)) return error.InvalidCff;
    const unpacker = try gpa.create(Unpacker);
    defer gpa.destroy(unpacker);
    unpacker.* = .{ .input = input[packed_signature.len..] };
    return gpa.dupe(u8, try unpacker.run());
}

const Cell = struct {
    note: u8 = 0,
    letter: u8 = 0,
    param: u8 = 0,
    memory: u8 = 0,

    fn decode(event: [event_len]u8, memory: u8) Cell {
        return .{
            .note = if (event[0] == key_off_event) protrack.key_off else event[0],
            .letter = event[1],
            .param = event[2],
            .memory = memory,
        };
    }

    fn instrument(self: Cell) u8 {
        return if (self.letter == 'I' and self.param < instrument_count) self.param + 1 else 0;
    }

    fn effect(self: Cell) protrack.Effect {
        const param = self.param;
        const memory = self.memory;
        return switch (self.letter) {
            'A' => .{ .speed = @max(param, 1) },
            'B' => .{ .waveform = .{ .carrier = if (param != 0x0f) param else null } },
            'C' => .{ .modulator_volume = @min(protrack.max_level -% param, protrack.max_level) },
            'D' => if (memory & 0x0f != 0) .{ .fine_volume_down = memory & 0x0f } else .{ .fine_volume_up = memory >> 4 },
            'E' => .{ .fine_slide_down = memory },
            'F' => .{ .fine_slide_up = memory },
            'G' => .{ .carrier_volume = @min(protrack.max_level -% param, protrack.max_level) },
            'H' => if (param < tempo_limit) .{ .tempo = default_tempo } else .none,
            'J' => if (memory != 0) .{ .arpeggio = .{ memory >> 4, memory & 0x0f } } else .none,
            'K' => .{ .position_jump = param },
            'L' => .{ .pattern_break = param },
            'M' => .{ .chip_depth = .{ .tremolo = param >> 4 != 0, .vibrato = param & 0x0f != 0 } },
            else => .none,
        };
    }

    pub fn display(self: Cell) view.Cell {
        var out: view.Cell = .{ .note = protrack.noteView(self.note) };
        const instrument_number = self.instrument();
        if (instrument_number != 0) {
            out.instrument = instrument_number;
        } else if (std.ascii.isUpper(self.letter)) {
            out.effects[0] = .{ .cmd = self.letter, .param = self.param };
        }
        return out;
    }
};

fn describe(letter: u8) []const u8 {
    return switch (letter) {
        'A' => "speed",
        'B' => "carrier waveform",
        'C' => "modulator volume",
        'D' => "fine volume slide",
        'E' => "fine pitch down",
        'F' => "fine pitch up",
        'G' => "carrier volume",
        'H' => "tempo",
        'I' => "instrument",
        'J' => "arpeggio",
        'K' => "order jump",
        'L' => "pattern break",
        'M' => "chip tremolo and vibrato",
        else => "",
    };
}

const Tracks = protrack.Tracks(Cell, rows);

fn readPatterns(gpa: std.mem.Allocator, events: []const u8, patterns: u8) error{OutOfMemory}!Tracks {
    var tracks: Tracks = try .allocate(gpa, patterns, channel_count);
    for (0..patterns) |p| {
        const pattern = events[p * pattern_len ..][0..pattern_len];
        for (0..channel_count) |voice| {
            var memory: u8 = 0;
            for (tracks.track(@intCast(p), voice), 0..) |*cell, row| {
                const event = pattern[(row * channel_count + voice) * event_len ..][0..event_len].*;
                if (event[2] != 0) memory = event[2];
                cell.* = .decode(event, memory);
            }
        }
    }
    return tracks;
}

fn orderLen(entries: *const [order_capacity]u8) error{InvalidCff}!u8 {
    for (entries, 0..) |entry, i| {
        if (i != 0 and entry & order_end != 0) return @intCast(i);
        if (entry >= max_patterns) return error.InvalidCff;
    }
    return order_capacity;
}

const Song = struct {
    patches: [instrument_count]protrack.Patch,
    tracks: Tracks,

    pub const config: protrack.Config = .{ .notes = notes, .default_instruments = true };

    pub fn cell(self: *const Song, pattern: u8, voice: u8, row: u16) ?protrack.Cell {
        const stored = self.tracks.cellAt(pattern, voice, row) orelse Cell{};
        return .{ .note = stored.note, .instrument = stored.instrument(), .effect = stored.effect() };
    }

    pub fn instrument(self: *const Song, index: u8) protrack.Instrument {
        return .{ .patch = if (index < instrument_count) self.patches[index] else .{} };
    }
};

const Source = protrack.Source(Song, .{
    .format_name = format_name,
    .instrument_count = instrument_count,
    .name_len = name_len,
    .title_len = text_len,
    .author_len = text_len,
    .max_patterns = max_patterns,
    .lexicon = lexicon,
});

fn lexicon(cmd: u8, _: u16) view.EffectDesc {
    return .{ .text = describe(cmd) };
}

pub fn load(gpa: std.mem.Allocator, data: []const u8, ctx: fmt.LoadContext) !?fmt.MusicSource {
    if (!std.mem.startsWith(u8, data, signature)) return null;
    var r: std.Io.Reader = .fixed(data);
    const header = r.takeArray(file_header_len) catch return error.InvalidCff;
    const size = std.mem.readInt(u16, header[signature.len + 1 ..][0..2], .little);
    const is_packed = header[signature.len + 3] != 0;
    if (size < packed_signature.len) return error.InvalidCff;
    const stored = data[file_header_len..][0..@min(size, data.len - file_header_len)];
    const unpacked = if (is_packed) try unpack(gpa, stored) else null;
    defer if (unpacked) |bytes| gpa.free(bytes);
    const module_bytes = unpacked orelse stored;
    if (module_bytes.len < @sizeOf(Module) + pattern_len) return error.InvalidCff;
    const module = std.mem.bytesAsValue(Module, module_bytes[0..@sizeOf(Module)]);
    if (!std.mem.eql(u8, &module.postcard, postcard)) return error.InvalidCff;
    const patterns = module.pattern_count;
    const events = module_bytes[@sizeOf(Module)..];
    if (patterns == 0 or patterns > max_patterns or @as(usize, patterns) * pattern_len > events.len) return error.InvalidCff;
    const order: protrack.Order = .init(&module.order, try orderLen(&module.order), 0);
    var patches: [instrument_count]protrack.Patch = undefined;
    for (&patches, &module.instruments) |*patch, *ins| patch.* = ins.registers.patch();
    var tracks = try readPatterns(gpa, events, patterns);
    errdefer tracks.deinit(gpa);
    const self = try Source.create(gpa, .{ .patches = patches, .tracks = tracks }, order, patterns, .{
        .sample_rate = ctx.sample_rate,
        .clock = .bpm,
        .tempo = default_tempo,
    }) orelse return error.InvalidCff;
    self.title = .init(&module.title);
    self.author = .init(&module.author);
    for (&self.names, &module.instruments) |*name, *ins| name.* = .init(&ins.name);
    return self.start(ctx.chip);
}

// --- tests -------------------------------------------------------------------

fn padded(comptime len: usize, text: []const u8) [len]u8 {
    var out: [len]u8 = @splat(0);
    @memcpy(out[0..text.len], text);
    return out;
}

const test_registers: Registers = .{
    .character = .{ .carrier = 0x01, .modulator = 0x21 },
    .level = .{ .carrier = 0x45, .modulator = 0x8a },
    .attack_decay = .{ .carrier = 0xf3, .modulator = 0xf2 },
    .sustain_release = .{ .carrier = 0x75, .modulator = 0x74 },
    .connection = 0x06,
    .wave = .{ .carrier = 2, .modulator = 1 },
    .unused = 0,
};

const TestEvent = struct { row: u8, voice: u8 = 0, bytes: [event_len]u8 };

fn testModule(buf: []u8, order: []const u8, events: []const TestEvent) []u8 {
    var module = std.mem.zeroes(Module);
    for (&module.instruments) |*ins| ins.registers = test_registers;
    module.instruments[0].name = padded(name_len, "Boom");
    module.pattern_count = 1;
    module.postcard = postcard.*;
    module.author = padded(text_len, "Riven");
    module.title = padded(text_len, "Sailor");
    @memset(&module.order, 0xff);
    @memcpy(module.order[0..order.len], order);
    const body = buf[file_header_len..][0 .. @sizeOf(Module) + pattern_len];
    @memcpy(body[0..@sizeOf(Module)], std.mem.asBytes(&module));
    const pattern = body[@sizeOf(Module)..];
    @memset(pattern, 0);
    for (events) |e| pattern[(@as(usize, e.row) * channel_count + e.voice) * event_len ..][0..event_len].* = e.bytes;
    @memcpy(buf[0..signature.len], signature);
    buf[signature.len] = 1;
    std.mem.writeInt(u16, buf[signature.len + 1 ..][0..2], @intCast(body.len), .little);
    @memset(buf[signature.len + 3 .. file_header_len], 0);
    return buf[0 .. file_header_len + body.len];
}

test "CFF declines foreign data and rejects broken modules" {
    const gpa = std.testing.allocator;
    const ctx: fmt.LoadContext = .{ .sample_rate = 44100, .chip = fmt.noop_chip };
    var buf: [4096]u8 = undefined;
    try std.testing.expect((try load(gpa, "<CUD-FM-File>", ctx)) == null);
    const good = testModule(&buf, &.{0}, &.{});
    good[file_header_len + 0x5e1] = 'X';
    try std.testing.expectError(error.InvalidCff, load(gpa, good, ctx));
    try std.testing.expectError(error.InvalidCff, load(gpa, testModule(&buf, &.{ 0, 36 }, &.{}), ctx));
    try std.testing.expectError(error.InvalidCff, load(gpa, testModule(&buf, &.{40}, &.{}), ctx));
    const truncated = testModule(&buf, &.{0}, &.{});
    try std.testing.expectError(error.InvalidCff, load(gpa, truncated[0 .. truncated.len - 1], ctx));
}

test "CFF plays default instruments and remembers effect parameters" {
    const gpa = std.testing.allocator;
    var buf: [4096]u8 = undefined;
    var rec: fmt.TestChip = .{};
    const data = testModule(&buf, &.{ 0, 1 }, &.{
        .{ .row = 0, .bytes = .{ 49, 'F', 0x02 } },
        .{ .row = 1, .bytes = .{ 0, 'F', 0 } },
        .{ .row = 2, .bytes = .{ 0, 'G', 0x10 } },
        .{ .row = 3, .bytes = .{ key_off_event, 'I', 3 } },
    });
    const src = (try load(gpa, data, .{ .sample_rate = 44100, .chip = rec.chip() })).?;
    defer src.deinit(gpa);
    try std.testing.expectEqualStrings("Sailor", src.info().title.?);
    try std.testing.expectEqualStrings("Riven", src.info().artist.?);
    try std.testing.expectEqual(@as(u64, 882), src.step(rec.chip()).frames);
    try std.testing.expectEqual(@as(u8, 0x6d), rec.regs[0xa0]);
    try std.testing.expectEqual(@as(u8, 0x45), rec.regs[0x43]);
    for (0..6) |_| _ = src.step(rec.chip());
    try std.testing.expectEqual(@as(u8, 0x6f), rec.regs[0xa0]);
    for (0..6) |_| _ = src.step(rec.chip());
    try std.testing.expectEqual(@as(u8, 0x10 + 0x40), rec.regs[0x43]);
    const pv = src.views().pattern.?;
    try std.testing.expectEqual(2, pv.num_patterns);
    try std.testing.expectEqual(view.Cell{}, pv.cell(pv.ctx, 1, 0, 0));
    try std.testing.expectEqual(@as(?u16, 4), pv.cell(pv.ctx, 0, 3, 0).instrument);
    try std.testing.expect(pv.cell(pv.ctx, 0, 3, 0).note == .off);
    try std.testing.expectEqual(view.Effect{ .cmd = 'F', .param = 0 }, pv.cell(pv.ctx, 0, 1, 0).effects[0]);
    try std.testing.expectEqualStrings("fine pitch up", pv.effectLexicon.?(pv.ctx, 'F', 0).text);
    try std.testing.expectEqual(@as(u16, 2), src.views().order.?.len);
}

test "CFF unpacker expands literals, dictionary strings and runs" {
    const gpa = std.testing.allocator;
    var bits: u64 = 0;
    var width: u6 = 0;
    var packed_buf: [64]u8 = undefined;
    @memcpy(packed_buf[0..packed_signature.len], packed_signature);
    var len: usize = packed_signature.len;
    const codes = [_]struct { u32, u6 }{
        .{ 'A' + 4, 9 },
        .{ 'B' + 4, 9 },
        .{ first_entry, 9 },
        .{ 3, 9 },
        .{ 1, 2 },
        .{ 0, 2 },
        .{ 2, 4 },
        .{ 'C' + 4, 9 },
        .{ 0, 9 },
    };
    for (codes) |c| {
        bits |= @as(u64, c[0]) << width;
        width += c[1];
        while (width >= 8) {
            packed_buf[len] = @truncate(bits);
            len += 1;
            bits >>= 8;
            width -= 8;
        }
    }
    packed_buf[len] = @truncate(bits);
    const out = try unpack(gpa, packed_buf[0 .. len + 1]);
    defer gpa.free(out);
    try std.testing.expectEqualStrings("ABABABABC", out);
    try std.testing.expectError(error.InvalidCff, unpack(gpa, "YsComp"));
}

test "CFF can emit the dictionary entry it is building and keeps earlier entries intact" {
    const gpa = std.testing.allocator;
    const decoder = try gpa.create(Unpacker);
    defer gpa.destroy(decoder);
    decoder.* = .{ .input = "" };
    try decoder.emit('A' + 4, .initial);
    try decoder.emit(first_entry, .extend);
    try decoder.emit('B' + 4, .extend);
    try decoder.emit(first_entry + 1, .extend);
    try decoder.emit(first_entry, .extend);
    try std.testing.expectEqualStrings("AAABAABAA", decoder.out[0..decoder.out_len]);
    try std.testing.expectEqualStrings("AA", decoder.lookup(first_entry));
    try std.testing.expectEqualStrings("AAB", decoder.lookup(first_entry + 1));
    try std.testing.expectEqualStrings("BA", decoder.lookup(first_entry + 2));
    try std.testing.expectEqualStrings("AABA", decoder.lookup(first_entry + 3));
}

test "CFF respects the dictionary and output size limits" {
    const gpa = std.testing.allocator;
    const decoder = try gpa.create(Unpacker);
    defer gpa.destroy(decoder);
    decoder.* = .{ .input = "" };
    try decoder.emit('X' + 4, .initial);
    for (0..max_entry_len - 1) |i| try decoder.emit(first_entry + @as(u32, @intCast(i)), .extend);
    try std.testing.expectEqual(max_entry_len - 2, decoder.entry_count);
    try std.testing.expectEqual(max_entry_len - 1, decoder.lookup(first_entry + max_entry_len - 3).len);
    decoder.heap_len = decoder.heap.len - 1;
    try decoder.emit('Y' + 4, .extend);
    try std.testing.expectEqual(max_entry_len - 2, decoder.entry_count);
    decoder.out_len = decoder.out.len - 1;
    try std.testing.expectError(error.InvalidCff, decoder.emit(first_entry, .initial));
}
