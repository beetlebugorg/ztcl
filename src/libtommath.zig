//! libtommath.dll of libztcl at the API levels 9.0 and 9.1 on Windows
//! (ztcl#1363). A `_tkinter` built with `TCL_WITH_EXTERNAL_TOMMATH`, as
//! the one of python.org with Tcl 9, imports `mp_init` and the other
//! bignum functions from libtommath.dll. Each export of this library has
//! the name of libtommath, such as `mp_init`, and is a jump through the
//! import table to `TclBN_mp_init` of tcl90.dll or tcl91.dll. The jump
//! keeps the arguments and the return of the caller as they are, so this
//! file needs no type of a function. The import uses the name `TclBN_...`
//! because the import library of the Tcl DLL also has the name `mp_init`,
//! the name of the export of this library.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const builtin = @import("builtin");
const names = @import("cext/tommath_names.zig").names;

fn jump(comptime name: []const u8) *const fn () callconv(.naked) noreturn {
    const S = struct {
        fn f() callconv(.naked) noreturn {
            switch (builtin.cpu.arch) {
                .x86_64 => asm volatile ("jmp *__imp_" ++ name ++ "(%%rip)"),
                .aarch64 => asm volatile ("adrp x16, __imp_" ++ name ++ "\nldr x16, [x16, :lo12:__imp_" ++ name ++ "]\nbr x16"),
                else => @compileError("libtommath: no jump for this CPU"),
            }
        }
    };
    return &S.f;
}

comptime {
    for (names) |n| if (n) |nm| {
        const prefix = "TclBN_mp_";
        if (nm.len > prefix.len and std.mem.eql(u8, nm[0..prefix.len], prefix)) @export(jump(nm), .{ .name = nm["TclBN_".len..] });
    };
}

const std = @import("std");
