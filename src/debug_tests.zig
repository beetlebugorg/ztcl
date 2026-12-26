//! Tests of `ztcl debug` (`debug.zig`) and its MCP server
//! (`debugmcp.zig`), with no terminal and no process.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const debug = @import("debug.zig");
const debugmcp = @import("debugmcp.zig");
const options = @import("build_options");
const testkit = @import("testkit.zig");

const average =
    \\proc average {items} {
    \\    set total 0
    \\    set n 0
    \\    foreach x $items {
    \\        incr total $x
    \\        if {$x < 0} { set n 0 } else { incr n }
    \\    }
    \\    return [expr {$total / $n}]
    \\}
    \\proc report {} {
    \\    puts "avg [average {4 6 8}]"
    \\    puts "avg [average {3 -3}]"
    \\}
    \\report
    \\
;

fn has(text: []const u8, part: []const u8) !void {
    if (std.mem.indexOf(u8, text, part) == null) {
        std.debug.print("missing: {s}\nin:\n{s}\n", .{ part, text });
        return error.TestExpectedEqual;
    }
}

test "explain gives the stack with the locals and the changes of the last call" {
    if (!options.mod_probe) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    var rep = try debug.run(&it, average, .{ .explain = true });
    defer rep.deinit();
    try std.testing.expect(!rep.ok);
    const text = try debug.writeText(it.alloc(), &rep, .{});
    try has(text, "error: divide by zero\n");
    try has(text, "at: expr {$total / $n}\n");
    try has(text, "  average {3 -3}\n    items = 3 -3\n    total = 0\n    n = 0\n    x = -3\n  report\n");
    try has(text, "  n: 1 -> 0 (line 6 to 8)\n");
    try has(text, "  x: 3 -> -3 (line 6 to 5)\n");
    // Only the last call: the changes of the first call are not there.
    try std.testing.expect(std.mem.indexOf(u8, text, "18") == null);
    const js = try debug.writeJson(it.alloc(), &rep, .{});
    try has(js, "\"status\":\"error\"");
    try has(js, "{\"var\":\"n\",\"from\":\"1\",\"to\":\"0\",\"line\":6,\"next\":8}");
}

test "a run with probes, the budget, and a bad probe" {
    if (!options.mod_probe) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    var rep = try debug.run(&it, "proc f {a} {expr {$a * 2}}; foreach i {1 2 3 4 5} {f $i}", .{ .probes = &.{"-proc f -capture a"} });
    defer rep.deinit();
    try std.testing.expect(rep.ok);
    const text = try debug.writeText(it.alloc(), &rep, .{ .last = 2 });
    try has(text, "status: ok\nprobes:\n");
    try has(text, "p2 proc f: 5 hits, 5 records, 0 dropped, 0 errors\n");
    try has(text, "records (the last 2 of 5; --detail records), oldest first:\n  #3 p2 proc=f words=f 4 a=4\n");
    const small = try debug.writeText(it.alloc(), &rep, .{ .budget = 40 });
    try has(small, "status: ok\n");
    try has(small, "bytes left out: use --budget ");
    try it.reset();
    try std.testing.expectError(error.TclError, debug.run(&it, "set x 1", .{ .probes = &.{"-bogus"} }));
}

test "a reset keeps the current folder" {
    if (comptime !tcl.fsroot.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try tcl.fsroot.setHost(&it);
    try it.allow(@backingInt(tcl.interp.Capability.file) | @backingInt(tcl.interp.Capability.interp));
    const before = try std.testing.allocator.dupe(u8, it.fs.cwd);
    defer std.testing.allocator.free(before);
    try it.reset();
    // New values take the memory of the old heap.
    _ = try it.eval("set l {}; for {set i 0} {$i < 2000} {incr i} {lappend l [string repeat x $i]}; interp create c");
    try std.testing.expectEqualStrings(before, it.fs.cwd);
    try std.testing.expectEqualStrings(before, try it.str(try it.eval("c eval pwd")));
}

test "a reset frees the state of the templates" {
    if (!options.mod_template) return error.SkipZigTest;
    // The allocator of the test finds a state that the reset leaks.
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const code = "package require ztcl::template; ztcl::template render {a{{x}}} {x 1}";
    for (0..2) |_| {
        try std.testing.expectEqualStrings("a1", try it.str(try it.eval(code)));
        try std.testing.expect(it.template != null);
        try it.reset();
        try std.testing.expect(it.template == null);
    }
}

fn noRead(_: ?*anyopaque, _: []const u8, _: std.mem.Allocator) anyerror![]u8 {
    return error.FileNotFound;
}

test "the MCP server answers initialize, tools/list, and tools/call" {
    if (!options.mod_probe) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const input =
        \\{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}
        \\{"jsonrpc":"2.0","method":"notifications/initialized"}
        \\{"jsonrpc":"2.0","id":2,"method":"tools/list"}
        \\{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"ztcl_run","arguments":{"script":"proc f {a} {puts hi$a}; f 1; f 2","probes":["-proc f -capture a"]}}}
        \\{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"ztcl_records","arguments":{"where":"a > 1"}}}
        \\{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"ztcl_eval","arguments":{"code":"info procs f"}}}
        \\{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"ztcl_run","arguments":{"path":"none.tcl"}}}
        \\{"jsonrpc":"2.0","id":7,"method":"bogus"}
        \\{"jsonrpc":"2.0","id":8,"method":"tools/call","params":{"name":"ztcl_browse","arguments":{"url":"http://127.0.0.1/"}}}
        \\not json
        \\
    ;
    var in: std.Io.Reader = .fixed(input);
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    var server: debugmcp.Server = .{ .it = &it, .gpa = std.testing.allocator, .read = noRead };
    defer server.captured.deinit(std.testing.allocator);
    try debugmcp.serve(&server, &in, &out.writer);
    const text = out.written();
    var lines = std.mem.splitScalar(u8, std.mem.trimEnd(u8, text, "\n"), '\n');
    var n: usize = 0;
    while (lines.next()) |_| n += 1;
    // One answer for each request with an id, and one for the bad line.
    try std.testing.expectEqual(@as(usize, 9), n);
    try has(text, "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"protocolVersion\":\"2025-06-18\",\"capabilities\":{\"tools\":{}}");
    try has(text, "\"name\":\"ztcl_explain\"");
    try has(text, "\"name\":\"ztcl_browse\"");
    // ztcl_browse has no browser and no socket without the capabilities.
    try has(text, "\"id\":8,\"result\":{\"content\":[{\"type\":\"text\",\"text\":\"ztcl_browse needs more capabilities: start the server with ztcl debug --mcp --allow interp,package,file,channels,socket,event,clock,exec\"}],\"isError\":true}");
    try has(text, "status: ok\\nprobes:\\n  p2 proc f: 2 hits");
    try has(text, "output:\\nhi1\\nhi2\\n");
    try has(text, "\\\"values\\\":{\\\"a\\\":\\\"2\\\"}");
    try has(text, "{\"jsonrpc\":\"2.0\",\"id\":5,\"result\":{\"content\":[{\"type\":\"text\",\"text\":\"f\"}],\"isError\":false}}");
    try has(text, "none.tcl: FileNotFound\"}],\"isError\":true");
    try has(text, "\"id\":7,\"error\":{\"code\":-32601");
    try has(text, "\"id\":null,\"error\":{\"code\":-32700");
}

