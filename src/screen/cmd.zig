//! `ztcl::screen` (capability `screen`, ztcl#2378): screenshots on each
//! platform.
//!
//!   ztcl::screen capture ?-interactive? ?-display ID? ?-window ID?
//!       ?-region {x y w h}? ?-timeout MS? ?-file PATH | -data?
//!   ztcl::screen displays ?-timeout MS?
//!
//! `capture` takes one picture with the backend of the platform and gives
//! the path of a PNG file, or with `-data` the bytes of the PNG. On Linux
//! the backend is the Screenshot portal on Wayland and with
//! `-interactive`, and the X11 client (`x11.zig`) on X11. A desktop with
//! no portal falls back to X11 when `$DISPLAY` is set. On Windows it is
//! GDI (`win.zig`), and on macOS ScreenCaptureKit or CoreGraphics
//! (`mac.zig`), where a display id is the CGDirectDisplayID and a window
//! id the CGWindowID. The picture of the
//! portal is the file that the portal wrote; the other pictures go to a
//! new file in the temp folder of the host, or to `-file PATH`, which goes
//! through `file` and its root folder and so needs the capability `file`.
//! `-region` crops the picture (`png.zig`).
//!
//! Each failure has a code of the list `ZTCL SCREEN *`: DENIED when the
//! system or the user refuses, CANCELED when the user closes the picker,
//! UNSUPPORTED when the platform cannot do it, TIMEOUT after `-timeout`,
//! NOWINDOW for a window that is not there or not shown, and NODISPLAY for
//! an id that `displays` does not give. The platforms with no backend yet
//! give UNSUPPORTED.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const interp = @import("../interp/interp.zig");
const value = @import("../value.zig");
const fsroot = @import("../fsroot.zig");
const sys = @import("../sys.zig");
const png = @import("png.zig");
const x11 = @import("x11.zig");
const win = @import("win.zig");
const job = @import("async.zig");
const mac = @import("mac.zig");
const Interp = interp.Interp;
const Value = value.Value;
const Error = interp.Error;

const on_linux = builtin.os.tag == .linux;
const on_windows = builtin.os.tag == .windows;
const on_macos = builtin.os.tag == .macos;
const lin = @import("../linux.zig");

pub const default_timeout = 5000;
pub const interactive_timeout = 60000;

const capture_usage = "ztcl::screen capture ?-interactive? ?-display ID? ?-window ID? ?-region {{x y w h}}? ?-timeout MS? ?-file PATH | -data? ?-command SCRIPT?";
const displays_usage = "ztcl::screen displays ?-timeout MS?";

/// The count of the files that `capture` made, for their names.
var file_count = std.atomic.Value(u32).init(0);

pub fn register(it: *Interp) std.mem.Allocator.Error!void {
    try it.register("ztcl::screen", cmdScreen);
}

fn cmdScreen(it: *Interp, args: []const Value, _: ?*interp.Cmd) Error!Value {
    if (args.len < 2) return it.wrongArgs("ztcl::screen subcommand ?arg ...?");
    const sub = try it.str(args[1]);
    if (sub.len > 0 and std.mem.startsWith(u8, "capture", sub)) return capture(it, args[2..]);
    if (sub.len > 0 and std.mem.startsWith(u8, "displays", sub)) return displays(it, args[2..]);
    return it.failCode(try std.fmt.allocPrint(it.alloc(), "TCL LOOKUP SUBCOMMAND {s}", .{sub}), "unknown or ambiguous subcommand \"{s}\": must be capture, or displays", .{sub});
}

pub const Options = struct {
    interactive: bool = false,
    display: ?[]const u8 = null,
    window: ?u32 = null,
    region: ?[4]i64 = null,
    timeout: ?u32 = null,
    file: ?[]const u8 = null,
    data: bool = false,
    command: ?[]const u8 = null,
};

fn timeoutOf(it: *Interp, v: Value) Error!u32 {
    const n = try it.int(v);
    if (n < 0 or n > std.math.maxInt(u32)) return it.fail("bad timeout \"{d}\": must be from 0 to 4294967295 ms", .{n});
    return @intCast(n);
}

