//! The speed bench of the wasm engine: it runs WASI command modules in the
//! interpreter tier and in the JIT tier, and prints the time of the
//! compile, the time of each run, and the output.
//!
//! The program has its own small WASI host with no access to the host
//! system: `fd_write` to fd 1 and 2 goes to a buffer, `proc_exit` stops
//! the run, the arguments and the environment are empty, and each other
//! import gives the code ENOSYS. The output of the two tiers must be
//! equal, else the program fails.
//!
//! Usage: wasm-bench ?-runs N? ?-tier jit|interp|both? ?-guard? ?-stdin FILE? FILE.wasm...
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Io = std.Io;
const mod = @import("module.zig");
const exec = @import("exec.zig");
const jit = @import("jit.zig");

const Host = struct {
    name: []const u8,
    out: *std.ArrayList(u8),
    gpa: std.mem.Allocator,
};

fn memOf(s: *exec.Store) []u8 {
    _ = s;
    return cur_mem.?.bytes;
}

var cur_mem: ?*exec.Memory = null;
/// The bytes of standard input (`-stdin FILE`), and the read position.
var stdin_bytes: []const u8 = "";
var stdin_pos: usize = 0;

fn rd32(m: []u8, at: u64) u32 {
    return std.mem.readInt(u32, m[@intCast(at)..][0..4], .little);
}

fn wr32(m: []u8, at: u64, v: u32) void {
    std.mem.writeInt(u32, m[@intCast(at)..][0..4], v, .little);
}

fn hostCall(ctx: ?*anyopaque, s: *exec.Store, args: []const u64, results: []u64) exec.Error!void {
    const h: *Host = @ptrCast(@alignCast(ctx.?));
    const n = h.name;
    var r: u64 = 52;
    if (std.mem.eql(u8, n, "fd_write")) {
        const m = memOf(s);
        var total: u32 = 0;
        var i: u32 = 0;
        while (i < @as(u32, @truncate(args[2]))) : (i += 1) {
            const iov = args[1] + 8 * i;
            const p = rd32(m, iov);
            const l = rd32(m, iov + 4);
            h.out.appendSlice(h.gpa, m[p .. p + l]) catch return error.OutOfMemory;
            total += l;
        }
        wr32(m, args[3], total);
        r = 0;
    } else if (std.mem.eql(u8, n, "fd_read") and args[0] == 0) {
        const m = memOf(s);
        var total: u32 = 0;
        var i: u32 = 0;
        while (i < @as(u32, @truncate(args[2]))) : (i += 1) {
            const iov = args[1] + 8 * i;
            const p = rd32(m, iov);
            const l = rd32(m, iov + 4);
            const k = @min(l, stdin_bytes.len - stdin_pos);
            @memcpy(m[p .. p + k], stdin_bytes[stdin_pos .. stdin_pos + k]);
            stdin_pos += k;
            total += @intCast(k);
            if (k < l) break;
        }
        wr32(m, args[3], total);
        r = 0;
    } else if (std.mem.eql(u8, n, "proc_exit")) {
        s.exit_code = @truncate(args[0]);
        return error.Exit;
    } else if (std.mem.eql(u8, n, "args_sizes_get")) {
        // One argument, the name "x".
        const m = memOf(s);
        wr32(m, args[0], 1);
        wr32(m, args[1], 2);
        r = 0;
    } else if (std.mem.eql(u8, n, "args_get")) {
        const m = memOf(s);
        wr32(m, args[0], @truncate(args[1]));
        m[@intCast(args[1])] = 'x';
        m[@intCast(args[1] + 1)] = 0;
        r = 0;
    } else if (std.mem.eql(u8, n, "environ_sizes_get")) {
        const m = memOf(s);
        wr32(m, args[0], 0);
        wr32(m, args[1], 0);
        r = 0;
    } else if (std.mem.eql(u8, n, "environ_get")) {
        r = 0;
    } else if (std.mem.eql(u8, n, "fd_prestat_get")) {
        r = 8; // EBADF: no preopened folders
    } else if (std.mem.eql(u8, n, "clock_time_get")) {
        // A fixed time, so that the runs are the same.
        std.mem.writeInt(u64, memOf(s)[@intCast(args[2])..][0..8], 0, .little);
        r = 0;
    } else if (std.mem.eql(u8, n, "fd_fdstat_get")) {
        const m = memOf(s);
        @memset(m[@intCast(args[1])..][0..24], 0);
        m[@intCast(args[1])] = 2; // character device
        r = 0;
    }
    if (results.len > 0) results[0] = r;
}

const Result = struct { compile_ns: u64, run_ns: u64, out: []u8 };

fn runOnce(gpa: std.mem.Allocator, io: Io, bytes: []const u8, jit_on: bool) !Result {
    var diag: mod.Diag = .{};
    const m = try mod.decode(gpa, bytes, &diag);
    defer m.deinit();
    var store = exec.Store.init(gpa);
    store.fixUnits();
    store.jit_on = jit_on and store.jit_on;
    defer store.deinit();
    var out: std.ArrayList(u8) = .empty;
    var hosts = try gpa.alloc(Host, m.imports.len);
    defer gpa.free(hosts);
    var ext = try gpa.alloc(exec.Extern, m.imports.len);
    defer gpa.free(ext);
    for (m.imports, 0..) |im, i| {
        hosts[i] = .{ .name = im.name, .out = &out, .gpa = gpa };
        switch (im.desc) {
            .func => |t| ext[i] = .{ .func = try store.addHost(m.types[t], .{ .ctx = &hosts[i], .call = hostCall }) },
            else => return error.UnsupportedImport,
        }
    }
    const inst = try store.instantiate(m, ext);
    cur_mem = inst.memory();
    var compile_ns: u64 = 0;
    if (store.jit_on) {
        // The first call compiles; time the compile on its own first.
        const t0 = Io.Clock.awake.now(io);
        if (try jit.compile(gpa, m)) |c| jit.freeCode(gpa, c);
        compile_ns = @intCast(t0.durationTo(Io.Clock.awake.now(io)).nanoseconds);
    }
    const start = inst.exportOf("_start") orelse return error.NoStart;
    stdin_pos = 0;
    const t1 = Io.Clock.awake.now(io);
    store.invoke(start.func, &.{}, &.{}) catch |e| switch (e) {
        error.Exit => {},
        else => {
            std.debug.print("trap: {s}\n", .{@errorName(e)});
            return e;
        },
    };
    const run_ns: u64 = @intCast(t1.durationTo(Io.Clock.awake.now(io)).nanoseconds);
    return .{ .compile_ns = compile_ns, .run_ns = run_ns, .out = try out.toOwnedSlice(gpa) };
}

