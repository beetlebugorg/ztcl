//! Tests of `interp eval` of a pure list into a child (child.zig,
//! ztcl#2114): the items go as the words of one command, with no string
//! form of the list and no parse. The memory limit of the caller holds
//! for a result that the child shares with no copy (#2473).
//! `interp recursionlimit` raises the nesting limit with it (#2508).
//! `interp create -capabilities` and `interp limit memory` of a child
//! (#2532, #2543).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const t = std.testing;

/// Evaluates SCRIPT and compares its result, or "!" and the message of
/// its error, with WANT.
fn expectCase(it: *tcl.Interp, script: []const u8, want: []const u8) !void {
    const got = if (it.eval(script)) |v| try it.str(v) else |e| blk: {
        if (e != error.TclError) return e;
        break :blk try std.fmt.allocPrint(it.alloc(), "!{s}", .{try it.str(it.result)});
    };
    if (!std.mem.eql(u8, got, want)) {
        std.debug.print("script: {s}\nwant: {s}\ngot:  {s}\n", .{ script, want, got });
        return error.TestUnexpectedResult;
    }
}
const ev = @import("testkit.zig").eval;

test "interp eval of a pure list keeps the list form and runs its words" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    // The words reach the child as they are: no substitution, and a
    // brace or a semicolon stays in its word.
    try t.expectEqualStrings("{$y [z]} \\{ {a;b}", try ev(&it,
        \\set c [interp create -safe]
        \\interp eval $c {proc f args {return $args}}
        \\set l [list f {$y [z]} "\{" a\;b]
        \\interp eval $c $l
    ));
    const l = try it.getVar("l");
    try t.expect(l == .list);
    try t.expect(l.list.obj.str_for != l.list.len);
    // A list with a string form runs its text, as `eval` does.
    try t.expectEqualStrings("1 2", try ev(&it, "interp eval $c {set a 1; set b 2; list $a $b}"));
    // The codes of the top level of the child.
    try t.expectEqualStrings("3 {} 0 7", try ev(&it,
        \\list [catch {interp eval $c [list break]} m] $m [catch {interp eval $c [list return -code ok 7]} n] $n
    ));
}

test "the memory limit of the caller stops a large result of interp eval" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    _ = try ev(&it, "set c [interp create]");
    // The child and the caller share one heap, so the result comes back
    // with no copy (#2473). The string fits below the hard cap of twice
    // the limit, and a copy of it does not. The check of the copy stops
    // the script inside `interp eval`: `done` is not set.
    const u = it.memUsed();
    it.mem_limit = u + (1 << 20);
    const script = try std.fmt.allocPrint(t.allocator, "catch {{interp eval $c {{string repeat x {d}}}}}; set done 1", .{u + (3 << 19)});
    defer t.allocator.free(script);
    try t.expectError(error.TclError, it.eval(script));
    try t.expectEqualStrings("the script used too much memory", try it.str(it.result));
    it.mem_limit = std.math.maxInt(usize);
    try t.expectEqualStrings("0", try ev(&it, "info exists done"));
}

test "an alias in a child namespace with no record goes with a delete of the namespace above it (#2383)" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    // The first delete makes the index; the alias puts a command in
    // ::b::b, which has no record of its own.
    try t.expectEqualStrings("1 {}", try ev(&it,
        \\namespace eval ::first {}; namespace delete ::first
        \\namespace eval ::b {}; interp alias {} ::b::b::al {} list
        \\namespace delete ::b
        \\list [catch {::b::b::al 1}] [info commands ::b::b::al]
    ));
    // A host that takes an alias away from a safe child with a delete
    // of its namespace.
    try t.expectEqualStrings("1 {}", try ev(&it,
        \\set c [interp create -safe]
        \\interp eval $c {namespace eval ::first {}; namespace delete ::first; namespace eval ::b {}}
        \\interp alias $c ::b::b::al {} list
        \\interp eval $c {namespace delete ::b; list [catch {::b::b::al 1}] [info commands ::b::b::al]}
    ));
}

test "interp eval copies a string in the memory of the embedder" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    // The embedder owns these bytes, outside the heap of the interp.
    const buf = try t.allocator.dupe(u8, "the bytes of the embedder");
    try it.setVar("x", .{ .str = buf });
    _ = try ev(&it, "set c [interp create]; interp eval $c [list set y $x]");
    // The embedder changes and frees its bytes. The child keeps a copy.
    @memset(buf, 'z');
    t.allocator.free(buf);
    try t.expectEqualStrings("the bytes of the embedder", try ev(&it, "interp eval $c {set y}"));
    // A result that the child gives back after its delete stays valid.
    try t.expectEqualStrings("the bytes of the embedder", try ev(&it, "set r [interp eval $c {set y}]; interp delete $c; set r"));
}

test "interp recursionlimit raises the nesting limit to twice its value" {
    // stack-3.1 of the Tcl suite: a command substitution adds a level of
    // nesting in ztcl and none in Tcl (#2508).
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    _ = try it.eval("interp recursionlimit {} 10");
    try t.expectEqual(tcl.interp.default_max_nest, it.max_nest);
    _ = try it.eval("interp recursionlimit {} 10000");
    try t.expectEqual(@as(u32, 20000), it.max_nest);
    _ = try it.eval("interp create c; interp recursionlimit c 3000");
    try t.expectEqual(@as(u32, 20000), it.max_nest);
}

test "interp create -capabilities keeps a subset of the capabilities of the parent (#2532)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const C = tcl.interp.Capability;
    try it.allow(@backingInt(C.interp) | @backingInt(C.clock));
    const cases = [_][2][]const u8{
        .{ "interp create -capabilities {clock} a; list [a eval {info commands clock}] [a eval {info commands interp}]", "clock {}" },
        .{ "interp create -capabilities {} b; b eval {info commands clock}", "" },
        .{ "interp create -capabilities {interp} c; c eval {interp create d; d eval {info commands clock}}", "" },
        .{ "interp create -capabilities {bogus} x", "!unknown capability \"bogus\"" },
        .{ "interp create -capabilities {exec} x", "!the parent has no capability \"exec\"" },
        .{ "c eval {interp create -capabilities {clock} e}", "!the parent has no capability \"clock\"" },
        .{ "interp exists x", "0" },
        .{ "interp create f; f eval {info commands clock}", "clock" },
    };
    for (cases) |c| try expectCase(&it, c[0], c[1]);
}

/// The visible and the hidden commands of the child `c`.
const names = "lsort [concat [c eval {concat [info commands ::*] [info commands ::tcl::*] [info commands ::ztcl::*]}] [interp hidden c]]";

test "interp create -capabilities: a child gets no command of another capability (#2601)" {
    const C = tcl.interp.Capability;
    const own = @backingInt(C.interp);
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }) |ver| for ([_][]const u8{ "", "-safe", "-safe -strict" }) |safe| {
        var bare: tcl.Interp = undefined;
        try bare.init(std.testing.allocator);
        defer bare.deinit();
        try bare.setTclVersion(ver);
        try bare.allow(own);
        const q = std.fmt.allocPrint;
        const want = try ev(&bare, try q(bare.alloc(), "interp create {s} -capabilities {{}} c; {s}", .{ safe, names }));
        for (std.enums.values(C)) |c| {
            var it: tcl.Interp = undefined;
            try it.init(std.testing.allocator);
            defer it.deinit();
            try it.setTclVersion(ver);
            try it.allow(own | @backingInt(C.clock) | @backingInt(c));
            const got = try ev(&it, try q(it.alloc(), "interp create {s} -capabilities {{}} c; {s}", .{ safe, names }));
            errdefer std.debug.print("capability {s}, options {s}\n", .{ @tagName(c), safe });
            try t.expectEqualStrings(want, got);
            // A child of a child with no `clock` has none, and a list with
            // `clock` gives it.
            try expectCase(&it, "interp delete c; interp create -safe -capabilities interp a; interp eval a {interp create -safe g}; interp eval {a g} {info commands clock}", "");
            try expectCase(&it, "interp create -safe -capabilities clock d; d eval {info commands clock}", "clock");
        }
    };
}

test "interp limit memory: the stop, the callback, and a nested child (#2543)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // A child that does not stop at its limit fails the test, and does not
    // take the memory of the computer.
    it.mem_limit = 200 << 20;
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    const cases = [_][2][]const u8{
        // The type keeps the error of Tcl, which has no memory limit.
        .{ "interp limit {} foo", "!bad limit type \"foo\": must be commands or time" },
        .{ "list [catch {interp limit {} foo} m o] [dict get $o -errorcode] [catch {interp delete nochild} m o] [dict get $o -errorcode]", "1 {TCL LOOKUP INDEX {limit type} foo} 1 {TCL LOOKUP INTERP nochild}" },
        .{ "interp limit {} memory -value 10", "!limits on current interpreter inaccessible" },
        .{ "interp create c; interp limit c memory", "-command {} -granularity 1 -value {}" },
        .{ "c limit memory -foo", "!bad option \"-foo\": must be -command, -granularity, or -value" },
        .{ "c limit memory -value -1", "!memory limit value must be at least 0" },
        .{ "c limit memory -granularity 0", "!granularity must be at least 1" },
        // The child stops at its limit, and the parent catches the error.
        .{ "c limit memory -value 2000000; list [catch {c eval {set s [string repeat x 2500000]; while 1 {append s $s}}} m o] $m [dict get $o -errorcode]", "1 {memory limit exceeded} {TCL LIMIT MEMORY}" },
        .{ "c limit memory -value", "2000000" },
        // The value that failed is freed. The child keeps `s`, which is
        // over the limit, so it runs again after the parent raises it.
        .{ "catch {c eval {set y 1}} m; set m", "memory limit exceeded" },
        .{ "c limit memory -value 20000000; c eval {unset s; string length [string repeat x 1000]}", "1000" },
        // The callback runs in the parent and raises the limit. The child holds
        // the string: a precise build counts no string that it dropped (ztcl#2659).
        // The hard cap refuses a string past twice the limit with no callback.
        .{ "set n 0; c limit memory -value 1000000 -command {incr n; c limit memory -value 20000000}; list [c eval {set s [string repeat x 1500000]; string length $s}] $n", "1500000 1" },
        // A nested child gets no more than the room of its parent.
        .{ "interp create e; e limit memory -value 2000000; interp create {e g}; e eval {interp limit g memory -value 50000000}; list [catch {e eval {g eval {set s x; while 1 {append s $s}}}} m] $m [interp limit {e g} memory -value]", "1 {memory limit exceeded} 50000000" },
        // The count is the memory of the child: a large value of its
        // parent does not count in it (ztcl#2543).
        .{ "interp create p; interp create {p q}; interp limit {p q} memory -value 4000000; p eval {set big [string repeat y 20000000]}; list [p eval {q eval {string length [string repeat z 100000]}}] [catch {p eval {q eval {string repeat z 8000000}}} m] $m", "100000 1 {memory limit exceeded}" },
        .{ "interp delete p; interp exists p", "0" },
        // A value that only the result of the child holds counts in it.
        // On Windows x86-64 the frames of the call reach above the frame
        // address of `child.enterWith`, so the scan of the stray memory
        // took this value for memory of the caller.
        .{ "interp create r; interp limit r memory -value 4000000; list [catch {r eval {string repeat z 8000000}} m] $m", "1 {memory limit exceeded}" },
        .{ "interp delete r; interp exists r", "0" },
        // An empty value removes the limit.
        .{ "c limit memory -value {}; c limit memory -value", "" },
        .{ "c eval {string length [string repeat x 4000000]}", "4000000" },
        .{ "interp delete c; interp create d; d limit memory -value 1000000 -command {interp delete d}; catch {d eval {string repeat x 1500000}} m; list $m [interp exists d]", "{memory limit exceeded} 0" },
    };
    for (cases, 0..) |c, i| {
        errdefer std.debug.print("case {d}: {s}\n", .{ i, c[0] });
        try expectCase(&it, c[0], c[1]);
    }
}

