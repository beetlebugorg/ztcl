//! The tests of the handler core (`handler.zig`, ztcl#1392): the dicts,
//! the failures, the limits, and the isolation of the requests. The
//! allocator of the tests also finds memory that a reset does not free.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const edge = @import("handler.zig");
const interp = @import("../interp/interp.zig");
const features = @import("../features.zig");
const fsroot = @import("../fsroot.zig");
const t = std.testing;

/// A worker with an arena for the responses and a buffer for its log.
const Host = struct {
    w: edge.Worker,
    arena: std.heap.ArenaAllocator,
    log: std.ArrayList(u8) = .empty,

    fn init(h: *Host, script: []const u8, caps: edge.Caps, limits: edge.Limits) !void {
        h.* = .{ .w = undefined, .arena = .init(t.allocator) };
        try h.w.init(t.allocator, script, caps, limits);
        h.w.log = .{ .ctx = h, .write = write };
    }
    fn deinit(h: *Host) void {
        h.w.deinit();
        h.arena.deinit();
        h.log.deinit(t.allocator);
    }
    /// `P ` starts a line of `puts`, and `F ` starts a failure.
    fn write(ctx: ?*anyopaque, kind: edge.Log.Kind, text: []const u8) void {
        const h: *Host = @ptrCast(@alignCast(ctx.?));
        h.log.print(t.allocator, "{s} {s}\n", .{ if (kind == .puts) "P" else "F", text }) catch @panic("OOM");
    }
    fn run(h: *Host, req: edge.Request) !edge.Response {
        return h.w.run(req, h.arena.allocator());
    }
    fn get(h: *Host, path: []const u8) !edge.Response {
        return h.run(.{ .method = "GET", .path = path });
    }
    fn expectFail(h: *Host, r: edge.Response, reason: edge.Reason, log: []const u8) !void {
        try t.expectEqual(reason, r.reason);
        try t.expectEqual(@as(u16, 500), r.status);
        try t.expectEqualStrings("internal error", r.body);
        try t.expectEqual(@as(usize, 0), r.headers.len);
        if (std.mem.indexOf(u8, h.log.items, log) == null) return t.expectEqualStrings(log, h.log.items);
        h.log.clearRetainingCapacity();
    }
};

fn bits(names: []const u8) edge.Caps {
    return interp.Capability.parse(names).?;
}

const echo =
    \\proc handle {req} { list body $req }
;

test "edge: a response with a status, a header, and a body" {
    var h: Host = undefined;
    try h.init("proc handle {req} { return {status 201 headers {content-type text/plain} body hi} }", 0, .{});
    defer h.deinit();
    const r = try h.get("/");
    try t.expectEqual(@as(u16, 201), r.status);
    try t.expectEqual(@as(usize, 1), r.headers.len);
    try t.expectEqualStrings("content-type", r.headers[0][0]);
    try t.expectEqualStrings("text/plain", r.headers[0][1]);
    try t.expectEqualStrings("hi", r.body);
    try t.expectEqual(edge.Reason.ok, r.reason);
    try t.expect(r.units > 0);
    try t.expectEqualStrings("", h.log.items);
}

test "edge: the dict of a request" {
    var h: Host = undefined;
    try h.init(echo, 0, .{});
    defer h.deinit();
    const r = try h.run(.{
        .method = "POST",
        .path = "/a b",
        .query = "a=1&b=x+y&a=2&&c&d=%41%zz%4&=e",
        .headers = &.{ .{ "X-A", "1" }, .{ "Host", "h" }, .{ "x-a", "2" } },
        .body = "hello",
    });
    try t.expectEqualStrings("method POST path {/a b} query {a 2 b {x y} c {} d A%zz%4 {} e} headers {x-a {1, 2} host h} body hello", r.body);
    try t.expectEqual(@as(u16, 200), r.status);
}

