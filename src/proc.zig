//! The optional `exec` command, `pid`, and command pipelines
//! (capability `exec`).
//!
//! WARNING: a process is outside the root folder of `file` and outside
//! each limit of the interpreter. A script with `exec` has the full
//! power of the user that runs the embedder. This capability is not
//! sandboxed.
//!
//! `exec` runs each program directly from its argument list. It uses no
//! shell. The words follow the rules of Tcl: `|` and `|&` separate the
//! programs of a pipeline, and the `<`, `<<`, `<@`, `>`, `>>`, `2>`,
//! `>&`, `>@`, `2>@`, and `2>@1` forms redirect. A last word `&` runs
//! the pipeline in the background.
//!
//! The embedder sets `Interp.hosts.exec`:
//! - `allow` is a list of host programs. With a list, each other
//!   program is an error before any process starts.
//! - `allow_root` is a list of files below the root folder that a
//!   script can run.
//! - `timeout_ms` is the longest run time of a pipeline. At the end of
//!   that time each process of the pipeline tree gets SIGKILL.
//! - `env` is the whole environment of each program.
//!
//! `resolve` changes the first word of each program to one full host
//! path before any process starts. A bare name goes through the `PATH`
//! of `env`, and each entry of that `PATH` must be a full path. Each
//! symlink, `.`, and `..` of the path is resolved. The allowlist check
//! compares that path, and the child runs only that path. A file below
//! the root folder runs only when `allow_root` names it.
//!
//! Each pipeline is one process tree. On Linux the tree is a cgroup
//! below the cgroup of the embedder when the embedder can make one.
//! Each child joins it before `execve`, so each descendant is in it,
//! also after `setsid` or a double fork. The kill writes `cgroup.kill`.
//! With no cgroup, the kill stops the process group and each process
//! that a scan of /proc finds below the pipeline, and then kills them.
//! `abandonAll` kills each tree that still runs when the interpreter
//! ends, except a pipeline of `&` with `keep_background`, which leaves
//! its cgroup and runs on, as in tclsh.
//!
//! The error output and the text of `<<` use an anonymous memory file,
//! so the parent waits on one descriptor only. macOS has no memory file,
//! so it uses a temporary file with its name removed at once.
//!
//! Linux starts each program with fork and execve. macOS uses posix_spawn
//! with POSIX_SPAWN_CLOEXEC_DEFAULT, so a program gets descriptors 0, 1,
//! and 2 and no other, and with POSIX_SPAWN_SETPGROUP for the group.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const chan = @import("chan.zig");
const common = @import("proc_common.zig");
const enc = @import("enc.zig");
const fsroot = @import("fsroot.zig");
const sys = @import("sys.zig");
const Value = value.Value;
const Interp = interp.Interp;
const Cmd = interp.Cmd;
const Error = interp.Error;
const linux = sys.os;

const builtin = @import("builtin");
const on_mac = builtin.os.tag == .macos;
pub const supported = builtin.os.tag == .linux or on_mac;

pub const Host = struct {
    /// The host programs that a script can run. An entry with no `/` is
    /// a bare name: the word of the script must be that name, and the
    /// program is the first match in the `PATH` of `env`. An entry with
    /// a `/` is a full host path. It matches each word that resolves to
    /// the same file. Null allows each host program. No entry matches a
    /// file below the root folder.
    allow: ?[]const []const u8 = null,
    /// The files below the root folder that a script can run, as full
    /// paths of the script, for example `/tool`. A script with `file`
    /// can write these files, so each entry lets the script run its own
    /// code.
    allow_root: []const []const u8 = &.{},
    /// The longest run time of a pipeline in milliseconds. 0 is no limit.
    timeout_ms: u32 = 0,
    /// The environment of each program: `NAME=value` strings.
    env: []const [:0]const u8 = &.{},
    /// A program path such as `./configure` runs from the current folder,
    /// as in tclsh. Only a runner with a tclsh name turns it on, and it
    /// counts only in host mode with no allowlist: a sandbox still
    /// refuses each relative path.
    relative: bool = false,
    /// A pipeline of `&` keeps running when the interpreter ends, as in
    /// tclsh (exec.test 11.5). The `ztcl` program turns it on when it acts
    /// as tclsh; else `abandonAll` kills it.
    keep_background: bool = false,
};

pub const State = struct {
    /// The trees of the pipelines that can still have a process.
    groups: std.ArrayList(Group) = .empty,
    /// The start of a pipeline in a guest of `ztcl::vm` (`-vm`), which
    /// `microvm.zig` sets when the interpreter has the `vm` capability.
    remote: ?RemoteFn = null,
    /// The start of a pipeline in a new guest (`-isolation vm`): the
    /// options of `ztcl::vm create`, then the pipeline.
    fresh: ?FreshFn = null,
    /// The start of a program on a PTY in a new guest (`ztcl::pty spawn
    /// -isolation vm`): the options of `ztcl::vm create`, then the program.
    pty_fresh: ?PtyFreshFn = null,
    /// The pipelines of `-vm` in the background that can still run.
    jobs: std.ArrayList(Job) = .empty,
    /// The processes of `exec ... &` for `tcl::process`.
    procs: std.ArrayList(ProcRec) = .empty,
    /// `tcl::process autopurge`: `exec` drops the ended processes.
    autopurge: bool = true,
    /// The ended processes that `purge` dropped, for `ztcl::process wait`:
    /// a ring of the last `ended_max`.
    ended: std.ArrayList(ProcRec) = .empty,
    ended_at: usize = 0,
};

/// The most records of `State.ended`.
pub const ended_max = 256;

/// A process of `tcl::process`: the wait status (`wait4`) once it ended,
/// and its peak resident set in bytes.
/// On Windows the status is the exit code, and `handle` is a copy of the
/// handle of the process, so the code stays after its tree closes.
pub const ProcRec = struct { pid: i32, status: ?u32 = null, handle: ?*anyopaque = null, peak: u64 = 0, gone: bool = false };

/// The host side of `tcl::process`: `wait4` here, the process handles
/// of `proc_windows.zig` on Windows.
const process_ops = if (@import("builtin").os.tag == .windows) @import("proc_windows.zig").process_ops else struct {
    fn now(r: *ProcRec) Reaped {
        return reapNow(r.pid, &r.peak);
    }
    fn wait(it: *Interp, r: *ProcRec) Error!?Reaped {
        return waitStatus(it, r, null);
    }
    fn waitUntil(it: *Interp, r: *ProcRec, end: ?i64) Error!?Reaped {
        return waitStatus(it, r, end);
    }
    fn ended(r: *ProcRec) ?u32 {
        const st = waitUse(r.pid, false, &r.peak) orelse return null;
        r.gone = r.peak == no_child;
        return st;
    }
    fn clock() i64 {
        return nowMs();
    }
    fn status(it: *Interp, pid: i32, st: u32) Error!Value {
        return statusValue(it, pid, st);
    }
    fn release(_: *ProcRec) void {}
};

fn recordStatus(it: *Interp, pid: i32, status: u32, peak: u64) void {
    for (it.execs.procs.items) |*r| {
        if (r.pid == pid and r.status == null) {
            r.status = status;
            r.peak = peak;
            r.gone = peak == no_child;
        }
    }
}

/// One program of a pipeline that runs outside the host: its words, and
/// true when its error output goes to the next program (`|&`).
pub const Stage = struct { argv: []const []const u8, err_too: bool = false };

/// A pipeline for `State.remote`. Each descriptor is one of the parent,
/// and the job copies each of them. -1 is no target: the output of the
/// last program and the error output go to the buffers of `End`, and the
/// first program reads the end of its input at once.
pub const Remote = struct {
    stages: []const Stage,
    env: []const []const u8 = &.{},
    cwd: []const u8 = "",
    in_fd: i32 = -1,
    out_fd: i32 = -1,
    err_fd: i32 = -1,
    /// `2>@1`: the error output goes where the output goes.
    err_to_out: bool = false,
    timeout_ms: u32 = 0,
};

/// The result of a job: for each program its exit code, or minus the
/// number of the signal that ended it.
pub const End = struct {
    codes: []const i32 = &.{},
    pids: []const i32 = &.{},
    out: []const u8 = "",
    err: []const u8 = "",
    timed_out: bool = false,
    timeout_ms: u32 = 0,
};

/// A pipeline that runs outside the host, in the background or for a
/// channel.
pub const Job = struct {
    ctx: *anyopaque,
    pids: []const i32,
    vt: *const VTable,
    /// The operations of a program on a PTY outside the host, or null.
    pty: ?*const PtyOps = null,

    pub const PtyOps = struct {
        /// Sets the window size, and the program gets SIGWINCH.
        resize: *const fn (*anyopaque, cols: u16, rows: u16) void,
        /// The window size: columns and rows.
        size: *const fn (*anyopaque) [2]u16,
        /// Sends the signal to the process group of the program.
        signal: *const fn (*anyopaque, sig: u8) void,
        /// The exit code, or minus the number of the signal that ended
        /// the program. Null while it runs.
        status: *const fn (*anyopaque) ?i32,
    };

    pub const VTable = struct {
        /// Runs the job on a thread of its own. False when no thread
        /// started.
        detach: *const fn (*anyopaque) bool,
        /// Runs the job to its end, or joins its thread.
        wait: *const fn (*anyopaque) *const End,
        /// Ends each program of the job.
        kill: *const fn (*anyopaque) void,
        done: *const fn (*anyopaque) bool,
        /// Waits for the job and frees it.
        free: *const fn (*anyopaque) void,
    };
};

pub const RemoteFn = *const fn (it: *Interp, vm: []const u8, r: *const Remote) Error!Job;
pub const FreshFn = *const fn (it: *Interp, create: []const Value, r: *const Remote) Error!Job;

/// A program on a PTY outside the host.
pub const PtySpec = struct {
    argv: []const []const u8,
    env: []const []const u8 = &.{},
    cwd: []const u8 = "",
    cols: u16 = 80,
    rows: u16 = 24,
    timeout_ms: u32 = 0,
};

/// The job of a program on a PTY, and the host end of the stream of its
/// terminal: a socket for the channel.
pub const PtyStart = struct { job: Job, fd: i32 };

pub const PtyFreshFn = *const fn (it: *Interp, create: []const Value, p: *const PtySpec) Error!PtyStart;

/// The options of `exec` that go to `ztcl::vm create` for `-isolation vm`.
pub const vm_options = [_][]const u8{ "-image", "-snapshot", "-memory", "-cpus", "-net", "-allow", "-deny", "-dns", "-share", "-kernel", "-initrd", "-cmdline" };

/// Where a pipeline runs: `-vm VM`, or `-isolation none|vm`.
const Where = struct {
    vm: ?[]const u8 = null,
    fresh: bool = false,
    /// The options for `ztcl::vm create`.
    create: std.ArrayList(Value) = .empty,

    fn isolated(w: *const Where) bool {
        return w.vm != null or w.fresh;
    }
};

