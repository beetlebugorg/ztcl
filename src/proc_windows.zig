//! The optional `exec` command, `pid`, and command pipelines on Windows
//! (capability `exec`). The plan is `docs/dev/exec-windows.md`. The
//! other platforms use `proc.zig`, and this file has the same public
//! names.
//!
//! WARNING: a process is outside the root folder of `file` and outside
//! each limit of the interpreter. A script with `exec` has the full
//! power of the user that runs the embedder. This capability is not
//! sandboxed.
//!
//! The words follow the rules of `proc.zig`: `|` and `|&` separate the
//! programs, the `<`, `<<`, `<@`, `>`, `>>`, `2>`, `>&`, `>@`, `2>@`,
//! and `2>@1` forms redirect, and a last word `&` runs the pipeline in
//! the background.
//!
//! `resolve` gives each program one full host path before any process
//! starts. A bare name goes through the system folder, the Windows
//! folder, and each folder of the `PATH` of `exec_host.env`, in this
//! order as in Tcl, with each extension of its `PATHEXT` (or
//! `.COM;.EXE`), and each folder must be a full path. Tcl looks in the
//! working folder first, and ztcl does not. The
//! path of an open of the file comes from `GetFinalPathNameByHandleW`,
//! so links and junctions are resolved. The allowlist compares that
//! path with no regard to case, and the child runs only that path. A
//! `.bat` or `.cmd` file is refused: `cmd.exe` runs it and reads its
//! arguments with its own rules, so an argument can hold a command. A
//! file below the root folder runs only when `allow_root` names it.
//!
//! The command line of each program follows the rules of the C runtime
//! of Microsoft: an argument with a space, a tab, or a quote goes in
//! quotes, a quote gets a backslash, and the backslashes before a quote
//! double. The environment block is `exec_host.env` in UTF-16, sorted
//! by name with no regard to case, with `SYSTEMROOT` of the system when
//! the list has none: Winsock of the child needs it to open a socket. `CreateProcessW` gets the attribute
//! `PROC_THREAD_ATTRIBUTE_HANDLE_LIST`, so a child inherits its three
//! standard handles and no other handle, and `CREATE_SUSPENDED`, so the
//! child joins the Job Object of its pipeline before it runs. With no
//! console in the parent, a child has `CREATE_NO_WINDOW`, so no console
//! window opens.
//!
//! Each pipeline is one Job Object with
//! `JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE`. Each process that a child
//! starts is in the job too. The kill of a tree is `TerminateJobObject`
//! with the code 137, and a process with that code after a kill is
//! `CHILDKILLED pid SIGKILL`. The error output and the text of `<<` use
//! a temporary file with `FILE_FLAG_DELETE_ON_CLOSE`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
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

/// Windows with the channels of `sys.zig`: x86-64.
pub const supported = builtin.os.tag == .windows and sys.supported;

const HANDLE = *anyopaque;
const BOOL = i32;
const DWORD = u32;

const SECURITY_ATTRIBUTES = extern struct { nLength: DWORD = @sizeOf(SECURITY_ATTRIBUTES), lpSecurityDescriptor: ?*anyopaque = null, bInheritHandle: BOOL = 0 };
const STARTUPINFOW = extern struct {
    cb: DWORD = 0,
    lpReserved: ?[*:0]u16 = null,
    lpDesktop: ?[*:0]u16 = null,
    lpTitle: ?[*:0]u16 = null,
    dwX: DWORD = 0,
    dwY: DWORD = 0,
    dwXSize: DWORD = 0,
    dwYSize: DWORD = 0,
    dwXCountChars: DWORD = 0,
    dwYCountChars: DWORD = 0,
    dwFillAttribute: DWORD = 0,
    dwFlags: DWORD = 0,
    wShowWindow: u16 = 0,
    cbReserved2: u16 = 0,
    lpReserved2: ?*u8 = null,
    hStdInput: ?HANDLE = null,
    hStdOutput: ?HANDLE = null,
    hStdError: ?HANDLE = null,
};
const STARTUPINFOEXW = extern struct { info: STARTUPINFOW, attrs: ?*anyopaque };
const PROCESS_INFORMATION = extern struct { hProcess: HANDLE, hThread: HANDLE, dwProcessId: DWORD, dwThreadId: DWORD };
const BASIC_LIMIT = extern struct {
    PerProcessUserTimeLimit: i64 = 0,
    PerJobUserTimeLimit: i64 = 0,
    LimitFlags: DWORD = 0,
    MinimumWorkingSetSize: usize = 0,
    MaximumWorkingSetSize: usize = 0,
    ActiveProcessLimit: DWORD = 0,
    Affinity: usize = 0,
    PriorityClass: DWORD = 0,
    SchedulingClass: DWORD = 0,
};
const EXTENDED_LIMIT = extern struct {
    basic: BASIC_LIMIT = .{},
    io: [6]u64 = @splat(0),
    ProcessMemoryLimit: usize = 0,
    JobMemoryLimit: usize = 0,
    PeakProcessMemoryUsed: usize = 0,
    PeakJobMemoryUsed: usize = 0,
};
const ACCOUNTING = extern struct {
    TotalUserTime: i64 = 0,
    TotalKernelTime: i64 = 0,
    ThisPeriodTotalUserTime: i64 = 0,
    ThisPeriodTotalKernelTime: i64 = 0,
    TotalPageFaultCount: DWORD = 0,
    TotalProcesses: DWORD = 0,
    ActiveProcesses: DWORD = 0,
    TotalTerminatedProcesses: DWORD = 0,
};

comptime {
    if (@sizeOf(usize) == 8) {
        std.debug.assert(@sizeOf(STARTUPINFOW) == 104);
        std.debug.assert(@sizeOf(STARTUPINFOEXW) == 112);
        std.debug.assert(@sizeOf(EXTENDED_LIMIT) == 144);
        std.debug.assert(@sizeOf(ACCOUNTING) == 48);
    }
}

