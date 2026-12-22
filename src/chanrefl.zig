//! Reflected channels: `chan create mode cmdprefix` and
//! `chan postevent channel eventspec`.
//!
//! A reflected channel is a channel of `chan.zig` with no descriptor
//! (`mem` true, `fd` -1) and a `Filter` whose read and write call the
//! command prefix of the script: `{*}prefix read rcN count` and
//! `{*}prefix write rcN bytes`. So the buffers, the encodings, the
//! translations, `gets`, `read`, `fcopy`, and `eof` of a reflected
//! channel are the ones of each other channel. The other methods are
//! calls from the commands of `chan.zig`: `finalize` from `close`,
//! `seek` from `seek` and `tell`, `configure`, `cget`, `cgetall`, and
//! `blocking` from `fconfigure`, and `watch` from `chan event`.
//!
//! The event loop has no descriptor to poll for such a channel. The
//! script posts an event with `chan postevent`, and `ready` and `serve`
//! (from `chan.extReady` and `chan.extServe`) run the handlers of the
//! posted events in the next pass of the loop.
//!
//! The checks and the messages follow tclsh 8.6.16: the method list of
//! `initialize`, the required methods, a `read` that gives more than the
//! count, a `write` that writes no byte, and a `finalize` that fails.
//! A `read` that fails with `EAGAIN` is a channel with no data yet, and
//! not at its end. A `write` that gives a negative count fails, and its
//! bytes go. A handler that returns a code other than ok and error, such
//! as `break` or 777, fails with "chan handler returned bad code".
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const chan = @import("chan.zig");
const more = @import("more.zig");
const event = @import("event.zig");
const Value = value.Value;
const Interp = interp.Interp;
const Error = interp.Error;
const Channel = chan.Channel;

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// The methods of a handler, in the order of the message of Tcl.
pub const Method = enum { blocking, cget, cgetall, configure, finalize, initialize, read, seek, watch, write };

fn bit(m: Method) u16 {
    return @as(u16, 1) << @backingInt(m);
}

pub const Refl = struct {
    filter: chan.Filter = .{ .read = fRead, .write = fWrite, .closeWrite = fCloseWrite, .deinit = fDeinit },
    drv: chan.Driver = .{ .vt = &vtable },
    /// The interpreter that made the channel, which runs the handler.
    /// Null after its delete: each method then fails with "Owner lost",
    /// as in Tcl (ztcl#2579).
    owner: ?*Interp,
    c: *Channel,
    /// The words of the command prefix.
    prefix: []const Value,
    methods: u16,
    /// The events of the last `watch`: 1 read, 2 write.
    watching: u8 = 0,
    /// The events of `chan postevent` that wait for the event loop.
    posted: u8 = 0,
    finalized: bool = false,
    /// The bytes at the end of the last write that `write` did not take
    /// because it failed with `EAGAIN`. They stay in the buffer of the
    /// channel, and `watch` asks for write events until they go.
    wleft: usize = 0,

    pub fn has(r: *const Refl, m: Method) bool {
        return r.methods & bit(m) != 0;
    }

    /// Calls the method `m` with the channel name and `args`, for a
    /// command of `it`, which gets the result or the error.
    pub fn call(r: *Refl, it: *Interp, m: Method, args: []const Value) Error!Value {
        const words = try it.alloc().alloc(Value, r.prefix.len + 2 + args.len);
        @memcpy(words[0..r.prefix.len], r.prefix);
        words[r.prefix.len] = .{ .str = @tagName(m) };
        words[r.prefix.len + 1] = .{ .str = r.c.name };
        @memcpy(words[r.prefix.len + 2 ..], args);
        return callMethod(it, r.owner, words, @tagName(m));
    }
};

/// Calls a method of a handler of a reflected channel or transform. A
/// code other than ok and error is an error with no level, as in Tcl.
/// The handler runs in `owner`, and `it` gets the result or the error.
pub fn callMethod(it: *Interp, owner: ?*Interp, words: []const Value, method: []const u8) Error!Value {
    const in = owner orelse return it.fail("Owner lost", .{});
    const code: u32 = if (@import("child.zig").callIn(it, in, words)) |v| return v else |e| switch (e) {
        error.TclBreak => 3,
        error.TclContinue => 4,
        error.TclCustom => it.err.custom_code,
        error.TclReturn => switch (it.ret_code) {
            .ok => return it.result,
            .@"error" => return error.TclError,
            else => @backingInt(it.ret_code),
        },
        else => return e,
    };
    const err = it.fail("chan handler returned bad code: {d}", .{code});
    it.startContext("\n    (chan handler subcommand \"{s}\")", .{method});
    return err;
}

