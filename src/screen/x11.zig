//! A small client of the X11 protocol for `ztcl::screen` on Linux
//! (ztcl#2378): it takes a picture of the root window or of one window
//! with GetImage, and lists the monitors with RandR 1.5. It speaks the
//! protocol on the Unix socket of `$DISPLAY` and links no library.
//!
//! The connection sends the setup with the cookie MIT-MAGIC-COOKIE-1 of
//! the display from the Xauthority file, when the file has one. The setup
//! reply gives the root window, the pixmap formats, and the visuals. A
//! request waits for its reply; an event in between is skipped. GetImage
//! in ZPixmap form gives the pixels in the format of the depth of the
//! drawable; each pixel becomes RGBA through the masks of its visual.
//!
//! The server is not trusted: each length is checked against the bytes
//! read, a reply is at most `max_reply` bytes, and each read and write
//! waits with poll until the deadline of the command.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const png = @import("png.zig");
const linux = std.os.linux;

pub const supported = builtin.os.tag == .linux;

/// The largest reply: a picture of 16384 by 16384 pixels of 4 bytes.
pub const max_reply: usize = 1 << 30;

pub const Error = error{ OutOfMemory, Timeout, Io, Closed, BadReply, Refused, Unsupported, NoDisplay, BadWindow, BadMatch, XError };

/// The errno of the last error.Io, for the message.
pub threadlocal var last_errno: u16 = 0;
/// The code of the last error of the X server.
pub threadlocal var last_x_error: u8 = 0;

fn io(e: linux.E) Error {
    last_errno = @backingInt(e);
    return error.Io;
}

pub const Visual = struct { id: u32, red: u32, green: u32, blue: u32 };
pub const Format = struct { depth: u8, bpp: u8, pad: u8 };

pub const Monitor = struct {
    name: []const u8,
    x: i32,
    y: i32,
    width: u32,
    height: u32,
    primary: bool,
};

pub const Conn = struct {
    fd: i32,
    deadline: i64,
    root: u32 = 0,
    width: u16 = 0,
    height: u16 = 0,
    lsb: bool = true,
    formats: []Format = &.{},
    visuals: []Visual = &.{},
    /// The bytes read past the last reply.
    buf: std.ArrayList(u8) = .empty,

    pub fn close(c: *Conn, a: std.mem.Allocator) void {
        _ = linux.close(c.fd);
        a.free(c.formats);
        a.free(c.visuals);
        c.buf.deinit(a);
    }
};

fn nowMs() i64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(i64, ts.sec) * 1000 + @divTrunc(ts.nsec, 1_000_000);
}

pub fn deadlineIn(ms: u32) i64 {
    return nowMs() + ms;
}

/// The display number and the screen of `$DISPLAY` such as `:0` or
/// `unix:1.0`. A display on another host is null: the protocol goes only
/// to a local socket.
pub fn parseDisplay(d: []const u8) ?struct { number: u32, screen: u32 } {
    const colon = std.mem.lastIndexOfScalar(u8, d, ':') orelse return null;
    const host = d[0..colon];
    if (host.len > 0 and !std.mem.eql(u8, host, "unix")) return null;
    const rest = d[colon + 1 ..];
    const dot = std.mem.indexOfScalar(u8, rest, '.');
    const n = std.fmt.parseInt(u32, if (dot) |k| rest[0..k] else rest, 10) catch return null;
    const s = if (dot) |k| std.fmt.parseInt(u32, rest[k + 1 ..], 10) catch return null else 0;
    return .{ .number = n, .screen = s };
}

/// The cookie MIT-MAGIC-COOKIE-1 of display `number` on the local host
/// `host` in the Xauthority file `data`, or null.
pub fn findCookie(data: []const u8, host: []const u8, number: u32) ?[]const u8 {
    var num_buf: [10]u8 = undefined;
    const num = std.fmt.bufPrint(&num_buf, "{d}", .{number}) catch unreachable;
    var p: usize = 0;
    while (p + 2 <= data.len) {
        const family = std.mem.readInt(u16, data[p..][0..2], .big);
        p += 2;
        var fields: [4][]const u8 = undefined;
        for (&fields) |*f| {
            if (p + 2 > data.len) return null;
            const n = std.mem.readInt(u16, data[p..][0..2], .big);
            p += 2;
            if (n > data.len - p) return null;
            f.* = data[p..][0..n];
            p += n;
        }
        // FamilyLocal (256) names the host; FamilyWild (65535) is each one.
        const here = family == 65535 or (family == 256 and std.mem.eql(u8, fields[0], host));
        const disp = fields[1].len == 0 or std.mem.eql(u8, fields[1], num);
        if (here and disp and std.mem.eql(u8, fields[2], "MIT-MAGIC-COOKIE-1")) return fields[3];
    }
    return null;
}

