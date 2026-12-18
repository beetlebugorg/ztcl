//! The hardware cursor of the VideoCore firmware for the Tcl OS
//! (ztcl#2530): a small image that the display hardware puts over the
//! frame buffer. A move of the cursor is one mailbox call: the frame
//! buffer does not change, so the cursor moves with no wait for a frame.
//!
//! Two tags of the property interface (channel 8, `mailbox.zig`):
//! - 0x00008010, set cursor info: width, height, a word that is not used,
//!   the bus address of the pixels, and the hot spot x and y. The pixels
//!   are 32-bit ARGB, at most 64 by 64. The answer is 0 for valid.
//! - 0x00008011, set cursor state: enable (1 shows), x, y, and flags
//!   (bit 0: 0 for display coordinates, 1 for frame buffer coordinates).
//!   The answer is 0 for valid.
//!
//! The firmware reads the pixels from the RAM, so the ARM cleans their
//! lines before the info call, and keeps the image in a static buffer.
//!
//! Sources: the wiki of the firmware of the Raspberry Pi, "Mailbox
//! property interface", the section "Cursor".
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const builtin = @import("builtin");
const mailbox = @import("mailbox.zig");

const tag_info = 0x0000_8010;
const tag_state = 0x0000_8011;
pub const max_side = 64;

/// The last answers of the firmware, for a status: the result of the
/// call, the code of the buffer, the code of the tag, and its value.
/// The flags of the state call: 1 for the coordinates of the frame
/// buffer, 0 for those of the display.
pub var flags: u32 = 1;

pub var info_answer: [4]u32 = @splat(0);
pub var state_answer: [4]u32 = @splat(0);

var pixels: [max_side * max_side]u32 align(64) = @splat(0);

/// The ARGB value of a round dot of SIDE pixels at (X, Y): COLOR inside,
/// a white ring of 1.5 pixels at the edge, so the dot shows on a dark and
/// on a light app, and clear outside. Coverage of 4 by 4 samples gives a
/// smooth edge.
pub fn dotPixel(side: u32, x: u32, y: u32, color: u32) u32 {
    const r: f32 = @as(f32, @floatFromInt(side)) / 2;
    var inside: u32 = 0;
    var core: u32 = 0;
    for (0..4) |sy| for (0..4) |sx| {
        const px = @as(f32, @floatFromInt(x)) + (@as(f32, @floatFromInt(sx)) + 0.5) / 4 - r;
        const py = @as(f32, @floatFromInt(y)) + (@as(f32, @floatFromInt(sy)) + 0.5) / 4 - r;
        const d = @sqrt(px * px + py * py);
        if (d < r - 0.5) inside += 1;
        if (d < r - 2.0) core += 1;
    };
    if (inside == 0) return 0;
    const a: u32 = inside * 255 / 16;
    const rgb: u32 = if (core * 2 >= inside) color & 0xffffff else 0xffffff;
    return a << 24 | rgb;
}

/// Sets the image of the cursor to a dot of SIDE pixels with its hot spot
/// in the middle. Gives false when the firmware refuses it.
pub fn setDot(side: u32, color: u32) bool {
    const s = @min(side, max_side);
    for (0..s) |y| for (0..s) |x| {
        pixels[y * s + x] = dotPixel(s, @intCast(x), @intCast(y), color);
    };
    if (builtin.cpu.arch != .aarch64 or builtin.is_test) return true;
    var a = @intFromPtr(&pixels);
    const end = a + s * s * 4;
    while (a < end) : (a += 64) asm volatile ("dc civac, %[a]"
        :
        : [a] "r" (a),
        : .{ .memory = true });
    asm volatile ("dsb sy" ::: .{ .memory = true });
    const bus: u32 = @intCast(@intFromPtr(&pixels) | 0xC000_0000);
    var buf: [12]u32 align(16) = .{ 12 * 4, 0, tag_info, 24, 0, s, s, 0, bus, s / 2, s / 2, 0 };
    const ok = mailbox.call(&buf);
    info_answer = .{ @intFromBool(ok), buf[1], buf[4], buf[5] };
    return ok and buf[5] == 0;
}

/// Shows the cursor at (X, Y) in the coordinates of the frame buffer, or
/// hides it. Gives false when the firmware refuses it.
pub fn show(on: bool, x: u32, y: u32) bool {
    if (builtin.cpu.arch != .aarch64 or builtin.is_test) return true;
    var buf: [10]u32 align(16) = .{ 10 * 4, 0, tag_state, 16, 0, @intFromBool(on), x, y, flags, 0 };
    const ok = mailbox.call(&buf);
    state_answer = .{ @intFromBool(ok), buf[1], buf[4], buf[5] };
    return ok and buf[5] == 0;
}

test "cursor: a dot is clear at the corner, solid at the middle, with a white ring" {
    try std.testing.expectEqual(@as(u32, 0), dotPixel(32, 0, 0, 0xff7a45));
    try std.testing.expectEqual(@as(u32, 0xffff7a45), dotPixel(32, 16, 16, 0xff7a45));
    try std.testing.expectEqual(@as(u32, 0xffffffff), dotPixel(32, 16, 1, 0xff7a45) | 0xff000000);
}
