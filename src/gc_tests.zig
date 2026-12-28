//! Tests of the collector and of the memory of long values: a string,
//! a list, a dict, or a byte array that grows to many megabytes by
//! small steps uses a count of collections that grows with the log of
//! its size, not one collection for each step.
//!
//! The counts come from the heap (`Interp.gcCount`), so the tests do not
//! depend on the speed of the machine.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const testing = std.testing;
const testkit = @import("testkit.zig");
const scrubStack = testkit.scrubStack;

/// The collections of `script`, which must give `want`.
fn collections(script: []const u8, want: []const u8) !u64 {
    var it: tcl.Interp = undefined;
    try it.init(testing.allocator);
    defer it.deinit();
    const before = it.gcCount();
    try testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    return it.gcCount() - before;
}

// A collection dropped the free room of each string that grows in
// place, so each append after it copied the string to a new block of
// twice its size, and past about 4 MB that block started the next
// collection: one collection and one copy of the string for each append.
test "300,000 appends to one string of 9.6 MB use few collections" {
    const in_proc = try collections(
        \\proc f {} {
        \\    set out {}
        \\    for {set i 0} {$i < 300000} {incr i} { append out 0123456789abcdef0123456789abcde\n }
        \\    string length $out
        \\}
        \\f
    , "9600000");
    try testing.expect(in_proc < 64);
    const global = try collections(
        \\set out {}
        \\for {set i 0} {$i < 300000} {incr i} { append out 0123456789abcdef0123456789abcde\n }
        \\string length $out
    , "9600000");
    try testing.expect(global < 64);
}

test "a byte array of 64 MB that grows by 64 KB uses few collections" {
    const n = try collections(
        \\proc f {} {
        \\    set chunk [binary format x65536]
        \\    set b [binary format x0]
        \\    for {set i 0} {$i < 1024} {incr i} { append b $chunk }
        \\    string length $b
        \\}
        \\f
    , "67108864");
    try testing.expect(n < 64);
}

test "lappend of 1,000,000 items and dict set of 200,000 keys use few collections" {
    const l = try collections(
        \\proc f {} { set l {}; for {set i 0} {$i < 1000000} {incr i} { lappend l $i }; llength $l }
        \\f
    , "1000000");
    try testing.expect(l < 64);
    const d = try collections(
        \\proc f {} { set d {}; for {set i 0} {$i < 200000} {incr i} { dict set d k$i $i }; dict size $d }
        \\f
    , "200000");
    try testing.expect(d < 64);
}

/// Runs a script with no collection and with a collection at each Nth
/// allocation. The two results must be equal.
fn gcSame(script: []const u8, n: u32) !void {
    return gcSameAs(script, n, false);
}

/// `gcSame` in Tcl 9.1 with `v9`, for a command such as `lfilter`.
fn gcSameAs(script: []const u8, n: u32, v9: bool) !void {
    var want: []const u8 = undefined;
    var a: tcl.Interp = undefined;
    try a.init(std.testing.allocator);
    defer a.deinit();
    if (v9) try a.setTclVersion(.v9_1);
    a.compute_limit = 10_000_000;
    try a.allow(@backingInt(tcl.interp.Capability.interp));
    want = try a.str(try a.eval(script));
    var b: tcl.Interp = undefined;
    try b.init(std.testing.allocator);
    defer b.deinit();
    if (v9) try b.setTclVersion(.v9_1);
    b.compute_limit = 10_000_000;
    try b.allow(@backingInt(tcl.interp.Capability.interp));
    b.setGcStress(n);
    const got = try b.str(b.eval(script) catch |e| {
        std.debug.print("script: {s}\n{s}\n", .{ script, b.str(b.result) catch "" });
        return e;
    });
    try std.testing.expectEqualStrings(want, got);
    try std.testing.expect(b.gcCount() > 0);
}

fn gcNested(it: *tcl.Interp, _: []const tcl.Value, _: ?*tcl.interp.Cmd) tcl.Error!tcl.Value {
    return it.eval("for {set i 0} {$i < 400} {incr i} {set t [string repeat u 200]}; set i");
}

