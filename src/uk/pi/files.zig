//! The files of a program of TclOS: a root folder in memory (`memfs`)
//! for the interpreter of the program, loaded from its prefix in the
//! store, with each change written back.
//!
//! At the start, each file of the store whose name starts with the
//! prefix (such as "programs/drums/") goes into the root, without the
//! prefix. Then `memfs` calls `changed` after each close or sync of a
//! written file, each new folder, each delete, and each name of a
//! rename. The hook writes the file to the store, or removes it. A
//! folder is no record: a file path holds its folders.
//!
//! The bytes of the files count in the memory limit of the interpreter
//! of the program, as each file of `memfs` does.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const memfs = @import("../../memfs.zig");
const store = @import("store.zig");
const Interp = @import("../../interp.zig").Interp;

pub const Program = struct {
    st: *store.Store,
    /// The prefix of the files of the program in the store, with a `/`
    /// at the end.
    prefix: []const u8,
    fs: ?*memfs.Fs = null,
    /// The last error of a write to the store, for the Workshop.
    failed: ?anyerror = null,
    /// Runs a call of the store in a window of the card (`osstore.window`
    /// on the board), or null to call it at once.
    window: ?*const fn (f: *const fn (ctx: ?*anyopaque) void, ctx: ?*anyopaque) void = null,

    fn inWindow(p: *Program, f: *const fn (ctx: ?*anyopaque) void, ctx: ?*anyopaque) void {
        if (p.window) |w| w(f, ctx) else f(ctx);
    }
};

/// Gives IT a root folder with the files of P, in one window of the card.
pub fn mount(it: *Interp, p: *Program) !void {
    const fs = try memfs.mount(it, .{ .ctx = p, .changed = changed });
    p.fs = fs;
    var load: Load = .{ .it = it, .p = p, .fs = fs };
    p.inWindow(Load.run, &load);
    if (load.err) |e| return e;
}

const Load = struct {
    it: *Interp,
    p: *Program,
    fs: *memfs.Fs,
    err: ?anyerror = null,

    fn run(ctx: ?*anyopaque) void {
        const l: *Load = @ptrCast(@alignCast(ctx.?));
        l.go() catch |e| {
            l.err = e;
        };
    }

    fn go(l: *Load) !void {
        const it = l.it;
        const p = l.p;
        const fs = l.fs;
        const gpa = it.alloc();
        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(gpa);
        var names = p.st.names();
        while (names.next()) |k| {
            const name = k.*;
            if (!std.mem.startsWith(u8, name, p.prefix) or name.len == p.prefix.len) continue;
            const n = p.st.size(name).?;
            try buf.resize(gpa, n);
            _ = try p.st.read(name, buf.items);
            try memfs.load(fs, name[p.prefix.len..], buf.items, 0);
        }
    }
};

const Change = struct {
    p: *Program,
    full: []const u8,
    data: ?[]const u8,

    fn run(ctx: ?*anyopaque) void {
        const c: *Change = @ptrCast(@alignCast(ctx.?));
        if (c.data) |d| {
            c.p.st.put(c.full, d) catch |err| {
                c.p.failed = err;
            };
        } else {
            c.p.st.remove(c.full) catch |err| switch (err) {
                error.NotFound => {},
                else => c.p.failed = err,
            };
        }
    }
};

fn changed(ctx: ?*anyopaque, path: []const u8) void {
    const p: *Program = @ptrCast(@alignCast(ctx.?));
    const fs = p.fs orelse return;
    var full_buf: [store.max_name]u8 = undefined;
    if (p.prefix.len + path.len > full_buf.len) {
        p.failed = error.NameTooLong;
        return;
    }
    @memcpy(full_buf[0..p.prefix.len], p.prefix);
    @memcpy(full_buf[p.prefix.len..][0..path.len], path);
    const full = full_buf[0 .. p.prefix.len + path.len];
    var c: Change = .{ .p = p, .full = full, .data = null };
    if (memfs.get(fs, path)) |e| {
        if (e.dir) return;
        c.data = e.data;
    }
    p.inWindow(Change.run, &c);
}

// ---- Tests ----

const testing = std.testing;
const tcl = @import("../../ztcl.zig");
const bootfile = @import("bootfile.zig");

const Mem = struct {
    bytes: []u8,
    fn dev(m: *Mem) bootfile.Dev {
        return .{ .ctx = m, .readFn = rd, .writeFn = wr };
    }
    fn rd(ctx: ?*anyopaque, lba: u32, buf: []u8) bool {
        const m: *Mem = @ptrCast(@alignCast(ctx.?));
        @memcpy(buf, m.bytes[@as(usize, lba) * 512 ..][0..buf.len]);
        return true;
    }
    fn wr(ctx: ?*anyopaque, lba: u32, buf: []const u8) bool {
        const m: *Mem = @ptrCast(@alignCast(ctx.?));
        @memcpy(m.bytes[@as(usize, lba) * 512 ..][0..buf.len], buf);
        return true;
    }
};

test "a program sees its own files, and its writes reach the store" {
    const gpa = testing.allocator;
    const bytes = try gpa.alloc(u8, 200 * 512);
    defer gpa.free(bytes);
    @memset(bytes, 0);
    var m: Mem = .{ .bytes = bytes };
    var st = try store.open(gpa, m.dev(), 0, 200);
    defer st.deinit();
    try st.put("programs/drums/main.tcl", "puts hi");
    try st.put("programs/other/secret.txt", "no");
    var p: Program = .{ .st = &st, .prefix = "programs/drums/" };
    var it: tcl.Interp = undefined;
    try it.init(gpa);
    defer it.deinit();
    try mount(&it, &p);
    try it.allow(@backingInt(tcl.interp.Capability.file) | @backingInt(tcl.interp.Capability.channels));
    _ = try it.eval("set f [open main.tcl]; set d [read $f]; close $f; set d");
    try testing.expectEqualStrings("puts hi", try it.str(it.result));
    // The files of another program are not in the root.
    _ = try it.eval("glob -nocomplain *");
    try testing.expectEqualStrings("main.tcl", try it.str(it.result));
    _ = try it.eval("file mkdir data; set f [open data/pattern.json w]; puts -nonewline $f {[1,0,1]}; close $f; file delete main.tcl");
    try testing.expectEqual(@as(?u32, 7), st.size("programs/drums/data/pattern.json"));
    try testing.expectEqual(@as(?u32, null), st.size("programs/drums/main.tcl"));
    try testing.expectEqual(@as(?u32, 2), st.size("programs/other/secret.txt"));
    try testing.expectEqual(@as(?anyerror, null), p.failed);
}
