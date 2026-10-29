//
// Copyright (c) 2026 Bitdancer (github.com/RealBitdancer).
// SPDX-License-Identifier: MIT
//

pub fn decode(comptime max_bits: u4, source: []const u8, dest: []u8) error{InvalidLzw}!usize {
    const capacity = 1 << max_bits;
    var written: usize = 0;
    var prefixes: [capacity]u16 = undefined;
    var suffixes: [capacity]u8 = undefined;
    var stack: [capacity]u8 = undefined;
    const bit_len = source.len *| 8;
    var bit_position: usize = 0;
    var width: u4 = 9;
    var next: u16 = 258;
    var previous: ?u16 = null;
    var first: u8 = 0;
    while (true) {
        if (width > bit_len -| bit_position) return error.InvalidLzw;
        var code: u16 = 0;
        for (0..width) |bit| {
            code |= @as(u16, (source[bit_position / 8] >> @as(u3, @intCast(bit_position % 8))) & 1) << @intCast(bit);
            bit_position += 1;
        }
        if (code == 257) return written;
        if (code == 256) {
            width = 9;
            next = 258;
            previous = null;
            continue;
        }
        if (code > next or (previous == null and code >= 256)) return error.InvalidLzw;
        const current = code;
        var length: usize = 0;
        if (code == next) {
            stack[length] = first;
            length += 1;
            code = previous orelse return error.InvalidLzw;
        }
        while (code >= 258) {
            if (code >= next or code >= prefixes.len or length == stack.len) return error.InvalidLzw;
            stack[length] = suffixes[code];
            length += 1;
            code = prefixes[code];
        }
        if (code >= 256) return error.InvalidLzw;
        first = @intCast(code);
        if (length >= dest.len - written) return error.InvalidLzw;
        dest[written] = first;
        written += 1;
        while (length > 0) {
            length -= 1;
            dest[written] = stack[length];
            written += 1;
        }
        if (previous) |prefix| {
            if (next >= prefixes.len) return error.InvalidLzw;
            prefixes[next] = prefix;
            suffixes[next] = first;
            next += 1;
            if (next == @as(u16, 1) << width and width < max_bits) width += 1;
        }
        previous = current;
    }
}

test "LZW expands the next code and rejects impossible codes, short input and short output" {
    const testing = @import("std").testing;
    const aaa = [_]u8{ 0, 131, 8, 12, 8 };
    var out: [3]u8 = undefined;
    try testing.expectEqual(out.len, try decode(12, &aaa, &out));
    try testing.expectEqualStrings("AAA", &out);
    try testing.expectError(error.InvalidLzw, decode(12, &.{ 0, 131, 12, 12, 8 }, &out));
    try testing.expectError(error.InvalidLzw, decode(12, &.{ 0, 5, 6, 4 }, &out));
    for (0..aaa.len) |len| {
        try testing.expectError(error.InvalidLzw, decode(12, aaa[0..len], &out));
    }
    try testing.expectError(error.InvalidLzw, decode(12, &aaa, out[0..2]));
}

test "LZW clears the dictionary at the Ultima VI and AdLib Tracker II code widths" {
    const testing = @import("std").testing;
    const literals = 255 + 512 + 1024 + 2048;
    const packed_bytes = (9 * 256 + 10 * 512 + 11 * 1024 + 12 * 2048) / 8;
    var stream: [packed_bytes + 4]u8 = @splat(0);
    stream[1] = 1;
    var out: [literals + 1]u8 = undefined;
    inline for (.{ 12, 13 }, .{ [4]u8{ 0, 17, 36, 32 }, [4]u8{ 0, 33, 72, 64 } }) |width, clear_a_stop| {
        stream[packed_bytes..].* = clear_a_stop;
        try testing.expectEqual(out.len, try decode(width, &stream, &out));
        try testing.expectEqual(@as(u8, 'A'), out[literals]);
    }
}
