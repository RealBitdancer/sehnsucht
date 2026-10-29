//
// Copyright (c) 2026 Bitdancer (github.com/RealBitdancer).
// SPDX-License-Identifier: MIT
//

const std = @import("std");
const fmt = @import("format.zig");
const view = @import("view.zig");

pub const operator_offsets = [_]u16{ 0, 1, 2, 8, 9, 10, 16, 17, 18 };
pub const fnum_notes_340 = [_]u16{340} ++ view.standard_fnum_notes[0..11].*;
pub const fnum_notes_343 = [_]u16{343} ++ view.standard_fnum_notes[0..11].*;

pub fn enableWaveSelect(chip: fmt.Chip) void {
    chip.writeReg(0x01, 0x20);
}

pub const SbiPatch = extern struct {
    characteristic: [2]u8,
    levels: [2]u8,
    attack_decay: [2]u8,
    sustain_release: [2]u8,
    waveforms: [2]u8,
    feedback: u8,

    pub fn apply(self: SbiPatch, chip: fmt.Chip, channel: u8) void {
        const offset = operator_offsets[channel];
        const regs = [_]u16{ 0x20, 0x40, 0x60, 0x80, 0xe0 };
        const pairs = [_][2]u8{ self.characteristic, self.levels, self.attack_decay, self.sustain_release, self.waveforms };
        for (regs, pairs) |reg, pair| {
            chip.writeReg(reg + offset, pair[0]);
            chip.writeReg(reg + offset + 3, pair[1]);
        }
        chip.writeReg(0xc0 + channel, self.feedback);
    }

    pub fn oplPatch(self: SbiPatch) view.OplPatch {
        var out = view.OplPatch{
            .feedback = @truncate(self.feedback >> 1),
            .additive = self.feedback & 1 != 0,
        };
        for (0..2) |i| {
            out.ops[i] = fmt.operatorParams(self.characteristic[i], self.levels[i], self.attack_decay[i], self.sustain_release[i], self.waveforms[i]);
        }
        return out;
    }
};

pub fn channelRegister(channel: u8, base: u16) u16 {
    return base + channel % 9 + @as(u16, channel / 9) * 0x100;
}

pub fn operatorOffset(channel: u8) u16 {
    return operator_offsets[channel % 9] + @as(u16, channel / 9) * 0x100;
}

pub fn operator(chip: fmt.Chip, offset: u16, op: view.OperatorParams, volume: u8) void {
    const flags = @as(u8, @intFromBool(op.tremolo)) << 7 | @as(u8, @intFromBool(op.vibrato)) << 6 | @as(u8, @intFromBool(op.sustaining)) << 5 | @as(u8, @intFromBool(op.ksr)) << 4;
    chip.writeReg(0x20 + offset, flags | op.mult);
    level(chip, offset, op, volume);
    chip.writeReg(0x60 + offset, @as(u8, op.attack) << 4 | op.decay);
    chip.writeReg(0x80 + offset, @as(u8, op.sustain) << 4 | op.release);
    chip.writeReg(0xe0 + offset, op.wave);
}

pub fn level(chip: fmt.Chip, offset: u16, op: view.OperatorParams, volume: u8) void {
    const amplitude: u8 = @intCast((@as(u16, 63 - @as(u8, op.level)) * volume + 63) / 127);
    chip.writeReg(0x40 + offset, @as(u8, op.ksl) << 6 | (63 - amplitude));
}

pub fn patch(chip: fmt.Chip, channel: u8, ins: view.OplPatch, volume: u8) void {
    for (0..ins.op_count) |i| {
        const offset = operatorOffset(channel + @as(u8, if (i >= 2) 3 else 0)) + @as(u16, if (i % 2 == 1) 3 else 0);
        operator(chip, offset, ins.ops[i], if (carrier(ins, i)) volume else 127);
    }
    pan(chip, channel, ins, 64);
}

pub fn carrier(ins: view.OplPatch, index: usize) bool {
    if (ins.op_count != 4) return index == 1 or ins.additive;
    return switch (index) {
        0 => ins.algorithm & 2 != 0,
        1 => ins.algorithm == 1,
        2 => ins.algorithm == 3,
        else => true,
    };
}

