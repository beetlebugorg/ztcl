//! A file system in memory for the jail of `fsroot.zig` (ztcl#1475).
//!
//! The web build of an embedder (wasm32-freestanding) has no file system
//! of a host. `mount` gives an interpreter a root folder in memory, and
//! the file commands and file channels work in it as in the jail of a
//! host: one root, `/` for the script, and a `..` above the root is an
//! error (`fsroot.normal`). The commands exist only with the capability
//! `file`, as for each root.
//!
//! The descriptors of the memory file system are numbers from `fd_base`,
//! above the descriptors of a host. `sys.zig` and `fsroot.zig` give each
//! call with such a descriptor to this file, so the same code runs on
//! each target, and the tests run on a host.
//!
//! The bytes of the files come from the counting allocator of the
//! interpreter (`Interp.counter`), so they count in its memory limit. A
//! write past the limit gives ENOSPC. The file system reads no clock: the
//! time of a change comes from `Hooks.now` of the embedder, or is 0.
//!
//! The embedder fills the tree with `load` before the script runs, and
//! `Hooks.changed` gets the path of each change: the close or the sync of
//! a written file, a new folder, a delete, and both names of a rename,
//! with each path below a renamed folder. `get` then gives the data of
//! the path, or null when it is gone. ztcl calls no API of a browser: the
//! embedder saves and loads the data.
//!
//! The file system ends with the last descriptor, at the delete of the
//! interpreter. A thread of the interpreter gets no root folder.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("interp/interp.zig");
const Interp = interp.Interp;
const Error = interp.Error;
const sys = @import("sys.zig");
const fsroot = @import("fsroot.zig");
const Allocator = std.mem.Allocator;
const E = sys.Errno;

/// The first descriptor of the memory file system.
pub const fd_base: i32 = 0x7000_0000;

/// True for a descriptor of the memory file system.
/// The end of the descriptors of memfs: the network table of an
/// embedder (`sys.NetworkService`) starts here (TclOS: `uk/pi/netfd.zig`).
pub const fd_end: i32 = 0x7100_0000;

pub fn isMem(fd: i32) bool {
    return fd >= fd_base and fd < fd_end;
}

pub const Hooks = struct {
    ctx: ?*anyopaque = null,
    /// The time of a change, in seconds. With no function the time is 0.
    now: ?*const fn (ctx: ?*anyopaque) i64 = null,
    /// A path below the root changed, with no leading `/`. The function
    /// runs after the change, with no lock held, so it can call `get`.
    changed: ?*const fn (ctx: ?*anyopaque, path: []const u8) void = null,
};

const Node = struct {
    name: []u8,
    parent: ?*Node,
    dir: bool,
    data: std.ArrayList(u8) = .empty,
    kids: std.ArrayList(*Node) = .empty,
    mtime: i64 = 0,
    ino: u64,
    /// The open descriptors of the node.
    opens: u32 = 0,
    /// False after a delete. The node then ends with its last descriptor.
    linked: bool = true,
};

pub const Fs = struct {
    gpa: Allocator,
    root: *Node,
    hooks: Hooks,
    next_ino: u64 = 2,
    /// The open descriptors of the file system.
    refs: u32 = 0,

    fn now(fs: *const Fs) i64 {
        const f = fs.hooks.now orelse return 0;
        return f(fs.hooks.ctx);
    }
};

const Handle = struct {
    fs: *Fs,
    node: *Node,
    pos: u64 = 0,
    read: bool = true,
    write: bool = false,
    append: bool = false,
    /// A write since the last report of a change.
    dirty: bool = false,
};

/// The handles of all memory file systems, by descriptor. A thread of
/// the host can close a descriptor, so a lock guards the table.
var lock: std.atomic.Mutex = .unlocked;
var table: [max_handles]?Handle = @splat(null);
/// The descriptors of all the file systems in memory at one time. An
/// open past it fails with ENOSPC.
const max_handles = 1024;

fn acquire() void {
    while (!lock.tryLock()) std.atomic.spinLoopHint();
}

fn handleOf(fd: i32) ?*Handle {
    if (!isMem(fd)) return null;
    const i: usize = @intCast(fd - fd_base);
    if (i >= table.len) return null;
    if (table[i]) |*h| return h;
    return null;
}

fn addHandle(h: Handle) ?i32 {
    for (&table, 0..) |*slot, i| if (slot.* == null) {
        slot.* = h;
        return fd_base + @as(i32, @intCast(i));
    };
    return null;
}

