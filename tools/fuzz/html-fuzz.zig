//! The fuzzer of the HTML parser (src/html/, ztcl#2112).
//!
//!   zig build html-fuzz -- [--seconds N] [--count N] [--seed N]
//!
//! It makes random texts from pieces of HTML and random bytes (CR, NUL,
//! controls, bad UTF-8, noncharacters, lone surrogates) and checks each:
//!
//! - `prepare` gives the bytes of a scalar form, one byte at a time;
//! - the tokens and the errors with the vector scans of runs are those of
//!   the tokenizer with no runs (`Tokenizer.runs`), each character
//!   through `consume`;
//! - the tree builder makes a tree whose links agree (each child has its
//!   parent, its siblings, and the last child of its parent), with no
//!   cycle, as a document and as a fragment in a context of the input's
//!   seed;
//! - no crash, and no leak (a leak check of the debug allocator).
//!
//! Then it checks that the time is linear: for each pattern, the time of
//! 2n repeats is at most 3 times the time of n repeats, in the tokenizer
//! and in the tree builder. It checks that a document of n^2 clones
//! stops at its budget, and that a document nested 200,000 deep parses
//! and its links agree. The run stops at the first failure and prints the input
//! and its seed.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Io = std.Io;
const html = @import("html");
const tk = html.tokenizer;

const pieces = [_][]const u8{
    "a",                                        "b c",                               " ",           "\t",         "\n",                                  "\r",              "\r\n",         "\x0c",       "\x00",                "\x01",
    "\x7f",                                     "<",                                 ">",           "</",         "/>",                                  "<a",              "<a b",         "<a b=c",     "<a b='c'",            "<a b=\"c\"",
    "<A B=C>",                                  "</a>",                              "<p>",         "</p>",       "<br/>",                               "=",               "\"",           "'",          "`",                   "&",
    "&amp",                                     "&amp;",                             "&notin;",     "&notit;",    "&#",                                  "&#x",             "&#65;",        "&#x41;",     "&#0;",                "&#x110000;",
    "&#xd800;",                                 "&#128;",                            "&AElig",      "<!--",       "-->",                                 "--!>",            "<!-",          "-",          "--",                  "<!---->",
    "<!DOCTYPE",                                " html",                             " PUBLIC",     " SYSTEM",    " \"-//W3C//",                         "<![CDATA[",       "]]>",          "<?",         "<?xml",               "?>",
    "<script>",                                 "</script",                          "<!--<script", "<style>",    "</style>",                            "<title>",         "</title>",     "<textarea>", "<plaintext>",         "<xmp>",
    "é",
    "\u{00a0}",                                 "\u{fffe}",                          "\u{fdd0}",    "\u{10ffff}", "\u{1f600}",                           "\u{80}",          "\xed\xa0\x80", "\xc0\xaf",   "\xe0\x80",            "\xff",
    "\xf4\x90\x80\x80",                         "\xc3",
    "日本語",
    "<table>",                                  "</table>",                          "<tr>",        "<td>",       "</td>",                               "<th>",            "<tbody>",      "<caption>",  "<colgroup>",          "<col>",
    "<select>",                                 "</select>",                         "<option>",    "<optgroup>", "<selectedcontent>",                   "<button>",        "</button>",    "<template>", "</template>",         "<svg>",
    "</svg>",                                   "<math>",                            "<mi>",        "<mtext>",    "<annotation-xml encoding=text/html>", "<foreignObject>", "<desc>",       "<b>",        "</b>",                "<i>",
    "</i>",                                     "<a href=x>",                        "<nobr>",      "<form>",     "</form>",                             "<frameset>",      "<frame>",      "<li>",       "<dd>",                "<ruby><rt>",
    "<div>",                                    "</div>",                            "<html>",      "<head>",     "<body>",                              "</body>",         "</html>",      "<noscript>", "<input type=hidden>", "<hr>",
    "<!DOCTYPE html>",                          "<image>",                           "<isindex>",   "<marquee>",  "<object>",                            "<h1>",            "</h3>",        "<pre>\n",    "<listing>",           "<font color=red>",
    "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx", "                                 ",
};

