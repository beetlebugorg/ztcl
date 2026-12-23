//! The interactive shell of the `ztcl` program: the loop that reads a command
//! with the line editor, runs it, and prints its result.
//!
//! The shell starts when the `ztcl` program gets no file and standard input and
//! output are a terminal. With TERM=dumb or no terminal, the `ztcl` program keeps
//! its plain line input. At the start the shell reads `~/.ztclrc` in the
//! interpreter (with the command `shell` below) and the history file
//! `~/.ztcl_history`. After each command it adds the command to the
//! history and writes the file again, merged with the commands that other
//! sessions added (`History.merged`).
//!
//! The interpreter answers the questions of the editor. `info complete`
//! (the parser of Tcl) decides if Enter runs the command or adds a line.
//! The command table decides the color of a command name. Tab completes
//! from `info commands`, `info vars`, `namespace children`, the
//! subcommands that an ensemble lists in its error message, the methods of
//! a TclOO object, and `glob` when the interpreter has `file`. A probe of
//! the interpreter keeps `errorInfo`, `errorCode`, the result, and the
//! compute limit as they were, so the questions of the shell do not change
//! the state of the script.
//!
//! The hint after the cursor is the newest history entry that starts
//! with the buffer. Right arrow, Ctrl-F, or End at the end of the buffer
//! accepts it. The row under the command shows the parameters of the proc
//! of the command at the cursor. For a built-in command, the row and Tab
//! use the command table of `reftable.zig`: Tab completes its options
//! and its subcommands, and the row shows the last option before the
//! cursor, the subcommand, or the synopsis.
//!
//! A result prints in color. A long list prints one item on each row, and
//! a dict with keys in a column. An error prints its message in red, and
//! Alt-T prints the whole `errorInfo` of the last error.
//!
//! `shell` sets the shell from a script or the rc file:
//!
//!     shell mode vi|emacs
//!     shell color STYLE SGR        (command, string, variable, ...)
//!     shell prompt PROC            (the result of PROC is the prompt)
//!     shell history size N
//!     shell bind KEY ACTION        (KEY: ctrl-x or alt-x)
//!
//! The environment variable NO_COLOR turns the colors off.
//!
//! The `ztcl` program calls `loop`, which reads the terminal and gives each read
//! to `feed`. The WebAssembly build has no terminal: the embedder calls
//! `begin`, gives each key to `feed`, and gets the output from the
//! terminal of `term_web.zig`. An embedder with a terminal of its own,
//! such as `ztk::terminal -shell`, sets `term.out` in the same way on
//! each platform. With `term.out`, the editor key sets `editor_request`,
//! and the embedder edits the text and calls `setLine`.
//! `Options.compute_limit` sets the compute units of each command.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
/// The WebAssembly build of `src/wasm.zig`, with no host.
const web = builtin.os.tag == .freestanding;
const tcl = @import("../ztcl.zig");
const keys = @import("keys.zig");
const text = @import("text.zig");
const hl = @import("highlight.zig");
const reftable = @import("reftable.zig");
const usage = @import("usage.zig");
pub const render = @import("render.zig");
const termmod = if (web) @import("term_web.zig") else @import("term.zig");
const editor = @import("editor.zig");
const History = @import("history.zig").History;

const Io = std.Io;
const Allocator = std.mem.Allocator;
const Editor = editor.Editor;
const Key = keys.Key;

pub const Options = struct {
    io: Io,
    /// The home folder, for the rc file and the history file.
    home: ?[]const u8 = null,
    no_color: bool = false,
    /// The color depth of the terminal, and true on a light background
    /// (the `ztcl` program reads COLORTERM, TERM, and COLORFGBG).
    depth: render.Depth = .c16,
    light: bool = false,
    editor_cmd: ?[]const u8 = null,
    /// The compute units of each command, or null for the limit of the
    /// interpreter.
    compute_limit: ?u64 = null,
    /// The compute units of each question of the shell: a completion or
    /// the color of a command name.
    probe_limit: u64 = std.math.maxInt(u64),
    /// True to send the output of `puts` during a command to the
    /// terminal, with each "\n" as "\r\n". An embedder with a terminal
    /// of its own sets it.
    puts_to_term: bool = false,
    /// A Tcl command of the embedder that gives the candidates of a word
    /// after the first (a completion provider, ztk#783). Tab calls it
    /// with two arguments: the list of the words of the command before
    /// the word at the cursor, and that word. Its result is a list of
    /// items `{name kind ?description?}`, where kind is a name of `Kind`.
    /// A result with items replaces the candidates of the shell, and an
    /// empty result or an error leaves them.
    provider: ?[]const u8 = null,
};

/// The actions that `shell bind` names.
const actions = [_]struct { name: []const u8, act: editor.Action }{
    .{ .name = "accept", .act = .accept },
    .{ .name = "complete", .act = .complete },
    .{ .name = "clear-screen", .act = .clear_screen },
    .{ .name = "edit", .act = .open_editor },
    .{ .name = "trace", .act = .show_trace },
};

const Binding = struct { ctrl: bool, ch: u8, act: editor.Action };

/// The kind of an item of the completion menu.
pub const Kind = enum { command, proc, namespace, subcommand, option, variable, file, widget, value };

/// An item of the completion menu: the name and the description own
/// their bytes. A provider gives the description, or `describe` finds
/// one.
const Item = struct { name: []u8, kind: Kind, desc: ?[]u8 = null };

/// The states of the pictures of `writeShots`: the keys that make each.
const shot_states = [_]struct { name: []const u8, keys: []const u8 }{
    .{ .name = "menu", .keys = "string ma\t" },
    .{ .name = "menu-select", .keys = "string ma\t\t\t" },
    .{ .name = "menu-filter", .keys = "lre\tp" },
    .{ .name = "menu-option", .keys = "lsort -d\t" },
    .{ .name = "usage", .keys = "regsub -all {[aeiou]} $text " },
    .{ .name = "usage-option", .keys = "lsort -dic" },
    .{ .name = "help", .keys = "lsort \x1bOP" },
    .{ .name = "help-example", .keys = "lsort \x1bOP\t\t" },
};

fn discard(_: *anyopaque, _: []const u8) void {}

/// Writes NAME-light.svg and NAME-dark.svg of each state of
/// `shot_states`, as this code draws it: the keys go to a shell with a
/// terminal of 90 by 24 cells, and the rows of its last frame go to a
/// picture with the colors of the theme (`ztcl --shell-shots`).
pub fn writeShots(a: Allocator, io: Io, dir: Io.Dir, it: *tcl.Interp) !void {
    const tui = @import("../tui/screen.zig");
    for (shot_states) |st| for ([_]bool{ true, false }) |light| {
        var s = Shell.init(a, it, .{ .io = io, .depth = .truecolor, .light = light });
        defer s.deinit();
        var sink: u8 = 0;
        s.term.out = .{ .ctx = &sink, .write = discard };
        s.term.cols = 90;
        s.term.rows = 24;
        _ = try s.feed(st.keys, true);
        const f = s.screen.last;
        // The help view is on the alternate screen: its rows, as many as
        // the terminal has, in place of the frame.
        const help_h: u16 = 24;
        var scr = try tui.Screen.init(a, 90, if (s.help != null) help_h else @intCast(f.rows.items.len));
        defer scr.deinit();
        scr.clear(.{});
        if (s.help) |*h| {
            // The rows from the first row on the screen, as the view has
            // them after the keys of the picture.
            const shown = h.rows.items[h.top..];
            for (shown[0..@min(shown.len, help_h - 1)], 0..) |row, y| {
                var x: u16 = 0;
                const sel = if (h.sel) |k| h.examples.items[k] == h.top + y else false;
                for (row.spans[0..row.n]) |sp| {
                    const col = render.colorsOf(sp.style, light);
                    x += scr.put(x, @intCast(y), sp.text, .{ .fg = col.fg, .bg = if (sel) render.bgColor(.sel, light) else col.bg, .bold = col.bold });
                }
            }
            const kc = render.colorsOf(.key, light);
            const hc = render.colorsOf(.hint, light);
            var x: u16 = 1;
            for ([_][2][]const u8{ .{ "\u{2191}\u{2193}", "scroll" }, .{ "Tab", "an example" }, .{ "Enter", "put it in the line" }, .{ "Esc", "back to the line" } }) |kr| {
                x += scr.put(x, help_h - 1, kr[0], .{ .fg = kc.fg, .bold = true }) + 1;
                x += scr.put(x, help_h - 1, kr[1], .{ .fg = hc.fg }) + 2;
            }
        }
        if (s.help == null) for (f.rows.items, 0..) |row, y| {
            var x: u16 = 0;
            for (row.items) |c| {
                const cell = scr.at(x, @intCast(y)) orelse break;
                cell.ch = std.unicode.utf8Decode(c.bytes[0..(std.unicode.utf8ByteSequenceLength(c.bytes[0]) catch 1)]) catch '?';
                const col = render.colorsOf(c.style, light);
                cell.style = .{ .fg = col.fg, .bg = render.bgColor(c.bg, light) orelse col.bg, .bold = col.bold, .reverse = col.reverse };
                x += c.width;
            }
        };
        if (s.help == null) if (scr.at(@intCast(f.cur_col), @intCast(f.cur_row))) |c| {
            c.style.reverse = true;
        };
        var out: std.Io.Writer.Allocating = .init(a);
        defer out.deinit();
        try scr.svg(&out.writer, if (light) tui.Theme.light else tui.Theme.dark);
        var name: [64]u8 = undefined;
        try dir.writeFile(io, .{ .sub_path = try std.fmt.bufPrint(&name, "{s}-{s}.svg", .{ st.name, if (light) "light" else "dark" }), .data = out.written() });
    };
}

/// A row of the help view: at most 5 spans. The texts are in the command
/// table, which lives as long as the program, or are literals.
const HelpRow = struct {
    spans: [5]render.Span = undefined,
    n: u8 = 0,

    fn add(r: *HelpRow, t: []const u8, style: render.Style) void {
        if (r.n == r.spans.len) return;
        r.spans[r.n] = .{ .text = t, .style = style };
        r.n += 1;
    }
};

/// The help view of the shell (docs/dev/shell-design.md): the entry of
/// the command table of one command, on the alternate screen of the
/// terminal, so Escape gives back the rows above the prompt as they were.
const Help = struct {
    rows: std.ArrayList(HelpRow) = .empty,
    /// The first row on the screen.
    top: usize = 0,
    /// The rows of the examples, and the selected one.
    examples: std.ArrayList(usize) = .empty,
    sel: ?usize = null,

    fn deinit(h: *Help, a: Allocator) void {
        h.rows.deinit(a);
        h.examples.deinit(a);
    }
};

