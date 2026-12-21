//! The Windows form of the folder jail of `fsroot.zig`.
//!
//! The embedder gives one root folder. Each operation walks the path one
//! name at a time. `NtCreateFile` opens each name relative to the handle
//! of its parent, with FILE_OPEN_REPARSE_POINT, so the system follows no
//! symlink, junction, or mount point. The walk reads the attribute tag of
//! each handle, and any reparse point is an error. A race that swaps a folder
//! for a junction gives the handle of the junction, so the check sees it.
//!
//! The text check runs before any system call. These names are errors: a
//! name with a stream (`:`), a separator, a wildcard, or a control
//! character, a name that ends with a dot or a space (with the path
//! rules of Windows, `fsroot.zig` first drops them, as Win32 does, unless
//! the path starts with `//?/`), a device name with
//! or without an extension, and an NTFS metafile name such as `$MFT`. A name with `~` and a digit can be an 8.3 short name, so it
//! must be byte-equal to the long name on the disk.
//!
//! After each open, `GetFinalPathNameByHandleW` gives the real path of
//! the object, and it must be below the real path of the root. This is
//! the second check, and it fails closed. A truncate runs after both
//! checks, so a name that fails a check is never changed.
//!
//! One limit needs a process outside the sandbox with write access to the
//! root. If that process moves a folder out of the root right after
//! `parentOf` checks it, `mkdirAt`, `removeAt`, or `renameAt` acts in the
//! moved folder. An open and a stat check the object itself, so they give
//! an error.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("interp/interp.zig");
const sys = @import("sys.zig");
const fsroot = @import("fsroot.zig");
const Interp = interp.Interp;
const Error = interp.Error;
const E = sys.win.E;

const HANDLE = ?*anyopaque;
const BOOL = i32;
const DWORD = u32;

const invalid_handle: HANDLE = @ptrFromInt(~@as(usize, 0));

const delete_access: u32 = 0x0001_0000;
const generic_write: u32 = 0x4000_0000;
const read_control: u32 = 0x0002_0000;
const synchronize: u32 = 0x0010_0000;
const file_read_data: u32 = 0x0001;
const file_write_data: u32 = 0x0002;
const file_append_data: u32 = 0x0004;
const file_read_ea: u32 = 0x0008;
const file_write_ea: u32 = 0x0010;
const file_traverse: u32 = 0x0020;
const file_read_attributes: u32 = 0x0080;
const file_write_attributes: u32 = 0x0100;
const dir_access: u32 = file_read_data | file_traverse | file_read_attributes | synchronize;
const read_access: u32 = read_control | file_read_data | file_read_attributes | file_read_ea | synchronize;
const write_access: u32 = read_control | file_write_attributes | file_write_ea | file_read_attributes | synchronize;

const share_all: u32 = 7;
const file_open: u32 = 1;
const file_create: u32 = 2;
const file_open_if: u32 = 3;
const opt_directory: u32 = 0x0000_0001;
const opt_sync: u32 = 0x0000_0020;
const opt_non_directory: u32 = 0x0000_0040;
const opt_open_reparse: u32 = 0x0020_0000;
const obj_case_insensitive: u32 = 0x40;
const attr_readonly: u32 = 0x0001;
const attr_directory: u32 = 0x0010;
const attr_normal: u32 = 0x0080;
const attr_reparse: u32 = 0x0400;
const flag_backup_semantics: u32 = 0x0200_0000;
const flag_open_reparse_point: u32 = 0x0020_0000;
const open_existing: u32 = 3;
const volume_name_nt: u32 = 2;
const duplicate_same_access: u32 = 2;

const class_basic: u32 = 4;
const class_standard: u32 = 5;
const class_internal: u32 = 6;
const class_rename: u32 = 10;
const class_names: u32 = 12;
const class_disposition: u32 = 13;
const class_end_of_file: u32 = 20;
const class_alternate_name: u32 = 21;
const class_attribute_tag: u32 = 35;
const class_disposition_ex: u32 = 64;
const class_rename_ex: u32 = 65;

const status_no_more_files: u32 = 0x8000_0006;
const status_no_such_file: u32 = 0xC000_000F;

/// The longest final path that the check accepts, in UTF-16 units. A
/// longer path fails closed.
const final_cap = 4096;
const name_cap = 255;

const UnicodeString = extern struct { len: u16, max: u16, buf: ?[*]const u16 };
const ObjectAttributes = extern struct {
    length: u32,
    root: HANDLE,
    name: *const UnicodeString,
    attributes: u32,
    security: ?*anyopaque,
    qos: ?*anyopaque,
};
const IoStatus = extern struct { status: usize, info: usize };
const BasicInfo = extern struct { creation: i64, access: i64, write: i64, change: i64, attributes: u32, pad: u32 };
const StandardInfo = extern struct { allocation: i64, size: i64, links: u32, pending: u8, directory: u8, pad: u16 };
const TagInfo = extern struct { attributes: u32, tag: u32 };

