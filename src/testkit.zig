//! Helpers of the unit tests of several files: the result of a script
//! as text, a fake clock of the event loop, the folders of a test, and a
//! server that sends with no pause.
//!
//! A test that makes a folder in `.zig-cache` passes its script or path
//! through `own`, which adds the pid of the test program to each name
//! `ztcl-NAME` after `.zig-cache/` or `.zig-cache ` (the form of `file
//! join`). Two test programs of one tree at the same time then use
//! their own folders: with one name, the start of a test in one deleted
//! the folder of the other.
//!
//! `eval` prints the script and its error when the script fails, so the
//! log of a failed test shows which script failed. The fake clock starts
//! at 0 and moves only when the event loop sleeps, so a test of timers
//! runs at once and gives the same result each time. The tests of one
//! process run one at a time, so they share the clock: a test that reads
//! it sets it to 0 first.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const Interp = @import("interp/interp.zig").Interp;
const tcl = @import("ztcl.zig");

/// The result of `script` as text.
pub fn eval(it: *Interp, script: []const u8) ![]const u8 {
    const v = it.eval(script) catch |e| {
        std.debug.print("error in {s}: {s}\n", .{ script, it.str(it.result) catch "" });
        return e;
    };
    return it.str(v);
}

/// The id of the test program.
pub fn pid() u32 {
    if (@import("builtin").os.tag == .windows) return GetCurrentProcessId();
    if (@import("builtin").os.tag == .wasi) return 0;
    return @intCast(@import("sys.zig").os.getpid());
}
extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) u32;

/// `text` with the pid of the test program after each folder name
/// `ztcl-NAME` of `.zig-cache`, in memory of `a`.
pub fn own(a: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < text.len) {
        const at = std.mem.indexOfPos(u8, text, i, ".zig-cache") orelse break;
        var j = at + ".zig-cache".len;
        if (j < text.len and (text[j] == '/' or text[j] == ' ') and std.mem.startsWith(u8, text[j + 1 ..], "ztcl-")) {
            j += 1;
            while (j < text.len and (std.ascii.isAlphanumeric(text[j]) or text[j] == '-' or text[j] == '_')) j += 1;
            try out.appendSlice(a, text[i..j]);
            try out.print(a, "-{d}", .{pid()});
        } else try out.appendSlice(a, text[i..j]);
        i = j;
    }
    try out.appendSlice(a, text[i..]);
    return out.toOwnedSlice(a);
}

/// `own` with no `.zig-cache/` before each name, for an interpreter whose
/// root folder is `.zig-cache`. The root opens the folder through a link,
/// so the jail stays inside the cache when `.zig-cache` links to a shared
/// cache, as in the worktrees of `./dev start` (#2375).
pub fn ownIn(a: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error![]const u8 {
    const t = try own(a, text);
    defer a.free(t);
    return std.mem.replaceOwned(u8, a, t, ".zig-cache/", "");
}

/// Deletes the folder `.zig-cache/NAME-PID` of `own`, with its content.
pub fn removeOwn(comptime name: []const u8) void {
    var h: Interp = undefined;
    h.init(std.heap.page_allocator) catch return;
    defer h.deinit();
    h.allow(@backingInt(@import("caps.zig").Capability.file)) catch return;
    @import("fsroot.zig").setHost(&h) catch return;
    const script = own(h.alloc(), "file delete -force .zig-cache/" ++ name) catch return;
    _ = h.eval(script) catch {};
}

test "own adds the pid to each folder of .zig-cache" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const want = try std.fmt.allocPrint(a, "file delete .zig-cache/ztcl-x-{d}/a.txt; file join .zig-cache ztcl-y_2-{d}; .zig-cache/tmp/k", .{ pid(), pid() });
    try std.testing.expectEqualStrings(want, try own(a, "file delete .zig-cache/ztcl-x/a.txt; file join .zig-cache ztcl-y_2; .zig-cache/tmp/k"));
}

test "ownIn drops the folder .zig-cache" {
    const a = std.testing.allocator;
    const got = try ownIn(a, "file delete .zig-cache/ztcl-x/a.txt");
    defer a.free(got);
    const want = try std.fmt.allocPrint(a, "file delete ztcl-x-{d}/a.txt", .{pid()});
    defer a.free(want);
    try std.testing.expectEqualStrings(want, got);
}

