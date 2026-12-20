//! The modules `ztcl::c64` (docs/modules/c64.md) and `ztcl::nes`
//! (docs/modules/nes.md): the compiler of the
//! 6502 subset of Tcl as commands, and a fake machine, so a script of the
//! subset runs in ztcl as it runs on a C64 or a C128.
//!
//! The two modules share the code of their commands: `Family` has what
//! differs, the prefix, the default board, and the boards that they take.
//! `ztcl::c64::check`, `build`, and `run` call the front end of
//! `subset/front.zig`, the back end of `gen.zig`, and the simulator of
//! `sim.zig`. They read no file and reach no host: a script goes in as
//! text, and the bytes of a `.prg` or `.nes` file or the output of the simulator come
//! out. So the module needs no capability. The script of the module
//! (fake.tcl) defines `ztcl::board::sid` and `after MS` for a run in ztcl.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("../interp/interp.zig");
const mods = @import("../modules.zig");
const Interp = interp.Interp;
const value = @import("../value.zig");
const Value = value.Value;
const front = @import("../subset/front.zig");
const gen = @import("gen.zig");
const board_mod = @import("board.zig");
const sim = @import("sim.zig");
const nes_sim = @import("nes_sim.zig");

pub const modules: []const mods.Module = &.{
    .{
        .name = "ztcl::c64",
        .version = "0.1",
        .install = install(c64_family),
        .script = @embedFile("fake.tcl"),
    },
    .{
        .name = "ztcl::nes",
        .version = "0.1",
        .install = install(nes_family),
    },
};

/// What differs between the module of the C64 and C128 and the module of
/// the NES: the prefix of the commands, the first board, and the boards
/// that `-board` accepts.
const Family = struct {
    prefix: []const u8,
    code: []const u8,
    default: *const board_mod.Board,
    nes: bool,
};

const c64_family: Family = .{ .prefix = "ztcl::c64", .code = "ZTCL C64", .default = &board_mod.c64, .nes = false };
const nes_family: Family = .{ .prefix = "ztcl::nes", .code = "ZTCL NES", .default = &board_mod.nes, .nes = true };

fn install(comptime f: Family) *const fn (it: *Interp) interp.Error!void {
    return struct {
        fn go(it: *Interp) interp.Error!void {
            try it.register(f.prefix ++ "::check", Cmds(f).check);
            try it.register(f.prefix ++ "::build", Cmds(f).build);
            try it.register(f.prefix ++ "::run", Cmds(f).run);
            try it.register(f.prefix ++ "::boards", Cmds(f).boards);
        }
    }.go;
}

const Args = struct {
    script: []const u8,
    board: *const board_mod.Board,
    max_cycles: u64 = 100_000_000,
    profile: bool = false,
    /// On the NES: the pad of each frame, the frames to keep as PNG, and
    /// the most frames.
    pads: []const u8 = &.{},
    shots: []const u64 = &.{},
    frames: u64 = 0,
};

/// The ints of a list, each from 0 to `max`.
fn intList(it: *Interp, v: Value, comptime T: type, max: u64, what: []const u8) interp.Error![]T {
    const items = try it.list(v);
    const out = try it.alloc().alloc(T, items.len);
    for (items, out) |x, *o| {
        const n = try it.int(x);
        if (n < 0 or n > max) return it.fail("bad {s} \"{d}\"", .{ what, n });
        o.* = @intCast(n);
    }
    return out;
}

fn parseArgs(it: *Interp, comptime f: Family, argv: []const Value, comptime usage: []const u8, comptime run_opts: bool) interp.Error!Args {
    if (argv.len < 2 or argv.len % 2 != 0) return it.wrongArgs(usage);
    var a: Args = .{ .script = try it.str(argv[1]), .board = f.default };
    var i: usize = 2;
    while (i < argv.len) : (i += 2) {
        const opt = try it.str(argv[i]);
        const v = try it.str(argv[i + 1]);
        if (std.mem.eql(u8, opt, "-board")) {
            a.board = board_mod.find(v) orelse return it.failCode(f.code ++ " BOARD", "no board \"{s}\": see " ++ f.prefix ++ "::boards", .{v});
            if (a.board.nes != f.nes) return it.failCode(f.code ++ " BOARD", "no board \"{s}\": see " ++ f.prefix ++ "::boards", .{v});
        } else if (run_opts and std.mem.eql(u8, opt, "-max-cycles")) {
            a.max_cycles = std.fmt.parseInt(u64, v, 10) catch return it.fail("bad -max-cycles \"{s}\"", .{v});
        } else if (run_opts and std.mem.eql(u8, opt, "-pads")) {
            a.pads = try intList(it, argv[i + 1], u8, 255, "pad");
        } else if (run_opts and std.mem.eql(u8, opt, "-shots")) {
            a.shots = try intList(it, argv[i + 1], u64, std.math.maxInt(u32), "shot frame");
        } else if (run_opts and std.mem.eql(u8, opt, "-frames")) {
            a.frames = std.fmt.parseInt(u64, v, 10) catch return it.fail("bad -frames \"{s}\"", .{v});
        } else if (run_opts and std.mem.eql(u8, opt, "-profile")) {
            a.profile = !(std.mem.eql(u8, v, "0") or std.mem.eql(u8, v, "no") or std.mem.eql(u8, v, "off") or std.mem.eql(u8, v, "false"));
        } else return it.wrongArgs(usage);
    }
    return a;
}

