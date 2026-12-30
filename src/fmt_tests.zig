//! Tests of `ztcl fmt` (`fmt.zig`).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const fmt = @import("fmt.zig");

fn expect(want: []const u8, src: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = try fmt.format(a, src);
    try std.testing.expectEqualStrings(want, got);
    try std.testing.expect(try fmt.same(a, src, got));
    try std.testing.expectEqualStrings(want, try fmt.format(a, got));
}

test "fmt: indent, blanks, and empty lines" {
    try expect("proc f {a b} {\n    set x 1\n\n    return $x\n}\n", "\n\nproc  f {a b}   {\n\n  set x   1  \n\n\n\n\treturn $x\n\n}\n\n");
    try expect("if {$a} {\n    b\n} elseif {$c} {\n    d\n} else {\n    e\n}\n", "if {$a} {\nb\n}  elseif {$c} {\nd\n} else {\n        e }");
    try expect("proc f {} {\n}\n", "proc f {} {\n\n  }");
    try expect("proc f {} {}\n", "proc f {} {}");
    try expect("", "\n \n");
}

test "fmt: a line that goes on" {
    try expect("foo a \\\n    b \\\n    c\n", "foo a \\\n        b\\\n  c \\\n\n");
    try expect("foo \\\n    -x [list \\\n        a \\\n        b \\\n    ] y\n", "foo \\\n  -x [list \\\n a \\\n b \\\n ] y");
    try expect("set x [lmap y $z {\n    g $y\n}]\n", "set x [ lmap y $z {\ng $y\n} ]");
}

test "fmt: a list before a body hangs deeper than the body" {
    const t = "foreach x [list a \\\n        b] {\n    c \\\n        d\n}\n";
    try expect(t, t);
}

test "fmt: comments, and more commands on one line" {
    try expect("# a  b\nset x 1 ;# one\nset yy 2   ;# two\nset a 1; set b 2;\n", "  # a  b  \nset x 1;# one\nset yy 2   ;# two\nset a 1 ;set b 2;");
    // A blank after the backslash keeps the next line a command.
    try expect("# a \\ \nset x 1\n", "# a \\ \nset x 1");
    try expect("while 1 { # go\n    a\n}\n", "while 1 {# go\n a\n}");
    try expect("catch { a }; if {$x} {b; c}\n", "catch {  a  }; if {$x} {b;c}");
}

test "fmt: data keeps each byte" {
    const data = "set t {\n  a   b\n\n\n c }\nputs \"a  \n  b\"\nfoo {\n  bar   1\n}\nif 0 {\n  a   { b\n c }\n}\n";
    try expect(data, data);
    // An error of Tcl stays one.
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    for ([_][]const u8{ "set a {b}c", "set a {", "set a \"b", "set a [b" }) |src|
        try std.testing.expectError(error.Parse, fmt.format(arena.allocator(), src));
    try expect("proc f {} { a  {b}c\n }\n", "proc f {} { a  {b}c\n }");
}

test "fmt: a table of commands stays one" {
    const t = "job a      {x y}\njob longer {z}\njob b      {w}\n";
    try expect(t, t);
    try expect("set a 1\nputs b 2\n", "set a   1\nputs b  2");
}

test "fmt: switch, apply, classes, and tests" {
    try expect("switch -- $x {\n    a -\n    [bcd]* {\n        d\n    }\n    {e  f} {g}\n}\n", "switch -- $x {\na -\n [bcd]*  {\nd\n}\n {e  f} {g}\n}");
    try expect("apply {{a  b} {\n    c\n}} 1 2\n", "apply {{a  b} {\nc\n}} 1 2");
    try expect("oo::class create A {\n    variable x\n    method m {} {\n        b\n    }\n    self method n {} {\n        c\n    }\n}\n", "oo::class create A {\nvariable  x\nmethod m {} {\nb\n}\nself method n {} {\nc\n}\n}");
    try expect("test a-1 {b  c} -body {\n    d\n} -result {e  f}\n", "test a-1 {b  c} -body {\nd\n} -result {e  f}");
}

test "fmt: the lines of an expression move with the command" {
    try expect("proc f {} {\n    if {$a eq \"b  c\"\n        && $d} {\n        e\n    }\n}\n", "proc f {} {\n  if {$a eq \"b  c\"\n      && $d} {\n    e\n  }\n}");
    // The `{*}` hides where the line begins.
    const hidden = "foo {\n  a\n    } -r [expr {\n         $b\n       }] {*}$c\n";
    try expect(hidden, hidden);
    // A line that ends in a value stays, as its blanks are in the value
    // (found by Vera).
    for ([_][]const u8{
        "  puts [expr {\"[string length \"a\n      b\"]\"}]\n",
        "  if {$a(b\n  c) == 7} {puts yes}\n",
        "  if {[f {a\n  b}]} {puts yes}\n",
        "  if {${a\n  b} && 1} {puts yes}\n",
    }) |src| try expect(src[2..], src);
    const text = "if {$a eq \"b\n c\"} {\n    d\n}\n";
    try expect(text, text);
}

test "fmt: ends of lines, a mark, and Ctrl-Z" {
    try expect("a b\r\nif 1 {\r\n    c\r\n}\r\n", "a  b\r\nif 1 {\r\nc\r\n}\r\n");
    try expect("\xef\xbb\xbfa b\n", "\xef\xbb\xbfa  b");
    try expect("a b\n\x1a c  d {", "a  b\n\x1a c  d {");
}

test "fmt: the proof sees each change of a word" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][2][]const u8{
        .{ "a b", "a c" },                    .{ "a b", "ab" },
        .{ "a\nb", "a b" },                   .{ "set x {a  b}", "set x {a b}" },
        .{ "a \"b  c\"", "a \"b c\"" },       .{ "# a\nb", "# a b" },
        .{ "if 1 {a\nb}", "if 1 {a b}" },     .{ "a {b}", "a b" },
        .{ "expr {1 +  2}", "expr {1 + 2}" }, .{ "a [b  {c  d}]", "a [b {c d}]" },
    }) |t| try std.testing.expect(!try fmt.same(a, t[0], t[1]));
    try std.testing.expect(try fmt.same(a, "if 1 {a;b}", "if 1 {\n  a\n  b\n}"));
}

test "fmt: broken and deep text gives no crash" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const deep = try a.alloc(u8, 4000);
    @memset(deep, '[');
    if (fmt.format(a, deep)) |_| {} else |e| try std.testing.expect(e == error.Parse);
    var prng = std.Random.DefaultPrng.init(566);
    const rnd = prng.random();
    const parts = [_][]const u8{ "{", "}", "[", "]", "\"", "\\", "\\\n", "\n", " ", ";", "#", "if", "switch", "$x", "a", "1", "\r", "\t", "proc", "{*}", "}", " {", "\x1a", "\nexpr {", "$x(", ")", "\n  " };
    for (0..20000) |_| {
        var src: std.ArrayList(u8) = .empty;
        for (0..rnd.uintLessThan(usize, 24)) |_| try src.appendSlice(a, parts[rnd.uintLessThan(usize, parts.len)]);
        const got = fmt.format(a, src.items) catch |e| {
            try std.testing.expect(e == error.Parse);
            continue;
        };
        errdefer std.debug.print("source: {f}\ngot: {f}\n", .{ std.zig.fmtString(src.items), std.zig.fmtString(got) });
        try std.testing.expect(try fmt.same(a, src.items, got));
        try std.testing.expectEqualStrings(got, try fmt.format(a, got));
    }
}
