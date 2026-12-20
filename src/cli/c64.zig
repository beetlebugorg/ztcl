//! `ztcl c64`: the compiler of the 6502 subset of Tcl for the C64 and the
//! C128 (docs/dev/6502-plan.md).
//!
//! `check` runs the front end and the back end and prints each error with
//! the file and the line. `build` writes a `.prg` file, which a C64 or an
//! emulator loads with LOAD and starts with RUN, and prints the sizes.
//! `run` runs a script or a `.prg` file in the simulator with the output
//! of CHROUT on stdout, and exits with the code of the stop; `-sid` prints
//! each write to the SID with its cycle. `boards` lists the machines.
//! `ztcl nes` is the same code with the NES boards: a `Family` has what
//! differs.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Io = std.Io;
const tcl = @import("ztcl");
const m = tcl.m6502;
const front = tcl.subset;

/// What differs between `ztcl c64` and `ztcl nes`.
const Family = struct {
    name: []const u8,
    default: *const m.board.Board,
    nes: bool,
    usage: []const u8,
};

pub const usage =
    \\usage: ztcl c64 check FILE ?-board NAME?
    \\       ztcl c64 build FILE ?-board NAME? ?-o OUT?
    \\       ztcl c64 run FILE ?-board NAME? ?-max-cycles N? ?-sid?
    \\       ztcl c64 boards
    \\
    \\FILE is a script of the 6502 subset of Tcl, or a .prg file for run.
    \\The default board is c64; the other is c128. build writes a .prg file.
    \\run exits with 0 at the end of the script, 1 at an error, and 3 at the
    \\limit of cycles. For the NES, see ztcl nes.
    \\
;

pub const nes_usage =
    \\usage: ztcl nes check FILE ?-board NAME?
    \\       ztcl nes build FILE ?-board NAME? ?-o OUT?
    \\       ztcl nes run FILE ?-board NAME? ?-max-cycles N? ?-frames N?
    \\       ztcl nes boards
    \\
    \\FILE is a script of the 6502 subset of Tcl.
    \\The default board is nes; the others are nes-cnrom and nes-uxrom.
    \\build writes a .nes file. run exits with 0 at the end of the script, 1
    \\at an error, and 3 at the limit of cycles or frames. run prints the
    \\cost of the frames.
    \\
;

const c64_family: Family = .{ .name = "c64", .default = &m.board.c64, .nes = false, .usage = usage };
const nes_family: Family = .{ .name = "nes", .default = &m.board.nes, .nes = true, .usage = nes_usage };

const Opts = struct {
    file: ?[]const u8 = null,
    board: *const m.board.Board,
    out: ?[]const u8 = null,
    max_cycles: u64 = 1_000_000_000,
    sid: bool = false,
    frames: u64 = 0,
};

fn parseOpts(f: Family, args: []const [:0]const u8, out: *Io.Writer) !?Opts {
    var o: Opts = .{ .board = f.default };
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg: []const u8 = args[i];
        const value: ?[]const u8 = if (i + 1 < args.len) args[i + 1] else null;
        if (std.mem.eql(u8, arg, "-board") and value != null) {
            o.board = m.board.find(value.?) orelse {
                try out.print("no board \"{s}\": see ztcl {s} boards\n", .{ value.?, f.name });
                return null;
            };
            if (o.board.nes != f.nes) {
                try out.print("no board \"{s}\": see ztcl {s} boards\n", .{ value.?, f.name });
                return null;
            }
            i += 1;
        } else if (std.mem.eql(u8, arg, "-o") and value != null) {
            o.out = value;
            i += 1;
        } else if (std.mem.eql(u8, arg, "-max-cycles") and value != null) {
            o.max_cycles = std.fmt.parseInt(u64, value.?, 10) catch {
                try out.print("bad -max-cycles \"{s}\"\n", .{value.?});
                return null;
            };
            i += 1;
        } else if (std.mem.eql(u8, arg, "-frames") and value != null) {
            o.frames = std.fmt.parseInt(u64, value.?, 10) catch {
                try out.print("bad -frames \"{s}\"\n", .{value.?});
                return null;
            };
            i += 1;
        } else if (std.mem.eql(u8, arg, "-sid")) {
            o.sid = true;
        } else if (o.file == null and arg.len > 0 and arg[0] != '-') {
            o.file = arg;
        } else {
            try out.writeAll(f.usage);
            return null;
        }
    }
    if (o.file == null) {
        try out.writeAll(f.usage);
        return null;
    }
    return o;
}

/// Compiles the file of `o`, or prints its error. Null on an error.
fn compileFile(io: Io, a: std.mem.Allocator, path: []const u8, board: *const m.board.Board, out: *Io.Writer) !?m.gen.Image {
    const text = Io.Dir.cwd().readFileAlloc(io, path, a, .limited(16 << 20)) catch |e| {
        try out.print("cannot read {s}: {s}\n", .{ path, @errorName(e) });
        return null;
    };
    var d: front.Diag = .{};
    return m.gen.compile(a, board, text, &d) catch |e| switch (e) {
        error.Subset => {
            try out.print("{s}:{d}: {s}\n", .{ path, d.line, d.msg });
            return null;
        },
        else => return e,
    };
}

pub fn run(io: Io, a: std.mem.Allocator, args: []const [:0]const u8, out: *Io.Writer) !u8 {
    return runFamily(c64_family, io, a, args, out);
}

