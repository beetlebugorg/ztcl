//! The optional `file`, `glob`, `cd`, and `pwd` commands (capability
//! `file`). Each path goes through the jail of `fsroot.zig`. The commands
//! that make or read a link are errors, so a script has no way to make
//! a path that leaves the root.
//!
//! `file delete -force` and `file copy` walk a tree with a list of
//! folders on the heap, with no recursion. Each entry pays steps by the
//! rule of `cmds.chargeWork`, and the walk stops at `tree_depth_limit`
//! levels. `file copy` compares the device and inode of each folder of
//! the target path with the source, so a copy into the source fails.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

/// The code of EEXIST. Tcl 9.1 words it "file exists", Tcl 8.6 "file
/// already exists" (Tcl_ErrnoMsg in generic/tclPosixStr.c).
fn eexistCode(it: *Interp) []const u8 {
    return if (it.tcl9()) "POSIX EEXIST {file exists}" else "POSIX EEXIST {file already exists}";
}

/// An EEXIST error: `pre` (a format) and the text of EEXIST.
fn failExists(it: *Interp, comptime pre: []const u8, args: anytype) Error {
    if (it.tcl9()) return it.failCode("POSIX EEXIST {file exists}", pre ++ "file exists", args);
    return it.failCode("POSIX EEXIST {file already exists}", pre ++ "file already exists", args);
}
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const fsroot = @import("fsroot.zig");
const sys = @import("sys.zig");
const features = @import("features.zig");
const cmds = @import("cmds.zig");
const vfs = @import("vfs.zig");
const fileattr = @import("fileattr.zig");
const builtin = @import("builtin");

/// The separators of a path: "\" is one too on Windows, as in Tcl (#1439).
const seps: []const u8 = if (builtin.os.tag == .windows) "/\\" else "/";

/// The length of the drive of a path of Windows, such as `C:` of `C:\a`:
/// The name of a device of Windows that is the whole path `p`, with no
/// `:` at its end (`com1` of `com1:`), or null: CON, PRN, AUX, NUL, and
/// COM1 to COM9 and LPT1 to LPT9, in any case.
fn deviceName(p: []const u8) ?[]const u8 {
    const n = if (p.len > 0 and p[p.len - 1] == ':') p[0 .. p.len - 1] else p;
    for ([_][]const u8{ "con", "prn", "aux", "nul" }) |d| {
        if (std.ascii.eqlIgnoreCase(n, d)) return n;
    }
    if (n.len == 4 and n[3] >= '1' and n[3] <= '9' and
        (std.ascii.eqlIgnoreCase(n[0..3], "com") or std.ascii.eqlIgnoreCase(n[0..3], "lpt"))) return n;
    return null;
}

/// 0 on other systems and for a path with no drive.
fn driveLen(p: []const u8) usize {
    if (builtin.os.tag != .windows) return 0;
    if (p.len >= 2 and std.ascii.isAlphabetic(p[0]) and p[1] == ':') return 2;
    return 0;
}

/// `file dirname` as Tcl gives it on Windows: "/" for each separator, and
/// the volume `C:/` for a file at the top of a drive.
fn dirnameText(a: std.mem.Allocator, p: []const u8) error{OutOfMemory}![]const u8 {
    if (builtin.os.tag != .windows) return dirname(p);
    const dl = driveLen(p);
    const d = dirname(p[dl..]);
    const rest = if (dl > 0 and std.mem.eql(u8, d, ".")) "" else d;
    // `C:a` is in the folder `C:`, and `C:\a` in the volume `C:/`.
    const abs = p.len > dl and std.mem.indexOfScalar(u8, seps, p[dl]) != null;
    const out = try std.mem.concat(a, u8, &.{ p[0..dl], if (dl > 0 and abs and rest.len == 0) "/" else "", rest });
    std.mem.replaceScalar(u8, out, '\\', '/');
    return out;
}
const Value = value.Value;
const Interp = interp.Interp;
const Cmd = interp.Cmd;
const Error = interp.Error;

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// The length of the network root `//name` at the start of a path of Tcl
/// 9.1, or null. As SplitUnixPath in generic/tclFileName.c: two slashes,
/// then a name that is not empty, make the root, as the share of a
/// network path. Tcl 8.6 and the other systems have no such root.
fn netRoot(it: *const Interp, p: []const u8) ?usize {
    if (builtin.os.tag == .windows or !it.tcl9()) return null;
    if (p.len < 3 or p[0] != '/' or p[1] != '/' or p[2] == '/') return null;
    return std.mem.indexOfScalarPos(u8, p, 2, '/') orelse p.len;
}

fn splitPath(it: *Interp, p: []const u8) Error![]Value {
    const a = it.alloc();
    var out: std.ArrayList(Value) = .empty;
    // A path of `vfs.zig` starts with the volume `//zipfs:/`, as in Tcl 9.
    const zip = vfs.isOurs(p);
    const dl = driveLen(p);
    if (zip) {
        try out.append(a, .{ .str = vfs.root });
    } else if (dl > 0) {
        // A drive of Windows: `C:/` when a separator follows, `C:` for a
        // path relative to the folder of the drive.
        const abs = p.len > dl and std.mem.indexOfScalar(u8, seps, p[dl]) != null;
        try out.append(a, .{ .str = if (abs) try std.mem.concat(a, u8, &.{ p[0..dl], "/" }) else p[0..dl] });
    } else if (netRoot(it, p)) |n| {
        try out.append(a, .{ .str = p[0..n] });
    } else if (p.len > 0 and std.mem.indexOfScalar(u8, seps, p[0]) != null) try out.append(a, .{ .str = "/" });
    var iter = std.mem.tokenizeAny(u8, if (zip) p["//zipfs:".len..] else if (netRoot(it, p)) |n| p[n..] else p[dl..], seps);
    while (iter.next()) |w| {
        // Tcl 8.6 gives a name that starts with `~`, after the first
        // part, as `./~name`: alone, `~name` would be a home folder.
        const tilde = !it.tcl9() and out.items.len > 0 and w[0] == '~';
        // On Windows a name such as `c:d` after the first part is `./c:d`,
        // as in Tcl: alone, `c:d` would be a path on the drive `c:`.
        const drive = out.items.len > 0 and driveLen(w) > 0;
        try out.append(a, .{ .str = if (tilde or drive) try std.mem.concat(a, u8, &.{ "./", w }) else w });
    }
    return out.items;
}

/// A name `./c:d` from `file split` on Windows (see `splitPath`).
fn dotDrive(s: []const u8) bool {
    return std.mem.startsWith(u8, s, "./") and driveLen(s[2..]) > 0;
}

fn joinPath(it: *Interp, parts: []const Value) Error![]const u8 {
    const a = it.alloc();
    var out: std.ArrayList(u8) = .empty;
    for (parts) |v| {
        var s = try it.str(v);
        if (s.len == 0) continue;
        // `./~name` from `file split` needs no `./` after another part.
        const dot_tilde = out.items.len > 0 and !it.tcl9() and std.mem.startsWith(u8, s, "./~");
        if (dot_tilde) s = s[2..];
        // `./c:d` needs no `./` after another part either. Its split
        // starts with the `.`, which is dropped below.
        const dot_drive = out.items.len > 0 and dotDrive(s);
        // A part from the top starts again: `/a`, and in host mode on
        // Windows a drive or a share, such as `C:/a`.
        // In Tcl 8.6 a part `~` or `~user` is a home folder: from the top too.
        if (s[0] == '/' or (s[0] == '~' and !it.tcl9() and !dot_tilde) or fsroot.hostPrefix(it, s) != null) out.clearRetainingCapacity();
        for (try splitPath(it, s), 0..) |w, i| {
            if (dot_drive and i == 0) continue;
            var t = try it.str(w);
            if (out.items.len > 0 and (std.mem.startsWith(u8, t, "./~") or dotDrive(t))) t = t[2..];
            if (eql(t, "/") or eql(t, vfs.root)) {
                try out.appendSlice(a, t);
                continue;
            }
            // After a drive with no separator, such as `c:`, a name is relative
            // to the folder of that drive: `c:d`, as in Tcl.
            const drive_only = out.items.len == 2 and driveLen(out.items) == 2;
            if (out.items.len > 0 and out.items[out.items.len - 1] != '/' and !drive_only) try out.append(a, '/');
            try out.appendSlice(a, t);
        }
    }
    return out.items;
}

/// In Tcl 8.6, a path that is only `~` is the home folder for `file
/// tail` and `file dirname`, and one that is only `~user` is an error:
/// no user lookup exists.
fn loneHome(it: *Interp, p: []const u8) Error![]const u8 {
    if (it.tcl9() or p.len == 0 or p[0] != '~') return p;
    const t = std.mem.trimEnd(u8, p, seps);
    if (std.mem.indexOfAny(u8, t, seps) != null) return p;
    try fsroot.noUser(it, t);
    return fsroot.homeOf(it, t);
}

fn dirname(p: []const u8) []const u8 {
    const t = std.mem.trimEnd(u8, p, seps);
    if (t.len == 0) return if (p.len > 0) "/" else ".";
    const k = std.mem.lastIndexOfAny(u8, t, seps) orelse return ".";
    const d = std.mem.trimEnd(u8, t[0..k], seps);
    return if (d.len == 0) "/" else d;
}

fn tailOf(p: []const u8) []const u8 {
    const t = std.mem.trimEnd(u8, p[driveLen(p)..], seps);
    if (t.len == 0) return "";
    const k = std.mem.lastIndexOfAny(u8, t, seps) orelse return t;
    return t[k + 1 ..];
}

fn extOf(p: []const u8) []const u8 {
    const t = tailOf(p);
    // A tail that starts with its only dot, such as `.hidden`, is all
    // extension, as in tclsh.
    const k = std.mem.lastIndexOfScalar(u8, t, '.') orelse return "";
    return t[k..];
}

const macattr = @import("macattr.zig");

/// The attributes of macOS of the file `p`, or null.
fn macAttrs(it: *Interp, p: []const u8) Error!?macattr.Attrs {
    const rel = (try fsroot.normal(it, p)) orelse return null;
    const fd = switch (try fsroot.openRel(it, rel, .{}, 0)) {
        .fd => |x| x,
        .err => return null,
    };
    defer sys.close(fd);
    return switch (macattr.read(fd)) {
        .ok => |x| x,
        .err => null,
    };
}

fn statInfo(it: *Interp, p: []const u8) Error!?fsroot.Info {
    return statInfoOf(it, p, true);
}

/// `statInfo` with no symbolic link followed when `follow` is false.
fn statInfoOf(it: *Interp, p: []const u8, follow: bool) Error!?fsroot.Info {
    if (try vfs.gate(it, p, .file, "could not read")) |h| return vfs.stat(it, h);
    // In Tcl 8.6 `~user` is the home of a user, and ztcl knows no user:
    // no file, also when the folder holds a file of that name.
    fsroot.noUser(it, p) catch |e| {
        if (e != error.TclError) return e;
        return null;
    };
    const rel = (try fsroot.normal(it, p)) orelse return null;
    return switch (try if (follow) fsroot.stat(it, rel) else fsroot.lstat(it, rel)) {
        .ok => |x| x,
        .err => null,
    };
}

fn needInfo(it: *Interp, p: []const u8, verb: []const u8) Error!fsroot.Info {
    return needInfoOf(it, p, verb, true);
}

/// `needInfo` with no symbolic link followed when `follow` is false, for
/// `file type` and `file lstat`, as in tclsh.
fn needInfoOf(it: *Interp, p: []const u8, verb: []const u8, follow: bool) Error!fsroot.Info {
    if (try vfs.gate(it, p, .file, "could not read")) |h| {
        return vfs.stat(it, h) orelse it.failCode("POSIX ENOENT {no such file or directory}", "could not {s} \"{s}\": no such file or directory", .{ verb, p });
    }
    const rel = try fsroot.need(it, p);
    return switch (try if (follow) fsroot.stat(it, rel) else fsroot.lstat(it, rel)) {
        .ok => |x| x,
        .err => |e| fsroot.posixError(it, e, try std.fmt.allocPrint(it.alloc(), "could not {s} \"{s}\": ", .{ verb, p })),
    };
}

