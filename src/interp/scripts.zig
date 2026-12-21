//! The compiled scripts and expressions of a value or a text, and the caches of parsed text.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const I = @import("interp.zig");
const Interp = I.Interp;
const std = @import("std");
const value = @import("../value.zig");
const expr = @import("../expr.zig");
const infoframe = @import("../infoframe.zig");
const Value = I.Value;
const Error = I.Error;
const parse = @import("../parse.zig");
const Word = I.Word;
const Cache = I.Cache;
const Cmd = I.Cmd;
const Script = I.Script;
const Parser = I.Parser;
const NativeFn = I.NativeFn;
const Command = I.Command;
const text_cache_size = 32;
const text_cache_bytes = 256 << 10;
const text_cache_max = I.text_cache_max;
const TextCacheEntry = I.TextCacheEntry;
const host_margin: usize = 128;
const SliceKey = Interp.SliceKey;
const tcl9_key_bit = Interp.tcl9_key_bit;
const list = Interp.list;
const findCommand = Interp.findCommand;
const call = Interp.call;
const lookup = Interp.lookup;

/// The key of the caches of parsed text for `text` in `it`.
pub fn textKey(it: *const Interp, text: []const u8) SliceKey {
    return .{ .ptr = @intFromPtr(text.ptr), .len = text.len | if (it.tcl9()) tcl9_key_bit else 0 };
}

pub fn compile(it: *Interp, text: []const u8) Error!*Script {
    var p: Parser = .{ .a = it.alloc(), .tmp = it.heap.eagerAllocator(), .src = text, .join_halves = it.tcl == .v8_6, .tcl9 = it.tcl != .v8_6 };
    defer p.deinit();
    return p.parseScript(false) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TclError => return it.syntaxScript(&p),
    };
}

/// A command value: a string whose text is `text` and that names the
/// native command `c` with no name in a namespace (ztcl#2395). A
/// script of the string, or a list whose first item is the string,
/// runs `c` with no lookup: `findCommand` gives `c` for this string
/// alone, by its address and length. Another string with the same
/// text is a plain script. `info commands` does not list `c`, and
/// the collector keeps `c` while the string lives. `argv[0]` of a
/// call is the string.
pub fn commandValue(it: *Interp, text: []const u8, f: NativeFn, ctx: ?*anyopaque) Error!Value {
    // A block of its own, so that no other string has its address.
    const own = try it.alloc().alloc(u8, @max(text.len, 1));
    @memcpy(own[0..text.len], text);
    const s = own[0..text.len];
    const c = try it.alloc().create(Command);
    c.* = .{ .name = s, .impl = .{ .native = f }, .ctx = ctx };
    try it.cmd_values.put(it.heap.backing, .{ .ptr = @intFromPtr(s.ptr), .len = s.len }, c);
    return .{ .str = s };
}

/// The command of a command value, or null for another value.
pub fn commandOfValue(it: *Interp, v: Value) ?*Command {
    if (v != .str or it.cmd_values.count() == 0) return null;
    return it.cmd_values.get(.{ .ptr = @intFromPtr(v.str.ptr), .len = v.str.len });
}

/// The script of a command value: one command with the expanded
/// word `{*}[list TEXT]`, so the name word is the string itself and
/// not a parse of its text.
pub fn commandScript(it: *Interp, text: []const u8) Error!*Script {
    return it.listScript(try value.newList(it.alloc(), &.{.{ .str = text }}));
}

/// A script of one command with the expanded word `{*}$list`: the
/// words of the command are the items of `list`, with no parse of
/// their text. A command value in the first item keeps its command.
pub fn listScript(it: *Interp, words: Value) Error!*Script {
    const sc = try it.compile("{*}x");
    const w: *Word = @constCast(&sc.cmds[0].words[0]);
    w.kind = .{ .lit = words };
    return sc;
}

