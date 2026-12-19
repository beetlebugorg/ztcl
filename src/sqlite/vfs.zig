//! The VFS of SQLite in ztcl (`SQLITE_OS_OTHER`): the one OS layer of
//! SQLite. Each file opens through `fsroot.zig`, so a database file stays
//! below the root folder of the interpreter that calls SQLite
//! (`alloc.current`), and needs the capability `file`. A path above the
//! root, a call with no current interpreter, or an interpreter with no
//! `file` gives `SQLITE_CANTOPEN`. A database in memory opens no file, so
//! it needs no `file`.
//!
//! The locks are the byte ranges of the VFS of SQLite for Unix and for
//! Windows: the pending byte at 1 GiB, the reserved byte after it, and
//! 510 shared bytes after that, with `fcntl` on Linux and macOS and
//! `LockFileEx` on Windows. A lock is held by the process, so two
//! connections of one process to one file see no lock of each other. WAL
//! needs the shared memory of the VFS (version 2), which this VFS does
//! not have yet, so a database stays in the rollback journal modes.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const c = @import("c.zig");
const alloc = @import("alloc.zig");
const interp = @import("../interp/interp.zig");
const Interp = interp.Interp;
const fsroot = @import("../fsroot.zig");
const sys = @import("../sys.zig");

const on_win = builtin.os.tag == .windows;
const on_mac = builtin.os.tag.isDarwin();
const linux = std.os.linux;

const pending_byte: i64 = 0x40000000;
const reserved_byte: i64 = pending_byte + 1;
const shared_first: i64 = pending_byte + 2;
const shared_size: i64 = 510;

/// The longest path that SQLite gives the VFS.
const max_path = 512;

/// One open file. SQLite allocates `file_size` bytes for it.
const File = extern struct {
    base: c.File,
    fd: i32,
    /// The lock that SQLite holds: `c.LOCK_NONE` to `c.LOCK_EXCLUSIVE`.
    level: c_int,
    /// The ranges that this file holds, as bits of `Held`.
    held: u8,
    /// The interpreter of the open, for a delete at the close.
    it: *Interp,
    /// The path to delete at the close (`SQLITE_OPEN_DELETEONCLOSE`), or
    /// an empty path, in a block of SQLite.
    delete_path: ?[*:0]u8,
};

const Held = struct {
    const shared: u8 = 1;
    const reserved: u8 = 2;
    const pending: u8 = 4;
    const exclusive: u8 = 8;
};

pub var vfs: c.Vfs = .{
    .version = 2,
    .file_size = @sizeOf(File),
    .max_pathname = max_path,
    .next = null,
    .name = "ztcl",
    .app_data = null,
    .open = open,
    .delete = delete,
    .access = access,
    .full_pathname = fullPathname,
    .randomness = randomness,
    .sleep = sleep,
    .current_time = currentTime,
    .get_last_error = getLastError,
    .current_time_int64 = currentTimeInt64,
};

const io_methods: c.IoMethods = .{
    .version = 1,
    .close = close,
    .read = read,
    .write = write,
    .truncate = truncate,
    .sync = sync,
    .file_size = fileSize,
    .lock = lock,
    .unlock = unlock,
    .check_reserved_lock = checkReservedLock,
    .file_control = fileControl,
    .sector_size = sectorSize,
    .device_characteristics = deviceCharacteristics,
};

fn fileOf(f: *c.File) *File {
    return @ptrCast(@alignCast(f));
}

/// The interpreter of the call when it may reach files, else null.
fn caller() ?*Interp {
    const it = alloc.current orelse return null;
    if (it.capabilities & @backingInt(interp.Capability.file) == 0) return null;
    return it;
}

/// The normal path below the root of a name of SQLite, or null.
fn relOf(it: *Interp, name: [*:0]const u8) ?[]const u8 {
    return fsroot.normal(it, std.mem.span(name)) catch null;
}

