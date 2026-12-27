//! The channels for the slots of the C API of Tcl: typed functions with no
//! words of a script.
//!
//! Each one finds the channel by its name and calls the same function of
//! `chan.zig` as the command does, so a C extension and a script see the
//! same buffer, the same place, and the same errors. `cext/chan.zig` calls
//! them through the typed call `host.call` (`cext/zside.zig`).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const cmds = @import("cmds.zig");
const sys = @import("sys.zig");
const chan = @import("chan.zig");
const Value = chan.Value;
const Interp = chan.Interp;
const Error = chan.Error;
const find = chan.find;
const cmdFblocked = chan.cmdFblocked;
const cmdClose = chan.cmdClose;
const cmdFlush = chan.cmdFlush;
const cmdEof = chan.cmdEof;
const readLine = chan.readLine;
const cmdRead = chan.cmdRead;
const cmdSeek = chan.cmdSeek;
const cmdTell = chan.cmdTell;
const cmdConfigure = chan.cmdConfigure;
const cmdChan = chan.cmdChan;
/// The names of the open channels, for `Tcl_GetChannelNames`.
pub const channelNames = chan.channelNames;

fn slotWord(s: []const u8) Value {
    return .{ .str = s };
}

/// `read name ?n?`: all the data with no `n`.
pub fn slotRead(it: *Interp, name: []const u8, n: ?i64) Error!Value {
    if (n) |k| return cmdRead(it, &.{ slotWord("read"), slotWord(name), .{ .int = k } }, null);
    return cmdRead(it, &.{ slotWord("read"), slotWord(name) }, null);
}

/// `puts -nonewline name text`.
/// `Tcl_Ungets`: the bytes of `text`, one for each character, go back
/// into the input of the channel, at the start or at the end of the
/// buffered input. Gives their count.
pub fn slotUngets(it: *Interp, name: []const u8, text: []const u8, at_end: bool) Error!Value {
    const c = try find(it, slotWord(name));
    if (!c.readable) return it.fail("channel \"{s}\" wasn't opened for reading", .{c.name});
    var b: std.ArrayList(u8) = .empty;
    const view = std.unicode.Utf8View.init(text) catch return it.fail("bad text for Tcl_Ungets", .{});
    var cps = view.iterator();
    while (cps.nextCodepoint()) |cp| try b.append(it.alloc(), @truncate(cp));
    // The buffer keeps only the bytes from `rpos`.
    const a = it.alloc();
    var nb: std.ArrayList(u8) = .empty;
    if (!at_end) try nb.appendSlice(a, b.items);
    try nb.appendSlice(a, c.rbuf.items[c.rpos..]);
    if (at_end) try nb.appendSlice(a, b.items);
    c.rbuf.clearRetainingCapacity();
    try c.rbuf.appendSlice(it.alloc(), nb.items);
    c.rpos = 0;
    c.at_eof = false;
    c.hit_eof = false;
    c.blocked = false;
    return .{ .int = @intCast(b.items.len) };
}

/// Gives the count of bytes after the encoding and the line ends.
pub fn slotWrite(it: *Interp, name: []const u8, text: []const u8) Error!Value {
    const c = try find(it, slotWord(name));
    const w0 = c.wrote;
    _ = try cmds.cmdPuts(it, &.{ slotWord("puts"), slotWord("-nonewline"), slotWord(name), slotWord(text) }, null);
    return .{ .int = @intCast(c.wrote - w0) };
}

pub fn slotClose(it: *Interp, name: []const u8) Error!void {
    _ = try cmdClose(it, &.{ slotWord("close"), slotWord(name) }, null);
}

/// The list {count line} of `gets`: count -1 at the end of the data.
pub fn slotGets(it: *Interp, name: []const u8) Error!Value {
    const c = try find(it, slotWord(name));
    const g = try readLine(it, c);
    const count: i64 = if (g.got_any) @intCast(cmds.charCount(g.line)) else -1;
    return value.newList(it.alloc(), &.{ .{ .int = count }, slotWord(g.line) });
}