var fake_now: i64 = 1000;
fn fakeClock(_: ?*anyopaque) i64 {
    fake_now += 7;
    return fake_now;
}

fn outText(ctx: ?*anyopaque, bytes: []const u8) void {
    const l: *std.ArrayList(u8) = @ptrCast(@alignCast(ctx.?));
    l.appendSlice(std.testing.allocator, bytes) catch {};
}

/// Runs `script` with the fake clock and the tape `t`, and gives the
/// output of `puts`.
fn runTaped(t: *tcl.tape.Tape, script: []const u8, probes: []const []const u8, buf: *std.ArrayList(u8)) !debug.Report {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.hosts.clock = .{ .now = fakeClock };
    try it.allow(@backingInt(tcl.interp.Capability.clock));
    it.output = .{ .ctx = buf, .write = outText };
    return debug.run(&it, script, .{ .tape = t, .probes = probes });
}

test "a replay gives the recorded clock, also with new probes" {
    if (!options.mod_probe) return error.SkipZigTest;
    const script = "proc f {} {clock microseconds}; set a [f]; set b [f]; puts [expr {$b - $a}],[expr {$a % 1000}]";
    var rec: tcl.tape.Tape = .{ .gpa = std.testing.allocator, .mode = .record };
    defer rec.deinit();
    var out1: std.ArrayList(u8) = .empty;
    defer out1.deinit(std.testing.allocator);
    var r1 = try runTaped(&rec, script, &.{}, &out1);
    defer r1.deinit();
    try std.testing.expectEqual(@as(usize, 2), rec.entries.items.len);
    var file: std.ArrayList(u8) = .empty;
    defer file.deinit(std.testing.allocator);
    try tcl.tape.write(&rec, std.testing.allocator, &file);
    // The clock moves on, and the replay still gives the old times.
    fake_now += 500;
    var rep_tape: tcl.tape.Tape = .{ .gpa = std.testing.allocator, .mode = .replay };
    defer rep_tape.deinit();
    try tcl.tape.parse(&rep_tape, file.items);
    var out2: std.ArrayList(u8) = .empty;
    defer out2.deinit(std.testing.allocator);
    var r2 = try runTaped(&rep_tape, script, &.{"-proc f -stack"}, &out2);
    defer r2.deinit();
    try std.testing.expectEqualStrings(out1.items, out2.items);
    try std.testing.expectEqualStrings("replayed 2 of 2 inputs", r2.tape_note);
    try std.testing.expectEqual(@as(usize, 2), r2.records.len);
    // A script that asks for the inputs in another order leaves the tape.
    var bad: tcl.tape.Tape = .{ .gpa = std.testing.allocator, .mode = .replay };
    defer bad.deinit();
    try tcl.tape.parse(&bad, file.items);
    var out3: std.ArrayList(u8) = .empty;
    defer out3.deinit(std.testing.allocator);
    var r3 = try runTaped(&bad, "set x 1; clock microseconds", &.{}, &out3);
    defer r3.deinit();
    try std.testing.expect(!r3.ok);
    try std.testing.expectEqualStrings("ZTCL TAPE DIVERGED", r3.errorcode);
    try has(r3.tape_note, "the replay left the tape: entry 1 of the tape is clock at unit ");
}

test "who set a variable, when it got a value, and the first error" {
    if (!options.mod_probe) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const script = "proc step {k} { global x; set x [expr {$x * 2 + $k}] }; set x 1; foreach k {1 2 3 4} { step $k }; catch {error early}; error late";
    var rep = try debug.run(&it, script, .{ .questions = &.{ .{ .kind = .who_set, .name = "x" }, .{ .kind = .when, .name = "x", .value = "8" } } });
    defer rep.deinit();
    try std.testing.expectEqual(@as(usize, 2), rep.answers.len);
    try has(rep.answers[0], "x: was last set to 42 at unit ");
    try has(rep.answers[0], "stack: {step 4}");
    try has(rep.answers[1], "x: got the value 8 at unit ");
    try has(rep.answers[1], "stack: {step 2}");
    try has(rep.first_error, "early (at error early, unit ");
}

