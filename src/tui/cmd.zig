//! The commands of `ztcl::tui` (docs/modules/tui.md): widgets of Tk in a
//! terminal, behind the capability `tui`.
//!
//! The state of an interpreter is one `App` of `app.zig` with its
//! bindings, in `Interp.tui_state`. `tui::frame`, `tui::label`, and
//! `tui::button` make a widget and a command of its path, as Tk does; the
//! command finds its widget by its own name. `tui::pack` places widgets,
//! `tui::bind` keeps a script for a tag and a sequence, and `tui::focus`
//! and `tui::destroy` work as in Tk. `tui::winfo` answers questions of
//! the place and the tree.
//!
//! This stage has the test backend: `tui::update` lays out and draws into
//! a grid of cells, `tui::snapshot` gives its text or a picture in SVG,
//! `tui::send` feeds keys by their keysyms of Tk, and `tui::click` a
//! press of the mouse. So a script, its tests, and the pictures of the
//! docs give the same cells on each machine.
//!
//! An event goes to the bindings of its tags in the order of Tk: the
//! path of the widget, its class, the toplevel `.`, and `all`. The class
//! of a button has its own behavior (Return and space invoke it), and
//! `all` moves the focus with Tab and Shift-Tab. A script that ends with
//! `break` stops the tags after it.
//!
//! An option that only changes the look in Tk (a font, a relief, a
//! cursor) is accepted and has no effect; an option with no form in a
//! terminal, such as `-image`, is an error that names it.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("../interp/interp.zig");
const value = @import("../value.zig");
const expr = @import("../expr.zig");
const screen = @import("screen.zig");
const app_mod = @import("app.zig");
const lineedit = @import("lineedit.zig");
const Interp = interp.Interp;
const Value = value.Value;
const Error = interp.Error;
const Cmd = interp.Cmd;
const App = app_mod.App;
const Widget = app_mod.Widget;

const Binding = struct {
    tag: []u8,
    seq: Seq,
    /// The text of the sequence as the script gave it, for `bind TAG`.
    text: []u8,
    script: []u8,
};

const State = struct {
    app: App,
    bindings: std.ArrayList(Binding) = .empty,
    /// The input line of `ztcl::lineedit`.
    input: lineedit.Input = .{},
};

fn state(it: *Interp) Error!*State {
    if (it.tui_state) |p| return @ptrCast(@alignCast(p));
    const gpa = it.heap.backing;
    const s = try gpa.create(State);
    errdefer gpa.destroy(s);
    s.* = .{ .app = try App.init(gpa, 80, 24) };
    it.tui_state = s;
    return s;
}

/// Frees the state of `it`. `Interp.deinit` and `reset` call it.
pub fn closeAll(it: *Interp) void {
    const s: *State = @ptrCast(@alignCast(it.tui_state orelse return));
    const gpa = it.heap.backing;
    for (s.bindings.items) |b| freeBinding(gpa, b);
    s.bindings.deinit(gpa);
    s.input.deinit(it);
    s.app.deinit();
    gpa.destroy(s);
    it.tui_state = null;
}

fn freeBinding(gpa: std.mem.Allocator, b: Binding) void {
    gpa.free(b.tag);
    gpa.free(b.text);
    gpa.free(b.script);
}

pub fn register(it: *Interp) std.mem.Allocator.Error!void {
    const list = [_]struct { []const u8, interp.NativeFn }{
        .{ "tui::frame", makeFrame },
        .{ "tui::label", makeLabel },
        .{ "tui::button", makeButton },
        .{ "tui::pack", cmdPack },
        .{ "tui::bind", cmdBind },
        .{ "tui::focus", cmdFocus },
        .{ "tui::destroy", cmdDestroy },
        .{ "tui::winfo", cmdWinfo },
        .{ "tui::update", cmdUpdate },
        .{ "tui::snapshot", cmdSnapshot },
        .{ "tui::send", cmdSend },
        .{ "tui::click", cmdClick },
        .{ "tui::configure", cmdConfigure },
    };
    for (list) |e| try it.register(e[0], e[1]);
    if (comptime lineedit.supported) try it.register("ztcl::lineedit", cmdLineedit);
}

fn cmdLineedit(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    return lineedit.run(it, argv, &(try state(it)).input);
}

// ---- Errors ----

fn badPath(it: *Interp, path: []const u8) Error {
    return it.failCode(try std.fmt.allocPrint(it.alloc(), "TK LOOKUP WINDOW {s}", .{path}), "bad window path name \"{s}\"", .{path});
}

fn widgetOf(it: *Interp, s: *State, v: Value) Error!*Widget {
    const path = try it.str(v);
    return s.app.find(path) orelse badPath(it, path);
}

fn mem(it: *Interp, e: anyerror) Error {
    return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.TooMany => it.failCode("ZTCL TUI LIMIT", "too many widgets: the most is {d}", .{app_mod.max_widgets}),
        error.TooLong => it.failCode("ZTCL TUI LIMIT", "a text of an option is longer than {d} bytes", .{app_mod.max_text}),
        else => it.fail("{s}", .{@errorName(e)}),
    };
}

// ---- Options ----