fn of(f: *chan.Filter) *Refl {
    return @alignCast(@fieldParentPtr("filter", f));
}

fn fRead(f: *chan.Filter, it: *Interp, _: i32, buf: []u8) Error!usize {
    const r = of(f);
    const want: usize = @min(buf.len, @as(usize, @intCast(@max(r.c.buffersize, 1))));
    const got = r.call(it, .read, &.{.{ .int = @intCast(want) }}) catch |e| {
        if (e == error.TclError and isEagain(it)) {
            r.drv.again = true;
            return 0;
        }
        return e;
    };
    const bytes = try more.bytesOf(it, got);
    if (bytes.len > want) return it.fail("read delivered more than requested", .{});
    @memcpy(buf[0..bytes.len], bytes);
    return bytes.len;
}

/// True when the error of a method is `EAGAIN`: a channel with no data
/// or no room yet.
fn isEagain(it: *Interp) bool {
    const msg = it.str(it.result) catch return false;
    return eql(msg, "EAGAIN");
}

fn fWrite(f: *chan.Filter, it: *Interp, _: i32, data: []const u8) Error!void {
    const r = of(f);
    const had = r.wleft;
    r.wleft = 0;
    var at: usize = 0;
    while (at < data.len) {
        const rest = data[at..];
        // The text is a copy: the write buffer of the channel changes
        // after the call, and the script can keep the value.
        const own = try more.bytesValue(it, try it.alloc().dupe(u8, rest));
        const got = r.call(it, .write, &.{own}) catch |e| {
            // `EAGAIN`: the handler can not take the bytes now. They
            // wait, and the channel asks for write events (ioCmd.test
            // 24.15).
            if (e == error.TclError and isEagain(it)) {
                it.err.active = false;
                it.result = Value.empty;
                r.wleft = rest.len;
                try rewatch(it, r);
                return;
            }
            return e;
        };
        const n = try it.int(got);
        // A negative count is a failed write: the bytes go.
        if (n < 0) return;
        if (n == 0) return it.fail("write wrote nothing", .{});
        if (n > rest.len) return it.fail("write wrote more than requested", .{});
        at += @intCast(n);
    }
    if (had > 0) try rewatch(it, r);
}

const vtable: chan.Driver.VTable = .{
    .ready = dReady,
    .serve = dServe,
    .rewatch = dRewatch,
    .left = dLeft,
    .seek = dSeek,
    .blocking = dBlocking,
    .cget = dCget,
    .cgetall = dCgetall,
    .configure = dConfigure,
};

fn ofD(d: *chan.Driver) *Refl {
    return @alignCast(@fieldParentPtr("drv", d));
}

/// The handler of a reflected channel, or null for another driver.
fn ofDriver(d: ?*chan.Driver) ?*Refl {
    const x = d orelse return null;
    return if (x.vt == &vtable) ofD(x) else null;
}

fn dReady(d: *chan.Driver, it: *Interp) bool {
    return ready(it, ofD(d));
}

fn dServe(d: *chan.Driver, cur: *Interp, it: *Interp) Error!bool {
    return serve(cur, it, ofD(d));
}

fn dRewatch(d: *chan.Driver, it: *Interp) Error!void {
    return rewatch(it, ofD(d));
}

/// The count of bytes at the end of the last write that wait.
fn dLeft(d: *const chan.Driver) usize {
    const r: *const Refl = @alignCast(@fieldParentPtr("drv", d));
    return r.wleft;
}

fn dSeek(d: *chan.Driver, it: *Interp, off: i64, whence: usize) Error!?i64 {
    return seek(it, ofD(d), off, whence);
}

fn dBlocking(d: *chan.Driver, it: *Interp, on: bool) Error!void {
    const r = ofD(d);
    if (r.has(.blocking)) _ = try r.call(it, .blocking, &.{.{ .int = @intFromBool(on) }});
}

fn dCget(d: *chan.Driver, it: *Interp, name: []const u8) Error!?Value {
    const r = ofD(d);
    if (!r.has(.cget)) return null;
    return try r.call(it, .cget, &.{.{ .str = name }});
}

fn dCgetall(d: *chan.Driver, it: *Interp) Error!?Value {
    const r = ofD(d);
    if (!r.has(.cgetall)) return null;
    return try r.call(it, .cgetall, &.{});
}