/// A new descriptor of a handle, counted in its node and file system.
fn take(h: Handle) ?i32 {
    const fd = addHandle(h) orelse return null;
    h.node.opens += 1;
    h.fs.refs += 1;
    return fd;
}

/// The error of a write past the memory limit.
fn noSpace() E {
    return if (comptime @hasField(E, "NOSPC")) .NOSPC else .INVAL;
}

fn badName(w: []const u8) bool {
    return w.len == 0 or std.mem.eql(u8, w, ".") or std.mem.eql(u8, w, "..") or std.mem.indexOfScalar(u8, w, 0) != null;
}

fn kid(dir: *Node, name: []const u8) ?*Node {
    for (dir.kids.items) |k| if (std.mem.eql(u8, k.name, name)) return k;
    return null;
}

const Found = union(enum) { node: *Node, err: E };

/// The node of a path from `from`, with no leading `/`.
fn walk(from: *Node, rel: []const u8) Found {
    var cur = from;
    if (rel.len == 0) return .{ .node = cur };
    var parts = std.mem.splitScalar(u8, rel, '/');
    while (parts.next()) |w| {
        if (badName(w)) return .{ .err = .ACCES };
        if (!cur.dir) return .{ .err = .NOTDIR };
        cur = kid(cur, w) orelse return .{ .err = .NOENT };
    }
    return .{ .node = cur };
}

fn newNode(fs: *Fs, parent: ?*Node, name: []const u8, dir: bool) Allocator.Error!*Node {
    const n = try fs.gpa.create(Node);
    errdefer fs.gpa.destroy(n);
    n.* = .{ .name = try fs.gpa.dupe(u8, name), .parent = parent, .dir = dir, .ino = fs.next_ino, .mtime = fs.now() };
    fs.next_ino += 1;
    if (parent) |p| p.kids.append(fs.gpa, n) catch |e| {
        fs.gpa.free(n.name);
        return e;
    };
    return n;
}

/// Frees a node and its subtree. A node with an open descriptor only
/// leaves the tree, and its last close frees it.
fn freeTree(fs: *Fs, n: *Node) void {
    for (n.kids.items) |k| {
        k.parent = null;
        k.linked = false;
        if (k.opens == 0) freeTree(fs, k);
    }
    n.kids.deinit(fs.gpa);
    n.data.deinit(fs.gpa);
    fs.gpa.free(n.name);
    fs.gpa.destroy(n);
}

fn unlink(n: *Node) void {
    const p = n.parent orelse return;
    for (p.kids.items, 0..) |k, i| if (k == n) {
        _ = p.kids.swapRemove(i);
        break;
    };
    n.parent = null;
}

/// The path of a node below the root, in `buf`.
fn pathOf(n: *const Node, buf: []u8) []const u8 {
    var end = buf.len;
    var cur: ?*const Node = n;
    while (cur) |c| : (cur = c.parent) {
        if (c.parent == null) break;
        const need_sep = end != buf.len;
        const len = c.name.len + @intFromBool(need_sep);
        if (len > end) return "";
        end -= len;
        @memcpy(buf[end..][0..c.name.len], c.name);
        if (need_sep) buf[end + c.name.len] = '/';
    }
    return buf[end..];
}

const max_path = 4096;

/// The changed paths of one call, reported after the lock ends.
const Changes = struct {
    fs: ?*Fs = null,
    paths: std.ArrayList([]u8) = .empty,

    fn add(c: *Changes, fs: *Fs, n: *const Node) void {
        if (fs.hooks.changed == null) return;
        c.fs = fs;
        var buf: [max_path]u8 = undefined;
        const p = pathOf(n, &buf);
        const copy = fs.gpa.dupe(u8, p) catch return;
        c.paths.append(fs.gpa, copy) catch fs.gpa.free(copy);
    }

    /// Each node of the subtree of `n`.
    fn addTree(c: *Changes, fs: *Fs, n: *const Node) void {
        c.add(fs, n);
        for (n.kids.items) |k| c.addTree(fs, k);
    }

    fn report(c: *Changes) void {
        // With no file system, `add` kept no path.
        const fs = c.fs orelse return;
        defer {
            for (c.paths.items) |p| fs.gpa.free(p);
            c.paths.deinit(fs.gpa);
        }
        const f = fs.hooks.changed orelse return;
        for (c.paths.items) |p| f(fs.hooks.ctx, p);
    }
};

