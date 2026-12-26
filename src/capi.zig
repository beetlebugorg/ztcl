//! The C API of ztcl for a native app: `include/ztcl.h`, in the static
//! library `libztcl-embed.a` of `zig build embed` and `zig build ios`.
//!
//! A handle owns one `Interp` and the text of the last result. The
//! interpreter has the defaults of the library: no capability, so no
//! command reaches the files, the network, the processes, the clock, or
//! the environment of the host, and `puts` goes to the callback of the
//! embedder. The memory comes from the C allocator. A handle is for one
//! thread at a time.
//!
//! The JIT is in a build only on a target with a backend (`build.zig`).
//! An iOS build has none, so each proc runs in the interpreter, as App
//! Store rules want: no page of the app is both written and run.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const ztcl = @import("ztcl");

pub const std_options: std.Options = .{ .logFn = noLog, .signal_stack_size = ztcl.sys.signal_stack_size };

fn noLog(comptime _: std.log.Level, comptime _: @EnumLiteral(), comptime _: []const u8, _: anytype) void {}

/// The `Io` of `std.debug`: the libc `Io` of `procio` on iOS, because the
/// default `Threaded` of Zig 0.17 does not compile for iOS, and the
/// default elsewhere. A panic and a Debug build reach it.
pub const std_options_debug_io: std.Io = if (@import("builtin").os.tag == .ios) ztcl.procio.libc_io else std.Options.debug_threaded_io.?.io();

const gpa = std.heap.c_allocator;

/// The callback of `ztcl_set_output`: the bytes of one write of `puts`.
pub const OutputFn = *const fn (ctx: ?*anyopaque, bytes: [*]const u8, len: usize) callconv(.c) void;

pub const Handle = struct {
    it: ztcl.Interp,
    /// The text of the last result, owned by the handle, with a zero
    /// byte after it.
    result: std.ArrayList(u8) = .empty,
    /// A copy of the environment of the process for `exec` and `env`, as
    /// `NAME=VALUE`, made by `ztcl_allow`.
    env: [][:0]u8 = &.{},
    out_fn: ?OutputFn = null,
    out_ctx: ?*anyopaque = null,
    err_fn: ?OutputFn = null,
    err_ctx: ?*anyopaque = null,
    /// The text of `ztcl_error_info`, with a zero byte after it.
    info: std.ArrayList(u8) = .empty,
    /// The `HostCmd` of each command of `ztcl_register`.
    host_cmds: std.DoublyLinkedList = .{},
};

/// The callback of `ztcl_register`: the words of one call of the
/// command, each with a zero byte after it. It gives 0, or 1 for an
/// error, with the text of `ztcl_set_result`.
pub const CommandFn = *const fn (ctx: ?*anyopaque, h: *Handle, argc: usize, argv: [*]const [*:0]const u8, lens: [*]const usize) callconv(.c) c_int;

/// The data of a command of `ztcl_register`, freed with the command, or
/// after the end of the interpreter. A list of the handle has each one.
const HostCmd = struct { h: *Handle, f: CommandFn, ctx: ?*anyopaque, node: std.DoublyLinkedList.Node = .{} };

fn write(ctx: ?*anyopaque, bytes: []const u8) void {
    const h: *Handle = @ptrCast(@alignCast(ctx.?));
    if (h.out_fn) |f| f(h.out_ctx, bytes.ptr, bytes.len);
}

/// `puts stderr`: the function of `ztcl_set_error_output`, or the one of
/// `ztcl_set_output` when there is none.
fn writeErr(ctx: ?*anyopaque, bytes: []const u8) void {
    const h: *Handle = @ptrCast(@alignCast(ctx.?));
    if (h.err_fn) |f| return f(h.err_ctx, bytes.ptr, bytes.len);
    write(ctx, bytes);
}

fn setResult(h: *Handle, text: []const u8) void {
    h.result.clearRetainingCapacity();
    h.result.ensureTotalCapacity(gpa, text.len + 1) catch {
        h.result.clearRetainingCapacity();
        return;
    };
    h.result.appendSliceAssumeCapacity(text);
    h.result.appendAssumeCapacity(0);
}

/// The result of an error of the interp: its message, or the name of a
/// Zig error.
fn setError(h: *Handle, e: anyerror) void {
    setResult(h, if (e == error.TclError) h.it.str(h.it.result) catch "out of memory" else @errorName(e));
}

/// A function and its context for the text of `puts`.
pub const Output = struct { f: ?OutputFn, ctx: ?*anyopaque };

/// A function and its context for a command of `ztcl_register`.
pub const Command = struct { f: ?CommandFn, ctx: ?*anyopaque };

