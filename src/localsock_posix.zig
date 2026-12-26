//! The Linux and macOS form of `localsock.zig`: a Unix socket.
//!
//! `Listener.open` binds the path, sets its mode to 0600, and listens; a
//! connect needs the right to write the file, so only the user connects.
//! Each end also reads the user id of its peer (SO_PEERCRED on Linux,
//! `getpeereid` on macOS): `accept` closes a client of another user, and
//! `connect` gives error.Unsafe for a socket of another user, before a
//! byte of the token goes out.
//! `poll` gives the timeouts. A write uses MSG_NOSIGNAL on Linux, and the
//! socket of macOS has SO_NOSIGPIPE (`sys.zig`), so a closed peer gives
//! an error and no signal.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const Error = @import("localsock.zig").Error;
const sys = @import("sys.zig");
const os = sys.os;
const darwin = builtin.os.tag.isDarwin();
const at_cwd: i32 = if (darwin) std.c.AT.FDCWD else std.os.linux.AT.FDCWD;
const Un = if (darwin) std.c.sockaddr.un else std.os.linux.sockaddr.un;

fn ok(rc: usize) bool {
    return os.errno(rc) == .SUCCESS;
}

fn z(buf: []u8, path: []const u8) Error![*:0]const u8 {
    if (path.len + 1 > buf.len) return error.TooLong;
    @memcpy(buf[0..path.len], path);
    buf[path.len] = 0;
    return buf[0..path.len :0].ptr;
}

fn addr(path: []const u8) Error!Un {
    var sa = std.mem.zeroes(Un);
    sa.family = os.AF.UNIX;
    if (comptime @hasField(Un, "len")) sa.len = @sizeOf(Un);
    if (path.len >= sa.path.len) return error.TooLong;
    @memcpy(sa.path[0..path.len], path);
    return sa;
}

pub const Listener = struct {
    fd: i32,
    /// A pipe that `wake` writes, so a wait in `accept` ends at once.
    wake_fds: [2]i32 = .{ -1, -1 },
    path: [256]u8 = undefined,
    path_len: usize = 0,

    /// Binds `path` with mode 0600 and listens. A socket file that a
    /// past process left at the path goes away first.
    pub fn open(path: []const u8) Error!Listener {
        const sa = try addr(path);
        var buf: [256]u8 = undefined;
        const p = try z(&buf, path);
        _ = os.unlinkat(at_cwd, p, 0);
        const rc = os.socket(os.AF.UNIX, os.SOCK.STREAM | os.SOCK.CLOEXEC, 0);
        if (!ok(rc)) return error.Failed;
        const fd: i32 = @intCast(rc);
        errdefer _ = os.close(fd);
        // The mask makes the file 0600 at its birth, so no other user can
        // connect before the chmod. The mask is of the process: the `ztcl` program
        // starts the service before the first script, with one thread.
        const old = umask(0o177);
        const bound = os.bind(fd, @ptrCast(&sa), @sizeOf(Un));
        _ = umask(old);
        if (!ok(bound)) return error.Failed;
        errdefer _ = os.unlinkat(at_cwd, p, 0);
        const mode_rc = if (darwin) os.fchmodat2(at_cwd, p, 0o600, 0) else os.fchmodat(at_cwd, p, 0o600);
        if (!ok(mode_rc)) return error.Failed;
        if (!ok(os.listen(fd, 8))) return error.Failed;
        var l: Listener = .{ .fd = fd, .path_len = path.len };
        if (!ok(os.pipe2(&l.wake_fds, .{ .CLOEXEC = true }))) return error.Failed;
        @memcpy(l.path[0..path.len], path);
        return l;
    }

    /// The next client, or null when none came in `ms` milliseconds.
    pub fn accept(l: *Listener, ms: i32) Error!?Conn {
        var pfd = [2]os.pollfd{
            .{ .fd = l.fd, .events = os.POLL.IN, .revents = 0 },
            .{ .fd = l.wake_fds[0], .events = os.POLL.IN, .revents = 0 },
        };
        const n = sys.calls.poll(&pfd, 2, ms);
        if (!ok(n) or n == 0 or pfd[1].revents != 0 or pfd[0].revents == 0) return null;
        var sa: os.sockaddr = undefined;
        var len: os.socklen_t = @sizeOf(os.sockaddr);
        const rc = os.accept4(l.fd, &sa, &len, os.SOCK.CLOEXEC);
        if (!ok(rc)) return null;
        const fd: i32 = @intCast(rc);
        // A client of another user gets no line of the service.
        if (peerUid(fd) != os.getuid()) {
            _ = os.close(fd);
            return null;
        }
        return .{ .fd = fd };
    }

    /// Ends a wait of `accept` in another thread, and each later one.
    pub fn wake(l: *Listener) void {
        const b = [1]u8{1};
        _ = os.write(l.wake_fds[1], &b, 1);
    }

    /// Closes the socket and removes its file.
    pub fn close(l: *Listener) void {
        _ = os.close(l.fd);
        _ = os.close(l.wake_fds[0]);
        _ = os.close(l.wake_fds[1]);
        var buf: [256]u8 = undefined;
        if (z(&buf, l.path[0..l.path_len])) |p| {
            _ = os.unlinkat(at_cwd, p, 0);
        } else |_| {}
    }
};