const help_pad = "                                                ";

/// The rows of the help view of the entry `body` of the command table.
fn helpRows(a: Allocator, h: *Help, name: []const u8, body: []const u8) !void {
    var r: HelpRow = .{};
    r.add(name, .command);
    r.add("  command reference", .hint);
    try h.rows.append(a, r);
    var syn = reftable.lines(body, "syn");
    while (syn.next()) |line| {
        r = .{};
        r.add(line, .strong);
        try h.rows.append(a, r);
    }
    var does = reftable.lines(body, "does");
    if (does.next()) |line| {
        r = .{};
        r.add(line, .plain);
        try h.rows.append(a, r);
    }
    inline for (.{ .{ "sub", "Subcommands", render.Style.accent }, .{ "opt", "Options", render.Style.option } }) |part| {
        var l = reftable.lines(body, part[0]);
        // The width of the first column: the longest syntax, 32 at most.
        var w: usize = 0;
        while (l.next()) |line| w = @max(w, @min(reftable.syntax(line).len, 32));
        l = reftable.lines(body, part[0]);
        var first = true;
        while (l.next()) |line| {
            if (first) {
                try h.rows.append(a, .{});
                r = .{};
                r.add(part[1], .strong);
                try h.rows.append(a, r);
                first = false;
            }
            const syntax = reftable.syntax(line);
            r = .{};
            r.add("  ", .plain);
            r.add(syntax, part[2]);
            r.add(help_pad[0 .. (w -| syntax.len) + 2], .plain);
            if (std.mem.indexOf(u8, line, " | ")) |k| r.add(line[k + 3 ..], .plain);
            try h.rows.append(a, r);
        }
    }
    var ex = reftable.lines(body, "ex");
    var first = true;
    while (ex.next()) |line| {
        const k = std.mem.indexOf(u8, line, " => ") orelse continue;
        if (first) {
            try h.rows.append(a, .{});
            r = .{};
            r.add("Examples", .strong);
            try h.rows.append(a, r);
            first = false;
        }
        r = .{};
        r.add("  ", .plain);
        r.add(line[0..k], .command);
        r.add("  \u{2192} ", .hint);
        r.add(line[k + 4 ..], .accent);
        try h.examples.append(a, h.rows.items.len);
        try h.rows.append(a, r);
    }
}

/// The rank of an item in the menu: the entries of the command
/// reference and of the interpreter (0) come before the files and the
/// folders (1), except at the place of a path, where the files come
/// first (#1213).
fn rank(k: Kind, paths_first: bool) u1 {
    return @intFromBool((k == .file) != paths_first);
}

/// The items of a menu by their rank, then in the order of their names.
fn sortItems(items: []Item, paths_first: bool) void {
    std.mem.sort(Item, items, paths_first, struct {
        fn less(pf: bool, x: Item, y: Item) bool {
            const rx = rank(x.kind, pf);
            const ry = rank(y.kind, pf);
            if (rx != ry) return rx < ry;
            return std.mem.lessThan(u8, x.name, y.name);
        }
    }.less);
}

/// The commands whose words after the name are paths: there the files
/// come before the entries of the reference.
const path_commands = [_][]const u8{ "source", "cd", "open", "load" };

/// Whether the word after `before` words of the command `cmd` is the
/// place of a path: an argument of a command of `path_commands`, or a
/// word after the subcommand of `file`.
fn pathPlace(cmd: []const u8, before: usize) bool {
    if (std.mem.eql(u8, cmd, "file")) return before >= 2;
    for (path_commands) |c| {
        if (std.mem.eql(u8, cmd, c)) return before >= 1;
    }
    return false;
}

/// The mark of a kind in a row of the menu.
fn glyph(k: Kind) []const u8 {
    return switch (k) {
        .command => "\u{0192}",
        .proc => "\u{03bb}",
        .namespace => ":",
        .subcommand => "\u{203a}",
        .option => "-",
        .variable => "$",
        .file => "/",
        .widget => "\u{25a3}",
        .value => "=",
    };
}

fn kindStyle(k: Kind) render.Style {
    return switch (k) {
        .command, .proc => .command,
        .namespace, .subcommand => .accent,
        .option => .option,
        .variable => .variable,
        .file, .value => .string,
        .widget => .number,
    };
}