// ---- The embedder ----

/// Gives the interpreter a root folder in memory, empty, with the hooks
/// of the embedder. The interpreter leaves host mode and any root it had.
/// Gives the file system, for `load` and `get`.
pub fn mount(it: *Interp, hooks: Hooks) !*Fs {
    const gpa = it.counter.allocator();
    const fs = try gpa.create(Fs);
    errdefer gpa.destroy(fs);
    fs.* = .{ .gpa = gpa, .root = undefined, .hooks = hooks };
    fs.root = try newNode(fs, null, "", true);
    acquire();
    const fd = take(.{ .fs = fs, .node = fs.root });
    lock.unlock();
    const root_fd = fd orelse {
        freeTree(fs, fs.root);
        return error.OutOfMemory;
    };
    if (it.fs.fd >= 0) sys.close(it.fs.fd);
    it.fs.host = false;
    it.fs.cwd = "";
    it.fs.start = null;
    it.fs.path = "";
    it.fs.fd = root_fd;
    return fs;
}

/// Puts a file with its bytes at a path below the root, with the folders
/// above it. The data of the embedder at the start: it reports no change.
pub fn load(fs: *Fs, path: []const u8, bytes: []const u8, mtime: i64) !void {
    acquire();
    defer lock.unlock();
    var cur = fs.root;
    var parts = std.mem.tokenizeScalar(u8, path, '/');
    while (parts.next()) |w| {
        if (badName(w)) return error.BadPath;
        const last = parts.peek() == null;
        if (kid(cur, w)) |k| {
            if (last) {
                if (k.dir) return error.BadPath;
                k.data.clearRetainingCapacity();
                try k.data.appendSlice(fs.gpa, bytes);
                k.mtime = mtime;
                return;
            }
            if (!k.dir) return error.BadPath;
            cur = k;
            continue;
        }
        const n = try newNode(fs, cur, w, !last);
        n.mtime = mtime;
        if (last) {
            try n.data.appendSlice(fs.gpa, bytes);
            return;
        }
        cur = n;
    }
    return error.BadPath;
}

/// Makes a folder at a path below the root, with the folders above it.
pub fn loadDir(fs: *Fs, path: []const u8) !void {
    acquire();
    defer lock.unlock();
    var cur = fs.root;
    var parts = std.mem.tokenizeScalar(u8, path, '/');
    while (parts.next()) |w| {
        if (badName(w)) return error.BadPath;
        if (kid(cur, w)) |k| {
            if (!k.dir) return error.BadPath;
            cur = k;
        } else cur = try newNode(fs, cur, w, true);
    }
}

pub const Entry = struct {
    dir: bool,
    /// The bytes of a file, valid until the next call of the script.
    data: []const u8,
    mtime: i64,
};

/// The data of a path below the root, or null when no file or folder
/// has that path.
pub fn get(fs: *Fs, path: []const u8) ?Entry {
    acquire();
    defer lock.unlock();
    const n = switch (walk(fs.root, std.mem.trim(u8, path, "/"))) {
        .node => |x| x,
        .err => return null,
    };
    return .{ .dir = n.dir, .data = n.data.items, .mtime = n.mtime };
}

/// Calls `f` with the path and the data of each file and folder below the
/// root, parents first, for a save of the whole tree.
pub fn each(fs: *Fs, ctx: ?*anyopaque, f: *const fn (ctx: ?*anyopaque, path: []const u8, e: Entry) void) void {
    acquire();
    defer lock.unlock();
    var buf: [max_path]u8 = undefined;
    eachBelow(fs.root, &buf, ctx, f);
}

fn eachBelow(n: *Node, buf: []u8, ctx: ?*anyopaque, f: *const fn (ctx: ?*anyopaque, path: []const u8, e: Entry) void) void {
    for (n.kids.items) |k| {
        f(ctx, pathOf(k, buf), .{ .dir = k.dir, .data = k.data.items, .mtime = k.mtime });
        if (k.dir) eachBelow(k, buf, ctx, f);
    }
}

// ---- The calls of `sys.zig` ----

pub fn read(fd: i32, buf: []u8) sys.IoResult {
    return switch (readFile(fd, buf)) {
        .n => |n| .{ .n = n },
        .err => |e| .{ .err = sys.failOf(e) },
    };
}

