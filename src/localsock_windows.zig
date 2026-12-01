//! The Windows form of `localsock.zig`: a named pipe.
//!
//! Each instance of the pipe has a security descriptor with a DACL that
//! gives the user of the process each right and no one else a right
//! (`D:P(A;;GA;;;SID)`), and the flag that rejects remote clients. The
//! server end is overlapped, so `Listener.accept` waits on an event with
//! a timeout; a client end from `connect` is a plain handle. After each
//! client, `accept` makes the next instance of the pipe.
//!
//! `writeSecret` makes its folder and its file with the same descriptor.
//!
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Error = @import("localsock.zig").Error;

const BOOL = i32;
const DWORD = u32;
const HANDLE = *anyopaque;
const INVALID: usize = std.math.maxInt(usize);

const OVERLAPPED = extern struct {
    Internal: usize = 0,
    InternalHigh: usize = 0,
    Offset: DWORD = 0,
    OffsetHigh: DWORD = 0,
    hEvent: ?HANDLE = null,
};
const SECURITY_ATTRIBUTES = extern struct { nLength: DWORD = @sizeOf(SECURITY_ATTRIBUTES), lpSecurityDescriptor: ?*anyopaque = null, bInheritHandle: BOOL = 0 };
const SID_AND_ATTRIBUTES = extern struct { Sid: *anyopaque, Attributes: DWORD };

const pipe_access_duplex: DWORD = 0x3;
const file_flag_overlapped: DWORD = 0x40000000;
const file_flag_first_pipe_instance: DWORD = 0x00080000;
const pipe_reject_remote_clients: DWORD = 0x8;
const pipe_unlimited: DWORD = 255;
const generic_read: DWORD = 0x80000000;
const generic_write: DWORD = 0x40000000;
const create_new: DWORD = 1;
const open_existing: DWORD = 3;
const file_share_read: DWORD = 1;
const token_query: DWORD = 0x8;
const token_user: c_int = 1;
const error_io_pending: DWORD = 997;
const error_pipe_connected: DWORD = 535;
const error_pipe_busy: DWORD = 231;
const error_broken_pipe: DWORD = 109;
const error_no_data: DWORD = 232;
const error_pipe_not_connected: DWORD = 233;

/// True for an error of a read that means the other end closed the pipe.
fn closed(e: DWORD) bool {
    return e == error_broken_pipe or e == error_no_data or e == error_pipe_not_connected;
}
const wait_object_0: DWORD = 0;

