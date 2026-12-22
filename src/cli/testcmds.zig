//! The test commands of the suite: stand-ins for some `test*` commands
//! of the Tcl test binary, and `memory` of a Tcl build with
//! TCL_MEM_DEBUG. The `ztcl` program registers them only with the option
//! `--test-commands`, which `./dev suite run` and jit-diff give. The
//! library, the default `ztcl` program, and the WebAssembly build do not
//! have them. Each command calls the real code of ztcl and returns its
//! result. A command that inspects C internals of Tcl has no stand-in.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl");

const regex = tcl.regex;
const Interp = tcl.Interp;
const Value = tcl.Value;
const Cmd = tcl.interp.Cmd;
const Error = tcl.Error;

/// Adds the test commands to `it`.
pub fn register(it: *Interp) !void {
    try it.register("testregexp", cmdTestRegexp);
    try it.register("testevalex", cmdTestEvalEx);
    try it.register("testlsetdrop", cmdTestLsetDrop);
    try it.register("testnativedepth", cmdTestNativeDepth);
    try it.register("testjitmaps", cmdTestJitMaps);
    try it.register("testexprlong", exprCmd(.long, false));
    try it.register("testexprdouble", exprCmd(.double, false));
    try it.register("testexprstring", exprCmd(.string, false));
    try it.register("testexprlongobj", exprCmd(.long, true));
    try it.register("testexprdoubleobj", exprCmd(.double, true));
    try it.register("memory", cmdMemory);
    try it.register("testguard", cmdTestGuard);
    try it.register("testowner", cmdTestOwner);
    try it.register("testchildheap", cmdTestChildHeap);
    // A build with the C API (-Dcext=true) has the test commands that call it.
    if (comptime has_capi) try @import("testcmds_capi.zig").register(it);
}

/// True in a build with the C API (`-Dcext=true`) at the level of Tcl
/// 9.1, the default of `-Dtcl-api`. The test commands of the C API use
/// the types of that level.
pub const has_capi = blk: {
    if (!@hasDecl(tcl.libtcl, "abi")) break :blk false;
    break :blk tcl.libtcl.abi.version == .@"9.1";
};

/// The program `tcltest` of main.test: Tcl_Main of the C API with the
/// init function of the test commands. `./dev suite run` copies the
/// `ztcl` program of a build with the C API as `ROOT/tcltest`. It
/// returns when the name of the program is not `tcltest`.
pub fn tcltestMain(a: std.mem.Allocator, args: []const [:0]const u8) !void {
    if (comptime has_capi) {
        if (args.len == 0 or !std.mem.eql(u8, std.fs.path.basename(args[0]), "tcltest")) return;
        const argv = try a.alloc([*:0]const u8, args.len);
        for (argv, args) |*d, w| d.* = (try a.dupeSentinel(u8, w, 0)).ptr;
        tcl.libtcl.app.extra.Tcl_Main(@intCast(argv.len), argv.ptr, &@import("testcmds_capi.zig").appInit);
    }
}

/// The most live bytes that `memory info` saw.
var max_live: usize = 0;

/// `memory option ?arg ...?`: the command of a Tcl build with
/// TCL_MEM_DEBUG, over the heap of ztcl. `memory info` runs a collection
/// and gives the live bytes of the heap as "current bytes allocated".
/// The heap does not count each allocation and each free, so the counts
/// of mallocs, frees, and packets are 0. The other options check their
/// words and change nothing: the heap has no guard zones, tags, or
/// trace of each allocation.
/// The compute units left at the first `testguard`.
var budget: ?u64 = null;