pub fn readFile(fd: i32, buf: []u8) sys.FileRead {
    acquire();
    defer lock.unlock();
    const h = handleOf(fd) orelse return .{ .err = .INVAL };
    if (h.node.dir) return .{ .err = .ISDIR };
    if (!h.read) return .{ .err = .INVAL };
    const data = h.node.data.items;
    if (h.pos >= data.len) return .{ .n = 0 };
    const at: usize = @intCast(h.pos);
    const n = @min(buf.len, data.len - at);
    @memcpy(buf[0..n], data[at..][0..n]);
    h.pos += n;
    return .{ .n = n };
}

pub fn write(fd: i32, buf: []const u8) sys.IoResult {
    return switch (writeFile(fd, buf)) {
        .n => |n| .{ .n = n },
        .err => |e| .{ .err = sys.failOf(e) },
    };
}

pub fn writeFile(fd: i32, buf: []const u8) sys.FileRead {
    acquire();
    defer lock.unlock();
    const h = handleOf(fd) orelse return .{ .err = .INVAL };
    if (h.node.dir) return .{ .err = .ISDIR };
    if (!h.write) return .{ .err = .INVAL };
    const d = &h.node.data;
    if (h.append) h.pos = d.items.len;
    const at: usize = std.math.cast(usize, h.pos) orelse return .{ .err = noSpace() };
    const end = std.math.add(usize, at, buf.len) catch return .{ .err = noSpace() };
    if (end > d.items.len) {
        const old = d.items.len;
        d.resize(h.fs.gpa, end) catch return .{ .err = noSpace() };
        if (at > old) @memset(d.items[old..at], 0);
    }
    @memcpy(d.items[at..end], buf);
    h.pos = end;
    h.dirty = true;
    h.node.mtime = h.fs.now();
    return .{ .n = buf.len };
}

pub fn seek(fd: i32, off: i64, whence: u8) sys.SeekResult {
    acquire();
    defer lock.unlock();
    const h = handleOf(fd) orelse return .{ .err = .INVAL };
    const base: i64 = switch (whence) {
        0 => 0,
        1 => @intCast(h.pos),
        2 => @intCast(h.node.data.items.len),
        else => return .{ .err = .INVAL },
    };
    const at = std.math.add(i64, base, off) catch return .{ .err = .INVAL };
    if (at < 0) return .{ .err = .INVAL };
    h.pos = @intCast(at);
    return .{ .at = at };
}

pub fn truncate(fd: i32, len: i64) sys.SeekResult {
    acquire();
    defer lock.unlock();
    const h = handleOf(fd) orelse return .{ .err = .INVAL };
    if (h.node.dir) return .{ .err = .ISDIR };
    if (!h.write or len < 0) return .{ .err = .INVAL };
    const d = &h.node.data;
    const n = std.math.cast(usize, len) orelse return .{ .err = noSpace() };
    if (n <= d.items.len) {
        d.shrinkAndFree(h.fs.gpa, n);
    } else {
        const old = d.items.len;
        d.resize(h.fs.gpa, n) catch return .{ .err = noSpace() };
        @memset(d.items[old..], 0);
    }
    h.dirty = true;
    h.node.mtime = h.fs.now();
    return .{ .at = len };
}

/// Reports a written file as a change now. Gives null.
pub fn sync(fd: i32) ?E {
    var ch: Changes = .{};
    defer ch.report();
    acquire();
    defer lock.unlock();
    const h = handleOf(fd) orelse return .INVAL;
    if (h.dirty and h.node.linked) ch.add(h.fs, h.node);
    h.dirty = false;
    return null;
}

pub fn close(fd: i32) void {
    var ch: Changes = .{};
    defer ch.report();
    acquire();
    defer lock.unlock();
    const h = handleOf(fd) orelse return;
    const fs = h.fs;
    const node = h.node;
    if (h.dirty and node.linked) ch.add(fs, node);
    table[@intCast(fd - fd_base)] = null;
    node.opens -= 1;
    if (!node.linked and node.opens == 0 and node.parent == null and node != fs.root) freeTree(fs, node);
    fs.refs -= 1;
    if (fs.refs == 0) {
        // The last descriptor: the file system ends, with no report.
        ch.fs = null;
        freeTree(fs, fs.root);
        fs.gpa.destroy(fs);
    }
}

/// A second descriptor of the node of `fd`, for a child interpreter.
pub fn dup(fd: i32) i32 {
    acquire();
    defer lock.unlock();
    const h = handleOf(fd) orelse return -1;
    return take(.{ .fs = h.fs, .node = h.node }) orelse -1;
}

