//! `ztcl serve [options] handler.tcl`: an HTTP/1.1 server on a local port
//! that calls the proc `handle` of a script for each request.
//!
//! This file reads the flags, prepares the hosts of the capabilities, and
//! turns SIGTERM and SIGINT into the clean end of the server. The server
//! is `edge/serve.zig`.
//!
//! `--listen` must pass the network policy of `--net`, as the address of
//! `socket -server` does. The default policy is `loopback`, so an address
//! that other machines reach needs `--net` too. `--allow` takes only the
//! capabilities of `allowed`: each other one needs a host of the `ztcl`
//! program, or starts work that the end of a request does not stop.
//!
//! The log goes to standard error, or to the file of `--log`. The status
//! is 0 after a signal, 1 when the script or the address does not work,
//! and 2 for a wrong flag.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const interp = @import("../interp/interp.zig");
const handler = @import("../edge/handler.zig");
const serve = @import("../edge/serve.zig");
const sock = @import("../sock.zig");
const sys = @import("../sys.zig");
const fsroot = @import("../fsroot.zig");
const Capability = interp.Capability;

pub const usage =
    \\usage: ztcl serve ?--listen ADDR:PORT? ?--net POLICY? ?--allow LIST? ?--root DIR? ?--workers N?
    \\                  ?--compute N? ?--mem BYTES? ?--body BYTES? ?--time SECONDS? ?--max-conns N?
    \\                  ?--seed N? ?--log FILE? handler.tcl
    \\The script defines a proc handle. It gets the request as a dict with method,
    \\path, query, headers, and body. It gives a dict with status, headers, and body.
    \\
    \\  --listen ADDR:PORT  the address (default: 127.0.0.1:8080); port 0 selects a free port
    \\  --net POLICY        the network policy of the address and of each client
    \\                      (default: loopback); another address needs any or allow=RULES
    \\  --allow LIST        the capabilities of the script (default: none): clock, package,
    \\                      interp, random, env, event, file, channels, sqlite, socket
    \\  --root DIR          the folder of file and channels; they need it
    \\  --workers N         the requests that run at one time, 1 to 256 (default: 1)
    \\  --compute N         the compute units of a request (default: 10000000)
    \\  --mem BYTES         the memory of the interpreter of a request (default: 33554432)
    \\  --body BYTES        the longest body of a request (default: 1048576)
    \\  --time SECONDS      the longest run time of a request (default: 10)
    \\  --max-conns N       the most connections (default: 1024)
    \\  --seed N            the seed of rand() at the start of each request (default: 1)
    \\  --log FILE          add the log to FILE, not to standard error
    \\
;

const allowed = [_]Capability{ .clock, .package, .interp, .random, .env, .event, .file, .channels, .sqlite, .socket };

const no_server = "ztcl serve: this system has no server: use Linux or macOS\n";

const Setup = struct {
    net: sock.Policy,
    root: ?[]const u8,
    env: []const [:0]const u8,

    /// The interpreter resets before each request and keeps these.
    fn run(ctx: ?*anyopaque, w: *handler.Worker) anyerror!void {
        const s: *const Setup = @ptrCast(@alignCast(ctx.?));
        w.it.hosts.net = s.net;
        w.it.hosts.env = s.env;
        w.it.hosts.random = .{ .fill = entropy };
        w.it.hosts.event = .{ .now = awake, .sleep = sleep };
        if (s.root) |r| try fsroot.setRoot(&w.it, r);
    }
    fn entropy(_: ?*anyopaque, buf: []u8) bool {
        @import("../isoproto.zig").entropy(buf);
        return true;
    }
    fn awake(_: ?*anyopaque) i64 {
        return @intCast(@divFloor(Io.Clock.awake.now(io()).nanoseconds, 1000));
    }
    fn sleep(_: ?*anyopaque, us: i64) void {
        Io.sleep(io(), .fromNanoseconds(@as(i96, us) * 1000), .awake) catch {};
    }
    const io = @import("../procio.zig").io;
};

