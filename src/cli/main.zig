//! A `ztcl` program for Tcl scripts: `ztcl [--time] [--compute N] [--mem N] [--repeat N] file.tcl ...`.
//!
//! `ztcl debug [options] file.tcl` runs a script with probes and writes
//! a report, and `ztcl debug --mcp` serves its tools. See
//! `src/debug.zig` and `src/debugmcp.zig`.
//!
//! `ztcl code SCRIPT` runs the tools of `ztcl::code`. See
//! `src/cli/codecmd.zig`.
//!
//! `ztcl build --wasm ... -o OUT.wasm file.tcl ...` writes a copy of
//! ztcl.wasm with the scripts in it. See `src/cli/buildcmd.zig`.
//!
//! It runs the files in order in one interpreter and writes the output
//! of `puts` to stdout. With no file, it reads commands from stdin, one
//! line at a time. The `ztcl` program reads the files itself; a script has no
//! command that reads a file.
//!
//! `--allow a,b` turns on capabilities (`package`, `interp`, `clock`, `channels`, `file`, `event`, `socket`, `exec`, `random`, `env`, `sqlite`, `thread`, `vm`, and the others of `interp.Capability`). `--keychain-allow S,S` and `--defaults-allow D,D` list the keychain services and the defaults domains of `ztcl::mac`, `--services-allow T,T` the DNS-SD types of `ztcl::device services`, and `--credential-allow S,S` the credential services of `ztcl::win::credential`. `--root DIR` is
//! the one folder of `file` and channels. Only the
//! suite passes it.
//! On Windows a root has the path rules of Windows, and
//! `--root-paths posix` gives it the paths of POSIX.
//! `--exec-timeout MS`, `--exec-env NAME=value`, and `--exec-allow a,b`
//! set the time limit, the environment, and the program list of `exec`.
//! `--registry-allow KEY,KEY` lists the registry keys of `registry`.
//! `--dde-allow SERVICE,SERVICE` lists the services of the client side of
//! `dde` ("*" for each), and `--dde-strict` makes `dde servername` need
//! `-handler`.
//! `--exec-allow-root /a,/b` lists the files below the root that `exec`
//! can run.
//! A program of `exec` gets the environment of the `ztcl` program, or only the
//! environment of `--exec-env` when it is given (ztcl#1179).
//! `--tclsh` makes the `ztcl` program act as `tclsh` for the Tcl test suite. The
//! first file is the script, and the other words are its `argv`. With
//! the channel capability, `stdin`, `stdout`, and `stderr` are channels
//! on the descriptors of the process, and the script comes from the
//! root folder. With no file, the commands come from `stdin` with no
//! prompt. The mode adds the command `exit`.
//! `--library DIR` sets `tcl_library`, the folder of the `encoding`
//! folder of Tcl.
//! `--cwd DIR` sets the current folder to a folder below the root.
//! `--net loopback|any|allow=LIST` sets the network policy of `socket`.
//! The default is `loopback`. A rule of the list is a host name, an
//! address, or an address range such as `10.0.0.0/8`, with an optional
//! `:port` or `:port-port`.
//! `--tcl 8.6|9.0|9.1` sets the Tcl release that the commands follow. The
//! default is 8.6.
//! `--mem N` sets the memory limit in bytes. The default is 2 GiB.
//! `--gc-stress N` starts a collection at each Nth allocation. `--gc off`
//! turns the collector off.
//! `--report` writes one line to stderr at the end: the compute units used, the
//! bytes held now, and the highest number of bytes held.
//! The JIT is on when the build and the system have it. `--no-jit`, or
//! the environment variable `ZTCL_JIT=off`, turns it off.
//! `--jit-threshold N` sets the calls of a proc before it compiles.
//! `--no-inline` runs each command in its plain form: no inline form of
//! the bytecode and no direct form, for a comparison with the normal run.
//! `--no-jit-tier2` turns tier 2 off, and `--jit-tier2-count N` sets the
//! passes of a loop before tier 2 compiles it (1000 by default).
//! `--jit-stats` writes the counts and the state of the JIT to stderr at
//! the end.
//! `--jit-stress N` sets the stress modes of the JIT, a set of bits (see
//! `src/jit.zig`). Bits 1 to 16 test tier 1 and the region. Bit 32
//! fails each guard of tier 2 on a schedule. Only the tests use them.
//! `--jit-stress-alloc K` is the allocation that the first compile
//! fails in stress mode 1.
//! `--jit-dump DIR` writes the bytes of each compiled function to a file
//! of DIR, for `tools/jit/jit-scan.tcl`, and its address, its length, and
//! its tier to the file `fn-N.at`, for `tools/jit/jit-hot.zig`. `--jit-aot-check` makes the code of
//! each function of tier 1 again with the AOT target
//! (`src/jit/aot.zig`), and writes a line `aot-check: ...` to stderr for
//! each function with other bytes and one with the counts at the end,
//! for `tools/jit/aot-check.tcl`.
//! `--jit-layout` writes the layout record of the `ztcl` program in hex and
//! exits, for `ztcl build --aot`.
//! `--threads N` sets the threads at the level interp that run at one
//! time (capability `thread`), and `--threads-process N` and
//! `--threads-vm N` those of the other levels (`src/limitflags.zig`). `--thread-compute N` and `--thread-mem N` set the limits of
//! one thread, and `--threads-compute N` and `--threads-mem N` set the
//! totals of all threads.
//! `--repeat N` runs each file N times in one interpreter. With `--time`,
//! it prints the best time: the warm time of the file.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

/// libghostty-vt logs to stderr. The `ztcl` program drops the log, but the
/// report of the leak check of a Debug build (scope SafeAllocator) goes
/// to stderr: a test of the sandbox reads it from the log of the child.
pub const std_options: std.Options = .{ .logFn = runnerLog, .page_size_max = @import("ztcl").sys.page_size_max, .signal_stack_size = @import("ztcl").sys.signal_stack_size };

fn runnerLog(comptime level: std.log.Level, comptime scope: @EnumLiteral(), comptime format: []const u8, args: anytype) void {
    if (comptime scope == .SafeAllocator) return std.log.defaultLog(level, scope, format, args);
    @import("ztcl").vt.noLog(level, scope, format, args);
}
const builtin = @import("builtin");
const Io = std.Io;
const tcl = @import("ztcl");
const shell = struct {
    const shell = tcl.shell;
    const term = tcl.shell_term;
};

fn write(ctx: ?*anyopaque, bytes: []const u8) void {
    const w: *Io.Writer = @ptrCast(@alignCast(ctx.?));
    w.writeAll(bytes) catch {};
    if (flush_each) w.flush() catch {};
}

/// The output of `puts stderr`: the text goes to the standard error of
/// the host at once, after the text of `out` before it, so the two keep
/// their order on a terminal.
fn writeErr(ctx: ?*anyopaque, bytes: []const u8) void {
    const h: *const Host = @ptrCast(@alignCast(ctx.?));
    h.out.flush() catch {};
    const e = h.err orelse return;
    e.writeAll(bytes) catch {};
    e.flush() catch {};
}

/// The `Output` of the `ztcl` program: `puts stdout` to `out`, and `puts stderr`
/// to the standard error when the host has one.
fn outputOf(h: *const Host, out: *Io.Writer) tcl.interp.Output {
    return .{ .ctx = out, .write = write, .err = if (h.err != null) writeErr else null, .err_ctx = @constCast(h) };
}

/// The standard error of the native `ztcl` program.
var native_err_buf: [1024]u8 = undefined;
var native_err: Io.File.Writer = undefined;

/// True for `--verbose`: each write goes out at once, so the output of
/// a file that stops early is complete.
var flush_each = false;

/// The folders where a later load of a DLL looks, on Windows: only the
/// folder of the system. A DLL that ztcl loads at its first use (the
/// libraries of the hypervisor, `whp.zig`) and each DLL that a library of
/// the system loads by name then never come from the current folder, the
/// folder of the program, or PATH. The DLLs of the import table load
/// before `main`, and each one is in each Windows (tools/pe-imports.tcl
/// checks the list in CI).
extern "kernel32" fn SetDefaultDllDirectories(flags: u32) callconv(.winapi) i32;

pub fn main(init: std.process.Init) !void {
    if (comptime builtin.os.tag == .windows) _ = SetDefaultDllDirectories(0x800);
    if (comptime tcl.app_only) return appMain(init);
    if (comptime debug_stack) {
        var result: anyerror!void = {};
        // A host with little memory, such as the guest of 256 MB of an
        // isolated thread, cannot reserve the stack:
        // the program then runs on the main thread with its usual limit.
        // The thread reads `on_big_stack`, so the value is there before
        // the thread starts.
        on_big_stack = true;
        if (std.Thread.spawn(.{ .stack_size = 256 << 20 }, runOnThread, .{ init, &result })) |t| {
            t.join();
            return result;
        } else |_| on_big_stack = false;
    }
    return runWith(init, null);
}

/// A Debug build on Linux and macOS runs the program on a thread with a stack of
/// 256 MiB, and the scripts get 64 MiB of it (`mainStack`). A proc call
/// level of the interpreter with no JIT uses about 37 KB of native stack
/// in a Debug build, so 300 nested calls of tests/jit/depth.tcl pass
/// the 5 MiB of a release build, and the 500 calls of the stack check
/// of jit-diff need about 19 MB. The main thread of Linux has the stack
/// of `ulimit -s`, often 8 MiB, and the main thread of macOS has 8 MiB.
const debug_stack = builtin.mode == .debug and (builtin.os.tag == .linux or builtin.os.tag == .macos);

/// True while the program runs on the thread of `debug_stack`.
var on_big_stack = false;

fn runOnThread(init: std.process.Init, result: *anyerror!void) void {
    result.* = runWith(init, null);
}

/// The number in `text`, the value of the flag `flag`. A value that is
/// no whole number, or one too large for `T`, ends the program.
fn number(T: type, out: *Io.Writer, flag: []const u8, text: []const u8) !T {
    return std.fmt.parseInt(T, text, 10) catch try badNumber(out, flag, text);
}

/// Says that the value of `flag` is no number, and ends the program with
/// the exit code of an unknown flag.
fn badNumber(out: *Io.Writer, flag: []const u8, text: []const u8) !noreturn {
    try out.print("ztcl: {s} needs a whole number: \"{s}\"\n", .{ flag, text });
    out.flush() catch {};
    host.exit(2);
}

/// The entry of the app runtime of a stripped build: it runs only the
/// payload of `ztcl build`, so the shell and the tools are not in the
/// binary.
fn appMain(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    host_io = init.io;
    host_preopens = init.preopens;
    _ = tcl.wasmGuardPages();
    const args = try init.minimal.args.toSlice(arena);
    if (tcl.buildnative.payloadRange()) |r| return runApp(init, args, r.off, r.len);
    std.debug.print("{s}: this runtime runs only the program that ztcl build puts in it\n", .{if (args.len > 0) args[0] else "ztcl"});
    std.process.exit(64);
}

/// The services of the system that the options and the scripts of the
/// runner use. `runWith` fills it from `std.process.Init`. The command
/// component of WASI 0.3.2 (`src/cli/wasi_run.zig`) fills it with WASI 0.3.2
/// functions, because `std.Io` on WASI uses preview 1.
pub const Host = struct {
    /// The `Io` of the standard library, or null in the component.
    io: ?Io,
    gpa: std.mem.Allocator,
    arena: std.mem.Allocator,
    args: []const []const u8,
    out: *Io.Writer,
    /// The standard error of the process, for `puts stderr`, or null to
    /// send it to `out`.
    err: ?*Io.Writer = null,
    in: *Io.Reader,
    /// The value of an environment variable of the `ztcl` program.
    env: *const fn (name: []const u8) ?[]const u8,
    /// The text of a script file.
    read: *const fn (path: []const u8, a: std.mem.Allocator) anyerror![]u8,
    /// Ends the process with the exit code.
    exit: *const fn (code: u8) noreturn,
    /// A monotonic time in nanoseconds, for `--time`.
    nanos: *const fn () i96,
    clock: @typeInfo(@FieldType(@FieldType(tcl.Interp, "hosts"), "clock")).optional.child,
    /// The entropy of `ztcl::crypto random`, or null for none.
    random: ?tcl.interp.RandomHost = null,
    event: tcl.event.Host,
    /// True when the `ztcl` program reads the capability lines of a script
    /// (`scriptallow.zig`): the native `ztcl` program. The WebAssembly build and
    /// an embedder do not read them.
    script_lines: bool = false,
    /// The environment of the `ztcl` program as `NAME=VALUE`: the array `env` of
    /// the capability `env`, and the environment of the programs of
    /// `exec` (`Interp.hosts.env`).
    env_pairs: []const [:0]const u8 = &.{},
};

var host: *const Host = undefined;
const codecmd = @import("codecmd.zig");
/// The test commands of the suite, for `--test-commands`.
pub const testcmds = @import("testcmds.zig");
/// The environment of the programs of `exec` in `ztcl code`.
var code_env: []const [:0]const u8 = &.{};

/// True when the name of the program is a name of tclsh.
var tclsh_name = false;
/// `--root-paths posix`: a root on Windows has the paths of POSIX.
var root_posix = false;
/// The folders of `--read-only` and of `--write`, in the arena.
var ro_dirs: std.ArrayList([]const u8) = .empty;
/// The capabilities of `--deny`: no later `--allow`, header, or tclsh
/// name turns them on.
var denied: u64 = 0;
var rw_dirs: std.ArrayList([]const u8) = .empty;
/// The program name of a name of tclsh, as the system gave it.
var tclsh_exe: []const u8 = "";

/// The capabilities of a program with a name of tclsh: those of tclsh.
/// The name is no sandbox: it has `exec`, the files of the host, and
/// each network address.
/// The sound output of Windows (WASAPI), of macOS (CoreAudio), and of
/// Linux (ALSA) for
/// `ztcl::audio configure -device default`, in the host table of the
/// interpreter. ALSA loads with `dlopen`, so a Linux `ztcl` program with no
/// libc, as the static release, has no output. With no output the
/// device default gives ZTCL AUDIO UNAVAILABLE. `--fake-device`
/// replaces the table.
var audio_out: tcl.wasapi.HostOutput = undefined;
var alsa_out: tcl.alsa.HostOutput = undefined;
var coreaudio_out: tcl.coreaudio.HostOutput = undefined;

fn soundOutput(it: *tcl.Interp, gpa: std.mem.Allocator) void {
    var table: tcl.device.Host = .{};
    if (comptime tcl.wasapi.supported) {
        audio_out = .{ .gpa = gpa };
        audio_out.fill(&table);
    } else if (comptime tcl.coreaudio.supported) {
        coreaudio_out = .{ .gpa = gpa };
        coreaudio_out.fill(&table);
    } else if (comptime tcl.alsa.supported) {
        alsa_out = .{ .gpa = gpa };
        alsa_out.fill(&table);
    } else if (comptime !tcl.dnssd_darwin.supported and !tcl.dnssd_avahi.supported) return;
    // DNS-SD of ztcl::device services: on macOS (#2183), and Avahi on
    // Linux (#2224).
    tcl.dnssd_darwin.fill(&table);
    tcl.dnssd_avahi.fill(&table);
    it.hosts.device = table;
}

// `dde` as in the tclsh of Windows: `package require dde` works, and a
// script that calls `dde servername` lets other desktop programs run
// scripts in it.
const tclsh_allow = "file,channels,exec,clock,socket,env,package,interp,event,random,dde";

/// The Tcl level of a program name: 9.1 for `tclsh` and `tclsh9.1`, 8.6
/// for `tclsh8.6`, and null for each other name. The name can have a
/// folder before it and `.exe` after it.
fn tclshLevel(arg0: []const u8) ?[]const u8 {
    var name = std.fs.path.basename(arg0);
    if (std.ascii.endsWithIgnoreCase(name, ".exe")) name = name[0 .. name.len - 4];
    if (std.mem.eql(u8, name, "tclsh") or std.mem.eql(u8, name, "tclsh9.1")) return "9.1";
    if (std.mem.eql(u8, name, "tclsh8.6")) return "8.6";
    return null;
}

test {
    _ = @import("libpath.zig");
}

