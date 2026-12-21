//! The module `ztcl::disasm` (docs/modules/disasm.md): the bytecode of a
//! proc or a script, with the source line of each command. Read-only.
//! It also gives `::tcl::unsupported::disassemble`, in the shape of the
//! output of Tcl where it can. The bytecode changes with any release.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const vm = @import("vm.zig");
const mods = @import("modules.zig");

const Interp = interp.Interp;
const Value = value.Value;
const Error = interp.Error;
const Allocator = std.mem.Allocator;

pub const enabled = @import("build_options").mod_disasm;

pub const modules_list = [_]mods.Module{.{
    .name = "ztcl::disasm",
    .version = "1.0",
    .install = install,
}};

pub const modules: []const mods.Module = &modules_list;

fn install(it: *Interp) Error!void {
    try it.register("ztcl::disasm", cmd);
    _ = try it.eval("namespace eval ::tcl::unsupported {}");
    try it.register("tcl::unsupported::disassemble", cmdTcl);
}

const usage = "ztcl::disasm ?machine|raw? proc|script|lambda arg";

/// The longest text of a literal or a command in a listing.
const max_text = 40;

/// The code to list: the bytecode, the name for the title, and the
/// source text.
const Target = struct { code: *vm.Code, title: []const u8, source: []const u8, proc: ?*interp.Proc = null };

fn target(it: *Interp, kind: []const u8, arg: Value, cmd_name: []const u8) Error!Target {
    if (std.mem.eql(u8, kind, "proc")) {
        const name = try it.str(arg);
        const c = it.findCommand(name) orelse return it.fail("\"{s}\" isn't a procedure", .{name});
        const p = switch (c.impl) {
            .proc => try @import("proctmpl.zig").own(it, c),
            .native => return it.fail("\"{s}\" isn't a procedure", .{name}),
        };
        return .{ .code = try procCode(it, p), .title = name, .source = try it.str(p.body), .proc = p };
    }
    if (std.mem.eql(u8, kind, "script")) {
        const text = try it.str(arg);
        const s = try it.compile(try it.alloc().dupe(u8, text));
        return .{ .code = try vm.compileNamed(it, s), .title = "script", .source = text };
    }
    if (std.mem.eql(u8, kind, "lambda")) {
        const items = arg.asList(it.alloc()) catch return it.fail("can't interpret \"{s}\" as a lambda expression", .{try it.str(arg)});
        if (items.len < 2 or items.len > 3) return it.fail("can't interpret \"{s}\" as a lambda expression", .{try it.str(arg)});
        // A lambda compiles as a proc with its parameters.
        // The namespace may not exist yet (#2562), and the words of the
        // `proc` command are a list, so a brace in the lambda stays in its
        // word.
        _ = try it.eval("namespace eval ::ztcl::priv {}");
        const words = [_]Value{ .{ .str = "proc" }, .{ .str = "::ztcl::priv::disasm_lambda" }, items[0], items[1] };
        _ = try it.eval(try it.str(try value.newList(it.alloc(), &words)));
        defer _ = it.eval("rename ::ztcl::priv::disasm_lambda {}") catch {};
        const c = it.findCommand("::ztcl::priv::disasm_lambda").?;
        return .{ .code = try procCode(it, c.impl.proc), .title = "lambda", .source = try it.str(items[1]), .proc = c.impl.proc };
    }
    return it.fail("bad type \"{s}\": must be lambda, proc, or script ({s})", .{ kind, cmd_name });
}

/// The bytecode of a proc. A proc that did not run yet compiles now, as
/// at its first call.
fn procCode(it: *Interp, p: *interp.Proc) Error!*vm.Code {
    if (p.code) |c| return c;
    if (p.script == null) p.script = try it.compile(try it.str(p.body));
    p.code = try vm.compileProc(it, p, p.script.?);
    return p.code.?;
}