/// A server on a thread of its own that sends a reply with no pause. A
/// server in the interpreter of a test cannot do that: it sends only
/// while the client waits in the event loop. The server accepts one
/// connection, reads the request, sends `head`, and sends `part` again
/// and again. `part` has at most 8,192 bytes. The server stops when the
/// client closes the connection, and after `ms` in each case, so a test
/// that fails comes to an end.
pub const Flood = struct {
    head: []const u8,
    part: []const u8,
    ms: i64 = 8000,
    listener: std.Io.net.Server = undefined,
    thread: std.Thread = undefined,

    /// Starts the server on 127.0.0.1. Gives its port.
    pub fn start(f: *Flood) !u16 {
        const io = std.testing.io;
        f.listener = try (try std.Io.net.IpAddress.parse("127.0.0.1", 0)).listen(io, .{});
        errdefer f.listener.deinit(io);
        f.thread = try std.Thread.spawn(.{}, run, .{f});
        return f.listener.socket.address.getPort();
    }

    /// Waits for the end of the server. A connection of its own ends the
    /// wait of a server that got no client.
    pub fn stop(f: *Flood) void {
        const io = std.testing.io;
        if (f.listener.socket.address.connect(io, .{ .mode = .stream })) |s| s.close(io) else |_| {}
        f.thread.join();
        f.listener.deinit(io);
    }

    fn run(f: *Flood) void {
        const io = std.testing.io;
        const s = f.listener.accept(io) catch return;
        defer s.close(io);
        var rbuf: [4096]u8 = undefined;
        var r = s.reader(io, &rbuf);
        // The end of the header of the request.
        var seen: usize = 0;
        while (seen < 4) {
            const c = r.interface.takeByte() catch return;
            seen = if (c == "\r\n\r\n"[seen]) seen + 1 else @intFromBool(c == '\r');
        }
        var w = s.writer(io, &.{});
        w.interface.writeAll(f.head) catch return;
        // Each write has as many copies of `part` as the block holds.
        var block: [8192]u8 = undefined;
        var n: usize = 0;
        while (n + f.part.len <= block.len) : (n += f.part.len) @memcpy(block[n..][0..f.part.len], f.part);
        const end = tcl.proc.nowMs() + f.ms;
        while (tcl.proc.nowMs() < end) w.interface.writeAll(block[0..n]) catch return;
    }
};

/// The time of the fake clock, in microseconds.
pub var clock: i64 = 0;

pub fn now(_: ?*anyopaque) i64 {
    return clock;
}

pub fn sleep(_: ?*anyopaque, micros: i64) void {
    clock += micros;
}

/// Gives `it` the fake clock as the clock of its event loop.
pub fn fakeEvents(it: *Interp) void {
    it.hosts.event = .{ .now = now, .sleep = sleep };
}

/// Gives `it` the true clock. A script that waits for a time while its
/// sockets are quiet needs it: the fake clock moves only in `sleep`, and the
/// loop waits in `poll` there.
pub fn trueEvents(it: *Interp) void {
    it.hosts.event = .{ .now = trueNow, .sleep = trueSleep };
}

fn trueNow(_: ?*anyopaque) i64 {
    return @intCast(@divFloor(std.Io.Clock.awake.now(std.testing.io).toNanoseconds(), 1000));
}

fn trueSleep(_: ?*anyopaque, micros: i64) void {
    std.Io.sleep(std.testing.io, .fromNanoseconds(micros * 1000), .awake) catch {};
}

pub const Case = struct { []const u8, []const u8 };

/// Runs each script in a new interpreter and compares the result. An
/// expected text that starts with "!" is an error message.
pub fn check(cases: []const Case) !void {
    for (cases) |c| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        it.compute_limit = 10_000_000;
        var got: []const u8 = undefined;
        if (it.eval(c[0])) |v| {
            got = try it.str(v);
        } else |e| {
            if (e != error.TclError) return e;
            got = try std.fmt.allocPrint(it.alloc(), "!{s}", .{try it.str(it.result)});
        }
        std.testing.expectEqualStrings(c[1], got) catch |e| {
            std.debug.print("script: {s}\n", .{c[0]});
            return e;
        };
    }
}

