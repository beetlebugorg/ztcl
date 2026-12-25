//! The slots of an application that links libztcl in place of libtcl8.6:
//! `Tcl_CreateInterp`, `Tcl_DeleteInterp`, `Tcl_Exit`, the exit handlers,
//! and the startup script. `Tcl_MainEx`, `Tcl_PkgInitStubsCheck`, and
//! `Tcl_GetMemoryInfo` are in `tcl.h`, with `Tcl_Main`, and not in the stubs table, so
//! `src/libztcl.zig` exports them from `extra`.
//!
//! An interp of `Tcl_CreateInterp` is a ztcl interp on the C heap with
//! the capabilities of tclsh in host mode: files, channels on the
//! standard streams, `exec` with the environment of the process,
//! sockets with the policy `any`, the clock, and the event loop. The
//! `Tcl_Interp` pointer is its shadow (`cext.shadowOf`), so the slots
//! of the other groups reach it by its handle, as for a package.
//!
//! `Tcl_MainEx` follows the manual page of Tcl_Main: the first word of
//! `argv` that does not start with `-` is the script, `argv0`, `argv`,
//! `argc`, and `tcl_interactive` are set, the init function of the
//! application runs, and then the script runs or the commands of the
//! standard input run one complete command at a time.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const cext = @import("cext.zig");
const abi = @import("abi.zig");
const obj = @import("obj.zig");
const interp_mod = @import("../interp/interp.zig");
const value = @import("../value.zig");
const Interp = interp_mod.Interp;
const Shadow = cext.Shadow;
const mem = @import("mem.zig");
const Value = value.Value;
const Error = interp_mod.Error;
const Cmd = interp_mod.Cmd;

const gpa = cext.gpa;

/// The capabilities of an interp of `Tcl_CreateInterp`.
const caps = "package,interp,clock,channels,file,event,socket,exec,thread,random,env,sqlite,cext";

/// The interps of `Tcl_CreateInterp` that are not deleted.
var live: std.ArrayList(*Interp) = .empty;
var live_lock: std.atomic.Mutex = .unlocked;

fn grab() void {
    while (!live_lock.tryLock()) {}
}

fn io() std.Io {
    return std.Io.Threaded.global_single_threaded.io();
}

fn hostNow(_: ?*anyopaque) i64 {
    return @intCast(@divFloor(std.Io.Clock.real.now(io()).toNanoseconds(), 1000));
}

fn hostTicks(_: ?*anyopaque) i64 {
    return @intCast(@divFloor(std.Io.Clock.awake.now(io()).toNanoseconds(), 1000));
}

fn hostSleep(_: ?*anyopaque, micros: i64) void {
    std.Io.sleep(io(), .fromNanoseconds(micros * 1000), .awake) catch {};
}

fn hostZone(_: ?*anyopaque, name: []const u8, a: std.mem.Allocator) ?[]const u8 {
    if (builtin.os.tag == .windows) return @import("../winzone.zig").zone(io(), a, name);
    const path = std.fmt.allocPrint(a, "/usr/share/zoneinfo/{s}", .{name}) catch return null;
    // A name that the system lacks comes from the IANA data of the build
    // (ztcl#1177).
    return std.Io.Dir.cwd().readFileAlloc(io(), path, a, .limited(1 << 20)) catch @import("../winzone.zig").builtinZone(a, name);
}

/// The TZif file of the zone of the system, for the local time of
/// `clock`. On Windows, the zone of TZ or of the zone setting of Windows
/// (`winzone.zig`).
fn hostLocal(_: ?*anyopaque, a: std.mem.Allocator) ?[]const u8 {
    if (builtin.os.tag == .windows) return @import("../winzone.zig").local(io(), a);
    return std.Io.Dir.cwd().readFileAlloc(io(), "/etc/localtime", a, .limited(1 << 20)) catch null;
}

fn writeOut(_: ?*anyopaque, bytes: []const u8) void {
    _ = @import("../sys.zig").write(1, bytes);
}

extern "c" fn _isatty(fd: c_int) c_int;

