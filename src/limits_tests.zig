//! Tests of the compute limit, the memory limit, the depth of the
//! nesting, and `compact`.
//!
//! meter_tests.zig has the charge of each command, and oom_tests.zig a
//! host with no memory.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const tcl = @import("ztcl.zig");
const testkit = @import("testkit.zig");
const modules = @import("modules.zig");
const check = testkit.check;
const evalStr = testkit.evalStr;
const callCompact = testkit.callCompact;

test "deep nesting is an error and no crash" {
    const a = std.testing.allocator;
    var it: tcl.Interp = undefined;
    try it.init(a);
    defer it.deinit();
    const n = 100_000;
    const brackets = try a.alloc(u8, n);
    defer a.free(brackets);
    @memset(brackets, '[');
    try std.testing.expectError(error.TclError, it.eval(brackets));
    const parens = try std.fmt.allocPrint(a, "expr {{{s}}}", .{brackets});
    defer a.free(parens);
    @memset(parens[6 .. 6 + n], '(');
    try std.testing.expectError(error.TclError, it.eval(parens));
    @memset(parens[6 .. 6 + n], '-');
    try std.testing.expectError(error.TclError, it.eval(parens));
    // A long chain of operators makes a deep tree.
    var chain: std.ArrayList(u8) = .empty;
    defer chain.deinit(a);
    try chain.appendSlice(a, "expr {1");
    for (0..n) |_| try chain.appendSlice(a, "+1");
    try chain.append(a, '}');
    try std.testing.expectError(error.TclError, it.eval(chain.items));
    try std.testing.expectEqualStrings("the expression is too large", try it.str(it.result));
}

test "the compute limit stops a long script" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = 1000;
    try std.testing.expectError(error.TclError, it.eval("set i 0; while {1} {incr i}"));
    try std.testing.expectEqualStrings("compute limit reached", try it.str(it.result));
    // A higher compute limit lets the interpreter run again.
    it.compute_limit = 1000;
    const v = try it.eval("set i");
    try std.testing.expect(v.asInt().? > 100);
}

test "a loop body and a braced expr compile once" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("proc sum n {set s 0; for {set i 0} {$i < $n} {incr i} {set s [expr {$s + $i}]}; return $s}");
    _ = try it.eval("sum 10");
    const before = it.heap.bytes;
    const v = try it.eval("sum 20000");
    try std.testing.expectEqual(@as(?i64, 199990000), v.asInt());
    // 20 000 passes add no memory: the words of a command live on a
    // stack, and an integer needs no allocation.
    try std.testing.expect(it.heap.bytes - before < 64 * 1024);
}

test "the memory limit stops a script, and reset frees the script data" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.mem_limit = it.memUsed() + (1 << 20);
    try std.testing.expectError(error.TclError, it.eval("set s x; while {1} {catch {append s $s$s}}"));
    try std.testing.expectEqualStrings("the script used too much memory", try it.str(it.result));
    try it.reset();
    const v = try it.eval("info exists s");
    try std.testing.expectEqual(@as(?i64, 0), v.asInt());
}