/// Compiles in `arena`, or sets the error of Tcl with the line.
fn compile(it: *Interp, comptime f: Family, arena: std.mem.Allocator, a: Args) interp.Error!gen.Image {
    var d: front.Diag = .{};
    return gen.compile(arena, a.board, a.script, &d) catch |e| switch (e) {
        error.Subset => {
            const code = try std.fmt.allocPrint(it.alloc(), f.code ++ " CHECK {d}", .{d.line});
            return it.failCode(code, "line {d}: {s}", .{ d.line, d.msg });
        },
        error.OutOfMemory => return error.OutOfMemory,
    };
}

fn Cmds(comptime f: Family) type {
    return struct {
        pub fn check(it: *Interp, argv: []const Value, _: ?*interp.Cmd) interp.Error!Value {
            const a = try parseArgs(it, f, argv, f.prefix ++ "::check script ?-board name?", false);
            var arena: std.heap.ArenaAllocator = .init(it.heap.backing);
            defer arena.deinit();
            _ = try compile(it, f, arena.allocator(), a);
            return Value.empty;
        }

        /// The bytes of the `.prg`, as a byte string.
        pub fn build(it: *Interp, argv: []const Value, _: ?*interp.Cmd) interp.Error!Value {
            const a = try parseArgs(it, f, argv, f.prefix ++ "::build script ?-board name?", false);
            var arena: std.heap.ArenaAllocator = .init(it.heap.backing);
            defer arena.deinit();
            const img = try compile(it, f, arena.allocator(), a);
            const prg = img.prg(arena.allocator()) catch return error.OutOfMemory;
            return value.newBytes(it.alloc(), try it.alloc().dupe(u8, prg));
        }

        pub fn run(it: *Interp, argv: []const Value, _: ?*interp.Cmd) interp.Error!Value {
            const a = try parseArgs(it, f, argv, f.prefix ++ "::run script ?-board name? ?-max-cycles n? ?-profile bool? ?-pads list? ?-shots list? ?-frames n?", true);
            var arena: std.heap.ArenaAllocator = .init(it.heap.backing);
            defer arena.deinit();
            const img = try compile(it, f, arena.allocator(), a);
            var writes: std.ArrayList(sim.SidWrite) = .empty;
            var apu: std.ArrayList(nes_sim.ApuWrite) = .empty;
            const counts: ?[]u64 = if (a.profile) arena.allocator().alloc(u64, img.marks.len) catch return error.OutOfMemory else null;
            const r = gen.simulate(arena.allocator(), img, .{ .max_cycles = a.max_cycles, .sid = &writes, .profile = counts, .apu = &apu, .pads = a.pads, .shots = a.shots, .max_frames = a.frames }) catch return error.OutOfMemory;
            const status: []const u8 = switch (r.stop) {
                .done => if (r.code == 0) "done" else "error",
                .cycles, .frames => "limit",
                else => "fault",
            };
            // The writes to the SID: {cycle reg value} each.
            var ws: std.ArrayList(Value) = .empty;
            for (apu.items) |w| {
                try ws.append(it.alloc(), try value.newList(it.alloc(), &.{ .{ .int = @intCast(w.cycle) }, .{ .int = w.reg }, .{ .int = w.value } }));
            }
            for (writes.items) |w| {
                try ws.append(it.alloc(), try value.newList(it.alloc(), &.{ .{ .int = @intCast(w.cycle) }, .{ .int = w.reg }, .{ .int = w.value } }));
            }
            var items: std.ArrayList(Value) = .empty;
            try items.appendSlice(it.alloc(), &.{
                .{ .str = "out" },                         .{ .str = try it.alloc().dupe(u8, r.out) },
                .{ .str = "status" },                      .{ .str = status },
                .{ .str = "cycles" },                      .{ .int = @intCast(r.cycles) },
                .{ .str = if (img.nes) "apu" else "sid" }, try value.newList(it.alloc(), ws.items),
            });
            if (img.nes) {
                var ps: std.ArrayList(Value) = .empty;
                for (r.pngs) |p| {
                    try ps.append(it.alloc(), .{ .int = @intCast(p.frame) });
                    try ps.append(it.alloc(), try value.newBytes(it.alloc(), try it.alloc().dupe(u8, p.png)));
                }
                try items.appendSlice(it.alloc(), &.{
                    .{ .str = "frames" },     .{ .int = @intCast(r.frames) },
                    .{ .str = "work_max" },   .{ .int = @intCast(r.work_max) },
                    .{ .str = "works" },      .{ .int = @intCast(r.works) },
                    .{ .str = "late" },       .{ .int = @intCast(r.late) },
                    .{ .str = "vblank_max" }, .{ .int = @intCast(r.vblank_max) },
                    .{ .str = "bad_writes" }, .{ .int = @intCast(r.bad) },
                    .{ .str = "shots" },      try value.newList(it.alloc(), ps.items),
                });
            }
            if (counts) |cs| {
                // {name cycles ...}, the most cycles first, with no zero.
                const order = arena.allocator().alloc(usize, cs.len) catch return error.OutOfMemory;
                for (order, 0..) |*o, i| o.* = i;
                std.mem.sort(usize, order, cs, struct {
                    fn gt(c: []u64, x: usize, y: usize) bool {
                        return c[x] > c[y];
                    }
                }.gt);
                var ps: std.ArrayList(Value) = .empty;
                for (order) |i| {
                    if (cs[i] == 0) break;
                    try ps.append(it.alloc(), .{ .str = try it.alloc().dupe(u8, img.marks[i].name) });
                    try ps.append(it.alloc(), .{ .int = @intCast(cs[i]) });
                }
                try items.appendSlice(it.alloc(), &.{ .{ .str = "profile" }, try value.newList(it.alloc(), ps.items) });
                // {name bytes ...}: the bytes from each mark to the next, the
                // most first. The marks are in the order of their addresses.
                const sz = arena.allocator().alloc(u64, img.marks.len) catch return error.OutOfMemory;
                for (sz, 0..) |*z, i| z.* = if (i + 1 < img.marks.len) img.marks[i + 1].addr - img.marks[i].addr else 0;
                for (order, 0..) |*o, i| o.* = i;
                std.mem.sort(usize, order, sz, struct {
                    fn gt(c: []u64, x: usize, y: usize) bool {
                        return c[x] > c[y];
                    }
                }.gt);
                var ss: std.ArrayList(Value) = .empty;
                for (order) |i| {
                    if (sz[i] == 0) break;
                    try ss.append(it.alloc(), .{ .str = try it.alloc().dupe(u8, img.marks[i].name) });
                    try ss.append(it.alloc(), .{ .int = @intCast(sz[i]) });
                }
                try items.appendSlice(it.alloc(), &.{ .{ .str = "sizes" }, try value.newList(it.alloc(), ss.items) });
                // {name address ...}: the address of each mark, in order.
                var ms: std.ArrayList(Value) = .empty;
                for (img.marks) |m| {
                    try ms.append(it.alloc(), .{ .str = try it.alloc().dupe(u8, m.name) });
                    try ms.append(it.alloc(), .{ .int = m.addr });
                }
                try items.appendSlice(it.alloc(), &.{ .{ .str = "marks" }, try value.newList(it.alloc(), ms.items) });
            }
            return value.newList(it.alloc(), items.items);
        }

        pub fn boards(it: *Interp, argv: []const Value, _: ?*interp.Cmd) interp.Error!Value {
            if (argv.len != 1) return it.wrongArgs(f.prefix ++ "::boards");
            var vals: [board_mod.all.len]Value = undefined;
            var n: usize = 0;
            for (board_mod.all) |b| {
                if (b.nes != f.nes) continue;
                vals[n] = .{ .str = b.name };
                n += 1;
            }
            return value.newList(it.alloc(), vals[0..n]);
        }
    };
}
