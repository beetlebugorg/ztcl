//! Tests of the meters of ztcl#243 (`meter.zig`, `metercmd.zig`).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const thread = tcl.thread;
const testing = std.testing;
const Cap = tcl.interp.Capability;

fn host(it: *tcl.Interp, jit: bool) !void {
    try it.init(testing.allocator);
    errdefer it.deinit();
    if (!jit) it.disableJit();
    try it.allow(@backingInt(Cap.thread) | @backingInt(Cap.meter) | @backingInt(Cap.interp) | @backingInt(Cap.channels));
}

fn evalStr(it: *tcl.Interp, s: []const u8) ![]const u8 {
    const v = it.eval(s) catch |e| {
        std.debug.print("error: {s}\n", .{it.str(it.result) catch "?"});
        return e;
    };
    return it.str(v);
}

fn evalInt(it: *tcl.Interp, s: []const u8) !i64 {
    return std.fmt.parseInt(i64, try evalStr(it, s), 10);
}

const work =
    \\proc fib n { if {$n < 2} { return $n }; expr {[fib [expr {$n - 1}]] + [fib [expr {$n - 2}]]} }
    \\set s 0
    \\for {set i 0} {$i < 2000} {incr i} { incr s [expr {$i % 7}] }
    \\fib 15
;

test "the default interpreter has no ztcl::meter" {
    var it: tcl.Interp = undefined;
    try it.init(testing.allocator);
    defer it.deinit();
    try testing.expect(it.findCommand("ztcl::meter") == null);
}

test "ztcl::meter run counts the same units on each run" {
    var it: tcl.Interp = undefined;
    try host(&it, true);
    defer it.deinit();
    _ = try evalStr(&it, "ztcl::meter create m -tenant acme");
    const s = try std.fmt.allocPrint(testing.allocator, "ztcl::meter run m {{{s}}}", .{work});
    defer testing.allocator.free(s);
    _ = try evalStr(&it, s);
    const one = try evalInt(&it, "dict get [ztcl::meter get m] units");
    try testing.expect(one > 1000);
    _ = try evalStr(&it, s);
    try testing.expectEqual(2 * one, try evalInt(&it, "dict get [ztcl::meter get m] units"));
    _ = try evalStr(&it, "ztcl::meter reset m");
    try testing.expectEqual(@as(i64, 0), try evalInt(&it, "dict get [ztcl::meter get m] units"));
    try testing.expectEqualStrings("m", try evalStr(&it, "ztcl::meter list"));
}

fn threadUnits(jit: bool) !i64 {
    if (!thread.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it, jit);
    defer it.deinit();
    const s = try std.fmt.allocPrint(testing.allocator, "set t [thread::create -joinable -meter job {{{s}}}]; thread::join $t; dict get [ztcl::meter get job] units", .{work});
    defer testing.allocator.free(s);
    const n = try evalInt(&it, s);
    try testing.expectEqual(@as(i64, 1), try evalInt(&it, "dict get [ztcl::meter get job] threads interp"));
    try testing.expect(try evalInt(&it, "dict get [ztcl::meter get job] mem_peak") > 0);
    return n;
}

test "a thread counts the same units with the JIT on and off" {
    const on = try threadUnits(true);
    const off = try threadUnits(false);
    try testing.expect(on > 1000);
    try testing.expectEqual(on, off);
}

test "the units of a thread do not depend on the capabilities of its creator" {
    if (!thread.supported) return error.SkipZigTest;
    const base = @backingInt(Cap.thread) | @backingInt(Cap.meter);
    const sets = [_]u32{ base, base | @backingInt(Cap.clock), base | @backingInt(Cap.clock) | @backingInt(Cap.package), base | @backingInt(Cap.clock) | @backingInt(Cap.package) | @backingInt(Cap.event) | @backingInt(Cap.interp) | @backingInt(Cap.channels) };
    var first: ?i64 = null;
    for (sets) |caps| {
        for ([_]bool{ true, false }) |jit| {
            var it: tcl.Interp = undefined;
            try it.init(testing.allocator);
            defer it.deinit();
            if (!jit) it.disableJit();
            try it.allow(caps);
            const s = try std.fmt.allocPrint(testing.allocator, "set t [thread::create -joinable -meter job {{{s}}}]; thread::join $t; dict get [ztcl::meter get job] units", .{work});
            defer testing.allocator.free(s);
            const n = try evalInt(&it, s);
            if (first) |f| try testing.expectEqual(f, n) else first = n;
        }
    }
    // The setup of a capability in the interpreter itself uses no units.
    var it: tcl.Interp = undefined;
    try it.init(testing.allocator);
    defer it.deinit();
    it.compute_limit = 1000;
    try it.allow(@backingInt(Cap.clock) | @backingInt(Cap.package));
    try testing.expectEqual(@as(u64, 1000), it.compute_limit);
}