test "safe children read their plain natives from one table of the parent (#2554)" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    _ = try ev(&it,
        \\set a [interp create -safe]
        \\set want [lsort [interp eval $a info commands]]
        \\set wanth [lsort [interp hidden $a]]
        \\interp eval $a {rename list mylist; proc set2 {} {}; trace add command string delete x}
        \\interp hide $a llength
        \\set b [interp create -safe]
        \\set c [interp create -safe]
    );
    // The first child changed its commands; the next ones have all of them.
    try t.expectEqualStrings("1 1", try ev(&it, "list [expr {[lsort [interp eval $b info commands]] eq $want}] [expr {[lsort [interp hidden $b]] eq $wanth}]"));
    var kids = it.children.valueIterator();
    while (kids.next()) |k| {
        try t.expect(k.*.it.commands.base == it.safe_base.?);
        try t.expect(k.*.it.commands.map.count() < k.*.it.commands.count() / 2);
    }
    // A change in one child stays in that child.
    try t.expectEqualStrings("{3 2} 1 0 1", try ev(&it,
        \\interp eval $b {rename lindex li; proc lrange args {return R}}
        \\interp eval $b {trace add execution llength enter {lappend ::seen}}
        \\interp eval $b {set ::seen {}; llength {1 2}}
        \\list [interp eval $c {list [lindex {1 2 3} 2] [llength {a b}]}] [catch {interp eval $b {lindex {1} 0}}] [catch {interp eval $c {lindex {1} 0}}] [interp eval $c {lrange {1 2} 0 0}]
    ));
    try t.expectEqualStrings("R {{llength {1 2}} enter}", try ev(&it, "interp eval $b {list [lrange 1 0 0] $::seen}"));
    try t.expectEqualStrings("0", try ev(&it, "interp eval $c {llength [trace info execution llength]}"));
    // Hide and expose of a shared command, and a delete of all of them.
    try t.expectEqualStrings("1 {c b a} {}", try ev(&it,
        \\interp hide $c lsort
        \\interp expose $c lsort
        \\interp hide $c lreverse
        \\set r [list [catch {interp eval $c {lreverse {1 2}}}] [interp invokehidden $c lreverse {a b c}]]
        \\interp eval $c {foreach x [info commands] {if {$x ni {rename foreach if info}} {rename $x {}}}}
        \\lappend r [interp eval $c {info commands l*}]
    ));
    try t.expectEqualStrings("2", try ev(&it, "interp eval $b {llength {1 2}}"));
}

test "a child makes no fixed caches until it needs them, and its own list cache (#2534)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    // The record holds no heap and no cache of fixed size.
    try std.testing.expect(@sizeOf(tcl.Interp) < 16 << 10);
    _ = try it.eval("interp create k; k eval {set l {a b c}; llength $l}");
    const k = try @import("child.zig").resolve(&it, .{ .str = "k" });
    try std.testing.expect(k.own_heap == null);
    try std.testing.expect(try k.listCache() != try it.listCache());
    try std.testing.expect(k.caches.fixed == null);
    // A use of a cache of its own makes it, and the delete frees it.
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("k eval {regexp a abc}")));
    try std.testing.expect(k.caches.fixed != null);
    _ = try it.eval("interp delete k");
}

/// The memory count of the child `k` after it runs a script of lists,
/// with or without the same lists parsed first by the parent.
fn childListCount(parent_first: bool) !usize {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    const lists = "set n 0; foreach s {{a b c} {d e f g} {1 2 3 4 5}} {incr n [llength $s]; incr n [llength $s]}; set n";
    if (parent_first) _ = try it.eval(lists);
    _ = try it.eval("interp create -safe k");
    const k = try @import("child.zig").resolve(&it, .{ .str = "k" });
    try std.testing.expectEqualStrings("24", try it.str(try it.eval("k eval {" ++ lists ++ "}")));
    return k.mem_own.?.bytes;
}

test "the memory count of a child does not depend on the lists that its parent parsed (#2534)" {
    try std.testing.expectEqual(try childListCount(false), try childListCount(true));
}

test "the memory limit of a child does not count the values of a call that ended (#2624)" {
    const procs =
        \\proc fill n {set l {}; for {set k 0} {$k < $n} {incr k} {lappend l [string repeat [format %c [expr {65 + $k % 26}]] 1000]}; llength $l}
        \\proc more n {fill $n; set l {}; for {set k 0} {$k < $n} {incr k} {lappend l [string repeat [format %c [expr {65 + $k % 26}]] 1000]}; llength $l}
        \\proc deep {d n} {if {$d} {deep [expr {$d - 1}] $n} else {fill $n}}
    ;
    // Each list has about 9 MB, and the limit has room for one of them.
    // `more` makes its list after the call that made the first one ended.
    // `deep` makes its list some calls further in than the next one.
    for ([_][]const u8{ "fill 9000", "fill 9000; fill 9000", "more 9000", "deep 3 9000; fill 9000" }) |script| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.allow(@backingInt(tcl.interp.Capability.interp));
        _ = try it.eval("interp create c");
        const c = try @import("child.zig").resolve(&it, .{ .str = "c" });
        _ = try c.eval(procs);
        _ = try it.eval("interp limit c memory -value 16000000");
        for (0..6) |_| {
            const cmd = try std.fmt.allocPrint(it.alloc(), "list [catch {{c eval {{{s}}}}} m] $m", .{script});
            try std.testing.expectEqualStrings("0 9000", try it.str(try it.eval(cmd)));
        }
    }
}

test "a child pays for no value that only a released slot of its word stack has (#2659)" {
    // The mark of a precise build reads the word stack in full. A slot above
    // its top kept the last string of an ended run.
    if (!@import("gc.zig").precise) return error.SkipZigTest;
    const rounds = [_][]const u8{
        "set s [string repeat x 7000000]; set d [dict create a 1]; dict set d c 3; unset s d",
        "set s [string repeat x 7000000]; append s y; unset s",
        "set s [string repeat x 7000000]; append s y; set d [dict create a 1]; dict set d c $s; unset s d",
    };
    for (rounds) |round| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.allow(@backingInt(tcl.interp.Capability.interp));
        _ = try it.eval("interp create c");
        const c = try @import("child.zig").resolve(&it, .{ .str = "c" });
        for (0..4) |_| {
            _ = try it.eval("interp limit c memory -value 64000000");
            _ = try it.eval(try std.fmt.allocPrint(it.alloc(), "interp eval c {{{s}}}", .{round}));
            // Over this limit, the child collects before its next script.
            _ = try it.eval("interp limit c memory -value 1000000");
            try expectCase(&it, "interp eval c {set b 2}", "2");
            try std.testing.expect(c.mem_own.?.bytes < 1000000);
        }
    }
}

test "a count of bytes that equals the address of a block does not keep the block (#2659)" {
    // On wasm32 a count of some MB is an address of the heap. Here a test
    // stores the address in the fields of the counts.
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const h = it.heap;
    const at = @intFromPtr((try it.alloc().alloc(u8, 100_000)).ptr);
    const held = @intFromPtr((try it.alloc().alloc(u8, 100_000)).ptr);
    h.par_min_live = at;
    h.keep_min = at;
    it.cmd_saved = at;
    it.result = .{ .str = @as([*]const u8, @ptrFromInt(held))[0..1] };
    it.collect();
    const isFree = @import("heap.zig").isFree;
    try std.testing.expect(isFree(h, at));
    try std.testing.expect(!isFree(h, held));
}

test "a child pays for no string that only a number names, and the string stays (#2659)" {
    // In a precise build a word inside a large string counts only when the
    // word after it is a length that fits there.
    const gc = @import("gc.zig");
    if (!gc.precise) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    _ = try it.eval("interp create c; interp limit c memory -value 64000000; c eval {set s [string repeat x 7000000]}");
    const c = try @import("child.zig").resolve(&it, .{ .str = "c" });
    const at = @intFromPtr((try c.eval("set s")).str.ptr);
    _ = try it.eval("c eval {unset s; set b 2}");
    const isFree = @import("heap.zig").isFree;
    var words = [2]usize{ at + 100, 0 };
    try it.gc.roots.append(it.heap.backing, std.mem.asBytes(&words));
    // The word and the length after it: a text, a number, a length past the
    // end, a number again, and the address of the first byte.
    const cases = [_]struct { usize, usize, bool }{
        .{ at + 100, 5, true },          .{ at + 100, 0, false }, .{ at + 100, 6_999_900, true },
        .{ at + 100, 7_000_000, false }, .{ at, 0, true },
    };
    for (cases) |k| {
        words = .{ k[0], k[1] };
        it.collect();
        try std.testing.expect(!isFree(it.heap, at));
        try std.testing.expectEqual(k[2], c.mem_own.?.held() > 7_000_000);
    }
    words = .{ 0, 0 };
    it.collect();
    try std.testing.expect(isFree(it.heap, at));
}

test "a collection at each allocation frees no value of a nested interp eval (#2624)" {
    // In a precise build a child collects while the frames of `interp eval`
    // run, so each value that only such a frame holds needs a pin.
    const script =
        \\interp create a; interp create {a b}; interp create -safe k
        \\proc up {args} {set l {}; foreach x $args {lappend l [string toupper $x]}; join $l -}
        \\k alias up up
        \\a eval {proc mk n {set l {}; for {set i 0} {$i < $n} {incr i} {lappend l [string repeat [format %c [expr {65 + $i}]] $i]}; return $l}}
        \\set out {}
        \\foreach r {1 2} {
        \\    lappend out [a eval {set x [mk 5]; b eval [list set y $x]; b eval {set z [lreverse $y]; join $z ,}}]
        \\    lappend out [interp eval k {set v [up foo [string repeat z 3]]; dict get [dict create a [list 1 $v]] a}]
        \\    lappend out [catch {a eval {set q [mk 3]; error "boom [lindex $q 2]" "" [list A $q]}} m o] $m [dict get $o -errorcode]
        \\    lappend out [a eval [list mk 4]]
        \\}
        \\set out
    ;
    const once = "EEEE,DDD,CC,B, {1 FOO-ZZZ} 1 {boom CC} {A {{} B CC}} {{} B CC DDD}";
    for ([_]u32{ 0, 1 }) |stress| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.allow(@backingInt(tcl.interp.Capability.interp));
        it.setGcStress(stress);
        try std.testing.expectEqualStrings(once ++ " " ++ once, try it.str(try it.eval(script)));
    }
}

test "two small children share the 4 KB carriers of their sub-pages, each with its own count (#2534)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    _ = try it.eval("interp create a; interp create b");
    const work = " eval {set l {}; for {set i 0} {$i < 40} {incr i} {lappend l [string repeat x $i]}; llength $l}";
    try std.testing.expectEqualStrings("40", try it.str(try it.eval("a" ++ work)));
    try std.testing.expectEqualStrings("40", try it.str(try it.eval("b" ++ work)));
    const heap = @import("heap.zig");
    const a = (try @import("child.zig").resolve(&it, .{ .str = "a" })).mem_own.?;
    const b = (try @import("child.zig").resolve(&it, .{ .str = "b" })).mem_own.?;
    var shared = false;
    var a_bytes: usize = 0;
    for (it.heap.spans.items) |s| {
        if (s.owner == a) a_bytes += s.len;
        const c = s.carrier orelse continue;
        try std.testing.expectEqual(heap.sub_bytes, s.len);
        if (s.owner != a) continue;
        for (it.heap.spans.items) |u| {
            if (u.carrier == c and u.owner == b) shared = true;
        }
    }
    try std.testing.expect(shared);
    try std.testing.expectEqual(a_bytes, a.bytes);
    _ = try it.eval("interp delete a");
    try std.testing.expectEqualStrings("40", try it.str(try it.eval("b eval {llength $l}")));
    try std.testing.expectEqualStrings(
        "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx",
        try it.str(try it.eval("b eval {lindex $l end}")),
    );
}

/// The step at which the child `c` stops at its limit of 600 KB while
/// the parent makes `junk` bytes of garbage at each step.
fn ownHeapStop(junk: usize, own: bool) !i64 {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    it.child_own_heap = own;
    _ = try it.eval("interp create c; interp limit c memory -value 600000; c eval {set l {}; set n 0}");
    var buf: [512]u8 = undefined;
    const r = try it.eval(try std.fmt.bufPrint(&buf,
        \\set g {d}; set r -1
        \\for {{set i 0}} {{$i < 100000}} {{incr i}} {{
        \\    if {{$g}} {{set junk [string repeat x [expr {{$g + $i % 7}}]]; set junk2 [lrepeat 50 $junk]}}
        \\    if {{[catch {{c eval {{incr n; lappend l [string repeat y 40]; if {{$n % 3 == 0}} {{set l [lrange $l 1 end]}}}}}} e]}} {{set r $i; break}}
        \\}}
        \\set r
    , .{junk}));
    return try it.int(r);
}

