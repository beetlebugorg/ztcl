//! The handler core of an HTTP server: one request runs against a Tcl
//! script and gives one response (ztcl#1392). A native server and a
//! WebAssembly component call the same code. This file has no socket and
//! no HTTP parser.
//!
//! A `Worker` has one interpreter. `run` does these steps:
//!
//! 1. `Interp.reset` frees the heap and makes the interpreter new. This
//!    is before each request, so a request finds no variable, proc,
//!    namespace, channel, event, alias, trace, or package of the request
//!    before it.
//! 2. The host state that is not new after a reset gets its value again:
//!    the Tcl release, the seed of `rand()`, and the limits, with the
//!    recursion limit.
//! 3. The script runs at the top level.
//! 4. `handle REQ` runs, and its result becomes the response.
//!
//! `REQ` is a dict with these keys, in this order:
//!
//! - `method` and `path`: the text of the request.
//! - `query`: a dict of the decoded query string. The last value of a key
//!   stays. A `+` is a space, and a `%` with no two hex digits after it
//!   stays as it is.
//! - `headers`: a dict. Each name is in lower case. The values of headers
//!   with one name join with `, ` in their order.
//! - `body`: a byte array.
//!
//! A byte of the path, the query, or a header that is not part of valid
//! UTF-8 becomes the character of the same number (ISO 8859-1), so each
//! string of the script is valid.
//!
//! The result of `handle` is a dict with the optional keys `status` (an
//! integer from 100 to 599, default 200), `headers` (a dict), and `body`.
//! A byte array gives its bytes as the body. Any other value gives its
//! text in UTF-8. The header names and values go out as they are: the
//! writer of the response checks them for line ends.
//!
//! A request that fails gives status 500 with the body `internal error`,
//! or 413 for a body above the limit. The log gets the cause, and the
//! client does not. Each line of a failure starts with the name of the
//! `Reason`.
//!
//! With no capability, the response and the count of compute units depend
//! only on the script, the request, the limits, and `Worker.seed`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("../interp/interp.zig");
const value = @import("../value.zig");
const dict = @import("../dict.zig");
const expr = @import("../expr.zig");
const meter = @import("../meter.zig");

const Allocator = std.mem.Allocator;
const Interp = interp.Interp;
const Value = interp.Value;
const Capability = interp.Capability;

/// The bits of `interp.Capability` that a handler has. 0 is none, also
/// no `clock`, which `Interp.init` turns on.
pub const Caps = u64;
pub const no_caps: Caps = 0;

/// The limits of one request.
pub const Limits = struct {
    /// The compute units of the script and of `handle` together.
    compute: u64 = 10_000_000,
    /// The bytes of the interpreter, with its own commands.
    mem: usize = 32 << 20,
    /// The bytes of the body of a request.
    body: usize = 1 << 20,
};

pub const Header = [2][]const u8;

pub const Request = struct {
    method: []const u8,
    path: []const u8,
    /// The text after the `?`, with its escapes.
    query: []const u8 = "",
    headers: []const Header = &.{},
    body: []const u8 = "",
};

pub const Reason = enum { ok, script_error, compute, memory, time, bad_response, body_too_large };

pub const Response = struct {
    status: u16,
    headers: []const Header = &.{},
    body: []const u8 = "",
    /// The compute units of the script and of `handle`.
    units: u64 = 0,
    reason: Reason = .ok,
};

/// Where the output of `puts` and the causes of the failures go. `text`
/// is valid only during the call. One `puts` gives one call, with no
/// newline at the end of `text`.
pub const Log = struct {
    ctx: ?*anyopaque = null,
    write: *const fn (ctx: ?*anyopaque, kind: Kind, text: []const u8) void,

    pub const Kind = enum { puts, failure };
};

