//! The folder jail of the optional `file` and channel commands.
//!
//! The embedder gives one root folder. A script sees it as `/`. A path
//! is normalized as text, and a `..` above the root is an error. Each
//! open then uses `openat2` with RESOLVE_BENEATH, RESOLVE_NO_SYMLINKS,
//! and RESOLVE_NO_MAGICLINKS, so the kernel refuses a symlink or an
//! escape in any component, also when another process changes the tree.
//! A kernel with no `openat2` gives an error, so the check fails closed.
//! macOS has no `openat2`. There each open walks the path from the root
//! descriptor, one name at a time, with O_NOFOLLOW, and no system call
//! gets a path of more than one name. macOS refuses O_NOFOLLOW together
//! with O_NOFOLLOW_ANY (EINVAL), and for one name they are equal. A folder
//! that another process swaps for a symlink gives ELOOP or ENOTDIR.
//!
//! One limit needs a process outside the sandbox with write access to the
//! root. If that process moves a folder out of the root after the walk
//! opens it, the next name of the walk resolves in the moved folder.
//! Other operations run on a descriptor of the parent folder, on the
//! last name, with no symlink followed. `fsroot_windows.zig` has the
//! Windows form.
//!
//! `file mkdir` looks at each folder of its path (`Descent`, ztcl#2649).
//! It first opens the folder above the last name from the root. When that
//! fails, for example because two folders are not there, it goes down from
//! the root one name at a time and holds the folder that it is in. Each
//! step opens one name with the rules of an open of a whole path, so a
//! symlink gives an error at each step, also when it takes the place of a
//! folder during the walk. This walk only looks. Each new folder goes into
//! a parent that was opened from the root right before, with at most the
//! look at the new name in between, so the time of the limit above does not
//! grow with the walk.
//!
//! Read-only folders (`setReadOnly`, `--read-only` of the `ztcl` program): the
//! jail has no root, and a list of host folders, such as /proc and /sys,
//! keeps the host paths. Each folder is a descriptor. A path below one
//! opens with `openat2` from that descriptor with RESOLVE_BENEATH and
//! RESOLVE_NO_MAGICLINKS, so a symlink inside the folder works, and a
//! symlink out of it, `..`, or a magic link such as /proc/self/root is
//! refused by the kernel. macOS walks with no symlink, as in the jail.
//! Each open for a write, each call that needs a parent folder (a
//! delete, a rename, a new folder or link), and each path outside the
//! list give EACCES.
//!
//! A folder of the list follows its path, not the folder that the path
//! named at the start. A file system that is mounted on the path later
//! (a USB drive, a late NAS mount), or a folder that a rename replaces,
//! is seen as in tclsh. Each use of a folder first stats its canonical
//! path with no symlink followed (`fresh`). The device, the inode, and
//! the mount id tell whether the folder is still the held one. When it
//! is not, the path opens again with `openat2` and RESOLVE_NO_SYMLINKS
//! (macOS: a walk from `/` with O_NOFOLLOW), so no part of the path may
//! be a symlink. If that open fails, the held folder stays: the check
//! fails closed. The limit: a process outside with write access to a
//! parent of the path can put another folder at that path.
//!
//! Writable folders (`setFolders`, `--write` of the `ztcl` program) go in
//! the same list. A path below one has the rules of the jail: `openat2`
//! with RESOLVE_BENEATH and no symlink, so a write stays below the
//! folder. The longest folder of a path decides, so a writable folder
//! can be inside a read-only folder. A read-only folder inside a
//! writable folder is refused: a rename of its parent would move it. The
//! writable folder itself has no parent, so a delete or a rename of it
//! gives EACCES. The current folder starts as the current folder of the
//! process when a folder of the list holds it, else `/`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const interp = @import("interp/interp.zig");
const Interp = interp.Interp;
const Error = interp.Error;
const sys = @import("sys.zig");
const linux = sys.os;

const on_mac = builtin.os.tag.isDarwin();
// The seccomp filter of an Android app kills the process at openat2, so
// Android opens a path below the root one name at a time, as macOS does.
const on_android = builtin.abi.isAndroid();
const on_win = builtin.os.tag == .windows;
const win = @import("fsroot_windows.zig");
const on_wasi = builtin.os.tag == .wasi;
/// A system with no files of its own: only the root of `memfs.zig`.
const on_free = builtin.os.tag == .freestanding;
/// The root in memory of `memfs.zig`, on each system: a descriptor from
/// `memfs.fd_base`.
const memfs = @import("memfs.zig");
fn inMem(it: *const Interp) bool {
    return !it.fs.host and memfs.isMem(it.fs.fd);
}
/// The command component of WASI 0.3.2 uses `fsroot_wasi3.zig`.
const wfs = if (sys.wasi_p3) @import("fsroot_wasi3.zig") else @import("fsroot_wasi.zig");
/// ARM64 Windows stays off until its tests can run.
pub const supported = builtin.os.tag == .linux or on_mac or on_win or on_wasi;
/// The targets with the file commands: the targets of `supported`, and
/// wasm32-freestanding, with the root of `memfs.zig` only.
pub const files = supported or (on_free and @import("sys.zig").memfs_on);

// A descriptor of a folder for lookups only: O_EXEC of macOS, which
// `std.c.O` does not name, or O_PATH of Linux.
const o_exec: u32 = if (on_mac) 0x40000000 else @bitCast(linux.O{ .PATH = true });

const resolve_flags: u64 = 2 | 4 | 8; // NO_MAGICLINKS, NO_SYMLINKS, BENEATH
const ro_resolve: u64 = 2 | 8; // NO_MAGICLINKS, BENEATH
/// The targets of the read-only folders: Linux and macOS.
const ro_ok = supported and !on_win and !on_wasi;
const statx_mask = linux.STATX.BASIC_STATS;
const OpenHow = extern struct { flags: u64, mode: u64, resolve: u64 };

pub const State = struct {
    /// The descriptor of the root, or -1.
    fd: i32 = -1,
    /// The current folder, relative to the root, with no leading `/`.
    cwd: []const u8 = "",
    /// The host path of the root. `exec` uses it to find a program
    /// that a script names with a path.
    path: []const u8 = "",
    /// The real path of the root on Windows, for the second check.
    final: []const u16 = &.{},
    /// Host mode: real paths of the host, with no root and no jail, as in
    /// tclsh. `cwd` is then an absolute path of the host.
    host: bool = false,
    /// libztcl only: in host mode `cd` also moves the folder of the
    /// process, as in Tcl, so the path slots of C (Tcl_FSGetCwd, a
    /// relative path of Tcl_FSStat) see it (ztcl#1635).
    process: bool = false,
    /// The read-only folders, longest name first, or none. With a list
    /// there is no root: `fd` is -1 and `host` is false.
    ro: []const Mount = &.{},
    /// Windows only: the paths of the root follow the rules of Windows
    /// (`setWindowsPaths`). The root is one drive, `drive`.
    win_paths: bool = false,
    /// The drive letter of the real root folder on Windows (`C`), or 0
    /// for a root on a share.
    drive: u8 = 0,
};

/// On Windows, turns the path rules of Windows of the root on or off.
/// `setRoot` turns them on. With them, as in tclsh: `\` is a separator,
/// the root is the drive of the real root folder (`C:/a` is `/a`), `c:a`
/// counts from the current folder, and `//?/C:/a` is `C:/a`. Another
/// drive, a UNC path, or a device path (`//./COM1`) is outside the root,
/// as `..` above it is. Off, the root has the paths of POSIX.
pub fn setWindowsPaths(it: *Interp, on: bool) void {
    it.fs.win_paths = on and on_win;
}

/// The path of the root that `path` names under the rules of Windows,
/// with `/` separators and no drive: `/a` for `C:/a`, `a` for `c:a`.
/// Gives null for a path outside the root.
fn winInput(it: *Interp, path_in: []const u8) Error!?[]const u8 {
    const path = try it.alloc().dupe(u8, path_in);
    std.mem.replaceScalar(u8, path, '\\', '/');
    var p: []const u8 = path;
    // `//?/` gives the path after it with no change of the names, and
    // `//./` a device: only a drive path after `//?/` can be in the root.
    if (std.mem.startsWith(u8, p, "//?/")) {
        p = p[4..];
        if (!(p.len >= 2 and p[1] == ':')) return null;
        return drivePart(it, p);
    }
    // Win32 drops the dots and spaces at the end of each name of a path
    // with no `//?/`: `a./b. ` is `a/b`, the same file (winFCmd-19.7).
    p = dropNameEnds(path);
    if (std.mem.startsWith(u8, p, "///")) {
        // Three slashes or more name no share: `///a` is `/a`, as in Tcl.
        const k = std.mem.indexOfNone(u8, p, "/") orelse p.len;
        p = p[k - 1 ..];
    } else if (std.mem.startsWith(u8, p, "//")) {
        // A UNC path or a device path.
        return null;
    }
    return drivePart(it, p);
}

/// The path of the root for a path with an optional drive: null for
/// another drive.
fn drivePart(it: *Interp, p: []const u8) ?[]const u8 {
    if (p.len >= 2 and p[1] == ':') {
        if (!std.ascii.isAlphabetic(p[0])) return null;
        if (it.fs.drive == 0 or std.ascii.toUpper(p[0]) != it.fs.drive) return null;
        return p[2..];
    }
    return p;
}

/// Drops the dots and spaces at the end of each name between `/`, in
/// place, as Win32 does, and gives the shorter path. `.`, `..`, and a
/// name of only dots and spaces stay.
fn dropNameEnds(path: []u8) []u8 {
    var out: usize = 0;
    var i: usize = 0;
    while (i < path.len) {
        const end = std.mem.indexOfScalarPos(u8, path, i, '/') orelse path.len;
        const name = path[i..end];
        const keep = if (std.mem.indexOfNone(u8, name, ". ") == null) name.len else std.mem.trimEnd(u8, name, ". ").len;
        std.mem.copyForwards(u8, path[out..], name[0..keep]);
        out += keep;
        if (end < path.len) {
            path[out] = '/';
            out += 1;
        }
        i = end + 1;
    }
    return path[0..out];
}

test "dropNameEnds drops the dots and spaces at the end of each name, as Win32" {
    var buf = "C:/a. /b.../.././c . ./.../".*;
    try std.testing.expectEqualStrings("C:/a/b/.././c/.../", dropNameEnds(&buf));
}

/// A folder of the list: its host path with no leading `/`, its
/// descriptor, and true for a writable folder.
/// `path` is the canonical host path (empty when it is unknown), and
/// `dev`, `ino`, and `mnt` are the identity of the held folder.
pub const Mount = struct {
    name: []const u8,
    fd: i32,
    write: bool = false,
    path: []const u8 = "",
    dev: u64 = 0,
    ino: u64 = 0,
    mnt: u64 = 0,
};

