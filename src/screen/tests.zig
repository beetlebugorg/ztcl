//! Tests of `ztcl::screen` (ztcl#2378): the capability, the options and
//! their errors, the X11 client against a fake server on a socket pair,
//! and a real picture of an Xvfb server when the host has one.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const tcl = @import("../ztcl.zig");
const png = @import("png.zig");
const x11 = @import("x11.zig");
const cap = tcl.interp.Capability;
const t = std.testing;
const ev = @import("../testkit.zig").eval;
const on = builtin.os.tag == .linux;

test "ztcl::screen is absent by default and comes with the capability screen" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try t.expectEqualStrings("", try ev(&it, "info commands ztcl::screen"));
    try it.allow(@backingInt(cap.screen));
    try t.expectEqualStrings("::ztcl::screen", try ev(&it, "info commands ::ztcl::screen"));
    // A safe child does not get it; a child of the same rights does.
    try it.allow(@backingInt(cap.interp));
    try t.expectEqualStrings("{} ::ztcl::screen", try ev(&it, "list [interp eval [interp create -safe] {info commands ::ztcl::screen}] [interp eval [interp create] {info commands ::ztcl::screen}]"));
}

test "ztcl::screen checks its arguments before it reaches the system" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(cap.screen));
    const cases = [_][2][]const u8{
        .{ "ztcl::screen", "wrong # args: should be \"ztcl::screen subcommand ?arg ...?\"|TCL WRONGARGS" },
        .{ "ztcl::screen x", "unknown or ambiguous subcommand \"x\": must be capture, or displays|TCL LOOKUP SUBCOMMAND x" },
        .{ "ztcl::screen capture -bogus", "bad option \"-bogus\": must be -data, -display, -file, -interactive, -region, -timeout, or -window|TCL LOOKUP INDEX option" },
        .{ "ztcl::screen capture -region", "wrong # args: should be \"ztcl::screen capture ?-interactive? ?-display ID? ?-window ID? ?-region {x y w h}? ?-timeout MS? ?-file PATH | -data?\"|TCL WRONGARGS" },
        .{ "ztcl::screen capture -region {1 2 3}", "bad region \"1 2 3\": must be a list of x y width height|NONE" },
        .{ "ztcl::screen capture -region {0 0 0 5}", "bad region \"0 0 0 5\": the width and the height must be more than 0|NONE" },
        .{ "ztcl::screen capture -window w1", "bad window id \"w1\": must be a count, such as 0x1e00007|ZTCL SCREEN NOWINDOW" },
        .{ "ztcl::screen capture -timeout -1", "bad timeout \"-1\": must be from 0 to 4294967295 ms|NONE" },
        .{ "ztcl::screen capture -data -file a.png", "-data and -file cannot go together|NONE" },
        .{ "ztcl::screen capture -display 0 -window 5", "-display and -window cannot go together|NONE" },
        .{ "ztcl::screen capture -file a.png", "-file needs the capability file|ZTCL SCREEN CAPABILITY file" },
        .{ "ztcl::screen displays -x", "bad option \"-x\": must be -timeout|TCL LOOKUP INDEX option" },
        .{ "ztcl::screen displays -timeout", "wrong # args: should be \"ztcl::screen displays ?-timeout MS?\"|TCL WRONGARGS" },
    };
    for (cases) |c| {
        const script = try std.fmt.allocPrint(it.alloc(), "catch {{{s}}} m o; return \"$m|[dict get $o -errorcode]\"", .{c[0]});
        try t.expectEqualStrings(c[1], try ev(&it, script));
    }
}

test "ztcl::screen with no display and no bus is UNSUPPORTED" {
    if (!on) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(cap.screen));
    // No DISPLAY, no WAYLAND_DISPLAY, and a bus that is not there.
    it.dbus_session = "unix:path=/nonexistent/ztcl-bus";
    try t.expectEqualStrings("ZTCL SCREEN UNSUPPORTED", try ev(&it, "catch {ztcl::screen capture} m o; dict get $o -errorcode"));
    try t.expectEqualStrings("ZTCL SCREEN UNSUPPORTED", try ev(&it, "catch {ztcl::screen displays} m o; dict get $o -errorcode"));
    try t.expectEqualStrings("ZTCL SCREEN UNSUPPORTED", try ev(&it, "catch {ztcl::screen capture -display 0} m o; dict get $o -errorcode"));
}