/// The options that only change the look in Tk: accepted, and with no
/// effect in a terminal.
const look_only = [_][]const u8{
    "-font",           "-relief",              "-cursor",           "-highlightthickness",
    "-highlightcolor", "-highlightbackground", "-activebackground", "-activeforeground",
    "-justify",        "-wraplength",          "-takefocus",        "-disabledforeground",
    "-overrelief",     "-default",             "-repeatdelay",      "-repeatinterval",
    "-compound",       "-underline",           "-class",            "-colormap",
    "-container",      "-visual",              "-bd",               "-ipadx",
    "-ipady",
};

/// The options that have no form in a terminal.
const no_form = [_][]const u8{ "-image", "-bitmap", "-selectimage", "-tristateimage" };

fn kindName(w: *const Widget) []const u8 {
    return @tagName(w.kind);
}

fn configureOne(it: *Interp, s: *State, w: *Widget, opt: []const u8, v: Value) Error!void {
    const app = &s.app;
    const eq = std.mem.eql;
    const text = try it.str(v);
    if (eq(u8, opt, "-text") and w.kind != .frame) {
        app.setText(&w.text, text) catch |e| return mem(it, e);
    } else if (eq(u8, opt, "-textvariable") and w.kind != .frame) {
        app.setText(&w.textvariable, text) catch |e| return mem(it, e);
    } else if (eq(u8, opt, "-command") and w.kind == .button) {
        app.setText(&w.command, text) catch |e| return mem(it, e);
    } else if (eq(u8, opt, "-width")) {
        w.width = try size(it, v);
    } else if (eq(u8, opt, "-height")) {
        w.height = try size(it, v);
    } else if (eq(u8, opt, "-borderwidth") and w.kind == .frame) {
        w.border = @min(try size(it, v), 1);
    } else if (eq(u8, opt, "-padx")) {
        w.padx = try pixels(it, v, 8);
    } else if (eq(u8, opt, "-pady")) {
        w.pady = try pixels(it, v, 16);
    } else if (eq(u8, opt, "-anchor") and w.kind != .frame) {
        w.anchor = app_mod.parseAnchor(text) orelse return it.failCode("TK VALUE ANCHOR", "bad anchor \"{s}\": must be n, ne, e, se, s, sw, w, nw, or center", .{text});
    } else if (eq(u8, opt, "-state") and w.kind == .button) {
        w.state = if (eq(u8, text, "normal") or eq(u8, text, "active")) .normal else if (eq(u8, text, "disabled")) .disabled else return it.failCode("TCL LOOKUP INDEX state", "bad state \"{s}\": must be active, disabled, or normal", .{text});
        if (w.state == .disabled and app.focus == w) app.focus = null;
    } else if (eq(u8, opt, "-foreground") or eq(u8, opt, "-fg")) {
        w.fg = try color(it, text);
    } else if (eq(u8, opt, "-background") or eq(u8, opt, "-bg")) {
        w.bg = try color(it, text);
    } else if (eq(u8, opt, "-style")) {
        w.bold = false;
        w.dim = false;
        w.reverse = false;
        for (try it.list(v)) |x| {
            const k = try it.str(x);
            if (eq(u8, k, "bold")) w.bold = true else if (eq(u8, k, "dim")) w.dim = true else if (eq(u8, k, "reverse")) w.reverse = true else if (!eq(u8, k, "normal")) return it.failCode("TCL LOOKUP INDEX style", "bad style \"{s}\": must be bold, dim, normal, or reverse", .{k});
        }
    } else {
        for (no_form) |n| if (eq(u8, opt, n)) {
            return it.failCode(try std.fmt.allocPrint(it.alloc(), "ZTCL TUI SUBSET {s}", .{opt}), "tui: the option {s} of {s} is not in the terminal subset", .{ opt, kindName(w) });
        };
        for (look_only) |n| if (eq(u8, opt, n)) return;
        // -borderwidth of a label or a button is a look of Tk too.
        if (eq(u8, opt, "-borderwidth")) return;
        return it.failCode(try std.fmt.allocPrint(it.alloc(), "TK LOOKUP OPTION {s}", .{opt}), "unknown option \"{s}\"", .{opt});
    }
}

fn size(it: *Interp, v: Value) Error!u16 {
    const n = try it.int(v);
    if (n < 0 or n > app_mod.max_side) return it.failCode("ZTCL TUI VALUE", "bad size \"{s}\": must be 0 to {d} cells", .{ try it.str(v), app_mod.max_side });
    return @intCast(n);
}

/// A distance of Tk in pixels, in cells of `per` pixels; a value with
/// `c` at the end is in cells.
fn pixels(it: *Interp, v: Value, per: u16) Error!u16 {
    const t = try it.str(v);
    if (t.len > 1 and t[t.len - 1] == 'c') {
        const n = std.fmt.parseInt(u16, t[0 .. t.len - 1], 10) catch return it.failCode("ZTCL TUI VALUE", "bad distance \"{s}\"", .{t});
        return @min(n, app_mod.max_side);
    }
    const n = try it.int(v);
    if (n < 0) return it.failCode("ZTCL TUI VALUE", "bad distance \"{s}\"", .{t});
    return @intCast(@min(@divTrunc(n + per / 2, per), app_mod.max_side));
}

