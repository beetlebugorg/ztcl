//! Tests of the serial ports of `serial.zig` against a pseudo-terminal.
//! The other side of a PTY is a terminal, so `open` and `fconfigure` take
//! it as a serial port. The test writes to the master side and reads it
//! back on the port, and the other way.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const tcl = @import("ztcl.zig");
const cap = tcl.interp.Capability;

const on_linux = builtin.os.tag == .linux;
const on_mac = builtin.os.tag == .macos;

const ev = @import("testkit.zig").eval;

/// The standard library has no number of it for macOS.
const IOCSWINSZ: c_int = if (on_mac) @bitCast(@as(u32, 0x80087467)) else std.os.linux.T.IOCSWINSZ;

/// Opens the master side of a new PTY and puts the path of the other
/// side in `name`.
fn openMaster(name: *[128]u8) !i32 {
    if (on_mac) {
        return switch (@import("pty_mac.zig").openMaster(name)) {
            .fd => |fd| fd,
            .err => error.SkipZigTest,
        };
    }
    const linux = std.os.linux;
    const rc = linux.open("/dev/ptmx", .{ .ACCMODE = .RDWR, .NOCTTY = true, .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return error.SkipZigTest;
    const m: i32 = @intCast(rc);
    var unlock: c_int = 0;
    _ = linux.ioctl(m, linux.T.IOCSPTLCK, @intFromPtr(&unlock));
    var n: c_uint = 0;
    if (linux.errno(linux.ioctl(m, linux.T.IOCGPTN, @intFromPtr(&n))) != .SUCCESS) return error.SkipZigTest;
    @memset(name, 0);
    _ = try std.fmt.bufPrint(name, "/dev/pts/{d}", .{n});
    return m;
}

test "a PTY as a serial port: -mode, -handshake, -xchar, and the bytes" {
    if (!on_linux and !on_mac) return error.SkipZigTest;
    var name: [128]u8 = undefined;
    const m = try openMaster(&name);
    defer tcl.sys.close(m);
    const path = std.mem.sliceTo(&name, 0);

    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try tcl.fsroot.setHost(&it);
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    var buf: [256]u8 = undefined;
    _ = try ev(&it, try std.fmt.bufPrint(&buf, "set f [open {{{s}}} r+]", .{path}));

    // The PTY of Linux keeps 8 data bits and no parity for each set, so
    // the test reads back the baud and the stop bits. A rate out of the
    // table of termios goes in with BOTHER on Linux. Android sets only
    // the rates of the table.
    const android = builtin.abi.isAndroid();
    const mode = if (on_mac or android) "115200,n,8,2" else "250000,n,8,2";
    _ = try ev(&it, try std.fmt.bufPrint(&buf, "fconfigure $f -mode {s}", .{mode}));
    try std.testing.expectEqualStrings(mode, try ev(&it, "fconfigure $f -mode"));
    if (android) try std.testing.expectEqualStrings("can't set the baud: Android sets only the rates of the table of termios", try ev(&it, "catch {fconfigure $f -mode 250000,n,8,2} m; set m"));
    _ = try ev(&it, "fconfigure $f -mode 9600,n,8,1 -handshake rtscts -xchar {a b}");
    try std.testing.expectEqualStrings("9600,n,8,1", try ev(&it, "fconfigure $f -mode"));
    try std.testing.expectEqualStrings("a b", try ev(&it, "fconfigure $f -xchar"));
    _ = try ev(&it, "fconfigure $f -handshake none -xchar [list \\x11 \\x13]");
    try std.testing.expectEqualStrings("1", try ev(&it, "expr {[lsearch [fconfigure $f] -mode] >= 0}"));
    try std.testing.expectEqualStrings("0 0", try ev(&it, "fconfigure $f -queue"));

    // Errors of the values.
    try std.testing.expectEqualStrings("bad value for -mode data: should be 5, 6, 7, or 8", try ev(&it, "catch {fconfigure $f -mode 9600,n,9,1} m; set m"));
    try std.testing.expectEqualStrings("bad value for -handshake: must be one of xonxoff, rtscts, dtrdsr, or none", try ev(&it, "catch {fconfigure $f -handshake odd} m; set m"));
    try std.testing.expectEqualStrings("bad signal \"CTS\" for -ttycontrol: must be DTR, RTS or BREAK", try ev(&it, "catch {fconfigure $f -ttycontrol {CTS 1}} m; set m"));

    // The bytes in raw mode: the master writes a line and the port reads
    // it with no echo and no change, and the other way.
    try std.testing.expect(tcl.sys.write(m, "M115\r\n") == .n);
    try std.testing.expectEqualStrings("M115\r", try ev(&it, "fconfigure $f -translation lf; gets $f"));
    _ = try ev(&it, "puts -nonewline $f ok; flush $f");
    var got: [8]u8 = undefined;
    const r = tcl.sys.read(m, &got);
    try std.testing.expect(r == .n and std.mem.eql(u8, got[0..r.n], "ok"));
    _ = try ev(&it, "close $f");

    // A file is not a serial port.
    _ = try ev(&it, "set g [open /dev/null r]");
    try std.testing.expectEqualStrings("1", try ev(&it, "catch {fconfigure $g -mode}"));
    try std.testing.expectEqualStrings("-1", try ev(&it, "lsearch [fconfigure $g] -mode"));
    _ = try ev(&it, "close $g");
}

fn now(_: ?*anyopaque) i64 {
    return tcl.proc.nowMs() * 1000;
}

fn sleep(_: ?*anyopaque, micros: i64) void {
    tcl.proc.sleepMs(@intCast(@max(1, @divFloor(micros, 1000))));
}

test "the M115 script of tests/web/web-api.mjs against a PTY" {
    if (!on_linux and !on_mac) return error.SkipZigTest;
    var name: [128]u8 = undefined;
    const m = try openMaster(&name);
    defer tcl.sys.close(m);
    const path = std.mem.sliceTo(&name, 0);

    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try tcl.fsroot.setHost(&it);
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file) | @backingInt(cap.event));
    it.hosts.event = .{ .now = now, .sleep = sleep };
    _ = try ev(&it, @embedFile("serial_testdata/m115.tcl"));
    var buf: [256]u8 = undefined;
    _ = try ev(&it, try std.fmt.bufPrint(&buf, "set f [open {{{s}}} r+]", .{path}));
    // The reply of the printer waits in the PTY before the script runs.
    // The write comes after `open`, which turns off the change of \r to \n.
    try std.testing.expect(tcl.sys.write(m, "FIRMWARE_NAME:Marlin 2.1.2\r\nok\r\n") == .n);
    _ = try ev(&it, "m115 $f; after 3000 {set ::done 3}; vwait ::done");
    try std.testing.expectEqualStrings("1", try ev(&it, "set ::done"));
    try std.testing.expectEqualStrings("{FIRMWARE_NAME:Marlin 2.1.2} ok", try ev(&it, "set ::reply"));
    // The command of the script, read while the channel is open: on macOS
    // the last close of the slave side ends the master side at once, and
    // the master reads the end of the stream in the place of the bytes
    // that wait (Linux gives the bytes first).
    var got: [16]u8 = undefined;
    const r = tcl.sys.read(m, &got);
    _ = try ev(&it, "close $f");
    try std.testing.expect(r == .n and std.mem.eql(u8, got[0..r.n], "M115\n"));
}