test tclshLevel {
    try std.testing.expectEqualStrings("9.1", tclshLevel("tclsh").?);
    try std.testing.expectEqualStrings("9.1", tclshLevel("/usr/local/bin/tclsh9.1").?);
    try std.testing.expectEqualStrings("8.6", tclshLevel("C:\\bin\\tclsh8.6.EXE").?);
    try std.testing.expect(tclshLevel("ztcl") == null);
    try std.testing.expect(tclshLevel("tclsh8.5") == null);
}

var host_io: Io = undefined;
const chan_ok = tcl.sys.supported;
const exec_ok = tcl.proc.supported;
/// WASI has no terminal interface, so the WASI build has no shell.
const shell_ok = builtin.os.tag != .wasi;

fn hostNow(_: ?*anyopaque) i64 {
    const t = Io.Clock.real.now(host_io);
    return @intCast(@divFloor(t.toNanoseconds(), 1000));
}

fn hostTicks(_: ?*anyopaque) i64 {
    const t = Io.Clock.awake.now(host_io);
    return @intCast(@divFloor(t.toNanoseconds(), 1000));
}

fn hostSleep(_: ?*anyopaque, micros: i64) void {
    Io.sleep(host_io, .fromNanoseconds(micros * 1000), .awake) catch {};
}

/// The TZif file of a zone. The clock module checks the name.
fn hostZone(_: ?*anyopaque, name: []const u8, a: std.mem.Allocator) ?[]const u8 {
    // Windows: a file of TZDIR, then the IANA data of the build.
    if (builtin.os.tag == .windows) return tcl.winzone.zone(host_io, a, name);
    // Linux and macOS: the zoneinfo of the system, then the IANA data of
    // the build for a name that the system lacks (ztcl#1177).
    const path = std.fmt.allocPrint(a, "/usr/share/zoneinfo/{s}", .{name}) catch return null;
    return Io.Dir.cwd().readFileAlloc(host_io, path, a, .limited(1 << 20)) catch tcl.winzone.builtinZone(a, name);
}

/// The TZif file of the zone of the system, for the local time of
/// `clock`. As the C library of tclsh, a `TZ` of the environment that
/// names a zone (`:America/Detroit` or `America/Detroit`) comes first,
/// so a run with a fixed `TZ` gives the same times on each machine
/// (tools/dev/suite.tcl). Else the file `/etc/localtime`. Windows has no
/// such files: `winzone.zig` gives its zones.
fn hostLocal(ctx: ?*anyopaque, a: std.mem.Allocator) ?[]const u8 {
    // Windows: the zone of TZ, else the zone setting of Windows.
    if (builtin.os.tag == .windows) return tcl.winzone.local(host_io, a);
    if (native_env.get("TZ")) |tz| {
        const name = std.mem.trimStart(u8, tz, ":");
        if (name.len > 0 and std.mem.indexOf(u8, name, "..") == null and name[0] != '/') {
            if (hostZone(ctx, name, a)) |bytes| return bytes;
        }
    }
    return Io.Dir.cwd().readFileAlloc(host_io, "/etc/localtime", a, .limited(1 << 20)) catch null;
}

/// The clock of the `ztcl` program. tclsh on Windows reads the zone data of its
/// own library, with `+0400` for Dubai, and tclsh on Linux and macOS
/// reads the zoneinfo of the system, with `+04`.
/// The entropy of the system for `ztcl::crypto random` (ztcl#2536).
const native_random: tcl.interp.RandomHost = .{ .fill = hostEntropy };

fn hostEntropy(_: ?*anyopaque, buf: []u8) bool {
    tcl.isoproto.entropy(buf);
    return true;
}

const native_clock: @typeInfo(@FieldType(@FieldType(tcl.Interp, "hosts"), "clock")).optional.child = .{
    .now = hostNow,
    .zone = hostZone,
    .local = hostLocal,
    .names = if (builtin.os.tag == .windows) .tcl else .data,
};

var host_preopens: std.process.Preopens = .empty;

/// The folder and the path in it of a script file. On WASI, a relative
/// path goes to `Io.Dir.cwd()`, the first preopen. An absolute path goes
/// to the preopen with the longest name that is a prefix of the path at
/// a `/`, and the rest of the path is relative to it. A WASI open
/// refuses an absolute path.
const HostPath = struct { dir: Io.Dir, sub: []const u8 };

fn hostPath(path: []const u8) HostPath {
    if (builtin.os.tag != .wasi or path.len == 0 or path[0] != '/') return .{ .dir = .cwd(), .sub = path };
    var best: ?HostPath = null;
    var best_len: usize = 0;
    for (host_preopens.map.keys(), 0..) |name, fd| {
        if (fd < 3 or name.len == 0 or name[0] != '/') continue;
        const base = std.mem.trimEnd(u8, name, "/");
        if (!std.mem.startsWith(u8, path, base)) continue;
        if (path.len > base.len and path[base.len] != '/') continue;
        if (best != null and base.len < best_len) continue;
        const rest = std.mem.trimStart(u8, path[base.len..], "/");
        best = .{ .dir = .{ .handle = @intCast(fd) }, .sub = if (rest.len == 0) "." else rest };
        best_len = base.len;
    }
    return best orelse .{ .dir = .cwd(), .sub = std.mem.trimStart(u8, path, "/") };
}

/// `ztcl debug script`: the output of the script, then the report.
/// Gives the exit code: 0 for a run with no error, 1 for an error, and
/// 2 for a bad probe.
fn runDebug(it: *tcl.Interp, out: *Io.Writer, a: std.mem.Allocator, text: []const u8, opts_in: tcl.debug.Options) !u8 {
    var opts = opts_in;
    var tp: tcl.tape.Tape = .{ .gpa = a, .mode = if (opts.replay_path != null) .replay else .record };
    if (opts.replay_path) |path| {
        const data = host.read(path, a) catch |e| {
            try out.print("ztcl debug: {s}: {s}\n", .{ path, @errorName(e) });
            return 2;
        };
        tcl.tape.parse(&tp, data) catch {
            try out.print("ztcl debug: {s} is not a tape of ztcl debug --record\n", .{path});
            return 2;
        };
    }
    if (opts.replay_path != null or opts.record_path != null) opts.tape = &tp;
    const ran = tcl.debug.run(it, text, opts);
    // The exit after this runs no deinit, and the report needs the first
    // settings of the terminal.
    if (comptime chan_ok) tcl.chan.resetTerminals(it);
    var rep = ran catch |e| {
        if (e == error.TclError) {
            try out.print("ztcl debug: {s}\n", .{it.str(it.result) catch ""});
            out.flush() catch {};
            return 2;
        }
        return e;
    };
    defer rep.deinit();
    if (opts.record_path) |path| {
        var data: std.ArrayList(u8) = .empty;
        try tcl.tape.write(&tp, a, &data);
        const io = host.io orelse {
            try out.print("ztcl debug: this host has no files for {s}\n", .{path});
            return 2;
        };
        Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = data.items }) catch |e| {
            try out.print("ztcl debug: {s}: {s}\n", .{ path, @errorName(e) });
            return 2;
        };
    }
    try out.writeAll(if (opts.json) try tcl.debug.writeJson(a, &rep, opts) else try tcl.debug.writeText(a, &rep, opts));
    out.flush() catch {};
    return if (rep.ok) 0 else 1;
}

fn serveDap(it: *tcl.Interp, h: anytype, out: *Io.Writer, program: ?[]const u8, text: []const u8) !void {
    var server: tcl.dap.Server = .{ .it = it, .gpa = h.gpa, .in = h.in, .out = out, .read = mcpRead, .program = program, .text = text, .poll = stdinReady, .poll_ctx = h.in, .reader = true };
    try tcl.dap.serve(&server);
}

/// True when a request of the client waits on stdin, for `pause` in a run.
fn stdinReady(ctx: ?*anyopaque) bool {
    const r: *Io.Reader = @ptrCast(@alignCast(ctx.?));
    if (r.bufferedLen() > 0) return true;
    const h = Io.File.stdin().handle;
    const fd: tcl.sys.Fd = if (builtin.os.tag == .windows) (tcl.sys.win.fdOfHandle(h) orelse return false) else h;
    var w = [1]tcl.sys.Want{.{ .fd = fd, .read = true }};
    var buf: [256]u8 = undefined;
    var fba: std.heap.FixedBufferAllocator = .init(&buf);
    tcl.sys.poll(fba.allocator(), &w, 0);
    return w[0].can_read;
}

fn mcpRead(_: ?*anyopaque, path: []const u8, a: std.mem.Allocator) anyerror![]u8 {
    return host.read(path, a);
}

fn readScript(io: Io, path: []const u8, a: std.mem.Allocator) ![]u8 {
    const hp = hostPath(path);
    return hp.dir.readFileAlloc(io, hp.sub, a, .limited(64 << 20));
}

var exit_out: *Io.Writer = undefined;

/// `exit ?returnCode?`: writes the pending output and ends the process.
fn cmdExit(it: *tcl.Interp, argv: []const tcl.Value, _: ?*tcl.interp.Cmd) tcl.Error!tcl.Value {
    if (argv.len > 2) return it.wrongArgs("exit ?returnCode?");
    var code: i64 = 0;
    if (argv.len == 2) code = argv[1].asInt() orelse return it.fail("expected integer but got \"{s}\"", .{try it.str(argv[1])});
    leaveWide(it, @truncate(@as(u64, @bitCast(code))));
}

/// The exit status of a program on Windows has 32 bits: `exit 0x101`
/// gives 257, as tclsh on Windows (exec-13.4 of Tcl 9.1). Other systems
/// keep the low 8 bits.
fn leaveWide(it: *tcl.Interp, code: u32) noreturn {
    if (comptime builtin.os.tag == .windows) if (host.io != null) {
        exit_out.flush() catch {};
        report(it);
        it.deinit();
        std.os.windows.ntdll.RtlExitUserProcess(code);
    };
    leave(it, @truncate(code));
}

/// True for `--report`.
var report_on = false;
/// The value of `--compute`, to find the compute units used.
var max_compute: u64 = std.math.maxInt(u64);

/// The options and the runs of `ztcl bench`, or null for another run.
var bench: ?*Bench = null;
const Bench = struct {
    opts: tcl.benchcmd.Options = .{},
    runs: std.ArrayList(tcl.benchcmd.Run) = .empty,
};

/// `ztcl bench`: runs each `bench` proc of the global namespace that the
/// file before defined, and adds its runs to `b`. A proc of `done`, which
/// an earlier file defined, does not run again.
fn benchFile(it: *tcl.Interp, h: *const Host, out: *Io.Writer, a: std.mem.Allocator, b: *Bench, done: *std.StringHashMapUnmanaged(void)) !void {
    // The loop is a proc, so the JIT compiles it as each other proc.
    _ = try it.eval("namespace eval ::ztcl::bench {proc Loop {cmd n} {for {set i 0} {$i < $n} {incr i} {$cmd}}; proc Match {pattern names} {lsearch -all -inline -regexp $names $pattern}}");
    var names = try it.eval("lsort [info procs bench*]");
    if (b.opts.run) |p| names = try it.evalWords(&.{ .{ .str = "::ztcl::bench::Match" }, .{ .str = p }, names });
    for (try it.list(names)) |v| {
        const name = try a.dupe(u8, try it.str(v));
        if (done.contains(name)) continue;
        try done.put(a, name, {});
        // The search of N, and then the runs of the output.
        var n: u64 = 1;
        var left: u32 = b.opts.count;
        while (left > 0) {
            const units = it.compute_limit;
            const start = h.nanos();
            // A host call runs with no collection unless it opens a host
            // scope: with none, the garbage of a long loop stays until the
            // memory limit stops it (ztcl#1914).
            it.enterHost();
            const ran = it.evalWords(&.{ .{ .str = "::ztcl::bench::Loop" }, .{ .str = name }, .{ .int = @intCast(n) } });
            it.leaveHost();
            _ = try ran;
            const took: u64 = @intCast(@max(h.nanos() - start, 1));
            const used = units - it.compute_limit;
            if (left == b.opts.count and took < b.opts.time_ns and n < 1_000_000_000) {
                n = tcl.benchcmd.nextCount(n, took, b.opts.time_ns);
                continue;
            }
            left -= 1;
            const count: f64 = @floatFromInt(n);
            const r: tcl.benchcmd.Run = .{ .name = name, .n = n, .ns = @as(f64, @floatFromInt(took)) / count, .units = @as(f64, @floatFromInt(used)) / count };
            try b.runs.append(a, r);
            if (!b.opts.json and b.opts.compare == null) {
                try out.writeAll(try tcl.benchcmd.line(a, r));
                out.flush() catch {};
            }
        }
    }
}

/// The end of `ztcl bench`: the JSON form, or the table of `-compare`.
fn benchEnd(h: *const Host, out: *Io.Writer, a: std.mem.Allocator, b: *Bench) !void {
    if (b.opts.compare) |path| {
        const text = h.read(path, a) catch |e| {
            try out.print("ztcl bench: {s}: {s}\n", .{ path, @errorName(e) });
            out.flush() catch {};
            host.exit(2);
        };
        const old = tcl.benchcmd.fromJson(a, text) catch |e| {
            try out.print("ztcl bench: {s}: {s}\n", .{ path, if (e == error.BadJson) "the file is not the output of ztcl bench -json" else "out of memory" });
            out.flush() catch {};
            host.exit(2);
        };
        try out.writeAll(try tcl.benchcmd.compare(a, old, b.runs.items));
    }
    if (b.opts.json) try out.writeAll(try tcl.benchcmd.json(a, b.runs.items));
}

/// The folder of `--jit-dump` and the count of the files in it.
var dump_dir: []const u8 = "";
var dump_count: usize = 0;

fn dumpCode(_: ?*anyopaque, code: ?*const tcl.jit.parts.vm.Code, bytes: []const u8) void {
    var buf: [4096]u8 = undefined;
    const path = std.fmt.bufPrint(&buf, "{s}/fn-{d}.bin", .{ dump_dir, dump_count }) catch return;
    dump_count += 1;
    Io.Dir.cwd().writeFile(host_io, .{ .sub_path = path, .data = bytes }) catch {};
    var line: [64]u8 = undefined;
    const at = std.fmt.bufPrint(&line, "{x} {d} {d}\n", .{ @intFromPtr(bytes.ptr), bytes.len, @as(u8, if (code == null) 2 else 1) }) catch return;
    const at_path = std.fmt.bufPrint(&buf, "{s}/fn-{d}.at", .{ dump_dir, dump_count - 1 }) catch return;
    Io.Dir.cwd().writeFile(host_io, .{ .sub_path = at_path, .data = at }) catch {};
}

/// The folder of `--spec-dump`, the count of its files, and the hashes
/// of the records that this process wrote: a body that compiles again
/// with the same code makes no new file.
var spec_dir: []const u8 = "";
var spec_count: usize = 0;
var spec_seen: std.AutoHashMapUnmanaged(u64, void) = .empty;

/// `--spec-dump DIR`: writes the raw form of each new `Code` and the
/// result of the verifier of the JIT to a file of DIR, for
/// tools/spec/validate.tcl (docs/dev/spec.md).
fn specDump(it: *tcl.Interp, code: *const tcl.vm.Code) void {
    const rec = tcl.disasm.rawRecord(it, code) catch return;
    const h = std.hash.Wyhash.hash(0, rec);
    const got = spec_seen.getOrPut(std.heap.page_allocator, h) catch return;
    if (got.found_existing) return;
    const pid: i64 = if (builtin.os.tag == .linux) std.os.linux.getpid() else 0;
    var buf: [4096]u8 = undefined;
    const path = std.fmt.bufPrint(&buf, "{s}/c-{d}-{d}.zsd", .{ spec_dir, pid, spec_count }) catch return;
    spec_count += 1;
    Io.Dir.cwd().writeFile(host_io, .{ .sub_path = path, .data = rec }) catch {};
}

/// The count of the functions of `--jit-aot-check`, and of the ones
/// with other bytes.
var aot_on = false;
var aot_checked: usize = 0;
var aot_differ: usize = 0;
var aot_bytes: usize = 0;
var aot_ins: usize = 0;

