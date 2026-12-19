//! The `dde` command of Tcl, the package `dde` 1.5.0 of Tcl 9 and 1.4.4
//! of Tcl 8.6 (capability `dde`), on Windows: Dynamic Data Exchange with
//! the other programs of the desktop.
//!
//!     dde servername ?-force? ?-handler proc? ?--? ?topic?
//!     dde execute ?-async? ?-binary? service topic data
//!     dde poke ?-binary? service topic item data
//!     dde request ?-binary? service topic item
//!     dde services service topic
//!     dde eval ?-async? topic cmd ?arg ...?
//!
//! WARNING: `dde servername` makes the interpreter a server of the
//! service `TclEval`. Each program of the desktop of the user can then
//! run a script in the interpreter with `dde execute`, read and set its
//! global variables with `dde request` and `dde poke`, and so reach each
//! capability of the interpreter. A `-handler` proc gets each script
//! of a client and decides what runs. `Interp.dde_strict` makes
//! `-handler` a need of `servername`. A safe interpreter with no handler
//! runs no script and gives no variable, as in Tcl.
//!
//! The client side (`execute`, `poke`, `request`, `eval`) reaches only
//! the services of `Interp.hosts.dde_allow` ("*" for each service). An empty
//! list reaches none. `services` lists the services of the desktop.
//!
//! `load {} Dde` (or `package require dde`) makes the command, a hidden
//! one in a safe interpreter. The capability must be on, or a hidden
//! capability of a safe child. The command exists only on Windows.
//!
//! The server side runs from the event loop: while a server or an
//! asynchronous call exists on the thread, the loop of `event.zig` polls
//! the messages of Windows (`pump`) every few milliseconds.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const builtin = @import("builtin");
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const Interp = interp.Interp;
const Value = value.Value;
const Error = interp.Error;

pub const supported = builtin.os.tag == .windows;
/// The version of the package: 1.4.4 of Tcl 8.6, and 1.5.0 of Tcl 9.
pub fn version(it: *const Interp) []const u8 {
    return if (it.tcl9()) "1.5.0" else "1.4.4";
}
/// The interval of the poll of the event loop while DDE is active.
pub const poll_us: i64 = 10_000;

const HSZ = ?*opaque {};
const HCONV = ?*opaque {};
const HCONVLIST = ?*opaque {};
const HDDEDATA = ?*opaque {};
const Callback = *const fn (u32, u32, HCONV, HSZ, HSZ, HDDEDATA, usize, usize) callconv(.winapi) HDDEDATA;

const HszPair = extern struct { svc: HSZ, topic: HSZ };
const ConvContext = extern struct {
    cb: u32,
    flags: u32,
    country: u32,
    code_page: i32,
    lang: u32,
    security: u32,
    qos_len: u32,
    qos_level: u32,
    qos_tracking: u8,
    qos_effective: u8,
};
const ConvInfo = extern struct {
    cb: u32,
    user: usize,
    partner: HCONV,
    svc_partner: HSZ,
    svc_req: HSZ,
    topic: HSZ,
    item: HSZ,
    fmt: u32,
    kind: u32,
    status: u32,
    convst: u32,
    last_error: u32,
    list: HCONVLIST,
    ctx: ConvContext,
    hwnd: ?*anyopaque,
    hwnd_partner: ?*anyopaque,
};
const Msg = extern struct {
    hwnd: ?*anyopaque,
    message: u32,
    wparam: usize,
    lparam: isize,
    time: u32,
    x: i32,
    y: i32,
    private: u32,
};

