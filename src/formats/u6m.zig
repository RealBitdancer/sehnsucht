//
// Copyright (c) 2026 Bitdancer (github.com/RealBitdancer).
// SPDX-License-Identifier: MIT
//

const std = @import("std");
const fmt = @import("../format.zig");
const fm = @import("../fm.zig");
const view = @import("../view.zig");
const lzw = @import("../lzw.zig");

pub const format_name = "U6M";
pub const invalid_file = fmt.invalidFile(error.InvalidU6m, "Ultima VI music");
pub const extensions = &.{".m"};
pub const visualizer_name = "stream";
pub const view_caps = view.ViewCaps.forSource(Source);
pub const format = fmt.Format.init(@This());

const tick_hz = 60;
const Patch = [11]u8;
const Event = union(enum) {
    voice: struct {
        channel: u8,
        action: enum(u3) { release, attack, legato, carrier, modulator, slide, vibrato, instrument },
        value: u8,
    },
    define: struct { index: u8, patch: Patch },
    fade: struct { channel: u8, period: u8, delta: i8 },
    wait: u8,
};

const Repeat = struct {
    target: usize,
    return_pos: usize,
    remaining: u8,
};

const Program = struct {
    events: []const Event,
    ticks: u64,
    loop_start: usize,
    loop_offset: u32,

    fn parse(gpa: std.mem.Allocator, data: []const u8) !Program {
        var input: std.Io.Reader = .fixed(data);
        var events: std.ArrayList(Event) = .empty;
        defer events.deinit(gpa);
        var defined: [9]bool = @splat(false);
        var calls: [32]Repeat = undefined;
        var depth: usize = 0;
        var ticks: u64 = 0;
        var loop_start: usize = 0;
        var loop_offset: u32 = 0;
        var loop_tick: u64 = 0;
        var span: usize = 0;
        for (0..1 << 20) |_| {
            if (span >= 4096 or events.items.len >= 1 << 18) return error.InvalidU6m;
            span += 1;
            const opcode = try input.takeByte();
            const event: Event = switch (opcode) {
                0x00...0x7f => blk: {
                    const ch = opcode & 15;
                    const value = try input.takeByte();
                    if (ch >= 9) return error.InvalidU6m;
                    if (opcode >= 0x70 and (value >= defined.len or !defined[value])) return error.InvalidU6m;
                    break :blk .{ .voice = .{ .channel = ch, .action = @fromBackingInt(@intCast(opcode >> 4)), .value = value } };
                },
                0x81 => {
                    const count = try input.takeByte();
                    const target = try input.takeInt(u16, .little);
                    if (count == 0 or target >= data.len or depth == calls.len) return error.InvalidU6m;
                    calls[depth] = .{ .target = target, .return_pos = input.seek, .remaining = count };
                    depth += 1;
                    input.seek = target;
                    continue;
                },
                0x82 => blk: {
                    const wait = @max(1, try input.takeByte());
                    span = 0;
                    ticks += wait;
                    break :blk .{ .wait = wait };
                },
                0x83 => blk: {
                    const index = try input.takeByte();
                    if (index >= defined.len) return error.InvalidU6m;
                    defined[index] = true;
                    break :blk .{ .define = .{ .index = index, .patch = (try input.takeArray(11)).* } };
                },
                0x85, 0x86 => blk: {
                    const value = try input.takeByte();
                    if (value >> 4 >= 9) return error.InvalidU6m;
                    break :blk .{ .fade = .{
                        .channel = value >> 4,
                        .period = (value & 15) + 1,
                        .delta = if (opcode == 0x85) 1 else -1,
                    } };
                },
                0xe0...0xef => {
                    if (depth != 0) return error.InvalidU6m;
                    loop_start = events.items.len;
                    loop_offset = @intCast(input.seek);
                    loop_tick = ticks;
                    continue;
                },
                0xf0...0xff => {
                    if (depth == 0) {
                        if (ticks == loop_tick) return error.InvalidU6m;
                        return .{
                            .events = try events.toOwnedSlice(gpa),
                            .ticks = ticks,
                            .loop_start = loop_start,
                            .loop_offset = loop_offset,
                        };
                    }
                    const call = &calls[depth - 1];
                    call.remaining -= 1;
                    if (call.remaining == 0) {
                        input.seek = call.return_pos;
                        depth -= 1;
                    } else input.seek = call.target;
                    continue;
                },
                else => return error.InvalidU6m,
            };
            try events.append(gpa, event);
        }
        return error.InvalidU6m;
    }
};

