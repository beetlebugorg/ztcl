//! The module `ztcl::vt`: the state of a terminal, on libghostty-vt.
//!
//! `Term` holds a `Terminal` of libghostty-vt and its stream. `write`
//! feeds bytes to the parser of the stream, and the stream changes the
//! grid, the cursor, the modes, and the scrollback. The bytes that the
//! terminal sends back to the program (the replies of DA, DSR, the mode
//! queries, and the OSC color queries) go to `reply`. `row` reads one row of the screen by its
//! index from the top of the scrollback. `dirty` runs an update of a
//! `RenderState`, which gives the rows that changed since the last
//! update, and the update clears the dirty flags of the terminal.
//!
//! The terminal does no I/O. Its `std.Io` is `std.Io.failing`, so the
//! Kitty image forms that read a file fail. The memory comes from the
//! counting allocator of the interpreter, so the memory limit applies.
//!
//! The Tcl command is an ensemble of subcommands on a handle. `ztk`
//! uses `Term` for the core of `ztk::terminal`.
//!
//! libghostty-vt is MIT code by Mitchell Hashimoto and the Ghostty
//! contributors (`docs/references/ghostty.md`).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const gvt = @import("ghostty-vt");
const cmds = @import("cmds.zig");
const interp = @import("interp/interp.zig");
const mods = @import("modules.zig");
const value = @import("value.zig");
const Interp = interp.Interp;
const Value = value.Value;
const Allocator = std.mem.Allocator;

/// A color of a cell: the default, an index of the 256-color palette,
/// or RGB.
pub const Color = union(enum) {
    default,
    index: u8,
    rgb: [3]u8,
};

pub const Attrs = packed struct(u16) {
    bold: bool = false,
    dim: bool = false,
    italic: bool = false,
    underline: bool = false,
    blink: bool = false,
    inverse: bool = false,
    hidden: bool = false,
    strike: bool = false,
    _pad: u8 = 0,
};

pub const Cell = struct {
    /// The first code point, or 0 for an empty cell.
    cp: u21 = 0,
    /// The other code points of the grapheme cluster of the cell, in
    /// order (with grapheme clusters on, mode 2027). A cluster of more
    /// than 1 + `extra.len` code points keeps the first ones.
    extra: [7]u21 = @splat(0),
    extra_len: u3 = 0,
    /// 1 for a normal cell, 2 for the first cell of a wide character,
    /// and 0 for the spacer after it.
    width: u2 = 1,
    attrs: Attrs = .{},
    fg: Color = .default,
    bg: Color = .default,
};

pub const MouseMode = enum { none, x10, normal, button, any };

pub const Modes = struct {
    cursor_keys_app: bool,
    keypad_app: bool,
    cursor_visible: bool,
    bracketed_paste: bool,
    focus_events: bool,
    mouse: MouseMode,
    mouse_sgr: bool,
    alt_screen: bool,
};

