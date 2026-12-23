//! The sound input of `ztcl::audio` (capability `mic`):
//!
//!   ztcl::audio listen ?-rate HZ? ?-device NAME? ?-block MS? -command SCRIPT   -> mic1
//!   ztcl::audio stop mic1
//!   ztcl::audio inputs
//!
//! The capability `mic` registers `ztcl::audio::listen` and
//! `ztcl::audio::inputs`; `ztcl::audio listen` and `inputs` call them, so
//! with no `mic` they give an error. `stop micN` comes here from
//! `ztcl::audio stop`.
//!
//! ztcl has no code of a platform here. The host table of the embedder
//! (`device.Host.mic_open`, `mic_close`, and `mic_inputs`) opens the
//! input. Its thread pushes mono samples into a ring (`device.MicRing`)
//! of 2^19 samples, with no lock and no allocation. The interpreter has one
//! input at a time. While it is open, the event loop polls at most each
//! 20 ms (`device.poll_us`), cuts the samples into blocks of `-block`
//! milliseconds (20 by default), and runs SCRIPT for each block with the
//! list of its samples (from -1 to 1) appended. A ring that is full
//! drops the new samples; `info` of `ztcl::audio` is not changed, and
//! the count of dropped samples is in `ztcl::audio inputs -stats`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const interp = @import("../interp/interp.zig");
const value = @import("../value.zig");
const device = @import("../device.zig");
const Interp = interp.Interp;
const Value = value.Value;
const Error = interp.Error;

/// The open input of an interpreter.
const Mic = struct {
    ring: device.MicRing,
    rate: u32,
    block: usize,
    script: []u8,
    id: u32,
    host: device.Host,
};

/// The interpreter of the open input. One input for each interpreter;
/// the state hangs on the poller of `device.zig`.
fn current(it: *Interp) ?*Mic {
    const s = it.device orelse return null;
    for (s.pollers.items) |p| if (p.poll == poll) return @ptrCast(@alignCast(p.ctx));
    return null;
}

pub fn register(it: *Interp) std.mem.Allocator.Error!void {
    try it.register("ztcl::audio::listen", cmdListen);
    try it.register("ztcl::audio::inputs", cmdInputs);
}

fn fail(it: *Interp, code: []const u8, comptime fmt: []const u8, args: anytype) Error {
    return it.failCode(code, fmt, args);
}

const usage = "ztcl::audio listen ?-rate HZ? ?-device NAME? ?-block MS? -command SCRIPT";

fn cmdListen(it: *Interp, argv: []const Value, _: ?*interp.Cmd) Error!Value {
    if (argv.len < 3 or argv.len % 2 == 0) return it.wrongArgs(usage);
    var rate: u32 = 48000;
    var name: ?[]const u8 = null;
    var block_ms: u32 = 20;
    var script: ?[]const u8 = null;
    var i: usize = 1;
    while (i < argv.len) : (i += 2) {
        const opt = try it.str(argv[i]);
        const v = argv[i + 1];
        if (std.mem.eql(u8, opt, "-rate")) {
            const r = try it.int(v);
            if (r < 8000 or r > 192000) return fail(it, "ZTCL AUDIO VALUE", "bad rate \"{s}\": must be 8000 to 192000", .{try it.str(v)});
            rate = @intCast(r);
        } else if (std.mem.eql(u8, opt, "-device")) {
            const n = try it.str(v);
            name = if (n.len == 0 or std.mem.eql(u8, n, "default")) null else n;
        } else if (std.mem.eql(u8, opt, "-block")) {
            const b = try it.int(v);
            if (b < 5 or b > 1000) return fail(it, "ZTCL AUDIO VALUE", "bad block \"{s}\": must be 5 to 1000 milliseconds", .{try it.str(v)});
            block_ms = @intCast(b);
        } else if (std.mem.eql(u8, opt, "-command")) {
            script = try it.str(v);
        } else return fail(it, "ZTCL AUDIO OPTION", "bad option \"{s}\": must be -block, -command, -device, or -rate", .{opt});
    }
    const cmd = script orelse return it.wrongArgs(usage);
    if (current(it) != null) return fail(it, "ZTCL AUDIO BUSY", "an input is open: stop it first", .{});
    const host = it.hosts.device orelse return unavailable(it);
    const open = host.mic_open orelse return missing(it, host);
    if (host.mic_close == null) return unavailable(it);
    const gpa = it.heap.backing;
    const m = try gpa.create(Mic);
    errdefer gpa.destroy(m);
    // A power of 2 (`device.MicRing`): 2.7 seconds at 192000 Hz.
    const buf = try gpa.alloc(f32, 1 << 19);
    errdefer gpa.free(buf);
    m.* = .{ .ring = .{ .buf = buf }, .rate = 0, .block = 0, .script = try gpa.dupe(u8, cmd), .id = 0, .host = host };
    errdefer gpa.free(m.script);
    m.rate = open(host.ctx, &m.ring, rate, name);
    if (m.rate == 0) return fail(it, "ZTCL AUDIO INPUT", "the sound input could not open: no input, or no permission", .{});
    // The host fills the ring until the close, so an error below closes
    // the input before the ring goes.
    errdefer host.mic_close.?(host.ctx);
    m.block = @max(1, m.rate * block_ms / 1000);
    const s = try device.state(it);
    m.id = s.next;
    s.next += 1;
    const name_text = try std.fmt.allocPrint(it.alloc(), "mic{d}", .{m.id});
    try device.addPoller(it, .{ .ctx = m, .poll = poll, .close = closeMic });
    return .{ .str = name_text };
}