/// `testguard cmd ?arg ...?`: runs the command of a test with the compute units
/// that the file had at its first test. When the script reaches the
/// compute limit, the units come back and the error is one that
/// `catch` takes, so the test fails alone and the next tests run
/// (tools/suite/tcltest.tcl).
fn cmdTestGuard(it: *Interp, argv0: []const Value, _: ?*Cmd) Error!Value {
    // `testguard ?-onlimit handler? cmd ?arg ...?`: with a handler, a
    // run that reaches the limit calls the handler with the message.
    var argv = argv0;
    var handler: ?Value = null;
    if (argv.len >= 3 and std.mem.eql(u8, try it.str(argv[1]), "-onlimit")) {
        handler = argv[2];
        argv = argv[2..];
    }
    if (argv.len < 2) return it.wrongArgs("testguard ?-onlimit handler? cmd ?arg ...?");
    const b = budget orelse blk: {
        budget = it.compute_limit;
        break :blk it.compute_limit;
    };
    it.compute_limit = b;
    it.meter_mark = b;
    return it.callWords(try it.alloc().dupe(Value, argv[1..])) catch |e| {
        if (e != error.TclError or it.compute_limit != 0) return e;
        it.compute_limit = b;
        it.meter_mark = b;
        it.err.active = false;
        it.err.info = .empty;
        const msg = "compute limit reached";
        if (handler) |h| {
            const words = try it.list(h);
            const call = try it.alloc().alloc(Value, words.len + 1);
            @memcpy(call[0..words.len], words);
            call[words.len] = .{ .str = msg };
            return it.callWords(call);
        }
        return it.failCode("ZTCL SUITE COMPUTE", msg, .{});
    };
}

fn cmdMemory(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("memory option [args..]");
    const opt = try it.str(argv[1]);
    if (eql(opt, "info")) {
        if (argv.len != 2) return it.wrongArgs("memory info");
        it.collect();
        const live = it.heap.live_bytes;
        max_live = @max(max_live, live);
        const text = try std.fmt.allocPrint(it.alloc(), "{s:<25} {d:>10}\n{s:<25} {d:>10}\n{s:<25} {d:>10}\n{s:<25} {d:>10}\n{s:<25} {d:>10}\n{s:<25} {d:>10}\n", .{
            "total mallocs",             0,
            "total frees",               0,
            "current packets allocated", 0,
            "current bytes allocated",   live,
            "maximum packets allocated", 0,
            "maximum bytes allocated",   max_live,
        });
        return .{ .str = text };
    }
    const one_word = [_][]const u8{ "active", "onexit", "tag", "break_on_malloc", "trace_on_at_malloc", "objs" };
    const on_off = [_][]const u8{ "trace", "validate", "init" };
    for (one_word) |name| if (eql(opt, name)) {
        if (argv.len != 3) return it.fail("wrong # args: should be \"memory {s} arg\"", .{name});
        return Value.empty;
    };
    for (on_off) |name| if (eql(opt, name)) {
        if (argv.len != 3) return it.fail("wrong # args: should be \"memory {s} on|off\"", .{name});
        _ = try tcl.expr.truthy(it, argv[2]);
        return Value.empty;
    };
    return it.fail("bad option \"{s}\": should be active, break_on_malloc, info, init, objs, onexit, tag, trace, trace_on_at_malloc, or validate", .{opt});
}

/// `testnativedepth`: the bytes of native stack between the outermost
/// script and this command. The JIT tests compare it with and without
/// the JIT.
fn cmdTestNativeDepth(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 1) return it.wrongArgs("testnativedepth");
    return .{ .int = @intCast(it.native_base -| @frameAddress()) };
}