/// Runs `script` with files in `.zig-cache/ztcl-tape-test-PID`, `exec` of
/// `echo`, and the tape `t`.
fn runFiles(t: *tcl.tape.Tape, pre: []const u8, script: []const u8, buf: *std.ArrayList(u8)) !debug.Report {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.file) | @backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.exec));
    it.hosts.exec = .{ .allow = &.{"echo"}, .timeout_ms = 5000, .env = &.{"PATH=/usr/bin:/bin"} };
    try tcl.fsroot.setRoot(&it, ".zig-cache");
    _ = it.eval(try testkit.ownIn(it.alloc(), pre)) catch |e| {
        std.debug.print("setup: {s}\n", .{try it.str(it.result)});
        return e;
    };
    try tcl.fsroot.setRoot(&it, try testkit.own(it.alloc(), ".zig-cache/ztcl-tape-test"));
    it.output = .{ .ctx = buf, .write = outText };
    return debug.run(&it, script, .{ .tape = t });
}

test "a replay gives the recorded file data and exec results" {
    if (!options.mod_probe) return error.SkipZigTest;
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    defer testkit.removeOwn("ztcl-tape-test");
    const make = "set d .zig-cache/ztcl-tape-test; file delete -force $d; file mkdir $d; set f [open $d/a.txt w]; puts -nonewline $f abc; close $f";
    const script = "puts [file exists a.txt],[file size a.txt],[glob -nocomplain *.txt],[exec echo hi],[catch {exec echo-none}]";
    var rec: tcl.tape.Tape = .{ .gpa = std.testing.allocator, .mode = .record };
    defer rec.deinit();
    var out1: std.ArrayList(u8) = .empty;
    defer out1.deinit(std.testing.allocator);
    var r1 = try runFiles(&rec, make, script, &out1);
    defer r1.deinit();
    try std.testing.expectEqualStrings("1,3,a.txt,hi,1\n", out1.items);
    var file: std.ArrayList(u8) = .empty;
    defer file.deinit(std.testing.allocator);
    try tcl.tape.write(&rec, std.testing.allocator, &file);
    // The file goes away, and the replay still gives the old data.
    var rep: tcl.tape.Tape = .{ .gpa = std.testing.allocator, .mode = .replay };
    defer rep.deinit();
    try tcl.tape.parse(&rep, file.items);
    var out2: std.ArrayList(u8) = .empty;
    defer out2.deinit(std.testing.allocator);
    var r2 = try runFiles(&rep, "file delete -force .zig-cache/ztcl-tape-test/a.txt", script, &out2);
    defer r2.deinit();
    try std.testing.expectEqualStrings(out1.items, out2.items);
    try std.testing.expect(r2.ok);
}

fn fillHi(_: ?*anyopaque, a: std.mem.Allocator) std.mem.Allocator.Error!?[]const u8 {
    return try a.dupe(u8, "hi");
}

fn fillNone(_: ?*anyopaque, _: std.mem.Allocator) std.mem.Allocator.Error!?[]const u8 {
    return null;
}

test "a replay gives the recorded entropy and environment" {
    if (!options.mod_probe) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    var rec: tcl.tape.Tape = .{ .gpa = std.testing.allocator, .mode = .record };
    defer rec.deinit();
    tcl.tape.start(&it, &rec);
    try std.testing.expectEqualStrings("hi", (try tcl.tape.bytes(&it, .random, null, fillHi)).?);
    try std.testing.expect(try tcl.tape.bytes(&it, .env, null, fillNone) == null);
    tcl.tape.stop(&it);
    var rep: tcl.tape.Tape = .{ .gpa = std.testing.allocator, .mode = .replay };
    defer rep.deinit();
    var file: std.ArrayList(u8) = .empty;
    defer file.deinit(std.testing.allocator);
    try tcl.tape.write(&rec, std.testing.allocator, &file);
    try tcl.tape.parse(&rep, file.items);
    tcl.tape.start(&it, &rep);
    defer tcl.tape.stop(&it);
    try std.testing.expectEqualStrings("hi", (try tcl.tape.bytes(&it, .random, null, fillNone)).?);
    try std.testing.expect(try tcl.tape.bytes(&it, .env, null, fillHi) == null);
}

const dap_script =
    \\proc f {x} {
    \\    set y [expr {$x * 2}]
    \\    return $y
    \\}
    \\set r [f 3]
    \\puts $r
;

fn dapRead(_: ?*anyopaque, _: []const u8, a: std.mem.Allocator) anyerror![]u8 {
    return a.dupe(u8, dap_script);
}

fn frame(a: std.mem.Allocator, out: *std.ArrayList(u8), body: []const u8) !void {
    try out.print(a, "Content-Length: {d}\r\n\r\n{s}", .{ body.len, body });
}