/// A child allocator that grows a block in place only when `in_place`
/// is true. Otherwise each growth is a copy to a new block.
const MoveAlloc = struct {
    child: std.mem.Allocator,
    in_place: bool,
    /// The count of the blocks that grew in place.
    grown: usize = 0,

    fn allocator(m: *MoveAlloc) std.mem.Allocator {
        return .{ .ptr = m, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }
    fn alloc(ctx: *anyopaque, len: usize, a: std.mem.Alignment, ra: usize) ?[*]u8 {
        const m: *MoveAlloc = @ptrCast(@alignCast(ctx));
        return m.child.rawAlloc(len, a, ra);
    }
    fn resize(ctx: *anyopaque, mem: []u8, a: std.mem.Alignment, n: usize, ra: usize) bool {
        const m: *MoveAlloc = @ptrCast(@alignCast(ctx));
        if (n > mem.len and !m.in_place) return false;
        if (!m.child.rawResize(mem, a, n, ra)) return false;
        if (n > mem.len) m.grown += 1;
        return true;
    }
    fn remap(ctx: *anyopaque, mem: []u8, a: std.mem.Alignment, n: usize, ra: usize) ?[*]u8 {
        const m: *MoveAlloc = @ptrCast(@alignCast(ctx));
        if (n > mem.len and !m.in_place) return null;
        const p = m.child.rawRemap(mem, a, n, ra) orelse return null;
        if (n > mem.len) m.grown += 1;
        return p;
    }
    fn free(ctx: *anyopaque, mem: []u8, a: std.mem.Alignment, ra: usize) void {
        const m: *MoveAlloc = @ptrCast(@alignCast(ctx));
        m.child.rawFree(mem, a, ra);
    }
};

/// The compute units, the memory count, and the peak of one run of
/// `script` at the memory limit `limit`, with the collector off. `grown`
/// gets the count of the growths in place.
fn moveRun(in_place: bool, limit: usize, script: []const u8, grown: *usize) ![3]usize {
    // On Linux, `page_allocator` grows a block with `mremap`.
    var m: MoveAlloc = .{ .child = std.heap.page_allocator, .in_place = in_place };
    defer grown.* += m.grown;
    var it: tcl.Interp = undefined;
    try it.init(m.allocator());
    defer it.deinit();
    it.gc.on = false;
    it.mem_limit = limit;
    it.compute_limit = 1_000_000;
    _ = it.eval(script) catch {};
    return .{ 1_000_000 - @as(usize, @intCast(it.compute_limit)), it.memUsed(), it.counter.mem_peak };
}

test "the memory limit stops a script at the same point when the allocator grows a block in place or copies it" {
    // The JIT regions change the free addresses of the child allocator,
    // and so the growths that it does in place. The dict is the script
    // that reaches the limit in a growth most often: with a check of only
    // the added bytes in `Counting`, 12 of its 81 limits differ. The two
    // others have fewer limits, as each run starts an interpreter.
    const Case = struct { script: []const u8, step: usize };
    for ([_]Case{
        .{ .script = "set i 0; while 1 {dict set d [incr i] 1}", .step = 9973 },
        .{ .script = "set s {}; while 1 {append s [string repeat ab 500]}", .step = 49_999 },
        .{ .script = "set n 1000; while 1 {set l [split [string repeat \"ab\\n\" $n] \\n]; incr n 1000}", .step = 49_999 },
    }) |case| {
        var in_place: usize = 0;
        var copied: usize = 0;
        var limit: usize = 200_000;
        while (limit < 1_000_000) : (limit += case.step) {
            const a = try moveRun(true, limit, case.script, &in_place);
            const b = try moveRun(false, limit, case.script, &copied);
            try std.testing.expectEqual(a, b);
        }
        // A run with no growth in place compares nothing.
        try std.testing.expect(in_place > 0);
        try std.testing.expectEqual(@as(usize, 0), copied);
    }
}

test "a block that grows in place meets the hard cap at the same byte as a block that is copied" {
    // The scripts of the test above reach the cap in a growth only by
    // chance, and none of them does it within the old length of a block.
    // Here one block grows exactly to the cap, and then one byte above.
    const old_len = 10_000;
    var buf: [64 << 10]u8 = undefined;
    for ([_]usize{ 0, 1, old_len }) |over| {
        var seen: [2][4]usize = undefined;
        for ([_]bool{ true, false }, &seen) |in_place, *row| {
            var it: tcl.Interp = undefined;
            try it.init(std.testing.allocator);
            defer it.deinit();
            // The last block of a fixed buffer always has room behind it.
            var fixed: std.heap.FixedBufferAllocator = .init(&buf);
            var m: MoveAlloc = .{ .child = fixed.allocator(), .in_place = in_place };
            const host = it.counter.child;
            it.counter.child = m.allocator();
            defer it.counter.child = host;
            const before = it.memUsed();
            // An even count, as the cap is twice the limit.
            const len = old_len + before % 2;
            const a = it.counter.allocator();
            var block = try a.alloc(u8, len);
            defer a.free(block);
            it.mem_limit = (it.memUsed() + 20_000) / 2;
            const fits = if (a.realloc(block, 20_000 + over)) |b| blk: {
                block = b;
                break :blk true;
            } else |_| false;
            row.* = .{ @intFromBool(fits), @intFromBool(it.counter.refused), it.memUsed() - before, it.counter.mem_peak - before };
            try std.testing.expectEqual(over == 0, fits);
            try std.testing.expectEqual(over != 0, it.counter.refused);
            // A run with no growth in place compares nothing.
            try std.testing.expectEqual(@as(usize, @intFromBool(in_place and over == 0)), m.grown);
        }
        try std.testing.expectEqual(seen[0], seen[1]);
    }
}

test "a request above twice the memory limit stops the script, and catch cannot catch it" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.gc.on = false;
    it.mem_limit = 8 << 20;
    const r = it.eval("set n 0; catch {string length [string repeat x 64000000]}; incr n");
    try std.testing.expectError(error.TclError, r);
    try std.testing.expectEqualStrings("the script used too much memory", try it.str(it.result));
    try std.testing.expectEqualStrings("the script used too much memory", try it.str(try it.getVarPlain("::errorInfo")));
    try std.testing.expect(it.counter.mem_peak <= 2 * it.mem_limit);
    try std.testing.expect(!it.overLimit());
    const v = try it.eval("set n");
    try std.testing.expectEqual(@as(?i64, 0), v.asInt());
}

test "binary format of a count up to 256 MiB stops at the memory limit" {
    // The count is below the cap of a value, so only the memory limit
    // stops it, before the allocation (binary-17.4).
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.gc.on = false;
    it.mem_limit = 8 << 20;
    try std.testing.expectError(error.TclError, it.eval("binary format a200000000 A"));
    try std.testing.expectEqualStrings("the script used too much memory", try it.str(it.result));
    try std.testing.expect(it.counter.mem_peak <= 2 * it.mem_limit);
    try std.testing.expectError(error.TclError, it.eval("binary format a268435457 A"));
    try std.testing.expectEqualStrings("the count of a binary field is too large", try it.str(it.result));
}

test "after a memory error, the next eval runs and the limit still holds" {
    // The bomb leaves `s` live above the limit. The next eval must run,
    // and a second bomb must stop at the hard cap.
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.mem_limit = 16 << 20;
    it.compute_limit = 10_000_000;
    const bomb = "set s x; catch {while 1 {append s $s}}";
    try std.testing.expectError(error.TclError, it.eval(bomb));
    try std.testing.expectEqualStrings("the script used too much memory", try it.str(it.result));
    try std.testing.expect(it.memUsed() > it.mem_limit);
    const v = try it.eval("set x 1; expr {$x+1}");
    try std.testing.expectEqual(@as(?i64, 2), v.asInt());
    try std.testing.expectError(error.TclError, it.eval(bomb));
    try std.testing.expectEqualStrings("the script used too much memory", try it.str(it.result));
    try std.testing.expect(it.counter.mem_peak <= 2 * it.mem_limit);
    // After `unset`, a collection brings the count below the limit, and
    // the limit applies again in the same eval. With only the hard cap,
    // the list grows to about 320 strings.
    try std.testing.expectError(error.TclError, it.eval("unset s; set l {}; while 1 {lappend l [string repeat x 100000]}"));
    try std.testing.expectEqualStrings("the script used too much memory", try it.str(it.result));
    const n = (try it.eval("llength $l")).asInt().?;
    try std.testing.expect(n > 100 and n * 100000 < 16 << 20);
    try std.testing.expectEqual(@as(?i64, 3), (try it.eval("unset l; expr {1+2}")).asInt());
}