fn color(it: *Interp, t: []const u8) Error!?u24 {
    if (t.len == 0) return null;
    return app_mod.parseColor(t) orelse it.failCode("TK LOOKUP COLOR", "unknown color name \"{s}\"", .{t});
}

fn cget(it: *Interp, w: *const Widget, opt: []const u8) Error!Value {
    const eq = std.mem.eql;
    const a = it.alloc();
    if (eq(u8, opt, "-text")) return .{ .str = try a.dupe(u8, w.text) };
    if (eq(u8, opt, "-textvariable")) return .{ .str = try a.dupe(u8, w.textvariable) };
    if (eq(u8, opt, "-command")) return .{ .str = try a.dupe(u8, w.command) };
    if (eq(u8, opt, "-width")) return .{ .int = w.width };
    if (eq(u8, opt, "-height")) return .{ .int = w.height };
    if (eq(u8, opt, "-borderwidth")) return .{ .int = w.border };
    if (eq(u8, opt, "-padx")) return .{ .int = w.padx };
    if (eq(u8, opt, "-pady")) return .{ .int = w.pady };
    if (eq(u8, opt, "-anchor")) return .{ .str = @tagName(w.anchor) };
    if (eq(u8, opt, "-state")) return .{ .str = @tagName(w.state) };
    if (eq(u8, opt, "-foreground") or eq(u8, opt, "-fg")) return colorValue(a, w.fg);
    if (eq(u8, opt, "-background") or eq(u8, opt, "-bg")) return colorValue(a, w.bg);
    if (eq(u8, opt, "-style")) {
        var parts: [3]Value = undefined;
        var n: usize = 0;
        if (w.bold) parts[n] = .{ .str = "bold" };
        n += @intFromBool(w.bold);
        if (w.dim) parts[n] = .{ .str = "dim" };
        n += @intFromBool(w.dim);
        if (w.reverse) parts[n] = .{ .str = "reverse" };
        n += @intFromBool(w.reverse);
        return value.newList(a, parts[0..n]);
    }
    for (look_only) |n| if (eq(u8, opt, n)) return .{ .str = "" };
    return it.failCode(try std.fmt.allocPrint(a, "TK LOOKUP OPTION {s}", .{opt}), "unknown option \"{s}\"", .{opt});
}

fn colorValue(a: std.mem.Allocator, c: ?u24) Error!Value {
    const v = c orelse return .{ .str = "" };
    return .{ .str = try std.fmt.allocPrint(a, "#{x:0>6}", .{v}) };
}

// ---- Widgets ----

fn makeFrame(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    return make(it, argv, .frame, "tui::frame pathName ?-option value ...?");
}

fn makeLabel(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    return make(it, argv, .label, "tui::label pathName ?-option value ...?");
}

fn makeButton(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    return make(it, argv, .button, "tui::button pathName ?-option value ...?");
}

fn make(it: *Interp, argv: []const Value, kind: app_mod.Kind, comptime usage: []const u8) Error!Value {
    if (argv.len < 2 or argv.len % 2 != 0) return it.wrongArgs(usage);
    const s = try state(it);
    const path = try it.str(argv[1]);
    if (path.len < 2 or path[0] != '.' or path[path.len - 1] == '.' or std.mem.indexOf(u8, path, "..") != null)
        return badPath(it, path);
    const parent_path = App.parentPath(path).?;
    const parent = s.app.find(parent_path) orelse return badPath(it, parent_path);
    if (parent.kind != .frame) return it.failCode("ZTCL TUI VALUE", "the parent {s} of {s} is no frame", .{ parent_path, path });
    if (s.app.find(path) != null) {
        return it.failCode("TK LOOKUP WINDOW", "window name \"{s}\" already exists in parent", .{path[parent_path.len + @intFromBool(parent_path.len > 1) ..]});
    }
    const w = s.app.create(path, kind, parent) catch |e| return mem(it, e);
    var i: usize = 2;
    while (i < argv.len) : (i += 2) {
        configureOne(it, s, w, try it.str(argv[i]), argv[i + 1]) catch |e| {
            const gone = s.app.destroy(it.alloc(), w) catch &.{};
            _ = gone;
            return e;
        };
    }
    // The command of the widget, with its path as its name.
    const name = try it.alloc().dupe(u8, path);
    const c = try it.alloc().create(interp.Command);
    c.* = .{ .name = name, .impl = .{ .native = widgetCmd } };
    try it.commands.put(it.alloc(), name, c);
    it.epoch += 1;
    return .{ .str = name };
}