test "the DAP server stops at a breakpoint, steps, and gives the stack" {
    if (!options.mod_probe) return error.SkipZigTest;
    const a = std.testing.allocator;
    var it: tcl.Interp = undefined;
    try it.init(a);
    defer it.deinit();
    var in: std.ArrayList(u8) = .empty;
    defer in.deinit(a);
    const reqs = [_][]const u8{
        \\{"seq":1,"type":"request","command":"initialize","arguments":{"adapterID":"ztcl"}}
        ,
        \\{"seq":2,"type":"request","command":"launch","arguments":{"program":"/w/t.tcl"}}
        ,
        \\{"seq":3,"type":"request","command":"setBreakpoints","arguments":{"source":{"path":"/w/t.tcl"},"breakpoints":[{"line":3},{"line":2,"condition":"$x > 5"}]}}
        ,
        \\{"seq":4,"type":"request","command":"configurationDone"}
        ,
        \\{"seq":5,"type":"request","command":"stackTrace","arguments":{"threadId":1}}
        ,
        \\{"seq":6,"type":"request","command":"variables","arguments":{"variablesReference":1}}
        ,
        \\{"seq":7,"type":"request","command":"evaluate","arguments":{"expression":"expr {$y + 1}","frameId":0}}
        ,
        \\{"seq":8,"type":"request","command":"next","arguments":{"threadId":1}}
        ,
        \\{"seq":9,"type":"request","command":"stackTrace","arguments":{"threadId":1}}
        ,
        \\{"seq":10,"type":"request","command":"continue","arguments":{"threadId":1}}
        ,
        \\{"seq":11,"type":"request","command":"disconnect"}
        ,
    };
    for (reqs) |r| try frame(a, &in, r);
    var reader: std.Io.Reader = .fixed(in.items);
    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    var server: tcl.dap.Server = .{ .it = &it, .gpa = a, .in = &reader, .out = &out.writer, .read = dapRead };
    try tcl.dap.serve(&server);
    const text = out.written();
    // The condition of line 2 is false, so the first stop is line 3.
    try has(text, "\"event\":\"stopped\",\"body\":{\"reason\":\"breakpoint\"");
    try has(text, "{\"id\":0,\"name\":\"f 3\",\"line\":3,\"column\":1,\"source\":{\"name\":\"t.tcl\",\"path\":\"/w/t.tcl\"}}");
    try has(text, "{\"name\":\"x\",\"value\":\"3\",\"variablesReference\":0},{\"name\":\"y\",\"value\":\"6\"");
    try has(text, "\"command\":\"evaluate\",\"body\":{\"result\":\"7\"");
    // The step leaves `f` and stops at the next line of the top level.
    try has(text, "\"reason\":\"step\"");
    try has(text, "{\"id\":0,\"name\":\"<top>\",\"line\":6");
    try has(text, "\"category\":\"stdout\",\"output\":\"6\\n\"");
    try has(text, "\"event\":\"exited\",\"body\":{\"exitCode\":0}");
}

const dap_loop_script =
    \\set n 0
    \\while {$n < 3} {
    \\    incr n
    \\}
    \\catch {error boom}
    \\puts $n
;

fn dapReadLoop(_: ?*anyopaque, _: []const u8, a: std.mem.Allocator) anyerror![]u8 {
    return a.dupe(u8, dap_loop_script);
}

/// A poll that says a request waits after the first lines of the run.
fn pollLater(ctx: ?*anyopaque) bool {
    const n: *u32 = @ptrCast(@alignCast(ctx.?));
    n.* += 1;
    return n.* == 2;
}

test "the DAP server stops in a loop body of the top level, at an error, and at a pause" {
    if (!options.mod_probe) return error.SkipZigTest;
    const a = std.testing.allocator;
    var it: tcl.Interp = undefined;
    try it.init(a);
    defer it.deinit();
    var in: std.ArrayList(u8) = .empty;
    defer in.deinit(a);
    const reqs = [_][]const u8{
        \\{"seq":1,"type":"request","command":"initialize","arguments":{"adapterID":"ztcl"}}
        ,
        \\{"seq":2,"type":"request","command":"launch","arguments":{"program":"/w/l.tcl"}}
        ,
        \\{"seq":3,"type":"request","command":"setBreakpoints","arguments":{"source":{"path":"/w/l.tcl"},"breakpoints":[{"line":3,"condition":"$n == 1"}]}}
        ,
        \\{"seq":4,"type":"request","command":"setExceptionBreakpoints","arguments":{"filters":["error"]}}
        ,
        \\{"seq":5,"type":"request","command":"configurationDone"}
        ,
        \\{"seq":6,"type":"request","command":"stackTrace","arguments":{"threadId":1}}
        ,
        \\{"seq":7,"type":"request","command":"continue","arguments":{"threadId":1}}
        ,
        \\{"seq":8,"type":"request","command":"stackTrace","arguments":{"threadId":1}}
        ,
        \\{"seq":9,"type":"request","command":"continue","arguments":{"threadId":1}}
        ,
    };
    for (reqs) |r| try frame(a, &in, r);
    var reader: std.Io.Reader = .fixed(in.items);
    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    var server: tcl.dap.Server = .{ .it = &it, .gpa = a, .in = &reader, .out = &out.writer, .read = dapReadLoop };
    try tcl.dap.serve(&server);
    const text = out.written();
    try has(text, "\"exceptionBreakpointFilters\":[{\"filter\":\"error\"");
    // Line 3 is in the body of the while. The condition holds at the second pass.
    try has(text, "\"reason\":\"breakpoint\"");
    try has(text, "{\"id\":0,\"name\":\"<top>\",\"line\":3");
    // The caught error stops, and the run goes on after it.
    try has(text, "\"reason\":\"exception\",\"threadId\":1,\"allThreadsStopped\":true,\"description\":\"boom\"");
    try has(text, "{\"id\":0,\"name\":\"<top>\",\"line\":5");
    try has(text, "\"output\":\"3\\n\"");

    // A pause in a run of the loop.
    var it2: tcl.Interp = undefined;
    try it2.init(a);
    defer it2.deinit();
    var in2: std.ArrayList(u8) = .empty;
    defer in2.deinit(a);
    const reqs2 = [_][]const u8{
        \\{"seq":1,"type":"request","command":"launch","arguments":{"program":"/w/l.tcl"}}
        ,
        \\{"seq":2,"type":"request","command":"configurationDone"}
        ,
        \\{"seq":3,"type":"request","command":"pause","arguments":{"threadId":1}}
        ,
        \\{"seq":4,"type":"request","command":"continue","arguments":{"threadId":1}}
        ,
    };
    for (reqs2) |r| try frame(a, &in2, r);
    var reader2: std.Io.Reader = .fixed(in2.items);
    var out2: std.Io.Writer.Allocating = .init(a);
    defer out2.deinit();
    var polls: u32 = 0;
    var server2: tcl.dap.Server = .{ .it = &it2, .gpa = a, .in = &reader2, .out = &out2.writer, .read = dapReadLoop, .poll = pollLater, .poll_ctx = &polls, .poll_every = 1 };
    try tcl.dap.serve(&server2);
    try has(out2.written(), "\"reason\":\"pause\"");
    try has(out2.written(), "\"event\":\"exited\",\"body\":{\"exitCode\":0}");
}

