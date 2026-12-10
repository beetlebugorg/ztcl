//! The Tcl back end of `ztcl::template`: the tree of `parse.zig` to the
//! body of a plain Tcl proc, for `compile` (a proc in memory) and `build`
//! (a file of procs that runs in ztcl and in tclsh 8.6 and 9).
//!
//! The generator knows at each place of the template what the code can
//! see, so a path compiles to a read of a local variable, not to a walk
//! of a stack at run time. The state of one template:
//!
//! - `Env`: `stack` is the Tcl words of the contexts, and its last
//!   element is "this". `params` maps each block parameter to a Tcl
//!   word. `index` and `n` are the names of the variables of the index
//!   and the count of the inner `#each`, or empty. `key` is the Tcl word
//!   of the key of the inner `#each pairs`.
//! - `n` counts the blocks, for the names of their variables.
//! - `ns` is empty for a proc in memory, or the namespace of a built file.
//! - `useroot` is true when the code reads `@root` or calls a partial.
//!
//! The body of the proc is straight Tcl: `append` of literal text, `dict
//! exists` and `dict get` on local variables, `if`, `foreach`, and
//! `string map` for the escapes. It has no `eval` of strings and no
//! `uplevel`, so the bytecode compiler and the JIT run it as any proc.
//! A helper is a call of the command in `::ztcl::template::rt::helpers`,
//! the runtime of `rt.tcl`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const value = @import("../value.zig");
const parse = @import("parse.zig");
const Allocator = std.mem.Allocator;
const Word = parse.Word;
const Node = parse.Node;
const Diag = parse.Diag;
const Error = parse.Error;

/// The map of the escapes of `{{x}}`, as the Tcl form of the package had
/// it: `& < > " ' ` =` to HTML entities.
const esc_list = "& &amp; < &lt; > &gt; {\"} &quot; ' &#x27; ` &#x60; = &#x3D;";

const Param = struct { name: []const u8, word: []const u8 };

pub const Helper = struct { name: []const u8, cmd: []const u8 };

/// The built-in helpers that compile to one `expr` of two values.
const compares = [_][2][]const u8{
    .{ "::ztcl::template::rt::h::eq", "eq" }, .{ "::ztcl::template::rt::h::ne", "ne" },
    .{ "::ztcl::template::rt::h::lt", "<" },  .{ "::ztcl::template::rt::h::gt", ">" },
    .{ "::ztcl::template::rt::h::le", "<=" }, .{ "::ztcl::template::rt::h::ge", ">=" },
};

const Env = struct {
    stack: []const []const u8,
    params: []const Param = &.{},
    index: []const u8 = "",
    n: []const u8 = "",
    key: []const u8 = "{}",

    fn param(e: Env, name: []const u8) ?[]const u8 {
        var i = e.params.len;
        while (i > 0) {
            i -= 1;
            if (std.mem.eql(u8, e.params[i].name, name)) return e.params[i].word;
        }
        return null;
    }
};

