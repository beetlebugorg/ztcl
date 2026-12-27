//! The platform interface of the event loop, `socket`, and `exec`.
//!
//! Each function here is one small host operation on a descriptor. The
//! callers (`event.zig`, `sock.zig`, `proc.zig`, `chan.zig`) have no
//! other platform code. This file has the Linux form, with direct
//! system calls, and the macOS form, with the same names over libc
//! (`darwin`). `sys_windows.zig` has the Windows form. A port to another
//! system writes these functions again with the same contracts and sets
//! `supported`.
//!
//! A descriptor of the file system in memory (`memfs.zig`, from
//! `memfs.fd_base`) goes to that file on each system first.
//!
//! The rules of a port:
//! - `resolve` is the only name lookup. `listenAt` and `connectTo` get
//!   an address as bytes. `sock.zig` checks each address against the
//!   network policy of the embedder before the call, and it checks the
//!   address of each connection again after the call.
//! - Each descriptor closes on exec.
//! - A call that the system interrupts runs again.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
pub const os = if (builtin.os.tag.isDarwin()) darwin else std.os.linux;
/// open, poll, and the other calls whose old forms Android refuses on
/// x86_64: the forms that every Linux has (`linux_calls.zig`).
pub const calls = if (builtin.os.tag.isDarwin()) darwin else @import("linux_calls.zig");

/// The largest page of the system, for `std_options.page_size_max` of
/// each root: null keeps the value of std. std has 4 KiB for x86-64, and
/// x86-64 Android can run with pages of 16 KiB, as in the 16 KiB images
/// of the emulator.
pub const page_size_max: ?usize = if (builtin.abi.isAndroid() and builtin.cpu.arch == .x86_64) 16 << 10 else null;

/// The alternate signal stack of each thread, for
/// `std_options.signal_stack_size` of each native root. std keeps it in
/// thread-local storage, and each new thread fills that storage with
/// zeros, so 256 KiB of it is memory of each thread (ztcl#1276). Only
/// the segfault handler of std uses it, and a build with no runtime
/// safety (ReleaseFast) has no such handler: there it is null. Debug
/// and ReleaseSafe keep the size of std, for the stack trace of a crash.
/// The stack of a small helper thread (a DNS job, the observe service,
/// a pipe of a guest). glibc puts the static TLS of the program on the
/// stack of each thread, and `pthread_create` fails when it does not
/// fit: the TLS of a Debug runner with libc (`-Dgpu`, `-Dcext`) is about
/// 270 KB.
pub const small_stack: usize = if (@import("builtin").link_libc) 2 << 20 else 256 << 10;

/// The limit of `Interp.max_native` in a worker of a browser, whose stack is
/// smaller than the one of a page (`wasm.zig`).
pub const web_worker_native: usize = 768 << 10;

pub const signal_stack_size: ?u64 = if (std.debug.default_enable_segfault_handler) 1 << 18 else null;

