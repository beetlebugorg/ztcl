//! The bidirectional algorithm of UAX #9: the embedding level of each
//! code point of a text, and the visual order of a line.
//!
//! `resolve` reads the code points of a text and gives the level of
//! each one: even for left to right, odd for right to left. It splits
//! the text into paragraphs after each paragraph separator (class B)
//! and resolves each one on its own: the paragraph level (P2, P3, or
//! the direction of the caller), the explicit embeddings, overrides,
//! and isolates (X1 to X8), the level runs and the isolating run
//! sequences (X9, X10), the weak types (W1 to W7), the paired brackets
//! (N0), the neutrals (N1, N2), the implicit levels (I1, I2), and the
//! reset of separators and of the white space at the end (L1). A code
//! point that X9 removes (an embedding or override control, or a
//! boundary neutral such as ZWJ) gets the level of the code point
//! before it, so it stays inside its run.
//!
//! `reorder` gives the visual order of a line from its levels (L2), and
//! `mirror` the mirrored glyph of a code point at an odd level (L4).
//! The classes, the brackets, and the mirrors come from the Unicode
//! Character Database (bidi_tables.zig, tools/gen/bidi-gen.tcl).
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tables = @import("bidi_tables.zig");

/// The Bidi_Class of a code point, in the order of bidi-gen.tcl.
pub const Class = enum(u5) { L, R, AL, EN, ES, ET, AN, CS, NSM, BN, B, S, WS, ON, LRE, LRO, RLE, RLO, PDF, LRI, RLI, FSI, PDI };

/// The direction of a paragraph: left to right, right to left, or the
/// direction of its first strong letter (P2, P3), else left to right.
pub const Direction = enum { ltr, rtl, auto };

/// The deepest embedding level (BD2).
pub const max_depth = 125;

pub fn classOf(cp: u21) Class {
    const c = tables.classes;
    var lo: usize = 0;
    var hi: usize = c.len;
    // The last run that starts at or before cp.
    while (hi - lo > 1) {
        const mid = (lo + hi) / 2;
        if (c[mid] >> 5 <= cp) lo = mid else hi = mid;
    }
    return @fromBackingInt(@intCast(@as(u5, @truncate(c[lo]))));
}

/// The mirrored glyph of a code point (Bidi_Mirroring_Glyph), or null.
pub fn mirror(cp: u21) ?u21 {
    const m = tables.mirrors;
    var lo: usize = 0;
    var hi: usize = m.len;
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        if (m[mid][0] == cp) return @intCast(m[mid][1]);
        if (m[mid][0] < cp) lo = mid + 1 else hi = mid;
    }
    return null;
}

const Bracket = struct { pair: u21, open: bool };

fn bracketOf(cp: u21) ?Bracket {
    const b = tables.brackets;
    var lo: usize = 0;
    var hi: usize = b.len;
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        if (b[mid][0] == cp) return .{ .pair = @intCast(b[mid][1]), .open = b[mid][2] == 1 };
        if (b[mid][0] < cp) lo = mid + 1 else hi = mid;
    }
    return null;
}

/// The canonical form of a bracket for the match of BD16: U+2329 and
/// U+232A are canonically U+3008 and U+3009.
fn canonical(cp: u21) u21 {
    return switch (cp) {
        0x2329 => 0x3008,
        0x232A => 0x3009,
        else => cp,
    };
}

fn isRemoved(c: Class) bool {
    return switch (c) {
        .RLE, .LRE, .RLO, .LRO, .PDF, .BN => true,
        else => false,
    };
}

fn isIsolateInit(c: Class) bool {
    return c == .LRI or c == .RLI or c == .FSI;
}

/// The level of the first strong letter of `classes`, skipping the
/// text inside isolates (P2, P3), or null with none. It stops at a
/// paragraph separator, and at an unmatched PDI when `in_isolate`.
fn firstStrong(classes: []const Class, in_isolate: bool) ?u8 {
    var depth: usize = 0;
    for (classes) |c| switch (c) {
        .L => if (depth == 0) return 0,
        .R, .AL => if (depth == 0) return 1,
        .LRI, .RLI, .FSI => depth += 1,
        .PDI => {
            if (depth > 0) depth -= 1 else if (in_isolate) return null;
        },
        .B => return null,
        else => {},
    };
    return null;
}