extern "kernel32" fn CreateNamedPipeW(name: [*:0]const u16, open: DWORD, mode: DWORD, max: DWORD, out_size: DWORD, in_size: DWORD, timeout: DWORD, sa: ?*SECURITY_ATTRIBUTES) callconv(.winapi) HANDLE;
extern "kernel32" fn ConnectNamedPipe(h: HANDLE, ov: ?*OVERLAPPED) callconv(.winapi) BOOL;
extern "kernel32" fn WaitNamedPipeW(name: [*:0]const u16, ms: DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn PeekNamedPipe(h: HANDLE, buf: ?*anyopaque, size: DWORD, read: ?*DWORD, avail: ?*DWORD, left: ?*DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn CreateFileW(name: [*:0]const u16, access: DWORD, share: DWORD, sa: ?*SECURITY_ATTRIBUTES, disp: DWORD, flags: DWORD, tmpl: ?HANDLE) callconv(.winapi) HANDLE;
extern "kernel32" fn CreateDirectoryW(name: [*:0]const u16, sa: ?*SECURITY_ATTRIBUTES) callconv(.winapi) BOOL;
extern "kernel32" fn DeleteFileW(name: [*:0]const u16) callconv(.winapi) BOOL;
extern "kernel32" fn ReadFile(h: HANDLE, buf: [*]u8, n: DWORD, got: ?*DWORD, ov: ?*OVERLAPPED) callconv(.winapi) BOOL;
extern "kernel32" fn WriteFile(h: HANDLE, buf: [*]const u8, n: DWORD, put: ?*DWORD, ov: ?*OVERLAPPED) callconv(.winapi) BOOL;
extern "kernel32" fn GetOverlappedResult(h: HANDLE, ov: *OVERLAPPED, n: *DWORD, wait: BOOL) callconv(.winapi) BOOL;
extern "kernel32" fn CancelIo(h: HANDLE) callconv(.winapi) BOOL;
extern "kernel32" fn CreateEventW(sa: ?*anyopaque, manual: BOOL, initial: BOOL, name: ?[*:0]const u16) callconv(.winapi) ?HANDLE;
extern "kernel32" fn WaitForMultipleObjects(n: DWORD, hs: [*]const HANDLE, all: BOOL, ms: DWORD) callconv(.winapi) DWORD;
extern "kernel32" fn SetEvent(h: HANDLE) callconv(.winapi) BOOL;
extern "kernel32" fn CloseHandle(h: HANDLE) callconv(.winapi) BOOL;
extern "kernel32" fn GetLastError() callconv(.winapi) DWORD;
extern "kernel32" fn GetCurrentProcess() callconv(.winapi) HANDLE;
extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) DWORD;
extern "kernel32" fn GetTickCount64() callconv(.winapi) u64;
extern "kernel32" fn Sleep(ms: DWORD) callconv(.winapi) void;
extern "kernel32" fn LocalFree(p: ?*anyopaque) callconv(.winapi) ?*anyopaque;
extern "advapi32" fn OpenProcessToken(proc: HANDLE, access: DWORD, token: *HANDLE) callconv(.winapi) BOOL;
extern "advapi32" fn GetTokenInformation(token: HANDLE, class: c_int, info: *anyopaque, len: DWORD, ret: *DWORD) callconv(.winapi) BOOL;
extern "advapi32" fn ConvertSidToStringSidW(sid: *anyopaque, out: *?[*:0]u16) callconv(.winapi) BOOL;
extern "advapi32" fn ConvertStringSecurityDescriptorToSecurityDescriptorW(s: [*:0]const u16, rev: DWORD, sd: *?*anyopaque, len: ?*DWORD) callconv(.winapi) BOOL;

const Wide = [512:0]u16;

fn wide(buf: *Wide, s: []const u8) Error![*:0]const u16 {
    const n = std.unicode.utf8ToUtf16Le(buf[0 .. buf.len - 1], s) catch return error.TooLong;
    buf[n] = 0;
    return buf[0..n :0].ptr;
}

fn valid(h: HANDLE) bool {
    return @intFromPtr(h) != INVALID;
}

/// A security descriptor whose DACL names only the user of the
/// process. Free it with `LocalFree`.
fn userDescriptor() Error!*anyopaque {
    var token: HANDLE = undefined;
    if (OpenProcessToken(GetCurrentProcess(), token_query, &token) == 0) return error.Failed;
    defer _ = CloseHandle(token);
    var info: [256]u8 align(8) = undefined;
    var len: DWORD = 0;
    if (GetTokenInformation(token, token_user, &info, info.len, &len) == 0) return error.Failed;
    const user: *const SID_AND_ATTRIBUTES = @ptrCast(&info);
    var sid: ?[*:0]u16 = null;
    if (ConvertSidToStringSidW(user.Sid, &sid) == 0) return error.Failed;
    defer _ = LocalFree(sid);
    const s = std.mem.span(sid.?);
    const head = std.unicode.utf8ToUtf16LeStringLiteral("D:P(A;;GA;;;");
    var sddl: [256:0]u16 = undefined;
    if (head.len + s.len + 1 >= sddl.len) return error.Failed;
    @memcpy(sddl[0..head.len], head);
    @memcpy(sddl[head.len..][0..s.len], s);
    sddl[head.len + s.len] = ')';
    sddl[head.len + s.len + 1] = 0;
    var sd: ?*anyopaque = null;
    if (ConvertStringSecurityDescriptorToSecurityDescriptorW(&sddl, 1, &sd, null) == 0) return error.Failed;
    return sd.?;
}

pub const Listener = struct {
    name: Wide = undefined,
    sd: *anyopaque,
    first: bool = true,
    /// The next instance, before its `ConnectNamedPipe`. A client can
    /// connect to it at once.
    ready: ?HANDLE = null,
    /// The instance that waits for a client, with its event.
    pending: ?HANDLE = null,
    event: HANDLE,
    /// The event of `wake`, so a wait in `accept` ends at once.
    wake_ev: HANDLE,
    ov: OVERLAPPED = .{},

    pub fn open(name: []const u8) Error!Listener {
        const ev = CreateEventW(null, 1, 0, null) orelse return error.Failed;
        errdefer _ = CloseHandle(ev);
        const wake_ev = CreateEventW(null, 1, 0, null) orelse return error.Failed;
        errdefer _ = CloseHandle(wake_ev);
        var l: Listener = .{ .sd = try userDescriptor(), .event = ev, .wake_ev = wake_ev };
        errdefer _ = LocalFree(l.sd);
        _ = try wide(&l.name, name);
        l.ready = try l.instance();
        return l;
    }

    fn instance(l: *Listener) Error!HANDLE {
        var sa: SECURITY_ATTRIBUTES = .{ .lpSecurityDescriptor = l.sd };
        const flags = pipe_access_duplex | file_flag_overlapped | (if (l.first) file_flag_first_pipe_instance else 0);
        const h = CreateNamedPipeW(&l.name, flags, pipe_reject_remote_clients, pipe_unlimited, 64 << 10, 64 << 10, 0, &sa);
        if (!valid(h)) return error.Failed;
        l.first = false;
        return h;
    }

    /// The next client, or null when none came in `ms` milliseconds.
    /// `l` must not move while an instance waits.
    pub fn accept(l: *Listener, ms: i32) Error!?Conn {
        if (l.pending == null) {
            const h = l.ready orelse try l.instance();
            l.ready = null;
            l.ov = .{ .hEvent = l.event };
            if (ConnectNamedPipe(h, &l.ov) == 0) {
                switch (GetLastError()) {
                    error_io_pending => {
                        l.pending = h;
                    },
                    error_pipe_connected => return .{ .h = h, .server = true },
                    else => {
                        _ = CloseHandle(h);
                        return error.Failed;
                    },
                }
            } else return .{ .h = h, .server = true };
        }
        const both = [2]HANDLE{ l.event, l.wake_ev };
        if (WaitForMultipleObjects(2, &both, 0, @intCast(@max(ms, 0))) != wait_object_0) return null;
        const h = l.pending.?;
        l.pending = null;
        var n: DWORD = 0;
        if (GetOverlappedResult(h, &l.ov, &n, 0) == 0) {
            _ = CloseHandle(h);
            return null;
        }
        return .{ .h = h, .server = true };
    }

    /// Ends a wait of `accept` in another thread, and each later one.
    pub fn wake(l: *Listener) void {
        _ = SetEvent(l.wake_ev);
    }

    pub fn close(l: *Listener) void {
        _ = CloseHandle(l.wake_ev);
        if (l.ready) |h| _ = CloseHandle(h);
        if (l.pending) |h| {
            _ = CancelIo(h);
            _ = CloseHandle(h);
        }
        _ = CloseHandle(l.event);
        _ = LocalFree(l.sd);
    }
};

pub const Conn = struct {
    h: HANDLE,
    /// A server end is overlapped.
    server: bool = false,

    fn io(c: *Conn, comptime write_op: bool, buf: if (write_op) []const u8 else []u8) Error!usize {
        const len: DWORD = @intCast(@min(buf.len, 1 << 20));
        var n: DWORD = 0;
        if (!c.server) {
            const okv = if (write_op) WriteFile(c.h, buf.ptr, len, &n, null) else ReadFile(c.h, buf.ptr, len, &n, null);
            if (okv == 0) return if (!write_op and closed(GetLastError())) 0 else error.Failed;
            return n;
        }
        const ev = CreateEventW(null, 1, 0, null) orelse return error.Failed;
        defer _ = CloseHandle(ev);
        var ov: OVERLAPPED = .{ .hEvent = ev };
        const okv = if (write_op) WriteFile(c.h, buf.ptr, len, null, &ov) else ReadFile(c.h, buf.ptr, len, null, &ov);
        if (okv == 0) {
            const e = GetLastError();
            if (closed(e) and !write_op) return 0;
            if (e != error_io_pending) return error.Failed;
        }
        if (GetOverlappedResult(c.h, &ov, &n, 1) == 0) {
            return if (!write_op and closed(GetLastError())) 0 else error.Failed;
        }
        return n;
    }

    /// The bytes read, at most `buf.len`; 0 at the end.
    pub fn read(c: *Conn, buf: []u8) Error!usize {
        return c.io(false, buf);
    }

    pub fn write(c: *Conn, bytes: []const u8) Error!usize {
        const n = try c.io(true, bytes);
        if (n == 0) return error.Failed;
        return n;
    }

    /// True when a read does not block: data or the end came in `ms`.
    pub fn wait(c: *Conn, ms: i32) bool {
        const end = GetTickCount64() + @as(u64, @intCast(@max(ms, 0)));
        while (true) {
            var avail: DWORD = 0;
            if (PeekNamedPipe(c.h, null, 0, null, &avail, null) == 0) return true;
            if (avail > 0) return true;
            const now = GetTickCount64();
            if (now >= end) return false;
            Sleep(@intCast(@min(end - now, 10)));
        }
    }

    pub fn close(c: *Conn) void {
        _ = CloseHandle(c.h);
    }
};

pub fn connect(name: []const u8) Error!Conn {
    var buf: Wide = undefined;
    const w = try wide(&buf, name);
    var tries: u32 = 0;
    while (true) : (tries += 1) {
        const h = CreateFileW(w, generic_read | generic_write, 0, null, open_existing, 0, null);
        if (valid(h)) return .{ .h = h };
        if (GetLastError() != error_pipe_busy or tries == 3) return error.Failed;
        _ = WaitNamedPipeW(w, 1000);
    }
}

/// Writes `bytes` to a new file `path`, in a folder that it makes. The
/// folder and the file get the descriptor of the user.
pub fn writeSecret(path: []const u8, bytes: []const u8) Error!void {
    const sd = try userDescriptor();
    defer _ = LocalFree(sd);
    var sa: SECURITY_ATTRIBUTES = .{ .lpSecurityDescriptor = sd };
    var buf: Wide = undefined;
    if (std.fs.path.dirname(path)) |d| _ = CreateDirectoryW(try wide(&buf, d), &sa);
    const w = try wide(&buf, path);
    _ = DeleteFileW(w);
    const h = CreateFileW(w, generic_write, 0, &sa, create_new, 0x80, null);
    if (!valid(h)) return error.Failed;
    defer _ = CloseHandle(h);
    var off: usize = 0;
    while (off < bytes.len) {
        var n: DWORD = 0;
        if (WriteFile(h, bytes[off..].ptr, @intCast(bytes.len - off), &n, null) == 0 or n == 0) return error.Failed;
        off += n;
    }
}

/// Makes the folder `dir` with the descriptor of the user when it does
/// not exist. A pipe has no folder; the folder of a token file is in
/// the profile of the user.
pub fn privateDir(dir: []const u8) Error!void {
    const sd = try userDescriptor();
    defer _ = LocalFree(sd);
    var sa: SECURITY_ATTRIBUTES = .{ .lpSecurityDescriptor = sd };
    var buf: Wide = undefined;
    _ = CreateDirectoryW(try wide(&buf, dir), &sa);
}

/// Reads at most `out.len` bytes of the file `path`.
pub fn readSecret(path: []const u8, out: []u8) Error![]u8 {
    var buf: Wide = undefined;
    const h = CreateFileW(try wide(&buf, path), generic_read, file_share_read, null, open_existing, 0, null);
    if (!valid(h)) return error.Failed;
    defer _ = CloseHandle(h);
    var off: usize = 0;
    while (off < out.len) {
        var n: DWORD = 0;
        if (ReadFile(h, out[off..].ptr, @intCast(out.len - off), &n, null) == 0) return error.Failed;
        if (n == 0) break;
        off += n;
    }
    return out[0..off];
}

/// Removes the file `path`; a missing file is no error.
pub fn remove(path: []const u8) void {
    var buf: Wide = undefined;
    _ = DeleteFileW(wide(&buf, path) catch return);
}

/// The id of the process.
pub fn pid() u32 {
    return GetCurrentProcessId();
}
