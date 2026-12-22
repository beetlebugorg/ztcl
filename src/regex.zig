//! Regular expressions: `regexp`, `regsub`, and the `-regexp` options.
//!
//! The syntax is that of re_syntax.n: advanced (ARE), extended (ERE),
//! basic (BRE), and literal patterns, with the embedded options.
//!
//! A pattern parses to a tree. The tree compiles to a program for a
//! Thompson simulation, which finds the leftmost match and its longest
//! end (or its shortest end, when the first quantifier of the pattern
//! is non-greedy). Its time is the program size times the text length.
//! A second pass then splits the known span over the tree to find the
//! capture groups. Each part of a concatenation takes the longest (or
//! shortest) length that leaves a match for the rest. When the part can
//! end at many positions, a simulation of its own program from the start
//! of the span gives the ends where it matches, and a simulation of the
//! program of the rest, reversed, from the end of the span gives the
//! starts where the rest matches. The split is the last (or the first)
//! position in both, so it takes two passes over the span. The compute
//! limit bounds each pass.
//!
//! In the program, a back reference is a copy of its group with no
//! assertion. So the program matches each text that the pattern matches,
//! and others. The simulation gives the starts and the ends, and the
//! second pass checks each one (`Matcher.otherEnd`).
//!
//! Before the first match, a program with no assert and no lookahead
//! runs as a lazy DFA over the thread lists of the simulation. Each
//! transition keeps the ticks of its step, so the step count is that of
//! the simulation.
//!
//! Positions in the matcher count characters. `Matcher.caps` has byte
//! offsets, for the callers that slice the subject.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const bytescan = @import("bytescan");
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const ucd = @import("ucd.zig");
const cmds = @import("cmds.zig");
const Value = value.Value;
const Interp = interp.Interp;
const Cmd = interp.Cmd;
const Error = interp.Error;

const inf = std.math.maxInt(u32);
const max_prog = 40000;
const max_memo = 1 << 20;
/// The capacity of `it.re_memo` that a new search keeps.
const memo_keep = 1 << 12;
/// The most bits of the bit table of the failed spans. The count of
/// entries of the table stays under `max_memo`, so the table and the
/// hash map keep the same spans.
const max_memo_bits = 1 << 18;

pub const Syntax = enum { are, ere, bre, literal };

pub const Options = struct {
    nocase: bool = false,
    /// `.` and `[^x]` do not match a newline.
    linestop: bool = false,
    /// `^` and `$` also match at a newline.
    lineanchor: bool = false,
    expanded: bool = false,
    syntax: Syntax = .are,
    /// The text start is not a line start, or the text end not a line end.
    notbol: bool = false,
    noteol: bool = false,
    /// Tcl has no captures for this pattern (`REG_NOSUB`).
    nosub: bool = false,
};

/// The bits of `regex_info`, in the order of `re_info` in the Tcl tests.
pub const Info = struct {
    pub const backref: u16 = 1;
    pub const lookahead: u16 = 2;
    pub const bounds: u16 = 4;
    pub const braces: u16 = 8;
    pub const bsalnum: u16 = 16;
    pub const pbotch: u16 = 32;
    pub const bbs: u16 = 64;
    pub const nonposix: u16 = 128;
    pub const unspec: u16 = 256;
    pub const unport: u16 = 512;
    pub const locale: u16 = 1024;
    pub const emptymatch: u16 = 2048;
    pub const impossible: u16 = 4096;
    pub const shortest: u16 = 8192;
};

const Range = struct { lo: u21, hi: u21 };

const Class = enum(u4) { alpha, upper, lower, digit, xdigit, alnum, print, blank, space, punct, graph, cntrl };

fn classHas(cl: Class, c: u21) bool {
    return switch (cl) {
        .alpha => ucd.isAlpha(c),
        .upper => ucd.isUpper(c),
        .lower => ucd.isLower(c),
        .digit => ucd.isDigit(c),
        .xdigit => c < 128 and std.ascii.isHex(@intCast(c)),
        .alnum => ucd.isAlnum(c),
        .print => ucd.isPrint(c),
        .blank => c == ' ' or c == '\t' or c == 0xA0 or c == 0x3000 or (c >= 0x2000 and c <= 0x200A),
        .space => ucd.isSpace(c),
        .punct => ucd.isPunct(c),
        .graph => ucd.isGraph(c),
        .cntrl => ucd.isControl(c),
    };
}

const Set = struct {
    bits: [4]u64 = @splat(0),
    ranges: std.ArrayList(Range) = .empty,
    classes: u16 = 0,
    word: bool = false,
    negate: bool = false,
    no_nl: bool = false,

    fn rawHas(s: *const Set, c: u21) bool {
        if (c < 256) return s.bits[c >> 6] & (@as(u64, 1) << @intCast(c & 63)) != 0;
        for (s.ranges.items) |r| if (c >= r.lo and c <= r.hi) return true;
        if (s.word and ucd.isWordChar(c)) return true;
        var m = s.classes;
        var i: u4 = 0;
        while (m != 0) : (i +%= 1) {
            if (m & 1 != 0 and classHas(@fromBackingInt(@intCast(i)), c)) return true;
            m >>= 1;
        }
        return false;
    }

    fn has(s: *const Set, c: u21) bool {
        if (s.no_nl and c == '\n') return false;
        return s.rawHas(c) != s.negate;
    }

    fn addRange(s: *Set, a: std.mem.Allocator, lo: u21, hi: u21) !void {
        var c = lo;
        while (c <= hi and c < 256) : (c += 1) s.bits[c >> 6] |= @as(u64, 1) << @intCast(c & 63);
        if (hi < 256) return;
        const n = s.ranges.items.len;
        if (n > 0 and lo == s.ranges.items[n - 1].hi + 1) {
            s.ranges.items[n - 1].hi = hi;
        } else try s.ranges.append(a, .{ .lo = @max(lo, 256), .hi = hi });
    }

    /// Adds the other case forms of the characters of the range. As in
    /// Tcl, the forms are those of the character of the pattern: `k` does
    /// not match the Kelvin sign U+212A, and U+212A matches `k`.
    fn addForms(s: *Set, a: std.mem.Allocator, lo: u21, hi: u21) !void {
        var c = lo;
        while (ucd.nextCased(c, hi)) |k| : (c = k + 1) {
            for (ucd.caseForms(k)) |f| if (f < lo or f > hi) try s.addRange(a, f, f);
        }
    }

    fn addClass(s: *Set, cl: Class) void {
        s.classes |= @as(u16, 1) << @backingInt(cl);
        for (0..256) |i| {
            if (classHas(cl, @intCast(i))) s.bits[i >> 6] |= @as(u64, 1) << @intCast(i & 63);
        }
    }

    fn addWord(s: *Set) void {
        s.word = true;
        for (0..256) |i| {
            if (ucd.isWordChar(@intCast(i))) s.bits[i >> 6] |= @as(u64, 1) << @intCast(i & 63);
        }
    }
};

const Assert = enum { bol, eol, line_bol, line_eol, text_start, text_end, word_start, word_end, word_b, not_word_b };

const Pref = enum { none, greedy, lazy };

const Node = struct {
    kind: union(enum) {
        empty,
        char: u21,
        set: *const Set,
        assert: Assert,
        look: struct { negate: bool, sub: *Node, start: u32 = 0 },
        group: struct { cap: ?u16, sub: *Node },
        cat: []const *Node,
        alt: []const *Node,
        /// `split`, when not empty, has two parts that match the same
        /// text as the repeat: `sub` one time less, and `sub`. The second
        /// one is the last pass, which gives the groups.
        repeat: struct { sub: *Node, min: u32, max: u32, greedy: bool, split: []const *Node = &.{} },
        backref: u16,
    },
    id: u32 = 0,
    pref: Pref = .none,
    /// The node sets no group: the first part of `split`.
    quiet: bool = false,
    /// True when the node has a back reference in it.
    ref: bool = false,
    /// The capture groups inside the node: first and one past the last.
    cap_lo: u16 = 0,
    cap_hi: u16 = 0,
    /// The least and the most characters that the node can match.
    min_len: u32 = 0,
    max_len: u32 = inf,
};

/// Sets `min_len` and `max_len` of a node and of the nodes under it.
/// Puts the node of each group in `groups`, which is empty for a
/// pattern with no back reference.
fn measure(n: *Node, groups: []?*Node) void {
    switch (n.kind) {
        .empty, .assert => {
            n.min_len = 0;
            n.max_len = 0;
        },
        .look => |l| {
            measure(l.sub, groups);
            n.min_len = 0;
            n.max_len = 0;
        },
        .char, .set => {
            n.min_len = 1;
            n.max_len = 1;
        },
        .backref => |k| {
            // With no group, it matches no text.
            n.min_len = if (groups[k]) |g| g.min_len else 1;
            n.max_len = if (groups[k]) |g| g.max_len else 1;
        },
        .group => |g| {
            if (groups.len != 0) if (g.cap) |k| {
                groups[k] = n;
            };
            measure(g.sub, groups);
            n.min_len = g.sub.min_len;
            n.max_len = g.sub.max_len;
        },
        .cat => |items| {
            var lo: u32 = 0;
            var hi: u32 = 0;
            for (items) |x| {
                measure(x, groups);
                lo +|= x.min_len;
                hi = if (hi == inf or x.max_len == inf) inf else hi +| x.max_len;
            }
            n.min_len = lo;
            n.max_len = hi;
        },
        .alt => |items| {
            var lo: u32 = inf;
            var hi: u32 = 0;
            for (items) |x| {
                measure(x, groups);
                lo = @min(lo, x.min_len);
                hi = @max(hi, x.max_len);
            }
            n.min_len = lo;
            n.max_len = hi;
        },
        .repeat => |r| {
            measure(r.sub, groups);
            n.min_len = r.sub.min_len *| r.min;
            n.max_len = timesMax(r.sub.max_len, r.max);
            if (r.split.len != 0) {
                r.split[0].min_len = r.sub.min_len *| (r.min - 1);
                r.split[0].max_len = timesMax(r.sub.max_len, if (r.max == inf) inf else r.max - 1);
            }
        },
    }
}

/// The most characters of `count` passes of at most `len` characters.
fn timesMax(len: u32, count: u32) u32 {
    if (len == 0 or count == 0) return 0;
    return if (len == inf or count == inf) inf else len *| count;
}

const Inst = union(enum) {
    char: u21,
    set: *const Set,
    assert: Assert,
    /// A lookahead: the program at `start`, ended by `match`.
    look: struct { negate: bool, start: u32 },
    split: struct { first: u32, second: u32 },
    jmp: u32,
    match,
};

pub const Regex = struct {
    prog: []const Inst,
    root: *Node,
    ncap: usize,
    nodes: u32,
    opts: Options,
    shortest: bool,
    has_backref: bool,
    info: u16,
    /// The characters that can start a match, or null.
    start: ?*const Start = null,
    /// True when a match can start only at the start position
    /// (`anchoredOf`).
    anchored: bool = false,
    /// True when the program has no lookahead and only the asserts of
    /// the start and the end of the text, so the simulation can use a
    /// DFA (`Dfa`).
    dfa: bool = false,
    /// True when the program has an assert of the end of the text. Then
    /// the step on the last character has its own transitions.
    dfa_end: bool = false,
    /// True when the pattern can match the empty string (`canBeEmpty`).
    empty: bool = true,
    /// The states of the lazy DFA, made on the first search. They stay
    /// with the pattern, so each later search uses them again. A state
    /// depends on its thread list alone, and a transition keeps its
    /// ticks, so a search counts the same ticks with a new DFA and with
    /// a kept one.
    states: ?*Dfa = null,
    /// The programs of the parts of a concatenation, for its split
    /// (`Matcher.splitEnd`): null for a part with a lookahead or a back
    /// reference.
    parts: std.AutoHashMapUnmanaged(PartKey, ?*Part) = .empty,
    /// The whole program as a part, for the DFA of `Matcher.oneStart`,
    /// and for the ends of `Matcher.otherEnd`.
    whole: ?*Part = null,
    /// Text that each match has, as UTF-8, or empty: a search with no
    /// such text after its start fails with no run of the engine
    /// (`needOf`, #2489).
    need: []const u8 = "",
};

/// The longest run of plain characters in a row that each match of
/// `root` has: the characters of the concatenation at the top, under
/// groups. Empty for none, and for `nocase`.
fn needOf(a: std.mem.Allocator, root: *const Node, opts: Options) std.mem.Allocator.Error![]const u8 {
    if (opts.nocase) return "";
    var n = root;
    while (n.kind == .group) n = n.kind.group.sub;
    const items: []const *Node = switch (n.kind) {
        .cat => |c| c,
        .char => @as(*const [1]*Node, @ptrCast(&n)),
        else => return "",
    };
    var best: []const *Node = &.{};
    var i: usize = 0;
    while (i < items.len) {
        if (items[i].kind != .char) {
            i += 1;
            continue;
        }
        var j = i;
        while (j < items.len and items[j].kind == .char) j += 1;
        if (j - i > best.len) best = items[i..j];
        i = j;
    }
    if (best.len == 0) return "";
    var out: std.ArrayList(u8) = .empty;
    for (best) |c| {
        // The text keeps a NUL as two bytes (`C0 80`) in some forms.
        if (c.kind.char == 0) return "";
        var b: [4]u8 = undefined;
        const k = std.unicode.utf8Encode(c.kind.char, &b) catch return "";
        try out.appendSlice(a, b[0..k]);
    }
    return out.items;
}

/// The start of the threads of `list` that the simulation does not
/// skip, when they have one start, else null.
fn oneStartOf(list: []const Thread, best: ?[2]usize, shortest: bool) ?u32 {
    var st: ?u32 = null;
    for (list) |t| {
        if (skips(best, shortest, t.start)) continue;
        if (st) |x| {
            if (x != t.start) return null;
        } else st = t.start;
    }
    return st;
}

/// True when the simulation skips a thread of `start`: a match exists,
/// and the thread starts after it, or at it for the shortest end.
fn skips(best: ?[2]usize, shortest: bool, start: usize) bool {
    const b = best orelse return false;
    return start > b[0] or (shortest and start == b[0]);
}

/// The program of a part of a concatenation, and the lazy DFA of
/// `Matcher.reach` over it.
const Part = struct {
    prog: []const Inst,
    /// One bit for each `Assert` of the program.
    asserts: u16,
    /// True when the program has a lookahead, so it has no DFA. Only
    /// the whole program can have one.
    look: bool = false,
    dfa: ?*PartDfa = null,
};

/// The lazy DFA of `Matcher.reach`. A state is the list of instructions
/// after a closure. A step from a list on a character depends only on
/// the list, the character, and the asserts that are true at the next
/// position (the mask of the position). So a transition keeps the next
/// state, the ticks of the step, and whether the step reaches `match`,
/// and a pass with the DFA counts the same ticks as the simulation.
const PartDfa = struct {
    /// The instructions of each state.
    states: std.ArrayList([]const u32) = .empty,
    /// The state of each list, by the bytes of its instructions.
    index: std.StringHashMapUnmanaged(u32) = .empty,
    /// For each state, one block of 256 transitions by character for
    /// each mask: a transition of `pack`, or `none`.
    next: std.ArrayList(u64) = .empty,
    /// The masks seen. A program with no assert has the one mask 0.
    masks: [max_masks]u16 = @splat(0),
    nmasks: u32 = 0,
    /// The place of the mask 0 in `masks`, or `no_state`.
    zero: u32 = no_state,
    /// The state of the empty list, or `no_state`.
    dead: u32 = no_state,
    /// The first closure at a position of each mask: a transition of
    /// `pack`, or `none`.
    first: [max_masks]u64 = @splat(none),
    /// The count of transitions of each state: 256 for each mask.
    stride: u32,

    const none = std.math.maxInt(u64);
    const no_state = std.math.maxInt(u32);

    /// A transition in 64 bits: the next state, the ticks of the step,
    /// and whether the step reaches `match`. The ticks of one step are
    /// at most twice the size of the program, far below 2^31.
    fn pack(to: u32, ticks: u32, hit: bool) u64 {
        return @as(u64, to) | @as(u64, ticks) << 32 | @as(u64, @intFromBool(hit)) << 63;
    }
    fn ticksOf(t: u64) u64 {
        return (t >> 32) & 0x7fff_ffff;
    }
    fn hitOf(t: u64) bool {
        return t >> 63 != 0;
    }

    /// The asserts that are false at each position that is neither the
    /// start nor the end of the text.
    const edge_bits: u16 = 1 << @backingInt(Assert.bol) | 1 << @backingInt(Assert.eol) | 1 << @backingInt(Assert.text_start) | 1 << @backingInt(Assert.text_end);

    /// The place in `next` of the transitions of state `s` for the mask
    /// 0, or null when the mask of `np` can differ from 0 or has no place
    /// yet. A fast loop then needs no mask.
    inline fn zeroAt(d: *const PartDfa, asserts: u16, s: u32, np: usize, m: *const Matcher) ?usize {
        if (asserts & ~edge_bits != 0 or d.zero == no_state) return null;
        if (asserts != 0 and (np == m.from or np == m.n)) return null;
        return @as(usize, s) * d.stride + @as(usize, d.zero) * 256;
    }
    /// The most states of one part. A pass that needs more goes on with
    /// the simulation.
    const max_states = 64;
    /// The most masks of one part. A position with another mask goes on
    /// with the simulation.
    const max_masks = 4;
};