/// The levels of the code points `cps` in `levels` (the same length).
/// Gives the level of the first paragraph.
pub fn resolve(gpa: std.mem.Allocator, cps: []const u21, dir: Direction, levels: []u8) !u8 {
    std.debug.assert(levels.len == cps.len);
    const orig = try gpa.alloc(Class, cps.len);
    defer gpa.free(orig);
    for (cps, orig) |cp, *c| c.* = classOf(cp);
    var first: ?u8 = null;
    var start: usize = 0;
    while (start < cps.len) {
        var end = start;
        while (end < cps.len and orig[end] != .B) end += 1;
        if (end < cps.len) end += 1;
        const lvl = try paragraph(gpa, cps[start..end], orig[start..end], dir, levels[start..end]);
        if (first == null) first = lvl;
        start = end;
    }
    return first orelse switch (dir) {
        .rtl => 1,
        else => 0,
    };
}

const Override = enum { neutral, ltr, rtl };
const Entry = struct { level: u8, override: Override, isolate: bool };

fn paragraph(gpa: std.mem.Allocator, cps: []const u21, orig: []const Class, dir: Direction, levels: []u8) !u8 {
    const n = cps.len;
    const para: u8 = switch (dir) {
        .ltr => 0,
        .rtl => 1,
        .auto => firstStrong(orig, false) orelse 0,
    };
    const types = try gpa.dupe(Class, orig);
    defer gpa.free(types);

    // BD9: the matching PDI of each isolate initiator, and the matching
    // initiator of each PDI.
    const match = try gpa.alloc(usize, n);
    defer gpa.free(match);
    @memset(match, std.math.maxInt(usize));
    {
        var stack: std.ArrayListUnmanaged(usize) = .empty;
        defer stack.deinit(gpa);
        for (orig, 0..) |c, i| {
            if (isIsolateInit(c)) {
                try stack.append(gpa, i);
            } else if (c == .PDI) {
                if (stack.pop()) |o| {
                    match[o] = i;
                    match[i] = o;
                }
            } else if (c == .B) {
                stack.clearRetainingCapacity();
            }
        }
    }

    // X1 to X8.
    var stack: [max_depth + 2]Entry = undefined;
    var depth: usize = 1;
    stack[0] = .{ .level = para, .override = .neutral, .isolate = false };
    var overflow_isolate: usize = 0;
    var overflow_embedding: usize = 0;
    var valid_isolate: usize = 0;
    for (orig, 0..) |c, i| {
        const top = stack[depth - 1];
        switch (c) {
            .RLE, .LRE, .RLO, .LRO => {
                levels[i] = top.level;
                const rtl = c == .RLE or c == .RLO;
                const next: u8 = if (rtl) (top.level + 1) | 1 else (top.level + 2) & ~@as(u8, 1);
                if (next <= max_depth and overflow_isolate == 0 and overflow_embedding == 0) {
                    stack[depth] = .{ .level = next, .override = switch (c) {
                        .RLO => .rtl,
                        .LRO => .ltr,
                        else => .neutral,
                    }, .isolate = false };
                    depth += 1;
                } else if (overflow_isolate == 0) {
                    overflow_embedding += 1;
                }
            },
            .RLI, .LRI, .FSI => {
                levels[i] = top.level;
                switch (top.override) {
                    .ltr => types[i] = .L,
                    .rtl => types[i] = .R,
                    .neutral => {},
                }
                var rtl = c == .RLI;
                if (c == .FSI) {
                    const stop = if (match[i] != std.math.maxInt(usize)) match[i] else n;
                    rtl = (firstStrong(orig[i + 1 .. stop], true) orelse 0) == 1;
                }
                const next: u8 = if (rtl) (top.level + 1) | 1 else (top.level + 2) & ~@as(u8, 1);
                if (next <= max_depth and overflow_isolate == 0 and overflow_embedding == 0) {
                    valid_isolate += 1;
                    stack[depth] = .{ .level = next, .override = .neutral, .isolate = true };
                    depth += 1;
                } else {
                    overflow_isolate += 1;
                }
            },
            .PDI => {
                if (overflow_isolate > 0) {
                    overflow_isolate -= 1;
                } else if (valid_isolate > 0) {
                    overflow_embedding = 0;
                    while (!stack[depth - 1].isolate) depth -= 1;
                    depth -= 1;
                    valid_isolate -= 1;
                }
                const t = stack[depth - 1];
                levels[i] = t.level;
                switch (t.override) {
                    .ltr => types[i] = .L,
                    .rtl => types[i] = .R,
                    .neutral => {},
                }
            },
            .PDF => {
                levels[i] = top.level;
                if (overflow_isolate > 0) {} else if (overflow_embedding > 0) {
                    overflow_embedding -= 1;
                } else if (!top.isolate and depth >= 2) {
                    depth -= 1;
                }
            },
            .B => levels[i] = para,
            .BN => levels[i] = top.level,
            else => {
                levels[i] = top.level;
                switch (top.override) {
                    .ltr => types[i] = .L,
                    .rtl => types[i] = .R,
                    .neutral => {},
                }
            },
        }
    }

    // The levels of X1 to X8, which sos and eos read while the
    // sequences raise the levels of their code points (I1, I2).
    const embed = try gpa.dupe(u8, levels);
    defer gpa.free(embed);

    // X9: the code points that the rules after it skip.
    var kept: std.ArrayListUnmanaged(usize) = .empty;
    defer kept.deinit(gpa);
    for (orig, 0..) |c, i| if (!isRemoved(c)) try kept.append(gpa, i);

    // X10: the level runs (as ranges of `kept`), and the isolating run
    // sequences.
    const Run = struct { lo: usize, hi: usize };
    var runs: std.ArrayListUnmanaged(Run) = .empty;
    defer runs.deinit(gpa);
    {
        var k: usize = 0;
        while (k < kept.items.len) {
            var e = k + 1;
            while (e < kept.items.len and levels[kept.items[e]] == levels[kept.items[k]]) e += 1;
            try runs.append(gpa, .{ .lo = k, .hi = e });
            k = e;
        }
    }
    // The run of each kept index, to join a PDI to its initiator.
    const run_of = try gpa.alloc(usize, n);
    defer gpa.free(run_of);
    for (runs.items, 0..) |r, ri| {
        for (kept.items[r.lo..r.hi]) |i| run_of[i] = ri;
    }
    const used = try gpa.alloc(bool, runs.items.len);
    defer gpa.free(used);
    @memset(used, false);
    var seq: std.ArrayListUnmanaged(usize) = .empty;
    defer seq.deinit(gpa);
    for (runs.items, 0..) |r0, ri0| {
        if (used[ri0]) continue;
        // A run that starts with a PDI that matches an initiator joins
        // the sequence of that initiator.
        const head = kept.items[r0.lo];
        if (orig[head] == .PDI and match[head] != std.math.maxInt(usize)) continue;
        seq.clearRetainingCapacity();
        var ri = ri0;
        while (true) {
            used[ri] = true;
            const r = runs.items[ri];
            try seq.appendSlice(gpa, kept.items[r.lo..r.hi]);
            const last = kept.items[r.hi - 1];
            if (!isIsolateInit(orig[last]) or match[last] == std.math.maxInt(usize)) break;
            ri = run_of[match[last]];
        }
        try sequence(gpa, cps, orig, types, embed, levels, seq.items, para);
    }
    // A PDI with an initiator whose run was cut short (an initiator at
    // the end of the paragraph): any run left over is its own sequence.
    for (runs.items, 0..) |r, ri| {
        if (used[ri]) continue;
        used[ri] = true;
        seq.clearRetainingCapacity();
        try seq.appendSlice(gpa, kept.items[r.lo..r.hi]);
        try sequence(gpa, cps, orig, types, embed, levels, seq.items, para);
    }

    // The removed code points take the level of the code point before.
    for (orig, 0..) |c, i| {
        if (!isRemoved(c)) continue;
        levels[i] = if (i > 0) levels[i - 1] else para;
    }
    // L1: separators, and the white space and isolates before them and
    // at the end, go to the paragraph level.
    var i: usize = n;
    var trailing = true;
    while (i > 0) {
        i -= 1;
        const c = orig[i];
        if (c == .S or c == .B) {
            levels[i] = para;
            trailing = true;
        } else if (c == .WS or isIsolateInit(c) or c == .PDI or isRemoved(c)) {
            if (trailing) levels[i] = para;
        } else {
            trailing = false;
        }
    }
    return para;
}