/// `testjitmaps`: the count of the mappings of the process that are
/// writable and executable. `tools/jit/jit-scan.tcl` runs it after a test
/// file with the JIT. It is -1 when the mappings cannot be read.
///
/// Linux reads the rights of each line of /proc/self/maps. macOS reads
/// the rights of each region with `mach_vm_region`. `machWx` has the
/// rule for a `MAP_JIT` region.
fn cmdTestJitMaps(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 1) return it.wrongArgs("testjitmaps");
    const os = comptime @import("builtin").os.tag;
    if (comptime os == .macos) return .{ .int = machWx() };
    if (comptime os != .linux) return .{ .int = -1 };
    const linux = std.os.linux;
    const rc = linux.open("/proc/self/maps", .{ .ACCMODE = .RDONLY }, 0);
    if (linux.errno(rc) != .SUCCESS) return .{ .int = -1 };
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    var count: i64 = 0;
    var buf: [8192]u8 = undefined;
    var line: [512]u8 = undefined;
    var len: usize = 0;
    while (true) {
        const n = linux.read(fd, &buf, buf.len);
        if (linux.errno(n) != .SUCCESS) return .{ .int = -1 };
        if (n == 0) break;
        for (buf[0..n]) |c| {
            if (c != '\n') {
                if (len < line.len) line[len] = c;
                len += 1;
                continue;
            }
            count += @intFromBool(wx(line[0..@min(len, line.len)]));
            len = 0;
        }
    }
    return .{ .int = count };
}

/// True when the rights field of a maps line has `w` and `x`.
fn wx(line: []const u8) bool {
    const sp = std.mem.indexOfScalar(u8, line, ' ') orelse return false;
    const perms = line[sp + 1 ..];
    return perms.len >= 3 and perms[1] == 'w' and perms[2] == 'x';
}

extern "c" var mach_task_self_: u32;
extern "c" fn mach_vm_region(task: u32, address: *u64, size: *u64, flavor: i32, info: *[16]i32, count: *u32, object: *u32) c_int;

/// The count of the regions of the task that this thread can write and
/// run, or -1 when the task has no region to read.
///
/// The walk reads the current rights of each region with
/// `mach_vm_region` (VM_REGION_BASIC_INFO_64). The page form of the JIT
/// has no region with write and execute, so its count is 0 from the
/// rights alone. The packed form has `MAP_JIT` regions with read,
/// write, and execute by design, and the write protection of each
/// thread decides whether a write faults. The system has no call that
/// reads this state, so on arm64 `writeLands` writes one byte to the
/// region, and the region counts when the write does not fault. The
/// check covers the calling thread only.
fn machWx() i64 {
    const vm_write = 2;
    const vm_exec = 4;
    var addr: u64 = 0;
    var seen: usize = 0;
    var count: i64 = 0;
    while (true) {
        var size: u64 = 0;
        var info: [16]i32 = undefined;
        var n: u32 = 9;
        var object: u32 = 0;
        if (mach_vm_region(mach_task_self_, &addr, &size, 9, &info, &n, &object) != 0) break;
        seen += 1;
        if (info[0] & (vm_write | vm_exec) == (vm_write | vm_exec)) {
            count += @intFromBool(writeLands(@ptrFromInt(@as(usize, @intCast(addr)))));
        }
        addr += size;
    }
    return if (seen == 0) -1 else count;
}

/// Set by `onFault`.
var faulted: bool = false;

/// The handler of `writeLands`. It records the fault and moves the
/// program counter past the 4 bytes of the store, so the thread goes on.
/// `uc_mcontext` is at byte 48 of the `ucontext_t` of arm64 macOS, and
/// `__ss.__pc` is at byte 272 of the machine context: 16 bytes of
/// exception state, then x0 to x28, fp, lr, and sp.
fn onFault(_: std.posix.SIG, _: *const std.posix.siginfo_t, ctx: ?*anyopaque) callconv(.c) void {
    @as(*volatile bool, &faulted).* = true;
    const uc: [*]const usize = @ptrCast(@alignCast(ctx.?));
    const mc: [*]u64 = @ptrFromInt(uc[6]);
    mc[34] += 4;
}