fn frequency(value: u8) u16 {
    const fnums = [_]u16{
        0, 344, 386, 432, 460, 515, 577, 646,
        0, 362, 406, 455, 484, 542, 607, 680,
        0, 327, 366, 410, 437, 489, 548, 614,
    };
    const key = value & 31;
    const block: u16 = value >> 5;
    return (block << 10) | (if (key < fnums.len) fnums[key] else 0);
}

fn writePitch(chip: fmt.Chip, ch: u8, pitch: u16) void {
    chip.writeReg(0xa0 + ch, @truncate(pitch));
    chip.writeReg(0xb0 + ch, @truncate(pitch >> 8));
}

fn writePatch(chip: fmt.Chip, ch: u8, patch: Patch) void {
    const offset = fm.operatorOffset(ch);
    const registers = [_]u16{ 0x20, 0x40, 0x60, 0x80, 0xe0 };
    for (registers, patch[0..5]) |reg, value| chip.writeReg(reg + offset, value);
    for (registers, patch[5..10]) |reg, value| chip.writeReg(reg + offset + 3, value);
    chip.writeReg(0xc0 + ch, patch[10]);
}

const Vibrato = struct {
    limit: u8 = 0,
    depth: u8 = 0,
    position: u8 = 0,
    falling: bool = false,

    fn next(self: *Vibrato) i16 {
        if (self.limit == 0) return 0;
        if (self.position == 0) self.falling = false;
        if (self.position >= self.limit) self.falling = true;
        if (self.falling) self.position -= 1 else self.position += 1;
        return (@as(i16, self.position) - (self.limit >> 1)) * self.depth;
    }
};

const Fade = struct { period: u8, remaining: u8, delta: i8 };
const Voice = struct {
    pitch: u16 = 0,
    slide: i8 = 0,
    vibrato: Vibrato = .{},
    level: u8 = 0,
    fade: ?Fade = null,

    fn advance(self: *Voice, chip: fmt.Chip, channel: u8) void {
        if (self.slide != 0) {
            self.pitch +%= @bitCast(@as(i16, self.slide));
            writePitch(chip, channel, self.pitch);
        } else if (self.pitch & 0x2000 != 0 and self.vibrato.depth != 0) {
            writePitch(chip, channel, self.pitch +% @as(u16, @bitCast(self.vibrato.next())));
        }
        if (self.fade) |*fade| {
            fade.remaining -= 1;
            if (fade.remaining != 0) return;
            fade.remaining = fade.period;
            const next = @as(i16, self.level) + fade.delta;
            self.level = @intCast(std.math.clamp(next, 0, 63));
            if (next != self.level) self.fade = null;
            chip.writeReg(0x43 + fm.operatorOffset(channel), self.level);
        }
    }
};