fn typeName(mode: u32) []const u8 {
    return switch (mode & 0o170000) {
        0o100000 => "file",
        0o040000 => "directory",
        0o120000 => "link",
        0o020000 => "characterSpecial",
        0o060000 => "blockSpecial",
        0o010000 => "fifo",
        0o140000 => "socket",
        else => "unknown",
    };
}

/// The most folder levels below the path that `file delete -force` and
/// `file copy` walk. A deeper tree gives an error. The tests lower it.
pub var tree_depth_limit: usize = 2048;

/// One folder of a tree walk: its path, its names, and the next name.
const Level = struct {
    rel: []const u8,
    to: []const u8 = "",
    names: []const []const u8,
    next: usize = 0,
    /// The mode of the source folder of a copy.
    mode: u32 = 0,
};

fn tooDeep(it: *Interp, verb: []const u8, shown: []const u8) Error {
    return it.failCode("ZTCL TREE DEPTH", "error {s} \"{s}\": the tree is deeper than {d} levels", .{ verb, shown, tree_depth_limit });
}

/// Uses the steps of one entry of a tree walk: the units of one entry
/// and one unit for each byte of its path. Each entry is also a check
/// of the memory limit.
fn chargeEntry(it: *Interp, meter: *cmds.Meter, path_len: usize) Error!void {
    try meter.add(it, cmds.entry_units + path_len);
    try it.checkMem();
}

fn removeOne(it: *Interp, rel: []const u8, dir: bool, shown: []const u8) Error!void {
    return removeName(it, rel, dir, false, shown);
}

/// Removes the name `rel`: a folder with `dir`, a link itself with
/// `link` (on Windows in host mode also a junction), else a file.
fn removeName(it: *Interp, rel: []const u8, dir: bool, link: bool, shown: []const u8) Error!void {
    const p = switch (try fsroot.parentOf(it, rel)) {
        .ok => |x| x,
        .err => |e| return fsroot.posixError(it, e, try std.fmt.allocPrint(it.alloc(), "error deleting \"{s}\": ", .{shown})),
    };
    defer sys.close(p.fd);
    const err = if (link and it.fs.host) fsroot.removeLinkAt(p) else fsroot.removeAt(p, dir);
    if (err) |e| return fsroot.posixError(it, e, try std.fmt.allocPrint(it.alloc(), "error deleting \"{s}\": ", .{shown}));
}

/// `file owned`: the file belongs to the effective user of the process,
/// as in Tcl. Windows and the targets with no users own each file.
fn ownedByUs(st: fsroot.Info) bool {
    const tag = @import("builtin").os.tag;
    if (comptime tag == .linux) return st.uid == std.os.linux.geteuid();
    if (comptime tag.isDarwin()) return st.uid == sys.os.geteuid();
    return true;
}

fn listOrFail(it: *Interp, rel: []const u8, what: []const u8) Error![]const []const u8 {
    return switch (try fsroot.listDir(it, rel)) {
        .ok => |x| x,
        .err => |e| fsroot.posixError(it, e, what),
    };
}

/// Deletes a file or a tree. The walk keeps its folders in a list on the
/// heap, so a deep tree uses no native stack, and the memory limit
/// counts the list.
fn deleteTree(it: *Interp, rel: []const u8, force: bool, shown: []const u8) Error!void {
    const a = it.alloc();
    const what = try std.fmt.allocPrint(a, "error deleting \"{s}\": ", .{shown});
    // The walk reads each name with `lstat`: a symbolic link to a folder
    // is a name to remove, and the walk does not go into its target.
    const st = switch (try fsroot.lstat(it, rel)) {
        .ok => |x| x,
        .err => |e| {
            if (e == .NOENT) return;
            return fsroot.posixError(it, e, what);
        },
    };
    if (rel.len == 0) return it.failCode("POSIX EACCES {permission denied}", "error deleting \"{s}\": permission denied", .{shown});
    if (!fsroot.isDir(st.mode)) return removeName(it, rel, false, fsroot.isLink(st.mode), shown);
    var meter: cmds.Meter = .{};
    try chargeEntry(it, &meter, rel.len);
    // An empty folder goes with `rmdir` alone, as in Tcl: it needs no
    // read of the folder, so a folder with no permissions goes too.
    {
        const p = switch (try fsroot.parentOf(it, rel)) {
            .ok => |x| x,
            .err => |e| return fsroot.posixError(it, e, what),
        };
        defer sys.close(p.fd);
        const e = fsroot.removeAt(p, true) orelse return;
        if (e != .NOTEMPTY and e != .EXIST) return fsroot.posixError(it, e, what);
    }
    if (!force) return it.failCode(eexistCode(it), "error deleting \"{s}\": directory not empty", .{shown});
    var trail: fsroot.Trail = .{ .root = rel };
    trail.begin(it);
    defer trail.end(it);
    try fileattr.openForDelete(it, rel, st.mode);
    const names = try listOrFail(it, rel, what);
    if (names.len > 0 and !force) {
        return it.failCode(eexistCode(it), "error deleting \"{s}\": directory not empty", .{shown});
    }
    var stack: std.ArrayList(Level) = .empty;
    try stack.append(a, .{ .rel = rel, .names = names });
    while (stack.items.len > 0) {
        const top = &stack.items[stack.items.len - 1];
        if (top.next == top.names.len) {
            try removeOne(it, top.rel, true, shown);
            stack.items.len -= 1;
            continue;
        }
        const child = try std.fmt.allocPrint(a, "{s}/{s}", .{ top.rel, top.names[top.next] });
        top.next += 1;
        try chargeEntry(it, &meter, child.len);
        const cst = switch (try fsroot.lstat(it, child)) {
            .ok => |x| x,
            .err => |e| {
                if (e == .NOENT) continue;
                return fsroot.posixError(it, e, what);
            },
        };
        if (!fsroot.isDir(cst.mode)) {
            try removeName(it, child, false, fsroot.isLink(cst.mode), shown);
            continue;
        }
        if (stack.items.len >= tree_depth_limit) return tooDeep(it, "deleting", shown);
        // A folder of the tree that gives no list: the error names it, as in Tcl.
        const sub_what = try std.fmt.allocPrint(a, "error deleting \"{s}{s}\": ", .{ shown, child[rel.len..] });
        try stack.append(a, .{ .rel = child, .names = try listOrFail(it, child, sub_what) });
    }
}

/// Makes the folder `rel` and each folder above it that is not there.
///
/// Under a root folder each question about a path walks from the root again,
/// so the loop over all parts costs the square of the depth. Most calls make
/// one folder in one that is there: a look at the parent, where the loop then
/// begins, saves it (#2649).
fn mkdirAll(it: *Interp, rel: []const u8, shown: []const u8) Error!void {
    var at: usize = 0;
    if (std.mem.lastIndexOfScalar(u8, rel, '/')) |slash| {
        if (slash > 0) switch (try fsroot.stat(it, rel[0..slash])) {
            .ok => |st| if (fsroot.isDir(st.mode)) {
                at = slash + 1;
            },
            .err => {},
        };
    }
    var trail: fsroot.Trail = .{ .root = "" };
    trail.begin(it);
    defer trail.end(it);
    while (at <= rel.len) {
        const stop = std.mem.indexOfScalarPos(u8, rel, at, '/') orelse rel.len;
        const part = rel[0..stop];
        at = stop + 1;
        if (part.len == 0) continue;
        switch (try fsroot.stat(it, part)) {
            .ok => |st| {
                if (!fsroot.isDir(st.mode)) return failExists(it, "can't create directory \"{s}\": ", .{shown});
                continue;
            },
            // A folder above a folder of the list of `--read-only` and
            // `--write` gives EACCES, as each path outside the list. The
            // last name still needs its parent.
            .err => |e| if (e == .ACCES and stop < rel.len) continue,
        }
        const p = switch (try fsroot.parentOf(it, part)) {
            .ok => |x| x,
            .err => |e| return fsroot.posixError(it, e, try std.fmt.allocPrint(it.alloc(), "can't create directory \"{s}\": ", .{shown})),
        };
        defer sys.close(p.fd);
        if (fsroot.mkdirAt(p)) |e| {
            if (e != .EXIST) return fsroot.posixError(it, e, try std.fmt.allocPrint(it.alloc(), "can't create directory \"{s}\": ", .{shown}));
        }
    }
}

/// Copies the file or the folder of a mount of `vfs.zig` to the path
/// `to` of the jail or the host. The depth of a zip archive is the
/// depth of the recursion.
fn copyMounted(it: *Interp, h: vfs.Hit, to: []const u8, shown: []const u8) Error!void {
    const a = it.alloc();
    if (vfs.kind(it, h) == .dir) {
        try mkdirAll(it, to, shown);
        for (try vfs.list(it, h)) |name| {
            const sub = (try vfs.find(it, try std.fmt.allocPrint(a, "{s}/{s}", .{ std.mem.trimEnd(u8, h.full, "/"), name }))).?;
            try copyMounted(it, sub, try std.fmt.allocPrint(a, "{s}/{s}", .{ to, name }), shown);
        }
        return;
    }
    const data = try vfs.read(it, h, "error copying", shown);
    const what = try std.fmt.allocPrint(a, "error copying \"{s}\": ", .{shown});
    const dst = switch (try fsroot.openRel(it, to, .{ .access = .write, .create = true, .truncate = true }, 0o666)) {
        .fd => |x| x,
        .err => |e| return fsroot.posixError(it, e, what),
    };
    defer sys.close(dst);
    var at: usize = 0;
    while (at < data.len) {
        switch (sys.writeFile(dst, data[at..])) {
            .n => |w| at += w,
            .err => |e| return fsroot.posixError(it, e, what),
        }
    }
}

fn copyFile(it: *Interp, from: []const u8, to: []const u8, shown: []const u8) Error!void {
    const what = try std.fmt.allocPrint(it.alloc(), "error copying \"{s}\": ", .{shown});
    const src = switch (try fsroot.openRel(it, from, .{}, 0)) {
        .fd => |x| x,
        .err => |e| return fsroot.posixError(it, e, what),
    };
    defer sys.close(src);
    const dst = switch (try fsroot.openRel(it, to, .{ .access = .write, .create = true, .truncate = true }, 0o666)) {
        .fd => |x| x,
        .err => |e| return fsroot.posixError(it, e, what),
    };
    defer sys.close(dst);
    var buf: [65536]u8 = undefined;
    while (true) {
        const n = switch (sys.readFile(src, &buf)) {
            .n => |x| x,
            .err => |e| return fsroot.posixError(it, e, what),
        };
        if (n == 0) {
            // The type, the creator, the resource fork, and -hidden go
            // with the copy on macOS, as in tclsh (macOSXFCmd.test 3.1).
            if (comptime @import("macattr.zig").on) @import("macattr.zig").copy(src, dst);
            return;
        }
        var at: usize = 0;
        while (at < n) {
            switch (sys.writeFile(dst, buf[at..n])) {
                .n => |w| at += w,
                .err => |e| return fsroot.posixError(it, e, what),
            }
        }
    }
}

fn mkdirOne(it: *Interp, rel: []const u8, shown: []const u8) Error!void {
    const p = switch (try fsroot.parentOf(it, rel)) {
        .ok => |x| x,
        .err => |e| return fsroot.posixError(it, e, try std.fmt.allocPrint(it.alloc(), "can't create directory \"{s}\": ", .{shown})),
    };
    defer sys.close(p.fd);
    const e = fsroot.mkdirAt(p) orelse return;
    if (e == .EXIST) {
        switch (try fsroot.stat(it, rel)) {
            .ok => |st| if (fsroot.isDir(st.mode)) return,
            .err => {},
        }
    }
    return fsroot.posixError(it, e, try std.fmt.allocPrint(it.alloc(), "can't create directory \"{s}\": ", .{shown}));
}

/// True when the folder `to` would be the folder `src` or a folder below
/// it. The check compares the device and inode of `src` with each
/// folder of the path `to`, so a second name of the same folder also
/// counts.
fn insideSource(it: *Interp, src: fsroot.Info, to: []const u8) Error!bool {
    var k: usize = 0;
    while (k <= to.len) : (k += 1) {
        if (k < to.len and to[k] != '/') continue;
        try cmds.chargeEntries(it, 1);
        switch (try fsroot.stat(it, to[0..k])) {
            .ok => |st| if (st.same(src)) return true,
            .err => return false,
        }
    }
    return false;
}

