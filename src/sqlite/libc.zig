//! The C functions that the SQLite object needs from outside, for a
//! build with no C library: `nm -u` of the object lists `malloc`,
//! `realloc`, `free`, `memcpy`, `memmove`, `memset`, `memcmp`, `bcmp`,
//! `memchr`, `strlen`, `strcmp`, `strncmp`, `strchr`, `strrchr`,
//! `strspn`, `strcspn`, `sqlite3_os_init`, and `sqlite3_os_end`. The
//! compiler runtime of Zig has `memcpy`, `memmove`, `memset`, `memcmp`,
//! and `bcmp`. This file has the others.
//!
//! A build that links a C library (macOS, a phone, `-Dcext`) uses the
//! functions of that library, so this file then exports only the two
//! functions of the OS layer. `malloc` and the others go to the allocator
//! of `alloc.zig`, but SQLite calls them only before
//! `SQLITE_CONFIG_MALLOC`, which `sqlite.zig` sets first.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const c = @import("c.zig");
const alloc = @import("alloc.zig");
const vfs = @import("vfs.zig");

const provide = !builtin.link_libc;

comptime {
    @export(&osInit, .{ .name = "sqlite3_os_init" });
    @export(&osEnd, .{ .name = "sqlite3_os_end" });
    if (provide) {
        @export(&malloc, .{ .name = "malloc" });
        @export(&realloc, .{ .name = "realloc" });
        @export(&free, .{ .name = "free" });
        @export(&memchr, .{ .name = "memchr", .linkage = .weak });
        @export(&strlen, .{ .name = "strlen", .linkage = .weak });
        @export(&strcmp, .{ .name = "strcmp", .linkage = .weak });
        @export(&strncmp, .{ .name = "strncmp", .linkage = .weak });
        @export(&strchr, .{ .name = "strchr", .linkage = .weak });
        @export(&strrchr, .{ .name = "strrchr", .linkage = .weak });
        @export(&strspn, .{ .name = "strspn", .linkage = .weak });
        @export(&strcspn, .{ .name = "strcspn", .linkage = .weak });
    }
}

/// The OS layer of SQLite with `SQLITE_OS_OTHER`: the VFS of ztcl.
fn osInit() callconv(.c) c_int {
    return c.sqlite3_vfs_register(&vfs.vfs, 1);
}

fn osEnd() callconv(.c) c_int {
    return c.OK;
}

fn malloc(n: usize) callconv(.c) ?*anyopaque {
    if (n > std.math.maxInt(c_int)) return null;
    return alloc.malloc(@intCast(n));
}

fn realloc(p: ?*anyopaque, n: usize) callconv(.c) ?*anyopaque {
    if (n > std.math.maxInt(c_int)) return null;
    return alloc.realloc(p, @intCast(n));
}

fn free(p: ?*anyopaque) callconv(.c) void {
    alloc.free(p);
}

fn memchr(s: ?*const anyopaque, ch: c_int, n: usize) callconv(.c) ?*anyopaque {
    const p: [*]const u8 = @ptrCast(s orelse return null);
    const i = std.mem.indexOfScalar(u8, p[0..n], @truncate(@as(c_uint, @bitCast(ch)))) orelse return null;
    return @constCast(p + i);
}

fn strlen(s: [*:0]const u8) callconv(.c) usize {
    return std.mem.len(s);
}

fn strcmp(a: [*:0]const u8, b: [*:0]const u8) callconv(.c) c_int {
    var i: usize = 0;
    while (a[i] != 0 and a[i] == b[i]) i += 1;
    return @as(c_int, a[i]) - @as(c_int, b[i]);
}

fn strncmp(a: [*:0]const u8, b: [*:0]const u8, n: usize) callconv(.c) c_int {
    var i: usize = 0;
    while (i < n) : (i += 1) {
        if (a[i] != b[i] or a[i] == 0) return @as(c_int, a[i]) - @as(c_int, b[i]);
    }
    return 0;
}

fn strchr(s: [*:0]const u8, ch: c_int) callconv(.c) ?[*:0]u8 {
    const need: u8 = @truncate(@as(c_uint, @bitCast(ch)));
    var i: usize = 0;
    while (true) : (i += 1) {
        if (s[i] == need) return @constCast(s + i);
        if (s[i] == 0) return null;
    }
}

fn strrchr(s: [*:0]const u8, ch: c_int) callconv(.c) ?[*:0]u8 {
    const need: u8 = @truncate(@as(c_uint, @bitCast(ch)));
    var last: ?[*:0]u8 = null;
    var i: usize = 0;
    while (true) : (i += 1) {
        if (s[i] == need) last = @constCast(s + i);
        if (s[i] == 0) return last;
    }
}

fn strspn(s: [*:0]const u8, set: [*:0]const u8) callconv(.c) usize {
    const accept = std.mem.span(set);
    var i: usize = 0;
    while (s[i] != 0 and std.mem.indexOfScalar(u8, accept, s[i]) != null) i += 1;
    return i;
}

fn strcspn(s: [*:0]const u8, set: [*:0]const u8) callconv(.c) usize {
    const reject = std.mem.span(set);
    var i: usize = 0;
    while (s[i] != 0 and std.mem.indexOfScalar(u8, reject, s[i]) == null) i += 1;
    return i;
}

test "the string functions follow C" {
    try std.testing.expectEqual(@as(usize, 3), strlen("abc"));
    try std.testing.expect(strcmp("abc", "abd") < 0);
    try std.testing.expect(strcmp("abc", "abc") == 0);
    try std.testing.expect(strcmp("ab", "abc") < 0);
    try std.testing.expect(strncmp("abcx", "abcy", 3) == 0);
    try std.testing.expect(strncmp("ab", "abc", 3) < 0);
    const t: [*:0]const u8 = "abc";
    try std.testing.expectEqual(@intFromPtr(t) + 2, @intFromPtr(strchr(t, 'c').?));
    try std.testing.expect(strchr(t, 'z') == null);
    try std.testing.expectEqual(@intFromPtr(t) + 3, @intFromPtr(strchr(t, 0).?));
    try std.testing.expectEqual(@as(usize, 2), strspn("aab", "a"));
    try std.testing.expectEqual(@as(usize, 2), strcspn("abc", "c"));
    const s: [*:0]const u8 = "a/b/c";
    try std.testing.expectEqual(@intFromPtr(s) + 3, @intFromPtr(strrchr(s, '/').?));
}
