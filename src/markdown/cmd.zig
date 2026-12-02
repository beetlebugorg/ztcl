//! The module ztcl::markdown: the commands `html`, `events`, and `tree`
//! on the reader of markdown.zig (docs/modules/markdown.md).
//!
//! Each command reads its text in an arena on the counting allocator of
//! the interpreter, so a read counts in the memory limit, and frees the
//! arena at its end. The meter of the read gets the compute units that
//! the interpreter has left, and the units that the read spends come off
//! them. The nesting limit of a read is the nesting limit of scripts of
//! the interpreter (`max_nest`).
//!
//! `events` gives a flat list: `enter KIND START END ATTRS`, `exit KIND`,
//! `text START END ?BYTES?` (BYTES when the text is not the bytes of its
//! range), and `break START END soft|hard`. `tree` gives the same data
//! as nested lists: `KIND ATTRS START END CHILDREN` for a node, and the
//! form of `events` for a text or a break. The tree comes from the events
//! in one loop with a stack, with no recursion. A position is a character
//! index by default, as `string range` takes it. One scan of the text
//! finds whether it is ASCII: then the index is the byte offset. Else the
//! scan keeps a running count of the characters at each 64 bytes, and an
//! index counts the characters of at most 63 bytes from the mark before
//! it. `-positions bytes` gives the byte offsets of the UTF-8 text, and
//! `-positions lines` a list of the line and the column, both from 1,
//! where the column counts characters.
//!
//! The hooks of `html` (`-fence`, `-link`, `-heading`) are command
//! prefixes. Each call adds its words and runs in the interpreter with
//! its own compute units, and an error of a hook stops the read with
//! that error.
//!
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("../interp.zig");
const mods = @import("../modules.zig");
const value = @import("../value.zig");
const expr = @import("../expr.zig");
const markdown = @import("markdown.zig");
const Interp = interp.Interp;
const Value = value.Value;
const Error = interp.Error;
const Cmd = interp.Cmd;
const Allocator = std.mem.Allocator;

const modules_list = [_]mods.Module{.{
    .name = "ztcl::markdown",
    .version = "1.0",
    .install = install,
    .script =
    \\namespace eval ::ztcl::markdown {
    \\    namespace export html events tree
    \\    namespace ensemble create
    \\}
    ,
}};

pub const modules: []const mods.Module = &modules_list;

fn install(it: *Interp) Error!void {
    try it.register("ztcl::markdown::html", cmdHtml);
    try it.register("ztcl::markdown::events", cmdEvents);
    try it.register("ztcl::markdown::tree", cmdTree);
}

const usage_html = "ztcl::markdown html text ?-gfm value? ?-html escape|keep? ?-ids bool? ?-fence cmd? ?-link cmd? ?-heading cmd?";
const usage_events = "ztcl::markdown events text ?-gfm value? ?-positions chars|bytes|lines? ?-ids bool?";
const usage_tree = "ztcl::markdown tree text ?-gfm value? ?-positions chars|bytes|lines? ?-ids bool?";

const Positions = enum { chars, bytes, lines };

/// The bytes between two marks of the character count.
const mark_bytes = 64;

const Args = struct {
    opts: markdown.Options = .{},
    positions: Positions = .chars,
    fence: ?[]const Value = null,
    link: ?[]const Value = null,
    heading: ?[]const Value = null,
};

fn badOption(it: *Interp, name: []const u8, all: []const u8) Error {
    return it.failCode("TCL LOOKUP INDEX option", "bad option \"{s}\": must be {s}", .{ name, all });
}