/// Copies a file or a tree. The walk keeps its folders in a list on the
/// heap, as `deleteTree` does.
fn copyTree(it: *Interp, from: []const u8, to: []const u8, shown: []const u8, target: []const u8) Error!void {
    const a = it.alloc();
    const what = try std.fmt.allocPrint(a, "error copying \"{s}\": ", .{shown});
    // In host mode a link is copied as a link, as in tclsh: a symbolic
    // link, and on Windows a junction. On Windows tclsh copies the file
    // that a symbolic link to a file names, and so does this.
    if (it.fs.host) {
        if (try isLinkName(it, from)) {
            const file_link = comptime @import("builtin").os.tag == .windows;
            const follow = file_link and switch (try fsroot.stat(it, from)) {
                .ok => |x| fsroot.isFile(x.mode),
                .err => false,
            };
            if (!follow) return copyLinkOne(it, from, to, shown);
        }
    }
    const st = switch (try fsroot.stat(it, from)) {
        .ok => |x| x,
        .err => |e| return fsroot.posixError(it, e, what),
    };
    if (!fsroot.isDir(st.mode)) {
        // A named pipe gets a new named pipe, as in tclsh
        // (unixFCmd.test 2.4).
        if (fsroot.isFifo(st.mode)) {
            const p = switch (try fsroot.parentOf(it, to)) {
                .ok => |x| x,
                .err => |e| return fsroot.posixError(it, e, what),
            };
            defer sys.close(p.fd);
            if (fsroot.mkfifoAt(p, st.mode)) |e| return fsroot.posixError(it, e, what);
            return;
        }
        if (!fsroot.isFile(st.mode)) return it.failCode("POSIX EACCES {permission denied}", "error copying \"{s}\": permission denied", .{shown});
        try copyFile(it, from, to, shown);
        return fileattr.copyMode(it, to, st.mode);
    }
    // A copy into the source or below it does not end.
    if (try insideSource(it, st, to)) return it.failCode("POSIX EINVAL {invalid argument}", "error copying \"{s}\" to \"{s}\": trying to copy a directory into itself", .{ shown, target });
    try mkdirAll(it, to, shown);
    var trails: [2]fsroot.Trail = .{ .{ .root = from }, .{ .root = to } };
    for (&trails) |*t| t.begin(it);
    defer for (0..2) |i| trails[1 - i].end(it);
    var meter: cmds.Meter = .{};
    try chargeEntry(it, &meter, from.len + to.len);
    var stack: std.ArrayList(Level) = .empty;
    try stack.append(a, .{ .rel = from, .to = to, .names = try listOrFail(it, from, what), .mode = st.mode });
    while (stack.items.len > 0) {
        const top = &stack.items[stack.items.len - 1];
        if (top.next == top.names.len) {
            // The folder gets the bits of its source when its files are
            // in, so a folder with no write bit takes its copy first.
            try fileattr.copyMode(it, top.to, top.mode);
            stack.items.len -= 1;
            continue;
        }
        const name = top.names[top.next];
        top.next += 1;
        const cfrom = try std.fmt.allocPrint(a, "{s}/{s}", .{ top.rel, name });
        const cto = try std.fmt.allocPrint(a, "{s}/{s}", .{ top.to, name });
        try chargeEntry(it, &meter, cfrom.len + cto.len);
        // A link in the tree is a link in the copy, as in tclsh, and the
        // walk does not go into its target.
        if (it.fs.host and try isLinkName(it, cfrom)) {
            try copyLinkOne(it, cfrom, cto, shown);
            continue;
        }
        const cst = switch (try fsroot.stat(it, cfrom)) {
            .ok => |x| x,
            .err => |e| return fsroot.posixError(it, e, what),
        };
        if (fsroot.isDir(cst.mode)) {
            if (stack.items.len >= tree_depth_limit) return tooDeep(it, "copying", shown);
            try mkdirOne(it, cto, shown);
            try stack.append(a, .{ .rel = cfrom, .to = cto, .names = try listOrFail(it, cfrom, what), .mode = cst.mode });
            continue;
        }
        if (!fsroot.isFile(cst.mode)) return it.failCode("POSIX EACCES {permission denied}", "error copying \"{s}\": permission denied", .{shown});
        try copyFile(it, cfrom, cto, shown);
        try fileattr.copyMode(it, cto, cst.mode);
    }
}

/// True when `rel` is a link: a symbolic link, and on Windows in host
/// mode also a junction.
fn isLinkName(it: *Interp, rel: []const u8) Error!bool {
    return switch (try fsroot.lstat(it, rel)) {
        .ok => |x| fsroot.isLink(x.mode),
        .err => false,
    };
}

/// Copies the link `from` as a link to the same target at `to`. A file or
/// a link at `to` goes away first, and a folder there is an error.
fn copyLinkOne(it: *Interp, from: []const u8, to: []const u8, shown: []const u8) Error!void {
    const what = try std.fmt.allocPrint(it.alloc(), "error copying \"{s}\": ", .{shown});
    switch (try fsroot.lstat(it, to)) {
        .ok => |x| {
            if (fsroot.isDir(x.mode)) return failExists(it, "error copying \"{s}\": ", .{shown});
            try removeName(it, to, false, fsroot.isLink(x.mode), shown);
        },
        .err => {},
    }
    const p = switch (try fsroot.parentOf(it, from)) {
        .ok => |x| x,
        .err => |e| return fsroot.posixError(it, e, what),
    };
    defer sys.close(p.fd);
    const q = switch (try fsroot.parentOf(it, to)) {
        .ok => |x| x,
        .err => |e| return fsroot.posixError(it, e, what),
    };
    defer sys.close(q.fd);
    if (try fsroot.copyLinkAt(it, p, q)) |e| return fsroot.posixError(it, e, what);
}

fn renameOrCopy(it: *Interp, args: []const Value, is_rename: bool) Error!Value {
    var rest = args;
    var force = false;
    while (rest.len > 0) {
        const o = try it.str(rest[0]);
        if (eql(o, "-force")) {
            force = true;
            rest = rest[1..];
        } else if (eql(o, "--")) {
            rest = rest[1..];
            break;
        } else if (o.len > 0 and o[0] == '-') {
            return it.fail("bad option \"{s}\": must be -force or --", .{o});
        } else break;
    }
    const verb = if (is_rename) "renaming" else "copying";
    if (rest.len < 2) return it.fail("wrong # args: should be \"file {s} ?-option value ...? source ?source ...? target\"", .{if (is_rename) "rename" else "copy"});
    const a = it.alloc();
    const target = try it.str(rest[rest.len - 1]);
    const trel = try fsroot.need(it, target);
    const tinfo: ?fsroot.Info = switch (try fsroot.stat(it, trel)) {
        .ok => |x| x,
        .err => null,
    };
    const into_dir = tinfo != null and fsroot.isDir(tinfo.?.mode);
    if (rest.len > 2 and !into_dir) return it.failCode("POSIX ENOTDIR {not a directory}", "error {s}: target \"{s}\" is not a directory", .{ verb, target });
    for (rest[0 .. rest.len - 1]) |v| {
        const src = try it.str(v);
        // A source on a mount of `vfs.zig` (only for a copy: `onMount`
        // gives the error of a rename).
        const hit = try vfs.find(it, src);
        const srel = if (hit) |h| h.full else try fsroot.need(it, src);
        if (hit) |h| {
            if (vfs.kind(it, h) == .none) return it.failCode("POSIX ENOENT {no such file or directory}", "error {s} \"{s}\": no such file or directory", .{ verb, src });
        } else switch (try fsroot.lstat(it, srel)) {
            // A link is a source also when its target is missing, as in tclsh.
            .ok => {},
            .err => |e| return fsroot.posixError(it, e, try std.fmt.allocPrint(a, "error {s} \"{s}\": ", .{ verb, src })),
        }
        var drel = trel;
        if (into_dir and tailOf(srel).len > 0) drel = if (trel.len == 0) tailOf(srel) else try std.fmt.allocPrint(a, "{s}/{s}", .{ trel, tailOf(srel) });
        // A link at the destination is there also when its target is
        // missing, and it counts as a file, as in tclsh.
        const dinfo: ?fsroot.Info = switch (try fsroot.lstat(it, drel)) {
            .ok => |x| x,
            .err => null,
        };
        const exists = dinfo != null;
        // The name of the destination, as in tclsh: the target, or the
        // path in the target folder.
        const shown = if (!into_dir or tailOf(src).len == 0) target else if (std.mem.endsWith(u8, target, "/")) try std.fmt.allocPrint(a, "{s}{s}", .{ target, tailOf(src) }) else try std.fmt.allocPrint(a, "{s}/{s}", .{ target, tailOf(src) });
        if (exists and !force) {
            return failExists(it, "error {s} \"{s}\" to \"{s}\": ", .{ verb, src, shown });
        }
        // The root moves nowhere, as tclsh words the rename of `/`.
        if (is_rename and hit == null and srel.len == 0) return it.failCode("POSIX EINVAL {invalid argument}", "error renaming \"{s}\" to \"{s}\": trying to rename a volume or move a directory into itself", .{ src, shown });
        // A folder over a file, or a file over a folder, as tclsh words it.
        if (dinfo) |d| if (hit == null) {
            const sdir = switch (try fsroot.lstat(it, srel)) {
                .ok => |x| fsroot.isDir(x.mode),
                .err => false,
            };
            if (sdir and !fsroot.isDir(d.mode)) return it.fail("can't overwrite file \"{s}\" with directory \"{s}\"", .{ shown, src });
            if (!sdir and fsroot.isDir(d.mode)) return it.fail("can't overwrite directory \"{s}\" with file \"{s}\"", .{ shown, src });
            // A copy puts no folder over a folder, also with -force and
            // an empty folder, as tclsh: only a rename does.
            if (sdir and !is_rename) return failExists(it, "error {s} \"{s}\" to \"{s}\": ", .{ verb, src, shown });
        };
        // The empty target names no file.
        if (target.len == 0) return it.failCode("POSIX ENOENT {no such file or directory}", "error {s} \"{s}\" to \"\": no such file or directory", .{ verb, src });
        if (hit) |h| {
            try copyMounted(it, h, drel, src);
            continue;
        }
        if (!is_rename) {
            // The folder of the copy must exist, as in tclsh: a copy makes
            // no folder above its target.
            if (std.mem.lastIndexOfScalar(u8, drel, '/')) |k| {
                const up_ok = switch (try fsroot.stat(it, drel[0..k])) {
                    .ok => |x| fsroot.isDir(x.mode),
                    .err => false,
                };
                if (!up_ok) return it.failCode("POSIX ENOENT {no such file or directory}", "error copying \"{s}\" to \"{s}\": no such file or directory", .{ src, shown });
            }
            // With -force the copy takes the place of a link, and the
            // target of the link stays as it is.
            if (dinfo) |d| if (fsroot.isLink(d.mode)) try removeName(it, drel, false, true, src);
            try copyTree(it, srel, drel, src, target);
            continue;
        }
        const p = switch (try fsroot.parentOf(it, srel)) {
            .ok => |x| x,
            .err => |e| return fsroot.posixError(it, e, try std.fmt.allocPrint(a, "error renaming \"{s}\": ", .{src})),
        };
        defer sys.close(p.fd);
        const q = switch (try fsroot.parentOf(it, drel)) {
            .ok => |x| x,
            .err => |e| return fsroot.posixError(it, e, try std.fmt.allocPrint(a, "error renaming \"{s}\" to \"{s}\": ", .{ src, shown })),
        };
        defer sys.close(q.fd);
        if (fsroot.renameAt(p, q)) |e| {
            // A folder into itself, as tclsh words it.
            if (e == .INVAL) return it.failCode("POSIX EINVAL {invalid argument}", "error renaming \"{s}\" to \"{s}\": trying to rename a volume or move a directory into itself", .{ src, shown });
            return fsroot.posixError(it, e, try std.fmt.allocPrint(a, "error renaming \"{s}\" to \"{s}\": ", .{ src, shown }));
        }
    }
    return Value.empty;
}

