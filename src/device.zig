//! The optional `ztcl::device` command (capability `device`): the
//! vibration, the haptics, the battery, and the network state of a phone
//! (docs/dev/device-apis.md, stage 1).
//!
//!   ztcl::device vibrate MS | -pattern {ON OFF ON ...}
//!   ztcl::device haptic light|medium|heavy|success|warning|error
//!   ztcl::device battery
//!   ztcl::device network
//!   ztcl::device watch battery|network -command SCRIPT
//!   ztcl::device cancel HANDLE
//!
//! ztcl has no code of a platform here. The embedder gives
//! `Interp.device_host`, a table of functions; each one is null when the
//! host has no such service, and the command then gives the error
//! `ZTCL DEVICE UNAVAILABLE`. ztk fills the table on Android and iOS.
//!
//! A watch gives a handle. The host sends each change to the `Sink` of
//! the interpreter, from any thread: the sink keeps the readings in a
//! ring under a lock, and the event loop (`event.zig`) runs the script
//! of each one with its dict appended. While a watch is active, the wait
//! of the loop is at most `poll_us`, since a host thread has no way to
//! wake it. An embedder with a loop of its own sees an active watch in
//! `event.hasWatches`. `cancel` stops a watch; a handle that ended is no
//! error. The interpreter stops each watch when it ends.
//!
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const interp = @import("interp.zig");
const value = @import("value.zig");
const thread = @import("thread.zig");
const Interp = interp.Interp;
const Value = value.Value;
const Error = interp.Error;

pub const BatteryState = enum { charging, full, unplugged, unknown };

/// The battery: the level in percent, or -1 when the host has no level.
pub const Battery = struct { level: i32 = -1, state: BatteryState = .unknown };

pub const NetKind = enum { wifi, cellular, ethernet, none };

/// The network state. `metered` is a network that costs (iOS
/// `isExpensive`), and `constrained` the Low Data Mode of iOS or the
/// Data Saver of Android.
pub const Network = struct { connected: bool = false, kind: NetKind = .none, metered: bool = false, constrained: bool = false };

pub const Haptic = enum { light, medium, heavy, success, warning, @"error" };

/// The things that a watch follows.
pub const Watched = enum { battery, network };

/// One reading of a watch, from the host.
pub const Reading = union(Watched) { battery: Battery, network: Network };

/// The table of the embedder. Each function gives false, or null, when
/// the host cannot do it now. `watch` starts to send each change of
/// `what` to `sink` with `handle`, from any thread, and `stop` ends it:
/// after `stop` returns, the host posts no more for that handle, since
/// the interpreter frees the sink when it ends.
pub const Host = struct {
    ctx: ?*anyopaque = null,
    battery: ?*const fn (ctx: ?*anyopaque) ?Battery = null,
    network: ?*const fn (ctx: ?*anyopaque) ?Network = null,
    /// The times in milliseconds: on, off, on, and so on.
    vibrate: ?*const fn (ctx: ?*anyopaque, pattern: []const u32) bool = null,
    haptic: ?*const fn (ctx: ?*anyopaque, kind: Haptic) bool = null,
    watch: ?*const fn (ctx: ?*anyopaque, sink: *Sink, handle: u32, what: Watched) bool = null,
    stop: ?*const fn (ctx: ?*anyopaque, handle: u32) void = null,
};

/// The longest wait of the event loop while a watch is active.
pub const poll_us: i64 = 20_000;
/// The most times of a pattern, and the longest time of one.
pub const max_pattern = 64;
pub const max_ms = 10_000;

/// The readings that wait for the event loop. A host thread calls
/// `post`; the ring keeps the newest `ring_len` of them.
pub const Sink = struct {
    const ring_len = 256;
    lock: thread.Lock = .{},
    items: [ring_len]Item = undefined,
    head: usize = 0,
    len: usize = 0,

    pub const Item = struct { handle: u32, reading: Reading };

    /// Adds a reading of the watch `handle`. Safe from any thread.
    pub fn post(s: *Sink, handle: u32, reading: Reading) void {
        s.lock.lock();
        defer s.lock.unlock();
        if (s.len == ring_len) {
            s.head = (s.head + 1) % ring_len;
            s.len -= 1;
        }
        s.items[(s.head + s.len) % ring_len] = .{ .handle = handle, .reading = reading };
        s.len += 1;
    }

    fn take(s: *Sink, out: []Item) usize {
        s.lock.lock();
        defer s.lock.unlock();
        const n = @min(out.len, s.len);
        for (out[0..n]) |*o| {
            o.* = s.items[s.head];
            s.head = (s.head + 1) % ring_len;
        }
        s.len -= n;
        return n;
    }

    fn waiting(s: *Sink) bool {
        s.lock.lock();
        defer s.lock.unlock();
        return s.len > 0;
    }
};

