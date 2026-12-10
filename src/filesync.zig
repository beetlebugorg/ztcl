//! The optional `ztcl::file` command: flush a file channel and sync it
//! to the disk, or sync a folder after a rename (capability `file`).
//!
//! `sync CHANNEL` writes the buffer of the channel with `flush`, then
//! syncs its descriptor: `fsync` on Linux, `F_FULLFSYNC` on macOS, and
//! `FlushFileBuffers` on Windows. A channel that is not a file of the
//! disk is an error.
//!
//! `sync -dir PATH` opens the folder through the jail of `fsroot.zig`
//! and syncs it, so a rename into the folder is on the disk before the
//! command gives its result. On Windows the command does nothing and
//! gives no error, since a folder has no `FlushFileBuffers`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const interp = @import("interp.zig");
const value = @import("value.zig");
const fsroot = @import("fsroot.zig");
const sys = @import("sys.zig");
const chan = @import("chan.zig");
const Value = value.Value;
const Interp = interp.Interp;
const Cmd = interp.Cmd;
const Error = interp.Error;

const usage = "ztcl::file sync ?-dir? channel";

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn syncChannel(it: *Interp, v: Value) Error!Value {
    const name = try it.str(v);
    const c = try chan.findChannel(it, v);
    if (c.kind != .file or c.mem or c.fd < 0 or c.ext != null or c.refl != null or c.pty) {
        return it.failCode("ZTCL FILE SYNC CHANNEL", "channel \"{s}\" is not a file", .{name});
    }
    try chan.flushChannel(it, c);
    if (sys.syncFile(chan.writeFd(c))) |e| return fsroot.posixError(it, e, "could not sync channel: ");
    return Value.empty;
}

fn syncDir(it: *Interp, path: []const u8) Error!Value {
    const rel = try fsroot.need(it, path);
    // Windows has no sync of a folder. The path still goes through the
    // jail, so a path outside the root is an error.
    if (comptime builtin.os.tag == .windows) return Value.empty;
    const fd = switch (try fsroot.openRel(it, rel, .{ .directory = true }, 0)) {
        .fd => |x| x,
        .err => |e| return fsroot.posixError(it, e, "could not sync folder: "),
    };
    defer sys.close(fd);
    if (sys.syncDir(fd)) |e| return fsroot.posixError(it, e, "could not sync folder: ");
    return Value.empty;
}

/// The arguments after the word `sync`, for `ztcl::file sync` and for
/// `file sync`. `cmd` is the command word of the usage text.
pub fn syncArgs(it: *Interp, cmd: []const u8, args: []const Value) Error!Value {
    if (args.len < 1) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s} sync ?-dir? channel\"", .{cmd});
    if (eql(try it.str(args[0]), "-dir")) {
        if (args.len != 2) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s} sync -dir path\"", .{cmd});
        return syncDir(it, try it.str(args[1]));
    }
    if (args.len != 1) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s} sync channel\"", .{cmd});
    return syncChannel(it, args[0]);
}

fn cmdFile(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs(usage);
    const sub = try it.str(argv[1]);
    if (!eql(sub, "sync")) return it.failWord("TCL LOOKUP SUBCOMMAND", sub, "unknown subcommand \"{s}\": must be sync", .{sub});
    return syncArgs(it, "ztcl::file", argv[2..]);
}

pub fn register(it: *Interp) std.mem.Allocator.Error!void {
    try it.register("ztcl::file", cmdFile);
}
