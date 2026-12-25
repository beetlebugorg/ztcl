//! `ztcl::dns resolve`: the addresses of a host name, with no connection
//! (ztcl#2598). The module needs the capability `socket`.
//!
//! A lookup has these steps:
//!
//! 1. An address literal and `localhost` give their addresses, with no
//!    rule and no query.
//! 2. `sock.lookupRule` checks the name: a rule of `dns:` or a host rule
//!    of the policy must match it. Then the hosts file can answer.
//! 3. `sock.sourceOf` makes the plan of the queries. The same check runs
//!    on each candidate of the search list. The resolver of a system
//!    adds search names of its own, which no rule covers, so under
//!    `allow` it gets the name with a dot at its end.
//! 4. The queries run: on the helper thread of `dnsjob.zig` when a
//!    script waits for the result, else in the call.
//!
//! The result is data for the script. It goes into no cache and no rule,
//! so `socket` makes its own lookup and its own checks. The answer can
//! be an address of the local network: `sock.isLocal` guards a
//! connection, and there is none here.
//!
//! With `-command`, a hidden channel (`chan.adoptHidden`) on the pipe of
//! the job waits in the event loop, and `deliver` runs the script. A
//! result that is there at once goes through a pipe too
//! (`dnsjob.ready`), so the script never runs inside the call. The end
//! of the interpreter closes the channel, which lets go of the job.
//!
//! With no `-command`, the proc `resolve` waits as docs/dev/stdlib.md
//! says: a coroutine yields, and other code runs the event loop. It
//! gives `Query` a prefix of its own, `Done`. With no event loop the
//! lookup blocks in the call. A coroutine can end while it waits, so an
//! unset trace on a local variable drops the entry of the wait.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const mods = @import("modules.zig");
const chan = @import("chan.zig");
const event = @import("event.zig");
const sock = @import("sock.zig");
const sys = @import("sys.zig");
const dns = @import("dns.zig");
const dnsjob = @import("dnsjob.zig");
const Value = value.Value;
const Interp = interp.Interp;
const Cmd = interp.Cmd;
const Error = interp.Error;

const modules_list = [_]mods.Module{.{
    .name = "ztcl::dns",
    .version = "0.1",
    .needs = @backingInt(interp.Capability.socket),
    .install = install,
    .script =
    \\namespace eval ::ztcl::dns {
    \\    variable n 0
    \\    variable got
    \\    array set got {}
    \\    namespace export resolve
    \\    namespace ensemble create
    \\}
    \\proc ::ztcl::dns::resolve {args} {
    \\    variable n
    \\    variable got
    \\    set k [incr n]
    \\    set how [Query [list ::ztcl::dns::Done $k [info coroutine]] {*}$args]
    \\    if {$how ni {yield vwait}} {return $how}
    \\    set got($k) $how
    \\    trace add variable k unset [list ::ztcl::dns::Drop $k]
    \\    while {$got($k) eq $how} {
    \\        if {$how eq "yield"} {yield} else {vwait ::ztcl::dns::got($k)}
    \\    }
    \\    lassign $got($k) state text code
    \\    if {$state eq "ok"} {return $text}
    \\    return -code error -errorcode $code $text
    \\}
    \\proc ::ztcl::dns::Drop {k args} {
    \\    variable got
    \\    unset -nocomplain got($k)
    \\}
    \\proc ::ztcl::dns::Done {k co name result} {
    \\    variable got
    \\    if {![info exists got($k)]} return
    \\    set how $got($k)
    \\    set got($k) $result
    \\    if {$how eq "yield"} {tailcall $co}
    \\}
    ,
}};

pub const modules: []const mods.Module = &modules_list;

/// The most lookups of an interpreter that wait for the event loop. Each
/// one holds a pipe.
pub const max_waiting = 64;

