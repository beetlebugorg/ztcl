//! The module ztcl::html: the commands `tree`, `html`, `text`, `find`,
//! `errors`, and `dump` on the HTML parser of this directory
//! (docs/modules/html.md). This file is part of the interpreter; the
//! other files of src/html/ are the module `html` of build.zig, which
//! imports only `bytescan`.
//!
//! Each command parses the HTML of its argument and gives a plain value:
//! there is no handle to free, and no state between two calls. A
//! parse runs at tens of megabytes a second, so a script that asks two
//! things of a page parses it twice at little cost.
//!
//! The input is hostile by default (#2112, "security first"):
//! - The tree lives in the allocator of the interpreter, so it counts in
//!   the memory limit, and the parser stops at its own budget, 256 bytes
//!   of nodes for each byte of input and 1 MiB more, with
//!   `ZTCL HTML SIZE`.
//! - Each walk of the tree keeps its frames on the heap, so a deep tree
//!   needs no deep call stack. `tree` and `dump` stop with
//!   `ZTCL HTML NESTING` past the nesting limit of scripts, since a value
//!   of nested lists, and the indent of a dump, grow with the depth.
//! - Each output is linear in the size of the tree: `find` does not look
//!   inside a match, so nested matches cannot give a quadratic output.
//! - A parse costs one compute unit for each 64 bytes of input, and an
//!   output one for each 256 bytes of it.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("../interp/interp.zig");
const mods = @import("../modules.zig");
const value = @import("../value.zig");
const expr = @import("../expr.zig");
const html = @import("html");
const tree = html.tree;
const builder = html.builder;
const serialize = html.serialize;
const Interp = interp.Interp;
const Value = value.Value;
const Error = interp.Error;
const Cmd = interp.Cmd;
const Allocator = std.mem.Allocator;
const Id = tree.Id;
const none = tree.none;

const modules_list = [_]mods.Module{.{
    .name = "ztcl::html",
    .version = "1.0",
    .install = install,
    .script =
    \\namespace eval ::ztcl::html {
    \\    namespace export dump errors find html text tree
    \\    namespace ensemble create
    \\}
    ,
}};

pub const modules: []const mods.Module = &modules_list;

fn install(it: *Interp) Error!void {
    try it.register("ztcl::html::tree", cmdTree);
    try it.register("ztcl::html::html", cmdHtml);
    try it.register("ztcl::html::text", cmdText);
    try it.register("ztcl::html::find", cmdFind);
    try it.register("ztcl::html::errors", cmdErrors);
    try it.register("ztcl::html::dump", cmdDump);
}

const common = "?-fragment context? ?-scripting bool?";
const usage_tree = "ztcl::html::tree markup " ++ common;
const usage_html = "ztcl::html::html markup " ++ common ++ " ?-skip names?";
const usage_text = "ztcl::html::text markup " ++ common ++ " ?-skip names? ?-blocks sep?";
const usage_find = "ztcl::html::find markup names " ++ common ++ " ?-as tree|html|text? ?-skip names? ?-blocks sep?";
const usage_errors = "ztcl::html::errors markup " ++ common;
const usage_dump = "ztcl::html::dump markup " ++ common;

const As = enum { tree, html, text };

const Args = struct {
    fragment: ?builder.Context = null,
    scripting: bool = false,
    skip: std.StringHashMapUnmanaged(void) = .empty,
    blocks: ?[]const u8 = null,
    as: As = .tree,
};

/// The options of the commands: `-fragment` and `-scripting` for each,
/// and the ones in `extra` ("-skip", "-blocks", "-as").
fn parseArgs(it: *Interp, a: Allocator, argv: []const Value, first: usize, comptime usage: []const u8, comptime extra: []const []const u8) Error!Args {
    if (argv.len < first or (argv.len - first) % 2 != 0) return it.wrongArgs(usage);
    var r: Args = .{};
    var k = first;
    while (k < argv.len) : (k += 2) {
        const name = try it.str(argv[k]);
        const v = argv[k + 1];
        if (std.mem.eql(u8, name, "-fragment")) {
            r.fragment = try parseContext(it, a, v);
        } else if (std.mem.eql(u8, name, "-scripting")) {
            r.scripting = try expr.truthy(it, v);
        } else if (has(extra, "-skip") and std.mem.eql(u8, name, "-skip")) {
            for (try it.list(v)) |n| try r.skip.put(a, try a.dupe(u8, try it.str(n)), {});
        } else if (has(extra, "-blocks") and std.mem.eql(u8, name, "-blocks")) {
            r.blocks = try a.dupe(u8, try it.str(v));
        } else if (has(extra, "-as") and std.mem.eql(u8, name, "-as")) {
            const s = try it.str(v);
            r.as = std.meta.stringToEnum(As, s) orelse return it.failCode("TCL LOOKUP INDEX value", "bad value \"{s}\": must be tree, html, or text", .{s});
        } else return badOption(it, name, extra);
    }
    return r;
}

