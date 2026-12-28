//! The module `ztcl::tls`: `ztcl::tls socket`, a TLS 1.3 client
//! channel on a TCP connection of `socket`.
//!
//! The command opens the TCP connection with the code of the `socket`
//! command, so the network policy of the embedder applies to it. Then it
//! runs the handshake of `client.zig` on the descriptor, and puts a
//! `chan.Filter` on the channel. The filter reads whole records into
//! `raw`, opens them with the client, and gives the plaintext to the
//! read buffer of the channel. A write of the channel goes out in
//! sealed records. `close` sends close_notify.
//!
//! The channel blocks by default. With `-blocking 0` a read gives the
//! plaintext of the whole records that came, and keeps a partial record
//! in `raw` until the rest comes; with no plaintext it reports EAGAIN to
//! the channel (`chan.Filter.again`). `buffered` tells the event loop of
//! plaintext or a whole record that the filter holds, so `fileevent
//! readable` runs for it, and a write leaves what the descriptor does not
//! take in the buffer of the channel, for the event loop. The handshake of `socket` and `import` runs
//! before the command returns. The trust anchors are the store of the system
//! (`roots.zig`), which loads once for each process, or the PEM text of
//! `-cadata`. The dates of the certificates are checked against the
//! clock of the host.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("../interp/interp.zig");
const value = @import("../value.zig");
const mods = @import("../modules.zig");
const chan = @import("../chan.zig");
const chanwait = @import("../chanwait.zig");
const sock = @import("../sock.zig");
const sys = @import("../sys.zig");
const event = @import("../event.zig");
const client = @import("client.zig");
const record = @import("record.zig");
const roots = @import("roots.zig");
const x509 = @import("x509.zig");
const Interp = interp.Interp;
const Value = value.Value;
const Error = interp.Error;
const Cmd = interp.Cmd;

const modules_list = [_]mods.Module{.{
    .name = "ztcl::tls",
    .version = "0.1",
    .needs = @backingInt(interp.Capability.socket) | @backingInt(interp.Capability.channels),
    .install = install,
    .script =
    \\namespace eval ::ztcl::tls {
    \\    namespace export socket import status
    \\    namespace ensemble create
    \\}
    ,
}};

pub const modules: []const mods.Module = &modules_list;

