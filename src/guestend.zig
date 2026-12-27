//! The end of the guests of `-isolation vm` that no script can close: a
//! limit stopped the script, or the interpreter of the guest goes away
//! (ztcl#1330).
//!
//! A job with an `owner` (`proc.Job`) has a guest of its own. The walk
//! goes through the channels and the background jobs of an interpreter,
//! then through its children. The kill and the free of a job end its
//! programs and delete its guest. The channel of the job stays, with no
//! job and no process ids.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const builtin = @import("builtin");
const Interp = @import("interp/interp.zig").Interp;
const chan = @import("chan.zig");
const sys = @import("sys.zig");
const linux = sys.os;
const pty_mod = if (builtin.os.tag == .windows) @import("pty_windows.zig") else @import("pty.zig");

/// Kills and frees each job of the tree of `it` that owns its guest, after
/// a limit stopped the script (ztcl#1330). A channel of such a job stays
/// open: a read gives the end of the file, and a write gives an error.
pub fn abandonFresh(it: *Interp) void {
    dropFresh(it, null);
}

/// The interpreter `gone` ends. Another interpreter can hold a channel
/// whose guest is one of `gone` (`interp transfer`).
pub fn abandonOwned(gone: *Interp) void {
    if (gone.execs.pty_fresh == null or gone.parent == null) return;
    var root = gone;
    while (root.parent) |p| root = p;
    dropFresh(root, gone);
}

/// Kills and frees the jobs in `it` and its children whose guest belongs
/// to `owner`, or to any interpreter with null.
fn dropFresh(it: *Interp, owner: ?*const Interp) void {
    // A program of `ztcl build --strip` can have no channels, and then no table.
    if (comptime sys.channels) for (it.chans.table.values()) |c| {
        // Interpreters with heaps of their own share a channel as records, and
        // only the one with the state has the job. The others can have an old copy.
        if (c.state() != c) continue;
        const job = c.job orelse continue;
        const has = job.owner orelse continue;
        if (owner != null and has != owner.?) continue;
        c.job = null;
        c.pids = &.{};
        if (c.pty) pty_mod.jobGone(c) else unblockJob(c);
        job.vt.kill(job.ctx);
        job.vt.free(job.ctx);
    };
    // Windows has no pipeline in a guest, so it has no list of jobs.
    if (comptime @hasField(@TypeOf(it.execs), "jobs")) {
        var k: usize = 0;
        while (k < it.execs.jobs.items.len) {
            const job = it.execs.jobs.items[k];
            if (job.owner == null or (owner != null and job.owner.? != owner.?)) {
                k += 1;
                continue;
            }
            _ = it.execs.jobs.orderedRemove(k);
            job.vt.kill(job.ctx);
            job.vt.free(job.ctx);
        }
    }
    var kids = it.children.valueIterator();
    while (kids.next()) |k| dropFresh(k.*.it, owner);
}

/// Puts the read end of an ended pipe in the place of the output of the
/// programs. The thread of the job can wait in a write to that output when
/// the pipe is full and the script does not read. The close of the old read
/// end stops the write, so the free of the job can join the thread.
fn unblockJob(c: *chan.Channel) void {
    if (comptime builtin.os.tag == .windows) return;
    if (!c.readable or c.read_closed) return;
    const p = sys.pipe() orelse return;
    _ = linux.dup3(p[0], c.fd, @as(u32, @bitCast(linux.O{ .CLOEXEC = true })));
    sys.close(p[0]);
    sys.close(p[1]);
}
