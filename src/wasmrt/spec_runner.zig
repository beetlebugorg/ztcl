//! The `ztcl` program of the WebAssembly spec tests for the engine.
//!
//! `wasm-tools json-from-wast` turns each `.wast` file of the spec tests
//! into a JSON file of commands and the `.wasm` files of its modules.
//! This program reads one such JSON file for each argument, runs each
//! command against the engine, and prints the count of passed and
//! failed commands. A text module of `assert_malformed` is skipped: the
//! engine reads only the binary format. The module `spectest` has the
//! imports that the tests expect.
//!
//! Usage: wasm-spec ?-v? ?-nojit? FILE.json... (-nojit runs the interpreter only)
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Io = std.Io;
const mod = @import("module.zig");
const exec = @import("exec.zig");

const Runner = struct {
    a: std.mem.Allocator,
    io: Io,
    dir: Io.Dir,
    store: *exec.Store,
    modules: std.ArrayList(*mod.Module) = .empty,
    named: std.StringHashMapUnmanaged(*exec.Instance) = .empty,
    /// The modules of `module_definition`, which `module_instance`
    /// instantiates.
    defs: std.StringHashMapUnmanaged(*const mod.Module) = .empty,
    registered: std.StringHashMapUnmanaged(*exec.Instance) = .empty,
    current: ?*exec.Instance = null,
    spectest: std.StringHashMapUnmanaged(exec.Extern) = .empty,
    pass: usize = 0,
    fail: usize = 0,
    skip: usize = 0,
    verbose: bool = false,
    file: []const u8 = "",
    /// The threads of the commands `thread`, by name, until a `wait`.
    threads: std.StringHashMapUnmanaged(*Thread) = .empty,
};

/// A thread of the threads proposal: its own runner and store, with the
/// shared modules of its parent.
const Thread = struct {
    r: Runner,
    store: exec.Store,
    arena: std.heap.ArenaAllocator,
    cmds: []const std.json.Value,
    thr: std.Thread = undefined,

    fn main(t: *Thread) void {
        runCommands(&t.r, t.cmds) catch |e| {
            std.debug.print("{s}: thread stopped: {s}\n", .{ t.r.file, @errorName(e) });
            t.r.fail += 1;
        };
    }
};

/// Starts the thread of command `c`.
fn startThread(r: *Runner, c: std.json.Value) !void {
    const gpa = r.store.gpa;
    const t = try gpa.create(Thread);
    t.* = .{ .r = undefined, .store = exec.Store.init(gpa), .arena = .init(gpa), .cmds = c.object.get("commands").?.array.items };
    t.store.fixUnits();
    t.store.jit_on = r.store.jit_on;
    t.r = .{ .a = t.arena.allocator(), .io = r.io, .dir = r.dir, .store = &t.store, .verbose = r.verbose, .file = r.file, .spectest = r.spectest };
    if (c.object.get("shared_module")) |x| if (x == .string) {
        if (r.named.get(x.string)) |i| try t.r.named.put(t.r.a, x.string, i);
    };
    try r.threads.put(r.a, str(c, "name").?, t);
    t.thr = try std.Thread.spawn(.{}, Thread.main, .{t});
}

/// Joins the thread of command `c` and adds its counts.
fn joinThread(r: *Runner, c: std.json.Value) void {
    const kv = r.threads.fetchRemove(str(c, "thread").?) orelse return;
    const t = kv.value;
    t.thr.join();
    r.pass += t.r.pass;
    r.fail += t.r.fail;
    r.skip += t.r.skip;
    for (t.r.modules.items) |m| m.deinit();
    t.store.deinit();
    t.arena.deinit();
    r.store.gpa.destroy(t);
}

fn noop(_: ?*anyopaque, _: *exec.Store, _: []const u64, _: []u64) exec.Error!void {}