/// The typed functions of the C API, one for each entry of the model,
/// with the name of the entry. `cApi` makes the export `ztcl_NAME` of
/// each one. An error gives the code of a fail of the entry: see
/// `status`.
pub const core = struct {
    pub fn new() error{OutOfMemory}!*Handle {
        const h = try gpa.create(Handle);
        h.* = .{ .it = undefined };
        h.it.init(gpa) catch {
            gpa.destroy(h);
            return error.OutOfMemory;
        };
        h.it.output = .{ .ctx = h, .write = write, .err = writeErr, .err_ctx = h };
        h.it.mem_limit = 2 << 30;
        return h;
    }

    pub fn delete(h: *Handle) void {
        // The end of the interpreter runs scripts, such as the `finalize`
        // of a channel, and they can call a command of the host. It runs
        // no delete callback: free the commands that are left after it.
        h.it.deinit();
        while (h.host_cmds.popFirst()) |n| gpa.destroy(@as(*HostCmd, @fieldParentPtr("node", n)));
        h.result.deinit(gpa);
        h.info.deinit(gpa);
        freeEnv(gpa, h.env);
        gpa.destroy(h);
    }

    pub fn set_output(h: *Handle, w: Output) void {
        h.out_fn = w.f;
        h.out_ctx = w.ctx;
    }

    pub fn set_error_output(h: *Handle, w: Output) void {
        h.err_fn = w.f;
        h.err_ctx = w.ctx;
    }

    /// Call it before the first script.
    pub fn set_tcl_version(h: *Handle, v: []const u8) error{ NoLevel, OutOfMemory }!void {
        try h.it.setTclVersion(ztcl.interp.TclVersion.parse(v) orelse return error.NoLevel);
    }

    pub fn set_clock_precision(h: *Handle, microseconds: u64) void {
        if (h.it.hosts.clock) |*c| c.precision = @intCast(@max(1, @min(microseconds, 1_000_000)));
    }

    pub fn set_wait_limit(h: *Handle, microseconds: u64) void {
        h.it.wait_limit = @intCast(@min(microseconds, std.math.maxInt(i64)));
    }

    pub fn set_compute_limit(h: *Handle, units: u64) void {
        h.it.compute_limit = units;
    }

    pub fn compute_left(h: *Handle) u64 {
        return h.it.compute_limit;
    }

    pub fn set_child_heap(h: *Handle, own: bool) void {
        h.it.child_own_heap = own;
    }

    pub fn set_mem_limit(h: *Handle, bytes: usize) void {
        h.it.mem_limit = bytes;
    }

    /// No path of a script reaches outside the root folder.
    pub fn set_root(h: *Handle, dir: []const u8) error{ CannotOpen, OutOfMemory }!void {
        ztcl.fsroot.setRoot(&h.it, dir) catch |e| return if (e == error.OutOfMemory) error.OutOfMemory else error.CannotOpen;
        try h.it.allow(@backingInt(ztcl.interp.Capability.file) | @backingInt(ztcl.interp.Capability.channels));
    }

    /// The entropy of the system for `ztcl::crypto random` (ztcl#2536).
    fn systemEntropy(_: ?*anyopaque, buf: []u8) bool {
        ztcl.isoproto.entropy(buf);
        return true;
    }

    pub fn deny(h: *Handle, names: []const u8) error{ UnknownName, OutOfMemory }!void {
        const bits = ztcl.interp.Capability.parse(names) orelse return error.UnknownName;
        try h.it.deny(bits);
    }

    pub fn allow(h: *Handle, names: []const u8) error{ UnknownName, OutOfMemory }!void {
        const bits = ztcl.interp.Capability.parse(names) orelse return error.UnknownName;
        const timed = @backingInt(ztcl.interp.Capability.clock) | @backingInt(ztcl.interp.Capability.event);
        const env_bits = @backingInt(ztcl.interp.Capability.exec) | @backingInt(ztcl.interp.Capability.env);
        if (bits & env_bits != 0 and h.env.len == 0) {
            h.env = try copyEnv(gpa);
            h.it.hosts.env = h.env;
        }
        if (comptime !@import("builtin").cpu.arch.isWasm()) {
            if (bits & @backingInt(ztcl.interp.Capability.random) != 0 and h.it.hosts.random == null) h.it.hosts.random = .{ .fill = systemEntropy };
        }
        if (bits & timed != 0) {
            if (h.it.hosts.clock == null) h.it.hosts.clock = .{ .now = realNow };
            if (h.it.hosts.event == null) h.it.hosts.event = .{ .now = awakeNow, .sleep = sleepMicros };
        }
        try h.it.allow(bits);
        if (bits & @backingInt(ztcl.interp.Capability.channels) != 0 and h.it.chans.table.get("stdin") == null) {
            ztcl.chan.useStdio(&h.it) catch return error.OutOfMemory;
        }
        // The files of the host, as the `ztcl` program gives them with no
        // --root. A root of ztcl_set_root stays.
        const fs_bits = @backingInt(ztcl.interp.Capability.file) | @backingInt(ztcl.interp.Capability.channels);
        if (bits & fs_bits != 0 and h.it.fs.path.len == 0 and !h.it.fs.host and h.it.fs.ro.len == 0) {
            ztcl.fsroot.setHost(&h.it) catch |e| return if (e == error.OutOfMemory) error.OutOfMemory else error.UnknownName;
        }
    }

    pub fn eval(h: *Handle, script: []const u8) error{TclError}!void {
        if (h.it.eval(script)) |v| {
            setResult(h, h.it.str(v) catch "out of memory");
        } else |e| {
            setError(h, e);
            return error.TclError;
        }
    }

    /// The text stays valid until the next call with the handle.
    pub fn result(h: *Handle) [:0]const u8 {
        if (h.result.items.len == 0) return "";
        return h.result.items[0 .. h.result.items.len - 1 :0];
    }

    /// The text stays valid until the next call of this function.
    pub fn error_info(h: *Handle) [:0]const u8 {
        const v = h.it.getVarQuiet("::errorInfo") catch null;
        const text = if (v) |x| h.it.str(x) catch "" else "";
        h.info.clearRetainingCapacity();
        h.info.ensureTotalCapacity(gpa, text.len + 1) catch return "";
        h.info.appendSliceAssumeCapacity(text);
        h.info.appendAssumeCapacity(0);
        return h.info.items[0..text.len :0];
    }

    pub fn set_var(h: *Handle, name: []const u8, value: []const u8) error{ TclError, OutOfMemory }!void {
        const v = try h.it.alloc().dupe(u8, value);
        h.it.setVar(name, .{ .str = v }) catch |e| {
            if (e == error.OutOfMemory) return error.OutOfMemory;
            setError(h, e);
            return error.TclError;
        };
        setResult(h, value);
    }

    pub fn get_var(h: *Handle, name: []const u8) error{TclError}!void {
        if (h.it.getVar(name)) |v| {
            setResult(h, h.it.str(v) catch "out of memory");
        } else |e| {
            setError(h, e);
            return error.TclError;
        }
    }

    pub fn register(h: *Handle, name: []const u8, cmd: Command) error{OutOfMemory}!void {
        const hc = try gpa.create(HostCmd);
        errdefer gpa.destroy(hc);
        hc.* = .{ .h = h, .f = cmd.f orelse return error.OutOfMemory, .ctx = cmd.ctx };
        h.host_cmds.append(&hc.node);
        errdefer h.host_cmds.remove(&hc.node);
        const a = h.it.alloc();
        const owned = try a.dupe(u8, std.mem.trimStart(u8, name, ":"));
        const c = try a.create(ztcl.interp.Command);
        c.* = .{ .name = owned, .impl = .{ .native = hostCall }, .ctx = hc, .on_delete = hostGone };
        if (h.it.commands.fetchRemove(owned)) |old| if (old.value.on_delete) |od| od(&h.it, old.value);
        try h.it.putCommand(a, owned, c);
        h.it.epoch += 1;
    }

    pub fn set_result(h: *Handle, text: []const u8) void {
        setResult(h, text);
    }

    pub fn has_jit() bool {
        return ztcl.has_jit;
    }

    pub fn wasm_guard_pages() bool {
        return ztcl.wasmGuardPages();
    }

    pub fn version() [:0]const u8 {
        return version_z;
    }
};

