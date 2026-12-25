//! `file link`, `file readlink`, `file attributes`, and `file atime` and
//! `file mtime` with a new time, on Linux, macOS, and Windows.
//!
//! Each call works on the descriptor of the parent folder and the last
//! name, from `fsroot.parentOf`, with the `*at` system calls: `symlinkat`,
//! `linkat`, `readlinkat`, `utimensat`, `fchmodat2`, and `fchownat`. So a
//! call in the root folder stays below the root, as each other call of
//! `file` does. In the root folder each change has AT_SYMLINK_NOFOLLOW:
//! a symbolic link of the host there never takes a change to a file
//! outside the root. The root folder has no new links: each open there refuses
//! a symbolic link, so a link has no use there. `file readlink` there
//! gives the error of a file that is not a link, so the text of a link
//! that the host made stays hidden.
//!
//! The names of `-owner` and `-group` come from `/etc/passwd` and
//! `/etc/group` of the host on Linux, since ztcl links no C library there:
//! in host mode and below a root folder, as Tcl gives them. A user or a
//! group with no line there shows as its number. On macOS the users and
//! groups are in Directory Services, not in those files, so the names
//! come from `getpwuid_r`, `getpwnam_r`, `getgrgid_r`, and `getgrnam_r`
//! of libSystem, which each program of macOS links.
//!
//! On Windows the calls are those of tclsh there, in host mode, with the
//! functions of `fsroot_windows.zig`: a junction to a folder, a hard
//! link or a symbolic link to a file, the target of a junction, the
//! attributes `-archive`, `-hidden`, `-longname`, `-readonly`,
//! `-shortname`, and `-system`, and the times.
// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const fsroot = @import("fsroot.zig");
const sys = @import("sys.zig");
const Value = value.Value;
const Interp = interp.Interp;
const Error = interp.Error;
const os = sys.os;

/// True on the targets of this file.
pub const supported = builtin.os.tag == .linux or builtin.os.tag == .macos;
const on_windows = builtin.os.tag == .windows;

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn errnoOf(rc: usize) ?sys.Errno {
    const e = os.errno(rc);
    return if (e == .SUCCESS) null else e;
}

/// The parent folder of the path `name`, or the POSIX error of `what`.
fn parent(it: *Interp, name: []const u8, what: []const u8) Error!fsroot.Parent {
    const rel = try fsroot.need(it, name);
    return switch (try fsroot.parentOf(it, rel)) {
        .ok => |p| p,
        .err => |e| fsroot.posixError(it, e, what),
    };
}

/// The data of `name`, or the error `could not read "NAME": ...`.
fn info(it: *Interp, name: []const u8) Error!fsroot.Info {
    const rel = try fsroot.need(it, name);
    return switch (try fsroot.stat(it, rel)) {
        .ok => |x| x,
        .err => |e| fsroot.posixError(it, e, try std.fmt.allocPrint(it.alloc(), "could not read \"{s}\": ", .{name})),
    };
}

/// The flags of a change: in the root folder no symlink is followed,
/// and host mode follows them, as tclsh does.
fn noFollow(it: *const Interp) u32 {
    return if (it.fs.host) 0 else @intCast(os.AT.SYMLINK_NOFOLLOW);
}

/// A test hook: true takes the path of a Linux kernel with no
/// `fchmodat2` (before 6.6) in the root folder.
pub var test_no_fchmodat2 = false;

/// A change of the permissions of the name of `p`. Host mode follows a
/// symbolic link, as tclsh does. The root folder never follows one:
/// `fchmodat2` with AT_SYMLINK_NOFOLLOW, and on a kernel with no
/// `fchmodat2`, a descriptor of the name with O_PATH and O_NOFOLLOW and
/// a `fchmodat` of its `/proc/self/fd` name. With no `/proc`, the
/// change is an error: no call there refuses a link.
fn chmodAt(it: *Interp, p: fsroot.Parent, name: []const u8, mode: u32) Error!?sys.Errno {
    const flags = noFollow(it);
    if (builtin.os.tag == .macos) {
        // With AT_SYMLINK_NOFOLLOW, macOS changes the permissions of a
        // symbolic link itself and gives no error. The root jail
        // refuses the link first, as Linux does. A link that replaces the
        // file after this check gets the change itself,
        // and its target does not.
        if (flags != 0) {
            var st: std.c.Stat = undefined;
            if (errnoOf(os.statAt(p.fd, p.base, &st))) |e| return e;
            if (st.mode & 0o170000 == 0o120000) return .ACCES;
        }
        return errnoOf(os.fchmodat2(p.fd, p.base, @intCast(mode), flags));
    }
    if (flags == 0) return errnoOf(os.fchmodat(p.fd, p.base, mode));
    if (!test_no_fchmodat2) {
        const e = errnoOf(os.fchmodat2(p.fd, p.base, mode, flags)) orelse return null;
        // A symbolic link: the root jail refuses it.
        if (e == .OPNOTSUPP) return .ACCES;
        if (e != .NOSYS) return e;
    }
    return chmodByFd(it, p, name, mode);
}

