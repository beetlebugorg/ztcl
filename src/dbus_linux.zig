//! A connection to a D-Bus bus on Linux (tasks 02 and 03 of
//! docs/dev/linux-tasks/README.md), from the D-Bus specification,
//! sections "Server Addresses", "Authentication Protocol", and "Message
//! Protocol".
//!
//! `connect` reads the address (`unix:path=` or `unix:abstract=`, the
//! first that works of a list with `;`), opens a Unix stream socket,
//! sends a NUL byte and `AUTH EXTERNAL` with the user id in hex, waits
//! for `OK`, sends `BEGIN`, and calls `Hello`. `call` sends one method
//! call and reads messages until the reply with its serial: a signal or
//! another message in between is dropped.
//!
//! A message is the fixed header (the byte order, the type, the flags,
//! the version 1, the length of the body, and the serial), the array of
//! header fields `a(yv)`, padding to 8, and the body. The bus is
//! untrusted: a message is at most `max_message` bytes, each length is
//! checked against the bytes read, and `dbus.unmarshal` checks the body.
//! Only messages in little endian are read: the bus of the host passes
//! the messages of each peer in the byte order of that peer, and a peer
//! on the same host has the same order.
//!
//! Each read and write waits with `poll` until the deadline, so a call
//! never waits longer than its time limit. A write first tries to send,
//! and waits only when the socket is full: a reply after a read that
//! used up the deadline still goes out.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const linux = std.os.linux;
const builtin = @import("builtin");
const dbus = @import("dbus.zig");
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const Interp = interp.Interp;
const Value = value.Value;
const Error = interp.Error;

/// The longest message that the connection reads.
pub const max_message = 64 << 20;

pub const Kind = enum(u8) { call = 1, reply = 2, err = 3, signal = 4, _ };

/// A message that `read` gives. The strings point into `data`.
pub const Message = struct {
    kind: Kind,
    serial: u32,
    reply_serial: u32 = 0,
    path: []const u8 = "",
    interface: []const u8 = "",
    member: []const u8 = "",
    error_name: []const u8 = "",
    sender: []const u8 = "",
    signature: []const u8 = "",
    data: []const u8,
    body: usize,
};

pub const Conn = struct {
    fd: i32,
    serial: u32 = 0,
    deadline: i64,
    /// The bytes read past the end of the last message.
    buf: std.ArrayList(u8) = .empty,
    /// The unique name of the connection, from `Hello`.
    name: []const u8 = "",
    /// The bus passes file descriptors: it gave `AGREE_UNIX_FD`.
    unix_fds: bool = false,

    pub fn close(c: *Conn, a: std.mem.Allocator) void {
        _ = linux.close(c.fd);
        c.buf.deinit(a);
    }
};

fn nowMs() i64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(i64, ts.sec) * 1000 + @divTrunc(ts.nsec, 1_000_000);
}

/// The deadline `ms` from now.
pub fn deadlineIn(ms: u32) i64 {
    return nowMs() + ms;
}

fn wait(c: *Conn, events: i16) !void {
    while (true) {
        const left = c.deadline - nowMs();
        if (left <= 0) return error.Timeout;
        var p = [_]linux.pollfd{.{ .fd = c.fd, .events = events, .revents = 0 }};
        const r = linux.poll(&p, 1, @intCast(@min(left, std.math.maxInt(i32))));
        switch (linux.errno(r)) {
            .SUCCESS => if (r > 0) return,
            .INTR => {},
            else => return error.Io,
        }
    }
}

fn writeAll(c: *Conn, bytes: []const u8) !void {
    var off: usize = 0;
    while (off < bytes.len) {
        const r = linux.sendto(c.fd, bytes[off..].ptr, bytes.len - off, linux.MSG.NOSIGNAL | linux.MSG.DONTWAIT, null, 0);
        switch (linux.errno(r)) {
            .SUCCESS => off += r,
            .INTR => {},
            .AGAIN => try wait(c, linux.POLL.OUT),
            else => return error.Io,
        }
    }
}

