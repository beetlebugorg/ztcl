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
//! limits (`cloud/tarball.zig` with `strict`, and `gzip.zig`). A folder
//! that only the path of an entry names counts as an entry too. Then it
//! makes a new folder beside the target and writes in three steps: the
//! folders, the files, and the symbolic links last. So no write goes through a link of
//! the archive, also on a file system that ignores the case of names. A
//! folder or a file that exists already is an error: two names of the
//! archive are then one name on the disk. At the end one rename gives the
//! folder its name. After an error, and also after the end of a limit of
//! the interpreter, `Writer.undo` deletes what it wrote.
//!
//! The modes of the archive give only the execute bit. Owners, times, and
//! the bits setuid, setgid, and sticky are not used. The work costs one
//! compute unit for each 4,096 bytes read, decoded, or written, and one
//! for each entry and each folder.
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
    // Only fetch.tcl calls the next two: the ensemble has no word for them,
    // so the reference has none.
    try it.register("ztcl::fetch::Move", cmdMove);
    try it.register("ztcl::fetch::Unpack", cmdUnpack);
}

fn posix(it: *Interp, e: sys.Errno, comptime what: []const u8, path: []const u8) Error {
    return fsroot.posixError(it, e, try std.fmt.allocPrint(it.alloc(), what ++ " \"{s}\": ", .{try shown(it.alloc(), path)}));
}

/// A name of an archive for an error text. A terminal runs control
/// characters, so each one is `\xNN` here, and so is each byte that is no
/// UTF-8.
fn shown(a: std.mem.Allocator, name: []const u8) error{OutOfMemory}![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    var i: usize = 0;
    while (i < name.len) {
        const n = std.unicode.utf8ByteSequenceLength(name[i]) catch 0;
        const whole = n > 0 and i + n <= name.len and std.unicode.utf8ValidateSlice(name[i..][0..n]);
        if (!whole) {
            try out.print(a, "\\x{x:0>2}", .{name[i]});
            i += 1;
            continue;
        }
        const part = name[i..][0..n];
        i += n;
        const c = std.unicode.utf8Decode(part) catch unreachable;
        if (c < 0x20 or (c >= 0x7f and c < 0xa0)) try out.print(a, "\\x{x:0>2}", .{c}) else try out.appendSlice(a, part);
    }
    return out.toOwnedSlice(a);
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
    return it.failWords(&.{ "ZTCL", "FETCH", code, name }, "refused the archive entry \"{s}\": " ++ why, .{try shown(it.alloc(), name)});
}

fn tooLarge(it: *Interp) Error {
    return it.failCode("ZTCL FETCH LIMIT", "the archive has more data or more entries than the limit", .{});
}

/// The longest path that the calls of the host take, with its NUL.
const host_path = if (builtin.os.tag == .macos) 1024 else 4096;