extern "ntdll" fn NtCreateFile(out: *HANDLE, access: u32, attributes: *const ObjectAttributes, io: *IoStatus, size: ?*i64, file_attributes: u32, share: u32, disposition: u32, options: u32, ea: ?*anyopaque, ea_len: u32) callconv(.winapi) i32;
extern "ntdll" fn NtQueryInformationFile(h: HANDLE, io: *IoStatus, buf: *anyopaque, len: u32, class: u32) callconv(.winapi) i32;
extern "ntdll" fn NtSetInformationFile(h: HANDLE, io: *IoStatus, buf: *const anyopaque, len: u32, class: u32) callconv(.winapi) i32;
extern "ntdll" fn NtQueryDirectoryFile(h: HANDLE, event: HANDLE, apc: ?*anyopaque, context: ?*anyopaque, io: *IoStatus, buf: *anyopaque, len: u32, class: u32, single: u8, name: ?*const UnicodeString, restart: u8) callconv(.winapi) i32;
extern "kernel32" fn CreateFileW(name: [*:0]const u16, access: DWORD, share: DWORD, security: ?*anyopaque, disposition: DWORD, flags: DWORD, template: HANDLE) callconv(.winapi) HANDLE;
extern "kernel32" fn CloseHandle(h: HANDLE) callconv(.winapi) BOOL;
extern "kernel32" fn DuplicateHandle(from: HANDLE, h: HANDLE, to: HANDLE, out: *HANDLE, access: DWORD, inherit: BOOL, options: DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn GetCurrentProcess() callconv(.winapi) HANDLE;
extern "kernel32" fn DeviceIoControl(h: HANDLE, code: DWORD, in: ?*const anyopaque, in_len: DWORD, out: ?*anyopaque, out_len: DWORD, got: *DWORD, ov: ?*anyopaque) callconv(.winapi) BOOL;
extern "kernel32" fn GetFinalPathNameByHandleW(h: HANDLE, buf: [*]u16, size: DWORD, flags: DWORD) callconv(.winapi) DWORD;

fn ntError(status: i32) E {
    return switch (@as(u32, @bitCast(status))) {
        0xC000_000F, 0xC000_0034, 0xC000_003A => .NOENT,
        0xC000_0022, 0xC000_0043, 0xC000_0056, 0xC000_0121 => .ACCES,
        0xC000_0035 => .EXIST,
        0xC000_0103 => .NOTDIR,
        0xC000_00BA => .ISDIR,
        0xC000_0101 => .NOTEMPTY,
        0xC000_0033, 0xC000_000D => .INVAL,
        0xC000_0106 => .NAMETOOLONG,
        0xC000_00D4 => .XDEV,
        0x8000_002D, 0xC000_0275 => .LOOP,
        0xC000_0002, 0xC000_00BB => .NOSYS,
        else => @fromBackingInt(@intCast(1117)),
    };
}

/// True for a device name, with or without an extension.
fn isDevice(name: []const u8) bool {
    const stem = std.mem.trimEnd(u8, name[0 .. std.mem.indexOfScalar(u8, name, '.') orelse name.len], " ");
    var up: [8]u8 = undefined;
    if (stem.len > up.len) return false;
    for (stem, 0..) |c, i| up[i] = std.ascii.toUpper(c);
    const s = up[0..stem.len];
    for ([_][]const u8{ "CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$", "CLOCK$" }) |d| {
        if (std.mem.eql(u8, s, d)) return true;
    }
    if (s.len < 4 or !(std.mem.startsWith(u8, s, "COM") or std.mem.startsWith(u8, s, "LPT"))) return false;
    const tail = s[3..];
    if (tail.len == 1 and std.ascii.isDigit(tail[0])) return true;
    // The superscript digits 1, 2, and 3 name the same devices.
    return tail.len == 2 and tail[0] == 0xC2 and (tail[1] == 0xB9 or tail[1] == 0xB2 or tail[1] == 0xB3);
}

/// True for a metafile of NTFS, which exists at the top of a volume.
fn isMetafile(name: []const u8) bool {
    for ([_][]const u8{ "$MFT", "$MFTMirr", "$LogFile", "$Volume", "$AttrDef", "$Bitmap", "$Boot", "$BadClus", "$Secure", "$UpCase", "$Extend" }) |m| {
        if (std.ascii.eqlIgnoreCase(name, m)) return true;
    }
    return false;
}

/// The text check of one name. It makes no system call.
pub fn nameOk(name: []const u8) bool {
    if (name.len == 0) return false;
    const last = name[name.len - 1];
    if (last == '.' or last == ' ') return false;
    for (name) |c| {
        if (c < 0x20 or std.mem.indexOfScalar(u8, "\\/:*?\"<>|", c) != null) return false;
    }
    return !isDevice(name) and !isMetafile(name);
}

/// True when a name can be an 8.3 short name.
fn hasShortMark(name: []const u16) bool {
    if (name.len < 2) return false;
    for (name[0 .. name.len - 1], name[1..]) |a, b| {
        if (a == '~' and b >= '0' and b <= '9') return true;
    }
    return false;
}

fn toWide(name: []const u8, buf: *[name_cap]u16) ?[]const u16 {
    const n = std.unicode.calcUtf16LeLen(name) catch return null;
    if (n == 0 or n > name_cap) return null;
    const got = std.unicode.utf8ToUtf16Le(buf, name) catch return null;
    return buf[0..got];
}

fn finalPath(h: HANDLE, buf: *[final_cap]u16) ?[]const u16 {
    const n = GetFinalPathNameByHandleW(h, buf, final_cap, volume_name_nt);
    if (n == 0 or n >= final_cap) return null;
    return buf[0..n];
}

/// The second check: the real path of the handle is the root or below it.
fn insideRoot(it: *const Interp, h: HANDLE) bool {
    var buf: [final_cap]u16 = undefined;
    const got = finalPath(h, &buf) orelse return false;
    const root = it.fs.final;
    if (root.len == 0 or !std.mem.startsWith(u16, got, root)) return false;
    if (got.len == root.len or root[root.len - 1] == '\\') return true;
    return got[root.len] == '\\';
}

/// True for a reparse point that names another file: a junction or a
/// symbolic link (the name surrogate bit of its tag). A placeholder of a
/// cloud service is a reparse point that is no link.
fn isLinkTag(info: TagInfo) bool {
    return info.attributes & attr_reparse != 0 and info.tag & 0x2000_0000 != 0;
}

fn isReparse(h: HANDLE) bool {
    var io: IoStatus = undefined;
    var info: TagInfo = undefined;
    // With no answer, the handle counts as a reparse point.
    if (NtQueryInformationFile(h, &io, &info, @sizeOf(TagInfo), class_attribute_tag) < 0) return true;
    return info.attributes & attr_reparse != 0;
}

/// The error of a reparse point, or of a short name of another long name.
fn verified(h: HANDLE, name: []const u16) ?E {
    if (isReparse(h)) return .LOOP;
    if (hasShortMark(name)) {
        var buf: [final_cap]u16 = undefined;
        const got = finalPath(h, &buf) orelse return .ACCES;
        const cut = std.mem.lastIndexOfScalar(u16, got, '\\') orelse return .ACCES;
        if (!std.mem.eql(u16, got[cut + 1 ..], name)) return .ACCES;
    }
    return null;
}

fn openChild(parent: HANDLE, name: []const u16, access: u32, attributes: u32, disposition: u32, options: u32, out: *HANDLE) i32 {
    const bytes: u16 = @intCast(name.len * 2);
    const text: UnicodeString = .{ .len = bytes, .max = bytes, .buf = name.ptr };
    const object: ObjectAttributes = .{
        .length = @sizeOf(ObjectAttributes),
        .root = parent,
        .name = &text,
        .attributes = obj_case_insensitive,
        .security = null,
        .qos = null,
    };
    var io: IoStatus = undefined;
    return NtCreateFile(out, access, &object, &io, null, attributes, share_all, disposition, options | opt_sync | opt_open_reparse, null, 0);
}

fn dupOf(h: HANDLE) ?HANDLE {
    var out: HANDLE = null;
    const me = GetCurrentProcess();
    if (DuplicateHandle(me, h, me, &out, 0, 0, duplicate_same_access) == 0) return null;
    return out;
}

fn rootHandle(it: *const Interp) HANDLE {
    return @ptrFromInt(@as(usize, @intCast(it.fs.fd)));
}

/// The error of a walk with no root folder (`fs.fd` is -1): the
/// refusal of a path that leaves the root.
const no_root: E = .ACCES;

const DirResult = union(enum) { h: HANDLE, err: E };

/// Opens the folder `dir` below the root, one name at a time.
fn openDir(it: *const Interp, dir: []const u8) DirResult {
    if (it.fs.fd < 0) return .{ .err = no_root };
    var cur = dupOf(rootHandle(it)) orelse return .{ .err = .ACCES };
    var parts = std.mem.tokenizeScalar(u8, dir, '/');
    while (parts.next()) |name| {
        var buf: [name_cap]u16 = undefined;
        const wide = (if (nameOk(name)) toWide(name, &buf) else null) orelse {
            _ = CloseHandle(cur);
            return .{ .err = .ACCES };
        };
        var next: HANDLE = null;
        const st = openChild(cur, wide, dir_access, 0, file_open, opt_directory, &next);
        _ = CloseHandle(cur);
        if (st < 0) return .{ .err = ntError(st) };
        if (verified(next, wide)) |e| {
            _ = CloseHandle(next);
            return .{ .err = e };
        }
        cur = next;
    }
    if (!insideRoot(it, cur)) {
        _ = CloseHandle(cur);
        return .{ .err = .ACCES };
    }
    return .{ .h = cur };
}

fn splitRel(rel: []const u8) struct { []const u8, []const u8 } {
    const cut = std.mem.lastIndexOfScalar(u8, rel, '/');
    return .{ if (cut) |c| rel[0..c] else "", if (cut) |c| rel[c + 1 ..] else rel };
}

pub fn setRoot(it: *Interp, path: []const u8) !void {
    const a = it.alloc();
    const wide = try std.unicode.utf8ToUtf16LeAllocZ(a, path);
    const h = CreateFileW(wide.ptr, dir_access, share_all, null, open_existing, flag_backup_semantics, null);
    if (h == invalid_handle) return error.BadRoot;
    errdefer _ = CloseHandle(h);
    var io: IoStatus = undefined;
    var info: TagInfo = undefined;
    if (NtQueryInformationFile(h, &io, &info, @sizeOf(TagInfo), class_attribute_tag) < 0) return error.BadRoot;
    if (info.attributes & attr_directory == 0) return error.BadRoot;
    var buf: [final_cap]u16 = undefined;
    const final = finalPath(h, &buf) orelse return error.BadRoot;
    // The drive letter of the root: the DOS form of its path,
    // `\\?\C:\...`. A root on a share has none.
    var dos: [final_cap]u16 = undefined;
    const dn = GetFinalPathNameByHandleW(h, &dos, final_cap, 0);
    it.fs.drive = 0;
    if (dn > 6 and dn < final_cap and dos[5] == ':' and dos[4] < 128 and std.ascii.isAlphabetic(@intCast(dos[4])))
        it.fs.drive = std.ascii.toUpper(@intCast(dos[4]));
    const fd = sys.win.fdOfHandle(h) orelse return error.BadRoot;
    it.fs.final = try a.dupe(u16, final);
    it.fs.path = try a.dupe(u8, std.mem.trimEnd(u8, path, "/\\"));
    it.fs.fd = fd;
}

/// A new handle of the root of `it`, for a thread, or -1.
pub fn dupRootFd(it: *const Interp) i32 {
    if (it.fs.fd < 0) return -1;
    const h = dupOf(rootHandle(it)) orelse return -1;
    return sys.win.fdOfHandle(h) orelse {
        _ = CloseHandle(h);
        return -1;
    };
}

/// A child interpreter gets its own handle of the root.
pub fn shareRoot(it: *const Interp, child: *Interp) std.mem.Allocator.Error!void {
    if (it.fs.fd < 0) return;
    const h = dupOf(rootHandle(it)) orelse return;
    const fd = sys.win.fdOfHandle(h) orelse {
        _ = CloseHandle(h);
        return;
    };
    child.fs.final = try child.alloc().dupe(u16, it.fs.final);
    child.fs.fd = fd;
}

pub fn openRel(it: *Interp, rel: []const u8, flags: sys.OpenFlags, mode: u32) Error!fsroot.OpenResult {
    if (it.fs.fd < 0) return it.fail("the embedder gave no root folder", .{});
    if (rel.len == 0) {
        if (!flags.directory and flags.access != .read) return .{ .err = .ISDIR };
        const h = dupOf(rootHandle(it)) orelse return .{ .err = .ACCES };
        const fd = sys.win.fdOfHandle(h) orelse {
            _ = CloseHandle(h);
            return .{ .err = .ACCES };
        };
        return .{ .fd = fd };
    }
    const dir, const base = splitRel(rel);
    var buf: [name_cap]u16 = undefined;
    const wide = (if (nameOk(base)) toWide(base, &buf) else null) orelse return .{ .err = .ACCES };
    const parent = switch (openDir(it, dir)) {
        .h => |h| h,
        .err => |e| return .{ .err = e },
    };
    defer _ = CloseHandle(parent);
    var access: u32 = read_access;
    if (flags.directory or flags.path_only) {
        access = dir_access;
    } else {
        if (flags.access == .write) access = write_access;
        if (flags.access == .read_write) access = read_access | write_access;
        if (flags.access != .read) {
            // With FILE_APPEND_DATA alone, each write goes to the end.
            access |= if (flags.append and !flags.truncate) file_append_data else file_write_data | file_append_data;
        }
    }
    const disposition: u32 = if (flags.create and flags.exclusive) file_create else if (flags.create) file_open_if else file_open;
    // As on Linux, a folder opens for reading, and its read is an error.
    const options: u32 = if (flags.directory) opt_directory else if (flags.path_only or flags.access == .read) 0 else opt_non_directory;
    const attributes: u32 = if (flags.create and mode & 0o200 == 0) attr_readonly else attr_normal;
    var h: HANDLE = null;
    const st = openChild(parent, wide, access, attributes, disposition, options, &h);
    if (st < 0) return .{ .err = ntError(st) };
    var keep = false;
    defer if (!keep) {
        _ = CloseHandle(h);
    };
    if (verified(h, wide)) |e| return .{ .err = e };
    if (!insideRoot(it, h)) return .{ .err = .ACCES };
    if (flags.truncate) {
        var io: IoStatus = undefined;
        const zero: i64 = 0;
        const rc = NtSetInformationFile(h, &io, &zero, @sizeOf(i64), class_end_of_file);
        if (rc < 0) return .{ .err = ntError(rc) };
    }
    const fd = sys.win.fdOfHandle(h) orelse return .{ .err = .ACCES };
    keep = true;
    return .{ .fd = fd };
}

pub fn parentOf(it: *Interp, rel: []const u8) Error!fsroot.ParentResult {
    const dir, const base = splitRel(rel);
    if (!nameOk(base)) return .{ .err = .ACCES };
    const h = switch (openDir(it, dir)) {
        .h => |x| x,
        .err => |e| return .{ .err = e },
    };
    const fd = sys.win.fdOfHandle(h) orelse {
        _ = CloseHandle(h);
        return .{ .err = .ACCES };
    };
    const name = it.alloc().dupeSentinel(u8, base, 0) catch |e| {
        _ = CloseHandle(h);
        return e;
    };
    return .{ .ok = .{ .fd = fd, .base = name } };
}

fn unixTime(t: i64) i64 {
    return @divFloor(t - 116_444_736_000_000_000, 10_000_000);
}

/// The data of a path. A reparse point is reported as a link, and the
/// walk never reads its target.
pub fn stat(it: *Interp, rel: []const u8) Error!fsroot.StatResult {
    if (it.fs.fd < 0) return .{ .err = no_root };
    var h: HANDLE = null;
    if (rel.len == 0) {
        h = dupOf(rootHandle(it)) orelse return .{ .err = .ACCES };
    } else {
        const dir, const base = splitRel(rel);
        var buf: [name_cap]u16 = undefined;
        const wide = (if (nameOk(base)) toWide(base, &buf) else null) orelse return .{ .err = .ACCES };
        const parent = switch (openDir(it, dir)) {
            .h => |x| x,
            .err => |e| return .{ .err = e },
        };
        defer _ = CloseHandle(parent);
        const st = openChild(parent, wide, file_read_attributes | synchronize, 0, file_open, 0, &h);
        if (st < 0) return .{ .err = ntError(st) };
        if (hasShortMark(wide) and !isReparse(h)) {
            if (verified(h, wide)) |e| {
                _ = CloseHandle(h);
                return .{ .err = e };
            }
        }
    }
    defer _ = CloseHandle(h);
    if (!insideRoot(it, h)) return .{ .err = .ACCES };
    return withExec(statHandle(h), rel);
}

/// The data `r` of the file `path` with the bits of a program: Windows has
/// none, and Tcl sets them for a file with the extension of a program.
fn withExec(r: fsroot.StatResult, path: []const u8) fsroot.StatResult {
    var out = r;
    switch (out) {
        .ok => |*x| if (x.mode & 0o170000 == 0o100000 and isProgramName(path)) {
            x.mode |= 0o111;
        },
        .err => {},
    }
    return out;
}

fn isProgramName(path: []const u8) bool {
    const base = path[if (std.mem.lastIndexOfAny(u8, path, "/\\")) |i| i + 1 else 0..];
    if (base.len < 5) return false;
    for ([_][]const u8{ ".exe", ".com", ".cmd", ".bat" }) |e| {
        if (std.ascii.endsWithIgnoreCase(base, e)) return true;
    }
    return false;
}

/// The data of an open file, for `chan configure -stat`.
pub fn statFd(fd: i32) fsroot.StatResult {
    return statHandle(@ptrFromInt(@as(usize, @intCast(fd))));
}

/// The data of an open handle.
fn statHandle(h: HANDLE) fsroot.StatResult {
    var io: IoStatus = undefined;
    var basic: BasicInfo = undefined;
    var standard: StandardInfo = undefined;
    var index: i64 = 0;
    var rc = NtQueryInformationFile(h, &io, &basic, @sizeOf(BasicInfo), class_basic);
    if (rc < 0) return .{ .err = ntError(rc) };
    rc = NtQueryInformationFile(h, &io, &standard, @sizeOf(StandardInfo), class_standard);
    if (rc < 0) return .{ .err = ntError(rc) };
    rc = NtQueryInformationFile(h, &io, &index, @sizeOf(i64), class_internal);
    if (rc < 0) return .{ .err = ntError(rc) };
    var kind: u32 = if (basic.attributes & attr_readonly != 0) 0o100444 else 0o100666;
    if (basic.attributes & attr_directory != 0) kind = 0o040777;
    if (basic.attributes & attr_reparse != 0) kind = 0o120777;
    return .{
        .ok = .{
            .mode = kind,
            .size = @intCast(@max(standard.size, 0)),
            .mtime = unixTime(basic.write),
            .atime = unixTime(basic.access),
            .ctime = unixTime(basic.change),
            // The file index names the file on its volume. Each file of the
            // jail is on the volume of the root: a reparse point (also a
            // mount point) does not open, so `dev` stays 0.
            .ino = @bitCast(index),
            .nlink = standard.links,
            .uid = 0,
            .gid = 0,
        },
    };
}

pub fn listDir(it: *Interp, rel: []const u8) Error!fsroot.ListResult {
    const a = it.alloc();
    // The open of fsroot, which also has host mode.
    const fd = switch (try fsroot.openRel(it, rel, .{ .directory = true }, 0)) {
        .fd => |x| x,
        .err => |e| return .{ .err = e },
    };
    defer sys.close(fd);
    const h: HANDLE = @ptrFromInt(@as(usize, @intCast(fd)));
    var out: std.ArrayList([]const u8) = .empty;
    var buf: [16384]u8 align(8) = undefined;
    var restart: u8 = 1;
    while (true) {
        var io: IoStatus = undefined;
        const st = NtQueryDirectoryFile(h, null, null, null, &io, &buf, buf.len, class_names, 0, null, restart);
        restart = 0;
        const code: u32 = @bitCast(st);
        if (code == status_no_more_files or code == status_no_such_file) break;
        if (st < 0) return .{ .err = ntError(st) };
        var off: usize = 0;
        while (true) {
            const next = std.mem.readInt(u32, buf[off..][0..4], .little);
            const len = std.mem.readInt(u32, buf[off + 8 ..][0..4], .little);
            const units: [*]align(1) const u16 = @ptrCast(&buf[off + 12]);
            var wide: [name_cap]u16 = undefined;
            const count = @min(len / 2, name_cap);
            for (0..count) |i| wide[i] = units[i];
            // A name that is not valid Unicode cannot be named by a script.
            if (std.unicode.utf16LeToUtf8Alloc(a, wide[0..count])) |name| {
                if (!std.mem.eql(u8, name, ".") and !std.mem.eql(u8, name, "..")) try out.append(a, name);
            } else |e| switch (e) {
                error.OutOfMemory => return error.OutOfMemory,
                else => {},
            }
            if (next == 0) break;
            off += next;
        }
    }
    std.mem.sort([]const u8, out.items, {}, struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.order(u8, x, y) == .lt;
        }
    }.lt);
    return .{ .ok = out.items };
}