/// The calls of this file on macOS, in the shape of `std.os.linux`: a
/// result is a `usize`, and `errno` reads an error from it. macOS has no
/// SOCK_CLOEXEC, accept4, or MSG_NOSIGNAL, so `socket` and `accept4` set
/// FD_CLOEXEC and SO_NOSIGPIPE on each new socket right after the call.
const darwin = struct {
    const c = std.c;
    pub const E = c.E;
    pub const F = c.F;
    pub const O = c.O;
    pub const SIG = c.SIG;
    pub const Sigaction = c.Sigaction;
    pub const sigset_t = c.sigset_t;
    pub const POLL = c.POLL;
    pub const pollfd = c.pollfd;
    pub const AF = c.AF;
    pub const SOCK = struct {
        pub const STREAM = c.SOCK.STREAM;
        pub const DGRAM = c.SOCK.DGRAM;
        pub const CLOEXEC = 0;
    };
    pub const IPPROTO = c.IPPROTO;
    pub const IPV6 = struct {
        pub const V6ONLY = 27;
    };
    pub const SOL = c.SOL;
    pub const SO = c.SO;
    pub const sockaddr = c.sockaddr;
    pub const socklen_t = c.socklen_t;

    /// A count of bytes for one call: the system refuses more than 2 GiB.
    const max_io = std.math.maxInt(i32);

    fn ret(r: anytype) usize {
        if (r == -1) return @bitCast(-@as(isize, c._errno().*));
        return @intCast(r);
    }

    pub fn errno(rc: usize) E {
        const s: isize = @bitCast(rc);
        return if (s < 0 and s > -4096) @fromBackingInt(@intCast(-s)) else .SUCCESS;
    }

    pub fn read(fd: i32, buf: [*]u8, n: usize) usize {
        return ret(c.read(fd, buf, @min(n, max_io)));
    }

    pub fn write(fd: i32, buf: [*]const u8, n: usize) usize {
        return ret(c.write(fd, buf, @min(n, max_io)));
    }

    pub const MSG = c.MSG;
    pub const iovec_const = std.posix.iovec_const;

    pub fn recvfrom(fd: i32, buf: [*]u8, n: usize, flags: u32, addr: ?*c.sockaddr, alen: ?*c.socklen_t) usize {
        return ret(c.recvfrom(fd, buf, @min(n, max_io), flags, addr, alen));
    }

    pub fn sendto(fd: i32, buf: [*]const u8, n: usize, flags: u32, addr: ?*const c.sockaddr, alen: c.socklen_t) usize {
        return ret(c.sendto(fd, buf, @min(n, max_io), flags, addr, alen));
    }

    pub fn writev(fd: i32, iov: [*]const iovec_const, count: usize) usize {
        return ret(c.writev(fd, iov, @intCast(count)));
    }

    pub fn close(fd: i32) usize {
        return ret(c.close(fd));
    }

    pub fn fsync(fd: i32) usize {
        return ret(c.fsync(fd));
    }

    pub fn open(path: [*:0]const u8, flags: O, mode: c.mode_t) usize {
        return ret(c.open(path, flags, mode));
    }

    pub const AT = struct {
        pub const FDCWD = -2;
        pub const SYMLINK_NOFOLLOW: c_int = 0x20;
        pub const REMOVEDIR: u32 = 0x80;
    };

    pub fn openat(dir: i32, path: [*:0]const u8, flags: O, mode: c.mode_t) usize {
        return ret(c.openat(dir, path, flags, @as(c_uint, mode)));
    }

    pub fn unlinkat(dir: i32, path: [*:0]const u8, flags: anytype) usize {
        return ret(c.unlinkat(dir, path, @intCast(flags)));
    }

    pub fn mkdirat(dir: i32, path: [*:0]const u8, mode: c.mode_t) usize {
        return ret(c.mkdirat(dir, path, mode));
    }

    pub fn renameat(from: i32, old: [*:0]const u8, to: i32, new: [*:0]const u8) usize {
        return ret(c.renameat(from, old, to, new));
    }

    pub fn fchmod(fd: i32, mode: c.mode_t) usize {
        return ret(c.fchmod(fd, mode));
    }

    pub fn symlinkat(target: [*:0]const u8, dir: i32, path: [*:0]const u8) usize {
        return ret(c.symlinkat(target, dir, path));
    }

    pub fn linkat(from: i32, old: [*:0]const u8, to: i32, new: [*:0]const u8, flags: u32) usize {
        return ret(c.linkat(from, old, to, new, @intCast(flags)));
    }

    pub fn readlinkat(dir: i32, path: [*:0]const u8, buf: [*]u8, n: usize) usize {
        return ret(c.readlinkat(dir, path, buf, n));
    }

    pub fn utimensat(dir: i32, path: [*:0]const u8, times: *const [2]timespec, flags: u32) usize {
        return ret(c.utimensat(dir, path, times, flags));
    }

    /// `fchmodat` with flags, such as `AT.SYMLINK_NOFOLLOW`.
    pub fn fchmodat2(dir: i32, path: [*:0]const u8, mode: c.mode_t, flags: u32) usize {
        return ret(c.fchmodat(dir, path, mode, @intCast(flags)));
    }

    pub fn fchownat(dir: i32, path: [*:0]const u8, uid: c.uid_t, gid: c.gid_t, flags: u32) usize {
        return ret(c.fchownat(dir, path, uid, gid, @intCast(flags)));
    }

    pub fn getuid() u32 {
        return c.getuid();
    }

    pub fn geteuid() u32 {
        return c.geteuid();
    }

    // `std.c` links the forms with 64-bit inodes on x86-64 macOS
    // (`fstat$INODE64` and the others), which have the layout of `c.Stat`
    // and `c.dirent`. The plain names there have the old layout.

    /// The data of a name in a folder, with no symlink followed.
    pub fn statAt(dir: i32, path: [*:0]const u8, st: *c.Stat) usize {
        return ret(c.fstatat(dir, path, st, @intCast(AT.SYMLINK_NOFOLLOW)));
    }

    /// The data of a name in a folder, or of the target of a symlink
    /// with that name, as `stat` gives it.
    pub fn statAtFollow(dir: i32, path: [*:0]const u8, st: *c.Stat) usize {
        return ret(c.fstatat(dir, path, st, 0));
    }

    pub fn statFd(fd: i32, st: *c.Stat) usize {
        return ret(c.fstat(fd, st));
    }

    /// `fdopendir` of the form that `readdir` of `std.c` reads.
    pub fn openDir(fd: i32) ?*c.DIR {
        if (comptime builtin.cpu.arch == .x86_64) return @"fdopendir$INODE64"(fd);
        return c.fdopendir(fd);
    }
    extern "c" fn @"fdopendir$INODE64"(fd: c_int) ?*c.DIR;

    pub fn nextName(dir: *c.DIR) ?[]const u8 {
        const d = c.readdir(dir) orelse return null;
        return d.name[0..d.namlen];
    }

    pub const W = c.W;
    pub const timespec = c.timespec;

    pub fn clock_gettime(id: c.clockid_t, ts: *timespec) usize {
        return ret(c.clock_gettime(id, ts));
    }

    pub fn access(path: [*:0]const u8, mode: u32) usize {
        return ret(c.access(path, mode));
    }

    pub fn setpgid(pid: i32, pgid: i32) usize {
        return ret(c.setpgid(pid, pgid));
    }

    pub fn getpid() i32 {
        return c.getpid();
    }

    pub fn kill(pid: i32, sig: SIG) usize {
        return ret(c.kill(pid, sig));
    }

    pub const rusage = c.rusage;

    pub fn wait4(pid: i32, status: *i32, options: anytype, usage: ?*rusage) usize {
        return ret(c.wait4(pid, @ptrCast(status), @intCast(options), usage));
    }

    /// macOS has no pipe2. Each spawn closes all other descriptors
    /// (POSIX_SPAWN_CLOEXEC_DEFAULT), so the gap before FD_CLOEXEC leaks
    /// no descriptor to a program of `exec`.
    pub fn pipe2(fds: *[2]i32, _: O) usize {
        const rc = c.pipe(fds);
        if (rc == 0) {
            _ = c.fcntl(fds[0], c.F.SETFD, @as(c_int, c.FD_CLOEXEC));
            _ = c.fcntl(fds[1], c.F.SETFD, @as(c_int, c.FD_CLOEXEC));
        }
        return ret(rc);
    }

    /// macOS has no dup3: dup2 puts the old file on the new number in
    /// one step too, and any flag turns on close-on-exec after it.
    pub fn dup3(old: i32, new: i32, flags: u32) usize {
        const rc = c.dup2(old, new);
        if (rc >= 0 and flags != 0) _ = c.fcntl(new, c.F.SETFD, @as(c_int, c.FD_CLOEXEC));
        return ret(rc);
    }

    pub fn fcntl(fd: i32, cmd: anytype, arg: usize) usize {
        return ret(c.fcntl(fd, @as(c_int, @intCast(cmd)), @as(c_int, @truncate(@as(isize, @bitCast(arg))))));
    }

    pub fn sigaction(sig: anytype, act: *const Sigaction, old: ?*Sigaction) usize {
        return ret(c.sigaction(sig, act, old));
    }

    pub fn poll(fds: [*]pollfd, n: usize, timeout: i32) usize {
        return ret(c.poll(fds, @intCast(n), timeout));
    }

    fn guard(fd: i32) void {
        _ = c.fcntl(fd, c.F.SETFD, @as(c_int, c.FD_CLOEXEC));
        const one: c_int = 1;
        _ = c.setsockopt(fd, c.SOL.SOCKET, c.SO.NOSIGPIPE, &one, @sizeOf(c_int));
    }

    pub fn socket(family: u32, kind: u32, proto: u32) usize {
        const rc = c.socket(family, kind, proto);
        if (rc >= 0) guard(rc);
        return ret(rc);
    }

    pub fn accept4(fd: i32, addr: *sockaddr, len: *socklen_t, _: u32) usize {
        const rc = c.accept(fd, addr, len);
        if (rc >= 0) {
            guard(rc);
            // A BSD socket gets O_NONBLOCK from its listener, and a Linux
            // socket does not. A new connection blocks on both.
            const fl = c.fcntl(rc, c.F.GETFL, @as(c_int, 0));
            const bit: u32 = @bitCast(O{ .NONBLOCK = true });
            if (fl >= 0) _ = c.fcntl(rc, c.F.SETFL, @as(c_int, @bitCast(@as(u32, @bitCast(fl)) & ~bit)));
        }
        return ret(rc);
    }

    pub fn setsockopt(fd: i32, level: anytype, opt: anytype, val: [*]const u8, len: socklen_t) usize {
        return ret(c.setsockopt(fd, @intCast(level), @intCast(opt), val, len));
    }

    pub fn getsockopt(fd: i32, level: anytype, opt: anytype, val: [*]u8, len: *socklen_t) usize {
        return ret(c.getsockopt(fd, @intCast(level), @intCast(opt), val, len));
    }

    pub fn bind(fd: i32, addr: *const sockaddr, len: socklen_t) usize {
        return ret(c.bind(fd, addr, len));
    }

    pub fn listen(fd: i32, backlog: u31) usize {
        return ret(c.listen(fd, backlog));
    }

    pub fn connect(fd: i32, addr: *const sockaddr, len: socklen_t) usize {
        return ret(c.connect(fd, addr, len));
    }

    pub fn getsockname(fd: i32, addr: *sockaddr, len: *socklen_t) usize {
        return ret(c.getsockname(fd, addr, len));
    }

    pub fn getpeername(fd: i32, addr: *sockaddr, len: *socklen_t) usize {
        return ret(c.getpeername(fd, addr, len));
    }

    pub fn shutdown(fd: i32, how: i32) usize {
        return ret(c.shutdown(fd, how));
    }

    pub fn lseek(fd: i32, off: i64, whence: u8) usize {
        return ret(c.lseek(fd, off, whence));
    }

    pub fn ftruncate(fd: i32, len: i64) usize {
        return ret(c.ftruncate(fd, len));
    }
};

const is_win = builtin.os.tag == .windows;
const on_mac = builtin.os.tag.isDarwin();
/// The Windows form, on x86_64 and ARM64.
pub const win = @import("sys_windows.zig");
/// The WASI form: preview 1 (`sys_wasi.zig`), or WASI 0.3.2
/// (`sys_wasi3.zig`) when the root file of the program declares
/// `ztcl_wasi_p3`, as `src/cli/wasi_run.zig` does.
const is_wasi = builtin.os.tag == .wasi;
/// A system with no files and no sockets of its own: only the
/// descriptors of `memfs.zig` work, and each other call fails.
const is_free = builtin.os.tag == .freestanding;
const is_mac = builtin.os.tag == .macos;
/// TclOS on the Pi: freestanding on aarch64. Its embedder gives the
/// network through `network_service` (the TCP of the board).
pub const network_service_build = is_free and builtin.cpu.arch == .aarch64;

/// The network of a freestanding embedder, which sets it before the
/// first interpreter. The descriptors of the network are those for
/// which `owns` is true. `resolve` writes at most `out.len` addresses.
pub const NetworkService = struct {
    owns: *const fn (fd: Fd) bool,
    read: *const fn (fd: Fd, buf: []u8) IoResult,
    write: *const fn (fd: Fd, buf: []const u8) IoResult,
    close: *const fn (fd: Fd) void,
    poll: *const fn (wants: []Want, timeout_ms: i32) void,
    connectTo: *const fn (addr: Addr, wait: bool) SockResult,
    connectError: *const fn (fd: Fd) ?Fail,
    resolve: *const fn (host: []const u8, out: []Addr) usize,
    /// The address of the peer of a connected socket. The policy checks
    /// it after each connection (`sock.zig`).
    peerName: *const fn (fd: Fd) ?Addr,
};