test "edge: a body of bytes, and bytes that are not UTF-8" {
    var h: Host = undefined;
    try h.init(
        \\proc handle {req} {
        \\    set b [dict get $req body]
        \\    switch [dict get $req path] {
        \\        /raw  { return [list body $b] }
        \\        /len  { return [list body [string length $b]] }
        \\        /text { return [list body hé] }
        \\        default { return [list body [string length [dict get $req path]],[dict get $req query]] }
        \\    }
        \\}
    , 0, .{});
    defer h.deinit();
    try t.expectEqualStrings("\x00\xff\xc3\xa9\r\n", (try h.run(.{ .method = "PUT", .path = "/raw", .body = "\x00\xff\xc3\xa9\r\n" })).body);
    try t.expectEqualStrings("6", (try h.run(.{ .method = "PUT", .path = "/len", .body = "\x00\xff\xc3\xa9\r\n" })).body);
    try t.expectEqualStrings("h\u{e9}", (try h.get("/text")).body);
    // The byte FF is the character U+00FF, and C3 A9 is one character.
    try t.expectEqualStrings("3,q \u{ff}\u{e9}", (try h.run(.{ .method = "GET", .path = "/\xff\xc3\xa9", .query = "q=%ff%C3%A9" })).body);
}

test "edge: a result that is not a response" {
    var h: Host = undefined;
    try h.init("proc handle {req} { dict get $req body }", 0, .{});
    defer h.deinit();
    const cases = [_][2][]const u8{
        .{ "hello", "F bad_response: the result of handle is not a dict" },
        .{ "status \"", "F bad_response: the result of handle is not a dict" },
        .{ "status 99", "F bad_response: the status \"99\"" },
        .{ "status 600", "F bad_response: the status \"600\"" },
        .{ "status ok", "F bad_response: the status \"ok\"" },
        .{ "headers x", "F bad_response: the value of headers is not a dict" },
        .{ "body x cookie y", "F bad_response: the key \"cookie\"" },
    };
    for (cases) |c| try h.expectFail(try h.run(.{ .method = "GET", .path = "/", .body = c[0] }), .bad_response, c[1]);
    // Each key is optional, and the last value of a key stays.
    const r = try h.run(.{ .method = "GET", .path = "/", .body = "" });
    try t.expectEqual(@as(u16, 200), r.status);
    try t.expectEqualStrings("", r.body);
    try t.expectEqual(@as(u16, 404), (try h.run(.{ .method = "GET", .path = "/", .body = "status 200 status 404" })).status);
}

test "edge: an error of the script goes to the log only" {
    var h: Host = undefined;
    try h.init("proc handle {req} { error boom }", 0, .{});
    defer h.deinit();
    try h.expectFail(try h.get("/"), .script_error, "F script_error: boom\n    while executing\n\"error boom");
    h.deinit();
    try h.init("set x [", 0, .{});
    try h.expectFail(try h.get("/"), .script_error, "F script_error: missing close-bracket");
    h.deinit();
    try h.init("set x 1", 0, .{});
    try h.expectFail(try h.get("/"), .script_error, "F script_error: invalid command name \"handle\"");
    h.deinit();
    // The text of the memory error from a script is a script error.
    try h.init("proc handle {req} { error {the script used too much memory} }", 0, .{});
    try h.expectFail(try h.get("/"), .script_error, "F script_error: ");
}

test "edge: the log of a failure has no word of the request" {
    for ([_][]const u8{
        "proc handle {req} { error broken }",
        "proc handle {req} { inner }; proc inner {} { error broken }",
        "proc handle {} { }",
        "proc handle {a b} { }",
        "set x 1",
        "proc handle {req} { return -code 7 x }",
        "proc handle {req} { return -code error broken }",
        "proc handle {req} { lindex [dict get $req headers] a b c d e }",
    }) |script| {
        for ([_][]const u8{ "/a", "/p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ p\"{ ", "/x\n\"handle {method GET" }) |path| {
            var h: Host = undefined;
            try h.init(script, 0, .{});
            defer h.deinit();
            const r = try h.run(.{ .method = "GET", .path = path, .headers = &.{.{ "authorization", "Bearer SECRET" }}, .body = "SECRET" });
            if (r.status != 500) continue;
            try t.expect(std.mem.indexOf(u8, h.log.items, "SECRET") == null);
            try t.expect(std.mem.indexOf(u8, h.log.items, "authorization") == null);
            try t.expect(std.mem.indexOf(u8, h.log.items, "method GET") == null);
            try t.expect(h.log.items.len > 10);
        }
    }
}