const dap_lines_script =
    \\proc id {x} {
    \\    return $x
    \\}
    \\proc f {n} {
    \\    set k [expr {$n * 3}]
    \\    set a(3) [id $k]
    \\    set b $a([expr {$n + 2}])
    \\    set c [string cat $b [
    \\        id 6]]
    \\    if {$n > 5} {
    \\        set c 0
    \\    } else { set d [list {*}[list $c]] }
    \\    return $d
    \\}
    \\set r [f 1]
    \\foreach i {1} {
    \\    set q [list {*}[list $i]]
    \\    set q [expr {$i + 1}]
    \\}
    \\puts $r
;

fn dapReadLines(_: ?*anyopaque, _: []const u8, a: std.mem.Allocator) anyerror![]u8 {
    return a.dupe(u8, dap_lines_script);
}

/// The line of each stop of a run with a breakpoint on each line.
fn dapStops(plain: bool, lines: *std.ArrayList(u32)) !void {
    const a = std.testing.allocator;
    var it: tcl.Interp = undefined;
    try it.init(a);
    defer it.deinit();
    it.no_inline = plain;
    var in: std.ArrayList(u8) = .empty;
    defer in.deinit(a);
    try frame(a, &in, "{\"seq\":1,\"type\":\"request\",\"command\":\"launch\",\"arguments\":{\"program\":\"/w/s.tcl\"}}");
    var breaks: std.ArrayList(u8) = .empty;
    defer breaks.deinit(a);
    for (1..21) |n| try breaks.print(a, "{s}{{\"line\":{d}}}", .{ if (n == 1) "" else ",", n });
    const set = try std.fmt.allocPrint(a, "{{\"seq\":2,\"type\":\"request\",\"command\":\"setBreakpoints\",\"arguments\":{{\"source\":{{\"path\":\"/w/s.tcl\"}},\"breakpoints\":[{s}]}}}}", .{breaks.items});
    defer a.free(set);
    try frame(a, &in, set);
    try frame(a, &in, "{\"seq\":3,\"type\":\"request\",\"command\":\"configurationDone\"}");
    for (0..40) |_| {
        try frame(a, &in, "{\"seq\":4,\"type\":\"request\",\"command\":\"stackTrace\",\"arguments\":{\"threadId\":1}}");
        try frame(a, &in, "{\"seq\":5,\"type\":\"request\",\"command\":\"continue\",\"arguments\":{\"threadId\":1}}");
    }
    var reader: std.Io.Reader = .fixed(in.items);
    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    var server: tcl.dap.Server = .{ .it = &it, .gpa = a, .in = &reader, .out = &out.writer, .read = dapReadLines };
    try tcl.dap.serve(&server);
    const text = out.written();
    try has(text, "\"output\":\"36\\n\"");
    var at: usize = 0;
    while (std.mem.indexOfPos(u8, text, at, "\"event\":\"stopped\"")) |stop| {
        const top = std.mem.indexOfPos(u8, text, stop, "\"stackFrames\":[{") orelse return error.TestUnexpectedResult;
        const from = (std.mem.indexOfPos(u8, text, top, "\"line\":") orelse return error.TestUnexpectedResult) + 7;
        const end = std.mem.indexOfNonePos(u8, text, from, "0123456789") orelse text.len;
        try lines.append(a, try std.fmt.parseInt(u32, text[from..end], 10));
        at = end;
    }
}

test "a breakpoint stops one time on a line with the inline forms on and off (#1246)" {
    if (!options.mod_probe) return error.SkipZigTest;
    for ([_]bool{ false, true }) |plain| {
        var lines: std.ArrayList(u32) = .empty;
        defer lines.deinit(std.testing.allocator);
        try dapStops(plain, &lines);
        const want = [_]u32{ 1, 4, 15, 5, 6, 2, 7, 8, 9, 2, 10, 12, 13, 16, 17, 18, 20 };
        try std.testing.expectEqualSlices(u32, &want, lines.items);
    }
}

const dap_uncaught_script =
    \\catch {error boom}
    \\try {error trapped} trap {} {} {}
    \\proc f {} {error real}
    \\f