/// The work of the bytes of a `feed`, in bytes of work (`cmds.chargeWork`).
/// The time of the terminal does not grow with the bytes alone: a scroll,
/// an insert of lines, or a fill of the screen changes each cell, so 8
/// bytes of input on a screen of 4,096 by 4,096 cells ran for 17 ms, and
/// one `feed` ran for minutes with one compute unit. The scan reads the
/// control sequences well enough to know their kind. It keeps its state
/// between two chunks. A sequence that it does not know has the work of
/// one line, and bytes that the terminal reads as the text of a string
/// (OSC, DCS) can count as sequences here: the count is then too high,
/// never too low.
pub const Scan = struct {
    state: enum { ground, esc, hash, csi } = .ground,
    /// The first parameter of the CSI sequence.
    param: usize = 0,
    first_done: bool = false,
    any_param: bool = false,
    private: bool = false,
    /// True after a sequence set the margins. A line feed then moves
    /// the rows of the region.
    margins: bool = false,
    /// The last byte was 0xC2, the first byte of a C1 control in UTF-8.
    c2: bool = false,

    fn start(s: *Scan) void {
        s.state = .csi;
        s.param = 0;
        s.first_done = false;
        s.any_param = false;
        s.private = false;
    }

    /// The work of a line feed: the rows of the screen, or of the region
    /// between the margins, move.
    fn feedWork(s: *const Scan, rows: usize) usize {
        return rows *| @as(usize, if (s.margins) 256 else 8);
    }

    /// The work of `bytes` on a screen of `cols` by `rows` cells.
    pub fn cost(s: *Scan, bytes: []const u8, cols_in: usize, rows_in: usize) usize {
        const cols = @max(cols_in, 1);
        const rows = @max(rows_in, 1);
        // Each cell of the screen: 4 bytes of work for a cell.
        const full = rows *| cols *| 4;
        var w: usize = bytes.len;
        for (bytes) |b| {
            const c2 = s.c2;
            s.c2 = b == 0xC2;
            // A line feed, a vertical tab, and a form feed run in each
            // state.
            if (b >= 0x0a and b <= 0x0c) {
                w +|= s.feedWork(rows);
                continue;
            }
            switch (s.state) {
                .ground => switch (b) {
                    0x1b => s.state = .esc,
                    0x9b => if (c2) s.start(),
                    // IND, NEL, and RI as C1 controls.
                    0x84, 0x85, 0x8d => {
                        if (c2) w +|= full;
                    },
                    // A character at the end of a line wraps, and a wrap
                    // at the last line is a line feed: one for each
                    // `cols` characters.
                    else => {
                        if (b >= 0x20) w +|= s.feedWork(rows) / cols;
                    },
                },
                .esc => switch (b) {
                    '[' => s.start(),
                    '#' => s.state = .hash,
                    0x1b => {},
                    else => {
                        // RIS, and IND, NEL, and RI: a scroll.
                        if (b == 'c') s.margins = false;
                        if (b == 'c' or b == 'D' or b == 'E' or b == 'M') w +|= full;
                        s.state = .ground;
                    },
                },
                .hash => {
                    // DECALN fills the screen.
                    if (b == '8') w +|= full;
                    s.state = if (b == 0x1b) .esc else .ground;
                },
                .csi => switch (b) {
                    '0'...'9' => {
                        s.any_param = true;
                        if (!s.first_done) s.param = s.param *| 10 +| (b - '0');
                    },
                    ';', ':' => {
                        s.any_param = true;
                        s.first_done = true;
                    },
                    '<', '=', '>', '?' => s.private = true,
                    0x1b => s.state = .esc,
                    0x18, 0x1a => s.state = .ground,
                    0x40...0x7e => {
                        w +|= s.final(b, cols, full);
                        s.state = .ground;
                    },
                    else => {},
                },
            }
        }
        return w;
    }

    /// The work of the CSI sequence that ends with `b`.
    fn final(s: *Scan, b: u8, cols: usize, full: usize) usize {
        switch (b) {
            // Scroll up and down, insert and delete lines, and erase in
            // the display.
            'S', 'T', 'L', 'M', 'J' => return full,
            // A private mode can change the screen: the alternate
            // screen, and 80 or 132 columns.
            'h', 'l' => return if (s.private) full else cols *| 4,
            // The margins: top and bottom, and left and right.
            'r', 's' => {
                s.margins = s.any_param;
                return cols *| 4;
            },
            // REP writes the last character again.
            'b' => return std.math.clamp(s.param, 1, 65535) *| 8,
            else => return cols *| 4,
        }
    }
};