fn parseArgs(it: *Interp, argv: []const Value, comptime usage: []const u8, html: bool) Error!Args {
    if (argv.len < 2 or argv.len % 2 != 0) return it.wrongArgs(usage);
    var r: Args = .{};
    const all = if (html) "-gfm, -html, -ids, -fence, -link, or -heading" else "-gfm, -positions, or -ids";
    var k: usize = 2;
    while (k < argv.len) : (k += 2) {
        const name = try it.str(argv[k]);
        const v = argv[k + 1];
        if (std.mem.eql(u8, name, "-gfm")) {
            r.opts.gfm = try parseGfm(it, v);
        } else if (std.mem.eql(u8, name, "-ids")) {
            r.opts.ids = try expr.truthy(it, v);
        } else if (html and std.mem.eql(u8, name, "-html")) {
            const s = try it.str(v);
            if (std.mem.eql(u8, s, "escape")) r.opts.html = .escape else if (std.mem.eql(u8, s, "keep")) r.opts.html = .keep else return it.failCode("TCL LOOKUP INDEX value", "bad value \"{s}\": must be escape or keep", .{s});
        } else if (html and std.mem.eql(u8, name, "-fence")) {
            r.fence = try prefix(it, v);
        } else if (html and std.mem.eql(u8, name, "-link")) {
            r.link = try prefix(it, v);
        } else if (html and std.mem.eql(u8, name, "-heading")) {
            r.heading = try prefix(it, v);
        } else if (!html and std.mem.eql(u8, name, "-positions")) {
            const s = try it.str(v);
            r.positions = std.meta.stringToEnum(Positions, s) orelse return it.failCode("TCL LOOKUP INDEX value", "bad value \"{s}\": must be chars, bytes, or lines", .{s});
        } else return badOption(it, name, all);
    }
    r.opts.max_nesting = it.max_nest;
    return r;
}

/// A command prefix, or null for an empty list.
fn prefix(it: *Interp, v: Value) Error!?[]const Value {
    const items = try it.list(v);
    if (items.len == 0) return null;
    return try it.alloc().dupe(Value, items);
}

/// `-gfm`: a boolean for each extension or none, or a list of the names
/// of the extensions to turn on.
fn parseGfm(it: *Interp, v: Value) Error!markdown.Gfm {
    const s = try it.str(v);
    if (std.mem.eql(u8, s, "1") or std.mem.eql(u8, s, "true") or std.mem.eql(u8, s, "yes") or std.mem.eql(u8, s, "on")) return .{};
    if (std.mem.eql(u8, s, "0") or std.mem.eql(u8, s, "false") or std.mem.eql(u8, s, "no") or std.mem.eql(u8, s, "off") or s.len == 0) return markdown.Gfm.none;
    var g = markdown.Gfm.none;
    for (try it.list(v)) |item| {
        const n = try it.str(item);
        if (std.mem.eql(u8, n, "table")) g.table = true else if (std.mem.eql(u8, n, "tasklist")) g.tasklist = true else if (std.mem.eql(u8, n, "strike")) g.strike = true else if (std.mem.eql(u8, n, "autolink")) g.autolink = true else if (std.mem.eql(u8, n, "tagfilter")) g.tagfilter = true else return it.failCode("TCL LOOKUP INDEX value", "bad extension \"{s}\": must be table, tasklist, strike, autolink, or tagfilter", .{n});
    }
    return g;
}

/// The events of `src` in `arena`, with the errors of the reader as the
/// errors of the interpreter.
fn read(it: *Interp, arena: Allocator, src: []const u8, opts: markdown.Options) Error![]markdown.Event {
    var meter: markdown.Meter = .{ .left = it.compute_limit };
    const ev = markdown.events(arena, src, opts, &meter) catch |e| {
        it.compute_limit -|= meter.used;
        return readError(it, e, opts);
    };
    it.compute_limit -|= meter.used;
    return ev;
}

fn readError(it: *Interp, e: anyerror, opts: markdown.Options) Error {
    return switch (e) {
        error.MarkdownNesting => it.failCode("ZTCL MARKDOWN NESTING", "markdown nesting is deeper than {d} levels", .{opts.max_nesting}),
        error.MarkdownCompute => {
            it.compute_limit = 0;
            return it.fail("compute limit reached", .{});
        },
        error.OutOfMemory => error.OutOfMemory,
        else => it.fail("markdown: {s}", .{@errorName(e)}),
    };
}

// ---- html ----

