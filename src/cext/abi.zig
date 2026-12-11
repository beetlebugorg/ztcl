//! The C ABI of the Tcl release that libztcl exports: 8.6, 9.0, or 9.1
//! (ztcl#1904), the level of `-Dtcl-api` (`api.zig`). The default and
//! the `load` of the runner are 8.6.
//!
//! Tcl 9 changed the type of each length and each index from `int` to
//! `Tcl_Size` (`ptrdiff_t`), the layout of `Tcl_Obj`, and the slots of
//! the stubs tables. `Size` is the type of a length here: `c_int` for
//! 8.6, `isize` for 9.x. A function of a slot takes `Size` where the
//! headers of the release take `Tcl_Size`.
//!
//! The check: `tools/cext/stubs.tcl` writes a signature of the integer
//! types of each public slot of each release (`slots*.zig`). `mismatches`
//! compares the type of each Zig function of a slot with it, at compile
//! time: the result, the count of parameters, and each parameter that is
//! an `int`, a `Tcl_Size`, or a pointer to one of them, and gives the
//! first place that differs ("argument 3"). A slot of the wrong type
//! reads the wrong bytes of a 64-bit argument. So a build of 9.0 or 9.1
//! stops with a compile error that lists each such slot
//! (`requireSizes`, ztcl#1364), and at 8.6 a test of `cext.zig` checks
//! the same.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Slot = @import("slots.zig").Slot;

pub const Version = enum {
    @"8.6",
    @"9.0",
    @"9.1",

    pub fn slots(comptime v: Version) type {
        return switch (v) {
            .@"8.6" => @import("slots.zig"),
            .@"9.0" => @import("slots_9_0.zig"),
            .@"9.1" => @import("slots_9_1.zig"),
        };
    }

    pub fn SizeOf(comptime v: Version) type {
        return if (v == .@"8.6") c_int else isize;
    }
};

/// The release of this build.
pub const version: Version = switch (@import("api.zig").level) {
    .v8_6 => .@"8.6",
    .v9_0 => .@"9.0",
    .v9_1 => .@"9.1",
};

/// `Tcl_Size`: a length or an index.
pub const Size = version.SizeOf();

/// `Tcl_UniChar`: 16 bits in Tcl 8.6, an `int` with the whole code point
/// in Tcl 9.
pub const UniChar = if (version == .@"8.6") u16 else c_int;

/// The letter of a Zig type, as in the signatures of `stubs.tcl`.
fn letter(comptime T: type, comptime S: type) u8 {
    if (T == void or T == noreturn) return 'v';
    if (T == c_int and S == c_int) return 'i';
    if (T == c_int) return 'i';
    if (T == isize) return 'z';
    switch (@typeInfo(T)) {
        .pointer => |p| {
            if (p.size == .slice) return 'o';
            if (p.child == c_int) return 'I';
            if (p.child == isize) return 'Z';
        },
        .optional => |o| return switch (@typeInfo(o.child)) {
            .pointer => letter(o.child, S),
            else => 'o',
        },
        else => {},
    }
    return 'o';
}

/// The letter that a signature wants for Size `S`: `z` is `i` in 8.6.
fn want(comptime c: u8, comptime S: type) u8 {
    if (S == c_int) return switch (c) {
        'z' => 'i',
        'Z' => 'I',
        else => c,
    };
    return c;
}

/// The first place where the type of function `F` differs from the
/// signature `sig` of the headers with Size `S`, or null when it has the
/// same integer types: "the result", "argument N" (from 1), "the count
/// of arguments", or "the `...`".
pub fn firstMismatch(comptime F: type, comptime sig: []const u8, comptime S: type) ?[]const u8 {
    const f = @typeInfo(F).@"fn";
    const fixed = if (std.mem.indexOfScalar(u8, sig, '.')) |i| i else sig.len;
    // A variadic slot on x86-64 Windows is a naked entry point of
    // `va.zig` with no parameter types. The tests of `va.zig` check it.
    if (fixed != sig.len and std.meta.activeTag(f.attrs.@"callconv") == .naked) return null;
    if (f.param_types.len != fixed - 1) return "the count of arguments";
    if (f.attrs.varargs != (fixed != sig.len)) return "the `...`";
    const strict = "izIZ";
    const r = f.return_type orelse return "the result";
    const rw = want(sig[0], S);
    if (std.mem.indexOfScalar(u8, strict, rw) != null and letter(r, S) != rw) return "the result";
    if (rw == 'v' and letter(r, S) != 'v') return "the result";
    inline for (f.param_types, 1..) |pt, i| {
        const w = want(sig[i], S);
        const at = std.fmt.comptimePrint("argument {d}", .{i});
        const T = pt orelse return at;
        const got = letter(T, S);
        if (std.mem.indexOfScalar(u8, strict, w) != null and got != w) return at;
        // A Zig `c_int` or `isize` where the C type is another one, such
        // as `unsigned` or `long`, is a fault of the same kind.
        if (w == 'o' and (got == 'z' or got == 'Z')) return at;
    }
    return null;
}

/// The slots of `public` whose function in `groups` has other integer
/// types than its signature with Size `S`, each as "NAME: PLACE".
pub fn check(comptime groups: anytype, comptime public: []const ?Slot, comptime S: type) []const []const u8 {
    @setEvalBranchQuota(2_000_000);
    comptime {
        var out: []const []const u8 = &.{};
        for (public) |slot| {
            const s = slot orelse continue;
            for (groups) |g| {
                if (@hasDecl(g, s.name)) {
                    if (firstMismatch(@TypeOf(@field(g, s.name)), s.sig, S)) |at| out = out ++ .{s.name ++ ": " ++ at};
                    break;
                }
            }
        }
        return out;
    }
}

/// The slots of release `v` whose function in `groups` has other integer
/// types than the headers of `v`, each as "NAME: PLACE".
pub fn mismatches(comptime groups: anytype, comptime v: Version) []const []const u8 {
    return check(groups, &v.slots().public, v.SizeOf());
}

/// A compile error that lists each slot of `mismatches` for the release
/// of this build. The builds of 9.0 and 9.1 call it (ztcl#1364).
pub fn requireSizes(comptime groups: anytype) void {
    comptime {
        const bad = mismatches(groups, version);
        if (bad.len == 0) return;
        var msg: []const u8 = "slots with the integer types of another Tcl release than " ++ @tagName(version) ++ ":";
        for (bad) |b| msg = msg ++ "\n  " ++ b;
        @compileError(msg);
    }
}