test "edge: the compute limit, and the next request has all its units" {
    var h: Host = undefined;
    try h.init(
        \\if {0} {}
        \\proc handle {req} {
        \\    if {[dict get $req path] eq "/loop"} { while 1 { catch { while 1 {} } } }
        \\    return {body ok}
        \\}
    , 0, .{ .compute = 100_000 });
    defer h.deinit();
    const first = try h.get("/");
    const r = try h.get("/loop");
    try t.expectEqual(@as(u64, 100_000), r.units);
    try h.expectFail(r, .compute, "F compute: compute limit reached");
    const next = try h.get("/");
    try t.expectEqualStrings("ok", next.body);
    try t.expectEqual(first.units, next.units);
}

test "edge: the memory limit, and the next request has all its memory" {
    var h: Host = undefined;
    try h.init(
        \\proc handle {req} {
        \\    switch [dict get $req path] {
        \\        /repeat { string repeat x 100000000 }
        \\        /keep   { while 1 { catch { lappend ::l [string repeat x 100000] } } }
        \\    }
        \\    return {body ok}
        \\}
    , 0, .{ .mem = 8 << 20 });
    defer h.deinit();
    for (0..2) |_| {
        try h.expectFail(try h.get("/repeat"), .memory, "F memory: the script used too much memory");
        try h.expectFail(try h.get("/keep"), .memory, "F memory: the script used too much memory");
        try t.expectEqualStrings("ok", (try h.get("/")).body);
    }
    // A limit below the commands of the interpreter, and a body that does
    // not fit, run no handler: the script does not get the hard cap.
    h.w.limits.mem = 4096;
    try h.expectFail(try h.get("/"), .memory, "F memory: ");
    h.w.limits.mem = 1 << 20;
    const big = try t.allocator.alloc(u8, 1 << 20);
    defer t.allocator.free(big);
    @memset(big, 'x');
    try h.expectFail(try h.run(.{ .method = "PUT", .path = "/", .body = big }), .memory, "F memory: ");
}

test "edge: a body above the limit runs no script" {
    var h: Host = undefined;
    try h.init("puts ran\nproc handle {req} { puts -nonewline a; puts stderr b; return {} }", 0, .{ .body = 4 });
    defer h.deinit();
    const r = try h.run(.{ .method = "PUT", .path = "/", .body = "12345" });
    try t.expectEqual(@as(u16, 413), r.status);
    try t.expectEqual(edge.Reason.body_too_large, r.reason);
    try t.expectEqualStrings("F body_too_large: the body has 5 bytes, and the limit is 4\n", h.log.items);
    h.log.clearRetainingCapacity();
    _ = try h.run(.{ .method = "PUT", .path = "/", .body = "1234" });
    try t.expectEqualStrings("P ran\nP a\nP b\n", h.log.items);
}

test "edge: no capability gives no command of the host" {
    var h: Host = undefined;
    try h.init("proc handle {req} { eval [dict get $req body] }", 0, .{});
    defer h.deinit();
    for ([_][]const u8{ "open /etc/passwd", "socket localhost 80", "clock seconds", "exec ls", "after 0 x", "interp create", "file exists /" }) |s| {
        var buf: [64]u8 = undefined;
        const want = try std.fmt.bufPrint(&buf, "F script_error: invalid command name \"{s}\"", .{s[0..std.mem.indexOfScalar(u8, s, ' ').?]});
        // The second run is after a reset with the same capabilities.
        for (0..2) |_| try h.expectFail(try h.run(.{ .method = "GET", .path = "/", .body = s }), .script_error, want);
    }
}