fn cmd(it: *Interp, argv: []const Value, _: ?*interp.Cmd) Error!Value {
    if (argv.len >= 2 and std.mem.eql(u8, try it.str(argv[1]), "machine")) return machine(it, argv[2..]);
    if (argv.len >= 2 and std.mem.eql(u8, try it.str(argv[1]), "raw")) return raw(it, argv[2..]);
    if (argv.len >= 2 and std.mem.eql(u8, try it.str(argv[1]), "verify")) return verifyRaw(it, argv[2..]);
    if (argv.len != 3) return it.wrongArgs(usage);
    const t = try target(it, try it.str(argv[1]), argv[2], "ztcl::disasm");
    var out: std.ArrayList(u8) = .empty;
    try list(it, &out, t);
    return .{ .str = out.items };
}

// ---- The machine code of the JIT ----

const jit_on = @import("build_options").jit;
const listing = if (jit_on) @import("jit/listing.zig") else struct {};

/// `ztcl::disasm machine kind arg`: the tier 1 code of the
/// JIT under each instruction, and the tier 2 code of each loop.
fn machine(it: *Interp, rest: []const Value) Error!Value {
    if (comptime !jit_on) return it.fail("this build has no JIT", .{});
    if (rest.len != 2) return it.wrongArgs(usage);
    const arch = listing.native;
    const t = try target(it, try it.str(rest[0]), rest[1], "ztcl::disasm machine");
    const a = it.alloc();
    const code = t.code;
    var out: std.ArrayList(u8) = .empty;
    const one = listing.tier1(a, code, arch) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.NotCompiled => return it.fail("the JIT cannot compile the body of {s}", .{t.title}),
    };
    try out.print(a, "{s}: tier 1, {t}, {d} bytes, jit {s}\n", .{ t.title, arch, one.len, jitState(it, code) });
    try machineLines(it, &out, code, one.lines);
    const hs = listing.heads(a, code) catch &.{};
    const kinds = try a.alloc(@import("jit/tier2.zig").Kind, code.names.len);
    @memset(kinds, .int);
    for (hs) |h| {
        const two = (listing.loop(a, code, h, kinds, arch) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.NotCompiled => null,
        }) orelse continue;
        try out.print(a, "{s}: tier 2, the loop at {d}, each slot an int, {t}, {d} bytes\n", .{ t.title, h, arch, two.len });
        try machineLines(it, &out, code, two.lines);
    }
    return .{ .str = out.items };
}

/// The lines of one listing: each bytecode instruction under the line of
/// its command, and its machine code under it. A part out of line, such
/// as a slow path or an error stub, comes later under the note of its
/// instruction.
fn machineLines(it: *Interp, out: *std.ArrayList(u8), code: *const vm.Code, lines: []const listing.Line) Error!void {
    const a = it.alloc();
    const seen = try a.alloc(bool, code.ins.len);
    @memset(seen, false);
    var last: u32 = std.math.maxInt(u32) - 1;
    var buf: [16]*const vm.Range = undefined;
    for (lines) |ln| {
        if (ln.pc != last) {
            last = ln.pc;
            if (ln.pc >= code.ins.len) {
                try out.appendSlice(a, "  # entry and exit\n");
            } else if (!seen[ln.pc]) {
                seen[ln.pc] = true;
                for (rangesAt(code, ln.pc, &buf)) |r| {
                    try out.print(a, "  # line {d}: ", .{r.cmd().?.line});
                    try short(a, out, r.cmd().?.text);
                    try out.append(a, '\n');
                }
                try out.print(a, "  {d:>4} ", .{ln.pc});
                try instruction(it, out, code, &code.ins[ln.pc]);
                try out.append(a, '\n');
            } else {
                try out.print(a, "  # out of line: {d} {s}\n", .{ ln.pc, @tagName(code.ins[ln.pc].op) });
            }
        }
        try out.print(a, "        {x:0>4}  ", .{ln.at});
        var hex: [3 * 16]u8 = undefined;
        var n: usize = 0;
        for (ln.bytes[0..@min(ln.bytes.len, 15)]) |b| {
            _ = std.fmt.bufPrint(hex[n..][0..2], "{x:0>2}", .{b}) catch unreachable;
            n += 2;
        }
        try out.appendSlice(a, hex[0..n]);
        try out.appendNTimes(a, ' ', 31 -| n);
        try out.appendSlice(a, ln.text);
        try out.append(a, '\n');
    }
}