test "the bytecode: foreach with two lists counts one compute unit for each pass, as with one list" {
    const used = struct {
        fn f(script: []const u8) !u64 {
            var it: tcl.Interp = undefined;
            try it.init(std.testing.allocator);
            defer it.deinit();
            _ = try it.eval(script);
            it.compute_limit = 1000;
            _ = try it.eval("p");
            return 1000 - it.compute_limit;
        }
    }.f;
    const one = try used("proc p {} {foreach x {1 2 3} {set q $x}}");
    try std.testing.expectEqual(one, try used("proc p {} {foreach x {1 2 3} y {4} {set q $x}}"));
    try std.testing.expectEqual(one, try used("proc p {} {foreach {x z} {1 2 3 4 5} y {4 5 6} {set q $x}}"));
    // The general command, with a body that is no literal. `list` uses
    // one more compute unit.
    try std.testing.expectEqual(one + 1, try used("proc p {} {foreach x {1 2 3} y {4} [list set q 1]}"));
    // The compute limit stops the loop.
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("proc p {} {set l [lrepeat 1000 1]; foreach x $l y $l {}}");
    it.compute_limit = 100;
    try std.testing.expectError(error.TclError, it.eval("p"));
    try std.testing.expectEqualStrings("compute limit reached", try it.str(it.result));
}

test "the list parse cache keeps each read correct" {
    try check(&.{
        // Reads of one string, then an append that extends the string.
        .{ "set s [string repeat {a b } 20]; llength $s; llength $s; append s {c d}; list [llength $s] [lindex $s end]", "42 d" },
        // A write to a parsed copy leaves the string as it was.
        .{ "set s [string repeat {a b } 20]; llength $s; llength $s; set t $s; lset t 0 z; list [lindex $s 0] [lindex $t 0]", "a z" },
        .{ "set s [string repeat {a b } 20]; llength $s; llength $s; lappend s q; list [llength $s] [lindex $s end]", "41 q" },
        // A bad list gives the error at each read.
        .{ "set s \"[string repeat {a } 20]\\{\"; catch {llength $s}; catch {llength $s}; llength $s", "!unmatched open brace in list" },
    });
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = 10_000_000;
    _ = try it.eval("set s [string repeat {x y } 30]; llength $s; llength $s");
    try it.compact(&.{}, .{});
    _ = try it.eval("set junk [string repeat {p q r } 30]");
    try std.testing.expectEqualStrings("60", try evalStr(&it, "llength $s"));
    try std.testing.expectEqualStrings("y", try evalStr(&it, "lindex $s 59"));
}

test "a long integer lives through compact, and its memory counts (ztcl#2643)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = 100_000_000;
    // One with its text, and one without it.
    _ = try it.eval("set a [expr {(1 << 3000) - 1}]; set l [list $a [expr {-$a}]]; string length $a");
    try it.compact(&.{}, .{});
    try std.testing.expectEqualStrings("1 0 904 905", try evalStr(&it, "list [expr {$a == (1 << 3000) - 1}] [expr {[lindex $l 0] + [lindex $l 1]}] [string length $a] [string length [lindex $l 1]]"));
    // A list of them reaches the memory limit.
    _ = try it.eval("set big [expr {1 << 1000000}]; set r {}");
    it.mem_limit = it.memUsed() + (4 << 20);
    try std.testing.expectError(error.TclError, it.eval("for {set i 0} {$i < 1000} {incr i} {lappend r [expr {$big + $i}]}"));
    it.mem_limit = std.math.maxInt(usize);
}

test "a list with one long integer many times makes its text once (ztcl#2643)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("set b [expr {1 << 200000}]; set l [lrepeat 1000 $b]; set n [list $b [list $b $b]]");
    const b = (try it.eval("set b")).big;
    try std.testing.expect(b.str == null);
    // 1,000 texts of 60,206 digits would take minutes, with no step paid.
    it.compute_limit = 1_000_000;
    try std.testing.expectEqualStrings("180618", try evalStr(&it, "string length [string map {\" \" {} \\{ {} \\} {}} $n]"));
    const text = b.str.?;
    try std.testing.expectEqualStrings("60206999", try evalStr(&it, "string length $l"));
    try std.testing.expect(b.str.?.ptr == text.ptr);
    // `compact` keeps it one integer.
    try it.compact(&.{}, .{});
    const l = (try it.eval("set l")).list.items();
    try std.testing.expect(l[0].big == l[999].big);
}