fn has(list: []const []const u8, s: []const u8) bool {
    for (list) |x| if (std.mem.eql(u8, x, s)) return true;
    return false;
}

fn badOption(it: *Interp, name: []const u8, comptime extra: []const []const u8) Error {
    const all = comptime blk: {
        var t: []const u8 = "-fragment";
        const words = [_][]const u8{"-scripting"} ++ extra[0..extra.len].*;
        for (words, 0..) |w, i| t = t ++ (if (i == words.len - 1) (if (words.len == 1) " or " else ", or ") else ", ") ++ w;
        break :blk t;
    };
    return it.failCode("TCL LOOKUP INDEX option", "bad option \"{s}\": must be {s}", .{ name, all });
}

/// `-fragment`: a tag name such as `td`, or `svg NAME` or `math NAME`
/// for a context in SVG or MathML.
fn parseContext(it: *Interp, a: Allocator, v: Value) Error!builder.Context {
    const words = try it.list(v);
    const bad = "bad context \"{s}\": must be a tag name, svg NAME, or math NAME";
    if (words.len == 1) {
        const name = try a.dupe(u8, try it.str(words[0]));
        if (name.len == 0) return it.failCode("ZTCL HTML CONTEXT", bad, .{try it.str(v)});
        // The tag names of HTML are in lower case in the tree.
        for (name) |*c| c.* = std.ascii.toLower(c.*);
        return .{ .ns = .html, .name = name };
    }
    if (words.len == 2) {
        const ns = try it.str(words[0]);
        const name = try a.dupe(u8, try it.str(words[1]));
        if (name.len > 0) {
            if (std.mem.eql(u8, ns, "svg")) return .{ .ns = .svg, .name = name };
            if (std.mem.eql(u8, ns, "math")) return .{ .ns = .mathml, .name = name };
        }
    }
    return it.failCode("ZTCL HTML CONTEXT", bad, .{try it.str(v)});
}

/// A parsed document, with the node whose children the commands work
/// on: the document node, or the `html` element of a fragment.
const Parsed = struct {
    doc: tree.Document,
    root: Id,
    errors: std.ArrayList(builder.ParseError) = .empty,
    gpa: Allocator,

    fn deinit(p: *Parsed) void {
        p.errors.deinit(p.gpa);
        p.doc.deinit();
    }
};

fn parse(it: *Interp, src: []const u8, args: *const Args, want_errors: bool) Error!Parsed {
    const gpa = it.heap.backing;
    try chargeBytes(it, src.len * 4);
    var p: Parsed = .{ .doc = try tree.Document.init(gpa), .root = 0, .gpa = gpa };
    errdefer p.deinit();
    const errs = if (want_errors) &p.errors else null;
    const opts: builder.Options = .{ .scripting = args.scripting };
    if (args.fragment) |ctx| {
        const r = builder.parseFragment(gpa, &p.doc, src, ctx, opts, errs) catch |e| return parseError(it, e, src.len);
        p.root = r.root;
    } else {
        _ = builder.parse(gpa, &p.doc, src, opts, errs) catch |e| return parseError(it, e, src.len);
    }
    return p;
}

fn parseError(it: *Interp, e: builder.Error, len: usize) Error {
    return switch (e) {
        error.DocumentTooLarge => it.failCode("ZTCL HTML SIZE", "html: the tree of the document is larger than {d} bytes", .{len *| builder.budget_per_byte +| builder.budget_base}),
        error.OutOfMemory => error.OutOfMemory,
    };
}

fn chargeBytes(it: *Interp, n: usize) Error!void {
    try it.spendUnits(n / 256);
}

fn nestError(it: *Interp) Error {
    return it.failCode("ZTCL HTML NESTING", "html nesting is deeper than {d} levels", .{it.max_nest});
}