/// The functions of DDEML and of the messages, from user32.dll. The DLL
/// loads at the first `start` from the folder of the system: user32.dll
/// is no import of the program (ci/windows-imports.txt), so a program
/// with no DDE makes no connection to the window system.
const W = struct {
    var DdeInitializeW: *const fn (inst: *u32, cb: Callback, cmd: u32, res: u32) callconv(.winapi) u32 = undefined;
    var DdeUninitialize: *const fn (inst: u32) callconv(.winapi) i32 = undefined;
    var DdeCreateStringHandleW: *const fn (inst: u32, s: [*:0]const u16, cp: i32) callconv(.winapi) HSZ = undefined;
    var DdeFreeStringHandle: *const fn (inst: u32, h: HSZ) callconv(.winapi) i32 = undefined;
    var DdeQueryStringW: *const fn (inst: u32, h: HSZ, s: ?[*]u16, max: u32, cp: i32) callconv(.winapi) u32 = undefined;
    var DdeNameService: *const fn (inst: u32, h1: HSZ, h2: HSZ, cmd: u32) callconv(.winapi) HDDEDATA = undefined;
    var DdeConnect: *const fn (inst: u32, svc: HSZ, topic: HSZ, cc: ?*ConvContext) callconv(.winapi) HCONV = undefined;
    var DdeDisconnect: *const fn (c: HCONV) callconv(.winapi) i32 = undefined;
    var DdeConnectList: *const fn (inst: u32, svc: HSZ, topic: HSZ, list: HCONVLIST, cc: ?*ConvContext) callconv(.winapi) HCONVLIST = undefined;
    var DdeQueryNextServer: *const fn (list: HCONVLIST, prev: HCONV) callconv(.winapi) HCONV = undefined;
    var DdeDisconnectList: *const fn (list: HCONVLIST) callconv(.winapi) i32 = undefined;
    var DdeQueryConvInfo: *const fn (c: HCONV, id: u32, info: *ConvInfo) callconv(.winapi) u32 = undefined;
    var DdeClientTransaction: *const fn (data: ?[*]const u8, len: u32, c: HCONV, item: HSZ, fmt: u32, kind: u32, timeout: u32, result: ?*u32) callconv(.winapi) HDDEDATA = undefined;
    var DdeCreateDataHandle: *const fn (inst: u32, src: ?[*]const u8, len: u32, off: u32, item: HSZ, fmt: u32, cmd: u32) callconv(.winapi) HDDEDATA = undefined;
    var DdeGetData: *const fn (h: HDDEDATA, dst: ?[*]u8, max: u32, off: u32) callconv(.winapi) u32 = undefined;
    var DdeFreeDataHandle: *const fn (h: HDDEDATA) callconv(.winapi) i32 = undefined;
    var DdeGetLastError: *const fn (inst: u32) callconv(.winapi) u32 = undefined;
    var PeekMessageW: *const fn (m: *Msg, hwnd: ?*anyopaque, lo: u32, hi: u32, remove: u32) callconv(.winapi) i32 = undefined;
    var TranslateMessage: *const fn (m: *const Msg) callconv(.winapi) i32 = undefined;
    var DispatchMessageW: *const fn (m: *const Msg) callconv(.winapi) isize = undefined;
    extern "kernel32" fn GetCurrentThreadId() callconv(.winapi) u32;
    extern "kernel32" fn LoadLibraryExW(name: [*:0]const u16, file: ?*anyopaque, flags: u32) callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn GetProcAddress(lib: *anyopaque, name: [*:0]const u8) callconv(.winapi) ?*const anyopaque;

    const names = [_][:0]const u8{ "DdeInitializeW", "DdeUninitialize", "DdeCreateStringHandleW", "DdeFreeStringHandle", "DdeQueryStringW", "DdeNameService", "DdeConnect", "DdeDisconnect", "DdeConnectList", "DdeQueryNextServer", "DdeDisconnectList", "DdeQueryConvInfo", "DdeClientTransaction", "DdeCreateDataHandle", "DdeGetData", "DdeFreeDataHandle", "DdeGetLastError", "PeekMessageW", "TranslateMessage", "DispatchMessageW" };

    /// 0 before the load, 1 while one thread loads, 2 loaded, 3 failed.
    var state = std.atomic.Value(u8).init(0);

    /// Loads user32.dll and its functions, once. False when one is
    /// missing.
    fn load() bool {
        while (true) {
            switch (state.load(.acquire)) {
                2 => return true,
                3 => return false,
                1 => std.atomic.spinLoopHint(),
                else => if (state.cmpxchgWeak(0, 1, .acquire, .monotonic) == null) {
                    const ok = loadAll();
                    state.store(if (ok) 2 else 3, .release);
                    return ok;
                },
            }
        }
    }

    fn loadAll() bool {
        // LOAD_LIBRARY_SEARCH_SYSTEM32
        const lib = LoadLibraryExW(std.unicode.utf8ToUtf16LeStringLiteral("user32.dll"), null, 0x800) orelse return false;
        inline for (names) |n| @field(W, n) = @ptrCast(@alignCast(GetProcAddress(lib, n) orelse return false));
        return true;
    }
};

const cp_unicode: i32 = 1200;
const cf_text: u32 = 1;
const cf_unicode: u32 = 13;
const xtyp_connect: u32 = 0x1062;
const xtyp_connect_confirm: u32 = 0x8072;
const xtyp_disconnect: u32 = 0x80C2;
const xtyp_wildconnect: u32 = 0x20E2;
const xtyp_execute: u32 = 0x4050;
const xtyp_request: u32 = 0x20B0;
const xtyp_poke: u32 = 0x4090;
const xtyp_xact_complete: u32 = 0x8080;
const dde_fack: usize = 0x8000;
const dns_register: u32 = 1;
const dns_unregister: u32 = 2;
const timeout_async: u32 = 0xFFFFFFFF;
const timeout_sync: u32 = 30_000;
const qid_sync: u32 = 0xFFFFFFFF;
// APPCLASS_STANDARD with CBF_FAIL_ADVISES, CBF_SKIP_REGISTRATIONS, and
// CBF_SKIP_UNREGISTRATIONS.
const init_flags: u32 = 0x4000 | 0x80000 | 0x100000;
const err_notprocessed: u32 = 0x4009;
const err_busy: u32 = 0x4001;
const err_no_conv: u32 = 0x400a;
const timeouts = [_]u32{ 0x4000, 0x4002, 0x4005, 0x400b, 0x4010 };