/// Gives the copy `rel` the permission bits `mode` of its source, as
/// CopyFileAtts of Tcl 8.6 (unix/tclUnixFCmd.c). A failure leaves the
/// bits of the new file.
pub fn copyMode(it: *Interp, rel: []const u8, mode: u32) Error!void {
    if (comptime !supported or on_windows) return;
    const p = switch (try fsroot.parentOf(it, rel)) {
        .ok => |x| x,
        .err => return,
    };
    defer sys.close(p.fd);
    _ = try chmodAt(it, p, rel, mode & 0o7777);
}

/// Gives the owner read, write, and search on the folder `rel` before a
/// `file delete -force` reads it, as DoRemoveDirectory of Tcl 8.6
/// (unix/tclUnixFCmd.c). An error leaves the folder as it was: the
/// read that follows gives it.
pub fn openForDelete(it: *Interp, rel: []const u8, mode: u32) Error!void {
    if (comptime !supported or on_windows) return;
    if (mode & 0o700 == 0o700) return;
    const p = switch (try fsroot.parentOf(it, rel)) {
        .ok => |x| x,
        .err => return,
    };
    defer sys.close(p.fd);
    _ = try chmodAt(it, p, rel, (mode & 0o7777) | 0o700);
}

/// The path of `chmodAt` with no `fchmodat2`, on Linux.
fn chmodByFd(it: *Interp, p: fsroot.Parent, name: []const u8, mode: u32) Error!?sys.Errno {
    const rc = os.openat(p.fd, p.base, .{ .PATH = true, .NOFOLLOW = true, .CLOEXEC = true }, 0);
    if (errnoOf(rc)) |e| return e;
    const fd: i32 = @intCast(rc);
    defer _ = os.close(fd);
    var st: os.Statx = undefined;
    // AT_EMPTY_PATH: the data of the descriptor itself.
    if (errnoOf(os.statx(fd, "", 0x1000, .{ .TYPE = true }, &st))) |e| return e;
    if (st.mode & 0o170000 == 0o120000) return .ACCES;
    var buf: [32:0]u8 = undefined;
    const path = std.fmt.bufPrintSentinel(&buf, "/proc/self/fd/{d}", .{fd}, 0) catch unreachable;
    const e = errnoOf(os.fchmodat(os.AT.FDCWD, path, mode)) orelse return null;
    if (e == .NOENT) return it.failCode("POSIX ENOSYS {function not implemented}", "could not set permissions for file \"{s}\": the system has no safe call for a change in the root folder", .{name});
    return e;
}

// ---- Times ----

/// `file atime NAME TIME` and `file mtime NAME TIME`: sets the time and
/// gives it. The other time stays.
pub fn setTime(it: *Interp, sub: []const u8, name: []const u8, time: Value) Error!Value {
    const t = try it.int(time);
    if (comptime on_windows) return setTimeWin(it, sub, name, t);
    if (comptime !supported) return it.fail("file {s} with a new time is not available on this platform", .{sub});
    const st = try info(it, name);
    var times: [2]os.timespec = .{
        .{ .sec = @intCast(st.atime), .nsec = 0 },
        .{ .sec = @intCast(st.mtime), .nsec = 0 },
    };
    times[if (eql(sub, "atime")) 0 else 1] = .{ .sec = @intCast(t), .nsec = 0 };
    const what = try std.fmt.allocPrint(it.alloc(), "could not set {s} time for file \"{s}\": ", .{ if (eql(sub, "atime")) "access" else "modification", name });
    const p = try parent(it, name, what);
    defer sys.close(p.fd);
    if (errnoOf(os.utimensat(p.fd, p.base, &times, noFollow(it)))) |e| return fsroot.posixError(it, e, what);
    return .{ .int = t };
}

// ---- Links ----

