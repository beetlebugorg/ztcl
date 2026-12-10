//! The small widgets of the TUI kit, drawn into a `Screen`: a sparkline
//! of the last values of a metric, a bar meter with eighths of a cell,
//! and a box with a title.
//!
//! A sparkline scales its values to the largest one that it shows, with
//! the block elements from `▁` to `█`; a value of 0 is a space, so an
//! idle metric is blank. A meter fills `width` cells in eighths with `█`
//! and the partial blocks from `▏` to `▉`. In the ASCII mode of a screen,
//! these characters become `.`, `:`, `=`, and `#` (`screen.asciiOf`).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const screen = @import("screen.zig");
const Screen = screen.Screen;
const Style = screen.Style;

const levels = [_]u21{ '▁', '▂', '▃', '▄', '▅', '▆', '▇', '█' };
const eighths = [_]u21{ ' ', '▏', '▎', '▍', '▌', '▋', '▊', '▉' };

/// The last `width` values, the newest at the right.
pub fn sparkline(s: *Screen, x: u16, y: u16, width: u16, values: []const u64, style: Style) void {
    const n = @min(values.len, width);
    const shown = values[values.len - n ..];
    var top: u64 = 0;
    for (shown) |v| top = @max(top, v);
    const start = x + (width - @as(u16, @intCast(n)));
    for (shown, 0..) |v, i| {
        const c = s.at(start + @as(u16, @intCast(i)), y) orelse return;
        c.* = .{ .style = style, .ch = if (v == 0 or top == 0) ' ' else levels[@min(levels.len - 1, (v * levels.len - 1) / top)] };
    }
}

/// A bar of `width` cells, full at `frac` 1.
pub fn meter(s: *Screen, x: u16, y: u16, width: u16, frac: f64, style: Style) void {
    const f = std.math.clamp(frac, 0, 1);
    const units: u32 = @intFromFloat(@round(f * @as(f64, @floatFromInt(width)) * 8));
    var i: u16 = 0;
    while (i < width) : (i += 1) {
        const c = s.at(x + i, y) orelse return;
        const left = @as(i64, units) - @as(i64, i) * 8;
        c.* = .{ .style = style, .ch = if (left >= 8) '█' else if (left <= 0) ' ' else eighths[@intCast(left)] };
    }
}

/// A box of lines with `title` in its top line, and a blank inside.
pub fn box(s: *Screen, x: u16, y: u16, w: u16, h: u16, title: []const u8, style: Style) void {
    if (w < 2 or h < 2) return;
    s.fill(x, y, w, h, ' ', style);
    s.fill(x + 1, y, w - 2, 1, '─', style);
    s.fill(x + 1, y + h - 1, w - 2, 1, '─', style);
    s.fill(x, y + 1, 1, h - 2, '│', style);
    s.fill(x + w - 1, y + 1, 1, h - 2, '│', style);
    if (s.at(x, y)) |c| c.* = .{ .ch = '┌', .style = style };
    if (s.at(x + w - 1, y)) |c| c.* = .{ .ch = '┐', .style = style };
    if (s.at(x, y + h - 1)) |c| c.* = .{ .ch = '└', .style = style };
    if (s.at(x + w - 1, y + h - 1)) |c| c.* = .{ .ch = '┘', .style = style };
    if (title.len > 0) {
        var st = style;
        st.bold = true;
        _ = s.put(x + 2, y, " ", style);
        const n = s.put(x + 3, y, title[0..@min(title.len, w -| 6)], st);
        _ = s.put(x + 3 + n, y, " ", style);
    }
}

test "a sparkline, a meter, and a box" {
    var s = try Screen.init(std.testing.allocator, 12, 4);
    defer s.deinit();
    sparkline(&s, 0, 0, 6, &.{ 0, 1, 2, 4, 8 }, .{});
    meter(&s, 0, 1, 4, 0.5, .{});
    box(&s, 0, 2, 12, 2, "ab", .{});
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try s.plain(&out.writer, false);
    try std.testing.expectEqualStrings("  ▁▂▄█\n██\n┌─ ab ─────┐\n└──────────┘\n", out.written());
}