test "a host call at nest 0 runs no collection, also through a nested eval" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.register("nested", gcNested);
    it.setGcStress(1);
    const script = try it.compile("nested; set a [string repeat k 300]; nested");
    // Only this frame holds the script, and it has no `enterHost`.
    const before = it.gcCount();
    for (script.cmds) |*c| _ = try it.evalCmd(c);
    const words = [_]tcl.Value{.{ .str = "nested" }};
    _ = try it.callWords(&words);
    try std.testing.expectEqual(before, it.gcCount());
    try std.testing.expectEqual(@as(u32, 0), it.heap.scopes);
    try std.testing.expectEqual(@as(u32, 0), it.nest);
    // A later `eval` collects again.
    _ = try it.eval("for {set i 0} {$i < 20} {incr i} {set t [string repeat v 50]}");
    if (tcl.gc.supported) try std.testing.expect(it.gcCount() > before);
}

test "enterHost scans the frame of the host" {
    if (tcl.gc.precise) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.setGcStress(1);
    const script = try it.compile("set a [string repeat k 300]; set b [string repeat m 300]; string length $a$b");
    it.enterHost();
    defer it.leaveHost();
    const before = it.gcCount();
    var last: tcl.Value = tcl.Value.empty;
    for (script.cmds) |*c| last = try it.evalCmd(c);
    try std.testing.expect(it.gcCount() > before);
    try std.testing.expectEqualStrings("600", try it.str(last));
}