pub const Shell = struct {
    a: Allocator,
    it: *tcl.Interp,
    opts: Options,
    term: termmod.Term,
    ed: Editor,
    hist: History,
    screen: render.Screen,
    decoder: keys.Decoder,
    prompt_proc: ?[]u8 = null,
    /// Whether the word of the last candidates is the place of a path,
    /// for the order of the menu.
    paths_first: bool = false,
    bindings: std.ArrayList(Binding) = .empty,
    /// The whole errorInfo of the last error, for Alt-T.
    last_trace: ?[]u8 = null,
    /// The result of the last command that did not fail, for the
    /// inspector of the docs site.
    last_result: ?[]u8 = null,
    /// The open completion menu: its items, the selection, the start of
    /// the word that it replaces, the length of the text that the user
    /// typed of the word, and the first item on the screen.
    menu: std.ArrayList(Item) = .empty,
    menu_sel: ?usize = null,
    menu_start: usize = 0,
    menu_typed: usize = 0,
    menu_top: usize = 0,
    /// The open help view, or null.
    help: ?Help = null,
    hist_path: ?[]u8 = null,
    /// True for the last draw of a command: no hint, menu, or parameters.
    final: bool = false,
    /// True after the editor key in the WebAssembly build, until `setLine`.
    editor_request: bool = false,
    /// The compute units that the last command used.
    last_compute: u64 = 0,

    pub fn init(a: Allocator, it: *tcl.Interp, opts: Options) Shell {
        var s: Shell = .{
            .a = a,
            .it = it,
            .opts = opts,
            .term = termmod.Term.init(),
            .ed = Editor.init(a),
            .hist = History.init(a),
            .screen = render.Screen.init(a),
            .decoder = keys.Decoder.init(a),
        };
        s.screen.theme = render.Theme.forDepth(opts.depth, opts.light);
        s.screen.theme.on = !opts.no_color;
        return s;
    }

    pub fn deinit(s: *Shell) void {
        if (active == s) active = null;
        s.ed.deinit();
        s.hist.deinit();
        s.screen.deinit();
        s.decoder.deinit();
        if (s.prompt_proc) |p| s.a.free(p);
        s.bindings.deinit(s.a);
        if (s.last_trace) |t| s.a.free(t);
        if (s.last_result) |t| s.a.free(t);
        s.clearMenu();
        s.menu.deinit(s.a);
        if (s.help) |*h| h.deinit(s.a);
        if (s.hist_path) |p| s.a.free(p);
    }

    // ---- Questions to the interpreter ----

    /// Runs a script with the state of the interpreter kept: the result,
    /// errorInfo, errorCode, and the compute limit. Gives a copy of the
    /// result text, or null after an error.
    fn probe(s: *Shell, script: []const u8) ?[]u8 {
        const it = s.it;
        const steps = it.compute_limit;
        const saved_result = it.result;
        const info = it.getVarPlain("::errorInfo") catch null;
        const code = it.getVarPlain("::errorCode") catch null;
        it.compute_limit = s.opts.probe_limit;
        defer {
            it.compute_limit = steps;
            it.result = saved_result;
            if (info) |v| it.setVar("::errorInfo", v) catch {};
            if (code) |v| it.setVar("::errorCode", v) catch {};
        }
        const v = it.eval(script) catch return null;
        const t = it.str(v) catch return null;
        return s.a.dupe(u8, t) catch null;
    }

    /// A word as one element of a list, for a probe script.
    fn quoted(s: *Shell, w: []const u8) ![]const u8 {
        const v = try tcl.value.newList(s.it.alloc(), &.{.{ .str = w }});
        return s.it.str(v);
    }

    /// The items of a Tcl list text.
    fn listItems(s: *Shell, t: []const u8) ![][]u8 {
        var out: std.ArrayList([]u8) = .empty;
        const items = s.it.list(.{ .str = t }) catch return out.toOwnedSlice(s.a);
        for (items) |v| try out.append(s.a, try s.a.dupe(u8, try s.it.str(v)));
        return out.toOwnedSlice(s.a);
    }

    fn isComplete(ctx: ?*anyopaque, t: []const u8) bool {
        const s: *Shell = @ptrCast(@alignCast(ctx.?));
        var arena = std.heap.ArenaAllocator.init(s.a);
        defer arena.deinit();
        var p: tcl.interp.Parser = .{ .a = arena.allocator(), .src = t };
        if (p.parseScript(false)) |_| {
            // A backslash at the end of the last line continues it.
            var k = t.len;
            var slashes: usize = 0;
            while (k > 0 and t[k - 1] == '\\') : (k -= 1) slashes += 1;
            return slashes % 2 == 0;
        } else |e| {
            if (e == error.OutOfMemory) return true;
            return std.mem.indexOf(u8, p.message, "missing") == null;
        }
    }

    fn commandExists(ctx: ?*anyopaque, name: []const u8) bool {
        const s: *Shell = @ptrCast(@alignCast(ctx.?));
        if (name.len == 0) return true;
        return s.it.findCommand(name) != null;
    }

    // ---- The frame ----

    fn promptText(s: *Shell) []const u8 {
        if (s.prompt_proc) |p| {
            if (s.probe(p)) |t| return t;
        }
        return s.a.dupe(u8, "% ") catch "% ";
    }

    /// The start of the command around the cursor: after the last `;` or
    /// newline before it, or after the `[` of a command substitution that
    /// is still open at the cursor. A `[` that a `]` closes before the
    /// cursor, as in `regsub {[aeiou]} $t`, starts no command at the
    /// cursor, and a backslash quotes the next byte.
    fn commandStart(buf: []const u8, cur: usize) usize {
        var stack: [32]usize = undefined;
        var depth: usize = 0;
        var start: usize = 0;
        var i: usize = 0;
        while (i < cur) : (i += 1) {
            switch (buf[i]) {
                '\\' => i += 1,
                ';', '\n' => start = i + 1,
                '[' => {
                    if (depth < stack.len) stack[depth] = start;
                    depth += 1;
                    start = i + 1;
                },
                ']' => if (depth > 0) {
                    depth -= 1;
                    if (depth < stack.len) start = stack[depth];
                },
                else => {},
            }
        }
        return @min(start, cur);
    }

    test "the start of the command at the cursor" {
        try std.testing.expectEqual(@as(usize, 0), commandStart("regsub {[aeiou]} $t ", 20));
        try std.testing.expectEqual(@as(usize, 6), commandStart("puts [llen", 10));
        try std.testing.expectEqual(@as(usize, 7), commandStart("set a [lsort ", 13));
        try std.testing.expectEqual(@as(usize, 5), commandStart("a; b; c", 7));
        try std.testing.expectEqual(@as(usize, 0), commandStart("puts \\[x ", 9));
        try std.testing.expectEqual(@as(usize, 0), commandStart("set a [x] ", 10));
    }

    fn firstWord(buf: []const u8, cur: usize) []const u8 {
        var i = commandStart(buf, cur);
        while (i < buf.len and (buf[i] == ' ' or buf[i] == '\t')) i += 1;
        var j = i;
        while (j < buf.len and buf[j] != ' ' and buf[j] != '\t' and buf[j] != '\n' and buf[j] != ';' and buf[j] != ']') j += 1;
        return buf[i..j];
    }

    /// The rows of the usage line of the command at the cursor
    /// (`usage.zig`): the synopsis with the current argument in bold and
    /// its number, the option or the subcommand at the cursor with its
    /// line of the reference, and the options of the command with a mark
    /// on each one given. Each row adds its spans and a mark `{first
    /// span, count, 0}`.
    fn usageRows(s: *Shell, spans: *std.ArrayList(render.Span), marks: *std.ArrayList([3]usize), owned: *std.ArrayList([]u8)) !void {
        const a = s.a;
        const buf = s.ed.buf.items;
        const cs = commandStart(buf, s.ed.cur);
        const name = firstWord(buf, s.ed.cur);
        if (name.len == 0) return;
        // The words after the command, and the word at the cursor.
        var words: std.ArrayList([]const u8) = .empty;
        defer words.deinit(a);
        // The words of Tcl: a word in braces or quotes holds its spaces.
        const all = try usage.splitWords(a, buf[cs..s.ed.cur]);
        defer a.free(all);
        if (all.len == 0) return;
        try words.appendSlice(a, all[1..]);
        // The cursor is at a new word when the last word ends before it.
        const last = all[all.len - 1];
        const at_new = @intFromPtr(last.ptr) + last.len - @intFromPtr(buf.ptr) < s.ed.cur;
        if (words.items.len == 0 and !at_new) return;
        const current: []const u8 = if (at_new or words.items.len == 0) "" else words.pop().?;
        const cmd = s.it.findCommand(name) orelse return;

        var syntax: []const u8 = "";
        var head_words: usize = 1;
        var args: []const []const u8 = words.items;
        var sub_desc: []const u8 = "";
        var opts: std.ArrayList(usage.Opt) = .empty;
        defer opts.deinit(a);
        var opt_lines: std.ArrayList([]const u8) = .empty;
        defer opt_lines.deinit(a);
        if (cmd.impl == .proc) {
            const script = try std.fmt.allocPrint(a,
                \\apply {{{{p}} {{
                \\  set l [list $p]
                \\  foreach a [info args $p] {{
                \\    if {{$a eq "args"}} {{ lappend l "?ARG ...?" }} elseif {{[info default $p $a d]}} {{ lappend l "?$a?" }} else {{ lappend l $a }}
                \\  }}
                \\  join $l
                \\}}}} {s}
            , .{try s.quoted(name)});
            defer a.free(script);
            const t = s.probe(script) orelse return;
            try owned.append(a, t);
            syntax = t;
        } else {
            const body = reftable.entry(name) orelse return;
            var syn = reftable.lines(body, "syn");
            syntax = syn.next() orelse return;
            if (words.items.len > 0) if (reftable.findSub(body, words.items[0])) |line| {
                syntax = reftable.syntax(line);
                head_words = 2;
                args = words.items[1..];
                if (std.mem.indexOf(u8, line, " | ")) |k| sub_desc = line[k + 3 ..];
            };
            var ol = reftable.lines(body, "opt");
            while (ol.next()) |line| {
                const o = reftable.optName(line) orelse continue;
                const syn_words = std.mem.count(u8, std.mem.trim(u8, reftable.syntax(line), " "), " ");
                try opts.append(a, .{ .name = o, .value = syn_words > 0 });
                try opt_lines.append(a, line);
            }
        }
        const syn = usage.parse(syntax, head_words);
        const p = usage.place(&syn, opts.items, args, current);

        // Row 1: the synopsis, then the number of the argument.
        var at = spans.items.len;
        try spans.append(a, .{ .text = syn.head, .style = .command });
        for (syn.items(), 0..) |slot, k| {
            try spans.append(a, .{ .text = " ", .style = .hint });
            try spans.append(a, .{ .text = slot.text, .style = if (p.slot == k) .strong else .hint });
        }
        const c = usage.counts(&syn);
        const where = if (p.arg == 0)
            try a.dupe(u8, if (p.option != null) "   option" else "")
        else if (p.slot == null)
            try a.dupe(u8, "   no more arguments")
        else if (c.most == null)
            try std.fmt.allocPrint(a, "   argument {d} of {d} or more", .{ p.arg, c.required })
        else if (c.most.? == c.required)
            try std.fmt.allocPrint(a, "   argument {d} of {d}", .{ p.arg, c.required })
        else
            try std.fmt.allocPrint(a, "   argument {d} of {d}\u{2013}{d}", .{ p.arg, c.required, c.most.? });
        try owned.append(a, where);
        try spans.append(a, .{ .text = where, .style = if (p.slot == null and p.arg > 0) .warn else .hint });
        try marks.append(a, .{ at, spans.items.len - at, 0 });

        // Row 2: the option at the cursor, or the subcommand.
        if (p.option) |o| {
            for (opt_lines.items) |line| {
                if (!std.mem.eql(u8, reftable.optName(line) orelse "", o)) continue;
                at = spans.items.len;
                try spans.append(a, .{ .text = reftable.syntax(line), .style = .option });
                if (std.mem.indexOf(u8, line, " | ")) |k| {
                    try spans.append(a, .{ .text = "  " });
                    try spans.append(a, .{ .text = line[k + 3 ..] });
                }
                try marks.append(a, .{ at, spans.items.len - at, 0 });
                break;
            }
        } else if (sub_desc.len > 0) {
            at = spans.items.len;
            try spans.append(a, .{ .text = sub_desc });
            try marks.append(a, .{ at, 1, 0 });
        }

        // Row 3: the options, with a mark on each one given.
        if (opts.items.len > 0) {
            at = spans.items.len;
            for (opts.items, 0..) |o, k| {
                const given = for (args) |w| {
                    if (usage.findOpt(opts.items, w)) |x| if (std.mem.eql(u8, x.name, o.name)) break true;
                } else false;
                if (k > 0) try spans.append(a, .{ .text = "  ", .style = .hint });
                try spans.append(a, .{ .text = o.name, .style = if (given) .option else .hint });
                if (given) try spans.append(a, .{ .text = " \u{2713}", .style = .accent });
            }
            try marks.append(a, .{ at, spans.items.len - at, 0 });
        }
    }

    fn historyHint(s: *Shell) []const u8 {
        const b = s.ed.buf.items;
        if (b.len == 0 or s.ed.cur != b.len or s.ed.searching) return "";
        var i = s.hist.len();
        while (i > 0) {
            i -= 1;
            const h = s.hist.get(i);
            if (h.len > b.len and std.mem.startsWith(u8, h, b)) return h[b.len..];
        }
        return "";
    }

    /// The rows of the region that `draw` reserves under the prompt.
    fn regionRows(s: *Shell) usize {
        return @min(8, s.term.size().rows / 3);
    }

    fn draw(s: *Shell) !void {
        if (s.help != null) return s.drawHelp();
        const a = s.a;
        const width = s.term.size().cols;
        var region: std.ArrayList(render.Line) = .empty;
        defer region.deinit(a);
        var spans: std.ArrayList(render.Span) = .empty;
        defer spans.deinit(a);
        var owned: std.ArrayList([]u8) = .empty;
        defer {
            for (owned.items) |x| a.free(x);
            owned.deinit(a);
        }
        const prompt = s.promptText();
        defer a.free(prompt);
        var buf: []const u8 = s.ed.buf.items;
        var cur = s.ed.cur;
        var pr: []const u8 = prompt;
        if (s.ed.searchLine()) |sl| {
            const p = try std.fmt.allocPrint(a, "(search) {s}: ", .{sl.query});
            try owned.append(a, p);
            pr = p;
            buf = sl.match orelse "";
            cur = buf.len;
        }
        const st = try a.alloc(hl.Style, buf.len);
        defer a.free(st);
        hl.styles(buf, st, .{ .ctx = s, .exists = commandExists });
        // An open brace, bracket, or quote of a command of many lines.
        const unclosed: ?usize = if (s.final or std.mem.indexOfScalar(u8, buf, '\n') == null) null else hl.unclosedAt(buf);
        var panel: ?render.Panel = null;
        var panel_lines: std.ArrayList(render.Line) = .empty;
        defer panel_lines.deinit(a);
        if (!s.final and s.menu.items.len > 0) panel = try s.menuPanel(&spans, &panel_lines, &owned, width);
        if (!s.final and panel == null) {
            // The spans of each row go in `spans` first, and the rows take
            // their slices after, since `spans` grows.
            var marks: std.ArrayList([3]usize) = .empty;
            defer marks.deinit(a);
            try s.usageRows(&spans, &marks, &owned);
            if (unclosed) |u| {
                var line: usize = 1;
                for (buf[0..u]) |c| line += @intFromBool(c == '\n');
                const where = try std.fmt.allocPrint(a, " of line {d} has no close yet   ", .{line});
                try owned.append(a, where);
                const at = spans.items.len;
                try spans.append(a, .{ .text = buf[u .. u + 1], .style = .unclosed });
                try spans.append(a, .{ .text = where, .style = .warn });
                try spans.append(a, .{ .text = "Enter", .style = .key });
                try spans.append(a, .{ .text = " a new line until it is whole   ", .style = .hint });
                try spans.append(a, .{ .text = "Alt-Enter", .style = .key });
                try spans.append(a, .{ .text = " always a new line", .style = .hint });
                try marks.append(a, .{ at, 6, 0 });
            }
            for (marks.items) |mk| try region.append(a, .{
                .spans = spans.items[mk[0] .. mk[0] + mk[1]],
                .fill = switch (mk[2]) {
                    1 => .menu,
                    2 => .menu_sel,
                    else => null,
                },
            });
        }
        const normal = s.ed.vi and (s.ed.mode == .normal or s.ed.mode == .visual);
        const frame = try render.build(a, .{
            .prompt = pr,
            // The normal mode of vim has a prompt of its own color.
            .prompt_style = if (normal) .prompt_normal else .prompt,
            .cont = "  \u{2502} ",
            .buf = buf,
            .cur = cur,
            .styles = st,
            .select = s.ed.selection(),
            .match = hl.matchAt(buf, cur),
            .hint = if (s.final) "" else s.historyHint(),
            .region = region.items,
            .panel = panel,
            .unclosed = unclosed,
            .width = width,
        });
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(a);
        // The cursor shape shows the mode of vim: a block in normal mode.
        if (s.ed.vi) try out.appendSlice(a, if (normal) "\x1b[2 q" else "\x1b[6 q");
        try s.screen.update(frame, &out);
        s.term.write(out.items);
    }

    /// The panel of the menu: a row for each item on the screen (the mark
    /// of its kind, its name with the typed part marked, and one line of
    /// the reference), and a footer with the count and the keys.
    fn menuPanel(s: *Shell, spans: *std.ArrayList(render.Span), lines: *std.ArrayList(render.Line), owned: *std.ArrayList([]u8), width: usize) !render.Panel {
        const a = s.a;
        const rows = @min(s.menuRows(), s.menu.items.len);
        if (s.menu_top + rows > s.menu.items.len) s.menu_top = s.menu.items.len - rows;
        const shown = s.menu.items[s.menu_top..][0..rows];
        var name_w: usize = 0;
        for (shown) |it| name_w = @max(name_w, text.width(it.name));
        name_w = @min(name_w, 28);
        const pad = try a.alloc(u8, 32);
        @memset(pad, ' ');
        try owned.append(a, pad);
        var marks: std.ArrayList([2]usize) = .empty;
        defer marks.deinit(a);
        // The descriptions first: the width of the panel comes from the
        // longest, up to 48 columns, and from the footer.
        const descs = try a.alloc([]u8, shown.len);
        defer a.free(descs);
        var desc_w: usize = 0;
        for (shown, descs) |it, *d| {
            d.* = try s.describe(it);
            try owned.append(a, d.*);
            desc_w = @max(desc_w, text.width(d.*));
        }
        const footer = try std.fmt.allocPrint(a, " {d} of {d} · Tab next  Shift-Tab back  Enter take  Esc close", .{ rows, s.menu.items.len });
        try owned.append(a, footer);
        const want = @max(4 + name_w + 2 + @min(desc_w, 48) + 1, text.width(footer) + 1);
        const panel_w = @min(want, width -| 2);
        const room = panel_w -| (4 + name_w + 2 + 1);
        for (shown, descs, 0..) |it, desc, k| {
            const d = try cutText(a, desc, room);
            try owned.append(a, d);
            const at = spans.items.len;
            const typed = @min(s.menu_typed, it.name.len);
            try spans.append(a, .{ .text = " " });
            try spans.append(a, .{ .text = glyph(it.kind), .style = kindStyle(it.kind) });
            try spans.append(a, .{ .text = " " });
            try spans.append(a, .{ .text = it.name[0..typed], .style = .accent });
            try spans.append(a, .{ .text = it.name[typed..], .style = if (s.menu_sel == s.menu_top + k) .command else .plain });
            try spans.append(a, .{ .text = pad[0..name_w + 2 -| text.width(it.name)] });
            try spans.append(a, .{ .text = d, .style = .hint });
            try marks.append(a, .{ at, 7 });
        }
        const fat = spans.items.len;
        try spans.append(a, .{ .text = footer, .style = .hint });
        for (marks.items, 0..) |m, k| try lines.append(a, .{
            .spans = spans.items[m[0] .. m[0] + m[1]],
            .bg = if (s.menu_sel == s.menu_top + k) .sel else .panel,
        });
        try lines.append(a, .{ .spans = spans.items[fat .. fat + 1], .bg = .panel });
        return .{ .anchor = s.menu_start, .width = panel_w, .lines = lines.items };
    }

    /// `t` in at most `room` columns: a longer text is cut and ends with
    /// an ellipsis.
    fn cutText(a: Allocator, t: []const u8, room: usize) ![]u8 {
        if (text.width(t) <= room) return a.dupe(u8, t);
        if (room == 0) return a.dupe(u8, "");
        var i: usize = 0;
        var w: usize = 0;
        while (i < t.len) {
            const cw = @max(text.clusterWidth(t, i), 1);
            if (w + cw > room - 1) break;
            w += cw;
            i = text.nextCluster(t, i);
        }
        return std.fmt.allocPrint(a, "{s}\u{2026}", .{t[0..i]});
    }

    // ---- The help view ----

    /// Opens the help view of the command `name`, or of the command of
    /// the line at the cursor for an empty name. A name with no entry in
    /// the command table opens no view.
    fn openHelp(s: *Shell, name_in: []const u8) !void {
        const name = if (name_in.len > 0) name_in else firstWord(s.ed.buf.items, s.ed.cur);
        const body = reftable.entry(name) orelse return;
        // The name of the entry in the table: the view keeps no copy.
        const h0 = std.mem.indexOf(u8, reftable.table, body) orelse return;
        const head_start = (std.mem.lastIndexOf(u8, reftable.table[0..h0 -| 1], "\n== ") orelse return) + 4;
        const head_end = std.mem.indexOfScalarPos(u8, reftable.table, head_start, '\n') orelse return;
        var words = std.mem.tokenizeAny(u8, reftable.table[head_start..head_end], " \r");
        var h: Help = .{};
        errdefer h.deinit(s.a);
        try helpRows(s.a, &h, words.next() orelse return, body);
        s.clearMenu();
        s.help = h;
        // The alternate screen, with no cursor.
        s.term.write("\x1b[?1049h\x1b[?25l");
    }

    fn closeHelp(s: *Shell) void {
        if (s.help) |*h| h.deinit(s.a);
        s.help = null;
        // The terminal gives back the main screen as it was, with the
        // rows of the last frame.
        s.term.write("\x1b[?25h\x1b[?1049l");
    }

    /// A key in the help view: Up and Down scroll, Tab and Shift-Tab
    /// select an example, Enter puts it in the line, and Escape, F1, or q
    /// closes the view.
    fn helpKey(s: *Shell, k: keys.Key) !void {
        const h = &s.help.?;
        const page = @max(s.term.size().rows, 3) - 2;
        const last = h.rows.items.len -| 1;
        switch (k.code) {
            .special => |sp| switch (sp) {
                .escape, .f1 => return s.closeHelp(),
                .up => h.top -|= 1,
                .down => h.top = @min(h.top + 1, last),
                .page_up => h.top -|= page,
                .page_down => h.top = @min(h.top + page, last),
                .tab, .shift_tab => if (h.examples.items.len > 0) {
                    const n = h.examples.items.len;
                    h.sel = if (h.sel) |x| (if (sp == .tab) (x + 1) % n else (x + n - 1) % n) else if (sp == .tab) 0 else n - 1;
                    const row = h.examples.items[h.sel.?];
                    if (row < h.top) h.top = row;
                    if (row >= h.top + page) h.top = row + 1 - page;
                },
                .enter => if (h.sel) |x| {
                    const row = h.rows.items[h.examples.items[x]];
                    const code = try s.a.dupe(u8, row.spans[1].text);
                    defer s.a.free(code);
                    s.closeHelp();
                    try s.ed.setText(code);
                },
                else => {},
            },
            .char => |c| switch (c) {
                'q' => s.closeHelp(),
                'j' => h.top = @min(h.top + 1, last),
                'k' => h.top -|= 1,
                else => {},
            },
            else => {},
        }
    }

    /// Draws the help view on the whole alternate screen: the rows from
    /// `top`, and the row of the keys at the bottom.
    fn drawHelp(s: *Shell) !void {
        const a = s.a;
        const h = &s.help.?;
        const size = s.term.size();
        const page = @max(size.rows, 3) - 1;
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(a);
        try out.appendSlice(a, "\x1b[H");
        const theme = &s.screen.theme;
        var r: usize = 0;
        while (r < page) : (r += 1) {
            const i = h.top + r;
            const sel = if (h.sel) |x| i < h.rows.items.len and h.examples.items[x] == i else false;
            if (i < h.rows.items.len) {
                const row = h.rows.items[i];
                var col: usize = 0;
                for (row.spans[0..row.n]) |sp| {
                    try out.appendSlice(a, "\x1b[0m");
                    const sgr = theme.get(sp.style);
                    if (sgr.len > 0) try out.print(a, "\x1b[{s}m", .{sgr});
                    if (sel) {
                        const bg = theme.getBg(.sel);
                        if (bg.len > 0) try out.print(a, "\x1b[{s}m", .{bg});
                    }
                    col = try clipped(a, &out, sp.text, col, size.cols -| 1);
                }
                try out.appendSlice(a, "\x1b[0m");
            }
            try out.appendSlice(a, "\x1b[K\r\n");
        }
        // The row of the keys.
        const keys_row = [_][2][]const u8{ .{ "\u{2191}\u{2193}", "scroll" }, .{ "Tab", "an example" }, .{ "Enter", "put it in the line" }, .{ "Esc", "back to the line" } };
        var col: usize = 1;
        try out.appendSlice(a, " ");
        for (keys_row, 0..) |kr, i| {
            if (i > 0) col = try clipped(a, &out, "  ", col, size.cols -| 1);
            const ks = theme.get(.key);
            if (ks.len > 0) try out.print(a, "\x1b[{s}m", .{ks});
            col = try clipped(a, &out, kr[0], col, size.cols -| 1);
            try out.appendSlice(a, "\x1b[0m");
            const hs = theme.get(.hint);
            if (hs.len > 0) try out.print(a, "\x1b[{s}m", .{hs});
            col = try clipped(a, &out, " ", col, size.cols -| 1);
            col = try clipped(a, &out, kr[1], col, size.cols -| 1);
            try out.appendSlice(a, "\x1b[0m");
        }
        try out.appendSlice(a, "\x1b[K");
        s.term.write(out.items);
    }

    /// Writes `t` from column `col`, cut at column `max`, and gives the
    /// column after it.
    fn clipped(a: Allocator, out: *std.ArrayList(u8), t: []const u8, col: usize, max: usize) !usize {
        var c = col;
        var i: usize = 0;
        while (i < t.len) {
            const j = text.nextCluster(t, i);
            const w = @max(text.clusterWidth(t, i), 1);
            if (c + w > max) break;
            if (t[i] < 0x20 or t[i] == 0x7f) try out.append(a, ' ') else try out.appendSlice(a, t[i..j]);
            c += w;
            i = j;
        }
        return c;
    }

    // ---- Completion ----

    fn clearMenu(s: *Shell) void {
        freeItems(s.a, &s.menu);
        s.menu_sel = null;
        s.menu_top = 0;
    }

    fn freeItems(a: std.mem.Allocator, list: *std.ArrayList(Item)) void {
        for (list.items) |x| {
            a.free(x.name);
            if (x.desc) |d| a.free(d);
        }
        list.clearRetainingCapacity();
    }

    fn wordStart(buf: []const u8, cur: usize) usize {
        var i = cur;
        while (i > 0) {
            const c = buf[i - 1];
            if (c == ' ' or c == '\t' or c == '\n' or c == '[' or c == '{' or c == '"' or c == ';') break;
            i -= 1;
        }
        return i;
    }

    /// The options of a built-in command for a word that starts with
    /// `-`, and its subcommands for the second word, from the command
    /// table. `before` is the text of the command before the word.
    fn tableCandidates(s: *Shell, out: *std.ArrayList(Item), cmd: []const u8, before: []const u8, word: []const u8) !void {
        const c = s.it.findCommand(cmd) orelse return;
        if (c.impl == .proc) return;
        const body = reftable.entry(cmd) orelse return;
        var n: usize = 0;
        var words = std.mem.tokenizeAny(u8, before, " \t\n");
        while (words.next()) |_| n += 1;
        const option = word.len > 0 and word[0] == '-';
        if (!option and n != 1) return;
        var l = reftable.lines(body, if (option) "opt" else "sub");
        while (l.next()) |line| {
            const name = (if (option) reftable.optName(line) else reftable.subName(line)) orelse continue;
            if (!std.mem.startsWith(u8, name, word)) continue;
            const dup = for (out.items) |y| {
                if (std.mem.eql(u8, y.name, name)) break true;
            } else false;
            if (!dup) try out.append(s.a, .{ .name = try s.a.dupe(u8, name), .kind = if (option) .option else .subcommand });
        }
    }

    /// The script that lists the subcommands of the command `qc` (a
    /// quoted name) that match the glob `pat` (quoted): the methods of a
    /// TclOO object, or the subcommands that an ensemble lists in its
    /// error.
    fn subScript(s: *Shell, qc: []const u8, pat: []const u8) ![]u8 {
        return std.fmt.allocPrint(s.a,
            \\apply {{{{c p}} {{
            \\  if {{![catch {{info object isa object $c}} o] && $o}} {{ return [lsort [lsearch -all -inline [info object methods $c -all] $p]] }}
            \\  catch {{$c ztcl-no-such-subcommand}} m
            \\  if {{![regexp {{(?:must be|should be) (.*)$}} $m -> l] || [string index $l 0] eq "\""}} {{ return {{}} }}
            \\  set l [string map {{", or " " " ", " " " " or " " "}} $l]
            \\  lsort [lsearch -all -inline [split $l] $p]
            \\}}}} {s} {s}
        , .{ qc, pat });
    }

    /// True when the command `cmd` (`qc` quoted) has subcommands: in the
    /// command table, as an ensemble, or as the methods of an object.
    fn hasSubcommands(s: *Shell, cmd: []const u8, qc: []const u8) !bool {
        if (s.it.findCommand(cmd)) |c| if (c.impl != .proc) if (reftable.entry(cmd)) |body| {
            var l = reftable.lines(body, "sub");
            if (l.next() != null) return true;
        };
        const script = try s.subScript(qc, "*");
        defer s.a.free(script);
        const t = s.probe(script) orelse return false;
        defer s.a.free(t);
        return std.mem.trim(u8, t, " \t\r\n").len > 0;
    }

    /// The candidates for the word at the cursor, each with its kind.
    fn candidates(s: *Shell, start: usize) !std.ArrayList(Item) {
        const a = s.a;
        const buf = s.ed.buf.items;
        const word = buf[start..s.ed.cur];
        var out: std.ArrayList(Item) = .empty;
        s.paths_first = false;
        const cs = commandStart(buf, s.ed.cur);
        var k = cs;
        while (k < start and (buf[k] == ' ' or buf[k] == '\t')) k += 1;
        const first = k == start;
        if (word.len > 0 and word[0] == '$') {
            const pat = try s.quoted(try std.fmt.allocPrint(s.it.alloc(), "{s}*", .{word[1..]}));
            const script = try std.fmt.allocPrint(a, "lsort [info vars {s}]", .{pat});
            defer a.free(script);
            if (s.probe(script)) |t| {
                defer a.free(t);
                const items = try s.listItems(t);
                defer a.free(items);
                for (items) |x| {
                    defer a.free(x);
                    try out.append(a, .{ .name = try std.fmt.allocPrint(a, "${s}", .{x}), .kind = .variable });
                }
            }
            return out;
        }
        const pat = try s.quoted(try std.fmt.allocPrint(s.it.alloc(), "{s}*", .{word}));
        var scripts: [3][]u8 = undefined;
        var kinds: [3]Kind = undefined;
        var n: usize = 0;
        if (first) {
            scripts[n] = try std.fmt.allocPrint(a, "lsort [info commands {s}]", .{pat});
            kinds[n] = .command;
            n += 1;
            scripts[n] = try std.fmt.allocPrint(a, "lsort [namespace children :: {s}]", .{pat});
            kinds[n] = .namespace;
            n += 1;
        } else {
            const cmd = firstWord(buf, s.ed.cur);
            if (try s.providerCandidates(&out, buf[cs..start], word)) return out;
            try s.tableCandidates(&out, cmd, buf[cs..start], word);
            const qc = try s.quoted(cmd);
            var before: usize = 0;
            var ws = std.mem.tokenizeAny(u8, buf[cs..start], " \t\n");
            while (ws.next()) |_| before += 1;
            // The subcommands that an ensemble lists in its error, and the
            // methods of a TclOO object: only at the second word.
            if (before == 1) {
                scripts[n] = try s.subScript(qc, pat);
                kinds[n] = .subcommand;
                n += 1;
            }
            // The second word of a command with subcommands is the place of
            // a subcommand, so it gets no file names (#1130).
            const at_sub = before == 1 and !(word.len > 0 and word[0] == '-') and try s.hasSubcommands(cmd, qc);
            s.paths_first = pathPlace(cmd, before);
            // The file names. A folder ends with a slash, so the path goes on.
            if (!at_sub) scripts[n] = try std.fmt.allocPrint(a,
                \\apply {{{{p}} {{
                \\  set d [glob -nocomplain -types d -- $p]
                \\  set l {{}}
                \\  foreach f [glob -nocomplain -- $p] {{ lappend l [expr {{$f in $d ? "$f/" : $f}}] }}
                \\  lsort $l
                \\}}}} {s}
            , .{pat});
            kinds[n] = .file;
            if (!at_sub) n += 1;
        }
        for (scripts[0..n], kinds[0..n]) |sc, kind| {
            defer a.free(sc);
            const t = s.probe(sc) orelse continue;
            defer a.free(t);
            const items = try s.listItems(t);
            defer a.free(items);
            for (items) |x| {
                var dup = false;
                for (out.items) |y| {
                    if (std.mem.eql(u8, x, y.name)) dup = true;
                }
                if (dup or x.len == 0) {
                    a.free(x);
                    continue;
                }
                const proc = kind == .command and if (s.it.findCommand(x)) |c| c.impl == .proc else false;
                try out.append(a, .{ .name = x, .kind = if (proc) .proc else kind });
            }
        }
        return out;
    }

    /// The candidates of the provider of the embedder (`Options.provider`)
    /// for the word `word` after the words `before`. False when there is
    /// no provider, or when it gives no item.
    fn providerCandidates(s: *Shell, out: *std.ArrayList(Item), before: []const u8, word: []const u8) !bool {
        const cmd = s.opts.provider orelse return false;
        const a = s.a;
        // The words before the word, as a list. A line that is no list yet
        // (an open brace) gets no provider.
        const words = s.it.list(.{ .str = before }) catch return false;
        const wl = try tcl.value.newList(s.it.alloc(), words);
        const script = try std.fmt.allocPrint(a, "{s} {s} {s}", .{ cmd, try s.quoted(try s.it.str(wl)), try s.quoted(word) });
        defer a.free(script);
        const t = s.probe(script) orelse return false;
        defer a.free(t);
        const items = s.it.list(.{ .str = t }) catch return false;
        for (items) |v| {
            const parts = s.it.list(v) catch continue;
            if (parts.len < 2) continue;
            const name = try s.it.str(parts[0]);
            if (name.len == 0) continue;
            const kind = std.meta.stringToEnum(Kind, try s.it.str(parts[1])) orelse .subcommand;
            const desc: ?[]u8 = if (parts.len > 2) try a.dupe(u8, try s.it.str(parts[2])) else null;
            try out.append(a, .{ .name = try a.dupe(u8, name), .kind = kind, .desc = desc });
        }
        return out.items.len > 0;
    }

    /// Test helper: puts `line` in the editor with the cursor at its end,
    /// and gives the start of the word at the cursor.
    fn lineForTest(s: *Shell, line: []const u8) !usize {
        s.ed.buf.clearRetainingCapacity();
        try s.ed.buf.appendSlice(s.a, line);
        s.ed.cur = line.len;
        return wordStart(s.ed.buf.items, s.ed.cur);
    }

    /// The rows of items of the menu on the screen, under its footer.
    fn menuRows(s: *Shell) usize {
        return @max(s.regionRows(), 2) - 1;
    }

    /// Selects the next item (`step` 1) or the one before (-1), puts it
    /// in the place of the word, and keeps it on the screen.
    fn menuStep(s: *Shell, step: i2) !void {
        const n = s.menu.items.len;
        const sel: usize = if (s.menu_sel) |k| (if (step > 0) (k + 1) % n else (k + n - 1) % n) else if (step > 0) 0 else n - 1;
        s.menu_sel = sel;
        const rows = s.menuRows();
        if (sel < s.menu_top) s.menu_top = sel;
        if (sel >= s.menu_top + rows) s.menu_top = sel + 1 - rows;
        try s.ed.replaceWord(s.menu_start, s.menu.items[sel].name);
    }

    /// The menu of the word at the cursor after a key that changed it: the
    /// candidates of the new word, or no menu for one or none.
    fn refreshMenu(s: *Shell) !void {
        const start = wordStart(s.ed.buf.items, s.ed.cur);
        if (start != s.menu_start) return s.clearMenu();
        var cands = try s.candidates(start);
        defer cands.deinit(s.a);
        s.clearMenu();
        if (cands.items.len < 2) {
            freeItems(s.a, &cands);
            return;
        }
        s.menu_typed = s.ed.cur - start;
        sortItems(cands.items, s.paths_first);
        try s.menu.appendSlice(s.a, cands.items);
    }

    fn complete(s: *Shell) !void {
        const a = s.a;
        // Tab again with a menu: the next item replaces the word.
        if (s.menu.items.len > 0) return s.menuStep(1);
        const start = wordStart(s.ed.buf.items, s.ed.cur);
        var cands = try s.candidates(start);
        defer cands.deinit(a);
        if (cands.items.len == 0) return;
        if (cands.items.len == 1) {
            defer freeItems(a, &cands);
            const c = cands.items[0].name;
            const end_ok = !(std.mem.endsWith(u8, c, "/") or std.mem.endsWith(u8, c, "::"));
            const with = try std.fmt.allocPrint(a, "{s}{s}", .{ c, if (end_ok) " " else "" });
            defer a.free(with);
            try s.ed.replaceWord(start, with);
            return;
        }
        sortItems(cands.items, s.paths_first);
        // The items of the first rank: all items, or the entries of the
        // reference before the files (or the files at a path).
        const r0 = rank(cands.items[0].kind, s.paths_first);
        var first: usize = 1;
        while (first < cands.items.len and rank(cands.items[first].kind, s.paths_first) == r0) first += 1;
        // The longest common prefix of the first rank, then a menu of each
        // candidate.
        var pre: []const u8 = cands.items[0].name;
        for (cands.items[1..first]) |c| {
            var k: usize = 0;
            while (k < pre.len and k < c.name.len and pre[k] == c.name[k]) k += 1;
            pre = pre[0..k];
        }
        if (pre.len > s.ed.cur - start) try s.ed.replaceWord(start, pre);
        s.clearMenu();
        s.menu_start = start;
        s.menu_typed = s.ed.cur - start;
        try s.menu.appendSlice(a, cands.items);
        // One item of the first rank before the others: Tab selects it, and
        // Tab again goes on to the others.
        if (first == 1) try s.menuStep(1);
    }

    /// One line of the reference for an item of the menu: the synopsis of
    /// a command, the parameters of a proc, the text of a subcommand or
    /// an option, or the kind of the item.
    fn describe(s: *Shell, item: Item) ![]u8 {
        const a = s.a;
        if (item.desc) |d| return a.dupe(u8, d);
        switch (item.kind) {
            .command => if (reftable.entry(item.name)) |body| {
                var does = reftable.lines(body, "does");
                if (does.next()) |line| return a.dupe(u8, line);
                var syn = reftable.lines(body, "syn");
                if (syn.next()) |line| {
                    const sp = std.mem.indexOfScalar(u8, line, ' ') orelse line.len;
                    return a.dupe(u8, std.mem.trim(u8, line[sp..], " "));
                }
            },
            .proc => {
                const script = try std.fmt.allocPrint(a, "info args {s}", .{try s.quoted(item.name)});
                defer a.free(script);
                if (s.probe(script)) |t| {
                    defer a.free(t);
                    return std.fmt.allocPrint(a, "proc: {s}", .{t});
                }
            },
            .subcommand, .option => if (reftable.entry(firstWord(s.ed.buf.items, s.ed.cur))) |body| {
                const line = if (item.kind == .option) reftable.findOpt(body, item.name) else reftable.findSub(body, item.name);
                if (line) |l| if (std.mem.indexOf(u8, l, " | ")) |k| return a.dupe(u8, l[k + 3 ..]);
            },
            else => {},
        }
        return a.dupe(u8, switch (item.kind) {
            .namespace => "namespace",
            .variable => "variable",
            .file => if (std.mem.endsWith(u8, item.name, "/")) "folder" else "file",
            .subcommand => "subcommand",
            .option => "option",
            .command, .proc => "command",
            .widget => "widget",
            .value => "value",
        });
    }

    // ---- The editor of the system ----

    fn openEditor(s: *Shell) !void {
        if (comptime web) {
            s.editor_request = true;
            return;
        }
        if (s.term.out != null) {
            s.editor_request = true;
            return;
        }
        const a = s.a;
        const io = s.opts.io;
        const prog = s.opts.editor_cmd orelse "vi";
        var name: [96]u8 = undefined;
        const tmp = if (builtin.os.tag == .windows) "." else "/tmp";
        var rnd: [8]u8 = undefined;
        io.random(&rnd);
        const path = try std.fmt.bufPrint(&name, "{s}/ztcl-edit-{x}.tcl", .{ tmp, std.mem.readInt(u64, &rnd, .little) });
        Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = s.ed.buf.items }) catch return;
        defer Io.Dir.cwd().deleteFile(io, path) catch {};
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(a);
        try s.screen.finish(&out);
        s.term.write(out.items);
        s.term.restore();
        defer _ = s.term.enableRaw();
        // The editor command can have words: `code -w`.
        var argv: std.ArrayList([]const u8) = .empty;
        defer argv.deinit(a);
        var words = std.mem.tokenizeScalar(u8, prog, ' ');
        while (words.next()) |w| try argv.append(a, w);
        try argv.append(a, path);
        var child = std.process.spawn(io, .{ .argv = argv.items }) catch return;
        _ = child.wait(io) catch {};
        const t = Io.Dir.cwd().readFileAlloc(io, path, a, .limited(16 << 20)) catch return;
        defer a.free(t);
        try s.ed.setText(std.mem.trimEnd(u8, t, "\n"));
    }

    // ---- Results ----

    fn color(s: *Shell, out: *std.ArrayList(u8), style: render.Style) !void {
        const sgr = s.screen.theme.get(style);
        if (sgr.len > 0) try out.print(s.a, "\x1b[{s}m", .{sgr}) else if (s.screen.theme.on) try out.appendSlice(s.a, "\x1b[0m");
    }

    /// A result: plain when it fits on one row, else a list with one item
    /// on each row, or a dict with its keys in a column.
    fn printResult(s: *Shell, out: *std.ArrayList(u8), v: tcl.Value) !void {
        const a = s.a;
        const t = try s.it.str(v);
        if (t.len == 0) return;
        const width = s.term.size().cols;
        if (t.len <= width or std.mem.indexOfScalar(u8, t, '\n') != null) {
            try out.appendSlice(a, t);
            try out.appendSlice(a, "\r\n");
            return;
        }
        const items = s.it.list(v) catch {
            try out.appendSlice(a, t);
            try out.appendSlice(a, "\r\n");
            return;
        };
        var keyw: usize = 0;
        var dict = items.len >= 2 and items.len % 2 == 0;
        if (dict) {
            var k: usize = 0;
            while (k < items.len) : (k += 2) {
                const kt = try s.it.str(items[k]);
                if (kt.len > 30 or std.mem.indexOfAny(u8, kt, " \n") != null) dict = false;
                keyw = @max(keyw, text.width(kt));
            }
        }
        var k: usize = 0;
        while (k < items.len) {
            if (dict) {
                const kt = try s.it.str(items[k]);
                try s.color(out, .variable);
                try out.appendSlice(a, kt);
                try s.color(out, .plain);
                try out.appendNTimes(a, ' ', keyw - text.width(kt) + 2);
                try out.appendSlice(a, try s.it.str(items[k + 1]));
                k += 2;
            } else {
                try out.appendSlice(a, try s.it.str(items[k]));
                k += 1;
            }
            try out.appendSlice(a, "\r\n");
        }
    }

    fn run(s: *Shell, cmd: []const u8) !void {
        const a = s.a;
        const it = s.it;
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(a);
        it.err.line = 0;
        // The command runs with the terminal in its normal mode, so the
        // output of `exec` and of a child program shows as usual.
        s.term.restore();
        if (s.opts.compute_limit) |n| it.compute_limit = n;
        const saved_output = it.output;
        defer it.output = saved_output;
        if (s.opts.puts_to_term) it.output = .{ .ctx = s, .write = putsToTerm };
        const before = it.compute_limit;
        const res = it.eval(cmd);
        s.last_compute = before - it.compute_limit;
        _ = s.term.enableRaw();
        if (res) |v| {
            const shown = try a.dupe(u8, try it.str(v));
            if (s.last_result) |old| a.free(old);
            s.last_result = shown;
            try s.printResult(&out, v);
        } else |e| {
            const msg = if (e == error.TclError) it.str(it.result) catch "out of memory" else @errorName(e);
            try s.color(&out, .unknown);
            try out.print(a, "error: {s}", .{msg});
            try s.color(&out, .plain);
            try out.appendSlice(a, "\r\n");
            // A command or a library package of a capability that is off
            // gets the line that names the flag, as in the report of the
            // `ztcl` program (cli/caphint.zig). The message stays the one
            // of Tcl.
            if (!web and e == error.TclError) {
                var arena = std.heap.ArenaAllocator.init(a);
                defer arena.deinit();
                const ha = arena.allocator();
                const h1 = tcl.caphint.hint(ha, a, msg) catch null;
                const h2 = tcl.caphint.packageHint(ha, msg, it.capabilities) catch null;
                for ([_]?[]u8{ h1, h2 }) |h| if (h) |line| {
                    try s.color(&out, .hint);
                    try out.appendSlice(a, line);
                    try s.color(&out, .plain);
                    try out.appendSlice(a, "\r\n");
                };
            }
            const info = it.getVarPlain("::errorInfo") catch null;
            const trace = if (info) |iv| try a.dupe(u8, it.str(iv) catch "") else null;
            if (s.last_trace) |old| a.free(old);
            s.last_trace = trace;
            if (s.last_trace) |tr| if (std.mem.indexOfScalar(u8, tr, '\n') != null) {
                try s.color(&out, .hint);
                try out.appendSlice(a, "  (Alt-T shows the whole trace)");
                try s.color(&out, .plain);
                try out.appendSlice(a, "\r\n");
            };
        }
        s.term.write(out.items);
    }

    fn putsToTerm(ctx: ?*anyopaque, bytes: []const u8) void {
        const s: *Shell = @ptrCast(@alignCast(ctx.?));
        var rest = bytes;
        while (std.mem.indexOfScalar(u8, rest, '\n')) |k| {
            s.term.write(rest[0..k]);
            s.term.write("\r\n");
            rest = rest[k + 1 ..];
        }
        s.term.write(rest);
    }

    // ---- Settings ----

    fn styleByName(name: []const u8) ?render.Style {
        inline for (@typeInfo(render.Style).@"enum".field_names, @typeInfo(render.Style).@"enum".field_values) |f_name, f_value| {
            if (std.mem.eql(u8, f_name, name)) return @fromBackingInt(@intCast(f_value));
        }
        return null;
    }

    fn cmdShell(it: *tcl.Interp, argv: []const tcl.Value, _: ?*tcl.interp.Cmd) tcl.Error!tcl.Value {
        const s = active orelse return it.fail("the shell is not running", .{});
        if (argv.len < 2) return it.wrongArgs("shell mode|color|prompt|history|bind ?arg ...?");
        const sub = try it.str(argv[1]);
        const arg = struct {
            fn at(i: *tcl.Interp, v: []const tcl.Value, k: usize) tcl.Error![]const u8 {
                if (k >= v.len) return i.wrongArgs("shell mode|color|prompt|history|bind ?arg ...?");
                return i.str(v[k]);
            }
        }.at;
        if (std.mem.eql(u8, sub, "mode")) {
            const m = try arg(it, argv, 2);
            if (std.mem.eql(u8, m, "vi")) s.ed.setVi(true) else if (std.mem.eql(u8, m, "emacs")) s.ed.setVi(false) else return it.fail("bad mode \"{s}\": must be vi or emacs", .{m});
        } else if (std.mem.eql(u8, sub, "color")) {
            const name = try arg(it, argv, 2);
            const st = styleByName(name) orelse return it.fail("bad style \"{s}\"", .{name});
            s.screen.theme.sgr[@backingInt(st)] = s.a.dupe(u8, try arg(it, argv, 3)) catch return error.OutOfMemory;
        } else if (std.mem.eql(u8, sub, "prompt")) {
            const name = s.a.dupe(u8, try arg(it, argv, 2)) catch return error.OutOfMemory;
            if (s.prompt_proc) |p| s.a.free(p);
            s.prompt_proc = name;
        } else if (std.mem.eql(u8, sub, "history")) {
            const n = argv[3].asInt() orelse return it.fail("expected integer but got \"{s}\"", .{try arg(it, argv, 3)});
            s.hist.limit = @intCast(@max(n, 1));
        } else if (std.mem.eql(u8, sub, "bind")) {
            const key = try arg(it, argv, 2);
            const name = try arg(it, argv, 3);
            const ctrl = std.mem.startsWith(u8, key, "ctrl-");
            if (!(ctrl or std.mem.startsWith(u8, key, "alt-")) or key.len != (if (ctrl) @as(usize, 6) else 5)) return it.fail("bad key \"{s}\": must be ctrl-x or alt-x", .{key});
            for (actions) |ac| {
                if (std.mem.eql(u8, ac.name, name)) {
                    s.bindings.append(s.a, .{ .ctrl = ctrl, .ch = key[key.len - 1], .act = ac.act }) catch return error.OutOfMemory;
                    return tcl.Value.empty;
                }
            }
            return it.fail("bad action \"{s}\"", .{name});
        } else return it.fail("bad option \"{s}\": must be mode, color, prompt, history, or bind", .{sub});
        return tcl.Value.empty;
    }

    fn bound(s: *Shell, k: Key) ?editor.Action {
        for (s.bindings.items) |b| {
            if (b.ctrl and k.code == .ctrl and k.code.ctrl == b.ch and !k.alt) return b.act;
            if (!b.ctrl and k.alt and k.code == .char and k.code.char == b.ch) return b.act;
        }
        return null;
    }

    fn loadFiles(s: *Shell) !void {
        if (comptime web) return;
        const a = s.a;
        const io = s.opts.io;
        const home = s.opts.home orelse return;
        s.hist_path = try std.fmt.allocPrint(a, "{s}/.ztcl_history", .{home});
        if (Io.Dir.cwd().readFileAlloc(io, s.hist_path.?, a, .limited(16 << 20))) |t| {
            defer a.free(t);
            try s.hist.load(t);
        } else |_| {}
        const rc = try std.fmt.allocPrint(a, "{s}/.ztclrc", .{home});
        defer a.free(rc);
        if (Io.Dir.cwd().readFileAlloc(io, rc, a, .limited(1 << 20))) |t| {
            defer a.free(t);
            _ = s.it.eval(t) catch {
                const msg = s.it.str(s.it.result) catch "";
                const line = try std.fmt.allocPrint(a, "~/.ztclrc: {s}\r\n", .{msg});
                defer a.free(line);
                s.term.write(line);
            };
        } else |_| {}
    }

    fn saveHistory(s: *Shell) void {
        if (comptime web) return;
        const a = s.a;
        const io = s.opts.io;
        const path = s.hist_path orelse return;
        const old = Io.Dir.cwd().readFileAlloc(io, path, a, .limited(16 << 20)) catch a.dupe(u8, "") catch return;
        defer a.free(old);
        const t = s.hist.merged(a, old) catch return;
        defer a.free(t);
        Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = t }) catch return;
        s.hist.markSaved();
    }

    /// Registers `shell`, reads the rc file and the history, and draws the
    /// first prompt. The terminal is in raw mode.
    pub fn begin(s: *Shell) !void {
        active = s;
        try s.it.register("shell", cmdShell);
        s.ed.host = .{ .ctx = s, .complete = isComplete };
        s.ed.history = &s.hist;
        // CSI 8 l (BDSM, explicit): the editor writes right-to-left text
        // in visual order, so a terminal with bidi of its own, such as
        // VTE, does not reorder it again (ztcl#2426).
        s.term.write("\x1b[?2004h\x1b[8l");
        try s.loadFiles();
        try s.beginLine();
    }

    fn beginLine(s: *Shell) !void {
        s.ed.reset();
        s.clearMenu();
        s.screen.forget();
        // Room for the region, so the prompt keeps its row.
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(s.a);
        try s.screen.reserve(&out, s.regionRows());
        s.term.write(out.items);
        try s.draw();
    }

    /// Handles the keys of `bytes`. `flush` is true when no more bytes of
    /// an escape sequence can follow, so a lone Escape is a key. Returns
    /// false at Ctrl-D on an empty line.
    pub fn feed(s: *Shell, bytes: []const u8, flush: bool) !bool {
        const a = s.a;
        active = s;
        try s.decoder.feed(bytes);
        while (try s.decoder.next(flush)) |k| {
            // The help view has each key while it is open.
            if (s.help != null) {
                try s.helpKey(k);
                continue;
            }
            if ((k.code == .special and k.code.special == .f1) or (k.alt and k.code == .char and k.code.char == 'h')) {
                try s.openHelp("");
                continue;
            }
            // A key in the menu: Tab and Shift-Tab move the selection,
            // Enter keeps the selected item in the line, Esc closes the
            // menu, and each other key edits the word and filters the
            // menu.
            var refresh = false;
            if (s.menu.items.len > 0 and k.code == .special and !k.alt) {
                switch (k.code.special) {
                    .tab => {},
                    .shift_tab => {
                        try s.menuStep(-1);
                        continue;
                    },
                    .enter => if (s.menu_sel != null) {
                        s.clearMenu();
                        continue;
                    } else s.clearMenu(),
                    .escape => {
                        s.clearMenu();
                        continue;
                    },
                    else => refresh = true,
                }
            } else if (s.menu.items.len > 0) refresh = true;
            if (refresh and !(k.code == .char or (k.code == .special and k.code.special == .backspace))) {
                s.clearMenu();
                refresh = false;
            }
            // The hint of the history.
            const at_end = s.ed.cur == s.ed.buf.items.len and s.ed.mode != .normal;
            const accepts_hint = (k.code == .special and (k.code.special == .right or k.code.special == .end)) or (k.code == .ctrl and k.code.ctrl == 'f');
            if (at_end and accepts_hint and !k.alt) {
                const h = s.historyHint();
                if (h.len > 0) {
                    const copy = try a.dupe(u8, h);
                    defer a.free(copy);
                    try s.ed.insertText(copy);
                    continue;
                }
            }
            const act = s.bound(k) orelse try s.ed.handle(k);
            switch (act) {
                .none => {},
                .accept => {
                    // `?word` opens the help of the word, and runs no
                    // command. A line of `??` is for the assistant.
                    const line = std.mem.trim(u8, s.ed.buf.items, " \t");
                    if (line.len > 1 and line[0] == '?' and line[1] != '?' and std.mem.indexOfAny(u8, line, " \t\n") == null) {
                        const word = try a.dupe(u8, line[1..]);
                        defer a.free(word);
                        if (reftable.entry(word) != null) {
                            s.ed.reset();
                            try s.openHelp(word);
                            continue;
                        }
                    }
                    const c = try a.dupe(u8, s.ed.buf.items);
                    defer a.free(c);
                    try s.endFrame();
                    try s.hist.add(c);
                    s.saveHistory();
                    try s.run(c);
                    try s.beginLine();
                    continue;
                },
                .eof => {
                    try s.endFrame();
                    return false;
                },
                .interrupt => {
                    // The line stays as it was, and the region goes, as
                    // after Enter.
                    try s.endFrame();
                    try s.beginLine();
                    continue;
                },
                .clear_screen => {
                    s.term.write("\x1b[H\x1b[2J");
                    s.screen.forget();
                },
                .complete => try s.complete(),
                .open_editor => {
                    try s.openEditor();
                    s.screen.forget();
                },
                .show_trace => if (s.last_trace) |tr| {
                    var out: std.ArrayList(u8) = .empty;
                    defer out.deinit(a);
                    try s.screen.finish(&out);
                    var lines = std.mem.splitScalar(u8, tr, '\n');
                    while (lines.next()) |l| {
                        try out.appendSlice(a, l);
                        try out.appendSlice(a, "\r\n");
                    }
                    s.term.write(out.items);
                },
            }
            // A character or a backspace in the word filters the menu.
            if (refresh and s.menu.items.len > 0) try s.refreshMenu();
        }
        try s.draw();
        return true;
    }

    /// The last frame of a command: no hint, menu, or parameter row.
    fn endFrame(s: *Shell) !void {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(s.a);
        s.clearMenu();
        s.final = true;
        try s.draw();
        s.final = false;
        try s.screen.finish(&out);
        s.term.write(out.items);
    }

    /// Puts `t` in the line after the editor key, and draws the line.
    pub fn setLine(s: *Shell, t: []const u8) !void {
        s.editor_request = false;
        try s.ed.setText(std.mem.trimEnd(u8, t, "\n"));
        s.screen.forget();
        try s.draw();
    }

    /// Turns the vim keys on or off, as `shell mode` does, and draws again.
    pub fn setVi(s: *Shell, on: bool) !void {
        s.ed.setVi(on);
        try s.draw();
    }

    /// Sets the size of a terminal with `out` and draws again.
    pub fn resize(s: *Shell, cols: usize, rows: usize) !void {
        if (s.term.out == null) return;
        s.term.cols = @max(cols, 10);
        s.term.rows = @max(rows, 2);
        s.term.write("\r\x1b[J");
        s.screen.forget();
        try s.draw();
    }

    /// The main loop. Ends at Ctrl-D on an empty line, at the end of the
    /// input, or when the terminal cannot go to raw mode.
    pub fn loop(s: *Shell) !void {
        if (!s.term.enableRaw()) return error.NoTerminal;
        defer s.term.restore();
        defer active = null;
        termmod.watchResize();
        try s.begin();
        defer s.term.write("\x1b[?2004l\x1b[8h\x1b[0 q");
        var inbuf: [4096]u8 = undefined;
        while (true) {
            const n = s.term.read(&inbuf, if (s.decoder.pending()) 30 else -1) orelse {
                try s.endFrame();
                return;
            };
            if (termmod.resized.swap(false, .acq_rel)) {
                // The terminal moved the old rows: draw again below.
                s.term.write("\r\x1b[J");
                s.screen.forget();
            }
            if (!try s.feed(inbuf[0..n], n == 0)) return;
        }
    }
};