const HookCtx = struct {
    it: *Interp,
    args: *const Args,
    /// The error of a hook, for the command to give.
    err: ?Error = null,

    fn call(h: *HookCtx, words: []const Value) anyerror![]const u8 {
        const it = h.it;
        const r = it.callWords(words) catch |e| {
            h.err = e;
            return error.HookFailed;
        };
        return it.str(r) catch |e| {
            h.err = e;
            return error.HookFailed;
        };
    }

    fn withWords(h: *HookCtx, pre: []const Value, extra: []const Value) anyerror![]const u8 {
        const a = h.it.alloc();
        const words = try a.alloc(Value, pre.len + extra.len);
        @memcpy(words[0..pre.len], pre);
        @memcpy(words[pre.len..], extra);
        return h.call(words);
    }

    fn str(h: *HookCtx, s: []const u8) !Value {
        return .{ .str = try h.it.alloc().dupe(u8, s) };
    }

    fn fence(ctx: *anyopaque, info: []const u8, text: []const u8) anyerror!?[]const u8 {
        const h: *HookCtx = @ptrCast(@alignCast(ctx));
        const out = try h.withWords(h.args.fence.?, &.{ try h.str(info), try h.str(text) });
        return if (out.len == 0) null else out;
    }

    fn link(ctx: *anyopaque, url: []const u8) anyerror![]const u8 {
        const h: *HookCtx = @ptrCast(@alignCast(ctx));
        return h.withWords(h.args.link.?, &.{try h.str(url)});
    }

    fn heading(ctx: *anyopaque, level: u32, text: []const u8, id: []const u8) anyerror![]const u8 {
        const h: *HookCtx = @ptrCast(@alignCast(ctx));
        return h.withWords(h.args.heading.?, &.{ .{ .int = level }, try h.str(text), try h.str(id) });
    }
};

fn cmdHtml(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    const args = try parseArgs(it, argv, usage_html, true);
    var arena_state = std.heap.ArenaAllocator.init(it.heap.backing);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const ev = try read(it, arena, try it.str(argv[1]), args.opts);
    var hc: HookCtx = .{ .it = it, .args = &args };
    var hooks: ?markdown.html.Hooks = null;
    if (args.fence != null or args.link != null or args.heading != null) {
        hooks = .{
            .ctx = &hc,
            .fence = if (args.fence != null) HookCtx.fence else null,
            .link = if (args.link != null) HookCtx.link else null,
            .heading = if (args.heading != null) HookCtx.heading else null,
        };
    }
    var out: std.ArrayList(u8) = .empty;
    markdown.html.render(arena, &out, ev, args.opts, hooks) catch |e| {
        if (e == error.HookFailed) return hc.err.?;
        return readError(it, e, args.opts);
    };
    return .{ .str = try it.alloc().dupe(u8, out.items) };
}

// ---- events and tree ----

const kind_names = std.enums.EnumArray(markdown.Kind, []const u8).init(.{
    .document = "document",
    .quote = "quote",
    .list = "list",
    .item = "item",
    .task = "task",
    .paragraph = "paragraph",
    .heading = "heading",
    .code_block = "code",
    .html_block = "html",
    .rule = "rule",
    .table = "table",
    .row = "row",
    .cell = "cell",
    .text = "text",
    .softbreak = "break",
    .hardbreak = "break",
    .code = "codespan",
    .html = "htmlspan",
    .emphasis = "emphasis",
    .strong = "strong",
    .strike = "strike",
    .link = "link",
    .image = "image",
});