/// True when a write of one byte at `p` does not fault on this thread.
/// It writes the byte that `p` has, so a write that does not fault
/// changes no memory. A fault runs `onFault`. Only arm64 has the write
/// protection of a thread, so each other machine gives true.
///
/// A child process of `fork` cannot do this write: each write of the
/// child to a `MAP_JIT` page faults, with the write window open or
/// closed.
fn writeLands(p: *u8) bool {
    if (comptime @import("builtin").cpu.arch != .aarch64) return true;
    const posix = std.posix;
    const act: posix.Sigaction = .{ .handler = .{ .sigaction = onFault }, .mask = posix.sigemptyset(), .flags = std.c.SA.SIGINFO };
    var old: [2]posix.Sigaction = undefined;
    const sigs = [_]posix.SIG{ .BUS, .SEGV };
    for (sigs, &old) |sg, *o| posix.sigaction(sg, &act, o);
    defer for (sigs, &old) |sg, *o| posix.sigaction(sg, o, null);
    @as(*volatile bool, &faulted).* = false;
    const byte: u32 = p.*;
    asm volatile ("strb w1, [x0]"
        :
        : [_] "{x0}" (p),
          [_] "{w1}" (byte),
        : .{ .memory = true });
    return !@as(*volatile bool, &faulted).*;
}