/// The first child of a node, or of the content of a `template`.
fn firstChild(d: *const tree.Document, id: Id) Id {
    return serialize.firstChild(d, id);
}

// ---- tree ----

fn cmdTree(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    var arena_state = std.heap.ArenaAllocator.init(it.heap.backing);
    defer arena_state.deinit();
    const args = try parseArgs(it, arena_state.allocator(), argv, 2, usage_tree, &.{});
    var p = try parse(it, try it.str(argv[1]), &args, false);
    defer p.deinit();
    const kids = try treeOf(it, arena_state.allocator(), &p.doc, p.root, true);
    const a = it.alloc();
    return value.newList(a, &.{ .{ .str = if (args.fragment != null) "fragment" else "document" }, kids });
}

/// With `children_of`, the list of the nodes of the children of `root`;
/// else the node `root` itself. Each element is
/// `element NS NAME ATTRS CHILDREN`, and the children of a `template` are
/// its content.
fn treeOf(it: *Interp, tmp: Allocator, d: *const tree.Document, root: Id, children_of: bool) Error!Value {
    const a = it.alloc();
    const Frame = struct { id: Id, next: Id, kids: std.ArrayList(Value) };
    var stack: std.ArrayList(Frame) = .empty;
    if (children_of) {
        try stack.append(tmp, .{ .id = root, .next = firstChild(d, root), .kids = .empty });
    } else {
        const n = d.get(root);
        if (n.kind != .element) return leafOf(a, n);
        try stack.append(tmp, .{ .id = root, .next = firstChild(d, root), .kids = .empty });
    }
    var units: usize = 0;
    while (true) {
        const top = &stack.items[stack.items.len - 1];
        if (top.next == none) {
            const f = stack.pop().?;
            const list = try value.newList(a, f.kids.items);
            const done = if (stack.items.len == 0 and children_of) list else try elementOf(a, d.get(f.id), list);
            if (stack.items.len == 0) {
                try chargeBytes(it, units * 16);
                return done;
            }
            try stack.items[stack.items.len - 1].kids.append(tmp, done);
            continue;
        }
        const id = top.next;
        const n = d.get(id);
        top.next = n.next;
        units += 1;
        if (n.kind == .element) {
            if (stack.items.len >= it.max_nest) return nestError(it);
            try stack.append(tmp, .{ .id = id, .next = firstChild(d, id), .kids = .empty });
        } else try top.kids.append(tmp, try leafOf(a, n));
    }
}

fn str(a: Allocator, s: []const u8) Error!Value {
    return .{ .str = try a.dupe(u8, s) };
}

fn nsName(ns: tree.Ns) []const u8 {
    return switch (ns) {
        .html => "html",
        .svg => "svg",
        .mathml => "math",
    };
}

/// The name of an attribute as 13.3 writes it: `xlink:href`.
fn attrName(a: Allocator, at: tree.Attr) Error![]const u8 {
    const pre = switch (at.ns) {
        .none => return a.dupe(u8, at.name),
        .xml => "xml:",
        .xlink => "xlink:",
        .xmlns => if (std.mem.eql(u8, at.name, "xmlns")) return a.dupe(u8, at.name) else "xmlns:",
    };
    return std.mem.concat(a, u8, &.{ pre, at.name });
}

fn elementOf(a: Allocator, n: *const tree.Node, kids: Value) Error!Value {
    const attrs = try a.alloc(Value, n.attrs.len * 2);
    for (n.attrs, 0..) |at, i| {
        attrs[2 * i] = .{ .str = try attrName(a, at) };
        attrs[2 * i + 1] = try str(a, at.value);
    }
    return value.newList(a, &.{ .{ .str = "element" }, .{ .str = nsName(n.ns) }, try str(a, n.name), try value.wrapList(a, attrs), kids });
}

fn leafOf(a: Allocator, n: *const tree.Node) Error!Value {
    return switch (n.kind) {
        .text => value.newList(a, &.{ .{ .str = "text" }, try str(a, n.data.items) }),
        .comment => value.newList(a, &.{ .{ .str = "comment" }, try str(a, n.data.items) }),
        .pi => value.newList(a, &.{ .{ .str = "pi" }, try str(a, n.name), try str(a, n.data.items) }),
        .doctype => value.newList(a, &.{ .{ .str = "doctype" }, try str(a, n.name), try str(a, n.public_id), try str(a, n.system_id) }),
        .element, .document, .fragment => unreachable,
    };
}