fn open(_: *c.Vfs, name: ?[*:0]const u8, f: *c.File, flags: c_int, out_flags: ?*c_int) callconv(.c) c_int {
    f.methods = null;
    // With SQLITE_TEMP_STORE=3 each temporary file is in memory, so a
    // file with no name does not come here.
    const z = name orelse return c.CANTOPEN;
    const it = caller() orelse return c.CANTOPEN;
    const rel = relOf(it, z) orelse return c.CANTOPEN;
    const rw = flags & c.OPEN_READWRITE != 0;
    const how: sys.OpenFlags = .{
        .access = if (rw) .read_write else .read,
        .create = flags & c.OPEN_CREATE != 0,
        .exclusive = flags & c.OPEN_EXCLUSIVE != 0,
    };
    const fd = switch (fsroot.openRel(it, rel, how, 0o644) catch return c.CANTOPEN) {
        .fd => |x| x,
        .err => return c.CANTOPEN,
    };
    var delete_path: ?[*:0]u8 = null;
    if (flags & c.OPEN_DELETEONCLOSE != 0) {
        const len = std.mem.len(z);
        const mem: ?[*]u8 = @ptrCast(alloc.malloc(@intCast(len + 1)));
        if (mem) |m| {
            @memcpy(m[0..len], z[0..len]);
            m[len] = 0;
            delete_path = @ptrCast(m);
        }
    }
    const file = fileOf(f);
    file.* = .{ .base = .{ .methods = &io_methods }, .fd = fd, .level = c.LOCK_NONE, .held = 0, .it = it, .delete_path = delete_path };
    if (out_flags) |o| o.* = flags;
    return c.OK;
}

fn removePath(it: *Interp, name: [*:0]const u8) c_int {
    const rel = relOf(it, name) orelse return c.IOERR_DELETE;
    const p = switch (fsroot.parentOf(it, rel) catch return c.IOERR_DELETE) {
        .ok => |x| x,
        .err => |e| return if (e == .NOENT) c.IOERR_DELETE_NOENT else c.IOERR_DELETE,
    };
    defer sys.close(p.fd);
    if (fsroot.removeAt(p, false)) |e| return if (e == .NOENT) c.IOERR_DELETE_NOENT else c.IOERR_DELETE;
    return c.OK;
}

fn delete(_: *c.Vfs, name: [*:0]const u8, _: c_int) callconv(.c) c_int {
    const it = caller() orelse return c.IOERR_DELETE;
    return removePath(it, name);
}

fn access(_: *c.Vfs, name: [*:0]const u8, _: c_int, out: *c_int) callconv(.c) c_int {
    out.* = 0;
    const it = caller() orelse return c.OK;
    const rel = relOf(it, name) orelse return c.OK;
    switch (fsroot.stat(it, rel) catch return c.OK) {
        .ok => out.* = 1,
        .err => {},
    }
    return c.OK;
}

/// The name as SQLite gave it: the open makes it normal below the root.
/// The journal of a database is its name with `-journal` after it, so it
/// stays in the same folder.
fn fullPathname(_: *c.Vfs, name: [*:0]const u8, n: c_int, out: [*]u8) callconv(.c) c_int {
    const s = std.mem.span(name);
    if (s.len + 1 > @as(usize, @intCast(n))) return c.CANTOPEN;
    @memcpy(out[0..s.len], s);
    out[s.len] = 0;
    return c.OK;
}

fn randomness(_: *c.Vfs, n: c_int, out: [*]u8) callconv(.c) c_int {
    @import("../isoproto.zig").entropy(out[0..@intCast(n)]);
    return n;
}

fn sleep(_: *c.Vfs, us: c_int) callconv(.c) c_int {
    const micro: u64 = @intCast(@max(us, 0));
    if (comptime on_win) {
        Sleep(@intCast((micro + 999) / 1000));
    } else if (comptime on_mac) {
        const ts: std.c.timespec = .{ .sec = @intCast(micro / 1_000_000), .nsec = @intCast((micro % 1_000_000) * 1000) };
        _ = std.c.nanosleep(&ts, null);
    } else {
        const ts: linux.timespec = .{ .sec = @intCast(micro / 1_000_000), .nsec = @intCast((micro % 1_000_000) * 1000) };
        _ = linux.nanosleep(&ts, null);
    }
    return us;
}