pub const Term = struct {
    gpa: Allocator,
    t: gvt.Terminal,
    stream: gvt.TerminalStream,
    render: gvt.RenderState = .empty,
    /// The bytes that the terminal sends back to the program.
    reply: std.ArrayList(u8) = .empty,
    bells: u32 = 0,
    /// True after a failed allocation of a reply.
    reply_failed: bool = false,
    /// The bytes of the pages that the memory count of the interpreter
    /// has for this terminal (`settle`).
    charged: usize = 0,
    /// The state of the count of the work of `feed`, and the work that
    /// has no compute unit yet.
    scan: Scan = .{},
    work: cmds.Meter = .{},

    /// A new terminal of `cols` by `rows` cells, with at most
    /// `scrollback` lines of scrollback.
    pub fn create(gpa: Allocator, cols: u16, rows: u16, scrollback: usize) !*Term {
        const self = try gpa.create(Term);
        errdefer gpa.destroy(self);
        self.* = .{
            .gpa = gpa,
            .t = try .init(std.Io.failing, gpa, .{
                .cols = @max(cols, 1),
                .rows = @max(rows, 1),
                .max_scrollback_bytes = null,
                .max_scrollback_lines = scrollback,
                // The OSC queries 10, 11, and 12 get black on white.
                .colors = .{
                    .foreground = .init(.{ .r = 0, .g = 0, .b = 0 }),
                    .background = .init(.{ .r = 255, .g = 255, .b = 255 }),
                    .cursor = .unset,
                    .palette = .default,
                },
            }),
            .stream = undefined,
        };
        self.stream = self.t.vtStream();
        // Grapheme clusters (mode 2027) are on, also after a reset, so
        // the cells and the cursor follow UAX #29 as modern terminals do.
        self.t.modes.setDefault(.grapheme_cluster, true);
        self.t.modes.set(.grapheme_cluster, true);
        self.stream.handler.effects.write_pty = writePty;
        self.stream.handler.effects.bell = bell;
        self.stream.handler.effects.device_attributes = deviceAttributes;
        return self;
    }

    pub fn destroy(self: *Term) void {
        const gpa = self.gpa;
        self.stream.deinit();
        self.render.deinit(gpa);
        self.reply.deinit(gpa);
        self.t.deinit(gpa);
        gpa.destroy(self);
    }

    fn fromHandler(h: *gvt.TerminalStream.Handler) *Term {
        const s: *gvt.TerminalStream = @alignCast(@fieldParentPtr("handler", h));
        return @alignCast(@fieldParentPtr("stream", s));
    }

    fn writePty(h: *gvt.TerminalStream.Handler, bytes: []const u8) void {
        const self = fromHandler(h);
        self.reply.appendSlice(self.gpa, bytes) catch {
            self.reply_failed = true;
        };
    }

    /// The reply of DA1, DA2, and DA3: the defaults of libghostty-vt.
    fn deviceAttributes(_: *gvt.TerminalStream.Handler) gvt.device_attributes.Attributes {
        return .{};
    }

    fn bell(h: *gvt.TerminalStream.Handler) void {
        fromHandler(h).bells +%= 1;
    }

    pub fn write(self: *Term, bytes: []const u8) void {
        self.stream.nextSlice(bytes);
    }

    /// The bytes of the pages of each screen of the terminal. libghostty-vt
    /// maps the pages from the system and not from the allocator of
    /// `create`, so the counting allocator does not see them.
    pub fn pageBytes(self: *const Term) usize {
        var total: usize = 0;
        var screens = self.t.screens.all;
        var each = screens.iterator();
        while (each.next()) |e| total += e.value.*.pages.page_size;
        return total;
    }

    /// The most bytes of one `write` between two counts of the pages. A
    /// newline makes a row, and a row has about 16 bytes for each column,
    /// so a chunk of this length adds about 1 MiB of pages at most.
    pub fn chunkLen(self: *const Term) usize {
        return std.math.clamp((1 << 20) / (@as(usize, self.t.cols) * 16), 16, 1 << 16);
    }

    pub fn resize(self: *Term, cols: u16, rows: u16) !void {
        try self.t.resize(self.gpa, .{ .cols = @max(cols, 1), .rows = @max(rows, 1) });
    }

    pub fn colCount(self: *const Term) u16 {
        return self.t.cols;
    }

    pub fn rowCount(self: *const Term) u16 {
        return self.t.rows;
    }

    fn pages(self: *const Term) *const gvt.PageList {
        return &self.t.screens.active.pages;
    }

    /// The count of scrollback lines above the active area.
    pub fn scrollbackLen(self: *const Term) usize {
        const p = self.pages();
        return p.total_rows - p.rows;
    }

    /// The cursor in the active area, from 0.
    pub fn cursor(self: *const Term) struct { x: u16, y: u16 } {
        const c = self.t.screens.active.cursor;
        return .{ .x = c.x, .y = c.y };
    }

    /// The DECSCUSR style: 0 for the default, then 1 to 6.
    pub fn cursorStyle(self: *const Term) u8 {
        const c = self.t.screens.active.cursor;
        const blink = self.t.modes.get(.cursor_blinking);
        const base: u8 = switch (c.cursor_style) {
            .block, .block_hollow => 1,
            .underline => 3,
            .bar => 5,
        };
        return if (blink) base else base + 1;
    }

    pub fn modes(self: *const Term) Modes {
        const m = &self.t.modes;
        return .{
            .cursor_keys_app = m.get(.cursor_keys),
            .keypad_app = m.get(.keypad_keys),
            .cursor_visible = m.get(.cursor_visible),
            .bracketed_paste = m.get(.bracketed_paste),
            .focus_events = m.get(.focus_event),
            .mouse = switch (self.t.flags.mouse_event) {
                .none => .none,
                .x10 => .x10,
                .normal => .normal,
                .button => .button,
                .any => .any,
            },
            .mouse_sgr = self.t.flags.mouse_format == .sgr,
            .alt_screen = self.t.screens.active_key == .alternate,
        };
    }

    /// The title from OSC 0 or OSC 2, or empty.
    pub fn title(self: *const Term) []const u8 {
        return self.t.getTitle() orelse "";
    }

    /// Reads row `y` of the screen (0 is the top of the scrollback) into
    /// `out`, which has `colCount()` cells. Returns true when the row wraps
    /// into the next row.
    pub fn row(self: *const Term, y: usize, out: []Cell) bool {
        @memset(out, .{});
        const pin = self.pages().pin(.{ .screen = .{ .x = 0, .y = @intCast(y) } }) orelse return false;
        const rc = pin.rowAndCell();
        const cells = pin.cells(.all);
        for (cells[0..@min(cells.len, out.len)], out[0..@min(cells.len, out.len)]) |*c, *o| {
            o.* = convert(pin, c);
        }
        return rc.row.wrap;
    }

    fn convert(pin: gvt.Pin, c: *const gvt.Cell) Cell {
        var o: Cell = .{};
        switch (c.content_tag) {
            .codepoint => o.cp = c.content.codepoint.data,
            .codepoint_grapheme => {
                o.cp = c.content.codepoint.data;
                if (pin.grapheme(c)) |more| {
                    const n = @min(more.len, o.extra.len);
                    @memcpy(o.extra[0..n], more[0..n]);
                    o.extra_len = @intCast(n);
                }
            },
            .bg_color_palette => o.bg = .{ .index = c.content.color_palette.data },
            .bg_color_rgb => {
                const v = c.content.color_rgb;
                o.bg = .{ .rgb = .{ v.r, v.g, v.b } };
            },
        }
        o.width = switch (c.wide) {
            .narrow => 1,
            .wide => 2,
            .spacer_tail, .spacer_head => 0,
        };
        if (c.style_id == 0 or c.content_tag == .bg_color_palette or c.content_tag == .bg_color_rgb) return o;
        const s = pin.style(c);
        o.fg = color(s.fg_color.value());
        o.bg = color(s.bg_color.value());
        o.attrs = .{
            .bold = s.flags.bold,
            .dim = s.flags.faint,
            .italic = s.flags.italic,
            .underline = s.flags.underline != .none,
            .blink = s.flags.blink,
            .inverse = s.flags.inverse,
            .hidden = s.flags.invisible,
            .strike = s.flags.strikethrough,
        };
        return o;
    }

    fn color(v: anytype) Color {
        return switch (v) {
            .none => .default,
            .palette => |i| .{ .index = i },
            .rgb => |c| .{ .rgb = .{ c.r, c.g, c.b } },
        };
    }

    /// Runs an update of the render state and appends the indexes of
    /// the rows of the active area that changed since the last call.
    /// A change of the size or of the colors gives each row.
    pub fn dirty(self: *Term, out: *std.ArrayList(u16), a: Allocator) !void {
        try self.render.update(self.gpa, &self.t);
        const full = self.render.dirty == .full;
        const flags = self.render.row_data.items(.dirty);
        for (flags, 0..) |*d, i| {
            if (full or d.*) try out.append(a, @intCast(i));
            d.* = false;
        }
        self.render.dirty = .false;
    }

    /// The text of the screen: each row of the active area, with the
    /// trailing blanks removed.
    pub fn plainString(self: *Term, a: Allocator) ![]const u8 {
        return self.t.plainString(a);
    }
};