fn setupSpectest(r: *Runner) !void {
    const s = r.store;
    const a = r.a;
    const V = mod.ValType;
    const sigs = [_]struct { []const u8, []const V }{
        .{ "print", &.{} },
        .{ "print_i32", &.{.i32} },
        .{ "print_i64", &.{.i64} },
        .{ "print_f32", &.{.f32} },
        .{ "print_f64", &.{.f64} },
        .{ "print_i32_f32", &.{ .i32, .f32 } },
        .{ "print_f64_f64", &.{ .f64, .f64 } },
    };
    for (sigs) |x| {
        const addr = try s.addHost(.{ .params = x[1], .results = &.{} }, .{ .ctx = null, .call = noop });
        try r.spectest.put(a, x[0], .{ .func = addr });
    }
    const g = struct {
        fn mk(al: std.mem.Allocator, t: V, v: u64) !*exec.Global {
            const p = try al.create(exec.Global);
            p.* = .{ .type = .{ .val = t, .mutable = false }, .val = v };
            return p;
        }
    };
    try r.spectest.put(a, "global_i32", .{ .global = try g.mk(a, .i32, 666) });
    try r.spectest.put(a, "global_i64", .{ .global = try g.mk(a, .i64, 666) });
    try r.spectest.put(a, "global_f32", .{ .global = try g.mk(a, .f32, @as(u32, @bitCast(@as(f32, 666.6)))) });
    try r.spectest.put(a, "global_f64", .{ .global = try g.mk(a, .f64, @bitCast(@as(f64, 666.6))) });
    const t = try a.create(exec.Table);
    t.* = .{ .elem = .funcref, .max = 20 };
    try t.refs.appendNTimes(s.gpa, 0, 10);
    try r.spectest.put(a, "table", .{ .table = t });
    const t64 = try a.create(exec.Table);
    t64.* = .{ .elem = .funcref, .max = 20, .is64 = true };
    try t64.refs.appendNTimes(s.gpa, 0, 10);
    try r.spectest.put(a, "table64", .{ .table = t64 });
    const m = try a.create(exec.Memory);
    m.* = .{ .max = 2, .bytes = try s.gpa.alloc(u8, exec.page) };
    @memset(m.bytes, 0);
    try r.spectest.put(a, "memory", .{ .mem = m });
}

fn str(v: std.json.Value, key: []const u8) ?[]const u8 {
    const x = v.object.get(key) orelse return null;
    return if (x == .string) x.string else null;
}

fn loadModule(r: *Runner, file: []const u8, diag: *mod.Diag) !*mod.Module {
    const bytes = try r.dir.readFileAlloc(r.io, file, r.a, .limited(64 << 20));
    defer r.a.free(bytes);
    const m = try mod.decode(r.a, bytes, diag);
    try r.modules.append(r.a, m);
    return m;
}

fn resolveImports(r: *Runner, m: *const mod.Module) ![]exec.Extern {
    const out = try r.a.alloc(exec.Extern, m.imports.len);
    for (m.imports, out) |imp, *e| {
        if (std.mem.eql(u8, imp.module, "spectest")) {
            e.* = r.spectest.get(imp.name) orelse return error.LinkFailed;
            continue;
        }
        const inst = r.registered.get(imp.module) orelse return error.LinkFailed;
        e.* = inst.exportOf(imp.name) orelse return error.LinkFailed;
    }
    return out;
}

fn instantiate(r: *Runner, m: *const mod.Module) !*exec.Instance {
    const imports = try resolveImports(r, m);
    defer r.a.free(imports);
    return r.store.instantiate(m, imports);
}

fn parseValue(v: std.json.Value) !u64 {
    const t = str(v, "type").?;
    const text = str(v, "value") orelse return error.Unsupported;
    if (std.mem.eql(u8, text, "null")) return 0;
    if (std.mem.eql(u8, t, "externref")) return (try std.fmt.parseInt(u64, text, 10)) + 1;
    // A reference of the host in the hierarchy of any: made internal.
    if (std.mem.eql(u8, t, "anyref")) return ((try std.fmt.parseInt(u64, text, 10)) + 1) | @import("gc.zig").tag_ext;
    if (std.mem.eql(u8, t, "funcref")) return error.Unsupported;
    const n = try std.fmt.parseInt(i128, text, 10);
    const u: u64 = @truncate(@as(u128, @bitCast(n)));
    if (std.mem.eql(u8, t, "i32") or std.mem.eql(u8, t, "f32")) return u & 0xffff_ffff;
    return u;
}

/// The bits of a v128 from its lanes: a list of numbers of `lane_type`.
fn parseV128(v: std.json.Value) !u128 {
    const lt = str(v, "lane_type") orelse return error.Unsupported;
    const items = v.object.get("value").?.array.items;
    const w: u7 = @intCast(128 / items.len);
    var out: u128 = 0;
    for (items, 0..) |x, i| {
        const n = try std.fmt.parseInt(i128, x.string, 10);
        const u: u128 = @as(u128, @bitCast(n)) & ((@as(u128, 1) << w) - 1);
        out |= u << @intCast(i * w);
    }
    _ = lt;
    return out;
}