pub fn parse(it: *Interp, args: []const Value) Error!Options {
    var o: Options = .{};
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const w = try it.str(args[i]);
        if (std.mem.eql(u8, w, "-interactive")) {
            o.interactive = true;
            continue;
        }
        if (std.mem.eql(u8, w, "-data")) {
            o.data = true;
            continue;
        }
        const takes = std.mem.eql(u8, w, "-display") or std.mem.eql(u8, w, "-window") or std.mem.eql(u8, w, "-region") or
            std.mem.eql(u8, w, "-timeout") or std.mem.eql(u8, w, "-file") or std.mem.eql(u8, w, "-command");
        if (!takes) return it.failCode("TCL LOOKUP INDEX option", "bad option \"{s}\": must be -command, -data, -display, -file, -interactive, -region, -timeout, or -window", .{w});
        if (i + 1 >= args.len) return it.wrongArgs(capture_usage);
        i += 1;
        const v = args[i];
        if (std.mem.eql(u8, w, "-display")) {
            o.display = try it.str(v);
        } else if (std.mem.eql(u8, w, "-window")) {
            const text = try it.str(v);
            const n = std.fmt.parseInt(u32, text, 0) catch
                return it.failCode("ZTCL SCREEN NOWINDOW", "bad window id \"{s}\": must be a count, such as 0x1e00007", .{text});
            o.window = n;
        } else if (std.mem.eql(u8, w, "-region")) {
            const parts = try it.list(v);
            if (parts.len != 4) return it.fail("bad region \"{s}\": must be a list of x y width height", .{try it.str(v)});
            var r: [4]i64 = undefined;
            for (parts, &r) |p, *d| d.* = try it.int(p);
            if (r[2] <= 0 or r[3] <= 0) return it.fail("bad region \"{s}\": the width and the height must be more than 0", .{try it.str(v)});
            o.region = r;
        } else if (std.mem.eql(u8, w, "-timeout")) {
            o.timeout = try timeoutOf(it, v);
        } else if (std.mem.eql(u8, w, "-command")) {
            o.command = try it.str(v);
        } else {
            o.file = try it.str(v);
        }
    }
    if (o.data and o.file != null) return it.fail("-data and -file cannot go together", .{});
    if (o.display != null and o.window != null) return it.fail("-display and -window cannot go together", .{});
    if (o.file != null and it.capabilities & @backingInt(interp.Capability.file) == 0)
        return it.failCode("ZTCL SCREEN CAPABILITY file", "-file needs the capability file", .{});
    return o;
}

fn fail(it: *Interp, comptime code: []const u8, comptime fmt: []const u8, args: anytype) Error {
    return it.failCode("ZTCL SCREEN " ++ code, fmt, args);
}

fn unsupported(it: *Interp, comptime what: []const u8) Error {
    return fail(it, "UNSUPPORTED", what, .{});
}

fn capture(it: *Interp, args: []const Value) Error!Value {
    const o = try parse(it, args);
    const timeout: u32 = o.timeout orelse if (o.interactive) interactive_timeout else default_timeout;
    const out: job.Output = .{ .region = o.region, .data = o.data, .file = o.file };
    // A host with a screenshot of its own: the web, iOS, and Android.
    if (it.hosts.device) |h| if (h.screenshot != null) {
        const script = o.command orelse return unsupported(it, "a screenshot on this platform waits for the user: it needs -command");
        var req: HostStart = .{ .host = h, .req = .{ .interactive = o.interactive, .display = o.display orelse "", .window = if (o.window) |w| w else null, .timeout_ms = timeout } };
        try job.begin(it, script, timeout, out, finishPng, hostStart, &req);
        return Value.empty;
    };
    if (o.command) |script| {
        // Linux, Windows, and macOS: the picture now, the script later.
        var now = o;
        now.data = true;
        now.file = null;
        now.command = null;
        const v = captureNow(it, now, timeout) catch |e| {
            if (e != error.TclError) return e;
            try job.failNow(it, script, try it.str(it.err.code), try it.str(it.result));
            return Value.empty;
        };
        try job.ready(it, script, v.bytes.data, .{ .data = o.data, .file = o.file }, finishPng);
        return Value.empty;
    }
    return captureNow(it, o, timeout);
}

const HostStart = struct { host: @import("../device.zig").Host, req: job.Request };

fn hostStart(j: *job.Job, ctx: ?*anyopaque) bool {
    const s: *HostStart = @ptrCast(@alignCast(ctx.?));
    return s.host.screenshot.?(s.host.ctx, j, s.req);
}