/// An interp in Tcl 9.1 mode with a channel `$f` on the PTY of `path`.
fn openNine(it: *tcl.Interp, path: []const u8) !void {
    try it.init(std.testing.allocator);
    errdefer it.deinit();
    try it.setTclVersion(.v9_1);
    try tcl.fsroot.setHost(it);
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    var buf: [256]u8 = undefined;
    _ = try ev(it, try std.fmt.bufPrint(&buf, "set f [open {{{s}}} r+]", .{path}));
}

/// Reads `want` from the master side of a PTY. On a busy computer the echo
/// of a line comes in parts, so it reads until all of the bytes are there,
/// or until no byte comes for 5 seconds.
fn expectMaster(m: i32, want: []const u8) !void {
    var got: [64]u8 = undefined;
    var n: usize = 0;
    while (n < want.len) {
        var wants = [_]tcl.sys.Want{.{ .fd = m, .read = true }};
        tcl.sys.poll(std.testing.allocator, &wants, 5000);
        if (!wants[0].can_read) break;
        const r = tcl.sys.read(m, got[n..]);
        try std.testing.expect(r == .n);
        if (r.n == 0) break;
        n += r.n;
    }
    try std.testing.expectEqualStrings(want, got[0..n]);
}

test "-inputmode of Tcl 9.1 on a PTY" {
    if (!on_linux and !on_mac) return error.SkipZigTest;
    var name: [128]u8 = undefined;
    const m = try openMaster(&name);
    defer tcl.sys.close(m);
    const path = std.mem.sliceTo(&name, 0);
    var it: tcl.Interp = undefined;
    try openNine(&it, path);
    defer it.deinit();

    // `open` gives raw mode, as for a serial port.
    try std.testing.expectEqualStrings("raw", try ev(&it, "fconfigure $f -inputmode"));

    // Normal mode: the terminal echoes the line and edits it. DEL
    // removes the x.
    try std.testing.expectEqualStrings("normal", try ev(&it, "fconfigure $f -inputmode normal; fconfigure $f -inputmode"));
    try std.testing.expect(tcl.sys.write(m, "abx\x7f\n") == .n);
    try std.testing.expectEqualStrings("ab", try ev(&it, "gets $f"));
    try expectMaster(m, "abx\x08 \x08\r\n");
    // A password: the master gets only the newline.
    try std.testing.expectEqualStrings("password", try ev(&it, "fconfigure $f -inputm password; fconfigure $f -inputm"));
    try std.testing.expect(tcl.sys.write(m, "secx\x7fret\n") == .n);
    try std.testing.expectEqualStrings("secret", try ev(&it, "gets $f"));
    try expectMaster(m, "\r\n");
    // Raw: no wait for a line, no signal of Ctrl-C, and no echo.
    _ = try ev(&it, "fconfigure $f -inputmode raw -translation lf");
    try std.testing.expect(tcl.sys.write(m, "\x03\r") == .n);
    try std.testing.expectEqualStrings("3 13", try ev(&it, "scan [read $f 2] %c%c"));
    _ = try ev(&it, "puts $f z; flush $f");
    try expectMaster(m, "z\n");

    try std.testing.expectEqualStrings("bad mode \"loud\" for -inputmode: must be normal, password, raw, or reset", try ev(&it, "catch {fconfigure $f -inputmode loud} m; set m"));

    // A second channel sees normal mode. The close of the channel that
    // changed it puts raw mode back.
    var buf: [256]u8 = undefined;
    _ = try ev(&it, try std.fmt.bufPrint(&buf, "proc more {{}} {{open {{{s}}} r+}}; set g [more]; fconfigure $g -inputmode normal", .{path}));
    try std.testing.expectEqualStrings("normal", try ev(&it, "fconfigure $f -inputmode"));
    try std.testing.expectEqualStrings("raw", try ev(&it, "close $g; fconfigure $f -inputmode"));
    // The values can be short, in any case, as in tclsh 9.1.
    try std.testing.expectEqualStrings("password raw", try ev(&it, "fconfigure $f -inputmode P; set l [fconfigure $f -inputmode]; fconfigure $f -inputmode r; lappend l [fconfigure $f -inputmode]"));
    // `reset` gives the mode from before `open`, and so does the end of an
    // interpreter.
    try std.testing.expectEqualStrings("normal", try ev(&it, "fconfigure $f -inputmode reset; fconfigure $f -inputmode"));
    {
        var other: tcl.Interp = undefined;
        try openNine(&other, path);
        defer other.deinit();
        _ = try ev(&other, "fconfigure $f -inputmode raw");
        try std.testing.expectEqualStrings("raw", try ev(&it, "fconfigure $f -inputmode"));
    }
    try std.testing.expectEqualStrings("normal", try ev(&it, "set r [fconfigure $f -inputmode]; close $f; set r"));
}

