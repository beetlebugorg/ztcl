//! A small HTTP/1.1 server for one handler script (ztcl#1394). It joins
//! the parser and the writer of `stdlib/http1/server.zig`, the handler
//! core of `handler.zig`, and the I/O loop of `aio`.
//!
//! One thread runs the loop: it accepts, reads, parses, writes, and
//! checks the time limits. It runs no Tcl, so a slow client costs a
//! buffer and no thread. `workers` threads run the script, each with an
//! interpreter of its own that is new for each request. A complete
//! request goes in a queue, a worker makes the bytes of the response, and
//! the loop writes them. A connection has one operation at a time: it
//! reads no byte while its request runs, so a pipeline has no queue of
//! its own, and its requests run one after the other.
//!
//! The phases of a connection:
//!
//!   idle -> head -> body -> job -> write -> idle, or linger -> closed
//!
//! - `idle`: no byte of a request is here. `head`: a part of the head.
//!   `body`: the head is complete. Each phase has one time limit from its
//!   start, so a client that sends a byte at a time gets no more time.
//! - `job`: the request is in the queue or in a worker.
//! - `write`: the limit grows with the size of the response, so a client
//!   that does not read gets a close, and a slow one gets a large file.
//! - `linger`: the response is out and the write side is closed. The
//!   server drops what the client still sends, for `linger_ms`. A close
//!   with unread bytes would reset the connection, and the client could
//!   lose the response.
//!
//! The framing is safe for keep-alive (RFC 9112, 11.2): a request that
//! the parser refuses gets its status, the connection closes, and no
//! later byte is read as a request. The bytes after a complete request
//! are the start of the next one. A script cannot set a field that
//! changes the framing or the connection, and no 1xx as its status.
//!
//! The memory of the connections has two caps. The buffer of one
//! connection grows only with bytes that arrived, up to the limits of the
//! parser. `buffers` caps the sum of all buffers and responses: above it,
//! a request gets 503, and the oldest slow connection closes. With
//! `max_conns` connections, a new client takes the place of the oldest
//! idle or slow one: a connection is slow when its head takes longer than
//! `evict_ms`, or its body or its response 5 times as long. With none of
//! them, the client waits in the backlog of the listener.
//!
//! After `handler_ms` the loop cancels the script, and the client gets a
//! 500. A script in a long native call does not see the cancel. After
//! `grace_ms` more, the connection closes with no response.
//!
//! `stop` ends the server: it closes the listener and each connection
//! with no complete request, and lets the others finish. It is safe in a
//! signal handler.
//!
//! The log has one line for each request, with tabs between the fields:
//! `TIME CLIENT METHOD PATH STATUS UNITS BYTES MS REASON`. The lines of `puts`
//! follow with the prefix `  | `, and the cause of a failure with `  ! `.
//! A control character of the text shows as `\xNN`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const http1 = @import("../stdlib/http1/server.zig");
const handler = @import("handler.zig");
const Pool = @import("pool.zig").Pool;
const aio = @import("../aio/aio.zig");
const sys = @import("../sys.zig");
const sock = @import("../sock.zig");
const thread = @import("../thread.zig");
const procio = @import("../procio.zig");

const Allocator = std.mem.Allocator;

/// The systems with a server. The loop and the workers have a Windows
/// form too, but no test of the server ran there.
pub const supported = (builtin.os.tag == .linux or builtin.os.tag == .macos) and thread.supported;

