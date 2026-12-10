//! The usage line of the shell (docs/dev/shell-design.md): the synopsis
//! of the command at the cursor with the current argument marked, its
//! number, and the options that the command has, with the ones given
//! marked.
//!
//! `parse` reads a synopsis of the command table (`syn:` or the syntax
//! of a `sub:` line) into slots: `?OPTION ...?` is the slot of the
//! options, `?-flag?` an optional flag, `?NAME?` an optional argument,
//! `NAME ...` and `?NAME ...?` repeated arguments, and each other word a
//! required argument. `place` gives the slot of the word at the cursor
//! from the words before it: an option of the command goes to the slot
//! of the options, with its value when its line of the table has one,
//! and `--` ends the options.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub const Slot = struct {
    /// The text of the slot in the synopsis, with its `?` marks.
    text: []const u8,
    kind: enum { options, flag, required, optional },
    repeat: bool = false,

    fn positional(s: Slot) bool {
        return s.kind == .required or s.kind == .optional;
    }
};

pub const max_slots = 16;

pub const Synopsis = struct {
    /// The words of the head: the command, and the subcommand.
    head: []const u8,
    slots: [max_slots]Slot = undefined,
    n: usize = 0,

    pub fn items(s: *const Synopsis) []const Slot {
        return s.slots[0..s.n];
    }
};

/// The slots of `syntax` after its first `head_words` words.
pub fn parse(syntax: []const u8, head_words: usize) Synopsis {
    var syn: Synopsis = .{ .head = "" };
    var i: usize = 0;
    var words: usize = 0;
    // The head: the first words, up to the first `?` or the end.
    while (words < head_words) {
        while (i < syntax.len and syntax[i] == ' ') i += 1;
        if (i >= syntax.len) break;
        while (i < syntax.len and syntax[i] != ' ') i += 1;
        words += 1;
    }
    syn.head = std.mem.trimEnd(u8, syntax[0..i], " ");
    while (i < syntax.len and syn.n < max_slots) {
        while (i < syntax.len and syntax[i] == ' ') i += 1;
        if (i >= syntax.len) break;
        const start = i;
        if (syntax[i] == '?') {
            // A group in `?` marks can hold spaces: `?OPTION ...?`.
            const close = std.mem.indexOfScalarPos(u8, syntax, i + 1, '?') orelse syntax.len - 1;
            i = close + 1;
            const inner = syntax[start + 1 .. close];
            const repeat = std.mem.endsWith(u8, inner, "...");
            const kind: @FieldType(Slot, "kind") = if (std.mem.startsWith(u8, inner, "OPTION") or std.mem.startsWith(u8, inner, "SWITCH")) .options else if (inner.len > 0 and inner[0] == '-') .flag else .optional;
            syn.slots[syn.n] = .{ .text = syntax[start..i], .kind = kind, .repeat = repeat };
        } else {
            while (i < syntax.len and syntax[i] != ' ') i += 1;
            var text = syntax[start..i];
            // `NAME ...`: the word after a name repeats it.
            var j = i;
            while (j < syntax.len and syntax[j] == ' ') j += 1;
            const repeat = std.mem.startsWith(u8, syntax[j..], "...");
            if (repeat) {
                i = j + 3;
                text = syntax[start..i];
            }
            if (std.mem.eql(u8, text, "...")) continue;
            syn.slots[syn.n] = .{ .text = text, .kind = .required, .repeat = repeat };
        }
        syn.n += 1;
    }
    return syn;
}

/// The place of the word at the cursor.
pub const Place = struct {
    /// The slot of the word, or null past the last slot.
    slot: ?usize,
    /// The number of the argument from 1, or 0 for an option.
    arg: usize,
    /// The option of which the word is the value, or the option that the
    /// word starts to name.
    option: ?[]const u8 = null,
};

/// The table of the options of a command: the option and true when it
/// has a value.
pub const Opt = struct { name: []const u8, value: bool };

