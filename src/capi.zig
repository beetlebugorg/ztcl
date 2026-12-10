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
};

/// The callback of `ztcl_register`: the words of one call of the
/// command, each with a zero byte after it. It gives 0, or 1 for an
/// error, with the text of `ztcl_set_result`.
pub const CommandFn = *const fn (ctx: ?*anyopaque, h: *Handle, argc: usize, argv: [*]const [*:0]const u8, lens: [*]const usize) callconv(.c) c_int;

/// The data of a command of `ztcl_register`, freed with the command.
const HostCmd = struct { h: *Handle, f: CommandFn, ctx: ?*anyopaque };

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

/// Makes an interpreter that follows Tcl 9.1, with no capability, no
/// compute limit, and a memory limit of 2 GiB. Gives null when the
/// memory is full.
export fn ztcl_new() ?*Handle {
    const h = gpa.create(Handle) catch return null;
    h.* = .{ .it = undefined };
    h.it.init(gpa) catch {
        gpa.destroy(h);
        return null;
    };
    h.it.output = .{ .ctx = h, .write = write, .err = writeErr, .err_ctx = h };
    h.it.mem_limit = 2 << 30;
    return h;
}

export fn ztcl_delete(h: *Handle) void {
    h.result.deinit(gpa);
    h.info.deinit(gpa);
    h.it.deinit();
    freeEnv(h.env);
    gpa.destroy(h);
}

/// Sets the function that gets the output of `puts`. With no function,
/// the output is lost.
export fn ztcl_set_output(h: *Handle, f: ?OutputFn, ctx: ?*anyopaque) void {
    h.out_fn = f;
    h.out_ctx = ctx;
}

/// Sets the function that gets the output of `puts stderr`. With no
/// function, that output goes to the function of `ztcl_set_output`.
export fn ztcl_set_error_output(h: *Handle, f: ?OutputFn, ctx: ?*anyopaque) void {
    h.err_fn = f;
    h.err_ctx = ctx;
}

/// Sets the Tcl release of the commands: "8.6", "9.0", or "9.1". Gives 0, 1 for
/// other text, or 2 when the memory is full. Call it before the first
/// script.
export fn ztcl_set_tcl_version(h: *Handle, ptr: [*]const u8, len: usize) c_int {
    const v = ztcl.interp.TclVersion.parse(ptr[0..len]) orelse return 1;
    h.it.setTclVersion(v) catch return 2;
    return 0;
}

export fn ztcl_set_compute_limit(h: *Handle, units: u64) void {
    h.it.compute_limit = units;
}

export fn ztcl_compute_left(h: *Handle) u64 {
    return h.it.compute_limit;
}

export fn ztcl_set_mem_limit(h: *Handle, bytes: usize) void {
    h.it.mem_limit = bytes;
}

/// Turns on the file commands and the file channels in the folder
/// `dir`, which becomes the root folder: no path of a script reaches
/// outside it. Gives 0, 1 when the folder cannot be opened or the build
/// has no file layer, or 2 when the memory is full.
export fn ztcl_set_root(h: *Handle, dir: [*]const u8, len: usize) c_int {
    ztcl.fsroot.setRoot(&h.it, dir[0..len]) catch |e| return if (e == error.OutOfMemory) 2 else 1;
    const bits = @backingInt(ztcl.interp.Capability.file) | @backingInt(ztcl.interp.Capability.channels);
    h.it.allow(bits) catch return 2;
    return 0;
}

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

/// Turns on the capabilities of a list of names with commas, such as
/// `event,package`, as `--allow` of the `ztcl` program does. `clock` and
/// `event` get the clock of the host, in UTC: the handle has no zone
/// data. Gives 0, 1 for an unknown name, or 2 when the memory is full.
/// A copy of the environment of the process, as the `ztcl` program gives
/// it to `exec` and to the array `env`.
fn copyEnv() ![][:0]u8 {
    if (@import("builtin").os.tag == .windows) {
        var map = std.process.Environ.Map.init(gpa);
        defer map.deinit();
        try map.putWindowsBlock(.{ .ptr = std.os.windows.peb().ProcessParameters.Environment });
        const out = try gpa.alloc([:0]u8, map.count());
        var done: usize = 0;
        errdefer freeEnv(out[0..done]);
        var e = map.iterator();
        while (e.next()) |kv| : (done += 1) out[done] = try std.fmt.allocPrintSentinel(gpa, "{s}={s}", .{ kv.key_ptr.*, kv.value_ptr.* }, 0);
        return out;
    }
    var n: usize = 0;
    while (std.c.environ[n] != null) n += 1;
    const out = try gpa.alloc([:0]u8, n);
    var done: usize = 0;
    errdefer freeEnv(out[0..done]);
    while (done < n) : (done += 1) out[done] = try gpa.dupeSentinel(u8, std.mem.span(std.c.environ[done].?), 0);
    return out;
}