/// The slots of the value `v`: two for a v128.
fn appendValue(a: std.mem.Allocator, out: *std.ArrayList(u64), v: std.json.Value) !void {
    if (std.mem.eql(u8, str(v, "type").?, "v128")) {
        const x = try parseV128(v);
        try out.appendSlice(a, &.{ @truncate(x), @truncate(x >> 64) });
        return;
    }
    try out.append(a, try parseValue(v));
}

/// True when the slots `got` match the v128 `v`, lane by lane, with the
/// NaN patterns of float lanes.
fn matchesV128(v: std.json.Value, got: u128) bool {
    const lt = str(v, "lane_type") orelse return false;
    const items = v.object.get("value").?.array.items;
    const w: u7 = @intCast(128 / items.len);
    for (items, 0..) |x, i| {
        const lane: u64 = @truncate((got >> @intCast(i * w)) & ((@as(u128, 1) << w) - 1));
        const t: []const u8 = if (std.mem.eql(u8, lt, "f32")) "f32" else if (std.mem.eql(u8, lt, "f64")) "f64" else "int";
        if (std.mem.startsWith(u8, x.string, "nan:")) {
            if (!matchNan(t, x.string, lane)) return false;
            continue;
        }
        const n = std.fmt.parseInt(i128, x.string, 10) catch return false;
        const mask: u64 = if (w == 64) std.math.maxInt(u64) else (@as(u64, 1) << @intCast(w)) - 1;
        if (@as(u64, @truncate(@as(u128, @bitCast(n)))) & mask != lane) return false;
    }
    return true;
}

/// True when `got` is a NaN of the pattern `text`: `nan:canonical` or
/// `nan:arithmetic`, for the float type `t`.
fn matchNan(t: []const u8, text: []const u8, got: u64) bool {
    const canonical = std.mem.eql(u8, text, "nan:canonical");
    if (std.mem.eql(u8, t, "f32")) {
        const b: u32 = @truncate(got);
        if (b & 0x7f80_0000 != 0x7f80_0000 or b & 0x007f_ffff == 0) return false;
        return if (canonical) b & 0x7fff_ffff == 0x7fc0_0000 else b & 0x0040_0000 != 0;
    }
    if (got & 0x7ff0_0000_0000_0000 != 0x7ff0_0000_0000_0000 or got & 0x000f_ffff_ffff_ffff == 0) return false;
    return if (canonical) got & 0x7fff_ffff_ffff_ffff == 0x7ff8_0000_0000_0000 else got & 0x0008_0000_0000_0000 != 0;
}

fn matches(v: std.json.Value, got: u64) bool {
    const t = str(v, "type").?;
    const text = str(v, "value") orelse return true;
    if (std.mem.startsWith(u8, text, "nan:")) return matchNan(t, text, got);
    if (std.mem.eql(u8, t, "funcref") and !std.mem.eql(u8, text, "null")) return got != 0;
    const want = parseValue(v) catch return false;
    return want == got;
}

fn instanceOf(r: *Runner, action: std.json.Value) ?*exec.Instance {
    if (str(action, "module")) |name| return r.named.get(name);
    return r.current;
}

/// Runs an action. Gives the results, or an error.
fn doAction(r: *Runner, action: std.json.Value, results: *std.ArrayList(u64)) !void {
    const inst = instanceOf(r, action) orelse return error.SkippedModule;
    const field = str(action, "field").?;
    const kind = str(action, "type").?;
    const ext = inst.exportOf(field) orelse return error.NoExport;
    results.clearRetainingCapacity();
    if (std.mem.eql(u8, kind, "get")) {
        try results.append(r.a, ext.global.val);
        if (ext.global.type.val == .v128) try results.append(r.a, ext.global.hi);
        return;
    }
    const addr = ext.func;
    const ft = r.store.funcs.items[addr].type;
    const args_json = action.object.get("args").?.array.items;
    var args: std.ArrayList(u64) = .empty;
    defer args.deinit(r.a);
    for (args_json) |x| try appendValue(r.a, &args, x);
    try results.resize(r.a, mod.slots(ft.results));
    r.store.own_units = 100_000_000;
    try r.store.invoke(addr, args.items, results.items);
}