/// One line for a text: the first `max_text` bytes on one line, in quotes.
fn short(a: Allocator, out: *std.ArrayList(u8), text: []const u8) Allocator.Error!void {
    try out.append(a, '"');
    for (text[0..@min(text.len, max_text)]) |ch| switch (ch) {
        '\n' => try out.appendSlice(a, "\\n"),
        '\t' => try out.appendSlice(a, "\\t"),
        '"' => try out.appendSlice(a, "\\\""),
        '\\' => try out.appendSlice(a, "\\\\"),
        else => try out.append(a, ch),
    };
    if (text.len > max_text) try out.appendSlice(a, "...");
    try out.append(a, '"');
}

/// True for a `guard`, and for a `guard_n` whose first check is one.
fn isGuard(i: vm.Ins) bool {
    return i.op == .guard or (i.op == .guard_n and i.x == 1);
}

/// The command ranges that start at `pc`, the outermost first. The
/// `guard` in front of a command checks its command before the range,
/// so a range that starts after a `guard` belongs to the guard.
fn rangesAt(code: *const vm.Code, pc: u32, buf: []*const vm.Range) []*const vm.Range {
    const after_guard = pc > 0 and isGuard(code.ins[pc - 1]);
    const guard = isGuard(code.ins[pc]) and pc + 1 < code.ins.len;
    var n: usize = 0;
    // The inner ranges come first in `ranges`, so the outer ones are at the end.
    var k = code.ranges.len;
    while (k > 0) {
        k -= 1;
        const r = &code.ranges[k];
        const here = (r.start == pc and !after_guard) or (guard and r.start == pc + 1);
        if (!here or r.cmd() == null or n == buf.len) continue;
        buf[n] = r;
        n += 1;
    }
    return buf[0..n];
}

/// The `ztcl::disasm` listing: a head line, the slots, and each
/// instruction under the line of its command.
fn list(it: *Interp, out: *std.ArrayList(u8), t: Target) Error!void {
    const a = it.alloc();
    const code = t.code;
    try out.print(a, "{s}: instructions {d}, literals {d}, slots {d}, stack {d}, jit {s}\n", .{
        t.title, code.ins.len, code.lits.len, code.names.len, code.max_stack, jitState(it, code),
    });
    for (code.names, 0..) |n, k| {
        try out.print(a, "  slot {d} {s}{s}\n", .{ k, n, if (k < code.params) " (parameter)" else "" });
    }
    var buf: [16]*const vm.Range = undefined;
    for (code.ins, 0..) |*ins, pc| {
        for (rangesAt(code, @intCast(pc), &buf)) |r| {
            try out.print(a, "  # line {d}: ", .{r.cmd().?.line});
            try short(a, out, r.cmd().?.text);
            try out.append(a, '\n');
        }
        try out.print(a, "  {d:>4} ", .{pc});
        try instruction(it, out, code, ins);
        try out.append(a, '\n');
    }
}

fn jitState(it: *Interp, code: *const vm.Code) []const u8 {
    if (comptime !@import("build_options").jit) return "none in this build";
    if (code.probed != null or code.probe_top) return "off (probes)";
    if (code.jit != null) if (it.jit) |j| if (code.jit_gen == j.gen) return "compiled";
    return switch (code.jit_state) {
        .failed => "not compiled",
        else => if (code.named) "not compiled" else "after more calls",
    };
}

/// One instruction: the op, its nonzero operands, and a note on its
/// operand: a literal, a slot, a command, or a jump target.
fn instruction(it: *Interp, out: *std.ArrayList(u8), code: *const vm.Code, i: *const vm.Ins) Error!void {
    const a = it.alloc();
    try out.appendSlice(a, @tagName(i.op));
    if (i.x != 0) try out.print(a, " x={d}", .{i.x});
    try out.print(a, " {d} {d} {d}", .{ i.a, i.b, i.c });
    switch (i.op) {
        .push => if (i.a < code.lits.len) {
            try out.appendSlice(a, "  # ");
            try short(a, out, try it.str(code.lits[i.a]));
        },
        .load, .store, .store_pop, .incr, .incr_drop, .append, .lappend, .store_elem, .load_elem, .var_exists, .global_link => if (i.a < code.names.len) {
            try out.print(a, "  # ${s}", .{code.names[i.a]});
        },
        .invoke, .eval_cmd => if (i.a < code.sites.len) {
            try out.appendSlice(a, "  # ");
            try short(a, out, code.sites[i.a].text);
        },
        .jump, .jump_false, .jump_true => try out.print(a, "  # to {d}", .{i.a}),
        .str_eq_jump => try out.print(a, "  # to {d}{s}", .{ i.b, if (i.x == 1) " glob" else if (i.x == 2) " table" else "" }),
        .jf_vv, .jf_vi => try out.print(a, "  # to {d}", .{i.c}),
        .probe => try out.print(a, "  # line {d}", .{i.a}),
        else => {},
    }
}