/// One interpreter and the script that it runs for each request. A worker
/// is for one thread at a time, and it must not move after `init`.
pub const Worker = struct {
    /// `errorInfo` cuts a command at 150 characters, so it has these bytes.
    const call_max = 100;

    /// The interpreter. After `init` and before the first `run`, a host
    /// can set its services here, such as the clock (`hosts.clock`), the
    /// network policy (`hosts.net`), and the root folder
    /// (`fsroot.setRoot`). They stay for each request.
    it: Interp,
    gpa: Allocator,
    script: []const u8,
    caps: Caps,
    limits: Limits,
    /// The seed of `rand()` at the start of each request.
    seed: u64 = 1,
    log: ?Log = null,
    /// The recursion limit that the host left before the first request.
    /// `interp recursionlimit` of a script changes the one of `it`, which
    /// a reset keeps.
    max_depth: ?u64 = null,
    /// `cancel` reaches a script only while `running`: a reset and the
    /// setup of the limits run with no cancel. `lock` guards both flags.
    lock: std.atomic.Mutex = .unlocked,
    running: bool = false,
    /// The interpreter is as after `rest`: no request ran in it.
    clean: bool = false,
    /// The start of the text of the call of `handle`, for `trace`.
    call: [call_max]u8 = undefined,
    call_len: usize = 0,
    canceled: bool = false,

    /// Makes the interpreter. `script` is copied. The script does not run
    /// here, so an error in it is an error of each request.
    pub fn init(w: *Worker, gpa: Allocator, script: []const u8, caps: Caps, limits: Limits) !void {
        const copy = try gpa.dupe(u8, script);
        errdefer gpa.free(copy);
        w.* = .{ .it = undefined, .gpa = gpa, .script = copy, .caps = caps, .limits = limits };
        try w.it.initBare(gpa);
        errdefer w.it.deinit();
        w.it.output = .{ .ctx = w, .write = puts };
        if (caps & @backingInt(Capability.clock) != 0 and comptime @import("builtin").os.tag != .uefi)
            w.it.hosts.clock = @import("../hostclock.zig").default;
        try w.it.allow(caps);
    }

    pub fn deinit(w: *Worker) void {
        w.it.deinit();
        w.gpa.free(w.script);
        w.* = undefined;
    }

    /// Runs one request. The response is in `arena`, and no part of it
    /// points into the interpreter. The only error is the end of the
    /// memory of the host: a failure of the script is a response. The
    /// worker can run the next request after each of them.
    pub fn run(w: *Worker, req: Request, arena: Allocator) error{OutOfMemory}!Response {
        if (req.body.len > w.limits.body) {
            w.fail(.body_too_large, try std.fmt.allocPrint(arena, "the body has {d} bytes, and the limit is {d}", .{ req.body.len, w.limits.body }), arena);
            return .{ .status = 413, .body = "body too large", .reason = .body_too_large };
        }
        try w.rest();
        w.clean = false;
        w.setRunning(true);
        const out = w.serve(req, arena);
        w.setRunning(false);
        const units = w.limits.compute - w.it.compute_limit;
        var r = out catch |e| try w.failed(e, arena);
        r.units = units;
        return r;
    }

    /// Ends what the last request left: its channels, its events, and its
    /// memory. `run` does it too, so a host calls this after it has given
    /// the response away, and the end of a file does not wait for the next
    /// request.
    pub fn rest(w: *Worker) error{OutOfMemory}!void {
        if (w.clean) return;
        try w.fresh();
        w.clean = true;
    }

    /// Runs the script as `run` does, and looks for its proc `handle`.
    /// Gives null, or the text of the fault, for a check at the start of a
    /// server.
    pub fn load(w: *Worker, arena: Allocator) error{OutOfMemory}!?[]const u8 {
        try w.rest();
        w.clean = false;
        w.setRunning(true);
        const out = w.it.evalFile(w.script);
        w.setRunning(false);
        _ = out catch |e| return try arena.dupe(u8, (try w.cause(e, arena))[1]);
        if (!w.it.commands.contains("handle")) return "the script has no proc handle";
        return null;
    }

    /// Stops the script of the running request, from any thread. The
    /// response then has the reason `time`. No `catch` stops the end of
    /// the script. A script inside one long native call ends after that
    /// call. With no running script, the call does nothing.
    pub fn cancel(w: *Worker) void {
        while (!w.lock.tryLock()) std.atomic.spinLoopHint();
        defer w.lock.unlock();
        if (!w.running) return;
        w.canceled = true;
        w.it.cancelEval(true, "the request took too much time") catch {};
    }

    fn setRunning(w: *Worker, on: bool) void {
        while (!w.lock.tryLock()) std.atomic.spinLoopHint();
        defer w.lock.unlock();
        w.running = on;
        if (on) w.canceled = false;
    }

    /// A new interpreter with the limits of the request.
    fn fresh(w: *Worker) error{OutOfMemory}!void {
        const it = &w.it;
        meter.sync(it);
        // The setup of the commands runs with no limit: the request
        // before can have used each unit.
        it.compute_limit = std.math.maxInt(u64);
        it.mem_limit = std.math.maxInt(usize);
        if (w.max_depth == null) w.max_depth = it.max_depth;
        it.max_depth = w.max_depth.?;
        // The reset writes the buffers of the channels. A pipe whose other
        // side does not read gets no time here, so its bytes go away.
        const wait = it.wait_limit;
        it.wait_limit = 1;
        defer it.wait_limit = wait;
        w.call_len = 0;
        try it.reset();
        try it.setTclVersion(.host_default);
        expr.setSeed(it, w.seed);
        it.compute_limit = w.limits.compute;
        it.meter_mark = w.limits.compute;
        it.mem_limit = w.limits.mem;
        // The descriptors belong to the server, so a handler that opens too
        // many would stop it for each client.
        if (comptime @hasField(@TypeOf(it.chans), "limit")) it.chans.limit = @import("../chanlimit.zig").default;
    }

    const Fault = interp.Error || error{ OverMemory, BadResponse };

    fn serve(w: *Worker, req: Request, arena: Allocator) Fault!Response {
        const it = &w.it;
        try w.checkMem();
        _ = try it.evalFile(w.script);
        const words = try value.newList(it.alloc(), &.{ .{ .str = "handle" }, try request(it, req, arena) });
        try it.hold(words);
        const text = try it.str(words);
        w.call_len = @min(text.len, call_max);
        @memcpy(w.call[0..w.call_len], text[0..w.call_len]);
        try w.checkMem();
        // No collection runs outside a script, so `r` stays valid here.
        const r = try it.evalTopWords(words.list.items());
        return w.response(r, arena);
    }

    /// An eval that starts above the memory limit runs with the hard cap
    /// only (`Interp.startTop`), so the check is here.
    fn checkMem(w: *Worker) error{OverMemory}!void {
        if (!w.it.overLimit()) return;
        w.it.collect();
        if (w.it.overLimit()) return error.OverMemory;
    }

    fn response(w: *Worker, v: Value, arena: Allocator) Fault!Response {
        const it = &w.it;
        var out: Response = .{ .status = 200 };
        const items = try w.pairs(v, "the result of handle", arena);
        var i: usize = 0;
        // A key that comes twice keeps its last value, as in each dict.
        while (i < items.len) : (i += 2) {
            const key = try it.str(items[i]);
            const val = items[i + 1];
            if (std.mem.eql(u8, key, "status")) {
                const n = val.asInt() orelse 0;
                if (n < 100 or n > 599) return w.bad(arena, "the status \"{s}\" is not an integer from 100 to 599", .{try it.str(val)});
                out.status = @intCast(n);
            } else if (std.mem.eql(u8, key, "headers")) {
                out.headers = try w.headers(val, arena);
            } else if (std.mem.eql(u8, key, "body")) {
                out.body = try arena.dupe(u8, if (val == .bytes) val.bytes.data else try it.str(val));
            } else return w.bad(arena, "the key \"{s}\" is not status, headers, or body", .{key});
        }
        return out;
    }

    fn headers(w: *Worker, v: Value, arena: Allocator) Fault![]const Header {
        const items = try w.pairs(v, "the value of headers", arena);
        var map: std.StringArrayHashMapUnmanaged([]const u8) = .empty;
        var i: usize = 0;
        while (i < items.len) : (i += 2) {
            const name = try arena.dupe(u8, try w.it.str(items[i]));
            try map.put(arena, name, try arena.dupe(u8, try w.it.str(items[i + 1])));
        }
        const out = try arena.alloc(Header, map.count());
        for (out, map.keys(), map.values()) |*h, k, x| h.* = .{ k, x };
        return out;
    }

    fn pairs(w: *Worker, v: Value, what: []const u8, arena: Allocator) Fault![]const Value {
        return dict.flatPairs(&w.it, v) catch |e| switch (e) {
            error.OutOfMemory => error.OutOfMemory,
            else => w.bad(arena, "{s} is not a dict", .{what}),
        };
    }

    /// Leaves the message in the result of the interpreter for `failed`.
    fn bad(w: *Worker, arena: Allocator, comptime fmt: []const u8, args: anytype) Fault {
        w.it.result = .{ .str = try std.fmt.allocPrint(arena, fmt, args) };
        return error.BadResponse;
    }

    /// The response of a failure. Its cause goes to the log.
    fn failed(w: *Worker, e: Fault, arena: Allocator) error{OutOfMemory}!Response {
        const reason, const text = try w.cause(e, arena);
        w.fail(reason, text, arena);
        return .{ .status = 500, .body = "internal error", .reason = reason };
    }

    fn cause(w: *Worker, e: Fault, arena: Allocator) error{OutOfMemory}!struct { Reason, []const u8 } {
        const it = &w.it;
        const reason: Reason = switch (e) {
            error.BadResponse => .bad_response,
            error.OverMemory => .memory,
            // The counter refused a request above the cap, or the host has
            // no more memory.
            error.OutOfMemory => if (it.counter.refused) .memory else return error.OutOfMemory,
            else => if (it.limit_failed) .compute else if (it.result == .str and it.result.str.ptr == interp.mem_message.ptr) .memory else if (w.canceled) .time else .script_error,
        };
        return .{ reason, switch (reason) {
            .memory => interp.mem_message,
            .bad_response => it.result.str,
            else => try w.trace(arena),
        } };
    }

    /// The message of the last error and `errorInfo`, which starts with
    /// the message in most cases.
    fn trace(w: *Worker, arena: Allocator) error{OutOfMemory}![]const u8 {
        const it = &w.it;
        // The limits are of the script. The report has its own memory.
        it.mem_limit = std.math.maxInt(usize);
        const msg = it.str(it.result) catch return error.OutOfMemory;
        const v = (it.getVarQuiet("::errorInfo") catch null) orelse return msg;
        const info = w.noCall(it.str(v) catch return error.OutOfMemory);
        if (std.mem.startsWith(u8, info, msg)) return info;
        return std.fmt.allocPrint(arena, "{s}\n{s}", .{ msg, info });
    }

    /// `info` without its last part, the call of `handle`: its words are
    /// the request, with each password in the headers.
    fn noCall(w: *const Worker, info: []const u8) []const u8 {
        if (w.call_len == 0) return info;
        var end = info.len;
        while (std.mem.lastIndexOf(u8, info[0..end], w.call[0..w.call_len])) |i| {
            // The line before it is `invoked from within` or `while executing`.
            if (i >= 2 and std.mem.eql(u8, info[i - 2 .. i], "\n\""))
                return info[0 .. std.mem.lastIndexOfScalar(u8, info[0 .. i - 2], '\n') orelse 0];
            end = i;
        }
        return info;
    }

    fn fail(w: *Worker, reason: Reason, text: []const u8, arena: Allocator) void {
        const log = w.log orelse return;
        const line = std.fmt.allocPrint(arena, "{s}: {s}", .{ @tagName(reason), text }) catch @tagName(reason);
        log.write(log.ctx, .failure, line);
    }

    fn puts(ctx: ?*anyopaque, bytes: []const u8) void {
        const w: *Worker = @ptrCast(@alignCast(ctx.?));
        const log = w.log orelse return;
        log.write(log.ctx, .puts, if (std.mem.endsWith(u8, bytes, "\n")) bytes[0 .. bytes.len - 1] else bytes);
    }
};