/// The server of the process, for the signal handler.
var server: std.atomic.Value(?*serve.Server) = .init(null);

fn onSignal(_: std.posix.SIG) callconv(.c) void {
    if (server.load(.acquire)) |s| s.stop();
}

/// The first signal ends the server after its requests. The second one
/// ends the process at once, as with no handler.
fn catchSignals() void {
    const act: std.posix.Sigaction = .{ .handler = .{ .handler = onSignal }, .mask = std.posix.sigemptyset(), .flags = std.posix.SA.RESETHAND };
    std.posix.sigaction(.TERM, &act, null);
    std.posix.sigaction(.INT, &act, null);
}

/// Each connection needs a descriptor. Raises the soft limit, and gives
/// the count of connections that fit below it.
fn descriptors(want: usize, spare: usize) usize {
    var lim = std.posix.getrlimit(.NOFILE) catch return want;
    if (lim.cur < want + spare) {
        const old = lim.cur;
        lim.cur = @min(lim.max, want + spare);
        std.posix.setrlimit(.NOFILE, lim) catch {
            lim.cur = old;
        };
    }
    if (lim.cur >= want + spare) return want;
    return @intCast(@max(1, lim.cur -| spare));
}

const LogFile = struct {
    fd: sys.Fd,
    fn write(ctx: ?*anyopaque, text: []const u8) void {
        const l: *const LogFile = @ptrCast(@alignCast(ctx.?));
        var rest = text;
        while (rest.len > 0) switch (sys.write(l.fd, rest)) {
            .n => |n| {
                if (n == 0) return;
                rest = rest[n..];
            },
            else => return,
        };
    }
};

/// Reads `ADDR:PORT`, with an IPv6 address in brackets.
pub fn parseListen(text: []const u8) ?sys.Addr {
    const colon = std.mem.lastIndexOfScalar(u8, text, ':') orelse return null;
    var host = text[0..colon];
    const v6 = host.len >= 2 and host[0] == '[' and host[host.len - 1] == ']';
    if (v6) host = host[1 .. host.len - 1];
    var addr = sys.parseAddr(host) orelse return null;
    if (addr.v6 != v6) return null;
    addr.port = std.fmt.parseInt(u16, text[colon + 1 ..], 10) catch return null;
    return addr;
}

fn number(comptime T: type, text: []const u8, low: T, high: T) ?T {
    const n = std.fmt.parseInt(T, text, 10) catch return null;
    return if (n < low or n > high) null else n;
}

/// The start from the program: `args` are the words after `serve`, and
/// the messages go to standard error. Gives the exit code.
pub fn start(io: Io, arena: Allocator, args: []const [:0]const u8, env: []const [:0]const u8) !u8 {
    var buf: [1024]u8 = undefined;
    var err: Io.File.Writer = .initStreaming(sys.stdFile(.stderr()), io, &buf);
    defer err.interface.flush() catch {};
    // A build with one thread, such as WASI, has no server. Its `run` does
    // not compile: the allocator needs threads, and a limit is over 32 bits.
    if (comptime @import("builtin").single_threaded) {
        try err.interface.writeAll(no_server);
        return 1;
    }
    const words = try arena.alloc([]const u8, args.len);
    for (args, words) |w, *d| d.* = w;
    return run(io, std.heap.smp_allocator, arena, words, env, &err.interface);
}