/// Reads one option of ztcl of `exec` and `open "|..."` at `words[i]`.
/// Gives the count of words that it used, or 0 for no such option.
fn whereOption(it: *Interp, w: *Where, words: []const Value, i: usize) Error!usize {
    const o = try it.str(words[i]);
    var is_vm_opt = false;
    for (vm_options) |v| {
        if (eql(o, v)) is_vm_opt = true;
    }
    if (!eql(o, "-vm") and !eql(o, "-isolation") and !is_vm_opt) return 0;
    if (i + 1 >= words.len) return it.fail("option \"{s}\" needs a value", .{o});
    const v = words[i + 1];
    if (eql(o, "-vm")) {
        w.vm = try it.str(v);
    } else if (eql(o, "-isolation")) {
        const level = try it.str(v);
        if (eql(level, "none")) {
            w.fresh = false;
        } else if (eql(level, "vm")) {
            w.fresh = true;
        } else return it.failCode("TCL LOOKUP INDEX isolation", "bad isolation \"{s}\": must be none or vm", .{level});
    } else {
        try w.create.append(it.alloc(), words[i]);
        try w.create.append(it.alloc(), v);
    }
    return 2;
}

fn checkWhere(it: *Interp, w: *const Where) Error!void {
    if (w.vm != null and w.fresh) return it.fail("-vm and -isolation vm do not go together", .{});
    if (w.create.items.len > 0 and !w.fresh) return it.fail("option \"{s}\" needs -isolation vm", .{try it.str(w.create.items[0])});
    if (w.vm != null and it.execs.remote == null) return noVm(it);
    if (w.fresh and it.execs.fresh == null) return noVm(it);
}

const Group = struct {
    tree: Tree,
    pids: []const i32,
    start: i64,
    /// A pipeline of `&`.
    background: bool = false,
};

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

pub fn nowMs() i64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(i64, ts.sec) * 1000 + @divFloor(@as(i64, ts.nsec), 1_000_000);
}

pub fn posix(it: *Interp, e: linux.E, what: []const u8) Error {
    const f = sys.failOf(e);
    const code = try std.fmt.allocPrint(it.alloc(), "POSIX {s} {{{s}}}", .{ f.name, f.text });
    return it.failCode(code, "{s}{s}", .{ what, f.text });
}

const One = struct {
    words: std.ArrayList([]const u8) = .empty,
    /// True when the error output goes to the next program too.
    err_too: bool = false,
};

const Target = union(enum) {
    none,
    /// A descriptor that the parent keeps.
    fd: i32,
    /// A descriptor that the parent closes after the start.
    owned: i32,
    /// The standard output of the same program (`2>@1`).
    to_out,
};

const Plan = struct {
    cmds: std.ArrayList(One) = .empty,
    in: Target = .none,
    out: Target = .none,
    err: Target = .none,
    background: bool = false,
    ignore_err: bool = false,
    keep_newline: bool = false,
    /// True for a pipeline outside the host (`-vm`): a redirection to a
    /// file follows the file policy of the interpreter.
    isolated: bool = false,
};

fn closeTarget(t: Target) void {
    if (t == .owned) sys.close(t.owned);
}

fn closePlan(p: *Plan) void {
    closeTarget(p.in);
    closeTarget(p.out);
    closeTarget(p.err);
    p.in = .none;
    p.out = .none;
    p.err = .none;
}

/// A read and write file with no name, on macOS: in the root folder, or
/// in /tmp when the root has no room for it or there is no root.
fn namelessFile(it: *Interp) Error!i32 {
    const flags: linux.O = .{ .ACCMODE = .RDWR, .CREAT = true, .EXCL = true, .NOFOLLOW = true, .CLOEXEC = true };
    var tmp: i32 = -1;
    defer if (tmp >= 0) sys.close(tmp);
    var last: linux.E = .NOENT;
    for (0..2) |place| {
        var dir = it.fs.fd;
        if (place == 1 or !it.fs_ok()) {
            const rc = linux.open("/tmp", .{ .DIRECTORY = true, .CLOEXEC = true }, 0);
            if (linux.errno(rc) != .SUCCESS) return posix(it, linux.errno(rc), "couldn't create a temporary file: ");
            tmp = @intCast(rc);
            dir = tmp;
        }
        for (0..64) |_| {
            var name: [40:0]u8 = undefined;
            const z = std.fmt.bufPrintSentinel(&name, ".ztcl-{d}-{x}", .{ linux.getpid(), arc4random() }, 0) catch unreachable;
            const rc = linux.openat(dir, z, flags, 0o600);
            const e = linux.errno(rc);
            if (e == .EXIST) continue;
            last = e;
            if (e != .SUCCESS) break;
            _ = linux.unlinkat(dir, z, 0);
            return @intCast(rc);
        }
        if (tmp >= 0) break;
    }
    return posix(it, last, "couldn't create a temporary file: ");
}

/// Starts one program on macOS: only the resolved host path of
/// `resolve`. Gives the pid, or an error in the form of `linux.errno`.
fn spawnMac(path: [:0]const u8, argv: [*:null]const ?[*:0]const u8, envp: [*:null]const ?[*:0]const u8, in_fd: i32, out_fd: i32, err_fd: i32, cwd_fd: i32, pgid: i32) usize {
    const fail = struct {
        fn of(e: linux.E) usize {
            return @bitCast(-@as(isize, @backingInt(e)));
        }
    }.of;
    const c = std.c;
    const set_pgroup: c_short = 0x0002;
    const cloexec_default: c_short = 0x4000;
    // Copies above 2, so one dup2 cannot overwrite the source of the next.
    var copies: [3]i32 = .{ -1, -1, -1 };
    defer for (copies) |x| {
        if (x >= 0) sys.close(x);
    };
    for ([_]i32{ in_fd, out_fd, err_fd }, 0..) |fd, k| {
        const rc = linux.fcntl(fd, linux.F.DUPFD_CLOEXEC, 10);
        if (linux.errno(rc) != .SUCCESS) return fail(linux.errno(rc));
        copies[k] = @intCast(rc);
    }
    var actions: c.posix_spawn_file_actions_t = undefined;
    if (c.posix_spawn_file_actions_init(&actions) != 0) return fail(.NOMEM);
    defer _ = c.posix_spawn_file_actions_destroy(&actions);
    var attr: c.posix_spawnattr_t = undefined;
    if (c.posix_spawnattr_init(&attr) != 0) return fail(.NOMEM);
    defer _ = c.posix_spawnattr_destroy(&attr);
    for (copies, 0..) |x, k| {
        const rc = c.posix_spawn_file_actions_adddup2(&actions, x, @intCast(k));
        if (rc != 0) return fail(@fromBackingInt(@intCast(rc)));
    }
    if (cwd_fd >= 0) {
        const rc = c.posix_spawn_file_actions_addfchdir_np(&actions, cwd_fd);
        if (rc != 0) return fail(@fromBackingInt(@intCast(rc)));
    }
    if (c.posix_spawnattr_setflags(&attr, @bitCast(set_pgroup | cloexec_default)) != 0) return fail(.INVAL);
    if (posix_spawnattr_setpgroup(&attr, pgid) != 0) return fail(.INVAL);
    var pid: c.pid_t = 0;
    const rc = c.posix_spawn(&pid, path.ptr, &actions, &attr, @ptrCast(argv), @ptrCast(envp));
    if (rc == 0) return @intCast(pid);
    return fail(@fromBackingInt(@intCast(rc)));
}

extern "c" fn arc4random() u32;
extern "c" fn posix_spawnattr_setpgroup(attr: *std.c.posix_spawnattr_t, pgroup: std.c.pid_t) c_int;

fn memFile(it: *Interp, text: []const u8) Error!i32 {
    const fd: i32 = if (comptime on_mac) try namelessFile(it) else blk: {
        const rc = linux.memfd_create("ztcl", linux.MFD.CLOEXEC);
        if (linux.errno(rc) != .SUCCESS) return posix(it, linux.errno(rc), "couldn't create a memory file: ");
        break :blk @intCast(rc);
    };
    var at: usize = 0;
    while (at < text.len) {
        switch (sys.write(fd, text[at..])) {
            .n => |n| at += n,
            else => break,
        }
    }
    _ = linux.lseek(fd, 0, 0);
    return fd;
}

pub const noTilde = common.noTilde;

fn openFile(it: *Interp, path: []const u8, flags: sys.OpenFlags, what: []const u8) Error!i32 {
    const a = it.alloc();
    try noTilde(it, path);
    if (it.fs_ok()) {
        const rel = (try fsroot.normal(it, path)) orelse return it.failCode("POSIX EACCES {permission denied}", "couldn't {s} file \"{s}\": permission denied", .{ what, path });
        return switch (try fsroot.openRel(it, rel, flags, 0o666)) {
            .fd => |x| x,
            .err => |e| posix(it, e, try std.fmt.allocPrint(a, "couldn't {s} file \"{s}\": ", .{ what, path })),
        };
    }
    const rc = linux.open(try a.dupeSentinel(u8, path, 0), fsroot.hostFlags(flags), 0o666);
    if (linux.errno(rc) != .SUCCESS) return posix(it, linux.errno(rc), try std.fmt.allocPrint(a, "couldn't {s} file \"{s}\": ", .{ what, path }));
    return @intCast(rc);
}

const chanFd = common.chanFd;

/// The file of the host under the `stdin` channel of the interpreter, or
/// null when it has no such channel or the channel has no file.
fn stdinFd(it: *Interp) ?i32 {
    const c = chan.lookup(it, "stdin") orelse return null;
    if (!c.readable or c.fd < 0) return null;
    return c.fd;
}

