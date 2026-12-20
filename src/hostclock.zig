//! The clock of the host that an interpreter has by default (ztcl#2556):
//! `clock` is on in each interpreter, so the library gives it the time
//! of the system when the embedder gives none. The time is the real
//! clock of the system, and the local zone is UTC, so a script does not
//! learn where the host is. A zone name reads the zoneinfo of the
//! system, then the IANA data of the build (`winzone.zig`). An embedder
//! that wants the local zone sets its own host. A
//! build with no system, such as WebAssembly, has no default: its host
//! gives the time.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const Host = @import("clock.zig").Host;
const winzone = @import("winzone.zig");
const procio = @import("procio.zig");

/// True on a target with a clock of the system. UEFI, the target of
/// the enclave core, has none that std.Io reaches.
pub const supported = !builtin.cpu.arch.isWasm() and builtin.os.tag != .freestanding and builtin.os.tag != .uefi;

/// The default host, or null with no clock of the system.
pub const default: ?Host = if (supported) .{
    .now = now,
    .zone = zone,
    .names = if (builtin.os.tag == .windows) .tcl else .data,
} else null;

fn now(_: ?*anyopaque) i64 {
    const t = std.Io.Clock.real.now(procio.io());
    return @intCast(@divFloor(t.toNanoseconds(), 1000));
}

fn zone(_: ?*anyopaque, name: []const u8, a: std.mem.Allocator) ?[]const u8 {
    if (builtin.os.tag == .windows) return winzone.zone(procio.io(), a, name);
    const path = std.fmt.allocPrint(a, "/usr/share/zoneinfo/{s}", .{name}) catch return null;
    defer a.free(path);
    return std.Io.Dir.cwd().readFileAlloc(procio.io(), path, a, .limited(1 << 20)) catch winzone.builtinZone(a, name);
}

test "hostclock: the default host gives a time after 2026" {
    if (!supported) return error.SkipZigTest;
    try std.testing.expect(default.?.now(null) > 1_767_225_600 * std.time.us_per_s);
}
