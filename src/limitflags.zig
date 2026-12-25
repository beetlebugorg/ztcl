//! The limit flags of threads, for each program that embeds ztcl
//! (ztcl#1269): the `ztcl` program, `ztk`, and a built program. `parse`
//! reads one flag and its value into `thread.Limits`, with the same
//! names, ranges, and errors in each program. `usage` is the lines of
//! the help, and `flags` the names, for the list of the flags that read
//! a value. `bytes` reads the value of each flag that is a size, those of
//! this file, `--mem` and `--gpu-memory` of the `ztcl` program, and
//! `-max-mem` of `ztcl compile`: a number of bytes, or a number with K, M,
//! or G for units of 1,024.
//!
//! A script has no command that raises one of these limits: only the
//! embedder sets them, before it turns on the capability `thread`.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const thread = @import("thread.zig");

pub const Limits = thread.Limits;

/// The names of the flags. Each one reads the next word.
pub const flags = [_][]const u8{
    "--threads",
    "--threads-process",
    "--threads-vm",
    "--thread-compute",
    "--thread-mem",
    "--threads-compute",
    "--threads-mem",
};

/// The lines of the help, one for each flag of `flags`.
pub const usage =
    \\  --threads N           the most threads at one time at the level interp (default: 256)
    \\  --threads-process N   the most threads at the level process (default: 32)
    \\  --threads-vm N        the most threads at the level vm (default: 4)
    \\  --thread-compute N    the compute limit of one thread
    \\  --thread-mem BYTES    the memory limit of one thread
    \\  --threads-compute N   the compute limit of all threads
    \\  --threads-mem BYTES   the memory limit of all threads
    \\
;

/// True for a flag of `flags`.
pub fn isFlag(arg: []const u8) bool {
    for (flags) |f| if (std.mem.eql(u8, arg, f)) return true;
    return false;
}

pub const Error = error{ InvalidCharacter, Overflow, UnknownFlag };

/// The most threads of one level that a flag can set.
pub const max_count: u32 = 1 << 16;

/// Sets the limits of a text of flags and values, such as
/// `--threads 64 --threads-process 4`: the `limits` line of the manifest
/// of a program (`ztcl build`, `ztk bundle`).
pub fn parseText(lim: *Limits, text: []const u8) Error!void {
    var words = std.mem.tokenizeAny(u8, text, " \t");
    while (words.next()) |flag| {
        const value = words.next() orelse return error.InvalidCharacter;
        try parse(lim, flag, value);
    }
}

/// The bytes of a size: `65536`, `64K`, `32M`, or `2G`. A unit is 1,024
/// times the one before it, and a small letter is the same.
pub fn bytes(text: []const u8) Error!usize {
    const last = if (text.len == 0) 0 else std.ascii.toUpper(text[text.len - 1]);
    const shift: u6 = switch (last) {
        'K' => 10,
        'M' => 20,
        'G' => 30,
        else => 0,
    };
    const n = try std.fmt.parseInt(u64, text[0 .. text.len - @intFromBool(shift > 0)], 10);
    return std.math.cast(usize, try std.math.mul(u64, n, @as(u64, 1) << shift)) orelse error.Overflow;
}

/// What the value of `flag` must be, for the text of an error.
pub fn need(flag: []const u8) []const u8 {
    const size = std.mem.endsWith(u8, flag, "mem") or std.mem.endsWith(u8, flag, "memory");
    return if (size) "a size in bytes, or a number with K, M, or G such as 64M" else "a whole number";
}

/// Sets the limit of the flag `arg` from `value` in `lim`. A count above
/// `max_count` gives `max_count`. A value that is no number gives
/// `error.InvalidCharacter`, and a flag that is not in `flags` gives
/// `error.UnknownFlag`.
pub fn parse(lim: *Limits, arg: []const u8, value: []const u8) Error!void {
    const eql = std.mem.eql;
    if (eql(u8, arg, "--thread-mem")) {
        lim.mem_limit = try bytes(value);
        return;
    }
    if (eql(u8, arg, "--threads-mem")) {
        lim.total_mem = try bytes(value);
        return;
    }
    const n = try std.fmt.parseInt(u64, value, 10);
    const count: u32 = @intCast(@min(n, max_count));
    if (eql(u8, arg, "--threads")) {
        lim.max_threads = count;
    } else if (eql(u8, arg, "--threads-process")) {
        lim.max_process = count;
    } else if (eql(u8, arg, "--threads-vm")) {
        lim.max_vm = count;
    } else if (eql(u8, arg, "--thread-compute")) {
        lim.compute_limit = n;
    } else if (eql(u8, arg, "--threads-compute")) {
        lim.total_compute = n;
    } else return error.UnknownFlag;
}

