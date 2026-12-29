//! The limits of an interpreter: the memory points, the collector, the holds and the roots, the cancel of an evaluation, and the compute units.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const I = @import("interp.zig");
const Interp = I.Interp;
const std = @import("std");
const Allocator = std.mem.Allocator;
const value = @import("../value.zig");
const cmds = @import("../cmds.zig");
const vm = @import("../vm.zig");
const thread_mod = @import("../thread.zig");
const trace = @import("../trace.zig");
const gc = @import("../gc.zig");
const Value = I.Value;
const Error = I.Error;
const Script = I.Script;
const Command = I.Command;
const host_margin: usize = 128;
const scrub_bytes = Interp.scrub_bytes;
const cancel_max = Interp.cancel_max;
const cancel_bits = Interp.cancel_bits;
const list = Interp.list;
const eval = Interp.eval;
const call = Interp.call;
const level = Interp.level;

/// Starts a collection at each Nth allocation. Zero turns the mode off.
pub fn setGcStress(it: *Interp, n: u32) void {
    it.heap.stress = n;
    it.heap.stress_left = 0;
    it.heap.stress_alloc = n != 0 and gc.native_scan;
    const root = it.heapRoot();
    root.counter.rearm(if (n != 0) 0 else @import("../heap.zig").min_threshold);
}

/// The count of collections that the heap ran.
pub fn gcCount(it: *const Interp) u64 {
    return it.heap.collections;
}

/// Runs a collection now. Only the roots of the collector keep a
/// value: use `hold` for a value of the embedder.
pub fn collect(it: *Interp) void {
    it.gc.manual = true;
    defer it.gc.manual = false;
    it.heap.roots_ctx = it;
    if (gc.allowed(it)) @import("../heap.zig").collect(it.heap);
}

/// The limit check of a safe point. `trip` is at or above the limit:
/// the memory limit is reached, or a collection is due. `vm_point`
/// is true only in `vm.exec`, where each live value is in memory
/// that the collector reads.
pub inline fn memPoint(it: *Interp, vm_point: bool) Error!void {
    const observe = @import("../observehook.zig");
    if (observe.hooks.load(.acquire) != null and observe.aside(it, &observeStep)) return;
    return it.memPointCold(vm_point);
}

/// The observe service sends the interpreter to `memPoint` to write
/// its stack: it stores the largest number in `trip`. `sync` sets
/// `trip` again from the counts. With no other reason for the check,
/// the result is true, and the check ends there. So the meter, the
/// threshold of the next collection, and each count stay as with no
/// service. The function runs on the stack of `observehook.aside`,
/// not on the native stack of the script. The collector scans each
/// word of the native stack, and a word that a frame did not write
/// yet holds the word of an older call at that depth. A frame of a
/// request, or the zeros of `memPointCold`, changed those old words.
/// So the live bytes with the service on differed from the live bytes
/// with it off (rule 10, #2484).
pub fn observeStep(p: *anyopaque) callconv(.c) bool {
    const it: *Interp = @ptrCast(@alignCast(p));
    const root = it.heapRoot();
    @import("../observehook.zig").publish(it);
    root.counter.sync();
    // The decision reads the counts alone: the service can ask again
    // at any time, and a new request must not send the check on to
    // `memPointCold`, whose zeros on the stack change the live bytes.
    return root.counter.tripOfCounts() < it.mem_limit and it.cancel_flags.load(.acquire) == 0;
}

/// The check of a safe point when `trip` is set and a request of the
/// observe service is not the only reason. First it writes zeros on
/// the native stack below this frame, where the frames of the check
/// and of the collection go. The collector scans each word of those
/// frames, and a word that a frame did not write yet holds the word
/// of an older call at that depth, for example of an allocation. An
/// old word that named a dead list kept it, so the live bytes
/// depended on the calls before the collection, and the memory count
/// with the observe service on differed from the count with it off
/// (rule 10). `max_native` is at most half of each stack (a
/// coroutine, a thread, the main thread of the host), so a frame
/// within it has more room below than the zeros need. A frame past it
/// (the check that fails comes later) writes no zeros (rule 5).
pub noinline fn memPointCold(it: *Interp, vm_point: bool) Error!void {
    @branchHint(.cold);
    if (comptime !@import("builtin").cpu.arch.isWasm()) {
        if (it.native_base -| @frameAddress() + scrub_bytes < it.max_native) scrubStack();
    }
    return it.memPointBody(vm_point);
}

/// Writes zeros on the native stack below the base of an outermost
/// script. Its frames go on stack that the host used before: an
/// earlier script, maybe of an interpreter that is gone, whose heap
/// had the same addresses. A word that a frame did not write yet holds
/// the word of that older call, and a collection reads it as a
/// pointer. So the live bytes depended on what the thread ran before,
/// not only on the script (rules 4 and 10, #2484). The check of a safe
/// point writes zeros only below its own frame, not in the frames of
/// the script above it.
pub inline fn scrubBase(it: *Interp) void {
    if (comptime @import("builtin").cpu.arch.isWasm()) return;
    if (host_margin + scrub_bytes < it.max_native) scrubStack();
}

