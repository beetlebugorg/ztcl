//! `coroutine`, `yield`, `yieldto`, and `tailcall`.
//!
//! The evaluator is recursive, so a coroutine has its own native stack.
//! A small assembly routine saves the callee-saved registers on one
//! stack and restores them from another. Each coroutine also has its
//! own word stack, frame chain, and nesting counts. The resumer swaps
//! these fields of the interpreter around each switch.
//!
//! A native stack has a fixed size. `max_native` is half of it while a
//! coroutine runs, so the parser and `expr` have room below the check.
//! The stacks come from the arena, so the memory limit counts them.
//!
//! The switch exists for x86-64 Linux, arm64 macOS, and x86-64 Windows.
//! On other targets, including WebAssembly, `coroutine` gives an error.
//!
//! On Windows, the thread block names the bounds of the current stack,
//! and the stack probe `__chkstk` reads them. The switch saves and
//! restores these three fields with the registers. No SEH unwinding
//! crosses a switch.
//!
//! `tailcall` stores the command in its frame and ends the proc with a
//! plain return. The pop of the frame hands the command to the proc call. It
//! runs the command after the frame is gone, in a loop, so a chain
//! of tail calls uses no native stack.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const interp = @import("interp/interp.zig");
const cmds = @import("cmds.zig");
const value = @import("value.zig");
const Value = value.Value;
const Interp = interp.Interp;
const Cmd = interp.Cmd;
const Error = interp.Error;

const on_arm = builtin.cpu.arch == .aarch64 and (builtin.os.tag == .macos or builtin.os.tag == .linux);
const on_x86 = builtin.cpu.arch == .x86_64 and builtin.os.tag == .linux;
const on_win = builtin.cpu.arch == .x86_64 and builtin.os.tag == .windows;
pub const supported = on_arm or on_x86 or on_win;

const stack_size: usize = if (builtin.mode == .debug) 16 << 20 else 1 << 20;

/// The count of stacks that the pool keeps for new coroutines.
const pool_stacks = 4;

/// True when the mark reads only the live part of the stack of a
/// coroutine (`liveFrom`). A precise build scans no native stack, and
/// keeps the way of before: the mark reads the whole block, and a stack
/// goes into the pool cleared.
const narrow = @import("gc.zig").native_scan;

/// Tells the mark that the words of `stack` are live from the address
/// `lo` to its top (`heap.zig`, `markIn`). The first word of the block
/// holds `lo`. It is the far end of the stack, and no frame reaches it:
/// the limit of the native depth is half of the stack.
///
/// - A suspended coroutine: its saved stack pointer. The switch pushed the
///   registers above it, and nothing below it is live.
/// - A running coroutine: the top, so the mark reads nothing of the
///   block. The collector scans the running stack and the stack of each
///   resumer itself, from the stack pointer (`gc.zig`).
/// - An ended coroutine and a stack of the pool: the top. Its old words
///   are dead, and the mark does not read them, so no clear is needed.
fn liveFrom(stack: []u8, lo: usize) void {
    if (stack.len < @sizeOf(usize)) return;
    // A precise build keeps a 0, which reads the whole block.
    @as(*usize, @ptrCast(@alignCast(stack.ptr))).* = if (narrow) lo else 0;
}

fn topOf(stack: []const u8) usize {
    return @intFromPtr(stack.ptr) + stack.len;
}

pub const Saved = struct {
    frame: *interp.Frame,
    ns: []const u8,
    chunks: std.ArrayList([]Value) = .empty,
    chunk: usize = 0,
    top: usize = 0,
    nest: u32 = 1,
    native_base: usize,
    max_native: usize,
    word_chunk: usize = 1024,
    /// The levels of `info frame` of the coroutine. While it runs, the
    /// levels of the resumer.
    levels: ?*interp.Level = null,
    /// The calls of methods of the coroutine (`it.oo_calls`). While it
    /// runs, the calls of the resumer.
    oo_calls: std.ArrayList(*anyopaque) = .empty,
    /// The held call of the coroutine (`it.traces.keep`), swapped in the
    /// same way.
    keep: usize = 0,
};