/// True when the descriptor `fd` of the C library is a terminal. The C
/// library of Windows names the call `_isatty`.
fn isTty(fd: c_int) bool {
    if (comptime builtin.os.tag == .windows) return _isatty(fd) != 0;
    return std.c.isatty(fd) != 0;
}

/// The environment of the process as `NAME=value` strings, for the
/// array `env` and `exec`.
fn processEnv() []const [:0]const u8 {
    if (comptime builtin.os.tag == .windows) return windowsEnv();
    var list: std.ArrayList([:0]const u8) = .empty;
    var p: [*:null]const ?[*:0]const u8 = @ptrCast(std.c.environ);
    var i: usize = 0;
    while (p[i]) |e| : (i += 1) list.append(gpa, std.mem.span(e)) catch break;
    _ = &p;
    return list.items;
}

/// The environment of the process on Windows: the block of
/// GetEnvironmentStringsW, one UTF-16 `NAME=VALUE` after the other, in
/// UTF-8. A name such as `=C:` starts with `=`.
fn windowsEnv() []const [:0]const u8 {
    var list: std.ArrayList([:0]const u8) = .empty;
    const block = GetEnvironmentStringsW() orelse return &.{};
    defer _ = FreeEnvironmentStringsW(block);
    var p = block;
    while (p[0] != 0) {
        const e = std.mem.span(p);
        p += e.len + 1;
        const u = std.unicode.utf16LeToUtf8AllocZ(gpa, e) catch continue;
        list.append(gpa, u) catch break;
    }
    return list.items;
}

extern "kernel32" fn GetEnvironmentStringsW() callconv(.winapi) ?[*:0]u16;
extern "kernel32" fn FreeEnvironmentStringsW(block: [*:0]u16) callconv(.winapi) i32;

/// The user of `tcl_platform`: USER, else USERNAME (Windows), as in the
/// runner.
fn userOf(env: []const [:0]const u8) []const u8 {
    var user: []const u8 = "";
    for (env) |pair| {
        if (std.mem.startsWith(u8, pair, "USER=")) return pair["USER=".len..];
        if (std.mem.startsWith(u8, pair, "USERNAME=")) user = pair["USERNAME=".len..];
    }
    return user;
}

/// A ztcl interp with the capabilities of tclsh in host mode.
fn newInterp() !*Interp {
    const it = try gpa.create(Interp);
    errdefer gpa.destroy(it);
    try it.init(gpa);
    errdefer it.deinit();
    it.mem_limit = std.math.maxInt(@TypeOf(it.mem_limit));
    it.output = .{ .ctx = null, .write = writeOut };
    // The form of the zone names of tclsh on each platform, as the `ztcl` program.
    it.hosts.clock = .{ .now = hostNow, .zone = hostZone, .local = hostLocal, .names = if (builtin.os.tag == .windows) .tcl else .data };
    it.hosts.event = .{ .now = hostTicks, .sleep = hostSleep };
    it.hosts.net = .any;
    // The array `env` and the programs of `exec` get the environment of
    // the process, as in tclsh.
    it.hosts.env = processEnv();
    @import("../sys.zig").ignorePipeSignal();
    try it.allow(interp_mod.Capability.parse(caps).?);
    if (it.chans.table.get("stdin") == null) try @import("../chan.zig").useStdio(it);
    @import("../fsroot.zig").setHost(it) catch {};
    // One current folder for the process and each interp, as in Tcl.
    it.fs.process = true;
    try it.register("exit", cmdExit);
    try @import("../hostplatform.zig").set(it, userOf(it.hosts.env));
    if (exe_name.*) |e| it.exe_name = std.mem.span(e);
    // The release of the C API level of the library (`-Dtcl-api`).
    if (@import("api.zig").release != .v8_6) try it.setTclVersion(@import("api.zig").release);
    // A Tcl 8.6 with threads, as `tcl86t` and the libtcl8.6 of the
    // systems, has `tcl_platform(threaded)`, and `_tkinter` sends the
    // calls of other threads to the thread of the interp only then. A
    // call from another thread then runs on the thread of the interp
    // (ztk#1699). Tcl 9 always has threads and has no such element.
    if (@import("api.zig").release == .v8_6) try it.setVar("::tcl_platform(threaded)", .{ .str = "1" });
    // A program of libztcl can have many interps, such as one for each
    // thread of a server, and an interp of Tcl frees its garbage at
    // once. So the first collection starts at a small heap, and the free
    // lists keep few bytes. The thresholds after it are the work of the
    // collector (issue #526).
    it.heap.threshold = embed_floor;
    it.counter.rearm(embed_floor);
    it.counter.spare.max = embed_spare;
    return it;
}

