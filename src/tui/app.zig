//! The widgets of `ztcl::tui` (docs/dev/tui.md), with no Tcl: the tree,
//! the packer, the drawing into a `Screen`, and the focus.
//!
//! A widget has a path, a kind, its options, and the place that the
//! packer gives it. The root `.` covers the screen. Each size is in
//! cells.
//!
//! The packer follows Tk's: a container keeps a cavity, the free part of
//! its inside, and gives each packed child in the order of `pack` a
//! parcel along one side of the cavity. A parcel has the size that the
//! child asks for, plus its share of the space left on that axis when it
//! has `-expand 1`. In its parcel the child fills along `-fill` and sits
//! by `-anchor`. A container that has no `-width` or `-height` asks for
//! the size that its packed children need, as Tk's geometry propagation.
//!
//! The focus moves in the order of creation among the widgets that take
//! it: a button that is not disabled. The focused widget has the accent
//! color and a mark, so the focus also shows with no color.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const screen = @import("screen.zig");
const Screen = screen.Screen;
const Style = screen.Style;

/// The most widgets of one app, and the longest text of one option: the
/// limits of a script (rule 5).
pub const max_widgets = 10_000;
pub const max_text = 64 << 10;
/// The largest screen of the test backend.
pub const max_side = 1000;

pub const Kind = enum { frame, label, button };
pub const Side = enum { top, bottom, left, right };
pub const Anchor = enum { n, ne, e, se, s, sw, w, nw, center };
pub const State = enum { normal, disabled };

pub const Rect = struct {
    x: u16 = 0,
    y: u16 = 0,
    w: u16 = 0,
    h: u16 = 0,

    pub fn contains(r: Rect, x: u16, y: u16) bool {
        return x >= r.x and y >= r.y and x < r.x +| r.w and y < r.y +| r.h;
    }
};

pub const Pack = struct {
    side: Side = .top,
    fill_x: bool = false,
    fill_y: bool = false,
    expand: bool = false,
    anchor: Anchor = .center,
    padx: u16 = 0,
    pady: u16 = 0,
    /// The place in the order of `pack` of the parent.
    seq: u32 = 0,
};

pub const Widget = struct {
    path: []u8,
    kind: Kind,
    parent: ?*Widget,
    /// The options. Each text is owned by the app.
    text: []u8 = &.{},
    textvariable: []u8 = &.{},
    command: []u8 = &.{},
    width: u16 = 0,
    height: u16 = 0,
    border: u16 = 0,
    padx: u16 = 0,
    pady: u16 = 0,
    anchor: Anchor = .center,
    state: State = .normal,
    fg: ?u24 = null,
    bg: ?u24 = null,
    bold: bool = false,
    dim: bool = false,
    reverse: bool = false,
    /// The text of `-textvariable` at the last layout.
    shown: []u8 = &.{},
    pack: ?Pack = null,
    rect: Rect = .{},
    /// The order of creation, for the focus.
    order: u32 = 0,

    pub fn takesFocus(w: *const Widget) bool {
        return w.kind == .button and w.state == .normal;
    }

    /// The text that the widget shows.
    pub fn label(w: *const Widget) []const u8 {
        return if (w.textvariable.len > 0) w.shown else w.text;
    }

    pub fn className(w: *const Widget) []const u8 {
        return switch (w.kind) {
            .frame => "Frame",
            .label => "Label",
            .button => "Button",
        };
    }
};

pub const Theme = struct {
    accent: u24,
    guide: u24,

    pub const light: Theme = .{ .accent = 0x2a64c8, .guide = 0xb4ac9c };
    pub const dark: Theme = .{ .accent = 0x6fa3ff, .guide = 0x56524a };
};