pub var network_service: ?*const NetworkService = null;

/// True when FD is a socket of the network table of the embedder.
pub fn isNetworkService(fd: Fd) bool {
    return networkService(fd) != null;
}

fn networkService(fd: Fd) ?*const NetworkService {
    const n = network_service orelse return null;
    return if (n.owns(fd)) n else null;
}
pub const wasi_p3 = is_wasi and @hasDecl(@import("root"), "ztcl_wasi_p3");
const wasi = if (wasi_p3) @import("sys_wasi3.zig") else @import("sys_wasi.zig");
/// The host part of WASI 0.3.2 for `src/cli/wasi_run.zig`.
pub const wasi3 = if (wasi_p3) wasi else struct {};
pub const supported = builtin.os.tag == .linux or is_win or on_mac or is_wasi;
/// The targets with the channel commands: the targets of `supported`,
/// and wasm32-freestanding with `-Dmemfs=true`, with the files of
/// `memfs.zig` only.
/// `-Ddrop=channels` leaves them out.
pub const channels = @import("features.zig").on("channels") and (supported or (is_free and (memfs_on or cext_wasm)) or network_service_build);
/// `-Dcext-wasm=true`: the WebAssembly library that loads C packages,
/// whose channels are channels of ztcl with the driver of a package
/// (#2445).
pub const cext_wasm = blk: {
    const o = @import("build_options");
    break :blk is_free and @hasDecl(o, "cext") and o.cext;
};
/// `-Dmemfs=true` of build.zig.
pub const memfs_on = blk: {
    const o = @import("build_options");
    break :blk @hasDecl(o, "memfs") and o.memfs;
};

/// A standard file of the process for a writer or a reader of `std.Io`.
/// On Windows, a file with an overlapped handle has `nonblocking` true, so
/// `std.Io` waits for the end of each write and each read.
pub fn stdFile(f: std.Io.File) std.Io.File {
    if (comptime is_win) return win.stdFile(f);
    return f;
}

pub const Fd = i32;

/// A host error number. Each port sets its own type.
/// A system with no file system of its own, such as wasm32-freestanding,
/// has the names of WASI for the errors of `memfs.zig`.
pub const Errno = if (builtin.os.tag == .linux or on_mac) os.E else if (is_win) win.E else if (is_wasi) wasi.E else std.os.wasi.errno_t;

const memfs = @import("memfs.zig");

/// How to open a file. `fsroot.zig` maps these flags to the system.
pub const OpenFlags = struct {
    access: enum { read, write, read_write } = .read,
    create: bool = false,
    exclusive: bool = false,
    truncate: bool = false,
    append: bool = false,
    directory: bool = false,
    /// A descriptor for path operations, with no access to the data.
    path_only: bool = false,
    /// O_NONBLOCK: the open itself does not wait, as for a reader of a
    /// named pipe with no writer (the NONBLOCK word of `open`).
    nonblock: bool = false,
};

/// A host error, as the POSIX name and the text of Tcl.
pub const Fail = struct { name: []const u8, text: []const u8 };

/// The text of `f` at the Tcl level of an interp: Tcl 9 names EISDIR
/// "is a directory", and Tcl 8.6 "illegal operation on a directory".
pub fn atLevel(f: Fail, tcl9: bool) Fail {
    if (tcl9 and std.mem.eql(u8, f.name, "EISDIR")) return .{ .name = f.name, .text = isdir_text9 };
    return f;
}

pub const isdir_text9 = "is a directory";

pub fn failOf(e: Errno) Fail {
    if (comptime is_win) return win.failOf(e);
    return switch (e) {
        .NOENT => .{ .name = "ENOENT", .text = "no such file or directory" },
        .ACCES, .PERM => .{ .name = "EACCES", .text = "permission denied" },
        .CONNREFUSED => .{ .name = "ECONNREFUSED", .text = "connection refused" },
        .ADDRINUSE => .{ .name = "EADDRINUSE", .text = "address already in use" },
        .ADDRNOTAVAIL => .{ .name = "EADDRNOTAVAIL", .text = "can't assign requested address" },
        .CONNRESET => .{ .name = "ECONNRESET", .text = "connection reset by peer" },
        .PIPE => .{ .name = "EPIPE", .text = "broken pipe" },
        .NOTCONN => .{ .name = "ENOTCONN", .text = "socket is not connected" },
        .TIMEDOUT => .{ .name = "ETIMEDOUT", .text = "connection timed out" },
        .AGAIN => .{ .name = "EAGAIN", .text = "resource temporarily unavailable" },
        .INVAL => .{ .name = "EINVAL", .text = "invalid argument" },
        .BADF => .{ .name = "EBADF", .text = "bad file number" },
        .NOEXEC => .{ .name = "ENOEXEC", .text = "exec format error" },
        .ISDIR => .{ .name = "EISDIR", .text = "illegal operation on a directory" },
        .NOTDIR => .{ .name = "ENOTDIR", .text = "not a directory" },
        .MFILE, .NFILE => .{ .name = "EMFILE", .text = "too many open files" },
        .NOMEM => .{ .name = "ENOMEM", .text = "not enough memory" },
        else => rareFail(e),
    };
}

/// The errors that not each system has in its list.
fn rareFail(e: Errno) Fail {
    const rare = [_]struct { []const u8, Fail }{
        // Linux has one number for both, and Tcl names it ENOTSUP.
        .{ if (@hasField(Errno, "NOTSUP")) "NOTSUP" else "OPNOTSUPP", .{ .name = "ENOTSUP", .text = "operation not supported" } },
        .{ "OPNOTSUPP", .{ .name = "EOPNOTSUPP", .text = "operation not supported on socket" } },
        .{ "NOTTY", .{ .name = "ENOTTY", .text = "inappropriate ioctl for device" } },
        .{ "STALE", .{ .name = "ESTALE", .text = "stale file handle" } },
        .{ "NOSPC", .{ .name = "ENOSPC", .text = "no space left on device" } },
        .{ "DQUOT", .{ .name = "EDQUOT", .text = "disk quota exceeded" } },
        .{ "FBIG", .{ .name = "EFBIG", .text = "file too large" } },
        .{ "ROFS", .{ .name = "EROFS", .text = "read-only file system" } },
        .{ "NETUNREACH", .{ .name = "ENETUNREACH", .text = "network is unreachable" } },
        .{ "HOSTUNREACH", .{ .name = "EHOSTUNREACH", .text = "host is unreachable" } },
    };
    inline for (rare) |r| if (comptime @hasField(Errno, r[0])) if (e == @field(Errno, r[0])) return r[1];
    return .{ .name = "EIO", .text = "I/O error" };
}

pub const IoResult = union(enum) {
    /// The count of bytes. A read of 0 bytes is the end of the data.
    n: usize,
    /// The descriptor is not blocking and has no data or no room.
    again,
    err: Fail,
};

pub fn read(fd: Fd, buf: []u8) IoResult {
    if (memfs.isMem(fd)) return memfs.read(fd, buf);
    if (comptime network_service_build) if (networkService(fd)) |n| return n.read(fd, buf);
    if (comptime is_free) return .{ .err = .{ .name = "ENOSYS", .text = "function not implemented" } };
    if (comptime is_win) return win.read(fd, buf);
    if (comptime is_wasi) return wasi.read(fd, buf);
    while (true) {
        const rc = os.read(fd, buf.ptr, buf.len);
        switch (os.errno(rc)) {
            .SUCCESS => return .{ .n = rc },
            .INTR => continue,
            .AGAIN => return .again,
            // The end of a closed connection reads as the end of data.
            .CONNRESET => return .{ .err = failOf(.CONNRESET) },
            else => |e| return .{ .err = failOf(e) },
        }
    }
}

pub const FileRead = union(enum) { n: usize, err: Errno };