/// A log function with no output. libghostty-vt logs the sequences
/// that it does not handle. The interpreter does not write to
/// stderr, so each root of a program sets `std_options.logFn` to this.
pub fn noLog(comptime _: std.log.Level, comptime _: @EnumLiteral(), comptime _: []const u8, _: anytype) void {}

// ---- The Tcl command ----

pub const modules_list = [_]mods.Module{.{
    .name = "ztcl::vt",
    .version = "1.0",
    .install = install,
}};

pub const modules: []const mods.Module = &modules_list;

/// The terminals of one interpreter. A handle `vtN` is the index N.
pub const State = struct {
    terms: std.ArrayList(?*Term) = .empty,
};

fn install(it: *Interp) interp.Error!void {
    try it.register("ztcl::vt", cmd);
}

/// The memory count of the root interpreter of `it`, which the heap of
/// each of its children uses.
fn counterOf(it: *Interp) *interp.Counting {
    var root = it;
    while (root.parent) |p| root = p;
    return &root.counter;
}

/// Counts the pages of the terminal toward the memory limit: the change
/// since the last count goes to the memory count of the interpreter, as
/// an allocation of the same bytes does. Pages above the limit give the
/// error of the memory limit, and the terminal keeps its pages until
/// `delete` or the end of the interpreter.
fn settle(it: *Interp, t: *Term) interp.Error!void {
    const now = t.pageBytes();
    const c = counterOf(it);
    if (now > t.charged) {
        if (!interp.Counting.chargeSpan(c, now - t.charged, true)) return error.OutOfMemory;
    } else if (now < t.charged) {
        _ = interp.Counting.chargeSpan(c, t.charged - now, false);
    }
    t.charged = now;
}