/// The milliseconds since the start of the Unix epoch.
fn unixMs() i64 {
    if (comptime on_win) {
        var ft: u64 = 0;
        GetSystemTimePreciseAsFileTime(&ft);
        // 100 ns steps since 1601.
        return @as(i64, @intCast(ft / 10_000)) - 11_644_473_600_000;
    } else if (comptime on_mac) {
        var ts: std.c.timespec = undefined;
        _ = std.c.clock_gettime(.REALTIME, &ts);
        return @as(i64, ts.sec) * 1000 + @divTrunc(@as(i64, ts.nsec), 1_000_000);
    } else {
        var ts: linux.timespec = undefined;
        _ = linux.clock_gettime(.REALTIME, &ts);
        return @as(i64, ts.sec) * 1000 + @divTrunc(@as(i64, ts.nsec), 1_000_000);
    }
}

/// The Julian day number in milliseconds: the epoch of Unix is
/// 2440587.5 days.
fn currentTimeInt64(_: *c.Vfs, out: *i64) callconv(.c) c_int {
    out.* = unixMs() + 210_866_760_000_000;
    return c.OK;
}

fn currentTime(v: *c.Vfs, out: *f64) callconv(.c) c_int {
    var ms: i64 = 0;
    _ = currentTimeInt64(v, &ms);
    out.* = @as(f64, @floatFromInt(ms)) / 86_400_000.0;
    return c.OK;
}

fn getLastError(_: *c.Vfs, _: c_int, _: ?[*]u8) callconv(.c) c_int {
    return 0;
}

// ---- The methods of a file ----

fn close(f: *c.File) callconv(.c) c_int {
    const file = fileOf(f);
    _ = unlock(f, c.LOCK_NONE);
    sys.close(file.fd);
    if (file.delete_path) |p| {
        _ = removePath(file.it, p);
        alloc.free(p);
    }
    f.methods = null;
    return c.OK;
}

fn read(f: *c.File, buf: ?*anyopaque, amt: c_int, off: i64) callconv(.c) c_int {
    const file = fileOf(f);
    const out: [*]u8 = @ptrCast(buf.?);
    const need: usize = @intCast(amt);
    switch (sys.seek(file.fd, off, 0)) {
        .at => {},
        .err => return c.IOERR_READ,
    }
    var got: usize = 0;
    while (got < need) {
        switch (sys.readFile(file.fd, out[got..need])) {
            .n => |n| {
                if (n == 0) break;
                got += n;
            },
            else => return c.IOERR_READ,
        }
    }
    if (got < need) {
        // SQLite needs the rest of a short read as zeros.
        @memset(out[got..need], 0);
        return c.IOERR_SHORT_READ;
    }
    return c.OK;
}

fn write(f: *c.File, buf: ?*const anyopaque, amt: c_int, off: i64) callconv(.c) c_int {
    const file = fileOf(f);
    const in: [*]const u8 = @ptrCast(buf.?);
    const need: usize = @intCast(amt);
    switch (sys.seek(file.fd, off, 0)) {
        .at => {},
        .err => return c.IOERR_WRITE,
    }
    var put: usize = 0;
    while (put < need) {
        switch (sys.writeFile(file.fd, in[put..need])) {
            .n => |n| {
                if (n == 0) return c.IOERR_WRITE;
                put += n;
            },
            else => return c.IOERR_WRITE,
        }
    }
    return c.OK;
}

fn truncate(f: *c.File, size: i64) callconv(.c) c_int {
    return switch (sys.truncate(fileOf(f).fd, size)) {
        .at => c.OK,
        .err => c.IOERR_TRUNCATE,
    };
}