fn widgetCmd(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    const s = try state(it);
    const path = try it.str(argv[0]);
    const w = s.app.find(path) orelse return badPath(it, path);
    if (argv.len < 2) return it.fail("wrong # args: should be \"{s} option ?arg ...?\"", .{path});
    const sub = try it.str(argv[1]);
    const eq = std.mem.eql;
    if (eq(u8, sub, "configure")) {
        if (argv.len == 2) {
            var items: std.ArrayList(Value) = .empty;
            for ([_][]const u8{ "-text", "-textvariable", "-command", "-width", "-height", "-padx", "-pady", "-anchor", "-state", "-foreground", "-background", "-style" }) |o| {
                const v = cget(it, w, o) catch continue;
                try items.append(it.alloc(), try spec(it, o, v));
            }
            return value.newList(it.alloc(), items.items);
        }
        if (argv.len == 3) return spec(it, try it.str(argv[2]), try cget(it, w, try it.str(argv[2])));
        if (argv.len % 2 != 0) return it.fail("value for \"{s}\" missing", .{try it.str(argv[argv.len - 1])});
        var i: usize = 2;
        while (i < argv.len) : (i += 2) try configureOne(it, s, w, try it.str(argv[i]), argv[i + 1]);
        return Value.empty;
    }
    if (eq(u8, sub, "cget")) {
        if (argv.len != 3) return it.fail("wrong # args: should be \"{s} cget option\"", .{path});
        return cget(it, w, try it.str(argv[2]));
    }
    if (eq(u8, sub, "invoke") and w.kind == .button) {
        if (argv.len != 2) return it.fail("wrong # args: should be \"{s} invoke\"", .{path});
        return invoke(it, w);
    }
    if (eq(u8, sub, "flash") and w.kind == .button) return Value.empty;
    const subs = if (w.kind == .button) "cget, configure, flash, or invoke" else "cget or configure";
    return it.failCode(try std.fmt.allocPrint(it.alloc(), "TCL LOOKUP INDEX option {s}", .{sub}), "bad option \"{s}\": must be {s}", .{ sub, subs });
}

/// The list of `configure -option` of Tk: the name, the database name,
/// the class, the default, and the value.
fn spec(it: *Interp, opt: []const u8, v: Value) Error!Value {
    const a = it.alloc();
    const base = opt[1..];
    const class = try a.dupe(u8, base);
    if (class.len > 0) class[0] = std.ascii.toUpper(class[0]);
    const items = [_]Value{ .{ .str = opt }, .{ .str = base }, .{ .str = class }, Value.empty, v };
    return value.newList(a, &items);
}

fn invoke(it: *Interp, w: *Widget) Error!Value {
    if (w.state == .disabled or w.command.len == 0) return Value.empty;
    const script = try it.alloc().dupe(u8, w.command);
    return it.eval(script);
}

// ---- pack ----

fn cmdPack(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("tui::pack option arg ?arg ...?");
    const s = try state(it);
    const first = try it.str(argv[1]);
    const eq = std.mem.eql;
    if (eq(u8, first, "forget")) {
        for (argv[2..]) |v| (try widgetOf(it, s, v)).pack = null;
        return Value.empty;
    }
    if (eq(u8, first, "info")) {
        if (argv.len != 3) return it.wrongArgs("tui::pack info window");
        const w = try widgetOf(it, s, argv[2]);
        const p = w.pack orelse return it.fail("window \"{s}\" isn't packed", .{w.path});
        const a = it.alloc();
        const fill = if (p.fill_x and p.fill_y) "both" else if (p.fill_x) "x" else if (p.fill_y) "y" else "none";
        const items = [_]Value{
            .{ .str = "-in" },     .{ .str = try a.dupe(u8, w.parent.?.path) },
            .{ .str = "-anchor" }, .{ .str = @tagName(p.anchor) },
            .{ .str = "-expand" }, .{ .int = @intFromBool(p.expand) },
            .{ .str = "-fill" },   .{ .str = fill },
            .{ .str = "-padx" },   .{ .int = p.padx },
            .{ .str = "-pady" },   .{ .int = p.pady },
            .{ .str = "-side" },   .{ .str = @tagName(p.side) },
        };
        return value.newList(a, &items);
    }
    if (eq(u8, first, "slaves") or eq(u8, first, "content")) {
        if (argv.len != 3) return it.wrongArgs("tui::pack slaves window");
        const parent = try widgetOf(it, s, argv[2]);
        var items: std.ArrayList(Value) = .empty;
        var list: [256]*Widget = undefined;
        var n: usize = 0;
        for (s.app.widgets.items) |w| if (w.parent == parent and w.pack != null and n < list.len) {
            list[n] = w;
            n += 1;
        };
        const S = struct {
            fn less(_: void, x: *Widget, y: *Widget) bool {
                return x.pack.?.seq < y.pack.?.seq;
            }
        };
        std.mem.sort(*Widget, list[0..n], {}, S.less);
        for (list[0..n]) |w| try items.append(it.alloc(), .{ .str = try it.alloc().dupe(u8, w.path) });
        return value.newList(it.alloc(), items.items);
    }
    // `pack configure PATH ...` and `pack PATH ...`: the paths, then the
    // options.
    var i: usize = if (eq(u8, first, "configure")) 2 else 1;
    var widgets: std.ArrayList(*Widget) = .empty;
    while (i < argv.len) : (i += 1) {
        const t = try it.str(argv[i]);
        if (t.len > 0 and t[0] == '-') break;
        try widgets.append(it.alloc(), try widgetOf(it, s, argv[i]));
    }
    if (widgets.items.len == 0) return it.wrongArgs("tui::pack window ?window ...? ?-option value ...?");
    if ((argv.len - i) % 2 != 0) return it.fail("extra option \"{s}\" (option with no value?)", .{try it.str(argv[argv.len - 1])});
    var p: app_mod.Pack = .{};
    while (i < argv.len) : (i += 2) {
        const opt = try it.str(argv[i]);
        const v = argv[i + 1];
        const t = try it.str(v);
        if (eq(u8, opt, "-side")) {
            p.side = std.meta.stringToEnum(app_mod.Side, t) orelse return it.failCode("TCL LOOKUP INDEX side", "bad side \"{s}\": must be top, bottom, left, or right", .{t});
        } else if (eq(u8, opt, "-fill")) {
            if (eq(u8, t, "none")) {
                p.fill_x = false;
                p.fill_y = false;
            } else if (eq(u8, t, "x")) {
                p.fill_x = true;
            } else if (eq(u8, t, "y")) {
                p.fill_y = true;
            } else if (eq(u8, t, "both")) {
                p.fill_x = true;
                p.fill_y = true;
            } else return it.failCode("TCL LOOKUP INDEX fill", "bad fill style \"{s}\": must be none, x, y, or both", .{t});
        } else if (eq(u8, opt, "-expand")) {
            p.expand = try expr.truthy(it, v);
        } else if (eq(u8, opt, "-anchor")) {
            p.anchor = app_mod.parseAnchor(t) orelse return it.failCode("TK VALUE ANCHOR", "bad anchor \"{s}\": must be n, ne, e, se, s, sw, w, nw, or center", .{t});
        } else if (eq(u8, opt, "-padx")) {
            p.padx = try pixels(it, v, 8);
        } else if (eq(u8, opt, "-pady")) {
            p.pady = try pixels(it, v, 16);
        } else if (eq(u8, opt, "-ipadx") or eq(u8, opt, "-ipady")) {
            // A look of Tk: the inside of a widget has no pixels here.
        } else {
            return it.failCode(try std.fmt.allocPrint(it.alloc(), "TK LOOKUP OPTION {s}", .{opt}), "bad option \"{s}\": must be -after, -anchor, -before, -expand, -fill, -in, -ipadx, -ipady, -padx, -pady, or -side", .{opt});
        }
    }
    for (widgets.items) |w| {
        if (w == s.app.root()) return it.fail("can't pack \".\": it's a top-level window", .{});
        s.app.pack(w, p);
    }
    return Value.empty;
}