/// `--jit-aot-check`: the AOT code of each function of tier 1 must be
/// the bytes of the JIT. The JIT compiles with tier 2 for each `Code`
/// with tier 2 on, as `jit.tier2For` says, so the AOT code does too.
fn aotCheck(ctx: ?*anyopaque, code: ?*const tcl.jit.parts.vm.Code, bytes: []const u8) void {
    const c = code orelse return;
    const it: *tcl.Interp = @ptrCast(@alignCast(ctx.?));
    const s = it.jit orelse return;
    const tier2 = tcl.jit.tier2For(s.options.tier2, c);
    aot_checked += 1;
    var line: [160]u8 = undefined;
    const a = std.heap.page_allocator;
    const out = tcl.jit.parts.aot.tier1Code(a, s.layout, c, tier2) catch null;
    const msg = if (out) |o| blk: {
        defer o.free(a);
        aot_bytes += o.bytes.len;
        aot_ins += o.entries.len;
        if (std.mem.eql(u8, o.bytes, bytes)) return;
        break :blk std.fmt.bufPrint(&line, "aot-check: function {d}: {d} bytes of the JIT, {d} bytes of AOT\n", .{ aot_checked, bytes.len, o.bytes.len }) catch return;
    } else std.fmt.bufPrint(&line, "aot-check: function {d}: no AOT code\n", .{aot_checked}) catch return;
    aot_differ += 1;
    _ = tcl.sys.write(2, msg);
}

/// True for `--jit-stats`.
var jit_stats = false;

/// The address of `--observe=ADDRESS`, empty for the default address, or
/// null with no flag.
var observe_flag: ?[]const u8 = null;
var observe_svc: ?*tcl.observe.Service = null;

/// Starts the observe service before the first script when `--observe`
/// or `ZTCL_OBSERVE` (1, or an address) asks for it, and prints its
/// address on stderr.
fn startObserve(it: *tcl.Interp, h: *const Host, a: std.mem.Allocator, script: []const u8) !void {
    if (comptime !tcl.observe.supported) return;
    if (observe_svc != null) return;
    const flag = observe_flag orelse blk: {
        const v = h.env("ZTCL_OBSERVE") orelse return;
        if (v.len == 0 or std.mem.eql(u8, v, "0")) return;
        break :blk if (std.mem.eql(u8, v, "1")) "" else v;
    };
    const address = if (flag.len > 0) flag else try tcl.observe.defaultAddress(a, tcl.localsock.pid(), h.env);
    var token: [32]u8 = undefined;
    tcl.isoproto.entropy(&token);
    observe_svc = tcl.observe.start(std.heap.page_allocator, .{
        .address = address,
        .token_path = try tcl.observe.tokenPath(a, address, h.env),
        .dir = if (flag.len == 0 and builtin.os.tag != .windows) std.fs.path.dirname(address) else null,
        .token = token,
        .program = std.fs.path.basename(script),
    }, it) catch |e| {
        var buf: [512]u8 = undefined;
        _ = tcl.sys.write(2, std.fmt.bufPrint(&buf, "ztcl: --observe: no service at {s}: {s}\n", .{ address, @errorName(e) }) catch "ztcl: --observe: no service\n");
        host.exit(2);
    };
    var buf: [512]u8 = undefined;
    _ = tcl.sys.write(2, std.fmt.bufPrint(&buf, "ztcl: observe at {s}\n", .{address}) catch "");
}

/// Stops the observe service: its socket and its token file go away.
fn stopObserve() void {
    if (comptime !tcl.observe.supported) return;
    const s = observe_svc orelse return;
    observe_svc = null;
    tcl.observe.stop(s);
}

fn report(it: *const tcl.Interp) void {
    // Each end of the `ztcl` program calls `report`, so the service stops here.
    stopObserve();
    if (jit_stats) tcl.jit.printStats(it);
    if (aot_on) {
        var line: [160]u8 = undefined;
        _ = tcl.sys.write(2, std.fmt.bufPrint(&line, "aot-check: {d} functions, {d} with other bytes, {d} bytes, {d} instructions\n", .{ aot_checked, aot_differ, aot_bytes, aot_ins }) catch "");
    }
    if (!report_on) return;
    // The debug `Io` of the component gives no output, so the report
    // goes to descriptor 2 there.
    if (comptime tcl.sys.wasi_p3) {
        var buf: [128]u8 = undefined;
        _ = tcl.sys.write(2, std.fmt.bufPrint(&buf, "report compute={d} mem={d} peak={d}\n", .{ max_compute - it.compute_limit, it.counter.used, it.counter.mem_peak }) catch return);
        return;
    }
    std.debug.print("report compute={d} mem={d} peak={d}\n", .{ max_compute - it.compute_limit, it.counter.used, it.counter.mem_peak });
    if (std.debug.runtime_safety) std.debug.print("gc collections={d}\n", .{it.gcCount()});
}

/// The line in the file of the command that failed. An error in a body
/// of a command of the top level has the line of its innermost command
/// in `file_line`. Any other error has the line that `source` gives in
/// its trace.
fn fileLine(it: *const tcl.Interp, e: tcl.Error) u32 {
    if (e == error.TclError and it.err.file_line > 0) return it.err.file_line;
    if (e == error.TclError and it.err.proc_line > 0) return it.err.proc_line;
    return it.err.line;
}

/// Writes the trace of an error of the script to stderr, as tclsh does,
/// after the message: the commands of the unwind and their context lines,
/// with the line of the file at the end.
fn traceOut(it: *tcl.Interp, path: []const u8, msg: []const u8) void {
    if (comptime !chan_ok) return;
    // `evalTop` ended the error: its trace is in `last_info`.
    const info = it.str(it.last_info) catch return;
    if (!std.mem.startsWith(u8, info, msg) or info.len == msg.len) return;
    // The first line of the message is on stdout already.
    _ = tcl.sys.write(2, info[msg.len + 1 ..]);
    var buf: [64]u8 = undefined;
    _ = tcl.sys.write(2, "\n    (file \"");
    _ = tcl.sys.write(2, path);
    _ = tcl.sys.write(2, std.fmt.bufPrint(&buf, "\" line {d})\n", .{it.err.proc_line}) catch "\")\n");
}

fn leave(it: *tcl.Interp, code: u8) noreturn {
    exit_out.flush() catch {};
    report(it);
    it.deinit();
    host.exit(code);
}

/// The state of a program with a name of tclsh: the array `env` with the
/// environment of the `ztcl` program, and the name of the program for
/// `info nameofexecutable`. Each program of `exec` gets the array as it
/// is at the `exec`, as in tclsh (#1633): `Interp.programEnv` reads it.
fn tclshSetup(it: *tcl.Interp) !void {
    if (comptime exec_ok) {
        it.hosts.env = code_env;
        it.hosts.exec.env = code_env;
        it.exec_env_array = true;
        // A tclsh name is the choice of tclsh: `exec ./configure` runs
        // from the current folder in host mode (proc.relativeAllowed).
        // The exec of Windows (proc_windows.zig) has no such choice yet.
        if (@hasField(@TypeOf(it.hosts.exec), "relative")) it.hosts.exec.relative = true;
    }
    it.exe_name = tclsh_exe;
    // The dde client of tclsh reaches each service.
    it.hosts.dde_allow = &.{"*"};
    var user: []const u8 = "";
    for (code_env) |pair| {
        const eq = std.mem.indexOfScalar(u8, pair, '=') orelse continue;
        if (eq == 0) continue;
        const name = try std.fmt.allocPrint(it.alloc(), "::env({s})", .{pair[0..eq]});
        try it.setVar(name, .{ .str = pair[eq + 1 ..] });
        if (std.mem.eql(u8, pair[0..eq], "USER") or (user.len == 0 and std.mem.eql(u8, pair[0..eq], "USERNAME"))) user = pair[eq + 1 ..];
    }
    // msgcat took its locale before the array env had the environment:
    // it takes it again from LC_ALL, LC_MESSAGES, or LANG, as in tclsh.
    _ = it.eval("if {[llength [info commands ::msgcat::InitLocale]]} ::msgcat::InitLocale") catch {};
    try tcl.hostplatform.set(it, user);
}

/// The rules of tclsh that the `ztcl` program follows only as tclsh:
/// with --tclsh, a name of tclsh, or --tclsh-mode.
fn tclshMode(it: *tcl.Interp) void {
    // A new child reads init.tcl of TCL_LIBRARY (init.test 0.2).
    it.tclsh_init = true;
    // A pipeline of `&` outlives the program (exec.test 11.5).
    if (comptime exec_ok) {
        if (@hasField(@TypeOf(it.hosts.exec), "keep_background")) it.hosts.exec.keep_background = true;
    }
    // The system encoding comes from the locale of the host, with `env`
    // (unixInit.test 3.2). Each other mode keeps utf-8.
    if (comptime builtin.os.tag != .windows) {
        if (it.capabilities & @backingInt(tcl.interp.Capability.env) != 0) it.sys_encoding = tcl.enc.fromEnvironment(it, it.hosts.env);
    }
}

/// The part of `tclsh` that the Tcl tests use for a child process.
fn runTclsh(it: *tcl.Interp, out: *Io.Writer, words: []const []const u8, root: ?[]const u8, cwd: ?[]const u8) !void {
    exit_out = out;
    // Before the standard channels take the system encoding.
    tclshMode(it);
    const channels = chan_ok and it.capabilities & @backingInt(tcl.interp.Capability.channels) != 0;
    if (comptime chan_ok) {
        tcl.sys.ignorePipeSignal();
        if (channels and it.chans.table.get("stdin") == null) try tcl.chan.useStdio(it);
        if (root != null and cwd != null and std.mem.startsWith(u8, cwd.?, root.?)) {
            it.fs.cwd = std.mem.trim(u8, cwd.?[root.?.len..], "/");
        }
    }
    try it.register("exit", cmdExit);
    if (tclsh_name) try tclshSetup(it);
    const a = it.alloc();
    // The words of tclsh: ?-encoding NAME? ?FILE ARG ...?. When the first
    // word starts with `-`, there is no script file, and each word is in
    // argv (Tcl_Main-1.2); `-encoding` has no short form (Tcl_Main-1.9).
    var file: ?[]const u8 = null;
    var enc: []const u8 = "";
    var rest = words;
    if (words.len >= 3 and std.mem.eql(u8, words[0], "-encoding")) {
        enc = words[1];
        file = words[2];
        rest = words[3..];
    } else if (words.len >= 1 and !std.mem.startsWith(u8, words[0], "-")) {
        file = words[0];
        rest = words[1..];
    }
    var list: std.ArrayList(tcl.Value) = .empty;
    for (rest) |w| try list.append(a, .{ .str = w });
    try it.setVar("argv", try tcl.value.wrapList(a, list.items));
    try it.setVar("argc", .{ .int = @intCast(list.items.len) });
    try it.setVar("argv0", .{ .str = file orelse if (it.exe_name.len > 0) it.exe_name else "tclsh" });
    try it.setVar("tcl_interactive", .{ .int = 0 });
    // The script file, or the loop of the commands of stdin (tclsh.tcl).
    const loop = std.mem.trimEnd(u8, @embedFile("tclsh.tcl"), " \r\n");
    const loop_args = try it.str(try tcl.value.newList(a, &.{ .{ .str = file orelse "" }, .{ .str = enc } }));
    const script = try std.fmt.allocPrint(a, "{s} {s}", .{ loop, loop_args });
    if (file != null and (!channels or (tclsh_name and enc.len == 0))) {
        // A script that cannot be read gives the message of tclsh and the
        // exit code 1.
        const text = host.read(file.?, a) catch |e| {
            const why = if (e == error.FileNotFound) "no such file or directory" else @errorName(e);
            const msg = try std.fmt.allocPrint(a, "couldn't read file \"{s}\": {s}\n", .{ file.?, why });
            if (comptime chan_ok) {
                _ = tcl.sys.write(2, msg);
            } else out.writeAll(msg) catch {};
            leave(it, 1);
        };
        it.script_name = file.?;
        _ = it.evalFile(text) catch |e| {
            // The `ztcl` program as tclsh (a name of tclsh, or --tclsh) prints the
            // trace of the error and the line of the file, as tclsh does
            // (ztcl#1221).
            if (e == error.TclError) {
                const msg = it.str(it.result) catch "error";
                if (comptime chan_ok) {
                    _ = tcl.sys.write(2, msg);
                    _ = tcl.sys.write(2, "\n");
                    if (tcl.caphint.hint(a, host.gpa, msg) catch null) |line| {
                        _ = tcl.sys.write(2, line);
                        _ = tcl.sys.write(2, "\n");
                    }
                    if (tcl.caphint.packageHint(a, msg, it.capabilities) catch null) |line| {
                        _ = tcl.sys.write(2, line);
                        _ = tcl.sys.write(2, "\n");
                    }
                }
                traceOut(it, file.?, msg);
                leave(it, 1);
            }
            return tclshError(it, e);
        };
        leave(it, 0);
    }
    _ = it.eval(script) catch |e| return tclshError(it, e);
    leave(it, 0);
}

fn tclshError(it: *tcl.Interp, e: tcl.Error) noreturn {
    if (e == error.TclError) {
        it.finishError() catch {};
        const info = it.getVarPlain("::errorInfo") catch it.result;
        const text = it.str(info) catch "error";
        if (comptime chan_ok) {
            _ = tcl.sys.write(2, text);
            _ = tcl.sys.write(2, "\n");
        }
        leave(it, 1);
    }
    if (e == error.OutOfMemory) {
        if (comptime chan_ok) _ = tcl.sys.write(2, "out of memory\n");
        leave(it, 1);
    }
    leave(it, 0);
}

/// Runs the payload of a binary of `ztcl build`: mounts it at
/// `//zipfs:/app`, turns on the capabilities of the manifest and
/// `embedded`, and sources each script of the manifest in order. The
/// words after the program name are `$argv`.
fn runApp(init: std.process.Init, args: []const [:0]const u8, off: u64, len: u64) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    var out_buf: [1 << 16]u8 = undefined;
    // Streaming, as in the `ztcl` program: stdout can be a file that the shell opened
    // to append (`app >> log`), and a write at offset 0 replaced its start.
    var out_w: Io.File.Writer = .initStreaming(tcl.sys.stdFile(.stdout()), io, &out_buf);
    const out = &out_w.interface;
    exit_out = out;
    const exe = try std.process.executablePathAlloc(io, arena);
    // Only the payload is read: the runtime part of the file is code
    // that the system has mapped already.
    const payload = readPayload(io, arena, exe, off, len) catch |e| {
        if (e == error.PastEnd) {
            try out.print("{s}: the payload is past the end of the file\n", .{exe});
        } else try out.print("{s}: cannot read the program file: {s}\n", .{ exe, @errorName(e) });
        out.flush() catch {};
        std.process.exit(70);
    };
    var in_buf: [4096]u8 = undefined;
    var in_r: Io.File.Reader = .init(tcl.sys.stdFile(.stdin()), io, &in_buf);
    const words = try arena.alloc([]const u8, args.len);
    for (args, words) |w, *d| d.* = w;
    const h = nativeHost(init, words, out, &in_r.interface);
    return runPayload(&h, exe, payload);
}

/// The bytes `off` to `off + len` of the file `path`.
fn readPayload(io: Io, a: std.mem.Allocator, path: []const u8, off: u64, len: u64) ![]u8 {
    const file = try Io.Dir.cwd().openFile(io, path, .{});
    defer file.close(io);
    const size = try file.length(io);
    if (off > size or size - off < len) return error.PastEnd;
    const buf = try a.alloc(u8, @intCast(len));
    if (try file.readPositionalAll(io, buf, off) != buf.len) return error.PastEnd;
    return buf;
}

/// The `Host` of the native `ztcl` program.
fn nativeHost(init: std.process.Init, args: []const []const u8, out: *Io.Writer, in: *Io.Reader) Host {
    host_io = init.io;
    native_env = init.environ_map;
    native_err = .init(tcl.sys.stdFile(.stderr()), init.io, &native_err_buf);
    return .{
        .io = init.io,
        .gpa = init.gpa,
        .arena = init.arena.allocator(),
        .args = args,
        .out = out,
        .err = &native_err.interface,
        .in = in,
        .env = nativeEnv,
        .read = nativeRead,
        .exit = nativeExit,
        .nanos = nativeNanos,
        .clock = native_clock,
        .random = native_random,
        .event = .{ .now = hostTicks, .sleep = hostSleep },
        .script_lines = true,
        .env_pairs = envPairs(init.arena.allocator(), init.environ_map) catch &.{},
    };
}

