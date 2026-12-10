//! The conformance runner of the HTML parser (src/html/), on the test
//! files of html5lib-tests in tests/html5lib/ (docs/references/html.md).
//! `zig build html-test` runs it after the unit tests:
//!
//!   zig build html-test -- [-v] [NAME...]
//!
//! With NAMEs, it runs only the files whose names have one of them, such
//! as `test3`.
//!
//! It reads the `.test` files of `tokenizer/`: JSON with a list `tests`.
//! Each test runs once for each of its initial states, with its last
//! start tag. The tokens must be the tokens of `output`, with the
//! character tokens next to each other joined, and the codes of the
//! parse errors must be the codes of `errors`, in order. A difference in
//! the line or the column of an error is counted apart and fails too.
//! With `doubleEscaped`, each `\uHHHH` of the input and the output is a
//! code point: a lone surrogate becomes WTF-8, as the parser keeps it.
//!
//! Then it reads the `.dat` files of `tree-construction/` (the format
//! of tree-construction/README.md of WPT). Each case parses its data as
//! a document, or with `#document-fragment` as the content of its
//! context element, with the scripting flag of `#script-on` or
//! `#script-off`, else once with each. Its tree must be the tree of
//! `#document`. The files `scripted_*.dat` are skipped: their trees need
//! a script to run.
//!
//! The number of parse errors, of the tokenizer and of the builder, is
//! counted apart: it must be the number of lines of `#errors`, or of
//! `#errors` and `#new-errors`. A file whose cases list no error at all
//! gives no count to check. Some cases list fewer errors than the
//! standard asks for, so a wrong number fails no test.
//!
//! It prints each failure with -v, and each wrong number of errors with
//! its errors, and a count for each file. It exits with 1 when a test
//! fails.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const html = @import("html");
const tk = html.tokenizer;
const Allocator = std.mem.Allocator;
const Value = std.json.Value;

/// The text of `s` with each `\uHHHH` as its code point. A pair of
/// surrogates is one code point.
fn unescape(a: Allocator, s: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) {
        if (s[i] == '\\' and i + 6 <= s.len and s[i + 1] == 'u') {
            var c: u21 = try std.fmt.parseInt(u21, s[i + 2 .. i + 6], 16);
            i += 6;
            if (c >= 0xd800 and c <= 0xdbff and i + 6 <= s.len and s[i] == '\\' and s[i + 1] == 'u') {
                const lo = std.fmt.parseInt(u21, s[i + 2 .. i + 6], 16) catch 0;
                if (lo >= 0xdc00 and lo <= 0xdfff) {
                    c = 0x10000 + ((c - 0xd800) << 10) + (lo - 0xdc00);
                    i += 6;
                }
            }
            var buf: [4]u8 = undefined;
            const n = tk.encode(c, &buf);
            try out.appendSlice(a, buf[0..n]);
        } else {
            try out.append(a, s[i]);
            i += 1;
        }
    }
    return out.items;
}

fn str(a: Allocator, v: Value, esc: bool) ![]const u8 {
    return switch (v) {
        .string => |s| if (esc) try unescape(a, s) else s,
        .null => "\x01null",
        else => error.BadTest,
    };
}

const Attr = struct {
    name: []const u8,
    value: []const u8,
    fn less(_: void, x: Attr, y: Attr) bool {
        return std.mem.lessThan(u8, x.name, y.name);
    }
};

fn tagLine(a: Allocator, kind: u8, name: []const u8, attrs: []Attr, sc: bool) ![]const u8 {
    std.mem.sort(Attr, attrs, {}, Attr.less);
    var out: std.ArrayList(u8) = .empty;
    try out.print(a, "{c}|{s}|", .{ kind, name });
    for (attrs) |at| try out.print(a, "{s}={s}\x00", .{ at.name, at.value });
    if (sc) try out.appendSlice(a, "|sc");
    return out.items;
}