/// The heap size of the first collection in an interp of
/// `Tcl_CreateInterp`, and the most bytes of its free lists.
const embed_floor: usize = 1 << 20;
const embed_spare: usize = 128 << 10;

fn cmdExit(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len > 2) return it.wrongArgs("exit ?returnCode?");
    var code: i64 = 0;
    if (argv.len == 2) code = argv[1].asInt() orelse return it.fail("expected integer but got \"{s}\"", .{try it.str(argv[1])});
    slots.Tcl_Exit(@truncate(code));
}

/// The value of `Tcl_FindExecutable`, from `pkgs.zig`.
const exe_name = &@import("pkgs.zig").exe_name;

const ExitHandler = struct { proc: *const fn (?*anyopaque) callconv(.c) void, data: ?*anyopaque };
var exit_handlers: std.ArrayList(ExitHandler) = .empty;
var startup_script: ?*obj.Obj = null;
var startup_encoding: ?[*:0]const u8 = null;
var exiting = false;

/// Runs the exit handlers, last in first, and deletes each interp, so
/// the channels flush.
fn finalize() void {
    if (exiting) return;
    exiting = true;
    while (exit_handlers.pop()) |h| h.proc(h.data);
    grab();
    const all = live.toOwnedSlice(gpa) catch &.{};
    live_lock.unlock();
    for (all) |it| {
        // An interp that the program deleted, and that a script kept until
        // now, still gets its delete procs.
        cext.atProcessEnd(!it.doomed);
        free(it);
    }
    // A program that goes on after `Tcl_Finalize` keeps its delete procs.
    cext.atProcessEnd(false);
}

/// Flushes and drops the channels of the standard streams, so the
/// descriptors 0, 1, and 2 stay open for the program, as in Tcl. Then
/// frees the interp.
fn freeLater(cd: ?*anyopaque) callconv(.c) void {
    const sh: *Shadow = @ptrCast(@alignCast(cd.?));
    // A release in a script of the interp cannot free it, so the interp
    // stays until the process ends, and its channels flush then.
    if (sh.it.nest != 0) {
        grab();
        defer live_lock.unlock();
        live.append(gpa, sh.it) catch {};
        return;
    }
    free(sh.it);
}

fn free(it: *Interp) void {
    @import("notify.zig").removeInterp(it);
    _ = it.eval("foreach c {stdout stderr} {catch {flush $c}}") catch {};
    @import("../chan.zig").dropStdio(it);
    it.deinit();
    gpa.destroy(it);
}

/// The interp of the channel slots in a thread with no interp, such as a
/// server that reads its config file with Tcl_OpenFileChannel before it
/// makes an interp. A channel of Tcl is not part of an interp, and a
/// channel of ztcl is, so this hidden interp has those channels.
threadlocal var spare_interp: ?*obj.Interp = null;

pub fn spare() ?*obj.Interp {
    if (spare_interp) |ip| return ip;
    const it = newInterp() catch return null;
    const sh = cext.shadowOf(it) catch return null;
    spare_interp = &sh.core;
    return spare_interp;
}