test "the block size of a coroutine stack is the size that the mark reads" {
    if (!tcl.coro.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("coroutine g apply {{} {yield 1; return 2}}");
    const c: *tcl.coro.Coro = @ptrCast(@alignCast(it.findCommand("g").?.ctx.?));
    try std.testing.expectEqual(tcl.heap.coro_stack_bytes, c.stack.len);
}

test "a child that runs a coroutine keeps the values of each stack" {
    if (!tcl.coro.supported) return error.SkipZigTest;
    try gcSame(
        \\set keep [string repeat p 90]
        \\interp create c
        \\c eval {
        \\    coroutine g apply {{} {
        \\        set s [string repeat k 40]
        \\        for {set i 0} {$i < 30} {incr i} {yield [string length $s[string repeat z $i]]}
        \\        return $s
        \\    }}
        \\    set out {}
        \\    for {set i 0} {$i < 29} {incr i} {lappend out [g]}
        \\    lappend out [g]
        \\}
        \\set r [c eval {set out}]
        \\interp delete c
        \\list $r [string length $keep]
    , 1);
}

test "the collector keeps a value in a variable, a list, a dict, an array, and a namespace" {
    try gcSame(
        \\set x [string repeat a 50]
        \\set l [list $x [string repeat b 40]]
        \\set d [dict create k $x m [string repeat c 40]]
        \\set arr(k) [string repeat e 40]
        \\namespace eval n {variable v [string repeat q 40]}
        \\list $x $l $d $arr(k) $n::v [string length [lindex $l 1]]
    , 1);
}

test "the collector keeps a value on the word stack and the last result" {
    try gcSame(
        \\list [string repeat a 30] [string repeat b 30] [string repeat c 30] [expr {1 + 2}] [string repeat d 30]
    , 1);
    try gcSame("string repeat xy 30; string repeat zw 25", 1);
}

test "the collector keeps the locals of a suspended coroutine" {
    if (!tcl.coro.supported) return error.SkipZigTest;
    try gcSame(
        \\coroutine g apply {{} {set s [string repeat k 40]; set l [list $s $s]; yield 1; yield $s; return $l}}
        \\list [g] [g]
    , 7);
}

test "the collector keeps a child interpreter and drops a deleted one" {
    try gcSame(
        \\interp create c
        \\c eval {set v [string repeat w 40]; proc f {} {return [string repeat y 20]}}
        \\set r [list [c eval {string length $v}] [c eval f]]
        \\interp delete c
        \\for {set i 0} {$i < 50} {incr i} {set t [string repeat u $i]}
        \\set r
    , 3);
}

test "the collector keeps traced variables, upvar links, and element links" {
    try gcSame(
        \\proc p {} {upvar 1 x y; set y [string repeat t 40]}
        \\set x 1
        \\p
        \\trace add variable x write {apply {{a b c} {set ::t [string repeat u 30]}}}
        \\set x 5
        \\set arr(a) [string repeat v 30]
        \\proc q {} {upvar 1 arr(a) e; set e [string repeat n 35]}
        \\q
        \\list $x $::t $arr(a)
    , 1);
}

test "the collector keeps compiled scripts, expressions, and caches" {
    try gcSame(
        \\proc f {n} {set s 0; for {set i 0} {$i < $n} {incr i} {set s [expr {$s + $i}]}; return $s}
        \\set body {incr z; string repeat a 10}
        \\set z 0
        \\for {set i 0} {$i < 30} {incr i} {eval $body}
        \\list [f 100] [f 200] $z
    , 5);
}

test "the collector keeps the buffer of a part of a string" {
    try gcSame(
        \\set s [string repeat abcdefghij 20]
        \\set t [string range $s 10 50]
        \\set s {}
        \\for {set i 0} {$i < 100} {incr i} {set u [string repeat z 30]}
        \\set a {}
        \\for {set i 0} {$i < 20} {incr i} {append a "x$i,"}
        \\list $t $a
    , 1);
}

// The slot of a deleted command had its old words in an optimized build, and
// they kept the command with all that it holds. A build with checks writes
// other words there, so this reads the slots.
test "slot memory: a deleted command leaves no address in the table of the commands" {
    const Commands = tcl.interp.Commands;
    const a = testing.allocator;
    var t: Commands = .empty;
    defer t.map.deinit(a);
    var c: tcl.interp.Command = .{ .name = "p", .impl = .{ .native = &@import("zlib.zig").streamCmd } };
    const names = [_][]const u8{ "::p1", "::p2", "::p3" };
    for (names) |n| try t.putUnindexed(a, n, &c);
    var at: [names.len]Commands.Map.Entry = undefined;
    for (names, &at) |n, *e| e.* = t.map.getEntry(n).?;
    for (names) |n| {
        const kv = t.fetchRemove(n).?;
        try testing.expectEqualStrings(n[2..], kv.key);
        try testing.expect(kv.value == &c);
    }
    for (at) |e| {
        try testing.expectEqual([2]usize{ 0, 0 }, @as(*const [2]usize, @ptrCast(e.key_ptr)).*);
        try testing.expectEqual(0, @as(*const usize, @ptrCast(e.value_ptr)).*);
    }
    try testing.expect(t.get("p1") == null);
}

test "slot memory: a map that lost a key keeps no address of it" {
    const a = testing.allocator;
    var m: std.StringHashMapUnmanaged(*u32) = .empty;
    defer m.deinit(a);
    var n: u32 = 7;
    try m.put(a, "one", &n);
    const e = m.getEntry("one").?;
    try testing.expect(tcl.interp.fetchGone(&m, "two") == null);
    try testing.expect(tcl.interp.fetchGone(&m, "one").?.value == &n);
    for ([2][]const u8{ std.mem.asBytes(e.key_ptr), std.mem.asBytes(e.value_ptr) }) |b| {
        for (b) |c| try testing.expectEqual(0, c);
    }
    try testing.expectEqual(0, m.count());
}

// A list that a stream freed kept its old address.
test "slot memory: a zlib stream at its end keeps no memory of its data" {
    var it: tcl.Interp = undefined;
    try it.init(testing.allocator);
    defer it.deinit();
    _ = try it.eval("set z [zlib compress [string repeat 0123456789abcdef 60000]]");
    it.collect();
    const start = it.memUsed();
    _ = try it.eval(
        \\for {set i 0} {$i < 12} {incr i} {
        \\    set s [zlib stream decompress]
        \\    $s put $z
        \\    while {[$s get 65536] ne ""} {}
        \\    lappend all $s
        \\}
        \\set i 0
    );
    scrubStack();
    it.collect();
    // The data of one stream is 960,000 bytes.
    try testing.expect(it.memUsed() < start + 3_000_000);
    try testing.expectEqualStrings("12", try it.str(try it.eval("llength $all")));
}

test "a collection frees the garbage of a long loop" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = 100_000_000;
    it.collect();
    const start = it.memUsed();
    it.counter.mem_peak = start;
    _ = try it.eval("proc go {n} {for {set i 0} {$i < $n} {incr i} {set s x$i; set l [list $i $i]; set d [dict create a $i]}}; go 200000");
    // The loop makes garbage. The count at its end depends on when the
    // last collection ran, so the test reads the peak.
    try std.testing.expect(it.counter.mem_peak > start + (1 << 20));
    it.collect();
    try std.testing.expect(it.memUsed() < start + (1 << 20));
}