/// The input mode of the terminal of the master side `m`.
fn canonical(m: i32) !bool {
    return (try @import("shell/term.zig").getAttr(m)).lflag.ICANON;
}

test "a read of a terminal leaves the output in its buffer (ztcl#2618)" {
    if (!on_linux and !on_mac) return error.SkipZigTest;
    var name: [128]u8 = undefined;
    const m = try openMaster(&name);
    defer tcl.sys.close(m);
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try tcl.fsroot.setHost(&it);
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    var buf: [256]u8 = undefined;
    _ = try ev(&it, try std.fmt.bufPrint(&buf, "set f [open {{{s}}} r+]", .{std.mem.sliceTo(&name, 0)}));
    _ = try ev(&it, "fconfigure $f -blocking 0 -buffering full -translation lf; puts $f hey; gets $f");
    try std.testing.expectEqualStrings("4", try ev(&it, "chan pending output $f"));
    _ = try ev(&it, "read $f 2");
    try std.testing.expectEqualStrings("4", try ev(&it, "chan pending output $f"));
    try std.testing.expectEqualStrings("0", try ev(&it, "flush $f; chan pending output $f"));
}

test "the channels of one terminal share its first settings" {
    if (!on_linux and !on_mac) return error.SkipZigTest;
    var name: [128]u8 = undefined;
    const m = try openMaster(&name);
    defer tcl.sys.close(m);
    var it: tcl.Interp = undefined;
    try openNine(&it, std.mem.sliceTo(&name, 0));
    defer it.deinit();
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file) | @backingInt(cap.interp));
    var buf: [256]u8 = undefined;
    _ = try ev(&it, try std.fmt.bufPrint(&buf, "proc more {{}} {{open {{{s}}} r+}}", .{std.mem.sliceTo(&name, 0)}));

    // Each order of the closes ends with the settings from before the
    // first open. The mode stays while a later channel uses it.
    for ([_][]const u8{ "close $f; close $g", "close $g; close $f" }) |closes| {
        _ = try ev(&it, "fconfigure $f -inputmode reset; close $f; set f [more]; set g [more]");
        _ = try ev(&it, "fconfigure $f -inputmode raw; fconfigure $g -inputmode password");
        _ = try ev(&it, closes[0..8]);
        try std.testing.expectEqual(closes[7] == 'f', try canonical(m));
        _ = try ev(&it, closes[10..]);
        try std.testing.expect(try canonical(m));
        _ = try ev(&it, "set f [more]");
    }
    // The close of a channel gives back the raw mode of the open of
    // another channel that is still open.
    try std.testing.expectEqualStrings("raw", try ev(&it, "set g [more]; fconfigure $g -inputmode normal; close $g; fconfigure $f -inputmode"));
    // `reset` on one channel gives the settings from before the other.
    try std.testing.expectEqualStrings("normal", try ev(&it, "set g [more]; fconfigure $f -inputmode password; fconfigure $g -mode 9600,n,8,1; fconfigure $g -inputmode reset; fconfigure $f -inputmode"));
    // The end of a program with its channels open: a channel that a child
    // holds too, and a channel of a child.
    _ = try ev(&it, "set i [interp create]; interp share {} $f $i; fconfigure $f -inputmode raw");
    try std.testing.expect(!try canonical(m));
    tcl.chan.resetTerminals(&it);
    try std.testing.expect(try canonical(m));
    _ = try ev(&it, "interp transfer {} $g $i; $i eval [list fconfigure $g -inputmode raw]");
    try std.testing.expect(!try canonical(m));
    tcl.chan.resetTerminals(&it);
    try std.testing.expect(try canonical(m));
    // A close after that changes nothing.
    _ = try ev(&it, "interp delete $i; close $f; set f [open /dev/null]");
    try std.testing.expect(try canonical(m));
}