test "compact keeps the commands and returns the memory" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = 100_000_000;
    _ = try it.eval(
        \\proc add {a {b 2}} { expr {$a + $b} }
        \\namespace eval m { variable n 5; proc f {} { variable n; incr n }; namespace export f; namespace ensemble create }
        \\namespace eval u { namespace import ::m::f }
        \\array set arr {x 1 y {2 3}}
        \\set big {}; for {set i 0} {$i < 100} {incr i} {dict set big k$i $i}
        \\upvar #0 arr alias
    );
    const before = it.memUsed();
    // No collection, so the garbage stays until `compact`.
    it.gc.on = false;
    _ = try it.eval("for {set i 0} {$i < 2000} {incr i} {set junk [string repeat x 4000]}");
    it.gc.on = true;
    try std.testing.expect(it.memUsed() > before + (4 << 20));
    try it.compact(&.{}, .{});
    try std.testing.expect(it.memUsed() < before + (1 << 16));
    try std.testing.expectEqualStrings("5", try evalStr(&it, "add 3"));
    try std.testing.expectEqualStrings("6", try evalStr(&it, "m f"));
    try std.testing.expectEqualStrings("7", try evalStr(&it, "u::f"));
    try std.testing.expectEqualStrings("2 3", try evalStr(&it, "set alias(y)"));
    try std.testing.expectEqualStrings("77", try evalStr(&it, "dict get $big k77"));
    try std.testing.expectEqualStrings("4000", try evalStr(&it, "string length $junk"));
    // A second pass after the proc compiled again.
    try it.compact(&.{}, .{});
    try std.testing.expectEqualStrings("9", try evalStr(&it, "add 4 5"));
    // The memory stays flat over many evaluations.
    var peak: usize = 0;
    for (0..50) |n| {
        _ = try it.eval("set junk [string repeat y 100000]; add 1 1");
        try it.compact(&.{}, .{});
        if (n == 5) peak = it.memUsed();
        if (n > 5) try std.testing.expect(it.memUsed() <= peak + 4096);
    }
}

test "compact keeps the name of the system encoding" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.sys_encoding = try it.alloc().dupe(u8, "iso8859-1");
    try it.compact(&.{}, .{});
    _ = try it.eval("set junk [string repeat x 100000]");
    try std.testing.expectEqualStrings("iso8859-1", it.sys_encoding);
}

test "compact keeps a root value and leaves shared data shared" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = 100_000_000;
    var roots = [_]tcl.Value{
        try it.eval("list a {b c} [list d [expr {1 + 2}]]"),
        try it.eval("set s [string repeat abc 10]; string range $s 3 8"),
    };
    try it.compact(&roots, .{});
    try std.testing.expectEqualStrings("a {b c} {d 3}", try it.str(roots[0]));
    try std.testing.expectEqualStrings("abcabc", try it.str(roots[1]));
    // Each level holds the last level twice. A copy with no sharing
    // needs 2^40 cells.
    _ = try it.eval("set d x; for {set i 0} {$i < 40} {incr i} {set d [list $d $d]}");
    const used = it.memUsed();
    try it.compact(&.{}, .{});
    try std.testing.expect(it.memUsed() <= used);
    // Many overlapping substrings of one string copy their bytes once.
    _ = try it.eval("set t [string repeat q 20000]; set l {}; for {set i 0} {$i < 20000} {incr i} {lappend l [string range $t 0 $i]}");
    const used2 = it.memUsed();
    try it.compact(&.{}, .{});
    try std.testing.expect(it.memUsed() <= used2);
    try std.testing.expectEqualStrings("1234", try evalStr(&it, "string length [lindex $l 1233]"));
    // A deep list uses the work list and no native stack.
    _ = try it.eval("set deep x; for {set i 0} {$i < 200000} {incr i} {set deep [list $deep]}");
    try it.compact(&.{}, .{});
    try std.testing.expectEqualStrings("1", try evalStr(&it, "llength $deep"));
}

test "the text cache gives the same script to a text that comes again" {
    try check(&.{
        // A redefined command and a changed namespace give a new lookup.
        .{ "proc p {} {return g}; namespace eval n1 {proc p {} {return n1}}; set r {}; foreach k {1 2} {lappend r [eval p {}] [namespace eval n1 {eval p {}}]}; proc p {} {return h}; lappend r [eval p {}]", "g n1 g n1 h" },
        // A renamed command gives a new lookup.
        .{ "proc p {} {return a}; set r [eval p {}]; rename p q; proc p {} {return b}; lappend r [eval p {}] [eval q {}]", "a b a" },
        // A syntax error gives the error at each eval.
        .{ "set r {}; foreach k {1 2} {lappend r [catch {eval {set x [} {}} m] $m}; set r", "1 {missing close-bracket} 1 {missing close-bracket}" },
    });
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // A text that comes again at a new address has one script.
    _ = try it.eval("proc t {} {eval {set y 0} {;for {set i 0} {$i < 3} {incr i} {incr y}}; return $y}; t; t");
    var n: usize = 0;
    for (it.caches.fixed.?.text) |e| if (e.script != null) {
        n += 1;
    };
    try std.testing.expectEqual(@as(usize, 1), n);
    // The count and the bytes stay in their bounds.
    _ = try it.eval("for {set i 0} {$i < 200} {incr i} {eval set z$i [string repeat x 4000]}");
    try std.testing.expect(it.caches.fixed.?.text_used <= 256 << 10);
    try it.compact(&.{}, .{});
    try std.testing.expectEqual(@as(usize, 0), it.caches.fixed.?.text_used);
    try std.testing.expectEqualStrings("3", try evalStr(&it, "t"));
    try it.reset();
    try std.testing.expectEqual(@as(usize, 0), it.caches.fixed.?.text_used);
}

test "compact refuses to run inside a script, and clears variables on request" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.register("callcompact", callCompact);
    try std.testing.expectEqualStrings("busy", try evalStr(&it, "callcompact"));
    try std.testing.expectEqualStrings("busy", try evalStr(&it, "proc p {} {callcompact}; p"));
    _ = it.eval("error boom") catch {};
    try it.compact(&.{}, .{});
    try std.testing.expectEqualStrings("boom", try evalStr(&it, "set errorInfo; lindex $errorInfo 0"));
    _ = try it.eval("set v 1; namespace eval n {variable w 2}; proc q {} {return ok}");
    try it.compact(&.{}, .{ .vars = .clear });
    try std.testing.expectEqualStrings("0 0 ok 8.6", try evalStr(&it, "list [info exists v] [info exists n::w] [q] $tcl_version"));
}