// ---- Events ----

/// A sequence of `bind`: a key or a button, with modifiers.
const Seq = struct {
    kind: enum { key, button } = .key,
    ctrl: bool = false,
    shift: bool = false,
    alt: bool = false,
    /// The keysym or the button number; empty for any.
    detail: [24]u8 = undefined,
    detail_len: u8 = 0,

    fn detailText(q: *const Seq) []const u8 {
        return q.detail[0..q.detail_len];
    }

    fn matches(q: *const Seq, e: *const Event) bool {
        if (q.kind != e.kind or q.ctrl != e.ctrl or q.alt != e.alt) return false;
        // Shift is part of a keysym of a letter; a sequence with Shift
        // asks for it, and a sequence with none takes both.
        if (q.shift and !e.shift) return false;
        if (q.detail_len == 0) return true;
        return std.mem.eql(u8, q.detailText(), e.detailText());
    }
};

/// Reads a sequence of Tk: `<Key>`, `<KeyPress-a>`, `<a>`, `a`,
/// `<Return>`, `<Control-c>`, `<Shift-Tab>`, `<Button-1>`, `<1>`.
fn parseSeq(t: []const u8) ?Seq {
    var q: Seq = .{};
    if (t.len == 0) return null;
    if (t[0] != '<') {
        // A bare character is a press of that key.
        if (std.unicode.utf8CountCodepoints(t) catch 2 != 1) return null;
        q.detail_len = @intCast(t.len);
        @memcpy(q.detail[0..t.len], t);
        return q;
    }
    if (t.len < 3 or t[t.len - 1] != '>') return null;
    var parts = std.mem.splitScalar(u8, t[1 .. t.len - 1], '-');
    var detail: ?[]const u8 = null;
    var typed = false;
    while (parts.next()) |raw| {
        const p = raw;
        if (p.len == 0) return null;
        if (std.mem.eql(u8, p, "Control")) q.ctrl = true else if (std.mem.eql(u8, p, "Shift")) q.shift = true else if (std.mem.eql(u8, p, "Alt") or std.mem.eql(u8, p, "Meta")) q.alt = true else if (std.mem.eql(u8, p, "Key") or std.mem.eql(u8, p, "KeyPress")) {
            q.kind = .key;
            typed = true;
        } else if (std.mem.eql(u8, p, "Button") or std.mem.eql(u8, p, "ButtonPress")) {
            q.kind = .button;
            typed = true;
        } else if (detail == null) {
            detail = p;
        } else return null;
    }
    if (detail) |d| {
        // `<1>` is a button; a digit after `Key` is a key.
        if (!typed and d.len == 1 and d[0] >= '1' and d[0] <= '5') q.kind = .button;
        if (d.len > q.detail.len) return null;
        @memcpy(q.detail[0..d.len], d);
        q.detail_len = @intCast(d.len);
    } else if (!typed) return null;
    return q;
}