/// Scripts that make 3000 blocks of 64 KiB (192 MiB) of garbage in the
/// body of a command at the top level. Each command that runs a script
/// keeps the body in the clean chain of a precise build, so a collection
/// runs in the body (ztcl#1310).
const top_level_bodies = [_][]const u8{
    "for {set i 0} {$i < 3000} {incr i} {set s [string repeat x 65536]}",
    "set i 0; while {$i < 3000} {set s [string repeat x 65536]; incr i}",
    "foreach i [lrepeat 3000 1] {set s [string repeat x 65536]}",
    "set r [lmap i [lrepeat 3000 1] {string length [string repeat x 65536]}]",
    "set r [lfilter i [lrepeat 3000 1] {expr {[string length [string repeat x 65536]] > 0}}]",
    "catch {for {set i 0} {$i < 3000} {incr i} {set s [string repeat x 65536]}}",
    "try {for {set i 0} {$i < 3000} {incr i} {set s [string repeat x 65536]}} finally {}",
    "if {1} {for {set i 0} {$i < 3000} {incr i} {set s [string repeat x 65536]}}",
    "switch a {a {for {set i 0} {$i < 3000} {incr i} {set s [string repeat x 65536]}}}",
    "switch -glob a {a* {for {set i 0} {$i < 3000} {incr i} {set s [string repeat x 65536]}}}",
    "set arms {a {for {set i 0} {$i < 3000} {incr i} {set s [string repeat x 65536]}}}; switch a $arms",
    "eval {for {set i 0} {$i < 3000} {incr i} {set s [string repeat x 65536]}}",
    "uplevel #0 {for {set i 0} {$i < 3000} {incr i} {set s [string repeat x 65536]}}",
    "namespace eval n {for {set i 0} {$i < 3000} {incr i} {set s [string repeat x 65536]}}",
    "apply {{} {for {set i 0} {$i < 3000} {incr i} {set s [string repeat x 65536]}}}",
    "proc p {} {for {set i 0} {$i < 3000} {incr i} {set s [string repeat x 65536]}}; p",
    "set d {}; for {set i 0} {$i < 3000} {incr i} {dict set d $i 1}; dict for {k v} $d {set s [string repeat x 65536]}",
    "set d {}; for {set i 0} {$i < 3000} {incr i} {dict set d $i 1}; set r [dict map {k v} $d {string length [string repeat x 65536]}]",
    "set d {}; for {set i 0} {$i < 3000} {incr i} {dict set d $i 1}; set r [dict filter $d script {k v} {string length [string repeat x 65536]}]",
    "proc c {a b} {set s [string repeat x 65536]; expr {$a - $b}}; set r [lsort -command c [lrepeat 100 3 1 2]]",
};

test "the body of each command at the top level reaches a collection" {
    for (top_level_bodies) |script| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        // Tcl 9.1 for `lfilter`.
        try it.setTclVersion(.v9_1);
        it.compute_limit = 100_000_000;
        _ = it.eval(script) catch |e| {
            std.debug.print("script: {s}\n{s}\n", .{ script, it.str(it.result) catch "" });
            return e;
        };
        if (it.counter.mem_peak >= 32 << 20) {
            std.debug.print("script: {s}\npeak: {d}\n", .{ script, it.counter.mem_peak });
            return error.TestUnexpectedResult;
        }
    }
}

