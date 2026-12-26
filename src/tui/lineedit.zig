//! `ztcl::lineedit`: one input of a person, edited with the line editor of
//! the shell, for a script (ztcl#1376). The capability is `tui`.
//!
//! The editor (`shell/editor.zig`), the frames (`shell/render.zig`), the
//! raw mode (`shell/term.zig`), and the keys (`keys/decoder.zig`) are the
//! ones of the shell. This file has the menu of the candidates, the
//! callbacks, and the output above the line.
//!
//! With no `-async` the command waits for the end of the input. With
//! `-async` the event loop reads the keys (`event.Tty`), and `puts` gives
//! its text to `above`: that takes the line away, writes the text, and
//! draws the line again below it. A text with no newline at its end stays
//! open: `col` is the column where the next text goes on.
//!
//! A process has one terminal, so one line at a time is open (`busy`). The
//! bytes after the end of an input wait in `Input.rest` for the next call,
//! so a person can type before the prompt is there.
//!
//! A script of a callback can end the line with `-async {}`, or delete the
//! interpreter. `Line.depth` counts the callbacks, and the line ends after
//! the last one.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const interp = @import("../interp/interp.zig");
const value = @import("../value.zig");
const cmds = @import("../cmds.zig");
const event = @import("../event.zig");
const sys = @import("../sys.zig");
const keys = @import("../keys/decoder.zig");
const text = @import("../shell/text.zig");
const hl = @import("../highlight/tcl.zig");
const render = @import("../shell/render.zig");
const Editor = @import("../shell/editor.zig").Editor;
const History = @import("../shell/history.zig").History;
const Interp = interp.Interp;
const Value = value.Value;
const Error = interp.Error;
const Allocator = std.mem.Allocator;

/// A page has no terminal of its own, and a kernel (UEFI, freestanding)
/// has no termios.
pub const supported = !builtin.cpu.arch.isWasm() and
    (builtin.os.tag == .windows or @hasDecl(std.posix.system, "termios"));

const term = if (supported) @import("../shell/term.zig") else @import("../shell/term_web.zig");
const is_win = builtin.os.tag == .windows;

const usage = "ztcl::lineedit ?-prompt TEXT? ?-history LIST? ?-complete COMMAND? ?-multiline BOOLEAN? ?-async COMMAND? ?-cancel COMMAND?";

/// The most bytes of one input.
const max_text = 1 << 20;
/// The most candidates of one menu.
const max_items = 10_000;
/// The rows of the menu, with no footer.
const max_rows = 8;
/// The milliseconds after which a lone Escape is a key.
const escape_ms = 30;

/// True while a line is open in the process.
var busy = std.atomic.Value(bool).init(false);

/// The state of one interpreter: the open line, and the bytes that came
/// after the end of the last one.
pub const Input = struct {
    line: ?*Line = null,
    rest: std.ArrayList(u8) = .empty,

    pub fn deinit(in: *Input, it: *Interp) void {
        if (in.line) |l| {
            l.depth = 0;
            l.end();
        }
        in.rest.deinit(it.heap.backing);
    }
};

const Outcome = enum { open, accept, eof, interrupt };