pub const Options = struct {
    script: []const u8,
    /// Port 0 selects a free port: see `Server.port`.
    listen: sys.Addr = .{ .bytes = .{ 127, 0, 0, 1 } ++ @as([12]u8, @splat(0)), .port = 8080 },
    /// The rules for the address of `listen` and for each peer.
    net: sock.Policy = .loopback,
    workers: u16 = 1,
    caps: handler.Caps = handler.no_caps,
    limits: handler.Limits = .{},
    seed: u64 = 1,
    /// Prepares the interpreter of each worker: its hosts and its files.
    setup: ?Setup = null,
    log: ?Log = null,

    max_conns: usize = 1024,
    /// The bytes of all request buffers and responses.
    buffers: usize = 256 << 20,
    /// The requests of one connection.
    max_requests: u32 = 100,
    idle_ms: u32 = 5_000,
    header_ms: u32 = 10_000,
    body_ms: u32 = 30_000,
    queue_ms: u32 = 10_000,
    /// At least 1: `create` makes a 0 to 1, because a wait with no limit
    /// could hold its worker for ever.
    handler_ms: u32 = 10_000,
    grace_ms: u32 = 2_000,
    /// The time to send a response: `write_ms`, and 1 ms more for each
    /// `write_rate` bytes.
    write_ms: u32 = 30_000,
    write_rate: u32 = 128,
    linger_ms: u32 = 1_000,
    evict_ms: u32 = 1_000,
    backend: aio.Backend = .auto,

    pub const Setup = struct { ctx: ?*anyopaque = null, f: *const fn (ctx: ?*anyopaque, w: *handler.Worker) anyerror!void };
    /// Gets whole lines. The calls come from many threads, one at a time.
    pub const Log = struct { ctx: ?*anyopaque = null, write: *const fn (ctx: ?*anyopaque, text: []const u8) void };
};

/// The first size of a request buffer.
const first_buffer = 1024;
/// The most bytes of the lines of `puts` in the log for one request.
const max_log = 64 << 10;

const Phase = enum { idle, head, body, job, write, linger, close };

const Conn = struct {
    s: *Server,
    fd: sys.Fd,
    c: aio.Completion,
    /// The address of the client, for the log.
    peer: ?sys.Addr = null,
    /// The place in `Server.conns`.
    at: usize,
    phase: Phase = .idle,
    /// The start and the end of the phase, in ns.
    since: u64 = 0,
    deadline: u64 = 0,
    requests: u32 = 0,

    buf: []u8 = &.{},
    have: usize = 0,
    progress: http1.Progress = .{},
    /// The `100 Continue` of this request is out, or on its way.
    continued: bool = false,

    /// The request of the phase `job`. `fields` owns its fields.
    req: http1.Request = undefined,
    fields: []http1.Field = &.{},
    out: []u8 = &.{},
    sent: usize = 0,
    /// The connection stays open after the response.
    keep: bool = false,

    /// These belong to `Server.lock` while the phase is `job`.
    next: ?*Conn = null,
    worker: ?*Worker = null,
    started: u64 = 0,
    /// The response goes nowhere: the socket is shut down.
    dead: bool = false,

    fn enter(c: *Conn, phase: Phase, now: u64, limit: u64) void {
        c.phase = phase;
        c.since = now;
        c.deadline = now +| ms(limit);
    }
};

const List = struct {
    first: ?*Conn = null,
    last: ?*Conn = null,

    fn push(l: *List, c: *Conn) void {
        c.next = null;
        if (l.last) |x| x.next = c else l.first = c;
        l.last = c;
    }
    fn pop(l: *List) ?*Conn {
        const c = l.first orelse return null;
        l.first = c.next;
        if (l.first == null) l.last = null;
        return c;
    }
    fn remove(l: *List, c: *Conn) bool {
        var prev: ?*Conn = null;
        var at = l.first;
        while (at) |x| : (at = x.next) {
            if (x == c) {
                if (prev) |p| p.next = c.next else l.first = c.next;
                if (l.last == c) l.last = prev;
                return true;
            }
            prev = x;
        }
        return false;
    }
};

const Worker = struct {
    s: *Server,
    edge: handler.Worker,
    /// The memory of `edge`.
    pool: Pool,
    thread: ?std.Thread = null,
    /// The log of the running request.
    text: std.ArrayList(u8) = .empty,

    fn note(ctx: ?*anyopaque, kind: handler.Log.Kind, text: []const u8) void {
        const w: *Worker = @ptrCast(@alignCast(ctx.?));
        noteLines(w.s.gpa, &w.text, if (kind == .puts) "  | " else "  ! ", text) catch {};
    }
};

