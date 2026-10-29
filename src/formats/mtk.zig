//
// Copyright (c) 2026 Bitdancer (github.com/RealBitdancer).
// SPDX-License-Identifier: MIT
//

const std = @import("std");
const fmt = @import("../format.zig");
const bin = @import("../binary.zig");
const Text = @import("../cp437.zig").Text(33);
const hsc = @import("hsc.zig");

pub const format_name = "MTK";
pub const invalid_file = fmt.invalidFile(error.InvalidMtk, "MPU-401 Trakker");
pub const extensions = &.{".mtk"};
pub const visualizer_name = hsc.visualizer_name;
pub const view_caps = hsc.view_caps;
pub const format = fmt.Format.init(@This());

const magic = "mpu401tr\x92kk\xeer@data";
const Name = extern struct {
    len: u8,
    bytes: [33]u8,

    fn decode(self: *const Name) !Text {
        if (self.len > self.bytes.len) return error.InvalidMtk;
        return .init(bin.text(self.bytes[0..self.len]));
    }
};

const Header = extern struct {
    title: Name,
    composer: Name,
    names: [128]Name,
    instruments: hsc.InstrumentBank,
    orders: [128]u8,
    reserved: u8,
};

const order_start = @offsetOf(Header, "orders");
const pattern_start = @sizeOf(Header);
const pattern_size = hsc.pattern_bytes;

fn unpack(src: []const u8, dest: []u8) !void {
    var reader: std.Io.Reader = .fixed(src);
    var out: usize = 0;
    while (out < dest.len) {
        const flags = try reader.takeInt(u16, .little);
        for (0..16) |bit| {
            if (out == dest.len) break;
            const token = try reader.takeByte();
            if (flags & (@as(u16, 0x8000) >> @intCast(bit)) == 0) {
                dest[out] = token;
                out += 1;
                continue;
            }
            const kind = token >> 4;
            const base = @as(usize, token & 15) + 3;
            if (kind < 2) {
                const count = if (kind == 0) base else base + 16 + @as(usize, try reader.takeByte()) * 16;
                if (count > dest.len - out) return error.InvalidMtk;
                @memset(dest[out..][0..count], try reader.takeByte());
                out += count;
            } else {
                const distance = base + @as(usize, try reader.takeByte()) * 16;
                const count = if (kind == 2) 16 + @as(usize, try reader.takeByte()) else @as(usize, kind);
                if (distance > out or count > dest.len - out) return error.InvalidMtk;
                for (0..count) |i| dest[out + i] = dest[out - distance + i];
                out += count;
            }
        }
    }
    if (reader.bufferedLen() != 0) return error.InvalidMtk;
}

pub fn load(gpa: std.mem.Allocator, data: []const u8, ctx: fmt.LoadContext) !?fmt.MusicSource {
    if (!std.mem.startsWith(u8, data, magic)) return null;
    if (data.len < 22) return error.InvalidMtk;
    const size = fmt.readU16Le(data, 20);
    if (size < pattern_start + pattern_size or (size - pattern_start) % pattern_size != 0) return error.InvalidMtk;
    const count = (size - pattern_start) / pattern_size;
    if (count > hsc.max_patterns) return error.InvalidMtk;
    const body = try gpa.alloc(u8, size);
    errdefer gpa.free(body);
    unpack(data[22..], body) catch return error.InvalidMtk;

    const header = std.mem.bytesAsValue(Header, body[0..pattern_start]);
    if (header.orders[0] >= count) return error.InvalidMtk;
    var slot: usize = 0;
    var visited: std.StaticBitSet(128) = .empty;
    while (slot < header.orders.len and !visited.isSet(slot)) {
        visited.set(slot);
        const entry = header.orders[slot];
        if (entry == 0xff) break;
        if (entry & 0x80 != 0) {
            slot = entry & 0x7f;
            if (header.orders[slot] >= count) return error.InvalidMtk;
        } else {
            if (entry >= count) return error.InvalidMtk;
            slot += 1;
        }
    }

    const info = try gpa.create(hsc.MtkInfo);
    errdefer gpa.destroy(info);
    info.* = .{
        .title = try header.title.decode(),
        .composer = try header.composer.decode(),
        .orders = &header.orders,
        .names = undefined,
    };
    for (&info.names, &header.names) |*name, *stored| name.* = try stored.decode();

    const patterns = body[pattern_start..];
    for (std.mem.bytesAsSlice([2]u8, patterns)) |*cell| {
        cell[0] = switch (cell[0]) {
            0 => 0,
            2...96 => cell[0] - 1,
            0x80...0xff => 0x80,
            else => 0x7f,
        };
    }
    return try hsc.loadMtk(gpa, ctx, .{
        .file = body,
        .patterns = patterns,
        .instruments = &header.instruments,
        .info = info,
    });
}