/// Marks the native stack for `scrubEnd`, `scrubNative`, and `child.leave`:
/// the calls that run now leave old pointers there. A memory check does it,
/// and each MiB that a child with a memory limit takes (`Heap.grow_fn`). A
/// call can end with a big value and no check, and the check of a later call
/// then found the old pointer (ztcl#2630).
pub fn scrubMark(ctx: *anyopaque) void {
    const it: *Interp = @ptrCast(@alignCast(ctx));
    it.scrub_level = Interp.scrub_all;
    it.scrub_count +%= 1;
    it.scrub_leave = true;
}

/// The end of a call, in the function that made it: writes zeros on the
/// native stack that the call used, when `scrubMark` ran in it. A
/// deeper call that ended first cleaned only the stack below itself, so
/// each level on the way out needs this one time (ztcl#2624).
pub inline fn scrubEnd(it: *Interp) void {
    if (it.scrub_level > it.frame.level) it.scrubCall();
}

/// `scrubEnd` for a native command. `count` is the `scrub_count` from
/// before the command.
pub inline fn scrubNative(it: *Interp, count: u32) void {
    if (it.scrub_count != count) it.scrubCall();
}

/// Writes zeros on the native stack that a call that ended used. `scrubCold` writes the most of
/// them, but its own frame and its saved registers cover the first words
/// below the caller, and an old word stays in a slot there that it does
/// not use. So `scrubTop` then writes zeros on those words with no frame
/// in between.
pub inline fn scrubCall(it: *Interp) void {
    if (scrubCold(it)) scrubTop();
}

/// Gives false when it wrote no zeros: the stack has no room for them.
noinline fn scrubCold(it: *Interp) bool {
    @branchHint(.cold);
    const first = it.scrub_level == Interp.scrub_all;
    it.scrub_level = it.frame.level;
    it.scrub_count +%= 1;
    if (comptime @import("builtin").cpu.arch.isWasm()) return false;
    const here = @frameAddress();
    // The stack below the last place is clean, so a deep recursion that
    // ends writes each part one time. A place on another stack, or one
    // above this frame, gives a large length and so the full size.
    const len = if (first) scrub_bytes else @min(here -% it.scrub_at +| host_margin, scrub_bytes);
    it.scrub_at = here;
    if (it.native_base -| here + scrub_bytes >= it.max_native) return false;
    scrubPart(len);
    return true;
}

/// Writes zeros on the 512 bytes below the stack pointer of the function
/// that has this call. That function calls others, so it keeps nothing
/// there. A call of `scrubStack` must come first: it touches each page.
/// An architecture with no code here keeps those words, which can only
/// keep a dead value for longer.
pub inline fn scrubTop() void {
    switch (comptime @import("builtin").cpu.arch) {
        .x86_64 => asm volatile (
            \\movq $-64, %%rcx
            \\1: movq $0, (%%rsp,%%rcx,8)
            \\incq %%rcx
            \\jnz 1b
            ::: .{ .rcx = true, .cc = true, .memory = true }),
        .aarch64 => asm volatile (
            \\sub x9, sp, #512
            \\1: stp xzr, xzr, [x9], #16
            \\cmp sp, x9
            \\b.ne 1b
            ::: .{ .x9 = true, .nzcv = true, .memory = true }),
        else => {},
    }
}

/// Writes zeros on the native stack below the caller after a collection in
/// it. The collector reads the old words of the stack, and its own frames
/// then hold copies of them. The next frames of the script go there, and the
/// next look found such a copy in a slot that they did not set, so a list
/// that was gone counted again (ztcl#2695).
pub inline fn scrubCollect(it: *Interp) void {
    if (comptime @import("builtin").cpu.arch.isWasm()) return;
    if (it.native_base -| @frameAddress() + scrub_bytes < it.max_native) scrubStack();
}

pub noinline fn scrubStack() void {
    var buf: [scrub_bytes]u8 = undefined;
    @memset(@as(*volatile [scrub_bytes]u8, &buf), 0);
}

/// `scrubStack` for only the last `len` bytes, the ones next to the caller.
noinline fn scrubPart(len: usize) void {
    var buf: [scrub_bytes]u8 = undefined;
    @memset(@as([*]volatile u8, &buf)[scrub_bytes - len .. scrub_bytes], 0);
}

