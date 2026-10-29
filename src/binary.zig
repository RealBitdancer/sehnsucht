//
// Copyright (c) 2026 Bitdancer (github.com/RealBitdancer).
// SPDX-License-Identifier: MIT
//

const std = @import("std");

pub fn musicError(err: anyerror) anyerror {
    return switch (err) {
        error.EndOfStream, error.ReadFailed => error.InvalidMusicData,
        else => err,
    };
}

pub fn finiteFloat(reader: *std.Io.Reader) !f32 {
    const value: f32 = @bitCast(try reader.takeInt(u32, .little));
    if (!std.math.isFinite(value)) return error.InvalidMusicData;
    return value;
}

pub fn vlq(reader: *std.Io.Reader) !u32 {
    var value: u32 = 0;
    for (0..4) |_| {
        const b = try reader.takeByte();
        value = (value << 7) | (b & 0x7f);
        if (b & 0x80 == 0) return value;
    }
    return error.InvalidMusicData;
}

pub fn midiParameter(reader: *std.Io.Reader) !u8 {
    const value = try reader.takeByte();
    if (value >= 128) return error.InvalidMusicData;
    return value;
}

pub fn text(bytes: []const u8) []const u8 {
    return std.mem.trimEnd(u8, bytes[0 .. std.mem.findScalar(u8, bytes, 0) orelse bytes.len], " ");
}

test "VLQs distinguish truncation from excess continuation bytes" {
    var reader: std.Io.Reader = .fixed(&.{ 0, 0x81, 0, 0xff, 0xff, 0xff, 0x7f, 0x81 });
    try std.testing.expectEqual(@as(u32, 0), try vlq(&reader));
    try std.testing.expectEqual(@as(u32, 128), try vlq(&reader));
    try std.testing.expectEqual(@as(u32, 0x0fff_ffff), try vlq(&reader));
    try std.testing.expectError(error.EndOfStream, vlq(&reader));

    reader = .fixed(&.{ 0x80, 0x80, 0x80, 0x80, 0 });
    try std.testing.expectError(error.InvalidMusicData, vlq(&reader));
    try std.testing.expectEqual(@as(usize, 1), reader.bufferedLen());
}

test "floating point fields reject infinity and NaN" {
    var reader: std.Io.Reader = .fixed(&.{ 0, 0, 0x80, 0x3f, 0, 0, 0x80, 0x7f, 0, 0, 0xc0, 0x7f });
    try std.testing.expectEqual(@as(f32, 1), try finiteFloat(&reader));
    try std.testing.expectError(error.InvalidMusicData, finiteFloat(&reader));
    try std.testing.expectError(error.InvalidMusicData, finiteFloat(&reader));
    try std.testing.expectError(error.EndOfStream, finiteFloat(&reader));
}