/// The result of the PNG of a job: cropped to `-region`, as bytes, as
/// `-file`, or as a file of the temp folder. The wasm build has no temp
/// folder: its result is the bytes.
fn finishPng(it: *Interp, bytes: []const u8, out: job.Output) Error!Value {
    const a = it.alloc();
    var data = bytes;
    if (out.region) |r| {
        const img = png.decode(a, data) catch return fail(it, "UNSUPPORTED", "cannot read the PNG of the host", .{});
        const part = (try png.crop(a, img, r[0], r[1], r[2], r[3])) orelse
            return it.fail("the region {d} {d} {d} {d} is outside the picture of {d} by {d}", .{ r[0], r[1], r[2], r[3], img.width, img.height });
        data = try png.encode(a, part.width, part.height, part.rgba);
    } else {
        // The bytes of the job go away with the job, before the script
        // reads its result: the value keeps a copy.
        data = try a.dupe(u8, data);
    }
    if (out.file) |path| {
        try writeRooted(it, path, data);
        return .{ .str = try a.dupe(u8, path) };
    }
    if (out.data or builtin.cpu.arch.isWasm()) return value.newBytes(a, data);
    return .{ .str = try writeTemp(it, data) };
}

fn captureNow(it: *Interp, o: Options, timeout: u32) Error!Value {
    if (comptime on_windows) return finish(it, o, try winCapture(it, o));
    if (comptime on_macos) return finish(it, o, try macCapture(it, o, timeout));
    if (comptime !on_linux) return unsupported(it, "ztcl::screen capture has no backend on this platform yet");
    const a = it.alloc();
    const wayland = env(it, "WAYLAND_DISPLAY") != null;
    const display = env(it, "DISPLAY");
    // The portal: on Wayland, for a picker, and when there is no X11.
    if (o.interactive or wayland or display == null) {
        if (o.display != null or o.window != null) return unsupported(it, "the Screenshot portal takes the whole screen or the area that the user picks: -display and -window need X11");
        const path = portal(it, o.interactive, timeout) catch |e| {
            if (e == error.TclError and display != null and !o.interactive and codeIs(it, "ZTCL SCREEN UNSUPPORTED")) {
                return finish(it, o, try x11Capture(it, o, display.?, timeout));
            }
            return e;
        };
        if (o.region == null and o.file == null and !o.data) return .{ .str = path };
        const bytes = try readHost(it, path);
        const img = png.decode(a, bytes) catch return fail(it, "UNSUPPORTED", "cannot read the PNG of the portal at \"{s}\"", .{path});
        return finish(it, o, img);
    }
    return finish(it, o, try x11Capture(it, o, display.?, timeout));
}

/// Crops the picture to `-region`, and gives the PNG as `-data`, as
/// `-file`, or as a new file of the temp folder.
fn finish(it: *Interp, o: Options, img0: png.Image) Error!Value {
    const a = it.alloc();
    var img = img0;
    if (o.region) |r| img = (try png.crop(a, img, r[0], r[1], r[2], r[3])) orelse
        return it.fail("the region {d} {d} {d} {d} is outside the picture of {d} by {d}", .{ r[0], r[1], r[2], r[3], img.width, img.height });
    const bytes = try png.encode(a, img.width, img.height, img.rgba);
    if (o.data) return value.newBytes(a, bytes);
    if (o.file) |path| {
        try writeRooted(it, path, bytes);
        return .{ .str = path };
    }
    return .{ .str = try writeTemp(it, bytes) };
}

fn codeIs(it: *Interp, code: []const u8) bool {
    const c = it.str(it.err.code) catch return false;
    return std.mem.startsWith(u8, c, code);
}

/// The value of `name` in the environment of the host, or null.
fn env(it: *Interp, name: []const u8) ?[]const u8 {
    for (it.hosts.env) |e| {
        if (e.len > name.len and e[name.len] == '=' and std.mem.startsWith(u8, e, name)) {
            const v = e[name.len + 1 ..];
            return if (v.len == 0) null else v;
        }
    }
    return null;
}

/// A screenshot of the portal, with the errors of `ztcl::screen`.
fn portal(it: *Interp, interactive: bool, timeout: u32) Error![]const u8 {
    return lin.portalScreenshot(it, interactive, "", timeout) catch |e| {
        if (e != error.TclError) return e;
        if (codeIs(it, "DBUS CANCELED")) return fail(it, "CANCELED", "the screenshot was canceled", .{});
        if (codeIs(it, "DBUS FAILED")) return fail(it, "DENIED", "the desktop refused the screenshot", .{});
        if (codeIs(it, "DBUS TIMEOUT")) return fail(it, "TIMEOUT", "the screenshot took longer than {d} ms", .{timeout});
        if (codeIs(it, "DBUS NOSERVICE") or codeIs(it, "DBUS NOBUS"))
            return unsupported(it, "no Screenshot portal: the desktop has no xdg-desktop-portal, and no X11 display is set");
        if (codeIs(it, "org.freedesktop.portal.Error.NotAllowed") or codeIs(it, "DBUS org.freedesktop.portal.Error.NotAllowed"))
            return fail(it, "DENIED", "the desktop does not allow screenshots", .{});
        return e;
    };
}

