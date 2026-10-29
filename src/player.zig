//
// Copyright (c) 2026 Bitdancer (github.com/RealBitdancer).
// SPDX-License-Identifier: MIT
//

const std = @import("std");
const Io = std.Io;

const AudioEngine = @import("audioengine.zig").AudioEngine;
const Bridge = @import("bridge.zig").Bridge;
const format = @import("format.zig");
const playlist = @import("playlist.zig");
const view = @import("view.zig");
const visualizer = @import("visualizer.zig");

pub const Loaded = struct {
    src: format.MusicSource,
    track: format.TrackInfo,
    views: view.SourceViews,
    display_name: []const u8,
    system: []const u8,
};

pub fn assembleTrack(
    gpa: std.mem.Allocator,
    engine: *AudioEngine,
    path: []const u8,
    raw: []const u8,
    resources: []const format.Resource,
    tick_rate_hz: u32,
    track_index: u32,
) !Loaded {
    const src = try engine.load(gpa, path, raw, resources, tick_rate_hz, track_index);
    errdefer src.deinit(gpa);
    const track = src.info();
    const viz = visualizer.find(track.visualizer) orelse return error.UnknownVisualizer;
    const views = src.views();
    if (!view.ViewCaps.subsetOf(viz.requires, views.caps())) {
        return error.MissingVisualizerData;
    }
    return .{
        .src = src,
        .track = track,
        .views = views,
        .display_name = track.title orelse format.basenameOf(path),
        .system = track.chip.label(),
    };
}

pub const TrackInput = struct {
    path: []u8,
    bytes: []u8,
    resources: []format.Resource = &.{},

    pub fn init(gpa: std.mem.Allocator, path: []const u8, bytes: []const u8, from: []const format.Resource) !TrackInput {
        var input: TrackInput = .{ .path = try gpa.dupe(u8, path), .bytes = &.{} };
        errdefer input.deinit(gpa);
        input.bytes = try gpa.dupe(u8, bytes);
        const resources = try gpa.alloc(format.Resource, from.len);
        var copied: usize = 0;
        errdefer {
            for (resources[0..copied]) |r| r.deinit(gpa);
            gpa.free(resources);
        }
        for (from, resources) |src, *dst| {
            const name = try gpa.dupe(u8, src.name);
            errdefer gpa.free(name);
            dst.* = .{ .name = name, .data = try gpa.dupe(u8, src.data), .candidate = src.candidate };
            copied += 1;
        }
        input.resources = resources;
        return input;
    }

    pub fn deinit(self: TrackInput, gpa: std.mem.Allocator) void {
        gpa.free(self.path);
        gpa.free(self.bytes);
        for (self.resources) |r| r.deinit(gpa);
        gpa.free(self.resources);
    }
};

pub const Direction = enum(i2) {
    next = 1,
    prev = -1,
};

fn buildOrder(order: []usize, shuffle: bool, current: usize, rng: std.Random) void {
    for (order, 0..) |*slot, i| slot.* = i;
    if (!shuffle or order.len == 0) return;
    rng.shuffle(usize, order);
    const cur_pos = std.mem.findScalar(usize, order, current) orelse 0;
    std.mem.swap(usize, &order[0], &order[cur_pos]);
}

fn reshuffleWrap(order: []usize, entries: []const playlist.PlaylistEntry, rng: std.Random, dir: Direction, current: usize) ?usize {
    rng.shuffle(usize, order);
    const pos: usize = if (dir == .next) 0 else order.len - 1;
    for (0..order.len) |i| {
        const candidate = if (dir == .next) i else order.len - 1 - i;
        const idx = order[candidate];
        if (idx == current or entries[idx].unplayable) continue;
        std.mem.swap(usize, &order[pos], &order[candidate]);
        return idx;
    }
    return if (entries[current].unplayable) null else current;
}

fn seedRng(io: Io) std.Random.DefaultPrng {
    var seed: [8]u8 = undefined;
    io.random(&seed);
    return .init(std.mem.readInt(u64, &seed, .little));
}