const Line = struct {
    a: Allocator,
    it: *Interp,
    in: *Input,
    term: term.Term,
    ed: Editor,
    hist: History,
    screen: render.Screen,
    decoder: keys.Decoder,
    prompt: []u8 = &.{},
    multiline: bool = false,
    complete: ?[]u8 = null,
    on_accept: ?[]u8 = null,
    on_cancel: ?[]u8 = null,
    /// The open menu: its items, the selected one, the first one on the
    /// screen, the byte where its text starts, and the text and the cursor
    /// from before the menu.
    items: std.ArrayList([]u8) = .empty,
    sel: ?usize = null,
    top: usize = 0,
    start: usize = 0,
    end_at: usize = 0,
    typed: []u8 = &.{},
    typed_cur: usize = 0,
    /// The column after the last output above the line with no newline.
    col: usize = 0,
    /// The callbacks that run now.
    depth: u32 = 0,
    /// True when a callback ended the line.
    ended: bool = false,
    /// The time of the last key, for a lone Escape.
    last_us: i64 = 0,

    fn create(it: *Interp, in: *Input) Allocator.Error!*Line {
        const a = it.heap.backing;
        const l = try a.create(Line);
        l.* = .{
            .a = a,
            .it = it,
            .in = in,
            .term = term.Term.init(),
            .ed = Editor.init(a),
            .hist = History.init(a),
            .screen = render.Screen.init(a),
            .decoder = keys.Decoder.init(a),
        };
        if (comptime supported) l.term.keep_input = true;
        l.ed.code = false;
        l.ed.history = &l.hist;
        return l;
    }

    fn free(l: *Line) void {
        const a = l.a;
        l.clearMenu();
        l.items.deinit(a);
        l.ed.deinit();
        l.hist.deinit();
        l.screen.deinit();
        l.decoder.deinit();
        a.free(l.prompt);
        for ([_]?[]u8{ l.complete, l.on_accept, l.on_cancel }) |x| if (x) |s| a.free(s);
        a.destroy(l);
    }

    /// Gives the terminal back and frees the line. In a callback it only
    /// marks the line, and the caller of the callback ends it.
    fn end(l: *Line) void {
        if (l.depth > 0) {
            l.ended = true;
            return;
        }
        l.term.write("\x1b[?2004l\x1b[8h");
        l.term.restore();
        l.it.above = null;
        if (l.on_accept != null) event.setTty(l.it, null) catch {};
        if (l.in.line == l) l.in.line = null;
        busy.store(false, .release);
        l.free();
    }

    // ---- Drawing ----

    /// The rows that the line can take.
    fn room(l: *Line) usize {
        return @max(l.term.size().rows, 2) - 1;
    }

    fn draw(l: *Line) Allocator.Error!void {
        const a = l.a;
        const size = l.term.size();
        var prompt: []const u8 = l.prompt;
        var buf: []const u8 = l.ed.buf.items;
        var cur = l.ed.cur;
        var search: ?[]u8 = null;
        defer if (search) |s| a.free(s);
        if (l.ed.searchLine()) |sl| {
            search = try std.fmt.allocPrint(a, "(search) {s}: ", .{sl.query});
            prompt = search.?;
            buf = sl.match orelse "";
            cur = buf.len;
        }
        const styles = try a.alloc(hl.Style, buf.len);
        defer a.free(styles);
        @memset(styles, .plain);
        var arena = std.heap.ArenaAllocator.init(a);
        defer arena.deinit();
        var f = try render.build(a, .{
            .prompt = prompt,
            .cont = "  \u{2502} ",
            .buf = buf,
            .cur = cur,
            .styles = styles,
            .panel = if (l.items.items.len > 0) try l.panel(arena.allocator(), size.cols) else null,
            .width = size.cols,
        });
        // A text with more rows than the terminal shows the part from the
        // cursor on.
        const rows = l.room();
        if (f.rows.items.len > rows) {
            const first = @min(f.cur_row, f.rows.items.len - rows);
            for (f.rows.items, 0..) |*r, k| {
                if (k < first or k >= first + rows) r.deinit(a);
            }
            f.rows.replaceRangeAssumeCapacity(first + rows, f.rows.items.len - first - rows, &.{});
            f.rows.replaceRangeAssumeCapacity(0, first, &.{});
            f.cur_row -= first;
        }
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(a);
        try l.screen.update(f, &out);
        l.term.write(out.items);
    }

    /// The bytes that take the line off the terminal. The cursor is then at
    /// the first cell of its first row.
    fn erase(l: *Line, out: *std.ArrayList(u8)) Allocator.Error!void {
        if (l.screen.at_row > 0) try out.print(l.a, "\x1b[{d}A", .{l.screen.at_row});
        try out.appendSlice(l.a, "\r\x1b[J");
        l.screen.forget();
    }

    /// The last look of the line: the whole text with no menu, and the
    /// cursor on the row below it.
    fn finish(l: *Line) Allocator.Error!void {
        const a = l.a;
        l.clearMenu();
        l.ed.searching = false;
        l.ed.cur = l.ed.buf.items.len;
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(a);
        try l.erase(&out);
        const styles = try a.alloc(hl.Style, l.ed.buf.items.len);
        defer a.free(styles);
        @memset(styles, .plain);
        try l.screen.update(try render.build(a, .{
            .prompt = l.prompt,
            .cont = "  \u{2502} ",
            .buf = l.ed.buf.items,
            .cur = l.ed.cur,
            .styles = styles,
            .width = l.term.size().cols,
        }), &out);
        try l.screen.finish(&out);
        l.term.write(out.items);
    }

    /// Writes the output of a script above the line.
    fn above(ctx: *anyopaque, bytes: []const u8, err: bool) bool {
        const l: *Line = @ptrCast(@alignCast(ctx));
        if (l.ended) return false;
        // An error log in a file gets its text as usual.
        if (err and l.term.out == null and !(comptime is_win)) _ = term.getAttr(2) catch return false;
        l.put(bytes) catch return false;
        return true;
    }

    fn put(l: *Line, bytes: []const u8) Allocator.Error!void {
        if (bytes.len == 0) return;
        const a = l.a;
        const cols = l.term.size().cols;
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(a);
        try l.erase(&out);
        if (l.col >= cols) l.col = 0;
        if (l.col > 0) try out.print(a, "\x1b[1A\x1b[{d}C", .{l.col});
        var i: usize = 0;
        while (i < bytes.len) {
            if (bytes[i] == 0x1B) {
                const j = text.skipEscape(bytes, i);
                try out.appendSlice(a, bytes[i..j]);
                i = j;
                continue;
            }
            const j = text.nextCluster(bytes, i);
            switch (bytes[i]) {
                '\n' => {
                    try out.appendSlice(a, "\r\n");
                    l.col = 0;
                },
                '\r' => {
                    // A CR LF is one cluster.
                    try out.appendSlice(a, bytes[i..j]);
                    l.col = 0;
                },
                '\t' => {
                    try out.append(a, '\t');
                    l.col = @min((l.col / 8 + 1) * 8, cols - 1);
                },
                else => |c| {
                    try out.appendSlice(a, bytes[i..j]);
                    if (c >= 0x20 and c != 0x7F) {
                        const w = text.clusterWidth(bytes, i);
                        l.col = if (l.col + w > cols) @min(w, cols) else l.col + w;
                    }
                },
            }
            i = j;
        }
        if (l.col > 0) try out.appendSlice(a, "\r\n");
        l.term.write(out.items);
        try l.draw();
    }

    // ---- The menu ----

    fn clearMenu(l: *Line) void {
        for (l.items.items) |s| l.a.free(s);
        l.items.clearRetainingCapacity();
        l.a.free(l.typed);
        l.typed = &.{};
        l.sel = null;
        l.top = 0;
    }

    fn menuRows(l: *Line) usize {
        return @min(max_rows, @max(l.room() -| 2, 1), l.items.items.len);
    }

    /// The panel of the menu under the text that it replaces.
    fn panel(l: *Line, a: Allocator, width: usize) Allocator.Error!render.Panel {
        const rows = l.menuRows();
        if (l.top + rows > l.items.items.len) l.top = l.items.items.len - rows;
        const shown = l.items.items[l.top..][0..rows];
        const at = (l.sel orelse l.top) + 1;
        const footer = try std.fmt.allocPrint(a, " {d} of {d} · Tab next  Shift-Tab back  Enter take  Esc close ", .{ at, l.items.items.len });
        var w: usize = @min(text.width(footer), width -| 2);
        for (shown) |s| w = @max(w, @min(text.width(s) + 2, width -| 2));
        const lines = try a.alloc(render.Line, rows + 1);
        for (shown, lines[0..rows], 0..) |s, *line, k| {
            const spans = try a.alloc(render.Span, 2);
            spans[0] = .{ .text = " " };
            spans[1] = .{ .text = s, .style = if (l.sel == l.top + k) .command else .plain };
            line.* = .{ .spans = spans, .bg = if (l.sel == l.top + k) .sel else .panel };
        }
        const foot = try a.alloc(render.Span, 1);
        foot[0] = .{ .text = footer, .style = .hint };
        lines[rows] = .{ .spans = foot, .bg = .panel };
        return .{ .anchor = @min(l.start, l.ed.cur), .width = w, .lines = lines };
    }

    /// Selects the next item (1) or the one before (-1), and puts it in the
    /// place of the text.
    fn step(l: *Line, by: i2) Allocator.Error!void {
        const n = l.items.items.len;
        const k: usize = if (l.sel) |s| (if (by > 0) (s + 1) % n else (s + n - 1) % n) else if (by > 0) 0 else n - 1;
        l.sel = k;
        const rows = l.menuRows();
        if (k < l.top) l.top = k;
        if (k >= l.top + rows) l.top = k + 1 - rows;
        l.ed.cur = l.end_at;
        try l.ed.replaceWord(l.start, l.items.items[k]);
        l.end_at = l.ed.cur;
    }

    /// Puts back the text from before the menu.
    fn cancelMenu(l: *Line) Allocator.Error!void {
        if (l.sel != null) {
            try l.ed.setText(l.typed);
            l.ed.cur = l.typed_cur;
        }
        l.clearMenu();
    }

    /// Tab: asks the script for the candidates at the cursor.
    fn ask(l: *Line) Error!void {
        const it = l.it;
        const cmd = l.complete orelse return;
        const a = it.alloc();
        const buf = l.ed.buf.items;
        const line = try a.dupe(u8, buf);
        const old = try it.list(.{ .str = try a.dupe(u8, cmd) });
        const words = try a.alloc(Value, old.len + 2);
        @memcpy(words[0..old.len], old);
        words[old.len] = .{ .str = line };
        words[old.len + 1] = .{ .int = @intCast(charsTo(line, l.ed.cur)) };
        const res = blk: {
            // In the event loop the command runs at the global level.
            const frame = it.frame;
            const ns = it.ns;
            if (l.on_accept != null) {
                it.frame = &it.global;
                it.setNs("");
            }
            l.depth += 1;
            defer {
                l.depth -= 1;
                it.frame = frame;
                it.setNs(ns);
            }
            break :blk try it.callWords(words);
        };
        if (l.ended) return;
        const parts = try it.list(res);
        if (parts.len == 0) return;
        const bad = "the result of -complete must be a list of a start, an end, and a list of candidates";
        if (parts.len != 3) return it.failCode("ZTCL LINEEDIT COMPLETE", bad, .{});
        const first = try it.int(parts[0]);
        const last = try it.int(parts[1]);
        if (first < 0 or last < first) return it.failCode("ZTCL LINEEDIT COMPLETE", bad, .{});
        const cands = try it.list(parts[2]);
        if (cands.len == 0) return;
        if (cands.len > max_items) return it.failCode("ZTCL LINEEDIT LIMIT", "too many candidates: the most is {d}", .{max_items});
        l.start = byteAt(line, @intCast(first));
        l.end_at = byteAt(line, @intCast(last));
        if (cands.len == 1) {
            const one = try it.str(cands[0]);
            if (one.len + buf.len > max_text) return tooLong(it);
            l.ed.cur = l.end_at;
            try l.ed.replaceWord(l.start, one);
            return;
        }
        l.clearMenu();
        for (cands) |c| {
            const s = try it.str(c);
            if (s.len + buf.len > max_text) return tooLong(it);
            const copy = try l.a.dupe(u8, s);
            errdefer l.a.free(copy);
            try l.items.append(l.a, copy);
        }
        l.typed = try l.a.dupe(u8, line);
        l.typed_cur = l.ed.cur;
    }

    // ---- Keys ----

    /// Handles one key.
    fn key(l: *Line, k: keys.Key) Error!Outcome {
        const special: ?keys.Special = if (k.code == .special) k.code.special else null;
        if (l.items.items.len > 0) {
            if (special) |s| switch (s) {
                .tab => {
                    try l.step(1);
                    return .open;
                },
                .shift_tab => {
                    try l.step(-1);
                    return .open;
                },
                .enter => {
                    if (l.sel == null) try l.step(1);
                    l.clearMenu();
                    return .open;
                },
                .escape => {
                    try l.cancelMenu();
                    return .open;
                },
                else => {},
            };
            l.clearMenu();
        }
        if (special == .enter and (k.shift or k.alt) and !l.ed.searching) {
            if (!l.multiline) return .accept;
            try l.ed.newline();
            return .open;
        }
        const before = l.ed.buf.items.len;
        const act = try l.ed.handle(k);
        if (l.ed.buf.items.len > max_text and l.ed.buf.items.len > before) {
            // The text of a paste that is too long does not go in.
            _ = try l.ed.handle(keys.Key.ctl('_'));
            l.term.write("\x07");
        }
        if (!l.multiline) {
            for (l.ed.buf.items) |*c| if (c.* == '\n') {
                c.* = ' ';
            };
        }
        return switch (act) {
            .accept => .accept,
            .eof => .eof,
            .interrupt => .interrupt,
            .complete => {
                try l.ask();
                return .open;
            },
            .clear_screen => {
                l.term.write("\x1b[H\x1b[2J");
                l.screen.forget();
                l.col = 0;
                return .open;
            },
            else => .open,
        };
    }

    /// Handles `bytes`. At the end of the input the bytes after it go to
    /// `Input.rest`. Draws the line when it stays open.
    fn feed(l: *Line, bytes: []const u8, flush: bool) Error!Outcome {
        const size_changed = term.resized.swap(false, .acq_rel);
        if (size_changed) {
            // The terminal moved the old rows, so the line is drawn again
            // below the cursor.
            l.term.write("\r\x1b[J");
            l.screen.forget();
            l.col = 0;
        }
        var i: usize = 0;
        // One byte at a time, so the bytes after the end stay in order.
        while (i <= bytes.len) : (i += 1) {
            if (i < bytes.len) try l.decoder.feed(bytes[i .. i + 1]) else if (!flush) break;
            while (l.decoder.next(flush and i == bytes.len)) |k| {
                const got = l.key(k) catch |e| {
                    if (!l.ended) l.stash(bytes[@min(i + 1, bytes.len)..]) catch {};
                    return e;
                };
                if (got != .open or l.ended) {
                    try l.stash(bytes[@min(i + 1, bytes.len)..]);
                    if (!l.ended) try l.finish();
                    return got;
                }
            }
        }
        if (bytes.len > 0 or flush or size_changed) try l.draw();
        return .open;
    }

    fn stash(l: *Line, bytes: []const u8) Allocator.Error!void {
        try l.in.rest.insertSlice(l.a, 0, bytes);
    }

    /// Reads the keys that are there, or the ones of the last line. Null at
    /// the end of the input.
    fn read(l: *Line, buf: []u8, timeout_ms: i32) ?usize {
        const rest = &l.in.rest;
        if (rest.items.len > 0) {
            const n = @min(rest.items.len, buf.len);
            @memcpy(buf[0..n], rest.items[0..n]);
            rest.replaceRangeAssumeCapacity(0, n, &.{});
            return n;
        }
        return l.term.read(buf, timeout_ms);
    }

    fn open(l: *Line) Error!void {
        l.it.above = .{ .ctx = l, .write = above };
        l.term.write("\x1b[?2004h\x1b[8l");
        term.resized.store(false, .release);
        // The line begins on a row of its own, also after a `puts
        // -nonewline`. As many spaces as the row has columns stay on an
        // empty row, and go to the next one from any other column.
        const spaces: [64]u8 = @splat(' ');
        var left = l.term.size().cols;
        while (left > 0) {
            const n = @min(left, spaces.len);
            l.term.write(spaces[0..n]);
            left -= n;
        }
        l.term.write("\r");
        try l.draw();
    }

    // ---- The event loop ----

    /// While a callback runs, no pass reads a key. A key that waits would
    /// then end each wait of the loop at once.
    fn waitFd(ctx: *anyopaque) ?i32 {
        if (comptime is_win) return null;
        const l: *Line = @ptrCast(@alignCast(ctx));
        return if (l.depth > 0) null else l.term.in_fd;
    }

    fn waitUs(ctx: *anyopaque) i64 {
        const l: *Line = @ptrCast(@alignCast(ctx));
        if (l.depth > 0) return 250_000;
        if (l.in.rest.items.len > 0) return 0;
        if (l.decoder.pending()) return escape_ms * 1000;
        // A resize of the window wakes no wait of the loop.
        return if (is_win) 15_000 else 250_000;
    }

    fn pass(it: *Interp, ctx: *anyopaque) Error!bool {
        const l: *Line = @ptrCast(@alignCast(ctx));
        // A callback of the line runs the event loop.
        if (l.depth > 0) return false;
        var buf: [4096]u8 = undefined;
        const now = try event.monotonicMicros(it);
        const got = l.read(&buf, 0);
        const n = got orelse 0;
        if (n > 0) l.last_us = now;
        const flush = n == 0 and l.decoder.pending() and now - l.last_us >= escape_ms * 1000;
        if (got != null and n == 0 and !flush and !term.resized.load(.acquire)) return false;
        const res = if (got == null) Outcome.eof else l.feed(buf[0..n], flush) catch |e| {
            if (e != error.TclError) return e;
            // An error of -complete is an error in the background, and
            // the line stays.
            const c = try cmds.runCaught(it, e);
            if (l.ended) l.end() else try l.draw();
            try event.background(it, c);
            return true;
        };
        if (l.ended) {
            l.end();
            return true;
        }
        if (res == .open) return n > 0;
        if (got == null) try l.finish();
        const a = it.alloc();
        const word: Value = .{ .str = switch (res) {
            .accept => try a.dupe(u8, l.ed.buf.items),
            .eof => "eof",
            else => "interrupt",
        } };
        const prefix = if (res == .accept) l.on_accept else l.on_cancel;
        const script = if (prefix) |p|
            try std.fmt.allocPrint(a, "{s} {s}", .{ p, try it.str(try value.newList(a, &.{word})) })
        else
            try std.fmt.allocPrint(a, "error {{{s}}} {{}} {{{s}}}", .{ message(res), code(res) });
        // The script can open the next line.
        l.end();
        const c = (try event.runGlobal(it, it, script)) orelse return true;
        if (c.code != 0) try event.background(it, c);
        return true;
    }
};