pub fn collect(ctx: ?*anyopaque, bytes: []const u8) void {
    const list: *std.ArrayList(u8) = @ptrCast(@alignCast(ctx.?));
    list.appendSlice(std.testing.allocator, bytes) catch {};
}

pub fn evalStr(it: *tcl.Interp, script: []const u8) ![]const u8 {
    return it.str(try it.eval(script));
}

pub fn callCompact(it: *tcl.Interp, _: []const tcl.Value, _: ?*tcl.interp.Cmd) tcl.Error!tcl.Value {
    it.compact(&.{}, .{}) catch |e| switch (e) {
        error.InterpBusy => return .{ .str = "busy" },
        error.OutOfMemory => return error.OutOfMemory,
    };
    return .{ .str = "done" };
}

/// Runs `script` in `it` and compares the result, or "!" and the message.
pub fn expectCase(it: *tcl.Interp, script: []const u8, want: []const u8) !void {
    const got = if (it.eval(script)) |v| try it.str(v) else |e| blk: {
        if (e != error.TclError) return e;
        break :blk try std.fmt.allocPrint(it.alloc(), "!{s}", .{try it.str(it.result)});
    };
    if (!std.mem.eql(u8, got, want)) {
        std.debug.print("script: {s}\nwant: {s}\ngot:  {s}\n", .{ script, want, got });
        return error.TestUnexpectedResult;
    }
}

pub const WinFs = struct {
    pub const H = ?*anyopaque;
    pub extern "kernel32" fn CreateDirectoryW(name: [*:0]const u16, security: ?*anyopaque) callconv(.winapi) i32;
    pub extern "kernel32" fn RemoveDirectoryW(name: [*:0]const u16) callconv(.winapi) i32;
    pub extern "kernel32" fn DeleteFileW(name: [*:0]const u16) callconv(.winapi) i32;
    pub extern "kernel32" fn CreateFileW(name: [*:0]const u16, access: u32, share: u32, security: ?*anyopaque, disposition: u32, flags: u32, template: H) callconv(.winapi) H;
    pub extern "kernel32" fn CloseHandle(h: H) callconv(.winapi) i32;
    pub extern "kernel32" fn WriteFile(h: H, buf: [*]const u8, n: u32, put: *u32, over: ?*anyopaque) callconv(.winapi) i32;
    pub extern "kernel32" fn ReadFile(h: H, buf: [*]u8, n: u32, got: *u32, over: ?*anyopaque) callconv(.winapi) i32;
    pub extern "kernel32" fn DeviceIoControl(h: H, code: u32, in: ?*const anyopaque, in_len: u32, out: ?*anyopaque, out_len: u32, got: *u32, over: ?*anyopaque) callconv(.winapi) i32;
    pub extern "kernel32" fn GetFullPathNameW(name: [*:0]const u16, size: u32, buf: [*]u16, file: ?*?[*]u16) callconv(.winapi) u32;
    pub extern "kernel32" fn GetShortPathNameW(name: [*:0]const u16, buf: [*]u16, size: u32) callconv(.winapi) u32;
    pub extern "kernel32" fn GetFileAttributesW(name: [*:0]const u16) callconv(.winapi) u32;
    pub extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) u32;
    pub extern "kernel32" fn GetTickCount64() callconv(.winapi) u64;
    pub const bad: H = @ptrFromInt(~@as(usize, 0));

    pub fn w(a: std.mem.Allocator, text: []const u8) ![:0]u16 {
        return std.unicode.utf8ToUtf16LeAllocZ(a, text);
    }

    pub fn writeNew(a: std.mem.Allocator, path: []const u8, text: []const u8) !void {
        const h = CreateFileW((try w(a, path)).ptr, 0x4000_0000, 0, null, 2, 0x80, null);
        if (h == bad) return error.TestUnexpectedResult;
        defer _ = CloseHandle(h);
        var put: u32 = 0;
        if (WriteFile(h, text.ptr, @intCast(text.len), &put, null) == 0) return error.TestUnexpectedResult;
    }

    pub fn readAll(a: std.mem.Allocator, path: []const u8, buf: []u8) ![]u8 {
        const h = CreateFileW((try w(a, path)).ptr, 0x8000_0000, 7, null, 3, 0x80, null);
        if (h == bad) return error.TestUnexpectedResult;
        defer _ = CloseHandle(h);
        var got: u32 = 0;
        if (ReadFile(h, buf.ptr, @intCast(buf.len), &got, null) == 0) return error.TestUnexpectedResult;
        return buf[0..got];
    }

    /// A junction at `link` to the absolute folder `target`. It needs no
    /// privilege.
    pub fn junction(a: std.mem.Allocator, link: []const u8, target: []const u8) !void {
        const wl = try w(a, link);
        if (CreateDirectoryW(wl.ptr, null) == 0) return error.TestUnexpectedResult;
        // GENERIC_WRITE, with BACKUP_SEMANTICS and OPEN_REPARSE_POINT.
        const h = CreateFileW(wl.ptr, 0x4000_0000, 0, null, 3, 0x0200_0000 | 0x0020_0000, null);
        if (h == bad) return error.TestUnexpectedResult;
        defer _ = CloseHandle(h);
        const sub = try w(a, try std.fmt.allocPrint(a, "\\??\\{s}", .{target}));
        const sub_bytes: u16 = @intCast(sub.len * 2);
        var data: [2048]u8 align(4) = @splat(0);
        std.mem.writeInt(u32, data[0..4], 0xA000_0003, .little);
        std.mem.writeInt(u16, data[4..6], 8 + sub_bytes + 2 + 2, .little);
        std.mem.writeInt(u16, data[8..10], 0, .little);
        std.mem.writeInt(u16, data[10..12], sub_bytes, .little);
        std.mem.writeInt(u16, data[12..14], sub_bytes + 2, .little);
        std.mem.writeInt(u16, data[14..16], 0, .little);
        @memcpy(data[16..][0..sub_bytes], std.mem.sliceAsBytes(sub));
        var got: u32 = 0;
        if (DeviceIoControl(h, 0x0009_00A4, &data, 8 + 8 + @as(u32, sub_bytes) + 4, null, 0, &got, null) == 0) return error.TestUnexpectedResult;
    }
};