test "a child with its own heap stops at the same step whatever garbage the parent made (#2569)" {
    const first = try ownHeapStop(0, true);
    // The shared heap stops near step 3600 with the same limit.
    try std.testing.expect(first > 2500);
    for ([_]usize{ 100, 5000, 50000 }) |junk| try std.testing.expectEqual(first, try ownHeapStop(junk, true));
}

test "a call into a child with its own heap does not count a list that only its caller points to (ztcl#2695)" {
    // The frame that enters the child can keep an old pointer to a list that
    // the child dropped. The compiler decides which slots do, so this caller
    // keeps one itself, and the scan of the heap of the child ends above it.
    const Host = struct {
        const child_mod = @import("child.zig");
        const scrub = @import("interp/limits.zig").scrubStack;
        /// The address of a block of the child with each bit turned, so the
        /// frames of the child get no copy of it from a register.
        var old: usize = 0;

        noinline fn put(slot: *volatile usize) void {
            slot.* = ~old;
        }

        noinline fn find(c: *tcl.Interp) void {
            for (c.heap.spans.items) |s| {
                if (s.large and s.len >= 400000) old = ~s.base;
            }
        }

        noinline fn garbage(c: *tcl.Interp) !void {
            _ = try c.alloc().alloc(u8, 300000);
        }

        noinline fn run(it: *tcl.Interp, c: *tcl.Interp, text: []const u8) !void {
            var kept: usize = 0;
            if (old != 0) put(&kept);
            scrub();
            const s = child_mod.enter(it, c);
            defer child_mod.leave(it, c, s);
            // The scan ends above `kept`: on Windows x86-64 it can lie more
            // than 128 bytes above the frame address.
            c.heap.entry = @max(@frameAddress() + 128, @intFromPtr(&kept) + @sizeOf(usize));
            defer c.heap.entry = 0;
            _ = try c.evalTop(try c.compile(text));
            std.mem.doNotOptimizeAway(&kept);
        }

        fn steps(it: *tcl.Interp, _: []const tcl.Value, _: ?*tcl.interp.Cmd) tcl.interp.Error!tcl.Value {
            const c = it.children.get("c").?.it;
            const own = c.mem_own.?;
            old = 0;
            try run(it, c, "set l [lrepeat 20000 a]");
            find(c);
            const both = own.bytes;
            // The first list is gone, and the second one takes its room. The
            // two are over the limit, and each of them is below it.
            try run(it, c, "set l {}; set m [lrepeat 20000 b]");
            if (old == 0 or own.bytes < both + 400000) return .{ .str = "the caller kept no list" };
            // Garbage of the child brings its count over the limit again, so
            // the next call starts with a collection.
            try garbage(c);
            // The frame of `garbage` held the address of the block, and the
            // frame of the next call lies where it was.
            scrub();
            if (!@import("interplimit.zig").memOver(c)) return .{ .str = "the call starts below the limit" };
            try run(it, c, "set n 1");
            return .{ .str = "ok" };
        }
    };
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    it.child_own_heap = true;
    try it.register("steps", Host.steps);
    _ = try it.eval("interp create c; interp limit c memory -value 600000");
    try expectCase(&it, "steps", "ok");
}

test "a child with its own heap runs aliases, results, and errors across the heaps (#2569)" {
    // The stress mode reaches the heap of the child, and a collection at
    // each allocation frees no value that the child or a call back needs.
    for ([_]u32{ 0, 1, 7 }) |stress| try ownHeapCalls(stress);
}

fn ownHeapCalls(stress: u32) !void {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    it.child_own_heap = true;
    it.setGcStress(stress);
    _ = try it.eval("interp create -safe c; proc up {args} {return [string toupper [join $args -]]}; c alias up up; c alias low string tolower");
    const c = try @import("child.zig").resolve(&it, .{ .str = "c" });
    try std.testing.expect(c.isRoot());
    try std.testing.expect(c.heap != it.heap);
    for (0..3) |_| {
        it.collect();
        c.collect();
        try std.testing.expectEqualStrings("A-B-C", try it.str(try it.eval("c eval {up a b c}")));
        try std.testing.expectEqualStrings("xy", try it.str(try it.eval("c eval {low XY}")));
        try std.testing.expectEqualStrings("boom", try it.str(try it.eval("catch {c eval {error boom}} m; set m")));
        try std.testing.expectEqualStrings("3", try it.str(try it.eval("c eval {set v [list 1 2 3]; llength $v}")));
        // A call back into the parent that enters the child again.
        try std.testing.expectEqualStrings("<7 q>", try it.str(try it.eval("proc back x {c eval [list set ::w $x]; return <$x>}; c alias back back; c eval {proc p x {set y [list $x q]; back $y}; p 7}")));
        try std.testing.expectEqualStrings("7 q", try it.str(try it.eval("c eval {set w}")));
        // A command of one list, with no script.
        try std.testing.expectEqualStrings("a {b c}", try it.str(try it.eval("c eval [list list a {b c}]")));
    }
    try std.testing.expect(it.counter.used >= c.counter.used);
    _ = try it.eval("interp delete c");
}

/// The start of a script of `ownHeapWays`.
const ways_start =
    \\interp create c
    \\proc junk {} {set l {}; for {set i 0} {$i < $::n} {incr i} {lappend l [string repeat x $::size]$i}; llength $l}
    \\proc items {} {set l {}; for {set i 0} {$i < 200} {incr i} {lappend l item[expr {($i * 7919) % 200 + 1000}]}; return $l}
    \\set want [lsort [items]]
    \\# A sort of the parent keeps its items on the native stack only, and `body`
    \\# runs in the middle of it.
    \\proc try {name body} {
    \\    set ::k 0
    \\    proc cmp {a b} "if {\[incr ::k\] % 50 == 1} {$body}; string compare \$a \$b"
    \\    lappend ::out $name [expr {[lsort -command cmp [items]] eq $::want}]
    \\}
    \\c alias junk1 junk
    \\c eval [list set n $n]; c eval [list set size $size]
    \\c eval [list proc items {} [info body items]]
    \\c eval {
    \\    proc junk n {set l {}; for {set i 0} {$i < $n} {incr i} {lappend l [string repeat z $::size]$i}; llength $l}
    \\    proc cmp {a b} {if {[incr ::k] % 50 == 1} $::body; string compare $a $b}
    \\    proc try b {set ::k 0; set ::body $b; expr {[lsort -command cmp [items]] eq [lsort [items]]}}
    \\}
;

/// Runs `script` with children that have heaps of their own. The garbage is
/// `n` strings of `size` bytes: 2 MB start a collection in the normal mode.
fn ownHeapWays(script: []const u8, n: usize, size: usize, stress: u32, expect: []const u8) !void {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    it.child_own_heap = true;
    it.setGcStress(stress);
    try it.setVar("n", .{ .int = @intCast(n) });
    try it.setVar("size", .{ .int = @intCast(size) });
    _ = try it.eval(ways_start);
    _ = try it.eval(script);
    try std.testing.expectEqualStrings(expect, try it.str(try it.eval("set out")));
}

test "a call between two heaps keeps the values of each caller on the native stack (#2569)" {
    const script =
        \\try alias {c eval junk1}
        \\c alias setv set ::v
        \\trace add variable ::v write {apply {args junk}}
        \\try trace {c eval {setv 1}}
        \\c eval {trace add variable w write {apply {args {junk1; junk $::n}}}}
        \\try childtrace {c eval {set w 1}}
        \\c eval {trace add execution junk enter {apply {args junk1}}}
        \\try exectrace {c eval {junk 5}}
        \\c eval {trace remove execution junk enter {apply {args junk1}}}
        \\c hide junk
        \\try hidden {c invokehidden junk $::n; junk}
        \\c expose junk
        \\interp limit c commands -command {junk; interp limit c commands -value {}} -granularity 1
        \\try limit {interp limit c commands -value [expr {[c eval {info cmdcount}] + 20}]; c eval {junk 60}}
        \\interp limit c commands -command {}
        \\# A child in a child: the inner one calls the outer one, and that the parent.
        \\interp create {c d}
        \\c eval {proc mid {} {set a [list [string repeat m 50] [junk1]]; junk $::n; lindex $a 1}; interp alias d up {} mid}
        \\try nested {interp eval {c d} {set b [list [string repeat q 30] [up]]}; c eval {interp eval d up}}
        \\lappend out outer [c eval {try {interp eval d up}}]
    ;
    const expect = "alias 1 trace 1 childtrace 1 exectrace 1 hidden 1 limit 1 nested 1 outer 1";
    try ownHeapWays(script, 40, 50000, 0, expect);
    try ownHeapWays(script, 3, 100, 13, expect);
}

test "a coroutine between two heaps keeps the values on the stack that it left (#2569)" {
    const script =
        \\# The child calls back from a coroutine of its own.
        \\c eval {proc gen {} {yield; while 1 {junk1; yield [junk $::n]}}; coroutine g gen}
        \\try child {c eval g}
        \\# The parent calls the child from a coroutine, while the child runs further up.
        \\proc pgen {} {yield; while 1 {c eval {junk $::n}; yield}}
        \\coroutine pg pgen
        \\c alias up pg
        \\lappend out parent [c eval {try up}]
    ;
    try ownHeapWays(script, 40, 50000, 0, "child 1 parent 1");
    try ownHeapWays(script, 3, 100, 13, "child 1 parent 1");
}

test "an interp create that runs out of memory frees a child with its own heap one time (#2569)" {
    var made: usize = 0;
    var failed: usize = 0;
    // The testing allocator finds a write after the free, and a leak.
    for ([_][]const u8{ "interp create c", "interp create -safe c" }) |script| {
        var room: usize = 500;
        while (room < 40_000) : (room += 500) {
            var it: tcl.Interp = undefined;
            try it.init(std.testing.allocator);
            defer it.deinit();
            try it.allow(@backingInt(tcl.interp.Capability.interp));
            it.child_own_heap = true;
            it.mem_limit = it.counter.used + room;
            if (it.eval(script)) |_| {
                made += 1;
            } else |_| {
                failed += 1;
                it.mem_limit = std.math.maxInt(usize);
                try std.testing.expectEqualStrings("", try it.str(try it.eval("interp children")));
            }
        }
    }
    try std.testing.expect(made > 10 and failed > 10);
}

test "the parent counts the bytes of a child with its own heap, and gets them back at its delete (#2569)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    it.child_own_heap = true;
    const before = it.counter.used;
    _ = try it.eval("interp create c");
    const c = try @import("child.zig").resolve(&it, .{ .str = "c" });
    _ = try it.eval("c eval {set big [string repeat x 300000]}; interp create c2; c2 eval {set big [string repeat y 200000]}");
    try std.testing.expect(c.counter.used >= 300000);
    try std.testing.expect(it.counter.used - before >= c.counter.used);
    try std.testing.expect(it.counter.used - before >= 500000);
    // A limit of the parent stops the child.
    _ = try it.eval("interp create d; interp limit d memory -value 400000; d eval {interp create e}");
    try std.testing.expectEqualStrings("memory limit exceeded", try it.str(try it.eval("catch {d eval {e eval {set s [string repeat z 600000]; string length $s}}} m; set m")));
    _ = try it.eval("interp delete c; interp delete c2; interp delete d");
    it.collect();
    try std.testing.expect(it.counter.used < before + 300000);
}

/// A handler of `chan create` and one of `chan push`, for a child.
const handlers =
    \\proc H {cmd id args} {switch $cmd {
    \\  initialize {return {initialize finalize watch read write configure cget cgetall blocking seek}}
    \\  read {return "a\nb\n"}
    \\  write {string length [lindex $args 0]}
    \\  cget {return v}
    \\  cgetall {return {-x v}}
    \\  seek {return 7}
    \\}}
    \\proc X {cmd id args} {switch $cmd {
    \\  initialize {return {initialize finalize read write flush drain clear}}
    \\  read {string toupper [lindex $args 0]}
    \\  write {lindex $args 0}
    \\}}
;