fn message(o: Outcome) []const u8 {
    return if (o == .eof) "end of the input" else "the input was interrupted";
}

fn code(o: Outcome) []const u8 {
    return if (o == .eof) "ZTCL LINEEDIT EOF" else "ZTCL LINEEDIT INTERRUPT";
}

fn tooLong(it: *Interp) Error {
    return it.failCode("ZTCL LINEEDIT LIMIT", "the text is longer than {d} bytes", .{max_text});
}

/// The characters of `s` before byte `at`.
fn charsTo(s: []const u8, at: usize) usize {
    var n: usize = 0;
    for (s[0..at]) |c| n += @intFromBool(c & 0xC0 != 0x80);
    return n;
}

/// The byte of character `n` of `s`, or the end.
fn byteAt(s: []const u8, n: usize) usize {
    var k: usize = 0;
    for (s, 0..) |c, i| {
        if (c & 0xC0 == 0x80) continue;
        if (k == n) return i;
        k += 1;
    }
    return s.len;
}

/// `ztcl::lineedit`.
pub fn run(it: *Interp, argv: []const Value, in: *Input) Error!Value {
    if (argv.len % 2 == 0) return it.wrongArgs(usage);
    const l = try Line.create(it, in);
    var opened = false;
    errdefer if (!opened) l.free();
    var stop = false;
    var i: usize = 1;
    while (i < argv.len) : (i += 2) {
        const o = try it.str(argv[i]);
        const v = argv[i + 1];
        const eq = std.mem.eql;
        if (eq(u8, o, "-prompt")) {
            try own(l, &l.prompt, try it.str(v));
        } else if (eq(u8, o, "-history")) {
            for (l.hist.items.items) |s| l.a.free(s);
            l.hist.items.clearRetainingCapacity();
            for (try it.list(v)) |h| {
                const s = try it.str(h);
                if (s.len == 0) continue;
                const copy = try l.a.dupe(u8, s);
                errdefer l.a.free(copy);
                try l.hist.items.append(l.a, copy);
            }
        } else if (eq(u8, o, "-multiline")) {
            l.multiline = try @import("../expr.zig").truthy(it, v);
        } else if (eq(u8, o, "-complete")) {
            try ownOpt(l, &l.complete, try prefixOf(it, v));
        } else if (eq(u8, o, "-async")) {
            const s = try prefixOf(it, v);
            stop = s.len == 0;
            try ownOpt(l, &l.on_accept, s);
        } else if (eq(u8, o, "-cancel")) {
            try ownOpt(l, &l.on_cancel, try prefixOf(it, v));
        } else return it.failCode("ZTCL LINEEDIT OPTION", "bad option \"{s}\": must be -async, -cancel, -complete, -history, -multiline, or -prompt", .{o});
    }
    if (stop) {
        // `-async {}` ends the open line.
        if (in.line) |x| {
            if (!x.ended) try x.finish();
            x.end();
        }
        opened = true;
        l.free();
        return Value.empty;
    }
    if (l.on_accept != null and it.hosts.event == null) return it.failCode("ZTCL LINEEDIT EVENT", "-async needs the event loop: the capability event is off", .{});
    if (busy.swap(true, .acq_rel)) return it.failCode("ZTCL LINEEDIT BUSY", "another ztcl::lineedit has the terminal", .{});
    errdefer if (!opened) busy.store(false, .release);
    if (comptime sys.channels) {
        // The text of `puts` before the call comes first.
        if (it.chans.table.contains("stdout")) try @import("../chanslot.zig").slotFlush(it, "stdout");
    }
    if (!onTerminal(l)) {
        if (l.on_accept != null) return it.failCode("ZTCL LINEEDIT NOTTY", "-async needs a terminal on the standard input and output", .{});
        const line = try plainLine(it);
        opened = true;
        busy.store(false, .release);
        l.free();
        return .{ .str = line orelse return it.failCode(code(.eof), "{s}", .{message(.eof)}) };
    }
    term.watchResize();
    in.line = l;
    opened = true;
    errdefer if (in.line == l) l.end();
    if (l.on_accept != null) {
        try event.setTty(it, .{ .it = it, .ctx = l, .fd = Line.waitFd, .wait = Line.waitUs, .run = Line.pass });
        try l.open();
        return Value.empty;
    }
    try l.open();
    var buf: [4096]u8 = undefined;
    while (true) {
        const res: Outcome = if (l.read(&buf, if (l.decoder.pending()) escape_ms else -1)) |n| try l.feed(buf[0..n], n == 0) else .eof;
        if (l.ended) {
            l.end();
            return it.failCode(code(.interrupt), "{s}", .{message(.interrupt)});
        }
        if (res == .open) continue;
        if (l.screen.last.rows.items.len > 0) try l.finish();
        const got = try it.alloc().dupe(u8, l.ed.buf.items);
        l.end();
        if (res == .accept) return .{ .str = got };
        return it.failCode(try it.alloc().dupe(u8, code(res)), "{s}", .{message(res)});
    }
}