pub noinline fn memPointBody(it: *Interp, vm_point: bool) Error!void {
    @branchHint(.cold);
    const heap_mod = @import("../heap.zig");
    const h = it.heap;
    scrubMark(it);
    var root = it;
    while (root.parent) |p| root = p;
    if (it.meter != null) @import("../meter.zig").sync(it);
    if (root != it and root.meter != null) @import("../meter.zig").sync(root);
    if (comptime thread_mod.supported) {
        if (root.worker) |w| try thread_mod.safePoint(it, w);
    }
    if (it.cancel_flags.load(.acquire) != 0) try it.cancelPoint();
    const hroot = it.heapRoot();
    const c = &hroot.counter;
    const stress = h.stress != 0;
    // Garbage counts to no limit, so a limit collects in the stress mode too.
    const want = it.counter.used > it.mem_limit or @import("../interplimit.zig").memOver(it) or
        if (stress) (!gc.precise or vm_point) and h.stressDue() else c.used >= c.gc_at;
    var next = c.used +| (1 << 20);
    var collected = false;
    if (want) {
        it.gc.vm_point = vm_point;
        defer it.gc.vm_point = false;
        h.roots_ctx = it;
        if (gc.allowed(it)) {
            heap_mod.collect(h);
            collected = h.mark_ok;
            // The threshold counts the live bytes of the heap, and the
            // counter all memory of the interpreter: the room before
            // the next collection is the threshold less the live
            // bytes. A counter above the threshold with memory out of
            // the heap would else collect again after 1 MiB (#2518).
            if (collected) next = c.used +| @max(h.threshold -| h.live_bytes, 1 << 20);
            if (collected and c.used <= hroot.mem_limit) c.over_start = false;
            if (collected) @import("../interplimit.zig").strayBytes(it);
            scrubCollect(it);
        }
    }
    // A precise build that waits for a clean safe point keeps `trip`
    // high, so the next clean point of `vm.exec` collects.
    const waiting = gc.precise and !collected and hroot.gc.on and it.gc.scope != 0;
    if (stress) c.rearm(0) else if (!waiting) c.rearm(next);
    // A child with a heap of its own past only its limit of `interp limit
    // memory` waits for a clean point, which collects first: its count
    // then has no garbage, so it stops at the same step in each run
    // (ztcl#2569). The hard cap still holds in between.
    if (waiting and it.parent != null and it.isRoot() and !it.overLimit()) return;
    try it.memCheck();
}

/// Fails when `it` is over its memory limit. A limit of `interp limit
/// memory` runs its callback first, which can raise the limit.
pub fn memCheck(it: *Interp) Error!void {
    const lim = @import("../interplimit.zig");
    if (!it.overLimit() and !lim.memOver(it)) return;
    if (try lim.memRaised(it)) return;
    return it.memError();
}

/// The message of the error of the memory limit. The error gives this
/// address, so a host can tell it from an error with the same text.
pub const mem_message: []const u8 = "the script used too much memory";

/// The error at the memory limit. Its message is static, so the
/// error needs no allocation. The trace has only the message.
pub fn memError(it: *Interp) Error {
    var root = it;
    while (root.parent) |p| root = p;
    const in_thread = if (root.worker) |w| !w.is_main else false;
    // The hard cap of a child refused a request, or the check found it over.
    if (it.heap.capped != null or (!it.overLimit() and @import("../interplimit.zig").memOver(it))) {
        it.result = .{ .str = "memory limit exceeded" };
        it.err.code = .{ .str = "TCL LIMIT MEMORY" };
        it.err.active = false;
        return error.TclError;
    }
    it.result = .{ .str = if (in_thread) "the thread used too much memory: its limit is -memory of thread::create, or --thread-mem" else mem_message };
    it.err.code = .{ .str = "NONE" };
    it.err.active = false;
    return error.TclError;
}

/// Precise builds: records a call from `vm.exec`. A proc continues
/// the clean chain. A native command continues it only when
/// `cmds.isBodyCommand` lists it.
pub inline fn markDirect(it: *Interp, command: *const Command, words: [*]const Value) void {
    if (!gc.isClean(it)) return;
    switch (command.impl) {
        .proc => it.gc.token = true,
        .native => |f| if (cmds.isBodyCommand(f)) {
            it.gc.direct = @intFromPtr(words);
        },
    }
}

/// Precise builds: ends the record of `markDirect`.
pub inline fn clearDirect(it: *Interp) void {
    it.gc.token = false;
    it.gc.direct = 0;
}

/// True once for the direct call with the words `argv`. The caller
/// then pins each value that only its frame holds.
pub fn takeDirect(it: *Interp, argv: []const Value) bool {
    if (!gc.precise or argv.len == 0) return false;
    if (it.gc.direct != @intFromPtr(argv.ptr) or !gc.isClean(it)) return false;
    it.gc.direct = 0;
    return true;
}

/// Runs the body script of a command. In a direct call of a precise
/// build, the body stays in the clean chain. `keep` has each address
/// that only the frame of the command holds across the body.
pub fn evalBody(it: *Interp, s: *Script, argv: []const Value, keep: []const usize) Error!Value {
    if (!it.takeDirect(argv)) return it.evalScript(s);
    const mark = it.gc.pins.items.len;
    defer {
        it.gc.pins.items.len = mark;
        it.gc.token = false;
    }
    try it.gc.pins.append(it.heap.backing, @intFromPtr(argv.ptr));
    try it.gc.pins.appendSlice(it.heap.backing, keep);
    // Bytecode has a safe point at each command. The first run of a body in a
    // child stays on the general path, as in a native build: it counts the
    // bodies in bodies for "too many nested compilations", and it keeps the
    // chain clean too (`evalScriptAs`).
    if (it.parent == null) s.runs = @max(s.runs, 1);
    it.gc.token = true;
    return it.evalScript(s);
}