/// The shell that runs now, for the command `shell`.
var active: ?*Shell = null;

fn keep(ctx: *anyopaque, bytes: []const u8) void {
    const list: *std.ArrayList(u8) = @ptrCast(@alignCast(ctx));
    list.appendSlice(std.testing.allocator, bytes) catch {};
}

test "shell: the error of a package of a capability that is off names the flag" {
    const a = std.testing.allocator;
    var it: tcl.Interp = undefined;
    try it.init(a);
    defer it.deinit();
    var s = Shell.init(a, &it, .{ .io = std.testing.io });
    defer s.deinit();
    var seen: std.ArrayList(u8) = .empty;
    defer seen.deinit(a);
    s.term.out = .{ .ctx = &seen, .write = keep };
    s.term.cols = 120;
    s.term.rows = 24;
    _ = try s.feed("package require http\r", true);
    try std.testing.expect(std.mem.indexOf(u8, seen.items, "can't find package http") != null);
    try std.testing.expect(std.mem.indexOf(u8, seen.items, "turn on the capability with --allow package") != null);
}

test "shell: the menu of a subcommand opens at its word, and Tab, Shift-Tab, Enter, and a letter work in it" {
    const a = std.testing.allocator;
    var it: tcl.Interp = undefined;
    try it.init(a);
    defer it.deinit();
    var s = Shell.init(a, &it, .{ .io = std.testing.io });
    defer s.deinit();
    var sink: u8 = 0;
    s.term.out = .{ .ctx = &sink, .write = discard };
    s.term.cols = 90;
    s.term.rows = 24;
    _ = try s.feed("string ma\t", true);
    try std.testing.expectEqual(@as(usize, 2), s.menu.items.len);
    try std.testing.expectEqualStrings("map", s.menu.items[0].name);
    try std.testing.expectEqual(Kind.subcommand, s.menu.items[1].kind);
    const row = try s.screen.last.rowText(a, 1);
    defer a.free(row);
    try std.testing.expect(std.mem.startsWith(u8, row, "          \u{203a} map    Replaces each key"));
    try std.testing.expectEqual(render.Bg.panel, s.screen.last.rows.items[1].items[9].bg);
    // Tab, Tab, and Shift-Tab: map, match, map.
    _ = try s.feed("\t\t\x1b[Z", true);
    try std.testing.expectEqualStrings("string map", s.ed.buf.items);
    try std.testing.expectEqual(render.Bg.sel, s.screen.last.rows.items[1].items[9].bg);
    // Enter closes the menu, and the line keeps the item.
    _ = try s.feed("\r", true);
    try std.testing.expectEqual(@as(usize, 0), s.menu.items.len);
    try std.testing.expectEqualStrings("string map", s.ed.buf.items);
    // A letter filters the menu, and a word with one candidate has none.
    _ = try s.feed("\x15lre\t", true);
    try std.testing.expect(s.menu.items.len >= 3);
    _ = try s.feed("pe", true);
    try std.testing.expectEqual(@as(usize, 0), s.menu.items.len);
    try std.testing.expectEqualStrings("lrepe", s.ed.buf.items);
}

