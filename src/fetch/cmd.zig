//! The module `ztcl::fetch`: downloads with a hash check, and tar
//! archives.
//!
//! `get` is Tcl code (`fetch.tcl`) on the package `http`, so each request
//! and each redirect opens its connection with `socket` or `ztcl::tls`,
//! under the network policy of the embedder. `sha256` and the native part
//! of `extract` are here, on the files of `fsroot.zig`.
//!
//! `Unpack` reads the whole archive and checks each entry before it writes
//! one byte: the names, the targets of the links, the kinds, and the
//! limits (`cloud/tarball.zig` with `strict`, and `gzip.zig`). Then it
//! writes into a new folder of `MakeDir`, in three steps: the folders, the
//! files, and the symbolic links last. So no write goes through a link of
//! the archive, also on a file system that ignores the case of names. A
//! folder or a file that exists already is an error: two names of the
//! archive are then one name on the disk. `extract` moves the folder to
//! its name at the end, and deletes it after an error.
//!
//! The modes of the archive give only the execute bit. Owners, times, and
//! the bits setuid, setgid, and sticky are not used. The work costs one
//! compute unit for each 4,096 bytes read, decoded, or written, and one
//! for each entry.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const interp = @import("../interp/interp.zig");
const mods = @import("../modules.zig");
const cmds = @import("../cmds.zig");
const value = @import("../value.zig");
const fsroot = @import("../fsroot.zig");
const sys = @import("../sys.zig");
const tarball = @import("../cloud/tarball.zig");
const gzip = @import("gzip.zig");
const Interp = interp.Interp;
const Value = value.Value;
const Error = interp.Error;
const Cmd = interp.Cmd;
const on_win = builtin.os.tag == .windows;

pub const modules: []const mods.Module = &.{.{
    .name = "ztcl::fetch",
    .version = "1.0",
    .needs = @backingInt(interp.Capability.file) | @backingInt(interp.Capability.channels),
    .install = install,
    .script = @embedFile("fetch.tcl"),
}};

fn install(it: *Interp) Error!void {
    try it.register("ztcl::fetch::sha256", cmdSha256);
    try it.register("ztcl::fetch::MakeDir", cmdMakeDir);
    try it.register("ztcl::fetch::Move", cmdMove);
    try it.register("ztcl::fetch::Unpack", cmdUnpack);
}

fn posix(it: *Interp, e: sys.Errno, comptime what: []const u8, path: []const u8) Error {
    return fsroot.posixError(it, e, try std.fmt.allocPrint(it.alloc(), what ++ " \"{s}\": ", .{path}));
}

/// Opens a file to read it. A folder or a device is an error.
fn openFile(it: *Interp, path: []const u8) Error!struct { fd: i32, size: u64 } {
    const rel = try fsroot.need(it, path);
    // With no wait, the open of a named pipe comes back at once.
    const fd = switch (try fsroot.openRel(it, rel, .{ .nonblock = true }, 0)) {
        .fd => |x| x,
        .err => |e| return posix(it, e, "couldn't open", path),
    };
    errdefer sys.close(fd);
    switch (fsroot.statFd(fd)) {
        .ok => |st| {
            if (!fsroot.isFile(st.mode)) return it.failCode("ZTCL FETCH FILE", "\"{s}\" is not a file", .{path});
            return .{ .fd = fd, .size = @intCast(st.size) };
        },
        .err => |e| return posix(it, e, "couldn't read", path),
    }
}

/// ztcl::fetch sha256 FILE: the SHA-256 of a file as 64 hex digits, read
/// in blocks.
fn cmdSha256(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("ztcl::fetch sha256 file");
    const path = try it.str(argv[1]);
    const f = try openFile(it, path);
    defer sys.close(f.fd);
    const buf = try it.alloc().alloc(u8, 1 << 16);
    defer it.alloc().free(buf);
    var h: std.crypto.hash.sha2.Sha256 = .init(.{});
    while (true) {
        const n = switch (sys.readFile(f.fd, buf)) {
            .n => |x| x,
            .err => |e| return posix(it, e, "couldn't read", path),
        };
        if (n == 0) break;
        try cmds.chargeWork(it, n);
        h.update(buf[0..n]);
    }
    const hex = std.fmt.bytesToHex(h.finalResult(), .lower);
    return .{ .str = try it.alloc().dupe(u8, &hex) };
}