pub const slots = struct {
    pub fn Tcl_CreateInterp() callconv(.c) ?*Shadow {
        const it = newInterp() catch return null;
        const sh = cext.shadowOf(it) catch {
            it.deinit();
            gpa.destroy(it);
            return null;
        };
        grab();
        defer live_lock.unlock();
        live.append(gpa, it) catch {};
        @import("notify.zig").addInterp(it);
        return sh;
    }

    /// Deletes the interp at once. Tcl waits for each `Tcl_Release` of
    /// the interp first.
    pub fn Tcl_DeleteInterp(sh: *Shadow) callconv(.c) void {
        const it = sh.it;
        if (it.doomed) return;
        // An interp that runs a script, or the interp of `Tcl_MainEx`,
        // stays: each later script in it fails, as in Tcl. The last
        // Tcl_Release frees it. An interp that nothing holds stays until
        // the process ends, where Tcl ends the process with a panic.
        if (it == main_interp or (it.nest != 0 and !mem.preserved(sh))) {
            it.doomed = true;
            it.cancelEval(true, Interp.deleted_text) catch {};
            return;
        }
        grab();
        for (live.items, 0..) |x, i| {
            if (x == it) {
                _ = live.swapRemove(i);
                break;
            }
        }
        live_lock.unlock();
        // Within Tcl_Preserve, the interp is doomed and stays until the
        // last Tcl_Release, as in Tcl.
        if (mem.preserved(sh)) {
            it.doomed = true;
            it.cancelEval(true, Interp.deleted_text) catch {};
            mem.slots.Tcl_EventuallyFree(sh, @intFromPtr(&freeLater));
            return;
        }
        free(it);
    }

    /// An interp is deleted at once, so a pointer that C code still has
    /// is never in the middle of a delete, unless the interp runs a
    /// script, is the interp of `Tcl_MainEx`, or is held by
    /// `Tcl_Preserve`.
    pub fn Tcl_InterpDeleted(sh: *Shadow) callconv(.c) c_int {
        return @intFromBool(sh.it.doomed);
    }

    /// The main loop that `Tcl_MainEx` runs after the startup script, or
    /// in place of reading the standard input, as Tk does.
    pub fn Tcl_SetMainLoop(proc: ?MainLoopProc) callconv(.c) void {
        main_loop = proc;
    }

    pub fn Tcl_Exit(status: c_int) callconv(.c) noreturn {
        finalize();
        std.c.exit(status);
    }

    pub fn Tcl_Finalize() callconv(.c) void {
        finalize();
    }

    pub fn Tcl_CreateExitHandler(proc: *const fn (?*anyopaque) callconv(.c) void, data: ?*anyopaque) callconv(.c) void {
        exit_handlers.append(gpa, .{ .proc = proc, .data = data }) catch {};
    }

    pub fn Tcl_DeleteExitHandler(proc: *const fn (?*anyopaque) callconv(.c) void, data: ?*anyopaque) callconv(.c) void {
        for (exit_handlers.items, 0..) |h, i| {
            if (h.proc == proc and h.data == data) {
                _ = exit_handlers.orderedRemove(i);
                return;
            }
        }
    }

    pub fn Tcl_SetStartupScript(path: ?*obj.Obj, encoding: ?[*:0]const u8) callconv(.c) void {
        if (path) |p| obj.incr(p);
        if (startup_script) |p| obj.decr(p);
        startup_script = path;
        startup_encoding = encoding;
    }

    pub fn Tcl_GetStartupScript(encoding: ?*?[*:0]const u8) callconv(.c) ?*obj.Obj {
        if (encoding) |e| e.* = startup_encoding;
        return startup_script;
    }
};

pub const AppInitFn = *const fn (*Shadow) callconv(.c) c_int;

/// The patch level of the C API level, as the 9 forms of `extra9` give it.
const patch_level: [*:0]const u8 = @import("api.zig").patch_level;

/// The functions that `tcl.h` of Tcl 9 declares outside the stubs table
/// (ztcl#1361). At 8.6 the first three are slots with no result, and
/// `Tcl_StaticPackage` is the slot of `Tcl_StaticLibrary`. At 9
/// `Tcl_InitSubsystems`, `Tcl_FindExecutable`, and `Tcl_SetPanicProc`
/// give the patch level, as Tcl gives its version text.
pub const extra9 = struct {
    pub fn Tcl_InitSubsystems() callconv(.c) [*:0]const u8 {
        return patch_level;
    }

    pub fn Tcl_FindExecutable(argv0: ?[*:0]const u8) callconv(.c) [*:0]const u8 {
        @import("pkgs.zig").slots.Tcl_FindExecutable(argv0);
        return patch_level;
    }

    pub fn Tcl_SetPanicProc(p: ?@import("mem.zig").PanicProc) callconv(.c) [*:0]const u8 {
        @import("mem.zig").slots.Tcl_SetPanicProc(p);
        return patch_level;
    }

    pub fn Tcl_StaticLibrary(sh: ?*Shadow, prefix: [*:0]const u8, init: ?cext.InitFn, safe_init: ?cext.InitFn) callconv(.c) void {
        @import("pkgs.zig").slots.Tcl_StaticPackage(sh, prefix, init, safe_init);
    }
};