fn install(it: *Interp) Error!void {
    try it.register("ztcl::tls::socket", cmdSocket);
    try it.register("ztcl::tls::import", cmdImport);
    try it.register("ztcl::tls::status", cmdStatus);
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn io() std.Io {
    return @import("../procio.zig").io();
}

/// The store of the system, loaded at the first use.
var system_lock: std.atomic.Mutex = .unlocked;
var system: ?roots.Roots = null;

fn systemRoots() []const x509.Cert {
    while (!system_lock.tryLock()) {}
    defer system_lock.unlock();
    if (system == null) {
        system = roots.Roots.init(std.heap.page_allocator);
        _ = system.?.addSystem(io()) catch 0;
    }
    return system.?.slice();
}

/// The state of one TLS channel. It is in no heap of an interpreter, as
/// the channel can go to another heap, and it has pointers to itself.
const Tls = struct {
    filter: chan.Filter = .{ .read = read, .write = write, .closeWrite = closeWrite, .deinit = deinit, .closeRead = closeRead, .buffered = buffered },
    c: client.Client,
    /// The bytes from the peer that are not a whole record yet.
    raw: [record.max_record]u8 = undefined,
    raw_len: usize = 0,
    /// Plaintext that did not fit in the read buffer of the channel.
    pending: []const u8 = "",
    out: [2 * record.max_record]u8 = undefined,
    /// The records that the descriptor does not have yet, from `hold_at`
    /// to `hold_len`. `sealed` counts the bytes of the channel in them.
    hold: [2 * record.max_record]u8 = undefined,
    hold_at: usize = 0,
    hold_len: usize = 0,
    sealed: usize = 0,
    /// The memory of the options: the host and the roots of `-cadata`.
    arena: std.heap.ArenaAllocator,
    alpn: [8][]const u8 = undefined,
    eof: bool = false,
    /// The end of the connect and the handshake in ms of the awake
    /// clock, with `-timeout`, and the length of the limit for the
    /// error. Null after the handshake: a read or a write waits with no
    /// limit.
    deadline: ?i64 = null,
    timeout_ms: i64 = 0,
    /// The step of the text of that error.
    what: []const u8 = "TLS handshake",
    /// The time is that of `Interp.wait_limit`, and not of `-timeout`.
    host_time: bool = false,
    /// The bytes on their way end the output or answer a bad record: the
    /// wait takes no cancel, as its error goes nowhere.
    quiet: bool = false,

    fn of(f: *chan.Filter) *Tls {
        return @alignCast(@fieldParentPtr("filter", f));
    }

    fn ioError(it: *Interp, what: []const u8, f: sys.Fail) Error {
        return it.failCode(try std.fmt.allocPrint(it.alloc(), "POSIX {s} {{{s}}}", .{ f.name, f.text }), "{s}{s}", .{ what, f.text });
    }

    fn nowMs() i64 {
        return @intCast(@divFloor(std.Io.Clock.awake.now(io()).toNanoseconds(), std.time.ns_per_ms));
    }

    /// Waits until `fd` can be read, or written with `out`. In the
    /// handshake with `-timeout`, the descriptor blocks, so the wait
    /// runs before each read and each write, and the time that ends
    /// with no ready descriptor gives the error `ZTCL TLS TIMEOUT`. Under
    /// `Interp.wait_limit` each wait has an end, and a cancel ends it too.
    /// With a time limit of `it`, the wait ends with it as well.
    fn waitFd(t: *Tls, it: *Interp, fd: i32, out: bool) Error!void {
        if (t.filter.ch) |c| if (!t.quiet and chanwait.timed(it)) {
            var w = [_]sys.Want{.{ .fd = fd, .read = !out, .write = out }};
            return if (!try chanwait.waitUntil(it, c, &w, t.deadline)) t.timedOut(it);
        };
        const limited = event.waitLimit(it) > 0;
        const d = t.deadline orelse return event.waitOn(it, fd, out);
        while (true) {
            const left = d - nowMs();
            if (left <= 0) return t.timedOut(it);
            if (limited and !t.quiet) try event.waitCancel(it);
            const part = @min(left, @as(i64, if (limited) 50 else std.math.maxInt(i32)));
            if (event.waitQuiet(it, fd, out, part * 1000)) return;
        }
    }

    fn timedOut(t: *const Tls, it: *Interp) Error {
        if (t.host_time) return event.waitOver(it);
        return it.failCode("ZTCL TLS TIMEOUT", "{s} timed out after {d} ms", .{ t.what, t.timeout_ms });
    }

    /// True when a wait must come before each call of the system: the
    /// descriptor blocks, and the wait has an end.
    fn mustWait(t: *const Tls, it: *Interp) bool {
        return t.deadline != null or (t.filter.blocking and (event.waitLimit(it) > 0 or t.filter.ch != null and chanwait.timed(it)));
    }

    /// The most bytes of one write. After a wait, the system takes so many
    /// with no wait of its own.
    fn some(t: *const Tls, it: *Interp, bytes: []const u8) []const u8 {
        return if (t.mustWait(it)) bytes[0..@min(bytes.len, chanwait.room_size)] else bytes;
    }

    fn sendAll(t: *Tls, it: *Interp, fd: i32, bytes: []const u8) Error!void {
        var at: usize = 0;
        while (at < bytes.len) {
            if (t.mustWait(it)) try t.waitFd(it, fd, true);
            switch (sys.write(fd, t.some(it, bytes[at..]))) {
                .n => |n| at += n,
                .again => try t.waitFd(it, fd, true),
                .err => |f| return ioError(it, "error writing TLS channel: ", f),
            }
        }
    }

    /// Sends the records of `hold`. Gives false when `wait` is false and
    /// the descriptor has no room for the rest.
    fn push(t: *Tls, it: *Interp, fd: i32, wait: bool) Error!bool {
        while (t.hold_at < t.hold_len) {
            // The rest of a record stays in `hold`, so the stream is whole
            // when the script writes again. Its text is gone with the error.
            if (t.mustWait(it)) t.waitFd(it, fd, true) catch |e| {
                t.sealed = 0;
                return e;
            };
            switch (sys.write(fd, t.some(it, t.hold[t.hold_at..t.hold_len]))) {
                .n => |n| t.hold_at += n,
                .again => {
                    if (!wait) return false;
                    t.waitFd(it, fd, true) catch |e| {
                        t.sealed = 0;
                        return e;
                    };
                },
                .err => |f| {
                    t.hold_at = 0;
                    t.hold_len = 0;
                    t.sealed = 0;
                    return ioError(it, "error writing TLS channel: ", f);
                },
            }
        }
        t.hold_at = 0;
        t.hold_len = 0;
        return true;
    }

    /// Sends `bytes`, the answer to a record or the end of the output. A
    /// record in `hold` that is on its way goes first. The answers are an
    /// alert, so they have room in `hold`.
    fn answer(t: *Tls, it: *Interp, fd: i32, bytes: []const u8) Error!void {
        if (bytes.len == 0) return;
        if (t.hold_len == 0) return t.sendAll(it, fd, bytes);
        if (bytes.len > t.hold.len - t.hold_len) return;
        @memcpy(t.hold[t.hold_len..][0..bytes.len], bytes);
        t.hold_len += bytes.len;
        _ = try t.push(it, fd, t.filter.blocking);
    }

    /// The error of a failed TLS step. The error code is `ZTCL TLS
    /// CERTIFICATE reason`, `ZTCL TLS ALERT name` for an alert of the
    /// server, `ZTCL TLS EOF` for the end of the stream in the
    /// handshake, or `ZTCL TLS ERROR alert` for an error of the client,
    /// with the alert that it sent or `none`.
    fn tlsError(t: *Tls, it: *Interp, e: anyerror) Error {
        const a = it.alloc();
        if (t.c.chain_error) |ce| {
            const why = switch (ce) {
                error.UnknownIssuer => "no trust anchor signs the chain",
                error.Expired => "a certificate of the chain is expired or not valid yet",
                error.HostName => "the certificate is not for the host name",
                error.BadUsage => "the certificate is not for a TLS server",
                else => "the chain does not pass the checks",
            };
            return it.failCode(try std.fmt.allocPrint(a, "ZTCL TLS CERTIFICATE {t}", .{ce}), "TLS handshake failed: {s} ({t})", .{ why, ce });
        }
        if (t.c.got_alert) |code| {
            const name = if (std.enums.fromInt(record.Alert, code)) |al| @tagName(al) else "unknown";
            return it.failCode(try std.fmt.allocPrint(a, "ZTCL TLS ALERT {s}", .{name}), "TLS error: the server sent the alert {s} ({d})", .{ name, code });
        }
        if (e == error.EndOfStream) return it.failCode("ZTCL TLS EOF", "TLS error: the server closed the connection in the handshake", .{});
        const alert = if (t.c.sent_alert) |al| @tagName(al) else "none";
        return it.failCode(try std.fmt.allocPrint(a, "ZTCL TLS ERROR {s}", .{alert}), "TLS error: {t} (alert {s})", .{ e, alert });
    }

    /// What `fillRecord` got.
    const Fill = enum { record, eof, again };

    /// True when `raw` holds one whole record.
    fn wholeRecord(t: *const Tls) bool {
        if (t.raw_len < record.header_len) return false;
        return t.raw_len >= record.header_len + std.mem.readInt(u16, t.raw[3..5], .big);
    }

    /// Reads to one whole record in `raw`. Gives false at the end of
    /// the TCP stream.
    fn fillRecord(t: *Tls, it: *Interp, fd: i32) Error!bool {
        return switch (try t.fill(it, fd, true)) {
            .record => true,
            .eof => false,
            .again => unreachable,
        };
    }

    /// Reads to one whole record in `raw`: `again` when `wait` is false
    /// and the descriptor has no more bytes now.
    fn fill(t: *Tls, it: *Interp, fd: i32, wait: bool) Error!Fill {
        while (true) {
            if (t.raw_len >= record.header_len) {
                const len = std.mem.readInt(u16, t.raw[3..5], .big);
                // RFC 8446 section 5: a record of an unknown content
                // type gets `unexpected_message`, and a record longer
                // than 2^14 + 256 bytes gets `record_overflow`. The type
                // is checked first, so data that is no TLS, such as an
                // HTTP reply, gets `unexpected_message`.
                const ct = t.raw[0];
                const bad: ?record.Alert = if (ct < 20 or ct > 23) .unexpected_message else if (len > record.max_ciphertext) .record_overflow else null;
                if (bad) |al| {
                    var w: std.Io.Writer = .fixed(&t.out);
                    t.c.reject(&w, al) catch {};
                    t.last(it, fd, w.buffered());
                    return t.tlsError(it, if (al == .unexpected_message) error.UnexpectedMessage else error.RecordOverflow);
                }
                if (t.raw_len >= record.header_len + len) return .record;
            }
            if (wait and t.mustWait(it)) try t.waitFd(it, fd, false);
            switch (sys.read(fd, t.raw[t.raw_len..])) {
                .n => |n| {
                    if (n == 0) return .eof;
                    t.raw_len += n;
                },
                .again => {
                    if (!wait) return .again;
                    try t.waitFd(it, fd, false);
                },
                .err => |f| {
                    if (eql(f.name, "ECONNRESET")) return .eof;
                    return ioError(it, "error reading TLS channel: ", f);
                },
            }
        }
    }

    /// Handles the record at the start of `raw`, sends the answer, and
    /// drops the record.
    fn step(t: *Tls, it: *Interp, fd: i32) Error!client.Event {
        const len = record.header_len + std.mem.readInt(u16, t.raw[3..5], .big);
        var w: std.Io.Writer = .fixed(&t.out);
        const ev = t.c.handleRecord(&w, t.raw[0..len]);
        try t.answer(it, fd, w.buffered());
        const got = ev catch |e| return t.tlsError(it, e);
        // The data of the event is in the client, so the record bytes
        // can move.
        std.mem.copyForwards(u8, t.raw[0 .. t.raw_len - len], t.raw[len..t.raw_len]);
        t.raw_len -= len;
        return got;
    }

    /// Starts the time of `-timeout`, or that of `Interp.wait_limit` when
    /// it is less. 0 is no limit.
    fn limit(t: *Tls, it: *const Interp, timeout_ms: i64) void {
        const host = @divFloor(event.waitLimit(it) + 999, 1000);
        t.host_time = host > 0 and (timeout_ms <= 0 or host < timeout_ms);
        const ms = if (t.host_time) host else timeout_ms;
        if (ms <= 0) return;
        t.timeout_ms = ms;
        t.deadline = nowMs() +| ms;
    }

    /// Sends the last bytes of a connection, with no error. A peer that
    /// reads nothing holds them for a second at most when there is a limit.
    fn last(t: *Tls, it: *Interp, fd: i32, bytes: []const u8) void {
        const was = t.deadline;
        t.quiet = true;
        // Also with `-blocking 0`: a wait with no deadline can take a cancel,
        // which the caller would lose here.
        if (was == null and (event.waitLimit(it) > 0 or chanwait.timed(it))) t.limit(it, chanwait.closeMs(it));
        defer {
            t.quiet = false;
            t.deadline = was;
        }
        t.answer(it, fd, bytes) catch {};
    }

    /// The connection of `socket` with `-timeout`: a connect in the
    /// background, and a wait for the name lookup and for each address of
    /// the host until the time ends (ztcl#2646).
    fn connect(t: *Tls, it: *Interp, host: Value, port: Value) Error!*chan.Channel {
        const tcp = [_]Value{ .{ .str = "socket" }, .{ .str = "-async" }, host, port };
        const c = chan.lookup(it, try it.str(try sock.cmdSocket(it, &tcp, null))).?;
        errdefer if (chan.peek(it, c.name) == c) chan.closeChan(it, c) catch {};
        t.what = "couldn't open socket: the connection";
        defer t.what = "TLS handshake";
        while (c.connecting) {
            // The descriptor of a lookup is a pipe, which gets readable.
            t.filter.ch = c;
            try t.waitFd(it, c.fd, c.dns_job == null);
            chanwait.progress(it, c);
        }
        if (c.fail) |f| return sock.sysError(it, f, "couldn't open socket: ");
        // The second check, as `socket` does it with no `-async`.
        if (!sock.checkPeer(it, c)) return sock.denied(it, "host", try it.str(host));
        return c;
    }

    fn handshake(t: *Tls, it: *Interp, c: *chan.Channel) Error!void {
        const fd = c.fd;
        t.filter.ch = c;
        defer t.deadline = null;
        var w: std.Io.Writer = .fixed(&t.out);
        t.c.hello(&w) catch |e| return t.tlsError(it, e);
        try t.sendAll(it, fd, w.buffered());
        while (true) {
            if (!try t.fillRecord(it, fd)) return t.tlsError(it, error.EndOfStream);
            switch (try t.step(it, fd)) {
                .handshake_done => return,
                .closed => return t.tlsError(it, error.EndOfStream),
                .data => |d| t.pending = d,
                .none => {},
            }
        }
    }

    fn read(f: *chan.Filter, it: *Interp, fd: i32, buf: []u8) Error!usize {
        const t = of(f);
        while (t.pending.len == 0) {
            if (t.eof) return 0;
            switch (try t.fill(it, fd, f.blocking)) {
                .record => {},
                // A TCP end with no close_notify reads as the end too,
                // as many servers close with no alert.
                .eof => {
                    t.eof = true;
                    return 0;
                },
                .again => {
                    f.again = true;
                    return 0;
                },
            }
            switch (try t.step(it, fd)) {
                .data => |d| t.pending = d,
                .closed => t.eof = true,
                else => {},
            }
            // A server can send records with no data with no end. A channel
            // that does not block goes back to the event loop after each
            // one, so the timers of the script run.
            if (t.pending.len == 0 and !t.eof and !f.blocking) {
                f.again = true;
                return 0;
            }
        }
        const n = @min(buf.len, t.pending.len);
        @memcpy(buf[0..n], t.pending[0..n]);
        t.pending = t.pending[n..];
        return n;
    }

    /// Plaintext, or a whole record, that a read takes with no new
    /// bytes from the descriptor.
    fn buffered(f: *const chan.Filter) bool {
        const t: *const Tls = @alignCast(@fieldParentPtr("filter", f));
        return t.pending.len > 0 or t.wholeRecord();
    }

    /// With `-blocking 0`, the bytes of a record count as written when the
    /// descriptor has the whole record. So the channel keeps them, and its
    /// next write starts with the same bytes, which `sealed` skips.
    fn write(f: *chan.Filter, it: *Interp, fd: i32, data: []const u8) Error!void {
        const t = of(f);
        var rest = data;
        while (true) {
            f.left = rest.len;
            if (!try t.push(it, fd, f.blocking)) return;
            rest = rest[@min(t.sealed, rest.len)..];
            f.left = rest.len;
            t.sealed = 0;
            if (rest.len == 0) return;
            const n = @min(rest.len, record.max_plaintext);
            var w: std.Io.Writer = .fixed(&t.hold);
            t.c.write(&w, rest[0..n]) catch |e| return t.tlsError(it, e);
            t.hold_len = w.buffered().len;
            t.sealed = n;
        }
    }

    fn closeWrite(f: *chan.Filter, it: *Interp, fd: i32) void {
        const t = of(f);
        var w: std.Io.Writer = .fixed(&t.out);
        t.c.close(&w) catch return;
        // A peer that reads nothing holds the close for a second at most.
        if (!f.blocking or chanwait.timed(it)) t.limit(it, chanwait.closeMs(it));
        defer t.deadline = null;
        t.last(it, fd, w.buffered());
    }

    /// Takes the records that came and that no `read` asked for, such as
    /// the session tickets of a TLS 1.3 server. The system answers the
    /// close of a socket with unread input with a reset, and a reset
    /// throws away the output that the peer has not read yet: a client
    /// that only writes and closes lost most of a large upload that way.
    /// It reads what is there and waits for nothing.
    fn closeRead(_: *chan.Filter, _: *Interp, fd: i32) void {
        sys.setBlocking(fd, false);
        var buf: [4096]u8 = undefined;
        // At most 1 MiB: a peer that sends without end holds no close.
        for (0..256) |_| switch (sys.read(fd, &buf)) {
            .n => |n| if (n == 0) return,
            .again, .err => return,
        };
    }

    fn deinit(f: *chan.Filter, _: *Interp) void {
        const t = of(f);
        t.arena.deinit();
        std.heap.page_allocator.destroy(t);
    }
};

const usage = "ztcl::tls socket ?-async? ?-servername name? ?-alpn protocols? ?-cadata pem? ?-verify boolean? ?-timeout ms? host port";
const import_usage = "ztcl::tls import channel ?-servername name? ?-alpn protocols? ?-cadata pem? ?-verify boolean? ?-timeout ms?";

/// The options of `socket` and `import`.
const Opts = struct {
    servername: ?[]const u8 = null,
    alpn: []const Value = &.{},
    cadata: ?[]const u8 = null,
    verify: bool = true,
    /// The limit of the connect and the handshake in ms: 0 is no limit.
    timeout: i64 = 0,
};

/// Reads the pairs of options of `words`.
fn parseOpts(it: *Interp, words: []const Value) Error!Opts {
    var o: Opts = .{};
    var i: usize = 0;
    while (i < words.len) : (i += 2) {
        const name = try it.str(words[i]);
        if (i + 1 == words.len) return it.fail("value for \"{s}\" missing", .{name});
        const v = words[i + 1];
        if (eql(name, "-servername")) {
            o.servername = try it.str(v);
        } else if (eql(name, "-alpn")) {
            o.alpn = try it.list(v);
        } else if (eql(name, "-cadata")) {
            o.cadata = try it.str(v);
        } else if (eql(name, "-verify")) {
            o.verify = try @import("../expr.zig").truthy(it, v);
        } else if (eql(name, "-timeout")) {
            o.timeout = try it.int(v);
            if (o.timeout < 0) return it.fail("bad -timeout \"{d}\": must be 0 or more ms", .{o.timeout});
        } else return it.fail("bad option \"{s}\": must be -alpn, -cadata, -servername, -timeout, or -verify", .{name});
    }
    return o;
}

/// The state of a new TLS channel for the host `host`, with the client
/// set up from `o`. The caller owns it until the filter is on a channel.
fn newTls(it: *Interp, o: Opts, host_word: []const u8) Error!*Tls {
    const t = try std.heap.page_allocator.create(Tls);
    t.* = .{ .c = undefined, .arena = .init(std.heap.page_allocator) };
    errdefer Tls.deinit(&t.filter, it);
    const a = t.arena.allocator();
    const host = try a.dupe(u8, o.servername orelse host_word);
    if (o.alpn.len > t.alpn.len) return it.fail("-alpn has more than {d} protocols", .{t.alpn.len});
    for (o.alpn, 0..) |p, k| {
        const s = try it.str(p);
        if (s.len == 0 or s.len > 255) return it.fail("bad ALPN protocol \"{s}\"", .{s});
        t.alpn[k] = try a.dupe(u8, s);
    }
    var anchors: []const x509.Cert = &.{};
    if (o.cadata) |text| {
        var store = roots.Roots.init(a);
        const n = store.addPem(text) catch 0;
        if (n == 0) return it.fail("-cadata has no certificate", .{});
        anchors = store.slice();
    } else if (o.verify) anchors = systemRoots();
    t.c.init(.{
        // An import with no -servername sends no name.
        .host = if (host.len == 0) null else host,
        .roots = anchors,
        .now = std.Io.Clock.real.now(io()).toSeconds(),
        .verify_chain = o.verify,
        .alpn = t.alpn[0..o.alpn.len],
        .leaf_alloc = a,
    }, .fill(io()));
    return t;
}

/// `argv` with no `-async` where the name of an option can stand.
/// `http::geturl` gives it to each command that opens a socket for a request
/// with `-timeout`. The handshake runs before `socket` returns, so it has no
/// effect here.
fn dropAsync(it: *Interp, argv: []const Value) Error![]const Value {
    var out: std.ArrayList(Value) = .empty;
    const a = it.alloc();
    var i: usize = 0;
    while (i < argv.len) {
        const pair = i > 0 and i + 2 < argv.len;
        if (pair and eql(try it.str(argv[i]), "-async")) {
            i += 1;
            continue;
        }
        const n: usize = if (pair and i + 3 < argv.len) 2 else 1;
        try out.appendSlice(a, argv[i..][0..n]);
        i += n;
    }
    return out.items;
}

fn cmdSocket(it: *Interp, words: []const Value, _: ?*Cmd) Error!Value {
    const argv = try dropAsync(it, words);
    if (argv.len < 3 or argv.len % 2 != 1) return it.wrongArgs(usage);
    const o = try parseOpts(it, argv[1 .. argv.len - 2]);
    const t = try newTls(it, o, try it.str(argv[argv.len - 2]));
    var owned = true;
    defer if (owned) Tls.deinit(&t.filter, it);
    t.limit(it, o.timeout);
    const c = if (t.deadline != null) try t.connect(it, argv[argv.len - 2], argv[argv.len - 1]) else c: {
        const tcp = [_]Value{ .{ .str = "socket" }, argv[argv.len - 2], argv[argv.len - 1] };
        break :c chan.lookup(it, try it.str(try sock.cmdSocket(it, &tcp, null))).?;
    };
    t.handshake(it, c) catch |e| {
        if (chan.peek(it, c.name) == c) chan.closeChan(it, c) catch {};
        return e;
    };
    c.filter = &t.filter;
    owned = false;
    return .{ .str = c.name };
}

/// `ztcl::tls import CHANNEL ?options?`: starts TLS on a connected
/// socket, as STARTTLS of SMTP and XMPP does. The channel must block,
/// and its read buffer must be empty: bytes of the peer that the
/// channel read already would be lost to the handshake. The output
/// that waits goes out first. A failed handshake leaves the channel
/// open, and the caller closes it.
fn cmdImport(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2 or argv.len % 2 != 0) return it.wrongArgs(import_usage);
    const name = try it.str(argv[1]);
    const c = chan.lookup(it, name) orelse return it.failCode("TCL LOOKUP CHANNEL", "can not find channel named \"{s}\"", .{name});
    if (c.kind != .socket or c.mem) return it.failCode("ZTCL TLS IMPORT", "channel \"{s}\" is not a connected socket", .{name});
    if (c.filter != null) return it.failCode("ZTCL TLS IMPORT", "channel \"{s}\" has TLS or a transform already", .{name});
    if (!c.blocking) return it.failCode("ZTCL TLS IMPORT", "channel \"{s}\" does not block: a TLS channel blocks", .{name});
    if (c.rbuf.items.len > c.rpos) return it.failCode("ZTCL TLS IMPORT", "channel \"{s}\" has read data that waits: read it before the import", .{name});
    try chan.flushChannel(it, c);
    const o = try parseOpts(it, argv[2..]);
    // The peer name of the channel is no host name: the default of the
    // name to check is the host of the `socket` call, which the channel
    // does not keep, so a caller gives -servername, or -verify 0.
    if (o.servername == null and o.verify) return it.failCode("ZTCL TLS IMPORT", "ztcl::tls import needs -servername, the host name to check", .{});
    const t = try newTls(it, o, o.servername orelse "");
    var owned = true;
    defer if (owned) Tls.deinit(&t.filter, it);
    t.limit(it, o.timeout);
    try t.handshake(it, c);
    c.filter = &t.filter;
    owned = false;
    return .{ .str = c.name };
}