/// The state of an interpreter: the sink and the scripts of the watches.
pub const State = struct {
    sink: Sink = .{},
    next: u32 = 1,
    scripts: std.AutoHashMapUnmanaged(u32, []const u8) = .empty,
};

pub fn register(it: *Interp) std.mem.Allocator.Error!void {
    try it.register("ztcl::device", cmdDevice);
}

fn state(it: *Interp) Error!*State {
    if (it.device) |s| return s;
    const s = try it.alloc().create(State);
    s.* = .{};
    it.device = s;
    return s;
}

/// True while a watch is active, so the event loop polls.
pub fn active(it: *Interp) bool {
    const s = it.device orelse return false;
    return s.scripts.count() > 0;
}

/// True when readings wait for the event loop.
pub fn pending(it: *Interp) bool {
    const s = it.device orelse return false;
    return s.sink.waiting();
}

/// Runs the script of each reading that waits, for the event loop of
/// `cur`. Gives true when a script ran.
pub fn serve(cur: *Interp, it: *Interp) Error!bool {
    const s = it.device orelse return false;
    var buf: [32]Sink.Item = undefined;
    var ran = false;
    while (true) {
        const n = s.sink.take(&buf);
        if (n == 0) break;
        for (buf[0..n]) |item| {
            // A watch that the script ended gets no more readings.
            const script = s.scripts.get(item.handle) orelse continue;
            // The dict is one more word of the script.
            const d = try readingDict(it, item.reading);
            var text: std.ArrayList(u8) = .empty;
            try text.appendSlice(it.alloc(), script);
            try text.append(it.alloc(), ' ');
            try value.appendElement(it.alloc(), &text, try it.str(d), false);
            try @import("event.zig").runEvent(cur, it, text.items);
            ran = true;
        }
    }
    return ran;
}

/// Stops each watch of `it`, when the interpreter ends.
pub fn closeAll(it: *Interp) void {
    const s = it.device orelse return;
    if (it.device_host) |h| if (h.stop) |stop| {
        var keys = s.scripts.keyIterator();
        while (keys.next()) |k| stop(h.ctx, k.*);
    };
    it.device = null;
}

fn unavailable(it: *Interp, what: []const u8) Error {
    return it.failCode("ZTCL DEVICE UNAVAILABLE", "{s} is not available on this platform", .{what});
}

fn batteryDict(it: *Interp, b: Battery) Error!Value {
    return value.newList(it.alloc(), &.{ .{ .str = "level" }, .{ .int = b.level }, .{ .str = "state" }, .{ .str = @tagName(b.state) } });
}

fn networkDict(it: *Interp, n: Network) Error!Value {
    return value.newList(it.alloc(), &.{
        .{ .str = "connected" },   .{ .int = @intFromBool(n.connected) },
        .{ .str = "type" },        .{ .str = @tagName(n.kind) },
        .{ .str = "metered" },     .{ .int = @intFromBool(n.metered) },
        .{ .str = "constrained" }, .{ .int = @intFromBool(n.constrained) },
    });
}

fn readingDict(it: *Interp, r: Reading) Error!Value {
    return switch (r) {
        .battery => |b| batteryDict(it, b),
        .network => |n| networkDict(it, n),
    };
}

fn milliseconds(it: *Interp, v: Value) Error!u32 {
    const n = try it.int(v);
    if (n < 0 or n > max_ms) return it.failCode("ZTCL DEVICE VALUE", "bad time of vibration \"{d}\": must be 0 to {d} milliseconds", .{ n, max_ms });
    return @intCast(n);
}

fn enumArg(comptime E: type, it: *Interp, v: Value, what: []const u8, names: []const u8) Error!E {
    const s = try it.str(v);
    return std.meta.stringToEnum(E, s) orelse it.fail("bad {s} \"{s}\": must be {s}", .{ what, s, names });
}