const Event = struct {
    kind: @TypeOf(@as(Seq, .{}).kind) = .key,
    ctrl: bool = false,
    shift: bool = false,
    alt: bool = false,
    detail: [24]u8 = undefined,
    detail_len: u8 = 0,
    /// The character of a key, for %A.
    char: []const u8 = "",
    /// The cell of a button, in the widget.
    x: u16 = 0,
    y: u16 = 0,

    fn detailText(e: *const Event) []const u8 {
        return e.detail[0..e.detail_len];
    }
};

/// A key of `tui::send`: a keysym of Tk, with `Control-`, `Shift-`, or
/// `Alt-` before it.
fn keyEvent(t: []const u8) ?Event {
    var e: Event = .{};
    var rest = t;
    while (true) {
        if (std.mem.startsWith(u8, rest, "Control-")) {
            e.ctrl = true;
            rest = rest["Control-".len..];
        } else if (std.mem.startsWith(u8, rest, "Shift-")) {
            e.shift = true;
            rest = rest["Shift-".len..];
        } else if (std.mem.startsWith(u8, rest, "Alt-")) {
            e.alt = true;
            rest = rest["Alt-".len..];
        } else break;
    }
    if (rest.len == 0 or rest.len > e.detail.len) return null;
    @memcpy(e.detail[0..rest.len], rest);
    e.detail_len = @intCast(rest.len);
    if (std.unicode.utf8CountCodepoints(rest) catch 2 == 1) {
        e.char = rest;
        if (rest.len == 1 and std.ascii.isUpper(rest[0])) e.shift = true;
    } else if (std.mem.eql(u8, rest, "space")) e.char = " ";
    return e;
}

/// The script with its % fields of Tk: %W, %K, %A, %x, %y, %%.
fn percents(it: *Interp, script: []const u8, w: *const Widget, e: *const Event) Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    const a = it.alloc();
    var i: usize = 0;
    while (i < script.len) : (i += 1) {
        if (script[i] != '%' or i + 1 == script.len) {
            try out.append(a, script[i]);
            continue;
        }
        i += 1;
        switch (script[i]) {
            'W' => try out.appendSlice(a, w.path),
            'K' => try out.appendSlice(a, e.detailText()),
            'A' => try quote(a, &out, e.char),
            'x' => try out.print(a, "{d}", .{e.x}),
            'y' => try out.print(a, "{d}", .{e.y}),
            '%' => try out.append(a, '%'),
            else => {
                try out.append(a, '%');
                try out.append(a, script[i]);
            },
        }
    }
    return out.items;
}

/// `t` as one word of a script.
fn quote(a: std.mem.Allocator, out: *std.ArrayList(u8), t: []const u8) Error!void {
    if (t.len == 0) return out.appendSlice(a, "{}");
    for (t) |c| {
        if (!std.ascii.isAlphanumeric(c) and c < 0x80) try out.append(a, '\\');
        try out.append(a, c);
    }
}

/// Gives `e` at widget `w` to the bindings of its tags, and to the
/// behavior of the class of `w` and of `all`.
fn dispatch(it: *Interp, s: *State, w: *Widget, e: *const Event) Error!void {
    const tags = [_][]const u8{ w.path, w.className(), ".", "all" };
    for (tags, 0..) |tag, k| {
        if (k == 2 and std.mem.eql(u8, w.path, ".")) continue;
        if (try runTag(it, s, tag, w, e)) return;
        // The behavior of the class, after the bindings of the class.
        if (k == 1 and w.kind == .button and w.state == .normal) {
            const d = e.detailText();
            const press = e.kind == .key and !e.ctrl and (std.mem.eql(u8, d, "Return") or std.mem.eql(u8, d, "space"));
            const click = e.kind == .button and std.mem.eql(u8, d, "1");
            if (press or click) _ = try invoke(it, w);
        }
    }
    // The behavior of `all`: the focus moves with Tab and Shift-Tab.
    if (e.kind == .key and std.mem.eql(u8, e.detailText(), "Tab") and !e.ctrl) s.app.focusNext(e.shift);
}

/// Runs the binding of `tag` that matches `e`; gives true after `break`.
fn runTag(it: *Interp, s: *State, tag: []const u8, w: *const Widget, e: *const Event) Error!bool {
    // The most exact sequence wins: one with a detail before one with none.
    var best: ?usize = null;
    for (s.bindings.items, 0..) |b, i| {
        if (!std.mem.eql(u8, b.tag, tag) or !b.seq.matches(e)) continue;
        if (best == null or (b.seq.detail_len > 0 and s.bindings.items[best.?].seq.detail_len == 0)) best = i;
    }
    const i = best orelse return false;
    const script = try percents(it, s.bindings.items[i].script, w, e);
    // A compiled script keeps its code: `break` and `continue` come back
    // here, where `eval` of the top level turns them into errors.
    const compiled = try it.compile(script);
    _ = it.evalScript(compiled) catch |err| switch (err) {
        error.TclBreak => return true,
        error.TclContinue => return false,
        else => return err,
    };
    return false;
}