/// The functions of `tcl.h` outside the stubs table.
pub const extra = struct {
    /// `argc` is a `Tcl_Size`: `int` at 8.6 and `ptrdiff_t` at 9.
    pub fn Tcl_MainEx(argc: abi.Size, argv: [*]const [*:0]const u8, app_init: ?AppInitFn, sh_in: ?*Shadow) callconv(.c) noreturn {
        const sh = sh_in orelse {
            _ = @import("../sys.zig").write(2, "libztcl: Tcl_CreateInterp failed\n");
            std.c.exit(1);
        };
        main(sh, argv[0..@intCast(argc)], app_init) catch {};
        slots.Tcl_Exit(0);
    }

    /// `Tcl_MainEx` of a program with the arguments in UTF-16 on Windows
    /// (`wmain`): with UNICODE, tclDecls.h names `Tcl_MainEx` so there.
    pub fn Tcl_MainExW(argc: abi.Size, argv: [*]const [*:0]const u16, app_init: ?AppInitFn, sh_in: ?*Shadow) callconv(.c) noreturn {
        const n: usize = @intCast(argc);
        const list = gpa.alloc([*:0]const u8, n) catch std.c.exit(1);
        for (list, argv[0..n]) |*d, w| {
            d.* = (std.unicode.utf16LeToUtf8AllocZ(gpa, std.mem.span(w)) catch std.c.exit(1)).ptr;
        }
        Tcl_MainEx(argc, list.ptr, app_init, sh_in);
    }

    /// The function form of the macro `Tcl_Main` of `tcl.h`, for a
    /// program built against older headers. libtcl8.6 exports it too.
    pub fn Tcl_Main(argc: c_int, argv: [*]const [*:0]const u8, app_init: ?AppInitFn) callconv(.c) noreturn {
        Tcl_MainEx(argc, argv, app_init, slots.Tcl_CreateInterp());
    }

    pub fn Tcl_PkgInitStubsCheck(sh: *Shadow, version: [*:0]const u8, exact: c_int) callconv(.c) ?[*:0]const u8 {
        // The macro Tcl_InitStubs of Tcl 9 puts the version of its
        // headers above the low byte of `exact`.
        return @import("host.zig").slots.Tcl_PkgRequireEx(&sh.core, "Tcl", version, exact & 0xff, null);
    }

    /// The text of the memory use of `Tcl_GetMemoryInfo`, which needs a
    /// build of Tcl with its own allocator. libztcl adds no text.
    pub fn Tcl_GetMemoryInfo(_: *anyopaque) callconv(.c) void {}
};

fn writeErr(text: []const u8) void {
    _ = @import("../sys.zig").write(2, text);
}