/// The name `name` in the folder `dir` with its case on the disk, as
/// the folder lists it, or null when the folder has no such name. The
/// folder opens as for `listDir`, so a jail gives only its own names. A
/// name with a wildcard of NtQueryDirectoryFile is null.
pub fn diskName(it: *Interp, dir: []const u8, name: []const u8) Error!?[]const u8 {
    if (std.mem.indexOfAny(u8, name, "*?<>\"") != null) return null;
    var wbuf: [name_cap]u16 = undefined;
    const wide = toWide(name, &wbuf) orelse return null;
    // The filter stays on the file object after the first query, and
    // `openRel` gives the root as a copy of the handle of the root, with
    // the same file object: the root opens again here, a new file object.
    if (dir.len == 0 and !it.fs.host) {
        if (it.fs.fd < 0) return null;
        var h: HANDLE = null;
        if (openChild(rootHandle(it), &.{}, dir_access, 0, file_open, opt_directory, &h) < 0) return null;
        defer _ = CloseHandle(h);
        return nameIn(it, h, wide);
    }
    const fd = switch (try fsroot.openRel(it, dir, .{ .directory = true }, 0)) {
        .fd => |x| x,
        .err => return null,
    };
    defer sys.close(fd);
    return nameIn(it, @ptrFromInt(@as(usize, @intCast(fd))), wide);
}

