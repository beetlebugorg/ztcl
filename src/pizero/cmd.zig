//! The module `ztcl::pi` (docs/modules/pi.md): the compiler of the
//! subset of Tcl for the Raspberry Pi Zero 2 W as commands, and a fake
//! board, so a script of the subset runs in ztcl as it runs on the
//! board.
//!
//! `ztcl::pi::check` and `ztcl::pi::run` call the front end of
//! `subset/front.zig`, the back end of `gen.zig`, and the simulator of
//! `sim.zig`. They read no file and reach no host: a script goes in as
//! text, and the output of the simulator comes out. So the module needs
//! no capability. `ztcl pi build` writes the image.
//!
//! The script of the module (`fake.tcl`) defines the commands of the
//! board in the namespace `ztcl::board` with a fake board in Tcl.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("../interp.zig");
const mods = @import("../modules.zig");
const Interp = interp.Interp;
const value = @import("../value.zig");
const Value = value.Value;
const front = @import("../subset/front.zig");
const gen = @import("gen.zig");

pub const modules: []const mods.Module = &.{.{
    .name = "ztcl::pi",
    .version = "0.1",
    .install = install,
    .script = @embedFile("fake.tcl"),
}};

fn install(it: *Interp) interp.Error!void {
    try it.register("ztcl::pi::check", check);
    try it.register("ztcl::pi::run", run);
}

/// Compiles in `arena`, or sets the error of Tcl with the line.
fn compile(it: *Interp, arena: std.mem.Allocator, script: []const u8) interp.Error!gen.Image {
    var d: front.Diag = .{};
    return gen.compile(arena, script, &d) catch |e| switch (e) {
        error.Subset => {
            const code = try std.fmt.allocPrint(it.alloc(), "ZTCL PI CHECK {d}", .{d.line});
            return it.failCode(code, "line {d}: {s}", .{ d.line, d.msg });
        },
        error.OutOfMemory => return error.OutOfMemory,
    };
}

fn check(it: *Interp, argv: []const Value, _: ?*interp.Cmd) interp.Error!Value {
    if (argv.len != 2) return it.wrongArgs("ztcl::pi::check script");
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena.deinit();
    _ = try compile(it, arena.allocator(), try it.str(argv[1]));
    return Value.empty;
}

fn run(it: *Interp, argv: []const Value, _: ?*interp.Cmd) interp.Error!Value {
    const usage = "ztcl::pi::run script ?-in text? ?-max-cycles n?";
    if (argv.len < 2 or argv.len % 2 != 0) return it.wrongArgs(usage);
    var opts: gen.RunOptions = .{};
    var i: usize = 2;
    while (i < argv.len) : (i += 2) {
        const opt = try it.str(argv[i]);
        const v = try it.str(argv[i + 1]);
        if (std.mem.eql(u8, opt, "-in")) {
            opts.in = v;
        } else if (std.mem.eql(u8, opt, "-max-cycles")) {
            opts.max_cycles = std.fmt.parseInt(u64, v, 10) catch return it.fail("bad -max-cycles \"{s}\"", .{v});
        } else return it.wrongArgs(usage);
    }
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena.deinit();
    const img = try compile(it, arena.allocator(), try it.str(argv[1]));
    const r = gen.simulate(arena.allocator(), img, opts) catch return error.OutOfMemory;
    const status: []const u8 = switch (r.stop) {
        .halt => if (r.code == 0) "done" else "error",
        .cycles => "limit",
        else => "fault",
    };
    return value.newList(it.alloc(), &.{
        .{ .str = "out" },    .{ .str = try it.alloc().dupe(u8, r.out) },
        .{ .str = "status" }, .{ .str = status },
        .{ .str = "cycles" }, .{ .int = @intCast(r.cycles) },
    });
}