/// The data of a file as a dict, in the order of the keys of Tcl 9.1:
/// `file stat NAME` and `chan configure CHAN -stat`.
pub fn statList(it: *Interp, st: fsroot.Info) Error!Value {
    const a = it.alloc();
    var out: std.ArrayList(Value) = .empty;
    const put = struct {
        fn f(x: std.mem.Allocator, o: *std.ArrayList(Value), k: []const u8, v: Value) !void {
            try o.append(x, .{ .str = k });
            try o.append(x, v);
        }
    }.f;
    try put(a, &out, "dev", .{ .int = 0 });
    try put(a, &out, "ino", .{ .int = @intCast(st.ino) });
    try put(a, &out, "nlink", .{ .int = st.nlink });
    try put(a, &out, "uid", .{ .int = st.uid });
    try put(a, &out, "gid", .{ .int = st.gid });
    try put(a, &out, "size", .{ .int = @intCast(st.size) });
    try put(a, &out, "atime", .{ .int = st.atime });
    try put(a, &out, "mtime", .{ .int = st.mtime });
    try put(a, &out, "ctime", .{ .int = st.ctime });
    // Tcl on Windows gives no blksize and no blocks.
    if (comptime @import("builtin").os.tag != .windows) {
        if (st.blocks) |b| {
            try put(a, &out, "blksize", .{ .int = @intCast(b[0]) });
            try put(a, &out, "blocks", .{ .int = @intCast(b[1]) });
        }
    }
    try put(a, &out, "mode", .{ .int = st.mode });
    try put(a, &out, "type", .{ .str = typeName(st.mode) });
    return value.wrapList(a, out.items);
}

const file_subs = [_][]const u8{ "atime", "attributes", "channels", "copy", "delete", "dirname", "executable", "exists", "extension", "isdirectory", "isfile", "join", "link", "lstat", "mkdir", "mtime", "nativename", "normalize", "owned", "pathtype", "readable", "readlink", "rename", "rootname", "separator", "size", "split", "stat", "system", "tail", "tempfile", "type", "volumes", "writable" };
/// The subcommands of Tcl 9.1: those of 8.6 and `home`, `tempdir`, and
/// `tildeexpand`.
const file_subs9 = [_][]const u8{ "atime", "attributes", "channels", "copy", "delete", "dirname", "executable", "exists", "extension", "home", "isdirectory", "isfile", "join", "link", "lstat", "mkdir", "mtime", "nativename", "normalize", "owned", "pathtype", "readable", "readlink", "rename", "rootname", "separator", "size", "split", "stat", "system", "tail", "tempdir", "tempfile", "tildeexpand", "type", "volumes", "writable" };

// ---- home, tildeexpand, and tempdir of Tcl 9.1 ----

/// The home folder of `user`, or of the current user for an empty name,
/// as `file home` of Tcl 9 gives it. In host mode the current user has
/// `$env(HOME)` and another user has the folder of `/etc/passwd`, or of
/// the user list of macOS. In the root folder the home folder of the
/// current user is `/`.
fn homeOf(it: *Interp, user: []const u8) Error![]const u8 {
    if (user.len == 0) {
        if (!it.fs.host) {
            // In a root folder, $env(HOME) when the script has it: a
            // host path of the root becomes its path in the root, as for
            // ~ (cmdAH-2.3). Else the root.
            const home = it.getVarOpt("::env(HOME)") catch null;
            if (home) |h| {
                const p = try fsroot.jailHome(it, "~", try it.str(h));
                if (p.len > 0 and p[0] == '/') return p;
                // With the path rules of Windows a drive path in the root
                // is absolute too (filename-14.17). A path of another
                // drive leaves the root: it gives the root, as before.
                if (fsroot.winSyntax(it) and p.len >= 2 and p[1] == ':') {
                    if (try fsroot.normal(it, p)) |n| return fsroot.shown(it, n);
                }
            }
            return fsroot.shown(it, "");
        }
        // Tcl 9 on Windows sets HOME from USERPROFILE when it is not set.
        for ([_][]const u8{ "::env(HOME)", if (on_win) "::env(USERPROFILE)" else "::env(HOME)" }) |name| {
            const home = it.getVarOpt(name) catch null;
            if (home) |h| return it.str(h);
        }
        // The `ztcl` program sets no `env`: the line of the user ID in
        // `/etc/passwd` gives the folder on Linux.
        if (@import("builtin").os.tag == .linux) {
            var id: [16]u8 = undefined;
            const uid = std.fmt.bufPrint(&id, "{d}", .{std.os.linux.getuid()}) catch unreachable;
            if (try passwdHome(it, uid, 2)) |h| return h;
        }
        return it.failCode("TCL VALUE PATH HOMELESS", "couldn't find HOME environment variable to expand path", .{});
    }
    if (it.fs.host and !on_win) {
        if (try passwdHome(it, user, 0)) |h| return h;
        if (try fileattr.macHome(it, user)) |h| return h;
    }
    return it.failCode("TCL VALUE PATH NOUSER", "user \"{s}\" doesn't exist", .{user});
}

const on_win = @import("builtin").os.tag == .windows;

/// The home folder in `/etc/passwd`: the sixth field of the first line
/// whose field `at` is `key`, the name (field 0) or the user ID (field
/// 2). Null when no line has it.
fn passwdHome(it: *Interp, key: []const u8, at: usize) Error!?[]const u8 {
    const rel = (try fsroot.normal(it, "/etc/passwd")) orelse return null;
    const fd = switch (try fsroot.openRel(it, rel, .{}, 0)) {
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
        var parts = std.mem.splitScalar(u8, line, ':');
        var k: usize = 0;
        while (parts.next()) |f| : (k += 1) {
            if (k < fields.len) fields[k] = f;
        }
        if (k < 6 or !eql(fields[at], key)) continue;
        return try it.alloc().dupe(u8, fields[5]);
    }
    return null;
}

/// `file tildeexpand`: a leading `~` or `~user` becomes the home folder,
/// and the rest of the path joins it. Another path stays as it is.
fn tildeExpand(it: *Interp, path: []const u8) Error![]const u8 {
    if (path.len == 0 or path[0] != '~') return path;
    // On Windows `\` ends the name of the user too: `~\foo` and
    // `~user\bar`, as in Tcl (fCmd-32.15 and 32.16).
    const slash = std.mem.indexOfAny(u8, path, seps) orelse path.len;
    const home = try homeOf(it, path[1..slash]);
    const rest = std.mem.trimStart(u8, path[slash..], seps);
    if (rest.len == 0) return home;
    if (std.mem.endsWith(u8, home, "/")) return std.fmt.allocPrint(it.alloc(), "{s}{s}", .{ home, rest });
    return std.fmt.allocPrint(it.alloc(), "{s}/{s}", .{ home, rest });
}

/// `file tempdir ?template?`: makes a new folder with mode 0700 and gives
/// its path. The name is the base of the template (`tcl` by default) and
/// `_` with 6 random letters and digits, as in Tcl 9. The folder of the
/// template, or else `$env(TMPDIR)` or `/tmp` in host mode and `/tmp` in
/// the root folder, holds it. The root folder gets `/tmp` when it is not
/// there.
/// The folder of a temporary file or folder, and the start of its name,
/// from a template of `file tempdir` or `file tempfile`: the folder of the
/// template, else $env(TMPDIR) in host mode, else `/tmp`, made if needed.
const TempPlace = struct { dir: []const u8, base: []const u8 };

fn tempPlace(it: *Interp, template: []const u8) Error!TempPlace {
    var dir: []const u8 = "";
    var base: []const u8 = "tcl";
    if (template.len > 0) {
        if (std.mem.indexOfScalar(u8, template, '/') == null) {
            base = template;
        } else if (template[template.len - 1] == '/') {
            dir = template;
        } else {
            dir = dirname(template);
            base = tailOf(template);
        }
        if (base.len == 0) base = "tcl";
    }
    if (dir.len == 0) {
        dir = "/tmp";
        if (it.fs.host) {
            const names: []const []const u8 = if (on_win) &.{ "::env(TEMP)", "::env(TMP)" } else &.{"::env(TMPDIR)"};
            for (names) |name| {
                if (it.getVarOpt(name) catch null) |t| {
                    const v = try it.str(t);
                    if (v.len > 0) {
                        dir = v;
                        break;
                    }
                }
            }
        } else {
            const rel = try fsroot.need(it, dir);
            try mkdirAll(it, rel, dir);
        }
    }
    return .{ .dir = dir, .base = base };
}

/// A random name in `dir`: `dir/base_XXXXXX` and then `ext`.
fn tempName(it: *Interp, dir: []const u8, base: []const u8, ext: []const u8) Error![]const u8 {
    const chars = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789";
    var raw: [6]u8 = undefined;
    randomBytes(it, &raw);
    var suffix: [6]u8 = undefined;
    for (raw, &suffix) |r, *c| c.* = chars[r % chars.len];
    const sep: []const u8 = if (std.mem.endsWith(u8, dir, "/")) "" else "/";
    return std.fmt.allocPrint(it.alloc(), "{s}{s}{s}_{s}{s}", .{ dir, sep, base, &suffix, ext });
}

fn tempDir(it: *Interp, template: []const u8) Error![]const u8 {
    const place = try tempPlace(it, template);
    const dir = place.dir;
    const base = place.base;
    var tries: u32 = 0;
    while (tries < 100) : (tries += 1) {
        const name = try tempName(it, dir, base, "");
        const rel = try fsroot.need(it, name);
        const p = switch (try fsroot.parentOf(it, rel)) {
            .ok => |x| x,
            .err => |e| return fsroot.posixError(it, e, "can't create temporary directory: "),
        };
        defer sys.close(p.fd);
        const e = fsroot.mkdirAtMode(p, 0o700) orelse return fsroot.shown(it, rel);
        if (e != .EXIST) return fsroot.posixError(it, e, "can't create temporary directory: ");
    }
    return failExists(it, "can't create temporary directory: ", .{});
}

/// Bytes of the random source of the system where one is at hand, and
/// of a counter of the interpreter on other targets. A name of
/// `file tempdir` needs no secret: `mkdirat` fails for a name that
/// exists, and the next name runs.
fn randomBytes(it: *Interp, out: []u8) void {
    switch (@import("builtin").os.tag) {
        .linux, .macos, .windows => @import("isoproto.zig").entropy(out),
        else => {
            var x: u64 = 0x9e3779b97f4a7c15 *% (@as(u64, it.temp_next) + 1);
            it.temp_next +%= 1;
            for (out) |*b| {
                x ^= x << 13;
                x ^= x >> 7;
                x ^= x << 17;
                b.* = @truncate(x);
            }
        },
    }
}