/// Runs the command. `args` are the words after `serve`. Gives the exit
/// code.
pub fn run(io: Io, gpa: Allocator, a: Allocator, args: []const []const u8, env: []const [:0]const u8, err: *Io.Writer) !u8 {
    var o: serve.Options = .{ .script = "" };
    var setup: Setup = .{ .net = .loopback, .root = null, .env = env };
    var file: ?[]const u8 = null;
    var log_path: ?[]const u8 = null;
    var where: []const u8 = "127.0.0.1:8080";
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const f = args[i];
        if (!std.mem.startsWith(u8, f, "-")) {
            if (file != null) return wrong(err, "more than one script: {s}", .{f});
            file = f;
            continue;
        }
        if (i + 1 == args.len) return wrong(err, "{s} is unknown or needs a value", .{f});
        i += 1;
        const v = args[i];
        const is = struct {
            fn is(x: []const u8, y: []const u8) bool {
                return std.mem.eql(u8, x, y);
            }
        }.is;
        const ok = if (is(f, "--listen")) ok: {
            where = v;
            o.listen = parseListen(v) orelse break :ok false;
            break :ok true;
        } else if (is(f, "--net")) ok: {
            setup.net = try sock.parsePolicy(a, v) orelse break :ok false;
            break :ok true;
        } else if (is(f, "--allow")) ok: {
            o.caps |= Capability.parse(v) orelse break :ok false;
            var known: u64 = 0;
            for (allowed) |c| known |= @backingInt(c);
            if (o.caps & ~known != 0) return wrong(err, "--allow {s}: a handler can have only clock, package, interp, random, env, event, file, channels, sqlite, and socket", .{v});
            break :ok true;
        } else if (is(f, "--root")) ok: {
            setup.root = v;
            break :ok true;
        } else if (is(f, "--log")) ok: {
            log_path = v;
            break :ok true;
        } else if (is(f, "--workers")) set(u16, &o.workers, v, 1, 256) else if (is(f, "--compute")) set(u64, &o.limits.compute, v, 1, std.math.maxInt(u64)) else if (is(f, "--mem")) set(usize, &o.limits.mem, v, 1 << 20, 1 << 40) else if (is(f, "--body")) set(usize, &o.limits.body, v, 0, 1 << 32) else if (is(f, "--max-conns")) set(usize, &o.max_conns, v, 1, 1 << 20) else if (is(f, "--seed")) set(u64, &o.seed, v, 0, std.math.maxInt(u64)) else if (is(f, "--time")) ok: {
            o.handler_ms = 1000 * (number(u32, v, 1, 86_400) orelse break :ok false);
            break :ok true;
        } else return wrong(err, "unknown flag {s}", .{f});
        if (!ok) return wrong(err, "bad value of {s}: {s}", .{ f, v });
    }
    const path = file orelse return wrong(err, "no script", .{});
    const files = @backingInt(Capability.file) | @backingInt(Capability.channels);
    if (o.caps & files != 0 and setup.root == null) return wrong(err, "file and channels need --root DIR", .{});
    if (comptime !serve.supported) {
        try err.writeAll(no_server);
        return 1;
    }
    o.net = setup.net;
    o.script = Io.Dir.cwd().readFileAlloc(io, path, a, .limited(16 << 20)) catch |e| {
        try err.print("ztcl serve: cannot read {s}: {s}\n", .{ path, @errorName(e) });
        return 1;
    };
    o.setup = .{ .ctx = &setup, .f = Setup.run };
    var log: LogFile = .{ .fd = 2 };
    if (log_path) |p| {
        const fl = Io.Dir.cwd().createFile(io, p, .{ .truncate = false }) catch |e| {
            try err.print("ztcl serve: cannot write {s}: {s}\n", .{ p, @errorName(e) });
            return 1;
        };
        log.fd = fl.handle;
        _ = sys.seek(log.fd, 0, 2);
    }
    o.log = .{ .ctx = &log, .write = LogFile.write };
    const conns = descriptors(o.max_conns, 64 + 32 * @as(usize, o.workers));
    if (conns < o.max_conns) try err.print("ztcl serve: the limit of open files permits {d} connections, not {d}\n", .{ conns, o.max_conns });
    o.max_conns = conns;

    var why: []const u8 = "";
    const s = serve.Server.create(gpa, a, o, &why) catch |e| {
        switch (e) {
            error.Denied => try err.print("ztcl serve: the network policy does not permit {s}: give --net any or --net allow=RULES\n", .{where}),
            error.Listen => try err.print("ztcl serve: cannot listen on {s}: {s}\n", .{ where, why }),
            error.Script => try err.print("ztcl serve: {s}: {s}\n", .{ path, why }),
            error.BadRoot => try err.print("ztcl serve: cannot open the folder {s}\n", .{setup.root orelse ""}),
            else => try err.print("ztcl serve: {s}\n", .{@errorName(e)}),
        }
        return 1;
    };
    server.store(s, .release);
    catchSignals();
    try err.print("ztcl serve: http://{s}:{d}\n", .{ where[0..std.mem.lastIndexOfScalar(u8, where, ':').?], s.port });
    try err.flush();
    s.run() catch |e| {
        // The thread of the script still runs, so nothing is freed.
        try err.print("ztcl serve: {s}\n", .{if (e == error.Stuck) "a request did not end" else @errorName(e)});
        return 1;
    };
    server.store(null, .release);
    s.destroy();
    return 0;
}