/// Opens the local socket of display `number`: the abstract name first,
/// as the X server of Linux listens on both, then the path.
pub fn open(number: u32) Error!i32 {
    var path_buf: [64]u8 = undefined;
    const path = std.fmt.bufPrint(&path_buf, "/tmp/.X11-unix/X{d}", .{number}) catch unreachable;
    for ([_]bool{ true, false }) |abstract| {
        var sa: linux.sockaddr.un = .{ .path = undefined };
        @memset(&sa.path, 0);
        const off: usize = @intFromBool(abstract);
        @memcpy(sa.path[off..][0..path.len], path);
        const len = path.len + off + @intFromBool(!abstract);
        const s = linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
        if (linux.errno(s) != .SUCCESS) return io(linux.errno(s));
        const fd: i32 = @intCast(s);
        const alen: linux.socklen_t = @intCast(@offsetOf(linux.sockaddr.un, "path") + len);
        if (linux.errno(linux.connect(fd, @ptrCast(&sa), alen)) == .SUCCESS) return fd;
        _ = linux.close(fd);
    }
    return error.NoDisplay;
}

fn wait(c: *Conn, events: i16) Error!void {
    while (true) {
        const left = c.deadline - nowMs();
        if (left <= 0) return error.Timeout;
        var p = [_]linux.pollfd{.{ .fd = c.fd, .events = events, .revents = 0 }};
        const r = linux.poll(&p, 1, @intCast(@min(left, std.math.maxInt(i32))));
        switch (linux.errno(r)) {
            .SUCCESS => if (r > 0) return,
            .INTR => {},
            else => |e| return io(e),
        }
    }
}

fn writeAll(c: *Conn, bytes: []const u8) Error!void {
    var off: usize = 0;
    while (off < bytes.len) {
        try wait(c, linux.POLL.OUT);
        const r = linux.sendto(c.fd, bytes[off..].ptr, bytes.len - off, linux.MSG.NOSIGNAL | linux.MSG.DONTWAIT, null, 0);
        switch (linux.errno(r)) {
            .SUCCESS => off += r,
            .INTR, .AGAIN => {},
            .PIPE, .CONNRESET => return error.Closed,
            else => |e| return io(e),
        }
    }
}

/// Reads until `c.buf` has `n` bytes.
fn need(c: *Conn, a: std.mem.Allocator, n: usize) Error!void {
    if (n > max_reply + 64) return error.BadReply;
    try c.buf.ensureTotalCapacity(a, n);
    while (c.buf.items.len < n) {
        try wait(c, linux.POLL.IN);
        const room = c.buf.allocatedSlice()[c.buf.items.len..];
        const r = linux.recvfrom(c.fd, room.ptr, room.len, linux.MSG.DONTWAIT, null, null);
        switch (linux.errno(r)) {
            .SUCCESS => {
                if (r == 0) return error.Closed;
                c.buf.items.len += r;
            },
            .INTR, .AGAIN => {},
            .CONNRESET => return error.Closed,
            else => |e| return io(e),
        }
    }
}

/// Drops the first `n` bytes of `c.buf`.
fn take(c: *Conn, n: usize) void {
    const rest = c.buf.items.len - n;
    std.mem.copyForwards(u8, c.buf.items[0..rest], c.buf.items[n..]);
    c.buf.items.len = rest;
}

fn pad4(n: usize) usize {
    return (n + 3) & ~@as(usize, 3);
}