/// True when `v` is a command value or a list whose first item is
/// one: its text alone does not give its command.
pub fn holdsCommandValue(it: *Interp, v: Value) bool {
    if (it.cmd_values.count() == 0) return false;
    if (v == .list) {
        const items = v.list.items();
        return items.len != 0 and it.commandOfValue(items[0]) != null;
    }
    return it.commandOfValue(v) != null;
}

/// The script of a value that `holdsCommandValue`.
pub fn heldScript(it: *Interp, v: Value) Error!*Script {
    if (v == .list) return it.listScript(v);
    return it.scriptOfValue(v, null);
}

/// The compiled script of argument `i` of a command. A literal word
/// keeps its script in the cache slot of the command.
/// The call site and the index of the word `argv[k]` of a command of
/// a built-in ensemble map, when the word is the same text as that
/// word of the call.
pub fn subSite(it: *Interp, argv: []const Value, k: usize) ?struct { *Cmd, usize } {
    const s = it.sub_site orelse return null;
    if (k < s.shift or argv[k] != .str) return null;
    const at = k - s.shift;
    if (at >= s.cmd.words.len or s.cmd.words[at].kind != .lit or s.cmd.words[at].kind.lit != .str) return null;
    const t = s.cmd.words[at].kind.lit.str;
    if (t.ptr != argv[k].str.ptr or t.len != argv[k].str.len) return null;
    it.sub_site = null;
    return .{ s.cmd, at };
}

pub fn scriptOf(it: *Interp, argv: []const Value, i_given: usize, cmd: ?*Cmd) Error!*Script {
    const c, const i = if (cmd) |c| .{ c, i_given } else if (it.subSite(argv, i_given)) |p| p else return it.scriptOfValue(argv[i_given], null);
    const slot = slotOf(c, i) orelse {
        // A word from `{*}` of a braced literal word is a part of it.
        // Its script is a parse of that text with no copy, so the
        // commands have their place in the word (`infoframe.zig`).
        if (c.has_expand and argv[i_given] == .str and inBracedExpand(c, argv[i_given].str)) {
            const text = argv[i_given].str;
            const key = it.textKey(text);
            const s = it.caches.script.get(key) orelse put: {
                const sc = try it.compile(text);
                try it.caches.script.put(it.heap.backing, key, sc);
                break :put sc;
            };
            it.next_site = c;
            it.next_within = text;
            s.part_of = c;
            return s;
        }
        const s = try it.scriptOfValue(argv[i_given], null);
        it.next_site = c;
        return s;
    };
    const s = try it.scriptOfValue(argv[i_given], slot);
    s.own(c, i);
    return s;
}

/// True when `text` is in a literal word of `c` with `{*}` whose text
/// is in the text of `c`: a braced word.
pub fn inBracedExpand(c: *const Cmd, text: []const u8) bool {
    const at = @intFromPtr(text.ptr);
    const lo = @intFromPtr(c.text.ptr);
    for (c.words) |w| {
        if (!w.expand or w.kind != .lit or w.kind.lit != .str) continue;
        const t = w.kind.lit.str;
        const tl = @intFromPtr(t.ptr);
        if (tl < lo or tl + t.len > lo + c.text.len) continue;
        if (at >= tl and at + text.len <= tl + t.len) return true;
    }
    return false;
}

/// The script of the literal word `k` of `c`.
pub fn slotScript(it: *Interp, c: *Cmd, k: usize) Error!*Script {
    const s = try it.scriptOfValue(c.words[k].kind.lit, &c.cache[k]);
    s.own(c, k);
    return s;
}

pub fn slotOf(c: *Cmd, i: usize) ?*Cache {
    if (c.has_expand or i >= c.words.len or c.words[i].kind != .lit) return null;
    return &c.cache[i];
}