fn freeEnv(env: [][:0]u8) void {
    for (env) |e| gpa.free(e);
    if (env.len != 0) gpa.free(env);
}

export fn ztcl_allow(h: *Handle, ptr: [*]const u8, len: usize) c_int {
    const bits = ztcl.interp.Capability.parse(ptr[0..len]) orelse return 1;
    const timed = @backingInt(ztcl.interp.Capability.clock) | @backingInt(ztcl.interp.Capability.event);
    const env_bits = @backingInt(ztcl.interp.Capability.exec) | @backingInt(ztcl.interp.Capability.env);
    if (bits & env_bits != 0 and h.env.len == 0) {
        h.env = copyEnv() catch return 2;
        h.it.host_env = h.env;
    }
    if (bits & timed != 0) {
        if (h.it.clock_host == null) h.it.clock_host = .{ .now = realNow };
        if (h.it.event_host == null) h.it.event_host = .{ .now = awakeNow, .sleep = sleepMicros };
    }
    h.it.allow(bits) catch return 2;
    if (bits & @backingInt(ztcl.interp.Capability.channels) != 0 and h.it.chans.table.get("stdin") == null) {
        ztcl.chan.useStdio(&h.it) catch return 2;
    }
    // The files of the host, as the `ztcl` program gives them with no
    // --root. A root of ztcl_set_root stays.
    const fs_bits = @backingInt(ztcl.interp.Capability.file) | @backingInt(ztcl.interp.Capability.channels);
    if (bits & fs_bits != 0 and h.it.fs.path.len == 0 and !h.it.fs.host and h.it.fs.ro.len == 0) {
        ztcl.fsroot.setHost(&h.it) catch |e| return if (e == error.OutOfMemory) 2 else 1;
    }
    return 0;
}

/// Runs a script. Gives 0, or 1 with the error message in the result.
export fn ztcl_eval(h: *Handle, ptr: [*]const u8, len: usize) c_int {
    if (h.it.eval(ptr[0..len])) |v| {
        setResult(h, h.it.str(v) catch "out of memory");
        return 0;
    } else |e| {
        setResult(h, if (e == error.TclError) h.it.str(h.it.result) catch "out of memory" else @errorName(e));
        return 1;
    }
}

/// The result of the last `ztcl_eval`, with a zero byte after it. It
/// stays valid until the next call with the handle. `len` gets the
/// length when it is not null.
export fn ztcl_result(h: *Handle, len: ?*usize) [*:0]const u8 {
    if (h.result.items.len == 0) {
        if (len) |l| l.* = 0;
        return "";
    }
    if (len) |l| l.* = h.result.items.len - 1;
    return @ptrCast(h.result.items.ptr);
}

/// The value of `errorInfo`, the trace of the last error, with a zero
/// byte after it. It stays valid until the next call of this function.
export fn ztcl_error_info(h: *Handle, len: ?*usize) [*:0]const u8 {
    const v = h.it.getVarQuiet("::errorInfo") catch null;
    const text = if (v) |x| h.it.str(x) catch "" else "";
    h.info.clearRetainingCapacity();
    h.info.ensureTotalCapacity(gpa, text.len + 1) catch {
        if (len) |l| l.* = 0;
        return "";
    };
    h.info.appendSliceAssumeCapacity(text);
    h.info.appendAssumeCapacity(0);
    if (len) |l| l.* = text.len;
    return @ptrCast(h.info.items.ptr);
}

/// Sets a variable. Gives 0, 1 with the error message in the result, or
/// 2 when the memory is full.
export fn ztcl_set_var(h: *Handle, name: [*]const u8, name_len: usize, value: [*]const u8, value_len: usize) c_int {
    const v = h.it.alloc().dupe(u8, value[0..value_len]) catch return 2;
    h.it.setVar(name[0..name_len], .{ .str = v }) catch |e| {
        if (e == error.OutOfMemory) return 2;
        setResult(h, if (e == error.TclError) h.it.str(h.it.result) catch "out of memory" else @errorName(e));
        return 1;
    };
    setResult(h, value[0..value_len]);
    return 0;
}