/// A fake X server of one screen of 3 by 2 pixels of depth 24, on the
/// other end of a socket pair: it answers the setup, GetGeometry,
/// QueryExtension (no RandR), and GetImage.
fn fakeServer(fd: i32) void {
    const L = std.os.linux;
    var buf: [256]u8 = undefined;
    _ = L.read(fd, &buf, 12); // the setup header, with no cookie
    var r: [256]u8 = @splat(0);
    r[0] = 1;
    std.mem.writeInt(u16, r[2..4], 11, .little);
    // 40 bytes, vendor "fake" (4), 1 format (8), 1 screen (40) with 1
    // depth (8) and 1 visual (24).
    const extra = 32 + 4 + 8 + 40 + 8 + 24;
    std.mem.writeInt(u16, r[6..8], extra / 4, .little);
    std.mem.writeInt(u16, r[24..26], 4, .little);
    r[28] = 1;
    r[29] = 1;
    r[30] = 0;
    @memcpy(r[40..44], "fake");
    r[44..47].* = .{ 24, 32, 32 };
    const s = r[52..];
    std.mem.writeInt(u32, s[0..4], 0x100, .little);
    std.mem.writeInt(u16, s[20..22], 3, .little);
    std.mem.writeInt(u16, s[22..24], 2, .little);
    std.mem.writeInt(u32, s[32..36], 0x21, .little);
    s[38] = 24;
    s[39] = 1;
    const d = s[40..];
    d[0] = 24;
    std.mem.writeInt(u16, d[2..4], 1, .little);
    const v = d[8..];
    std.mem.writeInt(u32, v[0..4], 0x21, .little);
    std.mem.writeInt(u32, v[8..12], 0xff0000, .little);
    std.mem.writeInt(u32, v[12..16], 0xff00, .little);
    std.mem.writeInt(u32, v[16..20], 0xff, .little);
    _ = L.write(fd, &r, 8 + extra);
    while (true) {
        const n = L.read(fd, &buf, 4);
        if (L.errno(n) != .SUCCESS or n < 4) return;
        const words = std.mem.readInt(u16, buf[2..4], .little);
        _ = L.read(fd, buf[4..].ptr, words * 4 - 4);
        var rep: [32 + 3 * 2 * 4]u8 = @splat(0);
        rep[0] = 1;
        switch (buf[0]) {
            14 => { // GetGeometry: 3 by 2, or BadWindow for another id
                if (std.mem.readInt(u32, buf[4..8], .little) != 0x100) {
                    rep[0] = 0;
                    rep[1] = 3;
                    _ = L.write(fd, &rep, 32);
                    continue;
                }
                std.mem.writeInt(u16, rep[16..18], 3, .little);
                std.mem.writeInt(u16, rep[18..20], 2, .little);
                _ = L.write(fd, &rep, 32);
            },
            98 => _ = L.write(fd, &rep, 32), // QueryExtension: not present
            73 => { // GetImage: an event first, then the reply
                var event: [32]u8 = @splat(0);
                event[0] = 12;
                _ = L.write(fd, &event, 32);
                const w = std.mem.readInt(u16, buf[12..14], .little);
                const h = std.mem.readInt(u16, buf[14..16], .little);
                rep[1] = 24;
                std.mem.writeInt(u32, rep[4..8], @as(u32, w) * h, .little);
                std.mem.writeInt(u32, rep[8..12], 0x21, .little);
                for (0..@as(usize, w) * h) |k| {
                    // Pixel k is red k*10, green 200, blue 7.
                    rep[32 + k * 4 ..][0..4].* = .{ 7, 200, @intCast(k * 10), 0 };
                }
                _ = L.write(fd, &rep, 32 + @as(usize, w) * h * 4);
            },
            else => return,
        }
    }
}

test "x11: the setup, a picture, a window, and the monitors of a fake server" {
    if (!on) return error.SkipZigTest;
    const L = std.os.linux;
    const a = t.allocator;
    var fds: [2]i32 = undefined;
    try t.expectEqual(L.E.SUCCESS, L.errno(L.socketpair(L.AF.UNIX, L.SOCK.STREAM | L.SOCK.CLOEXEC, 0, &fds)));
    const th = try std.Thread.spawn(.{}, fakeServer, .{fds[1]});
    defer {
        _ = L.close(fds[1]);
        th.join();
    }
    var c: x11.Conn = .{ .fd = fds[0], .deadline = x11.deadlineIn(5000) };
    defer c.close(a);
    try x11.setup(&c, a, null, 0);
    try t.expectEqual(@as(u32, 0x100), c.root);
    try t.expectEqual(@as(u16, 3), c.width);
    const img = try x11.getImage(&c, a, c.root, 0, 0, 3, 2);
    defer a.free(img.rgba);
    try t.expectEqualSlices(u8, &.{ 0, 200, 7, 255, 10, 200, 7, 255 }, img.rgba[0..8]);
    try t.expectEqual(@as(u8, 50), img.rgba[5 * 4]);
    const g = try x11.geometry(&c, a, 0x100);
    try t.expectEqual(@as(u16, 2), g.height);
    try t.expectError(error.BadWindow, x11.geometry(&c, a, 0x999));
    // No RandR: one monitor of the size of the screen.
    const ms = try x11.monitors(&c, a);
    defer {
        for (ms) |m| a.free(m.name);
        a.free(ms);
    }
    try t.expectEqual(@as(usize, 1), ms.len);
    try t.expectEqualStrings("0", ms[0].name);
    try t.expectEqual(@as(u32, 3), ms[0].width);
}

