//! `ztcl::pty spawn -isolation vm` (the host side): one program on a
//! PTY of a guest of `ztcl::vm`, through the PTY form of `EXEC` of its
//! agent (`docs/dev/vm-agent.md`).
//!
//! `start` sends `EXEC` with bit 1 of the flags and the window size, and
//! waits for `STARTED` (`vmexec.startOne`, with its search of `PATH`).
//! The channel of the script is one end of a socket pair: Unix sockets
//! on Linux, and two TCP sockets of the loopback address on Windows,
//! whose `poll` takes only sockets (`sys.socketPair`). A thread of the
//! job relays with one `poll`:
//!
//! - the bytes that the script writes to the channel go to the guest as
//!   `STDIN` frames, and the agent writes them to the master side of the
//!   PTY of the guest;
//! - each `STDOUT` frame (the output of the master side) goes to the
//!   channel;
//! - the commands of the interpreter thread come on a second socket
//!   pair: `r` and the size sends `RESIZE`, `s` and a number sends
//!   `SIGNAL`, and `k` closes the connection, so the agent kills the
//!   program (`SIGKILL`).
//!
//! The queue to the channel stops the reads of the connection above
//! 256 KiB, and the queue to the guest stops the reads of the channel,
//! so a slow reader slows the writer. After `EXIT` and the last output
//! the thread shuts down the write side of its socket, and the script
//! reads the end of the stream. The end of the stream from the script
//! (a `close`) sends SIGHUP to the program. The free of the job deletes a guest of
//! `-isolation vm`, on the thread of the interpreter.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const interp = @import("interp/interp.zig");
const proc = @import("proc.zig");
const vmagent = @import("vmagent.zig");
const vmexec = @import("vmexec.zig");
const sys = @import("sys.zig");
const Interp = interp.Interp;
const Error = interp.Error;
const pa = std.heap.page_allocator;

const high_water = 256 << 10;
const chunk = 65536;

const Job = struct {
    link: vmexec.Link,
    pids: [1]i32 = .{0},
    /// The end of the socket pair of the thread. The channel has the
    /// other end.
    local: i32,
    /// The bytes for the channel that wait for its socket.
    obuf: std.ArrayList(u8) = .empty,
    opos: usize = 0,
    wake_r: i32,
    wake_w: i32,
    /// The bytes of a command that a read of the wake pipe cut in two.
    wake_left: [4]u8 = undefined,
    wake_n: u8 = 0,
    /// The window size: columns in the high 16 bits, rows in the low.
    size: std.atomic.Value(u32),
    code: std.atomic.Value(i32) = .init(0),
    exited: std.atomic.Value(bool) = .init(false),
    deadline: ?i64 = null,
    timed_out: bool = false,
    thread: ?std.Thread = null,
    done: std.atomic.Value(bool) = .init(false),
    codes: [1]i32 = .{0},
    end: proc.End = .{},
    timeout_ms: u32 = 0,
    fresh: ?vmexec.Fresh = null,

    fn oqueued(j: *const Job) usize {
        return j.obuf.items.len - j.opos;
    }

    fn exit(j: *Job, code: i32) void {
        if (j.exited.load(.acquire)) return;
        j.code.store(code, .release);
        j.exited.store(true, .release);
    }

    fn kill(j: *Job) void {
        if (!j.link.gone) j.link.drop();
        j.exit(-9);
    }
};

/// Parses each whole frame of the connection.
fn takeFrames(j: *Job) void {
    const l = &j.link;
    var pos: usize = 0;
    const b = l.rbuf.items;
    while (b.len - pos >= 5) {
        const len = std.mem.readInt(u32, b[pos..][0..4], .little);
        if (len == 0 or len > vmagent.max_payload + 1) {
            j.kill();
            return;
        }
        if (b.len - pos < 4 + len) break;
        const kind = b[pos + 4];
        const p = b[pos + 5 .. pos + 4 + len];
        pos += 4 + len;
        switch (kind) {
            vmagent.t_stdout, vmagent.t_stderr => j.obuf.appendSlice(pa, p) catch j.kill(),
            vmagent.t_exit => if (p.len >= 4) {
                l.exited = true;
                j.exit(std.mem.readInt(i32, p[0..4], .little));
            },
            else => {},
        }
    }
    std.mem.copyForwards(u8, l.rbuf.items[0 .. b.len - pos], b[pos..]);
    l.rbuf.shrinkRetainingCapacity(b.len - pos);
}