/// ztcl::fetch::Unpack ARCHIVE DIR MAXBYTES MAXFILES STRIP ONLY: writes
/// the archive to DIR, which does not exist or is an empty folder. Gives a
/// dict of the counts.
fn cmdUnpack(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 7) return it.wrongArgs("ztcl::fetch::Unpack archive dir maxbytes maxfiles strip only");
    const path = try it.str(argv[1]);
    const max: u64 = @intCast(@max(0, try it.int(argv[3])));
    const max_files: u64 = @intCast(@max(0, try it.int(argv[4])));
    const strip: usize = @intCast(@max(0, try it.int(argv[5])));
    const only = std.mem.trimEnd(u8, try it.str(argv[6]), "/");
    // The names and the lists of this call go away with it.
    var arena: std.heap.ArenaAllocator = .init(it.alloc());
    defer arena.deinit();
    const a = arena.allocator();

    const raw = try readAll(it, path, max);
    defer it.alloc().free(raw);
    var tar: []const u8 = raw;
    const zipped = gzip.is(raw);
    if (zipped) {
        tar = gzip.unpack(it.alloc(), raw, max) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.TooLarge => return tooLarge(it),
            error.Corrupt => return it.failCode("ZTCL FETCH FORMAT", "\"{s}\" has bad gzip data", .{path}),
        };
    }
    defer if (zipped) it.alloc().free(tar);
    try it.memCheck();
    try cmds.chargeWork(it, tar.len);

    var bad: []const u8 = "";
    const res = tarball.unpack(a, tar, .{
        .max_bytes = max,
        .max_entries = std.math.cast(u32, max_files) orelse std.math.maxInt(u32),
        .strict = true,
        .refused = &bad,
    }) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TooLarge => return tooLarge(it),
        error.Corrupt => return it.failCode("ZTCL FETCH FORMAT", "\"{s}\" is no tar archive, or it has bad data", .{path}),
        error.BadPath => return refuse(it, "PATH", try it.alloc().dupe(u8, bad), "its path or its hard link is not inside the archive, or is too long"),
        error.BadKind => return refuse(it, "KIND", try it.alloc().dupe(u8, bad), "it is not a file, a folder, or a link"),
    };
    try it.memCheck();
    try it.spendUnits(res.entries.len);

    const dir = try fsroot.need(it, try it.str(argv[2]));
    var w: Writer = .{ .it = it, .a = a, .dir = dir };
    // Each entry gets its new name and its checks before the first write.
    // The longest name of the new folder ends with ".part1000".
    const room = host_path -| (dir.len + ".part1000/".len + 1);
    var n: usize = 0;
    var others: u64 = 0;
    for (res.entries) |*e| {
        const whole = e.path;
        if (!wanted(whole, only)) continue;
        e.path = stripped(whole, strip) orelse continue;
        if (e.path.len > room or longName(e.path)) return refuse(it, "PATH", try it.alloc().dupe(u8, whole), "its path is too long");
        if (comptime on_win) if (!windowsNames(e.path)) return refuse(it, "PATH", try it.alloc().dupe(u8, whole), "Windows has no file of this name");
        if (e.kind == .link) {
            if (!tarball.linkInside(e.path, e.target)) return refuse(it, "LINK", try it.alloc().dupe(u8, whole), "the link leaves the folder");
            if (!it.fs.host or on_win) return refuse(it, "LINK", try it.alloc().dupe(u8, whole), "links are not available here");
        }
        if (e.kind == .dir) {
            try w.plan(e.path, max_files);
        } else {
            others += 1;
            if (std.mem.findScalarLast(u8, e.path, '/')) |i| try w.plan(e.path[0..i], max_files);
        }
        if (w.dirs.items.len + others > max_files) return tooLarge(it);
        res.entries[n] = e.*;
        n += 1;
    }
    w.entries = res.entries[0..n];
    if (n == 0) return it.failCode("ZTCL FETCH EMPTY", "the archive has no entry to extract", .{});
    try it.memCheck();

    const mode = try w.begin();
    errdefer w.undo();
    var bytes: u64 = 0;
    var links: i64 = 0;
    for (w.dirs.items) |d| {
        try it.spendUnits(1);
        if (try w.makeDir(d, 0o777)) |e| return posix(it, e, "can't create directory", d);
    }
    for (w.entries) |e| if (e.kind == .file) {
        try w.file(e);
        bytes += e.data.len;
    };
    for (w.entries) |e| if (e.kind == .link) {
        try w.link(e);
        links += 1;
    };
    try w.finish(mode);
    const files = @as(i64, @intCast(others)) - links;
    return value.newList(it.alloc(), &.{ .{ .str = "files" }, .{ .int = files }, .{ .str = "links" }, .{ .int = links }, .{ .str = "bytes" }, .{ .int = @intCast(bytes) } });
}