pub const Player = struct {
    gpa: std.mem.Allocator,
    io: Io,
    engine: *AudioEngine,
    bridge: *Bridge,
    playlist: playlist.Playlist = .{},
    index: usize = 0,
    order: []usize = &.{},
    shuffle: bool = false,
    loop_all: bool = false,
    tick_rate_hz: u32,
    live_rate_hz: u32 = 0,
    track_index: u32,
    src: ?format.MusicSource,
    input: ?TrackInput = null,
    detached_path: ?[]u8 = null,

    pub const Config = struct {
        playlist: *playlist.Playlist,
        tick_rate_hz: u32 = 0,
        track_index: u32 = 0,
    };

    pub fn init(
        gpa: std.mem.Allocator,
        io: Io,
        engine: *AudioEngine,
        bridge: *Bridge,
        config: Config,
    ) !Player {
        var self = Player{
            .gpa = gpa,
            .io = io,
            .engine = engine,
            .bridge = bridge,
            .tick_rate_hz = config.tick_rate_hz,
            .track_index = config.track_index,
            .src = null,
        };
        try self.replacePlaylist(config.playlist);
        return self;
    }

    pub fn replacePlaylist(self: *Player, list: *playlist.Playlist) !void {
        const order = try self.gpa.alloc(usize, list.entries.len);
        errdefer self.gpa.free(order);
        if (self.src != null and !self.isDetached() and self.playlist.entries.len > 0) {
            self.detached_path = try self.gpa.dupe(u8, self.playlist.entries[self.index].path);
        }
        self.gpa.free(self.order);
        self.order = order;
        self.playlist.deinit(self.gpa);
        self.playlist = list.*;
        list.* = .{};
        self.index = 0;
        self.rebuildOrder();
    }

    pub fn multi(self: *const Player) bool {
        return self.playlist.entries.len > 1;
    }

    pub fn isDetached(self: *const Player) bool {
        return self.detached_path != null;
    }

    pub fn clearDetached(self: *Player) void {
        if (self.detached_path) |p| self.gpa.free(p);
        self.detached_path = null;
    }

    pub fn rateForIndex(self: *const Player, idx: usize) u32 {
        if (self.live_rate_hz != 0) return self.live_rate_hz;
        if (self.tick_rate_hz != 0) return self.tick_rate_hz;
        return self.playlist.entries[idx].rate;
    }

    pub fn deinitSource(self: *Player) void {
        if (self.src) |s| {
            self.engine.source = null;
            s.deinit(self.gpa);
        }
        self.src = null;
        if (self.input) |input| input.deinit(self.gpa);
        self.input = null;
    }

    pub fn keepInput(self: *Player, path: []const u8, bytes: []const u8, from: []const format.Resource) !void {
        const input = try TrackInput.init(self.gpa, path, bytes, from);
        if (self.input) |old| old.deinit(self.gpa);
        self.input = input;
    }

    /// A rebuilt source is returned and must replace the old one wherever it is shown.
    pub fn seek(self: *Player, frames: u64) !?format.MusicSource {
        const src = self.src orelse return null;
        const input = if (self.input) |*kept| kept else return null;
        const duration = src.durationFrames() orelse return null;
        const target = @min(frames, duration -| 1);
        const was_started = self.engine.started;
        self.engine.stop();
        errdefer if (was_started) self.engine.start() catch {};
        const ended = self.bridge.halt_at_songend.load(.acquire) and self.bridge.loop_count.load(.acquire) > 0;
        const parked = ended and self.bridge.paused.load(.acquire) and self.engine.boundary == .none;
        const fresh = self.engine.load(self.gpa, input.path, input.bytes, input.resources, src.getTickRate() orelse 0, self.track_index) catch |err| {
            self.engine.source = src;
            return err;
        };
        errdefer {
            self.engine.source = src;
            fresh.deinit(self.gpa);
        }
        self.engine.source = fresh;
        self.bridge.branch_request.store(std.math.maxInt(u32), .release);
        self.bridge.position_frames.store(0, .release);
        if (ended) self.bridge.loop_count.store(0, .release);
        self.engine.skip(target);
        self.engine.publishState();
        if (parked) self.bridge.paused.store(false, .release);
        if (was_started) try self.engine.start();
        self.src = fresh;
        src.deinit(self.gpa);
        return fresh;
    }

    pub fn retargetArchiveTrack(self: *Player, index: u32) !bool {
        const existing = self.src orelse return false;
        if (existing.vtable.selectArchiveTrack == null) return false;
        self.engine.stop();
        errdefer if (self.src != null) self.engine.start() catch {};
        const selected = self.engine.selectArchiveTrack(self.gpa, index) catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => false,
        };
        if (!selected) {
            try self.engine.start();
            return false;
        }
        const src = self.engine.source.?;
        self.src = src;
        self.track_index = src.info().archive_track_index;
        self.bridge.resetTrackState();
        self.bridge.paused.store(false, .release);
        try self.engine.start();
        return true;
    }

    pub fn deinit(self: *Player) void {
        self.deinitSource();
        self.clearDetached();
        self.playlist.deinit(self.gpa);
        self.gpa.free(self.order);
    }

    fn rebuildOrder(self: *Player) void {
        if (self.order.len == 0) return;
        var prng = seedRng(self.io);
        buildOrder(self.order, self.shuffle, self.index, prng.random());
    }

    pub fn toggleShuffle(self: *Player) void {
        if (!self.multi()) return;
        self.shuffle = !self.shuffle;
        self.rebuildOrder();
    }

    pub fn toggleLoop(self: *Player) void {
        if (!self.multi()) return;
        self.loop_all = !self.loop_all;
    }

    fn playPos(self: *const Player) usize {
        if (!self.shuffle) return self.index;
        return std.mem.findScalar(usize, self.order, self.index).?;
    }

    pub fn canStep(self: *const Player, dir: Direction) bool {
        if (!self.multi()) return false;
        const candidates = if (self.loop_all) self.order else switch (dir) {
            .prev => self.order[0..self.playPos()],
            .next => self.order[self.playPos() + 1 ..],
        };
        for (candidates) |idx| {
            if (!self.playlist.entries[idx].unplayable) return true;
        }
        return false;
    }

    pub fn stepOrder(self: *Player, dir: Direction) ?usize {
        if (!self.multi()) return null;
        const n = self.order.len;
        var pos = self.playPos();
        for (0..n) |_| {
            const at_end = switch (dir) {
                .next => pos == n - 1,
                .prev => pos == 0,
            };
            if (at_end) {
                if (!self.loop_all) return null;
                if (self.shuffle) {
                    var prng = seedRng(self.io);
                    return reshuffleWrap(self.order, self.playlist.entries, prng.random(), dir, self.index);
                }
                pos = if (dir == .next) 0 else n - 1;
            } else {
                pos = if (dir == .next) pos + 1 else pos - 1;
            }
            const idx = self.order[pos];
            if (!self.playlist.entries[idx].unplayable) return idx;
        }
        return null;
    }
};