/// Sends `bytes` with the descriptors `fds` in one control message of
/// SCM_RIGHTS on the first part, as section "Message Protocol" of the
/// D-Bus specification passes the values of the type `h`.
fn writeFds(c: *Conn, bytes: []const u8, fds: []const i32) !void {
    if (fds.len == 0) return writeAll(c, bytes);
    if (fds.len > max_fds) return error.Io;
    const iovec = extern struct { base: [*]const u8, len: usize };
    const msghdr = extern struct {
        name: ?*anyopaque = null,
        namelen: u32 = 0,
        iov: *const iovec,
        iovlen: usize = 1,
        control: [*]const u8,
        controllen: usize,
        flags: i32 = 0,
    };
    // The header of a control message is its length, its level, and its
    // type: 16 bytes on a 64-bit Linux, 12 on a 32-bit one.
    const head = @sizeOf(usize) + 8;
    var ctl: [head + 4 * max_fds + 8]u8 align(8) = @splat(0);
    const len = head + 4 * fds.len;
    std.mem.writeInt(usize, ctl[0..@sizeOf(usize)], len, builtin.cpu.arch.endian());
    std.mem.writeInt(i32, ctl[@sizeOf(usize)..][0..4], 1, builtin.cpu.arch.endian()); // SOL_SOCKET
    std.mem.writeInt(i32, ctl[@sizeOf(usize) + 4 ..][0..4], 1, builtin.cpu.arch.endian()); // SCM_RIGHTS
    for (fds, 0..) |fd, k| std.mem.writeInt(i32, ctl[head + 4 * k ..][0..4], fd, builtin.cpu.arch.endian());
    while (true) {
        const v: iovec = .{ .base = bytes.ptr, .len = bytes.len };
        const m: msghdr = .{ .iov = &v, .control = &ctl, .controllen = std.mem.alignForward(usize, len, @sizeOf(usize)) };
        const r = linux.syscall3(.sendmsg, @bitCast(@as(isize, c.fd)), @intFromPtr(&m), linux.MSG.NOSIGNAL | linux.MSG.DONTWAIT);
        switch (linux.errno(r)) {
            .SUCCESS => return writeAll(c, bytes[r..]),
            .INTR => {},
            .AGAIN => try wait(c, linux.POLL.OUT),
            else => return error.Io,
        }
    }
}

/// The most descriptors of one message.
pub const max_fds = 4;

/// Reads more bytes into `c.buf`. The end of the stream is an error.
fn fill(c: *Conn, a: std.mem.Allocator) !void {
    try wait(c, linux.POLL.IN);
    var tmp: [4096]u8 = undefined;
    const r = linux.recvfrom(c.fd, &tmp, tmp.len, linux.MSG.DONTWAIT, null, null);
    switch (linux.errno(r)) {
        .SUCCESS => {
            if (r == 0) return error.Closed;
            try c.buf.appendSlice(a, tmp[0..r]);
        },
        .INTR, .AGAIN => {},
        else => return error.Io,
    }
}

/// Reads one line of the authentication, with no "\r\n".
fn readLine(c: *Conn, a: std.mem.Allocator, out: []u8) ![]const u8 {
    while (true) {
        if (std.mem.indexOf(u8, c.buf.items, "\r\n")) |i| {
            if (i > out.len) return error.BadAuth;
            @memcpy(out[0..i], c.buf.items[0..i]);
            c.buf.replaceRangeAssumeCapacity(0, i + 2, &.{});
            return out[0..i];
        }
        if (c.buf.items.len > 512) return error.BadAuth;
        try fill(c, a);
    }
}

/// The value of `key=` in one address, with its escapes `%XX` undone.
fn addrValue(buf: []u8, addr: []const u8, key: []const u8) ?[]const u8 {
    const colon = std.mem.indexOfScalar(u8, addr, ':') orelse return null;
    var it = std.mem.splitScalar(u8, addr[colon + 1 ..], ',');
    while (it.next()) |kv| {
        const eq = std.mem.indexOfScalar(u8, kv, '=') orelse continue;
        if (!std.mem.eql(u8, kv[0..eq], key)) continue;
        const v = kv[eq + 1 ..];
        var n: usize = 0;
        var i: usize = 0;
        while (i < v.len) : (n += 1) {
            if (n >= buf.len) return null;
            if (v[i] == '%') {
                if (i + 3 > v.len) return null;
                buf[n] = std.fmt.parseInt(u8, v[i + 1 .. i + 3], 16) catch return null;
                i += 3;
            } else {
                buf[n] = v[i];
                i += 1;
            }
        }
        return buf[0..n];
    }
    return null;
}