const Ident = struct { dev: u64, ino: u64, mnt: u64 };

/// The identity of a folder, from a descriptor (`path` empty) or from a
/// path with no symlink followed.
fn identOf(dir: i32, path: [*:0]const u8) ?Ident {
    if (comptime !ro_ok) return null;
    const empty = path[0] == 0;
    if (comptime on_mac) {
        var st: std.c.Stat = undefined;
        const rc = if (empty) linux.statFd(dir, &st) else linux.statAt(dir, path, &st);
        if (linux.errno(rc) != .SUCCESS) return null;
        return .{ .dev = @as(u32, @bitCast(@as(i32, @intCast(st.dev)))), .ino = st.ino, .mnt = 0 };
    }
    var st: linux.Statx = undefined;
    const want: linux.STATX = @bitCast(@as(u32, @bitCast(statx_mask)) | @as(u32, @bitCast(linux.STATX{ .MNT_ID = true })));
    const rc = linux.statx(dir, path, if (empty) 0x1000 else 0x100, want, &st);
    if (linux.errno(rc) != .SUCCESS) return null;
    return .{
        .dev = (@as(u64, st.dev_major) << 32) | st.dev_minor,
        .ino = st.ino,
        .mnt = if (st.mask.MNT_ID) st.mnt_id else 0,
    };
}

/// The canonical host path of a descriptor, or null.
fn heldPath(a: std.mem.Allocator, fd: i32) ?[]const u8 {
    if (comptime !ro_ok) return null;
    var buf: [4096]u8 = undefined;
    if (comptime on_mac) {
        if (linux.errno(linux.fcntl(fd, linux.F.GETPATH, @intFromPtr(&buf))) != .SUCCESS) return null;
        const n = std.mem.indexOfScalar(u8, &buf, 0) orelse return null;
        if (n == 0 or buf[0] != '/') return null;
        return a.dupe(u8, buf[0..n]) catch null;
    }
    var link: [40]u8 = undefined;
    const l = std.fmt.bufPrintSentinel(&link, "/proc/self/fd/{d}", .{fd}, 0) catch return null;
    const n = linux.readlink(l, &buf, buf.len);
    if (linux.errno(n) != .SUCCESS or n == 0 or buf[0] != '/') return null;
    return a.dupe(u8, buf[0..n]) catch null;
}

/// Opens a folder by its absolute path with no symlink in any part.
fn reopen(path: [:0]const u8) ?i32 {
    if (comptime on_mac or on_android) {
        const root = linux.openat(linux.AT.FDCWD, "/", searchFlags(), 0);
        if (linux.errno(root) != .SUCCESS) return null;
        defer _ = linux.close(@intCast(root));
        return switch (walk(@intCast(root), std.mem.trimStart(u8, path, "/"), .{ .directory = true, .path_only = true }, 0)) {
            .fd => |fd| fd,
            .err => null,
        };
    }
    const f: linux.O = .{ .DIRECTORY = true, .CLOEXEC = true, .PATH = true };
    var how: OpenHow = .{ .flags = @as(u32, @bitCast(f)), .mode = 0, .resolve = 2 | 4 };
    const rc = linux.syscall4(.openat2, @as(usize, @bitCast(@as(isize, linux.AT.FDCWD))), @intFromPtr(path.ptr), @intFromPtr(&how), @sizeOf(OpenHow));
    if (linux.errno(rc) != .SUCCESS) return null;
    return @intCast(rc);
}

/// Makes the folder follow its path: when the folder at the canonical
/// path is not the held one, the held descriptor gives way to a new one.
/// A path that fails to open again keeps the held folder.
fn fresh(m: *Mount) void {
    if (comptime !ro_ok) return;
    if (m.path.len == 0 or m.path.len >= 4096) return;
    var buf: [4096]u8 = undefined;
    @memcpy(buf[0..m.path.len], m.path);
    buf[m.path.len] = 0;
    const z: [:0]const u8 = buf[0..m.path.len :0];
    const now = identOf(linux.AT.FDCWD, z.ptr) orelse return;
    if (now.dev == m.dev and now.ino == m.ino and now.mnt == m.mnt) return;
    const fd = reopen(z) orelse return;
    const id = identOf(fd, "") orelse {
        _ = linux.close(fd);
        return;
    };
    // dup3 puts the new folder on the old number in one step. The
    // number is never free, so a thread that copies the list at this
    // time (`dupMounts`) gets the old folder or the new one, never a
    // file that another open took the number for.
    const rc = linux.dup3(fd, m.fd, @as(u32, @bitCast(linux.O{ .CLOEXEC = true })));
    _ = linux.close(fd);
    if (linux.errno(rc) != .SUCCESS) return;
    m.dev = id.dev;
    m.ino = id.ino;
    m.mnt = id.mnt;
}

/// Turns on host mode: the file commands use the real paths of the host
/// and follow symlinks, as tclsh does. The current folder starts as the
/// current folder of the process. The `ztcl` and `ztk` programs call it
/// by default, and an embedder only by choice. WASI has only the folders
/// that the runtime opens, so it has no host mode.
pub fn setHost(it: *Interp) !void {
    if (comptime on_wasi or !supported) return error.BadRoot;
    it.fs.cwd = try processCwd(it.alloc());
    it.fs.host = true;
}

/// The current folder of the process, in the form of `normal` in host mode.
/// Moves the folder of the process to the host path `path`, for `cd` of
/// an interp with `process` (libztcl). Tcl does the same in `cd`
/// (TclpObjChdir of tclUnixFCmd.c and tclWinFCmd.c).
pub fn chdirProcess(it: *Interp, path: []const u8) Error!void {
    if (comptime on_wasi or !supported) return;
    const a = it.alloc();
    if (comptime on_win) {
        const w = std.unicode.utf8ToUtf16LeAllocZ(a, path) catch return it.fail("couldn't change working directory to \"{s}\": invalid argument", .{path});
        if (SetCurrentDirectoryW(w.ptr) == 0) return it.fail("couldn't change working directory to \"{s}\": permission denied", .{path});
        return;
    }
    const z = try a.dupeSentinel(u8, path, 0);
    const rc: isize = if (comptime on_mac or builtin.link_libc) std.c.chdir(z) else @bitCast(linux.chdir(z));
    if (rc != 0) return it.fail("couldn't change working directory to \"{s}\": permission denied", .{path});
}

/// With `process`, the current folder is the folder of the process: a
/// `cd` of another interp or Tcl_FSChdir of C moves it, as in Tcl.
pub fn syncCwd(it: *Interp) void {
    // A target with no folder of the process (wasm, WASI) has nothing to follow.
    if (comptime !supported or on_wasi) return;
    if (!it.fs.process) return;
    const now = processCwd(it.alloc()) catch return;
    if (!std.mem.eql(u8, now, it.fs.cwd)) it.fs.cwd = now;
}

extern "kernel32" fn SetCurrentDirectoryW(path: [*:0]const u16) callconv(.winapi) c_int;

fn processCwd(a: std.mem.Allocator) ![]const u8 {
    if (comptime on_win) {
        const wide = try win.currentFolder(a);
        const text = try std.unicode.utf16LeToUtf8Alloc(a, wide);
        return (try joinWindows(a, "C:/", text)) orelse error.BadRoot;
    }
    var buf: [4096]u8 = undefined;
    if (comptime on_mac) {
        if (std.c.getcwd(&buf, buf.len) == null) return error.BadRoot;
    } else {
        const n = linux.getcwd(&buf, buf.len);
        if (linux.errno(n) != .SUCCESS) return error.BadRoot;
    }
    return a.dupe(u8, std.mem.sliceTo(&buf, 0));
}

/// The parts of a path between `/`, with `.` dropped and `..` taking off
/// the last part. A `..` at the top stays at the top, as on the host.
fn fold(a: std.mem.Allocator, parts: *std.ArrayList([]const u8), path: []const u8) !void {
    var iter = std.mem.tokenizeScalar(u8, path, '/');
    while (iter.next()) |w| {
        if (std.mem.eql(u8, w, ".")) continue;
        if (std.mem.eql(u8, w, "..")) {
            if (parts.items.len > 0) parts.items.len -= 1;
            continue;
        }
        try parts.append(a, w);
    }
}

/// An absolute host path of POSIX for `path` from the folder `cwd`: `/`
/// and the parts. A NUL byte gives null.
pub fn joinPosix(a: std.mem.Allocator, cwd: []const u8, path: []const u8) !?[]const u8 {
    if (std.mem.indexOfScalar(u8, path, 0) != null) return null;
    var parts: std.ArrayList([]const u8) = .empty;
    if (path.len == 0 or path[0] != '/') try fold(a, &parts, cwd);
    try fold(a, &parts, path);
    const body = try std.mem.join(a, "/", parts.items);
    return try std.fmt.allocPrint(a, "/{s}", .{body});
}

/// An absolute host path of Windows for `path` from the folder `cwd`,
/// with `/` between the parts: `C:/a/b` for a drive, `//server/share/a`
/// for a UNC path. `\` is a separator. A path that starts with `/` is on
/// the drive or the share of `cwd`. A drive with no `/` after it
/// (`C:a`) counts from `cwd` when `cwd` is on that drive, as in tclsh,
/// and from the top of another drive. A NUL byte gives null.
pub fn joinWindows(a: std.mem.Allocator, cwd: []const u8, path_in: []const u8) !?[]const u8 {
    if (std.mem.indexOfScalar(u8, path_in, 0) != null) return null;
    const path = try a.dupe(u8, path_in);
    for (path) |*c| {
        if (c.* == '\\') c.* = '/';
    }
    var parts: std.ArrayList([]const u8) = .empty;
    var prefix: []const u8 = undefined;
    var rest: []const u8 = path;
    if (prefixOf(path)) |p| {
        prefix = p;
        rest = path[p.len..];
        // `c:a` counts from the current folder when it is on drive C,
        // as in tclsh. Another drive counts from its root.
        if (p.len == 2 and (rest.len == 0 or rest[0] != '/')) {
            if (prefixOf(cwd)) |cp| {
                if (cp.len == 2 and std.ascii.toLower(cp[0]) == std.ascii.toLower(p[0])) try fold(a, &parts, cwd[cp.len..]);
            }
        }
    } else {
        const cp = prefixOf(cwd) orelse return null;
        prefix = cp;
        if (path.len == 0 or path[0] != '/') try fold(a, &parts, cwd[cp.len..]);
    }
    try fold(a, &parts, rest);
    const body = try std.mem.join(a, "/", parts.items);
    const out = try std.fmt.allocPrint(a, "{s}/{s}", .{ prefix, body });
    // The normal form has the drive letter in upper case, as in tclsh
    // (#2438).
    if (prefix.len == 2 and prefix[1] == ':') out[0] = std.ascii.toUpper(out[0]);
    return out;
}