test "a channel of chan create gives Owner lost after the delete of its interp (#2579)" {
    if (comptime !tcl.interp.chan_supported) return;
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    const root = "zig-out/refl-owner";
    const cwd = std.Io.Dir.cwd();
    cwd.deleteTree(t.io, root) catch {};
    try cwd.createDirPath(t.io, root);
    defer cwd.deleteTree(t.io, root) catch {};
    try @import("fsroot.zig").setRoot(&it, root);
    try it.allow(@backingInt(tcl.interp.Capability.interp) | @backingInt(tcl.interp.Capability.channels));
    _ = try it.eval("proc T s {if {[catch {uplevel #0 $s} m]} {return E$m}; return ok$m}; set R {" ++ handlers ++ "}");
    // Each command that calls the handler fails. The others work.
    try t.expectEqualStrings(
        "{EOwner lost} {EOwner lost} {EOwner lost} {EOwner lost} {EOwner lost} {EOwner lost} {EOwner lost} {EOwner lost} ok0",
        try ev(&it,
            \\set out {}
            \\foreach op {share transfer} {
            \\  set out {}
            \\  foreach s {{gets $f} {puts $f a; flush $f} {fconfigure $f -x} {fconfigure $f} {fconfigure $f -blocking 0} {seek $f 0} {tell $f} {close $f} {eof $f}} {
            \\    interp create c; c eval $R
            \\    set f [c eval {chan create {read write} H}]
            \\    interp $op c $f {}; interp delete c
            \\    lappend out [T $s]; catch {close $f}
            \\  }
            \\}
            \\set out
        ),
    );
    // The bytes that the channel has read are still there.
    try t.expectEqualStrings("a okb {EOwner lost}", try ev(&it,
        \\interp create c; c eval $R
        \\set f [c eval {chan create {read write} H}]
        \\set a [c eval [list gets $f]]
        \\interp transfer c $f {}; interp delete c
        \\set out [list $a [T {gets $f}] [T {gets $f}]]; catch {close $f}; set out
    ));
    // The child goes in its own handler.
    try t.expectEqualStrings("E {EOwner lost} {EOwner lost}", try ev(&it,
        \\interp create c; c alias bye interp delete c
        \\c eval {proc H {cmd args} {if {$cmd eq "read"} {bye; return "a\n"}; return {initialize finalize watch read}}}
        \\set f [c eval {chan create read H}]; interp transfer c $f {}
        \\list [string index [T {gets $f}] 0] [T {gets $f}] [T {close $f}]
    ));
    // The delete of the child runs `finalize`, which calls an alias.
    try t.expectEqualStrings("{initialize finalize} b", try ev(&it,
        \\set ::seen {}; interp create c; c alias tell apply {{m} {lappend ::seen $m}}
        \\c eval {proc H {cmd args} {tell $cmd; return {initialize finalize watch read}}; chan create read H}
        \\interp delete c; interp create c; set r [c eval {string index abc 1}]; interp delete c; list $::seen $r
    ));
    // An error of a live handler goes to the interp that runs the command.
    try t.expectEqualStrings("Eoops", try ev(&it,
        \\interp create c
        \\c eval {proc H {cmd args} {if {$cmd eq "read"} {error oops}; return {initialize finalize watch read}}}
        \\set f [c eval {chan create read H}]; interp share c $f {}
        \\set r [T {gets $f}]; close $f; interp delete c; set r
    ));
}

test "a transform gives Owner lost after the delete of its interp, and zlib push works on (#2579)" {
    if (comptime !tcl.interp.chan_supported) return;
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    const root = "zig-out/xform-owner";
    const cwd = std.Io.Dir.cwd();
    cwd.deleteTree(t.io, root) catch {};
    try cwd.createDirPath(t.io, root);
    defer cwd.deleteTree(t.io, root) catch {};
    try @import("fsroot.zig").setRoot(&it, root);
    try it.allow(@backingInt(tcl.interp.Capability.interp) | @backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    _ = try it.eval("proc T s {if {[catch {uplevel #0 $s} m]} {return E$m}; return ok$m}; set R {" ++ handlers ++ "}");
    try t.expectEqualStrings(
        "{EOwner lost} {EOwner lost} {EOwner lost} {okOwner lost} okaa {EOwner lost}",
        try ev(&it,
            \\set out {}
            \\foreach s {{gets $f} {puts $f a; flush $f} {seek $f 0} {chan pop $f} {chan pop $f; gets $f} {close $f}} {
            \\  set f [open x.txt w+]; puts $f "aa\nbb"; seek $f 0
            \\  interp create c; c eval $R; interp transfer {} $f c; c eval "chan push $f X"
            \\  interp transfer c $f {}; interp delete c
            \\  lappend out [T $s]; catch {close $f}
            \\}
            \\set out
        ),
    );
    try t.expectEqualStrings("aa okbb okcc ok", try ev(&it,
        \\set f [open z.gz wb]; puts -nonewline $f [zlib gzip "aa\nbb\ncc\n"]; close $f
        \\set f [open z.gz rb]; interp create c; interp transfer {} $f c
        \\c eval "zlib push gunzip $f"; set a [c eval "gets $f"]
        \\interp transfer c $f {}; interp delete c
        \\list $a [T {gets $f}] [T {gets $f}] [T {close $f}]
    ));
}

test "each interp that holds a channel has its own fileevent scripts" {
    if (comptime !tcl.interp.chan_supported) return;
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    const C = tcl.interp.Capability;
    const root = "zig-out/fileevent-own";
    const cwd = std.Io.Dir.cwd();
    cwd.deleteTree(t.io, root) catch {};
    try cwd.createDirPath(t.io, root);
    defer cwd.deleteTree(t.io, root) catch {};
    try @import("fsroot.zig").setRoot(&it, root);
    try it.allow(@backingInt(C.interp) | @backingInt(C.channels) | @backingInt(C.socket) | @backingInt(C.event));
    const host = struct {
        fn now(_: ?*anyopaque) i64 {
            return std.Io.Clock.awake.now(t.io).toMicroseconds();
        }
        fn sleep(_: ?*anyopaque, us: i64) void {
            t.io.sleep(.fromMicroseconds(us), .awake) catch {};
        }
    };
    it.hosts.event = .{ .now = host.now, .sleep = host.sleep };
    try t.expectEqualStrings("{} no hi {} no hi", try ev(&it,
        \\set srv [socket -server {apply {{s args} {set ::acc $s}}} -myaddr 127.0.0.1 0]
        \\set out {}
        \\foreach gone {0 1} {
        \\  set k [socket 127.0.0.1 [lindex [fconfigure $srv -sockname] 2]]; vwait acc
        \\  set ran no; interp create -safe c; interp share {} $k c
        \\  c eval [list fileevent $k writable {set ::ran yes}]
        \\  if {$gone} {interp delete c}
        \\  lappend out [fileevent $k writable]
        \\  fileevent $k readable {gets $k got}; puts $acc hi; flush $acc; vwait got
        \\  lappend out $ran $got; close $k; close $acc
        \\  if {!$gone} {interp delete c}
        \\}
        \\close $srv; set out
    ));
}

test "an alias with a trace goes at the delete of its target interp" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    try t.expectEqualStrings("up t {invalid command name \"up\"} {}", try ev(&it,
        \\interp create c; interp alias {} up c target; c eval {proc target args {return t}}
        \\trace add execution up enter {apply {args {}}}
        \\set r [list [interp aliases] [up]]; interp delete c
        \\catch {up} m; lappend r $m [interp aliases]
    ));
}

test "the maker of a server socket accepts after interp transfer (#2580)" {
    if (comptime !tcl.interp.chan_supported) return;
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    const C = tcl.interp.Capability;
    const root = "zig-out/server-maker";
    const cwd = std.Io.Dir.cwd();
    cwd.deleteTree(t.io, root) catch {};
    try cwd.createDirPath(t.io, root);
    defer cwd.deleteTree(t.io, root) catch {};
    try @import("fsroot.zig").setRoot(&it, root);
    try it.allow(@backingInt(C.interp) | @backingInt(C.channels) | @backingInt(C.socket) | @backingInt(C.event));
    const host = struct {
        fn now(_: ?*anyopaque) i64 {
            return std.Io.Clock.awake.now(t.io).toMicroseconds();
        }
        fn sleep(_: ?*anyopaque, us: i64) void {
            t.io.sleep(.fromMicroseconds(us), .awake) catch {};
        }
    };
    it.hosts.event = .{ .now = host.now, .sleep = host.sleep };
    try t.expectEqualStrings("child child child 1", try ev(&it,
        \\proc hit {} {
        \\  set k [socket 127.0.0.1 $::port]; fconfigure $k -blocking 0
        \\  fileevent $k readable {set ::ready 1}; set id [after 5000 {set ::ready 0}]
        \\  vwait ::ready; after cancel $id; set r [gets $k]; close $k; return $r
        \\}
        \\proc mk {} {
        \\  interp create c; c eval {set who child}
        \\  set ::s [c eval {socket -server {apply {{s a p} {puts $s $::who; close $s}}} -myaddr 127.0.0.1 0}]
        \\  set ::port [lindex [c eval "fconfigure $::s -sockname"] 2]
        \\}
        \\mk; interp transfer c $s {}; set out [hit]
        \\interp transfer {} $s c; lappend out [hit]
        \\interp share c $s {}; c eval "close $s"; lappend out [hit]
        \\close $s; lappend out [catch {socket 127.0.0.1 $port}]
        \\interp delete c; set out
    ));
    // The maker goes first, then the holder closes the socket.
    try t.expectEqualStrings("0 1", try ev(&it,
        \\mk; interp transfer c $s {}; interp delete c
        \\list [catch {close $s}] [catch {socket 127.0.0.1 $port}]
    ));
}

test "a file that two heaps share has one position, and lives past the interp that opened it (#2569)" {
    if (comptime !tcl.interp.chan_supported) return error.SkipZigTest;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const C = tcl.interp.Capability;
    try it.allow(@backingInt(C.interp) | @backingInt(C.file) | @backingInt(C.channels) | @backingInt(C.event) | @backingInt(C.clock));
    it.child_own_heap = true;
    var buf: [256]u8 = undefined;
    try tcl.fsroot.setRoot(&it, try std.fmt.bufPrint(&buf, ".zig-cache/tmp/{s}", .{tmp.sub_path}));
    _ = try it.eval("set p f");
    const r = try it.eval(
        \\interp create a; interp create b
        \\a eval [list set p $p]
        \\a eval {set f [open $p w+]; fconfigure $f -encoding iso8859-2 -translation lf; puts $f "one\ntwo\nthree\nfour"; seek $f 0; gets $f}
        \\set f [a eval {set f}]
        \\interp share a $f {}
        \\interp share {} $f b
        \\set out [gets $f]
        \\lappend out [b eval [list gets $f]] [a eval {gets $f}] [fconfigure $f -encoding]
        \\seek $f 0 end
        \\a eval {puts -nonewline $f five}
        \\interp delete a
        \\b eval [list puts $f six]
        \\seek $f 0
        \\lappend out [string map {\n ,} [read $f]]
        \\close $f
        \\lappend out [catch {puts $f x}] [b eval [list seek $f 4]] [b eval [list gets $f]]
        \\interp transfer b $f {}
        \\interp delete b
        \\lappend out [gets $f] [catch {close $f}]
    );
    try std.testing.expectEqualStrings("two three four iso8859-2 one,two,three,four,fivesix, 1 {} two three 0", try it.str(r));
}

test "a script of a safe child with its own heap stops at the same step whatever garbage the parent made (#2569)" {
    var first: ?i64 = null;
    for ([_]usize{ 0, 5000 }) |junk| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.allow(@backingInt(tcl.interp.Capability.interp));
        it.child_own_heap = true;
        var buf: [300]u8 = undefined;
        _ = try it.eval("interp create -safe c; interp limit c memory -value 400000; c eval {set n 0}");
        const r = try it.eval(try std.fmt.bufPrint(&buf, "set r -1; for {{set i 0}} {{$i < 20000}} {{incr i}} {{set j [lrepeat 50 [string repeat x [expr {{{d} + $i % 7}}]]]; if {{[catch {{c eval {{lappend l [string repeat y 40]}}}}]}} {{set r $i; break}}}}; set r", .{junk}));
        const n = try it.int(r);
        try std.testing.expect(n > 0);
        if (first) |f| try std.testing.expectEqual(f, n) else first = n;
    }
}