/// The errno of a new folder at the normal path `rel`, or null.
fn makeDir(it: *Interp, rel: []const u8) Error!?sys.Errno {
    const p = switch (try fsroot.parentOf(it, rel)) {
        .ok => |x| x,
        .err => |e| return e,
    };
    defer sys.close(p.fd);
    return fsroot.mkdirAt(p);
}

/// ztcl::fetch::MakeDir PATH: makes a new folder. Gives 0 when the name
/// exists, also as a link.
fn cmdMakeDir(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("ztcl::fetch::MakeDir path");
    const path = try it.str(argv[1]);
    const e = try makeDir(it, try fsroot.need(it, path)) orelse return .{ .int = 1 };
    if (e == .EXIST) return .{ .int = 0 };
    return posix(it, e, "can't create directory", path);
}

/// ztcl::fetch::Move FROM TO: one rename call. `file rename` moves FROM
/// into TO when TO is a folder, and this never does.
fn cmdMove(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 3) return it.wrongArgs("ztcl::fetch::Move from to");
    const to = try it.str(argv[2]);
    const p = switch (try fsroot.parentOf(it, try fsroot.need(it, try it.str(argv[1])))) {
        .ok => |x| x,
        .err => |e| return posix(it, e, "couldn't write", to),
    };
    defer sys.close(p.fd);
    const q = switch (try fsroot.parentOf(it, try fsroot.need(it, to))) {
        .ok => |x| x,
        .err => |e| return posix(it, e, "couldn't write", to),
    };
    defer sys.close(q.fd);
    if (fsroot.renameAt(p, q)) |e| return posix(it, e, "couldn't write", to);
    return Value.empty;
}

/// The path with `n` folders less at its start, or null when nothing is
/// left.
fn stripped(path: []const u8, n: usize) ?[]const u8 {
    var p = path;
    for (0..n) |_| p = p[(std.mem.findScalar(u8, p, '/') orelse return null) + 1 ..];
    return p;
}

/// True when `path` is `only` or is below it. An empty `only` is each path.
fn wanted(path: []const u8, only: []const u8) bool {
    if (only.len == 0) return true;
    return std.mem.startsWith(u8, path, only) and (path.len == only.len or path[only.len] == '/');
}

/// True when Windows makes a plain file with each name of the path: no
/// stream (`:`), wildcard, or control character, no dot or space at the
/// end, and no device name.
fn windowsNames(path: []const u8) bool {
    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |name| {
        for (name) |c| if (c < 32 or std.mem.findScalar(u8, "<>:\"|?*", c) != null) return false;
        if (name[name.len - 1] == '.' or name[name.len - 1] == ' ') return false;
        const stem = std.mem.trimEnd(u8, name[0 .. std.mem.findScalar(u8, name, '.') orelse name.len], " ");
        for ([_][]const u8{ "con", "prn", "aux", "nul", "conin$", "conout$" }) |d| if (std.ascii.eqlIgnoreCase(stem, d)) return false;
        if (stem.len >= 4 and (std.ascii.startsWithIgnoreCase(stem, "com") or std.ascii.startsWithIgnoreCase(stem, "lpt"))) {
            const digit = stem[3..];
            if (digit.len == 1 and std.ascii.isDigit(digit[0])) return false;
            for ([_][]const u8{ "\u{b9}", "\u{b2}", "\u{b3}" }) |d| if (std.mem.eql(u8, digit, d)) return false;
        }
    }
    return true;
}