fn main(sh: *Shadow, args: []const [*:0]const u8, app_init: ?AppInitFn) !void {
    const it = sh.it;
    const a = it.alloc();
    main_interp = it;
    repl = .{ .sh = sh };
    // The slots of the standard channels use this interp.
    chan.last = &sh.core;
    var rest: []const [*:0]const u8 = if (args.len > 0) args[1..] else args;
    var argv0: []const u8 = if (args.len > 0) std.mem.span(args[0]) else "tclsh";
    // `-encoding name fileName` or `fileName` gives the startup script.
    if (startup_script == null and rest.len > 0) {
        const w = std.mem.span(rest[0]);
        if (std.mem.eql(u8, w, "-encoding") and rest.len > 2 and rest[2][0] != '-') {
            slots.Tcl_SetStartupScript(obj.Tcl_NewStringObj(rest[2], -1), rest[1]);
            rest = rest[3..];
        } else if (w.len > 0 and w[0] != '-') {
            slots.Tcl_SetStartupScript(obj.Tcl_NewStringObj(rest[0], -1), null);
            rest = rest[1..];
        }
    }
    const script: ?[]const u8 = if (startup_script) |p| obj.text(p) else null;
    if (script) |s| argv0 = s;
    var list: std.ArrayList(Value) = .empty;
    for (rest) |w| try list.append(a, .{ .str = std.mem.span(w) });
    try it.setVar("::argv", try value.wrapList(a, list.items));
    try it.setVar("::argc", .{ .int = @intCast(list.items.len) });
    try it.setVar("::argv0", .{ .str = argv0 });
    // `tcl_interactive` is a link to a boolean, so a script that sets it
    // turns the prompts on or off.
    interactive = @intFromBool(script == null and isTty(0));
    // With a startup script, `tcl_interactive` is a plain variable that
    // the script can set to any value, as in Tcl 9.1 (main.test
    // Tcl_Main-3.9).
    if (script == null) {
        _ = @import("vars.zig").Tcl_LinkVar(&sh.core, "tcl_interactive", &interactive, link_boolean);
    } else try it.setVar("::tcl_interactive", .{ .int = 0 });

    if (app_init) |f| {
        if (f(sh) != cext.TCL_OK) {
            errOut(sh, "application-specific initialization failed: ");
            errOut(sh, std.mem.span(obj.Tcl_GetStringResult(&sh.core)));
            errOut(sh, "\n");
        }
    }

    var code: c_int = 0;
    if (deleted(sh)) {
        // The init function deleted the interp: nothing more runs.
    } else if (script) |s| {
        code = runScript(sh, s) catch 1;
    } else {
        sourceRcFile(sh);
        runStdin(sh);
    }
    // A main loop runs after a startup script with no error, or after the
    // standard input. Then `exit` runs, so a script can change it.
    if (code == 0 and !deleted(sh)) {
        if (main_loop) |f| {
            f();
            main_loop = null;
        }
    }
    if (!deleted(sh)) {
        const cmd = try std.fmt.allocPrint(a, "exit {d}", .{code});
        const o = obj.Tcl_NewStringObj(cmd.ptr, @intCast(cmd.len));
        obj.incr(o);
        _ = host.Tcl_EvalObjEx(&sh.core, o, host.TCL_EVAL_GLOBAL);
        obj.decr(o);
    }
    slots.Tcl_Exit(code);
}

/// The function of `Tcl_SetMainLoop`.
const MainLoopProc = *const fn () callconv(.c) void;
var main_loop: ?MainLoopProc = null;

/// The interp of `Tcl_MainEx`.
var main_interp: ?*Interp = null;

/// The value of `tcl_interactive`, which Tcl links to a C int.
var interactive: c_int = 0;
const link_boolean: c_int = 3;

const chan = @import("chan.zig");
const host = @import("host.zig");
const TCL_READABLE: c_int = 1 << 1;
const TCL_STDIN: c_int = 1 << 1;
const TCL_STDOUT: c_int = 1 << 2;
const TCL_STDERR: c_int = 1 << 3;
const TCL_GLOBAL_ONLY: c_int = 1;

/// The state of the commands of the standard input: the text of a
/// command that is not complete yet, which the loop of `Tcl_MainEx` and
/// the channel handler of a main loop share.
const Repl = struct {
    sh: *Shadow = undefined,
    cmd: std.ArrayList(u8) = .empty,
    partial: bool = false,
};
var repl: Repl = .{};

fn deleted(sh: *Shadow) bool {
    return sh.it.doomed;
}

/// Writes text to the channel `stderr` of the interp, or to descriptor 2
/// when the interp is deleted. A closed `stderr` gets nothing.
fn errOut(sh: *Shadow, text: []const u8) void {
    if (deleted(sh)) return writeErr(text);
    const c = chan.Tcl_GetStdChannel(TCL_STDERR) orelse return;
    _ = chan.Tcl_WriteChars(c, text.ptr, @intCast(text.len));
    _ = chan.Tcl_Flush(c);
}

/// Writes text to the channel `stdout`, if it is open.
fn stdOut(text: []const u8) void {
    const c = chan.Tcl_GetStdChannel(TCL_STDOUT) orelse return;
    _ = chan.Tcl_WriteChars(c, text.ptr, @intCast(text.len));
}