/// The commands of the interpreter thread: `k`, `r` cols rows, `s` sig.
fn takeWake(j: *Job) void {
    var b: [68]u8 = undefined;
    const left = j.wake_n;
    @memcpy(b[0..left], j.wake_left[0..left]);
    const got = switch (sys.read(j.wake_r, b[left..][0..64])) {
        .n => |m| m,
        else => return,
    };
    const n = left + got;
    j.wake_n = 0;
    var i: usize = 0;
    while (i < n) {
        const need: usize = switch (b[i]) {
            'r' => 5,
            's' => 2,
            else => 1,
        };
        if (n - i < need) {
            // Keep the start of the command for the next read.
            j.wake_n = @intCast(n - i);
            @memcpy(j.wake_left[0..j.wake_n], b[i..n]);
            return;
        }
        switch (b[i]) {
            'k' => {
                j.kill();
                // No script reads the rest of the output, and a channel
                // that is still open can have a full socket.
                j.obuf.clearRetainingCapacity();
                j.opos = 0;
            },
            'r' => if (!j.exited.load(.acquire)) j.link.put(vmagent.t_resize, b[i + 1 .. i + 5]),
            's' => if (!j.exited.load(.acquire)) j.link.put(vmagent.t_signal, b[i + 1 .. i + 2]),
            else => {},
        }
        i += need;
    }
}

fn loop(j: *Job) void {
    var buf: [chunk]u8 = undefined;
    var local_in = true;
    takeFrames(j);
    while (true) {
        const l = &j.link;
        const ended = j.exited.load(.acquire) or l.gone;
        if (ended and j.oqueued() == 0) return;
        if (l.gone) j.exit(-9);
        // Only the sockets with a want go to `poll`: a socket with none
        // still reports its hang-up, and the loop would spin.
        var fds: [3]sys.Want = undefined;
        var n: usize = 0;
        const lw: sys.Want = .{ .fd = l.fd, .read = !l.gone and j.oqueued() <= high_water, .write = !l.gone and l.queued() > 0 };
        const li: ?usize = if (lw.read or lw.write) blk: {
            fds[n] = lw;
            n += 1;
            break :blk n - 1;
        } else null;
        const cw: sys.Want = .{ .fd = j.local, .read = local_in and !ended and l.queued() <= high_water, .write = j.oqueued() > 0 };
        const ci: ?usize = if (cw.read or cw.write) blk: {
            fds[n] = cw;
            n += 1;
            break :blk n - 1;
        } else null;
        fds[n] = .{ .fd = j.wake_r, .read = true };
        const wi = n;
        n += 1;
        var wait_ms: i32 = -1;
        if (j.deadline) |d| {
            const left = d - vmexec.nowMs();
            if (left <= 0) {
                j.timed_out = true;
                j.deadline = null;
                j.kill();
                continue;
            }
            wait_ms = @intCast(@min(left, 1000));
        }
        vmexec.pollWants(fds[0..n], wait_ms);
        if (fds[wi].can_read) takeWake(j);
        const re: sys.Want = if (li) |k| fds[k] else .{ .fd = -1 };
        if ((re.can_read or re.can_write) and !l.gone) {
            if (re.can_write) {
                switch (sys.write(l.fd, l.wbuf.items[l.wpos..])) {
                    .n => |m| {
                        l.wpos += m;
                        if (l.wpos == l.wbuf.items.len) {
                            l.wbuf.clearRetainingCapacity();
                            l.wpos = 0;
                        }
                    },
                    .again => {},
                    .err => j.kill(),
                }
            }
            if (!l.gone and re.can_read) {
                switch (sys.read(l.fd, &buf)) {
                    .n => |m| if (m == 0) {
                        j.kill();
                    } else {
                        l.rbuf.appendSlice(pa, buf[0..m]) catch j.kill();
                        takeFrames(j);
                    },
                    .again => {},
                    .err => j.kill(),
                }
            }
        }
        const ce: sys.Want = if (ci) |k| fds[k] else .{ .fd = -1 };
        if (ce.can_write) {
            switch (sys.write(j.local, j.obuf.items[j.opos..])) {
                .n => |m| {
                    j.opos += m;
                    if (j.opos == j.obuf.items.len) {
                        j.obuf.clearRetainingCapacity();
                        j.opos = 0;
                    }
                },
                .again => {},
                // The channel closed: its output is gone.
                .err => {
                    j.obuf.clearRetainingCapacity();
                    j.opos = 0;
                },
            }
        }
        if (ce.can_read and local_in) {
            switch (sys.read(j.local, &buf)) {
                .n => |m| if (m == 0) {
                    // The script closed the channel: SIGHUP, as the close
                    // of a master side of the host gives. `pty.hangup`
                    // kills the program after its wait.
                    local_in = false;
                    l.put(vmagent.t_signal, &.{1});
                } else l.stdin(buf[0..m]),
                .again => {},
                .err => {
                    local_in = false;
                    j.kill();
                },
            }
        }
    }
}