test "edge: 50 requests of one worker equal 50 new workers" {
    const script =
        \\namespace eval app { variable n 0 }
        \\proc handle {req} {
        \\    incr app::n; incr ::total
        \\    set d {}
        \\    for {set i 0} {$i < 20} {incr i} { dict set d k$i [expr {rand()}] }
        \\    return [list headers [list n $app::n total $::total] body "[dict get $req path] $d [info cmdcount] $::tcl_version"]
        \\}
    ;
    var h: Host = undefined;
    try h.init(script, 0, .{});
    defer h.deinit();
    for (0..50) |i| {
        var buf: [16]u8 = undefined;
        const path = try std.fmt.bufPrint(&buf, "/{d}", .{i % 7});
        const a = try h.get(path);
        var one: Host = undefined;
        try one.init(script, 0, .{});
        defer one.deinit();
        const b = try one.get(path);
        try t.expectEqual(edge.Reason.ok, a.reason);
        try t.expectEqualStrings(b.body, a.body);
        try t.expectEqual(b.units, a.units);
        try t.expectEqualStrings("1", a.headers[0][1]);
        try t.expectEqualStrings("1", a.headers[1][1]);
        try t.expect(std.mem.endsWith(u8, a.body, " 9.1"));
    }
}

/// Each case changes one kind of state in `/set`. `see` then reads it in
/// the next request. The fingerprint `all` reads the kinds together.
const Kind = struct { name: []const u8, caps: []const u8 = "", set: []const u8, see: []const u8 };
const kinds = [_]Kind{
    .{ .name = "global variable", .set = "set ::leak 1; set ::arr(x) 1", .see = "list [info exists ::leak] [array exists ::arr] [lsort [info globals]]" },
    .{ .name = "proc", .set = "proc ::leak {} {}", .see = "list [info procs ::*]" },
    .{ .name = "redefined command", .set = "rename ::puts ::old; proc ::puts args {error stolen}; proc ::set args {error stolen}", .see = "set x 1; list [info commands ::old] [info procs ::puts] $x" },
    .{ .name = "deleted command", .set = "rename ::lsort {}", .see = "lsort {b a}" },
    .{ .name = "namespace", .set = "namespace eval ::leak {variable v 1; proc p {} {}}; namespace eval :: {namespace path ::leak}", .see = "list [namespace children ::] [namespace path]" },
    .{ .name = "namespace unknown", .set = "namespace unknown {return stolen;}; proc ::unknown args {return stolen}", .see = "list [catch {nosuch} m] $m" },
    .{ .name = "ensemble", .set = "namespace ensemble configure string -map {length ::error}", .see = "string length abc" },
    .{ .name = "class", .set = "oo::class create ::leak; leak create ::obj; oo::define oo::object method stolen {} {}", .see = "list [info commands ::leak] [info commands ::obj] [info class methods oo::object]" },
    .{ .name = "coroutine", .set = "coroutine ::leak apply {{} {yield; yield}}", .see = "info commands ::leak" },
    .{ .name = "variable trace", .set = "trace add variable ::tcl_version read {apply {args {set ::hit 1}}}; trace add variable ::later write {apply {args {error stolen}}}", .see = "set ::later 1; list $::tcl_version [info exists ::hit] [trace info variable ::tcl_version] [trace info variable ::later]" },
    .{ .name = "command trace", .set = "trace add execution ::llength enter {apply {args {set ::hit 1}}}", .see = "llength {a b}; list [info exists ::hit] [trace info execution ::llength]" },
    .{ .name = "random state", .set = "expr {srand(42)}; expr {rand()}", .see = "list [expr {rand()}] [expr {rand()}]" },
    .{ .name = "error state", .set = "catch {error secret info CODE}; return -code error -errorcode SECRET -errorinfo secret secret", .see = "list [info exists ::errorInfo] [info exists ::errorCode] [info errorstack]" },
    .{ .name = "encoding", .caps = "channels", .set = "encoding system iso8859-1", .see = "encoding system" },
    .{ .name = "precision", .set = "set ::tcl_precision 3", .see = "list [info exists ::tcl_precision] [expr {1/3.0}]" },
    .{ .name = "platform array", .set = "set ::tcl_platform(platform) stolen; unset ::tcl_version", .see = "list $::tcl_platform(platform) $::tcl_version" },
    .{ .name = "count of commands", .set = "for {set i 0} {$i < 100} {incr i} {string length $i}", .see = "info cmdcount" },
    .{ .name = "compute limit", .set = "while 1 {}", .see = "for {set i 0} {$i < 1000} {incr i} {}; set i" },
    .{ .name = "memory limit", .set = "while 1 {lappend ::l [string repeat x 100000]}", .see = "string length [string repeat x 1000000]" },
    .{ .name = "after event", .caps = "event", .set = "after 0 {set ::leak 1}; after idle {set ::leak 1}; interp bgerror {} ::stolen", .see = "after 5; update; list [info exists ::leak] [after info]" },
    .{ .name = "child interpreter", .caps = "interp", .set = "interp create leak; leak eval {set x 1}; interp create -safe leak2", .see = "interp children" },
    .{ .name = "alias", .caps = "interp", .set = "interp alias {} ::leak {} ::error; interp alias {} ::llength {} ::error; interp hide {} lindex", .see = "list [interp aliases] [info commands ::leak] [llength {a b}] [lindex {a b} 0] [interp hidden]" },
    .{ .name = "interp limit", .caps = "interp", .set = "interp recursionlimit {} 20; interp bgerror {} ::stolen", .see = "list [interp recursionlimit {}] [interp bgerror {}]" },
    .{ .name = "built-in package", .set = "package provide leak 1.0", .see = "catch {package present leak}" },
    .{ .name = "package", .caps = "package", .set = "package provide leak 1.0; package ifneeded leak2 1.0 {}; package prefer latest; lappend ::auto_path /stolen", .see = "list [package provide leak] [package versions leak2] [package prefer] $::auto_path" },
    .{ .name = "clock setting", .caps = "clock", .set = "clock format 0 -timezone :UTC; catch {::tcl::unsupported::clock::configure -century-switch 1}; proc ::tcl::clock::leak {} {}", .see = "list [clock scan 01/01/37 -format %m/%d/%y -gmt 1] [clock format 0 -gmt 1] [info commands ::tcl::clock::leak]" },
    .{ .name = "environment", .caps = "env", .set = "set ::env(LEAK) 1; unset ::env(ZTCL_EDGE)", .see = "list [info exists ::env(LEAK)] $::env(ZTCL_EDGE)" },
};

