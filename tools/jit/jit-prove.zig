//! The proof of the rules of the JIT for x86-64: each rule of a rule
//! file has a reference sequence of machine code (the code that the
//! back end made before the rule) and a candidate sequence (the code of
//! the rule). The tool proves that the two sequences are equal over all
//! inputs, and runs both on the CPU on random inputs.
//!
//! The model. The tool runs each sequence on symbolic inputs: each
//! register, each flag, and each memory place that the code reads
//! before it writes it is an input of 64 bits (or the bits of the
//! place). Each value is a bit vector of literals of an and-inverter
//! graph (`sat.zig`). A conditional branch splits the run in two paths,
//! each with its condition. A branch goes forward only. A branch to a
//! label outside the sequence ends a path at that exit, and the end of
//! the sequence is the exit `@end`.
//!
//! The memory is the list of the stores of the path. An address is a
//! base value, a displacement, and a size. Two addresses with the same
//! base value and the same symbol are the same place or two places with
//! no common byte, from their displacements and sizes. Each other pair
//! can overlap. A load gives the value of the last store to the same
//! place when each later store is to a place with no common byte. A load
//! of a place that no store of the path wrote gives the input of that
//! place, the same input in both sequences. Each other load gives a new
//! input, which makes the proof fail when the result depends on it. At
//! an exit, each place that a store wrote has its last value, or the
//! input of the place when no store wrote it. When two places of the
//! stores of a path can overlap, the stores of the two sequences must be
//! the same list. The stack is the offset of `rsp` from its value at the
//! entry: `push` and `pop` change it, and a place below the entry value
//! is free at an exit. No object of the heap is in the free part of
//! the stack, so a place there and a place with another base have no
//! common byte. Two symbols that `distinct` names are fields of one
//! record with no common byte.
//!
//! The flags are CF, PF, ZF, SF, and OF. A flag that an instruction
//! leaves undefined (SF, ZF, and PF of `imul`) gets a new input, so a
//! read of it never proves equal. The SSE operations are functions with
//! no model: the same operation on the same input literals gives the
//! same result. The proof covers each rule of moves and compares of
//! doubles. It covers no rule that changes the arithmetic of doubles.
//!
//! The proof. For each pair of a path of the reference and a path of
//! the candidate, the conditions of both paths can hold at once only
//! when the two paths end at the same exit, with the same value in each
//! register, flag, and place of memory that the rule names as live at
//! that exit, and with the same offset of `rsp`. The tool builds one
//! literal that is true for an input that breaks this, simulates the
//! graph on 8,192 random inputs, then runs the SAT solver on it. UNSAT
//! is the proof, over all 64 bits of each input.
//!
//! The test on the CPU. The tool assembles both sequences with the
//! encoders of the JIT (`x64.zig`) in a frame that loads each register
//! and the flags from a record, runs them on random inputs, and
//! compares the exit, the live registers and flags, and a memory buffer.
//! Each register that is the base of an address points into the buffer.
//! A rule whose code loads a base register gets no test on the CPU.
//!
//! The rule file:
//!
//!     rule NAME
//!     # comment
//!     live @LABEL: rax r8 cf zf mem    (the default: each register, flag, and place)
//!     sym $NAME imm|disp
//!     distinct $A $B ...               (fields of one record)
//!     arch a64                         (arm64 code: x0 to x30, `[xN, #off]`,
//!                                       the flags n z c v; no CPU test on
//!                                       an x86-64 host)
//!     expect fail                     (a test of the proof)
//!     ref:
//!       INSTRUCTION ...
//!     cand:
//!       INSTRUCTION ...
//!       @LABEL:
//!     end
//!
//! An instruction has the text of `x64_dis.zig`: `mov rax, [r15+0xcb0]`,
//! `sub qword [r15+$lim], $k`, `jb @exit`.
//!
//!     zig build jit-prove -- RULES [--log FILE] [--rule NAME] [--hw N]
//!     zig build jit-prove -- RULES --search NAME [--iters N] [--len N] [--seed N]
//!
//! `--search` changes the reference of rule NAME at random to find a
//! cheaper candidate (the method of STOKE). A cost table gives the cost
//! of each instruction, and each wrong result on 1,024 random inputs adds
//! 1,000. Each candidate with no wrong result and a new low cost gets the
//! full proof.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const tcl = @import("ztcl");
const sat = @import("sat.zig");

const x64 = tcl.jit.parts.x64;
const Allocator = std.mem.Allocator;
const Lit = sat.Lit;
const Aig = sat.Aig;

// ---- The text of the rules ----

const Val = union(enum) { n: i64, sym: []const u8 };

const MemOp = struct {
    /// 0 when no size word names it.
    size: u8 = 0,
    base: u4,
    index: ?u4 = null,
    scale: u8 = 1,
    disp: Val = .{ .n = 0 },
};

const Opnd = union(enum) {
    r64: u4,
    r32: u4,
    r8: u4,
    x: u4,
    mem: MemOp,
    imm: Val,
    label: []const u8,
    /// arm64: `xN` (31 is `xzr`), `wN` (31 is `wzr`), and `[xN, #off]`.
    ax: u5,
    aw: u5,
    am: AMem,
};

/// An arm64 address: a base register (32 for `sp`) and an offset.
const AMem = struct { base: u6, off: Val = .{ .n = 0 } };

const a64_sp = 32;

const Ins = struct {
    op: []const u8,
    ops: []Opnd,
    line: usize,
    /// The name of a label line, with `op` empty.
    label: ?[]const u8 = null,
};

const Live = struct {
    regs: u16 = 0xffff,
    flags: u8 = 0x1f,
    x: u16 = 0xffff,
    mem: bool = true,
    /// The arm64 registers x0 to x30.
    a: u32 = 0x7fff_ffff,
};

const Arch = enum { x64, a64 };

const Rule = struct {
    name: []const u8,
    notes: []const u8,
    ref: []Ins,
    cand: []Ins,
    live: std.StringHashMapUnmanaged(Live) = .empty,
    syms: std.StringHashMapUnmanaged(enum { imm, disp }) = .empty,
    distinct: std.ArrayList([]const u8) = .empty,
    arch: Arch = .x64,
    /// A rule that must fail: a test of the proof.
    must_fail: bool = false,
};

const regs64 = [_][]const u8{ "rax", "rcx", "rdx", "rbx", "rsp", "rbp", "rsi", "rdi", "r8", "r9", "r10", "r11", "r12", "r13", "r14", "r15" };
const regs32 = [_][]const u8{ "eax", "ecx", "edx", "ebx", "esp", "ebp", "esi", "edi", "r8d", "r9d", "r10d", "r11d", "r12d", "r13d", "r14d", "r15d" };
const regs8 = [_][]const u8{ "al", "cl", "dl", "bl", "spl", "bpl", "sil", "dil", "r8b", "r9b", "r10b", "r11b", "r12b", "r13b", "r14b", "r15b" };
const conds = [_][]const u8{ "o", "no", "b", "ae", "e", "ne", "be", "a", "s", "ns", "p", "np", "l", "ge", "le", "g" };
const flag_names = [_][]const u8{ "cf", "pf", "zf", "sf", "of" };

fn find(list: []const []const u8, s: []const u8) ?u4 {
    for (list, 0..) |x, i| if (std.mem.eql(u8, x, s)) return @intCast(i);
    return null;
}

fn parseVal(s: []const u8) !Val {
    if (s.len > 0 and s[0] == '$') return .{ .sym = s };
    var neg = false;
    var t = s;
    if (t.len > 0 and t[0] == '-') {
        neg = true;
        t = t[1..];
    }
    const v: i64 = if (std.mem.startsWith(u8, t, "0x")) try std.fmt.parseInt(i64, t[2..], 16) else try std.fmt.parseInt(i64, t, 10);
    return .{ .n = if (neg) -v else v };
}

fn parseMem(s0: []const u8, size: u8) !MemOp {
    // [base], [base+disp], [base-disp], [base+index*scale+disp]
    const s = std.mem.trim(u8, s0, " []");
    var m: MemOp = .{ .size = size, .base = 0 };
    var i: usize = 0;
    var first = true;
    var sign: i64 = 1;
    while (i < s.len) {
        var j = i;
        while (j < s.len and s[j] != '+' and s[j] != '-') j += 1;
        const part = std.mem.trim(u8, s[i..j], " ");
        if (first) {
            m.base = find(&regs64, part) orelse return error.BadBase;
            first = false;
        } else if (std.mem.indexOfScalar(u8, part, '*')) |star| {
            m.index = find(&regs64, part[0..star]) orelse return error.BadIndex;
            m.scale = try std.fmt.parseInt(u8, part[star + 1 ..], 10);
        } else if (find(&regs64, part)) |r| {
            m.index = r;
        } else {
            const v = try parseVal(part);
            m.disp = switch (v) {
                .n => |n| .{ .n = n * sign },
                .sym => v,
            };
        }
        if (j < s.len) sign = if (s[j] == '-') -1 else 1;
        i = j + 1;
    }
    return m;
}

fn parseOpnd(s0: []const u8) !Opnd {
    var s = std.mem.trim(u8, s0, " ");
    var size: u8 = 0;
    for ([_]struct { []const u8, u8 }{ .{ "qword ", 8 }, .{ "dword ", 4 }, .{ "byte ", 1 } }) |p| {
        if (std.mem.startsWith(u8, s, p[0])) {
            size = p[1];
            s = s[p[0].len..];
        }
    }
    if (s.len > 0 and s[0] == '[') {
        // An arm64 address has a base `xN` or `sp`.
        const inner = std.mem.trimStart(u8, s[1..], " ");
        if (inner.len > 0 and (inner[0] == 'x' or std.mem.startsWith(u8, inner, "sp"))) return .{ .am = try parseAMem(s) };
        return .{ .mem = try parseMem(s, size) };
    }
    if (s.len > 0 and s[0] == '@') return .{ .label = s };
    if (find(&regs64, s)) |r| return .{ .r64 = r };
    if (find(&regs32, s)) |r| return .{ .r32 = r };
    if (find(&regs8, s)) |r| return .{ .r8 = r };
    if (std.mem.startsWith(u8, s, "xmm")) return .{ .x = try std.fmt.parseInt(u4, s[3..], 10) };
    if (a64Reg(s, 'x')) |r| return .{ .ax = r };
    if (a64Reg(s, 'w')) |r| return .{ .aw = r };
    if (s.len > 0 and s[0] == '#') return .{ .imm = try parseVal(s[1..]) };
    // An arm64 condition name, such as `eq` in `cset x0, eq`.
    if (s.len == 2 and std.ascii.isAlphabetic(s[0]) and std.ascii.isAlphabetic(s[1])) return .{ .imm = .{ .sym = s } };
    return .{ .imm = try parseVal(s) };
}

