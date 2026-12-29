//! The component example of docs/modules/wasm.md in Zig. Build it with
//! `zig build-exe main.zig -target wasm32-freestanding -fno-entry -rdynamic -O ReleaseSmall -femit-bin=core.wasm`,
//! `wasm-tools component embed --world plugin plugin.wit core.wasm -o embed.wasm`, and
//! `wasm-tools component new embed.wasm -o zig.wasm`,
//! then run `ztcl --allow file,channels --tclsh host.tcl zig.wasm`.
//!
//! Zig has no generator for WIT, so this file has the types and the two
//! functions of the canonical ABI by hand. An `extern struct` has the same
//! layout as a record of WIT.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

// ---- The types of plugin.wit in memory ----

fn List(comptime T: type) type {
    return extern struct {
        ptr: [*]const T,
        len: usize,

        fn of(s: []const T) @This() {
            return .{ .ptr = s.ptr, .len = s.len };
        }
    };
}

const Reading = extern struct { name: List(u8), value: f64 };

const Answer = extern struct {
    case: enum(u8) { show, nothing },
    readings: List(Reading) = .of(&.{}),
};

const Result = extern struct {
    case: enum(u8) { ok, err },
    value: extern union { answer: Answer, reason: List(u8) },
};

const host = struct {
    extern "$root" fn log(ptr: [*]const u8, len: usize) void;
};

// ---- The memory of one call ----

var arena: std.heap.ArenaAllocator = .init(std.heap.wasm_allocator);

/// The host calls this function for the memory of each argument.
export fn cabi_realloc(old: ?[*]u8, old_size: usize, alignment: usize, size: usize) [*]u8 {
    const new = arena.allocator().rawAlloc(size, .fromByteUnits(alignment), 0) orelse @trap();
    if (old) |p| @memcpy(new[0..@min(old_size, size)], p[0..@min(old_size, size)]);
    return new;
}

/// The host calls this function when it has read the result.
export fn cabi_post_look(_: *const Result) void {
    _ = arena.reset(.retain_capacity);
}

export fn look(news: [*]const u8, news_len: usize, old: [*]const Reading, old_len: usize) *const Result {
    const a = arena.allocator();
    const r = a.create(Result) catch @trap();
    r.* = if (answer(a, news[0..news_len], old[0..old_len])) |x|
        .{ .case = .ok, .value = .{ .answer = x } }
    else |e|
        .{ .case = .err, .value = .{ .reason = .of(if (e == error.NoNews) "no news" else "no memory") } };
    return r;
}

// ---- The plugin ----

fn answer(a: std.mem.Allocator, news: []const u8, old: []const Reading) !Answer {
    if (news.len == 0) return error.NoNews;
    const line = try std.fmt.allocPrint(a, "{d} readings", .{old.len});
    host.log(line.ptr, line.len);
    if (old.len == 0) return .{ .case = .nothing };
    const new = try a.alloc(Reading, old.len);
    for (old, new) |r, *n| {
        const name = try std.fmt.allocPrint(a, "{s} {s}", .{ news, r.name.ptr[0..r.name.len] });
        n.* = .{ .name = .of(name), .value = r.value + 1 };
    }
    return .{ .case = .show, .readings = .of(new) };
}
