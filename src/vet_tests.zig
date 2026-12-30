//! Tests of `ztcl vet` (`vet.zig`).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const vet = @import("vet.zig");

/// The findings of the files as lines `FILE:LINE CHECK`.
fn check(a: std.mem.Allocator, files: []const []const u8) ![]const u8 {
    var v: vet.Vet = .{ .a = a };
    for (files, 0..) |src, k| try v.add(try std.fmt.allocPrint(a, "f{d}.tcl", .{k}), src);
    try v.run();
    return lines(a, &v);
}

fn lines(a: std.mem.Allocator, v: *vet.Vet) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (v.findings.items) |f| try out.print(a, "{s}:{d} {t}\n", .{ f.file, f.line, f.check });
    return out.items;
}

fn expectAt(want: []const u8, paths: []const []const u8, files: []const []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var v: vet.Vet = .{ .a = a };
    for (paths, files) |p, src| try v.add(p, src);
    try v.run();
    try std.testing.expectEqualStrings(want, try lines(a, &v));
}

fn expect(want: []const u8, files: []const []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqualStrings(want, try check(arena.allocator(), files));
}

test "vet: each check finds its mistake" {
    try expect("f0.tcl:1 command\n", &.{"putz hello"});
    try expect("f0.tcl:2 command\n", &.{"proc f {x} {\n  if {$x} {retrun 1}\n}"});
    try expect("f0.tcl:1 command\n", &.{"set x \"a [nosuch] b\""});
    try expect("f0.tcl:2 args\nf0.tcl:3 args\n", &.{"proc f {a {b 1}} {list $a $b}\nf\nf 1 2 3\nf 1\nf 1 2"});
    try expect("f0.tcl:1 args\nf0.tcl:2 args\n", &.{"lindex\nstring length a b\nstring length a"});
    try expect("f0.tcl:2 args\n", &.{"lseq 5; lseq 1 10; lseq 1 to 10 by 2; dict for {a b} {} {}; catch {} m o\ncatch {} m o p"});
    try expect("f0.tcl:1 expr\nf0.tcl:2 expr\n", &.{"proc f a {expr $a + 1}\nif \"$tcl_version > 8\" {puts a}"});
    try expect("f0.tcl:1 unset\n", &.{"proc f {name} {puts $nam$name}"});
    try expect("f0.tcl:1 unused\n", &.{"proc f {} {set x 1; return 2}"});
    try expect("f0.tcl:1 return\n", &.{"proc f {} {catch {return 1}; puts a}"});
}

test "vet: code that is right has no finding" {
    // An expression in a variable, or built on purpose.
    try expect("", &.{"proc f {e op a b} {list [expr $e] [expr \"\\$a $op \\$b\"]}"});
    // A name of a caller, of a namespace, and one from upvar.
    try expect("", &.{"proc inc {} {upvar 1 total t; incr t}\nproc f {} {set total 1; inc}"});
    try expect("", &.{"proc f {n} {upvar 1 $n v; puts $v}\nproc g {} {variable x; puts $x; global y; puts $y}"});
    try expect("", &.{"proc f {l} {foreach {a b} $l {puts $a$b}; lassign $l c d; puts $c$d; regexp {x(.)} $l -> m; puts $m}"});
    try expect("", &.{"proc f {d} {dict with d {}; puts $key}"});
    try expect("", &.{"proc f {} {set a(1) 2; puts $a(1); if {[info exists z]} {puts $z}}"});
    // Data in braces is no code.
    try expect("", &.{"set data {putz $x [nosuch]}\nproc f {} {regexp {a$b} x}"});
    // `expr` reads a braced word as a text.
    try expect("", &.{"proc f s {expr {$s eq {$x}}}"});
    // The result of a set can be the result of the proc.
    try expect("", &.{"proc f {} {set x 1}\nproc g {} {puts [set x 1]}"});
    // A `[catch]` whose code somebody reads.
    try expect("", &.{"proc f {} {if {[catch {return 1}]} {puts a}}"});
    try expect("", &.{"set args {1 2}\nproc f {a b} {list $a $b}\nf {*}$args"});
    try expect("", &.{"set s [string map {\"]\" x} $argv0]\n# putz [\nputs $s"});
}