/// Takes the pages of the terminal out of the memory count, before its
/// end.
fn release(it: *Interp, t: *Term) void {
    if (t.charged > 0) _ = interp.Counting.chargeSpan(counterOf(it), t.charged, false);
    t.charged = 0;
}

/// Frees each terminal of `it`. `Interp.deinit` calls it.
pub fn closeAll(it: *Interp) void {
    const s: *State = @ptrCast(@alignCast(it.vt_state orelse return));
    const gpa = it.heap.backing;
    for (s.terms.items) |t| if (t) |p| {
        release(it, p);
        p.destroy();
    };
    s.terms.deinit(gpa);
    gpa.destroy(s);
    it.vt_state = null;
}

fn state(it: *Interp) !*State {
    if (it.vt_state) |p| return @ptrCast(@alignCast(p));
    const s = try it.heap.backing.create(State);
    s.* = .{};
    it.vt_state = s;
    return s;
}

const usage = "ztcl::vt new|feed|resize|size|cursor|modes|rows|cells|dirty|scrollback|title|bells|delete ?arg ...?";

fn lookup(it: *Interp, v: Value) interp.Error!*Term {
    const name = try it.str(v);
    const s = try state(it);
    if (std.mem.startsWith(u8, name, "vt")) {
        if (std.fmt.parseInt(usize, name[2..], 10)) |i| {
            if (i < s.terms.items.len) if (s.terms.items[i]) |t| return t;
        } else |_| {}
    }
    return it.failCode("ZTCL VT HANDLE", "can not find terminal \"{s}\"", .{name});
}

