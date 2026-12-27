//! The parts of `exec` that are the same on each platform: the check of
//! a `~user` path, the channel of a `<@` or `>@` redirection, the error
//! of a program that the embedder denies, the deadline of a pipeline,
//! the strip of the last newline of the output, and the standard error
//! of `exec -ignorestderr`. `proc.zig` (POSIX) and `proc_windows.zig` use
//! them.
//!
//! The records of the processes of `exec ... &` and `open "|..."` are
//! here too, for `tcl::process` and `ztcl::process wait`. The state of
//! `exec` has the list `procs` of the processes that `tcl::process`
//! knows, and the ring `ended` of the last `ended_max` processes that an
//! `exec` dropped from that list.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const interp = @import("interp/interp.zig");
const chan = @import("chan.zig");

/// The standard error text of a program under `exec -ignorestderr`: it
/// goes where `puts -nonewline stderr` writes, as in tclsh, where the
/// program writes to the standard error of the caller (ztcl#1221).
pub fn passStderr(it: *interp.Interp, bytes: []const u8) interp.Error!void {
    if (bytes.len == 0) return;
    const argv = [_]interp.Value{ .{ .str = "puts" }, .{ .str = "-nonewline" }, .{ .str = "stderr" }, .{ .str = try it.alloc().dupe(u8, bytes) } };
    _ = try @import("cmds.zig").cmdPuts(it, &argv, null);
}
const Interp = interp.Interp;
const Error = interp.Error;

/// In Tcl 8.6 a path of the form `~user` is an error: no user lookup
/// exists. Tcl 9.1 has no tilde expansion, so the path is a name.
pub fn noTilde(it: *Interp, path: []const u8) Error!void {
    if (it.tcl != .v8_6 or path.len < 2 or path[0] != '~' or path[1] == '/') return;
    const end = std.mem.indexOfScalar(u8, path, '/') orelse path.len;
    return it.fail("user \"{s}\" doesn't exist", .{path[1..end]});
}

/// The descriptor of the channel `name` for a redirection, with the
/// errors of Tcl. A channel to write gets its buffer flushed first.
pub fn chanFd(it: *Interp, name: []const u8, write: bool) Error!i32 {
    const c = chan.lookup(it, name) orelse return it.failCode(try std.fmt.allocPrint(it.alloc(), "TCL LOOKUP CHANNEL {s}", .{name}), "can not find channel named \"{s}\"", .{name});
    if (write) {
        if (!c.writable) return it.failCode("TCL OPERATION EXEC BADCHAN", "channel \"{s}\" wasn't opened for writing", .{name});
        try chan.flushChannel(it, c);
        return if (c.wfd >= 0) c.wfd else c.fd;
    }
    if (!c.readable) return it.failCode("TCL OPERATION EXEC BADCHAN", "channel \"{s}\" wasn't opened for reading", .{name});
    return c.fd;
}

/// The error of a program word that the embedder does not allow.
pub fn denied(it: *Interp, word: []const u8, why: []const u8) Error {
    return it.failCode("ZTCL EXEC DENIED", "couldn't execute \"{s}\": {s}", .{ word, why });
}

/// The time in milliseconds at which a pipeline that started at
/// `start_ms` ends, or null with no timeout of the embedder.
pub fn deadline(it: *Interp, start_ms: i64) ?i64 {
    if (it.hosts.exec.timeout_ms == 0) return null;
    return start_ms + it.hosts.exec.timeout_ms;
}

/// The first of two times, where null is no time.
pub fn earlier(a: ?i64, b: ?i64) ?i64 {
    return @min(a orelse return b, b orelse return a);
}

/// `text` with no last newline, as the result of `exec`.
pub fn stripNewline(text: []const u8) []const u8 {
    return if (text.len > 0 and text[text.len - 1] == '\n') text[0 .. text.len - 1] else text;
}

/// A process of `tcl::process`: the wait status (`wait4`) once it ended,
/// and its peak resident set in bytes. `gone` is true when another wait
/// has the status of the process.
/// On Windows the status is the exit code, and `handle` is a copy of the
/// handle of the process, so the code stays after its tree closes.
pub const ProcRec = struct { pid: i32, status: ?u32 = null, handle: ?*anyopaque = null, peak: u64 = 0, gone: bool = false };

/// The most records of the ring `ended`.
pub const ended_max = 256;

/// The peak that a wait gives for a pid that `wait4` refuses: another
/// wait has its status already.
pub const no_child = std.math.maxInt(u64);

/// Stores the end of a process in its record of `tcl::process`.
pub fn recordStatus(it: *Interp, pid: i32, status: u32, peak: u64) void {
    for (it.execs.procs.items) |*r| {
        if (r.pid == pid and r.status == null) {
            r.status = status;
            r.peak = peak;
            r.gone = peak == no_child;
        }
    }
}

/// Keeps the record of an ended process in the ring `ended`. With no
/// memory for it, the record is lost, and `ztcl::process wait` gives the
/// error of an unknown process.
pub fn keepEnded(it: *Interp, r: ProcRec) void {
    const e = &it.execs.ended;
    var kept = r;
    kept.handle = null;
    if (e.items.len < ended_max) {
        e.append(it.alloc(), kept) catch return;
    } else e.items[it.execs.ended_at] = kept;
    it.execs.ended_at = (it.execs.ended_at + 1) % ended_max;
}

/// The record of a process of `exec ... &` or `open "|..."`: the one of
/// `tcl::process`, else the newest of the ring.
pub fn findProc(it: *Interp, pid: i32) ?*ProcRec {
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

/// The pids of a list word. A word that is no integer, or that is
/// outside the range of a pid, gives a Tcl error and no panic.
pub fn pidArgs(it: *Interp, word: interp.Value) Error![]i32 {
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

/// The name of a signal and the text of Tcl for it.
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
