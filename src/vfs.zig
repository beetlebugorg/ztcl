//! The mounts of zip archives under `//zipfs:/`, and the `zipfs`
//! command.
//!
//! Each interpreter has a table of mounts. A mount has a point (such
//! as `app` for `//zipfs:/app`) and an archive of `zipread.zig`. The
//! commands `open`, `source`, `glob`, and `file` call `find` first,
//! with the path of the script. A path that starts with `//zipfs:/`
//! is a path of the table, and other paths go to the jail of
//! `fsroot.zig` or to the host. `//zipfs:/` is not a path of the jail
//! or of a host, so a mount hides no real file. The lookup is before
//! the jail and the host, so it is the same in both modes of `file`.
//!
//! A script writes a file of a mount in memory, as in tclZipfs.c: the
//! descriptor is a file of a private file system of `memfs.zig`, and its
//! close puts the data in `Mount.written`. No file of the host changes,
//! and a new file, a folder, or a delete is an error. A path is normalized as text, and a `..`
//! above `//zipfs:/` stays at `//zipfs:/`, as in a real root folder.
//! `read` decompresses an entry whole into memory of the interpreter,
//! so the memory limit applies to the output before the decode runs,
//! and the size in the central header is the limit of the output. A
//! zip bomb stops at the memory limit. Each byte of output is work by
//! the rule of `cmds.chargeWork`.
//!
//! `zipfs mount` of a file reads the file through `fsroot.zig`, so the
//! archive is a file that the script can open. The embedder mounts
//! memory of its own with `mountBytes`, as the payload of a binary of
//! `ztcl build`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("interp/interp.zig");
const zipread = @import("zipread.zig");
const zipwrite = @import("zipwrite.zig");
const cmds = @import("cmds.zig");
const memfs = @import("memfs.zig");
const sys = @import("sys.zig");
const regex = @import("regex.zig");
const features = @import("features.zig");
const value = @import("value.zig");
const Interp = interp.Interp;
const Value = value.Value;
const Cmd = interp.Cmd;
const Error = interp.Error;

pub const root = "//zipfs:/";

pub const Mount = struct {
    /// The point below the root, with no leading or trailing `/`.
    point: []const u8,
    /// The name of the zip file, or the empty string for memory of
    /// the embedder.
    file: []const u8,
    z: zipread.Archive,
    /// A mount of `zipfs mountdata`: the script can unmount it.
    data: bool = false,
    /// The data of each file that a script wrote, by name. It hides the
    /// data of the archive until the unmount, and no file changes.
    written: std.StringHashMapUnmanaged([]const u8) = .empty,
};

pub const State = struct {
    mounts: std.ArrayList(Mount) = .empty,
    /// The current folder after `cd` to a path of the table, as
    /// `//zipfs:/a/b`, or null when it is a folder of the jail or the
    /// host. A relative path is then a path of the table.
    cwd: ?[]const u8 = null,
    /// The files that a script opened to write, in memory: the path is
    /// the mount point and the name. `wfs_fd` keeps the file system.
    wfs: ?*memfs.Fs = null,
    wfs_fd: i32 = -1,
};

/// Ends the file system of the written files.
pub fn drop(it: *Interp) void {
    if (it.vfs.wfs_fd >= 0) memfs.close(it.vfs.wfs_fd);
    it.vfs.wfs_fd = -1;
    it.vfs.wfs = null;
}

/// The hook of a close of a written file: its data goes to the mount.
fn changed(ctx: ?*anyopaque, path: []const u8) void {
    const it: *Interp = @ptrCast(@alignCast(ctx.?));
    const fs = it.vfs.wfs orelse return;
    const e = memfs.get(fs, path) orelse return;
    if (e.dir) return;
    var best: ?*Mount = null;
    for (it.vfs.mounts.items) |*m| {
        if (under(path, m.point) and path.len > m.point.len and (best == null or m.point.len > best.?.point.len)) best = m;
    }
    const m = best orelse return;
    const rel = if (m.point.len == 0) path else path[m.point.len + 1 ..];
    const a = it.alloc();
    const name = a.dupe(u8, rel) catch return;
    const data = a.dupe(u8, e.data) catch return;
    m.written.put(a, name, data) catch return;
}

/// The descriptor of a file of a mount, opened to write with `flags`.
/// tclZipfs.c writes only a file of the archive, in memory: a new file
/// and a folder are errors.
pub fn openWrite(it: *Interp, h: Hit, path: []const u8, flags: sys.OpenFlags) Error!i32 {
    const k = kind(it, h);
    if (k == .dir) return isDirError(it, "couldn't open", path);
    const m = h.m orelse return notCreated(it, path);
    if (k == .none) return notCreated(it, path);
    // A file with a password needs it, as for a read.
    const data = try read(it, h, "couldn't open", path);
    if (it.vfs.wfs == null) {
        const p = memfs.private(it.counter.allocator(), .{ .ctx = it, .changed = changed }) catch return error.OutOfMemory;
        it.vfs.wfs = p.fs;
        it.vfs.wfs_fd = p.fd;
    }
    const key = if (m.point.len == 0) h.rel else try std.mem.concat(it.alloc(), u8, &.{ m.point, "/", h.rel });
    memfs.load(it.vfs.wfs.?, key, data, 0) catch return error.OutOfMemory;
    return switch (memfs.openIn(it.vfs.wfs.?, key, flags)) {
        .fd => |x| x,
        .err => |e| @import("fsroot.zig").posixError(it, e, try std.fmt.allocPrint(it.alloc(), "couldn't open \"{s}\": ", .{path})),
    };
}

