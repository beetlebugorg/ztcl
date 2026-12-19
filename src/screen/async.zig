//! The pictures of `ztcl::screen capture -command` (ztcl#2378): a job
//! that ends later, from the host or at once.
//!
//! On the web, iOS, and Android a picture waits for a picker or a dialog
//! of consent, so the command gives at once and the event loop runs the
//! script of `-command` with the result. The host gets the request through
//! `screenshot` of `Interp.hosts.device` and ends the job with `done` or
//! `failed`, from any thread, exactly once. On Linux and Windows the
//! command takes the picture first, and the job starts as done.
//!
//! A job has two owners, the interpreter and the host, and a count of
//! them: the last one frees it. The interpreter polls the job from the
//! event loop (`device.addPoller`); at the end, or at the deadline of
//! `-timeout`, it runs the script once with a dict, `result VALUE` or
//! `error MESSAGE code CODE`, and drops its part. A host that answers
//! after the deadline only drops its part. The memory of a job comes from
//! `std.heap.smp_allocator`, which each thread can use (in wasm,
//! `std.heap.wasm_allocator`, or the shared heap of `webthread.zig` in a
//! build with threads).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("../interp/interp.zig");
const value = @import("../value.zig");
const device = @import("../device.zig");
const Interp = interp.Interp;
const Value = value.Value;
const Error = interp.Error;

const builtin = @import("builtin");

/// Each thread can free a job. In wasm the page ends each job on the
/// thread of the interpreter. smp_allocator needs threads, and the
/// unikernel has one thread and no screen: its jobs get an allocator
/// that always fails.
const gpa = if (!builtin.cpu.arch.isWasm())
    (if (builtin.single_threaded) std.mem.Allocator.failing else std.heap.smp_allocator)
else if (builtin.single_threaded)
    std.heap.wasm_allocator
else
    @import("../webthread.zig").heap_allocator;

/// What the host is asked for.
pub const Request = struct {
    interactive: bool,
    /// The id of `-display`, or empty.
    display: []const u8,
    /// The id of `-window`, or null.
    window: ?u64,
    timeout_ms: u32,
};

/// The codes of a failure, as `ZTCL SCREEN NAME`.
pub const Code = enum { denied, canceled, unsupported, timeout, nowindow, nodisplay };

pub const Job = struct {
    lock: std.atomic.Mutex = .unlocked,
    owners: std.atomic.Value(u8) = .init(2),
    state: enum { waiting, ok, failed } = .waiting,
    png: []u8 = &.{},
    code: Code = .unsupported,
    message: []u8 = &.{},

    /// The host gives the PNG of the picture: the job copies it.
    pub fn done(j: *Job, png: []const u8) void {
        const copy = gpa.dupe(u8, png) catch {
            j.failed(.unsupported, "no memory for the picture");
            return;
        };
        j.set(.ok, copy, .unsupported, &.{});
        j.release();
    }

    /// The host gives a failure with its code and its text.
    pub fn failed(j: *Job, code: Code, message: []const u8) void {
        const copy: []u8 = gpa.dupe(u8, message) catch @constCast(&[_]u8{});
        j.set(.failed, &.{}, code, copy);
        j.release();
    }

    fn set(j: *Job, state: @TypeOf(j.state), png: []u8, code: Code, message: []u8) void {
        while (!j.lock.tryLock()) std.atomic.spinLoopHint();
        defer j.lock.unlock();
        if (j.state != .waiting) {
            gpa.free(png);
            gpa.free(message);
            return;
        }
        j.state = state;
        j.png = png;
        j.code = code;
        j.message = message;
    }

    /// Drops one owner; the last one frees the job.
    pub fn release(j: *Job) void {
        if (j.owners.fetchSub(1, .acq_rel) != 1) return;
        gpa.free(j.png);
        gpa.free(j.message);
        gpa.destroy(j);
    }
};

/// What becomes of the PNG: the options of `capture` that come after
/// the picture.
pub const Output = struct {
    region: ?[4]i64 = null,
    data: bool = false,
    file: ?[]const u8 = null,
};

/// Turns the PNG of a job into the result of the script.
pub const Finish = *const fn (it: *Interp, png: []const u8, out: Output) Error!Value;

/// The part of the interpreter: the script, the deadline, and the output.
/// Its memory is of the backing allocator of the heap of the interpreter,
/// out of reach of the collector.
const Watch = struct {
    job: *Job,
    script: []const u8,
    /// Null: no deadline, as with no event clock.
    deadline_ms: ?i64,
    out: Output,
    finish: Finish,
};

fn nowMs(it: *Interp) ?i64 {
    const us = @import("../event.zig").monotonicMicros(it) catch return null;
    return @divTrunc(us, 1000);
}

/// Starts a job: `start` gives it to the host, which then owns its part.
/// A host that does not take it gives false, and the job fails at once.
pub fn begin(it: *Interp, script: []const u8, timeout_ms: u32, out: Output, finish: Finish, start: *const fn (job: *Job, ctx: ?*anyopaque) bool, start_ctx: ?*anyopaque) Error!void {
    const j = try gpa.create(Job);
    j.* = .{};
    if (!start(j, start_ctx)) {
        j.owners.store(1, .monotonic);
        j.set(.failed, &.{}, .unsupported, gpa.dupe(u8, "the host has no screenshot") catch @constCast(&[_]u8{}));
    }
    try watch(it, j, script, timeout_ms, out, finish);
}