/// The item of the result of the last `execute` of a server.
const result_item = "$TCLEVAL$EXECUTE$RESULT";
const service = "TclEval";

/// A server: an interpreter with a name of `dde servername`.
const Server = struct {
    it: *Interp,
    name: []u8,
    handler: ?[]u8,
    thread: u32,
    hsz: HSZ,
    /// The result of the last execute: null for none, or for a script
    /// that did not run.
    result: ?[]u8 = null,
};

const gpa = std.heap.page_allocator;
var lock: std.atomic.Mutex = .unlocked;
var servers: std.ArrayListUnmanaged(*Server) = .empty;

const Conv = struct { conv: HCONV, server: *Server };
threadlocal var inst: u32 = 0;
threadlocal var hsz_service: HSZ = null;
threadlocal var registered: bool = false;
threadlocal var convs: std.ArrayListUnmanaged(Conv) = .empty;
/// The conversations of asynchronous calls: `pump` closes each after
/// its end.
threadlocal var pending: std.ArrayListUnmanaged(HCONV) = .empty;
threadlocal var done: std.ArrayListUnmanaged(HCONV) = .empty;
/// The interpreter that runs a command of this thread now, for the
/// scripts of the callback.
threadlocal var current: ?*Interp = null;

fn take() void {
    while (!lock.tryLock()) std.atomic.spinLoopHint();
}

fn wide(a: std.mem.Allocator, s: []const u8) Error![:0]u16 {
    return std.unicode.wtf8ToWtf16LeAllocZ(a, s) catch |e| switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        else => std.unicode.utf8ToUtf16LeAllocZ(a, "") catch error.OutOfMemory,
    };
}

fn narrow(a: std.mem.Allocator, u: []const u16) Error![]u8 {
    return std.unicode.wtf16LeToWtf8Alloc(a, u) catch error.OutOfMemory;
}

fn units(a: std.mem.Allocator, data: []const u8) Error![]u16 {
    const out = try a.alloc(u16, data.len / 2);
    for (out, 0..) |*u, i| u.* = std.mem.readInt(u16, data[i * 2 ..][0..2], .little);
    return out;
}

fn hsz(s: []const u8) Error!HSZ {
    var buf: [512]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const w = wide(fba.allocator(), s) catch try wide(gpa, s);
    return W.DdeCreateStringHandleW(inst, w.ptr, cp_unicode);
}

fn query(a: std.mem.Allocator, h: HSZ) Error![]u8 {
    if (h == null) return "";
    var buf: [1024]u16 = undefined;
    const n = W.DdeQueryStringW(inst, h, &buf, buf.len, cp_unicode);
    return narrow(a, buf[0..@min(n, buf.len - 1)]);
}

fn eqlName(a: []const u8, b: []const u8) bool {
    return std.ascii.eqlIgnoreCase(a, b);
}

/// Starts DDE on this thread.
fn start(it: *Interp) Error!void {
    if (inst != 0) return;
    if (!W.load()) return it.failCode("TCL DDE INIT", "unable to initialize DDE", .{});
    var id: u32 = 0;
    if (W.DdeInitializeW(&id, callback, init_flags, 0) != 0) return it.failCode("TCL DDE INIT", "unable to initialize DDE", .{});
    inst = id;
    hsz_service = try hsz(service);
}

/// The server of `it` on this thread, or null.
fn serverOf(it: *Interp) ?*Server {
    for (servers.items) |s| if (s.it == it) return s;
    return null;
}

/// True while the loop of this thread polls the messages of Windows:
/// a server of the thread, or an asynchronous call, exists.
pub fn active() bool {
    if (comptime !supported) return false;
    if (inst == 0) return false;
    if (pending.items.len > 0) return true;
    const me = W.GetCurrentThreadId();
    take();
    defer lock.unlock();
    for (servers.items) |s| if (s.thread == me) return true;
    return false;
}

/// Runs the messages of Windows of this thread: the calls of clients to
/// the servers of the thread, and the ends of asynchronous calls. True
/// when a message came.
pub fn pump(it: *Interp) bool {
    if (comptime !supported) return false;
    if (inst == 0) return false;
    const saved = current;
    current = it;
    defer current = saved;
    var m: Msg = undefined;
    var n: usize = 0;
    while (n < 256 and W.PeekMessageW(&m, null, 0, 0, 1) != 0) : (n += 1) {
        _ = W.TranslateMessage(&m);
        _ = W.DispatchMessageW(&m);
    }
    for (done.items) |c| {
        _ = W.DdeDisconnect(c);
        if (std.mem.indexOfScalar(HCONV, pending.items, c)) |k| _ = pending.swapRemove(k);
    }
    done.clearRetainingCapacity();
    return n > 0;
}

