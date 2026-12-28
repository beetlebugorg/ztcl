//! The commands `regexp` and `regsub`, over the engine of `regex.zig`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("interp/interp.zig");
const regex = @import("regex.zig");
const value = @import("value.zig");
const ucd = @import("ucd.zig");
const cmds = @import("cmds.zig");
const Value = value.Value;
const Interp = interp.Interp;
const Cmd = interp.Cmd;
const Error = interp.Error;
const Options = regex.Options;
const compile = regex.compile;
const Matcher = regex.Matcher;
const eql = regex.eql;
const capValue = regex.capValue;
const aboutValue = regex.aboutValue;

const regexp_options = [_][]const u8{ "-all", "-about", "-indices", "-inline", "-expanded", "-line", "-linestop", "-lineanchor", "-nocase", "-start" };
const regsub_options = [_][]const u8{ "-all", "-nocase", "-expanded", "-line", "-linestop", "-lineanchor", "-start", "-command" };

/// The option that a word names, or null.
fn optionName(word: []const u8, table: []const []const u8) ?[]const u8 {
    for (table) |n| if (eql(n, word)) return n;
    return null;
}

fn applyOption(o: []const u8, opts: *Options) bool {
    if (eql(o, "-nocase")) {
        opts.nocase = true;
    } else if (eql(o, "-expanded")) {
        opts.expanded = true;
    } else if (eql(o, "-line")) {
        opts.linestop = true;
        opts.lineanchor = true;
    } else if (eql(o, "-linestop")) {
        opts.linestop = true;
    } else if (eql(o, "-lineanchor")) {
        opts.lineanchor = true;
    } else return false;
    return true;
}

/// The byte offset of the index of `-start`, or null past the text.
/// `end` is the position after the last character.
fn startOffset(it: *Interp, v: Value, s: []const u8) Error!?usize {
    const n = cmds.charCountOf(it, s);
    const k = try cmds.index(it, v, n + 1);
    if (k <= 0) return 0;
    if (k > n) return null;
    if (k == n) return s.len;
    return cmds.byteAt(it, s, n, @intCast(k));
}

pub fn cmdRegexp(it: *Interp, argv: []const Value, cmd: ?*Cmd) Error!Value {
    // The compiled `regexp` of Tcl takes a prefix of -nocase, and a call
    // by a computed name does not.
    const literal = if (cmd) |c| c.words.len > 0 and c.words[0].kind == .lit else false;
    var opts: Options = .{};
    var all = false;
    var inl = false;
    var indices = false;
    var about = false;
    var start_word: ?Value = null;
    var i: usize = 1;
    while (i < argv.len) : (i += 1) {
        const w = try it.str(argv[i]);
        if (w.len == 0 or w[0] != '-') break;
        if (eql(w, "--")) {
            i += 1;
            break;
        }
        const o = if (literal and w.len > 1 and std.mem.startsWith(u8, "-nocase", w)) "-nocase" else optionName(w, &regexp_options) orelse
            return it.failCode("TCL LOOKUP INDEX switch", "bad option \"{s}\": must be -all, -about, -indices, -inline, -expanded, -line, -linestop, -lineanchor, -nocase, -start, or --", .{w});
        if (applyOption(o, &opts)) {
            continue;
        } else if (eql(o, "-all")) {
            all = true;
        } else if (eql(o, "-inline")) {
            inl = true;
        } else if (eql(o, "-indices")) {
            indices = true;
        } else if (eql(o, "-about")) {
            about = true;
        } else {
            i += 1;
            if (i >= argv.len) break;
            start_word = argv[i];
            // Tcl reads the index of -start here, before it compiles the
            // pattern and before it counts the words, so a bad index wins.
            _ = try cmds.index(it, argv[i], 0);
        }
    }
    if (about) {
        if (argv.len < i + 1) return it.wrongArgs("regexp ?-option ...? exp string ?matchVar? ?subMatchVar ...?");
        return aboutValue(it, try compile(it, try it.str(argv[i]), opts));
    }
    if (argv.len < i + 2) return it.wrongArgs("regexp ?-option ...? exp string ?matchVar? ?subMatchVar ...?");
    const vars = argv[i + 2 ..];
    if (inl and vars.len > 0) return it.fail("regexp match variables not allowed when using -inline", .{});
    const re = try compile(it, try it.str(argv[i]), opts);
    const s = try it.str(argv[i + 1]);
    var m = try Matcher.init(it, re, s);
    m.want = if (inl) re.ncap else vars.len;
    var out: std.ArrayList(Value) = .empty;
    var count: i64 = 0;
    var at: usize = 0;
    if (start_word) |w| at = try startOffset(it, w, s) orelse blk: {
        // Tcl searches from the end of the text for an index after it.
        const n = cmds.charCount(s);
        m.past_end = true;
        m.shift = @intCast(try cmds.index(it, w, n + 1) - @as(i64, @intCast(n)));
        break :blk s.len;
    };
    while (at <= s.len) {
        if (!try m.search(at)) break;
        count += 1;
        if (inl) {
            for (0..re.ncap) |k| try out.append(it.alloc(), try capValue(it, &m, k, indices));
        } else for (vars, 0..) |v, k| {
            try it.setVar(try it.str(v), try capValue(it, &m, k, indices));
        }
        if (!all) break;
        const lo = m.caps[0].?;
        const hi = m.caps[1].?;
        at = if (hi == lo) (if (hi < s.len) hi + ucd.next(s, hi).len else hi + 1) else hi;
        // An empty match at the end of the text does not count again.
        if (at >= s.len) break;
    }
    if (inl) return value.wrapList(it.alloc(), out.items);
    return .{ .int = count };
}

