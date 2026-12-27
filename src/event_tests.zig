//! Tests of the event loop of `event.zig` that need an interpreter. The
//! tests in `event.zig` itself use no interpreter, because the stub
//! library of C packages (`cext_stubs.zig`) compiles them too.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("interp/interp.zig");
const tcl = @import("ztcl.zig");
const testkit = @import("testkit.zig");
const tmpFolder = testkit.tmpFolder;
const removeFolder = testkit.removeFolder;
const bgNow = testkit.bgNow;
const bgSleep = testkit.bgSleep;
const Interp = interp.Interp;

test "event: vwait of a host that runs the events names the variable" {
    const tk = @import("testkit.zig");
    for ([_]bool{ false, true }) |nine| {
        var it: Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        if (nine) it.tcl = .v9_1;
        try it.allow(@backingInt(interp.Capability.event));
        it.hosts.event = .{ .now = tk.now, .sleep = null };
        try std.testing.expectEqualStrings("can't wait for variable \"y\": the host runs the events", try tk.eval(&it, "catch {vwait y} m; set m"));
    }
}

test "event: after with a time past the end of the clock is an error in Tcl 9 (#2383)" {
    const tk = @import("testkit.zig");
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.tcl = .v9_1;
    try it.allow(@backingInt(interp.Capability.event));
    it.hosts.event = .{ .now = tk.now, .sleep = null };
    // timer-12.9 of Tcl 9.1.
    try std.testing.expectEqualStrings("1 {time too far away} 0", try tk.eval(&it,
        \\set r [list [catch {after 9223372036854776 s {}} m] $m]
        \\lappend r [catch {after 10 {}}]
    ));
}

test "coroutine: a yield in a handler of vwait or update in a coroutine is an error, as in Tcl (ztcl#2383)" {
    const cap = interp.Capability;
    for ([_]interp.TclVersion{ .v8_6, .v9_1 }) |v| {
        var it: Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.allow(@backingInt(cap.event));
        @import("testkit.zig").clock = 0;
        @import("testkit.zig").fakeEvents(&it);
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings("1 {cannot yield: C stack busy} 1 {cannot yield: C stack busy}", try it.str(try it.eval(
            \\coroutine c apply {{} {
            \\    after 0 {set ::r [catch {yield} ::m]}
            \\    vwait ::r
            \\    after 0 {set ::r2 [catch {yieldto string cat x} ::m2]}
            \\    update
            \\    set ::out [list $::r $::m $::r2 $::m2]
            \\}}
            \\set ::out
        )));
    }
}

test "error: an error msg info in an after handler after a caught error at the global level has the line of its own error (ztcl#2383)" {
    const cap = interp.Capability;
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(cap.event));
    @import("testkit.zig").clock = 0;
    @import("testkit.zig").fakeEvents(&it);
    try std.testing.expectEqualStrings("    (\"foreach\" body line 1)", try it.str(try it.eval(
        \\uplevel #0 {
        \\
        \\    catch {error first}
        \\}
        \\after 0 {catch {foreach x 1 {error E EI}}; set ::done 1}
        \\vwait ::done
        \\lindex [split $::errorInfo "\n"] 1
    )));
}

/// Each read of this clock moves it, so the timer ends the wait of a
/// loop that uses no units.
const Tick = struct {
    var us: i64 = 0;
    fn now(_: ?*anyopaque) i64 {
        us += 100;
        return us;
    }
    fn sleep(_: ?*anyopaque, n: i64) void {
        us += n;
    }
};