test "the collector keeps the values of the commands that run a body many times" {
    try gcSameAs(
        \\set r [lmap i {1 2 3 4 5 6} {string repeat $i 30}]
        \\set f [lfilter i {1 2 3 4 5 6} {expr {[string length [string repeat $i 30]] % 2 == 0 || $i > 3}}]
        \\set d {}
        \\foreach i {a b c d e} {dict set d $i [string repeat $i 20]}
        \\set m [dict map {k v} $d {string toupper $v}]
        \\set g [dict filter $d script {k v} {expr {$k ne "c" && [string length [string repeat $v 2]] > 0}}]
        \\set n {}
        \\dict for {k v} $d {append n $k[string length $v]}
        \\proc c {a b} {set s [string repeat x 40]; expr {[string length $a] - [string length $b]}}
        \\set o [lsort -command c [list [string repeat a 30] [string repeat b 10] [string repeat c 20] [string repeat d 5]]]
        \\set arms [list a {string repeat A 25} b {string repeat B 25}]
        \\set w [switch b $arms]
        \\set x [if {[string length [string repeat q 40]] > 0} {string repeat y 30}]
        \\set j 0
        \\while {$j < 5} {set t [string repeat z 40]; incr j}
        \\list $r $f $m $g $n $o $w $x [set k [string repeat k 10]] $j
    , 1, true);
}

test "a held value survives 100 collections and an unheld value is freed" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // The values stay out of the frame of the test. The helpers keep the
    // addresses as integers with the low bit set, so a scan of a native
    // stack or of the saved registers does not see them as pointers.
    const kept = try holdNew(&it, "string repeat ab 30");
    const gone = try evalAddr(&it, "string repeat cd 30");
    // A third block of the same size keeps the page.
    _ = try holdNew(&it, "string repeat ef 30");
    _ = try it.eval("set zz 1");
    for (0..100) |_| collectClean(&it);
    try expectHeldText(&it, kept, "abababababababababababababababababababababababababababababab");
    try expectFreed(&it, gone & ~@as(usize, 1));
    releaseAt(&it, kept);
    collectClean(&it);
    try expectFreed(&it, kept & ~@as(usize, 1));
}

/// Evaluates `script` and gives the address of the string of its value
/// with the low bit set.
noinline fn evalAddr(it: *tcl.Interp, script: []const u8) !usize {
    return @intFromPtr((try it.eval(script)).str.ptr) | 1;
}

/// Evaluates `script`, holds its value, and gives the address of the
/// string with the low bit set.
noinline fn holdNew(it: *tcl.Interp, script: []const u8) !usize {
    const v = try it.eval(script);
    try it.hold(v);
    return @intFromPtr(v.str.ptr) | 1;
}

/// The held value with the string at the address `addr` (low bit set).
noinline fn heldAt(it: *tcl.Interp, addr: usize) ?tcl.Value {
    for (it.held.list.items) |h| if (h == .str and @intFromPtr(h.str.ptr) == addr & ~@as(usize, 1)) return h;
    return null;
}

noinline fn expectHeldText(it: *tcl.Interp, addr: usize, want: []const u8) !void {
    const v = heldAt(it, addr) orelse return error.TestValueNotHeld;
    try std.testing.expectEqualStrings(want, try it.str(v));
}

noinline fn releaseAt(it: *tcl.Interp, addr: usize) void {
    if (heldAt(it, addr)) |v| it.release(v);
}

/// Clears 64 KiB of the stack below the caller, then collects. The
/// frames of the helpers above left their values in that memory, and a
/// conservative scan of the stack reads it.
noinline fn collectClean(it: *tcl.Interp) void {
    clearStack();
    it.collect();
}

noinline fn clearStack() void {
    var buf: [65536]u8 = undefined;
    @memset(&buf, 0);
    std.mem.doNotOptimizeAway(&buf);
}

/// Fails when the collector kept the block at `addr`. It first prints
/// each word of the roots of `it` that points into the block, with the
/// field of `Interp` that holds the word.
fn expectFreed(it: *tcl.Interp, addr: usize) !void {
    const heap = @import("heap.zig");
    if (heap.isFree(it.heap, addr)) return;
    const words: [*]const usize = @ptrCast(@alignCast(it));
    for (0..@sizeOf(tcl.Interp) / @sizeOf(usize)) |w| {
        const v = words[w];
        if (v < addr or v >= addr + 64) continue;
        const off = w * @sizeOf(usize);
        inline for (@typeInfo(tcl.Interp).@"struct".field_names) |name| {
            const at = @offsetOf(tcl.Interp, name);
            if (off >= at and off < at + @sizeOf(@FieldType(tcl.Interp, name))) std.debug.print("root: Interp.{s} + {d} = 0x{x}\n", .{ name, off - at, v });
        }
    }
    for (it.held.list.items) |h| if (h == .str and @intFromPtr(h.str.ptr) == addr) std.debug.print("root: held\n", .{});
    return error.TestBlockNotFreed;
}

