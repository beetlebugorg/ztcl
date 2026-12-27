//! The tests of completion and signature help of `ztcl lsp`. A `|` in
//! the text of a test is the cursor.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const json = std.json;
const lsp = @import("lsp.zig");
const complete = @import("lsp_complete.zig");
const t = std.testing;

/// The answer of `method` for `text`, in memory of `a`.
fn ask(a: std.mem.Allocator, method: []const u8, text: []const u8, extra: []const u8) !json.Value {
    var s = lsp.Server.init(t.allocator, null);
    defer s.deinit();
    try s.addWorkspaceText("/ws/lib.tcl", "# Loads a file. Slowly.\nproc load_file {path {mode r} args} {}\nnamespace eval util { proc helper {x} {}\n proc lsort {mine} {} }\nproc puts {other} {}\n");
    const at = std.mem.findScalar(u8, text, '|').?;
    const src = try std.mem.concat(a, u8, &.{ text[0..at], text[at + 1 ..] });
    const line = std.mem.countScalar(u8, src[0..at], '\n');
    const start = if (std.mem.findScalarLast(u8, src[0..at], '\n')) |n| n + 1 else 0;
    const character = try std.unicode.calcUtf16LeLen(src[start..at]);
    var out: std.Io.Writer.Allocating = .init(a);
    _ = try s.handle("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{}}", &out.writer);
    _ = try s.handle(try std.fmt.allocPrint(a,
        \\{{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{{"textDocument":{{"uri":"file:///ws/a.tcl","text":{f}}}}}}}
    , .{json.fmt(src, .{})}), &out.writer);
    out.clearRetainingCapacity();
    _ = try s.handle(try std.fmt.allocPrint(a,
        \\{{"jsonrpc":"2.0","id":2,"method":"textDocument/{s}","params":{{"textDocument":{{"uri":"file:///ws/a.tcl"}},"position":{{"line":{d},"character":{d}}}{s}}}}}
    , .{ method, line, character, extra }), &out.writer);
    const all = out.written();
    const body = all[std.mem.find(u8, all, "\r\n\r\n").? + 4 ..];
    return (try json.parseFromSliceLeaky(json.Value, a, body, .{})).object.get("result").?;
}

/// The labels of a completion, with a space between them.
fn labels(text: []const u8, extra: []const u8, want: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try ask(a, "completion", text, extra);
    var out: std.ArrayList(u8) = .empty;
    if (r == .object) for (r.object.get("items").?.array.items) |x| {
        if (out.items.len > 0) try out.append(a, ' ');
        try out.appendSlice(a, x.object.get("label").?.string);
    };
    t.expectEqualStrings(want, out.items) catch |e| {
        std.debug.print("text: {s}\n", .{text});
        return e;
    };
}

/// The active signature with its active parameter in `<>`.
fn sig(text: []const u8, want: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try ask(a, "signatureHelp", text, "");
    var got: []const u8 = "none";
    if (r == .object) {
        const o = r.object;
        const x = o.get("signatures").?.array.items[@intCast(o.get("activeSignature").?.integer)].object;
        got = x.get("label").?.string;
        if (o.get("activeParameter")) |p| {
            const at = x.get("parameters").?.array.items[@intCast(p.integer)].object.get("label").?.array.items;
            const from: usize = @intCast(at[0].integer);
            const to: usize = @intCast(at[1].integer);
            got = try std.fmt.allocPrint(a, "{s}<{s}>{s}", .{ got[0..from], got[from..to], got[to..] });
        }
    }
    t.expectEqualStrings(want, got) catch |e| {
        std.debug.print("text: {s}\n", .{text});
        return e;
    };
}

test "lsp completion: commands and procs (#1165)" {
    try labels("lsor|", "", "lsort");
    try labels("load_|", "", "load_file");
    try labels("proc my_new {} {}\nputs [my_|", "", "my_new");
    try labels("::load_|", "", "::load_file");
    try labels("::lsor|", "", "::lsort");
    // A name of the namespace around the cursor needs no prefix.
    try labels("namespace eval util {\n    proc go {} {\n        help|", "", "helper");
    try labels("namespace eval util { proc go {} {} }\nutil::h|", "", "util::helper");
    // A command starts after `[`, `;`, `{`, and a new line.
    try labels("if {1} {lsor|}", "", "lsort");
    try labels("set x [string length [lsor|", "", "lsort");
    try labels("puts a; lsor|", "", "lsort");
    try labels("set x \"a [lsor|", "", "lsort");
    // No list in a comment, in a string, and for an argument.
    try labels("# lsor|", "", "");
    try labels("puts \"lsor|", "", "");
    try labels("puts lsor|", "", "");
    // A space at the start of a line opens no list of all commands.
    try labels("proc x {} {\n    |", ",\"context\":{\"triggerKind\":2,\"triggerCharacter\":\" \"}", "");
}