// --- tests -------------------------------------------------------------------

test "stepOrder and canStep pass over unplayable entries" {
    const gpa = std.testing.allocator;
    var threaded: std.Io.Threaded = .init(gpa, .{});
    defer threaded.deinit();
    const io = threaded.io();

    const entries = [_][]const u8{ "a.hsc", "b.vgm", "c.imf", "d.dro" };
    var list = try playlist.Playlist.fromPaths(gpa, &entries);
    defer list.deinit(gpa);
    var p = try Player.init(gpa, io, undefined, undefined, .{ .playlist = &list });
    defer p.deinit();

    p.playlist.entries[1].unplayable = true;
    try std.testing.expectEqual(@as(?usize, 2), p.stepOrder(.next));
    p.index = 2;
    try std.testing.expect(p.canStep(.prev));
    try std.testing.expect(p.canStep(.next));

    try std.testing.expectEqual(@as(?usize, 0), p.stepOrder(.prev));

    p.index = 2;
    p.playlist.entries[0].unplayable = true;
    p.playlist.entries[3].unplayable = true;
    try std.testing.expectEqual(@as(?usize, null), p.stepOrder(.next));
    try std.testing.expectEqual(@as(?usize, null), p.stepOrder(.prev));
    try std.testing.expect(!p.canStep(.next));
    try std.testing.expect(!p.canStep(.prev));

    p.loop_all = true;
    try std.testing.expectEqual(@as(?usize, 2), p.stepOrder(.next));
    try std.testing.expect(p.canStep(.next));

    p.playlist.entries[2].unplayable = true;
    try std.testing.expectEqual(@as(?usize, null), p.stepOrder(.next));
    try std.testing.expect(!p.canStep(.next));
    try std.testing.expect(!p.canStep(.prev));
}