pub const Coro = struct {
    name: []const u8,
    /// The command of the coroutine. A `rename` changes its name, so
    /// `info coroutine` and the end of the coroutine read the name here
    /// (ztcl#2405).
    cmd: ?*interp.Command = null,
    stack: []u8,
    sp: usize = 0,
    caller_sp: usize = 0,
    saved: Saved,
    /// The depth of the frames of the coroutine.
    depth: u32 = 0,
    /// The levels of `Interp.lev` of the coroutine: a suspended
    /// coroutine adds no level to its resumer.
    lev: u32 = 0,
    /// The depth of the resumer during a run: the frames of the
    /// coroutine count from it, and each resume can have its own.
    base: u32 = 0,
    words: []const Value,
    /// A value that goes in or out at a switch.
    transfer: Value = Value.empty,
    /// The end of the body.
    failure: ?Error = null,
    done: bool = false,
    running: bool = false,
    killing: bool = false,
    deleted: bool = false,
    /// The command that `yieldto` runs in the resumer.
    yield_words: ?[]const Value = null,
    /// True when the next resume takes any count of arguments.
    many_args: bool = false,
    /// The count of native commands that run a script on the stack of
    /// the coroutine and cannot be left, such as the compare command of
    /// `lsort`. `yield` in one of them is an error, as in Tcl.
    held: u32 = 0,
    /// `Interp.spaces.deletes` at the start.
    deletes_at_start: u64 = 0,
    /// The command that suspended the coroutine: `yield` or `yieldto`.
    suspended_by: []const u8 = "yield",
    /// The commands of `coroinject`, last first. Each runs at the next
    /// resume, with the name of the suspending command and the value of
    /// the resume after its words, and its result is the next value.
    injected: std.ArrayList([]const Value) = .empty,
    /// The commands of `tcl::unsupported::inject`, last first. Each runs
    /// at the next resume, with its own words only.
    plain_injected: std.ArrayList([]const Value) = .empty,
    /// The command of `coroprobe` while it runs in the suspended
    /// coroutine, and its outcome.
    probe: ?[]const Value = null,
    probe_out: Value = Value.empty,
    probe_err: ?Error = null,
    prev: ?*Coro = null,
    /// The next one and the one before in `Interp.coro_live`.
    next_live: ?*Coro = null,
    prev_live: ?*Coro = null,
    /// The entries that the frames of the coroutine have in
    /// `Interp.coro_spaces` while it waits.
    held_spaces: std.ArrayList(u64) = .empty,
    /// The index in `Interp.coro_new`, or null.
    uncounted_at: ?usize = null,
    /// True when an ended namespace waits for the frames of this coroutine
    /// (`ns.runs`).
    holds_ended: bool = false,
    /// The command that made or resumed the coroutine last, for `info
    /// frame`.
    site: ?*const Cmd = null,
    it: *Interp,
};