fn x11Error(it: *Interp, e: x11.Error, timeout: u32) Error {
    return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.Timeout => fail(it, "TIMEOUT", "the X server took longer than {d} ms", .{timeout}),
        error.NoDisplay => unsupported(it, "cannot reach the X11 display"),
        error.Refused => fail(it, "DENIED", "the X server refused the connection", .{}),
        error.Unsupported => unsupported(it, "the X server gives pixels in a form that ztcl::screen does not read"),
        error.BadWindow, error.BadMatch => fail(it, "NOWINDOW", "no shown window with that id", .{}),
        error.Io => fail(it, "UNSUPPORTED", "the connection to the X server failed: errno {d}", .{x11.last_errno}),
        error.XError => fail(it, "UNSUPPORTED", "the X server gave the error {d}", .{x11.last_x_error}),
        else => fail(it, "UNSUPPORTED", "the X server failed: {s}", .{@errorName(e)}),
    };
}

/// Opens the display `display` of X11 and reads the setup.
fn x11Open(it: *Interp, display: []const u8, timeout: u32) Error!x11.Conn {
    if (comptime !on_linux) unreachable;
    const a = it.alloc();
    const d = x11.parseDisplay(display) orelse return unsupported(it, "the X11 display is on another host: ztcl::screen reaches only a local display");
    const fd = x11.open(d.number) catch |e| return x11Error(it, e, timeout);
    var c: x11.Conn = .{ .fd = fd, .deadline = x11.deadlineIn(timeout) };
    errdefer c.close(a);
    var cookie: ?[]const u8 = null;
    const auth_path = env(it, "XAUTHORITY") orelse if (env(it, "HOME")) |h| try std.fmt.allocPrint(a, "{s}/.Xauthority", .{h}) else null;
    if (auth_path) |p| if (try readHostOpt(it, p)) |data| {
        var uts: std.os.linux.utsname = undefined;
        _ = std.os.linux.uname(&uts);
        const host = std.mem.sliceTo(&uts.nodename, 0);
        cookie = x11.findCookie(data, host, d.number);
    };
    x11.setup(&c, a, cookie, d.screen) catch |e| return x11Error(it, e, timeout);
    return c;
}

fn x11Capture(it: *Interp, o: Options, display: []const u8, timeout: u32) Error!png.Image {
    if (comptime !on_linux) unreachable;
    const a = it.alloc();
    var c = try x11Open(it, display, timeout);
    defer c.close(a);
    if (o.window) |w| {
        const g = x11.geometry(&c, a, w) catch |e| return x11Error(it, e, timeout);
        return x11.getImage(&c, a, w, 0, 0, g.width, g.height) catch |e| x11Error(it, e, timeout);
    }
    var x: i32 = 0;
    var y: i32 = 0;
    var w: u32 = c.width;
    var h: u32 = c.height;
    if (o.display) |id| {
        const list = x11.monitors(&c, a) catch |e| return x11Error(it, e, timeout);
        const m = for (list) |m| {
            if (std.mem.eql(u8, m.name, id)) break m;
        } else return fail(it, "NODISPLAY", "no display \"{s}\": ztcl::screen displays gives the ids", .{id});
        x = m.x;
        y = m.y;
        w = m.width;
        h = m.height;
    }
    if (w == 0 or h == 0) return unsupported(it, "the display has no size");
    return x11.getImage(&c, a, c.root, @intCast(x), @intCast(y), @intCast(w), @intCast(h)) catch |e| x11Error(it, e, timeout);
}