/// The text of a command prefix, which must be a list.
fn prefixOf(it: *Interp, v: Value) Error![]const u8 {
    const words = try it.list(v);
    return if (words.len == 0) "" else it.str(v);
}

fn own(l: *Line, to: *[]u8, s: []const u8) Allocator.Error!void {
    const copy = try l.a.dupe(u8, s);
    l.a.free(to.*);
    to.* = copy;
}

fn ownOpt(l: *Line, to: *?[]u8, s: []const u8) Allocator.Error!void {
    if (to.*) |old| l.a.free(old);
    to.* = null;
    if (s.len > 0) to.* = try l.a.dupe(u8, s);
}

/// Puts the terminal in raw mode. False when the standard input or output
/// is no terminal.
fn onTerminal(l: *Line) bool {
    if (!is_win) _ = term.getAttr(l.term.out_fd) catch return false;
    return l.term.enableRaw();
}

/// One line of an input that is no terminal, or null at its end.
fn plainLine(it: *Interp) Error!?[]const u8 {
    if (comptime sys.channels) {
        // The channel can hold bytes that `gets` read after its line.
        if (it.chans.table.contains("stdin")) {
            const g = try it.list(try @import("../chanslot.zig").slotGets(it, "stdin"));
            return if (try it.int(g[0]) < 0) null else try it.str(g[1]);
        }
    }
    var t = term.Term.init();
    var out: std.ArrayList(u8) = .empty;
    const a = it.alloc();
    // One byte at a time: the bytes after the line are for the next reader.
    while (true) {
        var b: [1]u8 = undefined;
        const n = t.read(&b, -1) orelse {
            if (out.items.len == 0) return null;
            break;
        };
        if (n == 0) continue;
        if (b[0] == '\n') break;
        if (out.items.len >= max_text) return tooLong(it);
        try out.append(a, b[0]);
    }
    if (out.items.len > 0 and out.items[out.items.len - 1] == '\r') _ = out.pop();
    if (!std.unicode.utf8ValidateSlice(out.items)) return it.failCode("ZTCL LINEEDIT ENCODING", "the line is not valid UTF-8", .{});
    return out.items;
}

