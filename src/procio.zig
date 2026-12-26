//! The `std.Io` of the locks, waits, and clocks of the process.
//!
//! On each target but iOS it is `std.Io.Threaded.global_single_threaded`.
//! The `Threaded` of Zig 0.17 does not compile for iOS: its process
//! code reads a field that the iOS form of `NullFile` does not have. So on
//! iOS the `Io` is `std.Io.failing` with functions of its own on libc:
//! the futex wait and wake on `os_sync_wait_on_address` and
//! `os_sync_wake_by_address_*` (public from iOS 17.4), the clock on
//! `clock_gettime`, the sleep on `nanosleep`, the random bytes on
//! `arc4random_buf`, and the open, read, write, stat, and close of a
//! file on `openat`, `read`, `write`, `pread`, `pwrite`, `fstat`, and
//! `close`, and the path of the program on `_NSGetExecutablePath` and
//! `realpath`. `std.debug.print` and `std.log` write to the standard error
//! under a lock of one thread. Each call blocks the thread. Each other
//! function fails, as in `failing`. The `main` of an iOS program, such as the `ztk` app, uses
//! this `Io` for its files. In ztcl, only `ztcl::tls` reads files through
//! it (the certificates of the system), and only with `socket` on.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;

pub const ios = builtin.os.tag == .ios;

pub fn io() Io {
    if (comptime ios) return libc_io;
    if (comptime bare) return bareIo();
    return Io.Threaded.global_single_threaded.io();
}

/// TclOS on the Pi: freestanding on aarch64. `Io.Threaded` needs an OS,
/// so the `Io` of TclOS is `Io.failing` with the calls that the TLS code
/// needs from the embedder: random bytes (`uk/pi/rng.zig`) for its keys,
/// and the clocks for the dates of a certificate.
const bare = builtin.os.tag == .freestanding and builtin.cpu.arch == .aarch64;
pub var bare_random: ?*const fn (buf: []u8) void = null;
/// The Unix time in ns, or null while the OS does not know it (TclOS
/// learns it over SNTP).
pub var bare_real_ns: ?*const fn () ?i64 = null;
/// The ns since the start of the board.
pub var bare_mono_ns: ?*const fn () i64 = null;

const bare_vtable: Io.VTable = v: {
    var t = Io.failing.vtable.*;
    t.random = bareRandom;
    t.randomSecure = bareRandomSecure;
    t.now = bareNow;
    break :v t;
};

fn bareIo() Io {
    return .{ .userdata = null, .vtable = &bare_vtable };
}

fn bareNow(_: ?*anyopaque, clock: Io.Clock) Io.Timestamp {
    if (clock == .real) if (bare_real_ns) |f| if (f()) |ns| return .{ .nanoseconds = ns };
    const m = if (bare_mono_ns) |f| f() else 0;
    return .{ .nanoseconds = m };
}

fn bareRandom(_: ?*anyopaque, buffer: []u8) void {
    (bare_random orelse @panic("no source of random bytes"))(buffer);
}

fn bareRandomSecure(_: ?*anyopaque, buffer: []u8) Io.RandomSecureError!void {
    const f = bare_random orelse return error.EntropyUnavailable;
    f(buffer);
}

/// The `Io` of iOS. It links on each Apple system, so the tests of macOS
/// run it.
pub const libc_io: Io = .{ .userdata = null, .vtable = &ios_vtable };