/// The lines of the expected tokens of `output`.
fn expected(a: Allocator, output: []const Value, esc: bool) !std.ArrayList([]const u8) {
    var lines: std.ArrayList([]const u8) = .empty;
    var chars: std.ArrayList(u8) = .empty;
    for (output) |tv| {
        const t = tv.array.items;
        const kind = t[0].string;
        if (std.mem.eql(u8, kind, "Character")) {
            try chars.appendSlice(a, try str(a, t[1], esc));
            continue;
        }
        if (chars.items.len > 0) {
            try lines.append(a, try std.fmt.allocPrint(a, "C|{s}", .{chars.items}));
            chars = .empty;
        }
        if (std.mem.eql(u8, kind, "StartTag")) {
            var attrs: std.ArrayList(Attr) = .empty;
            var it = t[2].object.iterator();
            while (it.next()) |e| try attrs.append(a, .{ .name = if (esc) try unescape(a, e.key_ptr.*) else e.key_ptr.*, .value = try str(a, e.value_ptr.*, esc) });
            const sc = t.len > 3 and t[3] == .bool and t[3].bool;
            try lines.append(a, try tagLine(a, 'S', try str(a, t[1], esc), attrs.items, sc));
        } else if (std.mem.eql(u8, kind, "EndTag")) {
            try lines.append(a, try std.fmt.allocPrint(a, "E|{s}", .{try str(a, t[1], esc)}));
        } else if (std.mem.eql(u8, kind, "Comment")) {
            try lines.append(a, try std.fmt.allocPrint(a, "M|{s}", .{try str(a, t[1], esc)}));
        } else if (std.mem.eql(u8, kind, "DOCTYPE")) {
            try lines.append(a, try std.fmt.allocPrint(a, "D|{s}|{s}|{s}|{}", .{ try str(a, t[1], esc), try str(a, t[2], esc), try str(a, t[3], esc), t[4].bool }));
        } else if (std.mem.eql(u8, kind, "ProcessingInstruction")) {
            try lines.append(a, try std.fmt.allocPrint(a, "P|{s}|{s}", .{ try str(a, t[1], esc), try str(a, t[2], esc) }));
        } else return error.BadTest;
    }
    if (chars.items.len > 0) try lines.append(a, try std.fmt.allocPrint(a, "C|{s}", .{chars.items}));
    return lines;
}

const Run = struct {
    lines: std.ArrayList([]const u8) = .empty,
    errors: std.ArrayList([]const u8) = .empty,
    positions: std.ArrayList([2]usize) = .empty,
};

fn tokenize(a: Allocator, input: []const u8, state: tk.State, last: ?[]const u8) !Run {
    const src = try tk.prepare(a, input);
    var t = tk.Tokenizer.init(a, src);
    t.state = state;
    if (last) |l| try t.setLastStartTag(l);
    var r: Run = .{};
    var chars: std.ArrayList(u8) = .empty;
    while (true) {
        const tok = try t.next();
        if (tok == .character) {
            try chars.appendSlice(a, tok.character);
            continue;
        }
        if (chars.items.len > 0) {
            try r.lines.append(a, try std.fmt.allocPrint(a, "C|{s}", .{chars.items}));
            chars = .empty;
        }
        switch (tok) {
            .character => unreachable,
            .eof => break,
            .start_tag, .end_tag => |tag| {
                var attrs: std.ArrayList(Attr) = .empty;
                if (tok == .start_tag) for (tag.attrs) |at| try attrs.append(a, .{ .name = try a.dupe(u8, at.name), .value = try a.dupe(u8, at.value) });
                const line = if (tok == .start_tag)
                    try tagLine(a, 'S', tag.name, attrs.items, tag.self_closing)
                else
                    try std.fmt.allocPrint(a, "E|{s}", .{tag.name});
                try r.lines.append(a, line);
            },
            .comment => |d| try r.lines.append(a, try std.fmt.allocPrint(a, "M|{s}", .{d})),
            .doctype => |d| try r.lines.append(a, try std.fmt.allocPrint(a, "D|{s}|{s}|{s}|{}", .{ d.name orelse "\x01null", d.public_id orelse "\x01null", d.system_id orelse "\x01null", !d.force_quirks })),
            .pi => |p| try r.lines.append(a, try std.fmt.allocPrint(a, "P|{s}|{s}", .{ p.target, p.data })),
        }
    }
    for (t.errors.items) |e| {
        try r.errors.append(a, e.code.code());
        const lc = t.lineCol(e.offset);
        try r.positions.append(a, .{ lc.line, lc.col });
    }
    return r;
}