/// Tests only: false makes `Matcher.reach` run the simulation alone, to
/// compare it with the DFA.
pub var part_dfa = true;

/// The bits of the asserts of a program.
fn assertBits(prog: []const Inst) u16 {
    var bits: u16 = 0;
    for (prog) |i| switch (i) {
        .assert => |x| bits |= @as(u16, 1) << @backingInt(x),
        else => {},
    };
    return bits;
}

/// A list of nodes of a concatenation, and the direction of its program.
const PartKey = struct { items: usize, len: usize, rev: bool };

/// The program of a list of nodes, ended by `match`: forward, or with
/// each concatenation in reverse order for a run from the end of a span
/// toward its start. Null when a node has a lookahead or a back
/// reference.
fn partProg(a: std.mem.Allocator, items: []const *Node, rev: bool) std.mem.Allocator.Error!?[]const Inst {
    var list: std.ArrayList(Inst) = .empty;
    var k: usize = 0;
    while (k < items.len) : (k += 1) {
        const x = if (rev) items[items.len - 1 - k] else items[k];
        if (!try emitPart(a, &list, x, rev)) return null;
    }
    try list.append(a, .match);
    return list.items;
}

fn emitPart(a: std.mem.Allocator, list: *std.ArrayList(Inst), n: *const Node, rev: bool) std.mem.Allocator.Error!bool {
    if (list.items.len >= max_prog) return false;
    switch (n.kind) {
        .look, .backref => return false,
        .empty => {},
        .char => |c| try list.append(a, .{ .char = c }),
        .set => |x| try list.append(a, .{ .set = x }),
        .assert => |x| try list.append(a, .{ .assert = x }),
        .group => |g| return emitPart(a, list, g.sub, rev),
        .cat => |items| {
            var k: usize = 0;
            while (k < items.len) : (k += 1) {
                if (!try emitPart(a, list, if (rev) items[items.len - 1 - k] else items[k], rev)) return false;
            }
        },
        .alt => |alts| {
            var jumps: std.ArrayList(u32) = .empty;
            for (alts, 0..) |x, i| {
                if (i + 1 < alts.len) {
                    const sp: u32 = @intCast(list.items.len);
                    try list.append(a, .{ .split = .{ .first = 0, .second = 0 } });
                    if (!try emitPart(a, list, x, rev)) return false;
                    try jumps.append(a, @intCast(list.items.len));
                    try list.append(a, .{ .jmp = 0 });
                    list.items[sp].split = .{ .first = sp + 1, .second = @intCast(list.items.len) };
                } else if (!try emitPart(a, list, x, rev)) return false;
            }
            for (jumps.items) |j| list.items[j].jmp = @intCast(list.items.len);
        },
        .repeat => |r| {
            for (0..r.min) |_| if (!try emitPart(a, list, r.sub, rev)) return false;
            if (r.max == inf) {
                const sp: u32 = @intCast(list.items.len);
                try list.append(a, .{ .split = .{ .first = 0, .second = 0 } });
                if (!try emitPart(a, list, r.sub, rev)) return false;
                try list.append(a, .{ .jmp = sp });
                list.items[sp].split = .{ .first = sp + 1, .second = @intCast(list.items.len) };
            } else {
                var splits: std.ArrayList(u32) = .empty;
                for (r.min..r.max) |_| {
                    try splits.append(a, @intCast(list.items.len));
                    try list.append(a, .{ .split = .{ .first = 0, .second = 0 } });
                    if (!try emitPart(a, list, r.sub, rev)) return false;
                }
                for (splits.items) |sp| list.items[sp].split = .{ .first = sp + 1, .second = @intCast(list.items.len) };
            }
        },
    }
    return true;
}

/// True when no instruction of the program depends on the position,
/// other than the asserts of the start and the end of the text. After
/// the first position of a search, the asserts of the start are false,
/// and the asserts of the end are true only after the last character.
fn dfaOk(prog: []const Inst) bool {
    for (prog) |i| switch (i) {
        .assert => |a| switch (a) {
            .bol, .eol, .text_start, .text_end => {},
            else => return false,
        },
        .look => return false,
        else => {},
    };
    return true;
}

/// True when the program has an assert of the end of the text.
fn hasEndAssert(prog: []const Inst) bool {
    for (prog) |i| switch (i) {
        .assert => |a| if (a == .eol or a == .text_end) return true,
        else => {},
    };
    return false;
}

/// The first step of a match. The threads from instruction 0 do not
/// depend on the position: no assert, no lookahead, and no empty match.
/// So a position whose character no first thread accepts adds the same
/// work at each place, and the simulation skips it.
const Start = struct {
    /// The characters below 256 that a first thread accepts.
    bytes: [256]bool,
    /// True when a first thread can accept a character above 255.
    high: bool,
    /// The ticks of one skipped position: one for each instruction of
    /// the closure of instruction 0, and one for the step of each
    /// thread.
    cost: u32,
};

/// The `Start` of a program, or null when the first threads depend on
/// the position or can match the empty string.
/// True when `s` has only ASCII bytes. It reads a vector at a time: a
/// search with -start on a long text pays this scan on each call.
fn isAscii(s: []const u8) bool {
    return bytescan.none(comptime bytescan.Set.range(0x80, 0xff), s);
}

/// True when each path from the start of the program begins with an
/// assert that holds only at the start position of the search (`\A`, or
/// `^` with no -line). Then a match can start only there, and a search
/// tries that one position (ztcl#1912).
fn anchoredOf(a: std.mem.Allocator, prog: []const Inst) std.mem.Allocator.Error!bool {
    const seen = try a.alloc(bool, prog.len);
    defer a.free(seen);
    @memset(seen, false);
    var work: std.ArrayList(u32) = .empty;
    defer work.deinit(a);
    try work.append(a, 0);
    while (work.pop()) |pc| {
        if (seen[pc]) continue;
        seen[pc] = true;
        switch (prog[pc]) {
            .jmp => |t| try work.append(a, t),
            .split => |sp| {
                try work.append(a, sp.second);
                try work.append(a, sp.first);
            },
            .assert => |x| if (x != .text_start and x != .bol) return false,
            else => return false,
        }
    }
    return true;
}

fn startOf(a: std.mem.Allocator, prog: []const Inst) std.mem.Allocator.Error!?*const Start {
    const seen = try a.alloc(bool, prog.len);
    @memset(seen, false);
    var work: std.ArrayList(u32) = .empty;
    try work.append(a, 0);
    var st: Start = .{ .bytes = @splat(false), .high = false, .cost = 0 };
    while (work.pop()) |pc| {
        if (seen[pc]) continue;
        seen[pc] = true;
        st.cost += 1;
        switch (prog[pc]) {
            .jmp => |t| try work.append(a, t),
            .split => |sp| {
                try work.append(a, sp.second);
                try work.append(a, sp.first);
            },
            .assert, .look, .match => return null,
            .char => |c| {
                st.cost += 1;
                if (c < 256) st.bytes[c] = true else st.high = true;
            },
            .set => |set| {
                st.cost += 1;
                st.high = true;
                for (&st.bytes, 0..) |*b, c| {
                    if (set.has(@intCast(c))) b.* = true;
                }
            },
        }
    }
    const out = try a.create(Start);
    out.* = st;
    return out;
}

const Fault = struct {
    const paren = "REG_EPAREN";
    const brace = "REG_EBRACE";
    const brack = "REG_EBRACK";
    const badrpt = "REG_BADRPT";
    const badbr = "REG_BADBR";
    const escape = "REG_EESCAPE";
    const subreg = "REG_ESUBREG";
    const range = "REG_ERANGE";
    const ctype = "REG_ECTYPE";
    const collate = "REG_ECOLLATE";
    const badopt = "REG_BADOPT";
    const toobig = "REG_ETOOBIG";
    const badpat = "REG_BADPAT";
};

fn faultText(code: []const u8) []const u8 {
    const eql_ = std.mem.eql;
    if (eql_(u8, code, Fault.paren)) return "parentheses () not balanced";
    if (eql_(u8, code, Fault.brace)) return "braces {} not balanced";
    if (eql_(u8, code, Fault.brack)) return "brackets [] not balanced";
    if (eql_(u8, code, Fault.badrpt)) return "quantifier operand invalid";
    if (eql_(u8, code, Fault.badbr)) return "invalid repetition count(s)";
    if (eql_(u8, code, Fault.escape)) return "invalid escape \\ sequence";
    if (eql_(u8, code, Fault.subreg)) return "invalid backreference number";
    if (eql_(u8, code, Fault.range)) return "invalid character range";
    if (eql_(u8, code, Fault.ctype)) return "invalid character class";
    if (eql_(u8, code, Fault.collate)) return "invalid collating element";
    if (eql_(u8, code, Fault.badopt)) return "invalid embedded option";
    if (eql_(u8, code, Fault.toobig)) return "regular expression is too big";
    // regerrs.h of Tcl.
    if (eql_(u8, code, Fault.badpat)) return "invalid regexp (reg version 0.8)";
    return "invalid regular expression";
}