test "limitflags: a size has a unit of 1,024 or none" {
    const good = .{
        .{ "0", 0 },          .{ "1000", 1000 },    .{ "64K", 64 << 10 },
        .{ "32M", 32 << 20 }, .{ "32m", 32 << 20 }, .{ "2G", 2 << 30 },
    };
    inline for (good) |g| try std.testing.expectEqual(@as(usize, g[1]), try bytes(g[0]));
    for ([_][]const u8{ "", "M", "1.5M", "32MB", "32 M", "1T", "M32" }) |bad| {
        try std.testing.expectError(error.InvalidCharacter, bytes(bad));
    }
    try std.testing.expectError(error.Overflow, bytes("99999999999999999999"));
    try std.testing.expectError(error.Overflow, bytes("18446744073709551615K"));
    var lim: Limits = .{};
    try parseText(&lim, "--thread-mem 64M --threads-mem 1G");
    try std.testing.expectEqual(@as(usize, 64 << 20), lim.mem_limit);
    try std.testing.expectEqual(@as(usize, 1 << 30), lim.total_mem);
    // A count has no unit.
    try std.testing.expectError(error.InvalidCharacter, parse(&lim, "--threads", "1K"));
}

test "limitflags: a text of flags sets each limit" {
    var lim: Limits = .{};
    try parseText(&lim, "--threads 64  --threads-process 4\t--thread-mem 1000");
    try std.testing.expectEqual(@as(u32, 64), lim.max_threads);
    try std.testing.expectEqual(@as(u32, 4), lim.max_process);
    try std.testing.expectEqual(@as(usize, 1000), lim.mem_limit);
    try std.testing.expectError(error.InvalidCharacter, parseText(&lim, "--threads"));
    try std.testing.expectError(error.UnknownFlag, parseText(&lim, "--threadz 3"));
    try parseText(&lim, "");
}

test "limitflags: each flag sets its limit, and the help has a line for each" {
    var lim: Limits = .{};
    try std.testing.expectEqual(@as(u32, 256), lim.max_threads);
    try std.testing.expectEqual(@as(u32, 32), lim.max_process);
    try std.testing.expectEqual(@as(u32, 4), lim.max_vm);
    try parse(&lim, "--threads", "3");
    try parse(&lim, "--threads-process", "2");
    try parse(&lim, "--threads-vm", "1");
    try parse(&lim, "--thread-compute", "1000");
    try parse(&lim, "--thread-mem", "65536");
    try parse(&lim, "--threads-compute", "5000");
    try parse(&lim, "--threads-mem", "131072");
    try std.testing.expectEqual(@as(u32, 3), lim.maxOf(.interp));
    try std.testing.expectEqual(@as(u32, 2), lim.maxOf(.process));
    try std.testing.expectEqual(@as(u32, 1), lim.maxOf(.vm));
    try std.testing.expectEqual(@as(?u64, 1000), lim.compute_limit);
    try std.testing.expectEqual(@as(usize, 65536), lim.mem_limit);
    try std.testing.expectEqual(@as(u64, 5000), lim.total_compute);
    try std.testing.expectEqual(@as(usize, 131072), lim.total_mem);
    try parse(&lim, "--threads", "99999999");
    try std.testing.expectEqual(max_count, lim.max_threads);
    try std.testing.expectError(error.InvalidCharacter, parse(&lim, "--threads", "x"));
    try std.testing.expectError(error.UnknownFlag, parse(&lim, "--thread", "1"));
    for (flags) |f| {
        try std.testing.expect(isFlag(f));
        var buf: [32]u8 = undefined;
        const line = try std.fmt.bufPrint(&buf, "  {s} ", .{f});
        try std.testing.expect(std.mem.indexOf(u8, usage, line) != null);
    }
}