/// `file attributes` of a path of the table, as tclZipfs.c gives them.
/// Each attribute is read-only.
pub fn attributes(it: *Interp, h: Hit, opts: []const Value) Error!Value {
    const a = it.alloc();
    const names = [_][]const u8{ "-archive", "-compsize", "-crc", "-mount", "-offset", "-permissions", "-uncompsize" };
    if (kind(it, h) == .none) return it.failCode("POSIX ENOENT {no such file or directory}", "file not found: no such file or directory", .{});
    var vals: [names.len]Value = .{ .{ .str = "" }, .{ .int = 0 }, .{ .int = 0 }, .{ .str = "" }, .{ .int = 0 }, .{ .str = "0o555" }, .{ .int = 0 } };
    if (h.m) |m| {
        vals[0] = .{ .str = fileOf(m.*) };
        vals[3] = .{ .str = try std.mem.concat(a, u8, &.{ root, m.point }) };
        if (h.rel.len > 0) if (m.z.find(h.rel)) |e| {
            vals[1] = .{ .int = @intCast(e.csize) };
            vals[2] = .{ .int = e.crc };
            vals[4] = .{ .int = @intCast(e.data) };
            vals[6] = .{ .int = @intCast(if (m.written.get(h.rel)) |d| d.len else e.size) };
        };
    }
    if (opts.len > 1) return it.failCode("TCL ZIPFS UNSUPPORTED", "unsupported operation", .{});
    if (opts.len == 1) {
        const o = try it.str(opts[0]);
        for (names, 0..) |n, i| if (std.mem.eql(u8, n, o)) return vals[i];
        return it.failWords(&.{ "TCL", "LOOKUP", "INDEX", "option", o }, "bad option \"{s}\": must be -archive, -compsize, -crc, -mount, -offset, -permissions, or -uncompsize", .{o});
    }
    var out: [names.len * 2]Value = undefined;
    for (names, 0..) |n, i| {
        out[2 * i] = .{ .str = n };
        out[2 * i + 1] = vals[i];
    }
    return value.wrapList(a, try a.dupe(Value, &out));
}

fn notCreated(it: *Interp, path: []const u8) Error {
    return it.failCode("POSIX ENOTSUP {operation not supported}", "file \"{s}\" not created: operation not supported", .{path});
}

pub const Kind = enum { none, file, dir };

/// A path of the table.
pub const Hit = struct {
    /// Null for a folder above each mount, such as `//zipfs:/`.
    m: ?*Mount,
    /// The name in the archive. The empty string is the mount point.
    rel: []const u8,
    /// The normal path, `//zipfs:/` and the parts.
    full: []const u8,
};

/// True when the path is a path of the table.
pub fn isOurs(path: []const u8) bool {
    return std.mem.startsWith(u8, path, "//zipfs:");
}

/// True when `path` does not depend on the current folder.
fn absolute(path: []const u8) bool {
    if (path.len == 0) return false;
    if (path[0] == '/' or path[0] == '~' or path[0] == '\\') return true;
    return path.len >= 2 and path[1] == ':' and std.ascii.isAlphabetic(path[0]);
}

/// `path` in the current folder: a relative path after `cd` to a path
/// of the table is that folder and the path. Other paths stay.
pub fn resolve(it: *Interp, path: []const u8) Error![]const u8 {
    const c = it.vfs.cwd orelse return path;
    if (absolute(path)) return path;
    return std.mem.concat(it.alloc(), u8, &.{ c, "/", path });
}

/// True when `path` in the current folder is a path of the table.
pub fn isOursHere(it: *Interp, path: []const u8) bool {
    return isOurs(path) or (it.vfs.cwd != null and !absolute(path));
}

/// The parts of a path below the root, with `.` and `..` resolved.
fn parts(it: *Interp, path: []const u8) Error![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var iter = std.mem.tokenizeScalar(u8, path["//zipfs:".len..], '/');
    while (iter.next()) |w| {
        if (std.mem.eql(u8, w, ".")) continue;
        if (std.mem.eql(u8, w, "..")) {
            if (out.items.len > 0) out.items.len -= 1;
            continue;
        }
        try out.append(it.alloc(), w);
    }
    return out.items;
}

/// The hit of `path`, or null for a path outside the table.
pub fn find(it: *Interp, given: []const u8) Error!?Hit {
    const path = try resolve(it, given);
    if (!isOurs(path)) return null;
    const ps = try parts(it, path);
    const joined = try std.mem.join(it.alloc(), "/", ps);
    const full = try std.mem.concat(it.alloc(), u8, &.{ root, joined });
    var best: ?*Mount = null;
    for (it.vfs.mounts.items) |*m| {
        if (under(joined, m.point) and (best == null or m.point.len > best.?.point.len)) best = m;
    }
    // A path that an earlier mount has stays with that mount: a later
    // mount below it does not hide the entry (zipfs.test
    // zipfs-mount-nested-2).
    for (it.vfs.mounts.items) |*m| {
        if (!under(joined, m.point)) continue;
        const rel = if (m.point.len == 0) joined else if (joined.len == m.point.len) "" else joined[m.point.len + 1 ..];
        if (rel.len > 0 and m.z.find(rel) != null) {
            best = m;
            break;
        }
    }
    if (best) |m| {
        // A mount on the root has the point "": no slash follows it.
        const rel = if (m.point.len == 0) joined else if (joined.len == m.point.len) "" else joined[m.point.len + 1 ..];
        return .{ .m = m, .rel = rel, .full = full };
    }
    return .{ .m = null, .rel = joined, .full = full };
}

/// True when `path` is `point` or below it.
fn under(path: []const u8, point: []const u8) bool {
    if (point.len == 0) return true;
    if (!std.mem.startsWith(u8, path, point)) return false;
    return path.len == point.len or path[point.len] == '/';
}