/// The entry of the folder `h` that matches `wide` with no regard to
/// case, as the folder lists it.
fn nameIn(it: *Interp, h: HANDLE, wide: []const u16) Error!?[]const u8 {
    const bytes: u16 = @intCast(wide.len * 2);
    const filter: UnicodeString = .{ .len = bytes, .max = bytes, .buf = wide.ptr };
    var buf: [1024]u8 align(8) = undefined;
    var io: IoStatus = undefined;
    // One entry: the file system matches the filter with no regard to case.
    if (NtQueryDirectoryFile(h, null, null, null, &io, &buf, buf.len, class_names, 1, &filter, 1) < 0) return null;
    const len = std.mem.readInt(u32, buf[8..][0..4], .little);
    const units: [*]align(1) const u16 = @ptrCast(&buf[12]);
    var got: [name_cap]u16 = undefined;
    const count = @min(len / 2, name_cap);
    for (0..count) |i| got[i] = units[i];
    return std.unicode.utf16LeToUtf8Alloc(it.alloc(), got[0..count]) catch |e| switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        else => null,
    };
}

/// How `openAt` opens a name.
pub const OpenHow = enum { dir, read, create_new, any, read_write, write, open_new, create_rw };

/// Opens the name `name` relative to the folder `dir`, with no reparse
/// point and no short name of another long name: a folder to walk and
/// list, a file to read, or a new file to write. For a caller with its
/// own folder of the host, such as the store of `vmstore.zig`, with no
/// check of a jail root.
pub fn openAt(dir: i32, name: []const u8, how: OpenHow) union(enum) { fd: i32, err: E } {
    if (!nameOk(name)) return .{ .err = .ACCES };
    var buf: [name_cap]u16 = undefined;
    const wide = toWide(name, &buf) orelse return .{ .err = .ACCES };
    var h: HANDLE = null;
    const parent_h: HANDLE = @ptrFromInt(@as(usize, @intCast(dir)));
    const st = switch (how) {
        .dir => openChild(parent_h, wide, dir_access, 0, file_open, opt_directory, &h),
        .read => openChild(parent_h, wide, read_access, 0, file_open, opt_non_directory, &h),
        .create_new => openChild(parent_h, wide, write_access | file_write_data, attr_normal, file_create, opt_non_directory, &h),
        // The attributes of a file or a folder, for a stat.
        .any => openChild(parent_h, wide, file_read_attributes | read_control | synchronize, 0, file_open, 0, &h),
        .read_write => openChild(parent_h, wide, read_access | write_access | file_write_data | file_append_data, 0, file_open, opt_non_directory, &h),
        .write => openChild(parent_h, wide, write_access | file_write_data | file_append_data, 0, file_open, opt_non_directory, &h),
        // A new file, or the file that exists, for read and write.
        .open_new => openChild(parent_h, wide, read_access | write_access | file_write_data | file_append_data, attr_normal, file_open_if, opt_non_directory, &h),
        .create_rw => openChild(parent_h, wide, read_access | write_access | file_write_data | file_append_data, attr_normal, file_create, opt_non_directory, &h),
    };
    if (st < 0) return .{ .err = ntError(st) };
    if (verified(h, wide)) |e| {
        _ = CloseHandle(h);
        return .{ .err = e };
    }
    const fd = sys.win.fdOfHandle(h.?) orelse {
        _ = CloseHandle(h);
        return .{ .err = .ACCES };
    };
    return .{ .fd = fd };
}

