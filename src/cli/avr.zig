//! `ztcl avr`: the compiler of the AVR subset of Tcl (docs/avr.md).
//!
//! `check` runs the front end and prints each error with the file and
//! the line. `build` writes an Intel HEX file for avrdude and prints the
//! sizes. `run` runs a script or a HEX file in the simulator of the
//! board, with the UART0 on stdout, and exits with the code of the stop.
//! `boards` lists the boards.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Io = std.Io;
const tcl = @import("ztcl");
const avr = tcl.avr;
const front = tcl.subset;

pub const usage =
    \\usage: ztcl avr check FILE ?-board NAME?
    \\       ztcl avr build FILE ?-board NAME? ?-o OUT.hex? ?-list?
    \\       ztcl avr run FILE ?-board NAME? ?-in TEXT? ?-adc CHANNEL=VALUE? ?-drive PIN=0|1[@MS]? ?-max-cycles N? ?-pins? ?-lcd?
    \\       ztcl avr boards
    \\
    \\FILE is a script of the AVR subset of Tcl, or a .hex file for run.
    \\The default board is mega2560. run exits with 0 at the end of the
    \\script, 1 at an error, and 3 at the cycle limit.
    \\
;

const Opts = struct {
    file: ?[]const u8 = null,
    board: *const avr.board.Board = &avr.board.mega2560,
    out: ?[]const u8 = null,
    list: bool = false,
    in: []const u8 = "",
    adc: [16]u16 = @splat(0),
    max_cycles: u64 = 1_000_000_000,
    pins: bool = false,
    lcd: bool = false,
    drive: [256]avr.gen.Drive = undefined,
    ndrive: usize = 0,
};

fn parseOpts(args: []const [:0]const u8, out: *Io.Writer) !?Opts {
    var o: Opts = .{};
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg: []const u8 = args[i];
        const value: ?[]const u8 = if (i + 1 < args.len) args[i + 1] else null;
        if (std.mem.eql(u8, arg, "-board") and value != null) {
            o.board = avr.board.find(value.?) orelse {
                try out.print("no board \"{s}\": see ztcl avr boards\n", .{value.?});
                return null;
            };
        } else if (std.mem.eql(u8, arg, "-o") and value != null) {
            o.out = value;
        } else if (std.mem.eql(u8, arg, "-in") and value != null) {
            o.in = value.?;
        } else if (std.mem.eql(u8, arg, "-max-cycles") and value != null) {
            o.max_cycles = std.fmt.parseInt(u64, value.?, 10) catch {
                try out.print("bad -max-cycles \"{s}\"\n", .{value.?});
                return null;
            };
        } else if (std.mem.eql(u8, arg, "-adc") and value != null) {
            const eq = std.mem.indexOfScalar(u8, value.?, '=') orelse {
                try out.print("-adc needs CHANNEL=VALUE\n", .{});
                return null;
            };
            const ch = std.fmt.parseInt(u8, value.?[0..eq], 10) catch 255;
            const v = std.fmt.parseInt(u16, value.?[eq + 1 ..], 10) catch 0xffff;
            if (ch >= 16 or v > 1023) {
                try out.print("-adc needs a channel 0 to 15 and a value 0 to 1023\n", .{});
                return null;
            }
            o.adc[ch] = v;
        } else if (std.mem.eql(u8, arg, "-drive") and value != null) {
            // PIN=LEVEL, or PIN=LEVEL@MS from MS ms of the run.
            const eq = std.mem.indexOfScalar(u8, value.?, '=') orelse 0;
            const amp = std.mem.indexOfScalar(u8, value.?, '@') orelse value.?.len;
            const pin = std.fmt.parseInt(u8, value.?[0..eq], 10) catch 255;
            const lv = if (eq < amp) std.fmt.parseInt(u1, value.?[eq + 1 .. amp], 10) catch null else null;
            const at = if (amp < value.?.len) std.fmt.parseInt(u32, value.?[amp + 1 ..], 10) catch null else 0;
            if (eq == 0 or pin >= o.board.pins.len or lv == null or at == null or o.ndrive == o.drive.len) {
                try out.print("-drive needs PIN=0 or PIN=1, or PIN=LEVEL@MS, for a pin of the board\n", .{});
                return null;
            }
            o.drive[o.ndrive] = .{ .pin = pin, .level = lv.?, .at = at.? };
            o.ndrive += 1;
        } else if (std.mem.eql(u8, arg, "-list")) {
            o.list = true;
            continue;
        } else if (std.mem.eql(u8, arg, "-pins")) {
            o.pins = true;
        } else if (std.mem.eql(u8, arg, "-lcd")) {
            o.lcd = true;
            continue;
        } else if (o.file == null and arg.len > 0 and arg[0] != '-') {
            o.file = arg;
            continue;
        } else {
            try out.writeAll(usage);
            return null;
        }
        i += 1;
    }
    if (o.file == null) {
        try out.writeAll(usage);
        return null;
    }
    return o;
}