/// The place of the word after `words` (the words after the head, before
/// the word at the cursor). `current` is the text of the word at the
/// cursor so far.
pub fn place(syn: *const Synopsis, opts: []const Opt, words: []const []const u8, current: []const u8) Place {
    var slot: usize = 0;
    var arg: usize = 0;
    var options_done = false;
    var k: usize = 0;
    var value_of: ?[]const u8 = null;
    const all = syn.items();
    // Each word before the cursor, then the word at the cursor.
    while (k <= words.len) : (k += 1) {
        const w = if (k < words.len) words[k] else current;
        const at_cursor = k == words.len;
        if (value_of) |o| {
            if (at_cursor) return .{ .slot = optionsSlot(all, slot), .arg = 0, .option = o };
            value_of = null;
            continue;
        }
        // Each word that starts with `-` goes to the slot of the options.
        if (!options_done and w.len > 0 and w[0] == '-' and hasOptions(all, slot)) {
            if (std.mem.eql(u8, w, "--")) {
                options_done = true;
                if (at_cursor) return .{ .slot = optionsSlot(all, slot), .arg = 0 };
                continue;
            }
            const o = findOpt(opts, w);
            if (at_cursor) return .{ .slot = optionsSlot(all, slot), .arg = 0, .option = if (o) |x| x.name else null };
            if (o) |x| if (x.value) {
                value_of = x.name;
            };
            continue;
        }
        // Optional flags that the word does not name are past.
        while (slot < all.len and (all[slot].kind == .options or (all[slot].kind == .flag and !flagIs(all[slot], w)))) slot += 1;
        if (slot >= all.len) return .{ .slot = null, .arg = arg + 1 };
        if (all[slot].kind == .flag) {
            if (at_cursor) return .{ .slot = slot, .arg = 0 };
            slot += 1;
            continue;
        }
        arg += 1;
        if (at_cursor) return .{ .slot = slot, .arg = arg };
        options_done = true;
        if (!all[slot].repeat) slot += 1;
    }
    return .{ .slot = null, .arg = arg };
}

fn hasOptions(all: []const Slot, from: usize) bool {
    var i = from;
    while (i < all.len) : (i += 1) {
        if (all[i].kind == .options) return true;
        if (all[i].kind != .flag) return false;
    }
    return false;
}

fn optionsSlot(all: []const Slot, from: usize) ?usize {
    var i = from;
    while (i < all.len) : (i += 1) if (all[i].kind == .options) return i;
    return null;
}

fn flagIs(s: Slot, w: []const u8) bool {
    const inner = std.mem.trim(u8, s.text, "?");
    return w.len > 0 and std.mem.startsWith(u8, inner, w);
}

/// The option of `opts` that `w` names: the name itself or its unique
/// prefix.
pub fn findOpt(opts: []const Opt, w: []const u8) ?Opt {
    var hit: ?Opt = null;
    for (opts) |o| {
        if (std.mem.eql(u8, o.name, w)) return o;
        if (std.mem.startsWith(u8, o.name, w)) {
            if (hit != null) return null;
            hit = o;
        }
    }
    return hit;
}

/// The count of positional arguments: the required ones, and the most,
/// or null when a slot repeats.
pub fn counts(syn: *const Synopsis) struct { required: usize, most: ?usize } {
    var req: usize = 0;
    var most: usize = 0;
    var open = false;
    for (syn.items()) |s| {
        if (!s.positional()) continue;
        if (s.kind == .required) req += 1;
        most += 1;
        if (s.repeat) open = true;
    }
    return .{ .required = req, .most = if (open) null else most };
}

test "usage: the slots of a synopsis" {
    const s = parse("regsub ?OPTION ...? EXP STRING SUBSPEC ?VARNAME?", 1);
    try std.testing.expectEqualStrings("regsub", s.head);
    try std.testing.expectEqual(@as(usize, 5), s.n);
    try std.testing.expectEqual(.options, s.slots[0].kind);
    try std.testing.expectEqualStrings("EXP", s.slots[1].text);
    try std.testing.expectEqual(.optional, s.slots[4].kind);
    const c = counts(&s);
    try std.testing.expectEqual(@as(usize, 3), c.required);
    try std.testing.expectEqual(@as(?usize, 4), c.most);
    const m = parse("string map ?-nocase? MAPPING STRING", 2);
    try std.testing.expectEqualStrings("string map", m.head);
    try std.testing.expectEqual(.flag, m.slots[0].kind);
    const a = parse("append VARNAME ?VALUE ...?", 1);
    try std.testing.expect(a.slots[1].repeat);
    try std.testing.expectEqual(@as(?usize, null), counts(&a).most);
    const l = parse("list ARG ...", 1);
    try std.testing.expectEqual(@as(usize, 1), l.n);
    try std.testing.expectEqualStrings("ARG ...", l.slots[0].text);
    try std.testing.expect(l.slots[0].repeat);
}