/// Opens the socket of the first address of `list` that works.
fn open(list: []const u8) !i32 {
    var it = std.mem.splitScalar(u8, list, ';');
    while (it.next()) |addr| {
        if (!std.mem.startsWith(u8, addr, "unix:")) continue;
        var sa: linux.sockaddr.un = .{ .path = undefined };
        @memset(&sa.path, 0);
        var buf: [sa.path.len]u8 = undefined;
        var len: usize = 0;
        if (addrValue(&buf, addr, "path")) |p| {
            if (p.len >= sa.path.len) continue;
            @memcpy(sa.path[0..p.len], p);
            len = p.len + 1;
        } else if (addrValue(&buf, addr, "abstract")) |p| {
            // An abstract name: a NUL byte, then the name, with no NUL
            // at its end.
            if (p.len + 1 > sa.path.len) continue;
            @memcpy(sa.path[1..][0..p.len], p);
            len = p.len + 1;
        } else continue;
        const s = linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
        if (linux.errno(s) != .SUCCESS) return error.Io;
        const fd: i32 = @intCast(s);
        const alen: linux.socklen_t = @intCast(@offsetOf(linux.sockaddr.un, "path") + len);
        if (linux.errno(linux.connect(fd, @ptrCast(&sa), alen)) == .SUCCESS) return fd;
        _ = linux.close(fd);
    }
    return error.NoBus;
}

/// The address of the session bus from the environment `env` of the
/// host: `DBUS_SESSION_BUS_ADDRESS`, then `$XDG_RUNTIME_DIR/bus`.
pub fn sessionAddress(a: std.mem.Allocator, env: []const [:0]const u8) !?[]const u8 {
    var runtime: ?[]const u8 = null;
    for (env) |e| {
        if (std.mem.startsWith(u8, e, "DBUS_SESSION_BUS_ADDRESS=")) return e["DBUS_SESSION_BUS_ADDRESS=".len..];
        if (std.mem.startsWith(u8, e, "XDG_RUNTIME_DIR=")) runtime = e["XDG_RUNTIME_DIR=".len..];
    }
    const r = runtime orelse return null;
    if (r.len == 0) return null;
    return try std.fmt.allocPrint(a, "unix:path={s}/bus", .{r});
}

pub const system_address = "unix:path=/run/dbus/system_bus_socket";

/// Opens the bus of `address`, authenticates, and calls `Hello`.
pub fn connect(it: *Interp, address: []const u8, deadline: i64) Error!Conn {
    const a = it.alloc();
    const fd = open(address) catch return it.failCode("DBUS NOBUS", "cannot reach the D-Bus bus at \"{s}\"", .{address});
    var c: Conn = .{ .fd = fd, .deadline = deadline };
    errdefer c.close(a);
    auth(&c, a) catch |e| return ioError(it, e, "the D-Bus authentication");
    const hello = try call(it, &c, .{
        .dest = "org.freedesktop.DBus",
        .path = "/org/freedesktop/DBus",
        .interface = "org.freedesktop.DBus",
        .member = "Hello",
    }, &.{});
    if (hello.kind == .err) return replyError(it, &hello);
    c.name = firstString(&hello) orelse "";
    return c;
}

fn auth(c: *Conn, a: std.mem.Allocator) !void {
    var uid: [16]u8 = undefined;
    const id = std.fmt.bufPrint(&uid, "{d}", .{linux.getuid()}) catch unreachable;
    var w: std.ArrayList(u8) = .empty;
    defer w.deinit(a);
    try w.appendSlice(a, "\x00AUTH EXTERNAL ");
    for (id) |ch| try w.print(a, "{x:0>2}", .{ch});
    try w.appendSlice(a, "\r\n");
    try writeAll(c, w.items);
    var reply: [256]u8 = undefined;
    const ok = try readLine(c, a, &reply);
    if (!std.mem.startsWith(u8, ok, "OK ")) return error.BadAuth;
    // A bus that does not pass descriptors answers ERROR.
    try writeAll(c, "NEGOTIATE_UNIX_FD\r\n");
    c.unix_fds = std.mem.eql(u8, try readLine(c, a, &reply), "AGREE_UNIX_FD");
    try writeAll(c, "BEGIN\r\n");
}

fn ioError(it: *Interp, e: anyerror, what: []const u8) Error {
    return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.Timeout => it.failCode("DBUS TIMEOUT", "{s} took longer than its time limit", .{what}),
        error.BadAuth => it.failCode("DBUS AUTH", "the D-Bus bus refused the authentication", .{}),
        error.Closed => it.failCode("DBUS CLOSED", "the D-Bus bus closed the connection", .{}),
        error.TooLong => it.failCode("DBUS MESSAGE", "a D-Bus message is longer than {d} bytes", .{max_message}),
        error.BadMessage, error.Truncated => it.failCode("DBUS MESSAGE", "bad D-Bus message from the bus", .{}),
        else => it.failCode("DBUS IO", "{s} failed: {s}", .{ what, @errorName(e) }),
    };
}

pub const Call = struct {
    dest: []const u8,
    path: []const u8,
    interface: []const u8,
    member: []const u8,
    signature: []const u8 = "",
    /// The descriptors of the values of the type `h`, as in `Out`.
    fds: []const i32 = &.{},
};