// `ztcl_coro_swap(from, to)` saves the registers, stores the stack
// pointer in `from.*`, and continues on the stack `to`. On a new stack,
// `ztcl_coro_start` calls the function in `rbp` with the value in `rbx`
// on x86-64, and the function in `x20` with the value in `x19` on arm64.
// Both are exported, so the compiler cannot inline them. The arm64 frame
// is 160 bytes, so the stack pointer stays 16-byte aligned. It holds x19
// to x28, x29, x30, and d8 to d15: the callee-saved registers of AAPCS64
// on Linux and on macOS. The routines do not touch x18, which macOS
// reserves.
//
// The Microsoft x64 frame is 248 bytes under the return address, so the
// stack pointer is 16-byte aligned for `movaps`. It holds xmm6 to xmm15
// at 0, then rbx, rbp, rdi, rsi, and r12 to r15 at 160, then StackBase,
// StackLimit, and DeallocationStack of the thread block at 224. The
// arguments are in rcx and rdx. On a new stack, `ztcl_coro_start` calls
// the function in `rbp` with the value in `rbx`, with 32 bytes of shadow
// space. The shadow space and `rbp` are 0 at the call: `ztcl_coro_start`
// has no unwind data, so a stack walk takes the first word of the shadow
// space as its return address, and a walk ends there.
fn swapAsm() callconv(.naked) void {
    if (on_arm) asm volatile (
        \\ sub sp, sp, #160
        \\ stp x19, x20, [sp, #0]
        \\ stp x21, x22, [sp, #16]
        \\ stp x23, x24, [sp, #32]
        \\ stp x25, x26, [sp, #48]
        \\ stp x27, x28, [sp, #64]
        \\ stp x29, x30, [sp, #80]
        \\ stp d8, d9, [sp, #96]
        \\ stp d10, d11, [sp, #112]
        \\ stp d12, d13, [sp, #128]
        \\ stp d14, d15, [sp, #144]
        \\ mov x9, sp
        \\ str x9, [x0]
        \\ mov sp, x1
        \\ ldp x19, x20, [sp, #0]
        \\ ldp x21, x22, [sp, #16]
        \\ ldp x23, x24, [sp, #32]
        \\ ldp x25, x26, [sp, #48]
        \\ ldp x27, x28, [sp, #64]
        \\ ldp x29, x30, [sp, #80]
        \\ ldp d8, d9, [sp, #96]
        \\ ldp d10, d11, [sp, #112]
        \\ ldp d12, d13, [sp, #128]
        \\ ldp d14, d15, [sp, #144]
        \\ add sp, sp, #160
        \\ ret
    ) else if (on_win) asm volatile (
        \\ subq $248, %%rsp
        \\ movaps %%xmm6, 0(%%rsp)
        \\ movaps %%xmm7, 16(%%rsp)
        \\ movaps %%xmm8, 32(%%rsp)
        \\ movaps %%xmm9, 48(%%rsp)
        \\ movaps %%xmm10, 64(%%rsp)
        \\ movaps %%xmm11, 80(%%rsp)
        \\ movaps %%xmm12, 96(%%rsp)
        \\ movaps %%xmm13, 112(%%rsp)
        \\ movaps %%xmm14, 128(%%rsp)
        \\ movaps %%xmm15, 144(%%rsp)
        \\ movq %%rbx, 160(%%rsp)
        \\ movq %%rbp, 168(%%rsp)
        \\ movq %%rdi, 176(%%rsp)
        \\ movq %%rsi, 184(%%rsp)
        \\ movq %%r12, 192(%%rsp)
        \\ movq %%r13, 200(%%rsp)
        \\ movq %%r14, 208(%%rsp)
        \\ movq %%r15, 216(%%rsp)
        \\ movq %%gs:0x08, %%rax
        \\ movq %%rax, 224(%%rsp)
        \\ movq %%gs:0x10, %%rax
        \\ movq %%rax, 232(%%rsp)
        \\ movq %%gs:0x1478, %%rax
        \\ movq %%rax, 240(%%rsp)
        \\ movq %%rsp, (%%rcx)
        \\ movq %%rdx, %%rsp
        \\ movq 224(%%rsp), %%rax
        \\ movq %%rax, %%gs:0x08
        \\ movq 232(%%rsp), %%rax
        \\ movq %%rax, %%gs:0x10
        \\ movq 240(%%rsp), %%rax
        \\ movq %%rax, %%gs:0x1478
        \\ movaps 0(%%rsp), %%xmm6
        \\ movaps 16(%%rsp), %%xmm7
        \\ movaps 32(%%rsp), %%xmm8
        \\ movaps 48(%%rsp), %%xmm9
        \\ movaps 64(%%rsp), %%xmm10
        \\ movaps 80(%%rsp), %%xmm11
        \\ movaps 96(%%rsp), %%xmm12
        \\ movaps 112(%%rsp), %%xmm13
        \\ movaps 128(%%rsp), %%xmm14
        \\ movaps 144(%%rsp), %%xmm15
        \\ movq 160(%%rsp), %%rbx
        \\ movq 168(%%rsp), %%rbp
        \\ movq 176(%%rsp), %%rdi
        \\ movq 184(%%rsp), %%rsi
        \\ movq 192(%%rsp), %%r12
        \\ movq 200(%%rsp), %%r13
        \\ movq 208(%%rsp), %%r14
        \\ movq 216(%%rsp), %%r15
        \\ addq $248, %%rsp
        \\ retq
    ) else asm volatile (
        \\ pushq %%rbp
        \\ pushq %%rbx
        \\ pushq %%r12
        \\ pushq %%r13
        \\ pushq %%r14
        \\ pushq %%r15
        \\ movq %%rsp, (%%rdi)
        \\ movq %%rsi, %%rsp
        \\ popq %%r15
        \\ popq %%r14
        \\ popq %%r13
        \\ popq %%r12
        \\ popq %%rbx
        \\ popq %%rbp
        \\ retq
    );
}

fn startAsm() callconv(.naked) void {
    if (on_arm) asm volatile (
        \\ mov x0, x19
        \\ blr x20
        \\ brk #1
    ) else if (on_win) asm volatile (
        \\ movq %%rbx, %%rcx
        \\ movq %%rbp, %%rax
        \\ xorl %%ebp, %%ebp
        \\ subq $32, %%rsp
        \\ movq $0, 0(%%rsp)
        \\ movq $0, 8(%%rsp)
        \\ movq $0, 16(%%rsp)
        \\ movq $0, 24(%%rsp)
        \\ callq *%%rax
        \\ ud2
    ) else asm volatile (
        \\ movq %%rbx, %%rdi
        \\ callq *%%rbp
        \\ ud2
    );
}

comptime {
    if (supported) {
        @export(&swapAsm, .{ .name = "ztcl_coro_swap", .visibility = .hidden });
        @export(&startAsm, .{ .name = "ztcl_coro_start", .visibility = .hidden });
    }
}

extern fn ztcl_coro_swap(from: *usize, to: usize) callconv(.c) void;
extern fn ztcl_coro_start() callconv(.c) void;

fn swap(from: *usize, to: usize) void {
    if (supported) ztcl_coro_swap(from, to) else unreachable;
}

fn entry(c: *Coro) callconv(.c) noreturn {
    const it = c.it;
    // Each end of the command goes to the resumer with its code, as
    // `return -level 0 -code return` does.
    if (it.callWords(c.words)) |v| {
        c.transfer = v;
    } else |e| {
        c.failure = e;
        c.transfer = it.result;
    }
    c.done = true;
    swap(&c.sp, c.caller_sp);
    unreachable;
}

fn exchange(it: *Interp, s: *Saved) void {
    std.mem.swap(*interp.Frame, &it.frame, &s.frame);
    std.mem.swap([]const u8, &it.ns, &s.ns);
    it.nsMoved();
    std.mem.swap(std.ArrayList([]Value), &it.chunks, &s.chunks);
    std.mem.swap(usize, &it.chunk, &s.chunk);
    std.mem.swap(usize, &it.top, &s.top);
    std.mem.swap(u32, &it.nest, &s.nest);
    std.mem.swap(usize, &it.native_base, &s.native_base);
    std.mem.swap(usize, &it.max_native, &s.max_native);
    std.mem.swap(usize, &it.word_chunk, &s.word_chunk);
    std.mem.swap(?*interp.Level, &it.levels, &s.levels);
    std.mem.swap(std.ArrayList(*anyopaque), &it.oo_calls, &s.oo_calls);
    std.mem.swap(usize, &it.traces.keep, &s.keep);
}

/// The depth of `it` from the base of the running coroutine: a resume
/// from another level moves `it.depth` but not this.
pub fn ownDepth(it: *const Interp) u32 {
    const c = it.coro orelse return it.depth;
    return it.depth - c.base;
}

/// Notes a coroutine that starts to wait. The next delete of a namespace
/// counts its namespaces, so a yield does not walk the frames.
fn waitsNow(it: *Interp, c: *Coro) void {
    if (c.uncounted_at != null) return;
    it.coro_new.append(it.alloc(), c) catch {
        it.coro_uncounted = true;
        return;
    };
    c.uncounted_at = it.coro_new.items.len - 1;
}

/// Counts the namespaces of the frames of a coroutine that waits. A delete
/// of a namespace then reads one count, and walks the coroutines only when
/// one of them can hold the namespace. The global namespace has no count: a
/// coroutine with no other one costs no lookup.
fn holdSpaces(it: *Interp, c: *Coro) void {
    addSpace(it, c, c.saved.ns) catch return;
    var last: []const u8 = c.saved.ns;
    var f: ?*interp.Frame = c.saved.frame;
    while (f) |x| : (f = x.parent) {
        if (x.space.ptr == last.ptr and x.space.len == last.len) continue;
        last = x.space;
        addSpace(it, c, last) catch return;
    }
    var l = c.saved.levels;
    while (l) |lv| : (l = lv.next) {
        const x = @import("nsended.zig").frameOf(lv) orelse continue;
        if (x.space.ptr == last.ptr and x.space.len == last.len) continue;
        last = x.space;
        addSpace(it, c, last) catch return;
    }
}

/// Adds one to the count of `space` and of each namespace above it. With
/// no memory for it, each later delete walks the coroutines.
fn addSpace(it: *Interp, c: *Coro, space: []const u8) std.mem.Allocator.Error!void {
    errdefer it.coro_uncounted = true;
    var s = space;
    while (s.len > 0) : (s = @import("ns.zig").qualifiers(s)) {
        const h = std.hash.Wyhash.hash(0, s);
        try c.held_spaces.ensureUnusedCapacity(it.alloc(), 1);
        const e = try it.coro_spaces.getOrPut(it.alloc(), h);
        e.value_ptr.* = if (e.found_existing) e.value_ptr.* + 1 else 1;
        c.held_spaces.appendAssumeCapacity(h);
    }
}

fn freeSpaces(it: *Interp, c: *Coro) void {
    for (c.held_spaces.items) |h| {
        const n = it.coro_spaces.getPtr(h) orelse continue;
        n.* -= 1;
        if (n.* == 0) _ = it.coro_spaces.remove(h);
    }
    c.held_spaces.clearRetainingCapacity();
}

/// True when a waiting coroutine can have a frame in the namespace `d` or
/// a child of it. The hash of two names can be the same, so a walk follows.
pub fn canHold(it: *Interp, d: []const u8) bool {
    for (it.coro_new.items) |c| {
        c.uncounted_at = null;
        if (!c.running) holdSpaces(it, c);
    }
    it.coro_new.clearRetainingCapacity();
    return it.coro_uncounted or (it.coro_spaces.count() != 0 and it.coro_spaces.contains(std.hash.Wyhash.hash(0, d)));
}

/// Runs the coroutine until it yields or ends.
fn enter(it: *Interp, c: *Coro) void {
    freeSpaces(it, c);
    c.prev = it.coro;
    c.running = true;
    it.coro = c;
    const outer = it.depth;
    c.base = outer;
    it.depth += c.depth;
    const outer_lev = it.lev;
    it.lev += c.lev;
    exchange(it, &c.saved);
    if (c.holds_ended) {
        c.holds_ended = false;
        @import("nsended.zig").released(it, c);
        it.spaces.leaving = true;
    }
    liveFrom(c.stack, topOf(c.stack));
    swap(&c.caller_sp, c.sp);
    // No allocation stands between the switch back and this line, so no
    // collection sees a suspended coroutine as a running one.
    liveFrom(c.stack, if (c.done) topOf(c.stack) else c.sp);
    exchange(it, &c.saved);
    c.depth = it.depth - outer;
    it.depth = outer;
    c.lev = it.lev - outer_lev;
    it.lev = outer_lev;
    it.coro = c.prev;
    c.running = false;
    if (!c.done) waitsNow(it, c);
    // The switch can end a namespace that the coroutine held.
    if (it.spaces.leaving) @import("nsended.zig").leftDying(it, it.ns);
}

/// Ends a coroutine and removes its command.
fn finish(it: *Interp, c: *Coro) void {
    if (!c.deleted) {
        const now = nameOf(c);
        if (it.commands.get(now)) |cmd| if (cmd.ctx == @as(?*anyopaque, c)) {
            _ = it.commands.remove(now);
        };
        it.epoch += 1;
    }
    it.coro_count -= 1;
    if (c.prev_live) |p| p.next_live = c.next_live else it.coro_live = c.next_live;
    if (c.next_live) |n| n.prev_live = c.prev_live;
    c.next_live = null;
    c.prev_live = null;
    if (c.uncounted_at) |k| {
        _ = it.coro_new.swapRemove(k);
        if (k < it.coro_new.items.len) it.coro_new.items[k].uncounted_at = k;
        c.uncounted_at = null;
    }
    // The pool keeps a few stacks for the next coroutines. The old words
    // of a stack look like pointers, and the mark must not follow them
    // (ztcl#2403, #2582). The mark reads no word of a stack of the pool
    // (`liveFrom`), so the stack goes in as it is: a clear of its 1 MB
    // took 25 microseconds for each coroutine. A precise build clears it.
    // A stack past the pool is free at once.
    if (it.coro_stacks.items.len < pool_stacks) {
        if (narrow) liveFrom(c.stack, topOf(c.stack)) else @memset(c.stack, 0);
        it.coro_stacks.append(it.alloc(), c.stack) catch {};
    } else @import("heap.zig").Heap.freeCoroStack(it.alloc(), @alignCast(c.stack));
    c.stack = &.{};
    // Something can still reach the ended coroutine: its command until
    // the next collection, or a value that names it. The mark reads each
    // word of it, so it keeps no frame, no word stack, and no address in
    // its old stack (ztcl#2403). `transfer` and `failure` stay for the
    // resumer.
    c.sp = 0;
    c.caller_sp = 0;
    c.saved = .{ .frame = &it.global, .ns = "", .native_base = 0, .max_native = 0 };
    if (it.spaces.dying.items.len != 0) @import("nsended.zig").coroEnds(it, c);
    c.words = &.{};
    c.yield_words = null;
    c.injected = .empty;
    c.plain_injected = .empty;
    c.probe = null;
    c.probe_out = Value.empty;
    c.prev = null;
    c.site = null;
    // The frames and the cells in the free lists keep the old values of
    // the locals of the calls that ended. A coroutine has many calls at
    // one time, so its end can leave a long list: drop both lists, and
    // the next collection frees them (ztcl#2412).
    it.free_frames = null;
    it.free_vars = null;
}

/// Removes the other keys of the command of an ended coroutine: its
/// imports, and the key that `interp hide` or `interp expose` gave it.
fn dropKeys(it: *Interp, cmd: *interp.Command) Error!void {
    // Another command can have the name: after a hide, or from a script
    // of a delete trace. The search below then finds the imports.
    if (!it.commands.contains(cmd.name)) try @import("ns.zig").dropImportsOf(it, cmd.name);
    try @import("cmds.zig").chargeEntries(it, it.commands.count() + it.hidden.count());
    const a = it.alloc();
    var keys: std.ArrayList([]const u8) = .empty;
    var hidden = it.hidden.iterator();
    while (hidden.next()) |e| if (e.value_ptr.* == cmd) try keys.append(a, e.key_ptr.*);
    for (keys.items) |k| _ = it.hidden.remove(k);
    keys.clearRetainingCapacity();
    var live = it.commands.iterator();
    while (live.next()) |e| if (e.value_ptr.* == cmd) try keys.append(a, e.key_ptr.*);
    for (keys.items) |k| {
        // The delete traces of an import run while it is still there, as in
        // `dropImportsOf`. A trace can make a new command with the name of
        // this key or of a later one.
        if (it.commands.get(k) != cmd) continue;
        if (it.traces.imports.contains(k)) {
            @import("trace.zig").commandEvent(it, cmd, k, "", 2) catch |e| if (e == error.OutOfMemory or it.uncatchable()) return e;
            if (it.commands.get(k) != cmd) continue;
        }
        _ = it.commands.remove(k);
        try @import("ns.zig").dropImportsOf(it, k);
    }
    it.epoch += 1;
}

/// Gives the outcome of a switch to the resumer.
fn outcome(it: *Interp, c: *Coro) Error!Value {
    if (c.done) {
        // A coroutine that returns deletes its command, and the delete
        // traces of the command run, as in Tcl (bug 0b809cd3fc).
        const out = c.transfer;
        const failure = c.failure;
        // The traces run while the command is still there. It can be a
        // hidden command.
        var traced: Error!void = {};
        if (!c.deleted) if (c.cmd) |cmd| if (cmd.traces != null) {
            const saved = .{ it.result, it.err.active, it.err.info };
            traced = @import("trace.zig").commandEvent(it, cmd, cmd.name, "", 2);
            if (traced) |_| {
                it.result, it.err.active, it.err.info = saved;
            } else |_| {}
        };
        const deleted = c.deleted;
        const here = if (c.cmd) |cmd| it.commands.get(cmd.name) == cmd else false;
        finish(it, c);
        try traced;
        if (!deleted) if (c.cmd) |cmd| if (!here or cmd.imported) {
            const saved = .{ it.result, it.err.active, it.err.info };
            try dropKeys(it, cmd);
            it.result, it.err.active, it.err.info = saved;
        };
        if (failure) |e| {
            it.result = out;
            return e;
        }
        return out;
    }
    const words = c.yield_words;
    c.yield_words = null;
    const out = c.transfer;
    // The command went away while the coroutine ran, and no command can
    // resume it: it ends now, as in Tcl.
    if (c.deleted) kill(it, c);
    if (words) |w| return it.callWords(w);
    return out;
}

pub fn resumeCmd(it: *Interp, argv: []const Value, cmd: ?*Cmd) Error!Value {
    const self = try it.selfCommand(argv) orelse return it.fail("invalid command name \"{s}\"", .{try it.str(argv[0])});
    const c: *Coro = @ptrCast(@alignCast(self.ctx.?));
    // A delete trace can call a key that is not removed yet.
    if (c.done) return it.failWords(&.{ "TCL", "LOOKUP", "COMMAND", try it.str(argv[0]) }, "invalid command name \"{s}\"", .{try it.str(argv[0])});
    if (c.running) return it.failCode("TCL COROUTINE BUSY", "coroutine \"{s}\" is already running", .{try it.str(argv[0])});
    if (c.many_args) {
        c.transfer = try value.newList(it.alloc(), argv[1..]);
    } else {
        if (argv.len > 2) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s} ?arg?\"", .{try it.str(argv[0])});
        c.transfer = if (argv.len == 2) argv[1] else Value.empty;
    }
    c.site = cmd;
    enter(it, c);
    return outcome(it, c);
}

pub fn isCoroutine(c: *const interp.Command) bool {
    return c.impl == .native and c.impl.native == &resumeCmd;
}

/// The delete proc of the command of a coroutine: ends a suspended
/// coroutine. A running one ends at its next `yield` (`outcome`).
fn commandGone(it: *Interp, command: *interp.Command) void {
    const c: *Coro = @ptrCast(@alignCast(command.ctx.?));
    c.deleted = true;
    if (!c.running and !c.done) kill(it, c);
}

/// Unwinds the frames of a suspended coroutine. The unset traces of its
/// variables run.
fn kill(it: *Interp, c: *Coro) void {
    const saved = it.result;
    c.killing = true;
    enter(it, c);
    if (c.done) finish(it, c);
    it.err.active = false;
    it.err.info = .empty;
    it.result = saved;
    it.endEvaluation();
}

/// Stops the state of a kill for a trace script that runs while the frames
/// of the coroutine unwind: `catch` works in the script, and `yield` is
/// an error. Gives the coroutine for `unwindOn`, or null with no kill.
pub fn unwindPause(it: *Interp) ?*Coro {
    const c = it.coro orelse return null;
    if (!c.killing) return null;
    c.killing = false;
    c.held += 1;
    return c;
}

pub fn unwindOn(c: ?*Coro) void {
    const x = c orelse return;
    x.killing = true;
    x.held -= 1;
}

/// True when a kill unwinds the current coroutine: `catch` cannot stop it.
pub fn unwinding(it: *const Interp) bool {
    const c = it.coro orelse return false;
    return c.killing;
}

fn cmdCoroutine(it: *Interp, argv: []const Value, cmd: ?*Cmd) Error!Value {
    if (argv.len < 3) return it.wrongArgs("coroutine name cmd ?arg ...?");
    if (!supported) return it.fail("coroutine is not available on this target", .{});
    const a = it.alloc();
    const given = try it.str(argv[1]);
    const name = try it.qualify(given);
    const space = @import("ns.zig").qualifiers(name);
    if (!try @import("ns.zig").known(it, given, space)) return it.failCode("TCL LOOKUP NAMESPACE", "can't create procedure \"{s}\": unknown namespace", .{given});
    try it.reviveNs(space, name);
    // A new coroutine replaces a command of the same name.
    try @import("builtinens.zig").defining(it, name);
    const prev = try cmds.replace(it, name);
    const stack = it.coro_stacks.pop() orelse blk: {
        const s = try a.alignedAlloc(u8, .@"16", stack_size);
        @import("heap.zig").Heap.setCoroStack(a, s);
        liveFrom(s, topOf(s));
        break :blk s;
    };
    const c = try a.create(Coro);
    c.* = .{
        .name = name,
        .stack = stack,
        .it = it,
        .words = try a.dupe(Value, argv[2..]),
        .site = cmd,
        .deletes_at_start = it.spaces.deletes,
        .saved = .{
            .frame = &it.global,
            .ns = "",
            .native_base = @intFromPtr(stack.ptr) + stack.len,
            .max_native = stack.len / 2,
        },
    };
    // The first switch restores the registers of this frame and returns
    // to the trampoline.
    const top = std.mem.alignBackward(usize, @intFromPtr(stack.ptr) + stack.len, 16) - 16;
    if (on_arm) {
        const slots: [*]usize = @ptrFromInt(top - 160);
        @memset(slots[0..20], 0);
        slots[0] = @intFromPtr(c); // x19
        slots[1] = @intFromPtr(&entry); // x20
        // x29 points to a frame record of zeros at the top of the stack:
        // a walk of the stack ends there with a return address of 0. The
        // unwinder of the Zig standard library on macOS reads at `fp - 8`
        // with no check of `fp`, so an `fp` of 0 overflows, and the panic
        // of a safe build then waits on the lock of the unwinder.
        const record: [*]usize = @ptrFromInt(top);
        record[0] = 0;
        record[1] = 0;
        slots[10] = top; // x29
        slots[11] = @intFromPtr(&ztcl_coro_start); // x30
        c.sp = top - 160;
    } else if (on_win) {
        const slots: [*]usize = @ptrFromInt(top - 256);
        @memset(slots[0..32], 0);
        slots[20] = @intFromPtr(c); // rbx
        slots[21] = @intFromPtr(&entry); // rbp
        slots[28] = @intFromPtr(stack.ptr) + stack.len; // StackBase
        slots[29] = @intFromPtr(stack.ptr); // StackLimit
        slots[30] = @intFromPtr(stack.ptr); // DeallocationStack
        slots[31] = @intFromPtr(&ztcl_coro_start);
        c.sp = top - 256;
    } else {
        const slots: [*]usize = @ptrFromInt(top - 56);
        @memset(slots[0..8], 0);
        slots[4] = @intFromPtr(c);
        slots[5] = @intFromPtr(&entry);
        slots[6] = if (supported) @intFromPtr(&ztcl_coro_start) else 0;
        c.sp = top - 56;
    }
    // The first frame is live from here on: the words above hold `c`.
    liveFrom(stack, c.sp);
    // The command resolves in the namespace of `coroutine`.
    @constCast(c.words)[0] = try qualified(it, c.words[0]);
    const command = try a.create(interp.Command);
    command.* = .{ .name = name, .impl = .{ .native = resumeCmd }, .ctx = c, .on_delete = commandGone };
    // A new key changes the epoch only when a cached lookup can change
    // (`Interp.addCommand`).
    try it.addCommand(name, command, false);
    try cmds.takeImports(it, name, prev, command);
    c.cmd = command;
    it.coro_count += 1;
    c.next_live = it.coro_live;
    if (it.coro_live) |n| n.prev_live = c;
    it.coro_live = c;
    enter(it, c);
    return outcome(it, c);
}

/// Adds `n` (1 or -1) to the count of held native frames of the running
/// coroutine.
pub fn hold(it: *Interp, n: i2) void {
    const c = it.coro orelse return;
    if (n > 0) c.held += 1 else c.held -= 1;
}

/// Fails when a native frame holds the stack of the coroutine. The test
/// comes before a change of the state of the yield, which the next yield
/// reads.
fn canSuspend(it: *Interp, c: *const Coro) Error!void {
    if (c.held > 0) return it.failCode("TCL COROUTINE CANT_YIELD", "cannot yield: C stack busy", .{});
}

fn suspendHere(it: *Interp, c: *Coro) Error!Value {
    while (true) {
        swap(&c.sp, c.caller_sp);
        if (c.killing) return it.fail("coroutine deleted", .{});
        // A probe runs here, and the coroutine waits again for the same
        // resume.
        const words = c.probe orelse break;
        c.probe = null;
        if (it.callWords(words)) |v| {
            c.probe_out = v;
            c.probe_err = null;
        } else |e| {
            c.probe_out = it.result;
            c.probe_err = e;
        }
    }
    var v = c.transfer;
    // As in Tcl 8.6, the result of the last injected command to run is
    // the result of the yield, in place of the value of the resume.
    while (c.plain_injected.pop()) |words| v = try it.callWords(words);
    while (c.injected.pop()) |words| {
        const w = try it.alloc().alloc(Value, words.len + 2);
        @memcpy(w[0..words.len], words);
        w[words.len] = .{ .str = c.suspended_by };
        w[words.len + 1] = v;
        v = try it.callWords(w);
    }
    return v;
}

/// The suspended coroutine of a command name, or null.
fn suspended(it: *Interp, name: Value) Error!?*Coro {
    const cmd = it.findCommand(try it.str(name)) orelse return null;
    if (cmd.impl != .native or cmd.impl.native != &resumeCmd) return null;
    const c: *Coro = @ptrCast(@alignCast(cmd.ctx.?));
    if (c.running or c.done) return null;
    return c;
}

/// `coroinject coroName cmd ?arg ...?` of Tcl 9.1.
pub fn cmdCoroInject(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 3) return it.wrongArgs("coroinject coroName cmd ?arg1 arg2 ...?");
    const c = try suspended(it, argv[1]) orelse return it.fail("can only inject a command into a coroutine", .{});
    try c.injected.append(it.alloc(), try it.alloc().dupe(Value, argv[2..]));
    return Value.empty;
}

/// `coroprobe coroName cmd ?arg ...?` of Tcl 9.1: runs the command in
/// the suspended coroutine, which stays suspended.
pub fn cmdCoroProbe(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 3) return it.wrongArgs("coroprobe coroName cmd ?arg1 arg2 ...?");
    const c = try suspended(it, argv[1]) orelse return it.fail("can only inject a probe command into a coroutine", .{});
    c.probe = try it.alloc().dupe(Value, argv[2..]);
    enter(it, c);
    if (c.deleted) kill(it, c);
    if (c.probe_err) |e| {
        c.probe_err = null;
        it.result = c.probe_out;
        return e;
    }
    return c.probe_out;
}

/// `tcl::unsupported::inject coroName cmd ?arg ...?`: the command runs
/// at the next resume, before the coroutine goes on.
fn cmdInject(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 3) return it.wrongArgs("inject coroName cmd ?arg1 arg2 ...?");
    const c = try suspended(it, argv[1]) orelse return it.fail("can only inject a command into a coroutine", .{});
    try c.plain_injected.append(it.alloc(), try it.alloc().dupe(Value, argv[2..]));
    return Value.empty;
}

/// `tcl::unsupported::corotype coroName`: `yield`, `yieldto`, or
/// `active` for the running coroutine.
fn cmdCoroType(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("corotype coroName");
    const cmd = it.findCommand(try it.str(argv[1])) orelse return it.fail("can only get coroutine type of a coroutine", .{});
    if (cmd.impl != .native or cmd.impl.native != &resumeCmd) return it.fail("can only get coroutine type of a coroutine", .{});
    const c: *Coro = @ptrCast(@alignCast(cmd.ctx.?));
    if (c.running) return .{ .str = "active" };
    return .{ .str = c.suspended_by };
}

fn cmdYield(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len > 2) return it.wrongArgs("yield ?returnValue?");
    const c = it.coro orelse return it.failCode("TCL COROUTINE ILLEGAL_YIELD", "yield can only be called in a coroutine", .{});
    try canSuspend(it, c);
    c.transfer = if (argv.len == 2) argv[1] else Value.empty;
    c.many_args = false;
    c.suspended_by = "yield";
    return suspendHere(it, c);
}

fn cmdYieldTo(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("yieldto command ?arg ...?");
    const c = it.coro orelse return it.failCode("TCL COROUTINE ILLEGAL_YIELD", "yieldto can only be called in a coroutine", .{});
    if (it.spaces.gone.get(it.ns)) |at| {
        if (at > c.deletes_at_start) return it.fail("yieldto called in deleted namespace", .{});
    }
    try canSuspend(it, c);
    const words = try it.alloc().dupe(Value, argv[1..]);
    words[0] = try qualified(it, words[0]);
    c.yield_words = words;
    c.many_args = true;
    c.suspended_by = "yieldto";
    return suspendHere(it, c);
}

/// A command word that names the command in the current namespace.
fn qualified(it: *Interp, v: Value) Error!Value {
    const name = try it.str(v);
    const key = it.commandKey(name) orelse return v;
    return .{ .str = try std.fmt.allocPrint(it.alloc(), "::{s}", .{key}) };
}

/// Follows `TclNRTailcallObjCmd` of generic/tclBasic.c: the call keeps the
/// words and the namespace of the proc. The name resolves when the call
/// runs (`Interp.runTail`, after `TclNRTailcallEval`).
fn cmdTailcall(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 1) return it.wrongArgs("tailcall ?command? ?arg ...?");
    if (it.frame == &it.global or it.frame.ns != null or it.frame.lv.proc == null) {
        // Tcl: isProcCallFrame check of TclNRTailcallObjCmd.
        return it.failCode("TCL TAILCALL ILLEGAL", "tailcall can only be called from a proc, lambda or method", .{});
    }
    // No words clears a scheduled call; words replace it.
    const f = it.frame;
    f.tail = null;
    if (argv.len > 1) {
        const words = try it.alloc().dupe(Value, argv[1..]);
        f.tail = words;
        f.tail_name = words[0];
        f.tail_ns = try it.alloc().dupe(u8, f.space);
    }
    it.ret_code = .ok;
    it.ret_level = 1;
    it.ret_opts = &.{};
    it.result = Value.empty;
    return error.TclReturn;
}

/// The name of the running coroutine, for `info coroutine`.
pub fn current(it: *Interp) Error!Value {
    const c = it.coro orelse return Value.empty;
    // A coroutine whose command is gone has no name.
    if (c.deleted) return Value.empty;
    return .{ .str = try std.fmt.allocPrint(it.alloc(), "::{s}", .{nameOf(c)}) };
}

/// The current name of the command of a coroutine that is not deleted.
fn nameOf(c: *const Coro) []const u8 {
    return if (c.cmd) |cmd| cmd.name else c.name;
}

pub fn register(it: *Interp) std.mem.Allocator.Error!void {
    if (comptime @import("features.zig").on("coroutine")) {
        try it.register("coroutine", cmdCoroutine);
        try it.register("yield", cmdYield);
        try it.register("yieldto", cmdYieldTo);
        try it.register("tcl::unsupported::inject", cmdInject);
        try it.register("tcl::unsupported::corotype", cmdCoroType);
    }
    try it.register("tailcall", cmdTailcall);
}