/// Adds each line of `text` with `prefix`. The text can have bytes of a
/// client, so a control character does not reach a terminal.
fn noteLines(gpa: Allocator, out: *std.ArrayList(u8), prefix: []const u8, text: []const u8) !void {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |l| {
        if (out.items.len > max_log) return;
        try out.appendSlice(gpa, prefix);
        var skip: usize = 0;
        for (l, 0..) |b, i| {
            if (out.items.len > max_log) {
                try out.appendSlice(gpa, "... (cut)");
                break;
            }
            if (skip > 0) {
                skip -= 1;
                continue;
            }
            // U+0080 to U+009F are control characters too, and a byte that is
            // no UTF-8 can be one in the encoding of the terminal.
            const n = if (b < 0x80) 1 else std.unicode.utf8ByteSequenceLength(b) catch 0;
            const good = n > 0 and i + n <= l.len and std.unicode.utf8ValidateSlice(l[i..][0..n]);
            if (good and n == 2 and b == 0xc2 and l[i + 1] < 0xa0) {
                try out.print(gpa, "\\x{x:0>2}", .{l[i + 1]});
                skip = 1;
            } else if (!good or (b < 0x20 and b != '\t') or b == 0x7f) {
                try out.print(gpa, "\\x{x:0>2}", .{b});
            } else {
                try out.appendSlice(gpa, l[i..][0..n]);
                skip = n - 1;
            }
        }
        try out.append(gpa, '\n');
    }
}

