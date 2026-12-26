//! The tests of ztcl::uri: each command, its errors with their codes, and
//! the compute units of a large input. The tests of the grammar and the
//! fuzz steps are in `uri.zig`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("../ztcl.zig");

/// Runs each script and compares its result. An error is
/// `!MESSAGE|CODE`.
fn table(rows: []const [2][]const u8) !void {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = 50_000_000;
    _ = try it.eval("package require ztcl::uri");
    for (rows) |row| {
        errdefer std.debug.print("script: {s}\n", .{row[0]});
        const got = if (it.eval(row[0])) |v| try it.str(v) else |e| blk: {
            if (e != error.TclError) return e;
            break :blk try std.fmt.allocPrint(it.alloc(), "!{s}|{s}", .{ try it.str(it.result), try it.str(it.err.code) });
        };
        try std.testing.expectEqualStrings(row[1], got);
    }
}

test "ztcl::uri parse and format" {
    try table(&.{
        .{ "ztcl::uri parse http://u:p@h:80/a%2Fb?q=1#f", "scheme http user u password p host h port 80 path /a%2Fb query q=1 fragment f" },
        .{ "ztcl::uri parse http://h?", "scheme http host h path {} query {}" },
        .{ "ztcl::uri parse {}", "path {}" },
        .{ "ztcl::uri parse {http://h/a b}", "!bad character \" \" in the path at index 10|ZTCL URI CHAR" },
        .{ "ztcl::uri parse http://h/\\u00e9", "!bad character in the path at index 9: a character outside ASCII needs a percent escape|ZTCL URI CHAR" },
        .{ "ztcl::uri parse \"a\\n\"", "!bad control character in the path at index 1|ZTCL URI CHAR" },
        .{ "ztcl::uri parse {http://u:s cret@h}", "!bad character in the password|ZTCL URI CHAR" },
        .{ "ztcl::uri parse http://u:%zz@h", "!bad percent escape in the password|ZTCL URI ESCAPE" },
        .{ "ztcl::uri parse /%zz", "!bad percent escape \"%zz\" in the path|ZTCL URI ESCAPE" },
        .{ "ztcl::uri parse 1:x", "!a scheme must start with a letter|ZTCL URI SCHEME" },
        .{ "ztcl::uri parse {http://[::g]/}", "!bad address in brackets in the host|ZTCL URI HOST" },
        .{ "ztcl::uri parse", "!wrong # args: should be \"ztcl::uri parse uri\"|TCL WRONGARGS" },
        .{ "ztcl::uri format {scheme http host h path /x query {}}", "http://h/x?" },
        .{ "ztcl::uri format {host ::1 port 80}", "//[::1]:80" },
        .{ "ztcl::uri format {path a path b}", "b" },
        .{ "ztcl::uri format {}", "" },
        .{ "ztcl::uri format [dict merge [ztcl::uri parse http://h/a?b#c] {path /z}]", "http://h/z?b#c" },
        .{ "ztcl::uri format {host h path /a?b}", "!bad character \"?\" in the path at index 2 of the part|ZTCL URI CHAR" },
        .{ "ztcl::uri format {host h path a}", "!a path after a host must be empty or start with \"/\"|ZTCL URI PATH" },
        .{ "ztcl::uri format {path //a}", "!a path with no host must not start with \"//\"|ZTCL URI PATH" },
        .{ "ztcl::uri format {path a:b}", "!a path with no scheme and no host must have no \":\" in its first segment|ZTCL URI PATH" },
        .{ "ztcl::uri format {port 1}", "!the part port needs the part host|ZTCL URI HOST" },
        .{ "ztcl::uri format {host h password p}", "!the part password needs the part user|ZTCL URI USER" },
        .{ "ztcl::uri format {hots h}", "!bad part \"hots\": must be scheme, user, password, host, port, path, query, or fragment|ZTCL URI PART" },
        .{ "ztcl::uri format {host}", "!missing value to go with key|TCL VALUE DICTIONARY" },
    });
}