fn note(r: *Runner, ok: bool, line: i64, what: []const u8, detail: []const u8) void {
    if (std.mem.eql(u8, detail, "SkippedModule")) {
        r.skip += 1;
    } else if (ok) {
        r.pass += 1;
    } else {
        r.fail += 1;
        if (r.verbose) std.debug.print("FAIL {s}:{d} {s} {s}\n", .{ r.file, line, what, detail });
    }
}

fn runFile(r: *Runner, text: []const u8) !void {
    const parsed = try std.json.parseFromSlice(std.json.Value, r.a, text, .{});
    defer parsed.deinit();
    try runCommands(r, parsed.value.object.get("commands").?.array.items);
}

fn runCommands(r: *Runner, cmds: []const std.json.Value) !void {
    var results: std.ArrayList(u64) = .empty;
    defer results.deinit(r.a);
    for (cmds) |c| {
        const kind = str(c, "type").?;
        const line = c.object.get("line").?.integer;
        var diag: mod.Diag = .{};
        if (std.mem.eql(u8, kind, "module")) {
            r.current = null;
            if (std.mem.eql(u8, str(c, "module_type") orelse "binary", "text")) {
                r.skip += 1;
                continue;
            }
            const m = loadModule(r, str(c, "filename").?, &diag) catch |e| {
                note(r, false, line, "module", if (e == error.Malformed or e == error.Invalid) diag.msg else @errorName(e));
                continue;
            };
            const inst = instantiate(r, m) catch |e| {
                note(r, false, line, "instantiate", if (e == error.LinkFailed) r.store.link_msg else @errorName(e));
                continue;
            };
            r.current = inst;
            if (str(c, "name")) |n| try r.named.put(r.a, n, inst);
            r.pass += 1;
        } else if (std.mem.eql(u8, kind, "module_definition")) {
            const m = loadModule(r, str(c, "filename").?, &diag) catch |e| {
                note(r, false, line, "module", if (e == error.Malformed or e == error.Invalid) diag.msg else @errorName(e));
                continue;
            };
            if (str(c, "name")) |n| try r.defs.put(r.a, n, m);
            r.pass += 1;
        } else if (std.mem.eql(u8, kind, "module_instance")) {
            const m = r.defs.get(str(c, "module").?) orelse {
                note(r, false, line, "instantiate", "no module");
                continue;
            };
            const inst = instantiate(r, m) catch |e| {
                note(r, false, line, "instantiate", if (e == error.LinkFailed) r.store.link_msg else @errorName(e));
                continue;
            };
            r.current = inst;
            if (str(c, "instance")) |n| try r.named.put(r.a, n, inst);
            r.pass += 1;
        } else if (std.mem.eql(u8, kind, "thread")) {
            try startThread(r, c);
        } else if (std.mem.eql(u8, kind, "wait")) {
            joinThread(r, c);
        } else if (std.mem.eql(u8, kind, "register")) {
            const inst = if (str(c, "name")) |n| r.named.get(n) else r.current;
            if (inst) |i| try r.registered.put(r.a, str(c, "as").?, i);
        } else if (std.mem.eql(u8, kind, "action")) {
            doAction(r, c.object.get("action").?, &results) catch |e| {
                note(r, false, line, "action", @errorName(e));
                continue;
            };
            r.pass += 1;
        } else if (std.mem.eql(u8, kind, "assert_return")) {
            doAction(r, c.object.get("action").?, &results) catch |e| {
                note(r, false, line, "assert_return", @errorName(e));
                continue;
            };
            const exp = c.object.get("expected").?.array.items;
            var ok = true;
            var at: usize = 0;
            for (exp) |x| {
                // An `either` holds the results that each choice of a
                // relaxed instruction may give.
                const either = std.mem.eql(u8, str(x, "type").?, "either");
                const alts: []const std.json.Value = if (either) x.object.get("values").?.array.items else &.{x};
                const v128 = std.mem.eql(u8, str(alts[0], "type").?, "v128");
                const n: usize = if (v128) 2 else 1;
                if (at + n > results.items.len) {
                    ok = false;
                    break;
                }
                const got = results.items[at..][0..n];
                var any = false;
                for (alts) |y| {
                    if (if (v128) matchesV128(y, @as(u128, got[1]) << 64 | got[0]) else matches(y, got[0])) any = true;
                }
                if (!any) ok = false;
                at += n;
            }
            if (at != results.items.len) ok = false;
            var buf: [64]u8 = undefined;
            note(r, ok, line, "assert_return", if (results.items.len > 0) std.fmt.bufPrint(&buf, "got {x}", .{results.items[0]}) catch "" else "");
        } else if (std.mem.eql(u8, kind, "assert_trap") or std.mem.eql(u8, kind, "assert_exhaustion")) {
            const want = str(c, "text").?;
            if (doAction(r, c.object.get("action").?, &results)) |_| {
                note(r, false, line, kind, "no trap");
            } else |e| {
                const got = exec.trapText(e);
                note(r, std.mem.startsWith(u8, want, got) or std.mem.startsWith(u8, got, want), line, kind, got);
            }
        } else if (std.mem.eql(u8, kind, "assert_exception")) {
            if (doAction(r, c.object.get("action").?, &results)) |_| {
                note(r, false, line, kind, "no exception");
            } else |e| {
                note(r, e == error.Exception, line, kind, @errorName(e));
            }
        } else if (std.mem.eql(u8, kind, "assert_invalid") or std.mem.eql(u8, kind, "assert_malformed")) {
            if (!std.mem.eql(u8, str(c, "module_type") orelse "binary", "binary")) {
                r.skip += 1;
                continue;
            }
            const want: anyerror = if (kind[7] == 'i') error.Invalid else error.Malformed;
            if (loadModule(r, str(c, "filename").?, &diag)) |_| {
                note(r, false, line, kind, str(c, "text").?);
            } else |e| {
                note(r, e == want, line, kind, diag.msg);
            }
        } else if (std.mem.eql(u8, kind, "assert_unlinkable") or std.mem.eql(u8, kind, "assert_uninstantiable")) {
            const m = loadModule(r, str(c, "filename").?, &diag) catch |e| {
                note(r, false, line, kind, @errorName(e));
                continue;
            };
            if (instantiate(r, m)) |_| {
                note(r, false, line, kind, "instantiated");
            } else |e| {
                const link = e == error.LinkFailed;
                note(r, link == (kind[7] == 'u' and kind[8] == 'n' and kind[9] == 'l'), line, kind, @errorName(e));
            }
        } else {
            r.skip += 1;
        }
    }
}