/// `xN` or `wN` for N in 0 to 30, `xzr` or `wzr` (31), or null.
fn a64Reg(s: []const u8, p: u8) ?u5 {
    if (s.len < 2 or s[0] != p) return null;
    if (std.mem.eql(u8, s[1..], "zr")) return 31;
    const n = std.fmt.parseInt(u5, s[1..], 10) catch return null;
    return if (n <= 30) n else null;
}

/// `[xN]`, `[xN, #off]`, `[xN, $sym]`, or `[sp, #off]`.
fn parseAMem(s0: []const u8) !AMem {
    const s = std.mem.trim(u8, s0, " []");
    var it = std.mem.splitScalar(u8, s, ',');
    const b = std.mem.trim(u8, it.next().?, " ");
    var m: AMem = .{ .base = if (std.mem.eql(u8, b, "sp")) a64_sp else a64Reg(b, 'x') orelse return error.BadBase };
    if (it.next()) |o| {
        const t = std.mem.trim(u8, o, " ");
        m.off = try parseVal(if (t.len > 0 and t[0] == '#') t[1..] else t);
    }
    return m;
}

fn parseIns(a: Allocator, text: []const u8, line: usize) !Ins {
    const t = std.mem.trim(u8, text, " \t");
    if (t[0] == '@' and t[t.len - 1] == ':') return .{ .op = "", .ops = &.{}, .line = line, .label = t[0 .. t.len - 1] };
    const sp = std.mem.indexOfScalar(u8, t, ' ') orelse t.len;
    var ops: std.ArrayList(Opnd) = .empty;
    if (sp < t.len) {
        // A comma inside brackets is part of an arm64 address.
        const rest = t[sp + 1 ..];
        var start: usize = 0;
        var depth: usize = 0;
        for (rest, 0..) |c, k| {
            if (c == '[') depth += 1;
            if (c == ']') depth -= 1;
            if (c == ',' and depth == 0) {
                try ops.append(a, try parseOpnd(rest[start..k]));
                start = k + 1;
            }
        }
        try ops.append(a, try parseOpnd(rest[start..]));
    }
    return .{ .op = t[0..sp], .ops = try ops.toOwnedSlice(a), .line = line };
}

fn parseLive(a: Allocator, rest: []const u8) !struct { []const u8, Live } {
    const colon = std.mem.indexOfScalar(u8, rest, ':') orelse return error.BadLive;
    const name = std.mem.trim(u8, rest[0..colon], " ");
    var lv: Live = .{ .regs = 0, .flags = 0, .x = 0, .mem = false, .a = 0 };
    var it = std.mem.tokenizeAny(u8, rest[colon + 1 ..], " ");
    while (it.next()) |w| {
        // arm64: x0 to x30, and the flags n z c v as sf zf cf of.
        if (a64Reg(w, 'x')) |r| {
            if (r == 31) return error.BadLive;
            lv.a |= @as(u32, 1) << r;
            continue;
        }
        if (w.len == 1 and std.mem.indexOfScalar(u8, "nzcv", w[0]) != null) {
            lv.flags |= @as(u8, 1) << switch (w[0]) {
                'n' => sf,
                'z' => zf,
                'c' => cf,
                else => of,
            };
            continue;
        }
        if (find(&regs64, w)) |r| lv.regs |= @as(u16, 1) << r else if (find(&flag_names, w)) |fl| lv.flags |= @as(u8, 1) << @intCast(fl) else if (std.mem.eql(u8, w, "mem")) lv.mem = true else if (std.mem.eql(u8, w, "flags")) lv.flags = 0x1f else if (std.mem.startsWith(u8, w, "xmm")) lv.x |= @as(u16, 1) << try std.fmt.parseInt(u4, w[3..], 10) else return error.BadLive;
    }
    _ = a;
    return .{ name, lv };
}

fn parseRules(a: Allocator, text: []const u8) ![]Rule {
    var rules: std.ArrayList(Rule) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    var cur: ?Rule = null;
    var part: enum { none, ref, cand } = .none;
    var ref: std.ArrayList(Ins) = .empty;
    var cand: std.ArrayList(Ins) = .empty;
    var notes: std.ArrayList(u8) = .empty;
    var n: usize = 0;
    while (lines.next()) |raw| {
        n += 1;
        const l = std.mem.trim(u8, raw, " \t\r");
        if (l.len == 0) continue;
        if (l[0] == '#') {
            if (cur != null) {
                try notes.appendSlice(a, std.mem.trim(u8, l[1..], " "));
                try notes.append(a, '\n');
            }
            continue;
        }
        if (std.mem.startsWith(u8, l, "rule ")) {
            cur = .{ .name = l[5..], .notes = "", .ref = &.{}, .cand = &.{} };
            part = .none;
            ref = .empty;
            cand = .empty;
            notes = .empty;
            continue;
        }
        var r = &(cur orelse return error.NoRule);
        if (std.mem.eql(u8, l, "end")) {
            r.ref = try ref.toOwnedSlice(a);
            r.cand = try cand.toOwnedSlice(a);
            r.notes = try notes.toOwnedSlice(a);
            try rules.append(a, r.*);
            cur = null;
            continue;
        }
        if (std.mem.startsWith(u8, l, "live ")) {
            const lv = try parseLive(a, l[5..]);
            try r.live.put(a, lv[0], lv[1]);
            continue;
        }
        if (std.mem.eql(u8, l, "expect fail")) {
            r.must_fail = true;
            continue;
        }
        if (std.mem.eql(u8, l, "arch a64")) {
            r.arch = .a64;
            continue;
        }
        if (std.mem.startsWith(u8, l, "distinct ")) {
            var it = std.mem.tokenizeAny(u8, l[9..], " ");
            while (it.next()) |w| try r.distinct.append(a, w);
            continue;
        }
        if (std.mem.startsWith(u8, l, "sym ")) {
            var it = std.mem.tokenizeAny(u8, l[4..], " ");
            const name = it.next() orelse return error.BadSym;
            const kind = it.next() orelse return error.BadSym;
            try r.syms.put(a, name, if (std.mem.eql(u8, kind, "disp")) .disp else .imm);
            continue;
        }
        if (std.mem.eql(u8, l, "ref:")) {
            part = .ref;
            continue;
        }
        if (std.mem.eql(u8, l, "cand:")) {
            part = .cand;
            continue;
        }
        const ins = parseIns(a, l, n) catch |e| {
            std.debug.print("line {d}: {s}: {t}\n", .{ n, l, e });
            return e;
        };
        switch (part) {
            .ref => try ref.append(a, ins),
            .cand => try cand.append(a, ins),
            .none => return error.NoPart,
        }
    }
    return rules.toOwnedSlice(a);
}

// ---- The model ----

const Key = struct {
    /// The literals of the base value, or null for the stack.
    base: ?[]const Lit,
    sym: ?[]const u8,
    disp: i64,
    size: u8,

    fn sameBase(x: Key, y: Key) bool {
        if ((x.base == null) != (y.base == null)) return false;
        if (x.base) |b| if (!std.mem.eql(Lit, b, y.base.?)) return false;
        if ((x.sym == null) != (y.sym == null)) return false;
        if (x.sym) |s| if (!std.mem.eql(u8, s, y.sym.?)) return false;
        return true;
    }

    fn same(x: Key, y: Key) bool {
        return x.sameBase(y) and x.disp == y.disp and x.size == y.size;
    }

    fn disjoint(x: Key, y: Key) bool {
        // The free stack below the entry value of rsp holds no object.
        if ((x.base == null and x.disp < 0 and y.base != null) or (y.base == null and y.disp < 0 and x.base != null)) return true;
        // Two fields that the rule names as distinct.
        if (x.sym != null and y.sym != null and !eq(x.sym.?, y.sym.?) and distinct.contains(x.sym.?) and distinct.contains(y.sym.?)) {
            if (x.base == null or y.base == null) return x.base == null and y.base == null;
            return std.mem.eql(Lit, x.base.?, y.base.?);
        }
        return x.sameBase(y) and (x.disp + x.size <= y.disp or y.disp + y.size <= x.disp);
    }

    fn text(k: Key, a: Allocator) ![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        if (k.base) |b| {
            for (b) |x| try out.print(a, "{x},", .{x});
        } else try out.appendSlice(a, "sp");
        try out.print(a, "|{s}|{d}|{d}", .{ k.sym orelse "", k.disp, k.size });
        return out.items;
    }
};

/// The symbols of displacements that `distinct` names in the rule that
/// the tool proves now: fields of one record, with no common byte.
var distinct: std.StringHashMapUnmanaged(void) = .empty;

const Store = struct { key: Key, val: []const Lit };

const St = struct {
    r: [16][]const Lit,
    x: [16][]const Lit,
    /// The arm64 registers x0 to x30.
    a: [31][]const Lit,
    fl: [5]Lit,
    stores: std.ArrayList(Store) = .empty,
    sp: i64 = 0,
    cond: Lit = sat.t,

    fn clone(s: *const St, a: Allocator) !St {
        var c = s.*;
        c.stores = .empty;
        try c.stores.appendSlice(a, s.stores.items);
        return c;
    }
};

const Path = struct { exit: []const u8, st: St };

/// One application of a function with no model.
const App = struct { name: []const u8, ins: []const Lit, outs: []const Lit };

const cf = 0;
const pf = 1;
const zf = 2;
const sf = 3;
const of = 4;

