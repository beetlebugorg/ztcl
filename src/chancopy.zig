//! `fcopy` and `chan copy`: the bytes or the characters of one channel go to
//! another one.
//!
//! `copyData` takes what the input has read ahead, one chunk at a time. With no
//! conversion on either side the bytes go as they are. Else the chunk is decoded
//! and written as text. Tcl 9 counts `-size` in characters, and Tcl 8.6 in
//! bytes. With `-command` each turn of the event loop moves one part (`Fcopy`).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const value = @import("value.zig");
const cmds = @import("cmds.zig");
const sys = @import("sys.zig");
const event = @import("event.zig");
const chan = @import("chan.zig");
const Value = chan.Value;
const Interp = chan.Interp;
const Cmd = chan.Cmd;
const Error = chan.Error;
const flushOut = chan.flushOut;
const Channel = chan.Channel;
const sync = chan.sync;
const copying = chan.copying;
const copyEnd = chan.copyEnd;
const find = chan.find;
const sysError = chan.sysError;
const fill = chan.fill;
const decode = chan.decode;
const decodeTable = chan.decodeTable;
const writeText = chan.writeText;
const rawOut = chan.rawOut;
const writeRaw = chan.writeRaw;
const charSpan = chan.charSpan;
const applyBlocking = chan.applyBlocking;

pub fn cmdFcopy(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 3 or argv.len > 7 or argv.len % 2 == 0) return it.wrongArgs("fcopy input output ?-size size? ?-command callback?");
    const from = try find(it, argv[1]);
    const to = try find(it, argv[2]);
    if (copying(from, true)) return it.fail("channel \"{s}\" is busy", .{from.name});
    if (copying(to, false)) return it.fail("channel \"{s}\" is busy", .{to.name});
    if (!from.readable) return it.fail("channel \"{s}\" wasn't opened for reading", .{from.name});
    if (!to.writable) return it.fail("channel \"{s}\" wasn't opened for writing", .{to.name});
    var limit: ?usize = null;
    var command: ?Value = null;
    var i: usize = 3;
    while (i + 1 < argv.len) : (i += 2) {
        // A unique start of an option names it, as in Tcl: -s is -size.
        const o = try it.str(argv[i]);
        const size = std.mem.startsWith(u8, "-size", o);
        const cmd = std.mem.startsWith(u8, "-command", o);
        if (size and cmd) return it.failWord("TCL LOOKUP INDEX option", o, "ambiguous option \"{s}\": must be -size or -command", .{o});
        if (size) {
            const n = try it.int(argv[i + 1]);
            if (n >= 0) limit = @intCast(n);
        } else if (cmd) {
            command = argv[i + 1];
        } else return it.failWord("TCL LOOKUP INDEX option", o, "bad option \"{s}\": must be -size or -command", .{o});
    }
    if (command) |cb| {
        // A background copy: each step copies the data that is ready
        // and does not block, then the callback runs with the count.
        const task = try it.alloc().create(Fcopy);
        task.* = .{ .from = from, .to = to, .limit = limit, .command = cb };
        from.copy_in = task;
        to.copy_out = task;
        try event.later(it, 0, fcopyStep, task);
        return Value.empty;
    }
    // Both channels are busy for another `fcopy` of a script that runs
    // during the copy: a handler of `chan create` or `chan push`.
    const task = try it.alloc().create(Fcopy);
    task.* = .{ .from = from, .to = to, .limit = limit, .command = Value.empty };
    from.copy_in = task;
    to.copy_out = task;
    defer {
        if (from.copy_in == task) copyEnd(from, true);
        if (to.copy_out == task) copyEnd(to, false);
    }
    // A copy with no -command blocks until it ends (fcopy.n): a
    // nonblocking input blocks for the copy, so a short read is no end.
    const unblock = !from.blocking and from.drv == null;
    if (unblock) applyBlocking(from, true);
    defer if (unblock) applyBlocking(from, false);
    var total: usize = 0;
    var read_side = false;
    copyData(it, from, to, limit, &total, &read_side) catch |e| {
        if (to.drv != null and !read_side) return copyFail(it, e, to, "writing");
        return e;
    };
    // The copy ends with the output written, as in Tcl.
    flushOut(it, to) catch |e| {
        if (to.drv != null) return copyFail(it, e, to, "writing");
        return e;
    };
    return .{ .int = @intCast(total) };
}

/// Reads more bytes for a copy. A reflected channel that has no data yet
/// is read again when the copy blocks, so a blocked read is not the end.
fn fillCopy(it: *Interp, from: *Channel, read_side: *bool) Error!bool {
    read_side.* = true;
    const r = try fillCopyIn(it, from);
    read_side.* = false;
    return r;
}