/// `unavailable` with the cause that the host names, if any.
fn missing(it: *Interp, host: device.Host) Error {
    if (host.mic_missing) |why| return fail(it, "ZTCL AUDIO UNAVAILABLE", "{s}", .{why});
    return unavailable(it);
}

fn unavailable(it: *Interp) Error {
    return fail(it, "ZTCL AUDIO UNAVAILABLE", "a sound input is not available on this platform", .{});
}

fn cmdInputs(it: *Interp, argv: []const Value, _: ?*interp.Cmd) Error!Value {
    if (argv.len != 1) return it.wrongArgs("ztcl::audio inputs");
    const host = it.hosts.device orelse return unavailable(it);
    const f = host.mic_inputs orelse return missing(it, host);
    const gpa = it.heap.backing;
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);
    if (!f(host.ctx, gpa, &text)) return unavailable(it);
    var items: std.ArrayList(Value) = .empty;
    var lines = std.mem.tokenizeScalar(u8, text.items, '\n');
    while (lines.next()) |l| try items.append(it.alloc(), .{ .str = try it.alloc().dupe(u8, l) });
    return value.newList(it.alloc(), items.items);
}

/// `ztcl::audio stop micN`. Gives null when TEXT is no input.
pub fn stop(it: *Interp, text: []const u8) Error!?Value {
    if (!std.mem.startsWith(u8, text, "mic")) return null;
    const m = current(it) orelse return fail(it, "ZTCL AUDIO HANDLE", "bad handle \"{s}\"", .{text});
    const id = std.fmt.parseInt(u32, text[3..], 10) catch return fail(it, "ZTCL AUDIO HANDLE", "bad handle \"{s}\"", .{text});
    if (id != m.id) return fail(it, "ZTCL AUDIO HANDLE", "bad handle \"{s}\"", .{text});
    device.removePoller(it, m);
    closeMic(it, m);
    return Value.empty;
}

fn closeMic(it: *Interp, ctx: *anyopaque) void {
    const m: *Mic = @ptrCast(@alignCast(ctx));
    m.host.mic_close.?(m.host.ctx);
    const gpa = it.heap.backing;
    gpa.free(m.ring.buf);
    gpa.free(m.script);
    gpa.destroy(m);
}

/// Runs the script once for each block that waits.
fn poll(cur: *Interp, it: *Interp, ctx: *anyopaque) Error!bool {
    const m: *Mic = @ptrCast(@alignCast(ctx));
    const a = it.alloc();
    const block = try a.alloc(f32, m.block);
    var ran = false;
    while (m.ring.pop(block)) {
        const items = try a.alloc(Value, m.block);
        for (items, block) |*o, x| o.* = .{ .double = x };
        var text: std.ArrayList(u8) = .empty;
        try text.appendSlice(a, m.script);
        try text.append(a, ' ');
        try value.appendElement(a, &text, try it.str(try value.newList(a, items)), false);
        const id = m.id;
        try @import("../event.zig").runEvent(cur, it, text.items);
        ran = true;
        // The script can stop the input.
        const now = current(it) orelse break;
        if (now.id != id) break;
    }
    return ran;
}

/// The rate of the open input, for `ztcl::audio info micN`.
pub fn rateOf(it: *Interp) ?u32 {
    return if (current(it)) |m| m.rate else null;
}