/// The variables of `map` as `NAME=VALUE`.
fn envPairs(a: std.mem.Allocator, map: *std.process.Environ.Map) ![]const [:0]const u8 {
    var env: std.ArrayList([:0]const u8) = .empty;
    var iter = map.iterator();
    while (iter.next()) |e| try env.append(a, try std.fmt.allocPrintSentinel(a, "{s}={s}", .{ e.key_ptr.*, e.value_ptr.* }, 0));
    return env.items;
}

/// Runs the zip payload of an app: the native binary of `ztcl build`, or
/// the component of `ztcl build --component`. `program` names the program
/// in the messages.
/// The native stack of the scripts on the main thread. On Windows that
/// thread has the 16 MiB stack of the PE header, and a frame there is
/// larger than on Linux: the scripts get half the stack, as a thread does
/// (thread.nativeFor).
fn mainStack(it: *tcl.Interp) void {
    if (comptime builtin.os.tag == .windows) it.max_native = 8 << 20;
    if (comptime debug_stack) if (on_big_stack) {
        it.max_native = 64 << 20;
    };
}

pub fn runPayload(h: *const Host, program: []const u8, payload: []const u8) !void {
    host = h;
    const arena = h.arena;
    const args = h.args;
    const out = h.out;
    const exe = program;
    exit_out = out;
    const bn = tcl.buildnative;
    var it: tcl.Interp = undefined;
    try it.init(h.gpa);
    mainStack(&it);
    // `clock` and the event loop are on by default, as in tclsh, with the
    // clock of this program: the local zone and the full precision
    // (ztcl#2556). `--deny` turns them off.
    try allowCaps(&it, h, @backingInt(tcl.interp.Capability.clock) | @backingInt(tcl.interp.Capability.event), null);
    it.hosts.env = h.env_pairs;
    soundOutput(&it, h.gpa);
    it.output = outputOf(h, out);
    // `info nameofexecutable` gives the path of the program that runs
    // the payload, as in tclsh (#2386).
    if (h.io) |io| if (std.process.executablePathAlloc(io, it.alloc())) |p| {
        it.exe_name = p;
    } else |_| {};
    it.mem_limit = tcl.envcmd.default_mem;
    tcl.vfs.mountBytes(&it, "app", "", payload) catch |e| {
        try out.print("{s}: the payload is not a valid zip archive: {s}\n", .{ exe, @errorName(e) });
        out.flush() catch {};
        h.exit(70);
    };
    const z = &it.vfs.mounts.items[0].z;
    const m_entry = z.find(bn.manifest_name) orelse return error.NoManifest;
    const m = try bn.Manifest.parse(arena, try z.extract(arena, m_entry));
    const bits = (tcl.interp.Capability.parse(m.allow) orelse 0) | @backingInt(tcl.interp.Capability.embedded);
    it.hosts.clock = h.clock;
    it.hosts.event = h.event;
    it.hosts.random = h.random;
    if (comptime chan_ok) tcl.sys.ignorePipeSignal();
    if (comptime chan_ok) {
        if (m.read_only.len > 0 or m.writable.len > 0) {
            // The read-only and the writable folders (the keys
            // read_only and write of a project), as --read-only and
            // --write give them.
            var ro: std.ArrayList([]const u8) = .empty;
            var rw: std.ArrayList([]const u8) = .empty;
            var parts = std.mem.tokenizeScalar(u8, m.read_only, ',');
            while (parts.next()) |d| try ro.append(arena, d);
            parts = std.mem.tokenizeScalar(u8, m.writable, ',');
            while (parts.next()) |d| try rw.append(arena, d);
            tcl.fsroot.setFolders(&it, ro.items, rw.items) catch {
                try out.print("{s}: cannot open the folders of the manifest: each must be a folder that exists, and no read-only folder can be in a writable folder\n", .{exe});
                out.flush() catch {};
                h.exit(70);
            };
        } else if (m.root) |r| {
            try tcl.fsroot.setRoot(&it, r);
        } else if (bits & @backingInt(tcl.interp.Capability.file) != 0) {
            // A program gets host mode (#122), as the `ztcl` program does.
            tcl.fsroot.setHost(&it) catch {};
        }
    }
    try it.setTclVersion(m.tcl);
    // The environment of each program of `exec` (the key exec_env of a
    // project), as --exec-env gives one: the variables of the list, and
    // no other (ztcl#1372). It goes in before `exec` does.
    if (comptime @hasField(@TypeOf(it.hosts.exec), "env_given")) if (m.exec_env) |names| {
        it.hosts.exec.env = try bn.listedEnv(arena, h.env_pairs, names);
        it.hosts.exec.env_given = true;
    };
    try it.allow(bits);
    // The commands in Rust or Go that `ztcl build` linked in (ztcl#2379).
    if (comptime tcl.native_ext.on) try tcl.native_ext.register(&it);
    // The network policy of the key `net` of a project (`ztcl run`).
    if (m.net.len > 0) it.hosts.net = (try tcl.sock.parsePolicy(arena, m.net)) orelse {
        try out.print("{s}: a bad net line in the manifest: \"{s}\"\n", .{ exe, m.net });
        out.flush() catch {};
        h.exit(70);
    };
    if (m.limits.len > 0) {
        var lim = it.thread_limits;
        tcl.limitflags.parseText(&lim, m.limits) catch {
            try out.print("{s}: a bad limits line in the manifest: \"{s}\"\n", .{ exe, m.limits });
            out.flush() catch {};
            h.exit(70);
        };
        tcl.thread.setLimits(&it, lim);
    }
    if (m.tensor_threads > 0) it.tensor_threads = m.tensor_threads;
    if (!m.jit) it.disableJit();
    // ZTCL_JIT_STATS gives the line of `--jit-stats` at exit, for
    // tools/jit/aot-build.tcl. A script cannot read the counts.
    if (h.env("ZTCL_JIT_STATS") != null) jit_stats = true;
    // The table of `ztcl build --aot`. A table of another runtime or of
    // another layout gives no AOT code, and the program runs with the
    // interpreter and the JIT of the manifest.
    if (z.find(tcl.jit.parts.aot.table_name)) |e| {
        const r = try tcl.jit.loadAot(h.gpa, try z.extract(arena, e));
        if (r == .loaded) _ = tcl.jit.useAot(&it, m.jit);
        if (jit_stats) {
            var line: [64]u8 = undefined;
            _ = tcl.sys.write(2, std.fmt.bufPrint(&line, "aot table={t}\n", .{r}) catch "");
        }
    }
    if (comptime chan_ok) {
        if (bits & @backingInt(tcl.interp.Capability.channels) != 0) try tcl.chan.useStdio(&it);
    }
    try it.register("exit", cmdExit);
    const a = it.alloc();
    var list: std.ArrayList(tcl.Value) = .empty;
    if (args.len > 1) for (args[1..]) |w| try list.append(a, .{ .str = w });
    try it.setVar("argv", try tcl.value.wrapList(a, list.items));
    try it.setVar("argc", .{ .int = @intCast(list.items.len) });
    try it.setVar("argv0", .{ .str = if (args.len > 0) args[0] else exe });
    try it.setVar("tcl_interactive", .{ .int = 0 });
    for (m.scripts) |name| {
        const path = try std.fmt.allocPrint(a, "//zipfs:/app/{s}", .{name});
        const cmd = try tcl.value.newList(a, &.{ .{ .str = "source" }, .{ .str = path } });
        _ = it.eval(try it.str(cmd)) catch |e| tclshError(&it, e);
    }
    leave(&it, 0);
}

/// True for `ztcl compile FILE -proc NAME ...`, the compile of a point
/// proc (`src/cli/compilecmd.zig`). Other forms go to `src/cli/compile.zig`.
/// The usage text for `ztcl --help`, `ztcl -h`, and a subcommand with
/// `--help` or `-h` as its first word, or null for each other command
/// line.
fn helpText(args: []const [:0]const u8) ?[]const u8 {
    if (tcl.usage.isHelp(args[1])) return tcl.usage.main;
    if (args.len < 3 or !tcl.usage.isHelp(args[2])) return null;
    const subs = [_]struct { []const u8, []const u8 }{
        .{ "version", "usage: ztcl version\n" },
        .{ "env", "usage: ztcl env ?-json | NAME ...?\n" },
        .{ "bug", "usage: ztcl bug ?--print?\n" },
        .{ "init", tcl.initcmd.usage },
        .{ "run", tcl.runcmd.usage },
        .{ "test", tcl.testcmd.usage },
        .{ "build", @import("buildcmd.zig").usage },
        .{ "avr", @import("avr.zig").usage },
        .{ "c64", @import("c64.zig").usage },
        .{ "nes", @import("c64.zig").nes_usage },
        .{ "firmware", @import("firmware.zig").usage },
        .{ "runtime", tcl.runtimecmd.usage },
        .{ "sdk", tcl.sdkcmd.usage },
        .{ "compile", @import("compile.zig").usage ++ @import("compilecmd.zig").usage },
        .{ "bench", tcl.benchcmd.usage },
        .{ "top", tcl.topcmd.usage },
        .{ "debug", tcl.debug.help },
        .{ "lsp", tcl.lsp.usage },
    };
    for (subs) |s| if (std.mem.eql(u8, args[1], s[0])) return s[1];
    return null;
}

fn isPointCompile(args: []const [:0]const u8) bool {
    for (args) |a| if (std.mem.eql(u8, a, "-proc")) return true;
    return false;
}

/// Runs the `ztcl` program. `setup` adds commands to the interpreter: the
/// suite runner passes its test commands here.
/// The words of the suite runner as the `tclsh` of the tests
/// (tools/dev/suite.tcl). `/ztclsh` is the `ztcl` program in the root
/// folder ROOT, a copy: Windows runs no shell script, and elsewhere a
/// shell changes the environment (dash drops the variable `§` of
/// env.test, and bash writes a warning for the locale `japanese` of
/// unixInit.test). The file ROOT.args has the
/// options, one on each line, up to `--tclsh`. The words of the call
/// follow them, after `--cwd` with the folder of the process. The file
/// comes from the path of the program, as a test can change each
/// variable of the environment (env.test).
fn suiteArgs(io: Io, a: std.mem.Allocator, args: []const [:0]const u8, path: []const u8) ![]const [:0]const u8 {
    const text = try Io.Dir.cwd().readFileAlloc(io, path, a, .limited(1 << 16));
    var words: std.ArrayList([:0]const u8) = .empty;
    try words.append(a, if (args.len > 0) args[0] else "ztclsh");
    var lines = std.mem.tokenizeAny(u8, text, "\r\n");
    while (lines.next()) |l| try words.append(a, try a.dupeSentinel(u8, l, 0));
    const here = try a.dupeSentinel(u8, try Io.Dir.cwd().realPathFileAlloc(io, ".", a), 0);
    std.mem.replaceScalar(u8, here, '\\', '/');
    try words.appendSlice(a, &.{ "--cwd", here });
    if (args.len > 1) try words.appendSlice(a, args[1..]);
    return words.items;
}

