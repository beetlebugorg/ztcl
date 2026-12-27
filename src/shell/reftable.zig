//! The command table of the reference (docs/reference/*.tcl) for the
//! shell: the synopsis, the subcommands, and the options of each
//! command, with the first sentence of each description.
//!
//! The build makes `reference.txt` with `tools/build/reftable.zig` from
//! the files of `docs/reference/`, and the file is not in git. An entry
//! starts with a line `== NAME ALIAS...`. The lines after it are `syn:
//! TEXT`, `does: SENTENCE`, `ex: CODE => RESULT`, `sub: SYNTAX | TEXT`,
//! and `opt: OPTION ARGS | TEXT`.
//!
//! `ztcl doc` prints an entry with `page`, and lists the entries with
//! `allNames`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub const table = @embedFile("reference.txt");

/// The lines of the entry of the command `name`, or null. A leading
/// `::` of the name does not count.
pub fn entry(name: []const u8) ?[]const u8 {
    const want = if (std.mem.startsWith(u8, name, "::")) name[2..] else name;
    if (want.len == 0) return null;
    // Each entry starts at a line `== `, after the line of the comment.
    var at = std.mem.indexOf(u8, table, "\n== ") orelse return null;
    while (at < table.len) {
        const h = at + 4;
        const eol = std.mem.indexOfScalarPos(u8, table, h, '\n') orelse table.len;
        const next = std.mem.indexOfPos(u8, table, eol, "\n== ") orelse table.len;
        // A checkout with CRLF line ends, as Git gives on Windows, ends
        // each line with `\r`.
        var names = std.mem.tokenizeAny(u8, table[h..eol], " \r");
        while (names.next()) |n| {
            if (std.mem.eql(u8, n, want)) return table[@min(eol + 1, next)..next];
        }
        at = next;
    }
    return null;
}

/// The lines of an entry with the key `key`: "syn", "sub", or "opt".
pub const Lines = struct {
    rest: std.mem.SplitIterator(u8, .scalar),
    key: []const u8,

    pub fn next(l: *Lines) ?[]const u8 {
        while (l.rest.next()) |raw| {
            const line = std.mem.trimEnd(u8, raw, "\r");
            if (line.len > l.key.len + 2 and std.mem.startsWith(u8, line, l.key) and std.mem.startsWith(u8, line[l.key.len..], ": ")) return line[l.key.len + 2 ..];
        }
        return null;
    }
};

pub fn lines(body: []const u8, key: []const u8) Lines {
    return .{ .rest = std.mem.splitScalar(u8, body, '\n'), .key = key };
}

/// The syntax part of a `sub` or `opt` line: the text before ` | `.
pub fn syntax(line: []const u8) []const u8 {
    return if (std.mem.indexOf(u8, line, " | ")) |k| line[0..k] else line;
}

/// The name of a subcommand of a `sub` line: its second word.
pub fn subName(line: []const u8) ?[]const u8 {
    var words = std.mem.tokenizeScalar(u8, syntax(line), ' ');
    _ = words.next() orelse return null;
    return words.next();
}

/// The option of an `opt` line: its first word.
pub fn optName(line: []const u8) ?[]const u8 {
    var words = std.mem.tokenizeScalar(u8, syntax(line), ' ');
    return words.next();
}

/// The `sub` line of the subcommand `sub` of `body`, or null.
pub fn findSub(body: []const u8, sub: []const u8) ?[]const u8 {
    var l = lines(body, "sub");
    while (l.next()) |line| {
        if (subName(line)) |n| if (std.mem.eql(u8, n, sub)) return line;
    }
    return null;
}

/// The `opt` line of the option `opt` of `body`, or null.
pub fn findOpt(body: []const u8, opt: []const u8) ?[]const u8 {
    var l = lines(body, "opt");
    while (l.next()) |line| {
        if (optName(line)) |o| if (std.mem.eql(u8, o, opt)) return line;
    }
    return null;
}

/// The entries in the order of the table, each with its first name
/// and all its names.
pub const Entries = struct {
    at: usize,

    pub fn next(e: *Entries) ?struct { name: []const u8, names: []const u8, body: []const u8 } {
        while (e.at < table.len) {
            const h = e.at + 4;
            const eol = std.mem.indexOfScalarPos(u8, table, h, '\n') orelse table.len;
            e.at = std.mem.indexOfPos(u8, table, eol, "\n== ") orelse table.len;
            var words = std.mem.tokenizeAny(u8, table[h..eol], " \r");
            if (words.next()) |n| return .{ .name = n, .names = table[h..eol], .body = table[@min(eol + 1, e.at)..e.at] };
        }
        return null;
    }
};