// ---- Tests ----

const testing = std.testing;

fn sink(ctx: *anyopaque, bytes: []const u8) void {
    const out: *std.ArrayList(u8) = @ptrCast(@alignCast(ctx));
    out.appendSlice(testing.allocator, bytes) catch {};
}

fn eventClock(_: ?*anyopaque) i64 {
    return 0;
}

fn eventSleep(_: ?*anyopaque, _: i64) void {}

/// The words of the menu of the tests.
const comp_proc =
    \\proc comp {text at} {
    \\    switch [expr {$at % 5}] {
    \\        0 { return {} }
    \\        1 { error no }
    \\        2 { list 0 $at {one} }
    \\        3 { list [expr {$at - 1}] $at [list a é 漢字 [string repeat w 50] "x\ny" {} 1 2 3 4 5] }
    \\        4 { list $at 900 {x y} }
    \\    }
    \\}
;

test "lineedit: random keys, output, and sizes" {
    if (comptime !supported) return error.SkipZigTest;
    const it = try testing.allocator.create(Interp);
    defer testing.allocator.destroy(it);
    try it.init(testing.allocator);
    defer it.deinit();
    it.hosts.event = .{ .now = eventClock, .sleep = eventSleep };
    _ = try it.eval(comp_proc);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(testing.allocator);
    const parts = [_][]const u8{
        "a",
        "é",
        "漢",
        "\u{0301}",
        "\u{05d0}\u{05d1}",
        "\t",
        "\t",
        "\x1b[Z",
        "\x1b[A",
        "\x1b[B",
        "\x1b[D",
        "\x1b[H",
        "\x12",
        "\x7f",
        "\x1b\r",
        "\x1b[13;2u",
        "\x17",
        "\x19",
        "\x1f",
        "\x1b",
        "\x15",
        "\x0c",
        " {",
        "}",
        "\xff",
        "\xc3",
        "\x02",
        "\x0b",
        "\r",
        "\x03",
        "\x1bOP",
        "\x1b[200~p\rq\x1b[201~",
        "\x18\x05",
        "\x1b[1;",
        "\x1b[201",
        "\x04",
    };
    const texts = [_][]const u8{ "x", "line\n", "\x1b[31mred\x1b[0m", "\t", "a\r\nb", "漢字漢字漢字漢字", "\r", "\n\n", "\x07", "\xff" };
    var prng = std.Random.DefaultPrng.init(1376);
    const r = prng.random();
    for (0..300) |round| {
        var in: Input = .{};
        defer in.deinit(it);
        const l = try Line.create(it, &in);
        in.line = l;
        l.term.out = .{ .ctx = &out, .write = sink };
        l.term.cols = r.intRangeAtMost(usize, 1, 40);
        l.term.rows = r.intRangeAtMost(usize, 1, 12);
        l.multiline = round % 2 == 0;
        l.prompt = try l.a.dupe(u8, if (round % 3 == 0) "" else "漢 \x1b[1m> ");
        l.complete = try l.a.dupe(u8, "comp");
        try l.hist.items.append(l.a, try l.a.dupe(u8, "old\none"));
        try l.open();
        for (0..60) |_| {
            out.clearRetainingCapacity();
            if (r.uintLessThan(u8, 6) == 0) {
                try testing.expect(Line.above(l, texts[r.uintLessThan(usize, texts.len)], false));
                try testing.expect(l.col <= l.term.cols);
            }
            if (r.uintLessThan(u8, 20) == 0) {
                l.term.cols = r.intRangeAtMost(usize, 1, 40);
                l.term.rows = r.intRangeAtMost(usize, 1, 12);
                term.resized.store(true, .release);
            }
            var bytes: [64]u8 = undefined;
            const p = parts[r.uintLessThan(usize, parts.len)];
            const q = parts[r.uintLessThan(usize, parts.len)];
            const both = try std.fmt.bufPrint(&bytes, "{s}{s}", .{ p, q });
            const got = l.feed(both, r.boolean()) catch |e| {
                try testing.expectEqual(error.TclError, e);
                in.rest.clearRetainingCapacity();
                continue;
            };
            if (!l.multiline) try testing.expect(std.mem.indexOfScalar(u8, l.ed.buf.items, '\n') == null);
            if (got != .open) break;
            // The cursor stays in the frame, and the frame in the terminal.
            try testing.expect(l.screen.last.cur_row < l.screen.last.rows.items.len);
            try testing.expect(l.screen.last.rows.items.len <= @max(l.term.rows, 2) - 1);
        }
    }
}