const Parser = struct {
    it: *Interp,
    src: []const u21,
    pos: usize = 0,
    opts: Options,
    ncap: u16 = 1,
    /// In a BRE, the atom follows the leading `^`.
    after_caret: bool = false,
    /// The last item of bracketChar was an equivalence class [=x=].
    last_equiv: bool = false,
    /// The count of the lookaheads that the parse is in. A group in a
    /// lookahead has no capture and no number, as in Tcl.
    look_depth: u16 = 0,
    /// A capture group is closed when its bit is set.
    closed: std.StaticBitSet(1024) = .empty,
    nodes: u32 = 0,
    depth: u32 = 0,
    info: u16 = 0,
    has_backref: bool = false,

    fn fail(p: *Parser, code: []const u8) Error {
        const a = p.it.alloc();
        const text = if (p.it.tcl9() and std.mem.eql(u8, code, Fault.badrpt)) "invalid quantifier operand" else faultText(code);
        const head = if (p.it.tcl9()) "cannot" else "couldn't";
        p.it.result = .{ .str = try std.fmt.allocPrint(a, "{s} compile regular expression pattern: {s}", .{ head, text }) };
        p.it.err.code = try value.newList(a, &.{ .{ .str = "REGEXP" }, .{ .str = code }, .{ .str = text } });
        return error.TclError;
    }

    fn node(p: *Parser, n: Node) Error!*Node {
        const out = try p.it.alloc().create(Node);
        out.* = n;
        out.id = p.nodes;
        p.nodes += 1;
        if (p.nodes > max_prog) return p.fail(Fault.toobig);
        return out;
    }

    fn more(p: *const Parser) bool {
        return p.pos < p.src.len;
    }

    fn peek(p: *const Parser) u21 {
        return p.src[p.pos];
    }

    fn at(p: *const Parser, k: usize) ?u21 {
        return if (p.pos + k < p.src.len) p.src[p.pos + k] else null;
    }

    fn are(p: *const Parser) bool {
        return p.opts.syntax == .are;
    }

    fn bre(p: *const Parser) bool {
        return p.opts.syntax == .bre;
    }

    /// Skips white space and comments in expanded mode.
    fn skip(p: *Parser) void {
        const start = p.pos;
        defer if (p.pos != start) {
            p.info |= Info.nonposix;
        };
        while (p.are() and p.more() and p.peek() == '(' and p.at(1) == '?' and p.at(2) == '#') {
            // A comment (?#...) of an ARE.
            var k = p.pos + 3;
            while (k < p.src.len and p.src[k] != ')') k += 1;
            p.pos = @min(k + 1, p.src.len);
        }
        if (!p.opts.expanded) return;
        while (p.more()) {
            const c = p.peek();
            if (c == '(' and p.are() and p.at(1) == '?' and p.at(2) == '#') {
                var k = p.pos + 3;
                while (k < p.src.len and p.src[k] != ')') k += 1;
                p.pos = @min(k + 1, p.src.len);
            } else if (c == ' ' or (c >= 9 and c <= 13)) {
                p.pos += 1;
            } else if (c == '#') {
                while (p.more() and p.peek() != '\n') p.pos += 1;
            } else break;
        }
    }

    fn charNode(p: *Parser, c: u21) Error!*Node {
        if (p.opts.nocase and ucd.nextCased(c, c) != null) {
            const a = p.it.alloc();
            const s = try a.create(Set);
            s.* = .{};
            try s.addRange(a, c, c);
            try s.addForms(a, c, c);
            return p.node(.{ .kind = .{ .set = s } });
        }
        return p.node(.{ .kind = .{ .char = c } });
    }

    fn atClose(p: *const Parser, depth_open: bool) bool {
        if (!p.more()) return true;
        if (p.bre()) return p.peek() == '\\' and p.at(1) == ')';
        if (p.peek() == ')') return depth_open or p.opts.syntax != .ere;
        return p.peek() == '|';
    }

    fn parseAlt(p: *Parser, depth_open: bool) Error!*Node {
        if (p.depth > 100) return p.fail(Fault.toobig);
        p.depth += 1;
        defer p.depth -= 1;
        const first_cap = p.ncap;
        var alts: std.ArrayList(*Node) = .empty;
        while (true) {
            try alts.append(p.it.alloc(), try p.parseBranch(depth_open));
            if (!p.bre() and p.more() and p.peek() == '|') {
                p.pos += 1;
            } else break;
        }
        if (alts.items.len == 1) return alts.items[0];
        const n = try p.node(.{ .kind = .{ .alt = alts.items }, .pref = .greedy, .ref = anyRef(alts.items) });
        n.cap_lo = first_cap;
        n.cap_hi = p.ncap;
        return n;
    }

    fn parseBranch(p: *Parser, depth_open: bool) Error!*Node {
        const first_cap = p.ncap;
        var items: std.ArrayList(*Node) = .empty;
        var pref: Pref = .none;
        var first = true;
        var first_item = true;
        while (true) {
            p.skip();
            if (p.atClose(depth_open)) break;
            p.after_caret = p.bre() and !first_item and first;
            var a = try p.parseAtom(first, depth_open);
            // In a BRE, a `*` after a leading `^` is a plain character,
            // and the `^` takes no quantifier.
            const caret = p.bre() and first and a.kind == .assert and (a.kind.assert == .bol or a.kind.assert == .line_bol);
            first = caret;
            first_item = false;
            p.skip();
            if (!caret) a = try p.quantify(a);
            if (pref == .none) pref = a.pref;
            try items.append(p.it.alloc(), a);
        }
        if (items.items.len == 0) {
            if (!p.bre() and p.more() and p.peek() == '|' and p.opts.syntax == .ere) return p.fail(Fault.badpat);
            if (p.opts.syntax == .ere and (!p.more() or p.peek() == ')')) return p.fail(Fault.badpat);
            p.info |= Info.unspec;
            return p.node(.{ .kind = .empty });
        }
        if (items.items.len == 1) return items.items[0];
        const n = try p.node(.{ .kind = .{ .cat = items.items }, .pref = pref, .ref = anyRef(items.items) });
        n.cap_lo = first_cap;
        n.cap_hi = p.ncap;
        return n;
    }

    fn number(p: *Parser) ?u32 {
        if (!p.more() or p.peek() < '0' or p.peek() > '9') return null;
        var n: u32 = 0;
        while (p.more() and p.peek() >= '0' and p.peek() <= '9') : (p.pos += 1) n = n *| 10 +| (p.peek() - '0');
        return n;
    }

    /// A `{` at the position starts a bound: a digit follows, after the
    /// blanks of expanded mode.
    fn boundStarts(p: *Parser) bool {
        const save = p.pos;
        defer p.pos = save;
        p.pos += 1;
        p.skip();
        return p.more() and p.peek() >= '0' and p.peek() <= '9';
    }

    fn quantify(p: *Parser, atom: *Node) Error!*Node {
        if (!p.more()) return atom;
        const q = p.peek();
        var min: u32 = 0;
        var max: u32 = inf;
        var is_bound = false;
        if (p.bre()) {
            if (q == '*') {
                p.pos += 1;
            } else if (q == '\\' and p.at(1) == '{') {
                p.pos += 2;
                is_bound = true;
                min = p.number() orelse return p.fail(Fault.badbr);
                max = min;
                if (p.more() and p.peek() == ',') {
                    p.pos += 1;
                    max = p.number() orelse inf;
                }
                if (!p.more()) return p.fail(Fault.brace);
                if (!(p.peek() == '\\' and p.at(1) == '}')) return p.fail(Fault.badbr);
                p.pos += 2;
            } else return atom;
        } else if (q == '*') {
            p.pos += 1;
        } else if (q == '+') {
            min = 1;
            p.pos += 1;
        } else if (q == '?') {
            max = 1;
            p.pos += 1;
        } else if (q == '{' and p.boundStarts()) {
            // In expanded mode the blanks in a bound do not count, as the
            // lexer of Tcl skips them: `{ 1 , 2 }`.
            p.pos += 1;
            p.skip();
            is_bound = true;
            min = p.number().?;
            max = min;
            p.skip();
            if (p.more() and p.peek() == ',') {
                p.pos += 1;
                p.skip();
                max = p.number() orelse inf;
                p.skip();
            }
            if (!p.more()) return p.fail(Fault.brace);
            if (p.peek() != '}') return p.fail(Fault.badbr);
            p.pos += 1;
        } else return atom;
        if (is_bound) {
            p.info |= Info.bounds;
            if (min > 255 or (max != inf and (max > 255 or max < min))) return p.fail(Fault.badbr);
        }
        var greedy = true;
        if (p.are() and p.more() and p.peek() == '?') {
            greedy = false;
            p.pos += 1;
            p.info |= Info.nonposix;
        }
        if (atom.kind == .assert or atom.kind == .look) return p.fail(Fault.badrpt);
        p.skip();
        if (p.more() and !p.bre()) {
            const c = p.peek();
            if (c == '*' or c == '+' or c == '?' or (c == '{' and p.boundStarts())) return p.fail(Fault.badrpt);
        }
        // The atom has no pass, so its groups have no part in the match.
        if (max == 0) return p.node(.{ .kind = .empty });
        // A fixed count keeps the preference of the atom.
        const fixed = min == max;
        const pref: Pref = if (fixed) atom.pref else if (greedy) .greedy else .lazy;
        var split: []const *Node = &.{};
        if (min >= 1 and max > 1 and atom.cap_lo < atom.cap_hi and !atom.ref) {
            const most = if (max == inf) inf else max - 1;
            const before = try p.node(.{ .kind = .{ .repeat = .{ .sub = atom, .min = min - 1, .max = most, .greedy = greedy } }, .pref = pref, .quiet = true });
            split = try p.it.alloc().dupe(*Node, &.{ before, atom });
        }
        const n = try p.node(.{ .kind = .{ .repeat = .{ .sub = atom, .min = min, .max = max, .greedy = greedy, .split = split } }, .pref = pref, .ref = atom.ref });
        n.cap_lo = atom.cap_lo;
        n.cap_hi = atom.cap_hi;
        return n;
    }

    fn classNode(p: *Parser, which: u8) Error!*Node {
        const a = p.it.alloc();
        const s = try a.create(Set);
        s.* = .{};
        switch (which | 32) {
            'd' => s.addClass(.digit),
            's' => s.addClass(.space),
            else => s.addWord(),
        }
        if (which < 'a') {
            s.negate = true;
            s.no_nl = p.opts.linestop;
        }
        return p.node(.{ .kind = .{ .set = s } });
    }

    fn anyNode(p: *Parser) Error!*Node {
        const a = p.it.alloc();
        const s = try a.create(Set);
        s.* = .{ .negate = true, .no_nl = p.opts.linestop };
        return p.node(.{ .kind = .{ .set = s } });
    }

    fn assertNode(p: *Parser, as: Assert) Error!*Node {
        return p.node(.{ .kind = .{ .assert = as } });
    }

    fn parseGroup(p: *Parser, cap: ?u16) Error!*Node {
        // The first group that can open inside this group. A group with
        // no capture covers only the groups that open inside it, not a
        // group before it (a character node gives cap_lo 0).
        const first = p.ncap;
        const sub = try p.parseAlt(true);
        if (p.bre()) {
            if (!(p.more() and p.peek() == '\\' and p.at(1) == ')')) return p.fail(Fault.paren);
            p.pos += 2;
        } else {
            if (!p.more() or p.peek() != ')') return p.fail(Fault.paren);
            p.pos += 1;
        }
        if (cap) |k| {
            if (k < 1024) p.closed.set(k);
        }
        const n = try p.node(.{ .kind = .{ .group = .{ .cap = cap, .sub = sub } }, .pref = sub.pref, .ref = sub.ref });
        n.cap_lo = if (cap) |k| k else first;
        n.cap_hi = p.ncap;
        return n;
    }

    fn parseAtom(p: *Parser, first: bool, depth_open: bool) Error!*Node {
        const c = p.peek();
        if (p.opts.syntax == .bre) return p.parseBreAtom(c, first);
        p.pos += 1;
        switch (c) {
            '(' => {
                if (p.are() and p.more() and p.peek() == '?') {
                    const k = p.at(1) orelse return p.fail(Fault.badrpt);
                    if (k == ':') {
                        p.pos += 2;
                        p.info |= Info.nonposix;
                        return p.parseGroup(null);
                    }
                    if (k == '=' or k == '!') {
                        p.pos += 2;
                        p.info |= Info.lookahead | Info.nonposix;
                        p.look_depth += 1;
                        const sub = try p.parseAlt(true);
                        p.look_depth -= 1;
                        if (!p.more() or p.peek() != ')') return p.fail(Fault.paren);
                        p.pos += 1;
                        return p.node(.{ .kind = .{ .look = .{ .negate = k == '!', .sub = sub } } });
                    }
                    return p.fail(Fault.badrpt);
                }
                const cap = if (p.opts.nosub or p.look_depth > 0) null else blk: {
                    const k = p.ncap;
                    p.ncap += 1;
                    break :blk @as(?u16, k);
                };
                return p.parseGroup(cap);
            },
            '*', '+', '?' => return p.fail(Fault.badrpt),
            '{' => {
                p.pos -= 1;
                const bound = p.boundStarts();
                p.pos += 1;
                if (bound) return p.fail(Fault.badrpt);
                p.info |= Info.braces | Info.unspec;
                return p.charNode('{');
            },
            '.' => return p.anyNode(),
            '^' => return p.assertNode(if (p.opts.lineanchor) .line_bol else .bol),
            '$' => return p.assertNode(if (p.opts.lineanchor) .line_eol else .eol),
            '[' => return p.parseBracket(),
            '\\' => return p.parseEscape(),
            ')' => {
                if (p.opts.syntax == .ere and !depth_open) {
                    p.info |= Info.pbotch;
                    return p.charNode(')');
                }
                return p.fail(Fault.paren);
            },
            else => return p.charNode(c),
        }
    }

    fn parseBreAtom(p: *Parser, c: u21, first: bool) Error!*Node {
        p.pos += 1;
        switch (c) {
            '*' => {
                if (first) return p.charNode('*');
                return p.fail(Fault.badrpt);
            },
            '.' => return p.anyNode(),
            '[' => return p.parseBracket(),
            '^' => {
                // Only the first `^` is an anchor: `^^` matches a `^`.
                if (first and !p.after_caret) {
                    if (p.depth > 1) p.info |= Info.unspec;
                    return p.assertNode(if (p.opts.lineanchor) .line_bol else .bol);
                }
                return p.charNode('^');
            },
            '$' => {
                if (!p.more() or (p.peek() == '\\' and p.at(1) == ')')) {
                    if (p.more()) p.info |= Info.unspec;
                    return p.assertNode(if (p.opts.lineanchor) .line_eol else .eol);
                }
                return p.charNode('$');
            },
            '\\' => {
                if (!p.more()) return p.fail(Fault.escape);
                const e = p.peek();
                p.pos += 1;
                switch (e) {
                    '(' => {
                        const cap = if (p.opts.nosub or p.look_depth > 0) null else blk: {
                            const k = p.ncap;
                            p.ncap += 1;
                            break :blk @as(?u16, k);
                        };
                        return p.parseGroup(cap);
                    },
                    ')' => return p.fail(Fault.paren),
                    '{' => return p.fail(Fault.badrpt),
                    '<', '>' => {
                        p.info |= Info.nonposix | Info.locale;
                        return p.assertNode(if (e == '<') .word_start else .word_end);
                    },
                    '1'...'9' => return p.backref(e - '0'),
                    else => {
                        if (e < 128 and std.ascii.isAlphanumeric(@intCast(e))) p.info |= Info.bsalnum | Info.unspec;
                        return p.charNode(e);
                    },
                }
            },
            else => return p.charNode(c),
        }
    }

    fn backref(p: *Parser, k: u32) Error!*Node {
        if (k >= p.ncap or k >= 1024 or !p.closed.isSet(k)) return p.fail(Fault.subreg);
        p.has_backref = true;
        p.info |= Info.backref;
        return p.node(.{ .kind = .{ .backref = @intCast(k) }, .ref = true });
    }

    /// lexdigits of Tcl: at most MAXN digits, and no digit more once the
    /// value is past 0x10FFF.
    fn hexDigits(p: *Parser, maxn: usize) ?u32 {
        var n: u32 = 0;
        var k: usize = 0;
        while (k < maxn and p.more() and n <= 0x10FFF) : (k += 1) {
            const c = p.peek();
            if (c >= 128 or !std.ascii.isHex(@intCast(c))) break;
            n = n *% 16 +% (std.fmt.charToDigit(@intCast(c), 16) catch 0);
            p.pos += 1;
        }
        return if (k == 0) null else n;
    }

    /// The character of a character escape, or null.
    fn charEscape(p: *Parser, e: u21) Error!?u21 {
        switch (e) {
            'a' => {
                p.info |= Info.locale;
                return 7;
            },
            'b' => return 8,
            'B' => return '\\',
            'e' => return 27,
            'f' => return 12,
            'n' => return '\n',
            'r' => return '\r',
            't' => return '\t',
            'v' => return 11,
            'c' => {
                if (!p.more()) return p.fail(Fault.escape);
                const x = p.peek();
                p.pos += 1;
                return x & 31;
            },
            'u' => {
                const n = p.hexDigits(4) orelse return p.fail(Fault.escape);
                return @intCast(n);
            },
            'U' => {
                // Tcl 9 rule: lexdigits of regc_lex.c reads up to 8 digits and
                // stops once the value is past 0x10FFF. The value is kept,
                // so \U1000000 is U+100000 then "0".
                const n = p.hexDigits(8) orelse return p.fail(Fault.escape);
                // lexescape of regc_lex.c (8.6.16): a value over 0xFFFF is U+FFFD.
                if (!p.it.tcl9() and n > 0xFFFF) return 0xFFFD;
                return @intCast(n);
            },
            'x' => {
                // Tcl 8.6 reads at most two digits (lexescape of
                // regc_lex.c).
                if (!p.it.tcl9()) {
                    const v = p.hexDigits(2) orelse return p.fail(Fault.escape);
                    return @intCast(v);
                }
                // All hex digits count, and the last two give the value.
                var n: u32 = 0;
                var k: usize = 0;
                while (p.more() and p.peek() < 128 and std.ascii.isHex(@intCast(p.peek()))) : (k += 1) {
                    n = (n *% 16 +% (std.fmt.charToDigit(@intCast(p.peek()), 16) catch 0)) & 0xFFFF;
                    p.pos += 1;
                }
                if (k == 0) return p.fail(Fault.escape);
                return @intCast(n);
            },
            '0' => {
                var n: u32 = 0;
                var k: usize = 0;
                while (k < 2 and p.more() and p.peek() >= '0' and p.peek() <= '7') : (k += 1) {
                    n = n * 8 + (p.peek() - '0');
                    p.pos += 1;
                }
                return @intCast(n);
            },
            else => return null,
        }
    }

    fn parseEscape(p: *Parser) Error!*Node {
        if (!p.more()) return p.fail(Fault.escape);
        const e = p.peek();
        p.pos += 1;
        if (p.opts.syntax == .ere) {
            if (e < 128 and std.ascii.isAlphanumeric(@intCast(e))) p.info |= Info.bsalnum | Info.unspec;
            return p.charNode(e);
        }
        if (e < 128 and std.ascii.isAlphanumeric(@intCast(e))) p.info |= Info.nonposix;
        // Tcl 9.1 takes \z as \Z, the end of the text (regc_lex.c, lexescape).
        if (e == 'z' and p.it.tcl9()) return p.assertNode(.text_end);
        switch (e) {
            'd', 'D', 's', 'S', 'w', 'W' => {
                p.info |= Info.locale;
                return p.classNode(@intCast(e));
            },
            'A' => return p.assertNode(.text_start),
            'Z' => return p.assertNode(.text_end),
            'm', 'M', 'y', 'Y' => {
                p.info |= Info.locale;
                return p.assertNode(switch (e) {
                    'm' => .word_start,
                    'M' => .word_end,
                    'y' => .word_b,
                    else => .not_word_b,
                });
            },
            '1'...'9' => {
                // More digits are a back reference when a group has that
                // number, and otherwise an octal value.
                var k: usize = p.pos;
                var n: u32 = e - '0';
                while (k < p.src.len and p.src[k] >= '0' and p.src[k] <= '9') : (k += 1) n = n *| 10 +| (p.src[k] - '0');
                if (k == p.pos or n < p.ncap) {
                    p.pos = k;
                    return p.backref(n);
                }
                p.info |= Info.unport;
                var o: u32 = e - '0';
                if (e > '7') return p.fail(Fault.subreg);
                var used: usize = 0;
                while (used < 2 and p.more() and p.peek() >= '0' and p.peek() <= '7') : (used += 1) {
                    o = o * 8 + (p.peek() - '0');
                    p.pos += 1;
                }
                // Past 0377 the last digit is no part of it, as in Tcl.
                if (o > 0xFF) {
                    p.pos -= 1;
                    o >>= 3;
                }
                return p.charNode(@intCast(o));
            },
            else => {},
        }
        if (e == 'c' or e == 'x' or e == '0') p.info |= Info.unport;
        if (e == 'e') p.info |= Info.unport | Info.locale;
        if (try p.charEscape(e)) |c| return p.charNode(c);
        if (e < 128 and std.ascii.isAlphanumeric(@intCast(e))) return p.fail(Fault.escape);
        return p.charNode(e);
    }

    /// One character of a bracket, or a collating element.
    fn bracketChar(p: *Parser) Error!u21 {
        p.last_equiv = false;
        if (!p.more()) return p.fail(Fault.brack);
        var c = p.peek();
        p.pos += 1;
        if (c == '[' and p.more() and (p.peek() == '.' or p.peek() == '=')) {
            const kind = p.peek();
            p.pos += 1;
            const start = p.pos;
            while (p.pos + 1 < p.src.len and !(p.src[p.pos] == kind and p.src[p.pos + 1] == ']')) p.pos += 1;
            if (p.pos + 1 >= p.src.len) return p.fail(Fault.brack);
            const name = p.src[start..p.pos];
            p.pos += 2;
            if (name.len == 0) return p.fail(Fault.collate);
            p.last_equiv = kind == '=';
            // lexer of regc_lex.c: [= and [. mark the locale; names of regc_locale.c (element).
            if (kind == '=') p.info |= Info.locale;
            if (name.len == 1) return name[0];
            p.info |= Info.locale;
            return collateName(name) orelse p.fail(Fault.collate);
        }
        if (c == '\\') p.info |= Info.bbs;
        if (c == '\\' and p.are()) {
            if (!p.more()) return p.fail(Fault.brack);
            const e = p.peek();
            p.pos += 1;
            p.info |= Info.nonposix;
            if (e == 'x' or e == 'c' or e == '0' or e == 'e') p.info |= Info.unport;
            if (e == 'e') p.info |= Info.locale;
            if (try p.charEscape(e)) |x| return x;
            if (e < 128 and std.ascii.isAlphanumeric(@intCast(e))) return p.fail(Fault.escape);
            c = e;
        }
        return c;
    }

    fn parseBracket(p: *Parser) Error!*Node {
        const a = p.it.alloc();
        // [[:<:]] and [[:>:]] are the word boundaries.
        if (p.pos + 5 < p.src.len + 1 and p.pos + 4 < p.src.len and p.src[p.pos] == '[' and p.src[p.pos + 1] == ':' and (p.src[p.pos + 2] == '<' or p.src[p.pos + 2] == '>') and p.src[p.pos + 3] == ':' and p.src[p.pos + 4] == ']' and p.pos + 5 < p.src.len and p.src[p.pos + 5] == ']') {
            const start = p.src[p.pos + 2] == '<';
            p.pos += 6;
            p.info |= Info.nonposix | Info.locale;
            return p.assertNode(if (start) .word_start else .word_end);
        }
        const s = try a.create(Set);
        s.* = .{};
        if (p.more() and p.peek() == '^') {
            s.negate = true;
            s.no_nl = p.opts.linestop;
            p.pos += 1;
        }
        var first = true;
        while (true) : (first = false) {
            if (!p.more()) return p.fail(Fault.brack);
            const c = p.peek();
            if (c == ']' and !first) {
                p.pos += 1;
                break;
            }
            if (c == '[' and p.at(1) == ':') {
                var k = p.pos + 2;
                while (k + 1 < p.src.len and !(p.src[k] == ':' and p.src[k + 1] == ']')) k += 1;
                if (k + 1 >= p.src.len) return p.fail(Fault.brack);
                var buf: [16]u8 = undefined;
                const name = p.src[p.pos + 2 .. k];
                if (name.len >= buf.len) return p.fail(Fault.ctype);
                for (name, 0..) |x, i| buf[i] = if (x < 128) @intCast(x) else '?';
                const cl = std.meta.stringToEnum(Class, buf[0..name.len]) orelse return p.fail(Fault.ctype);
                // With no regard to case, Tcl takes these two as [:alnum:].
                s.addClass(if (p.opts.nocase and (cl == .upper or cl == .lower)) .alnum else cl);
                p.info |= Info.locale;
                p.pos = k + 2;
                continue;
            }
            if (c == '\\' and p.are() and p.at(1) != null) {
                const e = p.at(1).?;
                if (e == 'd' or e == 's' or e == 'w') {
                    p.info |= Info.bbs | Info.nonposix | Info.locale;
                    p.pos += 2;
                    switch (e) {
                        'd' => s.addClass(.digit),
                        's' => s.addClass(.space),
                        else => s.addWord(),
                    }
                    continue;
                }
                if (e == 'D' or e == 'S' or e == 'W') return p.fail(Fault.range);
            }
            const lo = try p.bracketChar();
            const lo_equiv = p.last_equiv;
            var hi = lo;
            if (p.more() and p.peek() == '-' and p.at(1) != null and p.at(1).? != ']') {
                // As brackpart of Tcl: an equivalence class or a
                // character class cannot end a range, nor start one.
                if (lo_equiv) return p.fail(Fault.range);
                p.pos += 1;
                if (p.peek() == '[' and (p.at(1) == ':' or p.at(1) == '=')) return p.fail(Fault.range);
                hi = try p.bracketChar();
                if (p.last_equiv) return p.fail(Fault.range);
                if (hi < lo) return p.fail(Fault.range);
                // A range is no end of another one: [a-b-c].
                if (p.more() and p.peek() == '-' and p.at(1) != null and p.at(1).? != ']') return p.fail(Fault.range);
            }
            if (lo != hi) p.info |= Info.unport;
            try s.addRange(a, lo, hi);
            if (p.opts.nocase) try s.addForms(a, lo, hi);
        }
        return p.node(.{ .kind = .{ .set = s } });
    }
};