fn gen(r: std.Random, out: *std.ArrayList(u8), a: std.mem.Allocator) !void {
    out.clearRetainingCapacity();
    const n = r.uintLessThan(usize, 60);
    for (0..n) |_| {
        if (r.uintLessThan(u8, 8) == 0) {
            try out.append(a, r.int(u8));
        } else try out.appendSlice(a, pieces[r.uintLessThan(usize, pieces.len)]);
    }
}

/// The scalar form of `prepare`: CR LF and CR as LF, and each byte that
/// starts no sequence of WTF-8 as U+FFFD.
fn prepareRef(a: std.mem.Allocator, in: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < in.len) {
        const b = in[i];
        if (b == '\r') {
            try out.append(a, '\n');
            i += if (i + 1 < in.len and in[i + 1] == '\n') 2 else 1;
            continue;
        }
        if (b < 0x80) {
            try out.append(a, b);
            i += 1;
            continue;
        }
        const n: usize = if (b >= 0xc2 and b <= 0xdf) 2 else if (b >= 0xe0 and b <= 0xef) 3 else if (b >= 0xf0 and b <= 0xf4) 4 else 0;
        var ok = n > 0 and i + n <= in.len;
        if (ok) for (in[i + 1 .. i + n]) |c| {
            if (c & 0xc0 != 0x80) ok = false;
        };
        if (ok and b == 0xe0 and in[i + 1] < 0xa0) ok = false;
        if (ok and b == 0xf0 and in[i + 1] < 0x90) ok = false;
        if (ok and b == 0xf4 and in[i + 1] > 0x8f) ok = false;
        if (ok) {
            try out.appendSlice(a, in[i .. i + n]);
            i += n;
        } else {
            try out.appendSlice(a, "\u{fffd}");
            i += 1;
        }
    }
    return out.toOwnedSlice(a);
}

/// The tokens and errors of `src` as text. Adjacent character tokens
/// join, as the two forms can cut a run in other places.
fn tokens(a: std.mem.Allocator, src: []const u8, runs: bool) ![]u8 {
    var t = tk.Tokenizer.init(a, src);
    defer t.deinit();
    t.runs = runs;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(a);
    var n: usize = 0;
    while (true) : (n += 1) {
        if (n > 4 * src.len + 16) return error.TooManyTokens;
        const tok = try t.next();
        if (tok == .character) {
            try text.appendSlice(a, tok.character);
            continue;
        }
        if (text.items.len > 0) {
            try out.print(a, "T {any}\n", .{text.items});
            text.clearRetainingCapacity();
        }
        switch (tok) {
            .character => unreachable,
            .start_tag, .end_tag => |g| {
                try out.print(a, "{s} {s} {}", .{ if (tok == .start_tag) "S" else "E", g.name, g.self_closing });
                for (g.attrs) |at| try out.print(a, " {s}={any}", .{ at.name, at.value });
                try out.append(a, '\n');
            },
            .comment => |c| try out.print(a, "C {any}\n", .{c}),
            .doctype => |d| try out.print(a, "D {?s} {?s} {?s} {}\n", .{ d.name, d.public_id, d.system_id, d.force_quirks }),
            .pi => |p| try out.print(a, "P {s} {any}\n", .{ p.target, p.data }),
            .eof => break,
        }
        // A start tag of a text element switches the state, as the tree
        // builder does, so the runs of RCDATA, RAWTEXT, script data, and
        // PLAINTEXT get their share of the inputs.
        if (tok == .start_tag) {
            const name = tok.start_tag.name;
            const st: ?tk.State = if (std.mem.eql(u8, name, "title") or std.mem.eql(u8, name, "textarea"))
                .rcdata
            else if (std.mem.eql(u8, name, "style") or std.mem.eql(u8, name, "xmp"))
                .rawtext
            else if (std.mem.eql(u8, name, "script"))
                .script_data
            else if (std.mem.eql(u8, name, "plaintext"))
                .plaintext
            else
                null;
            if (st) |s| {
                t.state = s;
                try t.setLastStartTag(name);
            }
        }
    }
    for (t.errors.items) |e| {
        if (e.offset > src.len) return error.ErrorPastEnd;
        try out.print(a, "! {s} {d}\n", .{ e.code.code(), e.offset });
    }
    return out.toOwnedSlice(a);
}