const ios_vtable: Io.VTable = v: {
    var t = Io.failing.vtable.*;
    t.futexWait = futexWait;
    t.futexWaitUncancelable = futexWaitUncancelable;
    t.futexWake = futexWake;
    t.now = now;
    t.sleep = sleep;
    t.random = random;
    t.randomSecure = randomSecure;
    t.operate = operate;
    t.dirOpenFile = dirOpenFile;
    t.fileClose = fileClose;
    t.dirClose = dirClose;
    // The defaults of Io.failing for these are unreachable: a call ended
    // an iOS app at launch (ztk#1571).
    t.fileIsTty = fileIsTty;
    t.fileSupportsAnsiEscapeCodes = fileIsTty;
    t.fileEnableAnsiEscapeCodes = fileEnableAnsiEscapeCodes;
    t.fileStat = fileStat;
    t.fileLength = fileLength;
    t.fileReadPositional = fileReadPositional;
    t.fileWritePositional = fileWritePositional;
    // `std.debug.print` ended an iOS app: `puts` of an app that prints with it.
    // It blocks the cancel of its task first, then it takes the lock.
    t.swapCancelProtection = swapCancelProtection;
    t.checkCancel = checkCancel;
    t.recancel = recancel;
    t.lockStderr = lockStderr;
    t.tryLockStderr = tryLockStderr;
    t.unlockStderr = unlockStderr;
    t.processExecutablePath = processExecutablePath;
    t.processExecutableOpen = processExecutableOpen;
    break :v t;
};

extern "c" fn os_sync_wait_on_address(addr: *const anyopaque, value: u64, size: usize, flags: u32) c_int;
extern "c" fn os_sync_wait_on_address_with_timeout(addr: *const anyopaque, value: u64, size: usize, flags: u32, clockid: u32, timeout_ns: u64) c_int;
extern "c" fn os_sync_wake_by_address_any(addr: *const anyopaque, size: usize, flags: u32) c_int;
extern "c" fn os_sync_wake_by_address_all(addr: *const anyopaque, size: usize, flags: u32) c_int;

/// `OS_CLOCK_MACH_ABSOLUTE_TIME` of <os/clock.h>.
const os_clock_mach_absolute_time: u32 = 32;

fn futexWait(_: ?*anyopaque, ptr: *const u32, expected: u32, timeout: Io.Timeout) Io.Cancelable!void {
    const d = timeout.toDurationFromNow(io()) orelse {
        _ = os_sync_wait_on_address(ptr, expected, 4, 0);
        return;
    };
    const ns = d.raw.nanoseconds;
    if (ns <= 0) return;
    _ = os_sync_wait_on_address_with_timeout(ptr, expected, 4, 0, os_clock_mach_absolute_time, @intCast(@min(ns, std.math.maxInt(u64))));
}

fn futexWaitUncancelable(_: ?*anyopaque, ptr: *const u32, expected: u32) void {
    _ = os_sync_wait_on_address(ptr, expected, 4, 0);
}

fn futexWake(_: ?*anyopaque, ptr: *const u32, max_waiters: u32) void {
    if (max_waiters == 0) return;
    if (max_waiters == 1) {
        _ = os_sync_wake_by_address_any(ptr, 4, 0);
    } else {
        _ = os_sync_wake_by_address_all(ptr, 4, 0);
    }
}

fn now(_: ?*anyopaque, clock: Io.Clock) Io.Timestamp {
    var ts: std.c.timespec = undefined;
    if (std.c.clock_gettime(Io.Threaded.clockToPosix(clock), &ts) != 0) return .zero;
    return .{ .nanoseconds = @as(i96, ts.sec) * std.time.ns_per_s + ts.nsec };
}

fn sleep(_: ?*anyopaque, timeout: Io.Timeout) Io.Cancelable!void {
    const d = timeout.toDurationFromNow(io()) orelse return;
    var ns = d.raw.nanoseconds;
    if (ns <= 0) return;
    ns = @min(ns, std.math.maxInt(i64));
    var ts: std.c.timespec = .{ .sec = @intCast(@divTrunc(ns, std.time.ns_per_s)), .nsec = @intCast(@rem(ns, std.time.ns_per_s)) };
    while (std.c.nanosleep(&ts, &ts) != 0 and std.c._errno().* == @backingInt(std.c.E.INTR)) {}
}

extern "c" fn arc4random_buf(buf: [*]u8, len: usize) void;

fn random(_: ?*anyopaque, buffer: []u8) void {
    arc4random_buf(buffer.ptr, buffer.len);
}

fn randomSecure(_: ?*anyopaque, buffer: []u8) Io.RandomSecureError!void {
    arc4random_buf(buffer.ptr, buffer.len);
}

fn errno() std.c.E {
    return @fromBackingInt(@intCast(std.c._errno().*));
}