pub const Server = struct {
    /// The allocator of `pool`.
    gpa: Allocator,
    /// The memory of the connections, the requests, and the responses. A
    /// response goes from its worker to the loop. The interpreters have a
    /// pool for each worker.
    pool: Pool,
    opts: Options,
    parse: http1.Limits,
    loop: aio.Loop,
    listener: sys.Fd,
    /// The port of the listener.
    port: u16,
    accept: aio.Completion,
    accepting: bool = false,
    conns: std.ArrayList(*Conn) = .empty,
    /// The connections of `conns` in the phase `close`.
    closing: usize = 0,
    /// The bytes of the buffers and the responses.
    held: usize = 0,
    fields: [100]http1.Field = undefined,
    sweep_ns: u64,

    workers: []Worker,
    lock: thread.Lock = .{},
    ready: thread.Event = .{},
    queue: List = .{},
    done: List = .{},
    quit: bool = false,
    log_lock: thread.Lock = .{},

    stopping: std.atomic.Value(bool) = .init(false),
    /// The end of the time for the requests that run at the stop.
    stop_by: ?u64 = null,

    /// The error `Denied`: the policy does not permit the address of
    /// `listen`. After `Listen`, `why` has the text of the system. After
    /// `Script`, it has the error of the script, in memory of `arena`.
    pub fn create(gpa: Allocator, arena: Allocator, opts: Options, why: *[]const u8) !*Server {
        if (comptime !supported) return error.Unsupported;
        if (!sock.permitsIn(opts.net, opts.listen, opts.listen.port, null)) return error.Denied;
        sys.ignorePipeSignal();
        const s = try gpa.create(Server);
        errdefer gpa.destroy(s);
        const shortest = @min(opts.idle_ms, opts.header_ms, opts.body_ms, opts.queue_ms, opts.handler_ms, opts.grace_ms, opts.write_ms, opts.linger_ms);
        s.* = .{
            .gpa = undefined,
            .pool = .{ .parent = gpa },
            .opts = opts,
            .parse = .{ .body = opts.limits.body },
            .loop = undefined,
            .listener = undefined,
            .port = 0,
            .accept = undefined,
            .workers = &.{},
            .sweep_ns = std.math.clamp(shortest / 4, 5, 250) * std.time.ns_per_ms,
        };
        s.gpa = s.pool.allocator();
        errdefer s.pool.deinit();
        s.opts.handler_ms = @max(1, opts.handler_ms);
        // The workers come first: no connection waits for a script that
        // does not load.
        s.workers = try gpa.alloc(Worker, @max(1, opts.workers));
        var made: usize = 0;
        errdefer {
            for (s.workers[0..made]) |*w| {
                w.edge.deinit();
                w.pool.deinit();
            }
            gpa.free(s.workers);
        }
        for (s.workers) |*w| {
            w.* = .{ .s = s, .edge = undefined, .pool = .{ .parent = gpa } };
            w.edge.init(w.pool.allocator(), opts.script, opts.caps, opts.limits) catch |e| {
                w.pool.deinit();
                return e;
            };
            made += 1;
            w.edge.seed = opts.seed;
            w.edge.it.wait_limit = @as(i64, s.opts.handler_ms) * 1000;
            if (opts.setup) |x| try x.f(x.ctx, &w.edge);
        }
        if (try s.workers[0].edge.load(arena)) |text| {
            why.* = text;
            return error.Script;
        }
        for (s.workers) |*w| w.edge.log = .{ .ctx = w, .write = Worker.note };

        s.loop = try .init(s.gpa, .{ .backend = opts.backend, .entries = 1024 });
        errdefer s.loop.deinit();
        const backlog = sys.listen_backlog;
        sys.listen_backlog = 4096;
        defer sys.listen_backlog = backlog;
        s.listener = switch (sys.listenAt(opts.listen, true)) {
            .fd => |fd| fd,
            .err => |e| {
                why.* = e.text;
                return error.Listen;
            },
        };
        errdefer sys.close(s.listener);
        sys.setBlocking(s.listener, false);
        s.port = (sys.sockName(s.listener) orelse return error.Listen).port;
        errdefer s.join();
        for (s.workers) |*w| w.thread = try std.Thread.spawn(.{ .stack_size = 16 << 20, .allocator = gpa }, work, .{w});
        return s;
    }

    /// Call it after `run` returned.
    pub fn destroy(s: *Server) void {
        s.join();
        s.loop.deinit();
        for (s.workers) |*w| {
            w.edge.deinit();
            w.pool.deinit();
            w.text.deinit(s.gpa);
        }
        const gpa = s.pool.parent;
        gpa.free(s.workers);
        s.conns.deinit(s.gpa);
        s.pool.deinit();
        gpa.destroy(s);
    }

    fn join(s: *Server) void {
        s.lock.lock();
        s.quit = true;
        s.lock.unlock();
        s.ready.signal();
        for (s.workers) |*w| if (w.thread) |t| {
            t.join();
            w.thread = null;
        };
    }

    /// Ends `run` after the running requests, from any thread or from a
    /// signal handler.
    pub fn stop(s: *Server) void {
        s.stopping.store(true, .release);
        s.loop.wake();
    }

    /// Serves until `stop`. The error `Stuck`: a script did not end in the
    /// time of the stop. Its thread still runs, so the process must exit
    /// with no `destroy`.
    pub fn run(s: *Server) !void {
        s.takeMore();
        var last = aio.now();
        while (true) {
            _ = try s.loop.run(if (s.conns.items.len > 0 or !s.accepting) s.sweep_ns else null);
            s.drain();
            const now = aio.now();
            if (s.stop_by == null and s.stopping.load(.acquire)) s.beginStop(now);
            if (now - last >= s.sweep_ns) {
                last = now;
                s.sweep(now);
                s.takeMore();
            }
            if (s.stop_by) |by| {
                if (s.conns.items.len == 0 and !s.accepting) return;
                if (now > by) return error.Stuck;
            }
        }
    }

    fn beginStop(s: *Server, now: u64) void {
        const o = &s.opts;
        s.stop_by = now + ms(@as(u64, o.queue_ms) + o.handler_ms + o.grace_ms + o.write_ms + o.linger_ms);
        if (s.accepting) s.loop.cancel(&s.accept) catch {};
        // The listener stays open until its operation ended (`onAccept`).
        if (!s.accepting) sys.close(s.listener);
        var i = s.conns.items.len;
        while (i > 0) {
            i -= 1;
            const c = s.conns.items[i];
            switch (c.phase) {
                .idle, .head, .body => s.close(c),
                else => {},
            }
        }
    }

    // ---- The connections ----

    /// Starts an accept when there is a place for a connection.
    fn takeMore(s: *Server) void {
        if (s.accepting or s.stopping.load(.acquire)) return;
        if (s.full() and s.victim(aio.now()) == null) return;
        s.accept = .{ .op = .{ .accept = .{ .fd = s.listener } }, .callback = onAccept, .ctx = s };
        s.loop.submit(&s.accept) catch return;
        s.accepting = true;
    }

    fn full(s: *const Server) bool {
        return s.conns.items.len - s.closing >= s.opts.max_conns;
    }

    /// The connection that gives its place to a new one.
    fn victim(s: *const Server, now: u64) ?*Conn {
        var best: ?*Conn = null;
        for (s.conns.items) |c| {
            const evict = ms(s.opts.evict_ms);
            const age: u64 = switch (c.phase) {
                .idle => if (c.requests > 0) 0 else evict,
                .linger => 0,
                .head => evict,
                .body, .write => 5 * evict,
                .job, .close => continue,
            };
            if (now -| c.since >= age and (best == null or c.since < best.?.since)) best = c;
        }
        return best;
    }

    fn onAccept(_: *aio.Loop, c: *aio.Completion) void {
        const s: *Server = @ptrCast(@alignCast(c.ctx.?));
        s.accepting = false;
        if (c.result >= 0) s.admit(c.result) catch sys.close(c.result);
        if (s.stopping.load(.acquire)) {
            // `beginStop` ran and left the listener to this call.
            if (s.stop_by != null) sys.close(s.listener);
            return;
        }
        // With no descriptor left, the next accept waits for `sweep`.
        const gone = -@as(i32, @intCast(@backingInt(std.posix.E.CONNABORTED)));
        if (c.result >= 0 or c.result == gone) s.takeMore();
    }

    fn admit(s: *Server, fd: sys.Fd) !void {
        if (s.stopping.load(.acquire)) return error.Stopping;
        const peer = sys.peerName(fd);
        if (s.opts.net != .any and !sock.permitsIn(s.opts.net, peer orelse return error.NoPeer, s.port, null)) return error.Denied;
        const now = aio.now();
        if (s.full()) s.close(s.victim(now) orelse return error.Full);
        const c = try s.gpa.create(Conn);
        errdefer s.gpa.destroy(c);
        c.* = .{ .s = s, .fd = fd, .c = .{ .op = undefined, .callback = onIo }, .at = s.conns.items.len, .peer = peer };
        try s.conns.append(s.gpa, c);
        _ = sys.setSockFlag(fd, .nodelay, true);
        // The first request has the limit of a head from the connect.
        c.enter(.idle, now, s.opts.header_ms);
        s.read(c);
    }

    /// Ends a connection now. A pending operation ends first.
    fn close(s: *Server, c: *Conn) void {
        if (c.phase == .close) return;
        std.debug.assert(c.phase != .job);
        if (c.c.state == .idle) return s.drop(c);
        c.phase = .close;
        s.closing += 1;
        s.loop.cancel(&c.c) catch shutdownBoth(c.fd);
    }

    fn drop(s: *Server, c: *Conn) void {
        if (c.phase == .close) s.closing -= 1;
        sys.close(c.fd);
        _ = s.conns.swapRemove(c.at);
        if (c.at < s.conns.items.len) s.conns.items[c.at].at = c.at;
        s.held -= c.buf.len + c.out.len;
        s.gpa.free(c.buf);
        s.gpa.free(c.out);
        s.gpa.free(c.fields);
        s.gpa.destroy(c);
        s.takeMore();
    }

    fn submit(s: *Server, c: *Conn, op: aio.Op) void {
        c.c.op = op;
        s.loop.submit(&c.c) catch s.close(c);
    }

    /// Gives the buffer of `c` a new size with its bytes.
    fn resize(s: *Server, c: *Conn, n: usize) !void {
        if (n > c.buf.len and s.held + (n - c.buf.len) > s.opts.buffers) {
            s.relieve(c);
            return error.Full;
        }
        const old = c.buf.len;
        c.buf = try s.gpa.realloc(c.buf, n);
        s.held = s.held - old + n;
    }

    /// Closes the oldest slow connection, but not `c`, when the buffers
    /// are full, so clients that do not read cannot hold them.
    fn relieve(s: *Server, c: *Conn) void {
        const v = s.victim(aio.now()) orelse return;
        if (v != c) s.close(v);
    }

    fn read(s: *Server, c: *Conn) void {
        if (c.have == c.buf.len) {
            // The parser ends each request at `maxBytes`, so the buffer
            // has room below it.
            const n = @min(@max(first_buffer, c.buf.len * 2), s.parse.maxBytes());
            s.resize(c, n) catch return s.refuse(c, 503, "busy");
        }
        s.submit(c, .{ .read = .{ .fd = c.fd, .buf = c.buf[c.have..] } });
    }

    fn onIo(_: *aio.Loop, x: *aio.Completion) void {
        const c: *Conn = @fieldParentPtr("c", x);
        const s = c.s;
        if (c.phase == .close or x.result <= 0) return s.drop(c);
        const n: usize = @intCast(x.result);
        switch (c.phase) {
            .idle, .head, .body => if (x.op == .write) s.advance(c) else {
                c.have += n;
                s.advance(c);
            },
            .write => {
                c.sent += n;
                if (c.sent < c.out.len) return s.submit(c, .{ .write = .{ .fd = c.fd, .buf = c.out[c.sent..] } });
                s.wrote(c);
            },
            // The bytes after the last response go nowhere.
            .linger => s.read(c),
            .job, .close => unreachable,
        }
    }

    /// Parses the bytes of `c`, and starts the next step.
    fn advance(s: *Server, c: *Conn) void {
        const now = aio.now();
        const o = &s.opts;
        if (c.have > 0 and c.phase == .idle) c.enter(.head, now, if (c.requests == 0) o.header_ms -| toMs(now -| c.since) else o.header_ms);
        const r = http1.parseRequest(c.buf[0..c.have], &s.fields, s.parse, c.progress) catch |e|
            return s.refuse(c, http1.errorStatus(e), @errorName(e));
        switch (r) {
            .incomplete => |i| {
                c.progress = i.progress;
                const in_head = i.progress.stage == .request_line or i.progress.stage == .fields;
                if (!in_head and c.phase == .head) {
                    c.enter(.body, now, o.body_ms);
                    // One time, and only while no byte of the body is here.
                    if (i.expect_continue and !c.continued and c.have == i.progress.body) {
                        c.continued = true;
                        // A new socket buffer takes 25 bytes in one write.
                        return s.submit(c, .{ .write = .{ .fd = c.fd, .buf = "HTTP/1.1 100 Continue\r\n\r\n" } });
                    }
                }
                s.read(c);
            },
            .request => |q| {
                c.req = q;
                c.fields = s.gpa.dupe(http1.Field, q.fields) catch return s.refuse(c, 503, "busy");
                c.req.fields = c.fields;
                c.requests += 1;
                c.keep = q.minor == 1 and c.requests < o.max_requests and !asksClose(q);
                c.phase = .job;
                c.since = now;
                s.lock.lock();
                s.queue.push(c);
                s.lock.unlock();
                s.ready.signal();
            },
        }
    }

    /// Answers with a status and closes. No later byte is a request.
    fn refuse(s: *Server, c: *Conn, status: u16, reason: []const u8) void {
        c.keep = false;
        s.logLine(c.peer, "-", "-", status, 0, 0, 0, reason, "");
        var w: std.Io.Writer.Allocating = .init(s.gpa);
        http1.writeResponse(&w.writer, .{
            .status = status,
            .fields = &.{ .{ .name = "content-type", .value = "text/plain" }, .{ .name = "connection", .value = "close" } },
            .body = reason,
            .date = realSeconds(),
        }) catch {
            w.deinit();
            return s.close(c);
        };
        c.out = w.toOwnedSlice() catch {
            w.deinit();
            return s.close(c);
        };
        s.held += c.out.len;
        s.write(c);
    }

    fn write(s: *Server, c: *Conn) void {
        c.sent = 0;
        c.enter(.write, aio.now(), s.opts.write_ms +| c.out.len / s.opts.write_rate);
        s.submit(c, .{ .write = .{ .fd = c.fd, .buf = c.out } });
    }

    fn wrote(s: *Server, c: *Conn) void {
        s.held -= c.out.len;
        s.gpa.free(c.out);
        c.out = &.{};
        const now = aio.now();
        if (!c.keep or s.stopping.load(.acquire)) {
            aio.sys.shutdownWrite(c.fd);
            c.have = 0;
            c.enter(.linger, now, s.opts.linger_ms);
            s.resize(c, first_buffer) catch return s.close(c);
            return s.submit(c, .{ .read = .{ .fd = c.fd, .buf = c.buf } });
        }
        s.gpa.free(c.fields);
        c.fields = &.{};
        const rest = c.have - c.req.len;
        @memmove(c.buf[0..rest], c.buf[c.req.len..][0..rest]);
        c.have = rest;
        c.progress = .{};
        c.continued = false;
        // A large request leaves no large buffer behind.
        if (c.buf.len > first_buffer and rest <= c.buf.len / 4) s.resize(c, @max(first_buffer, rest * 2)) catch {};
        c.enter(.idle, now, s.opts.idle_ms);
        if (rest > 0) s.advance(c) else s.read(c);
    }

    /// Ends each phase that is past its limit.
    fn sweep(s: *Server, now: u64) void {
        var i = s.conns.items.len;
        while (i > 0) {
            i -= 1;
            // A close moves the last connection to the place of `c`.
            if (i >= s.conns.items.len) continue;
            const c = s.conns.items[i];
            switch (c.phase) {
                .idle, .head, .body, .write, .linger => if (now >= c.deadline) s.close(c),
                .job => s.sweepJob(c, now),
                .close => {},
            }
        }
    }

    fn sweepJob(s: *Server, c: *Conn, now: u64) void {
        const o = &s.opts;
        s.lock.lock();
        if (c.worker) |w| {
            defer s.lock.unlock();
            const spent = now -| c.started;
            if (spent < ms(o.handler_ms)) return;
            w.edge.cancel();
            if (spent < ms(@as(u64, o.handler_ms) + o.grace_ms) or c.dead) return;
            c.dead = true;
            return shutdownBoth(c.fd);
        }
        const late = now -| c.since >= ms(o.queue_ms) and s.queue.remove(c);
        s.lock.unlock();
        if (!late) return;
        c.phase = .write;
        s.refuse(c, 503, "busy");
    }

    /// Takes the responses of the workers.
    fn drain(s: *Server) void {
        s.lock.lock();
        var list = s.done;
        s.done = .{};
        s.lock.unlock();
        while (list.pop()) |c| {
            s.held += c.out.len;
            c.phase = .write;
            if (c.dead or c.out.len == 0) {
                s.close(c);
                continue;
            }
            if (s.held > s.opts.buffers) {
                s.relieve(c);
                s.held -= c.out.len;
                s.gpa.free(c.out);
                c.out = &.{};
                s.refuse(c, 503, "busy");
                continue;
            }
            s.write(c);
        }
    }

    // ---- The workers ----

    fn work(w: *Worker) void {
        const s = w.s;
        var arena: std.heap.ArenaAllocator = .init(s.gpa);
        defer arena.deinit();
        while (true) {
            s.lock.lock();
            const c = while (true) {
                if (s.queue.pop()) |c| break c;
                if (s.quit) {
                    s.lock.unlock();
                    // Each signal wakes each thread, so no call is needed.
                    return;
                }
                s.ready.wait(&s.lock, std.time.ns_per_s);
            };
            c.worker = w;
            c.started = aio.now();
            s.lock.unlock();
            answer(w, c, arena.allocator());
            _ = arena.reset(.{ .retain_with_limit = 64 << 10 });
            s.lock.lock();
            c.worker = null;
            s.done.push(c);
            s.lock.unlock();
            s.loop.wake();
            // The response is on its way. Now the channels of the request end.
            w.edge.rest() catch {};
        }
    }

    fn logLine(s: *Server, peer: ?sys.Addr, method: []const u8, path: []const u8, status: u16, units: u64, bytes: usize, ns: u64, reason: []const u8, text: []const u8) void {
        const log = s.opts.log orelse return;
        var buf: [40]u8 = undefined;
        const t: std.time.epoch.EpochSeconds = .{ .secs = realSeconds() };
        const day = t.getEpochDay().calculateYearDay();
        const month = day.calculateMonthDay();
        const clock = t.getDaySeconds();
        const line = std.fmt.allocPrint(s.gpa, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}Z\t{s}\t{s}\t{s}\t{d}\t{d}\t{d}\t{d}.{d:0>3}\t{s}\n{s}", .{
            day.year,                month.month.numeric(),          @as(u8, month.day_index) + 1,
            clock.getHoursIntoDay(), clock.getMinutesIntoHour(),     clock.getSecondsIntoMinute(),
            addressText(&buf, peer), method,                         path,
            status,                  units,                          bytes,
            ns / std.time.ns_per_ms, ns / std.time.ns_per_us % 1000, reason,
            text,
        }) catch return;
        defer s.gpa.free(line);
        s.log_lock.lock();
        defer s.log_lock.unlock();
        log.write(log.ctx, line);
    }
};

