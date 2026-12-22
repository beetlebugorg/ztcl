//! The parts of `exec` that are the same on each platform: the check of
//! a `~user` path, the channel of a `<@` or `>@` redirection, the error
//! of a program that the embedder denies, the deadline of a pipeline,
//! the strip of the last newline of the output, and the standard error
//! of `exec -ignorestderr`. `proc.zig` (POSIX) and `proc_windows.zig` use
//! them.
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
    const c = chan.lookup(it, name) orelse return it.fail("can not find channel named \"{s}\"", .{name});
    if (write) {
        if (!c.writable) return it.fail("channel \"{s}\" wasn't opened for writing", .{name});
        try chan.flushChannel(it, c);
        return if (c.wfd >= 0) c.wfd else c.fd;
    }
    if (!c.readable) return it.fail("channel \"{s}\" wasn't opened for reading", .{name});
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