pub const Conn = struct {
    fd: i32,

    /// The bytes read, at most `buf.len`; 0 at the end.
    /// A reset is the end: a peer that closes a socket with bytes that
    /// it did not read sends a reset in place of the end of the stream.
    pub fn read(c: *Conn, buf: []u8) Error!usize {
        const rc = os.read(c.fd, buf.ptr, buf.len);
        if (!ok(rc)) return if (os.errno(rc) == .CONNRESET) 0 else error.Failed;
        return rc;
    }

    pub fn write(c: *Conn, bytes: []const u8) Error!usize {
        const flags: u32 = if (darwin) 0 else std.os.linux.MSG.NOSIGNAL;
        const rc = os.sendto(c.fd, bytes.ptr, bytes.len, flags, null, 0);
        if (!ok(rc) or rc == 0) return error.Failed;
        return rc;
    }

    /// True when a read does not block: data or the end came in `ms`.
    pub fn wait(c: *Conn, ms: i32) bool {
        var pfd = [1]os.pollfd{.{ .fd = c.fd, .events = os.POLL.IN, .revents = 0 }};
        const n = sys.calls.poll(&pfd, 1, ms);
        return ok(n) and n > 0;
    }

    pub fn close(c: *Conn) void {
        _ = os.close(c.fd);
    }
};

pub fn connect(path: []const u8) Error!Conn {
    const sa = try addr(path);
    const rc = os.socket(os.AF.UNIX, os.SOCK.STREAM | os.SOCK.CLOEXEC, 0);
    if (!ok(rc)) return error.Failed;
    const fd: i32 = @intCast(rc);
    errdefer _ = os.close(fd);
    if (!ok(os.connect(fd, @ptrCast(&sa), @sizeOf(Un)))) return error.Failed;
    // A socket of another user at the path gets no token.
    if (peerUid(fd) != os.getuid()) return error.Unsafe;
    return .{ .fd = fd };
}

extern "c" fn getpeereid(fd: c_int, uid: *u32, gid: *u32) c_int;

/// The user id of the peer of the socket `fd`, or null when the system
/// gives none.
fn peerUid(fd: i32) ?u32 {
    if (darwin) {
        var uid: u32 = 0;
        var gid: u32 = 0;
        if (getpeereid(fd, &uid, &gid) != 0) return null;
        return uid;
    }
    const linux = std.os.linux;
    // struct ucred: pid, uid, gid.
    var cred: [3]u32 = undefined;
    var len: linux.socklen_t = @sizeOf(@TypeOf(cred));
    if (!ok(linux.getsockopt(fd, linux.SOL.SOCKET, linux.SO.PEERCRED, @ptrCast(&cred), &len)) or len != @sizeOf(@TypeOf(cred))) return null;
    return cred[1];
}

fn umask(mode: u32) u32 {
    if (darwin) return @intCast(std.c.umask(@intCast(mode)));
    return @intCast(std.os.linux.syscall1(.umask, mode));
}

/// Makes the folder `dir` with mode 0700, or checks the one that is
/// there: a folder and no symlink, of the user, with mode 0700. Another
/// user can make the folder first in a shared temporary folder, so a
/// folder that fails the check is an error.
pub fn privateDir(dir: []const u8) Error!void {
    var buf: [256]u8 = undefined;
    _ = os.mkdirat(at_cwd, try z(&buf, dir), 0o700);
    return checkDir(dir);
}