/// The names in the open folder `fd`, with no `.` and `..`, in memory
/// of `a`. A name that is not valid Unicode is left out.
pub fn namesAt(a: std.mem.Allocator, fd: i32) ![][]u8 {
    const h: HANDLE = @ptrFromInt(@as(usize, @intCast(fd)));
    var out: std.ArrayList([]u8) = .empty;
    errdefer {
        for (out.items) |x| a.free(x);
        out.deinit(a);
    }
    var buf: [16384]u8 align(8) = undefined;
    var restart: u8 = 1;
    while (true) {
        var io: IoStatus = undefined;
        const st = NtQueryDirectoryFile(h, null, null, null, &io, &buf, buf.len, class_names, 0, null, restart);
        restart = 0;
        const code: u32 = @bitCast(st);
        if (code == status_no_more_files or code == status_no_such_file) break;
        if (st < 0) return error.Io;
        var off: usize = 0;
        while (true) {
            const next = std.mem.readInt(u32, buf[off..][0..4], .little);
            const len = std.mem.readInt(u32, buf[off + 8 ..][0..4], .little);
            const units: [*]align(1) const u16 = @ptrCast(&buf[off + 12]);
            var wide: [name_cap]u16 = undefined;
            const count = @min(len / 2, name_cap);
            for (0..count) |i| wide[i] = units[i];
            if (std.unicode.utf16LeToUtf8Alloc(a, wide[0..count])) |name| {
                if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) a.free(name) else try out.append(a, name);
            } else |e| switch (e) {
                error.OutOfMemory => return error.OutOfMemory,
                else => {},
            }
            if (next == 0) break;
            off += next;
        }
    }
    return out.toOwnedSlice(a);
}
fn parentHandle(p: fsroot.Parent) HANDLE {
    return @ptrFromInt(@as(usize, @intCast(p.fd)));
}

/// Deletes the last name. A reparse point is an error.
pub fn removeAt(p: fsroot.Parent, dir: bool) ?E {
    var buf: [name_cap]u16 = undefined;
    const wide = toWide(p.base, &buf) orelse return .ACCES;
    var h: HANDLE = null;
    const st = openChild(parentHandle(p), wide, delete_access | file_read_attributes | synchronize, 0, file_open, 0, &h);
    if (st < 0) return ntError(st);
    defer _ = CloseHandle(h);
    if (verified(h, wide)) |e| return e;
    var io: IoStatus = undefined;
    // As with `unlinkat`, the kind of the object must match the call.
    var tag: TagInfo = undefined;
    const kind = NtQueryInformationFile(h, &io, &tag, @sizeOf(TagInfo), class_attribute_tag);
    if (kind < 0) return ntError(kind);
    const is_dir = tag.attributes & attr_directory != 0;
    if (dir and !is_dir) return .NOTDIR;
    if (!dir and is_dir) return .ISDIR;
    // DELETE, POSIX semantics, and a read-only file too.
    const flags: u32 = 0x1 | 0x2 | 0x10;
    var rc = NtSetInformationFile(h, &io, &flags, 4, class_disposition_ex);
    if (rc < 0 and ntError(rc) != .NOTEMPTY) {
        const on: u8 = 1;
        rc = NtSetInformationFile(h, &io, &on, 1, class_disposition);
    }
    return if (rc < 0) ntError(rc) else null;
}

/// Removes the junction or the symbolic link at the last name of `p`
/// itself, in host mode, and no file of its target. Another name is
/// EINVAL.
pub fn removeLinkAt(p: fsroot.Parent) ?E {
    var buf: [name_cap]u16 = undefined;
    const wide = toWide(p.base, &buf) orelse return .ACCES;
    var h: HANDLE = null;
    // openChild opens the reparse point itself, with no follow.
    const st = openChild(parentHandle(p), wide, delete_access | file_read_attributes | synchronize, 0, file_open, 0, &h);
    if (st < 0) return ntError(st);
    defer _ = CloseHandle(h);
    var io: IoStatus = undefined;
    var info: TagInfo = undefined;
    const kind = NtQueryInformationFile(h, &io, &info, @sizeOf(TagInfo), class_attribute_tag);
    if (kind < 0) return ntError(kind);
    if (!isLinkTag(info)) return .INVAL;
    const flags: u32 = 0x1 | 0x2 | 0x10;
    var rc = NtSetInformationFile(h, &io, &flags, 4, class_disposition_ex);
    if (rc < 0) {
        const on: u8 = 1;
        rc = NtSetInformationFile(h, &io, &on, 1, class_disposition);
    }
    return if (rc < 0) ntError(rc) else null;
}

pub fn mkdirAt(p: fsroot.Parent) ?E {
    var buf: [name_cap]u16 = undefined;
    const wide = toWide(p.base, &buf) orelse return .ACCES;
    var h: HANDLE = null;
    const st = openChild(parentHandle(p), wide, dir_access, attr_normal, file_create, opt_directory, &h);
    if (st < 0) return ntError(st);
    _ = CloseHandle(h);
    return null;
}

/// FILE_BASIC_INFORMATION: the times in units of 100 ns since 1601, and
/// the attributes. In a change, a time of 0 keeps the time.
pub const Basic = extern struct { creation: i64, access: i64, write: i64, change: i64, attributes: u32, pad: u32 = 0 };

/// The times and the attributes of the last name of `p`, a file or a
/// folder, after the change to `new` when it is not null. A reparse
/// point is an error.
/// The basic data of a file, or the error.
pub const BasicResult = union(enum) { ok: Basic, err: E };

pub fn basicAt(p: fsroot.Parent, new: ?*const Basic) BasicResult {
    var buf: [name_cap]u16 = undefined;
    const wide = toWide(p.base, &buf) orelse return .{ .err = .ACCES };
    var h: HANDLE = null;
    const access = file_read_attributes | synchronize | (if (new != null) file_write_attributes else 0);
    const st = openChild(parentHandle(p), wide, access, 0, file_open, 0, &h);
    if (st < 0) return .{ .err = ntError(st) };
    defer _ = CloseHandle(h);
    if (verified(h, wide)) |e| return .{ .err = e };
    var io: IoStatus = undefined;
    if (new) |b| {
        const rc = NtSetInformationFile(h, &io, b, @sizeOf(Basic), class_basic);
        if (rc < 0) return .{ .err = ntError(rc) };
    }
    var out: Basic = undefined;
    const rc = NtQueryInformationFile(h, &io, &out, @sizeOf(Basic), class_basic);
    if (rc < 0) return .{ .err = ntError(rc) };
    return .{ .ok = out };
}

/// The basic data of the root folder itself, from its handle. A script
/// reads it with `file attributes /`, and changes it never.
pub fn rootBasic(it: *const Interp) BasicResult {
    if (it.fs.fd < 0) return .{ .err = no_root };
    var io: IoStatus = undefined;
    var out: Basic = undefined;
    const rc = NtQueryInformationFile(rootHandle(it), &io, &out, @sizeOf(Basic), class_basic);
    if (rc < 0) return .{ .err = ntError(rc) };
    return .{ .ok = out };
}

const fsctl_get_reparse_point: DWORD = 0x000900A8;
const fsctl_set_reparse_point: DWORD = 0x000900A4;

