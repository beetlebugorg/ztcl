//! The cost of a fresh interpreter: `zig build interp-cost`.
//!
//! It prints four lines, `NAME VALUE`:
//!
//! - `init-us`: the median time of `Interp.init` and `Interp.deinit`, in
//!   microseconds, over 1,000 interpreters after 100 that do not count;
//! - `eval-us`: the same with one `eval` of `expr {6 * 7}` between them;
//! - `heap-kib`: the memory that the memory limit counts in an
//!   interpreter after that `eval`, in KiB;
//! - `resident-kib`: the growth of the peak resident memory of the
//!   process for each of 1,000 live interpreters after that `eval`, in
//!   KiB. Windows has no such line.
//!
//! The interpreter has the default options, as an embedder gets it: the
//! JIT is on where the build has it.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Io = std.Io;
const tcl = @import("ztcl");

const count = 1000;
const warm = 100;
const script = "expr {6 * 7}";

fn nanos(io: Io) i64 {
    return @intCast(Io.Clock.awake.now(io).toNanoseconds());
}

/// The median time in microseconds of an interpreter, from its init to
/// its deinit.
fn cost(io: Io, gpa: std.mem.Allocator, eval: bool) !f64 {
    var times: [count]i64 = undefined;
    for (0..warm + count) |i| {
        const start = nanos(io);
        var it: tcl.Interp = undefined;
        try it.init(gpa);
        if (eval) _ = try it.eval(script);
        it.deinit();
        if (i >= warm) times[i - warm] = nanos(io) - start;
    }
    std.mem.sort(i64, &times, {}, std.sort.asc(i64));
    return @as(f64, @floatFromInt(times[count / 2])) / 1000;
}

/// The peak resident memory of this process in bytes. Linux gives it in
/// KiB, and macOS in bytes.
fn peak() usize {
    const max: usize = @intCast(std.posix.getrusage(0).maxrss);
    return if (@import("builtin").os.tag == .linux) max * 1024 else max;
}

pub fn main(init: std.process.Init) !void {
    const gpa = std.heap.smp_allocator;
    const io = init.io;
    var buf: [512]u8 = undefined;
    var fw: Io.File.Writer = .init(.stdout(), io, &buf);
    const out = &fw.interface;
    try out.print("init-us {d:.1}\n", .{try cost(io, gpa, false)});
    try out.print("eval-us {d:.1}\n", .{try cost(io, gpa, true)});

    const windows = @import("builtin").os.tag == .windows;
    const its = try gpa.alloc(tcl.Interp, count);
    defer gpa.free(its);
    const before = if (windows) 0 else peak();
    for (its) |*it| {
        try it.init(gpa);
        _ = try it.eval(script);
    }
    const after = if (windows) 0 else peak();
    try out.print("heap-kib {d:.1}\n", .{@as(f64, @floatFromInt(its[0].counter.used)) / 1024});
    if (!windows) try out.print("resident-kib {d:.1}\n", .{@as(f64, @floatFromInt(after - before)) / 1024 / count});
    try out.flush();
    for (its) |*it| it.deinit();
}