/// `file link ?-symbolic|-hard? LINK ?TARGET?`.
pub fn link(it: *Interp, args: []const Value) Error!Value {
    if (args.len < 1 or args.len > 3) return it.wrongArgs("file link ?-linktype? linkname ?target?");
    if (args.len == 1) return readLink(it, try it.str(args[0]));
    var kind: enum { any, symbolic, hard } = .any;
    var at: usize = 0;
    if (args.len == 3) {
        const o = try it.str(args[0]);
        if (o.len > 1 and std.mem.startsWith(u8, "-symbolic", o)) {
            kind = .symbolic;
        } else if (o.len > 1 and std.mem.startsWith(u8, "-hard", o)) {
            kind = .hard;
        } else return it.failWords(&.{ "TCL", "LOOKUP", "INDEX", "option", o }, "bad option \"{s}\": must be -symbolic or -hard", .{o});
        at = 1;
    }
    const name = try it.str(args[at]);
    const target = try it.str(args[at + 1]);
    if (comptime !supported and !on_windows) return it.failCode("POSIX EACCES {permission denied}", "could not create new link \"{s}\": links are not available on this platform", .{name});
    const a = it.alloc();
    // The name must not exist, and the target must, as in Tcl. The root
    // folder gives these errors first too: they tell only what a script
    // there can see.
    if (try exists(it, name)) return it.failCode("POSIX EEXIST {file already exists}", "could not create new link \"{s}\": that path already exists", .{name});
    if (!try exists(it, dirname(name))) return it.failCode("POSIX ENOENT {no such file or directory}", "could not create new link \"{s}\": no such file or directory", .{name});
    // A relative target of a symbolic link is a path from the folder of
    // the link, as the link reads it (fCmd-28.21); a hard link takes it
    // from the current folder.
    const seen = if (!on_windows and kind != .hard and target.len > 0 and target[0] != '/')
        try std.fmt.allocPrint(a, "{s}/{s}", .{ dirname(name), target })
    else
        target;
    if (!try exists(it, seen)) {
        return it.failCode("POSIX ENOENT {no such file or directory}", "could not create new link \"{s}\": target \"{s}\" doesn't exist", .{ name, target });
    }
    if (!it.fs.host) return it.failCode("POSIX EACCES {permission denied}", "could not create new link \"{s}\": links are not available in the root folder", .{name});
    const what = try std.fmt.allocPrint(a, "could not create new link \"{s}\" pointing to \"{s}\": ", .{ name, target });
    if (comptime on_windows) {
        const t = try parent(it, target, what);
        defer sys.close(t.fd);
        const l = try parent(it, name, what);
        defer sys.close(l.fd);
        const how: win.LinkKind = switch (kind) {
            .any => .any,
            .symbolic => .symbolic,
            .hard => .hard,
        };
        if (win.linkAt(t, l, how)) |e| return fsroot.posixError(it, e, what);
        return args[at + 1];
    }
    const p = try parent(it, name, what);
    defer sys.close(p.fd);
    if (kind != .hard) {
        const tz = try a.dupeSentinel(u8, target, 0);
        const e = errnoOf(os.symlinkat(tz, p.fd, p.base)) orelse return args[at + 1];
        if (kind == .symbolic) return fsroot.posixError(it, e, what);
    }
    // A hard link of the target: the target is a path of this mode.
    const q = try parent(it, target, what);
    defer sys.close(q.fd);
    if (errnoOf(os.linkat(q.fd, q.base, p.fd, p.base, 0))) |e| return fsroot.posixError(it, e, what);
    return args[at + 1];
}

fn dirname(p: []const u8) []const u8 {
    const k = std.mem.lastIndexOfScalar(u8, p, '/') orelse return ".";
    return if (k == 0) "/" else p[0..k];
}

/// True when `name` names a file of any kind, a link included.
fn exists(it: *Interp, name: []const u8) Error!bool {
    const rel = (try fsroot.normal(it, name)) orelse return false;
    return switch (try fsroot.stat(it, rel)) {
        .ok => true,
        .err => false,
    };
}

/// `file readlink NAME`: the text of the symbolic link NAME.
pub fn readLink(it: *Interp, name: []const u8) Error!Value {
    const what = try std.fmt.allocPrint(it.alloc(), "could not read link \"{s}\": ", .{name});
    if (comptime on_windows) return readLinkWin(it, name, what);
    if (comptime !supported) return it.failCode("POSIX EACCES {permission denied}", "could not read link \"{s}\": links are not available on this platform", .{name});
    // The root folder has no links for a script: a name there reads as a
    // file that is not a link, and the text of a link stays hidden.
    if (!it.fs.host) {
        if (try exists(it, name)) return it.failCode("POSIX EINVAL {invalid argument}", "could not read link \"{s}\": invalid argument", .{name});
        return it.failCode("POSIX ENOENT {no such file or directory}", "could not read link \"{s}\": no such file or directory", .{name});
    }
    const p = try parent(it, name, what);
    defer sys.close(p.fd);
    var buf: [4096]u8 = undefined;
    const rc = os.readlinkat(p.fd, p.base, &buf, buf.len);
    if (errnoOf(rc)) |e| return fsroot.posixError(it, e, what);
    return .{ .str = try it.alloc().dupe(u8, buf[0..rc]) };
}

/// `file readlink NAME` on Windows, as in tclsh there: the target of a
/// junction of the host (`fsroot_windows.junctionAt`). A file is
/// ENOTDIR, and a folder that is no junction, also a symbolic link to a
/// folder, is EINVAL. The root folder has no links, as on Linux.
fn readLinkWin(it: *Interp, name: []const u8, what: []const u8) Error!Value {
    if (!it.fs.host) {
        if (try exists(it, name)) return it.failCode("POSIX EINVAL {invalid argument}", "could not read link \"{s}\": invalid argument", .{name});
        return it.failCode("POSIX ENOENT {no such file or directory}", "could not read link \"{s}\": no such file or directory", .{name});
    }
    const p = try parent(it, name, what);
    defer sys.close(p.fd);
    return switch (try win.junctionAt(it.alloc(), p)) {
        .ok => |t| .{ .str = t },
        .err => |e| fsroot.posixError(it, e, what),
    };
}

// ---- Attributes ----

const macattr = @import("macattr.zig");

/// The options of `file attributes`: three on each POSIX host, and the
/// five of macOS after them, in the order of tclsh (macattr.zig).
const attr_names = if (macattr.on)
    [_][]const u8{ "-group", "-owner", "-permissions", "-readonly", "-creator", "-type", "-hidden", "-rsrclength" }
else
    [_][]const u8{ "-group", "-owner", "-permissions" };
const attr_list = if (macattr.on) "-group, -owner, -permissions, -readonly, -creator, -type, -hidden, or -rsrclength" else "-group, -owner, or -permissions";
/// The attributes of macOS that a folder has: -readonly and -hidden.
fn forFolder(k: usize) bool {
    return k < 4 or k == 6;
}

