//! The system calls that every Linux has, under the names of
//! `std.os.linux`. On x86_64, `std.os.linux` makes the old calls open,
//! poll, access, readlink, dup2, fork, and rmdir, which aarch64 lacks.
//! The seccomp filter of Android lets an app make only the calls of
//! bionic, which uses openat, ppoll, faccessat, readlinkat, dup3, clone,
//! and unlinkat, so an old call ends the app there with SIGSYS
//! (lookout-marine#133, #2663). These forms give the same results on
//! each Linux.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const linux = std.os.linux;

pub fn open(path: [*:0]const u8, flags: linux.O, perm: linux.mode_t) usize {
    return linux.openat(linux.AT.FDCWD, path, flags, perm);
}

/// A negative timeout has no end, as for poll.
pub fn poll(fds: [*]linux.pollfd, n: linux.nfds_t, timeout: i32) usize {
    var ts: linux.timespec = .{ .sec = @divTrunc(timeout, 1000), .nsec = @rem(timeout, 1000) * 1_000_000 };
    return linux.ppoll(fds, n, if (timeout >= 0) &ts else null, null);
}

pub fn access(path: [*:0]const u8, mode: linux.mode_t) usize {
    return linux.faccessat(linux.AT.FDCWD, path, mode, 0);
}

pub fn readlink(noalias path: [*:0]const u8, noalias buf: [*]u8, len: usize) usize {
    return linux.readlinkat(linux.AT.FDCWD, path, buf, len);
}

/// dup3 refuses the same descriptor twice, and dup2 then gives it back.
pub fn dup2(old: linux.fd_t, new: linux.fd_t) usize {
    if (old == new) {
        const rc = linux.fcntl(old, linux.F.GETFD, 0);
        if (linux.errno(rc) != .SUCCESS) return rc;
        return @intCast(new);
    }
    return linux.dup3(old, new, 0);
}

pub fn fork() usize {
    return linux.syscall2(.clone, @backingInt(linux.SIG.CHLD), 0);
}

pub fn rmdir(path: [*:0]const u8) usize {
    return linux.unlinkat(linux.AT.FDCWD, path, linux.AT.REMOVEDIR);
}

test "the calls that every Linux has give the results of the old ones" {
    if (@import("builtin").os.tag != .linux) return error.SkipZigTest;
    const fd = open("/dev/null", .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(fd));
    defer _ = linux.close(@intCast(fd));
    try std.testing.expectEqual(linux.E.NOENT, linux.errno(open("/no/such/file", .{}, 0)));
    var p = [1]linux.pollfd{.{ .fd = @intCast(fd), .events = linux.POLL.OUT, .revents = 0 }};
    try std.testing.expectEqual(@as(usize, 1), poll(&p, 1, 0));
    try std.testing.expectEqual(@as(usize, 0), poll(&p, 0, 5));
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(access("/dev/null", linux.R_OK)));
    var buf: [64]u8 = undefined;
    const n = readlink("/proc/self/fd/0", &buf, buf.len);
    try std.testing.expect(linux.errno(n) == .SUCCESS or linux.errno(n) == .NOENT);
    try std.testing.expectEqual(@as(usize, @intCast(fd)), dup2(@intCast(fd), @intCast(fd)));
    try std.testing.expectEqual(linux.E.BADF, linux.errno(dup2(9999, 9999)));
}
