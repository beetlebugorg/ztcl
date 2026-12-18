//! The store of TclOS on the card of the board: `TCLOS.DAT`, made at the
//! first boot, and each call of the store in a window of the card.
//!
//! The card and the Wi-Fi chip share the SD host (`sdcard.zig`), so each
//! call runs through `wifi.withCard`: before the Wi-Fi starts it runs at
//! once, then the Wi-Fi core runs it between two polls. A call of the
//! store is short: the RAM holds the index, and a call reads or writes
//! only the sectors of one record.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const bootfile = @import("bootfile.zig");
const store = @import("store.zig");
const wifi = @import("wifi.zig");

pub const file_name = "TCLOS.DAT";
/// 256 MB: room for many programs and two halves for the compaction.
pub const file_size: u32 = 256 * 1024 * 1024;

pub var main: ?store.Store = null;
/// Why the store did not open, for `tclos::store status`.
pub var status: []const u8 = "not opened";

/// Runs F(CTX) in a window of the card.
pub fn window(f: *const fn (ctx: ?*anyopaque) void, ctx: ?*anyopaque) void {
    wifi.withCard(f, ctx);
}

/// Makes `TCLOS.DAT` when the card has none, and opens the store. Call it
/// at boot, before the Wi-Fi.
pub fn openAtBoot(gpa: std.mem.Allocator) void {
    const S = struct {
        var a: std.mem.Allocator = undefined;
        fn run(_: ?*anyopaque) void {
            const dev = bootfile.sdDev();
            const f = bootfile.createContiguous(dev, file_name, file_size) catch |e| {
                status = @errorName(e);
                return;
            };
            const v = bootfile.mount(dev) catch |e| {
                status = @errorName(e);
                return;
            };
            const base = v.data_lba + (f.first - 2) * v.spc;
            main = store.open(a, dev, base, f.size / 512) catch |e| {
                status = @errorName(e);
                return;
            };
            status = "open";
        }
    };
    S.a = gpa;
    window(S.run, null);
}

const Call = struct {
    kind: enum { put, remove, read },
    name: []const u8,
    data: []const u8 = "",
    out: []u8 = &.{},
    n: usize = 0,
    err: ?anyerror = null,

    fn run(ctx: ?*anyopaque) void {
        const c: *Call = @ptrCast(@alignCast(ctx.?));
        const s = &(main orelse {
            c.err = error.NoStore;
            return;
        });
        switch (c.kind) {
            .put => s.put(c.name, c.data) catch |e| {
                c.err = e;
            },
            .remove => s.remove(c.name) catch |e| {
                c.err = e;
            },
            .read => c.n = s.read(c.name, c.out) catch |e| blk: {
                c.err = e;
                break :blk 0;
            },
        }
    }
};

pub fn put(name: []const u8, data: []const u8) !void {
    var c: Call = .{ .kind = .put, .name = name, .data = data };
    window(Call.run, &c);
    if (c.err) |e| return e;
}

pub fn remove(name: []const u8) !void {
    var c: Call = .{ .kind = .remove, .name = name };
    window(Call.run, &c);
    if (c.err) |e| return e;
}

/// Reads NAME into OUT; gives the length.
pub fn read(name: []const u8, out: []u8) !usize {
    var c: Call = .{ .kind = .read, .name = name, .out = out };
    window(Call.run, &c);
    if (c.err) |e| return e;
    return c.n;
}

/// The length of NAME, from the index in RAM: no window.
pub fn size(name: []const u8) ?u32 {
    const s = &(main orelse return null);
    return s.size(name);
}