fn size16(it: *Interp, v: Value) interp.Error!u16 {
    const n = try it.int(v);
    if (n < 1 or n > 4096) return it.failCode("ZTCL VT SIZE", "the size {d} is outside 1 to 4096", .{n});
    return @intCast(n);
}

fn list(it: *Interp, items: []const Value) interp.Error!Value {
    return value.wrapList(it.alloc(), try it.alloc().dupe(Value, items));
}

/// The subcommands that take a handle, and the count of words of each
/// call. A count of 0 is 3 to 5 words, for `rows` and `cells`.
const handle_subs = [_]struct { name: []const u8, words: usize, use: []const u8 }{
    .{ .name = "feed", .words = 4, .use = "ztcl::vt feed handle bytes" },
    .{ .name = "resize", .words = 5, .use = "ztcl::vt resize handle cols rows" },
    .{ .name = "size", .words = 3, .use = "ztcl::vt size handle" },
    .{ .name = "cursor", .words = 3, .use = "ztcl::vt cursor handle" },
    .{ .name = "modes", .words = 3, .use = "ztcl::vt modes handle" },
    .{ .name = "rows", .words = 0, .use = "ztcl::vt rows|cells handle ?first? ?last?" },
    .{ .name = "cells", .words = 0, .use = "ztcl::vt rows|cells handle ?first? ?last?" },
    .{ .name = "dirty", .words = 3, .use = "ztcl::vt dirty handle" },
    .{ .name = "scrollback", .words = 3, .use = "ztcl::vt scrollback handle" },
    .{ .name = "title", .words = 3, .use = "ztcl::vt title handle" },
    .{ .name = "bells", .words = 3, .use = "ztcl::vt bells handle" },
    .{ .name = "delete", .words = 3, .use = "ztcl::vt delete handle" },
};