/// Reads a variable. Gives 0 with its value in the result, or 1 with the
/// error message in the result.
export fn ztcl_get_var(h: *Handle, name: [*]const u8, name_len: usize) c_int {
    if (h.it.getVar(name[0..name_len])) |v| {
        setResult(h, h.it.str(v) catch "out of memory");
        return 0;
    } else |e| {
        setResult(h, if (e == error.TclError) h.it.str(h.it.result) catch "out of memory" else @errorName(e));
        return 1;
    }
}

/// Makes a command that calls `f`. Gives 0, or 2 when the memory is full.
export fn ztcl_register(h: *Handle, name: [*]const u8, name_len: usize, f: ?CommandFn, ctx: ?*anyopaque) c_int {
    const hc = gpa.create(HostCmd) catch return 2;
    hc.* = .{ .h = h, .f = f orelse {
        gpa.destroy(hc);
        return 2;
    }, .ctx = ctx };
    const a = h.it.alloc();
    const full = std.mem.trimStart(u8, name[0..name_len], ":");
    const owned = a.dupe(u8, full) catch {
        gpa.destroy(hc);
        return 2;
    };
    const c = a.create(ztcl.interp.Command) catch {
        gpa.destroy(hc);
        return 2;
    };
    c.* = .{ .name = owned, .impl = .{ .native = hostCall }, .ctx = hc, .on_delete = hostGone };
    if (h.it.commands.fetchRemove(owned)) |old| if (old.value.on_delete) |od| od(&h.it, old.value);
    h.it.commands.put(a, owned, c) catch {
        gpa.destroy(hc);
        return 2;
    };
    h.it.epoch += 1;
    return 0;
}

fn hostGone(_: *ztcl.Interp, c: *ztcl.interp.Command) void {
    const hc: *HostCmd = @ptrCast(@alignCast(c.ctx.?));
    gpa.destroy(hc);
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
    hc.h.result.clearRetainingCapacity();
    const rc = hc.f(hc.ctx, hc.h, argv.len, ptrs.ptr, lens.ptr);
    const text = if (hc.h.result.items.len == 0) "" else hc.h.result.items[0 .. hc.h.result.items.len - 1];
    const owned = try a.dupe(u8, text);
    if (rc != 0) return it.fail("{s}", .{owned});
    return .{ .str = owned };
}

/// Sets the result of a command of `ztcl_register`, in its callback.
export fn ztcl_set_result(h: *Handle, text: [*]const u8, text_len: usize) void {
    setResult(h, text[0..text_len]);
}

/// 1 when the build has the JIT, else 0. An iOS build gives 0.
export fn ztcl_has_jit() c_int {
    return @intFromBool(ztcl.has_jit);
}

/// The version of ztcl, as text with a zero byte after it.
export fn ztcl_version() [*:0]const u8 {
    return version_z;
}

const version_z: [:0]const u8 = (ztcl.version ++ "\x00")[0..ztcl.version.len :0];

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
        "clock seconds",     "open /etc/hosts", "file exists /", "socket localhost 80",
        "exec true",         "set ::env(HOME)", "after 1",       "vwait x",
        "package require x", "interp create",   "load x",
    }) |s| {
        try std.testing.expectEqual(@as(c_int, 1), evalText(h, s));
    }
}

test "capi: the root folder keeps the files of a script in it" {
    if (comptime !ztcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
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

/// The model of this API (`src/api/ztcl.zig`), from which bindgen writes
/// `include/ztcl.h` and the bindings. Each function of the model is an
/// export here with the C types of the model, or the build fails.
const model = ztcl.api;

comptime {
    for (model.fns) |f| checkExport(f);
}

fn checkExport(comptime f: model.Fn) void {
    const name = model.name ++ "_" ++ f.name;
    const info = @typeInfo(@TypeOf(@field(@This(), name))).@"fn";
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
    if (info.param_types.len != want.len) @compileError(name ++ ": the export and the model have another count of parameters");
    for (info.param_types, want) |p, t| if (p.? != t) @compileError(name ++ ": a parameter of the export is not " ++ @typeName(t));
    if (info.return_type.? != ret) @compileError(name ++ ": the result of the export is not " ++ @typeName(ret));
}