fn displays(it: *Interp, args: []const Value) Error!Value {
    var timeout: u32 = default_timeout;
    if (args.len > 0) {
        const w = try it.str(args[0]);
        if (!std.mem.eql(u8, w, "-timeout")) return it.failCode("TCL LOOKUP INDEX option", "bad option \"{s}\": must be -timeout", .{w});
        if (args.len != 2) return it.wrongArgs(displays_usage);
        timeout = try timeoutOf(it, args[1]);
    }
    if (comptime on_windows) {
        win.load() catch |e| return winError(it, e);
        const list = win.monitors(it.alloc()) catch |e| return winError(it, e);
        var out: std.ArrayList(Value) = .empty;
        for (list) |m| try out.append(it.alloc(), try displayDict(it, m.name, m.x, m.y, m.width, m.height, m.scale, m.primary));
        return value.newList(it.alloc(), out.items);
    }
    if (comptime on_macos) {
        const list = mac.backend.displays(it.alloc()) catch |e| return macError(it, e, timeout);
        var out: std.ArrayList(Value) = .empty;
        for (list) |m| try out.append(it.alloc(), try displayDict(it, try std.fmt.allocPrint(it.alloc(), "{d}", .{m.id}), m.x, m.y, m.width, m.height, m.scale, m.primary));
        return value.newList(it.alloc(), out.items);
    }
    if (comptime !on_linux) return unsupported(it, "ztcl::screen displays has no backend on this platform yet");
    const display = env(it, "DISPLAY") orelse return unsupported(it, "ztcl::screen displays needs an X11 display (on Wayland, Xwayland)");
    const a = it.alloc();
    var c = try x11Open(it, display, timeout);
    defer c.close(a);
    const list = x11.monitors(&c, a) catch |e| return x11Error(it, e, timeout);
    var out: std.ArrayList(Value) = .empty;
    for (list) |m| try out.append(a, try displayDict(it, m.name, m.x, m.y, m.width, m.height, 1, m.primary));
    return value.newList(a, out.items);
}

/// The dict of one display of `displays`.
fn displayDict(it: *Interp, name: []const u8, x: i32, y: i32, w: u32, h: u32, scale: f64, primary: bool) Error!Value {
    const d = [_]Value{
        .{ .str = "id" },      .{ .str = name },
        .{ .str = "x" },       .{ .int = x },
        .{ .str = "y" },       .{ .int = y },
        .{ .str = "width" },   .{ .int = w },
        .{ .str = "height" },  .{ .int = h },
        .{ .str = "scale" },   if (scale == 1) Value{ .int = 1 } else Value{ .double = scale },
        .{ .str = "primary" }, .{ .int = @intFromBool(primary) },
    };
    return value.newList(it.alloc(), &d);
}

fn winError(it: *Interp, e: win.Error) Error {
    return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.NoWindow => fail(it, "NOWINDOW", "no shown window with that id", .{}),
        error.Failed => fail(it, "DENIED", "Windows refused the picture of the screen", .{}),
    };
}

fn macError(it: *Interp, e: mac.Error, timeout: u32) Error {
    return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.Denied => fail(it, "DENIED", "no Screen Recording permission: turn it on for this program in System Settings > Privacy & Security > Screen & System Audio Recording", .{}),
        error.NoWindow => fail(it, "NOWINDOW", "no shown window with that id", .{}),
        error.NoDisplay => fail(it, "NODISPLAY", "no such display: ztcl::screen displays gives the ids", .{}),
        error.Timeout => fail(it, "TIMEOUT", "no picture within {d} ms", .{timeout}),
        error.Unsupported => unsupported(it, "macOS gave no picture: no display, or a picture too large"),
        error.Failed => fail(it, "UNSUPPORTED", "macOS did not give the picture", .{}),
    };
}

/// A picture on macOS: ScreenCaptureKit, else CoreGraphics (`mac.zig`).
fn macCapture(it: *Interp, o: Options, timeout: u32) Error!png.Image {
    if (comptime !on_macos) unreachable;
    if (o.interactive) return unsupported(it, "-interactive needs the picker of ScreenCaptureKit, which ztcl::screen does not have yet");
    var display: ?u32 = null;
    if (o.display) |id| display = std.fmt.parseInt(u32, id, 10) catch
        return fail(it, "NODISPLAY", "no display \"{s}\": ztcl::screen displays gives the ids", .{id});
    return mac.capture(it.alloc(), display, o.window, timeout) catch |e| macError(it, e, timeout);
}