pub fn cmdRegsub(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    var opts: Options = .{};
    var all = false;
    var command = false;
    const nine = it.tcl9();
    var start_word: ?Value = null;
    var i: usize = 1;
    while (i < argv.len) : (i += 1) {
        const w = try it.str(argv[i]);
        if (w.len == 0 or w[0] != '-') break;
        if (eql(w, "--")) {
            i += 1;
            break;
        }
        // Tcl 9.1 has `-command` (TIP 463). It is the last name of the table.
        const table: []const []const u8 = if (nine) &regsub_options else regsub_options[0 .. regsub_options.len - 1];
        const o = optionName(w, table) orelse
            return it.failCode("TCL LOOKUP INDEX switch", "bad option \"{s}\": must be {s}, or --", .{ w, if (nine) "-all, -command, -expanded, -line, -linestop, -lineanchor, -nocase, -start" else "-all, -nocase, -expanded, -line, -linestop, -lineanchor, -start" });
        if (applyOption(o, &opts)) {
            continue;
        } else if (eql(o, "-all")) {
            all = true;
        } else if (eql(o, "-command")) {
            command = true;
        } else {
            i += 1;
            if (i >= argv.len) break;
            start_word = argv[i];
            // As in regexp, Tcl reads the index of -start before it
            // compiles the pattern.
            _ = try cmds.index(it, argv[i], 0);
        }
    }
    if (argv.len != i + 3 and argv.len != i + 4) return it.wrongArgs("regsub ?-option ...? exp string subSpec ?varName?");
    const a = it.alloc();
    const re = try compile(it, try it.str(argv[i]), opts);
    var s = try it.str(argv[i + 1]);
    const spec = try it.str(argv[i + 2]);
    // Tcl_RegsubObjCmd takes a plain string map for `-all` with no
    // special character in the pattern and the spec. Only the empty
    // pattern gives another result there: the spec goes before each
    // character, and not at the end.
    if (all and !command and (try it.str(argv[i])).len == 0 and std.mem.indexOfAny(u8, spec, "&\\") == null and
        (if (start_word) |w| (try startOffset(it, w, s)) == 0 else true))
    {
        var out: std.ArrayList(u8) = .empty;
        var count: i64 = 0;
        var view = std.unicode.Utf8View.initUnchecked(s);
        var iter = view.iterator();
        while (iter.nextCodepointSlice()) |ch| {
            try out.appendSlice(a, spec);
            try out.appendSlice(a, ch);
            count += 1;
        }
        const res: Value = if (count == 0) argv[i + 1] else .{ .str = out.items };
        if (argv.len == i + 4) {
            try it.setVar(try it.str(argv[i + 3]), res);
            return .{ .int = count };
        }
        return res;
    }
    // With `-command`, subSpec is a command prefix. Each match runs it
    // with the match and each group as added words, and the result
    // replaces the match. The command can change the values of the
    // string and of the prefix, so the loop uses copies of both.
    var words: []Value = &.{};
    var prefix_len: usize = 0;
    if (command) {
        const prefix = try it.list(argv[i + 2]);
        if (prefix.len == 0) return it.failCode("TCL OPERATION REGSUB CMDEMPTY", "command prefix must be a list of at least one element", .{});
        prefix_len = prefix.len;
        words = try a.alloc(Value, prefix.len + re.ncap);
        @memcpy(words[0..prefix.len], prefix);
        s = try a.dupe(u8, s);
    }
    var m = try Matcher.init(it, re, s);
    var out: std.ArrayList(u8) = .empty;
    var count: i64 = 0;
    var at: usize = 0;
    if (start_word) |w| at = try startOffset(it, w, s) orelse s.len + 1;
    var copied: usize = 0;
    while (at <= s.len) {
        if (!try m.search(at)) break;
        count += 1;
        const lo = m.caps[0].?;
        const hi = m.caps[1].?;
        try out.appendSlice(a, s[copied..lo]);
        if (command) {
            for (0..re.ncap) |g| words[prefix_len + g] = try capValue(it, &m, g, false);
            try out.appendSlice(a, try it.str(try it.callWords(words)));
        }
        var k: usize = if (command) spec.len else 0;
        while (k < spec.len) : (k += 1) {
            const c = spec[k];
            var group: ?usize = null;
            if (c == '&') {
                group = 0;
            } else if (c == '\\' and k + 1 < spec.len) {
                const nx = spec[k + 1];
                if (std.ascii.isDigit(nx)) {
                    group = nx - '0';
                    k += 1;
                } else if (nx == '&' or nx == '\\') {
                    try out.append(a, nx);
                    k += 1;
                    continue;
                }
            }
            if (group) |g| {
                try out.appendSlice(a, try it.str(try capValue(it, &m, g, false)));
            } else try out.append(a, c);
        }
        copied = hi;
        if (hi == lo) {
            if (lo < s.len) {
                const step = ucd.next(s, lo).len;
                try out.appendSlice(a, s[lo .. lo + step]);
                copied = lo + step;
                at = lo + step;
            } else {
                copied = s.len;
                at = s.len + 1;
            }
        } else at = hi;
        if (!all) break;
    }
    if (copied < s.len) try out.appendSlice(a, s[copied..]);
    const res: Value = .{ .str = out.items };
    if (argv.len == i + 4) {
        try it.setVar(try it.str(argv[i + 3]), res);
        return .{ .int = count };
    }
    return res;
}