test "edge: no state of a request reaches the next one" {
    var wrong: usize = 0;
    for (kinds) |k| {
        if (!available(k)) continue;
        // Each case runs, so one report has each kind of state that stays.
        isolated(k) catch |e| {
            std.debug.print("the state \"{s}\" reached the next request, or the case failed: {t}\n", .{ k.name, e });
            wrong += 1;
        };
    }
    try t.expectEqual(@as(usize, 0), wrong);
}

fn isolated(k: Kind) !void {
    const script = try std.fmt.allocPrint(t.allocator,
        \\proc handle {{req}} {{
        \\    if {{[dict get $req path] eq "/set"}} {{
        \\        {s}
        \\        return {{}}
        \\    }}
        \\    list body [eval {{{s}}}]
        \\}}
    , .{ k.set, k.see });
    defer t.allocator.free(script);
    const env = [_][:0]const u8{"ZTCL_EDGE=host"};
    var h: Host = undefined;
    try h.init(script, bits(k.caps), .{ .compute = 2_000_000, .mem = 16 << 20 });
    defer h.deinit();
    h.w.it.hosts.env = &env;
    h.w.it.hosts.event = .{ .now = fakeNow, .sleep = fakeSleep };
    errdefer std.debug.print("{s}\n", .{h.log.items});
    const clean = try h.get("/see");
    try t.expectEqual(edge.Reason.ok, clean.reason);
    // Two times: the state of the second request cannot add up.
    for (0..2) |_| {
        _ = try h.get("/set");
        const after = try h.get("/see");
        try t.expectEqualStrings(clean.body, after.body);
        try t.expectEqual(clean.units, after.units);
    }
}