;

fn dapReadUncaught(_: ?*anyopaque, _: []const u8, a: std.mem.Allocator) anyerror![]u8 {
    return a.dupe(u8, dap_uncaught_script);
}

test "the DAP server stops only at an uncaught error with the filter uncaught" {
    if (!options.mod_probe) return error.SkipZigTest;
    const a = std.testing.allocator;
    var it: tcl.Interp = undefined;
    try it.init(a);
    defer it.deinit();
    var in: std.ArrayList(u8) = .empty;
    defer in.deinit(a);
    const reqs = [_][]const u8{
        \\{"seq":1,"type":"request","command":"launch","arguments":{"program":"/w/u.tcl"}}
        ,
        \\{"seq":2,"type":"request","command":"setExceptionBreakpoints","arguments":{"filters":["uncaught"]}}
        ,
        \\{"seq":3,"type":"request","command":"configurationDone"}
        ,
        \\{"seq":4,"type":"request","command":"stackTrace","arguments":{"threadId":1}}
        ,
        \\{"seq":5,"type":"request","command":"continue","arguments":{"threadId":1}}
        ,
    };
    for (reqs) |r| try frame(a, &in, r);
    var reader: std.Io.Reader = .fixed(in.items);
    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    var server: tcl.dap.Server = .{ .it = &it, .gpa = a, .in = &reader, .out = &out.writer, .read = dapReadUncaught };
    try tcl.dap.serve(&server);
    const text = out.written();
    try has(text, "\"reason\":\"exception\",\"threadId\":1,\"allThreadsStopped\":true,\"description\":\"real\"");
    try has(text, "{\"id\":0,\"name\":\"f\",\"line\":3");
    try std.testing.expect(std.mem.indexOf(u8, text, "\"description\":\"boom\"") == null);
    try std.testing.expect(std.mem.indexOf(u8, text, "\"description\":\"trapped\"") == null);
    try has(text, "\"event\":\"exited\",\"body\":{\"exitCode\":1}");
}

const dap_thread_script =
    \\set t [thread::create -joinable {
    \\    proc inner {n} {
    \\        set k [expr {$n * 3}]
    \\        return $k
    \\    }
    \\    puts "k [inner 4]"
    \\}]
    \\thread::join $t
    \\puts done
;

fn dapReadThread(_: ?*anyopaque, _: []const u8, a: std.mem.Allocator) anyerror![]u8 {
    return a.dupe(u8, dap_thread_script);
}

/// A client of the DAP server in a test: the messages of the server.
const Client = struct {
    lock: tcl.thread.Lock = .{},
    ev: tcl.thread.Event = .{},
    buf: std.ArrayList(u8) = .empty,

    fn write(ctx: ?*anyopaque, body: []const u8) bool {
        const c: *Client = @ptrCast(@alignCast(ctx.?));
        c.lock.lock();
        defer c.lock.unlock();
        c.buf.appendSlice(std.testing.allocator, body) catch return false;
        c.buf.append(std.testing.allocator, '\n') catch return false;
        c.ev.signal();
        return true;
    }

    /// Waits at most 20 seconds for `part` after byte `from`, and gives
    /// the end of the match.
    fn waitFor(c: *Client, part: []const u8, from: usize) !usize {
        c.lock.lock();
        defer c.lock.unlock();
        var waited: u32 = 0;
        while (waited < 400) : (waited += 1) {
            if (std.mem.indexOfPos(u8, c.buf.items, from, part)) |at| return at + part.len;
            c.ev.wait(&c.lock, 50 * std.time.ns_per_ms);
        }
        std.debug.print("missing: {s}\nin:\n{s}\n", .{ part, c.buf.items });
        return error.TestExpectedEqual;
    }
};

fn send(s: *tcl.dap.Server, body: []const u8) !void {
    tcl.dap.deliver(s, try std.testing.allocator.dupe(u8, body));
}