/// `ztcl nes`.
pub fn runNes(io: Io, a: std.mem.Allocator, args: []const [:0]const u8, out: *Io.Writer) !u8 {
    return runFamily(nes_family, io, a, args, out);
}

fn runFamily(f: Family, io: Io, a: std.mem.Allocator, args: []const [:0]const u8, out: *Io.Writer) !u8 {
    if (args.len == 0) {
        try out.writeAll(f.usage);
        return 2;
    }
    const sub: []const u8 = args[0];
    if (std.mem.eql(u8, sub, "boards")) {
        for (m.board.all) |b| {
            if (b.nes != f.nes) continue;
            if (b.nes) {
                try out.print("{s:<9} {s}, a .nes with the PRG ROM at ${x:0>4}\n", .{ b.name, b.what, b.load });
            } else {
                try out.print("{s:<9} {s}, a .prg at ${x:0>4}\n", .{ b.name, b.what, b.load });
            }
        }
        return 0;
    }
    const o = try parseOpts(f, args[1..], out) orelse return 2;
    if (std.mem.eql(u8, sub, "check")) {
        _ = try compileFile(io, a, o.file.?, o.board, out) orelse return 1;
        try out.print("{s}: ok for {s}\n", .{ o.file.?, o.board.name });
        return 0;
    }
    if (std.mem.eql(u8, sub, "build")) {
        const dest = o.out orelse try defaultOut(a, o.file.?, if (o.board.nes) ".nes" else ".prg");
        return buildPrg(io, a, o.board, o.file.?, dest, out);
    }
    if (std.mem.eql(u8, sub, "run")) return runFile(io, a, o, out);
    try out.writeAll(f.usage);
    return 2;
}

/// Compiles the script at `path` for `board` and writes the `.prg` file
/// `dest`, with a line of the sizes. `ztcl build` of a firmware project
/// for a 6502 board calls it too. Gives the exit code.
pub fn buildPrg(io: Io, a: std.mem.Allocator, board: *const m.board.Board, path: []const u8, dest: []const u8, out: *Io.Writer) !u8 {
    const img = try compileFile(io, a, path, board, out) orelse return 1;
    const prg = try img.prg(a);
    Io.Dir.cwd().writeFile(io, .{ .sub_path = dest, .data = prg }) catch |e| {
        try out.print("cannot write {s}: {s}\n", .{ dest, @errorName(e) });
        return 1;
    };
    try out.print("{s}: {s}, {d} bytes at ${x:0>4}, {d} bytes of static RAM, the stack below ${x:0>4}\n", .{
        dest, board.name, img.bytes.len, img.load, img.static_bytes, board.ram_end,
    });
    return 0;
}

fn runFile(io: Io, a: std.mem.Allocator, o: Opts, out: *Io.Writer) !u8 {
    var img: m.gen.Image = undefined;
    if (std.mem.endsWith(u8, o.file.?, ".prg")) {
        // A .prg of `ztcl c64 build`: the status byte is not known, so
        // the code of the stop is 0.
        const bytes = Io.Dir.cwd().readFileAlloc(io, o.file.?, a, .limited(64 << 10)) catch |e| {
            try out.print("cannot read {s}: {s}\n", .{ o.file.?, @errorName(e) });
            return 1;
        };
        if (bytes.len < 14) {
            try out.print("{s}: too short for a .prg\n", .{o.file.?});
            return 1;
        }
        const load = std.mem.readInt(u16, bytes[0..2], .little);
        img = .{ .load = load, .entry_addr = load + 12, .bytes = bytes[2..], .static_addr = 0, .static_bytes = 0 };
    } else {
        img = try compileFile(io, a, o.file.?, o.board, out) orelse return 1;
    }
    var sid: std.ArrayList(m.sim.SidWrite) = .empty;
    const r = try m.gen.simulate(a, img, .{ .max_cycles = o.max_cycles, .sid = if (o.sid) &sid else null, .max_frames = o.frames });
    try out.writeAll(r.out);
    if (img.nes) {
        if (r.out.len > 0 and r.out[r.out.len - 1] != '\n') try out.writeAll("\n");
        try out.print("frames {d}, worst frame {d} of 29780 cycles, {d} late, vblank use {d} of 2273 cycles, {d} bad writes\n", .{
            r.frames, r.work_max, r.late, r.vblank_max, r.bad,
        });
    }
    if (o.sid) {
        if (r.out.len > 0 and r.out[r.out.len - 1] != '\n') try out.writeAll("\n");
        for (sid.items) |w| try out.print("sid {d} ${x:0>4} ${x:0>2}\n", .{ w.cycle, o.board.sid + w.reg, w.value });
    }
    switch (r.stop) {
        .done => return if (img.static_addr != 0 and r.code != 0) 1 else 0,
        .cycles => {
            try out.print("\nstopped at the limit of {d} cycles\n", .{o.max_cycles});
            return 3;
        },
        .frames => {
            try out.print("stopped at the limit of {d} frames\n", .{o.frames});
            return 3;
        },
        else => {
            try out.print("\nthe simulator stopped: {s} at {d} cycles\n", .{ @tagName(r.stop), r.cycles });
            return 1;
        },
    }
}

fn defaultOut(a: std.mem.Allocator, file: []const u8, ext: []const u8) ![]const u8 {
    const stem = if (std.mem.endsWith(u8, file, ".tcl")) file[0 .. file.len - 4] else file;
    return std.mem.concat(a, u8, &.{ stem, ext });
}