pub const Gen = struct {
    a: Allocator,
    d: *Diag,
    /// The namespace of a built file, or empty for a proc in memory.
    ns: []const u8 = "",
    /// The helpers that exist when the template compiles: the name and
    /// the command, as a canonical Tcl list.
    helpers: []const Helper = &.{},
    /// The partials that exist when the template compiles.
    partials: []const []const u8 = &.{},
    /// True for a proc in memory (`compile`, `render`): the code calls
    /// the command of each helper and the proc of each partial that
    /// exist now, with no lookup at run time. `helper` and `partial`
    /// compile the cached templates again. A built file keeps the
    /// lookups, so its helpers can come from the program that loads it.
    direct: bool = false,
    env: Env = .{ .stack = &.{"$data"} },
    n: u32 = 0,
    useroot: bool = false,

    fn helperCmd(g: *Gen, name: []const u8) ?[]const u8 {
        for (g.helpers) |h| if (std.mem.eql(u8, h.name, name)) return h.cmd;
        return null;
    }

    fn hasPartial(g: *Gen, name: []const u8) bool {
        for (g.partials) |p| if (std.mem.eql(u8, p, name)) return true;
        return false;
    }

    /// True when `s` is a word with no character that needs a quote.
    fn plain(s: []const u8) bool {
        if (s.len == 0) return false;
        for (s) |c| if (!(std.ascii.isAlphanumeric(c) or c == '_' or c == '.' or c == '-')) return false;
        return true;
    }

    /// The operand of an `expr` for the word `w`, or null when the word
    /// has no simple form there.
    fn operand(g: *Gen, w: Word) Error!?[]const u8 {
        switch (w) {
            .lit => |s| {
                if (s.len > 0 and std.mem.indexOfAny(u8, s, "{}\\") == null) return try std.fmt.allocPrint(g.a, "{{{s}}}", .{s});
                return null;
            },
            .path, .sub => return try g.code(w),
            else => return null,
        }
    }

    fn fail(g: *Gen, comptime fmt: []const u8, args: anytype) Error {
        g.d.msg = try std.fmt.allocPrint(g.a, fmt, args);
        return error.Template;
    }

    /// `s` quoted as a list of one element: `[list S]`.
    fn quote(g: *Gen, s: []const u8) Allocator.Error![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        try value.appendElement(g.a, &out, s, true);
        return out.items;
    }

    /// The elements `items` as the text of a Tcl list.
    fn listOf(g: *Gen, items: []const []const u8) Allocator.Error![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        for (items, 0..) |s, i| {
            if (i > 0) try out.append(g.a, ' ');
            try value.appendElement(g.a, &out, s, i == 0);
        }
        return out.items;
    }

    fn push(g: *Gen, word: []const u8) Allocator.Error!void {
        g.env.stack = try std.mem.concat(g.a, []const u8, &.{ g.env.stack, &.{word} });
    }

    fn setParam(g: *Gen, name: []const u8, word: []const u8) Allocator.Error!void {
        g.env.params = try std.mem.concat(g.a, Param, &.{ g.env.params, &.{.{ .name = name, .word = word }} });
    }

    fn isInteger(s: []const u8) bool {
        var t = s;
        if (t.len > 0 and (t[0] == '-' or t[0] == '+')) t = t[1..];
        if (t.len == 0) return false;
        for (t) |c| if (!std.ascii.isDigit(c)) return false;
        return true;
    }

    /// The Tcl code of the value of a path.
    fn pathCode(g: *Gen, p: parse.Path) Error![]const u8 {
        var steps = p.steps;
        var src: []const u8 = "{}";
        switch (p.kind) {
            .root => {
                g.useroot = true;
                src = "$root";
            },
            .data => {
                const first: []const u8 = if (steps.len > 0) steps[0] else "";
                if (steps.len > 0) steps = steps[1..];
                const i = g.env.index;
                if (std.mem.eql(u8, first, "key")) {
                    src = g.env.key;
                } else if (i.len > 0) {
                    if (std.mem.eql(u8, first, "index")) {
                        src = try std.fmt.allocPrint(g.a, "${s}", .{i});
                    } else if (std.mem.eql(u8, first, "first")) {
                        src = try std.fmt.allocPrint(g.a, "[expr {{${s} == 0}}]", .{i});
                    } else if (std.mem.eql(u8, first, "last")) {
                        src = try std.fmt.allocPrint(g.a, "[expr {{${s} == ${s} - 1}}]", .{ i, g.env.n });
                    }
                }
            },
            .ctx => {
                const stack = g.env.stack;
                if (p.depth >= stack.len) return "{}";
                src = stack[stack.len - 1 - p.depth];
                if (p.depth == 0 and steps.len > 0) {
                    if (g.env.param(steps[0])) |w| {
                        src = w;
                        steps = steps[1..];
                    }
                }
            },
        }
        if (std.mem.eql(u8, src, "{}") or steps.len == 0) return src;
        for (steps) |s| {
            if (isInteger(s)) return std.fmt.allocPrint(g.a, "[::ztcl::template::rt::Get {s} {s}]", .{ src, try g.quote(try g.listOf(steps)) });
        }
        var keys: std.ArrayList(u8) = .empty;
        for (steps, 0..) |s, i| {
            if (i > 0) try keys.append(g.a, ' ');
            try keys.appendSlice(g.a, try g.quote(s));
        }
        return std.fmt.allocPrint(g.a, "[if {{[dict exists {s} {s}]}} {{dict get {s} {s}}}]", .{ src, keys.items, src, keys.items });
    }

    /// The Tcl code of a word, as one command substitution or one literal.
    fn code(g: *Gen, w: Word) Error![]const u8 {
        return switch (w) {
            .lit => |s| g.quote(s),
            .path => |p| g.pathCode(p),
            .sub => |ws| g.call(ws),
            .hash, .params => g.fail("a hash pair is only for a helper", .{}),
        };
    }

    /// The word that reads the command of a helper.
    fn helperRef(g: *Gen, name: []const u8) Allocator.Error![]const u8 {
        for (name) |c| {
            if (!(std.ascii.isAlphanumeric(c) or c == '_' or c == '.' or c == '-'))
                return std.fmt.allocPrint(g.a, "[set {s}]", .{try g.quote(try std.fmt.allocPrint(g.a, "::ztcl::template::rt::helpers({s})", .{name}))});
        }
        return std.fmt.allocPrint(g.a, "$::ztcl::template::rt::helpers({s})", .{name});
    }

    /// The code of an expression: a helper call when the first word
    /// names a helper or has arguments, else a path. A helper that exists
    /// when the template compiles is a direct call of its command.
    fn call(g: *Gen, ws: []const Word) Error![]const u8 {
        const head = ws[0];
        var args: std.ArrayList(u8) = .empty;
        var nargs: usize = 0;
        var hash: std.ArrayList(u8) = .empty;
        for (ws[1..]) |w| {
            switch (w) {
                .hash => |h| {
                    if (hash.items.len > 0) try hash.append(g.a, ' ');
                    try hash.appendSlice(g.a, try g.quote(h.key));
                    try hash.append(g.a, ' ');
                    try hash.appendSlice(g.a, try g.code(h.word.*));
                },
                .params => return g.fail("block parameters are only for #each and #with", .{}),
                else => {
                    if (nargs > 0) try args.append(g.a, ' ');
                    try args.appendSlice(g.a, try g.code(w));
                    nargs += 1;
                },
            }
        }
        const has_hash = hash.items.len > 0;
        if (head == .path and head.path.kind == .ctx and head.path.depth == 0 and head.path.steps.len == 1) {
            const name = head.path.steps[0];
            const cmd = g.helperCmd(name);
            const known = cmd != null;
            if (g.direct and known and g.env.param(name) == null or g.direct and known and (nargs > 0 or has_hash)) {
                if (!has_hash and nargs == 2) {
                    for (compares) |c| if (std.mem.eql(u8, cmd.?, c[0])) {
                        const x = try g.operand(ws[1]);
                        const y = try g.operand(ws[2]);
                        if (x != null and y != null) return std.fmt.allocPrint(g.a, "[expr {{{s} {s} {s}}}]", .{ x.?, c[1], y.? });
                    };
                }
                const h = if (has_hash) try std.fmt.allocPrint(g.a, " [list {s}]", .{hash.items}) else "";
                const sep: []const u8 = if (nargs > 0) " " else "";
                return std.fmt.allocPrint(g.a, "[{s}{s}{s}{s}]", .{ cmd.?, sep, args.items, h });
            }
            if (nargs > 0 or has_hash) {
                if (known) {
                    const h = if (has_hash) try std.fmt.allocPrint(g.a, " [list {s}]", .{hash.items}) else "";
                    return std.fmt.allocPrint(g.a, "[{{*}}{s} {s}{s}]", .{ try g.helperRef(name), args.items, h });
                }
                const h = if (has_hash) try std.fmt.allocPrint(g.a, "[list {s}]", .{hash.items}) else "{}";
                return std.fmt.allocPrint(g.a, "[::ztcl::template::rt::Helper {s} {s} {s}]", .{ try g.quote(name), h, args.items });
            }
            if (known and g.env.param(name) == null) return std.fmt.allocPrint(g.a, "[{{*}}{s}]", .{try g.helperRef(name)});
            return g.pathCode(head.path);
        }
        if (nargs > 0 or has_hash) return g.fail("only a helper takes arguments", .{});
        return g.code(head);
    }

    fn flush(g: *Gen, out: *std.ArrayList(u8), words: *std.ArrayList([]const u8)) Allocator.Error!void {
        if (words.items.len == 0) return;
        try out.appendSlice(g.a, "append out");
        for (words.items) |w| {
            try out.append(g.a, ' ');
            try out.appendSlice(g.a, w);
        }
        try out.append(g.a, '\n');
        words.clearRetainingCapacity();
    }

    /// The code of a list of nodes. Text and values that follow each
    /// other go in one append.
    pub fn nodes(g: *Gen, list: []const Node) Error![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        var words: std.ArrayList([]const u8) = .empty;
        for (list) |node| switch (node) {
            .text => |t| try words.append(g.a, try g.quote(t)),
            .expr => |e| {
                const c = try g.call(e.words);
                const escd = if (g.direct)
                    try std.fmt.allocPrint(g.a, "[::ztcl::template::esc {s}]", .{c})
                else
                    try std.fmt.allocPrint(g.a, "[string map {s} {s}]", .{ try g.quote(esc_list), c });
                try words.append(g.a, if (e.esc) escd else c);
            },
            .partial => |pw| {
                const name = switch (pw[0]) {
                    .lit => |s| s,
                    .path => |p| try std.mem.join(g.a, ".", p.steps),
                    else => "",
                };
                var c = g.env.stack[g.env.stack.len - 1];
                if (pw.len > 1) c = try g.code(pw[1]);
                g.useroot = true;
                if (g.direct and plain(name) and g.hasPartial(name)) {
                    try words.append(g.a, try std.fmt.allocPrint(g.a, "[::ztcl::template::p::{s} {s} $root]", .{ name, c }));
                } else if (g.ns.len == 0) {
                    try words.append(g.a, try std.fmt.allocPrint(g.a, "[::ztcl::template::Partial {s} {s} $root]", .{ try g.quote(name), c }));
                } else {
                    try words.append(g.a, try std.fmt.allocPrint(g.a, "[{s} {s} $root]", .{ try g.quote(try std.fmt.allocPrint(g.a, "{s}::{s}", .{ g.ns, name })), c }));
                }
            },
            .block => |b| {
                try g.flush(&out, &words);
                try out.appendSlice(g.a, try g.block(b));
            },
        };
        try g.flush(&out, &words);
        return out.items;
    }

    fn elseOf(g: *Gen, c: []const u8) Allocator.Error![]const u8 {
        if (c.len == 0) return "";
        return std.fmt.allocPrint(g.a, " else {{\n{s}}}", .{c});
    }

    fn block(g: *Gen, b: parse.Block) Error![]const u8 {
        g.n += 1;
        const k = g.n;
        var ws = b.words;
        var params: []const []const u8 = &.{};
        if (ws.len > 0 and ws[ws.len - 1] == .params) {
            params = ws[ws.len - 1].params;
            ws = ws[0 .. ws.len - 1];
        }
        var pairs = false;
        if (std.mem.eql(u8, b.name, "each") and ws.len == 2 and ws[0] == .path and ws[0].path.kind == .ctx and
            ws[0].path.depth == 0 and ws[0].path.steps.len == 1 and std.mem.eql(u8, ws[0].path.steps[0], "pairs"))
        {
            pairs = true;
            ws = ws[1..];
        }
        if (ws.len == 0) return g.fail("the block {s} needs a value", .{b.name});
        const v = try g.call(ws);
        const outer = g.env;
        const bv = try std.fmt.allocPrint(g.a, "$_b{d}", .{k});
        var t = try std.fmt.allocPrint(g.a, "{s} ne \"\" && {s} ne \"0\" && {s} ne \"false\"", .{ bv, bv, bv });
        if (std.mem.eql(u8, b.name, "if") or std.mem.eql(u8, b.name, "unless") or std.mem.eql(u8, b.name, "^")) {
            const yes = try g.nodes(b.body);
            const no = try g.nodes(b.inv);
            if (!std.mem.eql(u8, b.name, "if")) t = try std.fmt.allocPrint(g.a, "!({s})", .{t});
            return std.fmt.allocPrint(g.a, "set _b{d} {s}\nif {{{s}}} {{\n{s}}}{s}\n", .{ k, v, t, yes, try g.elseOf(no) });
        }
        if (std.mem.eql(u8, b.name, "with")) {
            try g.push(bv);
            if (params.len > 0) try g.setParam(params[0], bv);
            const yes = try g.nodes(b.body);
            g.env = outer;
            const no = try g.nodes(b.inv);
            return std.fmt.allocPrint(g.a, "set _b{d} {s}\nif {{{s}}} {{\n{s}}}{s}\n", .{ k, v, t, yes, try g.elseOf(no) });
        }
        if (std.mem.eql(u8, b.name, "each")) {
            const vv = try std.fmt.allocPrint(g.a, "$_v{d}", .{k});
            try g.push(vv);
            g.env.index = try std.fmt.allocPrint(g.a, "_i{d}", .{k});
            g.env.n = try std.fmt.allocPrint(g.a, "_n{d}", .{k});
            if (params.len > 0) try g.setParam(params[0], vv);
            var loop: []const u8 = undefined;
            var count: []const u8 = undefined;
            if (pairs) {
                const kv = try std.fmt.allocPrint(g.a, "$_k{d}", .{k});
                g.env.key = kv;
                if (params.len > 1) try g.setParam(params[1], kv);
                loop = try std.fmt.allocPrint(g.a, "foreach {{_k{d} _v{d}}} {s}", .{ k, k, bv });
                count = try std.fmt.allocPrint(g.a, "[dict size {s}]", .{bv});
            } else {
                if (params.len > 1) try g.setParam(params[1], try std.fmt.allocPrint(g.a, "$_i{d}", .{k}));
                loop = try std.fmt.allocPrint(g.a, "foreach _v{d} {s}", .{ k, bv });
                count = try std.fmt.allocPrint(g.a, "[llength {s}]", .{bv});
            }
            const yes = try g.nodes(b.body);
            g.env = outer;
            const no = try g.nodes(b.inv);
            var c = try std.fmt.allocPrint(g.a, "set _b{d} {s}\nset _n{d} {s}\nset _i{d} 0\n{s} {{\n{s}incr _i{d}\n}}\n", .{ k, v, k, count, k, loop, yes, k });
            if (no.len > 0) c = try std.fmt.allocPrint(g.a, "{s}if {{$_n{d} == 0}} {{\n{s}}}\n", .{ c, k, no });
            return c;
        }
        _ = try g.nodes(b.body);
        _ = try g.nodes(b.inv);
        return g.fail("no block helper \"{s}\": the blocks are if, unless, each, and with", .{b.name});
    }

    /// The body of the proc of a template. The proc takes the data, and
    /// the data of `@root` as an optional second argument.
    pub fn body(g: *Gen, text: []const u8) Error![]const u8 {
        g.env = .{ .stack = &.{"$data"} };
        g.n = 0;
        g.useroot = false;
        const tree = try parse.parse(g.a, g.d, text);
        const c = try g.nodes(tree);
        const pre = if (g.useroot) "if {[llength $args]} {set root [lindex $args 0]} else {set root $data}\n" else "";
        return std.fmt.allocPrint(g.a, "{s}set out {{}}\n{s}return $out", .{ pre, c });
    }
};