test "ztcl::uri resolve" {
    try table(&.{
        .{ "ztcl::uri resolve http://a/b/c/d?q ../g", "http://a/b/g" },
        .{ "ztcl::uri resolve http://a/b {}", "http://a/b" },
        .{ "ztcl::uri resolve a/b c", "!the base has no scheme|ZTCL URI BASE" },
        .{ "ztcl::uri resolve http://a {b c}", "!bad character \" \" in the path at index 1|ZTCL URI CHAR" },
        .{ "ztcl::uri resolve a:", "!wrong # args: should be \"ztcl::uri resolve base ref\"|TCL WRONGARGS" },
    });
}

test "ztcl::uri escape and unescape" {
    try table(&.{
        .{ "ztcl::uri escape \"a/b \\u00e9\\u20ac\"", "a%2Fb%20%C3%A9%E2%82%AC" },
        .{ "ztcl::uri escape -part path {a/b c}", "a/b%20c" },
        .{ "ztcl::uri escape -part userinfo a:b", "a%3Ab" },
        .{ "ztcl::uri escape -part form a", "!bad part \"form\": must be path, query, fragment, userinfo, or all|ZTCL URI PART" },
        .{ "ztcl::uri escape -bogus path a", "!bad option \"-bogus\": must be -part|ZTCL URI OPTION" },
        .{ "ztcl::uri escape \\ud800", "!the string has a surrogate half, which has no UTF-8|ZTCL URI UTF8" },
        .{ "ztcl::uri escape [binary decode hex 00ff]", "%00%C3%BF" },
        .{ "ztcl::uri unescape a%2Fb%20%c3%a9+", "a/b \u{e9}+" },
        .{ "scan [ztcl::uri unescape %00] %c", "0" },
        .{ "ztcl::uri unescape a%zz", "!bad percent escape \"%zz\"|ZTCL URI ESCAPE" },
        .{ "ztcl::uri unescape a%\\u00e9", "!bad percent escape \"%\"|ZTCL URI ESCAPE" },
        .{ "ztcl::uri unescape %FF", "!the percent escapes are not UTF-8|ZTCL URI UTF8" },
    });
    try table(&.{
        .{ "for {set i 0} {$i < 3000} {incr i} {append s [format %c $i]}; list [string length $s] [expr {[ztcl::uri unescape [ztcl::uri escape $s]] eq $s}]", "3000 1" },
    });
}

test "ztcl::uri query" {
    try table(&.{
        .{ "ztcl::uri query parse a=1&b=x+y%2B&a=2&c&&=v&d=e=f", "a 1 b {x y+} a 2 c {} {} v d e=f" },
        .{ "dict get [ztcl::uri query parse a=1&a=2] a", "2" },
        .{ "ztcl::uri query parse {}", "" },
        .{ "ztcl::uri query parse a=%4", "!bad percent escape \"%4\"|ZTCL URI ESCAPE" },
        .{ "ztcl::uri query format {a 1 b {x y+&=} a \\u00e9 c {}}", "a=1&b=x+y%2B%26%3D&a=%C3%A9&c=" },
        .{ "ztcl::uri query format {}", "" },
        .{ "ztcl::uri query format a", "!missing value to go with key|TCL VALUE DICTIONARY" },
        .{ "ztcl::uri query parse", "!wrong # args: should be \"ztcl::uri query parse string\"|TCL WRONGARGS" },
        .{ "set l [lrepeat 6000 {a b} {c&d=}]; expr {[ztcl::uri query parse [ztcl::uri query format $l]] eq $l}", "1" },
    });
}

test "ztcl::uri pays for its input" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = 1_000_000;
    _ = try it.eval("package require ztcl::uri; set s [string repeat a 1048576]");
    for ([_][]const u8{ "parse $s", "format [list path $s]", "resolve a: $s", "escape $s", "unescape $s", "query parse $s", "query format [list $s b]" }) |c| {
        const before = it.compute_limit;
        _ = try it.eval(try std.fmt.allocPrint(it.alloc(), "ztcl::uri {s}; list", .{c}));
        try std.testing.expect(before - it.compute_limit >= 4096);
    }
}