fn sync(f: *c.File, _: c_int) callconv(.c) c_int {
    const fd = fileOf(f).fd;
    const ok = if (comptime on_win)
        FlushFileBuffers(winHandle(fd)) != 0
    else if (comptime on_mac)
        std.c.fsync(fd) == 0
    else
        linux.errno(linux.fsync(fd)) == .SUCCESS;
    return if (ok) c.OK else c.IOERR_FSYNC;
}

fn fileSize(f: *c.File, out: *i64) callconv(.c) c_int {
    return switch (sys.seek(fileOf(f).fd, 0, 2)) {
        .at => |n| blk: {
            out.* = n;
            break :blk c.OK;
        },
        .err => c.IOERR_FSTAT,
    };
}

fn fileControl(_: *c.File, _: c_int, _: ?*anyopaque) callconv(.c) c_int {
    return c.NOTFOUND;
}

fn sectorSize(_: *c.File) callconv(.c) c_int {
    return 4096;
}

fn deviceCharacteristics(_: *c.File) callconv(.c) c_int {
    return 0;
}

// ---- The locks ----

const Kind = enum { read, write };

/// Takes a lock of a range with no wait. Gives false when another
/// process holds a lock that conflicts.
fn take(fd: i32, start: i64, len: i64, kind: Kind) bool {
    if (comptime on_win) {
        var ov = std.mem.zeroes(Overlapped);
        ov.offset = @truncate(@as(u64, @bitCast(start)));
        ov.offset_high = @truncate(@as(u64, @bitCast(start)) >> 32);
        const flags: u32 = lockfile_fail_immediately | (if (kind == .write) lockfile_exclusive_lock else 0);
        return LockFileEx(winHandle(fd), flags, 0, @intCast(len), 0, &ov) != 0;
    }
    return posixLock(fd, start, len, if (kind == .write) .write else .read);
}

fn release(fd: i32, start: i64, len: i64) void {
    if (comptime on_win) {
        var ov = std.mem.zeroes(Overlapped);
        ov.offset = @truncate(@as(u64, @bitCast(start)));
        ov.offset_high = @truncate(@as(u64, @bitCast(start)) >> 32);
        _ = UnlockFileEx(winHandle(fd), 0, @intCast(len), 0, &ov);
        return;
    }
    _ = posixLock(fd, start, len, .unlock);
}

fn posixLock(fd: i32, start: i64, len: i64, how: enum { read, write, unlock }) bool {
    if (comptime on_mac) {
        var fl: std.c.Flock = std.mem.zeroes(std.c.Flock);
        fl.type = switch (how) {
            .read => std.c.F.RDLCK,
            .write => std.c.F.WRLCK,
            .unlock => std.c.F.UNLCK,
        };
        fl.whence = 0;
        fl.start = start;
        fl.len = len;
        return std.c.fcntl(fd, std.c.F.SETLK, &fl) != -1;
    } else if (comptime on_win) {
        unreachable;
    } else {
        var fl: linux.Flock = std.mem.zeroes(linux.Flock);
        fl.type = switch (how) {
            .read => linux.F.RDLCK,
            .write => linux.F.WRLCK,
            .unlock => linux.F.UNLCK,
        };
        fl.whence = 0;
        fl.start = start;
        fl.len = len;
        return linux.errno(linux.fcntl(fd, linux.F.SETLK, @intFromPtr(&fl))) == .SUCCESS;
    }
}