/// The TLS state of a channel of `socket` or `import`, or null.
fn tlsOf(c: *chan.Channel) ?*Tls {
    const f = c.filter orelse return null;
    if (f.read != Tls.read) return null;
    return Tls.of(f);
}

/// `ztcl::tls status CHANNEL`: a dict of the connection, with the keys
/// of tcltls: version, cipher, sbits, alpn, and for the certificate of
/// the server subject, issuer, notBefore, notAfter, serialNumber,
/// sha1_hash, sha256_hash, and certificate (PEM).
fn cmdStatus(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("ztcl::tls status channel");
    const name = try it.str(argv[1]);
    const c = chan.lookup(it, name) orelse return it.failCode("TCL LOOKUP CHANNEL", "can not find channel named \"{s}\"", .{name});
    const t = tlsOf(c) orelse return it.failCode("ZTCL TLS STATUS", "channel \"{s}\" is not a TLS channel", .{name});
    const a = it.alloc();
    var out: std.ArrayList(Value) = .empty;
    const suite = t.c.negotiatedSuite();
    try out.appendSlice(a, &.{ .{ .str = "version" }, .{ .str = "TLSv1.3" } });
    try out.appendSlice(a, &.{ .{ .str = "cipher" }, .{ .str = switch (suite) {
        .aes_128_gcm_sha256 => "TLS_AES_128_GCM_SHA256",
        .aes_256_gcm_sha384 => "TLS_AES_256_GCM_SHA384",
        .chacha20_poly1305_sha256 => "TLS_CHACHA20_POLY1305_SHA256",
    } } });
    try out.appendSlice(a, &.{ .{ .str = "sbits" }, .{ .int = @intCast(suite.keyLen() * 8) } });
    try out.appendSlice(a, &.{ .{ .str = "alpn" }, .{ .str = try a.dupe(u8, t.c.protocol() orelse "") } });
    if (t.c.leaf_raw.len > 0) if (x509.parse(t.c.leaf_raw)) |cert| {
        try out.appendSlice(a, &.{ .{ .str = "subject" }, .{ .str = try dnText(a, cert.subject) } });
        try out.appendSlice(a, &.{ .{ .str = "issuer" }, .{ .str = try dnText(a, cert.issuer) } });
        try out.appendSlice(a, &.{ .{ .str = "notBefore" }, .{ .str = try timeText(a, cert.not_before) } });
        try out.appendSlice(a, &.{ .{ .str = "notAfter" }, .{ .str = try timeText(a, cert.not_after) } });
        try out.appendSlice(a, &.{ .{ .str = "serialNumber" }, .{ .str = try hexUpper(a, std.mem.trimStart(u8, cert.serial, "\x00")) } });
        var h1: [20]u8 = undefined;
        std.crypto.hash.Sha1.hash(cert.raw, &h1, .{});
        var h2: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(cert.raw, &h2, .{});
        try out.appendSlice(a, &.{ .{ .str = "sha1_hash" }, .{ .str = try hexUpper(a, &h1) } });
        try out.appendSlice(a, &.{ .{ .str = "sha256_hash" }, .{ .str = try hexUpper(a, &h2) } });
        try out.appendSlice(a, &.{ .{ .str = "certificate" }, .{ .str = try pemText(a, cert.raw) } });
    } else |_| {};
    return value.newList(a, out.items);
}