/// Sends the setup with the cookie `cookie` (or none) and reads the
/// root, the formats, and the visuals of screen `screen`.
pub fn setup(c: *Conn, a: std.mem.Allocator, cookie: ?[]const u8, screen: u32) Error!void {
    const name = if (cookie != null) "MIT-MAGIC-COOKIE-1" else "";
    const data = cookie orelse "";
    var req: std.ArrayList(u8) = .empty;
    defer req.deinit(a);
    try req.appendSlice(a, &.{ 'l', 0, 11, 0, 0, 0 });
    try req.appendSlice(a, std.mem.asBytes(&std.mem.nativeToLittle(u16, @intCast(name.len))));
    try req.appendSlice(a, std.mem.asBytes(&std.mem.nativeToLittle(u16, @intCast(data.len))));
    try req.appendSlice(a, &.{ 0, 0 });
    try req.appendSlice(a, name);
    try req.appendNTimes(a, 0, pad4(name.len) - name.len);
    try req.appendSlice(a, data);
    try req.appendNTimes(a, 0, pad4(data.len) - data.len);
    try writeAll(c, req.items);
    try need(c, a, 8);
    const status = c.buf.items[0];
    const len = @as(usize, std.mem.readInt(u16, c.buf.items[6..8], .little)) * 4;
    try need(c, a, 8 + len);
    const s = c.buf.items[0 .. 8 + len];
    defer take(c, 8 + len);
    if (status != 1) return error.Refused;
    if (s.len < 40) return error.BadReply;
    const vendor_len = std.mem.readInt(u16, s[24..26], .little);
    const nscreens = s[28];
    const nformats = s[29];
    c.lsb = s[30] == 0;
    var p: usize = 40 + pad4(vendor_len);
    if (p + @as(usize, nformats) * 8 > s.len) return error.BadReply;
    c.formats = try a.alloc(Format, nformats);
    for (c.formats, 0..) |*f, i| {
        const b = s[p + i * 8 ..];
        f.* = .{ .depth = b[0], .bpp = b[1], .pad = b[2] };
    }
    p += @as(usize, nformats) * 8;
    var visuals: std.ArrayList(Visual) = .empty;
    errdefer visuals.deinit(a);
    if (screen >= nscreens) return error.NoDisplay;
    for (0..nscreens) |k| {
        if (p + 40 > s.len) return error.BadReply;
        const scr = s[p..];
        if (k == screen) {
            c.root = std.mem.readInt(u32, scr[0..4], .little);
            c.width = std.mem.readInt(u16, scr[20..22], .little);
            c.height = std.mem.readInt(u16, scr[22..24], .little);
        }
        const ndepths = scr[39];
        p += 40;
        for (0..ndepths) |_| {
            if (p + 8 > s.len) return error.BadReply;
            const nvis = std.mem.readInt(u16, s[p + 2 ..][0..2], .little);
            p += 8;
            if (p + @as(usize, nvis) * 24 > s.len) return error.BadReply;
            for (0..nvis) |_| {
                const v = s[p..];
                if (k == screen) try visuals.append(a, .{
                    .id = std.mem.readInt(u32, v[0..4], .little),
                    .red = std.mem.readInt(u32, v[8..12], .little),
                    .green = std.mem.readInt(u32, v[12..16], .little),
                    .blue = std.mem.readInt(u32, v[16..20], .little),
                });
                p += 24;
            }
        }
    }
    c.visuals = try visuals.toOwnedSlice(a);
}

/// Sends request `req` and reads its reply: the 32 bytes of the header
/// and the rest. The caller frees nothing: the reply is in `c.buf` until
/// the next call, so `done` drops it.
fn request(c: *Conn, a: std.mem.Allocator, req: []const u8) Error![]const u8 {
    try writeAll(c, req);
    while (true) {
        try need(c, a, 32);
        switch (c.buf.items[0]) {
            0 => {
                const code = c.buf.items[1];
                last_x_error = code;
                take(c, 32);
                return switch (code) {
                    3, 9 => error.BadWindow,
                    8 => error.BadMatch,
                    else => error.XError,
                };
            },
            1 => {
                const extra = @as(usize, std.mem.readInt(u32, c.buf.items[4..8], .little)) * 4;
                if (extra > max_reply) return error.BadReply;
                try need(c, a, 32 + extra);
                return c.buf.items[0 .. 32 + extra];
            },
            // An event: skipped.
            else => take(c, 32),
        }
    }
}

fn done(c: *Conn, reply: []const u8) void {
    take(c, reply.len);
}

/// The size of the window `w`.
pub fn geometry(c: *Conn, a: std.mem.Allocator, w: u32) Error!struct { width: u16, height: u16 } {
    var req: [8]u8 = .{ 14, 0, 2, 0, 0, 0, 0, 0 };
    std.mem.writeInt(u32, req[4..8], w, .little);
    const r = try request(c, a, &req);
    defer done(c, r);
    return .{ .width = std.mem.readInt(u16, r[16..18], .little), .height = std.mem.readInt(u16, r[18..20], .little) };
}