/// The hit of a path of a command. A path outside the table needs the
/// capability `host` (`channels` for `open` and `source`, `file` for
/// `file` and `glob`), and without it the path is the error
/// "permission denied". Gives null for a path of the jail or the host.
pub fn gate(it: *Interp, path: []const u8, host: interp.Capability, what: []const u8) Error!?Hit {
    if (try find(it, path)) |h| return h;
    if (!has(it, host)) return it.failCode("POSIX EACCES {permission denied}", "{s} \"{s}\": permission denied", .{ what, path });
    return null;
}

/// The kind of a hit.
pub fn kind(it: *Interp, h: Hit) Kind {
    if (h.m) |m| {
        if (m.z.isDir(h.rel)) return .dir;
        if (m.z.find(h.rel) != null) return .file;
    }
    // A folder above a mount point, or the root. With a mount on the
    // root, a folder above another mount is a folder too (zipfs.test
    // zipfs-find-root-path).
    const here = h.full[root.len..];
    for (it.vfs.mounts.items) |m| {
        if (here.len == 0 or (m.point.len > here.len and under(m.point, here))) return .dir;
    }
    return .none;
}

/// The data of `fsroot.Info` for a hit, or null.
pub fn stat(it: *Interp, h: Hit) ?@import("fsroot.zig").Info {
    const k = kind(it, h);
    if (k == .none) return null;
    var size: u64 = 0;
    var mtime: i64 = 0;
    if (h.m) |m| if (m.z.find(h.rel)) |e| {
        mtime = e.mtime;
        if (it.tcl != .v8_6 and comptime features.on("clock")) mtime = @import("clock.zig").localSeconds(it, e.dos) orelse e.dos;
        if (!e.dir) size = if (m.written.get(h.rel)) |d| d.len else e.size;
    };
    // Tcl 9 gives each entry the mode 0555, and 0 for the inode, the
    // links, and the device (ZipEntryStat of tclZipfs.c).
    if (it.tcl != .v8_6) return .{ .mode = if (k == .dir) 0o040555 else 0o100555, .size = size, .mtime = mtime, .atime = mtime, .ctime = mtime, .ino = 0, .nlink = 0, .uid = 0, .gid = 0, .dev = 0, .blocks = .{ 0, 0 } };
    const mode: u32 = if (k == .dir) 0o040555 else 0o100444;
    // The inode is a hash of the path, so `file copy` sees two names as
    // two files.
    const ino = std.hash.Wyhash.hash(0, h.full) >> 1;
    return .{ .mode = mode, .size = size, .mtime = mtime, .atime = mtime, .ctime = mtime, .ino = ino, .nlink = 1, .uid = 0, .gid = 0, .dev = 0x7a6970 };
}

/// The error of a write to the table.
pub fn readOnly(it: *Interp, what: []const u8, path: []const u8) Error {
    return it.failCode("POSIX EROFS {read-only file system}", "{s} \"{s}\": read-only file system", .{ what, path });
}

fn noFile(it: *Interp, what: []const u8, path: []const u8) Error {
    // tclZipfs.c names the file of an open that finds none.
    if (std.mem.eql(u8, what, "couldn't open")) return it.failCode("POSIX ENOENT {no such file or directory}", "file \"{s}\" not found: no such file or directory", .{path});
    return it.failCode("POSIX ENOENT {no such file or directory}", "{s} \"{s}\": no such file or directory", .{ what, path });
}

/// The bytes of the file of a hit. `what` starts the error message.
pub fn read(it: *Interp, h: Hit, what: []const u8, path: []const u8) Error![]const u8 {
    const m = h.m orelse return if (kind(it, h) == .dir) isDirError(it, what, path) else noFile(it, what, path);
    if (m.written.get(h.rel)) |d| return d;
    const e = m.z.find(h.rel) orelse return if (m.z.isDir(h.rel)) isDirError(it, what, path) else noFile(it, what, path);
    if (e.dir) return isDirError(it, what, path);
    if (e.size64) return it.failCode("TCL ZIPFS FILE_SIZE", "file size error (may be zip64)", .{});
    try cmds.chargeWork(it, std.math.cast(usize, e.size) orelse std.math.maxInt(usize));
    const data = m.z.extract(it.alloc(), e) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        // The messages of tclZipfs.c.
        error.NoPassword => return it.failCode("TCL ZIPFS PASSWORD", "decryption failed - no password provided", .{}),
        error.BadPassword => return it.failCode("TCL ZIPFS PASSWORD", "invalid password", .{}),
        error.BadCrc => return it.failCode("TCL ZIPFS CRC", "invalid CRC", .{}),
        error.BadInflate => return it.failCode("TCL ZIPFS DECOMPRESS", "decompression error", .{}),
        else => return it.failCode("POSIX EIO {input/output error}", "{s} \"{s}\": bad data in the zip archive", .{ what, path }),
    };
    try it.checkMem();
    return data;
}

fn isDirError(it: *Interp, what: []const u8, path: []const u8) Error {
    if (it.tcl9()) return it.failCode("POSIX EISDIR {is a directory}", "{s} \"{s}\": is a directory", .{ what, path });
    return it.failCode("POSIX EISDIR {illegal operation on a directory}", "{s} \"{s}\": illegal operation on a directory", .{ what, path });
}