/// A job that is done at once: a picture of Linux or Windows.
pub fn ready(it: *Interp, script: []const u8, png: []const u8, out: Output, finish: Finish) Error!void {
    const j = try gpa.create(Job);
    j.* = .{ .owners = .init(1), .state = .ok, .png = try gpa.dupe(u8, png) };
    try watch(it, j, script, std.math.maxInt(u32), out, finish);
}

/// A job of Linux or Windows that failed at once, with the code and the
/// text of the error: its script runs with the error.
pub fn failNow(it: *Interp, script: []const u8, code: []const u8, message: []const u8) Error!void {
    const j = try gpa.create(Job);
    j.* = .{ .owners = .init(1), .state = .failed, .code = codeOf(code), .message = try gpa.dupe(u8, message) };
    try watch(it, j, script, std.math.maxInt(u32), .{}, undefinedFinish);
}

fn undefinedFinish(_: *Interp, _: []const u8, _: Output) Error!Value {
    unreachable;
}

fn codeOf(code: []const u8) Code {
    const names = [_]struct { []const u8, Code }{
        .{ "ZTCL SCREEN DENIED", .denied },       .{ "ZTCL SCREEN CANCELED", .canceled },
        .{ "ZTCL SCREEN TIMEOUT", .timeout },     .{ "ZTCL SCREEN NOWINDOW", .nowindow },
        .{ "ZTCL SCREEN NODISPLAY", .nodisplay },
    };
    for (names) |n| if (std.mem.startsWith(u8, code, n[0])) return n[1];
    return .unsupported;
}

fn watch(it: *Interp, j: *Job, script: []const u8, timeout_ms: u32, out: Output, finish: Finish) Error!void {
    const b = it.heap.backing;
    const w = b.create(Watch) catch {
        j.release();
        return error.OutOfMemory;
    };
    w.* = .{ .job = j, .script = &.{}, .deadline_ms = null, .out = out, .finish = finish };
    w.out.file = null;
    errdefer close(it, w);
    w.script = try b.dupe(u8, script);
    if (out.file) |f| w.out.file = try b.dupe(u8, f);
    if (nowMs(it)) |now| w.deadline_ms = now + timeout_ms;
    try device.addPoller(it, .{ .ctx = w, .poll = poll, .close = close });
}

fn close(it: *Interp, ctx: *anyopaque) void {
    const w: *Watch = @ptrCast(@alignCast(ctx));
    const b = it.heap.backing;
    w.job.release();
    b.free(w.script);
    if (w.out.file) |f| b.free(f);
    b.destroy(w);
}

fn poll(cur: *Interp, it: *Interp, ctx: *anyopaque) Error!bool {
    const w: *Watch = @ptrCast(@alignCast(ctx));
    const j = w.job;
    while (!j.lock.tryLock()) std.atomic.spinLoopHint();
    var state = j.state;
    if (state == .waiting and w.deadline_ms != null and (nowMs(it) orelse 0) >= w.deadline_ms.?) {
        j.state = .failed;
        j.code = .timeout;
        state = .failed;
    }
    j.lock.unlock();
    if (state == .waiting) return false;
    const a = it.alloc();
    const d: Value = blk: {
        if (state == .ok) {
            if (w.finish(it, j.png, w.out)) |v| {
                break :blk try value.newList(a, &.{ .{ .str = "result" }, v });
            } else |e| {
                if (e != error.TclError) return e;
                break :blk try value.newList(a, &.{ .{ .str = "error" }, it.result, .{ .str = "code" }, it.err.code });
            }
        }
        const msg: []const u8 = if (j.message.len > 0) try a.dupe(u8, j.message) else switch (j.code) {
            .timeout => "the screenshot took longer than its -timeout",
            .canceled => "the screenshot was canceled",
            .denied => "the system refused the screenshot",
            else => "the host could not take the screenshot",
        };
        const code = try std.fmt.allocPrint(a, "ZTCL SCREEN {s}", .{upper(j.code)});
        break :blk try value.newList(a, &.{ .{ .str = "error" }, .{ .str = msg }, .{ .str = "code" }, .{ .str = code } });
    };
    const script = try a.dupe(u8, w.script);
    device.removePoller(it, w);
    close(it, w);
    var text: std.ArrayList(u8) = .empty;
    try text.appendSlice(a, script);
    try text.append(a, ' ');
    try value.appendElement(a, &text, try it.str(d), false);
    try @import("../event.zig").runEvent(cur, it, text.items);
    return true;
}

fn upper(c: Code) []const u8 {
    return switch (c) {
        .denied => "DENIED",
        .canceled => "CANCELED",
        .unsupported => "UNSUPPORTED",
        .timeout => "TIMEOUT",
        .nowindow => "NOWINDOW",
        .nodisplay => "NODISPLAY",
    };
}