/// Reads the words of `exec` into a plan. Each redirection opens here.
fn parse(it: *Interp, words: []const []const u8, plan: *Plan, amp_literal: bool) Error!void {
    const a = it.alloc();
    var cur: One = .{};
    var i: usize = 0;
    var n = words.len;
    if (!amp_literal and n > 0 and eql(words[n - 1], "&")) {
        plan.background = true;
        n -= 1;
    }
    while (i < n) : (i += 1) {
        const w = words[i];
        if (eql(w, "|") or eql(w, "|&")) {
            if (cur.words.items.len == 0 or i + 1 >= n) return it.fail("illegal use of | or |& in command", .{});
            cur.err_too = w.len == 2;
            try plan.cmds.append(a, cur);
            cur = .{};
            continue;
        }
        // The redirection forms, longest first.
        const forms = [_][]const u8{ "2>@1", "<<", "<@", "<", ">>&", ">&@", "2>>", "2>@", ">>", ">&", ">@", "2>", ">" };
        var form: ?[]const u8 = null;
        for (forms) |f| {
            if (std.mem.startsWith(u8, w, f)) {
                form = f;
                break;
            }
        }
        const f = form orelse {
            try cur.words.append(a, w);
            continue;
        };
        if (eql(f, "2>@1")) {
            if (w.len != 4) return it.fail("must specify \"2>@1\" as last word in command", .{});
            closeTarget(plan.err);
            plan.err = .to_out;
            continue;
        }
        var arg = w[f.len..];
        if (arg.len == 0) {
            i += 1;
            if (i >= n) return it.fail("can't specify \"{s}\" as last word in command", .{w});
            arg = words[i];
        }
        const is_in = f[0] == '<';
        const to_err = f[0] == '2';
        const both = std.mem.indexOfScalar(u8, f, '&') != null;
        var t: Target = undefined;
        if (eql(f, "<<")) {
            // Tcl 9.1 writes the text in the system encoding.
            const data = if (it.tcl9() and !eql(it.sys_encoding, "utf-8")) (try enc.encode(it, it.sys_encoding, arg, .replace)).text else arg;
            t = .{ .owned = try memFile(it, data) };
        } else if (f[f.len - 1] == '@') {
            t = .{ .fd = try chanFd(it, arg, !is_in) };
        } else if (plan.isolated and (it.capabilities & @backingInt(interp.Capability.file) == 0 or !it.fs_ok())) {
            return it.failCode("ZTCL EXEC POLICY", "couldn't open file \"{s}\": a redirection of an isolated exec needs the file capability", .{arg});
        } else if (is_in) {
            t = .{ .owned = try openFile(it, arg, .{}, "read") };
        } else {
            var flags: sys.OpenFlags = .{ .access = .write, .create = true };
            if (std.mem.indexOf(u8, f, ">>") != null) flags.append = true else flags.truncate = true;
            t = .{ .owned = try openFile(it, arg, flags, "write") };
        }
        if (is_in) {
            closeTarget(plan.in);
            plan.in = t;
        } else if (to_err) {
            closeTarget(plan.err);
            plan.err = t;
        } else {
            closeTarget(plan.out);
            plan.out = t;
            if (both) {
                closeTarget(plan.err);
                plan.err = .{ .fd = switch (t) {
                    .fd, .owned => |x| x,
                    else => unreachable,
                } };
            }
        }
    }
    if (cur.words.items.len == 0) return it.fail("illegal use of | or |& in command", .{});
    try plan.cmds.append(a, cur);
}

const statx_mask = linux.STATX.BASIC_STATS;
const max_links = 40;

/// The kind, the device, and the inode of a file: `statx` on Linux and
/// `fstatat` on macOS.
const Id = struct { mode: u32 = 0, dev: u64 = 0, ino: u64 = 0 };

/// The `Id` of a host path. A symlink is the symlink itself.
fn hostStat(path: [:0]const u8, st: *Id) linux.E {
    if (comptime on_mac) {
        var s: std.c.Stat = undefined;
        if (std.c.fstatat(std.c.AT.FDCWD, path, &s, std.c.AT.SYMLINK_NOFOLLOW) != 0) return std.c.errno(-1);
        st.* = .{ .mode = s.mode, .dev = @bitCast(@as(i64, s.dev)), .ino = s.ino };
        return .SUCCESS;
    }
    var x: linux.Statx = undefined;
    const e = linux.errno(linux.statx(linux.AT.FDCWD, path, linux.AT.SYMLINK_NOFOLLOW, statx_mask, &x));
    if (e == .SUCCESS) st.* = .{ .mode = x.mode, .dev = @as(u64, x.dev_major) << 32 | x.dev_minor, .ino = x.ino };
    return e;
}

/// The `Id` of an open descriptor.
fn fdStat(fd: i32, st: *Id) linux.E {
    if (comptime on_mac) {
        var s: std.c.Stat = undefined;
        if (std.c.fstat(fd, &s) != 0) return std.c.errno(-1);
        st.* = .{ .mode = s.mode, .dev = @bitCast(@as(i64, s.dev)), .ino = s.ino };
        return .SUCCESS;
    }
    var x: linux.Statx = undefined;
    const e = linux.errno(linux.statx(fd, "", 0x1000, statx_mask, &x));
    if (e == .SUCCESS) st.* = .{ .mode = x.mode, .dev = @as(u64, x.dev_major) << 32 | x.dev_minor, .ino = x.ino };
    return e;
}

/// The host path with each symlink, `.`, and `..` resolved, or the
/// error of the first part that does not resolve. `path` is a full
/// path.
fn canonical(a: std.mem.Allocator, path: []const u8) Error!union(enum) { ok: [:0]const u8, err: linux.E } {
    var out: std.ArrayList(u8) = .empty;
    var rest: []const u8 = path;
    var links: usize = 0;
    var buf: [4096]u8 = undefined;
    while (true) {
        rest = std.mem.trimStart(u8, rest, "/");
        if (rest.len == 0) break;
        const end = std.mem.indexOfScalar(u8, rest, '/') orelse rest.len;
        const name = rest[0..end];
        rest = rest[end..];
        if (eql(name, ".")) continue;
        if (eql(name, "..")) {
            // Each part of `out` is a folder with no symlink, so `..`
            // removes the last part.
            out.shrinkRetainingCapacity(std.mem.lastIndexOfScalar(u8, out.items, '/') orelse 0);
            continue;
        }
        const mark = out.items.len;
        try out.append(a, '/');
        try out.appendSlice(a, name);
        const z = try a.dupeSentinel(u8, out.items, 0);
        var st: Id = .{};
        const e = hostStat(z, &st);
        if (e != .SUCCESS) return .{ .err = e };
        if (st.mode & 0o170000 != 0o120000) continue;
        links += 1;
        if (links > max_links) return .{ .err = .LOOP };
        const n: usize = if (comptime on_mac) blk: {
            const r = std.c.readlinkat(std.c.AT.FDCWD, z, &buf, buf.len);
            if (r < 0) return .{ .err = std.c.errno(-1) };
            break :blk @intCast(r);
        } else blk: {
            const r = linux.readlinkat(linux.AT.FDCWD, z, &buf, buf.len);
            if (linux.errno(r) != .SUCCESS) return .{ .err = linux.errno(r) };
            break :blk r;
        };
        if (n >= buf.len) return .{ .err = .NAMETOOLONG };
        const target = buf[0..n];
        out.shrinkRetainingCapacity(if (target.len > 0 and target[0] == '/') 0 else mark);
        rest = try std.mem.concat(a, u8, &.{ target, "/", rest });
    }
    if (out.items.len == 0) try out.append(a, '/');
    return .{ .ok = try a.dupeSentinel(u8, out.items, 0) };
}

fn sameFile(x: Id, y: Id) bool {
    return x.ino == y.ino and x.dev == y.dev;
}

/// True when a canonical host path is the root folder or a path below
/// it. The check compares the device and inode of each folder of the
/// path with the root, so a bind mount of the root also counts. An
/// error counts as below the root.
fn belowRoot(it: *Interp, path: []const u8) Error!bool {
    if (it.fs.fd < 0) return false;
    var root: Id = .{};
    if (fdStat(it.fs.fd, &root) != .SUCCESS) return true;
    var k: usize = 0;
    while (k <= path.len) : (k += 1) {
        if (k < path.len and path[k] != '/') continue;
        const z = try it.alloc().dupeSentinel(u8, if (k == 0) "/" else path[0..k], 0);
        var st: Id = .{};
        if (hostStat(z, &st) != .SUCCESS) return true;
        if (sameFile(st, root)) return true;
    }
    return false;
}

const denied = common.denied;

pub fn cannotRun(it: *Interp, word: []const u8, e: linux.E) Error {
    return posix(it, e, try std.fmt.allocPrint(it.alloc(), "couldn't execute \"{s}\": ", .{word}));
}

/// The full host path of the root folder. It must still name the
/// folder of the root descriptor.
fn rootPath(it: *Interp, word: []const u8) Error![:0]const u8 {
    const a = it.alloc();
    var full: []const u8 = it.fs.path;
    if (full.len == 0 or full[0] != '/') {
        var buf: [4096]u8 = undefined;
        if (comptime on_mac) {
            if (std.c.getcwd(&buf, buf.len) == null) return cannotRun(it, word, std.c.errno(-1));
        } else {
            const n = linux.getcwd(&buf, buf.len);
            if (linux.errno(n) != .SUCCESS) return cannotRun(it, word, linux.errno(n));
        }
        const cwd = std.mem.sliceTo(&buf, 0);
        full = try std.fmt.allocPrint(a, "{s}/{s}", .{ cwd, full });
    }
    const p = switch (try canonical(a, full)) {
        .ok => |x| x,
        .err => |e| return cannotRun(it, word, e),
    };
    var root: Id = .{};
    var st: Id = .{};
    if (fdStat(it.fs.fd, &root) != .SUCCESS or
        hostStat(p, &st) != .SUCCESS or !sameFile(st, root))
        return denied(it, word, "the host path of the root folder changed");
    return p;
}

/// The host path of a file below the root folder that `allow_root`
/// names, or null.
fn rootProgram(it: *Interp, word: []const u8) Error!?[:0]const u8 {
    if (it.hosts.exec.allow_root.len == 0 or it.fs.fd < 0) return null;
    const rel = (try fsroot.normal(it, word)) orelse return null;
    for (it.hosts.exec.allow_root) |entry| {
        if (entry.len == 0 or entry[0] != '/') continue;
        const want = (try fsroot.normal(it, entry)) orelse continue;
        if (want.len == 0 or !eql(rel, want)) continue;
        return try std.fmt.allocPrintSentinel(it.alloc(), "{s}/{s}", .{ try rootPath(it, word), rel }, 0);
    }
    return null;
}

/// Checks a resolved host program against the root folder and the
/// allowlist.
fn checked(it: *Interp, word: []const u8, path: [:0]const u8) Error![:0]const u8 {
    if (try belowRoot(it, path)) return denied(it, word, "the program is in the root folder");
    const list = it.hosts.exec.allow orelse return path;
    for (list) |ok| {
        if (std.mem.indexOfScalar(u8, ok, '/') == null) {
            if (eql(ok, word)) return path;
            continue;
        }
        if (ok[0] != '/') continue;
        // A multi-call binary (toybox on Android, busybox) is one file
        // for many commands, and it picks the command from the base name
        // of argv[0], the word. So the base names match too.
        switch (try canonical(it.alloc(), ok)) {
            .ok => |p| if (eql(p, path) and eql(std.fs.path.basename(ok), std.fs.path.basename(word))) return path,
            .err => {},
        }
    }
    return denied(it, word, "the embedder does not allow this program");
}

/// A relative program path runs only as the user chose: in the tclsh
/// mode, in host mode, and with no allowlist of programs.
fn relativeAllowed(it: *Interp) bool {
    return it.hosts.exec.relative and it.fs.host and it.fs.cwd.len > 0 and it.fs.cwd[0] == '/' and
        it.hosts.exec.allow == null and it.hosts.exec.allow_root.len == 0;
}