// ---- The raw form, for the tools of the spec (docs/dev/spec.md) ----

fn intV(n: anytype) Value {
    return .{ .int = @intCast(n) };
}

/// A target of a jump or a loop, or -1 for no target.
fn targetV(t: u32) Value {
    return .{ .int = if (t == std.math.maxInt(u32)) -1 else @intCast(t) };
}

/// `ztcl::disasm raw kind arg`: each field of the `Code` as a dict, for
/// the validator and the step rules of the spec. The fields are those
/// that `jit/verify.zig` reads, the values of the literals, and the
/// names of the slots.
fn raw(it: *Interp, rest: []const Value) Error!Value {
    if (rest.len != 2) return it.wrongArgs(usage);
    const t = try target(it, try it.str(rest[0]), rest[1], "ztcl::disasm raw");
    return rawOf(it, t.code);
}

/// The raw form of a `Code`, as `ztcl::disasm raw` gives it.
pub fn rawOf(it: *Interp, code: *const vm.Code) Error!Value {
    const a = it.alloc();
    const ins = try a.alloc(Value, code.ins.len);
    for (code.ins, ins) |i, *out| {
        out.* = try value.newList(a, &.{ .{ .str = @tagName(i.op) }, intV(i.x), intV(i.a), intV(i.b), intV(i.c) });
    }
    const lits = try a.alloc(Value, code.lits.len);
    for (code.lits, lits) |l, *out| {
        out.* = try value.newList(a, &.{ .{ .str = @tagName(std.meta.activeTag(l)) }, .{ .str = try it.str(l) } });
    }
    const sites = try a.alloc(Value, code.sites.len);
    for (code.sites, sites) |c, *out| {
        const ws = try a.alloc(Value, c.words.len);
        for (c.words, ws) |w, *o| o.* = .{ .str = if (w.kind == .lit) "lit" else "sub" };
        out.* = try value.newList(a, &.{ try value.newList(a, ws), .{ .str = c.text } });
    }
    const tables = try a.alloc(Value, code.tables.len);
    for (code.tables, tables) |tb, *out| {
        const es = try a.alloc(Value, tb.len);
        for (tb, es) |e, *o| o.* = intV(e);
        out.* = try value.newList(a, es);
    }
    const ranges = try a.alloc(Value, code.ranges.len);
    for (code.ranges, ranges) |r, *out| {
        if (r.cmd() != null) {
            out.* = try value.newList(a, &.{ intV(r.start), intV(r.end), .{ .str = "cmd" } });
        } else {
            const l = r.info();
            out.* = try value.newList(a, &.{ intV(r.start), intV(r.end), .{ .str = "loop" }, targetV(l.brk), targetV(l.cont), intV(l.depth) });
        }
    }
    const names = try a.alloc(Value, code.names.len);
    for (code.names, names) |n, *out| out.* = .{ .str = n };
    return value.newList(a, &.{
        .{ .str = "ins" },       try value.newList(a, ins),
        .{ .str = "lits" },      try value.newList(a, lits),
        .{ .str = "sites" },     try value.newList(a, sites),
        .{ .str = "words" },     intV(code.words.len),
        .{ .str = "nodes" },     intV(code.nodes.len),
        .{ .str = "tables" },    try value.newList(a, tables),
        .{ .str = "ranges" },    try value.newList(a, ranges),
        .{ .str = "names" },     try value.newList(a, names),
        .{ .str = "params" },    intV(code.params),
        .{ .str = "max_stack" }, intV(code.max_stack),
        .{ .str = "named" },     intV(@intFromBool(code.named)),
        .{ .str = "hints" },     intV(code.hints.len),
    });
}