/// The dict of a request. The values are in the heap of `it`, and the
/// tables that find a second key are in `arena`.
fn request(it: *Interp, req: Request, arena: Allocator) error{OutOfMemory}!Value {
    const a = it.alloc();
    return value.newList(a, &.{
        .{ .str = "method" },  .{ .str = try tclText(a, req.method) },
        .{ .str = "path" },    .{ .str = try tclText(a, req.path) },
        .{ .str = "query" },   try query(a, req.query, arena),
        .{ .str = "headers" }, try headerDict(a, req.headers, arena),
        .{ .str = "body" },    try value.newBytes(a, try a.dupe(u8, req.body)),
    });
}

const Map = std.StringArrayHashMapUnmanaged([]const u8);

fn query(a: Allocator, s: []const u8, arena: Allocator) error{OutOfMemory}!Value {
    var map: Map = .empty;
    var parts = std.mem.tokenizeScalar(u8, s, '&');
    while (parts.next()) |p| {
        const eq = std.mem.indexOfScalar(u8, p, '=') orelse p.len;
        try map.put(arena, try decode(arena, p[0..eq]), try decode(arena, p[@min(eq + 1, p.len)..]));
    }
    return dictOf(a, &map);
}

/// Decodes the `+` and the `%XX` of one key or value.
fn decode(arena: Allocator, s: []const u8) error{OutOfMemory}![]const u8 {
    const out = try arena.alloc(u8, s.len);
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) : (n += 1) {
        out[n] = if (s[i] == '+') ' ' else s[i];
        if (s[i] == '%' and i + 2 < s.len) hex: {
            const hi = std.fmt.charToDigit(s[i + 1], 16) catch break :hex;
            const lo = std.fmt.charToDigit(s[i + 2], 16) catch break :hex;
            out[n] = hi * 16 + lo;
            i += 2;
        }
        i += 1;
    }
    return out[0..n];
}

