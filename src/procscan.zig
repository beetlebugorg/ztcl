//! The kill of a pipeline with no cgroup (`proc.treeKill`): a scan for
//! the processes below it, in /proc on Linux and with libproc on macOS.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const sys = @import("sys.zig");
const linux = sys.os;
const on_mac = builtin.os.tag == .macos;

/// Reads a small file into `buf`. Gives the text, or null.
pub fn readSmall(dir: i32, name: [*:0]const u8, buf: []u8) ?[]const u8 {
    const rc = linux.openat(dir, name, .{ .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return null;
    const fd: i32 = @intCast(rc);
    defer sys.close(fd);
    var at: usize = 0;
    while (at < buf.len) {
        switch (sys.read(fd, buf[at..])) {
            .n => |n| if (n > 0) {
                at += n;
                continue;
            },
            else => {},
        }
        break;
    }
    return buf[0..at];
}

/// The kill with no cgroup. SIGSTOP stops the group, each program, and
/// each process below them that a scan of /proc finds, until a scan
/// finds no new process. Then each one gets SIGKILL. A process whose
/// parent ended before the scan is no longer below the pipeline, so
/// this kill does not find it.
pub fn killScan(pgid: i32, pids: []const i32) void {
    const pa = std.heap.page_allocator;
    var found: std.ArrayList(i32) = .empty;
    defer found.deinit(pa);
    found.appendSlice(pa, pids) catch {};
    if (pgid > 0) _ = linux.kill(-pgid, linux.SIG.STOP);
    for (pids) |p| _ = linux.kill(p, linux.SIG.STOP);
    var round: usize = 0;
    while (round < 64) : (round += 1) {
        const before = found.items.len;
        scanChildren(pa, &found);
        if (found.items.len == before) break;
    }
    for (found.items) |p| _ = linux.kill(p, linux.SIG.KILL);
}

extern "c" fn proc_listchildpids(ppid: c_int, buffer: ?*anyopaque, buffersize: c_int) c_int;

/// Adds each child of each process in `found` that is not in it yet, and
/// stops it: `proc_listchildpids` of libproc on macOS.
fn scanChildrenMac(pa: std.mem.Allocator, found: *std.ArrayList(i32)) void {
    var k: usize = 0;
    while (k < found.items.len) : (k += 1) {
        var kids: [512]c_int = undefined;
        const n = proc_listchildpids(found.items[k], &kids, @intCast(@sizeOf(@TypeOf(kids))));
        if (n <= 0) continue;
        for (kids[0..@min(@as(usize, @intCast(n)), kids.len)]) |pid| {
            if (pid <= 0 or std.mem.indexOfScalar(i32, found.items, pid) != null) continue;
            _ = linux.kill(pid, linux.SIG.STOP);
            found.append(pa, pid) catch return;
        }
    }
}

/// Adds each process of /proc whose parent is in `found`, and stops it.
fn scanChildren(pa: std.mem.Allocator, found: *std.ArrayList(i32)) void {
    if (comptime on_mac) return scanChildrenMac(pa, found);
    const rc = sys.calls.open("/proc", .{ .DIRECTORY = true, .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return;
    const fd: i32 = @intCast(rc);
    defer sys.close(fd);
    var buf: [8192]u8 align(8) = undefined;
    while (true) {
        const n = linux.getdents64(fd, &buf, buf.len);
        if (linux.errno(n) != .SUCCESS or n == 0) break;
        var off: usize = 0;
        while (off < n) {
            const reclen = std.mem.readInt(u16, buf[off + 16 ..][0..2], .little);
            const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&buf[off + 19])), 0);
            off += reclen;
            const pid = std.fmt.parseInt(i32, name, 10) catch continue;
            if (std.mem.indexOfScalar(i32, found.items, pid) != null) continue;
            var sb: [512]u8 = undefined;
            var path: [32:0]u8 = undefined;
            const z = std.fmt.bufPrintSentinel(&path, "/proc/{d}/stat", .{pid}, 0) catch continue;
            const text = readSmall(linux.AT.FDCWD, z, &sb) orelse continue;
            // The name of the program is in parentheses and can have
            // spaces, so the fields start after the last `)`.
            const close = std.mem.lastIndexOfScalar(u8, text, ')') orelse continue;
            var fields = std.mem.tokenizeScalar(u8, text[close + 1 ..], ' ');
            _ = fields.next();
            const ppid = std.fmt.parseInt(i32, fields.next() orelse continue, 10) catch continue;
            if (std.mem.indexOfScalar(i32, found.items, ppid) == null) continue;
            _ = linux.kill(pid, linux.SIG.STOP);
            found.append(pa, pid) catch return;
        }
    }
}
