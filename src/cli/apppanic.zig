//! The panic handler of the app runtime (`zig build app-runtime`,
//! ztcl#1389).
//!
//! It writes the message and the address of the panic to standard error
//! and ends the process with SIGABRT. The handler of the standard library
//! also reads the debug sections and prints a stack trace. The app runtime
//! has no debug sections and no unwind tables, so the code of the trace is
//! only size.
//!
//!     panic: MESSAGE
//!     address 0x10a2b3c, image base 0x1000000
//!
//! The system can load the image at another base in each run (macOS and
//! Windows). The address less the image base gives the same place in each
//! run of the same runtime. WebAssembly has no address of the caller, so
//! the second line is absent there.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");

pub const panic = std.debug.FullPanic(call);

/// True after the first panic: a panic in the handler ends the process.
var panicking: std.atomic.Value(bool) = .init(false);

fn call(msg: []const u8, first_addr: ?usize) noreturn {
    @branchHint(.cold);
    const addr = first_addr orelse @returnAddress();
    if (!panicking.swap(true, .seq_cst)) {
        const w = &std.debug.lockStderr(&.{}).file_writer.interface;
        w.writeAll("panic: ") catch {};
        w.writeAll(msg) catch {};
        w.writeAll("\n") catch {};
        if (comptime !builtin.cpu.arch.isWasm()) {
            var buf: [96]u8 = undefined;
            w.writeAll(place(&buf, addr, imageBase())) catch {};
        }
    }
    std.process.abort();
}

/// The line of the address.
fn place(buf: *[96]u8, addr: usize, base: usize) []const u8 {
    return std.fmt.bufPrint(buf, "address 0x{x}, image base 0x{x}\n", .{ addr, base }) catch "";
}

/// The address of the first byte of the program in memory: a symbol of
/// the linker.
fn imageBase() usize {
    const name = switch (builtin.object_format) {
        .macho => "_mh_execute_header",
        .coff => "__ImageBase",
        else => "__ehdr_start",
    };
    return @intFromPtr(@extern(*const u8, .{ .name = name, .visibility = .hidden }));
}