/// Makes the words of the events: the positions, the attributes, and
/// the text.
const Conv = struct {
    it: *Interp,
    a: Allocator,
    src: []const u8,
    positions: Positions,
    /// The character count before each 64 bytes of the text, for
    /// `-positions chars`; empty for an ASCII text.
    marks: []u32 = &.{},
    /// The last position of `-positions lines`, to count from.
    last_off: usize = 0,
    last_line: usize = 1,
    last_col: usize = 1,
    last_line_start: usize = 0,
    slugs: markdown.html.Slugs = .{},
    tmp: Allocator,

    fn str(c: *Conv, s: []const u8) !Value {
        return .{ .str = try c.a.dupe(u8, s) };
    }

    fn init(it: *Interp, a: Allocator, tmp: Allocator, src: []const u8, positions: Positions) !Conv {
        var c: Conv = .{ .it = it, .a = a, .src = src, .positions = positions, .tmp = tmp };
        if (positions != .chars) return c;
        // The scan of the ASCII check, and of the marks for other text.
        try chargeBytes(it, src.len);
        const ascii = for (src) |b| {
            if (b >= 0x80) break false;
        } else true;
        if (ascii) return c;
        c.marks = try tmp.alloc(u32, src.len / mark_bytes + 1);
        var n: u32 = 0;
        for (src, 0..) |b, i| {
            if (i % mark_bytes == 0) c.marks[i / mark_bytes] = n;
            if ((b & 0xC0) != 0x80) n += 1;
        }
        if (src.len % mark_bytes == 0) c.marks[src.len / mark_bytes] = n;
        return c;
    }

    fn pos(c: *Conv, off: usize) !Value {
        switch (c.positions) {
            .bytes => return .{ .int = @intCast(off) },
            .chars => {
                if (c.marks.len == 0) return .{ .int = @intCast(off) };
                const m = off / mark_bytes;
                var n: usize = c.marks[m];
                for (c.src[m * mark_bytes .. off]) |b| {
                    if ((b & 0xC0) != 0x80) n += 1;
                }
                return .{ .int = @intCast(n) };
            },
            .lines => {},
        }
        if (off < c.last_off) {
            c.last_off = 0;
            c.last_line = 1;
            c.last_col = 1;
            c.last_line_start = 0;
        }
        var i = c.last_off;
        // Each byte that this walks costs as a byte of a pass.
        try chargeBytes(c.it, off - i);
        while (i < off) : (i += 1) {
            const b = c.src[i];
            if (b == '\n') {
                c.last_line += 1;
                c.last_col = 1;
            } else if ((b & 0xC0) != 0x80) c.last_col += 1;
        }
        c.last_off = off;
        return value.newList(c.a, &.{ .{ .int = @intCast(c.last_line) }, .{ .int = @intCast(c.last_col) } });
    }

    fn attrs(c: *Conv, ev: []const markdown.Event, i: usize, opts: markdown.Options) !Value {
        const e = ev[i];
        var l: std.ArrayList(Value) = .empty;
        switch (e.kind) {
            .heading => {
                try l.appendSlice(c.a, &.{ .{ .str = "level" }, .{ .int = e.n } });
                if (opts.ids) {
                    const text = try markdown.html.headingText(c.tmp, ev, i);
                    try l.appendSlice(c.a, &.{ .{ .str = "id" }, try c.str(try c.slugs.next(c.tmp, text)) });
                }
            },
            .list => {
                const ordered = e.flags & markdown.ordered != 0;
                try l.appendSlice(c.a, &.{ .{ .str = "type" }, .{ .str = if (ordered) "ordered" else "bullet" }, .{ .str = "marker" }, try c.str(e.url) });
                if (ordered) try l.appendSlice(c.a, &.{ .{ .str = "start" }, .{ .int = e.n } });
                try l.appendSlice(c.a, &.{ .{ .str = "tight" }, .{ .int = @intFromBool(e.flags & markdown.tight != 0) } });
            },
            .task => try l.appendSlice(c.a, &.{ .{ .str = "checked" }, .{ .int = @intFromBool(e.n == 2) } }),
            .code_block => {
                const f = e.flags & markdown.fenced != 0;
                try l.appendSlice(c.a, &.{ .{ .str = "fenced" }, .{ .int = @intFromBool(f) } });
                if (f) try l.appendSlice(c.a, &.{ .{ .str = "info" }, try c.str(e.url) });
            },
            .link, .image => try l.appendSlice(c.a, &.{ .{ .str = "url" }, try c.str(e.url), .{ .str = "title" }, try c.str(e.title) }),
            .row => try l.appendSlice(c.a, &.{ .{ .str = "head" }, .{ .int = @intFromBool(e.flags & markdown.head != 0) } }),
            .cell => try l.appendSlice(c.a, &.{ .{ .str = "align" }, .{ .str = @tagName(@as(markdown.block.Align, @fromBackingInt(@intCast(e.n)))) } }),
            else => {},
        }
        return value.wrapList(c.a, l.items);
    }

    /// The words of a leaf: `text S E ?BYTES?` or `break S E soft|hard`.
    fn leaf(c: *Conv, e: markdown.Event) !Value {
        if (e.kind == .text) {
            const same = std.mem.eql(u8, e.text, c.src[e.start..e.end]);
            if (same) return value.newList(c.a, &.{ .{ .str = "text" }, try c.pos(e.start), try c.pos(e.end) });
            return value.newList(c.a, &.{ .{ .str = "text" }, try c.pos(e.start), try c.pos(e.end), try c.str(e.text) });
        }
        return value.newList(c.a, &.{ .{ .str = "break" }, try c.pos(e.start), try c.pos(e.end), .{ .str = if (e.kind == .hardbreak) "hard" else "soft" } });
    }
};

