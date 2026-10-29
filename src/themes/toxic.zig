//
// Copyright (c) 2026 Bitdancer (github.com/RealBitdancer).
// SPDX-License-Identifier: MIT
//

const Colors = @import("../theme.zig").Colors;
const Theme = @import("../theme.zig").Theme;
const Typography = @import("../theme.zig").Typography;
const VuStop = @import("../theme.zig").VuStop;
const rgb = @import("../theme.zig").rgb;

pub const display_name = "Toxic";
pub const description = "Acid green, lime, and violet on deep green.";

const canvas = rgb(0x05, 0x0F, 0x09);
const toolbar = rgb(0x11, 0x23, 0x18);
const panel = rgb(0x19, 0x3A, 0x25);
const forest = rgb(0x18, 0x6E, 0x3B);
const rail = rgb(0x4C, 0x74, 0x51);
const muted = rgb(0x72, 0x95, 0x76);
const sage = rgb(0x91, 0xB2, 0x8A);
const label = rgb(0xAF, 0xD7, 0x97);
const paper = rgb(0xDF, 0xE8, 0xCB);
const bright = rgb(0xF6, 0xFF, 0xE8);
const ink = rgb(0x17, 0x09, 0x1D);
const frame = rgb(0x44, 0xAA, 0x51);
const acid = rgb(0x19, 0xE4, 0x16);
const lime = rgb(0xB7, 0xF3, 0x34);
const lemon = rgb(0xE5, 0xEA, 0x5A);
const mint = rgb(0x72, 0xF5, 0xB4);
const violet = rgb(0xE8, 0xA1, 0xFF);
const warning = rgb(0xFF, 0xCB, 0xF3);
const emerald = rgb(0x33, 0xE7, 0x92);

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
    .header_frame_fg = frame,
    .viz_frame_fg = frame,
    .status_frame_fg = frame,

    .brand_fg = acid,
    .state_loading_fg = mint,
    .state_playing_fg = acid,
    .state_paused_fg = lemon,
    .state_stopped_fg = sage,
    .playlist_pos_fg = label,
    .title_fg = bright,
    .title_time_fg = mint,
    .format_tag_fg = lime,
    .artist_fg = label,
    .volume_label_fg = label,
    .volume_value_fg = bright,
    .volume_gauge_on_fg = acid,
    .volume_gauge_off_fg = rail,
    .mode_light_on_fg = lime,
    .mode_light_off_fg = muted,

    .menu_enabled_fg = paper,
    .menu_disabled_fg = muted,
    .menu_hotkey_fg = lemon,
    .menu_focus_fg = ink,
    .menu_focus_bg = acid,
    .menu_open_fg = bright,
    .menu_open_bg = forest,

    .transport_icon_fg = acid,
    .status_time_fg = bright,
    .loop_count_fg = sage,
    .progress_on_fg = lime,
    .progress_off_fg = rail,
    .notice_mark_fg = violet,
    .notice_text_fg = paper,

    .key_sep_fg = muted,
    .key_fg = lime,
    .key_disabled_fg = muted,
    .key_label_fg = paper,
    .key_label_disabled_fg = muted,

    .list_header_fg = lime,
    .list_row_fg = paper,
    .list_cursor_fg = ink,
    .list_cursor_bg = acid,
    .list_rule_fg = frame,
    .scroll_track_bg = rail,
    .scroll_thumb_bg = lime,

    .browse_path_fg = label,
    .browse_error_fg = warning,
    .browse_empty_fg = sage,
    .browse_dir_fg = mint,

    .playlist_empty_fg = sage,
    .playlist_title_fg = label,
    .playlist_playing_fg = bright,
    .playlist_playing_bg = forest,
    .playlist_played_fg = sage,
    .playlist_dead_fg = muted,
    .playlist_dead_mark_fg = warning,

    .viz_notice_fg = label,
    .inst_title_fg = lime,
    .inst_label_fg = label,
    .inst_flag_on_fg = acid,
    .inst_flag_off_fg = muted,
    .inst_value_fg = bright,
    .gauge_on_fg = acid,
    .gauge_off_fg = rail,
    .order_title_fg = lime,
    .order_row_fg = paper,
    .order_skip_fg = muted,
    .order_cur_fg = bright,
    .order_cur_bg = forest,
    .pat_bar_bg = panel,
    .pat_bar_fg = paper,
    .pat_head_fg = lime,
    .pat_gutter_fg = sage,
    .note_fg = bright,
    .note_empty_fg = muted,
    .inst_cell_fg = acid,
    .fx_fg = mint,
    .pat_sep_fg = rail,
    .pat_cur_fg = ink,
    .pat_cur_bg = acid,

    .spectrum_frame_fg = frame,
    .spectrum_title_fg = lime,
    .spec_digit_on_fg = acid,
    .spec_digit_off_fg = muted,
    .analyzer_base_fg = frame,
    .freq_label_fg = sage,

    .info_bar_bg = toolbar,
    .info_dim_fg = sage,
    .info_label_fg = label,
    .info_value_fg = bright,
    .loop_badge_on_fg = lime,
    .loop_badge_off_fg = muted,
    .rate_value_fg = mint,
    .peak_label_fg = label,
    .meter_off_fg = rail,
    .master_label_fg = label,
    .vu_empty_fg = rail,

    .trk_summary_fg = label,
    .trk_focus_fg = ink,
    .trk_focus_bg = lime,
    .trk_live_fg = acid,
    .vol_cell_fg = lime,
    .fx_letter_fg = violet,
    .ch_pcm_fg = violet,
    .ch_control_fg = sage,
    .ch_drum_fg = lemon,
    .ch_4op_fg = mint,
    .ch_page_fg = label,
    .macro_pos_fg = lime,
    .note_fixed_fg = lemon,
    .voice_key_on_fg = acid,
    .voice_key_off_fg = muted,
    .dump_reg_fg = mint,
    .dump_val_fg = bright,
    .seq_track_fg = lime,
    .seq_event_fg = paper,
    .order_ptr_fg = mint,
};

pub const vu_stops = [3]VuStop{
    .{ .pos = 0.0, .rgb = emerald.rgb },
    .{ .pos = 0.55, .rgb = acid.rgb },
    .{ .pos = 1.0, .rgb = lemon.rgb },
};

pub const peak_stops = [3]VuStop{
    .{ .pos = 0.0, .rgb = frame.rgb },
    .{ .pos = 0.7, .rgb = violet.rgb },
    .{ .pos = 1.0, .rgb = bright.rgb },
};

pub const theme = Theme.init(@This());

test "Toxic keeps text and controls visible on their backgrounds" {
    try @import("../theme_contrast.zig").expectReadableControls(theme);
}

test "Toxic separates lit meters from their empty cells across the gradient" {
    try @import("../theme_contrast.zig").expectMeterContrast(theme);
}
