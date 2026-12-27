//! The roots of the collector.
//!
//! The collector does not move a block. A collection starts only at a
//! safe point: a limit check between two commands or two bytecode
//! instructions (`Interp.memPoint`). A root is a range of memory, and
//! the mark reads each aligned word of a root as a possible pointer.
//! These ranges are roots on each target:
//!
//! 1. The bytes of each `Interp` of the tree. All of them share one heap.
//! 2. The state of the point procs, which the embedder owns.
//! 3. The ranges of `addRoot`, and the values of `hold`.
//! 4. The pins of a precise build.
//!
//! A native build also scans the native stacks and the registers:
//!
//! - The current stack, from the stack pointer to `native_base`. A naked
//!   routine pushes the callee-saved registers first, so they are in the
//!   scanned range. The scan runs only when `gc_scope` is above zero.
//!   Only `evalTop` and `enterHost` set it, so `native_base` is valid.
//! - For each running coroutine, the stack of its resumer. A suspended
//!   coroutine keeps its stack in a heap block, which the mark scans.
//!
//! A bad stack range stops the collection before the sweep. The memory
//! limit then applies with no block freed.
//!
//! WebAssembly has no way to read its locals or its value stack, so a
//! stack scan is not sound there. A precise build (`precise`) scans no
//! stack. It collects only at a safe point of `vm.exec` when each native
//! frame of the run is a clean frame: `evalTop`, `vm.run`, `vm.exec`, or
//! a proc call from bytecode. These frames keep their values on the word
//! stack, in cells, or in the pin list. `vm.run` ends the clean chain
//! unless its caller sets a token, so a native command is unclean by
//! default. A body command (`cmds.isBodyCommand`) pins the values of its
//! frame and passes the token to its body: `Interp.evalBody` for one
//! run, `Interp.beginBodies` and `runBody` for a loop. `interp eval` passes
//! the token to the child (`child.evalIn`). With no token, a
//! long loop at the top level runs with no collection (ztcl#1310).
//! Native builds can build this mode with `-Dgc-precise=true`,
//! so the stress tests run it with safety checks.
//!
//! The address of a freed block can come back for another string, so a
//! cache that keys a value by its address must not outlive the text.
//! `caches.script`, `caches.expr`, and `caches.lambda` have tables outside
//! the heap. An entry stays while its text (or the items of its list) is
//! live, and the mark then keeps its compiled form. So a collection does not change which run of a script
//! is its second run, and the step counts stay equal. The text cache is
//! in the interpreter, so `markInterp` marks its scripts and texts as
//! roots. The list cache and the tails of `append` hold no state that a
//! script can see. They go away at each collection.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const options = @import("build_options");
const interp = @import("interp/interp.zig");
const heap_mod = @import("heap.zig");
const Heap = heap_mod.Heap;
const Interp = interp.Interp;

/// True for a build that scans no native stack.
pub const precise = builtin.cpu.arch.isWasm() or options.gc_precise;

/// True on a target with a routine that spills the registers.
pub const native_scan = !precise and switch (builtin.cpu.arch) {
    .x86_64, .aarch64 => builtin.os.tag == .linux or builtin.os.tag == .macos or builtin.os.tag == .windows or
        // The ztcl unikernel (ztcl#471, System V) and the Pi image
        // (ztcl#2440, AAPCS64): the same conventions as the hosts.
        builtin.os.tag == .freestanding,
    else => false,
};

/// True when this build can collect.
pub const supported = precise or native_scan;

/// The most native stack that the collector scans.
const max_stack: usize = 1 << 30;