fn live(s: *Server) bool {
    take();
    defer lock.unlock();
    return std.mem.indexOfScalar(*Server, servers.items, s) != null;
}

/// The server of a conversation of this thread.
fn convServer(c: HCONV) ?*Server {
    for (convs.items) |x| if (x.conv == c) return x.server;
    return null;
}

/// The server of this thread named `topic`.
fn named(topic: []const u8) ?*Server {
    const me = W.GetCurrentThreadId();
    for (servers.items) |s| if (s.thread == me and eqlName(s.name, topic)) return s;
    return null;
}

fn callback(kind: u32, fmt: u32, conv: HCONV, h1: HSZ, h2: HSZ, data: HDDEDATA, d1: usize, d2: usize) callconv(.winapi) HDDEDATA {
    _ = d1;
    _ = d2;
    return serve(kind, fmt, conv, h1, h2, data) catch null;
}

fn ack(ok: bool) HDDEDATA {
    return @ptrFromInt(if (ok) dde_fack else 0);
}

fn serve(kind: u32, fmt: u32, conv: HCONV, h1: HSZ, h2: HSZ, data: HDDEDATA) Error!HDDEDATA {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    switch (kind) {
        xtyp_connect => {
            if (!eqlName(try query(a, h2), service)) return null;
            const topic = try query(a, h1);
            take();
            defer lock.unlock();
            return @ptrFromInt(@intFromBool(named(topic) != null));
        },
        xtyp_connect_confirm => {
            const topic = try query(a, h1);
            take();
            const s = named(topic);
            lock.unlock();
            if (s) |x| try convs.append(gpa, .{ .conv = conv, .server = x });
            return null;
        },
        xtyp_disconnect => {
            for (convs.items, 0..) |x, k| if (x.conv == conv) {
                _ = convs.swapRemove(k);
                break;
            };
            return null;
        },
        xtyp_xact_complete => {
            try done.append(gpa, conv);
            return null;
        },
        xtyp_wildconnect => {
            if (h2 != null and !eqlName(try query(a, h2), service)) return null;
            const topic: ?[]const u8 = if (h1 == null) null else try query(a, h1);
            var pairs: std.ArrayListUnmanaged(HszPair) = .empty;
            const me = W.GetCurrentThreadId();
            take();
            for (servers.items) |s| {
                if (s.thread != me) continue;
                if (topic) |t| if (!eqlName(t, s.name)) continue;
                pairs.append(a, .{ .svc = hsz_service, .topic = s.hsz }) catch {
                    lock.unlock();
                    return null;
                };
            }
            lock.unlock();
            if (pairs.items.len == 0) return null;
            try pairs.append(a, .{ .svc = null, .topic = null });
            const bytes = std.mem.sliceAsBytes(pairs.items);
            return W.DdeCreateDataHandle(inst, bytes.ptr, @intCast(bytes.len), 0, null, 0, 0);
        },
        xtyp_execute => {
            const s = convServer(conv) orelse return ack(false);
            const raw = try dataOf(a, data);
            const text = try decode(a, raw, fmt);
            if (s.result) |r| gpa.free(r);
            s.result = null;
            // A safe interpreter with no handler runs no script, as in Tcl.
            if (s.it.is_safe and s.handler == null) return ack(true);
            // The handler is a command prefix, as in Tcl: its words, then
            // the script as one word.
            const script = if (s.handler) |h| blk: {
                var buf: std.ArrayList(u8) = .empty;
                try buf.appendSlice(a, h);
                try buf.append(a, ' ');
                try value.appendElement(a, &buf, text, true);
                break :blk buf.items;
            } else text;
            const cur = current orelse s.it;
            const handled = s.handler != null;
            const c = (try @import("event.zig").runGlobal(cur, s.it, script)) orelse return ack(handled);
            // The script can end the server: `dde servername` with a new
            // name, or `interp delete`.
            if (!live(s)) return ack(c.code == 0 or handled);
            s.result = try gpa.dupe(u8, try s.it.str(c.res));
            // As in Tcl, an error of a handler is no error of the call:
            // the client reads the result of the handler.
            return ack(c.code == 0 or handled);
        },
        xtyp_request => {
            const s = convServer(conv) orelse return null;
            const item = try query(a, h2);
            const text: []const u8 = if (eqlName(item, result_item))
                s.result orelse return null
            else blk: {
                if (s.it.is_safe or s.handler != null) return null;
                const full = try std.mem.concat(a, u8, &.{ "::", item });
                const v = (s.it.getVarQuiet(full) catch return null) orelse return null;
                break :blk try s.it.str(v);
            };
            const bytes = try encode(a, text, fmt) orelse return null;
            return W.DdeCreateDataHandle(inst, bytes.ptr, @intCast(bytes.len), 0, h2, fmt, 0);
        },
        xtyp_poke => {
            const s = convServer(conv) orelse return ack(false);
            if (s.it.is_safe or s.handler != null) return ack(false);
            const item = try query(a, h2);
            const raw = try dataOf(a, data);
            const text = switch (fmt) {
                cf_unicode => try narrow(a, trimUnits(try units(a, raw))),
                cf_text => std.mem.trimEnd(u8, raw, "\x00"),
                else => return ack(false),
            };
            const full = try std.mem.concat(a, u8, &.{ "::", item });
            s.it.setVar(full, .{ .str = try s.it.alloc().dupe(u8, text) }) catch return ack(false);
            return ack(true);
        },
        else => return null,
    }
}