/// Reads a file for a caller that reports the host error itself. A
/// read of 0 bytes is the end of the file.
pub fn readFile(fd: Fd, buf: []u8) FileRead {
    if (memfs.isMem(fd)) return memfs.readFile(fd, buf);
    if (comptime is_free) return .{ .err = .NOSYS };
    if (comptime is_win) return win.readFile(fd, buf);
    if (comptime is_wasi) return wasi.readFile(fd, buf);
    while (true) {
        const rc = os.read(fd, buf.ptr, buf.len);
        switch (os.errno(rc)) {
            .SUCCESS => return .{ .n = rc },
            .INTR => continue,
            else => |e| return .{ .err = e },
        }
    }
}

/// Writes a file for a caller that reports the host error itself.
pub fn writeFile(fd: Fd, buf: []const u8) FileRead {
    if (memfs.isMem(fd)) return memfs.writeFile(fd, buf);
    // The library of the VBS enclave has the target UEFI.
    if (comptime is_free or builtin.os.tag == .uefi) return .{ .err = .NOSYS };
    if (comptime is_win) return win.writeFile(fd, buf);
    if (comptime is_wasi) return wasi.writeFile(fd, buf);
    if (comptime !supported) return .{ .err = .NOSYS };
    while (true) {
        const rc = os.write(fd, buf.ptr, buf.len);
        switch (os.errno(rc)) {
            .SUCCESS => return .{ .n = rc },
            .INTR => continue,
            else => |e| return .{ .err = e },
        }
    }
}

pub fn write(fd: Fd, buf: []const u8) IoResult {
    if (memfs.isMem(fd)) return memfs.write(fd, buf);
    if (comptime network_service_build) if (networkService(fd)) |n| return n.write(fd, buf);
    if (comptime is_free) return .{ .err = .{ .name = "ENOSYS", .text = "function not implemented" } };
    if (comptime is_win) return win.write(fd, buf);
    if (comptime is_wasi) return wasi.write(fd, buf);
    while (true) {
        // MSG_NOSIGNAL is not possible on a pipe, so SIGPIPE is ignored
        // by `ignorePipeSignal` at the start of a `ztcl` program.
        const rc = os.write(fd, buf.ptr, buf.len);
        switch (os.errno(rc)) {
            .SUCCESS => return .{ .n = rc },
            .INTR => continue,
            .AGAIN => return .again,
            else => |e| return .{ .err = failOf(e) },
        }
    }
}

pub fn close(fd: Fd) void {
    if (memfs.isMem(fd)) return memfs.close(fd);
    if (comptime network_service_build) if (networkService(fd)) |n| return n.close(fd);
    if (comptime is_free) return;
    if (comptime is_win) return win.close(fd);
    if (comptime is_wasi) return wasi.close(fd);
    _ = os.close(fd);
}

/// Flushes the data and the metadata of a file to the disk. macOS uses
/// `F_FULLFSYNC`, and Windows uses `FlushFileBuffers`. Gives the error
/// of a failure.
pub fn syncFile(fd: Fd) ?Errno {
    if (memfs.isMem(fd)) return memfs.sync(fd);
    if (comptime is_free) return .NOSYS;
    if (comptime is_win) return win.sync(fd);
    if (comptime is_wasi) return wasi.sync(fd);
    while (true) {
        const rc = if (comptime on_mac) os.fcntl(fd, os.F.FULLFSYNC, 0) else os.fsync(fd);
        const e = os.errno(rc);
        if (e == .INTR) continue;
        return if (e == .SUCCESS) null else e;
    }
}

/// Flushes the data and the metadata of a folder to the disk. Gives the
/// error of a failure.
pub fn syncDir(fd: Fd) ?Errno {
    if (comptime is_free) return .NOSYS;
    if (comptime is_win) return win.sync(fd);
    if (comptime is_wasi) return wasi.sync(fd);
    while (true) {
        const e = os.errno(os.fsync(fd));
        if (e == .INTR) continue;
        return if (e == .SUCCESS) null else e;
    }
}

/// A pipe for `chan pipe`: the read end, then the write end. Null on
/// Windows and WASI, and when the system has no free descriptor.
pub fn pipe() ?[2]Fd {
    if (comptime is_free) return null;
    if (comptime is_win) return win.pipe();
    if (comptime is_wasi) return null;
    var fds: [2]i32 = undefined;
    if (os.errno(os.pipe2(&fds, .{ .CLOEXEC = true })) != .SUCCESS) return null;
    return fds;
}

pub fn setBlocking(fd: Fd, on: bool) void {
    if (memfs.isMem(fd)) return;
    if (comptime is_free) return;
    if (comptime is_win) return win.setBlocking(fd, on);
    if (comptime is_wasi) return wasi.setBlocking(fd, on);
    const fl = os.fcntl(fd, os.F.GETFL, 0);
    if (os.errno(fl) != .SUCCESS) return;
    const bit: usize = @as(u32, @bitCast(os.O{ .NONBLOCK = true }));
    _ = os.fcntl(fd, os.F.SETFL, if (on) fl & ~bit else fl | bit);
}

/// A write to a closed pipe or socket gives an error and no signal.
pub fn ignorePipeSignal() void {
    if (comptime is_free) return;
    // Windows and WASI have no SIGPIPE.
    if (comptime is_win or is_wasi) return;
    var act: os.Sigaction = .{ .handler = .{ .handler = os.SIG.IGN }, .mask = std.mem.zeroes(os.sigset_t), .flags = 0 };
    _ = os.sigaction(os.SIG.PIPE, &act, null);
}

/// A child of `exec` gets the signal of a program that the host started:
/// a write to a closed pipe ends it, as in tclsh.
pub fn resetPipeSignal() void {
    if (comptime is_free) return;
    // Windows and WASI have no SIGPIPE.
    if (comptime is_win or is_wasi) return;
    var act: os.Sigaction = .{ .handler = .{ .handler = os.SIG.DFL }, .mask = std.mem.zeroes(os.sigset_t), .flags = 0 };
    _ = os.sigaction(os.SIG.PIPE, &act, null);
}

/// The same for a child that macOS starts with `posix_spawn`: the signal
/// goes into `attr`, and `flags` of the caller needs `spawn_setsigdef`.
pub fn resetPipeSignalIn(attr: *std.c.posix_spawnattr_t) bool {
    if (comptime !is_mac) return true;
    var set: std.c.sigset_t = std.mem.zeroes(std.c.sigset_t);
    _ = std.c.sigaddset(&set, .PIPE);
    return posix_spawnattr_setsigdefault(attr, &set) == 0;
}

/// POSIX_SPAWN_SETSIGDEF of `sys/spawn.h`.
pub const spawn_setsigdef: c_short = 0x0004;
extern "c" fn posix_spawnattr_setsigdefault(attr: *std.c.posix_spawnattr_t, set: *const std.c.sigset_t) c_int;

pub const Want = struct {
    fd: Fd,
    read: bool = false,
    write: bool = false,
    /// The answers of `poll`.
    can_read: bool = false,
    can_write: bool = false,
};

/// Waits until a descriptor is ready or the time ends. A negative time
/// has no end. An error or a closed peer counts as ready, so the
/// next read or write reports it.
pub fn poll(a: std.mem.Allocator, wants: []Want, timeout_ms: i32) void {
    // A descriptor of `memfs.zig` is always ready, so the others get a
    // poll with no wait.
    var mem: usize = 0;
    for (wants) |*w| if (memfs.isMem(w.fd)) {
        w.can_read = w.read;
        w.can_write = w.write;
        mem += 1;
    };
    if (mem == 0) return pollHost(a, wants, timeout_ms);
    if (mem == wants.len) return;
    const rest = a.alloc(Want, wants.len - mem) catch return;
    defer a.free(rest);
    var i: usize = 0;
    for (wants) |w| if (!memfs.isMem(w.fd)) {
        rest[i] = w;
        i += 1;
    };
    pollHost(a, rest, 0);
    i = 0;
    for (wants) |*w| if (!memfs.isMem(w.fd)) {
        w.* = rest[i];
        i += 1;
    };
}