test "a range from addRoot keeps the values in it" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    var slot: [2]tcl.Value = .{ try it.eval("string repeat xy 30"), try it.eval("string repeat zw 30") };
    try it.addRoot(std.mem.sliceAsBytes(&slot));
    _ = try it.eval("set zz 1");
    it.collect();
    try std.testing.expectEqualStrings("xyxyxyxyxyxyxyxyxyxyxyxyxyxyxyxyxyxyxyxyxyxyxyxyxyxyxyxyxyxy", try it.str(slot[0]));
    try std.testing.expectEqualStrings("zwzwzwzwzwzwzwzwzwzwzwzwzwzwzwzwzwzwzwzwzwzwzwzwzwzwzwzwzwzw", try it.str(slot[1]));
    it.removeRoot(std.mem.sliceAsBytes(&slot));
}

/// The steps left when the script reaches the memory limit.
fn stepsAtLimit(gc: bool, limit: usize) !u64 {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.gc.on = gc;
    it.compute_limit = 1_000_000_000;
    it.mem_limit = limit;
    const r = it.eval("set l {}; for {set i 0} {$i < 100000000} {incr i} {lappend l [string repeat x 50]}");
    try std.testing.expectError(error.TclError, r);
    try std.testing.expectEqualStrings("the script used too much memory", try it.str(it.result));
    return it.compute_limit;
}

test "with the collector off, the memory error stops at the same step" {
    const a = try stepsAtLimit(false, 8 << 20);
    const b = try stepsAtLimit(false, 8 << 20);
    try std.testing.expectEqual(a, b);
}

test "a loop under the limit gives the same result with the collector on or off" {
    for ([_]bool{ true, false }) |gc| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        it.gc.on = gc;
        it.compute_limit = 100_000_000;
        const v = try it.eval("set t 0; for {set i 0} {$i < 20000} {incr i} {set s [string repeat x [expr {$i % 50}]]; incr t [string length $s]}; set t");
        try std.testing.expectEqualStrings("490000", try it.str(v));
    }
}

// ---- lset in place ----

test "a constructor keeps its call chain through collections" {
    // The same script with and without a collection at each allocation.
    // `self caller` and `next` read the call chain of the outer `new`.
    const script =
        \\oo::class create Foo {
        \\    constructor {} { for {set i 0} {$i < 100} {incr i} { set x [string repeat ab 50] }; set ::c [catch {self caller} ::cr] }
        \\    method m {} { for {set i 0} {$i < 100} {incr i} { set x [string repeat cd 50] }; return [self next] }
        \\}
        \\oo::class create Bar { superclass Foo; method m {} { for {set i 0} {$i < 50} {incr i} { set y [string repeat ef 50] }; next } }
        \\set o [Bar new]
        \\list $::c $::cr [$o m]
    ;
    var got: [2][]const u8 = undefined;
    for ([_]u32{ 0, 1 }, 0..) |stress, k| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        it.setGcStress(stress);
        got[k] = try std.testing.allocator.dupe(u8, try it.str(try it.eval(script)));
    }
    defer for (got) |g| std.testing.allocator.free(g);
    try std.testing.expectEqualStrings(got[0], got[1]);
}