/// A new junction or symbolic link at the last name of `to` with the
/// reparse data of the link at the last name of `from`: the same target,
/// relative when the source is relative. A junction needs no privilege,
/// and a symbolic link needs the privilege to make one, or the
/// developer mode of Windows. A name that is no link is EINVAL.
pub fn copyLinkAt(from: fsroot.Parent, to: fsroot.Parent) ?E {
    var fbuf: [name_cap]u16 = undefined;
    const fwide = toWide(from.base, &fbuf) orelse return .ACCES;
    var src: HANDLE = null;
    const st = openChild(parentHandle(from), fwide, file_read_attributes | synchronize, 0, file_open, 0, &src);
    if (st < 0) return ntError(st);
    defer _ = CloseHandle(src);
    var io: IoStatus = undefined;
    var info: TagInfo = undefined;
    const q = NtQueryInformationFile(src, &io, &info, @sizeOf(TagInfo), class_attribute_tag);
    if (q < 0) return ntError(q);
    if (!isLinkTag(info)) return .INVAL;
    var data: [16 * 1024]u8 align(4) = undefined;
    var got: DWORD = 0;
    if (DeviceIoControl(src, fsctl_get_reparse_point, null, 0, &data, data.len, &got, null) == 0) return .ACCES;
    // The new name: a folder for a junction and a link to a folder, and a
    // file for a link to a file, as the source.
    var tbuf: [name_cap]u16 = undefined;
    const twide = toWide(to.base, &tbuf) orelse return .ACCES;
    const is_dir = info.attributes & attr_directory != 0;
    var h: HANDLE = null;
    const cst = openChild(parentHandle(to), twide, generic_write | delete_access | synchronize, attr_normal, file_create, if (is_dir) opt_directory else opt_non_directory, &h);
    if (cst < 0) return ntError(cst);
    defer _ = CloseHandle(h);
    var put: DWORD = 0;
    if (DeviceIoControl(h, fsctl_set_reparse_point, &data, got, null, 0, &put, null) == 0) {
        // No link: the empty name goes away again.
        const on: u8 = 1;
        _ = NtSetInformationFile(h, &io, &on, 1, class_disposition);
        return .ACCES;
    }
    return null;
}
const io_reparse_tag_mount_point: u32 = 0xA0000003;

/// The target of the junction at the last name of `p`, in memory of `a`,
/// as `file readlink` of tclsh on Windows gives it: the substitute name
/// of the mount point with no `\??\` before it. A name that is no folder
/// is ENOTDIR, and a folder that is no junction (also a symbolic link to
/// a folder) is EINVAL.
pub fn junctionAt(a: std.mem.Allocator, p: fsroot.Parent) std.mem.Allocator.Error!union(enum) { ok: []u8, err: E } {
    var buf: [name_cap]u16 = undefined;
    const wide = toWide(p.base, &buf) orelse return .{ .err = .ACCES };
    var h: HANDLE = null;
    const st = openChild(parentHandle(p), wide, file_read_attributes | synchronize, 0, file_open, 0, &h);
    if (st < 0) return .{ .err = ntError(st) };
    defer _ = CloseHandle(h);
    var io: IoStatus = undefined;
    var basic: Basic = undefined;
    if (NtQueryInformationFile(h, &io, &basic, @sizeOf(Basic), class_basic) < 0) return .{ .err = .ACCES };
    if (basic.attributes & 0x10 == 0) return .{ .err = .NOTDIR };
    if (basic.attributes & 0x400 == 0) return .{ .err = .INVAL };
    // REPARSE_DATA_BUFFER: the tag, the length of the data, 2 reserved
    // bytes, then for a mount point the offset and the length in bytes of
    // the substitute name and of the print name, and the names.
    var data: [16 * 1024]u8 align(4) = undefined;
    var got: DWORD = 0;
    if (DeviceIoControl(h, fsctl_get_reparse_point, null, 0, &data, data.len, &got, null) == 0 or got < 16) return .{ .err = .INVAL };
    if (std.mem.readInt(u32, data[0..4], .little) != io_reparse_tag_mount_point) return .{ .err = .INVAL };
    const off = std.mem.readInt(u16, data[8..10], .little);
    const len = std.mem.readInt(u16, data[10..12], .little);
    if (16 + @as(usize, off) + len > got or len % 2 != 0) return .{ .err = .INVAL };
    const units = try a.alloc(u16, len / 2);
    defer a.free(units);
    for (units, 0..) |*u, i| u.* = std.mem.readInt(u16, data[16 + off + 2 * i ..][0..2], .little);
    const prefix = std.unicode.utf8ToUtf16LeStringLiteral("\\??\\");
    const name = if (std.mem.startsWith(u16, units, prefix)) units[prefix.len..] else units;
    return .{ .ok = std.unicode.utf16LeToUtf8Alloc(a, name) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return .{ .err = .INVAL },
    } };
}

const io_reparse_tag_symlink: u32 = 0xA000000C;
const class_link: u32 = 11;

/// The kind of link of `file link`.
pub const LinkKind = enum { any, symbolic, hard };

/// A new link at the last name of `link` to the last name of `target`,
/// as `file link` of tclsh on Windows makes it:
/// - a folder gets a junction (also with `-symbolic`), and `-hard` is EISDIR;
/// - a file gets a hard link, or with `-symbolic` a symbolic link.
/// Both links hold the absolute path of the target. A junction needs no
/// privilege. A symbolic link needs the privilege to make one, or the
/// developer mode of Windows.
pub fn linkAt(target: fsroot.Parent, link: fsroot.Parent, kind: LinkKind) ?E {
    var tbuf: [name_cap]u16 = undefined;
    const twide = toWide(target.base, &tbuf) orelse return .ACCES;
    var th: HANDLE = null;
    const st = openChild(parentHandle(target), twide, file_read_attributes | synchronize, 0, file_open, 0, &th);
    if (st < 0) return ntError(st);
    defer _ = CloseHandle(th);
    var io: IoStatus = undefined;
    var info: TagInfo = undefined;
    const q = NtQueryInformationFile(th, &io, &info, @sizeOf(TagInfo), class_attribute_tag);
    if (q < 0) return ntError(q);
    const is_dir = info.attributes & attr_directory != 0;
    var lbuf: [name_cap]u16 = undefined;
    const lwide = toWide(link.base, &lbuf) orelse return .ACCES;
    if (!is_dir and kind != .symbolic) return hardLink(th, parentHandle(link), lwide);
    if (is_dir and kind == .hard) return .ISDIR;
    // The absolute path of the target: `\\?\C:\x` or `\\?\UNC\host\x`
    // from the system. The print name is `C:\x` or `\\host\x`, and the
    // substitute name is `\??\C:\x` or `\??\UNC\host\x`.
    var pbuf: [final_cap]u16 = undefined;
    const n = GetFinalPathNameByHandleW(th, &pbuf, final_cap, 0);
    if (n < 4 or n >= final_cap) return .ACCES;
    const sub = pbuf[4..n];
    const unc = std.unicode.utf8ToUtf16LeStringLiteral("UNC\\");
    var print_buf: [final_cap]u16 = undefined;
    const print: []const u16 = if (std.mem.startsWith(u16, sub, unc)) blk: {
        print_buf[0] = '\\';
        @memcpy(print_buf[1..][0 .. sub.len - 3], sub[3..]);
        break :blk print_buf[0 .. sub.len - 2];
    } else sub;
    var data: [16 * 1024]u8 align(4) = undefined;
    // A junction of tclsh has an empty print name.
    const size = reparseData(&data, is_dir, sub, if (is_dir) &.{} else print) orelse return .NAMETOOLONG;
    var h: HANDLE = null;
    const cst = openChild(parentHandle(link), lwide, generic_write | delete_access | synchronize, attr_normal, file_create, if (is_dir) opt_directory else opt_non_directory, &h);
    if (cst < 0) return ntError(cst);
    defer _ = CloseHandle(h);
    var put: DWORD = 0;
    if (DeviceIoControl(h, fsctl_set_reparse_point, &data, @intCast(size), null, 0, &put, null) == 0) {
        // No link: the empty name goes away again.
        const on: u8 = 1;
        _ = NtSetInformationFile(h, &io, &on, 1, class_disposition);
        return if (GetLastError() == 1314) .PERM else .ACCES;
    }
    return null;
}

