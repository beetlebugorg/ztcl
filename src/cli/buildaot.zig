//! The compiled code of `ztcl build --aot` (docs/dev/aot-tasks/, task 06).
//!
//! `compile` finds each `proc` command of the top level of each script
//! with four literal words, and runs only those commands in a scratch
//! interpreter with no capability. Then the body of each proc compiles to
//! bytecode as at its first call (`vm.compileProc`), and the AOT target
//! of tier 1 (`jit/aot.zig`) makes its machine code for the layout of the
//! runtime, with no tier 2. The code of each function goes into the code
//! region of the runtime file (`jit/aotregion.zig`) at an offset aligned
//! to 16 bytes, and the trap instructions of the region stay in each gap.
//! The table gives the hash of the bytecode of each function, its place
//! in the region, and its entries. A `Code` that the verifier or the
//! templates refuse, or a proc command that fails in the scratch
//! interpreter, has no function, and it runs in the interpreter.
//!
//! The functions use only byte slices and the interpreter, so the same
//! code can run in `ztcl.wasm`. The caller signs a Mach-O file after the
//! change of the region (`buildnative.bundle`).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("../interp/interp.zig");
const vm = @import("../vm.zig");
const value = @import("../value.zig");
const aot = @import("../jit/aot.zig");
const aotregion = @import("../jit/aotregion.zig");
const layout = @import("../jit/layout.zig");

const Allocator = std.mem.Allocator;
const Interp = interp.Interp;

/// A script of the program.
pub const Script = struct { name: []const u8, text: []const u8 };

pub const Result = struct {
    /// The bytes of the table entry, or null when the code does not fit.
    table: ?[]u8,
    /// The procs with a function, and the procs found.
    funcs: usize,
    procs: usize,
    /// The bytes of code, with the gaps, and the bytes of the region.
    code_len: usize,
    region_len: usize,
};

pub const Error = error{ NoRegion, TwoRegions, BadLayout } || Allocator.Error;

/// Compiles the procs of `scripts` and writes their code into the region
/// of `bin`. `record` is the layout record of the runtime. `a` is an
/// arena. `gpa` is the allocator of the scratch interpreter.
pub fn compile(a: Allocator, gpa: Allocator, bin: []u8, record: []const u8, tcl: interp.TclVersion, scripts: []const Script) Error!Result {
    const region = try aotregion.find(bin);
    const l = layout.decode(record) orelse return error.BadLayout;
    var it: Interp = undefined;
    try it.init(gpa);
    defer it.deinit();
    it.disableJit();
    it.setTclVersion(tcl) catch {};

    const Item = struct { hash: u64, code: *vm.Code };
    var items: std.ArrayList(Item) = .empty;
    var procs: usize = 0;
    for (scripts) |s| {
        const parsed = it.compile(try it.alloc().dupe(u8, s.text)) catch continue;
        for (parsed.cmds) |*cmd| {
            const code = procCode(&it, cmd) orelse continue;
            procs += 1;
            const h = aot.codeHash(code);
            for (items.items) |x| {
                if (x.hash == h) break;
            } else try items.append(a, .{ .hash = h, .code = code });
        }
    }
    std.mem.sortUnstable(Item, items.items, {}, struct {
        fn less(_: void, x: Item, y: Item) bool {
            return x.hash < y.hash;
        }
    }.less);

    // A copy of the region, so each gap keeps its trap instructions.
    const buf = try a.dupe(u8, bin[region.off..][0..region.len]);
    var funcs: std.ArrayList(aot.Func) = .empty;
    var at: usize = 0;
    for (items.items) |x| {
        const out = (try aot.tier1Code(a, l, x.code, false)) orelse continue;
        at = std.mem.alignForward(usize, at, 16);
        if (out.bytes.len > buf.len -| at) {
            at += out.bytes.len;
            continue;
        }
        @memcpy(buf[at..][0..out.bytes.len], out.bytes);
        try funcs.append(a, .{ .hash = x.hash, .off = @intCast(at), .len = @intCast(out.bytes.len), .entries = out.entries });
        at += out.bytes.len;
    }
    if (at > buf.len) return .{ .table = null, .funcs = funcs.items.len, .procs = procs, .code_len = at, .region_len = buf.len };
    @memcpy(bin[region.off..][0..region.len], buf);
    const sum = std.hash.Wyhash.hash(0, buf[0..at]);
    const table = try aot.writeTable(a, record, @intCast(at), sum, funcs.items);
    return .{ .table = table, .funcs = funcs.items.len, .procs = procs, .code_len = at, .region_len = buf.len };
}

/// The bytecode of the proc of `cmd` when it is a `proc` command with
/// four literal words that runs with no error, or null.
fn procCode(it: *Interp, cmd: *const interp.Cmd) ?*vm.Code {
    if (cmd.words.len != 4 or cmd.has_expand) return null;
    var words: [4]value.Value = undefined;
    for (cmd.words, &words) |w, *v| {
        if (w.kind != .lit) return null;
        v.* = w.kind.lit;
    }
    const head = it.str(words[0]) catch return null;
    if (!std.mem.eql(u8, head, "proc")) return null;
    const text = it.str(value.newList(it.alloc(), &words) catch return null) catch return null;
    _ = it.eval(text) catch return null;
    const name = it.str(words[1]) catch return null;
    const c = it.findCommand(name) orelse return null;
    const p = switch (c.impl) {
        .proc => |p| p,
        else => return null,
    };
    if (p.code) |code| return code;
    if (p.script == null) p.script = it.compile(it.str(p.body) catch return null) catch return null;
    p.code = vm.compileProc(it, p, p.script.?) catch return null;
    return p.code;
}

test "buildaot: the procs of a script go into the region" {
    const jit = @import("../jit.zig");
    if (!jit.built) return error.SkipZigTest;
    const l = layout.probe() orelse return error.SkipZigTest;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const size = 4096;
    const bin = try a.alloc(u8, size + 64);
    @memset(bin, 0xee);
    const m = aotregion.marker();
    @memcpy(bin[32..48], &m);
    std.mem.writeInt(u32, bin[48..52], size, .little);
    const rec = layout.encode(l);
    const scripts = [_]Script{.{ .name = "main.tcl", .text =
        \\proc add {a b} { return [expr {$a + $b}] }
        \\proc add2 {a b} { return [expr {$a + $b}] }
        \\set x [list proc dyn {} {}]
        \\proc {*}$x
        \\if 1 { proc inner {} {} }
        \\add 1 2
    }};
    const r = try compile(a, std.testing.allocator, bin, &rec, interp.TclVersion.host_default, &scripts);
    // add and add2 have the same bytecode, so one function.
    try std.testing.expectEqual(@as(usize, 2), r.procs);
    try std.testing.expectEqual(@as(usize, 1), r.funcs);
    const t = (try aot.readTable(a, r.table.?)).?;
    try std.testing.expectEqual(@as(usize, 1), t.funcs.len);
    try std.testing.expectEqual(@as(u32, 0), t.funcs[0].off);
    // The bytes after the code keep the fill of the region.
    try std.testing.expectEqual(@as(u8, 0xee), bin[96 + t.code_len]);
    // A region with too little room gives no table.
    const small = try a.alloc(u8, 64 + 64);
    @memcpy(small[0..16], &m);
    std.mem.writeInt(u32, small[16..20], 128, .little);
    const r2 = try compile(a, std.testing.allocator, small, &rec, interp.TclVersion.host_default, &scripts);
    try std.testing.expect(r2.table == null);
    try std.testing.expect(r2.code_len > r2.region_len);
}