fn stateOf(name: []const u8) !tk.State {
    const map = .{
        .{ "Data state", tk.State.data },
        .{ "PLAINTEXT state", tk.State.plaintext },
        .{ "RCDATA state", tk.State.rcdata },
        .{ "RAWTEXT state", tk.State.rawtext },
        .{ "Script data state", tk.State.script_data },
        .{ "CDATA section state", tk.State.cdata_section },
    };
    inline for (map) |m| if (std.mem.eql(u8, name, m[0])) return m[1];
    return error.BadTest;
}

fn eqLines(x: []const []const u8, y: []const []const u8) bool {
    if (x.len != y.len) return false;
    for (x, y) |p, q| if (!std.mem.eql(u8, p, q)) return false;
    return true;
}

fn printLines(label: []const u8, lines: []const []const u8) void {
    std.debug.print("    {s}:", .{label});
    for (lines) |l| std.debug.print(" [{f}]", .{std.zig.fmtString(l)});
    std.debug.print("\n", .{});
}

fn tokenizerFile(gpa: Allocator, io: std.Io, dir: std.Io.Dir, path: []const u8, verbose: bool, fails: *usize, total: *usize) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const text = try dir.readFileAlloc(io, path, a, .unlimited);
    const doc = try std.json.parseFromSliceLeaky(Value, a, text, .{});
    const tests = doc.object.get("tests") orelse return;
    var pass: usize = 0;
    var fail: usize = 0;
    for (tests.array.items) |tv| {
        const o = tv.object;
        const esc = if (o.get("doubleEscaped")) |d| d.bool else false;
        const input = try str(a, o.get("input").?, esc);
        const want = try expected(a, o.get("output").?.array.items, esc);
        var want_errors: std.ArrayList([]const u8) = .empty;
        var want_pos: std.ArrayList([2]usize) = .empty;
        if (o.get("errors")) |ev| for (ev.array.items) |e| {
            try want_errors.append(a, e.object.get("code").?.string);
            try want_pos.append(a, .{ @intCast(e.object.get("line").?.integer), @intCast(e.object.get("col").?.integer) });
        };
        const last: ?[]const u8 = if (o.get("lastStartTag")) |l| l.string else null;
        var states: std.ArrayList([]const u8) = .empty;
        if (o.get("initialStates")) |s| {
            for (s.array.items) |x| try states.append(a, x.string);
        } else try states.append(a, "Data state");
        for (states.items) |sname| {
            const r = try tokenize(a, input, try stateOf(sname), last);
            const ok_tokens = eqLines(r.lines.items, want.items);
            const ok_errors = eqLines(r.errors.items, want_errors.items);
            var ok_pos = ok_errors;
            if (ok_errors) for (r.positions.items, want_pos.items) |p, q| {
                if (p[0] != q[0] or p[1] != q[1]) ok_pos = false;
            };
            if (ok_tokens and ok_errors and ok_pos) {
                pass += 1;
                continue;
            }
            fail += 1;
            if (verbose) {
                std.debug.print("FAIL {s}: {s} ({s})\n", .{ std.fs.path.basename(path), o.get("description").?.string, sname });
                std.debug.print("    input: [{f}]\n", .{std.zig.fmtString(input)});
                if (!ok_tokens) {
                    printLines("want", want.items);
                    printLines("got ", r.lines.items);
                }
                if (!ok_errors) {
                    printLines("want errors", want_errors.items);
                    printLines("got errors ", r.errors.items);
                } else if (!ok_pos) {
                    std.debug.print("    positions:", .{});
                    for (r.errors.items, r.positions.items, want_pos.items) |e, p, q| std.debug.print(" {s} got {d}:{d} want {d}:{d};", .{ e, p[0], p[1], q[0], q[1] });
                    std.debug.print("\n", .{});
                }
            }
        }
    }
    std.debug.print("{s}: {d} passed, {d} failed\n", .{ std.fs.path.basename(path), pass, fail });
    fails.* += fail;
    total.* += pass + fail;
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const a = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(a);
    if (args.len < 2) {
        std.debug.print("usage: html5lib DIR [-v] [NAME...]\n", .{});
        std.process.exit(2);
    }
    var verbose = false;
    var names: std.ArrayList([]const u8) = .empty;
    for (args[2..]) |f| {
        if (std.mem.eql(u8, f, "-v")) verbose = true else try names.append(a, f);
    }
    var root = try std.Io.Dir.cwd().openDir(io, args[1], .{});
    defer root.close(io);
    var fails: usize = 0;
    var total: usize = 0;
    var tdir = try root.openDir(io, "tokenizer", .{ .iterate = true });
    defer tdir.close(io);
    for ((try listFiles(a, io, tdir, ".test", names.items)).items) |f| try tokenizerFile(gpa, io, tdir, f, verbose, &fails, &total);
    var stats: TreeStats = .{};
    var cdir = try root.openDir(io, "tree-construction", .{ .iterate = true });
    defer cdir.close(io);
    for ((try listFiles(a, io, cdir, ".dat", names.items)).items) |f| {
        if (std.mem.startsWith(u8, f, "scripted_")) continue;
        try treeFile(gpa, io, cdir, f, verbose, &stats);
    }
    std.debug.print("tree-construction: {d} passed, {d} failed, {d} with a wrong number of errors\n", .{ stats.pass, stats.fail, stats.err_count });
    fails += stats.fail;
    total += stats.pass + stats.fail;
    std.debug.print("all: {d} runs, {d} failed\n", .{ total, fails });
    if (fails > 0) std.process.exit(1);
}

