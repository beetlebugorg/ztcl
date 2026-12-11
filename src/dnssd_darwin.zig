//! DNS-SD of macOS and iOS for `ztcl::device services` (#2183): the
//! C API `dns_sd.h` of libSystem (`DNSServiceBrowse`,
//! `DNSServiceResolve`), which talks to mDNSResponder. Each program of
//! these systems links libSystem; the functions load with `dlsym`, so
//! the build needs no SDK. `fill` puts the three functions in a host
//! table (`device.Host`).
//!
//! Each browse or resolve is an `Op` with a thread of its own. The thread
//! waits with `poll` on the socket of the service reference, at most
//! `tick_ms` at a time, and calls `DNSServiceProcessResult`, which calls
//! the reply function on that thread. The reply posts to the queue of
//! the interpreter (`services.Queue`). A resolve ends after its first
//! answer, or with `timeout` after `resolve_ms`.
//!
//! `stop` sets the flag of the op, joins its thread, and frees it. So a
//! reply never posts after `stop` returns, and the queue of an
//! interpreter that ends stays valid while a thread runs. A stop waits
//! at most `tick_ms`. The service reference is freed on its own thread,
//! as `DNSServiceProcessResult` and `DNSServiceRefDeallocate` must not
//! run at the same time.
//!
//! On iOS 14 and later, the first browse asks the user for the local
//! network. The app needs `NSLocalNetworkUsageDescription`, and each
//! type in `NSBonjourServices`; a denial is the error
//! `kDNSServiceErr_PolicyDenied`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const builtin = @import("builtin");
const device = @import("device.zig");
const services = @import("services.zig");

pub const supported = builtin.os.tag == .macos or builtin.os.tag == .ios;

const tick_ms = 200;
const resolve_ms = 10_000;
/// The most browses and resolves at once.
const max_ops = 32;

const Ref = ?*opaque {};
const BrowseReply = *const fn (Ref, u32, u32, i32, [*:0]const u8, [*:0]const u8, [*:0]const u8, ?*anyopaque) callconv(.c) void;
const ResolveReply = *const fn (Ref, u32, u32, i32, [*:0]const u8, [*:0]const u8, u16, u16, [*]const u8, ?*anyopaque) callconv(.c) void;

const Api = struct {
    browse: *const fn (*Ref, u32, u32, [*:0]const u8, ?[*:0]const u8, BrowseReply, ?*anyopaque) callconv(.c) i32,
    resolve: *const fn (*Ref, u32, u32, [*:0]const u8, [*:0]const u8, [*:0]const u8, ResolveReply, ?*anyopaque) callconv(.c) i32,
    sock_fd: *const fn (Ref) callconv(.c) c_int,
    process: *const fn (Ref) callconv(.c) i32,
    dealloc: *const fn (Ref) callconv(.c) void,
};

extern "c" fn dlopen(path: [*:0]const u8, mode: c_int) ?*anyopaque;
extern "c" fn dlsym(handle: ?*anyopaque, name: [*:0]const u8) ?*anyopaque;

var api_once: std.atomic.Value(u8) = .init(0);
var api: ?Api = null;

/// The functions of dns_sd, or null when libSystem has none.
fn load() ?Api {
    if (comptime !supported) return null;
    if (api_once.load(.acquire) == 2) return api;
    const lib = dlopen("/usr/lib/libSystem.B.dylib", 1) orelse return null;
    const names = .{ "DNSServiceBrowse", "DNSServiceResolve", "DNSServiceRefSockFD", "DNSServiceProcessResult", "DNSServiceRefDeallocate" };
    var a: Api = undefined;
    inline for (@typeInfo(Api).@"struct".field_names, names) |fname, n| {
        @field(a, fname) = @ptrCast(@alignCast(dlsym(lib, n) orelse return null));
    }
    api = a;
    api_once.store(2, .release);
    return api;
}

const kDNSServiceFlagsAdd: u32 = 0x2;
const kDNSServiceErr_NoSuchName: i32 = -65538;
const kDNSServiceErr_ServiceNotRunning: i32 = -65563;
const kDNSServiceErr_PolicyDenied: i32 = -65570;

/// The text of an error of dns_sd for the script.
pub fn errorText(buf: []u8, code: i32) []const u8 {
    return switch (code) {
        kDNSServiceErr_PolicyDenied => "the user denied the local network",
        kDNSServiceErr_ServiceNotRunning => "the DNS-SD service of the system is not running",
        kDNSServiceErr_NoSuchName => "no such service",
        else => std.fmt.bufPrint(buf, "DNS-SD error {d}", .{code}) catch "DNS-SD error",
    };
}

const Op = struct {
    handle: u32,
    q: *services.Queue,
    browse: bool,
    ref: Ref = null,
    stop: std.atomic.Value(bool) = .init(false),
    thread: ?std.Thread = null,
    /// The name of a resolve, for its answer.
    name: [64]u8 = undefined,
    name_len: usize = 0,
    answered: bool = false,

    fn run(op: *Op) void {
        const a = api.?;
        defer a.dealloc(op.ref);
        const fd = a.sock_fd(op.ref);
        var waited: u32 = 0;
        while (!op.stop.load(.acquire) and !op.answered) {
            var pfd = [1]std.c.pollfd{.{ .fd = fd, .events = std.c.POLL.IN, .revents = 0 }};
            const n = std.c.poll(&pfd, 1, tick_ms);
            if (n < 0) continue;
            if (n > 0) {
                const err = a.process(op.ref);
                if (err != 0) {
                    var buf: [48]u8 = undefined;
                    op.q.failed(op.handle, errorText(&buf, err));
                    return;
                }
                continue;
            }
            if (!op.browse) {
                waited += tick_ms;
                if (waited >= resolve_ms) {
                    op.q.failed(op.handle, "timeout");
                    return;
                }
            }
        }
    }
};