pub fn cmdFile(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("file subcommand ?arg ...?");
    const a = it.alloc();
    const word = try it.str(argv[1]);
    // `sync` is an extension of ztcl (`ztcl::file sync`). Only the whole
    // word matches, and the list of the error message does not have it,
    // so no abbreviation and no message of Tcl changes.
    if (comptime features.on("filesync")) {
        if (eql(word, "sync")) return @import("filesync.zig").syncArgs(it, "file", argv[2..]);
    }
    var sub: ?[]const u8 = null;
    var hits: usize = 0;
    const subs: []const []const u8 = if (it.tcl9()) &file_subs9 else &file_subs;
    for (subs) |n| {
        if (eql(n, word)) {
            sub = n;
            hits = 1;
            break;
        }
        if (word.len > 0 and std.mem.startsWith(u8, n, word)) {
            sub = n;
            hits += 1;
        }
    }
    if (hits != 1) {
        var m: std.ArrayList(u8) = .empty;
        try m.print(a, "unknown or ambiguous subcommand \"{s}\": must be ", .{word});
        for (subs, 0..) |n, k| {
            if (k > 0) try m.appendSlice(a, ", ");
            if (k == subs.len - 1) try m.appendSlice(a, "or ");
            try m.appendSlice(a, n);
        }
        it.result = .{ .str = m.items };
        var code: std.ArrayList(u8) = .empty;
        try code.appendSlice(a, "TCL LOOKUP SUBCOMMAND ");
        try value.appendElement(a, &code, word, false);
        it.err.code = .{ .str = code.items };
        return error.TclError;
    }
    const s = sub.?;
    // A safe child of the rule of Tcl runs these subcommands only as the
    // hidden commands `tcl:file:NAME` (`child.zig`, `giveCaps`).
    if (comptime features.on("interp")) {
        if (it.file_guard and @import("childsafe.zig").fileHidden(it, s)) return it.fail("not allowed to invoke subcommand {s} of file", .{s});
    }
    const args = argv[2..];
    const one = struct {
        fn f(x: *Interp, n: []const u8, ar: []const Value) Error![]const u8 {
            if (ar.len != 1) return x.failCode("TCL WRONGARGS", "wrong # args: should be \"file {s} {s}\"", .{ n, if (eql(n, "tildeexpand")) "path" else "name" });
            return x.str(ar[0]);
        }
    }.f;
    if (eql(s, "home")) {
        if (args.len > 1) return it.wrongArgs("file home ?user?");
        return .{ .str = try homeOf(it, if (args.len == 1) try it.str(args[0]) else "") };
    }
    if (eql(s, "tildeexpand")) return .{ .str = try tildeExpand(it, try one(it, s, args)) };
    if (eql(s, "tempdir")) {
        if (args.len > 1) return it.wrongArgs("file tempdir ?template?");
        return .{ .str = try tempDir(it, if (args.len == 1) try it.str(args[0]) else "") };
    }
    if (eql(s, "join")) {
        if (args.len < 1) return it.wrongArgs("file join name ?name ...?");
        return .{ .str = try joinPath(it, args) };
    }
    if (eql(s, "split")) return value.wrapList(a, try splitPath(it, try one(it, s, args)));
    if (eql(s, "dirname")) {
        const p = try one(it, s, args);
        // The volume //zipfs:/ is its own parent, and the parent of each
        // name right below it (ZipFSFilesystem of tclZipfs.c).
        if (std.mem.startsWith(u8, p, "//zipfs:/") and std.mem.indexOfScalar(u8, std.mem.trimEnd(u8, p["//zipfs:/".len..], "/"), '/') == null) return .{ .str = "//zipfs:/" };
        return .{ .str = try dirnameText(a, try loneHome(it, p)) };
    }
    if (eql(s, "tail")) {
        const p = try loneHome(it, try one(it, s, args));
        const t = tailOf(p);
        // As `file split` of Tcl 8.6: `./~name` after another part.
        if (!it.tcl9() and t.len > 0 and t[0] == '~' and t.ptr != p.ptr) return .{ .str = try std.mem.concat(a, u8, &.{ "./", t }) };
        return .{ .str = t };
    }
    if (eql(s, "extension")) return .{ .str = extOf(try one(it, s, args)) };
    if (eql(s, "rootname")) {
        const p = try one(it, s, args);
        return .{ .str = p[0 .. p.len - extOf(p).len] };
    }
    if (eql(s, "nativename")) {
        const p = try one(it, s, args);
        try fsroot.noUser(it, p);
        // In host mode on Windows the native separator is `\`, as in
        // tclsh, and in a root with the path rules of Windows. In another
        // root the names are the names of a script.
        if (!fsroot.winSyntax(it)) {
            // One separator for a run of them, and none at the end, as in tclsh.
            var buf: std.ArrayList(u8) = .empty;
            var prev = false;
            for (p) |ch| {
                if (ch == '/') {
                    if (prev) continue;
                    prev = true;
                } else prev = false;
                try buf.append(a, ch);
            }
            var native: []const u8 = buf.items;
            if (native.len > 1 and native[native.len - 1] == '/') native = native[0 .. native.len - 1];
            return .{ .str = native };
        }
        const native = try a.dupe(u8, p);
        std.mem.replaceScalar(u8, native, '/', '\\');
        return .{ .str = native };
    }
    if (eql(s, "pathtype")) {
        const p = try one(it, s, args);
        // A device of Windows (`com1`, `nul:`) is absolute, as in tclsh.
        if (fsroot.winSyntax(it) and deviceName(p) != null) return .{ .str = "absolute" };
        // In host mode on Windows, as in tclsh: a drive or a share is
        // absolute, and `/a` is on the volume of the current folder.
        if (fsroot.hostPrefix(it, p)) |pre| {
            // `c:a` counts from the current folder of the drive.
            if (pre.len == 2 and (p.len == 2 or std.mem.indexOfScalar(u8, seps, p[2]) == null)) return .{ .str = "volumerelative" };
            return .{ .str = "absolute" };
        }
        // Tcl 8.6 expands a leading `~` to a home folder, so the path is
        // absolute. Tcl 9 has no expansion of `~`.
        if (!it.tcl9() and p.len > 0 and p[0] == '~') return .{ .str = "absolute" };
        if (fsroot.winSyntax(it) and p.len > 0 and p[0] == '/') return .{ .str = "volumerelative" };
        return .{ .str = if (p.len > 0 and p[0] == '/') "absolute" else "relative" };
    }
    // In host mode on Windows: the separator, the drives, and the file
    // system of the host, as in tclsh. In the root folder: `/`, one volume,
    // and the file system `root`.
    if (eql(s, "separator") and args.len > 1) return it.wrongArgs("file separator ?name?");
    if (eql(s, "volumes") and args.len > 0) return it.wrongArgs("file volumes");
    if (eql(s, "system") and args.len > 1) return it.wrongArgs("file system name");
    // The empty path is in no file system, as in Tcl.
    if ((eql(s, "separator") or eql(s, "system")) and args.len == 1 and (try it.str(args[0])).len == 0) return it.failCode("TCL LOOKUP FILESYSTEM {}", "unrecognised path", .{});
    // A path of zipfs has the separator of zipfs, `/`, on each system.
    if (eql(s, "separator") and args.len == 1 and std.mem.startsWith(u8, try it.str(args[0]), "//zipfs:/")) return .{ .str = "/" };
    if (eql(s, "separator")) return .{ .str = if (fsroot.winSyntax(it)) "\\" else "/" };
    if (eql(s, "volumes")) {
        const native = (try fsroot.hostVolumes(it)) orelse "/";
        // Tcl 9.1 lists the root of zipfs first.
        if (it.tcl9() and it.commands.get("zipfs") != null) return .{ .str = try std.mem.concat(it.alloc(), u8, &.{ "//zipfs:/ ", native }) };
        return .{ .str = native };
    }
    if (eql(s, "system")) {
        if (args.len == 1 and vfs.isOursHere(it, try it.str(args[0]))) return value.newList(a, &.{ .{ .str = "zipfs" }, .{ .str = "zip" } });
        const name = if (args.len > 0) (try fsroot.hostFsName(it, try it.str(args[0]))) else null;
        if (name) |n| return value.newList(a, &.{ .{ .str = "native" }, .{ .str = n } });
        // On POSIX a path of the host has one name, `native`, as in
        // tclsh. In a root it has the name of the root.
        if (it.fs.host) return .{ .str = "native" };
        return value.newList(a, &.{ .{ .str = "native" }, .{ .str = "root" } });
    }
    if (eql(s, "channels")) {
        if (args.len > 1) return it.wrongArgs("file channels ?pattern?");
        return @import("chan.zig").channelNames(it, if (args.len == 1) try it.str(args[0]) else null);
    }
    if (try onMount(it, s, args)) |v| return v;
    if (eql(s, "normalize")) {
        const raw = try one(it, s, args);
        // The network root `//name` stays as it is: the path below it is
        // normalized as a path from the top, and one more slash goes before it.
        if (netRoot(it, raw) != null) {
            const top = raw[1..];
            const rel = try fsroot.needClamp(it, top);
            return .{ .str = try std.mem.concat(a, u8, &.{ "/", try fsroot.physical(it, top, try fsroot.shown(it, try fsroot.diskCase(it, rel))) }) };
        }
        if (fsroot.winSyntax(it)) {
            // A device of Windows is its name in capitals, as in tclsh, and
            // a device path stays as it is.
            if (deviceName(raw)) |dev| return .{ .str = try std.ascii.allocUpperString(a, dev) };
            if (raw.len > 4 and std.mem.startsWith(u8, raw, "//./")) return .{ .str = raw };
            // A drive other than the drive of the root has no folder in the
            // root: its path is text from the top of the drive, as tclsh
            // gives for a drive with no current folder (winFCmd-16.15).
            if (!it.fs.host and raw.len >= 2 and std.ascii.isAlphabetic(raw[0]) and raw[1] == ':' and
                (it.fs.drive == 0 or std.ascii.toUpper(raw[0]) != it.fs.drive))
            {
                var parts: std.ArrayList([]const u8) = .empty;
                var iter = std.mem.tokenizeAny(u8, raw[2..], seps);
                while (iter.next()) |w| {
                    if (eql(w, ".")) continue;
                    if (eql(w, "..")) {
                        if (parts.items.len > 0) parts.items.len -= 1;
                        continue;
                    }
                    try parts.append(a, w);
                }
                const top = [_]u8{ std.ascii.toUpper(raw[0]), ':', '/' };
                return .{ .str = try std.mem.concat(a, u8, &.{ &top, try std.mem.join(a, "/", parts.items) }) };
            }
            // `//?/c:/a` keeps its prefix and its drive, as in tclsh.
            if (raw.len >= 6 and std.mem.indexOfScalar(u8, seps, raw[0]) != null and std.mem.indexOfScalar(u8, seps, raw[1]) != null and
                raw[2] == '?' and std.mem.indexOfScalar(u8, seps, raw[3]) != null and raw[5] == ':' and !it.fs.host)
            {
                const rel = try fsroot.needClamp(it, raw);
                return .{ .str = try std.mem.concat(a, u8, &.{ "//?/", raw[4..6], "/", try fsroot.diskCase(it, rel) }) };
            }
        }
        const rel = try fsroot.needClamp(it, raw);
        if (fsroot.isNone(rel)) return .{ .str = "" };
        // In host mode `physical` builds the path again from `raw`: on
        // macOS the case of the disk comes after it.
        if (it.fs.host and comptime builtin.os.tag.isDarwin()) return .{ .str = try fsroot.diskCase(it, try fsroot.physical(it, raw, rel)) };
        return .{ .str = try fsroot.physical(it, raw, try fsroot.shown(it, try fsroot.diskCase(it, rel))) };
    }
    if (eql(s, "link")) return fileattr.link(it, args);
    if (eql(s, "readlink")) return fileattr.readLink(it, try one(it, s, args));
    if (eql(s, "attributes")) {
        if (args.len >= 1) if (try vfs.find(it, try it.str(args[0]))) |h| return vfs.attributes(it, h, args[1..]);
        return fileattr.attributes(it, args);
    }
    if (eql(s, "exists") or eql(s, "isfile") or eql(s, "isdirectory") or eql(s, "readable") or eql(s, "writable") or eql(s, "executable") or eql(s, "owned")) {
        const path = try one(it, s, args);
        const st = (try statInfo(it, path)) orelse return .{ .int = 0 };
        // A zipfs path is never executable (ZipEntryAccess of tclZipfs.c).
        if (eql(s, "executable") and (try vfs.find(it, path)) != null) return .{ .int = 0 };
        // An entry of zipfs is writable in Tcl 9, a directory is not.
        if (eql(s, "writable") and it.tcl != .v8_6) if (try vfs.find(it, path)) |h| return .{ .int = @intFromBool(vfs.kind(it, h) == .file) };
        // The process owns each path of zipfs, its root too (zipfs.test
        // zipfs-file-owned-*).
        if (eql(s, "owned") and vfs.isOursHere(it, path)) return .{ .int = 1 };
        // The root of a sandbox stands for the root of a file system,
        // which the user of the script does not own.
        if (eql(s, "owned") and !it.fs.host and ((try fsroot.normal(it, path)) orelse @as([]const u8, "x")).len == 0) return .{ .int = 0 };
        const b = if (eql(s, "isfile")) fsroot.isFile(st.mode) else if (eql(s, "isdirectory")) fsroot.isDir(st.mode) else if (eql(s, "readable")) st.mode & 0o444 != 0 else if (eql(s, "writable")) st.mode & 0o222 != 0 else if (eql(s, "executable")) st.mode & 0o111 != 0 else if (eql(s, "owned")) ownedByUs(st) else true;
        return .{ .int = @intFromBool(b) };
    }
    if (eql(s, "size")) return .{ .int = @intCast((try needInfo(it, try one(it, s, args), "read")).size) };
    if (eql(s, "type")) return .{ .str = typeName((try needInfoOf(it, try one(it, s, args), "read", false)).mode) };
    if (eql(s, "mtime") or eql(s, "atime")) {
        if (args.len == 2) return fileattr.setTime(it, s, try it.str(args[0]), args[1]);
        if (args.len != 1) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"file {s} name ?time?\"", .{s});
        const st = try needInfo(it, try one(it, s, args), "read");
        return .{ .int = if (eql(s, "mtime")) st.mtime else st.atime };
    }
    if (eql(s, "stat") or eql(s, "lstat")) {
        // Tcl 9 gives the dictionary of the fields for a call with no
        // variable.
        const follow = eql(s, "stat");
        if (it.tcl9() and args.len == 1) return statList(it, try needInfoOf(it, try it.str(args[0]), "read", follow));
        if (args.len != 2) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"file {s} name {s}\"", .{ s, if (it.tcl9()) "?varName?" else "varName" });
        const st = try needInfoOf(it, try it.str(args[0]), "read", follow);
        const name = try it.str(args[1]);
        const l = try it.list(try statList(it, st));
        var k: usize = 0;
        while (k < l.len) : (k += 2) try it.setVar(try std.fmt.allocPrint(a, "{s}({s})", .{ name, try it.str(l[k]) }), l[k + 1]);
        return Value.empty;
    }
    if (eql(s, "mkdir")) {
        for (args) |v| {
            const p = try it.str(v);
            // An empty path names no folder, as in Tcl.
            if (p.len == 0) return it.failCode("POSIX ENOENT {no such file or directory}", "can't create directory \"\": no such file or directory", .{});
            try mkdirAll(it, try fsroot.need(it, p), p);
        }
        return Value.empty;
    }
    if (eql(s, "delete")) {
        var rest = args;
        var force = false;
        while (rest.len > 0) {
            const o = try it.str(rest[0]);
            if (eql(o, "-force")) {
                force = true;
                rest = rest[1..];
            } else if (eql(o, "--")) {
                rest = rest[1..];
                break;
            } else if (o.len > 0 and o[0] == '-') {
                return it.fail("bad option \"{s}\": must be -force or --", .{o});
            } else break;
        }
        for (rest) |v| {
            const p = try it.str(v);
            try deleteTree(it, try fsroot.need(it, p), force, p);
        }
        return Value.empty;
    }
    if (eql(s, "rename")) return renameOrCopy(it, args, true);
    if (eql(s, "copy")) return renameOrCopy(it, args, false);
    if (eql(s, "tempfile")) {
        if (args.len > 2) return it.wrongArgs("file tempfile ?nameVar? ?template?");
        // As TclpOpenTemporaryFile of Tcl 8.6 (unix/tclUnixFCmd.c): the
        // folder of the template or the temp folder, and the name
        // `base_XXXXXX` with the extension of the template.
        const template = if (args.len == 2) try it.str(args[1]) else "";
        const place = try tempPlace(it, template);
        const ext = if (template.len > 0) extOf(template) else "";
        const base = if (ext.len > 0 and std.mem.endsWith(u8, place.base, ext)) place.base[0 .. place.base.len - ext.len] else place.base;
        // With no room for the channel, no empty file stays.
        if (comptime @hasField(@TypeOf(it.chans), "limit")) try @import("chanlimit.zig").room(it, 1, "couldn't create temporary file", .{});
        var n: u32 = 0;
        while (n < 1000) : (n += 1) {
            const name = try tempName(it, place.dir, if (base.len == 0) "tcl" else base, ext);
            const rel = try fsroot.need(it, name);
            switch (try fsroot.openRel(it, rel, .{ .access = .read_write, .create = true, .exclusive = true }, 0o600)) {
                .fd => |fd| {
                    sys.close(fd);
                    const argv2 = [_]Value{ .{ .str = "open" }, .{ .str = name }, .{ .str = "r+" } };
                    const ch = try it.callWords(&argv2);
                    if (args.len >= 1) try it.setVar(try it.str(args[0]), .{ .str = name });
                    return ch;
                },
                .err => |e| if (e != .EXIST) return fsroot.posixError(it, e, "couldn't create temporary file: "),
            }
        }
        return it.fail("couldn't create temporary file", .{});
    }
    return it.fail("file {s} is not available", .{s});
}