/// Runs the script of threads under the DAP server, with `-isolation
/// level` on `thread::create` when `level` is not empty.
fn dapThreads(level: []const u8) !void {
    const a = std.testing.allocator;
    var it: tcl.Interp = undefined;
    try it.init(a);
    defer it.deinit();
    if (level.len > 0) {
        // The `ztcl` program of the child, from a host interpreter with files.
        var h: tcl.Interp = undefined;
        try h.init(a);
        defer h.deinit();
        try h.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
        try tcl.fsroot.setHost(&h);
        const v = try h.str(try h.eval("expr {[info exists ::env(ZTCL_RUNNER)] ? $::env(ZTCL_RUNNER) : [file normalize zig-out/bin/ztcl]}"));
        it.iso_runner = try it.alloc().dupe(u8, v);
        if (!std.mem.eql(u8, try h.str(try h.eval(try std.fmt.allocPrint(it.alloc(), "file exists {{{s}}}", .{v}))), "1")) return error.SkipZigTest;
        // A host with no sandbox for the level (no delegated cgroup, for
        // one) skips the test. The check runs in `h`, so the thread ids
        // of `it` stay as the test expects.
        h.iso_runner = v;
        try h.allow(@backingInt(tcl.interp.Capability.thread));
        const check = try std.fmt.allocPrint(it.alloc(), "catch {{thread::join [thread::create -joinable -isolation {s} {{set x 1}}]}}", .{level});
        if (!std.mem.eql(u8, try h.str(try h.eval(check)), "0")) return error.SkipZigTest;
    }
    try it.allow(@backingInt(tcl.interp.Capability.thread));
    const script = if (level.len == 0) dap_thread_script else try std.mem.replaceOwned(u8, it.alloc(), dap_thread_script, "-joinable", try std.fmt.allocPrint(it.alloc(), "-joinable -isolation {s}", .{level}));
    var c: Client = .{};
    defer c.buf.deinit(a);
    var server: tcl.dap.Server = .{ .it = &it, .gpa = a, .read = dapReadThread, .program = "/w/th.tcl", .text = script, .reader = true, .sink = .{ .ctx = &c, .write = Client.write } };
    const runner = try std.Thread.spawn(.{}, tcl.dap.serve, .{&server});
    defer runner.join();
    // A request before the server makes its main target reads that target
    // with no value: the test crashed at times in a call through it.
    while (!tcl.dap.started(&server)) std.Thread.yield() catch {};
    errdefer send(&server, "{\"seq\":99,\"type\":\"request\",\"command\":\"disconnect\"}") catch {};
    try send(&server, "{\"seq\":1,\"type\":\"request\",\"command\":\"initialize\"}");
    try send(&server, "{\"seq\":2,\"type\":\"request\",\"command\":\"setBreakpoints\",\"arguments\":{\"source\":{\"path\":\"/w/th.tcl\"},\"breakpoints\":[{\"line\":3}]}}");
    try send(&server, "{\"seq\":3,\"type\":\"request\",\"command\":\"configurationDone\"}");
    // The thread stops at line 3 of the file, in its own proc, while the
    // main thread waits in `thread::join`.
    var at = try c.waitFor("\"event\":\"thread\",\"body\":{\"reason\":\"started\",\"threadId\":2}", 0);
    at = try c.waitFor("\"reason\":\"breakpoint\",\"threadId\":2,\"allThreadsStopped\":false", at);
    try send(&server, "{\"seq\":4,\"type\":\"request\",\"command\":\"threads\"}");
    at = try c.waitFor("{\"id\":1,\"name\":\"main\"},{\"id\":2,\"name\":\"tid0x2\"}", at);
    try send(&server, "{\"seq\":5,\"type\":\"request\",\"command\":\"stackTrace\",\"arguments\":{\"threadId\":2}}");
    at = try c.waitFor("{\"id\":4096,\"name\":\"inner 4\",\"line\":3,\"column\":1,\"source\":{\"name\":\"th.tcl\"", at);
    try send(&server, "{\"seq\":6,\"type\":\"request\",\"command\":\"variables\",\"arguments\":{\"variablesReference\":8193}}");
    at = try c.waitFor("{\"name\":\"n\",\"value\":\"4\"", at);
    try send(&server, "{\"seq\":7,\"type\":\"request\",\"command\":\"continue\",\"arguments\":{\"threadId\":2}}");
    at = try c.waitFor("\"output\":\"k 12\\n\"", at);
    at = try c.waitFor("\"output\":\"done\\n\"", at);
    _ = try c.waitFor("\"event\":\"exited\",\"body\":{\"exitCode\":0}", at);
    try send(&server, "{\"seq\":8,\"type\":\"request\",\"command\":\"disconnect\"}");
}

test "the DAP server stops a thread of the level interp" {
    if (!options.mod_probe or comptime !tcl.thread.supported) return error.SkipZigTest;
    try dapThreads("");
}

test "the DAP server stops an isolated thread over DEBUG frames" {
    if (!options.mod_probe or comptime !tcl.isothread.supported) return error.SkipZigTest;
    try dapThreads("process");
}

test "ztcl::disasm machine lists the code of the JIT under each instruction" {
    if (!options.mod_disasm or !options.jit) return error.SkipZigTest;
    const a = std.testing.allocator;
    var it: tcl.Interp = undefined;
    try it.init(a);
    defer it.deinit();
    _ = try it.eval(
        \\package require ztcl::disasm
        \\proc twice {x} {
        \\    set y [expr {$x * 2}]
        \\    return $y
        \\}
        \\proc sum {n} {
        \\    set t 0
        \\    for {set i 0} {$i < $n} {incr i} {incr t $i}
        \\    return $t
        \\}
    );
    const x = try it.str(try it.eval("ztcl::disasm machine proc twice"));
    const arm = @import("builtin").cpu.arch == .aarch64;
    try has(x, if (arm) "twice: tier 1, aarch64, " else "twice: tier 1, x86_64, ");
    try has(x, "  # entry and exit\n");
    try has(x, "  # line 2: \"set y [expr {$x * 2}]\"\n     0 guard");
    try has(x, if (arm) "blr x16" else "call qword [r12+0x");
    const t = try it.str(try it.eval("ztcl::disasm machine proc sum"));
    try has(t, "sum: tier 2, the loop at ");
    try has(t, "  # out of line: ");
    for ([_][]const u8{ x, t }) |text| {
        try std.testing.expect(std.mem.indexOf(u8, text, ".byte") == null and std.mem.indexOf(u8, text, ".word") == null);
    }
}