// ---- html ----

fn cmdHtml(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    var arena_state = std.heap.ArenaAllocator.init(it.heap.backing);
    defer arena_state.deinit();
    const tmp = arena_state.allocator();
    const args = try parseArgs(it, tmp, argv, 2, usage_html, &.{"-skip"});
    var p = try parse(it, try it.str(argv[1]), &args, false);
    defer p.deinit();
    var out: std.ArrayList(u8) = .empty;
    try serialize.inner(&p.doc, tmp, p.root, .{ .scripting = args.scripting, .skip = &args.skip }, &out);
    try chargeBytes(it, out.items.len);
    return str(it.alloc(), out.items);
}

// ---- text ----

fn cmdText(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    var arena_state = std.heap.ArenaAllocator.init(it.heap.backing);
    defer arena_state.deinit();
    const tmp = arena_state.allocator();
    const args = try parseArgs(it, tmp, argv, 2, usage_text, &.{ "-skip", "-blocks" });
    var p = try parse(it, try it.str(argv[1]), &args, false);
    defer p.deinit();
    var out: std.ArrayList(u8) = .empty;
    try textOf(tmp, &p.doc, p.root, true, &args, &out);
    try chargeBytes(it, out.items.len);
    return str(it.alloc(), out.items);
}

/// An element whose start and end `-blocks` marks with its separator.
fn isBlock(n: *const tree.Node) bool {
    if (n.ns != .html) return false;
    return switch (n.tag) {
        .address, .article, .aside, .blockquote, .body, .br, .caption, .dd, .details, .dialog, .div, .dl, .dt, .fieldset, .figcaption, .figure, .footer, .form, .h1, .h2, .h3, .h4, .h5, .h6, .header, .hgroup, .hr, .li, .main, .nav, .ol, .p, .pre, .section, .summary, .table, .td, .th, .title, .tr, .ul => true,
        else => false,
    };
}

/// The text of the subtree of `root` (of its children with `children_of`)
/// in tree order, as the `textContent` of the DOM has it: the content of
/// a `template` is not in it. The elements of `-skip` give no text, and
/// with `-blocks` the separator goes once between two texts with the
/// start or the end of a block element between them.
fn textOf(tmp: Allocator, d: *const tree.Document, root: Id, children_of: bool, args: *const Args, out: *std.ArrayList(u8)) Error!void {
    const Frame = struct { next: Id, close: Id };
    var stack: std.ArrayList(Frame) = .empty;
    if (children_of) {
        try stack.append(tmp, .{ .next = d.get(root).first, .close = none });
    } else {
        try stack.append(tmp, .{ .next = root, .close = none });
    }
    const stop = if (children_of) none else d.get(root).next;
    // A block started or ended after the last text.
    var pending = false;
    while (stack.items.len > 0) {
        const top = &stack.items[stack.items.len - 1];
        if (top.next == none or (stack.items.len == 1 and top.next == stop)) {
            const f = stack.pop().?;
            if (f.close != none and isBlock(d.get(f.close)) and out.items.len > 0) pending = true;
            continue;
        }
        const n = d.get(top.next);
        const id = top.next;
        top.next = n.next;
        switch (n.kind) {
            .element => {
                if (n.ns == .html and args.skip.contains(n.name)) continue;
                if (isBlock(n) and out.items.len > 0) pending = true;
                try stack.append(tmp, .{ .next = n.first, .close = id });
            },
            .text => {
                if (n.data.items.len == 0) continue;
                if (pending) {
                    if (args.blocks) |sep| try out.appendSlice(tmp, sep);
                    pending = false;
                }
                try out.appendSlice(tmp, n.data.items);
            },
            else => {},
        }
    }
}

// ---- find ----