fn threadMain(j: *Job) void {
    loop(j);
    j.link.drop();
    j.link.rbuf.deinit(pa);
    j.link.wbuf.deinit(pa);
    // The end of the stream for the reader of the channel.
    sys.shutdown(j.local, 1);
    j.codes[0] = j.code.load(.acquire);
    j.end = .{ .codes = &j.codes, .pids = &j.pids, .timed_out = j.timed_out, .timeout_ms = j.timeout_ms };
    j.done.store(true, .release);
}

/// Starts `p` in the guest `vm` on a PTY and gives the job and the end of
/// the channel. With `fresh`, the job owns that guest.
pub fn start(it: *Interp, connect: vmexec.Connect, vm: []const u8, p: *const proc.PtySpec, fresh: ?vmexec.Fresh) Error!proc.PtyStart {
    const a = it.alloc();
    var env: std.ArrayList([]const u8) = .empty;
    try env.appendSlice(a, p.env);
    var has_term = false;
    for (p.env) |e| if (std.mem.startsWith(u8, e, "TERM=")) {
        has_term = true;
    };
    if (!has_term) try env.append(a, "TERM=xterm-256color");
    const stage: proc.Stage = .{ .argv = p.argv };
    const r: proc.Remote = .{ .stages = &.{stage}, .env = env.items, .cwd = p.cwd };
    const t: u32 = if (p.timeout_ms == 0) 30000 else @min(p.timeout_ms, 30000);
    var link = try vmexec.startOne(it, connect, vm, &r, stage, true, t, .{ p.cols, p.rows });
    errdefer {
        link.drop();
        link.rbuf.deinit(pa);
    }
    // The channel takes one end of a pair of sockets, and the commands
    // of the interpreter thread come on another pair: `poll` of Windows
    // takes only sockets.
    const sp = sys.socketPair() orelse return it.fail("couldn't create a socket pair", .{});
    errdefer for (sp) |x| sys.close(x);
    const wp = sys.socketPair() orelse return it.fail("couldn't create a socket pair", .{});
    errdefer for (wp) |x| sys.close(x);
    vmexec.setNonblock(sp[1]);
    vmexec.setNonblock(wp[0]);
    vmexec.setNonblock(wp[1]);
    const j = try pa.create(Job);
    errdefer pa.destroy(j);
    j.* = .{
        .link = link,
        .local = sp[1],
        .wake_r = wp[0],
        .wake_w = wp[1],
        .size = .init(@as(u32, p.cols) << 16 | p.rows),
        .timeout_ms = p.timeout_ms,
        .fresh = fresh,
    };
    j.pids[0] = link.pid;
    if (p.timeout_ms > 0) j.deadline = vmexec.nowMs() + p.timeout_ms;
    j.thread = std.Thread.spawn(.{ .stack_size = sys.small_stack }, threadMain, .{j}) catch
        return it.fail("couldn't start a thread for the pty", .{});
    return .{ .job = .{ .ctx = j, .pids = &j.pids, .vt = &vtable, .pty = &ops, .owner = if (fresh) |f| f.it else null }, .fd = sp[0] };
}