/// The drive (`C:`) or the UNC share (`//server/share`) at the start of a
/// path with `/` separators, or null.
fn prefixOf(path: []const u8) ?[]const u8 {
    if (path.len >= 2 and path[1] == ':' and std.ascii.isAlphabetic(path[0])) return path[0..2];
    if (path.len > 2 and path[0] == '/' and path[1] == '/' and path[2] != '/') {
        const server_end = std.mem.indexOfScalarPos(u8, path, 2, '/') orelse return null;
        const share_end = std.mem.indexOfScalarPos(u8, path, server_end + 1, '/') orelse path.len;
        if (share_end == server_end + 1) return null;
        return path[0..share_end];
    }
    return null;
}

/// In host mode on Windows: the drives of the system for `file volumes`
/// (`C:/ D:/`), or null elsewhere.
pub fn hostVolumes(it: *Interp) Error!?[]const u8 {
    if (comptime !on_win) return null;
    // With the path rules of Windows the root is one drive.
    if (!it.fs.host) return if (it.fs.win_paths and it.fs.drive != 0) try std.fmt.allocPrint(it.alloc(), "{c}:/", .{it.fs.drive}) else null;
    return try win.volumes(it.alloc());
}

/// In host mode on Windows: the name of the file system (NTFS) of the
/// volume of `path`, a drive, a share, or the volume of the current
/// folder, or null.
pub fn hostFsName(it: *Interp, path: []const u8) Error!?[]const u8 {
    if (comptime !on_win) return null;
    if (!it.fs.host) return null;
    const prefix = prefixOf(path) orelse prefixOf(it.fs.cwd) orelse return null;
    return try win.fsName(it.alloc(), prefix);
}

/// The drive or the share at the start of a path in host mode on
/// Windows (`C:` of `C:/a`), or null. `glob` starts its walk there.
pub fn hostPrefix(it: *const Interp, path: []const u8) ?[]const u8 {
    if (!winSyntax(it)) return null;
    return prefixOf(path);
}

/// True on Windows in host mode, and in a root with the path rules of
/// Windows (`setWindowsPaths`): `\` is the native separator, and a path
/// can start with a drive.
/// True when the files ignore case: a file system of Windows, with each
/// path rule, or of macOS, as glob of tclsh matches them there
/// (filesystem-12.1 of Tcl 9.1). A file system in memory tells case apart.
pub fn caseless(it: *Interp) bool {
    return (on_win or on_mac) and !inMem(it);
}

pub fn winSyntax(it: *const Interp) bool {
    return on_win and (it.fs.host or it.fs.win_paths);
}

/// The form of `file normalize` in host mode on Linux and macOS, as in
/// Tcl (ztcl#1322). It has two passes:
///
/// 1. The names of the path in order, with each "." gone. A ".." after
///    a name that is a symbolic link goes up from the target of the
///    link, which gets this pass too. After another name it takes the
///    name off, as text.
/// 2. Each symbolic link of the result is resolved, with readlink on
///    each name, except the last name. From the first name that does
///    not exist, or a chain of more than 40 links (a loop), the rest of
///    the path stays as text.
///
/// `raw` is the path as the script wrote it, and `text` its form from
/// `normal`. In the jail and on other systems `text` stays, because the
/// jail follows no link.
pub fn physical(it: *Interp, raw: []const u8, text: []const u8) Error![]const u8 {
    if (comptime on_win or on_wasi or on_free or !supported) return text;
    if (!it.fs.host or text.len == 0) return text;
    const a = it.alloc();
    var p = try homeOf(it, raw);
    if (p.len == 0 or p[0] != '/') p = try std.mem.concat(a, u8, &.{ it.fs.cwd, "/", p });
    var flat: std.ArrayList(u8) = .empty;
    var depth: u32 = 0;
    try upPass(a, &flat, p, &depth);
    // Pass 2 on each name but the last.
    const cut = std.mem.lastIndexOfScalar(u8, flat.items, '/') orelse return "/";
    const last = flat.items[cut..];
    var names = std.mem.tokenizeScalar(u8, flat.items[0..cut], '/');
    var cur: std.ArrayList(u8) = .empty;
    var links: u32 = 0;
    while (names.next()) |w| {
        if (!try followName(a, &cur, w, &links)) {
            try step(a, &cur, w);
            while (names.next()) |r| try step(a, &cur, r);
            break;
        }
    }
    try cur.appendSlice(a, last);
    if (cur.items.len == 0) return "/";
    return cur.items;
}

/// Pass 1 of `physical` on the absolute path `p`, onto `out`.
fn upPass(a: std.mem.Allocator, out: *std.ArrayList(u8), p: []const u8, depth: *u32) Error!void {
    var iter = std.mem.tokenizeScalar(u8, p, '/');
    while (iter.next()) |w| {
        if (std.mem.eql(u8, w, ".")) continue;
        if (!std.mem.eql(u8, w, "..")) {
            try step(a, out, w);
            continue;
        }
        if (out.items.len > 0 and depth.* < 40) {
            const z = try a.dupeSentinel(u8, out.items, 0);
            var buf: [4096]u8 = undefined;
            const n = linux.readlinkat(linux.AT.FDCWD, z, &buf, buf.len);
            if (linux.errno(n) == .SUCCESS and n < buf.len) {
                depth.* += 1;
                const target = try a.dupe(u8, buf[0..n]);
                const dir = out.items[0 .. std.mem.lastIndexOfScalar(u8, out.items, '/') orelse 0];
                const full = if (target.len > 0 and target[0] == '/') target else try std.mem.concat(a, u8, &.{ dir, "/", target });
                out.clearRetainingCapacity();
                try upPass(a, out, full, depth);
            }
        }
        try step(a, out, w);
    }
}

/// One name of a path as text: ".." takes off the last name.
fn step(a: std.mem.Allocator, cur: *std.ArrayList(u8), w: []const u8) !void {
    if (std.mem.eql(u8, w, "..")) {
        cur.items.len = std.mem.lastIndexOfScalar(u8, cur.items, '/') orelse 0;
        return;
    }
    try cur.append(a, '/');
    try cur.appendSlice(a, w);
}

/// Adds the name `w` to the resolved folder `cur`, and resolves it when
/// it is a symbolic link. False, with `cur` as before, when the name
/// does not exist or a chain of links is too long.
fn followName(a: std.mem.Allocator, cur: *std.ArrayList(u8), w: []const u8, links: *u32) Error!bool {
    if (std.mem.eql(u8, w, "..")) {
        try step(a, cur, w);
        return true;
    }
    const before = try a.dupe(u8, cur.items);
    const cand = try std.fmt.allocPrintSentinel(a, "{s}/{s}", .{ cur.items, w }, 0);
    var buf: [4096]u8 = undefined;
    const n = linux.readlinkat(linux.AT.FDCWD, cand, &buf, buf.len);
    switch (linux.errno(n)) {
        .SUCCESS => {},
        // A name that is not a link.
        .INVAL => {
            try step(a, cur, w);
            return true;
        },
        else => return false,
    }
    if (n >= buf.len) return false;
    links.* += 1;
    if (links.* > 40) return false;
    const target = try a.dupe(u8, buf[0..n]);
    if (target.len > 0 and target[0] == '/') cur.items.len = 0;
    var t = std.mem.tokenizeScalar(u8, target, '/');
    while (t.next()) |x| {
        if (std.mem.eql(u8, x, ".")) continue;
        if (!try followName(a, cur, x, links)) {
            cur.clearRetainingCapacity();
            try cur.appendSlice(a, before);
            return false;
        }
    }
    return true;
}

/// The path of a normal path for a script: in host mode the path itself,
/// and in the jail `/` and the path below the root.
/// On Windows and macOS, `rel` (a path of `normal`) with the case of each
/// name on the disk, as `file normalize` gives in tclsh (filesystem-11.2):
/// the file system ignores case, so `A.TXT` names the file `a.txt`. The
/// first name that does not exist and the names after it stay as they
/// are. Elsewhere `rel` as it is.
pub fn diskCase(it: *Interp, rel: []const u8) Error![]const u8 {
    if (comptime !(on_win or on_mac) or !supported) return rel;
    if (inMem(it) or isNone(rel) or rel.len == 0) return rel;
    const a = it.alloc();
    // A path of the host starts with a drive: `C:/`. A share keeps its
    // case.
    var start: usize = 0;
    if (it.fs.host) {
        if (comptime on_mac) {
            if (rel.len == 0 or rel[0] != '/') return rel;
            start = 1;
        } else {
            if (!(rel.len >= 3 and rel[1] == ':' and rel[2] == '/')) return rel;
            start = 3;
        }
    }
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, rel[0..start]);
    var names = std.mem.splitScalar(u8, rel[start..], '/');
    while (names.next()) |name| {
        const dir = if (out.items.len == start) rel[0..start] else out.items[0 .. out.items.len - 1];
        const got = if (name.len == 0) null else if (comptime on_win) try win.diskName(it, dir, name) else try macDiskName(it, dir, name);
        // Only a change of ASCII case: the file system also matches a
        // short name such as `PROGRA~1` to its long name.
        const same = if (got) |g| g.len == name.len and std.ascii.eqlIgnoreCase(g, name) else false;
        if (!same) {
            try out.appendSlice(a, rel[out.items.len..]);
            return out.items;
        }
        try out.appendSlice(a, got.?);
        if (names.index != null) try out.append(a, '/');
    }
    return out.items;
}

/// The name of the entry `name` of the folder `dir` as the disk has it,
/// on macOS. The entry opens with O_EVTONLY, which needs no right to read
/// it, and O_SYMLINK, which keeps a link as itself, and F_GETPATH gives
/// its path as the file system stores it: the last name of that path is
/// the name on the disk. Null when the entry does not open.
fn macDiskName(it: *Interp, dir: []const u8, name: []const u8) Error!?[]const u8 {
    if (comptime !on_mac) return null;
    const fd = switch (try openRel(it, dir, .{ .directory = true }, 0)) {
        .fd => |x| x,
        .err => return null,
    };
    defer sys.close(fd);
    const z = try it.alloc().dupeSentinel(u8, name, 0);
    const O_EVTONLY = 0x8000;
    const O_SYMLINK = 0x200000;
    const O_CLOEXEC = 0x1000000;
    const child = std.c.openat(fd, z, @bitCast(@as(u32, O_EVTONLY | O_SYMLINK | O_CLOEXEC)));
    if (child < 0) return null;
    defer _ = std.c.close(child);
    var buf: [std.c.PATH_MAX]u8 = undefined;
    const F_GETPATH = 50;
    if (std.c.fcntl(child, F_GETPATH, &buf) < 0) return null;
    const path = std.mem.sliceTo(&buf, 0);
    const slash = std.mem.lastIndexOfScalar(u8, path, '/') orelse return null;
    return try it.alloc().dupe(u8, path[slash + 1 ..]);
}