fn cmdDevice(it: *Interp, argv: []const Value, _: ?*interp.Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("ztcl::device subcommand ?arg ...?");
    const sub = try it.str(argv[1]);
    const host = it.device_host;
    const eql = std.mem.eql;
    if (eql(u8, sub, "battery")) {
        if (argv.len != 2) return it.wrongArgs("ztcl::device battery");
        const f = (host orelse return unavailable(it, "the battery")).battery orelse return unavailable(it, "the battery");
        return batteryDict(it, f(host.?.ctx) orelse return unavailable(it, "the battery"));
    }
    if (eql(u8, sub, "network")) {
        if (argv.len != 2) return it.wrongArgs("ztcl::device network");
        const f = (host orelse return unavailable(it, "the network state")).network orelse return unavailable(it, "the network state");
        return networkDict(it, f(host.?.ctx) orelse return unavailable(it, "the network state"));
    }
    if (eql(u8, sub, "vibrate")) {
        var pattern: std.ArrayList(u32) = .empty;
        if (argv.len == 3) {
            try pattern.append(it.alloc(), try milliseconds(it, argv[2]));
        } else if (argv.len == 4 and eql(u8, try it.str(argv[2]), "-pattern")) {
            const items = try it.list(argv[3]);
            if (items.len == 0 or items.len > max_pattern) return it.failCode("ZTCL DEVICE VALUE", "a pattern of vibration has 1 to {d} times", .{max_pattern});
            for (items) |x| try pattern.append(it.alloc(), try milliseconds(it, x));
        } else return it.wrongArgs("ztcl::device vibrate ms|-pattern list");
        const f = (host orelse return unavailable(it, "vibration")).vibrate orelse return unavailable(it, "vibration");
        if (!f(host.?.ctx, pattern.items)) return unavailable(it, "vibration");
        return .{ .str = "" };
    }
    if (eql(u8, sub, "haptic")) {
        if (argv.len != 3) return it.wrongArgs("ztcl::device haptic kind");
        const kind = try enumArg(Haptic, it, argv[2], "haptic", "light, medium, heavy, success, warning, or error");
        const f = (host orelse return unavailable(it, "haptics")).haptic orelse return unavailable(it, "haptics");
        if (!f(host.?.ctx, kind)) return unavailable(it, "haptics");
        return .{ .str = "" };
    }
    if (eql(u8, sub, "watch")) {
        if (argv.len != 5 or !eql(u8, try it.str(argv[3]), "-command")) return it.wrongArgs("ztcl::device watch battery|network -command script");
        const what = try enumArg(Watched, it, argv[2], "watch", "battery or network");
        const name = if (what == .battery) "the battery" else "the network state";
        const f = (host orelse return unavailable(it, name)).watch orelse return unavailable(it, name);
        const s = try state(it);
        const h = s.next;
        s.next += 1;
        const script = try it.alloc().dupe(u8, try it.str(argv[4]));
        try s.scripts.put(it.alloc(), h, script);
        if (!f(host.?.ctx, &s.sink, h, what)) {
            _ = s.scripts.remove(h);
            return unavailable(it, name);
        }
        return .{ .str = try std.fmt.allocPrint(it.alloc(), "device{d}", .{h}) };
    }
    if (eql(u8, sub, "cancel")) {
        if (argv.len != 3) return it.wrongArgs("ztcl::device cancel handle");
        const text = try it.str(argv[2]);
        if (!std.mem.startsWith(u8, text, "device")) return it.failCode("ZTCL DEVICE HANDLE", "bad handle \"{s}\"", .{text});
        const h = std.fmt.parseInt(u32, text["device".len..], 10) catch return it.failCode("ZTCL DEVICE HANDLE", "bad handle \"{s}\"", .{text});
        const s = it.device orelse return .{ .str = "" };
        if (s.scripts.remove(h)) {
            if (host) |hh| if (hh.stop) |stop| stop(hh.ctx, h);
        }
        return .{ .str = "" };
    }
    return it.failCode("TCL LOOKUP SUBCOMMAND", "unknown or ambiguous subcommand \"{s}\": must be battery, cancel, haptic, network, vibrate, or watch", .{sub});
}

// ---- Tests, with a fake host ----

const Fake = struct {
    vibrated: [max_pattern]u32 = undefined,
    vibrated_len: usize = 0,
    last_haptic: ?Haptic = null,
    sink: ?*Sink = null,
    watching: u32 = 0,
    stopped: u32 = 0,

    fn battery(_: ?*anyopaque) ?Battery {
        return .{ .level = 80, .state = .charging };
    }
    fn network(_: ?*anyopaque) ?Network {
        return .{ .connected = true, .kind = .wifi, .metered = false, .constrained = true };
    }
    fn vibrate(ctx: ?*anyopaque, pattern: []const u32) bool {
        const f: *Fake = @ptrCast(@alignCast(ctx.?));
        @memcpy(f.vibrated[0..pattern.len], pattern);
        f.vibrated_len = pattern.len;
        return true;
    }
    fn haptic(ctx: ?*anyopaque, kind: Haptic) bool {
        const f: *Fake = @ptrCast(@alignCast(ctx.?));
        f.last_haptic = kind;
        return true;
    }
    fn watch(ctx: ?*anyopaque, sink: *Sink, handle: u32, what: Watched) bool {
        const f: *Fake = @ptrCast(@alignCast(ctx.?));
        f.sink = sink;
        f.watching = handle;
        // The first reading comes at once, as on a phone.
        sink.post(handle, switch (what) {
            .battery => .{ .battery = .{ .level = 79, .state = .unplugged } },
            .network => .{ .network = .{ .connected = false } },
        });
        return true;
    }
    fn stop(ctx: ?*anyopaque, handle: u32) void {
        const f: *Fake = @ptrCast(@alignCast(ctx.?));
        f.stopped = handle;
    }
};