// `ztcl_gc_spill(job, fn)` stores each callee-saved register on the
// stack and calls `fn(job, sp)`. `sp` is the lowest address of the saved
// registers. The routine is naked, so the compiler cannot move a store
// after the scan.
fn spillAsm() callconv(.naked) void {
    if (builtin.cpu.arch == .aarch64) asm volatile (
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
        \\ mov x9, x1
        \\ mov x1, sp
        \\ blr x9
        \\ ldr x30, [sp, #88]
        \\ add sp, sp, #160
        \\ ret
    ) else if (builtin.os.tag == .windows) asm volatile (
        \\ subq $264, %%rsp
        \\ movaps %%xmm6, 32(%%rsp)
        \\ movaps %%xmm7, 48(%%rsp)
        \\ movaps %%xmm8, 64(%%rsp)
        \\ movaps %%xmm9, 80(%%rsp)
        \\ movaps %%xmm10, 96(%%rsp)
        \\ movaps %%xmm11, 112(%%rsp)
        \\ movaps %%xmm12, 128(%%rsp)
        \\ movaps %%xmm13, 144(%%rsp)
        \\ movaps %%xmm14, 160(%%rsp)
        \\ movaps %%xmm15, 176(%%rsp)
        \\ movq %%rbx, 192(%%rsp)
        \\ movq %%rbp, 200(%%rsp)
        \\ movq %%rdi, 208(%%rsp)
        \\ movq %%rsi, 216(%%rsp)
        \\ movq %%r12, 224(%%rsp)
        \\ movq %%r13, 232(%%rsp)
        \\ movq %%r14, 240(%%rsp)
        \\ movq %%r15, 248(%%rsp)
        \\ movq %%rdx, %%rax
        \\ leaq 32(%%rsp), %%rdx
        \\ callq *%%rax
        \\ addq $264, %%rsp
        \\ retq
    ) else asm volatile (
        \\ pushq %%rbp
        \\ pushq %%rbx
        \\ pushq %%r12
        \\ pushq %%r13
        \\ pushq %%r14
        \\ pushq %%r15
        \\ subq $8, %%rsp
        \\ movq %%rsi, %%rax
        \\ leaq 8(%%rsp), %%rsi
        \\ callq *%%rax
        \\ addq $56, %%rsp
        \\ retq
    );
}

comptime {
    if (native_scan) @export(&spillAsm, .{ .name = "ztcl_gc_spill", .visibility = .hidden });
    if (frame_low) @export(&spAsm, .{ .name = "ztcl_gc_sp", .visibility = .hidden });
}

/// Windows x86-64 puts the frame pointer of a function near the bottom of
/// its frame, so the frames that its caller calls after it reuse the stack
/// above its frame address. On the other targets the frame address is at
/// the top of the frame, below the frame of the caller.
const frame_low = native_scan and builtin.os.tag == .windows and builtin.cpu.arch == .x86_64;

// `ztcl_gc_sp()` gives the stack pointer of its caller at the call.
fn spAsm() callconv(.naked) void {
    asm volatile (
        \\ leaq 8(%%rsp), %%rax
        \\ retq
    );
}

extern fn ztcl_gc_sp() callconv(.c) usize;

/// Where the frames that the caller calls next start, for `entry_sp`
/// (`child.enterWith`), or 0 where `@frameAddress` of a function that
/// the caller calls gives it. Inline, so the stack pointer is the one of
/// the caller. On Windows the 32 bytes of the home space above it belong
/// to the function that the caller calls.
pub inline fn callerSp() usize {
    if (comptime !frame_low) return 0;
    return ztcl_gc_sp() + 32;
}

const Job = extern struct { h: *Heap, base: usize, top: usize, ok: bool };

extern fn ztcl_gc_spill(job: *Job, f: *const fn (*Job, usize) callconv(.c) void) callconv(.c) void;

/// The top of the stack scan of a host. `enterHost` sets `native_base`
/// to the frame address of the host plus a margin, and a target can keep
/// locals of that frame above the margin: on Windows x86-64 a large host
/// frame kept a parsed script there, and a collection freed it (#2513).
/// On Windows the scan of a host goes to the top of the running stack,
/// from the thread block, which a switch of a coroutine also sets.
pub fn scanTop(base: usize) usize {
    if (comptime @import("builtin").os.tag != .windows) return base;
    const tib = &std.os.windows.teb().NtTib;
    const top = @intFromPtr(tib.StackBase);
    const low = @intFromPtr(tib.StackLimit);
    if (base > low and base <= top) return top;
    return base;
}

fn scanFrom(job: *Job, sp: usize) callconv(.c) void {
    if (job.base <= sp or job.base - sp >= max_stack) {
        job.ok = false;
        return;
    }
    heap_mod.markStack(job.h, sp, clip(job.h, sp, job.base, job.top) - sp, job.top != no_top);
}

/// True when a collection is safe for the running interpreter `it`.
pub fn allowed(it: *const Interp) bool {
    if (!supported) return false;
    const root = it.heapRoot();
    if (!root.gc.on) return false;
    // At nest 0 no frame of a script runs: only a call of `collect`.
    if (it.nest == 0 and it.gc.scope == 0) return it.gc.manual;
    if (it.gc.scope == 0) return false;
    if (precise) return isClean(it) and it.gc.vm_point;
    return true;
}

/// Precise builds: true when each native frame of the run is clean. A
/// coroutine holds values on its own native stack, so a live coroutine
/// stops collection. WebAssembly has no coroutines.
pub inline fn isClean(it: *const Interp) bool {
    return it.gc.clean_nest == it.nest and it.coro == null and it.coro_count == 0;
}

/// The roots that belong to one interpreter. Returns false for a bad
/// stack range.
///
/// `top` is an address of a native stack: that stack is read only below it.
fn markInterp(it: *const Interp, h: *Heap, top: usize) bool {
    markInterpWords(it, h);
    if (it.points) |p| heap_mod.markRange(h, @intFromPtr(p), @sizeOf(@TypeOf(p.*)));
    for (it.gc.roots.items) |r| heap_mod.markRange(h, @intFromPtr(r.ptr), r.len);
    heap_mod.markRange(h, @intFromPtr(it.held.list.items.ptr), it.held.list.items.len * @sizeOf(interp.Value));
    for (it.gc.pins.items) |w| heap_mod.markWord(h, w);
    // The levels of `info frame` name their scripts and procs. A script
    // level is a local of a native frame, which a precise build does not
    // scan, and a native scan can miss a local that only a level holds.
    markLevels(h, it.levels);
    var r = it.coro;
    while (r) |co| : (r = co.prev) markLevels(h, co.saved.levels);
    return !native_scan or markResumers(it, h, top);
}

/// Marks the stack of the resumer of each running coroutine of `it`.
fn markResumers(it: *const Interp, h: *Heap, top: usize) bool {
    var c = it.coro;
    while (c) |co| : (c = co.prev) {
        const lo = co.caller_sp;
        const hi = co.saved.native_base;
        if (lo == 0 or hi <= lo or hi - lo >= max_stack) return false;
        heap_mod.markStack(h, lo, clip(h, lo, hi, top) - lo, top != no_top);
    }
    return true;
}

/// The same for each interpreter of the tree under `at` with another heap
/// than `root`. A call can go through a child with a heap of its own and
/// back. A coroutine on the way moves the run to its own stack, and the
/// stack that it left can hold values of the heap of `root` (ztcl#2569).
fn markOthers(at: *const Interp, root: *const Interp, h: *Heap, top: usize) bool {
    if (at.heap != root.heap and !markResumers(at, h, top)) return false;
    var kids = at.children.valueIterator();
    while (kids.next()) |k| if (!markOthers(k.*.it, root, h, top)) return false;
    return true;
}

/// The end of the scan of the stack from `lo` to `hi` for the heap `h`:
/// `top`, or the first entry into `h`, when it is an address of that part.
/// An old word of a caller above that entry can look like an address, and
/// the garbage that it kept moved the step where a memory limit stops.
fn clip(h: *const Heap, lo: usize, hi: usize, top: usize) usize {
    var end = hi;
    for ([_]usize{ h.entry, top }) |at| if (at > lo and at < end) {
        end = at;
    };
    return end;
}

/// Marks the words of each level of the list from `first`. A linked
/// level is live: its push and its pop are in one native frame.
fn markLevels(h: *Heap, first: ?*interp.Level) void {
    var lv = first;
    while (lv) |l| : (lv = l.next) heap_mod.markRange(h, @intFromPtr(l), @sizeOf(interp.Level));
}

/// The fields of `Interp` that hold no address of a heap block, or one that
/// must not keep the block. `tails` says where an `append` can go on: its
/// `base` kept the last 4 strings of `append` (ztcl#2630). The others are
/// counts of bytes and of compute units. On wasm32 a heap starts near the
/// address 0, so a count of some MB is the address of a large block, and
/// kept it after the script dropped it (ztcl#2659).
const interp_numbers = [_][]const u8{ "tails", "counter", "mem_limit", "compute_limit", "lim_hold", "cmd_base", "cmd_saved" };

/// The same for `Heap`. The lowest block starts at `lo`. The blocks of
/// `spare_large` are free.
const heap_numbers = [_][]const u8{
    "lo",           "hi",          "bytes",       "extra",     "dropped",       "grown",
    "stats",        "alloc_base",  "live_bytes",  "threshold", "max_threshold", "keep_min",
    "par_min_live", "collections", "spare_large",
};

/// Marks the words of the struct `it` and of the struct of its own heap,
/// except the fields that are numbers.
fn markInterpWords(it: *const Interp, h: *Heap) void {
    markFields(Interp, it, h, &interp_numbers);
    if (it.caches.fixed) |f| heap_mod.markRange(h, @intFromPtr(f), @sizeOf(@TypeOf(f.*)));
    if (it.caches.list) |c| heap_mod.markRange(h, @intFromPtr(c), @sizeOf(@TypeOf(c.*)));
    if (it.own_heap) |own| markFields(Heap, own, h, &heap_numbers);
}

/// Marks the words of the struct `p` between the fields of `skip`.
fn markFields(comptime T: type, p: *const T, h: *Heap, comptime skip: []const []const u8) void {
    const cuts = comptime blk: {
        @setEvalBranchQuota(10000);
        var c: [skip.len][2]usize = undefined;
        for (skip, &c) |n, *x| x.* = .{ @offsetOf(T, n), @offsetOf(T, n) + @sizeOf(@FieldType(T, n)) };
        std.mem.sort([2]usize, &c, {}, struct {
            fn less(_: void, x: [2]usize, y: [2]usize) bool {
                return x[0] < y[0];
            }
        }.less);
        break :blk c;
    };
    var at: usize = 0;
    for (cuts) |c| {
        heap_mod.markRange(h, @intFromPtr(p) + at, c[0] - at);
        at = c[1];
    }
    heap_mod.markRange(h, @intFromPtr(p) + at, @sizeOf(T) - at);
}

/// Forgets what an address names. Each cache here compares an address.
/// The ends of the strings that grow in place (`Interp.tails`) stay
/// until `sweepCaches`, which keeps each one whose block is live: a
/// live block is not freed, so its free room stays for the next append.
/// A drop of each end made each collection copy a long string again at
/// its next append, and the copy made a block large enough to start the
/// next collection: 200,000 appends to one string of 6 MB took 50 s.
fn dropAddressCaches(it: *Interp) void {
    if (it.caches.list) |c| c.* = .{};
    if (it.caches.fixed) |f| f.subst = .{};
    // The table of recent dynamic names keeps no name alive: a name
    // that only it holds is garbage, and its address can come back.
    it.dyn_names = @splat(.{});
    if (it.own_heap) |own| own.dropAddresses();
}

/// Empties the free frames of `it`. A frame that ended keeps its own cells
/// for the next call of the same Code, with the last values of the
/// variables. The list of the free frames is a root, so a call that ended
/// kept its values until another call took the frame (ztcl#2624). The next
/// call gives each cell its start value, so it sees no difference. The
/// cells of the free list go, and each one is emptied first: a word on the
/// native stack can still name a free cell, and kept its last value.
fn dropEnded(it: *Interp) void {
    while (it.free_vars) |c| {
        it.free_vars = c.next_free;
        c.* = .{};
    }
    var next = it.free_frames;
    while (next) |f| : (next = f.next_free) {
        f.argv = &.{};
        const all = f.vars.allocatedSlice();
        for (all[0..f.own]) |e| e.cell.* = .{};
        // The entries past them still name cells that the frame gave back.
        @memset(std.mem.sliceAsBytes(all[f.own..]), 0);
    }
}

/// Empties the slots of the word stack above its top. A run gives its slots
/// back with no write (`Interp.stackRelease`), and the mark reads each chunk
/// in full. A slot thus kept the last value that a command of an ended run
/// had there, and the child paid for it until another run wrote the slot
/// (ztcl#2659). A coroutine that waits keeps its own stack as it is.
fn dropReleased(it: *Interp) void {
    if (it.chunk >= it.chunks.items.len) return;
    @memset(std.mem.sliceAsBytes(it.chunks.items[it.chunk][it.top..]), 0);
    for (it.chunks.items[it.chunk + 1 ..]) |c| @memset(std.mem.sliceAsBytes(c), 0);
}

/// Marks the value of each cache entry whose text is live. A compiled
/// form can hold the text of another entry, so this runs to a fixed point.
fn markCaches(root: *Interp, h: *Heap) void {
    var changed = true;
    while (changed) {
        changed = false;
        if (markCache(root, h)) changed = true;
        for (root.kids.items) |k| {
            if (markCache(k, h)) changed = true;
        }
    }
}

fn markCache(it: *Interp, h: *Heap) bool {
    var changed = false;
    inline for (.{ &it.caches.script, &it.caches.expr, &it.caches.lambda, &it.cmd_values }) |map| {
        var e = map.iterator();
        while (e.next()) |x| {
            const key = x.key_ptr.*;
            const target = @intFromPtr(x.value_ptr.*);
            if (key.len == 0 or !heap_mod.isMarked(h, key.ptr) or heap_mod.isMarked(h, target)) continue;
            heap_mod.markRange(h, @intFromPtr(x.value_ptr), @sizeOf(usize));
            changed = true;
        }
    }
    return changed;
}

/// Removes each cache entry whose text is dead, and the end of each
/// string in a dead block.
fn sweepCaches(it: *Interp, h: *Heap) void {
    for (&it.tails) |*t| {
        if (t.end != 0 and !heap_mod.isMarked(h, t.end - 1)) t.* = .{};
    }
    inline for (.{ &it.caches.script, &it.caches.expr, &it.caches.lambda, &it.cmd_values }) |map| {
        var removed = false;
        var e = map.iterator();
        while (e.next()) |x| {
            const key = x.key_ptr.*;
            if (key.len == 0 or !heap_mod.isMarked(h, key.ptr)) {
                map.removeByPtr(x.key_ptr);
                removed = true;
            }
        }
        // A remove leaves a tombstone in its slot, and the table counts
        // the slot as free, so it never grows. After many collections
        // each slot had an entry or a tombstone, and a lookup of a new
        // text read a long run of slots. The rehash clears them.
        if (removed) map.rehash(std.hash_map.AutoContext(Interp.SliceKey){});
    }
}

/// A function that runs after the mark of each collection, before the
/// sweep, with the heap: the bridge of C packages (`cext/vobj.zig`) sets
/// it to find the objects of C whose text in the heap is dead.
pub var weak_hook: ?*const fn (*Heap) void = null;

/// Marks the roots of the running interpreter in `ctx` and of its tree.
/// Returns false when the sweep must not run.
pub fn markRoots(ctx: *anyopaque, h: *Heap) bool {
    const it: *Interp = @ptrCast(@alignCast(ctx));
    if (!allowed(it)) return false;
    if (!markLive(ctx, h)) return false;
    const root = it.heapRoot();
    sweepCaches(root, h);
    for (root.kids.items) |k| sweepCaches(k, h);
    @import("codestore.zig").sweep(h);
    @import("proctmpl.zig").sweep(root, h);
    if (weak_hook) |f| f(h);
    if (comptime @import("build_options").mod_tensor) @import("tensor/gpu.zig").sweep(root, h);
    return true;
}

/// The mark of the roots of `markRoots`, with no sweep of a cache: the
/// roots of `heap.markOnly`. A precise build reads no native frame, so
/// a caller inside a native command keeps the values of that frame.
pub fn markLive(ctx: *anyopaque, h: *Heap) bool {
    return markBelow(@ptrCast(@alignCast(ctx)), h, no_top);
}

/// The `top` of `markBelow` that reads each stack in full.
const no_top = std.math.maxInt(usize);

/// `markLive` for a count that frees nothing: with no word of the native
/// stack above `top`, and with no margin around a block.
pub fn markBelow(it: *Interp, h: *Heap, top: usize) bool {
    const root = it.heapRoot();
    dropAddressCaches(root);
    dropEnded(root);
    if (precise) dropReleased(root);
    for (root.kids.items) |k| {
        dropAddressCaches(k);
        dropEnded(k);
        if (precise) dropReleased(k);
    }
    if (!markInterp(root, h, top)) return false;
    for (root.kids.items) |k| if (!markInterp(k, h, top)) return false;
    if (native_scan) {
        var first: *const Interp = root;
        while (first.parent) |p| first = p;
        if (!markOthers(first, root, h, top)) return false;
    }
    if (native_scan and it.gc.scope != 0) {
        const base = if (it.host_top != 0 and scanTop(it.native_base) == it.host_top) it.host_top else it.native_base;
        var job: Job = .{ .h = h, .base = base, .top = top, .ok = true };
        ztcl_gc_spill(&job, &scanFrom);
        if (!job.ok) return false;
    }
    markCaches(root, h);
    // A work list that could not grow leaves some live text unmarked.
    return h.mark_ok;
}

/// Precise builds: true when the running native command was called from a
/// clean frame of `vm.exec`, so each live value outside the frame of the
/// command is in memory that the collector reads (`markLive`).
pub fn inCleanCommand(it: *const Interp) bool {
    if (!precise or !supported) return false;
    const root = it.heapRoot();
    return root.gc.on and it.gc.scope != 0 and it.nest != 0 and isClean(it);
}

test "scanTop reads to the top of the running stack on Windows (#2513)" {
    const here = @frameAddress();
    const top = scanTop(here + 128);
    if (comptime @import("builtin").os.tag == .windows) {
        try std.testing.expectEqual(@intFromPtr(std.os.windows.teb().NtTib.StackBase), top);
        try std.testing.expect(top > here + 128);
    } else {
        try std.testing.expectEqual(here + 128, top);
    }
}