test "a long source collects, also with the precise roots" {
    // The file makes 200 MB of garbage under a limit of 16 MB. A precise
    // build collects only in a clean chain of frames, and `source` keeps
    // its script in that chain, so the run ends with no memory error.
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setRoot(&it, ".zig-cache");
    _ = try it.eval(try testkit.ownIn(it.alloc(),
        \\file mkdir .zig-cache/ztcl-source-gc
        \\set f [open .zig-cache/ztcl-source-gc/churn.tcl w]
        \\puts $f {for {set i 0} {$i < 2000} {incr i} { set s [string repeat x 100000] }; set done 1}
        \\close $f
    ));
    it.mem_limit = it.memUsed() + (16 << 20);
    _ = try it.eval(try testkit.ownIn(it.alloc(), "source .zig-cache/ztcl-source-gc/churn.tcl"));
    try std.testing.expectEqual(@as(?i64, 1), (try it.eval("set done")).asInt());
    it.mem_limit = std.math.maxInt(usize);
    _ = try it.eval(try testkit.ownIn(it.alloc(), "file delete -force .zig-cache/ztcl-source-gc"));
}

test "gc: the caches of the last long strings keep no string alive (#2582)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // `string length` puts the address of the string in the count cache
    // of the heap. The string of 4 MB is garbage after the proc returns.
    _ = try it.eval("proc f {} { set s [string repeat a 4000000]; string length $s; return }; f; set x 1");
    scrubStack();
    it.collect();
    try std.testing.expect(it.memUsed() < 2 << 20);
}

test "the collector keeps the scripts of the levels of info frame" {
    try gcSame(
        \\set r {}
        \\for {set i 0} {$i < 20} {incr i} {
        \\    eval [list proc p$i {} {set junk [string repeat x 50]; info frame 0}]
        \\    set junk [string repeat x 60]
        \\    lappend r [dict get [p$i] line] [info frame]
        \\}
        \\proc q {} {eval {set x [string repeat y 40]; proc g {} {string repeat w 30; info frame 0}; g}}
        \\lappend r [q] [eval {string repeat z 30; info frame}]
        \\set r
    , 1);
}

test "scrubCall leaves no old word directly below the caller (#2624)" {
    const arch = @import("builtin").cpu.arch;
    if (arch != .x86_64 and arch != .aarch64) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // The words that the frame and the saved registers of the function
    // that writes the zeros cover: each one has an old value first.
    var left: usize = 0;
    switch (comptime arch) {
        .x86_64 => asm volatile (
            \\movq $-64, %%rcx
            \\1: movq $0x5a5a5a5, (%%rsp,%%rcx,8)
            \\incq %%rcx
            \\jnz 1b
            ::: .{ .rcx = true, .cc = true, .memory = true }),
        .aarch64 => asm volatile (
            \\mov x10, #0x5a5a
            \\sub x9, sp, #512
            \\1: stp x10, x10, [x9], #16
            \\cmp sp, x9
            \\b.ne 1b
            ::: .{ .x9 = true, .x10 = true, .nzcv = true, .memory = true }),
        else => comptime unreachable,
    }
    it.scrubCall();
    switch (comptime arch) {
        .x86_64 => left = asm volatile (
            \\xorl %%eax, %%eax
            \\movq $-64, %%rcx
            \\1: orq (%%rsp,%%rcx,8), %%rax
            \\incq %%rcx
            \\jnz 1b
            : [ret] "={rax}" (-> usize),
            :
            : .{ .rcx = true, .cc = true, .memory = true }),
        .aarch64 => left = asm volatile (
            \\mov x0, #0
            \\sub x9, sp, #512
            \\1: ldp x10, x11, [x9], #16
            \\orr x0, x0, x10
            \\orr x0, x0, x11
            \\cmp sp, x9
            \\b.ne 1b
            : [ret] "={x0}" (-> usize),
            :
            : .{ .x9 = true, .x10 = true, .x11 = true, .nzcv = true, .memory = true }),
        else => comptime unreachable,
    }
    try std.testing.expectEqual(@as(usize, 0), left);
}

test "a switch keeps the scripts of its arms while it compiles" {
    var it: tcl.Interp = undefined;
    try it.init(testing.allocator);
    defer it.deinit();
    it.setGcStress(1);
    const r = try it.eval(
        \\proc h {o i} {switch $o {a {return x} write {if {$i} {return 1}; return 2} default {return {}}}}
        \\list [h write 0] [h write 1] [h a 0]
    );
    try testing.expectEqualStrings("2 1 x", try it.str(r));
}