test "event: a handler with no command uses compute units" {
    if (!@import("fileattr.zig").supported) return error.SkipZigTest;
    const tk = @import("testkit.zig");
    const cap = interp.Capability;
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(cap.event) | @backingInt(cap.channels) | @backingInt(cap.file));
    try @import("fsroot.zig").setHost(&it);
    it.hosts.event = .{ .now = Tick.now, .sleep = Tick.sleep };
    _ = try tk.eval(&it, try tk.own(it.alloc(), "set d [file join [pwd] .zig-cache ztcl-emptyhandler-test]; file mkdir $d; set f [open $d/f w+]; puts $f x; flush $f; seek $f 0"));
    defer tk.removeOwn("ztcl-emptyhandler-test");
    for ([_][]const u8{ "readable", "writable" }) |mode| {
        it.compute_limit = 1000;
        try it.setVar("mode", .{ .str = mode });
        try std.testing.expectError(error.TclError, it.eval("fileevent $f $mode { }; after 2000 {set done 1}; vwait done"));
        try std.testing.expectEqualStrings("compute limit reached", try it.str(it.result));
        it.compute_limit = std.math.maxInt(u64);
        _ = try tk.eval(&it, "fileevent $f $mode {}; foreach i [after info] {after cancel $i}");
    }
}

test "event: a limit callback that deletes the interp of a handler with no command" {
    if (!@import("fileattr.zig").supported) return error.SkipZigTest;
    const tk = @import("testkit.zig");
    const cap = interp.Capability;
    for ([_]bool{ false, true }) |own| {
        var it: Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        it.child_own_heap = own;
        try it.allow(@backingInt(cap.event) | @backingInt(cap.channels) | @backingInt(cap.file) | @backingInt(cap.interp));
        it.hosts.event = .{ .now = Tick.now, .sleep = Tick.sleep };
        try @import("fsroot.zig").setHost(&it);
        _ = try tk.eval(&it, try tk.own(it.alloc(), "set d [file join [pwd] .zig-cache ztcl-handlerlimit-test]; file mkdir $d; set f [open $d/f w+]; puts $f x; flush $f; seek $f 0"));
        defer tk.removeOwn("ztcl-handlerlimit-test");
        // The handlers of B use the units of A, which runs the loop.
        try std.testing.expectEqualStrings("0 done 0 1", try tk.eval(&it,
            \\set stops 0
            \\interp create A
            \\interp create {A B}
            \\interp transfer {} $f {A B}
            \\proc stop {} {
            \\    interp delete {A B}
            \\    interp limit A commands -value {} -command {}
            \\    interp eval A {after 0 {set r done}}
            \\    incr ::stops
            \\}
            \\interp eval {A B} [list fileevent $f readable { }]
            \\interp limit A commands -value [expr {[interp eval A {info cmdcount}] + 200}] -command stop
            \\list [catch {interp eval A {vwait r; set r}} m] $m [interp exists {A B}] $stops
        ));
    }
}

/// An interpreter with a child `k` that `die` in `k` deletes.
fn dyingChild(it: *Interp) !void {
    const C = interp.Capability;
    try it.allow(@backingInt(C.event) | @backingInt(C.interp));
    @import("testkit.zig").clock = 0;
    @import("testkit.zig").fakeEvents(it);
    _ = try it.eval("proc child {} {interp create k; interp alias k die {} interp delete k}; proc wait {} {after 50 {set ::done 1}; list [catch {vwait ::done} m] $m [interp exists k]}");
}

test "event: an event script that deletes its interpreter leaves the vwait of the parent" {
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try dyingChild(&it);
    const tk = @import("testkit.zig");
    try std.testing.expectEqualStrings("0 {} 0", try tk.eval(&it, "child; k eval {after 1 {die; set x 1}}; wait"));
    try std.testing.expectEqualStrings("0 {} 0", try tk.eval(&it, "child; k eval {after 1 {interp create d; d alias die die; d eval die; set x 1}}; wait"));
    if (@import("coro.zig").supported)
        try std.testing.expectEqualStrings("0 {} 0", try tk.eval(&it, "child; k eval {after 1 {coroutine c apply {{} {die; set x 1}}}}; wait"));
}