/// The context elements of the fragments.
const contexts = [_]html.builder.Context{
    .{ .name = "body" },              .{ .name = "div" },                           .{ .name = "td" },               .{ .name = "tr" },
    .{ .name = "table" },             .{ .name = "tbody" },                         .{ .name = "caption" },          .{ .name = "colgroup" },
    .{ .name = "select" },            .{ .name = "template" },                      .{ .name = "html" },             .{ .name = "head" },
    .{ .name = "frameset" },          .{ .name = "title" },                         .{ .name = "textarea" },         .{ .name = "script" },
    .{ .name = "style" },             .{ .name = "plaintext" },                     .{ .name = "noscript" },         .{ .name = "form" },
    .{ .ns = .svg, .name = "svg" },   .{ .ns = .svg, .name = "foreignObject" },     .{ .ns = .svg, .name = "desc" }, .{ .ns = .mathml, .name = "math" },
    .{ .ns = .mathml, .name = "mi" }, .{ .ns = .mathml, .name = "annotation-xml" },
};

/// The links of the tree below the document node agree, with no cycle.
/// A list of the nodes whose children are left to check stands for a
/// call stack: a deep tree needs no deep recursion.
fn checkLinks(a: std.mem.Allocator, d: *const html.tree.Document) !void {
    const none = html.tree.none;
    var todo: std.ArrayList(html.tree.Id) = .empty;
    defer todo.deinit(a);
    try todo.append(a, 0);
    var seen: usize = 0;
    while (todo.pop()) |root| {
        var prev: html.tree.Id = none;
        var c = d.get(root).first;
        while (c != none) : (c = d.get(c).next) {
            seen += 1;
            if (seen > d.nodes.items.len) return error.TreeCycle;
            const n = d.get(c);
            if (n.parent != root or n.prev != prev) return error.TreeLinks;
            if (n.kind == .document or n.kind == .fragment) return error.TreeLinks;
            if (n.content != none) {
                if (d.get(n.content).kind != .fragment or d.get(n.content).parent != none) return error.TreeLinks;
                try todo.append(a, n.content);
            }
            try todo.append(a, c);
            prev = c;
        }
        if (d.get(root).last != prev) return error.TreeLinks;
    }
}

fn checkTree(a: std.mem.Allocator, input: []const u8, context: html.builder.Context, scripting: bool) !void {
    var errs: std.ArrayList(html.builder.ParseError) = .empty;
    defer errs.deinit(a);
    for (0..2) |k| {
        var d = try html.tree.Document.init(a);
        defer d.deinit();
        errs.clearRetainingCapacity();
        const opts: html.builder.Options = .{ .scripting = scripting };
        var root: html.tree.Id = 0;
        const count = if (k == 0)
            try html.builder.parse(a, &d, input, opts, &errs)
        else blk: {
            const r = try html.builder.parseFragment(a, &d, input, context, opts, &errs);
            root = r.root;
            break :blk r.errors;
        };
        if (count != errs.items.len) return error.ErrorCount;
        // The serializer walks each tree once (13.3).
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(a);
        try html.serialize.inner(&d, a, root, .{ .scripting = scripting }, &out);
        var j: usize = 1;
        while (j < errs.items.len) : (j += 1) {
            if (errs.items[j].offset < errs.items[j - 1].offset) return error.ErrorOrder;
        }
        try checkLinks(a, &d);
    }
}

fn check(a: std.mem.Allocator, input: []const u8) !void {
    const src = try tk.prepare(a, input);
    defer if (src.ptr != input.ptr) a.free(src);
    const want_src = try prepareRef(a, input);
    defer a.free(want_src);
    if (!std.mem.eql(u8, src, want_src)) return error.PrepareDiffers;
    const fast = try tokens(a, src, true);
    defer a.free(fast);
    const slow = try tokens(a, src, false);
    defer a.free(slow);
    if (!std.mem.eql(u8, fast, slow)) {
        std.debug.print("with runs:\n{s}\nwith no runs:\n{s}\n", .{ fast, slow });
        return error.TokensDiffer;
    }
}