fn answer(w: *Worker, c: *Conn, arena: Allocator) void {
    const s = w.s;
    w.text.clearRetainingCapacity();
    const q = c.req;
    const mark = std.mem.indexOfScalar(u8, q.target, '?') orelse q.target.len;
    const path = q.target[0..mark];
    var r: handler.Response = .{ .status = 500, .body = "internal error", .reason = .memory };
    if (arena.alloc(handler.Header, q.fields.len)) |headers| {
        for (q.fields, headers) |f, *h| h.* = .{ f.name, f.value };
        r = w.edge.run(.{
            .method = q.method,
            .path = path,
            .query = q.target[@min(mark + 1, q.target.len)..],
            .headers = headers,
            .body = q.body,
        }, arena) catch r;
    } else |_| {}
    if (s.stopping.load(.acquire)) c.keep = false;
    const head = std.mem.eql(u8, q.method, "HEAD");
    c.out = encode(s.gpa, r, c.keep, head, arena) catch |e| bad: {
        const text = switch (e) {
            error.bad_header => "bad_response: a header of the response is not valid, or the server sets it",
            error.bad_status => "bad_response: a handler cannot give a status 1xx",
            error.OutOfMemory, error.WriteFailed => "memory: the server has no memory for the response",
        };
        Worker.note(w, .failure, text);
        r = .{ .status = 500, .body = "internal error", .units = r.units, .reason = if (e == error.OutOfMemory or e == error.WriteFailed) .memory else .bad_response };
        break :bad encode(s.gpa, r, c.keep, head, arena) catch &.{};
    };
    s.logLine(c.peer, q.method, path, r.status, r.units, r.body.len, aio.now() - c.started, @tagName(r.reason), w.text.items);
}