test "timer of Tcl 9.1: in, idle, cancel, info, sleep, and the errors" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.event) | @backingInt(cap.interp));
    testkit.clock = 0;
    testkit.fakeEvents(&it);
    try it.setTclVersion(.v8_6);
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("catch {timer in 1 ms x}")));
    try it.setTclVersion(.v9_1);
    try std.testing.expectEqualStrings("b a", try it.str(try it.eval("timer in 20 ms {set done 1}; timer in 2 ms {lappend l a}; timer in 1 ms {lappend l b}; vwait done; set l")));
    try std.testing.expectEqualStrings("1 {event \"nope\" doesn't exist}", try it.str(try it.eval("list [catch {timer info nope} m] $m")));
    try std.testing.expectEqualStrings("{x idle} 1 {}", try it.str(try it.eval("set id [timer idle x]; set i [timer info $id]; timer cancel $id; list $i [catch {timer cancel} m] [timer info]")));
    try std.testing.expectEqualStrings("{wrong # args: should be \"timer cancel id|script\"} {bad unit \"bla\": must be us, microseconds, milliseconds, ms, s, or seconds} {unknown or ambiguous subcommand \"x\": must be at, cancel, idle, in, info, or sleep}", try it.str(try it.eval("list [catch {timer cancel} a; set a] [catch {timer in 0 bla x} b; set b] [catch {timer x} c; set c]")));
    try std.testing.expectEqualStrings("monotonic", try it.str(try it.eval("lindex [timer info [timer in 1 s x]] 1")));
    try std.testing.expectEqualStrings("0", try it.str(try it.eval("timer sleep for 3; update; timer sleep for 1 us; llength [list]")));
}

test "the event loop runs timers and idle scripts in order" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.event) | @backingInt(cap.interp));
    _ = it.eval("after 10 {set x 1}") catch {};
    try std.testing.expectEqualStrings("the embedder gave no event clock", try it.str(it.result));
    testkit.clock = 0;
    testkit.fakeEvents(&it);
    try std.testing.expectEqualStrings("c a b", try it.str(try it.eval("after 20 {lappend l b; set done 1}; after 10 {lappend l a}; after idle {lappend l c}; vwait done; set l")));
    // The clock of the test moved only through the sleep callback.
    try std.testing.expectEqual(@as(i64, 20_000), testkit.clock);
    try std.testing.expectEqualStrings("can't wait for variable \"never\": would wait forever", try it.str(try it.eval("catch {vwait never} m; set m")));
    try std.testing.expectEqualStrings("1 {}", try it.str(try it.eval("set id [after 5 {set y 1}]; set n [llength [after info]]; after cancel $id; list $n [after info]")));
    try std.testing.expectEqualStrings("boom", try it.str(try it.eval("proc bgerror {m} {set ::got $m}; after 0 {error boom}; vwait got; set got")));
    // A child uses the loop of its parent, and its events end with it.
    try std.testing.expectEqualStrings("2 0", try it.str(try it.eval("interp create c; c eval {after 1 {set z 2}}; update; after 1; update; set r [c eval {set z}]; c eval {after 1000 {set q 1}}; interp delete c; list $r [llength [after info]]")));
    try std.testing.expectEqualStrings("{} {}", try it.str(try it.eval("interp create -safe s; list [s eval {info commands socket}] [s eval {info commands exec}]")));
    // An event script and an error handler can delete their interpreter.
    try std.testing.expectEqualStrings("0", try it.str(try it.eval("interp create d; interp alias d kill {} interp delete d; d eval {after 0 kill; after 0 {set never 1}}; update; interp exists d")));
    try std.testing.expectEqualStrings("0", try it.str(try it.eval("interp create e; interp alias e kill {} interp delete e; e eval {proc bgerror {m} {kill}; after 0 {error x}}; update; update; interp exists e")));
    // After a failed bgerror, the hidden one sees the errorCode of the
    // background error (event-7.7).
    try std.testing.expectEqualStrings("foo NONE", try it.str(try it.eval("set ::r {}; interp create -safe h; h alias result ::lappend ::r; h eval {proc bgerror m {result $m $::errorCode}}; h hide bgerror; h eval {proc bgerror m {error bar soom baz}}; h eval {after 0 error foo}; update; interp delete h; set ::r")));
    // A long delay does not overflow.
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("set id [after 99999999999999 {set z 1}]; after cancel $id; llength [list $id]")));
}

