//! The module `ztcl::aik`: the tensor kernels of the AI prototype as one
//! native command. It is a prototype on the branch `ai-proto`.
//!
//! The command has the protocol of the wasm kernel module, so the Tcl
//! package uses one code path for both: `reset`, `alloc BYTES` (gives an
//! address), `write ADDRESS BYTES`, `read ADDRESS LENGTH`, and one
//! subcommand for each kernel of `native.zig`. An address is the start of a
//! block of a thread-local arena. A kernel gets each block with its length
//! and checks the sizes (see `native.zig`). The dispatcher reads the
//! parameter types of a kernel at compile time and converts the words.
//!
//! Limits of the prototype: the arena is outside the memory limit of the
//! interpreter (its cap is 3 GiB), and a kernel call uses one compute unit
//! for each 1,024 element operations. The wasm kernel counts in another
//! way.
//!
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("../interp.zig");
const mods = @import("../modules.zig");
const more = @import("../more.zig");
const native = @import("native.zig");
const Interp = interp.Interp;
const Error = interp.Error;
const Value = @import("../value.zig").Value;

pub const modules_list = [_]mods.Module{.{
    .name = "ztcl::aik",
    .version = "0.1",
    .install = install,
}};

pub const modules: []const mods.Module = &modules_list;

fn install(it: *Interp) Error!void {
    try it.register("ztcl::aik", cmd);
}

const max_blocks = 64;
const arena_cap = 3 << 30;

const Arena = struct {
    mem: []align(8) u8 = &.{},
    top: usize = 8,
    offs: [max_blocks]usize = undefined,
    lens: [max_blocks]usize = undefined,
    count: usize = 0,
};
threadlocal var arena: Arena = .{};

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn block(it: *Interp, v: Value) Error!native.Blk {
    const at = try it.int(v);
    for (arena.offs[0..arena.count], arena.lens[0..arena.count]) |o, l| {
        if (o == at) return .{ .ptr = @alignCast(arena.mem.ptr + o), .len = l };
    }
    return it.failCode("ZTCL AIK ADDRESS", "ztcl::aik: {d} is not the address of a block", .{at});
}

fn charge(it: *Interp, units: usize) Error!void {
    if (it.compute_limit < units) {
        it.compute_limit = 0;
        return it.fail("compute limit reached", .{});
    }
    it.compute_limit -= units;
}

fn cmd(it: *Interp, argv: []const Value, _: ?*interp.Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("ztcl::aik subcommand ?arg ...?");
    const sub = try it.str(argv[1]);
    if (eql(sub, "reset")) {
        arena.top = 8;
        arena.count = 0;
        return .{ .int = 0 };
    }
    if (eql(sub, "alloc")) {
        if (argv.len != 3) return it.wrongArgs("ztcl::aik alloc bytes");
        const n = try it.int(argv[2]);
        if (n < 0 or n > arena_cap or arena.count == max_blocks) return .{ .int = 0 };
        const at = (arena.top + 7) & ~@as(usize, 7);
        const end = at + @as(usize, @intCast(n));
        if (end > arena_cap) return .{ .int = 0 };
        if (end > arena.mem.len) {
            const want = @max(end, @min(arena_cap, arena.mem.len * 2), 1 << 20);
            arena.mem = std.heap.page_allocator.realloc(arena.mem, want) catch return .{ .int = 0 };
        }
        arena.offs[arena.count] = at;
        arena.lens[arena.count] = @intCast(n);
        arena.count += 1;
        arena.top = end;
        return .{ .int = @intCast(at) };
    }
    if (eql(sub, "write")) {
        if (argv.len != 4) return it.wrongArgs("ztcl::aik write address bytes");
        const b = try block(it, argv[2]);
        const data = try more.toBytes(it, try it.str(argv[3]));
        if (data.len > b.len) return it.failCode("ZTCL AIK SIZE", "ztcl::aik: {d} bytes do not fit a block of {d}", .{ data.len, b.len });
        try charge(it, data.len / 4096);
        @memcpy(b.ptr[0..data.len], data);
        return .{ .int = @intCast(data.len) };
    }
    if (eql(sub, "read")) {
        if (argv.len != 4) return it.wrongArgs("ztcl::aik read address length");
        const b = try block(it, argv[2]);
        const n = try it.int(argv[3]);
        if (n < 0 or n > b.len) return it.failCode("ZTCL AIK SIZE", "ztcl::aik: the length {d} is outside a block of {d}", .{ n, b.len });
        try charge(it, @as(usize, @intCast(n)) / 4096);
        return .{ .str = try more.fromBytes(it, try it.alloc().dupe(u8, b.ptr[0..@intCast(n)])) };
    }
    inline for (comptime std.meta.declarations(native.fns)) |name| {
        if (eql(sub, name)) {
            const f = @field(native.fns, name);
            var args: std.meta.ArgsTuple(@TypeOf(f)) = undefined;
            const ptypes = @typeInfo(@TypeOf(f)).@"fn".param_types;
            if (argv.len != 2 + ptypes.len) return it.fail("ztcl::aik {s}: the kernel needs {d} arguments", .{ name, ptypes.len });
            inline for (ptypes, 0..) |PT, i| {
                const v = argv[2 + i];
                args[i] = switch (PT.?) {
                    native.Blk => try block(it, v),
                    f64 => blk: {
                        const num = v.asNumber() orelse return it.fail("ztcl::aik {s}: expected a number but got \"{s}\"", .{ name, try it.str(v) });
                        break :blk switch (num) {
                            .int => |x| @floatFromInt(x),
                            .double => |x| x,
                            else => unreachable,
                        };
                    },
                    u64 => @bitCast(try it.int(v)),
                    u32, usize => std.math.cast(PT.?, try it.int(v)) orelse return it.fail("ztcl::aik {s}: a size is out of range", .{name}),
                    else => @compileError("ztcl::aik: unknown parameter type"),
                };
            }
            native.work = 0;
            const rc = @call(.auto, f, args);
            try charge(it, native.work / 1024 + 1);
            return .{ .int = rc };
        }
    }
    return it.fail("ztcl::aik: unknown subcommand \"{s}\"", .{sub});
}