test "compact keeps the point programs" {
    var state: tcl.point.State = .{};
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try tcl.point.install(&it, &state);
    _ = try it.eval("point proc f {x} { offset [expr {$x * 2}] }");
    _ = try it.eval("string repeat z 100000");
    try it.compact(&.{}, .{});
    const p = state.program("f") orelse return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings("f", p.name);
    try std.testing.expect(p.ops.len > 0);
    try std.testing.expectEqualStrings("f", (try evalStr(&it, "info procs f")));
}

test "a child on the shared heap stops at the memory limit of its parent" {
    for ([_]u32{ 0, 16 }) |stress| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.allow(@backingInt(tcl.interp.Capability.interp));
        it.mem_limit = 8 << 20;
        it.compute_limit = 50_000_000;
        it.setGcStress(stress);
        _ = try it.eval("interp create c");
        const r = it.eval("c eval {set l {}; while 1 {lappend l [string repeat x 4000]}}");
        try std.testing.expectError(error.TclError, r);
        try std.testing.expectEqualStrings("the script used too much memory", try it.str(it.result));
    }
}

test "a read of tcl_precision gives its integer, as tclsh 8.6" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // tclsh 8.6.18 gives "{ 6} 6": set gives the text, and the read
    // trace stores the integer.
    try std.testing.expectEqualStrings("{ 6} 6", try it.str(try it.eval("list [set tcl_precision { 6}] $tcl_precision")));
}

test "compact keeps a string in tcl_precision" {
    var it: tcl.Interp = undefined;
    try it.init(std.heap.page_allocator);
    defer it.deinit();
    _ = try it.eval("set tcl_precision [string range 66 0 0]; set p [format %d 6]; set tcl_precision $p; unset p");
    var roots = [_]tcl.Value{};
    try it.compact(&roots, .{});
    // Reuse of the freed pages must not change the value.
    _ = try it.eval("for {set i 0} {$i < 200} {incr i} {set junk [string repeat z 64]}");
    try std.testing.expectEqualStrings("6", try it.str(try it.eval("set tcl_precision")));
    try std.testing.expectEqualStrings("3.333333", try it.str(try it.eval("set tcl_precision 7; expr {10.0 / 3}")));
    try std.testing.expectError(error.TclError, it.eval("set tcl_precision 99"));
    try std.testing.expectEqualStrings("7", try it.str(try it.eval("set tcl_precision")));
}

test "compact refuses an interpreter with objects, and the objects stay" {
    var it: tcl.Interp = undefined;
    try it.init(std.heap.page_allocator);
    defer it.deinit();
    _ = try it.eval("oo::class create C {variable v; constructor {} {set v [string repeat q 40]}; method get {} {return $v}}; C create o");
    var roots = [_]tcl.Value{};
    try std.testing.expectError(error.InterpBusy, it.compact(&roots, .{}));
    try std.testing.expectEqual(@as(usize, 40), (try it.str(try it.eval("o get"))).len);
    try std.testing.expectEqual(@as(usize, 40), (try it.str(try it.eval("[C new] get"))).len);
}

test "tcl_precision holds no array" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try std.testing.expectError(error.TclError, it.eval("array set tcl_precision {a 1}"));
    try std.testing.expectError(error.TclError, it.eval("set tcl_precision(a) 1"));
    _ = try it.eval("catch {unset tcl_precision}");
    try std.testing.expectError(error.TclError, it.eval("array set tcl_precision {a 1}"));
    try std.testing.expectError(error.TclError, it.eval("set tcl_precision(a) 1"));
    var roots = [_]tcl.Value{};
    try it.compact(&roots, .{});
}

test "compact ends each hold" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const v = try it.eval("string repeat h 40");
    try it.hold(v);
    var roots = [_]tcl.Value{v};
    try it.compact(&roots, .{});
    try std.testing.expectEqual(@as(usize, 0), it.held.list.items.len);
    try std.testing.expectEqual(@as(usize, 40), (try it.str(roots[0])).len);
}

test "the pages of a ztcl::vt terminal count toward the memory limit" {
    if (modules.find("ztcl::vt") == null) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("package require ztcl::vt");
    // A terminal has pages from its start, and `delete` gives them back.
    // The time of a new line in a Debug build is about the same for each
    // width, so the terminal is wide: each line has more bytes of pages.
    const before = it.memUsed();
    _ = try it.eval("set t [ztcl::vt new -size {2000 50} -scrollback 1000000]");
    const with_term = it.memUsed();
    try std.testing.expect(with_term > before + 100_000);
    // 200 lines of 199 characters make scrollback pages, and the count
    // goes up with them.
    _ = try it.eval("set s [string repeat \"[string repeat x 199]\n\" 200]; ztcl::vt feed $t $s; ztcl::vt feed $t $s");
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("expr {[ztcl::vt scrollback $t] > 300}")));
    const with_pages = it.memUsed();
    try std.testing.expect(with_pages > with_term + 1_000_000);
    _ = try it.eval("ztcl::vt delete $t");
    try std.testing.expect(it.memUsed() + 1_000_000 < with_pages);
    // With a limit, the pages stop the script: before, the terminal went
    // on to gigabytes with a limit of 10 MB.
    it.mem_limit = it.memUsed() + (10 << 20);
    try std.testing.expectError(error.TclError, it.eval("set t [ztcl::vt new -size {2000 50} -scrollback 1000000]; set s [string repeat \"[string repeat x 199]\n\" 200]; for {set i 0} {$i < 3000} {incr i} {ztcl::vt feed $t $s}"));
    try std.testing.expectEqualStrings("the script used too much memory", try it.str(it.result));
    try std.testing.expect(it.memUsed() < (64 << 20));
}

