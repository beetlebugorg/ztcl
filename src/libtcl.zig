//! The exports of libztcl for a library that is built on it, such as the
//! libtk8.6 of ztk (ztk#223). Such a library has ztcl and its own code in
//! one shared object, so a program that links libtcl8.6 and libtk8.6
//! gets one copy of ztcl.
//!
//! `exportAll(first, last)` exports each named slot of the public,
//! internal, and internal platform stubs tables with the name of Tcl, as
//! `src/libztcl.zig` does. A slot gets the function of the first group of
//! `first` that has it, then of `cext/stubs.zig`, then of `last`, then a
//! function that writes the slot name to the standard error and aborts.
//! The groups of `last` give the slots that ztcl does not have yet, so a
//! slot of ztcl comes first when it exists. The library exports its
//! functions outside the tables (such as `Tk_Init`) itself.
//!
//! The module of ztcl has this file only in a build with `-Dcext=true`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
pub const stubs = @import("cext/stubs.zig");
pub const table = @import("cext/table.zig");
pub const app = @import("cext/app.zig");
pub const cext = @import("cext/cext.zig");
pub const obj = @import("cext/obj.zig");
/// The UTF-8 and encoding functions, for the test commands of the suite
/// runner (`tools/build/suite_capi.zig`).
pub const strings = @import("cext/strings.zig");
pub const encoding = @import("cext/encoding.zig");
pub const listcmd = @import("listcmd.zig");
pub const parse = @import("cext/parse.zig");
pub const abi = @import("cext/abi.zig");
pub const hash = @import("cext/hash.zig");
pub const vars = @import("cext/vars.zig");
pub const cmds = @import("cext/cmds.zig");
pub const host = @import("cext/host.zig");
pub const interps = @import("cext/interps.zig");
pub const namespaces = @import("cext/namespaces.zig");
/// The notifier of the C API: `Tcl_DoOneEvent` and its event sources.
pub const notify = @import("cext/notify.zig");
pub const zside = @import("cext/zside.zig");
pub const mem = @import("cext/mem.zig");
pub const threads = @import("cext/threads.zig");
pub const pkgs = @import("cext/pkgs.zig");
pub const chan = @import("cext/chan.zig");

fn missingFn(comptime k: table.Kind, comptime i: usize) *const fn () callconv(.c) noreturn {
    const S = struct {
        fn f() callconv(.c) noreturn {
            const nm = comptime table.name(k, i).?;
            const msg = comptime std.fmt.comptimePrint("libztcl: the program called {s} (slot {d} of the {s} stubs table), which ztcl does not have\n", .{ nm, i, k.label() });
            _ = @import("sys.zig").write(2, msg);
            std.c.abort();
        }
    };
    return &S.f;
}

const kinds = [_]table.Kind{ .public, .internal, .int_plat };

/// True when slot `i` of table `k` has the name of an earlier slot.
fn seen(comptime k: table.Kind, comptime i: usize, comptime nm: []const u8) bool {
    for (kinds) |kk| {
        const n = if (kk == k) i else table.len(kk);
        for (0..n) |j| {
            if (table.name(kk, j)) |o| if (std.mem.eql(u8, o, nm)) return true;
        }
        if (kk == k) return false;
    }
    return false;
}

fn exportTable(comptime k: table.Kind, comptime first: anytype, comptime last: anytype) void {
    @setEvalBranchQuota(8_000_000);
    inline for (0..table.len(k)) |i| {
        const nm = comptime table.name(k, i) orelse continue;
        if (comptime seen(k, i, nm)) continue;
        comptime var found = false;
        inline for (first ++ stubs.groups ++ last) |g| {
            if (!found and @hasDecl(g, nm)) {
                @export(&@field(g, nm), .{ .name = nm });
                found = true;
            }
        }
        if (!found) @export(missingFn(k, i), .{ .name = nm });
    }
}

/// Exports the three tables and the functions of `tcl.h` outside them.
/// The function `nm` of the first group of `first` that has it, or null.
/// A program such as libztk of ztk exports its own bignum functions, so
/// this library leaves their names to it.
fn firstFn(comptime first: anytype, comptime nm: []const u8) ?*const anyopaque {
    inline for (first) |g| if (@hasDecl(g, nm)) return @ptrCast(&@field(g, nm));
    return null;
}

/// `first` and `last` are tuples of structs of `callconv(.c)` functions.
/// A slot gets the function of `first`, then of ztcl, then of `last`.
pub fn exportAll(comptime first: anytype, comptime last: anytype) void {
    exportTable(.public, first, last);
    exportTable(.internal, first, last);
    exportTable(.int_plat, first, last);
    for (.{ "Tcl_MainEx", "Tcl_PkgInitStubsCheck", "Tcl_GetMemoryInfo" }) |nm| {
        @export(&@field(app.extra, nm), .{ .name = nm });
    }
    // Tcl 9 has Tcl_Main as a macro of Tcl_MainEx.
    if (@import("cext/abi.zig").version == .@"8.6") {
        @export(&app.extra.Tcl_Main, .{ .name = "Tcl_Main" });
        // The bignum functions that a _tkinter of 8.6 imports (ztcl#1968).
        const tm = @import("cext/tommath.zig");
        for (tm.names86) |nm| if (comptime firstFn(first, nm) == null) @export(&@field(tm.slots, nm), .{ .name = nm });
    } else {
        // Tcl 9 declares these in tcl.h, outside the stubs table.
        for (.{ "Tcl_InitSubsystems", "Tcl_FindExecutable", "Tcl_SetPanicProc", "Tcl_StaticLibrary" }) |nm| {
            @export(&@field(app.extra9, nm), .{ .name = nm });
        }
        // The bignum functions, with the names of Tcl and of libtommath
        // (ztcl#1363): a _tkinter built with TCL_WITH_EXTERNAL_TOMMATH
        // imports mp_init and the others.
        const tm = @import("cext/tommath.zig");
        for (tm.names) |n| if (n) |nm| {
            // A bignum function of `first` is an export of the caller, and
            // its libtommath name goes to the same function.
            const own = comptime firstFn(first, nm);
            if (own == null) @export(&@field(tm.slots, nm), .{ .name = nm });
            if (std.mem.startsWith(u8, nm, "TclBN_mp_")) @export(own orelse &@field(tm.slots, nm), .{ .name = nm["TclBN_".len..] });
        };
    }
}