/// The names in the folder of a hit, with no path.
pub fn list(it: *Interp, h: Hit) Error![]const []const u8 {
    const a = it.alloc();
    var out: std.ArrayList([]const u8) = .empty;
    // The names of each mount that has the folder: mounts on the same
    // path show together (zipfs.test zipfs-mount-nested-2).
    const here = h.full[root.len..];
    for (it.vfs.mounts.items) |*m| {
        if (!under(here, m.point)) continue;
        const rel = if (m.point.len == 0) here else if (here.len == m.point.len) "" else here[m.point.len + 1 ..];
        const pre = if (rel.len == 0) "" else try std.mem.concat(a, u8, &.{ rel, "/" });
        var i = m.z.lowerBound(pre);
        while (i < m.z.entries.len and std.mem.startsWith(u8, m.z.entries[i].name, pre)) : (i += 1) {
            const rest = m.z.entries[i].name[pre.len..];
            if (rest.len == 0) continue;
            const name = rest[0 .. std.mem.indexOfScalar(u8, rest, '/') orelse rest.len];
            if (out.items.len > 0 and std.mem.eql(u8, out.items[out.items.len - 1], name)) continue;
            try addUnique(a, &out, name);
        }
    }
    // The mount points below the folder.
    for (it.vfs.mounts.items) |m| {
        if (m.point.len <= here.len or !under(m.point, here)) continue;
        const rest = if (here.len == 0) m.point else m.point[here.len + 1 ..];
        try addUnique(a, &out, rest[0 .. std.mem.indexOfScalar(u8, rest, '/') orelse rest.len]);
    }
    return out.items;
}

fn addUnique(a: std.mem.Allocator, out: *std.ArrayList([]const u8), name: []const u8) !void {
    for (out.items) |x| if (std.mem.eql(u8, x, name)) return;
    try out.append(a, name);
}

/// `glob` on a pattern of the table. Each part of the pattern matches
/// one part of a path, with the rules of `string match`.
pub fn glob(it: *Interp, given: []const u8, results: *std.ArrayList([]const u8)) Error!void {
    const pattern = try resolve(it, given);
    // A relative pattern gives the names relative to the current folder.
    const strip: usize = if (pattern.ptr != given.ptr) (try find(it, it.vfs.cwd.?)).?.full.len else 0;
    const ps = try parts(it, pattern);
    var level: std.ArrayList([]const u8) = .empty;
    try level.append(it.alloc(), "");
    for (ps) |p| {
        var next: std.ArrayList([]const u8) = .empty;
        for (level.items) |dir| {
            const h = (try find(it, try std.mem.concat(it.alloc(), u8, &.{ root, dir }))).?;
            if (kind(it, h) != .dir) continue;
            for (try list(it, h)) |name| {
                // As in Tcl, a pattern matches a name with a leading `.`
                // only when the pattern has the `.`.
                if (name[0] == '.' and p[0] != '.') continue;
                if (!cmds.globMatch(p, name, false)) continue;
                try next.append(it.alloc(), if (dir.len == 0) name else try std.mem.concat(it.alloc(), u8, &.{ dir, "/", name }));
            }
        }
        level = next;
    }
    std.mem.sort([]const u8, level.items, {}, lessThan);
    for (level.items) |p| {
        const full = try std.mem.concat(it.alloc(), u8, &.{ root, p });
        const skip = if (strip == 0) 0 else if (std.mem.endsWith(u8, it.vfs.cwd.?, "/") or strip == root.len) strip else strip + 1;
        const rel = full[@min(skip, full.len)..];
        // A pattern that starts with `./` keeps it in each name, as in
        // Tcl (`glob -dir . *` gives `./name`, zipfs.test bug-4676f5c78).
        try results.append(it.alloc(), if (strip != 0 and std.mem.startsWith(u8, given, "./")) try std.mem.concat(it.alloc(), u8, &.{ "./", rel }) else rel);
    }
}