test "a background error with a code that is not ok keeps the result and the line of the event" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.event) | @backingInt(cap.interp));
    testkit.fakeEvents(&it);
    // The message of the handler is the code, and the error trace has
    // the result of the script and the line of the event, as in Tcl.
    try std.testing.expectEqualStrings(
        "command returned bad code: 2W\n    (\"after\" script)",
        try it.str(try it.eval("proc bgerror {m} {set ::got $m}; after 0 {return -code 7 W}; vwait got; set ::errorInfo")),
    );
    try std.testing.expectEqualStrings(
        "invoked \"break\" outside of a loopRES\n    (\"after\" script)",
        try it.str(try it.eval("proc bgerror {m} {set ::got $m}; after 0 {return -level 0 -code break RES}; vwait got; set ::errorInfo")),
    );
}

test "after cancel by script removes the newest match, and after info orders by id (tclsh 8.6.16)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.event));
    testkit.clock = 0;
    testkit.fakeEvents(&it);
    // Tcl keeps one list of handlers, newest first, so cancel takes the
    // newest match and info gives the ids in that order.
    try std.testing.expectEqualStrings(
        "{after#2 after#1 after#0} {after#2 after#0} after#0",
        try it.str(try it.eval(
            \\set a [after idle {set s 1}]
            \\set b [after 100000 {set s 1}]
            \\set c [after 100000 {set s 2}]
            \\set before [after info]
            \\after cancel {set s 1}
            \\set after1 [after info]
            \\after cancel {set s 2}
            \\set after2 [after info]
            \\list $before $after1 $after2
        )),
    );
}

test "vwait returns after each handler that sets its variable, as Tcl_DoOneEvent" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    const dir = try tmpFolder(&name, "vwait");
    defer removeFolder(dir);
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file) | @backingInt(cap.event));
    try tcl.fsroot.setHost(&it);
    testkit.clock = 0;
    testkit.fakeEvents(&it);
    // A file is always readable, so the three handlers are ready at the
    // first check: each vwait ends after one of them.
    const script = try std.fmt.allocPrint(it.alloc(),
        \\set p {{{s}/data}}
        \\close [open $p w]
        \\proc hit i {{fileevent $::f($i) readable {{}}; set ::x $i}}
        \\foreach i {{1 2 3}} {{set f($i) [open $p]; fileevent $f($i) readable [list hit $i]}}
        \\set r {{}}
        \\foreach i {{1 2 3}} {{vwait x; lappend r $x}}
        \\foreach i {{1 2 3}} {{close $f($i)}}
        \\set r
    , .{dir});
    try std.testing.expectEqualStrings("1 2 3", try it.str(try it.eval(script)));
}

test "background error with no event capability: bgerror runs (ztk#1545)" {
    // A callback of another capability, such as the accept command of
    // `socket -server`, can fail with no `::tcl::Bgerror`.
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try std.testing.expect(it.findCommand("::tcl::Bgerror") == null);
    it.hosts.event = .{ .now = bgNow, .sleep = bgSleep };
    _ = try it.eval("proc bgerror {m} {set ::got [list $m $::errorCode]}");
    const c = try @import("cmds.zig").runCaught(&it, it.scriptOfText("error boom {} {X Y}"));
    try tcl.event.background(&it, c);
    _ = try tcl.event.doOne(&it, false, false);
    try std.testing.expectEqualStrings("boom {X Y}", try it.str(try it.eval("set ::got")));
}

test "background error with no bgerror goes to the stderr of the embedder (event-7.5)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.hosts.event = .{ .now = bgNow, .sleep = bgSleep };
    var outs: [2]std.ArrayList(u8) = .{ .empty, .empty };
    defer for (&outs) |*o| o.deinit(std.testing.allocator);
    const W = struct {
        fn out(ctx: ?*anyopaque, b: []const u8) void {
            const l: *std.ArrayList(u8) = @ptrCast(@alignCast(ctx.?));
            l.appendSlice(std.testing.allocator, b) catch {};
        }
    };
    it.output = .{ .ctx = &outs[0], .write = W.out, .err = W.out, .err_ctx = &outs[1] };
    const c = try @import("cmds.zig").runCaught(&it, it.scriptOfText("error hello"));
    try tcl.event.background(&it, c);
    _ = try tcl.event.doOne(&it, false, false);
    try std.testing.expectEqualStrings("", outs[0].items);
    try std.testing.expect(std.mem.startsWith(u8, outs[1].items, "hello\n"));
}