/// The REPARSE_DATA_BUFFER of a junction or of an absolute symbolic link
/// in `data`, and its size, or null when the names are too long. The
/// names `sub` and `print` have no `\??\` before them.
fn reparseData(data: []u8, junction: bool, sub: []const u16, print: []const u16) ?usize {
    const prefix = std.unicode.utf8ToUtf16LeStringLiteral("\\??\\");
    const sub_bytes = 2 * (prefix.len + sub.len);
    const print_bytes = 2 * print.len;
    // The header: the tag, the length of the rest, 2 reserved bytes, the
    // offsets and the lengths of the two names, and for a symbolic link
    // its flags. A junction keeps its names with a 0 after each, as the
    // system makes them.
    const head: usize = if (junction) 16 else 20;
    const names = if (junction) sub_bytes + 2 + print_bytes + 2 else sub_bytes + print_bytes;
    if (head + names > data.len or names + head - 8 > 0xFFFF) return null;
    @memset(data[0 .. head + names], 0);
    std.mem.writeInt(u32, data[0..4], if (junction) io_reparse_tag_mount_point else io_reparse_tag_symlink, .little);
    std.mem.writeInt(u16, data[4..6], @intCast(head - 8 + names), .little);
    const sub_at: usize = if (junction) 0 else print_bytes;
    const print_at: usize = if (junction) sub_bytes + 2 else 0;
    std.mem.writeInt(u16, data[8..10], @intCast(sub_at), .little);
    std.mem.writeInt(u16, data[10..12], @intCast(sub_bytes), .little);
    std.mem.writeInt(u16, data[12..14], @intCast(print_at), .little);
    std.mem.writeInt(u16, data[14..16], @intCast(print_bytes), .little);
    const buf = data[head..];
    for (prefix, 0..) |u, i| std.mem.writeInt(u16, buf[sub_at + 2 * i ..][0..2], u, .little);
    for (sub, 0..) |u, i| std.mem.writeInt(u16, buf[sub_at + 2 * (prefix.len + i) ..][0..2], u, .little);
    for (print, 0..) |u, i| std.mem.writeInt(u16, buf[print_at + 2 * i ..][0..2], u, .little);
    return head + names;
}

/// A hard link at `name` in the folder `dir` to the open file `file`
/// (FileLinkInformation). The name must be new.
fn hardLink(file: HANDLE, dir: HANDLE, name: []const u16) ?E {
    // FILE_LINK_INFORMATION: ReplaceIfExists, the handle of the folder,
    // the length of the name in bytes, and the name. The length of the
    // whole is at least the size of the struct, 24 bytes: a name of one
    // character is shorter than its padding.
    var buf: [24 + 2 * name_cap]u8 align(8) = undefined;
    @memset(buf[0..24], 0);
    std.mem.writeInt(usize, buf[8..16], @intFromPtr(dir), .little);
    std.mem.writeInt(u32, buf[16..20], @intCast(2 * name.len), .little);
    for (name, 0..) |u, i| std.mem.writeInt(u16, buf[20 + 2 * i ..][0..2], u, .little);
    var io: IoStatus = undefined;
    const rc = NtSetInformationFile(file, &io, &buf, @intCast(@max(24, 20 + 2 * name.len)), class_link);
    return if (rc < 0) ntError(rc) else null;
}

/// The 8.3 name of the last name of `p` in memory of `a`, or null when
/// the volume keeps none for it.
pub fn shortNameAt(a: std.mem.Allocator, p: fsroot.Parent) std.mem.Allocator.Error!?[]const u8 {
    var buf: [name_cap]u16 = undefined;
    const wide = toWide(p.base, &buf) orelse return null;
    var h: HANDLE = null;
    const st = openChild(parentHandle(p), wide, file_read_attributes | synchronize, 0, file_open, 0, &h);
    if (st < 0) return null;
    defer _ = CloseHandle(h);
    // FILE_NAME_INFORMATION of FileAlternateNameInformation: the length
    // in bytes, then the name.
    var info: extern struct { len: u32, name: [16]u16 } = undefined;
    var io: IoStatus = undefined;
    if (NtQueryInformationFile(h, &io, &info, @sizeOf(@TypeOf(info)), class_alternate_name) < 0) return null;
    const n = info.len / 2;
    if (n == 0 or n > info.name.len) return null;
    return std.unicode.utf16LeToUtf8Alloc(a, info.name[0..n]) catch |e| switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        else => null,
    };
}

/// Moves a name between two folders of the jail. It replaces a file at
/// the new name. A reparse point on either side is an error.
pub fn renameAt(p: fsroot.Parent, q: fsroot.Parent) ?E {
    var from: [name_cap]u16 = undefined;
    var to: [name_cap]u16 = undefined;
    const source = toWide(p.base, &from) orelse return .ACCES;
    const target = toWide(q.base, &to) orelse return .ACCES;
    var old: HANDLE = null;
    const here = openChild(parentHandle(q), target, file_read_attributes | synchronize, 0, file_open, 0, &old);
    if (here >= 0) {
        const bad = verified(old, target);
        _ = CloseHandle(old);
        if (bad) |e| return e;
    }
    var h: HANDLE = null;
    const st = openChild(parentHandle(p), source, delete_access | file_read_attributes | synchronize, 0, file_open, 0, &h);
    if (st < 0) return ntError(st);
    defer _ = CloseHandle(h);
    if (verified(h, source)) |e| return e;
    // FILE_RENAME_INFORMATION: flags, the root handle, the length, the name.
    var info: [24 + 2 * name_cap]u8 align(8) = undefined;
    @memset(info[0..24], 0);
    std.mem.writeInt(u32, info[0..4], 0x1 | 0x2, .little); // replace, POSIX
    std.mem.writeInt(usize, info[8..16], @intFromPtr(parentHandle(q)), .little);
    const bytes: u32 = @intCast(target.len * 2);
    std.mem.writeInt(u32, info[16..20], bytes, .little);
    @memcpy(info[20..][0..bytes], std.mem.sliceAsBytes(target));
    // The size of the structure is 24 with its padding, and a shorter
    // length, as for a name of one letter, gives
    // STATUS_INFO_LENGTH_MISMATCH.
    const size: u32 = @max(24, 20 + bytes);
    var io: IoStatus = undefined;
    var rc = NtSetInformationFile(h, &io, &info, size, class_rename_ex);
    if (rc < 0 and ntError(rc) == .NOSYS or rc == @as(i32, @bitCast(@as(u32, 0xC000_0003)))) {
        info[0] = 1; // ReplaceIfExists
        info[1] = 0;
        rc = NtSetInformationFile(h, &io, &info, size, class_rename);
    }
    return if (rc < 0) ntError(rc) else null;
}

// ---- Host mode ----
//
// In host mode the path is an absolute path of the host (`C:/a/b` or
// `//server/share/a`), and each open names it in full with `CreateFileW`,
// which follows symlinks, junctions, and mount points as tclsh does. The
// calls at a parent (`removeAt`, `mkdirAt`, `renameAt`) run on a handle of
// the parent folder, which `hostParent` opens by its full path.