test "shell: Tab puts the entries of the reference before the files, and the files first at a path" {
    const a = std.testing.allocator;
    var it: tcl.Interp = undefined;
    try it.init(a);
    defer it.deinit();
    // A glob with three files and no folder, in place of the capability
    // file.
    _ = try it.eval(
        \\proc glob args {
        \\    if {"d" in $args} { return {} }
        \\    lmap f {-dark.txt -incoming.tcl -encoding.txt} { if {[string match [lindex $args end] $f]} { set f } else continue }
        \\}
    );
    var s = Shell.init(a, &it, .{ .io = std.testing.io });
    defer s.deinit();
    var sink: u8 = 0;
    s.term.out = .{ .ctx = &sink, .write = discard };
    s.term.cols = 90;
    s.term.rows = 24;
    // Two options and a file: the options first, then the file.
    _ = try s.feed("lsort -d\t", true);
    try std.testing.expectEqual(@as(usize, 3), s.menu.items.len);
    try std.testing.expectEqual(Kind.option, s.menu.items[0].kind);
    try std.testing.expectEqual(Kind.option, s.menu.items[1].kind);
    try std.testing.expectEqualStrings("-dark.txt", s.menu.items[2].name);
    try std.testing.expectEqualStrings("lsort -d", s.ed.buf.items);
    // One option and a file: the first Tab completes to the option, and
    // Tab again gives the file.
    _ = try s.feed("\x1b", true);
    _ = try s.feed("\x15lsort -inc\t", true);
    try std.testing.expectEqualStrings("lsort -increasing", s.ed.buf.items);
    try std.testing.expectEqual(@as(usize, 2), s.menu.items.len);
    _ = try s.feed("\t", true);
    try std.testing.expectEqualStrings("lsort -incoming.tcl", s.ed.buf.items);
    // At the place of a path, the files come before the options.
    try std.testing.expect(pathPlace("source", 1) and pathPlace("file", 2));
    try std.testing.expect(!pathPlace("file", 1) and !pathPlace("lsort", 1));
    var n1 = "-encoding".*;
    var n2 = "-e.tcl".*;
    var items = [_]Item{ .{ .name = &n1, .kind = .option }, .{ .name = &n2, .kind = .file } };
    sortItems(&items, true);
    try std.testing.expectEqual(Kind.file, items[0].kind);
    sortItems(&items, false);
    try std.testing.expectEqual(Kind.option, items[0].kind);
}