/// `form` with `@o` as the letter `o` and `@d` as the letter `d`.
pub fn subst(a: std.mem.Allocator, form: []const u8, o: u8, d: u8) ![]const u8 {
    const x = try std.mem.replaceOwned(u8, a, form, "@o", &.{o});
    return std.mem.replaceOwned(u8, a, x, "@d", &.{d});
}

/// The temporary folder of the tests. On macOS /tmp is a symlink, and
/// the root folder of a jail must be a path with no symlink.
pub const tmp_base = if (@import("builtin").os.tag == .macos) "/private/tmp" else "/tmp";

/// Makes a fresh folder in /tmp for a test. The caller removes it.
pub fn tmpFolder(buf: *[64:0]u8, what: []const u8) ![:0]const u8 {
    const linux = tcl.sys.os;
    const z = try std.fmt.bufPrintSentinel(buf, "{s}/ztcl-{s}-{d}", .{ tmp_base, what, linux.getpid() }, 0);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.mkdirat(linux.AT.FDCWD, z, 0o700)));
    return z;
}

/// Removes a test folder with `rm -rf`, from the host.
pub fn removeFolder(path: []const u8) void {
    var it: tcl.Interp = undefined;
    it.init(std.testing.allocator) catch return;
    defer it.deinit();
    it.allow(@backingInt(tcl.interp.Capability.exec)) catch return;
    it.hosts.exec = .{ .allow = &.{"rm"}, .timeout_ms = 5000, .env = &.{"PATH=/usr/bin:/bin"} };
    const script = std.fmt.allocPrint(it.alloc(), "exec rm -rf -- {{{s}}}", .{path}) catch return;
    _ = it.eval(script) catch {};
}

/// Writes zeros on the native stack below the caller, so that no old
/// word of a call that returned looks like a pointer to the collector.
pub noinline fn scrubStack() void {
    var buf: [256 * 1024]u8 = undefined;
    @memset(@as(*volatile [256 * 1024]u8, &buf), 0);
}

pub fn bgNow(_: ?*anyopaque) i64 {
    return 0;
}

pub fn bgSleep(_: ?*anyopaque, _: i64) void {}
