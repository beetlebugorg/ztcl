//! The terminal of the line editor: raw mode, the window size, input
//! with a timeout, and the resize signal.
//!
//! On Linux and macOS, raw mode is termios with no echo, no canonical
//! input, no signals from keys, and no translation of CR, so the editor
//! sees each key. Output keeps its translation. `restore` puts back the
//! mode of the start, also before the shell runs a command or an editor.
//! SIGWINCH sets a flag, and the next read returns so the editor draws
//! again. The window size comes from TIOCGWINSZ. On Linux `getAttr` and
//! `setAttr` use the ioctls TCGETS and TCSETS* of the kernel, not
//! `tcgetattr` of the C library: `std.posix.termios` has the layout of
//! the kernel (44 bytes on x86_64), and the `struct termios` of glibc has
//! 32 control characters (60 bytes). glibc `tcgetattr` wrote 16 bytes past
//! the end of the Zig value, and in ReleaseSafe the stack protector
//! stopped the program at the start of the shell (ztk#922).
//!
//! On Windows, raw mode turns off line input and echo on the console,
//! and turns on the virtual terminal input and output modes, so the
//! console gives the same key sequences and reads the same escape
//! sequences as a terminal of Unix. The size comes from the screen
//! buffer of the console, and the shell reads it again before each draw.
//! This part was written without a Windows machine and has no test.
//!
//! An embedder with a terminal of its own sets `out`, `cols`, and
//! `rows`. Then the output goes to `out`, the size is `cols` by `rows`,
//! and raw mode does nothing. `ztk::terminal -shell` uses this form.
//!
//! The terminal is interactive when standard input and standard output
//! are a terminal and TERM is not "dumb". Each other case gets plain
//! line input in the shell.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const posix = std.posix;

const is_win = builtin.os.tag == .windows;

pub const Out = @import("term_web.zig").Out;

/// The termios of a terminal, read with TCGETS on Linux.
pub fn getAttr(fd: posix.fd_t) !posix.termios {
    if (comptime builtin.os.tag != .linux) return posix.tcgetattr(fd);
    const linux = std.os.linux;
    // TCGETS fills the kernel struct termios, the start of this value.
    var t: linux.termios = std.mem.zeroes(linux.termios);
    while (true) switch (linux.errno(linux.tcgetattr(fd, &t))) {
        .SUCCESS => return t,
        .INTR => continue,
        else => return error.NotATerminal,
    };
}

/// Sets the termios of a terminal with TCSETSF (after a flush of the input) on Linux.
pub fn setAttr(fd: posix.fd_t, t: posix.termios) !void {
    return setAttrWhen(fd, t, .FLUSH);
}

/// Sets the termios of a terminal. `.DRAIN` keeps the input that no
/// program read yet, and `.FLUSH` drops it.
fn setAttrWhen(fd: posix.fd_t, t: posix.termios, when: posix.TCSA) !void {
    if (comptime builtin.os.tag != .linux) return posix.tcsetattr(fd, when, t);
    const linux = std.os.linux;
    while (true) switch (linux.errno(linux.tcsetattr(fd, when, &t))) {
        .SUCCESS => return,
        .INTR => continue,
        else => return error.NotATerminal,
    };
}

