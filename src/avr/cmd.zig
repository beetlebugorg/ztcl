//! The module `ztcl::avr` (docs/modules/avr.md): the compiler of the AVR
//! subset of Tcl as commands, and a fake board, so a script of the
//! subset runs in ztcl as it runs on the board.
//!
//! `ztcl::avr::check`, `build`, and `run` call the front end of
//! `subset/front.zig`, the back end of `gen.zig`, and the simulator of
//! `sim.zig`. They read no file and reach no host: a script goes in as
//! text, and a HEX text or the output of the simulator comes out. So the
//! module needs no capability.
//!
//! The script of the module defines the commands of the board in the
//! namespace `avr` with a fake board in Tcl: the pins, the ADC, the
//! EEPROM, the millisecond counter, and the UART. A pin follows the rule
//! of the simulator: an output reads its level, an input reads the level
//! from `ztcl::avr::fake drive`, or 1 with its pull-up, or 0.
//! `after` moves the counter of `clock milliseconds` and waits for nothing.
//! `ztcl::board::uart write` writes to stdout and `ztcl::board::uart read` reads the text
//! of `ztcl::avr::fake input`.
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
const board_mod = @import("board.zig");
const hex = @import("hex.zig");

pub const modules: []const mods.Module = &.{.{
    .name = "ztcl::avr",
    .version = "0.1",
    .install = install,
    .script = "namespace eval ::ztcl::avr::fake {variable fontArt {" ++ @embedFile("font5x7.txt") ++ "}}\n" ++ @embedFile("fake.tcl") ++ "\nnamespace eval ::ztcl::avr::fake::lib {\n" ++ @embedFile("lcd.tcl") ++ "\n}\n",
}};

fn install(it: *Interp) interp.Error!void {
    try it.register("ztcl::avr::check", check);
    try it.register("ztcl::avr::build", build);
    try it.register("ztcl::avr::run", run);
    try it.register("ztcl::avr::boards", boards);
    try it.register("ztcl::avr::board", boardInfo);
}

const Args = struct {
    script: []const u8,
    board: *const board_mod.Board = &board_mod.mega2560,
    in: []const u8 = "",
    max_cycles: u64 = 100_000_000,
};

fn parseArgs(it: *Interp, argv: []const Value, comptime usage: []const u8, comptime run_opts: bool) interp.Error!Args {
    if (argv.len < 2 or argv.len % 2 != 0) return it.wrongArgs(usage);
    var a: Args = .{ .script = try it.str(argv[1]) };
    var i: usize = 2;
    while (i < argv.len) : (i += 2) {
        const opt = try it.str(argv[i]);
        const v = try it.str(argv[i + 1]);
        if (std.mem.eql(u8, opt, "-board")) {
            a.board = board_mod.find(v) orelse return it.failCode("ZTCL AVR BOARD", "no board \"{s}\": see ztcl::avr::boards", .{v});
        } else if (run_opts and std.mem.eql(u8, opt, "-in")) {
            a.in = v;
        } else if (run_opts and std.mem.eql(u8, opt, "-max-cycles")) {
            a.max_cycles = std.fmt.parseInt(u64, v, 10) catch return it.fail("bad -max-cycles \"{s}\"", .{v});
        } else return it.wrongArgs(usage);
    }
    return a;
}

/// Compiles in `arena`, or sets the error of Tcl with the line.
fn compile(it: *Interp, arena: std.mem.Allocator, a: Args) interp.Error!gen.Image {
    var d: front.Diag = .{};
    return gen.compile(arena, a.board, a.script, &d) catch |e| switch (e) {
        error.Subset => {
            var buf: [24]u8 = undefined;
            const line = std.fmt.bufPrint(&buf, "{d}", .{d.line}) catch unreachable;
            const code = try std.fmt.allocPrint(it.alloc(), "ZTCL AVR CHECK {s}", .{line});
            return it.failCode(code, "line {d}: {s}", .{ d.line, d.msg });
        },
        error.OutOfMemory => return error.OutOfMemory,
    };
}

fn check(it: *Interp, argv: []const Value, _: ?*interp.Cmd) interp.Error!Value {
    const a = try parseArgs(it, argv, "ztcl::avr::check script ?-board name?", false);
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena.deinit();
    _ = try compile(it, arena.allocator(), a);
    return Value.empty;
}

fn build(it: *Interp, argv: []const Value, _: ?*interp.Cmd) interp.Error!Value {
    const a = try parseArgs(it, argv, "ztcl::avr::build script ?-board name?", false);
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena.deinit();
    const img = try compile(it, arena.allocator(), a);
    const bytes = try arena.allocator().alloc(u8, img.words.len * 2);
    for (img.words, 0..) |w, i| std.mem.writeInt(u16, bytes[i * 2 ..][0..2], w, .little);
    var aw: std.Io.Writer.Allocating = .init(it.alloc());
    hex.write(&aw.writer, bytes) catch return error.OutOfMemory;
    return .{ .str = aw.written() };
}