// ---- The calls of `fsroot.zig` ----

fn rootOf(it: *Interp) Error!*Handle {
    return handleOf(it.fs.fd) orelse it.fail("the embedder gave no root folder", .{});
}

pub fn openRel(it: *Interp, rel: []const u8, flags: sys.OpenFlags) Error!fsroot.OpenResult {
    acquire();
    const root = rootOf(it) catch |e| {
        lock.unlock();
        return e;
    };
    lock.unlock();
    return openIn(root.fs, rel, flags);
}

/// A file system in memory that is no root folder: `zipfs` keeps the
/// files that a script opens to write in one (`vfs.zig`). The descriptor
/// keeps it alive until `close`.
pub fn private(gpa: Allocator, hooks: Hooks) !struct { fs: *Fs, fd: i32 } {
    const fs = try gpa.create(Fs);
    errdefer gpa.destroy(fs);
    fs.* = .{ .gpa = gpa, .root = undefined, .hooks = hooks };
    fs.root = try newNode(fs, null, "", true);
    acquire();
    const fd = take(.{ .fs = fs, .node = fs.root });
    lock.unlock();
    return .{ .fs = fs, .fd = fd orelse {
        freeTree(fs, fs.root);
        gpa.destroy(fs);
        return error.OutOfMemory;
    } };
}

/// `openRel` in the file system `fs`.
pub fn openIn(fs: *Fs, rel: []const u8, flags: sys.OpenFlags) fsroot.OpenResult {
    var ch: Changes = .{};
    defer ch.report();
    acquire();
    defer lock.unlock();
    const cut = std.mem.lastIndexOfScalar(u8, rel, '/');
    const dir_rel = if (cut) |c| rel[0..c] else "";
    const base = if (cut) |c| rel[c + 1 ..] else rel;
    var node: *Node = undefined;
    var made = false;
    if (rel.len == 0) {
        node = fs.root;
    } else {
        const parent = switch (walk(fs.root, dir_rel)) {
            .node => |x| x,
            .err => |e| return .{ .err = e },
        };
        if (!parent.dir) return .{ .err = .NOTDIR };
        if (badName(base)) return .{ .err = .ACCES };
        if (kid(parent, base)) |k| {
            if (flags.create and flags.exclusive) return .{ .err = .EXIST };
            node = k;
        } else {
            if (!flags.create or flags.directory) return .{ .err = .NOENT };
            node = newNode(fs, parent, base, false) catch return .{ .err = noSpace() };
            made = true;
        }
    }
    if (node.dir) {
        if (flags.access != .read) return .{ .err = .ISDIR };
    } else if (flags.directory) return .{ .err = .NOTDIR };
    var dirty = made;
    if (flags.truncate and !node.dir and flags.access != .read and node.data.items.len > 0) {
        node.data.clearAndFree(fs.gpa);
        node.mtime = fs.now();
        dirty = true;
    }
    const fd = take(.{
        .fs = fs,
        .node = node,
        .read = flags.access != .write,
        .write = flags.access != .read,
        .append = flags.append,
        .dirty = dirty,
    }) orelse return .{ .err = noSpace() };
    return .{ .fd = fd };
}

fn info(n: *const Node) fsroot.Info {
    return .{
        .mode = if (n.dir) 0o040755 else 0o100644,
        .size = if (n.dir) 0 else n.data.items.len,
        .mtime = n.mtime,
        .atime = n.mtime,
        .ctime = n.mtime,
        .ino = n.ino,
        .nlink = if (n.dir) 2 else 1,
        .uid = 0,
        .gid = 0,
        .dev = 1,
    };
}

pub fn stat(it: *Interp, rel: []const u8) Error!fsroot.StatResult {
    acquire();
    defer lock.unlock();
    const root = try rootOf(it);
    return switch (walk(root.fs.root, rel)) {
        .node => |n| .{ .ok = info(n) },
        .err => |e| .{ .err = e },
    };
}

pub fn statFd(fd: i32) fsroot.StatResult {
    acquire();
    defer lock.unlock();
    const h = handleOf(fd) orelse return .{ .err = .INVAL };
    return .{ .ok = info(h.node) };
}