fn dConfigure(d: *chan.Driver, it: *Interp, name: []const u8, v: Value) Error!bool {
    const r = ofD(d);
    if (!r.has(.configure)) return false;
    _ = try r.call(it, .configure, &.{ .{ .str = name }, v });
    return true;
}

fn fCloseWrite(_: *chan.Filter, _: *Interp, _: i32) void {}

/// The end of the channel: `finalize`. An error of `finalize` stays in
/// `fin_error` for `close`.
fn fDeinit(f: *chan.Filter, it: *Interp) void {
    const r = of(f);
    if (r.finalized) return;
    // The handlers go first, one by one, and each change of the events
    // calls `watch`, as in Tcl.
    if (r.c.wants(.read)) {
        r.c.dropSide(true);
        rewatch(it, r) catch {};
    }
    if (r.c.wants(.write)) {
        r.c.dropSide(false);
        rewatch(it, r) catch {};
    }
    r.finalized = true;
    _ = r.call(it, .finalize, &.{}) catch |e| {
        if (e == error.TclError) it.chans.close_error = .{ .result = it.result, .code = it.err.code };
    };
}

/// `chan create mode cmdprefix`.
pub fn create(it: *Interp, argv: []const Value) Error!Value {
    if (argv.len != 4) return it.wrongArgs("chan create mode cmdprefix");
    var readable = false;
    var writable = false;
    for (try it.list(argv[2])) |w| {
        const m = try it.str(w);
        if (m.len > 0 and std.mem.startsWith(u8, "read", m)) {
            readable = true;
        } else if (m.len > 0 and std.mem.startsWith(u8, "write", m)) {
            writable = true;
        } else return it.failWord("TCL LOOKUP INDEX mode", m, "bad mode \"{s}\": must be read or write", .{m});
    }
    const prefix = try it.alloc().dupe(Value, try it.list(argv[3]));
    const text = try it.str(argv[3]);
    const name = try std.fmt.allocPrint(it.alloc(), "rc{d}", .{chan.State.number(it, .next_rc)});
    it.chans.handles = true;

    var mode: std.ArrayList(Value) = .empty;
    if (readable) try mode.append(it.alloc(), .{ .str = "read" });
    if (writable) try mode.append(it.alloc(), .{ .str = "write" });
    const words = try it.alloc().alloc(Value, prefix.len + 3);
    @memcpy(words[0..prefix.len], prefix);
    words[prefix.len] = .{ .str = "initialize" };
    words[prefix.len + 1] = .{ .str = name };
    words[prefix.len + 2] = try value.wrapList(it.alloc(), mode.items);
    const got = try it.callWords(words);

    var methods: u16 = 0;
    const listed = it.list(got) catch |e| {
        if (e != error.TclError) return e;
        return it.fail("chan handler \"{s} initialize\" returned non-list: {s}", .{ text, try it.str(it.result) });
    };
    // The last bad name is the one of the message, as in Tcl.
    var k_m = listed.len;
    while (k_m > 0) {
        k_m -= 1;
        const m = try it.str(listed[k_m]);
        const k = std.meta.stringToEnum(Method, m) orelse
            return it.failWord("TCL LOOKUP INDEX method", m, "chan handler \"{s} initialize\" returned bad method \"{s}\": must be blocking, cget, cgetall, configure, finalize, initialize, read, seek, watch, or write", .{ text, m });
        methods |= bit(k);
    }
    const need = bit(.initialize) | bit(.finalize) | bit(.watch);
    if (methods & need != need) return it.fail("chan handler \"{s}\" does not support all required methods", .{text});
    if (readable and methods & bit(.read) == 0) return it.fail("chan handler \"{s}\" lacks a \"read\" method", .{text});
    if (writable and methods & bit(.write) == 0) return it.fail("chan handler \"{s}\" lacks a \"write\" method", .{text});
    if (methods & bit(.cget) != 0 and methods & bit(.cgetall) == 0) return it.fail("chan handler \"{s}\" supports \"cget\" but not \"cgetall\"", .{text});
    if (methods & bit(.cgetall) != 0 and methods & bit(.cget) == 0) return it.fail("chan handler \"{s}\" supports \"cgetall\" but not \"cget\"", .{text});

    const a = it.alloc();
    const c = try a.create(Channel);
    c.* = .{ .name = name, .fd = -1, .readable = readable, .writable = writable, .mem = true };
    const r = try a.create(Refl);
    r.* = .{ .owner = it, .c = c, .prefix = prefix, .methods = methods };
    c.drv = &r.drv;
    c.filter = &r.filter;
    try it.chans.table.put(a, name, c);
    try @import("chan.zig").takeStd(it, c);
    return .{ .str = c.name };
}