fn headerDict(a: Allocator, headers: []const Header, arena: Allocator) error{OutOfMemory}!Value {
    var map: std.StringArrayHashMapUnmanaged(std.ArrayList(u8)) = .empty;
    for (headers) |h| {
        const gop = try map.getOrPut(arena, try std.ascii.allocLowerString(arena, h[0]));
        if (!gop.found_existing) gop.value_ptr.* = .empty;
        if (gop.found_existing) try gop.value_ptr.appendSlice(arena, ", ");
        try gop.value_ptr.appendSlice(arena, h[1]);
    }
    var flat: Map = .empty;
    try flat.ensureTotalCapacity(arena, map.count());
    for (map.keys(), map.values()) |k, v| flat.putAssumeCapacity(k, v.items);
    return dictOf(a, &flat);
}

fn dictOf(a: Allocator, map: *const Map) error{OutOfMemory}!Value {
    const l = try value.allocListFill(a, map.count() * 2, map.count() * 2);
    for (map.keys(), map.values(), 0..) |k, v, i| {
        l.obj.buf[2 * i] = .{ .str = try tclText(a, k) };
        l.obj.buf[2 * i + 1] = .{ .str = try tclText(a, v) };
    }
    return .{ .list = l };
}

/// A copy of `s` as a string of Tcl. Each byte that is not part of valid
/// UTF-8 becomes the character of the same number.
fn tclText(a: Allocator, s: []const u8) error{OutOfMemory}![]const u8 {
    if (std.unicode.utf8ValidateSlice(s)) return a.dupe(u8, s);
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) {
        const n = std.unicode.utf8ByteSequenceLength(s[i]) catch 0;
        if (n > 0 and i + n <= s.len and std.unicode.utf8ValidateSlice(s[i..][0..n])) {
            try out.appendSlice(a, s[i..][0..n]);
            i += n;
        } else {
            try value.appendBytesText(a, &out, s[i..][0..1]);
            i += 1;
        }
    }
    return out.items;
}
