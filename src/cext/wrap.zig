//! The adapter `tclSlot`: it makes a slot of the stubs table of the Tcl
//! C API from an entry of an API model (`model.zig`), at compile time.
//! See docs/dev/api-layers.md.
//!
//! The core function of the entry takes Zig values and gives a result,
//! or a result and an error. `tclSlot` reads its type with `@typeInfo`
//! and gives the C function of the slot in one of two forms:
//!
//!   int Slot(Tcl_Interp *interp, ARGS..., RESULT *out)   an error union
//!   RESULT Slot(ARGS...)                                 a plain result
//!
//! The type of each argument and of the result picks its conversion:
//!
//!   core        C
//!   Value       Tcl_Obj *  (an int, a double, or the text of the object)
//!   []const u8  const char *, or with `len` a pointer and a Tcl_Size
//!               (-1: up to the NUL byte)
//!   isize       Tcl_Size   (int in Tcl 8.6; a result out of range clamps)
//!   i64         Tcl_WideInt
//!   i32         int
//!   bool        int
//!   f64         double
//!   u21         a character: an int argument, a Tcl_UniChar result. Tcl
//!               8.6 keeps 16 bits; Tcl 9 gives U+FFFD for an int that
//!               is no code point.
//!   an enum     int. The enum is `enum(c_int)` with `_`, so each int is
//!               a value, and the core function handles the others.
//!
//! An error sets the result of the interpreter and the error code from
//! the message function of the entry, with the text of the first
//! argument, and gives TCL_ERROR. A null `out` gets nothing. `keep` can
//! give the object a new internal form after a call that worked, as Tcl
//! does when it reads a number from text.
//!
//! The made function must match the letters of its slot in the table of
//! the level of `-Dtcl-api` (`slots*.zig`). A difference stops the build
//! with the name of the slot and the number of the argument.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const abi = @import("abi.zig");
const obj = @import("obj.zig");
const value = @import("../value.zig");
const scalar = @import("../scalar.zig");

const Obj = obj.Obj;
const Interp = obj.Interp;
const Value = value.Value;
const gpa = std.heap.c_allocator;

/// The C type of a core type. `out` is true for a result.
fn CType(comptime T: type, comptime out: bool) type {
    if (@typeInfo(T) == .@"enum") return c_int;
    return switch (T) {
        Value => *Obj,
        []const u8 => [*:0]const u8,
        isize => abi.Size,
        i32, bool => c_int,
        u21 => if (out) abi.UniChar else c_int,
        i64, f64 => T,
        else => @compileError("no C form of " ++ @typeName(T)),
    };
}

/// The core value of an object: its integer, its double, or its text.
pub fn valueOf(o: *Obj) Value {
    if (obj.isInt(o)) return .{ .int = o.rep.wide };
    if (o.typePtr == &obj.double_type) return .{ .double = o.rep.double };
    return .{ .str = obj.text(o) };
}

fn toCore(comptime T: type, c: CType(T, false)) T {
    if (@typeInfo(T) == .@"enum") {
        if (@typeInfo(T).@"enum".mode == .exhaustive or @typeInfo(T).@"enum".tag_type != c_int)
            @compileError(@typeName(T) ++ " must be enum(c_int) with _");
        return @fromBackingInt(@intCast(c));
    }
    return switch (T) {
        Value => valueOf(c),
        []const u8 => std.mem.span(c),
        bool => c != 0,
        u21 => if (abi.version == .@"8.6") @intCast(c & 0xFFFF) else if (c < 0 or c > 0x10FFFF) 0xFFFD else @intCast(c),
        else => c,
    };
}

fn toC(comptime T: type, v: T) CType(T, true) {
    if (@typeInfo(T) == .@"enum") return @backingInt(v);
    return switch (T) {
        bool => @intFromBool(v),
        isize => std.math.cast(abi.Size, v) orelse if (v < 0) std.math.minInt(abi.Size) else std.math.maxInt(abi.Size),
        u21 => @intCast(if (abi.version == .@"8.6") v & 0xFFFF else v),
        else => v,
    };
}

fn Fallible(comptime F: type) bool {
    return @typeInfo(@typeInfo(F).@"fn".return_type.?) == .error_union;
}

/// The result of the core function, with no error.
fn Result(comptime F: type) type {
    const R = @typeInfo(F).@"fn".return_type.?;
    return if (Fallible(F)) @typeInfo(R).error_union.payload else R;
}