fn flushOut() void {
    if (chan.Tcl_GetStdChannel(TCL_STDOUT)) |c| _ = chan.Tcl_Flush(c);
}

/// Runs the startup script. Gives the exit code: 1 after an error.
fn runScript(sh: *Shadow, s: []const u8) !c_int {
    const it = sh.it;
    const a = it.alloc();
    // `-encoding NAME` of the command line reads the file in NAME.
    const enc: []const u8 = if (startup_encoding) |e| try std.fmt.allocPrint(a, "-encoding {s} ", .{try it.str(try value.newList(a, &.{.{ .str = std.mem.span(e) }}))}) else "";
    const cmd = try std.fmt.allocPrint(a, "source {s}{s}", .{ enc, try it.str(try value.newList(a, &.{.{ .str = s }})) });
    _ = it.eval(cmd) catch |e| {
        if (e != error.TclError) return e;
        const info = if (deleted(sh)) it.result else it.getVarPlain("::errorInfo") catch it.result;
        var t = it.str(info) catch "error";
        // Tcl_Main runs the file with no `source` command, so its trace
        // ends at the line of the file.
        const tail = try std.fmt.allocPrint(a, "\n    invoked from within\n\"{s}\"", .{cmd});
        if (std.mem.endsWith(u8, t, tail)) t = t[0 .. t.len - tail.len];
        errOut(sh, t);
        errOut(sh, "\n");
        return 1;
    };
    return 0;
}