const Model = struct {
    a: Allocator,
    g: *Aig,
    init: St,
    /// The input of each memory place, by the text of its key.
    places: std.StringHashMapUnmanaged([]const Lit) = .empty,
    /// The result of each operation with no model, by its text.
    ufs: std.StringHashMapUnmanaged([]const Lit) = .empty,
    apps: std.ArrayList(App) = .empty,
    syms: std.StringHashMapUnmanaged([]const Lit) = .empty,
    rule: *const Rule,

    fn symVal(m: *Model, name: []const u8) ![]const Lit {
        if (m.syms.get(name)) |v| return v;
        // An immediate is a signed 32-bit value.
        const lo = try m.g.inputVec(32);
        const v = try m.g.signExtend(lo, 64);
        try m.syms.put(m.a, name, v);
        return v;
    }

    fn immVal(m: *Model, v: Val) ![]const Lit {
        return switch (v) {
            .n => |n| m.g.constVec(64, @bitCast(n)),
            .sym => |s| m.symVal(s),
        };
    }

    fn key(m: *Model, st: *const St, mo: MemOp, size: u8) !Key {
        _ = m;
        if (mo.index != null) return error.IndexInMemory;
        const d: i64 = switch (mo.disp) {
            .n => |n| n,
            .sym => 0,
        };
        const sym: ?[]const u8 = switch (mo.disp) {
            .n => null,
            .sym => |s| s,
        };
        if (mo.base == 4) return .{ .base = null, .sym = sym, .disp = st.sp + d, .size = size };
        return .{ .base = st.r[mo.base], .sym = sym, .disp = d, .size = size };
    }

    fn placeInput(m: *Model, k: Key) ![]const Lit {
        const t = try k.text(m.a);
        if (m.places.get(t)) |v| return v;
        const v = try m.g.inputVec(@as(usize, k.size) * 8);
        try m.places.put(m.a, t, v);
        return v;
    }

    fn load(m: *Model, st: *const St, k: Key) ![]const Lit {
        var i = st.stores.items.len;
        while (i > 0) {
            i -= 1;
            const s = st.stores.items[i];
            if (s.key.same(k)) return s.val;
            if (s.key.disjoint(k)) continue;
            // A store that can overlap: a value with no relation.
            return m.g.inputVec(@as(usize, k.size) * 8);
        }
        return m.placeInput(k);
    }

    fn store(m: *Model, st: *St, k: Key, v: []const Lit) !void {
        try st.stores.append(m.a, .{ .key = k, .val = v[0 .. @as(usize, k.size) * 8] });
    }

    fn uf(m: *Model, name: []const u8, ins: []const []const Lit, w: usize) ![]const Lit {
        var t: std.ArrayList(u8) = .empty;
        try t.appendSlice(m.a, name);
        for (ins) |v| {
            try t.append(m.a, '|');
            for (v) |x| try t.print(m.a, "{x},", .{x});
        }
        if (m.ufs.get(t.items)) |v| return v;
        const v = try m.g.inputVec(w);
        try m.ufs.put(m.a, t.items, v);
        var all: std.ArrayList(Lit) = .empty;
        for (ins) |x| try all.appendSlice(m.a, x);
        try m.apps.append(m.a, .{ .name = name, .ins = all.items, .outs = v });
        return v;
    }

    /// The quotient and the remainder of the unsigned division of `x` by
    /// `y`, 64 bits each: a function with no model, and the facts of
    /// `axioms`.
    fn udiv(m: *Model, x: []const Lit, y: []const Lit) !struct { []const Lit, []const Lit } {
        const v = try m.uf("udiv", &.{ x, y }, 128);
        return .{ v[0..64], v[64..128] };
    }

    /// The facts of the functions with no model: one function gives one
    /// result for one input (each pair of applications), and for `udiv`
    /// with a divisor that is not 0, the remainder is below the divisor
    /// and the quotient is not above the dividend.
    fn axioms(m: *Model) !Lit {
        const g = m.g;
        var all: Lit = sat.t;
        for (m.apps.items, 0..) |p, i| {
            for (m.apps.items[i + 1 ..]) |q| {
                if (!eq(p.name, q.name)) continue;
                const same_in = try g.eqVec(p.ins, q.ins);
                const same_out = try g.eqVec(p.outs, q.outs);
                all = try g.and2(all, try g.or2(sat.not(same_in), same_out));
            }
            if (eq(p.name, "udiv")) {
                const x = p.ins[0..64];
                const y = p.ins[64..128];
                const q = p.outs[0..64];
                const r = p.outs[64..128];
                const zero = try g.isZero(y);
                all = try g.and2(all, try g.or2(zero, try g.ult(r, y)));
                all = try g.and2(all, try g.or2(zero, sat.not(try g.ult(x, q))));
            }
        }
        return all;
    }

    fn condOf(m: *Model, st: *const St, c: u4) !Lit {
        const g = m.g;
        const fl = st.fl;
        const base: Lit = switch (c >> 1) {
            0 => fl[of],
            1 => fl[cf],
            2 => fl[zf],
            3 => try g.or2(fl[cf], fl[zf]),
            4 => fl[sf],
            5 => fl[pf],
            6 => try g.xor2(fl[sf], fl[of]),
            7 => try g.or2(fl[zf], try g.xor2(fl[sf], fl[of])),
            else => unreachable,
        };
        return if (c & 1 != 0) sat.not(base) else base;
    }

    // ---- arm64 ----
    //
    // The flags N, Z, C, and V go in the places of SF, ZF, CF, and OF.
    // After a subtraction, C is 1 when there is no borrow, the opposite
    // of CF on x86-64.

    const a64_conds = [_][]const u8{ "eq", "ne", "hs", "lo", "mi", "pl", "vs", "vc", "hi", "ls", "ge", "lt", "gt", "le", "cs", "cc" };

    fn condA64(m: *Model, st: *const St, name: []const u8) !Lit {
        const g = m.g;
        const fl = st.fl;
        const k = find(&a64_conds, name) orelse return error.BadCond;
        const n = fl[sf];
        const z = fl[zf];
        const c = fl[cf];
        const v = fl[of];
        return switch (k) {
            0 => z,
            1 => sat.not(z),
            2, 14 => c,
            3, 15 => sat.not(c),
            4 => n,
            5 => sat.not(n),
            6 => v,
            7 => sat.not(v),
            8 => try g.and2(c, sat.not(z)),
            9 => sat.not(try g.and2(c, sat.not(z))),
            10 => sat.not(try g.xor2(n, v)),
            11 => try g.xor2(n, v),
            12 => try g.and2(sat.not(z), sat.not(try g.xor2(n, v))),
            13 => try g.or2(z, try g.xor2(n, v)),
        };
    }

    const Branch = struct { target: []const u8, cond: ?Lit };

    /// The target and the condition of an arm64 branch, or null for an
    /// instruction that is no branch.
    fn branchA64(m: *Model, st: *const St, ins: Ins) !?Branch {
        const op = ins.op;
        const o = ins.ops;
        if (eq(op, "b")) return .{ .target = o[0].label, .cond = null };
        if (std.mem.startsWith(u8, op, "b.")) return .{ .target = o[0].label, .cond = try m.condA64(st, op[2..]) };
        if (eq(op, "cbz") or eq(op, "cbnz")) {
            const z = try m.g.isZero(try m.readA(st, o[0]));
            return .{ .target = o[1].label, .cond = if (eq(op, "cbz")) z else sat.not(z) };
        }
        return null;
    }

    /// The value of an arm64 register or immediate: 64 bits for `x`, 32
    /// for `w`.
    fn readA(m: *Model, st: *const St, o: Opnd) ![]const Lit {
        return switch (o) {
            .ax => |r| if (r == 31) m.g.constVec(64, 0) else st.a[r],
            .aw => |r| if (r == 31) m.g.constVec(32, 0) else st.a[r][0..32],
            .imm => |v| try m.immVal(v),
            else => error.BadOperand,
        };
    }

    /// A write of a `w` register clears the high half. A write of the
    /// zero register has no effect.
    fn writeA(m: *Model, st: *St, o: Opnd, v: []const Lit) !void {
        switch (o) {
            .ax => |r| if (r != 31) {
                st.a[r] = v[0..64];
            },
            .aw => |r| if (r != 31) {
                st.a[r] = try m.g.zeroExtend(v[0..32], 64);
            },
            else => return error.BadDest,
        }
    }

    fn keyA(m: *Model, st: *const St, mo: AMem, size: u8) !Key {
        _ = m;
        const d: i64 = switch (mo.off) {
            .n => |n| n,
            .sym => 0,
        };
        const sym: ?[]const u8 = switch (mo.off) {
            .n => null,
            .sym => |s| s,
        };
        if (mo.base == a64_sp) return .{ .base = null, .sym = sym, .disp = st.sp + d, .size = size };
        return .{ .base = st.a[mo.base], .sym = sym, .disp = d, .size = size };
    }

    fn widthA(o: Opnd) usize {
        return if (o == .aw) 32 else 64;
    }

    /// `n + m` or `n - m` of the width of `d`, with the flags of `adds`
    /// and `subs`.
    fn addSubA(m: *Model, st: *St, d: Opnd, n: Opnd, y: Opnd, sub: bool, flags: bool) !void {
        const g = m.g;
        const w = widthA(d);
        const a = (try m.readA(st, n))[0..w];
        var b = (try m.readA(st, y))[0..w];
        if (sub) b = try g.notVec(b);
        const r = try g.add(a, b, if (sub) sat.t else sat.f);
        if (flags) {
            st.fl[sf] = r.v[w - 1];
            st.fl[zf] = try g.isZero(r.v);
            st.fl[cf] = r.carry;
            st.fl[of] = r.over;
        }
        try m.writeA(st, d, r.v);
    }

    fn stepA64(m: *Model, st: *St, ins: Ins) !void {
        const g = m.g;
        const op = ins.op;
        const o = ins.ops;
        if (eq(op, "mov")) {
            try m.writeA(st, o[0], try m.readA(st, o[1]));
        } else if (eq(op, "add") or eq(op, "sub") or eq(op, "adds") or eq(op, "subs")) {
            try m.addSubA(st, o[0], o[1], o[2], op[0] == 's', op.len == 4);
        } else if (eq(op, "cmp") or eq(op, "cmn")) {
            const zr: Opnd = if (o[0] == .aw) .{ .aw = 31 } else .{ .ax = 31 };
            try m.addSubA(st, zr, o[0], o[1], eq(op, "cmp"), true);
        } else if (eq(op, "and") or eq(op, "orr") or eq(op, "eor") or eq(op, "ands") or eq(op, "tst")) {
            const tst = eq(op, "tst");
            const d: Opnd = if (tst) (if (o[0] == .aw) Opnd{ .aw = 31 } else Opnd{ .ax = 31 }) else o[0];
            const x = if (tst) o[0] else o[1];
            const y = if (tst) o[1] else o[2];
            const w = widthA(d);
            const k: sat.Aig.Op2 = if (op[0] == 'o') .@"or" else if (op[0] == 'e') .xor else .@"and";
            const r = try g.bitwise(k, (try m.readA(st, x))[0..w], (try m.readA(st, y))[0..w]);
            if (tst or eq(op, "ands")) {
                st.fl[sf] = r[w - 1];
                st.fl[zf] = try g.isZero(r);
                st.fl[cf] = sat.f;
                st.fl[of] = sat.f;
            }
            try m.writeA(st, d, r);
        } else if (eq(op, "mul")) {
            const w = widthA(o[0]);
            try m.writeA(st, o[0], try g.mulLow((try m.readA(st, o[1]))[0..w], (try m.readA(st, o[2]))[0..w]));
        } else if (eq(op, "cset")) {
            const c = try m.condA64(st, o[1].imm.sym);
            const v = try g.constVec(64, 0);
            v[0] = c;
            try m.writeA(st, o[0], v);
        } else if (eq(op, "csel")) {
            const c = try m.condA64(st, o[3].imm.sym);
            try m.writeA(st, o[0], try g.muxVec(c, try m.readA(st, o[1]), try m.readA(st, o[2])));
        } else if (std.mem.startsWith(u8, op, "ldr") or std.mem.startsWith(u8, op, "str")) {
            // ldr/str: the size of the register; ldrb/strb: 1; ldrh/strh: 2.
            const size: u8 = if (op.len == 4) (if (op[3] == 'b') 1 else 2) else if (o[0] == .aw) 4 else 8;
            const k = try m.keyA(st, o[1].am, size);
            if (op[0] == 'l') {
                try m.writeA(st, o[0], try g.zeroExtend(try m.load(st, k), 64));
            } else {
                try m.store(st, k, try m.readA(st, o[0]));
            }
        } else return error.UnknownInstruction;
    }

    fn undefinedFlags(m: *Model, st: *St) !void {
        for (&st.fl) |*x| x.* = try m.g.input();
    }

    fn setLogicFlags(m: *Model, st: *St, res: []const Lit) !void {
        st.fl[cf] = sat.f;
        st.fl[of] = sat.f;
        try m.setResultFlags(st, res);
    }

    fn setResultFlags(m: *Model, st: *St, res: []const Lit) !void {
        st.fl[sf] = res[res.len - 1];
        st.fl[zf] = try m.g.isZero(res);
        st.fl[pf] = try m.g.parityEven(res[0..8]);
    }

    const AluOp = enum { add, @"or", @"and", sub, xor, cmp, @"test" };

    /// `x op y` with the flags; null for `cmp` and `test`, which write no
    /// result.
    fn alu(m: *Model, st: *St, op: AluOp, x: []const Lit, y: []const Lit) !?[]const Lit {
        const g = m.g;
        switch (op) {
            .add => {
                const s = try g.add(x, y, sat.f);
                st.fl[cf] = s.carry;
                st.fl[of] = s.over;
                try m.setResultFlags(st, s.v);
                return s.v;
            },
            .sub, .cmp => {
                const s = try g.add(x, try g.notVec(y), sat.t);
                st.fl[cf] = sat.not(s.carry);
                st.fl[of] = s.over;
                try m.setResultFlags(st, s.v);
                return if (op == .cmp) null else s.v;
            },
            .@"and", .@"test" => {
                const v = try g.bitwise(.@"and", x, y);
                try m.setLogicFlags(st, v);
                return if (op == .@"test") null else v;
            },
            .@"or" => {
                const v = try g.bitwise(.@"or", x, y);
                try m.setLogicFlags(st, v);
                return v;
            },
            .xor => {
                const v = try g.bitwise(.xor, x, y);
                try m.setLogicFlags(st, v);
                return v;
            },
        }
    }

    fn sizeOf(o: Opnd) u8 {
        return switch (o) {
            .r64 => 8,
            .r32 => 4,
            .r8 => 1,
            .mem => |mo| mo.size,
            .x => 8,
            else => 0,
        };
    }

    /// The value of an operand of `size` bytes.
    fn read(m: *Model, st: *const St, o: Opnd, size: u8) ![]const Lit {
        return switch (o) {
            .r64, .r32, .r8 => |r| st.r[r][0 .. @as(usize, size) * 8],
            .x => |r| st.x[r],
            .mem => |mo| m.load(st, try m.key(st, mo, size)),
            .imm => |v| (try m.immVal(v))[0 .. @as(usize, size) * 8],
            .label => error.LabelOperand,
            .ax, .aw, .am => error.ArmOperand,
        };
    }

    /// Writes a value of `size` bytes to a register or to memory. A
    /// 32-bit register write clears the high half, and an 8-bit one
    /// keeps the other bits.
    fn write(m: *Model, st: *St, o: Opnd, v: []const Lit) !void {
        const g = m.g;
        switch (o) {
            .r64 => |r| st.r[r] = v[0..64],
            .r32 => |r| st.r[r] = try g.zeroExtend(v[0..32], 64),
            .r8 => |r| {
                const nv = try g.vec(64);
                @memcpy(nv[0..8], v[0..8]);
                @memcpy(nv[8..], st.r[r][8..]);
                st.r[r] = nv;
            },
            .x => |r| st.x[r] = v[0..64],
            .mem => |mo| try m.store(st, try m.key(st, mo, mo.size), v),
            else => return error.BadDest,
        }
    }

    fn opSize(ins: Ins) u8 {
        var size: u8 = 0;
        for (ins.ops) |o| {
            const s = sizeOf(o);
            if (s != 0 and size == 0) size = s;
        }
        return if (size == 0) 8 else size;
    }

    /// Runs `code` from instruction `at` on `st` and appends each path to
    /// `out`.
    fn run(m: *Model, code: []const Ins, at0: usize, st0: St, out: *std.ArrayList(Path)) anyerror!void {
        const g = m.g;
        var st = st0;
        var at = at0;
        while (at < code.len) : (at += 1) {
            const ins = code[at];
            if (ins.label != null) continue;
            const op = ins.op;
            const o = ins.ops;
            if (m.rule.arch == .a64) {
                if (try m.branchA64(&st, ins)) |br| {
                    const to = labelIndex(code, br.target);
                    if (br.cond == null) {
                        if (to) |t| {
                            if (t <= at) return error.BackwardBranch;
                            at = t;
                            continue;
                        }
                        try out.append(m.a, .{ .exit = br.target, .st = st });
                        return;
                    }
                    var taken = try st.clone(m.a);
                    taken.cond = try g.and2(st.cond, br.cond.?);
                    st.cond = try g.and2(st.cond, sat.not(br.cond.?));
                    if (to) |t| {
                        if (t <= at) return error.BackwardBranch;
                        try m.run(code, t, taken, out);
                    } else try out.append(m.a, .{ .exit = br.target, .st = taken });
                    continue;
                }
                try m.stepA64(&st, ins);
                continue;
            }
            if (op[0] == 'j') {
                const target = o[0].label;
                const to = labelIndex(code, target);
                if (std.mem.eql(u8, op, "jmp")) {
                    if (to) |t| {
                        if (t <= at) return error.BackwardBranch;
                        at = t;
                        continue;
                    }
                    try out.append(m.a, .{ .exit = target, .st = st });
                    return;
                }
                const c = find(&conds, op[1..]) orelse return error.BadCond;
                const lit = try m.condOf(&st, c);
                var taken = try st.clone(m.a);
                taken.cond = try g.and2(st.cond, lit);
                st.cond = try g.and2(st.cond, sat.not(lit));
                if (to) |t| {
                    if (t <= at) return error.BackwardBranch;
                    try m.run(code, t, taken, out);
                } else try out.append(m.a, .{ .exit = target, .st = taken });
                continue;
            }
            try m.step(&st, ins);
        }
        try out.append(m.a, .{ .exit = "@end", .st = st });
    }

    fn step(m: *Model, st: *St, ins: Ins) !void {
        const g = m.g;
        const op = ins.op;
        const o = ins.ops;
        const size = opSize(ins);
        if (eq(op, "mov")) {
            const v = try m.read(st, o[1], if (o[0] == .r64 and o[1] == .imm) 8 else size);
            // `mov r32, imm` and `mov r32, r32` clear the high half.
            try m.write(st, o[0], v);
        } else if (eq(op, "movzx")) {
            try m.write(st, o[0], try g.zeroExtend(try m.read(st, o[1], 1), 64));
        } else if (eq(op, "movsxd")) {
            try m.write(st, o[0], try g.signExtend(try m.read(st, o[1], 4), 64));
        } else if (eq(op, "lea")) {
            const mo = o[1].mem;
            var v = st.r[mo.base];
            if (mo.base == 4) return error.LeaOfStack;
            if (mo.index) |ix| {
                var scaled = st.r[ix];
                var s = mo.scale;
                while (s > 1) : (s /= 2) scaled = (try g.add(scaled, scaled, sat.f)).v;
                v = (try g.add(v, scaled, sat.f)).v;
            }
            v = (try g.add(v, try m.immVal(mo.disp), sat.f)).v;
            try m.write(st, o[0], v);
        } else if (aluOf(op)) |a| {
            const x = try m.read(st, o[0], size);
            const y = try m.read(st, o[1], size);
            if (try m.alu(st, a, x, y)) |r| try m.write(st, o[0], r);
        } else if (eq(op, "imul")) {
            const x = try m.read(st, o[if (o.len == 3) 1 else 0], 8);
            const y = try m.read(st, o[if (o.len == 3) 2 else 1], 8);
            const r = try g.mulLow(x, y);
            const ov = try g.mulOverflow(x, y);
            st.fl[cf] = ov;
            st.fl[of] = ov;
            st.fl[sf] = try g.input();
            st.fl[zf] = try g.input();
            st.fl[pf] = try g.input();
            try m.write(st, o[0], r);
        } else if (eq(op, "inc") or eq(op, "dec")) {
            const x = try m.read(st, o[0], size);
            const keep = st.fl[cf];
            const one = try g.constVec(@as(usize, size) * 8, 1);
            const r = (try m.alu(st, if (eq(op, "inc")) .add else .sub, x, one)).?;
            st.fl[cf] = keep;
            try m.write(st, o[0], r);
        } else if (eq(op, "neg")) {
            const x = try m.read(st, o[0], 8);
            const r = (try m.alu(st, .sub, try g.constVec(64, 0), x)).?;
            try m.write(st, o[0], r);
        } else if (eq(op, "shl")) {
            const x = try m.read(st, o[0], 8);
            const n: u6 = @intCast(o[1].imm.n);
            if (n == 0) return;
            const r = try g.vec(64);
            for (r, 0..) |*b, i| b.* = if (i < n) sat.f else x[i - n];
            st.fl[cf] = x[64 - @as(usize, n)];
            st.fl[of] = if (n == 1) try g.xor2(r[63], st.fl[cf]) else try g.input();
            try m.setResultFlags(st, r);
            try m.write(st, o[0], r);
        } else if (eq(op, "div")) {
            // `div r32`: edx:eax by the register. With edx 0 and a
            // divisor that is not 0, the quotient and the remainder of
            // the unsigned division of the 64-bit values, which fit in
            // 32 bits.
            const d = st.r[o[0].r32][0..32];
            const x = try g.zeroExtend(st.r[0][0..32], 64);
            const y = try g.zeroExtend(d, 64);
            const qr = try m.udiv(x, y);
            const ok = try g.and2(try g.isZero(st.r[2][0..32]), sat.not(try g.isZero(d)));
            const other = try m.uf("div32-other", &.{ st.r[2][0..32], st.r[0][0..32], d }, 64);
            st.r[0] = try g.zeroExtend(try g.muxVec(ok, qr[0][0..32], other[0..32]), 64);
            st.r[2] = try g.zeroExtend(try g.muxVec(ok, qr[1][0..32], other[32..64]), 64);
            try m.undefinedFlags(st);
        } else if (eq(op, "idiv")) {
            // `idiv r64`: rdx:rax by the register. With rdx the sign of
            // rax (after `cqo`), rax not negative, and a divisor above 0,
            // the unsigned division. Each other input gives the result
            // of a function with no model of those three inputs.
            const d = st.r[o[0].r64];
            const x = st.r[0];
            var sign_ok: Lit = sat.t;
            for (st.r[2]) |b| sign_ok = try g.and2(sign_ok, sat.not(try g.xor2(b, x[63])));
            const pos = try g.and2(sat.not(x[63]), try g.and2(sat.not(d[63]), sat.not(try g.isZero(d))));
            const ok = try g.and2(sign_ok, pos);
            const qr = try m.udiv(x, d);
            const other = try m.uf("idiv-other", &.{ st.r[2], x, d }, 128);
            st.r[0] = try g.muxVec(ok, qr[0], other[0..64]);
            st.r[2] = try g.muxVec(ok, qr[1], other[64..128]);
            try m.undefinedFlags(st);
        } else if (eq(op, "cqo")) {
            const r = try g.vec(64);
            for (r) |*b| b.* = st.r[0][63];
            st.r[2] = r;
        } else if (std.mem.startsWith(u8, op, "set")) {
            const c = find(&conds, op[3..]) orelse return error.BadCond;
            const v = try g.constVec(8, 0);
            v[0] = try m.condOf(st, c);
            try m.write(st, o[0], v);
        } else if (eq(op, "push")) {
            st.sp -= 8;
            try m.store(st, .{ .base = null, .sym = null, .disp = st.sp, .size = 8 }, st.r[o[0].r64]);
        } else if (eq(op, "pop")) {
            const v = try m.load(st, .{ .base = null, .sym = null, .disp = st.sp, .size = 8 });
            st.sp += 8;
            st.r[o[0].r64] = v;
        } else if (eq(op, "movapd") or eq(op, "movq")) {
            try m.write(st, o[0], try m.read(st, o[1], 8));
        } else if (eq(op, "movsd")) {
            try m.write(st, o[0], try m.read(st, o[1], 8));
        } else if (eq(op, "addsd") or eq(op, "subsd") or eq(op, "mulsd") or eq(op, "divsd")) {
            const x = try m.read(st, o[0], 8);
            const y = try m.read(st, o[1], 8);
            try m.write(st, o[0], try m.uf(op, &.{ x, y }, 64));
        } else if (eq(op, "cvtsi2sd")) {
            try m.write(st, o[0], try m.uf(op, &.{try m.read(st, o[1], 8)}, 64));
        } else if (eq(op, "ucomisd")) {
            const r = try m.uf(op, &.{ try m.read(st, o[0], 8), try m.read(st, o[1], 8) }, 3);
            st.fl[zf] = r[0];
            st.fl[pf] = r[1];
            st.fl[cf] = r[2];
            st.fl[of] = sat.f;
            st.fl[sf] = sat.f;
        } else {
            std.debug.print("line {d}: no model of {s}\n", .{ ins.line, op });
            return error.NoModel;
        }
    }
};