const Source = struct {
    program: Program,
    sample_rate: u32,
    fraction: u32 = 0,
    instruments: [9]Patch = @splat(@splat(0)),
    voices: [9]Voice = @splat(.{}),
    index: usize = 0,
    wait: u8 = 0,

    fn apply(self: *Source, chip: fmt.Chip, event: Event) void {
        switch (event) {
            .define => |ins| self.instruments[ins.index] = ins.patch,
            .fade => |f| self.voices[f.channel].fade = .{ .period = f.period, .remaining = f.period, .delta = f.delta },
            .wait => |ticks| self.wait = ticks,
            .voice => |cmd| {
                const ch = cmd.channel;
                const voice = &self.voices[ch];
                switch (cmd.action) {
                    .attack, .legato, .release => {
                        const freq = frequency(cmd.value);
                        if (cmd.action == .attack) {
                            voice.vibrato.position = 0;
                            voice.vibrato.falling = false;
                            writePitch(chip, ch, freq);
                        }
                        voice.pitch = if (cmd.action == .release) freq else freq | 0x2000;
                        writePitch(chip, ch, voice.pitch);
                    },
                    .carrier => {
                        voice.fade = null;
                        voice.level = cmd.value;
                        chip.writeReg(0x43 + fm.operatorOffset(ch), cmd.value);
                    },
                    .modulator => chip.writeReg(0x40 + fm.operatorOffset(ch), cmd.value),
                    .slide => voice.slide = @bitCast(cmd.value),
                    .vibrato => {
                        voice.vibrato.limit = cmd.value >> 4;
                        voice.vibrato.depth = cmd.value & 15;
                    },
                    .instrument => writePatch(chip, ch, self.instruments[cmd.value]),
                }
            },
        }
    }

    pub fn step(self: *Source, chip: fmt.Chip) fmt.StepResult {
        while (self.wait == 0) {
            if (self.index == self.program.events.len) {
                self.index = self.program.loop_start;
                return .{ .frames = 0, .done = true };
            }
            self.apply(chip, self.program.events[self.index]);
            self.index += 1;
        }
        self.wait -= 1;
        for (&self.voices, 0..) |*voice, ch| voice.advance(chip, @intCast(ch));
        return .{ .frames = fmt.rescale(1, tick_hz, self.sample_rate, &self.fraction) };
    }

    pub fn durationFrames(self: *Source) u64 {
        return self.program.ticks * self.sample_rate / tick_hz;
    }

    pub fn info(_: *Source) fmt.TrackInfo {
        return .{ .format_name = format_name, .system = "OPL2", .loop = true };
    }

    pub fn dumpView(self: *Source) view.DumpView {
        return .{ .chip = .opl2, .loop = .{ .unit = .byte, .offset = self.program.loop_offset }, .header_tick = tick_hz };
    }

    pub fn deinit(self: *Source, gpa: std.mem.Allocator) void {
        gpa.free(self.program.events);
        gpa.destroy(self);
    }
};

pub fn load(gpa: std.mem.Allocator, data: []const u8, ctx: fmt.LoadContext) !?fmt.MusicSource {
    if (data.len < 6 or fmt.readU16Le(data, 2) != 0 or fmt.readU16Le(data, 4) & 0x1ff != 256) return null;
    const size = fmt.readU16Le(data, 0);
    if (size == 0 or data.len > 0x10004) return error.InvalidU6m;
    const bytes = try gpa.alloc(u8, size);
    defer gpa.free(bytes);
    const written = lzw.decode(12, data[4..], bytes) catch return error.InvalidU6m;
    if (written != bytes.len) return error.InvalidU6m;
    const program = Program.parse(gpa, bytes) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidU6m,
    };
    errdefer gpa.free(program.events);
    const self = try gpa.create(Source);
    self.* = .{ .program = program, .sample_rate = ctx.sample_rate };
    fm.enableWaveSelect(ctx.chip);
    ctx.chip.flush();
    return fmt.MusicSource.init(self, visualizer_name);
}

fn packedSong(comptime bytes: []const u8) [4 + ((bytes.len + 2) * 9 + 7) / 8]u8 {
    var out: [4 + ((bytes.len + 2) * 9 + 7) / 8]u8 = @splat(0);
    std.mem.writeInt(u32, out[0..4], bytes.len, .little);
    for (0..bytes.len + 2) |index| {
        const code: u16 = if (index == 0) 256 else if (index > bytes.len) 257 else bytes[index - 1];
        const pos = 4 + index * 9 / 8;
        const bits = code << @as(u3, @truncate(index));
        out[pos] |= @truncate(bits);
        out[pos + 1] |= @truncate(bits >> 8);
    }
    return out;
}

const test_song = packedSong(&.{
    0x83, 0,    1,    2,    3,    4,    0,    5,    6, 7,  8, 1,    0x0a,
    0x70, 0,    0x30, 10,   0x82, 1,    0xe0, 0x81, 2, 25, 0, 0xff, 0x10,
    0x82, 0x85, 1,    0x82, 2,    0xff,
});