test "ztcl::disasm lists the bytecode under the line of each command" {
    if (!options.mod_disasm) return error.SkipZigTest;
    const a = std.testing.allocator;
    var it: tcl.Interp = undefined;
    try it.init(a);
    defer it.deinit();
    _ = try it.eval(
        \\package require ztcl::disasm
        \\proc twice {x} {
        \\    set y [expr {$x * 2}]
        \\    return $y
        \\}
    );
    const text = try it.str(try it.eval("ztcl::disasm proc twice"));
    try has(text, "twice: ");
    try has(text, "  slot 0 x (parameter)\n  slot 1 y\n  # line 2: \"set y [expr {$x * 2}]\"\n     0 guard");
    try has(text, "  # line 3: \"return $y\"\n     4 guard");
    try has(text, "store_pop 1 0 0  # $y");
    const loop = try it.str(try it.eval("ztcl::disasm script {foreach i {1 2 3} {incr n $i}}"));
    try has(loop, "push 0 0 0  # \"1 2 3\"");
    try has(loop, "script: instructions 17, literals 1, slots 2, stack 4, jit ");
    const tcl_form = try it.str(try it.eval("::tcl::unsupported::disassemble proc twice"));
    try has(tcl_form, "  Proc 0x");
    try has(tcl_form, "      slot 0, scalar, arg, \"x\"");
    try has(tcl_form, "      3: pc 5-6, src 31-39        \"return $y\"");
    try has(tcl_form, "  Command 3: \"return $y\"\n    (4) guard");
    try std.testing.expectError(error.TclError, it.eval("ztcl::disasm proc puts"));
    try std.testing.expectEqualStrings("\"puts\" isn't a procedure", try it.str(it.result));
}

/// The port that the server of the accept test printed, for its client.
var accept_port = std.atomic.Value(u16).init(0);

fn outPort(ctx: ?*anyopaque, bytes: []const u8) void {
    outText(ctx, bytes);
    const n = std.fmt.parseInt(u16, std.mem.trim(u8, bytes, " \n"), 10) catch return;
    accept_port.store(n, .release);
}

/// A client in another thread, outside the interpreter: it connects to
/// the port of the server, sends a line, and reads the answer.
fn acceptClient() void {
    const sys = tcl.sys;
    var tries: usize = 0;
    while (accept_port.load(.acquire) == 0) : (tries += 1) {
        if (tries > 500) return;
        tcl.proc.sleepMs(10);
    }
    var addr: sys.Addr = .{ .port = accept_port.load(.acquire) };
    addr.bytes[0..4].* = .{ 127, 0, 0, 1 };
    const fd = switch (sys.connectTo(addr, null, true)) {
        .fd => |x| x,
        .err => return,
    };
    defer sys.close(fd);
    _ = sys.write(fd, "hello\n");
    var buf: [64]u8 = undefined;
    _ = sys.read(fd, &buf);
}

test "a replay gives the connections that a server accepted from another process (#2457)" {
    if (!options.mod_probe) return error.SkipZigTest;
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    const script =
        \\proc accept {ch addr port} { fileevent $ch readable [list answer $ch $addr] }
        \\proc answer {ch addr} { gets $ch line; puts $ch "got $line"; close $ch; set ::done "$addr $line" }
        \\set s [socket -server accept -myaddr 127.0.0.1 0]
        \\puts [lindex [fconfigure $s -sockname] 2]
        \\vwait ::done
        \\puts $::done
    ;
    var rec: tcl.tape.Tape = .{ .gpa = std.testing.allocator, .mode = .record };
    defer rec.deinit();
    var out1: std.ArrayList(u8) = .empty;
    defer out1.deinit(std.testing.allocator);
    accept_port.store(0, .release);
    const client = try std.Thread.spawn(.{}, acceptClient, .{});
    var r1 = try runSockets(&rec, script, &out1, outPort);
    defer r1.deinit();
    client.join();
    try std.testing.expect(r1.ok);
    try has(out1.items, "127.0.0.1 hello\n");
    var file: std.ArrayList(u8) = .empty;
    defer file.deinit(std.testing.allocator);
    try tcl.tape.write(&rec, std.testing.allocator, &file);
    // No client connects to the replay: the connection comes from the tape.
    var rep: tcl.tape.Tape = .{ .gpa = std.testing.allocator, .mode = .replay };
    defer rep.deinit();
    try tcl.tape.parse(&rep, file.items);
    var out2: std.ArrayList(u8) = .empty;
    defer out2.deinit(std.testing.allocator);
    var r2 = try runSockets(&rep, script, &out2, outText);
    defer r2.deinit();
    try std.testing.expect(r2.ok);
    try has(out2.items, "127.0.0.1 hello\n");
    try has(r2.tape_note, "replayed ");
}

/// Runs `script` with sockets, the event loop, and the tape `t`.
fn runSockets(t: *tcl.tape.Tape, script: []const u8, buf: *std.ArrayList(u8), out: *const fn (?*anyopaque, []const u8) void) !debug.Report {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.socket) | @backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.event));
    it.hosts.event = .{ .now = realNow, .sleep = realSleep };
    it.output = .{ .ctx = buf, .write = out };
    return debug.run(&it, script, .{ .tape = t });
}

fn realNow(_: ?*anyopaque) i64 {
    return tcl.proc.nowMs() * 1000;
}

fn realSleep(_: ?*anyopaque, micros: i64) void {
    tcl.proc.sleepMs(@intCast(@max(1, @divFloor(micros, 1000))));
}

test "ztcl::disasm lambda at the first call, with a brace in its body (#2562)" {
    if (!options.mod_disasm) return error.SkipZigTest;
    const a = std.testing.allocator;
    var it: tcl.Interp = undefined;
    try it.init(a);
    defer it.deinit();
    _ = try it.eval("package require ztcl::disasm");
    try has(try it.str(try it.eval("ztcl::disasm lambda {{x} {expr {$x + 1}}}")), "lambda");
    try has(try it.str(try it.eval("ztcl::disasm lambda {{x} {string length \"\\}\"}}")), "lambda");
    try std.testing.expect(it.findCommand("::ztcl::priv::disasm_lambda") == null);
}