fn trimUnits(u: []const u16) []const u16 {
    const end = std.mem.indexOfScalar(u16, u, 0) orelse u.len;
    return u[0..end];
}

fn dataOf(a: std.mem.Allocator, h: HDDEDATA) Error![]u8 {
    if (h == null) return "";
    const n = W.DdeGetData(h, null, 0, 0);
    const out = try a.alloc(u8, n);
    _ = W.DdeGetData(h, out.ptr, n, 0);
    return out;
}

/// The text of the data of an execute: UTF-16 from a client of Unicode,
/// or the bytes of UTF-8 of `-binary`, which hold no NUL before their
/// end.
fn decode(a: std.mem.Allocator, raw: []const u8, fmt: u32) Error![]const u8 {
    const body = std.mem.trimEnd(u8, raw, "\x00");
    const has_nul = std.mem.indexOfScalar(u8, body, 0) != null;
    const utf16 = fmt == cf_unicode or (fmt != cf_text and raw.len % 2 == 0 and
        (has_nul or !std.unicode.utf8ValidateSlice(body)));
    if (utf16) return narrow(a, trimUnits(try units(a, raw)));
    return body;
}

/// The data of `text` in the format `fmt`, with its NUL, or null for a
/// format of no text.
fn encode(a: std.mem.Allocator, text: []const u8, fmt: u32) Error!?[]const u8 {
    switch (fmt) {
        cf_unicode => {
            const w = try wide(a, text);
            return std.mem.sliceAsBytes(w[0 .. w.len + 1]);
        },
        cf_text => return try std.mem.concat(a, u8, &.{ text, "\x00" }),
        else => return null,
    }
}

/// Removes the server of `it`, when its interpreter ends or gets
/// another name.
fn unserve(it: *Interp) void {
    take();
    var k: usize = 0;
    var left = false;
    const me = W.GetCurrentThreadId();
    while (k < servers.items.len) {
        const s = servers.items[k];
        if (s.it != it) {
            if (s.thread == me) left = true;
            k += 1;
            continue;
        }
        _ = servers.swapRemove(k);
        var j: usize = 0;
        while (j < convs.items.len) {
            if (convs.items[j].server == s) _ = convs.swapRemove(j) else j += 1;
        }
        if (s.thread == me and inst != 0) _ = W.DdeFreeStringHandle(inst, s.hsz);
        if (s.result) |r| gpa.free(r);
        if (s.handler) |h| gpa.free(h);
        gpa.free(s.name);
        gpa.destroy(s);
    }
    lock.unlock();
    if (!left and registered and inst != 0) {
        _ = W.DdeNameService(inst, hsz_service, null, dns_unregister);
        registered = false;
    }
}

/// Drops the server of an interpreter that ends.
pub fn drop(it: *Interp) void {
    if (comptime !supported) return;
    if (!it.dde_loaded) return;
    unserve(it);
}

/// True when a server of the desktop, in this process or another, has
/// the name `topic`.
fn taken(it: *Interp, topic: []const u8) Error!bool {
    take();
    for (servers.items) |s| {
        if (s.it != it and eqlName(s.name, topic)) {
            lock.unlock();
            return true;
        }
    }
    lock.unlock();
    const t = try hsz(topic);
    defer _ = W.DdeFreeStringHandle(inst, t);
    const list = W.DdeConnectList(inst, hsz_service, t, null, null);
    if (list == null) return false;
    defer _ = W.DdeDisconnectList(list);
    return W.DdeQueryNextServer(list, null) != null;
}

/// Makes the command `dde` in `it`: a hidden command in a safe
/// interpreter. It gives the package `dde`.
pub fn install(it: *Interp) Error!void {
    if (comptime !supported) return;
    const bit = @backingInt(interp.Capability.dde);
    if (it.is_safe) {
        const a = it.alloc();
        const c = try a.create(interp.Command);
        c.* = .{ .name = "dde", .impl = .{ .native = cmdDde }, .needs = bit };
        try it.hidden.put(a, "dde", c);
    } else try it.register("dde", cmdDde);
    it.dde_loaded = true;
    const script = try std.fmt.allocPrint(it.alloc(), "package provide dde {s}", .{version(it)});
    _ = it.eval(script) catch {};
}