fn eq(x: []const u8, y: []const u8) bool {
    return std.mem.eql(u8, x, y);
}

fn aluOf(op: []const u8) ?Model.AluOp {
    return std.meta.stringToEnum(Model.AluOp, op);
}

fn labelIndex(code: []const Ins, name: []const u8) ?usize {
    for (code, 0..) |ins, i| if (ins.label) |l| if (eq(l, name)) return i;
    return null;
}

/// The literal that is true when the live state of `p` and `q` differs.
fn diffOf(m: *Model, lv: Live, p: *const Path, q: *const Path) !Lit {
    const g = m.g;
    if (p.st.sp != q.st.sp) return sat.t;
    var d: Lit = sat.f;
    for (0..31) |r| if (lv.a & (@as(u32, 1) << @intCast(r)) != 0) {
        d = try g.or2(d, sat.not(try g.eqVec(p.st.a[r], q.st.a[r])));
    };
    for (0..16) |r| if (lv.regs & (@as(u16, 1) << @intCast(r)) != 0 and r != 4) {
        d = try g.or2(d, sat.not(try g.eqVec(p.st.r[r], q.st.r[r])));
    };
    for (0..16) |r| if (lv.x & (@as(u16, 1) << @intCast(r)) != 0) {
        d = try g.or2(d, sat.not(try g.eqVec(p.st.x[r], q.st.x[r])));
    };
    for (0..5) |k| if (lv.flags & (@as(u8, 1) << @intCast(k)) != 0) {
        d = try g.or2(d, try g.xor2(p.st.fl[k], q.st.fl[k]));
    };
    if (lv.mem) d = try g.or2(d, try memDiff(m, p, q));
    return d;
}