pub fn shown(it: *Interp, rel: []const u8) Error![]const u8 {
    if (it.fs.host) return rel;
    if (isNone(rel)) return "";
    // With the path rules of Windows the root is the drive of the real
    // root folder: `C:/rel`.
    if (it.fs.win_paths and it.fs.drive != 0) return std.fmt.allocPrint(it.alloc(), "{c}:/{s}", .{ it.fs.drive, rel });
    return std.fmt.allocPrint(it.alloc(), "/{s}", .{rel});
}

/// Gives `file` and the channels the host folders `paths`, for reading
/// only, at their host paths. The folders replace a root and host mode.
/// Each path must be absolute. Linux and macOS only.
pub fn setReadOnly(it: *Interp, paths: []const []const u8) !void {
    return setFolders(it, paths, &.{});
}

/// Gives `file` and the channels the host folders `ro` for reading only
/// and the host folders `rw` for reading and writing, at their host
/// paths. The folders replace a root, host mode, and an earlier list.
/// Each path must be absolute. A folder of `ro` inside a folder of `rw`,
/// or a folder in both lists, gives BadRoot. Linux and macOS only.
pub fn setFolders(it: *Interp, ro: []const []const u8, rw: []const []const u8) !void {
    if (comptime on_win or on_wasi or !supported) return error.BadRoot;
    const a = it.alloc();
    var list: std.ArrayList(Mount) = .empty;
    errdefer for (list.items) |m| sys.close(m.fd);
    for ([_][]const []const u8{ ro, rw }, [_]bool{ false, true }) |paths, write| for (paths) |raw| {
        if (raw.len == 0 or raw[0] != '/') return error.BadRoot;
        const full = (try joinPosix(a, "/", raw)) orelse return error.BadRoot;
        const name = std.mem.trimStart(u8, full, "/");
        // The root of the host would be no limit.
        if (name.len == 0) return error.BadRoot;
        const z = try a.dupeSentinel(u8, full, 0);
        const rc = if (comptime on_mac)
            linux.openat(linux.AT.FDCWD, z, searchFlags(), 0)
        else
            linux.openat(linux.AT.FDCWD, z, .{ .DIRECTORY = true, .CLOEXEC = true, .PATH = true }, 0);
        if (linux.errno(rc) != .SUCCESS) return error.BadRoot;
        const fd: i32 = @intCast(rc);
        const id = identOf(fd, "");
        try list.append(a, .{
            .name = try a.dupe(u8, name),
            .fd = fd,
            .write = write,
            .path = if (id != null) heldPath(a, fd) orelse "" else "",
            .dev = if (id) |i| i.dev else 0,
            .ino = if (id) |i| i.ino else 0,
            .mnt = if (id) |i| i.mnt else 0,
        });
    };
    for (list.items) |x| for (list.items) |w| {
        if (x.write or !w.write) continue;
        if (std.mem.eql(u8, x.name, w.name) or within(x.name, w.name)) return error.BadRoot;
    };
    std.mem.sort(Mount, list.items, {}, longerFirst);
    if (it.fs.fd >= 0) sys.close(it.fs.fd);
    for (it.fs.ro) |m| sys.close(m.fd);
    it.fs.fd = -1;
    it.fs.host = false;
    it.fs.cwd = "";
    it.fs.path = "";
    it.fs.ro = list.items;
    // The current folder of the process, when a folder of the list holds
    // it, or when it holds a folder of the list: the folder of a project
    // with the folders `data` and `config` below it (#2463). A script
    // can then give a path from there, as in host mode.
    const here = processCwd(a) catch return;
    const rel = std.mem.trimStart(u8, here, "/");
    if (rel.len == 0) return;
    const holds = for (list.items) |m| {
        if (within(m.name, rel)) break true;
    } else false;
    if (holds or mountOf(it, rel) != null) it.fs.cwd = rel;
}

/// True when the path `inner` is below the path `outer`.
fn within(inner: []const u8, outer: []const u8) bool {
    return inner.len > outer.len and inner[outer.len] == '/' and std.mem.startsWith(u8, inner, outer);
}

fn longerFirst(_: void, x: Mount, y: Mount) bool {
    return x.name.len > y.name.len;
}

/// The folder of the list of a normal path and the path below it, or
/// null for a path outside each folder. The longest folder comes first.
fn mountOf(it: *const Interp, rel: []const u8) ?struct { fd: i32, rest: []const u8, write: bool } {
    for (it.fs.ro) |*mc| {
        const m: *Mount = @constCast(mc);
        if (std.mem.eql(u8, rel, m.name)) {
            fresh(m);
            return .{ .fd = m.fd, .rest = "", .write = m.write };
        }
        if (within(rel, m.name)) {
            fresh(m);
            return .{ .fd = m.fd, .rest = rel[m.name.len + 1 ..], .write = m.write };
        }
    }
    return null;
}

/// Opens a path of a folder of the list, beneath the folder. A read-only
/// folder opens for reading only, with the symlinks inside it. A
/// writable folder has the rules of the jail: no symlink.
fn roOpen(it: *Interp, rel: []const u8, flags: sys.OpenFlags, mode: u32) Error!OpenResult {
    const m = mountOf(it, rel) orelse return .{ .err = .ACCES };
    if (!m.write and (flags.access != .read or flags.create or flags.truncate or flags.append or flags.exclusive)) return .{ .err = .ACCES };
    if (comptime on_mac or on_android) return switch (walk(m.fd, m.rest, flags, mode)) {
        .fd => |fd| .{ .fd = fd },
        .err => |e| .{ .err = e },
    };
    const z = try it.alloc().dupeSentinel(u8, if (m.rest.len == 0) "." else m.rest, 0);
    var how: OpenHow = .{ .flags = @as(u32, @bitCast(hostFlags(flags))), .mode = if (m.write and flags.create) mode else 0, .resolve = if (m.write) resolve_flags else ro_resolve };
    const rc = linux.syscall4(.openat2, @as(usize, @bitCast(@as(isize, m.fd))), @intFromPtr(z.ptr), @intFromPtr(&how), @sizeOf(OpenHow));
    const e = linux.errno(rc);
    if (e != .SUCCESS) return .{ .err = e };
    return .{ .fd = @intCast(rc) };
}

/// The data of a path of a folder of the list. `follow` follows a
/// symlink inside a read-only folder: the open itself, beneath the
/// folder. With no `follow`, and in a writable folder, the parent opens
/// beneath the folder, and the stat follows no link, as in the jail.
fn roStat(it: *Interp, rel: []const u8, follow: bool) Error!StatResult {
    const m = mountOf(it, rel) orelse return .{ .err = .ACCES };
    const whole = (follow and !m.write) or m.rest.len == 0;
    // The parent of `rel` is in the folder: `rest` is not empty.
    const c = if (whole) rel.len else std.mem.lastIndexOfScalar(u8, rel, '/').?;
    const base = if (whole) "" else rel[c + 1 ..];
    if (!whole and badName(base)) return .{ .err = .ACCES };
    const fd = switch (try roOpen(it, rel[0..c], .{ .directory = !whole, .path_only = true }, 0)) {
        .fd => |x| x,
        .err => |e| return .{ .err = e },
    };
    defer _ = linux.close(fd);
    const z = try it.alloc().dupeSentinel(u8, base, 0);
    if (comptime on_mac) {
        var st: std.c.Stat = undefined;
        const src = if (base.len == 0) linux.statFd(fd, &st) else linux.statAt(fd, z, &st);
        const se = linux.errno(src);
        if (se != .SUCCESS) return .{ .err = se };
        return .{ .ok = macInfo(st) };
    }
    var st: linux.Statx = undefined;
    const rc = linux.statx(fd, z, if (base.len == 0) 0x1000 else 0x100, statx_mask, &st);
    const e = linux.errno(rc);
    if (e != .SUCCESS) return .{ .err = e };
    return .{ .ok = statxInfo(st) };
}