fn fillCopyIn(it: *Interp, from: *Channel) Error!bool {
    while (true) {
        if (from.drv != null) {
            const got = fill(it, from) catch |e| return copyFail(it, e, from, "reading");
            if (got) return true;
        } else if (try fill(it, from)) return true;
        if (from.drv == null or !from.blocked or !from.blocking) return false;
        from.blocked = false;
    }
}

/// A script error of a reflected driver ends a copy with the error of the
/// channel and EINVAL, as in Tcl: the message of the driver is lost.
/// This follows TclCopyChannel and CopyData in generic/tclIO.c of Tcl 8.6.
fn copyFail(it: *Interp, e: Error, c: *Channel, what: []const u8) Error {
    if (e != error.TclError or it.uncatchable()) return e;
    const f: sys.Fail = .{ .name = "EINVAL", .text = "invalid argument" };
    return sysError(it, f, std.fmt.allocPrint(it.alloc(), "error {s} \"{s}\": ", .{ what, c.name }) catch return error.OutOfMemory);
}

/// Copies input to output until the end of the input, `limit` bytes,
/// or no data without a block. The bytes count as read before the write:
/// a write to a file drops its read buffer, so for one channel as input
/// and output, or for an output whose script reads the input, the write
/// changes the place in the read buffer.
fn copyData(it: *Interp, from: *Channel, to: *Channel, limit: ?usize, total: *usize, read_side: *bool) Error!void {
    while (limit == null or total.* < limit.?) {
        if (from.rpos >= from.rbuf.items.len) {
            // The output of a copy is unbuffered, as in Tcl
            // (TclCopyChannel, tclIO.c): the bytes go out before the
            // next read, which can wait for the other side to answer
            // them (io-53.12.1).
            try flushOut(it, to);
            if (!try fillCopy(it, from, read_side)) break;
        }
        var chunk = from.rbuf.items[from.rpos..];
        // The write empties the read buffer of a channel that is also the
        // output, and the script of a layer can close the input: the copy
        // keeps bytes of its own, as `fillMore` does.
        const tmp = it.heap.eagerAllocator();
        const pins = it.gc.pins.items.len;
        const own: ?[]u8 = if (from == to or to.drv != null or to.xform != null) try tmp.dupe(u8, chunk) else null;
        defer if (own) |b| {
            it.gc.pins.items.len = pins;
            tmp.free(b);
        };
        if (own) |b| {
            if (comptime @import("gc.zig").precise) try it.pin(@intFromPtr(b.ptr));
            chunk = b;
        }
        const all = chunk;
        if (limit) |n| chunk = chunk[0..@min(chunk.len, n - total.*)];
        if (from.enc) |e| {
            const r = try decodeTable(it, from, e, chunk, from.hit_eof, std.math.maxInt(usize));
            // A binary output takes the UTF-8 bytes of the text as they are.
            // Tcl 9 checks the text against the profile of a binary output.
            from.rpos += r.used;
            if (!it.tcl9() and try rawOut(it, to)) try writeRaw(it, to, r.text, false) else try writeText(it, to, r.text);
            total.* += r.used;
            // The first bytes of a character wait for the rest.
            if (r.used < chunk.len and !from.hit_eof and !try fillCopy(it, from, read_side)) break;
            continue;
        }
        // Binary input to binary output: the bytes, with no conversion. At 8.6
        // UTF-8 text goes the same way, and `-size` can cut a character.
        if ((from.binary or !it.tcl9()) and from.enc == null and from.input == .lf and try rawOut(it, to)) {
            from.rpos += chunk.len;
            try writeRaw(it, to, chunk, false);
            total.* += chunk.len;
        } else if (from.binary and from.enc == null and to.enc != null and from.input == .lf and it.tcl9()) {
            // Tcl 9: each byte of a binary input is the character of its
            // code, 0 to 255, for an output with an encoding, so the profile
            // of the output checks it (io-52.11).
            var text: std.ArrayList(u8) = .empty;
            for (chunk) |b| {
                var buf: [2]u8 = undefined;
                const n = std.unicode.utf8Encode(b, &buf) catch unreachable;
                try text.appendSlice(it.alloc(), buf[0..n]);
            }
            from.rpos += chunk.len;
            try writeText(it, to, text.items);
            total.* += chunk.len;
        } else if (from.binary and from.enc == null and to.enc != null and from.input == .lf) {
            // Binary input is UTF-8 text for an output with an encoding.
            // The bytes of an unfinished character wait for the rest.
            // At the size limit they do not wait: Tcl counts bytes here.
            // This follows CopyData and WriteChars in generic/tclIO.c of
            // Tcl 8.6: binary input goes to the output as characters.
            var n = chunk.len;
            const at_limit = limit != null and total.* + chunk.len >= limit.?;
            if (!from.hit_eof and !at_limit) {
                var k: usize = 0;
                while (k < 3 and k < n) : (k += 1) {
                    const b = chunk[n - 1 - k];
                    if (b & 0xC0 == 0x80) continue;
                    const need: usize = if (b >= 0xF0) 4 else if (b >= 0xE0) 3 else if (b >= 0xC0) 2 else 1;
                    if (need > k + 1) n -= k + 1;
                    break;
                }
            }
            if (n == 0) {
                // At the end of the input, the next pass writes the bytes.
                if (!try fillCopy(it, from, read_side) and !from.hit_eof) break;
                continue;
            }
            from.rpos += n;
            try writeText(it, to, chunk[0..n]);
            total.* += n;
            continue;
        } else if (limit != null and it.tcl9() and !from.binary) {
            // Tcl 9 counts the -size of a text input in characters
            // (io-52.24): a character that the buffer cuts waits for the
            // rest.
            const r = charSpan(from, all, limit.? - total.*, from.hit_eof);
            if (r.end == 0) {
                if (!try fillCopy(it, from, read_side)) break;
                continue;
            }
            const text = try decode(it, from, all[0..r.end], false);
            from.rpos += r.end;
            try writeText(it, to, text);
            total.* += r.chars;
            continue;
        } else {
            // A byte that the profile rejects ends the copy with the text
            // before it written first, as Tcl 9 does (io-14).
            const text = decode(it, from, chunk, false) catch |err| {
                if (err == error.TclError) if (it.err.data) |d| if (d == .str and d.str.len > 0) {
                    from.rpos += chunk.len;
                    try writeText(it, to, d.str);
                };
                return err;
            };
            from.rpos += chunk.len;
            // Tcl 8.6 writes the UTF-8 bytes of a text input to a binary
            // output (io-13); Tcl 9 counts the characters of the text
            // (io-12).
            if (!it.tcl9() and try rawOut(it, to)) {
                try writeRaw(it, to, text, false);
                total.* += text.len;
            } else {
                try writeText(it, to, text);
                total.* += cmds.charCount(text);
            }
        }
    }
    if (from.hit_eof and from.rpos >= from.rbuf.items.len) from.at_eof = true;
}