/// The names of collating elements of the POSIX locale that patterns use.
fn collateName(name: []const u21) ?u21 {
    var buf: [32]u8 = undefined;
    if (name.len > buf.len) return null;
    for (name, 0..) |x, i| {
        if (x >= 128) return null;
        buf[i] = @intCast(x);
    }
    // cnames of regc_locale.c of Tcl.
    const table = [_]struct { []const u8, u21 }{
        .{ "NUL", 0 },
        .{ "SOH", 1 },
        .{ "STX", 2 },
        .{ "ETX", 3 },
        .{ "EOT", 4 },
        .{ "ENQ", 5 },
        .{ "ACK", 6 },
        .{ "BEL", 7 },
        .{ "alert", 7 },
        .{ "BS", 8 },
        .{ "backspace", 8 },
        .{ "HT", 9 },
        .{ "tab", 9 },
        .{ "LF", 10 },
        .{ "newline", 10 },
        .{ "VT", 11 },
        .{ "vertical-tab", 11 },
        .{ "FF", 12 },
        .{ "form-feed", 12 },
        .{ "CR", 13 },
        .{ "carriage-return", 13 },
        .{ "SO", 14 },
        .{ "SI", 15 },
        .{ "DLE", 16 },
        .{ "DC1", 17 },
        .{ "DC2", 18 },
        .{ "DC3", 19 },
        .{ "DC4", 20 },
        .{ "NAK", 21 },
        .{ "SYN", 22 },
        .{ "ETB", 23 },
        .{ "CAN", 24 },
        .{ "EM", 25 },
        .{ "SUB", 26 },
        .{ "ESC", 27 },
        .{ "IS4", 28 },
        .{ "FS", 28 },
        .{ "IS3", 29 },
        .{ "GS", 29 },
        .{ "IS2", 30 },
        .{ "RS", 30 },
        .{ "IS1", 31 },
        .{ "US", 31 },
        .{ "space", 32 },
        .{ "exclamation-mark", 33 },
        .{ "quotation-mark", 34 },
        .{ "number-sign", 35 },
        .{ "dollar-sign", 36 },
        .{ "percent-sign", 37 },
        .{ "ampersand", 38 },
        .{ "apostrophe", 39 },
        .{ "left-parenthesis", 40 },
        .{ "right-parenthesis", 41 },
        .{ "asterisk", 42 },
        .{ "plus-sign", 43 },
        .{ "comma", 44 },
        .{ "hyphen", 45 },
        .{ "hyphen-minus", 45 },
        .{ "period", 46 },
        .{ "full-stop", 46 },
        .{ "slash", 47 },
        .{ "solidus", 47 },
        .{ "zero", 48 },
        .{ "one", 49 },
        .{ "two", 50 },
        .{ "three", 51 },
        .{ "four", 52 },
        .{ "five", 53 },
        .{ "six", 54 },
        .{ "seven", 55 },
        .{ "eight", 56 },
        .{ "nine", 57 },
        .{ "colon", 58 },
        .{ "semicolon", 59 },
        .{ "less-than-sign", 60 },
        .{ "equals-sign", 61 },
        .{ "greater-than-sign", 62 },
        .{ "question-mark", 63 },
        .{ "commercial-at", 64 },
        .{ "left-square-bracket", 91 },
        .{ "backslash", 92 },
        .{ "reverse-solidus", 92 },
        .{ "right-square-bracket", 93 },
        .{ "circumflex", 94 },
        .{ "circumflex-accent", 94 },
        .{ "underscore", 95 },
        .{ "low-line", 95 },
        .{ "grave-accent", 96 },
        .{ "left-brace", 123 },
        .{ "left-curly-bracket", 123 },
        .{ "vertical-line", 124 },
        .{ "right-brace", 125 },
        .{ "right-curly-bracket", 125 },
        .{ "tilde", 126 },
        .{ "DEL", 127 },
    };
    for (table) |t| if (std.mem.eql(u8, t[0], buf[0..name.len])) return t[1];
    return null;
}

// ---- The program ----

/// The size of a program from which a back reference has no copy of its
/// group.
const max_copy = 2000;
const any_char: Set = .{ .negate = true };
const no_char: Set = .{};

const Emitter = struct {
    p: *Parser,
    prog: std.ArrayList(Inst) = .empty,
    /// The node of each group, for a copy at a back reference.
    groups: []const ?*Node,
    /// True in a copy of a group.
    copy: bool = false,

    fn add(e: *Emitter, i: Inst) Error!u32 {
        if (e.prog.items.len >= max_prog) return e.p.fail(Fault.toobig);
        try e.prog.append(e.p.it.alloc(), i);
        return @intCast(e.prog.items.len - 1);
    }

    fn here(e: *const Emitter) u32 {
        return @intCast(e.prog.items.len);
    }

    fn emit(e: *Emitter, n: *Node) Error!void {
        switch (n.kind) {
            .empty => {},
            .char => |c| _ = try e.add(.{ .char = c }),
            .set => |s| _ = try e.add(.{ .set = s }),
            // The text of a group has to match again, not its place.
            .assert => |a| if (!e.copy) {
                _ = try e.add(.{ .assert = a });
            },
            .backref => |k| if (e.groups[k] == null) {
                _ = try e.add(.{ .set = &no_char });
            } else if (e.here() < max_copy) {
                const copy = e.copy;
                e.copy = true;
                try e.emit(e.groups[k].?);
                e.copy = copy;
            } else {
                // Any text: a copy of a copy can double in size.
                const sp = try e.add(.{ .split = .{ .first = 0, .second = 0 } });
                _ = try e.add(.{ .set = &any_char });
                _ = try e.add(.{ .jmp = sp });
                e.prog.items[sp].split = .{ .first = sp + 1, .second = e.here() };
            },
            .look => |l| if (!e.copy) {
                const at = try e.add(.{ .look = .{ .negate = l.negate, .start = 0 } });
                const over = try e.add(.{ .jmp = 0 });
                e.prog.items[at].look.start = e.here();
                n.kind.look.start = e.here();
                try e.emit(l.sub);
                _ = try e.add(.match);
                e.prog.items[over].jmp = e.here();
            },
            .group => |g| try e.emit(g.sub),
            .cat => |items| for (items) |x| try e.emit(x),
            .alt => |alts| {
                var jumps: std.ArrayList(u32) = .empty;
                for (alts, 0..) |x, i| {
                    if (i + 1 < alts.len) {
                        const sp = try e.add(.{ .split = .{ .first = 0, .second = 0 } });
                        try e.emit(x);
                        try jumps.append(e.p.it.alloc(), try e.add(.{ .jmp = 0 }));
                        e.prog.items[sp].split = .{ .first = sp + 1, .second = e.here() };
                    } else try e.emit(x);
                }
                for (jumps.items) |j| e.prog.items[j].jmp = e.here();
            },
            .repeat => |r| {
                for (0..r.min) |_| try e.emit(r.sub);
                if (r.max == inf) {
                    const sp = try e.add(.{ .split = .{ .first = 0, .second = 0 } });
                    try e.emit(r.sub);
                    _ = try e.add(.{ .jmp = sp });
                    e.prog.items[sp].split = .{ .first = sp + 1, .second = e.here() };
                } else {
                    var splits: std.ArrayList(u32) = .empty;
                    for (r.min..r.max) |_| {
                        try splits.append(e.p.it.alloc(), try e.add(.{ .split = .{ .first = 0, .second = 0 } }));
                        try e.emit(r.sub);
                    }
                    for (splits.items) |sp| e.prog.items[sp].split = .{ .first = sp + 1, .second = e.here() };
                }
            },
        }
    }
};

/// True when two neighbors of a concatenation can never both match:
/// a text start after a character, a text end before one, or a word
/// boundary next to a character that rules it out.
fn impossible(n: *const Node, opts: Options) bool {
    const items = switch (n.kind) {
        .cat => |x| x,
        .group => |g| return impossible(g.sub, opts),
        else => return false,
    };
    var k: usize = 0;
    while (k + 1 < items.len) : (k += 1) {
        const x = items[k];
        const y = items[k + 1];
        const x_char = x.kind == .char or x.kind == .set;
        const y_char = y.kind == .char or y.kind == .set;
        if (x_char and y.kind == .assert) {
            if (y.kind.assert == .bol or y.kind.assert == .text_start) return true;
            if (y.kind.assert == .word_start and x.kind == .char and ucd.isWordChar(x.kind.char)) return true;
        }
        if (y_char and x.kind == .assert) {
            if (x.kind.assert == .eol or x.kind.assert == .text_end) return true;
            if (x.kind.assert == .word_end and y.kind == .char and ucd.isWordChar(y.kind.char)) return true;
        }
    }
    return false;
}

fn anyRef(items: []const *Node) bool {
    for (items) |x| if (x.ref) return true;
    return false;
}

fn canBeEmpty(n: *const Node) bool {
    return switch (n.kind) {
        .empty, .assert, .look => true,
        .backref => n.min_len == 0,
        .char, .set => false,
        .group => |g| canBeEmpty(g.sub),
        .cat => |items| for (items) |x| {
            if (!canBeEmpty(x)) break false;
        } else true,
        .alt => |items| for (items) |x| {
            if (canBeEmpty(x)) break true;
        } else false,
        .repeat => |r| r.min == 0 or canBeEmpty(r.sub),
    };
}

/// One entry of the cache of compiled patterns.
pub const CacheEntry = struct {
    pat: []const u8 = "",
    opts: Options = .{},
    re: ?*Regex = null,
};

pub const cache_size = 64;

/// The compiled form of a pattern. A cache with one place for each hash
/// keeps the last patterns, so a loop does not compile its pattern again.
pub fn compile(it: *Interp, pat: []const u8, opts: Options) Error!*Regex {
    const slot = &(try it.fixedCaches()).regex[@intCast(std.hash.Wyhash.hash(0, pat) % cache_size)];
    if (slot.re) |re| {
        if (std.meta.eql(slot.opts, opts) and std.mem.eql(u8, slot.pat, pat)) return re;
    }
    const re = try compileNew(it, pat, opts);
    slot.* = .{ .pat = try it.alloc().dupe(u8, pat), .opts = opts, .re = re };
    return re;
}

fn decodeAll(it: *Interp, s: []const u8) Error![]u21 {
    var out: std.ArrayList(u21) = .empty;
    var i: usize = 0;
    while (i < s.len) {
        const d = ucd.next(s, i);
        try out.append(it.alloc(), d.cp);
        i += d.len;
    }
    return out.items;
}

/// Reads the director and the embedded options at the start.
fn readDirector(p: *Parser) Error!void {
    const src = p.src;
    // prefixes of regc_lex.c: a director in each syntax but a literal.
    if (p.opts.syntax != .literal and src.len >= 4 and src[0] == '*' and src[1] == '*' and src[2] == '*') {
        switch (src[3]) {
            '?' => return p.fail(Fault.badpat),
            '=' => {
                p.opts.syntax = .literal;
                p.opts.expanded = false;
                p.opts.linestop = false;
                p.opts.lineanchor = false;
                p.pos = 4;
                p.info |= Info.nonposix;
                return;
            },
            ':' => {
                p.opts.syntax = .are;
                p.pos = 4;
            },
            else => return p.fail(Fault.badrpt),
        }
    }
    if (p.pos > 0) p.info |= Info.nonposix;
    if (p.opts.syntax != .are) return;
    if (p.pos + 2 < src.len and src[p.pos] == '(' and src[p.pos + 1] == '?' and src[p.pos + 2] < 128 and std.ascii.isAlphabetic(@intCast(src[p.pos + 2]))) {
        var k = p.pos + 2;
        while (k < src.len and src[k] != ')') : (k += 1) {
            switch (src[k]) {
                'b' => p.opts.syntax = .bre,
                'e' => p.opts.syntax = .ere,
                'q' => p.opts.syntax = .literal,
                'c' => p.opts.nocase = false,
                'i' => p.opts.nocase = true,
                'x' => p.opts.expanded = true,
                't' => p.opts.expanded = false,
                'n', 'm' => {
                    p.opts.linestop = true;
                    p.opts.lineanchor = true;
                },
                'p' => {
                    p.opts.linestop = true;
                    p.opts.lineanchor = false;
                },
                'w' => {
                    p.opts.linestop = false;
                    p.opts.lineanchor = true;
                },
                's' => {
                    p.opts.linestop = false;
                    p.opts.lineanchor = false;
                },
                else => return p.fail(Fault.badopt),
            }
        }
        if (k >= src.len) return p.fail(Fault.badopt);
        p.info |= Info.nonposix;
        p.pos = k + 1;
    }
}

fn compileNew(it: *Interp, pat: []const u8, opts: Options) Error!*Regex {
    const src = try decodeAll(it, pat);
    var p: Parser = .{ .it = it, .src = src, .opts = opts };
    try readDirector(&p);
    var root: *Node = undefined;
    if (p.opts.syntax == .literal) {
        var items: std.ArrayList(*Node) = .empty;
        while (p.more()) : (p.pos += 1) try items.append(it.alloc(), try p.charNode(p.peek()));
        root = try p.node(.{ .kind = .{ .cat = items.items } });
        if (items.items.len == 0) root.kind = .empty;
    } else {
        root = try p.parseAlt(false);
        if (p.more()) return p.fail(Fault.paren);
    }
    // A group of an atom with the count {0} is not in the tree.
    const groups = try it.alloc().alloc(?*Node, if (p.has_backref) p.ncap else 0);
    @memset(groups, null);
    measure(root, groups);
    var e: Emitter = .{ .p = &p, .groups = groups };
    try e.emit(root);
    _ = try e.add(.match);
    var info = p.info;
    if (impossible(root, p.opts)) info |= Info.impossible;
    if (root.pref == .lazy) info |= Info.shortest;
    if (canBeEmpty(root)) info |= Info.emptymatch;
    const re = try it.alloc().create(Regex);
    re.* = .{ .prog = e.prog.items, .root = root, .ncap = p.ncap, .nodes = p.nodes, .opts = p.opts, .shortest = root.pref == .lazy, .has_backref = p.has_backref, .info = info, .start = try startOf(it.alloc(), e.prog.items), .anchored = try anchoredOf(it.alloc(), e.prog.items), .dfa = dfaOk(e.prog.items), .dfa_end = hasEndAssert(e.prog.items), .empty = canBeEmpty(root), .need = try needOf(it.alloc(), root, p.opts) };
    return re;
}

// ---- The matcher ----

const Thread = struct { pc: u32, start: u32 };

/// A lazy DFA over the thread lists of the simulation, before the first
/// match. A state is the list of the thread instructions at a position,
/// after the threads of the new start, with the rank of the start of
/// each thread: 0 for the first start of the list, 1 for the next one,
/// and so on. The ticks of one step depend only on the instructions and
/// the character. So each transition keeps its ticks, and the step
/// count stays the same as that of the simulation. A transition also
/// keeps the source of the start of each rank: a rank of the old state,
/// or `fresh` for the start at the next position. A step that reaches
/// a match has the mark `matches`, and the simulation goes on from it.
const Dfa = struct {
    states: std.ArrayList(State) = .empty,
    /// The state of each list, by the bytes of its instructions and ranks.
    index: std.StringHashMapUnmanaged(u32) = .empty,
    /// For each state, 256 transitions by character, `none`, or `matches`.
    /// A program with an assert of the end has 256 more for the step on
    /// the last character of the text.
    next: std.ArrayList(u32) = .empty,
    /// The count of transitions of each state: 256 or 512.
    stride: u32 = 256,
    trans: std.ArrayList(Trans) = .empty,
    /// The start position of each rank, for the current and the next state.
    starts: [2][]u32,
    /// The key of one list, before a lookup.
    buf: []u32,

    const State = struct { pcs: []const u32, ranks: []const u32, nranks: u32 };
    const Trans = struct { to: u32, ticks: u32, from: []const u32 };
    const none = std.math.maxInt(u32);
    /// The transition reaches a match.
    const matches = std.math.maxInt(u32) - 1;
    const fresh = std.math.maxInt(u32);
    /// The most states of one matcher. A search that needs more goes on
    /// with the simulation.
    const max_states = 64;
};