/// True when the bytecode drops the result of this call. Clears the
/// hint.
pub fn takeDropped(it: *Interp, argv: []const Value) bool {
    const hit = it.drop_argv == @intFromPtr(argv.ptr);
    it.drop_argv = 0;
    return hit;
}

/// Prepares a proc call from a body command, as `evalBody` does.
/// Returns the mark for `endProcBody`, or null.
pub fn beginProcBody(it: *Interp, argv: []const Value, keep: []const usize) Allocator.Error!?usize {
    if (!it.takeDirect(argv)) return null;
    const mark = it.gc.pins.items.len;
    try it.gc.pins.append(it.heap.backing, @intFromPtr(argv.ptr));
    try it.gc.pins.appendSlice(it.heap.backing, keep);
    it.gc.token = true;
    return mark;
}

pub fn endProcBody(it: *Interp, mark: ?usize) void {
    const m = mark orelse return;
    it.gc.pins.items.len = m;
    it.gc.token = false;
}

/// Precise builds: a direct call of a command that runs a body many
/// times, such as a loop, stays in the clean chain for each run of
/// the body (ztcl#1310). With no clean chain, a collection waits for
/// the end of the loop. `keep` has each address that only the frame
/// of the command holds across the runs. Returns the mark for
/// `endBodies`, or null for a call that is not direct.
pub fn beginBodies(it: *Interp, argv: []const Value, keep: []const usize) Allocator.Error!?usize {
    if (!it.takeDirect(argv)) return null;
    const mark = it.gc.pins.items.len;
    try it.gc.pins.append(it.heap.backing, @intFromPtr(argv.ptr));
    try it.gc.pins.appendSlice(it.heap.backing, keep);
    return mark;
}

/// Replaces address `i` of the `keep` of `beginBodies`, for a block
/// that moves between the runs, as the list of the results of `lmap`.
pub fn moveKept(it: *Interp, mark: ?usize, i: usize, addr: usize) void {
    const m = mark orelse return;
    it.gc.pins.items[m + 1 + i] = addr;
}

/// Runs one body of a command of `beginBodies`. The result is valid
/// until the next safe point.
pub fn runBody(it: *Interp, mark: ?usize, s: *Script, drop: bool) Error!Value {
    if (mark == null) return if (drop) blk: {
        try it.evalDropped(s);
        break :blk Value.empty;
    } else it.evalScript(s);
    defer it.gc.token = false;
    s.runs = @max(s.runs, 1);
    it.gc.token = true;
    if (drop) {
        try it.evalDropped(s);
        return Value.empty;
    }
    return it.evalScript(s);
}

pub fn endBodies(it: *Interp, mark: ?usize) void {
    it.endProcBody(mark);
}

/// The limit check of each safe point outside `vm.exec`.
pub inline fn checkMem(it: *Interp) Error!void {
    if (it.counter.trip >= it.mem_limit) try it.memPoint(false);
}

/// Keeps `v` and each block that it reaches until `release(v)`. A
/// value from `eval` is valid until the next call into the
/// interpreter. `hold` keeps it longer.
pub fn hold(it: *Interp, v: Value) Allocator.Error!void {
    try it.held.hold(it.heap.backing, v);
}

/// Ends one `hold` of `v`.
pub fn release(it: *Interp, v: Value) void {
    it.held.release(v);
}

/// Adds a range of embedder memory that can hold values. Each
/// aligned word of the range is a possible pointer.
pub fn addRoot(it: *Interp, bytes: []const u8) Allocator.Error!void {
    try it.gc.roots.append(it.heap.backing, bytes);
}

/// Ends `addRoot` for the same range.
pub fn removeRoot(it: *Interp, bytes: []const u8) void {
    for (it.gc.roots.items, 0..) |r, i| {
        if (r.ptr == bytes.ptr and r.len == bytes.len) {
            _ = it.gc.roots.swapRemove(i);
            return;
        }
    }
}

/// Frees the tables of the caches that key a value by its address,
/// and empties the text cache.
pub fn freeCaches(it: *Interp) void {
    it.caches.script.deinit(it.heap.backing);
    it.caches.expr.deinit(it.heap.backing);
    it.caches.lambda.deinit(it.heap.backing);
    it.cmd_values.deinit(it.heap.backing);
    it.cmd_values = .empty;
    it.caches.script = .empty;
    it.caches.expr = .empty;
    it.caches.lambda = .empty;
    if (it.caches.fixed) |f| {
        f.text = @splat(.{});
        f.text_hand = 0;
        f.text_used = 0;
    }
}