/// `file attributes NAME ?OPTION? ?OPTION VALUE ...?`.
pub fn attributes(it: *Interp, args: []const Value) Error!Value {
    if (args.len < 1) return it.wrongArgs("file attributes name ?-option value ...?");
    const name = try it.str(args[0]);
    if (comptime on_windows) return attributesWin(it, name, args[1..]);
    if (comptime !supported) return it.fail("file attributes is not available on this platform", .{});
    const a = it.alloc();
    if (args.len == 1) {
        const st = try info(it, name);
        var out: [2 * attr_names.len]Value = undefined;
        var n: usize = 0;
        for (attr_names, 0..) |an, k| {
            if (fsroot.isDir(st.mode) and !forFolder(k)) continue;
            out[n] = .{ .str = an };
            out[n + 1] = try getAny(it, name, k, st);
            n += 2;
        }
        return value.newList(a, out[0..n]);
    }
    if (args.len == 2) return getAny(it, name, try option(it, args[1]), try info(it, name));
    if (args.len % 2 == 0) return it.fail("wrong # args: must be \"file attributes name ?-option value ...?\"", .{});
    var k: usize = 1;
    while (k < args.len) : (k += 2) _ = try option(it, args[k]);
    k = 1;
    // A change reads the file only for a symbolic mode: the errors of a
    // missing file are those of the change, as in Tcl.
    while (k < args.len) : (k += 2) {
        const o = try option(it, args[k]);
        if (o >= 3) try macSet(it, name, o, args[k + 1]) else try set(it, name, o, try it.str(args[k + 1]));
    }
    return Value.empty;
}

fn getAny(it: *Interp, name: []const u8, k: usize, st: fsroot.Info) Error!Value {
    return if (k >= 3) macGet(it, name, k, st) else get(it, k, st);
}

/// A descriptor of the file `name`, for the attributes of macOS.
fn macOpen(it: *Interp, name: []const u8) Error!i32 {
    const rel = try fsroot.need(it, name);
    return switch (try fsroot.openRel(it, rel, .{}, 0)) {
        .fd => |x| x,
        .err => |e| fsroot.posixError(it, e, try std.fmt.allocPrint(it.alloc(), "could not read \"{s}\": ", .{name})),
    };
}

fn macFail(it: *Interp, e: c_int) Error {
    return fsroot.posixError(it, @fromBackingInt(@intCast(e)), "");
}

fn macGet(it: *Interp, name: []const u8, k: usize, st: fsroot.Info) Error!Value {
    if (comptime !macattr.on) unreachable;
    if (fsroot.isDir(st.mode) and !forFolder(k)) return it.failCode("POSIX EISDIR {is a directory}", "invalid attribute: is a directory", .{});
    const fd = try macOpen(it, name);
    defer sys.close(fd);
    const at = switch (macattr.read(fd)) {
        .ok => |x| x,
        .err => |e| return macFail(it, e),
    };
    const a = it.alloc();
    return switch (k) {
        3 => .{ .int = @intFromBool(at.readonly()) },
        4, 5 => blk: {
            // Each byte is one character, as Tcl shows a Mac type.
            const b = if (k == 4) at.creatorOf() else at.typeOf();
            var out: std.ArrayList(u8) = .empty;
            for (b) |ch| {
                var u: [4]u8 = undefined;
                const n = std.unicode.utf8Encode(ch, &u) catch unreachable;
                try out.appendSlice(a, u[0..n]);
            }
            break :blk .{ .str = out.items };
        },
        6 => .{ .int = @intFromBool(at.hidden()) },
        else => .{ .int = @intCast(at.rsrc) },
    };
}

fn macSet(it: *Interp, name: []const u8, k: usize, v: Value) Error!void {
    if (comptime !macattr.on) unreachable;
    const st = try info(it, name);
    if (fsroot.isDir(st.mode) and !forFolder(k)) return it.failCode("POSIX EISDIR {is a directory}", "invalid attribute: is a directory", .{});
    var buf: [4]u8 = undefined;
    // The value is checked before the file opens.
    var bytes: []const u8 = "";
    var flag = false;
    switch (k) {
        3, 6 => flag = try @import("expr.zig").truthy(it, v),
        4, 5 => {
            const t = try it.str(v);
            bytes = macattr.code(t, &buf) orelse return it.failCode("MAC_TYPE", "expected Macintosh OS type but got \"{s}\": ", .{t});
        },
        else => {
            if (try it.int(v) != 0) return it.failCode("TCL OPERATION SETRSRCLENGTH NOT_SUPPORTED", "setting nonzero rsrclength not supported", .{});
        },
    }
    // The calls below change a file through a descriptor that is open for
    // reading only, which a read-only folder allows.
    if (!fsroot.canChange(it, try fsroot.need(it, name)))
        return fsroot.posixError(it, .ACCES, try std.fmt.allocPrint(it.alloc(), "could not set attributes of \"{s}\": ", .{name}));
    const fd = try macOpen(it, name);
    defer sys.close(fd);
    const e = switch (k) {
        3 => macattr.setReadonly(fd, flag),
        4, 5 => macattr.setCode(fd, k == 4, bytes),
        6 => macattr.setHidden(fd, flag),
        else => macattr.clearRsrc(fd),
    };
    if (e != 0) return macFail(it, e);
}