test "a budget ends a thread with the compute limit" {
    if (!thread.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it, true);
    defer it.deinit();
    _ = try evalStr(&it, "ztcl::meter create b -budget 5000");
    _ = try evalStr(&it, "set t [thread::create -joinable -meter b {while 1 {incr x}}]; thread::join $t");
    try testing.expectEqual(@as(i64, 5000), try evalInt(&it, "dict get [ztcl::meter get b] units"));
    try testing.expectEqual(@as(i64, 0), try evalInt(&it, "dict get [ztcl::meter get b] left"));
    // A new thread on the spent budget gets no units.
    _ = try evalStr(&it, "set t [thread::create -joinable -meter b {set y 1}]; thread::join $t");
    try testing.expectEqual(@as(i64, 5000), try evalInt(&it, "dict get [ztcl::meter get b] units"));
    // ztcl::meter run gives the compute-limit error, and the caller goes on.
    try testing.expectEqualStrings("compute limit reached", try evalStr(&it, "catch {ztcl::meter run b {set z 1}} msg; set msg"));
}

test "thread::create -compute caps the units of a thread" {
    if (!thread.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it, true);
    defer it.deinit();
    _ = try evalStr(&it, "set t [thread::create -joinable -meter c -compute 700 {while 1 {incr x}}]; thread::join $t");
    try testing.expectEqual(@as(i64, 700), try evalInt(&it, "dict get [ztcl::meter get c] units"));
}

test "a child interpreter counts in its meter" {
    var it: tcl.Interp = undefined;
    try host(&it, true);
    defer it.deinit();
    _ = try evalStr(&it, "interp create -meter kid k; k eval {set a 1; set b 2; set c 3}");
    const n = try evalInt(&it, "dict get [ztcl::meter get kid] units");
    try testing.expect(n >= 3 and n < 20);
    _ = try evalStr(&it, "k eval {set d 4}");
    try testing.expect(try evalInt(&it, "dict get [ztcl::meter get kid] units") > n);
}

test "the meter counts the bytes of a pipe" {
    var it: tcl.Interp = undefined;
    try host(&it, true);
    defer it.deinit();
    _ = try evalStr(&it, "ztcl::meter create io");
    _ = try evalStr(&it,
        \\ztcl::meter run io {
        \\    lassign [chan pipe] r w
        \\    puts -nonewline $w hello; flush $w
        \\    read $r 5
        \\    close $w; close $r
        \\}
    );
    try testing.expectEqual(@as(i64, 5), try evalInt(&it, "dict get [ztcl::meter get io] io pipe write"));
    try testing.expectEqual(@as(i64, 5), try evalInt(&it, "dict get [ztcl::meter get io] io pipe read"));
}

test "a signed record verifies, and a changed one does not" {
    var it: tcl.Interp = undefined;
    try host(&it, true);
    defer it.deinit();
    _ = try evalStr(&it,
        \\ztcl::meter create r -tenant acme
        \\ztcl::meter run r {set x 1}
        \\set seed [string repeat 07 32]
        \\set rec [ztcl::meter record r -script {set x 1} -key $seed]
        \\set pk [ztcl::meter pubkey $seed]
    );
    try testing.expectEqualStrings("1", try evalStr(&it, "ztcl::meter verify $rec $pk"));
    try testing.expectEqualStrings("0", try evalStr(&it, "ztcl::meter verify [string map {acme acmf} $rec] $pk"));
    try testing.expect(std.mem.indexOf(u8, try evalStr(&it, "set rec"), "\"tenant\":\"acme\"") != null);
    // A host key signs with -sign, and the script never sees the key.
    try testing.expectError(error.TclError, it.eval("ztcl::meter record r -sign"));
}