fn lessThan(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

/// A path that zipfs gets on Windows, as tclZipfs.c reads it there: `\\`
/// is a separator, and with `drive` a drive letter first goes away
/// (zipfs-canonical-drivepath, zipfs-mount-basic-on-bslash).
fn winForm(a: std.mem.Allocator, path: []const u8, drive: bool) error{OutOfMemory}![]const u8 {
    if (comptime @import("builtin").os.tag != .windows) return path;
    const out = try a.dupe(u8, path);
    std.mem.replaceScalar(u8, out, '\\', '/');
    if (drive and out.len >= 2 and std.ascii.isAlphabetic(out[0]) and out[1] == ':') return out[2..];
    return out;
}

/// The point of a mount from a script word: `app`, `/app`, or
/// `//zipfs:/app` give `app`. Gives null for a bad point.
fn pointOf(it: *Interp, word0: []const u8) Error!?[]const u8 {
    const word = try winForm(it.alloc(), word0, false);
    const full = if (isOurs(word)) word else try std.mem.concat(it.alloc(), u8, &.{ root, word });
    const ps = try parts(it, full);
    const joined = try std.mem.join(it.alloc(), "/", ps);
    if (joined.len > 0 and !zipread.goodName(joined)) return null;
    return joined;
}

/// Mounts the zip archive `bytes` at `point`. The embedder keeps
/// `bytes` alive until the interpreter ends or the mount goes away.
pub fn mountBytes(it: *Interp, point: []const u8, file: []const u8, bytes: []const u8) (zipread.Error || error{InUse})!void {
    for (it.vfs.mounts.items) |m| if (std.mem.eql(u8, m.point, point)) return error.InUse;
    const z = try zipread.Archive.parse(it.alloc(), bytes);
    try it.vfs.mounts.append(it.alloc(), .{ .point = try it.alloc().dupe(u8, point), .file = try it.alloc().dupe(u8, file), .z = z });
}

/// The error of Tcl for an archive that ZipFSFindTOC of tclZipfs.c
/// does not read, with the error code TCL ZIPFS and the kind.
fn tocCheck(it: *Interp, bytes: []const u8) Error!void {
    const e = zipread.tocError(bytes) orelse return;
    return it.failCode(try std.fmt.allocPrint(it.alloc(), "TCL ZIPFS {s}", .{e[1]}), "{s}", .{e[0]});
}

/// The error of a mount on a mount point that has one, as tclZipfs.c
/// words it: the archive of that mount, and the point.
fn busy(it: *Interp, point: []const u8) Error {
    for (it.vfs.mounts.items) |m| if (std.mem.eql(u8, m.point, point)) return it.fail("{s} is already mounted on {s}{s}", .{ fileOf(m), root, point });
    return it.fail("{s}{s} is already mounted", .{ root, point });
}

/// The archive that `zipfs mount` names for a mount: "Memory Buffer"
/// for `zipfs mountdata`, as tclZipfs.c names it.
fn fileOf(m: Mount) []const u8 {
    return if (m.data) "Memory Buffer" else m.file;
}

fn has(it: *Interp, cap: interp.Capability) bool {
    return it.capabilities & @backingInt(cap) != 0;
}

fn cmdZipfs(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("zipfs subcommand ?arg ...?");
    const sub = try it.str(argv[1]);
    const a = it.alloc();
    const eql = std.mem.eql;
    if (eql(u8, sub, "root")) {
        if (argv.len != 2) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"zipfs root \"", .{});
        return .{ .str = root };
    }
    if (eql(u8, sub, "mount")) {
        // The password of an encrypted archive is the 5th word (Tcl 9.1).
        if (argv.len > 5 or (argv.len == 5 and !it.tcl9())) {
            if (it.tcl9()) return it.wrongArgs("zipfs mount ?zipfile? ?mountpoint? ?password?");
            return it.wrongArgs("zipfs mount ?zipfile? ?mountpoint?");
        }
        if (argv.len == 2) {
            var out: std.ArrayList(Value) = .empty;
            for (it.vfs.mounts.items) |m| {
                try out.append(a, .{ .str = try std.mem.concat(a, u8, &.{ root, m.point }) });
                try out.append(a, .{ .str = fileOf(m) });
            }
            return value.wrapList(a, out.items);
        }
        if (argv.len == 3) {
            // The zip file of a mount point.
            const p = (try pointOf(it, try it.str(argv[2]))) orelse return Value.empty;
            for (it.vfs.mounts.items) |m| if (eql(u8, m.point, p)) return .{ .str = fileOf(m) };
            return Value.empty;
        }
        if (!has(it, .file)) return it.fail("zipfs mount of a file needs the file capability", .{});
        const file = try it.str(argv[2]);
        const word = try it.str(argv[3]);
        // A UNC path is no mount point, as in tclZipfs.c, also with
        // backslashes on Windows (`\\srv\share`).
        const unc = try winForm(it.alloc(), word, false);
        if ((std.mem.startsWith(u8, unc, "//") and !isOurs(unc)) or drivePath(word)) return it.fail("Invalid mount path \"{s}\"", .{word});
        const point = (try pointOf(it, word)) orelse return it.fail("bad mount point \"{s}\"", .{word});
        const bytes = try readHost(it, file);
        const password: ?[]const u8 = if (argv.len == 5) try a.dupe(u8, try it.str(argv[4])) else null;
        try tocCheck(it, bytes);
        // The mount keeps the normal path of the archive, as `zipfs mount`
        // gives it back (zipfs.test zipfs-mount-one-arg-2).
        const norm = it.str(try it.callWords(&.{ .{ .str = "::tcl::file::normalize" }, .{ .str = file } })) catch file;
        mountBytes(it, point, norm, bytes) catch |e| return switch (e) {
            error.OutOfMemory => error.OutOfMemory,
            error.InUse => busy(it, point),
            else => it.fail("archive \"{s}\" is not a valid zip archive: {s}", .{ file, @errorName(e) }),
        };
        it.vfs.mounts.items[it.vfs.mounts.items.len - 1].z.password = password;
        return .{ .str = try std.mem.concat(a, u8, &.{ root, point }) };
    }
    if (eql(u8, sub, "unmount")) {
        if (argv.len != 3) return it.wrongArgs("zipfs unmount mountpoint");
        const word = try it.str(argv[2]);
        const p = (try pointOf(it, word)) orelse return Value.empty;
        for (it.vfs.mounts.items, 0..) |m, i| {
            if (!eql(u8, m.point, p)) continue;
            // An embedder mount stays: its memory belongs to the embedder.
            if (m.file.len == 0 and !m.data) return it.fail("\"{s}\" is a mount of the program", .{word});
            // A channel open on a file of the mount keeps it (zipfs-unmount-2).
            for (it.chans.table.values()) |c| if (c.zip_point.len > 0 and eql(u8, c.zip_point, m.point))
                return it.failCode("POSIX EBUSY {device or resource busy}", "filesystem is busy", .{});
            _ = it.vfs.mounts.orderedRemove(i);
            return Value.empty;
        }
        return Value.empty;
    }
    if (eql(u8, sub, "exists")) {
        if (argv.len != 3) return it.wrongArgs("zipfs exists filename");
        const h = (try find(it, try it.str(argv[2]))) orelse return .{ .int = 0 };
        return .{ .int = @intFromBool(kind(it, h) != .none) };
    }
    if (eql(u8, sub, "info")) {
        if (argv.len != 3) return it.wrongArgs("zipfs info filename");
        const path = try it.str(argv[2]);
        const h = (try find(it, path)) orelse return it.fail("path \"{s}\" not found in any zipfs volume", .{path});
        const m = h.m orelse return it.fail("path \"{s}\" not found in any zipfs volume", .{path});
        // A mount point gives the archive, two sizes of 0, and the offset
        // of the archive in its file (zipfs.test zipfs-info-mountpoint).
        if (h.rel.len == 0) {
            var top = [_]Value{ .{ .str = fileOf(m.*) }, .{ .int = 0 }, .{ .int = 0 }, .{ .int = @intCast(m.z.base) } };
            return value.wrapList(a, try a.dupe(Value, &top));
        }
        const e = m.z.find(h.rel) orelse return it.fail("path \"{s}\" not found in any zipfs volume", .{path});
        var out = [_]Value{ .{ .str = fileOf(m.*) }, .{ .int = @intCast(e.size) }, .{ .int = @intCast(e.csize) }, .{ .int = @intCast(e.data) } };
        return value.wrapList(a, try a.dupe(Value, &out));
    }
    if (eql(u8, sub, "list")) {
        if (argv.len > 4) return it.wrongArgs("zipfs list ?(-glob|-regexp)? ?pattern?");
        // zipfs.c, ZipFSListObjCmd: an option with no pattern after it is
        // the pattern, and a unique prefix of an option is the option.
        var pat: ?[]const u8 = null;
        var re: ?*regex.Regex = null;
        if (argv.len == 4) {
            const o = try it.str(argv[2]);
            const g = o.len > 0 and std.mem.startsWith(u8, "-glob", o);
            const r = o.len > 0 and std.mem.startsWith(u8, "-regexp", o);
            if (g == r) return it.failWords(&.{ "TCL", "LOOKUP", "INDEX", "option", o }, "{s} option \"{s}\": must be -glob or -regexp", .{ if (g) "ambiguous" else "bad", o });
            pat = try it.str(argv[3]);
            if (r) {
                if (comptime !features.on("regexp")) return features.fail(it, "regexp", "zipfs list -regexp");
                re = try regex.compile(it, pat.?, .{});
            }
        } else if (argv.len == 3) pat = try it.str(argv[2]);
        var out: std.ArrayList(Value) = .empty;
        for (it.vfs.mounts.items) |m| {
            // tclZipfs.c lists the mount point as an entry of its archive.
            for (0..m.z.entries.len + 1) |i| {
                const name = if (i == 0) "" else m.z.entries[i - 1].name;
                const full = if (i == 0) try std.mem.concat(a, u8, &.{ root, m.point }) else try std.mem.concat(a, u8, &.{ root, m.point, if (m.point.len > 0) "/" else "", name });
                if (re) |x| {
                    var mt = try regex.Matcher.init(it, x, full);
                    if (!try mt.search(0)) continue;
                } else if (pat) |p| if (!cmds.globMatch(p, full, false)) continue;
                try out.append(a, .{ .str = full });
            }
        }
        return value.wrapList(a, out.items);
    }
    if (it.tcl9()) {
        if (try zipfs9(it, argv, sub)) |v| return v;
        return it.failWords(&.{ "TCL", "LOOKUP", "SUBCOMMAND", sub }, "unknown or ambiguous subcommand \"{s}\": must be canonical, exists, find, info, list, lmkimg, lmkzip, mkimg, mkkey, mkzip, mount, mountdata, root, or unmount", .{sub});
    }
    return it.fail("unknown or ambiguous subcommand \"{s}\": must be exists, info, list, mount, root, or unmount", .{sub});
}