/// The picture of the part `x y w h` of `drawable` in RGBA.
pub fn getImage(c: *Conn, a: std.mem.Allocator, drawable: u32, x: i16, y: i16, w: u16, h: u16) Error!png.Image {
    var req: [20]u8 = undefined;
    req[0..4].* = .{ 73, 2, 5, 0 };
    std.mem.writeInt(u32, req[4..8], drawable, .little);
    std.mem.writeInt(i16, req[8..10], x, .little);
    std.mem.writeInt(i16, req[10..12], y, .little);
    std.mem.writeInt(u16, req[12..14], w, .little);
    std.mem.writeInt(u16, req[14..16], h, .little);
    std.mem.writeInt(u32, req[16..20], 0xffffffff, .little);
    const r = try request(c, a, &req);
    defer done(c, r);
    const depth = r[1];
    const vid = std.mem.readInt(u32, r[8..12], .little);
    const vis = for (c.visuals) |v| {
        if (v.id == vid) break v;
    } else return error.Unsupported;
    const fmt = for (c.formats) |f| {
        if (f.depth == depth) break f;
    } else return error.BadReply;
    return pixels(a, r[32..], w, h, fmt, vis, c.lsb);
}

/// The RGBA of the ZPixmap `data` of `w` by `h` pixels.
pub fn pixels(a: std.mem.Allocator, data: []const u8, w: u16, h: u16, fmt: Format, vis: Visual, lsb: bool) Error!png.Image {
    const bytes: usize = switch (fmt.bpp) {
        16, 24, 32 => fmt.bpp / 8,
        else => return error.Unsupported,
    };
    if (fmt.pad == 0 or fmt.pad % 8 != 0) return error.BadReply;
    const pad_bytes: usize = fmt.pad / 8;
    const stride = (@as(usize, w) * bytes + pad_bytes - 1) / pad_bytes * pad_bytes;
    if (h > 0 and data.len < stride * (h - 1) + @as(usize, w) * bytes) return error.BadReply;
    const out = try a.alloc(u8, @as(usize, w) * h * 4);
    for (0..h) |row| {
        for (0..w) |col| {
            const src = data[row * stride + col * bytes ..][0..bytes];
            var v: u32 = 0;
            for (0..bytes) |k| {
                const b: u32 = if (lsb) src[k] else src[bytes - 1 - k];
                v |= b << @intCast(8 * k);
            }
            out[(row * w + col) * 4 ..][0..4].* = .{ channel(v, vis.red), channel(v, vis.green), channel(v, vis.blue), 255 };
        }
    }
    return .{ .width = w, .height = h, .rgba = out };
}

/// The 8 bits of the channel of `mask` in the pixel `v`.
fn channel(v: u32, mask: u32) u8 {
    if (mask == 0) return 0;
    const shift: u5 = @intCast(@ctz(mask));
    const bits: u6 = @popCount(mask);
    const raw = (v & mask) >> shift;
    if (bits >= 8) return @truncate(raw >> @intCast(bits - 8));
    // Fewer bits: repeat them to fill 8, so the top value gives 255.
    const max = (@as(u32, 1) << @intCast(bits)) - 1;
    return @intCast(raw * 255 / max);
}

/// The monitors of RandR 1.5, or one monitor for the screen when the
/// server has no RandR 1.5.
pub fn monitors(c: *Conn, a: std.mem.Allocator) Error![]Monitor {
    const op = try extension(c, a, "RANDR");
    if (op) |major| {
        var qv: [12]u8 = .{ major, 0, 3, 0, 1, 0, 0, 0, 5, 0, 0, 0 };
        const v = try request(c, a, &qv);
        const minor = std.mem.readInt(u32, v[12..16], .little);
        const maj = std.mem.readInt(u32, v[8..12], .little);
        done(c, v);
        if (maj > 1 or (maj == 1 and minor >= 5)) {
            var req: [12]u8 = .{ major, 42, 3, 0, 0, 0, 0, 0, 1, 0, 0, 0 };
            std.mem.writeInt(u32, req[4..8], c.root, .little);
            const r = try request(c, a, &req);
            const n = std.mem.readInt(u32, r[12..16], .little);
            // Each monitor has 24 bytes and its outputs: the count is
            // checked against the reply.
            if (n > (r.len - 32) / 24) {
                done(c, r);
                return error.BadReply;
            }
            const list = try a.alloc(Monitor, n);
            const atoms = try a.alloc(u32, n);
            defer a.free(atoms);
            var p: usize = 32;
            var bad = false;
            for (list, atoms) |*m, *atom| {
                if (p + 24 > r.len) {
                    bad = true;
                    break;
                }
                const b = r[p..];
                atom.* = std.mem.readInt(u32, b[0..4], .little);
                const nout = std.mem.readInt(u16, b[6..8], .little);
                m.* = .{
                    .name = "",
                    .primary = b[4] != 0,
                    .x = std.mem.readInt(i16, b[8..10], .little),
                    .y = std.mem.readInt(i16, b[10..12], .little),
                    .width = std.mem.readInt(u16, b[12..14], .little),
                    .height = std.mem.readInt(u16, b[14..16], .little),
                };
                p += 24 + @as(usize, nout) * 4;
            }
            done(c, r);
            if (bad) {
                a.free(list);
                return error.BadReply;
            }
            for (list, atoms, 0..) |*m, atom, i| m.name = atomName(c, a, atom) catch try std.fmt.allocPrint(a, "{d}", .{i});
            if (list.len > 0) return list;
            a.free(list);
        }
    }
    const one = try a.alloc(Monitor, 1);
    one[0] = .{ .name = try a.dupe(u8, "0"), .x = 0, .y = 0, .width = c.width, .height = c.height, .primary = true };
    return one;
}