fn overlaps(st: *const St) bool {
    const s = st.stores.items;
    for (s, 0..) |x, i| for (s[i + 1 ..]) |y| {
        if (!x.key.same(y.key) and !x.key.disjoint(y.key)) return true;
    };
    return false;
}

/// The places of the stores of `st` that are live at an exit: each
/// place at or above the entry value of `rsp`.
fn liveStore(st: *const St, s: Store) bool {
    _ = st;
    return s.key.base != null or s.key.disp >= 0;
}

fn finalOf(m: *Model, st: *const St, k: Key) ![]const Lit {
    var i = st.stores.items.len;
    while (i > 0) {
        i -= 1;
        if (st.stores.items[i].key.same(k)) return st.stores.items[i].val;
    }
    return m.placeInput(k);
}

fn memDiff(m: *Model, p: *const Path, q: *const Path) !Lit {
    const g = m.g;
    var d: Lit = sat.f;
    if (overlaps(&p.st) or overlaps(&q.st)) {
        // The same list of stores, in the same order.
        var ps: std.ArrayList(Store) = .empty;
        var qs: std.ArrayList(Store) = .empty;
        for (p.st.stores.items) |s| if (liveStore(&p.st, s)) try ps.append(m.a, s);
        for (q.st.stores.items) |s| if (liveStore(&q.st, s)) try qs.append(m.a, s);
        if (ps.items.len != qs.items.len) return sat.t;
        for (ps.items, qs.items) |x, y| {
            if (!x.key.same(y.key)) return sat.t;
            d = try g.or2(d, sat.not(try g.eqVec(x.val, y.val)));
        }
        return d;
    }
    for ([_]*const Path{ p, q }) |side| for (side.st.stores.items) |s| {
        if (!liveStore(&side.st, s)) continue;
        const x = try finalOf(m, &p.st, s.key);
        const y = try finalOf(m, &q.st, s.key);
        d = try g.or2(d, sat.not(try g.eqVec(x, y)));
    };
    return d;
}

const Outcome = struct {
    proved: bool,
    why: []const u8,
    nodes: usize,
    paths: [2]usize,
    conflicts: u64,
};

const Miter = struct { g: *Aig, bad: Lit, init: St, paths: [2]usize };

/// The graph of the reference and the candidate of `r`, and the literal
/// that is true for an input on which they differ.
fn miter(a: Allocator, r: *const Rule) !Miter {
    const g = try a.create(Aig);
    g.* = try Aig.init(a);
    var init: St = .{ .r = undefined, .x = undefined, .a = undefined, .fl = undefined };
    // A rule reads only the registers of its arch: one shared input
    // for each register of the other arch.
    const none = try g.inputVec(64);
    for (&init.r) |*v| v.* = if (r.arch == .x64) try g.inputVec(64) else none;
    for (&init.a) |*v| v.* = if (r.arch == .a64) try g.inputVec(64) else none;
    for (&init.x) |*v| v.* = if (r.arch == .x64) try g.inputVec(64) else none;
    for (&init.fl) |*v| v.* = try g.input();
    var m: Model = .{ .a = a, .g = g, .init = init, .rule = r };
    var ps: std.ArrayList(Path) = .empty;
    var qs: std.ArrayList(Path) = .empty;
    try m.run(r.ref, 0, try init.clone(a), &ps);
    try m.run(r.cand, 0, try init.clone(a), &qs);
    var bad: Lit = sat.f;
    for (ps.items) |*p| for (qs.items) |*q| {
        const both = try g.and2(p.st.cond, q.st.cond);
        if (both == sat.f) continue;
        if (!eq(p.exit, q.exit)) {
            bad = try g.or2(bad, both);
            continue;
        }
        const lv = r.live.get(p.exit) orelse Live{};
        bad = try g.or2(bad, try g.and2(both, try diffOf(&m, lv, p, q)));
    };
    // An input that breaks a fact of a function with no model is no input.
    bad = try g.and2(bad, try m.axioms());
    return .{ .g = g, .bad = bad, .init = init, .paths = .{ ps.items.len, qs.items.len } };
}

/// Random input words for round `round` of a simulation.
fn fillWords(rnd: std.Random, words: []u64, round: usize) void {
    for (words) |*w| w.* = switch (round % 4) {
        0 => rnd.int(u64),
        1 => rnd.int(u64) & rnd.int(u64),
        2 => rnd.int(u64) | rnd.int(u64),
        else => if (rnd.boolean()) 0 else ~@as(u64, 0),
    };
}

/// The count of the inputs of `rounds` times 64 random inputs on which
/// the candidate of `r` differs from the reference.
fn wrongCount(a: Allocator, r: *const Rule, rounds: usize) !u64 {
    const mt = try miter(a, r);
    if (mt.bad == sat.f) return 0;
    var prng = std.Random.DefaultPrng.init(0x2478);
    const words = try a.alloc(u64, mt.g.inputs.items.len);
    var n: u64 = 0;
    for (0..rounds) |round| {
        fillWords(prng.random(), words, round);
        const vals = try mt.g.simulate(a, words);
        n += @popCount(Aig.litVal(vals, mt.bad));
    }
    return n;
}

fn prove(a: Allocator, r: *const Rule) !Outcome {
    const mt = try miter(a, r);
    const g = mt.g;
    const bad = mt.bad;
    const init = mt.init;
    var out: Outcome = .{ .proved = false, .why = "", .nodes = g.nodes.items.len, .paths = mt.paths, .conflicts = 0 };
    if (bad == sat.f) {
        out.proved = true;
        out.why = "the graph folds the difference to false";
        return out;
    }
    // A random simulation first.
    var prng = std.Random.DefaultPrng.init(0x2478);
    const rnd = prng.random();
    const words = try a.alloc(u64, g.inputs.items.len);
    for (0..128) |round| {
        fillWords(rnd, words, round);
        const vals = try g.simulate(a, words);
        if (Aig.litVal(vals, bad) != 0) {
            out.why = "a random input differs";
            return out;
        }
    }
    const model = try a.alloc(bool, g.inputs.items.len);
    const res = try sat.satisfiable(a, g, bad, model);
    switch (res) {
        .unsat => {
            out.proved = true;
            out.why = "UNSAT";
        },
        .sat => {
            var text: std.ArrayList(u8) = .empty;
            try text.appendSlice(a, "SAT: a counterexample:");
            for (0..16) |ri| {
                var v: u64 = 0;
                for (init.r[ri], 0..) |b, i| if (model[(b >> 1) - 1]) {
                    v |= @as(u64, 1) << @intCast(i);
                };
                if (v != 0) try text.print(a, " {s}=0x{x}", .{ regs64[ri], v });
            }
            out.why = text.items;
        },
        .unknown => out.why = "the solver stopped at its limit",
    }
    return out;
}