/// The `Io` of the clock and the event loop of `ztcl_allow`.
fn hostIo() std.Io {
    return std_options_debug_io;
}

fn realNow(_: ?*anyopaque) i64 {
    return @intCast(@divFloor(std.Io.Clock.real.now(hostIo()).toNanoseconds(), 1000));
}

fn awakeNow(_: ?*anyopaque) i64 {
    return @intCast(@divFloor(std.Io.Clock.awake.now(hostIo()).toNanoseconds(), 1000));
}

fn sleepMicros(_: ?*anyopaque, micros: i64) void {
    std.Io.sleep(hostIo(), .fromNanoseconds(micros * 1000), .awake) catch {};
}

/// A copy of the environment of the process, as the `ztcl` program gives
/// it to `exec` and to the array `env`.
fn copyEnv(a: std.mem.Allocator) ![][:0]u8 {
    return copyEnvOf(a, if (on_windows) .{ .ptr = std.os.windows.peb().ProcessParameters.Environment } else std.c.environ);
}

const on_windows = @import("builtin").os.tag == .windows;
const EnvBlock = if (on_windows) std.process.Environ.WindowsBlock.View else @TypeOf(std.c.environ);

/// A copy of the environment `from`.
fn copyEnvOf(a: std.mem.Allocator, from: EnvBlock) ![][:0]u8 {
    if (on_windows) {
        var map = std.process.Environ.Map.init(a);
        defer map.deinit();
        try map.putWindowsBlock(from);
        const out = try a.alloc([:0]u8, map.count());
        var done: usize = 0;
        errdefer {
            for (out[0..done]) |e| a.free(e);
            a.free(out);
        }
        var e = map.iterator();
        while (e.next()) |kv| : (done += 1) out[done] = try std.fmt.allocPrintSentinel(a, "{s}={s}", .{ kv.key_ptr.*, kv.value_ptr.* }, 0);
        return out;
    }
    var n: usize = 0;
    while (from[n] != null) n += 1;
    const out = try a.alloc([:0]u8, n);
    var done: usize = 0;
    errdefer {
        for (out[0..done]) |e| a.free(e);
        a.free(out);
    }
    while (done < n) : (done += 1) out[done] = try a.dupeSentinel(u8, std.mem.span(from[done].?), 0);
    return out;
}

