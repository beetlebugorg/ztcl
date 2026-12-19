//! `ztcl::sysinfo`: the numbers of the host, read only, behind the
//! capability `sysinfo` (ztcl#1413, docs/modules/sysinfo.md).
//!
//!   ztcl::sysinfo sample ?-parts LIST? ?-gpu BOOL? ?-detail PIDS? ?-interval MS?
//!
//! One call gives one sample of the machine as a dict: `os`, `host`,
//! `uptime`, `cpu`, `mem`, `procs`, `disks`, `fs`, `net`, `gpus`,
//! `sensors`, `power`, `os_extra`, and `missing`. The keys and the units
//! are the ones of the record of Dark Alley, the first user
//! (docs/dev/sysinfo.md has the table):
//!
//!   - A counter stays raw and grows from the boot: CPU time in ns,
//!     bytes, packets, operations. The caller computes the rates from two
//!     samples, so a replay of saved samples gives the same rates.
//!   - The units are fixed: ns, bytes, mC, mW, µJ, MHz.
//!   - `procs` is one table, `{cols {NAME ...} rows {{VALUE ...} ...}}`,
//!     one list for each process, so 2,000 processes cost no dict each.
//!     A cell that the OS refuses (a process of another user) is empty.
//!   - A field that the OS cannot give is absent, and `missing` maps its
//!     name to the reason, in one line.
//!
//! `-parts` picks the fields, so a caller that needs only the OS asks
//! for `-parts os`. `-gpu 1` adds the GPU time of each process, and
//! `-detail PIDS` adds the command line of those processes: the two slow
//! parts. `-interval` is the time between two samples of the caller; a
//! backend that has to measure a rate itself uses it, and macOS needs
//! none.
//!
//! This file has the command, the options, and the dict builder. Each OS
//! has its backend file (`sysinfo_macos.zig`, `sysinfo_linux.zig`); an OS with no backend
//! gives `os` and a reason for each other field. The command only reads:
//! it opens no file of the root folder and changes nothing. It charges
//! one compute unit for each process and each part. Its output depends on
//! the host, so it stays off by default (rule 4 of AGENTS.md).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const Interp = interp.Interp;
const Value = value.Value;
const Error = interp.Error;
const Cmd = interp.Cmd;
const Allocator = std.mem.Allocator;

pub const Part = enum { os, host, uptime, cpu, mem, procs, disks, fs, net, gpus, sensors, power, os_extra };

pub const Options = struct {
    parts: std.EnumSet(Part) = .full,
    gpu: bool = false,
    detail: []const i64 = &.{},
    interval_ms: i64 = 1000,

    pub fn isDetail(o: Options, pid: i64) bool {
        return std.mem.indexOfScalar(i64, o.detail, pid) != null;
    }
};

/// A dict that a backend fills: keys and values in order. Each key is
/// copied, so a backend can pass a name from a buffer of its own.
pub const Dict = struct {
    a: Allocator,
    items: std.ArrayList(Value) = .empty,

    pub fn init(a: Allocator) Dict {
        return .{ .a = a };
    }

    pub fn put(d: *Dict, k: []const u8, v: Value) Allocator.Error!void {
        try d.items.append(d.a, .{ .str = try d.a.dupe(u8, k) });
        try d.items.append(d.a, v);
    }

    pub fn int(d: *Dict, k: []const u8, v: anytype) Allocator.Error!void {
        try d.put(k, intValue(v));
    }

    pub fn real(d: *Dict, k: []const u8, v: f64) Allocator.Error!void {
        try d.put(k, .{ .double = v });
    }

    pub fn text(d: *Dict, k: []const u8, s: []const u8) Allocator.Error!void {
        try d.put(k, .{ .str = try d.a.dupe(u8, s) });
    }

    pub fn sub(d: *Dict, k: []const u8, inner: *Dict) Allocator.Error!void {
        try d.put(k, try inner.done());
    }

    pub fn len(d: *const Dict) usize {
        return d.items.items.len / 2;
    }

    pub fn done(d: *Dict) Allocator.Error!Value {
        return value.newList(d.a, d.items.items);
    }
};

/// An integer value; a count past the range of a Tcl integer stays at
/// its top.
pub fn intValue(v: anytype) Value {
    const T = @TypeOf(v);
    if (@typeInfo(T) == .comptime_int) return .{ .int = v };
    if (@typeInfo(T).int.signedness == .unsigned and @bitSizeOf(T) >= 64) return .{ .int = @intCast(@min(v, std.math.maxInt(i64))) };
    return .{ .int = @intCast(v) };
}

/// The state of one call: the options, the record, and the reasons.
pub const Ctx = struct {
    it: *Interp,
    a: Allocator,
    opts: Options,
    out: Dict,
    missing: Dict,

    pub fn want(x: *const Ctx, p: Part) bool {
        return x.opts.parts.contains(p);
    }

    /// Gives the reason of a field, or of a key of a field as `cpu.freq`.
    pub fn miss(x: *Ctx, field: []const u8, reason: []const u8) Allocator.Error!void {
        try x.missing.text(field, reason);
    }

    pub fn charge(x: *Ctx, units: u64) Error!void {
        try x.it.spendUnits(units);
    }
};