/// An `fcopy`: the record of a background one lives to its end.
pub const Fcopy = struct {
    from: *Channel,
    to: *Channel,
    limit: ?usize,
    command: Value,
    total: usize = 0,
};

fn fcopyStep(it: *Interp, ctx: *anyopaque) Error!void {
    const task: *Fcopy = @ptrCast(@alignCast(ctx));
    const a = it.alloc();
    // The records are the ones of the copy, whichever interpreter holds
    // the channels now. The close of a channel ends the copy with no
    // callback.
    const from = task.from;
    const to = task.to;
    if (from.copy_in != task or to.copy_out != task) {
        if (from.copy_in == task) copyEnd(from, true);
        if (to.copy_out == task) copyEnd(to, false);
        return;
    }
    for ([_]*Channel{ from, to }) |c| sync(it, c) catch |e| {
        if (e != error.TclError or it.uncatchable()) return e;
        // A handler of the channel runs now.
        it.err.active = false;
        it.result = Value.empty;
        return event.later(it, 5, fcopyStep, task);
    };
    var err: ?[]const u8 = null;
    // The step reads only the data that is ready.
    const was = from.blocking;
    if (was and !from.mem) sys.setBlocking(from.fd, false);
    from.blocking = false;
    var rs = false;
    copyData(it, from, to, task.limit, &task.total, &rs) catch |e| {
        if (e != error.TclError or it.uncatchable()) return e;
        err = try it.str(it.result);
    };
    from.blocking = was;
    if (was and !from.mem) sys.setBlocking(from.fd, true);
    const done = err != null or from.at_eof or (task.limit != null and task.total >= task.limit.?);
    if (!done) {
        from.blocked = false;
        return event.later(it, 5, fcopyStep, task);
    }
    flushOut(it, to) catch {};
    copyEnd(from, true);
    copyEnd(to, false);
    var words: std.ArrayList(Value) = .empty;
    try words.appendSlice(a, try it.list(task.command));
    try words.append(a, .{ .int = @intCast(task.total) });
    if (err) |m| try words.append(a, .{ .str = m });
    try event.runEvent(it, it, try it.str(try value.wrapList(a, words.items)));
}
