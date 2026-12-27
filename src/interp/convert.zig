//! The conversions of a value for a command: a string, a list, an integer, and a real.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const I = @import("interp.zig");
const Interp = I.Interp;
const std = @import("std");
const Allocator = std.mem.Allocator;
const value = @import("../value.zig");
const Value = I.Value;
const Error = I.Error;
const parse = @import("../parse.zig");
const list_cache_min = 1;
const ParseCache = I.ParseCache;
const ListCache = ParseCache([]const Value);
const host_margin: usize = 128;
const release = Interp.release;
const call = Interp.call;

/// The string form of `v`. A string needs no call: the readers of
/// keys and words call this in their loops.
pub inline fn str(it: *Interp, v: Value) Allocator.Error![]const u8 {
    if (v == .str) return v.str;
    return it.strSlow(v);
}

pub fn strSlow(it: *Interp, v: Value) Allocator.Error![]const u8 {
    if (v == .list) return it.listStr(v.list);
    if (v == .series) return it.listStr(try v.series.expand(it.alloc()));
    if (v == .big) return v.big.text();
    return v.toStr(it.alloc());
}

/// The string form of a list, kept on the list object for the next
/// read, as Tcl keeps the string of a list (#1656). Only a list with
/// no owner keeps it: an owner can write the items in place. The
/// string is in the heap of the interp, which a child interp shares.
pub fn listStr(it: *Interp, l: value.List) Allocator.Error![]const u8 {
    const o = l.obj;
    if (o.own_stamp != 0) return value.listToString(it.alloc(), l.items());
    if (o.str_for == l.len) return o.str;
    const s = try value.listToString(it.alloc(), l.items());
    o.str = s;
    o.str_for = l.len;
    return s;
}

/// The items of `v`. A list value needs no call.
pub inline fn list(it: *Interp, v: Value) Error![]const Value {
    if (v == .list) return v.list.items();
    return it.listSlow(v);
}

/// The items of a series of `lseq`, made at the first call and kept
/// on the series (#2519). The charge of the items is the one of a
/// list that `lseq` makes, and comes only once.
pub noinline fn seriesList(it: *Interp, s: *value.Series) Error!value.List {
    if (s.list) |l| return l;
    if (s.len > value.Series.max_items) return it.failCode("TCL MEMORY", "max length of a Tcl list exceeded", .{});
    try @import("../stringcmd.zig").chargeEntries(it, @intCast(s.len));
    return s.expand(it.alloc());
}

pub fn listSlow(it: *Interp, v: Value) Error![]const Value {
    if (v == .series) return (try it.seriesList(v.series)).items();
    if (v == .str and v.str.len >= list_cache_min) return it.cachedList(v.str);
    return it.parseList(v);
}

pub fn parseList(it: *Interp, v: Value) Error![]const Value {
    return v.asList(it.alloc()) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.BadList => return it.listError(v),
    };
}

/// The error of a value that is not a list.
pub fn listError(it: *Interp, v: Value) Error {
    const f = value.listFault(try it.str(v)) orelse return it.fail("unmatched open brace or quote in list", .{});
    return it.failCode(f.code(), "{s}", .{try f.text(it.alloc())});
}

/// The items of the string `s` through the parse cache
/// (`ListCache`). Each caller only reads the items.
pub fn cachedList(it: *Interp, s: []const u8) Error![]const Value {
    return try (try it.listCache()).find(it, s, 0, makeList) orelse it.parseList(.{ .str = s });
}

pub fn makeList(it: *Interp, text: []const u8, _: u64) Error!?[]const Value {
    return try it.parseList(.{ .str = text });
}

pub fn int(it: *Interp, v: Value) Error!i64 {
    // Only Tcl 8.6 reads an integer from 2^63 to 2^64-1, as its low 64
    // bits: 0xffffffffffffffff is -1.
    const n = if (it.tcl9()) v.asIntStrict() else v.asInt() orelse try @import("../bigint.zig").wide86(it, v);
    return n orelse it.failInt(v);
}

/// The 64 bits of an integer from -(2^64-1) to 2^64-1, for an argument
/// that is a pattern of bits, such as a seed or an unsigned number of a
/// protocol. Each release reads 0xffffffffffffffff here.
pub fn bits64(it: *Interp, v: Value) Error!u64 {
    return @bitCast(try @import("../bigint.zig").wide86(it, v) orelse return it.failInt(v));
}