/// The first buffer that is not empty, or an empty one.
fn firstOf(comptime T: type, data: []const T) T {
    for (data) |d| if (d.len > 0) return d;
    return if (T == []u8) &.{} else "";
}

fn operate(_: ?*anyopaque, op: Io.Operation) Io.Cancelable!Io.Operation.Result {
    switch (op) {
        .file_read_streaming => |r| {
            const buf = firstOf([]u8, r.data);
            if (buf.len == 0) return .{ .file_read_streaming = 0 };
            while (true) {
                const n = std.c.read(r.file.handle, buf.ptr, buf.len);
                if (n > 0) return .{ .file_read_streaming = @intCast(n) };
                if (n == 0) return .{ .file_read_streaming = error.EndOfStream };
                switch (errno()) {
                    .INTR => continue,
                    .AGAIN => return .{ .file_read_streaming = error.WouldBlock },
                    .ISDIR => return .{ .file_read_streaming = error.IsDir },
                    .BADF => return .{ .file_read_streaming = error.NotOpenForReading },
                    else => return .{ .file_read_streaming = error.InputOutput },
                }
            }
        },
        .file_write_streaming => |w| {
            // One piece per call: the header, or the first data that is
            // not empty, or the last data when the splat repeats it.
            var piece: []const u8 = w.header;
            if (piece.len == 0 and w.data.len > 0) {
                for (w.data[0 .. w.data.len - 1]) |d| if (d.len > 0) {
                    piece = d;
                    break;
                };
                if (piece.len == 0 and w.splat > 0) piece = w.data[w.data.len - 1];
            }
            if (piece.len == 0) return .{ .file_write_streaming = 0 };
            while (true) {
                const n = std.c.write(w.file.handle, piece.ptr, piece.len);
                if (n >= 0) return .{ .file_write_streaming = @intCast(n) };
                switch (errno()) {
                    .INTR => continue,
                    .AGAIN => return .{ .file_write_streaming = error.WouldBlock },
                    .PIPE => return .{ .file_write_streaming = error.BrokenPipe },
                    .NOSPC => return .{ .file_write_streaming = error.NoSpaceLeft },
                    .BADF => return .{ .file_write_streaming = error.NotOpenForWriting },
                    else => return .{ .file_write_streaming = error.InputOutput },
                }
            }
        },
        else => return Io.failingOperate(null, op),
    }
}

fn dirOpenFile(_: ?*anyopaque, dir: Io.Dir, sub_path: []const u8, options: Io.Dir.OpenFileOptions) Io.File.OpenError!Io.File {
    var buf: [std.posix.PATH_MAX]u8 = undefined;
    if (sub_path.len >= buf.len) return error.NameTooLong;
    @memcpy(buf[0..sub_path.len], sub_path);
    buf[sub_path.len] = 0;
    var flags: std.c.O = .{ .ACCMODE = switch (options.mode) {
        .read_only => .RDONLY,
        .write_only => .WRONLY,
        .read_write => .RDWR,
    } };
    flags.CLOEXEC = true;
    while (true) {
        const fd = std.c.openat(dir.handle, @ptrCast(&buf), flags, @as(std.c.mode_t, 0));
        if (fd >= 0) {
            if (!options.allow_directory) {
                var st: std.c.Stat = undefined;
                if (std.c.fstat(fd, &st) == 0 and std.c.S.ISDIR(st.mode)) {
                    _ = std.c.close(fd);
                    return error.IsDir;
                }
            }
            return .{ .handle = fd, .flags = .{ .nonblocking = false } };
        }
        return switch (errno()) {
            .INTR => continue,
            .NOENT => error.FileNotFound,
            .ACCES => error.AccessDenied,
            .PERM => error.PermissionDenied,
            .ISDIR => error.IsDir,
            .NOTDIR => error.NotDir,
            .LOOP => error.SymLinkLoop,
            .NAMETOOLONG => error.NameTooLong,
            .MFILE => error.ProcessFdQuotaExceeded,
            .NFILE => error.SystemFdQuotaExceeded,
            else => error.Unexpected,
        };
    }
}

fn fileClose(_: ?*anyopaque, files: []const Io.File) void {
    for (files) |f| _ = std.c.close(f.handle);
}