/// The words of an error of one entry: the code and the name of it.
fn refuse(it: *Interp, code: []const u8, name: []const u8, comptime why: []const u8) Error {
    return it.failWords(&.{ "ZTCL", "FETCH", code, name }, "refused the archive entry \"{s}\": " ++ why, .{name});
}

fn tooLarge(it: *Interp) Error {
    return it.failCode("ZTCL FETCH LIMIT", "the archive has more data or more entries than the limit", .{});
}

/// ztcl::fetch::Unpack ARCHIVE DIR MAXBYTES MAXFILES STRIP ONLY: writes
/// the entries of the archive below DIR, a new and empty folder. Gives a
/// dict of the counts.
fn cmdUnpack(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 7) return it.wrongArgs("ztcl::fetch::Unpack archive dir maxbytes maxfiles strip only");
    const a = it.alloc();
    const path = try it.str(argv[1]);
    const dir = try it.str(argv[2]);
    const max: u64 = @intCast(@max(0, try it.int(argv[3])));
    const strip: usize = @intCast(@max(0, try it.int(argv[5])));
    const only = std.mem.trimEnd(u8, try it.str(argv[6]), "/");

    const raw = try readAll(it, path, max);
    defer a.free(raw);
    var tar: []const u8 = raw;
    const zipped = gzip.is(raw);
    if (zipped) {
        tar = gzip.unpack(a, raw, max) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.TooLarge => return tooLarge(it),
            error.Corrupt => return it.failCode("ZTCL FETCH FORMAT", "\"{s}\" has bad gzip data", .{path}),
        };
    }
    defer if (zipped) a.free(tar);
    try it.memCheck();
    try cmds.chargeWork(it, tar.len);

    var bad: []const u8 = "";
    const res = tarball.unpack(a, tar, .{
        .max_bytes = max,
        .max_entries = std.math.cast(u32, @max(0, try it.int(argv[4]))) orelse std.math.maxInt(u32),
        .strict = true,
        .refused = &bad,
    }) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TooLarge => return tooLarge(it),
        error.Corrupt => return it.failCode("ZTCL FETCH FORMAT", "\"{s}\" is no tar archive, or it has bad data", .{path}),
        error.BadPath => return refuse(it, "PATH", bad, "its path or its hard link is not inside the archive"),
        error.BadKind => return refuse(it, "KIND", bad, "it is not a file, a folder, or a link"),
    };
    try it.memCheck();
    try it.spendUnits(res.entries.len);

    // Each entry gets its new name and its checks before the first write.
    var n: usize = 0;
    for (res.entries) |*e| {
        const whole = e.path;
        if (!wanted(whole, only)) continue;
        e.path = stripped(whole, strip) orelse continue;
        if (comptime on_win) if (!windowsNames(e.path)) return refuse(it, "PATH", whole, "Windows has no file of this name");
        if (e.kind == .link) {
            if (!tarball.linkInside(e.path, e.target)) return refuse(it, "LINK", whole, "the link leaves the folder");
            if (!it.fs.host or on_win) return refuse(it, "LINK", whole, "links are not available here");
        }
        res.entries[n] = e.*;
        n += 1;
    }
    const entries = res.entries[0..n];
    if (n == 0) return it.failCode("ZTCL FETCH EMPTY", "the archive has no entry to extract", .{});

    var w: Writer = .{ .it = it, .dir = dir };
    for (entries) |e| {
        if (e.kind == .dir) try w.folder(e.path) else if (std.mem.findScalarLast(u8, e.path, '/')) |i| try w.folder(e.path[0..i]);
    }
    var bytes: u64 = 0;
    var files: i64 = 0;
    var links: i64 = 0;
    for (entries) |e| {
        if (e.kind != .file) continue;
        try w.file(e);
        bytes += e.data.len;
        files += 1;
    }
    for (entries) |e| {
        if (e.kind != .link) continue;
        try w.link(e);
        links += 1;
    }
    return value.newList(a, &.{ .{ .str = "files" }, .{ .int = files }, .{ .str = "links" }, .{ .int = links }, .{ .str = "bytes" }, .{ .int = @intCast(bytes) } });
}