test "the default interpreter has no ztcl::gc" {
    var it: tcl.Interp = undefined;
    try it.init(testing.allocator);
    defer it.deinit();
    try testing.expect(it.findCommand("ztcl::gc") == null);
}

test "ztcl::gc stats counts a collection, and reset starts the counts again" {
    if (!tcl.gc.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it, false);
    defer it.deinit();
    // 60 MB of garbage: collections at the safe points of the bytecode,
    // also in a precise build, where `ztcl::gc collect` in a native
    // command runs none.
    _ = try evalStr(&it, "for {set i 0} {$i < 300000} {incr i} {set s [string repeat x 200]}; ztcl::gc collect");
    try testing.expect(try evalInt(&it, "dict get [ztcl::gc stats] collections") >= 1);
    try testing.expect(try evalInt(&it, "dict get [ztcl::gc stats] allocated") > 40_000_000);
    try testing.expect(try evalInt(&it, "dict get [ztcl::gc stats] freed") > 20_000_000);
    try testing.expect(try evalInt(&it, "dict get [ztcl::gc stats] gc_ns") > 0);
    try testing.expectEqualStrings("1", try evalStr(&it, "set s [ztcl::gc stats]; expr {[dict get $s pause_max_ns] >= [dict get $s pause_p99_ns] && [dict get $s pause_p99_ns] >= [dict get $s pause_p50_ns] && [dict get $s heap_peak] >= [dict get $s heap_bytes] && [dict get $s mark_ns] + [dict get $s sweep_ns] <= [dict get $s gc_ns]}"));
    try testing.expectEqualStrings("20", try evalStr(&it, "dict size [ztcl::gc stats]"));
    _ = try evalStr(&it, "ztcl::gc reset");
    try testing.expectEqual(@as(i64, 0), try evalInt(&it, "dict get [ztcl::gc stats] collections"));
    try testing.expectEqual(@as(i64, 0), try evalInt(&it, "dict get [ztcl::gc stats] freed"));
    try testing.expectEqualStrings("wrong # args: should be \"ztcl::gc stats|collect|reset\"", try evalStr(&it, "catch {ztcl::gc} m; set m"));
    try testing.expectEqualStrings("unknown or ambiguous subcommand \"x\": must be collect, reset, or stats", try evalStr(&it, "catch {ztcl::gc x} m; set m"));
}

test "ztcl::gc and ztcl::meter take a unique prefix and name an unknown word in the code" {
    var it: tcl.Interp = undefined;
    try host(&it, false);
    defer it.deinit();
    try testing.expectEqualStrings("{unknown or ambiguous subcommand \"nope\": must be collect, reset, or stats} {TCL LOOKUP SUBCOMMAND nope}", try evalStr(&it, "catch {ztcl::gc nope} m o; list $m [dict get $o -errorcode]"));
    try testing.expectEqualStrings("1", try evalStr(&it, "dict exists [ztcl::gc s] collections"));
    try testing.expectEqualStrings("{unknown or ambiguous subcommand \"r\": must be create, delete, get, list, pubkey, record, reset, run, or verify} {TCL LOOKUP SUBCOMMAND r}", try evalStr(&it, "catch {ztcl::meter r x} m o; list $m [dict get $o -errorcode]"));
    try testing.expectEqualStrings("x", try evalStr(&it, "ztcl::meter cr x"));
}

test "tcl::pkgconfig: list, get, prefixes, counts, and the code of a bad key" {
    var it: tcl.Interp = undefined;
    try host(&it, false);
    defer it.deinit();
    try testing.expectEqualStrings("1", try evalStr(&it, "expr {\"threaded\" in [::tcl::pkgconfig list]}"));
    try testing.expectEqualStrings("1", try evalStr(&it, "::tcl::pkgconfig get threaded"));
    try testing.expectEqualStrings("1", try evalStr(&it, "string equal [::tcl::pkgconfig l] [::tcl::pkgconfig list]"));
    try testing.expectEqualStrings("1", try evalStr(&it, "::tcl::pkgconfig g threaded"));
    try testing.expectEqualStrings("wrong # args: should be \"::tcl::pkgconfig list\"", try evalStr(&it, "catch {::tcl::pkgconfig list a} m; set m"));
    try testing.expectEqualStrings("wrong # args: should be \"::tcl::pkgconfig subcommand ?arg?\"", try evalStr(&it, "catch {::tcl::pkgconfig get a b} m; set m"));
    try testing.expectEqualStrings("wrong # args: should be \"::tcl::pkgconfig get key\"", try evalStr(&it, "catch {::tcl::pkgconfig get} m; set m"));
    try testing.expectEqualStrings("wrong # args: should be \"::tcl::pkgconfig subcommand ?arg?\"", try evalStr(&it, "catch {::tcl::pkgconfig} m; set m"));
    try testing.expectEqualStrings("bad subcommand \"x\": must be get or list", try evalStr(&it, "catch {::tcl::pkgconfig x} m; set m"));
    try testing.expectEqualStrings("{key not known} {TCL LOOKUP CONFIG nope}", try evalStr(&it, "catch {::tcl::pkgconfig get nope} m o; list $m [dict get $o -errorcode]"));
}

