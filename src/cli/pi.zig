//! `ztcl pi`: the compiler of the subset of Tcl for the Raspberry Pi
//! Zero 2 W (docs/modules/pi.md).
//!
//! `check` runs the front end and prints each error with the file and
//! the line. `build` writes `kernel8.img` and `config.txt` into a
//! folder, the files of ztcl on the boot partition. `run` runs a script
//! in the simulator of the board, with the UART on stdout, and exits
//! with 0 at the end of the script, 1 at an error, and 3 at the limit.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Io = std.Io;
const tcl = @import("ztcl");
const pi = tcl.pizero;
const front = tcl.subset;

pub const usage =
    \\usage: ztcl pi check FILE
    \\       ztcl pi build FILE ?-o DIR?
    \\       ztcl pi run FILE ?-in TEXT? ?-drive PIN=0|1? ?-max-cycles N?
    \\
    \\FILE is a script of the subset of Tcl for the Raspberry Pi Zero 2 W
    \\(pizero2w). build writes DIR/kernel8.img and DIR/config.txt; DIR is
    \\FILE without .tcl, then -boot. Copy them with the firmware files of
    \\the Raspberry Pi (bootcode.bin, start.elf, fixup.dat) to the FAT
    \\partition of an SD card. run exits with 0 at the end of the script,
    \\1 at an error, and 3 at the instruction limit.
    \\
;

const Opts = struct {
    file: ?[]const u8 = null,
    out: ?[]const u8 = null,
    in: []const u8 = "",
    max_cycles: u64 = 2_000_000_000,
    drive: [28]pi.gen.Drive = undefined,
    ndrive: usize = 0,
};

fn parseOpts(args: []const [:0]const u8, out: *Io.Writer) !?Opts {
    var o: Opts = .{};
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg: []const u8 = args[i];
        const value: ?[]const u8 = if (i + 1 < args.len) args[i + 1] else null;
        if (std.mem.eql(u8, arg, "-o") and value != null) {
            o.out = value;
        } else if (std.mem.eql(u8, arg, "-in") and value != null) {
            o.in = value.?;
        } else if (std.mem.eql(u8, arg, "-max-cycles") and value != null) {
            o.max_cycles = std.fmt.parseInt(u64, value.?, 10) catch {
                try out.print("bad -max-cycles \"{s}\"\n", .{value.?});
                return null;
            };
        } else if (std.mem.eql(u8, arg, "-drive") and value != null) {
            const v = value.?;
            const eq = std.mem.indexOfScalar(u8, v, '=') orelse 0;
            const pin = std.fmt.parseInt(u6, v[0..eq], 10) catch 63;
            const lv = std.fmt.parseInt(u1, v[eq + 1 ..], 10) catch null;
            if (eq == 0 or pin >= pi.board.pins or lv == null or o.ndrive == o.drive.len) {
                try out.print("-drive needs PIN=0 or PIN=1 for a GPIO of 0 to 27\n", .{});
                return null;
            }
            o.drive[o.ndrive] = .{ .pin = pin, .level = lv.? };
            o.ndrive += 1;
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
fn compileFile(io: Io, a: std.mem.Allocator, path: []const u8, out: *Io.Writer) !?pi.gen.Image {
    const text = Io.Dir.cwd().readFileAlloc(io, path, a, .limited(16 << 20)) catch |e| {
        try out.print("cannot read {s}: {s}\n", .{ path, @errorName(e) });
        return null;
    };
    var d: front.Diag = .{};
    return pi.gen.compile(a, text, &d) catch |e| switch (e) {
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
    const o = try parseOpts(args[1..], out) orelse return 2;
    if (std.mem.eql(u8, sub, "check")) {
        _ = try compileFile(io, a, o.file.?, out) orelse return 1;
        try out.print("{s}: ok for {s}\n", .{ o.file.?, pi.board.name });
        return 0;
    }
    if (std.mem.eql(u8, sub, "build")) {
        const file = o.file.?;
        const stem = if (std.mem.endsWith(u8, file, ".tcl")) file[0 .. file.len - 4] else file;
        const dir = o.out orelse try std.mem.concat(a, u8, &.{ stem, "-boot" });
        return buildImage(io, a, file, dir, out);
    }
    if (std.mem.eql(u8, sub, "run")) {
        const img = try compileFile(io, a, o.file.?, out) orelse return 1;
        const r = try pi.gen.simulate(a, img, .{ .max_cycles = o.max_cycles, .in = o.in, .drive = o.drive[0..o.ndrive] });
        try out.writeAll(r.out);
        switch (r.stop) {
            .halt => return if (r.code == 0) 0 else 1,
            .cycles => {
                try out.print("\nstopped at the limit of {d} instructions\n", .{o.max_cycles});
                return 3;
            },
            else => {
                try out.print("\nthe simulator stopped: {s} at {d} instructions\n", .{ @tagName(r.stop), r.cycles });
                return 1;
            },
        }
    }
    try out.writeAll(usage);
    return 2;
}

/// Compiles the script at `path` and writes `dir/kernel8.img` and
/// `dir/config.txt`, with a line of the sizes. Gives the exit code.
pub fn buildImage(io: Io, a: std.mem.Allocator, path: []const u8, dir: []const u8, out: *Io.Writer) !u8 {
    const img = try compileFile(io, a, path, out) orelse return 1;
    const cwd = Io.Dir.cwd();
    cwd.createDirPath(io, dir) catch |e| {
        try out.print("cannot make {s}: {s}\n", .{ dir, @errorName(e) });
        return 1;
    };
    for ([_][2][]const u8{ .{ "kernel8.img", img.bytes }, .{ "config.txt", pi.board.config_txt } }) |f| {
        const dest = try std.fs.path.join(a, &.{ dir, f[0] });
        cwd.writeFile(io, .{ .sub_path = dest, .data = f[1] }) catch |e| {
            try out.print("cannot write {s}: {s}\n", .{ dest, @errorName(e) });
            return 1;
        };
    }
    try out.print("{s}/kernel8.img: {s}, {d} bytes (code {d}, data {d}), {d} bytes of static data\n", .{
        dir, pi.board.name, img.bytes.len, img.code_bytes, img.data_bytes, img.static_bytes,
    });
    return 0;
}