/// The state of one search. `caps` has two byte offsets for each group,
/// or null. `spans` has the same positions in characters.
pub const Matcher = struct {
    it: *Interp,
    re: *Regex,
    s: []const u8,
    /// The characters of a text that is not ASCII. Null for ASCII.
    text: ?[]const u21,
    /// The byte offset of each character of `text`, and the length of
    /// the text at the end.
    offs: []const u32 = &.{},
    n: usize,
    caps: []?usize,
    spans: []?usize,
    cur: []Thread,
    nxt: []Thread,
    mark: []u32,
    gen: u32 = 0,
    work: std.ArrayList(u32) = .empty,
    /// The scratch of `reach`: two thread lists, the marks of a step,
    /// and the positions of the two parts of a split.
    p_cur: std.ArrayList(u32) = .empty,
    p_nxt: std.ArrayList(u32) = .empty,
    p_mark: std.ArrayList(u32) = .empty,
    p_gen: u32 = 0,
    p_ends: std.ArrayList(bool) = .empty,
    p_starts: std.ArrayList(bool) = .empty,
    /// The ends of a match of `otherEnd`.
    r_ends: std.ArrayList(bool) = .empty,
    /// The count of the quiet nodes that `dissect` is in. Above 0, it
    /// sets no group.
    quiet: u32 = 0,
    steps: u32 = 0,
    run_node: u32 = inf,
    run_lo: usize = 0,
    run_end: usize = 0,
    frames: std.ArrayList(RepFrame) = .empty,
    /// The position where the current search started.
    from: usize = 0,
    /// The start of the search is not the start of a line.
    notbol: bool = false,
    /// For `canMatch`: more text may follow, so the end of the text is
    /// no end, and the asserts of the end fail there.
    more: bool = false,
    /// The index of `-start` is after the end of the text: the search
    /// starts at the end, and that place is not the start of a line.
    past_end: bool = false,
    /// The groups that the caller reads, the whole match counted. With
    /// 1, a search finds only the span of the match: no capture pass
    /// (#2489).
    want: usize = std.math.maxInt(usize),
    /// The count of characters from the end of the text to that index.
    /// Tcl adds it to each index that `regexp -indices` gives.
    shift: usize = 0,
    /// With `bits_w` set, the failed spans of `dissect` are in the bit
    /// table `it.re_bits`: the bit of node `id`, `lo`, and `hi` is
    /// `(id * bits_w + lo - bits_lo) * bits_w + hi - bits_lo`.
    bits_lo: usize = 0,
    bits_w: usize = 0,
    const RepFrame = struct { pos: usize, next: usize };

    pub fn init(it: *Interp, re: *Regex, s: []const u8) Error!Matcher {
        const a = it.alloc();
        const ascii = isAscii(s);
        var text: ?[]const u21 = null;
        var offs: []u32 = &.{};
        var n = s.len;
        if (!ascii) {
            // One pass counts the characters, so each array has its exact
            // size: 8 bytes for each character, with no copies of a
            // growing list (ztcl#2404).
            if (s.len > std.math.maxInt(u32)) return it.fail("the text of a regular expression is too long", .{});
            var count: usize = 0;
            var i: usize = 0;
            while (i < s.len) : (count += 1) i += ucd.next(s, i).len;
            const t = try a.alloc(u21, count);
            offs = try a.alloc(u32, count + 1);
            i = 0;
            for (t, 0..) |*c, k| {
                const d = ucd.next(s, i);
                c.* = d.cp;
                offs[k] = @intCast(i);
                i += d.len;
            }
            offs[count] = @intCast(s.len);
            text = t;
            n = count;
        }
        const size = re.prog.len + 1;
        const mark = try a.alloc(u32, size);
        @memset(mark, 0);
        return .{
            .it = it,
            .re = re,
            .s = s,
            .text = text,
            .offs = offs,
            .n = n,
            .caps = try a.alloc(?usize, 2 * re.ncap),
            .spans = try a.alloc(?usize, 2 * re.ncap),
            .cur = try a.alloc(Thread, size),
            .nxt = try a.alloc(Thread, size),
            .mark = mark,
        };
    }

    inline fn ch(m: *const Matcher, i: usize) u21 {
        return if (m.text) |t| t[i] else m.s[i];
    }

    fn byteAt(m: *const Matcher, i: usize) usize {
        return if (m.text != null) m.offs[i] else i;
    }

    fn charAt(m: *const Matcher, byte: usize) usize {
        if (m.text == null) return byte;
        var lo: usize = 0;
        var hi: usize = m.n;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            if (m.offs[mid] < byte) lo = mid + 1 else hi = mid;
        }
        return lo;
    }

    fn tick(m: *Matcher) Error!void {
        m.steps += 1;
        if (m.steps >= 32) {
            m.steps = 0;
            if (m.it.compute_limit == 0) try m.it.limitOut();
            m.it.compute_limit -= 1;
        }
    }

    /// `n` calls of `tick`.
    fn ticks(m: *Matcher, n: u64) Error!void {
        const total = m.steps + n;
        const cost = total / 32;
        m.steps = @intCast(total % 32);
        try m.it.spendUnits(cost);
    }

    /// The first position at or after `i` whose character a first thread
    /// accepts, or `m.n`.
    fn nextStart(m: *const Matcher, st: *const Start, i: usize) usize {
        var k = i;
        if (m.text) |t| {
            while (k < m.n) : (k += 1) {
                const c = t[k];
                if (if (c < 256) st.bytes[c] else st.high) break;
            }
        } else {
            while (k < m.n and !st.bytes[m.s[k]]) k += 1;
        }
        return k;
    }

    fn wordAt(m: *const Matcher, i: usize) bool {
        return i < m.n and ucd.isWordChar(m.ch(i));
    }

    fn assertOk(m: *const Matcher, a: Assert, i: usize) bool {
        // The text of a search starts at `from`, as in Tcl: the matcher
        // does not see the characters before it.
        const before = i > m.from and ucd.isWordChar(m.ch(i - 1));
        const after = m.wordAt(i);
        const opts = m.re.opts;
        const bol = i == m.from and !m.notbol;
        return switch (a) {
            .bol => bol,
            .eol => i == m.n and !opts.noteol and !m.more,
            .line_bol => bol or (i > m.from and m.ch(i - 1) == '\n'),
            .line_eol => (i == m.n and !opts.noteol and !m.more) or (i < m.n and m.ch(i) == '\n'),
            .text_start => i == m.from,
            .text_end => i == m.n and !m.more,
            .word_start => !before and after,
            .word_end => before and !after,
            .word_b => before != after,
            .not_word_b => before == after,
        };
    }

    /// Runs the program of a lookahead from `pos`.
    fn lookRun(m: *Matcher, start: u32, pos: usize) Error!bool {
        const a = m.it.alloc();
        var seen: std.AutoHashMapUnmanaged(u64, void) = .empty;
        var todo: std.ArrayList(u64) = .empty;
        const key = struct {
            fn f(pc: u32, at: usize) u64 {
                return @as(u64, pc) << 40 | at;
            }
        }.f;
        try todo.append(a, key(start, pos));
        while (todo.pop()) |k| {
            if ((try seen.getOrPut(a, k)).found_existing) continue;
            try m.tick();
            const pc: u32 = @intCast(k >> 40);
            const at: usize = @intCast(k & ((1 << 40) - 1));
            switch (m.re.prog[pc]) {
                .match => return true,
                .jmp => |t| try todo.append(a, key(t, at)),
                .split => |sp| {
                    try todo.append(a, key(sp.second, at));
                    try todo.append(a, key(sp.first, at));
                },
                .char => |c| if (at < m.n and m.ch(at) == c) try todo.append(a, key(pc + 1, at + 1)),
                .set => |s| if (at < m.n and s.has(m.ch(at))) try todo.append(a, key(pc + 1, at + 1)),
                .assert => |as| if (m.assertOk(as, at)) try todo.append(a, key(pc + 1, at)),
                .look => |l| if ((try m.lookRun(l.start, at)) != l.negate) try todo.append(a, key(pc + 1, at)),
            }
        }
        return false;
    }

    /// Adds a state and the states that it reaches with no input. Gives
    /// true when the state `match` is reached.
    fn addThread(m: *Matcher, list: []Thread, count: *usize, pc0: u32, start: u32, pos: usize) Error!bool {
        return m.addThreadAs(false, list, count, pc0, start, pos, undefined);
    }

    /// `addThread`. With `dry`, the ticks go to `visits` and not to the
    /// compute limit. A program of the DFA has no lookahead, and its
    /// asserts depend only on the position (see `dfaOk`).
    inline fn addThreadAs(m: *Matcher, comptime dry: bool, list: []Thread, count: *usize, pc0: u32, start: u32, pos: usize, visits: *u32) Error!bool {
        var matched = false;
        m.work.clearRetainingCapacity();
        const a = m.it.alloc();
        try m.work.append(a, pc0);
        while (m.work.pop()) |pc| {
            if (m.mark[pc] == m.gen) continue;
            m.mark[pc] = m.gen;
            if (dry) visits.* += 1 else try m.tick();
            switch (m.re.prog[pc]) {
                .jmp => |t| try m.work.append(a, t),
                .split => |sp| {
                    try m.work.append(a, sp.second);
                    try m.work.append(a, sp.first);
                },
                .assert => |as| if (m.assertOk(as, pos)) try m.work.append(a, pc + 1),
                .look => |l| if (dry) unreachable else if ((try m.lookRun(l.start, pos)) != l.negate) try m.work.append(a, pc + 1),
                .match => matched = true,
                else => {
                    list[count.*] = .{ .pc = pc, .start = start };
                    count.* += 1;
                },
            }
        }
        return matched;
    }

    fn nextGen(m: *Matcher) void {
        m.gen +%= 1;
        if (m.gen == 0) {
            @memset(m.mark, 0);
            m.gen = 1;
        }
    }

    /// The state of a thread list, made when it is new, or null when the
    /// DFA has `Dfa.max_states`. Writes the start of each rank to `starts`.
    fn intern(m: *Matcher, d: *Dfa, list: []const Thread, starts: []u32) Error!?u32 {
        const key = d.buf[0 .. 2 * list.len];
        var nr: u32 = 0;
        for (list, 0..) |t, k| {
            const r = std.mem.indexOfScalar(u32, starts[0..nr], t.start) orelse blk: {
                starts[nr] = t.start;
                nr += 1;
                break :blk nr - 1;
            };
            key[k] = t.pc;
            key[list.len + k] = @intCast(r);
        }
        if (d.index.get(std.mem.sliceAsBytes(key))) |id| return id;
        if (d.states.items.len >= Dfa.max_states) return null;
        const a = m.it.alloc();
        const own = try a.dupe(u32, key);
        const id: u32 = @intCast(d.states.items.len);
        // The DFA stays with the pattern, so an error of the memory must
        // leave it whole: each allocation comes before the first change.
        try d.states.ensureUnusedCapacity(a, 1);
        try d.next.ensureUnusedCapacity(a, d.stride);
        try d.index.ensureUnusedCapacity(a, 1);
        d.states.appendAssumeCapacity(.{ .pcs = own[0..list.len], .ranks = own[list.len..], .nranks = nr });
        d.index.putAssumeCapacityNoClobber(std.mem.sliceAsBytes(own), id);
        d.next.appendNTimesAssumeCapacity(Dfa.none, d.stride);
        return id;
    }

    const Hand = struct { i: usize, n: usize };

    /// Runs the DFA from `from` to the first step that reaches a match.
    /// Gives null when the text ends with no match. Else `m.cur` has the
    /// threads of the returned position, with the threads of the new
    /// start, and the simulation goes on from there. The caller makes
    /// sure that the threads of a new start do not reach `match`: the
    /// program has a `Start`, or the pattern cannot match the empty
    /// string.
    fn runDfa(m: *Matcher, from: usize) Error!?Hand {
        const a = m.it.alloc();
        const d = m.re.states orelse blk: {
            const size = m.re.prog.len + 1;
            const nd = try a.create(Dfa);
            nd.* = .{ .starts = .{ try a.alloc(u32, size), try a.alloc(u32, size) }, .buf = try a.alloc(u32, 2 * size), .stride = if (m.re.dfa_end) 512 else 256 };
            m.re.states = nd;
            break :blk nd;
        };
        // With a `Start`, state 0 is the list of a new start alone, and
        // a search skips to the next start candidate from it. With no
        // `Start`, the first list depends on the asserts at `from`, so it
        // gets its state by its threads.
        const start = m.re.start;
        var i = from;
        m.nextGen();
        // The first threads, as in `simulate`.
        if (start) |st| {
            const k0 = m.nextStart(st, i);
            if (k0 > i) {
                try m.ticks(@as(u64, k0 - i) * st.cost);
                i = k0;
                m.nextGen();
            }
        }
        var n: usize = 0;
        _ = try m.addThread(m.cur, &n, 0, @intCast(i), i);
        var starts = d.starts[0];
        var nstarts = d.starts[1];
        var s: u32 = 0;
        if (start == null) {
            s = (try m.intern(d, m.cur[0..n], starts)) orelse return .{ .i = i, .n = n };
        } else if (d.states.items.len == 0) {
            _ = (try m.intern(d, m.cur[0..n], starts)) orelse return .{ .i = i, .n = n };
        } else starts[0] = @intCast(i);
        while (true) {
            if (s == 0) if (start) |st| {
                // The threads of one start alone: each position up to the
                // next start candidate adds `st.cost` ticks, as in `simulate`.
                const k = m.nextStart(st, i);
                if (k > i) {
                    try m.ticks(@as(u64, k - i) * st.cost);
                    i = k;
                    starts[0] = @intCast(k);
                }
            };
            if (i >= m.n) return null;
            const c = m.ch(i);
            // The step on the last character has its own transitions when
            // an assert of the end can be true after it.
            const at: usize = if (m.re.dfa_end and i + 1 == m.n) 256 else 0;
            if (c < 256) {
                const t = d.next.items[s * d.stride + at + c];
                if (t == Dfa.matches) {
                    const state = d.states.items[s];
                    for (state.pcs, state.ranks, m.cur[0..state.pcs.len]) |pc, r, *th| th.* = .{ .pc = pc, .start = starts[r] };
                    return .{ .i = i, .n = state.pcs.len };
                }
                if (t != Dfa.none) {
                    const tr = d.trans.items[t];
                    try m.ticks(tr.ticks);
                    for (tr.from, nstarts[0..tr.from.len]) |r, *v| v.* = if (r == Dfa.fresh) @intCast(i + 1) else starts[r];
                    std.mem.swap([]u32, &starts, &nstarts);
                    s = tr.to;
                    i += 1;
                    continue;
                }
            }
            // A new transition: a dry step from the threads of the state.
            const state = d.states.items[s];
            for (state.pcs, state.ranks, m.cur[0..state.pcs.len]) |pc, r, *t| t.* = .{ .pc = pc, .start = starts[r] };
            const ncur = state.pcs.len;
            m.nextGen();
            var visits: u32 = 0;
            var nn: usize = 0;
            for (m.cur[0..ncur]) |t| {
                visits += 1;
                const ok = switch (m.re.prog[t.pc]) {
                    .char => |x| x == c,
                    .set => |set| set.has(c),
                    else => false,
                };
                if (!ok) continue;
                if (try m.addThreadAs(true, m.nxt, &nn, t.pc + 1, t.start, i + 1, &visits)) {
                    if (c < 256) d.next.items[s * d.stride + at + c] = Dfa.matches;
                    return .{ .i = i, .n = ncur };
                }
            }
            if (try m.addThreadAs(true, m.nxt, &nn, 0, @intCast(i + 1), i + 1, &visits)) {
                // Only a pattern that can match the empty string gets
                // here, and `simulate` gives it no DFA. The simulation
                // makes the same step again.
                return .{ .i = i, .n = ncur };
            }
            try m.ticks(visits);
            const ns = (try m.intern(d, m.nxt[0..nn], nstarts)) orelse {
                std.mem.swap([]Thread, &m.cur, &m.nxt);
                return .{ .i = i + 1, .n = nn };
            };
            if (c < 256) {
                const from_ranks = try a.alloc(u32, d.states.items[ns].nranks);
                for (from_ranks, nstarts[0..from_ranks.len]) |*f, v| {
                    f.* = if (v == i + 1) Dfa.fresh else @intCast(std.mem.indexOfScalar(u32, starts[0..state.nranks], v).?);
                }
                try d.trans.ensureUnusedCapacity(a, 1);
                d.trans.appendAssumeCapacity(.{ .to = ns, .ticks = visits, .from = from_ranks });
                d.next.items[s * d.stride + at + c] = @intCast(d.trans.items.len - 1);
            }
            std.mem.swap([]u32, &starts, &nstarts);
            s = ns;
            i += 1;
        }
    }

    /// The leftmost match from `from`, with the longest or shortest end.
    fn simulate(m: *Matcher, from: usize) Error!?[2]usize {
        const shortest = m.re.shortest;
        var best: ?[2]usize = null;
        var ncur: usize = 0;
        var i = from;
        // True when `cur` has the threads of the new start at `i`.
        var added = false;
        // An anchored pattern has one start: at `from`. With no live
        // thread after it, no match can come.
        const one = m.re.anchored;
        if (m.re.dfa and !one and (m.re.start != null or !m.re.empty)) {
            const h = (try m.runDfa(from)) orelse return null;
            i = h.i;
            ncur = h.n;
            added = true;
        }
        var cur = m.cur;
        var nxt = m.nxt;
        // True when the DFA of one start had no room in this search.
        var no_one = false;
        while (true) : (i += 1) {
            // The threads that step into position `i` are in `cur`. Add
            // a new start until a match exists.
            if (best == null and !added and (!one or i == from)) {
                if (i == from) m.nextGen();
                if (ncur == 0) if (m.re.start) |st| {
                    // No thread is live, so each position up to the next
                    // start candidate adds `st.cost` ticks and no thread.
                    const k = m.nextStart(st, i);
                    if (k > i) {
                        try m.ticks(@as(u64, k - i) * st.cost);
                        i = k;
                        m.nextGen();
                    }
                };
                if (try m.addThread(cur, &ncur, 0, @intCast(i), i)) {
                    best = .{ i, i };
                }
            }
            added = false;
            if (ncur == 0 and (best != null or i >= m.n or one)) break;
            if (i >= m.n) break;
            // With no new start to come, the threads that the step keeps
            // can have one start. Then the DFA steps them.
            if (part_dfa and !no_one and (best != null or one) and ncur > 0) {
                if (oneStartOf(cur[0..ncur], best, shortest)) |st| {
                    if (try m.wholePart()) |part| {
                        if (try m.oneStart(part, cur, &ncur, &i, st, &best)) return best;
                        no_one = true;
                        // The threads of the position `i` are in `cur`.
                        if (ncur == 0 and (best != null or one)) break;
                        if (i >= m.n) break;
                    } else no_one = true;
                }
            }
            const c = m.ch(i);
            m.nextGen();
            var nn: usize = 0;
            for (cur[0..ncur]) |t| {
                if (best) |b| {
                    if (t.start > b[0] or (shortest and t.start == b[0])) continue;
                }
                try m.tick();
                const ok = switch (m.re.prog[t.pc]) {
                    .char => |x| x == c,
                    .set => |s| s.has(c),
                    else => false,
                };
                if (!ok) continue;
                if (try m.addThread(nxt, &nn, t.pc + 1, t.start, i + 1)) {
                    if (best == null or t.start < best.?[0] or (t.start == best.?[0] and !shortest)) {
                        best = .{ t.start, i + 1 };
                    }
                }
            }
            const tmp = cur;
            cur = nxt;
            nxt = tmp;
            ncur = nn;
        }
        return best;
    }

    /// The first position from which a match could still come if more
    /// text followed: the earliest start of a thread that waits for a
    /// character at the end of the text, with the asserts of the end
    /// false there. Null when no more text can give a match. The
    /// REG_CANMATCH of the C engine of Tcl reports it (reg.test reg-32).
    pub fn canMatch(m: *Matcher) Error!?usize {
        m.more = true;
        defer m.more = false;
        var cur = m.cur;
        var nxt = m.nxt;
        var ncur: usize = 0;
        var i: usize = m.from;
        m.nextGen();
        while (true) : (i += 1) {
            _ = try m.addThread(cur, &ncur, 0, @intCast(i), i);
            if (i >= m.n) break;
            const c = m.ch(i);
            m.nextGen();
            var nn: usize = 0;
            for (cur[0..ncur]) |t| {
                try m.tick();
                const ok = switch (m.re.prog[t.pc]) {
                    .char => |x| x == c,
                    .set => |st| st.has(c),
                    else => false,
                };
                if (ok) _ = try m.addThread(nxt, &nn, t.pc + 1, t.start, i + 1);
            }
            const tmp = cur;
            cur = nxt;
            nxt = tmp;
            ncur = nn;
        }
        var best: ?usize = null;
        for (cur[0..ncur]) |t| switch (m.re.prog[t.pc]) {
            .char, .set => best = if (best) |b| @min(b, t.start) else t.start,
            else => {},
        };
        return best;
    }

    /// The start of the extent that REG_EXPECT of the C engine of Tcl
    /// reports (reg.test reg-29): the last position at which no thread
    /// that started before it is alive, so the scan had only its start
    /// state there. A thread is alive while it waits for a character, or
    /// sits at the match of a longest match. A match of a shortest match
    /// ends the search there, and the scan starts again after it.
    pub fn expectStart(m: *Matcher) Error!usize {
        const shortest = m.re.shortest;
        var cur = m.cur;
        var nxt = m.nxt;
        var ncur: usize = 0;
        var cold: usize = m.from;
        var i: usize = m.from;
        m.nextGen();
        while (true) : (i += 1) {
            _ = try m.addThread(cur, &ncur, 0, @intCast(i), i);
            if (i >= m.n) break;
            const c = m.ch(i);
            m.nextGen();
            var nn: usize = 0;
            var matched = false;
            for (cur[0..ncur]) |t| {
                try m.tick();
                const ok = switch (m.re.prog[t.pc]) {
                    .char => |x| x == c,
                    .set => |st| st.has(c),
                    else => false,
                };
                if (ok and try m.addThread(nxt, &nn, t.pc + 1, t.start, i + 1)) matched = true;
            }
            var alive = false;
            for (nxt[0..nn]) |t| switch (m.re.prog[t.pc]) {
                .char, .set => alive = true,
                else => {},
            };
            if (shortest and matched) {
                nn = 0;
                alive = false;
            } else if (matched) alive = true;
            if (!alive) cold = i + 1;
            const tmp = cur;
            cur = nxt;
            nxt = tmp;
            ncur = nn;
        }
        return cold;
    }

    fn clearCaps(m: *Matcher, n: *const Node) void {
        var k = n.cap_lo;
        while (k < n.cap_hi) : (k += 1) {
            m.spans[2 * @as(usize, k)] = null;
            m.spans[2 * @as(usize, k) + 1] = null;
        }
    }

    fn single(n: *const Node) bool {
        return n.kind == .char or n.kind == .set;
    }

    fn oneMatches(m: *const Matcher, n: *const Node, i: usize) bool {
        return switch (n.kind) {
            .char => |c| m.ch(i) == c,
            .set => |s| s.has(m.ch(i)),
            else => false,
        };
    }

    /// The end of the run of characters from `lo` that the node matches.
    fn runEnd(m: *Matcher, n: *const Node, lo: usize) Error!usize {
        if (m.run_node == n.id and m.run_lo == lo) return m.run_end;
        var e = lo;
        while (e < m.n and m.oneMatches(n, e)) : (e += 1) try m.tick();
        m.run_node = n.id;
        m.run_lo = lo;
        m.run_end = e;
        return e;
    }

    /// True when the node matches exactly the span, and sets its groups.
    /// The groups of the node are unset before the call, and a node that
    /// does not match leaves them unset.
    fn dissect(m: *Matcher, n: *const Node, lo: usize, hi: usize) Error!bool {
        try m.tick();
        switch (n.kind) {
            .empty => return lo == hi,
            .char, .set => return hi == lo + 1 and m.oneMatches(n, lo),
            .assert => |a| return lo == hi and m.assertOk(a, lo),
            .look => |l| {
                if (lo != hi) return false;
                return (try m.lookRun(l.start, lo)) != l.negate;
            },
            .backref => |k| return m.sameText(k, lo, hi),
            else => {},
        }
        // The text of a back reference depends on the groups before it.
        const memo = !n.ref;
        const key = @as(u64, n.id) << 44 | @as(u64, lo) << 22 | hi;
        if (memo and hi < 1 << 22 and m.memoHas(n.id, lo, hi, key)) return false;
        const ok = switch (n.kind) {
            .group => |g| blk: {
                if (!try m.dissect(g.sub, lo, hi)) break :blk false;
                if (m.quiet == 0) if (g.cap) |k| {
                    m.spans[2 * @as(usize, k)] = lo;
                    m.spans[2 * @as(usize, k) + 1] = hi;
                };
                break :blk true;
            },
            .cat => |items| try m.catFrom(items, lo, hi),
            .alt => |items| blk: {
                for (items) |x| if (try m.dissect(x, lo, hi)) break :blk true;
                break :blk false;
            },
            .repeat => |r| if (r.split.len != 0) try m.catFrom(r.split, lo, hi) else try m.repeat(n, r.sub, r.min, r.max, r.greedy, lo, hi),
            else => unreachable,
        };
        if (!ok) {
            m.clearCaps(n);
            if (memo and hi < 1 << 22) try m.memoAdd(n.id, lo, hi, key);
        }
        return ok;
    }

    /// True when the span has the text of the group `k`.
    noinline fn sameText(m: *Matcher, k: u32, lo: usize, hi: usize) Error!bool {
        const a = m.spans[2 * @as(usize, k)] orelse return false;
        const b = m.spans[2 * @as(usize, k) + 1] orelse return false;
        if (hi - lo != b - a) return false;
        for (0..b - a) |x| {
            var p = m.ch(a + x);
            var q = m.ch(lo + x);
            if (m.re.opts.nocase) {
                p = ucd.toLower(p);
                q = ucd.toLower(q);
            }
            if (p != q) return false;
            try m.tick();
        }
        return true;
    }

    fn memoBit(m: *const Matcher, id: u32, lo: usize, hi: usize) usize {
        return (@as(usize, id) * m.bits_w + lo - m.bits_lo) * m.bits_w + hi - m.bits_lo;
    }

    fn memoHas(m: *const Matcher, id: u32, lo: usize, hi: usize, key: u64) bool {
        if (m.bits_w == 0) return m.it.re_memo.contains(key);
        const b = m.memoBit(id, lo, hi);
        return m.it.re_bits.items[b >> 6] >> @intCast(b & 63) & 1 != 0;
    }

    fn memoAdd(m: *Matcher, id: u32, lo: usize, hi: usize, key: u64) Error!void {
        if (m.bits_w == 0) {
            if (m.it.re_memo.count() < max_memo) try m.it.re_memo.put(m.it.alloc(), key, {});
            return;
        }
        const b = m.memoBit(id, lo, hi);
        const w = &m.it.re_bits.items[b >> 6];
        if (w.* == 0) try m.it.re_dirty.append(m.it.alloc(), @intCast(b >> 6));
        w.* |= @as(u64, 1) << @intCast(b & 63);
    }

    /// Uses the bit table for the failed spans of the match `b` when the
    /// table of each node and each pair of positions in `b` is small.
    /// Else the spans go in the hash map `it.re_memo`.
    fn memoBits(m: *Matcher, b: [2]usize) Error!void {
        m.bits_w = 0;
        for (m.it.re_dirty.items) |w| m.it.re_bits.items[w] = 0;
        m.it.re_dirty.clearRetainingCapacity();
        const w = b[1] - b[0] + 1;
        const need = @as(u64, m.re.nodes) * w * w;
        if (need > max_memo_bits) return;
        const words: usize = @intCast((need + 63) / 64);
        if (m.it.re_bits.items.len < words) {
            const old = m.it.re_bits.items.len;
            try m.it.re_bits.resize(m.it.alloc(), words);
            @memset(m.it.re_bits.items[old..], 0);
        }
        m.bits_lo = b[0];
        m.bits_w = w;
    }

    fn catFrom(m: *Matcher, items: []const *Node, lo: usize, hi: usize) Error!bool {
        if (items.len == 1) return m.dissect(items[0], lo, hi);
        const h = items[0];
        if (single(h)) {
            if (lo >= hi or !m.oneMatches(h, lo)) return false;
            return m.catFrom(items[1..], lo + 1, hi);
        }
        if (h.kind == .assert or h.kind == .look or h.kind == .empty) {
            if (!try m.dissect(h, lo, lo)) return false;
            return m.catFrom(items[1..], lo, hi);
        }
        // The lengths of the parts bound the end of the first part.
        var rest_min: usize = 0;
        var rest_max: usize = 0;
        for (items[1..]) |x| {
            rest_min +|= x.min_len;
            rest_max = if (x.max_len == inf or rest_max == inf) inf else rest_max +| x.max_len;
        }
        if (hi - lo < h.min_len +| rest_min) return false;
        var first = lo + h.min_len;
        if (rest_max != inf and hi >= rest_max and hi - rest_max > first) first = hi - rest_max;
        var last = hi - rest_min;
        if (h.max_len != inf) last = @min(last, lo + h.max_len);
        if (m.re.has_backref) {
            const r = m.refEnds(items, hi - lo) orelse return false;
            first = @max(first, lo + r[0]);
            last = @min(last, lo + r[1]);
        }
        if (first > last) return false;
        const lazy = h.pref == .lazy;
        // With many ends to try, the ends where the first part can stop
        // and the starts where the rest can start give the split at
        // once: the last (or the first) position in both. Each is one
        // pass over the span, so the time does not grow with each end
        // that fails (#2343).
        if (last - first >= split_min) {
            if (try m.splitEnd(items, lo, hi, first, last, lazy)) |found| {
                const e = found orelse return false;
                if (try m.splitAt(items, lo, e, hi, true)) return true;
            }
        }
        var e: usize = if (lazy) first else last;
        while (true) {
            if (try m.splitAt(items, lo, e, hi, false)) return true;
            if (lazy) {
                if (e == last) return false;
                e += 1;
            } else {
                if (e == first) return false;
                e -= 1;
            }
        }
    }

    /// True when `items[0]` matches from `lo` to `e` and the others
    /// match from `e` to `hi`. With `known`, both are sure to match, and
    /// only the groups are open.
    inline fn splitAt(m: *Matcher, items: []const *Node, lo: usize, e: usize, hi: usize, known: bool) Error!bool {
        const h = items[0];
        if (!h.quiet) {
            if (!try m.dissect(h, lo, e)) return false;
        } else if (!known) {
            m.quiet += 1;
            const ok = try m.dissect(h, lo, e);
            m.quiet -= 1;
            if (!ok) return false;
        }
        if (try m.catFrom(items[1..], e, hi)) return true;
        m.clearCaps(h);
        return false;
    }

    /// The least and the most characters of `items[0]` in a text of `all`
    /// characters. A back reference to a group that is set has the length
    /// of the group, and one to `items[0]` has the length to find.
    noinline fn refEnds(m: *const Matcher, items: []const *Node, all: usize) ?[2]usize {
        const h = items[0];
        var min: usize = 0;
        var max: usize = 0;
        // The count of the parts with the text of `items[0]`.
        var same: usize = 1;
        for (items[1..]) |x| {
            var len: [2]usize = .{ x.min_len, x.max_len };
            if (x.kind == .backref) {
                const k = x.kind.backref;
                if (h.kind == .group and h.kind.group.cap == k) {
                    same += 1;
                    continue;
                }
                if (m.spans[2 * @as(usize, k)]) |a| len = @splat(m.spans[2 * @as(usize, k) + 1].? - a);
            }
            min +|= len[0];
            max = if (len[1] == inf or max == inf) inf else max +| len[1];
        }
        if (all < min) return null;
        const least = if (max == inf) 0 else (all -| max + same - 1) / same;
        return .{ least, (all - min) / same };
    }

    /// The least count of ends of a part where `catFrom` finds the
    /// split with `splitEnd`.
    const split_min = 8;

    /// The split of a concatenation: the last end in `first..last` (the
    /// first, when `lazy`) where `items[0]` matches from `lo` and the
    /// other items match up to `hi`, or null when no end fits. The
    /// outer null is for a part with no program: then `catFrom` tries
    /// each end.
    fn splitEnd(m: *Matcher, items: []const *Node, lo: usize, hi: usize, first: usize, last: usize, lazy: bool) Error!??usize {
        const head = (try m.partOf(items[0..1], false)) orelse return null;
        const rest = (try m.partOf(items[1..], true)) orelse return null;
        const a = m.it.alloc();
        const w = hi - lo + 1;
        try m.p_ends.resize(a, w);
        try m.p_starts.resize(a, w);
        _ = try m.reach(head, lo, hi, false, m.p_ends.items);
        _ = try m.reach(rest, lo, hi, true, m.p_starts.items);
        var e: usize = if (lazy) first else last;
        while (true) {
            if (m.p_ends.items[e - lo] and m.p_starts.items[e - lo]) return @as(?usize, e);
            if (lazy) {
                if (e == last) break;
                e += 1;
            } else {
                if (e == first) break;
                e -= 1;
            }
        }
        return @as(?usize, null);
    }

    /// The program of a part, made on its first use.
    fn partOf(m: *Matcher, items: []const *Node, rev: bool) Error!?*Part {
        const a = m.it.alloc();
        const key: PartKey = .{ .items = @intFromPtr(items.ptr), .len = items.len, .rev = rev };
        if (m.re.parts.get(key)) |p| return p;
        // Each allocation comes before the entry, so an error of the
        // memory leaves no entry with a part that is not whole.
        const part: ?*Part = if (try partProg(a, items, rev)) |prog| blk: {
            const p = try a.create(Part);
            p.* = .{ .prog = prog, .asserts = assertBits(prog) };
            break :blk p;
        } else null;
        try m.re.parts.put(a, key, part);
        return part;
    }

    /// Sets `out[e - lo]` for each position `e` of `lo..hi` where the
    /// program matches the text from `lo` to `e`, or with a reversed
    /// program, from `e` to `hi`. A Thompson simulation: its time is the
    /// program size times the span. Gives the position where the pass
    /// ended: before the end of the span, no thread was left.
    fn reach(m: *Matcher, part: *Part, lo: usize, hi: usize, rev: bool, out: []bool) Error!usize {
        @memset(out, false);
        const prog = part.prog;
        try m.partScratch(prog.len);
        var cur = m.p_cur.items;
        var nxt = m.p_nxt.items;
        var pos = if (rev) hi else lo;
        var ncur: usize = 0;
        // The DFA gives the threads of a position to the simulation when
        // it has no state or no mask for them.
        if (part_dfa and !part.look) {
            if (try m.reachDfa(part, lo, hi, rev, out, &pos, &ncur)) return pos;
        } else {
            m.partGen();
            if (try m.closure(prog, 0, pos, cur, &ncur)) out[pos - lo] = true;
        }
        while (ncur > 0) {
            if (if (rev) pos == lo else pos == hi) break;
            const c = m.ch(if (rev) pos - 1 else pos);
            const np = if (rev) pos - 1 else pos + 1;
            m.partGen();
            var nn: usize = 0;
            var hit = false;
            for (cur[0..ncur]) |pc| {
                try m.tick();
                const ok = switch (prog[pc]) {
                    .char => |x| x == c,
                    .set => |x| x.has(c),
                    else => false,
                };
                if (ok and try m.closure(prog, pc + 1, np, nxt, &nn)) hit = true;
            }
            if (hit) out[np - lo] = true;
            const tmp = cur;
            cur = nxt;
            nxt = tmp;
            ncur = nn;
            pos = np;
        }
        return pos;
    }

    /// The mask of the asserts `bits` at `pos`: the bits of the asserts
    /// that are true there.
    fn assertMask(m: *const Matcher, bits: u16, pos: usize) u16 {
        var mask: u16 = 0;
        var rest = bits;
        while (rest != 0) : (rest &= rest - 1) {
            const k: u4 = @intCast(@ctz(rest));
            if (m.assertOk(@fromBackingInt(@intCast(k)), pos)) mask |= @as(u16, 1) << k;
        }
        return mask;
    }

    /// The place of the mask of `pos` in the masks of the DFA, or null
    /// when the DFA has `PartDfa.max_masks` other masks.
    fn maskSlot(m: *const Matcher, d: *PartDfa, bits: u16, pos: usize) ?usize {
        if (bits == 0) {
            d.zero = 0;
            return 0;
        }
        const mask = m.assertMask(bits, pos);
        for (d.masks[0..d.nmasks], 0..) |x, k| if (x == mask) return k;
        if (d.nmasks == PartDfa.max_masks) return null;
        d.masks[d.nmasks] = mask;
        if (mask == 0) d.zero = d.nmasks;
        d.nmasks += 1;
        return d.nmasks - 1;
    }

    /// The state of a list, made when it is new, or null when the DFA
    /// has `PartDfa.max_states`.
    fn internPart(m: *Matcher, d: *PartDfa, list: []const u32) Error!?u32 {
        if (d.index.get(std.mem.sliceAsBytes(list))) |id| return id;
        if (d.states.items.len >= PartDfa.max_states) return null;
        const a = m.it.alloc();
        const own = try a.dupe(u32, list);
        const id: u32 = @intCast(d.states.items.len);
        // The DFA stays with the pattern, so an error of the memory must
        // leave it whole: each allocation comes before the first change.
        try d.states.ensureUnusedCapacity(a, 1);
        try d.next.ensureUnusedCapacity(a, d.stride);
        try d.index.ensureUnusedCapacity(a, 1);
        d.states.appendAssumeCapacity(own);
        d.index.putAssumeCapacityNoClobber(std.mem.sliceAsBytes(own), id);
        d.next.appendNTimesAssumeCapacity(PartDfa.none, d.stride);
        if (list.len == 0) d.dead = id;
        return id;
    }

    /// The passes of `reach` with the lazy DFA of the part. Gives true at
    /// the end of the pass. Gives false when the DFA has no state or no
    /// mask for a step: then `p_cur` has the `ncur.*` threads of the
    /// position `pos.*` after their closure, and `reach` goes on with
    /// the simulation.
    fn reachDfa(m: *Matcher, part: *Part, lo: usize, hi: usize, rev: bool, out: []bool, pos_out: *usize, ncur: *usize) Error!bool {
        const prog = part.prog;
        const d = try m.dfaOf(part);
        const cur = m.p_cur.items;
        var pos = pos_out.*;
        // The first closure, at `pos`.
        const k0 = m.maskSlot(d, part.asserts, pos) orelse {
            m.partGen();
            if (try m.closure(prog, 0, pos, cur, ncur)) out[pos - lo] = true;
            return false;
        };
        var s: u32 = undefined;
        if (d.first[k0] != PartDfa.none) {
            const t = d.first[k0];
            try m.ticks(PartDfa.ticksOf(t));
            if (PartDfa.hitOf(t)) out[pos - lo] = true;
            s = @truncate(t);
        } else {
            m.partGen();
            var n: usize = 0;
            var visits: u32 = 0;
            const hit = try m.closureAs(true, prog, 0, pos, cur, &n, &visits);
            try m.ticks(visits);
            if (hit) out[pos - lo] = true;
            s = (try m.internPart(d, cur[0..n])) orelse {
                ncur.* = n;
                return false;
            };
            d.first[k0] = PartDfa.pack(s, visits, hit);
        }
        // The ticks of the steps that the fast loop took, charged before
        // each other step and at the end of the pass.
        var pending: u64 = 0;
        while (s != d.dead) {
            if (if (rev) pos == lo else pos == hi) break;
            const c = m.ch(if (rev) pos - 1 else pos);
            const np = if (rev) pos - 1 else pos + 1;
            if (c < 256) if (d.zeroAt(part.asserts, s, np, m)) |at| {
                const t = d.next.items[at + c];
                if (t != PartDfa.none) {
                    pending += PartDfa.ticksOf(t);
                    if (PartDfa.hitOf(t)) out[np - lo] = true;
                    s = @truncate(t);
                    pos = np;
                    continue;
                }
            };
            try m.ticks(pending);
            pending = 0;
            switch (try m.dfaStep(part, d, s, c, np)) {
                .to => |t| {
                    if (t.hit) out[np - lo] = true;
                    s = t.s;
                    pos = np;
                },
                .list => |l| {
                    if (l.hit) out[np - lo] = true;
                    @memcpy(cur[0..l.n], m.p_nxt.items[0..l.n]);
                    ncur.* = l.n;
                    pos_out.* = np;
                    return false;
                },
                .no_mask => {
                    const pcs = d.states.items[s];
                    @memcpy(cur[0..pcs.len], pcs);
                    ncur.* = pcs.len;
                    pos_out.* = pos;
                    return false;
                },
            }
        }
        try m.ticks(pending);
        pos_out.* = pos;
        return true;
    }

    /// The result of `dfaStep`.
    const Step = union(enum) {
        /// The next state.
        to: struct { s: u32, hit: bool },
        /// The DFA has no room for the next state: its `n` instructions
        /// are in `p_nxt`.
        list: struct { n: usize, hit: bool },
        /// The DFA has no room for the mask of the next position. The
        /// step did not run.
        no_mask,
    };

    /// One step of the DFA of `part` from state `s` on the character `c`
    /// to the position `np`. It uses the ticks of the step of the
    /// simulation: one for each instruction of the state, and one for
    /// each instruction that the closures reach. `hit` is true when a
    /// closure reaches `match`.
    fn dfaStep(m: *Matcher, part: *Part, d: *PartDfa, s: u32, c: u21, np: usize) Error!Step {
        const k = m.maskSlot(d, part.asserts, np) orelse return .no_mask;
        const at = s * d.stride + @as(u32, @intCast(k)) * 256 + (c & 0xff);
        if (c < 256) {
            const t = d.next.items[at];
            if (t != PartDfa.none) {
                try m.ticks(PartDfa.ticksOf(t));
                return .{ .to = .{ .s = @truncate(t), .hit = PartDfa.hitOf(t) } };
            }
        }
        // A new transition: a dry step from the list of the state, as in
        // the loops of `reach` and `simulate`.
        const prog = part.prog;
        try m.partScratch(prog.len);
        const nxt = m.p_nxt.items;
        m.partGen();
        var nn: usize = 0;
        var visits: u32 = 0;
        var hit = false;
        for (d.states.items[s]) |pc| {
            visits += 1;
            const ok = switch (prog[pc]) {
                .char => |x| x == c,
                .set => |x| x.has(c),
                else => false,
            };
            if (ok and try m.closureAs(true, prog, pc + 1, np, nxt, &nn, &visits)) hit = true;
        }
        try m.ticks(visits);
        const ns = (try m.internPart(d, nxt[0..nn])) orelse return .{ .list = .{ .n = nn, .hit = hit } };
        if (c < 256) d.next.items[at] = PartDfa.pack(ns, visits, hit);
        return .{ .to = .{ .s = ns, .hit = hit } };
    }

    /// The DFA of `part`, made on its first use.
    fn dfaOf(m: *Matcher, part: *Part) Error!*PartDfa {
        if (part.dfa) |d| return d;
        const a = m.it.alloc();
        const nd = try a.create(PartDfa);
        nd.* = .{ .stride = if (part.asserts == 0) 256 else 256 * PartDfa.max_masks };
        part.dfa = nd;
        return nd;
    }

    /// Makes the scratch of `reach` and `dfaStep` fit a program.
    fn partScratch(m: *Matcher, n: usize) Error!void {
        const a = m.it.alloc();
        if (m.p_mark.items.len < n) {
            const old = m.p_mark.items.len;
            try m.p_mark.resize(a, n);
            @memset(m.p_mark.items[old..], 0);
        }
        if (m.p_cur.items.len < n) try m.p_cur.resize(a, n);
        if (m.p_nxt.items.len < n) try m.p_nxt.resize(a, n);
    }

    /// The part of the whole program for the DFA of a simulation with
    /// one start, or null when the program has a lookahead.
    fn wholePart(m: *Matcher) Error!?*Part {
        const p = try m.allPart();
        return if (p.look) null else p;
    }

    /// The part of the whole program, made on its first use.
    fn allPart(m: *Matcher) Error!*Part {
        if (m.re.whole) |p| return p;
        const p = try m.it.alloc().create(Part);
        p.* = .{ .prog = m.re.prog, .asserts = assertBits(m.re.prog) };
        for (m.re.prog) |i| if (i == .look) {
            p.look = true;
        };
        m.re.whole = p;
        return p;
    }

    /// The simulation from position `i` when no new start comes and each
    /// live thread of `cur` that the simulation steps has the start `st`
    /// (`simulate`). The DFA steps the instructions of those threads,
    /// with the ticks of the simulation. Gives true at the end of the
    /// search. Gives false when the DFA has no room: then `cur` has the
    /// `ncur.*` threads of the position `i.*`, and `simulate` goes on.
    fn oneStart(m: *Matcher, part: *Part, cur: []Thread, ncur: *usize, i: *usize, st: u32, best: *?[2]usize) Error!bool {
        const d = try m.dfaOf(part);
        const shortest = m.re.shortest;
        // The threads that the simulation skips have no tick and no next
        // thread, so they leave the list. A short list needs no scratch,
        // so a search that finds each step in the DFA allocates nothing.
        var small: [64]u32 = undefined;
        const key = if (ncur.* <= small.len) small[0..] else blk: {
            try m.partScratch(part.prog.len);
            break :blk m.p_cur.items;
        };
        var n: usize = 0;
        for (cur[0..ncur.*]) |t| if (!skips(best.*, shortest, t.start)) {
            key[n] = t.pc;
            n += 1;
        };
        var s = (try m.internPart(d, key[0..n])) orelse return false;
        var pos = i.*;
        // The ticks of the steps that the fast loop took, charged before
        // each other step and at the end.
        var pending: u64 = 0;
        while (s != d.dead and pos < m.n) {
            if (skips(best.*, shortest, st)) break;
            const np = pos + 1;
            const c = m.ch(pos);
            if (c < 256) if (d.zeroAt(part.asserts, s, np, m)) |at| {
                const t = d.next.items[at + c];
                if (t != PartDfa.none) {
                    pending += PartDfa.ticksOf(t);
                    if (PartDfa.hitOf(t)) best.* = .{ st, np };
                    s = @truncate(t);
                    pos = np;
                    continue;
                }
            };
            try m.ticks(pending);
            pending = 0;
            const hit = switch (try m.dfaStep(part, d, s, c, np)) {
                .to => |t| blk: {
                    s = t.s;
                    break :blk t.hit;
                },
                .list => |l| {
                    if (l.hit) best.* = .{ st, np };
                    for (m.p_nxt.items[0..l.n], cur[0..l.n]) |pc, *t| t.* = .{ .pc = pc, .start = st };
                    ncur.* = l.n;
                    i.* = np;
                    return false;
                },
                .no_mask => {
                    const pcs = d.states.items[s];
                    for (pcs, cur[0..pcs.len]) |pc, *t| t.* = .{ .pc = pc, .start = st };
                    ncur.* = pcs.len;
                    i.* = pos;
                    return false;
                },
            };
            // Each thread has the start `st`, so a hit is the best match
            // of the step, as in `simulate`.
            if (hit) best.* = .{ st, np };
            pos = np;
        }
        try m.ticks(pending);
        return true;
    }

    fn partGen(m: *Matcher) void {
        m.p_gen +%= 1;
        if (m.p_gen == 0) {
            @memset(m.p_mark.items, 0);
            m.p_gen = 1;
        }
    }

    /// Adds the state `pc0` and the states it reaches with no input at
    /// `pos` to `list`. Gives true when `match` is reached.
    fn closure(m: *Matcher, prog: []const Inst, pc0: u32, pos: usize, list: []u32, count: *usize) Error!bool {
        return m.closureAs(false, prog, pc0, pos, list, count, undefined);
    }

    /// `closure`. With `dry`, the ticks go to `visits` and not to the
    /// compute limit.
    inline fn closureAs(m: *Matcher, comptime dry: bool, prog: []const Inst, pc0: u32, pos: usize, list: []u32, count: *usize, visits: *u32) Error!bool {
        var matched = false;
        const a = m.it.alloc();
        m.work.clearRetainingCapacity();
        try m.work.append(a, pc0);
        while (m.work.pop()) |pc| {
            if (m.p_mark.items[pc] == m.p_gen) continue;
            m.p_mark.items[pc] = m.p_gen;
            if (dry) visits.* += 1 else try m.tick();
            switch (prog[pc]) {
                .jmp => |t| try m.work.append(a, t),
                .split => |sp| {
                    try m.work.append(a, sp.second);
                    try m.work.append(a, sp.first);
                },
                .assert => |x| if (m.assertOk(x, pos)) try m.work.append(a, pc + 1),
                .look => |l| if (dry) unreachable else if ((try m.lookRun(l.start, pos)) != l.negate) try m.work.append(a, pc + 1),
                .match => matched = true,
                else => {
                    list[count.*] = pc;
                    count.* += 1;
                },
            }
        }
        return matched;
    }

    fn repeat(m: *Matcher, n: *const Node, sub: *const Node, min: u32, max: u32, greedy: bool, lo: usize, hi: usize) Error!bool {
        _ = n;
        if (single(sub)) {
            const count = hi - lo;
            if (count < min or (max != inf and count > max)) return false;
            return (try m.runEnd(sub, lo)) >= hi;
        }
        if (sub.kind == .backref) return m.repeatRef(sub, min, max, lo, hi);
        if (lo == hi) return try m.dissect(sub, lo, lo) or min == 0;
        if (try m.passes(sub, min, max, greedy, lo, hi, false)) return true;
        return min > 1 and sub.min_len == 0 and try m.passes(sub, min, max, greedy, lo, hi, true);
    }

    /// The repeat of a back reference: each pass has the same length.
    noinline fn repeatRef(m: *Matcher, sub: *const Node, min: u32, max: u32, lo: usize, hi: usize) Error!bool {
        const k = 2 * @as(usize, sub.kind.backref);
        const len = if (m.spans[k]) |a| m.spans[k + 1].? - a else 0;
        if (len == 0) return lo == hi and (min == 0 or m.spans[k] != null);
        const count = (hi - lo) / len;
        if (count * len != hi - lo or count < min or (max != inf and count > max)) return false;
        var at = lo;
        while (at < hi) : (at += len) if (!try m.sameText(sub.kind.backref, at, at + len)) return false;
        return true;
    }

    /// Splits the text of a repeat in its passes. A pass with no text
    /// counts only when the minimum needs it: before the text, so that the
    /// last pass has text, or with `tail` after it.
    fn passes(m: *Matcher, sub: *const Node, min: u32, max: u32, greedy: bool, lo: usize, hi: usize, tail: bool) Error!bool {
        // Each frame is one pass of the body from `pos`.
        const base = m.frames.items.len;
        defer m.frames.shrinkRetainingCapacity(base);
        const a = m.it.alloc();
        // A pass takes at most `longest` characters.
        const longest: usize = if (sub.max_len == inf) m.n else sub.max_len;
        try m.frames.append(a, .{ .pos = lo, .next = if (greedy) @min(hi, lo +| longest) else lo });
        while (m.frames.items.len > base) {
            try m.tick();
            const f = &m.frames.items[m.frames.items.len - 1];
            const count = m.frames.items.len - base;
            const pos = f.pos;
            const e = f.next;
            const least = if (!tail and count < min and min - count >= hi - pos) pos else pos + 1;
            if (greedy) {
                if (e < least or e == std.math.maxInt(usize)) {
                    m.frames.items.len -= 1;
                    continue;
                }
                f.next = e -% 1;
            } else {
                if (e > hi or e - pos > longest) {
                    m.frames.items.len -= 1;
                    continue;
                }
                f.next = e + 1;
                if (e < least) continue;
            }
            // Only the last pass gives the groups.
            m.clearCaps(sub);
            if (!try m.dissect(sub, pos, e)) continue;
            if (e == hi) {
                if (count >= min) return true;
                m.clearCaps(sub);
                if (tail and try m.dissect(sub, hi, hi)) return true;
                continue;
            }
            if (max != inf and count >= max) continue;
            try m.frames.append(a, .{ .pos = e, .next = if (greedy) @min(hi, e +| longest) else e });
        }
        return false;
    }

    /// Empties `it.re_memo` for a new search. The clear of a hash map
    /// writes all of its metadata, so a map that a long match made large
    /// goes back to the allocator, and an empty map needs no clear: each
    /// later search then costs no time for the largest memo of the past
    /// (#1859).
    fn clearMemo(m: *Matcher) void {
        const memo = &m.it.re_memo;
        if (memo.capacity() > memo_keep) {
            memo.clearAndFree(m.it.alloc());
        } else if (memo.count() != 0) {
            memo.clearRetainingCapacity();
        }
    }

    /// The match of a pattern with a back reference from the start of the
    /// span `b`, when `dissect` fails for `b`. The program has a copy of
    /// the group in the place of each back reference, so it matches each
    /// text that the pattern matches, and others. One more pass gives its
    /// ends from that start. `dissect` tries each one, the longest (or
    /// the shortest) first.
    noinline fn otherEnd(m: *Matcher, b: [2]usize) Error!?[2]usize {
        const lo = b[0];
        const part = try m.allPart();
        // For the shortest match, the span with the ends grows.
        var e = b[1];
        var hi = if (m.re.shortest) @min(m.n, e + 32) else e;
        while (true) {
            try m.r_ends.resize(m.it.alloc(), hi - lo + 1);
            const stop = try m.reach(part, lo, hi, false, m.r_ends.items);
            if (!m.re.shortest) {
                while (e > lo) {
                    e -= 1;
                    if (m.r_ends.items[e - lo] and try m.dissect(m.re.root, lo, e)) return .{ lo, e };
                }
                return null;
            }
            while (e < stop) {
                e += 1;
                if (!m.r_ends.items[e - lo]) continue;
                // The bit table has room for `b` alone.
                try m.memoBits(.{ lo, e });
                if (try m.dissect(m.re.root, lo, e)) return .{ lo, e };
            }
            if (stop < hi or hi == m.n) return null;
            hi = @min(m.n, lo + 2 * (hi - lo));
        }
    }

    /// Finds the first match that starts at byte offset `from` or later.
    pub fn search(m: *Matcher, from_byte: usize) Error!bool {
        const from = m.charAt(from_byte);
        m.from = from;
        // A search from the middle of the text starts a line only after
        // a newline, as in Tcl.
        m.notbol = m.re.opts.notbol or m.past_end or (from > 0 and m.ch(from - 1) != '\n');
        @memset(m.spans, null);
        @memset(m.caps, null);
        m.run_node = inf;
        m.quiet = 0;
        m.clearMemo();
        var span: ?[2]usize = null;
        if (m.re.need.len != 0 and bytescan.indexOf(m.s, @min(from_byte, m.s.len), m.re.need) == null) return false;
        // With this one call, `simulate` is inline.
        var at = from;
        while (try m.simulate(at)) |b| {
            if (m.re.has_backref or (m.re.ncap > 1 and m.want > 1)) {
                try m.memoBits(b);
                if (!try m.dissect(m.re.root, b[0], b[1]) and m.re.has_backref) {
                    span = try m.otherEnd(b);
                    if (span != null or m.re.anchored or b[0] == m.n) break;
                    at = b[0] + 1;
                    continue;
                }
            }
            span = b;
            break;
        }
        const b = span orelse return false;
        m.spans[0] = b[0];
        m.spans[1] = b[1];
        for (m.spans, m.caps) |x, *y| y.* = if (x) |v| m.byteAt(v) else null;
        return true;
    }
};