/// `testlsetdrop name index value`: the dropped form of `lset`. It writes
/// in place when the variable owns its list and returns the empty string.
fn cmdTestLsetDrop(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 4) return it.wrongArgs("testlsetdrop name index value");
    const cell = (try it.findVar(it.frame, try it.str(argv[1]), false)) orelse return it.fail("can't read \"{s}\": no such variable", .{try it.str(argv[1])});
    if (!try tcl.more.lsetOwned(it, cell, argv[2], argv[3])) return it.fail("testlsetdrop: not a plain case", .{});
    return Value.empty;
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// `testregexp ?switches? exp ?string? ?matchVar? ?subMatchVar ...?`.
/// It compiles and matches with `regex.zig`.
fn cmdTestRegexp(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    var opts: regex.Options = .{};
    var indices = false;
    var about = false;
    var partial = false;
    var canmatch = false;
    var xflags = false;
    var bos = false;
    // The cflags bits of Tcl (regex.h): EXTENDED 1, ADVF 2, QUOTE 4.
    var cflags: u8 = 3;
    var i: usize = 1;
    while (i < argv.len) : (i += 1) {
        const o = try it.str(argv[i]);
        if (o.len == 0 or o[0] != '-') break;
        if (eql(o, "--")) {
            i += 1;
            break;
        } else if (eql(o, "-indices")) {
            indices = true;
        } else if (eql(o, "-nocase")) {
            opts.nocase = true;
        } else if (eql(o, "-about")) {
            about = true;
        } else if (eql(o, "-expanded")) {
            opts.expanded = true;
        } else if (eql(o, "-line")) {
            opts.linestop = true;
            opts.lineanchor = true;
        } else if (eql(o, "-linestop")) {
            opts.linestop = true;
        } else if (eql(o, "-lineanchor")) {
            opts.lineanchor = true;
        } else if (eql(o, "-xflags")) {
            // The flags are the first word after the options.
            xflags = true;
        } else break;
    }
    if (xflags) {
        if (i >= argv.len) return it.wrongArgs("testregexp ?-switch ...? exp string ?matchVar? ?subMatchVar ...?");
        for (try it.str(argv[i])) |f| switch (f) {
            // TestregexpXflags of tclTest.c changes the bits in order.
            'a' => cflags |= 2,
            'b' => cflags &= ~@as(u8, 3),
            'e' => cflags = (cflags & ~@as(u8, 3)) | 1,
            'q' => cflags = (cflags & ~@as(u8, 3)) | 4,
            's' => bos = true,
            'o' => opts.nosub = true,
            '^' => opts.notbol = true,
            '$' => opts.noteol = true,
            't' => partial = true,
            'c' => canmatch = true,
            else => {},
        };
        i += 1;
    }
    if (i >= argv.len) return it.wrongArgs("testregexp ?-switch ...? exp string ?matchVar? ?subMatchVar ...?");
    // compile of regcomp.c: QUOTE with ADVANCED, EXPANDED, or NEWLINE bits,
    // or ADVF without EXTENDED, gives REG_INVARG.
    const quote = cflags & 4 != 0;
    if ((quote and (cflags & 3 != 0 or opts.expanded or opts.linestop or opts.lineanchor)) or
        (cflags & 2 != 0 and cflags & 1 == 0))
    {
        const text = "invalid argument to regex function";
        it.result = .{ .str = "couldn't compile regular expression pattern: " ++ text };
        it.err.code = try tcl.value.newList(it.alloc(), &.{ .{ .str = "REGEXP" }, .{ .str = "REG_INVARG" }, .{ .str = text } });
        return error.TclError;
    }
    opts.syntax = if (quote) .literal else if (cflags & 3 == 3) .are else if (cflags & 1 != 0) .ere else .bre;
    const re = try regex.compile(it, try it.str(argv[i]), opts);
    if (about) return regex.aboutValue(it, re);
    if (i + 1 >= argv.len) return it.wrongArgs("testregexp ?-switch ...? exp string ?matchVar? ?subMatchVar ...?");
    const s = try it.str(argv[i + 1]);
    var m = try regex.Matcher.init(it, re, s);
    // REG_EXPECT: the last variable gets the extent of the scan, from
    // the last place with no live attempt to the last character. With
    // no match, it is the first variable.
    const extent: ?Value = if (partial) blk: {
        const from: i64 = @intCast(try m.expectStart());
        const t = try tcl.value.newList(it.alloc(), &.{ .{ .int = from }, .{ .int = @as(i64, @intCast(m.n)) - 1 } });
        break :blk t;
    } else null;
    if (!try m.search(0)) {
        if (extent) |x| if (i + 2 < argv.len) {
            _ = try it.setVar(try it.str(argv[i + 2]), x);
        };
        // REG_CANMATCH: the first variable gets the position from which a
        // match could come with more text, or -1.
        if (canmatch and i + 2 < argv.len) {
            const at: i64 = if (try m.canMatch()) |p| @intCast(p) else -1;
            _ = try it.setVar(try it.str(argv[i + 2]), .{ .int = at });
        }
        return .{ .int = 0 };
    }
    if (bos and (m.caps[0] orelse 0) != 0) return .{ .int = 0 };
    const vars = argv[i + 2 ..];
    const nvars = if (extent != null and vars.len > 0) vars.len - 1 else vars.len;
    for (vars[0..nvars], 0..) |v, k| {
        try it.setVar(try it.str(v), try regex.capValue(it, &m, k, indices));
    }
    if (extent) |x| if (vars.len > 0) {
        _ = try it.setVar(try it.str(vars[vars.len - 1]), x);
    };
    return .{ .int = 1 };
}

/// `testevalex script ?global?`: runs a script with the evaluator.
fn cmdTestEvalEx(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2 and argv.len != 3) return it.wrongArgs("testevalex script ?global?");
    const script = try it.compile(try it.str(argv[1]));
    if (argv.len == 3) {
        const saved = it.frame;
        it.frame = &it.global;
        defer it.frame = saved;
        return it.evalScript(script);
    }
    return it.evalScript(script);
}

const ExprKind = enum { long, double, string };