/// Compiles the file of `o`, or prints its error. Null on an error.
fn compileFile(io: Io, a: std.mem.Allocator, o: Opts, out: *Io.Writer) !?avr.gen.Image {
    const path = o.file.?;
    const text = Io.Dir.cwd().readFileAlloc(io, path, a, .limited(16 << 20)) catch |e| {
        try out.print("cannot read {s}: {s}\n", .{ path, @errorName(e) });
        return null;
    };
    var d: front.Diag = .{};
    return avr.gen.compile(a, o.board, text, &d) catch |e| switch (e) {
        error.Subset => {
            try out.print("{s}:{d}: {s}\n", .{ path, d.line, d.msg });
            return null;
        },
        else => return e,
    };
}

pub fn run(io: Io, a: std.mem.Allocator, args: []const [:0]const u8, out: *Io.Writer) !u8 {
    if (args.len == 0) {
        try out.writeAll(usage);
        return 2;
    }
    const sub: []const u8 = args[0];
    if (std.mem.eql(u8, sub, "boards")) {
        for (avr.board.all) |b| try out.print("{s:<10} {s}, {d} pins\n", .{ b.name, b.what, b.pins.len });
        return 0;
    }
    const o = try parseOpts(args[1..], out) orelse return 2;
    if (std.mem.eql(u8, sub, "check")) {
        _ = try compileFile(io, a, o, out) orelse return 1;
        try out.print("{s}: ok for {s}\n", .{ o.file.?, o.board.name });
        return 0;
    }
    if (std.mem.eql(u8, sub, "build")) {
        const dest = o.out orelse try defaultOut(a, o.file.?);
        return buildHex(io, a, o.board, o.file.?, dest, o.list, out);
    }
    if (std.mem.eql(u8, sub, "run")) {
        return runFile(io, a, o, out);
    }
    try out.writeAll(usage);
    return 2;
}

/// Compiles the script at `path` for `board` and writes the Intel HEX
/// file `dest`, with a line of the sizes. `ztcl build` of a firmware
/// project calls it too. Gives the exit code.
pub fn buildHex(io: Io, a: std.mem.Allocator, board: *const avr.board.Board, path: []const u8, dest: []const u8, list: bool, out: *Io.Writer) !u8 {
    const o: Opts = .{ .board = board, .file = path };
    {
        const img = try compileFile(io, a, o, out) orelse return 1;
        const mcu = o.board.mcu;
        const bytes = try a.alloc(u8, img.words.len * 2);
        for (img.words, 0..) |w, i| std.mem.writeInt(u16, bytes[i * 2 ..][0..2], w, .little);
        var aw: Io.Writer.Allocating = .init(a);
        try avr.hex.write(&aw.writer, bytes);
        Io.Dir.cwd().writeFile(io, .{ .sub_path = dest, .data = aw.written() }) catch |e| {
            try out.print("cannot write {s}: {s}\n", .{ dest, @errorName(e) });
            return 1;
        };
        try out.print("{s}: {s}, flash {d} of {d} bytes (code {d}, data {d}), SRAM {d} of {d} bytes for the globals\n", .{
            dest,              o.board.name,
            img.words.len * 2, mcu.flash_words * 2,
            img.code_bytes,    img.data_bytes,
            img.static_bytes,  mcu.data_size - mcu.ram_start,
        });
        if (list) try avr.dis.list(out, img.words, 0);
        return 0;
    }
}

