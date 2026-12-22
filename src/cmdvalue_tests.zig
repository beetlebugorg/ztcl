//! Tests of a command value: a command with a native target and no name
//! in a namespace (`interp.callTarget`), as the target of a variable
//! trace (`trace.addTarget`). The trace calls the target with the words
//! of the operation, and no script runs.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const testing = std.testing;
const interp = tcl.interp;
const trace = tcl.trace;

var seen: [256]u8 = undefined;
var seen_len: usize = 0;

/// Keeps the words of each call, and fails for a write of "bad".
fn record(it: *tcl.Interp, argv: []const tcl.Value, call: ?*interp.Cmd) interp.Error!tcl.Value {
    // The target finds itself through its call site, with no name.
    if (call == null or call.?.resolved == null) return it.fail("no call site", .{});
    for (argv[1..]) |w| {
        const s = try it.str(w);
        @memcpy(seen[seen_len..][0..s.len], s);
        seen_len += s.len;
        seen[seen_len] = ' ';
        seen_len += 1;
    }
    const v = try it.getVar("x");
    if (std.mem.eql(u8, try it.str(v), "bad")) return it.fail("no bad", .{});
    return tcl.Value.empty;
}

fn isRecord(_: u32, c: *interp.Command) bool {
    return c.impl.native == &record;
}

test "a command value is the target of a variable trace" {
    var it: tcl.Interp = undefined;
    try it.init(testing.allocator);
    defer it.deinit();
    seen_len = 0;
    const c = try it.alloc().create(interp.Command);
    c.* = .{ .name = "", .impl = .{ .native = record } };
    _ = try it.eval("set x 1");
    try trace.addTarget(&it, "x", trace.op_write, c);
    _ = try it.eval("set x 2");
    try testing.expectEqualStrings("x  write ", seen[0..seen_len]);
    // trace info does not list it, and no command has its name.
    try testing.expectEqualStrings("", try it.str(try it.eval("trace info variable x")));
    // The message of the target is the error of the write.
    try testing.expectEqualStrings("can't set \"x\": no bad", try it.str(try it.eval("catch {set x bad} m; set m")));
    try testing.expectEqual(c, (try trace.removeTarget(&it, "x", trace.op_write, @as(u32, 0), isRecord)).?);
    seen_len = 0;
    _ = try it.eval("set x 3");
    try testing.expectEqual(@as(usize, 0), seen_len);
}

var calls: u32 = 0;

fn count(_: *tcl.Interp, _: []const tcl.Value, _: ?*interp.Cmd) interp.Error!tcl.Value {
    calls += 1;
    return tcl.Value.empty;
}

fn isCount(_: u32, c: *interp.Command) bool {
    return c.impl.native == &count;
}

test "a command value is the target of a command trace and an execution hook" {
    var it: tcl.Interp = undefined;
    try it.init(testing.allocator);
    defer it.deinit();
    const c = try it.alloc().create(interp.Command);
    c.* = .{ .name = "", .impl = .{ .native = count } };
    _ = try it.eval("proc p {} {return 1}");
    calls = 0;
    try trace.addCommandTarget(&it, "p", 1, c);
    try testing.expectEqualStrings("", try it.str(try it.eval("trace info command p")));
    _ = try it.eval("rename p q");
    try testing.expectEqual(@as(u32, 1), calls);
    try trace.removeCommandTarget(&it, "q", 1, @as(u32, 0), isCount);
    _ = try it.eval("rename q p");
    try testing.expectEqual(@as(u32, 1), calls);
    calls = 0;
    try trace.addExecTarget(&it, c, 100, true);
    _ = try it.eval("p; p");
    try testing.expect(calls >= 2);
    try testing.expect(trace.removeExecTarget(&it, @as(u32, 0), isCount));
    calls = 0;
    _ = try it.eval("p");
    try testing.expectEqual(@as(u32, 0), calls);
}

var got: [256]u8 = undefined;
var got_len: usize = 0;

/// Keeps its words, and returns the count of words.
fn hello(it: *tcl.Interp, argv: []const tcl.Value, call: ?*interp.Cmd) interp.Error!tcl.Value {
    _ = call;
    for (argv[1..]) |w| {
        const s = try it.str(w);
        @memcpy(got[got_len..][0..s.len], s);
        got_len += s.len;
        got[got_len] = ';';
        got_len += 1;
    }
    return .{ .int = @intCast(argv.len) };
}