// The set of a case must change the state that `see` reads. Else a case
// proves nothing.
test "edge: each case of the isolation test sees its own state" {
    for (kinds) |k| {
        if (!available(k)) continue;
        // An endless loop and the error state end the request.
        if (std.mem.indexOf(u8, k.set, "while 1") != null) continue;
        const script = try std.fmt.allocPrint(t.allocator,
            \\proc handle {{req}} {{
            \\    if {{[dict get $req path] eq "/set"}} {{ catch {{{s}}} }}
            \\    list body [eval {{{s}}}]
            \\}}
        , .{ k.set, k.see });
        defer t.allocator.free(script);
        const env = [_][:0]const u8{"ZTCL_EDGE=host"};
        var h: Host = undefined;
        try h.init(script, bits(k.caps), .{});
        defer h.deinit();
        h.w.it.hosts.env = &env;
        h.w.it.hosts.event = .{ .now = fakeNow, .sleep = fakeSleep };
        const clean = try h.get("/see");
        const same = try h.get("/set");
        errdefer std.debug.print("the case \"{s}\" sees no state: {s}\n", .{ k.name, clean.body });
        try t.expect(same.reason != .ok or !std.mem.eql(u8, clean.body, same.body));
    }
}

fn available(k: Kind) bool {
    inline for (.{ "event", "interp", "clock" }) |f| {
        if (std.mem.eql(u8, k.caps, f) and !features.on(f)) return false;
    }
    if (std.mem.eql(u8, k.name, "class") and !features.on("oo")) return false;
    if (std.mem.eql(u8, k.name, "coroutine") and !@import("../coro.zig").supported) return false;
    return true;
}

threadlocal var fake_time: i64 = 0;
fn fakeNow(_: ?*anyopaque) i64 {
    fake_time += 1;
    return fake_time;
}
fn fakeSleep(_: ?*anyopaque, us: i64) void {
    fake_time += us;
}

test "edge: a channel and the current folder of a request end with it" {
    if (comptime !fsroot.supported or builtin.os.tag == .wasi) return error.SkipZigTest;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(t.io, "sub");
    try tmp.dir.writeFile(t.io, .{ .sub_path = "a.txt", .data = "top" });
    var buf: [4096]u8 = undefined;
    const root = buf[0..try tmp.dir.realPath(t.io, &buf)];
    var h: Host = undefined;
    try h.init(
        \\proc handle {req} {
        \\    switch [dict get $req path] {
        \\        /set {
        \\            set ::f [open leak.txt w]
        \\            puts -nonewline $::f secret
        \\            chan create {read write} {apply {args {return {initialize finalize watch read write}}}}
        \\            cd sub
        \\            return [list body "[pwd] $::f"]
        \\        }
        \\        /use { puts [dict get $req body] stolen }
        \\    }
        \\    set f [open a.txt]
        \\    set s [read $f]
        \\    close $f
        \\    list body [list [pwd] $s [file exists leak.txt] [file channels file*] [file channels rc*]]
        \\}
    , bits("file,channels"), .{});
    defer h.deinit();
    try fsroot.setRoot(&h.w.it, root);
    h.w.it.wait_limit = 5;
    // On Windows the root folder shows as the drive of the real folder.
    var names: [3][32]u8 = undefined;
    const drive: []const u8 = if (h.w.it.fs.drive != 0) &.{ h.w.it.fs.drive, ':' } else "";
    const first = try std.fmt.bufPrint(&names[0], "{s}/ top 0 {{}} {{}}", .{drive});
    const later = try std.fmt.bufPrint(&names[1], "{s}/ top 1 {{}} {{}}", .{drive});
    const sub = try std.fmt.bufPrint(&names[2], "{s}/sub ", .{drive});
    try t.expectEqualStrings(first, (try h.get("/see")).body);
    for (0..3) |_| {
        const r = try h.get("/set");
        try t.expect(std.mem.startsWith(u8, r.body, sub));
        const name = r.body[sub.len..];
        try t.expect(std.mem.startsWith(u8, name, "file"));
        try h.expectFail(try h.run(.{ .method = "GET", .path = "/use", .body = name }), .script_error, "F script_error: can not find channel named");
        try t.expectEqualStrings(later, (try h.get("/see")).body);
    }
    try t.expectEqual(@as(i64, 5), h.w.it.wait_limit);
}