fn hexUpper(a: std.mem.Allocator, bytes: []const u8) Error![]const u8 {
    const out = try a.alloc(u8, bytes.len * 2);
    const digits = "0123456789ABCDEF";
    for (bytes, 0..) |b, k| {
        out[2 * k] = digits[b >> 4];
        out[2 * k + 1] = digits[b & 15];
    }
    return out;
}

/// The form of OpenSSL: `Nov 27 07:24:16 2026 GMT`.
pub fn timeText(a: std.mem.Allocator, t: i64) Error![]const u8 {
    const months = [_][]const u8{ "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" };
    const days = @divFloor(t, 86400);
    const secs: u64 = @intCast(t - days * 86400);
    // The civil date of a count of days (the algorithm of H. Hinnant).
    const z = days + 719468;
    const era = @divFloor(z, 146097);
    const doe = z - era * 146097;
    const yoe = @divFloor(doe - @divFloor(doe, 1460) + @divFloor(doe, 36524) - @divFloor(doe, 146096), 365);
    const doy = doe - (365 * yoe + @divFloor(yoe, 4) - @divFloor(yoe, 100));
    const mp = @divFloor(5 * doy + 2, 153);
    const d = doy - @divFloor(153 * mp + 2, 5) + 1;
    const m = if (mp < 10) mp + 3 else mp - 9;
    const y = yoe + era * 400 + @as(i64, if (m <= 2) 1 else 0);
    return std.fmt.allocPrint(a, "{s} {d: >2} {d:0>2}:{d:0>2}:{d:0>2} {d} GMT", .{ months[@intCast(m - 1)], @as(u64, @intCast(d)), secs / 3600, secs / 60 % 60, secs % 60, y });
}