/// True when a name of the path has more bytes than a host allows.
fn longName(path: []const u8) bool {
    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |name| if (name.len > 255) return true;
    return false;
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
    a: std.mem.Allocator,
    /// The target, and the new folder beside it, as normal paths.
    dir: []const u8,
    top: []const u8 = "",
    entries: []const tarball.Entry = &.{},
    /// Each folder of the archive one time, with a parent before its child.
    dirs: std.ArrayList([]const u8) = .empty,
    known: std.StringHashMapUnmanaged(void) = .empty,
    /// The buffer of `at`.
    buf: std.ArrayList(u8) = .empty,

    /// Adds a folder and each folder above it that is new. The walk goes up
    /// and stops at the first known folder, so many entries below one deep
    /// folder cost one lookup each.
    fn plan(w: *Writer, path: []const u8, max: u64) Error!void {
        const from = w.dirs.items.len;
        var part = path;
        while (!(try w.known.getOrPut(w.a, part)).found_existing) {
            if (w.dirs.items.len >= max) return tooLarge(w.it);
            try w.it.spendUnits(1);
            try w.dirs.append(w.a, part);
            part = part[0 .. std.mem.findScalarLast(u8, part, '/') orelse break];
        }
        std.mem.reverse([]const u8, w.dirs.items[from..]);
        try w.it.memCheck();
    }

    /// The normal path of an entry, or of the new folder for "". The
    /// entries have no `.`, `..`, or empty name, so the join is normal.
    /// The next call reuses the memory.
    fn at(w: *Writer, path: []const u8) Error![]const u8 {
        w.buf.clearRetainingCapacity();
        try w.buf.appendSlice(w.a, w.top);
        if (path.len > 0) {
            try w.buf.append(w.a, '/');
            try w.buf.appendSlice(w.a, path);
        }
        return w.buf.items;
    }

    fn close(w: *Writer, p: fsroot.Parent) void {
        sys.close(p.fd);
        w.it.alloc().free(p.base);
    }

    fn makeDir(w: *Writer, path: []const u8, mode: u16) Error!?sys.Errno {
        const p = switch (try fsroot.parentOf(w.it, try w.at(path))) {
            .ok => |x| x,
            .err => |e| return e,
        };
        defer w.close(p);
        return fsroot.mkdirAtMode(p, mode);
    }

    /// Makes the new folder: `DIR.part0`, or the next free number. Gives
    /// the mode of the empty folder at the target, or null with none.
    fn begin(w: *Writer) Error!?u16 {
        const mode: ?u16 = switch (try fsroot.lstat(w.it, w.dir)) {
            .ok => |st| if (fsroot.isDir(st.mode)) @intCast(st.mode & 0o7777) else null,
            .err => null,
        };
        for (0..1001) |i| {
            w.top = try std.fmt.allocPrint(w.a, "{s}.part{d}", .{ w.dir, i });
            // No other user reads the files while the mode is not set.
            const e = try w.makeDir("", if (mode) |m| (m & 0o777) | 0o700 else 0o777) orelse return mode;
            if (e != .EXIST) return posix(w.it, e, "can't create directory", w.top);
        }
        return w.it.failCode("ZTCL FETCH EXISTS", "\"{s}\" exists", .{w.dir});
    }

    /// Gives the new folder the mode and the name of the target.
    fn finish(w: *Writer, mode: ?u16) Error!void {
        const no_fd: sys.Fd = -1;
        var fd = if (comptime on_win) {} else no_fd;
        defer if (comptime !on_win) if (fd != no_fd) sys.close(fd);
        if (mode) |m| if (comptime !on_win) {
            fd = switch (try fsroot.openRel(w.it, try w.at(""), .{ .directory = true }, 0)) {
                .fd => |x| x,
                .err => |e| return posix(w.it, e, "couldn't write", w.dir),
            };
            // macOS renames no folder that its owner cannot write into.
            const e = sys.os.errno(sys.os.fchmod(fd, m | 0o700));
            if (e != .SUCCESS) return posix(w.it, e, "couldn't write", w.dir);
        };
        const from = switch (try fsroot.parentOf(w.it, try w.at(""))) {
            .ok => |x| x,
            .err => |e| return posix(w.it, e, "couldn't write", w.dir),
        };
        defer w.close(from);
        const to = switch (try fsroot.parentOf(w.it, w.dir)) {
            .ok => |x| x,
            .err => |e| return posix(w.it, e, "couldn't write", w.dir),
        };
        defer w.close(to);
        // A rename replaces an empty folder on Linux. On Windows the folder
        // goes away first, and on macOS too: a rename there replaces no
        // folder that its owner cannot write into. In all, a folder that
        // has a file by now is an error.
        if (comptime on_win or builtin.os.tag.isDarwin()) if (mode != null) if (fsroot.removeAt(to, true)) |e| return posix(w.it, e, "couldn't write", w.dir);
        if (fsroot.renameAt(from, to)) |e| return posix(w.it, e, "couldn't write", w.dir);
        // The files are in place now, so an error here is none of `extract`:
        // the owner then keeps the rights that the folder has already.
        if (comptime !on_win) if (mode) |m| if (m & 0o700 != 0o700) {
            _ = sys.os.fchmod(fd, m);
        };
    }

    /// Deletes each name that `cmdUnpack` can have written. It runs also
    /// after a limit, so it spends no unit and gives no error.
    fn undo(w: *Writer) void {
        const saved = w.it.result;
        const code = w.it.err.code;
        defer {
            w.it.result = saved;
            w.it.err.code = code;
        }
        for (w.entries) |e| if (e.kind != .dir) w.remove(e.path, false);
        var i = w.dirs.items.len;
        while (i > 0) {
            i -= 1;
            w.remove(w.dirs.items[i], true);
        }
        w.remove("", true);
    }

    fn remove(w: *Writer, path: []const u8, dir: bool) void {
        const p = switch (fsroot.parentOf(w.it, w.at(path) catch return) catch return) {
            .ok => |x| x,
            .err => return,
        };
        defer w.close(p);
        // This follows no link. `removeLinkAt` leaves a file on Windows.
        _ = fsroot.removeAt(p, dir);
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
        try w.it.spendUnits(1);
    }

    fn link(w: *Writer, e: tarball.Entry) Error!void {
        // `cmdUnpack` refused each link on Windows and in a root folder.
        if (comptime on_win) unreachable else {
            const p = switch (try fsroot.parentOf(w.it, try w.at(e.path))) {
                .ok => |x| x,
                .err => |err| return posix(w.it, err, "couldn't write", e.path),
            };
            defer w.close(p);
            const target = try w.a.dupeSentinel(u8, e.target, 0);
            const err = sys.os.errno(sys.os.symlinkat(target, p.fd, p.base));
            if (err != .SUCCESS) return posix(w.it, err, "couldn't write", e.path);
        }
    }
};

test "shown: control characters and bytes that are no UTF-8" {
    const a = std.testing.allocator;
    for ([_][2][]const u8{
        .{ "a b/\u{e9}\u{4e2d}.txt", "a b/\u{e9}\u{4e2d}.txt" },
        .{ "\x1b[2J\n\x7f\x00", "\\x1b[2J\\x0a\\x7f\\x00" },
        .{ "\u{9b}x\x9by\xff\xc3(\xc3", "\\x9bx\\x9by\\xff\\xc3(\\xc3" },
    }) |c| {
        const got = try shown(a, c[0]);
        defer a.free(got);
        try std.testing.expectEqualStrings(c[1], got);
    }
}

test "windowsNames: streams, devices, and names that Windows changes" {
    for ([_][]const u8{ "a", "a/b.txt", "console", "com", "com10", "a.b/c d", ".git" }) |p| try std.testing.expect(windowsNames(p));
    for ([_][]const u8{ "a:b", "c:", "NUL", "a/con.txt", "com1", "LPT9.x", "a.", "a /b", "a?", "a\nb", "com\u{b9}" }) |p| try std.testing.expect(!windowsNames(p));
}
