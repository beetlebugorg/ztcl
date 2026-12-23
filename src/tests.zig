//! Tests of the parser, the interpreter, `expr`, and the core commands.
//!
//! Each case is a script and the string form of its result. The results
//! are those of tclsh 8.6.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const testkit = @import("testkit.zig");
const tcl = @import("ztcl.zig");
const modules = @import("modules.zig");

test {
    _ = @import("json/tests.zig");
    _ = @import("cloud/sigv4.zig");
    _ = @import("cloud/xml.zig");
    _ = @import("cloud/xml_fuzz.zig");
    _ = @import("cloud/creds.zig");
    _ = @import("cloud/tarball.zig");
    if (@import("build_options").mod_wasmrt and @import("fsroot.zig").supported) _ = @import("wasmrt/tests.zig");
    _ = @import("text/tests.zig");
    _ = @import("uk/pi/pl011.zig");
    _ = @import("uk/a64/mmu.zig");
    _ = @import("uk/a64/timer.zig");
    _ = @import("uk/pi/fb.zig");
    _ = @import("uk/pi/net.zig");
    _ = @import("uk/pi/tcp.zig");
    _ = @import("uk/pi/netfd.zig");
    _ = @import("uk/pi/store.zig");
    _ = @import("uk/pi/files.zig");
    _ = @import("uk/pi/wifi.zig");
    _ = @import("uk/pi/escan.zig");
    _ = @import("uk/pool.zig");
    _ = @import("uk/heap.zig");
    _ = @import("uk/pi/watchdog.zig");
    _ = @import("uk/pi/pwm.zig");
    _ = @import("uk/bus.zig");
    _ = @import("uk/class.zig");
    _ = @import("qpu/enc.zig");
    _ = @import("qpu/gen.zig");
    _ = @import("qpu/sim.zig");
    _ = @import("uk/pi/v3d.zig");
    _ = @import("uk/pi/bootfile.zig");
    _ = @import("uk/pi/sdcard.zig");
    _ = @import("uk/pi/abboot.zig");
    _ = @import("uk/pi/usb.zig");
    _ = @import("uk/pi/wifiset.zig");
    _ = @import("uk/pi/cursor.zig");
    _ = @import("text/bidi.zig");
    _ = @import("crypto/tests.zig");
    _ = @import("tensor/tests.zig");
    _ = @import("tensor/value.zig");
    _ = @import("tensor/kernels.zig");
    _ = @import("speech/safetensors.zig");
    _ = @import("speech/tokenizer.zig");
    _ = @import("speech/features.zig");
    _ = @import("speech/kernels.zig");
    _ = @import("speech/speech.zig");
    _ = @import("speech/stream.zig");
    _ = @import("speech/capi.zig");
    _ = @import("speech/whisper.zig");
    _ = @import("speech/model_tests.zig");
    _ = @import("speech/cmd_tests.zig");
    if (@import("build_options").mod_typeset and !@import("builtin").cpu.arch.isWasm()) _ = @import("typeset/root.zig");
    if (@import("build_options").mod_sqlite and !@import("builtin").cpu.arch.isWasm()) _ = @import("sqlite/sqlite.zig");
}

const Case = struct { []const u8, []const u8 };

/// Runs each script in a new interpreter and compares the result. An
/// expected text that starts with "!" is an error message.
fn check(cases: []const Case) !void {
    for (cases) |c| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        it.compute_limit = 10_000_000;
        var got: []const u8 = undefined;
        if (it.eval(c[0])) |v| {
            got = try it.str(v);
        } else |e| {
            if (e != error.TclError) return e;
            got = try std.fmt.allocPrint(it.alloc(), "!{s}", .{try it.str(it.result)});
        }
        std.testing.expectEqualStrings(c[1], got) catch |e| {
            std.debug.print("script: {s}\n", .{c[0]});
            return e;
        };
    }
}

test "subst: a break, continue, or return in the index of a variable" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cases = [_][2][]const u8{
        .{ "subst {foo $var([return {x}]) bar}", "foo x bar" },
        .{ "subst {foo $var([break]) bar}", "foo " },
        .{ "subst {foo $var([continue]) bar}", "foo  bar" },
        .{ "proc p {} {subst {foo $var([return {x}]) bar}}; p", "foo x bar" },
    };
    for (cases) |c| try std.testing.expectEqualStrings(c[1], try it.str(try it.eval(c[0])));
}

test "an error message of text pieces equals the one of std.fmt" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const a = it.alloc();
    const z: [:0]const u8 = "zero";
    const arr = "array";
    var buf: [4]u8 = "mut!".*;
    const m: []u8 = &buf;
    // A join (only {s} places and text), and two forms that keep std.fmt.
    _ = it.failCode("A B", "x {s} {{y}} \"{s}\" }}{s}{{ {s}", .{ "one", z, arr, m }) catch {};
    try std.testing.expectEqualStrings(try std.fmt.allocPrint(a, "x {s} {{y}} \"{s}\" }}{s}{{ {s}", .{ "one", z, arr, m }), it.result.str);
    try std.testing.expectEqualStrings("A B", it.err.code.str);
    _ = it.fail("{s}", .{""}) catch {};
    try std.testing.expectEqualStrings("", it.result.str);
    try std.testing.expectEqualStrings("NONE", it.err.code.str);
    _ = it.fail("n {d} {s}", .{ 42, "t" }) catch {};
    try std.testing.expectEqualStrings("n 42 t", it.result.str);
    _ = it.fail("plain {{}}", .{}) catch {};
    try std.testing.expectEqualStrings("plain {}", it.result.str);
}

fn collect(ctx: ?*anyopaque, bytes: []const u8) void {
    const list: *std.ArrayList(u8) = @ptrCast(@alignCast(ctx.?));
    list.appendSlice(std.testing.allocator, bytes) catch {};
}

test "the hidden commands and the aliases of a safe interp of Tcl 8.6 and 9.1 (#2427)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const C = tcl.interp.Capability;
    try it.allow(@backingInt(C.interp) | @backingInt(C.file) | @backingInt(C.channels) | @backingInt(C.clock));
    const probe =
        \\set i [interp create -safe]
        \\set h [interp hidden $i]
        \\set r [list [lsort [interp aliases $i]]]
        \\foreach n {tcl:clock:add tcl:encoding:system tcl:file:home tcl:info:cmdtype tcl:unsupported:corotype} {
        \\    lappend r [expr {$n in $h}]
        \\}
        \\lappend r [catch {interp eval $i {info nameofexecutable}}] [interp eval $i {clock add 0 1 day}]
        \\interp delete $i
        \\set r
    ;
    // Tcl 8.6: three aliases, none of the names of Tcl 9.
    try std.testing.expectEqualStrings("{::tcl::mathfunc::max ::tcl::mathfunc::min clock} 0 0 0 0 0 0 86400", try it.str(try it.eval(probe)));
    it.tcl = .v9_1;
    try std.testing.expectEqualStrings("clock 1 1 1 1 1 1 86400", try it.str(try it.eval(probe)));
}

test "EISDIR has the text of the Tcl level (#2570)" {
    if (!tcl.proc.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    // The folder `d` of a temp folder of its own: the working folder of
    // the process can be one that another test made, even a mount.
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDir(std.testing.io, "d", .default_dir);
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const linux = tcl.sys.os;
    const rc = if (@import("builtin").os.tag == .macos)
        linux.openat(tmp.dir.handle, ".", .{ .DIRECTORY = true, .CLOEXEC = true }, 0)
    else
        linux.openat(tmp.dir.handle, ".", .{ .DIRECTORY = true, .PATH = true, .CLOEXEC = true }, 0);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(rc));
    it.fs.fd = @intCast(rc);
    try it.allow(@backingInt(tcl.interp.Capability.file) | @backingInt(tcl.interp.Capability.channels));
    // The end of a directory can be near 2^63, and `read` reserves no
    // buffer of that length: the limit makes such a buffer an error.
    it.mem_limit = 64 << 20;
    errdefer std.debug.print("the last result: {s}\n", .{it.str(it.result) catch "?"});
    const probe = "set f [open d r]; set r [list [catch {read $f} m o] [lindex [dict get $o -errorcode] 2] [regsub {.*: } $m {}]]; close $f; set r";
    try it.setTclVersion(.v8_6);
    try std.testing.expectEqualStrings("1 {illegal operation on a directory} {illegal operation on a directory}", try it.str(try it.eval(probe)));
    try it.setTclVersion(.v9_1);
    try std.testing.expectEqualStrings("1 {is a directory} {is a directory}", try it.str(try it.eval(probe)));
}

test "tcl::process of Tcl 9.1: list, status, purge, autopurge" {
    if (!tcl.proc.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.exec) | @backingInt(tcl.interp.Capability.channels));
    try it.setTclVersion(.v8_6);
    try std.testing.expectEqualStrings("0", try it.str(try it.eval("llength [info commands tcl::process]")));
    try it.setTclVersion(.v9_1);
    try std.testing.expectEqualStrings("1 {}", try it.str(try it.eval("list [tcl::process autopurge] [tcl::process list]")));
    try std.testing.expectEqualStrings("0 1 {}", try it.str(try it.eval("tcl::process autopurge 0; set pid [exec /bin/sh -c {exit 0} &]; set s [lindex [tcl::process status -wait $pid] 1]; set l [llength [tcl::process list]]; tcl::process purge; list $s $l [tcl::process list]")));
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("set pid [exec /bin/sh -c {exit 3} &]; string match {1 {child process exited abnormally} {CHILDSTATUS * 3}} [lindex [tcl::process status -wait $pid] 1]")));
    try std.testing.expectEqualStrings("{wrong # args: should be \"tcl::process subcommand ?arg ...?\"}", try it.str(try it.eval("list [catch {tcl::process} m; set m]")));
    try std.testing.expectEqualStrings("1 1 1", try it.str(try it.eval("list [catch {tcl::process purge 99999999999}] [catch {tcl::process status {1 99999999999999999999}}] [catch {tcl::process status -1}]")));
}

test "exec -ignorestderr: the error output of the program goes where puts stderr writes" {
    if (!tcl.proc.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(std.testing.allocator);
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.output = .{ .ctx = &out, .write = collect };
    try it.allow(@backingInt(tcl.interp.Capability.exec) | @backingInt(tcl.interp.Capability.channels));
    try std.testing.expectEqualStrings("0 out", try it.str(try it.eval("list [catch {exec -ignorestderr /bin/sh -c {echo oops >&2; echo out}} m] $m")));
    try std.testing.expectEqualStrings("oops\n", out.items);
}

test "puts writes to the output of the embedder" {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(std.testing.allocator);
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.output = .{ .ctx = &out, .write = collect };
    _ = try it.eval("puts hello; puts -nonewline a; puts stdout b");
    try std.testing.expectEqualStrings("hello\nab\n", out.items);
}

test "no command reaches the outside world" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    for ([_][]const u8{ "open", "socket", "exec", "file", "source", "exit", "cd", "glob", "load", "after" }) |name| {
        try std.testing.expect(!it.commands.contains(name));
    }
    // `clock` is on by default (ztcl#2556), and `deny` turns it off.
    try std.testing.expect(it.commands.contains("clock"));
    try it.deny(@backingInt(tcl.interp.Capability.clock));
    try std.testing.expect(!it.commands.contains("clock") and !it.commands.contains("time"));
}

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
        return m.child.rawResize(mem, a, n, ra);
    }
    fn remap(ctx: *anyopaque, mem: []u8, a: std.mem.Alignment, n: usize, ra: usize) ?[*]u8 {
        const m: *MoveAlloc = @ptrCast(@alignCast(ctx));
        if (n > mem.len and !m.in_place) return null;
        return m.child.rawRemap(mem, a, n, ra);
    }
    fn free(ctx: *anyopaque, mem: []u8, a: std.mem.Alignment, ra: usize) void {
        const m: *MoveAlloc = @ptrCast(@alignCast(ctx));
        m.child.rawFree(mem, a, ra);
    }
};

/// The compute units, the memory count, and the peak of one run at the
/// memory limit `limit`, with the collector off.
fn moveRun(in_place: bool, limit: usize) ![3]usize {
    // On Linux, `page_allocator` grows a block with `mremap`.
    var m: MoveAlloc = .{ .child = std.heap.page_allocator, .in_place = in_place };
    var it: tcl.Interp = undefined;
    try it.init(m.allocator());
    defer it.deinit();
    it.gc.on = false;
    it.mem_limit = limit;
    it.compute_limit = 1_000_000;
    _ = it.eval("set n 1000; while 1 {set l [split [string repeat \"ab\\n\" $n] \\n]; incr n 1000}") catch {};
    return .{ 1_000_000 - @as(usize, @intCast(it.compute_limit)), it.memUsed(), it.counter.mem_peak };
}

test "the memory limit stops a script at the same point when the allocator grows a block in place or copies it" {
    // The JIT regions change the free addresses of the child allocator,
    // and so the growths that it does in place.
    var limit: usize = 200_000;
    while (limit < 1_000_000) : (limit += 997) {
        const a = try moveRun(true, limit);
        const b = try moveRun(false, limit);
        try std.testing.expectEqual(a, b);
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

fn evalStr(it: *tcl.Interp, script: []const u8) ![]const u8 {
    return it.str(try it.eval(script));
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

fn callCompact(it: *tcl.Interp, _: []const tcl.Value, _: ?*tcl.interp.Cmd) tcl.Error!tcl.Value {
    it.compact(&.{}, .{}) catch |e| switch (e) {
        error.InterpBusy => return .{ .str = "busy" },
        error.OutOfMemory => return error.OutOfMemory,
    };
    return .{ .str = "done" };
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

test "register takes a name from the global namespace, with or without the leading ::" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.register("::app::api::cb1", callCompact);
    try it.register("app::api::cb2", callCompact);
    try std.testing.expectEqualStrings("::app::api::cb1 ::app::api::cb2", try evalStr(&it, "lsort [info commands app::api::*]"));
    try std.testing.expect(it.findCommand("::app::api::cb1") != null);
    try std.testing.expect(it.findCommand("app::api::cb2") != null);
    try std.testing.expectEqualStrings("busy", try evalStr(&it, "proc p {} {::app::api::cb1}; p"));
    try std.testing.expectEqualStrings("busy", try evalStr(&it, "proc q {} {app::api::cb2}; q"));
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

test "the optional commands are absent by default" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // A build with modules has the small `package` by default.
    try std.testing.expect((it.findCommand("package") == null) == (modules.table.len == 0));
    for ([_][]const u8{ "tui::frame", "ztcl::sysinfo", "ztcl::sysinfo::sample", "ztcl::sysinfo::signal", "ztcl::sysinfo::nice", "interp", "file", "open", "socket", "exec", "pid", "auto_execok", "chan", "encoding", "source", "load", "cd", "pwd", "glob", "after", "vwait", "update", "fileevent", "fblocked", "tcl::Bgerror", "ztcl::open", "ztcl::notify", "ztcl::device", "ztcl::location", "ztcl::motion", "ztcl::audio", "ztcl::mac::keychain", "ztcl::mac::defaults", "ztcl::win::registry", "ztcl::win::credential", "ztcl::win::folder", "ztcl::crypto::random" }) |name| {
        try std.testing.expect(it.findCommand(name) == null);
    }
    try std.testing.expectEqualStrings("1 {invalid command name \"pid\"}", try it.str(try it.eval("list [catch {pid} m] $m")));
}

test "each capability but clock is off by default, and allow turns on its own bit" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const clock: u64 = @backingInt(tcl.interp.Capability.clock);
    try std.testing.expectEqual(clock, it.capabilities);
    try std.testing.expectEqual(@as(u64, 0), it.hidden_caps);
    inline for (@typeInfo(tcl.interp.Capability).@"enum".field_values) |v| {
        var one: tcl.Interp = undefined;
        try one.init(std.testing.allocator);
        defer one.deinit();
        try one.allow(v);
        // `exec` includes `env` (ztcl#1179).
        const env: u64 = if (v == @backingInt(tcl.interp.Capability.exec)) @backingInt(tcl.interp.Capability.env) else 0;
        try std.testing.expectEqual(v | env | clock, one.capabilities);
    }
}

test "ztcl::vt keeps a terminal state with no capability" {
    if (modules.find("ztcl::vt") == null) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.deny(@backingInt(tcl.interp.Capability.clock));
    try std.testing.expectEqual(@as(u64, 0), it.capabilities);
    try std.testing.expectEqualStrings("vt0 {[2;7R} {hello {red 中}} {6 1} 2", try it.str(try it.eval(
        \\package require ztcl::vt
        \\set t [ztcl::vt new -size {10 3}]
        \\ztcl::vt dirty $t
        \\set r [ztcl::vt feed $t "hello\r\n\x1b\[1;31mred\x1b\[0m \u4e2d\x1b\[6n"]
        \\list $t [string range $r 1 end] [ztcl::vt rows $t 0 1] [ztcl::vt cursor $t] [llength [ztcl::vt dirty $t]]
    )));
    try std.testing.expectEqualStrings("{r 1 1 {} bold} {中 2 {} {} {}} {{} 0 {} {} {}}", try it.str(try it.eval(
        \\set row [lindex [ztcl::vt cells $t 1] 0]
        \\list [lindex $row 0] {*}[lrange $row 4 5]
    )));
    try std.testing.expectEqualStrings("1 {4 2} 1", try it.str(try it.eval(
        \\ztcl::vt feed $t "a\r\nb\r\nc\r\n"
        \\ztcl::vt resize $t 4 2
        \\list [expr {[ztcl::vt scrollback $t] > 0}] [ztcl::vt size $t] [dict get [ztcl::vt modes $t] cursor_visible]
    )));
    // The interpreter frees a terminal that the script did not delete.
    _ = try it.eval("ztcl::vt new");
    try std.testing.expectEqualStrings("can not find terminal \"vt0\"", try it.str(try it.eval("ztcl::vt delete vt0; catch {ztcl::vt size vt0} m; set m")));
}

test "ztcl::vt checks the subcommand and the count before the handle (#713)" {
    if (modules.find("ztcl::vt") == null) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("package require ztcl::vt");
    const cases = [_][2][]const u8{
        .{ "ztcl::vt g vt0", "{unknown subcommand \"g\": must be new, feed, resize, size, cursor, modes, rows, cells, dirty, scrollback, title, bells, or delete} {TCL LOOKUP SUBCOMMAND g}" },
        .{ "ztcl::vt bogus", "{unknown subcommand \"bogus\": must be new, feed, resize, size, cursor, modes, rows, cells, dirty, scrollback, title, bells, or delete} {TCL LOOKUP SUBCOMMAND bogus}" },
        .{ "ztcl::vt size vt99 x", "{wrong # args: should be \"ztcl::vt size handle\"} {TCL WRONGARGS}" },
        .{ "ztcl::vt size", "{wrong # args: should be \"ztcl::vt size handle\"} {TCL WRONGARGS}" },
        .{ "ztcl::vt resize vt99 10", "{wrong # args: should be \"ztcl::vt resize handle cols rows\"} {TCL WRONGARGS}" },
        .{ "ztcl::vt rows vt99 0 1 2", "{wrong # args: should be \"ztcl::vt rows|cells handle ?first? ?last?\"} {TCL WRONGARGS}" },
        .{ "ztcl::vt rows vt99 0 1", "{can not find terminal \"vt99\"} {ZTCL VT HANDLE}" },
    };
    for (cases) |c| {
        const script = try std.fmt.allocPrint(it.alloc(), "catch {{{s}}} m o; list $m [dict get $o -errorcode]", .{c[0]});
        try std.testing.expectEqualStrings(c[1], try it.str(try it.eval(script)));
    }
}

test "a built-in module installs once and runs with the limits" {
    if (modules.find("ztcl::hello") == null) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try std.testing.expectEqualStrings("1.0 0.9 1 {hello, a}", try it.str(try it.eval(
        \\list [package require ztcl::hello] [package require hello] $::ztcl::hello::installs [hello a]
    )));
    // The full command sees the modules too.
    try it.allow(@backingInt(tcl.interp.Capability.package));
    try std.testing.expectEqualStrings("1.0 1", try it.str(try it.eval("list [package require ztcl::hello] $::ztcl::hello::installs")));
    // `package forget` hides a built-in name, as it does a script package.
    try std.testing.expectEqualStrings("0 1 1", try it.str(try it.eval("package forget ztcl::hello; list [expr {\"ztcl::hello\" in [package names]}] [expr {\"hello\" in [package names]}] [catch {package require ztcl::hello}]")));

    // The script of a module stops at the compute limit.
    var it2: tcl.Interp = undefined;
    try it2.init(std.testing.allocator);
    defer it2.deinit();
    it2.compute_limit = 3;
    try std.testing.expectError(error.TclError, it2.eval("package require ztcl::hello"));
    try std.testing.expect(it2.findCommand("ztcl::hello") == null);
}

test "a module that needs a capability gives an error" {
    if (modules.find("ztcl::hellonet") == null) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try std.testing.expectEqualStrings("1 {module \"ztcl::hellonet\" needs the capability socket} {ZT PACKAGE CAPABILITY socket}", try it.str(try it.eval(
        \\list [catch {package require ztcl::hellonet} m o] $m [dict get $o -errorcode]
    )));
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    try std.testing.expectEqualStrings("{} 1.0", try it.str(try it.eval(
        \\package require ztcl::hello; interp create c; list [c eval {info commands ztcl::hello}] [c eval {package require ztcl::hello}]
    )));
}

test "ztcl::tls needs socket and channels" {
    if (modules.find("ztcl::tls") == null) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try std.testing.expectEqualStrings("1 {ZT PACKAGE CAPABILITY channels}", try it.str(try it.eval(
        \\list [catch {package require ztcl::tls} m o] [dict get $o -errorcode]
    )));
    try it.allow(@backingInt(tcl.interp.Capability.socket) | @backingInt(tcl.interp.Capability.channels));
    try std.testing.expectEqualStrings("0.1", try it.str(try it.eval("package require ztcl::tls")));
    // The default network policy allows loopback only.
    try std.testing.expectEqualStrings("1 {ZTCL NET DENIED}", try it.str(try it.eval(
        \\list [catch {ztcl::tls socket 192.0.2.1 443} m o] [dict get $o -errorcode]
    )));
    try std.testing.expectEqualStrings("1 {bad option \"-x\": must be -alpn, -cadata, -servername, -timeout, or -verify}", try it.str(try it.eval(
        \\list [catch {ztcl::tls socket -x 1 127.0.0.1 443} m] $m
    )));
    try std.testing.expectEqualStrings("1 {-cadata has no certificate}", try it.str(try it.eval(
        \\list [catch {ztcl::tls socket -cadata junk 127.0.0.1 443} m] $m
    )));
}

/// A TCP server on loopback that reads the ClientHello, answers with
/// bytes that are not TLS, and closes.
const NotTls = struct {
    server: std.Io.net.Server,

    fn run(n: *NotTls) void {
        const io = std.testing.io;
        const s = n.server.accept(io) catch return;
        defer s.close(io);
        var buf: [512]u8 = undefined;
        var r = s.reader(io, &buf);
        _ = r.interface.peek(5) catch return;
        var wb: [64]u8 = undefined;
        var w = s.writer(io, &wb);
        w.interface.writeAll("HTTP/1.0 400 Bad Request\r\n\r\n") catch return;
        w.interface.flush() catch return;
    }
};

test "ztcl::tls socket closes the channel after a failed handshake" {
    if (modules.find("ztcl::tls") == null) return error.SkipZigTest;
    const io = std.testing.io;
    const addr = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    var n: NotTls = .{ .server = try addr.listen(io, .{}) };
    defer n.server.deinit(io);
    const th = try std.Thread.spawn(.{}, NotTls.run, .{&n});
    defer th.join();
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.socket) | @backingInt(tcl.interp.Capability.channels));
    const script = try std.fmt.allocPrint(std.testing.allocator,
        \\package require ztcl::tls
        \\list [catch {{ztcl::tls socket -verify 0 127.0.0.1 {d}}} m o] [dict get $o -errorcode] $m [llength [lsearch -all [chan names] sock*]]
    , .{n.server.socket.address.getPort()});
    defer std.testing.allocator.free(script);
    // The first byte of the HTTP reply is no content type of TLS (#735).
    try std.testing.expectEqualStrings("1 {ZTCL TLS ERROR unexpected_message} {TLS error: UnexpectedMessage (alert unexpected_message)} 0", try it.str(try it.eval(script)));
}

test "the package tcl::idna" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try it.allow(@backingInt(tcl.interp.Capability.package));
    try std.testing.expectEqualStrings(
        "1.0.1 abc-k50ab xn--bcher-kva.example bücher.example {PUNYCODE BAD_INPUT CHAR}",
        try it.str(try it.eval(
            \\package require tcl::idna 1.0
            \\list [::tcl::idna version] [::tcl::idna puny encode a\u20acb\u20acc] \
            \\    [::tcl::idna encode b\u00fccher.example] [::tcl::idna decode xn--bcher-kva.example] \
            \\    [expr {[catch {::tcl::idna puny decode !} m opts] ? [dict get $opts -errorcode] : 0}]
        )),
    );
}

test "the http package of the Tcl library" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    // The library packages need the full `package` command.
    try std.testing.expectEqual(error.TclError, it.eval("package require http"));
    try it.allow(@backingInt(tcl.interp.Capability.package) | @backingInt(tcl.interp.Capability.socket) |
        @backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.event));
    testkit.clock = 0;
    testkit.fakeEvents(&it);
    try std.testing.expectEqualStrings("2.10.2 {1.0 2.10.2}", try it.str(try it.eval(
        \\list [package require http] [lsort [package versions http]]
    )));
    try std.testing.expectEqualStrings("a=1&b=x%20y%26z 1 {Unsupported URL: http:junk} 1 {Invalid port number: 99999}", try it.str(try it.eval(
        \\list [http::formatQuery a 1 b "x y&z"] [catch {http::geturl http:junk} m] $m [catch {http::geturl http://h:99999/} m] $m
    )));
    // A request to a server of the same interpreter, on loopback.
    try std.testing.expectEqualStrings("200 {GET /a?b=1} 5 text/plain", try it.str(try it.eval(
        \\proc accept {s a p} {
        \\    fconfigure $s -translation crlf -blocking 0
        \\    fileevent $s readable [list serve $s]
        \\}
        \\proc serve {s} {
        \\    if {[gets $s line] <= 0} return
        \\    set ::got [lrange $line 0 1]
        \\    while {[gets $s l] > 0} {}
        \\    puts $s "HTTP/1.1 200 OK\nContent-Type: text/plain\nContent-Length: 5\nConnection: close\n"
        \\    fconfigure $s -translation binary
        \\    puts -nonewline $s hello
        \\    close $s
        \\}
        \\set srv [socket -server accept -myaddr 127.0.0.1 0]
        \\set port [lindex [fconfigure $srv -sockname] 2]
        \\set t [http::geturl http://127.0.0.1:$port/a?b=1]
        \\close $srv
        \\list [http::ncode $t] $::got [http::size $t] [dict get [http::meta $t] content-type]
    )));
    // Tcl 8.6 mode has http 2.9.8 and no tcl::idna.
    var it8: tcl.Interp = undefined;
    try it8.init(std.testing.allocator);
    defer it8.deinit();
    try it8.allow(@backingInt(tcl.interp.Capability.package));
    try std.testing.expectEqualStrings("2.9.8 1", try it8.str(try it8.eval(
        \\list [package require http] [catch {package require tcl::idna}]
    )));
    // Version 1.0 has the global commands.
    var it1: tcl.Interp = undefined;
    try it1.init(std.testing.allocator);
    defer it1.deinit();
    try it1.allow(@backingInt(tcl.interp.Capability.package));
    try std.testing.expectEqualStrings("1.0 a+b=%7e", try it1.str(try it1.eval(
        \\list [package require http 1.0] [http_formatQuery "a b" ~]
    )));
}

test "interp limit commands: the stop, the callback, and no escape" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    it.hosts.clock = null;
    const cases = [_][2][]const u8{
        .{ "interp limit", "!wrong # args: should be \"interp limit path limitType ?-option value ...?\"" },
        .{ "interp limit {} foo", "!bad limit type \"foo\": must be commands or time" },
        .{ "interp limit {} commands -value 10", "!limits on current interpreter inaccessible" },
        .{ "interp create c; interp limit c commands", "-command {} -granularity 1 -value {}" },
        .{ "interp limit c time", "-command {} -granularity 10 -milliseconds {} -seconds {}" },
        .{ "c limit commands -foo", "!bad option \"-foo\": must be -command, -granularity, or -value" },
        .{ "c limit commands -value -1", "!command limit value must be at least 0" },
        .{ "c limit commands -granularity 0", "!granularity must be at least 1" },
        // No clock: a time limit cannot be set.
        .{ "c limit time -seconds 1", "!the embedder gave no clock" },
        // The stop is at the value, in the interpreter and in the JIT.
        .{ "c limit commands -value 1000; list [catch {c eval {while 1 {}}} m o] $m [dict get $o -errorcode]", "1 {command count limit exceeded} {TCL LIMIT COMMANDS}" },
        .{ "c limit commands -value {}; c eval {info cmdcount}", "1001" },
        // `catch` in the child does not stop it, and later commands fail.
        .{ "c limit commands -value 2000; list [catch {c eval {catch {while 1 {}}; set x no}} m] $m [catch {c eval {set y 1}}]", "1 {command count limit exceeded} 1" },
        // A grandchild counts in the child.
        .{ "c limit commands -value {}; interp create {c g}; c limit commands -value 5000; catch {c eval {g eval {while 1 {}}}} m; set m", "command count limit exceeded" },
        // The callback runs in the parent and raises the limit.
        .{ "c limit commands -value {}; set n 0; c limit commands -value 6000 -command {incr n; c limit commands -value [expr {[c limit commands -value] + 300}]}; c eval {set k 0; while {$k < 1000} {incr k}}; list $n [c eval {set k}]", "4 1000" },
        // Units of an alias into the parent do not count in the child.
        .{ "c limit commands -value {} -command {}; proc spin {} {for {set i 0} {$i < 5000} {incr i} {}}; interp alias c spin {} spin; set a [c eval {info cmdcount}]; c eval spin; expr {[c eval {info cmdcount}] - $a < 10}", "1" },
        .{ "interp delete c; interp create d; d limit commands -value 10 -command {interp delete d}; catch {d eval {while 1 {}}} m; list $m [interp exists d]", "{command count limit exceeded} 0" },
    };
    for (cases) |c| try expectCase(&it, c[0], c[1]);
}

var limit_clock_us: i64 = 0;
fn limitClock(_: ?*anyopaque) i64 {
    limit_clock_us += 10_000;
    return limit_clock_us;
}

test "interp limit time with the clock of the embedder" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    limit_clock_us = 0;
    it.hosts.clock = .{ .now = limitClock };
    const cases = [_][2][]const u8{
        .{ "interp create c; c limit time -seconds 1 -milliseconds 1500; list [c limit time -seconds] [c limit time -milliseconds]", "2 500" },
        .{ "list [catch {c eval {while 1 {}}} m o] $m [dict get $o -errorcode]", "1 {time limit exceeded} {TCL LIMIT TIME}" },
        .{ "c limit time -seconds {}; c eval {set a 1}", "1" },
    };
    for (cases) |c| try expectCase(&it, c[0], c[1]);
}

/// Runs `script` in `it` and compares the result, or "!" and the message.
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

test "interp cancel and the uncatchable unwind" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    try std.testing.expectEqualStrings("1 {eval canceled} {TCL CANCEL ICANCEL {eval canceled}}", try it.str(try it.eval("list [catch {interp cancel; while 1 {}} m o] $m [dict get $o -errorcode]")));
    try std.testing.expectEqualStrings("0 {eval canceled}", try it.str(try it.eval("interp create c; list [catch {c eval {catch {interp cancel; while 1 {}} m; set m}} r] $r")));
    try std.testing.expectEqualStrings("1 {eval unwound} ok", try it.str(try it.eval("list [catch {c eval {interp cancel -unwind; catch {while 1 {}}; set y not}} r] $r [c eval {set z ok}]")));
    try std.testing.expectEqualStrings("1 {could not find interpreter \"nosuch\"}", try it.str(try it.eval("list [catch {interp cancel nosuch} r] $r")));
    // A cancel of an idle child stops its next eval only (#980).
    try std.testing.expectEqualStrings("1 {eval canceled} 2", try it.str(try it.eval("interp create idle; interp cancel idle; list [catch {idle eval {set k 1}} r] $r [idle eval {set k 2}]")));
    // An embedder call from another thread, as `cancelEval` allows. A
    // cancel that comes before the script starts stops it at its first
    // check point, so the test does not catch the error in the script.
    const S = struct {
        fn run(x: *tcl.Interp) void {
            x.cancelEval(false, "from a thread") catch {};
        }
    };
    const th = try std.Thread.spawn(.{}, S.run, .{&it});
    const r = it.eval("while 1 {}");
    th.join();
    try std.testing.expectError(error.TclError, r);
    try std.testing.expectEqualStrings("from a thread", try it.str(it.result));
    // A cancel while the loop runs, after the JIT has compiled it: a
    // loop of tier 2 with no call must read the zero `mem_limit`.
    const L = struct {
        fn run(x: *tcl.Interp) void {
            const t0 = tcl.thread.nowNs();
            while (tcl.thread.nowNs() - t0 < 300 * std.time.ns_per_ms) std.Thread.yield() catch {};
            x.cancelEval(false, "late") catch {};
        }
    };
    const th2 = try std.Thread.spawn(.{}, L.run, .{&it});
    const r2 = it.eval("set i 0; while 1 {incr i}");
    th2.join();
    try std.testing.expectError(error.TclError, r2);
    try std.testing.expectEqualStrings("late", try it.str(it.result));
    // A message longer than `cancel_max` stops at the end of the buffer.
    const long: [tcl.Interp.cancel_max + 10]u8 = @splat('x');
    try it.cancelEval(false, &long);
    try std.testing.expectError(error.TclError, it.eval("while 1 {}"));
    try std.testing.expectEqual(@as(usize, tcl.Interp.cancel_max), (try it.str(it.result)).len);
}

test "a child has no more capabilities than its parent" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.deny(@backingInt(tcl.interp.Capability.clock));
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    // The child has no full `package`: `ifneeded` needs the capability.
    try std.testing.expectEqualStrings("1 0", try it.str(try it.eval("interp create c; list [c eval {catch {package ifneeded a 1 {}}}] [interp issafe c]")));
    try std.testing.expectEqualStrings("interp", try it.str(try it.eval("c eval {info commands interp}")));
    // A safe child has `interp` visible, as in Tcl, and hidden with -strict.
    try std.testing.expectEqualStrings("interp", try it.str(try it.eval("interp create -safe s; s eval {info commands interp}")));
    try std.testing.expectEqualStrings("{} interp", try it.str(try it.eval("interp create -safe -strict t; list [t eval {info commands interp}] [interp hidden t]")));
    try std.testing.expectEqualStrings("7", try it.str(try it.eval("interp alias c dbl {} expr 3+; c eval {dbl 4}")));
    _ = try it.eval("interp delete c");
}

test "an alias to a command with a delete trace leaves no stale lookup" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    const script = "proc foo {} {return foo}; proc bar {} {return bar}; trace add command foo delete {apply {args {}}}; " ++
        "trace add execution bar enter {apply {args {lappend ::seen [lindex $args 0]}}}; interp alias {} a {} foo; " ++
        "set ::seen {}; list [a] [bar] $::seen";
    try std.testing.expectEqualStrings("foo bar bar", try it.str(try it.eval(script)));
}

test "an alias to a command with an execution trace runs the trace" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    const script = "proc foo {} {return foo}; set ::seen {}; trace add execution foo enter {apply {args {lappend ::seen [lindex $args 0]}}}; " ++
        "interp alias {} a {} foo; list [a] $::seen";
    try std.testing.expectEqualStrings("foo foo", try it.str(try it.eval(script)));
}

/// The environment of the host of the tests of `env` and `exec`: a
/// variable of the test, and the folder of the system programs.
const env_1179 = if (@import("builtin").os.tag == .windows)
    [_][:0]const u8{ "ZTCL_T1179=one", "PATH=C:\\Windows\\System32", "SystemRoot=C:\\Windows" }
else
    [_][:0]const u8{ "ZTCL_T1179=one", "PATH=/usr/bin:/bin" };

test "env gives the array env and starts no program" {
    if (!@hasField(@FieldType(@FieldType(tcl.Interp, "hosts"), "exec"), "env")) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.hosts.env = &env_1179;
    const cap = tcl.interp.Capability;
    // No capability: no array.
    try std.testing.expectEqualStrings("0", try it.str(try it.eval("array size env")));
    try it.allow(@backingInt(cap.env));
    try std.testing.expectEqualStrings("one", try it.str(try it.eval("set env(ZTCL_T1179)")));
    try std.testing.expectEqualStrings("", try it.str(try it.eval("info commands exec")));
    try std.testing.expectEqual(@as(u64, 0), it.capabilities & @backingInt(cap.exec));
    try std.testing.expectEqual(@as(usize, 0), it.hosts.exec.env.len);
}

test "a child with env shares the array env of its parent, as in Tcl" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.hosts.env = &env_1179;
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.env) | @backingInt(cap.interp));
    const cases = [_][2][]const u8{
        // The child starts with the elements of the parent.
        .{ "set env(A) 1; interp create c; c eval {set env(A)}", "1" },
        .{ "c eval {set env(ZTCL_T1179)}", "one" },
        // A write and an unset in one reach the other (env-1.1, 1.3, 5.3).
        .{ "set env(B) 2; c eval {set env(B)}", "2" },
        .{ "c eval {set env(C) 3}; set env(C)", "3" },
        .{ "unset env(A); c eval {info exists env(A)}", "0" },
        .{ "c eval {array unset env C}; info exists env(C)", "0" },
        // `unset env` removes the child from the family (env-5.2).
        .{ "c eval {unset env; set env(D) 4}; info exists env(D)", "0" },
        .{ "set env(E) 5; c eval {info exists env(E)}", "0" },
        // The parent goes on after the child goes.
        .{ "interp create d; interp delete c; set env(F) 6; d eval {set env(F)}", "6" },
        .{ "interp delete d; set env(G) 7", "7" },
    };
    for (cases) |c| try std.testing.expectEqualStrings(c[1], try it.str(try it.eval(c[0])));
}

test "exec includes env, and each program gets the array env as it is" {
    if (!@hasField(@FieldType(@FieldType(tcl.Interp, "hosts"), "exec"), "env")) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.hosts.env = &env_1179;
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.exec));
    try std.testing.expect(it.capabilities & @backingInt(cap.env) != 0);
    try std.testing.expectEqualStrings("one", try it.str(try it.eval("set env(ZTCL_T1179)")));
    try std.testing.expect(it.exec_env_array);
    // The next program gets the array as it is, as in tclsh (ztcl#1205):
    // a changed element, a new one, and an unset one.
    const windows = @import("builtin").os.tag == .windows;
    _ = try it.eval("set env(ZTCL_T1179) two; set env(ZTCL_T1205) new");
    if (tcl.proc.supported or windows) {
        const script = if (windows) "exec cmd.exe /c echo %ZTCL_T1179% %ZTCL_T1205%" else "exec sh -c {printf '%s %s' \"$ZTCL_T1179\" \"${ZTCL_T1205-unset}\"}";
        try std.testing.expectEqualStrings("two new", try it.str(try it.eval(script)));
        _ = try it.eval("unset env(ZTCL_T1205)");
        try std.testing.expectEqualStrings(if (windows) "two %ZTCL_T1205%" else "two unset", try it.str(try it.eval(script)));
        // auto_execok searches the PATH of the array, as exec does.
        const prog = if (windows) "cmd" else "sh";
        try std.testing.expectEqualStrings("1", try it.str(try it.eval("llength [auto_execok " ++ prog ++ "]")));
        _ = try it.eval("set path $env(PATH); set env(PATH) " ++ (if (windows) "C:/ztcl-no-such-folder" else "/ztcl-no-such-folder"));
        try std.testing.expectEqualStrings("", try it.str(try it.eval("auto_execok " ++ prog)));
        _ = try it.eval("set env(PATH) $path");
        try std.testing.expectEqualStrings("1", try it.str(try it.eval("llength [auto_execok " ++ prog ++ "]")));
    }
    // The environment of the host stays the same.
    try std.testing.expectEqualStrings("ZTCL_T1179=one", it.hosts.env[0]);
    try std.testing.expectEqual(env_1179[0].ptr, it.hosts.exec.env[0].ptr);

    // An environment of the embedder for the programs (`--exec-env`)
    // stays.
    var it2: tcl.Interp = undefined;
    try it2.init(std.testing.allocator);
    defer it2.deinit();
    it2.hosts.env = &env_1179;
    const own = [_][:0]const u8{"ZTCL_T1179=own"};
    it2.hosts.exec = .{ .env = &own };
    try it2.allow(@backingInt(cap.exec));
    try std.testing.expectEqual(@as(usize, 1), it2.hosts.exec.env.len);
    try std.testing.expect(!it2.exec_env_array);
    try std.testing.expectEqualStrings("one", try it2.str(try it2.eval("set env(ZTCL_T1179)")));
    // The array does not reach a program of an environment of the embedder.
    _ = try it2.eval("set env(ZTCL_T1179) two");
    try std.testing.expectEqual(@as(usize, 1), (try it2.programEnv(std.testing.allocator)).len);
    try std.testing.expectEqualStrings("ZTCL_T1179=own", (try it2.programEnv(std.testing.allocator))[0]);
    // So does an environment that the embedder sets after the capability.
    it.hosts.exec.env = &own;
    try std.testing.expectEqualStrings("ZTCL_T1179=own", (try it.programEnv(std.testing.allocator))[0]);
}

test "an empty environment of the embedder stays empty, also in a child" {
    if (!@hasField(@FieldType(@FieldType(tcl.Interp, "hosts"), "exec"), "env")) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.hosts.env = &env_1179;
    it.hosts.exec = .{ .env_given = true };
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.exec) | @backingInt(cap.interp));
    try std.testing.expectEqualStrings("one", try it.str(try it.eval("set env(ZTCL_T1179)")));
    try std.testing.expectEqual(@as(usize, 0), (try it.programEnv(std.testing.allocator)).len);
    if (tcl.proc.supported) {
        // Windows has no /bin/sh: cmd.exe keeps %NAME% of a name that is
        // not set.
        const windows = @import("builtin").os.tag == .windows;
        const script = if (windows)
            "set s {exec cmd.exe /c {echo %ZTCL_T1179%}}; interp create c; list [eval $s] [c eval $s]"
        else
            "set s {exec /bin/sh -c {echo ${ZTCL_T1179-unset}}}; interp create c; list [eval $s] [c eval $s]";
        try std.testing.expectEqualStrings(if (windows) "%ZTCL_T1179% %ZTCL_T1179%" else "unset unset", try it.str(try it.eval(script)));
    }
}

test "programEnv gives the elements of the array env and leaves out a bad name" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.hosts.env = &env_1179;
    if (!@hasField(@FieldType(@FieldType(tcl.Interp, "hosts"), "exec"), "env")) return error.SkipZigTest;
    try it.allow(@backingInt(tcl.interp.Capability.exec));
    _ = try it.eval("array unset env; set env(A) 1; set env(B) {x y}; set env(=C) 2; set env() 3; set env(D) [binary format c 0]");
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const env = try it.programEnv(arena.allocator());
    try std.testing.expectEqual(@as(usize, 2), env.len);
    try std.testing.expectEqualStrings("A=1", env[0]);
    try std.testing.expectEqualStrings("B=x y", env[1]);
    // An unset array is an empty environment.
    _ = try it.eval("unset env");
    try std.testing.expectEqual(@as(usize, 0), (try it.programEnv(arena.allocator())).len);
}

test "a child has the array env only when its parent has env" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.hosts.env = &env_1179;
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.interp));
    try std.testing.expectEqualStrings("0", try it.str(try it.eval("interp create c; c eval {array size env}")));
    try it.allow(@backingInt(cap.env));
    try std.testing.expectEqualStrings("one", try it.str(try it.eval("interp create d; d eval {set env(ZTCL_T1179)}")));
    // A safe child has no array.
    try std.testing.expectEqualStrings("0", try it.str(try it.eval("interp create -safe s; s eval {array size env}")));
}

test "a child of a plain name has its command in the global namespace" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    _ = try it.eval("namespace eval ::nsx {interp create c1; interp create d::c2; interp create [namespace current]::c3}");
    try std.testing.expectEqualStrings("::c1 {} ::nsx::d::c2 ::nsx::c3", try it.str(try it.eval("list [info commands ::c1] [info commands ::nsx::c1] [info commands ::nsx::d::c2] [info commands ::nsx::c3]")));
}

fn loadOfEmbedder(_: *tcl.Interp, _: []const tcl.Value, _: ?*tcl.interp.Cmd) tcl.Error!tcl.Value {
    return .{ .str = "embedder" };
}

test "a child gets the load of the embedder in place of the load of package" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.interp) | @backingInt(cap.package));
    // With no load of the embedder, a child has the load of package.
    try std.testing.expectError(error.TclError, it.eval("interp create a; a eval {load {} Tk}"));
    // An embedder such as ztk puts its own load for static packages in
    // the place of that load, and a child gets it, as in Tcl.
    try it.register("load", loadOfEmbedder);
    try std.testing.expectEqualStrings("embedder", try it.str(try it.eval("interp create c; c eval {load {} Tk}")));
    try std.testing.expectEqualStrings("embedder", try it.str(try it.eval("interp create -safe s; interp invokehidden s load {} Tk")));
}

test "the delete of a child removes a hidden alias into it" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    _ = try it.eval("interp create c; c eval {proc hi {} {return hi}}; interp alias {} a c hi; interp hide {} a a");
    _ = try it.eval("interp delete c");
    try std.testing.expectEqualStrings("{}", try it.str(try it.eval("list [interp hidden {}]")));
    try std.testing.expectError(error.TclError, it.eval("interp expose {} a a"));
}

fn fixedClock(_: ?*anyopaque) i64 {
    return 86_400_000_000;
}

test "msgcat: package require with the small package, and the locale of the environment" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.clock));
    // A build with modules has the small `package`, which finds msgcat too.
    if (std.mem.eql(u8, try it.str(try it.eval("llength [info commands package]")), "1")) {
        try std.testing.expectEqualStrings("1.6.1", try it.str(try it.eval("package require msgcat")));
    }
    // No environment: the locale c, as tclsh with no LANG.
    try std.testing.expectEqualStrings("c", try it.str(try it.eval("msgcat::mclocale")));
    _ = try it.eval("set ::env(LANG) de_DE.UTF-8; msgcat::InitLocale");
    try std.testing.expectEqualStrings("de_de", try it.str(try it.eval("msgcat::mclocale")));
    _ = try it.eval("set ::env(LC_MESSAGES) es_ES@euro; msgcat::InitLocale");
    try std.testing.expectEqualStrings("es_es_euro", try it.str(try it.eval("msgcat::mclocale")));
    _ = try it.eval("set ::env(LC_ALL) fr_FR; msgcat::InitLocale");
    try std.testing.expectEqualStrings("fr_fr fr {}", try it.str(try it.eval("msgcat::mcpreferences")));
    _ = try it.eval("msgcat::mcset fr Hello Bonjour; msgcat::mcset {} Files {%d files}");
    try std.testing.expectEqualStrings("Bonjour {3 files}", try it.str(try it.eval("list [msgcat::mc Hello] [msgcat::mc Files 3]")));
}

test "msgcat runs its script at the first call of one of its commands" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.clock));
    const before = it.memUsed();
    try std.testing.expectEqualStrings("0 15", try it.str(try it.eval("list [llength [info procs ::msgcat::*]] [llength [info commands ::msgcat::*]]")));
    // A command that a script defines first stays, and an import gets
    // the proc of the script.
    _ = try it.eval("proc ::msgcat::mcunknown {locale src args} {return mine}; namespace eval app {namespace import ::msgcat::*}");
    const units = it.compute_limit;
    try std.testing.expectEqualStrings("mine", try it.str(try it.eval("app::mc nothing")));
    try std.testing.expect(units - it.compute_limit < 100);
    try std.testing.expect(it.memUsed() > before + 50_000);
    try std.testing.expectEqualStrings("bonjour ::msgcat::mc", try it.str(try it.eval("app::mcset fr hello bonjour; app::mclocale fr; list [app::mc hello] [namespace origin app::mc]")));
    // A proc that runs the first call gets no variable of the script.
    var it2: tcl.Interp = undefined;
    try it2.init(std.testing.allocator);
    defer it2.deinit();
    try it2.allow(@backingInt(tcl.interp.Capability.clock));
    try std.testing.expectEqualStrings("x 28", try it2.str(try it2.eval("proc f {} {set x 1; msgcat::mcmax a; info locals}; list [f] [llength [info procs ::msgcat::*]]")));
}

test "clock reads the time only from the host callback" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.hosts.clock = null;
    _ = it.eval("clock seconds") catch {};
    try std.testing.expectEqualStrings("the embedder gave no clock", try it.str(it.result));
    it.hosts.clock = .{ .now = fixedClock };
    try std.testing.expectEqualStrings("86400", try it.str(try it.eval("clock seconds")));
    try std.testing.expectEqualStrings("1970-01-02", try it.str(try it.eval("clock format [clock seconds] -format %Y-%m-%d -gmt 1")));
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("catch {clock format 0 -timezone :../../etc/passwd}")));
}

/// TZif data of one zone with no transitions: EST, five hours west.
const est_tzif = "TZif" ++ "\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00" ++ "\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00" ++
    "\x00\x00\x00\x01" ++ "\x00\x00\x00\x04" ++ "\xff\xff\xb9\xb0\x00\x00" ++ "EST\x00";

fn estZone(_: ?*anyopaque, _: std.mem.Allocator) ?[]const u8 {
    return est_tzif;
}

fn estNamed(_: ?*anyopaque, name: []const u8, _: std.mem.Allocator) ?[]const u8 {
    return if (std.mem.eql(u8, name, "Test/East")) est_tzif else null;
}

test "clock gives the local zone as tclsh does" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.clock));
    const f = "clock format 0 -format {%H %Z}";
    // No zone of the system: UTC.
    it.hosts.clock = .{ .now = fixedClock };
    try std.testing.expectEqualStrings("00 UTC", try it.str(try it.eval(f)));
    // The zone of the system names %Z; :localtime gives the offset.
    it.hosts.clock = .{ .now = fixedClock, .local = estZone, .zone = estNamed };
    try std.testing.expectEqualStrings("19 EST", try it.str(try it.eval(f)));
    try std.testing.expectEqualStrings("19 EST", try it.str(try it.eval(f ++ " -timezone {}")));
    try std.testing.expectEqualStrings("19 -0500", try it.str(try it.eval(f ++ " -timezone :localtime")));
    // A zone name with no colon.
    try std.testing.expectEqualStrings("19 EST", try it.str(try it.eval(f ++ " -timezone Test/East")));
    // env(TZ), and env(TCL_TZ) before it.
    try std.testing.expectEqualStrings("09 JST", try it.str(try it.eval("set env(TZ) JST-9; " ++ f)));
    try std.testing.expectEqualStrings("01 CET", try it.str(try it.eval("set env(TCL_TZ) CET-1; " ++ f)));
    // A TCL_TZ that names no zone gives :localtime, which follows TZ.
    try std.testing.expectEqualStrings("09 +0900", try it.str(try it.eval("set env(TCL_TZ) bogus/x; " ++ f)));
    // An empty value counts as none.
    try std.testing.expectEqualStrings("19 EST", try it.str(try it.eval("set env(TCL_TZ) {}; set env(TZ) {}; " ++ f)));
}

test "clock scan -validate of Tcl 9.1" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.clock));
    it.hosts.clock = .{ .now = fixedClock };
    const probe =
        \\proc p {args} {
        \\    set r [catch {clock scan {*}$args} m o]
        \\    if {$r} {return [list $m [dict get $o -errorcode]]}
        \\    return $m
        \\}
    ;
    _ = try it.eval(probe);
    const cases = [_][2][]const u8{
        .{ "p 2016-02-30 -format %Y-%m-%d -gmt 1", "{unable to convert input string: invalid day} {CLOCK invInpStr day}" },
        .{ "p 2016-02-30 -format %Y-%m-%d -gmt 1 -valid 0", "1456790400" },
        .{ "p 24:00:00 -base 0 -gmt 1 -format %H:%M:%S", "86400" },
        .{ "p 24:00:01 -base 0 -gmt 1 -format %H:%M:%S", "{unable to convert input string: invalid time} {CLOCK invInpStr time}" },
        .{ "p {13:00 am} -base 0 -gmt 1", "{unable to convert input string: invalid time (hour)} {CLOCK invInpStr hour}" },
        .{ "p 23:70 -base 0 -gmt 1", "{unable to convert input string: invalid time (minutes)} {CLOCK invInpStr minutes}" },
        .{ "p 13/13/2017 -gmt 1", "{unable to convert input string: invalid month} {CLOCK invInpStr month}" },
        .{ "p {Sat Jan 02 00:00:00 1970} -gmt 1", "{unable to convert input string: invalid day of week} {CLOCK invInpStr {day of week}}" },
        .{ "p 2017-366 -format %Y-%j -gmt 1", "{unable to convert input string: invalid day of year} {CLOCK invInpStr {day of year}}" },
        .{ "p {2026-03-08 02:30} -format {%Y-%m-%d %H:%M} -timezone EST5EDT,M3.2.0,M11.1.0", "{unable to convert input string: invalid time (does not exist in this time-zone)} {CLOCK invInpStr out-of-time}" },
        .{ "p {2026-03-08 03:30} -format {%Y-%m-%d %H:%M} -timezone EST5EDT,M3.2.0,M11.1.0", "1772955000" },
    };
    // Tcl 8.6 has no -validate: each scan gives a time.
    try std.testing.expectEqualStrings("{bad option \"-valid\", must be -base, -format, -gmt, -locale or -timezone} {CLOCK badOption -valid}", try it.str(try it.eval("p 1 -valid 1")));
    try std.testing.expectEqualStrings("1456790400", try it.str(try it.eval("p 2016-02-30 -format %Y-%m-%d -gmt 1")));
    it.tcl = .v9_1;
    for (cases) |c| try std.testing.expectEqualStrings(c[1], try it.str(try it.eval(c[0])));
}

test "a background fcopy ends at the close of its channel, and leaves the name to the next open" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    const linux = tcl.sys.os;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const rc = if (@import("builtin").os.tag == .macos)
        linux.openat(tmp.dir.handle, ".", .{ .DIRECTORY = true, .CLOEXEC = true }, 0)
    else
        linux.openat(tmp.dir.handle, ".", .{ .DIRECTORY = true, .PATH = true, .CLOEXEC = true }, 0);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(rc));
    it.fs.fd = @intCast(rc);
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file) | @backingInt(cap.event));
    testkit.fakeEvents(&it);
    // The first copy ends with its channels, before its first step: the
    // second copy has the same names, and only its callback runs.
    const r = try it.eval(
        \\set f [open src w]; puts -nonewline $f [string repeat x 5000]; close $f
        \\set a [open src]; set b [open dst w]
        \\fcopy $a $b -command {lappend ::got old}
        \\close $a; close $b
        \\set c [open src]; set d [open dst w]
        \\fcopy $c $d -command {lappend ::got}
        \\vwait got
        \\close $c; close $d
        \\list [expr {$a eq $c && $b eq $d}] $got [file size dst]
    );
    try std.testing.expectEqualStrings("1 5000 5000", try it.str(r));
}

test "file and channels cannot leave the root folder" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    const linux = tcl.sys.os;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const base: i32 = tmp.dir.handle;
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.mkdirat(base, "root", 0o777)));
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.mkdirat(base, "root/sub", 0o777)));
    const secret = linux.openat(base, "secret", .{ .ACCMODE = .WRONLY, .CREAT = true }, 0o666);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(secret));
    _ = linux.write(@intCast(secret), "hidden", 6);
    _ = linux.close(@intCast(secret));
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat("../secret", base, "root/out")));
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat("..", base, "root/sub/up")));
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat("/etc", base, "root/etc")));
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const rc = if (@import("builtin").os.tag == .macos)
        linux.openat(base, "root", .{ .DIRECTORY = true, .CLOEXEC = true }, 0)
    else
        linux.openat(base, "root", .{ .DIRECTORY = true, .PATH = true, .CLOEXEC = true }, 0);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(rc));
    it.fs.fd = @intCast(rc);
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    for ([_][]const u8{
        "open ../secret",           "open /../secret",     "open sub/../../secret",      "open out",                 "open sub/up/../secret",
        "open etc/passwd",          "open out w",          "source ../secret",           "source out",               "cd ..",
        "cd etc",                   "file size ../secret", "file delete ../secret",      "file mkdir ../made",       "file rename sub ../moved",
        "file copy ../secret here", "file copy out here",  "file link -symbolic x /etc", "file readlink out",
        // Case variants of a symlink name: on a file system that ignores
        // case (APFS), they name the same symlink.
               "open OUT",
        "open Sub/UP/../secret",    "source OUT",          "cd ETC",                     "file copy -force sub out",
    }) |script| {
        if (it.eval(script)) |_| {
            std.debug.print("escaped: {s}\n", .{script});
            return error.TestUnexpectedResult;
        } else |e| try std.testing.expectEqual(error.TclError, e);
    }
    // The file outside still has its text, and no new name exists there.
    const kept = linux.openat(base, "secret", .{}, 0);
    var buf: [16]u8 = undefined;
    const n = linux.read(@intCast(kept), &buf, buf.len);
    _ = linux.close(@intCast(kept));
    try std.testing.expectEqualStrings("hidden", buf[0..n]);
    try std.testing.expectEqual(linux.E.NOENT, linux.errno(linux.openat(base, "made", .{}, 0)));
    try std.testing.expectEqualStrings("ok", try it.str(try it.eval("set f [open sub/a.txt w]; puts $f ok; close $f; set f [open sub/a.txt]; set l [gets $f]; close $f; set l")));
    // /dev/null is the null device below the root too, as in Tcl; no
    // other name of /dev is there.
    if (@import("builtin").os.tag != .windows) {
        try std.testing.expectEqualStrings("characterSpecial |", try it.str(try it.eval("set f [open /dev/null r+]; puts $f x; flush $f; set d [read $f]; close $f; list [file type /dev/null] |$d")));
        for ([_][]const u8{ "open /dev/zero", "open /dev/../secret", "open dev/null/x", "glob -directory /dev *" }) |script| {
            if (it.eval(script)) |_| {
                std.debug.print("escaped: {s}\n", .{script});
                return error.TestUnexpectedResult;
            } else |e| try std.testing.expectEqual(error.TclError, e);
        }
    }
}

test "the parent of a path refuses a last name that is not a plain entry" {
    if (!tcl.fsroot.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    for ([_][]const u8{ "", ".", "..", "sub/.", "sub/..", "sub/", "a\x00b", "sub/a\x00b" }) |rel| {
        switch (try tcl.fsroot.parentOf(&it, rel)) {
            .ok => return error.TestUnexpectedResult,
            .err => |e| try std.testing.expectEqual(tcl.sys.Errno.ACCES, e),
        }
    }
}

test "a folder swapped for a symlink during an open stays in the root" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag != .macos) return error.SkipZigTest;
    const linux = tcl.sys.os;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const base: i32 = tmp.dir.handle;
    for ([_][*:0]const u8{ "root", "root/d", "root/keep", "outside" }) |d| {
        try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.mkdirat(base, d, 0o777)));
    }
    for ([_][*:0]const u8{ "outside/f", "root/d/f" }) |f| {
        const rc = linux.openat(base, f, .{ .ACCMODE = .WRONLY, .CREAT = true }, 0o666);
        try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(rc));
        const text: []const u8 = if (f[0] == 'o') "hidden" else "inside";
        _ = linux.write(@intCast(rc), text.ptr, text.len);
        _ = linux.close(@intCast(rc));
    }
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat("../outside", base, "root/link")));
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.fs.fd = @intCast(linux.openat(base, "root", .{ .DIRECTORY = true, .CLOEXEC = true }, 0));
    const Swap = struct {
        fn run(dir: i32, stop: *std.atomic.Value(bool)) void {
            while (!stop.load(.monotonic)) {
                _ = linux.renameat(dir, "root/d", dir, "root/keep/d");
                _ = linux.renameat(dir, "root/link", dir, "root/d");
                _ = linux.renameat(dir, "root/d", dir, "root/link");
                _ = linux.renameat(dir, "root/keep/d", dir, "root/d");
            }
        }
    };
    var stop = std.atomic.Value(bool).init(false);
    const t = try std.Thread.spawn(.{}, Swap.run, .{ base, &stop });
    defer t.join();
    defer stop.store(true, .monotonic);
    var opened: usize = 0;
    for (0..20000) |_| {
        switch (try tcl.fsroot.openRel(&it, "d/f", .{}, 0)) {
            .fd => |fd| {
                var buf: [8]u8 = undefined;
                const n = linux.read(fd, &buf, buf.len);
                _ = linux.close(fd);
                try std.testing.expectEqualStrings("inside", buf[0..n]);
                opened += 1;
            },
            .err => {},
        }
    }
    try std.testing.expect(opened > 0);
}

const WinFs = struct {
    const H = ?*anyopaque;
    extern "kernel32" fn CreateDirectoryW(name: [*:0]const u16, security: ?*anyopaque) callconv(.winapi) i32;
    extern "kernel32" fn RemoveDirectoryW(name: [*:0]const u16) callconv(.winapi) i32;
    extern "kernel32" fn DeleteFileW(name: [*:0]const u16) callconv(.winapi) i32;
    extern "kernel32" fn CreateFileW(name: [*:0]const u16, access: u32, share: u32, security: ?*anyopaque, disposition: u32, flags: u32, template: H) callconv(.winapi) H;
    extern "kernel32" fn CloseHandle(h: H) callconv(.winapi) i32;
    extern "kernel32" fn WriteFile(h: H, buf: [*]const u8, n: u32, put: *u32, over: ?*anyopaque) callconv(.winapi) i32;
    extern "kernel32" fn ReadFile(h: H, buf: [*]u8, n: u32, got: *u32, over: ?*anyopaque) callconv(.winapi) i32;
    extern "kernel32" fn DeviceIoControl(h: H, code: u32, in: ?*const anyopaque, in_len: u32, out: ?*anyopaque, out_len: u32, got: *u32, over: ?*anyopaque) callconv(.winapi) i32;
    extern "kernel32" fn GetFullPathNameW(name: [*:0]const u16, size: u32, buf: [*]u16, file: ?*?[*]u16) callconv(.winapi) u32;
    extern "kernel32" fn GetShortPathNameW(name: [*:0]const u16, buf: [*]u16, size: u32) callconv(.winapi) u32;
    extern "kernel32" fn GetFileAttributesW(name: [*:0]const u16) callconv(.winapi) u32;
    extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) u32;
    extern "kernel32" fn GetTickCount64() callconv(.winapi) u64;
    const bad: H = @ptrFromInt(~@as(usize, 0));

    fn w(a: std.mem.Allocator, text: []const u8) ![:0]u16 {
        return std.unicode.utf8ToUtf16LeAllocZ(a, text);
    }

    fn writeNew(a: std.mem.Allocator, path: []const u8, text: []const u8) !void {
        const h = CreateFileW((try w(a, path)).ptr, 0x4000_0000, 0, null, 2, 0x80, null);
        if (h == bad) return error.TestUnexpectedResult;
        defer _ = CloseHandle(h);
        var put: u32 = 0;
        if (WriteFile(h, text.ptr, @intCast(text.len), &put, null) == 0) return error.TestUnexpectedResult;
    }

    fn readAll(a: std.mem.Allocator, path: []const u8, buf: []u8) ![]u8 {
        const h = CreateFileW((try w(a, path)).ptr, 0x8000_0000, 7, null, 3, 0x80, null);
        if (h == bad) return error.TestUnexpectedResult;
        defer _ = CloseHandle(h);
        var got: u32 = 0;
        if (ReadFile(h, buf.ptr, @intCast(buf.len), &got, null) == 0) return error.TestUnexpectedResult;
        return buf[0..got];
    }

    /// A junction at `link` to the absolute folder `target`. It needs no
    /// privilege.
    fn junction(a: std.mem.Allocator, link: []const u8, target: []const u8) !void {
        const wl = try w(a, link);
        if (CreateDirectoryW(wl.ptr, null) == 0) return error.TestUnexpectedResult;
        // GENERIC_WRITE, with BACKUP_SEMANTICS and OPEN_REPARSE_POINT.
        const h = CreateFileW(wl.ptr, 0x4000_0000, 0, null, 3, 0x0200_0000 | 0x0020_0000, null);
        if (h == bad) return error.TestUnexpectedResult;
        defer _ = CloseHandle(h);
        const sub = try w(a, try std.fmt.allocPrint(a, "\\??\\{s}", .{target}));
        const sub_bytes: u16 = @intCast(sub.len * 2);
        var data: [2048]u8 align(4) = @splat(0);
        std.mem.writeInt(u32, data[0..4], 0xA000_0003, .little);
        std.mem.writeInt(u16, data[4..6], 8 + sub_bytes + 2 + 2, .little);
        std.mem.writeInt(u16, data[8..10], 0, .little);
        std.mem.writeInt(u16, data[10..12], sub_bytes, .little);
        std.mem.writeInt(u16, data[12..14], sub_bytes + 2, .little);
        std.mem.writeInt(u16, data[14..16], 0, .little);
        @memcpy(data[16..][0..sub_bytes], std.mem.sliceAsBytes(sub));
        var got: u32 = 0;
        if (DeviceIoControl(h, 0x0009_00A4, &data, 8 + 8 + @as(u32, sub_bytes) + 4, null, 0, &got, null) == 0) return error.TestUnexpectedResult;
    }
};

/// `form` with `@o` as the letter `o` and `@d` as the letter `d`.
fn subst(a: std.mem.Allocator, form: []const u8, o: u8, d: u8) ![]const u8 {
    const x = try std.mem.replaceOwned(u8, a, form, "@o", &.{o});
    return std.mem.replaceOwned(u8, a, x, "@d", &.{d});
}

test "the Windows jail gives an error for each escape" {
    const builtin = @import("builtin");
    if (builtin.os.tag != .windows or !tcl.fsroot.supported) return error.SkipZigTest;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // A worktree built with --cache-dir elsewhere has no .zig-cache yet.
    _ = WinFs.CreateDirectoryW((try WinFs.w(a, ".zig-cache")).ptr, null);
    _ = WinFs.CreateDirectoryW((try WinFs.w(a, ".zig-cache\\tmp")).ptr, null);
    var full: [1024]u16 = undefined;
    const name = try std.fmt.allocPrint(a, ".zig-cache\\tmp\\ztcl-jail-{d}-{d}", .{ WinFs.GetCurrentProcessId(), WinFs.GetTickCount64() });
    const n = WinFs.GetFullPathNameW((try WinFs.w(a, name)).ptr, full.len, &full, null);
    try std.testing.expect(n > 0 and n < full.len);
    const base = try std.unicode.utf16LeToUtf8Alloc(a, full[0..n]);
    const at = struct {
        fn p(x: std.mem.Allocator, dir: []const u8, rest: []const u8) ![]const u8 {
            return std.fmt.allocPrint(x, "{s}\\{s}", .{ dir, rest });
        }
    }.p;
    const root = try at(a, base, "root");
    try std.testing.expect(WinFs.CreateDirectoryW((try WinFs.w(a, base)).ptr, null) != 0);
    try std.testing.expect(WinFs.CreateDirectoryW((try WinFs.w(a, root)).ptr, null) != 0);
    try std.testing.expect(WinFs.CreateDirectoryW((try WinFs.w(a, try at(a, root, "sub"))).ptr, null) != 0);
    try WinFs.writeNew(a, try at(a, base, "secret"), "hidden");
    const long_name = try at(a, root, "longfilename-for-short.txt");
    try WinFs.writeNew(a, long_name, "long");
    // `out` and `sub\up` lead to a folder of this test. `win` is the real
    // Windows folder, so only the scripts that read go through it.
    try WinFs.junction(a, try at(a, root, "out"), base);
    try WinFs.junction(a, try at(a, root, "sub\\up"), base);
    try WinFs.junction(a, try at(a, root, "win"), "C:\\Windows");
    defer {
        _ = WinFs.RemoveDirectoryW((WinFs.w(a, at(a, root, "out") catch "") catch unreachable).ptr);
        _ = WinFs.RemoveDirectoryW((WinFs.w(a, at(a, root, "sub\\up") catch "") catch unreachable).ptr);
        _ = WinFs.RemoveDirectoryW((WinFs.w(a, at(a, root, "win") catch "") catch unreachable).ptr);
    }
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try tcl.fsroot.setRoot(&it, root);
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file) | @backingInt(tcl.interp.Capability.interp));
    var scripts: std.ArrayList([]const u8) = .empty;
    try scripts.appendSlice(a, &.{
        "open ../secret",                   "open /../secret",               "open sub/../../secret",                  "open out",
        "open out/secret",                  "open sub/up/secret",            "open out/secret w",                      "open out/new w",
        "open win/win.ini",                 "open win/system.ini",           "source ../secret",                       "source out/secret",
        "source win/win.ini",               "cd ..",                         "cd out",                                 "cd win",
        "file size ../secret",              "file size out/secret",          "file size win/win.ini",                  "file delete ../secret",
        "file delete out/secret",           "file delete -force out",        "file mkdir ../made",                     "file mkdir out/made",
        "file rename sub ../moved",         "file rename sub out/moved",     "file copy ../secret here",               "file copy out/secret here",
        "file link -symbolic x C:/Windows", "file readlink out",             "glob -directory out *",                  "open {plain.txt::$DATA} w",
        "open {plain.txt:hid} w",           "open {..\\..\\x}",              "open {..\\secret}",                      "open C:x",
        "open {C:\\Windows\\win.ini}",      "open {\\\\?\\C:\\x}",           "open {\\\\.\\C:}",                       "open {\\\\localhost\\c$\\x}",
        "open PROGRA~1",                    "open nul",                      "open NUL.txt",                           "open con w",
        "open {COM1.log} w",                "open {LPT9} w",                 "open {AUX .txt} w",                      "open {a*b} w",
        "open {a?b} w",                     "open OUT/secret",               "open Sub/UP/secret",                     "open WIN/win.ini",
        "cd OUT",                           "glob -directory Win *",         "file delete -force OUT",                 "file copy -force sub out",
        "file mkdir OUT/made",              "open {COM\u{b9}} w",            "open {conin$}",                          "open {CONOUT$.txt} w",
        "open {out::$INDEX_ALLOCATION}",    "file mtime out 1700000000",     "file mtime out/secret 1700000000",       "file atime ../secret 1700000000",
        "file attributes out",              "file attributes out -hidden 1", "file attributes out/secret -readonly 1", "file attributes ../secret -hidden 1",
        "file attributes win/win.ini",
    });
    for ([_][]const u8{ "$MFT", "$MFTMirr", "$LogFile", "$Volume", "$AttrDef", "$Bitmap", "$Boot", "$BadClus", "$Secure", "$UpCase", "$Extend" }) |meta| {
        const low = try std.ascii.allocLowerString(a, meta);
        try scripts.append(a, try std.fmt.allocPrint(a, "open {{{s}}}", .{meta}));
        try scripts.append(a, try std.fmt.allocPrint(a, "open {{{s}}} w", .{low}));
        try scripts.append(a, try std.fmt.allocPrint(a, "file size {{{s}}}", .{meta}));
        try scripts.append(a, try std.fmt.allocPrint(a, "file delete {{{s}}}", .{low}));
        try scripts.append(a, try std.fmt.allocPrint(a, "open {{{s}/x}}", .{meta}));
    }
    // The 8.3 name of the long file, on a volume that makes one.
    var short: [1024]u16 = undefined;
    const sn = WinFs.GetShortPathNameW((try WinFs.w(a, long_name)).ptr, &short, short.len);
    if (sn > 0 and sn < short.len) {
        const text = try std.unicode.utf16LeToUtf8Alloc(a, short[0..sn]);
        const leaf = text[(std.mem.lastIndexOfScalar(u8, text, '\\') orelse 0) + 1 ..];
        if (std.mem.indexOfScalar(u8, leaf, '~') != null) try scripts.append(a, try std.fmt.allocPrint(a, "open {s}", .{leaf}));
    }
    // The forms of the path rules of Windows (setWindowsPaths): another
    // drive, a share, a device, and `..` above the drive of the root.
    try std.testing.expect(it.fs.drive != 0);
    const other: u8 = if (it.fs.drive == 'Q') 'R' else 'Q';
    const d = it.fs.drive;
    var win_forms: std.ArrayList([]const u8) = .empty;
    for ([_][]const u8{
        "open @o:/x",                 "open @o:x",                  "open {//?/@o:/x}",              "open {\\\\?\\@o:\\x}",
        "file size @o:/Windows",      "glob -directory @o:/ *",     "file copy @o:/x here",          "file mkdir @o:/made",
        "open //srv/share/x",         "open //localhost/c$/x",      "glob -directory //srv/share *", "open //./COM1 w",
        "open //./@d:",               "open //?/UNC/srv/share/x",   "open @d:/../secret",            "open @d:../secret",
        "open {@d:\\..\\secret}",     "open //?/@d:/../secret",     "file copy @d:/../secret here",  "file delete @d:/../secret",
        "glob -directory @d:/.. *",   "file mkdir @d:/../made",     "open @d:/out/secret",           "open //?/@d:/win/win.ini",
        "open @d:/COM1 w",            "open @d:/sub/NUL",           "file rename sub @d:/../moved",  "file link -symbolic x @d:/../secret",
        // `//?/` keeps a dot or a space at the end of a name, which the
        // jail refuses.
        "open {//?/@d:/trailing.} w", "open {//?/@d:/trailing } w",
    }) |form| try win_forms.append(a, try subst(a, form, other, d));
    // With the path rules of POSIX a name that ends with a dot or a space
    // is an error. The rules of Windows drop them, as Win32 does.
    tcl.fsroot.setWindowsPaths(&it, false);
    for ([_][]const u8{ "open {trailing.} w", "open {trailing } w", "file mkdir {dir. }" }) |script| {
        if (it.eval(script)) |_| {
            std.debug.print("escaped: {s}\n", .{script});
            return error.TestUnexpectedResult;
        } else |e| try std.testing.expectEqual(error.TclError, e);
    }
    for ([_]bool{ false, true }) |rules| {
        tcl.fsroot.setWindowsPaths(&it, rules);
        const extra = if (rules) win_forms.items else &.{};
        for (scripts.items) |script| {
            if (it.eval(script)) |_| {
                std.debug.print("escaped (Windows rules {}): {s}\n", .{ rules, script });
                return error.TestUnexpectedResult;
            } else |e| try std.testing.expectEqual(error.TclError, e);
        }
        for (extra) |script| {
            if (it.eval(script)) |_| {
                std.debug.print("escaped (Windows rules {}): {s}\n", .{ rules, script });
                return error.TestUnexpectedResult;
            } else |e| try std.testing.expectEqual(error.TclError, e);
        }
    }
    tcl.fsroot.setWindowsPaths(&it, false);
    // The file outside still has its text, and no new name exists there.
    var buf: [16]u8 = undefined;
    try std.testing.expectEqualStrings("hidden", try WinFs.readAll(a, try at(a, base, "secret"), &buf));
    for ([_][]const u8{ "made", "moved", "new" }) |gone| {
        try std.testing.expectEqual(~@as(u32, 0), WinFs.GetFileAttributesW((try WinFs.w(a, try at(a, base, gone))).ptr));
    }
    // No flag of the file outside changed.
    try std.testing.expectEqual(@as(u32, 0), WinFs.GetFileAttributesW((try WinFs.w(a, try at(a, base, "secret"))).ptr) & 0x7);
    // The junctions are still there.
    try std.testing.expect(WinFs.GetFileAttributesW((try WinFs.w(a, try at(a, root, "win"))).ptr) & 0x400 != 0);
    try std.testing.expect(WinFs.GetFileAttributesW((try WinFs.w(a, try at(a, root, "out"))).ptr) & 0x400 != 0);
    // Work inside the root still runs.
    for ([_][2][]const u8{
        .{ "set f [open sub/a.txt w]; puts $f ok; close $f; set f [open sub/a.txt]; set x [gets $f]; close $f; set x", "ok" },
        // Two lines with the crlf of Windows: ok and more, 10 bytes.
        .{ "set f [open sub/a.txt a]; puts $f more; close $f; file size sub/a.txt", "10" },
        .{ "set f [open sub/a.txt r+]; seek $f 4; set x [gets $f]; close $f; set x", "more" },
        .{ "set f [open sub/a.txt w]; close $f; file size sub/a.txt", "0" },
        .{ "file rename sub/a.txt sub/b.txt; list [file exists sub/a.txt] [file exists sub/b.txt]", "0 1" },
        .{ "file copy sub/b.txt sub/c.txt; file isfile sub/c.txt", "1" },
        .{ "file mkdir sub/d/e; file isdirectory sub/d/e", "1" },
        .{ "lsort [glob -directory sub -tails *]", "b.txt c.txt d up" },
        .{ "file type out", "link" },
        .{ "file delete -force sub/d sub/b.txt sub/c.txt; file exists sub/d", "0" },
        .{ "set f [open a~1.txt w]; close $f; set x [file exists a~1.txt]; file delete a~1.txt; set x", "1" },
        .{ "set f [open sub/t.txt w]; close $f; list [file mtime sub/t.txt 1700000000] [file mtime sub/t.txt] [file atime sub/t.txt 1600000000]", "1700000000 1700000000 1600000000" },
        .{ "file attributes sub/t.txt -hidden 1 -readonly 1; set x [list [file attributes sub/t.txt -hidden] [file attributes sub/t.txt -readonly]]; file attributes sub/t.txt -readonly 0; file delete sub/t.txt; set x", "1 1" },
        .{ "file mkdir sub/k; cd sub/k; set f [open here w]; close $f; cd /; set x [file exists sub/k/here]; file delete -force sub/k; set x", "1" },
    }) |case| {
        try std.testing.expectEqualStrings(case[1], try it.str(try it.eval(case[0])));
    }
    // With the rules of Windows the drive of the root names the root.
    tcl.fsroot.setWindowsPaths(&it, true);
    for ([_][2][]const u8{
        .{ "set f [open @d:/sub/w.txt w]; puts $f ok; close $f; file size {sub\\w.txt}", "4" },
        .{ "set f [open {sub. /w2. . } w]; close $f; set x [list [file exists sub/w2] [glob -directory sub -tails w2*]]; file delete {sub/w2 .}; lappend x [file exists sub/w2]", "1 w2 0" },
        .{ "list [file exists @d:/sub/w.txt] [file exists //?/@d:/sub/w.txt] [file exists @o:sub/w.txt] [file exists /sub/w.txt]", "1 1 1 1" },
        .{ "cd @d:/sub; set x [file exists @d:w.txt]; cd /; file delete @d:/sub/w.txt; set x", "1" },
        .{ "cd sub; set x [list [pwd] [file normalize ../sub] [file normalize {\\..\\x}]]; cd /; lappend x [pwd]", "@d:/sub @d:/sub @d:/x @d:/" },
        .{ "list [file pathtype @d:/a] [file pathtype /a] [file pathtype @o:a] [file pathtype a]", "absolute volumerelative volumerelative relative" },
        .{ "join [list [file nativename @d:/a/b] [file separator] [file volumes]] ,", "@d:\\a\\b,\\,@d:/" },
        .{ "list [file join @d:/ a b] [file split @d:/a/b] [file dirname @d:/a] [glob -directory @d:/ su*]", "@d:/a/b {@d:/ a b} @d:/ @d:/sub" },
        .{ "list [file pathtype com1] [file pathtype NUL:] [file pathtype null] [file normalize cOm1:] [file normalize ///sub]", "absolute absolute relative COM1 @d:/sub" },
        .{ "list [file normalize //?/@o:/sub/../sub] [file attributes / -hidden] [file attributes @d:/ -system] [catch {file attributes / -hidden 1}]", "//?/@o:/sub 0 0 1" },
    }) |case| {
        const script = try subst(a, case[0], std.ascii.toLower(d), d);
        const got = it.eval(script) catch |e| {
            std.debug.print("{s}: {s}\n", .{ script, try it.str(it.result) });
            return e;
        };
        try std.testing.expectEqualStrings(try subst(a, case[1], std.ascii.toLower(d), d), try it.str(got));
    }
    tcl.fsroot.setWindowsPaths(&it, false);
    // As with `unlinkat`, a delete must match the kind of the object.
    _ = try it.eval("file mkdir sub/kind; set f [open sub/plain w]; close $f");
    const folder = (try tcl.fsroot.parentOf(&it, "sub/kind")).ok;
    defer tcl.sys.close(folder.fd);
    try std.testing.expectEqual(tcl.sys.Errno.ISDIR, tcl.fsroot.removeAt(folder, false).?);
    const plain = (try tcl.fsroot.parentOf(&it, "sub/plain")).ok;
    defer tcl.sys.close(plain.fd);
    try std.testing.expectEqual(tcl.sys.Errno.NOTDIR, tcl.fsroot.removeAt(plain, true).?);
    try std.testing.expectEqualStrings("1 1", try it.str(try it.eval("list [file isdirectory sub/kind] [file isfile sub/plain]")));
    try std.testing.expect(tcl.fsroot.removeAt(folder, true) == null);
    try std.testing.expect(tcl.fsroot.removeAt(plain, false) == null);
    try std.testing.expectEqualStrings("0 0", try it.str(try it.eval("list [file exists sub/kind] [file exists sub/plain]")));
    // A name that only starts like a metafile is a plain name.
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("set f [open {$MFT.txt} w]; close $f; set x [file exists {$MFT.txt}]; file delete {$MFT.txt}; set x")));
    // A child interpreter has the same jail.
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("interp create kid; set x [kid eval {catch {open ../secret}}]; interp delete kid; set x")));
    // The test files go away. The junctions go first, so no delete walks them.
    _ = WinFs.RemoveDirectoryW((try WinFs.w(a, try at(a, root, "out"))).ptr);
    _ = WinFs.RemoveDirectoryW((try WinFs.w(a, try at(a, root, "sub\\up"))).ptr);
    _ = WinFs.RemoveDirectoryW((try WinFs.w(a, try at(a, root, "win"))).ptr);
    _ = WinFs.DeleteFileW((try WinFs.w(a, long_name)).ptr);
    _ = WinFs.RemoveDirectoryW((try WinFs.w(a, try at(a, root, "sub"))).ptr);
    _ = WinFs.DeleteFileW((try WinFs.w(a, try at(a, base, "secret"))).ptr);
}

test "glob keeps the slash after a folder named a: off Windows (#2612)" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    const linux = tcl.sys.os;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const base: i32 = tmp.dir.handle;
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.mkdirat(base, "root", 0o777)));
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.mkdirat(base, "root/a:", 0o777)));
    const f = linux.openat(base, "root/a:/x", .{ .ACCMODE = .WRONLY, .CREAT = true }, 0o666);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(f));
    _ = linux.close(@intCast(f));
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const rc = if (@import("builtin").os.tag == .macos)
        linux.openat(base, "root", .{ .DIRECTORY = true, .CLOEXEC = true }, 0)
    else
        linux.openat(base, "root", .{ .DIRECTORY = true, .PATH = true, .CLOEXEC = true }, 0);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(rc));
    it.fs.fd = @intCast(rc);
    try it.allow(@backingInt(tcl.interp.Capability.file));
    // On Linux and macOS `a:` is a name of a folder, with no drive, as
    // tclsh 9.1 gives it.
    try std.testing.expectEqualStrings("a:/x a:/x", try it.str(try it.eval("list [glob a:/*] [glob -directory a: *]")));
}

test "a command pipe writes the line end of Windows, as in Tcl (#2619)" {
    if (!tcl.proc.supported or @import("builtin").os.tag != .windows) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.exec) | @backingInt(tcl.interp.Capability.channels));
    try std.testing.expectEqualStrings("{auto crlf} crlf", try it.str(try it.eval(
        \\set f [open |[list cmd.exe /c exit] r+]; set g [open |[list cmd.exe /c exit] w]
        \\set r [list [fconfigure $f -translation] [fconfigure $g -translation]]
        \\close $f; close $g; set r
    )));
}

test "drive paths in a root with the path rules of Windows (#2612)" {
    const builtin = @import("builtin");
    if (builtin.os.tag != .windows or !tcl.fsroot.supported) return error.SkipZigTest;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    _ = WinFs.CreateDirectoryW((try WinFs.w(a, ".zig-cache")).ptr, null);
    _ = WinFs.CreateDirectoryW((try WinFs.w(a, ".zig-cache\\tmp")).ptr, null);
    var full: [1024]u16 = undefined;
    const name = try std.fmt.allocPrint(a, ".zig-cache\\tmp\\ztcl-drive-{d}-{d}", .{ WinFs.GetCurrentProcessId(), WinFs.GetTickCount64() });
    const n = WinFs.GetFullPathNameW((try WinFs.w(a, name)).ptr, full.len, &full, null);
    try std.testing.expect(n > 0 and n < full.len);
    const root = try std.unicode.utf16LeToUtf8Alloc(a, full[0..n]);
    try std.testing.expect(WinFs.CreateDirectoryW((try WinFs.w(a, root)).ptr, null) != 0);
    const sub = try std.fmt.allocPrint(a, "{s}\\sub", .{root});
    try std.testing.expect(WinFs.CreateDirectoryW((try WinFs.w(a, sub)).ptr, null) != 0);
    const file = try std.fmt.allocPrint(a, "{s}\\z1.c", .{sub});
    try WinFs.writeNew(a, file, "");
    defer {
        _ = WinFs.DeleteFileW((WinFs.w(a, file) catch unreachable).ptr);
        _ = WinFs.RemoveDirectoryW((WinFs.w(a, sub) catch unreachable).ptr);
        _ = WinFs.RemoveDirectoryW((WinFs.w(a, root) catch unreachable).ptr);
    }
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try tcl.fsroot.setRoot(&it, root);
    try it.setTclVersion(.v9_1);
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file) | @backingInt(tcl.interp.Capability.env));
    const d = it.fs.drive;
    try std.testing.expect(d != 0);
    const other: u8 = if (d == 'Q') 'R' else 'Q';
    for ([_][2][]const u8{
        // A HOME with the drive of the root is a folder of the root.
        .{ "set env(HOME) @d:/sub; file home", "@d:/sub" },
        .{ "set env(HOME) @d:/sub; glob [file home]/z*", "@d:/sub/z1.c" },
        // A HOME on another drive is outside: the home is the root.
        .{ "set env(HOME) @o:/sub; file home", "@d:/" },
        // A pattern from `/` has the drive of the root.
        .{ "glob /", "@d:/" },
        .{ "glob -types d /*", "@d:/sub" },
        // -path keeps the slash after the drive.
        .{ "cd /sub; set x [glob -path @d:/s *]; cd /; set x", "@d:/sub" },
        .{ "file separator //zipfs:/a", "/" },
        // `c:` counts from the current folder of the drive, an escaped
        // backslash is a separator, and `*` matches a name with a dot
        // first (#2612).
        .{ "cd /sub; set x [list [glob @d:] [glob @d:*] [glob {@d:\\\\*}]]; cd /; set x", "@d: @d:z1.c @d:/sub" },
        .{ "glob {\\\\}", "@d:/" },
        .{ "close [open /sub/.dot w]; set x [lsort [glob -tails -directory /sub *]]; file delete /sub/.dot; set x", ".dot z1.c" },
        .{ "llength [concat [glob @o:*] [glob {@d:\\\\..\\\\..\\\\*}] [glob @o:/*]]", "0" },
        .{ "file separator /a", "\\" },
    }) |c| {
        const script = try subst(a, c[0], other, d);
        const want = try subst(a, c[1], other, d);
        const got = it.eval(script) catch |e| {
            std.debug.print("{s}: {s}\n", .{ script, it.str(it.result) catch "" });
            return e;
        };
        try std.testing.expectEqualStrings(want, try it.str(got));
    }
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

test "socket accepts only loopback addresses by default" {
    if (!tcl.sys.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.event) | @backingInt(cap.socket));
    testkit.clock = 0;
    testkit.fakeEvents(&it);
    for ([_][]const u8{
        "socket example.com 80",         "socket 192.0.2.1 80",                   "socket 10.0.0.1 80",
        "socket 0.0.0.0 80",             "socket ::ffff:192.0.2.1 80",            "socket -server x -myaddr 0.0.0.0 0",
        "socket -server x -myaddr :: 0", "socket -myaddr 192.0.2.1 localhost 80", "socket 127.0.0.1.example.com 80",
    }) |script| {
        if (it.eval(script)) |_| {
            std.debug.print("opened: {s}\n", .{script});
            return error.TestUnexpectedResult;
        } else |e| try std.testing.expectEqual(error.TclError, e);
    }
    const script =
        \\proc accept {s a p} {set ::peer $a; fileevent $s readable [list echo $s]}
        \\proc echo {s} {if {[gets $s line] < 0} {close $s; set ::ended 1; return}; puts $s "got $line"; flush $s}
        \\set srv [socket -server accept 0]
        \\set c [socket 127.0.0.1 [lindex [fconfigure $srv -sockname] 2]]
        \\puts $c hello; flush $c
        \\fileevent $c readable {set reply [gets $c]}
        \\vwait reply
        \\close $c; vwait ended; close $srv
        \\list $peer $reply [lindex [chan names] end]
    ;
    try std.testing.expectEqualStrings("127.0.0.1 {got hello} stdout", try it.str(try it.eval(script)));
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

test "a redirection of an isolated exec needs the file capability, also with a root" {
    // The vm capability needs the KVM monitor, which is x86-64 only
    // (kvm.zig): on arm64, exec gives ZTCL EXEC NOVM before the check.
    if (!tcl.proc.supported or @import("builtin").os.tag != .linux or @import("builtin").cpu.arch != .x86_64) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    // A root folder and no `file`: the check runs at the parse of the
    // pipeline, before a guest starts.
    try it.allow(@backingInt(cap.exec) | @backingInt(cap.vm));
    it.hosts.exec = .{ .allow = &.{ "echo", "/usr/bin/cat" }, .timeout_ms = 5000, .env = &.{"PATH=/usr/bin:/bin"} };
    try tcl.fsroot.setRoot(&it, ".");
    try std.testing.expectEqualStrings("ZTCL EXEC POLICY", try it.str(try it.eval("catch {exec -isolation vm cat < build.zig} m o; dict get $o -errorcode")));
    try std.testing.expectEqualStrings("ZTCL EXEC POLICY", try it.str(try it.eval("catch {exec -isolation vm echo a > x.txt} m o; dict get $o -errorcode")));
}

test "auto_execok gives the path that exec runs, or an empty string" {
    if (!tcl.proc.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.exec));
    it.hosts.exec = .{ .allow = &.{"sh"}, .timeout_ms = 5000, .env = &.{"PATH=/usr/bin:/bin"} };
    try std.testing.expectEqualStrings("1 1", try it.str(try it.eval("set p [auto_execok sh]; list [llength $p] [string match /* [lindex $p 0]]")));
    // No program, a program outside the allowlist, and a relative path.
    try std.testing.expectEqualStrings("{} {} {} {}", try it.str(try it.eval("list [auto_execok nosuchprogram] [auto_execok cat] [auto_execok bin/sh] [auto_execok {}]")));
    // A lookup with no result leaves the error state of the script.
    try std.testing.expectEqualStrings("A B", try it.str(try it.eval("catch {error x {} {A B}}; auto_execok nosuchprogram; set ::errorCode")));
    try std.testing.expectEqualStrings("0", try it.str(try it.eval("info exists ::auto_execs")));
    // With no allowlist, `exec` runs the path.
    it.hosts.exec.allow = null;
    try std.testing.expectEqualStrings("ok", try it.str(try it.eval("exec {*}[auto_execok sh] -c {echo ok}")));
    // The library of `package` keeps the command of `exec`.
    try it.allow(@backingInt(cap.package));
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("llength [auto_execok sh]")));
}

test "pid gives the process id and the ids of a pipeline with exec" {
    if (!tcl.proc.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.exec) | @backingInt(cap.channels));
    try tcl.chan.useStdio(&it);
    it.hosts.exec = .{ .allow = &.{"sleep"}, .timeout_ms = 5000, .env = &.{"PATH=/usr/bin:/bin"} };
    const me = try std.fmt.allocPrint(std.testing.allocator, "{d}", .{tcl.sys.os.getpid()});
    defer std.testing.allocator.free(me);
    try std.testing.expectEqualStrings(me, try it.str(try it.eval("pid")));
    // A channel that is not a pipeline gives an empty list.
    try std.testing.expectEqualStrings("", try it.str(try it.eval("pid stdout")));
    try std.testing.expectEqualStrings("1 {can not find channel named \"nosuch\"}", try it.str(try it.eval("list [catch {pid nosuch} m] $m")));
    try std.testing.expectEqualStrings("1 {wrong # args: should be \"pid ?channelId?\"}", try it.str(try it.eval("list [catch {pid a b} m] $m")));
    // The ids are in the order of the pipeline.
    try std.testing.expectEqualStrings("2 1 1", try it.str(try it.eval(
        \\set f [open {|sleep 60 | sleep 60}]
        \\set ids [pid $f]
        \\list [llength $ids] [string is integer -strict [lindex $ids 0]] [string is integer -strict [lindex $ids 1]]
    )));
}

test "exec has an allowlist and a time limit, and leaves no process" {
    if (!tcl.proc.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    const linux = tcl.sys.os;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    // `file` and channels do not turn on `exec`.
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file) | @backingInt(cap.interp));
    try std.testing.expect(it.findCommand("exec") == null);
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("catch {open |echo}")));
    try std.testing.expectEqualStrings("{}", try it.str(try it.eval("interp create c; list [c eval {info commands exec}]")));
    try it.allow(@backingInt(cap.exec));
    // Android has /bin as a link to /system/bin, and no /usr/bin.
    it.hosts.exec = .{ .allow = &.{ "echo", if (@import("builtin").os.tag == .macos or @import("builtin").abi.isAndroid()) "/bin/cat" else "/usr/bin/cat", "sleep", "sh" }, .timeout_ms = 300, .env = &.{"PATH=/usr/bin:/bin"} };
    try std.testing.expectEqualStrings("a b", try it.str(try it.eval("exec echo a b")));
    try std.testing.expectEqualStrings("A", try it.str(try it.eval("exec echo A | cat")));
    try std.testing.expectEqualStrings("in", try it.str(try it.eval("exec cat << in")));
    // A program that is not in the list does not start.
    try std.testing.expectEqualStrings("1 {couldn't execute \"ls\": the embedder does not allow this program}", try it.str(try it.eval("list [catch {exec ls} m] $m")));
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("catch {exec echo x | tr x y}")));
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("catch {exec /bin/ls}")));
    // The words go to the program as they are. No shell reads them.
    try std.testing.expectEqualStrings("$HOME; ls `id`", try it.str(try it.eval("exec echo {$HOME; ls `id`}")));
    // The program gets only the environment of the embedder. The sh of
    // Android (mksh) marks HOME and SHELL for export with no value, so
    // only the lines with a value count.
    try std.testing.expectEqualStrings("PATH=/usr/bin:/bin", try it.str(try it.eval("exec sh -c {export -p | cut -d' ' -f2- | tr -d \\\"\\' | grep -v -e PWD -e OLDPWD -e SHLVL -e '^_=' | grep = ; true}")));
    // The time limit ends the program and each process that it made.
    const before = linux.getpid();
    _ = before;
    try std.testing.expectEqualStrings("1 {child killed: the time limit of 300 ms ended}", try it.str(try it.eval("list [catch {exec sh -c {sleep 60 & echo $! > /dev/null; wait}} m] $m")));
    // A background process ends with the interpreter.
    const pid_text = try it.str(try it.eval("exec sleep 60 &"));
    const pid = try std.fmt.parseInt(i32, pid_text, 10);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.kill(pid, @fromBackingInt(@intCast(0)))));
    const pipe_pid = try std.fmt.parseInt(i32, try it.str(try it.eval("set f [open {|sleep 60} r]; pid $f")), 10);
    it.deinit();
    try std.testing.expectEqual(linux.E.SRCH, linux.errno(linux.kill(pid, @fromBackingInt(@intCast(0)))));
    try std.testing.expectEqual(linux.E.SRCH, linux.errno(linux.kill(pipe_pid, @fromBackingInt(@intCast(0)))));
    try it.init(std.testing.allocator);
}

/// The temporary folder of the tests. On macOS /tmp is a symlink, and
/// the root folder of a jail must be a path with no symlink.
const tmp_base = if (@import("builtin").os.tag == .macos) "/private/tmp" else "/tmp";

/// Makes a fresh folder in /tmp for a test. The caller removes it.
fn tmpFolder(buf: *[64:0]u8, what: []const u8) ![:0]const u8 {
    const linux = tcl.sys.os;
    const z = try std.fmt.bufPrintSentinel(buf, "{s}/ztcl-{s}-{d}", .{ tmp_base, what, linux.getpid() }, 0);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.mkdirat(linux.AT.FDCWD, z, 0o700)));
    return z;
}

/// Removes a test folder with `rm -rf`, from the host.
fn removeFolder(path: []const u8) void {
    var it: tcl.Interp = undefined;
    it.init(std.testing.allocator) catch return;
    defer it.deinit();
    it.allow(@backingInt(tcl.interp.Capability.exec)) catch return;
    it.hosts.exec = .{ .allow = &.{"rm"}, .timeout_ms = 5000, .env = &.{"PATH=/usr/bin:/bin"} };
    const script = std.fmt.allocPrint(it.alloc(), "exec rm -rf -- {{{s}}}", .{path}) catch return;
    _ = it.eval(script) catch {};
}

fn execJail(it: *tcl.Interp, root: []const u8) !void {
    try it.init(std.testing.allocator);
    errdefer it.deinit();
    try tcl.fsroot.setRoot(it, root);
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file) | @backingInt(cap.exec));
}

test "a relative program path runs only in the tclsh mode, with no sandbox" {
    if (!tcl.proc.supported or !tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    const dir = try tmpFolder(&name, "relexec");
    defer removeFolder(dir);
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file) | @backingInt(cap.exec));
    try tcl.fsroot.setHost(&it);
    const setup = try std.fmt.allocPrint(it.alloc(), "cd {{{s}}}; set f [open prog {{WRONLY CREAT}} 0755]; puts $f {{#!/bin/sh}}; puts $f {{printf ran}}; close $f", .{dir});
    _ = try it.eval(setup);
    const refused = "1 {couldn't execute \"./prog\": a program path must be a full path or a bare name}";
    // ztcl with no tclsh name refuses it.
    it.hosts.exec = .{ .timeout_ms = 5000, .env = &.{"PATH=/usr/bin:/bin"} };
    try std.testing.expectEqualStrings(refused, try it.str(try it.eval("list [catch {exec ./prog} m] $m")));
    // The tclsh mode runs it from the current folder.
    it.hosts.exec.relative = true;
    try std.testing.expectEqualStrings("ran ran", try it.str(try it.eval("list [exec ./prog] [exec ../[file tail [pwd]]/prog]")));
    // An allowlist of programs still refuses it, also in the tclsh mode.
    it.hosts.exec.allow = &.{"/bin/echo"};
    try std.testing.expectEqualStrings(refused, try it.str(try it.eval("list [catch {exec ./prog} m] $m")));
}

test "a relative program path stays refused in a root folder, also in the tclsh mode" {
    if (!tcl.proc.supported or !tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    const root = try tmpFolder(&name, "relroot");
    defer removeFolder(root);
    var it: tcl.Interp = undefined;
    try execJail(&it, root);
    defer it.deinit();
    it.hosts.exec = .{ .timeout_ms = 2000, .env = &.{"PATH=/usr/bin:/bin"}, .relative = true };
    _ = try it.eval("set f [open /prog {WRONLY CREAT} 0755]; puts $f {#!/bin/sh}; puts $f {printf planted}; close $f");
    try std.testing.expectEqualStrings("1 {couldn't execute \"./prog\": a program path must be a full path or a bare name}", try it.str(try it.eval("list [catch {exec ./prog} m] $m")));
}

test "the exec allowlist checks the file that runs" {
    if (!tcl.proc.supported or !tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    const root = try tmpFolder(&name, "allow");
    defer removeFolder(root);
    var it: tcl.Interp = undefined;
    try execJail(&it, root);
    defer it.deinit();
    it.hosts.exec = .{ .allow = &.{"/bin/echo"}, .timeout_ms = 2000, .env = &.{"PATH=/usr/bin:/bin"} };
    // The script writes a program at the path of the allowed program.
    _ = try it.eval("file mkdir /bin; set f [open /bin/echo {WRONLY CREAT} 0755]; puts $f {#!/bin/sh}; puts $f {printf planted}; close $f");
    // The word is a host path, so the host program runs.
    try std.testing.expectEqualStrings("real", try it.str(try it.eval("exec /bin/echo real")));
    // A relative word names no host file.
    try std.testing.expectEqualStrings("1 {couldn't execute \"bin/echo\": a program path must be a full path or a bare name}", try it.str(try it.eval("list [catch {exec bin/echo} m] $m")));
    // A bare name that the PATH of the embedder finds in the root folder
    // does not run, also with an allowlist that names it.
    const pa = try std.fmt.allocPrintSentinel(it.alloc(), "PATH={s}/bin:/usr/bin", .{root}, 0);
    it.hosts.exec = .{ .allow = &.{ "echo", "/bin/echo" }, .timeout_ms = 2000, .env = &.{pa} };
    try std.testing.expectEqualStrings("1 {couldn't execute \"echo\": the program is in the root folder} {ZTCL EXEC DENIED}", try it.str(try it.eval("list [catch {exec echo x} m] $m $::errorCode")));
    it.hosts.exec.allow = null;
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("catch {exec echo x}")));
    try std.testing.expectEqualStrings("1", try it.str(try it.eval(try std.fmt.allocPrint(it.alloc(), "catch {{exec {s}/bin/echo x}}", .{root}))));
    // `allow_root` lists a file below the root, and the script runs it.
    it.hosts.exec = .{ .allow = &.{}, .allow_root = &.{"/bin/echo"}, .timeout_ms = 2000, .env = &.{"PATH=/usr/bin:/bin"} };
    try std.testing.expectEqualStrings("planted", try it.str(try it.eval("exec /bin/echo")));
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("catch {exec /bin/sh -c {printf x}}")));
}

test "an allowlist entry of a multi-call binary allows only its own command (#931)" {
    if (!tcl.proc.supported or !tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    const dir = try tmpFolder(&name, "multicall");
    defer removeFolder(dir);
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file) | @backingInt(cap.exec));
    try tcl.fsroot.setHost(&it);
    // Two names of one program, as the commands of toybox and busybox:
    // links a and b to /bin/sh.
    const setup = try std.fmt.allocPrint(it.alloc(), "set d {{{s}}}; file link -symbolic $d/a /bin/sh; file link -symbolic $d/b /bin/sh", .{dir});
    _ = try it.eval(setup);
    const allow = try std.fmt.allocPrint(it.alloc(), "{s}/a", .{dir});
    const path = try std.fmt.allocPrintSentinel(it.alloc(), "PATH={s}:/usr/bin:/bin", .{dir}, 0);
    it.hosts.exec = .{ .allow = &.{allow}, .timeout_ms = 5000, .env = &.{path} };
    try std.testing.expectEqualStrings("ok ok", try it.str(try it.eval("list [exec $d/a -c {echo ok}] [exec a -c {echo ok}]")));
    try std.testing.expectEqualStrings("1 {couldn't execute \"b\": the embedder does not allow this program}", try it.str(try it.eval("list [catch {exec b -c {echo ok}} m] $m")));
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("catch {exec $d/b -c {echo ok}}")));
    // sh is the same file as the entry, with another base name.
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("catch {exec sh -c {echo ok}}")));
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("catch {exec /bin/sh -c {echo ok}}")));
}

test "exec skips an empty or relative PATH entry" {
    if (!tcl.proc.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.exec));
    // The search skips the entry, and finds the program in a full one.
    for ([_][:0]const u8{ "PATH=bin:/usr/bin:/bin", "PATH=/usr/bin::/bin", "PATH=/usr/bin:/bin:", "PATH=./bin:/usr/bin:/bin" }) |pa| {
        it.hosts.exec = .{ .allow = &.{"true"}, .timeout_ms = 2000, .env = &.{pa} };
        try std.testing.expectEqualStrings("0", try it.str(try it.eval("catch {exec true}")));
    }
    // A PATH of relative entries only finds no program: the search does
    // not look in the working folder.
    it.hosts.exec = .{ .allow = &.{"true"}, .timeout_ms = 2000, .env = &.{"PATH=.:bin:"} };
    try std.testing.expectEqualStrings("1 POSIX", try it.str(try it.eval("list [catch {exec true}] [lindex $::errorCode 0]")));
    it.hosts.exec = .{ .allow = &.{"true"}, .timeout_ms = 2000, .env = &.{"PATH=/usr/bin:/bin"} };
    try std.testing.expectEqualStrings("0", try it.str(try it.eval("catch {exec true}")));
}

test "exec skips a relative or missing PATH entry (#1227)" {
    if (!tcl.proc.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.exec));

    // A relative entry with a `sh` of its own: the search must skip it.
    const io = std.testing.io;
    var name_buf: [64]u8 = undefined;
    const name = try std.fmt.bufPrint(&name_buf, "ztcl-path-{d}", .{tcl.sys.os.getpid()});
    std.Io.Dir.cwd().deleteTree(io, name) catch {};
    try std.Io.Dir.cwd().createDirPath(io, name);
    defer std.Io.Dir.cwd().deleteTree(io, name) catch {};
    var file_buf: [96]u8 = undefined;
    try std.Io.Dir.cwd().writeFile(io, .{
        .sub_path = try std.fmt.bufPrint(&file_buf, "{s}/sh", .{name}),
        .data = "#!/bin/sh\necho relative\n",
        .flags = .{ .permissions = .executable_file },
    });

    // The report: `--exec-env PATH=relative-dir:/usr/bin:/bin` made
    // `exec sh -c true` fail. A missing full entry is skipped as well.
    var path_buf: [160:0]u8 = undefined;
    for ([_][:0]const u8{
        "PATH=relative-dir:/usr/bin:/bin",
        "PATH=/no/such/dir:/usr/bin:/bin",
        try std.fmt.bufPrintSentinel(&path_buf, "PATH={s}:/no/such/dir:/usr/bin:/bin", .{name}, 0),
    }) |pa| {
        it.hosts.exec = .{ .timeout_ms = 2000, .env = &.{pa} };
        try std.testing.expectEqualStrings("0 {}", try it.str(try it.eval("list [catch {exec sh -c true} m] $m")));
    }
}

test "exec follows symlinks in the root folder to the host file" {
    if (!tcl.proc.supported or !tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    const linux = tcl.sys.os;
    var name: [64:0]u8 = undefined;
    const root = try tmpFolder(&name, "links");
    defer removeFolder(root);
    var it: tcl.Interp = undefined;
    try execJail(&it, root);
    defer it.deinit();
    const a = it.alloc();
    // The embedder makes the links. A script cannot make a link.
    _ = try it.eval("file mkdir /bin; set f [open /planted {WRONLY CREAT} 0755]; puts $f {#!/bin/sh}; puts $f {printf planted}; close $f");
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat("/bin/echo", linux.AT.FDCWD, try std.fmt.allocPrintSentinel(a, "{s}/bin/echo", .{root}, 0))));
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat("../planted", linux.AT.FDCWD, try std.fmt.allocPrintSentinel(a, "{s}/bin/inside", .{root}, 0))));
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat(try std.fmt.allocPrintSentinel(a, "{s}/planted", .{root}, 0), linux.AT.FDCWD, try std.fmt.allocPrintSentinel(a, "{s}/bin/full", .{root}, 0))));
    const pa = try std.fmt.allocPrintSentinel(a, "PATH={s}/bin:/usr/bin:/bin", .{root}, 0);
    it.hosts.exec = .{ .allow = &.{ "echo", "inside", "full", "/bin/echo" }, .timeout_ms = 2000, .env = &.{pa} };
    // A link to an allowed host program runs that host program.
    try std.testing.expectEqualStrings("hi", try it.str(try it.eval("exec echo hi")));
    // A link to a file below the root does not run.
    try std.testing.expectEqualStrings("1 {couldn't execute \"inside\": the program is in the root folder}", try it.str(try it.eval("list [catch {exec inside} m] $m")));
    try std.testing.expectEqualStrings("1 {couldn't execute \"full\": the program is in the root folder}", try it.str(try it.eval("list [catch {exec full} m] $m")));
    try std.testing.expectEqualStrings("x", try it.str(try it.eval(try std.fmt.allocPrint(a, "exec {s}/bin/echo x", .{root}))));
    // A script word is a host path: the link /bin/echo of the root is
    // not read.
    try std.testing.expectEqualStrings("x", try it.str(try it.eval("exec /bin/echo x")));
    // The script replaces the link with its own file. It does not run.
    _ = try it.eval("file delete /bin/echo; set f [open /bin/echo {WRONLY CREAT} 0755]; puts $f {#!/bin/sh}; close $f");
    try std.testing.expectEqualStrings("1 {couldn't execute \"echo\": the program is in the root folder}", try it.str(try it.eval("list [catch {exec echo} m] $m")));
}

/// Gives true when a process with this pid ended within one second. A
/// zombie has ended: its parent is init after a setsid, and an init
/// that does not reap, as in some containers, keeps it.
fn processEnds(pid: i32) bool {
    const linux = tcl.sys.os;
    var n: usize = 0;
    while (n < 100) : (n += 1) {
        if (linux.errno(linux.kill(pid, @fromBackingInt(@intCast(0)))) == .SRCH) return true;
        if (isZombie(pid)) return true;
        // A poll of no descriptor waits 10 ms.
        _ = linux.poll(@ptrFromInt(8), 0, 10);
    }
    _ = linux.kill(pid, linux.SIG.KILL);
    return false;
}

/// True when /proc gives the state Z for this pid. Only Linux has /proc.
fn isZombie(pid: i32) bool {
    if (comptime @import("builtin").os.tag != .linux) return false;
    const linux = std.os.linux;
    var path: [32:0]u8 = undefined;
    const z = std.fmt.bufPrintSentinel(&path, "/proc/{d}/stat", .{pid}, 0) catch return false;
    const rc = linux.open(z, .{ .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return false;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    var buf: [512]u8 = undefined;
    const n = linux.read(fd, &buf, buf.len);
    if (linux.errno(n) != .SUCCESS) return false;
    // The name of the program is in parentheses and can have spaces, so
    // the state is the first field after the last `)`.
    const text = buf[0..n];
    const close = std.mem.lastIndexOfScalar(u8, text, ')') orelse return false;
    return close + 2 < text.len and text[close + 2] == 'Z';
}

/// Runs a script that starts a process that leaves the process group,
/// and checks that the time limit kills it. The process writes its pid
/// to a file of the root folder.
/// The limit is 2 seconds: on a slow host the 300 ms of before could end
/// before the process wrote its pid, so the check had no pid to read.
fn escapeKilled(script: []const u8) !void {
    var name: [64:0]u8 = undefined;
    const root = try tmpFolder(&name, "tree");
    defer removeFolder(root);
    var it: tcl.Interp = undefined;
    try execJail(&it, root);
    defer it.deinit();
    it.hosts.exec = .{ .allow = &.{ "sh", "setsid", "sleep", "perl" }, .timeout_ms = 2000, .env = &.{"PATH=/usr/bin:/bin"} };
    try std.testing.expectEqualStrings("1 {child killed: the time limit of 2000 ms ended}", try it.str(try it.eval(script)));
    const text = try it.str(try it.eval("set f [open /pid]; set p [string trim [read $f]]; close $f; set p"));
    try std.testing.expect(processEnds(try std.fmt.parseInt(i32, text, 10)));
}

test "the time limit of exec kills a process that calls setsid" {
    if (!tcl.proc.supported or !tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    // macOS has no setsid program: perl calls setsid there.
    const setsid = if (@import("builtin").os.tag == .macos)
        "list [catch {exec sh -c {perl -MPOSIX -e 'POSIX::setsid(); exec @ARGV' sh -c 'echo $$ > pid; exec sleep 47' > /dev/null 2>&1 < /dev/null & sleep 5}} m] $m"
    else
        "list [catch {exec sh -c {setsid sh -c 'echo $$ > pid; exec sleep 47' > /dev/null 2>&1 < /dev/null & sleep 5}} m] $m";
    // With no cgroup, the scan finds the process below the shell.
    tcl.proc.test_no_cgroup = true;
    defer tcl.proc.test_no_cgroup = false;
    try escapeKilled(setsid);
    tcl.proc.test_no_cgroup = false;
    if (!tcl.proc.treeAvailable()) return error.SkipZigTest;
    try escapeKilled(setsid);
    // A double fork: the parent of the process ends at once. Only the
    // cgroup finds the process.
    try escapeKilled("list [catch {exec sh -c {(setsid sh -c 'echo $$ > pid; exec sleep 48' > /dev/null 2>&1 < /dev/null &); sleep 5}} m] $m");
}

/// Makes a fresh folder in /tmp for a test, and an interpreter with
/// `file` in it.
fn fileJail(it: *tcl.Interp, buf: *[64:0]u8, what: []const u8) ![:0]const u8 {
    const linux = tcl.sys.os;
    const root = try std.fmt.bufPrintSentinel(buf, "{s}/ztcl-{s}-{d}", .{ tmp_base, what, linux.getpid() }, 0);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.mkdirat(linux.AT.FDCWD, root, 0o700)));
    try it.init(std.testing.allocator);
    try tcl.fsroot.setRoot(it, root);
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    return root;
}

/// Deletes the tree of a test and its root folder.
fn fileJailEnd(it: *tcl.Interp, root: [:0]const u8) void {
    const linux = tcl.sys.os;
    it.compute_limit = std.math.maxInt(u64);
    _ = it.eval("foreach f [glob -nocomplain /*] {file delete -force $f}") catch {};
    it.deinit();
    _ = linux.unlinkat(linux.AT.FDCWD, root, linux.AT.REMOVEDIR);
}

test "a delete of a deep tree in a coroutine gives an error and no crash" {
    if (!tcl.coro.supported or !tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    var it: tcl.Interp = undefined;
    const root = try fileJail(&it, &name, "deep");
    defer fileJailEnd(&it, root);
    _ = try it.eval("file mkdir /[string repeat d/ 2040]");
    // Before the walk on the heap, a ReleaseSafe build on x86-64 Linux
    // ended with SIGSEGV here: the recursion overflowed the coroutine
    // stack.
    it.compute_limit = 1000;
    const got = it.eval("coroutine c apply {{} {file delete -force /d}}");
    if (got) |_| {} else |_| try std.testing.expectEqualStrings("compute limit reached", try it.str(it.result));
    it.compute_limit = std.math.maxInt(u64);
    _ = try it.eval("coroutine c2 apply {{} {file delete -force /d}}");
    try std.testing.expectEqualStrings("0", try it.str(try it.eval("file exists /d")));
}

test "a copy of a folder into itself gives an error at once" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    var it: tcl.Interp = undefined;
    const root = try fileJail(&it, &name, "self");
    defer fileJailEnd(&it, root);
    _ = try it.eval("file mkdir /d/e; close [open /d/e/f w]");
    it.compute_limit = 100000;
    for ([_][]const u8{ "file copy /d /d/x", "file copy /d /d/e/x", "file copy -force /d /d", "file copy /d/./e/.. /d/e/x", "cd /d/e; file copy /d x" }) |script| {
        try std.testing.expectError(error.TclError, it.eval(script));
        try std.testing.expect(std.mem.endsWith(u8, try it.str(it.result), "trying to copy a directory into itself"));
        try std.testing.expectEqualStrings("POSIX EINVAL {invalid argument}", try it.str(try it.eval("set ::errorCode")));
    }
    _ = try it.eval("cd /");
    try std.testing.expectEqualStrings("/d/e /d/e/f", try it.str(try it.eval("lsort [concat [glob /d/*] [glob /d/*/*]]")));
}

test "file copy and file delete still work on a deep tree" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    var it: tcl.Interp = undefined;
    const root = try fileJail(&it, &name, "tree");
    defer fileJailEnd(&it, root);
    const script =
        \\set p /a
        \\for {set i 0} {$i < 300} {incr i} {
        \\    append p /n$i
        \\    file mkdir $p
        \\    set f [open $p/f w]; puts -nonewline $f $i; close $f
        \\}
        \\file mkdir /a/n0/empty
        \\file copy /a /b
        \\set f [open [string map {/a/ /b/} $p]/f]; set x [read $f]; close $f
        \\set r [list $x [llength [glob /b/n0/*]]]
        \\file copy -force /a /b
        \\lappend r [file exists /b/a/n0/empty]
        \\file delete -force /a /b
        \\lappend r [glob -nocomplain /*]
    ;
    try std.testing.expectEqualStrings("299 3 1 {}", try it.str(try it.eval(script)));
    try std.testing.expectEqualStrings("1 {error deleting \"/c\": directory not empty}", try it.str(try it.eval("file mkdir /c/d; list [catch {file delete /c} m] $m")));
}

test "the tree walk has a depth limit" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    var it: tcl.Interp = undefined;
    const root = try fileJail(&it, &name, "depth");
    defer fileJailEnd(&it, root);
    const keep = tcl.filecmd.tree_depth_limit;
    tcl.filecmd.tree_depth_limit = 50;
    defer tcl.filecmd.tree_depth_limit = keep;
    _ = try it.eval("file mkdir /[string repeat d/ 60]");
    try std.testing.expectEqualStrings("1 {error deleting \"/d\": the tree is deeper than 50 levels} {ZTCL TREE DEPTH}", try it.str(try it.eval("list [catch {file delete -force /d} m] $m $::errorCode")));
    try std.testing.expectEqualStrings("1 {error copying \"/d\": the tree is deeper than 50 levels}", try it.str(try it.eval("list [catch {file copy /d /e} m] $m")));
    tcl.filecmd.tree_depth_limit = keep;
}

test "the network policy of socket: allowlist, ranges, ports, and peers" {
    const sock = tcl.sock;
    const sys = tcl.sys;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const lo4 = sys.parseAddr("127.0.0.1").?;
    const lo6 = sys.parseAddr("::1").?;
    const out4 = sys.parseAddr("192.0.2.7").?;
    const out6 = sys.parseAddr("2001:db8::7").?;
    // The default allows only loopback addresses.
    try std.testing.expect(sock.permits(.loopback, lo4, 80, null));
    try std.testing.expect(sock.permits(.loopback, lo6, 80, null));
    try std.testing.expect(sock.permits(.loopback, sys.parseAddr("127.9.9.9").?, 80, null));
    try std.testing.expect(!sock.permits(.loopback, out4, 80, "localhost"));
    try std.testing.expect(!sock.permits(.loopback, out6, 80, null));
    try std.testing.expect(!sock.permits(.loopback, sys.parseAddr("0.0.0.0").?, 80, null));
    try std.testing.expect(sock.permits(.any, out4, 1, null));
    // A list: a range with ports, one address, an IPv6 range, a host.
    const p = (try sock.parsePolicy(a, "allow=192.0.2.0/24:80-90,10.1.2.3,[2001:db8::]/32:443,example.test:8080")).?;
    try std.testing.expect(sock.permits(p, out4, 80, null));
    try std.testing.expect(sock.permits(p, out4, 90, null));
    try std.testing.expect(!sock.permits(p, out4, 91, null));
    try std.testing.expect(!sock.permits(p, sys.parseAddr("192.0.3.7").?, 80, null));
    try std.testing.expect(sock.permits(p, sys.parseAddr("10.1.2.3").?, 5, null));
    try std.testing.expect(!sock.permits(p, sys.parseAddr("10.1.2.4").?, 5, null));
    try std.testing.expect(sock.permits(p, out6, 443, null));
    try std.testing.expect(!sock.permits(p, out6, 80, null));
    try std.testing.expect(!sock.permits(p, sys.parseAddr("2001:db9::7").?, 443, null));
    // A host rule allows the addresses of that name only, and only
    // for a connection that the script made with the name.
    try std.testing.expect(sock.permits(p, sys.parseAddr("203.0.113.5").?, 8080, "Example.Test"));
    try std.testing.expect(!sock.permits(p, sys.parseAddr("203.0.113.5").?, 8080, "other.test"));
    // A pattern `*.SUFFIX` allows each name below SUFFIX, not SUFFIX.
    const w = (try sock.parsePolicy(a, "allow=*.example.test:443")).?;
    try std.testing.expect(sock.permits(w, sys.parseAddr("203.0.113.5").?, 443, "api.Example.test"));
    try std.testing.expect(sock.permits(w, sys.parseAddr("203.0.113.5").?, 443, "a.b.example.test"));
    try std.testing.expect(!sock.permits(w, sys.parseAddr("203.0.113.5").?, 443, "example.test"));
    try std.testing.expect(!sock.permits(w, sys.parseAddr("203.0.113.5").?, 443, "badexample.test"));
    try std.testing.expect(!sock.permits(w, sys.parseAddr("203.0.113.5").?, 80, "api.example.test"));
    try std.testing.expect(!sock.permits(p, sys.parseAddr("203.0.113.5").?, 8080, null));
    try std.testing.expect(!sock.permits(p, lo4, 80, null));
    try std.testing.expect((try sock.parsePolicy(a, "allow=1.2.3.4/40")) == null);
    try std.testing.expect((try sock.parsePolicy(a, "everything")) == null);
    try std.testing.expect(sys.parseAddr("1.2.3") == null);
    try std.testing.expect(sys.parseAddr("1::2::3") == null);
    try std.testing.expect(sys.parseAddr("256.1.1.1") == null);
}

test "Windows sockets keep the rules of sys.zig" {
    if (@import("builtin").os.tag != .windows or !tcl.sys.supported) return error.SkipZigTest;
    const sys = tcl.sys;
    const a = std.testing.allocator;
    const v4: sys.Addr = sys.parseAddr("127.0.0.1").?;
    const srv = sys.listenAt(v4, false).fd;
    defer sys.close(srv);
    try std.testing.expect(!sys.win.inheritable(srv));
    var to = sys.sockName(srv).?;
    to.bytes = v4.bytes;
    const client = sys.connectTo(to, null, true).fd;
    defer sys.close(client);
    try std.testing.expect(!sys.win.inheritable(client));
    var wants = [_]sys.Want{.{ .fd = srv, .read = true }};
    sys.poll(a, &wants, 5000);
    try std.testing.expect(wants[0].can_read);
    const got = sys.accept(srv).?;
    defer sys.close(got.fd);
    try std.testing.expect(!sys.win.inheritable(got.fd));
    try std.testing.expectEqual(sys.sockName(client).?.port, got.peer.port);
    try std.testing.expectEqual(to.port, sys.peerName(client).?.port);
    try std.testing.expectEqual(@as(usize, 2), sys.write(client, "hi").n);
    wants = .{.{ .fd = got.fd, .read = true }};
    sys.poll(a, &wants, 5000);
    try std.testing.expect(wants[0].can_read);
    var buf: [8]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 2), sys.read(got.fd, &buf).n);
    try std.testing.expectEqualStrings("hi", buf[0..2]);
    // With no data, a socket that does not block gives `.again`.
    sys.setBlocking(got.fd, false);
    try std.testing.expect(sys.read(got.fd, &buf) == .again);
    sys.setBlocking(got.fd, true);
    try std.testing.expect(sys.seek(got.fd, 0, 0) == .err);
    // A closed peer is ready, and its read is the end of the data.
    sys.shutdown(client, 1);
    wants = .{.{ .fd = got.fd, .read = true }};
    sys.poll(a, &wants, 5000);
    try std.testing.expect(wants[0].can_read);
    try std.testing.expectEqual(@as(usize, 0), sys.read(got.fd, &buf).n);
    // An IPv6 socket has no IPv4 side, on a machine with IPv6.
    switch (sys.listenAt(sys.parseAddr("::1").?, false)) {
        .fd => |six| {
            defer sys.close(six);
            try std.testing.expect(sys.win.v6Only(six));
        },
        .err => {},
    }
    // A failed connect that does not wait reports once.
    const gone = sys.listenAt(v4, false).fd;
    var closed = sys.sockName(gone).?;
    closed.bytes = v4.bytes;
    sys.close(gone);
    const late = sys.connectTo(closed, null, false).fd;
    defer sys.close(late);
    wants = .{.{ .fd = late, .write = true }};
    sys.poll(a, &wants, 10000);
    try std.testing.expect(wants[0].can_write);
    try std.testing.expectEqualStrings("ECONNREFUSED", sys.connectError(late).?.name);
    try std.testing.expect(sys.connectError(late) == null);
    // That socket has no peer, so a read is an error.
    try std.testing.expectEqualStrings("ENOTCONN", sys.read(late, &buf).err.name);
}

test "socket refuses a blocked address and closes a blocked peer" {
    if (!tcl.sys.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.event) | @backingInt(cap.socket) | @backingInt(cap.interp));
    testkit.clock = 0;
    testkit.fakeEvents(&it);
    // macOS has no 127.0.0.2 without an alias on the loopback device.
    if (@import("builtin").os.tag != .linux) {
        it.hosts.net = (try tcl.sock.parsePolicy(it.alloc(), "allow=127.0.0.1")).?;
        try std.testing.expectEqualStrings("1 1", try it.str(try it.eval("list [catch {socket ::1 9}] [catch {socket -server x -myaddr ::1 0}]")));
        try std.testing.expectEqualStrings("ZTCL NET DENIED", try it.str(try it.eval("catch {socket ::1 9}; set errorCode")));
        _ = try it.eval(
            \\set got none
            \\set srv [socket -server {apply {{s a p} {set ::got $a; close $s}}} -myaddr 127.0.0.1 0]
            \\set c [socket 127.0.0.1 [lindex [fconfigure $srv -sockname] 2]]
        );
        // The policy no longer has the peer, so the server closes it and
        // the accept command does not run.
        it.hosts.net = (try tcl.sock.parsePolicy(it.alloc(), "allow=::1")).?;
        const mac_script =
            \\fconfigure $c -blocking 0
            \\set n 0
            \\while {![eof $c] && [incr n] < 20000} {update; read $c}
            \\set end [eof $c]
            \\close $c; close $srv
            \\list $got $end
        ;
        try std.testing.expectEqualStrings("none 1", try it.str(try it.eval(mac_script)));
        return;
    }
    // The list allows the address 127.0.0.2 and no other address. A
    // name that gives another address is refused: `localhost` gives
    // 127.0.0.1 and ::1.
    it.hosts.net = (try tcl.sock.parsePolicy(it.alloc(), "allow=127.0.0.2")).?;
    try std.testing.expectEqualStrings("1 1 1", try it.str(try it.eval("list [catch {socket localhost 9}] [catch {socket 127.0.0.1 9}] [catch {socket -server x -myaddr 127.0.0.1 0}]")));
    try std.testing.expectEqualStrings("ZTCL NET DENIED", try it.str(try it.eval("catch {socket localhost 9}; set errorCode")));
    // A child has the same policy.
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("interp create c; c eval {catch {socket 127.0.0.1 9}}")));
    // The server listens on the allowed address. The peer of the
    // connection is 127.0.0.1, so the server closes it and the accept
    // command does not run.
    const script =
        \\set got none
        \\set srv [socket -server {apply {{s a p} {set ::got $a; close $s}}} -myaddr 127.0.0.2 0]
        \\set c [socket 127.0.0.2 [lindex [fconfigure $srv -sockname] 2]]
        \\update
        \\set end [read $c]
        \\close $c; close $srv
        \\list $got [string length $end]
    ;
    try std.testing.expectEqualStrings("none 0", try it.str(try it.eval(script)));
}

// ---- The collector ----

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

test "a compare keeps the text of each string that looks like a number" {
    for ([_][]const u8{ "0", "-0", "+1", "007", "0x10", "0b1", " 1", "1 ", "1e3", "1.0", "9223372036854775807", "-9223372036854775808", "9223372036854775808", "-9223372036854775809" }) |text| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        const q = try std.fmt.allocPrint(std.testing.allocator, "proc f {{x}} {{ if {{$x < 5}} {{ set r 1 }} else {{ set r 0 }}; if {{$x == 5}} {{ incr r }}; return [list $x [string length $x] [string is integer -strict $x] [string is wideinteger -strict $x] [catch {{incr x 0}}]] }}; f {{{s}}}", .{text});
        defer std.testing.allocator.free(q);
        const got = try it.str(try it.eval(q));
        var chk: tcl.Interp = undefined;
        try chk.init(std.testing.allocator);
        defer chk.deinit();
        const list = try chk.list(.{ .str = got });
        try std.testing.expectEqualStrings(text, try chk.str(list[0]));
        try std.testing.expectEqual(@as(i64, @intCast(text.len)), try std.fmt.parseInt(i64, try chk.str(list[1]), 10));
    }
}

test "arithmetic keeps the text of each string that looks like a double" {
    // In 9.1, a cell with the canonical text of a double becomes the
    // double on its first use as a number. Each other form stays text,
    // and each form stays text in 8.6, where tcl_precision can change
    // later what a double prints as.
    for ([_]tcl.interp.TclVersion{ .v9_1, .v8_6 }) |ver| {
        for ([_][]const u8{ "2.5", "-0.5", "0.1", "1e+20", "1.0", "100.0", "2.50", "1e3", ".5", "5.", "+2.5", " 2.5", "2.5 ", "1E3", "-0.0", "00.5", "1e20", "0.30000000000000004", "123456789.125" }) |text| {
            var it: tcl.Interp = undefined;
            try it.init(std.testing.allocator);
            defer it.deinit();
            try it.setTclVersion(ver);
            const q = try std.fmt.allocPrint(std.testing.allocator, "proc f {{x}} {{ set y 1.5; set r 0.0; for {{set i 0}} {{$i < 3}} {{incr i}} {{ set r [expr {{$x * $y}}] }}; return [list $x [string length $x] [expr {{$r == $x * 1.5}}]] }}; f {{{s}}}", .{text});
            defer std.testing.allocator.free(q);
            const got = try it.str(try it.eval(q));
            var chk: tcl.Interp = undefined;
            try chk.init(std.testing.allocator);
            defer chk.deinit();
            const list = try chk.list(.{ .str = got });
            try std.testing.expectEqualStrings(text, try chk.str(list[0]));
            try std.testing.expectEqual(@as(i64, @intCast(text.len)), try std.fmt.parseInt(i64, try chk.str(list[1]), 10));
            try std.testing.expectEqualStrings("1", try chk.str(list[2]));
        }
    }
    {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(.v8_6);
        try std.testing.expectEqualStrings("0.1", try it.str(try it.eval("proc f {x} { set y [expr {$x * 2}]; set ::tcl_precision 17; return $x }; f 0.1")));
    }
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

test "a trace on an element link acts on the element, as in tclsh" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.event));
    testkit.fakeEvents(&it);
    _ = try it.eval(
        \\proc t {args} {lappend ::log $args}
        \\array set a {k 1 m 5}
        \\upvar #0 a(k) e
        \\trace add variable e write t
        \\set e 2
        \\lappend out $a(k) $e
        \\set a(k) 3
        \\lappend out $a(k) $e [trace info variable e] [trace info variable a(k)] [trace info variable a] $log
        \\set log {}
        \\trace remove variable e write t
        \\set e 4
        \\lappend out [llength $log] $a(k)
        \\proc p {} {upvar #0 a(k) x; trace add variable x {read write} t; set x 7; set y $x; trace remove variable x {read write} t; return $y}
        \\lappend out [p] $a(k) $log
        \\set log {}
        \\trace add variable e unset t
        \\unset e
        \\lappend out [info exists a(k)] $log
        \\after 0 {set f 42}
        \\array set b {q 1}
        \\upvar #0 b(q) f
        \\vwait f
        \\lappend out $b(q) $f
    );
    // The output of tclsh 8.6.16 for the same script.
    try std.testing.expectEqualStrings(
        \\2 2 3 3 {{write t}} {{write t}} {} {{e {} write} {a k write}} 0 4 7 7 {{x {} write} {x {} read}} 0 {{e {} unset}} 42 42
    , try it.str(try it.eval("set out")));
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

/// Runs `setup`, then the dropped form of `lset` on `name`, then `check`.
fn dropCheck(setup: []const u8, name: []const u8, index: []const u8, v: []const u8, script: []const u8, want: []const u8) !void {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = 1_000_000;
    _ = try it.eval(setup);
    const cell = (try it.findVar(it.frame, name, false)).?;
    try std.testing.expect(try tcl.more.lsetOwned(&it, cell, .{ .str = index }, .{ .str = v }));
    try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
}

test "lset in place leaves a shared list alone" {
    try dropCheck("set a {1 2 3}; set b $a", "a", "0", "9", "list $a $b", "{9 2 3} {1 2 3}");
    // A result of the general command keeps its value.
    try check(&.{
        .{ "set a {1 2 3}; set b [lset a 0 9]; lset a 1 8; list $a $b", "{9 8 3} {9 2 3}" },
        .{ "set a {1 2 3}; set b $a; lset a 0 9; list $a $b", "{9 2 3} {1 2 3}" },
        .{ "set a {1 2 3}; lset a end 7; lset a end-1 6; lset a {0} 5", "5 6 7" },
        .{ "set a {a b}; lset a 2 c", "a b c" },
        .{ "set a {a b}; catch {lset a 3 c} m; set m", "list index out of range" },
    });
}

test "a second dropped lset writes in place" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = 1_000_000;
    _ = try it.eval("set a [lrepeat 100 0]");
    const cell = (try it.findVar(it.frame, "a", false)).?;
    try std.testing.expect(try tcl.more.lsetOwned(&it, cell, .{ .int = 3 }, .{ .int = 5 }));
    const buf = cell.v.owned.list.obj.buf.ptr;
    const used = it.memUsed();
    for (0..1000) |i| try std.testing.expect(try tcl.more.lsetOwned(&it, cell, .{ .int = 4 }, .{ .int = @intCast(i) }));
    try std.testing.expectEqual(buf, cell.v.owned.list.obj.buf.ptr);
    try std.testing.expectEqual(used, it.memUsed());
    // A general read ends the ownership. An inline lindex peeks at the
    // cell and keeps it (#1716), so the read is a copy to a variable.
    try std.testing.expectEqualStrings("999", try it.str(try it.eval("set b $a; lindex $b 4")));
    try std.testing.expect(cell.v == .val);
}

// ---- switch as bytecode ----

// ---- lassign and lset as bytecode ----

// ---- base64 ----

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

comptime {
    _ = @import("thread_tests.zig");
    _ = @import("launch_tests.zig");
    _ = @import("vm_tests.zig");
    _ = @import("isolate_tests.zig");
    _ = @import("gc_tests.zig");
    _ = @import("cmdvalue_tests.zig");
    _ = @import("numscan_tests.zig");
    _ = @import("testkit.zig");
    _ = @import("observe_tests.zig");
    if (@import("builtin").os.tag == .windows) _ = @import("localsock_windows.zig");
    _ = @import("tui/cmd_tests.zig");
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

test "with a root, a HOME in the root folder is ~ in the jail" {
    // tclsh finds the folder of HOME, so the host path of the root as
    // HOME names the root (#2431). Each OS.
    var host: tcl.Interp = undefined;
    try host.init(std.testing.allocator);
    defer host.deinit();
    try tcl.fsroot.setHost(&host);
    try host.allow(@backingInt(tcl.interp.Capability.file));
    _ = try host.eval("file mkdir .zig-cache/ztcl-home-root/sub");
    const abs = try host.str(try host.eval("file normalize .zig-cache/ztcl-home-root"));
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v8_6);
    try it.allow(@backingInt(tcl.interp.Capability.file) | @backingInt(tcl.interp.Capability.env));
    try tcl.fsroot.setRoot(&it, abs);
    _ = try it.setVar("::env(HOME)", .{ .str = abs });
    try std.testing.expectEqualStrings("1 1", try it.str(try it.eval("list [file isdirectory ~] [file isdirectory ~/sub]")));
    try std.testing.expectEqualStrings(
        "error copying \"~\" to \"this/file/doesnt/exist\": no such file or directory",
        try it.str(try it.eval("catch {file copy ~ [file join this file doesnt exist]} m; set m")),
    );
    _ = try host.eval("file delete -force .zig-cache/ztcl-home-root");
}

test "format: the fast %f gives the digits of the exact path" {
    const fmt_mod = @import("format.zig");
    var rng = std.Random.DefaultPrng.init(0x5eed);
    const r = rng.random();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buf: [72]u8 = undefined;
    var fast: usize = 0;
    var i: usize = 0;
    while (i < 200_000) : (i += 1) {
        const prec = r.uintLessThan(usize, 10);
        // Values of each scale, and values on a grid of halves, where
        // the ties are.
        const x: f64 = switch (r.uintLessThan(u8, 4)) {
            0 => r.float(f64) * 100,
            1 => r.float(f64) * 1e12,
            2 => @as(f64, @floatFromInt(r.uintLessThan(u64, 1_000_000))) / std.math.pow(f64, 10, @floatFromInt(prec + 1)),
            else => @as(f64, @floatFromInt(r.uintLessThan(u64, 1_000_000))) / 8.0,
        };
        _ = arena.reset(.retain_capacity);
        const a = arena.allocator();
        const slow = try fmt_mod.formatFloat(a, x, 'f', prec, false);
        if (fmt_mod.fastFixed(&buf, x, prec)) |got| {
            fast += 1;
            std.testing.expectEqualStrings(slow, got) catch |e| {
                std.debug.print("x={e} prec={d}\n", .{ x, prec });
                return e;
            };
        }
    }
    // Most values take the fast path.
    try std.testing.expect(fast > 150_000);
}

test "exec -encoding: the output in an encoding in Tcl 9.1, a bad option in Tcl 8.6" {
    if (!tcl.proc.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try it.allow(@backingInt(tcl.interp.Capability.exec) | @backingInt(tcl.interp.Capability.channels));
    try std.testing.expectEqualStrings("1 4", try it.str(try it.eval("set r [exec -encoding iso8859-1 /bin/sh -c {printf 'caf\\351'}]; list [expr {$r eq \"caf\\u00e9\"}] [string length $r]")));
    try std.testing.expectEqualStrings("1 {unknown encoding \"nosuch\"} {No value given for option -encoding}", try it.str(try it.eval("list [catch {exec -encoding nosuch /bin/true} m] $m [lindex [list [catch {exec -encoding} m2] $m2] 1]")));
    try it.setTclVersion(.v8_6);
    try std.testing.expectError(error.TclError, it.eval("exec -encoding utf-8 /bin/true"));
    try std.testing.expectEqualStrings("bad option \"-encoding\": must be -ignorestderr, -keepnewline, or --", try it.str(it.result));
}

test "exec -vm needs the vm capability, and open |-vm too" {
    if (!tcl.proc.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.exec) | @backingInt(cap.channels));
    try std.testing.expectError(error.TclError, it.eval("exec -vm vm1 /bin/true"));
    try std.testing.expectEqualStrings("exec -vm and -isolation vm need the vm capability", try it.str(it.result));
    try std.testing.expectError(error.TclError, it.eval("open {|-vm vm1 /bin/true}"));
    try std.testing.expectEqualStrings("exec -vm and -isolation vm need the vm capability", try it.str(it.result));
    try std.testing.expectError(error.TclError, it.eval("exec -vm"));
    try std.testing.expectError(error.TclError, it.eval("exec -isolation vm /bin/true"));
    try std.testing.expectEqualStrings("exec -vm and -isolation vm need the vm capability", try it.str(it.result));
    try std.testing.expectError(error.TclError, it.eval("exec -memory 64 /bin/true"));
    try std.testing.expectEqualStrings("option \"-memory\" needs -isolation vm", try it.str(it.result));
    try std.testing.expectError(error.TclError, it.eval("exec -isolation cloud /bin/true"));
    try std.testing.expectEqualStrings("bad isolation \"cloud\": must be none or vm", try it.str(it.result));
    try std.testing.expectEqualStrings("x", try it.str(try it.eval("exec -isolation none /bin/echo x")));
    try std.testing.expectError(error.TclError, it.eval("exec -bogus true"));
    try std.testing.expectEqualStrings("bad option \"-bogus\": must be -ignorestderr, -keepnewline, or --", try it.str(it.result));
}

test "on Windows in host mode, open and the redirections of exec give NUL the null device" {
    if (@import("builtin").os.tag != .windows) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.exec));
    try tcl.fsroot.setHost(&it);
    try std.testing.expectEqualStrings("{} 1", try it.str(try it.eval("set f [open NUL w]; puts $f x; close $f; set f [open nul r]; set r [list [read $f] [eof $f]]; close $f; set r")));
    try std.testing.expectEqualStrings("", try it.str(try it.eval("exec cmd /c echo x >NUL 2>NUL")));
}

test "file in host mode on Windows: the separator, the native names, the drives, and the file system of the host" {
    if (@import("builtin").os.tag != .windows) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setHost(&it);
    try std.testing.expectEqualStrings("absolute volumerelative", try it.str(try it.eval("list [file pathtype C:/a] [file pathtype /a]")));
    try std.testing.expectEqualStrings("1 1", try it.str(try it.eval("list [expr {[file separator] eq \"\\\\\"}] [expr {[file nativename C:/a/b] eq \"C:\\\\a\\\\b\"}]")));
    // The drive of the current folder is one of the drives, and it has a
    // file system with a name.
    const drive = try it.str(try it.eval("string range [pwd] 0 2"));
    const vols = try it.str(try it.eval("file volumes"));
    try std.testing.expect(std.mem.indexOf(u8, vols, drive) != null);
    const sys = try it.str(try it.eval("file system [pwd]"));
    try std.testing.expect(std.mem.startsWith(u8, sys, "native ") and !std.mem.eql(u8, sys, "native root"));
    // In a root the drive is the drive of the real root folder, with the
    // path rules of Windows, and `/` with the paths of POSIX.
    try tcl.fsroot.setRoot(&it, ".");
    const want = try std.fmt.allocPrint(std.testing.allocator, "\\,{c}:/,a\\b,native root", .{it.fs.drive});
    defer std.testing.allocator.free(want);
    try std.testing.expectEqualStrings(want, try it.str(try it.eval("join [list [file separator] [file volumes] [file nativename a/b] [file system a]] ,")));
    tcl.fsroot.setWindowsPaths(&it, false);
    try std.testing.expectEqualStrings("/ / a/b {native root}", try it.str(try it.eval("list [file separator] [file volumes] [file nativename a/b] [file system a]")));
}

test "file extension and file rootname of names with dots, as in tclsh" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setRoot(&it, ".");
    try std.testing.expectEqualStrings(".hidden .hidden .b . . . {} .x", try it.str(try it.eval("lmap p {.hidden a/.hidden .a.b .. . foo. a.b/c /.x} {file extension $p}")));
    try std.testing.expectEqualStrings("{} a/ .a . {} foo a.b/c /", try it.str(try it.eval("lmap p {.hidden a/.hidden .a.b .. . foo. a.b/c /.x} {file rootname $p}")));
}

test "file copy and file rename to a file that exists give the message of tclsh" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setRoot(&it, ".zig-cache");
    _ = try it.eval("file delete -force cp; file mkdir cp/d/n.txt; close [open cp/n.txt w]; file copy cp/n.txt cp/m.txt");
    defer _ = it.eval("file delete -force cp") catch {};
    const cases = [_][2][]const u8{
        .{ "file copy cp/n.txt cp/m.txt", "error copying \"cp/n.txt\" to \"cp/m.txt\": file already exists" },
        .{ "file rename cp/n.txt cp/m.txt", "error renaming \"cp/n.txt\" to \"cp/m.txt\": file already exists" },
        .{ "file copy cp/n.txt cp/d", "error copying \"cp/n.txt\" to \"cp/d/n.txt\": file already exists" },
        .{ "file copy cp/n.txt cp/d/", "error copying \"cp/n.txt\" to \"cp/d/n.txt\": file already exists" },
    };
    for (cases) |c| {
        try std.testing.expectError(error.TclError, it.eval(c[0]));
        try std.testing.expectEqualStrings(c[1], try it.str(it.result));
        try std.testing.expectEqualStrings("POSIX EEXIST {file already exists}", try it.str(it.err.code));
    }
}

test "read N counts characters, and a CR LF split by a read or a fill is one line end" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setRoot(&it, ".zig-cache");
    // Lines of each length from 1 to 13 with a character of 2 bytes, and
    // a lone CR at the end. Each count from 1 to 40, and the counts near
    // 4,096, read the file in pieces, with buffers of several sizes, so a
    // CR LF falls at each boundary of a read and of a fill. Each piece
    // before the end has n characters, the last read sets eof, and the
    // pieces join to the text of one whole read.
    try std.testing.expectEqualStrings("", try it.str(try it.eval(crlf_read_script)));
}

const crlf_read_script =
    \\set text ""
    \\for {set i 0} {$i < 120} {incr i} { append text "l[string repeat x [expr {$i % 13}]]é\r\n" }
    \\append text "end\r"
    \\set f [open crlf-read-test.txt w]
    \\fconfigure $f -translation lf -encoding utf-8
    \\puts -nonewline $f $text
    \\close $f
    \\set bad {}
    \\set counts {}
    \\for {set n 1} {$n <= 40} {incr n} { lappend counts $n }
    \\lappend counts 1000 1023 1024 1025 4095 4096 4097
    \\foreach tr {auto crlf} map {{\r\n \n \r \n} {\r\n \n}} {
    \\    set want [string map $map $text]
    \\    foreach size {1 2 3 7 16 4096} {
    \\        foreach n $counts {
    \\            set f [open crlf-read-test.txt r]
    \\            fconfigure $f -translation $tr -encoding utf-8 -buffersize $size
    \\            set got ""
    \\            while {1} {
    \\                set d [read $f $n]
    \\                append got $d
    \\                if {[eof $f]} break
    \\                if {[string length $d] != $n} { lappend bad "$tr $size $n: a read of [string length $d]"; break }
    \\            }
    \\            close $f
    \\            if {$got ne $want} { lappend bad "$tr $size $n: [string length $got] characters, [string length $want] in the text" }
    \\        }
    \\    }
    \\}
    \\file delete crlf-read-test.txt
    \\set bad
;

test "file separator, system, volumes, and tempfile check the count of their arguments" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setRoot(&it, ".zig-cache");
    // The paths of POSIX, on each host: the jail test of Windows has the
    // forms of the path rules of Windows.
    tcl.fsroot.setWindowsPaths(&it, false);
    const cases = [_][2][]const u8{
        .{ "file separator a b", "wrong # args: should be \"file separator ?name?\"" },
        .{ "file system a b c d", "wrong # args: should be \"file system name\"" },
        .{ "file volumes a", "wrong # args: should be \"file volumes\"" },
        .{ "file tempfile a b c", "wrong # args: should be \"file tempfile ?nameVar? ?template?\"" },
    };
    for (cases) |c| {
        try std.testing.expectError(error.TclError, it.eval(c[0]));
        try std.testing.expectEqualStrings(c[1], try it.str(it.result));
        try std.testing.expectEqualStrings("TCL WRONGARGS", try it.str(it.err.code));
    }
    try std.testing.expectEqualStrings("/ /", try it.str(try it.eval("list [file separator] [file separator a]")));
}

test "file stat with no variable: an error in Tcl 8.6, a dictionary in Tcl 9.1" {
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{ "{wrong # args: should be \"file stat name varName\"} {TCL WRONGARGS}", "{could not read \"nope.txt\": no such file or directory} {POSIX ENOENT {no such file or directory}}" }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try it.allow(@backingInt(tcl.interp.Capability.file));
        try tcl.fsroot.setRoot(&it, ".");
        try std.testing.expectEqualStrings(want, try it.str(try it.eval("catch {file stat nope.txt} m o; list $m [dict get $o -errorcode]")));
    }
}

test "chan configure -stat: the data of an open file in Tcl 9.1, an unknown option in Tcl 8.6" {
    const script =
        \\set f [open ztcl-chan-stat.txt w]
        \\fconfigure $f -buffering none
        \\puts -nonewline $f abc
        \\set r [list [catch {fconfigure $f -stat} d]]
        \\if {![lindex $r 0]} {lappend r [dict keys $d] [dict get $d size] [dict get $d type] [dict get [chan configure $f -st] size] [lsearch [fconfigure $f] -stat]}
        \\lappend r [catch {fconfigure $f -nope} m] $m [catch {fconfigure $f -stat 1} m] $m
        \\close $f
        \\file delete ztcl-chan-stat.txt
        \\set r
    ;
    const tail = " 1 {bad option \"-stat\": should be one of -blocking, -buffering, -buffersize, -encoding, -eofchar, -profile, or -translation}";
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "1 1 {bad option \"-nope\": should be one of -blocking, -buffering, -buffersize, -encoding, -eofchar, or -translation} 1 {bad option \"-stat\": should be one of -blocking, -buffering, -buffersize, -encoding, -eofchar, or -translation}",
        "0 {dev ino nlink uid gid size atime mtime ctime mode type} 3 file 3 -1 1 {bad option \"-nope\": should be one of -blocking, -buffering, -buffersize, -encoding, -eofchar, -profile, -translation, or -stat}" ++ tail,
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
        try tcl.fsroot.setRoot(&it, ".");
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "the table of commands keeps each name with its leading :: (#1905)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("proc p {} {}; namespace eval a {proc q {} {}}; rename p ::r");
    // The stored key is the full name, and a lookup takes either form.
    try std.testing.expectEqualStrings("::r", it.commands.fullKey("r").?);
    try std.testing.expectEqualStrings("::a::q", it.commands.fullKey("::a::q").?);
    try std.testing.expectEqualStrings("::set", it.commands.fullKey("set").?);
    try std.testing.expectEqualStrings("a::q", it.commands.getKey("a::q").?);
    try std.testing.expect(it.commands.get("::r") == it.commands.get("r"));
    try std.testing.expect(!it.commands.contains("p"));
    var iter = it.commands.iterator();
    while (iter.next()) |e| try std.testing.expect(!std.mem.startsWith(u8, e.key_ptr.*, "::"));
}

test "a syntax error in eval runs the commands before it, and its trace names the command (#2383)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // parseOld-10.14 of Tcl, and the trace of tclsh 8.6.
    const got = try it.str(try it.eval(
        \\set r [catch {eval "set q 1\nset b \[foo\nputs x"} m]
        \\list $r $m $q $::errorInfo $::errorCode
    ));
    try std.testing.expectEqualStrings(
        \\1 {missing close-bracket} 1 {missing close-bracket
        \\    while executing
        \\"set b ["
        \\    ("eval" body line 2)
        \\    invoked from within
        \\"eval "set q 1\nset b \[foo\nputs x""} NONE
    , got);
}

test "package unknown gets 0- with no version, and a bad code of its script is an error (#2383)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.package));
    // package-3.15 and 3.42 of Tcl 9.1, in an eval as the suite runs
    // them.
    const got = try it.str(try it.eval(
        \\eval {
        \\proc pkgUnknown args {global x; set x $args; package provide [lindex $args 0] 2.0}
        \\package unknown pkgUnknown
        \\package require {a b}
        \\set r [list $x]
        \\package unknown {return ;#}
        \\lappend r [catch {package require foo 1} m] $m
        \\}
    ));
    try std.testing.expectEqualStrings("{{a b} 0-} 1 {bad return code: 2}", got);
}

test "auto_load makes a word command again after a rename to nothing (#2383)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.package));
    // rename-5.1 of Tcl.
    const got = try it.str(try it.eval(
        \\rename tcl_wordBreakBefore {}
        \\list [tcl_wordBreakBefore "ab cd" 4] [info procs tcl_wordBreakBefore]
    ));
    try std.testing.expectEqualStrings("3 tcl_wordBreakBefore", got);
}

test "trace add variable on a missing element stops the searches of its array (#2383)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // set-old-9.10 and 9.11 of Tcl.
    const got = try it.str(try it.eval(
        \\set a(a) 1
        \\set x [array startsearch a]
        \\trace add var a(b) read {}
        \\set r [list [catch {array next a $x} m] $m]
        \\set b(a) 1
        \\set y [array startsearch b]
        \\trace add var b(a) read {}
        \\lappend r [array nextelement b $y]
    ));
    try std.testing.expectEqualStrings("1 {couldn't find search \"s-1-a\"} a", got);
}

test "an alias keeps a wrong # args message whose usage is no list (#2383)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    // safe-11.7 of Tcl 9.1: the usage has two forms with "or" between.
    const got = try it.str(try it.eval(
        \\proc two args {return -code error -errorcode {TCL WRONGARGS} {wrong # args: should be "two a" or "two b"}}
        \\set j [interp create]
        \\interp alias $j t {} two x
        \\list [catch {interp eval $j t} m] $m
    ));
    try std.testing.expectEqualStrings("1 {wrong # args: should be \"two a\" or \"two b\"}", got);
}

test "trace variable, vdelete, and vinfo: present in Tcl 8.6, absent in Tcl 9.1 (TIP 673)" {
    const bad = "1 {bad option \"variable\": must be add, info, or remove} 1 {bad option \"vdelete\": must be add, info, or remove} 1 {bad option \"v\": must be add, info, or remove} 0";
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{ "0 {} 0 {} 1 {bad option \"v\": must be add, info, remove, variable, vdelete, or vinfo} 0", bad }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval("proc t args {}; list [catch {trace variable x w t} m] $m [catch {trace vdelete x w t} m] $m [catch {trace v x} m] $m [catch {trace add variable x write t; trace info variable x; trace remove variable x write t}]")));
    }
}

test "binary scan has the field C in Tcl 9.1 only (TIP 586)" {
    const script =
        \\set r {}
        \\foreach s {
        \\    {list [binary scan "abc def \x00  " C* v] $v}
        \\    {list [binary scan "abc\x00ghiXY" C7a2 v w] $v $w}
        \\    {list [binary scan "abc" C v] $v}
        \\    {list [binary scan "\x00bc" C3 v] $v}
        \\    {list [binary scan "ab" C3 v]}
        \\    {binary format C abc}
        \\} {
        \\    catch $s m
        \\    lappend r $m
        \\}
        \\join $r |
    ;
    const bad = "bad field specifier \"C\"";
    const old = bad ++ "|" ++ bad ++ "|" ++ bad ++ "|" ++ bad ++ "|" ++ bad ++ "|" ++ bad;
    const new = "1 {abc def }|2 abc XY|1 a|1 {}|0|" ++ bad;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{ old, new }) |v, w| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(w, try it.str(try it.eval(script)));
    }
}

test "binary scan checks the characters of one long string one time in Tcl 9.1" {
    const more = @import("more.zig");
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    // zlib and binary format keep the low byte of a character. The byte
    // form that they leave does not hide the error of binary scan.
    try std.testing.expectEqualStrings(
        "300 1 {expected code point values below 0xff but value at byte offset 299 was 0x100} 1 233",
        try it.str(try it.eval(
            \\set wide [string repeat \u00e9 299]\u0100
            \\set r [string length [binary format a* $wide]]
            \\lappend r [catch {binary scan $wide cu v} m] $m
            \\set s [string repeat \u00e9 300]
            \\lappend r [binary scan $s @299cu v] $v
        )),
    );
    // Another check of the characters finds the character above U+00FF.
    // The second call reads only the entry, so it does not find it.
    const s = try it.str(try it.eval("set wide"));
    const fresh: tcl.Value = .{ .str = s };
    try std.testing.expectError(error.TclError, more.bytesStrict(&it, fresh));
    it.heap.bytes_of = @splat(.{});
    it.heap.putBytes(s, "abc", false);
    try std.testing.expectEqualStrings("abc", try more.bytesStrict(&it, fresh));
}

test "format %llu is an error in Tcl 8.6, and wide values keep 64 bits (#1691)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v8_6);
    const script =
        \\set r {}
        \\foreach s {
        \\    {format %d 2147483648} {format %d -2147483649} {format %x 4294967296}
        \\    {format %u -1} {format %o 4294967296} {format %llu 5} {format %llx 4294967296}
        \\} {
        \\    catch $s m
        \\    lappend r $m
        \\}
        \\join $r |
    ;
    try std.testing.expectEqualStrings(
        "2147483648|-2147483649|100000000|18446744073709551615|40000000000|unsigned bignum format is invalid|100000000",
        try it.str(try it.eval(script)),
    );
}

test "tcl_platform has fixed values in the sandbox and real values after hostplatform.set (#1692)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try std.testing.expectEqualStrings("ztcl", try it.str(try it.eval("set tcl_platform(os)")));
    try std.testing.expectEqualStrings("0", try it.str(try it.eval("set tcl_platform(osVersion)")));
    try std.testing.expectEqualStrings("", try it.str(try it.eval("info nameofexecutable")));
    try tcl.hostplatform.set(&it, "me");
    try std.testing.expect(!std.mem.eql(u8, "ztcl", try it.str(try it.eval("set tcl_platform(os)"))));
    // On Linux the name comes from /etc/passwd, as in tclsh, and not
    // from the name that the caller read from $USER.
    const want = try tcl.hostplatform.userName(&it, "me");
    try std.testing.expectEqualStrings(want, try it.str(try it.eval("set tcl_platform(user)")));
}

test "format and scan keep 32 bits with no size in Tcl 9.1 only (TIP 697)" {
    const script =
        \\set r {}
        \\foreach s {
        \\    {format {%x %d %u %o} -1 7810179016327718216 -1 -1}
        \\    {format {%lx %ld %llx %Ld %hx} -1 7810179016327718216 -1 100000000000000000000 -1}
        \\    {format {%08x %#x %5d} 0xaaaaaaaaab -1 4294967297}
        \\    {format {%zd %td %jd %qd} 8589934592 8589934592 8589934592 8589934592}
        \\    {scan {ffffffffffffffff 4294967280 4294967280 -1} {%x %d %u %u}}
        \\    {scan {20000000000000000000 20000000000000000000 20000000000000000000 20000000000000000000} {%d %ld %lld %Ld}}
        \\    {scan {-5 -5000000000 8589934592 12} {%d %d %ld %hd}}
        \\    {scan {42 43 44 8589934592} {%jd %qd %zd %td}}
        \\    {scan 207698809136909011942886895 %llu}
        \\    {scan -207698809136909011942886895 %llu}
        \\} {
        \\    catch $s m
        \\    lappend r $m
        \\}
        \\join $r |
    ;
    const want = [_][]const u8{
        "ffffffffffffffff 7810179016327718216 18446744073709551615 1777777777777777777777|bad field specifier \"L\"|aaaaaaaaab 0xffffffffffffffff 4294967297|bad field specifier \"z\"|-1 4294967280 4294967280 18446744073709551615|9223372036854775807 9223372036854775807 20000000000000000000 9223372036854775807|-5 -5000000000 8589934592 12|bad scan conversion character \"j\"|unsigned bignum scans are invalid|unsigned bignum scans are invalid",
        "ffffffff 1819043144 4294967295 37777777777|ffffffffffffffff 7810179016327718216 -1 100000000000000000000 ffff|aaaaaaab 0xffffffff     1|8589934592 8589934592 8589934592 8589934592|-1 -16 18446744073709551600 18446744073709551615|2147483647 9223372036854775807 20000000000000000000 20000000000000000000|-5 -2147483648 8589934592 12|42 43 44 8589934592|207698809136909011942886895|unsigned bignum scans are invalid",
    };
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, want) |v, w| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(w, try it.str(try it.eval(script)));
    }
}

test "subst has the options that turn a substitution on in Tcl 9.1 only (TIP 712)" {
    const script =
        \\set x 123
        \\set r {}
        \\foreach o {-backslashes -commands -variables {-commands -variables} {-ba -co -va} {-backslashes -novariables} -no -bogus -nocommands} {
        \\    catch {subst {*}$o {$x [expr {1 + 2}] \x41}} m
        \\    lappend r $m
        \\}
        \\catch {subst} m
        \\lappend r $m
        \\join $r |
    ;
    const want = [_][]const u8{
        "bad option \"-backslashes\": must be -nobackslashes, -nocommands, or -novariables|bad option \"-commands\": must be -nobackslashes, -nocommands, or -novariables|bad option \"-variables\": must be -nobackslashes, -nocommands, or -novariables|bad option \"-commands\": must be -nobackslashes, -nocommands, or -novariables|bad option \"-ba\": must be -nobackslashes, -nocommands, or -novariables|bad option \"-backslashes\": must be -nobackslashes, -nocommands, or -novariables|ambiguous option \"-no\": must be -nobackslashes, -nocommands, or -novariables|bad option \"-bogus\": must be -nobackslashes, -nocommands, or -novariables|123 [expr {1 + 2}] A|wrong # args: should be \"subst ?-nobackslashes? ?-nocommands? ?-novariables? string\"",
        "$x [expr {1 + 2}] A|$x 3 \\x41|123 [expr {1 + 2}] \\x41|123 3 \\x41|123 3 A|cannot combine positive and negative options|ambiguous option \"-no\": must be -backslashes, -commands, -variables, -nobackslashes, -nocommands, or -novariables|bad option \"-bogus\": must be -backslashes, -commands, -variables, -nobackslashes, -nocommands, or -novariables|123 [expr {1 + 2}] A|wrong # args: should be \"subst ?-backslashes? ?-commands? ?-variables? ?-nobackslashes? ?-nocommands? ?-novariables? string\"",
    };
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, want) |v, w| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(w, try it.str(try it.eval(script)));
    }
}

test "regsub -command runs a command prefix for each match in Tcl 9.1 only (TIP 463)" {
    const script =
        \\set r {}
        \\foreach s {
        \\    {regsub -command {.x.} abcxdefxghi {string length}}
        \\    {regsub -command -all {(.)(.)} abcdef {list ,}}
        \\    {set n 0; regsub -all -command {(?=.)} abcde {apply {args {incr ::n}}}}
        \\    {regsub -all -command {\d+} {1 22 333} {apply {d {expr {$d * 2}}}} v; list $v}
        \\    {regsub -command {(b)|(c)} xcx list}
        \\    {regsub -command {.x.} abcxdef error}
        \\    {regsub -command . abc {}}
        \\    {regsub -command . abc "def \{ghi"}
        \\    {set s {list (.+)}; regsub -command $s {list list} $s}
        \\    {regsub -gorp a b c}
        \\} {
        \\    catch $s m
        \\    lappend r $m
        \\}
        \\join $r |
    ;
    const bad = "bad option \"-command\": must be -all, -nocase, -expanded, -line, -linestop, -lineanchor, -start, or --";
    const b3 = bad ++ "|" ++ bad ++ "|" ++ bad ++ "|";
    const old = b3 ++ b3 ++ b3 ++ "bad option \"-gorp\": must be -all, -nocase, -expanded, -line, -linestop, -lineanchor, -start, or --";
    const new = "ab3efxghi|, ab a b, cd c d, ef e f|1a2b3c4d5e|{2 44 666}|xc {} cx|cxd|command prefix must be a list of at least one element|unmatched open brace in list|(.+) {list list} list|bad option \"-gorp\": must be -all, -command, -expanded, -line, -linestop, -lineanchor, -nocase, -start, or --";
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{ old, new }) |v, w| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(w, try it.str(try it.eval(script)));
    }
}

test "Tcl 9.1: the error codes of const and trace, and an index outside 64 bits" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    const cases = [_][2][]const u8{
        .{ "const X 1; set X 5", "TCL WRITE VARNAME" },
        .{ "incr X", "TCL WRITE CONST" },
        .{ "unset X", "TCL UNSET CONST" },
        .{ "const A(a) 1", "TCL LOOKUP CONST" },
        .{ "trace variable x w foo", "TCL LOOKUP INDEX option variable" },
        .{ "trace bogus", "TCL LOOKUP INDEX option bogus" },
    };
    for (cases) |c| {
        const script = try std.fmt.allocPrint(std.testing.allocator, "catch {{{s}}} m o; dict get $o -errorcode", .{c[0]});
        defer std.testing.allocator.free(script);
        try std.testing.expectEqualStrings(c[1], try it.str(try it.eval(script)));
    }
    try std.testing.expectEqualStrings("{} {} {a b c} {}", try it.str(try it.eval("list [lindex {a b c} 18446744073709551616] [string index abc 99999999999999999999] [lrange {a b c} 0 18446744073709551616] [lindex {a b c} end-18446744073709551616]")));
}

test "format: an integer above 64 bits in base 8, and the prefix of the alternate form" {
    const script = "list [format %llo 18446744073709551616] [format %llo 123456789012345678901234567890] [format %#llx -18446744073709551617] [format %#llo -5] [format %#o 8] [format %#X 255] [format %#x 0] [catch {format %Ld 5}]";
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "2000000000000000000000 143564417755415637016711617605322 -0x10000000000000001 -05 010 0XFF 0x0 1",
        "2000000000000000000000 143564417755415637016711617605322 -0x10000000000000001 -0o5 0o10 0xFF 0 0",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "format: %e and %g round by the exact value of the double (#2599)" {
    const script =
        \\set r {}
        \\foreach {f x} {
        \\    %g 4682.125 %.3g 52.55 %.2e 1.125 %.0e 25 %.1e 0.125 %.1e 2.25 %.3g 5.425 %.4g 259.25
        \\    %.2e 518.5 %.2e 519.5 %.0e 35 %.1g 0.95 %.3E 9.9995 %.4g 99995 %.2g 99.5 %#.3g 2.0
        \\    %.14g 0.1 %.15g 1e23 %.17g 0.1 %.3g 5e-324 %#.0e 25 %#.0f 2.5 %.1f 0.25 %.0f 0.5 %g 0
        \\} {
        \\    lappend r [format $f $x]
        \\}
        \\join $r
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "4682.12 52.5 1.12e+00 2e+01 1.2e-01 2.2e+00 5.42 259.2 5.18e+02 5.20e+02 4e+01 0.9 9.999E+00 1e+05 1e+02 2.00 0.1 1e+23 0.10000000000000001 4.94e-324 2.e+01 2. 0.2 0 0",
        "4682.12 52.5 1.12e+00 2e+01 1.2e-01 2.2e+00 5.42 259.2 5.18e+02 5.20e+02 4e+01 0.9 9.999E+00 1e+05 1e+02 2.00 0.1 1e+23 0.10000000000000001 4.94e-324 2.e+01 2. 0.2 0 0",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "format: a precision above 300 digits (#2599)" {
    const script =
        \\set r {}
        \\foreach {f x} {%.400f 1.0 %.1200f 5e-324 %.1200e 1.5 %#.1200g 2.5 %.1200g 0.1 %.5000f 1e300 %.2000000d 1 %.0f 1e300 %.1200s ab %1300.1200f| -1} {
        \\    set s [format $f $x]
        \\    lappend r [string length $s],[string length [string trimright $s 0]],[string range $s end-3 end]
        \\}
        \\lappend r [string range [format %.330f 5e-324] end-7 end]
        \\join $r
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "402,2,0000 1202,1076,0000 1206,1204,e+00 1201,3,0000 57,57,5625 5302,302,0000 2000000,2000000,0001 301,300,0160 2,2,ab 1301,1301,000| 04940656",
        "402,2,0000 1202,1076,0000 1206,1204,e+00 1201,3,0000 57,57,5625 5302,302,0000 2000000,2000000,0001 301,300,0160 2,2,ab 1301,1301,000| 04940656",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "format: a large width or precision stops at the limits (#2599)" {
    for ([_][]const u8{ "%.2000000000f", "%.2000000000d", "%.2000000000e", "%#.2000000000g", "%2000000000s" }) |f| {
        var buf: [64]u8 = undefined;
        // Above the most characters of a value.
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(.v9_1);
        it.gc.on = false;
        it.mem_limit = 8 << 20;
        try std.testing.expectError(error.TclError, it.eval(try std.fmt.bufPrint(&buf, "format {s} 1", .{f})));
        try std.testing.expectEqualStrings("max size for a Tcl value exceeded", try it.str(it.result));
        // A count of more than 32 bits, in the format and in a `*`: a
        // `usize` of a 32-bit target does not hold it.
        const at = std.mem.indexOf(u8, f, "2000000000").?;
        for ([_][2][]const u8{ .{ "99999999999", "" }, .{ "4294967296", "" }, .{ "*", "4294967296" } }) |c| {
            const big = try std.fmt.bufPrint(&buf, "format {s}{s}{s} {s} 1", .{ f[0..at], c[0], f[at + 10 ..], c[1] });
            try std.testing.expectError(error.TclError, it.eval(big));
            try std.testing.expectEqualStrings("max size for a Tcl value exceeded", try it.str(it.result));
        }
        // One digit less stops at the memory limit, before the allocation.
        const script = try std.fmt.bufPrint(&buf, "format {s}200000000{s} 1", .{ f[0..at], f[at + 10 ..] });
        try std.testing.expectError(error.TclError, it.eval(script));
        try std.testing.expectEqualStrings("the script used too much memory", try it.str(it.result));
        try std.testing.expect(it.counter.mem_peak <= 2 * it.mem_limit);
        // Each 4,096 bytes of padding use a compute unit.
        it.compute_limit = 1000;
        try std.testing.expectError(error.TclError, it.eval(script));
        try std.testing.expectEqualStrings("compute limit reached", try it.str(it.result));
        it.compute_limit = 1000;
        _ = try it.eval("format {%.2000000s %.2000000g} a 1.5");
    }
}

test "format: the sign flags and the prefix with the size ll (#2599)" {
    const script =
        \\set r {}
        \\foreach f {%+llx {% llo} %+llb %+#llX %#llo {%+ #llx} %#llx %+08llx %#lld %+lld {% #.4lld} %+llu %#llu {% #010llu} %+x %#u} {
        \\    foreach v {65536 0 -5 99999999999999999999 -99999999999999999999} {
        \\        if {[catch {format $f| $v} m]} {set m $v:[string index $m 0]}
        \\        lappend r $m
        \\    }
        \\}
        \\join $r
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "+10000| +0| -5| +56bc75e2d630fffff| -56bc75e2d630fffff|  200000|  0| -5|  12657072742654303777777| -12657072742654303777777| +10000000000000000| +0| -101| +1010110101111000111010111100010110101100011000011111111111111111111| -1010110101111000111010111100010110101100011000011111111111111111111| +0X10000| +0X0| -0X5| +0X56BC75E2D630FFFFF| -0X56BC75E2D630FFFFF| 0200000| 0| -05| 012657072742654303777777| -012657072742654303777777| +0x10000| +0x0| -0x5| +0x56bc75e2d630fffff| -0x56bc75e2d630fffff| 0x10000| 0x0| -0x5| 0x56bc75e2d630fffff| -0x56bc75e2d630fffff| +0010000| +0000000| -0000005| +56bc75e2d630fffff| -56bc75e2d630fffff| 65536| 0| -5| 99999999999999999999| -99999999999999999999| +65536| +0| -5| +99999999999999999999| -99999999999999999999|  65536|  0000| -0005|  99999999999999999999| -99999999999999999999| 65536:u 0:u -5:u 99999999999999999999:u -99999999999999999999:u 65536:u 0:u -5:u 99999999999999999999:u -99999999999999999999:u 65536:u 0:u -5:u 99999999999999999999:u -99999999999999999999:u 10000| 0| fffffffffffffffb| 6bc75e2d630fffff| 9438a1d29cf00001| 65536| 0| 18446744073709551611| 7766279631452241919| 10680464442257309697|",
        "+10000| +0| -5| +56bc75e2d630fffff| -56bc75e2d630fffff|  200000|  0| -5|  12657072742654303777777| -12657072742654303777777| +10000000000000000| +0| -101| +1010110101111000111010111100010110101100011000011111111111111111111| -1010110101111000111010111100010110101100011000011111111111111111111| +0x10000| +0| -0x5| +0x56BC75E2D630FFFFF| -0x56BC75E2D630FFFFF| 0o200000| 0| -0o5| 0o12657072742654303777777| -0o12657072742654303777777| +0x10000| +0| -0x5| +0x56bc75e2d630fffff| -0x56bc75e2d630fffff| 0x10000| 0| -0x5| 0x56bc75e2d630fffff| -0x56bc75e2d630fffff| +0010000| +0000000| -0000005| +56bc75e2d630fffff| -56bc75e2d630fffff| 0d65536| 0| -0d5| 0d99999999999999999999| -0d99999999999999999999| +65536| +0| -5| +99999999999999999999| -99999999999999999999|  0d65536|  0000| -0d0005|  0d99999999999999999999| -0d99999999999999999999| +65536| +0| -5:u +99999999999999999999| -99999999999999999999:u 0d65536| 0| -5:u 0d99999999999999999999| -99999999999999999999:u  0d0065536|  000000000| -5:u  0d99999999999999999999| -99999999999999999999:u 10000| 0| fffffffb| 630fffff| 9cf00001| 65536| 0| 4294967291| 1661992959| 2632974337|",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "format: the flag 0 with the flag - (#2599)" {
    const script =
        \\set r {}
        \\foreach f {%-05s %05s %0-8.3s %-05c %-05d %-05.3d %-#08x %-05lld %-+05d %-05.1f %-010e %-05g %-0*s} {
        \\    lappend r [format $f| {*}[expr {$f eq {%-0*s} ? "-4 65" : "65"}]]
        \\}
        \\join $r
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "65000| 00065| 65000000| A0000| 00065| 065  | 0x000041| 00065| +0065| 65.0 | 6.500000e+01| 65   | 6500|",
        "65000| 00065| 65000000| A0000| 00065| 065  | 0x000041| 00065| +0065| 65.0 | 6.500000e+01| 65   | 6500|",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "format: the 0 of %#o is a digit of the precision in Tcl 8.6 (#2599)" {
    const script =
        \\set r {}
        \\foreach f {%#.5o %#.3o %#.2o %#.0o %#5o %#05o %#.5llo %#ho} {
        \\    foreach v {31 0 -8} {lappend r [format $f $v]}
        \\}
        \\join $r
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "00037 00000 01777777777777777777770 037 000 01777777777777777777770 037 00 01777777777777777777770 037 0 01777777777777777777770   037     0 01777777777777777777770 00037 00000 01777777777777777777770 00037 00000 -00010 037 0 0177770",
        "0o00037 00000 0o37777777770 0o037 000 0o37777777770 0o37 00 0o37777777770 0o37 0 0o37777777770  0o37     0 0o37777777770 0o037 00000 0o37777777770 0o00037 00000 -0o00010 0o37 0 0o177770",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "format: %p has the prefix 0x for the value 0 (#2599)" {
    const script =
        \\set r {}
        \\foreach f {%p %+p %10p %-10p| %010p %.5p %.0p %lp} {
        \\    foreach v {0 255 -1} {lappend r [catch {format $f $v} m]:$m}
        \\}
        \\join $r
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "1:bad field specifier \"p\" 1:bad field specifier \"p\" 1:bad field specifier \"p\" 1:bad field specifier \"p\" 1:bad field specifier \"p\" 1:bad field specifier \"p\" 1:bad field specifier \"p\" 1:bad field specifier \"p\" 1:bad field specifier \"p\" 1:bad field specifier \"p\" 1:bad field specifier \"p\" 1:bad field specifier \"p\" 1:bad field specifier \"p\" 1:bad field specifier \"p\" 1:bad field specifier \"p\" 1:bad field specifier \"p\" 1:bad field specifier \"p\" 1:bad field specifier \"p\" 1:bad field specifier \"p\" 1:bad field specifier \"p\" 1:bad field specifier \"p\" 1:bad field specifier \"p\" 1:bad field specifier \"p\" 1:bad field specifier \"p\"",
        "0:0x0 0:0xff 0:0xffffffffffffffff 0:0x0 0:0xff 0:0xffffffffffffffff 0:       0x0 0:      0xff 0:0xffffffffffffffff 0:0x0       | 0:0xff      | 0:0xffffffffffffffff| 0:0x00000000 0:0x000000ff 0:0xffffffffffffffff 0:0x00000 0:0x000ff 0:0xffffffffffffffff 0:0x0 0:0xff 0:0xffffffffffffffff 0:0x0 0:0xff 0:0xffffffffffffffff",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "format: more than one size is an error (#2599)" {
    const script =
        \\set r {}
        \\foreach f {%hhd %hld %lhd %llld %LLd %lLd %jjd %zld %llhd %ld %lld %hd %hs %lc %llf} {
        \\    lappend r [catch {format $f 65} m] $m
        \\}
        \\join $r
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "1 bad field specifier \"h\" 1 bad field specifier \"l\" 1 bad field specifier \"h\" 1 bad field specifier \"l\" 1 bad field specifier \"L\" 1 bad field specifier \"L\" 1 bad field specifier \"j\" 1 bad field specifier \"z\" 1 bad field specifier \"h\" 0 65 0 65 0 65 0 65 0 A 0 65.000000",
        "1 bad field specifier \"h\" 1 bad field specifier \"l\" 1 bad field specifier \"h\" 1 bad field specifier \"l\" 1 bad field specifier \"L\" 1 bad field specifier \"L\" 1 bad field specifier \"j\" 1 bad field specifier \"l\" 1 bad field specifier \"h\" 0 65 0 65 0 65 0 65 0 A 0 65.000000",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "format: %a, %A, and the sizes I, I32, and I64 of Tcl 9.1 (#2599)" {
    const script =
        \\set r {}
        \\foreach {f x} {
        \\    %a 1.0 %a -0.0 %a 0.1 %a 7 %a 5e-324 %a 1e-310 %a 1.7976931348623157e308 %A 0.1 %a Inf
        \\    %.0a 1.5 %.0a 2.75 %.1a 1.96875 %.1a 1.15625 %.1a 1.09375 %.3a 1e-310 %.20a 0.1 %#.0a 1 %#a 0
        \\    %+a 1.5 {% a} 1.5 %020a -2.75 %-12a| 1.5 %12.2a| 1.5 %la 65
        \\    %Id 5000000000 %I32d 5000000000 %I64d 5000000000 %I64x -1 %Ix -1 %I32p 5000000000
        \\    %I33d 1 %I32ld 1 %hId 1 %I 1
        \\} {
        \\    catch {format $f $x} m
        \\    lappend r $m
        \\}
        \\catch {format %.2000a 1.5} m
        \\lappend r [string length $m] [string range $m end-5 end]
        \\join $r
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "bad field specifier \"a\" bad field specifier \"a\" bad field specifier \"a\" bad field specifier \"a\" bad field specifier \"a\" bad field specifier \"a\" bad field specifier \"a\" bad field specifier \"A\" bad field specifier \"a\" bad field specifier \"a\" bad field specifier \"a\" bad field specifier \"a\" bad field specifier \"a\" bad field specifier \"a\" bad field specifier \"a\" bad field specifier \"a\" bad field specifier \"a\" bad field specifier \"a\" bad field specifier \"a\" bad field specifier \"a\" bad field specifier \"a\" bad field specifier \"a\" bad field specifier \"a\" bad field specifier \"a\" bad field specifier \"I\" bad field specifier \"I\" bad field specifier \"I\" bad field specifier \"I\" bad field specifier \"I\" bad field specifier \"I\" bad field specifier \"I\" bad field specifier \"I\" bad field specifier \"I\" bad field specifier \"I\" 23 er \"a\"",
        "0x1p+0 -0x0p+0 0x1.999999999999ap-4 0x1.cp+2 0x0.0000000000001p-1022 0x0.012688b70e62bp-1022 0x1.fffffffffffffp+1023 0x1.999999999999Ap-4 inf 0x2p+0 0x1p+1 0x2.0p+0 0x1.2p+0 0x1.2p+0 0x0.012p-1022 0x1.999999999999a0000000p-4 0x1.p+0 0x0.p+0 +0x1.8p+0  0x1.8p+0 -0x000000000001.6p+1 0x1.8p+0    |    0x1.80p+0| 0x1.04p+6 705032704 705032704 5000000000 ffffffffffffffff ffffffff 0x12a05f200 bad field specifier \"3\" bad field specifier \"l\" bad field specifier \"I\" format string ended in middle of field specifier 2007 000p+0",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "format: a NaN is an error of a float conversion (#2599)" {
    const script =
        \\set r {}
        \\foreach {f x} {%f NaN %e -NaN %010.3G nan %g NaN(123) %s NaN %f Inf %05G -inf} {
        \\    lappend r [catch {format $f $x} m o] $m [expr {[dict exists $o -errorcode] ? [dict get $o -errorcode] : ""}]
        \\}
        \\join $r |
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "1|floating point value is Not a Number|TCL VALUE DOUBLE NAN|1|floating point value is Not a Number|TCL VALUE DOUBLE NAN|1|floating point value is Not a Number|TCL VALUE DOUBLE NAN|1|floating point value is Not a Number|TCL VALUE DOUBLE NAN|0|NaN||0|inf||0| -INF|",
        "1|floating point value is Not a Number|TCL VALUE DOUBLE NAN|1|floating point value is Not a Number|TCL VALUE DOUBLE NAN|1|floating point value is Not a Number|TCL VALUE DOUBLE NAN|1|floating point value is Not a Number|TCL VALUE DOUBLE NAN|0|NaN||0|inf||0| -INF|",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "format: a %c, a width, and a precision outside 32 bits (#2599)" {
    const script =
        \\set r {}
        \\foreach v {65 4294967361 4294967296 -4294967295 -2147483649 99999999999999999999 1114112} {
        \\    lappend r [catch {format %c $v} m] [expr {[string length $m] == 1 ? [scan $m %c] : $m}]
        \\}
        \\foreach {f v} {%-*d 99999999999999999999 %*d x} {
        \\    lappend r [catch {format $f $v 5} m] $m
        \\}
        \\join $r |
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "0|65|1|integer value too large to represent|1|integer value too large to represent|0|1|0|65533|1|integer value too large to represent|0|65533|1|integer value too large to represent|1|expected integer but got \"x\"",
        "0|65|1|integer value too large to represent|1|integer value too large to represent|1|integer value too large to represent|1|integer value too large to represent|1|integer value too large to represent|0|65533|1|integer value too large to represent|1|expected integer but got \"x\"",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "format: the order and the codes of the errors (#2599)" {
    const script =
        \\set r {}
        \\foreach c {
        \\{%} {%d} {%s%s a} {%1$s-%s a b} {%s-%1$s a b} {%3$s a b} {%0$s a} {%y 1} {%y} {%l 1} {%5} {%1$*d 5} {%1$.*d 5}
        \\{%*y 5} {%*d x} {%.*d x} {%1$*d x} {%.*d 5} {{%2$s %1$} a b} {%1$s% a} {%5% 1} {{%1$s %%} a} {%éx 1} {%5.-3d 3} {%$d 1} {%1$*2$s 4 a} {%99999999999d}
        \\{%99999999999999999999$s a} {%99999999999999999999s a} {%lld x} 
        \\} {
        \\    lappend r $c [catch {format {*}$c} m o] $m [expr {[dict exists $o -errorcode] ? [dict get $o -errorcode] : ""}]
        \\}
        \\lappend r [catch {format %llu x} m] [expr {$tcl_version < 9 ? $m eq "unsigned bignum format is invalid" : $m eq {expected integer but got "x"}}]
        \\join $r "\n"
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "%\n1\nnot enough arguments for all format specifiers\nTCL FORMAT FIELDVARMISMATCH\n%d\n1\nnot enough arguments for all format specifiers\nTCL FORMAT FIELDVARMISMATCH\n%s%s a\n1\nnot enough arguments for all format specifiers\nTCL FORMAT FIELDVARMISMATCH\n%1$s-%s a b\n1\ncannot mix \"%\" and \"%n$\" conversion specifiers\nTCL FORMAT MIXEDSPECTYPES\n%s-%1$s a b\n1\ncannot mix \"%\" and \"%n$\" conversion specifiers\nTCL FORMAT MIXEDSPECTYPES\n%3$s a b\n1\n\"%n$\" argument index out of range\nTCL FORMAT INDEXRANGE\n%0$s a\n1\n\"%n$\" argument index out of range\nTCL FORMAT INDEXRANGE\n%y 1\n1\nbad field specifier \"y\"\nTCL FORMAT BADTYPE\n%y\n1\nnot enough arguments for all format specifiers\nTCL FORMAT FIELDVARMISMATCH\n%l 1\n1\nformat string ended in middle of field specifier\nTCL FORMAT INCOMPLETE\n%5\n1\nnot enough arguments for all format specifiers\nTCL FORMAT FIELDVARMISMATCH\n%1$*d 5\n1\n\"%n$\" argument index out of range\nTCL FORMAT INDEXRANGE\n%1$.*d 5\n1\n\"%n$\" argument index out of range\nTCL FORMAT INDEXRANGE\n%*y 5\n1\nnot enough arguments for all format specifiers\nTCL FORMAT FIELDVARMISMATCH\n%*d x\n1\nnot enough arguments for all format specifiers\nTCL FORMAT FIELDVARMISMATCH\n%.*d x\n1\nnot enough arguments for all format specifiers\nTCL FORMAT FIELDVARMISMATCH\n%1$*d x\n1\n\"%n$\" argument index out of range\nTCL FORMAT INDEXRANGE\n%.*d 5\n1\nnot enough arguments for all format specifiers\nTCL FORMAT FIELDVARMISMATCH\n{%2$s %1$} a b\n1\nformat string ended in middle of field specifier\nTCL FORMAT INCOMPLETE\n%1$s% a\n1\ncannot mix \"%\" and \"%n$\" conversion specifiers\nTCL FORMAT MIXEDSPECTYPES\n%5% 1\n1\nbad field specifier \"%\"\nTCL FORMAT BADTYPE\n{%1$s %%} a\n0\na %\n\n%éx 1\n1\nbad field specifier \"é\"\nTCL FORMAT BADTYPE\n%5.-3d 3\n1\nbad field specifier \"-\"\nTCL FORMAT BADTYPE\n%$d 1\n1\nbad field specifier \"$\"\nTCL FORMAT BADTYPE\n%1$*2$s 4 a\n1\nbad field specifier \"$\"\nTCL FORMAT BADTYPE\n%99999999999d\n1\nnot enough arguments for all format specifiers\nTCL FORMAT FIELDVARMISMATCH\n%99999999999999999999$s a\n1\n\"%n$\" argument index out of range\nTCL FORMAT INDEXRANGE\n%99999999999999999999s a\n1\nmax size for a Tcl value exceeded\nTCL FORMAT OVERFLOW\n%lld x\n1\nexpected integer but got \"x\"\nTCL VALUE NUMBER\n1\n1",
        "%\n1\nnot enough arguments for all format specifiers\nTCL FORMAT FIELDVARMISMATCH\n%d\n1\nnot enough arguments for all format specifiers\nTCL FORMAT FIELDVARMISMATCH\n%s%s a\n1\nnot enough arguments for all format specifiers\nTCL FORMAT FIELDVARMISMATCH\n%1$s-%s a b\n1\ncannot mix \"%\" and \"%n$\" conversion specifiers\nTCL FORMAT MIXEDSPECTYPES\n%s-%1$s a b\n1\ncannot mix \"%\" and \"%n$\" conversion specifiers\nTCL FORMAT MIXEDSPECTYPES\n%3$s a b\n1\n\"%n$\" argument index out of range\nTCL FORMAT INDEXRANGE\n%0$s a\n1\n\"%n$\" argument index out of range\nTCL FORMAT INDEXRANGE\n%y 1\n1\nbad field specifier \"y\"\nTCL FORMAT BADTYPE\n%y\n1\nnot enough arguments for all format specifiers\nTCL FORMAT FIELDVARMISMATCH\n%l 1\n1\nformat string ended in middle of field specifier\nTCL FORMAT INCOMPLETE\n%5\n1\nnot enough arguments for all format specifiers\nTCL FORMAT FIELDVARMISMATCH\n%1$*d 5\n1\n\"%n$\" argument index out of range\nTCL FORMAT INDEXRANGE\n%1$.*d 5\n1\n\"%n$\" argument index out of range\nTCL FORMAT INDEXRANGE\n%*y 5\n1\nnot enough arguments for all format specifiers\nTCL FORMAT FIELDVARMISMATCH\n%*d x\n1\nnot enough arguments for all format specifiers\nTCL FORMAT FIELDVARMISMATCH\n%.*d x\n1\nnot enough arguments for all format specifiers\nTCL FORMAT FIELDVARMISMATCH\n%1$*d x\n1\n\"%n$\" argument index out of range\nTCL FORMAT INDEXRANGE\n%.*d 5\n1\nnot enough arguments for all format specifiers\nTCL FORMAT FIELDVARMISMATCH\n{%2$s %1$} a b\n1\nformat string ended in middle of field specifier\nTCL FORMAT INCOMPLETE\n%1$s% a\n1\ncannot mix \"%\" and \"%n$\" conversion specifiers\nTCL FORMAT MIXEDSPECTYPES\n%5% 1\n1\nbad field specifier \"%\"\nTCL FORMAT BADTYPE\n{%1$s %%} a\n0\na %\n\n%éx 1\n1\nbad field specifier \"é\"\nTCL FORMAT BADTYPE\n%5.-3d 3\n1\nbad field specifier \"-\"\nTCL FORMAT BADTYPE\n%$d 1\n1\nbad field specifier \"$\"\nTCL FORMAT BADTYPE\n%1$*2$s 4 a\n1\nbad field specifier \"$\"\nTCL FORMAT BADTYPE\n%99999999999d\n1\nnot enough arguments for all format specifiers\nTCL FORMAT FIELDVARMISMATCH\n%99999999999999999999$s a\n1\n\"%n$\" argument index out of range\nTCL FORMAT INDEXRANGE\n%99999999999999999999s a\n1\nmax size for a Tcl value exceeded\nTCL FORMAT OVERFLOW\n%lld x\n1\nexpected integer but got \"x\"\nTCL VALUE NUMBER\n1\n1",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "format: a large hexadecimal integer in a float conversion (#2599)" {
    const script =
        \\list [format %f 0xFFFFFFFFFFFFFFFFFF] [format %.3e -0b[string repeat 1 70]] [format %g 0x1F] [format %.1f 99999999999999999999] [catch {format %f 0x} m] $m
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "4722366482869645213696.000000 -1.181e+21 31 100000000000000000000.0 1 {expected floating-point number but got \"0x\"}",
        "4722366482869645213696.000000 -1.181e+21 31 100000000000000000000.0 1 {expected floating-point number but got \"0x\"}",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "format: digits after a width of * have no effect (#2599)" {
    const script =
        \\list [format %*5d| 3 7] [format %-*12s| 3 a] [catch {format %.*5d 3 7} m] $m
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "{  7|} {a  |} 1 {bad field specifier \"5\"}",
        "{  7|} {a  |} 1 {bad field specifier \"5\"}",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "a C int of Tcl 9.1 takes the last 2^31 integers below 2^64 (#2599)" {
    const script =
        \\set r {}
        \\foreach v {18446744071562067967 18446744071562067968 18446744073709551615 18446744073709551616 -18446744073709551615} {
        \\    lappend r [catch {format %c $v} m] [scan $m %c]
        \\}
        \\join $r
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "1 105 1 105 1 105 1 105 1 105",
        "1 105 0 65533 0 65533 1 105 1 105",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "lsort, lsearch, and after with integers past 64 bits (#2599)" {
    const script =
        \\set r {}
        \\foreach v {9223372036854775808 0xffffffffffffffff 18446744073709551615 99999999999999999999} {
        \\    foreach c {{lsort -integer [list 3 $v]} {lsearch -integer -sorted [list 1 3 $v] $v} {lsearch -integer -sorted [list 1 3 $v] 3} {lsearch -integer -sorted -bisect [list 1 3 $v] 5} {after cancel [after $v {}]}} {
        \\        if {[catch $c m o]} {lappend r [lindex [dict get $o -errorcode] 1]} else {lappend r $m}
        \\    }
        \\}
        \\catch {lsort -integer {1 99999999999999999999}} m
        \\lappend r $m
        \\catch {after 99999999999999999999 {}} m o
        \\lappend r [dict get $o -errorcode]
        \\join $r ,
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "9223372036854775808 3,-1,1,2,,0xffffffffffffffff 3,-1,1,2,,18446744073709551615 3,-1,1,2,,IOVERFLOW,IOVERFLOW,1,IOVERFLOW,LOOKUP,integer value too large to represent,TCL LOOKUP INDEX argument 99999999999999999999",
        "IOVERFLOW,IOVERFLOW,1,IOVERFLOW,LOOKUP,IOVERFLOW,IOVERFLOW,1,IOVERFLOW,LOOKUP,IOVERFLOW,IOVERFLOW,1,IOVERFLOW,LOOKUP,IOVERFLOW,IOVERFLOW,1,IOVERFLOW,LOOKUP,integer value too large to represent,TCL LOOKUP INDEX argument 99999999999999999999",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        it.hosts.event = .{ .now = bgNow, .sleep = bgSleep };
        try tcl.event.register(&it);
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "double() of an integer outside the range of a double is an infinity (#2599)" {
    const script =
        \\set r {}
        \\foreach e {10**400 -(10**400) 2**1024-2**970 2**1024-2**970-1 2**53+1} {
        \\    set v [expr $e]
        \\    lappend r [expr {double($v)}] [tcl::mathfunc::double $v]
        \\}
        \\join $r
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "Inf Inf -Inf -Inf Inf Inf 1.7976931348623157e+308 1.7976931348623157e+308 9007199254740992.0 9007199254740992.0",
        "Inf Inf -Inf -Inf Inf Inf 1.7976931348623157e+308 1.7976931348623157e+308 9007199254740992.0 9007199254740992.0",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "lsort -real and lsearch -real read an integer of each size and base (#2599)" {
    const script =
        \\list [lsort -real {0x1fffffffffffff80000000 0xfffffffffffffbff 1.0 1e30 -0x1fffffffffffff80000000}] [lsearch -real {1 0xfffffffffffffc00} 0xfffffffffffffc00] [lsearch -real -sorted {1 5.0 0x1fffffffffffff80000000} 0x1fffffffffffff80000000]
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "{-0x1fffffffffffff80000000 1.0 0xfffffffffffffbff 0x1fffffffffffff80000000 1e30} 1 2",
        "{-0x1fffffffffffff80000000 1.0 0xfffffffffffffbff 0x1fffffffffffff80000000 1e30} 1 2",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "an index with a blank next to the sign of its offset is an error (#2599)" {
    const script =
        \\set r {}
        \\foreach i {{1 -1} {1 +1} {1+ 1} {1 + 1} {end- 1} {end+ 1} {1+ +1} "1\t+1" {1+1 } { 1+1} {end-1 } {1 } {1--1}} {
        \\    lappend r [catch {string index abc $i} m] [string range $m 0 2] [catch {lrange {a b c} $i end}] [catch {lindex {{a b c} {a b c}} [list 1 $i]}]
        \\}
        \\join $r ,
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "1,bad,1,1,1,bad,1,1,1,bad,1,1,1,bad,1,1,1,bad,1,1,1,bad,1,1,1,bad,1,1,1,bad,1,1,0,c,0,0,0,c,0,0,0,b,0,0,0,b,0,0,0,c,0,0",
        "1,bad,1,1,1,bad,1,1,1,bad,1,1,1,bad,1,1,1,bad,1,1,1,bad,1,1,1,bad,1,1,1,bad,1,1,0,c,0,0,0,c,0,0,0,b,0,0,0,b,0,0,0,c,0,0",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "the error codes of -index in lsort and lsearch (#2599)" {
    const script =
        \\set r {}
        \\foreach i {-1 end--1} {
        \\    catch {lsort -index $i {{a b} {b a}}} m o; lappend r [dict get $o -errorcode]
        \\    catch {lsearch -index $i {{a b} {b a}} a} m o; lappend r [dict get $o -errorcode] $m
        \\}
        \\catch {lsearch -stride 2 -index {-1 0} {a b c d} a} m o; lappend r [dict get $o -errorcode] $m
        \\catch {lsearch -stride 2 -index {2 0} {a b c d} a} m o; lappend r [dict get $o -errorcode] $m
        \\catch {lsort -stride 2 -index {-1 0} {a b c d}} m o; lappend r [dict get $o -errorcode] $m
        \\catch {lsort -stride 2 -index {2 0} {a b c d}} m o; lappend r [dict get $o -errorcode] $m
        \\join $r |
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "TCL VALUE INDEXOUTOFRANGE|TCL VALUE INDEXOUTOFRANGE|index \"-1\" cannot select an element from any list|TCL VALUE INDEXOUTOFRANGE|TCL VALUE INDEXOUTOFRANGE|index \"end--1\" cannot select an element from any list|TCL LOOKUP INDEX option -stride|bad option \"-stride\": must be -all, -ascii, -bisect, -decreasing, -dictionary, -exact, -glob, -increasing, -index, -inline, -integer, -nocase, -not, -real, -regexp, -sorted, -start, or -subindices|TCL LOOKUP INDEX option -stride|bad option \"-stride\": must be -all, -ascii, -bisect, -decreasing, -dictionary, -exact, -glob, -increasing, -index, -inline, -integer, -nocase, -not, -real, -regexp, -sorted, -start, or -subindices|TCL VALUE INDEXOUTOFRANGE|index \"-1\" cannot select an element from any list|TCL OPERATION LSORT BADINDEX|when used with \"-stride\", the leading \"-index\" value must be within the group",
        "TCL VALUE INDEX OUTOFRANGE|TCL VALUE INDEX OUTOFRANGE|index \"-1\" out of range|TCL VALUE INDEX OUTOFRANGE|TCL VALUE INDEX OUTOFRANGE|index \"end--1\" out of range|TCL VALUE INDEX OUTOFRANGE|index \"-1\" out of range|TCL OPERATION LSEARCH BADINDEX|when used with \"-stride\", the leading \"-index\" value must be within the group|TCL VALUE INDEX OUTOFRANGE|index \"-1\" out of range|TCL OPERATION LSORT BADINDEX|when used with \"-stride\", the leading \"-index\" value must be within the group",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "a hexadecimal integer below -2^63 or in a list is past 64 bits (#2599)" {
    const script =
        \\set r {}
        \\foreach v {-0xffffffffffffffff -0x8000000000000001 -0x8000000000000000 0x7fffffffffffffff 0x8000000000000000} {
        \\    foreach c {{lsort -integer [list 1 $v]} {lsort -integer [list 1 [list $v]]} {after cancel [after [list $v] {}]}} {
        \\        if {[catch $c m o]} {lappend r [lindex [dict get $o -errorcode] 1]} else {lappend r $m}
        \\    }
        \\}
        \\join $r ,
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "1 -0xffffffffffffffff,1 -0xffffffffffffffff,,1 -0x8000000000000001,1 -0x8000000000000001,,-0x8000000000000000 1,-0x8000000000000000 1,,1 0x7fffffffffffffff,1 0x7fffffffffffffff,,0x8000000000000000 1,0x8000000000000000 1,",
        "IOVERFLOW,IOVERFLOW,LOOKUP,IOVERFLOW,IOVERFLOW,LOOKUP,-0x8000000000000000 1,-0x8000000000000000 1,,1 0x7fffffffffffffff,1 0x7fffffffffffffff,TIME,IOVERFLOW,IOVERFLOW,LOOKUP",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        it.hosts.event = .{ .now = bgNow, .sleep = bgSleep };
        try tcl.event.register(&it);
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "a C int of Tcl 8.6 takes no hexadecimal integer past 32 bits (#2599)" {
    const script =
        \\set r {}
        \\foreach v {0xffffffffffffffff 0xffffffff80000000 0xffffffff7fffffff -0xffffffffffffffff -0xfffffffffffffffe 0x41 -0xffffffbf} {
        \\    lappend r [catch {format %c $v} m] [scan $m %c]
        \\}
        \\join $r
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "1 105 1 105 1 105 1 105 1 105 0 65 0 65",
        "0 65533 0 65533 1 105 1 105 1 105 0 65 1 105",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "zlib crc32 and adler32 read the start as a C int (#2599)" {
    const script =
        \\set r {}
        \\foreach v {0xffffffffffffffff 18446744073709551615 0xffffffff7fffffff 4294967296 4294967295 -4294967295 -1} {
        \\    foreach s {crc32 adler32} {
        \\        if {[catch {zlib $s a $v} m o]} {lappend r [lindex [dict get $o -errorcode] 1]} else {lappend r $m}
        \\    }
        \\}
        \\join $r
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "IOVERFLOW IOVERFLOW IOVERFLOW IOVERFLOW IOVERFLOW IOVERFLOW IOVERFLOW IOVERFLOW 3310005809 8192111 2679148245 6422626 3310005809 8192111",
        "3310005809 8192111 3310005809 8192111 IOVERFLOW IOVERFLOW IOVERFLOW IOVERFLOW 3310005809 8192111 IOVERFLOW IOVERFLOW 3310005809 8192111",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "a count takes no hexadecimal integer past 64 bits (#2599)" {
    const script =
        \\interp create k
        \\proc level v {info frame $v}
        \\set r {}
        \\foreach v {0xffffffffffffffff -0xffffffffffffffff 18446744073709551615} {
        \\    foreach c {{string repeat a $v} {string repeat a [list $v]} {lrepeat $v a} {lsort -stride $v {a b}} {time {} $v} {format %*d $v 1} {format %.*d $v 1} {string compare -length $v a b} {info level $v} {binary encode base64 -maxlen $v abc} {binary encode uuencode -maxlen $v abc} {interp recursionlimit k $v} {interp limit k time -granularity $v} {interp limit k command -granularity $v}} {
        \\        if {[catch $c m o]} {lappend r [lindex [dict get $o -errorcode] 1]} else {lappend r $m}
        \\    }
        \\    lappend r [catch {level $v}]
        \\}
        \\join $r ,
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,1,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,1,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,1",
        "IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,BINARY,IOVERFLOW,OPERATION,OPERATION,0,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,1,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,BINARY,IOVERFLOW,OPERATION,OPERATION,0",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.allow(@backingInt(tcl.interp.Capability.interp));
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "a decimal integer from 2^63 to 2^64-1 is its low 64 bits in Tcl 8.6 (#2599)" {
    const script =
        \\set r {}
        \\foreach v {9223372036854775808 18446744073709551615 -18446744073709551615 18446744073709551616} {
        \\    foreach c {{binary encode hex [binary format w $v]} {lsort -integer [list 1 [list $v]]} {zlib compress a $v} {zlib decompress [zlib compress a] $v}} {
        \\        if {[catch $c m o]} {lappend r [lindex [dict get $o -errorcode] 1]} else {lappend r $m}
        \\    }
        \\}
        \\join $r ,
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "0000000000000080,9223372036854775808 1,IOVERFLOW,IOVERFLOW,ffffffffffffffff,18446744073709551615 1,IOVERFLOW,IOVERFLOW,0100000000000000,1 -18446744073709551615,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW",
        "0000000000000080,IOVERFLOW,IOVERFLOW,IOVERFLOW,ffffffffffffffff,IOVERFLOW,VALUE,IOVERFLOW,0100000000000000,IOVERFLOW,IOVERFLOW,IOVERFLOW,0000000000000000,IOVERFLOW,IOVERFLOW,IOVERFLOW",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "open reads a mode with a leading 0 as octal (#2599)" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    const script =
        \\set r {}
        \\foreach v {0600 0o600 384 0x180 { 0600 } 00600 06_00 +0600 0700 08 0800 0600.0 rw {06 00} 040000000600} {
        \\    if {[catch {close [open m.txt w $v]} m o]} {lappend r [lindex [dict get $o -errorcode] 1]} else {
        \\        lappend r [format %o [expr {[file attributes m.txt -permissions] & 0o0700}]]
        \\        file delete m.txt
        \\    }
        \\}
        \\join $r
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "600 600 600 600 600 600 VALUE 600 700 VALUE VALUE VALUE VALUE VALUE IOVERFLOW",
        "600 600 600 600 600 600 600 100 700 0 400 VALUE VALUE VALUE IOVERFLOW",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.allow(@backingInt(tcl.interp.Capability.file) | @backingInt(tcl.interp.Capability.channels));
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();
        try tcl.fsroot.setRoot(&it, try std.fmt.allocPrint(it.alloc(), ".zig-cache/tmp/{s}", .{tmp.sub_path}));
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "file attributes reads each form of a mode (#2599)" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    const script =
        \\set r {}
        \\close [open p.txt w]
        \\foreach v {0600 0o600 600 0x180 08 0800 { 0600 } +0600 -0600 0b110 06_00 0_600 0d384 -1 0xffffffffffffffff 18446744073709551616 040000000600 {} 1e2 rw rwsr-Sr-T rwxr-xr-s u=s g= o+t a= u+x, ,u+x u+x-w u+} {
        \\    file attributes p.txt -permissions 07644
        \\    if {[catch {file attributes p.txt -permissions $v} m o]} {lappend r [lindex [dict get $o -errorcode] 2]} else {
        \\        lappend r [format %o [file attributes p.txt -permissions]]
        \\    }
        \\}
        \\file delete p.txt
        \\join $r
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "600 600 1130 600 PERMISSION PERMISSION 600 600 7200 6 PERMISSION PERMISSION PERMISSION 7777 7777 PERMISSION 600 7644 PERMISSION PERMISSION 7744 PERMISSION 7044 5604 7644 0 7744 PERMISSION PERMISSION 7644",
        "600 600 1130 600 10 1440 600 1130 6650 6 600 1130 600 7777 PERMISSION PERMISSION 600 7644 PERMISSION PERMISSION 7744 PERMISSION 7044 5604 7644 0 7744 PERMISSION PERMISSION 7644",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.allow(@backingInt(tcl.interp.Capability.file) | @backingInt(tcl.interp.Capability.channels));
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();
        try tcl.fsroot.setRoot(&it, try std.fmt.allocPrint(it.alloc(), ".zig-cache/tmp/{s}", .{tmp.sub_path}));
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "open keeps the set-user-ID and sticky bits only in host mode (#2599)" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    for ([_]bool{ true, false }, [_][]const u8{ "4700 1600", "700 600" }) |host, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(.v9_1);
        try it.allow(@backingInt(tcl.interp.Capability.file) | @backingInt(tcl.interp.Capability.channels));
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();
        const dir = try std.fmt.allocPrint(it.alloc(), ".zig-cache/tmp/{s}", .{tmp.sub_path});
        if (host) try tcl.fsroot.setHost(&it) else try tcl.fsroot.setRoot(&it, dir);
        try it.setVar("d", .{ .str = if (host) dir else "." });
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(
            \\set r {}
            \\foreach {n v} {a 04700 b 0o1600} {
            \\    close [open $d/$n w $v]
            \\    lappend r [format %o [expr {[file attributes $d/$n -permissions] & 0o7700}]]
            \\}
            \\set r
        )));
    }
}

test "a count of Tcl 8.6 is a C int (#2599)" {
    const script =
        \\set r {}
        \\interp create k
        \\foreach v {4294967296 2147483648 4294967295 -4294967295 -4294967296} {
        \\    foreach c {{string repeat {} $v} {lindex [time {} $v] 1} {string compare -length $v a b} {lsort -stride $v {a b}} {interp limit k command -value $v} {zlib decompress [zlib compress a] $v}} {
        \\        # A count of 2^31 or more runs for a long time in Tcl 9.1.
        \\        if {[info tclversion] eq "9.1" && $v > 0 && [regexp {(time|repeat)} $c]} continue
        \\        if {[catch $c m o]} {lappend r [lindex [dict get $o -errorcode] 1]} else {lappend r [string range $m 0 20]}
        \\    }
        \\}
        \\join $r ,
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,,microseconds,-1,OPERATION,OPERATION,VALUE,,microseconds,-1,OPERATION,OPERATION,VALUE,,microseconds,-1,OPERATION,,VALUE,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW",
        "-1,OPERATION,,VALUE,-1,OPERATION,,VALUE,-1,OPERATION,,VALUE,,microseconds,-1,OPERATION,OPERATION,VALUE,,microseconds,-1,OPERATION,OPERATION,VALUE",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.allow(@backingInt(tcl.interp.Capability.interp));
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "a permission string can end with a who and no operator (#2599)" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    const script =
        \\set r {}
        \\close [open p.txt w]
        \\foreach v {u ug ugoa u+x,g g-r,u =,u u=,o u, ,u a,g u+x,,g ux u:x} {
        \\    file attributes p.txt -permissions 07644
        \\    if {[catch {file attributes p.txt -permissions $v} m o]} {lappend r [lindex [dict get $o -errorcode] 2]} else {
        \\        lappend r [format %o [file attributes p.txt -permissions]]
        \\    }
        \\}
        \\file delete p.txt
        \\join $r
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "7644 7644 7644 7744 7604 0 3044 PERMISSION PERMISSION PERMISSION PERMISSION PERMISSION PERMISSION",
        "7644 7644 7644 7744 7604 0 3044 PERMISSION PERMISSION PERMISSION PERMISSION PERMISSION PERMISSION",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.allow(@backingInt(tcl.interp.Capability.file) | @backingInt(tcl.interp.Capability.channels));
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();
        try tcl.fsroot.setRoot(&it, try std.fmt.allocPrint(it.alloc(), ".zig-cache/tmp/{s}", .{tmp.sub_path}));
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "a script file with CR LF line ends: a backslash at the end of a line joins the lines" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try std.testing.expectEqualStrings("2 3", try it.str(try it.evalFile("set x [list a \\\r\n b]\r\nset y \"p\rq\"\r\nlist [llength $x] [string length $y]\r\n")));
    try std.testing.expectEqualStrings("a\nb", try tcl.Interp.scriptLines(std.testing.allocator, "a\nb"));
}

test "int() keeps the low 64 bits in Tcl 8.6 and each digit in Tcl 9.1 (TIP 514)" {
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{ "0 5076964154930102272 3 0", "1180591620717411303424 1000000000000000019884624838656 3 0" }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval("list [expr {int(2**70)}] [expr {int(1e30)}] [expr {int(3.7)}] [expr {wide(2**70)}]")));
    }
}

test "an index keeps 32 bits in Tcl 8.6 and 64 bits in Tcl 9.1 (TIP 616)" {
    // Tcl 8.6 takes an integer of at most 0xFFFFFFFF with its sign and
    // keeps its low 32 bits, so 4294967295 is -1. A larger integer is a
    // bad index. The results are those of tclsh 8.6.16, in a proc too.
    const script = "list [catch {string index abc 4294967296}] [catch {lindex {a b c} 4294967296}] [lindex {a b c} 4294967295+2] [catch {lrange {a b c} 4294967296 end}] [lindex {a b c} -4294967295] [lindex {a b c} 4294967295]";
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{ "1 1 b 1 b {}", "0 0 {} 0 {} {}" }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
        const in_proc = try std.fmt.allocPrint(it.alloc(), "proc p {{}} {{{s}}}; p; p", .{script});
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(in_proc)));
        try std.testing.expectEqualStrings("c b", try it.str(try it.eval("list [lindex {a b c} end] [string index abc 1]")));
    }
}

test "a file writes the line end of the platform, and binary reads back as lf" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setRoot(&it, ".zig-cache");
    _ = try it.eval(try testkit.ownIn(it.alloc(), "file mkdir .zig-cache/ztcl-crlf-test"));
    const r = try it.str(try it.eval(try testkit.ownIn(it.alloc(),
        \\set d .zig-cache/ztcl-crlf-test
        \\set f [open $d/a.txt w]; puts $f hello; close $f
        \\set r [list [file size $d/a.txt]]
        \\set f [open $d/a.txt]; lappend r [gets $f]; chan configure $f -translation binary; lappend r [chan configure $f -translation]; close $f
        \\set f [open $d/b.bin wb]; puts $f x; close $f; lappend r [file size $d/b.bin]
        \\set f [open $d/c.txt w+]; lappend r [chan configure $f -translation]; close $f
        \\set r
    )));
    // Tcl on Windows writes crlf by default, and lf elsewhere.
    const want = if (@import("builtin").os.tag == .windows) "7 hello lf 2 {auto crlf}" else "6 hello lf 2 {auto lf}";
    try std.testing.expectEqualStrings(want, r);
    _ = try it.eval(try testkit.ownIn(it.alloc(), "file delete -force .zig-cache/ztcl-crlf-test"));
}

test "read with a count of an encoding of a table counts a CR LF as one character" {
    if (!tcl.fsroot.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tcl.fsroot.setRoot(&it, try std.fmt.allocPrint(it.alloc(), ".zig-cache/tmp/{s}", .{tmp.sub_path}));
    const r = try it.eval(
        \\set out {}
        \\foreach e {iso2022-jp utf-8} {
        \\    set f [open e.txt w]
        \\    fconfigure $f -encoding $e -translation crlf
        \\    puts -nonewline $f "ab\ncd\nef"
        \\    close $f
        \\    set f [open e.txt r]
        \\    fconfigure $f -encoding $e
        \\    lappend out [read $f 5] [read $f]
        \\    close $f
        \\}
        \\set out
    );
    try std.testing.expectEqualStrings("{ab\ncd} {\nef} {ab\ncd} {\nef}", try it.str(r));
}

test "file commands with no root folder give errors and keep running" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.file));
    // The embedder gave no root folder: fs.fd is -1.
    try std.testing.expect(it.fs.fd < 0);
    // Each platform gives its own answer or error; none panics, and the
    // interp runs the next command.
    const r = try it.eval(
        \\foreach s {{file exists /w/a.txt} {file isdirectory /w} {file stat /w/a.txt s} {file attributes /}} {catch $s}
        \\set ok 1
    );
    try std.testing.expectEqualStrings("1", try it.str(r));
    // On Windows a path with no root folder is a path out of the root.
    if (@import("builtin").os.tag == .windows) {
        const w = try it.eval("list [file exists /w/a.txt] [file isdirectory /w]");
        try std.testing.expectEqualStrings("0 0", try it.str(w));
    }
}

test "on Windows glob ignores case and file normalize gives the case on the disk" {
    if (@import("builtin").os.tag != .windows or !tcl.fsroot.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    // The root is a folder of this run alone. unit, unit-gc, and
    // unit-nojit of ./dev check run at once, and the lander links
    // .zig-cache to a cache outside the worktree, so a path under a root
    // at "." can lead out of the root.
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tcl.fsroot.setRoot(&it, try std.fmt.allocPrint(it.alloc(), ".zig-cache/tmp/{s}", .{tmp.sub_path}));
    // With each path rule: the file system ignores case under both.
    for ([_]bool{ false, true }) |rules| {
        tcl.fsroot.setWindowsPaths(&it, rules);
        try it.setVar("base", .{ .str = "ztcl-case" });
        const r = try it.str(try it.eval(try testkit.own(it.alloc(),
            \\file mkdir $base/MixedCase.Dir
            \\close [open $base/MixedCase.Dir/Qxyz.Txt w]
            \\set d [file normalize $base]
            \\set r [list [glob -tails -directory $d/mixedcase.dir QX*] [glob -tails -directory $d/MIXEDCASE.DIR qx*]]
            \\foreach f {mixedcase.dir/QXYZ.TXT MIXEDCASE.DIR/qxyz.txt/x MixedCase.Dir/no/QXYZ.TXT} {lappend r [string range [file normalize $d/$f] [string length $d] end]}
            \\file delete -force $base
            \\set r
        )));
        try std.testing.expectEqualStrings("Qxyz.Txt Qxyz.Txt /MixedCase.Dir/Qxyz.Txt /MixedCase.Dir/Qxyz.Txt/x /MixedCase.Dir/no/QXYZ.TXT", r);
    }
}

test "dict incr in a loop body at the top level writes the dict in place (#622)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("set words {}; for {set i 0} {$i < 4000} {incr i} { lappend words w[expr {$i % 2000}] }");
    const before = it.heap.allocatedBytes();
    // A copy of the dict at each call allocates about 2,000 pairs
    // each time: more than 200 MB for the loops.
    _ = try it.eval("set c {}; foreach w $words { dict incr c $w }; set i 0; while {$i < 4000} { dict set c [lindex $words $i] x; incr i }");
    try std.testing.expect(it.heap.allocatedBytes() - before < 20 << 20);
    try std.testing.expectEqualStrings("2000 x 2", try it.str(try it.eval("list [dict size $c] [dict get $c w5] [set r [foreach w {a a} { dict incr c $w }]; dict get $c a]")));
}

test "dict get on a shared list reads its pairs one time (#1448)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("set pairs {}; for {set i 0} {$i < 2000} {incr i} { lappend pairs $i [list a $i] }; set shared [list x $pairs]; set d [lindex $shared 1]");
    const before = it.heap.allocatedBytes();
    // New pairs at each call allocate about 2,000 pairs each time: more
    // than 100 MB for the loop.
    _ = try it.eval("for {set i 0} {$i < 2000} {incr i} { dict get $d $i }");
    try std.testing.expect(it.heap.allocatedBytes() - before < 20 << 20);
    // The list stays the same value for each holder, and a write after
    // the reads changes only the copy that it writes.
    try std.testing.expectEqualStrings("{a 7} 4000 {a 1999} 1 {a 7}", try it.str(try it.eval("list [dict get [lindex $shared 1] 7] [llength $d] [lindex $d end] [string equal $d $pairs] [dict get $pairs 7]")));
    try std.testing.expectEqualStrings("{a 7} b 4002 4000 z", try it.str(try it.eval("set e $d; lappend e 7 b; lset d 1 z; list [dict get $pairs 7] [dict get $e 7] [llength $e] [llength $d] [dict get $d 0]")));
    // A list with a key that comes twice keeps both pairs as a list, and
    // a lookup gives the last value.
    try std.testing.expectEqualStrings("2 4 {k 1 k 2}", try it.str(try it.eval("set l [list k 1 k 2]; set h [list $l]; list [dict get $l k] [llength $l] [lindex $h 0]")));
}

test "dict update, dict with, and dict unset write an owned dict in place" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("set d {}; for {set i 0} {$i < 2000} {incr i} { dict set d k$i [list a $i] }");
    const before = it.heap.allocatedBytes();
    // A copy of the dict at each call allocates about 2,000 pairs each
    // time: more than 100 MB for the loops.
    _ = try it.eval(
        \\for {set i 0} {$i < 2000} {incr i} { dict update d k$i v { lset v 1 [expr {$i + 1}] } }
        \\for {set i 0} {$i < 2000} {incr i} { dict update d n$i v { set v $i } }
        \\for {set i 0} {$i < 2000} {incr i} { dict with d k$i { incr a } }
        \\for {set i 0} {$i < 2000} {incr i} { dict unset d n$i }
    );
    try std.testing.expect(it.heap.allocatedBytes() - before < 20 << 20);
    try std.testing.expectEqualStrings("2000 {a 1001} {a 2}", try it.str(try it.eval("list [dict size $d] [dict get $d k999] [dict get $d k0]")));
    // A copy of the dict in another variable stays the same value.
    try std.testing.expectEqualStrings("{a 1001} {a 1002} 2000 1999 {a 9}", try it.str(try it.eval(
        \\set e $d; dict update d k999 v { lset v 1 1002 }; set r [list [dict get $e k999] [dict get $d k999]]
        \\set e $d; dict unset d k5; lappend r [dict size $e] [dict size $d]
        \\set e $d; dict with d k6 { incr a }; lappend r [dict get $d k6]
    )));
    // A variable with the name of a key of its own dict: the result of
    // tclsh 8.6.16 (dict.test, dict-22.11).
    try std.testing.expectEqualStrings("t {inner 2 t {inner 2 t {inner 2}}}", try it.str(try it.eval(
        \\set foo {t {t {t {inner 1}}}}
        \\for {set i 0} {$i < 2} {incr i} { dict set foo n$i 0 }
        \\dict unset foo n0; dict unset foo n1
        \\dict with foo { dict with t { dict with t { dict with t { incr inner } } } }
        \\set foo
    )));
}

test "a write after gets on a file of r+ goes after the line (#2383)" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    const linux = tcl.sys.os;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const rc = linux.openat(tmp.dir.handle, ".", .{ .DIRECTORY = true, .CLOEXEC = true }, 0);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(rc));
    it.fs.fd = @intCast(rc);
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    // As tclsh: the write replaces the bytes after the line, and the next
    // gets reads on from the end of the write.
    try std.testing.expectEqualStrings("aaaa,5,bb,aaaa|XYbb|cccc|", try it.str(try it.eval(
        \\set f [open t.txt w]; puts -nonewline $f aaaa\nbbbb\ncccc\n; close $f
        \\set f [open t.txt r+]; fconfigure $f -translation binary
        \\set r [gets $f],[tell $f]; puts -nonewline $f XY; append r ,[gets $f]; close $f
        \\set f [open t.txt rb]; append r ,[string map {\n |} [read $f]]; close $f; set r
    )));
}

test "chan truncate, chan isbinary, and the messages of chan (#690, #692)" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    const linux = tcl.sys.os;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const rc = linux.openat(tmp.dir.handle, ".", .{ .DIRECTORY = true, .CLOEXEC = true }, 0);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(rc));
    it.fs.fd = @intCast(rc);
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    try std.testing.expectEqualStrings("4 2 6 2", try it.str(try it.eval(
        \\set f [open t.txt w]; puts -nonewline $f 0123456789; chan truncate $f 4; close $f
        \\set r [file size t.txt]
        \\set f [open t.txt r+]; seek $f 2; chan truncate $f; lappend r [file size t.txt]
        \\puts -nonewline $f abcd; chan tr $f; close $f; lappend r [file size t.txt]
        \\set f [open t.txt r]; seek $f 2; set t [tell $f]; close $f; lappend r $t
    )));
    try std.testing.expectEqualStrings("{unknown or ambiguous subcommand \"bogus\": must be blocked, close, configure, copy, create, eof, event, flush, gets, names, pending, pipe, pop, postevent, push, puts, read, seek, tell, or truncate} {TCL LOOKUP SUBCOMMAND bogus}", try it.str(try it.eval("catch {chan bogus} m o; list $m [dict get $o -errorcode]")));
    try std.testing.expectEqualStrings("wrong # args: should be \"chan close channelId ?direction?\"", try it.str(try it.eval("catch {chan close} m; set m")));
    try it.setTclVersion(.v9_1);
    try std.testing.expectEqualStrings("0 1", try it.str(try it.eval("set f [open t.txt w]; set r [chan isbinary $f]; fconfigure $f -translation binary; lappend r [chan isbinary $f]; close $f; set r")));
    for ([_][2][]const u8{
        .{ "chan close", "wrong # args: should be \"chan close channel ?direction?\"" },
        .{ "chan puts", "wrong # args: should be \"chan puts ?-nonewline? ?channel? string\"" },
        .{ "chan blocked", "wrong # args: should be \"chan blocked channel\"" },
        .{ "chan event stdin", "wrong # args: should be \"chan event channel event ?script?\"" },
    }) |c| {
        const script = try std.fmt.allocPrint(it.alloc(), "catch {{{s}}} m; set m", .{c[0]});
        try std.testing.expectEqualStrings(c[1], try it.str(try it.eval(script)));
    }
}

test "gets and read after the end of a file find the lines that a writer appended" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    const linux = tcl.sys.os;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const rc = linux.openat(tmp.dir.handle, ".", .{ .DIRECTORY = true, .CLOEXEC = true }, 0);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(rc));
    it.fs.fd = @intCast(rc);
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    // The results of tclsh 8.6.16 for the same script.
    try std.testing.expectEqualStrings("one -1 1 1 4 more 0 -1 1 {x1\n} 1 x2 1 {} 1", try it.str(try it.eval(
        \\set w [open t.log w]; puts $w one; flush $w
        \\set r [open t.log r]
        \\set out [list [gets $r] [gets $r line] [eof $r]]
        \\puts $w more; flush $w
        \\lappend out [eof $r] [gets $r line] $line [eof $r] [gets $r line] [eof $r]
        \\puts $w x1; flush $w
        \\lappend out [read $r] [eof $r]
        \\puts -nonewline $w x2; flush $w
        \\lappend out [read $r] [eof $r] [read $r 3] [eof $r]
    )));
    // A channel that does not block: a partial line waits for its end.
    try std.testing.expectEqualStrings("-1 1 0 3 nb1 0 -1 0 1 7 partial", try it.str(try it.eval(
        \\fconfigure $r -blocking 0
        \\set out [list [gets $r line] [eof $r] [fblocked $r]]
        \\puts $w nb1; flush $w
        \\lappend out [gets $r line] $line [eof $r]
        \\puts -nonewline $w part; flush $w
        \\lappend out [gets $r line] [eof $r] [fblocked $r]
        \\puts $w ial; flush $w
        \\lappend out [gets $r line] $line
    )));
    // The end at the -eofchar character stays.
    try std.testing.expectEqualStrings("1 -1 1 -1 1", try it.str(try it.eval(
        \\close $r; set r [open t.log r]; fconfigure $r -eofchar Z
        \\puts -nonewline $w "aZb\n"; flush $w
        \\read $r
        \\set out [list [eof $r] [gets $r line] [eof $r]]
        \\puts $w after; flush $w
        \\lappend out [gets $r line] [eof $r]
        \\close $r; close $w; set out
    )));
}

test "chan create and chan postevent give the results of tclsh 8.6.16 (#690)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.event));
    testkit.fakeEvents(&it);
    // The script and the result come from tclsh 8.6.16.
    const got = try it.str(try it.eval(
        \\proc e {s} {set r [catch {uplevel 1 $s} m o]; set ec [expr {[dict exists $o -errorcode] ? [dict get $o -errorcode] : "-"}]; return [list $r $m $ec]}
        \\set ::log {}
        \\proc drv {cmd c args} {
        \\    lappend ::log [list $cmd {*}$args]
        \\    switch $cmd {
        \\        initialize {return {initialize finalize watch read write seek configure cget cgetall blocking}}
        \\        read {
        \\            set n [lindex $args 0]
        \\            set d [string range $::data 0 [expr {$n-1}]]
        \\            set ::data [string range $::data $n end]
        \\            return $d
        \\        }
        \\        write {append ::out [lindex $args 0]; return [string length [lindex $args 0]]}
        \\        seek {return 42}
        \\        cget {return bar}
        \\        cgetall {return {-foo bar}}
        \\    }
        \\}
        \\set ::data "line1\nline2\n"
        \\set ::out ""
        \\set c [chan create {read write} drv]
        \\set r {}
        \\lappend r [gets $c] [read $c] [eof $c]
        \\puts -nonewline $c hello; flush $c
        \\lappend r $::out [tell $c] [seek $c 10] [fconfigure $c -foo]
        \\fconfigure $c -foo baz
        \\lappend r [fconfigure $c]
        \\fconfigure $c -blocking 0
        \\chan event $c readable {set ::fired r}
        \\lappend r [e {chan postevent $c read}]
        \\update
        \\lappend r [info exists ::fired]
        \\chan event $c readable {}
        \\close $c
        \\lappend r $::log
        \\proc d4 {cmd c args} {if {$cmd eq "initialize"} {return {initialize finalize watch read}}; if {$cmd eq "read"} {return -code error "boom"}}
        \\set c4 [chan create read d4]
        \\lappend r [e {read $c4}] [e {puts $c4 x}] [e {seek $c4 1}] [e {tell $c4}] [e {chan postevent $c4 bogus}] [e {chan postevent $c4 write}] [e {chan postevent $c4 {}}]
        \\close $c4
        \\proc d5 {cmd c args} {if {$cmd eq "initialize"} {return {initialize finalize watch read}}; if {$cmd eq "read"} {return [string repeat x [expr {[lindex $args 0]+1}]]}}
        \\set c5 [chan create read d5]
        \\lappend r [e {read $c5 3}]
        \\close $c5
        \\proc d6 {cmd c args} {if {$cmd eq "initialize"} {return {initialize finalize watch write}}; if {$cmd eq "write"} {return 0}}
        \\set c6 [chan create write d6]
        \\lappend r [e {puts $c6 x; flush $c6}]
        \\catch {close $c6}
        \\proc d7 {cmd c args} {if {$cmd eq "initialize"} {return {initialize finalize watch write}}; if {$cmd eq "write"} {return 1}; if {$cmd eq "finalize"} {return -code error fin}}
        \\set c7 [chan create write d7]
        \\lappend r [e {puts -nonewline $c7 abc; flush $c7}] [e {close $c7}] [e {fconfigure $c7}]
        \\proc d {m cmd c args} {if {$cmd eq "initialize"} {return $m}; return ""}
        \\lappend r [e {chan create write {d {initialize finalize watch read}}}] [e {chan create read {d {initialize finalize read}}}] [e {chan create read {d {initialize finalize watch read cget}}}] [e {chan create bogus d}] [e {chan create read {d {initialize finalize watch read x}}}]
        \\set r
    ));
    try std.testing.expectEqualStrings("line1 {line2\n} 1 hello 42 {} bar {-blocking 1 -buffering full -buffersize 4096 -encoding utf-8 -eofchar {{} {}} -translation {auto lf} -foo bar} {0 {} -} 1 {{initialize {read write}} {read 4096} {read 4096} {write hello} {seek 0 current} {seek 10 start} {cget -foo} {configure -foo baz} cgetall {blocking 0} {watch read} {watch {}} finalize} {1 boom NONE} {1 {channel \"rc1\" wasn't opened for writing} NONE} {1 {error during seek on \"rc1\": invalid argument} {POSIX EINVAL {invalid argument}}} {0 -1 -} {1 {bad event \"bogus\": must be read or write} {TCL LOOKUP INDEX event bogus}} {1 {tried to post events channel \"rc1\" is not interested in} NONE} {1 {bad event list: is empty} NONE} {1 {read delivered more than requested} NONE} {1 {write wrote nothing} NONE} {0 {} -} {1 fin NONE} {1 {can not find channel named \"rc4\"} {TCL LOOKUP CHANNEL rc4}} {1 {chan handler \"d {initialize finalize watch read}\" lacks a \"write\" method} NONE} {1 {chan handler \"d {initialize finalize read}\" does not support all required methods} NONE} {1 {chan handler \"d {initialize finalize watch read cget}\" supports \"cget\" but not \"cgetall\"} NONE} {1 {bad mode \"bogus\": must be read or write} {TCL LOOKUP INDEX mode bogus}} {1 {chan handler \"d {initialize finalize watch read x} initialize\" returned bad method \"x\": must be blocking, cget, cgetall, configure, finalize, initialize, read, seek, watch, or write} {TCL LOOKUP INDEX method x}}", got);
}

test "chan push and chan pop give the results of tclsh 8.6.16 (#690)" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    const linux = tcl.sys.os;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const rc = linux.openat(tmp.dir.handle, ".", .{ .DIRECTORY = true, .CLOEXEC = true }, 0);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(rc));
    it.fs.fd = @intCast(rc);
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    // The script and the result come from tclsh 8.6.16.
    const got = try it.str(try it.eval(
        \\proc e {s} {set r [catch {uplevel 1 $s} m o]; set ec [expr {[dict exists $o -errorcode] ? [dict get $o -errorcode] : "-"}]; return [list $r $m $ec]}
        \\proc up {cmd h args} {
        \\    switch $cmd {
        \\        initialize {return {initialize finalize read write drain flush clear}}
        \\        read {return [string toupper [lindex $args 0]]}
        \\        write {return [string tolower [lindex $args 0]]}
        \\        drain {return "<D>"}
        \\        flush {return "<F>"}
        \\    }
        \\}
        \\set f [open x.txt w]
        \\set r [list [string match file* [chan push $f up]]]
        \\puts -nonewline $f HeLLo
        \\flush $f
        \\puts -nonewline $f AB
        \\chan pop $f
        \\puts -nonewline $f Zz
        \\close $f
        \\set fd [open x.txt rb]; lappend r [read $fd]; close $fd
        \\set f [open x.txt r]
        \\chan push $f up
        \\lappend r [read $f]
        \\seek $f 0
        \\lappend r [read $f 3]
        \\close $f
        \\proc t {cmd h args} {lappend ::h $cmd $h; if {$cmd eq "initialize"} {return {initialize finalize read write}}; return [lindex $args 0]}
        \\set f [open x.txt r+]
        \\chan push $f t
        \\chan push $f t
        \\puts -nonewline $f q; flush $f
        \\chan pop $f
        \\chan pop $f
        \\close $f
        \\lappend r $::h
        \\set s [open x.txt r]
        \\proc b1 {cmd h args} {if {$cmd eq "initialize"} {return {initialize finalize watch}}}
        \\lappend r [e {chan push $s b1}]
        \\proc b2 {cmd h args} {if {$cmd eq "initialize"} {return {initialize finalize}}}
        \\lappend r [e {chan push $s b2}]
        \\proc b3 {cmd h args} {if {$cmd eq "initialize"} {return {initialize finalize read}}}
        \\set f [open x.txt w]
        \\lappend r [e {chan push $f b3}]
        \\close $f
        \\lappend r [e {chan pop $s}] [e {chan push}] [e {chan pop}] [e {chan push nochan up}]
        \\close $s
        \\set r
    ));
    try std.testing.expectEqualStrings("1 helloab<F>Zz HELLOAB<F>ZZ<D> HEL {initialize rt2 initialize rt3 write rt3 write rt2 finalize rt3 finalize rt2} {1 {chan handler \"b1 initialize\" returned bad method \"watch\": must be clear, drain, finalize, flush, initialize, limit?, read, or write} {TCL LOOKUP INDEX method watch}} {1 {chan handler \"b2\" makes the channel inaccessible} NONE} {1 {chan handler \"b3\" makes the channel inaccessible} NONE} {0 {} -} {1 {wrong # args: should be \"chan push channel cmdprefix\"} {TCL WRONGARGS}} {1 {wrong # args: should be \"chan pop channel\"} {TCL WRONGARGS}} {1 {can not find channel named \"nochan\"} {TCL LOOKUP CHANNEL nochan}}", got);
}

test "an error in a literal body of for or try has its line in the script, for the line of the ztcl program" {
    const cases = [_]struct { script: []const u8, line: u32, trace: []const u8 }{
        .{ .script = "set n 3\nfor {set i 0} {$i < $n} {incr i} {\n    set a 1\n    set r [expr {$nope + 1}]\n}\n", .line = 4, .trace = "can't read \"nope\": no such variable\n    while executing\n\"expr {$nope + 1}\"" },
        .{ .script = "try {\n    set q 1\n    error \"in try\"\n} finally {\n    set z 1\n}\n", .line = 3, .trace = "in try\n    while executing\n\"error \"in try\"\"" },
        .{ .script = "proc p {} {\n    try {\n        set b 2\n        error boom\n    } on ok {} {}\n}\np\n", .line = 7, .trace = "boom\n    while executing\n\"error boom\"\n    (procedure \"p\" line 4)\n    invoked from within\n\"p\"" },
    };
    for (cases) |c| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try std.testing.expectError(error.TclError, it.eval(c.script));
        try std.testing.expectEqual(c.line, it.err.proc_line);
        try std.testing.expectEqualStrings(c.trace, try it.str(it.last_info));
    }
}

test "an error in a body of for, while, if, or foreach of the top level of a file has the context lines of tclsh (#627)" {
    const cases = [_]struct { script: []const u8, file_line: u32, line: u32, trace: []const u8 }{
        .{ .script = "set a 1\nfor {set i 0} {$i < 3} {incr i} {\n    set x 1\n    set y $nope\n}\n", .file_line = 4, .line = 2, .trace = "can't read \"nope\": no such variable\n    while executing\n\"set y $nope\"\n    (\"for\" body line 3)\n    invoked from within\n\"for {set i 0} {$i < 3} {incr i} {\n    set x 1\n    set y $nope\n}\"" },
        .{ .script = "set a 1\nwhile {1} {\n    set x 1\n    set y $nope\n}\n", .file_line = 4, .line = 2, .trace = "can't read \"nope\": no such variable\n    while executing\n\"set y $nope\"\n    (\"while\" body line 3)\n    invoked from within\n\"while {1} {\n    set x 1\n    set y $nope\n}\"" },
        .{ .script = "set a 1\nif {1} {\n    set x 1\n    set y $nope\n}\n", .file_line = 4, .line = 2, .trace = "can't read \"nope\": no such variable\n    while executing\n\"set y $nope\"\n    invoked from within\n\"if {1} {\n    set x 1\n    set y $nope\n}\"" },
        .{ .script = "set a 1\nforeach i {1 2} {\n    set x 1\n    set y $nope\n}\n", .file_line = 4, .line = 2, .trace = "can't read \"nope\": no such variable\n    while executing\n\"set y $nope\"\n    (\"foreach\" body line 3)\n    invoked from within\n\"foreach i {1 2} {\n    set x 1\n    set y $nope\n}\"" },
        // A proc compiles its body, as in Tcl: no line of the loop.
        .{ .script = "proc p {} {\n    for {set i 0} {$i < 2} {incr i} {\n        set y $nope\n    }\n}\np\n", .file_line = 0, .line = 6, .trace = "can't read \"nope\": no such variable\n    while executing\n\"set y $nope\"\n    (procedure \"p\" line 3)\n    invoked from within\n\"p\"" },
    };
    for (cases) |c| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try std.testing.expectError(error.TclError, it.evalFile(c.script));
        try std.testing.expectEqual(c.file_line, it.err.file_line);
        try std.testing.expectEqual(c.line, it.err.proc_line);
        try std.testing.expectEqualStrings(c.trace, try it.str(it.last_info));
        // `eval` runs the same text as one script. Tcl compiles its `for`,
        // `while`, and `if`, so the trace has no line of them.
        var plain: tcl.Interp = undefined;
        try plain.init(std.testing.allocator);
        defer plain.deinit();
        try std.testing.expectError(error.TclError, plain.eval(c.script));
        try std.testing.expectEqual(@as(u32, 0), plain.err.file_line);
        if (c.file_line != 0 and std.mem.indexOf(u8, c.script, "foreach") == null) try std.testing.expect(std.mem.indexOf(u8, try plain.str(plain.last_info), "invoked from within") == null);
    }
}

test "file home, file tildeexpand, and file tempdir of Tcl 9.1 in the root folder" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try it.allow(@backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setRoot(&it, ".zig-cache");
    // The paths of POSIX, on each host: the jail test of Windows has the
    // forms of the path rules of Windows.
    tcl.fsroot.setWindowsPaths(&it, false);
    try std.testing.expectEqualStrings("/ /a/b a/~", try it.str(try it.eval("list [file home] [file tildeexpand ~/a/b] [file tildeexpand a/~]")));
    try std.testing.expectError(error.TclError, it.eval("file home nosuchuserx"));
    try std.testing.expectEqualStrings("user \"nosuchuserx\" doesn't exist", try it.str(it.result));
    try std.testing.expectEqualStrings("TCL VALUE PATH NOUSER", try it.str(it.err.code));
    try std.testing.expectEqualStrings("1 1 1", try it.str(try it.eval("set d [file tempdir]; set r [list [file isdirectory $d] [string match /tmp/tcl_?????? $d] [string match /tmp/x_?????? [set e [file tempdir x]]]]; file delete $d $e; set r")));
    try it.setTclVersion(.v8_6);
    try std.testing.expectError(error.TclError, it.eval("file home"));
    try std.testing.expect(std.mem.startsWith(u8, try it.str(it.result), "unknown or ambiguous subcommand \"home\""));
}

test "Tcl 8.6: a name in namespace eval skips a global that unset removed, and finds a declared one" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v8_6);
    // ztcl#1237: the global entry of an unset variable stays, and set in
    // namespace eval wrote it.
    try std.testing.expectEqualStrings("0 1", try it.str(try it.eval("set v 1; unset v; namespace eval ::n {set v 2}; list [info exists ::v] [info exists ::n::v]")));
    try std.testing.expectEqualStrings("{} {}", try it.str(try it.eval("set w 1; unset w; list [namespace which -variable w] [namespace eval ::n {namespace which -variable w}]")));
    // A global that variable declared with no value exists in Tcl 8.6.
    try std.testing.expectEqualStrings("1 0 ::m::d", try it.str(try it.eval("variable g; namespace eval ::k {set g 5}; namespace eval ::m {variable d}; list [info exists ::g] [info exists ::k::g] [namespace which -variable ::m::d]")));
    // A namespace variable that unset removed: the read finds the global.
    try std.testing.expectEqualStrings("G 0", try it.str(try it.eval("namespace eval ::p {set x 1; unset x}; set ::x G; list [namespace eval ::p {set x}] [info exists ::p::x]")));
    // In a proc, with the compiled form.
    try std.testing.expectEqualStrings("0 1 0 1", try it.str(try it.eval("proc q {} {set ::y 1; unset ::y; namespace eval ::r {set y 2}; list [info exists ::y] [info exists ::r::y]}; concat [q] [q]")));
    // A link in the namespace wins over the global, even when its target
    // has no value: the variable of an object (oo-20.14), upvar 0, and
    // namespace upvar.
    try std.testing.expectEqualStrings("ok", try it.str(try it.eval("oo::object create lo; oo::objdefine lo export variable; namespace eval ::l1 {lo variable x; set x ok}; set x bad; namespace eval ::l2 {lo variable x; set x}")));
    try std.testing.expectEqualStrings("gy in3", try it.str(try it.eval("set y gy; namespace eval ::l3 {upvar 0 ::l3::q y; set y in3}; list $y [set ::l3::q]")));
    try std.testing.expectEqualStrings("gz in4", try it.str(try it.eval("set z gz; namespace eval ::l5 {}; namespace eval ::l4 {namespace upvar ::l5 w z; set z in4}; list $z [set ::l5::w]")));
    try std.testing.expectEqualStrings("0 ::l7::u", try it.str(try it.eval("set u gu; namespace eval ::l7 {upvar #0 ::l7::t u}; namespace eval ::l7 {list [info exists u] [namespace which -variable u]}")));
}

test "file type and file lstat of a symbolic link in host mode give the link, as in tclsh" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag != .linux) return error.SkipZigTest;
    const linux = tcl.sys.os;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setHost(&it);
    _ = try it.eval(try testkit.own(it.alloc(), "set d [file join [pwd] .zig-cache ztcl-lstat-test]; file delete -force $d; file mkdir $d; close [open $d/n.txt w]"));
    defer _ = it.eval("file delete -force $d") catch {};
    const lnk = try std.fmt.allocPrintSentinel(std.testing.allocator, "{s}/lnk", .{try it.str(try it.eval("set d"))}, 0);
    defer std.testing.allocator.free(lnk);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat("n.txt", linux.AT.FDCWD, lnk)));
    try std.testing.expectEqualStrings("link file link file", try it.str(try it.eval("file lstat $d/lnk l; file stat $d/lnk s; list [file type $d/lnk] [file type $d/n.txt] $l(type) $s(type)")));
}

test "the file attributes of macOS in the root folder: codes, hidden, copy, glob, and the resource fork" {
    if (@import("builtin").os.tag != .macos) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setHost(&it);
    _ = try it.eval(try testkit.own(it.alloc(), "set d [file join [pwd] .zig-cache ztcl-macattr-test]; file delete -force $d; file mkdir $d"));
    defer testkit.removeOwn("ztcl-macattr-test");
    try tcl.fsroot.setRoot(&it, try it.alloc().dupe(u8, try it.str(try it.eval("set d"))));
    // As tclsh 9.1.0 on macOS (macOSXFCmd.test).
    try std.testing.expectEqualStrings("-readonly 0 -creator {} -type {} -hidden 0 -rsrclength 0", try it.str(try it.eval("close [open f w]; lrange [file attributes f] 6 end")));
    try std.testing.expectEqualStrings("WXYZ AB 1", try it.str(try it.eval("file attributes f -creator WXYZ -type AB -hidden 1; list [file attributes f -creator] [file attributes f -type] [file attributes f -hidden]")));
    try std.testing.expectEqualStrings("3 WXYZ 1 3", try it.str(try it.eval("set c [open f/..namedfork/rsrc w]; puts -nonewline $c abc; close $c; file copy f g; list [file attributes f -rsrclength] [file attributes g -creator] [file attributes g -hidden] [file attributes g -rsrclength]")));
    try std.testing.expectEqualStrings("0 {f g} g h", try it.str(try it.eval("file attributes f -rsrclength 0; close [open h w]; file attributes h -hidden 1; list [file attributes f -rsrclength] [lsort [glob -types {{macintosh creator WXYZ}} *]] [glob -types {{macintosh type AB} hidden} g] [glob -types hidden h]")));
    try std.testing.expectEqualStrings("{expected Macintosh OS type but got \"ABCDE\": } {invalid attribute: is a directory}", try it.str(try it.eval("catch {file attributes f -type ABCDE} m1; file mkdir dd; catch {file attributes dd -type} m2; list $m1 $m2")));
}

test "host mode follows a symbolic link to a folder in stat and mkdir, and the root folder does not" {
    if (!tcl.fileattr.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setHost(&it);
    _ = try it.eval(try testkit.own(it.alloc(), "set d [file join [pwd] .zig-cache ztcl-follow-test]; file delete -force $d; file mkdir $d/real; cd $d; file link -symbolic lnk real; close [open real/nope-yet w]; file link -symbolic gone real/nope-yet; file delete real/nope-yet"));
    // The test moves its root into the folder, so the delete runs in a
    // host interpreter of its own.
    defer testkit.removeOwn("ztcl-follow-test");
    const top = try std.testing.allocator.dupe(u8, try it.str(try it.eval("file dirname [file dirname $d]")));
    defer std.testing.allocator.free(top);
    // As tclsh: stat follows the link, and lstat and `file type` do not.
    try std.testing.expectEqualStrings("1 link directory link", try it.str(try it.eval("file stat lnk s; file lstat lnk l; list [file isdirectory lnk] [file type lnk] $s(type) $l(type)")));
    // A link with no target does not exist for stat.
    try std.testing.expectEqualStrings("0 link", try it.str(try it.eval("list [file exists gone] [file type gone]")));
    // `file mkdir` goes through the link. macOS has /tmp as such a link.
    try std.testing.expectEqualStrings("1 1", try it.str(try it.eval("file mkdir lnk/a/b; file mkdir lnk; list [file isdirectory real/a/b] [file isdirectory lnk/a]")));
    // `file delete -force` removes a link and keeps its target: the
    // folder `out` and its file stay.
    try std.testing.expectEqualStrings("0 1 0", try it.str(try it.eval("file mkdir out tree; close [open out/keep.txt w]; file link -symbolic tree/to-out [file join $d out]; file link -symbolic tree/dangling [file join $d out keep.txt]; file delete -force tree; set r [list [file exists tree] [file exists out/keep.txt]]; file link -symbolic one out; file delete one; lappend r [file exists one]")));
    // The root folder follows no link.
    _ = try it.eval("cd $d/../..");
    try std.testing.expectEqualStrings(top, try it.str(try it.eval("pwd")));
    try tcl.fsroot.setRoot(&it, try testkit.own(it.alloc(), ".zig-cache/ztcl-follow-test"));
    try std.testing.expectEqualStrings("0 link", try it.str(try it.eval("file lstat lnk l; list [file isdirectory lnk] $l(type)")));
}

test "file normalize in host mode resolves each link but the last name, as tclsh" {
    if (!tcl.fileattr.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setHost(&it);
    _ = try it.eval(try testkit.own(it.alloc(), "set d [file normalize [file join [pwd] .zig-cache ztcl-normalize-test]]; file delete -force $d; file mkdir $d/real/sub $d/real/d2"));
    defer testkit.removeOwn("ztcl-normalize-test");
    const d = try it.str(try it.eval("set d"));
    const linux = tcl.sys.os;
    for ([_][2][]const u8{ .{ "link", "real" }, .{ "link2", "link" }, .{ "sublink", "real/sub" }, .{ "loopa", "loopb" }, .{ "loopb", "loopa" }, .{ "real/up", "../real" } }) |l| {
        const name = try std.fmt.allocPrintSentinel(it.alloc(), "{s}/{s}", .{ d, l[0] }, 0);
        const target = try it.alloc().dupeSentinel(u8, l[1], 0);
        try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat(target, linux.AT.FDCWD, name)));
    }
    // The lines of tclsh 8.6.16 for the same tree (ztcl#1322).
    try std.testing.expectEqualStrings(
        "real/sub link real/sub link2 real real real/d2 real/missing/x real/sub/missing loopa/x loopa real/sub real/up real/sub real/sub sublink real/sub/x",
        try it.str(try it.eval(
            \\set out {}
            \\foreach p {link/sub link link2/sub link2 link/../real sublink/.. link/sub/../d2 link/missing/x link/sub/missing loopa/x loopa real/up/sub real/up link/./sub link2/sub/. sublink sublink/x} {
            \\    lappend out [string range [file normalize $d/$p] [string length $d/] end]
            \\}
            \\set out
        )),
    );
}

test "file link, readlink, attributes, and a new mtime and atime in host mode and the root folder" {
    if (!tcl.fileattr.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setHost(&it);
    _ = try it.eval(try testkit.own(it.alloc(), "set d [file join [pwd] .zig-cache ztcl-attr-test]; file delete -force $d; file mkdir $d; close [open $d/n.txt w]"));
    // The test moves its root into the folder, so the delete runs in a
    // host interpreter of its own.
    defer testkit.removeOwn("ztcl-attr-test");
    const top = try std.testing.allocator.dupe(u8, try it.str(try it.eval("pwd")));
    defer std.testing.allocator.free(top);
    try std.testing.expectEqualStrings("1700000000 1600000000 1700000000", try it.str(try it.eval("list [file mtime $d/n.txt 1700000000] [file atime $d/n.txt 1600000000] [file mtime $d/n.txt]")));
    try std.testing.expectEqualStrings("00600 00640 00744", try it.str(try it.eval("file attributes $d/n.txt -permissions 0600; set r [file attributes $d/n.txt -perm]; file attributes $d/n.txt -permissions rw-r-----; lappend r [file attributes $d/n.txt -permissions]; file attributes $d/n.txt -permissions u+wx,o+r; lappend r [file attributes $d/n.txt -permissions]")));
    try std.testing.expectEqualStrings(if (@import("builtin").os.tag == .macos) "-group -owner -permissions -readonly -creator -type -hidden -rsrclength" else "-group -owner -permissions", try it.str(try it.eval("dict keys [file attributes $d/n.txt]")));
    try std.testing.expectEqualStrings("n.txt n.txt n.txt", try it.str(try it.eval("cd $d; list [file link -symbolic lnk n.txt] [file readlink lnk] [file link lnk]")));
    // The SELinux policy of Android refuses a hard link to the shell and to an app.
    if (comptime !@import("builtin").abi.isAndroid()) try std.testing.expectEqualStrings("n.txt 2", try it.str(try it.eval("list [file link -hard h n.txt] [file stat n.txt s; set s(nlink)]")));
    // A relative target of a symbolic link is a path from the folder of
    // the link, and of a hard link from the current folder (fCmd-28.21).
    if (comptime @import("builtin").os.tag != .windows) try std.testing.expectEqualStrings("../n.txt 1 0", try it.str(try it.eval("file mkdir sub; list [file link -symbolic sub/up ../n.txt] [catch {file link -symbolic sub/l3 n.txt}] [catch {file link -hard sub/h2 n.txt}]")));
    const errs = [_][3][]const u8{
        .{ "file link -symbolic lnk n.txt", "could not create new link \"lnk\": that path already exists", "POSIX EEXIST {file already exists}" },
        .{ "file link -symbolic l2 nope.txt", "could not create new link \"l2\": target \"nope.txt\" doesn't exist", "POSIX ENOENT {no such file or directory}" },
        .{ "file readlink n.txt", "could not read link \"n.txt\": invalid argument", "POSIX EINVAL {invalid argument}" },
        .{ "file link -bogus a b", "bad option \"-bogus\": must be -symbolic or -hard", "TCL LOOKUP INDEX option -bogus" },
        .{ "file attributes n.txt -bogus", if (@import("builtin").os.tag == .macos) "bad option \"-bogus\": must be -group, -owner, -permissions, -readonly, -creator, -type, -hidden, or -rsrclength" else "bad option \"-bogus\": must be -group, -owner, or -permissions", "TCL LOOKUP INDEX option -bogus" },
        .{ "file attributes n.txt -permissions zz", "unknown permission string format \"zz\"", "TCL VALUE PERMISSION" },
        .{ "file attributes n.txt -owner nosuchuserx", "could not set owner for file \"n.txt\": user \"nosuchuserx\" does not exist", "TCL OPERATION SETOWN NO_USER" },
        .{ "file mtime nope.txt 5", "could not read \"nope.txt\": no such file or directory", "POSIX ENOENT {no such file or directory}" },
    };
    for (errs) |c| {
        try std.testing.expectError(error.TclError, it.eval(c[0]));
        try std.testing.expectEqualStrings(c[1], try it.str(it.result));
        try std.testing.expectEqualStrings(c[2], try it.str(it.err.code));
    }
    // A symbolic link of the host in a root folder, to a file outside it.
    _ = try it.eval("close [open out.txt w]; file attributes out.txt -permissions 0644; file mkdir jail; file link -symbolic jail/esc [file join [pwd] out.txt]");
    // The root folder makes no links and shows the text of none.
    _ = try it.eval("set ::own [list [file attributes n.txt -owner] [file attributes n.txt -group]]; cd ../..");
    try tcl.fsroot.setRoot(&it, try testkit.own(it.alloc(), ".zig-cache/ztcl-attr-test"));
    // The names of the owner and the group come from the lists of the
    // host below a root folder too, as Tcl gives them.
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("expr {[list [file attributes n.txt -owner] [file attributes n.txt -group]] eq $::own}")));
    try std.testing.expectError(error.TclError, it.eval("file link -symbolic l3 n.txt"));
    try std.testing.expectEqualStrings("could not create new link \"l3\": links are not available in the root folder", try it.str(it.result));
    try std.testing.expectError(error.TclError, it.eval("file readlink lnk"));
    try std.testing.expectEqualStrings("could not read link \"lnk\": invalid argument", try it.str(it.result));
    try std.testing.expectEqualStrings("1700000000", try it.str(try it.eval("file mtime n.txt 1700000000")));
    // A change through a symbolic link of the host stays inside the root.
    try tcl.fsroot.setRoot(&it, try testkit.own(it.alloc(), ".zig-cache/ztcl-attr-test/jail"));
    try std.testing.expectError(error.TclError, it.eval("file attributes esc -permissions 0600"));
    try std.testing.expect(std.mem.endsWith(u8, try it.str(it.result), ": permission denied"));
    // The path of a kernel with no fchmodat2: a descriptor with O_PATH
    // and O_NOFOLLOW, and the /proc/self/fd name of it.
    if (@import("builtin").os.tag == .linux) {
        tcl.fileattr.test_no_fchmodat2 = true;
        defer tcl.fileattr.test_no_fchmodat2 = false;
        try std.testing.expectError(error.TclError, it.eval("file attributes esc -permissions 0600"));
        try std.testing.expect(std.mem.endsWith(u8, try it.str(it.result), ": permission denied"));
        try std.testing.expectEqualStrings("00700", try it.str(try it.eval("close [open in.txt w]; file attributes in.txt -permissions 0700; file attributes in.txt -permissions")));
    }
    // A new time goes to the link itself.
    try std.testing.expectEqualStrings("5", try it.str(try it.eval("file mtime esc 5")));
    try tcl.fsroot.setRoot(&it, try testkit.own(it.alloc(), ".zig-cache/ztcl-attr-test"));
    try std.testing.expectEqualStrings("00644", try it.str(try it.eval("file attributes out.txt -permissions")));
    try std.testing.expect(!std.mem.eql(u8, "5", try it.str(try it.eval("file mtime out.txt"))));
}

test "readFile, writeFile, and foreachLine exist in 9.1 only, and read and write a file" {
    if (!tcl.fsroot.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    try tcl.fsroot.setRoot(&it, ".zig-cache");
    try it.setTclVersion(.v9_1);
    const cases = [_][2][]const u8{
        .{ "lsort [info commands *File*]", "readFile writeFile" },
        // A new name of the command works too.
        .{ "rename readFile slurp; writeFile tip670.txt x; set r [slurp tip670.txt]; rename slurp readFile; set r", "x" },
        .{ "writeFile tip670.txt \"one\\ntwo\\n\"", "" },
        .{ "readFile tip670.txt", "one\ntwo\n" },
        .{ "readFile tip670.txt t", "one\ntwo\n" },
        .{ "set out {}; foreachLine line tip670.txt {lappend out <$line>}; set out", "<one> <two>" },
        // break ends the loop, continue goes to the next line, and the
        // variable is a variable of the caller.
        .{ "set out {}; foreachLine l tip670.txt {if {$l eq \"one\"} continue; lappend out $l; break}; list $out $l", "two two" },
        .{ "proc p {} {foreachLine x tip670.txt {append r $x}; set r}; p", "onetwo" },
        .{ "proc p {} {foreachLine x tip670.txt {return $x}; return none}; p", "one" },
        // The binary mode writes and reads the bytes with no translation.
        .{ "writeFile tip670.bin binary \\x00\\xff\\r\\n; binary scan [readFile tip670.bin b] H* h; set h", "00ff0d0a" },
        .{ "writeFile tip670.txt text x; readFile tip670.txt", "x" },
        .{ "catch {readFile tip670.txt bogus} m o; list $m [dict get $o -errorcode]", "{bad mode \"bogus\": must be binary or text} {TCL LOOKUP MODE bogus}" },
        .{ "catch {writeFile tip670.txt x y} m; set m", "bad mode \"x\": must be binary or text" },
        .{ "catch {readFile tip670.txt {}} m; set m", "ambiguous mode \"\": must be binary or text" },
        .{ "catch {readFile} m; set m", "wrong # args: should be \"readFile filename ?mode?\"" },
        .{ "catch {writeFile a} m o; list $m [dict get $o -errorcode]", "{wrong # args: should be \"writeFile filename ?mode? data\"} {TCL WRONGARGS}" },
        .{ "catch {foreachLine a b} m; set m", "wrong # args: should be \"foreachLine varName filename body\"" },
        .{ "catch {readFile tip670-none.txt} m; string match {couldn't open \"tip670-none.txt\": *} $m", "1" },
        // An error of the body closes the file: each channel is gone.
        .{ "set before [chan names]; catch {foreachLine l tip670.txt {error boom}} m; list $m [expr {[chan names] eq $before}]", "boom 1" },
        .{ "file delete tip670.txt tip670.bin", "" },
    };
    for (cases) |c| {
        const got = it.str(it.eval(c[0]) catch |e| {
            std.debug.print("{s}: {s}: {s}\n", .{ c[0], @errorName(e), it.str(it.result) catch "" });
            return e;
        }) catch "";
        try std.testing.expectEqualStrings(c[1], got);
    }
    // 8.6 has no such command, and a proc of the script stays.
    _ = try it.eval("proc writeFile {args} {return mine}");
    try it.setTclVersion(.v8_6);
    try std.testing.expectEqualStrings("writeFile", try it.str(try it.eval("lsort [info commands *File*]")));
    try std.testing.expectEqualStrings("", try it.str(try it.eval("info commands foreachLine")));
    try it.setTclVersion(.v9_1);
    try std.testing.expectEqualStrings("mine readFile", try it.str(try it.eval("list [writeFile] [info commands readFile]")));
}

test "info hostname gives localhost with no capability" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // A script with no capability reads no name of the host.
    try std.testing.expectEqualStrings("localhost", try it.str(try it.eval("info hostname")));
    try std.testing.expectEqualStrings("wrong # args: should be \"info hostname\"", try it.str(try it.eval("catch {info hostname x} m; set m")));
    // A capability that reads no fact of the network or the environment
    // changes no value.
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.clock) | @backingInt(cap.package));
    try std.testing.expectEqualStrings("localhost", try it.str(try it.eval("info hostname")));
    // With `env`, a system with uname gives its node name, which is no
    // empty text.
    try it.allow(@backingInt(cap.env));
    const name = try it.str(try it.eval("info hostname"));
    try std.testing.expect(name.len > 0);
    // Windows gives the DNS name of the machine in lower case, as tclsh
    // does, so a lock of `./dev land` names the same host (#2479).
    if (@import("builtin").os.tag == .windows) {
        try std.testing.expect(!std.mem.eql(u8, name, "localhost"));
        for (name) |c| try std.testing.expect(!std.ascii.isUpper(c));
    }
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

test "lseq gives an error for a range or a count above the limit of a list" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    const too_long = "max length of a Tcl list exceeded";
    // The length of each range does not fit in 64 bits, or the division
    // by -1 overflowed: a release build ended with SIGFPE for the first.
    for ([_][]const u8{
        "lseq 0 to -9223372036854775808 by -1",
        "lseq 0 9223372036854775807",
        "lseq 0 to 9223372036854775807 by 1",
        "lseq -9223372036854775808 9223372036854775807",
        "lseq 9223372036854775807 to -9223372036854775808 by -1",
        // An infinite start and end: a NaN distance (lseq-4.21.1).
        "lseq Inf Inf",
        "lseq -Inf -Inf",
    }) |script| {
        const text = try std.fmt.allocPrint(std.testing.allocator, "catch {{{s}}} r; set r", .{script});
        defer std.testing.allocator.free(text);
        try std.testing.expectEqualStrings(too_long, try it.str(try it.eval(text)));
    }
    // A count that is no integer is an error of Tcl 9.1 (lseq-bug-f4a4bd7f1070-1).
    try std.testing.expectEqualStrings("expected integer but got \"1e308\"", try it.str(try it.eval("catch {lseq 1 count 1e308} r; set r")));
    try std.testing.expectEqualStrings("expected integer but got \"inf\"", try it.str(try it.eval("catch {lseq 1 count inf} r; set r")));
    // The ends of the range of 64 bits with a short list.
    try std.testing.expectEqualStrings("9223372036854775805 9223372036854775806 9223372036854775807", try it.str(try it.eval("lseq 9223372036854775805 9223372036854775807")));
    try std.testing.expectEqualStrings("-9223372036854775807 -9223372036854775808", try it.str(try it.eval("lseq -9223372036854775807 to -9223372036854775808 by -1")));
    // A count below 1 gives no element, and a count of 2.0 is the integer 2.
    try std.testing.expectEqualStrings("{} {} {1 2}", try it.str(try it.eval("list [lseq 1 count -1] [lseq 1 count 0] [lseq 1 count 2.0]")));
}

test "an index at the edge of 64 bits does not overflow in the list and string commands" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    // The index is the largest 64-bit integer, and each command added 1
    // before its clamp: a panic with safety checks, and a wrong result
    // with none.
    const cases = [_][2][]const u8{
        .{ "linsert {a b c} end+9223372036854775807 x", "a b c x" },
        .{ "lreplace {a b c d} 0 9223372036854775807 x", "x" },
        .{ "set L {a b c}; ledit L 0 9223372036854775807 x; set L", "x" },
        .{ "string insert abc end+9223372036854775807 x", "abcx" },
        .{ "string last b abcb 9223372036854775807", "3" },
        // The same commands inside the range.
        .{ "linsert {a b c} end x", "a b c x" },
        .{ "linsert {a b c} end-1 x", "a b x c" },
        .{ "lreplace {a b c d} 1 2 x", "a x d" },
        .{ "string insert abc end x", "abcx" },
        .{ "string insert abc end-1 x", "abxc" },
        .{ "string last b abcb 2", "1" },
    };
    for (cases) |c| try std.testing.expectEqualStrings(c[1], try it.str(try it.eval(c[0])));
}

test "the word break commands take a start at the edge of 64 bits" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // The `ztcl` program follows Tcl 9.1, where the start is a 64-bit integer.
    try it.setTclVersion(.v9_1);
    const cases = [_][2][]const u8{
        // The two commands of the issue: an overflow with safety checks.
        .{ "tcl_wordBreakAfter {ab cd} 9223372036854775807", "-1" },
        .{ "tcl_startOfPreviousWord {ab cd} -9223372036854775808", "-1" },
        // Each command at both edges.
        .{ "tcl_wordBreakAfter {ab cd} -9223372036854775808", "2" },
        .{ "tcl_wordBreakBefore {ab cd} 9223372036854775807", "3" },
        .{ "tcl_wordBreakBefore {ab cd} -9223372036854775808", "-1" },
        .{ "tcl_endOfWord {ab cd} 9223372036854775807", "-1" },
        .{ "tcl_endOfWord {ab cd} -9223372036854775808", "2" },
        .{ "tcl_startOfNextWord {ab cd} 9223372036854775807", "-1" },
        .{ "tcl_startOfNextWord {ab cd} -9223372036854775808", "3" },
        .{ "tcl_startOfPreviousWord {ab cd} 9223372036854775807", "3" },
        // A start inside the text.
        .{ "tcl_wordBreakAfter {ab cd} 0", "2" },
        .{ "tcl_startOfPreviousWord {ab cd} 4", "3" },
    };
    for (cases) |c| {
        std.testing.expectEqualStrings(c[1], try it.str(try it.eval(c[0]))) catch |e| {
            std.debug.print("in: {s}\n", .{c[0]});
            return e;
        };
    }
}

test "return -level takes a level above 32 bits" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // The cast of the level to 32 bits gave a panic with safety checks,
    // and the level 0 with none: `catch` then gave the code 0.
    const cases = [_][2][]const u8{
        .{ "catch {return -level 4294967296 x} r; list $r", "x" },
        .{ "catch {return -level 4294967296 x}", "2" },
        .{ "catch {return -level 9223372036854775807 x}", "2" },
        .{ "catch {return -level 2147483648 x}", "2" },
        .{ "catch {return -level 4294967295 x}", "2" },
        .{ "catch {return -level 1 x}", "2" },
        .{ "catch {return -level 0 x}", "0" },
        .{ "proc p {} {return -level 4294967296 x}; catch {p}", "2" },
        .{ "catch {return -level -1 x} r; set r", "bad -level value: expected non-negative integer but got \"-1\"" },
    };
    for (cases) |c| {
        std.testing.expectEqualStrings(c[1], try it.str(try it.eval(c[0]))) catch |e| {
            std.debug.print("in: {s}\n", .{c[0]});
            return e;
        };
    }
}

test "string compare skips a common start and keeps the order of code points" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cases = [_][2][]const u8{
        .{ "string compare [string repeat a 1000]x [string repeat a 1000]y", "-1" },
        .{ "string compare [string repeat a 1000]y [string repeat a 1000]x", "1" },
        .{ "string compare [string repeat a 1000] [string repeat a 1000]", "0" },
        .{ "string compare [string repeat a 1000] [string repeat a 1000]b", "-1" },
        .{ "string compare [string repeat a 1000]b [string repeat a 1000]", "1" },
        // The difference is in the second or third byte of a character.
        .{ "string compare ab\\u00e9 ab\\u00e8", "1" },
        .{ "string compare ab\\u00e8 ab\\u00e9", "-1" },
        .{ "string compare \\u20ac\\u20ac \\u20ac\\u20ad", "-1" },
        .{ "string compare \\u20ac\\u2100 \\u20ac\\u20ff", "1" },
        .{ "string compare \\u00e9 \\u00e9x", "-1" },
        .{ "string compare \\u00e9z \\u20ac", "-1" },
        // -length counts characters, also after characters of 2 bytes.
        .{ "string compare -length 1000 [string repeat a 1000]x [string repeat a 1000]y", "0" },
        .{ "string compare -length 1001 [string repeat a 1000]x [string repeat a 1000]y", "-1" },
        .{ "string compare -length 3 \\u00e9\\u00e9\\u00e9a \\u00e9\\u00e9\\u00e9b", "0" },
        .{ "string compare -length 4 \\u00e9\\u00e9\\u00e9a \\u00e9\\u00e9\\u00e9b", "-1" },
        .{ "string compare -length 2 a\\u00e9x a\\u00e9y", "0" },
        .{ "string compare -length 0 a b", "0" },
        // -nocase with a common start, and with a difference of case in it.
        .{ "string compare -nocase [string repeat a 100]X [string repeat a 100]x", "0" },
        .{ "string compare -nocase [string repeat A 100]x [string repeat a 100]Y", "-1" },
        .{ "string compare -nocase -length 3 \\u00c9\\u00e9ab \\u00e9\\u00c9Ac", "0" },
        .{ "string compare -nocase ab\\u00c9z ab\\u00e9Y", "1" },
    };
    for (cases) |c| {
        std.testing.expectEqualStrings(c[1], try it.str(try it.eval(c[0]))) catch |e| {
            std.debug.print("in: {s}\n", .{c[0]});
            return e;
        };
    }
}

test "the number forms of Tcl 9.1 stay the same with the early end for a text that is no number" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    const cases = [_][2][]const u8{
        .{ "expr {1_000 + 1}", "1001" },
        .{ "expr {0d10 + 1}", "11" },
        .{ "expr {-1_0 + 1}", "-9" },
        .{ "expr {+0x1_f + 1}", "32" },
        .{ "expr {.5_0 + 1}", "1.5" },
        .{ "expr {\" 1_0 \" + 1}", "11" },
        .{ "expr {-.2_5 * 4}", "-1.0" },
        .{ "expr {0b1_1 + 0o1_7}", "18" },
        .{ "expr {\"-0D1_2\" + 0}", "-12" },
        .{ "expr {\"1_0\" == \"10\"}", "1" },
        // A text that is no number: the compare of strings.
        .{ "expr {\"x1_0\" == \"x10\"}", "0" },
        .{ "expr {\"a_1\" < \"b\"}", "1" },
        .{ "expr {\"_1\" < \"a\"}", "1" },
        .{ "expr {\"abc\" >= \"abd\"}", "0" },
        .{ "set a [string repeat a 1000]x; set b [string repeat a 1000]y; list [expr {$a < $b}] [expr {$a > $b}] [expr {$a <= $a}] [expr {$b >= $a}]", "1 0 1 1" },
    };
    for (cases) |c| {
        std.testing.expectEqualStrings(c[1], try it.str(try it.eval(c[0]))) catch |e| {
            std.debug.print("in: {s}\n", .{c[0]});
            return e;
        };
    }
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

test "byteAt and charAt give the offsets of byteOf and charCount from each last place" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cmds = @import("cmds.zig");
    // A long string with characters of 1 to 4 bytes, in the heap of the
    // interpreter, so the last place of an index is kept.
    const units = [_][]const u8{ "a", "b", " ", "\n", "\u{e9}", "\u{f6}", "\u{65e5}", "\u{20ac}", "\u{1F600}", "z" };
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(std.testing.allocator);
    var seed: u32 = 12345;
    for (0..6000) |_| {
        seed = seed *% 1103515245 +% 12345;
        try text.appendSlice(std.testing.allocator, units[(seed >> 8) % units.len]);
    }
    const s = try it.alloc().dupe(u8, text.items);
    const n = cmds.charCountOf(&it, s);
    try std.testing.expect(n < s.len);
    // Random indexes, then a walk up and a walk down: each result is the
    // result of the scan from the start.
    for (0..4000) |i| {
        seed = seed *% 1103515245 +% 12345;
        const k: usize = switch (i % 4) {
            0 => (seed >> 4) % (n + 3),
            1 => i,
            2 => n -| i,
            else => (seed >> 4) % 64,
        };
        const want = cmds.byteOf(s, n, k);
        try std.testing.expectEqual(want, cmds.byteAt(&it, s, n, k));
        if (want < s.len) try std.testing.expectEqual(k, cmds.charAt(&it, s, n, want));
    }
    try std.testing.expectEqual(n, cmds.charAt(&it, s, n, s.len));
    // The place of a string stays its own: a second string between the calls.
    const other = try it.alloc().dupe(u8, text.items[0 .. text.items.len / 2]);
    const on = cmds.charCountOf(&it, other);
    try std.testing.expectEqual(cmds.byteOf(other, on, 700), cmds.byteAt(&it, other, on, 700));
    try std.testing.expectEqual(cmds.byteOf(s, n, 701), cmds.byteAt(&it, s, n, 701));
    // A string that starts inside a character has the offsets of byteOf.
    const cut = try it.alloc().dupe(u8, text.items[1..]);
    var odd = try it.alloc().alloc(u8, 400);
    @memset(odd, 0xA9);
    @memcpy(odd[10..300], cut[0..290]);
    const cn = cmds.charCount(odd);
    for ([_]usize{ 0, 1, 5, 100, 250 }) |k| try std.testing.expectEqual(cmds.byteOf(odd, cn, k), cmds.byteAt(&it, odd, cn, k));
    // The script level: the same results before and after a collection.
    const script =
        \\set s [string repeat "ab\u00e9d \u65e5\u672c\n" 500]
        \\set r {}
        \\foreach k {0 1 7 8 2000 3999 4000 1234 12 3998} {lappend r [string index $s $k] [string range $s $k [expr {$k + 2}]] [string first \u65e5 $s $k]}
        \\set r
    ;
    const first = try std.testing.allocator.dupe(u8, try it.str(try it.eval(script)));
    defer std.testing.allocator.free(first);
    it.setGcStress(1);
    try std.testing.expectEqualStrings(first, try it.str(try it.eval(script)));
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

test "upvar, namespace upvar, and global in a namespace eval make a variable of the namespace" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cases = [_][2][]const u8{
        // The three results of the issue: `x 1`, `x 1`, and 1 in tclsh.
        .{ "namespace eval a {variable ids {x 1}}; namespace eval b {upvar #0 ::a::ids ids}; set b::ids", "x 1" },
        .{ "namespace eval c {namespace upvar ::a ids ids}; set c::ids", "x 1" },
        .{ "proc p {} {return [dict exists $c::ids x]}; p", "1" },
        // The link stays for a later `namespace eval`, and the namespace
        // lists it.
        .{ "namespace eval b {set ids}", "x 1" },
        .{ "list [info exists b::ids] [info exists ::b::ids] [info vars b::*]", "1 1 ::b::ids" },
        // A write through the link changes the variable that it names.
        .{ "set b::ids {y 2}; set a::ids", "y 2" },
        .{ "namespace eval b {lappend ids z}; set a::ids", "y 2 z" },
        // `upvar 0`, `global`, and a link on a variable of `variable`.
        .{ "namespace eval d {upvar 0 ::a::ids other}; set d::other", "y 2 z" },
        // `global` outside a proc does nothing (Tcl_GlobalObjCmd of
        // tclVar.c): gx is a variable of the namespace.
        .{ "namespace eval e {global gx; set gx 5}; list [set e::gx] [info exists ::gx]", "5 0" },
        .{ "namespace eval f {variable v; upvar #0 ::a::ids v}; set f::v", "y 2 z" },
        // A variable with a value is no link.
        .{ "namespace eval g {variable w 1}; catch {namespace eval g {upvar #0 ::a::ids w}} m; set m", "variable \"w\" already exists" },
        // The end of the namespace of the link keeps the other variable.
        .{ "namespace delete b; list [info exists b::ids] [set a::ids]", "0 {y 2 z}" },
        // In a proc, a link is a local variable, as before.
        .{ "proc q {} {upvar #0 ::a::ids ids; return $ids}; list [q] [info exists ::ids]", "{y 2 z} 0" },
        .{ "namespace eval h {proc r {} {upvar #0 ::a::ids ids; return $ids}}; list [h::r] [info exists h::ids]", "{y 2 z} 0" },
    };
    for (cases) |c| {
        std.testing.expectEqualStrings(c[1], try it.str(try it.eval(c[0]))) catch |e| {
            std.debug.print("in: {s}\n", .{c[0]});
            return e;
        };
    }
}

test "errorline: a catch in a proc and return -options (#2424)" {
    try check(&.{
        // -errorline of a catch in a proc counts from the first line of the
        // body, as Tcl compiles the catch into the body.
        .{ "proc d {} {set x 1; error boom}; proc e {} {\nset z 0\nif {[catch {d} r o]} {return [dict get $o -errorline]}\n}; e", "3" },
        .{ "proc d {} {error boom}; proc e {} {\nset z 0\ncatch {\n  set q 1\n  d\n} r o\ndict get $o -errorline\n}; e", "5" },
        // return -options with -errorline gives the line of the proc in the
        // trace, also inside an if.
        .{ "proc m {} {\nif {[catch {error boom} r o]} {\nif 1 {return -options $o $r}\n}\n}; catch m x o; lindex [split [dict get $o -errorinfo] \\n] end-2", "    (procedure \"m\" line 2)" },
        // A later error of another proc has its own line again.
        .{ "proc n {} {\nset a 1\nerror later\n}; catch n x o; lindex [split [dict get $o -errorinfo] \\n] end-2", "    (procedure \"n\" line 3)" },
    });
}

test "info frame: levels, places, and coroutines" {
    try check(&.{
        .{ "info frame", "1" },
        .{ "proc f {} {info frame}; f", "2" },
        .{ "proc f {} {\n  set a(3) ok\n  subst {$a([dict get [info frame 0] line])}\n}; f", "ok" },
        // A proc whose body is a variable: the line of a command in the arm
        // of a switch, in a braced expression, and in a catch (#2413,
        // #2414, #2415).
        .{ "proc at {} {dict get [info frame -1] line}; proc f {} {set b {\nset w b\nswitch $w { b {\n set v [at] } }\nset v}; proc g {} $b; g}; f", "4" },
        .{ "proc at {} {dict get [info frame -1] line}; proc f {} {set b {\nset v [expr {\n  [at]}]\nset v}; proc g {} $b; g}; f", "3" },
        .{ "proc at {} {dict get [info frame -1] line}; proc f {} {set b {\ncatch { switch x { x {\n set v [at] } } }\nset v}; proc g {} $b; g}; f", "3" },
        .{ "proc at {} {dict get [info frame -1] line}; proc f {} {set b {\nset w b\nforeach i 1 { catch { switch $w { b {\n set v [at] } } } }\nset v}; proc g {} $b; g}; f", "4" },
        .{ "eval {info frame}", "2" },
        .{ "proc f {} {if 1 {info frame}}; f", "2" },
        .{ "proc f {} {set b {info frame 0}; proc g {} $b; g}; f", "type proc line 1 cmd {info frame 0} proc ::g level 0" },
        .{ "proc f {} \"\n\n  info frame 0\"; f", "type proc line 3 cmd {info frame 0} proc ::f level 0" },
        .{ "proc f {} {g}; proc g {} {info frame -1}; dict get [f] cmd", "g" },
        .{ "proc f {} {uplevel 1 {info frame 0}}; f", "type eval line 1 cmd {info frame 0} proc ::f" },
        .{ "namespace eval a {info frame 0}", "type eval line 1 cmd {info frame 0} level 0" },
        .{ "eval [list info frame 0]", "type eval line 1 cmd {info frame 0} level 0" },
        .{ "apply {{} {info frame 0}}", "type proc line 1 cmd {info frame 0} lambda {{} {info frame 0}} level 0" },
        .{ "info frame 2", "!bad level \"2\"" },
        .{ "info frame -1", "!bad level \"-1\"" },
        .{ "info frame x", "!expected integer but got \"x\"" },
        .{ "info frame 1 2", "!wrong # args: should be \"info frame ?number?\"" },
        .{ "oo::class create c {method m {} {info frame 0}}; [c new] m", "type proc line 1 cmd {info frame 0} method m class ::c level 0" },
        // A command substitution of `subst` is a level of type eval, but
        // Tcl compiles the subst of a literal word in a proc into its
        // level (#982).
        .{ "subst {[info frame 0]}", "type eval line 1 cmd {info frame 0} level 0" },
        .{ "proc f {} {\n\n subst {[info frame 0]}}; f", "type proc line 3 cmd {info frame 0} proc ::f level 0" },
        .{ "proc f {} {set x {[info frame 0]}; subst $x}; f", "type eval line 1 cmd {info frame 0} proc ::f level 0" },
        // A word of `{*}` is no literal word that gives a place.
        .{ "eval {*}{info frame 0}", "type eval line 1 cmd {info frame 0} level 0" },
    });
    if (!@import("coro.zig").supported) return;
    try check(&.{
        // A resume joins the levels of the coroutine to the levels of the
        // resumer (Tcl coroutine-3.2).
        .{ "proc a {} {while 1 {yield [info frame]}}; proc b {} foo; coroutine foo a; set l1 [foo]; set l2 [b]; expr {$l2 - $l1}", "1" },
        .{ "dict get [coroutine X coroutine Y info frame 0] cmd", "coroutine X coroutine Y info frame 0" },
    });
}

test "oo::define definitionnamespace of Tcl 9.1 (TIP 524)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    const cases = [_][2][]const u8{
        .{ "namespace eval ::w {proc hello {} {return hi}}; oo::class create Meta {superclass oo::class}; oo::define Meta definitionnamespace ::w; Meta create K; oo::define K hello", "hi" },
        .{ "list [info class definitionnamespace Meta] [info class definitionnamespace Meta -instance] [info class definitionnamespace oo::class]", "::w {} ::oo::define" },
        // The words of ::oo::define are not there.
        .{ "catch {oo::define K method m {} {}} m; set m", "invalid command name \"method\"" },
        .{ "oo::class create P; oo::define P definitionnamespace -i ::w; oo::class create Q {superclass P}; oo::objdefine [Q new] hello", "hi" },
        .{ "oo::define P definitionnamespace -instance {}; info class definitionnamespace P -instance", "" },
        .{ "catch {oo::define P definitionnamespace -x ::w} m o; list $m [dict get $o -errorcode]", "{bad kind \"-x\": must be -class or -instance} {TCL LOOKUP INDEX kind -x}" },
        .{ "catch {oo::define oo::object definitionnamespace ::w} m; set m", "may not modify the definition namespace of the root classes" },
        .{ "catch {oo::define P definitionnamespace ::nowhere} m; set m", "namespace \"::nowhere\" not found" },
    };
    for (cases) |c| try expectCase(&it, c[0], c[1]);
}

test "oo::define: the errors of export and of an unknown word (#980)" {
    try check(&.{
        .{ "oo::class create F; catch {oo::define F export} m o; list $m [dict get $o -errorcode]", "{wrong # args: should be \"export name ?name ...?\"} {TCL WRONGARGS}" },
        .{ "oo::class create F; catch {oo::objdefine F unexport} m o; list $m [dict get $o -errorcode]", "{wrong # args: should be \"unexport name ?name ...?\"} {TCL WRONGARGS}" },
        .{ "oo::class create F; catch {oo::define F nosuch} m o; list $m [dict get $o -errorcode]", "{invalid command name \"nosuch\"} {TCL LOOKUP COMMAND nosuch}" },
    });
}

test "coroutine: info coroutine gives the name after a rename (#2405)" {
    try check(&.{
        .{ "proc w {} { set a [info coroutine]; rename [info coroutine] ::fresh; lappend a [info coroutine]; yield; rename ::fresh ::third; lappend a [info coroutine]; yield $a }; coroutine ::first w; set r [::fresh]; ::third; list $r [info commands ::third]", "{::first ::fresh ::third} {}" },
    });
}

test "coroutine: the end removes the imports and the hidden name (#2599)" {
    if (!tcl.coro.supported) return error.SkipZigTest;
    const gone = "list [catch c m o] $m [dict get $o -errorcode] [info commands c] [info commands n::c]";
    const no_c = "1 {invalid command name \"c\"} {TCL LOOKUP COMMAND c} {} {}";
    try check(&.{
        .{ "namespace eval n {namespace export c; proc g {} {yield 1}; coroutine c g}; namespace import n::c; n::c; " ++ gone, no_c },
        .{ "namespace eval n {namespace export c; proc g {} {yield 1}; coroutine c g}; namespace import n::c; c; " ++ gone, no_c },
        // The body ends with an error.
        .{ "namespace eval n {namespace export c; proc g {} {yield 1; error boom}; coroutine c g}; namespace import n::c; list [catch c m] $m [catch c m] $m", "1 boom 1 {invalid command name \"c\"}" },
        // An import of an import.
        .{ "namespace eval n {namespace export c; proc g {} {yield 1}; coroutine c g}; namespace eval m {namespace export c; namespace import ::n::c}; namespace import m::c; n::c; list [info commands m::*] [catch m::c m] $m " ++ "[" ++ gone ++ "]", "{} 1 {invalid command name \"m::c\"} {" ++ no_c ++ "}" },
        // An import of a command with a new name.
        .{ "namespace eval n {namespace export c; proc g {} {yield 1}; coroutine c g}; namespace import n::c; rename n::c n::d; n::d; " ++ gone, no_c },
        // A delete trace calls the import.
        .{ "namespace eval n {namespace export c; proc g {} {yield 1; return R}; coroutine c g}; namespace import n::c; trace add command n::c delete {apply {args {catch ::c ::m}}}; list [c] $m [catch c m] $m", "R {invalid command name \"::c\"} 1 {invalid command name \"c\"}" },
        // A delete trace makes a new command, which takes the import, and
        // a new import.
        .{ "namespace eval n {namespace export c; proc g {} {yield 1}; coroutine c g}; namespace import n::c; trace add command n::c delete {apply {args {proc ::n::c {} {return new}; namespace eval ::k {namespace import ::n::c}}}}; c; list [catch c] [n::c] [k::c]", "0 new new" },
        // Another import keeps its command.
        .{ "namespace eval n {namespace export *; proc g {} {yield 1}; proc p {} {return p}; coroutine c g}; namespace import n::*; c; list [p] [catch c]", "p 1" },
    });
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }) |v| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try it.allow(@backingInt(tcl.interp.Capability.interp));
        const r = try it.eval(
            \\proc g {} {yield 1; return R}
            \\proc two args {list [{*}$args] [catch $args m o] $m [dict get $o -errorcode]}
            \\set out {}
            \\coroutine c g; interp hide {} c
            \\lappend out [two interp invokehidden {} c]
            \\coroutine c g; interp hide {} c tok
            \\lappend out [two interp invokehidden {} tok]
            \\# A visible command has the name of the coroutine.
            \\coroutine c g; interp hide {} c; proc c {} {return visible}
            \\namespace export c; namespace eval k {namespace import ::c}
            \\lappend out [two interp invokehidden {} c] [c] [k::c]
            \\rename c {}
            \\# The command goes back with another name.
            \\coroutine c g; interp hide {} c; interp expose {} c d
            \\lappend out [two d] [interp hidden {}]
            \\# The delete trace of an import makes a command with the name of
            \\# another import.
            \\coroutine c g
            \\foreach n {x y} {namespace eval $n {namespace export c; namespace import ::c}}
            \\namespace eval z {namespace import ::y::c}
            \\interp hide {} c; proc c {} {return other}
            \\trace add command z::c delete {apply {args {foreach n {x y} {catch {rename ::${n}::c {}}; proc ::${n}::c {} {return new}}}}}
            \\interp invokehidden {} c
            \\lappend out [catch x::c m] $m [catch y::c m] $m
            \\# Each import runs its own delete trace.
            \\rename c {}; namespace delete x y z; set fired {}
            \\coroutine c g
            \\foreach n {x y z} {namespace eval $n {namespace import ::c}; trace add command ${n}::c delete [list apply {{n args} {lappend ::fired $n}} $n]}
            \\interp hide {} c; proc c {} {return other}
            \\interp invokehidden {} c
            \\lappend out [lsort $fired]
            \\join $out \n
        );
        try std.testing.expectEqualStrings(
            \\R 1 {invalid hidden command name "c"} {TCL LOOKUP HIDDENTOKEN c}
            \\R 1 {invalid hidden command name "tok"} {TCL LOOKUP HIDDENTOKEN tok}
            \\R 1 {invalid hidden command name "c"} {TCL LOOKUP HIDDENTOKEN c}
            \\visible
            \\visible
            \\R 1 {invalid command name "d"} {TCL LOOKUP COMMAND d}
            \\
            \\0
            \\new
            \\0
            \\new
            \\x y z
        , try it.str(r));
    }
}

test "oo: a forward that reaches itself is an error of the nesting (#2599)" {
    const deep = "1 {too many nested evaluations (infinite loop?)}";
    try check(&.{
        .{ "oo::class create A {forward k my k}; A create a; list [catch {a k} m] $m", deep },
        .{ "oo::class create A {forward p my q; forward q my p}; A create a; list [catch {a p} m] $m", deep },
        .{ "oo::class create A {forward k a k}; A create a; list [catch {a k} m] $m", deep },
        .{ "oo::class create A {forward unknown my}; A create a; list [catch {a foo} m] $m", deep },
        .{ "oo::class create A {superclass oo::class; forward new B new}; A create B {}; list [catch {B new} m] $m", deep },
        // The limit stops only the loop: a call after it works.
        .{ "oo::class create A {forward k my k; forward l my m; method m {} {return ok}}; A create a; catch {a k}; a l", "ok" },
    });
    if (!tcl.coro.supported) return error.SkipZigTest;
    try check(&.{
        .{ "oo::class create A {forward k my k}; A create a; coroutine c apply {{} {yield; list [catch {a k} m] $m}}; c", deep },
    });
    // A coroutine that waits in a forward or in `eval` adds no level to
    // the script that made it.
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.max_depth = 12;
    const r = try it.eval(
        \\oo::class create A {forward y yield}; A create a
        \\proc p {} {return ok}
        \\for {set i 0} {$i < 8} {incr i} {coroutine c$i a y 1; coroutine d$i eval {yield 1; expr 1}}
        \\set out [p]
        \\for {set i 0} {$i < 8} {incr i} {c$i; d$i}
        \\lappend out [p] [info commands {[cd][0-7]}]
    );
    try std.testing.expectEqualStrings("ok ok {}", try it.str(r));
}

test "coroutine: an ended coroutine gives back its stack (#2403)" {
    if (!tcl.coro.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("for {set i 0} {$i < 20} {incr i} { coroutine c$i apply {{} { yield 1; return 2 }}; c$i }");
    // At most 4 stacks wait in the pool for the next coroutine.
    try std.testing.expect(it.coro_stacks.items.len <= 4);
    _ = try it.eval("info commands c*");
    try std.testing.expectEqualStrings("", it.result.str);
}

/// Writes zeros on the native stack below the caller, so that no old
/// word of a call that returned looks like a pointer to the collector.
noinline fn scrubStack() void {
    var buf: [256 * 1024]u8 = undefined;
    @memset(@as(*volatile [256 * 1024]u8, &buf), 0);
}

test "coroutine: ended coroutines keep neither a stack nor the locals of a call (#2412)" {
    if (!tcl.coro.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // The script names each ended coroutine, so a call site still holds
    // its command. A free frame must not keep the 1 MB local of a call.
    _ = try it.eval(
        \\proc w {} { yield; set big [string repeat x 1000000]; string length $big }
        \\proc round {} {
        \\    set s {}
        \\    for {set i 0} {$i < 12} {incr i} { coroutine ::r$i w; append s "::r$i\n" }
        \\    uplevel #0 $s
        \\}
    );
    // The collector scans the native stack, and a word of an old frame can
    // still point at an ended coroutine, so one round can keep a few MB:
    // how many depends on the registers and the stack, not on the script.
    // A leak grows with each round of 12 coroutines (12 MB), and old words
    // do not, so the test compares the memory after 1 and after 4 rounds.
    var used: [4]usize = undefined;
    for (&used) |*u| {
        _ = try it.eval("round");
        scrubStack();
        it.collect();
        u.* = it.memUsed();
    }
    // The pool keeps 4 stacks, and the rest is about 5 MB. The margin
    // holds several strings of 1 MB that old words still name (#2582). It
    // is less than the 12 strings of one round, and in Debug less than
    // one stack of 16 MB, so a leak of either still fails.
    try std.testing.expect(std.mem.min(usize, &used) < 4 * tcl.heap.coro_stack_bytes + (12 << 20));
    try std.testing.expect(used[3] < used[0] + (6 << 20));
}

test "floor and ceil of an integer that a double cannot hold (#2586)" {
    try check(&.{
        .{ "expr {ceil(9007199254740993)}", "9007199254740994.0" },
        .{ "expr {floor(9007199254740993)}", "9007199254740992.0" },
        .{ "expr {floor(-9007199254740993)}", "-9007199254740994.0" },
        .{ "expr {ceil(-9007199254740993)}", "-9007199254740992.0" },
        .{ "expr {floor(9223372036854775807)}", "9.223372036854775e+18" },
        .{ "expr {ceil(9223372036854775807)}", "9.223372036854776e+18" },
        .{ "expr {floor(10**30)}", "9.999999999999999e+29" },
        .{ "list [expr {floor(10**320)}] [expr {ceil(10**320)}]", "1.7976931348623157e+308 Inf" },
        .{ "list [expr {floor(-(10**320))}] [expr {ceil(-(10**320))}]", "-Inf -1.7976931348623157e+308" },
        // tclsh 8.6.14 gives 1.844674407370955e+19, which is below 2^64 - 3.
        .{ "expr {ceil(2**64-3)}", "1.8446744073709552e+19" },
        .{ "list [expr {floor(2**80)}] [expr {ceil(2**80)}]", "1.2089258196146292e+24 1.2089258196146292e+24" },
        .{ "list [expr {floor(7)}] [expr {ceil(-7)}] [expr {floor(-2.5)}] [expr {ceil(Inf)}]", "7.0 -7.0 -3.0 Inf" },
    });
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

test "regexp: a text with a wide character keeps the offsets of its characters (#2404)" {
    try check(&.{
        .{ "set t \"\\u00e9[string repeat abcdefghij 5000]x\"; list [regexp -indices {x$} $t m] $m [string length $t]", "1 {50001 50001} 50002" },
    });
}

test "regexp: no match variables, -all, -inline, and fewer variables than groups (#2489)" {
    try check(&.{
        .{ "regexp {(a)(b)?c} xxabcxx", "1" },
        .{ "regexp -all {(\\d)(\\d)?} a12b3c456", "4" },
        .{ "regexp -inline -all {(\\d)(\\d)?} a12b3c4", "12 1 2 3 3 {} 4 4 {}" },
        .{ "list [regexp {(a)(b)(c)} xabcx m] $m", "1 abc" },
        .{ "list [regexp {(a)(b)(c)} xabcx m g] $m $g", "1 abc a" },
        .{ "regexp -all {a*} baaac", "3" },
        .{ "regexp -all -start 2 {(x)} xxxx", "2" },
        .{ "list [regexp -indices {(b+)} abbbc m g] $m $g", "1 {1 3} {1 3}" },
    });
}

test "regexp: a literal that each match needs, missing, found, after -start, and in regsub (#2489)" {
    try check(&.{
        .{ "regexp {ERROR (\\w+)} {INFO ok\nWARN x}", "0" },
        .{ "list [regexp {ERROR (\\w+)} {INFO ok\nERROR timeout} -> w] $w", "1 timeout" },
        .{ "regexp -start 5 {ab+c} abbcx", "0" },
        .{ "regexp -start 1 {ab+c} xabbcx", "1" },
        .{ "regexp -all {id=\\d+} {id=1 id=22 x}", "2" },
        .{ "regsub -all {to(do)} {a todo b todo} {<\\1>}", "a <do> b <do>" },
        .{ "regsub {miss} abc X", "abc" },
        .{ "regexp {(?:é日)+x} aé日é日x", "1" },
        .{ "regexp -nocase {ERROR} {an error}", "1" },
    });
}

/// A case of `checkOo`: the script, the result of Tcl 9.1, and the
/// result of Tcl 8.6, or null when it is the same.
const OoCase = struct { []const u8, []const u8, ?[]const u8 };

fn checkOo(cases: []const OoCase) !void {
    for (cases) |c| for ([_]tcl.interp.TclVersion{ .v9_1, .v8_6 }) |v| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try it.allow(@backingInt(tcl.interp.Capability.event) | @backingInt(tcl.interp.Capability.interp));
        @import("testkit.zig").fakeEvents(&it);
        it.compute_limit = 10_000_000;
        const got = if (it.eval(c[0])) |r| try it.str(r) else |e| switch (e) {
            error.TclError => try std.fmt.allocPrint(it.alloc(), "!{s}", .{try it.str(it.result)}),
            else => return e,
        };
        const want = if (v == .v9_1) c[1] else c[2] orelse c[1];
        std.testing.expectEqualStrings(want, got) catch |e| {
            std.debug.print("level {s}, script: {s}\n", .{ @tagName(v), c[0] });
            return e;
        };
    };
}

test "oo: an export in a mixin does not change the methods of the class (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {method k {} {return Ak}}; oo::class create M {unexport k}; A create a; oo::objdefine a mixin M; list [a k] [info object methods a -all]", "Ak {destroy k}", null },
        .{ "oo::class create A {method K {} {return Ak}}; oo::class create M {export K}; A create a; oo::objdefine a mixin M; list [catch {a K} m] $m [info object methods a -all]", "1 {unknown method \"K\": must be destroy} destroy", null },
        .{ "oo::class create A {method k {} {return Ak}; unexport k}; oo::class create M {method k {} {list Mk [catch next m] $m}}; A create a; oo::objdefine a mixin M; a k", "Mk 1 {no next method implementation}", null },
        .{ "oo::class create A {method k {} {return Ak}}; oo::class create M {method k {} {return [list Mk [next]]}; unexport k}; A create a; oo::objdefine a mixin M; oo::objdefine a export eval; a k", "Ak", null },
        .{ "oo::class create M {export K}; oo::class create A {mixin M; method K {} {return Ak}}; A create a; list [catch {a K} m] $m [info object methods a -all] [info class methods A -all]", "1 {unknown method \"K\": must be destroy} destroy {K destroy}", "1 {unknown method \"K\": must be K or destroy} {K destroy} {K destroy}" },
        .{ "oo::class create A {method k {} {return Ak}}; oo::class create M {method k {} {return Mk}}; A create a; oo::objdefine a mixin M; oo::objdefine a unexport k; list [catch {a k} m] $m", "0 Mk", "1 {unknown method \"k\": must be destroy}" },
        .{ "oo::class create S {method k {} {return Sk}; unexport k}; oo::class create A {superclass S; method k {} {next}}; oo::class create B {superclass A; unexport k}; oo::class create C {superclass A; export k}; B create b; list [[A new] k] [catch {b k} m] $m [[C new] k]", "Sk 1 {unknown method \"k\": must be destroy} Sk", null },
    });
}

test "oo: info class call and info object call give the chain of a public call (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {method k {} {}; unexport k}; A create a; list [info class call A k] [info object call a k]", "{{unknown unknown ::oo::object {core method: \"unknown\"}}} {{unknown unknown ::oo::object {core method: \"unknown\"}}}", null },
        .{ "oo::class create A {method k {} {}; unexport k}; oo::class create B {superclass A; method k {} {}}; list [info class call B k] [info object call [B new] k]", "{{method k ::B method} {method k ::A method}} {{method k ::B method} {method k ::A method}}", null },
    });
}

test "oo: deletemethod and renamemethod of an export with no method (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {export f; unexport g}; list [catch {oo::define A renamemethod f h} m] $m [catch {oo::define A deletemethod h g} m] $m [catch {oo::define A deletemethod h} m] $m", "0 {} 0 {} 1 {method h does not exist}", null },
        .{ "oo::class create A {export f; method k {} {}}; list [catch {oo::define A renamemethod k f} m o] $m [dict get $o -errorcode] [info class methods A]", "1 {method called f already exists} {TCL OO RENAME_OVER} k", null },
        .{ "oo::class create A; A create a; oo::objdefine a {export f; renamemethod f g; deletemethod g}; list [catch {oo::objdefine a deletemethod g} m] $m", "1 {method g does not exist}", null },
    });
}

test "oo: renamemethod keeps the export state (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {method k {} {return K}; method Z {} {return Z}; renamemethod k K; renamemethod Z z}; A create a; list [info class methods A] [a K] [catch {a z} m] $m", "K K 1 {unknown method \"z\": must be K or destroy}", null },
        .{ "oo::class create A {method k {} {return K}}; list [catch {oo::define A renamemethod k k} m o] $m [dict get $o -errorcode] [catch {oo::define A renamemethod n n} m] $m [info class methods A]", "1 {cannot rename method to itself} {TCL OO RENAME_TO_SELF} 1 {method n does not exist} k", null },
    });
}

test "oo: a constructor that ends with a code other than ok is an error (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {constructor {} {return -code continue L}; destructor {lappend ::l d}}; list [catch {A create a} m o] $m [dict get $o -code] [dict get $o -errorcode] [dict get $o -errorinfo] [info commands a] $l", "1 L 1 NONE {L\n    while executing\n\"A create a\"} {} d", null },
        .{ "oo::class create A {constructor c {return -code $c L}}; lmap c {break return 7} {list [catch {A create a $c} m] $m [info commands a]}", "{1 L {}} {1 L {}} {1 L {}}", null },
        .{ "oo::class create A {constructor {} {return -level 2 L}}; proc p {} {A create a; return P}; list [catch p m] $m [info commands a]", "1 L {}", null },
        .{ "oo::class create A {constructor {} {return -code break L}}; oo::class create B {superclass A; constructor {} {list [catch next m] $m}}; oo::class create C {superclass A; constructor {} {next}}; list [B create b] [catch {C create c} m] $m", "::b 1 {invoked \"break\" outside of a loop}", null },
        .{ "oo::class create A {method <cloned> o {return -code continue L}; destructor {lappend ::l d}}; A create a; set l {}; list [catch {oo::copy a b} m] $m [info commands b] $l", "1 L {} d", null },
    });
}

test "oo: next with no next constructor or destructor is an error (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {constructor {} {next}}; list [catch {A create a} m o] $m [dict get $o -errorcode] [info commands a]", "1 {no next constructor implementation} {TCL OO NOTHING_NEXT} {}", null },
        .{ "oo::class create A {destructor {next}}; A create a; list [catch {a destroy} m o] $m [dict get $o -errorcode] [info commands a]", "1 {no next destructor implementation} {TCL OO NOTHING_NEXT} {}", null },
        .{ "oo::class create A {superclass oo::class; constructor s {next $s; lappend ::r [self next]}}; A create B {method k {} {return K}}; list [[B new] k] $r", "K {{::oo::class <constructor>}}", null },
        .{ "oo::class create A {constructor {} {nextto oo::object}}; list [catch {A new} m o] $m [dict get $o -errorcode]", "1 {constructor has no non-filter implementation by \"oo::object\"} {TCL OO CLASS_NOT_THERE}", null },
        .{ "oo::class create A {constructor {} {lappend ::r 1}; destructor {lappend ::r d1}}; oo::class create B {superclass A; constructor {} {next; nextto B}; destructor {next; nextto B}}; list [catch {B new} m] $m $r", "1 {constructor implementation by \"B\" not reachable from here} {1 d1}", null },
    });
}

test "oo: destroy gives the result of the destructor (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {destructor {return 7}}; oo::class create B {superclass A; destructor {return x[next]}}; list [[A new] destroy] [[B new] destroy] [A destroy]", "7 x7 {}", null },
        .{ "oo::class create A {method destroy {} {return x[next]}; destructor {return 7}; method m {} {my destroy}}; list [[A new] destroy] [[A new] m]", "x7 x7", null },
        .{ "oo::class create A {destructor {return 7}}; A create a; list [rename a {}] [info commands a]", "{} {}", null },
    });
}

test "oo: self, my, and next in a call of an object that ended (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {method m {} {[self] destroy; list [self] [info commands ::a] [self method] [self class] [catch {my k} m] $m [catch next m] $m}; method k {} {}}; A create a; a m", "{} {} m ::A 1 {invalid command name \"my\"} 1 {no next method implementation}", null },
        .{ "oo::class create A {method m {} {A destroy; list [self] [self method] [catch {self class} m] $m [self call]}}; A create a; a m", "{} m 1 {method not defined by a class} {{{method m object method}} 0}", "{} m 0 {} {{{method m {} method}} 0}" },
        .{ "oo::class create A {constructor {} {[self] destroy; lappend ::r [self]}}; list [catch {A create a} m] $m $r", "1 {object deleted in constructor} {{}}", null },
        .{ "oo::class create A {method k {} {return K}; destructor {lappend ::r [my destroy] [self] [info commands ::a] [catch {my k} m] $m; return Z}}; A create a; list [a destroy] $r", "Z {{} {} {} 1 {invalid command name \"my\"}}", null },
        .{ "oo::class create A {method k {} {return K}; destructor {rename [self] {}; lappend ::r [self] [info commands ::a] [catch {my k} m] $m; return Z}}; A create a; list [a destroy] $r", "Z {{} {} 1 {invalid command name \"my\"}}", null },
        .{ "oo::class create A {method k {} {return K}; destructor {namespace delete [namespace current]; lappend ::r [self] [info commands ::a] [catch {my k} m] $m; return Z}}; A create a; list [a destroy] $r", "Z {{} {} 1 {invalid command name \"my\"}}", null },
        .{ "oo::class create A {method k {} {return K}; destructor {A destroy; lappend ::r [self] [info commands ::a] [info commands A] [catch {my k} m] $m; return Z}}; A create a; list [a destroy] $r", "Z {{} {} {} 1 {invalid command name \"my\"}}", null },
        .{ "oo::class create A {method k {} {return K}; destructor {my destroy; lappend ::r [self] [info commands ::a] [my k]}}; A create a; list [rename a {}] $r [info commands a]", "{} {::a {} K} {}", null },
        .{ "oo::class create A {method k {} {return K}; destructor {A destroy; lappend ::r [self] [info commands ::a] [my k]}}; A create a; A create b; list [A destroy] $r [info commands ?]", "{} {::b ::a K} {}", null },
        .{ "oo::class create B {destructor {lappend ::r B}}; oo::class create A {superclass B; destructor {my destroy; lappend ::r [catch next m] $m}}; A create a; a destroy; set r", "1 {no next destructor implementation}", null },
        .{ "oo::class create foo; catch {oo::define foo {self {rename ::foo {}; error E}}} m o; dict get $o -errorinfo", "E\n    while executing\n\"error E\"\n    (in definition script for class object \"::foo\" line 1)\n    invoked from within\n\"self {rename ::foo {}; error E}\"\n    (in definition script for class \"::foo\" line 1)\n    invoked from within\n\"oo::define foo {self {rename ::foo {}; error E}}\"", null },
        .{ "oo::class create A {destructor {A destroy; lappend ::r [catch {self class} m] $m}}; set r {}; A create b; b destroy; set r", "0 {}", null },
        .{ "oo::class create A {constructor {} {A destroy; lappend ::r [catch {self class} m] $m}}; set r {}; catch {A create b}; set r", "0 {}", null },
        .{ "oo::class create A {method m {} {A destroy; lappend ::r [catch {self class} m] $m}}; set r {}; A create b; catch {b m}; set r", "1 {method not defined by a class}", "0 {}" },
        .{ "oo::class create A {destructor {A destroy; lappend ::r [self call]}}; set r {}; A create b; b destroy; set r", "{{{method <destructor> {} method}} 0}", null },
        .{ "oo::class create A {constructor {} {A destroy; lappend ::r [self call]}}; set r {}; catch {A create b}; set r", "{{{method <constructor> {} method}} 0}", null },
        .{ "oo::class create A {method m {} {A destroy; lappend ::r [self call]}}; set r {}; A create b; catch {b m}; set r", "{{{method m object method}} 0}", "{{{method m {} method}} 0}" },
        .{ "oo::class create A {method f args {A destroy; lappend ::r [self call]}; filter f; method m {} {}}; set r {}; A create b; catch {b m}; set r", "{{{filter f object method} {method m object method}} 0}", "{{{filter f {} method} {method m {} method}} 0}" },
    });
}

test "oo: self caller and self read the frame of the method (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {method m {} {list [catch {self caller} m] $m}; method n {} {my m}; method ap {} {apply {o {$o m}} [self]}; method ne {} {namespace eval :: [list [self] m]}; forward f my m; method tc {} {tailcall my m}; method up {} {uplevel 1 [list [self] m]}; method g {} {my f}}; A create a; lmap x {m n ap ne f tc up g} {a $x}", "{1 {caller is not an object}} {0 {::A ::a n}} {1 {caller is not an object}} {1 {caller is not an object}} {1 {caller is not an object}} {1 {caller is not an object}} {1 {caller is not an object}} {0 {::A ::a g}}", null },
        .{ "oo::class create A {method m {} {list [catch {self caller} m] $m}}; oo::class create B {superclass A; method m {} {next}; method k {} {my m}}; B create b; list [b m] [b k]", "{1 {caller is not an object}} {0 {::B ::b k}}", null },
        .{ "oo::class create A {constructor {} {lappend ::r [catch {self caller} m] $m}; destructor {lappend ::r [catch {self caller} m] $m}; method k {} {[A create q] destroy}}; A create a; a k; set r", "1 {caller is not an object} 0 {::A ::a k} 0 {::A ::a k}", null },
        .{ "proc p {} {self method}; oo::class create A {method m {} {uplevel #0 p}; method n {} {q}}; proc q {} {uplevel 1 {self method}}; A create a; list [a n] [catch {a m}]", "n 1", null },
    });
}

test "oo: my with no method goes to a scripted unknown (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {forward unknown my}; A create a; list [catch {a} m] $m [catch {a zz} m] $m", "1 {too many nested evaluations (infinite loop?)} 1 {too many nested evaluations (infinite loop?)}", null },
        .{ "oo::class create A {method unknown args {list U $args [self method]}; method m {} {my}}; A create a; list [a] [a m]", "{U {} unknown} {U {} unknown}", null },
        .{ "oo::class create A {method unknown args {next {*}$args}; method m {} {my}}; A create a; list [catch a m] $m [catch {a m} m] $m [catch {oo::object create b; b} m] $m", "1 {wrong # args: should be \"next method ?arg ...?\"} 1 {wrong # args: should be \"next method ?arg ...?\"} 1 {wrong # args: should be \"b method ?arg ...?\"}", null },
        .{ "oo::class create A {method m {} {my}}; A create a; list [catch {a m} m o] $m [dict get $o -errorcode]", "1 {wrong # args: should be \"my method ?arg ...?\"} {TCL WRONGARGS}", null },
    });
}

test "oo: the users of a mixin are in info class, and end with it (#2599)" {
    try checkOo(&.{
        .{ "oo::class create M; oo::class create A; A create x; M create m; oo::objdefine x mixin M; M create n; oo::define A mixin M; oo::class create S {superclass M}; list [info class instances M] [info class subclasses M] [info class instances M ::x*] [info class subclasses M ::A*]", "{::m ::x ::n} {::S ::A} ::x ::A", null },
        .{ "oo::class create M; oo::class create N; oo::class create A {mixin M}; A create a; oo::objdefine a mixin M N; oo::copy a b; oo::copy A B; list [info class instances M] [info class subclasses M] [oo::define A mixin] [oo::objdefine a mixin N] [info class instances M] [info class subclasses M] [b destroy] [B destroy] [info class instances M] [info class subclasses M] [info class instances N]", "{::a ::b} {::A ::B} {} {} ::b ::B {} {} {} {} ::a", null },
        .{ "oo::class create R {destructor {lappend ::r [self]}}; oo::class create M {superclass R}; M create m1; oo::class create S {superclass M}; oo::class create X {superclass R; mixin M}; R create r1; oo::objdefine r1 mixin M; M create m2; R create r2; oo::objdefine r2 mixin M; S create s1; X create x1; X create x2; M destroy; list $r [info commands {[mrsxMSXR]*[12MSX]}]", "{::x2 ::x1 ::s1 ::r2 ::m2 ::r1 ::m1} {}", null },
        .{ "oo::class create M; M create m; oo::objdefine m mixin M; info class instances M", "::m", null },
    });
}

test "oo: a mixin of an object itself adds no destructor (#2599)" {
    try checkOo(&.{
        .{ "oo::class create M {destructor {lappend ::r M; next}}; oo::class create A {destructor {lappend ::r A}}; A create a; oo::objdefine a mixin M; a destroy; oo::define A mixin M; A create b; b destroy; set r", "A M A", null },
    });
}

test "oo: filter and mixin -append keep a second entry (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {filter m n m}; oo::define A filter -append n; oo::class create O; oo::objdefine O filter k k; list [info class filters A] [info object filters O]", "{m n m n} {k k}", null },
        .{ "oo::class create M; oo::class create A {mixin M}; oo::define A mixin -append M; A create a; oo::objdefine a {mixin M; mixin -append M}; list [info class mixins A] [info object mixins a] [info class instances M] [info class subclasses M]", "!class should only be a direct mixin once", "{::M ::M} {::M ::M} {::a ::a} {::A ::A}" },
        .{ "oo::class create A {method m {} {return m}; method f args {list F [next]}; filter f f}; [A new] m", "F m", null },
    });
}

test "oo: a filter has one place in a chain (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {method m {} {return Am}; method n {} {return An}; filter n}; A create b; oo::objdefine b filter n m; list [info object call b x] [oo::define A method f args {next}] [oo::define A filter n f n] [info class call A x]", "{{filter m ::A method} {filter n ::A method} {unknown unknown ::oo::object {core method: \"unknown\"}}} {} {} {{filter n ::A method} {filter f ::A method} {unknown unknown ::oo::object {core method: \"unknown\"}}}", null },
        .{ "oo::class create D {method f args {next}}; oo::class create A {superclass D; method m args {next}; filter m n}; oo::class create B {superclass A; method m args {next}}; oo::class create C {superclass B; filter m f}; info class call C m", "{filter m ::B method} {filter m ::A method} {filter f ::D method} {method m ::B method} {method m ::A method}", null },
        .{ "oo::class create B {method m args {next}}; oo::class create D {mixin B}; oo::class create C {superclass B; mixin B D}; oo::class create A {mixin C; method m args {return m}}; A create b; oo::objdefine b {method m args {next}; filter m}; info object call b m", "{filter m ::B method} {filter m object method} {filter m ::A method} {method m ::B method} {method m object method} {method m ::A method}", null },
        .{ "oo::class create A; oo::class create C {method m {} {return C}}; oo::define A mixin C; oo::class create B {superclass A; method m {} {list B}}; list [info class call B m] [[B new] m]", "{{method m ::C method} {method m ::B method}} C", null },
    });
}

test "oo: a filter does not run for a call with no method (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {method f args {lappend ::r F$args; next {*}$args}; filter f}; A create a; list [catch {a} m] $m [catch {a zz} m] $m $r", "1 {wrong # args: should be \"a method ?arg ...?\"} 1 {unknown method \"zz\": must be destroy or f} Fzz", null },
        .{ "oo::class create A {method f args {lappend ::r F$args; next {*}$args}; filter f; method unknown args {return U$args}; method g {} {my}}; A create a; list [a] [a zz] [a g] $r", "U Uzz U {Fzz F}", null },
    });
}

test "oo: info object isa typeof and isa mixin (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A; oo::class create M {superclass A}; oo::class create B; B create a; oo::objdefine a mixin M; list [info object isa typeof a A] [info object isa mixin a A] [info object isa typeof a M] [info object isa mixin a M] [info object isa typeof a B] [info object isa mixin a oo::object] [info object class a M]", "0 1 0 1 1 1 1", null },
        .{ "oo::class create A; oo::class create M {mixin A}; oo::class create B {mixin M}; oo::class create C {superclass B}; C create a; list [info object isa typeof a A] [info object isa mixin a A] [info object isa mixin a B]", "1 0 0", null },
    });
}

test "oo: a code of a destructor goes to the background handler (#2599)" {
    try checkOo(&.{
        .{ "proc bgerror m {lappend ::r $m}; oo::class create A {destructor {return -code break R}}; A create a; oo::class create B {destructor {return -code 5 R}}; B create b; oo::class create C {destructor {continue}}; C create c; set r {}; rename a {}; rename b {}; namespace delete [info object namespace c]; update; set r", "{invoked \"break\" outside of a loop} {command returned bad code: 5} {invoked \"continue\" outside of a loop}", null },
    });
}

test "oo: the constructor of a mixin of a superclass runs first (#2599)" {
    try checkOo(&.{
        .{ "oo::class create M {constructor {} {lappend ::r cM; next}; destructor {lappend ::r dM; next}}; oo::class create A {constructor {} {lappend ::r cA; next}; destructor {lappend ::r dA; next}; mixin M}; oo::class create B {superclass A; constructor {} {lappend ::r cB; next}; destructor {lappend ::r dB; next}}; catch {B create b}; catch {oo::define B constructor {} {}; oo::define A constructor {} {}; oo::define M constructor {} {}; B create b}; catch {b destroy}; set r", "cM cB cA dM dB dA dM dB dA", null },
    });
}

test "a return in an event script is a background error (#2599)" {
    try checkOo(&.{
        .{ "proc bgerror m {lappend ::r $m}; oo::class create A {destructor {return -level 2 X}}; A create a; set r {}; rename a {}; update; set r", "{command returned bad code: 2}", null },
        .{ "proc bgerror m {lappend ::r $m}; foreach o {{-level 1 -code 0} {-level 0 -code 0} {-level 2 -code 3} {-level 0 -code 3} {-level 0 -code 7}} {::tcl::Bgerror M $o}; after 0 return; after 9 {set z 1}; vwait z; set r", "{command returned bad code: 2} {command returned bad code: 2} {invoked \"break\" outside of a loop} {command returned bad code: 7} {command returned bad code: 2}", null },
    });
}

test "oo: self filter gives the class or the object with the filter (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {method f args {self filter}}; oo::class create B {superclass A; filter f}; oo::class create C {superclass B; filter f}; C create c; set r [list [[B new] x] [c x]]; oo::objdefine c filter f; lappend r [c x]; oo::objdefine c {filter; method f args {self filter}}; lappend r [c x]; oo::objdefine c {filter f}; lappend r [c x]", "{::B class f} {::C class f} {::c object f} {::c object f} {::c object f}", null },
    });
}

test "oo: a filter of a mixin of a superclass runs first (#2599)" {
    try checkOo(&.{
        .{ "oo::class create D {method x args {next}; filter x}; oo::class create B {mixin D; method k args {next}}; oo::class create C {superclass B; filter k}; list [info class call C m] [info object call [C new] m]", "{{filter x ::D method} {filter k ::B method} {unknown unknown ::oo::object {core method: \"unknown\"}}} {{filter x ::D method} {filter k ::B method} {unknown unknown ::oo::object {core method: \"unknown\"}}}", null },
    });
}

test "oo: next to a method of oo::object after the end of the object (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A; oo::class create B {superclass A; method f args {list [catch {next} m] $m [catch {next} m] $m}; filter f}; B create b; b destroy", "0 {} 0 {}", null },
        .{ "oo::class create A {forward m list 1; forward k list 2; method p {} {return p}}; oo::class create B {superclass A; method m {} {[self] destroy; next}; method p {} {[self] destroy; next}; export eval; method eval args {rename [self] {}; next list 1}}; B create b; set r [b m]; B create b; lappend r [catch {b p} m] $m; B create b; lappend r [b eval]", "1 1 {no next method implementation} 1", null },
        .{ "oo::class create A {method eval args {[self] destroy; next {*}$args}}; set n [llength [namespace children ::oo]]; for {set i 0} {$i < 20} {incr i} {[A new] eval {set ::zz [namespace current]}}; list $::zz [expr {[llength [namespace children ::oo]] - $n < 5}]", ":: 1", null },
    });
}

test "oo: a wrong count of arguments after next names next (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {method q {} {}; forward m my; method f args {next}; filter f}; A create a; list [catch {a m} m] $m [catch {a m q 1} m] $m", "1 {wrong # args: should be \"next method ?arg ...?\"} 1 {wrong # args: should be \"next method ?arg ...?\"}", null },
        .{ "oo::class create B {forward m my; forward k lindex}; oo::class create A {superclass B; method q {} {}; method m args {next {*}$args}; method k args {nextto B}; method destroy args {next 1}; method varname args {next}; method eval args {next}; export varname eval; self method create args {next}; method <cloned> args {next}}; oo::define A self {unexport q}; A new; set a [A new]; set r {}; foreach s {{$a m} {$a m q 1} {$a m destroy 1} {$a k} {$a destroy} {$a varname} {$a eval} {A create} {oo::copy $a b}} {catch $s m; lappend r $m}; set r", "{wrong # args: should be \"next method ?arg ...?\"} {wrong # args: should be \"next q\"} {wrong # args: should be \"next\"} {wrong # args: should be \"nextto B list ?index ...?\"} {wrong # args: should be \"next\"} {wrong # args: should be \"next varName\"} {wrong # args: should be \"next arg ?arg ...?\"} {wrong # args: should be \"next objectName ?arg ...?\"} {wrong # args: should be \"next originObject\"}", null },
    });
}

test "oo: the error code of a lookup is a list (#2599)" {
    try checkOo(&.{
        .{ "set r {}; foreach s {{info object class {}} {info object class {a b}} {info class methods {}} {oo::define {} {}} {oo::objdefine {} {}} {[oo::object new] {}} {[oo::object new] {a b}} {oo::define oo::class deletemethod {a b}} {oo::define oo::class renamemethod {} x} {info class definition oo::class {}} {info object forward oo::class {a b}}} {catch $s m o; lappend r [dict get $o -errorcode]}; set r", "{TCL LOOKUP OBJECT {}} {TCL LOOKUP OBJECT {a b}} {TCL LOOKUP OBJECT {}} {TCL LOOKUP OBJECT {}} {TCL LOOKUP OBJECT {}} {TCL LOOKUP METHOD {}} {TCL LOOKUP METHOD {a b}} {TCL LOOKUP METHOD {a b}} {TCL LOOKUP METHOD {}} {TCL LOOKUP METHOD {}} {TCL LOOKUP METHOD {a b}}", null },
    });
}

test "oo: the level of a constructor, a destructor, and eval (#2599)" {
    try checkOo(&.{
        .{ "proc ok {a} {expr {$::n > $a - 3 && $::n <= $a}}; interp recursionlimit {} 100; oo::class create A {constructor {} {incr ::n; A new}}; catch {A new} m; set r [ok 50]; set n 0; oo::define A {constructor {} {}; destructor {incr ::n; A create b; b destroy}; method m {} {incr ::n; my eval {my m}}}; A create a; catch {a m} m; lappend r [ok 50]; set n 0; catch {a destroy} m; lappend r [ok 50] $m", "1 1 1 {too many nested evaluations (infinite loop?)}", null },
    });
}

test "oo: nextto from a filter to a later method (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {method m {} {lappend ::r Am; my h}; method h {} {lappend ::r h}; method g {} {lappend ::r g; my h}}; oo::class create B {superclass A; method m {} {return B}; method f args {lappend ::r F; if {[llength $::r]<20} {my g}; nextto A {*}$args}; filter f}; B create b; b m; set r", "F g h Am F g h h", null },
        .{ "oo::class create A {forward m b h; method h {} {lappend ::r h}}; oo::class create B {superclass A; method m {} {return B}; method f args {lappend ::r [self target]; if {[lindex [self target] 1] eq \"m\"} {nextto A} else next}; filter f}; B create b; b m; set r", "{::B m} {::A h} h", null },
    });
}

test "oo: a code of a constructor that destroyed its object (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {constructor c {my destroy; return -code $c R}}; set r {}; foreach c {error break continue return 7} {lappend r [catch {A new $c} m o] $m [dict get $o -errorcode]}; set r", "1 R NONE 1 {object deleted in constructor} {TCL OO STILLBORN} 1 {object deleted in constructor} {TCL OO STILLBORN} 1 {object deleted in constructor} {TCL OO STILLBORN} 1 {object deleted in constructor} {TCL OO STILLBORN}", null },
    });
}

test "oo: a change of the class of an object with that class as a mixin (#2599)" {
    try checkOo(&.{
        .{ "oo::class create N; oo::class create M; M create m; oo::objdefine m mixin M; oo::objdefine m class N; set r [info class instances M]; M destroy; list $r [info commands m]", "::m {}", null },
        // Tcl 9.1 crashes here.
        .{ "oo::class create N; oo::class create M {superclass oo::class}; M create k; k create x; oo::define k destructor {k destroy}; list [catch {oo::objdefine k class N}] [info commands k] [info commands x] [info class instances N]", "0 {} {} {}", null },
        .{ "oo::class create A; oo::class create C; A create o; oo::objdefine o mixin C; oo::objdefine o class C; oo::objdefine o class A; oo::objdefine o mixin; set r [list [info class instances C]]; C destroy; lappend r [info commands o]", "{} o", null },
        .{ "oo::class create A {method foo {} {}; destructor {oo::objdefine A class oo::object; catch {my foo} ::m}}; A create a; rename a {}; list $m [info commands a]", "{unknown method \"foo\": must be <cloned>, destroy, eval, unknown, variable or varname} {}", null },
    });
}

test "oo: a destructor in a filter calls methods with filters (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {method f {} {lappend ::r f}; destructor {lappend ::r D; a f}; method m args {lappend ::r [self target]; if {[lindex [self target] 1] eq \"g\"} {my destroy; return}; next}; method g {} {}; filter m}; A create a; a g; set r", "{::A g} D {::A f} f", null },
        .{ "oo::class create A {method h {} {lappend ::r h}; constructor {} {lappend ::r C; my h}; method m args {lappend ::r F; if {[llength $::r]<4} {A create b}; next}; method g {} {}; filter m}; oo::class create B {superclass A; constructor {} {}}; B create a; a g; set r", "C F C F h h F", null },
    });
}

test "oo: a class that becomes an instance of its subclass (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A; oo::class create B {superclass A}; A create x; list [oo::objdefine A class B] [info commands {[ABx]}] [info object isa class A] [info object class A]", "{} A 0 ::oo::object", null },
        .{ "oo::class create C; oo::class create K; K create i; oo::define K destructor {oo::objdefine C class oo::object}; oo::objdefine K class C; info object isa class K", "0", null },
    });
}

test "package require TclOO needs no capability (#2599)" {
    try checkOo(&.{
        .{ "list [package require TclOO] [package present TclOO 1] [package provide TclOO] [expr {{TclOO} in [package names]}]", "1.3.1 1.3.1 1.3.1 1", "1.1.0 1.1.0 1.1.0 1" },
    });
}

test "a script in a deleted namespace makes nothing that stays (#2599)" {
    try checkOo(&.{
        .{ "namespace eval n {namespace delete ::n; proc new {} {}; set x 1}; list [namespace exists n] [info commands n::*] [info vars n::*]", "0 {} {}", null },
        .{ "namespace eval n {proc p {} {namespace delete ::n; proc q {} {return Q}; list [q] [namespace exists ::n] [catch {::n::q} m] $m [namespace current]}}; list [n::p] [namespace exists n] [info commands n::*]", "{Q 0 1 {invalid command name \"::n::q\"} ::n} 0 {}", null },
        .{ "namespace eval n {namespace delete ::n; namespace eval sub {proc q {} {return Q}}; set ::r [list [sub::q] [namespace exists sub] [namespace exists ::n::sub] [namespace children]]}; list $r [namespace exists n::sub] [info commands n::sub::*]", "{Q 1 0 ::n::sub} 0 {}", null },
        .{ "namespace eval n {namespace delete ::n; oo::class create C; set ::r [info object isa object C]}; list $r [llength [lsearch -all [info class instances oo::class] *n::*]]", "1 0", null },
        .{ "namespace eval n {namespace delete ::n; coroutine c eval {yield; yield}; set ::r [catch {c} m]}; list $r [info commands n::*]", "0 {}", null },
        .{ "namespace eval n {namespace delete ::n; list [catch {proc ::n::b {} {}} m] $m [catch {set ::n::k 1} m] $m [namespace exists n]}", "1 {can't create procedure \"::n::b\": unknown namespace} 1 {can't set \"::n::k\": parent namespace doesn't exist} 0", null },
        .{ "namespace eval n {variable v 1; proc p {} {variable v; k; list [info exists v] [info exists ::n::v]}}; proc k {} {namespace delete ::n; set ::r [info exists ::n::v]}; list [n::p] $r", "{1 0} 0", null },
        .{ "namespace eval n {proc b {} {return old}; proc p {} {namespace delete ::n; namespace eval ::n {proc a {} {return new}; variable v 5}; list [::n::a] [catch {::n::b} m] $m [b]}}; list [n::p] [info commands n::*] [set n::v]", "{new 1 {invalid command name \"::n::b\"} old} ::n::a 5", null },
        .{ "namespace eval n {proc p {} {namespace delete ::n; namespace eval ::n {proc q {} {return Q}}; namespace delete ::n; list [catch {::n::q} m] $m [p2]}; proc p2 {} {return P2}}; list [n::p] [namespace exists n] [info commands n::*]", "{1 {invalid command name \"::n::q\"} P2} 0 {}", null },
        // Tcl 8.6.14 crashes here.
        .{ "namespace eval n {proc p {} {}; proc q {} {}; namespace delete ::n; proc p {} {}; proc q {} {}; proc r {} {}}; list [namespace exists n] [info commands n::*]", "1 {::n::p ::n::q}", null },
        .{ "oo::class create C {destructor {lappend ::r dC}}; oo::class create B {destructor {lappend ::r dB; C create d}; method m {} {my destroy; lappend ::r after [catch {my m} e] $e [info commands d]}}; set r {}; catch {[B new] m}; set r", "dB after 1 {invalid command name \"my\"} d dC", null },
        .{ "oo::class create C {destructor {lappend ::r dC}}; oo::class create B {destructor {lappend ::r dB; C create d}; method m {} {B destroy; lappend ::r after [catch {my m} e] $e [info commands d]}}; set r {}; catch {[B new] m}; set r", "dB after 1 {invalid command name \"my\"} d dC", null },
        .{ "oo::class create C {destructor {lappend ::r dC}}; oo::class create B {method m {} {C create d; my destroy; lappend ::r after [catch {my m} e] $e [info commands d]}}; set r {}; catch {[B new] m}; set r", "after 1 {invalid command name \"my\"} d dC", null },
        .{ "oo::class create C {destructor {lappend ::r dC}}; oo::class create A {destructor {lappend ::r dA; C create d$::n}}; set n 0; oo::define A mixin A; oo::class create B {superclass A; method m {} {B destroy; lappend ::r after [catch {my m} e] $e [info commands d*]}}; set r {}; catch {[B new] m}; set r", "!may not mix a class into itself", null },
        .{ "oo::class create C {destructor {lappend ::r dC}}; namespace eval n {C create d; proc p {} {namespace delete ::n; lappend ::r after [info commands d] [catch {d zz} e] $e}}; set r {}; n::p; set r", "after d 1 {unknown method \"zz\": must be destroy} dC", null },
        .{ "oo::class create C {destructor {lappend ::r dC [info commands ::n::*]}}; namespace eval n {C create d; proc p {} {namespace delete ::n; lappend ::r after [info commands d] [catch {rename d {}} e] $e}}; set r {}; n::p; set r", "dC {} after d 0 {}", "dC {} after d 0 {}" },
        .{ "oo::class create C {destructor {lappend ::r dC}; method m {} {namespace delete [namespace current]; lappend ::r after [catch {my x} e] $e [catch {self} e] $e [info commands ::c]}}; C create c; set r {}; c m; lappend r [info commands c]; set r", "dC after 1 {invalid command name \"my\"} 0 {} {} {}", "dC after 1 {invalid command name \"my\"} 0 {} {} {}" },
        .{ "oo::class create C {destructor {lappend ::r dC}; method m {} {namespace delete [namespace current]; lappend ::r after [catch {my destroy} e] $e  [info commands ::c]}}; C create c; set r {}; c m; lappend r [info commands c]; set r", "dC after 1 {invalid command name \"my\"} {} {}", "dC after 1 {invalid command name \"my\"} {} {}" },
        .{ "oo::class create C {variable v; destructor {lappend ::r dC [info exists v]}; method m {} {set v 1; namespace delete [namespace current]; lappend ::r after [info exists v] [catch {::c k} e] $e}; method k {} {return K$v}}; C create c; set r {}; c m; lappend r [info commands c]; set r", "dC 1 after 1 1 {invalid command name \"::c\"} {}", null },
        .{ "oo::class create C {destructor {lappend ::r dC}}; namespace eval n {C create d; proc p {} {namespace delete ::n; lappend ::r after; d destroy; lappend ::r x}}; set r {}; n::p; set r", "after dC x", null },
        .{ "oo::class create C {destructor {lappend ::r dC}}; namespace eval n {C create d; proc p {} {namespace delete ::n; namespace eval ::n {proc z {} {}}; lappend ::r after [catch {d zz} e] $e}}; set r {}; n::p; lappend r [info commands n::*]; set r", "after 1 {unknown method \"zz\": must be destroy} dC ::n::z", null },
        .{ "oo::class create C {destructor {lappend ::r dC [info commands]; error E}}; namespace eval n {C create d; proc p {} {namespace delete ::n; lappend ::r after; return R}}; proc bgerror m {lappend ::r $m}; set r {}; set r1 [n::p]; update; list $r1 [lsearch -all -inline $r {[dEa]*}]", "R {after dC E}", null },
        .{ "namespace eval n {proc q {} {return q}; proc co {} {yield}}; coroutine c n::co; namespace delete n; list [catch {n::q}] [catch {::n::q}] [namespace which n::q] [namespace origin [lindex [list set] 0]] [catch {rename n::q zz}] [info commands n::q] [catch {namespace origin n::q}]", "1 1 {} ::set 1 {} 1", null },
        .{ "namespace eval n {proc q {} {return q}; proc co {} {yield}}; coroutine c n::co; proc p {} {list [catch {n::q}] [namespace which n::q] [catch {rename n::q zz}] [catch {info body n::q}] [catch {info args n::q}]}; set r [p]; namespace delete n; lappend r [p]; lappend r [uplevel #0 {catch {n::q}}]", "0 ::n::q 0 1 1 {1 {} 1 1 1} 1", null },
        .{ "namespace eval a {namespace eval n {proc q {} {return q}; proc co {} {yield; list [q] [catch {n::q}]}}; proc p {} {list [catch {n::q}] [namespace which n::q]}}; coroutine c a::n::co; set r [a::p]; namespace delete a::n; list $r [a::p] [c]", "{0 ::a::n::q} {1 {}} {q 1}", null },
        .{ "proc q {} {return G}; namespace eval n {proc q {} {return q}; proc p {} {namespace delete ::n; list [q] [catch {n::q}] [namespace which q] [namespace which n::q] [catch {rename q {}} e] $e [q]}}; n::p", "q 1 ::n::q {} 0 {} G", null },
        .{ "namespace eval n {proc q {} {return q}; proc co {} {yield}}; coroutine c n::co; namespace delete n; set r {}; lappend r [catch {trace add command n::q delete x}] [catch {interp alias {} zz {} n::q; zz}] [catch {namespace eval k {namespace import ::n::q}}] [catch {tailcall n::q}] [catch {[format n::q]}] [catch {{*}n::q}]; set r", "1 1 1 1 1 1", null },
        .{ "namespace eval n {proc q {} {return q}; proc co {} {yield}}; coroutine c n::co; namespace delete n; proc unknown args {return U$args}; list [n::q] [n::q]", "Un::q Un::q", null },
        .{ "namespace eval n {proc q {} {return q}; proc co {} {yield}}; proc p {} {n::q}; coroutine c n::co; set r [p]; namespace delete n; lappend r [catch p]; namespace eval n {proc q {} {return new}}; lappend r [p] [c] [p]", "q 1 new {} new", null },
        .{ "namespace eval n {variable v 5; proc co {} {variable v; yield; set v}}; coroutine c n::co; namespace delete n; list [catch {set ::n::v 6} e] $e [catch {set n::v 6} e] $e [catch {incr n::v} e] $e [catch {lappend ::n::v 6} e] $e [catch {append n::k 6} e] $e [info vars n::*] [info vars ::n::*] [catch {upvar #0 n::v z; set z} e] $e [catch {unset n::v} e] $e [catch {array set n::v {a b}} e] $e [c]", "1 {can't set \"::n::v\": parent namespace doesn't exist} 1 {can't set \"n::v\": parent namespace doesn't exist} 1 {can't read \"n::v\": parent namespace doesn't exist} 1 {can't set \"::n::v\": parent namespace doesn't exist} 1 {can't set \"n::k\": parent namespace doesn't exist} {} {} 1 {can't access \"n::v\": parent namespace doesn't exist} 1 {can't unset \"n::v\": no such variable} 1 {can't set \"n::v\": parent namespace doesn't exist} 5", null },
        .{ "namespace eval n {variable v 5; proc co {} {variable v; yield; set v}}; coroutine c n::co; namespace delete n; proc p {} {list [catch {set n::v 6} e] $e [catch {incr n::v} e] $e [catch {set n::v} e] $e [catch {global ::n::v; set v} e] $e [catch {variable ::n::v; set v} e] $e}; list [p] [c]", "{1 {can't set \"n::v\": parent namespace doesn't exist} 1 {can't read \"n::v\": parent namespace doesn't exist} 1 {can't read \"n::v\": no such variable} 1 {can't access \"::n::v\": parent namespace doesn't exist} 1 {can't access \"::n::v\": parent namespace doesn't exist}} 5", null },
        .{ "namespace eval n {proc co {} {yield}; proc q {} {return q}}; coroutine c n::co; namespace delete n; list [catch {rename n::q zz} e] $e [catch {rename ::n::q zz} e] $e [catch {rename n::q {}} e] $e [info procs n::*] [info commands n::*] [info commands zz]", "1 {can't rename \"n::q\": command doesn't exist} 1 {can't rename \"::n::q\": command doesn't exist} 1 {can't delete \"n::q\": command doesn't exist} {} {} {}", null },
        .{ "namespace eval n {proc co {} {yield; list [q] [catch {rename q r} e] $e [catch {r} e] $e}; proc q {} {return q}}; coroutine c n::co; namespace delete n; proc n {} {}; c", "q 0 {} 0 q", null },
        .{ "namespace eval n {proc co {} {yield}}; proc n {} {return N}; set ::n 5; coroutine c n::co; namespace delete n; list [catch n e] $e [catch ::n e] $e [set n] [set ::n] [namespace which n] [info commands n] [info vars n] [rename n m] [m]", "0 N 0 N 5 5 ::n n n {} N", null },
        .{ "namespace eval n {proc co {} {variable v 4; yield; list [info vars v] [info vars ::n::*] [info vars *] [namespace eval s {proc x {} {return X}; variable y 3}; list [info vars s::*] [catch s::x e] $e [catch {set s::y} e] $e [catch {set s::z 4} e] $e]}}; coroutine c n::co; namespace delete n; c", "v {} v {::n::s::y 0 X 0 3 0 4}", null },
        .{ "namespace eval n {variable v 5; variable a; array set a {x 1}; proc co {} {variable v; yield; set v}}; coroutine c n::co; namespace delete n; list [catch {set n::v} e] $e [catch {set e $n::v} e] $e [catch {set ::n::v} e] $e [catch {set e $::n::v} e] $e [catch {set n::a(x)} e] $e [catch {set e $::n::a(x)} e] $e [array exists n::a] [array exists ::n::a] [array names n::a] [namespace which -variable n::v] [catch {info exists n::v} e] $e", "1 {can't read \"n::v\": no such variable} 1 {can't read \"n::v\": no such variable} 1 {can't read \"::n::v\": no such variable} 1 {can't read \"::n::v\": no such variable} 1 {can't read \"n::a(x)\": no such variable} 1 {can't read \"::n::a(x)\": no such variable} 0 0 {} {} 0 0", null },
        .{ "namespace eval n {variable v 5; variable a; array set a {x 1}; proc co {} {variable v; yield; set v}}; coroutine c n::co; namespace delete n; proc p {} {list [catch {set n::v} e] $e [catch {set e $n::v} e] $e [catch {set ::n::v} e] $e [catch {set e $::n::v} e] $e [catch {set n::a(x)} e] $e [catch {set e $::n::a(x)} e] $e [array exists n::a] [array exists ::n::a] [array names n::a] [namespace which -variable n::v]}; p", "1 {can't read \"n::v\": no such variable} 1 {can't read \"n::v\": no such variable} 1 {can't read \"::n::v\": no such variable} 1 {can't read \"::n::v\": no such variable} 1 {can't read \"n::a(x)\": no such variable} 1 {can't read \"::n::a(x)\": no such variable} 0 0 {} {}", null },
        .{ "namespace eval n {variable v 5; proc co {} {variable v; yield; list $v [namespace which -variable v] [set v]}}; coroutine c n::co; namespace delete n; list [catch {expr {$n::v+1}} e] $e [catch {expr {$::n::v+1}} e] $e [catch {if {$n::v} {}} e] $e [c]", "1 {can't read \"n::v\": no such variable} 1 {can't read \"::n::v\": no such variable} 1 {can't read \"n::v\": no such variable} {5 ::n::v 5}", null },
    });
}

test "the namespaces of TclOO are there before the first object (#2599)" {
    try checkOo(&.{
        .{ "list [namespace exists ::oo::define] [namespace exists ::oo::objdefine] [namespace exists ::oo::Helpers]", "1 1 1", null },
        .{ "proc ::oo::define::tagged {n} {uplevel 1 [list method $n {} {return [self method]}]}; oo::class create A {tagged q}; [A new] q", "q", null },
        .{ "proc ::oo::objdefine::tag {n} {uplevel 1 [list method tag {} [list return $n]]}; oo::object create o; oo::objdefine o {tag 5}; o tag", "5", null },
        .{ "proc ::oo::Helpers::cb {m args} {list [uplevel 1 {namespace which my}] $m {*}$args}; oo::class create A {method k {} {cb z 1}}; list [string match {*my z 1} [[A new] k]] [catch {cb} m] $m", "1 1 {invalid command name \"cb\"}", null },
        .{ "namespace eval ::oo::Helpers {proc hi {} {return hi}}; oo::class create A {method k {} {hi}}; [A new] k", "hi", null },
        .{ "llength [lsearch -all -inline [info commands ::oo::define::*] *::method]", "1", null },
        // As in Tcl, a method finds them by the path of its namespace. A
        // global one was a new command for `pkg_mkIndex`.
        .{ "namespace children ::oo::Helpers; oo::class create A {method m {} {self}}; oo::class create B {superclass A; method m {} {list [next] [nextto A]}}; B create b; list [info commands next*] [info commands self] [b m] [catch {next} e] $e", "{} {} {::b ::b} 1 {invalid command name \"next\"}", null },
    });
}

test "a namespace that a script makes again while the old one runs (#2599)" {
    try checkOo(&.{
        // Two loads from the inside: the last namespace stays.
        .{ "proc load v {catch {namespace delete ::n}; namespace eval ::n {proc q {} {return hi}; proc w {} {load 2; load 3; q}}}; load 1; n::w; list [catch {n::q} m] $m [namespace exists n]", "0 hi 1", null },
        // The delete of the new one runs its traces at once, with a
        // coroutine that waits in the old one.
        .{ "set log {}; namespace eval n {proc w {} {yield; yield}}; coroutine c n::w; namespace delete n; namespace eval n {proc p {} {}; trace add command p delete {apply {args {lappend ::log gone}}}}; namespace delete n; lappend log after; c; lappend log resumed; rename c {}; set log", "gone after resumed", null },
        // The end of the new one leaves the commands of the old one.
        .{ "namespace eval n {proc w {} {yield; p}; proc p {} {return P}}; coroutine c n::w; namespace delete n; namespace eval n {proc q {} {}}; namespace delete n; c", "P", null },
        // Each has an object of the same name, with its own end.
        .{ "set log {}; oo::class create C {destructor {lappend ::log d}; method m {} {return m}}; proc load v {catch {namespace delete n}; namespace eval n {C create o; proc w {} {yield; yield}}}; load 1; coroutine c n::w; load 2; lappend log 2; load 3; lappend log 3; c; c; list $log [n::o m]", "{2 d 3 d} m", null },
        // The end of the object deletes the namespace that the method runs in.
        .{ "oo::class create C {method m {} {namespace delete [namespace current]; list [catch {n2} r] $r}; destructor {proc n2 {} {return n2}}}; C create o; o m", "0 n2", null },
        // One that ends while an older one waits takes its commands, its
        // traces, and its objects with it.
        .{ "namespace eval n {proc w {} {yield}}; coroutine c n::w; namespace delete n; namespace eval n {proc p {} {namespace delete ::n}; proc stale {} {return stale}}; n::p; namespace eval n {proc fresh {} {}}; list [lsort [info commands n::*]] [catch n::stale r] $r", "::n::fresh 1 {invalid command name \"n::stale\"}", null },
        .{ "set log {}; namespace eval n {proc w {} {yield}}; coroutine c n::w; namespace delete n; namespace eval n {proc p {} {namespace delete ::n}; proc t {} {}; trace add command t delete {apply {args {lappend ::log gone}}}}; n::p; lappend log after; c; set log", "gone after", null },
        .{ "set log {}; oo::class create C {destructor {lappend ::log d}}; namespace eval n {proc w {} {yield}}; coroutine c n::w; namespace delete n; namespace eval n {proc p {} {namespace delete ::n}; C create o}; n::p; lappend log after; namespace eval n {C create o}; list $log [info object isa object n::o]", "{d after} 1", null },
        // A frame in a child that the old one made does not hold the new one.
        .{ "set log {}; namespace eval n {proc w {} {namespace delete ::n; namespace eval k {proc y {} {yield}}; k::y}}; coroutine c n::w; namespace eval n {proc p {} {}; trace add command p delete {apply {args {lappend ::log gone}}}}; namespace delete n; lappend log after; c; set log", "gone after", null },
        // A child and its parent that both ended, and the child comes again.
        .{ "namespace eval n {proc w {} {yield}; namespace eval k {proc w {} {yield}}}; coroutine c n::w; coroutine ck n::k::w; namespace delete n::k; namespace delete n; namespace eval n::k {proc fresh {} {return f}}; list [catch n::k::fresh r] $r [namespace exists n::k] [c] [ck] [n::k::fresh]", "0 f 1 {} {} f", null },
        .{ "namespace eval n {proc w {} {yield}; namespace eval k {proc w {} {yield; v}; proc v {} {return old}}}; coroutine c n::w; coroutine ck n::k::w; namespace delete n::k; namespace delete n; namespace eval n::k::z {proc fresh {} {return f}}; c; list [ck] [n::k::z::fresh] [namespace children n] [info commands n::k::*]", "old f ::n::k {}", null },
        // An ended namespace with a coroutine in each: all end.
        .{ "for {set i 0} {$i < 5} {incr i} {namespace eval n {proc w {} {yield}}; coroutine c$i n::w; namespace delete n}; namespace eval n {proc q {} {return q}}; for {set i 0} {$i < 5} {incr i} {c$i}; list [n::q] [info commands n::*]", "q ::n::q", null },
    });
}

test "the namespaces of the frames of a waiting coroutine are counted (#2599)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("namespace eval a::b {proc w {} {yield; g}; proc g {} {yield}}; proc g {} {while 1 yield}");
    _ = try it.eval("coroutine x g; coroutine y a::b::w; coroutine z a::b::w");
    // `a` and `a::b`; the global namespace has no count.
    try std.testing.expect(@import("coro.zig").canHold(&it, "a"));
    try std.testing.expectEqual(2, it.coro_spaces.count());
    try std.testing.expect(!@import("coro.zig").canHold(&it, "b"));
    // One coroutine waits in another proc, one ends, and one is deleted.
    _ = try it.eval("y; z; x; z; rename y {}");
    try std.testing.expect(!@import("coro.zig").canHold(&it, "a"));
    try std.testing.expectEqual(0, it.coro_spaces.count());
    try std.testing.expect(!it.coro_uncounted);
}

test "a deleted namespace stays for each frame that runs in it (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {constructor {} {variable v 1; proc [namespace current]::h {} {return h}}; method f args {next; variable v; list [incr v] [h]}; filter f; method m {} {rename [self] {}}}; set r [list [[A new] m] [[A new] destroy]]; lappend r [info commands ::oo::*::h] [info vars ::oo::*::v]", "{2 h} {2 h} {} {}", null },
        .{ "oo::class create A {constructor {} {variable v 1}; method m {} {[self] destroy}}; oo::class create B {superclass A; method m {} {next; variable v; incr v}}; [B new] m", "2", null },
        .{ "namespace eval q {proc h {} {return h}; variable v 1; proc p {} {kill; variable v; list [catch h m] $m [incr v]}}; proc kill {} {namespace delete ::q}; q::p", "0 h 2", null },
        .{ "namespace eval q {proc h {} {return h}; variable v 1; proc p {} {uplevel 1 {namespace delete ::q}; variable v; list [catch h m] $m [incr v]}}; list [q::p] [info commands ::q::*]", "{0 h 2} {}", null },
        .{ "namespace eval n {variable v 1; proc p {} {variable v; uplevel #0 {m::q}; list [catch {q}] [info exists v]}; proc q {} {}}; namespace eval m {proc q {} {namespace delete ::n}}; list [n::p] [info commands n::*]", "{0 1} {}", null },
        .{ "namespace eval n {variable v 1; proc p {} {variable v; uplevel 1 {uplevel #0 {m::q}}; list [catch {q}] [info exists v]}; proc q {} {}}; namespace eval m {proc q {} {namespace delete ::n}}; list [n::p] [info commands n::*]", "{0 1} {}", null },
        .{ "namespace eval n {variable v 1; proc p {} {variable v; coroutine c apply {{} {yield; m::q}}; c; list [catch {q}] [info exists v]}; proc q {} {}}; namespace eval m {proc q {} {namespace delete ::n}}; list [n::p] [info commands n::*]", "{0 1} {}", null },
        .{ "namespace eval n {variable v 1; proc p {} {variable v; after 0 {m::q; set ::done 1}; vwait ::done; list [catch {q}] [info exists v]}; proc q {} {}}; namespace eval m {proc q {} {namespace delete ::n}}; list [n::p] [info commands n::*]", "{0 1} {}", null },
        .{ "namespace eval n {variable v 1; proc p {} {variable v; yield; yield [list [catch {q}] [info exists v]]; q}; proc q {} {return Q}}; coroutine c n::p; namespace delete n; set r [list [c] [info commands n::*]]; proc ::x {} {}; x; list $r [c] [info commands c]", "{{0 1} {}} Q {}", null },
        .{ "namespace eval n {variable v 1; proc p {} {variable v; yield; q}; proc q {} {return Q}}; coroutine c n::p; namespace delete n; rename c {}; namespace eval n {info commands q}", "", null },
        .{ "oo::class create A {method m {} {uplevel #0 {namespace delete ::n}}}; oo::class create B {superclass A; method m {} {next}}; B create b; namespace eval n {proc p {} {b m; list [catch q]}; proc q {} {}}; list [n::p] [info commands n::*]", "0 {}", null },
        .{ "oo::class create B {forward m list fw}; oo::class create A {superclass B; method m {} {set ns [self namespace]; namespace eval $ns {proc h {} {return h}; variable v 1}; my variable v; namespace delete $ns; next; list [catch {h}] [info exists v]}}; [A new] m", "0 1", null },
        .{ "namespace eval n {proc w {} {yield}; coroutine cc w}; namespace delete n; list [catch {n::cc} e] $e [namespace exists n] [info commands n::*]", "1 {invalid command name \"n::cc\"} 0 {}", null },
        .{ "namespace eval n {namespace eval s {}; proc w {} {yield}; coroutine s::cc w}; namespace delete n; list [catch {n::s::cc} e] $e", "1 {invalid command name \"n::s::cc\"}", null },
        .{ "set r {}; namespace eval n {proc w {} {set v 1; trace add variable v unset {lappend ::r gone;#}; yield}; coroutine cc w}; trace add command n::cc delete {lappend ::r}; namespace delete n; set r", "::n::cc {} delete gone", null },
        .{ "set r {}; namespace eval n {proc w {} {namespace delete ::n; lappend ::r [info coroutine] [catch {yield 5} e] $e; return R}}; lappend r [catch {coroutine n::cc n::w} e] $e; lappend r [catch {n::cc} e] $e", "0 5 1 {invalid command name \"n::cc\"}", null },
        .{ "set r {}; namespace eval n {proc w {} {yield; namespace delete ::n; lappend ::r [info coroutine] [namespace current]; yield 7; lappend ::r after}; coroutine cc w; proc q {} {}}; lappend r [catch {n::cc} e] $e [catch {n::cc} e] $e", "{} ::n 0 7 1 {invalid command name \"n::cc\"}", null },
        .{ "namespace eval n {proc w {} {yield; q}; proc q {} {return Q}}; coroutine cc n::w; namespace delete n; list [catch {n::q}] [cc] [catch {cc}]", "1 Q 1", null },
        .{ "namespace eval m {namespace eval n {proc w {} {yield; q}; proc q {} {return Q}}}; coroutine cc m::n::w; namespace delete m; namespace eval m {proc a {} {}}; list [info commands m::*] [cc] [info commands m::*]", "::m::a Q ::m::a", null },
        .{ "namespace eval n {proc w {} {yield}; coroutine cc w; namespace export *}; namespace eval k {namespace import ::n::cc}; namespace delete n; list [info commands k::*]", "{}", null },
        .{ "namespace eval n {proc w {} {yield; set v 1; trace add variable v unset {namespace delete ::n;#}; yield}; coroutine cc w; cc}; list [catch {namespace delete n} e] $e [namespace exists n]", "0 {} 0", null },
        .{ "namespace eval n {proc w {} {yield}; coroutine cc w}; rename n::cc zz; namespace delete n; list [zz] [namespace exists n] [catch {zz}]", "{} 0 1", null },
        .{ "oo::class create C {method m {} {coroutine cc my w; return [info commands cc]}; method w {} {yield; return [self]}; destructor {lappend ::r d}}; set r {}; C create o; lappend r [o m]; o destroy; lappend r [catch {o m}] [info commands ::oo::Obj*::cc]", "cc d 1 {}", null },
        .{ "oo::class create C {method w {} {yield; return [self]}; destructor {lappend ::r d}}; set r {}; C create o; coroutine cc o w; o destroy; lappend r [info commands o] [catch {cc} e] $e", "d {} 0 {}", null },
    });
}

test "oo: next reaches a method that the call defines again (#2599)" {
    try checkOo(&.{
        .{ "proc who {} {return W}; oo::class create A {method m {} {return A1}}; oo::class create B {superclass A; method m {} {set r [next]; oo::define A method m {} {return A2}; lappend r [next]; oo::define A forward m who; lappend r [next]; oo::define A method m {} {return A3}; lappend r [next]; oo::define A deletemethod m; lappend r [catch {next} x] $x}}; [B new] m", "A1 A2 W A3 0 A3", null },
        .{ "oo::class create A {method m {} {return A1}}; oo::class create B {superclass A; method m {} {oo::define A deletemethod m; oo::define A method m {} {return A2}; next}}; [B new] m", "A1", null },
        .{ "proc who {} {return W}; oo::class create A {forward m who}; oo::class create B {superclass A; method m {} {oo::define A forward m list 2; set r [next]; oo::define A unexport m; lappend r [next]; oo::define A method m {} {return A2}; lappend r [next]}}; [B new] m", "2 2 A2", null },
        .{ "proc who {} {return W}; oo::class create A {method m {} {return A1}}; oo::class create B {superclass A; method m {} {oo::objdefine [self] method m {} {return O}; oo::define A method m {} {return A2}; next}}; [B new] m", "A2", null },
        .{ "oo::class create A {method m {} {set x 1; oo::define A forward m list W; lappend r [self method] $x [catch {error E} e] $e; lappend r [my m]}; method n {} {oo::define A method n {} {error N}; error M}; method k {} {oo::define A method k {} {return K2}; A destroy; return K1}}; A create a; list [a m] [catch {a n} e] $e [catch {a n} e] $e [a k]", "{m 1 1 E W} 1 M 1 N K1", null },
        .{ "oo::class create A {method m {} {return A1}}; oo::class create B {superclass A; method m {} {set r [next]; oo::define A private method m {} {return P}; lappend r [catch {next} x] $x}}; list [[B new] m]", "{A1 0 P}", "!invalid command name \"private\"" },
        .{ "oo::class create A {method m {} {return A1}}; oo::class create B {superclass A; method m {} {set r [next]; oo::define A private forward m list Q; lappend r [catch {next} x] $x; oo::define A method m {} {return A3}; lappend r [catch {next} x] $x}}; list [[B new] m] [catch {[A new] m} m] $m", "{A1 0 Q 0 A3} 0 A3", "!invalid command name \"private\"" },
    });
}

test "oo: next passes the methods with a body after the end of the object (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {method m {} {return A}}; oo::class create B {superclass A; method m args {return B}; method k args {return B}; method destroy {} {lappend ::r Bd; next}; method unknown args {lappend ::r Bu; next}}; oo::class create C {superclass B; method m {} {[self] destroy; next}; method destroy {} {rename [self] {}; list [catch {next} m] $m [catch {next 1} m] $m}; method unknown args {rename [self] {}; next}}; set r {}; list [catch {[C new] m} m] $m [[C new] destroy] [catch {[C new] zz} m] $m $r", "1 {no next method implementation} {0 {} 1 {wrong # args: should be \"next\"}} 1 {wrong # args: should be \"next method ?arg ...?\"} {}", null },
        // Tcl crashes here, or makes an object of the class that ended.
        .{ "oo::class create A {method variable args {[self] destroy; next {*}$args}; export variable}; catch {[A new] variable v} m; set m", "no next method implementation", null },
        .{ "oo::class create M {superclass oo::class; method create args {[self] destroy; next {*}$args}}; M create K; list [catch {K create x} m] $m [info commands x]", "1 {no next method implementation} {}", null },
    });
}

test "oo: the delete traces of the command of an object (#2599)" {
    try checkOo(&.{
        .{ "set r {}; oo::class create A {destructor {lappend ::r d}}; A create a; trace add command a delete {apply {args {lappend ::r $args [info commands a] [info object isa object a]}}}; a destroy; set r", "d {::a {} delete} a 1", null },
        .{ "set r {}; oo::class create A {destructor {lappend ::r d}}; A create a; trace add command a delete {apply {args {lappend ::r $args [info commands a]}}}; A destroy; set r", "{::a {} delete} a d", null },
        .{ "set r {}; oo::class create A {destructor {lappend ::r d}}; A create a; trace add command a delete {apply {args {lappend ::r $args [info commands a]}}}; rename a {}; set r", "{::a {} delete} a d", null },
        .{ "set r {}; oo::class create A {destructor {lappend ::r d}}; trace add command A delete {apply {args {lappend ::r $args [info commands A]}}}; A create a; A destroy; set r", "{::A {} delete} A d", null },
        .{ "set r {}; oo::class create A {destructor {lappend ::r d}}; A create a; trace add command [info object namespace a]::my delete {apply {args {lappend ::r [lindex $args 2]}}}; trace add command a delete {apply {args {lappend ::r $args}}}; a destroy; set r", "d {::a {} delete} delete", null },
        .{ "set r {}; oo::class create A {destructor {lappend ::r d}}; A create a; trace add command a delete {apply {args {lappend ::r $args; proc ::a {} {return new}}}}; a destroy; list $r [info commands a] [catch {a} m] $m", "{d {::a {} delete}} a 0 new", null },
        .{ "set r {}; oo::class create A; A create a; trace add command a delete {apply {args {lappend ::r x; error E}}}; list [catch {a destroy} m] $m $r", "0 {} x", null },
        .{ "set r {}; oo::class create A; A create a; trace add command a delete {apply {args {lappend ::r [catch {a destroy} m] $m}}}; list [catch {a destroy} m] $m $r", "0 {} {0 {}}", null },
        .{ "set r {}; oo::class create A {method m {} {my destroy; return M}}; A create a; trace add command a delete {apply {args {lappend ::r $args}}}; list [a m] $r", "M {{::a {} delete}}", null },
        .{ "set r {}; oo::class create A {destructor {rename [self] {}}}; A create a; trace add command a delete {apply {args {lappend ::r $args}}}; a destroy; set r", "{::a {} delete}", null },
        .{ "set r {}; oo::class create A {destructor {lappend ::r d}}; A create a; trace add command a delete {apply {args {lappend ::r $args}}}; namespace delete [info object namespace a]; set r", "d {::a {} delete}", null },
        .{ "set r {}; oo::class create A; A create a; rename a b; trace add command b delete {apply {args {lappend ::r $args}}}; b destroy; set r", "{::b {} delete}", null },
        .{ "set r {}; oo::class create A {constructor {} {trace add command [self] delete {apply {args {lappend ::r $args}}}; error E}}; catch {A create a}; set r", "{::a {} delete}", null },
    });
}

test "oo: a copy of an object in its destructor has no destructor (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {destructor {lappend ::r D[incr ::n]; if {$::n<6} {oo::copy [self] c}}}; set n 0; set r {}; A create b; b destroy; lappend r [llength [info class instances A]]; A destroy; set r", "D1 0", null },
        .{ "oo::class create A {destructor {lappend ::r D[incr ::n]; if {$::n<6} {oo::copy [self]}}}; set n 0; set r {}; A create b; b destroy; lappend r [llength [info class instances A]]; A destroy; set r", "D1 1", null },
        .{ "oo::class create A {destructor {lappend ::r D[incr ::n]; if {$::n<6} {oo::copy [self] c}}}; set n 0; set r {}; A create b; rename b {}; lappend r [llength [info class instances A]]; A destroy; set r", "D1 0", null },
        .{ "oo::class create A {destructor {lappend ::r D[incr ::n]; if {$::n<6} {lappend ::r [oo::copy [self] ::c]}}}; set n 0; set r {}; A create b; rename b {}; lappend r [llength [info class instances A]]; c destroy; A destroy; set r", "D1 ::c 1", null },
    });
}

test "oo: a destructor that a limit stops runs again (#2599)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("set n 0; set r {}; oo::class create A {destructor {lappend ::r d; while {!$::n} {}}}; A create a");
    it.compute_limit = 10_000;
    try std.testing.expectError(error.TclError, it.eval("a destroy"));
    it.compute_limit = 1_000_000;
    try std.testing.expectEqualStrings("{d d} {}", try it.str(try it.eval("set n 1; a destroy; list $r [info commands a]")));
}

test "oo: info level gives the words of next and of a destructor (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {destructor {lappend ::r [info level 0] [self object] [self method] [self call]}}; set r {}; A create b; b destroy; A create b; rename b {}; A create b; A destroy; set r", "{} ::b <destructor> {{{method <destructor> ::A method}} 0} {} ::b <destructor> {{{method <destructor> ::A method}} 0} {} ::b <destructor> {{{method <destructor> ::A method}} 0}", null },
        .{ "oo::class create A {destructor {lappend ::r [info level 0]}}; oo::class create B {superclass A; destructor {lappend ::r [info level 0]; next}}; set r {}; B create b; B destroy; set r", "{} next", null },
        .{ "oo::class create A {constructor args {lappend ::r [info level 0]}}; oo::class create B {superclass A; constructor args {lappend ::r [info level 0]; next 1 2}}; set r {}; B create b 3; B new 4; B createWithNamespace k kk 5; set r", "!unknown method \"createWithNamespace\": must be create, destroy or new", null },
        .{ "oo::class create A {method m args {info level 0}}; oo::class create B {superclass A; method m args {list [nextto A 5 6]}}; [B new] m", "{nextto A 5 6}", null },
        .{ "oo::class create A {method m {a b} {info level 0}}; oo::class create B {superclass A; method m {a b} {next 1}}; list [catch {[B new] m 1 2} m] $m [catch {[B new] m} m] [string range $m 0 20]", "1 {wrong # args: should be \"next a b\"} 1 {wrong # args: should }", null },
    });
}

test "oo: each endless recursion gives the code TCL LIMIT STACK (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {constructor {} {A new}}; list [catch {A new} m o] $m [dict get $o -errorcode]", "1 {too many nested evaluations (infinite loop?)} {TCL LIMIT STACK}", null },
        .{ "oo::class create A {method m {} {[self] m}}; list [catch {[A new] m} m o] $m [dict get $o -errorcode]", "1 {too many nested evaluations (infinite loop?)} {TCL LIMIT STACK}", null },
        .{ "oo::class create A {forward m my m}; list [catch {[A new] m} m o] $m [dict get $o -errorcode]", "1 {too many nested evaluations (infinite loop?)} {TCL LIMIT STACK}", null },
        .{ "oo::class create A {method unknown args {my zz}}; list [catch {[A new] q} m o] $m [dict get $o -errorcode]", "1 {too many nested evaluations (infinite loop?)} {TCL LIMIT STACK}", null },
        .{ "oo::class create A {method m {} {}; method f args {my m}; filter f}; list [catch {[A new] m} m o] $m [dict get $o -errorcode]", "!key \"-errorcode\" not known in dictionary", null },
        .{ "oo::class create A {method m {} {my eval {my m}}}; list [catch {[A new] m} m o] $m [dict get $o -errorcode]", "1 {too many nested evaluations (infinite loop?)} {TCL LIMIT STACK}", null },
        .{ "oo::class create A {method <cloned> s {oo::copy $s}}; list [catch {oo::copy [A new]} m o] $m [dict get $o -errorcode]", "1 {too many nested evaluations (infinite loop?)} {TCL LIMIT STACK}", null },
        .{ "oo::class create A {destructor {[A new] destroy}}; list [catch {[A new] destroy} m o] $m [dict get $o -errorcode]", "1 {too many nested evaluations (infinite loop?)} {TCL LIMIT STACK}", null },
    });
}

test "oo: the type of the methods of oo::object (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {method f args {lappend ::r [self call]; next {*}$args}; filter f}; set r {}; oo::copy [A new]; set r", "{{{filter f ::A method} {method <cloned> ::oo::object {core method: \"<cloned>\"}}} 0}", "{{{filter f ::A method} {method <cloned> ::oo::object method}} 0}" },
        .{ "oo::class create A {method <cloned> s {lappend ::r [self call]; next $s}}; set r {}; oo::copy [A new]; set r", "{{{method <cloned> ::A method} {method <cloned> ::oo::object {core method: \"<cloned>\"}}} 0}", "{{{method <cloned> ::A method} {method <cloned> ::oo::object method}} 0}" },
        .{ "oo::class create A {method k {} {info object call [self] <cloned>}; method f args {self call}; filter f; export <cloned>}; list [info object call [A new] <cloned>] [[A new] <cloned> x]", "{{filter f ::A method} {method <cloned> ::oo::object {core method: \"<cloned>\"}}} {{{filter f ::A method} {method <cloned> ::oo::object {core method: \"<cloned>\"}}} 0}", "{{filter f ::A method} {method <cloned> ::oo::object method}} {{{filter f ::A method} {method <cloned> ::oo::object method}} 0}" },
        .{ "set r {}; foreach m {<cloned> destroy eval unknown variable varname} {lappend r [info class methodtype oo::object $m]}; foreach m {create new createWithNamespace} {lappend r [catch {info class methodtype oo::class $m} e] $e}; set r", "{core method: \"<cloned>\"} {core method: \"destroy\"} {core method: \"eval\"} {core method: \"unknown\"} {core method: \"variable\"} {core method: \"varname\"} 0 {core method: \"create\"} 0 {core method: \"new\"} 0 {core method: \"createWithNamespace\"}", "method {core method: \"destroy\"} {core method: \"eval\"} {core method: \"unknown\"} {core method: \"variable\"} {core method: \"varname\"} 0 {core method: \"create\"} 0 {core method: \"new\"} 0 {core method: \"createWithNamespace\"}" },
    });
}

test "oo: an object in its destroy is still an object (#2383)" {
    try check(&.{
        .{ "set r {}; oo::class create C { variable x; constructor {} { trace add variable x unset [list apply {{s args} { lappend ::r [info object isa object $s] }} [self]] } }; [C new] destroy; set r", "1" },
    });
}

test "info: cmdcount under a compute limit, and errorstack and loaded of a child (#982)" {
    try check(&.{
        .{ "set a [info cmdcount]; expr {$a >= 0 && $a < 100}", "1" },
        .{ "set a [info cmdcount]; set x 1; expr {[info cmdcount] > $a}", "1" },
        .{ "info errorstack nope", "!could not find interpreter \"nope\"" },
        .{ "info loaded nope", "!could not find interpreter \"nope\"" },
    });
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    const cases = [_][2][]const u8{
        .{ "interp create s; catch {s eval {error boom}}; info errorstack s", "INNER {error boom}" },
        .{ "info loaded s", "" },
        .{ "interp create {s t}; catch {s eval {t eval {set nope}}}; info errorstack {s t}", "INNER {set nope}" },
    };
    for (cases) |c| try expectCase(&it, c[0], c[1]);
}

test "break outside of a loop in a proc, and the codes of an alias at level 0 (#2222)" {
    try check(&.{
        .{ "proc pb {} break; catch pb m o; list $m [dict get $o -errorcode]", "{invoked \"break\" outside of a loop} {TCL RESULT UNEXPECTED}" },
        .{ "proc pc {} continue; catch pc m o; list $m [dict get $o -errorcode]", "{invoked \"continue\" outside of a loop} {TCL RESULT UNEXPECTED}" },
    });
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    const cases = [_][2][]const u8{
        .{ "interp create s; s eval {proc b {} {return -code break}; proc c {} {return -code 7 z}}; interp alias {} b s b; interp alias {} c s c; list [catch b m o] $m [dict get $o -errorcode]", "1 {invoked \"break\" outside of a loop} {TCL UNEXPECTED_RESULT_CODE 3}" },
        .{ "list [catch c m o] $m [dict get $o -errorcode]", "1 {command returned bad code: 7} {TCL UNEXPECTED_RESULT_CODE 7}" },
        .{ "proc lp {} {foreach x {1 2} {b; return no}; return done}; list [catch lp m] $m", "1 {invoked \"break\" outside of a loop}" },
        // The automatic name skips a command of the current namespace.
        .{ "namespace eval ns {proc interp0 {} {}; interp create}", "interp1" },
    };
    for (cases) |c| try expectCase(&it, c[0], c[1]);
}

test "info frame: the lines of the backslash-newlines of a braced word" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // A braced word with a backslash-newline has a space in its value, so
    // the parse of the value has one line less for each of them. The
    // lines of info frame count them, as in Tcl (info-30.*).
    const script =
        \\if {1} {
        \\    set a \
        \\        [dict get [info frame 0] line]
        \\}
        \\proc p {} {
        \\    set b \
        \\        [dict get [info frame 0] line]
        \\    return $b
        \\}
        \\set c \
        \\    [dict get [info frame 0] line]
        \\proc q {body} { uplevel 1 $body }
        \\q {
        \\    set d \
        \\        [dict get [info frame 0] line]
        \\}
        \\proc r {} {
        \\    if {1} \
        \\        {
        \\            return \
        \\                [dict get [info frame 0] line]
        \\        }
        \\}
        \\list $a [p] $c $d [r]
    ;
    try std.testing.expectEqualStrings("3 7 11 15 21", try it.str(try it.evalFile(script)));
}

test "info frame: the lines of an arm of a switch with no --" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // The compiler gives the list of arms the form of a list, and an arm
    // with the text of another arm got the commands of that one. Each
    // call gets the line it is on in the body of the proc (#2413).
    const script =
        \\proc at {} { dict get [info frame -1] line }
        \\proc run {body} { proc p {} $body; p }
        \\run {
        \\    set w b
        \\    set r [switch $w { b { at } }]
        \\    lappend r [switch -- $w { b { list [at] } }]
        \\    foreach i 1 {
        \\        switch $w {
        \\            b {
        \\                lappend r [at]
        \\            }
        \\        }
        \\    }
        \\    set r
        \\}
    ;
    try std.testing.expectEqualStrings("3 4 8", try it.str(try it.evalFile(script)));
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

test "file readlink on Windows gives the target of a junction, as tclsh does" {
    const builtin = @import("builtin");
    if (builtin.os.tag != .windows or !tcl.fsroot.supported) return error.SkipZigTest;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    _ = WinFs.CreateDirectoryW((try WinFs.w(a, ".zig-cache")).ptr, null);
    _ = WinFs.CreateDirectoryW((try WinFs.w(a, ".zig-cache\\tmp")).ptr, null);
    var full: [1024]u16 = undefined;
    const name = try std.fmt.allocPrint(a, ".zig-cache\\tmp\\ztcl-readlink-{d}-{d}", .{ WinFs.GetCurrentProcessId(), WinFs.GetTickCount64() });
    const n = WinFs.GetFullPathNameW((try WinFs.w(a, name)).ptr, full.len, &full, null);
    try std.testing.expect(n > 0 and n < full.len);
    const base = try std.unicode.utf16LeToUtf8Alloc(a, full[0..n]);
    const target = try std.fmt.allocPrint(a, "{s}\\target", .{base});
    try std.testing.expect(WinFs.CreateDirectoryW((try WinFs.w(a, base)).ptr, null) != 0);
    try std.testing.expect(WinFs.CreateDirectoryW((try WinFs.w(a, target)).ptr, null) != 0);
    try WinFs.writeNew(a, try std.fmt.allocPrint(a, "{s}\\f.txt", .{target}), "x");
    try WinFs.junction(a, try std.fmt.allocPrint(a, "{s}\\junc", .{base}), target);
    defer {
        _ = WinFs.RemoveDirectoryW((WinFs.w(a, std.fmt.allocPrint(a, "{s}\\junc", .{base}) catch unreachable) catch unreachable).ptr);
        _ = WinFs.DeleteFileW((WinFs.w(a, std.fmt.allocPrint(a, "{s}\\f.txt", .{target}) catch unreachable) catch unreachable).ptr);
        _ = WinFs.RemoveDirectoryW((WinFs.w(a, target) catch unreachable).ptr);
        _ = WinFs.RemoveDirectoryW((WinFs.w(a, base) catch unreachable).ptr);
    }

    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    try tcl.fsroot.setHost(&it);
    const script = try std.fmt.allocPrint(a,
        \\set d {{{s}}}
        \\set out {{}}
        \\foreach n {{junc target target/f.txt nope}} {{
        \\    set r [catch {{file readlink $d/$n}} m o]
        \\    lappend out $r [expr {{$r ? [lindex [dict get $o -errorcode] 1] : $m}}]
        \\}}
        \\set out
    , .{base});
    const got = try it.str(try it.eval(script));
    const want = try std.fmt.allocPrint(a, "0 {{{s}}} 1 EINVAL 1 ENOTDIR 1 ENOENT", .{target});
    try std.testing.expectEqualStrings(want, got);

    // In a root folder, a junction reads as a folder that is no link.
    var jail: tcl.Interp = undefined;
    try jail.init(std.testing.allocator);
    defer jail.deinit();
    try jail.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    try tcl.fsroot.setRoot(&jail, base);
    try std.testing.expectEqualStrings("1 {POSIX EINVAL {invalid argument}}", try jail.str(try jail.eval("list [catch {file readlink junc} m o] [dict get $o -errorcode]")));
}

test "file link on Windows makes a junction, a hard link, and a symbolic link, as tclsh does" {
    const builtin = @import("builtin");
    if (builtin.os.tag != .windows or !tcl.fsroot.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setHost(&it);
    // A folder of this run alone: unit, unit-gc, and unit-nojit of
    // ./dev check run at once in the same folder.
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try it.setVar("sub", .{ .str = &tmp.sub_path });
    _ = try it.eval(try testkit.own(it.alloc(), "set d [file join [pwd] .zig-cache tmp $sub ztcl-link-test]; file delete -force $d; file mkdir $d/dir; set f [open $d/dir/in.txt w]; puts -nonewline $f in; close $f; set f [open $d/n.txt w]; puts -nonewline $f x; close $f; set top [pwd]; cd $d"));
    defer _ = it.eval("cd $top") catch {};
    // A folder gets a junction with the absolute path of the folder, also
    // with -symbolic; a file gets a hard link. The junction has the real
    // path: in the lander .zig-cache is a link, so only the end of the
    // path is the same as $d/dir.
    try std.testing.expectEqualStrings("dir link 1 1 dir 1 n.txt 2 file x", try it.str(try it.eval(
        \\list [file link j dir] [file type j] [file isdirectory j] \
        \\    [expr {[lrange [file split [file readlink j]] end-2 end] eq [list $sub ztcl-link-test dir]}] \
        \\    [file link -symbolic j2 dir] [file exists j2/in.txt] \
        \\    [file link h n.txt] [file stat n.txt s; set s(nlink)] [file type h] \
        \\    [set f [open h]; set x [read $f]; close $f; set x]
    )));
    const errs = [_][3][]const u8{
        .{ "file link -hard j3 dir", "could not create new link \"j3\" pointing to \"dir\": illegal operation on a directory", "POSIX EISDIR {illegal operation on a directory}" },
        .{ "file link h n.txt", "could not create new link \"h\": that path already exists", "POSIX EEXIST {file already exists}" },
        .{ "file link x.txt nope.txt", "could not create new link \"x.txt\": target \"nope.txt\" doesn't exist", "POSIX ENOENT {no such file or directory}" },
        .{ "file readlink h", "could not read link \"h\": not a directory", "POSIX ENOTDIR {not a directory}" },
    };
    for (errs) |c| {
        try std.testing.expectError(error.TclError, it.eval(c[0]));
        try std.testing.expectEqualStrings(c[1], try it.str(it.result));
        try std.testing.expectEqualStrings(c[2], try it.str(it.err.code));
    }
    // A delete of the junction keeps the files of the folder.
    try std.testing.expectEqualStrings("0 1", try it.str(try it.eval("file delete j j2; list [file exists j] [file exists dir/in.txt]")));
    // A symbolic link to a file needs the privilege or the developer
    // mode of Windows: with neither, the test skips this part.
    if (it.eval("file link -symbolic s n.txt")) |_| {
        try std.testing.expectEqualStrings("link x 1", try it.str(try it.eval("list [file type s] [set f [open s]; set x [read $f]; close $f; set x] [catch {file readlink s}]")));
    } else |_| {
        try std.testing.expectEqualStrings("POSIX EACCES {permission denied}", try it.str(it.err.code));
    }
}

test "file delete on Windows removes a junction and keeps its target, as tclsh does" {
    const builtin = @import("builtin");
    if (builtin.os.tag != .windows or !tcl.fsroot.supported) return error.SkipZigTest;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    _ = WinFs.CreateDirectoryW((try WinFs.w(a, ".zig-cache")).ptr, null);
    _ = WinFs.CreateDirectoryW((try WinFs.w(a, ".zig-cache\\tmp")).ptr, null);
    var full: [1024]u16 = undefined;
    const name = try std.fmt.allocPrint(a, ".zig-cache\\tmp\\ztcl-deljunc-{d}-{d}", .{ WinFs.GetCurrentProcessId(), WinFs.GetTickCount64() });
    const n = WinFs.GetFullPathNameW((try WinFs.w(a, name)).ptr, full.len, &full, null);
    try std.testing.expect(n > 0 and n < full.len);
    const base = try std.unicode.utf16LeToUtf8Alloc(a, full[0..n]);
    const at = struct {
        fn p(x: std.mem.Allocator, dir: []const u8, rest: []const u8) ![]const u8 {
            return std.fmt.allocPrint(x, "{s}\\{s}", .{ dir, rest });
        }
    }.p;
    const mkdir = struct {
        fn f(x: std.mem.Allocator, path: []const u8) !void {
            if (WinFs.CreateDirectoryW((try WinFs.w(x, path)).ptr, null) == 0) return error.TestUnexpectedResult;
        }
    }.f;
    // base\outside\keep.txt, and the trees of each case.
    const outside = try at(a, base, "outside");
    try mkdir(a, base);
    try mkdir(a, outside);
    try WinFs.writeNew(a, try at(a, outside, "keep.txt"), "keep");
    // A junction to the outside folder.
    try mkdir(a, try at(a, base, "one"));
    try WinFs.junction(a, try at(a, base, "one\\j"), outside);
    // A junction two folders down.
    try mkdir(a, try at(a, base, "nested"));
    try mkdir(a, try at(a, base, "nested\\a"));
    try mkdir(a, try at(a, base, "nested\\a\\b"));
    try WinFs.junction(a, try at(a, base, "nested\\a\\b\\j"), outside);
    // A junction to its own parent: a loop.
    try mkdir(a, try at(a, base, "loop"));
    try mkdir(a, try at(a, base, "loop\\sub"));
    try WinFs.junction(a, try at(a, base, "loop\\sub\\up"), try at(a, base, "loop"));
    // A junction in a root folder.
    try mkdir(a, try at(a, base, "root"));
    try mkdir(a, try at(a, base, "root\\sub"));
    try WinFs.junction(a, try at(a, base, "root\\sub\\j"), outside);
    defer {
        for ([_][]const u8{ "root\\sub\\j", "root\\sub", "root", "outside" }) |rest| {
            const p = at(a, base, rest) catch unreachable;
            _ = WinFs.RemoveDirectoryW((WinFs.w(a, p) catch unreachable).ptr);
        }
        _ = WinFs.DeleteFileW((WinFs.w(a, at(a, base, "outside\\keep.txt") catch unreachable) catch unreachable).ptr);
        _ = WinFs.RemoveDirectoryW((WinFs.w(a, at(a, base, "outside") catch unreachable) catch unreachable).ptr);
        _ = WinFs.RemoveDirectoryW((WinFs.w(a, base) catch unreachable).ptr);
    }

    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    try tcl.fsroot.setHost(&it);
    const script = try std.fmt.allocPrint(a,
        \\set d {{{s}}}
        \\set out [list [file type $d/one/j] [file isdirectory $d/one/j]]
        \\foreach t {{one nested loop}} {{
        \\    lappend out [catch {{file delete -force $d/$t}} m] [file exists $d/$t] [file exists $d/outside/keep.txt]
        \\}}
        \\set out
    , .{base});
    // tclsh 8.6.16 on Windows gives the same.
    try std.testing.expectEqualStrings("link 1 0 0 1 0 0 1 0 0 1", try it.str(try it.eval(script)));

    // In a root folder a junction stays an error, and its target stays.
    var jail: tcl.Interp = undefined;
    try jail.init(std.testing.allocator);
    defer jail.deinit();
    try jail.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    try tcl.fsroot.setRoot(&jail, try at(a, base, "root"));
    try std.testing.expectEqualStrings("1 1", try jail.str(try jail.eval("list [catch {file delete -force sub}] [file exists sub]")));
    try std.testing.expectEqualStrings("1", try it.str(try it.eval(try std.fmt.allocPrint(a, "file exists {{{s}/outside/keep.txt}}", .{base}))));
}

fn buildZone(_: ?*anyopaque, name: []const u8, a: std.mem.Allocator) ?[]const u8 {
    return tcl.tzdata.lookup(a, tcl.tzdata.data, name) catch null;
}

test "clock reads the zones of the build, also after the last change of a slim file" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.clock));
    it.hosts.clock = .{ .now = fixedClock, .zone = buildZone };
    // Each line as tclsh 8.6.16 gives it. A slim file has the transitions
    // up to the last change of the rules of its zone, and the rule of its
    // footer gives the later times: 2030 and 2045 come from the footer.
    const want =
        \\Europe/Berlin -2422054408 1893-04-01 00:06:32 +0100 CET
        \\Europe/Berlin 646790400 1990-07-01 02:00:00 +0200 CEST
        \\Europe/Berlin 662688000 1991-01-01 01:00:00 +0100 CET
        \\Europe/Berlin 1909008000 2030-06-30 02:00:00 +0200 CEST
        \\Europe/Berlin 1924905600 2030-12-31 01:00:00 +0100 CET
        \\Europe/Berlin 2382220800 2045-06-28 02:00:00 +0200 CEST
        \\Europe/Berlin 2397945600 2045-12-27 01:00:00 +0100 CET
        \\America/New_York -2422054408 1893-03-31 18:06:32 -0500 EST
        \\America/New_York 646790400 1990-06-30 20:00:00 -0400 EDT
        \\America/New_York 662688000 1990-12-31 19:00:00 -0500 EST
        \\America/New_York 1909008000 2030-06-29 20:00:00 -0400 EDT
        \\America/New_York 1924905600 2030-12-30 19:00:00 -0500 EST
        \\America/New_York 2382220800 2045-06-27 20:00:00 -0400 EDT
        \\America/New_York 2397945600 2045-12-26 19:00:00 -0500 EST
        \\Australia/Sydney -2422054408 1893-04-01 09:11:24 +100452 LMT
        \\Australia/Sydney 646790400 1990-07-01 10:00:00 +1000 AEST
        \\Australia/Sydney 662688000 1991-01-01 11:00:00 +1100 AEDT
        \\Australia/Sydney 1909008000 2030-06-30 10:00:00 +1000 AEST
        \\Australia/Sydney 1924905600 2030-12-31 11:00:00 +1100 AEDT
        \\Australia/Sydney 2382220800 2045-06-28 10:00:00 +1000 AEST
        \\Australia/Sydney 2397945600 2045-12-27 11:00:00 +1100 AEDT
        \\Asia/Kolkata -2422054408 1893-04-01 04:27:42 +052110 MMT
        \\Asia/Kolkata 646790400 1990-07-01 05:30:00 +0530 IST
        \\Asia/Kolkata 662688000 1991-01-01 05:30:00 +0530 IST
        \\Asia/Kolkata 1909008000 2030-06-30 05:30:00 +0530 IST
        \\Asia/Kolkata 1924905600 2030-12-31 05:30:00 +0530 IST
        \\Asia/Kolkata 2382220800 2045-06-28 05:30:00 +0530 IST
        \\Asia/Kolkata 2397945600 2045-12-27 05:30:00 +0530 IST
    ;
    const got = try it.str(try it.eval(
        \\set out {}
        \\foreach z {Europe/Berlin America/New_York Australia/Sydney Asia/Kolkata} {
        \\    foreach t {-2422054408 646790400 662688000 1909008000 1924905600 2382220800 2397945600} {
        \\        lappend out "$z $t [clock format $t -timezone :$z -format {%Y-%m-%d %H:%M:%S %z %Z}]"
        \\    }
        \\}
        \\join $out \n
    ));
    try std.testing.expectEqualStrings(want, got);
    // A link and a name that the data does not have.
    try std.testing.expectEqualStrings("EDT", try it.str(try it.eval("clock format 1909008000 -timezone :US/Eastern -format %Z")));
    try std.testing.expectEqualStrings("1 {time zone \":Foo/Bar\" not found}", try it.str(try it.eval("list [catch {clock format 0 -timezone :Foo/Bar} m] $m")));
}

test "file copy copies a symbolic link as a link in host mode, as tclsh does" {
    const builtin = @import("builtin");
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    const dir = try tmpFolder(&name, "copylinks");
    defer removeFolder(dir);
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    try tcl.fsroot.setHost(&it);
    const script = try std.fmt.allocPrint(it.alloc(),
        \\set d {{{s}}}
        \\file mkdir $d/outside $d/tree/sub
        \\set f [open $d/outside/keep.txt w]; puts $f keep; close $f
        \\file link -symbolic $d/tree/l $d/outside
        \\file link -symbolic $d/tree/fl $d/outside/keep.txt
        \\file link -symbolic $d/tree/sub/up $d/tree
        \\file copy $d/tree $d/copy
        \\file copy $d/tree/l $d/copyl
        \\list [file type $d/copy/l] [expr {{[file readlink $d/copy/l] eq "$d/outside"}}] [file type $d/copy/fl] [file type $d/copy/sub/up] [file type $d/copyl] [llength [glob -directory $d/outside *]]
    , .{dir});
    try std.testing.expectEqualStrings("link 1 link link link 1", try it.str(try it.eval(script)));
}

test "file copy on Windows copies a junction as a junction to the same target, as tclsh does" {
    const builtin = @import("builtin");
    if (builtin.os.tag != .windows or !tcl.fsroot.supported) return error.SkipZigTest;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    _ = WinFs.CreateDirectoryW((try WinFs.w(a, ".zig-cache")).ptr, null);
    _ = WinFs.CreateDirectoryW((try WinFs.w(a, ".zig-cache\\tmp")).ptr, null);
    var full: [1024]u16 = undefined;
    const name = try std.fmt.allocPrint(a, ".zig-cache\\tmp\\ztcl-copyjunc-{d}-{d}", .{ WinFs.GetCurrentProcessId(), WinFs.GetTickCount64() });
    const n = WinFs.GetFullPathNameW((try WinFs.w(a, name)).ptr, full.len, &full, null);
    try std.testing.expect(n > 0 and n < full.len);
    const base = try std.unicode.utf16LeToUtf8Alloc(a, full[0..n]);
    const at = struct {
        fn p(x: std.mem.Allocator, d: []const u8, rest: []const u8) ![]const u8 {
            return std.fmt.allocPrint(x, "{s}\\{s}", .{ d, rest });
        }
    }.p;
    for ([_][]const u8{ "", "outside", "tree", "tree\\sub" }) |rest| {
        const p = if (rest.len == 0) base else try at(a, base, rest);
        if (WinFs.CreateDirectoryW((try WinFs.w(a, p)).ptr, null) == 0) return error.TestUnexpectedResult;
    }
    try WinFs.writeNew(a, try at(a, base, "outside\\keep.txt"), "keep");
    try WinFs.junction(a, try at(a, base, "tree\\j"), try at(a, base, "outside"));
    try WinFs.junction(a, try at(a, base, "tree\\sub\\up"), try at(a, base, "tree"));

    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    try tcl.fsroot.setHost(&it);
    const script = try std.fmt.allocPrint(a,
        \\set d {{{s}}}
        \\file copy $d/tree $d/copy
        \\file copy $d/tree/j $d/copyj
        \\set out [list [file type $d/copy/j] [file readlink $d/copy/j] [file type $d/copy/sub/up] [file type $d/copyj] [llength [glob -directory $d/outside *]]]
        \\file delete -force $d/copy $d/copyj $d/tree
        \\lappend out [file exists $d/outside/keep.txt]
    , .{base});
    const want = try std.fmt.allocPrint(a, "link {{{s}\\outside}} link link 1 1", .{base});
    try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    _ = WinFs.DeleteFileW((try WinFs.w(a, try at(a, base, "outside\\keep.txt"))).ptr);
    _ = WinFs.RemoveDirectoryW((try WinFs.w(a, try at(a, base, "outside"))).ptr);
    _ = WinFs.RemoveDirectoryW((try WinFs.w(a, base)).ptr);
}

/// The names of `%Z` for Dubai, Sao Paulo, Kathmandu, a rule of the
/// script, an offset, and Antarctica/Troll in 1950, with the zone data of
/// the build and the form `names`.
fn zoneNames(names: @import("clock.zig").Names) ![]const u8 {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.clock));
    it.hosts.clock = .{ .now = fixedClock, .zone = buildZone, .names = names };
    const got = try it.str(try it.eval(
        \\set out {}
        \\foreach spec {:Asia/Dubai :America/Sao_Paulo :Asia/Kathmandu <+04>-4 +04} {
        \\    lappend out [clock format 1910347200 -timezone $spec -format %Z]
        \\}
        \\lappend out [clock format -631152000 -timezone :Antarctica/Troll -format %Z]
        \\join $out " "
    ));
    return std.testing.allocator.dupe(u8, got);
}

test "clock gives a numeric zone name with its minutes as tclsh on Windows does" {
    // tclsh 8.6.16 and 9.0.4 on Windows read the zone data of their
    // library: +0400 for Dubai. -00, a rule of the script, and a name
    // with minutes stay.
    const got = try zoneNames(.tcl);
    defer std.testing.allocator.free(got);
    try std.testing.expectEqualStrings("+0400 -0300 +0545 +04 +04 -00", got);
}

test "clock gives a numeric zone name as the data has it as tclsh on Linux does" {
    // tclsh 8.6.16 on Linux reads the zoneinfo of the system: +04.
    const got = try zoneNames(.data);
    defer std.testing.allocator.free(got);
    try std.testing.expectEqualStrings("+04 -03 +0545 +04 +04 -00", got);
}

fn cmdCInt(it: *tcl.Interp, argv: []const tcl.Value, _: ?*tcl.interp.Cmd) tcl.interp.Error!tcl.Value {
    return .{ .int = try it.cInt(argv[1]) };
}

test "cInt gives the codes of Tcl_GetIntFromObj of each Tcl release" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.register("cint", cmdCInt);
    const cases = [_]struct { []const u8, []const u8, []const u8 }{
        // The word, Tcl 8.6, Tcl 9.1.
        .{ "12", "0 12", "0 12" },
        .{ "0x10", "0 16", "0 16" },
        .{ "a", "1 {expected integer but got \"a\"} {TCL VALUE INTEGER}", "1 {expected integer but got \"a\"} {TCL VALUE NUMBER}" },
        .{ "1.5", "1 {expected integer but got \"1.5\"} {TCL VALUE INTEGER}", "1 {expected integer but got \"1.5\"} {TCL VALUE NUMBER}" },
        .{ "[expr {1.5}]", "1 {expected integer but got \"1.5\"} {TCL VALUE INTEGER}", "1 {expected integer but got \"1.5\"} {TCL VALUE INTEGER}" },
        .{ "4294967295", "0 -1", "0 -1" },
        .{ "4294967296", "1 {integer value too large to represent} {ARITH IOVERFLOW {integer value too large to represent}}", "1 {integer value too large to represent} {ARITH IOVERFLOW {integer value too large to represent}}" },
        .{ "-4294967295", "0 1", "1 {integer value too large to represent} {ARITH IOVERFLOW {integer value too large to represent}}" },
        .{ "-2147483648", "0 -2147483648", "0 -2147483648" },
        .{ "99999999999999999999", "1 {integer value too large to represent} {ARITH IOVERFLOW {integer value too large to represent}}", "1 {integer value too large to represent} {ARITH IOVERFLOW {integer value too large to represent}}" },
    };
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, 1..) |ver, col| {
        try it.setTclVersion(ver);
        for (cases) |c| {
            var b: [128]u8 = undefined;
            const s = try std.fmt.bufPrint(&b, "list [catch {{cint {s}}} m o] $m {{*}}[expr {{[dict get $o -code] ? [list [dict get $o -errorcode]] : {{}}}}]", .{c[0]});
            const want = if (col == 1) c[1] else c[2];
            const got = try it.str(try it.eval(s));
            if (!std.mem.eql(u8, want, got)) {
                std.debug.print("{s} in {t}: {s}\n", .{ c[0], ver, got });
                return error.TestUnexpectedResult;
            }
        }
    }
}

test "the core commands that read Tcl_GetIntFromObj give its error codes" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp) | @backingInt(tcl.interp.Capability.clock));
    _ = try it.eval("interp create c");
    const cases = [_]struct { []const u8, []const u8 }{
        // The script, and the code of Tcl 8.6 for its bad integer x. Tcl
        // 9.1 gives TCL VALUE NUMBER for each one.
        .{ "string repeat a x", "TCL VALUE INTEGER" },
        .{ "lrepeat x a", "TCL VALUE INTEGER" },
        .{ "lsort -stride x {a b}", "TCL VALUE INTEGER" },
        .{ "string compare -length x a b", "TCL VALUE INTEGER" },
        .{ "info level x", "TCL VALUE INTEGER" },
        .{ "format %*d x 1", "TCL VALUE INTEGER" },
        .{ "time {} x", "TCL VALUE INTEGER" },
        .{ "interp recursionlimit c x", "TCL VALUE INTEGER" },
        .{ "interp limit c command -value x", "TCL VALUE INTEGER" },
        .{ "interp limit c command -granularity x", "TCL VALUE INTEGER" },
        .{ "interp limit c time -seconds x", "TCL VALUE NUMBER" },
        .{ "string repeat a 99999999999999999999", "ARITH IOVERFLOW {integer value too large to represent}" },
    };
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }) |ver| {
        try it.setTclVersion(ver);
        for (cases) |c| {
            var b: [160]u8 = undefined;
            const s = try std.fmt.bufPrint(&b, "catch {{{s}}} m o; dict get $o -errorcode", .{c[0]});
            // The big integer is checked in Tcl 8.6 only.
            if (ver == .v9_1 and std.mem.startsWith(u8, c[1], "ARITH")) continue;
            const want = if (ver == .v8_6) c[1] else "TCL VALUE NUMBER";
            const got = try it.str(try it.eval(s));
            if (!std.mem.eql(u8, want, got)) {
                std.debug.print("{s} in {t}: {s}\n", .{ c[0], ver, got });
                return error.TestUnexpectedResult;
            }
        }
    }
}

test "binary gives the results and the error codes of tclsh 8.6 and 9.1 (ztcl#979)" {
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }) |ver| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(ver);
        const got = try it.str(try it.eval(
            \\proc t {s} {
            \\    set r [catch $s m o]
            \\    if {!$r} {binary scan $m H* m; return $m}
            \\    list $m [dict get $o -errorcode]
            \\}
            \\binary scan [binary format w -2] wu a
            \\list [t {binary format x*}] [t {binary format w 99999999999999999999}] $a \
            \\    [t {binary decode uuencode bogus!}] [t {binary decode uuencode -strict #D5J}] \
            \\    [t {binary decode hex}] [t {binary format f x}] [t {binary encode base64 -maxlen -1 x}]
        ));
        const want = if (ver == .v8_6)
            \\{{cannot use "*" in format string with "x"} NONE} {{integer value too large to represent} {ARITH IOVERFLOW {integer value too large to represent}}} 18446744073709551614 {{invalid uuencode character "b" at position 0} {TCL BINARY DECODE INVALID}} 915aa0 {{wrong # args: should be "binary decode hex ?options? data"} {TCL WRONGARGS}} {{expected floating-point number but got "x"} {TCL VALUE NUMBER}} {{line length out of range} {TCL BINARY ENCODE LINE_LENGTH}}
        else
            \\{{cannot use "*" in format string with "x"} NONE} ffff0f632d5ec76b 18446744073709551614 {{invalid uuencode character "b" (U+000062) at position 0} {TCL BINARY DECODE INVALID}} 915aa0 {{wrong # args: should be "binary decode hex ?options? data"} {TCL WRONGARGS}} {{expected floating-point number but got "x"} {TCL VALUE NUMBER}} {{line length out of range} {TCL BINARY ENCODE LINE_LENGTH}}
        ;
        try std.testing.expectEqualStrings(want, got);
    }
}

test "the built-in ensembles of Tcl: the code of tkchat in Tcl 8.6 and 9.1" {
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }) |ver| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(ver);
        // A run that does not use the maps makes none of their commands.
        _ = try it.eval("proc use {d} { dict get $d a }; use {a 1}; namespace ensemble exists dict; namespace ensemble configure string -map");
        try std.testing.expect(!it.ens_made);
        // tkchat 1.600, bin/tkchat_compat86.tcl. `use` was compiled with
        // `dict get` inlined before the change of the map.
        const got = try it.eval(
            \\proc ::tcl::dict::getwithdefault {dict args} {
            \\    if {[dict exists $dict {*}[lrange $args 0 end-1]]} {
            \\        return [dict get $dict {*}[lrange $args 0 end-1]]
            \\    }
            \\    return [lindex $args end]
            \\}
            \\namespace ensemble configure ::dict -map [dict merge \
            \\    [namespace ensemble configure ::dict -map] \
            \\    [dict create getwithdefault ::tcl::dict::getwithdefault]]
            \\list [use {a 2}] [dict getwithdefault {a 1} b 5] [dict getw {a 1} a 0] \
            \\    [namespace ensemble exists dict] [::tcl::dict::get {a 3} a] \
            \\    [lsort [info commands ::tcl::dict::getw*]] [catch {dict bogus} m] [string match "*getwithdefault, incr*" $m]
        );
        try std.testing.expectEqualStrings("2 5 1 1 3 ::tcl::dict::getwithdefault 1 1", try it.str(got));
        try std.testing.expect(it.ens_made);
    }
}

test "the built-in ensembles of Tcl: a replaced command of a map is what the ensemble calls" {
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }) |ver| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(ver);
        // `info loaded` and the others go through the map, as in Tcl: a
        // proc made before the commands of the maps, a rename, a rename
        // to the name, and a command of a nested map.
        const got = try it.eval(
            \\proc use {} { string length abc }
            \\set a [use]
            \\proc ::tcl::string::length args {return P}
            \\rename ::tcl::info::hostname ::h
            \\proc ::tcl::info::hostname {} {return H}
            \\proc foo args {return F}
            \\rename ::tcl::info::level {}
            \\rename foo ::tcl::info::level
            \\proc ::tcl::binary::encode::base64 args {return B}
            \\list $a [use] [string length x] [info hostname] [info level] [binary encode base64 x] [binary encode hex A] [dict get {a 1} a]
        );
        try std.testing.expectEqualStrings("3 P P H F B 41 1", try it.str(got));
    }
}

test "the built-in ensembles of Tcl: errors, prefixes, -unknown, and a hidden base" {
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }) |ver| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(ver);
        try it.allow(@backingInt(tcl.interp.Capability.interp));
        // The texts of tclsh 8.6: a direct call names its own command,
        // and a call through a new word of the map names that word.
        const got = try it.eval(
            \\catch {::tcl::dict::get} a
            \\namespace ensemble configure dict -map [dict merge [namespace ensemble configure dict -map] {gg ::tcl::dict::get}]
            \\catch {dict gg} b
            \\set c [dict ex {a 1} a]
            \\namespace ensemble configure dict -unknown {apply {{e s args} {return [list ::tcl::dict::get]}}}
            \\list $a $b $c [catch {dict nosuch {a 5} a} m]:$m
        );
        try std.testing.expectEqualStrings(
            "{wrong # args: should be \"::tcl::dict::get dictionary ?key ...?\"} {wrong # args: should be \"dict gg dictionary ?key ...?\"} 1 0:5",
            try it.str(got),
        );
        // A hidden base takes the commands of its map with it, so a
        // hidden `file` leaves no way to its subcommands.
        const hid = try it.eval(
            \\interp hide {} dict
            \\set r [list [catch {::tcl::dict::get {a 1} a} m] $m]
            \\interp expose {} dict
            \\lappend r [::tcl::dict::get {a 1} a]
        );
        try std.testing.expectEqualStrings("1 {invalid command name \"::tcl::dict::get\"} 1", try it.str(hid));
    }
}

test "the built-in ensembles of Tcl: a base hidden before the first use, renamed, or replaced" {
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }) |ver| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(ver);
        try it.allow(@backingInt(tcl.interp.Capability.interp));
        const got = try it.eval(
            \\interp hide {} dict
            \\set r [catch {::tcl::dict::get {a 1} a}]
            \\interp expose {} dict
            \\lappend r [::tcl::dict::get {a 1} a]
            \\rename string s2
            \\interp hide {} s2
            \\lappend r [catch {::tcl::string::length abc}]
            \\interp expose {} s2
            \\rename s2 string
            \\lappend r [::tcl::string::length abc]
            \\rename dict d
            \\proc dict args {}
            \\interp hide {} dict
            \\lappend r [::tcl::dict::get {a 1} a]
        );
        try std.testing.expectEqualStrings("1 1 1 3 1", try it.str(got));
    }
}

test "channels: a bad code of a handler, EAGAIN, busy fcopy, and line ends of gets follow tclsh 8.6.16 (#244)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.event));
    testkit.fakeEvents(&it);
    // The results come from tclsh 8.6.16.
    const got = try it.str(try it.eval(
        \\set r {}
        \\proc brk {cmd c args} {
        \\    switch $cmd { initialize {return {initialize finalize watch read}} finalize - watch {return} }
        \\    return -code break x
        \\}
        \\set c [chan create read brk]
        \\lappend r [catch {read $c 2} m] $m
        \\close $c
        \\proc again {cmd c args} {
        \\    switch $cmd { initialize {return {initialize finalize watch read}} finalize - watch {return} }
        \\    error EAGAIN
        \\}
        \\set c [chan create read again]
        \\lappend r [read $c 2] [eof $c]
        \\close $c
        \\lappend r [catch {fcopy a b c} m] $m
        \\proc odd {cmd c args} {
        \\    switch $cmd { initialize {return {initialize finalize watch read}} }
        \\}
        \\lappend r [catch {chan create read {odd}} m]
        \\proc nolist {args} {return "a \{b"}
        \\lappend r [catch {chan create read nolist} m] $m
        \\set r
    ));
    try std.testing.expectEqualStrings("1 {chan handler returned bad code: 3} {} 0 1 {wrong # args: should be \"fcopy input output ?-size size? ?-command callback?\"} 0 1 {chan handler \"nolist initialize\" returned non-list: unmatched open brace in list}", got);
}

test "chan copy: a limit error of a reflected driver keeps its message, and open |cmd & passes the &" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.event));
    testkit.fakeEvents(&it);
    _ = try it.eval(
        \\proc spin {cmd c args} {
        \\    switch $cmd { initialize {return {initialize finalize watch read}} finalize - watch {return} }
        \\    for {set i 0} {$i < 100000000} {incr i} {}
        \\    return x
        \\}
        \\proc sink {cmd c args} {
        \\    switch $cmd { initialize {return {initialize finalize watch write}} finalize - watch {return} }
        \\    return [string length [lindex $args 0]]
        \\}
        \\set a [chan create read spin]
        \\set b [chan create write sink]
    );
    it.compute_limit = 100_000;
    const r = it.eval("fcopy $a $b");
    try std.testing.expectError(error.TclError, r);
    try std.testing.expect(std.mem.indexOf(u8, try it.str(it.result), "invalid argument") == null);
}

test "open |cmd & reads the & as an argument, and close reaps the pid" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.exec));
    const got = try it.str(try it.eval(
        \\set f [open "|echo hi &" r]
        \\set s [gets $f]
        \\close $f
        \\set s
    ));
    try std.testing.expectEqualStrings("hi &", got);
}

test "channels: stdout and stderr write the line end of the platform, crlf on Windows (#1625)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels));
    try tcl.chan.useStdio(&it);
    const got = try it.str(try it.eval("list [fconfigure stdout -translation] [fconfigure stderr -translation]"));
    const want = if (@import("builtin").os.tag == .windows) "crlf crlf" else "lf lf";
    try std.testing.expectEqualStrings(want, got);
}

test "trace: an execution trace on ::tcl::string::equal runs for string equal (#2383)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // trace-39.1 of Tcl 9.1: a proc that calls the subcommand counts too.
    const got = try it.str(try it.eval(
        \\proc dotrace args {incr ::n}
        \\proc foo {} {string equal zip zap}
        \\set n 0
        \\foo
        \\trace add execution ::tcl::string::equal enter dotrace
        \\set r [list [string equal a b] $n [::tcl::string::equal a a] $n]
        \\foo
        \\lappend r $n
        \\trace remove execution ::tcl::string::equal enter dotrace
        \\foo
        \\lappend r $n [string length abc]
    ));
    try std.testing.expectEqualStrings("0 1 1 2 3 3 3", got);
}

test "trace: enterstep and leavestep traces run for each command of a call, and history follows tclsh 8.6.16 (#244)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // `history` comes with the capability `package`.
    try it.allow(@backingInt(tcl.interp.Capability.package));
    // The lines come from tclsh 8.6.16 (trace-21.5, 34.1, history-6.15).
    const got = try it.str(try it.eval(
        \\proc foo {a} {set b $a}
        \\set log {}
        \\proc t {args} {lappend ::log $args}
        \\trace add execution foo {enter leave enterstep leavestep} t
        \\foo 3
        \\trace remove execution foo {enter leave enterstep leavestep} t
        \\proc bar {} {lappend ::x bar}
        \\proc once {args} {lappend ::x $args; trace remove execution bar enterstep once}
        \\trace add execution bar enterstep once
        \\bar
        \\history clear
        \\history add {set q 1}
        \\history add {set q 2}
        \\list $log $::x [history event -1] [catch {history keep -3} m] $m [history info 1]
    ));
    try std.testing.expectEqualStrings(
        "{{{foo 3} enter} {{set b 3} enterstep} {{set b 3} 0 3 leavestep} {{foo 3} 0 3 leave}} {{{lappend ::x bar} enterstep} bar} {set q 1} 1 {illegal keep count \"-3\"} {     2  set q 2}",
        got,
    );
}

test "vars: uplevel levels, return -options, upvar, unset --, and array set follow tclsh 8.6.16 (#244)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // The results come from tclsh 8.6.16 (uplevel-4.x, cmdMZ-return-2.14,
    // upvar-8.4, set-old-7.14, set-old-8.35, var-10.1).
    const got = try it.str(try it.eval(
        \\set r {}
        \\lappend r [catch {uplevel {set y 1}} m] $m
        \\lappend r [apply {{} {uplevel -0xffffffff {set q 1}}}] [catch {apply {{} {uplevel 0.2 {}}}} m] $m
        \\lappend r [catch {return -level 0 -code error -options {-code foo -options {-code break}}}]
        \\lappend r [catch {apply {{} {upvar 0 b b}}} m] $m
        \\set -- abc
        \\lappend r [catch {unset --}] [info exists --] [catch {unset -- --}] [info exists --]
        \\set a 44
        \\lappend r [catch {array set a {k v}} m] $m [catch {array set arr(x) {}} m] $m
    ));
    try std.testing.expectEqualStrings(
        "1 {bad level \"1\"} 1 1 {bad level \"0.2\"} 3 1 {can't upvar from variable to itself} 0 1 0 0 1 {can't set \"a(k)\": variable isn't array} 1 {can't set \"arr(x)\": variable isn't array}",
        got,
    );
}

test "trace: a trace on an element makes the array, and unset runs the traces of each element (#244)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // The results come from tclsh 8.6.16 (trace-12.1, 12.8, 4.4, 4.6).
    const got = try it.str(try it.eval(
        \\set r {}
        \\proc t {args} {lappend ::r $args}
        \\trace add variable x(0) write t
        \\lappend r [catch {set x 22} m] $m
        \\set y 44
        \\lappend r [catch {trace add variable y(0) write t} m] $m
        \\set z(0) 18
        \\trace add variable z(1) unset t
        \\unset -nocomplain z(1)
        \\set w(1) 18
        \\trace add variable w(1) unset t
        \\unset w
        \\set r
    ));
    try std.testing.expectEqualStrings(
        "1 {can't set \"x\": variable is array} 1 {can't trace \"y(0)\": variable isn't array} {z 1 unset} {w 1 unset}",
        got,
    );
}
test "lset at the top level after lindex of the same list writes in place" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("set adj [lrepeat 20000 {}]");
    const before = it.heap.allocatedBytes();
    // A copy of the list at each pass allocates 20,000 values, 480 KB,
    // each time: more than 4 GB for the loop.
    _ = try it.eval("for {set v 0} {$v < 10000} {incr v} { lset adj $v [concat [lindex $adj $v] [list a $v]]; lset adj $v [concat [lindex $adj $v] [lindex $adj $v 0] b]; if {$v >= 0} { lset adj [expr {$v + 1}] [concat [lindex $adj [expr {$v + 1}]] c] } }");
    try std.testing.expect(it.heap.allocatedBytes() - before < 64 << 20);
    try std.testing.expectEqualStrings("{c a 9999 c b} c 20000", try it.str(try it.eval("list [lindex $adj 9999] [lindex $adj 10000] [llength $adj]")));
    // The cases of the values of the other holders of the list are in
    // tests/unit/lists.tcl.
}

test "lset in a proc after lindex of the same list writes in place" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // The JIT reads the cell the same way: list_shimmer is one helper.
    _ = try it.eval("proc r {} { set d [lrepeat 20000 -1]; for {set i 0} {$i < 20000} {incr i} { if {[lindex $d $i] >= 0} continue; set x [lindex $d $i]; lset d $i $i }; list [lindex $d end] [llength $d] }");
    const before = it.heap.allocatedBytes();
    // A copy at each pass allocates 20,000 values each time: 9 GB.
    try std.testing.expectEqualStrings("19999 20000", try it.str(try it.eval("r")));
    try std.testing.expect(it.heap.allocatedBytes() - before < 64 << 20);
}

test "lset through upvar writes in place in the list of the caller" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("proc l1 {hv i} { upvar 1 $hv h; lset h $i [lindex $h $i]; return }; proc r {} { set h [lrepeat 20000 {1 2}]; for {set i 0} {$i < 20000} {incr i} { l1 h $i }; llength $h }");
    const before = it.heap.allocatedBytes();
    // `upvar` settled the cell of the caller, so each `lset` copied the
    // list: 20,000 copies of 20,000 values.
    try std.testing.expectEqualStrings("20000", try it.str(try it.eval("r")));
    try std.testing.expect(it.heap.allocatedBytes() - before < 64 << 20);
}

test "an lset at the end of a proc whose result the caller drops writes in place" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("proc l1 {hv i} { upvar 1 $hv h; lset h $i [lindex $h $i] }; proc r {} { set h [lrepeat 20000 {1 2}]; for {set i 0} {$i < 20000} {incr i} { l1 h $i }; llength $h }");
    const before = it.heap.allocatedBytes();
    // The proc returns the list, so the cell shared it with the result and
    // the next `lset` copied it: 20,000 copies of 20,000 values.
    try std.testing.expectEqualStrings("20000", try it.str(try it.eval("r")));
    try std.testing.expect(it.heap.allocatedBytes() - before < 64 << 20);
}

test "lappend then lset of the same list writes in place" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("proc r {} { set h {}; for {set i 0} {$i < 20000} {incr i} { lappend h $i; lset h $i x }; llength $h }");
    const before = it.heap.allocatedBytes();
    // `lappend` left the list shared, so each `lset` copied it.
    try std.testing.expectEqualStrings("20000", try it.str(try it.eval("r")));
    _ = try it.eval("set h {}; for {set i 0} {$i < 20000} {incr i} { lappend h $i; lset h $i x }");
    try std.testing.expect(it.heap.allocatedBytes() - before < 64 << 20);
}

test "set x [lreplace $x ...] at the end of a proc whose result is dropped writes in place" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("proc t1 {hv} { upvar 1 $hv h; set h [lreplace $h end end] }; proc r {} { set h [lrepeat 20000 {1 2}]; lset h 0 x; for {set i 0} {$i < 20000} {incr i} { t1 h }; llength $h }");
    const before = it.heap.allocatedBytes();
    try std.testing.expectEqualStrings("0", try it.str(try it.eval("r")));
    try std.testing.expect(it.heap.allocatedBytes() - before < 64 << 20);
}

test "a foreach item that an operator reads as a number keeps the number in the list (#287)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // The templates of the JIT store no item yet: this is the interpreter.
    it.disableJit();
    const r = try it.eval(
        \\proc f {} {
        \\    set l [split "12 7 2.5 05 -0 1e3 x" " "]
        \\    set m $l
        \\    foreach x $l { if {[string is double $x]} { set y [expr {$x + 1}] } }
        \\    set ::l $l
        \\    list $l [lmap x $m {string length $x}] [lsort $m]
        \\}
        \\f
    );
    try std.testing.expectEqualStrings("{12 7 2.5 05 -0 1e3 x} {2 1 3 2 2 3 1} {-0 05 12 1e3 2.5 7 x}", try it.str(r));
    const items = (try it.getVarPlain("::l")).list.items();
    // The canonical text of an integer gets the number. The rest stays
    // text, also 2.5: in 8.6 `tcl_precision` can change the text of a double.
    try std.testing.expectEqual(@as(i64, 12), items[0].int);
    try std.testing.expectEqual(@as(i64, 7), items[1].int);
    for (items[2..]) |v| try std.testing.expect(v == .str);
}

test "file rename and file copy do not put a folder over a file, or a file over a folder, as tclsh 8.6 (#244)" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    const root = try tmpFolder(&name, "overwrite");
    defer removeFolder(root);
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try tcl.fsroot.setRoot(&it, root);
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    const got = try it.str(try it.eval(
        \\file mkdir td1 td2/tf1
        \\close [open tf1 w]
        \\close [open td3 w]
        \\set r {}
        \\lappend r [catch {file rename -force tf1 td2} m] $m [catch {file copy -force td1 td3} m] $m
        \\lappend r [catch {file copy tf1 ""} m o] $m [dict get $o -errorcode] [catch {file rename ""  x} m] $m
    ));
    try std.testing.expectEqualStrings("1 {can't overwrite directory \"td2/tf1\" with file \"tf1\"} 1 {can't overwrite file \"td3\" with directory \"td1\"} 1 {error copying \"tf1\" to \"\": no such file or directory} {POSIX ENOENT {no such file or directory}} 1 {error renaming \"\": no such file or directory}", got);
}

test "file link, file copy, file delete, and ~ in the root folder give the errors of tclsh 8.6 (#244)" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    const root = try tmpFolder(&name, "fcmd244");
    defer removeFolder(root);
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v8_6);
    try tcl.fsroot.setRoot(&it, root);
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file) | @backingInt(cap.env) | @backingInt(cap.interp));
    const got = try it.str(try it.eval(
        \\file mkdir d1/x d2/d1 h/sub e
        \\close [open f w]
        \\set r {}
        \\# The link errors of a name or a target come first.
        \\lappend r [catch {file link f d1} m] $m [catch {file link l nope} m] $m [catch {file link no/l f} m] $m [catch {file link l f} m] $m
        \\# A copy puts no folder over a folder.
        \\lappend r [catch {file copy -force d1 d2} m] $m
        \\# A folder with no permissions: rmdir alone for an empty one, and -force opens the top.
        \\file attributes e -permissions 0
        \\file mkdir p/q
        \\file attributes p -permissions 0
        \\lappend r [catch {file delete e}] [file exists e] [catch {file delete -force p}] [file exists p]
        \\# ~ is $env(HOME), a path of the root; ~ with no HOME is an error.
        \\set env(HOME) /h
        \\lappend r [glob -tails -directory ~ *] [file normalize ~/sub]
        \\unset env(HOME)
        \\lappend r [catch {file mkdir ~/a} m] $m [file exists ~]
        \\# A child has the standard channels in file channels, as in chan names.
        \\interp create c
        \\lappend r [lsort [c eval {file channels}]]
    ));
    try std.testing.expectEqualStrings("1 {could not create new link \"f\": that path already exists} 1 {could not create new link \"l\": target \"nope\" doesn't exist} 1 {could not create new link \"no/l\": no such file or directory} 1 {could not create new link \"l\": links are not available in the root folder} 1 {error copying \"d1\" to \"d2/d1\": file already exists} 0 0 0 0 sub /h/sub 1 {couldn't find HOME environment variable to expand path} 0 {stderr stdin stdout}", got);
}

test "file rename of the root, a copy into a missing folder, glob of an empty pattern, and ~user in the root folder follow tclsh 8.6 (#244)" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    const root = try tmpFolder(&name, "fcmd244b");
    defer removeFolder(root);
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v8_6);
    try tcl.fsroot.setRoot(&it, root);
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    const got = try it.str(try it.eval(
        \\file mkdir td1 h
        \\close [open f w]
        \\close [open ./~nobodyhere w]
        \\set r {}
        \\lappend r [catch {file rename / td1} m] $m [catch {file rename -force / tf1} m] $m
        \\lappend r [catch {file copy f no/such/g} m] $m [file exists no]
        \\lappend r [glob -dir h {{}}] [glob -dir h -tails {{}}] [catch {glob -dir nope {{}}}]
        \\lappend r [file exists ~nobodyhere] [file exists ./~nobodyhere] [file owned f]
        \\lappend r [catch {open "f\x00"} m] [string map {\x00 @} $m]
    ));
    try std.testing.expectEqualStrings("1 {error renaming \"/\" to \"td1\": file already exists} 1 {error renaming \"/\" to \"tf1\": trying to rename a volume or move a directory into itself} 1 {error copying \"f\" to \"no/such/g\": no such file or directory} 0 h/ . 1 0 1 1 1 {couldn't open \"f@\": filename is invalid on this platform}", got);
}

test "glob -types l matches a symbolic link, also one that names no file, as tclsh (#1708)" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    const root = try tmpFolder(&name, "glob1708");
    defer removeFolder(root);
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v8_6);
    // Host mode, as tclsh: a root folder follows no link at all.
    try tcl.fsroot.setHost(&it);
    try it.setVar("dir", .{ .str = root });
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    // `file link` needs its target, so the test makes the links here.
    const linux = tcl.sys.os;
    const dir: i32 = @intCast(linux.open(root, .{ .DIRECTORY = true }, 0));
    defer _ = linux.close(dir);
    for ([_][2][:0]const u8{ .{ "f", "lf" }, .{ "d", "ld" }, .{ "gone", "dangling" } }) |l| {
        try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat(l[0], dir, l[1])));
    }
    const got = try it.str(try it.eval(
        \\cd $dir
        \\file mkdir d
        \\close [open f w]
        \\set r {}
        \\foreach t {l {d l} d f {f l} r} { lappend r [lsort [glob -nocomplain -types $t *]] }
        \\lappend r [catch {glob ~nouser/*} m] $m
    ));
    // The values of tclsh 8.6.16 and 9.1.0 for the same folder. A link
    // that names no file matches only `l`.
    try std.testing.expectEqualStrings("{dangling ld lf} {d dangling ld lf} {d ld} {f lf} {dangling f ld lf} {d f ld lf} 1 {user \"nouser\" doesn't exist}", got);
}

test "source applies the code of a return, file attributes checks the value first, and file copy keeps the mode, as tclsh 8.6 (#244)" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    const root = try tmpFolder(&name, "fcmd244c");
    defer removeFolder(root);
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v8_6);
    try tcl.fsroot.setRoot(&it, root);
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file) | @backingInt(cap.env));
    const got = try it.str(try it.eval(
        \\proc put {f text} {set c [open $f w]; puts -nonewline $c $text; close $c}
        \\put s1 {return -code break "Silly result"}
        \\put s2 {return -code error -errorinfo "Simulated stuff" -errorcode {a b c}}
        \\put s3 {return -level 2 up}
        \\set r {}
        \\lappend r [catch {source s1} m] $m
        \\lappend r [catch {source s2} m] $m $::errorInfo $::errorCode
        \\proc p {} {source s3; return no}
        \\lappend r [p]
        \\# A change checks its value before the file.
        \\lappend r [catch {file attributes nope -group foozzz} m] $m [catch {file attributes nope -permissions 0o000} m] $m
        \\# A copy keeps the bits of the mode; a folder shows its type bit.
        \\put f x
        \\file attributes f -permissions 0o472
        \\file mkdir d
        \\file attributes d -permissions 0o751
        \\file copy f g
        \\file copy d e
        \\lappend r [file attributes g -permissions] [file attributes e -permissions]
        \\file attributes f -permissions 0o644
        \\file attributes g -permissions 0o644
        \\# The home folder in glob is a name, not a pattern.
        \\file mkdir {h/a*b}
        \\set env(HOME) {/h/a*b}
        \\lappend r [glob ~] [glob ~\\/]
    ));
    try std.testing.expectEqualStrings("3 {Silly result} 1 {} {Simulated stuff\n    invoked from within\n\"source s2\"} {a b c} up 1 {could not set group for file \"nope\": group \"foozzz\" does not exist} 1 {could not set permissions for file \"nope\": no such file or directory} 00472 040751 /h/a*b /h/a*b/", got);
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

fn bgNow(_: ?*anyopaque) i64 {
    return 0;
}

fn bgSleep(_: ?*anyopaque, _: i64) void {}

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

var deinit_seen: u32 = 0;
fn seeDeinit(it: *tcl.Interp) void {
    // The interpreter still works in the hook.
    _ = it.eval("set x 1") catch return;
    deinit_seen += 1;
}

test "on_deinit runs once when a child is deleted" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    _ = try it.eval("interp create c");
    const c = it.children.get("c").?.it;
    c.on_deinit = seeDeinit;
    deinit_seen = 0;
    _ = try it.eval("interp delete c");
    try std.testing.expectEqual(@as(u32, 1), deinit_seen);
    // A child of a child runs its hook when the root goes.
    _ = try it.eval("interp create d; interp create {d e}");
    it.children.get("d").?.it.children.get("e").?.it.on_deinit = seeDeinit;
}

test "a name with three leading colons is the global variable without the first colon" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = 10_000_000;
    _ = try it.eval("set :::v 1");
    try std.testing.expectEqualStrings("1", try evalStr(&it, "info exists v"));
    try std.testing.expectEqualStrings("0", try evalStr(&it, "info exists :v"));
    _ = try it.eval("proc p {} { global :w; set :w 2 }; p");
    try std.testing.expectEqualStrings("0", try evalStr(&it, "info exists w"));
    try std.testing.expectEqualStrings("2", try evalStr(&it, "proc r {} {global :w; set :w}; r"));
    _ = try it.eval("proc q {} {global {}}; q");
}

fn testExitCmd(it: *tcl.Interp, _: []const tcl.Value, _: ?*tcl.interp.Cmd) tcl.Error!tcl.Value {
    return it.fail("exit of the root", .{});
}

test "a child has the exit of its parent, and none when the parent has none" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    const none = try it.eval("interp create a; list [a eval {info commands exit}]");
    try std.testing.expectEqualStrings("{}", try it.str(none));
    try it.register("exit", testExitCmd);
    const got = try it.eval(
        \\interp create b; interp create c -safe
        \\list [b eval {info commands exit}] [catch {b eval exit} m] $m [c eval {info commands exit}] [interp hidden c]
    );
    try std.testing.expectEqualStrings("exit 1 {exit of the root} {} exit", try it.str(got));
}

test "a link to a variable of a deleted namespace or array fails a write, as in Tcl" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const got = try it.eval(
        \\namespace eval a { variable foo 2 }
        \\upvar 0 a::foo foo
        \\namespace delete a
        \\proc p {} { array set x {0 1}; upvar 0 x(0) y; unset x; list [catch {set y 1} m] $m }
        \\proc q {} { upvar nosuch y; info vars }
        \\set k [namespace eval n { variable r 1; namespace delete [namespace current]; set r }]
        \\list [catch {set foo 3} m] $m [p] [q] $k
    );
    try std.testing.expectEqualStrings("1 {can't set \"foo\": upvar refers to variable in deleted namespace} {1 {can't set \"y\": upvar refers to element in deleted array}} y 1", try it.str(got));
}

test "a map of info that keeps exists keeps the inline forms (ztcl#2316)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // ztk points `info loaded` at a proc of its own this way.
    var got = try it.eval(
        \\proc ::myLoaded args { return MINE }
        \\set m [namespace ensemble configure ::info -map]
        \\dict set m loaded ::myLoaded
        \\namespace ensemble configure ::info -map $m
        \\proc f {} { set n 0; for {set i 0} {$i < 3} {incr i} { incr n }; list $n [info exists n] [info exists zz] [info loaded] }
        \\f
    );
    try std.testing.expectEqualStrings("3 1 0 MINE", try it.str(got));
    try std.testing.expect(it.safe_epoch == it.epoch);
    // A map that sends exists elsewhere runs the general command.
    got = try it.eval(
        \\proc ::myExists args { return HIT }
        \\dict set m exists ::myExists
        \\namespace ensemble configure ::info -map $m
        \\f
    );
    try std.testing.expectEqualStrings("3 HIT HIT MINE", try it.str(got));
    try std.testing.expect(it.safe_epoch != it.epoch);
}

test "a renamed ::tcl::info::exists runs for `info exists` in a proc, as in Tcl" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const got = try it.eval(
        \\proc f {} { info exists x }
        \\set a [f]
        \\rename ::tcl::info::exists ::xe
        \\proc ::tcl::info::exists args { return HIT }
        \\list $a [f]
    );
    try std.testing.expectEqualStrings("0 HIT", try it.str(got));
}

test "a child of tclsh sources init.tcl of TCL_LIBRARY, and no other" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file) | @backingInt(tcl.interp.Capability.env) | @backingInt(tcl.interp.Capability.interp));
    try tcl.fsroot.setHost(&it);
    it.tclsh_init = true;
    defer testkit.removeOwn("ztcl-init-test");
    const r = try it.eval(try testkit.own(it.alloc(),
        \\set d [file join [pwd] .zig-cache ztcl-init-test]; file delete -force $d; file mkdir $d
        \\set f [open $d/init.tcl w]; puts $f {set ::TEST_INIT 1}; close $f
        \\set old [pwd]; cd $d; unset -nocomplain ::env(TCL_LIBRARY)
        \\interp create c1; set r [c1 eval {info exists ::TEST_INIT}]; interp delete c1
        \\set ::env(TCL_LIBRARY) .
        \\interp create c2; lappend r [c2 eval {info exists ::TEST_INIT}]; interp delete c2
        \\interp create -safe c3; lappend r [c3 eval {info exists ::TEST_INIT}]; interp delete c3
        \\unset ::env(TCL_LIBRARY); cd $old; set r
    ));
    try std.testing.expectEqualStrings("0 1 0", try it.str(r));
}

test "Tcl 9.1 messages and forms of the expression and list commands" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    const cases = [_][2][]const u8{
        // The compiled order of the arguments of a mathop command.
        .{ "catch {tcl::mathop::+ x 0} m; set m", "cannot use non-numeric string \"x\" as left operand of \"+\"" },
        .{ "catch {tcl::mathop::+ 0 x} m; set m", "cannot use non-numeric string \"x\" as right operand of \"+\"" },
        .{ "catch {tcl::mathop::+ x} m; set m", "cannot use non-numeric string \"x\" as left operand of \"+\"" },
        .{ "catch {tcl::mathop::& 1 2 3.0} m; set m", "cannot use floating-point value \"3.0\" as left operand of \"&\"" },
        .{ "catch {tcl::mathop::** 1 x 1} m; set m", "cannot use non-numeric string \"x\" as left operand of \"**\"" },
        // A math function reads its argument as Tcl 8.6 does, with "a list".
        .{ "catch {expr {isqrt({a b})}} m; set m", "expected number but got a list" },
        .{ "catch {expr {sqrt(NaN)}} m; set m", "floating point value is Not a Number" },
        .{ "catch {expr {min()}} m; set m", "not enough arguments for math function \"min\"" },
        .{ "expr {max# comment\n(1,2)}", "2" },
        .{ "catch {if {\"0 < 3\"} {}} m; set m", "expected boolean value but got a list" },
        // Index words.
        .{ "catch {string index abcd en} m; string match {bad index*} $m", "1" },
        .{ "catch {string index abcd {end- 1}} m; string match {bad index*} $m", "1" },
        .{ "string index abcd {end-1 }", "c" },
        .{ "tcl_endOfWord {ab cd} {}", "2" },
        .{ "set x \\{; catch {lindex {a b c} $x} m; set m", "bad index \"{\": must be integer?[+-]integer? or end?[+-]integer?" },
        .{ "set l {x y}; catch {lpop l {1 0}} m; string match {bad index*} $m", "1" },
        .{ "lsearch -subindices -index end {{1 a}} a", "0 1" },
        .{ "catch {lsearch -index -2 a a} m; set m", "index \"-2\" out of range" },
        // The switch variables: the index variable is set first.
        .{ "set x -; set y -; catch {switch -regexp -indexvar x -matchvar y(y) abc {. {}}}; list $x $y", "{{0 0}} -" },
        // The regexp text and the escape \\z.
        .{ "catch {regexp (*) a} m; set m", "cannot compile regular expression pattern: invalid quantifier operand" },
        .{ "regexp {a\\z} a", "1" },
        // lseq.
        .{ "catch {lseq 1 7 or 3} m; set m", "bad operation \"or\": must be .., to, count, or by" },
        .{ "lseq 5 by 2", "0 2 4 6 8" },
        .{ "list [lseq 0 count 3.0] [lseq 3.0]", "{0 1 2} {0 1 2}" },
        .{ "catch {lseq 3.1} m; set m", "expected integer but got \"3.1\"" },
        .{ "catch {lseq 0x7fffffffffffffff count 2} m; set m", "invalid arithmetic series parameter values" },
        .{ "catch {lseq 0xfffffffffffffffe 0xffffffffffffffff} m; set m", "integer value too large to represent" },
        .{ "lseq Inf count 3", "Inf Inf Inf" },
        // lappend has no read trace in each form.
        .{ "array set a {}; proc nonull {v k o} {error no}; trace add variable a read nonull; lappend a(k) v", "v" },
        .{ "unset a; unset -nocomplain ::r; trace add variable a read foo; proc foo {args} {append ::r $args}; lappend a(b) x; set ::r", "a b read" },
    };
    for (cases) |c| {
        std.testing.expectEqualStrings(c[1], try it.str(try it.eval(c[0]))) catch |e| {
            std.debug.print("in: {s}\n", .{c[0]});
            return e;
        };
    }
}

test "file errors and permissions follow Tcl 9.1" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setRoot(&it, ".zig-cache");
    it.tcl = .v9_1;
    _ = try it.eval("file delete -force t9e; file mkdir t9e; close [open t9e/a w]; close [open t9e/b w]");
    defer _ = it.eval("file delete -force t9e") catch {};
    try std.testing.expectEqualStrings("error renaming \"t9e/a\" to \"t9e/b\": file exists", try it.str(try it.eval("catch {file rename t9e/a t9e/b} m; set m")));
    try std.testing.expectEqualStrings("POSIX EEXIST {file exists}", try it.str(try it.eval("set ::errorCode")));
    // Windows has no -permissions, as in Tcl.
    if (@import("builtin").os.tag != .windows) {
        _ = try it.eval("file attributes t9e/a -permissions 0472");
        try std.testing.expectEqualStrings("0o472", try it.str(try it.eval("file attributes t9e/a -permissions")));
    }
    try std.testing.expectEqualStrings("wrong # args: should be \"file tildeexpand path\"", try it.str(try it.eval("catch {file tildeexpand} m; set m")));
}

test "Tcl 9.1 level words, array for, return options, and try variable lists" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    const got = try it.str(try it.eval(
        \\set r {}
        \\lappend r [catch {apply {{} {uplevel -1 {}}}} m] $m
        \\lappend r [catch {apply {{} {uplevel 0.2 {}}}} m] $m
        \\array set a {a 1 b 2 c 3}
        \\lappend r [catch {array for {k v} a {unset a(c)}} m] $m
        \\catch {return -level 0 -options {-options {-foo 1} -options {-bar 2}}} -> o
        \\lappend r $o
        \\lappend r [catch {return -errorstack a x} m] $m
        \\try {list} on ok {x y z} {lappend r ok3}
        \\set r
    ));
    try std.testing.expectEqualStrings(
        "1 {bad level \"-1\"} 1 {invalid command name \"0.2\"} 1 {array changed during iteration} {-foo 1 -bar 2 -code 0 -level 0} 1 {forbidden odd-sized list for -errorstack: \"a\"} ok3",
        got,
    );
}

test "return -options with deep nesting is an error under Tcl 9.1" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    const got = try it.str(try it.eval(
        \\set o {-x 1}
        \\for {set i 0} {$i < 200000} {incr i} {set o [list -options $o]}
        \\catch {return -level 0 -options $o}
    ));
    try std.testing.expect(got.len > 0);
}

test "the system encoding of a locale, as tclsh gives it" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cases = [_]struct { env: []const [:0]const u8, want: []const u8 }{
        .{ .env = &.{"LANG=C"}, .want = "iso8859-1" },
        .{ .env = &.{}, .want = "iso8859-1" },
        .{ .env = &.{"LANG=en_US.UTF-8"}, .want = "utf-8" },
        .{ .env = &.{"LANG=de_DE.UTF-8@euro"}, .want = "iso8859-1" },
        .{ .env = &.{"LANG=C.utf8"}, .want = "utf-8" },
        .{ .env = &.{ "LANG=C", "LC_ALL=japanese" }, .want = "euc-jp" },
        .{ .env = &.{ "LC_ALL=", "LC_CTYPE=ru_RU", "LANG=C" }, .want = "iso8859-5" },
        .{ .env = &.{"LANG=fr_FR.ISO-8859-15"}, .want = "iso8859-15" },
        .{ .env = &.{"LANG=xx_YY.nosuch"}, .want = "iso8859-1" },
        .{ .env = &.{"LANG=xx.binary"}, .want = "iso8859-1" },
    };
    for (cases) |c| try std.testing.expectEqualStrings(c.want, tcl.enc.fromEnvironment(&it, c.env));
}

test "a read of UTF-8 under a profile in 9.1: bytes that the end of the file cuts, surrogates, and C0 80 (#978)" {
    if (!tcl.fsroot.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    try tcl.fsroot.setRoot(&it, ".zig-cache");
    try it.setTclVersion(.v9_1);
    _ = try it.eval(
        \\proc cps s {join [lmap c [split $s ""] {format %X [scan $c %c]}]}
        \\proc rd {bytes profile args} {
        \\    set o [open p978.bin wb]; puts -nonewline $o $bytes; close $o
        \\    set f [open p978.bin]
        \\    fconfigure $f -encoding utf-8 -profile $profile
        \\    set r [catch {read $f {*}$args} m]
        \\    close $f
        \\    file delete p978.bin
        \\    if {$r} { return ERR }
        \\    cps $m
        \\}
    );
    const cases = [_][2][]const u8{
        .{ "rd ab\\xe9 strict", "ERR" },
        .{ "rd ab\\xe9 replace", "61 62 FFFD" },
        .{ "rd ab\\xe2\\x82 replace", "61 62 FFFD FFFD" },
        .{ "rd ab\\xe2\\x82\\nc replace 3", "61 62 FFFD" },
        .{ "rd ab\\xe2\\x82\\nc strict 3", "ERR" },
        // A surrogate half and C0 80 are one character each.
        .{ "rd \\xed\\xa0\\x80a replace 2", "FFFD 61" },
        .{ "rd \\xc0\\x80a replace 2", "FFFD 61" },
        .{ "rd \\xed\\xa0\\x80\\xc0\\x80\\x82 tcl8", "D800 0 201A" },
    };
    for (cases) |c| try std.testing.expectEqualStrings(c[1], try it.str(try it.eval(c[0])));
}

test "package files gives the files of the last load of a package in 9.1 (TIP 459)" {
    if (!tcl.fsroot.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file) | @backingInt(cap.package));
    try tcl.fsroot.setRoot(&it, ".zig-cache");
    try it.setTclVersion(.v9_1);
    const cases = [_][2][]const u8{
        .{ "writeFile pf-b.tcl {package provide pfb 1.0}; writeFile pf-a.tcl {package ifneeded pfb 1.0 {source pf-b.tcl}}", "" },
        .{ "source pf-a.tcl; package require pfb; package files pfb", "pf-a.tcl pf-b.tcl" },
        .{ "package forget pfb; package files pfb", "" },
        .{ "package files nosuch", "" },
        .{ "catch {package files} m; set m", "wrong # args: should be \"package files package\"" },
        .{ "file delete pf-a.tcl pf-b.tcl", "" },
    };
    for (cases) |c| try std.testing.expectEqualStrings(c[1], try it.str(try it.eval(c[0])));
    try it.setTclVersion(.v8_6);
    try std.testing.expectError(error.TclError, it.eval("package files pfb"));
}

test "clock add takes weekdays and unit prefixes in 9.1, and the exact unit in 8.6" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.clock));
    try it.setTclVersion(.v9_1);
    const cases = [_][2][]const u8{
        // 1385164800 is Saturday 2013-11-23 00:00 UTC.
        .{ "clock add 1385164800 1 weekday -gmt 1", "1385337600" },
        .{ "clock add 1385164800 -1 weekdays -gmt 1", "1384992000" },
        .{ "clock add 1385164800 0 weekdays -gmt 1", "1385164800" },
        .{ "clock add 1385164800 5 weekdays -gmt 1", "1385683200" },
        .{ "clock add 0 1 h 1 week -gmt 1", "608400" },
        .{ "catch {clock add 0 1 w -gmt 1} m; list $m $::errorCode", "{ambiguous unit \"w\": must be years, months, week, weeks, days, weekdays, hours, minutes, or seconds} {TCL LOOKUP INDEX unit w}" },
    };
    for (cases) |c| try std.testing.expectEqualStrings(c[1], try it.str(try it.eval(c[0])));
    try it.setTclVersion(.v8_6);
    try std.testing.expectEqualStrings("{unknown unit \"Days\", must be  years, months, weeks, days, hours, minutes or seconds} {CLOCK badUnit Days}", try it.str(try it.eval("catch {clock add 0 1 Days -gmt 1} m; list $m $::errorCode")));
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

test "fconfigure -nodelay and -keepalive of a socket in Tcl 9 (TIP 344), and the order of the options" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try it.allow(@backingInt(tcl.interp.Capability.socket) | @backingInt(tcl.interp.Capability.channels));
    _ = try it.eval(
        \\set srv [socket -server {apply {{c a p} {close $c}}} -myaddr 127.0.0.1 0]
        \\set c [socket 127.0.0.1 [lindex [fconfigure $srv -sockname] 2]]
    );
    try std.testing.expectEqualStrings("-blocking -buffering -buffersize -encoding -eofchar -profile -translation -peername -sockname -keepalive -nodelay", try evalStr(&it, "dict keys [fconfigure $c]"));
    try std.testing.expectEqualStrings("-blocking -buffering -buffersize -encoding -eofchar -profile -translation -sockname -keepalive -nodelay", try evalStr(&it, "dict keys [fconfigure $srv]"));
    try std.testing.expectEqualStrings("0 0 1 1 1", try evalStr(&it, "list [fconfigure $c -nodelay] [fconfigure $c -keepalive] [fconfigure $c -nodelay 1; fconfigure $c -nodelay] [fconfigure $c -keep yes; fconfigure $c -keepalive] [fconfigure $c -nod]"));
    try std.testing.expectEqualStrings("{expected boolean value but got \"x\"} {bad option \"-bogus\": should be one of -blocking, -buffering, -buffersize, -encoding, -eofchar, -profile, -translation, -keepalive, or -nodelay} {bad option \"-bogus\": should be one of -blocking, -buffering, -buffersize, -encoding, -eofchar, -profile, -translation, -connecting, -keepalive, -nodelay, -peername, or -sockname}", try evalStr(&it,
        \\lmap s {{fconfigure $c -nodelay x} {fconfigure $c -bogus 1} {fconfigure $srv -bogus}} { catch $s m; set m }
    ));
    _ = try it.eval("close $c; close $srv");
    // Tcl 8.6 has neither, and -translation comes before -peername.
    try it.setTclVersion(.v8_6);
    _ = try it.eval(
        \\set srv [socket -server {apply {{c a p} {close $c}}} -myaddr 127.0.0.1 0]
        \\set c [socket 127.0.0.1 [lindex [fconfigure $srv -sockname] 2]]
    );
    try std.testing.expectEqualStrings("-blocking -buffering -buffersize -encoding -eofchar -translation -peername -sockname", try evalStr(&it, "dict keys [fconfigure $c]"));
    try std.testing.expectEqualStrings("bad option \"-nodelay\": should be one of -blocking, -buffering, -buffersize, -encoding, -eofchar, -translation, -connecting, -peername, or -sockname", try evalStr(&it, "catch {fconfigure $srv -nodelay} m; set m"));
    // A server has no peer: the error of the system, with its code.
    try std.testing.expectEqualStrings("{can't get peername: socket is not connected} {POSIX ENOTCONN {socket is not connected}}", try evalStr(&it, "catch {fconfigure $srv -peername} m o; list $m [dict get $o -errorcode]"));
    _ = try it.eval("close $c; close $srv");
}

test "dict takes a unique prefix of a subcommand" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try std.testing.expectEqualStrings("1 x 3 {a 1 b 2}", try it.str(try it.eval(
        \\list [dict getd {a 1} a x] [dict getd {a 1} b x] [dict si {a 1 b 2 c 3}] [dict rep {a 1} b 2]
    )));
    try std.testing.expectError(error.TclError, it.eval("dict ge {a 1} a"));
}

test "the -eofchar of Tcl 9 is the end character of the input only" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try it.allow(@backingInt(tcl.interp.Capability.channels));
    try std.testing.expectEqualStrings("{} O D {bad value for -eofchar: must be non-NUL ASCII character}", try it.str(try it.eval(
        \\lassign [chan pipe] r w
        \\set l [list [fconfigure $w -eofchar]]
        \\fconfigure $r -eofchar {O {}}
        \\lappend l [fconfigure $r -eofchar]
        \\fconfigure $r -eofchar D
        \\lappend l [fconfigure $r -eofchar]
        \\foreach bad {{a b} {1 2 3} {{} a} ab} {
        \\    if {[catch {fconfigure $r -eofchar $bad} m]} {set last $m} else {lappend l $bad}
        \\}
        \\lappend l $last
        \\close $r; close $w
        \\set l
    )));
}

test "a strict read error of Tcl 9 gives the text before the error as -data" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try it.allow(@backingInt(tcl.interp.Capability.channels));
    try std.testing.expectEqualStrings("1 A 0", try it.str(try it.eval(
        \\lassign [chan pipe] r w
        \\fconfigure $w -translation binary
        \\puts -nonewline $w A\x81; close $w
        \\fconfigure $r -encoding utf-8 -translation lf -profile strict
        \\set l [list [catch {read $r} m d] [dict get $d -data]]
        \\close $r
        \\catch {error x} m d
        \\lappend l [dict exists $d -data]
    )));
}

test "Tcl 9 writes no end character at the close of a channel" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try it.allow(@backingInt(tcl.interp.Capability.channels));
    try std.testing.expectEqualStrings("4", try it.str(try it.eval(
        \\lassign [chan pipe] r w
        \\fconfigure $w -translation lf -eofchar \x1A
        \\puts $w abc
        \\close $w
        \\set n [string length [read $r]]
        \\close $r
        \\set n
    )));
}

test "Tcl 9 refuses a character above U+00FF on a binary channel" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try it.allow(@backingInt(tcl.interp.Capability.channels));
    try std.testing.expectEqualStrings("1 0", try it.str(try it.eval(
        \\lassign [chan pipe] r w
        \\fconfigure $w -translation binary
        \\set l [list [catch {puts -nonewline $w \u0410}] [catch {puts -nonewline $w \xe9}]]
        \\close $w; close $r
        \\set l
    )));
}

test "Tcl 9 refuses a wide character in iso8859-1 with -profile strict" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try it.allow(@backingInt(tcl.interp.Capability.channels));
    try std.testing.expectEqualStrings("1 0", try it.str(try it.eval(
        \\lassign [chan pipe] r w
        \\fconfigure $w -encoding iso8859-1
        \\set a [catch {puts -nonewline $w \u2022}]
        \\fconfigure $w -profile strict
        \\set l [list [catch {puts -nonewline $w \u2022}] $a]
        \\close $w; close $r
        \\set l
    )));
}

test "read with a count ends at a character that the input cuts (#2599)" {
    if (comptime !tcl.interp.chan_supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }) |v| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try it.allow(@backingInt(tcl.interp.Capability.channels));
        const r = try it.eval(
            \\set out {}
            \\foreach {enc one two} {
            \\    unicode "a\0b" "\0c\0"
            \\    unicode "a\0\x3d\xd8" "\x00\xdeb\0"
            \\    shiftjis "a\x82" "\xa0b"
            \\    iso2022-jp "a\x1b\x24" "B\x24\x22\x1b(B"
            \\} {
            \\    lassign [chan pipe] r w
            \\    fconfigure $r -blocking 0 -encoding $enc
            \\    fconfigure $w -translation binary -buffering none
            \\    puts -nonewline $w $one
            \\    set x [read $r 5]
            \\    lappend x [fblocked $r]
            \\    puts -nonewline $w $two
            \\    scan [read $r 5] %c c
            \\    lappend out $x [format %x $c]
            \\    close $r; close $w
            \\}
            \\set out
        );
        try std.testing.expectEqualStrings("{a 1} 62 {a 1} 1f600 {a 1} 3042 {a 1} 3042", try it.str(r));
    }
}

test "Tcl 9 reads a byte with no character in a table encoding as a strict error" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try it.allow(@backingInt(tcl.interp.Capability.channels));
    try std.testing.expectEqualStrings("1 ab", try it.str(try it.eval(
        \\lassign [chan pipe] r w
        \\fconfigure $w -translation binary
        \\puts -nonewline $w ab\xc1; close $w
        \\fconfigure $r -encoding ascii -profile strict
        \\set c [catch {read $r} m o]
        \\close $r
        \\list $c [dict get $o -data]
    )));
}

test "Tcl 9 writes a character with no byte in a table encoding as a strict error" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try it.allow(@backingInt(tcl.interp.Capability.channels));
    try std.testing.expectEqualStrings("1 0", try it.str(try it.eval(
        \\lassign [chan pipe] r w
        \\fconfigure $w -encoding ascii -profile strict
        \\set a [catch {puts -nonewline $w \xc1}]
        \\fconfigure $w -profile tcl8
        \\set l [list $a [catch {puts -nonewline $w \xc1}]]
        \\close $w; close $r
        \\set l
    )));
}

test "the error trace of an enter trace names the trace script" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try std.testing.expectEqualStrings("bar\n    while executing\n\"error bar\"\n    (enter trace on \"foo 1\")|INNER {error bar}", try it.str(try it.eval(
        \\proc foo args {}
        \\trace add execution foo enter {error bar;#}
        \\catch {foo 1} m d
        \\return "[dict get $d -errorinfo]|[dict get $d -errorstack]"
    )));
}

test "the unknown handler of an alias target is found from the global namespace" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    try std.testing.expectEqualStrings("global global t1", try it.str(try it.eval(
        \\proc ::unknown args { return global }
        \\set c [interp create]
        \\$c alias bar noSuchCommand
        \\interp alias {} baz {} noSuchCommand
        \\namespace eval t1 { namespace unknown unknown; proc unknown args { return t1 }; set r [list [$::c eval bar] [baz]] }
        \\namespace eval t1 { namespace unknown ::t1::unk; proc unk args { return t1 }; lappend r [baz] }
    )));
}

test "an error of interp eval in Tcl 9 names the line of the script" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    try std.testing.expectEqualStrings("divide by zero\n    invoked from within\n\"expr {1/0}\"\n    (\"interp eval\" body line 3)", try it.str(try it.eval(
        \\set i [interp create]
        \\catch {$i eval "#1\n#2\nexpr {1/0}"} m o
        \\interp delete $i
        \\string range [dict get $o -errorinfo] 0 [string first ")" [dict get $o -errorinfo]]
    )));
}

test "safe: sync mode, -autoPath, and the library procs of a safe child" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const C = tcl.interp.Capability;
    try it.allow(@backingInt(C.package) | @backingInt(C.interp) | @backingInt(C.file));
    try it.setTclVersion(.v9_1);
    _ = try it.eval("package require safe");
    try std.testing.expectEqualStrings("0", try it.str(try it.eval("safe::setSyncMode")));
    _ = try it.eval("set c [safe::interpCreate -accessPath {/a /b} -autoPath {/b /x}]");
    // The child gets the tokens of the folders of -autoPath in its path.
    try std.testing.expectEqualStrings("{{$p(:1:)}} {/b /x} {/a /b}", try it.str(try it.eval("list [$c eval set auto_path] [lindex [safe::interpConfigure $c -autoPath] 1] [safe::DetokPath $c {{$p(:0:)} {$p(:1:)}}]")));
    // auto_load and the package search run in the child.
    try std.testing.expectEqualStrings("auto_load ::tclPkgUnknown", try it.str(try it.eval("$c eval {list [info commands auto_load] [lindex [package unknown] end]}")));
    try std.testing.expectEqualStrings("cannot set new value while Safe Base child interpreters exist", try it.str(try it.eval("catch {safe::setSyncMode 1} m; set m")));
    _ = try it.eval("safe::interpDelete $c; safe::setSyncMode 1; set c [safe::interpCreate -accessPath {/a /b}]");
    try std.testing.expectEqualStrings("{$p(:0:)} {$p(:1:)} 8", try it.str(try it.eval("list {*}[$c eval set auto_path] [llength [safe::interpConfigure $c]]")));
}

test "tcl::unsupported::representation gives the kind of a value with no address (#2437)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const probe =
        \\set r {}
        \\foreach v [list abc [expr {6*7}] [list a b] [string repeat x 20] [binary format a2 ab]] {
        \\    lappend r [lindex [tcl::unsupported::representation $v] 3]
        \\}
        \\lappend r [tcl::unsupported::representation [string repeat é 9]]
        \\lappend r [catch {tcl::unsupported::representation} m] $m
    ;
    try std.testing.expectEqualStrings(
        "pure int list pure bytearray {value is a pure string with a refcount of 1, object pointer at 0x0, string representation \"\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}...\"} 1 {wrong # args: should be \"tcl::unsupported::representation value\"}",
        try it.str(try it.eval(probe)),
    );
    it.tcl = .v9_1;
    try std.testing.expectEqualStrings("value is a double with a refcount of 1, object pointer at 0x0, internal representation 3, no string representation", try it.str(try it.eval("tcl::unsupported::representation [expr {1.5*2}]")));
    it.tcl = .v8_6;
    try std.testing.expectEqualStrings("value is a double with a refcount of 1, object pointer at 0x0, internal representation 0x4008000000000000:(nil), no string representation", try it.str(try it.eval("tcl::unsupported::representation [expr {1.5*2}]")));
}

test "expr joins its words as Tcl does, and lookups, case, throw, upvar, and rename fail as in Tcl" {
    const script =
        \\set c expr
        \\set r {}
        \\catch {expr {} end-1 {}} m; lappend r [lindex [split $m \n] 1]
        \\catch {$c {} end-1 {}} m; lappend r [lindex [split $m \n] 1]
        \\foreach s {{lsort {} 78} {lsearch {} {1 2} 1} {subst {} x}} {
        \\    catch $s m; lappend r [string range $m 0 19]
        \\}
        \\catch {case a b {set x 1} c} m; lappend r $m
        \\catch {case b b {set x 1} c} m; lappend r $m
        \\catch {throw {} x} m o; lappend r [dict get $o -errorcode]
        \\catch {upvar 99 a b} m; lappend r $m
        \\catch {rename ::no_such x} m; lappend r $m
        \\join $r |
    ;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try std.testing.expectEqualStrings(
        \\in expression " end-1 ";|in expression "end-1";|ambiguous option "":|ambiguous option "":|ambiguous option "":|extra case pattern with no body|1|TCL OPERATION THROW BADEXCEPTION|bad level "99"|can't rename "::no_such": command doesn't exist
    , try it.str(try it.eval(script)));
}

test "unicode tonfc names a bad option word as Tcl 9.1 does" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try std.testing.expectEqualStrings(
        \\bad option "a": must be -profile|TCL LOOKUP INDEX option a|bad option "": must be -profile
    , try it.str(try it.eval(
        \\catch {unicode tonfc a b c} m o
        \\set r [list $m [dict get $o -errorcode]]
        \\catch {unicode tonfc {} b c} m
        \\join [lappend r $m] |
    )));
}

test "an expr excerpt counts a NUL as two bytes, and proc arguments fail with the code of Tcl" {
    const script =
        \\set r {}
        \\catch {expr "1.5 9 3 9 a\0b\0c\0d\0e\0f\0g"} m
        \\lappend r [string map [list \0 0] [lindex [split $m \n] 1]]
        \\foreach a {{{}} {{a b c}} {a(1)} {::x}} {
        \\    catch {proc p $a {}} m o; lappend r [dict get $o -errorcode]
        \\}
        \\join $r |
    ;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try std.testing.expectEqualStrings(
        \\in expression "1.5 _@_9 3 9 a0b0c0d0e0f..."|TCL OPERATION PROC FORMALARGUMENTFORMAT|TCL OPERATION PROC FORMALARGUMENTFORMAT|TCL OPERATION PROC FORMALARGUMENTFORMAT|TCL OPERATION PROC FORMALARGUMENTFORMAT
    , try it.str(try it.eval(script)));
}

test "a literal word with {*} keeps its items for the next run of its command (ztcl#2222)" {
    const script =
        \\proc p {x} {list {*}{a {b c} d} $x {*}{}}
        \\set r {}
        \\foreach x {1 2 3} {lappend r [p $x]}
        \\lappend r [llength [p 4]]
        \\join $r |
    ;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try std.testing.expectEqualStrings("a {b c} d 1|a {b c} d 2|a {b c} d 3|4", try it.str(try it.eval(script)));
}

test "a case pattern word of less than two items is one pattern as it is" {
    const script =
        \\set r {}
        \\foreach {s p} {{} {} x {} {} {{}} {} {a {}} {x} {{x}} {{x}} {{x}}} {
        \\    lappend r [case $s $p {list y} default {list n}]
        \\}
        \\join $r ""
    ;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try std.testing.expectEqualStrings("ynnyny", try it.str(try it.eval(script)));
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

test "a method links its declared variables to the cells of its object (ztcl#2469)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // A recursive method, an upvar from a callee, an unset from outside
    // while a method runs, `info vars`, and a set after the unset.
    try std.testing.expectEqualStrings("6 {n x} 5 0 1 3 9", try evalStr(&it,
        \\oo::class create C {
        \\    variable x n
        \\    constructor {} { set x 0; set n 0 }
        \\    method sum {k} { if {$k == 0} { return $x }; incr x $k; my sum [expr {$k - 1}] }
        \\    method names {} { set x; lsort [info vars] }
        \\    method up {} { bump x; set x }
        \\    method gone {} { unset [self namespace]::x; info exists x }
        \\    method back {} { set x 3 }
        \\}
        \\proc bump {name} { upvar 1 $name v; incr v -1 }
        \\set c [C new]
        \\set r [list [$c sum 3] [$c names] [$c up] [$c gone]]
        \\lappend r [catch {set [info object namespace $c]::x}] [$c back]
        \\lappend r [set [info object namespace $c]::x 9]
        \\set r
    ));
    // The end of each object takes the counts of its cells away.
    const live = struct {
        fn count(x: *tcl.Interp) usize {
            var n: usize = 0;
            var e = x.var_links.iterator();
            while (e.next()) |kv| n += @intFromBool(kv.value_ptr.* != 0);
            return n;
        }
    }.count;
    const before = live(&it);
    _ = try it.eval(
        \\for {set i 0} {$i < 200} {incr i} { set o [C new]; $o sum 2; $o destroy }
    );
    try std.testing.expectEqual(before, live(&it));
}

test "an object keeps its own definitions apart, and a plain object keeps no bytes for them (ztcl#2469)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try std.testing.expectEqualStrings("{mix c} own 5 {f own w} ::M f w {mix c} own {f own w}", try evalStr(&it,
        \\oo::class create C { variable v; constructor {} { set v 1 }; method m {} { return c } }
        \\oo::class create M { method m {} { return [list mix [next]] } }
        \\set o [C new]
        \\oo::objdefine $o { method own {} { return own }; mixin M; variable w; filter f; method f args { next {*}$args } }
        \\oo::objdefine $o method w {} { set w 5; return $w }
        \\set c [oo::copy $o]
        \\list [$o m] [$o own] [$o w] [lsort [info object methods $o]] [info object mixins $o] [info object filters $o] [info object variables $o] [$c m] [$c own] [lsort [info object methods $c]]
    ));
    // The record of an object is small: its own definitions and its
    // cache of call chains are made only when it has them.
    try std.testing.expect(@sizeOf(@import("oo.zig").Object) <= 144);
}

test "a call links the plain declared variables of a method before its body (ztcl#2469)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // The line of an error, a name that the body reads by a dynamic name,
    // and `info vars`, as in tclsh.
    try std.testing.expectEqualStrings("{    (class \"::B\" method \"boom\" line 3)} 2 {{x y} 3}", try evalStr(&it,
        \\oo::class create B {
        \\    variable x y
        \\    constructor {} { set x 1; set y 2 }
        \\    method boom {} {
        \\        set x 3
        \\        error bad
        \\    }
        \\    method dyn {n} { set $n }
        \\    method lv {} { list [lsort [info vars]] $x }
        \\}
        \\set b [B new]
        \\catch {$b boom} m o
        \\list [lsearch -inline -glob [split [dict get $o -errorinfo] \n] {*line*}] [$b dyn y] [$b lv]
    ));
}

test "a namespace keeps its exports, path, and unknown handler in its record (ztcl#2469)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const setup =
        \\namespace eval ::lib { proc hi {} { return hi }; namespace export h* }
        \\namespace eval ::app {
        \\    namespace path ::lib
        \\    namespace unknown {apply {args { return [list miss {*}$args] }}}
        \\}
    ;
    const probe =
        \\list [namespace eval ::lib {namespace export}] [namespace eval ::app {namespace path}] \
        \\    [namespace eval ::app {hi}] [namespace eval ::app {nope 1}] [namespace eval ::app {namespace unknown}] \
        \\    [namespace eval ::other {namespace path}] [namespace unknown]
    ;
    const want = "h* ::lib hi {miss nope 1} {apply {args { return [list miss {*}$args] }}} {} ::unknown";
    _ = try it.eval(setup);
    try std.testing.expectEqualStrings(want, try it.str(try it.eval(probe)));
    // A compaction copies the records.
    try it.compact(&.{}, .{});
    try std.testing.expectEqualStrings(want, try it.str(try it.eval(probe)));
    // The records go with their namespaces; a path drops a namespace
    // that is gone.
    try std.testing.expectEqualStrings("{} {} {} 0", try it.str(try it.eval(
        \\namespace delete ::lib
        \\set r [list [namespace eval ::app {namespace path}]]
        \\namespace delete ::app
        \\lappend r [namespace eval ::app {namespace path}] [namespace eval ::app {namespace unknown}]
        \\namespace eval ::lib {}
        \\lappend r [llength [namespace eval ::lib {namespace export}]]
    )));
}

test "a method reads an object variable that an unset removed and a set made again (ztcl#2460)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const r = try evalStr(&it,
        \\oo::class create V { variable x; method get {} { return $x } }
        \\set w [V new]
        \\set [info object namespace $w]::x 7
        \\set a [$w get]
        \\unset [info object namespace $w]::x
        \\set b [catch {$w get}]
        \\set [info object namespace $w]::x 9
        \\list $a $b [$w get]
    );
    try std.testing.expectEqualStrings("7 1 9", r);
}

test "an unset global variable leaves no entry, unless a link or a declaration names it (ztcl#2460)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("namespace eval ::t {}; set ::t::warm 1; unset ::t::warm");
    const before = it.global.vars.items.len;
    // A new name each time: scalars, arrays, and names in the global
    // namespace, from the top level and from a proc.
    _ = try it.eval(
        \\proc mk {i} { set ::t::p$i 1; unset ::t::p$i }
        \\for {set i 0} {$i < 300} {incr i} {
        \\    set ::t::s$i 1; unset ::t::s$i
        \\    set ::t::a${i}(x) 1; unset ::t::a$i
        \\    set g$i 1; unset g$i
        \\    mk $i
        \\}
    );
    try std.testing.expect(it.global.vars.items.len <= before + 3);
    // The rest of the names stay found after the removals move entries.
    try std.testing.expectEqualStrings("4950 100", try it.str(try it.eval(
        \\for {set i 0} {$i < 100} {incr i} { set ::t::k$i $i }
        \\for {set i 0} {$i < 100} {incr i 2} { unset ::t::k$i }
        \\set s 0
        \\for {set i 1} {$i < 100} {incr i 2} { incr s [set ::t::k$i] }
        \\for {set i 0} {$i < 100} {incr i 2} { set ::t::k$i $i; incr s $i }
        \\list $s [llength [info vars ::t::k*]]
    )));
    // A link keeps the variable: a set through it after the unset makes
    // the same variable again.
    try std.testing.expectEqualStrings("2 2 1 0 1", try it.str(try it.eval(
        \\proc up {} { upvar #0 ::t::u x; set x 1; unset ::t::u; set x 2; set ::t::u }
        \\proc gl {} { global gv; set gv 2 }
        \\set gv 1; unset gv; set r [list [up] [gl]]
        \\namespace eval ::t { variable d }
        \\set ::t::d 1; unset ::t::d
        \\namespace eval ::t { variable d 1 }
        \\lappend r $::t::d
        \\proc ex {} { upvar #0 ::t::e y; unset ::t::e; info exists y }
        \\set ::t::e 1; lappend r [ex]
        \\coroutine co apply {{} { upvar #0 ::t::c v; yield; set v 1 }}
        \\set ::t::c 0; unset ::t::c; co; lappend r $::t::c
    )));
}

test "the unknown handler of a missing alias target loads the global command (#2383)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const C = tcl.interp.Capability;
    try it.allow(@backingInt(C.interp) | @backingInt(C.package));
    const script =
        \\set ::auto_index(missing) {proc ::missing {} {lappend ::info global}}
        \\set ::auto_index(::ns::missing) {proc ::ns::missing {} {lappend ::info ns}}
        \\set c [interp create]
        \\$c alias bar missing
        \\set ::info {}
        \\namespace eval ns { $::c eval bar }
        \\interp delete $c
        \\set ::info
    ;
    try std.testing.expectEqualStrings("global", try it.str(try it.eval(script)));
}

test "a delete trace finds its command by name unless its namespace runs (#2383)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // trace-34.4 and 34.5 of Tcl.
    const got = try it.str(try it.eval(
        \\proc callback {old - -} { lappend ::x [namespace which -command $old] }
        \\namespace eval ::foo {proc bar {} {}}
        \\trace add command ::foo::bar delete callback
        \\namespace delete ::foo
        \\namespace eval ::foo {proc bar {} {}}
        \\trace add command ::foo::bar delete callback
        \\namespace eval ::foo namespace delete ::foo
        \\set ::x
    ));
    try std.testing.expectEqualStrings("::foo::bar {}", got);
}

test "a subcommand found by its full name or its prefix gives the same result" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const both = [_]Case{
        .{ "array set a {x 1}; list [array ex a] [array exists nope]", "1 0" },
        .{ "list [namespace current] [namespace cu] [namespace eval ::p {namespace current}]", ":: :: ::p" },
        .{ "list [string is integer 12] [string is int x] [string is in 1]", "1 0 1" },
        .{ "catch {namespace c} m; set m", "unknown or ambiguous subcommand \"c\": must be children, code, current, delete, ensemble, eval, exists, export, forget, import, inscope, origin, parent, path, qualifiers, tail, unknown, upvar, or which" },
    };
    for ([_]bool{ false, true }) |nine| {
        try it.setTclVersion(if (nine) .v9_1 else .v8_6);
        for (both) |c| try std.testing.expectEqualStrings(c[1], try evalStr(&it, c[0]));
    }
    // A name that exists only in Tcl 9.1 is an error in 8.6 mode.
    try it.setTclVersion(.v8_6);
    try std.testing.expectEqualStrings("bad class \"dict\": must be alnum, alpha, ascii, control, boolean, digit, double, entier, false, graph, integer, list, lower, print, punct, space, true, upper, wideinteger, wordchar, or xdigit", try evalStr(&it, "catch {string is dict {a b}} m; set m"));
    try std.testing.expectEqualStrings("unknown or ambiguous subcommand \"default\": must be anymore, donesearch, exists, get, names, nextelement, set, size, startsearch, statistics, or unset", try evalStr(&it, "catch {array default get a} m; set m"));
    try it.setTclVersion(.v9_1);
    try std.testing.expectEqualStrings("1", try evalStr(&it, "string is dict {a b}"));
}

test "an unset of a traced array kills the links to its elements (#2383)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // trace-16.6 of Tcl.
    const got = try it.str(try it.eval(
        \\proc tr {args} { upvar 1 y x y(0) e; lappend ::info [catch {unset x} m] $m [catch {set e xyzzy} m] $m }
        \\set y(0) 1234; set info {}
        \\trace add variable y(0) read tr
        \\lappend info [catch {set y(0)} m] $m
    ));
    try std.testing.expectEqualStrings("0 {} 1 {can't set \"e\": upvar refers to element in deleted array} 1 {can't read \"y(0)\": no such variable}", got);
}

test "a regexp search with one start gives the same match as before (ztcl#2489)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cases = [_][2][]const u8{
        .{ "regexp -indices {a[bc]*d} xxabcbdyy r; set r", "2 6" },
        .{ "regexp -nocase {HELLO\\s+world} {say hello   World!}", "1" },
        .{ "regexp {^ab|cd$} xxcd", "1" },
        .{ "regexp {^ab|cd$} xcdx", "0" },
        .{ "regexp -indices {(a|ab)(c|bcd)} abcd r; set r", "0 3" },
        .{ "regexp -all {[0-9]+} a12b345c6", "3" },
        .{ "regexp {(x+)\\1} axxxxb", "1" },
        .{ "regexp -inline {\\mfoo\\M} {a foo b}", "foo" },
        .{ "regexp -start 3 -indices {a+} aaxaa r; set r", "3 4" },
        .{ "regexp {a{2,3}b} xaaaab", "1" },
    };
    for (cases) |c| try std.testing.expectEqualStrings(c[1], try evalStr(&it, c[0]));
}

test "an alias over a command keeps its imports, and a rename to its own name fails (ztcl#2469)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    const got = try it.eval(
        \\namespace eval b { namespace export *; proc f {} { return old } }
        \\namespace eval a { namespace import ::b::f }
        \\interp alias {} b::f {} list new
        \\set r [list [a::f] [catch {rename a::f a::f} e] $e [catch {rename nosuch nosuch} e] $e]
    );
    try std.testing.expectEqualStrings("new 1 {can't rename to \"a::f\": command already exists} 1 {can't rename \"nosuch\": command doesn't exist}", try it.str(got));
}

test "a new command changes the epoch only when a cached lookup can change (ztcl#2469)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval(
        \\oo::class create P { method m {} { return [f] } }
        \\proc f {} { return g }
        \\namespace eval a {}
    );
    // A new object, a new global proc, and a new coroutine of a global
    // name keep the epoch.
    var e = it.epoch;
    _ = try it.eval("set o [P new]");
    try std.testing.expectEqual(e, it.epoch);
    _ = try it.eval("proc h {} {}");
    try std.testing.expectEqual(e, it.epoch);
    _ = try it.eval("coroutine co apply {{} {yield 1; return 2}}");
    try std.testing.expectEqual(e, it.epoch);
    // A proc in a namespace, a replaced proc, and a key with an odd
    // "Obj" change it.
    _ = try it.eval("proc a::f {} {}");
    try std.testing.expect(e != it.epoch);
    e = it.epoch;
    _ = try it.eval("proc h {} {return 1}");
    try std.testing.expect(e != it.epoch);
    e = it.epoch;
    _ = try it.eval("proc a::Obj1 {} {}");
    try std.testing.expect(e != it.epoch);
    e = it.epoch;
    _ = try it.eval("set o2 [P new]");
    try std.testing.expect(e != it.epoch);
    // A cached site sees each change: `f` of the method gives the proc
    // of the namespace of the object after it is made.
    const got = try it.eval(
        \\set r [$o m]
        \\proc [info object namespace $o]::f {} { return own }
        \\lappend r [$o m] [$o2 m]
    );
    try std.testing.expectEqualStrings("g own g", try it.str(got));
}

test "a site of a method keeps its command across the namespaces of objects (ztcl#2469)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const got = try it.eval(
        \\proc f {} { return g }
        \\proc ::h {} { return gh }
        \\oo::class create P { method m {} { list [f] [::h] [my n] }; method n {} { return n } }
        \\set a [P new]; set b [P new]; set c [P new]
        \\set r [list [$a m] [$b m]]
        \\proc [info object namespace $b]::f {} { return own }
        \\lappend r [$a m] [$b m] [$c m]
        \\rename [info object namespace $b]::f {}
        \\namespace eval ::q { proc f {} { return q } }
        \\namespace eval [info object namespace $c] { namespace path ::q }
        \\lappend r [$a m] [$b m] [$c m]
        \\namespace eval ::oo::Obj999 { namespace path ::q }
        \\lappend r [namespace eval ::oo::Obj999 f]
    );
    try std.testing.expectEqualStrings("{g gh n} {g gh n} {g gh n} {own gh n} {g gh n} {g gh n} {g gh n} {q gh n} q", try it.str(got));
}

test "the plain instances of a class share its call chains (ztcl#2469)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const got = try it.eval(
        \\oo::class create A { method m {} { return A } }
        \\oo::class create B { superclass A; method m {} { return B[next] } }
        \\set x [B new]; set y [B new]
        \\set r [list [$x m] [$y m]]
        \\oo::objdefine $x method m {} { return X[next] }
        \\lappend r [$x m] [$y m] [[B new] m]
        \\oo::class create M { method m {} { return M[next] } }
        \\oo::objdefine $y mixin M
        \\lappend r [$x m] [$y m] [[B new] m]
        \\oo::define A method m {} { return A2 }
        \\lappend r [$x m] [$y m] [[B new] m]
        \\oo::define B filter f
        \\oo::define B method f {} { return F[next] }
        \\lappend r [$x m] [$y m] [[B new] m]
        \\$x destroy
        \\B destroy
        \\lappend r [info object isa object $y] [catch {$y m} e]
        \\set r
    );
    try std.testing.expectEqualStrings("BA BA XBA BA BA XBA MBA BA XBA2 MBA2 BA2 FXBA2 FMBA2 FBA2 0 1", try it.str(got));
}

test "a declared variable that the body does not name links at the first lookup by name (ztcl#2469)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const got = try it.eval(
        \\proc peek {n} { upvar 1 $n v; return $v }
        \\proc poke {n x} { upvar 1 $n v; set v $x }
        \\proc up {s} { uplevel 1 $s }
        \\oo::class create P {
        \\    variable a b c d
        \\    constructor {} { set a 1; set b 2; set c 3; set d 4 }
        \\    method geta {} { return $a }
        \\    method viaUpvar {} { peek b }
        \\    method viaPoke {} { poke c 30; return [my getc] }
        \\    method getc {} { return $c }
        \\    method viaUplevel {} { up {set d} }
        \\    method dyn {} { set n [string cat "" b]; set $n }
        \\    method vars {} { lsort [info vars] }
        \\    method locals {} { lsort [info locals] }
        \\    method exists {} { set n d; info exists $n }
        \\    method tr {} { set n c; set ::log {}; trace add variable $n write {apply {args {lappend ::log w}}}; my getc; poke c 5; set ::log }
        \\    method gl {} { global g; set g 7; set n b; return [set $n] }
        \\}
        \\set p [P new]
        \\set r {}
        \\foreach m {geta viaUpvar viaPoke viaUplevel dyn vars locals exists tr gl} { lappend r [$p $m] }
        \\lappend r [$p getc]
    );
    try std.testing.expectEqualStrings("1 2 30 4 2 {a b c d} {} 1 w 2 5", try it.str(got));
}

test "the recent dynamic names keep their commands only for the epoch (ztcl#2469)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const got = try it.eval(
        \\oo::class create P { variable v; constructor {x} { set v $x }; method v {} { return $v } }
        \\set objs {}
        \\for {set i 0} {$i < 5} {incr i} { lappend objs [P new $i] }
        \\proc sum {objs} { set t {}; foreach o $objs { lappend t [catch {$o v} r] }; return $t }
        \\set r [sum $objs]
        \\lappend r [sum $objs]
        \\[lindex $objs 2] destroy
        \\rename [lindex $objs 3] ::q
        \\proc [lindex $objs 4] {} { return proc }
        \\lappend r [sum $objs]
    );
    try std.testing.expectEqualStrings("0 0 0 0 0 {0 0 0 0 0} {0 0 1 1 1}", try it.str(got));
}

test "append: a write trace runs once for each value (ztcl#2490)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cases = [_][2][]const u8{
        .{ "set ::log {}; set l {}; trace add variable l write {apply {args {lappend ::log $::l}}}; append l a b c; set ::log", "a ab abc" },
        .{ "proc p {} {set ::log {}; set l x; trace add variable l write {apply {args {upvar 1 l v; lappend ::log $v}}}; append l 1 2; set ::log}; p", "x1 x12" },
        .{ "set ::log {}; array set a {}; trace add variable a write {apply {args {lappend ::log $::a(k)}}}; append a(k) p q; set ::log", "p pq" },
        .{ "set m {}; append m a b c", "abc" },
    };
    for (cases) |c| try std.testing.expectEqualStrings(c[1], try it.str(try it.eval(c[0])));
}

test "commands: a loop that makes and removes commands keeps free slots in the table" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval(
        \\for {set i 0} {$i < 5000} {incr i} { proc zq$i {} {}; rename zq$i {} }
    );
    // A lookup of a missing name stops at the first free slot.
    const t = &it.commands.map;
    const md: [*]const u8 = @ptrCast(t.metadata.?);
    var free: usize = 0;
    for (0..t.capacity()) |j| {
        if (md[j] == 0) free += 1;
    }
    try std.testing.expect(free >= (t.capacity() - t.count()) / 2);
    try std.testing.expectEqualStrings("", try it.str(try it.eval("info commands zq*")));
}

test "info frame: a method of oo::define has the line of its body, as a proc (ztcl#2383)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    const script =
        \\oo::class create C
        \\oo::define C {
        \\    method a {} {dict get [info frame 0] line}
        \\    method b {} {
        \\        dict get [info frame 0] line
        \\    }
        \\}
        \\oo::define C method c {} {dict get [info frame 0] line}
        \\set o [C new]
        \\list [$o a] [$o b] [$o c]
    ;
    try std.testing.expectEqualStrings("3 5 8", try it.str(try it.evalFile(script)));
}

test "info frame: interp eval of a literal word gives the child the place of the word (#2383)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    const script =
        \\interp create sub
        \\set r [list [interp eval sub {
        \\    dict get [info frame 0] line}]]
        \\interp debug sub -frame 1
        \\lappend r [interp eval sub {uplevel #0 {
        \\    dict get [info frame 0] line}}]
        \\interp delete sub
        \\set r
    ;
    try std.testing.expectEqualStrings("3 6", try it.str(try it.evalFile(script)));
}

test "info frame: the backslash-newlines of a literal of interp eval count in the child (#2383)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    const script =
        \\interp create sub
        \\proc t {} {
        \\    interp eval sub {
        \\        set a \
        \\            [dict get [info frame 0] line]
        \\    }
        \\}
        \\set r [list [t] [interp eval sub {
        \\    set b \
        \\        [dict get [info frame 0] line]}]]
        \\interp delete sub
        \\set r
    ;
    try std.testing.expectEqualStrings("5 10", try it.str(try it.evalFile(script)));
}

test "cd with no folder goes to $env(HOME) in a root folder (#2383)" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.file) | @backingInt(cap.env));
    try tcl.fsroot.setRoot(&it, ".");
    try std.testing.expectEqualStrings("/src", try it.str(try it.eval("set env(HOME) /src; cd; pwd")));
}

test "raw text: each byte that starts no whole sequence is one character (ztcl#2383)" {
    const cmds = @import("cmds.zig");
    // Raw text comes from C: the commands test runs from then on.
    @import("stringcmd.zig").noteForeignText();
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // Short text, and long text with the count cache and the hints.
    try std.testing.expectEqual(@as(usize, 2), cmds.charCountOf(&it, "\xa0G"));
    try std.testing.expectEqual(@as(usize, 1), cmds.byteOf("\xa0G", 2, 1));
    try std.testing.expectEqual(@as(usize, 1), cmds.charAt(&it, "\xa0G", 2, 1));
    const s = try it.alloc().alloc(u8, 600);
    for (s, 0..) |*c, i| c.* = if (i % 3 == 0) 0xA0 else 'x';
    try std.testing.expectEqual(@as(usize, 600), cmds.charCountOf(&it, s));
    try std.testing.expectEqual(@as(usize, 600), cmds.charCountOf(&it, s));
    for ([_]usize{ 5, 500, 7, 599 }) |k| {
        try std.testing.expectEqual(k, cmds.byteAt(&it, s, 600, k));
        try std.testing.expectEqual(k, cmds.charAt(&it, s, 600, k));
    }
    // A whole sequence is one character in raw text too.
    try std.testing.expectEqual(@as(usize, 3), cmds.charCountOf(&it, "\xe2\x82\xac\x80!"));
}

test "open with NONBLOCK of a named pipe with no writer returns at once (#2535)" {
    const builtin = @import("builtin");
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    if (!tcl.fsroot.supported) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    const dir = try tmpFolder(&name, "nbfifo");
    defer removeFolder(dir);
    var pbuf: [96:0]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&pbuf, "{s}/nb", .{dir}, 0);
    const linux = tcl.sys.os;
    if (linux.errno(linux.mknodat(linux.AT.FDCWD, path, linux.S.IFIFO | 0o600, 0)) != .SUCCESS) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    try tcl.fsroot.setHost(&it);
    const script = try std.fmt.allocPrint(it.alloc(),
        \\set f [open {{{s}}} {{RDONLY NONBLOCK}}]
        \\set t [file type {{{s}}}]
        \\close $f
        \\set t
    , .{ path, path });
    try std.testing.expectEqualStrings("fifo", try it.str(try it.eval(script)));
}

test "ztcl code def finds a definition and skips a file that only uses the name" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    const dir = try tmpFolder(&name, "codedef");
    defer removeFolder(dir);
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file) | @backingInt(cap.package));
    try tcl.fsroot.setHost(&it);
    const script = try std.fmt.allocPrint(it.alloc(),
        \\set d {{{s}}}
        \\set f [open $d/a.zig w]; puts $f "const x = 1;\npub fn widget(a: u8) u8 {{\n    return a;\n}}"; close $f
        \\set f [open $d/b.zig w]; puts $f "const y = widget(2);\nconst z = widget;"; close $f
        \\package require ztcl::code
        \\ztcl::code::def widget $d
    , .{dir});
    const got = try it.str(try it.eval(script));
    try std.testing.expect(std.mem.indexOf(u8, got, "a.zig:2-4 pub fn widget(a: u8) u8") != null);
    try std.testing.expect(std.mem.indexOf(u8, got, "b.zig") == null);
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