/// The PEM text of a certificate, 64 characters on each line.
fn pemText(a: std.mem.Allocator, der_bytes: []const u8) Error![]const u8 {
    const enc = std.base64.standard.Encoder;
    const b64 = try a.alloc(u8, enc.calcSize(der_bytes.len));
    _ = enc.encode(b64, der_bytes);
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, "-----BEGIN CERTIFICATE-----\n");
    var i: usize = 0;
    while (i < b64.len) : (i += 64) {
        try out.appendSlice(a, b64[i..@min(b64.len, i + 64)]);
        try out.append(a, '\n');
    }
    try out.appendSlice(a, "-----END CERTIFICATE-----\n");
    return out.items;
}

/// The text of a Name in the form of RFC 2253, as tcltls gives it:
/// the last RDN first, `CN=a,O=b,C=c`.
pub fn dnText(a: std.mem.Allocator, name_der: []const u8) Error![]const u8 {
    const der = @import("der.zig");
    var rdns: std.ArrayList([]const u8) = .empty;
    var top = der.Reader.init(name_der);
    var seq = top.enter(der.tag.sequence) catch return "";
    while (!seq.done()) {
        var set = seq.enter(der.tag.set) catch return "";
        var parts: std.ArrayList(u8) = .empty;
        while (!set.done()) {
            var atv = set.enter(der.tag.sequence) catch return "";
            const oid = atv.expect(der.tag.oid) catch return "";
            const v = atv.next() catch return "";
            if (parts.items.len > 0) try parts.append(a, '+');
            try parts.appendSlice(a, try oidName(a, oid.body));
            try parts.append(a, '=');
            for (v.body, 0..) |ch, k| {
                if (std.mem.indexOfScalar(u8, ",+\"\\<>;", ch) != null or (k == 0 and (ch == '#' or ch == ' ')) or (k + 1 == v.body.len and ch == ' '))
                    try parts.append(a, '\\');
                try parts.append(a, ch);
            }
        }
        try rdns.append(a, parts.items);
    }
    std.mem.reverse([]const u8, rdns.items);
    return std.mem.join(a, ",", rdns.items);
}