fn dirClose(_: ?*anyopaque, dirs: []const Io.Dir) void {
    for (dirs) |d| _ = std.c.close(d.handle);
}

/// This `Io` starts no task, so nothing cancels one. It only keeps the state
/// that a caller sets and wants back.
threadlocal var cancel_protection: Io.CancelProtection = .unblocked;

fn swapCancelProtection(_: ?*anyopaque, new: Io.CancelProtection) Io.CancelProtection {
    defer cancel_protection = new;
    return cancel_protection;
}

fn checkCancel(_: ?*anyopaque) Io.Cancelable!void {}

fn recancel(_: ?*anyopaque) void {}

/// The standard error, for one thread at a time. That thread can lock it more
/// than once, as in `Io.Threaded`: a panic inside a print has to print too.
const errout = struct {
    var mutex: Io.Mutex = .init;
    var owner: std.atomic.Value(std.Thread.Id) = .init(std.math.maxInt(std.Thread.Id));
    var depth: usize = 0;
    var writer: Io.File.Writer = undefined;

    fn mine() bool {
        return owner.load(.unordered) == std.Thread.getCurrentId();
    }

    fn enter(mode: ?Io.Terminal.Mode) Io.LockedStderr {
        if (depth == 0) {
            owner.store(std.Thread.getCurrentId(), .unordered);
            writer = .initStreaming(.stderr(), libc_io, &.{});
        }
        depth += 1;
        return .{ .file_writer = &writer, .terminal_mode = mode orelse .no_color };
    }
};

fn lockStderr(_: ?*anyopaque, mode: ?Io.Terminal.Mode) Io.Cancelable!Io.LockedStderr {
    if (!errout.mine()) errout.mutex.lockUncancelable(libc_io);
    return errout.enter(mode);
}

fn tryLockStderr(_: ?*anyopaque, mode: ?Io.Terminal.Mode) Io.Cancelable!?Io.LockedStderr {
    if (!errout.mine() and !errout.mutex.tryLock()) return null;
    return errout.enter(mode);
}

fn unlockStderr(_: ?*anyopaque) void {
    // The buffer belongs to the caller, so nothing stays in it.
    errout.writer.interface.flush() catch {};
    errout.writer.interface.end = 0;
    errout.writer.interface.buffer = &.{};
    errout.writer.err = null;
    errout.depth -= 1;
    if (errout.depth > 0) return;
    errout.owner.store(std.math.maxInt(std.Thread.Id), .unordered);
    errout.mutex.unlock(libc_io);
}

fn fileIsTty(_: ?*anyopaque, file: Io.File) Io.Cancelable!bool {
    return std.c.isatty(file.handle) == 1;
}

fn fileEnableAnsiEscapeCodes(_: ?*anyopaque, file: Io.File) Io.File.EnableAnsiEscapeCodesError!void {
    if (std.c.isatty(file.handle) != 1) return error.NotTerminalDevice;
}

fn fileStat(_: ?*anyopaque, file: Io.File) Io.File.StatError!Io.File.Stat {
    var st: std.c.Stat = undefined;
    if (std.c.fstat(file.handle, &st) != 0) return error.Unexpected;
    return Io.Threaded.statFromPosix(&st);
}

fn fileLength(_: ?*anyopaque, file: Io.File) Io.File.LengthError!u64 {
    var st: std.c.Stat = undefined;
    if (std.c.fstat(file.handle, &st) != 0) return error.Unexpected;
    return @intCast(st.size);
}

fn fileReadPositional(_: ?*anyopaque, file: Io.File, data: []const []u8, offset: u64) Io.File.ReadPositionalError!usize {
    const buf = firstOf([]u8, data);
    if (buf.len == 0) return 0;
    while (true) {
        const n = std.c.pread(file.handle, buf.ptr, buf.len, @intCast(offset));
        if (n >= 0) return @intCast(n);
        switch (errno()) {
            .INTR => continue,
            .AGAIN => return error.WouldBlock,
            .ISDIR => return error.IsDir,
            .SPIPE => return error.Unseekable,
            .BADF => return error.NotOpenForReading,
            else => return error.InputOutput,
        }
    }
}