test "the channels of a tree of interps have one count of names, and no share replaces a channel (#2581)" {
    if (comptime !tcl.interp.chan_supported) return;
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    const root = "zig-out/chan-names";
    const cwd = std.Io.Dir.cwd();
    cwd.deleteTree(t.io, root) catch {};
    try cwd.createDirPath(t.io, root);
    defer cwd.deleteTree(t.io, root) catch {};
    try @import("fsroot.zig").setRoot(&it, root);
    const C = tcl.interp.Capability;
    try it.allow(@backingInt(C.interp) | @backingInt(C.channels) | @backingInt(C.socket) | @backingInt(C.event));
    try t.expectEqualStrings("{sock0 sock1 sock2 sock3} {rc0 rc1} 0 1", try ev(&it,
        \\interp create c; c eval {interp create d}
        \\set mk {socket -server x -myaddr 127.0.0.1 0}
        \\set l [list [eval $mk] [c eval $mk] [c eval [list d eval $mk]] [ztcl::socket udp -myaddr 127.0.0.1]]
        \\set H {proc H {cmd args} {if {$cmd eq "initialize"} {return {initialize finalize watch read}}}; chan create read H}
        \\set r [list [eval $H] [c eval $H]]
        \\interp transfer c sock1 {}; close sock1
        \\list $l $r [catch {fconfigure sock0 -sockname}] [catch {fconfigure sock1}]
    ));
}

test "a failed allocation of Interp.init leaks nothing (ztcl#2597)" {
    var n: usize = 0;
    while (true) : (n += 1) {
        var fa = t.FailingAllocator.init(t.allocator, .{ .fail_index = n });
        var it: tcl.Interp = undefined;
        if (it.init(fa.allocator())) |_| {
            it.deinit();
            break;
        } else |_| {}
        try t.expectEqual(fa.allocated_bytes, fa.freed_bytes);
    }
    try t.expect(n > 0);
}

test "a failed allocation of interp create keeps no child in the table (ztcl#2597)" {
    var fa = std.testing.FailingAllocator.init(t.allocator, .{});
    var it: tcl.Interp = undefined;
    try it.init(fa.allocator());
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    // The long name makes the namespace of the command, which `create`
    // makes after the child is in the table, an allocation of its own.
    _ = try ev(&it, "set name [string repeat n 200000]::i");
    for ([_][]const u8{ "interp create $name", "interp create -safe $name" }) |script| {
        var n: usize = 0;
        while (n < 5000) : (n += 1) {
            fa.fail_index = fa.alloc_index + n;
            const r = it.eval(script);
            fa.fail_index = std.math.maxInt(usize);
            if (r) |_| break else |_| {}
            try t.expectEqual(@as(usize, 0), it.children.count());
        }
        try t.expect(n > 5 and n < 5000);
        _ = try ev(&it, "interp delete $name; namespace delete [string repeat n 200000]");
    }
}

test "a failed allocation leaves no element with no value in an array (#2613)" {
    var n: usize = 0;
    while (true) : (n += 1) {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        var fa = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
        var m: tcl.interp.ArrayMap = .empty;
        const done: i64 = for ([_][]const u8{ "a", "b", "c", "d" }, 0..) |name, i| {
            tcl.interp.setElem(&m, fa.allocator(), name, .{ .int = @intCast(i) }) catch break @intCast(i);
        } else 4;
        // The elements before the failed step are there, with their values, and no other one.
        try std.testing.expectEqual(@as(usize, @intCast(done)), m.count());
        for (m.values(), 0..) |v, i| try std.testing.expectEqual(@as(i64, @intCast(i)), v.int);
        if (done == 4) break;
    }
    try std.testing.expect(n >= 4);
}

test "a failed allocation of a frame leaves the depth as it was (ztcl#2613)" {
    // The unset trace of a local runs when its proc ends, and drops its
    // error. Each level of `q` is one more than in the run before, so the
    // lambda of the trace is the one call that needs a new frame. The host
    // gives only the next `left` blocks after `tight`, and in some of the
    // runs the new frame is the first that gets none. The `catch` around the proc then goes on.
    const Host = struct {
        var fa: t.FailingAllocator = undefined;
        var left: usize = 0;
        fn tight(_: *tcl.Interp, _: []const tcl.Value, _: ?*tcl.interp.Cmd) tcl.interp.Error!tcl.Value {
            fa.fail_index = fa.alloc_index + left;
            return .empty;
        }
    };
    Host.fa = .init(t.allocator, .{});
    var it: tcl.Interp = undefined;
    try it.init(Host.fa.allocator());
    defer it.deinit();
    it.max_depth = 2000;
    try it.register("tight", Host.tight);
    _ = try it.eval(
        \\set tc 0
        \\proc p {} {set d 1; trace add variable d unset {apply {{n1 n2 op} {incr ::tc}}}; tight; return 5}
        \\proc q n {if {$n > 0} {q [expr {$n - 1}]} else {catch {p}}}
    );
    const runs = 600;
    for (0..runs) |n| {
        Host.left = n % 8;
        var buf: [16]u8 = undefined;
        _ = it.eval(try std.fmt.bufPrint(&buf, "q {d}", .{n})) catch {};
        Host.fa.fail_index = std.math.maxInt(usize);
        try t.expectEqual(0, it.depth);
        try t.expect(it.frame == &it.global);
    }
    // The test is of use only when some of the traces did not run.
    const ran = try std.fmt.parseInt(u32, try it.str(try it.eval("set tc")), 10);
    try t.expect(ran > 0 and ran < runs);
}

test "a loop leaves no block behind when an allocation of its compile fails (ztcl#2613)" {
    // The host refuses allocation n of the script and each later one. The
    // test allocator reports a block that stays after `deinit`. In this
    // script the list of the ranges is full at the range of the loop.
    var n: usize = 0;
    while (true) : (n += 1) {
        var fa = t.FailingAllocator.init(t.allocator, .{});
        var it: tcl.Interp = undefined;
        try it.init(fa.allocator());
        defer it.deinit();
        fa.fail_index = fa.alloc_index + n;
        const r = it.eval("set s 0; for {set i 0} {$i < 5} {incr i} {if {$i == 3} continue; incr s $i}; set s");
        if (r) |_| break else |e| try t.expect(e != error.TclError);
    }
    try t.expect(n > 10);
}

test "a failed allocation of Commands.put leaves the table as it was (ztcl#2597)" {
    const Commands = tcl.interp.Commands;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const Stub = struct {
        fn run(_: *tcl.Interp, _: []const tcl.Value, _: ?*tcl.interp.Cmd) tcl.interp.Error!tcl.Value {
            return .empty;
        }
    };
    var one: tcl.interp.Command = .{ .name = "one", .impl = .{ .native = Stub.run } };
    var two: tcl.interp.Command = .{ .name = "two", .impl = .{ .native = Stub.run } };
    var base: Commands = .empty;
    try base.putUnindexed(a, "own", &one);
    try base.putUnindexed(a, "gone", &one);
    // A new key, a key of the shared table, and a deleted key of it.
    for ([_][]const u8{ "a::new", "own", "gone" }, [_]u32{ 2, 1, 2 }) |key, after| {
        var n: usize = 0;
        while (true) : (n += 1) {
            // The table reads "own" and "gone" from the shared one.
            var table: Commands = .empty;
            try table.putUnindexed(a, "own", &one);
            try table.putUnindexed(a, "gone", &one);
            try table.share(a, &base);
            try t.expect(table.remove("gone"));
            table.per_ns_valid = true;
            const before = table.get(key);
            var fa = t.FailingAllocator.init(a, .{ .fail_index = n });
            const done = if (table.putUnindexed(fa.allocator(), key, &two)) |_| true else |_| false;
            // Each entry has a command of this test.
            var seen: u32 = 0;
            var iter = table.iterator();
            while (iter.next()) |e| : (seen += 1) try t.expect(e.value_ptr.* == &one or e.value_ptr.* == &two);
            try t.expectEqual(seen, table.count());
            if (done) {
                try t.expectEqual(after, seen);
                try t.expect(table.get(key) == &two);
                break;
            }
            try t.expectEqual(@as(u32, 1), seen);
            try t.expect(table.get(key) == before);
        }
        try t.expect(n > 0);
    }
}

test "interp invokehidden of a command that deletes its own child" {
    for ([_]bool{ false, true }) |own| {
        var it: tcl.Interp = undefined;
        try it.init(t.allocator);
        defer it.deinit();
        it.child_own_heap = own;
        try it.allow(@backingInt(tcl.interp.Capability.interp));
        // The testing allocator finds a write into the freed child.
        try expectCase(&it,
            \\interp create c
            \\interp alias c die {} interp delete c
            \\interp hide c die
            \\set r [catch {interp invokehidden c die} m]
            \\interp create d
            \\list $r $m [interp exists c] [interp exists d]
        , "0 {} 0 1");
    }
}

test "the callback of interp limit does not run in itself (ztcl#2599)" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    // The results come from tclsh 8.6.14 and 9.1.0.
    try expectCase(&it,
        \\interp create c; set n 0
        \\proc h {} { incr ::n; catch {c eval {set x 1; set y 2}} ::m; interp limit c commands -value [expr {[interp limit c commands -value] + 1000}] }
        \\interp limit c commands -value [expr {[c eval info cmdcount] + 5}] -command h
        \\list [c eval {for {set i 0} {$i < 100} {incr i} {set q $i}; set q}] $n $m
    , "99 1 {command count limit exceeded}");
    // A callback that the callback sets is another one, and runs.
    try expectCase(&it,
        \\interp create d; set l {}
        \\proc h2 {} { interp limit d commands -command h3; lappend ::l [catch {d eval {set x 1}}] }
        \\proc h3 {} { lappend ::l h3; interp limit d commands -value [expr {[interp limit d commands -value] + 1000}] }
        \\interp limit d commands -value [expr {[d eval info cmdcount] + 5}] -command h2
        \\list [d eval {for {set i 0} {$i < 100} {incr i} {set q $i}; set q}] $l
    , "99 {h3 0}");
}

test "interp create below a child over its memory limit is an error" {
    for ([_]bool{ false, true }) |own| {
        var it: tcl.Interp = undefined;
        try it.init(t.allocator);
        defer it.deinit();
        it.child_own_heap = own;
        try it.allow(@backingInt(tcl.interp.Capability.interp));
        try expectCase(&it,
            \\interp create a
            \\interp limit a memory -value 1000
            \\list [catch {interp create {a c}} m o] $m [dict get $o -errorcode] [interp children a]
        , "1 {memory limit exceeded} {TCL LIMIT MEMORY} {}");
        // With room again, the same command makes the child.
        try expectCase(&it, "interp limit a memory -value 100000000; interp create {a c}; interp eval {a c} {expr 1+1}", "2");
    }
}

test "calls back and forth between a parent and a child count each level once" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    try expectCase(&it,
        \\interp create a
        \\interp alias a f {} f
        \\proc f n {if {$n == 0} {return done}; interp eval a [list f [expr {$n-1}]]}
        \\list [f 8] [f 16] [f 40]
    , "done done done");
    // The same through a coroutine of the child, whose nesting starts
    // at 0.
    try expectCase(&it,
        \\interp alias a g {} g
        \\proc g n {if {$n == 0} {return done}; interp eval a [list coroutine c$n g [expr {$n-1}]]}
        \\list [g 4] [g 10]
    , "done done");
    // With a high recursion limit, the nesting limits still stop it.
    try expectCase(&it,
        \\interp recursionlimit {} 2000000000
        \\interp recursionlimit a 2000000000
        \\proc f {} {interp eval a f}
        \\list [catch f m] [string match "*too many nested*" $m]
    , "1 1");
}

test "interp create that fails keeps the command of its name (#2599)" {
    for ([_]bool{ false, true }) |own| {
        var it: tcl.Interp = undefined;
        try it.init(t.allocator);
        defer it.deinit();
        it.child_own_heap = own;
        try it.allow(@backingInt(tcl.interp.Capability.interp));
        try expectCase(&it,
            \\interp create a
            \\a eval {proc c {} {return old}; set log {}; proc gone args {lappend ::log gone}; trace add command c delete gone}
            \\interp limit a memory -value 1000
            \\set r [list [catch {interp create {a c}} m] $m]
            \\interp limit a memory -value 100000000
            \\lappend r [a eval {list [c] $log}]
            \\interp create {a c}
            \\lappend r [a eval {list [c eval {expr 1+1}] $log}]
        , "1 {memory limit exceeded} {old {}} {2 gone}");
    }
}