fn allowed(it: *Interp, svc: []const u8) bool {
    for (it.hosts.dde_allow) |e| {
        if (std.mem.eql(u8, e, "*") or eqlName(e, svc)) return true;
    }
    return false;
}

fn denied(it: *Interp, svc: []const u8) Error {
    return it.failCode("ZTCL DDE DENIED", "the embedder did not allow the DDE service \"{s}\"", .{svc});
}

const subs = [_][]const u8{ "servername", "execute", "poke", "request", "services", "eval" };

fn cmdDde(it: *Interp, argv: []const Value, _: ?*interp.Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("dde command ?arg ...?");
    const word = try it.str(argv[1]);
    var hit: ?usize = null;
    var count: usize = 0;
    for (subs, 0..) |s, k| {
        if (std.mem.eql(u8, s, word)) {
            hit = k;
            count = 1;
            break;
        }
        if (word.len > 0 and std.mem.startsWith(u8, s, word)) {
            hit = k;
            count += 1;
        }
    }
    if (count != 1) return it.failCode(try std.fmt.allocPrint(it.alloc(), "TCL LOOKUP INDEX command {s}", .{word}), "bad command \"{s}\": must be servername, execute, poke, request, services, or eval", .{word});
    try start(it);
    const saved = current;
    current = it;
    defer current = saved;
    const args = argv[2..];
    return switch (hit.?) {
        0 => serverName(it, args),
        1 => execute(it, args),
        2 => poke(it, args),
        3 => request(it, args),
        4 => services(it, args),
        5 => evalCmd(it, args),
        else => unreachable,
    };
}

fn serverName(it: *Interp, args: []const Value) Error!Value {
    var force = false;
    var handler: ?[]const u8 = null;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const s = try it.str(args[i]);
        if (s.len == 0 or s[0] != '-') break;
        if (std.mem.eql(u8, s, "--")) {
            i += 1;
            break;
        }
        if (std.mem.eql(u8, s, "-force")) {
            force = true;
        } else if (std.mem.eql(u8, s, "-handler") and i + 1 < args.len) {
            i += 1;
            handler = try it.str(args[i]);
        } else return it.failCode(try std.fmt.allocPrint(it.alloc(), "TCL LOOKUP INDEX option {s}", .{s}), "bad option \"{s}\": must be -force, -handler, or --", .{s});
    }
    if (args.len - i > 1) return it.wrongArgs("dde servername ?-force? ?-handler proc? ?--? ?serverName?");
    if (i == args.len) {
        take();
        defer lock.unlock();
        const s = serverOf(it) orelse return Value.empty;
        return .{ .str = try it.alloc().dupe(u8, s.name) };
    }
    const topic = try it.str(args[i]);
    if (it.dde_strict and handler == null) return it.failCode("ZTCL DDE HANDLER", "a server needs -handler: the embedder runs no script of another program without one", .{});
    var name = topic;
    if (!force) {
        var n: usize = 1;
        while (try taken(it, name)) {
            n += 1;
            name = try std.fmt.allocPrint(it.alloc(), "{s} #{d}", .{ topic, n });
        }
    }
    unserve(it);
    const s = try gpa.create(Server);
    s.* = .{
        .it = it,
        .name = try gpa.dupe(u8, name),
        .handler = if (handler) |h| try gpa.dupe(u8, h) else null,
        .thread = W.GetCurrentThreadId(),
        .hsz = try hsz(name),
    };
    take();
    servers.append(gpa, s) catch {
        lock.unlock();
        return error.OutOfMemory;
    };
    lock.unlock();
    if (!registered) {
        _ = W.DdeNameService(inst, hsz_service, null, dns_register);
        registered = true;
    }
    return .{ .str = try it.alloc().dupe(u8, name) };
}

/// The options of a client command: `-async` and `-binary`, as `ok`
/// allows them.
const Opts = struct { async_: bool = false, binary: bool = false, rest: []const Value };

fn options(it: *Interp, args: []const Value, ok_async: bool, need: usize, comptime usage: []const u8) Error!Opts {
    var o: Opts = .{ .rest = args };
    var i: usize = 0;
    while (i < args.len and args.len - i > need) : (i += 1) {
        const s = try it.str(args[i]);
        if (ok_async and std.mem.eql(u8, s, "-async")) {
            o.async_ = true;
        } else if (std.mem.eql(u8, s, "-binary")) {
            o.binary = true;
        } else return it.wrongArgs(usage);
    }
    o.rest = args[i..];
    if (o.rest.len != need) return it.wrongArgs(usage);
    return o;
}

