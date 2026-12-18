//! The AOT target of the code generators of tier 1 (docs/dev/aot-tasks/,
//! task 05), and the table of the compiled code of a program (task 06).
//!
//! `tier1` makes the code of one `Code` into a buffer: the verifier gives
//! the depth of each instruction, and the templates of `tier1_x64.zig`
//! or `tier1_a64.zig` make the bytes, as `tier1.compile` does for the
//! JIT. It needs no executable region, no system call, and no address of
//! the process: the code reaches the helpers through the table of the
//! context of `enter` and each other place through an offset of the
//! layout, so the same `Code` and the same layout give the same bytes in
//! each process. The layout comes from the record of the runtime of the
//! target (`layout.decode`).
//!
//! The templates of the host are the templates of the target for now;
//! the other CPU comes in task 08.
//!
//! The table is the entry `.ztcl/aot` of the payload of a program of
//! `ztcl build --aot`. It has the marker `ZTCLAOT1`, the layout record of
//! the runtime, the length of the code in the region (`aotregion.zig`)
//! and its Wyhash, and for each compiled `Code`: its hash (`codeHash`),
//! the offset and the length of its code in the region, and the offset
//! of the code of each instruction. Each number is little endian. The
//! functions are in the order of their hash, so `Table.find` is a binary
//! search.
//!
//! `codeHash` covers each field of a `Code` that the verifier and the
//! templates read: the instructions, the literals, the tables, the names
//! of the slots, the stack size, the count of parameters, `named`, the
//! ranges, the hints, the words of each site with their kind, and the
//! counts of the words and the nodes. It reads no address, so a proc
//! compiled at build time and the same proc compiled at run time have
//! the same hash, and a `Code` with the hash of a function gives the
//! same verifier facts and the same bytes of the templates.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const vm = @import("../vm.zig");
const verify = @import("verify.zig");
const layout = @import("layout.zig");
const tier1 = @import("tier1.zig");

const Allocator = std.mem.Allocator;

/// The code of one `Code`: the bytes, and the offset of the code of each
/// instruction or `tier1.no_entry`. The caller frees both.
pub const Out = struct {
    bytes: []u8,
    entries: []u32,

    pub fn free(o: Out, a: Allocator) void {
        a.free(o.bytes);
        a.free(o.entries);
    }
};

/// The tier 1 code of `code` for the layout `l`, or null when the
/// verifier or the templates refuse it. `tier2` adds the counters of the
/// loop heads, as the JIT does with tier 2 on.
pub fn tier1Code(a: Allocator, l: layout.Layout, code: *const vm.Code, tier2: bool) Allocator.Error!?Out {
    return tier1.assembleOnly(a, l, code, tier2);
}

/// The name of the table in the payload.
pub const table_name = ".ztcl/aot";
const table_magic = "ZTCLAOT1";

const Hash = struct {
    w: std.hash.Wyhash,

    fn int(h: *Hash, v: anytype) void {
        const x: u64 = switch (@typeInfo(@TypeOf(v))) {
            .bool => @intFromBool(v),
            .@"enum" => @backingInt(v),
            .int, .comptime_int => @truncate(@as(u128, @bitCast(@as(i128, v)))),
            else => @compileError("an integer, a bool, or an enum"),
        };
        h.w.update(std.mem.asBytes(&x));
    }

    fn str(h: *Hash, s: []const u8) void {
        h.int(s.len);
        h.w.update(s);
    }
};