fn freeEnv(a: std.mem.Allocator, env: [][:0]u8) void {
    for (env) |e| a.free(e);
    if (env.len != 0) a.free(env);
}

fn hostGone(_: *ztcl.Interp, c: *ztcl.interp.Command) void {
    const hc: *HostCmd = @ptrCast(@alignCast(c.ctx orelse return));
    hc.h.host_cmds.remove(&hc.node);
    gpa.destroy(hc);
    c.ctx = null;
}

/// A call of a command of `ztcl_register`: the words go to the callback
/// as C strings, and its result text becomes the result or the error.
fn hostCall(it: *ztcl.Interp, argv: []const ztcl.Value, _: ?*ztcl.interp.Cmd) ztcl.interp.Error!ztcl.Value {
    const self = it.findCommand(try it.str(argv[0])) orelse return it.fail("invalid command name", .{});
    const hc: *HostCmd = @ptrCast(@alignCast(self.ctx.?));
    const a = it.alloc();
    const ptrs = try a.alloc([*:0]const u8, argv.len);
    const lens = try a.alloc(usize, argv.len);
    for (argv, 0..) |w, i| {
        const t = try a.dupeSentinel(u8, try it.str(w), 0);
        ptrs[i] = t.ptr;
        lens[i] = t.len;
    }
    // The callback can delete or replace its own command, which frees `hc`.
    const h = hc.h;
    h.result.clearRetainingCapacity();
    const rc = hc.f(hc.ctx, h, argv.len, ptrs.ptr, lens.ptr);
    const text = if (h.result.items.len == 0) "" else h.result.items[0 .. h.result.items.len - 1];
    const owned = try a.dupe(u8, text);
    if (rc != 0) return it.fail("{s}", .{owned});
    return .{ .str = owned };
}

/// The model of this API (`src/api/ztcl.zig`), from which bindgen writes
/// `include/ztcl.h` and the bindings.
const model = ztcl.api;

comptime {
    for (model.fns) |f| @export(&Export(f).call, .{ .name = model.name ++ "_" ++ f.name });
}

/// The C types of a parameter of a core function. A text is a pointer
/// and a length.
fn cTypes(comptime T: type) []const type {
    return switch (T) {
        *Handle => &.{*Handle},
        []const u8 => &.{ [*]const u8, usize },
        Output => &.{ ?OutputFn, ?*anyopaque },
        Command => &.{ ?CommandFn, ?*anyopaque },
        u64, usize => &.{T},
        bool => &.{c_int},
        else => @compileError("cApi: no C form of " ++ @typeName(T)),
    };
}

fn Payload(comptime R: type) type {
    return switch (@typeInfo(R)) {
        .error_union => |e| e.payload,
        else => R,
    };
}

/// The C result of a core function with the result `R`: a status for an
/// error union with no value, a handle or null for `new`, an `int` for a
/// `bool`, and a C string for a text.
fn CResult(comptime R: type) type {
    const P = Payload(R);
    if (P == *Handle) return ?*Handle;
    if (@typeInfo(R) == .error_union) {
        if (P != void) @compileError("cApi: an error union with a value");
        return c_int;
    }
    return switch (R) {
        void, u64, usize => R,
        bool => c_int,
        [:0]const u8 => [*:0]const u8,
        else => @compileError("cApi: no C form of the result " ++ @typeName(R)),
    };
}

/// The C parameters of the export of `f`. A function of the kind `text`
/// gets a pointer for the length after the handle.
fn cParams(comptime f: model.Fn, comptime F: type) []const type {
    var out: []const type = &.{};
    for (@typeInfo(F).@"fn".param_types, 0..) |p, i| {
        out = out ++ cTypes(p.?);
        if (i == 0 and f.kind == .text) out = out ++ .{?*usize};
    }
    return out;
}

/// The code of the error `e` of the entry `f`: the fail "out of memory"
/// for `error.OutOfMemory`, else the first other fail.
fn status(comptime f: model.Fn, e: anyerror) c_int {
    inline for (f.fails) |x| {
        if ((e == error.OutOfMemory) == std.mem.eql(u8, x.text, model.oom.text)) return x.code;
    }
    return 1;
}

/// The export of the entry `f` of the model: the C function over the core
/// function of the same name, with the C types of `cTypes` and `CResult`.
/// The adapter checks the C types against the types of the model, so a
/// model and a library that drift apart fail the build.
pub fn cApi(comptime f: model.Fn) @TypeOf(Export(f).call) {
    return Export(f).call;
}