fn pollHost(a: std.mem.Allocator, wants: []Want, timeout_ms: i32) void {
    if (comptime network_service_build) if (network_service) |n| return n.poll(wants, timeout_ms);
    if (comptime is_free) return;
    if (comptime is_win) return win.poll(a, wants, timeout_ms);
    if (comptime is_wasi) return wasi.poll(a, wants, timeout_ms);
    if (comptime !supported) return;
    const fds = a.alloc(os.pollfd, wants.len) catch return;
    defer a.free(fds);
    for (wants, fds) |w, *p| {
        var ev: i16 = 0;
        if (w.read) ev |= os.POLL.IN;
        if (w.write) ev |= os.POLL.OUT;
        p.* = .{ .fd = w.fd, .events = ev, .revents = 0 };
    }
    const rc = calls.poll(fds.ptr, fds.len, timeout_ms);
    if (os.errno(rc) != .SUCCESS) return;
    for (wants, fds) |*w, p| {
        const bad = p.revents & (os.POLL.ERR | os.POLL.HUP | os.POLL.NVAL) != 0;
        w.can_read = w.read and (p.revents & os.POLL.IN != 0 or bad);
        w.can_write = w.write and (p.revents & os.POLL.OUT != 0 or bad);
    }
}

// ---- Sockets ----

/// An IP address and a port. An IPv4 address uses the first 4 bytes.
pub const Addr = struct {
    v6: bool = false,
    bytes: [16]u8 = @splat(0),
    port: u16 = 0,
};

/// The older name of `Addr`.
pub const Name = Addr;

const Sock = extern union { any: os.sockaddr, in: os.sockaddr.in, in6: os.sockaddr.in6 };

fn toSock(addr: Addr) struct { Sock, os.socklen_t } {
    var a: Sock = undefined;
    if (addr.v6) {
        a.in6 = .{ .port = std.mem.nativeToBig(u16, addr.port), .flowinfo = 0, .addr = addr.bytes, .scope_id = 0 };
        return .{ a, @sizeOf(os.sockaddr.in6) };
    }
    a.in = .{ .port = std.mem.nativeToBig(u16, addr.port), .addr = @bitCast(addr.bytes[0..4].*) };
    return .{ a, @sizeOf(os.sockaddr.in) };
}

fn nameOf(a: *const Sock) Addr {
    var n: Addr = .{};
    if (a.any.family == os.AF.INET6) {
        n.v6 = true;
        n.bytes = a.in6.addr;
        n.port = std.mem.bigToNative(u16, a.in6.port);
    } else {
        @memcpy(n.bytes[0..4], std.mem.asBytes(&a.in.addr));
        n.port = std.mem.bigToNative(u16, a.in.port);
    }
    return n;
}

pub const SockResult = union(enum) { fd: Fd, err: Fail };

fn newSocket(v6: bool) SockResult {
    const family: u32 = if (v6) os.AF.INET6 else os.AF.INET;
    const rc = os.socket(family, os.SOCK.STREAM | os.SOCK.CLOEXEC, 0);
    if (os.errno(rc) != .SUCCESS) return .{ .err = failOf(os.errno(rc)) };
    const fd: Fd = @intCast(rc);
    if (v6) {
        // An IPv6 socket has no IPv4 side, so each address family has
        // its own socket and its own policy check.
        const one: u32 = 1;
        _ = os.setsockopt(fd, os.IPPROTO.IPV6, os.IPV6.V6ONLY, std.mem.asBytes(&one), 4);
    }
    return .{ .fd = fd };
}

/// A listening socket on an address. Port 0 selects a free port. The
/// caller checks the address against the network policy first.
/// Options of `socket -server` of Tcl 9.1 for the next `listenAt` of this
/// thread: `-reuseport` (TIP 456) and `-backlog`. `cmdSocket` sets them.
pub threadlocal var listen_reuseport: bool = false;
pub threadlocal var listen_backlog: u31 = 128;

pub fn listenAt(addr: Addr, reuse: bool) SockResult {
    if (comptime is_free) return .{ .err = .{ .name = "ENOSYS", .text = "function not implemented" } };
    if (comptime is_win) return win.listenAt(addr, reuse);
    if (comptime is_wasi) return wasi.listenAt(addr, reuse);
    const fd = switch (newSocket(addr.v6)) {
        .fd => |x| x,
        .err => |e| return .{ .err = e },
    };
    if (reuse) {
        const one: u32 = 1;
        _ = os.setsockopt(fd, os.SOL.SOCKET, os.SO.REUSEADDR, std.mem.asBytes(&one), 4);
    }
    if (comptime @hasDecl(os.SO, "REUSEPORT")) {
        if (listen_reuseport) {
            const one: u32 = 1;
            _ = os.setsockopt(fd, os.SOL.SOCKET, os.SO.REUSEPORT, std.mem.asBytes(&one), 4);
        }
    }
    const sa, const len = toSock(addr);
    var rc = os.bind(fd, &sa.any, len);
    if (os.errno(rc) == .SUCCESS) rc = os.listen(fd, listen_backlog);
    if (os.errno(rc) != .SUCCESS) {
        close(fd);
        return .{ .err = failOf(os.errno(rc)) };
    }
    return .{ .fd = fd };
}

/// A connection to an address. `mine` binds the local address and
/// port. With `wait` false the connect continues in the background,
/// and `connectError` gives its end. The caller checks the address
/// against the network policy first.
pub fn connectTo(addr: Addr, mine: ?Addr, wait: bool) SockResult {
    if (comptime network_service_build) if (network_service) |n| return n.connectTo(addr, wait);
    if (comptime is_free) return .{ .err = .{ .name = "ENOSYS", .text = "function not implemented" } };
    if (comptime is_win) return win.connectTo(addr, mine, wait);
    if (comptime is_wasi) return wasi.connectTo(addr, mine, wait);
    const fd = switch (newSocket(addr.v6)) {
        .fd => |x| x,
        .err => |e| return .{ .err = e },
    };
    if (mine) |m| {
        const one: u32 = 1;
        _ = os.setsockopt(fd, os.SOL.SOCKET, os.SO.REUSEADDR, std.mem.asBytes(&one), 4);
        var local = m;
        local.v6 = addr.v6;
        const sa, const len = toSock(local);
        const rc = os.bind(fd, &sa.any, len);
        if (os.errno(rc) != .SUCCESS) {
            close(fd);
            return .{ .err = failOf(os.errno(rc)) };
        }
    }
    if (!wait) setBlocking(fd, false);
    const sa, const len = toSock(addr);
    while (true) {
        const rc = os.connect(fd, &sa.any, len);
        switch (os.errno(rc)) {
            .SUCCESS, .INPROGRESS => return .{ .fd = fd },
            .INTR => continue,
            else => |e| {
                close(fd);
                return .{ .err = failOf(e) };
            },
        }
    }
}

// ---- UDP, for the DNS client (`dns.zig`) ----

fn newUdp(v6: bool) SockResult {
    const family: u32 = if (v6) os.AF.INET6 else os.AF.INET;
    const rc = os.socket(family, os.SOCK.DGRAM | os.SOCK.CLOEXEC, 0);
    if (os.errno(rc) != .SUCCESS) return .{ .err = failOf(os.errno(rc)) };
    const fd: Fd = @intCast(rc);
    if (v6) {
        const one: u32 = 1;
        _ = os.setsockopt(fd, os.IPPROTO.IPV6, os.IPV6.V6ONLY, std.mem.asBytes(&one), 4);
    }
    return .{ .fd = fd };
}

/// A UDP socket connected to `addr`. `read` and `write` then move one
/// datagram, and the system drops each datagram from another address.
pub fn udpConnect(addr: Addr) SockResult {
    if (comptime is_free) return .{ .err = .{ .name = "ENOSYS", .text = "function not implemented" } };
    if (comptime is_win) return win.udpConnect(addr);
    if (comptime is_wasi) return wasi.connectTo(addr, null, true);
    const fd = switch (newUdp(addr.v6)) {
        .fd => |x| x,
        .err => |e| return .{ .err = e },
    };
    const sa, const len = toSock(addr);
    const rc = os.connect(fd, &sa.any, len);
    if (os.errno(rc) != .SUCCESS) {
        close(fd);
        return .{ .err = failOf(os.errno(rc)) };
    }
    return .{ .fd = fd };
}