/// The options of a slot: `keep` gets the first object and the result
/// of a call that worked. `len` gives each text argument a length; the
/// default is `tcl_c_len` of the entry.
pub fn Options(comptime entry: type) type {
    return struct {
        keep: ?fn (*Obj, Result(@TypeOf(entry.func))) void = null,
        len: bool = entry.tcl_c_len,
    };
}

/// The C function of the slot of `entry`.
pub fn tclSlot(comptime entry: type, comptime o: Options(entry)) @TypeOf(Slot(entry, o).f) {
    const f = Slot(entry, o).f;
    comptime check(entry.tcl_c, @TypeOf(f));
    return f;
}

/// The C parameters of the slot of `entry`.
fn params(comptime entry: type, comptime len: bool) []const type {
    const F = @TypeOf(entry.func);
    var ps: []const type = if (Fallible(F)) &.{?*Interp} else &.{};
    for (@typeInfo(F).@"fn".param_types) |p| {
        ps = ps ++ .{CType(p.?, false)};
        if (len and p.? == []const u8) ps = ps[0 .. ps.len - 1] ++ .{ [*]const u8, abi.Size };
    }
    if (Fallible(F)) ps = ps ++ .{?*CType(Result(F), true)};
    return ps;
}

fn Slot(comptime entry: type, comptime o: Options(entry)) type {
    const F = @TypeOf(entry.func);
    const P = params(entry, o.len);
    const R = if (Fallible(F)) c_int else CType(Result(F), true);
    return switch (P.len) {
        1 => struct {
            fn f(a: P[0]) callconv(.c) R {
                return call(entry, o, .{a});
            }
        },
        2 => struct {
            fn f(a: P[0], b: P[1]) callconv(.c) R {
                return call(entry, o, .{ a, b });
            }
        },
        3 => struct {
            fn f(a: P[0], b: P[1], c: P[2]) callconv(.c) R {
                return call(entry, o, .{ a, b, c });
            }
        },
        4 => struct {
            fn f(a: P[0], b: P[1], c: P[2], d: P[3]) callconv(.c) R {
                return call(entry, o, .{ a, b, c, d });
            }
        },
        else => @compileError("add the form for this count of arguments"),
    };
}

fn call(comptime entry: type, comptime o: anytype, c: anytype) if (Fallible(@TypeOf(entry.func))) c_int else CType(Result(@TypeOf(entry.func)), true) {
    const F = @TypeOf(entry.func);
    const T = Result(F);
    var args: std.meta.ArgsTuple(F) = undefined;
    comptime var k: usize = @intFromBool(Fallible(F));
    inline for (&args) |*a| {
        if (o.len and @TypeOf(a.*) == []const u8) {
            const p: [*]const u8 = c[k];
            a.* = if (c[k + 1] < 0) std.mem.span(@as([*:0]const u8, @ptrCast(p))) else p[0..@intCast(c[k + 1])];
            k += 2;
        } else {
            a.* = toCore(@TypeOf(a.*), c[k]);
            k += 1;
        }
    }
    if (!comptime Fallible(F)) return toC(T, @call(.auto, entry.func, args));
    const r = @call(.auto, entry.func, args) catch |e| return fail(c[0], entry.errors(e, word(args[0], c[1])));
    if (o.keep) |keep| keep(c[1], r);
    if (c[c.len - 1]) |p| p.* = toC(T, r);
    return obj.OK;
}

/// The text of the first argument, for a message.
fn word(a: anytype, c: anytype) []const u8 {
    return switch (@TypeOf(a)) {
        Value => obj.text(c),
        []const u8 => a,
        else => "",
    };
}

/// Sets the result and the error code of `m`, and gives TCL_ERROR.
pub fn fail(ip: ?*Interp, m: scalar.Message) c_int {
    const i = ip orelse return obj.ERROR;
    var t: std.ArrayList(u8) = .empty;
    defer t.deinit(gpa);
    t.appendSlice(gpa, m.head) catch obj.panicText("out of memory");
    t.appendSlice(gpa, m.word) catch obj.panicText("out of memory");
    t.appendSlice(gpa, m.tail) catch obj.panicText("out of memory");
    obj.setResultText(i, t.items);
    obj.setCodeText(i, m.code);
    return obj.ERROR;
}