pub const App = struct {
    gpa: std.mem.Allocator,
    widgets: std.ArrayList(*Widget) = .empty,
    focus: ?*Widget = null,
    screen: Screen,
    theme: Theme = Theme.dark,
    next_order: u32 = 0,
    next_seq: u32 = 0,

    pub fn init(gpa: std.mem.Allocator, w: u16, h: u16) std.mem.Allocator.Error!App {
        var app: App = .{ .gpa = gpa, .screen = try Screen.init(gpa, w, h) };
        errdefer app.screen.deinit();
        const top = app.create(".", .frame, null) catch |e| switch (e) {
            error.TooMany => unreachable,
            else => |x| return x,
        };
        top.rect = .{ .w = w, .h = h };
        return app;
    }

    pub fn deinit(app: *App) void {
        for (app.widgets.items) |w| app.free(w);
        app.widgets.deinit(app.gpa);
        app.screen.deinit();
    }

    fn free(app: *App, w: *Widget) void {
        for ([_][]u8{ w.path, w.text, w.textvariable, w.command, w.shown }) |t| app.gpa.free(t);
        app.gpa.destroy(w);
    }

    pub fn root(app: *const App) *Widget {
        return app.widgets.items[0];
    }

    pub fn find(app: *const App, path: []const u8) ?*Widget {
        for (app.widgets.items) |w| if (std.mem.eql(u8, w.path, path)) return w;
        return null;
    }

    /// The path of the parent of `path`, or null for `.`.
    pub fn parentPath(path: []const u8) ?[]const u8 {
        if (std.mem.eql(u8, path, ".")) return null;
        const i = std.mem.lastIndexOfScalar(u8, path, '.') orelse return null;
        return if (i == 0) "." else path[0..i];
    }

    pub fn create(app: *App, path: []const u8, kind: Kind, parent: ?*Widget) error{ OutOfMemory, TooMany }!*Widget {
        if (app.widgets.items.len >= max_widgets) return error.TooMany;
        const w = try app.gpa.create(Widget);
        errdefer app.gpa.destroy(w);
        w.* = .{ .path = try app.gpa.dupe(u8, path), .kind = kind, .parent = parent, .order = app.next_order };
        errdefer app.gpa.free(w.path);
        app.next_order += 1;
        try app.widgets.append(app.gpa, w);
        return w;
    }

    pub fn setText(app: *App, slot: *[]u8, value: []const u8) error{ OutOfMemory, TooLong }!void {
        if (value.len > max_text) return error.TooLong;
        const copy = try app.gpa.dupe(u8, value);
        app.gpa.free(slot.*);
        slot.* = copy;
    }

    /// Destroys `w` and each widget below it. Gives the paths that went,
    /// in memory of `a`, so the caller can remove their commands.
    pub fn destroy(app: *App, a: std.mem.Allocator, w: *Widget) std.mem.Allocator.Error![][]const u8 {
        var gone: std.ArrayList([]const u8) = .empty;
        var i: usize = app.widgets.items.len;
        while (i > 0) {
            i -= 1;
            const x = app.widgets.items[i];
            if (x == app.root() and w != x) continue;
            if (!isUnder(x, w)) continue;
            try gone.append(a, try a.dupe(u8, x.path));
            if (app.focus == x) app.focus = null;
            _ = app.widgets.orderedRemove(i);
            app.free(x);
        }
        return gone.items;
    }

    fn isUnder(x: *const Widget, top: *const Widget) bool {
        var p: ?*const Widget = x;
        while (p) |q| : (p = q.parent) if (q == top) return true;
        return false;
    }

    pub fn pack(app: *App, w: *Widget, p: Pack) void {
        var q = p;
        q.seq = app.next_seq;
        app.next_seq += 1;
        w.pack = q;
    }

    // ---- Layout ----

    fn children(app: *const App, parent: *const Widget, buf: []*Widget) []*Widget {
        var n: usize = 0;
        for (app.widgets.items) |w| if (w.parent == parent and w.pack != null) {
            if (n == buf.len) break;
            buf[n] = w;
            n += 1;
        };
        const S = struct {
            fn less(_: void, a: *Widget, b: *Widget) bool {
                return a.pack.?.seq < b.pack.?.seq;
            }
        };
        std.mem.sort(*Widget, buf[0..n], {}, S.less);
        return buf[0..n];
    }

    /// The size that `w` asks for.
    pub fn request(app: *const App, w: *const Widget) [2]u16 {
        const b2 = 2 * w.border;
        return switch (w.kind) {
            .label => .{
                if (w.width > 0) w.width + 2 * w.padx else textWidth(w.label()) + 2 * w.padx,
                @max(w.height, 1) + 2 * w.pady,
            },
            .button => .{
                (if (w.width > 0) w.width else textWidth(w.label())) + 4 + 2 * w.padx,
                @max(w.height, 1) + 2 * w.pady,
            },
            .frame => blk: {
                if (w.width > 0 and w.height > 0) break :blk .{ w.width, w.height };
                var buf: [256]*Widget = undefined;
                var width: u16 = 0;
                var height: u16 = 0;
                var max_w: u16 = 0;
                var max_h: u16 = 0;
                for (app.children(w, &buf)) |c| {
                    const r = app.request(c);
                    const p = c.pack.?;
                    switch (p.side) {
                        .top, .bottom => {
                            max_w = @max(max_w, r[0] +| 2 * p.padx +| width);
                            height +|= r[1] +| 2 * p.pady;
                        },
                        .left, .right => {
                            max_h = @max(max_h, r[1] +| 2 * p.pady +| height);
                            width +|= r[0] +| 2 * p.padx;
                        },
                    }
                }
                break :blk .{
                    if (w.width > 0) w.width else @max(max_w, width) +| b2 +| 2 * w.padx,
                    if (w.height > 0) w.height else @max(max_h, height) +| b2 +| 2 * w.pady,
                };
            },
        };
    }

    /// Places each packed widget, from the root down.
    pub fn layout(app: *App) void {
        const r = app.root();
        r.rect = .{ .w = app.screen.w, .h = app.screen.h };
        app.arrange(r);
    }

    fn arrange(app: *App, parent: *Widget) void {
        var buf: [256]*Widget = undefined;
        const kids = app.children(parent, &buf);
        const in = parent.border + parent.padx;
        const inv = parent.border + parent.pady;
        var cav: Rect = .{ .x = parent.rect.x + in, .y = parent.rect.y + inv, .w = parent.rect.w -| 2 * in, .h = parent.rect.h -| 2 * inv };
        for (kids, 0..) |c, i| {
            const p = c.pack.?;
            const req = app.request(c);
            var frame: Rect = undefined;
            switch (p.side) {
                .top, .bottom => {
                    var fh = req[1] +| 2 * p.pady;
                    if (p.expand) fh +|= app.share(kids[i..], cav.h, true);
                    fh = @min(fh, cav.h);
                    frame = .{ .x = cav.x, .w = cav.w, .h = fh, .y = if (p.side == .top) cav.y else cav.y + cav.h - fh };
                    cav.h -= fh;
                    if (p.side == .top) cav.y += fh;
                },
                .left, .right => {
                    var fw = req[0] +| 2 * p.padx;
                    if (p.expand) fw +|= app.share(kids[i..], cav.w, false);
                    fw = @min(fw, cav.w);
                    frame = .{ .y = cav.y, .h = cav.h, .w = fw, .x = if (p.side == .left) cav.x else cav.x + cav.w - fw };
                    cav.w -= fw;
                    if (p.side == .left) cav.x += fw;
                },
            }
            const room_w = frame.w -| 2 * p.padx;
            const room_h = frame.h -| 2 * p.pady;
            const w = if (p.fill_x) room_w else @min(req[0], room_w);
            const h = if (p.fill_y) room_h else @min(req[1], room_h);
            const ax: u16 = switch (p.anchor) {
                .w, .nw, .sw => 0,
                .e, .ne, .se => room_w - w,
                else => (room_w - w) / 2,
            };
            const ay: u16 = switch (p.anchor) {
                .n, .nw, .ne => 0,
                .s, .sw, .se => room_h - h,
                else => (room_h - h) / 2,
            };
            c.rect = .{ .x = frame.x + p.padx + ax, .y = frame.y + p.pady + ay, .w = w, .h = h };
            app.arrange(c);
        }
    }

    /// The extra space of one expanding child on its axis, as Tk counts
    /// it: the children from here on that pack along the axis take their
    /// size from the room, and the rest is shared by those that expand;
    /// a child across the axis needs its own size in the room too, which
    /// can make the share smaller.
    fn share(app: *const App, rest: []const *Widget, room: u16, vertical: bool) u16 {
        var cav: i32 = room;
        var count: i32 = 0;
        var min: i32 = std.math.maxInt(i32);
        for (rest) |c| {
            const p = c.pack.?;
            const r = app.request(c);
            const need: i32 = if (vertical) @as(i32, r[1]) + 2 * @as(i32, p.pady) else @as(i32, r[0]) + 2 * @as(i32, p.padx);
            const along = (p.side == .top or p.side == .bottom) == vertical;
            if (!along) {
                if (count > 0) min = @min(min, @divTrunc(cav - need, count));
            } else {
                cav -= need;
                if (p.expand) count += 1;
            }
        }
        if (count == 0) return 0;
        min = @min(min, @divTrunc(cav, count));
        return @intCast(@max(min, 0));
    }

    // ---- Focus ----

    /// Moves the focus to the next widget that takes it, or the last one
    /// with `back`.
    pub fn focusNext(app: *App, back: bool) void {
        const cur: ?u32 = if (app.focus) |f| f.order else null;
        // The nearest order past the focus, and the first one for a wrap.
        var next: ?*Widget = null;
        var wrap: ?*Widget = null;
        for (app.widgets.items) |w| {
            if (!w.takesFocus() or !app.isMapped(w)) continue;
            const o = w.order;
            if (back) {
                if (cur == null or o < cur.?) {
                    if (next == null or o > next.?.order) next = w;
                }
                if (wrap == null or o > wrap.?.order) wrap = w;
            } else {
                if (cur == null or o > cur.?) {
                    if (next == null or o < next.?.order) next = w;
                }
                if (wrap == null or o < wrap.?.order) wrap = w;
            }
        }
        if (next orelse wrap) |w| app.focus = w;
    }

    /// True when `w` and each widget above it are packed.
    pub fn isMapped(app: *const App, w: *const Widget) bool {
        var p: ?*const Widget = w;
        while (p) |q| : (p = q.parent) {
            if (q == app.root()) return true;
            if (q.pack == null) return false;
        }
        return true;
    }

    /// The deepest mapped widget at a cell.
    pub fn at(app: *const App, x: u16, y: u16) ?*Widget {
        var best: ?*Widget = null;
        var depth: usize = 0;
        for (app.widgets.items) |w| {
            if (!app.isMapped(w) or !w.rect.contains(x, y)) continue;
            const d = std.mem.count(u8, w.path, ".");
            if (best == null or d >= depth) {
                best = w;
                depth = d;
            }
        }
        return best;
    }

    // ---- Drawing ----

    /// Lays out and draws each mapped widget into the screen.
    pub fn draw(app: *App) void {
        app.layout();
        app.screen.clear(.{});
        app.drawTree(app.root());
    }

    fn drawTree(app: *App, w: *Widget) void {
        app.drawOne(w);
        var buf: [256]*Widget = undefined;
        for (app.children(w, &buf)) |c| app.drawTree(c);
    }

    fn drawOne(app: *App, w: *Widget) void {
        const s = &app.screen;
        const r = w.rect;
        if (r.w == 0 or r.h == 0) return;
        const base: Style = .{ .fg = w.fg, .bg = w.bg, .bold = w.bold, .dim = w.dim or w.state == .disabled, .reverse = w.reverse };
        if (w.bg != null) s.fill(r.x, r.y, r.w, r.h, ' ', .{ .bg = w.bg });
        switch (w.kind) {
            .frame => if (w.border > 0 and r.w >= 2 and r.h >= 2) {
                const st: Style = .{ .fg = w.fg orelse app.theme.guide, .bg = w.bg };
                s.fill(r.x + 1, r.y, r.w - 2, 1, '─', st);
                s.fill(r.x + 1, r.y + r.h - 1, r.w - 2, 1, '─', st);
                s.fill(r.x, r.y + 1, 1, r.h - 2, '│', st);
                s.fill(r.x + r.w - 1, r.y + 1, 1, r.h - 2, '│', st);
                for ([_][2]u16{ .{ r.x, r.y }, .{ r.x + r.w - 1, r.y }, .{ r.x, r.y + r.h - 1 }, .{ r.x + r.w - 1, r.y + r.h - 1 } }, [_]u21{ '╭', '╮', '╰', '╯' }) |pos, ch| {
                    if (s.at(pos[0], pos[1])) |c| c.* = .{ .ch = ch, .style = st };
                }
            },
            .label => app.drawText(w, w.label(), r, base),
            .button => {
                const focused = app.focus == w;
                const st: Style = if (focused)
                    .{ .fg = app.theme.accent, .bold = true, .bg = w.bg }
                else
                    base;
                var buf: [max_text + 8]u8 = undefined;
                const t = std.fmt.bufPrint(&buf, "{s} {s} {s}", .{ if (focused) "▶" else "[", w.label(), if (focused) "◀" else "]" }) catch w.label();
                app.drawText(w, t, r, st);
            },
        }
    }

    fn drawText(app: *App, w: *const Widget, text: []const u8, r: Rect, st: Style) void {
        const s = &app.screen;
        const tw = textWidth(text);
        const inner = r.w -| 2 * w.padx;
        const x = r.x + w.padx + switch (w.anchor) {
            .w, .nw, .sw => @as(u16, 0),
            .e, .ne, .se => inner -| tw,
            else => (inner -| tw) / 2,
        };
        const y = r.y + w.pady + switch (w.anchor) {
            .n, .nw, .ne => @as(u16, 0),
            .s, .sw, .se => (r.h -| 2 * w.pady) -| 1,
            else => ((r.h -| 2 * w.pady) -| 1) / 2,
        };
        // The text stops at the right edge of the widget.
        var view = std.unicode.Utf8View.initUnchecked(text);
        var it = view.iterator();
        var col: u16 = 0;
        while (it.nextCodepoint()) |c| {
            if (x + col >= r.x + r.w) break;
            if (s.at(x + col, y)) |cell| cell.* = .{ .ch = if (c < 0x20) ' ' else c, .style = st };
            col += 1;
        }
    }
};