fn install(it: *Interp) Error!void {
    try it.register("ztcl::dns::Query", cmdQuery);
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// The end of a lookup: the addresses, or the text and the code of an
/// error.
const Outcome = union(enum) {
    ok: Value,
    fail: struct { text: []const u8, code: []const u8 },
};

/// `Query WAIT ?option value ...? NAME`: the options of `resolve`. With
/// `-command` it gives an empty string. With none it gives the
/// addresses, or `yield` or `vwait`: the caller then waits so for the
/// call of the prefix WAIT.
fn cmdQuery(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    const usage = "ztcl::dns resolve ?-type A|AAAA? ?-timeout ms? ?-command prefix? name";
    if (argv.len < 3 or argv.len % 2 == 0) return it.wrongArgs(usage);
    var root = it;
    while (root.parent) |p| root = p;
    var only: ?u16 = null;
    var timeout_ms = root.hosts.dns_timeout_ms;
    var prefix = try it.list(argv[1]);
    var command = false;
    var i: usize = 2;
    while (i + 1 < argv.len) : (i += 2) {
        const o = try it.str(argv[i]);
        const v = argv[i + 1];
        if (eql(o, "-type")) {
            const t = try it.str(v);
            only = if (eql(t, "A")) dns.type_a else if (eql(t, "AAAA")) dns.type_aaaa else return it.failWord("TCL LOOKUP INDEX type", t, "bad type \"{s}\": must be A or AAAA", .{t});
        } else if (eql(o, "-timeout")) {
            const n = try it.int(v);
            if (n < 1) return it.failCode("ZTCL DNS TIMEOUT", "bad timeout \"{d}\": must be 1 or more milliseconds", .{n});
            // The time of the embedder is the longest one.
            timeout_ms = @intCast(@min(n, root.hosts.dns_timeout_ms));
        } else if (eql(o, "-command")) {
            prefix = try it.list(v);
            if (prefix.len == 0) return it.failCode("ZTCL DNS COMMAND", "bad command prefix: the list is empty", .{});
            command = true;
        } else return it.failWord("TCL LOOKUP INDEX option", o, "bad option \"{s}\": must be -command, -timeout, or -type", .{o});
    }
    const name = try it.str(argv[i]);

    // How the caller gets the result.
    const loop: ?event.Host = if (it.capabilities & @backingInt(interp.Capability.event) != 0) it.hosts.event else null;
    if (command and loop == null) return it.failCode("ZTCL DNS EVENT", "-command needs the event loop", .{});
    const how: []const u8 = if (command) "" else if (loop == null) "block" else if (it.coro != null and it.coro.?.held == 0) "yield" else if (loop.?.sleep != null) "vwait" else "block";

    if (!eql(how, "block") and countWaiting(it) >= max_waiting) return it.failCode("ZTCL LIMIT LOOKUPS", "couldn't resolve \"{s}\": an interpreter has at most {d} lookups that wait", .{ name, max_waiting });

    if (!eql(how, "block")) try @import("chanlimit.zig").room(it, 2, "couldn't resolve \"{s}\"", .{name});

    var found: std.ArrayList(sys.Addr) = .empty;
    const src = try plan(it, name, only, &found);
    const host = if (src != null and src.? == .system and it.hosts.net == .allow) try std.fmt.allocPrint(it.alloc(), "{s}.", .{sock.undot(name)}) else name;
    const block = eql(how, "block");
    const started = blk: {
        if (src) |s| {
            if (!block) {
                const x = dnsjob.start(sock.lookupOwner(it), host, s, timeout_ms, 0, null, false) catch break :blk null;
                if (x) |v| break :blk v;
            }
            // No thread: the lookup runs in the call.
            const r = try dnsjob.look(sock.lookupOwner(it), it.alloc(), &s, host, timeout_ms, &found);
            if (block) return give(it, try outcome(it, name, r.result, found.items, only));
            break :blk dnsjob.ready(only, r.result, found.items);
        }
        if (block) return give(it, try outcome(it, name, .found, found.items, only));
        break :blk dnsjob.ready(only, .found, found.items);
    } orelse return it.failCode("POSIX EMFILE {too many open files}", "couldn't resolve \"{s}\": too many open files", .{name});
    started.job.coded = !command;
    // The channel takes the job and the pipe.
    const c = chan.adoptHidden(it, started.fd) catch |e| {
        sys.close(started.fd);
        started.job.abandon();
        return e;
    };
    c.dns_job = started.job;
    c.peer_host = try it.alloc().dupe(u8, name);
    c.accept = try it.alloc().dupe(u8, try it.str(try value.newList(it.alloc(), prefix)));
    try event.watch(it, c.name);
    return .{ .str = how };
}

/// The lookups of `it` that wait: the hidden channels with a job.
fn countWaiting(it: *Interp) usize {
    var n: usize = 0;
    var vals = it.chans.table.iterator();
    while (vals.next()) |e| {
        const c = e.value_ptr.*;
        if (c.dns_job != null and c.kind != .socket) n += 1;
    }
    return n;
}

/// The checks of `name` before a query. Gives the queries to run, or null
/// when `found` has the addresses already. A name that the policy does
/// not allow is an error.
fn plan(it: *Interp, name: []const u8, only: ?u16, found: *std.ArrayList(sys.Addr)) Error!?dnsjob.Source {
    const host = sock.undot(name);
    const given = sys.parseAddr(name) != null;
    if (!given and !dns.validName(name)) return it.failCode("POSIX EINVAL {invalid argument}", "couldn't resolve \"{s}\": a name has letters, digits, hyphens, underscores, and dots", .{name});
    // The hosts file answers only for a name that a rule allows: its
    // names are data of the machine.
    if (given or std.ascii.eqlIgnoreCase(host, "localhost") or sock.lookupRule(it.hosts.net, host)) {
        try sys.resolve(it.alloc(), if (given) name else host, found);
        if (found.items.len > 0) return null;
    }
    const filter: dns.Filter = .{ .ctx = it, .ok = nameOk };
    if (it.hosts.net != .loopback) if (sock.sourceOf(it, name, filter, only)) |s| return s;
    return it.failCode("ZTCL NET DENIED", "couldn't resolve \"{s}\": the network policy does not allow the lookup", .{name});
}

fn nameOk(ctx: *const anyopaque, name: []const u8) bool {
    const it: *const Interp = @ptrCast(@alignCast(ctx));
    return sock.lookupRule(it.hosts.net, name);
}

/// The outcome of a lookup, with the addresses of the type `only`. The
/// hosts file and a literal can have the other type.
fn outcome(it: *Interp, name: []const u8, result: dns.Lookup, addrs: []const sys.Addr, only: ?u16) Error!Outcome {
    var out: std.ArrayList(Value) = .empty;
    if (result == .found) for (addrs) |x| {
        if (only) |k| if (x.v6 != (k == dns.type_aaaa)) continue;
        try out.append(it.alloc(), .{ .str = try sock.addrText(it, x) });
    };
    if (out.items.len > 0) return .{ .ok = try value.newList(it.alloc(), out.items) };
    const why: []const u8, const code: []const u8 = switch (result) {
        .found => .{ if (only == null) "the name has no address" else "the name has no address of the type", "ZTCL DNS NODATA" },
        .no_name => .{ "the name is unknown", "POSIX ENOENT {host is unknown}" },
        .timeout => .{ "the lookup timed out", "POSIX ETIMEDOUT {connection timed out}" },
        .no_server => .{ "no name server gave an answer", "POSIX EHOSTUNREACH {host is unreachable}" },
    };
    return .{ .fail = .{ .text = try std.fmt.allocPrint(it.alloc(), "couldn't resolve \"{s}\": {s}", .{ name, why }), .code = code } };
}

/// The outcome as the result of a command.
fn give(it: *Interp, o: Outcome) Error!Value {
    return switch (o) {
        .ok => |v| v,
        .fail => |f| it.failCode(f.code, "{s}", .{f.text}),
    };
}

/// Runs the script of a lookup that ended, for `chan.serve`: the prefix
/// with the name and `{ok LIST}` or `{error TEXT}`. The channel closes
/// before the script runs, and nothing reads `it` after it: the script
/// can delete its interpreter.
pub fn deliver(cur: *Interp, it: *Interp, c: *chan.Channel) Error!bool {
    const a = it.alloc();
    const j: *dnsjob.Job = @ptrCast(@alignCast(c.dns_job.?));
    const only: ?u16 = switch (j.source) {
        .client => |*cl| cl.conf.only,
        .system => |k| k,
    };
    const o = try outcome(it, c.peer_host, j.result, j.found(), only);
    const result = try value.newList(a, switch (o) {
        .ok => |v| &.{ .{ .str = "ok" }, v },
        .fail => |f| if (j.coded) &.{ .{ .str = "error" }, .{ .str = f.text }, .{ .str = f.code } } else &.{ .{ .str = "error" }, .{ .str = f.text } },
    });
    const words = try it.str(try value.newList(a, &.{ .{ .str = c.peer_host }, result }));
    const text = try std.fmt.allocPrint(a, "{s} {s}", .{ c.accept, words });
    chan.closeChan(it, c) catch {};
    _ = try event.runHandler(cur, it, text);
    return true;
}