/// The caches of fixed size, made at the first use from the allocator
/// of the record of the interp.
pub fn fixedCaches(it: *Interp) Allocator.Error!*@import("state.zig").Caches.Fixed {
    if (it.caches.fixed) |f| return f;
    const f = try it.counter.child.create(@import("state.zig").Caches.Fixed);
    f.* = .{};
    it.caches.fixed = f;
    return f;
}

/// The cache of parsed lists of `it`, made at its first use from the
/// allocator of the record of the interp.
pub fn listCache(it: *Interp) Allocator.Error!*@import("state.zig").ListCache {
    if (it.caches.list) |c| return c;
    const c = try it.counter.child.create(@import("state.zig").ListCache);
    c.* = .{};
    it.caches.list = c;
    return c;
}

/// Frees the caches of fixed size.
pub fn dropFixedCaches(it: *Interp) void {
    if (it.caches.list) |c| it.counter.child.destroy(c);
    it.caches.list = null;
    const f = it.caches.fixed orelse return;
    it.caches.fixed = null;
    it.counter.child.destroy(f);
}

/// True when this interpreter owns its heap.
pub fn isRoot(it: *const Interp) bool {
    return if (it.own_heap) |h| it.heap == h else false;
}

/// The interpreter that owns the heap of `it`: the nearest ancestor,
/// or `it`, whose `own_heap` is the heap of `it`. A child with an own
/// heap is its own heap root; a child on the shared heap climbs to
/// the interpreter that made the heap.
pub fn heapRoot(it: *const Interp) *Interp {
    var r = it;
    while (!r.isRoot()) r = r.parent orelse break;
    return @constCast(r);
}

/// Tells the heap how to find the roots of a collection.
pub fn setRoots(it: *Interp) void {
    const h = it.own_heap.?;
    h.roots_ctx = it;
    h.roots_fn = gc.markRoots;
}

/// Frees the memory of past evaluations and keeps the commands, the
/// procs, the namespaces, and the point programs. Call it between
/// evaluations. Each value in `roots` stays valid at a new address.
/// All other values from before the call are invalid after it.
pub fn compact(it: *Interp, roots: []Value, opts: @import("../compact.zig").Options) @import("../compact.zig").Error!void {
    return @import("../compact.zig").run(it, roots, opts);
}

/// The bytes that the arena holds now.
pub fn memUsed(it: *const Interp) usize {
    return it.counter.used;
}

/// Cancels the script that runs in `it`, from any thread. The script
/// gets an error at its next check point: "eval canceled" with the
/// error code `TCL CANCEL ICANCEL`, or with `unwind` "eval unwound"
/// with `TCL CANCEL IUNWIND`, which `catch` does not stop. `text` replaces
/// the message. A script that waits in the event loop of a thread
/// wakes.
///
/// The interpreters below `it` that run now get the same cancel, as in
/// Tcl (Tcl_CancelEval, TclSetChildCancelFlags): else a script goes on
/// in a child after the cancel of its parent.
pub fn cancelEval(it: *Interp, unwind: bool, text: ?[]const u8) Allocator.Error!void {
    const bits = cancel_bits.cancel | (if (unwind) cancel_bits.unwind else 0);
    const root = rootOf(it);
    {
        spin(&root.run_lock);
        defer root.run_lock.unlock();
        raise(it, bits, text);
        var next = root.running;
        while (next) |x| : (next = x.run_next) {
            // The words of the caller are for `it` only, as in Tcl.
            if (x != it and isBelow(x, it)) raise(x, bits | cancel_bits.inherited, null);
        }
    }
    if (comptime thread_mod.supported) {
        if (root.worker) |w| thread_mod.wakeWorker(w);
    }
}

/// `interp cancel` of `it`: an idle interpreter below gives the error at its
/// next script, as in Tcl (TclSetChildCancelFlags). An `interp eval` in one
/// above drops these cancels (`dropIdleBelow`). Only the thread of `it` may
/// call it, as it reads the tables of the children.
pub fn cancelIdleBelow(it: *Interp, unwind: bool) void {
    var up: ?*Interp = it;
    while (up) |p| : (up = p.parent) p.kids_canceled = true;
    raiseIdle(it, cancel_bits.cancel | cancel_bits.inherited | (if (unwind) cancel_bits.unwind else 0));
}

fn raiseIdle(it: *Interp, bits: u32) void {
    var kids = it.children.valueIterator();
    while (kids.next()) |c| {
        const x = c.*.it;
        if (x.active == 0) raise(x, bits, null);
        x.kids_canceled = true;
        raiseIdle(x, bits);
    }
}

/// An `interp eval` in `it` starts: the cancels that wait in the idle
/// interpreters below it go, as in Tcl (tclInterp.c, ChildEval).
pub fn dropIdleBelow(it: *Interp) void {
    if (!it.kids_canceled) return;
    it.kids_canceled = false;
    var kids = it.children.valueIterator();
    while (kids.next()) |c| {
        const x = c.*.it;
        if (x.active == 0) {
            var buf: [cancel_max]u8 = undefined;
            _ = x.takeCancel(&buf);
        }
        dropIdleBelow(x);
    }
}