/// A picture on Windows: GDI (`win.zig`).
fn winCapture(it: *Interp, o: Options) Error!png.Image {
    if (comptime !on_windows) unreachable;
    if (o.interactive) return unsupported(it, "-interactive needs Windows.Graphics.Capture, which ztcl::screen does not have yet");
    win.load() catch |e| return winError(it, e);
    const a = it.alloc();
    if (o.window) |w| return win.capture(a, w, 0, 0, 0, 0) catch |e| winError(it, e);
    var r = win.desktop();
    if (o.display) |id| {
        const list = win.monitors(a) catch |e| return winError(it, e);
        const m = for (list) |m| {
            if (std.mem.eql(u8, m.name, id)) break m;
        } else return fail(it, "NODISPLAY", "no display \"{s}\": ztcl::screen displays gives the ids", .{id});
        r = .{ .left = m.x, .top = m.y, .right = m.x + @as(i32, @intCast(m.width)), .bottom = m.y + @as(i32, @intCast(m.height)) };
    }
    return win.capture(a, null, r.left, r.top, @intCast(@max(r.right - r.left, 0)), @intCast(@max(r.bottom - r.top, 0))) catch |e| winError(it, e);
}

/// The whole host file `path`, which a system wrote outside the root
/// folder, or null.
fn readHostOpt(it: *Interp, path: []const u8) Error!?[]const u8 {
    const a = it.alloc();
    const fd = switch (try fsroot.openHostPath(it, path, .{}, 0)) {
        .fd => |x| x,
        .err => return null,
    };
    defer sys.close(fd);
    var data: std.ArrayList(u8) = .empty;
    while (true) {
        if (data.items.len > x11.max_reply) return null;
        try data.ensureUnusedCapacity(a, 65536);
        const n = switch (sys.readFile(fd, data.unusedCapacitySlice())) {
            .n => |x| x,
            .err => return null,
        };
        if (n == 0) break;
        data.items.len += n;
    }
    return data.items;
}

fn readHost(it: *Interp, path: []const u8) Error![]const u8 {
    return (try readHostOpt(it, path)) orelse fail(it, "UNSUPPORTED", "cannot read the picture \"{s}\"", .{path});
}

/// Writes `bytes` to a new file of the temp folder of the host and gives
/// its path.
fn writeTemp(it: *Interp, bytes: []const u8) Error![]const u8 {
    const a = it.alloc();
    const is_win = builtin.os.tag == .windows;
    const dir = env(it, "TMPDIR") orelse env(it, "TEMP") orelse env(it, "TMP") orelse if (is_win) "C:\\Windows\\Temp" else "/tmp";
    const sep = if (is_win) "\\" else "/";
    // The name has a mark of this interpreter and a count; a name that
    // is there already gets the next count.
    const mark: u32 = @truncate(std.hash.Wyhash.hash(0, std.mem.asBytes(&@intFromPtr(it))));
    var tries: usize = 0;
    while (tries < 100) : (tries += 1) {
        const path = try std.fmt.allocPrint(a, "{s}{s}ztcl-screen-{x:0>8}-{d}.png", .{ std.mem.trimEnd(u8, dir, "/\\"), sep, mark, file_count.fetchAdd(1, .monotonic) });
        const fd = switch (try fsroot.openHostPath(it, path, .{ .access = .write, .create = true, .exclusive = true }, 0o600)) {
            .fd => |x| x,
            .err => |e| if (e == .EXIST) continue else return fail(it, "UNSUPPORTED", "cannot write a file in the temp folder \"{s}\"", .{dir}),
        };
        defer sys.close(fd);
        var at: usize = 0;
        while (at < bytes.len) {
            switch (sys.writeFile(fd, bytes[at..])) {
                .n => |w| at += w,
                .err => return fail(it, "UNSUPPORTED", "cannot write the file \"{s}\"", .{path}),
            }
        }
        return path;
    }
    return fail(it, "UNSUPPORTED", "cannot make a new file in the temp folder \"{s}\"", .{dir});
}

/// Writes `bytes` to `path` through `file` and its root folder.
fn writeRooted(it: *Interp, path: []const u8, bytes: []const u8) Error!void {
    const a = it.alloc();
    const what = try std.fmt.allocPrint(a, "couldn't write file \"{s}\": ", .{path});
    const rel = (try fsroot.normal(it, path)) orelse return it.failCode("POSIX EACCES {permission denied}", "{s}permission denied", .{what});
    const fd = switch (try fsroot.openRel(it, rel, .{ .access = .write, .create = true, .truncate = true }, 0o666)) {
        .fd => |x| x,
        .err => |e| return fsroot.posixError(it, e, what),
    };
    defer sys.close(fd);
    var at: usize = 0;
    while (at < bytes.len) {
        switch (sys.writeFile(fd, bytes[at..])) {
            .n => |w| at += w,
            .err => |e| return fsroot.posixError(it, e, what),
        }
    }
}