/// The hash of the fields of `code` that the verifier and the templates
/// read.
pub fn codeHash(code: *const vm.Code) u64 {
    var h: Hash = .{ .w = std.hash.Wyhash.init(0x7a74636c) };
    h.int(code.ins.len);
    for (code.ins) |i| {
        h.int(@backingInt(i.op));
        h.int(i.x);
        h.int(i.a);
        // The `b` of `global_link` is a guess that changes at run time.
        h.int(if (i.op == .global_link) 0 else i.b);
        h.int(i.c);
    }
    h.int(code.lits.len);
    for (code.lits) |v| {
        h.int(std.meta.activeTag(v));
        switch (v) {
            .int => |n| h.int(n),
            .double => |d| h.int(@as(u64, @bitCast(d))),
            .str => |s| h.str(s),
            else => {},
        }
    }
    h.int(code.tables.len);
    for (code.tables) |t| {
        h.int(t.len);
        for (t) |x| h.int(x);
    }
    h.int(code.names.len);
    for (code.names) |n| h.str(n);
    h.int(code.max_stack);
    h.int(code.params);
    h.int(code.named);
    h.int(code.ranges.len);
    for (code.ranges) |r| {
        h.int(r.start);
        h.int(r.end);
        const l = r.info();
        h.int(l.brk);
        h.int(l.cont);
        h.int(l.depth);
        h.int(l.ctx);
        h.int(l.word);
        h.int(r.cmd() != null);
        h.int(l.loop != null);
    }
    h.int(code.hints.len);
    for (code.hints) |x| h.int(x);
    h.int(code.sites.len);
    for (code.sites) |c| {
        h.int(c.words.len);
        for (c.words) |w| {
            h.int(std.meta.activeTag(w.kind));
            h.int(w.expand);
        }
    }
    h.int(code.words.len);
    h.int(code.nodes.len);
    return h.w.final();
}

/// One compiled `Code` of the table.
pub const Func = struct {
    hash: u64,
    off: u32,
    len: u32,
    entries: []const u32,
};

/// The bytes of the table. `funcs` must be in the order of their hash,
/// with no hash twice.
pub fn writeTable(a: Allocator, record: []const u8, code_len: u32, code_sum: u64, funcs: []const Func) Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    try out.appendSlice(a, table_magic);
    try out.appendSlice(a, record);
    try put(a, &out, u32, code_len);
    try put(a, &out, u64, code_sum);
    try put(a, &out, u32, @intCast(funcs.len));
    for (funcs) |f| {
        try put(a, &out, u64, f.hash);
        try put(a, &out, u32, f.off);
        try put(a, &out, u32, f.len);
        try put(a, &out, u32, @intCast(f.entries.len));
        for (f.entries) |e| try put(a, &out, u32, e);
    }
    return out.toOwnedSlice(a);
}

fn put(a: Allocator, out: *std.ArrayList(u8), comptime T: type, v: T) Allocator.Error!void {
    var b: [@sizeOf(T)]u8 = undefined;
    std.mem.writeInt(T, &b, v, .little);
    try out.appendSlice(a, &b);
}

/// A table read from the payload.
pub const Table = struct {
    /// The layout record of the build.
    record: [layout.record_len]u8,
    code_len: u32,
    code_sum: u64,
    funcs: []Func,
    /// The entries of each function, one after the other.
    all: []u32,

    pub fn free(t: Table, a: Allocator) void {
        a.free(t.funcs);
        a.free(t.all);
    }

    /// The function with the hash `h`, or null.
    pub fn find(t: *const Table, h: u64) ?*const Func {
        var lo: usize = 0;
        var hi: usize = t.funcs.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            const x = t.funcs[mid].hash;
            if (x == h) return &t.funcs[mid];
            if (x < h) lo = mid + 1 else hi = mid;
        }
        return null;
    }
};