test "vet: the names that a file can define" {
    try expect("", &.{ "proc ::app::go {} {}\ninterp alias {} short {} ::app::go\nrename short brief\nbrief", "app::go" });
    try expect("", &.{"oo::class create Dog {\n  variable name\n  constructor n {set name $n}\n  method bark {} {puts $name; my bark; next}\n}\nDog create rex\nrex bark"});
    try expect("", &.{"foreach n {a b} {proc make_$n {} {}}\nmake_a"});
    try expect("", &.{"namespace eval tool {proc x {} {}; namespace export x; namespace ensemble create}\ntool x"});
    // A package that nobody knows, and a file that is not in the list.
    try expect("", &.{"package require Foo\nfoocommand"});
    try expect("", &.{"source other.tcl\nfoocommand"});
    try expect("f0.tcl:2 command\n", &.{ "source f1.tcl\nfoocommand", "proc other {} {}" });
    // A test can have a stand-in for a command of the program.
    try expectAt("", &.{ "app/a.tcl", "test/b.tcl" }, &.{ "boat::go 1 2", "proc boat::go {verb} {}\nboat::go 1" });
    try expectAt("app/a.tcl:1 args\n", &.{ "app/a.tcl", "lib/b.tcl" }, &.{ "boat::go 1 2", "proc boat::go {verb} {}" });
    // Two programs in one run can have a proc of the same name.
    try expect("", &.{ "proc say {a} {list $a}\nsay 1", "proc say {a b} {list $a $b}\nsay 1 2" });
}

test "vet: the check that is off counts what it leaves out, and whole keeps it on" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_]bool{ false, true }) |whole| {
        var v: vet.Vet = .{ .a = a, .whole = whole };
        try v.add("a.tcl", "source $x\nputz a\nputz b\nretrun");
        try v.run();
        try std.testing.expectEqual(@as(usize, if (whole) 3 else 0), v.findings.items.len);
        try std.testing.expectEqual(@as(usize, if (whole) 0 else 3), v.unchecked);
        try std.testing.expectEqual(@as(usize, if (whole) 0 else 2), v.unchecked_names.items.len);
    }
}

test "vet: the finds of the review" {
    // The proc unknown gives a meaning to each name.
    try expectAt("", &.{"a.tcl"}, &.{"proc unknown {args} {puts $args}\nnosuch 1"});
    try expectAt("a.tcl:2 command\n", &.{"a.tcl"}, &.{"proc x::unknown {args} {puts $args}\nnosuch 1"});
    // A helper sets v1 of its caller.
    try expectAt("", &.{"a.tcl"}, &.{"proc h {n} {upvar 1 v$n q; set q 4}\nproc go {} {h 1; puts $v1}"});
    try expectAt("a.tcl:2 unset\n", &.{"a.tcl"}, &.{"proc h {n} {upvar 1 v$n q; set q 4}\nproc go {} {h 1; puts $w1}"});
    // The data after a Ctrl-Z is no code.
    try expectAt("", &.{"a.tcl"}, &.{"puts 1\n\x1anosuch {"});
}

test "vet: a dictionary defines no command, and dict map uses the result of its body" {
    const code = "putz hi\nstring length x y";
    const both = "code.tcl:1 command\ncode.tcl:2 args\n";
    const names = &.{ "data.tcl", "code.tcl" };
    try expectAt(both, names, &.{ "set o [dict create string 1]", code });
    try expectAt(both, names, &.{ "chan create string h", code });
    try expectAt(both, names, &.{ "proc image {args} {}; image create string", code });
    // A class still makes a command, and so does the name of an image.
    try expectAt("code.tcl:2 args\n", names, &.{ "oo::class create putz {}", code });
    try expectAt("code.tcl:2 args\n", names, &.{ "proc image {args} {}; image create photo putz", code });
    try expect("", &.{"proc f {} {dict map {k v} {a 21} {set t $v}}"});
    try expect("f0.tcl:1 unused\n", &.{"proc f {} {dict for {k v} {a 21} {set t $v}}"});
}

test "vet: broken and deep text gives no crash" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{ "", "\\", "{", "}", "[", "]", "\"", "$", "${", "$a(", "{*}", "{*}{", "a\\\n", "#\\", "set", "proc", "proc a", "proc a {", "if", "if 1", "switch", "switch x", "switch -- x {a", "[[[[", "expr {\"", "expr {{", "try {} on", "\\\r\n", "namespace eval", "oo::class create A {method}", "$::", "a;;b" }) |s| _ = try check(a, &.{s});
    const deep = try a.alloc(u8, 4000);
    @memset(deep, '[');
    _ = try check(a, &.{deep});
    @memset(deep, '{');
    _ = try check(a, &.{deep});
    // Each prefix of a program.
    const src = "proc f {a {b 1}} {\n  if {$a > [string length \"x$b\"]} {return $a(1)} else {switch -- $a {x {y}}}\n}\nf 1 \\\n 2; # end";
    for (0..src.len) |n| _ = try check(a, &.{src[0..n]});
}