test "usage: the place of the word at the cursor" {
    const s = parse("regsub ?OPTION ...? EXP STRING SUBSPEC ?VARNAME?", 1);
    const opts = [_]Opt{ .{ .name = "-all", .value = false }, .{ .name = "-start", .value = true }, .{ .name = "-nocase", .value = false } };
    // regsub -all {[aeiou]} $text |
    var p = place(&s, &opts, &.{ "-all", "{[aeiou]}", "$text" }, "");
    try std.testing.expectEqual(@as(?usize, 3), p.slot);
    try std.testing.expectEqual(@as(usize, 3), p.arg);
    // An option with a value, then the first argument.
    p = place(&s, &opts, &.{ "-start", "4" }, "x");
    try std.testing.expectEqual(@as(?usize, 1), p.slot);
    try std.testing.expectEqual(@as(usize, 1), p.arg);
    // The value of an option.
    p = place(&s, &opts, &.{"-start"}, "");
    try std.testing.expectEqualStrings("-start", p.option.?);
    try std.testing.expectEqual(@as(usize, 0), p.arg);
    // A word that starts an option: its unique prefix.
    p = place(&s, &opts, &.{}, "-no");
    try std.testing.expectEqualStrings("-nocase", p.option.?);
    // After --, a word with a dash is an argument.
    p = place(&s, &opts, &.{"--"}, "-x");
    try std.testing.expectEqual(@as(usize, 1), p.arg);
    // Past the last slot.
    p = place(&s, &opts, &.{ "a", "b", "c", "d" }, "");
    try std.testing.expectEqual(@as(?usize, null), p.slot);
    // A repeated slot stays.
    const a = parse("append VARNAME ?VALUE ...?", 1);
    p = place(&a, &.{}, &.{ "v", "1", "2" }, "");
    try std.testing.expectEqual(@as(?usize, 1), p.slot);
    try std.testing.expectEqual(@as(usize, 4), p.arg);
    // An optional flag that the word names.
    const m = parse("string map ?-nocase? MAPPING STRING", 2);
    p = place(&m, &.{}, &.{"-nocase"}, "");
    try std.testing.expectEqual(@as(?usize, 1), p.slot);
    p = place(&m, &.{}, &.{}, "");
    try std.testing.expectEqual(@as(?usize, 1), p.slot);
}

/// The words of the command text `t`, as Tcl splits them: a word in
/// braces or in quotes ends at its close, and a bracket holds its spaces.
/// A word with no close runs to the end of `t`. A backslash quotes the
/// next byte.
pub fn splitWords(a: std.mem.Allocator, t: []const u8) ![][]const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    errdefer out.deinit(a);
    var i: usize = 0;
    while (true) {
        while (i < t.len and (t[i] == ' ' or t[i] == '\t' or t[i] == '\n')) i += 1;
        if (i >= t.len) break;
        const start = i;
        if (t[i] == '{') {
            var depth: usize = 0;
            while (i < t.len) : (i += 1) {
                if (t[i] == '\\') {
                    i += 1;
                    continue;
                }
                if (t[i] == '{') depth += 1;
                if (t[i] == '}') {
                    depth -= 1;
                    if (depth == 0) {
                        i += 1;
                        break;
                    }
                }
            }
        } else {
            const quoted = t[i] == '"';
            if (quoted) i += 1;
            var brackets: usize = 0;
            while (i < t.len) : (i += 1) {
                const c = t[i];
                if (c == '\\') {
                    i += 1;
                    continue;
                }
                if (c == '[') brackets += 1;
                if (c == ']' and brackets > 0) brackets -= 1;
                if (brackets > 0) continue;
                if (quoted and c == '"') {
                    i += 1;
                    break;
                }
                if (!quoted and (c == ' ' or c == '\t' or c == '\n')) break;
            }
        }
        try out.append(a, t[start..@min(i, t.len)]);
    }
    return out.toOwnedSlice(a);
}

test "usage: the words of a command" {
    const a = std.testing.allocator;
    const w = try splitWords(a, "lsort {10 9 100} \"a b\" [x y] c\\ d {open");
    defer a.free(w);
    try std.testing.expectEqual(@as(usize, 6), w.len);
    try std.testing.expectEqualStrings("{10 9 100}", w[1]);
    try std.testing.expectEqualStrings("\"a b\"", w[2]);
    try std.testing.expectEqualStrings("[x y]", w[3]);
    try std.testing.expectEqualStrings("c\\ d", w[4]);
    try std.testing.expectEqualStrings("{open", w[5]);
}