/// The index of an option name or of a unique prefix of one.
fn option(it: *Interp, v: Value) Error!usize {
    const o = try it.str(v);
    var hit: ?usize = null;
    for (attr_names, 0..) |n, k| {
        if (eql(n, o)) return k;
        if (o.len > 1 and std.mem.startsWith(u8, n, o)) hit = if (hit == null) k else attr_names.len;
    }
    if (hit) |k| if (k < attr_names.len) return k;
    return it.failWords(&.{ "TCL", "LOOKUP", "INDEX", "option", o }, "bad option \"{s}\": must be " ++ attr_list, .{o});
}

fn get(it: *Interp, k: usize, st: fsroot.Info) Error!Value {
    const a = it.alloc();
    return switch (k) {
        0 => .{ .str = try nameOf(it, "/etc/group", st.gid) },
        1 => .{ .str = try nameOf(it, "/etc/passwd", st.uid) },
        else => blk: {
            // The form of `%0#5lo` in Tcl: a leading 0, at least 5 digits,
            // of the mode masked with 0x7FFF, as GetPermissionsAttribute
            // of Tcl (unix/tclUnixFCmd.c): a folder keeps its type bit,
            // 040755.
            if (it.tcl9()) {
                // Tcl 9.1 writes the prefix 0o: 0o472, and 00000 for none.
                const m = st.mode & 0o77777;
                if (m == 0) break :blk .{ .str = "00000" };
                const o9 = try std.fmt.allocPrint(a, "{o}", .{m});
                if (o9.len >= 3) break :blk .{ .str = try std.mem.concat(a, u8, &.{ "0o", o9 }) };
                break :blk .{ .str = try std.mem.concat(a, u8, &.{ "0o", "000"[0 .. 3 - o9.len], o9 }) };
            }
            const o = try std.fmt.allocPrint(a, "0{o}", .{st.mode & 0o77777});
            if (o.len >= 5) break :blk .{ .str = o };
            break :blk .{ .str = try std.mem.concat(a, u8, &.{ "00000"[0 .. 5 - o.len], o }) };
        },
    };
}

fn set(it: *Interp, name: []const u8, k: usize, v: []const u8) Error!void {
    const a = it.alloc();
    switch (k) {
        0, 1 => {
            const db = if (k == 0) "/etc/group" else "/etc/passwd";
            const id = std.fmt.parseInt(u32, v, 10) catch (try idOf(it, db, v)) orelse {
                if (k == 0) return it.failCode("TCL OPERATION SETGRP NO_GROUP", "could not set group for file \"{s}\": group \"{s}\" does not exist", .{ name, v });
                return it.failCode("TCL OPERATION SETOWN NO_USER", "could not set owner for file \"{s}\": user \"{s}\" does not exist", .{ name, v });
            };
            const what = try std.fmt.allocPrint(a, "could not set {s} for file \"{s}\": ", .{ if (k == 0) "group" else "owner", name });
            const p = try parent(it, name, what);
            defer sys.close(p.fd);
            const none: u32 = std.math.maxInt(u32);
            const rc = if (k == 0) os.fchownat(p.fd, p.base, none, id, noFollow(it)) else os.fchownat(p.fd, p.base, id, none, noFollow(it));
            if (errnoOf(rc)) |e| return fsroot.posixError(it, e, what);
        },
        else => {
            const mode = try modeInt(it, v) orelse permissions(v, (try info(it, name)).mode & 0o7777) orelse return it.failCode("TCL VALUE PERMISSION", "unknown permission string format \"{s}\"", .{v});
            const what = try std.fmt.allocPrint(a, "could not set permissions for file \"{s}\": ", .{name});
            const p = try parent(it, name, what);
            defer sys.close(p.fd);
            if (try chmodAt(it, p, name, mode)) |e| return fsroot.posixError(it, e, what);
        },
    }
}

/// The mode of an integer in the forms of the release, as its low 12
/// bits, or null for another text. Tcl 8.6 reads the low 64 bits of an
/// integer up to 2^64-1.
fn modeInt(it: *Interp, s: []const u8) Error!?u32 {
    const v = try it.modeValue(.{ .str = s });
    const n = (if (it.tcl9()) v.asIntStrict() else try @import("bigint.zig").wide86(it, v)) orelse return null;
    return @intCast(n & 0o7777);
}

/// The mode of nine characters such as `rwxr-x---`. An `s` or a `t` in
/// place of an `x` also sets the bit of set-user-ID, of set-group-ID, or
/// the sticky bit, and `S` or `T` sets only that bit.
fn letters(s: []const u8) ?u32 {
    if (s.len != 9) return null;
    var mode: u32 = 0;
    for (s, 0..) |c, k| {
        const bit = @as(u32, 1) << @intCast(8 - k);
        const special = @as(u32, 0o4000) >> @intCast(k / 3);
        const low: u8 = if (k == 8) 't' else 's';
        if (c == "rwxrwxrwx"[k]) {
            mode |= bit;
        } else if (k % 3 == 2 and c == low) {
            mode |= bit | special;
        } else if (k % 3 == 2 and c == std.ascii.toUpper(low)) {
            mode |= special;
        } else if (c != '-') return null;
    }
    return mode;
}