/// A tag of 10 to 60 attributes with names from a few letters: the
/// attributes must be the first of each name in order, with one error
/// for each other one, also past the size at which the tokenizer checks
/// with a hash set.
fn checkAttrs(a: std.mem.Allocator, r: std.Random) !void {
    var src: std.ArrayList(u8) = .empty;
    defer src.deinit(a);
    var want: std.ArrayList([]const u8) = .empty;
    defer {
        for (want.items) |w| a.free(w);
        want.deinit(a);
    }
    try src.appendSlice(a, "<a");
    var dups: usize = 0;
    const n = r.intRangeAtMost(usize, 10, 60);
    for (0..n) |_| {
        var name: [3]u8 = undefined;
        const len = r.intRangeAtMost(usize, 1, 3);
        for (name[0..len]) |*c| c.* = "abcX"[r.uintLessThan(usize, 4)];
        try src.print(a, " {s}={d}", .{ name[0..len], want.items.len });
        const low = try std.ascii.allocLowerString(a, name[0..len]);
        for (want.items) |w| {
            if (std.mem.eql(u8, w, low)) {
                dups += 1;
                a.free(low);
                break;
            }
        } else try want.append(a, low);
    }
    try src.append(a, '>');
    var t = tk.Tokenizer.init(a, src.items);
    defer t.deinit();
    const tok = try t.next();
    if (tok.start_tag.attrs.len != want.items.len) return error.AttrCount;
    for (tok.start_tag.attrs, want.items) |got, w| {
        if (!std.mem.eql(u8, got.name, w)) return error.AttrName;
    }
    if (t.errors.items.len != dups) return error.DuplicateErrors;
}

/// The best time of 3 runs of the tokenizer on n repeats of `pat`.
fn timeOf(a: std.mem.Allocator, io: Io, pat: []const u8, n: usize) !u64 {
    const s = try a.alloc(u8, pat.len * n);
    defer a.free(s);
    for (0..n) |k| @memcpy(s[k * pat.len ..][0..pat.len], pat);
    const src = try tk.prepare(a, s);
    defer if (src.ptr != s.ptr) a.free(src);
    var best: u64 = std.math.maxInt(u64);
    for (0..3) |_| {
        const t0 = Io.Clock.awake.now(io);
        var t = tk.Tokenizer.init(a, src);
        defer t.deinit();
        while (try t.next() != .eof) {}
        best = @min(best, @as(u64, @intCast(t0.untilNow(io, .awake).toNanoseconds())));
    }
    return @max(best, 1);
}

/// The best time of 3 runs on a tag of `n` attributes with distinct
/// names.
fn distinctTime(a: std.mem.Allocator, io: Io, n: usize) !u64 {
    var s: std.ArrayList(u8) = .empty;
    defer s.deinit(a);
    try s.appendSlice(a, "<a");
    for (0..n) |k| try s.print(a, " x{d}", .{k});
    try s.append(a, '>');
    var best: u64 = std.math.maxInt(u64);
    for (0..3) |_| {
        const t0 = Io.Clock.awake.now(io);
        var t = tk.Tokenizer.init(a, s.items);
        defer t.deinit();
        while (try t.next() != .eof) {}
        best = @min(best, @as(u64, @intCast(t0.untilNow(io, .awake).toNanoseconds())));
    }
    return @max(1, best);
}