fn fileWritePositional(_: ?*anyopaque, file: Io.File, header: []const u8, data: []const []const u8, splat: usize, offset: u64) Io.File.WritePositionalError!usize {
    var piece: []const u8 = header;
    if (piece.len == 0 and data.len > 0) {
        for (data[0 .. data.len - 1]) |d| if (d.len > 0) {
            piece = d;
            break;
        };
        if (piece.len == 0 and splat > 0) piece = data[data.len - 1];
    }
    if (piece.len == 0) return 0;
    while (true) {
        const n = std.c.pwrite(file.handle, piece.ptr, piece.len, @intCast(offset));
        if (n >= 0) return @intCast(n);
        switch (errno()) {
            .INTR => continue,
            .AGAIN => return error.WouldBlock,
            .SPIPE => return error.Unseekable,
            .NOSPC => return error.NoSpaceLeft,
            .BADF => return error.NotOpenForWriting,
            else => return error.InputOutput,
        }
    }
}

extern "c" fn _NSGetExecutablePath(buf: [*]u8, size: *u32) c_int;

fn processExecutablePath(_: ?*anyopaque, buffer: []u8) std.process.ExecutablePathError!usize {
    var raw: [std.posix.PATH_MAX]u8 = undefined;
    var size: u32 = raw.len;
    if (_NSGetExecutablePath(&raw, &size) != 0) return error.NameTooLong;
    var real: [std.posix.PATH_MAX]u8 = undefined;
    const p = std.c.realpath(@ptrCast(&raw), &real) orelse return error.FileNotFound;
    const path = std.mem.span(p);
    if (path.len > buffer.len) return error.NameTooLong;
    @memcpy(buffer[0..path.len], path);
    return path.len;
}

fn processExecutableOpen(userdata: ?*anyopaque, options: Io.Dir.OpenFileOptions) std.process.OpenExecutableError!Io.File {
    var buf: [std.posix.PATH_MAX]u8 = undefined;
    const n = try processExecutablePath(userdata, &buf);
    return dirOpenFile(userdata, Io.Dir.cwd(), buf[0..n], options);
}

test "procio: the libc Io answers isTty" {
    if (comptime !builtin.os.tag.isDarwin()) return error.SkipZigTest;
    // A file is no terminal; the call must not reach the unreachable
    // default of Io.failing.
    var name_buf: [64]u8 = undefined;
    const name = try std.fmt.bufPrint(&name_buf, "/tmp/procio-tty-{d}.txt", .{std.c.getpid()});
    var z: [64:0]u8 = @splat(0);
    @memcpy(z[0..name.len], name);
    const fd = std.c.open(&z, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, @as(std.c.mode_t, 0o600));
    try std.testing.expect(fd >= 0);
    defer _ = std.c.unlink(&z);
    const f: Io.File = .{ .handle = fd, .flags = .{ .nonblocking = false } };
    defer f.close(libc_io);
    try std.testing.expect(!try f.isTty(libc_io));
    try std.testing.expect(!try f.supportsAnsiEscapeCodes(libc_io));
}

