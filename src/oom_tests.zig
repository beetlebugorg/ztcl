//! Tests of refused allocations (ztcl#2613). Each script runs with its
//! allocation 0, 1, 2 and so on refused, once alone and once with each
//! later one. The test allocator reports a block that stays after
//! `deinit`, a second free, and a free with another length. The tool
//! tools/fuzz/oom-fuzz.zig does the same for whole files of tests.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const t = std.testing;
const Cap = tcl.interp.Capability;

/// Refuses allocation `at`, and each later one unless `once`. The threads
/// of a pool use it at the same time, so `std.testing.FailingAllocator`
/// does not fit.
const Gate = struct {
    count: std.atomic.Value(usize) = .init(0),
    at: std.atomic.Value(usize) = .init(std.math.maxInt(usize)),
    once: bool,

    fn allocator(g: *Gate) std.mem.Allocator {
        return .{ .ptr = g, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = std.mem.Allocator.noRemap, .free = free } };
    }

    fn alloc(ctx: *anyopaque, len: usize, al: std.mem.Alignment, ra: usize) ?[*]u8 {
        const g: *Gate = @ptrCast(@alignCast(ctx));
        const n = g.count.fetchAdd(1, .monotonic);
        const at = g.at.load(.monotonic);
        if (n == at or (n > at and !g.once)) return null;
        return t.allocator.rawAlloc(len, al, ra);
    }

    fn resize(_: *anyopaque, mem: []u8, al: std.mem.Alignment, len: usize, ra: usize) bool {
        return len <= mem.len and t.allocator.rawResize(mem, al, len, ra);
    }

    fn free(_: *anyopaque, mem: []u8, al: std.mem.Alignment, ra: usize) void {
        t.allocator.rawFree(mem, al, ra);
    }
};

/// Runs `script` after `setup` with each of its allocations refused.
fn refuseEach(caps: u64, setup: []const u8, script: []const u8) !void {
    for ([_]bool{ true, false }) |once| {
        var n: usize = 0;
        while (true) : (n += 1) {
            var gate: Gate = .{ .once = once };
            var it: tcl.Interp = undefined;
            try it.init(gate.allocator());
            defer it.deinit();
            try it.allow(caps);
            _ = try it.eval(setup);
            const start = gate.count.load(.monotonic);
            gate.at.store(start + n, .monotonic);
            _ = it.eval(script) catch {};
            const used = gate.count.load(.monotonic) - start;
            gate.at.store(std.math.maxInt(usize), .monotonic);
            if (used <= n) break;
        }
        try t.expect(n > 10);
    }
}

test "a wasm instance that finds no memory leaves nothing behind (ztcl#2613)" {
    const setup =
        \\package require ztcl::wasm
        \\set mem [ztcl::wasm new [binary decode hex 0061736d0100000001070160027f7f017f03020100050401010102060b027f0141050b7e0042070b071804066d656d6f7279020001670300016b03010364697600000a09010700200020016d0b0b09010041100b03686900]]
        \\set tab [ztcl::wasm new [binary decode hex 0061736d010000000407027000017000020503010001060b027f0041050b7f0041060b]]
    ;
    try refuseEach(0, setup, "ztcl::wasm call [ztcl::wasm instantiate $mem] div 7 2");
    try refuseEach(0, setup, "ztcl::wasm delete [ztcl::wasm instantiate $tab]");
}

test "a probe on a line that finds no memory leaves nothing behind (ztcl#2613)" {
    try refuseEach(0, "package require ztcl::probe; proc g n {incr n; return $n}", "set p [ztcl::probe add -proc g -capture n]; g 1; g 2; ztcl::probe remove $p; g 3");
}

test "a thread of a pool that cannot start is joined all the same (ztcl#2613)" {
    try refuseEach(@backingInt(Cap.thread), "", "set p [tpool::create]; set j [tpool::post $p {expr 6*7}]; tpool::wait $p $j; tpool::get $p $j");
}