fn cmdFind(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    var arena_state = std.heap.ArenaAllocator.init(it.heap.backing);
    defer arena_state.deinit();
    const tmp = arena_state.allocator();
    if (argv.len < 3) return it.wrongArgs(usage_find);
    const args = try parseArgs(it, tmp, argv, 3, usage_find, &.{ "-as", "-skip", "-blocks" });
    var names: std.StringHashMapUnmanaged(void) = .empty;
    for (try it.list(argv[2])) |n| try names.put(tmp, try tmp.dupe(u8, try it.str(n)), {});
    var p = try parse(it, try it.str(argv[1]), &args, false);
    defer p.deinit();
    const a = it.alloc();
    var found: std.ArrayList(Value) = .empty;
    var out: std.ArrayList(u8) = .empty;
    // A walk in tree order that does not enter a match, nor the content
    // of a template.
    var stack: std.ArrayList(Id) = .empty;
    try stack.append(tmp, p.doc.get(p.root).first);
    var bytes: usize = 0;
    while (stack.items.len > 0) {
        const top = &stack.items[stack.items.len - 1];
        if (top.* == none) {
            _ = stack.pop();
            continue;
        }
        const id = top.*;
        const n = p.doc.get(id);
        top.* = n.next;
        if (n.kind != .element) continue;
        if (!names.contains(n.name)) {
            try stack.append(tmp, n.first);
            continue;
        }
        switch (args.as) {
            .tree => try found.append(tmp, try treeOf(it, tmp, &p.doc, id, false)),
            .html, .text => {
                out.clearRetainingCapacity();
                if (args.as == .html) {
                    try serialize.outer(&p.doc, tmp, id, .{ .scripting = args.scripting, .skip = &args.skip }, &out);
                } else try textOf(tmp, &p.doc, id, false, &args, &out);
                bytes += out.items.len;
                try found.append(tmp, try str(a, out.items));
            },
        }
    }
    try chargeBytes(it, bytes);
    return value.newList(a, found.items);
}

// ---- errors ----

fn cmdErrors(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    var arena_state = std.heap.ArenaAllocator.init(it.heap.backing);
    defer arena_state.deinit();
    const tmp = arena_state.allocator();
    const args = try parseArgs(it, tmp, argv, 2, usage_errors, &.{});
    const input = try it.str(argv[1]);
    var p = try parse(it, input, &args, true);
    defer p.deinit();
    // The offsets are in the input after its preprocessing (13.2.3.5),
    // in order.
    const src = try html.tokenizer.prepare(tmp, input);
    try chargeBytes(it, src.len);
    const a = it.alloc();
    const list = try a.alloc(Value, p.errors.items.len);
    var off: usize = 0;
    var line: usize = 1;
    var col: usize = 1;
    for (p.errors.items, 0..) |e, i| {
        const end = @min(e.offset, src.len);
        while (off < end) : (off += 1) {
            const b = src[off];
            if (b == '\n') {
                line += 1;
                col = 1;
            } else if ((b & 0xC0) != 0x80) col += 1;
        }
        list[i] = try value.newList(a, &.{ try str(a, e.code), .{ .int = @intCast(line) }, .{ .int = @intCast(col) } });
    }
    return value.wrapList(a, list);
}

// ---- dump ----

fn cmdDump(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    var arena_state = std.heap.ArenaAllocator.init(it.heap.backing);
    defer arena_state.deinit();
    const tmp = arena_state.allocator();
    const args = try parseArgs(it, tmp, argv, 2, usage_dump, &.{});
    var p = try parse(it, try it.str(argv[1]), &args, false);
    defer p.deinit();
    if (depthOver(tmp, &p.doc, p.root, it.max_nest) catch return error.OutOfMemory) return nestError(it);
    var out: std.ArrayList(u8) = .empty;
    try p.doc.dump(tmp, p.root, &out);
    try chargeBytes(it, out.items.len);
    return str(it.alloc(), out.items);
}

/// True when the tree below `root` nests deeper than `max` levels, a
/// template and its content counting as two.
fn depthOver(tmp: Allocator, d: *const tree.Document, root: Id, max: usize) Allocator.Error!bool {
    const Frame = struct { id: Id, depth: usize };
    var stack: std.ArrayList(Frame) = .empty;
    try stack.append(tmp, .{ .id = d.get(root).first, .depth = 1 });
    while (stack.items.len > 0) {
        const top = &stack.items[stack.items.len - 1];
        if (top.id == none) {
            _ = stack.pop();
            continue;
        }
        const id = top.id;
        const depth = top.depth;
        if (depth > max) return true;
        top.id = d.get(id).next;
        try stack.append(tmp, .{ .id = d.get(id).first, .depth = depth + 1 });
        const content = d.get(id).content;
        if (content != none) try stack.append(tmp, .{ .id = d.get(content).first, .depth = depth + 2 });
    }
    return false;
}