/// The errors of Tcl 9 for a write to a path of zipfs, which ZipFS of
/// tclZipfs.c gives as ENOTSUP, or null for the other cases.
fn onMount9(it: *Interp, s: []const u8, args: []const Value) Error!?Value {
    const no = "POSIX ENOTSUP {operation not supported}";
    var words = args;
    var force = false;
    while (words.len > 0) {
        const w = try it.str(words[0]);
        if (eql(w, "-force")) force = true else if (!eql(w, "--")) break;
        words = words[1..];
        if (eql(w, "--")) break;
    }
    if (eql(s, "mkdir")) {
        for (words) |v| {
            const p = try it.str(v);
            const h = (try vfs.find(it, p)) orelse continue;
            if (vfs.kind(it, h) == .dir) continue;
            return it.failCode(no, "can't create directory \"{s}\": operation not supported", .{p});
        }
        return if (words.len > 0 and (try vfs.find(it, try it.str(words[words.len - 1]))) != null) Value.empty else null;
    }
    if (eql(s, "delete")) {
        var ours = false;
        for (words) |v| {
            const p = try it.str(v);
            const h = (try vfs.find(it, p)) orelse continue;
            ours = true;
            switch (vfs.kind(it, h)) {
                .none => {},
                .dir => return it.failCode(no, "error deleting unknown file: operation not supported", .{}),
                else => return it.failCode(no, "error deleting \"{s}\": operation not supported", .{p}),
            }
        }
        return if (ours) Value.empty else null;
    }
    if (eql(s, "copy") and words.len >= 2) {
        const dst = try it.str(words[words.len - 1]);
        const h = (try vfs.find(it, dst)) orelse return null;
        for (words[0 .. words.len - 1]) |v| {
            const src = try it.str(v);
            var target = dst;
            var th = h;
            if (vfs.kind(it, h) == .dir) {
                target = try std.mem.concat(it.alloc(), u8, &.{ dst, "/", std.fs.path.basename(src) });
                th = (try vfs.find(it, target)).?;
            }
            const st = try statInfo(it, src);
            if (st != null and fsroot.isDir(st.?.mode)) return it.failCode(no, "can't create directory \"{s}\": operation not supported", .{target});
            if (vfs.kind(it, th) != .none) {
                if (!force) return it.failCode("POSIX EEXIST {file exists}", "error copying \"{s}\" to \"{s}\": file exists", .{ src, target });
                return null;
            }
            return it.failCode(no, "error copying \"{s}\" to \"{s}\": operation not supported", .{ src, target });
        }
    }
    if (eql(s, "link") and words.len >= 1) {
        const p = try it.str(words[0]);
        if ((try vfs.find(it, p)) == null) return null;
        if (words.len == 1) return it.failCode(no, "could not read link \"{s}\": operation not supported", .{p});
        return it.failCode(no, "could not create new link \"{s}\" pointing to \"{s}\": operation not supported", .{ p, try it.str(words[words.len - 1]) });
    }
    if ((eql(s, "atime") or eql(s, "mtime")) and args.len == 2) {
        const p = try it.str(args[0]);
        const h = (try vfs.find(it, p)) orelse return null;
        // A missing file of a mount: the error of Tcl, also on Windows,
        // whose host gives no ENOENT for a path of the mount.
        if (vfs.kind(it, h) == .none) return it.failCode("POSIX ENOENT {no such file or directory}", "could not read \"{s}\": no such file or directory", .{p});
        return it.failCode(no, "could not set {s} time for file \"{s}\": operation not supported", .{ if (s[0] == 'a') "access" else "modification", p });
    }
    return null;
}

/// The subcommands of `file` on a path of `vfs.zig`. Gives null for
/// the paths of the jail or the host. The mounts are read-only.
fn onMount(it: *Interp, s: []const u8, args: []const Value) Error!?Value {
    if (it.tcl != .v8_6) if (try onMount9(it, s, args)) |v| return v;
    const writes = [_][]const u8{ "mkdir", "delete", "rename", "copy", "tempfile", "link" };
    for (writes) |w| if (eql(s, w)) {
        // A copy reads its sources, so only its target must be off the
        // mounts: `renameOrCopy` copies a file of a mount to the disk
        // (ztcl#1235).
        const checked = if (eql(s, "copy") and args.len > 0) args[args.len - 1 ..] else args;
        for (checked) |v| {
            const p = try it.str(v);
            if (vfs.isOursHere(it, p)) return vfs.readOnly(it, try std.fmt.allocPrint(it.alloc(), "can't {s}", .{s}), p);
        }
        if (it.capabilities & @backingInt(interp.Capability.file) == 0) return it.failCode("POSIX EACCES {permission denied}", "can't {s}: permission denied", .{s});
        return null;
    };
    if (eql(s, "normalize") and args.len == 1) {
        const h = (try vfs.gate(it, try it.str(args[0]), .file, "could not normalize")) orelse return null;
        return .{ .str = h.full };
    }
    if (eql(s, "readlink") and args.len == 1) {
        const p = try it.str(args[0]);
        if (try vfs.gate(it, p, .file, "could not read link")) |_| return it.failCode("POSIX EINVAL {invalid argument}", "could not read link \"{s}\": invalid argument", .{p});
    }
    return null;
}

fn cmdPwd(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 1) return it.wrongArgs("pwd");
    if (it.vfs.cwd) |c| return .{ .str = c };
    fsroot.syncCwd(it);
    return .{ .str = try fsroot.shown(it, it.fs.cwd) };
}

fn cmdCd(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len > 2) return it.wrongArgs("cd ?dirName?");
    // With no folder, the home folder of `file home`, as in Tcl.
    const p = if (argv.len == 2) try it.str(argv[1]) else try homeOf(it, "");
    if (try vfs.find(it, p)) |h| {
        // tclZipfs.c: a folder of the table is a current folder.
        if (vfs.kind(it, h) != .dir) return fsroot.posixError(it, if (vfs.kind(it, h) == .none) .NOENT else .NOTDIR, try std.fmt.allocPrint(it.alloc(), "couldn't change working directory to \"{s}\": ", .{p}));
        it.vfs.cwd = try it.alloc().dupe(u8, std.mem.trimEnd(u8, h.full, "/"));
        if (it.vfs.cwd.?.len < vfs.root.len) it.vfs.cwd = vfs.root;
        return Value.empty;
    }
    try fsroot.noUser(it, p);
    const rel = (try fsroot.normal(it, p)) orelse return it.failCode("POSIX EACCES {permission denied}", "couldn't change working directory to \"{s}\": permission denied", .{p});
    const st = switch (try fsroot.stat(it, rel)) {
        .ok => |x| x,
        .err => |e| return fsroot.posixError(it, e, try std.fmt.allocPrint(it.alloc(), "couldn't change working directory to \"{s}\": ", .{p})),
    };
    if (!fsroot.isDir(st.mode)) return fsroot.posixError(it, .NOTDIR, try std.fmt.allocPrint(it.alloc(), "couldn't change working directory to \"{s}\": ", .{p}));
    if (it.fs.host and it.fs.process) try fsroot.chdirProcess(it, rel);
    if (it.fs.start == null) it.fs.start = it.fs.cwd;
    it.fs.cwd = rel;
    it.vfs.cwd = null;
    return Value.empty;
}

/// The error of an unbalanced brace in a glob pattern, as in Tcl.
fn braceError(it: *Interp, open: bool) Error {
    return it.failCode("TCL OPERATION GLOB BALANCE", "unmatched {s}-brace in file name", .{if (open) "open" else "close"});
}

