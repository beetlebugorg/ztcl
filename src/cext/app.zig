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
const interp_mod = @import("../interp.zig");
const value = @import("../value.zig");
const Interp = interp_mod.Interp;
const Shadow = cext.Shadow;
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
    it.clock_host = .{ .now = hostNow, .zone = hostZone, .local = hostLocal, .names = if (builtin.os.tag == .windows) .tcl else .data };
    it.event_host = .{ .now = hostTicks, .sleep = hostSleep };
    it.net = .any;
    // The array `env` and the programs of `exec` get the environment of
    // the process, as in tclsh.
    it.host_env = processEnv();
    @import("../sys.zig").ignorePipeSignal();
    try it.allow(interp_mod.Capability.parse(caps).?);
    if (it.chans.table.get("stdin") == null) try @import("../chan.zig").useStdio(it);
    @import("../fsroot.zig").setHost(it) catch {};
    try it.register("exit", cmdExit);
    try @import("../hostplatform.zig").set(it, userOf(it.host_env));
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
    for (all) |it| free(it);
}

/// Flushes and drops the channels of the standard streams, so the
/// descriptors 0, 1, and 2 stay open for the program, as in Tcl. Then
/// frees the interp.
fn free(it: *Interp) void {
    @import("notify.zig").removeInterp(it);
    _ = it.eval("foreach c {stdout stderr} {catch {flush $c}}") catch {};
    for ([_][]const u8{ "stdin", "stdout", "stderr" }) |n| _ = it.chans.table.orderedRemove(n);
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
        grab();
        for (live.items, 0..) |x, i| {
            if (x == it) {
                _ = live.swapRemove(i);
                break;
            }
        }
        live_lock.unlock();
        free(it);
    }

    /// An interp is deleted at once, so a pointer that C code still has
    /// is never in the middle of a delete.
    pub fn Tcl_InterpDeleted(_: *Shadow) callconv(.c) c_int {
        return 0;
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
        return @import("host.zig").slots.Tcl_PkgRequireEx(&sh.core, "Tcl", version, exact, null);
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
    const tty = script == null and isTty(0);
    try it.setVar("::tcl_interactive", .{ .int = @intFromBool(tty) });

    if (app_init) |f| {
        if (f(sh) != cext.TCL_OK) {
            const msg = std.mem.span(obj.Tcl_GetStringResult(&sh.core));
            writeErr("application-specific initialization failed: ");
            writeErr(msg);
            writeErr("\n");
        }
    }

    if (script) |s| {
        const cmd = try std.fmt.allocPrint(a, "source {s}", .{try it.str(try value.newList(a, &.{.{ .str = s }}))});
        _ = it.eval(cmd) catch |e| {
            if (e == error.TclError) {
                const info = it.getVarPlain("::errorInfo") catch it.result;
                var t = it.str(info) catch "error";
                // Tcl_Main runs the file with no `source` command, so its
                // trace ends at the line of the file.
                const tail = try std.fmt.allocPrint(a, "\n    invoked from within\n\"{s}\"", .{cmd});
                if (std.mem.endsWith(u8, t, tail)) t = t[0 .. t.len - tail.len];
                writeErr(t);
                writeErr("\n");
                slots.Tcl_Exit(1);
            }
            return e;
        };
        return;
    }
    // The commands of the standard input, one complete command at a time.
    // In a terminal, the rc file runs first, each result shows, and the
    // prompt is "% ".
    _ = it.eval(
        \\apply {{} {
        \\    if {$::tcl_interactive && [info exists ::tcl_rcFileName]} {
        \\        catch {
        \\            set f [file normalize $::tcl_rcFileName]
        \\            if {[file readable $f]} {uplevel #0 [list source $f]}
        \\        }
        \\    }
        \\    set cmd {}
        \\    if {$::tcl_interactive} {puts -nonewline "% "; flush stdout}
        \\    while {[gets stdin line] >= 0} {
        \\        append cmd $line \n
        \\        if {![info complete $cmd]} continue
        \\        set now $cmd
        \\        set cmd {}
        \\        if {[catch {uplevel #0 $now} msg]} {
        \\            puts stderr $msg
        \\        } elseif {$::tcl_interactive && $msg ne {}} {
        \\            puts $msg
        \\        }
        \\        if {$::tcl_interactive} {puts -nonewline "% "; flush stdout}
        \\    }
        \\    if {$cmd ne {}} {catch {uplevel #0 $cmd}}
        \\}}
    ) catch |e| {
        if (e == error.TclError) {
            writeErr(it.str(it.result) catch "error");
            writeErr("\n");
            return;
        }
        return e;
    };
}