pub fn entries() Entries {
    return .{ .at = std.mem.indexOf(u8, table, "\n== ") orelse table.len };
}

/// The first name of each entry, in the order of the table, in memory of
/// `a`: the list of `ztcl doc -all`.
pub fn allNames(a: std.mem.Allocator) std.mem.Allocator.Error![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var it = entries();
    while (it.next()) |e| try out.append(a, e.name);
    return out.items;
}

pub fn firstSentence(s: []const u8) []const u8 {
    if (std.mem.indexOf(u8, s, ". ")) |k| return s[0 .. k + 1];
    return s;
}

/// The text of `ztcl doc NAME` for a command of the table, or null: each
/// synopsis, then the subcommands and the options with the first
/// sentence of each one, in two columns.
pub fn page(a: std.mem.Allocator, name: []const u8) std.mem.Allocator.Error!?[]u8 {
    const body = entry(name) orelse return null;
    var out: std.ArrayList(u8) = .empty;
    var syn = lines(body, "syn");
    while (syn.next()) |s| try out.print(a, "{s}\n", .{s});
    inline for (.{ .{ "sub", "Subcommands" }, .{ "opt", "Options" } }) |part| {
        // The width of the first column: the longest syntax, 40 at most.
        var width: usize = 0;
        var l = lines(body, part[0]);
        var count: usize = 0;
        while (l.next()) |line| : (count += 1) {
            const n = syntax(line).len;
            if (n <= 40) width = @max(width, n);
        }
        if (count > 0) {
            try out.print(a, "\n{s}:\n", .{part[1]});
            l = lines(body, part[0]);
            while (l.next()) |line| {
                const s = syntax(line);
                const text = if (s.len + 3 <= line.len) line[s.len + 3 ..] else "";
                if (text.len == 0) {
                    try out.print(a, "  {s}\n", .{s});
                } else if (s.len > width) {
                    // A long syntax has its text on the next line.
                    try out.print(a, "  {s}\n  ", .{s});
                    try out.appendNTimes(a, ' ', width + 2);
                    try out.print(a, "{s}\n", .{text});
                } else {
                    try out.print(a, "  {s}", .{s});
                    try out.appendNTimes(a, ' ', width - s.len + 2);
                    try out.print(a, "{s}\n", .{text});
                }
            }
        }
    }
    return out.items;
}

test "the page of ztcl doc has the synopsis, the subcommands, and the options" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const lsort = (try page(a, "lsort")).?;
    try std.testing.expect(std.mem.startsWith(u8, lsort, "lsort ?OPTION ...? LIST\n\nOptions:\n  -ascii"));
    try std.testing.expect(std.mem.indexOf(u8, lsort, "\n  -integer") != null);
    try std.testing.expect(std.mem.indexOf(u8, lsort, "Subcommands:") == null);
    // The text of each option starts in the same column.
    const col = std.mem.indexOf(u8, lsort, "Compares the elements as text").? - std.mem.indexOf(u8, lsort, "  -ascii").?;
    try std.testing.expectEqual(col, std.mem.indexOf(u8, lsort, "Compares the elements as integers").? - std.mem.indexOf(u8, lsort, "  -integer").?);
    const string = (try page(a, "::string")).?;
    try std.testing.expect(std.mem.indexOf(u8, string, "\nSubcommands:\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, string, "  string range STRING FIRST LAST") != null);
    try std.testing.expect(try page(a, "no-such-command") == null);
    // Another name of an entry gives the same page.
    const all = try allNames(a);
    try std.testing.expect(all.len > 100);
    // The table starts with the area of strings.
    try std.testing.expectEqualStrings("append", all[0]);
    var has_string = false;
    for (all) |n| has_string = has_string or std.mem.eql(u8, n, "string");
    try std.testing.expect(has_string);
    for (all) |n| try std.testing.expect(try page(a, n) != null);
}

test "the table has lsort with its options" {
    const body = entry("lsort").?;
    var syn = lines(body, "syn");
    try std.testing.expect(std.mem.startsWith(u8, syn.next().?, "lsort "));
    try std.testing.expect(findOpt(body, "-integer") != null);
    try std.testing.expect(findOpt(body, "-nope") == null);
    try std.testing.expect(entry("::lsort") != null);
    try std.testing.expect(entry("no-such-command") == null);
}

test "the table has the subcommands of string" {
    const body = entry("string").?;
    const line = findSub(body, "range").?;
    try std.testing.expectEqualStrings("string range STRING FIRST LAST", syntax(line));
}