pub fn runWith(init: std.process.Init, setup: ?*const fn (*tcl.Interp) anyerror!void) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    host_io = io;
    // The program, not the library, turns on the guard pages of the
    // memories of WebAssembly: they install a signal handler.
    _ = tcl.wasmGuardPages();
    var args = try init.minimal.args.toSlice(arena);
    host_preopens = init.preopens;
    // A program with the name ztclsh looks, so that the `ztcl` program
    // runs the suite too. On Windows the suite runner looks too, and the
    // copy of the suite has the name ztclsh with no .exe (basic-46.1).
    if (std.process.executablePathAlloc(io, arena)) |exe| {
        const name = std.fs.path.basename(exe);
        const look = if (builtin.os.tag == .windows)
            setup != null or std.ascii.eqlIgnoreCase(name, "ztclsh.exe") or std.ascii.eqlIgnoreCase(name, "ztclsh")
        else
            std.mem.eql(u8, name, "ztclsh");
        if (look) {
            const p = try std.fmt.allocPrint(arena, "{s}.args", .{std.fs.path.dirname(exe) orelse "."});
            if (Io.Dir.cwd().access(io, p, .{})) |_| {
                args = try suiteArgs(io, arena, args, p);
            } else |_| {}
        }
    } else |_| {}
    // The program `tcltest` of main.test, in a build with the C API.
    try testcmds.tcltestMain(arena, args);
    // The child process of an isolated thread (ztcl#209): `--iso-fd N`,
    // or `--iso-handle 0x...` on Windows, the value of an inherited handle.
    if (comptime tcl.isothread.supported) {
        const flag = if (builtin.os.tag == .windows) "--iso-handle" else "--iso-fd";
        if (setup == null and args.len == 3 and std.mem.eql(u8, args[1], flag)) {
            const fd: tcl.isothread.Fd = if (comptime builtin.os.tag == .windows)
                @ptrFromInt(std.fmt.parseInt(usize, args[2], 0) catch std.process.exit(2))
            else
                std.fmt.parseInt(i32, args[2], 10) catch std.process.exit(2);
            std.process.exit(tcl.isothread.childProcess(init.gpa, fd, .{
                .clock = native_clock,
                .random = native_random,
                .event = .{ .now = hostTicks, .sleep = hostSleep },
                .sandbox = true,
            }));
        }
    }
    // The first process of a guest of `thread::create -isolation vm`
    // (ztcl#468): `--iso-vsock PORT` last. The kernel puts the words of
    // its command line that it does not know before them.
    if (comptime tcl.isovm.supported) {
        if (setup == null and args.len >= 3 and std.mem.eql(u8, args[args.len - 2], "--iso-vsock")) {
            const port = std.fmt.parseInt(u32, args[args.len - 1], 10) catch std.process.exit(2);
            std.process.exit(tcl.isovm.guestMain(init.gpa, port, .{
                .clock = native_clock,
                .random = native_random,
                .event = .{ .now = hostTicks, .sleep = hostSleep },
            }));
        }
    }
    // A binary of `ztcl build` runs its payload and reads no option.
    if (builtin.os.tag != .wasi and setup == null) if (tcl.buildnative.payloadRange()) |r| return runApp(init, args, r.off, r.len);
    // `ztcl help` prints the usage, and `ztcl help COMMAND` the usage of
    // the command, as `COMMAND --help` does (ztcl#2391). A file named
    // help in this folder is the script, as before.
    if (setup == null and (args.len == 2 or args.len == 3) and std.mem.eql(u8, args[1], "help") and
        if (Io.Dir.cwd().access(io, "help", .{})) |_| false else |_| true)
    {
        const known = "avr, bench, bug, build, c64, code, compile, debug, doc, env, firmware, init, lsp, nes, run, runtime, sdk, test, top, or version";
        if (args.len == 3) {
            var found = false;
            var it = std.mem.splitSequence(u8, known, ", ");
            while (it.next()) |k| {
                const name = if (std.mem.startsWith(u8, k, "or ")) k[3..] else k;
                if (std.mem.eql(u8, name, args[2])) found = true;
            }
            if (!found) {
                var eb: [512]u8 = undefined;
                var ew: Io.File.Writer = .initStreaming(tcl.sys.stdFile(.stderr()), io, &eb);
                ew.interface.print("ztcl help: no command {s}: {s}\n", .{ args[2], known }) catch {};
                ew.interface.flush() catch {};
                std.process.exit(2);
            }
        }
        const w = try arena.alloc([:0]const u8, 3);
        w[0] = args[0];
        w[1] = if (args.len == 3) args[2] else "--help";
        w[2] = "--help";
        args = if (args.len == 3) w else w[0..2];
    }
    // `ztcl version` and `ztcl --version` give one line: the version of
    // build.zig.zon, the default Tcl release, the target, the build mode,
    // and the commit of `-Dcommit`.
    if (setup == null and args.len == 2 and (std.mem.eql(u8, args[1], "version") or std.mem.eql(u8, args[1], "--version"))) {
        var out_buf: [256]u8 = undefined;
        var out_w: Io.File.Writer = .initStreaming(tcl.sys.stdFile(.stdout()), io, &out_buf);
        out_w.interface.print("{s}\n", .{try tcl.buildnative.versionLine(arena)}) catch {};
        out_w.interface.flush() catch {};
        return;
    }
    // `ztcl --help`, `ztcl -h`, and `ztcl SUBCOMMAND --help` print the
    // usage with the exit code 0. `ztcl code --help` is below: it also
    // prints the commands of `ztcl::code`.
    if (setup == null and args.len > 1) if (helpText(args)) |text| {
        var out_buf: [256]u8 = undefined;
        var out_w: Io.File.Writer = .initStreaming(tcl.sys.stdFile(.stdout()), io, &out_buf);
        out_w.interface.writeAll(text) catch {};
        out_w.interface.flush() catch {};
        return;
    };
    // `ztcl env` prints the settings of the host and of the build.
    if (setup == null and args.len > 1 and std.mem.eql(u8, args[1], "env")) {
        var out_buf: [4096]u8 = undefined;
        var out_w: Io.File.Writer = .initStreaming(tcl.sys.stdFile(.stdout()), io, &out_buf);
        const out = &out_w.interface;
        const envcmd = tcl.envcmd;
        // The facts of the `ztcl` program: the Tcl release and the JIT state of
        // an interpreter after ZTCL_TCL and ZTCL_JIT.
        var facts: envcmd.Facts = .{};
        if (init.environ_map.get("ZTCL_TCL")) |v| facts.tcl = tcl.interp.TclVersion.parse(v) orelse facts.tcl;
        {
            var it: tcl.Interp = undefined;
            try it.init(init.gpa);
            defer it.deinit();
            const off = if (init.environ_map.get("ZTCL_JIT")) |v| std.mem.eql(u8, v, "off") else false;
            facts.jit = it.jit != null and !off;
        }
        const words = try arena.alloc([]const u8, args.len - 2);
        for (args[2..], words) |w, *d| d.* = w;
        var bad: []const u8 = "";
        const text = envcmd.render(arena, try envcmd.settings(arena, facts), words, &bad) catch |e| {
            switch (e) {
                error.UnknownSetting => try out.print("ztcl env: no setting has the name {s}\n", .{bad}),
                error.Usage => try out.print("usage: ztcl env ?-json | NAME ...?\n", .{}),
                error.OutOfMemory => return e,
            }
            out.flush() catch {};
            std.process.exit(if (e == error.Usage) 64 else 1);
        };
        out.writeAll(text) catch {};
        out.flush() catch {};
        return;
    }
    // `ztcl init` writes a new project from a template (`initcmd.zig`).
    if (setup == null and args.len > 1 and std.mem.eql(u8, args[1], "init")) {
        var out_buf: [4096]u8 = undefined;
        var out_w: Io.File.Writer = .initStreaming(tcl.sys.stdFile(.stdout()), io, &out_buf);
        var err_buf: [1024]u8 = undefined;
        var err_w: Io.File.Writer = .initStreaming(tcl.sys.stdFile(.stderr()), io, &err_buf);
        const words = try arena.alloc([]const u8, args.len - 2);
        for (args[2..], words) |w, *d| d.* = w;
        const status = try tcl.initcmd.run(io, arena, words, &out_w.interface, &err_w.interface);
        out_w.interface.flush() catch {};
        err_w.interface.flush() catch {};
        if (status != 0) std.process.exit(status);
        return;
    }
    // `ztcl run` runs the project of this folder from the payload of its
    // project file, as a built program runs (`runcmd.zig`).
    if (setup == null and args.len > 1 and std.mem.eql(u8, args[1], "run")) {
        var err_buf: [1024]u8 = undefined;
        var err_w: Io.File.Writer = .initStreaming(tcl.sys.stdFile(.stderr()), io, &err_buf);
        // `--allow LIST` and `--net POLICY` first: the answer to the
        // question in advance.
        var first: usize = 2;
        var given: tcl.consent.Given = .{};
        while (first < args.len) {
            const flag = args[first];
            const is_allow = std.mem.eql(u8, flag, "--allow");
            if (!is_allow and !std.mem.eql(u8, flag, "--net")) break;
            if (first + 1 >= args.len) {
                err_w.interface.print("ztcl run: {s} needs a value\n", .{flag}) catch {};
                err_w.interface.flush() catch {};
                std.process.exit(64);
            }
            const v = args[first + 1];
            if (is_allow) {
                given.allow = tcl.interp.Capability.parse(v) orelse {
                    // The word goes through `clean`, with no control
                    // character: a terminal escape in an argument, such
                    // as from a wrapper script, does not reach the
                    // terminal.
                    err_w.interface.writeAll("ztcl run: --allow: unknown capability in ") catch {};
                    tcl.scriptallow.clean(&err_w.interface, v) catch {};
                    err_w.interface.writeAll("\n") catch {};
                    err_w.interface.flush() catch {};
                    std.process.exit(64);
                };
            } else {
                if ((try tcl.sock.parsePolicy(arena, v)) == null) {
                    err_w.interface.writeAll("ztcl run: --net: bad network policy ") catch {};
                    tcl.scriptallow.clean(&err_w.interface, v) catch {};
                    err_w.interface.writeAll("\n") catch {};
                    err_w.interface.flush() catch {};
                    std.process.exit(64);
                }
                given.net = v;
            }
            first += 2;
        }
        // A -- after the flags of run ends them, and is no word of argv,
        // as in ztk run (ztcl#2391).
        if (first < args.len and std.mem.eql(u8, args[first], "--")) first += 1;
        const p = try tcl.runcmd.prepare(io, arena, Io.Dir.cwd(), init.environ_map, &err_w.interface) orelse {
            err_w.interface.flush() catch {};
            std.process.exit(1);
        };
        var out_buf: [1 << 16]u8 = undefined;
        var out_w: Io.File.Writer = .initStreaming(tcl.sys.stdFile(.stdout()), io, &out_buf);
        var in_buf: [4096]u8 = undefined;
        var in_r: Io.File.Reader = .init(tcl.sys.stdFile(.stdin()), io, &in_buf);
        const words = try arena.alloc([]const u8, args.len - first + 1);
        words[0] = p.name;
        for (args[first..], words[1..]) |w, *d| d.* = w;
        const h = nativeHost(init, words, &out_w.interface, &in_r.interface);
        mustRun(&h, try tcl.consent.askProject(asker(&h, io, &err_w.interface, arena), .{ .allow = p.allow, .net = p.net, .code = p.code }, given));
        return runPayload(&h, "ztcl run", p.payload);
    }
    // `ztcl test` runs the test files of the project of this folder, each
    // in a new interpreter with no capability (`testcmd.zig`).
    if (setup == null and args.len > 1 and std.mem.eql(u8, args[1], "test")) {
        var out_buf: [1 << 16]u8 = undefined;
        var out_w: Io.File.Writer = .initStreaming(tcl.sys.stdFile(.stdout()), io, &out_buf);
        var err_buf: [1024]u8 = undefined;
        var err_w: Io.File.Writer = .initStreaming(tcl.sys.stdFile(.stderr()), io, &err_buf);
        const words = try arena.alloc([]const u8, args.len - 2);
        for (args[2..], words) |w, *d| d.* = w;
        const status = try tcl.testcmd.run(io, init.gpa, arena, Io.Dir.cwd(), words, &out_w.interface, &err_w.interface);
        out_w.interface.flush() catch {};
        err_w.interface.flush() catch {};
        if (status != 0) std.process.exit(status);
        return;
    }
    // `ztcl bug` opens a new issue with the settings of `ztcl env`.
    if (setup == null and args.len > 1 and std.mem.eql(u8, args[1], "bug")) {
        var out_buf: [8192]u8 = undefined;
        var out_w: Io.File.Writer = .initStreaming(tcl.sys.stdFile(.stdout()), io, &out_buf);
        const out = &out_w.interface;
        defer out.flush() catch {};
        const print_only = args.len == 3 and std.mem.eql(u8, args[2], "--print");
        if (args.len != 2 and !print_only) {
            try out.print("usage: ztcl bug ?--print?\n", .{});
            out.flush() catch {};
            std.process.exit(64);
        }
        var facts: tcl.envcmd.Facts = .{};
        if (init.environ_map.get("ZTCL_TCL")) |v| facts.tcl = tcl.interp.TclVersion.parse(v) orelse facts.tcl;
        {
            var it: tcl.Interp = undefined;
            try it.init(init.gpa);
            defer it.deinit();
            const off = if (init.environ_map.get("ZTCL_JIT")) |v| std.mem.eql(u8, v, "off") else false;
            facts.jit = it.jit != null and !off;
        }
        const text = try tcl.bugcmd.body(arena, try tcl.envcmd.settings(arena, facts));
        const address = try tcl.bugcmd.url(arena, text);
        const opened = !print_only and opened: {
            const r = std.process.run(arena, io, .{ .argv = try tcl.bugcmd.opener(arena, address) }) catch break :opened false;
            break :opened r.term.success();
        };
        if (opened) {
            try out.print("ztcl bug: the browser has the new issue of {s}\n", .{tcl.bugcmd.new_issue});
        } else {
            // No browser: the text to copy, and the page for it.
            try out.print("{s}\nOpen {s} and give it this text, or open this address:\n{s}\n", .{ text, tcl.bugcmd.new_issue, address });
        }
        return;
    }
    // `ztcl version -m FILE` gives the manifest of a program of `ztcl
    // build`: its Tcl release, its capabilities, and its scripts.
    if (setup == null and args.len >= 2 and std.mem.eql(u8, args[1], "version")) {
        var out_buf: [4096]u8 = undefined;
        var out_w: Io.File.Writer = .initStreaming(tcl.sys.stdFile(.stdout()), io, &out_buf);
        const out = &out_w.interface;
        defer out.flush() catch {};
        if (args.len != 4 or !std.mem.eql(u8, args[2], "-m")) {
            try out.print("usage: ztcl version ?-m FILE?\n", .{});
            out.flush() catch {};
            std.process.exit(64);
        }
        const path: []const u8 = args[3];
        // At most 4 GiB, or the largest size of a 32-bit target.
        const bin = Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(std.math.cast(usize, 4 << 30) orelse std.math.maxInt(usize))) catch |e| {
            try out.print("{s}: cannot read the file: {s}\n", .{ path, @errorName(e) });
            out.flush() catch {};
            std.process.exit(1);
        };
        const text = tcl.buildnative.describeProgram(arena, bin) catch |e| {
            const why = switch (e) {
                error.NotProgram => "the file is not a program of ztcl build",
                error.BadPayload => "the payload of the program has no manifest that ztcl reads",
                error.OutOfMemory => "out of memory",
            };
            try out.print("{s}: {s}\n", .{ path, why });
            out.flush() catch {};
            std.process.exit(1);
        };
        try out.print("{s}: a program of ztcl build\n{s}", .{ path, text });
        return;
    }
    // `ztcl lsp`: a language server on stdin and stdout. It never runs a file.
    if (setup == null and args.len > 1 and std.mem.eql(u8, args[1], "lsp")) {
        if (args.len != 2) {
            std.debug.print("{s}", .{tcl.lsp.usage});
            std.process.exit(64);
        }
        var in_buf: [1 << 16]u8 = undefined;
        var in_r: Io.File.Reader = .init(tcl.sys.stdFile(.stdin()), io, &in_buf);
        var out_buf: [8192]u8 = undefined;
        var out_w: Io.File.Writer = .initStreaming(tcl.sys.stdFile(.stdout()), io, &out_buf);
        const code = try tcl.lsp.serve(init.gpa, io, &in_r.interface, &out_w.interface);
        std.process.exit(code);
    }
    // `ztcl doc NAME` prints the reference of a command from the table in
    // the program, and `ztcl doc -all` lists each command.
    if (setup == null and args.len > 1 and std.mem.eql(u8, args[1], "doc")) {
        var out_buf: [8192]u8 = undefined;
        var out_w: Io.File.Writer = .initStreaming(tcl.sys.stdFile(.stdout()), io, &out_buf);
        const out = &out_w.interface;
        const reference = "https://beetlebug.org/ztcl/reference/";
        if (args.len != 3 or (args[2].len > 0 and args[2][0] == '-' and !std.mem.eql(u8, args[2], "-all"))) {
            try out.print("usage: ztcl doc NAME | -all\n", .{});
            out.flush() catch {};
            // --help and -h are a request for the usage (ztcl#2391).
            std.process.exit(if (args.len == 3 and tcl.usage.isHelp(args[2])) 0 else 64);
        }
        if (std.mem.eql(u8, args[2], "-all")) {
            for (try tcl.reftable.allNames(arena)) |n| try out.print("{s}\n", .{n});
            out.flush() catch {};
            return;
        }
        const text = try tcl.reftable.page(arena, args[2]) orelse {
            try out.print("ztcl doc: no entry for {s}. ztcl doc -all lists each command.\n", .{args[2]});
            out.flush() catch {};
            std.process.exit(1);
        };
        try out.print("{s}\nThe full page with the description and the examples: {s}\n", .{ text, reference });
        out.flush() catch {};
        return;
    }
    if (args.len > 1 and std.mem.eql(u8, args[1], "compile") and isPointCompile(args[2..])) {
        var out_buf: [4096]u8 = undefined;
        var out_w: Io.File.Writer = .initStreaming(tcl.sys.stdFile(.stdout()), io, &out_buf);
        const code = try @import("compilecmd.zig").run(io, init.gpa, arena, args[2..], &out_w.interface);
        out_w.interface.flush() catch {};
        std.process.exit(code);
    }
    if (args.len > 1 and std.mem.eql(u8, args[1], "compile")) std.process.exit(try @import("compile.zig").run(init, args[2..]));

    var out_buf: [1 << 16]u8 = undefined;
    var out_w: Io.File.Writer = .initStreaming(tcl.sys.stdFile(.stdout()), io, &out_buf);
    const out = &out_w.interface;
    defer out.flush() catch {};

    // `ztcl runtime` and `ztcl sdk`: the runtimes and the SDKs of the
    // release in the cache of the user (ztcl#2066).
    if (setup == null and args.len > 1 and (std.mem.eql(u8, args[1], "runtime") or std.mem.eql(u8, args[1], "sdk"))) {
        var err_buf: [1024]u8 = undefined;
        var err_w: Io.File.Writer = .initStreaming(tcl.sys.stdFile(.stderr()), io, &err_buf);
        const code = if (std.mem.eql(u8, args[1], "runtime"))
            try tcl.runtimecmd.run(io, arena, init.environ_map, args[2..], out, &err_w.interface)
        else
            try tcl.sdkcmd.run(io, arena, init.environ_map, args[2..], out, &err_w.interface);
        out.flush() catch {};
        err_w.interface.flush() catch {};
        if (code != 0) std.process.exit(code);
        return;
    }
    if (setup == null and args.len > 1 and std.mem.eql(u8, args[1], "firmware")) {
        var fw_buf: [4096]u8 = undefined;
        var fw_w: Io.File.Writer = .initStreaming(tcl.sys.stdFile(.stdout()), io, &fw_buf);
        const code = try @import("firmware.zig").run(io, arena, args[2..], &fw_w.interface);
        fw_w.interface.flush() catch {};
        if (code != 0) std.process.exit(code);
        return;
    }
    if (setup == null and args.len > 1 and std.mem.eql(u8, args[1], "c64")) {
        var c64_buf: [4096]u8 = undefined;
        var c64_w: Io.File.Writer = .initStreaming(tcl.sys.stdFile(.stdout()), io, &c64_buf);
        const code = try @import("c64.zig").run(io, arena, args[2..], &c64_w.interface);
        c64_w.interface.flush() catch {};
        if (code != 0) std.process.exit(code);
        return;
    }
    if (setup == null and args.len > 1 and std.mem.eql(u8, args[1], "nes")) {
        var nes_buf: [4096]u8 = undefined;
        var nes_w: Io.File.Writer = .initStreaming(tcl.sys.stdFile(.stdout()), io, &nes_buf);
        const code = try @import("c64.zig").runNes(io, arena, args[2..], &nes_w.interface);
        nes_w.interface.flush() catch {};
        if (code != 0) std.process.exit(code);
        return;
    }
    if (setup == null and args.len > 1 and std.mem.eql(u8, args[1], "avr")) {
        var avr_buf: [4096]u8 = undefined;
        var avr_w: Io.File.Writer = .initStreaming(tcl.sys.stdFile(.stdout()), io, &avr_buf);
        const code = try @import("avr.zig").run(io, arena, args[2..], &avr_w.interface);
        avr_w.interface.flush() catch {};
        if (code != 0) std.process.exit(code);
        return;
    }
    if (setup == null and args.len > 1 and std.mem.eql(u8, args[1], "build")) {
        const code = try @import("buildcmd.zig").run(io, arena, init.environ_map, args[2..], out);
        out.flush() catch {};
        if (code != 0) std.process.exit(code);
        return;
    }

    var in_buf: [1 << 16]u8 = undefined;
    var in_r: Io.File.Reader = .init(tcl.sys.stdFile(.stdin()), io, &in_buf);
    // `ztcl --shell-shots DIR`: the pictures of the design of the shell
    // (docs/dev/shell-design.md), with no terminal.
    if (setup == null and args.len == 3 and std.mem.eql(u8, args[1], "--shell-shots")) {
        const cwd = Io.Dir.cwd();
        cwd.createDirPath(io, args[2]) catch {};
        var dir = try cwd.openDir(io, args[2], .{});
        defer dir.close(io);
        try tcl.shell_design.writeShots(arena, io, dir);
        // The states as the shell draws them, in the folder `live`.
        if (comptime shell_ok) {
            cwd.createDirPath(io, try std.fs.path.join(arena, &.{ args[2], "live" })) catch {};
            var live = try dir.openDir(io, "live", .{});
            defer live.close(io);
            var it: tcl.Interp = undefined;
            try it.init(init.gpa);
            defer it.deinit();
            try shell.shell.writeShots(init.gpa, io, live, &it);
        }
        return;
    }
    // `ztcl top PID|ADDRESS`: one snapshot of the observe service of a
    // program (`topcmd.zig`).
    if (setup == null and args.len > 1 and std.mem.eql(u8, args[1], "top")) {
        const words = try arena.alloc([]const u8, args.len - 2);
        for (args[2..], words) |w, *d| d.* = w;
        const o = tcl.topcmd.parse(words) catch {
            try out.writeAll(tcl.topcmd.usage);
            out.flush() catch {};
            std.process.exit(64);
        };
        native_env = init.environ_map;
        if (o.shots) |dir_path| {
            const cwd = Io.Dir.cwd();
            cwd.createDirPath(io, dir_path) catch {};
            var dir = try cwd.openDir(io, dir_path, .{});
            defer dir.close(io);
            try tcl.topui.writeShots(arena, io, dir);
            return;
        }
        const addr = try tcl.topcmd.address(arena, o.target, nativeEnv);
        // The panel needs the terminal code of a target with the service.
        if (comptime tcl.observe.supported) {
            if (!o.json and !o.once and tcl.shell_term.interactive(io, nativeEnv("TERM"))) {
                tcl.observe.checkAddress(arena, addr, nativeEnv) catch |e| {
                    try out.print("ztcl top: {s}: {s}\n", .{ addr, topWhy(e) });
                    out.flush() catch {};
                    std.process.exit(1);
                };
                var tb: [128]u8 = undefined;
                const token = tcl.localsock.readSecret(try tcl.observe.tokenPath(arena, addr, nativeEnv), &tb) catch {
                    try out.print("ztcl top: {s}: no observe service: start the program with --observe\n", .{addr});
                    out.flush() catch {};
                    std.process.exit(1);
                };
                tcl.topui.run(arena, addr, std.mem.trim(u8, token, " \r\n"), .{ .depth = tcl.topui.depthOf(nativeEnv), .ascii = o.ascii }) catch |e| {
                    try out.print("ztcl top: {s}\n", .{@errorName(e)});
                    out.flush() catch {};
                    std.process.exit(1);
                };
                return;
            }
        }
        const line = tcl.topcmd.snapshot(arena, addr, nativeEnv) catch |e| {
            try out.print("ztcl top: {s}: {s}\n", .{ addr, topWhy(e) });
            out.flush() catch {};
            std.process.exit(1);
        };
        // The text of the service goes to the terminal only through
        // `safeJson` and the table, with no control code.
        if (o.json) {
            const json = tcl.topcmd.safeJson(arena, line) catch |e| {
                try out.print("ztcl top: {s}: {s}\n", .{ addr, topWhy(e) });
                out.flush() catch {};
                std.process.exit(1);
            };
            try out.print("{s}\n", .{json});
        } else {
            var table: std.Io.Writer.Allocating = .init(arena);
            tcl.topcmd.table(arena, &table.writer, line) catch |e| {
                try out.print("ztcl top: {s}: {s}\n", .{ addr, topWhy(e) });
                out.flush() catch {};
                std.process.exit(1);
            };
            try out.writeAll(table.written());
        }
        return;
    }
    // `ztcl bench ...`: the flags of `benchcmd.zig` go out of the words,
    // and the rest are the flags of the `ztcl` program and the files. With no
    // file, the files are the `*_bench.tcl` files of the working folder.
    if (setup == null and args.len > 1 and std.mem.eql(u8, args[1], "bench")) {
        const b = try arena.create(Bench);
        b.* = .{};
        const given = try arena.alloc([]const u8, args.len - 2);
        for (args[2..], given) |w, *d| d.* = w;
        const rest = tcl.benchcmd.parse(arena, given, &b.opts) catch |e| switch (e) {
            error.Usage => {
                try out.writeAll(tcl.benchcmd.usage);
                out.flush() catch {};
                std.process.exit(64);
            },
            error.OutOfMemory => return e,
        };
        var list: std.ArrayList([]const u8) = .empty;
        try list.append(arena, args[0]);
        try list.appendSlice(arena, rest);
        const has_file = for (rest) |w| {
            if (std.mem.endsWith(u8, w, ".tcl")) break true;
        } else false;
        if (!has_file) {
            var found: std.ArrayList([]const u8) = .empty;
            var dir = try Io.Dir.cwd().openDir(io, ".", .{ .iterate = true });
            defer dir.close(io);
            var iter = dir.iterate();
            while (try iter.next(io)) |e| {
                if (e.kind == .file and std.mem.endsWith(u8, e.name, "_bench.tcl")) try found.append(arena, try arena.dupe(u8, e.name));
            }
            std.mem.sort([]const u8, found.items, {}, struct {
                fn less(_: void, x: []const u8, y: []const u8) bool {
                    return std.mem.order(u8, x, y) == .lt;
                }
            }.less);
            if (found.items.len == 0) {
                try out.print("ztcl bench: the folder has no file *_bench.tcl\n", .{});
                out.flush() catch {};
                std.process.exit(1);
            }
            try list.appendSlice(arena, found.items);
        }
        bench = b;
        const h = nativeHost(init, list.items, out, &in_r.interface);
        return runHost(&h, setup);
    }
    // `ztcl code ...` is `ztcl --allow CAPS --code ...`: the options of
    // the `ztcl` program, then the words of src/cli/codecmd.zig.
    const code = setup == null and args.len > 1 and std.mem.eql(u8, args[1], "code");
    // A program with the name `tclsh`, `tclsh9.1`, or `tclsh8.6` is
    // `ztcl --tcl LEVEL --allow CAPS --net any --tclsh FILE ARG...`: the
    // Tcl level of the name, and each capability of tclsh. With no file,
    // it is the shell on a terminal, and the commands of stdin otherwise.
    const level: ?[]const u8 = if (setup == null and !code) tclshLevel(args[0]) else null;
    if (level) |v| {
        const file = args.len > 1;
        const list = try arena.alloc([]const u8, args.len + 6 + @intFromBool(file));
        list[0] = args[0];
        list[1] = "--tcl";
        list[2] = v;
        list[3] = "--allow";
        list[4] = tclsh_allow;
        list[5] = "--net";
        list[6] = "any";
        if (file) list[7] = "--tclsh";
        for (args[1..], list[7 + @as(usize, @intFromBool(file)) ..]) |w, *d| d.* = w;
        // Each program of `exec` gets the environment of the `ztcl` program.
        code_env = try envPairs(arena, init.environ_map);
        tclsh_name = true;
        // Tcl gives the name with "/" on Windows too (#1439).
        const exe = try arena.dupe(u8, args[0]);
        if (builtin.os.tag == .windows) std.mem.replaceScalar(u8, exe, '\\', '/');
        tclsh_exe = exe;
        const h = nativeHost(init, list, out, &in_r.interface);
        return runHost(&h, setup);
    }
    const words = try arena.alloc([]const u8, if (code) args.len + 4 else args.len);
    if (code) {
        words[0] = args[0];
        words[1] = "--allow";
        words[2] = codecmd.allowFor(args[2..]);
        words[3] = "--net";
        words[4] = try codecmd.netPolicy(arena, init.environ_map.get("ZTCL_CODE_LLM"));
        if (codecmd.allowFor(args[2..]).ptr == codecmd.allow_claude.ptr)
            words[4] = try std.fmt.allocPrint(arena, "{s},{s}", .{ words[4], codecmd.claude_hosts });
        words[5] = "--code";
        for (args[2..], words[6..]) |w, *d| d.* = w;
        // `ztcl code --help`: the forms, then the commands of `help`.
        if (args.len == 3 and tcl.usage.isHelp(args[2])) {
            try out.writeAll(tcl.usage.code);
            try out.flush();
            words[6] = "help";
        }
        // Each program of `exec` gets the environment of the `ztcl` program.
        code_env = try envPairs(arena, init.environ_map);
    } else for (args, words) |w, *d| d.* = w;
    const h = nativeHost(init, words, out, &in_r.interface);
    return runHost(&h, setup);
}