fn cmdBind(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2 or argv.len > 4) return it.wrongArgs("tui::bind tag ?sequence? ?script?");
    const s = try state(it);
    const gpa = it.heap.backing;
    const tag = try it.str(argv[1]);
    if (argv.len == 2) {
        var items: std.ArrayList(Value) = .empty;
        for (s.bindings.items) |b| if (std.mem.eql(u8, b.tag, tag)) try items.append(it.alloc(), .{ .str = try it.alloc().dupe(u8, b.text) });
        return value.newList(it.alloc(), items.items);
    }
    const seq_text = try it.str(argv[2]);
    const seq = parseSeq(seq_text) orelse return it.failCode("TK EVENT", "bad event type or keysym \"{s}\"", .{seq_text});
    var found: ?usize = null;
    for (s.bindings.items, 0..) |b, i| if (std.mem.eql(u8, b.tag, tag) and std.mem.eql(u8, b.text, seq_text)) {
        found = i;
    };
    if (argv.len == 3) {
        const i = found orelse return Value.empty;
        return .{ .str = try it.alloc().dupe(u8, s.bindings.items[i].script) };
    }
    const script = try it.str(argv[3]);
    if (script.len > app_mod.max_text) return mem(it, error.TooLong);
    if (script.len == 0) {
        if (found) |i| freeBinding(gpa, s.bindings.orderedRemove(i));
        return Value.empty;
    }
    if (found) |i| {
        const b = &s.bindings.items[i];
        // A script with `+` at the start adds to the one there.
        const text = if (script[0] == '+') try std.fmt.allocPrint(gpa, "{s}\n{s}", .{ b.script, script[1..] }) else try gpa.dupe(u8, script);
        gpa.free(b.script);
        b.script = text;
        return Value.empty;
    }
    const b: Binding = .{
        .tag = try gpa.dupe(u8, tag),
        .seq = seq,
        .text = try gpa.dupe(u8, seq_text),
        .script = try gpa.dupe(u8, if (script[0] == '+') script[1..] else script),
    };
    try s.bindings.append(gpa, b);
    return Value.empty;
}

fn cmdFocus(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len > 2) return it.wrongArgs("tui::focus ?window?");
    const s = try state(it);
    if (argv.len == 1) {
        const f = s.app.focus orelse return Value.empty;
        return .{ .str = try it.alloc().dupe(u8, f.path) };
    }
    const w = try widgetOf(it, s, argv[1]);
    s.app.focus = w;
    return Value.empty;
}

fn cmdDestroy(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    const s = try state(it);
    for (argv[1..]) |v| {
        const path = try it.str(v);
        const w = s.app.find(path) orelse continue;
        const gone = try s.app.destroy(it.alloc(), w);
        for (gone) |p| {
            if (!std.mem.eql(u8, p, ".")) _ = it.commands.remove(p);
            // The bindings of a destroyed widget go too.
            var i: usize = 0;
            while (i < s.bindings.items.len) {
                if (std.mem.eql(u8, s.bindings.items[i].tag, p)) freeBinding(it.heap.backing, s.bindings.orderedRemove(i)) else i += 1;
            }
        }
        it.epoch += 1;
        // Destroying `.` leaves an empty root.
        if (std.mem.eql(u8, path, ".")) {
            const top = s.app.create(".", .frame, null) catch |e| return mem(it, e);
            std.mem.swap(*Widget, &s.app.widgets.items[0], &s.app.widgets.items[s.app.widgets.items.len - 1]);
            _ = top;
        }
    }
    return Value.empty;
}

fn cmdWinfo(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 3) return it.wrongArgs("tui::winfo option window");
    const s = try state(it);
    const sub = try it.str(argv[1]);
    const path = try it.str(argv[2]);
    const eq = std.mem.eql;
    const a = it.alloc();
    if (eq(u8, sub, "exists")) return .{ .int = @intFromBool(s.app.find(path) != null) };
    const w = s.app.find(path) orelse return badPath(it, path);
    s.app.layout();
    if (eq(u8, sub, "children")) {
        var items: std.ArrayList(Value) = .empty;
        for (s.app.widgets.items) |x| if (x.parent == w) try items.append(a, .{ .str = try a.dupe(u8, x.path) });
        return value.newList(a, items.items);
    }
    if (eq(u8, sub, "class")) return .{ .str = w.className() };
    if (eq(u8, sub, "ismapped")) return .{ .int = @intFromBool(s.app.isMapped(w)) };
    if (eq(u8, sub, "geometry")) return .{ .str = try std.fmt.allocPrint(a, "{d}x{d}+{d}+{d}", .{ w.rect.w, w.rect.h, w.rect.x, w.rect.y }) };
    if (eq(u8, sub, "width")) return .{ .int = w.rect.w };
    if (eq(u8, sub, "height")) return .{ .int = w.rect.h };
    if (eq(u8, sub, "x")) return .{ .int = w.rect.x };
    if (eq(u8, sub, "y")) return .{ .int = w.rect.y };
    if (eq(u8, sub, "parent")) return .{ .str = if (w.parent) |p| try a.dupe(u8, p.path) else "" };
    return it.failCode(try std.fmt.allocPrint(a, "TCL LOOKUP INDEX option {s}", .{sub}), "bad option \"{s}\": must be children, class, exists, geometry, height, ismapped, parent, width, x, or y", .{sub});
}