/// The unwind of an `interp cancel -unwind` that waits in an idle
/// interpreter. It stops the next script before its first command, and it
/// stays, so each later script gets it too, as in Tcl: only the end of a
/// script that ran takes it away.
pub const IdleUnwind = struct {
    on: bool = false,
    len: ?u16 = null,
    buf: [cancel_max]u8 = undefined,

    /// Before the call into `it`.
    pub fn of(u: *IdleUnwind, it: *Interp) void {
        if (it.cancel_flags.load(.acquire) == 0 or it.active != 0 or it.doomed) return;
        spin(&it.cancel_lock);
        defer it.cancel_lock.unlock();
        const b = cancel_bits;
        const bits = it.cancel_flags.load(.acquire) & (b.cancel | b.unwind | b.inherited | b.passed);
        if (bits != b.cancel | b.unwind) return;
        u.on = true;
        const len = it.cancel_len orelse return;
        u.len = @intCast(len);
        @memcpy(u.buf[0..len], it.cancel_buf[0..len]);
    }

    /// After it.
    pub fn back(u: *const IdleUnwind, it: *Interp) void {
        if (!u.on or it.doomed or it.cancel_flags.load(.acquire) & cancel_bits.cancel != 0) return;
        raise(it, cancel_bits.cancel | cancel_bits.unwind, if (u.len) |n| u.buf[0..n] else null);
    }
};

/// An error of a child comes to `it`. A cancel that waits here too ends with
/// it, as in Tcl: one cancel gives one error, and a `catch` around the call
/// takes it. An unwind goes on here, and gives the words of its caller.
pub fn cancelWithError(it: *Interp) Error!void {
    const bits = it.cancel_flags.load(.acquire);
    if (bits & cancel_bits.cancel == 0) return;
    if (bits & cancel_bits.unwind != 0) {
        if (it.cancel_len != null and !it.doomed) return cancelAfterCall(it);
        it.cancel_unwinding = true;
    }
    var buf: [cancel_max]u8 = undefined;
    // A stop of the thread still waits for its safe point.
    if (it.takeCancel(&buf).bits & cancel_bits.poke != 0) raise(it, cancel_bits.poke, null);
}

/// Stops the script of `it` that waits for a call into `it` that ended with
/// an unwind, or in which `it` was deleted.
pub fn unwindOuter(it: *Interp) void {
    if (!it.doomed and !it.cancel_unwinding) return;
    const words: ?[]const u8 = if (it.doomed) Interp.deleted_text else if (it.unwind_len) |n| it.cancel_buf[0..n] else null;
    raise(it, cancel_bits.cancel | cancel_bits.unwind | cancel_bits.passed, words);
}

/// Cancels only the script of `it` itself with an unwind, on the thread
/// of `it`. A deleted interpreter stops so: the script of a child of it
/// goes on until the child is deleted too, as in Tcl.
pub fn cancelSelf(it: *Interp, text: []const u8) void {
    raise(it, cancel_bits.cancel | cancel_bits.unwind, text);
}

/// Sends each interpreter of the tree of `root` that runs a call to its
/// next safe point, from any thread. `thread.stopWorker` calls it: the
/// zero in `mem_limit` of the root reaches no script of a child.
pub fn pokeRunning(root: *Interp) void {
    spin(&root.run_lock);
    defer root.run_lock.unlock();
    var next = root.running;
    while (next) |x| : (next = x.run_next) if (x != root) raise(x, cancel_bits.poke, null);
}

/// Puts `to` in the list of its root before it runs a call. A cancel of
/// an interpreter above it that came before is its cancel too. False
/// when `to` is in the list already.
pub fn startRun(to: *Interp) bool {
    if (to.run_listed) return false;
    const root = rootOf(to);
    spin(&root.run_lock);
    defer root.run_lock.unlock();
    to.run_listed = true;
    to.run_next = root.running;
    root.running = to;
    var up = to.parent;
    while (up) |p| : (up = p.parent) {
        // The cancel of an idle interpreter waits for its own next script.
        if (p.active == 0 and p.parent != null) continue;
        // The end of a deleted one is only its own (`cancelSelf`).
        if (p.doomed) continue;
        const bits = p.cancel_flags.load(.acquire) & (cancel_bits.cancel | cancel_bits.unwind);
        if (bits == 0) continue;
        raise(to, bits | cancel_bits.inherited, null);
        break;
    }
    if (comptime thread_mod.supported) {
        if (to != root) if (root.worker) |w| if (thread_mod.stopPending(w)) raise(to, cancel_bits.poke, null);
    }
    return true;
}