// ---- The test on the CPU ----

const Hw = extern struct {
    r: [16]u64,
    flags: u64,
    exit: u64,
    x: [16]u64,
};

const flag_bits = [5]u64{ 1 << 0, 1 << 2, 1 << 6, 1 << 7, 1 << 11 };

fn reg(r: u4) x64.Reg {
    return @fromBackingInt(r);
}

fn xreg(r: u4) x64.Xmm {
    return @fromBackingInt(r);
}

fn condOf(c: u4) x64.Cond {
    return @fromBackingInt(c);
}

fn concrete(v: Val, syms: *const std.StringHashMapUnmanaged(i64)) i64 {
    return switch (v) {
        .n => |n| n,
        .sym => |s| syms.get(s).?,
    };
}

fn memOf(mo: MemOp, syms: *const std.StringHashMapUnmanaged(i64)) x64.Mem {
    return .{ .base = reg(mo.base), .disp = @intCast(concrete(mo.disp, syms)) };
}

fn emitIns(s: *x64.Asm, ins: Ins, labels: *std.StringHashMapUnmanaged(x64.Label), syms: *const std.StringHashMapUnmanaged(i64)) !void {
    const op = ins.op;
    const o = ins.ops;
    if (ins.label) |l| {
        s.bind(labels.get(l).?);
        return;
    }
    if (op[0] == 'j') {
        const l = labels.get(o[0].label).?;
        if (eq(op, "jmp")) return s.jmp(l);
        return s.jcc(condOf(find(&conds, op[1..]).?), l);
    }
    if (eq(op, "mov")) {
        switch (o[0]) {
            .r64 => |d| switch (o[1]) {
                .r64 => |x| return s.movRR(reg(d), reg(x)),
                .mem => |mo| return s.movRM(reg(d), memOf(mo, syms)),
                else => {},
            },
            .r32 => |d| switch (o[1]) {
                .r32 => |x| return s.movRR32(reg(d), reg(x)),
                .mem => |mo| return s.movRM32(reg(d), memOf(mo, syms)),
                .imm => |v| return s.movRI32(reg(d), @intCast(concrete(v, syms))),
                else => {},
            },
            .mem => |mo| switch (o[1]) {
                .r64 => |x| return s.movMR(memOf(mo, syms), reg(x)),
                .r32 => |x| return s.movMR32(memOf(mo, syms), reg(x)),
                .r8 => |x| return s.movMR8(memOf(mo, syms), reg(x)),
                .imm => |v| return switch (mo.size) {
                    8 => s.movMI(memOf(mo, syms), @intCast(concrete(v, syms))),
                    4 => s.movMI32(memOf(mo, syms), @intCast(concrete(v, syms))),
                    else => s.movMI8(memOf(mo, syms), @intCast(concrete(v, syms))),
                },
                else => {},
            },
            else => {},
        }
    } else if (eq(op, "movzx")) {
        switch (o[1]) {
            .r8 => |x| return s.movzxRR8(reg(o[0].r32), reg(x)),
            .mem => |mo| return s.movzxRM8(reg(o[0].r32), memOf(mo, syms)),
            else => {},
        }
    } else if (eq(op, "movsxd")) {
        return s.movsxdRM(reg(o[0].r64), memOf(o[1].mem, syms));
    } else if (eq(op, "lea")) {
        if (o[1].mem.index == null) return s.lea(reg(o[0].r64), memOf(o[1].mem, syms));
    } else if (aluOf(op)) |al| {
        if (al == .@"test") {
            switch (o[0]) {
                .r32 => |d| return s.testRR32(reg(d), reg(o[1].r32)),
                .mem => |mo| return s.testMI8(memOf(mo, syms), @intCast(concrete(o[1].imm, syms))),
                else => {},
            }
        } else {
            const k: x64.Alu = switch (al) {
                .add => .add,
                .@"or" => .@"or",
                .@"and" => .@"and",
                .sub => .sub,
                .xor => .xor,
                .cmp => .cmp,
                .@"test" => unreachable,
            };
            switch (o[0]) {
                .r64 => |d| switch (o[1]) {
                    .r64 => |x| return s.aluRR(k, reg(d), reg(x)),
                    .mem => |mo| return s.aluRM(k, reg(d), memOf(mo, syms)),
                    .imm => |v| return s.aluRI(k, reg(d), @intCast(concrete(v, syms))),
                    else => {},
                },
                .r32 => |d| switch (o[1]) {
                    .mem => |mo| return s.aluRM32(k, reg(d), memOf(mo, syms)),
                    .imm => |v| return s.aluRI32(k, reg(d), @intCast(concrete(v, syms))),
                    else => {},
                },
                .mem => |mo| {
                    const v: i32 = @intCast(concrete(o[1].imm, syms));
                    return switch (mo.size) {
                        8 => s.aluMI(k, memOf(mo, syms), v),
                        4 => s.aluMI32(k, memOf(mo, syms), v),
                        else => if (k == .cmp) s.cmpMI8(memOf(mo, syms), @intCast(v)) else error.NoForm,
                    };
                },
                else => {},
            }
        }
    } else if (eq(op, "imul")) {
        if (o.len == 3) return s.imulRRI(reg(o[0].r64), reg(o[1].r64), @intCast(concrete(o[2].imm, syms)));
        switch (o[1]) {
            .r64 => |x| return s.imulRR(reg(o[0].r64), reg(x)),
            .mem => |mo| return s.imulRM(reg(o[0].r64), memOf(mo, syms)),
            else => {},
        }
    } else if (eq(op, "inc")) {
        return s.incM(memOf(o[0].mem, syms));
    } else if (eq(op, "dec")) {
        return s.decM(memOf(o[0].mem, syms));
    } else if (eq(op, "neg")) {
        return s.neg(reg(o[0].r64));
    } else if (eq(op, "cqo")) {
        return s.cqo();
    } else if (eq(op, "idiv")) {
        return s.idiv(reg(o[0].r64));
    } else if (eq(op, "div")) {
        if (@hasDecl(x64.Asm, "divR32")) return s.divR32(reg(o[0].r32));
    } else if (std.mem.startsWith(u8, op, "set")) {
        return s.setcc(condOf(find(&conds, op[3..]).?), reg(o[0].r8));
    } else if (eq(op, "push")) {
        return s.push(reg(o[0].r64));
    } else if (eq(op, "pop")) {
        return s.pop(reg(o[0].r64));
    } else if (eq(op, "movapd")) {
        return s.movapd(xreg(o[0].x), xreg(o[1].x));
    } else if (eq(op, "addsd") or eq(op, "subsd") or eq(op, "mulsd") or eq(op, "divsd")) {
        const k: x64.Asm.Sse = if (eq(op, "addsd")) .addsd else if (eq(op, "subsd")) .subsd else if (eq(op, "mulsd")) .mulsd else .divsd;
        return s.sse(k, xreg(o[0].x), xreg(o[1].x));
    } else if (eq(op, "ucomisd")) {
        return s.ucomisd(xreg(o[0].x), xreg(o[1].x));
    } else if (eq(op, "cvtsi2sd")) {
        return s.cvtsi2sd(xreg(o[0].x), reg(o[1].r64));
    } else if (eq(op, "shl")) {
        if (@hasDecl(x64.Asm, "shlRI")) return s.shlRI(reg(o[0].r64), @intCast(o[1].imm.n));
    }
    return error.NoForm;
}

/// The exits of `code`: each label that it jumps to and does not
/// define, and `@end`.
fn exitsOf(a: Allocator, code: []const Ins, out: *std.ArrayList([]const u8)) !void {
    for (code) |ins| {
        if (ins.label != null or ins.op.len == 0 or ins.op[0] != 'j') continue;
        const l = ins.ops[0].label;
        if (labelIndex(code, l) != null) continue;
        for (out.items) |x| {
            if (eq(x, l)) break;
        } else try out.append(a, l);
    }
}

const HwFn = *const fn (*Hw) callconv(.c) void;

fn build(a: Allocator, region: *tcl.jit.parts.mem.Region, code: []const Ins, exits: []const []const u8, syms: *const std.StringHashMapUnmanaged(i64)) !HwFn {
    var s = x64.Asm.init(a);
    try s.reserveFor(code.len + 200, code.len + exits.len + 4);
    const saved = [_]x64.Reg{ .rbp, .rbx, .r12, .r13, .r14, .r15 };
    for (saved) |r| try s.push(r);
    try s.push(.rdi);
    try s.movRM(.rax, .{ .base = .rdi, .disp = 128 });
    try s.push(.rax);
    try s.raw(&.{0x9D}); // popfq
    for (0..16) |k| try s.insM(0xF2, false, &.{ 0x0F, 0x10 }, @intCast(k), .{ .base = .rdi, .disp = @intCast(144 + 8 * k) });
    for (0..16) |k| {
        if (k == 4 or k == 7) continue;
        try s.movRM(reg(@intCast(k)), .{ .base = .rdi, .disp = @intCast(8 * k) });
    }
    try s.movRM(.rdi, .{ .base = .rdi, .disp = 56 });
    var labels: std.StringHashMapUnmanaged(x64.Label) = .empty;
    for (code) |ins| if (ins.label) |l| try labels.put(a, l, try s.newLabel());
    for (exits) |l| if (!labels.contains(l)) try labels.put(a, l, try s.newLabel());
    for (code) |ins| emitIns(&s, ins, &labels, syms) catch |e| {
        std.debug.print("line {d}: no form for {s}\n", .{ ins.line, ins.op });
        return e;
    };
    try s.jmp(labels.get("@end").?);
    for (exits, 0..) |l, k| {
        if (labelIndex(code, l) != null) continue;
        s.bind(labels.get(l).?);
        try s.push(.rax);
        try s.raw(&.{0x9C}); // pushfq
        try s.movRM(.rax, .{ .base = .rsp, .disp = 16 });
        for (0..16) |r| {
            if (r == 0 or r == 4) continue;
            try s.movMR(.{ .base = .rax, .disp = @intCast(8 * r) }, reg(@intCast(r)));
        }
        for (0..16) |x| try s.insM(0xF2, false, &.{ 0x0F, 0x11 }, @intCast(x), .{ .base = .rax, .disp = @intCast(144 + 8 * x) });
        try s.pop(.rcx);
        try s.movMR(.{ .base = .rax, .disp = 128 }, .rcx);
        try s.pop(.rcx);
        try s.movMR(.{ .base = .rax, .disp = 0 }, .rcx);
        try s.movMI(.{ .base = .rax, .disp = 136 }, @intCast(k));
        try s.pop(.rdi);
        var i = saved.len;
        while (i > 0) {
            i -= 1;
            try s.pop(saved[i]);
        }
        try s.ret();
    }
    try s.finish();
    const placed = region.append(s.bytes()) orelse return error.NoRegion;
    return @ptrCast(placed.ptr);
}

