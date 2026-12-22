//! Tests of the number scan of `TclParseNumber` (`value.scanNumber`):
//! the index of `string is -failindex` in an interpreter that follows
//! Tcl 8.6. Each index is the index of tclsh 8.6.16.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const value = tcl.value;

test "string is -failindex stops where the number of Tcl 8.6 stops" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v8_6);
    const cases = [_]struct { []const u8, []const u8, []const u8 }{
        .{ "double", "infinityinf", "8" },
        .{ "double", "NaN+.5", "3" },
        .{ "double", "{Infinf }", "3" },
        .{ "integer", "08)nano", "1" },
        .{ "integer", "12.5", "2" },
        .{ "double", "{ -1.5e3  x}", "9" },
        .{ "integer", "{ +7 z}", "4" },
        .{ "double", "0x1fg", "4" },
        .{ "integer", "0o8", "1" },
        .{ "double", "08.5x", "4" },
        .{ "double", ".5.", "2" },
        .{ "integer", "abc", "0" },
        .{ "double", "nan(12)x", "7" },
    };
    for (cases) |c| {
        const script = try std.fmt.allocPrint(it.alloc(), "string is {s} -failindex fi {s}; set fi", .{ c[0], c[1] });
        const got = try it.str(try it.eval(script));
        if (!std.mem.eql(u8, got, c[2])) {
            std.debug.print("{s}: want {s}, got {s}\n", .{ script, c[2], got });
            return error.TestUnexpectedResult;
        }
    }
}

test "scanNumber reads the longest number at the start" {
    const N = value.Num;
    const eq = std.testing.expectEqualDeep;
    try eq(N{ .ok = true, .end = 1, .double = false }, value.scanNumber("08", .{}));
    try eq(N{ .ok = true, .end = 4, .double = true }, value.scanNumber("08.5", .{}));
    try eq(N{ .ok = true, .end = 1, .double = false }, value.scanNumber("0x", .{}));
    try eq(N{ .ok = true, .end = 8, .double = true }, value.scanNumber("Infinity", .{}));
    try eq(N{ .ok = true, .end = 1, .double = false }, value.scanNumber("1e+", .{}));
    try eq(N{ .ok = true, .end = 3, .double = false }, value.scanNumber(" -1.5", .{ .prefix = true, .int_only = true }));
    try eq(false, value.scanNumber("inf", .{ .int_only = true }).ok);
}

test "bigint: an integer above 64 bits in a list or a byte array (ztcl#2599)" {
    const n = "18446744073709551610";
    for ([_][2][]const u8{
        .{ "binary encode hex [binary format w [list " ++ n ++ "]]", "faffffffffffffff" },
        .{ "binary encode hex [binary format W* [list [list " ++ n ++ "] 1]]", "fffffffffffffffa0000000000000001" },
        .{ "binary encode hex [binary format c [list " ++ n ++ "]]", "fa" },
        .{ "binary encode hex [binary format i [binary format a* " ++ n ++ "]]", "faffffff" },
        .{ "catch {binary format w [list 18446744073709551616]}", "" },
        .{ "expr {[list " ++ n ++ "] + 1}", "18446744073709551611" },
    }) |case| for ([_][]const u8{ "8.6", "9.1" }) |level| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        it.tcl = if (level[0] == '8') .v8_6 else .v9_1;
        const want = if (case[1].len > 0) case[1] else if (level[0] == '8') "1" else "0";
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(case[0])));
    };
    // The level 8.6 sorts by the low 64 bits.
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.tcl = .v8_6;
    const sorted = try it.eval("lsort -integer [list [list " ++ n ++ "] 1 [binary format a* " ++ n ++ "] -7]");
    try std.testing.expectEqualStrings("-7 " ++ n ++ " " ++ n ++ " 1", try it.str(sorted));
}