/// Takes `to` out of the list after its call. A cancel that came from
/// above, or that a child gave already, ends with the call.
pub fn endRun(to: *Interp) void {
    const root = rootOf(to);
    {
        spin(&root.run_lock);
        defer root.run_lock.unlock();
        var at = &root.running;
        while (at.*) |x| : (at = &x.run_next) if (x == to) {
            at.* = to.run_next;
            break;
        };
        to.run_next = null;
        to.run_listed = false;
    }
    // A root runs further below this call.
    if (to.parent == null or to.active != 0) return;
    to.cancel_unwinding = false;
    dropCancel(to);
}

/// Drops a cancel that is no cancel of the next script of `it`.
pub fn dropCancel(it: *Interp) void {
    const b = cancel_bits;
    if (it.cancel_flags.load(.acquire) & (b.poke | b.inherited | b.passed) == 0) return;
    var buf: [cancel_max]u8 = undefined;
    _ = it.takeCancel(&buf);
}

/// The memory limit of `it` with no regard to a cancel or a stop, which
/// hold `mem_limit` at zero until the next check point.
pub fn realMemLimit(it: *Interp) usize {
    spin(&it.cancel_lock);
    defer it.cancel_lock.unlock();
    if (it.cancel_flags.load(.acquire) != 0) return it.cancel_mem;
    if (comptime thread_mod.supported) return thread_mod.limitOf(it);
    return it.mem_limit;
}

/// Sets the memory limit of `it`. A pending cancel or stop stays.
///
/// The order of the locks is: the one of the worker, `run_lock`, and
/// `cancel_lock`. `thread.stopWorker` takes all three.
pub fn setMemLimit(it: *Interp, bytes: usize) void {
    const held = if (comptime thread_mod.supported) thread_mod.lockLimit(it) else false;
    defer if (comptime thread_mod.supported) thread_mod.unlockLimit(it);
    spin(&it.cancel_lock);
    defer it.cancel_lock.unlock();
    const at = if (it.cancel_flags.load(.acquire) != 0) &it.cancel_mem else &it.mem_limit;
    @atomicStore(usize, at, if (held and at == &it.mem_limit) 0 else bytes, .release);
}

/// Sets the bits of a cancel in `it`, from any thread.
fn raise(it: *Interp, bits: u32, text: ?[]const u8) void {
    spin(&it.cancel_lock);
    defer it.cancel_lock.unlock();
    if (bits & cancel_bits.cancel != 0) {
        if (text) |t| {
            const n = @min(t.len, cancel_max);
            @memmove(it.cancel_buf[0..n], t[0..n]);
            it.cancel_len = @intCast(n);
        } else it.cancel_len = null;
    }
    // `cancel_mem` gets its value before the flags, so a reader that
    // sees the flags in `fits` sees the limit.
    const first = it.cancel_flags.load(.acquire) == 0;
    if (first) @atomicStore(usize, &it.cancel_mem, @atomicLoad(usize, &it.mem_limit, .acquire), .release);
    _ = it.cancel_flags.fetchOr(bits, .acq_rel);
    if (first) @atomicStore(usize, &it.mem_limit, 0, .release);
}

fn spin(m: *std.atomic.Mutex) void {
    while (!m.tryLock()) std.atomic.spinLoopHint();
}

fn rootOf(it: *Interp) *Interp {
    var root = it;
    while (root.parent) |p| root = p;
    return root;
}

fn isBelow(x: *const Interp, top: *const Interp) bool {
    var up = x.parent;
    while (up) |p| : (up = p.parent) if (p == top) return true;
    return false;
}

/// Takes a pending cancel, and gives back `mem_limit`. Gives the bits.
/// The message goes to `buf`.
pub fn takeCancel(it: *Interp, buf: *[cancel_max]u8) struct { bits: u32, text: ?[]const u8 } {
    while (!it.cancel_lock.tryLock()) {}
    defer it.cancel_lock.unlock();
    const bits = it.cancel_flags.swap(0, .acq_rel);
    if (bits != 0) @atomicStore(usize, &it.mem_limit, it.cancel_mem, .release);
    if (bits & cancel_bits.unwind != 0) it.unwind_len = null;
    const len = it.cancel_len orelse return .{ .bits = bits, .text = null };
    it.cancel_len = null;
    if (bits & cancel_bits.unwind != 0) it.unwind_len = len;
    @memcpy(buf[0..len], it.cancel_buf[0..len]);
    return .{ .bits = bits, .text = buf[0..len] };
}

/// The error of a pending cancel, at a check point.
pub fn cancelPoint(it: *Interp) Error!void {
    var buf: [cancel_max]u8 = undefined;
    const c = it.takeCancel(&buf);
    if (c.bits & cancel_bits.cancel != 0) return cancelError(it, c.bits, c.text);
}