/// The subcommands that only Tcl 9.1 has (zipfs.c, ZipFSCanonicalObjCmd,
/// ZipFSFindObjCmd, ZipFSMkZipObjCmd, ZipFSMountBufferObjCmd, and
/// ZipFSMkKeyObjCmd). Gives null for a word that is none of them. `mkimg`
/// and `lmkimg` need a program image: they give an error after the
/// checks of their arguments.
fn zipfs9(it: *Interp, argv: []const Value, sub: []const u8) Error!?Value {
    const eql = std.mem.eql;
    const a = it.alloc();
    if (eql(u8, sub, "canonical")) {
        if (argv.len < 3 or argv.len > 4) return it.wrongArgs("zipfs canonical ?mountpoint? filename");
        const file0 = try it.str(argv[argv.len - 1]);
        const file = if (isZipPath(file0)) file0 else try winForm(a, file0, true);
        var base: []const u8 = root;
        if (argv.len == 4) {
            const m = try it.str(argv[2]);
            base = if (isZipPath(m)) m else try std.mem.concat(a, u8, &.{ root, std.mem.trimStart(u8, m, "/") });
        }
        if (isZipPath(file)) return .{ .str = try canonical(a, file) };
        const sep = if (std.mem.endsWith(u8, base, "/")) "" else "/";
        return .{ .str = try canonical(a, try std.mem.concat(a, u8, &.{ base, sep, std.mem.trimStart(u8, file, "/") })) };
    }
    if (eql(u8, sub, "find")) {
        if (argv.len != 3) return it.wrongArgs("zipfs find directoryName");
        // tclZipfs.c, zipfs.tcl: a walk of `glob` from the folder, with
        // the hidden names, on a path of the table or of the host. A
        // mount point and each folder above it are folders of the walk.
        const walk_find = "{dir} {set r {}; foreach f [glob -nocomplain -directory $dir * .*] {" ++
            "if {[file tail $f] in {. ..}} continue; lappend r $f; " ++
            "if {[file isdirectory $f]} {lappend r {*}[apply [lindex [info level 0] 1] $f]}}; return $r}";
        const words = [_]Value{ .{ .str = "::apply" }, .{ .str = walk_find }, argv[2] };
        return try it.evalWords(&words);
    }
    if (eql(u8, sub, "mountdata")) {
        if (argv.len != 4) return it.wrongArgs("zipfs mountdata data mountpoint");
        const data = if (argv[2] == .bytes) argv[2].bytes.data else try @import("more.zig").toBytes(it, try it.str(argv[2]));
        const word = try it.str(argv[3]);
        // A UNC path is no mount point, as in tclZipfs.c, also with
        // backslashes on Windows (`\\srv\share`).
        const unc = try winForm(it.alloc(), word, false);
        if ((std.mem.startsWith(u8, unc, "//") and !isOurs(unc)) or drivePath(word)) return it.fail("Invalid mount path \"{s}\"", .{word});
        const point = (try pointOf(it, word)) orelse return it.fail("bad mount point \"{s}\"", .{word});
        if (data.len < 22) return it.failCode("TCL ZIPFS FILE_SIZE", "illegal file size", .{});
        try tocCheck(it, data);
        mountBytes(it, point, "", try a.dupe(u8, data)) catch |e| return switch (e) {
            error.OutOfMemory => error.OutOfMemory,
            error.InUse => busy(it, point),
            error.NotZip => it.fail("archive directory end signature not found", .{}),
            else => it.fail("archive directory truncated", .{}),
        };
        it.vfs.mounts.items[it.vfs.mounts.items.len - 1].data = true;
        return .{ .str = try std.mem.concat(a, u8, &.{ root, point }) };
    }
    if (eql(u8, sub, "mkzip") or eql(u8, sub, "lmkzip")) {
        const listed = sub[0] == 'l';
        if (listed) {
            if (argv.len < 4 or argv.len > 5) return it.wrongArgs("zipfs lmkzip outfile inlist ?password?");
        } else if (argv.len < 4 or argv.len > 6) return it.wrongArgs("zipfs mkzip outfile indir ?strip? ?password?");
        const pw_at: usize = if (listed) 4 else 5;
        if (argv.len > pw_at and (try it.str(argv[pw_at])).len > 0) return it.fail("zip passwords are not supported", .{});
        if (!has(it, .file)) return it.fail("zipfs {s} needs the file capability", .{sub});
        const out_file = try it.str(argv[2]);
        var entries: std.ArrayList(zipwrite.Entry) = .empty;
        // `lmkzip`: INLIST has pairs of a file and its name in the archive
        // (zipfs.c, ZipFSLMkZipObjCmd).
        const pairs = if (listed) try it.list(argv[3]) else &[_]Value{};
        if (listed and pairs.len % 2 != 0) return it.failCode("TCL ZIPFS LIST_LENGTH", "need even number of elements", .{});
        var pi: usize = 0;
        while (pi < pairs.len) : (pi += 2) {
            const file = try it.str(pairs[pi]);
            try entries.append(a, .{ .name = try it.str(pairs[pi + 1]), .data = try readHost(it, file) });
        }
        if (!listed) {
            const in_dir = std.mem.trimEnd(u8, try it.str(argv[3]), "/");
            // The folder itself, and each folder below it, has an entry.
            try entries.append(a, .{ .name = try std.mem.concat(a, u8, &.{ in_dir, "/" }), .data = "" });
            try walkDirs(it, in_dir, try std.mem.concat(a, u8, &.{ in_dir, "/" }), &entries, true);
        }
        // Tcl: zipfs.c, ComputeNameInArchive: the name is the path of the
        // file, with STRIP removed from its start and no leading slash. A
        // path that does not start with STRIP, or is no longer than it,
        // is left out.
        const strip = if (!listed and argv.len >= 5) try it.str(argv[4]) else "";
        var kept: usize = 0;
        for (entries.items) |e| {
            var name = e.name;
            if (strip.len > 0) {
                if (name.len <= strip.len or !std.mem.startsWith(u8, name, strip)) continue;
                name = name[strip.len..];
            }
            name = std.mem.trimStart(u8, name, "/");
            // A folder given as `.` gives names with no `./` at their
            // start, as Tcl writes them (zipfs-2.2, zipfs-2.8).
            while (std.mem.startsWith(u8, name, "./")) name = std.mem.trimStart(u8, name[2..], "/");
            if (name.len == 0 or std.mem.eql(u8, name, ".")) continue;
            entries.items[kept] = .{ .name = name, .data = e.data };
            kept += 1;
        }
        entries.shrinkRetainingCapacity(kept);
        // An archive of folders alone, as of a folder that does not
        // exist, is empty (zipfs-2.1).
        const files = for (entries.items) |e| {
            if (!std.mem.endsWith(u8, e.name, "/")) break true;
        } else false;
        if (!files) return it.failCode("TCL ZIPFS EMPTY", "empty archive", .{});
        const bytes = zipwrite.write(a, entries.items, true) catch |e| return switch (e) {
            error.OutOfMemory => error.OutOfMemory,
            error.TooLarge => it.fail("archive too large", .{}),
        };
        const fsroot = @import("fsroot.zig");
        const what = try std.fmt.allocPrint(a, "couldn't open \"{s}\": ", .{out_file});
        const rel = (try fsroot.normal(it, out_file)) orelse return it.failCode("POSIX EACCES {permission denied}", "{s}permission denied", .{what});
        const fd = switch (try fsroot.openRel(it, rel, .{ .access = .write, .create = true, .truncate = true }, 0o644)) {
            .fd => |x| x,
            .err => |err| return fsroot.posixError(it, err, what),
        };
        defer @import("sys.zig").close(fd);
        var off: usize = 0;
        while (off < bytes.len) {
            switch (@import("sys.zig").write(fd, bytes[off..])) {
                .n => |n| off += n,
                .again => {},
                .err => |f0| {
                    const f = @import("sys.zig").atLevel(f0, it.tcl9());
                    return it.failCode(try std.fmt.allocPrint(a, "POSIX {s} {{{s}}}", .{ f.name, f.text }), "{s}{s}", .{ what, f.text });
                },
            }
        }
        return Value.empty;
    }
    if (eql(u8, sub, "mkkey")) {
        // Tcl: zipfs.c, ZipFSMkKeyObjCmd: the bytes of the password in
        // reverse order, each with its high nibble bit-reversed, then the
        // length and the signature 0x5a5a4b50, little-endian.
        if (argv.len != 3) return it.wrongArgs("zipfs mkkey password");
        const pw = try it.str(argv[2]);
        if (pw.len == 0) return Value.empty;
        if (pw.len > 255 or std.mem.indexOfScalar(u8, pw, 0xff) != null) return it.failCode("TCL ZIPFS BAD_PASS", "illegal password", .{});
        const rot = [16]u8{ 0x00, 0x80, 0x40, 0xC0, 0x20, 0xA0, 0x60, 0xE0, 0x10, 0x90, 0x50, 0xD0, 0x30, 0xB0, 0x70, 0xF0 };
        const out = try a.alloc(u8, pw.len + 5);
        for (0..pw.len) |i| {
            const b = pw[pw.len - 1 - i];
            out[i] = (b & 0x0f) | rot[(b >> 4) & 0x0f];
        }
        out[pw.len] = @intCast(pw.len);
        std.mem.writeInt(u32, out[pw.len + 1 ..][0..4], 0x5a5a4b50, .little);
        return try value.newBytes(a, out);
    }
    if (eql(u8, sub, "mkimg")) {
        if (argv.len < 4 or argv.len > 7) return it.wrongArgs("zipfs mkimg outfile indir ?strip? ?password? ?infile?");
        var found: std.ArrayList(zipwrite.Entry) = .empty;
        if (has(it, .file)) try walk(it, try it.str(argv[3]), "", &found);
        if (found.items.len == 0) return it.failCode("TCL ZIPFS EMPTY", "empty archive", .{});
        return it.fail("zipfs mkimg is not supported", .{});
    }
    if (eql(u8, sub, "lmkimg")) {
        if (argv.len < 4 or argv.len > 6) return it.wrongArgs("zipfs lmkimg outfile inlist ?password? ?infile?");
        if ((try it.list(argv[3])).len % 2 != 0) return it.failCode("TCL ZIPFS LIST_LENGTH", "need even number of elements", .{});
        return it.fail("zipfs lmkimg is not supported", .{});
    }
    return null;
}