fn listFiles(a: Allocator, io: std.Io, dir: std.Io.Dir, ext: []const u8, names: []const []const u8) !std.ArrayList([]const u8) {
    var files: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (try it.next(io)) |e| {
        if (e.kind != .file or !std.mem.endsWith(u8, e.name, ext)) continue;
        if (names.len > 0) {
            var want = false;
            for (names) |n| {
                if (std.mem.indexOf(u8, e.name, n) != null) want = true;
            }
            if (!want) continue;
        }
        try files.append(a, try a.dupe(u8, e.name));
    }
    std.mem.sort([]const u8, files.items, {}, struct {
        fn less(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.less);
    return files;
}

const TreeStats = struct { pass: usize = 0, fail: usize = 0, err_count: usize = 0 };

const Case = struct {
    data: []const u8,
    /// The lines of `#errors`, and of `#new-errors`.
    errors: usize,
    new_errors: usize,
    fragment: ?[]const u8,
    script: ?bool,
    document: []const u8,
};

/// The cases of a `.dat` file. A case starts at a line `#data` (or
/// `#description`) after an empty line, so a text node of `#document`
/// can have empty lines.
fn cases(a: Allocator, text: []const u8) !std.ArrayList(Case) {
    var out: std.ArrayList(Case) = .empty;
    var lines: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |l| try lines.append(a, l);
    var i: usize = 0;
    while (i < lines.items.len) {
        while (i < lines.items.len and !std.mem.eql(u8, lines.items[i], "#data")) i += 1;
        if (i >= lines.items.len) break;
        i += 1;
        var c: Case = .{ .data = "", .errors = 0, .new_errors = 0, .fragment = null, .script = null, .document = "" };
        var data: std.ArrayList(u8) = .empty;
        var first = true;
        while (i < lines.items.len and !std.mem.eql(u8, lines.items[i], "#errors")) : (i += 1) {
            if (!first) try data.append(a, '\n');
            first = false;
            try data.appendSlice(a, lines.items[i]);
        }
        c.data = data.items;
        i += 1;
        var section: enum { errors, new_errors, other } = .errors;
        while (i < lines.items.len and !std.mem.eql(u8, lines.items[i], "#document")) : (i += 1) {
            const l = lines.items[i];
            if (std.mem.eql(u8, l, "#new-errors")) {
                section = .new_errors;
            } else if (std.mem.eql(u8, l, "#document-fragment")) {
                i += 1;
                c.fragment = lines.items[i];
                section = .other;
            } else if (std.mem.eql(u8, l, "#script-on")) {
                c.script = true;
                section = .other;
            } else if (std.mem.eql(u8, l, "#script-off")) {
                c.script = false;
                section = .other;
            } else if (section == .errors and l.len > 0) {
                c.errors += 1;
            } else if (section == .new_errors and l.len > 0) {
                c.new_errors += 1;
            }
        }
        i += 1;
        var doc: std.ArrayList(u8) = .empty;
        while (i < lines.items.len) : (i += 1) {
            const l = lines.items[i];
            const end = i + 1 >= lines.items.len or (l.len == 0 and i + 1 < lines.items.len and
                (std.mem.eql(u8, lines.items[i + 1], "#data") or std.mem.eql(u8, lines.items[i + 1], "#description")));
            if (end) break;
            try doc.appendSlice(a, l);
            try doc.append(a, '\n');
        }
        // A blank line at the end of the file is no line of the tree.
        while (std.mem.endsWith(u8, doc.items, "\n\n")) doc.items.len -= 1;
        c.document = doc.items;
        try out.append(a, c);
    }
    return out;
}

/// The context of `#document-fragment`: `td`, or `svg path`, or
/// `math mi`.
fn contextOf(line: []const u8) html.builder.Context {
    const trimmed = std.mem.trimEnd(u8, line, " \r");
    if (std.mem.indexOfScalar(u8, trimmed, ' ')) |sp| {
        const ns: html.tree.Ns = if (std.mem.eql(u8, trimmed[0..sp], "svg")) .svg else .mathml;
        return .{ .ns = ns, .name = trimmed[sp + 1 ..] };
    }
    return .{ .name = trimmed };
}

fn treeFile(gpa: Allocator, io: std.Io, dir: std.Io.Dir, path: []const u8, verbose: bool, stats: *TreeStats) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const text = try dir.readFileAlloc(io, path, a, .unlimited);
    var pass: usize = 0;
    var file_errs: usize = 0;
    var fail: usize = 0;
    const all = (try cases(a, text)).items;
    // A file whose cases list no error at all, such as
    // processing-instructions.dat, gives no count to check.
    var check_errors = false;
    for (all) |c| {
        if (c.errors + c.new_errors > 0) check_errors = true;
    }
    for (all) |c| {
        const modes: []const bool = if (c.script) |s| (if (s) &.{true} else &.{false}) else &.{ false, true };
        for (modes) |scripting| {
            var doc = try html.tree.Document.init(gpa);
            defer doc.deinit();
            var errs: std.ArrayList(html.builder.ParseError) = .empty;
            defer errs.deinit(gpa);
            const opts: html.builder.Options = .{ .scripting = scripting };
            var root: html.tree.Id = 0;
            var n_err: usize = undefined;
            if (c.fragment) |f| {
                const r = try html.builder.parseFragment(gpa, &doc, c.data, contextOf(f), opts, &errs);
                root = r.root;
                n_err = r.errors;
            } else {
                n_err = try html.builder.parse(gpa, &doc, c.data, opts, &errs);
            }
            var out: std.ArrayList(u8) = .empty;
            defer out.deinit(gpa);
            try doc.dump(gpa, root, &out);
            const ok_tree = std.mem.eql(u8, out.items, c.document);
            if (ok_tree) {
                pass += 1;
                if (check_errors and n_err != c.errors and n_err != c.errors + c.new_errors) {
                    stats.err_count += 1;
                    file_errs += 1;
                    if (verbose) {
                        std.debug.print("ERRORS {s}: [{f}] (scripting {}) want {d} or {d}, got {d}:", .{ path, std.zig.fmtString(c.data), scripting, c.errors, c.errors + c.new_errors, n_err });
                        for (errs.items) |e| std.debug.print(" {s}@{d}", .{ e.code, e.offset });
                        std.debug.print("\n", .{});
                    }
                }
                continue;
            }
            fail += 1;
            if (verbose) {
                std.debug.print("FAIL {s}: [{f}] (scripting {})\n--- want\n{s}--- got\n{s}", .{ path, std.zig.fmtString(c.data), scripting, c.document, out.items });
            }
        }
    }
    std.debug.print("{s}: {d} passed, {d} failed, {d} with a wrong number of errors\n", .{ path, pass, fail, file_errs });
    stats.pass += pass;
    stats.fail += fail;
}