test "shell: a provider of the embedder gives the candidates after the first word" {
    const a = std.testing.allocator;
    var it: tcl.Interp = undefined;
    try it.init(a);
    defer it.deinit();
    // The provider gives the words it got, as values, for the command w,
    // and no item for others.
    _ = try it.eval(
        \\proc prov {words word} {
        \\    if {[lindex $words 0] ne "w"} { return {} }
        \\    list [list ${word}1 value "after [llength $words]"] [list ${word}2 widget] [list .x nosuchkind]
        \\}
        \\proc w args {}
    );
    var s = Shell.init(a, &it, .{ .io = std.testing.io, .provider = "prov" });
    defer s.deinit();
    var sink: u8 = 0;
    s.term.out = .{ .ctx = &sink, .write = discard };
    s.term.cols = 90;
    s.term.rows = 24;
    _ = try s.feed("w -a k\t", true);
    try std.testing.expectEqual(@as(usize, 3), s.menu.items.len);
    try std.testing.expectEqualStrings(".x", s.menu.items[0].name);
    try std.testing.expectEqual(Kind.subcommand, s.menu.items[0].kind);
    try std.testing.expectEqualStrings("k1", s.menu.items[1].name);
    try std.testing.expectEqual(Kind.value, s.menu.items[1].kind);
    try std.testing.expectEqual(Kind.widget, s.menu.items[2].kind);
    const d = try s.describe(s.menu.items[1]);
    defer a.free(d);
    try std.testing.expectEqualStrings("after 2", d);
    // Another command: the candidates of the shell.
    _ = try s.feed("\x1b", true);
    _ = try s.feed("\x15string tou\t", true);
    try std.testing.expectEqualStrings("string toupper ", s.ed.buf.items);
}

