//! The framebuffer of the Raspberry Pi for the Tcl OS (ztcl#2440): the
//! mailbox call that allocates a buffer of 32-bit pixels, which the
//! VideoCore firmware scans out to HDMI. An embedder draws into it, such
//! as the framebuffer output of ztk (`fbdev.zig`) through a host of its
//! own.
//!
//! `open` sends one property call through the mailbox with these tags:
//! the physical size, the virtual size (the same), a depth of 32 bits,
//! the pixel order BGR (the 32-bit value 0x00RRGGBB, XRGB8888 in the
//! names of DRM), the allocation of the buffer (aligned to 16
//! bytes), and the pitch. A size of 0 by 0 asks the firmware for the
//! size of the display first (the tag "get physical size"), and takes
//! 800 by 480 when the firmware gives none.
//!
//! The firmware gives the bus address of the buffer, and the ARM address
//! is the bus address with the top two bits clear. The buffer is in the
//! memory of the GPU. `open` maps its blocks as Normal memory with no
//! caches (`uk/a64/mmu.zig` `setUncached`), so a write reaches the
//! display with no cache maintenance.
//!
//! `openPages` asks for a virtual buffer of several pages, each of the
//! size of the display, one below the other. The display shows one of
//! them, and `show` changes which (the tag "set virtual offset"). So a
//! program draws a whole picture into a page that is not on the display,
//! and shows it when it is done.
//!
//! The firmware can answer with the other pixel order. `Framebuffer.format`
//! has the order of the answer.
//!
//! Source: the wiki of the firmware of the Raspberry Pi, "Mailbox
//! property interface", the framebuffer tags (0x00040001, 0x00040003,
//! 0x00040008, 0x00048003 to 0x00048006, 0x00048009).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const mailbox = @import("mailbox.zig");
const mmu = @import("../a64/mmu.zig");

/// The order of the bytes of a pixel, in the names of DRM.
pub const Format = enum {
    /// The 32-bit value 0x00RRGGBB: blue at the lowest address.
    xrgb8888,
    /// The 32-bit value 0x00BBGGRR: red at the lowest address.
    xbgr8888,
};

pub const Framebuffer = struct {
    /// The ARM address of the first pixel.
    base: usize,
    /// The bytes of the buffer.
    size: usize,
    width: u32,
    height: u32,
    /// The bytes from the start of one row to the start of the next.
    pitch: u32,
    format: Format,
    /// The pages of `height` rows in the buffer, one below the other.
    pages: u32 = 1,

    /// The memory of the page K.
    pub fn page(f: Framebuffer, k: u32) []u8 {
        const bytes = @as(usize, f.pitch) * f.height;
        return @as([*]u8, @ptrFromInt(f.base + k * bytes))[0..bytes];
    }
};

/// The last result of `open`, for `status`.
var opened: ?Framebuffer = null;
var status_buf: [64]u8 = undefined;
var status_text: []const u8 = "no framebuffer";

/// Class display: the size and format of the framebuffer.
pub fn status() []const u8 {
    return status_text;
}

pub const default_width: u32 = 800;
pub const default_height: u32 = 480;

/// The size of the display from the firmware, or null.
fn displaySize() ?[2]u32 {
    var buf: [8]u32 align(16) = .{ 8 * 4, 0, 0x0004_0003, 8, 0, 0, 0, 0 };
    if (!mailbox.call(&buf)) return null;
    if (buf[5] == 0 or buf[6] == 0) return null;
    return .{ buf[5], buf[6] };
}

/// Asks the firmware for a framebuffer of `width` by `height` pixels, or
/// of the size of the display for 0 by 0. Gives null when the firmware
/// gives no buffer.
pub fn open(width: u32, height: u32) ?Framebuffer {
    return openPages(width, height, 1);
}