/// A message to send: a method call, a reply, an error reply, or a
/// signal. A field with an empty value is left out.
pub const Out = struct {
    kind: Kind = .call,
    dest: []const u8 = "",
    path: []const u8 = "",
    interface: []const u8 = "",
    member: []const u8 = "",
    error_name: []const u8 = "",
    reply_serial: u32 = 0,
    signature: []const u8 = "",
    /// The descriptors of the values of the type `h`: the value `k` of
    /// the body is the index of `fds[k]`.
    fds: []const i32 = &.{},
};

fn field(w: *dbus.Writer, code: u8, sig: u8, s: []const u8) !void {
    try w.pad(8);
    try w.buf.append(w.a, code);
    try w.string(&.{sig}, true);
    if (sig == 'g') try w.string(s, true) else try w.string(s, false);
}

/// Sends a message with the values `args` of `m.signature`, and gives
/// its serial number.
pub fn send(it: *Interp, c: *Conn, m: Out, args: []const Value) Error!u32 {
    const a = it.alloc();
    var body: dbus.Writer = .{ .a = a };
    var sig = m.signature;
    var k: usize = 0;
    while (sig.len > 0) : (k += 1) {
        const end = dbus.typeEnd(sig) orelse return it.fail("bad D-Bus signature \"{s}\"", .{m.signature});
        if (k >= args.len) return it.fail("the D-Bus signature \"{s}\" needs more values", .{m.signature});
        try dbus.marshal(it, &body, sig[0..end], args[k]);
        sig = sig[end..];
    }
    if (k != args.len) return it.fail("the D-Bus signature \"{s}\" has too many values", .{m.signature});
    if (m.signature.len > dbus.max_signature) return it.fail("a D-Bus signature is at most 255 bytes", .{});
    c.serial +%= 1;
    if (c.serial == 0) c.serial = 1;
    var w: dbus.Writer = .{ .a = a };
    // A reply or a signal asks for no reply (flag 1).
    const flags: u8 = if (m.kind == .call) 0 else 1;
    try w.buf.appendSlice(a, &.{ 'l', @backingInt(m.kind), flags, 1 });
    try w.int(u32, @intCast(body.buf.items.len));
    try w.int(u32, c.serial);
    const at = w.buf.items.len;
    try w.int(u32, 0);
    const start = w.buf.items.len;
    if (m.path.len > 0) try field(&w, 1, 'o', m.path);
    if (m.interface.len > 0) try field(&w, 2, 's', m.interface);
    if (m.member.len > 0) try field(&w, 3, 's', m.member);
    if (m.error_name.len > 0) try field(&w, 4, 's', m.error_name);
    if (m.reply_serial != 0) {
        try w.pad(8);
        try w.buf.append(a, 5);
        try w.string("u", true);
        try w.int(u32, m.reply_serial);
    }
    if (m.dest.len > 0) try field(&w, 6, 's', m.dest);
    if (m.signature.len > 0) try field(&w, 8, 'g', m.signature);
    if (m.fds.len > 0) {
        if (!c.unix_fds) return it.failCode("DBUS NOFDS", "the D-Bus bus does not pass file descriptors", .{});
        if (m.fds.len > max_fds) return it.fail("a D-Bus message has at most {d} file descriptors", .{max_fds});
        try w.pad(8);
        try w.buf.append(a, 9);
        try w.string("u", true);
        try w.int(u32, @intCast(m.fds.len));
    }
    std.mem.writeInt(u32, w.buf.items[at..][0..4], @intCast(w.buf.items.len - start), .little);
    try w.pad(8);
    try w.buf.appendSlice(a, body.buf.items);
    writeFds(c, w.buf.items, m.fds) catch |e| return ioError(it, e, "the D-Bus message");
    return c.serial;
}

/// Sends a method call with the values `args` of `m.signature` and
/// gives its reply or its error reply.
pub fn call(it: *Interp, c: *Conn, m: Call, args: []const Value) Error!Message {
    const serial = try send(it, c, .{ .dest = m.dest, .path = m.path, .interface = m.interface, .member = m.member, .signature = m.signature, .fds = m.fds }, args);
    while (true) {
        const msg = read(c, it.alloc()) catch |e| return ioError(it, e, "the D-Bus call");
        if ((msg.kind == .reply or msg.kind == .err) and msg.reply_serial == serial) return msg;
    }
}

