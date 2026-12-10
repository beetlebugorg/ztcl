//! The conformance runner of the HTML parser (src/html/), on the test
//! files of html5lib-tests in tests/html5lib/ (docs/references/html.md).
//! `zig build html-test` runs it after the unit tests:
//!
//!   zig build html-test -- [-v] [NAME...]
//!
//! With NAMEs, it runs only the files whose names have one of them, such
//! as `test3`.
//!
//! It reads the `.test` files of `tokenizer/`: JSON with a list `tests`. Each test runs once for each of its initial states, with its
//! last start tag. The tokens must be the tokens of `output`, with the
//! character tokens next to each other joined, and the codes of the
//! parse errors must be the codes of `errors`, in order. A difference in
//! the line or the column of an error is counted apart and fails too.
//! With `doubleEscaped`, each `\uHHHH` of the input and the output is a
//! code point: a lone surrogate becomes WTF-8, as the parser keeps it.
//!
//! It prints each failure with -v, and a count for each file, and exits
//! with 1 when a test fails.
//!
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
    var tdir = try root.openDir(io, "tokenizer", .{ .iterate = true });
    defer tdir.close(io);
    var files: std.ArrayList([]const u8) = .empty;
    var it = tdir.iterate();
    while (try it.next(io)) |e| {
        if (e.kind != .file or !std.mem.endsWith(u8, e.name, ".test")) continue;
        if (names.items.len > 0) {
            var want = false;
            for (names.items) |n| {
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
    var fails: usize = 0;
    var total: usize = 0;
    for (files.items) |f| try tokenizerFile(gpa, io, tdir, f, verbose, &fails, &total);
    std.debug.print("all: {d} runs, {d} failed\n", .{ total, fails });
    if (fails > 0) std.process.exit(1);
}