test "x11: a server that refuses the setup, and one that closes" {
    if (!on) return error.SkipZigTest;
    const L = std.os.linux;
    const a = t.allocator;
    var fds: [2]i32 = undefined;
    try t.expectEqual(L.E.SUCCESS, L.errno(L.socketpair(L.AF.UNIX, L.SOCK.STREAM | L.SOCK.CLOEXEC, 0, &fds)));
    // A failed setup: status 0 and a reason of 4 bytes.
    const no = [_]u8{ 0, 4, 11, 0, 0, 0, 1, 0, 'n', 'o', 'p', 'e' };
    _ = L.write(fds[1], &no, no.len);
    var c: x11.Conn = .{ .fd = fds[0], .deadline = x11.deadlineIn(2000) };
    try t.expectError(error.Refused, x11.setup(&c, a, "cookie", 0));
    c.close(a);
    _ = L.close(fds[1]);
    try t.expectEqual(L.E.SUCCESS, L.errno(L.socketpair(L.AF.UNIX, L.SOCK.STREAM | L.SOCK.CLOEXEC, 0, &fds)));
    _ = L.close(fds[1]);
    var c2: x11.Conn = .{ .fd = fds[0], .deadline = x11.deadlineIn(2000) };
    defer c2.close(a);
    try t.expectError(error.Closed, x11.setup(&c2, a, null, 0));
}

test "ztcl::screen on a real Xvfb server: capture, -region, -data, and displays" {
    if (!on) return error.SkipZigTest;
    const xvfb = "/usr/bin/Xvfb";
    std.Io.Dir.cwd().access(t.io, xvfb, .{}) catch return error.SkipZigTest;
    const L = std.os.linux;
    // A free display number.
    var n: u32 = 70 + @as(u32, @intCast(@mod(L.getpid(), 200)));
    var path_buf: [64]u8 = undefined;
    while (n < 400) : (n += 1) {
        const p = std.fmt.bufPrint(&path_buf, "/tmp/.X11-unix/X{d}", .{n}) catch unreachable;
        std.Io.Dir.cwd().access(t.io, p, .{}) catch break;
    }
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(cap.screen) | @backingInt(cap.exec) | @backingInt(cap.file) | @backingInt(cap.channels));
    const pid_text = try ev(&it, try std.fmt.allocPrint(it.alloc(), "exec " ++ xvfb ++ " :{d} -screen 0 40x30x24 -nolisten tcp -br 2>/dev/null &", .{n}));
    const pid = std.fmt.parseInt(i32, pid_text, 10) catch return error.SkipZigTest;
    defer _ = L.kill(pid, L.SIG.TERM);
    const sock = std.fmt.bufPrint(&path_buf, "/tmp/.X11-unix/X{d}", .{n}) catch unreachable;
    var tries: usize = 0;
    while (tries < 100) : (tries += 1) {
        std.Io.Dir.cwd().access(t.io, sock, .{}) catch {
            var ts: L.timespec = .{ .sec = 0, .nsec = 50_000_000 };
            _ = L.nanosleep(&ts, null);
            continue;
        };
        break;
    } else return error.SkipZigTest;
    const env = [_][:0]const u8{try std.fmt.allocPrintSentinel(it.alloc(), "DISPLAY=:{d}", .{n}, 0)};
    it.host_env = &env;
    // A picture of the whole screen: a PNG file of the temp folder.
    const path = try ev(&it, "ztcl::screen capture");
    defer _ = std.Io.Dir.cwd().deleteFile(t.io, path) catch {};
    try t.expect(std.mem.indexOf(u8, path, "ztcl-screen-") != null);
    const bytes = try ev(&it, "binary encode hex [ztcl::screen capture -data -region {10 5 4 3}]");
    const raw = try it.alloc().alloc(u8, bytes.len / 2);
    _ = try std.fmt.hexToBytes(raw, bytes);
    const img = try png.decode(it.alloc(), raw);
    try t.expectEqual(@as(u32, 4), img.width);
    try t.expectEqual(@as(u32, 3), img.height);
    // -br: the root is black.
    try t.expectEqualSlices(u8, &.{ 0, 0, 0, 255 }, img.rgba[0..4]);
    try t.expectEqualStrings("40 30", try ev(&it,
        \\set d [lindex [ztcl::screen displays] 0]
        \\list [dict get $d width] [dict get $d height]
    ));
    try t.expectEqualStrings("ZTCL SCREEN NODISPLAY", try ev(&it, "catch {ztcl::screen capture -display nope} m o; dict get $o -errorcode"));
    try t.expectEqualStrings("ZTCL SCREEN NOWINDOW", try ev(&it, "catch {ztcl::screen capture -window 0x7fffff} m o; dict get $o -errorcode"));
}