test "the sweep of the script cache leaves no tombstone" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // Each pass evaluates a new text, and each collection removes the
    // dead texts from the cache. A remove left a tombstone, the table
    // never grew, and a lookup read a long run of slots: 200,000 passes
    // were 21 times slower than in tclsh.
    _ = try it.eval("proc main {} {set n 0; for {set i 0} {$i < 30000} {incr i} {eval \"incr n $i\"; expr \"$i + 1\"}; return $n}");
    try std.testing.expectEqualStrings("449985000", try it.str(try it.eval("main")));
    inline for (.{ &it.caches.script, &it.caches.expr }) |map| {
        var tombstones: usize = 0;
        if (map.metadata) |m| for (m[0..map.capacity()]) |slot| {
            if (slot.isTombstone()) tombstones += 1;
        };
        try std.testing.expectEqual(@as(usize, 0), tombstones);
    }
}

test "ztcl::vt counts the work of a control sequence by the cells that it changes" {
    if (modules.find("ztcl::vt") == null) return error.SkipZigTest;
    const Scan = tcl.vt.Scan;
    const full: usize = 100 * 50 * 4;
    // Text: its bytes, and a part of a line feed for the wrap.
    var s: Scan = .{};
    try std.testing.expectEqual(@as(usize, 100 + 100 * (50 * 8 / 100)), s.cost(&@as([100]u8, @splat('x')), 100, 50));
    // A scroll, an insert of lines, an erase, a fill, and a reset: each
    // cell of the screen.
    for ([_][]const u8{ "\x1b[65535S", "\x1b[3T", "\x1b[L", "\x1b[2M", "\x1b[2J", "\x1b#8", "\x1bc", "\x1bM", "\x1bD", "\x1b[?1049h", "\x1b[?3l" }) |seq| {
        s = .{};
        std.testing.expectEqual(seq.len + full, s.cost(seq, 100, 50)) catch |e| {
            std.debug.print("in: {x}\n", .{seq});
            return e;
        };
    }
    // CSI as a C1 control in UTF-8. Its first byte counts as a character.
    s = .{};
    try std.testing.expectEqual(@as(usize, 4 + 4 + full), s.cost("\xc2\x9b5S", 100, 50));
    // The same sequence in two chunks.
    s = .{};
    try std.testing.expectEqual(@as(usize, 8 + full), s.cost("\x1b[65", 100, 50) + s.cost("535S", 100, 50));
    // A sequence that changes one line or no cell: one line.
    for ([_][]const u8{ "\x1b[31m", "\x1b[5;5H", "\x1b[K", "\x1b[4h" }) |seq| {
        s = .{};
        try std.testing.expectEqual(seq.len + 100 * 4, s.cost(seq, 100, 50));
    }
    // REP: the count of its parameter, at most 65,535.
    s = .{};
    try std.testing.expectEqual(@as(usize, 6 + 300 * 8), s.cost("\x1b[300b", 100, 50));
    s = .{};
    try std.testing.expectEqual(@as(usize, 13 + 65535 * 8), s.cost("\x1b[9999999999b", 100, 50));
    // A line feed: the rows, and more after a sequence set the margins.
    s = .{};
    try std.testing.expectEqual(@as(usize, 1 + 50 * 8), s.cost("\n", 100, 50));
    _ = s.cost("\x1b[2;40r", 100, 50);
    try std.testing.expectEqual(@as(usize, 1 + 50 * 256), s.cost("\n", 100, 50));
    // A line feed in a sequence runs too.
    s = .{};
    try std.testing.expectEqual(@as(usize, 5 + 50 * 8 + 100 * 4), s.cost("\x1b[\n1m", 100, 50));
}

test "ztcl::vt feed and resize pay compute units for the cells of the screen" {
    if (modules.find("ztcl::vt") == null) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // 20 scrolls of a screen of 4,096 by 64 cells: 256 units for each
    // one. One compute unit paid for the full feed before. The time of a
    // scroll in a Debug build grows with the rows, and the units grow
    // with the cells, so the screen has few rows.
    _ = try it.eval(
        \\package require ztcl::vt
        \\set t [ztcl::vt new -size {4096 64} -scrollback 0]
        \\set s [string repeat "\x1b\[65535S" 20]
    );
    it.compute_limit = 2000;
    try std.testing.expectError(error.TclError, it.eval("ztcl::vt feed $t $s"));
    try std.testing.expectEqualStrings("compute limit reached", try it.str(it.result));
    it.compute_limit = 100_000;
    _ = try it.eval("set t2 [ztcl::vt new -size {4096 64} -scrollback 0]");
    it.compute_limit = 100_000;
    _ = try it.eval("ztcl::vt feed $t2 $s");
    try std.testing.expect(it.compute_limit < 100_000 - 20 * 256);
    try std.testing.expect(it.compute_limit > 100_000 - 21 * 256 - 100);
    // Text on a small screen: far less than one unit for a line.
    it.compute_limit = 100_000;
    _ = try it.eval("set u [ztcl::vt new -size {80 24}]; ztcl::vt feed $u [string repeat \"hello world\\r\\n\" 1000]");
    try std.testing.expect(it.compute_limit > 100_000 - 200);
    // A resize pays for the cells of both sizes.
    it.compute_limit = 100;
    try std.testing.expectError(error.TclError, it.eval("ztcl::vt resize $u 2000 2000"));
    try std.testing.expectEqualStrings("compute limit reached", try it.str(it.result));
}