fn oidName(a: std.mem.Allocator, oid: []const u8) Error![]const u8 {
    const known = [_]struct { []const u8, []const u8 }{
        .{ "\x55\x04\x03", "CN" },
        .{ "\x55\x04\x06", "C" },
        .{ "\x55\x04\x07", "L" },
        .{ "\x55\x04\x08", "ST" },
        .{ "\x55\x04\x0a", "O" },
        .{ "\x55\x04\x0b", "OU" },
        .{ "\x55\x04\x05", "serialNumber" },
        .{ "\x55\x04\x09", "street" },
        .{ "\x2a\x86\x48\x86\xf7\x0d\x01\x09\x01", "emailAddress" },
        .{ "\x09\x92\x26\x89\x93\xf2\x2c\x64\x01\x19", "DC" },
        .{ "\x09\x92\x26\x89\x93\xf2\x2c\x64\x01\x01", "UID" },
    };
    for (known) |k| if (std.mem.eql(u8, k[0], oid)) return k[1];
    // The dotted form of another OID.
    var out: std.ArrayList(u8) = .empty;
    if (oid.len == 0) return "";
    try out.print(a, "{d}.{d}", .{ oid[0] / 40, oid[0] % 40 });
    var n: u64 = 0;
    for (oid[1..]) |b| {
        n = (n << 7) | (b & 0x7f);
        if (b & 0x80 == 0) {
            try out.print(a, ".{d}", .{n});
            n = 0;
        }
    }
    return out.items;
}

test "ztcl::tls status: the names and times of a certificate" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var it = @import("pem.zig").Iterator.init(@embedFile("testdata/server/p256.pem"));
    const cert = try x509.parse((try it.next(a)).?.der);
    try std.testing.expectEqualStrings("CN=localhost.test", try dnText(a, cert.subject));
    try std.testing.expectEqualStrings("Nov 27 07:24:16 2026 GMT", try timeText(a, cert.not_before));
    try std.testing.expectEqualStrings("Jan  1 00:00:00 1970 GMT", try timeText(a, 0));
    try std.testing.expectEqualStrings("Feb 29 23:59:59 2000 GMT", try timeText(a, 951868799));
    // C=US, O=Org, CN=a,b: the last RDN first, with the comma escaped.
    const name = "\x30\x2a\x31\x0b\x30\x09\x06\x03\x55\x04\x06\x13\x02US\x31\x0c\x30\x0a\x06\x03\x55\x04\x0a\x0c\x03Org\x31\x0d\x30\x0b\x06\x03\x55\x04\x03\x0c\x04a,b ";
    try std.testing.expectEqualStrings("CN=a\\,b\\ ,O=Org,C=US", try dnText(a, name));
}