var ops_lock: std.atomic.Value(bool) = .init(false);
var ops: [max_ops]?*Op = @splat(null);

fn lockOps() void {
    while (ops_lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
}

fn unlockOps() void {
    ops_lock.store(false, .release);
}

fn addOp(op: *Op) bool {
    lockOps();
    defer unlockOps();
    for (&ops) |*slot| if (slot.* == null) {
        slot.* = op;
        return true;
    };
    return false;
}

fn takeOp(handle: u32) ?*Op {
    lockOps();
    defer unlockOps();
    for (&ops) |*slot| if (slot.*) |op| if (op.handle == handle) {
        slot.* = null;
        return op;
    };
    return null;
}

/// The part of `s` before a trailing dot.
fn trimDot(s: []const u8) []const u8 {
    return if (s.len > 1 and s[s.len - 1] == '.') s[0 .. s.len - 1] else s;
}

fn onBrowse(_: Ref, flags: u32, _: u32, err: i32, name: [*:0]const u8, regtype: [*:0]const u8, domain: [*:0]const u8, ctx: ?*anyopaque) callconv(.c) void {
    const op: *Op = @ptrCast(@alignCast(ctx.?));
    if (err != 0) {
        var buf: [48]u8 = undefined;
        op.q.failed(op.handle, errorText(&buf, err));
        op.stop.store(true, .release);
        return;
    }
    const n = std.mem.span(name);
    const t = trimDot(std.mem.span(regtype));
    const d = std.mem.span(domain);
    if (flags & kDNSServiceFlagsAdd != 0) op.q.found(op.handle, n, t, d) else op.q.lost(op.handle, n, t, d);
}

fn onResolve(_: Ref, _: u32, _: u32, err: i32, _: [*:0]const u8, host: [*:0]const u8, port: u16, txt_len: u16, txt: [*]const u8, ctx: ?*anyopaque) callconv(.c) void {
    const op: *Op = @ptrCast(@alignCast(ctx.?));
    op.answered = true;
    if (err != 0) {
        var buf: [48]u8 = undefined;
        op.q.failed(op.handle, errorText(&buf, err));
        return;
    }
    // The port comes in network byte order.
    op.q.resolved(op.handle, op.name[0..op.name_len], std.mem.span(host), std.mem.bigToNative(u16, port), txt[0..txt_len]);
}

/// `s` with a zero byte after it, in `buf`, which has room for both.
fn zeroEnd(buf: []u8, s: []const u8) [*:0]const u8 {
    @memcpy(buf[0..s.len], s);
    buf[s.len] = 0;
    return buf[0..s.len :0].ptr;
}

fn start(q: *services.Queue, handle: u32, browse: bool, name: []const u8, kind: []const u8, domain: []const u8) bool {
    const a = load() orelse return false;
    if (name.len > 63 or kind.len > 63 or domain.len > 255) return false;
    var zkind: [64]u8 = undefined;
    var zname: [64]u8 = undefined;
    var zdomain: [256]u8 = undefined;
    const k = zeroEnd(&zkind, kind);
    const n = zeroEnd(&zname, name);
    const d = zeroEnd(&zdomain, domain);
    const op = std.heap.page_allocator.create(Op) catch return false;
    op.* = .{ .handle = handle, .q = q, .browse = browse };
    @memcpy(op.name[0..name.len], name);
    op.name_len = name.len;
    const err = if (browse)
        a.browse(&op.ref, 0, 0, k, d, onBrowse, op)
    else
        a.resolve(&op.ref, 0, 0, n, k, d, onResolve, op);
    if (err != 0) {
        std.heap.page_allocator.destroy(op);
        return false;
    }
    if (!addOp(op)) {
        a.dealloc(op.ref);
        std.heap.page_allocator.destroy(op);
        return false;
    }
    op.thread = std.Thread.spawn(.{ .stack_size = 256 << 10 }, Op.run, .{op}) catch {
        _ = takeOp(handle);
        a.dealloc(op.ref);
        std.heap.page_allocator.destroy(op);
        return false;
    };
    return true;
}

fn browseFn(_: ?*anyopaque, q: *services.Queue, handle: u32, kind: []const u8, domain: []const u8) bool {
    return start(q, handle, true, "", kind, domain);
}

fn resolveFn(_: ?*anyopaque, q: *services.Queue, handle: u32, name: []const u8, kind: []const u8, domain: []const u8) bool {
    return start(q, handle, false, name, kind, domain);
}

/// Stops the op of `handle`, and waits for its thread.
fn stopFn(_: ?*anyopaque, handle: u32) void {
    const op = takeOp(handle) orelse return;
    op.stop.store(true, .release);
    if (op.thread) |t| t.join();
    std.heap.page_allocator.destroy(op);
}

/// Puts DNS-SD in the host table `host`, on macOS and iOS.
pub fn fill(host: *device.Host) void {
    if (comptime !supported) return;
    host.services_browse = browseFn;
    host.services_resolve = resolveFn;
    host.services_stop = stopFn;
}

test "dnssd_darwin: the texts of the errors" {
    var buf: [48]u8 = undefined;
    try std.testing.expectEqualStrings("the user denied the local network", errorText(&buf, kDNSServiceErr_PolicyDenied));
    try std.testing.expectEqualStrings("DNS-SD error -65537", errorText(&buf, -65537));
    try std.testing.expectEqualStrings("_http._tcp", trimDot("_http._tcp."));
    try std.testing.expectEqualStrings("local.", trimDot("local.."));
}