test "a compact keeps an ensemble with -unknown (#2140)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = 10_000_000;
    _ = try it.eval(
        \\namespace eval ::e { proc a {} { return A } }
        \\proc ::unk {cmd sub args} { return [list ::e::a] }
        \\namespace ensemble create -command ::ens -map {a ::e::a} -unknown ::unk
        \\set r [list [ens a] [ens zz]]
    );
    try it.compact(&.{}, .{});
    try std.testing.expectEqualStrings("A A", try evalStr(&it, "list [ens a] [ens zz]"));
    try std.testing.expectEqualStrings("A A", try evalStr(&it, "set r"));
}

test "an error after a charge that ends at 0 stays catchable, and the end of the limit does not (ztcl#2454)" {
    // An interp limit of commands: each count ends with the error of the
    // limit, not with the error that the loop catches.
    {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.allow(@backingInt(tcl.interp.Capability.interp));
        try std.testing.expectEqualStrings("{command count limit exceeded}", try it.str(try it.eval(
            \\set r {}
            \\for {set n 40} {$n < 140} {incr n} {
            \\    set i [interp create]
            \\    interp limit $i commands -value $n
            \\    catch {$i eval {while 1 { if {[catch {lindex {a b} x}]} { set y 1 } }}} m
            \\    lappend r $m
            \\    interp delete $i
            \\}
            \\lsort -unique $r
        )));
    }
    // The compute limit of the interp, at each count.
    var n: u64 = 1;
    while (n < 120) : (n += 1) {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        it.compute_limit = n;
        _ = it.eval("while 1 { if {[catch {lindex {a b} x}]} { set y 1 } }") catch {};
        try std.testing.expectEqualStrings("compute limit reached", try it.str(it.result));
    }
}

test "a jump over more than 65,535 instructions compiles again with no fused compare (#2555)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // The body of the `if` and of the `while` is far longer than the 16
    // bits of the target of `jf_vv` and `jf_vi`.
    _ = try it.eval(
        \\set body [string repeat "incr x\n" 40000]
        \\proc big {i n} "set x 0; if {\$i < \$n} {$body}; while {\$i < 1} {$body; incr i}; return \$x"
    );
    const r = try it.eval("list [big 0 1] [big 1 0] [big 2 5]");
    try std.testing.expectEqualStrings("80000 0 40000", try it.str(r));
    const c = it.findCommand("big").?;
    for (c.impl.proc.code.?.ins) |in| {
        try std.testing.expect(in.op != .jf_vv and in.op != .jf_vi);
    }
    try std.testing.expect(c.impl.proc.code.?.ins.len > std.math.maxInt(u16));
}

test "two interps keep one copy of the compiled parts of the same proc body (#2534)" {
    const store = @import("codestore.zig");
    if (!store.supported) return error.SkipZigTest;
    const src =
        \\proc f {n} { set s 0; for {set i 0} {$i < $n} {incr i} { incr s [expr {$i * 7 % 13}] }; return $s }
        \\f 50
    ;
    const s0 = store.stats();
    var a: tcl.Interp = undefined;
    try a.init(std.testing.allocator);
    const want = try std.testing.allocator.dupe(u8, try a.str(try a.eval(src)));
    defer std.testing.allocator.free(want);
    const s1 = store.stats();
    try std.testing.expect(s1.entries > s0.entries);
    // The charge of an interp does not depend on what other interps did:
    // b charges the same with a alive or gone.
    var b: tcl.Interp = undefined;
    try b.init(std.testing.allocator);
    try std.testing.expectEqualStrings(want, try b.str(try b.eval(src)));
    const with_a = b.counter.used;
    try std.testing.expectEqual(s1.entries, store.stats().entries);
    b.deinit();
    a.deinit();
    // The last user frees the entries.
    try std.testing.expectEqual(s0.entries, store.stats().entries);
    try b.init(std.testing.allocator);
    defer b.deinit();
    _ = try b.eval(src);
    try std.testing.expectEqual(with_a, b.counter.used);
    // A collection keeps the entries of the procs that b still has.
    @import("interp/limits.zig").collect(&b);
    try std.testing.expect(store.stats().entries > s0.entries);
    _ = try b.eval("rename f {}");
    @import("interp/limits.zig").collect(&b);
    @import("interp/limits.zig").collect(&b);
    try std.testing.expectEqualStrings("288", try b.str(try b.eval("proc f {n} {return 288}; f 1")));
}