/// The mode of a permission string of Tcl that is no integer: nine
/// characters such as `rwxr-x---`, or symbolic changes such as
/// `u+x,go-w` to the mode `old`. Null for another form.
pub fn permissions(s: []const u8, old: u32) ?u32 {
    if (letters(s)) |mode| return mode;
    var mode = old;
    var i: usize = 0;
    while (i < s.len) {
        var who: u32 = 0;
        while (i < s.len and std.mem.indexOfScalar(u8, "ugoa", s[i]) != null) : (i += 1) {
            who |= switch (s[i]) {
                'u' => 0o4700,
                'g' => 0o2070,
                'o' => 0o1007,
                else => 0o7777,
            };
        }
        // A who with no operator at the end changes nothing, as in Tcl.
        if (i == s.len) return mode;
        if (who == 0) who = 0o7777;
        if (std.mem.indexOfScalar(u8, "+-=", s[i]) == null) return null;
        const op = s[i];
        i += 1;
        var bits: u32 = 0;
        while (i < s.len and s[i] != ',') : (i += 1) {
            bits |= switch (s[i]) {
                'r' => 0o444,
                'w' => 0o222,
                'x' => 0o111,
                's' => 0o6000,
                't' => 0o1000,
                else => return null,
            };
        }
        bits &= who;
        switch (op) {
            '+' => mode |= bits,
            '-' => mode &= ~bits,
            else => mode = (mode & ~who) | bits,
        }
        // The comma. One at the end is fine, as in Tcl.
        i += 1;
    }
    return mode;
}

/// The name of the ID `id` in `/etc/passwd` or `/etc/group`, or the
/// number when no line has it.
fn nameOf(it: *Interp, db: []const u8, id: u32) Error![]const u8 {
    var buf: [16]u8 = undefined;
    const key = std.fmt.bufPrint(&buf, "{d}", .{id}) catch unreachable;
    if (builtin.os.tag == .macos) {
        if (macdb.name(eql(db, "/etc/group"), id)) |n| return it.alloc().dupe(u8, n);
        return it.alloc().dupe(u8, key);
    }
    if (try field(it, db, 2, key, 0)) |n| return n;
    return it.alloc().dupe(u8, key);
}

/// The ID of `name` in `/etc/passwd` or `/etc/group`, or null.
fn idOf(it: *Interp, db: []const u8, name: []const u8) Error!?u32 {
    if (builtin.os.tag == .macos) {
        var z: [256]u8 = undefined;
        if (name.len >= z.len) return null;
        @memcpy(z[0..name.len], name);
        z[name.len] = 0;
        return macdb.id(eql(db, "/etc/group"), z[0..name.len :0]);
    }
    const v = (try field(it, db, 0, name, 2)) orelse return null;
    return std.fmt.parseInt(u32, v, 10) catch null;
}

/// The users and groups of Directory Services on macOS, through the
/// reentrant calls of libSystem. The name lives in a buffer of the
/// thread until the next call.
const macdb = struct {
    const Passwd = extern struct {
        name: ?[*:0]const u8,
        passwd: ?[*:0]const u8,
        uid: u32,
        gid: u32,
        change: isize,
        class: ?[*:0]const u8,
        gecos: ?[*:0]const u8,
        dir: ?[*:0]const u8,
        shell: ?[*:0]const u8,
        expire: isize,
    };
    const Group = extern struct {
        name: ?[*:0]const u8,
        passwd: ?[*:0]const u8,
        gid: u32,
        mem: ?[*]?[*:0]const u8,
    };
    extern "c" fn getpwuid_r(uid: u32, pw: *Passwd, buf: [*]u8, len: usize, out: *?*Passwd) c_int;
    extern "c" fn getpwnam_r(name: [*:0]const u8, pw: *Passwd, buf: [*]u8, len: usize, out: *?*Passwd) c_int;
    extern "c" fn getgrgid_r(gid: u32, gr: *Group, buf: [*]u8, len: usize, out: *?*Group) c_int;
    extern "c" fn getgrnam_r(name: [*:0]const u8, gr: *Group, buf: [*]u8, len: usize, out: *?*Group) c_int;

    threadlocal var buf: [16384]u8 = undefined;

    /// The name of the user or the group `n`, or null.
    fn name(group: bool, n: u32) ?[]const u8 {
        if (group) {
            var g: Group = undefined;
            var out: ?*Group = null;
            if (getgrgid_r(n, &g, &buf, buf.len, &out) != 0) return null;
            const r = out orelse return null;
            return std.mem.span(r.name orelse return null);
        }
        var p: Passwd = undefined;
        var out: ?*Passwd = null;
        if (getpwuid_r(n, &p, &buf, buf.len, &out) != 0) return null;
        const r = out orelse return null;
        return std.mem.span(r.name orelse return null);
    }

    /// The ID of the user or the group `n`, or null.
    fn id(group: bool, n: [:0]const u8) ?u32 {
        if (group) {
            var g: Group = undefined;
            var out: ?*Group = null;
            if (getgrnam_r(n.ptr, &g, &buf, buf.len, &out) != 0) return null;
            return (out orelse return null).gid;
        }
        var p: Passwd = undefined;
        var out: ?*Passwd = null;
        if (getpwnam_r(n.ptr, &p, &buf, buf.len, &out) != 0) return null;
        return (out orelse return null).uid;
    }

    /// The home folder of the user `n`, or null.
    fn home(n: [:0]const u8) ?[]const u8 {
        var p: Passwd = undefined;
        var out: ?*Passwd = null;
        if (getpwnam_r(n.ptr, &p, &buf, buf.len, &out) != 0) return null;
        const r = out orelse return null;
        return std.mem.span(r.dir orelse return null);
    }
};

