//
// Copyright (c) 2026 Bitdancer (github.com/RealBitdancer).
// SPDX-License-Identifier: MIT
//

const std = @import("std");
const fmt = @import("../format.zig");
const s3m = @import("s3m.zig");

pub const format_name = "DMO";
pub const invalid_file = fmt.invalidFile(error.InvalidDmo, "Twin TrackPlayer");
pub const extensions = &.{".dmo"};
pub const visualizer_name = s3m.visualizer_name;
pub const view_caps = s3m.view_caps;
pub const format = fmt.Format.init(@This());

const signature = "TwinTeam Module File\r\n";
const prefix_size = 12;
const block_size = 8192;
const header_size = 552;
const instrument_size = 47;
const max_instruments = 99;
const max_patterns = 99;

const Cipher = struct {
    state: u32,

    fn init(header: *const [prefix_size]u8) ?Cipher {
        var cipher = Cipher{ .state = fmt.readU32Le(header, 0) };
        const rounds: usize = fmt.readU16Le(header, 4);
        var key: u32 = 0;
        for (0..rounds + 1) |_| key += cipher.next(65535);
        cipher.state = key ^ fmt.readU32Le(header, 6);
        if (cipher.next(65535) != fmt.readU16Le(header, 10)) return null;
        return cipher;
    }

    fn next(self: *Cipher, range: u16) u16 {
        self.state = self.state *% 0x08088405 +% 1;
        return @intCast((@as(u64, self.state) * range) >> 32);
    }

    fn apply(self: *Cipher, bytes: []u8) void {
        for (bytes) |*b| b.* ^= @intCast(self.next(256));
    }
};

const Run = struct {
    distance: usize = 0,
    copies: usize = 0,
    literals: usize = 0,

    const Code = packed struct(u8) {
        value: u6,
        kind: enum(u2) { literal, copy, short, long },
    };

    fn read(reader: *std.Io.Reader) !Run {
        const code: Code = @bitCast(try reader.takeByte());
        const hi: usize = code.value;
        return switch (code.kind) {
            .literal => .{ .literals = hi + 1 },
            .copy => blk: {
                const lo = try reader.takeByte();
                break :blk .{
                    .distance = (hi << 3 | lo >> 5) + 1,
                    .copies = (lo & 31) + 3,
                };
            },
            .short => blk: {
                const lo = try reader.takeByte();
                break :blk .{
                    .distance = (hi << 1 | lo >> 7) + 1,
                    .copies = ((lo >> 4) & 7) + 3,
                    .literals = lo & 15,
                };
            },
            .long => blk: {
                const lo = try reader.takeByte();
                const tail = try reader.takeByte();
                break :blk .{
                    .distance = hi << 7 | lo >> 1,
                    .copies = ((lo & 1) << 4 | tail >> 4) + 4,
                    .literals = tail & 15,
                };
            },
        };
    }
};

fn unpackBlock(data: []const u8, out: []u8) !void {
    var reader: std.Io.Reader = .fixed(data);
    var pos: usize = 0;
    while (reader.bufferedLen() > 0) {
        const run = try Run.read(&reader);
        if (run.copies + run.literals > out.len - pos) return error.InvalidDmo;
        if (run.copies != 0) {
            if (run.distance == 0 or run.distance > pos) return error.InvalidDmo;
            for (0..run.copies) |i| out[pos + i] = out[pos + i - run.distance];
            pos += run.copies;
        }
        @memcpy(out[pos..][0..run.literals], try reader.take(run.literals));
        pos += run.literals;
    }
    if (pos != out.len) return error.InvalidDmo;
}

fn checksum(bytes: []const u8) u32 {
    var sum: u32 = 0;
    for (bytes) |b| sum += b;
    return sum;
}

fn decode(gpa: std.mem.Allocator, data: []const u8, cipher: *Cipher, ctx: fmt.LoadContext) !fmt.MusicSource {
    if (data.len > fmt.max_input_bytes) return error.InvalidDmo;
    const payload = try gpa.dupe(u8, data[prefix_size..]);
    defer gpa.free(payload);
    cipher.apply(payload);

    var reader: std.Io.Reader = .fixed(payload);
    const count: usize = try reader.takeInt(u16, .little);
    if (count == 0 or count > fmt.max_input_bytes / block_size) return error.InvalidDmo;
    const sizes = try reader.take(count * 2);
    const dest = try gpa.alloc(u8, count * block_size);
    defer gpa.free(dest);
    var used: usize = 0;
    for (std.mem.bytesAsSlice([2]u8, sizes)) |*size| {
        const block = try reader.take(std.mem.readInt(u16, size, .little));
        if (block.len < 2) return error.InvalidDmo;
        const decoded = fmt.readU16Le(block, 0);
        if (decoded == 0 or decoded > block_size) return error.InvalidDmo;
        try unpackBlock(block[2..], dest[used..][0..decoded]);
        used += decoded;
    }
    switch (reader.bufferedLen()) {
        0 => {},
        4 => if (checksum(payload[0..reader.seek]) != fmt.readU32Le(data, data.len - 4)) return error.InvalidDmo,
        else => return error.InvalidDmo,
    }
    return play(gpa, dest[0..used], ctx);
}