const verify = @import("jit/verify.zig");
const parse = @import("parse.zig");

const dummy_word: interp.Word = .{ .kind = .{ .lit = Value.empty } };

/// A number of the raw form in the range of `T`.
fn rawNum(it: *Interp, comptime T: type, v: Value) Error!T {
    const n = try it.int(v);
    if (n < 0 or n > std.math.maxInt(T)) return it.fail("raw form: number {d} out of range", .{n});
    return @intCast(n);
}

/// A count of the raw form: at most `verify.max_items + 1`, so a count
/// of a test does not make a large block.
fn rawCount(it: *Interp, v: Value) Error!usize {
    return @min(try rawNum(it, u32, v), verify.max_items + 1);
}

/// One record of `--spec-dump`: the list of the raw form and the result
/// of the verifier, with each backslash written as two backslashes and
/// each newline as a backslash and `n`, so the record is one line.
pub fn rawRecord(it: *Interp, code: *const vm.Code) Error![]const u8 {
    const a = it.alloc();
    const r = try rawOf(it, code);
    var res: Value = .{ .str = "fail" };
    if (try verify.verify(a, code)) |info| {
        var inf = info;
        defer inf.deinit(a);
        const ds = try a.alloc(Value, inf.depth.len);
        for (inf.depth, ds) |d, *o| o.* = .{ .int = if (d == std.math.maxInt(u16)) -1 else d };
        res = try value.newList(a, &.{ .{ .str = "ok" }, try value.newList(a, ds) });
    }
    const text = try it.str(try value.newList(a, &.{ r, res }));
    var out: std.ArrayList(u8) = .empty;
    for (text) |ch| switch (ch) {
        '\\' => try out.appendSlice(a, "\\\\"),
        '\n' => try out.appendSlice(a, "\\n"),
        else => try out.append(a, ch),
    };
    try out.append(a, '\n');
    return out.items;
}