pub fn listDir(it: *Interp, rel: []const u8) Error!fsroot.ListResult {
    acquire();
    defer lock.unlock();
    const root = try rootOf(it);
    const n = switch (walk(root.fs.root, rel)) {
        .node => |x| x,
        .err => |e| return .{ .err = e },
    };
    if (!n.dir) return .{ .err = .NOTDIR };
    const a = it.alloc();
    const out = try a.alloc([]const u8, n.kids.items.len);
    for (n.kids.items, out) |k, *o| o.* = try a.dupe(u8, k.name);
    std.mem.sort([]const u8, out, {}, nameLess);
    return .{ .ok = out };
}

fn nameLess(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.order(u8, x, y) == .lt;
}

/// The folder of the descriptor of a parent.
fn parentDir(p: fsroot.Parent) union(enum) { node: *Node, err: E } {
    const h = handleOf(p.fd) orelse return .{ .err = .INVAL };
    if (!h.node.dir) return .{ .err = .NOTDIR };
    if (!h.node.linked and h.node != h.fs.root) return .{ .err = .NOENT };
    return .{ .node = h.node };
}

pub fn removeAt(p: fsroot.Parent, dir: bool) ?E {
    var ch: Changes = .{};
    defer ch.report();
    acquire();
    defer lock.unlock();
    const h = handleOf(p.fd) orelse return .INVAL;
    const d = switch (parentDir(p)) {
        .node => |x| x,
        .err => |e| return e,
    };
    const n = kid(d, p.base) orelse return .NOENT;
    if (dir) {
        if (!n.dir) return .NOTDIR;
        if (n.kids.items.len > 0) return .NOTEMPTY;
    } else if (n.dir) return .ISDIR;
    ch.add(h.fs, n);
    unlink(n);
    n.linked = false;
    d.mtime = h.fs.now();
    if (n.opens == 0) freeTree(h.fs, n);
    return null;
}

pub fn mkdirAt(p: fsroot.Parent) ?E {
    var ch: Changes = .{};
    defer ch.report();
    acquire();
    defer lock.unlock();
    const h = handleOf(p.fd) orelse return .INVAL;
    const d = switch (parentDir(p)) {
        .node => |x| x,
        .err => |e| return e,
    };
    if (badName(p.base)) return .ACCES;
    if (kid(d, p.base) != null) return .EXIST;
    const n = newNode(h.fs, d, p.base, true) catch return noSpace();
    d.mtime = n.mtime;
    ch.add(h.fs, n);
    return null;
}

/// POSIX rename: a file replaces a file, a folder replaces an empty
/// folder, and a folder does not move below itself.
pub fn renameAt(p: fsroot.Parent, q: fsroot.Parent) ?E {
    var ch: Changes = .{};
    defer ch.report();
    acquire();
    defer lock.unlock();
    const h = handleOf(p.fd) orelse return .INVAL;
    const hq = handleOf(q.fd) orelse return .INVAL;
    if (h.fs != hq.fs) return .XDEV;
    const fs = h.fs;
    const from = switch (parentDir(p)) {
        .node => |x| x,
        .err => |e| return e,
    };
    const to = switch (parentDir(q)) {
        .node => |x| x,
        .err => |e| return e,
    };
    if (badName(p.base) or badName(q.base)) return .ACCES;
    const n = kid(from, p.base) orelse return .NOENT;
    if (n.dir) {
        var up: ?*Node = to;
        while (up) |u| : (up = u.parent) if (u == n) return .INVAL;
    }
    if (kid(to, q.base)) |old| {
        if (old == n) return null;
        if (n.dir and !old.dir) return .NOTDIR;
        if (!n.dir and old.dir) return .ISDIR;
        if (old.dir and old.kids.items.len > 0) return .NOTEMPTY;
        unlink(old);
        old.linked = false;
        if (old.opens == 0) freeTree(fs, old);
    }
    const name = fs.gpa.dupe(u8, q.base) catch return noSpace();
    to.kids.ensureUnusedCapacity(fs.gpa, 1) catch {
        fs.gpa.free(name);
        return noSpace();
    };
    ch.addTree(fs, n);
    unlink(n);
    fs.gpa.free(n.name);
    n.name = name;
    n.parent = to;
    to.kids.appendAssumeCapacity(n);
    const t = fs.now();
    from.mtime = t;
    to.mtime = t;
    ch.addTree(fs, n);
    return null;
}

/// A child interpreter shares the root of its parent.
pub fn shareRoot(it: *const Interp, child: *Interp) void {
    child.fs.fd = dup(it.fs.fd);
    child.fs.path = it.fs.path;
}