test "Ultima VI owns its patches, repeats a phrase and skips the intro on restart" {
    const gpa = std.testing.allocator;
    var file = test_song;
    var sink = fmt.TestChip{};
    const ctx = fmt.LoadContext{ .sample_rate = 1000, .chip = sink.chip() };
    const src = (try fmt.load(gpa, "STONES.M", &file, ctx)).?;
    defer src.deinit(gpa);
    @memset(&file, 0);
    try std.testing.expectEqualStrings("U6M", src.info().format_name);
    try std.testing.expectEqual(@as(u32, 20), src.views().dump.?.loop.?.offset);
    try std.testing.expectEqual(@as(u64, 83), src.durationFrames().?);
    var frames: u64 = 0;
    for (0..5) |i| {
        frames += src.step(ctx.chip).frames;
        try std.testing.expectEqual(@as(u8, 5), sink.regs[0x23]);
        try std.testing.expectEqual(@as(u8, 10), sink.regs[0xc0]);
        if (i == 1) {
            try std.testing.expectEqual(@as(u8, 0x82), sink.regs[0xa0]);
            try std.testing.expectEqual(@as(u8, 0x31), sink.regs[0xb0]);
        }
    }
    try std.testing.expectEqual(src.durationFrames().?, frames);
    try std.testing.expectEqual(@as(u8, 12), sink.regs[0x43]);
    try std.testing.expect(src.step(ctx.chip).done);
    try std.testing.expectEqual(@as(u64, 17), src.step(ctx.chip).frames);
    try std.testing.expectEqual(@as(u8, 12), sink.regs[0x43]);
}

test "Ultima VI slides take precedence over vibrato and a level change cancels a fade" {
    const data = packedSong(&.{
        0x30, 4, 0x86, 0, 0x60, 0x43, 0x10, 1, 0x50, 0xff, 0x82, 1,
        0x50, 0, 0x30, 8, 0x82, 1,    0x82, 1, 0xff,
    });
    var sink = fmt.TestChip{};
    const src = (try load(std.testing.allocator, &data, .{ .sample_rate = 600, .chip = sink.chip() })).?;
    defer src.deinit(std.testing.allocator);
    for ([_]u8{ 0x57, 0x54, 0x57 }, [_]u8{ 3, 8, 8 }) |lo, level| {
        try std.testing.expectEqual(@as(u64, 10), src.step(sink.chip()).frames);
        try std.testing.expectEqual(lo, sink.regs[0xa0]);
        try std.testing.expectEqual(level, sink.regs[0x43]);
    }
}

test "Ultima VI declines MusicV and rejects broken compression, calls and zero-time loops" {
    const gpa = std.testing.allocator;
    const ctx = fmt.LoadContext{ .sample_rate = 44100, .chip = fmt.noop_chip };
    try std.testing.expect(try load(gpa, "OPL3 DATA       ", ctx) == null);
    try std.testing.expectError(error.InvalidU6m, load(gpa, test_song[0 .. test_song.len - 1], ctx));
    const malformed = [_][]const u8{
        &packedSong(&.{ 0x81, 1, 0, 0 }),
        &packedSong(&.{ 0x81, 2, 9, 0, 0xff }),
        &packedSong(&.{ 0x82, 1, 0xe0, 0xff }),
        &packedSong(&.{ 0x70, 0, 0x82, 1, 0xff }),
        &packedSong(&.{ 0x83, 0, 5, 6, 7 }),
        &packedSong(&.{ 0x19, 1, 0x82, 2, 0xff }),
    };
    for (malformed) |file| try std.testing.expectError(error.InvalidU6m, load(gpa, file, ctx));
}

fn loadAndRelease(gpa: std.mem.Allocator) !void {
    const src = (try load(gpa, &test_song, .{ .sample_rate = 44100, .chip = fmt.noop_chip })).?;
    src.deinit(gpa);
}

test "Ultima VI cleans up the dictionary output and expanded program on allocation failure" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, loadAndRelease, .{});
}