/// Checks the folder `dir` and makes none: a folder and no symlink, of
/// the user, with mode 0700. A client checks the folder of a default
/// address before it reads the token there.
pub fn checkDir(dir: []const u8) Error!void {
    var buf: [256]u8 = undefined;
    const p = try z(&buf, dir);
    var mode: u32 = 0;
    var uid: u32 = 0;
    if (darwin) {
        var st: std.c.Stat = undefined;
        if (!ok(os.statAt(at_cwd, p, &st))) return error.Failed;
        mode = @intCast(st.mode);
        uid = st.uid;
    } else {
        const linux = std.os.linux;
        var sx: linux.Statx = undefined;
        if (!ok(linux.statx(at_cwd, p, linux.AT.SYMLINK_NOFOLLOW, .{ .TYPE = true, .MODE = true, .UID = true }, &sx))) return error.Failed;
        mode = sx.mode;
        uid = sx.uid;
    }
    if (mode & 0o170000 != 0o040000 or mode & 0o777 != 0o700 or uid != os.getuid()) return error.Unsafe;
}

/// Checks the file `path`: a regular file and no symlink, of the user,
/// with no write for the group or the others. The `ztcl` program reads its store
/// of answers only from such a file.
pub fn checkFile(path: []const u8) Error!void {
    var buf: [512]u8 = undefined;
    const p = try z(&buf, path);
    var mode: u32 = 0;
    var uid: u32 = 0;
    if (darwin) {
        var st: std.c.Stat = undefined;
        if (std.c.fstatat(at_cwd, p, &st, std.c.AT.SYMLINK_NOFOLLOW) != 0) return error.Failed;
        mode = @intCast(st.mode);
        uid = st.uid;
    } else {
        const linux = std.os.linux;
        var sx: linux.Statx = undefined;
        if (!ok(linux.statx(at_cwd, p, linux.AT.SYMLINK_NOFOLLOW, .{ .TYPE = true, .MODE = true, .UID = true }, &sx))) return error.Failed;
        mode = sx.mode;
        uid = sx.uid;
    }
    if (mode & 0o170000 != 0o100000 or mode & 0o022 != 0 or uid != os.getuid()) return error.Unsafe;
}

/// Makes `dir` with mode 0700 when it does not exist.
fn makeDir(dir: []const u8) void {
    var buf: [256]u8 = undefined;
    const p = z(&buf, dir) catch return;
    _ = os.mkdirat(at_cwd, p, 0o700);
}

/// Writes `bytes` to a new file `path` of mode 0600, in a folder
/// that it makes with mode 0700. A file at the path goes away first.
pub fn writeSecret(path: []const u8, bytes: []const u8) Error!void {
    if (std.fs.path.dirname(path)) |d| makeDir(d);
    var buf: [256]u8 = undefined;
    const p = try z(&buf, path);
    _ = os.unlinkat(at_cwd, p, 0);
    const rc = os.openat(at_cwd, p, .{ .ACCMODE = .WRONLY, .CREAT = true, .EXCL = true, .NOFOLLOW = true, .CLOEXEC = true }, 0o600);
    if (!ok(rc)) return error.Failed;
    const fd: i32 = @intCast(rc);
    defer _ = os.close(fd);
    var off: usize = 0;
    while (off < bytes.len) {
        const w = os.write(fd, bytes[off..].ptr, bytes.len - off);
        if (!ok(w) or w == 0) return error.Failed;
        off += w;
    }
}

/// Reads at most `buf.len` bytes of the file `path`.
pub fn readSecret(path: []const u8, buf: []u8) Error![]u8 {
    var pb: [256]u8 = undefined;
    const p = try z(&pb, path);
    const rc = os.openat(at_cwd, p, .{ .ACCMODE = .RDONLY, .NOFOLLOW = true, .CLOEXEC = true }, 0);
    if (!ok(rc)) return error.Failed;
    const fd: i32 = @intCast(rc);
    defer _ = os.close(fd);
    var n: usize = 0;
    while (n < buf.len) {
        const r = os.read(fd, buf[n..].ptr, buf.len - n);
        if (!ok(r)) return error.Failed;
        if (r == 0) break;
        n += r;
    }
    return buf[0..n];
}

/// The id of the process.
pub fn pid() u32 {
    return @intCast(os.getpid());
}

/// Removes the file `path`; a missing file is no error.
pub fn remove(path: []const u8) void {
    var buf: [256]u8 = undefined;
    const p = z(&buf, path) catch return;
    _ = os.unlinkat(at_cwd, p, 0);
}