/// The patterns of the tree builder: deep trees, the scope checks, the
/// list of active formatting elements, the adoption agency, tables, and
/// selects. A pattern is its prefix once and its text n times.
const TreePattern = struct { pre: []const u8 = "", rep: []const u8 };
const tree_patterns = [_]TreePattern{
    .{ .rep = "<div>" },                                      .{ .rep = "<p>" },                          .{ .rep = "<b>" },
    .{ .rep = "<b><div>" },                                   .{ .rep = "<a>x" },                         .{ .rep = "<table><tr><td>" },
    .{ .rep = "<span>" },                                     .{ .rep = "</p>" },                         .{ .rep = "<b>x</b>" },
    .{ .rep = "<i><b><p>" },                                  .{ .rep = "</x>" },                         .{ .rep = "<td>" },
    .{ .rep = "<svg><g>" },                                   .{ .rep = "<math><mi>" },                   .{ .rep = "<template>" },
    .{ .rep = "<li>" },                                       .{ .rep = "<dd><dt>" },                     .{ .rep = "<select><option>" },
    .{ .rep = "<button>" },                                   .{ .rep = "<table>x" },                     .{ .rep = "<font><nobr>" },
    .{ .rep = "<b></div>" },                                  .{ .rep = "<h1>" },                         .{ .rep = "<form><div>" },
    .{ .rep = "<div><li></li>" },                             .{ .rep = "<span></x-y>" },                 .{ .rep = "<x-a></x-b>" },
    .{ .pre = "<p><button>", .rep = "<div>" },                .{ .pre = "<span>", .rep = "<div></div>" }, .{ .pre = "<ul><li>", .rep = "<span><li>" },
    .{ .pre = "<select>", .rep = "<div><optgroup><option>" }, .{ .pre = "<select>", .rep = "<div>" },     .{ .pre = "<select><option>x", .rep = "<selectedcontent></selectedcontent>" },
    .{ .rep = "<select><div>" },                              .{ .rep = "<b><p>x</b>" },                  .{ .rep = "<a><div>" },
};

/// The best time of 3 parses of a pattern with n repeats as a document.
fn treeTime(a: std.mem.Allocator, io: Io, p: TreePattern, n: usize) !u64 {
    const s = try a.alloc(u8, p.pre.len + p.rep.len * n);
    defer a.free(s);
    @memcpy(s[0..p.pre.len], p.pre);
    for (0..n) |k| @memcpy(s[p.pre.len + k * p.rep.len ..][0..p.rep.len], p.rep);
    var best: u64 = std.math.maxInt(u64);
    for (0..3) |_| {
        const t0 = Io.Clock.awake.now(io);
        var d = try html.tree.Document.init(a);
        defer d.deinit();
        _ = try html.builder.parse(a, &d, s, .{}, null);
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(a);
        try html.serialize.inner(&d, a, 0, .{}, &out);
        best = @min(best, @as(u64, @intCast(t0.untilNow(io, .awake).toNanoseconds())));
    }
    return @max(best, 1);
}

/// A document that clones n elements for each of n paragraphs: n^2
/// nodes from 16n bytes, 3 GB at n = 5,000. The parse must stop at its
/// budget with error.DocumentTooLarge.
fn checkBudget(a: std.mem.Allocator) !void {
    var s: std.ArrayList(u8) = .empty;
    defer s.deinit(a);
    const n = 5_000;
    try s.appendSlice(a, "<p>");
    for (0..n) |k| try s.print(a, "<b x={d}>", .{k});
    for (0..n) |_| try s.appendSlice(a, "</p><p>x");
    var d = try html.tree.Document.init(a);
    defer d.deinit();
    if (html.builder.parse(a, &d, s.items, .{}, null)) |_| return error.NoBudget else |e| switch (e) {
        error.DocumentTooLarge => {},
        else => return e,
    }
}