extern "kernel32" fn CreatePipe(r: *HANDLE, w: *HANDLE, sa: ?*SECURITY_ATTRIBUTES, size: DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn SetHandleInformation(h: HANDLE, mask: DWORD, flags: DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn CreateProcessW(app: ?[*:0]const u16, cmd: ?[*:0]u16, pa: ?*anyopaque, ta: ?*anyopaque, inherit: BOOL, flags: DWORD, env: ?*anyopaque, cwd: ?[*:0]const u16, si: *STARTUPINFOEXW, pi: *PROCESS_INFORMATION) callconv(.winapi) BOOL;
extern "kernel32" fn InitializeProcThreadAttributeList(list: ?*anyopaque, count: DWORD, flags: DWORD, size: *usize) callconv(.winapi) BOOL;
extern "kernel32" fn UpdateProcThreadAttribute(list: *anyopaque, flags: DWORD, attr: usize, val: *const anyopaque, size: usize, prev: ?*anyopaque, ret: ?*usize) callconv(.winapi) BOOL;
extern "kernel32" fn DeleteProcThreadAttributeList(list: *anyopaque) callconv(.winapi) void;
extern "kernel32" fn CreateJobObjectW(sa: ?*anyopaque, name: ?[*:0]const u16) callconv(.winapi) ?HANDLE;
extern "kernel32" fn SetInformationJobObject(job: HANDLE, class: c_int, info: *const anyopaque, len: DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn QueryInformationJobObject(job: HANDLE, class: c_int, info: *anyopaque, len: DWORD, ret: ?*DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn AssignProcessToJobObject(job: HANDLE, proc: HANDLE) callconv(.winapi) BOOL;
extern "kernel32" fn TerminateJobObject(job: HANDLE, code: u32) callconv(.winapi) BOOL;
extern "kernel32" fn TerminateProcess(proc: HANDLE, code: u32) callconv(.winapi) BOOL;
extern "kernel32" fn ResumeThread(h: HANDLE) callconv(.winapi) DWORD;
extern "kernel32" fn CloseHandle(h: HANDLE) callconv(.winapi) BOOL;
extern "kernel32" fn GetCurrentProcess() callconv(.winapi) HANDLE;
extern "kernel32" fn DuplicateHandle(src_proc: HANDLE, src: HANDLE, dst_proc: HANDLE, dst: *HANDLE, access: DWORD, inherit: BOOL, options: DWORD) callconv(.winapi) BOOL;
const DUPLICATE_SAME_ACCESS: DWORD = 2;
extern "kernel32" fn WaitForSingleObject(h: HANDLE, ms: DWORD) callconv(.winapi) DWORD;
extern "kernel32" fn GetExitCodeProcess(h: HANDLE, code: *DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) DWORD;
extern "kernel32" fn GetTickCount64() callconv(.winapi) u64;
extern "kernel32" fn GetStdHandle(which: DWORD) callconv(.winapi) ?HANDLE;
extern "kernel32" fn GetSystemWindowsDirectoryW(buf: [*]u16, size: u32) callconv(.winapi) u32;
extern "kernel32" fn GetConsoleWindow() callconv(.winapi) ?HANDLE;
extern "kernel32" fn CreateFileW(name: [*:0]const u16, access: DWORD, share: DWORD, sa: ?*SECURITY_ATTRIBUTES, disp: DWORD, flags: DWORD, tmpl: ?HANDLE) callconv(.winapi) HANDLE;
extern "kernel32" fn GetFinalPathNameByHandleW(h: HANDLE, buf: [*]u16, len: DWORD, flags: DWORD) callconv(.winapi) DWORD;
extern "kernel32" fn GetFileAttributesW(name: [*:0]const u16) callconv(.winapi) DWORD;
extern "kernel32" fn GetTempPathW(len: DWORD, buf: [*]u16) callconv(.winapi) DWORD;
extern "kernel32" fn GetTempFileNameW(dir: [*:0]const u16, prefix: [*:0]const u16, unique: u32, out: [*]u16) callconv(.winapi) u32;
extern "kernel32" fn GetSystemDirectoryW(buf: [*]u16, len: u32) callconv(.winapi) u32;
extern "kernel32" fn GetLastError() callconv(.winapi) DWORD;
extern "kernel32" fn Sleep(ms: DWORD) callconv(.winapi) void;
extern "kernel32" fn ClosePseudoConsole(pc: HANDLE) callconv(.winapi) void;

const invalid: HANDLE = @ptrFromInt(std.math.maxInt(usize));
const HANDLE_FLAG_INHERIT = 0x1;
const CREATE_SUSPENDED = 0x4;
const CREATE_UNICODE_ENVIRONMENT = 0x400;
const EXTENDED_STARTUPINFO_PRESENT = 0x80000;
const CREATE_NO_WINDOW = 0x08000000;
const STARTF_USESTDHANDLES = 0x100;
const PROC_THREAD_ATTRIBUTE_HANDLE_LIST = 0x20002;
const PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE = 0x20016;
const JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE = 0x2000;
const generic_read = 0x80000000;
const generic_write = 0x40000000;
const share_all = 0x7;
const open_existing = 3;
const create_always = 2;
const file_flag_backup_semantics = 0x02000000;
const file_flag_delete_on_close = 0x04000000;
const file_attribute_temporary = 0x100;
const file_attribute_directory = 0x10;
const invalid_attributes = 0xffffffff;
/// The exit code of a process that the kill of its tree ended.
pub const kill_code: u32 = 137;

pub const Host = struct {
    /// The host programs that a script can run. An entry with no `/`,
    /// `\`, or `:` is a bare name: the word of the script must be that
    /// name, with no regard to case. Another entry is a full host path,
    /// and it matches each word that resolves to the same file. Null
    /// allows each host program. No entry matches a file below the root
    /// folder.
    allow: ?[]const []const u8 = null,
    /// The files below the root folder that a script can run, as full
    /// paths of the script, for example `/tool.exe`.
    allow_root: []const []const u8 = &.{},
    /// The longest run time of a pipeline in milliseconds. 0 is no limit.
    timeout_ms: u32 = 0,
    /// The environment of each program: `NAME=value` strings. A program
    /// of Windows often needs `SystemRoot`.
    env: []const [:0]const u8 = &.{},
    /// `env` is the whole environment also when it is empty. False: an
    /// empty `env` gets the environment of the host when the interpreter
    /// gets `exec`.
    env_given: bool = false,
    /// A pipeline of `&` keeps running when the interpreter ends, as in
    /// tclsh (exec.test 11.5). The `ztcl` program turns it on when it acts
    /// as tclsh; else `abandonAll` kills it.
    keep_background: bool = false,
};

pub const State = struct {
    /// The trees of the pipelines that can still have a process.
    groups: std.ArrayList(Group) = .empty,
    /// The start of a program on a PTY in a new guest (`ztcl::pty spawn
    /// -isolation vm`), which `microvm.zig` sets with the `vm` capability.
    pty_fresh: ?@import("proc.zig").PtyFreshFn = null,
    /// The processes of `exec ... &` and `open |` for `tcl::process`.
    procs: std.ArrayList(@import("proc.zig").ProcRec) = .empty,
    /// `tcl::process autopurge`: `exec` drops the ended processes.
    autopurge: bool = true,
    /// The ended processes for `ztcl::process wait`, as in `proc.zig`.
    ended: std.ArrayList(@import("proc.zig").ProcRec) = .empty,
    ended_at: usize = 0,
};

/// The job of a program outside the host: a PTY of a guest.
pub const Job = @import("proc.zig").Job;

const Group = struct {
    tree: Tree,
    pids: []const i32,
    start: i64,
    /// A pipeline of `&`.
    background: bool = false,
};

/// The process tree of one pipeline: its Job Object and the handle of
/// each program, in the order of `pids`.
pub const Tree = struct {
    job: ?HANDLE = null,
    procs: []const HANDLE = &.{},
    /// The pseudo console of `ztcl::pty`, and its size.
    pty: ?HANDLE = null,
    cols: u16 = 0,
    rows: u16 = 0,
    /// The thread that closes the pseudo console after the end of the
    /// tree, while the channel reads the last output.
    closer: ?std.Thread = null,
    /// True after a kill, so the code 137 is a kill.
    killed: bool = false,
};

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

pub fn nowMs() i64 {
    return @intCast(GetTickCount64());
}

pub fn sleepMs(ms: i32) void {
    Sleep(@intCast(@max(0, ms)));
}

pub fn posix(it: *Interp, e: sys.Errno, what: []const u8) Error {
    const f = sys.win.failOf(e);
    const code = try std.fmt.allocPrint(it.alloc(), "POSIX {s} {{{s}}}", .{ f.name, f.text });
    return it.failCode(code, "{s}{s}", .{ what, f.text });
}

fn lastErrno() sys.Errno {
    return @fromBackingInt(GetLastError());
}

const denied = common.denied;

/// The error of a program that does not run. The path of the program has
/// the separators of Windows, as in Tcl: `exec C:/a/x.exe` gives
/// `couldn't execute "C:\a\x.exe"` (exec-win-2.1 and 3.1 of exec.test).
pub fn cannotRun(it: *Interp, word: []const u8, e: sys.Errno) Error {
    const native = try it.alloc().dupe(u8, word);
    std.mem.replaceScalar(u8, native, '/', '\\');
    return posix(it, e, try std.fmt.allocPrint(it.alloc(), "couldn't execute \"{s}\": ", .{native}));
}

const One = struct {
    words: std.ArrayList([]const u8) = .empty,
    /// True when the error output goes to the next program too.
    err_too: bool = false,
};

const Target = union(enum) {
    none,
    /// A handle that the parent keeps.
    fd: i32,
    /// A handle that the parent closes after the start.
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
};

fn closeTarget(t: Target) void {
    if (t == .owned) sys.close(t.owned);
}

fn closePlan(p: *Plan) void {
    closeTarget(p.in);
    closeTarget(p.out);
    if (p.err == .owned and !(p.out == .owned and p.out.owned == p.err.owned)) closeTarget(p.err);
    p.in = .none;
    p.out = .none;
    p.err = .none;
}

/// The handle of a descriptor. The descriptors 0, 1, and 2 of the
/// standard channels are the standard handles of the process, as in
/// `sys_windows.zig`, so `>@stdout` gives a program the output of the
/// interpreter. A socket descriptor gives its SOCKET, so `<@$sock`
/// gives a program the socket.
pub fn handleOf(fd: i32) HANDLE {
    if (sys.win.socketHandle(fd)) |h| return h;
    return sys.win.handleOf(fd) orelse invalid;
}

fn fdOf(it: *Interp, h: HANDLE) Error!i32 {
    return sys.win.fdOfHandle(h) orelse {
        _ = CloseHandle(h);
        return it.fail("a handle of the system is out of the range of a channel", .{});
    };
}

fn wide(a: std.mem.Allocator, s: []const u8) Error![:0]u16 {
    return std.unicode.wtf8ToWtf16LeAllocZ(a, s) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return std.unicode.wtf8ToWtf16LeAllocZ(a, "") catch error.OutOfMemory,
    };
}

/// A temporary file that the system deletes at its last close, with
/// `text` in it and the offset at its start.
fn memFile(it: *Interp, text: []const u8) Error!i32 {
    var dir: [261]u16 = undefined;
    const n = GetTempPathW(dir.len, &dir);
    if (n == 0 or n >= dir.len) return posix(it, lastErrno(), "couldn't create a temporary file: ");
    dir[n] = 0;
    var name: [261]u16 = undefined;
    if (GetTempFileNameW(dir[0..n :0], std.unicode.utf8ToUtf16LeStringLiteral("ztc"), 0, &name) == 0) return posix(it, lastErrno(), "couldn't create a temporary file: ");
    const h = CreateFileW(@ptrCast(&name), generic_read | generic_write, share_all, null, create_always, file_attribute_temporary | file_flag_delete_on_close, null);
    if (h == invalid) return posix(it, lastErrno(), "couldn't create a temporary file: ");
    const fd = try fdOf(it, h);
    var at: usize = 0;
    while (at < text.len) {
        switch (sys.write(fd, text[at..])) {
            .n => |k| at += k,
            else => break,
        }
    }
    _ = sys.seek(fd, 0, 0);
    return fd;
}

pub const noTilde = common.noTilde;

fn openFile(it: *Interp, path: []const u8, flags: sys.OpenFlags, what: []const u8) Error!i32 {
    const a = it.alloc();
    try noTilde(it, path);
    // NUL is the null device, as in `open` (chan.isNullName).
    if (it.fs.host and chan.isNullName(path)) {
        return sys.win.fdOfHandle(try openNull(it)) orelse it.fail("couldn't {s} file \"{s}\": bad handle", .{ what, path });
    }
    const rel: []const u8 = if (it.fs_ok())
        (try fsroot.normal(it, path)) orelse return it.failCode("POSIX EACCES {permission denied}", "couldn't {s} file \"{s}\": permission denied", .{ what, path })
    else
        path;
    const r = if (it.fs_ok()) try fsroot.openRel(it, rel, flags, 0o666) else try @import("fsroot_windows.zig").hostOpen(it, rel, flags, 0o666);
    return switch (r) {
        .fd => |x| x,
        .err => |e| posix(it, e, try std.fmt.allocPrint(a, "couldn't {s} file \"{s}\": ", .{ what, path })),
    };
}

const chanFd = common.chanFd;

/// Reads the words of `exec` into a plan. Each redirection opens here.
/// `strip_amp` removes a trailing `&` as `exec` does (Tcl_ExecObjCmd, tclIOCmd.c). `open` keeps it as an argument (TclCreatePipeline, tclPipe.c).
fn parse(it: *Interp, words: []const []const u8, plan: *Plan, strip_amp: bool) Error!void {
    const a = it.alloc();
    var cur: One = .{};
    var i: usize = 0;
    var n = words.len;
    if (strip_amp and n > 0 and eql(words[n - 1], "&")) {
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
            // Tcl 9.1 writes the text in the system encoding (exec-2.6),
            // as `proc.zig`.
            const data = if (it.tcl9() and !eql(it.sys_encoding, "utf-8")) (try enc.encode(it, it.sys_encoding, arg, .replace)).text else arg;
            t = .{ .owned = try memFile(it, data) };
        } else if (f[f.len - 1] == '@') {
            t = .{ .fd = try chanFd(it, arg, !is_in) };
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

// ---- The paths of the programs ----

/// True for a full host path: a drive (`C:\`, `C:/`) or a share.
fn isFull(p: []const u8) bool {
    if (p.len >= 3 and std.ascii.isAlphabetic(p[0]) and p[1] == ':' and (p[2] == '\\' or p[2] == '/')) return true;
    return p.len >= 2 and (p[0] == '\\' or p[0] == '/') and (p[1] == '\\' or p[1] == '/');
}

fn hasSep(p: []const u8) bool {
    return std.mem.indexOfAny(u8, p, "/\\:") != null;
}

/// The final path of a file, with `\` between the parts, or null when
/// no file has the path.
fn canonical(a: std.mem.Allocator, path: []const u8) Error!?[]const u8 {
    const w = try wide(a, path);
    const h = CreateFileW(w, 0x80, share_all, null, open_existing, file_flag_backup_semantics, null);
    if (h == invalid) return null;
    defer _ = CloseHandle(h);
    return try finalOf(a, h);
}

fn finalOf(a: std.mem.Allocator, h: HANDLE) Error!?[]const u8 {
    const buf = try a.alloc(u16, 32768);
    const n = GetFinalPathNameByHandleW(h, buf.ptr, @intCast(buf.len), 0);
    if (n == 0 or n >= buf.len) return null;
    var u = buf[0..n];
    const unc = std.unicode.utf8ToUtf16LeStringLiteral("\\\\?\\UNC\\");
    const local = std.unicode.utf8ToUtf16LeStringLiteral("\\\\?\\");
    var lead: []const u8 = "";
    if (std.mem.startsWith(u16, u, unc)) {
        u = u[unc.len..];
        lead = "\\\\";
    } else if (std.mem.startsWith(u16, u, local)) {
        u = u[local.len..];
    }
    const text = std.unicode.wtf16LeToWtf8Alloc(a, u) catch return error.OutOfMemory;
    return try std.mem.concat(a, u8, &.{ lead, text });
}

fn isFile(a: std.mem.Allocator, path: []const u8) Error!bool {
    const attrs = GetFileAttributesW(try wide(a, path));
    return attrs != invalid_attributes and attrs & file_attribute_directory == 0;
}

fn startsWithFold(s: []const u8, prefix: []const u8) bool {
    return s.len >= prefix.len and std.ascii.eqlIgnoreCase(s[0..prefix.len], prefix);
}

/// The final path of the root folder, when the jail is on.
fn rootFinal(it: *Interp) Error!?[]const u8 {
    if (it.fs.host or it.fs.fd < 0) return null;
    return switch (try fsroot.openRel(it, "", .{ .directory = true }, 0)) {
        .fd => |fd| blk: {
            defer sys.close(fd);
            break :blk try finalOf(it.alloc(), handleOf(fd));
        },
        .err => null,
    };
}

fn belowRoot(it: *Interp, path: []const u8) Error!bool {
    const root = (try rootFinal(it)) orelse return false;
    return startsWithFold(path, root) and (path.len == root.len or path[root.len] == '\\');
}

/// A file of `allow_root` that the word names, as a full host path.
fn rootProgram(it: *Interp, word: []const u8) Error!?[]const u8 {
    if (it.hosts.exec.allow_root.len == 0 or it.fs.host or it.fs.fd < 0) return null;
    const rel = (try fsroot.normal(it, word)) orelse return null;
    for (it.hosts.exec.allow_root) |entry| {
        if (entry.len == 0 or entry[0] != '/') continue;
        const want = (try fsroot.normal(it, entry)) orelse continue;
        if (want.len == 0 or !eql(rel, want)) continue;
        return switch (try fsroot.openRel(it, rel, .{}, 0)) {
            .fd => |fd| blk: {
                defer sys.close(fd);
                break :blk try finalOf(it.alloc(), handleOf(fd));
            },
            .err => |e| cannotRun(it, word, e),
        };
    }
    return null;
}

fn isBatch(path: []const u8) bool {
    return std.ascii.endsWithIgnoreCase(path, ".bat") or std.ascii.endsWithIgnoreCase(path, ".cmd");
}

/// Checks a resolved host program against the root folder, the type,
/// and the allowlist.
fn checked(it: *Interp, word: []const u8, path: []const u8) Error![]const u8 {
    if (try belowRoot(it, path)) return denied(it, word, "the program is in the root folder");
    if (isBatch(path)) return denied(it, word, "a .bat or .cmd file runs through cmd.exe with other rules for its arguments; run cmd.exe /c");
    const list = it.hosts.exec.allow orelse return path;
    for (list) |ok| {
        if (!hasSep(ok)) {
            if (std.ascii.eqlIgnoreCase(ok, word)) return path;
            continue;
        }
        if (!isFull(ok)) continue;
        if (try canonical(it.alloc(), ok)) |p| if (std.ascii.eqlIgnoreCase(p, path)) return path;
    }
    return denied(it, word, "the embedder does not allow this program");
}

fn envValue(it: *Interp, name: []const u8) ?[]const u8 {
    return envOf(it.hosts.exec.env, name);
}

fn envOf(env: []const [:0]const u8, name: []const u8) ?[]const u8 {
    for (env) |e| {
        if (e.len > name.len and e[name.len] == '=' and std.ascii.eqlIgnoreCase(e[0..name.len], name)) return e[name.len + 1 ..];
    }
    return null;
}

/// The one full host path that a program word runs. A word with `/`,
/// `\`, or `:` is a host path, or a file of `allow_root`. A bare name
/// goes through the system folder, the Windows folder, and then the
/// `PATH` of the embedder.
pub fn resolve(it: *Interp, word: []const u8) Error![]const u8 {
    return (try find(it, word)).run;
}

/// A program that `find` found: `run` is the final path, the one that
/// runs and that the checks saw, and `shown` is the path before links,
/// the first word of the command line of the program.
pub const Found = struct { run: []const u8, shown: []const u8 };

/// Finds the program `word`. A link keeps its own name in the command
/// line, as in Tcl: a link `tclsh8.6` to ztcl.exe acts as tclsh8.6.
pub fn find(it: *Interp, word: []const u8) Error!Found {
    const a = it.alloc();
    if (hasSep(word)) {
        // A file of the root folder keeps its name below the root in
        // the command line, as on Linux: its argv0 is that name
        // (Tcl_Main-1.2 of Tcl 9.1).
        if (try rootProgram(it, word)) |p| return .{ .run = p, .shown = word };
        if (!isFull(word)) return denied(it, word, "a program path must be a full path or a bare name");
        const p = (try canonical(a, word)) orelse return cannotRun(it, word, .NOENT);
        if (!try isFile(a, p)) return cannotRun(it, word, .NOENT);
        const shown = try a.dupe(u8, word);
        std.mem.replaceScalar(u8, shown, '/', '\\');
        return .{ .run = try checked(it, word, p), .shown = shown };
    }
    // The folders of Windows come before PATH, as in Tcl: the system
    // folder, then the Windows folder (exec-win-6.3, 7.1 and 7.3 of
    // exec.test). Tcl looks in the working folder first; ztcl does not.
    var sysdir: [261]u16 = undefined;
    var windir: [261]u16 = undefined;
    const sn = GetSystemDirectoryW(&sysdir, sysdir.len);
    const wn = GetSystemWindowsDirectoryW(&windir, windir.len);
    var first: std.ArrayList(u8) = .empty;
    for ([_][]const u16{ sysdir[0..if (sn < sysdir.len) sn else 0], windir[0..if (wn < windir.len) wn else 0] }) |d| {
        if (d.len == 0) continue;
        try first.appendSlice(a, std.unicode.wtf16LeToWtf8Alloc(a, d) catch return error.OutOfMemory);
        try first.append(a, ';');
    }
    const path = try std.mem.concat(a, u8, &.{ first.items, envValue(it, "PATH") orelse "" });
    const exts_text = envValue(it, "PATHEXT") orelse ".COM;.EXE";
    var exts: std.ArrayList([]const u8) = .empty;
    // A name with an extension of the list runs as it is first.
    var has_ext = false;
    var ex = std.mem.tokenizeScalar(u8, exts_text, ';');
    while (ex.next()) |e| {
        if (std.ascii.endsWithIgnoreCase(word, e)) has_ext = true;
    }
    if (has_ext or std.mem.indexOfScalar(u8, word, '.') != null) try exts.append(a, "");
    ex.reset();
    while (ex.next()) |e| try exts.append(a, e);
    var iter = std.mem.splitScalar(u8, path, ';');
    while (iter.next()) |dir| {
        // An empty or relative entry depends on the working folder: the
        // search skips it.
        if (dir.len == 0 or !isFull(dir)) continue;
        const sep: []const u8 = if (dir[dir.len - 1] == '\\' or dir[dir.len - 1] == '/') "" else "\\";
        for (exts.items) |e| {
            const shown = try std.mem.concat(a, u8, &.{ dir, sep, word, e });
            const p = (try canonical(a, shown)) orelse continue;
            if (!try isFile(a, p)) continue;
            return .{ .run = try checked(it, word, p), .shown = shown };
        }
    }
    return cannotRun(it, word, .NOENT);
}

// ---- The start ----

/// The command line of a program: each argument with the quotes of the
/// C runtime of Microsoft.
pub fn commandLine(a: std.mem.Allocator, words: []const []const u8) Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (words, 0..) |w, k| {
        if (k > 0) try out.append(a, ' ');
        if (w.len > 0 and std.mem.indexOfAny(u8, w, " \t\n\x0b\"") == null) {
            try out.appendSlice(a, w);
            continue;
        }
        // Only an empty word or one with a space goes in quotes, as in
        // Tcl: `a="b"` is `a=\"b\"` (winpipe-7.6).
        const quoted = w.len == 0 or std.mem.indexOfAny(u8, w, " \t\n\x0b") != null;
        if (quoted) try out.append(a, '"');
        var i: usize = 0;
        while (true) {
            var slashes: usize = 0;
            while (i < w.len and w[i] == '\\') : (i += 1) slashes += 1;
            if (i == w.len) {
                try out.appendNTimes(a, '\\', if (quoted) slashes * 2 else slashes);
                break;
            }
            if (w[i] == '"') {
                try out.appendNTimes(a, '\\', slashes * 2 + 1);
            } else try out.appendNTimes(a, '\\', slashes);
            try out.append(a, w[i]);
            i += 1;
        }
        if (quoted) try out.append(a, '"');
    }
    return out.items;
}

fn lessName(_: void, x: [:0]const u8, y: [:0]const u8) bool {
    const nx = std.mem.indexOfScalar(u8, x, '=') orelse x.len;
    const ny = std.mem.indexOfScalar(u8, y, '=') orelse y.len;
    return std.ascii.lessThanIgnoreCase(x[0..nx], y[0..ny]);
}

/// The environment block: the strings sorted by name, each with a 0,
/// and one more 0 at the end.
pub fn envBlockOf(a: std.mem.Allocator, env: []const [:0]const u8) Error![]u16 {
    var list: std.ArrayList([:0]const u8) = .empty;
    try list.appendSlice(a, env);
    if (envOf(env, "SYSTEMROOT") == null) {
        var buf: [261]u16 = undefined;
        const n = GetSystemWindowsDirectoryW(&buf, buf.len);
        if (n > 0 and n < buf.len) {
            const dir = std.unicode.wtf16LeToWtf8Alloc(a, buf[0..n]) catch return error.OutOfMemory;
            try list.append(a, try std.fmt.allocPrintSentinel(a, "SYSTEMROOT={s}", .{dir}, 0));
        }
    }
    const sorted = list.items;
    std.mem.sort([:0]const u8, sorted, {}, lessName);
    var out: std.ArrayList(u16) = .empty;
    for (sorted) |e| {
        try out.appendSlice(a, try wide(a, e));
        try out.append(a, 0);
    }
    if (sorted.len == 0) try out.append(a, 0);
    try out.append(a, 0);
    return out.items;
}

pub fn pipe(it: *Interp) Error![2]i32 {
    var r: HANDLE = undefined;
    var w: HANDLE = undefined;
    // 64 KiB, as a pipe of Linux: the default of Windows is 4 KiB.
    if (CreatePipe(&r, &w, null, sys.win.pipe_size) == 0) return posix(it, lastErrno(), "couldn't create pipe: ");
    const rf = sys.win.fdOfHandle(r) orelse {
        _ = CloseHandle(r);
        _ = CloseHandle(w);
        return it.fail("a handle of the system is out of the range of a channel", .{});
    };
    const wf = sys.win.fdOfHandle(w) orelse {
        _ = CloseHandle(r);
        _ = CloseHandle(w);
        return it.fail("a handle of the system is out of the range of a channel", .{});
    };
    return .{ rf, wf };
}

pub fn openNull(it: *Interp) Error!HANDLE {
    const h = CreateFileW(std.unicode.utf8ToUtf16LeStringLiteral("NUL"), generic_read | generic_write, share_all, null, open_existing, 0, null);
    if (h == invalid) return posix(it, lastErrno(), "couldn't open NUL: ");
    return h;
}

/// The file of the host under the `stdin` channel of the interpreter, or
/// null when it has no such channel or the channel has no file.
fn stdinFd(it: *Interp) ?i32 {
    const c = chan.lookup(it, "stdin") orelse return null;
    if (!c.readable or c.fd < 0) return null;
    return c.fd;
}

/// A standard handle of the parent, or the NUL device.
fn stdOr(which: DWORD, nul: HANDLE) HANDLE {
    const h = GetStdHandle(which) orelse return nul;
    return if (h == invalid) nul else h;
}

/// The output of a program with no redirection: the channel `name`
/// (stdout or stderr) of the interp, as in tclsh. After a close of it, a
/// new channel can have its place (exec-17.1), and with none the program
/// writes to NUL. An interp with no such channel gives the standard
/// handle of the process.
fn stdOut(it: *Interp, name: []const u8, which: DWORD, bit: u3, nul: HANDLE) HANDLE {
    if (chan.lookup(it, name)) |c| {
        if (c.writable) {
            const fd = common.chanFd(it, name, true) catch return nul;
            if (fd >= 0) return handleOf(fd);
        }
    }
    if (it.chans.std_closed & bit != 0) return nul;
    return stdOr(which, nul);
}

const Started = struct {
    pids: []i32,
    /// The read side of the output of the last program, or -1.
    out: i32 = -1,
    /// The write side of the input of the first program, or -1.
    in: i32 = -1,
    /// The temporary file of the error output, or -1.
    err: i32 = -1,
    start: i64,
    tree: Tree = .{},
    /// True when the time limit ended the pipeline.
    timed_out: bool = false,
};

/// Starts one program in the job with its three handles.
fn spawn(it: *Interp, job: HANDLE, found: Found, words: []const []const u8, env: []u16, cwd: ?[:0]const u16, hin: HANDLE, hout: HANDLE, herr: HANDLE) Error!PROCESS_INFORMATION {
    const a = it.alloc();
    const prog = found.run;
    var argv = try a.dupe([]const u8, words);
    argv[0] = found.shown;
    const line = try wide(a, try commandLine(a, argv));
    // stderr on the handle of stdout (`2>@1`, `>&`) gets a handle of its
    // own, as in tclsh: a child that closes one of them keeps the other
    // (Tcl_Main-5.7).
    var err_dup: ?HANDLE = null;
    defer if (err_dup) |h| {
        _ = CloseHandle(h);
    };
    if (herr == hout or herr == hin) {
        var h: HANDLE = undefined;
        if (DuplicateHandle(GetCurrentProcess(), herr, GetCurrentProcess(), &h, 0, 0, DUPLICATE_SAME_ACCESS) != 0) err_dup = h;
    }
    const herr_own = err_dup orelse herr;
    // The handle list has no repeat.
    var list: [3]HANDLE = undefined;
    var n: usize = 0;
    for ([_]HANDLE{ hin, hout, herr_own }) |h| {
        if (std.mem.indexOfScalar(HANDLE, list[0..n], h) == null) {
            list[n] = h;
            n += 1;
        }
    }
    for (list[0..n]) |h| _ = SetHandleInformation(h, HANDLE_FLAG_INHERIT, HANDLE_FLAG_INHERIT);
    defer for (list[0..n]) |h| {
        _ = SetHandleInformation(h, HANDLE_FLAG_INHERIT, 0);
    };
    var size: usize = 0;
    _ = InitializeProcThreadAttributeList(null, 1, 0, &size);
    const attrs = try a.alignedAlloc(u8, .@"8", size);
    if (InitializeProcThreadAttributeList(attrs.ptr, 1, 0, &size) == 0) return posix(it, lastErrno(), "couldn't start a process: ");
    defer DeleteProcThreadAttributeList(attrs.ptr);
    if (UpdateProcThreadAttribute(attrs.ptr, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST, @ptrCast(&list), n * @sizeOf(HANDLE), null, null) == 0) return posix(it, lastErrno(), "couldn't start a process: ");
    var si: STARTUPINFOEXW = .{ .info = .{ .cb = @sizeOf(STARTUPINFOEXW), .dwFlags = STARTF_USESTDHANDLES, .hStdInput = hin, .hStdOutput = hout, .hStdError = herr_own }, .attrs = attrs.ptr };
    var pi: PROCESS_INFORMATION = undefined;
    var flags: DWORD = CREATE_SUSPENDED | CREATE_UNICODE_ENVIRONMENT | EXTENDED_STARTUPINFO_PRESENT;
    if (GetConsoleWindow() == null) flags |= CREATE_NO_WINDOW;
    const wprog = try wide(a, prog);
    if (CreateProcessW(wprog.ptr, line.ptr, null, null, 1, flags, env.ptr, if (cwd) |c| c.ptr else null, &si, &pi) == 0) return cannotRun(it, words[0], lastErrno());
    if (AssignProcessToJobObject(job, pi.hProcess) == 0) {
        const e = lastErrno();
        _ = TerminateProcess(pi.hProcess, kill_code);
        _ = CloseHandle(pi.hThread);
        _ = CloseHandle(pi.hProcess);
        return posix(it, e, "couldn't put a process in its job: ");
    }
    _ = ResumeThread(pi.hThread);
    _ = CloseHandle(pi.hThread);
    return pi;
}

/// Starts one program in the job on the pseudo console `pc`, with no
/// handle of the parent.
pub fn spawnConsole(it: *Interp, job: HANDLE, prog: []const u8, words: []const []const u8, env: []u16, cwd: ?[]const u8, pc: HANDLE) Error!PROCESS_INFORMATION {
    const a = it.alloc();
    var argv = try a.dupe([]const u8, words);
    argv[0] = prog;
    const line = try wide(a, try commandLine(a, argv));
    var size: usize = 0;
    _ = InitializeProcThreadAttributeList(null, 1, 0, &size);
    const attrs = try a.alignedAlloc(u8, .@"8", size);
    if (InitializeProcThreadAttributeList(attrs.ptr, 1, 0, &size) == 0) return posix(it, lastErrno(), "couldn't start a process: ");
    defer DeleteProcThreadAttributeList(attrs.ptr);
    // The value of this attribute is the handle of the console itself.
    if (UpdateProcThreadAttribute(attrs.ptr, 0, PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE, pc, @sizeOf(HANDLE), null, null) == 0) return posix(it, lastErrno(), "couldn't start a process: ");
    // Empty standard handles, so the program writes to the pseudo
    // console and to no handle of the parent.
    var si: STARTUPINFOEXW = .{ .info = .{ .cb = @sizeOf(STARTUPINFOEXW), .dwFlags = STARTF_USESTDHANDLES }, .attrs = attrs.ptr };
    var pi: PROCESS_INFORMATION = undefined;
    const wprog = try wide(a, prog);
    const wcwd: ?[:0]u16 = if (cwd) |c| try wide(a, c) else null;
    if (CreateProcessW(wprog.ptr, line.ptr, null, null, 0, CREATE_SUSPENDED | CREATE_UNICODE_ENVIRONMENT | EXTENDED_STARTUPINFO_PRESENT, env.ptr, if (wcwd) |c| c.ptr else null, &si, &pi) == 0) return cannotRun(it, words[0], lastErrno());
    if (AssignProcessToJobObject(job, pi.hProcess) == 0) {
        const e = lastErrno();
        _ = TerminateProcess(pi.hProcess, kill_code);
        _ = CloseHandle(pi.hThread);
        _ = CloseHandle(pi.hProcess);
        return posix(it, e, "couldn't put a process in its job: ");
    }
    _ = ResumeThread(pi.hThread);
    _ = CloseHandle(pi.hThread);
    return pi;
}

/// The final host path of a folder of `file` (a normal path).
pub fn folderPath(it: *Interp, rel: []const u8) Error!?[]const u8 {
    return switch (try fsroot.openRel(it, rel, .{ .directory = true }, 0)) {
        .fd => |fd| blk: {
            defer sys.close(fd);
            break :blk try finalOf(it.alloc(), handleOf(fd));
        },
        .err => |e| posix(it, e, "couldn't open the working folder: "),
    };
}

pub fn treeOpen() Tree {
    const job = CreateJobObjectW(null, null) orelse return .{};
    var info: EXTENDED_LIMIT = .{};
    info.basic.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
    // JobObjectExtendedLimitInformation
    _ = SetInformationJobObject(job, 9, &info, @sizeOf(EXTENDED_LIMIT));
    return .{ .job = job };
}

/// Lets the processes of a tree outlive its handles: the Job Object
/// loses its kill at close, then the handles close.
fn treeRelease(t: *Tree) void {
    if (t.job) |j| {
        var info: EXTENDED_LIMIT = .{};
        // JobObjectExtendedLimitInformation, with no limit.
        _ = SetInformationJobObject(j, 9, &info, @sizeOf(EXTENDED_LIMIT));
    }
    treeClose(t);
}

pub fn treeKill(t: *Tree, _: []const i32) void {
    t.killed = true;
    if (t.job) |j| _ = TerminateJobObject(j, kill_code);
}

/// True while the Job Object has a process.
pub fn treeLive(t: *const Tree) bool {
    const j = t.job orelse return false;
    var acc: ACCOUNTING = .{};
    // JobObjectBasicAccountingInformation
    if (QueryInformationJobObject(j, 1, &acc, @sizeOf(ACCOUNTING), null) == 0) return false;
    return acc.ActiveProcesses > 0;
}

pub fn treeClose(t: *Tree) void {
    if (t.pty) |pc| ClosePseudoConsole(pc);
    t.pty = null;
    if (t.closer) |th| th.join();
    t.closer = null;
    for (t.procs) |h| _ = CloseHandle(h);
    t.procs = &.{};
    if (t.job) |j| _ = CloseHandle(j);
    t.job = null;
}

/// The exit code of a process, or null while it runs.
pub fn waitProc(h: HANDLE, ms: DWORD) ?u32 {
    if (WaitForSingleObject(h, ms) != 0) return null;
    var code: DWORD = 0;
    _ = GetExitCodeProcess(h, &code);
    return code;
}

/// Starts the programs of a plan. `want_out` and `want_in` ask for a
/// pipe to the parent when the plan has no redirection.
fn start(it: *Interp, plan: *Plan, want_out: bool, want_in: bool) Error!Started {
    const a = it.alloc();
    const saved_env = try it.useProgramEnv(a);
    defer it.hosts.exec.env = saved_env;
    const count = plan.cmds.items.len;
    // The checks and the paths come before the first process.
    const progs = try a.alloc(Found, count);
    for (plan.cmds.items, 0..) |c, k| {
        const word = c.words.items[0];
        try noTilde(it, word);
        progs[k] = try find(it, word);
    }
    const env = try envBlockOf(a, it.hosts.exec.env);
    // The working folder: the current folder of `file`.
    var cwd: ?[:0]const u16 = null;
    if (it.fs_ok()) {
        switch (try fsroot.openRel(it, it.fs.cwd, .{ .directory = true }, 0)) {
            .fd => |fd| {
                defer sys.close(fd);
                if (try finalOf(a, handleOf(fd))) |p| cwd = try wide(a, p);
            },
            .err => |e| return posix(it, e, "couldn't open the working folder: "),
        }
    }
    const nul = try openNull(it);
    defer _ = CloseHandle(nul);

    var st: Started = .{ .pids = try a.alloc(i32, count), .start = nowMs() };
    const procs = try a.alloc(HANDLE, count);
    var made: usize = 0;
    var first_in: HANDLE = nul;
    switch (plan.in) {
        .fd, .owned => |x| first_in = handleOf(x),
        else => if (want_in) {
            const p = try pipe(it);
            first_in = handleOf(p[0]);
            st.in = p[1];
        } else if (stdinFd(it)) |fd| {
            // With no input redirection the pipeline reads the standard
            // input of the application, as in Tcl (exec.test 6.3). Only a
            // `stdin` channel on a file of the host gives it; else the
            // input is empty, so an embedder keeps its own input.
            first_in = handleOf(fd);
        },
    }
    var in_child: ?i32 = if (plan.in == .none and want_in) sys.win.fdOfHandle(first_in) else null;
    var last_out: HANDLE = stdOut(it, "stdout", @bitCast(@as(i32, -11)), 2, nul);
    var out_child: ?i32 = null;
    switch (plan.out) {
        .fd, .owned => |x| last_out = handleOf(x),
        else => if (want_out) {
            const p = try pipe(it);
            last_out = handleOf(p[1]);
            st.out = p[0];
            out_child = p[1];
        },
    }
    var err_h: ?HANDLE = stdOut(it, "stderr", @bitCast(@as(i32, -12)), 4, nul);
    switch (plan.err) {
        .fd, .owned => |x| err_h = handleOf(x),
        .to_out => err_h = null,
        .none => if (!plan.background) {
            st.err = try memFile(it, "");
            err_h = handleOf(st.err);
        },
    }
    st.tree = treeOpen();
    var failure: ?Error = null;
    if (st.tree.job == null) failure = posix(it, lastErrno(), "couldn't create a job object: ");
    var prev_read: ?i32 = null;
    var k: usize = 0;
    while (failure == null and k < count) : (k += 1) {
        var next: ?[2]i32 = null;
        if (k + 1 < count) next = pipe(it) catch |e| {
            failure = e;
            break;
        };
        const hin = if (k == 0) first_in else handleOf(prev_read.?);
        const hout = if (next) |p| handleOf(p[1]) else last_out;
        const one = plan.cmds.items[k];
        // `|&` sends the error output of a program to the next one too.
        const herr = if (one.err_too and next != null) hout else err_h orelse hout;
        const pi = spawn(it, st.tree.job.?, progs[k], one.words.items, env, cwd, hin, hout, herr) catch |e| {
            failure = e;
            if (next) |p| {
                sys.close(p[0]);
                sys.close(p[1]);
            }
            break;
        };
        procs[made] = pi.hProcess;
        st.pids[made] = @intCast(pi.dwProcessId);
        made += 1;
        if (prev_read) |r| sys.close(r);
        prev_read = null;
        if (next) |p| {
            sys.close(p[1]);
            prev_read = p[0];
        }
    }
    if (prev_read) |r| sys.close(r);
    if (in_child) |x| sys.close(x);
    in_child = null;
    if (out_child) |x| sys.close(x);
    closePlan(plan);
    st.pids = st.pids[0..made];
    st.tree.procs = procs[0..made];
    if (failure) |e| {
        const saved = it.result;
        const saved_code = it.err.code;
        treeKill(&st.tree, st.pids);
        for (st.tree.procs) |h| _ = waitProc(h, 0xffffffff);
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

fn settle(it: *Interp, tree: Tree, pids: []const i32, start_ms: i64) Error!void {
    var t = tree;
    if (treeLive(&t)) return it.execs.groups.append(it.alloc(), .{ .tree = t, .pids = pids, .start = start_ms });
    treeClose(&t);
}

const deadline = common.deadline;

/// The signal of Tcl for an exception code of Windows, or null.
fn signalOf(code: u32) ?struct { []const u8, []const u8 } {
    return switch (code) {
        0xC0000005, 0xC00000FD => .{ "SIGSEGV", "segmentation violation" },
        0xC000001D => .{ "SIGILL", "illegal instruction" },
        0xC0000094, 0xC0000095 => .{ "SIGFPE", "floating-point exception" },
        0xC000013A => .{ "SIGINT", "interrupt" },
        // Another exception code of Windows is an abort in Tcl
        // (exec-13.6 of Tcl 9.1).
        else => if (code & 0xC0000000 == 0xC0000000) .{ "SIGABRT", "SIGABRT" } else null,
    };
}

/// Waits for the processes and builds the error text of Tcl. Gives
/// true when the pipeline failed. `text` gets the error output.
fn finish(it: *Interp, st: *Started, text: *std.ArrayList(u8), ignore_err: bool) Error!bool {
    const a = it.alloc();
    const limit = deadline(it, st.start);
    var failed = false;
    var any_info = false;
    var code: ?[]const u8 = null;
    for (st.tree.procs, st.pids) |h, pid| {
        var status: ?u32 = null;
        while (true) {
            if (limit) |l| {
                const left = l - nowMs();
                if (left <= 0) {
                    st.timed_out = true;
                    treeKill(&st.tree, st.pids);
                    status = waitProc(h, 0xffffffff);
                    break;
                }
                status = waitProc(h, @intCast(@min(left, 100)));
                if (status != null) break;
            } else {
                status = waitProc(h, 0xffffffff);
                break;
            }
        }
        const s = status orelse 0;
        if (st.tree.killed and s == kill_code) {
            failed = true;
            code = try std.fmt.allocPrint(a, "CHILDKILLED {d} SIGKILL {{kill signal}}", .{pid});
            if (st.timed_out) {
                try text.print(a, "child killed: the time limit of {d} ms ended\n", .{it.hosts.exec.timeout_ms});
            } else try text.appendSlice(a, "child killed: kill signal\n");
            any_info = true;
        } else if (signalOf(s)) |sig| {
            failed = true;
            code = try std.fmt.allocPrint(a, "CHILDKILLED {d} {s} {{{s}}}", .{ pid, sig[0], sig[1] });
            try text.print(a, "child killed: {s}\n", .{sig[1]});
            any_info = true;
        } else if (s != 0) {
            failed = true;
            code = try std.fmt.allocPrint(a, "CHILDSTATUS {d} {d}", .{ pid, s });
        }
    }
    if (st.err >= 0) {
        _ = sys.seek(st.err, 0, 0);
        var buf: [4096]u8 = undefined;
        const before = text.items.len;
        var passed: std.ArrayList(u8) = .empty;
        while (true) {
            switch (sys.read(st.err, &buf)) {
                .n => |n| if (n > 0) {
                    try (if (ignore_err) &passed else text).appendSlice(a, buf[0..n]);
                    continue;
                },
                else => {},
            }
            break;
        }
        // With -ignorestderr, the stderr of the program goes to the channel
        // stderr, which writes each LF as CR LF: its CR LF become LF first,
        // or each line ends in CR CR LF (exec-14.5).
        if (passed.items.len > 0) try common.passStderr(it, try lines(a, passed.items));
        sys.close(st.err);
        st.err = -1;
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

/// Changes each CR LF of the output of a program to LF, as Tcl does for
/// the output of `exec` on Windows.
fn lines(a: std.mem.Allocator, text: []const u8) Error![]const u8 {
    if (std.mem.indexOf(u8, text, "\r\n") == null) return text;
    const out = try a.alloc(u8, text.len);
    var n: usize = 0;
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        if (text[i] == '\r' and i + 1 < text.len and text[i + 1] == '\n') continue;
        out[n] = text[i];
        n += 1;
    }
    return out[0..n];
}

fn cmdExec(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    const a = it.alloc();
    sweep(it);
    if (it.execs.autopurge) @import("proc.zig").purgeEnded(it, null);
    var plan: Plan = .{};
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
            const list: []const u8 = if (it.tcl == .v8_6) "-ignorestderr, -keepnewline, or --" else "-ignorestderr, -keepnewline, -encoding, or --";
            return it.failCode("TCL LOOKUP INDEX option", "bad option \"{s}\": must be {s}", .{ o, list });
        }
    }
    if (i >= argv.len) return it.wrongArgs("exec ?-option ...? arg ?arg ...?");
    const words = try a.alloc([]const u8, argv.len - i);
    for (argv[i..], words) |v, *w| w.* = try it.str(v);
    parse(it, words, &plan, true) catch |e| {
        closePlan(&plan);
        return e;
    };
    errdefer closePlan(&plan);
    if (plan.background) {
        const st = try start(it, &plan, false, false);
        try it.execs.groups.append(a, .{ .tree = st.tree, .pids = st.pids, .start = st.start, .background = true });
        try recordProcs(it, st.pids, st.tree.procs);
        var out: std.ArrayList(Value) = .empty;
        for (st.pids) |p| try out.append(a, .{ .int = p });
        return value.wrapList(a, out.items);
    }
    var st = try start(it, &plan, true, false);
    var text: std.ArrayList(u8) = .empty;
    if (st.out >= 0) {
        // The output of the last program, until its end or the limit.
        const limit = deadline(it, st.start);
        var buf: [16384]u8 = undefined;
        if (limit != null) sys.setBlocking(st.out, false);
        while (true) {
            if (limit) |l| {
                if (l - nowMs() <= 0) {
                    treeKill(&st.tree, st.pids);
                    st.timed_out = true;
                    break;
                }
            }
            switch (sys.read(st.out, &buf)) {
                .n => |n| if (n > 0) {
                    try text.appendSlice(a, buf[0..n]);
                    if (!it.overLimit()) continue;
                    treeKill(&st.tree, st.pids);
                },
                .again => {
                    Sleep(5);
                    continue;
                },
                else => {},
            }
            break;
        }
        sys.close(st.out);
    }
    const failed = finish(it, &st, &text, plan.ignore_err) catch |e| {
        try settle(it, st.tree, st.pids, st.start);
        return e;
    };
    try settle(it, st.tree, st.pids, st.start);
    // Tcl 9.1 decodes the output with the system encoding when no
    // -encoding is given (exec-21.1), as `proc.zig`.
    const out_enc = encoding orelse (if (it.tcl9()) it.sys_encoding else null);
    const decoded = if (out_enc) |e| try enc.decodeBytes(it, e, text.items) else text.items;
    const clean = try lines(a, decoded);
    const res = if (plan.keep_newline) clean else stripNewline(clean);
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
    const words = try a.alloc([]const u8, list.len);
    for (list, words) |v, *w| w.* = try it.str(v);
    var plan: Plan = .{};
    parse(it, words, &plan, false) catch |e| {
        closePlan(&plan);
        return e;
    };
    errdefer closePlan(&plan);
    // A trailing & stays a literal argument, as in Tcl_OpenCommandChannel (tclPipe.c, TclCreatePipeline).
    if (readable and plan.out != .none) return it.failCode("TCL OPERATION EXEC BADREDIRECT", "can't read output from command: standard output was redirected", .{});
    if (writable and plan.in != .none) return it.failCode("TCL OPERATION EXEC BADREDIRECT", "can't write input to command: standard input was redirected", .{});
    const st = try start(it, &plan, readable, writable);
    const c = try chan.adopt(it, "file", if (readable) st.out else st.in, readable, writable);
    c.kind = .pipe;
    // A pipe writes the line end of Windows, as a file does: Tcl gives a
    // command pipe the translation {auto crlf} (#2619).
    c.output = chan.platform_eol;
    if (readable and writable) c.wfd = st.in;
    c.pids = st.pids;
    try recordProcs(it, st.pids, st.tree.procs);
    c.err_fd = st.err;
    c.started = st.start;
    c.tree = st.tree;
    return .{ .str = c.name };
}

/// Waits for the processes of a pipeline channel that closed.
pub fn reap(it: *Interp, c: *chan.Channel) Error!void {
    var text: std.ArrayList(u8) = .empty;
    var st: Started = .{ .pids = @constCast(c.pids), .err = c.err_fd, .start = c.started, .tree = c.tree };
    // A channel that does not block does not wait for its processes.
    if (!c.blocking) {
        try it.execs.groups.append(it.alloc(), .{ .tree = c.tree, .pids = c.pids, .start = c.started });
        if (c.err_fd >= 0) sys.close(c.err_fd);
        return;
    }
    const failed = finish(it, &st, &text, false) catch |e| {
        try settle(it, st.tree, st.pids, st.start);
        return e;
    };
    try settle(it, st.tree, st.pids, st.start);
    if (failed) {
        it.result = .{ .str = stripNewline(try lines(it.alloc(), text.items)) };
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
    for (c.tree.procs) |h| _ = waitProc(h, 0xffffffff);
    treeClose(&c.tree);
    if (c.err_fd >= 0) sys.close(c.err_fd);
}

/// Collects the trees that ended, and kills each tree that is past the
/// time limit.
pub fn sweep(it: *Interp) void {
    var i: usize = 0;
    while (i < it.execs.groups.items.len) {
        const g = &it.execs.groups.items[i];
        const late = if (deadline(it, g.start)) |l| nowMs() >= l else false;
        if (late) treeKill(&g.tree, g.pids);
        var live = false;
        for (g.tree.procs) |h| {
            if (waitProc(h, if (late) 0xffffffff else 0) == null) live = true;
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

/// Keeps the processes of `exec ... &` and `open |` for `tcl::process`,
/// each with a copy of its handle: the tree closes its own handles when
/// it ends.
fn recordProcs(it: *Interp, pids: []const i32, handles: []const HANDLE) Error!void {
    for (pids, 0..) |p, k| {
        var dup: HANDLE = undefined;
        const h: ?HANDLE = if (k < handles.len and DuplicateHandle(GetCurrentProcess(), handles[k], GetCurrentProcess(), &dup, 0, 0, DUPLICATE_SAME_ACCESS) != 0) dup else null;
        it.execs.procs.append(it.alloc(), .{ .pid = p, .handle = h }) catch |e| {
            if (h) |x| _ = CloseHandle(x);
            return e;
        };
    }
}

/// The host side of `tcl::process` (`proc.zig`) on Windows: the status
/// of a process is its exit code.
pub const process_ops = struct {
    const ProcRec = @import("proc.zig").ProcRec;
    const Reaped = @import("proc.zig").Reaped;

    pub fn now(r: *ProcRec) Reaped {
        const h = r.handle orelse return .gone;
        return if (waitProc(h, 0)) |code| done(r, h, code) else .running;
    }

    /// `status -wait`: checks the compute limit, a cancel, and the time
    /// limit of the embedder at each turn, as the wait of `exec`. Null
    /// when the time limit ends first.
    pub fn wait(it: *Interp, r: *ProcRec) Error!?Reaped {
        return waitUntil(it, r, null);
    }

    /// The end of a process with its peak working set, which the open
    /// handle still gives.
    fn done(r: *ProcRec, h: HANDLE, code: u32) Reaped {
        r.peak = @import("procmem.zig").ofProcess(h).peak;
        return .{ .done = code };
    }

    pub fn clock() i64 {
        return nowMs();
    }

    /// `wait`, up to the time `end` of the caller.
    pub fn waitUntil(it: *Interp, r: *ProcRec, end: ?i64) Error!?Reaped {
        const h = r.handle orelse return .gone;
        const limit = common.earlier(deadline(it, nowMs()), end);
        while (true) {
            if (waitProc(h, 2)) |code| return done(r, h, code);
            if (it.compute_limit == 0) try it.limitOut();
            if (try it.takeCanceled(false) != 0) return error.TclError;
            if (limit) |l| if (nowMs() >= l) return null;
        }
    }

    /// The exit code once the process ended. A process with no handle
    /// counts as ended, so `purge` drops it.
    pub fn ended(r: *ProcRec) ?u32 {
        const h = r.handle orelse return 0;
        const code = waitProc(h, 0) orelse return null;
        _ = done(r, h, code);
        return code;
    }

    /// `0`, or `1 message errorCode`. An exit code with the high bit,
    /// such as the code of `exit -1` or of an exception, is a kill by an
    /// unknown signal, as in Tcl on Windows (process-7.3).
    pub fn status(it: *Interp, pid: i32, code: u32) Error!Value {
        const a = it.alloc();
        if (code == 0) return .{ .int = 0 };
        if (code & 0x80000000 != 0) {
            const sig: Value = .{ .str = "unknown signal" };
            const info = try value.newList(a, &.{ .{ .str = "CHILDKILLED" }, .{ .int = pid }, sig, sig });
            return value.newList(a, &.{ .{ .int = 1 }, .{ .str = "child killed: unknown signal" }, info });
        }
        const info = try value.newList(a, &.{ .{ .str = "CHILDSTATUS" }, .{ .int = pid }, .{ .int = code } });
        return value.newList(a, &.{ .{ .int = 1 }, .{ .str = "child process exited abnormally" }, info });
    }

    pub fn release(r: *ProcRec) void {
        if (r.handle) |h| _ = CloseHandle(h);
        r.handle = null;
    }
};

/// Kills each tree when the interpreter ends, except a pipeline of `&`
/// with `keep_background`, which keeps running.
pub fn abandonAll(it: *Interp) void {
    @import("guestend.zig").abandonOwned(it);
    for (it.execs.procs.items) |*r| process_ops.release(r);
    it.execs.procs = .empty;
    for (it.execs.groups.items) |*g| {
        if (g.background and it.hosts.exec.keep_background) {
            treeRelease(&g.tree);
            continue;
        }
        treeKill(&g.tree, g.pids);
        for (g.tree.procs) |h| _ = waitProc(h, 0xffffffff);
        treeClose(&g.tree);
    }
    it.execs.groups = .empty;
}

fn cmdPid(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len > 2) return it.wrongArgs("pid ?channelId?");
    if (argv.len == 1) return .{ .int = GetCurrentProcessId() };
    const name = try it.str(argv[1]);
    const c = chan.lookup(it, name) orelse return it.failCode(try std.fmt.allocPrint(it.alloc(), "TCL LOOKUP CHANNEL {s}", .{name}), "can not find channel named \"{s}\"", .{name});
    var out: std.ArrayList(Value) = .empty;
    for (c.pids) |p| try out.append(it.alloc(), .{ .int = p });
    return value.wrapList(it.alloc(), out.items);
}

/// A copy of `path` with the separators that `auto_execok` gives.
fn levelPath(it: *Interp, path: []const u8) Error![]const u8 {
    const out = try it.alloc().dupe(u8, path);
    if (it.tcl9()) std.mem.replaceScalar(u8, out, '/', '\\') else std.mem.replaceScalar(u8, out, '\\', '/');
    return out;
}

/// The built-in commands of cmd.exe, which have no program file.
const cmd_builtins = [_][]const u8{ "assoc", "call", "cd", "cls", "color", "copy", "date", "del", "dir", "echo", "erase", "exit", "ftype", "for", "if", "md", "mkdir", "mklink", "move", "path", "pause", "prompt", "rd", "ren", "rename", "rmdir", "set", "start", "time", "title", "type", "ver", "vol" };

/// `auto_execok name`: a list with the one full path that `exec` runs
/// for the program word, or an empty string when `exec` gives an error
/// for it. The lookup is `resolve`, so the `PATH` and the allowlist of
/// the embedder apply, and no result is kept for a later call. The
/// `PATH` is the one that `exec` gives its program: the array `env` as
/// it is now, when the environment came from the host. The separators are
/// `/` in Tcl 8.6 and `\` in Tcl 9.
fn cmdAutoExecok(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("auto_execok name");
    const word = try it.str(argv[1]);
    if (word.len == 0) return .{ .str = "" };
    // A built-in command of cmd.exe runs through the shell: Tcl on
    // Windows gives `COMSPEC /c NAME` (auto_execok-win-1.1 of exec.test).
    for (cmd_builtins) |b| if (std.ascii.eqlIgnoreCase(word, b)) {
        const shell = blk: {
            if (it.getVarOpt("::env(COMSPEC)") catch null) |v| break :blk try it.str(v);
            const root = if (it.getVarOpt("::env(SystemRoot)") catch null) |v| try it.str(v) else "C:\\Windows";
            break :blk try std.mem.concat(it.alloc(), u8, &.{ root, "\\system32\\cmd.exe" });
        };
        var out = [3]Value{ .{ .str = try levelPath(it, shell) }, .{ .str = "/c" }, .{ .str = word } };
        return value.wrapList(it.alloc(), try it.alloc().dupe(Value, &out));
    };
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
    var out = [1]Value{.{ .str = try levelPath(it, path) }};
    return value.wrapList(it.alloc(), try it.alloc().dupe(Value, &out));
}

pub fn register(it: *Interp) std.mem.Allocator.Error!void {
    try it.register("exec", @import("tape.zig").command(cmdExec));
    try it.register("pid", @import("tape.zig").command(cmdPid));
    try it.register("ztcl::process", @import("tape.zig").command(@import("proc.zig").cmdWait));
    if (it.tcl9()) try it.register("tcl::process", @import("proc.zig").cmdProcess);
    try it.register("auto_execok", @import("tape.zig").command(cmdAutoExecok));
}