fn runFile(io: Io, a: std.mem.Allocator, o: Opts, out: *Io.Writer) !u8 {
    {
        var words: []const u16 = undefined;
        if (std.mem.endsWith(u8, o.file.?, ".hex")) {
            const text = Io.Dir.cwd().readFileAlloc(io, o.file.?, a, .limited(16 << 20)) catch |e| {
                try out.print("cannot read {s}: {s}\n", .{ o.file.?, @errorName(e) });
                return 1;
            };
            const flash = try a.alloc(u8, o.board.mcu.flash_words * 2);
            @memset(flash, 0xff);
            const end = avr.hex.read(text, flash) catch |e| {
                try out.print("{s}: bad HEX file: {s}\n", .{ o.file.?, @errorName(e) });
                return 1;
            };
            const w = try a.alloc(u16, (end + 1) / 2);
            for (w, 0..) |*x, i| x.* = std.mem.readInt(u16, flash[i * 2 ..][0..2], .little);
            words = w;
        } else {
            const img = try compileFile(io, a, o, out) orelse return 1;
            words = img.words;
        }
        var trace: std.ArrayList(avr.sim.Write) = .empty;
        const r = try avr.gen.simulate(a, o.board, words, .{
            .max_cycles = o.max_cycles,
            .in = o.in,
            .adc = o.adc,
            .trace = if (o.pins) &trace else null,
            .drive = o.drive[0..o.ndrive],
        });
        try out.writeAll(r.out);
        if (o.pins) try printPins(out, o.board, trace.items);
        if (o.lcd) {
            // The text of the display at the end of the run, in a frame.
            if (r.lcd) |lines| {
                try out.writeAll("\n+----------------+\n");
                for (lines) |l| try out.print("|{s}|\n", .{&l});
                try out.writeAll("+----------------+\n");
                if (r.gdram) |gd| try printGraphics(out, &gd);
                if (r.lcd_bad != 0) try out.print("the display did not know {d} frames\n", .{r.lcd_bad});
            } else try out.print("\n{s} has no display\n", .{o.board.name});
        }
        switch (r.stop) {
            .sleep => return if (r.code == 0) 0 else 1,
            .cycles => {
                try out.print("\nstopped at the limit of {d} cycles\n", .{o.max_cycles});
                return 3;
            },
            else => {
                try out.print("\nthe simulator stopped: {s} at {d} cycles\n", .{ @tagName(r.stop), r.cycles });
                return 1;
            },
        }
    }
}

fn defaultOut(a: std.mem.Allocator, file: []const u8) ![]const u8 {
    const stem = if (std.mem.endsWith(u8, file, ".tcl")) file[0 .. file.len - 4] else file;
    return std.mem.concat(a, u8, &.{ stem, ".hex" });
}

/// Each change of a PORTx bit of a pin, as `ms PIN 0|1`.
fn rule(out: *Io.Writer) !void {
    try out.writeAll("+");
    for (0..128) |_| try out.writeAll("-");
    try out.writeAll("+\n");
}

/// The 128x64 pixels of the graphics, two rows to a line of text.
fn printGraphics(out: *Io.Writer, gd: *const [64][16]u8) !void {
    const on = struct {
        fn at(g: *const [64][16]u8, x: usize, y: usize) bool {
            return (g[y][x / 8] >> @intCast(7 - x % 8)) & 1 != 0;
        }
    }.at;
    try rule(out);
    var y: usize = 0;
    while (y < 64) : (y += 2) {
        try out.writeAll("|");
        for (0..128) |x| {
            const top = on(gd, x, y);
            const bot = on(gd, x, y + 1);
            try out.writeAll(if (top and bot) "\u{2588}" else if (top) "\u{2580}" else if (bot) "\u{2584}" else " ");
        }
        try out.writeAll("|\n");
    }
    try rule(out);
}

fn printPins(out: *Io.Writer, b: *const avr.board.Board, trace: []const avr.sim.Write) !void {
    var last: [0x10c]u8 = @splat(0);
    const per_ms = b.f_cpu / 1000;
    for (trace) |w| {
        if (w.addr >= last.len) continue;
        const before = last[w.addr];
        last[w.addr] = w.value;
        for (b.pins, 0..) |p, n| {
            const port: u16 = @backingInt(p.port) + 2;
            if (port != w.addr) continue;
            const m: u8 = @as(u8, 1) << p.bit;
            if ((before ^ w.value) & m != 0) {
                try out.print("{d} ms: pin {d} {d}\n", .{ w.cycle / per_ms, n, @intFromBool(w.value & m != 0) });
            }
        }
    }
}