test "interp create whose name a delete trace takes or whose parent it deletes (#2599)" {
    for ([_]bool{ false, true }) |own| {
        var it: tcl.Interp = undefined;
        try it.init(t.allocator);
        defer it.deinit();
        it.child_own_heap = own;
        try it.allow(@backingInt(tcl.interp.Capability.interp));
        // The child of the trace goes too, as in Tcl.
        try expectCase(&it,
            \\proc c {} {}; trace add command c delete {apply {args {interp create c; c eval {set x 5}}}}
            \\list [catch {interp create c} m] $m [catch {c eval {set x}}] [interp children]
        , "0 c 1 c");
        try expectCase(&it,
            \\interp create p; interp alias p die {} interp delete p
            \\p eval {proc c {} {}; trace add command c delete {die ;#}}
            \\list [catch {interp create {p c}} m] $m [interp exists p]
        , "1 {could not find interpreter \"c\"} 0");
    }
}

/// An interpreter with files, packages, and children in a temp folder.
fn pkgInterp(it: *tcl.Interp, tmp: *std.testing.TmpDir, buf: []u8) !void {
    try it.init(std.testing.allocator);
    errdefer it.deinit();
    const C = tcl.interp.Capability;
    try it.allow(@backingInt(C.interp) | @backingInt(C.file) | @backingInt(C.channels) | @backingInt(C.package));
    try tcl.fsroot.setRoot(it, try std.fmt.bufPrint(buf, ".zig-cache/tmp/{s}", .{tmp.sub_path}));
}

test "package require reads the index files as tclPkgUnknown of Tcl does (#2625)" {
    if (comptime !tcl.interp.chan_supported) return error.SkipZigTest;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var it: tcl.Interp = undefined;
    var buf: [256]u8 = undefined;
    try pkgInterp(&it, &tmp, &buf);
    defer it.deinit();
    // An index file adds its folder to auto_path: the first call finds
    // the package of a folder below it.
    try std.testing.expectEqualStrings("1.0 1.0", try it.str(try it.eval(
        \\proc index {dir text} {file mkdir $dir; set f [open [file join $dir pkgIndex.tcl] w]; puts $f $text; close $f}
        \\set root [file join [pwd] search]
        \\index [file join $root lib] {if {[lsearch -exact $::auto_path $dir] == -1} {lappend ::auto_path $dir}}
        \\index [file join $root lib demo] {package ifneeded demo 1.0 {package provide demo 1.0}}
        \\lappend auto_path $root
        \\list [package require demo] [package require demo]
    )));
    // Two folders of auto_path have the same version: the first one wins.
    try std.testing.expectEqualStrings("first", try it.str(try it.eval(
        \\set root [file join [pwd] two]
        \\foreach name {first second} {
        \\    index [file join $root $name] "package ifneeded dup 1.0 {set ::from $name; package provide dup 1.0}"
        \\}
        \\lappend auto_path [file join $root first] [file join $root second]
        \\package require dup
        \\set ::from
    )));
    // A folder and a folder below it: the file of the folder itself is
    // read last, so it wins.
    try std.testing.expectEqualStrings("top", try it.str(try it.eval(
        \\set root [file join [pwd] below]
        \\index $root "package ifneeded dup2 1.0 {set ::from top; package provide dup2 1.0}"
        \\index [file join $root sub] "package ifneeded dup2 1.0 {set ::from below; package provide dup2 1.0}"
        \\lappend auto_path $root
        \\package require dup2
        \\set ::from
    )));
    // A folder in auto_path that is also below another folder of it: one
    // search reads its file one time.
    try std.testing.expectEqualStrings("1.0 1", try it.str(try it.eval(
        \\set root [file join [pwd] twice]
        \\set ::reads 0
        \\index [file join $root sub] {incr ::reads; package ifneeded demo2 1.0 {package provide demo2 1.0}}
        \\lappend auto_path $root [file join $root sub]
        \\list [package require demo2] $::reads
    )));
    // package forget, then package require: each call reads the files again.
    try std.testing.expectEqualStrings("1.0 1.0", try it.str(try it.eval(
        \\set root [file join [pwd] again]
        \\index [file join $root demo3] {package ifneeded demo3 1.0 {package provide demo3 1.0}}
        \\lappend auto_path $root
        \\set out [package require demo3]
        \\package forget demo3
        \\lappend out [package require demo3]
    )));
}

test "info script in a file that a safe child sources is the name that source got (#2632)" {
    if (comptime !tcl.interp.chan_supported) return error.SkipZigTest;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var it: tcl.Interp = undefined;
    var buf: [256]u8 = undefined;
    try pkgInterp(&it, &tmp, &buf);
    defer it.deinit();
    // The name has the token of the folder, not the real path, and it is
    // the name of before again after the file.
    try std.testing.expectEqualStrings("0 loaded 1 0 1", try it.str(try it.eval(
        \\set d [file join [pwd] safedemo]
        \\file mkdir $d
        \\set f [open $d/a.tcl w]; puts $f {set a loaded}; close $f
        \\set f [open $d/b.tcl w]
        \\puts $f {set me [info script]; source [file join [file dirname [info script]] a.tcl]}
        \\close $f
        \\set i [::safe::interpCreate]
        \\set t [::safe::interpAddToAccessPath $i $d]
        \\set out [list [catch {interp eval $i [list source $t/b.tcl]} r] $r]
        \\set me [interp eval $i {set me}]
        \\lappend out [expr {$me eq "$t/b.tcl"}] [string match *safedemo* $me] [expr {[interp eval $i {info script}] eq ""}]
    )));
}

test "a safe child that has the package msgcat has its commands (#2634)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const C = tcl.interp.Capability;
    try it.allow(@backingInt(C.interp) | @backingInt(C.package) | @backingInt(C.clock));
    try std.testing.expectEqualStrings("0 0 hello 1", try it.str(try it.eval(
        \\set i [interp create -safe]
        \\list [catch {interp eval $i {package require msgcat}}] [catch {interp eval $i {msgcat::mc hello}} r] $r [expr {[llength [interp eval $i {info commands ::msgcat::mc*}]] > 0}]
    )));
    // msgcat gives the child no command that reaches the host, and the
    // child has no capability more than before.
    try std.testing.expectEqualStrings("1 1 1 0", try it.str(try it.eval(
        \\list [catch {interp eval $i {open /etc/passwd}}] [catch {interp eval $i {msgcat::mcload /etc}}] [catch {interp eval $i {exec true}}] [llength [interp eval $i {info commands ::tcl::clock::SetMsg}]]
    )));
    // A strict safe child hides the commands, and does not say that it has
    // the package.
    it.safe_strict = true;
    try std.testing.expectEqualStrings("0 {}", try it.str(try it.eval(
        \\set s [interp create -safe]
        \\list [llength [interp eval $s {info commands ::msgcat::*}]] [interp eval $s {package provide msgcat}]
    )));
}

test "an alias and an event read a number in the release of the interpreter that runs" {
    const host = struct {
        fn now(_: ?*anyopaque) i64 {
            return 0;
        }
        fn sleep(_: ?*anyopaque, _: i64) void {}
    };
    // `010` is eight in Tcl 8.6 and ten in Tcl 9.1. The string is no
    // literal, so that each call reads it.
    const read = "proc ten {} {expr {[string trim { 010 }] + 0}}\n";
    inline for (.{ .{ tcl.interp.TclVersion.v9_1, "10", "8.6", "8" }, .{ tcl.interp.TclVersion.v8_6, "8", "9.1", "10" } }) |c| {
        for ([_]bool{ false, true }) |own| {
            var it: tcl.Interp = undefined;
            try it.init(t.allocator);
            defer it.deinit();
            it.child_own_heap = own;
            it.hosts.event = .{ .now = host.now, .sleep = host.sleep };
            try it.setTclVersion(c[0]);
            try it.allow(@backingInt(tcl.interp.Capability.interp) | @backingInt(tcl.interp.Capability.event));
            try expectCase(&it, read ++ "interp create -tcl " ++ c[2] ++ " c; c eval {" ++ read ++ "}; c alias up ten\n" ++
                "interp alias {} down c ten\nlist [ten] [c eval ten] [ten] [down] [ten] [c eval {list [ten] [up] [ten]}] [ten]", c[1] ++ " " ++ c[3] ++ " " ++ c[1] ++ " " ++ c[3] ++ " " ++ c[1] ++ " {" ++ c[3] ++ " " ++ c[1] ++ " " ++ c[3] ++ "} " ++ c[1]);
            try expectCase(&it, "c eval {after 0 {set x [ten]}}; after 0 {set x [ten]}; update; list [c eval {set x}] $x", c[3] ++ " " ++ c[1]);
            // A host runs the loop itself, in no script.
            _ = try it.eval("set x {}; after 0 {set x [ten]}");
            for (0..3) |_| _ = try tcl.event.doOne(&it, false, false);
            try expectCase(&it, "set x", c[1]);
        }
    }
}

test "interp subcommand errors name the subcommand, as in Tcl" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    // `interp slaves` names itself in the wrong-#-args message.
    try expectCase(&it, "interp slaves a b", "!wrong # args: should be \"interp slaves ?path?\"");
    // An empty word is a prefix of each subcommand: ambiguous, not bad.
    try expectCase(&it, "interp {}", "!ambiguous option \"\": must be alias, aliases, bgerror, cancel, children, create, debug, delete, eval, exists, expose, hide, hidden, issafe, invokehidden, limit, marktrusted, recursionlimit, slaves, share, target, or transfer");
    // The options of that message are in the order of Tcl.
    try expectCase(&it, "interp frob", "!bad option \"frob\": must be alias, aliases, bgerror, cancel, children, create, debug, delete, eval, exists, expose, hide, hidden, issafe, invokehidden, limit, marktrusted, recursionlimit, slaves, share, target, or transfer");
    // The count of the words is checked before the path is looked up.
    try expectCase(&it, "interp eval nosuch", "!wrong # args: should be \"interp eval path arg ?arg ...?\"");
    try expectCase(&it, "interp bgerror nosuch a b", "!wrong # args: should be \"interp bgerror path ?cmdPrefix?\"");
    try expectCase(&it, "interp debug nosuch a b c", "!wrong # args: should be \"interp debug path ?-frame ?bool??\"");
    try expectCase(&it, "interp expose nosuch a b c", "!wrong # args: should be \"interp expose path hiddenCmdName ?cmdName?\"");
    try expectCase(&it, "interp hide nosuch a b c", "!wrong # args: should be \"interp hide path cmdName ?hiddenCmdName?\"");
    try expectCase(&it, "interp limit nosuch", "!wrong # args: should be \"interp limit path limitType ?-option value ...?\"");
    // The empty word is a list element of the error code.
    try expectCase(&it, "set c [catch {interp {}} m o]; dict get $o -errorcode", "TCL LOOKUP INDEX option {}");
}

test "interp cancel of the current interpreter ends the command, as in Tcl" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    // A catch around `interp cancel` sees the cancel at the command,
    // with no later check point to deliver it.
    try expectCase(&it, "proc p {} {set c [catch {interp cancel} m]; return \"c:$c m:$m\"}; p", "c:1 m:eval canceled");
    try expectCase(&it, "list [catch {interp cancel} m] $m", "1 {eval canceled}");
    // A path that names the current interpreter gives the same result.
    try expectCase(&it, "list [catch {interp cancel {}} m] $m", "1 {eval canceled}");
}

test "no block of the counter grows in place, so the count of an arena is the same at each address" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    const a = it.counter.allocator();
    const used = it.counter.used;
    const mem = try a.alignedAlloc(u8, .@"16", 288);
    defer a.free(mem);
    // The test allocator has room up to 512 bytes, and the counter still refuses.
    try t.expect(!a.rawResize(mem, .@"16", 432, @returnAddress()));
    try t.expectEqual(used + 288, it.counter.used);
}

test "the memory limit of a child counts the text of its result" {
    // The list names one string of 5,000 bytes 4,000 times: 20 MB of text.
    const big = "[lrepeat 4000 [string repeat y 5000]]";
    const over = "1 {memory limit exceeded} {TCL LIMIT MEMORY}";
    for ([_]bool{ false, true }) |own_heap| {
        var it: tcl.Interp = undefined;
        try it.init(t.allocator);
        defer it.deinit();
        try it.allow(@backingInt(tcl.interp.Capability.interp));
        it.child_own_heap = own_heap;
        _ = try it.eval(
            \\proc up args {llength $args}
            \\proc try1 args {
            \\    interp create -safe c; interp limit c memory -value 1000000; c alias up up
            \\    set r [list [catch $args m o] $m [dict get [dict merge {-errorcode NONE} $o] -errorcode]]
            \\    lappend r [catch {c eval {list 5 6}} m] $m
            \\    interp delete c
            \\    return $r
            \\}
        );
        inline for (.{
            "c eval {set x " ++ big ++ "}",
            "c eval {list a " ++ big ++ "}",
            "c eval {error " ++ big ++ "}",
            "c eval {error a b " ++ big ++ "}",
            "c eval {return -code 5 " ++ big ++ "}",
            "c eval {up " ++ big ++ "}",
            "c eval {return -code error " ++ big ++ "}",
            "c eval {return -code error -errorinfo " ++ big ++ " m}",
            "c eval {error m " ++ big ++ "}",
            "c eval {proc f {} {return -code error -errorinfo " ++ big ++ " m}; f}",
            "c eval {interp alias {} a2 {} up; a2 " ++ big ++ "}",
        }) |script| try expectCase(&it, "try1 " ++ script, over ++ " 0 {5 6}");
        // A text that fits still comes back.
        try expectCase(&it, "try1 c eval {list 7 8}", "0 {7 8} NONE 0 {5 6}");
        try expectCase(&it, "interp create c; interp limit c memory -value 1000000; string length [c eval {lrepeat 10 [string repeat y 5999]}]", "59999");
    }
}