/// The lock protocol of SQLite: NONE, SHARED, RESERVED, PENDING, and
/// EXCLUSIVE. A request that another process blocks gives SQLITE_BUSY,
/// and SQLite tries again after its busy handler.
fn lock(f: *c.File, level: c_int) callconv(.c) c_int {
    const file = fileOf(f);
    if (file.level >= level) return c.OK;
    const fd = file.fd;
    if (level == c.LOCK_SHARED) {
        // A writer that holds the pending byte keeps new readers out.
        if (!take(fd, pending_byte, 1, .read)) return c.BUSY;
        const ok = take(fd, shared_first, shared_size, .read);
        release(fd, pending_byte, 1);
        if (!ok) return c.BUSY;
        file.held |= Held.shared;
        file.level = c.LOCK_SHARED;
        return c.OK;
    }
    if (level == c.LOCK_RESERVED) {
        if (!take(fd, reserved_byte, 1, .write)) return c.BUSY;
        file.held |= Held.reserved;
        file.level = c.LOCK_RESERVED;
        return c.OK;
    }
    // EXCLUSIVE, through PENDING.
    if (file.held & Held.pending == 0) {
        if (!take(fd, pending_byte, 1, .write)) return c.BUSY;
        file.held |= Held.pending;
        file.level = c.LOCK_PENDING;
    }
    if (comptime on_win) {
        // A lock of Windows does not change its kind: the shared lock
        // goes, and the exclusive one comes in its place, or the shared one
        // comes back.
        release(fd, shared_first, shared_size);
        if (!take(fd, shared_first, shared_size, .write)) {
            _ = take(fd, shared_first, shared_size, .read);
            return c.BUSY;
        }
    } else if (!take(fd, shared_first, shared_size, .write)) return c.BUSY;
    file.held |= Held.exclusive;
    file.level = c.LOCK_EXCLUSIVE;
    return c.OK;
}

fn unlock(f: *c.File, level: c_int) callconv(.c) c_int {
    const file = fileOf(f);
    if (file.level <= level) return c.OK;
    const fd = file.fd;
    var rc: c_int = c.OK;
    if (file.held & Held.exclusive != 0) {
        if (comptime on_win) {
            release(fd, shared_first, shared_size);
            if (level == c.LOCK_SHARED and !take(fd, shared_first, shared_size, .read)) {
                file.held &= ~Held.shared;
                rc = c.IOERR_RDLOCK;
            }
        } else if (level == c.LOCK_SHARED) {
            // fcntl changes the kind of the range in place.
            if (!take(fd, shared_first, shared_size, .read)) rc = c.IOERR_RDLOCK;
        }
        file.held &= ~Held.exclusive;
    }
    if (file.held & Held.pending != 0) {
        release(fd, pending_byte, 1);
        file.held &= ~Held.pending;
    }
    if (file.held & Held.reserved != 0) {
        release(fd, reserved_byte, 1);
        file.held &= ~Held.reserved;
    }
    if (level == c.LOCK_NONE and file.held & Held.shared != 0) {
        release(fd, shared_first, shared_size);
        file.held &= ~Held.shared;
    }
    file.level = level;
    return rc;
}

fn checkReservedLock(f: *c.File, out: *c_int) callconv(.c) c_int {
    const file = fileOf(f);
    if (file.level >= c.LOCK_RESERVED) {
        out.* = 1;
        return c.OK;
    }
    // A write lock of the reserved byte that succeeds shows that no other
    // process holds it.
    if (take(file.fd, reserved_byte, 1, .write)) {
        release(file.fd, reserved_byte, 1);
        out.* = 0;
    } else out.* = 1;
    return c.OK;
}

// ---- Windows ----

const HANDLE = ?*anyopaque;

fn winHandle(fd: i32) HANDLE {
    return @import("../sys_windows.zig").handleOf(fd);
}

const Overlapped = extern struct {
    internal: usize,
    internal_high: usize,
    offset: u32,
    offset_high: u32,
    event: ?*anyopaque,
};

const lockfile_fail_immediately: u32 = 0x1;
const lockfile_exclusive_lock: u32 = 0x2;

extern "kernel32" fn LockFileEx(h: HANDLE, flags: u32, reserved: u32, low: u32, high: u32, ov: *Overlapped) callconv(.winapi) i32;
extern "kernel32" fn UnlockFileEx(h: HANDLE, reserved: u32, low: u32, high: u32, ov: *Overlapped) callconv(.winapi) i32;
extern "kernel32" fn FlushFileBuffers(h: HANDLE) callconv(.winapi) i32;
extern "kernel32" fn Sleep(ms: u32) callconv(.winapi) void;
extern "kernel32" fn GetSystemTimePreciseAsFileTime(ft: *u64) callconv(.winapi) void;