/// A UDP socket bound to `addr`. Port 0 selects a free port. The tests
/// of the DNS client use it for a name server on loopback.
pub fn udpBind(addr: Addr) SockResult {
    if (comptime is_free) return .{ .err = .{ .name = "ENOSYS", .text = "function not implemented" } };
    if (comptime is_win) return win.udpBind(addr);
    if (comptime is_wasi) return wasi.listenAt(addr, false);
    const fd = switch (newUdp(addr.v6)) {
        .fd => |x| x,
        .err => |e| return .{ .err = e },
    };
    const sa, const len = toSock(addr);
    const rc = os.bind(fd, &sa.any, len);
    if (os.errno(rc) != .SUCCESS) {
        close(fd);
        return .{ .err = failOf(os.errno(rc)) };
    }
    return .{ .fd = fd };
}

/// One datagram of a bound UDP socket and its sender, or null.
pub fn recvFrom(fd: Fd, buf: []u8) ?struct { usize, Addr } {
    if (comptime is_free) return null;
    if (comptime is_win) return win.recvFrom(fd, buf);
    if (comptime is_wasi) return null;
    var sa: Sock = undefined;
    var len: os.socklen_t = @sizeOf(Sock);
    const rc = os.recvfrom(fd, buf.ptr, buf.len, 0, &sa.any, &len);
    if (os.errno(rc) != .SUCCESS) return null;
    return .{ @intCast(rc), nameOf(&sa) };
}

/// Sends one datagram to `addr` from a bound UDP socket.
pub fn sendTo(fd: Fd, buf: []const u8, addr: Addr) bool {
    if (comptime is_free) return false;
    if (comptime is_win) return win.sendTo(fd, buf, addr);
    if (comptime is_wasi) return false;
    const sa, const len = toSock(addr);
    const rc = os.sendto(fd, buf.ptr, buf.len, 0, &sa.any, len);
    return os.errno(rc) == .SUCCESS;
}

/// The address of an IPv4 or IPv6 literal, or null.
pub fn parseAddr(text: []const u8) ?Addr {
    var out: Addr = .{};
    if (std.mem.indexOfScalar(u8, text, ':') == null) {
        var parts = std.mem.splitScalar(u8, text, '.');
        var i: usize = 0;
        while (parts.next()) |p| : (i += 1) {
            if (i >= 4 or p.len == 0 or p.len > 3) return null;
            out.bytes[i] = std.fmt.parseInt(u8, p, 10) catch return null;
        }
        return if (i == 4) out else null;
    }
    out.v6 = true;
    // The groups before and after `::`.
    var groups: [8]u16 = @splat(0);
    var count: usize = 0;
    var gap: ?usize = null;
    var rest = text;
    if (std.mem.startsWith(u8, rest, "::")) {
        gap = 0;
        rest = rest[2..];
    }
    while (rest.len > 0) {
        const end = std.mem.indexOfScalar(u8, rest, ':') orelse rest.len;
        const g = rest[0..end];
        if (g.len == 0 or g.len > 4 or count >= 8) return null;
        groups[count] = std.fmt.parseInt(u16, g, 16) catch return null;
        count += 1;
        if (end == rest.len) break;
        rest = rest[end + 1 ..];
        if (rest.len == 0) return null;
        if (rest[0] == ':') {
            if (gap != null) return null;
            gap = count;
            rest = rest[1..];
        }
    }
    if (gap == null and count != 8) return null;
    if (gap != null and count >= 8) return null;
    const shift = 8 - count;
    for (0..count) |i| {
        const at = if (gap != null and i >= gap.?) i + shift else i;
        out.bytes[at * 2] = @intCast(groups[i] >> 8);
        out.bytes[at * 2 + 1] = @intCast(groups[i] & 0xff);
    }
    return out;
}

/// The addresses of a host word, in the order to try: the first step of
/// a name lookup. It reads a literal address, the name `localhost`,
/// and the hosts file of the system. It sends no query to a name
/// server: `sock.zig` calls `dns.zig` after its policy check.
pub fn resolve(a: std.mem.Allocator, host: []const u8, out: *std.ArrayList(Addr)) std.mem.Allocator.Error!void {
    if (comptime network_service_build) if (network_service) |n| {
        var got: [8]Addr = undefined;
        for (got[0..n.resolve(host, &got)]) |x| try out.append(a, x);
        return;
    };
    if (comptime is_free) return;
    if (comptime is_win) return win.resolve(a, host, out);
    if (comptime is_wasi) return wasi.resolve(a, host, out);
    if (parseAddr(host)) |addr| {
        try out.append(a, addr);
        return;
    }
    if (host.len == 0 or host.len > 253) return;
    if (std.ascii.eqlIgnoreCase(host, "localhost")) {
        try out.append(a, .{ .bytes = .{ 127, 0, 0, 1 } ++ @as([12]u8, @splat(0)) });
        try out.append(a, .{ .v6 = true, .bytes = @as([15]u8, @splat(0)) ++ [_]u8{1} });
        return;
    }
    // The hosts file: an address, then names, on each line.
    const rc = calls.open("/etc/hosts", .{ .CLOEXEC = true }, 0);
    if (os.errno(rc) != .SUCCESS) return;
    const fd: Fd = @intCast(rc);
    defer close(fd);
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(a);
    var buf: [4096]u8 = undefined;
    while (text.items.len < 1 << 20) {
        switch (read(fd, &buf)) {
            .n => |n| if (n > 0) {
                try text.appendSlice(a, buf[0..n]);
                continue;
            },
            else => {},
        }
        break;
    }
    try hostsMatch(a, text.items, host, out);
}

/// Adds each address that the text of a hosts file gives for `host`.
pub fn hostsMatch(a: std.mem.Allocator, text: []const u8, host: []const u8, out: *std.ArrayList(Addr)) std.mem.Allocator.Error!void {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line_in| {
        const line = line_in[0 .. std.mem.indexOfScalar(u8, line_in, '#') orelse line_in.len];
        var words = std.mem.tokenizeAny(u8, line, " \t\r");
        const first = words.next() orelse continue;
        const addr = parseAddr(first) orelse continue;
        while (words.next()) |w| {
            if (std.ascii.eqlIgnoreCase(w, host)) try out.append(a, addr);
        }
    }
}

/// The pending error of a socket, or null. The call clears the error.
pub fn connectError(fd: Fd) ?Fail {
    if (comptime network_service_build) if (networkService(fd)) |n| return n.connectError(fd);
    if (comptime is_free) return .{ .name = "ENOSYS", .text = "function not implemented" };
    if (comptime is_win) return win.connectError(fd);
    if (comptime is_wasi) return wasi.connectError(fd);
    var code: u32 = 0;
    var len: os.socklen_t = 4;
    const rc = os.getsockopt(fd, os.SOL.SOCKET, os.SO.ERROR, std.mem.asBytes(&code), &len);
    if (os.errno(rc) != .SUCCESS or code == 0) return null;
    return failOf(@fromBackingInt(@intCast(code)));
}

/// A flag of a TCP socket: TCP_NODELAY or SO_KEEPALIVE (`fconfigure
/// -nodelay` and `-keepalive` of Tcl 9, TIP 344).
pub const SockFlag = enum { nodelay, keepalive };

/// IPPROTO_TCP and TCP_NODELAY are 6 and 1 on Linux, macOS, and Windows.
const ipproto_tcp = 6;
const tcp_nodelay = 1;

/// The state of a flag of a socket, or null when the system has none.
pub fn sockFlag(fd: Fd, f: SockFlag) ?bool {
    if (comptime is_free or is_wasi) return null;
    if (comptime is_win) return win.sockFlag(fd, f);
    var v: u32 = 0;
    var len: os.socklen_t = 4;
    const rc = switch (f) {
        .nodelay => os.getsockopt(fd, ipproto_tcp, tcp_nodelay, std.mem.asBytes(&v), &len),
        .keepalive => os.getsockopt(fd, os.SOL.SOCKET, os.SO.KEEPALIVE, std.mem.asBytes(&v), &len),
    };
    if (os.errno(rc) != .SUCCESS) return null;
    return v != 0;
}