/// True when the pattern matches a part of the string.
pub fn matches(it: *Interp, pat: []const u8, s: []const u8, nocase: bool) Error!bool {
    const re = try compile(it, pat, .{ .nocase = nocase });
    var m = try Matcher.init(it, re, s);
    return m.search(0);
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

pub fn capValue(it: *Interp, m: *const Matcher, k: usize, indices: bool) Error!Value {
    const lo = if (k < m.re.ncap) m.spans[2 * k] else null;
    const hi = if (k < m.re.ncap) m.spans[2 * k + 1] else null;
    if (lo == null or hi == null) {
        if (!indices) return Value.empty;
        return value.newList(it.alloc(), &.{ .{ .int = -1 }, .{ .int = -1 } });
    }
    if (!indices) return .{ .str = m.s[m.byteAt(lo.?)..m.byteAt(hi.?)] };
    const shift: i64 = @intCast(m.shift);
    return value.newList(it.alloc(), &.{ .{ .int = @as(i64, @intCast(lo.?)) + shift }, .{ .int = @as(i64, @intCast(hi.?)) - 1 + shift } });
}

/// The list that `regexp -about` gives: the group count and the names
/// of the properties of the pattern.
pub fn aboutValue(it: *Interp, re: *const Regex) Error!Value {
    const a = it.alloc();
    const names = [_]struct { u16, []const u8 }{
        .{ Info.backref, "REG_UBACKREF" },       .{ Info.lookahead, "REG_ULOOKAHEAD" },
        .{ Info.bounds, "REG_UBOUNDS" },         .{ Info.braces, "REG_UBRACES" },
        .{ Info.bsalnum, "REG_UBSALNUM" },       .{ Info.pbotch, "REG_UPBOTCH" },
        .{ Info.bbs, "REG_UBBS" },               .{ Info.nonposix, "REG_UNONPOSIX" },
        .{ Info.unspec, "REG_UUNSPEC" },         .{ Info.unport, "REG_UUNPORT" },
        .{ Info.locale, "REG_ULOCALE" },         .{ Info.emptymatch, "REG_UEMPTYMATCH" },
        .{ Info.impossible, "REG_UIMPOSSIBLE" }, .{ Info.shortest, "REG_USHORTEST" },
    };
    var flags: std.ArrayList(Value) = .empty;
    for (names) |x| if (re.info & x[0] != 0) try flags.append(a, .{ .str = x[1] });
    return value.newList(a, &.{ .{ .int = @intCast(re.ncap - 1) }, try value.wrapList(a, flags.items) });
}

const regexp_options = [_][]const u8{ "-all", "-about", "-indices", "-inline", "-expanded", "-line", "-linestop", "-lineanchor", "-nocase", "-start" };
const regsub_options = [_][]const u8{ "-all", "-nocase", "-expanded", "-line", "-linestop", "-lineanchor", "-start", "-command" };

/// The option that a word names: an exact name or a unique prefix.
fn optionName(word: []const u8, table: []const []const u8) ?[]const u8 {
    var found: ?[]const u8 = null;
    var count: usize = 0;
    for (table) |n| {
        if (eql(n, word)) return n;
        if (word.len > 1 and std.mem.startsWith(u8, n, word)) {
            found = n;
            count += 1;
        }
    }
    return if (count == 1) found else null;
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

pub fn cmdRegexp(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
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
        const o = optionName(w, &regexp_options) orelse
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
        }
    }
    if (about) {
        if (argv.len != i + 1) return it.wrongArgs("regexp ?-option ...? exp string ?matchVar? ?subMatchVar ...?");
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

/// The compute units that `script` costs.
fn unitsOf(script: []const u8) !u64 {
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = 1 << 40;
    _ = try it.eval("set text [string repeat abcdefghij 20000]");
    const before = it.compute_limit;
    _ = try it.eval(script);
    return before - it.compute_limit;
}

test "regexp: an anchored pattern tries only the start position (ztcl#1912)" {
    // A search with \A or ^ costs as much on a long rest of the string
    // as on a short one: it does not try each later position.
    for ([_][]const u8{ "\\A", "^" }) |anchor| {
        var buf: [160]u8 = undefined;
        const near = try std.fmt.bufPrint(&buf, "regexp -indices -start 10 {{{s}[ \\t]+}} $text m", .{anchor});
        const long = try unitsOf(near);
        const far = try std.fmt.bufPrint(buf[80..], "regexp -indices -start 199990 {{{s}[ \\t]+}} $text m", .{anchor});
        const short = try unitsOf(far);
        try std.testing.expect(long <= short + 4);
    }
    // The results are those of tclsh 8.6.
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const v = try it.eval(
        \\set s "ab  cd"
        \\list [regexp -indices -start 2 {\A[ ]+} $s m] $m [regexp -start 1 {\A[ ]+} $s] [regexp {^a|^b} b] [regexp -inline -all {\A.} abc] [regsub -all {^.} abc X]
    );
    try std.testing.expectEqualStrings("1 {2 3} 0 1 {a b c} Xbc", try it.str(v));
}

test "regexp: the captures after a starred group take linear time (ztcl#2343)" {
    // The split of a concatenation does not try each end of the starred
    // group, so 4 times the text costs about 4 times the units.
    const small = try unitsOf("regexp {git\\s+(\\S+\\s+)*push\\y(.*)} \"git push -u origin fix-1 # [string repeat x 1000]\" - a b");
    const large = try unitsOf("regexp {git\\s+(\\S+\\s+)*push\\y(.*)} \"git push -u origin fix-1 # [string repeat x 4000]\" - a b");
    try std.testing.expect(large <= 5 * small);
    // The results are those of tclsh 8.6.
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const v = try it.eval(
        \\set cmd "git push -u origin fix-1 # [string repeat x 4000]"
        \\list [regexp -indices {git\s+(\S+\s+)*push\y(.*)} $cmd m a b] $m $a [lindex $b 0] [regexp -inline -indices {git\s+(\S+\s+)*push\y(.*)} "git x  -u  origin push fix"] [regexp -inline {(a+?)(a*)(b+|ab)} xaaabx]
    );
    try std.testing.expectEqualStrings("1 {0 4026} {-1 -1} 8 {{0 25} {11 17} {22 25}} {aaab a aa b}", try it.str(v));
}

test "regexp: a back reference takes no cubic time (ztcl#2599)" {
    // With no match, each start costs a constant count of units here.
    const small = try unitsOf("regexp {(\\w+)\\s+\\1} [string repeat {abc def } 200]");
    const large = try unitsOf("regexp {(\\w+)\\s+\\1} [string repeat {abc def } 800]");
    try std.testing.expect(large <= 5 * small);
    // A long text between the group and its back reference.
    const near = try unitsOf("regexp {<(\\w+)>.*</\\1>} \"<a>[string repeat <b>x</c> 100]</a>\"");
    const far = try unitsOf("regexp {<(\\w+)>.*</\\1>} \"<a>[string repeat <b>x</c> 400]</a>\"");
    try std.testing.expect(far <= 5 * near);
}

test "regexp: canMatch gives the first start that more text could finish" {
    // reg-32 of Tcl 9.1: on "asd asd" each of these can only match after
    // the end, and \Z before more pattern never can.
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cases = [_]struct { pat: []const u8, want: ?usize }{
        .{ .pat = "blah", .want = 7 },
        .{ .pat = "s%$", .want = 7 },
        .{ .pat = "[^d]%$", .want = 7 },
        .{ .pat = "\\Zx", .want = null },
    };
    for (cases) |c| {
        const re = try compile(&it, c.pat, .{});
        var m = try Matcher.init(&it, re, "asd asd");
        try std.testing.expect(!try m.search(0));
        try std.testing.expectEqual(c.want, try m.canMatch());
    }
}

test "regexp: expectStart gives the last place with no live attempt (#2383)" {
    // reg-29 of Tcl 9.1: the start of the extent of REG_EXPECT.
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cases = [_]struct { pat: []const u8, text: []const u8, want: usize }{
        .{ .pat = "def", .text = "abc", .want = 3 },
        .{ .pat = "abc", .text = "abab", .want = 0 },
        .{ .pat = "abc", .text = "abdab", .want = 3 },
        .{ .pat = "abc", .text = "abc", .want = 0 },
        .{ .pat = "abc+", .text = "xyabcdd", .want = 7 },
        .{ .pat = "abc+?", .text = "xyabc", .want = 5 },
        .{ .pat = "abc+?", .text = "xyabcc", .want = 6 },
    };
    for (cases) |c| {
        const re = try compile(&it, c.pat, .{});
        var m = try Matcher.init(&it, re, c.text);
        try std.testing.expectEqual(c.want, try m.expectStart());
    }
}

test "regexp: the DFA of the capture pass gives the captures and the units of the simulation" {
    const cases = [_][]const u8{
        "regexp {^(\\S+) \\S+ \\S+ \\[([^\\]]+)\\] \"(\\S+) (\\S+) [^\"]*\" (\\d+) (\\d+)} {10.0.0.1 - - [10/Oct/2000:13:55:36 -0700] \"GET /a.gif HTTP/1.0\" 200 2326} -> a b c d e f; list $a $b $c $d $e $f",
        "regexp {^(#{1,6}) (.*)$} {### A title here} -> h t; list $h $t",
        "regexp {(\\w+)\\s+(\\w+)\\y(.*)} {  hello   world and more words} -> a b c; list $a $b $c",
        "regexp -all -inline {(?:^|,)(?:\"([^\"]*)\"|([^,]*))} {a,\"b,c\",,d e,f}",
        "regexp {^(?:([^:/?#]+):)?(?://([^/?#]*))?([^?#]*)(?:\\?([^#]*))?(?:#(.*))?$} {http://example.com:80/p/a/t/h?q=1#frag} -> s a p q f; list $s $a $p $q $f",
        "regexp {(a|ab)(c|bcd)(d*)} {xxabcdyy abcd} -> x y z; list $x $y $z",
        "regsub -all {\\[([^\\]]+)\\]\\(([^)]+)\\)} {see [one](u1) and [two](u2) here} {<\\2|\\1>}",
        "regexp {(\u{e9}+)(\\w*)} \"caf\\u00e9\\u00e9\\u00e9s ok\" -> a b; list $a $b",
        "regexp -all -inline {[a-z]+} {the quick, brown fox; jumps over 12 lazy dogs}",
        "regexp -all -inline {\\y\\w+\\y} {one two  three-four}",
        "regexp -all -inline -line {^\\w+$} \"ab\\ncd ef\\ngh\"",
        "regexp -inline {a+?b*?} {xxaaabbb}",
        "regexp -all -inline {\\w+(?=,)} {a,bb,ccc}",
        "regexp {^(a|b)*a(a|b)(a|b)(a|b)(a|b)(a|b)(a|b)(a|b)$} [string repeat abbabaabbbaababbab 20]",
        "regexp {^((a|b)*)a((a|b)(a|b)(a|b)(a|b)(a|b)(a|b))(.*)$} [string repeat abbabaabbbaababbab 20] -> x y z w; list [string length $x] $z $w",
        "regexp -all -inline {[0-9]+} \"x1 22 \\u00e9333 4444\"",
    };
    for (cases) |script| {
        var res: [3][]u8 = undefined;
        var units: [3]u64 = undefined;
        for (0..3) |k| {
            part_dfa = k > 0;
            defer part_dfa = true;
            var it: Interp = undefined;
            try it.init(std.testing.allocator);
            defer it.deinit();
            it.compute_limit = 1 << 40;
            // The third run uses the states that the second run made.
            if (k == 2) _ = try it.eval(script);
            const before = it.compute_limit;
            const v = try it.eval(script);
            units[k] = before - it.compute_limit;
            res[k] = try std.testing.allocator.dupe(u8, try it.str(v));
        }
        defer for (res) |r| std.testing.allocator.free(r);
        try std.testing.expectEqualStrings(res[0], res[1]);
        try std.testing.expectEqualStrings(res[0], res[2]);
        try std.testing.expectEqual(units[0], units[1]);
        try std.testing.expectEqual(units[0], units[2]);
    }
}