fn run(it: *Interp, argv: []const Value, _: ?*interp.Cmd) interp.Error!Value {
    const a = try parseArgs(it, argv, "ztcl::avr::run script ?-board name? ?-in text? ?-max-cycles n?", true);
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena.deinit();
    const img = try compile(it, arena.allocator(), a);
    const r = gen.simulate(arena.allocator(), a.board, img.words, .{ .in = a.in, .max_cycles = a.max_cycles }) catch return error.OutOfMemory;
    const status: []const u8 = switch (r.stop) {
        .sleep => if (r.code == 0) "done" else "error",
        .cycles => "limit",
        else => "fault",
    };
    const out = try it.alloc().dupe(u8, r.out);
    var items: std.ArrayList(Value) = .empty;
    try items.appendSlice(it.alloc(), &.{
        .{ .str = "out" },    .{ .str = out },
        .{ .str = "status" }, .{ .str = status },
        .{ .str = "cycles" }, .{ .int = @intCast(r.cycles) },
    });
    // The 4 lines of the display, with no spaces at the end.
    if (r.lcd) |lines| {
        var ls: [4]Value = undefined;
        for (lines, 0..) |l, i| ls[i] = .{ .str = try it.alloc().dupe(u8, std.mem.trimEnd(u8, &l, " ")) };
        try items.appendSlice(it.alloc(), &.{ .{ .str = "lcd" }, try value.newList(it.alloc(), &ls) });
    }
    // The pixels of the graphics, a row of 32 hex digits for each of the
    // 64 rows, once the program turned the graphics on.
    if (r.gdram) |gd| {
        var rows: [64]Value = undefined;
        for (&gd, &rows) |*row, *v| v.* = .{ .str = try std.fmt.allocPrint(it.alloc(), "{x}", .{row}) };
        try items.appendSlice(it.alloc(), &.{ .{ .str = "pixels" }, try value.newList(it.alloc(), &rows) });
    }
    return value.newList(it.alloc(), items.items);
}

fn boards(it: *Interp, argv: []const Value, _: ?*interp.Cmd) interp.Error!Value {
    if (argv.len != 1) return it.wrongArgs("ztcl::avr::boards");
    var vals: [board_mod.all.len]Value = undefined;
    for (board_mod.all, 0..) |b, i| vals[i] = .{ .str = b.name };
    return value.newList(it.alloc(), &vals);
}

fn boardInfo(it: *Interp, argv: []const Value, _: ?*interp.Cmd) interp.Error!Value {
    if (argv.len != 2) return it.wrongArgs("ztcl::avr::board name");
    const name = try it.str(argv[1]);
    const b = board_mod.find(name) orelse return it.failCode("ZTCL AVR BOARD", "no board \"{s}\": see ztcl::avr::boards", .{name});
    var res: std.ArrayList(Value) = .empty;
    var groups: std.ArrayList(Value) = .empty;
    for (b.reserved) |r| {
        try res.append(it.alloc(), .{ .int = r.pin });
        try res.append(it.alloc(), .{ .str = r.what });
        if (r.group) |g| {
            try groups.append(it.alloc(), .{ .int = r.pin });
            try groups.append(it.alloc(), .{ .str = g });
        }
    }
    // The axes of the stepper drivers: name {step dir enable invert}.
    var axes: std.ArrayList(Value) = .empty;
    for (b.axes) |ax| {
        try axes.append(it.alloc(), .{ .str = ax.name });
        try axes.append(it.alloc(), try value.newList(it.alloc(), &.{ .{ .int = ax.step }, .{ .int = ax.dir }, .{ .int = ax.enable }, .{ .int = @intFromBool(ax.invert_dir) } }));
    }
    var pwm: std.ArrayList(Value) = .empty;
    for (b.pwm) |x| try pwm.append(it.alloc(), .{ .int = x.pin });
    return value.newList(it.alloc(), &.{
        .{ .str = "pwm" },      try value.newList(it.alloc(), pwm.items),
        .{ .str = "axes" },     try value.newList(it.alloc(), axes.items),
        .{ .str = "name" },     .{ .str = b.name },
        .{ .str = "mcu" },      .{ .str = b.mcu.name },
        .{ .str = "pins" },     .{ .int = @intCast(b.pins.len) },
        .{ .str = "analog" },   .{ .int = b.analog_count },
        .{ .str = "eeprom" },   .{ .int = b.mcu.eeprom_size },
        .{ .str = "reserved" }, try value.newList(it.alloc(), res.items),
        .{ .str = "groups" },   try value.newList(it.alloc(), groups.items),
    });
}