/// A zipfs path with no empty, `.`, or `..` part (zipfs.c,
/// CanonicalPath). A `..` drops the part before it, and never goes
/// above the root.
fn canonical(a: std.mem.Allocator, path: []const u8) error{OutOfMemory}![]const u8 {
    const rest = path[root.len..];
    var segs: std.ArrayList([]const u8) = .empty;
    var words = std.mem.splitScalar(u8, rest, '/');
    while (words.next()) |w| {
        if (w.len == 0 or std.mem.eql(u8, w, ".")) continue;
        if (std.mem.eql(u8, w, "..")) {
            _ = segs.pop();
            continue;
        }
        try segs.append(a, w);
    }
    const body = try std.mem.join(a, "/", segs.items);
    return std.mem.concat(a, u8, &.{ root, body });
}

fn isZipPath(p: []const u8) bool {
    return std.mem.startsWith(u8, p, "//zipfs:");
}

/// The files below `dir`, as entries with names relative to `dir`.
fn walk(it: *Interp, dir: []const u8, prefix: []const u8, out: *std.ArrayList(zipwrite.Entry)) Error!void {
    return walkDirs(it, dir, prefix, out, false);
}

/// `walk`, and with `dirs` an entry `NAME/` for each folder below `dir`,
/// as `zipfs mkzip` of Tcl writes (bug-7d5f1c1308 of zipfs.test).
fn walkDirs(it: *Interp, dir: []const u8, prefix: []const u8, out: *std.ArrayList(zipwrite.Entry), dirs: bool) Error!void {
    const fsroot = @import("fsroot.zig");
    const a = it.alloc();
    const rel = (try fsroot.normal(it, dir)) orelse return;
    const names = switch (try fsroot.listDir(it, rel)) {
        .ok => |l| l,
        .err => return,
    };
    for (names) |n| {
        const full = try std.mem.concat(a, u8, &.{ dir, "/", n });
        const crel = (try fsroot.normal(it, full)) orelse continue;
        const info = switch (try fsroot.stat(it, crel)) {
            .ok => |i| i,
            .err => continue,
        };
        const name = try std.mem.concat(a, u8, &.{ prefix, n });
        if (fsroot.isDir(info.mode)) {
            const sub = try std.mem.concat(a, u8, &.{ name, "/" });
            if (dirs) try out.append(a, .{ .name = sub, .data = "" });
            try walkDirs(it, full, sub, out, dirs);
        } else if (fsroot.isFile(info.mode)) {
            try out.append(a, .{ .name = name, .data = try readHost(it, full) });
        }
    }
}