/// The bytes of a byte string: each character below 256 is one byte.
fn bytesOf(it: *Interp, v: Value) Error![]const u8 {
    const s = try it.str(v);
    const view = std.unicode.Utf8View.init(s) catch return s;
    var out: std.ArrayList(u8) = .empty;
    var iter = view.iterator();
    while (iter.nextCodepoint()) |c| try out.append(it.alloc(), @truncate(c));
    return out.items;
}

fn connect(it: *Interp, svc: []const u8, topic: []const u8) Error!HCONV {
    if (!allowed(it, svc)) return denied(it, svc);
    const s = try hsz(svc);
    defer _ = W.DdeFreeStringHandle(inst, s);
    const t = try hsz(topic);
    defer _ = W.DdeFreeStringHandle(inst, t);
    const c = W.DdeConnect(inst, s, t, null);
    if (c == null) return it.failCode("TCL DDE NOSERVER", "no registered server named \"{s}\"", .{topic});
    return c;
}

/// The error of the last call that failed.
fn lastError(it: *Interp) Error {
    const e = W.DdeGetLastError(inst);
    if (e == err_notprocessed) return it.failCode("TCL DDE NOTPROCESSED", "remote server cannot handle this command", .{});
    if (e == err_busy) return it.failCode("TCL DDE BUSY", "remote server is busy", .{});
    if (e == err_no_conv) return it.failCode("TCL DDE NOSERVER", "remote server is gone", .{});
    for (timeouts) |t| if (e == t) return it.failCode("TCL DDE TIMEOUT", "remote interpreter did not respond", .{});
    return it.failCode("TCL DDE ERROR", "dde command failed: error {d}", .{e});
}

/// Runs an execute on `c`: an error of the script comes back as the
/// error of the command.
fn run(it: *Interp, c: HCONV, data: []const u8, fmt: u32, async_: bool) Error!void {
    if (async_) {
        var id: u32 = 0;
        if (W.DdeClientTransaction(data.ptr, @intCast(data.len), c, null, fmt, xtyp_execute, timeout_async, &id) == null) {
            _ = W.DdeDisconnect(c);
            return lastError(it);
        }
        try pending.append(gpa, c);
        return;
    }
    if (W.DdeClientTransaction(data.ptr, @intCast(data.len), c, null, fmt, xtyp_execute, timeout_sync, null) == null) {
        const e = W.DdeGetLastError(inst);
        if (e == err_notprocessed) {
            if (try fetch(it, c, result_item, cf_unicode)) |msg| return it.failCode("TCL DDE REMOTE", "{s}", .{try narrow(it.alloc(), trimUnits(try units(it.alloc(), msg)))});
        }
        return lastError(it);
    }
}

/// The data of a request of `item` on `c`, or null when the server
/// gives none.
fn fetch(it: *Interp, c: HCONV, item: []const u8, fmt: u32) Error!?[]u8 {
    const h = try hsz(item);
    defer _ = W.DdeFreeStringHandle(inst, h);
    const d = W.DdeClientTransaction(null, 0, c, h, fmt, xtyp_request, timeout_sync, null);
    if (d == null) return null;
    defer _ = W.DdeFreeDataHandle(d);
    return try dataOf(it.alloc(), d);
}

fn textData(it: *Interp, v: Value, binary: bool) Error!struct { bytes: []const u8, fmt: u32 } {
    if (binary) return .{ .bytes = try bytesOf(it, v), .fmt = cf_text };
    const w = try wide(it.alloc(), try it.str(v));
    return .{ .bytes = std.mem.sliceAsBytes(w[0 .. w.len + 1]), .fmt = cf_unicode };
}

fn execute(it: *Interp, args: []const Value) Error!Value {
    const o = try options(it, args, true, 3, "dde execute ?-async? ?-binary? serviceName topicName value");
    const d = try textData(it, o.rest[2], o.binary);
    if (o.binary and d.bytes.len == 0) return it.failCode("TCL DDE EXECUTE", "cannot execute null data", .{});
    const c = try connect(it, try it.str(o.rest[0]), try it.str(o.rest[1]));
    defer if (!o.async_) {
        _ = W.DdeDisconnect(c);
    };
    try run(it, c, d.bytes, d.fmt, o.async_);
    return Value.empty;
}

fn poke(it: *Interp, args: []const Value) Error!Value {
    const o = try options(it, args, false, 4, "dde poke ?-binary? serviceName topicName item value");
    const item = try it.str(o.rest[2]);
    if (item.len == 0) return it.failCode("TCL DDE POKE", "cannot have a null item", .{});
    const d = try textData(it, o.rest[3], o.binary);
    const c = try connect(it, try it.str(o.rest[0]), try it.str(o.rest[1]));
    defer _ = W.DdeDisconnect(c);
    const h = try hsz(item);
    defer _ = W.DdeFreeStringHandle(inst, h);
    if (W.DdeClientTransaction(d.bytes.ptr, @intCast(d.bytes.len), c, h, d.fmt, xtyp_poke, timeout_sync, null) == null) return lastError(it);
    return Value.empty;
}

