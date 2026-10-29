//
// Copyright (c) 2026 Bitdancer (github.com/RealBitdancer).
// SPDX-License-Identifier: MIT
//

const Colors = @import("../theme.zig").Colors;
const Theme = @import("../theme.zig").Theme;
const Typography = @import("../theme.zig").Typography;
const VuStop = @import("../theme.zig").VuStop;
const rgb = @import("../theme.zig").rgb;

pub const display_name = "Halloween";
pub const description = "Pumpkin orange, amber, and candlelight on black.";

const canvas = rgb(0x0E, 0x0B, 0x10);
const toolbar = rgb(0x1A, 0x10, 0x15);
const panel = rgb(0x40, 0x20, 0x19);
const russet = rgb(0x82, 0x34, 0x0D);
const rail = rgb(0x80, 0x58, 0x4E);
const muted = rgb(0xAF, 0x88, 0x7D);
const dim = rgb(0xCF, 0x9C, 0x86);
const label = rgb(0xF4, 0xBD, 0x8E);
const paper = rgb(0xFF, 0xE0, 0xBE);
const bright = rgb(0xFF, 0xF5, 0xDB);
const ink = rgb(0x1D, 0x0B, 0x07);
const ember = rgb(0xEA, 0x61, 0x21);
const pumpkin = rgb(0xFF, 0x85, 0x18);
const amber = rgb(0xFF, 0xBD, 0x36);
const candle = rgb(0xFF, 0xE1, 0x84);
const apricot = rgb(0xFF, 0xAC, 0x72);
const violet = rgb(0xDA, 0xA5, 0xFF);
const warning = rgb(0xFF, 0xB6, 0xAF);
const tangerine = rgb(0xFF, 0xA1, 0x21);

pub const typography = Typography{
    .body = .{},
    .decoration = .{},
    .emphasis = .{ .bold = true },
    .selected = .{ .bold = true },
    .menu_hotkey = .{ .bold = true },
    .menu_hotkey_selected = .{ .bold = true, .underline = .single },
    .menu_hotkey_disabled = .{},
    .meter = .{},
    .meter_peak = .{ .bold = true },
};

pub const colors = Colors{
    .bg = canvas,
    .shell_fill_fg = paper,
    .resize_notice_fg = bright,
    .header_frame_fg = ember,
    .viz_frame_fg = ember,
    .status_frame_fg = ember,

    .brand_fg = pumpkin,
    .state_loading_fg = violet,
    .state_playing_fg = pumpkin,
    .state_paused_fg = candle,
    .state_stopped_fg = dim,
    .playlist_pos_fg = label,
    .title_fg = bright,
    .title_time_fg = candle,
    .format_tag_fg = amber,
    .artist_fg = label,
    .volume_label_fg = label,
    .volume_value_fg = bright,
    .volume_gauge_on_fg = tangerine,
    .volume_gauge_off_fg = rail,
    .mode_light_on_fg = amber,
    .mode_light_off_fg = muted,

    .menu_enabled_fg = paper,
    .menu_disabled_fg = muted,
    .menu_hotkey_fg = candle,
    .menu_focus_fg = ink,
    .menu_focus_bg = pumpkin,
    .menu_open_fg = bright,
    .menu_open_bg = russet,

    .transport_icon_fg = pumpkin,
    .status_time_fg = bright,
    .loop_count_fg = dim,
    .progress_on_fg = tangerine,
    .progress_off_fg = rail,
    .notice_mark_fg = violet,
    .notice_text_fg = paper,

    .key_sep_fg = muted,
    .key_fg = amber,
    .key_disabled_fg = muted,
    .key_label_fg = paper,
    .key_label_disabled_fg = muted,

    .list_header_fg = pumpkin,
    .list_row_fg = paper,
    .list_cursor_fg = ink,
    .list_cursor_bg = pumpkin,
    .list_rule_fg = ember,
    .scroll_track_bg = rail,
    .scroll_thumb_bg = amber,

    .browse_path_fg = label,
    .browse_error_fg = warning,
    .browse_empty_fg = dim,
    .browse_dir_fg = amber,

    .playlist_empty_fg = dim,
    .playlist_title_fg = label,
    .playlist_playing_fg = bright,
    .playlist_playing_bg = russet,
    .playlist_played_fg = dim,
    .playlist_dead_fg = muted,
    .playlist_dead_mark_fg = warning,

    .viz_notice_fg = label,
    .inst_title_fg = pumpkin,
    .inst_label_fg = label,
    .inst_flag_on_fg = pumpkin,
    .inst_flag_off_fg = muted,
    .inst_value_fg = bright,
    .gauge_on_fg = tangerine,
    .gauge_off_fg = rail,
    .order_title_fg = pumpkin,
    .order_row_fg = paper,
    .order_skip_fg = muted,
    .order_cur_fg = bright,
    .order_cur_bg = russet,
    .pat_bar_bg = panel,
    .pat_bar_fg = paper,
    .pat_head_fg = amber,
    .pat_gutter_fg = dim,
    .note_fg = bright,
    .note_empty_fg = muted,
    .inst_cell_fg = pumpkin,
    .fx_fg = violet,
    .pat_sep_fg = rail,
    .pat_cur_fg = ink,
    .pat_cur_bg = pumpkin,

    .spectrum_frame_fg = ember,
    .spectrum_title_fg = amber,
    .spec_digit_on_fg = pumpkin,
    .spec_digit_off_fg = muted,
    .analyzer_base_fg = ember,
    .freq_label_fg = dim,

    .info_bar_bg = toolbar,
    .info_dim_fg = dim,
    .info_label_fg = label,
    .info_value_fg = bright,
    .loop_badge_on_fg = amber,
    .loop_badge_off_fg = muted,
    .rate_value_fg = amber,
    .peak_label_fg = label,
    .meter_off_fg = rail,
    .master_label_fg = label,
    .vu_empty_fg = rail,

    .trk_summary_fg = label,
    .trk_focus_fg = ink,
    .trk_focus_bg = candle,
    .trk_live_fg = pumpkin,
    .vol_cell_fg = amber,
    .fx_letter_fg = violet,
    .ch_pcm_fg = violet,
    .ch_control_fg = dim,
    .ch_drum_fg = candle,
    .ch_4op_fg = apricot,
    .ch_page_fg = label,
    .macro_pos_fg = amber,
    .note_fixed_fg = candle,
    .voice_key_on_fg = pumpkin,
    .voice_key_off_fg = muted,
    .dump_reg_fg = pumpkin,
    .dump_val_fg = bright,
    .seq_track_fg = pumpkin,
    .seq_event_fg = paper,
    .order_ptr_fg = amber,
};

pub const vu_stops = [3]VuStop{
    .{ .pos = 0.0, .rgb = tangerine.rgb },
    .{ .pos = 0.65, .rgb = amber.rgb },
    .{ .pos = 1.0, .rgb = candle.rgb },
};

pub const peak_stops = [3]VuStop{
    .{ .pos = 0.0, .rgb = ember.rgb },
    .{ .pos = 0.6, .rgb = pumpkin.rgb },
    .{ .pos = 1.0, .rgb = bright.rgb },
};

pub const theme = Theme.init(@This());

test "Halloween keeps text and controls visible on their backgrounds" {
    try @import("../theme_contrast.zig").expectReadableControls(theme);
}

test "Halloween separates lit meters from their empty cells across the gradient" {
    try @import("../theme_contrast.zig").expectMeterContrast(theme);
}