/// The major opcode of the extension `name`, or null.
fn extension(c: *Conn, a: std.mem.Allocator, name: []const u8) Error!?u8 {
    var req: std.ArrayList(u8) = .empty;
    defer req.deinit(a);
    const words: u16 = @intCast(2 + pad4(name.len) / 4);
    try req.appendSlice(a, &.{ 98, 0 });
    try req.appendSlice(a, std.mem.asBytes(&std.mem.nativeToLittle(u16, words)));
    try req.appendSlice(a, std.mem.asBytes(&std.mem.nativeToLittle(u16, @intCast(name.len))));
    try req.appendSlice(a, &.{ 0, 0 });
    try req.appendSlice(a, name);
    try req.appendNTimes(a, 0, pad4(name.len) - name.len);
    const r = try request(c, a, req.items);
    defer done(c, r);
    return if (r[8] != 0) r[9] else null;
}

fn atomName(c: *Conn, a: std.mem.Allocator, atom: u32) Error![]const u8 {
    var req: [8]u8 = .{ 17, 0, 2, 0, 0, 0, 0, 0 };
    std.mem.writeInt(u32, req[4..8], atom, .little);
    const r = try request(c, a, &req);
    defer done(c, r);
    const n = std.mem.readInt(u16, r[8..10], .little);
    if (32 + @as(usize, n) > r.len) return error.BadReply;
    return a.dupe(u8, r[32..][0..n]);
}

test "x11: the display, the cookie, and the channels of a pixel" {
    const d = parseDisplay(":1.0").?;
    try std.testing.expectEqual(@as(u32, 1), d.number);
    try std.testing.expectEqual(@as(u32, 2), parseDisplay("unix:0.2").?.screen);
    try std.testing.expect(parseDisplay("example.org:0") == null);
    try std.testing.expect(parseDisplay("") == null);
    // Two entries: one of another host, then a wild one of display 1.
    const auth = "\x01\x00\x00\x05other\x00\x011\x00\x12MIT-MAGIC-COOKIE-1\x00\x02ab" ++
        "\xff\xff\x00\x00\x00\x011\x00\x12MIT-MAGIC-COOKIE-1\x00\x02cd";
    try std.testing.expectEqualStrings("cd", findCookie(auth, "box", 1).?);
    try std.testing.expect(findCookie(auth, "box", 2) == null);
    try std.testing.expect(findCookie(auth[0..10], "box", 1) == null);
    try std.testing.expectEqual(@as(u8, 255), channel(0xf800, 0xf800));
    try std.testing.expectEqual(@as(u8, 0x12), channel(0x123456, 0xff0000));
    const img = try pixels(std.testing.allocator, &.{ 0x56, 0x34, 0x12, 0, 0, 0, 0, 0, 0, 0, 0xff, 0 }, 1, 2, .{ .depth = 24, .bpp = 32, .pad = 64 }, .{ .id = 1, .red = 0xff0000, .green = 0xff00, .blue = 0xff }, true);
    defer std.testing.allocator.free(img.rgba);
    try std.testing.expectEqualSlices(u8, &.{ 0x12, 0x34, 0x56, 255, 0xff, 0, 0, 255 }, img.rgba);
}