const backend = if (builtin.os.tag == .macos) @import("sysinfo_macos.zig") else if (builtin.os.tag == .linux) @import("sysinfo_linux.zig") else struct {
    pub fn fill(x: *Ctx) Error!void {
        const issue = switch (builtin.os.tag) {
            .linux => "ztcl#1413",
            .windows => "ztcl#1415",
            else => "",
        };
        inline for (@typeInfo(Part).@"enum".field_names) |n| {
            const p = @field(Part, n);
            if (p != .os and x.want(p)) {
                if (issue.len > 0)
                    try x.miss(n, "ztcl::sysinfo has no backend for this OS yet: " ++ issue)
                else
                    try x.miss(n, "ztcl::sysinfo has no backend for this OS");
            }
        }
    }
};

/// The name of the OS of the host: `linux`, `macos`, `windows`, or the
/// name of the Zig target.
pub fn osName() []const u8 {
    return switch (builtin.os.tag) {
        .macos => "macos",
        .linux => "linux",
        .windows => "windows",
        else => @tagName(builtin.os.tag),
    };
}

pub fn register(it: *Interp) Allocator.Error!void {
    try it.register("ztcl::sysinfo", cmdSysinfo);
    try it.register("ztcl::sysinfo::sample", cmdSample);
}

/// The ensemble. `ztcl::sysinfo` exists with the capability `sysinfo`
/// or `signal` (src/sysinfo_signal.zig), and offers the subcommands of
/// the ones that are on: each is a command `ztcl::sysinfo::NAME`.
pub fn cmdSysinfo(it: *Interp, argv: []const Value, cmd: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("ztcl::sysinfo subcommand ?arg ...?");
    const sub = try it.str(argv[1]);
    const all = [_][]const u8{ "nice", "sample", "signal" };
    var have: [all.len]?*interp.Command = undefined;
    var hit: ?usize = null;
    var hits: usize = 0;
    for (all, 0..) |name, i| {
        var buf: [40]u8 = undefined;
        have[i] = it.findCommand(std.fmt.bufPrint(&buf, "::ztcl::sysinfo::{s}", .{name}) catch unreachable);
        if (have[i] == null or sub.len == 0 or !std.mem.startsWith(u8, name, sub)) continue;
        // A unique prefix names the subcommand.
        hit = i;
        hits += 1;
    }
    if (hits == 1) {
        const i = hit.?;
        if (std.mem.eql(u8, all[i], "sample") and argv.len % 2 != 0) return it.wrongArgs("ztcl::sysinfo sample ?-parts list? ?-gpu boolean? ?-detail pids? ?-interval ms?");
        return it.call(have[i].?, argv[1..], cmd);
    }
    // The error lists the subcommands of the capabilities that are on.
    // Tcl's form: "a", "a or b", "a, b, or c".
    var on: [all.len][]const u8 = undefined;
    var n: usize = 0;
    for (all, have) |name, c| if (c != null) {
        on[n] = name;
        n += 1;
    };
    var list: std.ArrayList(u8) = .empty;
    defer list.deinit(it.alloc());
    for (on[0..n], 0..) |name, i| {
        if (i > 0) try list.appendSlice(it.alloc(), if (n == 2) " or " else if (i + 1 == n) ", or " else ", ");
        try list.appendSlice(it.alloc(), name);
    }
    return it.failCode(try std.fmt.allocPrint(it.alloc(), "TCL LOOKUP SUBCOMMAND {s}", .{sub}), "unknown or ambiguous subcommand \"{s}\": must be {s}", .{ sub, list.items });
}

const usage = "ztcl::sysinfo::sample ?-parts list? ?-gpu boolean? ?-detail pids? ?-interval ms?";

fn cmdSample(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len % 2 != 1) return it.wrongArgs(usage);
    const a = it.alloc();
    var o: Options = .{};
    var detail: std.ArrayList(i64) = .empty;
    var i: usize = 1;
    while (i < argv.len) : (i += 2) {
        const k = try it.str(argv[i]);
        const v = argv[i + 1];
        if (std.mem.eql(u8, k, "-parts")) {
            o.parts = .empty;
            for (try it.list(v)) |w| {
                const n = try it.str(w);
                const p = std.meta.stringToEnum(Part, n) orelse
                    return it.failCode("ZTCL SYSINFO PART", "bad part \"{s}\": must be os, host, uptime, cpu, mem, procs, disks, fs, net, gpus, sensors, power, or os_extra", .{n});
                o.parts.insert(p);
            }
        } else if (std.mem.eql(u8, k, "-gpu")) {
            o.gpu = try @import("expr.zig").truthy(it, v);
        } else if (std.mem.eql(u8, k, "-detail")) {
            for (try it.list(v)) |w| try detail.append(a, try it.int(w));
        } else if (std.mem.eql(u8, k, "-interval")) {
            o.interval_ms = try it.int(v);
            if (o.interval_ms < 0) return it.fail("bad interval \"{d}\": must be 0 or more", .{o.interval_ms});
        } else {
            return it.failCode("TCL LOOKUP INDEX option", "bad option \"{s}\": must be -parts, -gpu, -detail, or -interval", .{k});
        }
    }
    o.detail = detail.items;
    return sample(it, o);
}

/// One sample with the options `o`.
pub fn sample(it: *Interp, o: Options) Error!Value {
    const a = it.alloc();
    var x: Ctx = .{ .it = it, .a = a, .opts = o, .out = .init(a), .missing = .init(a) };
    try x.charge(o.parts.count());
    try x.out.text("os", osName());
    try backend.fill(&x);
    try x.out.sub("missing", &x.missing);
    return x.out.done();
}