/// The home folder of the user `user` from the user list of macOS, or null.
/// `/etc/passwd` has only the users of the system there.
pub fn macHome(it: *Interp, user: []const u8) Error!?[]const u8 {
    if (comptime !@import("builtin").os.tag.isDarwin()) return null;
    if (std.mem.indexOfScalar(u8, user, 0) != null) return null;
    const h = macdb.home(try it.alloc().dupeSentinel(u8, user, 0)) orelse return null;
    return try it.alloc().dupe(u8, h);
}

/// Field `want` of the first line of the file `db` whose field `at` is
/// `key`, with `:` between the fields.
fn field(it: *Interp, db: []const u8, at: usize, key: []const u8, want: usize) Error!?[]const u8 {
    // The lists of the host, also below a root folder (unixFCmd.test
    // 13.2 and 16.1).
    const fd = switch (try fsroot.openHostFile(it, db)) {
        .fd => |x| x,
        .err => return null,
    };
    defer sys.close(fd);
    var text: std.ArrayList(u8) = .empty;
    var buf: [4096]u8 = undefined;
    while (text.items.len < 1 << 22) {
        const n = switch (sys.readFile(fd, &buf)) {
            .n => |x| x,
            .err => return null,
        };
        if (n == 0) break;
        try text.appendSlice(it.alloc(), buf[0..n]);
    }
    var lines = std.mem.splitScalar(u8, text.items, '\n');
    while (lines.next()) |line| {
        var fields: [7][]const u8 = @splat("");
        var it_f = std.mem.splitScalar(u8, line, ':');
        var k: usize = 0;
        while (it_f.next()) |f| : (k += 1) {
            if (k < fields.len) fields[k] = f;
        }
        if (k <= @max(at, want) or !eql(fields[at], key)) continue;
        return try it.alloc().dupe(u8, fields[want]);
    }
    return null;
}

// ---- Windows ----

const win = if (on_windows) @import("fsroot_windows.zig") else struct {};

/// The seconds from 1601, the start of a time of Windows, to 1970.
const win_epoch: i64 = 11644473600;

/// `file atime NAME TIME` and `file mtime NAME TIME` on Windows: the
/// time of FILE_BASIC_INFORMATION, through a handle of the jail. The
/// other times stay. A read-only file and a folder get a new time too, as
/// in Tcl.
fn setTimeWin(it: *Interp, sub: []const u8, name: []const u8, t: i64) Error!Value {
    _ = try info(it, name);
    const what = try std.fmt.allocPrint(it.alloc(), "could not set {s} time for file \"{s}\": ", .{ if (eql(sub, "atime")) "access" else "modification", name });
    const ft = std.math.mul(i64, std.math.add(i64, t, win_epoch) catch return fsroot.posixError(it, .INVAL, what), 10_000_000) catch return fsroot.posixError(it, .INVAL, what);
    // A time of 0 or less keeps the old time, so it has no meaning here.
    if (ft <= 0) return fsroot.posixError(it, .INVAL, what);
    var b: win.Basic = .{ .creation = 0, .access = 0, .write = 0, .change = 0, .attributes = 0 };
    if (eql(sub, "atime")) b.access = ft else b.write = ft;
    const p = try parent(it, name, what);
    defer sys.close(p.fd);
    switch (win.basicAt(p, &b)) {
        .ok => {},
        .err => |e| return fsroot.posixError(it, e, what),
    }
    return .{ .int = t };
}

/// The options of `file attributes` on Windows, as in Tcl, and the bit of
/// each flag. `-longname` and `-shortname` are names, with no bit.
const win_attr_names = [_][]const u8{ "-archive", "-hidden", "-longname", "-readonly", "-shortname", "-system" };
const win_attr_bits = [_]u32{ 0x20, 0x2, 0, 0x1, 0, 0x4 };
/// The flags that a change keeps: read-only, hidden, system, archive,
/// temporary, offline, and not content indexed.
const win_attr_keep: u32 = 0x1 | 0x2 | 0x4 | 0x20 | 0x100 | 0x1000 | 0x2000;

/// True when the file `name` has the hidden flag of Windows, for `glob
/// -types hidden` (filename-12.1.4 of Tcl 9.1). A file that cannot be
/// read has no flag.
pub fn hiddenWin(it: *Interp, name: []const u8) Error!bool {
    if (comptime !on_windows) return false;
    const rel = try fsroot.need(it, name);
    const b = if (!it.fs.host and rel.len == 0) win.rootBasic(it) else blk: {
        const p = switch (try fsroot.parentOf(it, rel)) {
            .ok => |x| x,
            .err => return false,
        };
        defer sys.close(p.fd);
        break :blk win.basicAt(p, null);
    };
    return switch (b) {
        .ok => |x| x.attributes & 0x2 != 0,
        .err => false,
    };
}