test "-winsize and -closemode of Tcl 9.1 on a PTY" {
    if (!on_linux and !on_mac) return error.SkipZigTest;
    var name: [128]u8 = undefined;
    const m = try openMaster(&name);
    defer tcl.sys.close(m);
    const path = std.mem.sliceTo(&name, 0);
    var it: tcl.Interp = undefined;
    try openNine(&it, path);
    defer it.deinit();

    var ws: std.posix.winsize = .{ .row = 30, .col = 101, .xpixel = 0, .ypixel = 0 };
    try std.testing.expect(std.posix.errno(std.posix.system.ioctl(m, IOCSWINSZ, @intFromPtr(&ws))) == .SUCCESS);
    try std.testing.expectEqualStrings("101 30", try ev(&it, "fconfigure $f -winsize"));

    const generic = "should be one of -blocking, -buffering, -buffersize, -encoding, -eofchar, -profile, -translation, ";
    try std.testing.expectEqualStrings("bad option \"-winsize\": " ++ generic ++ "-closemode, -inputmode, -mode, -handshake, -ttycontrol, or -xchar", try ev(&it, "catch {fconfigure $f -winsize {10 30}} m; set m"));
    try std.testing.expectEqualStrings("bad option \"-bogus\": " ++ generic ++ "-closemode, -inputmode, -mode, -queue, -ttystatus, -winsize, or -xchar", try ev(&it, "catch {fconfigure $f -bogus} m; set m"));
    // The list has the options that a script can set.
    try std.testing.expectEqualStrings("-blocking -buffering -buffersize -closemode -encoding -eofchar -inputmode -mode -profile -translation -xchar", try ev(&it, "lsort [dict keys [fconfigure $f]]"));
    try std.testing.expectEqualStrings("0 0", try ev(&it, "fconfigure $f -queue"));

    try std.testing.expectEqualStrings("default drain discard", try ev(&it,
        \\set l [fconfigure $f -closemode]
        \\foreach x {drain discard} {fconfigure $f -closemode $x; lappend l [fconfigure $f -closemode]}
        \\set l
    ));
    try std.testing.expectEqualStrings("bad mode \"later\" for -closemode: must be default, discard, or drain", try ev(&it, "catch {fconfigure $f -closemode later} m; set m"));
    // A PTY gives its output to the master at once, so the bytes are
    // there after a close with each mode.
    _ = try ev(&it, "fconfigure $f -closemode drain; puts $f bye; flush $f");
    try expectMaster(m, "bye\n");
    _ = try ev(&it, "close $f");
}

