//! The file attributes of macOS: `-creator`, `-type`, `-hidden`,
//! `-readonly`, and `-rsrclength` of `file attributes`, the Mac types of
//! `glob -types`, and the attributes that `file copy` keeps.
//!
//! Each call works on a descriptor of the file, which the caller opens
//! with `fsroot.openRel`, so a call in a root folder stays below the root.
//! The type and the creator are bytes 0 to 3 and 4 to 7 of the extended
//! attribute `com.apple.FinderInfo`, 32 bytes: a value of less than 4
//! bytes ends with zero bytes, and a read drops them. `-hidden` is the
//! flag UF_HIDDEN of the file and the bit kIsInvisible (0x4000) of the
//! Finder flags, bytes 8 and 9 of FinderInfo, big-endian; a read takes
//! either one. `-readonly` is the flag UF_IMMUTABLE. `-rsrclength` is the
//! size of the extended attribute `com.apple.ResourceFork`; a change can
//! only set it to 0, which removes the resource fork. A folder has
//! `-hidden` and `-readonly` only. These are the values of tclsh 9.1.0
//! on macOS (macOSXFCmd.test).
//!
//! The calls are those of libSystem, which each program of macOS links.
// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");

pub const on = builtin.os.tag == .macos;

const finder_info = "com.apple.FinderInfo";
const resource_fork = "com.apple.ResourceFork";
const uf_immutable: u32 = 0x2;
const uf_hidden: u32 = 0x8000;
const invisible: u16 = 0x4000;
const xattr_nofollow: c_int = 1;
const copyfile_xattr: u32 = 1 << 2;

const c = struct {
    extern "c" fn fgetxattr(fd: c_int, name: [*:0]const u8, value: ?*anyopaque, size: usize, position: u32, options: c_int) isize;
    extern "c" fn fsetxattr(fd: c_int, name: [*:0]const u8, value: *const anyopaque, size: usize, position: u32, options: c_int) c_int;
    extern "c" fn fremovexattr(fd: c_int, name: [*:0]const u8, options: c_int) c_int;
    extern "c" fn fchflags(fd: c_int, flags: u32) c_int;
    extern "c" fn fcopyfile(from: c_int, to: c_int, state: ?*anyopaque, flags: u32) c_int;
    extern "c" fn __error() *c_int;
};

/// The attributes of a file.
pub const Attrs = struct {
    flags: u32,
    finder: [32]u8,
    rsrc: u64,

    pub fn typeOf(a: *const Attrs) []const u8 {
        return trim(a.finder[0..4]);
    }
    pub fn creatorOf(a: *const Attrs) []const u8 {
        return trim(a.finder[4..8]);
    }
    pub fn hidden(a: *const Attrs) bool {
        return a.flags & uf_hidden != 0 or std.mem.readInt(u16, a.finder[8..10], .big) & invisible != 0;
    }
    pub fn readonly(a: *const Attrs) bool {
        return a.flags & uf_immutable != 0;
    }
};

fn trim(b: []const u8) []const u8 {
    return std.mem.trimEnd(u8, b, "\x00");
}

/// The errno of the last call of libSystem that failed.
pub fn errno() c_int {
    return c.__error().*;
}

/// Reads the attributes of the open file `fd`, or gives the errno.
pub fn read(fd: c_int) union(enum) { ok: Attrs, err: c_int } {
    var st: std.c.Stat = undefined;
    if (std.c.fstat(fd, &st) != 0) return .{ .err = errno() };
    var a: Attrs = .{ .flags = st.flags, .finder = @splat(0), .rsrc = 0 };
    _ = c.fgetxattr(fd, finder_info, &a.finder, a.finder.len, 0, 0);
    const n = c.fgetxattr(fd, resource_fork, null, 0, 0, 0);
    if (n > 0) a.rsrc = @intCast(n);
    return .{ .ok = a };
}

/// Writes the FinderInfo of `fd`; all zero bytes remove it, as macOS
/// keeps no empty FinderInfo. Gives 0 or the errno.
fn writeFinder(fd: c_int, f: *const [32]u8) c_int {
    if (std.mem.allEqual(u8, f, 0)) {
        if (c.fremovexattr(fd, finder_info, 0) != 0 and errno() != @intFromEnum(std.c.E.NOATTR)) return errno();
        return 0;
    }
    if (c.fsetxattr(fd, finder_info, f, f.len, 0, 0) != 0) return errno();
    return 0;
}

/// Sets the type (`creator` false) or the creator of `fd` to the bytes
/// `v`, of at most 4. Gives 0 or the errno.
pub fn setCode(fd: c_int, creator: bool, v: []const u8) c_int {
    var a = switch (read(fd)) {
        .ok => |x| x,
        .err => |e| return e,
    };
    const at: usize = if (creator) 4 else 0;
    @memset(a.finder[at .. at + 4], 0);
    @memcpy(a.finder[at .. at + v.len], v);
    return writeFinder(fd, &a.finder);
}

/// Sets or clears the flag UF_HIDDEN and the bit kIsInvisible of `fd`.
pub fn setHidden(fd: c_int, on_: bool) c_int {
    var a = switch (read(fd)) {
        .ok => |x| x,
        .err => |e| return e,
    };
    var ff = std.mem.readInt(u16, a.finder[8..10], .big);
    ff = if (on_) ff | invisible else ff & ~invisible;
    std.mem.writeInt(u16, a.finder[8..10], ff, .big);
    if (c.fchflags(fd, if (on_) a.flags | uf_hidden else a.flags & ~uf_hidden) != 0) return errno();
    return writeFinder(fd, &a.finder);
}

/// Sets or clears the flag UF_IMMUTABLE of `fd`.
pub fn setReadonly(fd: c_int, on_: bool) c_int {
    const a = switch (read(fd)) {
        .ok => |x| x,
        .err => |e| return e,
    };
    if (c.fchflags(fd, if (on_) a.flags | uf_immutable else a.flags & ~uf_immutable) != 0) return errno();
    return 0;
}

/// Removes the resource fork of `fd`.
pub fn clearRsrc(fd: c_int) c_int {
    if (c.fremovexattr(fd, resource_fork, 0) != 0 and errno() != @intFromEnum(std.c.E.NOATTR)) return errno();
    return 0;
}

/// Copies the extended attributes, such as FinderInfo and the resource
/// fork, and the flag UF_HIDDEN of `from` to `to`, as `file copy` of
/// tclsh on macOS. A failure leaves the copy as it is.
pub fn copy(from: c_int, to: c_int) void {
    _ = c.fcopyfile(from, to, null, copyfile_xattr);
    const a = switch (read(from)) {
        .ok => |x| x,
        .err => return,
    };
    if (a.flags & uf_hidden == 0) return;
    const b = switch (read(to)) {
        .ok => |x| x,
        .err => return,
    };
    _ = c.fchflags(to, b.flags | uf_hidden);
}

/// The four bytes of a Mac type in a script, from the characters of `s`
/// below 256; null for more than 4 or for another character.
pub fn code(s: []const u8, out: *[4]u8) ?[]const u8 {
    var n: usize = 0;
    var view = std.unicode.Utf8View.init(s) catch return null;
    var cps = view.iterator();
    while (cps.nextCodepoint()) |cp| {
        if (n == 4 or cp > 0xff) return null;
        out[n] = @intCast(cp);
        n += 1;
    }
    return out[0..n];
}