pub fn slotFlush(it: *Interp, name: []const u8) Error!void {
    _ = try cmdFlush(it, &.{ slotWord("flush"), slotWord(name) }, null);
}

/// `seek name offset whence`, with whence start, current, or end.
pub fn slotSeek(it: *Interp, name: []const u8, offset: i64, whence: []const u8) Error!void {
    _ = try cmdSeek(it, &.{ slotWord("seek"), slotWord(name), .{ .int = offset }, slotWord(whence) }, null);
}

pub fn slotTell(it: *Interp, name: []const u8) Error!Value {
    return cmdTell(it, &.{ slotWord("tell"), slotWord(name) }, null);
}

pub fn slotEof(it: *Interp, name: []const u8) Error!Value {
    return cmdEof(it, &.{ slotWord("eof"), slotWord(name) }, null);
}

pub fn slotBlocked(it: *Interp, name: []const u8) Error!Value {
    return cmdFblocked(it, &.{ slotWord("fblocked"), slotWord(name) }, null);
}

/// `chan pending dir name`.
pub fn slotPending(it: *Interp, dir: []const u8, name: []const u8) Error!Value {
    return cmdChan(it, &.{ slotWord("chan"), slotWord("pending"), slotWord(dir), slotWord(name) }, null);
}

/// `fconfigure name ?option? ?value?`.
pub fn slotConfigure(it: *Interp, name: []const u8, words: []const Value) Error!Value {
    const argv = try it.alloc().alloc(Value, words.len + 2);
    argv[0] = slotWord("fconfigure");
    argv[1] = slotWord(name);
    @memcpy(argv[2..], words);
    return cmdConfigure(it, argv, null);
}

/// The list {failed input output} of the channel `name`: 1 when
/// `fconfigure -blocking` fails, and the counts of `chan pending`.
pub fn slotState(it: *Interp, name: []const u8) Error!Value {
    const failed = if (slotConfigure(it, name, &.{slotWord("-blocking")})) |_| false else |e| blk: {
        if (e == error.OutOfMemory or it.uncatchable()) return e;
        break :blk true;
    };
    if (failed) return value.newList(it.alloc(), &.{ .{ .int = 1 }, .{ .int = -1 }, .{ .int = -1 } });
    return value.newList(it.alloc(), &.{ .{ .int = 0 }, try slotPending(it, "input", name), try slotPending(it, "output", name) });
}

/// `chan pipe`: the list of the names of the read and the write end.
pub fn slotPipe(it: *Interp) Error!Value {
    return cmdChan(it, &.{ slotWord("chan"), slotWord("pipe") }, null);
}

test "the typed channel functions of the C API work with no script" {
    if (sys.pipe() == null) return error.SkipZigTest;
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(interp.Capability.channels));
    const ends = try it.list(try slotPipe(&it));
    const r = try it.str(ends[0]);
    const wr = try it.str(ends[1]);
    _ = try slotWrite(&it, wr, "ab\ncd");
    try slotFlush(&it, wr);
    try slotClose(&it, wr);
    try std.testing.expectEqualStrings("2 ab", try it.str(try slotGets(&it, r)));
    try std.testing.expectEqualStrings("1", try it.str(try slotConfigure(&it, r, &.{slotWord("-blocking")})));
    try std.testing.expectEqualStrings("0 2 -1", try it.str(try slotState(&it, r)));
    try std.testing.expectEqualStrings("cd", try it.str(try slotRead(&it, r, null)));
    try std.testing.expectEqualStrings("1", try it.str(try slotEof(&it, r)));
    try std.testing.expectEqualStrings("-1 {}", try it.str(try slotGets(&it, r)));
    try slotClose(&it, r);
    try std.testing.expectError(error.TclError, slotTell(&it, r));
}