/// The registers that are the base of an address in `code`, and true
/// when the code writes one of them.
fn bases(code: []const Ins) struct { u16, bool } {
    var b: u16 = 0;
    for (code) |ins| for (ins.ops) |o| if (o == .mem) {
        b |= @as(u16, 1) << o.mem.base;
    };
    var written = false;
    for (code) |ins| if (ins.ops.len > 0 and ins.label == null) switch (ins.ops[0]) {
        .r64, .r32, .r8 => |r| if (b & (@as(u16, 1) << r) != 0 and !eq(ins.op, "cmp") and !eq(ins.op, "test") and !eq(ins.op, "push")) {
            written = true;
        },
        else => {},
    };
    return .{ b, written };
}

fn edgeValue(rnd: std.Random) u64 {
    const edges = [_]u64{ 0, 1, 2, 0x7fffffffffffffff, 0x8000000000000000, 0xffffffffffffffff, 0xfffffffffffffffe, 0x7fffffff, 0x80000000, 0xffffffff, 0x100000000 };
    return switch (rnd.uintLessThan(u8, 4)) {
        0 => edges[rnd.uintLessThan(usize, edges.len)],
        1 => rnd.int(u64) >> @intCast(rnd.uintLessThan(u8, 64)),
        2 => @bitCast(@as(i64, rnd.int(i8))),
        else => rnd.int(u64),
    };
}

/// Runs both sequences on `n` random inputs. The count of runs, or an
/// error text.
const HwResult = union(enum) { ran: usize, skipped: []const u8, differs: []const u8 };

fn hwTest(a: Allocator, region: *tcl.jit.parts.mem.Region, r: *const Rule, n: usize) !HwResult {
    if (r.arch == .a64) return .{ .skipped = "arm64 code: run the CPU test on an arm64 host" };
    const br = bases(r.ref);
    const bc = bases(r.cand);
    if (br[1] or bc[1]) return .{ .skipped = "the code writes the base of an address" };
    const base_regs = br[0] | bc[0];
    var exits: std.ArrayList([]const u8) = .empty;
    try exitsOf(a, r.ref, &exits);
    try exitsOf(a, r.cand, &exits);
    for (exits.items) |x| {
        if (eq(x, "@end")) break;
    } else try exits.append(a, "@end");
    var prng = std.Random.DefaultPrng.init(0x2478);
    const rnd = prng.random();
    var syms: std.StringHashMapUnmanaged(i64) = .empty;
    const mem_a = try a.alignedAlloc(u8, .@"64", 8192);
    const mem_b = try a.alignedAlloc(u8, .@"64", 8192);
    var it = r.syms.iterator();
    var fns_cache: ?[2]HwFn = null;
    var runs: usize = 0;
    // A new pair of functions for each set of symbol values: 8 sets.
    for (0..n) |i| {
        if (i % (n / 8 + 1) == 0) {
            var disp_n: usize = 0;
            it = r.syms.iterator();
            while (it.next()) |e| {
                const v: i64 = switch (e.value_ptr.*) {
                    .disp => blk: {
                        // Distinct symbols get distinct places.
                        disp_n += 1;
                        break :blk @as(i64, @intCast((disp_n * 8 + rnd.uintLessThan(usize, 4) * 64) % 1024));
                    },
                    .imm => switch (rnd.uintLessThan(u8, 3)) {
                        0 => rnd.intRangeAtMost(i64, 0, 16),
                        1 => @as(i32, @bitCast(@as(u32, @truncate(edgeValue(rnd))))),
                        else => rnd.int(i32),
                    },
                };
                try syms.put(a, e.key_ptr.*, v);
            }
            fns_cache = .{ try build(a, region, r.ref, exits.items, &syms), try build(a, region, r.cand, exits.items, &syms) };
        }
        const fns = fns_cache.?;
        var in: Hw = undefined;
        for (&in.r) |*v| v.* = edgeValue(rnd);
        for (&in.x) |*v| v.* = edgeValue(rnd);
        in.flags = 2;
        for (flag_bits) |b| if (rnd.boolean()) {
            in.flags |= b;
        };
        rnd.bytes(mem_a);
        @memcpy(mem_b, mem_a);
        var p = in;
        var q = in;
        for (0..16) |k| if (base_regs & (@as(u16, 1) << @intCast(k)) != 0) {
            p.r[k] = @intFromPtr(mem_a.ptr) + 2048;
            q.r[k] = @intFromPtr(mem_b.ptr) + 2048;
        };
        fns[0](&p);
        fns[1](&q);
        runs += 1;
        const differs = blk: {
            if (p.exit != q.exit) break :blk true;
            const lv = r.live.get(exits.items[p.exit]) orelse Live{};
            for (0..16) |k| if (lv.regs & (@as(u16, 1) << @intCast(k)) != 0 and k != 4) {
                const pv = if (base_regs & (@as(u16, 1) << @intCast(k)) != 0) p.r[k] -% @intFromPtr(mem_a.ptr) else p.r[k];
                const qv = if (base_regs & (@as(u16, 1) << @intCast(k)) != 0) q.r[k] -% @intFromPtr(mem_b.ptr) else q.r[k];
                if (pv != qv) break :blk true;
            };
            for (0..16) |k| if (lv.x & (@as(u16, 1) << @intCast(k)) != 0 and p.x[k] != q.x[k]) break :blk true;
            for (flag_bits, 0..) |b, k| if (lv.flags & (@as(u8, 1) << @intCast(k)) != 0 and (p.flags & b) != (q.flags & b)) break :blk true;
            if (lv.mem and !std.mem.eql(u8, mem_a, mem_b)) break :blk true;
            break :blk false;
        };
        if (differs) {
            return .{ .differs = try std.fmt.allocPrint(a, "run {d}: exits {s} and {s}", .{ i, exits.items[p.exit], exits.items[q.exit] }) };
        }
    }
    return .{ .ran = runs };
}

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(a);
    if (args.len < 2) {
        std.debug.print("usage: jit-prove RULES [--rule NAME] [--hw N] [--log FILE]\n", .{});
        return;
    }
    var only: ?[]const u8 = null;
    var hw_n: usize = 20_000;
    var log_path: ?[]const u8 = null;
    var search_name: ?[]const u8 = null;
    var iters: usize = 20_000;
    var max_len: usize = 8;
    var seed: u64 = 1;
    var k: usize = 2;
    while (k + 1 < args.len) : (k += 2) {
        if (eq(args[k], "--rule")) only = args[k + 1];
        if (eq(args[k], "--hw")) hw_n = try std.fmt.parseInt(usize, args[k + 1], 10);
        if (eq(args[k], "--log")) log_path = args[k + 1];
        if (eq(args[k], "--search")) search_name = args[k + 1];
        if (eq(args[k], "--iters")) iters = try std.fmt.parseInt(usize, args[k + 1], 10);
        if (eq(args[k], "--len")) max_len = try std.fmt.parseInt(usize, args[k + 1], 10);
        if (eq(args[k], "--seed")) seed = try std.fmt.parseInt(u64, args[k + 1], 10);
    }
    const text = try std.Io.Dir.cwd().readFileAlloc(io, args[1], a, .limited(1 << 24));
    const rules = try parseRules(a, text);
    if (search_name) |name| {
        for (rules) |*r| if (eq(r.name, name)) {
            distinct = .empty;
            for (r.distinct.items) |w| try distinct.put(a, w, {});
            return search(a, r, iters, max_len, seed);
        };
        std.debug.print("no rule {s}\n", .{name});
        std.process.exit(1);
    }
    var region = tcl.jit.parts.mem.Region.init(64 << 20) orelse return error.NoRegion;
    var log: std.ArrayList(u8) = .empty;
    var failed: usize = 0;
    for (rules) |*r| {
        if (only) |o| if (!eq(o, r.name)) continue;
        var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        defer arena.deinit();
        const ra = arena.allocator();
        distinct = .empty;
        for (r.distinct.items) |w| try distinct.put(a, w, {});
        const out = prove(ra, r) catch |e| {
            try log.print(a, "{s}: FAIL: the model: {t}\n", .{ r.name, e });
            failed += 1;
            continue;
        };
        try log.print(a, "{s}: {s}: {s}; {d} nodes, paths {d} and {d}", .{ r.name, if (out.proved) "PROVED" else "NOT PROVED", out.why, out.nodes, out.paths[0], out.paths[1] });
        var ok = out.proved;
        if (hw_n > 0 and builtin.cpu.arch == .x86_64) {
            const hw: HwResult = hwTest(ra, &region, r, hw_n) catch |e| .{ .differs = @errorName(e) };
            switch (hw) {
                .ran => |n| try log.print(a, "; CPU: {d} runs equal", .{n}),
                .skipped => |why| try log.print(a, "; CPU: not run: {s}", .{why}),
                .differs => |why| {
                    ok = false;
                    try log.print(a, "; CPU: differs: {s}", .{why});
                },
            }
        }
        if (r.must_fail) {
            try log.print(a, "; {s}\n", .{if (out.proved) "FAIL: the rule must not prove" else "fails as it must"});
            if (out.proved) failed += 1;
        } else {
            try log.print(a, "{s}\n", .{if (ok) "" else "; FAIL"});
            if (!ok) failed += 1;
        }
    }
    try log.print(a, "rules: {d}, failed: {d}\n", .{ if (only == null) rules.len else 1, failed });
    std.debug.print("{s}", .{log.items});
    if (log_path) |p| try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = p, .data = log.items });
    if (failed > 0) std.process.exit(1);
}

test {
    _ = sat;
}

// ---- The search ----

