//
// Copyright (c) 2026 Bitdancer (github.com/RealBitdancer).
// SPDX-License-Identifier: MIT
//

const std = @import("std");
const vaxis = @import("vaxis");

const Theme = @import("theme.zig").Theme;

fn luminance(color: vaxis.Color) f32 {
    var sum: f32 = 0;
    for (color.rgb, [3]f32{ 0.2126, 0.7152, 0.0722 }) |channel, weight| {
        const s = @as(f32, @floatFromInt(channel)) / 255;
        const linear = if (s <= 0.04045) s / 12.92 else std.math.pow(f32, (s + 0.055) / 1.055, 2.4);
        sum += weight * linear;
    }
    return sum;
}

fn contrast(a: vaxis.Color, b: vaxis.Color) f32 {
    const x = luminance(a);
    const y = luminance(b);
    return (@max(x, y) + 0.05) / (@min(x, y) + 0.05);
}

pub fn expectReadableControls(theme: Theme) !void {
    const colors = theme.colors;
    inline for (std.enums.values(Theme.Role)) |role| {
        const style = theme.style(role);
        const minimum: f32 = switch (role) {
            .scroll_track, .scroll_thumb => continue,
            .gauge_off, .volume_gauge_off, .progress_off, .meter_empty, .pat_separator => 3,
            else => 4.5,
        };
        try std.testing.expect(contrast(style.fg, style.bg) >= minimum);
    }
    try std.testing.expect(contrast(colors.scroll_thumb_bg, colors.scroll_track_bg) >= 3);
    try std.testing.expect(contrast(colors.playlist_dead_mark_fg, colors.playlist_playing_bg) >= 4.5);
    try std.testing.expect(contrast(colors.list_cursor_bg, colors.playlist_playing_bg) >= 3);
    try std.testing.expect(contrast(colors.pat_cur_bg, colors.order_cur_bg) >= 3);
}

pub fn expectMeterContrast(theme: Theme) !void {
    const colors = theme.colors;
    const empty = theme.infoMeter(0, false);
    try std.testing.expect(contrast(empty.fg, empty.bg) >= 3);
    for (0..101) |i| {
        const fraction = @as(f32, @floatFromInt(i)) / 100;
        try std.testing.expect(contrast(theme.infoMeter(fraction, true).fg, empty.fg) >= 3);
        try std.testing.expect(contrast(theme.meterBar(fraction, false).fg, colors.vu_empty_fg) >= 3);
        try std.testing.expect(contrast(theme.barPeak(fraction).fg, colors.bg) >= 3);
    }
}