fn Export(comptime f: model.Fn) type {
    const impl = @field(core, f.name);
    const F = @TypeOf(impl);
    const P = cParams(f, F);
    const R = CResult(@typeInfo(F).@"fn".return_type.?);
    checkModel(f, P, R);
    return switch (P.len) {
        0 => struct {
            fn call() callconv(.c) R {
                return run(f, .{});
            }
        },
        1 => struct {
            fn call(a: P[0]) callconv(.c) R {
                return run(f, .{a});
            }
        },
        2 => struct {
            fn call(a: P[0], b: P[1]) callconv(.c) R {
                return run(f, .{ a, b });
            }
        },
        3 => struct {
            fn call(a: P[0], b: P[1], c: P[2]) callconv(.c) R {
                return run(f, .{ a, b, c });
            }
        },
        4 => struct {
            fn call(a: P[0], b: P[1], c: P[2], d: P[3]) callconv(.c) R {
                return run(f, .{ a, b, c, d });
            }
        },
        5 => struct {
            fn call(a: P[0], b: P[1], c: P[2], d: P[3], e: P[4]) callconv(.c) R {
                return run(f, .{ a, b, c, d, e });
            }
        },
        else => @compileError("cApi: too many parameters for " ++ f.name),
    };
}

/// Converts the C arguments `c` to the arguments of the core function,
/// calls it, and converts its result.
fn run(comptime f: model.Fn, c: anytype) CResult(@typeInfo(@TypeOf(@field(core, f.name))).@"fn".return_type.?) {
    const impl = @field(core, f.name);
    const info = @typeInfo(@TypeOf(impl)).@"fn";
    const Args = std.meta.ArgsTuple(@TypeOf(impl));
    var args: Args = undefined;
    comptime var k = 0;
    var len_out: ?*usize = null;
    inline for (info.param_types, 0..) |p, i| {
        const T = p.?;
        args[i] = switch (T) {
            []const u8 => c[k][0..c[k + 1]],
            Output => .{ .f = c[k], .ctx = c[k + 1] },
            Command => .{ .f = c[k], .ctx = c[k + 1] },
            bool => c[k] != 0,
            else => c[k],
        };
        k += comptime cTypes(T).len;
        if (i == 0 and f.kind == .text) {
            len_out = c[k];
            k += 1;
        }
    }
    const R = info.return_type.?;
    const out = @call(.auto, impl, args);
    if (@typeInfo(R) == .error_union) {
        if (Payload(R) == *Handle) return out catch null;
        out catch |e| return status(f, e);
        return 0;
    }
    return switch (R) {
        bool => @intFromBool(out),
        [:0]const u8 => blk: {
            if (len_out) |l| l.* = out.len;
            break :blk out.ptr;
        },
        else => out,
    };
}

/// Checks the C types of an export against the types of its entry in
/// the model.
fn checkModel(comptime f: model.Fn, comptime got: []const type, comptime got_ret: type) void {
    const name = model.name ++ "_" ++ f.name;
    var want: []const type = &.{};
    switch (f.kind) {
        .new, .static => {},
        .delete, .method, .eval => want = want ++ .{*Handle},
        .text => want = want ++ .{ *Handle, ?*usize },
    }
    for (f.params) |p| want = want ++ switch (p.type) {
        .text => .{ [*]const u8, usize },
        .output => .{ ?OutputFn, ?*anyopaque },
        .command => .{ ?CommandFn, ?*anyopaque },
        .u64 => .{u64},
        .bool => .{c_int},
        .usize => .{usize},
        else => @compileError(name ++ ": no C form of the parameter " ++ p.name),
    };
    const ret = switch (f.ret) {
        .void => void,
        .handle => ?*Handle,
        .status, .bool => c_int,
        .u64 => u64,
        .usize => usize,
        .cstr => [*:0]const u8,
        else => @compileError(name ++ ": no C form of the result"),
    };
    if (got.len != want.len) @compileError(name ++ ": the core function and the model have another count of parameters");
    for (got, want) |p, t| if (p != t) @compileError(name ++ ": a parameter of the core function is not " ++ @typeName(t));
    if (got_ret != ret) @compileError(name ++ ": the result of the core function is not " ++ @typeName(ret));
    for (f.fails) |x| if (x.code == 0) @compileError(name ++ ": a fail with the code 0");
}

/// The C name of a type of an export, for `dump`.
fn cName(comptime T: type) []const u8 {
    return switch (T) {
        *Handle, ?*Handle => "ztcl *",
        [*]const u8, [*:0]const u8 => "const char *",
        usize => "size_t",
        ?*usize => "size_t *",
        u64 => "uint64_t",
        c_int => "int",
        void => "void",
        ?OutputFn => "ztcl_output_fn",
        ?CommandFn => "ztcl_command_fn",
        ?*anyopaque => "void *",
        else => @compileError("cApi: no C name of " ++ @typeName(T)),
    };
}

/// Writes the table of the exports for `zig build api-dump`: one line
/// for each export, with its name, its C signature, and its core
/// function, separated by tabs.
pub fn dump(w: *std.Io.Writer) !void {
    try w.writeAll("# surface\tname\tC signature\tcore function\n");
    inline for (model.fns) |f| {
        const E = Export(f);
        const info = @typeInfo(@TypeOf(E.call)).@"fn";
        const name = model.name ++ "_" ++ f.name;
        try w.print("capi\t{s}\t{s}{s}{s}(", .{ name, cName(info.return_type.?), if (cName(info.return_type.?)[cName(info.return_type.?).len - 1] == '*') "" else " ", name });
        if (info.param_types.len == 0) try w.writeAll("void");
        inline for (info.param_types, 0..) |p, i| {
            if (i != 0) try w.writeAll(", ");
            try w.writeAll(cName(p.?));
        }
        try w.print(")\tcapi.core.{s}: {s}\n", .{ f.name, comptime ztcl.api_dump.signature(@TypeOf(@field(core, f.name))) });
    }
    try ztcl.api_dump.write(w);
}