extern "kernel32" fn GetCurrentDirectoryW(len: DWORD, buf: ?[*]u16) callconv(.winapi) DWORD;
extern "kernel32" fn GetLastError() callconv(.winapi) DWORD;

const create_new: u32 = 1;
const open_always: u32 = 4;

/// The current folder of the process.
pub fn currentFolder(a: std.mem.Allocator) ![]const u16 {
    const n = GetCurrentDirectoryW(0, null);
    if (n == 0) return error.BadRoot;
    const buf = try a.alloc(u16, n);
    const got = GetCurrentDirectoryW(n, buf.ptr);
    if (got == 0 or got >= n) return error.BadRoot;
    return buf[0..got];
}

/// The error of the last call, with the codes of the same meaning joined.
fn lastError() E {
    return switch (GetLastError()) {
        2, 3, 161 => .NOENT,
        5, 32 => .ACCES,
        80, 183 => .EXIST,
        145 => .NOTEMPTY,
        267 => .NOTDIR,
        206 => .NAMETOOLONG,
        else => |c| @fromBackingInt(@intCast(c)),
    };
}

fn widePath(a: std.mem.Allocator, path: []const u8) ![:0]u16 {
    const w = try std.unicode.utf8ToUtf16LeAllocZ(a, path);
    for (w) |*c| {
        if (c.* == '/') c.* = '\\';
    }
    return w;
}

fn isFolder(h: HANDLE) ?bool {
    var io: IoStatus = undefined;
    var tag: TagInfo = undefined;
    if (NtQueryInformationFile(h, &io, &tag, @sizeOf(TagInfo), class_attribute_tag) < 0) return null;
    return tag.attributes & attr_directory != 0;
}

pub fn hostOpen(it: *Interp, path: []const u8, flags: sys.OpenFlags, mode: u32) Error!fsroot.OpenResult {
    const wide = widePath(it.alloc(), path) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return .{ .err = .ACCES },
    };
    var access: u32 = read_access;
    if (flags.directory or flags.path_only) {
        access = dir_access;
    } else {
        if (flags.access == .write) access = write_access;
        if (flags.access == .read_write) access = read_access | write_access;
        if (flags.access != .read) access |= if (flags.append and !flags.truncate) file_append_data else file_write_data | file_append_data;
    }
    const disposition: u32 = if (flags.create and flags.exclusive) create_new else if (flags.create) open_always else open_existing;
    const attributes: u32 = if (flags.create and mode & 0o200 == 0) attr_readonly else attr_normal;
    // Backup semantics open a folder too. The kind check is below.
    const h = CreateFileW(wide.ptr, access, share_all, null, disposition, attributes | flag_backup_semantics, null);
    if (h == invalid_handle) return .{ .err = lastError() };
    var keep = false;
    defer if (!keep) {
        _ = CloseHandle(h);
    };
    const folder = isFolder(h) orelse return .{ .err = .ACCES };
    if (flags.directory and !folder) return .{ .err = .NOTDIR };
    // As on Linux, a folder opens for reading, and its read is an error.
    if (!flags.directory and !flags.path_only and flags.access != .read and folder) return .{ .err = .ISDIR };
    if (flags.truncate) {
        var io: IoStatus = undefined;
        const zero: i64 = 0;
        const rc = NtSetInformationFile(h, &io, &zero, @sizeOf(i64), class_end_of_file);
        if (rc < 0) return .{ .err = ntError(rc) };
    }
    const fd = sys.win.fdOfHandle(h) orelse return .{ .err = .ACCES };
    keep = true;
    return .{ .fd = fd };
}

/// A handle of the parent folder of an absolute host path, and the last name.
pub fn hostParent(it: *Interp, path: []const u8) Error!fsroot.ParentResult {
    const cut = std.mem.lastIndexOfScalar(u8, path, '/') orelse return .{ .err = .ACCES };
    const base = path[cut + 1 ..];
    if (base.len == 0) return .{ .err = .ACCES };
    // The parent of `C:/x` is `C:/`, with its separator.
    const dir = if (cut > 0 and path[cut - 1] == ':') path[0 .. cut + 1] else path[0..cut];
    const h = switch (try hostOpen(it, dir, .{ .directory = true }, 0)) {
        .fd => |fd| fd,
        .err => |e| return .{ .err = e },
    };
    const name = it.alloc().dupeSentinel(u8, base, 0) catch |e| {
        sys.close(h);
        return e;
    };
    return .{ .ok = .{ .fd = h, .base = name } };
}

/// The data of `path` in host mode with no follow of its last name: a
/// junction or a symbolic link gives the mode of a link, so a walk of a
/// tree does not go into its target. Another reparse point gives the data
/// of `hostStat`.
pub fn hostLstat(it: *Interp, path: []const u8) Error!fsroot.StatResult {
    const wide = widePath(it.alloc(), path) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return .{ .err = .ACCES },
    };
    const h = CreateFileW(wide.ptr, file_read_attributes | synchronize, share_all, null, open_existing, flag_backup_semantics | flag_open_reparse_point, null);
    if (h == invalid_handle) return .{ .err = lastError() };
    defer _ = CloseHandle(h);
    var io: IoStatus = undefined;
    var info: TagInfo = undefined;
    const rc = NtQueryInformationFile(h, &io, &info, @sizeOf(TagInfo), class_attribute_tag);
    if (rc < 0) return .{ .err = ntError(rc) };
    if (isLinkTag(info)) return statHandle(h);
    return hostStat(it, path);
}

pub fn hostStat(it: *Interp, path: []const u8) Error!fsroot.StatResult {
    const wide = widePath(it.alloc(), path) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return .{ .err = .ACCES },
    };
    const h = CreateFileW(wide.ptr, file_read_attributes | synchronize, share_all, null, open_existing, flag_backup_semantics, null);
    if (h == invalid_handle) return .{ .err = lastError() };
    defer _ = CloseHandle(h);
    return withExec(statHandle(h), path);
}

extern "kernel32" fn GetLogicalDrives() callconv(.winapi) DWORD;
extern "kernel32" fn GetVolumeInformationW(root: [*:0]const u16, name: ?[*]u16, name_len: DWORD, serial: ?*DWORD, max_component: ?*DWORD, flags: ?*DWORD, fs_name: ?[*]u16, fs_name_len: DWORD) callconv(.winapi) BOOL;

/// The drives of the system as a list for `file volumes` in host mode:
/// `C:/ D:/`, in the order of their letters.
pub fn volumes(a: std.mem.Allocator) std.mem.Allocator.Error![]const u8 {
    const mask = GetLogicalDrives();
    var out: std.ArrayList(u8) = .empty;
    for (0..26) |i| {
        if (mask >> @intCast(i) & 1 == 0) continue;
        if (out.items.len > 0) try out.append(a, ' ');
        try out.appendSlice(a, &.{ @as(u8, 'A') + @as(u8, @intCast(i)), ':', '/' });
    }
    return out.items;
}

/// The name of the file system of the volume `prefix` (`C:` or
/// `//server/share`), such as NTFS, or null when the system gives none.
pub fn fsName(a: std.mem.Allocator, prefix: []const u8) std.mem.Allocator.Error!?[]const u8 {
    var root: [600]u16 = undefined;
    var n: usize = 0;
    for (prefix) |c| {
        if (n + 2 >= root.len) return null;
        root[n] = if (c == '/') '\\' else c;
        n += 1;
    }
    root[n] = '\\';
    root[n + 1] = 0;
    var name: [64]u16 = undefined;
    if (GetVolumeInformationW(@ptrCast(&root), null, 0, null, null, null, &name, name.len) == 0) return null;
    const len = std.mem.indexOfScalar(u16, &name, 0) orelse name.len;
    return std.unicode.utf16LeToUtf8Alloc(a, name[0..len]) catch |e| switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        else => null,
    };
}
