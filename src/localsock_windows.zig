//! The Windows form of `localsock.zig`: a named pipe.
//!
//! Each instance of the pipe has a security descriptor with the user of
//! the process as its owner and a DACL that gives the user each right and
//! no one else a right (`O:SID D:P(A;;GA;;;SID)`), and the flag that
//! rejects remote clients. The server end is overlapped, so
//! `Listener.accept` waits on an event with a timeout; a client end from
//! `connect` is a plain handle. After each client, `accept` makes the
//! next instance of the pipe.
//!
//! `accept` closes a client whose process has another user. `connect`
//! opens the pipe at the identification level of `client_flags`, so the
//! server can read the user of the client and cannot act as it, and gives
//! error.Unsafe for a pipe of another owner: another user can make a pipe
//! of the name before the service starts.
//!
//! `writeSecret` makes its folder and its file with the same descriptor.
//!
//! Copyright (c) 2026 Jeremy Collins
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
const security_sqos_present: DWORD = 0x00100000;
const security_identification: DWORD = 0x00010000;
/// The flags of `CreateFileW` for the client end.
pub const client_flags: DWORD = security_sqos_present | security_identification;
const process_query_limited: DWORD = 0x1000;
const se_file_object: c_int = 1;
const se_kernel_object: c_int = 6;
const owner_security_information: DWORD = 1;
const dacl_security_information: DWORD = 4;
const file_attribute_directory: DWORD = 0x10;
const file_attribute_reparse_point: DWORD = 0x400;
const invalid_attributes: DWORD = 0xffffffff;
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
extern "kernel32" fn GetNamedPipeClientProcessId(h: HANDLE, pid: *DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn OpenProcess(access: DWORD, inherit: BOOL, pid: DWORD) callconv(.winapi) ?HANDLE;
extern "kernel32" fn GetFileAttributesW(name: [*:0]const u16) callconv(.winapi) DWORD;
extern "kernel32" fn RemoveDirectoryW(name: [*:0]const u16) callconv(.winapi) BOOL;
extern "advapi32" fn GetSecurityInfo(h: HANDLE, kind: c_int, info: DWORD, owner: ?*?*anyopaque, group: ?*?*anyopaque, dacl: ?*?*anyopaque, sacl: ?*?*anyopaque, sd: *?*anyopaque) callconv(.winapi) DWORD;
extern "advapi32" fn GetNamedSecurityInfoW(name: [*:0]const u16, kind: c_int, info: DWORD, owner: ?*?*anyopaque, group: ?*?*anyopaque, dacl: ?*?*anyopaque, sacl: ?*?*anyopaque, sd: *?*anyopaque) callconv(.winapi) DWORD;
extern "advapi32" fn EqualSid(a: *anyopaque, b: *anyopaque) callconv(.winapi) BOOL;
extern "advapi32" fn GetAce(acl: *anyopaque, index: DWORD, ace: *?*anyopaque) callconv(.winapi) BOOL;
extern "advapi32" fn IsWellKnownSid(sid: *anyopaque, kind: c_int) callconv(.winapi) BOOL;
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

const TokenInfo = [256]u8;

/// The SID of the user of the token of the process `proc`, in `info`, or
/// null.
fn tokenUser(proc: HANDLE, info: *align(8) TokenInfo) ?*anyopaque {
    var token: HANDLE = undefined;
    if (OpenProcessToken(proc, token_query, &token) == 0) return null;
    defer _ = CloseHandle(token);
    var len: DWORD = 0;
    if (GetTokenInformation(token, token_user, info, info.len, &len) == 0) return null;
    const user: *const SID_AND_ATTRIBUTES = @ptrCast(info);
    return user.Sid;
}

/// True when `sid` is the user of this process.
fn isUser(sid: *anyopaque) bool {
    var info: TokenInfo align(8) = undefined;
    const me = tokenUser(GetCurrentProcess(), &info) orelse return false;
    return EqualSid(me, sid) != 0;
}

/// True when the owner of the kernel object `h` is the user.
fn ownerIsUser(h: HANDLE) bool {
    var owner: ?*anyopaque = null;
    var sd: ?*anyopaque = null;
    if (GetSecurityInfo(h, se_kernel_object, owner_security_information, &owner, null, null, null, &sd) != 0) return false;
    defer _ = LocalFree(sd);
    return isUser(owner orelse return false);
}

/// True when the process at the client end of the pipe `h` has the user
/// of this process. A process that this process cannot query fails.
fn clientIsUser(h: HANDLE) bool {
    var id: DWORD = 0;
    if (GetNamedPipeClientProcessId(h, &id) == 0) return false;
    const proc = OpenProcess(process_query_limited, 0, id) orelse return false;
    defer _ = CloseHandle(proc);
    var info: TokenInfo align(8) = undefined;
    return isUser(tokenUser(proc, &info) orelse return false);
}

/// A security descriptor with the user of the process as its owner and a
/// DACL that names only the user. Free it with `LocalFree`.
fn userDescriptor() Error!*anyopaque {
    var info: TokenInfo align(8) = undefined;
    const user = tokenUser(GetCurrentProcess(), &info) orelse return error.Failed;
    var sid: ?[*:0]u16 = null;
    if (ConvertSidToStringSidW(user, &sid) == 0) return error.Failed;
    defer _ = LocalFree(sid);
    const s = std.mem.span(sid.?);
    var sddl: [512:0]u16 = undefined;
    var n: usize = 0;
    const parts = [_][]const u16{ std.unicode.utf8ToUtf16LeStringLiteral("O:"), s, std.unicode.utf8ToUtf16LeStringLiteral("D:P(A;;GA;;;"), s, std.unicode.utf8ToUtf16LeStringLiteral(")") };
    for (parts) |part| {
        if (n + part.len >= sddl.len) return error.Failed;
        @memcpy(sddl[n..][0..part.len], part);
        n += part.len;
    }
    sddl[n] = 0;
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
                    error_pipe_connected => return checked(h),
                    else => {
                        _ = CloseHandle(h);
                        return error.Failed;
                    },
                }
            } else return checked(h);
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
        return checked(h);
    }

    /// The connection of the instance `h`, or null for a client of
    /// another user, whose instance closes.
    fn checked(h: HANDLE) ?Conn {
        if (!clientIsUser(h)) {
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
        const h = CreateFileW(w, generic_read | generic_write, 0, null, open_existing, client_flags, null);
        if (valid(h)) {
            if (!ownerIsUser(h)) {
                _ = CloseHandle(h);
                return error.Unsafe;
            }
            return .{ .h = h };
        }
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

/// Checks the folder `dir` and makes none: a folder that is no reparse
/// point, with the user as its owner. A client checks the folder of the
/// token of a default address before it reads the token there.
pub fn checkDir(dir: []const u8) Error!void {
    var buf: Wide = undefined;
    const w = try wide(&buf, dir);
    const attrs = GetFileAttributesW(w);
    if (attrs == invalid_attributes) return error.Failed;
    if (attrs & file_attribute_directory == 0 or attrs & file_attribute_reparse_point != 0) return error.Unsafe;
    var owner: ?*anyopaque = null;
    var sd: ?*anyopaque = null;
    if (GetNamedSecurityInfoW(w, se_file_object, owner_security_information, &owner, null, null, null, &sd) != 0) return error.Failed;
    defer _ = LocalFree(sd);
    if (!isUser(owner orelse return error.Unsafe)) return error.Unsafe;
}

/// Checks the file `path`: a file that is no folder and no reparse point,
/// with the user as its owner. The `ztcl` program reads its store of answers only
/// from such a file.
pub fn checkFile(path: []const u8) Error!void {
    var buf: Wide = undefined;
    const w = try wide(&buf, path);
    const attrs = GetFileAttributesW(w);
    if (attrs == invalid_attributes) return error.Failed;
    if (attrs & file_attribute_directory != 0 or attrs & file_attribute_reparse_point != 0) return error.Unsafe;
    var owner: ?*anyopaque = null;
    var dacl: ?*anyopaque = null;
    var sd: ?*anyopaque = null;
    if (GetNamedSecurityInfoW(w, se_file_object, owner_security_information | dacl_security_information, &owner, null, &dacl, null, &sd) != 0) return error.Failed;
    defer _ = LocalFree(sd);
    if (!isUser(owner orelse return error.Unsafe)) return error.Unsafe;
    // A NULL DACL gives each user each right.
    if (!othersCannotWrite(dacl orelse return error.Unsafe)) return error.Unsafe;
}

/// The rights that change a file or its DACL: write and append data,
/// WRITE_DAC, WRITE_OWNER, GENERIC_WRITE, and GENERIC_ALL.
const write_rights: DWORD = 0x2 | 0x4 | 0x40000 | 0x80000 | 0x4000_0000 | 0x1000_0000;

/// True when no allow ACE of `dacl` that applies to the file gives a
/// write right to another SID than the user, SYSTEM, the
/// Administrators, or OWNER RIGHTS (the owner, the user). As with the
/// mode 0600 of Linux, which root can still write. A deny ACE gives
/// no right, so the walk skips it.
fn othersCannotWrite(dacl: *anyopaque) bool {
    // ACL: a revision, a pad byte, the size, then the count of ACEs.
    const count = std.mem.readInt(u16, @as(*const [8]u8, @ptrCast(dacl))[4..6], .little);
    var i: DWORD = 0;
    while (i < count) : (i += 1) {
        var ace: ?*anyopaque = null;
        if (GetAce(dacl, i, &ace) == 0) return false;
        // ACE_HEADER: the type, the flags, the size. An allow ACE then
        // has its mask and its SID.
        const head: [*]const u8 = @ptrCast(ace.?);
        const kind = head[0];
        const flags = head[1];
        if (flags & 0x8 != 0) continue; // INHERIT_ONLY_ACE: not on this file
        switch (kind) {
            0x0, 0x9 => {}, // ACCESS_ALLOWED, ACCESS_ALLOWED_CALLBACK
            0x5, 0xB => return false, // the object forms, which a file never has
            else => continue, // a deny, an audit, or a label
        }
        const mask = std.mem.readInt(u32, head[4..8], .little);
        if (mask & write_rights == 0) continue;
        const sid: *anyopaque = @ptrCast(@constCast(head + 8));
        if (isUser(sid)) continue;
        if (IsWellKnownSid(sid, 22) != 0 or IsWellKnownSid(sid, 26) != 0 or IsWellKnownSid(sid, 71) != 0) continue;
        return false;
    }
    return true;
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

test "localsock: a client end opens at the identification level" {
    try std.testing.expectEqual(@as(DWORD, 0x00110000), client_flags);
}

test "localsock: a pipe of the user, its owner, and the folder of a token" {
    var name: [96]u8 = undefined;
    const addr = try std.fmt.bufPrint(&name, "\\\\.\\pipe\\ztcl-localsock-test-{d}", .{pid()});
    var l = try Listener.open(addr);
    defer l.close();
    var c = try connect(addr);
    defer c.close();
    try std.testing.expect(ownerIsUser(c.h));
    var s = (try l.accept(2000)) orelse return error.TestNoClient;
    defer s.close();
    try std.testing.expect(clientIsUser(s.h));
    // A folder that `privateDir` makes passes, and a file is no folder.
    var dir: [96]u8 = undefined;
    const d = try std.fmt.bufPrint(&dir, "ztcl-localsock-test-dir-{d}", .{pid()});
    var wb: Wide = undefined;
    try privateDir(d);
    defer _ = RemoveDirectoryW(wide(&wb, d) catch unreachable);
    try checkDir(d);
    var fb: [128]u8 = undefined;
    const f = try std.fmt.bufPrint(&fb, "{s}\\x", .{d});
    try writeSecret(f, "x");
    defer remove(f);
    try std.testing.expectError(error.Unsafe, checkDir(f));
}

test "localsock: a file that another user can write is no file of the answers" {
    var dir: [96]u8 = undefined;
    const d = try std.fmt.bufPrint(&dir, "ztcl-localsock-acl-{d}", .{pid()});
    var wb: Wide = undefined;
    try privateDir(d);
    defer _ = RemoveDirectoryW(wide(&wb, d) catch unreachable);

    // The file of `writeSecret`: a protected DACL of the user only.
    // Each path that a defer removes has a buffer of its own.
    var mine_buf: [128]u8 = undefined;
    const mine = try std.fmt.bufPrint(&mine_buf, "{s}\\mine", .{d});
    try writeSecret(mine, "x");
    defer remove(mine);
    try checkFile(mine);

    // A file with the DACL of an SDDL string after the user's own ACE.
    var info: TokenInfo align(8) = undefined;
    const user = tokenUser(GetCurrentProcess(), &info) orelse return error.TestUnexpectedResult;
    var sid_text: ?[*:0]u16 = null;
    if (ConvertSidToStringSidW(user, &sid_text) == 0) return error.TestUnexpectedResult;
    defer _ = LocalFree(sid_text);
    const sid = try std.unicode.utf16LeToUtf8Alloc(std.testing.allocator, std.mem.span(sid_text.?));
    defer std.testing.allocator.free(sid);
    const Case = struct { dacl: []const u8, safe: bool };
    const cases = [_]Case{
        .{ .dacl = "(A;;FR;;;WD)", .safe = true }, // Everyone reads
        .{ .dacl = "(A;;FA;;;SY)(A;;FA;;;BA)", .safe = true }, // SYSTEM and the Administrators
        .{ .dacl = "(D;;FW;;;WD)", .safe = true }, // a deny
        .{ .dacl = "(A;OIIO;FW;;;WD)", .safe = true }, // inherit only: not on this file
        .{ .dacl = "(A;;FW;;;WD)", .safe = false }, // Everyone writes
        .{ .dacl = "(A;;0x4;;;WD)", .safe = false }, // Everyone appends
        .{ .dacl = "(A;;WD;;;WD)", .safe = false }, // Everyone changes the DACL
        .{ .dacl = "(A;;GA;;;BU)", .safe = false }, // the Users group
    };
    var fb: [128]u8 = undefined;
    for (cases, 0..) |c, k| {
        const sddl = try std.fmt.allocPrint(std.testing.allocator, "O:{s}D:P(A;;FA;;;{s}){s}", .{ sid, sid, c.dacl });
        defer std.testing.allocator.free(sddl);
        const path = try std.fmt.bufPrint(&fb, "{s}\\case{d}", .{ d, k });
        try makeWithDescriptor(path, sddl);
        defer remove(path);
        if (c.safe) {
            try checkFile(path);
        } else {
            try std.testing.expectError(error.Unsafe, checkFile(path));
        }
    }
    // A NULL DACL gives each user each right.
    var open_buf: [128]u8 = undefined;
    const open_path = try std.fmt.bufPrint(&open_buf, "{s}\\open", .{d});
    const open_sddl = try std.fmt.allocPrint(std.testing.allocator, "O:{s}D:NO_ACCESS_CONTROL", .{sid});
    defer std.testing.allocator.free(open_sddl);
    try makeWithDescriptor(open_path, open_sddl);
    defer remove(open_path);
    try std.testing.expectError(error.Unsafe, checkFile(open_path));
}

/// Makes the new file `path` with the security descriptor of `sddl`.
fn makeWithDescriptor(path: []const u8, sddl: []const u8) !void {
    const w = try std.unicode.utf8ToUtf16LeAllocZ(std.testing.allocator, sddl);
    defer std.testing.allocator.free(w);
    var sd: ?*anyopaque = null;
    if (ConvertStringSecurityDescriptorToSecurityDescriptorW(w.ptr, 1, &sd, null) == 0) return error.TestUnexpectedResult;
    defer _ = LocalFree(sd);
    var sa: SECURITY_ATTRIBUTES = .{ .lpSecurityDescriptor = sd };
    var buf: Wide = undefined;
    const h = CreateFileW(try wide(&buf, path), generic_write, 0, &sa, create_new, 0x80, null);
    if (!valid(h)) return error.TestUnexpectedResult;
    _ = CloseHandle(h);
}