/// Stops the build when `F` does not match the letters of the slot
/// `name` at the level of the build. A name that is not in the table of
/// the level has no check.
fn check(comptime name: []const u8, comptime F: type) void {
    @setEvalBranchQuota(100_000);
    for (abi.version.slots().public) |slot| {
        const s = slot orelse continue;
        if (!std.mem.eql(u8, s.name, name)) continue;
        if (abi.firstMismatch(F, s.sig, abi.Size)) |at| @compileError(name ++ ": " ++ at ++ " does not match the slot");
        return;
    }
}

/// The C name of a type of a slot, for `dump`.
fn cName(comptime T: type) []const u8 {
    if (T == abi.Size and T != c_int) return "Tcl_Size";
    if (T == abi.UniChar and T != c_int) return "Tcl_UniChar";
    return switch (T) {
        *Obj => "Tcl_Obj *",
        ?*Interp => "Tcl_Interp *",
        [*:0]const u8, [*]const u8 => "const char *",
        c_int => "int",
        i64 => "Tcl_WideInt",
        f64 => "double",
        else => switch (@typeInfo(T)) {
            .optional => |o| cName(@typeInfo(o.child).pointer.child) ++ " *",
            else => @compileError("tclSlot: no C name of " ++ @typeName(T)),
        },
    };
}

/// Writes one line for each entry of `entries` that has a slot at the
/// level of the build, for `zig build api-dump`: the surface, the name
/// of the slot, its C signature, and the core function, separated by
/// tabs. `prefix` names the container of the entries.
pub fn dump(w: anytype, comptime entries: type, comptime prefix: []const u8) !void {
    inline for (comptime std.meta.declarations(entries)) |dn| {
        const e = @field(entries, dn);
        if (@TypeOf(e) != type or !@hasDecl(e, "tcl_c") or e.tcl_c.len == 0) continue;
        if (comptime !inTable(e.tcl_c)) continue;
        const info = @typeInfo(@TypeOf(Slot(e, .{}).f)).@"fn";
        const r = comptime cName(info.return_type.?);
        try w.print("tclslot\t{s}\t{s}{s}{s}(", .{ e.tcl_c, r, if (r[r.len - 1] == '*') "" else " ", e.tcl_c });
        inline for (info.param_types, 0..) |p, i| {
            if (i != 0) try w.writeAll(", ");
            try w.writeAll(comptime cName(p.?));
        }
        try w.print(")\t{s}.{s}: {s}\n", .{ prefix, dn, comptime @import("../model.zig").signature(@TypeOf(e.func)) });
    }
}

fn inTable(comptime name: []const u8) bool {
    @setEvalBranchQuota(100_000);
    for (abi.version.slots().public) |slot| {
        const s = slot orelse continue;
        if (std.mem.eql(u8, s.name, name)) return true;
    }
    return false;
}

test "tclSlot makes the forms of text, enum, and character arguments" {
    const model = @import("../model.zig");
    const Way = enum(c_int) { up, down, _ };
    const core = struct {
        fn turn(w: Way, s: []const u8) bool {
            return w == .down and s.len == 2;
        }
        fn first(s: []const u8) u21 {
            return if (s.len > 0) s[0] else 0;
        }
        fn same(c: u21) u21 {
            return c;
        }
    };
    const turn = tclSlot(model.Fn(core.turn, .{ .doc = "" }), .{});
    try std.testing.expectEqual(@as(c_int, 1), turn(1, "ab"));
    try std.testing.expectEqual(@as(c_int, 0), turn(7, "ab"));
    const first = tclSlot(model.Fn(core.first, .{ .doc = "" }), .{ .len = true });
    try std.testing.expectEqual(@as(abi.UniChar, 'b'), first("bc", 1));
    try std.testing.expectEqual(@as(abi.UniChar, 'x'), first("x", -1));
    try std.testing.expectEqual(@as(abi.UniChar, 0), first("x", 0));
    const same = tclSlot(model.Fn(core.same, .{ .doc = "" }), .{});
    const big: c_int = 0x1F600;
    try std.testing.expectEqual(@as(abi.UniChar, if (abi.version == .@"8.6") 0xF600 else 0x1F600), same(big));
    if (abi.version != .@"8.6") try std.testing.expectEqual(@as(abi.UniChar, 0xFFFD), same(-5));
}