fn strongOf(c: Class) ?Class {
    return switch (c) {
        .L => .L,
        .R, .AL, .EN, .AN => .R,
        else => null,
    };
}

fn isNeutral(c: Class) bool {
    return switch (c) {
        .B, .S, .WS, .ON, .LRI, .RLI, .FSI, .PDI => true,
        else => false,
    };
}

/// W1 to I2 on one isolating run sequence: the indexes `seq` of the
/// paragraph, in order.
fn sequence(gpa: std.mem.Allocator, cps: []const u21, orig: []const Class, types: []Class, embed: []const u8, levels: []u8, seq: []const usize, para: u8) !void {
    if (seq.len == 0) return;
    const level = embed[seq[0]];
    const e: Class = if (level & 1 == 1) .R else .L;
    // sos and eos: the higher of the level of the sequence and of the
    // level next to it, skipping the removed code points.
    const first = seq[0];
    var before: u8 = para;
    {
        var j = first;
        while (j > 0) {
            j -= 1;
            if (!isRemoved(orig[j])) {
                before = embed[j];
                break;
            }
        }
    }
    const last = seq[seq.len - 1];
    // An isolate initiator at the end has its PDI in no sequence of the
    // paragraph, so eos uses the paragraph level.
    var after: u8 = para;
    if (!isIsolateInit(orig[last])) {
        var j = last + 1;
        while (j < orig.len) : (j += 1) {
            if (!isRemoved(orig[j])) {
                after = embed[j];
                break;
            }
        }
    }
    const sos: Class = if (@max(level, before) & 1 == 1) .R else .L;
    const eos: Class = if (@max(level, after) & 1 == 1) .R else .L;

    const t = try gpa.alloc(Class, seq.len);
    defer gpa.free(t);
    for (seq, t) |i, *c| c.* = types[i];

    // W1: a mark gets the type of the code point before it, or ON
    // after an isolate initiator or a PDI.
    for (t, 0..) |*c, k| {
        if (c.* != .NSM) continue;
        if (k == 0) {
            c.* = sos;
        } else {
            const p = t[k - 1];
            c.* = if (isIsolateInit(p) or p == .PDI) .ON else p;
        }
    }
    // W2, W3: a European number after an Arabic letter is an Arabic
    // number, and an Arabic letter is R.
    {
        var strong = sos;
        for (t) |*c| {
            switch (c.*) {
                .L, .R, .AL => strong = c.*,
                .EN => if (strong == .AL) {
                    c.* = .AN;
                },
                else => {},
            }
        }
        for (t) |*c| if (c.* == .AL) {
            c.* = .R;
        };
    }
    // W4: one separator between two numbers of a kind.
    if (t.len >= 3) for (1..t.len - 1) |k| {
        const p = t[k - 1];
        const nx = t[k + 1];
        if (t[k] == .ES and p == .EN and nx == .EN) t[k] = .EN;
        if (t[k] == .CS and p == .EN and nx == .EN) t[k] = .EN;
        if (t[k] == .CS and p == .AN and nx == .AN) t[k] = .AN;
    };
    // W5: terminators next to a European number.
    {
        var k: usize = 0;
        while (k < t.len) {
            if (t[k] != .ET) {
                k += 1;
                continue;
            }
            var e2 = k;
            while (e2 < t.len and t[e2] == .ET) e2 += 1;
            const touch = (k > 0 and t[k - 1] == .EN) or (e2 < t.len and t[e2] == .EN);
            if (touch) @memset(t[k..e2], .EN);
            k = e2;
        }
    }
    // W6: the other separators and terminators are neutral.
    for (t) |*c| switch (c.*) {
        .ES, .ET, .CS => c.* = .ON,
        else => {},
    };
    // W7: a European number after L is L.
    {
        var strong = sos;
        for (t) |*c| switch (c.*) {
            .L, .R => strong = c.*,
            .EN => if (strong == .L) {
                c.* = .L;
            },
            else => {},
        };
    }
    // N0: the paired brackets.
    try brackets(gpa, cps, orig, seq, t, e, sos);
    // N1, N2: a run of neutrals between two strong types of one
    // direction gets it, and else the embedding direction.
    {
        var k: usize = 0;
        while (k < t.len) {
            if (!isNeutral(t[k])) {
                k += 1;
                continue;
            }
            var e2 = k;
            while (e2 < t.len and isNeutral(t[e2])) e2 += 1;
            const lead = if (k == 0) sos else strongOf(t[k - 1]) orelse e;
            const trail = if (e2 == t.len) eos else strongOf(t[e2]) orelse e;
            @memset(t[k..e2], if (lead == trail) lead else e);
            k = e2;
        }
    }
    // I1, I2.
    for (seq, t) |i, c| {
        if (level & 1 == 0) {
            switch (c) {
                .R => levels[i] = level + 1,
                .AN, .EN => levels[i] = level + 2,
                else => levels[i] = level,
            }
        } else {
            switch (c) {
                .L, .EN, .AN => levels[i] = level + 1,
                else => levels[i] = level,
            }
        }
    }
}

