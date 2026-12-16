//! Tests of the follow-ups of #73 and #2222: a foreground `fcopy` from a
//! nonblocking input, a `source` of the main script from a proc, and a
//! child interp made under a compute limit that runs out, and a read of
//! a `zlib push` on a nonblocking channel with no data yet, and the
//! names of `zipfs mkzip` of the folder `.`.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const cap = tcl.interp.Capability;
const t = std.testing;
const ev = @import("testkit.zig").eval;

test "a foreground fcopy from a nonblocking input copies all and keeps its mode (#73)" {
    if (!tcl.sys.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(cap.channels));
    try t.expectEqualStrings("7 0 {abc\ndef}", try ev(&it,
        \\lassign [chan pipe] r w
        \\lassign [chan pipe] r2 w2
        \\fconfigure $r -blocking 0
        \\puts -nonewline $w "abc\ndef"
        \\close $w
        \\set n [fcopy $r $w2]
        \\close $w2
        \\set got [read $r2]
        \\set mode [fconfigure $r -blocking]
        \\close $r; close $r2
        \\list $n $mode $got
    ));
}

test "a source of the main script from a proc passes break on (#2222)" {
    if (!tcl.sys.supported) return error.SkipZigTest;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(t.io, .{ .sub_path = "main.tcl", .data = "break\n" });
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    const root = try tmp.dir.realPathFileAlloc(t.io, ".", t.allocator);
    defer t.allocator.free(root);
    try tcl.fsroot.setRoot(&it, root);
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    try t.expectEqualStrings("0 1", try ev(&it,
        \\set ::tcl::tclshSource /main.tcl
        \\proc p {} {set n 0; foreach i {1 2 3} {incr n; source /main.tcl}; return $n}
        \\list [catch {p} m] $m
    ));
    try t.expectEqualStrings("1 {invoked \"break\" outside of a loop}", try ev(&it, "list [catch {source /main.tcl} m] $m"));
}

test "a child made as the compute limit runs out frees its memory (#2222)" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(cap.interp));
    var n: u64 = 1;
    while (n < 4000) : (n *= 2) {
        it.compute_limit = n;
        // An error is expected here: eval with no print, so that the run
        // of the tests writes nothing to stderr.
        _ = it.eval("interp create") catch {};
    }
}

test "a nested source of the main file passes a break on (#2222)" {
    if (!tcl.sys.supported) return error.SkipZigTest;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(t.io, .{ .sub_path = "main.tcl", .data = "break\n" });
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    const root = try tmp.dir.realPathFileAlloc(t.io, ".", t.allocator);
    defer t.allocator.free(root);
    try tcl.fsroot.setRoot(&it, root);
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    try t.expectEqualStrings("1 {invoked \"break\" outside of a loop}", try ev(&it,
        \\set ::tcl::tclshSource /main.tcl
        \\list [catch {source /main.tcl} m] $m
    ));
    // The main source took the name away: the next one passes it on.
    try t.expectEqualStrings("3", try ev(&it, "catch {source /main.tcl}"));
}

test "file owned is 0 for the root folder of the sandbox, a design choice (#2222)" {
    if (!tcl.sys.supported) return error.SkipZigTest;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(t.io, .{ .sub_path = "f.txt", .data = "x" });
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    const root = try tmp.dir.realPathFileAlloc(t.io, ".", t.allocator);
    defer t.allocator.free(root);
    try tcl.fsroot.setRoot(&it, root);
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    // The root is no file of the script: a script owns only what is in it.
    try t.expectEqualStrings("0 1", try ev(&it, "list [file owned /] [file owned /f.txt]"));
}

test "zlib push on a nonblocking channel with no data yet reads nothing and is not at the end (ztcl#2383)" {
    if (!tcl.sys.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(cap.channels));
    try t.expectEqualStrings("{} 0 8000 1", try ev(&it,
        \\lassign [chan pipe] r w
        \\fconfigure $r -translation binary -blocking 0
        \\fconfigure $w -translation binary
        \\zlib push gunzip $r
        \\set first [read $r]
        \\set eof [eof $r]
        \\puts -nonewline $w [zlib gzip [string repeat a 8000]]
        \\close $w
        \\set got {}
        \\while {![eof $r]} {append got [read $r]}
        \\close $r
        \\list $first $eof [string length $got] [expr {$got eq [string repeat a 8000]}]
    ));
}

test "zipfs mkzip of the folder . gives names with no ./ at their start (ztcl#2383)" {
    if (!tcl.sys.supported) return error.SkipZigTest;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(t.io, "enc");
    try tmp.dir.writeFile(t.io, .{ .sub_path = "enc/cp850.enc", .data = "x\n" });
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    const root = try tmp.dir.realPathFileAlloc(t.io, ".", t.allocator);
    defer t.allocator.free(root);
    try tcl.fsroot.setRoot(&it, root);
    try it.setTclVersion(.v9_1);
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    try t.expectEqualStrings("//zipfs:/abc/cp850.enc //zipfs:/def/cp850.enc", try ev(&it,
        \\cd /enc
        \\zipfs mkzip /t.zip .
        \\zipfs mount /t.zip abc
        \\set f [open /t.zip rb]; set d [read $f]; close $f
        \\zipfs mountdata $d def
        \\list {*}[zipfs list -glob //zipfs:/abc/cp*] {*}[zipfs list -glob //zipfs:/def/cp*]
    ));
}