test "MTK short and long runs and overlapping copies" {
    var bytes: [48]u8 = undefined;
    try unpack(&.{ 0, 0xf0, 0, 'a', 0x10, 0, 'b', 0x60, 0, 0x20, 0, 4 }, &bytes);
    try std.testing.expectEqualStrings("aaa", bytes[0..3]);
    for (bytes[3..]) |v| try std.testing.expectEqual(@as(u8, 'b'), v);
    try std.testing.expectError(error.InvalidMtk, unpack(&.{ 0, 0x80, 0x30, 0 }, &bytes));
    try std.testing.expectError(error.InvalidMtk, unpack(&.{ 0, 0x80, 0x1f, 255, 0 }, &bytes));
    try std.testing.expectError(error.InvalidMtk, unpack(&.{ 0, 0x80, 0x1d, 1, 'a', 0 }, &bytes));
}

fn fixture(gpa: std.mem.Allocator, body: []const u8) ![]u8 {
    const file = try gpa.alloc(u8, 22 + body.len + 2 * @divCeil(body.len, 16));
    @memset(file, 0);
    @memcpy(file[0..magic.len], magic);
    std.mem.writeInt(u16, file[20..22], @intCast(body.len), .little);
    for (body, 0..) |byte, i| file[24 + i + 2 * (i / 16)] = byte;
    return file;
}

test "MTK preserves names, plays orders past 51 and shows the pitch it writes" {
    const gpa = std.testing.allocator;
    var body: [pattern_start + pattern_size]u8 = @splat(0);
    @memcpy(body[0..5], "\x04Caf\x82");
    @memcpy(body[34..38], "\x03Bob");
    @memcpy(body[68..73], "\x04Bass");
    body[order_start + 60] = 0x80 | 52;
    body[order_start + 61] = 0xff;
    body[pattern_start] = 50;
    body[pattern_start + 1] = 1;
    const file = try fixture(gpa, &body);
    defer gpa.free(file);
    var synth = @import("opal").Opal.init(44100);
    const chip = @import("../chip.zig").fromOpal(&synth);
    const src = (try fmt.load(gpa, "song.MTK", file, .{ .sample_rate = 44100, .chip = chip })).?;
    defer src.deinit(gpa);
    try std.testing.expectEqualStrings("Café", src.info().title.?);
    try std.testing.expectEqualStrings("Bob", src.info().artist.?);
    const views = src.views();
    const bank = views.instruments.?;
    try std.testing.expectEqualStrings("Bass", bank.get(bank.ctx, 0).name);
    const order = views.order.?;
    try std.testing.expectEqual(@as(u16, 52), order.entry(order.ctx, 60).jump_to);
    const grid = views.pattern.?;
    const pitch = grid.cell(grid.ctx, 0, 0, 0).note.pitch;
    try std.testing.expect(pitch.semitone == 0 and pitch.octave == 4);
    _ = src.step(chip);
    chip.flush();
    try std.testing.expect(synth.chan[0].f_number == 363 and synth.chan[0].block == 4);
    for (1..119) |step| try std.testing.expectEqual(step == 118, src.step(chip).done);
    _ = src.step(chip);
    _ = src.step(chip);
    try std.testing.expectEqual(@as(u16, 52), src.playhead().?.order);
}

fn checkOwnership(gpa: std.mem.Allocator, file: []const u8) !void {
    const src = (try load(gpa, file, .{ .sample_rate = 44100, .chip = fmt.noop_chip })).?;
    defer src.deinit(gpa);
    try std.testing.expectEqualStrings("MTK", src.info().format_name);
}

test "MTK releases the unpacked song and names after any failed allocation" {
    const gpa = std.testing.allocator;
    const body: [pattern_start + pattern_size]u8 = @splat(0);
    const file = try fixture(gpa, &body);
    defer gpa.free(file);
    try std.testing.checkAllAllocationFailures(gpa, checkOwnership, .{file});
}

test "MTK distinguishes unrelated data from a truncated stream or invalid order" {
    const gpa = std.testing.allocator;
    const ctx = fmt.LoadContext{ .sample_rate = 44100, .chip = fmt.noop_chip };
    try std.testing.expect(try load(gpa, "random", ctx) == null);
    try std.testing.expectError(error.InvalidMtk, load(gpa, magic, ctx));
    var body: [pattern_start + pattern_size]u8 = @splat(0);
    body[order_start] = 3;
    const file = try fixture(gpa, &body);
    defer gpa.free(file);
    try std.testing.expectError(error.InvalidMtk, load(gpa, file, ctx));
    try std.testing.expectError(error.InvalidMtk, load(gpa, file[0 .. file.len - 1], ctx));
}

test "MTK checks reachable orders after a forward jump and ignores skipped slots" {
    const gpa = std.testing.allocator;
    const ctx = fmt.LoadContext{ .sample_rate = 44100, .chip = fmt.noop_chip };
    var body: [pattern_start + pattern_size]u8 = @splat(0);
    body[order_start..][0..5].* = .{ 0, 0x83, 9, 0, 7 };
    const invalid = try fixture(gpa, &body);
    defer gpa.free(invalid);
    try std.testing.expectError(error.InvalidMtk, load(gpa, invalid, ctx));

    body[order_start + 4] = 0x80;
    const valid = try fixture(gpa, &body);
    defer gpa.free(valid);
    const src = (try load(gpa, valid, ctx)).?;
    defer src.deinit(gpa);
}