/// Opens the root. The `ztcl` program calls it. Later paths stay below it.
pub fn setRoot(it: *Interp, path: []const u8) !void {
    // A root ends host mode, and the current folder is the root.
    it.fs.host = false;
    it.fs.cwd = "";
    // On Windows the paths of a root follow the rules of Windows, as in
    // tclsh. An embedder can turn them off after this call.
    it.fs.win_paths = on_win;
    for (it.fs.ro) |m| sys.close(m.fd);
    it.fs.ro = &.{};
    if (comptime on_win) return win.setRoot(it, path);
    if (comptime on_wasi) return wfs.setRoot(it, path);
    if (comptime !supported) return error.BadRoot;
    const z = try it.alloc().dupeSentinel(u8, path, 0);
    const rc = if (comptime on_mac)
        linux.openat(linux.AT.FDCWD, z, searchFlags(), 0)
    else
        linux.openat(linux.AT.FDCWD, z, .{ .DIRECTORY = true, .CLOEXEC = true, .PATH = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return error.BadRoot;
    it.fs.fd = @intCast(rc);
    it.fs.path = try it.alloc().dupe(u8, std.mem.trimEnd(u8, path, "/"));
}

pub fn posixError(it: *Interp, e: sys.Errno, what: []const u8) Error {
    if (comptime !supported and builtin.os.tag != .freestanding) return it.failCode("POSIX EIO {input/output error}", "{s}input/output error", .{what});
    if (comptime @hasField(sys.Errno, "NOSPC")) if (e == .NOSPC) return it.failCode("POSIX ENOSPC {no space left on device}", "{s}no space left on device", .{what});
    const name: []const u8, const text: []const u8 = switch (e) {
        .NOENT => .{ "ENOENT", "no such file or directory" },
        .ACCES, .PERM, .XDEV, .LOOP => .{ "EACCES", "permission denied" },
        .EXIST => .{ "EEXIST", if (it.tcl9()) "file exists" else "file already exists" },
        .NOTDIR => .{ "ENOTDIR", "not a directory" },
        .ISDIR => .{ "EISDIR", if (it.tcl9()) "is a directory" else "illegal operation on a directory" },
        .NOTEMPTY => .{ "ENOTEMPTY", if (it.tcl9()) "file exists" else "file already exists" },
        .INVAL => .{ "EINVAL", "invalid argument" },
        .NAMETOOLONG => .{ "ENAMETOOLONG", "file name too long" },
        .NOSYS => .{ "ENOSYS", "function not implemented" },
        else => .{ "EIO", "input/output error" },
    };
    const code = try std.fmt.allocPrint(it.alloc(), "POSIX {s} {{{s}}}", .{ name, text });
    return it.failCode(code, "{s}{s}", .{ what, text });
}

/// The normal form of the empty path in the jail. The empty path names
/// no file, as in Tcl, while the empty normal form is the root. No name
/// holds a NUL, so no other path has this form.
pub const none: []const u8 = "\x00";

pub fn isNone(rel: []const u8) bool {
    return rel.len == 1 and rel[0] == 0;
}

/// In Tcl 8.6, `~` at the start of a path, alone or before a slash, is
/// the folder of $env(HOME), and so is `~` with the name of the user of
/// $tcl_platform(user). With no HOME the path stays as it is. Tcl 9.1
/// has no tilde expansion: `~` is a character of the name. A path
/// `~user` of another user stays too: `noUser` gives its error.
pub fn homeOf(it: *Interp, path: []const u8) Error![]const u8 {
    if (it.tcl != .v8_6 or path.len == 0 or path[0] != '~') return path;
    const end = std.mem.indexOfScalar(u8, path, '/') orelse path.len;
    if (end > 1 and !try isSelf(it, path[1..end])) return path;
    const home = it.getVar("::env(HOME)") catch return path;
    return std.mem.concat(it.alloc(), u8, &.{ try it.str(home), path[end..] });
}

/// The path `home` of `~` in `path0` in the jail: a $env(HOME) that is
/// the host path of the root folder, or a path below it, becomes the
/// same folder from `/` of the jail. Each other path stays.
pub fn jailHome(it: *Interp, path0: []const u8, home: []const u8) Error![]const u8 {
    if (home.ptr == path0.ptr or it.fs.path.len == 0) return home;
    const root = it.fs.path;
    const end = std.mem.indexOfScalar(u8, path0, '/') orelse path0.len;
    const h = home[0 .. home.len - (path0.len - end)];
    if (h.len < root.len) return home;
    for (h[0..root.len], root) |x, y| {
        const same = if (on_win) (std.ascii.toLower(x) == std.ascii.toLower(y) or (isSep(x) and isSep(y))) else x == y;
        if (!same) return home;
    }
    var rest = h[root.len..];
    if (rest.len > 0 and !isSep(rest[0])) return home;
    while (rest.len > 0 and isSep(rest[0])) rest = rest[1..];
    const a = it.alloc();
    const inner = try a.dupe(u8, rest);
    if (on_win) std.mem.replaceScalar(u8, inner, '\\', '/');
    // `//` starts a share under the rules of Windows: the root and its
    // tail join with one `/`.
    if (inner.len == 0) return if (end < path0.len) path0[end..] else "/";
    return std.mem.concat(a, u8, &.{ "/", inner, path0[end..] });
}

fn isSep(c: u8) bool {
    return c == '/' or (on_win and c == '\\');
}

/// Whether `name` is the user of $tcl_platform(user): `~name` is then
/// the home folder, as `~`.
fn isSelf(it: *Interp, name: []const u8) Error!bool {
    const v = it.getVar("::tcl_platform(user)") catch return false;
    const user = try it.str(v);
    return user.len > 0 and std.mem.eql(u8, user, name);
}

/// In Tcl 8.6 a path `~user` is the home folder of the user. ztcl has
/// no lookup of users, so the path is an error, as for a user that does
/// not exist. A path `~` with no $env(HOME) is an error too. Tcl 9.1 has
/// no tilde expansion.
pub fn noUser(it: *Interp, path: []const u8) Error!void {
    if (it.tcl != .v8_6 or path.len == 0 or path[0] != '~') return;
    if (path.len == 1 or path[1] == '/') {
        // `~` with no $env(HOME) has no folder, as in Tcl.
        _ = it.getVar("::env(HOME)") catch return it.fail("couldn't find HOME environment variable to expand path", .{});
        return;
    }
    const end = std.mem.indexOfScalar(u8, path, '/') orelse path.len;
    if (try isSelf(it, path[1..end])) return;
    return it.fail("user \"{s}\" doesn't exist", .{path[1..end]});
}

/// The normal form of a path: relative to the root, with no `.`, `..`,
/// or empty parts. Gives null for a path above the root.
pub fn normal(it: *Interp, path0: []const u8) Error!?[]const u8 {
    return normalClamp(it, path0, false);
}

/// The absolute path of `p` on the host, as Linux and macOS read it. A
/// "." or ".." after a name that is a symbolic link counts from the
/// target of the link, as the system counts: `link/..` is the folder
/// above the target, and `link/.` is the target (ztcl#2639). After
/// other names ".." removes the name, as text. Elsewhere `joinPosix`.
fn hostPath(it: *Interp, p: []const u8) Error!?[]const u8 {
    const a = it.alloc();
    if (comptime on_wasi or on_free or !supported) return try joinPosix(a, it.fs.cwd, p);
    if (std.mem.indexOfScalar(u8, p, 0) != null) return null;
    const full = if (p.len > 0 and p[0] == '/') p else try std.mem.concat(a, u8, &.{ it.fs.cwd, "/", p });
    var out: std.ArrayList(u8) = .empty;
    var depth: u32 = 0;
    try hostDots(a, &out, full, &depth);
    if (out.items.len == 0) return "/";
    return out.items;
}

/// The names of the absolute path `p` onto `out`, for `hostPath`.
fn hostDots(a: std.mem.Allocator, out: *std.ArrayList(u8), p: []const u8, depth: *u32) Error!void {
    var iter = std.mem.tokenizeScalar(u8, p, '/');
    while (iter.next()) |w| {
        const up = std.mem.eql(u8, w, "..");
        if (!up and !std.mem.eql(u8, w, ".")) {
            try step(a, out, w);
            continue;
        }
        try hostTarget(a, out, depth);
        if (up) try step(a, out, w);
    }
}

/// While the path `out` is a symbolic link, its target in its place. A
/// chain of more than 40 links (a loop) stays where it is, and the
/// system gives the error.
fn hostTarget(a: std.mem.Allocator, out: *std.ArrayList(u8), depth: *u32) Error!void {
    while (out.items.len > 0 and depth.* < 40) {
        const z = try a.dupeSentinel(u8, out.items, 0);
        var buf: [4096]u8 = undefined;
        const n = linux.readlinkat(linux.AT.FDCWD, z, &buf, buf.len);
        if (linux.errno(n) != .SUCCESS or n >= buf.len) return;
        depth.* += 1;
        const target = try a.dupe(u8, buf[0..n]);
        const dir = out.items[0 .. std.mem.lastIndexOfScalar(u8, out.items, '/') orelse 0];
        const full = if (target.len > 0 and target[0] == '/') target else try std.mem.concat(a, u8, &.{ dir, "/", target });
        out.clearRetainingCapacity();
        try hostDots(a, out, full, depth);
    }
}

/// Like `normal`. With `clamp`, an absolute path keeps at the root when
/// it has `..` above the root, as `file normalize` does in Tcl.
pub fn normalClamp(it: *Interp, path0: []const u8, clamp: bool) Error!?[]const u8 {
    const a = it.alloc();
    // In host mode the normal form is the absolute path of the host.
    if (it.fs.host) {
        syncCwd(it);
        const path = path0;
        // An empty path names no file, as in Tcl: it is not the current folder.
        if (path.len == 0) return "";
        const p = try homeOf(it, path);
        if (comptime on_win) return try joinWindows(a, it.fs.cwd, p);
        return try hostPath(it, p);
    }
    if (path0.len == 0) return none;
    // In the jail, $env(HOME) is a path of the jail too. A HOME in the
    // root folder, as a path of the host, is its path in the jail, as
    // tclsh finds that folder (#2431).
    const home = try jailHome(it, path0, try homeOf(it, path0));
    const path = if (it.fs.win_paths) (try winInput(it, home)) orelse return null else home;
    var parts: std.ArrayList([]const u8) = .empty;
    const absolute = path.len > 0 and path[0] == '/';
    if (!absolute and it.fs.cwd.len > 0) {
        var c = std.mem.tokenizeScalar(u8, it.fs.cwd, '/');
        while (c.next()) |w| try parts.append(a, w);
    }
    var iter = std.mem.tokenizeScalar(u8, path, '/');
    while (iter.next()) |w| {
        if (std.mem.indexOfScalar(u8, w, 0) != null) return null;
        if (std.mem.eql(u8, w, ".")) continue;
        if (std.mem.eql(u8, w, "..")) {
            if (parts.items.len == 0) {
                if (clamp and absolute) continue;
                return null;
            }
            parts.items.len -= 1;
            continue;
        }
        try parts.append(a, w);
    }
    return try std.mem.join(a, "/", parts.items);
}

fn escaped(it: *Interp, path: []const u8) Error {
    return it.failCode("POSIX EACCES {permission denied}", "couldn't access \"{s}\": permission denied", .{path});
}

/// A descriptor of a folder for lookups only, on macOS (O_SEARCH). The
/// root itself can be a symlink, as the embedder names it.
fn searchFlags() linux.O {
    const base: u32 = @bitCast(linux.O{ .DIRECTORY = true, .CLOEXEC = true });
    return @bitCast(base | o_exec);
}

/// The macOS flags of the last name of a path. No symlink is followed.
fn lastFlags(flags: sys.OpenFlags) linux.O {
    const f: linux.O = .{
        .ACCMODE = switch (flags.access) {
            .read => .RDONLY,
            .write => .WRONLY,
            .read_write => .RDWR,
        },
        .CREAT = flags.create,
        .EXCL = flags.exclusive,
        .TRUNC = flags.truncate,
        .APPEND = flags.append,
        .DIRECTORY = flags.directory,
        .NOFOLLOW = true,
        .NONBLOCK = flags.nonblock,
        .CLOEXEC = true,
    };
    var bits: u32 = @bitCast(f);
    if (flags.path_only and flags.directory) bits |= o_exec;
    return @bitCast(bits);
}

/// A name that is not one plain entry of a folder: empty, `.`, `..`, or
/// with a NUL byte. The walk and `parentOf` check it without `normal`.
fn badName(w: []const u8) bool {
    return w.len == 0 or std.mem.eql(u8, w, ".") or std.mem.eql(u8, w, "..") or std.mem.indexOfScalar(u8, w, 0) != null;
}

/// Opens a normal path on macOS, one name at a time from the root. A name
/// that `badName` refuses is an error here too, so this walk does not
/// depend on `normal`.
const Walked = union(enum) { fd: i32, err: sys.Errno };

fn walk(root: i32, rel: []const u8, flags: sys.OpenFlags, mode: u32) Walked {
    const last = lastFlags(flags);
    const open_mode: u16 = if (flags.create) @intCast(mode & 0o7777) else 0;
    if (rel.len == 0) {
        const rc = linux.openat(root, ".", last, open_mode);
        const e = linux.errno(rc);
        return if (e == .SUCCESS) .{ .fd = @intCast(rc) } else .{ .err = e };
    }
    const folder: linux.O = blk: {
        const f: u32 = @bitCast(searchFlags());
        const n: u32 = @bitCast(linux.O{ .NOFOLLOW = true });
        break :blk @bitCast(f | n);
    };
    var name: [1025]u8 = undefined;
    var cur = root;
    defer if (cur != root) {
        _ = linux.close(cur);
    };
    var parts = std.mem.splitScalar(u8, rel, '/');
    while (parts.next()) |w| {
        if (badName(w)) return .{ .err = .ACCES };
        if (w.len >= name.len) return .{ .err = .NAMETOOLONG };
        @memcpy(name[0..w.len], w);
        name[w.len] = 0;
        const z: [:0]const u8 = name[0..w.len :0];
        if (comptime on_mac) if (std.mem.eql(u8, parts.rest(), "..namedfork/rsrc")) return forkAt(cur, z, last, open_mode);
        if (parts.peek() == null) {
            const rc = linux.openat(cur, z, last, open_mode);
            const e = linux.errno(rc);
            return if (e == .SUCCESS) .{ .fd = @intCast(rc) } else .{ .err = e };
        }
        const rc = linux.openat(cur, z, folder, 0);
        const e = linux.errno(rc);
        if (e != .SUCCESS) return .{ .err = e };
        if (cur != root) _ = linux.close(cur);
        cur = @intCast(rc);
    }
    return .{ .err = .ACCES };
}

/// The resource fork of the file `z` of the folder `dir` on macOS:
/// `NAME/..namedfork/rsrc`, as tclsh opens it (macOSXFCmd.test 3.1). The
/// file opens first with no symbolic link followed, then its fork from
/// the same folder: the fork counts only when it has the device and the
/// inode of that file, so a link put in its place between the two opens
/// never reaches a file outside the root.
fn forkAt(dir: i32, z: [:0]const u8, last: linux.O, open_mode: u16) Walked {
    const errOf = struct {
        fn f(rc: usize) ?sys.Errno {
            const e = linux.errno(rc);
            return if (e == .SUCCESS) null else e;
        }
    }.f;
    const rc1 = linux.openat(dir, z, .{ .NOFOLLOW = true, .CLOEXEC = true }, 0);
    if (errOf(rc1)) |e| return .{ .err = e };
    const file: i32 = @intCast(rc1);
    defer _ = linux.close(file);
    var buf: [1100]u8 = undefined;
    const tail = "/..namedfork/rsrc";
    if (z.len + tail.len >= buf.len) return .{ .err = .NAMETOOLONG };
    @memcpy(buf[0..z.len], z);
    @memcpy(buf[z.len..][0..tail.len], tail);
    buf[z.len + tail.len] = 0;
    const path: [:0]const u8 = buf[0 .. z.len + tail.len :0];
    const rc2 = linux.openat(dir, path, last, open_mode);
    if (errOf(rc2)) |e| return .{ .err = e };
    const fork: i32 = @intCast(rc2);
    var a: std.c.Stat = undefined;
    var b: std.c.Stat = undefined;
    if (std.c.fstat(file, &a) != 0 or std.c.fstat(fork, &b) != 0 or a.dev != b.dev or a.ino != b.ino) {
        _ = linux.close(fork);
        return .{ .err = .ACCES };
    }
    return .{ .fd = fork };
}

/// The open flags of the host, with close-on-exec.
pub fn hostFlags(flags: sys.OpenFlags) linux.O {
    if (comptime on_mac) return lastFlags(flags);
    return .{
        .ACCMODE = switch (flags.access) {
            .read => .RDONLY,
            .write => .WRONLY,
            .read_write => .RDWR,
        },
        .CREAT = flags.create,
        .EXCL = flags.exclusive,
        .TRUNC = flags.truncate,
        .APPEND = flags.append,
        .DIRECTORY = flags.directory,
        .PATH = flags.path_only,
        .NONBLOCK = flags.nonblock,
        .CLOEXEC = true,
    };
}

/// Opens a normal path below the root. Gives the descriptor or an errno.
pub const OpenResult = union(enum) { fd: i32, err: sys.Errno };

pub fn openRel(it: *Interp, rel: []const u8, flags: sys.OpenFlags, mode: u32) Error!OpenResult {
    if (isNone(rel)) return .{ .err = .NOENT };
    if (inMem(it)) return memfs.openRel(it, rel, flags);
    if (it.fs.host) return hostOpen(it, rel, flags, mode);
    if (nullDevice(it, rel)) return hostOpen(it, "/dev/null", flags, mode);
    if (comptime ro_ok) if (it.fs.ro.len > 0) return roOpen(it, rel, flags, mode);
    if (comptime on_win) return win.openRel(it, rel, flags, mode);
    if (comptime on_wasi) return wfs.openRel(it, rel, flags, mode);
    // With no jail for this target, each open is an error.
    if (comptime !supported) return it.fail("the file system is not available on this target", .{});
    if (it.fs.fd < 0) return it.fail("the embedder gave no root folder", .{});
    if (comptime builtin.is_test) names_opened += std.mem.count(u8, rel, "/") + 1;
    if (comptime on_mac or on_android) return switch (walk(it.fs.fd, rel, flags, mode)) {
        .fd => |fd| .{ .fd = fd },
        .err => |e| .{ .err = e },
    };
    const z = try it.alloc().dupeSentinel(u8, if (rel.len == 0) "." else rel, 0);
    const f = hostFlags(flags);
    var how: OpenHow = .{ .flags = @as(u32, @bitCast(f)), .mode = if (f.CREAT) mode else 0, .resolve = resolve_flags };
    const rc = linux.syscall4(.openat2, @as(usize, @bitCast(@as(isize, it.fs.fd))), @intFromPtr(z.ptr), @intFromPtr(&how), @sizeOf(OpenHow));
    const e = linux.errno(rc);
    if (e != .SUCCESS) return .{ .err = e };
    return .{ .fd = @intCast(rc) };
}

/// The flags of an open in host mode, which follows symlinks.
fn followFlags(flags: sys.OpenFlags) linux.O {
    var f = hostFlags(flags);
    if (comptime on_mac) f.NOFOLLOW = false;
    return f;
}

/// Opens an absolute host path, with each symlink followed.
fn hostOpen(it: *Interp, path: []const u8, flags: sys.OpenFlags, mode: u32) Error!OpenResult {
    if (comptime on_win) return win.hostOpen(it, path, flags, mode);
    if (comptime on_wasi or !supported) return it.fail("the file system is not available on this target", .{});
    const z = try it.alloc().dupeSentinel(u8, path, 0);
    const f = followFlags(flags);
    const rc = linux.openat(linux.AT.FDCWD, z, f, if (f.CREAT) @intCast(mode) else 0);
    const e = linux.errno(rc);
    if (e != .SUCCESS) return .{ .err = e };
    return .{ .fd = @intCast(rc) };
}

/// Opens the path `path` of the host, outside the root folder: only for
/// the files that a capability itself reads and writes there, such as a
/// picture of `ztcl::screen` in the temp folder (ztcl#2378).
pub fn openHostPath(it: *Interp, path: []const u8, flags: sys.OpenFlags, mode: u32) Error!OpenResult {
    return hostOpen(it, path, flags, mode);
}

/// Opens the file `path` of the host for reading, outside the root
/// folder too: only for the user and group lists of `file attributes`
/// (/etc/passwd and /etc/group), whose names Tcl gives in each mode.
pub fn openHostFile(it: *Interp, path: []const u8) Error!OpenResult {
    if (comptime on_win or on_wasi or on_free or !supported) return .{ .err = .NOSYS };
    return hostOpen(it, path, .{}, 0);
}

pub const Parent = struct { fd: i32, base: [:0]const u8 };

/// A descriptor of the parent folder and the last name of a normal path.
pub const ParentResult = union(enum) { ok: Parent, err: sys.Errno };

/// False for a path that the folders of `setFolders` give for reading
/// only: a path of a read-only folder, a writable folder itself, and a
/// path outside each folder. A caller that changes a file through a
/// descriptor of a plain open checks this first.
pub fn canChange(it: *const Interp, rel: []const u8) bool {
    if (comptime !ro_ok) return true;
    if (it.fs.host or it.fs.ro.len == 0) return true;
    const m = mountOf(it, rel) orelse return false;
    return m.write and m.rest.len > 0;
}

pub fn parentOf(it: *Interp, rel: []const u8) Error!ParentResult {
    if (isNone(rel)) return .{ .err = .NOENT };
    if (it.fs.host) {
        if (comptime on_win) return win.hostParent(it, rel);
        // The full path from the current folder of the process: the calls
        // at a parent take AT_FDCWD and an absolute path as they take a
        // descriptor and a name, and a close of AT_FDCWD has no effect.
        return .{ .ok = .{ .fd = linux.AT.FDCWD, .base = try it.alloc().dupeSentinel(u8, rel, 0) } };
    }
    // Each caller of a parent writes or makes a link: a read-only folder
    // has none, and a writable folder has none for the folder itself.
    if (!canChange(it, rel)) return .{ .err = .ACCES };
    if (comptime on_win) if (!inMem(it)) return win.parentOf(it, rel);
    const cut = std.mem.lastIndexOfScalar(u8, rel, '/');
    const dir = if (cut) |c| rel[0..c] else "";
    const base = if (cut) |c| rel[c + 1 ..] else rel;
    if (badName(base)) return .{ .err = .ACCES };
    switch (try openRel(it, dir, .{ .directory = true, .path_only = true }, 0)) {
        .fd => |fd| return .{ .ok = .{ .fd = fd, .base = try it.alloc().dupeSentinel(u8, base, 0) } },
        .err => |e| return .{ .err = e },
    }
}

/// For the tests: the names of the paths that `openRel` and
/// `Descent.enter` opened below the root in this thread.
pub threadlocal var names_opened: if (builtin.is_test) u64 else void = if (builtin.is_test) 0 else {};

/// One walk down a normal path from the root folder, or from a writable
/// folder of the list, for `file mkdir`. The walk is at one name. `stat`
/// looks at this name in the folder that the walk holds, `mkdir` makes it,
/// and `enter` opens it and goes to the next name. No call follows a
/// symlink.
pub const Descent = struct {
    it: *Interp,
    /// The whole normal path.
    rel: []const u8,
    /// The offset in `rel` of the first name below `base`.
    start: usize,
    /// The root or the writable folder. It belongs to `it.fs`.
    base: i32,
    /// The folder of the current name: `base`, or a descriptor of the walk.
    dir: i32,
    /// The current name is `rel[at..end]`.
    at: usize,
    end: usize,
    /// True when `dir` was opened from the root in one call, and false
    /// when the walk went down to it.
    fresh: bool = false,
    buf: [1025]u8 = undefined,

    /// True at the last name of the path.
    pub fn last(w: *const Descent) bool {
        return w.end == w.rel.len;
    }

    /// The current name, or the error of a name that no open gets.
    fn name(w: *Descent) union(enum) { z: [:0]const u8, err: sys.Errno } {
        const s = w.rel[w.at..w.end];
        if (badName(s)) return .{ .err = .ACCES };
        if (s.len >= w.buf.len) return .{ .err = .NAMETOOLONG };
        // `openat2` takes no path of 4096 bytes or more (PATH_MAX). The
        // walk keeps this limit, else it makes folders that no other
        // command reaches or deletes.
        if (comptime !on_mac and !on_android) if (w.at - w.start > 4096) return .{ .err = .NAMETOOLONG };
        @memcpy(w.buf[0..s.len], s);
        w.buf[s.len] = 0;
        return .{ .z = w.buf[0..s.len :0] };
    }

    /// The data of the current name. A symlink is reported as a symlink.
    pub fn stat(w: *Descent) Error!StatResult {
        if (comptime !ro_ok) unreachable;
        if (nullDevice(w.it, w.rel[0..w.end])) return statHost(w.it, w.rel[0..w.end]);
        const z = switch (w.name()) {
            .z => |x| x,
            .err => |e| return .{ .err = e },
        };
        if (comptime on_mac) {
            var st: std.c.Stat = undefined;
            const e = linux.errno(linux.statAt(w.dir, z, &st));
            return if (e == .SUCCESS) .{ .ok = macInfo(st) } else .{ .err = e };
        }
        var st: linux.Statx = undefined;
        const e = linux.errno(linux.statx(w.dir, z, 0x100, statx_mask, &st));
        return if (e == .SUCCESS) .{ .ok = statxInfo(st) } else .{ .err = e };
    }

    /// Makes a folder with the current name. Gives null or the error. The
    /// parent opens from the root again when the walk went down to it: a
    /// process outside can move the held folder out of the root while the
    /// walk goes on.
    pub fn mkdir(w: *Descent) Error!?sys.Errno {
        if (w.at > w.start and !w.fresh) switch (try openRel(w.it, w.rel[0 .. w.at - 1], .{ .directory = true, .path_only = true }, 0)) {
            .fd => |fd| {
                w.close();
                w.dir = fd;
                w.fresh = true;
            },
            .err => |e| return e,
        };
        return switch (w.name()) {
            .z => |z| mkdirAt(.{ .fd = w.dir, .base = z }),
            .err => |e| e,
        };
    }

    /// Opens the folder with the current name, and goes to the next name.
    /// Gives null or the error: a symlink and a file are errors.
    pub fn enter(w: *Descent) ?sys.Errno {
        if (comptime !ro_ok) unreachable;
        const z = switch (w.name()) {
            .z => |x| x,
            .err => |e| return e,
        };
        if (comptime builtin.is_test) names_opened += 1;
        const flags: sys.OpenFlags = .{ .directory = true, .path_only = true };
        const fd: i32 = if (comptime on_mac or on_android) switch (walk(w.dir, z, flags, 0)) {
            .fd => |x| x,
            .err => |e| return e,
        } else blk: {
            var how: OpenHow = .{ .flags = @as(u32, @bitCast(hostFlags(flags))), .mode = 0, .resolve = resolve_flags };
            const rc = linux.syscall4(.openat2, @as(usize, @bitCast(@as(isize, w.dir))), @intFromPtr(z.ptr), @intFromPtr(&how), @sizeOf(OpenHow));
            const e = linux.errno(rc);
            if (e != .SUCCESS) return e;
            break :blk @intCast(rc);
        };
        w.close();
        w.dir = fd;
        w.fresh = false;
        w.at = w.end + 1;
        w.end = std.mem.indexOfScalarPos(u8, w.rel, w.at, '/') orelse w.rel.len;
        return null;
    }

    /// Closes the folder that the walk holds. The root stays open.
    pub fn close(w: *Descent) void {
        if (w.dir != w.base) sys.close(w.dir);
        w.dir = w.base;
    }
};

/// A walk down `rel` from the root or from its writable folder. It is at
/// the first name, or at the last one when the folder above that opened
/// from the root. Null where a caller asks for each folder by its whole
/// path: in host mode, on Windows and WASI, in a root in memory, for a
/// path that is not below a writable folder, and with a tape, which has
/// one entry for each `stat` of a path.
pub fn descend(it: *Interp, rel: []const u8) Error!?Descent {
    if (comptime !ro_ok) return null;
    if (it.fs.host or inMem(it) or isNone(rel) or rel.len == 0) return null;
    if (@import("tape.zig").enabled and it.traces.tape != null) return null;
    // The resource fork of a file has its own open (`forkAt`).
    if (comptime on_mac) if (std.mem.indexOf(u8, rel, "..namedfork") != null) return null;
    var base = it.fs.fd;
    var start: usize = 0;
    if (it.fs.ro.len > 0) {
        const m = mountOf(it, rel) orelse return null;
        if (!m.write or m.rest.len == 0) return null;
        base = m.fd;
        start = rel.len - m.rest.len;
    }
    if (base < 0) return null;
    // An open of the folder above the last name that follows no link shows
    // that each name above is a folder, so the walk is at its last name.
    // `/dev/null` is no folder, also when the root has one of that name.
    if (std.mem.lastIndexOfScalar(u8, rel, '/')) |cut| {
        if (cut > start and !std.mem.startsWith(u8, rel, "dev/null/")) switch (try openRel(it, rel[0..cut], .{ .directory = true, .path_only = true }, 0)) {
            .fd => |fd| return .{ .it = it, .rel = rel, .start = start, .base = base, .dir = fd, .at = cut + 1, .end = rel.len, .fresh = true },
            .err => {},
        };
    }
    return byName(it, rel, start, base);
}

/// A walk down `rel` that opens each name below `base` by itself. The
/// first name is at `start`. `pub` for the tests.
pub fn byName(it: *Interp, rel: []const u8, start: usize, base: i32) Descent {
    const end = std.mem.indexOfScalarPos(u8, rel, start, '/') orelse rel.len;
    return .{ .it = it, .rel = rel, .start = start, .base = base, .dir = base, .at = start, .end = end };
}

pub const Info = struct {
    mode: u32,
    size: u64,
    mtime: i64,
    atime: i64,
    ctime: i64,
    ino: u64,
    nlink: u32,
    uid: u32,
    gid: u32,
    /// The device of the file. With `ino`, it names one file.
    dev: u64 = 0,
    /// The block size and the count of blocks, which `file stat` gives
    /// when they are known: 0 for an entry of zipfs, as in Tcl 9.
    blocks: ?[2]u64 = null,

    /// True when both name the same file.
    pub fn same(x: Info, y: Info) bool {
        return x.ino == y.ino and x.dev == y.dev;
    }
};

pub const StatResult = union(enum) { ok: Info, err: sys.Errno };

/// The data of a path. A symlink is reported as a symlink.
pub fn stat(it: *Interp, rel: []const u8) Error!StatResult {
    if (isNone(rel)) return .{ .err = .NOENT };
    return @import("tape.zig").stat(it, rel, statHost);
}

/// The data of an open file, for `chan configure -stat` of Tcl 9.
pub fn statFd(fd: i32) StatResult {
    if (memfs.isMem(fd)) return memfs.statFd(fd);
    if (comptime on_free) return .{ .err = .NOSYS };
    if (comptime on_win) return win.statFd(fd);
    if (comptime on_wasi) return wfs.statFd(fd);
    if (comptime on_mac) {
        var st: std.c.Stat = undefined;
        const se = linux.errno(linux.statFd(fd, &st));
        if (se != .SUCCESS) return .{ .err = se };
        return .{ .ok = macInfo(st) };
    }
    var st: linux.Statx = undefined;
    // AT_EMPTY_PATH: the data of `fd` itself.
    const e = linux.errno(linux.statx(fd, "", 0x1000, statx_mask, &st));
    if (e != .SUCCESS) return .{ .err = e };
    return .{ .ok = statxInfo(st) };
}

fn macInfo(st: std.c.Stat) Info {
    return .{
        .mode = st.mode,
        .size = @intCast(st.size),
        .mtime = st.mtimespec.sec,
        .atime = st.atimespec.sec,
        .ctime = st.ctimespec.sec,
        .ino = st.ino,
        .nlink = st.nlink,
        .uid = st.uid,
        .gid = st.gid,
        .dev = @bitCast(@as(i64, st.dev)),
    };
}

fn statxInfo(st: linux.Statx) Info {
    return .{ .mode = st.mode, .size = st.size, .mtime = st.mtime.sec, .atime = st.atime.sec, .ctime = st.ctime.sec, .ino = st.ino, .nlink = st.nlink, .uid = st.uid, .gid = st.gid, .dev = (@as(u64, st.dev_major) << 32) | st.dev_minor };
}

/// `stat` that follows no symbolic link in host mode too, as `lstat`:
/// for `file type` and `file lstat`. The root folder follows none in
/// each call.
pub fn lstat(it: *Interp, rel: []const u8) Error!StatResult {
    if (isNone(rel)) return .{ .err = .NOENT };
    return @import("tape.zig").stat(it, rel, lstatHost);
}

fn statHost(it: *Interp, rel: []const u8) Error!StatResult {
    return statOf(it, rel, it.fs.host or it.fs.ro.len > 0);
}

fn lstatHost(it: *Interp, rel: []const u8) Error!StatResult {
    if (inMem(it)) return memfs.stat(it, rel);
    if (comptime on_free) return .{ .err = .NOSYS };
    // On Windows in host mode a junction or a symbolic link is a link, as
    // the lstat of Linux and macOS gives it.
    if (it.fs.host and comptime on_win) return win.hostLstat(it, rel);
    return statOf(it, rel, false);
}

/// True for `/dev/null` below a root folder: the null device of the
/// host, as in Tcl. It reads nothing and keeps nothing, so it reaches no
/// data of the host (unixFCmd.test 2.3, unixInit.test 7.1).
fn nullDevice(it: *Interp, rel: []const u8) bool {
    if (comptime on_win or on_wasi or !supported) return false;
    return !it.fs.host and std.mem.eql(u8, rel, "dev/null");
}

/// The data of `rel`. With `follow`, a symbolic link gives the data of
/// its target on Linux and macOS.
fn statOf(it: *Interp, rel: []const u8, follow: bool) Error!StatResult {
    if (inMem(it)) return memfs.stat(it, rel);
    if (nullDevice(it, rel)) switch (try hostOpen(it, "/dev/null", .{}, 0)) {
        .fd => |fd| {
            defer sys.close(fd);
            return statFd(fd);
        },
        .err => |e| return .{ .err = e },
    };
    if (comptime on_free) return .{ .err = .NOSYS };
    if (it.fs.host and comptime on_win) return win.hostStat(it, rel);
    if (comptime ro_ok) if (it.fs.ro.len > 0) return roStat(it, rel, follow);
    if (comptime on_win) return win.stat(it, rel);
    if (comptime on_wasi) return wfs.stat(it, rel);
    if (comptime on_mac) {
        var st: std.c.Stat = undefined;
        var src: usize = undefined;
        if (rel.len == 0) {
            src = linux.statFd(it.fs.fd, &st);
        } else {
            const p = switch (try parentOf(it, rel)) {
                .ok => |x| x,
                .err => |e| return .{ .err = e },
            };
            defer _ = linux.close(p.fd);
            // The jail follows no symlink, and host mode follows them, as
            // the stat of tclsh does, except for an lstat.
            src = if (follow) linux.statAtFollow(p.fd, p.base, &st) else linux.statAt(p.fd, p.base, &st);
        }
        const se = linux.errno(src);
        if (se != .SUCCESS) return .{ .err = se };
        return .{ .ok = macInfo(st) };
    }
    var st: linux.Statx = undefined;
    var rc: usize = undefined;
    if (rel.len == 0) {
        rc = linux.statx(it.fs.fd, "", 0x1000, statx_mask, &st);
    } else {
        const p = switch (try parentOf(it, rel)) {
            .ok => |x| x,
            .err => |e| return .{ .err = e },
        };
        defer _ = linux.close(p.fd);
        // The jail follows no symlink (AT_SYMLINK_NOFOLLOW), and host mode
        // follows them, as the stat of tclsh does, except for an lstat.
        rc = linux.statx(p.fd, p.base, if (follow) 0 else 0x100, statx_mask, &st);
    }
    const e = linux.errno(rc);
    if (e != .SUCCESS) return .{ .err = e };
    return .{ .ok = statxInfo(st) };
}

pub fn isDir(mode: u32) bool {
    return mode & 0o170000 == 0o040000;
}

pub fn isFile(mode: u32) bool {
    return mode & 0o170000 == 0o100000;
}

pub const ListResult = union(enum) { ok: []const []const u8, err: sys.Errno };

/// The names in a folder, with no `.` or `..`.
pub fn listDir(it: *Interp, rel: []const u8) Error!ListResult {
    if (isNone(rel)) return .{ .err = .NOENT };
    return @import("tape.zig").list(it, rel, listHost);
}

fn listHost(it: *Interp, rel: []const u8) Error!ListResult {
    if (inMem(it)) return memfs.listDir(it, rel);
    if (comptime on_free) return .{ .err = .NOSYS };
    if (comptime on_win) return win.listDir(it, rel);
    if (comptime on_wasi) return wfs.listDir(it, rel);
    const fd = switch (try openRel(it, rel, .{ .directory = true }, 0)) {
        .fd => |x| x,
        .err => |e| return .{ .err = e },
    };
    const a = it.alloc();
    var out: std.ArrayList([]const u8) = .empty;
    if (comptime on_mac) {
        // `closedir` closes the descriptor.
        const dir = sys.os.openDir(fd) orelse {
            _ = linux.close(fd);
            return .{ .err = .IO };
        };
        defer _ = std.c.closedir(dir);
        while (linux.nextName(dir)) |name| {
            if (!std.mem.eql(u8, name, ".") and !std.mem.eql(u8, name, "..")) try out.append(a, try a.dupe(u8, name));
        }
        std.mem.sort([]const u8, out.items, {}, nameLess);
        return .{ .ok = out.items };
    }
    defer _ = linux.close(fd);
    var buf: [8192]u8 align(8) = undefined;
    while (true) {
        const n = linux.getdents64(fd, &buf, buf.len);
        const e = linux.errno(n);
        if (e != .SUCCESS) return .{ .err = e };
        if (n == 0) break;
        var off: usize = 0;
        while (off < n) {
            const reclen = std.mem.readInt(u16, buf[off + 16 ..][0..2], .little);
            const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&buf[off + 19])), 0);
            if (!std.mem.eql(u8, name, ".") and !std.mem.eql(u8, name, "..")) try out.append(a, try a.dupe(u8, name));
            off += reclen;
        }
    }
    std.mem.sort([]const u8, out.items, {}, nameLess);
    return .{ .ok = out.items };
}