test "a background error of a safe child writes nothing (#2584)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.event));
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    testkit.clock = 0;
    testkit.fakeEvents(&it);
    var outs: [2]std.ArrayList(u8) = .{ .empty, .empty };
    defer for (&outs) |*o| o.deinit(std.testing.allocator);
    const W = struct {
        fn out(ctx: ?*anyopaque, b: []const u8) void {
            const l: *std.ArrayList(u8) = @ptrCast(@alignCast(ctx.?));
            l.appendSlice(std.testing.allocator, b) catch {};
        }
    };
    it.output = .{ .ctx = &outs[0], .write = W.out, .err = W.out, .err_ctx = &outs[1] };
    // No bgerror, and one that fails, as in tclsh 8.6.16.
    _ = try it.eval("interp create -safe c; c eval {after 0 {error boom}}; update; c eval {proc bgerror m {error worse}; after 0 {error boom}}; update");
    try std.testing.expectEqualStrings("", outs[1].items);
    // A child that is not safe still writes.
    _ = try it.eval("interp create d; d eval {after 0 {error loud}}; update");
    try std.testing.expect(std.mem.startsWith(u8, outs[1].items, "loud\n"));
}

test "vwait of 9.1 takes the options of TIP 455" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.event));
    testkit.clock = 0;
    testkit.fakeEvents(&it);
    try it.setTclVersion(.v9_1);
    const cases = [_][2][]const u8{
        .{ "after 5 {set ::a 1}; vwait -timeout 100 ::a", "95" },
        .{ "vwait -timeout 10 ::never", "-1" },
        .{ "after 5 {set ::b 1}; after 7 {set ::c 1}; vwait -extended -all -timeout 100 ::c ::b", "variable ::b variable ::c timeleft 93" },
        .{ "after 5 {set ::d 1}; vwait -extended -variable ::d", "variable ::d" },
        // Two variables set in one pass of the loop come in the order of
        // their sets, not in the order of the arguments (ztcl#2380).
        .{ "after 0 {set ::p 1}; after 0 {set ::q 1}; vwait -extended -all ::q ::p", "variable ::p variable ::q" },
        .{ "after 0 {set ::q 2; set ::p 2}; vwait -extended -all ::p ::q", "variable ::q variable ::p" },
        // With no -all, each variable of the pass that ends the wait, as
        // in Tcl 9.1.
        .{ "after 0 {set ::q 3; set ::p 3}; vwait -extended ::p ::q", "variable ::q variable ::p" },
        .{ "after idle {set ::e 1}; vwait -noidleevents -timeout 3 ::e", "-1" },
        .{ "update; set ::e", "1" },
        .{ "vwait -extended -timeout 0", "" },
        .{ "catch {vwait -all -timeout 5} m; list $m $::errorCode", "{} NONE" },
        .{ "catch {vwait -timeout -1 ::x} m; list $m $::errorCode", "{timeout must be positive} {TCL EVENT NEGTIME}" },
        .{ "catch {vwait -notimerevents -timeout 5 ::x} m; set ::errorCode", "TCL EVENT NO_TIME" },
        .{ "catch {vwait -nofileevents -notimerevents -noidleevents -nowindowevents ::x} m; set ::errorCode", "TCL EVENT NO_SOURCES" },
        .{ "catch {vwait -no ::x} m; set ::errorCode", "TCL LOOKUP INDEX option -no" },
        // An option with no value after it is a name.
        .{ "after 1 {set ::-timeout 1}; vwait -timeout", "" },
    };
    for (cases) |c| try std.testing.expectEqualStrings(c[1], try it.str(try it.eval(c[0])));
    try it.setTclVersion(.v8_6);
    try std.testing.expectError(error.TclError, it.eval("vwait -timeout 1 ::x"));
}