/// A clock of the event loop for the tests: a sleep moves it.
var fake_clock: i64 = 0;
fn fakeNow(_: ?*anyopaque) i64 {
    return fake_clock;
}
fn fakeSleep(_: ?*anyopaque, micros: i64) void {
    fake_clock += micros;
}

fn fakeInterp(it: *Interp, fake: *Fake) !void {
    try it.init(std.testing.allocator);
    it.event_host = .{ .now = fakeNow, .sleep = fakeSleep };
    it.device_host = .{ .ctx = fake, .battery = Fake.battery, .network = Fake.network, .vibrate = Fake.vibrate, .haptic = Fake.haptic, .watch = Fake.watch, .stop = Fake.stop };
    try it.allow(@backingInt(interp.Capability.device) | @backingInt(interp.Capability.event));
}

test "device: the readings and the actions of the host" {
    var fake: Fake = .{};
    var it: Interp = undefined;
    try fakeInterp(&it, &fake);
    defer it.deinit();
    try std.testing.expectEqualStrings("level 80 state charging", try it.str(try it.eval("ztcl::device battery")));
    try std.testing.expectEqualStrings("connected 1 type wifi metered 0 constrained 1", try it.str(try it.eval("ztcl::device network")));
    _ = try it.eval("ztcl::device vibrate 200");
    try std.testing.expectEqualSlices(u32, &.{200}, fake.vibrated[0..fake.vibrated_len]);
    _ = try it.eval("ztcl::device vibrate -pattern {100 50 100}");
    try std.testing.expectEqualSlices(u32, &.{ 100, 50, 100 }, fake.vibrated[0..fake.vibrated_len]);
    _ = try it.eval("ztcl::device haptic success");
    try std.testing.expectEqual(Haptic.success, fake.last_haptic.?);
}

test "device: a watch runs its script from the event loop, and cancel stops it" {
    var fake: Fake = .{};
    var it: Interp = undefined;
    try fakeInterp(&it, &fake);
    defer it.deinit();
    try std.testing.expect(!@import("event.zig").hasWatches(&it));
    try std.testing.expectEqualStrings("device1", try it.str(try it.eval("set h [ztcl::device watch battery -command {lappend ::got}]")));
    // An embedder with a loop of its own, such as ztk, then calls doOne.
    try std.testing.expect(@import("event.zig").hasWatches(&it));
    // No reading runs before the event loop.
    try std.testing.expectEqualStrings("0", try it.str(try it.eval("info exists ::got")));
    try std.testing.expectEqualStrings("{level 79 state unplugged}", try it.str(try it.eval("update; set ::got")));
    // A reading from the host, as from its own thread.
    fake.sink.?.post(fake.watching, .{ .battery = .{ .level = 78, .state = .unplugged } });
    try std.testing.expectEqualStrings("{level 79 state unplugged} {level 78 state unplugged}", try it.str(try it.eval("vwait ::got; set ::got")));
    _ = try it.eval("ztcl::device cancel $h");
    try std.testing.expectEqual(@as(u32, 1), fake.stopped);
    try std.testing.expect(!@import("event.zig").hasWatches(&it));
    // A reading after the cancel runs no script, and a second cancel is no error.
    fake.sink.?.post(1, .{ .battery = .{} });
    try std.testing.expectEqualStrings("2", try it.str(try it.eval("update; ztcl::device cancel $h; llength $::got")));
}

test "device: the errors of the arguments and of a host with no service" {
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(interp.Capability.device));
    const cases = [_][2][]const u8{
        .{ "ztcl::device battery", "the battery is not available on this platform" },
        .{ "ztcl::device haptic light", "haptics is not available on this platform" },
        .{ "ztcl::device haptic tap", "bad haptic \"tap\": must be light, medium, heavy, success, warning, or error" },
        .{ "ztcl::device vibrate 20000", "bad time of vibration \"20000\": must be 0 to 10000 milliseconds" },
        .{ "ztcl::device vibrate -pattern {}", "a pattern of vibration has 1 to 64 times" },
        .{ "ztcl::device watch gps -command x", "bad watch \"gps\": must be battery or network" },
        .{ "ztcl::device cancel x1", "bad handle \"x1\"" },
        .{ "ztcl::device bogus", "unknown or ambiguous subcommand \"bogus\": must be battery, cancel, haptic, network, vibrate, or watch" },
    };
    for (cases) |c| {
        _ = it.eval(c[0]) catch {};
        try std.testing.expectEqualStrings(c[1], try it.str(it.result));
    }
}