/// `open` with room for PAGES pages. The firmware can give fewer:
/// `Framebuffer.pages` has the count, 1 or more. The display shows page 0.
pub fn openPages(width: u32, height: u32, pages: u32) ?Framebuffer {
    var w = width;
    var h = height;
    if (w == 0 or h == 0) {
        const d = displaySize() orelse .{ default_width, default_height };
        w = d[0];
        h = d[1];
    }
    var buf: [32]u32 align(16) = .{
        32 * 4,      0,
        0x0004_8003, 8,
        0,           w,
        h,           0x0004_8004,
        8,           0,
        w,           h * @max(pages, 1),
        0x0004_8005, 4,
        0,           32,
        0x0004_8006, 4,
        0,           0,
        0x0004_0001, 8,
        0,           16,
        0,           0x0004_0008,
        4,           0,
        0,           0,
        0,           0,
    };
    if (!mailbox.call(&buf)) return null;
    const f = answer(&buf) orelse return null;
    mmu.setUncached(f.base, f.base + f.size);
    opened = f;
    status_text = std.fmt.bufPrint(&status_buf, "framebuffer {d}x{d} {s}", .{ f.width, f.height, @tagName(f.format) }) catch "framebuffer";
    return f;
}

/// Reads the answer of the firmware in the buffer of `open`. The address
/// is a bus address: the ARM address is its low 30 bits. Null when the
/// firmware gave no buffer, or a buffer that is too small for its size.
fn answer(buf: *const [32]u32) ?Framebuffer {
    const addr: usize = buf[23] & 0x3fff_ffff;
    const size: usize = buf[24];
    const pitch = buf[28];
    if (addr == 0 or buf[15] != 32 or pitch < buf[5] * 4) return null;
    if (size < @as(usize, pitch) * buf[6]) return null;
    // The pages that the virtual rows and the bytes of the buffer hold.
    if (buf[6] == 0) return null;
    const page_bytes = @as(usize, pitch) * buf[6];
    const pages: u32 = @intCast(@max(1, @min(buf[11] / buf[6], size / page_bytes)));
    return .{
        .pages = pages,
        .base = addr,
        .size = size,
        .width = buf[5],
        .height = buf[6],
        .pitch = pitch,
        .format = if (buf[19] == 1) .xbgr8888 else .xrgb8888,
    };
}

/// Shows the page K of the buffer of `openPages` on the display. False
/// when the firmware does not take it, or K is no page.
pub fn show(k: u32) bool {
    const f = opened orelse return false;
    if (k >= f.pages) return false;
    const y = k * f.height;
    var buf: [8]u32 align(16) = .{ 8 * 4, 0, 0x0004_8009, 8, 0, 0, y, 0 };
    if (!mailbox.call(&buf)) return false;
    return buf[5] == 0 and buf[6] == y;
}

test "the answer of the firmware to a framebuffer request" {
    var buf: [32]u32 = @splat(0);
    buf[5] = 800;
    buf[6] = 480;
    buf[15] = 32;
    buf[19] = 0;
    buf[23] = 0xfe80_0000;
    buf[24] = 800 * 4 * 480;
    buf[28] = 800 * 4;
    // With no virtual rows in the answer, it is one page.
    try std.testing.expectEqual(@as(u32, 1), answer(&buf).?.pages);
    // Three pages of virtual rows, and bytes for two of them.
    buf[11] = 480 * 3;
    buf[24] = 800 * 4 * 480 * 2;
    try std.testing.expectEqual(@as(u32, 2), answer(&buf).?.pages);
    buf[24] = 800 * 4 * 480;
    const f = answer(&buf).?;
    try std.testing.expectEqual(@as(usize, 0x3e80_0000), f.base);
    try std.testing.expectEqual(Format.xrgb8888, f.format);
    buf[19] = 1;
    try std.testing.expectEqual(Format.xbgr8888, answer(&buf).?.format);
    // A buffer that is smaller than its rows.
    buf[24] = 800 * 4;
    try std.testing.expect(answer(&buf) == null);
    buf[24] = 800 * 4 * 480;
    // No buffer.
    buf[23] = 0;
    try std.testing.expect(answer(&buf) == null);
}