pub const Term = struct {
    /// The output of an embedder, or null for standard output.
    out: ?Out = null,
    /// The size with `out`.
    cols: usize = 80,
    rows: usize = 24,
    in_fd: posix.fd_t,
    out_fd: posix.fd_t,
    saved: if (is_win) [2]u32 else ?posix.termios = if (is_win) .{ 0, 0 } else null,
    /// The code pages of the console input and output before raw mode.
    saved_cp: [2]u32 = .{ 0, 0 },
    raw_on: bool = false,
    /// True to keep the keys that a person typed before a change of the
    /// mode, for a program that reads one line after the other.
    keep_input: bool = false,

    pub fn init() Term {
        return .{ .in_fd = if (is_win) std.os.windows.peb().ProcessParameters.hStdInput else 0, .out_fd = if (is_win) std.os.windows.peb().ProcessParameters.hStdOutput else 1 };
    }

    pub fn enableRaw(t: *Term) bool {
        if (t.raw_on or t.out != null) return true;
        if (comptime is_win) {
            var in_mode: u32 = 0;
            var out_mode: u32 = 0;
            if (GetConsoleMode(t.in_fd, &in_mode) == 0 or GetConsoleMode(t.out_fd, &out_mode) == 0) return false;
            t.saved = .{ in_mode, out_mode };
            // No line input, no echo, no processed input; VT input.
            const in_raw = (in_mode & ~@as(u32, 0x0002 | 0x0004 | 0x0001)) | 0x0200;
            // VT processing and no auto return.
            const out_raw = out_mode | 0x0004 | 0x0001;
            if (SetConsoleMode(t.in_fd, in_raw) == 0) return false;
            _ = SetConsoleMode(t.out_fd, out_raw);
            // UTF-8 both ways: a character of more than one byte is then one
            // character, and the column of the next one is right.
            t.saved_cp = .{ GetConsoleCP(), GetConsoleOutputCP() };
            _ = SetConsoleCP(65001);
            _ = SetConsoleOutputCP(65001);
            t.raw_on = true;
            return true;
        }
        const old = getAttr(t.in_fd) catch return false;
        t.saved = old;
        var raw = old;
        raw.lflag.ECHO = false;
        raw.lflag.ICANON = false;
        raw.lflag.ISIG = false;
        raw.lflag.IEXTEN = false;
        raw.iflag.IXON = false;
        raw.iflag.ICRNL = false;
        raw.iflag.BRKINT = false;
        raw.iflag.INPCK = false;
        raw.iflag.ISTRIP = false;
        raw.cc[@backingInt(posix.V.MIN)] = 1;
        raw.cc[@backingInt(posix.V.TIME)] = 0;
        setAttrWhen(t.in_fd, raw, if (t.keep_input) .DRAIN else .FLUSH) catch return false;
        t.raw_on = true;
        return true;
    }

    pub fn restore(t: *Term) void {
        if (!t.raw_on) return;
        t.raw_on = false;
        if (comptime is_win) {
            _ = SetConsoleMode(t.in_fd, t.saved[0]);
            _ = SetConsoleMode(t.out_fd, t.saved[1]);
            if (t.saved_cp[0] != 0) _ = SetConsoleCP(t.saved_cp[0]);
            if (t.saved_cp[1] != 0) _ = SetConsoleOutputCP(t.saved_cp[1]);
            return;
        }
        if (t.saved) |s| setAttrWhen(t.in_fd, s, if (t.keep_input) .DRAIN else .FLUSH) catch {};
    }

    /// The width and the height of the window, or 80 by 24.
    pub fn size(t: *const Term) struct { cols: usize, rows: usize } {
        if (t.out != null) return .{ .cols = t.cols, .rows = t.rows };
        if (comptime is_win) {
            var info: ConsoleInfo = undefined;
            if (GetConsoleScreenBufferInfo(t.out_fd, &info) == 0) return .{ .cols = 80, .rows = 24 };
            return .{ .cols = @intCast(@max(1, info.window[2] - info.window[0] + 1)), .rows = @intCast(@max(1, info.window[3] - info.window[1] + 1)) };
        }
        var ws: posix.winsize = undefined;
        const rc = posix.system.ioctl(t.out_fd, posix.T.IOCGWINSZ, @intFromPtr(&ws));
        if (posix.errno(rc) != .SUCCESS or ws.col == 0) return .{ .cols = 80, .rows = 24 };
        return .{ .cols = ws.col, .rows = ws.row };
    }

    /// Reads input. Waits at most `timeout_ms` (-1: no limit). Gives 0
    /// bytes at the end of the time or after a resize, and null at the
    /// end of the input.
    pub fn read(t: *Term, buf: []u8, timeout_ms: i32) ?usize {
        if (comptime is_win) {
            if (timeout_ms >= 0 and WaitForSingleObject(t.in_fd, @intCast(timeout_ms)) != 0) return 0;
            // An event that is no key press, such as a change of focus or
            // of the size, also wakes the wait, and then ReadFile would
            // wait for a key. Such events go away here, and the read gives
            // 0 bytes, as at the end of the time.
            if (timeout_ms >= 0 and !keyWaits(t.in_fd)) return 0;
            var n: u32 = 0;
            if (ReadFile(t.in_fd, buf.ptr, @intCast(buf.len), &n, null) == 0) return null;
            if (n == 0) return null;
            return n;
        }
        var fds = [1]posix.pollfd{.{ .fd = t.in_fd, .events = posix.POLL.IN, .revents = 0 }};
        // poll of std makes the old call on x86_64, which Android refuses.
        const r = if (comptime builtin.os.tag == .linux) blk: {
            const rc = @import("../linux_calls.zig").poll(&fds, 1, timeout_ms);
            if (std.os.linux.errno(rc) != .SUCCESS) return 0;
            break :blk rc;
        } else posix.poll(&fds, timeout_ms) catch |err| switch (err) {
            else => return 0,
        };
        if (r == 0) return 0;
        const n = posix.read(t.in_fd, buf) catch |err| switch (err) {
            error.WouldBlock => return 0,
            else => return null,
        };
        if (n == 0) return null;
        return n;
    }

    pub fn write(t: *Term, bytes: []const u8) void {
        if (t.out) |o| return o.write(o.ctx, bytes);
        var at: usize = 0;
        while (at < bytes.len) {
            if (comptime is_win) {
                // A console takes UTF-16, so a character of more than one
                // byte does not depend on the code page. A pipe or a file
                // takes the bytes.
                if (writeConsole(t.out_fd, bytes[at..])) |used| {
                    at += used;
                    continue;
                }
                var n: u32 = 0;
                if (WriteFile(t.out_fd, bytes[at..].ptr, @intCast(bytes.len - at), &n, null) == 0) return;
                at += n;
                continue;
            }
            const rc = posix.system.write(t.out_fd, bytes[at..].ptr, bytes.len - at);
            switch (posix.errno(rc)) {
                .SUCCESS => at += @intCast(rc),
                .INTR, .AGAIN => continue,
                else => return,
            }
        }
    }
};