/// Reads each `-textvariable`, lays out, and draws.
fn refresh(it: *Interp, s: *State) Error!void {
    for (s.app.widgets.items) |w| {
        if (w.textvariable.len == 0) continue;
        const full = if (std.mem.startsWith(u8, w.textvariable, "::")) w.textvariable else try std.fmt.allocPrint(it.alloc(), "::{s}", .{w.textvariable});
        const v = it.getVar(full) catch Value.empty;
        s.app.setText(&w.shown, try it.str(v)) catch |e| return mem(it, e);
    }
    s.app.draw();
}

fn cmdUpdate(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 1) return it.wrongArgs("tui::update");
    try refresh(it, try state(it));
    return Value.empty;
}

fn cmdSnapshot(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    const s = try state(it);
    var svg = false;
    var theme: screen.Theme = screen.Theme.dark;
    var app_theme: app_mod.Theme = app_mod.Theme.dark;
    var i: usize = 1;
    while (i < argv.len) : (i += 1) {
        const o = try it.str(argv[i]);
        if (std.mem.eql(u8, o, "-text")) {
            svg = false;
        } else if (std.mem.eql(u8, o, "-svg")) {
            svg = true;
        } else if (std.mem.eql(u8, o, "-theme") and i + 1 < argv.len) {
            i += 1;
            const t = try it.str(argv[i]);
            if (std.mem.eql(u8, t, "light")) {
                theme = screen.Theme.light;
                app_theme = app_mod.Theme.light;
            } else if (!std.mem.eql(u8, t, "dark")) return it.failCode("TCL LOOKUP INDEX theme", "bad theme \"{s}\": must be dark or light", .{t});
        } else return it.wrongArgs("tui::snapshot ?-text|-svg? ?-theme dark|light?");
    }
    const saved = s.app.theme;
    s.app.theme = app_theme;
    defer s.app.theme = saved;
    try refresh(it, s);
    var out: std.Io.Writer.Allocating = .init(it.alloc());
    if (svg) s.app.screen.svg(&out.writer, theme) catch return error.OutOfMemory else s.app.screen.plain(&out.writer, false) catch return error.OutOfMemory;
    return .{ .str = out.written() };
}

fn cmdSend(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("tui::send keys");
    const s = try state(it);
    for (try it.list(argv[1])) |kv| {
        const t = try it.str(kv);
        const e = keyEvent(t) orelse return it.failCode("TK EVENT", "bad keysym \"{s}\"", .{t});
        try refresh(it, s);
        const target = s.app.focus orelse s.app.root();
        try dispatch(it, s, target, &e);
    }
    return Value.empty;
}

fn cmdClick(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 3 or argv.len > 4) return it.wrongArgs("tui::click x y ?button?");
    const s = try state(it);
    const x = try size(it, argv[1]);
    const y = try size(it, argv[2]);
    const b: i64 = if (argv.len == 4) try it.int(argv[3]) else 1;
    if (b < 1 or b > 5) return it.failCode("ZTCL TUI VALUE", "bad button \"{d}\": must be 1 to 5", .{b});
    try refresh(it, s);
    const w = s.app.at(x, y) orelse s.app.root();
    if (w.takesFocus()) s.app.focus = w;
    var e: Event = .{ .kind = .button, .x = x -| w.rect.x, .y = y -| w.rect.y };
    e.detail[0] = '0' + @as(u8, @intCast(b));
    e.detail_len = 1;
    try dispatch(it, s, w, &e);
    return Value.empty;
}

fn cmdConfigure(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    const s = try state(it);
    if (argv.len == 1) {
        const items = [_]Value{ .{ .str = "-size" }, try value.newList(it.alloc(), &.{ .{ .int = s.app.screen.w }, .{ .int = s.app.screen.h } }) };
        return value.newList(it.alloc(), &items);
    }
    if (argv.len % 2 != 1) return it.wrongArgs("tui::configure ?-size {{cols rows}}?");
    var i: usize = 1;
    while (i < argv.len) : (i += 2) {
        const o = try it.str(argv[i]);
        if (!std.mem.eql(u8, o, "-size")) return it.failCode(try std.fmt.allocPrint(it.alloc(), "TK LOOKUP OPTION {s}", .{o}), "unknown option \"{s}\": must be -size", .{o});
        const l = try it.list(argv[i + 1]);
        if (l.len != 2) return it.failCode("ZTCL TUI VALUE", "bad size \"{s}\": must be a list of the columns and the rows", .{try it.str(argv[i + 1])});
        const w = try size(it, l[0]);
        const h = try size(it, l[1]);
        if (w == 0 or h == 0) return it.failCode("ZTCL TUI VALUE", "bad size \"{s}\": must be 1 to {d} cells", .{ try it.str(argv[i + 1]), app_mod.max_side });
        s.app.screen.resize(w, h) catch return error.OutOfMemory;
    }
    return Value.empty;
}