const vtable: proc.Job.VTable = .{ .detach = detach, .wait = wait, .kill = kill, .done = isDone, .free = free };
const ops: proc.Job.PtyOps = .{ .resize = resize, .size = size, .signal = signal, .status = status };

fn job(ctx: *anyopaque) *Job {
    return @ptrCast(@alignCast(ctx));
}

fn wake(j: *Job, bytes: []const u8) void {
    _ = sys.write(j.wake_w, bytes);
}

fn detach(ctx: *anyopaque) bool {
    return job(ctx).thread != null;
}

fn wait(ctx: *anyopaque) *const proc.End {
    const j = job(ctx);
    if (j.thread) |t| {
        t.join();
        j.thread = null;
    }
    return &j.end;
}

fn kill(ctx: *anyopaque) void {
    wake(job(ctx), "k");
}

fn isDone(ctx: *anyopaque) bool {
    return job(ctx).done.load(.acquire);
}

fn free(ctx: *anyopaque) void {
    const j = job(ctx);
    if (!j.done.load(.acquire)) wake(j, "k");
    _ = wait(ctx);
    sys.close(j.wake_r);
    sys.close(j.wake_w);
    sys.close(j.local);
    j.obuf.deinit(pa);
    if (j.fresh) |f| {
        f.drop(f.it, f.name);
        pa.free(f.name);
    }
    pa.destroy(j);
}

fn resize(ctx: *anyopaque, cols: u16, rows: u16) void {
    const j = job(ctx);
    j.size.store(@as(u32, cols) << 16 | rows, .release);
    var b: [5]u8 = undefined;
    b[0] = 'r';
    std.mem.writeInt(u16, b[1..3], cols, .little);
    std.mem.writeInt(u16, b[3..5], rows, .little);
    wake(j, &b);
}

fn size(ctx: *anyopaque) [2]u16 {
    const v = job(ctx).size.load(.acquire);
    return .{ @intCast(v >> 16), @intCast(v & 0xffff) };
}

fn signal(ctx: *anyopaque, sig: u8) void {
    wake(job(ctx), &.{ 's', sig });
}

fn status(ctx: *anyopaque) ?i32 {
    const j = job(ctx);
    if (!j.exited.load(.acquire)) return null;
    return j.code.load(.acquire);
}

test "the frames of a PTY job: output, then the exit code" {
    const sp = sys.socketPair() orelse return error.NoPair;
    defer for (sp) |x| sys.close(x);
    var j: Job = .{ .link = .{ .fd = sp[0], .stdin_open = true }, .local = -1, .wake_r = -1, .wake_w = -1, .size = .init(0) };
    defer j.obuf.deinit(pa);
    defer j.link.rbuf.deinit(pa);
    defer j.link.wbuf.deinit(pa);
    const frames = "\x04\x00\x00\x00\x21abc" ++ "\x05\x00\x00\x00\x25\x07\x00\x00\x00" ++ "\x09\x00";
    try j.link.rbuf.appendSlice(pa, frames);
    takeFrames(&j);
    try std.testing.expectEqualStrings("abc", j.obuf.items);
    try std.testing.expect(j.exited.load(.acquire));
    try std.testing.expectEqual(@as(i32, 7), j.code.load(.acquire));
    // The start of a frame that is not whole stays in the buffer.
    try std.testing.expectEqual(@as(usize, 2), j.link.rbuf.items.len);
}

test "the commands of the interpreter thread become frames" {
    const wp = sys.socketPair() orelse return error.NoPair;
    defer for (wp) |x| sys.close(x);
    vmexec.setNonblock(wp[0]);
    var j: Job = .{ .link = .{ .fd = -1, .stdin_open = true }, .local = -1, .wake_r = wp[0], .wake_w = wp[1], .size = .init(0) };
    defer j.link.wbuf.deinit(pa);
    resize(&j, 100, 40);
    signal(&j, 28);
    takeWake(&j);
    try std.testing.expectEqualSlices(u8, "\x05\x00\x00\x00\x26\x64\x00\x28\x00" ++ "\x02\x00\x00\x00\x24\x1c", j.link.wbuf.items);
    try std.testing.expectEqual([2]u16{ 100, 40 }, size(&j));
}