/// Set by SIGWINCH. The shell reads and clears it.
pub var resized = std.atomic.Value(bool).init(false);

fn onWinch(_: posix.SIG) callconv(.c) void {
    resized.store(true, .release);
}

/// Installs the handler of SIGWINCH, with no SA_RESTART, so a wait for
/// input ends at a resize.
pub fn watchResize() void {
    if (comptime is_win) return;
    const act: posix.Sigaction = .{ .handler = .{ .handler = onWinch }, .mask = posix.sigemptyset(), .flags = 0 };
    posix.sigaction(.WINCH, &act, null);
}

/// True when the shell can use the line editor.
pub fn interactive(io: std.Io, env_term: ?[]const u8) bool {
    if (env_term) |v| {
        if (std.mem.eql(u8, v, "dumb")) return false;
    }
    if (comptime is_win) {
        var m: u32 = 0;
        const t = Term.init();
        return GetConsoleMode(t.in_fd, &m) != 0 and GetConsoleMode(t.out_fd, &m) != 0;
    }
    const in_tty = std.Io.File.stdin().isTty(io) catch false;
    const out_tty = std.Io.File.stdout().isTty(io) catch false;
    return in_tty and out_tty;
}

// ---- kernel32 ----

const HANDLE = if (is_win) std.os.windows.HANDLE else *anyopaque;
const ConsoleInfo = extern struct { size: [2]i16, cursor: [2]i16, attr: u16, window: [4]i16, max: [2]i16 };
extern "kernel32" fn GetConsoleMode(h: HANDLE, mode: *u32) callconv(.winapi) i32;
extern "kernel32" fn SetConsoleMode(h: HANDLE, mode: u32) callconv(.winapi) i32;
extern "kernel32" fn GetConsoleScreenBufferInfo(h: HANDLE, info: *ConsoleInfo) callconv(.winapi) i32;
extern "kernel32" fn WaitForSingleObject(h: HANDLE, ms: u32) callconv(.winapi) u32;
extern "kernel32" fn ReadFile(h: HANDLE, buf: [*]u8, n: u32, got: *u32, ov: ?*anyopaque) callconv(.winapi) i32;
extern "kernel32" fn GetConsoleCP() callconv(.winapi) u32;
extern "kernel32" fn GetConsoleOutputCP() callconv(.winapi) u32;
extern "kernel32" fn SetConsoleCP(cp: u32) callconv(.winapi) i32;
extern "kernel32" fn SetConsoleOutputCP(cp: u32) callconv(.winapi) i32;
extern "kernel32" fn PeekConsoleInputW(h: HANDLE, recs: [*]InputRecord, n: u32, got: *u32) callconv(.winapi) i32;
extern "kernel32" fn ReadConsoleInputW(h: HANDLE, recs: [*]InputRecord, n: u32, got: *u32) callconv(.winapi) i32;