/// Expands `{a,b}` in a glob pattern. A backslash quotes the next
/// character, so `\{`, `\}`, and `\,` stay as they are.
fn braces(it: *Interp, pat: []const u8, out: *std.ArrayList([]const u8)) Error!void {
    const a = it.alloc();
    // The first brace that is not quoted.
    var open: ?usize = null;
    var k: usize = 0;
    while (k < pat.len) : (k += 1) {
        if (pat[k] == '\\') {
            k += 1;
        } else if (pat[k] == '}') {
            return braceError(it, false);
        } else if (pat[k] == '{') {
            open = k;
            break;
        }
    }
    const o = open orelse return out.append(a, pat);
    // Its close, and the commas at its own depth.
    var cuts: std.ArrayList(usize) = .empty;
    try cuts.append(a, o);
    var depth: usize = 0;
    var close: ?usize = null;
    k = o;
    while (k < pat.len) : (k += 1) {
        switch (pat[k]) {
            '\\' => k += 1,
            '{' => depth += 1,
            '}' => {
                depth -= 1;
                if (depth == 0) {
                    close = k;
                    break;
                }
            },
            ',' => if (depth == 1) try cuts.append(a, k),
            else => {},
        }
    }
    const c = close orelse return braceError(it, true);
    try cuts.append(a, c);
    for (cuts.items[0 .. cuts.items.len - 1], cuts.items[1..]) |from, to| {
        try braces(it, try std.mem.concat(a, u8, &.{ pat[0..o], pat[from + 1 .. to], pat[c + 1 ..] }), out);
    }
}

/// True when a word of a pattern has a wildcard that is not quoted.
fn hasMeta(s: []const u8) bool {
    var k: usize = 0;
    while (k < s.len) : (k += 1) {
        switch (s[k]) {
            '\\' => k += 1,
            '*', '?', '[' => return true,
            else => {},
        }
    }
    return false;
}

/// A word of a pattern with no wildcard, with its backslashes taken out.
fn unquote(a: std.mem.Allocator, s: []const u8) ![]const u8 {
    if (std.mem.indexOfScalar(u8, s, '\\') == null) return s;
    var out: std.ArrayList(u8) = .empty;
    var k: usize = 0;
    while (k < s.len) : (k += 1) {
        if (s[k] == '\\' and k + 1 < s.len) k += 1;
        try out.append(a, s[k]);
    }
    return out.items;
}

/// A literal text as a glob pattern: each special character quoted.
fn quoteGlob(a: std.mem.Allocator, s: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (s) |ch| {
        if (std.mem.indexOfScalar(u8, "*?[]{}\\", ch) != null) try out.append(a, '\\');
        try out.append(a, ch);
    }
    return out.items;
}

/// The filter of `glob -types`.
const GlobTypes = struct {
    /// The file types that match, by the letters of Tcl: b c d f l p s.
    kinds: []const u8 = "",
    read: bool = false,
    write: bool = false,
    exec: bool = false,
    readonly: bool = false,
    hidden: bool = false,
    /// A type or creator of the Mac. On macOS a file matches when its
    /// FinderInfo has them (macattr.zig); on another host no file has one.
    mac: bool = false,
    mac_type: ?[]const u8 = null,
    mac_creator: ?[]const u8 = null,

    fn parse(it: *Interp, v: Value) Error!GlobTypes {
        const a = it.alloc();
        var t: GlobTypes = .{};
        var kinds: std.ArrayList(u8) = .empty;
        for (try it.list(v)) |item| {
            const w = try it.str(item);
            const sub = try it.list(item);
            if (w.len == 1 and std.mem.indexOfScalar(u8, "bcdflps", w[0]) != null) {
                try kinds.append(a, w[0]);
            } else if (eql(w, "r")) {
                t.read = true;
            } else if (eql(w, "w")) {
                t.write = true;
            } else if (eql(w, "x")) {
                t.exec = true;
            } else if (eql(w, "readonly")) {
                t.readonly = true;
            } else if (eql(w, "hidden")) {
                t.hidden = true;
            } else if (w.len == 4 or (sub.len == 3 and eql(try it.str(sub[0]), "macintosh") and (eql(try it.str(sub[1]), "type") or eql(try it.str(sub[1]), "creator")))) {
                if (comptime macattr.on) {
                    // As tclsh on macOS: a bare word of 4 characters is a
                    // type, and one type and one creator can go together.
                    const creator = w.len != 4 and eql(try it.str(sub[1]), "creator");
                    const text = if (w.len == 4) w else try it.str(sub[2]);
                    var buf: [4]u8 = undefined;
                    const code = macattr.code(text, &buf) orelse return it.failCode("MAC_TYPE", "expected Macintosh OS type but got \"{s}\": ", .{text});
                    const slot = if (creator) &t.mac_creator else &t.mac_type;
                    if (slot.* != null) return it.failCode("TCL ARGUMENT BAD", "only one MacOS type or creator argument to \"-types\" allowed", .{});
                    slot.* = try a.dupe(u8, code);
                } else if (t.mac) return it.failCode("TCL ARGUMENT BAD", "only one MacOS type or creator argument to \"-types\" allowed", .{});
                t.mac = true;
            } else return it.failCode("TCL ARGUMENT BAD", "bad argument to \"-types\": {s}", .{w});
        }
        t.kinds = kinds.items;
        return t;
    }

    fn any(t: GlobTypes) bool {
        return t.kinds.len > 0 or t.read or t.write or t.exec or t.readonly or t.hidden or t.mac;
    }

    /// True for a file of a listed type and with each listed permission.
    /// `mode` is the mode of the file that a link names, or null for a
    /// link that names no file. As `NativeMatchType` of `tclUnixFile.c`:
    /// the type `l` matches a symbolic link itself, and each other type
    /// matches the file that the link names.
    /// `win_hidden` is the hidden flag of the file on Windows, and null
    /// elsewhere, where a name with a dot first is hidden.
    fn ok(t: GlobTypes, mode_of: ?u32, link: bool, name: []const u8, mac: ?macattr.Attrs, win_hidden: ?bool) bool {
        if (t.mac) {
            // A folder has no type and no creator.
            const at = mac orelse return false;
            if (mode_of == null or fsroot.isDir(mode_of.?)) return false;
            if (t.mac_type) |x| if (!eql(x, at.typeOf())) return false;
            if (t.mac_creator) |x| if (!eql(x, at.creatorOf())) return false;
        }
        const flagged = if (mac) |at| at.hidden() else false;
        if (win_hidden) |h| {
            if (t.hidden and !h) return false;
        } else if (t.hidden and (name.len == 0 or name[0] != '.') and !flagged) return false;
        const perms = t.read or t.write or t.exec or t.readonly;
        if (perms and mode_of == null) return false;
        const mode = mode_of orelse 0;
        if (t.read and mode & 0o444 == 0) return false;
        if (t.write and mode & 0o222 == 0) return false;
        if (t.exec and mode & 0o111 == 0) return false;
        if (t.readonly and mode & 0o222 != 0) return false;
        if (t.kinds.len == 0) return mode_of != null or link;
        if (link and std.mem.indexOfScalar(u8, t.kinds, 'l') != null) return true;
        if (mode_of == null) return false;
        const kind: u8 = switch (mode & 0o170000) {
            0o060000 => 'b',
            0o020000 => 'c',
            0o040000 => 'd',
            0o100000 => 'f',
            0o120000 => 'l',
            0o010000 => 'p',
            0o140000 => 's',
            else => 0,
        };
        return std.mem.indexOfScalar(u8, t.kinds, kind) != null;
    }
};

fn startsWithDot(pattern: []const u8) bool {
    return std.mem.startsWith(u8, pattern, ".") or std.mem.startsWith(u8, pattern, "\\.");
}

fn globWalk(it: *Interp, base: []const u8, shown: []const u8, parts: []const []const u8, hidden: bool, out: *std.ArrayList([]const u8)) Error!void {
    const a = it.alloc();
    if (it.compute_limit == 0) try it.limitOut();
    it.compute_limit -= 1;
    const join = struct {
        fn f(x: std.mem.Allocator, l: []const u8, r: []const u8) ![]const u8 {
            if (r.len == 0) return x.dupe(u8, l);
            if (l.len == 0) return x.dupe(u8, r);
            // On Windows `c:` and a name is `c:name`, from the current
            // folder of the drive. Elsewhere `a:` is a name of a folder.
            // On Windows a folder that ends in `\` gets no `/` more:
            // `glob -dir {C:\} WINDOWS` gives `C:\WINDOWS`, as in Tcl
            // (filename-16.18.2, Tcl bug e860418c2d).
            const win = builtin.os.tag == .windows;
            if (l[l.len - 1] == '/' or (win and l[l.len - 1] == '\\') or (win and l.len == 2 and l[1] == ':' and std.ascii.isAlphabetic(l[0]))) return std.mem.concat(x, u8, &.{ l, r });
            return std.mem.concat(x, u8, &.{ l, "/", r });
        }
    }.f;
    if (parts.len == 0) {
        try out.append(a, shown);
        return;
    }
    const p = parts[0];
    if (!hasMeta(p)) {
        // A run of names with no wildcard is one path, which the walk
        // checks at its end: with a root of only some folders, a folder
        // above them, as `/tmp` of `/tmp/a/*`, has no stat (ztcl#2485).
        var lit = try unquote(a, p);
        var k: usize = 1;
        while (k < parts.len and !hasMeta(parts[k])) : (k += 1) lit = try join(a, lit, try unquote(a, parts[k]));
        const rel = try join(a, base, lit);
        // In host mode the joined path is a host path already.
        const norm = (try fsroot.normal(it, if (it.fs.host) rel else try std.fmt.allocPrint(a, "/{s}", .{rel}))) orelse return;
        // The last name of the literal run takes no stat that follows a
        // link: a dangling symbolic link is a match, as in Tcl (io-32).
        switch (try fsroot.lstat(it, norm)) {
            .ok => try globWalk(it, norm, try join(a, shown, lit), parts[k..], hidden, out),
            .err => {},
        }
        return;
    }
    const listed = switch (try fsroot.listDir(it, base)) {
        .ok => |x| x,
        .err => return,
    };
    // `.` and `..` match a pattern that starts with a dot, as in Tcl.
    var names: std.ArrayList([]const u8) = .empty;
    try names.appendSlice(a, &.{ ".", ".." });
    try names.appendSlice(a, listed);
    for (names.items) |n| {
        // On Windows a name with a dot first is no hidden file, as in
        // tclsh: `*` matches `.1`, but not `.` or `..` (filename-11.17.1).
        const dot_hidden = if (fsroot.winSyntax(it)) eql(n, ".") or eql(n, "..") else n[0] == '.';
        // The type `hidden` is about the last name, and not the folders before it.
        if (dot_hidden and !startsWithDot(p) and !(hidden and parts.len == 1)) continue;
        // Names of Windows match with no regard to case, as in tclsh
        // (winFile-2.1), with each path rule: the file system of the host
        // ignores case (filesystem-12.1).
        if (!cmds.globMatch(p, n, fsroot.caseless(it))) continue;
        try globWalk(it, try join(a, base, n), try join(a, shown, n), parts[1..], hidden, out);
    }
}