pub fn patchLevel(chip: fmt.Chip, channel: u8, ins: view.OplPatch, volume: u8) void {
    for (0..ins.op_count) |i| {
        if (!carrier(ins, i)) continue;
        const offset = operatorOffset(channel + @as(u8, if (i >= 2) 3 else 0)) + @as(u16, if (i % 2 == 1) 3 else 0);
        level(chip, offset, ins.ops[i], volume);
    }
}

pub fn pan(chip: fmt.Chip, channel: u8, ins: view.OplPatch, position: u8) void {
    const speakers: u8 = if (position < 32) 0x10 else if (position >= 96) 0x20 else 0x30;
    chip.writeReg(channelRegister(channel, 0xc0), @as(u8, ins.feedback) << 1 | (if (ins.op_count == 4) (ins.algorithm >> 1) & 1 else @as(u8, @intFromBool(ins.additive))) | speakers);
    if (ins.op_count == 4) chip.writeReg(channelRegister(channel + 3, 0xc0), @as(u8, ins.feedback2) << 1 | (ins.algorithm & 1) | speakers);
}

pub fn frequency(note: f64) u16 {
    var fnum = 440.0 * std.math.pow(f64, 2, (std.math.clamp(note, 0, 127) - 69) / 12) * 1048576.0 / 49716.0;
    var block: u16 = 0;
    while (fnum > 1023 and block < 7) : (block += 1) fnum /= 2;
    return block << 10 | @as(u16, @intFromFloat(@min(1023, @round(fnum))));
}

pub fn pitch(chip: fmt.Chip, channel: u8, note: f64, keyed: bool) void {
    const f = frequency(note);
    chip.writeReg(channelRegister(channel, 0xa0), @truncate(f));
    chip.writeReg(channelRegister(channel, 0xb0), @as(u8, @intCast(f >> 8)) | if (keyed) @as(u8, 0x20) else 0);
}

pub fn off(chip: fmt.Chip, channel: u8) void {
    chip.writeReg(channelRegister(channel, 0xb0), 0);
}

pub fn bankOperator(bytes: []const u8, wave: u8) view.OperatorParams {
    return .{
        .ksl = @truncate(bytes[0]),
        .mult = @truncate(bytes[1]),
        .attack = @truncate(bytes[3]),
        .sustain = @truncate(bytes[4]),
        .sustaining = bytes[5] != 0,
        .decay = @truncate(bytes[6]),
        .release = @truncate(bytes[7]),
        .level = @truncate(bytes[8]),
        .tremolo = bytes[9] != 0,
        .vibrato = bytes[10] != 0,
        .ksr = bytes[11] != 0,
        .wave = @truncate(wave),
    };
}

test "SBI patch feeds the same operators to the chip and instrument view" {
    const bytes = [_]u8{ 1, 2, 3, 4, 5, 6, 7, 8, 2, 3, 0x1d };
    const ins = std.mem.bytesToValue(SbiPatch, &bytes);
    var rec = fmt.TestChip{};
    enableWaveSelect(rec.chip());
    ins.apply(rec.chip(), 8);
    const registers = [_]u16{ 0x32, 0x35, 0x52, 0x55, 0x72, 0x75, 0x92, 0x95, 0xf2, 0xf5, 0xc8 };
    try std.testing.expectEqual(@as(usize, 12), rec.writes);
    try std.testing.expectEqual(@as(u8, 0x20), rec.regs[1]);
    for (registers, bytes) |reg, value| try std.testing.expectEqual(value, rec.regs[reg]);
    const patch_view = ins.oplPatch();
    try std.testing.expectEqualDeep(fmt.operatorParams(1, 3, 5, 7, 2), patch_view.ops[0]);
    try std.testing.expectEqualDeep(fmt.operatorParams(2, 4, 6, 8, 3), patch_view.ops[1]);
    try std.testing.expectEqual(@as(u3, 6), patch_view.feedback);
    try std.testing.expect(patch_view.additive);
}