/// The table of `bytes`, or null for bytes of another form. Each
/// function must be inside the code, each entry inside its function or
/// `tier1.no_entry`, and the hashes must grow.
pub fn readTable(a: Allocator, bytes: []const u8) Allocator.Error!?Table {
    var r: Reader = .{ .b = bytes };
    const magic = r.take(table_magic.len) orelse return null;
    if (!std.mem.eql(u8, magic, table_magic)) return null;
    const rec = r.take(layout.record_len) orelse return null;
    const code_len = r.int(u32) orelse return null;
    const code_sum = r.int(u64) orelse return null;
    const n = r.int(u32) orelse return null;
    // Each function has at least 20 bytes, and each entry 4.
    const rest = bytes.len - r.at;
    if (n > rest / 20) return null;
    const funcs = try a.alloc(Func, n);
    errdefer a.free(funcs);
    const all = try a.alloc(u32, rest / 4);
    errdefer a.free(all);
    var used: usize = 0;
    var last: ?u64 = null;
    for (funcs) |*f| {
        const h = r.int(u64) orelse return fail(a, funcs, all);
        const off = r.int(u32) orelse return fail(a, funcs, all);
        const len = r.int(u32) orelse return fail(a, funcs, all);
        const ne = r.int(u32) orelse return fail(a, funcs, all);
        if (last) |l| if (h <= l) return fail(a, funcs, all);
        last = h;
        if (len == 0 or off > code_len or len > code_len - off) return fail(a, funcs, all);
        if (ne > all.len - used) return fail(a, funcs, all);
        const es = all[used..][0..ne];
        for (es) |*e| {
            e.* = r.int(u32) orelse return fail(a, funcs, all);
            if (e.* != tier1.no_entry and e.* >= len) return fail(a, funcs, all);
        }
        used += ne;
        f.* = .{ .hash = h, .off = off, .len = len, .entries = es };
    }
    if (r.at != bytes.len) return fail(a, funcs, all);
    return .{ .record = rec[0..layout.record_len].*, .code_len = code_len, .code_sum = code_sum, .funcs = funcs, .all = all };
}

fn fail(a: Allocator, funcs: []Func, all: []u32) ?Table {
    a.free(funcs);
    a.free(all);
    return null;
}

const Reader = struct {
    b: []const u8,
    at: usize = 0,

    fn take(r: *Reader, n: usize) ?[]const u8 {
        if (r.b.len - r.at < n) return null;
        defer r.at += n;
        return r.b[r.at..][0..n];
    }

    fn int(r: *Reader, comptime T: type) ?T {
        const s = r.take(@sizeOf(T)) orelse return null;
        return std.mem.readInt(T, s[0..@sizeOf(T)], .little);
    }
};

test "aot: a table gives its functions back" {
    const a = std.testing.allocator;
    const rec: [layout.record_len]u8 = @splat(7);
    const funcs = [_]Func{
        .{ .hash = 3, .off = 0, .len = 16, .entries = &.{ 0, 8, tier1.no_entry } },
        .{ .hash = 9, .off = 16, .len = 8, .entries = &.{4} },
    };
    const bytes = try writeTable(a, &rec, 24, 55, &funcs);
    defer a.free(bytes);
    const t = (try readTable(a, bytes)).?;
    defer t.free(a);
    try std.testing.expectEqual(@as(u32, 24), t.code_len);
    try std.testing.expectEqual(@as(u64, 55), t.code_sum);
    try std.testing.expectEqualSlices(u8, &rec, &t.record);
    try std.testing.expectEqualSlices(u32, &.{ 0, 8, tier1.no_entry }, t.find(3).?.entries);
    try std.testing.expectEqual(@as(u32, 16), t.find(9).?.off);
    try std.testing.expect(t.find(4) == null);
    // Each cut of the bytes gives null.
    for (0..bytes.len) |k| try std.testing.expect((try readTable(a, bytes[0..k])) == null);
    // An entry past its function, a function past the code, and hashes
    // out of order give null.
    const bads = [_][]const Func{
        &.{.{ .hash = 3, .off = 0, .len = 8, .entries = &.{8} }},
        &.{.{ .hash = 3, .off = 20, .len = 8, .entries = &.{0} }},
        &.{ funcs[1], funcs[0] },
    };
    for (bads) |b| {
        const bb = try writeTable(a, &rec, 24, 55, b);
        defer a.free(bb);
        try std.testing.expect((try readTable(a, bb)) == null);
    }
}