/// The `testexpr*` commands: `expr`, then the conversion of the C call.
/// `obj` is the form of a Tcl_Obj (`Tcl_ExprLongObj`). The forms of a C
/// string read an empty expression as 0, as Tcl_ExprLong does.
fn exprCmd(comptime kind: ExprKind, comptime obj: bool) tcl.interp.NativeFn {
    return struct {
        fn call(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
            if (argv.len != 2) return it.fail("wrong # args: should be \"{s} expression\"", .{try it.str(argv[0])});
            const text = try it.str(argv[1]);
            const v: Value = if (!obj and text.len == 0) .{ .int = 0 } else try tcl.expr.numberForm(it, try tcl.expr.eval(it, try tcl.expr.compile(it, text)));
            switch (kind) {
                .string => return v,
                .long => {
                    const x: i64 = switch (v) {
                        .int => |x| x,
                        .double => |d| @intFromFloat(d),
                        else => return it.fail("expected integer but got \"{s}\"", .{try it.str(v)}),
                    };
                    return .{ .str = try std.fmt.allocPrint(it.alloc(), "This is a result: {d}", .{x}) };
                },
                .double => {
                    const d: f64 = switch (v) {
                        .int => |x| @floatFromInt(x),
                        .double => |x| x,
                        .str => |s| tcl.value.parseDouble(s) orelse return it.fail("expected floating-point number but got \"{s}\"", .{s}),
                        else => return it.fail("expected floating-point number but got \"{s}\"", .{try it.str(v)}),
                    };
                    return .{ .str = try std.fmt.allocPrint(it.alloc(), "This is a result: {s}", .{try tcl.value.formatDouble(it.alloc(), d)}) };
                },
            }
        }
    }.call;
}

/// `testchildheap bool`: with a true value, each later child of this
/// interpreter gets a heap of its own (`Interp.child_own_heap`, #2569).
fn cmdTestChildHeap(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("testchildheap bool");
    it.child_own_heap = try tcl.expr.truthy(it, argv[1]);
    return Value.empty;
}

/// `testowner CHILD`: the heap bytes of the owner of the child interp
/// CHILD (a name of a child of this interp), after a collection, as a
/// dict. `owner` is the count of the owner and its descendants; `spans`
/// the bytes of the pages and large blocks it holds; `used` the bytes of
/// its blocks in use, by kind (`scan`, which can hold a pointer, and
/// `noscan`, such as text) and by block size; `slack` the free blocks
/// of its pages; `store` the charges of its uses of the code store.
fn cmdTestOwner(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("testowner child");
    const name = try it.str(argv[1]);
    const c = it.children.get(name) orelse return it.fail("no child \"{s}\"", .{name});
    c.it.collect();
    const h = c.it.heap;
    const o = c.it.mem_own orelse return it.fail("child \"{s}\" has no owner", .{name});
    var n: [12]u64 = @splat(0);
    const K = enum { spans, used, slack, scan, noscan, le64, le256, le1k, le8k, large, store, nspans };
    for (h.spans.items) |s| {
        if (s.owner != o) continue;
        n[@backingInt(K.spans)] += s.len;
        n[@backingInt(K.nspans)] += 1;
        var used: u64 = s.len;
        if (!s.large) {
            var nfree: u64 = 0;
            for (s.free[0..s.nwords]) |w| nfree += @popCount(w);
            used = (s.count - nfree) * s.size;
            n[@backingInt(K.slack)] += s.len - used;
        }
        n[@backingInt(K.used)] += used;
        n[@backingInt(if (s.noscan) K.noscan else K.scan)] += used;
        const b: K = if (s.large) .large else if (s.size <= 64) .le64 else if (s.size <= 256) .le256 else if (s.size <= 1024) .le1k else .le8k;
        n[@backingInt(b)] += used;
    }
    for (h.shared.items) |u| {
        if (u.owner == o) n[@backingInt(K.store)] += u.size;
    }
    const a = it.alloc();
    const out = try a.alloc(Value, 2 * (n.len + 1));
    out[0] = .{ .str = "owner" };
    out[1] = .{ .int = @intCast(o.bytes) };
    for (n, 0..) |v, i| {
        out[2 + 2 * i] = .{ .str = @tagName(@as(K, @fromBackingInt(@intCast(i)))) };
        out[3 + 2 * i] = .{ .int = @intCast(v) };
    }
    return tcl.value.wrapList(a, out);
}
