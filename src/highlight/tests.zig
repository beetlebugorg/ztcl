//! The tests of the scanners of `ztcl::highlight`: a small text of each
//! language with its ranges, random bytes in each language, texts that
//! have no end of a string or of a comment, and the time of 1 MB.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const langs = @import("langs.zig");
const scan = @import("scan.zig");

/// Each range of `s` with a class, as `class<text>`.
fn show(a: std.mem.Allocator, l: *const scan.Lang, s: []const u8) ![]u8 {
    const out = try a.alloc(scan.Class, s.len);
    defer a.free(out);
    l.scan(l, s, out);
    var w: std.Io.Writer.Allocating = .init(a);
    errdefer w.deinit();
    var i: usize = 0;
    while (i < s.len) {
        var j = i + 1;
        while (j < s.len and out[j] == out[i]) j += 1;
        if (out[i] != .plain) try w.writer.print("{t}<{s}>\n", .{ out[i], s[i..j] });
        i = j;
    }
    return w.toOwnedSlice();
}

const cases = [_][3][]const u8{
    .{
        "tcl",
        \\# A comment
        \\proc greet {name {n 2}} {
        \\    if {$n > 1 && "x" ne {}} {
        \\        puts "hi $name [string length $name]"; mylib::run 3
        \\    } else {
        \\        set data {a set b}
        \\    }
        \\}
        \\greet "Ann B" 10
        \\regexp {["']} $x
        ,
        \\comment<# A comment>
        \\keyword<proc>
        \\punct<{>
        \\punct<{>
        \\number<2>
        \\punct<}}>
        \\punct<{>
        \\keyword<if>
        \\punct<{>
        \\variable<$n>
        \\number<1>
        \\string<"x">
        \\punct<{}}>
        \\punct<{>
        \\builtin<puts>
        \\string<"hi >
        \\variable<$name>
        \\string< >
        \\punct<[>
        \\string<string length >
        \\variable<$name>
        \\punct<]>
        \\string<">
        \\function<mylib::run>
        \\number<3>
        \\punct<}>
        \\keyword<else>
        \\punct<{>
        \\builtin<set>
        \\punct<{>
        \\punct<}>
        \\punct<}>
        \\punct<}>
        \\function<greet>
        \\string<"Ann B">
        \\number<10>
        \\builtin<regexp>
        \\punct<{[>
        \\punct<]}>
        \\variable<$x>
        \\
        ,
    },
    .{
        "c",
        \\#include <stdio.h>
        \\#define N 0x1F // max
        \\/* two
        \\lines */
        \\static size_t len(const char *s) { return s[0] == '\'' ? N : 1.5e-3; }
        \\char *t = "a\"b" "open
        \\int x;
        ,
        \\keyword<#include>
        \\string<<stdio.h>>
        \\keyword<#define>
        \\number<0x1F>
        \\comment<// max>
        \\comment</* two
        \\lines */>
        \\keyword<static>
        \\type<size_t>
        \\function<len>
        \\punct<(>
        \\keyword<const>
        \\type<char>
        \\operator<*>
        \\punct<)>
        \\punct<{>
        \\keyword<return>
        \\punct<[>
        \\number<0>
        \\punct<]>
        \\operator<==>
        \\string<'\''>
        \\operator<?>
        \\operator<:>
        \\number<1.5e-3>
        \\punct<;>
        \\punct<}>
        \\type<char>
        \\operator<*>
        \\operator<=>
        \\string<"a\"b">
        \\string<"open>
        \\type<int>
        \\punct<;>
        \\
        ,
    },
    .{
        "cpp",
        \\template <typename T> class Box : public Base { T v; };
        \\auto s = R"x(a)" b)x"; int n = 1'000;
        \\std::vector<int> f() { return nullptr; }
        ,
        \\keyword<template>
        \\operator<<>
        \\keyword<typename>
        \\operator<>>
        \\keyword<class>
        \\type<Box>
        \\operator<:>
        \\keyword<public>
        \\type<Base>
        \\punct<{>
        \\punct<;>
        \\punct<};>
        \\keyword<auto>
        \\operator<=>
        \\string<R"x(a)" b)x">
        \\punct<;>
        \\type<int>
        \\operator<=>
        \\number<1'000>
        \\punct<;>
        \\operator<::>
        \\operator<<>
        \\type<int>
        \\operator<>>
        \\function<f>
        \\punct<()>
        \\punct<{>
        \\keyword<return>
        \\builtin<nullptr>
        \\punct<;>
        \\punct<}>
        \\
        ,
    },
    .{
        "zig",
        \\const std = @import("std");
        \\/// Doc.
        \\pub fn add(a: u32, b: Point) !void {
        \\    const t =
        \\        \\line "one"
        \\    ;
        \\    return if (a == 'x') undefined else error.Bad;
        \\}
        ,
        \\keyword<const>
        \\operator<=>
        \\builtin<@import>
        \\punct<(>
        \\string<"std">
        \\punct<);>
        \\comment</// Doc.>
        \\keyword<pub>
        \\keyword<fn>
        \\function<add>
        \\punct<(>
        \\operator<:>
        \\type<u32>
        \\punct<,>
        \\operator<:>
        \\type<Point>
        \\punct<)>
        \\operator<!>
        \\type<void>
        \\punct<{>
        \\keyword<const>
        \\operator<=>
        \\string<\\line "one">
        \\punct<;>
        \\keyword<return>
        \\keyword<if>
        \\punct<(>
        \\operator<==>
        \\string<'x'>
        \\punct<)>
        \\builtin<undefined>
        \\keyword<else>
        \\keyword<error>
        \\punct<.>
        \\type<Bad>
        \\punct<;>
        \\punct<}>
        \\
        ,
    },
    .{
        "go",
        \\package main
        \\type T struct { N int `json:"n\` }
        \\func (t *T) Run(ch chan string) error { x := len(ch); return nil }
        ,
        \\keyword<package>
        \\keyword<type>
        \\keyword<struct>
        \\punct<{>
        \\type<int>
        \\string<`json:"n\`>
        \\punct<}>
        \\keyword<func>
        \\punct<(>
        \\operator<*>
        \\punct<)>
        \\function<Run>
        \\punct<(>
        \\keyword<chan>
        \\type<string>
        \\punct<)>
        \\type<error>
        \\punct<{>
        \\operator<:=>
        \\builtin<len>
        \\punct<(>
        \\punct<);>
        \\keyword<return>
        \\builtin<nil>
        \\punct<}>
        \\
        ,
    },
    .{
        "rust",
        \\/* a /* b */ c */ #[derive(Debug)]
        \\fn f<'a>(s: &'a str) -> Option<u8> {
        \\    let c = 'é'; let r = r#"a"b"#; let b = b"x"; println!("{}", 0..10); None
        \\}
        ,
        \\comment</* a /* b */ c */>
        \\punct<[>
        \\function<derive>
        \\punct<(>
        \\type<Debug>
        \\punct<)]>
        \\keyword<fn>
        \\operator<<>
        \\variable<'a>
        \\operator<>>
        \\punct<(>
        \\operator<:>
        \\operator<&>
        \\variable<'a>
        \\type<str>
        \\punct<)>
        \\operator<->>
        \\type<Option>
        \\operator<<>
        \\type<u8>
        \\operator<>>
        \\punct<{>
        \\keyword<let>
        \\operator<=>
        \\string<'é'>
        \\punct<;>
        \\keyword<let>
        \\operator<=>
        \\string<r#"a"b"#>
        \\punct<;>
        \\keyword<let>
        \\operator<=>
        \\string<b"x">
        \\punct<;>
        \\operator<!>
        \\punct<(>
        \\string<"{}">
        \\punct<,>
        \\number<0>
        \\punct<..>
        \\number<10>
        \\punct<);>
        \\builtin<None>
        \\punct<}>
        \\
        ,
    },
    .{
        "python",
        \\@cache
        \\def f(x: int = 3) -> str:  # note
        \\    """Doc
        \\    string"""
        \\    return rb'\'' + f"{x}" + Path(x) if x is None else print(1_000.5)
        ,
        \\builtin<@cache>
        \\keyword<def>
        \\function<f>
        \\punct<(>
        \\operator<:>
        \\type<int>
        \\operator<=>
        \\number<3>
        \\punct<)>
        \\operator<->>
        \\type<str>
        \\operator<:>
        \\comment<# note>
        \\string<"""Doc
        \\    string""">
        \\keyword<return>
        \\string<rb'\''>
        \\operator<+>
        \\string<f"{x}">
        \\operator<+>
        \\function<Path>
        \\punct<(>
        \\punct<)>
        \\keyword<if>
        \\keyword<is>
        \\builtin<None>
        \\keyword<else>
        \\builtin<print>
        \\punct<(>
        \\number<1_000.5>
        \\punct<)>
        \\
        ,
    },
    .{
        "javascript",
        \\const re = /[/"]+/gi, x = a / b / 2;
        \\async function go($el) { return `n: ${1}
        \\` + /x/.test("y") } // end
        \\class A extends B {}
        ,
        \\keyword<const>
        \\operator<=>
        \\string</[/"]+/gi>
        \\punct<,>
        \\operator<=>
        \\operator</>
        \\operator</>
        \\number<2>
        \\punct<;>
        \\keyword<async>
        \\keyword<function>
        \\function<go>
        \\punct<(>
        \\punct<)>
        \\punct<{>
        \\keyword<return>
        \\string<`n: ${1}
        \\`>
        \\operator<+>
        \\string</x/>
        \\punct<.>
        \\function<test>
        \\punct<(>
        \\string<"y">
        \\punct<)>
        \\punct<}>
        \\comment<// end>
        \\keyword<class>
        \\keyword<extends>
        \\punct<{}>
        \\
        ,
    },
    .{
        "typescript",
        \\interface P { readonly name?: string; }
        \\export const f = (p: P): number => p.name!.length;
        ,
        \\keyword<interface>
        \\punct<{>
        \\keyword<readonly>
        \\operator<?:>
        \\type<string>
        \\punct<;>
        \\punct<}>
        \\keyword<export>
        \\keyword<const>
        \\operator<=>
        \\punct<(>
        \\operator<:>
        \\punct<)>
        \\operator<:>
        \\type<number>
        \\operator<=>>
        \\punct<.>
        \\operator<!>
        \\punct<.>
        \\punct<;>
        \\
        ,
    },
    .{
        "json",
        \\{"a": [1, -2.5e3, true], "b\"" : "text", "c": null}
        ,
        \\punct<{>
        \\variable<"a">
        \\punct<[>
        \\number<1>
        \\punct<,>
        \\operator<->
        \\number<2.5e3>
        \\punct<,>
        \\builtin<true>
        \\punct<],>
        \\variable<"b\"">
        \\string<"text">
        \\punct<,>
        \\variable<"c">
        \\builtin<null>
        \\punct<}>
        \\
        ,
    },
    .{
        "sh",
        \\#!/bin/sh
        \\NAME="a $USER ${HOME}/x" # note
        \\if [ -n "$1" ]; then echo 'a $b' a#b $? >&2; fi
        \\go() { apt-get --opt=if install; }
        ,
        \\comment<#!/bin/sh>
        \\variable<NAME>
        \\operator<=>
        \\string<"a >
        \\variable<$USER>
        \\string< >
        \\variable<${HOME}>
        \\string</x">
        \\comment<# note>
        \\keyword<if>
        \\punct<[>
        \\string<">
        \\variable<$1>
        \\string<">
        \\punct<];>
        \\keyword<then>
        \\builtin<echo>
        \\string<'a $b'>
        \\variable<$?>
        \\operator<>&>
        \\number<2>
        \\punct<;>
        \\keyword<fi>
        \\function<go>
        \\punct<()>
        \\punct<{>
        \\operator<=>
        \\keyword<if>
        \\punct<;>
        \\punct<}>
        \\
        ,
    },
    .{
        "markdown",
        \\# Title
        \\> quote with `code` and [a link](https://x.org/a).
        \\- item https://example.com.
        \\12. two ``a ` b`` \`no\`
        \\
        \\```js
        \\let x = 1
        \\```
        \\~~~
        \\plain
        \\~~~
        \\#no ` lone [x
        ,
        \\heading<# Title>
        \\punct<>>
        \\string<`code`>
        \\link<[a link](https://x.org/a)>
        \\punct<->
        \\link<https://example.com>
        \\punct<12.>
        \\string<``a ` b``>
        \\punct<```>
        \\type<js>
        \\keyword<let>
        \\operator<=>
        \\number<1>
        \\punct<```>
        \\punct<~~~>
        \\string<plain
        \\>
        \\punct<~~~>
        \\
        ,
    },
    .{
        "yaml",
        \\---
        \\name: "a: b" # note
        \\on:
        \\  - run: it's fine # x
        \\    n: 12
        \\    t: true
        \\text: |
        \\  one: two
        \\
        \\  three
        \\list: [1, "x", no]
        \\ref: *base
        \\url: http://x.org
        \\'k y': !tag v
        ,
        \\punct<--->
        \\variable<name>
        \\punct<:>
        \\string<"a: b">
        \\comment<# note>
        \\variable<on>
        \\punct<:>
        \\punct<->
        \\variable<run>
        \\punct<:>
        \\comment<# x>
        \\variable<n>
        \\punct<:>
        \\number<12>
        \\variable<t>
        \\punct<:>
        \\builtin<true>
        \\variable<text>
        \\punct<:>
        \\operator<|>
        \\string<  one: two>
        \\string<  three>
        \\variable<list>
        \\punct<:>
        \\punct<[>
        \\number<1>
        \\punct<,>
        \\string<"x">
        \\punct<,>
        \\builtin<no>
        \\punct<]>
        \\variable<ref>
        \\punct<:>
        \\variable<*base>
        \\variable<url>
        \\punct<:>
        \\variable<'k y'>
        \\punct<:>
        \\type<!tag>
        \\
        ,
    },
    .{
        "toml",
        \\# top
        \\[package.metadata]
        \\name = "x"
        \\"a b".c = [
        \\  1, 'C:\', true,
        \\  [2, 3]
        \\]
        \\[[bin]]
        \\d = 2026-12-21
        ,
        \\comment<# top>
        \\heading<[package.metadata]>
        \\variable<name>
        \\operator<=>
        \\string<"x">
        \\variable<"a b".c>
        \\operator<=>
        \\punct<[>
        \\number<1>
        \\punct<,>
        \\string<'C:\'>
        \\punct<,>
        \\builtin<true>
        \\punct<,>
        \\punct<[>
        \\number<2>
        \\punct<,>
        \\number<3>
        \\punct<]>
        \\punct<]>
        \\heading<[[bin]]>
        \\variable<d>
        \\operator<=>
        \\number<2026>
        \\number<12>
        \\number<21>
        \\
        ,
    },
    .{
        "diff",
        \\diff --git a/x b/x
        \\index 1..2 100644
        \\--- a/x
        \\+++ b/x
        \\@@ -1,3 +1,2 @@ fn
        \\ same
        \\--- old comment
        \\-gone
        \\+++ new
        \\\ No newline at end of file
        \\--- a/y
        \\+++ b/y
        \\@@ -5 +5 @@
        \\-a
        \\+b
        ,
        \\comment<diff --git a/x b/x>
        \\comment<index 1..2 100644>
        \\comment<--- a/x>
        \\comment<+++ b/x>
        \\heading<@@ -1,3 +1,2 @@ fn>
        \\keyword<--- old comment>
        \\keyword<-gone>
        \\string<+++ new>
        \\comment<\ No newline at end of file>
        \\comment<--- a/y>
        \\comment<+++ b/y>
        \\heading<@@ -5 +5 @@>
        \\keyword<-a>
        \\string<+b>
        \\
        ,
    },
    .{
        "html",
        \\<!DOCTYPE html>
        \\<!-- note --><a href="x" title='y' data-n=1 hidden>1 &lt; 2 & 3</a><br/>
        \\<script>let x = "</b>"</script><style>b { top: 1px }</style>
        \\<p
        ,
        \\builtin<<!DOCTYPE html>>
        \\comment<<!-- note -->>
        \\punct<<>
        \\keyword<a>
        \\variable<href>
        \\operator<=>
        \\string<"x">
        \\variable<title>
        \\operator<=>
        \\string<'y'>
        \\variable<data-n>
        \\operator<=>
        \\string<1>
        \\variable<hidden>
        \\punct<>>
        \\builtin<&lt;>
        \\punct<</>
        \\keyword<a>
        \\punct<><>
        \\keyword<br>
        \\punct</>>
        \\punct<<>
        \\keyword<script>
        \\punct<>>
        \\keyword<let>
        \\operator<=>
        \\string<"</b>">
        \\punct<</>
        \\keyword<script>
        \\punct<><>
        \\keyword<style>
        \\punct<>>
        \\keyword<b>
        \\punct<{>
        \\variable<top>
        \\punct<:>
        \\number<1px>
        \\punct<}</>
        \\keyword<style>
        \\punct<>>
        \\punct<<>
        \\keyword<p>
        \\
        ,
    },
    .{
        "css",
        \\@media (min-width: 40em) {
        \\  a:hover, #id > .cls::before { color: #fff; margin: -1.5px 10%; --x: var(--y) !important }
        \\}
        \\/* c */ @import "x.css";
        \\ul li { b: url(x) }
        ,
        \\keyword<@media>
        \\punct<(>
        \\punct<:>
        \\number<40em>
        \\punct<)>
        \\punct<{>
        \\keyword<a>
        \\builtin<:hover>
        \\punct<,>
        \\type<#id>
        \\operator<>>
        \\type<.cls>
        \\builtin<::before>
        \\punct<{>
        \\variable<color>
        \\punct<:>
        \\number<#fff>
        \\punct<;>
        \\variable<margin>
        \\punct<:>
        \\number<-1.5px>
        \\number<10%>
        \\punct<;>
        \\variable<--x>
        \\punct<:>
        \\function<var>
        \\punct<(>
        \\variable<--y>
        \\punct<)>
        \\keyword<!important>
        \\punct<}>
        \\punct<}>
        \\comment</* c */>
        \\keyword<@import>
        \\string<"x.css">
        \\punct<;>
        \\keyword<ul>
        \\keyword<li>
        \\punct<{>
        \\variable<b>
        \\punct<:>
        \\function<url>
        \\punct<(>
        \\punct<)>
        \\punct<}>
        \\
        ,
    },
    .{
        "sql",
        \\SELECT "Name", count(*) FROM users u -- note
        \\WHERE name = 'it''s' AND n >= 1.5 /* c */;
        \\create table t (id INTEGER primary key)
        ,
        \\keyword<SELECT>
        \\variable<"Name">
        \\punct<,>
        \\builtin<count>
        \\punct<(>
        \\operator<*>
        \\punct<)>
        \\keyword<FROM>
        \\comment<-- note>
        \\keyword<WHERE>
        \\operator<=>
        \\string<'it''s'>
        \\keyword<AND>
        \\operator<>=>
        \\number<1.5>
        \\comment</* c */>
        \\punct<;>
        \\keyword<create>
        \\keyword<table>
        \\punct<(>
        \\type<INTEGER>
        \\keyword<primary>
        \\keyword<key>
        \\punct<)>
        \\
        ,
    },
    .{
        "text",
        \\if "x" // 1
        ,
        "",
    },
};

test "highlight: the ranges of each language" {
    const a = std.testing.allocator;
    for (&langs.table) |*l| {
        var found = false;
        for (cases) |c| found = found or std.mem.eql(u8, c[0], l.name);
        if (!found) std.debug.print("no case of {s}\n", .{l.name});
        try std.testing.expect(found);
    }
    var bad: usize = 0;
    for (cases) |c| {
        const got = try show(a, langs.byName(c[0]).?, c[1]);
        defer a.free(got);
        if (std.mem.eql(u8, got, c[2])) continue;
        bad += 1;
        std.debug.print("== {s}\n{s}", .{ c[0], got });
    }
    try std.testing.expectEqual(@as(usize, 0), bad);
}

test "highlight: random texts of each language" {
    var rng: std.Random.DefaultPrng = .init(1377);
    const r = rng.random();
    const parts = [_][]const u8{ "\"", "'", "`", "\\", "/*", "*/", "//", "#", "--", "<", ">", "</script", "<script>", "<style>", "<!--", "&a;", "```", "~~~\n", "js\n", "](", "[", ")", "{", "}", "(", "]", "$", "${", "@@ -1,2 +3 @@\n", "+", "-", ":", ": ", "- ", "|\n", "=", ";", "\n", "\n", " ", " ", "a", "Bc", "0x1", ".5", "1e+", "r#\"", "R\"x(", "if", "http://", "\xc3\xa9", "\xff", "\x00", "\"\"\"", "@", "!", "/" };
    var text: [400]u8 = undefined;
    var out: [400]scan.Class = undefined;
    for (&langs.table) |*l| for (0..3000) |_| {
        var n: usize = 0;
        for (0..r.uintLessThan(usize, 60)) |_| {
            const p = parts[r.uintLessThan(usize, parts.len)];
            @memcpy(text[n..][0..p.len], p);
            n += p.len;
        }
        // Each start, so a text also ends at each part.
        l.scan(l, text[0..n], out[0..n]);
    };
}

test "highlight: the work is linear in the text" {
    const a = std.testing.allocator;
    const n = 1 << 17;
    const text = try a.alloc(u8, n);
    defer a.free(text);
    const out = try a.alloc(scan.Class, n);
    defer a.free(out);
    // A search that starts again at each part is hundreds of times slower here.
    for ([_][]const u8{ "\"", "'", "`", "``` ", "/", "= /[", "/*", "(*", "<", "<a ", "<script>", "&", "[", "](", "[a](", "$", "${", "{", "a:", "- ", "a: |\n", "#", "r#", "R\"(", "\\", "~~~md\n", "@@ -1 +1 @@\n", " ", "\n", "a", "1", "-1" }) |p| {
        for (text, 0..) |*c, i| c.* = p[i % p.len];
        // A long word with an end that is not the one of a number.
        text[n - 1] = '$';
        for (&langs.table) |*l| l.scan(l, text, out);
    }
    // A backslash before the end of a line in a regular expression, and an
    // open `${` in each of many strings.
    const big = try a.alloc(u8, 1 << 20);
    defer a.free(big);
    const classes = try a.alloc(scan.Class, big.len);
    defer a.free(classes);
    for ([_][2][]const u8{ .{ "javascript", "/[\\\n" }, .{ "typescript", "/[\\\n" }, .{ "sh", "\"${\"" } }) |c| {
        for (big, 0..) |*b, i| b.* = c[1][i % c[1].len];
        const l = langs.byName(c[0]).?;
        l.scan(l, big, classes);
    }
}

test "highlight: the language of a file" {
    for ([_][3][]const u8{
        .{ "src/main.zig", "", "zig" },
        .{ "C:\\x\\READ.ME.MD", "", "markdown" },
        .{ "a.d/run", "#!/bin/sh -e\nx", "sh" },
        .{ "run", "#!/usr/bin/env -S LANG=C python3.14 -I", "python" },
        .{ "run", "#!/usr/bin/tclsh9.1", "tcl" },
        .{ "x.go", "#!/bin/sh", "go" },
        .{ "Makefile", "all:", "text" },
        .{ "x.unknown", "#!", "text" },
        .{ "", "", "text" },
    }) |c| try std.testing.expectEqualStrings(c[2], langs.ofFile(c[0], c[1]).name);
}
