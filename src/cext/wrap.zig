//! The adapter `tclSlot`: it makes a slot of the stubs table of the Tcl
//! C API from an entry of an API model (`model.zig`), at compile time.
//! See docs/dev/api-layers.md.
//!
//! The core function of the entry takes Zig values and gives a result or
//! an error, such as `scalar.wideOf(v: Value) Fault!i64`. `tclSlot` reads
//! its type with `@typeInfo` and gives the C function of the slot:
//!
//!   int Slot(Tcl_Interp *interp, ARGS..., RESULT *out)
//!
//! The type of each argument and of the result picks its conversion:
//!
//!   core     C
//!   Value    Tcl_Obj *  (an int, a double, or the text of the object)
//!   isize    Tcl_Size   (int in Tcl 8.6; a result out of range clamps)
//!   i64      Tcl_WideInt
//!   i32      int
//!   bool     int
//!   f64      double
//!
//! An error sets the result of the interpreter and the error code from
//! the message function of the entry, with the text of the first object,
//! and gives TCL_ERROR. A null `out` gets nothing. `keep` can give the
//! object a new internal form after a call that worked, as Tcl does when
//! it reads a number from text.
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

/// The C type of a core type.
fn CType(comptime T: type) type {
    return switch (T) {
        Value => *Obj,
        isize => abi.Size,
        i32, bool => c_int,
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

fn toCore(comptime T: type, c: CType(T)) T {
    return if (T == Value) valueOf(c) else c;
}

fn toC(comptime T: type, v: T) CType(T) {
    return switch (T) {
        bool => @intFromBool(v),
        isize => std.math.cast(abi.Size, v) orelse if (v < 0) std.math.minInt(abi.Size) else std.math.maxInt(abi.Size),
        else => v,
    };
}

fn Result(comptime F: type) type {
    return @typeInfo(@typeInfo(F).@"fn".return_type.?).error_union.payload;
}

fn Arg(comptime F: type, comptime i: usize) type {
    return CType(@typeInfo(F).@"fn".param_types[i].?);
}

/// The options of a slot: `keep` gets the first object and the result
/// of a call that worked.
pub fn Options(comptime entry: type) type {
    return struct { keep: ?fn (*Obj, Result(@TypeOf(entry.func))) void = null };
}

/// The C function of the slot of `entry`.
pub fn tclSlot(comptime entry: type, comptime o: Options(entry)) @TypeOf(Slot(entry, o).f) {
    const f = Slot(entry, o).f;
    comptime check(entry.tcl_c, @TypeOf(f));
    return f;
}

fn Slot(comptime entry: type, comptime o: Options(entry)) type {
    const F = @TypeOf(entry.func);
    const Out = ?*CType(Result(F));
    return switch (@typeInfo(F).@"fn".param_types.len) {
        1 => struct {
            fn f(ip: ?*Interp, a: Arg(F, 0), out: Out) callconv(.c) c_int {
                return call(entry, o, ip, .{a}, out);
            }
        },
        2 => struct {
            fn f(ip: ?*Interp, a: Arg(F, 0), b: Arg(F, 1), out: Out) callconv(.c) c_int {
                return call(entry, o, ip, .{ a, b }, out);
            }
        },
        else => @compileError("add the form for this count of arguments"),
    };
}

fn call(comptime entry: type, comptime o: anytype, ip: ?*Interp, cargs: anytype, out: anytype) c_int {
    const F = @TypeOf(entry.func);
    var args: std.meta.ArgsTuple(F) = undefined;
    inline for (&args, cargs) |*a, c| a.* = toCore(@TypeOf(a.*), c);
    const r = @call(.auto, entry.func, args) catch |e| return fail(ip, entry.errors(e, obj.text(cargs[0])));
    if (o.keep) |k| k(cargs[0], r);
    if (out) |p| p.* = toC(Result(F), r);
    return obj.OK;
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