test "lset stays in place after the proc of an upvar to an array element returns (#2459)" {
    if (!tcl.gc.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it, false);
    defer it.deinit();
    // 2000 lsets of a list of 2000 items after a read of it: a copy of the
    // list at each lset allocates about 32 MB.
    _ = try evalStr(&it,
        \\proc loop {} { set m [lrepeat 2000 0]; for {set k 0} {$k < 2000} {incr k} { lset m $k [expr {1 - [lindex $m $k]}] } }
        \\proc allocated {} { set a [dict get [ztcl::gc stats] allocated]; loop; expr {[dict get [ztcl::gc stats] allocated] - $a} }
        \\proc link {} { upvar #0 ::a(x) x }
        \\set before [allocated]; link; set after [allocated]
    );
    try testing.expect(try evalInt(&it, "set before") < 2_000_000);
    try testing.expect(try evalInt(&it, "set after") < 2_000_000);
}

test "a heap with free slots of one size collects garbage of another size at the pace of its live bytes (ztcl#2518)" {
    if (!tcl.gc.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it, false);
    defer it.deinit();
    // One string of 8 stays, so the spans of its size keep free slots and
    // hold more than the threshold. Garbage of another size needs new
    // spans. The next collection waits for the threshold less the live
    // bytes, not for 1 MiB more than the counter: with that, this loop
    // ran about 8 times as many collections.
    _ = try evalStr(&it,
        \\set keep {}
        \\for {set i 0} {$i < 200000} {incr i} {
        \\    set s [string repeat x 100]
        \\    if {$i % 8 == 0} {lappend keep $s}
        \\}
        \\ztcl::gc reset
        \\for {set i 0} {$i < 100000} {incr i} {set g [string repeat y 1000]}
    );
    const n = try evalInt(&it, "dict get [ztcl::gc stats] collections");
    try testing.expect(n >= 1);
    try testing.expect(n <= 30);
}

test "a script with the collector on still stops at the memory limit with its error (ztcl#2518)" {
    if (!tcl.gc.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it, false);
    defer it.deinit();
    it.mem_limit = it.memUsed() + (32 << 20);
    const r = it.eval("set keep {}; while 1 {lappend keep [string repeat x 1000]; set g [string repeat y 3000]}");
    try testing.expectError(error.TclError, r);
    try testing.expectEqualStrings("the script used too much memory", try it.str(it.result));
}

fn gcRun(script: []const u8, jit: bool, limit: usize) !u64 {
    var it: tcl.Interp = undefined;
    try host(&it, jit);
    defer it.deinit();
    if (it.jit) |s| s.options.threshold = 0;
    it.mem_limit = it.counter.used + limit;
    _ = try evalStr(&it, script);
    return it.gcCount();
}

test "a loop in eval of a pure list collects (ztcl#2482)" {
    const s = "set s {set i 0; while {$i<20000} {set y [string repeat x 1000]; incr i}}; eval [list eval $s]";
    for ([_]bool{ true, false }) |jit| try testing.expect(try gcRun(s, jit, 8 << 20) > 0);
}

test "a long body of apply built as a list fits in a small multiple of its text (ztcl#2482)" {
    // 20000 commands of 8 bytes: the parse of each word made buffers of
    // 160 bytes before, about 25 MB in all.
    const s = "apply [list {} [concat {set i 0} [string repeat {;incr i;} 20000] {return $i}]]";
    for ([_]bool{ true, false }) |jit| _ = try gcRun(s, jit, 16 << 20);
}