fn chargeBytes(it: *Interp, n: usize) Error!void {
    const units = n / 256;
    if (units > it.compute_limit) {
        it.compute_limit = 0;
        return it.fail("compute limit reached", .{});
    }
    it.compute_limit -= units;
}

const Read = struct { ev: []markdown.Event, src: []const u8, args: Args };

fn readArgs(it: *Interp, argv: []const Value, comptime usage: []const u8, arena: Allocator) Error!Read {
    const args = try parseArgs(it, argv, usage, false);
    const src = try markdown.clean(arena, try it.str(argv[1]));
    return .{ .ev = try read(it, arena, src, args.opts), .src = src, .args = args };
}

fn cmdEvents(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    var arena_state = std.heap.ArenaAllocator.init(it.heap.backing);
    defer arena_state.deinit();
    const r = try readArgs(it, argv, usage_events, arena_state.allocator());
    const a = it.alloc();
    var c = try Conv.init(it, a, arena_state.allocator(), r.src, r.args.positions);
    try chargeBytes(it, r.ev.len * 16);
    const out = try a.alloc(Value, r.ev.len);
    for (r.ev, 0..) |e, i| {
        const name: Value = .{ .str = kind_names.get(e.kind) };
        out[i] = if (e.kind.leaf())
            try c.leaf(e)
        else if (e.exit)
            try value.newList(a, &.{ .{ .str = "exit" }, name })
        else
            try value.newList(a, &.{ .{ .str = "enter" }, name, try c.pos(e.start), try c.pos(e.end), try c.attrs(r.ev, i, r.args.opts) });
    }
    return value.wrapList(a, out);
}

fn cmdTree(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    var arena_state = std.heap.ArenaAllocator.init(it.heap.backing);
    defer arena_state.deinit();
    const tmp = arena_state.allocator();
    const r = try readArgs(it, argv, usage_tree, tmp);
    const a = it.alloc();
    var c = try Conv.init(it, a, tmp, r.src, r.args.positions);
    try chargeBytes(it, r.ev.len * 16);
    // A stack of open nodes: the words before the children, and the
    // children so far.
    const Open = struct { head: [4]Value, kids: std.ArrayList(Value) };
    var stack: std.ArrayList(Open) = .empty;
    var root: Value = Value.empty;
    for (r.ev, 0..) |e, i| {
        if (e.kind.leaf()) {
            try stack.items[stack.items.len - 1].kids.append(tmp, try c.leaf(e));
        } else if (!e.exit) {
            try stack.append(tmp, .{ .head = .{ .{ .str = kind_names.get(e.kind) }, try c.attrs(r.ev, i, r.args.opts), try c.pos(e.start), try c.pos(e.end) }, .kids = .empty });
        } else {
            const o = stack.pop().?;
            const node = try value.newList(a, &.{ o.head[0], o.head[1], o.head[2], o.head[3], try value.newList(a, o.kids.items) });
            if (stack.items.len == 0) root = node else try stack.items[stack.items.len - 1].kids.append(tmp, node);
        }
    }
    return root;
}

test "markdown cmd: kind names" {
    try std.testing.expectEqualStrings("code", kind_names.get(.code_block));
    try std.testing.expectEqualStrings("codespan", kind_names.get(.code));
}