test "the count of the text of a very deep list needs no deep native stack" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    _ = try it.eval("interp create c; interp limit c memory -value 100000000");
    const child = try @import("child.zig").resolve(&it, .{ .str = "c" });
    // The test reads the variable: the text of this list as a result would
    // copy about 25 GB.
    it.mem_limit = 200 << 20;
    _ = try it.eval("c eval {set l x; for {set i 0} {$i < 100000} {incr i} {set l [list $l {}]}; llength $l}");
    const deep = try child.getVarPlain("l");
    try t.expect(deep == .list);
    // A list that names one list 9,000,000 times: the count ends early.
    _ = try it.eval("c eval {set l x; for {set i 0} {$i < 198} {incr i} {set l [list $l]}; set m [lrepeat 3000 [lrepeat 3000 $l]]; llength $m}");
    const t0 = std.Io.Clock.awake.now(t.io);
    try @import("interplimit.zig").textCheck(child, try child.getVarPlain("m"));
    try t.expect(t0.untilNow(t.io, .awake).toMilliseconds() < 2000);
    const Run = struct {
        fn go(c: *tcl.Interp, v: tcl.Value, ok: *bool) void {
            @import("interplimit.zig").textCheck(c, v) catch return;
            ok.* = true;
        }
    };
    var ok = false;
    const th = try std.Thread.spawn(.{ .stack_size = 512 << 10 }, Run.go, .{ child, deep, &ok });
    th.join();
    try t.expect(ok);
}

test "a wrong count of stray bytes does not turn off the hard cap of a child (#2678)" {
    const Owner = @import("heapowner.zig").Owner;
    // All of the bytes count as stray, and the cap still holds.
    const all: Owner = .{ .bytes = 10 << 20, .stray = 10 << 20, .limit = 2 << 20 };
    try std.testing.expect(all.capped(0) != null);
    try std.testing.expectEqual(@as(usize, 8 << 20), all.held());
    // A small limit has a cap 1 MiB above it, and true stray bytes fit there.
    const small: Owner = .{ .bytes = 1_100_000, .stray = 1_000_000, .limit = 100_000 };
    try std.testing.expectEqual(@as(usize, 100_000), small.held());
    try std.testing.expect(small.capped(0) == null);
}

/// The highest address of a frame with many words, for the test below.
noinline fn deepTop(n: usize) usize {
    var words: [200]usize = undefined;
    for (&words, 0..) |*w, i| w.* = n +% i;
    std.mem.doNotOptimizeAway(&words);
    return @intFromPtr(&words) + @sizeOf(@TypeOf(words));
}

test "the entry of a child is above each frame that it runs, and below its caller" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    _ = try it.eval("interp create k");
    const child = @import("child.zig");
    const k = try child.resolve(&it, .{ .str = "k" });
    var here: usize = 1;
    std.mem.doNotOptimizeAway(&here);
    const s = child.enter(&it, k);
    const top = deepTop(here);
    const at = k.entry_sp;
    child.leave(&it, k, s);
    try std.testing.expect(top <= at);
    try std.testing.expect(@intFromPtr(&here) >= at);
}

test "the memory limit of a child holds inside one command (#2678)" {
    // Each script asks for much more than twice the limit of 8 MB in one
    // command. The parent has 200 MB, and goes on.
    for ([_]bool{ false, true }) |own| for ([_][]const u8{
        "string length [join [lrepeat 20000 [string repeat a 1000]] [string repeat - 19000]]",
        "catch {string length [lrepeat 4000 [string repeat a 300000]]}; set x still",
        "catch {[lrepeat 4000 [string repeat a 300000]]}; set x still",
        "string length [string repeat a 100000000]",
        "interp create g; catch {g eval {string repeat a 100000000}}; set x still",
        "interp create g; g eval {interp alias {} r {} string repeat}; catch {g eval {r a 100000000}}; set x still",
    }) |script| {
        var it: tcl.Interp = undefined;
        try it.init(t.allocator);
        defer it.deinit();
        it.child_own_heap = own;
        it.mem_limit = 200_000_000;
        try it.allow(@backingInt(tcl.interp.Capability.interp));
        try it.setVar("::script", .{ .str = script });
        const r = it.eval(
            \\interp create c; interp limit c memory -value 8000000
            \\interp alias {} rep c string repeat
            \\set out [list [catch {c eval $script} m o] $m [dict get $o -errorcode]]
            \\lappend out [catch {rep a 100000000} m] $m [rep a 3]
            \\lappend out [c eval {string length [string repeat a 1000]}] [string length [string repeat a 50000000]]
        ) catch |e| {
            std.debug.print("script: {s}: {s}\n", .{ script, try it.str(it.result) });
            return e;
        };
        try t.expectEqualStrings("1 {memory limit exceeded} {TCL LIMIT MEMORY} 1 {memory limit exceeded} aaa 1000 50000000", try it.str(r));
        // The most that the tree held: the cap, and the 50 MB of the parent.
        try t.expect(it.counter.mem_peak < 120_000_000);
    };
}

test "the delete and the cancel of an interpreter stop a script that runs below it (#2599)" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    it.compute_limit = 50_000_000;
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    _ = try it.eval(
        \\proc run {act path body} {
        \\    catch {interp delete s}
        \\    interp create s; interp create {s t}; interp create {s t u}
        \\    interp alias $path A {} act; proc act {} $act
        \\    set r [list [catch {interp eval $path $body} m o] $m]
        \\    if {[lindex $r 0]} {lappend r [lrange [dict get $o -errorcode] 0 1]}
        \\    set r
        \\}
    );
    const cases = [_][2][]const u8{
        .{ "run {interp delete s} {s t} {A; set z 1}", "1 {attempt to call eval in deleted interpreter} {TCL IDELETE}" },
        .{ "run {interp delete s} {s t u} {A; while 1 {incr z}}", "1 {attempt to call eval in deleted interpreter} {TCL IDELETE}" },
        // A catch in the child does not keep it alive.
        .{ "run {interp delete s} {s t} {catch A; set z 1}", "1 {attempt to call eval in deleted interpreter} {TCL IDELETE}" },
        .{ "run {interp cancel s} {s t} {A; set z 1}", "1 {eval canceled} {TCL CANCEL}" },
        .{ "run {interp cancel s} {s t u} {A; while 1 {incr z}}", "1 {eval canceled} {TCL CANCEL}" },
        .{ "run {interp cancel -unwind s} {s t} {catch A; set z 1}", "1 {eval unwound} {TCL CANCEL}" },
        // The result word is for the named interpreter only.
        .{ "run {interp cancel -- s stop} {s t} {A; set z 1}", "1 {eval canceled} {TCL CANCEL}" },
        .{ "run {interp cancel -- s stop} s {A; set z 1}", "1 stop {TCL CANCEL}" },
        // A catch around the call sees the cancel, and it comes one time.
        .{ "run {interp cancel s} {s t} {set r [catch A m]; list $r $m}", "0 {1 {eval canceled}}" },
        .{ "run {interp cancel s} s {set r [catch {interp eval t {}; A} m]; list $r $m}", "0 {1 {eval canceled}}" },
        // An idle interpreter below gives the error at its next script.
        .{ "run {interp cancel s} s {catch A; interp eval t {set z 5}}", "1 {eval canceled} {TCL CANCEL}" },
        // The next `interp eval` in the canceled one drops that cancel.
        .{ "run {interp cancel s; catch {interp eval s {}}; interp eval {s t u} {set z 5}} {s t} {catch A m; set m}", "0 {eval canceled}" },
        .{ "run {interp cancel {s t}} s {A; set z 5}", "0 5" },
        .{ "run {interp cancel {s t}} s {A; interp eval t {set z 5}}", "1 {eval canceled} {TCL CANCEL}" },
    };
    for (cases) |c| try expectCase(&it, c[0], c[1]);
}

test "the delete of an alias or of a child deletes its import, not the import alone (#2599)" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    try expectCase(&it,
        \\namespace eval n {namespace export x}; interp alias {} n::x {} list A
        \\namespace eval im {namespace import ::n::x}; interp alias {} n::x {}
        \\list [info commands n::x] [info commands im::x]
    , "{} {}");
    try expectCase(&it,
        \\interp create kk; namespace eval n2 {namespace export kk}; rename kk n2::kk
        \\namespace eval im2 {namespace import ::n2::kk}; interp delete kk
        \\list [info commands n2::kk] [info commands im2::kk]
    , "{} {}");
    // The command of the child goes also below a trace, and when it is hidden.
    try expectCase(&it,
        \\interp create k1; proc T args {}; trace add execution k1 enter T; rename k1 k2; interp delete k1
        \\interp create k3; interp hide {} k3 k4; interp delete k3
        \\list [info commands k2] [interp hidden]
    , "{} {}");
}

test "a cancel or a delete inside a nested call stops the script around it too (#2599)" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    it.compute_limit = 50_000_000;
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    // E runs a script in an interpreter, by an alias into this one. The
    // result has the turns that the loop still made.
    _ = try it.eval(
        \\proc E {path body} {interp eval $path $body}
        \\proc N {} {incr ::n}
        \\proc run {act path body} {
        \\    catch {interp delete s}
        \\    interp create s; interp create {s t}; set ::n 0
        \\    foreach p {s {s t}} {foreach c {A E N} {interp alias $p $c {} $c}}
        \\    proc A {} $act
        \\    set r [catch {interp eval $path "$body; while 1 {N}"} m]
        \\    list $::n $r $m
        \\}
    );
    const gone = "0 1 {attempt to call eval in deleted interpreter}";
    const cases = [_][2][]const u8{
        .{ "run {interp delete s} s {E s A}", gone },
        .{ "run {interp delete s} {s t} {E {s t} A}", gone },
        .{ "run {interp delete s} s {catch {E s {A; set x 1}}}", gone },
        // The catch is in another interpreter, which stays.
        .{ "run {interp delete {s t}} {s t} {E s {catch {E {s t} {A; set x 1}}}}", gone },
        .{ "run {interp cancel s} s {E s A}", "0 1 {eval canceled}" },
        .{ "run {interp cancel -unwind s} s {E s A}", "0 1 {eval unwound}" },
        // The child goes on after its own `catch`. The one above it, which
        // waits, gets the cancel at the end of the call.
        .{ "run {interp cancel s} s {catch {interp eval t {catch A; set z 5}} m; error [list $m]}", "0 1 {{eval canceled}}" },
        // The one above runs in the call too: the scripts below end with it.
        .{ "run {interp delete s} {s t} {catch {E s {catch A}}}", gone },
        .{ "run {interp cancel -unwind {s t}} {s t} {E s {catch {E {s t} A}}}", "0 1 {eval unwound}" },
    };
    for (cases) |c| try expectCase(&it, c[0], c[1]);
}

test "a new child of an interpreter with a waiting cancel runs its scripts (#2599)" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    it.compute_limit = 50_000_000;
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    try expectCase(&it,
        \\interp create s
        \\list [catch {interp cancel {}} m] $m [interp create {s u}] [interp eval {s u} {set x 1}] [interp eval {s u} {incr x}]
    , "1 {eval canceled} {s u} 1 2");
    try expectCase(&it,
        \\interp create r; interp cancel r
        \\list [interp create {r u}] [catch {interp eval {r u} {set x 1}} m] $m [interp eval {r u} {set x 2}]
    , "{r u} 0 1 2");
}