test "procio: the libc Io prints to the standard error, from many threads" {
    if (comptime !builtin.os.tag.isDarwin()) return error.SkipZigTest;
    // The standard error of the test goes to a file and comes back at the end.
    var z: [64:0]u8 = @splat(0);
    const name = try std.fmt.bufPrint(&z, "/tmp/procio-err-{d}.txt", .{std.c.getpid()});
    const fd = std.c.open(&z, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, @as(std.c.mode_t, 0o600));
    try std.testing.expect(fd >= 0);
    defer _ = std.c.unlink(&z);
    const before = std.c.dup(2);
    try std.testing.expect(before >= 0);
    _ = std.c.dup2(fd, 2);
    _ = std.c.close(fd);
    const each = 200;
    const Body = struct {
        fn run(n: usize) void {
            for (0..each) |_| {
                // The steps of `std.debug.print`, which has the `Io` of the program.
                const prev = libc_io.swapCancelProtection(.blocked);
                defer _ = libc_io.swapCancelProtection(prev);
                libc_io.checkCancel() catch return;
                var buf: [16]u8 = undefined;
                const outer = libc_io.lockStderr(&buf, null) catch return;
                defer libc_io.unlockStderr();
                outer.file_writer.interface.print("a line of thread {d}, ", .{n}) catch {};
                outer.file_writer.interface.flush() catch {};
                // A second lock of the same thread does not wait.
                const inner = libc_io.lockStderr(&.{}, null) catch return;
                defer libc_io.unlockStderr();
                inner.file_writer.interface.print("whole {d}\n", .{n}) catch {};
            }
        }
    };
    var threads: [4]std.Thread = undefined;
    var started: usize = 0;
    for (&threads, 0..) |*t, n| {
        t.* = std.Thread.spawn(.{}, Body.run, .{n}) catch break;
        started += 1;
    }
    for (threads[0..started]) |t| t.join();
    _ = std.c.dup2(before, 2);
    _ = std.c.close(before);
    try std.testing.expectEqual(threads.len, started);
    try std.testing.expectEqual(Io.CancelProtection.unblocked, libc_io.swapCancelProtection(.unblocked));
    const data = try Io.Dir.cwd().readFileAlloc(libc_io, name, std.testing.allocator, .limited(1 << 20));
    defer std.testing.allocator.free(data);
    var lines: usize = 0;
    var it = std.mem.tokenizeScalar(u8, data, '\n');
    while (it.next()) |line| : (lines += 1) {
        const n = line[line.len - 1];
        var want: [40]u8 = undefined;
        try std.testing.expectEqualStrings(try std.fmt.bufPrint(&want, "a line of thread {c}, whole {c}", .{ n, n }), line);
    }
    try std.testing.expectEqual(threads.len * each, lines);
}

test "procio: the clock moves forward" {
    const a = Io.Clock.awake.now(io());
    const b = Io.Clock.awake.now(io());
    try std.testing.expect(b.nanoseconds >= a.nanoseconds);
}

test "procio: the libc Io reads and writes a file" {
    if (comptime !builtin.os.tag.isDarwin()) return error.SkipZigTest;
    const lio = libc_io;
    var name_buf: [64]u8 = undefined;
    const name = try std.fmt.bufPrint(&name_buf, "/tmp/procio-test-{d}.txt", .{std.c.getpid()});
    var z: [64:0]u8 = @splat(0);
    @memcpy(z[0..name.len], name);
    const fd = std.c.open(&z, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, @as(std.c.mode_t, 0o600));
    try std.testing.expect(fd >= 0);
    defer _ = std.c.unlink(&z);
    var wbuf: [8]u8 = undefined;
    var w: Io.File.Writer = .initStreaming(.{ .handle = fd, .flags = .{ .nonblocking = false } }, lio, &wbuf);
    try w.interface.writeAll("hello, ");
    try w.interface.splatByteAll('x', 20);
    try w.interface.flush();
    _ = std.c.close(fd);
    const data = try Io.Dir.cwd().readFileAlloc(lio, name, std.testing.allocator, .limited(1 << 16));
    defer std.testing.allocator.free(data);
    try std.testing.expectEqualStrings("hello, xxxxxxxxxxxxxxxxxxxx", data);
    try std.testing.expectError(error.FileNotFound, Io.Dir.cwd().openFile(lio, "/tmp/procio-no-such-file", .{}));
    var r: [16]u8 = undefined;
    lio.random(&r);
    const exe = try std.process.executablePathAlloc(lio, std.testing.allocator);
    defer std.testing.allocator.free(exe);
    try std.testing.expect(std.fs.path.isAbsolute(exe));
    const self_file = try std.process.openExecutable(lio, .{});
    lio.vtable.fileClose(null, &.{self_file});
    const t0 = Io.Clock.awake.now(lio);
    try (Io.Timeout{ .duration = .{ .raw = .fromMilliseconds(2), .clock = .awake } }).sleep(lio);
    try std.testing.expect(Io.Clock.awake.now(lio).nanoseconds - t0.nanoseconds >= 2 * std.time.ns_per_ms);
}