/// N0 on the types `t` of a sequence.
fn brackets(gpa: std.mem.Allocator, cps: []const u21, orig: []const Class, seq: []const usize, t: []Class, e: Class, sos: Class) !void {
    // BD16: the pairs, in the order of their opening brackets.
    const Pair = struct { open: usize, close: usize };
    var pairs: std.ArrayListUnmanaged(Pair) = .empty;
    defer pairs.deinit(gpa);
    const Open = struct { k: usize, pair: u21 };
    var stack: [63]Open = undefined;
    var depth: usize = 0;
    for (seq, 0..) |i, k| {
        if (t[k] != .ON) continue;
        const b = bracketOf(cps[i]) orelse continue;
        if (b.open) {
            if (depth == stack.len) break;
            stack[depth] = .{ .k = k, .pair = canonical(b.pair) };
            depth += 1;
        } else {
            const me = canonical(cps[i]);
            var d = depth;
            while (d > 0) {
                d -= 1;
                if (stack[d].pair == me) {
                    try pairs.append(gpa, .{ .open = stack[d].k, .close = k });
                    depth = d;
                    break;
                }
            }
        }
    }
    std.mem.sort(Pair, pairs.items, {}, struct {
        fn lt(_: void, a: Pair, b: Pair) bool {
            return a.open < b.open;
        }
    }.lt);
    const opposite: Class = if (e == .L) .R else .L;
    for (pairs.items) |p| {
        var found_e = false;
        var found_o = false;
        for (t[p.open + 1 .. p.close]) |c| {
            const s = strongOf(c) orelse continue;
            if (s == e) found_e = true else found_o = true;
        }
        var to: ?Class = null;
        if (found_e) {
            to = e;
        } else if (found_o) {
            // The context before the opening bracket.
            var ctx = sos;
            var k = p.open;
            while (k > 0) {
                k -= 1;
                if (strongOf(t[k])) |s| {
                    ctx = s;
                    break;
                }
            }
            to = if (ctx == opposite) opposite else e;
        }
        const c = to orelse continue;
        t[p.open] = c;
        t[p.close] = c;
        // The marks after each bracket take its type.
        for ([_]usize{ p.open, p.close }) |b| {
            var k = b + 1;
            while (k < t.len and orig[seq[k]] == .NSM) : (k += 1) t[k] = c;
        }
    }
}

/// L2: the visual order of a line with the levels `levels`. `order[v]`
/// is the logical index of the code point at visual place v.
pub fn reorder(levels: []const u8, order: []usize) void {
    std.debug.assert(order.len == levels.len);
    for (order, 0..) |*o, i| o.* = i;
    if (levels.len == 0) return;
    var high: u8 = 0;
    var low_odd: u8 = 255;
    for (levels) |l| {
        high = @max(high, l);
        if (l & 1 == 1) low_odd = @min(low_odd, l);
    }
    if (low_odd == 255) return;
    var l = high;
    while (l >= low_odd) : (l -= 1) {
        var i: usize = 0;
        while (i < levels.len) {
            if (levels[order[i]] < l) {
                i += 1;
                continue;
            }
            var j = i;
            while (j < levels.len and levels[order[j]] >= l) j += 1;
            std.mem.reverse(usize, order[i..j]);
            i = j;
        }
        if (l == 0) break;
    }
}

test {
    _ = @import("bidi_tests.zig");
}