/// `ztcl::disasm verify RAW`: makes a `Code` from a raw form, perhaps
/// changed, and runs the verifier of the JIT (`jit/verify.zig`) on it.
/// Gives `ok` and the stack depth before each instruction (-1 where no
/// path goes), or `fail`. An opcode can be a number, also one that is no
/// member of `Op`. The code never runs.
fn verifyRaw(it: *Interp, rest: []const Value) Error!Value {
    if (rest.len != 1) return it.wrongArgs("ztcl::disasm verify raw");
    const a = it.alloc();
    const kv = try it.list(rest[0]);
    if (kv.len % 2 != 0) return it.fail("raw form: odd count of words", .{});
    var code: vm.Code = .{ .ins = &.{}, .lits = &.{}, .sites = &.{}, .words = &.{}, .nodes = &.{}, .tables = &.{}, .ranges = &.{}, .names = &.{}, .max_stack = 0, .params = 0 };
    var k: usize = 0;
    while (k < kv.len) : (k += 2) {
        const key = try it.str(kv[k]);
        const v = kv[k + 1];
        if (std.mem.eql(u8, key, "ins")) {
            const items = try it.list(v);
            const ins = try a.alloc(vm.Ins, items.len);
            for (items, ins) |item, *out| {
                const f = try it.list(item);
                if (f.len != 5) return it.fail("raw form: an instruction needs 5 fields", .{});
                out.* = .{ .op = .push, .x = try rawNum(it, u8, f[1]), .a = try rawNum(it, u32, f[2]), .b = try rawNum(it, u32, f[3]), .c = try rawNum(it, u16, f[4]) };
                const name = try it.str(f[0]);
                const byte: u8 = if (std.meta.stringToEnum(vm.Op, name)) |op| @backingInt(op) else try rawNum(it, u8, f[0]);
                std.mem.asBytes(out)[0] = byte;
            }
            code.ins = ins;
        } else if (std.mem.eql(u8, key, "lits")) {
            const items = try it.list(v);
            const lits = try a.alloc(Value, items.len);
            for (items, lits) |item, *out| {
                const f = try it.list(item);
                if (f.len != 2) return it.fail("raw form: a literal needs 2 fields", .{});
                const kind = try it.str(f[0]);
                out.* = if (std.mem.eql(u8, kind, "int")) .{ .int = it.int(f[1]) catch 0 } else if (std.mem.eql(u8, kind, "str")) .{ .str = try it.str(f[1]) } else .{ .double = 0 };
            }
            code.lits = lits;
        } else if (std.mem.eql(u8, key, "sites")) {
            const items = try it.list(v);
            const sites = try a.alloc(*interp.Cmd, items.len);
            for (items, sites) |item, *out| {
                const f = try it.list(item);
                if (f.len < 1) return it.fail("raw form: a site needs its words", .{});
                const kinds = try it.list(f[0]);
                const ws = try a.alloc(interp.Word, kinds.len);
                for (kinds, ws) |kd, *w| {
                    w.* = if (std.mem.eql(u8, try it.str(kd), "lit")) .{ .kind = .{ .lit = Value.empty } } else .{ .kind = .{ .single = .{ .lit = "" } } };
                }
                const caches = try a.alloc(parse.Cache, kinds.len + 1);
                @memset(caches, .{});
                const c = try a.create(interp.Cmd);
                c.* = .{ .words = ws, .cache = caches.ptr, .line = 0, .has_expand = false };
                out.* = c;
            }
            code.sites = sites;
        } else if (std.mem.eql(u8, key, "words")) {
            const ws = try a.alloc(*const interp.Word, try rawCount(it, v));
            @memset(ws, &dummy_word);
            code.words = ws;
        } else if (std.mem.eql(u8, key, "nodes")) {
            // The verifier reads only the count of the nodes.
            const ns = try a.alloc(*const @import("expr.zig").Node, try rawCount(it, v));
            @memset(ns, @ptrFromInt(0x10000));
            code.nodes = ns;
        } else if (std.mem.eql(u8, key, "tables")) {
            const items = try it.list(v);
            const tables = try a.alloc([]const u32, items.len);
            for (items, tables) |item, *out| {
                const es = try it.list(item);
                const t = try a.alloc(u32, es.len);
                for (es, t) |e, *o| o.* = try rawNum(it, u32, e);
                out.* = t;
            }
            code.tables = tables;
        } else if (std.mem.eql(u8, key, "ranges")) {
            const items = try it.list(v);
            const ranges = try a.alloc(vm.Range, items.len);
            for (items, ranges) |item, *out| {
                const f = try it.list(item);
                if (f.len < 3) return it.fail("raw form: a range needs 3 fields", .{});
                const start = try rawNum(it, u32, f[0]);
                const end = try rawNum(it, u32, f[1]);
                if (std.mem.eql(u8, try it.str(f[2]), "loop")) {
                    if (f.len != 6) return it.fail("raw form: a loop range needs 6 fields", .{});
                    const l = try a.create(vm.LoopRange);
                    const brk = try it.int(f[3]);
                    const cont = try it.int(f[4]);
                    l.* = .{
                        .brk = if (brk < 0) std.math.maxInt(u32) else try rawNum(it, u32, f[3]),
                        .cont = if (cont < 0) std.math.maxInt(u32) else try rawNum(it, u32, f[4]),
                        .depth = try rawNum(it, u32, f[5]),
                    };
                    out.* = vm.Range.ofLoop(start, end, l);
                } else {
                    // A command range: the verifier reads no field of the command.
                    out.* = .{ .start = start, .end = end, .ref = 0x10000 };
                }
            }
            code.ranges = ranges;
        } else if (std.mem.eql(u8, key, "names")) {
            const items = try it.list(v);
            const names = try a.alloc([]const u8, items.len);
            for (items, names) |item, *out| out.* = try it.str(item);
            code.names = names;
        } else if (std.mem.eql(u8, key, "params")) {
            code.params = try rawNum(it, u32, v);
        } else if (std.mem.eql(u8, key, "max_stack")) {
            code.max_stack = try rawNum(it, u32, v);
        } else if (std.mem.eql(u8, key, "named")) {
            code.named = try it.int(v) != 0;
        } else if (std.mem.eql(u8, key, "hints")) {
            const hs = try a.alloc(u32, try rawCount(it, v));
            @memset(hs, 0);
            code.hints = hs;
        }
    }
    var info = (try verify.verify(a, &code)) orelse return .{ .str = "fail" };
    defer info.deinit(a);
    const ds = try a.alloc(Value, info.depth.len);
    for (info.depth, ds) |d, *o| o.* = .{ .int = if (d == std.math.maxInt(u16)) -1 else d };
    return value.newList(a, &.{ .{ .str = "ok" }, try value.newList(a, ds) });
}