/// A document nested 200,000 deep: the parse and the walk of its links
/// use no deep call stack. (A dump of it in the form of the tests is
/// 40 GB of indent.)
fn checkDepth(a: std.mem.Allocator) !void {
    const n = 200_000;
    const s = try a.alloc(u8, 5 * n);
    defer a.free(s);
    for (0..n) |k| @memcpy(s[5 * k ..][0..5], "<div>");
    var d = try html.tree.Document.init(a);
    defer d.deinit();
    _ = try html.builder.parse(a, &d, s, .{}, null);
    try checkLinks(a, &d);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(a);
    try html.serialize.inner(&d, a, 0, .{}, &out);
    if (out.items.len != 11 * n + "<html><head></head><body></body></html>".len) return error.DeepSerialize;
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var count: u64 = std.math.maxInt(u64);
    var seconds: u64 = 10;
    var seed: u64 = 1;
    var k: usize = 1;
    while (k + 1 < args.len) : (k += 2) {
        const v = try std.fmt.parseInt(u64, args[k + 1], 10);
        if (std.mem.eql(u8, args[k], "--seconds")) seconds = v else if (std.mem.eql(u8, args[k], "--count")) count = v else if (std.mem.eql(u8, args[k], "--seed")) seed = v else {
            std.debug.print("usage: html-fuzz [--seconds N] [--count N] [--seed N]\n", .{});
            std.process.exit(2);
        }
    }
    if (count != std.math.maxInt(u64) and k == args.len) seconds = std.math.maxInt(u64);
    var dbg: std.heap.DebugAllocator(.{}) = .init;
    const a = dbg.allocator();
    var buf: std.ArrayList(u8) = .empty;
    const start = Io.Clock.awake.now(io);
    var i: u64 = 0;
    while (i < count) : (i += 1) {
        if (i % 256 == 0) {
            const secs = @divFloor(start.untilNow(io, .awake).toNanoseconds(), std.time.ns_per_s);
            if (secs >= seconds) break;
        }
        // One seed for each input, so a failure gives its input again.
        var prng = std.Random.DefaultPrng.init(seed +% i);
        try gen(prng.random(), &buf, a);
        checkAttrs(a, prng.random()) catch |e| {
            std.debug.print("seed {d}: {s} in a tag of many attributes\n", .{ seed +% i, @errorName(e) });
            std.process.exit(1);
        };
        check(a, buf.items) catch |e| {
            std.debug.print("seed {d}: {s}\n{any}\n", .{ seed +% i, @errorName(e), buf.items });
            std.process.exit(1);
        };
        const context = contexts[prng.random().uintLessThan(usize, contexts.len)];
        checkTree(a, buf.items, context, prng.random().boolean()) catch |e| {
            std.debug.print("seed {d}: {s} in the tree, context {s}\n{any}\n", .{ seed +% i, @errorName(e), context.name, buf.items });
            std.process.exit(1);
        };
    }
    const patterns = [_][]const u8{
        "a",          "<a b=c ",    "<a b c d ", "<a b=\"",       "&amp",     "&#x41", "&a",   "<!--",
        "<!-- a --!", "<!DOCTYPE ", "<![CDATA[", "</",            "<?x ",     "<a ",
        "é",
        "\x00",       "&notin",     "<a b='&am", "<!-- - -- ---", "</a b=c ", "x\r\n", "\xff",
    };
    for (patterns) |p| {
        // A time can jump on a busy machine: a pattern fails when two
        // measures in a row grow faster than the input.
        for (0..2) |round| {
            const small = try timeOf(a, io, p, 20_000);
            const big = try timeOf(a, io, p, 40_000);
            if (big <= small * 3 or big <= 2_000_000) break;
            if (round == 1) {
                std.debug.print("pattern {any}: {d} ns for 20000 repeats, {d} ns for 40000\n", .{ p, small, big });
                std.process.exit(1);
            }
        }
    }
    // A tag of distinct attribute names: the check of duplicates must
    // take linear time.
    for (0..2) |round| {
        const few = try distinctTime(a, io, 20_000);
        const many = try distinctTime(a, io, 40_000);
        if (many <= few * 3 or many <= 2_000_000) break;
        if (round == 1) {
            std.debug.print("distinct attributes: {d} ns for 20000, {d} ns for 40000\n", .{ few, many });
            std.process.exit(1);
        }
    }
    checkBudget(a) catch |e| {
        std.debug.print("a document of n^2 clones: {s}\n", .{@errorName(e)});
        std.process.exit(1);
    };
    checkDepth(a) catch |e| {
        std.debug.print("a deep document: {s}\n", .{@errorName(e)});
        std.process.exit(1);
    };
    // Each slow pattern is printed before the exit.
    var slow: usize = 0;
    for (tree_patterns) |p| {
        for (0..2) |round| {
            const small = try treeTime(a, io, p, 5_000);
            const big = try treeTime(a, io, p, 10_000);
            if (big <= small * 3 or big <= 2_000_000) break;
            if (round == 1) {
                std.debug.print("tree pattern \"{s}\" then \"{s}\": {d} ns for 5000 repeats, {d} ns for 10000\n", .{ p.pre, p.rep, small, big });
                slow += 1;
            }
        }
    }
    if (slow > 0) std.process.exit(1);
    buf.deinit(a);
    if (dbg.deinit() == .leak) {
        std.debug.print("leak\n", .{});
        std.process.exit(1);
    }
    std.debug.print("html-fuzz: {d} inputs, {d} patterns: ok\n", .{ i, patterns.len + tree_patterns.len });
}