fn nameLess(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.order(u8, x, y) == .lt;
}

/// Gives a child interpreter its own descriptor of the root.
pub fn shareRoot(it: *const Interp, child: *Interp) std.mem.Allocator.Error!void {
    if (comptime on_free) return;
    // A child of a host-mode parent is in host mode too. A later setRoot of
    // the embedder can still put it in a jail.
    child.fs.host = it.fs.host;
    child.fs.win_paths = it.fs.win_paths;
    child.fs.drive = it.fs.drive;
    if (inMem(it)) return memfs.shareRoot(it, child);
    if (comptime on_win) return win.shareRoot(it, child);
    if (comptime on_wasi) return wfs.shareRoot(it, child);
    if (it.fs.fd >= 0) {
        const rc = linux.fcntl(it.fs.fd, linux.F.DUPFD_CLOEXEC, 3);
        if (linux.errno(rc) == .SUCCESS) child.fs.fd = @intCast(rc);
    }
    child.fs.ro = try dupMounts(child.alloc(), it.fs.ro);
}

/// Copies of the read-only folders, each with its own descriptor. A
/// folder whose descriptor cannot be copied is left out.
pub fn dupMounts(a: std.mem.Allocator, ro: []const Mount) std.mem.Allocator.Error![]const Mount {
    if (comptime on_win or on_wasi or !supported) return &.{};
    if (ro.len == 0) return &.{};
    var out: std.ArrayList(Mount) = .empty;
    for (ro) |m| {
        const rc = linux.fcntl(m.fd, linux.F.DUPFD_CLOEXEC, 3);
        if (linux.errno(rc) != .SUCCESS) continue;
        try out.append(a, .{
            .name = try a.dupe(u8, m.name),
            .fd = @intCast(rc),
            .write = m.write,
            .path = try a.dupe(u8, m.path),
            .dev = m.dev,
            .ino = m.ino,
            .mnt = m.mnt,
        });
    }
    return out.items;
}