pub fn scriptOfValue(it: *Interp, v: Value, slot: ?*Cache) Error!*Script {
    if (slot) |s| if (s.getScript()) |sc| return sc;
    const text = try it.str(v);
    const key = it.textKey(text);
    if (slot == null and v == .str) {
        if (it.caches.script.get(key)) |sc| return sc;
        if (it.cmd_values.count() != 0 and it.cmd_values.contains(.{ .ptr = key.ptr, .len = text.len })) {
            const sc = try it.commandScript(v.str);
            try it.caches.script.put(it.heap.backing, key, sc);
            return sc;
        }
    }
    const sc = if (slot == null) try it.scriptOfText(text) else try it.compile(text);
    if (slot) |s| {
        s.setScript(sc);
    } else if (v == .str) {
        // Strings live in the arena and do not change, so the address
        // and the length name the text.
        try it.caches.script.put(it.heap.backing, key, sc);
    }
    return sc;
}

/// The script of the text of `v`, parsed from that text: its
/// commands point into the text, so `info frame` finds their lines
/// in the script around it (#2413). The address names the script.
pub fn scriptAt(it: *Interp, v: Value) Error!*Script {
    if (v != .str) return it.scriptOfValue(v, null);
    const key = it.textKey(v.str);
    if (it.caches.script.get(key)) |sc| if (sc.text.ptr == v.str.ptr) return sc;
    const sc = try it.compile(v.str);
    try it.caches.script.put(it.heap.backing, key, sc);
    return sc;
}

/// The compiled script of `text`. A text that ran before at another
/// address gets the same script from the text cache, so its sub-scripts
/// and their bytecode are used again. A script keeps no state of one
/// run: each command site checks the epoch and the namespace before
/// it uses its looked-up command. The clock of the cache uses only the
/// order of the calls, so the result does not depend on a collection.
pub fn scriptOfText(it: *Interp, text: []const u8) Error!*Script {
    if (text.len > text_cache_max) return it.compile(text);
    const h = std.hash.Wyhash.hash(0, text);
    const f = try it.fixedCaches();
    for (&f.text) |*e| {
        const sc = e.script orelse continue;
        if (e.hash == h and std.mem.eql(u8, e.text, text)) {
            e.used = true;
            return sc;
        }
    }
    const copy = try it.alloc().dupe(u8, text);
    const sc = try it.compile(copy);
    var e = it.textCacheEvict();
    while (f.text_used + copy.len > text_cache_bytes) e = it.textCacheEvict();
    e.* = .{ .hash = h, .text = copy, .script = sc };
    f.text_used += copy.len;
    return sc;
}

/// Empties the next entry of the clock that has no hit since the hand
/// went past it, and gives that entry. The caches of fixed size exist.
pub fn textCacheEvict(it: *Interp) *TextCacheEntry {
    const f = it.caches.fixed.?;
    while (true) {
        const e = &f.text[f.text_hand];
        f.text_hand = (f.text_hand + 1) % text_cache_size;
        if (e.used) {
            e.used = false;
            continue;
        }
        f.text_used -= e.text.len;
        e.* = .{};
        return e;
    }
}

/// The compiled expression of argument `i` of a command.
pub fn exprOf(it: *Interp, argv: []const Value, i: usize, cmd: ?*Cmd) Error!*expr.Node {
    const slot = if (cmd) |c| slotOf(c, i) else null;
    if (slot) |s| if (s.getExpr()) |n| return n;
    const v = argv[i];
    const text = try it.str(v);
    const key = it.textKey(text);
    if (slot == null and v == .str) {
        if (it.caches.expr.get(key)) |n| return n;
    }
    const n = expr.compile(it, text) catch |e| {
        // As in Tcl, the errorInfo of a syntax error starts with the
        // message and the expression. The check of the arguments of a
        // math function is not a syntax error in Tcl.
        if (e == error.TclError and !it.err.active and std.mem.indexOf(u8, try it.str(it.result), "\nin expression \"") != null) {
            it.err.active = true;
            it.err.info = .empty;
            try it.err.info.appendSlice(it.alloc(), try it.str(it.result));
            try it.err.info.appendSlice(it.alloc(), try expr.parseInfo(it, text));
        }
        return e;
    };
    if (slot) |s| {
        s.setExpr(n);
    } else if (v == .str) {
        try it.caches.expr.put(it.heap.backing, key, n);
    }
    return n;
}