/// Sources the file of `tcl_rcFileName`, when the variable exists and
/// the file can be read. An error goes to `stderr`.
fn sourceRcFile(sh: *Shadow) void {
    if (host.Tcl_GetVar2Ex(&sh.core, "tcl_rcFileName", null, TCL_GLOBAL_ONLY) == null) return;
    const rc = sh.it.eval(
        \\apply {{} {
        \\    set f [file normalize $::tcl_rcFileName]
        \\    if {[file readable $f]} {uplevel #0 [list source $f]}
        \\}}
    );
    if (deleted(sh)) return;
    _ = rc catch {
        errOut(sh, sh.it.str(sh.it.result) catch "error");
        errOut(sh, "\n");
    };
}

/// Shows the prompt of `tcl_prompt1`, or of `tcl_prompt2` for the rest
/// of a command. With no such variable the first prompt is "% " and the
/// second is empty. A prompt script that fails shows its error on
/// `stderr`, and then "% ".
/// Adds the line of the prompt script to `errorInfo`, as Tcl does.
fn addPromptInfo(sh: *Shadow) void {
    const it = sh.it;
    const a = it.alloc();
    const info = it.getVarPlain("::errorInfo") catch return;
    const t = it.str(info) catch return;
    const all = std.fmt.allocPrint(a, "{s}\n    (script that generates prompt)", .{t}) catch return;
    it.setVar("::errorInfo", .{ .str = all }) catch {};
}

fn prompt(sh: *Shadow, partial: bool) void {
    const name: [*:0]const u8 = if (partial) "tcl_prompt2" else "tcl_prompt1";
    if (host.Tcl_GetVar2Ex(&sh.core, name, null, TCL_GLOBAL_ONLY)) |p| {
        obj.incr(p);
        defer obj.decr(p);
        const rc = host.Tcl_EvalObjEx(&sh.core, p, host.TCL_EVAL_GLOBAL);
        if (deleted(sh)) return;
        if (rc != cext.TCL_OK) {
            addPromptInfo(sh);
            errOut(sh, std.mem.span(obj.Tcl_GetStringResult(&sh.core)));
            errOut(sh, "\n");
            stdOut("% ");
        }
    } else if (!partial) stdOut("% ");
    flushOut();
}

/// Reads one line of the standard input into the command. Gives the
/// count of the bytes, or -1 at the end or when no line is ready.
fn readLine(c: *chan.Channel) abi.Size {
    const line = obj.Tcl_NewObj();
    obj.incr(line);
    defer obj.decr(line);
    const n = chan.Tcl_GetsObj(c, line);
    if (n >= 0) {
        repl.cmd.appendSlice(gpa, obj.text(line)) catch {};
        repl.cmd.append(gpa, '\n') catch {};
    }
    return n;
}

fn complete() bool {
    repl.cmd.append(gpa, 0) catch return true;
    defer _ = repl.cmd.pop();
    return host.Tcl_CommandComplete(@ptrCast(repl.cmd.items.ptr)) != 0;
}

/// Runs the command, records it in the history, and shows the result
/// in an interactive run, or the error on `stderr`.
fn evalCommand(sh: *Shadow) void {
    const o = obj.Tcl_NewStringObj(repl.cmd.items.ptr, @intCast(repl.cmd.items.len));
    obj.incr(o);
    defer obj.decr(o);
    repl.cmd.clearRetainingCapacity();
    const rc = host.Tcl_RecordAndEvalObj(&sh.core, o, host.TCL_EVAL_GLOBAL);
    if (deleted(sh)) return;
    const res = std.mem.span(obj.Tcl_GetStringResult(&sh.core));
    if (rc != cext.TCL_OK) {
        errOut(sh, res);
        errOut(sh, "\n");
    } else if (interactive != 0 and res.len > 0) {
        stdOut(res);
        stdOut("\n");
        flushOut();
    }
}

/// The standard input after a command, or null when the command closed
/// it: then no prompt comes, and the loop ends, as in Tcl.
fn stdin(sh: *Shadow) ?*chan.Channel {
    if (sh.it.chans.table.get("stdin") == null) return null;
    return chan.Tcl_GetStdChannel(TCL_STDIN);
}

/// The commands of the standard input, one complete command at a time.
/// When a command sets a main loop, the main loop runs, and a channel
/// handler reads the commands; the loop goes on at its end.
fn runStdin(sh: *Shadow) void {
    var in = chan.Tcl_GetStdChannel(TCL_STDIN);
    if (in != null and interactive != 0) prompt(sh, false);
    while (!deleted(sh)) {
        if (main_loop) |f| {
            if (in) |c| chan.Tcl_CreateChannelHandler(c, TCL_READABLE, stdinProc, c);
            f();
            main_loop = null;
            if (deleted(sh)) return;
            in = chan.Tcl_GetStdChannel(TCL_STDIN);
            if (in) |c| chan.Tcl_DeleteChannelHandler(c, stdinProc, c);
            continue;
        }
        const c = in orelse return;
        if (readLine(c) < 0) {
            // A channel with no blocking has no line yet: read again.
            if (chan.Tcl_InputBlocked(c) != 0) continue;
            return;
        }
        if (!complete()) {
            repl.partial = true;
            if (interactive != 0) prompt(sh, true);
            continue;
        }
        repl.partial = false;
        evalCommand(sh);
        if (deleted(sh)) return;
        in = stdin(sh);
        if (in != null and interactive != 0) prompt(sh, false);
    }
}

/// The channel handler of the standard input while a main loop runs.
/// At the end of the input an interactive run exits, and another run
/// stops reading.
fn stdinProc(cd: ?*anyopaque, _: c_int) callconv(.c) void {
    const sh = repl.sh;
    const c: *chan.Channel = @ptrCast(@alignCast(cd.?));
    if (deleted(sh) or readLine(c) < 0) {
        if (!deleted(sh) and chan.Tcl_InputBlocked(c) != 0) return;
        if (interactive != 0) slots.Tcl_Exit(0);
        chan.Tcl_DeleteChannelHandler(c, stdinProc, cd);
        return;
    }
    if (!complete()) {
        repl.partial = true;
        if (interactive != 0) prompt(sh, true);
        return;
    }
    repl.partial = false;
    // No handler while the command runs, so a `vwait` in it does not
    // read the next command.
    chan.Tcl_DeleteChannelHandler(c, stdinProc, cd);
    evalCommand(sh);
    if (deleted(sh)) {
        chan.Tcl_CreateChannelHandler(c, TCL_READABLE, stdinProc, c);
        return;
    }
    const in = stdin(sh) orelse return;
    chan.Tcl_CreateChannelHandler(in, TCL_READABLE, stdinProc, in);
    if (interactive != 0) prompt(sh, false);
}