test "vwait of 9.1 runs the step of the host in place of the loop of ztcl" {
    const Host = struct {
        var steps: u32 = 0;
        fn step(_: ?*anyopaque, x: *tcl.Interp) tcl.Error!bool {
            steps += 1;
            if (steps == 3) _ = try x.eval("set ::x 1");
            return true;
        }
    };
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.event));
    try it.setTclVersion(.v9_1);
    it.hosts.event = .{ .now = bgNow, .sleep = bgSleep, .step = Host.step };
    try std.testing.expectEqualStrings("variable x", try it.str(try it.eval("vwait -extended x")));
    try std.testing.expectEqual(@as(u32, 3), Host.steps);
}

test "the handler of interp bgerror gets the result and the line of the event (#2599)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.event) | @backingInt(cap.interp));
    testkit.fakeEvents(&it);
    // The text of the code is the work of the default handler alone.
    try std.testing.expectEqualStrings(
        "W 7 {W\n    (\"after\" script)} 1",
        try it.str(try it.eval("proc bg {m o} {set ::got [list $m [dict get $o -code] [dict get $o -errorinfo] [expr {[dict get $o -errorinfo] eq $::errorInfo}]]}; interp bgerror {} bg; after 0 {return -code 7 W}; vwait got; set got")),
    );
}

test "timers run in the order of their time, whatever goes in between" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.event) | @backingInt(cap.interp));
    testkit.clock = 0;
    testkit.fakeEvents(&it);
    // 500 timers with 40 times. A third of them goes before it runs, and
    // the timers of a child go with the child.
    try std.testing.expectEqualStrings("1 0 333", try it.str(try it.eval(
        \\interp create c
        \\set got {}; set want {}; set d 7; set ids {}
        \\for {set i 0} {$i < 500} {incr i} {
        \\    set d [expr {($d * 31 + 11) % 40}]
        \\    lappend ids [after $d [list lappend got $d $i]] $d $i
        \\    if {$i % 5 == 0} {c eval [list after $d {set never 1}]}
        \\}
        \\foreach {id d i} $ids {
        \\    if {$i % 3 == 0} {after cancel $id} else {lappend want [list $d $i]}
        \\}
        \\interp delete c
        \\after 100 {set done 1}
        \\vwait done
        \\list [expr {$got eq [concat {*}[lsort -integer -index 0 $want]]}] [llength [after info]] [expr {[llength $got] / 2}]
    )));
    // `after info` gives the newest first, not the order of the times.
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("set a [after 30 x]; set b [after 10 y]; set c [after 20 z]; expr {[after info] eq [list $c $b $a]}")));
}

test "after cancel of an id reads no scripts, and a script that looks like an id still wins" {
    const event = @import("event.zig");
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.event));
    testkit.clock = 0;
    testkit.fakeEvents(&it);
    // 300 timers wait. The cancel of 100 ids reads the scripts of no timer.
    _ = try it.eval("for {set i 0} {$i < 300} {incr i} {lappend ids [after 1000 [list set x $i]]}");
    event.cancel_test.reads = 0;
    try std.testing.expectEqualStrings("200", try it.str(try it.eval("foreach id [lrange $ids 100 199] {after cancel $id}; llength [after info]")));
    try std.testing.expectEqual(@as(usize, 0), event.cancel_test.reads);
    // An id that names no timer is nothing, as before.
    try std.testing.expectEqualStrings("200", try it.str(try it.eval("after cancel after#999999; after cancel [lindex $ids 150]; llength [after info]")));
    try std.testing.expectEqual(@as(usize, 0), event.cancel_test.reads);
    // The cancel of a script reads the scripts, as before.
    try std.testing.expectEqualStrings("199", try it.str(try it.eval("after cancel set x 7; llength [after info]")));
    try std.testing.expectEqual(@as(usize, 1), event.cancel_test.reads);
    // A script wins over an id, as in Tcl: the script of `b` is the id of
    // `a`, so the cancel of that text takes `b` and leaves `a`.
    try std.testing.expectEqualStrings("0 1", try it.str(try it.eval(
        \\set a [after 1000 {set a_ran 1}]
        \\set b [after 1000 $a]
        \\after cancel $a
        \\list [expr {$b in [after info]}] [expr {$a in [after info]}]
    )));
    try std.testing.expectEqual(@as(usize, 2), event.cancel_test.reads);
    // With no such script left, the cancel of an id reads nothing again.
    try std.testing.expectEqualStrings("199", try it.str(try it.eval("after cancel $a; llength [after info]")));
    try std.testing.expectEqual(@as(usize, 2), event.cancel_test.reads);
    // A script that looks like an id and runs is counted out too.
    try std.testing.expectEqualStrings("198", try it.str(try it.eval("set c [after 1 {set c_ran 1}]; after 2 after#0; after 5 {set done 1}; catch {vwait done}; after cancel [lindex $ids 0]; llength [after info]")));
    try std.testing.expectEqual(@as(usize, 2), event.cancel_test.reads);
}