test "shell: a usage line is no list of subcommands, and the third word gets no subcommand" {
    const a = std.testing.allocator;
    var it: tcl.Interp = undefined;
    try it.init(a);
    defer it.deinit();
    _ = try it.eval(
        \\proc pk args { return -code error {wrong # args: should be "pk option arg ?arg ...?"} }
        \\namespace ensemble create -command ens -map {alpha ::list beta ::list}
    );
    var s = Shell.init(a, &it, .{ .io = std.testing.io });
    defer s.deinit();
    var sink: u8 = 0;
    s.term.out = .{ .ctx = &sink, .write = discard };
    s.term.cols = 90;
    s.term.rows = 24;
    var c1 = try s.candidates(try s.lineForTest("pk o"));
    defer {
        Shell.freeItems(a, &c1);
        c1.deinit(a);
    }
    for (c1.items) |x| try std.testing.expect(x.kind != .subcommand);
    var c2 = try s.candidates(try s.lineForTest("ens al"));
    defer {
        Shell.freeItems(a, &c2);
        c2.deinit(a);
    }
    try std.testing.expectEqualStrings("alpha", c2.items[0].name);
    var c3 = try s.candidates(try s.lineForTest("ens alpha al"));
    defer {
        Shell.freeItems(a, &c3);
        c3.deinit(a);
    }
    for (c3.items) |x| try std.testing.expect(x.kind != .subcommand);
}

test "shell: a long description ends with an ellipsis" {
    const a = std.testing.allocator;
    const t = try Shell.cutText(a, "Replaces each key of a list", 10);
    defer a.free(t);
    try std.testing.expectEqualStrings("Replaces \u{2026}", t);
    const u = try Shell.cutText(a, "short", 10);
    defer a.free(u);
    try std.testing.expectEqualStrings("short", u);
}

test "shell: F1 opens the help of the command, and Enter puts an example in the line" {
    const a = std.testing.allocator;
    var it: tcl.Interp = undefined;
    try it.init(a);
    defer it.deinit();
    var s = Shell.init(a, &it, .{ .io = std.testing.io });
    defer s.deinit();
    var sink: u8 = 0;
    s.term.out = .{ .ctx = &sink, .write = discard };
    s.term.cols = 80;
    s.term.rows = 24;
    _ = try s.feed("lsort \x1bOP", true);
    const h = s.help orelse return error.TestNoHelp;
    try std.testing.expectEqualStrings("lsort", h.rows.items[0].spans[0].text);
    try std.testing.expectEqual(@as(usize, 4), h.examples.items.len);
    _ = try s.feed("\t\t\t\x1b[Z\r", true);
    try std.testing.expect(s.help == null);
    try std.testing.expectEqualStrings("lsort {10 9 100}", s.ed.buf.items);
    // A word with no entry opens no view, and ?word runs no command.
    _ = try s.feed("\x15?no-such-command-here\r", true);
    try std.testing.expect(s.help == null);
    _ = try s.feed("?dict\r", true);
    try std.testing.expect(s.help != null);
    _ = try s.feed("q", true);
    try std.testing.expect(s.help == null);
    try std.testing.expectEqualStrings("", s.ed.buf.items);
}