/// `file attributes NAME ?OPTION? ?OPTION VALUE ...?` on Windows.
/// `-longname` gives NAME. `-shortname` gives NAME with the 8.3 name of
/// its last part in host mode, when the volume keeps one. The root
/// folder has no 8.3 names (an open of one is an error), so there it
/// gives NAME too.
fn attributesWin(it: *Interp, name: []const u8, opts: []const Value) Error!Value {
    const a = it.alloc();
    _ = try info(it, name);
    const what = try std.fmt.allocPrint(a, "could not read \"{s}\": ", .{name});
    // The root folder has no parent in the root: its own handle gives its
    // data, for reading only (winFCmd-11.6).
    const top = !it.fs.host and (try fsroot.need(it, name)).len == 0;
    const p: fsroot.Parent = if (top) .{ .fd = -1, .base = "" } else try parent(it, name, what);
    defer if (!top) sys.close(p.fd);
    const b = switch (if (top) win.rootBasic(it) else win.basicAt(p, null)) {
        .ok => |x| x,
        .err => |e| return fsroot.posixError(it, e, what),
    };
    if (opts.len == 0) {
        var out: [12]Value = undefined;
        for (win_attr_names, 0..) |n, k| {
            out[2 * k] = .{ .str = n };
            out[2 * k + 1] = try getWin(it, k, name, p, b);
        }
        return value.newList(a, &out);
    }
    if (opts.len == 1) return getWin(it, try optionWin(it, opts[0]), name, p, b);
    var k: usize = 0;
    while (k < opts.len) : (k += 2) _ = try optionWin(it, opts[k]);
    if (opts.len % 2 == 1) return it.failCode("TCL OPERATION FATTR NOVALUE", "value for \"{s}\" missing", .{try it.str(opts[opts.len - 1])});
    var bits = b.attributes & win_attr_keep;
    k = 0;
    while (k < opts.len) : (k += 2) {
        const i = try optionWin(it, opts[k]);
        if (win_attr_bits[i] == 0) return it.failCode("POSIX EINVAL {invalid argument}", "cannot set attribute \"{s}\" for file \"{s}\": attribute is readonly", .{ win_attr_names[i], name });
        if (try @import("expr.zig").truthy(it, opts[k + 1])) bits |= win_attr_bits[i] else bits &= ~win_attr_bits[i];
    }
    // 0 keeps the attributes, so no flag at all is FILE_ATTRIBUTE_NORMAL.
    const new: win.Basic = .{ .creation = 0, .access = 0, .write = 0, .change = 0, .attributes = if (bits == 0) 0x80 else bits };
    const set_what = try std.fmt.allocPrint(a, "could not set attributes for file \"{s}\": ", .{name});
    if (top) return fsroot.posixError(it, .ACCES, set_what);
    switch (win.basicAt(p, &new)) {
        .ok => {},
        .err => |e| return fsroot.posixError(it, e, set_what),
    }
    return Value.empty;
}

/// The index of an option of `attributesWin`, or of a prefix of one
/// option only.
fn optionWin(it: *Interp, v: Value) Error!usize {
    const o = try it.str(v);
    var hit: usize = 0;
    var count: usize = 0;
    for (win_attr_names, 0..) |n, k| {
        if (eql(n, o)) return k;
        if (o.len > 0 and std.mem.startsWith(u8, n, o)) {
            hit = k;
            count += 1;
        }
    }
    if (count == 1) return hit;
    return it.failWords(&.{ "TCL", "LOOKUP", "INDEX", "option", o }, "{s} option \"{s}\": must be -archive, -hidden, -longname, -readonly, -shortname, or -system", .{ if (count > 1) "ambiguous" else "bad", o });
}

fn getWin(it: *Interp, k: usize, name: []const u8, p: fsroot.Parent, b: win.Basic) Error!Value {
    if (win_attr_bits[k] != 0) return .{ .int = @intFromBool(b.attributes & win_attr_bits[k] != 0) };
    // `-longname` gives the name with `/`, as in tclsh (winFCmd-12.5).
    if (k == 2 and fsroot.winSyntax(it)) {
        const long = try it.alloc().dupe(u8, name);
        std.mem.replaceScalar(u8, long, '\\', '/');
        return .{ .str = long };
    }
    if (k == 4 and it.fs.host) {
        if (try win.shortNameAt(it.alloc(), p)) |short| {
            const cut = std.mem.lastIndexOfAny(u8, name, "/\\") orelse return .{ .str = short };
            return .{ .str = try std.mem.concat(it.alloc(), u8, &.{ name[0 .. cut + 1], short }) };
        }
    }
    return .{ .str = name };
}

test "permissions reads the letters and the changes of Tcl" {
    const t = std.testing;
    try t.expectEqual(@as(?u32, 0o640), permissions("rw-r-----", 0o644));
    try t.expectEqual(@as(?u32, 0o744), permissions("u+x", 0o644));
    try t.expectEqual(@as(?u32, 0o600), permissions("go-r", 0o644));
    try t.expectEqual(@as(?u32, 0o755), permissions("a+x", 0o644));
    try t.expectEqual(@as(?u32, 0o455), permissions("u-w,go=rx", 0o644));
    try t.expectEqual(@as(?u32, null), permissions("zz", 0o644));
    try t.expectEqual(@as(?u32, null), permissions("1e3", 0o644));
    try t.expectEqual(@as(?u32, null), permissions("u*x", 0o644));
}