/// A host with a fake input, for the tests: `open` pushes a ramp.
pub const Fake = struct {
    ring: ?*device.MicRing = null,
    opened: u32 = 0,
    closed: u32 = 0,

    pub fn host(f: *Fake) device.Host {
        return .{ .ctx = f, .mic_open = open, .mic_close = close, .mic_inputs = inputs };
    }

    fn open(ctx: ?*anyopaque, ring: *device.MicRing, rate: u32, name: ?[]const u8) u32 {
        const f: *Fake = @ptrCast(@alignCast(ctx.?));
        if (name != null) return 0;
        f.ring = ring;
        f.opened += 1;
        return rate;
    }

    fn close(ctx: ?*anyopaque) void {
        const f: *Fake = @ptrCast(@alignCast(ctx.?));
        f.ring = null;
        f.closed += 1;
    }

    fn inputs(_: ?*anyopaque, gpa: std.mem.Allocator, out: *std.ArrayList(u8)) bool {
        out.appendSlice(gpa, "default\nfake\n") catch return false;
        return true;
    }
};

fn testRun(it: *Interp, script: []const u8) ![]const u8 {
    if (it.eval(script)) |v| return it.str(v) else |e| {
        if (e != error.TclError) return e;
        return std.fmt.allocPrint(it.alloc(), "!{s}", .{try it.str(it.result)});
    }
}

test "mic: absent by default, and audio alone has no input" {
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try std.testing.expect(it.findCommand("ztcl::audio::listen") == null);
    try std.testing.expect(it.findCommand("ztcl::audio::inputs") == null);
    try it.allow(@backingInt(interp.Capability.audio));
    try std.testing.expect(it.findCommand("ztcl::audio::listen") == null);
    try std.testing.expectEqualStrings("!a sound input needs the capability \"mic\"", try testRun(&it, "ztcl::audio listen -command x"));
}

test "mic: a fake input gives blocks of 20 ms to the event loop" {
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    var f: Fake = .{};
    it.hosts.device = f.host();
    it.hosts.event = .{ .now = Clock.now, .sleep = Clock.sleep };
    try it.allow(@backingInt(interp.Capability.audio) | @backingInt(interp.Capability.mic) | @backingInt(interp.Capability.event));
    try std.testing.expectEqualStrings("default fake", try testRun(&it, "ztcl::audio inputs"));
    try std.testing.expectEqualStrings("!the sound input could not open: no input, or no permission", try testRun(&it, "ztcl::audio listen -device x -command x"));
    try std.testing.expectEqualStrings("mic1", try testRun(&it, "set n 0; ztcl::audio listen -rate 16000 -command {apply {b {incr ::n; set ::len [llength $b]}}}"));
    var x: [800]f32 = @splat(0.5);
    f.ring.?.push(&x);
    try std.testing.expectEqualStrings("2 320", try testRun(&it, "update; list $n $len"));
    try std.testing.expectEqualStrings("", try testRun(&it, "ztcl::audio stop mic1"));
    try std.testing.expectEqual(@as(u32, 1), f.closed);
    try std.testing.expectEqualStrings("!bad handle \"mic1\"", try testRun(&it, "ztcl::audio stop mic1"));
}

const Clock = struct {
    var t: i64 = 0;
    fn now(_: ?*anyopaque) i64 {
        return t;
    }
    fn sleep(_: ?*anyopaque, us: i64) void {
        t += us;
    }
};

test "mic: a failed allocation of listen closes the input (ztcl#2597)" {
    var fa = std.testing.FailingAllocator.init(std.testing.allocator, .{});
    var it: Interp = undefined;
    try it.init(fa.allocator());
    defer it.deinit();
    var f: Fake = .{};
    it.hosts.device = f.host();
    try it.allow(@backingInt(interp.Capability.audio) | @backingInt(interp.Capability.mic));
    const words = [_]Value{ .{ .str = "listen" }, .{ .str = "-command" }, .{ .str = "x" } };
    // The small blocks come from the pages of the heap. The blocks of
    // `fill` move the place in `cmdListen` where the heap needs a page.
    var failed: usize = 0;
    for (0..600) |fill| {
        for (0..fill % 7) |_| _ = try it.alloc().alloc(u8, 16);
        fa.fail_index = fa.alloc_index + 3;
        const r = cmdListen(&it, &words, null);
        fa.fail_index = std.math.maxInt(usize);
        if (r) |v| {
            _ = try stop(&it, try it.str(v));
        } else |_| failed += 1;
        try std.testing.expect(f.ring == null);
        try std.testing.expect(!device.active(&it));
    }
    try std.testing.expect(failed > 0);
}