const version_z: [:0]const u8 = (ztcl.version ++ "\x00")[0..ztcl.version.len :0];

/// The entry of the model with the name `name`.
fn entry(comptime name: []const u8) model.Fn {
    for (model.fns) |f| if (std.mem.eql(u8, f.name, name)) return f;
    @compileError("no entry " ++ name);
}

/// The export of the entry `name`, for the tests.
fn exp(comptime name: []const u8) @TypeOf(Export(entry(name)).call) {
    return Export(entry(name)).call;
}

const ztcl_new = exp("new");
const ztcl_delete = exp("delete");
const ztcl_eval = exp("eval");
const ztcl_result = exp("result");
const ztcl_allow = exp("allow");
const ztcl_deny = exp("deny");
const ztcl_set_wait_limit = exp("set_wait_limit");
const ztcl_set_clock_precision = exp("set_clock_precision");
const ztcl_set_output = exp("set_output");
const ztcl_set_error_output = exp("set_error_output");
const ztcl_set_root = exp("set_root");
const ztcl_set_tcl_version = exp("set_tcl_version");
const ztcl_set_compute_limit = exp("set_compute_limit");
const ztcl_set_var = exp("set_var");
const ztcl_get_var = exp("get_var");
const ztcl_register = exp("register");
const ztcl_set_result = exp("set_result");
const ztcl_error_info = exp("error_info");
const ztcl_version = exp("version");

fn evalText(h: *Handle, s: []const u8) c_int {
    return ztcl_eval(h, s.ptr, s.len);
}

fn collect(ctx: ?*anyopaque, bytes: [*]const u8, len: usize) callconv(.c) void {
    const out: *std.ArrayList(u8) = @ptrCast(@alignCast(ctx.?));
    out.appendSlice(std.testing.allocator, bytes[0..len]) catch {};
}

test "capi: eval, result, output, and errors" {
    const h = ztcl_new().?;
    defer ztcl_delete(h);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(std.testing.allocator);
    ztcl_set_output(h, collect, &out);
    try std.testing.expectEqual(@as(c_int, 0), evalText(h, "puts hi; expr {6*7}"));
    var n: usize = 0;
    try std.testing.expectEqualStrings("42", std.mem.span(ztcl_result(h, &n)));
    try std.testing.expectEqual(@as(usize, 2), n);
    try std.testing.expectEqualStrings("hi\n", out.items);
    // puts stderr goes to the function of ztcl_set_output until the
    // error output has a function of its own.
    try std.testing.expectEqual(@as(c_int, 0), evalText(h, "puts stderr e1"));
    try std.testing.expectEqualStrings("hi\ne1\n", out.items);
    var err_out: std.ArrayList(u8) = .empty;
    defer err_out.deinit(std.testing.allocator);
    ztcl_set_error_output(h, collect, &err_out);
    try std.testing.expectEqual(@as(c_int, 0), evalText(h, "puts stderr e2; puts o2"));
    try std.testing.expectEqualStrings("e2\n", err_out.items);
    try std.testing.expectEqualStrings("hi\ne1\no2\n", out.items);
    try std.testing.expectEqual(@as(c_int, 1), evalText(h, "error boom"));
    try std.testing.expectEqualStrings("boom", std.mem.span(ztcl_result(h, null)));
    try std.testing.expectEqual(@as(c_int, 1), ztcl_set_tcl_version(h, "7.0", 3));
    try std.testing.expectEqual(@as(c_int, 0), ztcl_set_tcl_version(h, "8.6", 3));
}

test "capi: no command reaches the host" {
    const h = ztcl_new().?;
    defer ztcl_delete(h);
    for ([_][]const u8{
        "open /etc/hosts", "file exists /", "socket localhost 80", "exec true",
        "set ::env(HOME)", "after 1",       "vwait x",             "package require x",
        "interp create",   "load x",
    }) |s| {
        try std.testing.expectEqual(@as(c_int, 1), evalText(h, s));
    }
}