test "canStep advertises only steps stepOrder can take in shuffle mode" {
    const gpa = std.testing.allocator;
    var threaded: std.Io.Threaded = .init(gpa, .{});
    defer threaded.deinit();
    const io = threaded.io();

    const entries = [_][]const u8{ "a.hsc", "b.vgm", "c.imf", "d.dro" };
    var list = try playlist.Playlist.fromPaths(gpa, &entries);
    defer list.deinit(gpa);
    var p = try Player.init(gpa, io, undefined, undefined, .{ .playlist = &list });
    defer p.deinit();
    p.shuffle = true;

    try std.testing.expect(p.canStep(.next));
    try std.testing.expect(!p.canStep(.prev));
    try std.testing.expectEqual(@as(?usize, null), p.stepOrder(.prev));

    p.index = entries.len - 1;
    try std.testing.expect(p.canStep(.prev));
    try std.testing.expect(!p.canStep(.next));
    try std.testing.expectEqual(@as(?usize, null), p.stepOrder(.next));
}

fn initOomBody(gpa: std.mem.Allocator, io: Io) !void {
    var list = try playlist.Playlist.fromPaths(gpa, &.{ "a.hsc", "b.vgm" });
    defer list.deinit(gpa);
    var p = try Player.init(gpa, io, undefined, undefined, .{ .playlist = &list });
    defer p.deinit();
    try std.testing.expectEqual(@as(usize, 0), list.entries.len);
    try std.testing.expectEqual(@as(?usize, 1), p.stepOrder(.next));
}

test "playlist ownership passes to Player only on successful initialization" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, initOomBody, .{std.testing.io});
}

fn replacePlaylistOomBody(gpa: std.mem.Allocator, io: Io) !void {
    var first = try playlist.parse(gpa, "first.m3u", "#PLAYLIST:First List\n#EXTINF:-1,A\na.hsc\nb.vgm\n");
    defer first.deinit(gpa);
    var p = try Player.init(gpa, io, undefined, undefined, .{ .playlist = &first });
    defer p.deinit();

    p.playlist.entries[1].played = true;
    p.playlist.entries[0].unplayable = true;
    p.index = 1;
    var second = try playlist.parse(gpa, "second.m3u", "#PLAYLIST:Second List\nc.imf\n#EXTINF:-1 rate=700,D\nd.dro\ne.hsc\n");
    defer second.deinit(gpa);
    p.replacePlaylist(&second) catch |err| {
        try std.testing.expectEqual(@as(usize, 3), second.entries.len);
        try std.testing.expectEqual(@as(usize, 2), p.playlist.entries.len);
        try std.testing.expectEqualStrings("a.hsc", p.playlist.entries[0].path);
        try std.testing.expectEqualStrings("b.vgm", p.playlist.entries[1].path);
        try std.testing.expectEqualStrings("A", p.playlist.entries[0].title.?);
        try std.testing.expect(p.playlist.entries[1].title == null);
        try std.testing.expectEqualStrings("First List", p.playlist.name);
        try std.testing.expectEqual(@as(usize, 2), p.order.len);
        try std.testing.expectEqual(@as(usize, 1), p.index);
        try std.testing.expect(p.playlist.entries[1].played);
        try std.testing.expect(p.playlist.entries[0].unplayable);
        return err;
    };
    try std.testing.expectEqual(@as(usize, 0), second.entries.len);
    try std.testing.expectEqual(@as(usize, 3), p.playlist.entries.len);
    try std.testing.expectEqualStrings("c.imf", p.playlist.entries[0].path);
    try std.testing.expectEqualStrings("D", p.playlist.entries[1].title.?);
    try std.testing.expectEqual(@as(u32, 700), p.rateForIndex(1));
    try std.testing.expectEqualStrings("Second List", p.playlist.name);
    try std.testing.expectEqual(@as(usize, 0), p.index);
    try std.testing.expectEqualSlices(usize, &.{ 0, 1, 2 }, p.order);
    for (p.playlist.entries) |entry| try std.testing.expect(!entry.played and !entry.unplayable);
}