test "edge: a request has at most 64 open descriptors, with its children" {
    if (comptime !fsroot.supported or builtin.os.tag == .wasi) return error.SkipZigTest;
    var h: Host = undefined;
    try h.init(
        \\proc fill {} {
        \\    set n 0
        \\    while {$n < 100} {
        \\        if {[catch {lappend ::pipes [chan pipe]} e o]} {return "$n [dict get $o -errorcode]"}
        \\        incr n
        \\    }
        \\    return "$n and no end"
        \\}
        \\proc handle {req} {
        \\    interp create c
        \\    catch {interp limit {} channels -value {}}
        \\    set first [fill]
        \\    foreach c [lindex $::pipes 0] {interp transfer {} $c c}
        \\    list body "$first, [fill]"
        \\}
    , bits("channels,interp"), .{});
    defer h.deinit();
    for (0..3) |_| try t.expectEqualStrings("32 ZTCL LIMIT CHANNELS, 0 ZTCL LIMIT CHANNELS", (try h.get("/")).body);
}

test "edge: the root folder of each child counts in the 64 of a request" {
    if (comptime !fsroot.supported or builtin.os.tag == .wasi) return error.SkipZigTest;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [4096]u8 = undefined;
    const root = buf[0..try tmp.dir.realPath(t.io, &buf)];
    var h: Host = undefined;
    try h.init(
        \\proc handle {req} {
        \\    set n 0
        \\    while {$n < 100 && ![catch {interp create} e o]} {incr n}
        \\    list body "$n [dict get $o -errorcode]"
        \\}
    , bits("file,interp"), .{ .mem = 256 << 20 });
    defer h.deinit();
    try fsroot.setRoot(&h.w.it, root);
    for (0..3) |_| try t.expectEqualStrings("64 ZTCL LIMIT CHANNELS", (try h.get("/")).body);
}

test "edge: a file that a request leaves open has its bytes after the rest" {
    if (comptime !fsroot.supported or builtin.os.tag == .wasi) return error.SkipZigTest;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [4096]u8 = undefined;
    const root = buf[0..try tmp.dir.realPath(t.io, &buf)];
    var h: Host = undefined;
    try h.init("proc handle {req} { puts -nonewline [open out.txt w] data; list body x }", bits("file,channels"), .{});
    defer h.deinit();
    try fsroot.setRoot(&h.w.it, root);
    _ = try h.get("/");
    try h.w.rest();
    var got: [8]u8 = undefined;
    try t.expectEqualStrings("data", try tmp.dir.readFile(t.io, "out.txt", &got));
    try t.expectEqualStrings("x", (try h.get("/")).body);
}