/// A cost of an instruction for the search: about the cycles of its
/// micro-operations and of its latency on a core of x86-64 of the last
/// ten years, with a load as 4 cycles. A table, not a measure:
/// `measure` times the best candidates on the CPU.
fn perfCost(ins: Ins) u32 {
    if (ins.label != null) return 0;
    const op = ins.op;
    var mem_ops: u32 = 0;
    for (ins.ops) |o| if (o == .mem) {
        mem_ops += 1;
    };
    const writes_mem = ins.ops.len > 0 and ins.ops[0] == .mem;
    var c: u32 = if (eq(op, "mov") or eq(op, "movzx") or eq(op, "movsxd")) 1 else if (eq(op, "imul")) 4 else if (eq(op, "div")) 30 else if (eq(op, "idiv")) 60 else if (eq(op, "push") or eq(op, "pop")) 3 else 2;
    if (mem_ops > 0) c += if (writes_mem) (if (eq(op, "mov")) @as(u32, 2) else 6) else 4;
    return c;
}

fn progCost(code: []const Ins) u32 {
    var c: u32 = 0;
    for (code) |ins| c += perfCost(ins);
    return c;
}

const Pool = struct {
    regs: std.ArrayList(u4) = .empty,
    imms: std.ArrayList(Val) = .empty,
    mems: std.ArrayList(MemOp) = .empty,
    labels: std.ArrayList([]const u8) = .empty,

    fn addReg(p: *Pool, a: Allocator, r: u4) !void {
        if (r == 4) return;
        for (p.regs.items) |x| if (x == r) return;
        try p.regs.append(a, r);
    }
};

fn poolOf(a: Allocator, code: []const Ins) !Pool {
    var p: Pool = .{};
    try p.addReg(a, 0);
    try p.addReg(a, 1);
    // Small constants and the sizes of the layout.
    for ([_]i64{ 0, 1, -1, 2, 3, 4, 8, 16, 24, 32, 40 }) |v| try p.imms.append(a, .{ .n = v });
    for (code) |ins| for (ins.ops) |o| switch (o) {
        .r64, .r32, .r8 => |r| try p.addReg(a, r),
        .imm => |v| try p.imms.append(a, v),
        .mem => |m| try p.mems.append(a, m),
        .label => |l| if (labelIndex(code, l) == null) {
            for (p.labels.items) |x| {
                if (eq(x, l)) break;
            } else try p.labels.append(a, l);
        },
        else => {},
    };
    return p;
}

fn randomIns(a: Allocator, rnd: std.Random, p: *const Pool) !Ins {
    const R = struct {
        fn reg(r: std.Random, pl: *const Pool) Opnd {
            return .{ .r64 = pl.regs.items[r.uintLessThan(usize, pl.regs.items.len)] };
        }
    };
    const alus = [_][]const u8{ "add", "sub", "and", "or", "xor", "cmp" };
    var ops: std.ArrayList(Opnd) = .empty;
    var op: []const u8 = "mov";
    const kind = rnd.uintLessThan(u8, 10);
    switch (kind) {
        0 => {
            try ops.append(a, R.reg(rnd, p));
            try ops.append(a, R.reg(rnd, p));
        },
        1, 2 => {
            op = alus[rnd.uintLessThan(usize, alus.len)];
            try ops.append(a, R.reg(rnd, p));
            try ops.append(a, R.reg(rnd, p));
        },
        3 => {
            op = alus[rnd.uintLessThan(usize, alus.len)];
            try ops.append(a, R.reg(rnd, p));
            try ops.append(a, .{ .imm = p.imms.items[rnd.uintLessThan(usize, p.imms.items.len)] });
        },
        4 => if (p.mems.items.len > 0) {
            var m = p.mems.items[rnd.uintLessThan(usize, p.mems.items.len)];
            m.size = 8;
            if (rnd.boolean()) {
                try ops.append(a, R.reg(rnd, p));
                try ops.append(a, .{ .mem = m });
            } else {
                op = alus[rnd.uintLessThan(usize, alus.len)];
                try ops.append(a, .{ .mem = m });
                try ops.append(a, .{ .imm = p.imms.items[rnd.uintLessThan(usize, p.imms.items.len)] });
            }
        } else return randomIns(a, rnd, p),
        5 => {
            op = "imul";
            try ops.append(a, R.reg(rnd, p));
            try ops.append(a, R.reg(rnd, p));
            if (rnd.boolean()) {
                const v = p.imms.items[rnd.uintLessThan(usize, p.imms.items.len)];
                try ops.append(a, .{ .imm = v });
            }
        },
        6 => {
            op = "neg";
            try ops.append(a, R.reg(rnd, p));
        },
        else => if (p.labels.items.len > 0) {
            op = if (kind == 9) "jmp" else try std.fmt.allocPrint(a, "j{s}", .{conds[rnd.uintLessThan(usize, conds.len)]});
            try ops.append(a, .{ .label = p.labels.items[rnd.uintLessThan(usize, p.labels.items.len)] });
        } else return randomIns(a, rnd, p),
    }
    return .{ .op = op, .ops = try ops.toOwnedSlice(a), .line = 0 };
}

/// One random change of `code`: drop, add, replace, or swap
/// instructions, or change one operand.
fn mutate(a: Allocator, rnd: std.Random, code: []const Ins, p: *const Pool, max_len: usize) ![]Ins {
    var out: std.ArrayList(Ins) = .empty;
    try out.appendSlice(a, code);
    const n = out.items.len;
    switch (rnd.uintLessThan(u8, 5)) {
        0 => if (n > 0) {
            _ = out.orderedRemove(rnd.uintLessThan(usize, n));
        },
        1 => if (n < max_len) try out.insert(a, rnd.uintLessThan(usize, n + 1), try randomIns(a, rnd, p)),
        2 => if (n > 0) {
            out.items[rnd.uintLessThan(usize, n)] = try randomIns(a, rnd, p);
        },
        3 => if (n > 1) {
            const k = rnd.uintLessThan(usize, n - 1);
            std.mem.swap(Ins, &out.items[k], &out.items[k + 1]);
        },
        else => if (n > 0) {
            const k = rnd.uintLessThan(usize, n);
            var ins = out.items[k];
            if (ins.ops.len == 0) return out.items;
            const ops = try a.dupe(Opnd, ins.ops);
            const j = rnd.uintLessThan(usize, ops.len);
            switch (ops[j]) {
                .r64 => ops[j] = .{ .r64 = p.regs.items[rnd.uintLessThan(usize, p.regs.items.len)] },
                .imm => ops[j] = .{ .imm = p.imms.items[rnd.uintLessThan(usize, p.imms.items.len)] },
                .label => if (p.labels.items.len > 0) {
                    ops[j] = .{ .label = p.labels.items[rnd.uintLessThan(usize, p.labels.items.len)] };
                },
                else => {},
            }
            ins.ops = ops;
            out.items[k] = ins;
        },
    }
    return out.items;
}

fn writeCode(a: Allocator, out: *std.ArrayList(u8), code: []const Ins) !void {
    for (code) |ins| {
        if (ins.label) |l| {
            try out.print(a, "{s}:\n", .{l});
            continue;
        }
        try out.print(a, "  {s}", .{ins.op});
        for (ins.ops, 0..) |o, k| {
            try out.appendSlice(a, if (k == 0) " " else ", ");
            switch (o) {
                .ax, .aw, .am => return error.ArmSearch,
                .r64 => |r| try out.appendSlice(a, regs64[r]),
                .r32 => |r| try out.appendSlice(a, regs32[r]),
                .r8 => |r| try out.appendSlice(a, regs8[r]),
                .x => |r| try out.print(a, "xmm{d}", .{r}),
                .label => |l| try out.appendSlice(a, l),
                .imm => |v| switch (v) {
                    .n => |x| try out.print(a, "{d}", .{x}),
                    .sym => |s| try out.appendSlice(a, s),
                },
                .mem => |m| {
                    try out.appendSlice(a, switch (m.size) {
                        8 => "qword ",
                        4 => "dword ",
                        1 => "byte ",
                        else => "",
                    });
                    try out.print(a, "[{s}", .{regs64[m.base]});
                    switch (m.disp) {
                        .n => |x| if (x != 0) try out.print(a, "{s}0x{x}", .{ if (x < 0) "-" else "+", @abs(x) }),
                        .sym => |s| try out.print(a, "+{s}", .{s}),
                    }
                    try out.append(a, ']');
                },
            }
        }
        try out.append(a, '\n');
    }
}

/// A stochastic search for a cheaper candidate of the reference of `r`
/// (the method of STOKE): random changes of the candidate, kept when the
/// cost goes down or with a chance that falls with the rise of the cost.
/// The cost is 1,000 for each of 1,024 random inputs on which the
/// candidate differs from the reference, plus the cost of its
/// instructions. Each candidate with no wrong input and a lower cost than
/// the best one so far gets the full proof; the tool prints each proven
/// one.
fn search(a: Allocator, r: *const Rule, iters: usize, max_len: usize, seed: u64) !void {
    var prng = std.Random.DefaultPrng.init(seed);
    const rnd = prng.random();
    const pool = try poolOf(a, r.ref);
    var cur: []Ins = try a.dupe(Ins, r.ref);
    var probe = r.*;
    const ref_cost = progCost(r.ref);
    var cur_cost: f64 = @floatFromInt(ref_cost);
    var best: u32 = ref_cost;
    std.debug.print("search {s}: the reference costs {d}\n", .{ r.name, ref_cost });
    var tried: usize = 0;
    for (0..iters) |it| {
        // A restart each 500 steps, from the reference or from no code:
        // the second finds short candidates that the changes of the
        // reference reach only through many wrong steps.
        if (it % 500 == 0 and it > 0) {
            cur = if ((it / 500) % 2 == 0) try a.dupe(Ins, r.ref) else &.{};
            cur_cost = if (cur.len == 0) 1e9 else @floatFromInt(ref_cost);
        }
        var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        defer arena.deinit();
        const ta = arena.allocator();
        const next = try mutate(a, rnd, cur, &pool, max_len);
        probe.cand = next;
        const wrong = wrongCount(ta, &probe, 16) catch continue;
        tried += 1;
        const perf = progCost(next);
        const cost: f64 = @as(f64, @floatFromInt(wrong)) * 1000.0 + @as(f64, @floatFromInt(perf));
        if (cost <= cur_cost or rnd.float(f64) < @exp((cur_cost - cost) / 2.0)) {
            cur = next;
            cur_cost = cost;
        }
        if (wrong == 0 and perf < best) {
            const out = prove(ta, &probe) catch continue;
            if (!out.proved) continue;
            best = perf;
            var text: std.ArrayList(u8) = .empty;
            try writeCode(a, &text, next);
            std.debug.print("proven, cost {d} (reference {d}): {s}\n{s}", .{ perf, ref_cost, out.why, text.items });
        }
    }
    std.debug.print("search {s}: {d} candidates, best cost {d}\n", .{ r.name, tried, best });
}