var native_env: *std.process.Environ.Map = undefined;

fn nativeEnv(name: []const u8) ?[]const u8 {
    return native_env.get(name);
}

fn nativeRead(path: []const u8, a: std.mem.Allocator) anyerror![]u8 {
    return readScript(host_io, path, a);
}

fn nativeExit(code: u8) noreturn {
    // An exit with no deinit of the interpreter leaves no terminal raw.
    if (comptime chan_ok) tcl.chan.resetAll();
    std.process.exit(code);
}

fn nativeNanos() i96 {
    return Io.Clock.awake.now(host_io).toNanoseconds();
}

/// Runs the options and the scripts of `h.args` with the services of `h`.
pub fn runHost(h: *const Host, setup: ?*const fn (*tcl.Interp) anyerror!void) !void {
    host = h;
    const arena = h.arena;
    var args = h.args;
    const out = h.out;
    defer out.flush() catch {};

    // `ztcl debug`: its options, then the options of the `ztcl` program.
    var debug_opts: ?tcl.debug.Options = null;
    if (setup == null and args.len > 1 and std.mem.eql(u8, args[1], "debug")) {
        var opts: tcl.debug.Options = .{};
        var keep: std.ArrayList(usize) = .empty;
        tcl.debug.parseArgs(arena, args[2..], &opts, &keep) catch {
            try out.writeAll(tcl.debug.help);
            out.flush() catch {};
            host.exit(2);
        };
        if (keep.items.len == 0 and !opts.mcp and !opts.dap) {
            try out.writeAll(tcl.debug.help);
            return;
        }
        const rest = try arena.alloc(@TypeOf(args[0]), keep.items.len + 1);
        rest[0] = args[0];
        for (keep.items, 1..) |k, j| rest[j] = args[k + 2];
        args = rest;
        debug_opts = opts;
    }

    var it: tcl.Interp = undefined;
    try it.init(h.gpa);
    mainStack(&it);
    // `clock` and the event loop are on by default, as in tclsh, with the
    // clock of this program: the local zone and the full precision
    // (ztcl#2556). `--deny` turns them off.
    try allowCaps(&it, h, @backingInt(tcl.interp.Capability.clock) | @backingInt(tcl.interp.Capability.event), null);
    it.hosts.env = h.env_pairs;
    soundOutput(&it, h.gpa);
    defer it.deinit();
    defer report(&it);
    it.output = outputOf(h, out);
    it.mem_limit = tcl.envcmd.default_mem;
    // The GPU memory of `--allow gpu` (docs/modules/tensor.md).
    it.gpu_memory_limit = 2 << 30;
    // The program splits a tensor kernel over the CPUs, at most 8 threads.
    // The library keeps 1 (ztcl#2101).
    it.tensor_threads = @intCast(std.math.clamp(std.Thread.getCpuCount() catch 1, 1, 8));
    // The path lives as long as the process, so it is in the arena: in
    // `h.gpa` the leak check at exit found it, and in a sandbox child of
    // Windows with no console the report of the leak raised
    // STATUS_INVALID_HANDLE at the exit.
    it.hosts.vm.image_store = imageStore(h.arena, h.env) catch "";
    // One booted guest of each image waits for `create -image`, unless
    // ZTCL_VM_POOL says another count (0: none).
    it.hosts.vm.pool_size = if (h.env("ZTCL_VM_POOL")) |v| std.fmt.parseInt(u32, v, 10) catch 1 else 1;
    // The guest of `thread::create -isolation vm`: a kernel and an
    // initramfs with this `ztcl` program as /sbin/ztcl (tools/vm-guest/pack-iso.tcl).
    it.hosts.vm.iso_kernel = h.env("ZTCL_VM_ISO_KERNEL") orelse "";
    it.hosts.vm.iso_initrd = h.env("ZTCL_VM_ISO_INITRD") orelse "";
    // The console of each guest of a vm thread to stderr, to find why one
    // does not start.
    it.hosts.vm.iso_debug = if (h.env("ZTCL_VM_ISO_DEBUG")) |v| std.mem.eql(u8, v, "1") else false;
    if (comptime tcl.microvm.runner_fetch) {
        if (h.io != null) {
            it.hosts.vm.fetch = vmFetch;
            it.hosts.vm.fetch_ctx = @ptrCast(@constCast(h));
        }
    }
    // The `ztcl` program starts the child process of an isolated thread.
    if (comptime tcl.isothread.supported) it.iso_runner = std.process.executablePathAlloc(h.io.?, arena) catch null;
    // Tcl 9.1 unless ZTCL_TCL names another release; `--tcl` wins.
    try it.setTclVersion(tcl.interp.TclVersion.host_default);
    if (h.env("ZTCL_TCL")) |v| {
        const ver = tcl.interp.TclVersion.parse(v) orelse {
            try out.print("ZTCL_TCL needs 8.6, 9.0, or 9.1\n", .{});
            out.flush() catch {};
            host.exit(2);
        };
        try it.setTclVersion(ver);
    }
    if (setup) |f| try f(&it);
    if (h.env("ZTCL_JIT")) |v| {
        if (std.mem.eql(u8, v, "off")) it.disableJit();
    }

    var exec_env: std.ArrayList([:0]const u8) = .empty;
    var tclsh = false;
    var cwd: ?[]const u8 = null;
    var root: ?[]const u8 = null;
    var timed = false;
    var keep_going = false;
    var tclsh_mode = false;
    var verbose = false;
    var ran = false;
    var bench_done: std.StringHashMapUnmanaged(void) = .empty;
    var repeat: usize = 1;
    var jit_opts: tcl.jit.Options = .{};
    var i: usize = 1;
    // The words after a script that has arguments are not scripts.
    var stop = false;
    // `--scripts` before the scripts: each word after it is a script,
    // run in order, and ::argv is empty (ztcl#2385).
    var many = false;
    while (i < args.len and !stop) : (i += 1) {
        const arg: []const u8 = args[i];
        // After `--tclsh`, the script and its arguments end the options.
        if (tclsh and !std.mem.eql(u8, arg, "--cwd")) return runTclsh(&it, out, args[i..], root, cwd);
        if (std.mem.eql(u8, arg, "--time")) {
            timed = true;
            continue;
        }
        if (std.mem.eql(u8, arg, "--scripts")) {
            many = true;
            continue;
        }
        if (std.mem.eql(u8, arg, "--keep-going")) {
            keep_going = true;
            continue;
        }
        if (std.mem.eql(u8, arg, "--tclsh-mode")) {
            tclsh_mode = true;
            continue;
        }
        // The test commands of the suite (src/cli/testcmds.zig).
        if (std.mem.eql(u8, arg, "--test-commands")) {
            try testcmds.register(&it);
            continue;
        }
        // The fixed host of the device APIs, for the docs and the tests.
        if (std.mem.eql(u8, arg, "--fake-device")) {
            it.hosts.device = tcl.device_fake.host;
            continue;
        }
        if (std.mem.eql(u8, arg, "--verbose")) {
            verbose = true;
            flush_each = true;
            _ = try it.eval("set tt_verbose 1");
            continue;
        }
        if (std.mem.eql(u8, arg, "--compute") and i + 1 < args.len) {
            i += 1;
            it.compute_limit = try number(u64, out, arg, args[i]);
            max_compute = it.compute_limit;
            continue;
        }
        if (std.mem.eql(u8, arg, "--gc-stress") and i + 1 < args.len) {
            i += 1;
            it.setGcStress(try number(u32, out, arg, args[i]));
            continue;
        }
        if (std.mem.eql(u8, arg, "--gc") and i + 1 < args.len) {
            i += 1;
            if (std.mem.eql(u8, args[i], "off")) {
                it.gc.on = false;
            } else if (std.mem.eql(u8, args[i], "on")) {
                it.gc.on = true;
            } else {
                try out.print("--gc needs on or off\n", .{});
                out.flush() catch {};
                host.exit(2);
            }
            continue;
        }
        if (std.mem.eql(u8, arg, "--tcl") and i + 1 < args.len) {
            i += 1;
            const v = tcl.interp.TclVersion.parse(args[i]) orelse {
                try out.print("--tcl needs 8.6, 9.0, or 9.1\n", .{});
                out.flush() catch {};
                host.exit(2);
            };
            try it.setTclVersion(v);
            continue;
        }
        if (std.mem.eql(u8, arg, "--no-jit")) {
            it.disableJit();
            continue;
        }
        if (std.mem.eql(u8, arg, "--no-inline")) {
            it.no_inline = true;
            continue;
        }
        if (std.mem.eql(u8, arg, "--jit-threshold") and i + 1 < args.len) {
            i += 1;
            jit_opts.threshold = try number(u32, out, arg, args[i]);
            if (it.jit) |s| tcl.jit.setOptions(s, jit_opts);
            continue;
        }
        if (std.mem.eql(u8, arg, "--spec-dump") and i + 1 < args.len) {
            i += 1;
            spec_dir = args[i];
            tcl.vm.compile_hook = specDump;
            continue;
        }
        if (std.mem.eql(u8, arg, "--jit-dump") and i + 1 < args.len) {
            i += 1;
            dump_dir = args[i];
            jit_opts.on_code = dumpCode;
            if (it.jit) |s| tcl.jit.setOptions(s, jit_opts);
            continue;
        }
        if (std.mem.eql(u8, arg, "--jit-stress") and i + 1 < args.len) {
            i += 1;
            jit_opts.stress = try number(u32, out, arg, args[i]);
            if (it.jit) |s| tcl.jit.setOptions(s, jit_opts);
            continue;
        }
        if (std.mem.eql(u8, arg, "--no-jit-tier2")) {
            jit_opts.tier2 = false;
            if (it.jit) |s| tcl.jit.setOptions(s, jit_opts);
            continue;
        }
        if (std.mem.eql(u8, arg, "--jit-tier2-count") and i + 1 < args.len) {
            i += 1;
            jit_opts.tier2_count = try number(u32, out, arg, args[i]);
            if (it.jit) |s| tcl.jit.setOptions(s, jit_opts);
            continue;
        }
        if (std.mem.eql(u8, arg, "--jit-stress-alloc") and i + 1 < args.len) {
            i += 1;
            jit_opts.fail_from = try number(u32, out, arg, args[i]);
            if (it.jit) |s| tcl.jit.setOptions(s, jit_opts);
            continue;
        }
        if (std.mem.eql(u8, arg, "--jit-aot-check")) {
            jit_opts.on_code = aotCheck;
            aot_on = true;
            jit_opts.on_code_ctx = &it;
            if (it.jit) |s| tcl.jit.setOptions(s, jit_opts);
            continue;
        }
        if (std.mem.eql(u8, arg, "--jit-layout")) {
            // The layout record of this runtime in hex, for `ztcl build
            // --aot` (src/jit/aot.zig).
            const lay = tcl.jit.parts.layout;
            const l = lay.probe() orelse host.exit(1);
            const hex = std.fmt.bytesToHex(lay.encode(l), .lower);
            try out.print("{s}\n", .{&hex});
            out.flush() catch {};
            host.exit(0);
        }
        if (std.mem.eql(u8, arg, "--jit-stats")) {
            jit_stats = true;
            continue;
        }
        if (std.mem.eql(u8, arg, "--report")) {
            report_on = true;
            continue;
        }
        if (std.mem.eql(u8, arg, "--observe") or std.mem.startsWith(u8, arg, "--observe=")) {
            if (comptime !tcl.observe.supported) {
                try out.print("ztcl: --observe is not in this build\n", .{});
                out.flush() catch {};
                host.exit(2);
            }
            observe_flag = if (arg.len > "--observe=".len) arg["--observe=".len..] else "";
            continue;
        }
        if (std.mem.eql(u8, arg, "--tclsh")) {
            tclsh = true;
            continue;
        }
        if (std.mem.eql(u8, arg, "--library") and i + 1 < args.len) {
            i += 1;
            try it.setVar("::tcl_library", .{ .str = args[i] });
            // As init.tcl of Tcl, the library folder and its parent are
            // in auto_path, after its earlier value, so `package require`
            // finds a package in a folder of them.
            try @import("libpath.zig").addLibraryPath(&it, args[i]);
            continue;
        }
        if (std.mem.eql(u8, arg, "--cwd") and i + 1 < args.len) {
            i += 1;
            cwd = args[i];
            continue;
        }
        if (std.mem.eql(u8, arg, "--net") and i + 1 < args.len) {
            i += 1;
            it.hosts.net = (try tcl.sock.parsePolicy(arena, args[i])) orelse {
                try out.print("bad network policy \"{s}\"\n", .{args[i]});
                out.flush() catch {};
                host.exit(2);
            };
            continue;
        }
        // A test of the sandbox of Windows (`isolate_windows_tests.zig`)
        // runs a script in the sandbox, after the handle of the
        // transport. The `ztcl` program skips the handle there.
        if (std.mem.eql(u8, arg, "--iso-handle") and i + 1 < args.len) {
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, arg, "--exe-name") and i + 1 < args.len) {
            i += 1;
            it.exe_name = args[i];
            continue;
        }
        if (std.mem.eql(u8, arg, "--seed") and i + 1 < args.len) {
            i += 1;
            const n = std.fmt.parseInt(i64, args[i], 10) catch {
                try out.print("bad --seed \"{s}\": must be an integer\n", .{args[i]});
                out.flush() catch {};
                host.exit(2);
            };
            tcl.expr.setSeed(&it, @bitCast(n));
            continue;
        }
        if (std.mem.eql(u8, arg, "--root") and i + 1 < args.len) {
            i += 1;
            root = args[i];
            tcl.fsroot.setRoot(&it, args[i]) catch {
                try out.print("cannot open the root folder \"{s}\"\n", .{args[i]});
                out.flush() catch {};
                host.exit(2);
            };
            if (root_posix) tcl.fsroot.setWindowsPaths(&it, false);
            continue;
        }
        // On Windows a root has the path rules of Windows, and `posix`
        // gives it the paths of POSIX, as on the other systems.
        if (std.mem.eql(u8, arg, "--root-paths") and i + 1 < args.len) {
            i += 1;
            if (std.mem.eql(u8, args[i], "posix")) {
                root_posix = true;
            } else if (!std.mem.eql(u8, args[i], "windows")) {
                try out.print("bad --root-paths \"{s}\": must be windows or posix\n", .{args[i]});
                out.flush() catch {};
                host.exit(2);
            }
            if (!it.fs.host) tcl.fsroot.setWindowsPaths(&it, !root_posix);
            continue;
        }
        // `--read-only` and `--write` add to one list of host folders.
        // Each flag sets the whole list again.
        const ro_flag = std.mem.eql(u8, arg, "--read-only");
        if ((ro_flag or std.mem.eql(u8, arg, "--write")) and i + 1 < args.len) {
            i += 1;
            var it_dirs = std.mem.tokenizeScalar(u8, args[i], ',');
            while (it_dirs.next()) |d| try (if (ro_flag) &ro_dirs else &rw_dirs).append(arena, d);
            tcl.fsroot.setFolders(&it, ro_dirs.items, rw_dirs.items) catch {
                try out.print("cannot open the {s} folders \"{s}\": each must be an absolute path of a folder, on Linux or macOS, and no read-only folder can be in a writable folder\n", .{ if (ro_flag) "read-only" else "writable", args[i] });
                out.flush() catch {};
                host.exit(2);
            };
            continue;
        }
        if (std.mem.eql(u8, arg, "--allow") and i + 1 < args.len) {
            i += 1;
            const bits = tcl.interp.Capability.parse(args[i]) orelse {
                try out.print("unknown capability in \"{s}\"\n", .{args[i]});
                out.flush() catch {};
                host.exit(2);
            };
            try allowCaps(&it, h, bits, root);
            continue;
        }
        // `--deny LIST` turns off capabilities, such as `clock`, which is
        // on by default (ztcl#2556). It wins over each `--allow`.
        if (std.mem.eql(u8, arg, "--deny") and i + 1 < args.len) {
            i += 1;
            const bits = tcl.interp.Capability.parse(args[i]) orelse {
                try out.print("unknown capability in \"{s}\"\n", .{args[i]});
                out.flush() catch {};
                host.exit(2);
            };
            denied |= bits;
            try it.deny(bits);
            continue;
        }
        if (std.mem.eql(u8, arg, "--dde-allow") and i + 1 < args.len) {
            i += 1;
            var list: std.ArrayList([]const u8) = .empty;
            var iter = std.mem.tokenizeScalar(u8, args[i], ',');
            while (iter.next()) |w| try list.append(arena, w);
            it.hosts.dde_allow = list.items;
            continue;
        }
        if (std.mem.eql(u8, arg, "--dde-strict")) {
            it.dde_strict = true;
            continue;
        }
        if (std.mem.eql(u8, arg, "--registry-allow") and i + 1 < args.len) {
            i += 1;
            var list: std.ArrayList([]const u8) = .empty;
            var iter = std.mem.tokenizeScalar(u8, args[i], ',');
            while (iter.next()) |w| try list.append(arena, w);
            it.hosts.registry_allow = list.items;
            continue;
        }
        if ((std.mem.eql(u8, arg, "--keychain-allow") or std.mem.eql(u8, arg, "--defaults-allow")) and i + 1 < args.len) {
            i += 1;
            var list: std.ArrayList([]const u8) = .empty;
            var parts = std.mem.tokenizeScalar(u8, args[i], ',');
            while (parts.next()) |part| try list.append(arena, part);
            if (arg[2] == 'k') it.hosts.keychain_allow = list.items else it.hosts.defaults_allow = list.items;
            continue;
        }
        if (std.mem.eql(u8, arg, "--services-allow") and i + 1 < args.len) {
            i += 1;
            var list: std.ArrayList([]const u8) = .empty;
            var parts = std.mem.tokenizeScalar(u8, args[i], ',');
            while (parts.next()) |part| try list.append(arena, part);
            it.hosts.services_allow = list.items;
            continue;
        }
        if (std.mem.eql(u8, arg, "--credential-allow") and i + 1 < args.len) {
            i += 1;
            var list: std.ArrayList([]const u8) = .empty;
            var parts = std.mem.tokenizeScalar(u8, args[i], ',');
            while (parts.next()) |part| try list.append(arena, part);
            it.hosts.credential_allow = list.items;
            continue;
        }
        if (std.mem.eql(u8, arg, "--exec-timeout") and i + 1 < args.len) {
            i += 1;
            if (comptime exec_ok) it.hosts.exec.timeout_ms = try number(u32, out, arg, args[i]);
            continue;
        }
        if (std.mem.eql(u8, arg, "--exec-env") and i + 1 < args.len) {
            i += 1;
            if (comptime exec_ok) {
                try exec_env.append(arena, try arena.dupeSentinel(u8, args[i], 0));
                it.hosts.exec.env = exec_env.items;
            }
            continue;
        }
        if (std.mem.eql(u8, arg, "--exec-allow-root") and i + 1 < args.len) {
            i += 1;
            if (comptime exec_ok) {
                var list: std.ArrayList([]const u8) = .empty;
                var iter = std.mem.tokenizeScalar(u8, args[i], ',');
                while (iter.next()) |w| try list.append(arena, w);
                it.hosts.exec.allow_root = list.items;
            }
            continue;
        }
        if (std.mem.eql(u8, arg, "--exec-allow") and i + 1 < args.len) {
            i += 1;
            if (comptime exec_ok) {
                var list: std.ArrayList([]const u8) = .empty;
                var iter = std.mem.tokenizeScalar(u8, args[i], ',');
                while (iter.next()) |w| try list.append(arena, w);
                it.hosts.exec.allow = list.items;
            }
            continue;
        }
        if (tcl.limitflags.isFlag(arg) and i + 1 < args.len) {
            i += 1;
            var lim = it.thread_limits;
            tcl.limitflags.parse(&lim, arg, args[i]) catch try badNumber(out, arg, args[i]);
            tcl.thread.setLimits(&it, lim);
            continue;
        }
        if (std.mem.eql(u8, arg, "--code")) {
            if (comptime exec_ok) it.hosts.exec.env = code_env;
            const rc = try codecmd.run(&it, out, h.in, args[i + 1 ..]);
            out.flush() catch {};
            host.exit(rc);
        }
        if (std.mem.eql(u8, arg, "--repeat") and i + 1 < args.len) {
            i += 1;
            repeat = try number(usize, out, arg, args[i]);
            continue;
        }
        if (std.mem.eql(u8, arg, "--mem") and i + 1 < args.len) {
            i += 1;
            it.mem_limit = try number(usize, out, arg, args[i]);
            continue;
        }
        if (std.mem.eql(u8, arg, "--gpu-memory") and i + 1 < args.len) {
            i += 1;
            it.gpu_memory_limit = try number(usize, out, arg, args[i]);
            continue;
        }
        if (std.mem.eql(u8, arg, "--tensor-threads") and i + 1 < args.len) {
            i += 1;
            it.tensor_threads = @max(1, try number(u32, out, arg, args[i]));
            continue;
        }
        // A word that starts with `--` here is no flag of the `ztcl` program. It
        // is no script: the `ztcl` program does not open a file of that name.
        if (tcl.usage.isHelp(arg)) {
            try out.writeAll(tcl.usage.main);
            return;
        }
        if (std.mem.startsWith(u8, arg, "--")) {
            if (tcl.usage.takesValue(arg)) {
                try out.print("ztcl: {s} needs a value\n", .{arg});
            } else {
                try out.print("ztcl: unknown flag {s}\n{s}", .{ arg, tcl.usage.main });
            }
            out.flush() catch {};
            host.exit(2);
        }
        // The first script gets ::argv, ::argc, and ::argv0, as in
        // tclsh (scriptArgv).
        if (!ran) {
            if (tclsh_mode) tclshMode(&it);
            // The start folder in the root, as runTclsh has it: the
            // suite runs each file in the folder /tests of its root.
            if (root != null and cwd != null and std.mem.startsWith(u8, cwd.?, root.?)) {
                it.fs.cwd = std.mem.trim(u8, cwd.?[root.?.len..], "/");
            }
            const words = tcl.usage.scriptArgv(args[i + 1 ..], many);
            var list: std.ArrayList(tcl.Value) = .empty;
            for (words) |w| try list.append(arena, .{ .str = w });
            try it.setVar("argv", try tcl.value.wrapList(it.alloc(), list.items));
            try it.setVar("argc", .{ .int = @intCast(list.items.len) });
            try it.setVar("argv0", .{ .str = arg });
            try it.setVar("tcl_interactive", .{ .int = 0 });
            stop = !many;
        }
        ran = true;
        const text = h.read(arg, arena) catch |e| {
            try out.print("{s}: {s}\n", .{ arg, @errorName(e) });
            out.flush() catch {};
            host.exit(2);
        };
        // The capability lines of the script, before any code of it runs.
        try grantLines(&it, h, out, arena, arg, text, &root);
        it.err.line = 0;
        it.script_name = arg;
        try startObserve(&it, h, arena, arg);
        if (debug_opts) |d| if (d.dap) return serveDap(&it, h, out, arg, text);
        if (debug_opts) |d| if (!d.mcp) host.exit(try runDebug(&it, out, arena, text, d));
        if (keep_going) {
            // Run each command of the file; an error does not stop the file.
            const script = it.compile(text) catch {
                try out.print("{s}:{d}: {s}\n", .{ arg, it.err.line, it.str(it.result) catch "" });
                continue;
            };
            var errors: usize = 0;
            // The script is only in this frame. After `enterHost`, the
            // collector scans the frame.
            it.enterHost();
            defer it.leaveHost();
            const level = try it.enterFileLevel(script);
            defer it.leaveLevel(level);
            // evalCmd is no evalTop: set the number form of the release here.
            tcl.value.octal_zero = !it.tcl9();
            tcl.value.list_join_halves = it.tcl == .v8_6;
            for (script.cmds) |*c| {
                _ = it.evalCmd(c) catch |e| {
                    if (e == error.TclReturn) break;
                    if (e == error.OutOfMemory) return e;
                    errors += 1;
                    try it.finishError();
                    if (verbose) try out.print("{s}:{d}: {s}\n", .{ arg, c.line, it.str(it.result) catch "" });
                    it.err.line = 0;
                };
            }
            if (errors > 0) try out.print("{s}: {d} commands failed outside the tests\n", .{ arg, errors });
            continue;
        }
        var best: i96 = std.math.maxInt(i96);
        for (0..@max(repeat, 1)) |_| {
            const start = h.nanos();
            _ = it.evalFile(text) catch |e| {
                // The exit below runs no deinit, which gives the terminal
                // its input mode back in the other cases.
                if (comptime chan_ok) tcl.chan.resetTerminals(&it);
                const msg = if (e == error.TclError) it.str(it.result) catch "out of memory" else @errorName(e);
                try out.print("{s}:{d}: {s}\n", .{ arg, fileLine(&it, e), msg });
                // A command of a capability that is off: the flag that
                // turns it on (caphint.zig).
                if (e == error.TclError) if (tcl.caphint.hint(arena, h.gpa, msg) catch null) |line| {
                    try out.print("{s}\n", .{line});
                };
                if (e == error.TclError) if (tcl.caphint.packageHint(arena, msg, it.capabilities) catch null) |line| {
                    try out.print("{s}\n", .{line});
                };
                out.flush() catch {};
                if (e == error.TclError) traceOut(&it, arg, msg);
                if (e == error.TclError) if (tcl.pkg.hintTk(msg)) |hint| {
                    try out.print("hint: {s}\n", .{hint});
                    out.flush() catch {};
                };
                if (e == error.TclError and !it.tcl9()) {
                    if (tcl.tcl9.hint86(arena, msg) catch null) |hint| {
                        try out.print("hint: {s}\n", .{hint});
                        out.flush() catch {};
                    }
                }
                report(&it);
                host.exit(1);
            };
            best = @min(best, h.nanos() - start);
        }
        if (timed) try out.print("{s}: {d:.1} ms\n", .{ arg, @as(f64, @floatFromInt(best)) / 1e6 });
        if (bench) |b| benchFile(&it, h, out, arena, b, &bench_done) catch |e| {
            const msg = if (e == error.TclError) it.str(it.result) catch "out of memory" else @errorName(e);
            try out.print("ztcl bench: {s}: {s}\n", .{ arg, msg });
            out.flush() catch {};
            host.exit(1);
        };
    }
    if (bench) |b| try benchEnd(h, out, arena, b);
    if (ran) return;
    if (debug_opts) |d| if (d.dap) return serveDap(&it, h, out, null, "");
    if (debug_opts) |d| if (d.mcp) {
        var server: tcl.debugmcp.Server = .{ .it = &it, .gpa = h.gpa, .read = mcpRead };
        defer server.captured.deinit(h.gpa);
        return tcl.debugmcp.serve(&server, h.in, out);
    };
    if (tclsh) return runTclsh(&it, out, &.{}, root, cwd);

    // A name of tclsh with no file: the state of tclsh for the shell.
    if (tclsh_name) try tclshSetup(&it);

    // The interactive shell, when stdin and stdout are a terminal.
    const env = h.env;
    if (shell_ok and shell.term.interactive(h.io.?, env("TERM"))) {
        try out.flush();
        // The output of `puts` shows at once, before the next prompt.
        flush_each = true;
        var sh = shell.shell.Shell.init(std.heap.smp_allocator, &it, .{
            .io = h.io.?,
            .home = env("HOME") orelse env("USERPROFILE"),
            .no_color = env("NO_COLOR") != null,
            .depth = shellDepth(env),
            .light = shellLight(env("COLORFGBG")),
            .editor_cmd = env("VISUAL") orelse env("EDITOR"),
        });
        defer sh.deinit();
        if (sh.loop()) |_| return else |e| if (e != error.NoTerminal) return e;
    }

    // A name of tclsh with no file and no terminal reads the commands of
    // stdin, as tclsh does.
    if (tclsh_name) return runTclsh(&it, out, &.{}, root, cwd);

    // The command line: one command for each line of stdin.
    const in = h.in;
    while (true) {
        try out.writeAll("% ");
        try out.flush();
        const line = in.takeDelimiterExclusive('\n') catch break;
        _ = in.take(1) catch {};
        it.err.line = 0;
        if (it.eval(line)) |v| {
            const s = try it.str(v);
            if (s.len > 0) try out.print("{s}\n", .{s});
        } else |e| {
            const msg = if (e == error.TclError) it.str(it.result) catch "out of memory" else @errorName(e);
            try out.print("error: {s}\n", .{msg});
        }
    }
}