/// Waits for the signal `interface.member` of the object `path`, up to
/// the deadline of the connection. Other messages are dropped.
pub fn waitSignal(it: *Interp, c: *Conn, path: []const u8, interface: []const u8, member: []const u8) Error!Message {
    while (true) {
        const msg = read(c, it.alloc()) catch |e| return ioError(it, e, "the wait for a D-Bus signal");
        if (msg.kind == .signal and std.mem.eql(u8, msg.path, path) and
            std.mem.eql(u8, msg.interface, interface) and std.mem.eql(u8, msg.member, member)) return msg;
    }
}

/// True for an error reply that says the destination is not on the bus:
/// no owner of the name, or a start of its service that failed.
pub fn noService(m: *const Message) bool {
    const e = m.error_name;
    return std.mem.eql(u8, e, "org.freedesktop.DBus.Error.ServiceUnknown") or
        std.mem.eql(u8, e, "org.freedesktop.DBus.Error.NameHasNoOwner") or
        std.mem.startsWith(u8, e, "org.freedesktop.DBus.Error.Spawn.");
}

/// The first string of the body of `m`, or null.
pub fn firstString(m: *const Message) ?[]const u8 {
    if (m.signature.len == 0 or (m.signature[0] != 's' and m.signature[0] != 'o')) return null;
    var r: dbus.Reader = .{ .data = m.data, .pos = m.body };
    return r.string(false) catch null;
}

/// Reads the next message of the connection.
pub fn read(c: *Conn, a: std.mem.Allocator) !Message {
    while (c.buf.items.len < 16) try fill(c, a);
    const h = c.buf.items[0..16];
    if (h[0] != 'l' or h[3] != 1) return error.BadMessage;
    const body_len = std.mem.readInt(u32, h[4..8], .little);
    const fields_len = std.mem.readInt(u32, h[12..16], .little);
    if (body_len > max_message or fields_len > max_message) return error.TooLong;
    const total = std.mem.alignForward(usize, 16 + @as(usize, fields_len), 8) + body_len;
    if (total > max_message) return error.TooLong;
    while (c.buf.items.len < total) try fill(c, a);
    const data = try a.dupe(u8, c.buf.items[0..total]);
    errdefer a.free(data);
    c.buf.replaceRangeAssumeCapacity(0, total, &.{});
    var m: Message = .{
        .kind = @fromBackingInt(@intCast(data[1])),
        .serial = std.mem.readInt(u32, data[8..12], .little),
        .data = data,
        .body = total - body_len,
    };
    var r: dbus.Reader = .{ .data = data[0 .. 16 + fields_len], .pos = 16 };
    while (r.pos < r.data.len) {
        try r.pad(8);
        const code = (try r.bytes(1))[0];
        const sig = try r.string(true);
        if (sig.len != 1) {
            // A field of another type: skip it with its signature.
            if ((dbus.typeEnd(sig) orelse 0) != sig.len) return error.BadMessage;
            try dbus.skip(&r, sig);
            continue;
        }
        switch (sig[0]) {
            's', 'o' => {
                const s = try r.string(false);
                switch (code) {
                    1 => m.path = s,
                    2 => m.interface = s,
                    3 => m.member = s,
                    4 => m.error_name = s,
                    7 => m.sender = s,
                    else => {},
                }
            },
            'g' => {
                const s = try r.string(true);
                if (code == 8) m.signature = s;
            },
            'u' => {
                const n = try r.int(u32);
                if (code == 5) m.reply_serial = n;
            },
            else => try dbus.skip(&r, sig),
        }
    }
    return m;
}

/// The values of the body of `m` as a Tcl list.
pub fn bodyList(it: *Interp, m: *const Message) Error!Value {
    const a = it.alloc();
    // Offsets of the body count from the start of the message, and the
    // body starts at a multiple of 8.
    var r: dbus.Reader = .{ .data = m.data, .pos = m.body };
    var items: std.ArrayList(Value) = .empty;
    var sig = m.signature;
    while (sig.len > 0) {
        const end = dbus.typeEnd(sig) orelse return it.failCode("DBUS MESSAGE", "bad D-Bus signature \"{s}\" from the bus", .{m.signature});
        try items.append(a, try dbus.unmarshal(it, &r, sig[0..end]));
        sig = sig[end..];
    }
    return value.wrapList(a, items.items);
}

/// The error of an error reply: the name in the error code, and the
/// first string of the body as the message.
pub fn replyError(it: *Interp, m: *const Message) Error {
    var text: []const u8 = m.error_name;
    if (m.signature.len > 0 and m.signature[0] == 's') {
        var r: dbus.Reader = .{ .data = m.data, .pos = m.body };
        if (r.string(false)) |s| text = s else |_| {}
    }
    const code = try std.fmt.allocPrint(it.alloc(), "DBUS {s}", .{m.error_name});
    return it.failCode(code, "{s}", .{text});
}
