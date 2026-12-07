//! The C ABI of the Tcl release that libztcl exports: 8.6, 9.0, or 9.1
//! (ztcl#1904, `-Dtcl-abi`). The default and the `load` of the runner
//! are 8.6.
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
//! an `int`, a `Tcl_Size`, or a pointer to one of them. A slot of the
//! wrong type reads the wrong bytes of a 64-bit argument, so a build for
//! a release fails when one slot differs.
//!
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const opts = @import("build_options");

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
pub const version: Version = if (@hasDecl(opts, "tcl_abi"))
    std.meta.stringToEnum(Version, opts.tcl_abi) orelse @compileError("bad -Dtcl-abi: " ++ opts.tcl_abi)
else
    .@"8.6";

/// `Tcl_Size`: a length or an index.
pub const Size = version.SizeOf();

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

fn matches(comptime F: type, comptime sig: []const u8, comptime S: type) bool {
    const f = @typeInfo(F).@"fn";
    const fixed = if (std.mem.indexOfScalar(u8, sig, '.')) |i| i else sig.len;
    if (f.param_types.len != fixed - 1) return false;
    if (f.attrs.varargs != (fixed != sig.len)) return false;
    const strict = "izIZ";
    const r = f.return_type orelse return false;
    const rw = want(sig[0], S);
    if (std.mem.indexOfScalar(u8, strict, rw) != null and letter(r, S) != rw) return false;
    if (rw == 'v' and letter(r, S) != 'v') return false;
    inline for (f.param_types, 1..) |pt, i| {
        const w = want(sig[i], S);
        const T = pt orelse return false;
        const got = letter(T, S);
        if (std.mem.indexOfScalar(u8, strict, w) != null and got != w) return false;
        // A Zig `c_int` or `isize` where the C type is another one, such
        // as `unsigned` or `long`, is a fault of the same kind.
        if (w == 'o' and (got == 'z' or got == 'Z')) return false;
    }
    return true;
}

/// The names of the public slots of release `v` whose function in
/// `groups` has other integer types than the headers of `v`.
pub fn mismatches(comptime groups: anytype, comptime v: Version) []const []const u8 {
    @setEvalBranchQuota(2_000_000);
    comptime {
        var out: []const []const u8 = &.{};
        for (v.slots().public) |slot| {
            const s = slot orelse continue;
            for (groups) |g| {
                if (@hasDecl(g, s.name)) {
                    if (!matches(@TypeOf(@field(g, s.name)), s.sig, v.SizeOf())) out = out ++ .{s.name};
                    break;
                }
            }
        }
        return out;
    }
}
