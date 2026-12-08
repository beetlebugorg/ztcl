//! Big buffers and file maps for the search prototype. Each buffer is an
//! anonymous private map with MADV_HUGEPAGE, so the kernel can back it with
//! 2 MB pages. A file map is read only and shared. The prototype is for
//! Linux only: it calls the system calls of std.os.linux directly.
//!
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const linux = std.os.linux;

/// Maps n items of T, rounded up to 2 MB. The memory is zero.
pub fn alloc(comptime T: type, n: usize) []T {
    const bytes = std.mem.alignForward(usize, @max(n, 1) * @sizeOf(T), 1 << 21);
    const r = linux.mmap(null, bytes, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true, .NORESERVE = true }, -1, 0);
    if (linux.errno(r) != .SUCCESS) @panic("mmap failed");
    const p: [*]u8 = @ptrFromInt(r);
    _ = linux.madvise(p, bytes, linux.MADV.HUGEPAGE);
    return @as([*]T, @ptrCast(@alignCast(p)))[0..n];
}

pub fn free(comptime T: type, s: []T) void {
    const bytes = std.mem.alignForward(usize, @max(s.len, 1) * @sizeOf(T), 1 << 21);
    _ = linux.munmap(@ptrCast(s.ptr), bytes);
}

/// Maps a file read only. The map has 64 more bytes of zero after the
/// end when the file size is not a multiple of the page size; callers
/// that read past the end use a copy with padding in place of this map.
pub fn mapFile(path: [*:0]const u8) []const u8 {
    const fd: i32 = @intCast(linux.open(path, .{ .ACCMODE = .RDONLY }, 0));
    if (fd < 0) @panic("open failed");
    defer _ = linux.close(fd);
    const n: usize = linux.lseek(fd, 0, linux.SEEK.END);
    const r = linux.mmap(null, n, .{ .READ = true }, .{ .TYPE = .SHARED, .POPULATE = true }, fd, 0);
    if (linux.errno(r) != .SUCCESS) @panic("mmap of file failed");
    const p: [*]const u8 = @ptrFromInt(r);
    return p[0..n];
}

pub fn writeFile(path: [*:0]const u8, data: []const u8) void {
    const rc = linux.open(path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o644);
    if (linux.errno(rc) != .SUCCESS) @panic("create failed");
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    var off: usize = 0;
    while (off < data.len) {
        const w = linux.write(fd, data.ptr + off, @min(data.len - off, 1 << 30));
        if (linux.errno(w) != .SUCCESS) @panic("write failed");
        off += w;
    }
}

/// The CPU time of the calling thread, in ns.
pub fn now() u64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.THREAD_CPUTIME_ID, &ts);
    return @as(u64, @intCast(ts.sec)) * 1_000_000_000 + @as(u64, @intCast(ts.nsec));
}

/// The wall clock, in ns.
pub fn wall() u64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(u64, @intCast(ts.sec)) * 1_000_000_000 + @as(u64, @intCast(ts.nsec));
}

/// The peak resident memory of the process (VmHWM), in KB.
pub fn peakKb() u64 {
    var buf: [4096]u8 = undefined;
    const fd: i32 = @intCast(linux.open("/proc/self/status", .{ .ACCMODE = .RDONLY }, 0));
    defer _ = linux.close(fd);
    const n = linux.read(fd, &buf, buf.len);
    const s = buf[0..n];
    const i = std.mem.indexOf(u8, s, "VmHWM:") orelse return 0;
    var j = i + 6;
    while (s[j] == ' ' or s[j] == '\t') j += 1;
    var v: u64 = 0;
    while (s[j] >= '0' and s[j] <= '9') : (j += 1) v = v * 10 + (s[j] - '0');
    return v;
}