extern "kernel32" fn WriteConsoleW(h: HANDLE, buf: [*]const u16, n: u32, put: *u32, reserved: ?*anyopaque) callconv(.winapi) i32;

/// Writes a part of `bytes` that ends on a whole character to the console
/// as UTF-16, and gives the bytes written, or null when `h` is no console.
fn writeConsole(h: HANDLE, bytes: []const u8) ?usize {
    var wide: [2048]u16 = undefined;
    var end = @min(bytes.len, wide.len);
    // The part ends before a character that it would cut.
    while (end > 0 and end < bytes.len and bytes[end] & 0xc0 == 0x80) end -= 1;
    if (end == 0) end = @min(bytes.len, 4);
    const n = std.unicode.utf8ToUtf16Le(&wide, bytes[0..end]) catch return null;
    var put: u32 = 0;
    if (WriteConsoleW(h, &wide, @intCast(n), &put, null) == 0) return null;
    return end;
}

/// An INPUT_RECORD of the console: a KEY_EVENT (1) has `key_down` and
/// the character first in its union.
const InputRecord = extern struct {
    kind: u16,
    _pad: u16 = 0,
    key_down: i32,
    rest: [12]u8,
};

/// True when the console input has a key press. Each other event before
/// the first key press goes out of the queue.
fn keyWaits(h: HANDLE) bool {
    var recs: [32]InputRecord = undefined;
    var n: u32 = 0;
    if (PeekConsoleInputW(h, &recs, recs.len, &n) == 0) return true;
    var lead: u32 = 0;
    while (lead < n) : (lead += 1) {
        if (recs[lead].kind == 1 and recs[lead].key_down != 0) return true;
    }
    if (n > 0) _ = ReadConsoleInputW(h, &recs, n, &n);
    return false;
}
extern "kernel32" fn WriteFile(h: HANDLE, buf: [*]const u8, n: u32, put: *u32, ov: ?*anyopaque) callconv(.winapi) i32;

test "term: getAttr and setAttr of a pty write nothing past the termios" {
    if (comptime builtin.os.tag != .linux) return error.SkipZigTest;
    const linux = std.os.linux;
    const flags: linux.O = .{ .ACCMODE = .RDWR, .NOCTTY = true, .CLOEXEC = true };
    const mr = @import("../linux_calls.zig").open("/dev/ptmx", flags, 0);
    if (linux.errno(mr) != .SUCCESS) return error.SkipZigTest;
    const m: posix.fd_t = @intCast(mr);
    defer _ = linux.close(m);
    var unlock: c_int = 0;
    if (linux.errno(linux.ioctl(m, linux.T.IOCSPTLCK, @intFromPtr(&unlock))) != .SUCCESS) return error.SkipZigTest;
    var n: c_uint = 0;
    if (linux.errno(linux.ioctl(m, linux.T.IOCGPTN, @intFromPtr(&n))) != .SUCCESS) return error.SkipZigTest;
    var name_buf: [32]u8 = undefined;
    const name = try std.fmt.bufPrintSentinel(&name_buf, "/dev/pts/{d}", .{n}, 0);
    const sr = @import("../linux_calls.zig").open(name, flags, 0);
    if (linux.errno(sr) != .SUCCESS) return error.SkipZigTest;
    const s: posix.fd_t = @intCast(sr);
    defer _ = linux.close(s);
    // A guard after the value: glibc tcgetattr wrote 16 bytes into it.
    var box: extern struct { t: posix.termios, guard: [32]u8 } = undefined;
    box.guard = @splat(0xAA);
    box.t = try getAttr(s);
    try std.testing.expect(std.mem.allEqual(u8, &box.guard, 0xAA));
    var raw = box.t;
    raw.lflag.ECHO = false;
    try setAttr(s, raw);
    try std.testing.expect(!(try getAttr(s)).lflag.ECHO);
    try setAttr(s, box.t);
    try std.testing.expect((try getAttr(s)).lflag.ECHO == box.t.lflag.ECHO);
}