/// The message of `ztcl top` for an error of the client.
fn topWhy(e: anyerror) []const u8 {
    return switch (e) {
        error.NoService => "no observe service: start the program with --observe",
        error.BadToken => "the service refused the token",
        error.Unsafe => "the folder of the address or the service belongs to another user",
        error.Protocol => "the service gave no valid snapshot",
        else => "the service gave no snapshot",
    };
}

/// Turns on the capabilities of `bits`, as `--allow` does: the hosts of
/// the clock and the event loop, the channels of stdio with `channels`,
/// and the files of the host with `file` or `channels` unless a root
/// folder came first.
fn allowCaps(it: *tcl.Interp, h: *const Host, asked: u64, root: ?[]const u8) !void {
    const bits = asked & ~denied;
    it.hosts.clock = h.clock;
    it.hosts.event = h.event;
    it.hosts.random = h.random;
    // A write to a closed pipe or socket is an error of the script. It
    // must not end the `ztcl` program.
    if (comptime chan_ok) tcl.sys.ignorePipeSignal();
    try it.allow(bits);
    // The channels capability gives stdin, stdout, and stderr, as in
    // tclsh.
    if (comptime chan_ok) {
        if (bits & @backingInt(tcl.interp.Capability.channels) != 0 and it.chans.table.get("stdin") == null) try tcl.chan.useStdio(it);
    }
    // The files of the host, as in tclsh, unless --root came first. A
    // --root after this turns the jail on.
    const fs_bits = @backingInt(tcl.interp.Capability.file) | @backingInt(tcl.interp.Capability.channels);
    if (root == null and bits & fs_bits != 0 and !it.fs.host and it.fs.ro.len == 0) tcl.fsroot.setHost(it) catch {};
    if (it.fs.host) hostInfo(it, h);
}