// ---- ::tcl::unsupported::disassemble ----

/// The listing in the shape of Tcl: a head, the slots, the table of the
/// commands with their ranges of instructions and of source, and the
/// instructions under each command. The instructions are the ones of
/// ztcl, so a script that reads the names of Tcl instructions gets other
/// names. Tcl gives no stable form of this output either.
fn cmdTcl(it: *Interp, argv: []const Value, _: ?*interp.Cmd) Error!Value {
    if (argv.len != 3) return it.wrongArgs("::tcl::unsupported::disassemble lambda|proc|script arg");
    const t = try target(it, try it.str(argv[1]), argv[2], "::tcl::unsupported::disassemble");
    const a = it.alloc();
    const code = t.code;
    var out: std.ArrayList(u8) = .empty;
    var cmds: std.ArrayList(*const vm.Range) = .empty;
    for (code.ranges) |*r| if (r.cmd() != null) try cmds.append(a, r);
    // The outer commands first, in the order of their start, as Tcl does.
    std.mem.sort(*const vm.Range, cmds.items, {}, struct {
        fn lt(_: void, x: *const vm.Range, y: *const vm.Range) bool {
            return x.start < y.start or (x.start == y.start and x.end > y.end);
        }
    }.lt);
    try out.print(a, "ByteCode 0x{x}, refCt 1, epoch 0, interp 0x{x} (epoch 0)\n", .{ @intFromPtr(code), @intFromPtr(it) });
    try out.appendSlice(a, "  Source ");
    try short(a, &out, t.source);
    try out.print(a, "\n  Cmds {d}, src {d}, inst {d}, litObjs {d}, aux 0, stkDepth {d}, code/src 0.00\n", .{ cmds.items.len, t.source.len, code.ins.len, code.lits.len, code.max_stack });
    if (t.proc) |p| {
        try out.print(a, "  Proc 0x{x}, refCt 1, args {d}, compiled locals {d}\n", .{ @intFromPtr(p), code.params, code.names.len });
        for (code.names, 0..) |n, k| {
            try out.print(a, "      slot {d}, scalar{s}, \"{s}\"\n", .{ k, if (k < code.params) ", arg" else "", n });
        }
    }
    try out.print(a, "  Commands {d}:\n", .{cmds.items.len});
    for (cmds.items, 1..) |r, k| {
        const lo, const hi = srcRange(t.source, r.cmd().?.text);
        try out.print(a, "      {d}: pc {d}-{d}, src {d}-{d}        ", .{ k, r.start, r.end -| 1, lo, hi });
        try short(a, &out, r.cmd().?.text);
        try out.append(a, '\n');
    }
    for (code.ins, 0..) |*ins, pc| {
        const after_guard = pc > 0 and isGuard(code.ins[pc - 1]);
        const guard = isGuard(ins.*) and pc + 1 < code.ins.len;
        for (cmds.items, 1..) |r, k| {
            if (!((r.start == pc and !after_guard) or (guard and r.start == pc + 1))) continue;
            try out.print(a, "  Command {d}: ", .{k});
            try short(a, &out, r.cmd().?.text);
            try out.append(a, '\n');
        }
        try out.print(a, "    ({d}) ", .{pc});
        try instruction(it, &out, code, ins);
        try out.append(a, '\n');
    }
    return .{ .str = out.items };
}

/// The first and the last byte of `text` in `source`, or 0 and the
/// length of `text` when it is not a slice of `source`.
fn srcRange(source: []const u8, text: []const u8) struct { usize, usize } {
    const s0 = @intFromPtr(source.ptr);
    const t0 = @intFromPtr(text.ptr);
    if (t0 >= s0 and t0 + text.len <= s0 + source.len) return .{ t0 - s0, t0 - s0 + text.len -| 1 };
    if (std.mem.indexOf(u8, source, text)) |at| return .{ at, at + text.len -| 1 };
    return .{ 0, text.len -| 1 };
}