/// The bytes of a file of at most `max` bytes.
fn readAll(it: *Interp, path: []const u8, max: u64) Error![]u8 {
    const a = it.alloc();
    const f = try openFile(it, path);
    defer sys.close(f.fd);
    if (f.size > max) return tooLarge(it);
    const buf = try a.alloc(u8, std.math.cast(usize, f.size) orelse return tooLarge(it));
    errdefer a.free(buf);
    try it.memCheck();
    try cmds.chargeWork(it, buf.len);
    var n: usize = 0;
    while (n < buf.len) {
        const got = switch (sys.readFile(f.fd, buf[n..])) {
            .n => |x| x,
            .err => |e| return posix(it, e, "couldn't read", path),
        };
        if (got == 0) return it.failCode("ZTCL FETCH FILE", "\"{s}\" changed during the read", .{path});
        n += got;
    }
    return buf;
}

const Writer = struct {
    it: *Interp,
    dir: []const u8,
    /// The folders that this archive made.
    made: std.StringHashMapUnmanaged(void) = .empty,

    fn at(w: *Writer, path: []const u8) Error![]const u8 {
        return fsroot.need(w.it, try std.fmt.allocPrint(w.it.alloc(), "{s}/{s}", .{ w.dir, path }));
    }

    /// Makes a folder and each folder above it.
    fn folder(w: *Writer, path: []const u8) Error!void {
        var end: usize = 0;
        while (end < path.len) {
            end = std.mem.findScalarPos(u8, path, end, '/') orelse path.len;
            const part = path[0..end];
            end += 1;
            if ((try w.made.getOrPut(w.it.alloc(), part)).found_existing) continue;
            if (try makeDir(w.it, try w.at(part))) |e| return posix(w.it, e, "can't create directory", part);
        }
    }

    fn file(w: *Writer, e: tarball.Entry) Error!void {
        const fd = switch (try fsroot.openRel(w.it, try w.at(e.path), .{ .access = .write, .create = true, .exclusive = true }, if (e.exec) 0o777 else 0o666)) {
            .fd => |x| x,
            .err => |err| return posix(w.it, err, "couldn't write", e.path),
        };
        defer sys.close(fd);
        var rest = e.data;
        while (rest.len > 0) {
            const n = switch (sys.writeFile(fd, rest[0..@min(rest.len, 1 << 20)])) {
                .n => |x| x,
                .err => |err| return posix(w.it, err, "couldn't write", e.path),
            };
            try cmds.chargeWork(w.it, n);
            rest = rest[n..];
        }
    }

    fn link(w: *Writer, e: tarball.Entry) Error!void {
        // `cmdUnpack` refused each link on Windows and in a root folder.
        if (comptime on_win) unreachable else {
            const p = switch (try fsroot.parentOf(w.it, try w.at(e.path))) {
                .ok => |x| x,
                .err => |err| return posix(w.it, err, "couldn't write", e.path),
            };
            defer sys.close(p.fd);
            const target = try w.it.alloc().dupeSentinel(u8, e.target, 0);
            const err = sys.os.errno(sys.os.symlinkat(target, p.fd, p.base));
            if (err != .SUCCESS) return posix(w.it, err, "couldn't write", e.path);
        }
    }
};

test "windowsNames: streams, devices, and names that Windows changes" {
    for ([_][]const u8{ "a", "a/b.txt", "console", "com", "com10", "a.b/c d", ".git" }) |p| try std.testing.expect(windowsNames(p));
    for ([_][]const u8{ "a:b", "c:", "NUL", "a/con.txt", "com1", "LPT9.x", "a.", "a /b", "a?", "a\nb", "com\u{b9}" }) |p| try std.testing.expect(!windowsNames(p));
}