/// Sets a flag of a socket. False when the system refuses it.
pub fn setSockFlag(fd: Fd, f: SockFlag, on: bool) bool {
    if (comptime is_free or is_wasi) return false;
    if (comptime is_win) return win.setSockFlag(fd, f, on);
    const v: u32 = @intFromBool(on);
    const rc = switch (f) {
        .nodelay => os.setsockopt(fd, ipproto_tcp, tcp_nodelay, std.mem.asBytes(&v), 4),
        .keepalive => os.setsockopt(fd, os.SOL.SOCKET, os.SO.KEEPALIVE, std.mem.asBytes(&v), 4),
    };
    return os.errno(rc) == .SUCCESS;
}

/// A UDP socket bound to `addr`, for `ztcl::socket udp`. With `reuse`,
/// more sockets can bind the same port (SO_REUSEADDR, and SO_REUSEPORT
/// on macOS, where a multicast port needs it).
pub fn udpOpen(addr: Addr, reuse: bool) SockResult {
    if (comptime is_free or is_wasi) return .{ .err = .{ .name = "ENOSYS", .text = "function not implemented" } };
    if (comptime is_win) return win.udpOpen(addr, reuse);
    const fd = switch (newUdp(addr.v6)) {
        .fd => |x| x,
        .err => |e| return .{ .err = e },
    };
    if (reuse) {
        const one: u32 = 1;
        _ = os.setsockopt(fd, os.SOL.SOCKET, os.SO.REUSEADDR, std.mem.asBytes(&one), 4);
        if (comptime builtin.os.tag.isDarwin()) _ = os.setsockopt(fd, os.SOL.SOCKET, os.SO.REUSEPORT, std.mem.asBytes(&one), 4);
    }
    const sa, const len = toSock(addr);
    const rc = os.bind(fd, &sa.any, len);
    if (os.errno(rc) != .SUCCESS) {
        close(fd);
        return .{ .err = failOf(os.errno(rc)) };
    }
    return .{ .fd = fd };
}

/// Connects a UDP socket to `addr`, or with null removes the address.
pub fn udpSetPeer(fd: Fd, addr: ?Addr) ?Fail {
    if (comptime is_free or is_wasi) return .{ .name = "ENOSYS", .text = "function not implemented" };
    if (comptime is_win) return win.udpSetPeer(fd, addr);
    var sa: Sock = undefined;
    var len: os.socklen_t = @sizeOf(os.sockaddr);
    if (addr) |a| {
        sa, len = toSock(a);
    } else {
        sa = std.mem.zeroes(Sock);
        sa.any.family = os.AF.UNSPEC;
    }
    const rc = os.connect(fd, &sa.any, len);
    return switch (os.errno(rc)) {
        .SUCCESS => null,
        // The removal of an address gives EAFNOSUPPORT on some systems,
        // and the socket has no address after it all the same.
        .AFNOSUPPORT => if (addr == null) null else failOf(.AFNOSUPPORT),
        else => |e| failOf(e),
    };
}

/// The result of a read of one datagram.
pub const Dgram = union(enum) {
    got: struct { n: usize, from: Addr },
    again,
    err: Fail,
};

/// Reads one datagram and its sender. A datagram larger than `buf` is
/// cut to its size.
pub fn recvDgram(fd: Fd, buf: []u8) Dgram {
    if (comptime is_free or is_wasi) return .{ .err = .{ .name = "ENOSYS", .text = "function not implemented" } };
    if (comptime is_win) return win.recvDgram(fd, buf);
    while (true) {
        var sa: Sock = undefined;
        var len: os.socklen_t = @sizeOf(Sock);
        const rc = os.recvfrom(fd, buf.ptr, buf.len, 0, &sa.any, &len);
        switch (os.errno(rc)) {
            .SUCCESS => return .{ .got = .{ .n = @intCast(rc), .from = nameOf(&sa) } },
            .INTR => continue,
            .AGAIN => return .again,
            else => |e| return .{ .err = failOf(e) },
        }
    }
}

/// Sends one datagram, to `addr` or with null to the connected address.
pub fn sendDgram(fd: Fd, buf: []const u8, addr: ?Addr) ?Fail {
    if (comptime is_free or is_wasi) return .{ .name = "ENOSYS", .text = "function not implemented" };
    if (comptime is_win) return win.sendDgram(fd, buf, addr);
    while (true) {
        const rc = if (addr) |a| blk: {
            const sa, const len = toSock(a);
            break :blk os.sendto(fd, buf.ptr, buf.len, 0, &sa.any, len);
        } else os.sendto(fd, buf.ptr, buf.len, 0, null, 0);
        switch (os.errno(rc)) {
            .SUCCESS => return null,
            .INTR => continue,
            else => |e| return failOf(e),
        }
    }
}

/// An option of a UDP socket with an integer value.
pub const UdpOpt = enum { broadcast, ttl, mcast_ttl, mcast_loop };

/// The numbers of the options of IP, IPv6, and SOL_SOCKET on each system.
/// Linux has its own numbers; macOS and Windows share the BSD numbers.
pub const ipn = if (builtin.os.tag == .linux) struct {
    pub const so_broadcast = 6;
    pub const ip_ttl = 2;
    pub const ip_mcast_if = 32;
    pub const ip_mcast_ttl = 33;
    pub const ip_mcast_loop = 34;
    pub const ip_add = 35;
    pub const ip_drop = 36;
    pub const v6_hops = 16;
    pub const v6_mcast_if = 17;
    pub const v6_mcast_hops = 18;
    pub const v6_mcast_loop = 19;
    pub const v6_add = 20;
    pub const v6_drop = 21;
} else struct {
    pub const so_broadcast = 0x20;
    pub const ip_ttl = 4;
    pub const ip_mcast_if = 9;
    pub const ip_mcast_ttl = 10;
    pub const ip_mcast_loop = 11;
    pub const ip_add = 12;
    pub const ip_drop = 13;
    pub const v6_hops = 4;
    pub const v6_mcast_if = 9;
    pub const v6_mcast_hops = 10;
    pub const v6_mcast_loop = 11;
    pub const v6_add = 12;
    pub const v6_drop = 13;
};

/// The level and the name of an option for a socket of IPv4 or IPv6.
pub fn udpOptKey(opt: UdpOpt, v6: bool) struct { i32, i32 } {
    const sol_socket: i32 = if (is_win) 0xffff else if (builtin.os.tag == .linux) 1 else 0xffff;
    const lip: i32 = if (v6) 41 else 0;
    return switch (opt) {
        .broadcast => .{ sol_socket, ipn.so_broadcast },
        .ttl => .{ lip, if (v6) ipn.v6_hops else ipn.ip_ttl },
        .mcast_ttl => .{ lip, if (v6) ipn.v6_mcast_hops else ipn.ip_mcast_ttl },
        .mcast_loop => .{ lip, if (v6) ipn.v6_mcast_loop else ipn.ip_mcast_loop },
    };
}

/// The value of an option, or null when the system refuses it.
pub fn udpGet(fd: Fd, v6: bool, opt: UdpOpt) ?u32 {
    if (comptime is_free or is_wasi) return null;
    if (comptime is_win) return win.udpGet(fd, v6, opt);
    const level, const name = udpOptKey(opt, v6);
    var buf: [4]u8 = @splat(0);
    var len: os.socklen_t = 4;
    const rc = os.getsockopt(fd, level, @as(u32, @intCast(name)), &buf, &len);
    if (os.errno(rc) != .SUCCESS) return null;
    // macOS gives the multicast TTL and loop of IPv4 as one byte.
    if (len == 1) return buf[0];
    return std.mem.readInt(u32, &buf, builtin.cpu.arch.endian());
}

/// Sets an option. Gives the error of the system.
pub fn udpSet(fd: Fd, v6: bool, opt: UdpOpt, v: u32) ?Fail {
    if (comptime is_free or is_wasi) return .{ .name = "ENOSYS", .text = "function not implemented" };
    if (comptime is_win) return win.udpSet(fd, v6, opt, v);
    const level, const name = udpOptKey(opt, v6);
    // macOS takes the multicast TTL and loop of IPv4 as one byte.
    const one_byte = builtin.os.tag.isDarwin() and !v6 and (opt == .mcast_ttl or opt == .mcast_loop);
    const b: u8 = @truncate(v);
    const rc = if (one_byte) os.setsockopt(fd, level, @as(u32, @intCast(name)), std.mem.asBytes(&b), 1) else os.setsockopt(fd, level, @as(u32, @intCast(name)), std.mem.asBytes(&v), 4);
    if (os.errno(rc) != .SUCCESS) return failOf(os.errno(rc));
    return null;
}