fn play(gpa: std.mem.Allocator, data: []const u8, ctx: fmt.LoadContext) !fmt.MusicSource {
    if (data.len < header_size or !std.mem.startsWith(u8, data, signature)) return error.InvalidDmo;
    const order_count = fmt.readU16Le(data, 52);
    const instrument_count = fmt.readU16Le(data, 54);
    const pattern_count = fmt.readU16Le(data, 56);
    const speed = fmt.readU16Le(data, 60);
    const tempo = fmt.readU16Le(data, 62);
    if (order_count == 0 or order_count >= 256 or instrument_count > max_instruments or
        pattern_count == 0 or pattern_count > max_patterns or speed > 255 or tempo > 255) return error.InvalidDmo;

    var reader: std.Io.Reader = .fixed(data[header_size..]);
    var instruments: [max_instruments]s3m.FmModule.FmInstrument = undefined;
    var has_patch = false;
    for (instruments[0..instrument_count]) |*instrument| {
        const h = try reader.take(instrument_size);
        instrument.* = .{
            .name = h[0..28],
            .volume = h[28],
            .rate = fmt.readU32Le(h, 30),
            .registers = switch (h[34]) {
                0, 255 => null,
                2 => h[35..46],
                else => return error.InvalidDmo,
            },
        };
        if (instrument.registers != null) has_patch = true;
    }
    if (!has_patch) return error.InvalidDmo;
    var patterns: [max_patterns][]const u8 = undefined;
    for (patterns[0..pattern_count], 0..) |*pattern, i| {
        pattern.* = try reader.take(fmt.readU16Le(data, 352 + i * 2));
    }
    const module = s3m.FmModule{
        .title = data[22..50],
        .orders = data[96..][0..order_count],
        .speed = @intCast(speed),
        .tempo = @intCast(tempo),
        .instruments = instruments[0..instrument_count],
        .patterns = patterns[0..pattern_count],
    };
    return module.create(format_name, gpa, ctx);
}

pub fn load(gpa: std.mem.Allocator, data: []const u8, ctx: fmt.LoadContext) !?fmt.MusicSource {
    if (data.len < prefix_size) return null;
    var cipher = Cipher.init(data[0..prefix_size]) orelse return null;
    return decode(gpa, data, &cipher, ctx) catch |err| switch (err) {
        error.EndOfStream, error.ReadFailed, error.InvalidS3m => return error.InvalidDmo,
        else => return err,
    };
}

const test_context = fmt.LoadContext{ .chip = fmt.noop_chip, .sample_rate = 44100 };
const test_prefix = [prefix_size]u8{ 0x67, 0x45, 0x23, 1, 3, 0, 0xef, 0xcd, 0xab, 0x89, 0xfc, 0x7c };

fn fixture(storage: *[768]u8) []u8 {
    var song: [header_size + 2 * instrument_size + 72]u8 = @splat(0);
    @memcpy(song[0..signature.len], signature);
    @memcpy(song[22..26], "Caf\x82");
    song[50..64].* = .{ 26, 0, 1, 0, 2, 0, 1, 0, 9, 0, 2, 0, 125, 0 };
    song[352] = 72;
    const ins = song[header_size..][0..instrument_size];
    @memcpy(ins[0..4], "Lead");
    ins[28] = 64;
    std.mem.writeInt(u32, ins[30..34], 8363, .little);
    ins[34] = 2;
    ins[35..46].* = .{ 0x21, 0x22, 0x14, 0, 0xf3, 0xf4, 0x56, 0x78, 0, 1, 7 };
    song[header_size + instrument_size + 34] = 255;
    song[header_size + 2 * instrument_size ..][0..9].* = .{ 0x28, 0x40, 1, 0, 0xa8, 0xfe, 0, 3, 0 };

    @memcpy(storage[0..prefix_size], &test_prefix);
    const payload = storage[prefix_size..];
    std.mem.writeInt(u16, payload[0..2], 2, .little);
    var pos: usize = 6;
    for ([_][]const u8{ song[0..512], song[512..] }, 0..) |block, i| {
        const start = pos;
        std.mem.writeInt(u16, payload[pos..][0..2], @intCast(block.len), .little);
        pos += 2;
        var chunks = std.mem.window(u8, block, 64, 64);
        while (chunks.next()) |chunk| {
            payload[pos] = @intCast(chunk.len - 1);
            pos += 1;
            @memcpy(payload[pos..][0..chunk.len], chunk);
            pos += chunk.len;
        }
        std.mem.writeInt(u16, payload[2 + 2 * i ..][0..2], @intCast(pos - start), .little);
    }
    std.mem.writeInt(u32, payload[pos..][0..4], checksum(payload[0..pos]), .little);
    var cipher = Cipher.init(&test_prefix).?;
    cipher.apply(payload[0..pos]);
    return storage[0 .. prefix_size + pos + 4];
}