/// The bytes of a file of the jail or the host, for `zipfs mount`.
fn readHost(it: *Interp, path: []const u8) Error![]const u8 {
    const fsroot = @import("fsroot.zig");
    const what = try std.fmt.allocPrint(it.alloc(), "couldn't open \"{s}\": ", .{path});
    // A file of a mount, such as an archive inside an archive, is read
    // from the mount (zipfs-mount-zip-in-zip).
    if (try find(it, path)) |h| return read(it, h, "couldn't open", path);
    const rel = (try fsroot.normal(it, path)) orelse return it.failCode("POSIX EACCES {permission denied}", "{s}permission denied", .{what});
    const fd = switch (try fsroot.openRel(it, rel, .{}, 0)) {
        .fd => |x| x,
        .err => |e| return fsroot.posixError(it, e, what),
    };
    defer sys.close(fd);
    var data: std.ArrayList(u8) = .empty;
    while (true) {
        try data.ensureUnusedCapacity(it.alloc(), 1 << 16);
        const got = switch (sys.readFile(fd, data.unusedCapacitySlice())) {
            .n => |x| x,
            .err => |e| return fsroot.posixError(it, e, what),
        };
        if (got == 0) break;
        data.items.len += got;
        try it.checkMem();
    }
    return data.items;
}

pub fn register(it: *Interp) std.mem.Allocator.Error!void {
    try it.register("zipfs", cmdZipfs);
}

/// A path with a drive letter, such as `C:/foo`: on Windows no mount
/// point, as in Tcl (zipfs-mount-on-drive of Tcl 9.1).
fn drivePath(word: []const u8) bool {
    if (comptime @import("builtin").os.tag != .windows) return false;
    return word.len >= 2 and word[1] == ':' and std.ascii.isAlphabetic(word[0]);
}