/// `int` for an argument that Tcl 8.6 reads as a C `int`, such as the
/// count of `lrepeat`: there it has the range and the error codes of
/// `cInt`. Tcl 9.1 reads a signed 64-bit integer, and
/// 0xffffffffffffffff is outside it.
pub fn int86(it: *Interp, v: Value) Error!i64 {
    return if (it.tcl9()) it.int(v) else try it.cInt(v);
}

/// The integer of `v` as the C function `Tcl_GetIntFromObj` of the
/// Tcl release in use gives it, for an argument that Tcl or Tk reads
/// as a C `int`, such as an option of a widget. A value that is no
/// integer gives `TCL VALUE INTEGER` in Tcl 8.6, which parses the
/// number with no error first. Tcl 9.1 reads a long, so it gives
/// the codes of `int`: `TCL VALUE NUMBER` for text, and `TCL VALUE
/// INTEGER` for a double. A value outside the 32 bits gives `ARITH
/// IOVERFLOW`: 8.6 takes -0xFFFFFFFF to 0xFFFFFFFF, 9.1 takes
/// INT_MIN to 0xFFFFFFFF and 2^64-2^31 to 2^64-1, and both wrap a
/// value above INT_MAX.
pub fn cInt(it: *Interp, v: Value) Error!i32 {
    const overflow = "integer value too large to represent";
    const n = v.asIntStrict() orelse {
        // Tcl 8.6 reads a NaN double as an integer that is too large,
        // as incrFail in expr.zig does.
        if (!it.tcl9()) if (v.asNumber()) |num| {
            if (num == .double and std.math.isNan(num.double))
                return it.failCode("ARITH IOVERFLOW {" ++ overflow ++ "}", overflow, .{});
        };
        // An integer of more than 64 bits. Tcl 9.1 reads one below 2^64 as
        // its low 64 bits, so 2^64-1 is -1.
        const bigint = @import("../bigint.zig");
        if (it.tcl9()) if (try bigint.wide86(it, v)) |w| {
            if (w < 0 and w >= std.math.minInt(i32)) return @intCast(w);
        };
        if (v != .double and bigint.isIntegerText(try it.str(v)))
            return it.failCode("ARITH IOVERFLOW {" ++ overflow ++ "}", overflow, .{});
        if (it.tcl == .v8_6) return it.failCode("TCL VALUE INTEGER", "expected integer but got {s}", .{try it.gotText(v)});
        return it.failInt(v);
    };
    const lo: i64 = if (it.tcl == .v8_6) -0xFFFFFFFF else std.math.minInt(i32);
    if (n < lo or n > 0xFFFFFFFF) return it.failCode("ARITH IOVERFLOW {" ++ overflow ++ "}", overflow, .{});
    return @bitCast(@as(u32, @truncate(@as(u64, @bitCast(n)))));
}

/// The value of a file mode, for `cInt` or another reader of integers.
/// Tcl 9.1 reads 0600 as decimal in each place but a mode: there a
/// leading 0 is octal, as in Tcl 8.6, when the rest is octal digits. A
/// sign before it makes it decimal.
pub fn modeValue(it: *Interp, v: Value) Error!Value {
    if (!it.tcl9() or v == .int or v == .double) return v;
    const s = value.trimSpace(try it.str(v));
    if (s.len < 2 or s[0] != '0' or !std.ascii.isDigit(s[1])) return v;
    const octal = try std.mem.concat(it.alloc(), u8, &.{ "0o", s[1..] });
    return if (@import("../bigint.zig").isIntegerText(octal)) .{ .str = octal } else v;
}

/// The number of `v` as a float: an integer or a floating-point
/// number, with the error of Tcl for any other value.
pub fn real(it: *Interp, v: Value) Error!f64 {
    const expr = @import("../expr.zig");
    const n = try expr.numberOf(it, v) orelse {
        // tclsh 8.6 adds a hint for a text such as 08.
        const hint = if (!it.tcl9() and @import("../scalar.zig").looksOctal(value.trimSpace(try it.str(v)))) " (looks like invalid octal number)" else "";
        return it.failCode("TCL VALUE NUMBER", "expected floating-point number but got {s}{s}", .{ try it.gotTextNumber(v), hint });
    };
    return expr.toF(n);
}