/// The one full host path that a program word runs. A word with a `/`
/// is a host path, or a file of `allow_root`. A bare name goes through
/// the `PATH` of the embedder.
pub fn resolve(it: *Interp, word: []const u8) Error![:0]const u8 {
    const a = it.alloc();
    if (std.mem.indexOfScalar(u8, word, '/') != null) {
        if (try rootProgram(it, word)) |p| return p;
        if (word[0] != '/') {
            if (!relativeAllowed(it)) return denied(it, word, "a program path must be a full path or a bare name");
            // One full path from the current folder: the check and the
            // child use the same file.
            const full = try std.fs.path.join(a, &.{ it.fs.cwd, word });
            return switch (try canonical(a, full)) {
                .ok => |p| checked(it, word, p),
                .err => |e| cannotRun(it, word, e),
            };
        }
        return switch (try canonical(a, word)) {
            .ok => |p| checked(it, word, p),
            .err => |e| cannotRun(it, word, e),
        };
    }
    var path: []const u8 = "/usr/bin:/bin";
    for (it.hosts.exec.env) |e| {
        if (std.mem.startsWith(u8, e, "PATH=")) path = e[5..];
    }
    var iter = std.mem.splitScalar(u8, path, ':');
    while (iter.next()) |dir| {
        // An empty or relative entry depends on the working folder: the
        // search skips it, so a PATH of the user with one still finds
        // the programs of its full entries.
        if (dir.len == 0 or dir[0] != '/') continue;
        const p = switch (try canonical(a, try std.fmt.allocPrint(a, "{s}/{s}", .{ dir, word }))) {
            .ok => |x| x,
            .err => continue,
        };
        var st: Id = .{};
        if (hostStat(p, &st) != .SUCCESS or st.mode & 0o170000 != 0o100000) continue;
        if (linux.errno(linux.access(p.ptr, 1)) != .SUCCESS) continue;
        return checked(it, word, p);
    }
    return cannotRun(it, word, .NOENT);
}

const Started = struct {
    pids: []i32,
    /// The read side of the output of the last program, or -1.
    out: i32 = -1,
    /// The write side of the input of the first program, or -1.
    in: i32 = -1,
    /// The memory file of the error output, or -1.
    err: i32 = -1,
    start: i64,
    tree: Tree = .{},
    /// True when the time limit ended the pipeline.
    timed_out: bool = false,
};

pub fn pipe(it: *Interp) Error![2]i32 {
    var p: [2]i32 = undefined;
    const rc = linux.pipe2(&p, .{ .CLOEXEC = true });
    if (linux.errno(rc) != .SUCCESS) return posix(it, linux.errno(rc), "couldn't create pipe: ");
    return p;
}

/// Starts the programs of a plan. `want_out` and `want_in` ask for a
/// pipe to the parent when the plan has no redirection.
fn start(it: *Interp, plan: *Plan, want_out: bool, want_in: bool) Error!Started {
    const a = it.alloc();
    const saved_env = try it.useProgramEnv(a);
    defer it.hosts.exec.env = saved_env;
    const count = plan.cmds.items.len;
    // The checks and the paths come before the first process.
    const progs = try a.alloc([:0]const u8, count);
    const argvs = try a.alloc([:null]?[*:0]const u8, count);
    for (plan.cmds.items, 0..) |c, k| {
        const word = c.words.items[0];
        try noTilde(it, word);
        progs[k] = try resolve(it, word);
        const av = try a.allocSentinel(?[*:0]const u8, c.words.items.len, null);
        for (c.words.items, 0..) |w, j| av[j] = (try a.dupeSentinel(u8, w, 0)).ptr;
        argvs[k] = av;
    }
    const envp = try a.allocSentinel(?[*:0]const u8, it.hosts.exec.env.len, null);
    for (it.hosts.exec.env, 0..) |e, j| envp[j] = e.ptr;
    // The working folder: the current folder below the root.
    var cwd_fd: i32 = -1;
    if (it.fs_ok()) {
        cwd_fd = switch (try fsroot.openRel(it, it.fs.cwd, .{ .directory = true }, 0)) {
            .fd => |x| x,
            .err => |e| return posix(it, e, "couldn't open the working folder: "),
        };
    }
    defer if (cwd_fd >= 0) sys.close(cwd_fd);

    const null_rc = linux.open("/dev/null", .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0);
    if (linux.errno(null_rc) != .SUCCESS) return posix(it, linux.errno(null_rc), "couldn't open /dev/null: ");
    const null_fd: i32 = @intCast(null_rc);
    defer sys.close(null_fd);

    var st: Started = .{ .pids = try a.alloc(i32, count), .start = nowMs() };
    var made: usize = 0;
    var first_in: i32 = null_fd;
    var in_pipe: ?[2]i32 = null;
    switch (plan.in) {
        .fd, .owned => |x| first_in = x,
        else => if (want_in) {
            in_pipe = try pipe(it);
            first_in = in_pipe.?[0];
            st.in = in_pipe.?[1];
        } else if (stdinFd(it)) |fd| {
            // With no input redirection the pipeline reads the standard
            // input of the application, as in Tcl (exec.test 6.3). Only a
            // `stdin` channel on a file of the host gives it; else the
            // input is empty, so an embedder keeps its own input.
            first_in = fd;
        },
    }
    var last_out: i32 = 1;
    var out_pipe: ?[2]i32 = null;
    switch (plan.out) {
        .fd, .owned => |x| last_out = x,
        else => if (want_out) {
            out_pipe = try pipe(it);
            last_out = out_pipe.?[1];
            st.out = out_pipe.?[0];
        },
    }
    var err_fd: i32 = 2;
    switch (plan.err) {
        .fd, .owned => |x| err_fd = x,
        .to_out => {},
        .none => if (!plan.background) {
            st.err = try memFile(it, "");
            err_fd = st.err;
        },
    }
    // A pipe that reports a failed start of a program: the index of
    // the program and the error.
    const report = try pipe(it);
    st.tree = treeOpen();
    var prev_read: i32 = -1;
    var failure: ?Error = null;
    var pgid: i32 = 0;
    // A program that macOS did not start: its index and its error.
    var spawn_err: ?[2]u32 = null;
    for (0..count) |k| {
        var next: ?[2]i32 = null;
        if (k + 1 < count) next = pipe(it) catch |e| {
            failure = e;
            break;
        };
        const in_fd = if (k == 0) first_in else prev_read;
        const out_fd = if (next) |p| p[1] else last_out;
        var this_err = err_fd;
        if (plan.err == .to_out and k + 1 == count) this_err = out_fd;
        if (plan.cmds.items[k].err_too) this_err = out_fd;
        const rc = if (comptime on_mac) spawnMac(progs[k], argvs[k].ptr, envp.ptr, in_fd, out_fd, this_err, cwd_fd, pgid) else linux.fork();
        if (linux.errno(rc) != .SUCCESS) {
            if (comptime on_mac) {
                spawn_err = .{ @intCast(k), @backingInt(linux.errno(rc)) };
            } else failure = posix(it, linux.errno(rc), "couldn't fork child process: ");
            if (next) |p| {
                sys.close(p[0]);
                sys.close(p[1]);
            }
            break;
        }
        if (!on_mac and rc == 0) {
            // The child. It uses only system calls from here. It joins
            // the cgroup first, so each process that it starts is in it.
            if (st.tree.procs >= 0) {
                const e = linux.errno(linux.write(st.tree.procs, "0", 1));
                if (e != .SUCCESS) {
                    const msg = [2]u32{ @intCast(k), @backingInt(e) };
                    _ = linux.write(report[1], std.mem.asBytes(&msg), 8);
                    linux.exit(127);
                }
            }
            _ = linux.setpgid(0, pgid);
            // Copy the three descriptors above 2 first, so that one
            // `dup2` cannot overwrite the source of the next.
            const in0: i32 = @intCast(linux.fcntl(in_fd, linux.F.DUPFD_CLOEXEC, 10));
            const out0: i32 = @intCast(linux.fcntl(out_fd, linux.F.DUPFD_CLOEXEC, 10));
            const err0: i32 = @intCast(linux.fcntl(this_err, linux.F.DUPFD_CLOEXEC, 10));
            _ = linux.dup2(in0, 0);
            _ = linux.dup2(out0, 1);
            _ = linux.dup2(err0, 2);
            if (cwd_fd >= 0) _ = linux.fchdir(cwd_fd);
            const e = linux.errno(linux.execve(progs[k].ptr, argvs[k].ptr, envp.ptr));
            const msg = [2]u32{ @intCast(k), @backingInt(e) };
            _ = linux.write(report[1], std.mem.asBytes(&msg), 8);
            linux.exit(127);
        }
        const pid: i32 = @intCast(rc);
        if (pgid == 0) {
            pgid = pid;
            st.tree.pgid = pid;
        }
        _ = linux.setpgid(pid, pgid);
        st.pids[made] = pid;
        made += 1;
        if (prev_read >= 0) sys.close(prev_read);
        prev_read = -1;
        if (next) |p| {
            sys.close(p[1]);
            prev_read = p[0];
        }
    }
    if (prev_read >= 0) sys.close(prev_read);
    if (in_pipe) |p| sys.close(p[0]);
    if (out_pipe) |p| sys.close(p[1]);
    closePlan(plan);
    st.pids = st.pids[0..made];
    sys.close(report[1]);
    // The report pipe closes at each successful exec. The message
    // names the first program that did not start.
    var msg = [2]u32{ 0, 0 };
    var got: ?[2]u32 = null;
    while (true) {
        switch (sys.read(report[0], std.mem.asBytes(&msg))) {
            .n => |n| if (n == 8) {
                if (got == null or msg[0] < got.?[0]) got = msg;
                continue;
            },
            else => {},
        }
        break;
    }
    sys.close(report[0]);
    // A program that macOS did not start counts as the report pipe of
    // Linux gives it.
    if (spawn_err) |g| {
        if (got == null or g[0] < got.?[0]) got = g;
    }
    if (failure == null) if (got) |g| {
        failure = cannotRun(it, plan.cmds.items[@min(g[0], count - 1)].words.items[0], @fromBackingInt(@intCast(g[1])));
    };
    if (failure) |e| {
        const saved = it.result;
        const saved_code = it.err.code;
        treeKill(&st.tree, st.pids);
        for (st.pids) |p| _ = waitPid(p, true);
        treeClose(&st.tree);
        if (st.out >= 0) sys.close(st.out);
        if (st.in >= 0) sys.close(st.in);
        if (st.err >= 0) sys.close(st.err);
        it.result = saved;
        it.err.code = saved_code;
        return e;
    }
    return st;
}

fn killGroup(pgid: i32) void {
    if (pgid > 0) _ = linux.kill(-pgid, linux.SIG.KILL);
}

/// The process tree of one pipeline. With a cgroup, `dir` is its
/// folder. With no cgroup, the kill uses the process group and a scan
/// of /proc.
pub const Tree = struct {
    /// The folder of the cgroup, or -1.
    dir: i32 = -1,
    /// The folder that has `dir`, for the removal.
    parent: i32 = -1,
    /// `cgroup.procs` of the cgroup, for each child to join, or -1.
    procs: i32 = -1,
    name: [40:0]u8 = undefined,
    /// The process group of the pipeline.
    pgid: i32 = 0,
};

/// True turns off the cgroup, so a test can check the kill with no
/// cgroup.
pub var test_no_cgroup = false;
var tree_count = std.atomic.Value(u32).init(0);