fn runValueForms(jit: bool) !void {
    var it: tcl.Interp = undefined;
    try it.init(testing.allocator);
    defer it.deinit();
    if (jit and !it.enableJit(.{ .threshold = 0 })) return error.SkipZigTest;
    try it.allow(@backingInt(interp.Capability.event));
    got_len = 0;
    // The text is a script that would fail, and a proc of the same name
    // as its first word: neither runs.
    _ = try it.eval("proc puts args {error shadow}");
    const v = try it.commandValue("puts boom", hello, null);
    try it.setVar("cb", v);
    try testing.expect(it.commandOfValue(v) != null);
    try testing.expectEqualStrings("puts boom", try it.str(try it.eval("set cb")));
    try testing.expectEqualStrings("1", try it.str(try it.eval("eval $cb")));
    try testing.expectEqualStrings("3", try it.str(try it.eval("eval [list $cb a {b c}]")));
    try testing.expectEqualStrings("2", try it.str(try it.eval("proc p {} {uplevel 1 [list $::cb up]}; p")));
    try testing.expectEqualStrings("2", try it.str(try it.eval("{*}[list $cb x]")));
    try testing.expectEqualStrings("1", try it.str(try it.eval("set n 0; for {set i 0} {$i < 50} {incr i} {incr n [eval $cb]}; expr {$n / 50}")));
    const tk = @import("testkit.zig");
    it.hosts.event = .{ .now = tk.now, .sleep = tk.sleep };
    _ = try it.eval("set done 0; after 0 [list $cb later]; after 1 {set done 1}; vwait done");
    try testing.expectEqualStrings("a;b c;up;x;later;", got[0..got_len]);
    // A copy of the text at another address is a plain script.
    try testing.expectError(error.TclError, it.eval("eval [string cat $cb]"));
    try testing.expectEqualStrings("0", try it.str(try it.eval("llength [lsearch -all [info commands] {puts boom}]")));
    // The string form joins other strings.
    try testing.expectEqualStrings("<puts boom>", try it.str(try it.eval("string cat < $cb >")));
}

test "a command value runs with eval, uplevel, after, and a list" {
    try runValueForms(false);
}

test "a command value runs the same with the JIT" {
    try runValueForms(true);
}

test "the collector keeps a command value while the string lives" {
    var it: tcl.Interp = undefined;
    try it.init(testing.allocator);
    defer it.deinit();
    got_len = 0;
    try it.setVar("cb", try it.commandValue("cb", hello, null));
    it.collect();
    try testing.expectEqualStrings("2", try it.str(try it.eval("eval [list $cb kept]")));
}

fn runExpandForms(jit: bool) !void {
    var it: tcl.Interp = undefined;
    try it.init(testing.allocator);
    defer it.deinit();
    if (jit and !it.enableJit(.{ .threshold = 0 })) return error.SkipZigTest;
    got_len = 0;
    _ = try it.eval("proc puts args {error shadow}");
    try it.setVar("cv", try it.commandValue("puts boom", hello, null));
    // A compiled expansion of the value, at the top and in a proc.
    try testing.expectEqualStrings("3", try it.str(try it.eval("{*}$cv moveto 0.5")));
    try testing.expectEqualStrings("3", try it.str(try it.eval("proc p {} {{*}$::cv scroll 2}; p; p")));
    // eval with more words keeps the command and splits each other word.
    try testing.expectEqualStrings("4", try it.str(try it.eval("eval $cv x {y z}")));
    try testing.expectEqualStrings("4", try it.str(try it.eval("proc q {} {eval $::cv a {b c}}; q; q")));
    // uplevel with more words, as a tearoff of Tk calls it.
    try testing.expectEqualStrings("4", try it.str(try it.eval("proc u {} {uplevel #0 $::cv up {1 2}}; u")));
    try testing.expectEqualStrings("2", try it.str(try it.eval("proc w {} {uplevel 1 [list $::cv] v}; w; w")));
    try testing.expectEqualStrings("moveto;0.5;scroll;2;scroll;2;x;y;z;a;b;c;a;b;c;up;1;2;v;v;", got[0..got_len]);
}

test "a command value stays through {*} and eval with more words" {
    try runExpandForms(false);
}

test "a command value stays through {*} and eval with more words, with the JIT" {
    try runExpandForms(true);
}

test "trace add runs a command value with the trace words" {
    var it: tcl.Interp = undefined;
    try it.init(testing.allocator);
    defer it.deinit();
    got_len = 0;
    _ = try it.eval("proc puts args {error shadow}");
    try it.setVar("cb", try it.commandValue("puts boom", hello, null));
    _ = try it.eval("set x 1; trace add variable x write $cb; set x 2");
    _ = try it.eval("proc p {} {}; trace add command p rename [list $cb c]; rename p q");
    _ = try it.eval("trace add execution q enter $cb; q");
    try testing.expectEqualStrings("x;;write;c;::p;::q;rename;q;enter;", got[0..got_len]);
}

/// Calls the alias `del` of a child, which deletes the child.
fn callDel(it: *tcl.Interp, _: []const tcl.Value, _: ?*interp.Cmd) interp.Error!tcl.Value {
    return it.callWords(&.{.{ .str = "del" }});
}

test "a timer of a command value can delete its interpreter (ztcl#2597)" {
    var it: tcl.Interp = undefined;
    try it.init(testing.allocator);
    defer it.deinit();
    const tk = @import("testkit.zig");
    try it.allow(@backingInt(interp.Capability.event) | @backingInt(interp.Capability.interp));
    it.hosts.event = .{ .now = tk.now, .sleep = tk.sleep };
    _ = try it.eval("proc del c {incr ::n; interp delete $c}; set n 0");
    for ([_][]const u8{ "after 0 $cb", "after idle [list $cb x]" }) |script| {
        _ = try it.eval("interp create c; interp alias c del {} del c");
        const x = it.children.get("c").?.it;
        try x.setVar("cb", try x.commandValue("cb", callDel, null));
        // The timer holds the value until its script ends.
        _ = try x.eval(script);
        _ = try it.eval("after 5 {set done 1}; vwait done");
        try testing.expect(it.children.get("c") == null);
    }
    try testing.expectEqualStrings("2", try it.str(try it.eval("set n")));
}