/// Host mode gives the real path of the `ztcl` program and the real values of
/// `tcl_platform`, as tclsh does (#1692). A tclsh name did it already.
/// The sandboxed default keeps the fixed values.
fn hostInfo(it: *tcl.Interp, h: *const Host) void {
    if (tclsh_name) return;
    if (it.exe_name.len == 0) {
        if (h.io) |io| if (std.process.executablePathAlloc(io, it.alloc())) |p| {
            it.exe_name = p;
        } else |_| {};
    }
    const user = if (h.env("USER")) |u| u else h.env("USERNAME") orelse "";
    tcl.hostplatform.set(it, user) catch {};
}

/// The question of the consent of the user (`consent.zig`) on the
/// terminal of the host, with the store of the answers in the home folder
/// of the user.
fn asker(h: *const Host, io: Io, out: *Io.Writer, a: std.mem.Allocator) tcl.consent.Asker {
    return .{ .io = io, .a = a, .in = h.in, .out = out, .home = h.env("HOME") orelse h.env("USERPROFILE") };
}

/// Ends the `ztcl` program when the question does not give the run.
fn mustRun(h: *const Host, o: tcl.consent.Outcome) void {
    if (o != .run) h.exit(o.status());
}

/// The capability lines of the script `path` (`scriptallow.zig`,
/// ztcl#1127): the capabilities and the root folder that it requests and
/// that the command line has not given. A stored answer "always" for this
/// file, its text, and its confinement gives them. Else the `ztcl` program puts
/// the question on the terminal (stdin and stderr), and with no terminal
/// it stops with the flags that give them. A script cannot give itself a
/// capability: the question comes before any code of it runs, and the
/// keys typed before the question are dropped.
fn grantLines(it: *tcl.Interp, h: *const Host, out: *Io.Writer, a: std.mem.Allocator, path: []const u8, text: []const u8, root: *?[]const u8) !void {
    if (comptime !chan_ok) return;
    if (!h.script_lines) return;
    const io = h.io orelse return;
    const sa = tcl.scriptallow;
    const req = switch (try sa.parse(a, text)) {
        .ok => |r| r,
        .err => |e| {
            var w: Io.Writer.Allocating = .init(a);
            try sa.clean(&w.writer, path);
            try out.print("{s}:{d}: {s}\n", .{ w.written(), e.line, e.msg });
            out.flush() catch {};
            host.exit(2);
        },
    };
    const need = req.allow & ~it.capabilities;
    const real = Io.Dir.cwd().realPathFileAlloc(io, path, a) catch path;
    const script_dir = std.fs.path.dirname(real) orelse real;
    // The root of the script is relative to the folder of the script. A
    // --root of the command line is the answer in advance.
    var want_root: ?[]const u8 = null;
    if (req.root) |r| if (root.* == null) {
        const joined = if (std.fs.path.isAbsolute(r)) r else try std.fs.path.join(a, &.{ std.fs.path.dirname(path) orelse ".", r });
        want_root = Io.Dir.cwd().realPathFileAlloc(io, joined, a) catch {
            var w: Io.Writer.Allocating = .init(a);
            try sa.clean(&w.writer, path);
            try w.writer.writeAll(": the folder \"");
            try sa.clean(&w.writer, r);
            try w.writer.writeAll("\" of the line #: root does not exist\n");
            try out.writeAll(w.written());
            out.flush() catch {};
            host.exit(2);
        };
    };
    if (need == 0 and want_root == null) return;

    // The files of the run: the root folder of the command line or of
    // the script, or each file of the user. A root above or beside the
    // folder of the script gets a warning, and the top of a disk or the
    // home folder, or a folder above it, counts as the files of the user.
    // A --root of the command line counts by its real path: the same
    // words from another folder are other files.
    const cli_root: ?[]const u8 = if (root.*) |r| Io.Dir.cwd().realPathFileAlloc(io, r, a) catch r else null;
    const eff_root = cli_root orelse want_root;
    var files: tcl.scriptallow.Files = .{ .root = want_root };
    if (eff_root) |r| {
        files.root_outside = !under(r, script_dir);
        const home = h.env("HOME") orelse h.env("USERPROFILE");
        const home_real = if (home) |hm| Io.Dir.cwd().realPathFileAlloc(io, hm, a) catch hm else null;
        files.host_files = std.fs.path.dirname(r) == null or (if (home_real) |hm| under(hm, r) else false);
    } else files.host_files = true;
    const confine = sa.confinement(if (files.host_files) null else eff_root);
    mustRun(h, try tcl.consent.ask(asker(h, io, out, a), .{ .shown = path, .key = sa.hash(real, text), .need = need, .want_root = want_root, .files = files, .confine = confine }));
    try grantNow(it, h, need, root, want_root);
}

/// Turns on the capabilities `need` and the root folder of the script.
fn grantNow(it: *tcl.Interp, h: *const Host, need: u64, root: *?[]const u8, want_root: ?[]const u8) !void {
    if (need != 0) try allowCaps(it, h, need, root.* orelse want_root);
    if (want_root) |r| {
        tcl.fsroot.setRoot(it, r) catch {
            _ = tcl.sys.write(2, "cannot open the root folder of the line #: root\n");
            host.exit(2);
        };
        if (root_posix) tcl.fsroot.setWindowsPaths(it, false);
        root.* = r;
    }
}

/// True when the folder `inner` is `outer` or a folder below it.
fn under(inner: []const u8, outer: []const u8) bool {
    const o = std.mem.trimEnd(u8, outer, "/\\");
    if (!std.mem.startsWith(u8, inner, o)) return false;
    return inner.len == o.len or inner[o.len] == '/' or inner[o.len] == '\\';
}

/// The folder of the store of signed guest images (`ztcl::vm image`):
/// ZTCL_VM_IMAGES, or the data folder of the user.
fn imageStore(a: std.mem.Allocator, env: anytype) ![]const u8 {
    if (env("ZTCL_VM_IMAGES")) |p| return p;
    if (builtin.os.tag == .windows) {
        const local = env("LOCALAPPDATA") orelse return "";
        return std.fmt.allocPrint(a, "{s}\\ztcl\\vm-images", .{local});
    }
    const home = env("HOME") orelse return "";
    if (builtin.os.tag == .macos) return std.fmt.allocPrint(a, "{s}/Library/Application Support/ztcl/vm-images", .{home});
    if (env("XDG_DATA_HOME")) |x| return std.fmt.allocPrint(a, "{s}/ztcl/vm-images", .{x});
    return std.fmt.allocPrint(a, "{s}/.local/share/ztcl/vm-images", .{home});
}

/// The download of `ztcl::vm image fetch`: std.http with its TLS (until
/// the TLS of src/tls), into the open file `fd`.
/// The color depth of the terminal of the shell: 24 bits with
/// COLORTERM truecolor or 24bit, in Windows Terminal, and on a Windows
/// console (ConPTY has it since Windows 10 1703); 256 with a TERM of
/// 256 colors; else 16.
fn shellDepth(env: anytype) tcl.shell.render.Depth {
    if (env("COLORTERM")) |c| if (std.mem.eql(u8, c, "truecolor") or std.mem.eql(u8, c, "24bit")) return .truecolor;
    if (env("WT_SESSION") != null or builtin.os.tag == .windows) return .truecolor;
    if (env("TERM")) |t| if (std.mem.indexOf(u8, t, "256color") != null) return .c256;
    return .c16;
}

/// True when COLORFGBG names a light background: its last field is the
/// color of the background, and 7 or 9 to 15 are light.
fn shellLight(v: ?[]const u8) bool {
    const s = v orelse return false;
    const last = s[(std.mem.lastIndexOfScalar(u8, s, ';') orelse return false) + 1 ..];
    const n = std.fmt.parseInt(u8, last, 10) catch return false;
    return n == 7 or (n >= 9 and n <= 15);
}

fn vmFetch(ctx: ?*anyopaque, url: []const u8, fd: i32, max: u64) tcl.microvm.FetchError!void {
    const h: *const Host = @ptrCast(@alignCast(ctx.?));
    const io = h.io orelse return error.Network;
    var client: std.http.Client = .{ .allocator = h.gpa, .io = io };
    defer client.deinit();
    var buf: [65536]u8 = undefined;
    // A descriptor of ztcl on Windows is the value of its handle.
    const handle = if (builtin.os.tag == .windows) @as(std.os.windows.HANDLE, @ptrFromInt(@as(usize, @intCast(fd)))) else fd;
    const file: std.Io.File = .{ .handle = handle, .flags = .{ .nonblocking = false } };
    var w = file.writerStreaming(io, &buf);
    const uri = std.Uri.parse(url) catch return error.Network;
    var req = client.request(.GET, uri, .{ .redirect_behavior = @fromBackingInt(3), .headers = .{ .accept_encoding = .omit } }) catch return error.Network;
    defer req.deinit();
    req.sendBodiless() catch return error.Network;
    var redirect: [8192]u8 = undefined;
    var response = req.receiveHead(&redirect) catch return error.Network;
    if (response.head.status != .ok) return error.Status;
    if (response.head.content_encoding != .identity) return error.Network;
    // The body in parts, at most `max` bytes.
    var transfer: [64]u8 = undefined;
    const r = response.reader(&transfer);
    var left: u64 = max + 1;
    while (true) {
        const n = r.stream(&w.interface, .limited(left)) catch |e| switch (e) {
            error.EndOfStream => break,
            error.ReadFailed => return error.Network,
            error.WriteFailed => return error.Io,
        };
        left -= n;
        if (left == 0) return error.TooLarge;
    }
    w.interface.flush() catch return error.Io;
}