test "a limit or a cancel of a child ends its own event script, and not the loop of its parent" {
    const cap = interp.Capability;
    for ([_]bool{ false, true }) |own_heap| {
        var it: Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        it.child_own_heap = own_heap;
        it.mem_limit = 200 << 20;
        try it.allow(@backingInt(cap.event) | @backingInt(cap.interp) | @backingInt(cap.clock));
        const clock = struct {
            fn now(_: ?*anyopaque) i64 {
                return @intCast(@divFloor(std.Io.Clock.real.now(std.testing.io).toNanoseconds(), 1000));
            }
            fn sleep(_: ?*anyopaque, us: i64) void {
                std.testing.io.sleep(.fromMicroseconds(us), .awake) catch {};
            }
        };
        it.hosts.event = .{ .now = clock.now, .sleep = clock.sleep };
        it.hosts.clock = .{ .now = clock.now };
        try std.testing.expectEqualStrings("{0 1} {0 1} {0 1} {0 1 {eval unwound}} {0 1}", try it.str(try it.eval(
            \\proc loop {} {set ::w 0; after 200 {set ::w 1}; list [catch {vwait ::w} m] $::w}
            \\set out {}
            \\set end [expr {[clock milliseconds] + 260}]
            \\foreach lim [list {commands -value 300} [list time -seconds [expr {$end / 1000}] -milliseconds [expr {$end % 1000}]] {memory -value 4000000}] {
            \\    interp create -safe k; interp limit k {*}$lim
            \\    k eval [expr {[lindex $lim 0] eq "memory" ? {after 0 {string length [string repeat x 190000000]}} : {after 0 {while 1 {incr i}}}}]
            \\    lappend out [loop]; interp delete k
            \\}
            \\# The child gets the error of its cancel, and works after it.
            \\interp create k; k eval {proc bgerror m {set ::bg $m}; proc f {} {interp cancel -unwind; while 1 {incr i}}; after 0 f}
            \\lappend out [concat [loop] [list [k eval {set bg}]]]; interp delete k
            \\# The loop of a child, and the limit of its brother.
            \\interp create k; interp create -safe j; interp limit j commands -value 300; j eval {after 0 {while 1 {incr i}}}
            \\lappend out [list [catch {k eval {after 30 {set w 1}; vwait w; set w}} m] $m]
        )));
        // The limit of the interpreter that runs the loop, or of one above
        // it, still ends the loop.
        try std.testing.expectEqualStrings("{1 {command count limit exceeded}} {1 {command count limit exceeded}}", try it.str(try it.eval(
            \\set out {}; interp delete k; interp delete j
            \\foreach s {{after 0 {while 1 {incr i}}; vwait never} {interp create g; g eval {after 0 {while 1 {incr i}}; vwait never}}} {
            \\    interp create k; interp limit k commands -value 500
            \\    lappend out [list [catch {k eval $s} m] $m]; interp delete k
            \\}
            \\set out
        )));
        // The compute limit of the embedder counts for all of them.
        it.compute_limit = 100000;
        try std.testing.expectError(error.TclError, it.eval("interp create k; k eval {after 0 {while 1 {incr i}}}; vwait never"));
        try std.testing.expectEqualStrings("compute limit reached", try it.str(it.result));
    }
}