pub fn main(init: std.process.Init) !u8 {
    const a = init.gpa;
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var total_pass: usize = 0;
    var total_fail: usize = 0;
    var verbose = false;
    var jit_on = true;
    for (args[1..]) |path| {
        if (std.mem.eql(u8, path, "-v")) {
            verbose = true;
            continue;
        }
        if (std.mem.eql(u8, path, "-guard")) {
            if (!@import("guard.zig").enable()) std.debug.print("wasm-spec: no guard pages here\n", .{});
            continue;
        }
        if (std.mem.eql(u8, path, "-nojit")) {
            jit_on = false;
            continue;
        }
        var arena = std.heap.ArenaAllocator.init(a);
        defer arena.deinit();
        const aa = arena.allocator();
        const dir_path = std.fs.path.dirname(path) orelse ".";
        var dir = try Io.Dir.cwd().openDir(io, dir_path, .{});
        defer dir.close(io);
        const text = try Io.Dir.cwd().readFileAlloc(io, path, aa, .limited(256 << 20));
        var store = exec.Store.init(a);
        store.fixUnits();
        store.jit_on = jit_on and store.jit_on;
        defer store.deinit();
        var r: Runner = .{ .a = aa, .io = io, .dir = dir, .store = &store, .verbose = verbose, .file = std.fs.path.basename(path) };
        try setupSpectest(&r);
        runFile(&r, text) catch |e| std.debug.print("{s}: stopped: {s}\n", .{ path, @errorName(e) });
        for (r.modules.items) |m| m.deinit();
        if (r.spectest.get("memory")) |m| a.free(m.mem.bytes);
        if (r.spectest.get("table")) |t| t.table.refs.deinit(a);
        if (r.spectest.get("table64")) |t| t.table.refs.deinit(a);
        std.debug.print("{s}: {d} pass, {d} fail, {d} skip\n", .{ r.file, r.pass, r.fail, r.skip });
        total_pass += r.pass;
        total_fail += r.fail;
    }
    std.debug.print("total: {d} pass, {d} fail\n", .{ total_pass, total_fail });
    return if (total_fail == 0) 0 else 1;
}