/// Calls `watch` when the events with a handler change.
pub fn rewatch(it: *Interp, r: *Refl) Error!void {
    const c = r.c;
    const now: u8 = @as(u8, @intFromBool(c.wants(.read))) | @as(u8, @intFromBool(c.wants(.write) or r.wleft > 0)) << 1;
    if (now == r.watching or r.owner == null) return;
    r.watching = now;
    var evs: std.ArrayList(Value) = .empty;
    if (now & 1 != 0) try evs.append(it.alloc(), .{ .str = "read" });
    if (now & 2 != 0) try evs.append(it.alloc(), .{ .str = "write" });
    // Tcl drops the result and the error of `watch`.
    _ = r.call(it, .watch, &.{try value.wrapList(it.alloc(), evs.items)}) catch |e| {
        if (e == error.OutOfMemory) return e;
        it.err.active = false;
        it.result = Value.empty;
    };
}

/// The interpreter `gone` ends: the channel `c`, which another
/// interpreter holds, loses the handler that ran in it.
pub fn ownerGone(c: *Channel, gone: *Interp) void {
    const r = ofDriver(c.drv) orelse return;
    if (r.owner == gone) r.owner = null;
}

/// `chan postevent channel eventspec`.
pub fn postevent(it: *Interp, argv: []const Value) Error!Value {
    if (argv.len != 4) return it.wrongArgs("chan postevent channel eventspec");
    const name = try it.str(argv[2]);
    const c = it.chans.table.get(name) orelse
        return it.failWord("TCL LOOKUP CHANNEL", name, "can not find reflected channel named \"{s}\"", .{name});
    const r = ofDriver(c.drv) orelse
        return it.failWord("TCL LOOKUP CHANNEL", name, "can not find reflected channel named \"{s}\"", .{name});
    const evs = try it.list(argv[3]);
    if (evs.len == 0) return it.fail("bad event list: is empty", .{});
    var mask: u8 = 0;
    for (evs) |w| {
        const e = try it.str(w);
        if (e.len > 0 and std.mem.startsWith(u8, "read", e)) mask |= 1 else if (e.len > 0 and std.mem.startsWith(u8, "write", e)) mask |= 2 else return it.failWord("TCL LOOKUP INDEX event", e, "bad event \"{s}\": must be read or write", .{e});
    }
    if (mask & ~r.watching != 0) return it.fail("tried to post events channel \"{s}\" is not interested in", .{name});
    // The handlers of the events run now, as in Tcl 8.6.
    r.posted |= mask;
    _ = try serve(it, it, r);
    return Value.empty;
}

/// True when a posted event has a handler of `it` to run.
pub fn ready(it: *const Interp, r: *const Refl) bool {
    const c = r.c;
    const h = c.on(it);
    const buffered = h.read != null and c.rpos < c.rbuf.items.len and !c.blocked;
    return (r.posted & 1 != 0 and h.read != null) or (r.posted & 2 != 0 and h.write != null) or buffered;
}

/// Runs the handlers of the posted events.
pub fn serve(cur: *Interp, it: *Interp, r: *Refl) Error!bool {
    const c = r.c;
    const h = c.on(it);
    const buffered = h.read != null and c.rpos < c.rbuf.items.len and !c.blocked;
    const rd = r.posted & 1 != 0 or buffered;
    const wr = r.posted & 2 != 0;
    // An event with no script of `it` waits for the interpreter that has one.
    if (h.read != null or !c.wants(.read)) r.posted &= ~@as(u8, 1);
    if (h.write != null or !c.wants(.write)) r.posted &= ~@as(u8, 2);
    return chan.serve(cur, it, c.name, rd, wr);
}

/// `seek` of a reflected channel: `whence` is 0, 1, or 2. Gives the new
/// place, or null for a handler with no `seek`.
pub fn seek(it: *Interp, r: *Refl, off: i64, whence: usize) Error!?i64 {
    if (!r.has(.seek)) return null;
    const base: []const u8 = switch (whence) {
        0 => "start",
        1 => "current",
        else => "end",
    };
    const got = try it.int(try r.call(it, .seek, &.{ .{ .int = off }, .{ .str = base } }));
    if (got < 0) return it.fail("Tried to seek before origin", .{});
    return got;
}