test "seek rebuilds the decoder from the kept input and runs it ahead to the target" {
    const gpa = std.testing.allocator;
    const opal = @import("opal");
    var threaded: std.Io.Threaded = .init(gpa, .{});
    defer threaded.deinit();

    var data: [4 + 64 * 4]u8 = undefined;
    @memcpy(data[0..4], &[_]u8{ 0x00, 0x00, 0x00, 0x00 });
    for (0..64) |i| @memcpy(data[4 + i * 4 ..][0..4], &[_]u8{ 0xa0, @intCast(i + 1), 0x10, 0x00 });

    var br = Bridge{};
    var engine = AudioEngine{ .bridge = &br, .device = undefined, .chip = opal.Opal.init(44100) };
    var p = Player{
        .gpa = gpa,
        .io = threaded.io(),
        .engine = &engine,
        .bridge = &br,
        .index = 0,
        .tick_rate_hz = 0,
        .track_index = 0,
        .src = null,
    };
    defer p.deinit();
    p.src = try engine.load(gpa, "song.imf", &data, &.{}, 0, 0);
    engine.source = p.src;
    try p.keepInput("song.imf", &data, &.{});

    const duration = p.src.?.durationFrames().?;
    const target = duration / 3;
    const first = p.src.?;
    const rebuilt = (try p.seek(target)).?;
    try std.testing.expect(rebuilt.ptr != first.ptr);
    try std.testing.expectEqual(rebuilt.ptr, p.src.?.ptr);
    try std.testing.expectEqual(rebuilt.ptr, engine.source.?.ptr);
    try std.testing.expectEqual(target, br.position_frames.load(.acquire));
    const fnum = engine.chip.chan[0].f_number & 0xff;
    try std.testing.expect(fnum > 1);

    _ = try p.seek(duration * 2);
    try std.testing.expectEqual(duration - 1, br.position_frames.load(.acquire));
    try std.testing.expectEqual(@as(u16, 64), engine.chip.chan[0].f_number & 0xff);
    _ = try p.seek(target);
    try std.testing.expectEqual(target, br.position_frames.load(.acquire));
    try std.testing.expectEqual(fnum, engine.chip.chan[0].f_number & 0xff);

    p.src.?.setTickRate(700);
    br.position_frames.store(12345, .release);
    const fast_target = p.src.?.durationFrames().? / 2;
    _ = try p.seek(fast_target);
    var ref_br = Bridge{};
    var ref = AudioEngine{ .bridge = &ref_br, .device = undefined, .chip = opal.Opal.init(44100) };
    const ref_src = try ref.load(gpa, "song.imf", &data, &.{}, 700, 0);
    defer ref_src.deinit(gpa);
    ref.source = ref_src;
    ref.skip(fast_target);
    try std.testing.expectEqual(fast_target, br.position_frames.load(.acquire));
    try std.testing.expectEqual(ref.chip.chan[0].f_number & 0xff, engine.chip.chan[0].f_number & 0xff);

    br.halt_at_songend.store(true, .release);
    br.loop_count.store(1, .release);
    br.paused.store(true, .release);
    br.branch_request.store(3, .release);
    _ = try p.seek(target);
    try std.testing.expectEqual(@as(u32, 0), br.loop_count.load(.acquire));
    try std.testing.expect(!br.paused.load(.acquire));
    try std.testing.expectEqual(std.math.maxInt(u32), br.branch_request.load(.acquire));

    br.loop_count.store(1, .release);
    br.paused.store(true, .release);
    engine.boundary = .park;
    _ = try p.seek(target);
    try std.testing.expectEqual(@as(u32, 0), br.loop_count.load(.acquire));
    try std.testing.expect(br.paused.load(.acquire));
}