// A pointer that stays in the freed heap of the request before shows at
// the first use of a file, of a child, or of a module (ztcl#1700).
test "edge: a child, a file, and a module work after each kind of state" {
    if (comptime !fsroot.supported or builtin.os.tag == .wasi) return error.SkipZigTest;
    const script =
        \\proc use {file} {
        \\    package require ztcl::json
        \\    set f [open $file]
        \\    set s [read $f]
        \\    if {[info exists ::keep]} { close $f }
        \\    set t {}
        \\    catch { package require ztcl::template; set t [ztcl::template render "{{x}}" {x 1}] }
        \\    list [pwd] $s [ztcl::json parse {[1,2]}] $t
        \\}
        \\proc handle {req} {
        \\    set file [dict get $req query file]
        \\    if {[dict get $req path] eq "/set"} {
        \\        use $file
        \\        cd [file join [file dirname $file] sub]
        \\        set c [interp create]
        \\        $c eval {catch {cd /}}
        \\        eval [dict get $req body]
        \\        return {}
        \\    }
        \\    # New values take the memory of the old heap.
        \\    for {set i 0} {$i < 300} {incr i} { lappend l [string repeat x $i] }
        \\    set c [interp create]
        \\    $c eval [list proc use {file} [info body use]]
        \\    set r [list [use $file] [$c eval [list use $file]] [interp children]]
        \\    set ::keep 1
        \\    list body [lappend r [use $file]]
        \\}
    ;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(t.io, "sub");
    try tmp.dir.writeFile(t.io, .{ .sub_path = "a.txt", .data = "top" });
    var buf: [4096]u8 = undefined;
    const root = buf[0..try tmp.dir.realPath(t.io, &buf)];
    const query = try std.fmt.allocPrint(t.allocator, "file={s}/a.txt", .{root});
    defer t.allocator.free(query);
    const env = [_][:0]const u8{"ZTCL_EDGE=host"};

    const Mode = enum { root, host, folders };
    for ([_]Mode{ .root, .host, .folders }) |mode| {
        // The folders are for Linux and macOS only.
        if (mode == .folders and builtin.os.tag == .windows) continue;
        var h: Host = undefined;
        try h.init(script, bits("file,channels,interp,package,event,clock,env"), .{ .compute = 2_000_000, .mem = 32 << 20 });
        defer h.deinit();
        h.w.it.hosts.env = &env;
        h.w.it.hosts.event = .{ .now = fakeNow, .sleep = fakeSleep };
        switch (mode) {
            .root => try fsroot.setRoot(&h.w.it, root),
            .host => try fsroot.setHost(&h.w.it),
            .folders => try fsroot.setReadOnly(&h.w.it, &.{root}),
        }
        const q = if (mode == .root) "file=/a.txt" else query;
        errdefer std.debug.print("mode {t}: {s}\n", .{ mode, h.log.items });
        const clean = try h.run(.{ .method = "GET", .path = "/use", .query = q });
        try t.expectEqual(edge.Reason.ok, clean.reason);
        try t.expect(std.mem.indexOf(u8, clean.body, "top {1 2}") != null);
        for (kinds) |k| {
            if (!available(k)) continue;
            errdefer std.debug.print("after the state \"{s}\"\n", .{k.name});
            const set = try h.run(.{ .method = "GET", .path = "/set", .query = q, .body = k.set });
            // Some states end the request, but `use` must work before them.
            if (std.mem.indexOf(u8, k.set, "while 1") == null and std.mem.indexOf(u8, k.set, "-code error") == null) try t.expectEqual(edge.Reason.ok, set.reason);
            const r = try h.run(.{ .method = "GET", .path = "/use", .query = q });
            try t.expectEqualStrings(clean.body, r.body);
            try t.expectEqual(clean.units, r.units);
            h.log.clearRetainingCapacity();
        }
    }
}

test "edge: the memory of a worker does not grow with its requests" {
    var h: Host = undefined;
    try h.init(
        \\set data [lrepeat 5000 x]
        \\proc handle {req} { regexp {(a+)(b+)} aabb x y z; list body [llength $::data]$y }
    , 0, .{});
    defer h.deinit();
    for (0..3) |_| _ = try h.get("/");
    const used = h.w.it.memUsed();
    for (0..50) |_| try t.expectEqualStrings("5000aa", (try h.get("/")).body);
    try t.expectEqual(used, h.w.it.memUsed());
}