test "lsp completion: subcommands and options (#1165)" {
    try labels("string rev|", "", "reverse");
    try labels("dict wi|", "", "with");
    try labels("lsort -inc|", "", "-increasing");
    try labels("lsort -integer -uni|", "", "-unique");
    try labels("string length -gr|", "", "-grapheme");
    try labels("string reverse rev|", "", "");
    // A proc hides the built-in command.
    try labels("namespace eval util {\n lsort -inc|", "", "");
}

test "lsp completion: variables (#1165)" {
    try labels("proc f {alpha {beta {a b}} args} {\n set also 3\n puts $a|", "", "alpha args also");
    try labels("proc f {alpha {beta {a b}} args} {\n puts ${b|", "", "beta");
    try labels("proc f {} {\n foreach item $list {}\n puts \"$it|", "", "item");
    // Not the variables of another proc.
    try labels("proc f {} { set inner 1 }\nset outer 2\nputs $|", "", "outer");
    try labels("set cost 1\nputs \\$co|", "", "");
}

test "lsp signature help (#1165)" {
    try sig("lsort |", "lsort ?OPTION ...? <LIST>");
    try sig("lsort -in|", "lsort <?OPTION ...?> LIST");
    try sig("string range $s |", "string range STRING <FIRST> LAST");
    try sig("string ran|", "string <SUBCOMMAND> ?ARG ...?");
    try sig("load_file |", "load_file <path> ?mode? ?args ...?");
    try sig("load_file a |", "load_file path <?mode?> ?args ...?");
    try sig("load_file a r 1 2 |", "load_file path ?mode? <?args ...?>");
    // Too many words: no argument has a mark.
    try sig("namespace eval util { helper 1 |", "helper x");
    try sig("socket -server go |", "socket -server COMMAND ?-myaddr ADDR? <PORT>");
    try sig("set x [string length |", "string length <STRING>");
    try sig("puts \"a [string length |]\"", "string length <STRING>");
    try sig("string length \"a b|", "string length <STRING>");
    // A proc hides a built-in command only from an open file.
    try sig("puts |", "puts ?-nonewline? <?CHAN?> STRING");
    try sig("proc puts {mine} {}\nputs |", "puts <mine>");
    try sig("no_such_command |", "none");
    try sig("lsort|", "none");
    try sig("# lsort |", "none");
}

test "lsp completion: the edit replaces the word up to the cursor" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const r = try ask(arena.allocator(), "completion", "puts \u{1f600}; ::util::he|", "");
    const edit = r.object.get("items").?.array.items[0].object.get("textEdit").?.object;
    try t.expectEqualStrings("::util::helper", edit.get("newText").?.string);
    const range = edit.get("range").?.object;
    try t.expectEqual(@as(i64, 9), range.get("start").?.object.get("character").?.integer);
    try t.expectEqual(@as(i64, 19), range.get("end").?.object.get("character").?.integer);
}

test "lsp: the scanner of the cursor recovers and has no fault on broken text" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // A missing `]` and a missing `"` end with their block.
    const broken = "proc a {} {\n  puts [string length abc\n}\nproc b {} {\n  puts \"abc\n}\nlsort x ";
    const c = try complete.cursorAt(a, broken, broken.len);
    try t.expectEqual(@as(usize, 2), c.words.len);
    try t.expectEqualStrings("lsort", c.words[0]);
    try t.expect(c.params == null);

    var prng: std.Random.DefaultPrng = .init(1165);
    const rnd = prng.random();
    const parts = [_][]const u8{ "{", "}", "[", "]", "\"", "\\", "\n", "\r\n", " ", ";", "#", "$", "${", "proc", "namespace", "eval", "a", "string", "-x", "\u{1f600}", "::" };
    for (0..3000) |_| {
        var text: std.ArrayList(u8) = .empty;
        for (0..rnd.uintLessThan(usize, 30)) |_| try text.appendSlice(a, parts[rnd.uintLessThan(usize, parts.len)]);
        for (0..text.items.len + 1) |off| {
            const x = try complete.cursorAt(a, text.items, off);
            try t.expect(x.start <= off and x.body <= off);
        }
        _ = arena.reset(.retain_capacity);
    }
}