test "system metadata cannot change the chip label or voice count" {
    const info = format.TrackInfo{ .format_name = "VGM", .system = "OPL2", .chip = .dual_opl3 };
    try std.testing.expectEqualStrings("Dual OPL3", info.chip.label());
    try std.testing.expectEqual(36, info.chip.voiceCount());
    try std.testing.expectEqual(18, view.ChipKind.dual_opl2.voiceCount());
    try std.testing.expectEqual(9, view.ChipKind.opl2.voiceCount());
}

test "replacePlaylist keeps the old list intact on allocation failure" {
    var threaded: std.Io.Threaded = .init(std.testing.allocator, .{});
    defer threaded.deinit();
    try std.testing.checkAllAllocationFailures(
        std.testing.allocator,
        replacePlaylistOomBody,
        .{threaded.io()},
    );
}

test "buildOrder without shuffle is identity" {
    var order = [_]usize{ 0, 0, 0, 0 };
    var prng = std.Random.DefaultPrng.init(1);
    buildOrder(&order, false, 2, prng.random());
    try std.testing.expectEqualSlices(usize, &.{ 0, 1, 2, 3 }, &order);
}

test "reshuffleWrap covers every track and never opens with the current one" {
    var order = [_]usize{ 0, 1, 2, 3, 4 };
    const entries: [5]playlist.PlaylistEntry = @splat(.{ .path = "song.imf" });
    var prng = std.Random.DefaultPrng.init(7);
    for (0..20) |_| {
        const next = reshuffleWrap(&order, &entries, prng.random(), .next, 2);
        try std.testing.expectEqual(order[0], next.?);
        try std.testing.expect(order[0] != 2);
        var seen: [5]bool = @splat(false);
        for (order) |idx| {
            try std.testing.expect(idx < 5);
            try std.testing.expect(!seen[idx]);
            seen[idx] = true;
        }
        const prev = reshuffleWrap(&order, &entries, prng.random(), .prev, 4);
        try std.testing.expectEqual(order[4], prev.?);
        try std.testing.expect(order[4] != 4);
    }
}

test "shuffle wraps skip failed tracks before considering a repeat" {
    var order = [_]usize{ 0, 1, 2, 3, 4 };
    var entries: [5]playlist.PlaylistEntry = @splat(.{ .path = "song.imf", .unplayable = true });
    var prng = std.Random.DefaultPrng.init(17);
    try std.testing.expect(reshuffleWrap(&order, &entries, prng.random(), .next, 3) == null);
    entries[3].unplayable = false;
    try std.testing.expectEqual(@as(?usize, 3), reshuffleWrap(&order, &entries, prng.random(), .prev, 3));
    entries[1].unplayable = false;
    for (0..20) |_| {
        try std.testing.expectEqual(@as(?usize, 1), reshuffleWrap(&order, &entries, prng.random(), .next, 3));
        try std.testing.expectEqual(@as(?usize, 1), reshuffleWrap(&order, &entries, prng.random(), .prev, 3));
    }
}

test "buildOrder shuffle keeps current first and covers every track" {
    var order = [_]usize{ 0, 0, 0, 0, 0 };
    var prng = std.Random.DefaultPrng.init(42);
    buildOrder(&order, true, 3, prng.random());
    try std.testing.expectEqual(@as(usize, 3), order[0]);
    var seen: [5]bool = @splat(false);
    for (order) |idx| {
        try std.testing.expect(idx < 5);
        try std.testing.expect(!seen[idx]);
        seen[idx] = true;
    }
}