fn set(comptime T: type, to: *T, text: []const u8, low: T, high: T) bool {
    to.* = number(T, text, low, high) orelse return false;
    return true;
}

fn wrong(err: *Io.Writer, comptime fmt: []const u8, args: anytype) !u8 {
    try err.print("ztcl serve: " ++ fmt ++ "\n" ++ usage, args);
    return 2;
}

test "serve: the address of --listen" {
    const t = std.testing;
    try t.expectEqual(@as(u16, 80), parseListen("0.0.0.0:80").?.port);
    try t.expect(parseListen("[::1]:8080").?.v6);
    for ([_][]const u8{ "8080", "::1:80", "localhost:80", "1.2.3.4:", "1.2.3.4:99999", "[1.2.3.4]:80", "" }) |x| try t.expect(parseListen(x) == null);
}

test "serve: a wrong command line gives 2, and a wrong script or address gives 1" {
    const t = std.testing;
    if (comptime !serve.supported) return error.SkipZigTest;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(t.io, .{ .sub_path = "bad.tcl", .data = "error boom" });
    try tmp.dir.writeFile(t.io, .{ .sub_path = "none.tcl", .data = "set x 1" });
    try tmp.dir.writeFile(t.io, .{ .sub_path = "ok.tcl", .data = "proc handle {req} {return {}}" });
    var buf: [4096]u8 = undefined;
    const dir = buf[0..try tmp.dir.realPath(t.io, &buf)];
    const p = struct {
        fn p(al: Allocator, d: []const u8, n: []const u8) []const u8 {
            return std.fmt.allocPrint(al, "{s}/{s}", .{ d, n }) catch unreachable;
        }
    }.p;
    const ok = p(a, dir, "ok.tcl");
    const cases = [_]struct { []const []const u8, u8, []const u8 }{
        .{ &.{}, 2, "no script" },
        .{ &.{ "--nope", "1", ok }, 2, "unknown flag --nope" },
        .{ &.{ "--workers", "0", ok }, 2, "bad value of --workers: 0" },
        .{ &.{ "--allow", "exec", ok }, 2, "a handler can have only" },
        .{ &.{ "--allow", "file", ok }, 2, "need --root" },
        .{ &.{ "--listen", "127.0.0.1:0", p(a, dir, "bad.tcl") }, 1, "boom" },
        .{ &.{ "--listen", "127.0.0.1:0", p(a, dir, "none.tcl") }, 1, "the script has no proc handle" },
        // No other machine reaches the server with the default policy.
        .{ &.{ "--listen", "0.0.0.0:0", ok }, 1, "the network policy does not permit 0.0.0.0:0" },
        // The address is of a documentation network, so no host has it.
        .{ &.{ "--listen", "192.0.2.1:0", "--net", "any", ok }, 1, "cannot listen on 192.0.2.1:0: " },
    };
    for (cases) |c| {
        var w: Io.Writer.Allocating = .init(a);
        try t.expectEqual(c[1], try run(t.io, t.allocator, a, c[0], &.{}, &w.writer));
        if (std.mem.indexOf(u8, w.written(), c[2]) == null) try t.expectEqualStrings(c[2], w.written());
    }
}