test "8.6 mode and a file have no terminal options" {
    if (!on_linux and !on_mac) return error.SkipZigTest;
    var name: [128]u8 = undefined;
    const m = try openMaster(&name);
    defer tcl.sys.close(m);
    const path = std.mem.sliceTo(&name, 0);
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try tcl.fsroot.setHost(&it);
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    var buf: [256]u8 = undefined;
    _ = try ev(&it, try std.fmt.bufPrint(&buf, "set f [open {{{s}}} r+]", .{path}));
    try std.testing.expectEqualStrings("1 1 1", try ev(&it, "lmap o {-inputmode -winsize -closemode} {catch {fconfigure $f $o}}"));
    try std.testing.expectEqualStrings("1 1", try ev(&it, "lmap {o v} {-inputmode raw -closemode drain} {catch {fconfigure $f $o $v}}"));
    try std.testing.expectEqualStrings("-1", try ev(&it, "set r [lsearch [fconfigure $f] -inputmode]; close $f; set r"));

    var nine: tcl.Interp = undefined;
    try openNine(&nine, "/dev/null");
    defer nine.deinit();
    try std.testing.expectEqualStrings("bad option \"-inputmode\": should be one of -blocking, -buffering, -buffersize, -encoding, -eofchar, -profile, or -translation", try ev(&nine, "catch {fconfigure $f -inputmode raw} m; set m"));
    try std.testing.expectEqualStrings("1 -1", try ev(&nine, "set r [list [catch {fconfigure $f -winsize}] [lsearch [fconfigure $f] -closemode]]; close $f; set r"));
}