test "capi: the root folder keeps the files of a script in it" {
    if (comptime !ztcl.fsroot.supported) return error.SkipZigTest;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [128]u8 = undefined;
    const dir = try std.fmt.bufPrint(&buf, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    const h = ztcl_new().?;
    defer ztcl_delete(h);
    try std.testing.expectEqual(@as(c_int, 1), evalText(h, "file exists x"));
    try std.testing.expectEqual(@as(c_int, 0), ztcl_set_root(h, dir.ptr, dir.len));
    try std.testing.expectEqual(@as(c_int, 0), evalText(h, "set f [open notes.txt w]; puts $f hello; close $f; set f [open notes.txt]; set t [read -nonewline $f]; close $f; set t"));
    try std.testing.expectEqualStrings("hello", std.mem.span(ztcl_result(h, null)));
    try std.testing.expectEqual(@as(c_int, 1), evalText(h, "open /etc/hosts"));
    try std.testing.expectEqual(@as(c_int, 1), evalText(h, "exec true"));
}

test "capi: clock is on in a new interp, and ztcl_deny turns it off (ztcl#2556)" {
    const h = ztcl_new().?;
    defer ztcl_delete(h);
    try std.testing.expectEqual(@as(c_int, 0), evalText(h, "expr {[clock seconds] > 1700000000}"));
    try std.testing.expectEqualStrings("1", std.mem.span(ztcl_result(h, null)));
    // The default zone is UTC, and the precision is a setting.
    try std.testing.expectEqual(@as(c_int, 0), evalText(h, "clock format 0 -format %H:%M"));
    try std.testing.expectEqualStrings("00:00", std.mem.span(ztcl_result(h, null)));
    ztcl_set_clock_precision(h, 1000);
    try std.testing.expectEqual(@as(c_int, 0), evalText(h, "expr {[clock clicks -microseconds] % 1000 + [clock microseconds] % 1000}"));
    try std.testing.expectEqualStrings("0", std.mem.span(ztcl_result(h, null)));
    try std.testing.expectEqual(@as(c_int, 1), ztcl_deny(h, "nosuch", 6));
    try std.testing.expectEqual(@as(c_int, 0), ztcl_deny(h, "clock", 5));
    try std.testing.expectEqual(@as(c_int, 0), evalText(h, "list [info commands clock] [info commands time] [namespace exists ::msgcat]"));
    try std.testing.expectEqualStrings("{} {} 0", std.mem.span(ztcl_result(h, null)));
}

test "capi: a wait past the wall time limit ends with an error (ztcl#2556)" {
    const h = ztcl_new().?;
    defer ztcl_delete(h);
    try std.testing.expectEqual(@as(c_int, 0), ztcl_allow(h, "event", 5));
    ztcl_set_wait_limit(h, 50_000);
    try std.testing.expectEqual(@as(c_int, 1), evalText(h, "after 60000 {set ::x 1}; vwait ::x"));
    try std.testing.expectEqualStrings("the wait ran past the wall time limit of the embedder", std.mem.span(ztcl_result(h, null)));
    try std.testing.expectEqual(@as(c_int, 0), evalText(h, "after 10 {set ::y 1}; vwait ::y; set ::y"));
}

test "capi: ztcl_allow turns on capabilities by name" {
    const h = ztcl_new().?;
    defer ztcl_delete(h);
    try std.testing.expectEqual(@as(c_int, 1), evalText(h, "after 1 {set x 1}"));
    try std.testing.expectEqual(@as(c_int, 1), ztcl_allow(h, "nosuch", 6));
    const names = "event,package,clock";
    try std.testing.expectEqual(@as(c_int, 0), ztcl_allow(h, names.ptr, names.len));
    try std.testing.expectEqual(@as(c_int, 0), evalText(h, "after 1 {set ::x done}; vwait ::x; set x"));
    try std.testing.expectEqualStrings("done", std.mem.span(ztcl_result(h, null)));
    try std.testing.expectEqual(@as(c_int, 0), evalText(h, "expr {[clock seconds] > 1700000000}"));
    try std.testing.expectEqualStrings("1", std.mem.span(ztcl_result(h, null)));
    try std.testing.expectEqual(@as(c_int, 1), evalText(h, "exec true"));
}

test "capi: ztcl_allow gives the files of the host with no root" {
    if (comptime @import("builtin").os.tag == .windows) return error.SkipZigTest;
    const h = ztcl_new().?;
    defer ztcl_delete(h);
    const names = "file,env";
    try std.testing.expectEqual(@as(c_int, 0), ztcl_allow(h, names.ptr, names.len));
    try std.testing.expectEqual(@as(c_int, 0), evalText(h, "list [file isdirectory /] [string index [pwd] 0] [expr {[array size ::env] > 0}]"));
    try std.testing.expectEqualStrings("1 / 1", std.mem.span(ztcl_result(h, null)));
}

test "capi: the compute limit stops a loop" {
    const h = ztcl_new().?;
    defer ztcl_delete(h);
    ztcl_set_compute_limit(h, 10_000);
    try std.testing.expectEqual(@as(c_int, 1), evalText(h, "while 1 {}"));
}

fn echoCmd(_: ?*anyopaque, h: *Handle, argc: usize, argv: [*]const [*:0]const u8, lens: [*]const usize) callconv(.c) c_int {
    if (argc < 2) {
        ztcl_set_result(h, "no word", 7);
        return 1;
    }
    ztcl_set_result(h, argv[1], lens[1]);
    return 0;
}

test "capi: the exports of cApi give the codes of the model" {
    const h = ztcl_new().?;
    defer ztcl_delete(h);
    try std.testing.expectEqual(@as(c_int, 0), ztcl_set_var(h, "a(k)", 4, "v1", 2));
    try std.testing.expectEqual(@as(c_int, 0), ztcl_get_var(h, "a(k)", 4));
    var n: usize = 9;
    try std.testing.expectEqualStrings("v1", std.mem.span(ztcl_result(h, &n)));
    try std.testing.expectEqual(@as(usize, 2), n);
    try std.testing.expectEqual(@as(c_int, 1), ztcl_get_var(h, "nosuch", 6));
    try std.testing.expectEqual(@as(c_int, 1), ztcl_set_var(h, "a", 1, "x", 1));
    try std.testing.expectEqual(@as(c_int, 2), ztcl_register(h, "f", 1, null, null));
    try std.testing.expectEqual(@as(c_int, 0), ztcl_register(h, "::echo", 6, echoCmd, null));
    try std.testing.expectEqual(@as(c_int, 0), evalText(h, "echo hello"));
    try std.testing.expectEqualStrings("hello", std.mem.span(ztcl_result(h, null)));
    try std.testing.expectEqual(@as(c_int, 1), evalText(h, "echo"));
    try std.testing.expectEqualStrings("no word", std.mem.span(ztcl_result(h, null)));
    try std.testing.expect(std.mem.indexOf(u8, std.mem.span(ztcl_error_info(h, &n)), "no word") != null);
    try std.testing.expectEqualStrings(ztcl.version, std.mem.span(ztcl_version()));
}

fn dropCmd(ctx: ?*anyopaque, h: *Handle, _: usize, _: [*]const [*:0]const u8, _: [*]const usize) callconv(.c) c_int {
    const n: *usize = @ptrCast(@alignCast(ctx.?));
    n.* += 1;
    _ = evalText(h, "rename drop {}");
    ztcl_set_result(h, "gone", 4);
    return 0;
}

test "capi: a host command can delete itself, and runs in the end of the interp (ztcl#2583)" {
    var n: usize = 0;
    {
        const h = ztcl_new().?;
        defer ztcl_delete(h);
        try std.testing.expectEqual(@as(c_int, 0), ztcl_register(h, "drop", 4, dropCmd, &n));
        try std.testing.expectEqual(@as(c_int, 0), evalText(h, "drop"));
        try std.testing.expectEqualStrings("gone", std.mem.span(ztcl_result(h, null)));
        try std.testing.expectEqual(@as(usize, 1), n);
        if (comptime !ztcl.interp.chan_supported) return;
        // The end of the interp runs `finalize`, which calls the command.
        try h.it.allow(@backingInt(ztcl.interp.Capability.channels));
        try std.testing.expectEqual(@as(c_int, 0), ztcl_register(h, "drop", 4, dropCmd, &n));
        try std.testing.expectEqual(@as(c_int, 0), evalText(h, "proc H {cmd args} {if {$cmd eq {finalize}} drop; return {initialize finalize watch read}}; chan create read H"));
        try std.testing.expectEqual(@as(usize, 1), n);
    }
    try std.testing.expectEqual(@as(usize, 2), n);
}

test "capi: dump gives one line for each export" {
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try dump(&out.writer);
    const text = out.written();
    try std.testing.expect(std.mem.indexOf(u8, text, "capi\tztcl_eval\tint ztcl_eval(ztcl *, const char *, size_t)\tcapi.core.eval") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "ztcl *ztcl_new(void)") != null);
    try std.testing.expectEqual(model.fns.len, std.mem.count(u8, text, "\ncapi\t"));
}