/// Deletes the last name of a parent. Gives null or the error.
pub fn removeAt(p: Parent, dir: bool) ?sys.Errno {
    if (memfs.isMem(p.fd)) return memfs.removeAt(p, dir);
    if (comptime on_free) return .NOSYS;
    if (comptime on_win) return win.removeAt(p, dir);
    if (comptime on_wasi) return wfs.removeAt(p, dir);
    const e = linux.errno(linux.unlinkat(p.fd, p.base, if (dir) linux.AT.REMOVEDIR else 0));
    return if (e == .SUCCESS) null else e;
}

/// Removes the link at the last name of a parent itself: a symbolic link,
/// and on Windows also a junction. The target stays.
pub fn removeLinkAt(p: Parent) ?sys.Errno {
    if (memfs.isMem(p.fd)) return memfs.removeAt(p, false);
    if (comptime on_win) return win.removeLinkAt(p);
    return removeAt(p, false);
}

/// A new link at the last name of `to` with the target of the link at
/// the last name of `from`, in host mode: a symbolic link, and on
/// Windows also a junction.
pub fn copyLinkAt(it: *Interp, from: Parent, to: Parent) Error!?sys.Errno {
    if (memfs.isMem(from.fd)) return .NOSYS;
    if (comptime on_free) return .NOSYS;
    if (comptime on_win) return win.copyLinkAt(from, to);
    if (comptime on_wasi) return .NOSYS;
    var buf: [4096]u8 = undefined;
    const n = linux.readlinkat(from.fd, from.base, &buf, buf.len);
    const re = linux.errno(n);
    if (re != .SUCCESS) return re;
    if (n >= buf.len) return .NAMETOOLONG;
    const target = try it.alloc().dupeSentinel(u8, buf[0..n], 0);
    const se = linux.errno(linux.symlinkat(target, to.fd, to.base));
    return if (se == .SUCCESS) null else se;
}