fn cmd(it: *Interp, argv: []const Value, _: ?*interp.Cmd) interp.Error!Value {
    if (argv.len < 2) return it.wrongArgs(usage);
    const sub = try it.str(argv[1]);
    const a = it.alloc();
    if (std.mem.eql(u8, sub, "new")) return cmdNew(it, argv);
    // The name of the subcommand and the count of words are checked
    // before the handle is looked up.
    for (handle_subs) |h| {
        if (!std.mem.eql(u8, sub, h.name)) continue;
        const bad = if (h.words == 0) argv.len > 5 else argv.len != h.words;
        if (argv.len < 3 or bad) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s}\"", .{h.use});
        break;
    } else {
        it.result = .{ .str = try std.fmt.allocPrint(a, "unknown subcommand \"{s}\": must be new, feed, resize, size, cursor, modes, rows, cells, dirty, scrollback, title, bells, or delete", .{sub}) };
        it.err.code = try value.newList(a, &.{ .{ .str = "TCL" }, .{ .str = "LOOKUP" }, .{ .str = "SUBCOMMAND" }, .{ .str = sub } });
        return error.TclError;
    }
    const t = try lookup(it, argv[2]);
    if (std.mem.eql(u8, sub, "feed")) {
        // In chunks, with a count of the pages after each one: the pages
        // of one long text went far above the memory limit before the
        // end of the write.
        var rest = try it.str(argv[3]);
        while (rest.len > 0) {
            const n = @min(rest.len, t.chunkLen());
            // The compute units of the chunk, before its work.
            try t.work.add(it, t.scan.cost(rest[0..n], t.t.cols, t.t.rows));
            t.write(rest[0..n]);
            rest = rest[n..];
            try settle(it, t);
        }
        const r = try a.dupe(u8, t.reply.items);
        t.reply.clearRetainingCapacity();
        if (t.reply_failed) {
            t.reply_failed = false;
            return error.OutOfMemory;
        }
        return .{ .str = r };
    }
    if (std.mem.eql(u8, sub, "resize")) {
        const cols = try size16(it, argv[3]);
        const rows = try size16(it, argv[4]);
        // A resize moves each cell of the old size to the new one.
        try t.work.add(it, (@as(usize, t.t.cols) *| t.t.rows +| @as(usize, cols) *| rows) *| 4);
        t.resize(cols, rows) catch return error.OutOfMemory;
        try settle(it, t);
        return Value.empty;
    }
    if (std.mem.eql(u8, sub, "size")) {
        return list(it, &.{ .{ .int = t.colCount() }, .{ .int = t.rowCount() } });
    }
    if (std.mem.eql(u8, sub, "cursor")) {
        const c = t.cursor();
        return list(it, &.{ .{ .int = c.x }, .{ .int = c.y } });
    }
    if (std.mem.eql(u8, sub, "modes")) {
        const m = t.modes();
        var out: [18]Value = undefined;
        var n: usize = 0;
        inline for (.{ "cursor_keys_app", "keypad_app", "cursor_visible", "bracketed_paste", "focus_events", "mouse_sgr", "alt_screen" }) |f| {
            out[n] = .{ .str = f };
            out[n + 1] = .{ .int = @intFromBool(@field(m, f)) };
            n += 2;
        }
        out[n] = .{ .str = "mouse" };
        out[n + 1] = .{ .str = @tagName(m.mouse) };
        out[n + 2] = .{ .str = "cursor_style" };
        out[n + 3] = .{ .int = t.cursorStyle() };
        return list(it, out[0 .. n + 4]);
    }
    if (std.mem.eql(u8, sub, "rows") or std.mem.eql(u8, sub, "cells")) return cmdRows(it, argv, t, sub[0] == 'c');
    if (std.mem.eql(u8, sub, "dirty")) {
        var ys: std.ArrayList(u16) = .empty;
        t.dirty(&ys, a) catch return error.OutOfMemory;
        const out = try a.alloc(Value, ys.items.len);
        for (ys.items, out) |y, *o| o.* = .{ .int = y };
        return value.wrapList(a, out);
    }
    if (std.mem.eql(u8, sub, "scrollback")) {
        return .{ .int = @intCast(t.scrollbackLen()) };
    }
    if (std.mem.eql(u8, sub, "title")) {
        return .{ .str = try a.dupe(u8, t.title()) };
    }
    if (std.mem.eql(u8, sub, "bells")) {
        return .{ .int = t.bells };
    }
    if (std.mem.eql(u8, sub, "delete")) {
        const s = try state(it);
        for (s.terms.items) |*p| if (p.* == t) {
            p.* = null;
        };
        release(it, t);
        t.destroy();
        return Value.empty;
    }
    unreachable;
}

fn cmdNew(it: *Interp, argv: []const Value) interp.Error!Value {
    var cols: u16 = 80;
    var rows: u16 = 24;
    var sb: usize = 1000;
    var i: usize = 2;
    while (i < argv.len) : (i += 2) {
        if (i + 1 >= argv.len) return it.wrongArgs("ztcl::vt new ?-size {{cols rows}}? ?-scrollback lines?");
        const opt = try it.str(argv[i]);
        if (std.mem.eql(u8, opt, "-size")) {
            const l = try it.list(argv[i + 1]);
            if (l.len != 2) return it.failCode("ZTCL VT SIZE", "the size must be a list of cols and rows", .{});
            cols = try size16(it, l[0]);
            rows = try size16(it, l[1]);
        } else if (std.mem.eql(u8, opt, "-scrollback")) {
            const n = try it.int(argv[i + 1]);
            if (n < 0 or n > 1_000_000) return it.failCode("ZTCL VT SCROLLBACK", "the scrollback {d} is outside 0 to 1000000", .{n});
            sb = @intCast(n);
        } else return it.failCode("TCL LOOKUP OPTION", "bad option \"{s}\": must be -size or -scrollback", .{opt});
    }
    const s = try state(it);
    const t = Term.create(it.heap.backing, cols, rows, sb) catch return error.OutOfMemory;
    errdefer {
        release(it, t);
        t.destroy();
    }
    try settle(it, t);
    try s.terms.append(it.heap.backing, t);
    return .{ .str = try std.fmt.allocPrint(it.alloc(), "vt{d}", .{s.terms.items.len - 1}) };
}