test "capi: a failed allocation of the environment frees the copy (ztcl#2597)" {
    const Copy = struct {
        fn run(a: std.mem.Allocator, from: EnvBlock) !void {
            const env = try copyEnvOf(a, from);
            defer freeEnv(a, env);
            try std.testing.expectEqual(@as(usize, 3), env.len);
            try std.testing.expectEqualStrings("HOME=/a folder", env[0]);
            try std.testing.expectEqualStrings("EMPTY=", env[1]);
            try std.testing.expectEqualStrings("LONG=" ++ long, env[2]);
        }
        const long = &@as([640:0]u8, @splat('x'));
    };
    // The check needs the same count of allocations in each run, so the
    // environment is a fixed one: the one of the process can change.
    const words = [_][:0]const u8{ "HOME=/a folder", "EMPTY=", "LONG=" ++ Copy.long };
    if (on_windows) {
        const block = comptime b: {
            @setEvalBranchQuota(20_000);
            break :b std.unicode.utf8ToUtf16LeStringLiteral(words[0] ++ "\x00" ++ words[1] ++ "\x00" ++ words[2] ++ "\x00");
        };
        try std.testing.checkAllAllocationFailures(std.testing.allocator, Copy.run, .{EnvBlock{ .ptr = block }});
    } else {
        var block = [_:null]?[*:0]u8{ @constCast(words[0].ptr), @constCast(words[1].ptr), @constCast(words[2].ptr) };
        try std.testing.checkAllAllocationFailures(std.testing.allocator, Copy.run, .{@as(EnvBlock, &block)});
    }
}