/// The end of a call from `it` into another interpreter: gives the error of
/// a cancel of `it`. A stop of the thread still waits for its safe point.
pub fn cancelAfterCall(it: *Interp) Error!void {
    if (it.cancel_flags.load(.acquire) & cancel_bits.cancel == 0) return;
    var buf: [cancel_max]u8 = undefined;
    const c = it.takeCancel(&buf);
    if (c.bits & cancel_bits.poke != 0) raise(it, cancel_bits.poke, null);
    return cancelError(it, c.bits, c.text);
}

fn cancelError(it: *Interp, bits: u32, text: ?[]const u8) Error {
    const unwind = bits & cancel_bits.unwind != 0;
    const msg: []const u8 = text orelse if (unwind) "eval unwound" else "eval canceled";
    if (unwind) it.cancel_unwinding = true;
    // A deleted interpreter gives the error code of Tcl.
    if (it.doomed) {
        var code: std.ArrayList(u8) = .empty;
        try code.appendSlice(it.alloc(), "TCL IDELETE ");
        try value.appendElement(it.alloc(), &code, msg, false);
        return it.failCode(code.items, "{s}", .{msg});
    }
    // The error code of Tcl 8.6 has the message as its last word.
    var code: std.ArrayList(u8) = .empty;
    try code.appendSlice(it.alloc(), if (unwind) "TCL CANCEL IUNWIND " else "TCL CANCEL ICANCEL ");
    try value.appendElement(it.alloc(), &code, msg, false);
    return it.failCode(code.items, "{s}", .{msg});
}

/// True when the error that unwinds is one that a script cannot
/// catch: the end of the compute limit or of the memory, or an
/// unwind of a cancel.
pub fn uncatchable(it: *Interp) bool {
    // A count above 0 has units again: a failed limit is over.
    if (it.compute_limit > 0) it.limit_failed = false;
    if (it.limit_failed or it.overLimit() or it.cancel_unwinding) return true;
    // The unwind of a child goes through each `catch` of `it` too.
    const both = cancel_bits.unwind | cancel_bits.passed;
    return it.cancel_flags.load(.acquire) & both == both;
}

/// True when the error at the top of an eval of the embedder is the end of
/// the compute limit, of the memory, or of a limit of the embedder on the
/// interpreter. A limit that ended in a child leaves no units here.
pub fn stoppedByLimit(it: *Interp) bool {
    if (it.compute_limit == 0 and (it.lim_hold == 0 or it.limit_failed)) return true;
    return it.overLimit() or @import("../interplimit.zig").selfOut(it) != 0;
}

/// `compute_limit` is zero: the end of the compute limit, or the floor
/// of an `interp limit`. Gives back with units to spend, or fails.
pub fn limitOut(it: *Interp) Error!void {
    @branchHint(.cold);
    if (it.lim_hold == 0) {
        it.limit_failed = true;
        return it.fail("compute limit reached", .{});
    }
    @import("../interplimit.zig").reached(it) catch |e| {
        it.limit_failed = true;
        return e;
    };
    it.limit_failed = false;
}

/// Spends `cost` units at once, for work on large data.
pub fn spendUnits(it: *Interp, cost: u64) Error!void {
    var left = cost;
    while (left > it.compute_limit) {
        left -= it.compute_limit;
        it.compute_limit = 0;
        try it.limitOut();
    }
    it.compute_limit -= left;
}

/// The error of a charge that the units left did not cover.
pub fn limitFail(it: *Interp) Error {
    @branchHint(.cold);
    it.limit_failed = true;
    if (it.lim_hold == 0) return it.fail("compute limit reached", .{});
    return @import("../interplimit.zig").failNow(it);
}

/// The check of `Tcl_Canceled`: 0 with no cancel, 1 for a cancel, and
/// 2 for an unwind. With `unwind_only`, a cancel with no unwind gives
/// 0. A pending cancel that it gives is taken, as at a check point.
/// `it.result` and `it.err.code` get the message and the code.
pub fn takeCanceled(it: *Interp, unwind_only: bool) Error!u2 {
    if (it.cancel_unwinding) {
        _ = it.failCode("TCL CANCEL IUNWIND {eval unwound}", "eval unwound", .{}) catch {};
        return 2;
    }
    const bits = it.cancel_flags.load(.acquire);
    if (bits == 0 or (unwind_only and bits & cancel_bits.unwind == 0)) return 0;
    it.cancelPoint() catch |e| {
        if (e != error.TclError) return e;
        return if (it.cancel_unwinding) 2 else 1;
    };
    return 0;
}

/// True above the memory limit, or after the counter refused a
/// request above the hard cap. In a top-level eval that started
/// above the limit, only the hard cap applies.
pub fn overLimit(it: *const Interp) bool {
    if (it.counter.refused) return true;
    if (it.counter.used <= it.mem_limit or it.counter.over_start) return false;
    if (it.cancel_flags.load(.acquire) != 0) return it.counter.used > @atomicLoad(usize, &it.cancel_mem, .acquire);
    // A stop of a thread stores zero in `mem_limit` for a moment.
    if (comptime thread_mod.supported) return thread_mod.overLimit(it);
    return true;
}