/// Joins (or leaves) the multicast `group` on the interface of the
/// IPv4 address `iface` (any with null), or of the interface index
/// `index` for IPv6.
pub fn mcastMember(fd: Fd, join: bool, group: Addr, iface: ?Addr, index: u32) ?Fail {
    if (comptime is_free or is_wasi) return .{ .name = "ENOSYS", .text = "function not implemented" };
    if (comptime is_win) return win.mcastMember(fd, join, group, iface, index);
    var buf: [20]u8 = @splat(0);
    var len: os.socklen_t = 0;
    var level: i32 = 0;
    var name: i32 = 0;
    if (group.v6) {
        @memcpy(buf[0..16], &group.bytes);
        std.mem.writeInt(u32, buf[16..20], index, builtin.cpu.arch.endian());
        len = 20;
        level = 41;
        name = if (join) ipn.v6_add else ipn.v6_drop;
    } else {
        @memcpy(buf[0..4], group.bytes[0..4]);
        if (iface) |i| @memcpy(buf[4..8], i.bytes[0..4]);
        len = 8;
        name = if (join) ipn.ip_add else ipn.ip_drop;
    }
    const rc = os.setsockopt(fd, level, @as(u32, @intCast(name)), &buf, len);
    if (os.errno(rc) != .SUCCESS) return failOf(os.errno(rc));
    return null;
}

/// Sets the interface of the multicast sends: an IPv4 address, or an
/// interface index for IPv6.
pub fn mcastIf(fd: Fd, v6: bool, iface: Addr, index: u32) ?Fail {
    if (comptime is_free or is_wasi) return .{ .name = "ENOSYS", .text = "function not implemented" };
    if (comptime is_win) return win.mcastIf(fd, v6, iface, index);
    const rc = if (v6)
        os.setsockopt(fd, 41, ipn.v6_mcast_if, std.mem.asBytes(&index), 4)
    else
        os.setsockopt(fd, 0, ipn.ip_mcast_if, iface.bytes[0..4], 4);
    if (os.errno(rc) != .SUCCESS) return failOf(os.errno(rc));
    return null;
}

pub const Accepted = struct { fd: Fd, peer: Addr };

/// A descriptor of `/dev/null` for reads and writes, or null where the
/// system has none (Windows, WASI). A replay gives it to a connection
/// that the tape accepted (`tape.accept`).
pub fn nullFd() ?Fd {
    if (comptime is_free or is_win or is_wasi) return null;
    const rc = calls.open("/dev/null", .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0);
    if (os.errno(rc) != .SUCCESS) return null;
    return @intCast(rc);
}

/// The next connection of a listening socket, or null when none waits.
pub fn accept(fd: Fd) ?Accepted {
    if (comptime is_free) return null;
    if (comptime is_win) return win.acceptOn(fd);
    if (comptime is_wasi) return wasi.accept(fd);
    var a: Sock = undefined;
    var len: os.socklen_t = @sizeOf(Sock);
    while (true) {
        const rc = os.accept4(fd, &a.any, &len, os.SOCK.CLOEXEC);
        switch (os.errno(rc)) {
            .SUCCESS => return .{ .fd = @intCast(rc), .peer = nameOf(&a) },
            .INTR => continue,
            else => return null,
        }
    }
}

pub fn sockName(fd: Fd) ?Addr {
    if (comptime is_free) return null;
    if (comptime is_win) return win.sockName(fd);
    if (comptime is_wasi) return wasi.sockName(fd);
    var a: Sock = undefined;
    var len: os.socklen_t = @sizeOf(Sock);
    if (os.errno(os.getsockname(fd, &a.any, &len)) != .SUCCESS) return null;
    return nameOf(&a);
}

/// True for a socket of IPv4 or IPv6, and false for a local socket and for
/// each other file.
pub fn isNetSocket(fd: Fd) bool {
    if (comptime is_free or is_win or is_wasi) return sockName(fd) != null;
    var a: Sock = undefined;
    var len: os.socklen_t = @sizeOf(Sock);
    if (os.errno(os.getsockname(fd, &a.any, &len)) != .SUCCESS) return false;
    return a.any.family == os.AF.INET or a.any.family == os.AF.INET6;
}

pub fn peerName(fd: Fd) ?Addr {
    if (comptime network_service_build) if (networkService(fd)) |n| return n.peerName(fd);
    if (comptime is_free) return null;
    if (comptime is_win) return win.peerName(fd);
    if (comptime is_wasi) return wasi.peerName(fd);
    var a: Sock = undefined;
    var len: os.socklen_t = @sizeOf(Sock);
    if (os.errno(os.getpeername(fd, &a.any, &len)) != .SUCCESS) return null;
    return nameOf(&a);
}

/// Two connected stream sockets, both blocking, or null. Linux gives a
/// pair of Unix sockets. Windows gives two TCP sockets on the loopback
/// address, since `poll` of Windows takes only sockets: the listener
/// takes the one connection whose address is the address of the client,
/// so another program of the host that connects first gets no end.
pub fn socketPair() ?[2]Fd {
    if (comptime is_free) return null;
    if (comptime is_win) {
        var lo: Addr = .{};
        lo.bytes[0] = 127;
        lo.bytes[3] = 1;
        const l = switch (listenAt(lo, false)) {
            .fd => |fd| fd,
            .err => return null,
        };
        defer close(l);
        const at = sockName(l) orelse return null;
        const a = switch (connectTo(at, null, true)) {
            .fd => |fd| fd,
            .err => return null,
        };
        const mine = sockName(a) orelse {
            close(a);
            return null;
        };
        var tries: usize = 0;
        while (tries < 1000) : (tries += 1) {
            if (accept(l)) |acc| {
                if (acc.peer.port == mine.port and std.mem.eql(u8, &acc.peer.bytes, &mine.bytes)) {
                    setBlocking(acc.fd, true);
                    return .{ a, acc.fd };
                }
                close(acc.fd);
            } else win.sleepMs(1);
        }
        close(a);
        return null;
    }
    if (comptime builtin.os.tag != .linux) return null;
    var sp: [2]i32 = undefined;
    if (os.errno(os.socketpair(os.AF.UNIX, os.SOCK.STREAM | os.SOCK.CLOEXEC, 0, &sp)) != .SUCCESS) return null;
    return sp;
}

/// Ends one direction of a socket: 0 for reads, 1 for writes.
pub fn shutdown(fd: Fd, how: i32) void {
    if (comptime is_free) return;
    if (comptime is_win) return win.shutdownOn(fd, how);
    if (comptime is_wasi) return wasi.shutdown(fd, how);
    _ = os.shutdown(fd, how);
}

pub const SeekResult = union(enum) { at: i64, err: Errno };

/// Sets the size of a file to `len` bytes. The position of the file
/// stays. Gives `len`.
pub fn truncate(fd: Fd, len: i64) SeekResult {
    if (memfs.isMem(fd)) return memfs.truncate(fd, len);
    if (comptime is_free) return .{ .err = .NOSYS };
    if (comptime is_win) return win.truncate(fd, len);
    if (comptime is_wasi) return wasi.truncate(fd, len);
    const rc = os.ftruncate(fd, len);
    const e = os.errno(rc);
    if (e != .SUCCESS) return .{ .err = e };
    return .{ .at = len };
}

/// Moves the position of a file: `whence` is 0 for the start, 1 for
/// the current position, and 2 for the end. Gives the new position.
pub fn seek(fd: Fd, off: i64, whence: u8) SeekResult {
    if (memfs.isMem(fd)) return memfs.seek(fd, off, whence);
    if (comptime is_free) return .{ .err = .NOSYS };
    if (comptime is_win) return win.seek(fd, off, whence);
    if (comptime is_wasi) return wasi.seek(fd, off, whence);
    const rc = os.lseek(fd, off, whence);
    const e = os.errno(rc);
    if (e != .SUCCESS) return .{ .err = e };
    return .{ .at = @intCast(rc) };
}