pub fn isLink(mode: u32) bool {
    return mode & 0o170000 == 0o120000;
}

/// Makes a folder at the last name of a parent.
pub fn mkdirAt(p: Parent) ?sys.Errno {
    return mkdirAtMode(p, 0o777);
}

/// `mkdirAt` with the mode of the new folder on Linux and macOS, such as
/// 0o700 for a folder of one user. Windows and WASI have no mode.
pub fn mkdirAtMode(p: Parent, mode: u16) ?sys.Errno {
    if (memfs.isMem(p.fd)) return memfs.mkdirAt(p);
    if (comptime on_free) return .NOSYS;
    if (comptime on_win) return win.mkdirAt(p);
    if (comptime on_wasi) return wfs.mkdirAt(p);
    const e = linux.errno(linux.mkdirat(p.fd, p.base, mode));
    return if (e == .SUCCESS) null else e;
}

/// True for a named pipe (FIFO).
pub fn isFifo(mode: u32) bool {
    return mode & 0o170000 == 0o010000;
}

/// Makes a named pipe at the last name of a parent, with the mode bits
/// `mode`. Only Linux has it here.
pub fn mkfifoAt(p: Parent, mode: u32) ?sys.Errno {
    if (comptime builtin.os.tag != .linux) return .NOSYS;
    if (memfs.isMem(p.fd)) return .NOSYS;
    const e = linux.errno(linux.mknodat(p.fd, p.base, 0o010000 | (mode & 0o7777), 0));
    return if (e == .SUCCESS) null else e;
}

/// Moves a name between two parents below the root.
pub fn renameAt(p: Parent, q: Parent) ?sys.Errno {
    if (memfs.isMem(p.fd) or memfs.isMem(q.fd)) return memfs.renameAt(p, q);
    if (comptime on_free) return .NOSYS;
    if (comptime on_win) return win.renameAt(p, q);
    if (comptime on_wasi) return wfs.renameAt(p, q);
    const e = linux.errno(linux.renameat(p.fd, p.base, q.fd, q.base));
    return if (e == .SUCCESS) null else e;
}

/// Normalizes a path or gives the error of an escape.
pub fn need(it: *Interp, path: []const u8) Error![]const u8 {
    try noUser(it, path);
    return (try normal(it, path)) orelse escaped(it, path);
}

/// `need` for `file normalize`: `..` above the root stays at the root.
pub fn needClamp(it: *Interp, path: []const u8) Error![]const u8 {
    try noUser(it, path);
    return (try normalClamp(it, path, true)) orelse escaped(it, path);
}