pub fn main(init: std.process.Init) !u8 {
    const gpa = init.gpa;
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var runs: usize = 3;
    var tier: []const u8 = "both";
    var i: usize = 1;
    var bad = false;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        if (std.mem.eql(u8, a, "-runs")) {
            i += 1;
            runs = try std.fmt.parseInt(usize, args[i], 10);
            continue;
        }
        if (std.mem.eql(u8, a, "-stdin")) {
            i += 1;
            stdin_bytes = try Io.Dir.cwd().readFileAlloc(io, args[i], init.arena.allocator(), .limited(256 << 20));
            continue;
        }
        if (std.mem.eql(u8, a, "-guard")) {
            if (!@import("guard.zig").enable()) std.debug.print("wasm-bench: no guard pages here\n", .{});
            continue;
        }
        if (std.mem.eql(u8, a, "-tier")) {
            i += 1;
            tier = args[i];
            continue;
        }
        if (std.mem.eql(u8, a, "-compile")) {
            // -compile FILE.wasm: the best time of the decode and of the
            // compile, of `runs` runs.
            const bytes = try Io.Dir.cwd().readFileAlloc(io, args[i + 1], init.arena.allocator(), .limited(256 << 20));
            var best_d: u64 = std.math.maxInt(u64);
            var best_c: u64 = std.math.maxInt(u64);
            var r: usize = 0;
            while (r < runs) : (r += 1) {
                var diag: mod.Diag = .{};
                const t0 = Io.Clock.awake.now(io);
                const m = try mod.decode(gpa, bytes, &diag);
                defer m.deinit();
                const t1 = Io.Clock.awake.now(io);
                const c = (try jit.compile(gpa, m)).?;
                const t2 = Io.Clock.awake.now(io);
                jit.freeCode(gpa, c);
                best_d = @min(best_d, @as(u64, @intCast(t0.durationTo(t1).nanoseconds)));
                best_c = @min(best_c, @as(u64, @intCast(t1.durationTo(t2).nanoseconds)));
            }
            std.debug.print("{s}: decode {d:.1} ms, compile {d:.1} ms, code {d} bytes\n", .{ std.fs.path.basename(args[i + 1]), @as(f64, @floatFromInt(best_d)) / 1e6, @as(f64, @floatFromInt(best_c)) / 1e6, jit.lastCode().len });
            return 0;
        }
        if (std.mem.eql(u8, a, "-dump")) {
            // -dump FILE.wasm OUT: the machine code and the offset of each function.
            const bytes = try Io.Dir.cwd().readFileAlloc(io, args[i + 1], init.arena.allocator(), .limited(256 << 20));
            var diag: mod.Diag = .{};
            const m = try mod.decode(gpa, bytes, &diag);
            defer m.deinit();
            const c = (try jit.compile(gpa, m)).?;
            const code = jit.lastCode();
            try Io.Dir.cwd().writeFile(io, .{ .sub_path = args[i + 2], .data = code });
            for (c.funcs, 0..) |f, n| std.debug.print("func {d} at 0x{x}\n", .{ n, f - @intFromPtr(code.ptr) });
            jit.freeCode(gpa, c);
            return 0;
        }
        const bytes = try Io.Dir.cwd().readFileAlloc(io, a, init.arena.allocator(), .limited(256 << 20));
        var outs: [2]?[]u8 = .{ null, null };
        for ([_]bool{ false, true }, 0..) |j, k| {
            if (j and std.mem.eql(u8, tier, "interp")) continue;
            if (!j and std.mem.eql(u8, tier, "jit")) continue;
            var best: u64 = std.math.maxInt(u64);
            var comp: u64 = 0;
            var r: usize = 0;
            while (r < runs) : (r += 1) {
                const res = try runOnce(gpa, io, bytes, j);
                best = @min(best, res.run_ns);
                comp = res.compile_ns;
                if (outs[k]) |o| gpa.free(o);
                outs[k] = res.out;
            }
            std.debug.print("{s:<28} {s:<6} run {d:>9.1} ms  compile {d:>7.2} ms  out {s}", .{
                std.fs.path.basename(a),             if (j) "jit" else "interp",
                @as(f64, @floatFromInt(best)) / 1e6, @as(f64, @floatFromInt(comp)) / 1e6,
                outs[k].?,
            });
        }
        if (outs[0] != null and outs[1] != null and !std.mem.eql(u8, outs[0].?, outs[1].?)) {
            std.debug.print("DIFFERENT OUTPUT: {s}\n", .{a});
            bad = true;
        }
        for (outs) |o| if (o) |x| gpa.free(x);
    }
    return if (bad) 1 else 0;
}