test "a value that is too large is an error that catch catches (#2616)" {
    const long = "1 {max length of a Tcl list exceeded}";
    // Each script reads the string or the list of a series of 20,000,000.
    for ([_][]const u8{
        "string length [lseq 20000000]",
        "set l [lseq 20000000]; append l x",
        "expr {[lseq 20000000] eq {a}}",
        "join [lseq 20000000] ,",
        "puts [lseq 20000000]",
        "list {*}[lseq 20000000]",
        "set a([lseq 20000000]) 1",
        "dict create k [string cat [lseq 20000000] x]",
        "switch [lseq 20000000] {a {}}",
        "proc p {} {set l [lseq 20000000]; string length $l}; for {set i 0} {$i < 3000} {incr i} {catch p m}; p",
        "apply {l {string length $l}} [lseq 20000000]",
        "interp create c; c eval {string length [lseq 20000000]}",
        "interp create -safe s; s eval [list set l [lseq 20000000]]",
        "trace add variable v write {apply {args {string length [lseq 20000000]}}}; catch {set v 1} m; error [string range $m [string first max $m] end]",
        "regexp a [lseq 20000000]",
        "coroutine c apply {{} {string length [lseq 20000000]}}",
        "catch {error [lseq 20000000]} m; string length $m",
    }) |script| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(.v9_1);
        try it.allow(@backingInt(tcl.interp.Capability.interp));
        it.compute_limit = 1 << 40;
        it.mem_limit = 2 << 30;
        const text = try std.fmt.allocPrint(std.testing.allocator, "set r [catch {{{s}}} m]; list $r $m", .{script});
        defer std.testing.allocator.free(text);
        const got = it.eval(text) catch |e| {
            std.debug.print("{s}: {t} {s}\n", .{ script, e, it.str(it.result) catch "" });
            return e;
        };
        std.testing.expectEqualStrings(long, try it.str(got)) catch |e| {
            std.debug.print("{s}\n", .{script});
            return e;
        };
        // The interpreter goes on.
        try std.testing.expectEqualStrings("3", try it.str(try it.eval("expr {1 + 2}")));
        // With no catch the caller gets an error of Tcl.
        try std.testing.expectError(error.TclError, it.eval("string length [lseq 20000000]"));
    }
}

// A loop with no end, two calls deep, for the trace of a limit.
const endless =
    \\proc sum {n} {
    \\    set s 0
    \\    while 1 {incr s $n}
    \\}
    \\proc top {} {
    \\    sum 3
    \\}
;

test "the compute limit leaves a trace, with the JIT and without" {
    for ([_]bool{ true, false }) |jit| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        if (jit and !it.enableJit(.{ .threshold = 0 })) continue;
        _ = try it.eval(endless);
        it.compute_limit = 200_000;
        try std.testing.expectError(error.TclError, it.eval("\ntop"));
        try std.testing.expectEqualStrings("compute limit reached", try it.str(it.result));
        it.compute_limit = 1000;
        try std.testing.expectEqualStrings(
            \\compute limit reached
            \\    while executing
            \\"while 1 {incr s $n}"
            \\    (procedure "sum" line 3)
            \\    invoked from within
            \\"sum 3"
            \\    (procedure "top" line 2)
            \\    invoked from within
            \\"top"
        , try it.str(try it.getVarPlain("::errorInfo")));
    }
}

test "the command limit of a child leaves a trace" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    _ = try it.eval("interp create c; c eval {" ++ endless ++ "}; interp limit c commands -value 5000");
    try std.testing.expectEqualStrings("1", try evalStr(&it, "catch {c eval top} m opts"));
    const info = try evalStr(&it, "dict get $opts -errorinfo");
    try std.testing.expect(std.mem.startsWith(u8, info, "command count limit exceeded\n"));
    try std.testing.expect(std.mem.indexOf(u8, info, "(procedure \"sum\" line 3)") != null);
    try std.testing.expect(std.mem.indexOf(u8, info, "(procedure \"top\" line 2)") != null);
}

test "no script runs after the compute limit, also while its trace is made" {
    // Each script would set `went` when it could go on.
    const ways = [_][]const u8{
        "catch {sum 3}; set went 1",
        "proc p {} {catch {sum 3}; set ::went 1}; p",
        "try {sum 3} trap {} {} {set went 1}",
        "try {sum 3} on error {} {set went 1}",
        "try {sum 3} finally {set went 1}",
        "proc hit args {set ::went 1}; trace add execution sum leave hit; sum 3",
        "proc hit args {set ::went 1}; trace add variable ::errorInfo write hit; sum 3",
        "proc hit args {set ::went 1}; trace add variable ::errorCode write hit; sum 3",
        "proc bgerror m {set ::went 1}; after 0 {sum 3}; update; set went 1",
        "package require ztcl::probe; ztcl::probe add -error -if {[set ::went 1]}; sum 3",
    };
    for (ways) |way| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        if (!@import("build_options").mod_probe and std.mem.indexOf(u8, way, "::probe") != null) continue;
        try it.allow(@backingInt(tcl.interp.Capability.event));
        testkit.clock = 0;
        testkit.fakeEvents(&it);
        _ = try it.eval(endless);
        it.compute_limit = 5000;
        const r = it.eval(way);
        std.testing.expectError(error.TclError, r) catch |e| {
            std.debug.print("it went on: {s}\n", .{way});
            return e;
        };
        try std.testing.expectEqualStrings("compute limit reached", try it.str(it.result));
        it.compute_limit = 1000;
        std.testing.expectEqualStrings("0", try evalStr(&it, "info exists ::went")) catch |e| {
            std.debug.print("it went on: {s}\n", .{way});
            return e;
        };
        if (std.mem.indexOf(u8, way, "::probe") != null) {
            // Its script has no unit left, so the probe does not fire.
            try std.testing.expectEqualStrings("0", try evalStr(&it, "dict get [lindex [ztcl::probe list] 0] hits"));
        }
    }
}

test "the table of the slow tests of the test runner names only tests of this program" {
    // A test that moves to another file gets another name. Its row then does
    // nothing, and one shard gets several long tests. Other systems have
    // other tests, so only the system of the times checks the names.
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    const runner = @import("root");
    // `zig build check-targets` compiles the tests with the runner of Zig,
    // which has no table.
    if (comptime !@hasDecl(runner, "slow")) return error.SkipZigTest;
    for (runner.slow) |row| {
        for (builtin.test_functions) |t| {
            if (std.mem.eql(u8, t.name, row[0])) break;
        } else {
            std.debug.print("no test has the name \"{s}\"\n", .{row[0]});
            return error.TestUnexpectedResult;
        }
    }
}