test "an unwind of an idle interpreter ends each later interp eval, as in Tcl" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    it.compute_limit = 50_000_000;
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    _ = try it.eval(
        \\proc fresh {} {catch {interp delete g}; interp create g; interp alias g stop {} interp cancel -unwind g}
        \\proc e {{s {set x 1}}} {
        \\    set r [list [catch {interp eval g $s} m o] $m]
        \\    if {[lindex $r 0]} {lappend r [dict get $o -errorcode]}
        \\    set r
        \\}
    );
    const halt = "{1 halt {TCL CANCEL IUNWIND halt}}";
    const two = "{1 two {TCL CANCEL IUNWIND two}}";
    const cases = [_][2][]const u8{
        .{ "fresh; interp cancel -unwind g halt; list [e] [e] [e]", halt ++ " " ++ halt ++ " " ++ halt },
        .{ "fresh; interp cancel -unwind g; e; e", "1 {eval unwound} {TCL CANCEL IUNWIND {eval unwound}}" },
        // The words of the last cancel count.
        .{ "fresh; interp cancel -unwind g one; e; interp cancel -unwind g two; list [e] [e]", two ++ " " ++ two },
        // A new interpreter of the same name has no cancel.
        .{ "fresh; interp cancel -unwind g; e; fresh; e", "0 1" },
        // The controls: these end with one script.
        .{ "fresh; interp cancel g halt; list [e] [e]", "{1 halt {TCL CANCEL ICANCEL halt}} {0 1}" },
        .{ "fresh; list [e {stop; set a 1}] [e] [e]", "{1 {eval unwound} {TCL CANCEL IUNWIND {eval unwound}}} {0 1} {0 1}" },
        .{ "fresh; list [e {catch {stop; set a 1}; set b 1}] [e]", "{1 {eval unwound} {TCL CANCEL IUNWIND {eval unwound}}} {0 1}" },
    };
    for (cases) |c| try expectCase(&it, c[0], c[1]);
}

test "interp create names the path of the parent that is missing, as in Tcl" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    _ = try it.eval("interp create p; proc c w {list [catch {interp create $w} m o] $m [dict get $o -errorcode]}");
    const cases = [_][2][]const u8{
        .{ "c {a b}", "1 {could not find interpreter \"a\"} {TCL LOOKUP INTERP a}" },
        .{ "c {p {b c} d}", "1 {could not find interpreter \"p {b c}\"} {TCL LOOKUP INTERP {p {b c}}}" },
        // Only the last word goes, also when the first one is missing.
        .{ "c {a b c}", "1 {could not find interpreter \"a b\"} {TCL LOOKUP INTERP {a b}}" },
        .{ "interp create {p q}", "p q" },
    };
    for (cases) |c| try expectCase(&it, c[0], c[1]);
}

test "a collection in the call of a dynamic name and in the compile of foreach" {
    for (1..21) |stress| {
        var it: tcl.Interp = undefined;
        try it.init(t.allocator);
        defer it.deinit();
        it.setGcStress(@intCast(stress));
        // Each site is new, and the name is one that the site before used.
        try expectCase(&it,
            \\foreach i {1 2 3 4} {proc cmd$i {} {return x}}
            \\set r {}
            \\foreach i {1 2 3 4} {set n cmd$i; append r [$n][$n][$n][$n][$n][$n][$n][$n]}
            \\set r
        , "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx");
        // The backslash gives each name memory of its own.
        try expectCase(&it,
            \\proc f l {
            \\    foreach {\x61lpha \x62eta} $l {append out $alpha $beta}
            \\    foreach {\x67amma \x64elta} $l {append out $gamma $delta}
            \\    foreach {\x65ta \x74heta} $l {append out $eta $theta}
            \\    foreach {\x69ota \x6bappa} $l {append out $iota $kappa}
            \\    list $out [lsort [info locals]]
            \\}
            \\f {1 2 3 4}
        , "1234123412341234 {alpha beta delta eta gamma iota kappa l out theta}");
    }
}

test "an old copy of the command of a deleted child only gives an error" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    _ = try it.eval(
        \\proc fresh {} {
        \\    catch {interp delete p}; interp create p
        \\    p eval {
        \\        proc old {} {
        \\            interp create k
        \\            namespace eval src {namespace export *}; rename k ::src::k
        \\            foreach i {1 2 3} {namespace eval d$i {namespace import ::src::k}}
        \\        }
        \\        old
        \\    }
        \\}
        \\proc limited n {
        \\    fresh; interp limit p command -value [expr {[p eval {info cmdcount}] + $n}] -granularity 1
        \\    catch {p eval {interp delete k}}
        \\    interp limit p command -value {}
        \\    p eval {foreach i {1 2 3} {catch {::d${i}::k eval {set a 1}}; catch {rename ::d${i}::k {}}}; interp children}
        \\}
        \\proc again {} {
        \\    fresh
        \\    p eval {
        \\        trace add command ::d1::k delete {apply {args {catch {interp delete k}; interp create k}}}
        \\        interp delete k; catch {::d3::k eval {set a 1}}
        \\        list [interp children] [k eval {set a 1}]
        \\    }
        \\}
    );
    // A command limit stops the delete at each step.
    var n: usize = 1;
    while (n < 24) : (n += 1) {
        var buf: [32]u8 = undefined;
        _ = try it.eval(try std.fmt.bufPrint(&buf, "limited {d}", .{n}));
    }
    // A delete trace makes a new child with the same name, which stays.
    try expectCase(&it, "again", "k 1");
}

test "a delete trace that makes a new child each time does not hold a delete" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    // The delete trace of an import.
    try expectCase(&it,
        \\interp create p
        \\p eval {
        \\    proc mk args {
        \\        set k k[incr ::n]; interp create $k
        \\        namespace eval src$k {namespace export *}; rename $k ::src${k}::$k
        \\        namespace eval d$k [list namespace import ::src${k}::$k]
        \\        trace add command ::d${k}::$k delete ::mk
        \\    }
        \\    mk
        \\}
        \\interp delete p; interp exists p
    , "0");
}

test "a channel handler that makes a new child at each end does not hold a delete" {
    if (comptime !tcl.interp.chan_supported) return;
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    const root = "zig-out/child-again";
    const cwd = std.Io.Dir.cwd();
    cwd.deleteTree(t.io, root) catch {};
    try cwd.createDirPath(t.io, root);
    defer cwd.deleteTree(t.io, root) catch {};
    try @import("fsroot.zig").setRoot(&it, root);
    try it.allow(@backingInt(tcl.interp.Capability.interp) | @backingInt(tcl.interp.Capability.channels));
    try expectCase(&it,
        \\interp create p
        \\p eval {
        \\    proc mk args {
        \\        set k k[incr ::n]; interp create $k; $k alias mk mk
        \\        $k eval {
        \\            proc h {op id args} {
        \\                if {$op eq "finalize"} mk
        \\                if {$op eq "initialize"} {return {initialize finalize watch read}}
        \\            }
        \\            chan create read h
        \\        }
        \\    }
        \\    mk
        \\}
        \\interp delete p; interp exists p
    , "0");
}

test "the heap has no pointer to a deleted interpreter" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    it.compute_limit = 500_000_000;
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    it.setGcStress(7);
    for (0..8) |_| {
        _ = try it.eval("interp create s; interp delete s");
        try t.expect(it.heap.roots_ctx == @as(*anyopaque, @ptrCast(&it)));
    }
    try expectCase(&it,
        \\interp create s; interp limit s memory -value 20000000
        \\interp eval s {for {set i 0} {$i < 20} {incr i} {interp create c; interp delete c; lrepeat 1500 $i}; set i}
    , "20");
}

test "a handler or a trace deletes an interpreter that a command works on" {
    if (comptime !tcl.interp.chan_supported) return;
    const cwd = std.Io.Dir.cwd();
    const root = "zig-out/child-held";
    cwd.deleteTree(t.io, root) catch {};
    try cwd.createDirPath(t.io, root);
    defer cwd.deleteTree(t.io, root) catch {};
    for ([_][]const u8{
        // The handler of a channel of the child deletes the parent.
        \\interp create p; interp create {p x}; proc die {} {interp delete p}; interp alias {p x} die {} die
        \\interp eval {p x} {proc h {o i args} {if {$o eq {finalize}} {catch die}; if {$o eq {initialize}} {return {initialize finalize watch read}}}; chan create read h}
        \\interp delete {p x}; lappend l [string repeat x 200000]; set l ok
        ,
        // A delete trace of an import deletes the parent.
        \\interp create p; interp create {p x}; proc die {args} {interp delete p}; interp alias p die {} die
        \\p eval {namespace eval s {namespace export *}; rename x ::s::x; namespace eval d {namespace import ::s::x}; trace add command ::d::x delete die}
        \\interp delete {p x}; set l ok
        ,
        // A close deletes the interpreter of the handler.
        \\interp create p; proc die {args} {interp delete p}; interp alias p die {} die
        \\set c [p eval {proc h {o i args} {if {$o eq {finalize}} {catch die}; if {$o eq {initialize}} {return {initialize finalize watch read}}}; chan create read h}]
        \\catch {interp transfer p $c {}}; catch {close $c}; set l ok
        ,
        // Two deletes in a script, and one has the handler of the other.
        \\interp create O; interp create X
        \\set c [O eval {proc h {o i args} {if {$o eq {initialize}} {return {initialize finalize watch read}}}; chan create read h}]
        \\interp transfer O $c X
        \\proc die {} {interp delete X; interp delete O}
        \\interp alias X die {} die
        \\catch {X eval {die; set a 1}}; lappend l [string repeat x 200000]; set l ok
        ,
        // An alias of an interpreter that still runs goes into a deleted one.
        \\interp create O; interp create X; O eval {proc foo args {}}
        \\proc die {} {interp delete X; interp delete O; lappend ::l [string repeat x 200000]}
        \\interp alias X die {} die; interp alias X foo O foo
        \\X eval {proc h {o i args} {if {$o eq {finalize}} {catch foo}; if {$o eq {initialize}} {return {initialize finalize watch read}}}; chan create read h}
        \\catch {X eval {die; set a 1}}; lappend l [string repeat x 200000]; set l ok
        ,
        // A pop deletes the interpreter of the transform.
        \\interp create O; proc die {} {interp delete O}; interp alias O die {} die
        \\set c [O eval {proc h {o i args} {if {$o eq {finalize}} {die}; if {$o eq {initialize}} {return {initialize finalize watch read write}}}; proc t {o i args} {if {$o eq {finalize}} {die}; if {$o eq {initialize}} {return {initialize finalize read write}}; lindex $args 0}; set c [chan create {read write} h]; chan push $c t; set c}]
        \\interp transfer O $c {}; catch {chan pop $c}; catch {puts $c a; flush $c}; catch {close $c}; set l ok
        ,
        // A write deletes the interpreter of the handler.
        \\interp create O; proc die {} {catch {close $::c}; interp delete O}; interp alias O die {} die
        \\set c [O eval {proc h {o i args} {if {$o eq {write}} {die; return 1}; if {$o eq {initialize}} {return {initialize finalize watch read write}}};  chan create {read write} h}]
        \\interp transfer O $c {}; catch {puts $c aaaaaaa; flush $c} m; catch {close $c}; set l ok
        ,
    }) |script| for ([_]u32{ 0, 7 }) |stress| {
        var it: tcl.Interp = undefined;
        try it.init(t.allocator);
        defer it.deinit();
        try @import("fsroot.zig").setRoot(&it, root);
        try it.allow(@backingInt(tcl.interp.Capability.interp) | @backingInt(tcl.interp.Capability.channels));
        it.setGcStress(stress);
        try expectCase(&it, script, "ok");
        try t.expect(it.apart == null and it.leaving == 0);
    };
}

test "the heap has no pointer to an interpreter whose set-up failed" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    _ = try it.eval("interp create s");
    const s = it.children.get("s").?.it;
    var failed: u32 = 0;
    var m: u32 = 100_000;
    while (m < 6_000_000) : (m += 70_000) {
        var buf: [200]u8 = undefined;
        const r = try it.eval(try std.fmt.bufPrint(&buf,
            \\interp limit s memory -value {d}; set r [catch {{interp create {{s c}}}}]
            \\interp limit s memory -value {{}}; catch {{interp delete {{s c}}}}; set r
        , .{m}));
        if (r.int != 0) failed += 1;
        const root = it.heap.roots_ctx;
        try t.expect(root == @as(*anyopaque, @ptrCast(&it)) or root == @as(*anyopaque, @ptrCast(s)));
    }
    try t.expect(failed > 0);
}
