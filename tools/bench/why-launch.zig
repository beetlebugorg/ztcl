//! Starts a program many times, and prints the times and the peak memory
//! of each run: the launcher of `tools/bench/why-numbers.tcl`.
//!
//!   zig build-exe -OReleaseSmall tools/bench/why-launch.zig
//!   why-launch RUNS PROGRAM ?ARG ...?
//!
//! Each run prints one line with three numbers: the microseconds from the
//! start of the process to the first byte of its standard output, the
//! microseconds to its exit, and its peak resident memory in KiB.
//!
//! The peak comes from `wait4`. Linux counts the memory that a process has
//! before `execve` in the peak of the process. A child of this small
//! program has about 0.4 MiB there, so the peak of each larger program
//! is its own. A child of a large program would show the memory of its
//! parent.
//!
//! The standard error of the program goes to the standard error of the
//! launcher. A run with no output, or with an exit code other than 0,
//! stops the launcher with the exit code 1.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Io = std.Io;

fn micros(io: Io) i64 {
    return @intCast(@divTrunc(Io.Clock.awake.now(io).toNanoseconds(), 1000));
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 3) {
        std.debug.print("usage: why-launch RUNS PROGRAM ?ARG ...?\n", .{});
        std.process.exit(2);
    }
    const runs = try std.fmt.parseInt(usize, args[1], 10);
    var out_buf: [256]u8 = undefined;
    var fw: Io.File.Writer = .init(.stdout(), io, &out_buf);
    const out = &fw.interface;
    for (0..runs) |_| {
        const start = micros(io);
        var child = try std.process.spawn(io, .{
            .argv = args[2..],
            .stdin = .ignore,
            .stdout = .pipe,
            .request_resource_usage_statistics = true,
        });
        var buf: [4096]u8 = undefined;
        var first: ?i64 = null;
        while (true) {
            const n = child.stdout.?.readStreaming(io, &.{&buf}) catch |err| switch (err) {
                error.EndOfStream => break,
                else => return err,
            };
            if (n > 0 and first == null) first = micros(io) - start;
        }
        const term = try child.wait(io);
        const end = micros(io) - start;
        if (first == null or term != .exited or term.exited != 0) {
            std.debug.print("why-launch: {s} gave no output or failed\n", .{args[2]});
            std.process.exit(1);
        }
        const rss = child.resource_usage_statistics.getMaxRss() orelse 0;
        try out.print("{d} {d} {d}\n", .{ first.?, end, rss / 1024 });
        try out.flush();
    }
}