/// An address with no port: four numbers, or the eight groups of IPv6.
fn addressText(buf: *[40]u8, peer: ?sys.Addr) []const u8 {
    const p = peer orelse return "-";
    var w: std.Io.Writer = .fixed(buf);
    for (0..if (p.v6) 8 else 4) |i| {
        if (i > 0) w.writeByte(if (p.v6) ':' else '.') catch {};
        if (p.v6) w.print("{x}", .{std.mem.readInt(u16, p.bytes[2 * i ..][0..2], .big)}) catch {} else w.print("{d}", .{p.bytes[i]}) catch {};
    }
    return w.buffered();
}

/// The bytes of a response, in memory of `gpa`.
fn encode(gpa: Allocator, r: handler.Response, keep: bool, head: bool, arena: Allocator) ![]u8 {
    if (r.status < 200) return error.bad_status;
    const fields = try arena.alloc(http1.Field, r.headers.len + 1);
    for (r.headers, fields[0..r.headers.len]) |h, *f| {
        // The server owns the connection. The writer refuses the fields
        // of the framing.
        for ([_][]const u8{ "connection", "keep-alive", "proxy-connection", "upgrade", "trailer" }) |x| {
            if (std.ascii.eqlIgnoreCase(h[0], x)) return error.bad_header;
        }
        f.* = .{ .name = h[0], .value = h[1] };
    }
    fields[r.headers.len] = .{ .name = "connection", .value = "close" };
    var w: std.Io.Writer.Allocating = .init(gpa);
    errdefer w.deinit();
    try http1.writeResponse(&w.writer, .{
        .status = r.status,
        .fields = fields[0 .. r.headers.len + @intFromBool(!keep)],
        .body = r.body,
        .date = realSeconds(),
        .head = head,
    });
    return w.toOwnedSlice();
}

fn asksClose(q: http1.Request) bool {
    for (q.fields) |f| if (std.ascii.eqlIgnoreCase(f.name, "connection")) {
        var words = std.mem.splitScalar(u8, f.value, ',');
        while (words.next()) |x| if (std.ascii.eqlIgnoreCase(std.mem.trim(u8, x, " \t"), "close")) return true;
    };
    return false;
}

fn shutdownBoth(fd: sys.Fd) void {
    sys.shutdown(fd, 0);
    sys.shutdown(fd, 1);
}

fn realSeconds() u64 {
    return @intCast(@max(0, @divFloor(std.Io.Clock.real.now(procio.io()).nanoseconds, std.time.ns_per_s)));
}

fn ms(n: u64) u64 {
    return n *| std.time.ns_per_ms;
}

fn toMs(ns: u64) u32 {
    return @intCast(@min(ns / std.time.ns_per_ms, std.math.maxInt(u32)));
}