fn request(it: *Interp, args: []const Value) Error!Value {
    const o = try options(it, args, false, 3, "dde request ?-binary? serviceName topicName value");
    const item = try it.str(o.rest[2]);
    if (item.len == 0) return it.failCode("TCL DDE REQUEST", "cannot request value of null data", .{});
    const c = try connect(it, try it.str(o.rest[0]), try it.str(o.rest[1]));
    defer _ = W.DdeDisconnect(c);
    const fmt = if (o.binary) cf_text else cf_unicode;
    const data = (try fetch(it, c, item, fmt)) orelse return lastError(it);
    if (o.binary) {
        // A byte string: each byte is the character of its code.
        var out: std.ArrayList(u8) = .empty;
        for (data) |b| {
            var tmp: [2]u8 = undefined;
            const n = std.unicode.utf8Encode(b, &tmp) catch unreachable;
            try out.appendSlice(it.alloc(), tmp[0..n]);
        }
        return .{ .str = out.items };
    }
    return .{ .str = try narrow(it.alloc(), trimUnits(try units(it.alloc(), data))) };
}

fn services(it: *Interp, args: []const Value) Error!Value {
    if (args.len != 2) return it.wrongArgs("dde services serviceName topicName");
    const a = it.alloc();
    const svc = try it.str(args[0]);
    const topic = try it.str(args[1]);
    const s: HSZ = if (svc.len == 0) null else try hsz(svc);
    defer if (s != null) {
        _ = W.DdeFreeStringHandle(inst, s);
    };
    const t: HSZ = if (topic.len == 0) null else try hsz(topic);
    defer if (t != null) {
        _ = W.DdeFreeStringHandle(inst, t);
    };
    var out: std.ArrayList(Value) = .empty;
    const list = W.DdeConnectList(inst, s, t, null, null);
    if (list == null) return Value.empty;
    defer _ = W.DdeDisconnectList(list);
    var c: HCONV = null;
    while (true) {
        c = W.DdeQueryNextServer(list, c);
        if (c == null) break;
        var info: ConvInfo = std.mem.zeroes(ConvInfo);
        info.cb = @sizeOf(ConvInfo);
        if (W.DdeQueryConvInfo(c, qid_sync, &info) == 0) continue;
        const pair = [_]Value{ .{ .str = try query(a, info.svc_partner) }, .{ .str = try query(a, info.topic) } };
        try out.append(a, try value.newList(a, &pair));
    }
    return value.newList(a, out.items);
}

fn listWord(it: *Interp, s: []const u8) Error![]const u8 {
    var buf: std.ArrayList(u8) = .empty;
    try value.appendElement(it.alloc(), &buf, s, true);
    return buf.items;
}

fn evalCmd(it: *Interp, args: []const Value) Error!Value {
    var i: usize = 0;
    var async_ = false;
    if (args.len > 0 and std.mem.eql(u8, try it.str(args[0]), "-async")) {
        async_ = true;
        i = 1;
    }
    if (args.len - i < 2) return it.wrongArgs("dde eval ?-async? serviceName args");
    const topic = try it.str(args[i]);
    if (topic.len == 0) return it.failCode("TCL DDE EVAL", "invalid service name \"\"", .{});
    const words = args[i + 1 ..];
    const script = if (words.len == 1) try it.str(words[0]) else try @import("listcmd.zig").concat(it, words);
    if (!allowed(it, service)) return denied(it, service);
    // A server of this thread runs the script with no call of DDE, as
    // in Tcl: an error of the script, or of its handler, is the error
    // of `eval`.
    if (!async_) local: {
        take();
        const s = named(topic);
        lock.unlock();
        const x = s orelse break :local;
        if (x.it.is_safe and x.handler == null) break :local;
        const text = if (x.handler) |h| try std.mem.concat(it.alloc(), u8, &.{ h, " ", try listWord(it, script) }) else script;
        const c = (try @import("event.zig").runGlobal(it, x.it, text)) orelse return Value.empty;
        const msg = try x.it.str(c.res);
        if (c.code == 1) return it.fail("{s}", .{try it.alloc().dupe(u8, msg)});
        return .{ .str = try it.alloc().dupe(u8, msg) };
    }
    const w = try wide(it.alloc(), script);
    const c = try connect(it, service, topic);
    defer if (!async_) {
        _ = W.DdeDisconnect(c);
    };
    try run(it, c, std.mem.sliceAsBytes(w[0 .. w.len + 1]), cf_unicode, async_);
    if (async_) return Value.empty;
    const data = (try fetch(it, c, result_item, cf_unicode)) orelse return lastError(it);
    return .{ .str = try narrow(it.alloc(), trimUnits(try units(it.alloc(), data))) };
}