pub fn textWidth(t: []const u8) u16 {
    return @intCast(@min(std.unicode.utf8CountCodepoints(t) catch t.len, max_side));
}

pub fn parseAnchor(t: []const u8) ?Anchor {
    return std.meta.stringToEnum(Anchor, t);
}

/// A color of Tk: `#rrggbb`, `#rgb`, or a name of the basic set.
pub fn parseColor(t: []const u8) ?u24 {
    if (t.len == 7 and t[0] == '#') return std.fmt.parseInt(u24, t[1..], 16) catch null;
    if (t.len == 4 and t[0] == '#') {
        const v = std.fmt.parseInt(u12, t[1..], 16) catch return null;
        const r: u24 = (v >> 8) & 0xf;
        const g: u24 = (v >> 4) & 0xf;
        const b: u24 = v & 0xf;
        return (r * 17) << 16 | (g * 17) << 8 | b * 17;
    }
    const names = [_]struct { []const u8, u24 }{
        .{ "black", 0x000000 }, .{ "white", 0xffffff },  .{ "red", 0xff0000 },    .{ "green", 0x008000 },
        .{ "blue", 0x0000ff },  .{ "yellow", 0xffff00 }, .{ "cyan", 0x00ffff },   .{ "magenta", 0xff00ff },
        .{ "gray", 0xbebebe },  .{ "grey", 0xbebebe },   .{ "orange", 0xffa500 }, .{ "purple", 0xa020f0 },
        .{ "brown", 0xa52a2a }, .{ "pink", 0xffc0cb },   .{ "navy", 0x000080 },   .{ "darkgray", 0xa9a9a9 },
    };
    for (names) |n| if (std.ascii.eqlIgnoreCase(n[0], t)) return n[1];
    return null;
}