fn cmdGlob(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    const a = it.alloc();
    var i: usize = 1;
    // In Tcl 9.1 a pattern with no match gives an empty list.
    var nocomplain = it.tcl9();
    var tails = false;
    var join_words = false;
    var dir: ?[]const u8 = null;
    var path: ?[]const u8 = null;
    var types: GlobTypes = .{};
    const options = [_][]const u8{ "-directory", "-join", "-nocomplain", "-path", "-tails", "-types", "--" };
    const listed = "-directory, -join, -nocomplain, -path, -tails, -types, or --";
    while (i < argv.len) : (i += 1) {
        const given = try it.str(argv[i]);
        if (given.len == 0 or given[0] != '-') break;
        // A unique start of a switch names it, as in Tcl: -dir is -directory.
        var o: ?[]const u8 = null;
        var hits: usize = 0;
        for (options) |n| {
            if (eql(n, given)) {
                o = n;
                hits = 1;
                break;
            }
            if (std.mem.startsWith(u8, n, given)) {
                o = n;
                hits += 1;
            }
        }
        if (hits > 1) return it.failCode(try std.fmt.allocPrint(a, "TCL LOOKUP INDEX option {s}", .{given}), "ambiguous option \"{s}\": must be {s}", .{ given, listed });
        const opt = o orelse return it.failCode(try std.fmt.allocPrint(a, "TCL LOOKUP INDEX option {s}", .{given}), "bad option \"{s}\": must be {s}", .{ given, listed });
        if (eql(opt, "--")) {
            i += 1;
            break;
        } else if (eql(opt, "-nocomplain")) {
            nocomplain = true;
        } else if (eql(opt, "-tails")) {
            tails = true;
        } else if (eql(opt, "-join")) {
            join_words = true;
        } else {
            i += 1;
            if (i >= argv.len) return it.failCode("TCL ARGUMENT MISSING", "missing argument to \"{s}\"", .{opt});
            const bad = "TCL OPERATION GLOB BADOPTIONCOMBINATION";
            if (eql(opt, "-directory")) {
                if (dir != null) return it.failCode(bad, "\"-directory\" may only be used once", .{});
                if (path != null) return it.failCode(bad, "\"-directory\" cannot be used with \"-path\"", .{});
                dir = try it.str(argv[i]);
            } else if (eql(opt, "-path")) {
                if (path != null) return it.failCode(bad, "\"-path\" may only be used once", .{});
                // The text of Tcl 8.6, with its slip.
                if (dir != null) return it.failCode(bad, "\"-path\" cannot be used with \"-dictionary\"", .{});
                path = try it.str(argv[i]);
            } else types = try GlobTypes.parse(it, argv[i]);
        }
    }
    if (tails and dir == null and path == null) return it.failCode("TCL OPERATION GLOB BADOPTIONCOMBINATION", "\"-tails\" must be used with either \"-directory\" or \"-path\"", .{});
    // `-path P`: the folder of P, and the rest of P as a literal start
    // of each pattern.
    var lead: []const u8 = "";
    if (path) |p| {
        if (std.mem.lastIndexOfScalar(u8, p, '/')) |k| {
            // The slash after a drive stays: `C:/s` is in `C:/`, and `C:`
            // alone is the current folder of the drive (filename-12.9).
            dir = if (k == 0) "/" else if (k == 2 and driveLen(p) == 2) p[0..3] else p[0..k];
            lead = try quoteGlob(a, p[k + 1 ..]);
        } else lead = try quoteGlob(a, p);
    }
    var words: std.ArrayList([]const u8) = .empty;
    for (argv[i..]) |v| try words.append(a, try it.str(v));
    if (join_words and words.items.len > 0) {
        const one = try std.mem.join(a, "/", words.items);
        words.clearRetainingCapacity();
        try words.append(a, one);
    }
    // An empty -directory names the current folder, as in Tcl (io-33).
    const direff: ?[]const u8 = if (dir) |d| (if (d.len == 0) "." else d) else null;
    var results: std.ArrayList([]const u8) = .empty;
    for (words.items) |word| {
        var pats: std.ArrayList([]const u8) = .empty;
        try braces(it, try std.mem.concat(a, u8, &.{ lead, word }), &pats);
        for (pats.items) |pat_in| {
            // In Tcl 8.6 `~\/` is `~/`: the backslash quotes the slash.
            // `~/` alone is the home folder itself, with no slash, as in tclsh.
            const tilde = dir == null and !it.tcl9();
            const pat0 = if (tilde and eql(pat_in, "~/")) "~" else if (tilde and std.mem.startsWith(u8, pat_in, "~\\/")) try std.mem.concat(a, u8, &.{ "~", pat_in[2..] }) else pat_in;
            // A pattern that ends in a slash matches folders, and each
            // result keeps the slash.
            const slash = pat0.len > 1 and pat0[pat0.len - 1] == '/';
            var pat = if (slash) pat0[0 .. pat0.len - 1] else pat0;
            if (dir == null and !it.tcl9() and pat.len > 0 and pat[0] == '~') {
                // Tcl 8.6 expands ~ to $env(HOME), and has no lookup of
                // `~user`: an error, even with -nocomplain.
                try fsroot.noUser(it, pat);
                // The home folder is a name, not a pattern: its
                // characters such as `*` and `[` match only themselves.
                const end = std.mem.indexOfScalar(u8, pat, '/') orelse pat.len;
                const home = try fsroot.homeOf(it, pat[0..end]);
                if (home.ptr != pat.ptr) pat = try std.mem.concat(a, u8, &.{ try quoteGlob(a, home), pat[end..] });
            }
            const first = results.items.len;
            if (pat.len == 0 and !slash) {
                // An empty pattern is the current folder, or with -directory
                // that folder with a slash, as in Tcl.
                if (dir) |d| {
                    const st = (try statInfo(it, d)) orelse continue;
                    if (!fsroot.isDir(st.mode)) continue;
                    try results.append(a, if (std.mem.endsWith(u8, d, "/")) d else try std.mem.concat(a, u8, &.{ d, "/" }));
                } else try results.append(a, ".");
                continue;
            }
            const whole = if (direff) |d| try std.mem.concat(a, u8, &.{ d, "/", pat }) else pat;
            if (vfs.isOursHere(it, whole)) {
                try vfs.glob(it, whole, &results);
            } else {
                if (it.capabilities & @backingInt(interp.Capability.file) == 0) return it.failCode("POSIX EACCES {permission denied}", "couldn't read directory \"{s}\": permission denied", .{whole});
                var parts: std.ArrayList([]const u8) = .empty;
                // A drive or a share of Windows in host mode starts the walk there.
                // On Windows an escaped backslash `\\` is a separator, as
                // in tclsh: `c:\\*bTest` is `c:/*bTest` (filename-16.6),
                // and `\\` alone is the root (filename-14.24).
                if (fsroot.winSyntax(it) and std.mem.indexOf(u8, pat, "\\\\") != null) {
                    var out: std.ArrayList(u8) = .empty;
                    var j: usize = 0;
                    while (j < pat.len) : (j += 1) {
                        if (pat[j] == '\\' and j + 1 < pat.len) {
                            if (pat[j + 1] == '\\') {
                                try out.append(a, '/');
                            } else try out.appendSlice(a, pat[j .. j + 2]);
                            j += 1;
                        } else try out.append(a, pat[j]);
                    }
                    pat = out.items;
                }
                const drive: ?[]const u8 = if (dir == null) fsroot.hostPrefix(it, pat) else null;
                // `c:` with no slash after it counts from the current
                // folder of the drive, and its results start with `c:`
                // (filename-16.2, 16.5).
                const drive_rel = if (drive) |l| l.len == 2 and (pat.len == 2 or pat[2] != '/') else false;
                var iter = std.mem.tokenizeScalar(u8, if (drive) |l| pat[l.len..] else pat, '/');
                while (iter.next()) |w0| {
                    // `a\/b` is `a/b`: the backslash quotes the slash.
                    const w = if (w0.len > 0 and w0[w0.len - 1] == '\\' and (w0.len < 2 or w0[w0.len - 2] != '\\')) w0[0 .. w0.len - 1] else w0;
                    if (w.len > 0) try parts.append(a, w);
                }
                const absolute = dir == null and !drive_rel and (drive != null or (pat.len > 0 and pat[0] == '/'));
                const top: []const u8 = if (drive) |l| try std.fmt.allocPrint(a, "{s}/", .{l}) else "/";
                const from = if (drive_rel) drive.? else if (absolute) top else (direff orelse ".");
                // With -nocomplain a folder outside the root has no
                // match, as a drive with no disk has none (winFCmd-17.1).
                const base = (try fsroot.normal(it, from)) orelse if (nocomplain) continue else return it.failCode("POSIX EACCES {permission denied}", "couldn't read directory \"{s}\": permission denied", .{from});
                // A pattern from the network root `//name` keeps its two slashes.
                const shown: []const u8 = if (absolute and dir == null and drive == null and netRoot(it, pat) != null) "//" else if (drive_rel) drive.? else if (absolute) top else (dir orelse "");
                // Under the rules of Windows a pattern from `/` is on the
                // drive of the current folder, and each result has the
                // letter of that drive, as in tclsh: `glob /` gives `C:/`
                // (filename-14.23.2), and `glob /*` the normal form of each
                // folder (filesystem-13.0).
                const shown_win: []const u8 = if (absolute and drive == null and !it.fs.host and it.fs.win_paths and it.fs.drive != 0 and eql(shown, "/")) try std.fmt.allocPrint(a, "{c}:/", .{it.fs.drive}) else shown;
                if (parts.items.len == 0 and shown_win.ptr != shown.ptr) {
                    try results.append(a, shown_win);
                    continue;
                }
                try globWalk(it, base, shown_win, parts.items, types.hidden, &results);
            }
            if (slash) {
                // Only folders, for a pattern with a wildcard at its end.
                const last = if (std.mem.lastIndexOfScalar(u8, pat, '/')) |at| pat[at + 1 ..] else pat;
                const last_meta = hasMeta(last);
                // With a slash at its end, only a pattern that starts with a
                // dot gives a hidden folder, also with -types hidden.
                const dot_pat = startsWithDot(last);
                var keep = first;
                for (results.items[first..]) |r| {
                    const tail = tailOf(r);
                    if (!dot_pat and std.mem.startsWith(u8, tail, ".")) continue;
                    if (last_meta) {
                        const st = (try statInfo(it, r)) orelse continue;
                        if (!fsroot.isDir(st.mode)) continue;
                    }
                    results.items[keep] = try std.mem.concat(a, u8, &.{ r, "/" });
                    keep += 1;
                }
                results.shrinkRetainingCapacity(keep);
            }
        }
    }
    var out: std.ArrayList(Value) = .empty;
    for (results.items) |r| {
        if (types.any()) {
            const st = try statInfo(it, r);
            const link = if (try statInfoOf(it, r, false)) |l| l.mode & 0o170000 == 0o120000 else false;
            const mac = if (comptime macattr.on) (if (types.mac or types.hidden) try macAttrs(it, r) else null) else null;
            const win_hidden: ?bool = if (types.hidden and fsroot.winSyntax(it)) try fileattr.hiddenWin(it, r) else null;
            if (!types.ok(if (st) |x| x.mode else null, link, tailOf(r), mac, win_hidden)) continue;
        }
        var shown = r;
        if (tails) {
            if (dir) |d| {
                shown = std.mem.trimStart(u8, r[@min(d.len, r.len)..], "/");
                // The folder itself, from an empty pattern.
                if (shown.len == 0) shown = ".";
            } else shown = r;
        }
        try out.append(a, .{ .str = shown });
    }
    if (out.items.len == 0 and !nocomplain) {
        const all = try std.mem.join(a, " ", words.items);
        return it.failCode("TCL OPERATION GLOB NOMATCH", "no files matched glob pattern{s} \"{s}\"", .{ if (words.items.len == 1) "" else "s", all });
    }
    return value.wrapList(a, out.items);
}

pub fn register(it: *Interp) std.mem.Allocator.Error!void {
    try it.register("file", cmdFile);
    try it.register("glob", cmdGlob);
    try it.register("pwd", cmdPwd);
    try it.register("cd", cmdCd);
}

test "file tail and dirname: the separators and drives of Windows, and a plain backslash elsewhere (#1439)" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    if (builtin.os.tag == .windows) {
        try t.expectEqualStrings("b.txt", tailOf("C:\\a\\b.txt"));
        try t.expectEqualStrings("C:/a", try dirnameText(a, "C:\\a\\b.txt"));
        try t.expectEqualStrings("C:/", try dirnameText(a, "C:\\a"));
        try t.expectEqualStrings("C:", try dirnameText(a, "C:a"));
        try t.expectEqualStrings("a", tailOf("C:a"));
        try t.expectEqualStrings("", tailOf("C:/"));
        try t.expectEqualStrings("a/b", try dirnameText(a, "a\\b\\c"));
    } else {
        try t.expectEqualStrings("a\\b", tailOf("x/a\\b"));
        try t.expectEqualStrings(".", try dirnameText(a, "C:\\a"));
    }
    try t.expectEqualStrings("b", tailOf("/a/b/"));
    try t.expectEqualStrings("/a", try dirnameText(a, "/a/b"));
}