/// `rows handle ?first? ?last?` gives the text of each row, and `cells`
/// gives a list of cells for each row. A row index is in the active
/// area from 0, and a negative index is a line of the scrollback (-1 is
/// the last line).
fn cmdRows(it: *Interp, argv: []const Value, t: *Term, cells: bool) interp.Error!Value {
    if (argv.len > 5) return it.wrongArgs("ztcl::vt rows|cells handle ?first? ?last?");
    const a = it.alloc();
    const sb: i64 = @intCast(t.scrollbackLen());
    const h: i64 = t.rowCount();
    const first = std.math.clamp(if (argv.len > 3) try it.int(argv[3]) else 0, -sb, h - 1);
    const last = std.math.clamp(if (argv.len > 4) try it.int(argv[4]) else if (argv.len > 3) first else h - 1, -sb, h - 1);
    const buf = try a.alloc(Cell, t.colCount());
    var out: std.ArrayList(Value) = .empty;
    var y = first;
    while (y <= last) : (y += 1) {
        _ = t.row(@intCast(y + sb), buf);
        try out.append(a, if (cells) try cellList(it, buf) else .{ .str = try rowText(a, buf) });
    }
    return value.wrapList(a, out.items);
}

fn rowText(a: Allocator, cells: []const Cell) ![]const u8 {
    var end = cells.len;
    while (end > 0 and (cells[end - 1].cp == 0 or cells[end - 1].cp == ' ')) end -= 1;
    var out: std.ArrayList(u8) = .empty;
    for (cells[0..end]) |c| {
        if (c.width == 0) continue;
        var b: [32]u8 = undefined;
        try out.appendSlice(a, cellText(c, &b, ' '));
    }
    return out.items;
}

/// The UTF-8 text of a cell: its first code point and the other code
/// points of its cluster, or `empty` for no code point.
pub fn cellText(c: Cell, buf: *[32]u8, empty: u21) []const u8 {
    const first = if (c.cp == 0) empty else c.cp;
    if (first == 0) return buf[0..0];
    var n: usize = std.unicode.utf8Encode(first, buf[0..4]) catch 0;
    for (c.extra[0..c.extra_len]) |cp| n += std.unicode.utf8Encode(cp, buf[n..][0..4]) catch 0;
    return buf[0..n];
}

/// One cell is a list: the text, the width, the foreground, the
/// background, and the list of attributes. A color is empty for the
/// default, an index of the palette, or `#rrggbb`.
fn cellList(it: *Interp, cells: []const Cell) interp.Error!Value {
    const a = it.alloc();
    const out = try a.alloc(Value, cells.len);
    for (cells, out) |c, *o| {
        var b: [32]u8 = undefined;
        const txt = cellText(c, &b, 0);
        var at: [8]Value = undefined;
        var k: usize = 0;
        inline for (.{ "bold", "dim", "italic", "underline", "blink", "inverse", "hidden", "strike" }) |f| {
            if (@field(c.attrs, f)) {
                at[k] = .{ .str = f };
                k += 1;
            }
        }
        o.* = try list(it, &.{
            .{ .str = try a.dupe(u8, txt) },
            .{ .int = c.width },
            try colorValue(a, c.fg),
            try colorValue(a, c.bg),
            try list(it, at[0..k]),
        });
    }
    return value.wrapList(a, out);
}

fn colorValue(a: Allocator, c: Color) !Value {
    return switch (c) {
        .default => Value.empty,
        .index => |i| .{ .int = i },
        .rgb => |v| .{ .str = try std.fmt.allocPrint(a, "#{x:0>2}{x:0>2}{x:0>2}", .{ v[0], v[1], v[2] }) },
    };
}