test "the packer places, fills, and expands in cells" {
    var app = try App.init(std.testing.allocator, 20, 6);
    defer app.deinit();
    const a = try app.create(".a", .label, app.root());
    try app.setText(&a.text, "top");
    app.pack(a, .{ .side = .top, .fill_x = true });
    const b = try app.create(".b", .button, app.root());
    try app.setText(&b.text, "Go");
    app.pack(b, .{ .side = .bottom, .anchor = .e });
    const c = try app.create(".c", .frame, app.root());
    c.border = 1;
    app.pack(c, .{ .side = .top, .fill_x = true, .fill_y = true, .expand = true });
    app.focusNext(false);
    app.draw();
    try std.testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 20, .h = 1 }, a.rect);
    try std.testing.expectEqual(Rect{ .x = 14, .y = 5, .w = 6, .h = 1 }, b.rect);
    try std.testing.expectEqual(Rect{ .x = 0, .y = 1, .w = 20, .h = 4 }, c.rect);
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try app.screen.plain(&out.writer, false);
    try std.testing.expectEqualStrings(
        \\        top
        \\╭──────────────────╮
        \\│                  │
        \\│                  │
        \\╰──────────────────╯
        \\              ▶ Go ◀
        \\
    , out.written());
    try std.testing.expectEqual(b, app.at(15, 5).?);
}

test "a color of Tk" {
    try std.testing.expectEqual(@as(?u24, 0x3366cc), parseColor("#3366cc"));
    try std.testing.expectEqual(@as(?u24, 0xff0000), parseColor("#f00"));
    try std.testing.expectEqual(@as(?u24, 0x000080), parseColor("Navy"));
    try std.testing.expectEqual(@as(?u24, null), parseColor("bogus"));
}