test "DMO checks the seed and continues the cipher after the check word" {
    var cipher = Cipher.init(&test_prefix).?;
    var bytes: [10]u8 = @splat(0);
    cipher.apply(&bytes);
    try std.testing.expectEqualSlices(u8, &.{ 6, 0x1b, 0x35, 0xb8, 0x7c, 0xa1, 0x96, 2, 0x91, 0x7f }, &bytes);
}

test "DMO copies overlapping strings and appends literals in the same run" {
    var out: [17]u8 = undefined;
    try unpackBlock(&.{ 1, 'a', 'b', 0x40, 0x21, 0x80, 0x81, 'x', 0xc0, 2, 0x12, 'y', 'z' }, &out);
    try std.testing.expectEqualStrings("ababababaxxxxxxyz", &out);
    try std.testing.expectError(error.InvalidDmo, unpackBlock(&.{ 0x40, 0 }, &out));
    try std.testing.expectError(error.InvalidDmo, unpackBlock(&.{ 0xc0, 0, 0 }, &out));
    try std.testing.expectError(error.InvalidDmo, unpackBlock(&.{ 1, 0, 0 }, out[0..1]));
    try std.testing.expectError(error.EndOfStream, unpackBlock(&.{0xc0}, &out));
}

test "DMO joins two blocks and plays the ninth voice from owned tracker data" {
    var storage: [768]u8 = undefined;
    const src = (try load(std.testing.allocator, fixture(&storage), test_context)).?;
    defer src.deinit(std.testing.allocator);
    @memset(&storage, 0);
    try std.testing.expectEqualStrings("DMO", src.info().format_name);
    try std.testing.expectEqualStrings("Café", src.info().title.?);
    const bank = src.views().instruments.?;
    try std.testing.expectEqualStrings("Lead", bank.get(bank.ctx, 1).name);
    try std.testing.expect(bank.get(bank.ctx, 1).patch.opl_2op.additive);
    try std.testing.expect(bank.get(bank.ctx, 2).patch == .empty);
    const pattern = src.views().pattern.?;
    try std.testing.expectEqual(@as(u16, 9), pattern.channels);
    try std.testing.expectEqual(@as(u8, 8), pattern.channelInfo.?(pattern.ctx, 8).opl_voice.?);
    try std.testing.expectEqual(@as(u8, 'C'), pattern.cell(pattern.ctx, 0, 1, 8).effects[0].cmd);
    try std.testing.expectEqual(@as(u16, 1), src.views().order.?.len);
    try std.testing.expectEqual(@as(u64, 882), src.step(fmt.noop_chip).frames);
    try std.testing.expect(src.channelState().?.slots[8].keyed);
    for (0..2) |_| try std.testing.expect(!src.step(fmt.noop_chip).done);
    try std.testing.expect(!src.channelState().?.slots[8].keyed);
    try std.testing.expect(src.step(fmt.noop_chip).done);
}

fn loadAndRelease(gpa: std.mem.Allocator, bytes: []const u8) !void {
    const src = (try load(gpa, bytes, test_context)).?;
    src.deinit(gpa);
}

test "DMO declines a wrong key and checks block lengths, module signature and trailer" {
    var storage: [768]u8 = undefined;
    const bytes = fixture(&storage);
    const gpa = std.testing.allocator;
    try std.testing.expect((try load(gpa, bytes[0..10], test_context)) == null);
    bytes[10] ^= 1;
    try std.testing.expect((try load(gpa, bytes, test_context)) == null);
    bytes[10] ^= 1;
    try std.testing.expectError(error.InvalidDmo, load(gpa, bytes[0 .. bytes.len - 5], test_context));
    bytes[bytes.len - 1] ^= 1;
    try std.testing.expectError(error.InvalidDmo, load(gpa, bytes, test_context));
    const bare = bytes[0 .. bytes.len - 4];
    try loadAndRelease(gpa, bare);
    bare[prefix_size + 9] ^= 1;
    try std.testing.expectError(error.InvalidDmo, load(gpa, bare, test_context));
}

test "DMO frees both temporary buffers and partial playback state on allocation failure" {
    var storage: [768]u8 = undefined;
    try std.testing.checkAllAllocationFailures(std.testing.allocator, loadAndRelease, .{fixture(&storage)});
}