pub fn sleepMs(ms: i32) void {
    _ = linux.poll(@ptrFromInt(8), 0, ms);
}

/// Reads a small file into `buf`. Gives the text, or null.
fn readSmall(dir: i32, name: [*:0]const u8, buf: []u8) ?[]const u8 {
    const rc = linux.openat(dir, name, .{ .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return null;
    const fd: i32 = @intCast(rc);
    defer sys.close(fd);
    var at: usize = 0;
    while (at < buf.len) {
        switch (sys.read(fd, buf[at..])) {
            .n => |n| if (n > 0) {
                at += n;
                continue;
            },
            else => {},
        }
        break;
    }
    return buf[0..at];
}

fn writeAt(dir: i32, name: [*:0]const u8, text: []const u8) bool {
    const rc = linux.openat(dir, name, .{ .ACCMODE = .WRONLY, .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return false;
    const fd: i32 = @intCast(rc);
    defer sys.close(fd);
    return linux.errno(linux.write(fd, text.ptr, text.len)) == .SUCCESS;
}

/// Makes a cgroup for a new pipeline below the cgroup of this process.
/// Gives a tree with no cgroup when the process cannot make one.
pub fn treeOpen() Tree {
    var t: Tree = .{};
    if (test_no_cgroup) return t;
    var buf: [4096]u8 = undefined;
    const text = readSmall(linux.AT.FDCWD, "/proc/self/cgroup", &buf) orelse return t;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    const own = while (lines.next()) |l| {
        if (std.mem.startsWith(u8, l, "0::/")) break l[3..];
    } else return t;
    var pbuf: [4200:0]u8 = undefined;
    const full = std.fmt.bufPrintSentinel(&pbuf, "/sys/fs/cgroup{s}", .{own}, 0) catch return t;
    const prc = linux.openat(linux.AT.FDCWD, full, .{ .DIRECTORY = true, .CLOEXEC = true }, 0);
    if (linux.errno(prc) != .SUCCESS) return t;
    const parent: i32 = @intCast(prc);
    _ = std.fmt.bufPrintSentinel(&t.name, "ztcl-{d}-{d}", .{ linux.getpid(), tree_count.fetchAdd(1, .monotonic) }, 0) catch unreachable;
    if (linux.errno(linux.mkdirat(parent, &t.name, 0o755)) != .SUCCESS) {
        sys.close(parent);
        return t;
    }
    const drc = linux.openat(parent, &t.name, .{ .DIRECTORY = true, .CLOEXEC = true }, 0);
    const jrc = if (linux.errno(drc) == .SUCCESS) linux.openat(@intCast(drc), "cgroup.procs", .{ .ACCMODE = .WRONLY, .CLOEXEC = true }, 0) else drc;
    if (linux.errno(drc) != .SUCCESS or linux.errno(jrc) != .SUCCESS) {
        if (linux.errno(drc) == .SUCCESS) sys.close(@intCast(drc));
        _ = linux.unlinkat(parent, &t.name, linux.AT.REMOVEDIR);
        sys.close(parent);
        return t;
    }
    t.parent = parent;
    t.dir = @intCast(drc);
    t.procs = @intCast(jrc);
    return t;
}

/// True when this process can make a cgroup for a pipeline.
pub fn treeAvailable() bool {
    var t = treeOpen();
    const ok = t.dir >= 0;
    treeClose(&t);
    return ok;
}

/// True while a process of the cgroup runs. A tree with no cgroup
/// gives false.
fn treeLive(t: *const Tree) bool {
    if (t.dir < 0) return false;
    var buf: [256]u8 = undefined;
    const text = readSmall(t.dir, "cgroup.events", &buf) orelse return false;
    return std.mem.indexOf(u8, text, "populated 1") != null;
}

/// Kills each process of the tree. `pids` are the programs of the
/// pipeline.
pub fn treeKill(t: *const Tree, pids: []const i32) void {
    if (t.dir >= 0) {
        if (!writeAt(t.dir, "cgroup.kill", "1")) {
            // A kernel before 5.14 has no `cgroup.kill`. The freeze
            // stops each fork, and the loop kills each listed process.
            _ = writeAt(t.dir, "cgroup.freeze", "1");
            var round: usize = 0;
            while (round < 1000) : (round += 1) {
                var buf: [4096]u8 = undefined;
                const text = readSmall(t.dir, "cgroup.procs", &buf) orelse break;
                var any = false;
                var iter = std.mem.tokenizeScalar(u8, text, '\n');
                while (iter.next()) |w| {
                    const pid = std.fmt.parseInt(i32, w, 10) catch continue;
                    _ = linux.kill(pid, linux.SIG.KILL);
                    any = true;
                }
                if (!any) break;
            }
            _ = writeAt(t.dir, "cgroup.freeze", "0");
        }
    }
    if (t.dir < 0) killScan(t.pgid, pids);
    killGroup(t.pgid);
}

/// The kill with no cgroup. SIGSTOP stops the group, each program, and
/// each process below them that a scan of /proc finds, until a scan
/// finds no new process. Then each one gets SIGKILL. A process whose
/// parent ended before the scan is no longer below the pipeline, so
/// this kill does not find it.
fn killScan(pgid: i32, pids: []const i32) void {
    const pa = std.heap.page_allocator;
    var found: std.ArrayList(i32) = .empty;
    defer found.deinit(pa);
    found.appendSlice(pa, pids) catch {};
    if (pgid > 0) _ = linux.kill(-pgid, linux.SIG.STOP);
    for (pids) |p| _ = linux.kill(p, linux.SIG.STOP);
    var round: usize = 0;
    while (round < 64) : (round += 1) {
        const before = found.items.len;
        scanChildren(pa, &found);
        if (found.items.len == before) break;
    }
    for (found.items) |p| _ = linux.kill(p, linux.SIG.KILL);
}

extern "c" fn proc_listchildpids(ppid: c_int, buffer: ?*anyopaque, buffersize: c_int) c_int;

/// Adds each child of each process in `found` that is not in it yet, and
/// stops it: `proc_listchildpids` of libproc on macOS.
fn scanChildrenMac(pa: std.mem.Allocator, found: *std.ArrayList(i32)) void {
    var k: usize = 0;
    while (k < found.items.len) : (k += 1) {
        var kids: [512]c_int = undefined;
        const n = proc_listchildpids(found.items[k], &kids, @intCast(@sizeOf(@TypeOf(kids))));
        if (n <= 0) continue;
        for (kids[0..@min(@as(usize, @intCast(n)), kids.len)]) |pid| {
            if (pid <= 0 or std.mem.indexOfScalar(i32, found.items, pid) != null) continue;
            _ = linux.kill(pid, linux.SIG.STOP);
            found.append(pa, pid) catch return;
        }
    }
}

/// Adds each process of /proc whose parent is in `found`, and stops it.
fn scanChildren(pa: std.mem.Allocator, found: *std.ArrayList(i32)) void {
    if (comptime on_mac) return scanChildrenMac(pa, found);
    const rc = linux.open("/proc", .{ .DIRECTORY = true, .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return;
    const fd: i32 = @intCast(rc);
    defer sys.close(fd);
    var buf: [8192]u8 align(8) = undefined;
    while (true) {
        const n = linux.getdents64(fd, &buf, buf.len);
        if (linux.errno(n) != .SUCCESS or n == 0) break;
        var off: usize = 0;
        while (off < n) {
            const reclen = std.mem.readInt(u16, buf[off + 16 ..][0..2], .little);
            const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&buf[off + 19])), 0);
            off += reclen;
            const pid = std.fmt.parseInt(i32, name, 10) catch continue;
            if (std.mem.indexOfScalar(i32, found.items, pid) != null) continue;
            var sb: [512]u8 = undefined;
            var path: [32:0]u8 = undefined;
            const z = std.fmt.bufPrintSentinel(&path, "/proc/{d}/stat", .{pid}, 0) catch continue;
            const text = readSmall(linux.AT.FDCWD, z, &sb) orelse continue;
            // The name of the program is in parentheses and can have
            // spaces, so the fields start after the last `)`.
            const close = std.mem.lastIndexOfScalar(u8, text, ')') orelse continue;
            var fields = std.mem.tokenizeScalar(u8, text[close + 1 ..], ' ');
            _ = fields.next();
            const ppid = std.fmt.parseInt(i32, fields.next() orelse continue, 10) catch continue;
            if (std.mem.indexOfScalar(i32, found.items, ppid) == null) continue;
            _ = linux.kill(pid, linux.SIG.STOP);
            found.append(pa, pid) catch return;
        }
    }
}

/// Removes the cgroup of a tree and closes its descriptors. After a
/// kill, it waits up to one second for the processes to end.
pub fn treeClose(t: *Tree) void {
    if (t.dir < 0) return;
    var waited: usize = 0;
    while (treeLive(t) and waited < 500) : (waited += 1) sleepMs(2);
    sys.close(t.procs);
    sys.close(t.dir);
    _ = linux.unlinkat(t.parent, &t.name, linux.AT.REMOVEDIR);
    sys.close(t.parent);
    t.* = .{ .pgid = t.pgid };
}

/// Lets the processes of a tree run on: each moves to the parent
/// cgroup, and the empty cgroup goes away. No process is killed.
fn treeRelease(t: *Tree) void {
    if (t.dir < 0) return;
    const rrc = linux.openat(t.dir, "cgroup.procs", .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    const wrc = linux.openat(t.parent, "cgroup.procs", .{ .ACCMODE = .WRONLY, .CLOEXEC = true }, 0);
    if (linux.errno(rrc) == .SUCCESS and linux.errno(wrc) == .SUCCESS) {
        var buf: [4096]u8 = undefined;
        const n = switch (sys.read(@intCast(rrc), &buf)) {
            .n => |x| x,
            else => 0,
        };
        var lines = std.mem.tokenizeScalar(u8, buf[0..n], '\n');
        // One pid for each write, as the kernel takes it.
        while (lines.next()) |pid| _ = linux.write(@intCast(wrc), pid.ptr, pid.len);
    }
    if (linux.errno(rrc) == .SUCCESS) sys.close(@intCast(rrc));
    if (linux.errno(wrc) == .SUCCESS) sys.close(@intCast(wrc));
    sys.close(t.procs);
    sys.close(t.dir);
    _ = linux.unlinkat(t.parent, &t.name, linux.AT.REMOVEDIR);
    sys.close(t.parent);
    t.* = .{ .pgid = t.pgid };
}

/// Ends a pipeline whose programs ended. A tree that still has a
/// process goes to the list, so the time limit and `abandonAll` still
/// reach it.
fn settle(it: *Interp, tree: Tree, start_ms: i64) Error!void {
    var t = tree;
    if (treeLive(&t)) return it.execs.groups.append(it.alloc(), .{ .tree = t, .pids = &.{}, .start = start_ms });
    treeClose(&t);
}

/// The wait status of a process, or null while it runs.
pub fn waitPid(pid: i32, block: bool) ?u32 {
    var peak: u64 = 0;
    return waitUse(pid, block, &peak);
}

/// The peak that `waitUse` gives for a pid that `wait4` refuses: another
/// wait has its status already.
const no_child = std.math.maxInt(u64);

/// `waitPid`, and the peak resident set of the ended process in bytes.
fn waitUse(pid: i32, block: bool, peak: *u64) ?u32 {
    var status: i32 = 0;
    var use: linux.rusage = undefined;
    while (true) {
        const rc = linux.wait4(pid, &status, if (block) @as(u32, 0) else @as(u32, linux.W.NOHANG), &use);
        switch (linux.errno(rc)) {
            .SUCCESS => {
                if (rc == 0) return null;
                peak.* = peakBytes(&use);
                return @bitCast(status);
            },
            .INTR => continue,
            else => {
                peak.* = no_child;
                return 0;
            },
        }
    }
}

/// `ru_maxrss` in bytes: macOS counts bytes, and Linux counts KiB.
fn peakBytes(use: *const linux.rusage) u64 {
    const n: u64 = @intCast(@max(0, use.maxrss));
    return if (on_mac) n else n * 1024;
}

/// The result of one `wait4` of `tcl::process status`. A pid that
/// `wait4` refuses (a child that another reaper took) is `gone`: it has
/// no status, and it does not count as an exit of 0.
pub const Reaped = union(enum) { running, done: u32, gone };

fn reapNow(pid: i32, peak: *u64) Reaped {
    var status: i32 = 0;
    var use: linux.rusage = undefined;
    while (true) {
        const rc = linux.wait4(pid, &status, linux.W.NOHANG, &use);
        switch (linux.errno(rc)) {
            .SUCCESS => {
                if (rc == 0) return .running;
                peak.* = peakBytes(&use);
                return .{ .done = @bitCast(status) };
            },
            .INTR => continue,
            else => return .gone,
        }
    }
}

/// The pids of a list word. A word that is no integer, or that is
/// outside the range of a pid, gives a Tcl error and no panic.
fn pidArgs(it: *Interp, word: Value) Error![]i32 {
    const a = it.alloc();
    var pids: std.ArrayList(i32) = .empty;
    for (try it.list(word)) |v| {
        const n = try @import("expr.zig").intArg(it, v);
        if (n != .int or n.int < 0 or n.int > std.math.maxInt(i32)) {
            return it.failCode("TCL VALUE PID", "bad process ID \"{s}\"", .{try it.str(v)});
        }
        try pids.append(a, @intCast(n.int));
    }
    return pids.items;
}

/// `status -wait` for one process: polls like the wait loop of `exec`,
/// and checks the compute limit, a cancel, and the time limit of the
/// embedder at each turn. Gives null when the time limit, or the time
/// `end` of the caller, comes first.
fn waitStatus(it: *Interp, r: *ProcRec, end: ?i64) Error!?Reaped {
    const began = nowMs();
    const limit = common.earlier(deadline(it, began), end);
    while (true) {
        switch (reapNow(r.pid, &r.peak)) {
            .running => {},
            else => |got| return got,
        }
        if (it.compute_limit == 0) try it.limitOut();
        if (try it.takeCanceled(false) != 0) return error.TclError;
        if (limit) |l| if (nowMs() >= l) return null;
        var none: [0]sys.Want = .{};
        sys.poll(it.alloc(), &none, 2);
    }
}

const deadline = common.deadline;

pub fn signalName(sig: u32) struct { []const u8, []const u8 } {
    return switch (sig) {
        1 => .{ "SIGHUP", "hangup" },
        2 => .{ "SIGINT", "interrupt" },
        3 => .{ "SIGQUIT", "quit signal" },
        6 => .{ "SIGABRT", "SIGABRT" },
        9 => .{ "SIGKILL", "kill signal" },
        11 => .{ "SIGSEGV", "segmentation violation" },
        13 => .{ "SIGPIPE", "write on pipe with no readers" },
        15 => .{ "SIGTERM", "software termination signal" },
        else => .{ "unknown signal", "unknown signal" },
    };
}

/// Waits for the processes and builds the error text of Tcl. Gives
/// true when the pipeline failed. `text` gets the error output.
fn finish(it: *Interp, st: Started, text: *std.ArrayList(u8), ignore_err: bool) Error!bool {
    const a = it.alloc();
    const limit = deadline(it, st.start);
    var failed = false;
    var timed_out = st.timed_out;
    var any_info = false;
    var code: ?[]const u8 = null;
    for (st.pids) |pid| {
        var status: ?u32 = null;
        var peak: u64 = 0;
        while (true) {
            status = waitUse(pid, limit == null, &peak);
            if (status != null) break;
            if (nowMs() >= limit.?) {
                timed_out = true;
                treeKill(&st.tree, st.pids);
                status = waitUse(pid, true, &peak);
                break;
            }
            var none: [0]sys.Want = .{};
            sys.poll(a, &none, 2);
        }
        // `ztcl::process wait` or `tcl::process status` on the pid of a
        // channel has its status, and the record keeps it for `close`.
        const old = if (peak == no_child) findProc(it, pid) else null;
        const s = if (old) |r| r.status orelse 0 else status.?;
        recordStatus(it, pid, s, peak);
        if (s & 0x7f == 0) {
            const exit_code = (s >> 8) & 0xff;
            if (exit_code != 0) {
                failed = true;
                code = try std.fmt.allocPrint(a, "CHILDSTATUS {d} {d}", .{ pid, exit_code });
            }
        } else {
            failed = true;
            const name, const msg = signalName(s & 0x7f);
            code = try std.fmt.allocPrint(a, "CHILDKILLED {d} {s} {{{s}}}", .{ pid, name, msg });
            if (timed_out) {
                try text.print(a, "child killed: the time limit of {d} ms ended\n", .{it.hosts.exec.timeout_ms});
            } else try text.print(a, "child killed: {s}\n", .{msg});
            any_info = true;
        }
    }
    if (st.err >= 0) {
        _ = linux.lseek(st.err, 0, 0);
        var buf: [4096]u8 = undefined;
        const before = text.items.len;
        while (true) {
            switch (sys.read(st.err, &buf)) {
                .n => |n| if (n > 0) {
                    if (ignore_err) try common.passStderr(it, buf[0..n]) else try text.appendSlice(a, buf[0..n]);
                    continue;
                },
                else => {},
            }
            break;
        }
        sys.close(st.err);
        if (text.items.len > before) {
            any_info = true;
            failed = true;
        }
    }
    if (failed and !any_info) try text.appendSlice(a, "child process exited abnormally\n");
    if (failed) it.err.code = .{ .str = code orelse "NONE" };
    return failed;
}

const stripNewline = common.stripNewline;

fn noVm(it: *Interp) Error {
    return it.failCode("ZTCL EXEC NOVM", "exec -vm and -isolation vm need the vm capability", .{});
}

fn targetFd(t: Target) i32 {
    return switch (t) {
        .fd, .owned => |x| x,
        else => -1,
    };
}

/// The plan as a pipeline of `State.remote`. `in_fd` and `out_fd` are
/// the pipes of a channel, or -1.
fn remotePlan(it: *Interp, plan: *const Plan, in_fd: i32, out_fd: i32) Error!Remote {
    const a = it.alloc();
    const stages = try a.alloc(Stage, plan.cmds.items.len);
    for (plan.cmds.items, stages) |c, *s| {
        try noTilde(it, c.words.items[0]);
        s.* = .{ .argv = c.words.items, .err_too = c.err_too };
    }
    var r: Remote = .{ .stages = stages, .timeout_ms = it.hosts.exec.timeout_ms };
    r.in_fd = if (plan.in == .none) in_fd else targetFd(plan.in);
    r.out_fd = if (plan.out == .none) out_fd else targetFd(plan.out);
    r.err_to_out = plan.err == .to_out;
    r.err_fd = targetFd(plan.err);
    // In the background the outputs with no target go to the outputs of
    // the host, as for a process of the host.
    if (plan.background) {
        if (r.out_fd < 0) r.out_fd = 1;
        if (r.err_fd < 0 and !r.err_to_out) r.err_fd = 2;
    }
    return r;
}

/// The error text and code of Tcl for the end of a job. Gives true when
/// the pipeline failed. `text` gets the error output.
fn remoteFailed(it: *Interp, end: *const End, text: *std.ArrayList(u8), ignore_err: bool) Error!bool {
    const a = it.alloc();
    var failed = false;
    var any_info = false;
    var code: ?[]const u8 = null;
    for (end.codes, 0..) |c, k| {
        const pid = if (k < end.pids.len) end.pids[k] else 0;
        if (c > 0) {
            failed = true;
            code = try std.fmt.allocPrint(a, "CHILDSTATUS {d} {d}", .{ pid, c });
        } else if (c < 0) {
            failed = true;
            const name, const msg = signalName(@intCast(-c));
            code = try std.fmt.allocPrint(a, "CHILDKILLED {d} {s} {{{s}}}", .{ pid, name, msg });
            if (end.timed_out) {
                try text.print(a, "child killed: the time limit of {d} ms ended\n", .{end.timeout_ms});
            } else try text.print(a, "child killed: {s}\n", .{msg});
            any_info = true;
        }
    }
    if (end.err.len > 0 and ignore_err) try common.passStderr(it, end.err);
    if (end.err.len > 0 and !ignore_err) {
        try text.appendSlice(a, end.err);
        any_info = true;
        failed = true;
    }
    if (failed and !any_info) try text.appendSlice(a, "child process exited abnormally\n");
    if (failed) it.err.code = .{ .str = code orelse "NONE" };
    return failed;
}

fn pidList(it: *Interp, pids: []const i32) Error!Value {
    var out: std.ArrayList(Value) = .empty;
    for (pids) |p| try out.append(it.alloc(), .{ .int = p });
    return value.wrapList(it.alloc(), out.items);
}

/// `exec -vm VM` and `exec -isolation vm`: the pipeline in a guest.
fn startJob(it: *Interp, where: *const Where, r: *const Remote) Error!Job {
    if (where.vm) |name| return (it.execs.remote orelse return noVm(it))(it, name, r);
    return (it.execs.fresh orelse return noVm(it))(it, where.create.items, r);
}

fn runRemote(it: *Interp, where: *const Where, plan: *Plan) Error!Value {
    const a = it.alloc();
    const r = try remotePlan(it, plan, -1, -1);
    const job = try startJob(it, where, &r);
    closePlan(plan);
    if (plan.background) {
        if (!job.vt.detach(job.ctx)) {
            job.vt.kill(job.ctx);
            job.vt.free(job.ctx);
            return it.fail("couldn't start a thread for the pipeline", .{});
        }
        try it.execs.jobs.append(a, job);
        return pidList(it, job.pids);
    }
    defer job.vt.free(job.ctx);
    const end = job.vt.wait(job.ctx);
    var text: std.ArrayList(u8) = .empty;
    try text.appendSlice(a, end.out);
    try it.memCheck();
    const failed = try remoteFailed(it, end, &text, plan.ignore_err);
    const res = if (plan.keep_newline) text.items else stripNewline(text.items);
    if (failed) {
        it.result = .{ .str = res };
        return error.TclError;
    }
    return .{ .str = res };
}

fn cmdExec(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    const a = it.alloc();
    sweep(it);
    if (it.execs.autopurge) purgeEnded(it, null);
    var plan: Plan = .{};
    var where: Where = .{};
    var encoding: ?[]const u8 = null;
    var i: usize = 1;
    while (i < argv.len) : (i += 1) {
        const o = try it.str(argv[i]);
        if (o.len == 0 or o[0] != '-') break;
        if (eql(o, "-ignorestderr")) {
            plan.ignore_err = true;
        } else if (eql(o, "-keepnewline")) {
            plan.keep_newline = true;
        } else if (it.tcl9() and eql(o, "-encoding")) {
            // Tcl 9.1: the encoding of the output (TIP 716).
            i += 1;
            if (i >= argv.len) return it.fail("No value given for option -encoding", .{});
            encoding = try it.str(argv[i]);
            try enc.need(it, encoding.?);
        } else if (eql(o, "--")) {
            i += 1;
            break;
        } else {
            const used = try whereOption(it, &where, argv, i);
            // The text of tclsh for the release: the Tcl suite compares
            // it (exec-14.3). The options of ztcl, -isolation and -vm,
            // are in the reference of `exec`.
            if (used == 0) {
                const list: []const u8 = if (it.tcl == .v8_6) "-ignorestderr, -keepnewline, or --" else "-ignorestderr, -keepnewline, -encoding, or --";
                return it.failCode("TCL LOOKUP INDEX option", "bad option \"{s}\": must be {s}", .{ o, list });
            }
            i += used - 1;
        }
    }
    if (i >= argv.len) return it.wrongArgs("exec ?-option ...? arg ?arg ...?");
    const words = try a.alloc([]const u8, argv.len - i);
    for (argv[i..], words) |v, *w| w.* = try it.str(v);
    plan.isolated = where.isolated();
    try checkWhere(it, &where);
    parse(it, words, &plan, false) catch |e| {
        closePlan(&plan);
        return e;
    };
    errdefer closePlan(&plan);
    if (where.isolated()) return runRemote(it, &where, &plan);
    if (plan.background) {
        const st = try start(it, &plan, false, false);
        try it.execs.groups.append(a, .{ .tree = st.tree, .pids = st.pids, .start = st.start, .background = true });
        var out: std.ArrayList(Value) = .empty;
        for (st.pids) |p| {
            try out.append(a, .{ .int = p });
            try it.execs.procs.append(a, .{ .pid = p });
        }
        return value.wrapList(a, out.items);
    }
    var st = try start(it, &plan, true, false);
    var text: std.ArrayList(u8) = .empty;
    if (st.out >= 0) {
        // The output of the last program, until its end or the limit.
        const limit = deadline(it, st.start);
        var buf: [16384]u8 = undefined;
        while (true) {
            if (limit) |l| {
                const left = l - nowMs();
                if (left <= 0) {
                    treeKill(&st.tree, st.pids);
                    st.timed_out = true;
                    break;
                }
                var w = [_]sys.Want{.{ .fd = st.out, .read = true }};
                sys.poll(a, &w, @intCast(@min(left, 1000)));
                if (!w[0].can_read) continue;
            }
            switch (sys.read(st.out, &buf)) {
                .n => |n| if (n > 0) {
                    try text.appendSlice(a, buf[0..n]);
                    if (!it.overLimit()) continue;
                    treeKill(&st.tree, st.pids);
                },
                else => {},
            }
            break;
        }
        sys.close(st.out);
    }
    const failed = finish(it, st, &text, plan.ignore_err) catch |e| {
        try settle(it, st.tree, st.start);
        return e;
    };
    try settle(it, st.tree, st.start);
    // Tcl 9.1 decodes the output with the system encoding when no -encoding is given.
    const out_enc = encoding orelse (if (it.tcl9()) it.sys_encoding else null);
    const out = if (out_enc) |e| try enc.decodeBytes(it, e, text.items) else text.items;
    const res = if (plan.keep_newline) out else stripNewline(out);
    if (failed) {
        it.result = .{ .str = res };
        return error.TclError;
    }
    return .{ .str = res };
}

/// `open "|command"`: a channel on a pipeline.
pub fn openPipeline(it: *Interp, command: []const u8, readable: bool, writable: bool) Error!Value {
    const a = it.alloc();
    sweep(it);
    const list = try it.list(.{ .str = command });
    if (list.len == 0) return it.fail("illegal use of | or |& in command", .{});
    // The options of ztcl before the words, as for `exec`, and `--`.
    var where: Where = .{};
    var first: usize = 0;
    while (first < list.len) {
        if (eql(try it.str(list[first]), "--")) {
            first += 1;
            break;
        }
        const used = try whereOption(it, &where, list, first);
        if (used == 0) break;
        first += used;
    }
    if (first >= list.len) return it.fail("illegal use of | or |& in command", .{});
    const words = try a.alloc([]const u8, list.len - first);
    for (list[first..], words) |v, *w| w.* = try it.str(v);
    var plan: Plan = .{ .isolated = where.isolated() };
    try checkWhere(it, &where);
    parse(it, words, &plan, true) catch |e| {
        closePlan(&plan);
        return e;
    };
    errdefer closePlan(&plan);
    // `open |cmd &` has no background mode: the & is an argument of the
    // command, and the pids stay for close, as in Tcl_OpenCommandChannel
    // and TclCreatePipeline (generic/tclIOCmd.c, unix/tclUnixPipe.c).
    if (readable and plan.out != .none) return it.failCode("TCL OPERATION EXEC BADREDIRECT", "can't read output from command: standard output was redirected", .{});
    if (writable and plan.in != .none) return it.failCode("TCL OPERATION EXEC BADREDIRECT", "can't write input to command: standard input was redirected", .{});
    if (where.isolated()) return openRemote(it, &where, &plan, readable, writable);
    const st = try start(it, &plan, readable, writable);
    const c = try chan.adopt(it, "file", if (readable) st.out else st.in, readable, writable);
    c.kind = .pipe;
    if (readable and writable) c.wfd = st.in;
    c.pids = st.pids;
    for (st.pids) |p| try it.execs.procs.append(it.alloc(), .{ .pid = p });
    c.err_fd = st.err;
    c.started = st.start;
    c.tree = st.tree;
    return .{ .str = c.name };
}

/// `open "|-vm VM ..."`: a channel on a pipeline in a guest. The
/// channel has the host end of a pipe, and the thread of the job copies
/// between the other end and the programs.
fn openRemote(it: *Interp, where: *const Where, plan: *Plan, readable: bool, writable: bool) Error!Value {
    var out_p: [2]i32 = .{ -1, -1 };
    var in_p: [2]i32 = .{ -1, -1 };
    if (readable) out_p = try pipe(it);
    errdefer for (out_p) |x| if (x >= 0) sys.close(x);
    if (writable) in_p = try pipe(it);
    errdefer for (in_p) |x| if (x >= 0) sys.close(x);
    const r = try remotePlan(it, plan, in_p[0], out_p[1]);
    const job = try startJob(it, where, &r);
    closePlan(plan);
    // The job has its own copies of the ends of the programs.
    if (out_p[1] >= 0) sys.close(out_p[1]);
    if (in_p[0] >= 0) sys.close(in_p[0]);
    out_p[1] = -1;
    in_p[0] = -1;
    if (!job.vt.detach(job.ctx)) {
        job.vt.kill(job.ctx);
        job.vt.free(job.ctx);
        return it.fail("couldn't start a thread for the pipeline", .{});
    }
    const c = try chan.adopt(it, "file", if (readable) out_p[0] else in_p[1], readable, writable);
    c.kind = .pipe;
    if (readable and writable) c.wfd = in_p[1];
    c.pids = job.pids;
    c.job = job;
    c.started = nowMs();
    return .{ .str = c.name };
}

/// Waits for the job of a pipeline channel that closed.
fn reapRemote(it: *Interp, c: *chan.Channel, job: Job) Error!void {
    c.job = null;
    if (!c.blocking) {
        try it.execs.jobs.append(it.alloc(), job);
        return;
    }
    defer job.vt.free(job.ctx);
    const end = job.vt.wait(job.ctx);
    var text: std.ArrayList(u8) = .empty;
    if (try remoteFailed(it, end, &text, false)) {
        it.result = .{ .str = stripNewline(text.items) };
        return error.TclError;
    }
}

/// Waits for the processes of a pipeline channel that closed.
pub fn reap(it: *Interp, c: *chan.Channel) Error!void {
    if (c.job) |job| return reapRemote(it, c, job);
    var text: std.ArrayList(u8) = .empty;
    const st: Started = .{ .pids = @constCast(c.pids), .err = c.err_fd, .start = c.started, .tree = c.tree };
    // A channel that does not block does not wait for its processes.
    if (!c.blocking) {
        try it.execs.groups.append(it.alloc(), .{ .tree = c.tree, .pids = c.pids, .start = c.started });
        if (c.err_fd >= 0) sys.close(c.err_fd);
        return;
    }
    const failed = finish(it, st, &text, false) catch |e| {
        try settle(it, st.tree, st.start);
        return e;
    };
    try settle(it, st.tree, st.start);
    if (failed) {
        it.result = .{ .str = stripNewline(text.items) };
        return error.TclError;
    }
}

/// Ends the processes of a pipeline channel with no wait for output.
pub fn abandon(c: *chan.Channel) void {
    if (c.job) |job| {
        job.vt.kill(job.ctx);
        job.vt.free(job.ctx);
        c.job = null;
        return;
    }
    treeKill(&c.tree, c.pids);
    for (c.pids) |p| _ = waitPid(p, true);
    treeClose(&c.tree);
    if (c.err_fd >= 0) sys.close(c.err_fd);
}

/// Collects the trees that ended, and kills each tree that is past the
/// time limit.
pub fn sweep(it: *Interp) void {
    var k: usize = 0;
    while (k < it.execs.jobs.items.len) {
        const j = it.execs.jobs.items[k];
        if (j.vt.done(j.ctx)) {
            j.vt.free(j.ctx);
            _ = it.execs.jobs.orderedRemove(k);
        } else k += 1;
    }
    var i: usize = 0;
    while (i < it.execs.groups.items.len) {
        const g = &it.execs.groups.items[i];
        var live = false;
        const late = if (deadline(it, g.start)) |l| nowMs() >= l else false;
        if (late) treeKill(&g.tree, g.pids);
        for (g.pids) |p| {
            // The group stays live while a wait gives no status. A pid
            // that was collected before gives an error, which counts
            // as ended.
            var peak: u64 = 0;
            if (waitUse(p, late, &peak)) |st| recordStatus(it, p, st, peak) else live = true;
        }
        // A process below the programs keeps the tree live.
        if (!late and treeLive(&g.tree)) live = true;
        if (live) {
            i += 1;
        } else {
            treeClose(&g.tree);
            _ = it.execs.groups.orderedRemove(i);
        }
    }
}

/// Kills each tree when the interpreter ends.
pub fn abandonAll(it: *Interp) void {
    for (it.execs.jobs.items) |j| {
        j.vt.kill(j.ctx);
        j.vt.free(j.ctx);
    }
    it.execs.jobs = .empty;
    for (it.execs.groups.items) |*g| {
        if (g.background and it.hosts.exec.keep_background) {
            treeRelease(&g.tree);
            continue;
        }
        treeKill(&g.tree, g.pids);
        for (g.pids) |p| _ = waitPid(p, true);
        treeClose(&g.tree);
    }
    it.execs.groups = .empty;
}

/// Keeps the record of an ended process in the ring of `State.ended`. With
/// no memory for it, the record is lost, and `ztcl::process wait` gives
/// the error of an unknown process.
fn keepEnded(it: *Interp, r: ProcRec) void {
    const e = &it.execs.ended;
    var kept = r;
    kept.handle = null;
    if (e.items.len < ended_max) {
        e.append(it.alloc(), kept) catch return;
    } else e.items[it.execs.ended_at] = kept;
    it.execs.ended_at = (it.execs.ended_at + 1) % ended_max;
}

/// Drops the ended processes of `tcl::process`; `only` limits it to the
/// pids of that list.
pub fn purgeEnded(it: *Interp, only: ?[]const i32) void {
    const l = &it.execs.procs;
    var i: usize = 0;
    while (i < l.items.len) {
        const r = &l.items[i];
        if (r.status == null) {
            if (process_ops.ended(r)) |st| r.status = st;
        }
        const wanted = if (only) |o| std.mem.indexOfScalar(i32, o, r.pid) != null else true;
        if (r.status != null and wanted) {
            keepEnded(it, r.*);
            process_ops.release(r);
            _ = l.orderedRemove(i);
        } else i += 1;
    }
}

/// The status value of `tcl::process status` for a wait status: `0`, or
/// `1 message errorCode` (tclPipe.c, TclProcessWait).
fn statusValue(it: *Interp, pid: i32, st: u32) Error!Value {
    const a = it.alloc();
    if (st & 0x7f == 0) {
        const code = (st >> 8) & 0xff;
        if (code == 0) return .{ .int = 0 };
        return value.newList(a, &.{ .{ .int = 1 }, .{ .str = "child process exited abnormally" }, .{ .str = try std.fmt.allocPrint(a, "CHILDSTATUS {d} {d}", .{ pid, code }) } });
    }
    const name, const msg = signalName(st & 0x7f);
    return value.newList(a, &.{ .{ .int = 1 }, .{ .str = try std.fmt.allocPrint(a, "child killed: {s}", .{msg}) }, .{ .str = try std.fmt.allocPrint(a, "CHILDKILLED {d} {s} {{{s}}}", .{ pid, name, msg }) } });
}

const ProcSub = enum { autopurge, list, purge, status };

/// `tcl::process` of Tcl 9.1 (tclPipe.c, ProcessCmd and its helpers):
/// `autopurge`, `list`, `purge`, and `status` for the processes of
/// `exec ... &`.
pub fn cmdProcess(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("tcl::process subcommand ?arg ...?");
    const a = it.alloc();
    const sub = try @import("tcl9.zig").pick(it, ProcSub, try it.str(argv[1]), .{ .code = "TCL LOOKUP SUBCOMMAND" });
    const procs = &it.execs.procs;
    switch (sub) {
        .autopurge => {
            if (argv.len > 3) return it.wrongArgs("tcl::process autopurge ?flag?");
            if (argv.len == 3) it.execs.autopurge = try @import("expr.zig").truthy(it, argv[2]);
            return .{ .int = @intFromBool(it.execs.autopurge) };
        },
        .list => {
            if (argv.len != 2) return it.wrongArgs("tcl::process list");
            var out: std.ArrayList(Value) = .empty;
            for (procs.items) |r| try out.append(a, .{ .int = r.pid });
            return value.wrapList(a, out.items);
        },
        .purge => {
            if (argv.len > 3) return it.wrongArgs("tcl::process purge ?pids?");
            var only: ?[]i32 = null;
            if (argv.len == 3) {
                only = try pidArgs(it, argv[2]);
            }
            purgeEnded(it, only);
            return Value.empty;
        },
        .status => {
            var i: usize = 2;
            var wait = false;
            while (i < argv.len) : (i += 1) {
                const o = try it.str(argv[i]);
                if (o.len == 0 or o[0] != '-') break;
                if (eql(o, "--")) {
                    i += 1;
                    break;
                }
                if (std.mem.startsWith(u8, "-wait", o) and o.len > 1) {
                    wait = true;
                } else return it.failWord("TCL LOOKUP INDEX switches", o, "bad switches \"{s}\": must be -wait or --", .{o});
            }
            if (argv.len - i > 1) return it.wrongArgs("::tcl::process::status ?switches? ?pids?");
            var only: ?[]i32 = null;
            if (i < argv.len) {
                only = try pidArgs(it, argv[i]);
            }
            var out: std.ArrayList(Value) = .empty;
            for (procs.items) |*r| {
                if (only) |o| if (std.mem.indexOfScalar(i32, o, r.pid) == null) continue;
                if (r.status == null) {
                    const got: ?Reaped = if (wait) try process_ops.wait(it, r) else process_ops.now(r);
                    if (got) |g| switch (g) {
                        .done => |st| r.status = st,
                        .running => {},
                        .gone => return it.failCode("TCL OPERATION PROCESS", "error waiting for process {d}", .{r.pid}),
                    };
                }
                try out.append(a, .{ .int = r.pid });
                try out.append(a, if (r.status) |st| try process_ops.status(it, r.pid, st) else Value.empty);
            }
            return value.wrapList(a, out.items);
        },
    }
}

/// The record of a process of `exec ... &` or `open "|..."`: the one of
/// `tcl::process`, else the newest of the ring.
fn findProc(it: *Interp, pid: i32) ?*ProcRec {
    const live = it.execs.procs.items;
    var i = live.len;
    while (i > 0) {
        i -= 1;
        if (live[i].pid == pid) return &live[i];
    }
    const ring = it.execs.ended.items;
    for (0..ring.len) |k| {
        const r = &ring[(it.execs.ended_at + 2 * ring.len - 1 - k) % ring.len];
        if (r.pid == pid) return r;
    }
    return null;
}

/// `ztcl::process wait ?-timeout MS? PID`: waits for a process of `exec
/// ... &` or `open "|..."`. Gives a dict with its end and its peak
/// resident set (`getrusage` on Linux and macOS, the peak working set on
/// Windows). A process that ended before the last `exec` keeps its record
/// in `State.ended`, so the order of the ends has no effect.
pub fn cmdWait(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("ztcl::process subcommand ?arg ...?");
    const Sub = enum { wait };
    _ = try @import("tcl9.zig").pick(it, Sub, try it.str(argv[1]), .{ .code = "TCL LOOKUP SUBCOMMAND" });
    const usage = "ztcl::process wait ?-timeout ms? pid";
    if (argv.len != 3 and argv.len != 5) return it.wrongArgs(usage);
    var end: ?i64 = null;
    if (argv.len == 5) {
        const o = try it.str(argv[2]);
        if (!eql(o, "-timeout")) return it.failWord("TCL LOOKUP INDEX option", o, "bad option \"{s}\": must be -timeout", .{o});
        end = process_ops.clock() +| @max(0, try it.int(argv[3]));
    }
    const pids = try pidArgs(it, argv[argv.len - 1]);
    if (pids.len != 1) return it.wrongArgs(usage);
    const pid = pids[0];
    const r = findProc(it, pid) orelse return it.failCode("ZTCL PROCESS PID", "no record of the process {d}: it is no process of `exec ... &` or `open \"|...\"` of this interpreter, or {d} others ended after it", .{ pid, ended_max });
    if (r.status == null) {
        if (try process_ops.waitUntil(it, r, end)) |got| switch (got) {
            .done => |st| r.status = st,
            .running => {},
            .gone => r.gone = true,
        };
    }
    if (r.gone) return it.failCode("ZTCL PROCESS PID", "the status of the process {d} is lost: something else waited for it", .{pid});
    const a = it.alloc();
    const st = r.status orelse return value.newList(a, &.{ .{ .str = "state" }, .{ .str = "running" } });
    const killed = supported and st & 0x7f != 0;
    const how: [4]Value = if (killed)
        .{ .{ .str = "state" }, .{ .str = "killed" }, .{ .str = "signal" }, .{ .str = signalName(st & 0x7f)[0] } }
    else
        .{ .{ .str = "state" }, .{ .str = "exited" }, .{ .str = "code" }, .{ .int = if (supported) (st >> 8) & 0xff else st } };
    return value.newList(a, &(how ++ [_]Value{ .{ .str = "peak" }, .{ .int = @intCast(r.peak) } }));
}

fn cmdPid(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len > 2) return it.wrongArgs("pid ?channelId?");
    if (argv.len == 1) return .{ .int = linux.getpid() };
    const name = try it.str(argv[1]);
    const c = chan.lookup(it, name) orelse return it.failCode(try std.fmt.allocPrint(it.alloc(), "TCL LOOKUP CHANNEL {s}", .{name}), "can not find channel named \"{s}\"", .{name});
    var out: std.ArrayList(Value) = .empty;
    for (c.pids) |p| try out.append(it.alloc(), .{ .int = p });
    return value.wrapList(it.alloc(), out.items);
}

/// `auto_execok name`: a list with the one full path that `exec` runs
/// for the program word, or an empty string when `exec` gives an error
/// for it. The lookup is `resolve`, so the `PATH` and the allowlist of
/// the embedder apply, and no result is kept for a later call. The
/// `PATH` is the one that `exec` gives its program: the array `env` as
/// it is now, when the environment came from the host.
fn cmdAutoExecok(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("auto_execok name");
    const word = try it.str(argv[1]);
    if (word.len == 0) return .{ .str = "" };
    const saved_env = try it.useProgramEnv(it.alloc());
    defer it.hosts.exec.env = saved_env;
    const result = it.result;
    const code = it.err.code;
    const path = resolve(it, word) catch |e| switch (e) {
        error.TclError => {
            it.result = result;
            it.err.code = code;
            return .{ .str = "" };
        },
        else => return e,
    };
    var out = [1]Value{.{ .str = path }};
    return value.wrapList(it.alloc(), try it.alloc().dupe(Value, &out));
}

pub fn register(it: *Interp) std.mem.Allocator.Error!void {
    try it.register("exec", @import("tape.zig").command(cmdExec));
    try it.register("pid", @import("tape.zig").command(cmdPid));
    try it.register("ztcl::process", @import("tape.zig").command(cmdWait));
    if (it.tcl9()) try it.register("tcl::process", cmdProcess);
    try it.register("auto_execok", @import("tape.zig").command(cmdAutoExecok));
}
