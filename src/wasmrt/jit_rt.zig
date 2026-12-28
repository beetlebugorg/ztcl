//! The runtime of the JIT tier of the wasm engine, for each backend
//! (`jit_x64.zig`, `jit_a64.zig`): the context of a run, the trap codes,
//! the helper functions that the machine code calls, the executable
//! region, and `run`.
//!
//! The machine code keeps the frame layout of the interpreter: the
//! locals and the operands are the 64-bit slots of `Store.stack`. A call
//! to an import, an instruction that a backend does not write itself, and
//! the slow paths go to the helpers here, which run the code of
//! `exec.zig` (`simple`), so the tiers give the same results, the same
//! traps, and the same NaN bits. A helper returns 0, or the code of a
//! trap (`codeOf`), and the machine code jumps to its trap exit, which
//! restores the stack pointer of the entry and returns the code.
//!
//! The region is `src/jit/mem.zig`: W^X pages on Linux and Windows, and
//! `MAP_JIT` with the write switch of each thread and the flush of the
//! instruction cache on arm64 macOS.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const jmem = @import("../jit/mem.zig");
const mod = @import("module.zig");
const exec = @import("exec.zig");

/// The calling convention of the entry and the helpers: System V on
/// x86-64, also on Windows, where Zig saves rsi, rdi, and xmm6 to xmm15
/// around such a call (`jit.cc` of the Tcl JIT); AAPCS64 on arm64.
pub const jcc = @import("../jit.zig").cc;

pub const Ctx = extern struct {
    st_base: u64 = 0,
    st_end: u64 = 0,
    mem_base: u64 = 0,
    mem_len: u64 = 0,
    units: u64 = 0,
    depth: u64 = 0,
    max_depth: u64 = 0,
    saved_rsp: u64 = 0,
    rsp_limit: u64 = 0,
    frame_off: u64 = 0,
    store: u64 = 0,
    inst: u64 = 0,
    globals: u64 = 0,
    /// The references of table 0, for the inline caches of call_indirect.
    /// `tab_len` is 0 when the instance has no caches.
    tab_ptr: u64 = 0,
    tab_len: u64 = 0,
    /// The caches of the instance (`Instance.jit_ic`), and the cache of
    /// the call_indirect that calls `hIndirect`.
    ic: u64 = 0,
    ic_site: u64 = 0,
    /// The trap exit of code with no bounds checks on a memory with
    /// guard pages, or 0: the fault handler of `guard.zig` goes there.
    trap_pc: u64 = 0,
};

pub const off = struct {
    pub const st_base = @offsetOf(Ctx, "st_base");
    pub const st_end = @offsetOf(Ctx, "st_end");
    pub const mem_base = @offsetOf(Ctx, "mem_base");
    pub const mem_len = @offsetOf(Ctx, "mem_len");
    pub const units = @offsetOf(Ctx, "units");
    pub const depth = @offsetOf(Ctx, "depth");
    pub const max_depth = @offsetOf(Ctx, "max_depth");
    pub const saved_rsp = @offsetOf(Ctx, "saved_rsp");
    pub const rsp_limit = @offsetOf(Ctx, "rsp_limit");
    pub const frame_off = @offsetOf(Ctx, "frame_off");
    pub const globals = @offsetOf(Ctx, "globals");
    pub const tab_ptr = @offsetOf(Ctx, "tab_ptr");
    pub const tab_len = @offsetOf(Ctx, "tab_len");
    pub const ic = @offsetOf(Ctx, "ic");
    pub const ic_site = @offsetOf(Ctx, "ic_site");
};

/// The code of one module.
pub const Code = struct {
    entry: *const fn (ctx: *Ctx, f: usize) callconv(jcc) u64,
    funcs: []usize,
    /// The count of the call_indirect sites of table 0 with a cache.
    n_ic: u32 = 0,
    /// True when the code has no bounds checks: it runs only on a memory
    /// with guard pages (`guard.zig`).
    guarded: bool = false,
    /// The address of the trap exit, which takes the trap code in rax or
    /// x0.
    trap_pc: usize = 0,
};

/// True when `code` can run on the memory of `inst`: code with bounds
/// checks runs on each memory, and code without them needs guard pages.
pub fn fits(code: *const Code, inst: *const exec.Instance) bool {
    if (!code.guarded) return true;
    return inst.mems.len == 0 or inst.mems[0].guarded;
}

// ---- Trap codes ----

const traps = [_]anyerror{
    error.Unreachable,          error.DivByZero,        error.IntOverflow,      error.InvalidConversion,
    error.OutOfBoundsMemory,    error.OutOfBoundsTable, error.UndefinedElement, error.UninitializedElement,
    error.IndirectCallMismatch, error.StackExhausted,   error.ComputeLimit,     error.InstanceDeleted,
    error.Exit,                 error.OutOfMemory,      error.HostError,
};

pub fn codeOf(e: anyerror) u64 {
    for (traps, 0..) |t, i| if (t == e) return i + 1;
    return 15;
}

pub fn errorOf(code: u64) exec.Error {
    return switch (code) {
        1 => error.Unreachable,
        2 => error.DivByZero,
        3 => error.IntOverflow,
        4 => error.InvalidConversion,
        5 => error.OutOfBoundsMemory,
        6 => error.OutOfBoundsTable,
        7 => error.UndefinedElement,
        8 => error.UninitializedElement,
        9 => error.IndirectCallMismatch,
        10 => error.StackExhausted,
        11 => error.ComputeLimit,
        12 => error.InstanceDeleted,
        13 => error.Exit,
        14 => error.OutOfMemory,
        else => error.HostError,
    };
}

pub const T = struct {
    pub const unreachable_ = 1;
    pub const oob = 5;
    pub const stack = 10;
    pub const compute = 11;
};

// ---- Helpers ----

pub fn storeOf(c: *Ctx) *exec.Store {
    return @ptrFromInt(c.store);
}

pub fn instOf(c: *Ctx) *exec.Instance {
    return @ptrFromInt(c.inst);
}

/// Copies the state that a helper can change back into the context.
pub fn refresh(c: *Ctx) void {
    const s = storeOf(c);
    c.st_base = @intFromPtr(s.stack.ptr);
    c.st_end = @intFromPtr(s.stack.ptr + s.stack.len);
    const inst = instOf(c);
    if (inst.mems.len > 0) {
        c.mem_base = @intFromPtr(inst.mems[0].bytes.ptr);
        c.mem_len = inst.mems[0].bytes.len;
    }
    if (c.ic != 0 and inst.tables.len > 0) {
        c.tab_ptr = @intFromPtr(inst.tables[0].refs.items.ptr);
        c.tab_len = inst.tables[0].refs.items.len;
    }
}

/// Runs one instruction of `exec.simple` on the slots of the frame.
pub fn hSimple(c: *Ctx, frame_off: u64, ins: *const mod.Ins, h: u64) callconv(jcc) u64 {
    const s = storeOf(c);
    const fp: usize = @intCast(frame_off / 8);
    defer refresh(c);
    _ = exec.simple(s, instOf(c), s.stack.ptr, fp, fp + @as(usize, @intCast(h)), ins.*) catch |e| return codeOf(e);
    return 0;
}

/// Asks the store for more compute units, when the count of the code is
/// used. Gives the new count, or 0 when the call has to stop. The store
/// lets nothing call into it meanwhile (`Store.asking`), so the frame and
/// the memory of the code stay where they are.
pub fn hMore(c: *Ctx) callconv(jcc) u64 {
    const n = storeOf(c).askUnits();
    if (builtin.is_test and builtin.cpu.arch == .x86_64) poison();
    if (builtin.is_test and builtin.cpu.arch == .aarch64) poisonArm();
    return n;
}

fn poisonArm() void {
    asm volatile (
        \\mov x1, #0x5a5a
        \\mov x2, x1
        \\mov x3, x1
        \\mov x4, x1
        \\mov x5, x1
        \\mov x6, x1
        \\mov x7, x1
        \\mov x8, x1
        \\mov x9, x1
        \\mov x10, x1
        \\mov x11, x1
        \\mov x12, x1
        \\mov x13, x1
        \\mov x14, x1
        \\mov x15, x1
        \\mov x16, x1
        \\mov x17, x1
        \\dup v0.2d, x1
        \\dup v1.2d, x1
        \\dup v2.2d, x1
        \\dup v3.2d, x1
        \\dup v4.2d, x1
        \\dup v5.2d, x1
        \\dup v6.2d, x1
        \\dup v7.2d, x1
        \\dup v16.2d, x1
        \\dup v17.2d, x1
        \\dup v18.2d, x1
        \\dup v19.2d, x1
        \\dup v20.2d, x1
        \\dup v21.2d, x1
        \\dup v22.2d, x1
        \\dup v23.2d, x1
        \\dup v24.2d, x1
        \\dup v25.2d, x1
        \\dup v26.2d, x1
        \\dup v27.2d, x1
        \\dup v28.2d, x1
        \\dup v29.2d, x1
        \\dup v30.2d, x1
        \\dup v31.2d, x1
        ::: .{ .x1 = true, .x2 = true, .x3 = true, .x4 = true, .x5 = true, .x6 = true, .x7 = true, .x8 = true, .x9 = true, .x10 = true, .x11 = true, .x12 = true, .x13 = true, .x14 = true, .x15 = true, .x16 = true, .x17 = true, .v0 = true, .v1 = true, .v2 = true, .v3 = true, .v4 = true, .v5 = true, .v6 = true, .v7 = true, .v16 = true, .v17 = true, .v18 = true, .v19 = true, .v20 = true, .v21 = true, .v22 = true, .v23 = true, .v24 = true, .v25 = true, .v26 = true, .v27 = true, .v28 = true, .v29 = true, .v30 = true, .v31 = true });
}

/// For the tests: writes each register that a call can change, so the code
/// that asks for units fails a test when it does not keep one of them.
fn poison() void {
    asm volatile (
        \\movq $0x5a5a5a5a5a5a5a5a, %%rcx
        \\movq %%rcx, %%rdx
        \\movq %%rcx, %%rsi
        \\movq %%rcx, %%rdi
        \\movq %%rcx, %%r8
        \\movq %%rcx, %%r9
        \\movq %%rcx, %%r10
        \\movq %%rcx, %%r11
        \\pcmpeqd %%xmm0, %%xmm0
        \\pcmpeqd %%xmm1, %%xmm1
        \\pcmpeqd %%xmm2, %%xmm2
        \\pcmpeqd %%xmm3, %%xmm3
        \\pcmpeqd %%xmm4, %%xmm4
        \\pcmpeqd %%xmm5, %%xmm5
        \\pcmpeqd %%xmm6, %%xmm6
        \\pcmpeqd %%xmm7, %%xmm7
        \\pcmpeqd %%xmm8, %%xmm8
        \\pcmpeqd %%xmm9, %%xmm9
        \\pcmpeqd %%xmm10, %%xmm10
        \\pcmpeqd %%xmm11, %%xmm11
        \\pcmpeqd %%xmm12, %%xmm12
        \\pcmpeqd %%xmm13, %%xmm13
        \\pcmpeqd %%xmm14, %%xmm14
        \\pcmpeqd %%xmm15, %%xmm15
        ::: .{ .rcx = true, .rdx = true, .rsi = true, .rdi = true, .r8 = true, .r9 = true, .r10 = true, .r11 = true, .xmm0 = true, .xmm1 = true, .xmm2 = true, .xmm3 = true, .xmm4 = true, .xmm5 = true, .xmm6 = true, .xmm7 = true, .xmm8 = true, .xmm9 = true, .xmm10 = true, .xmm11 = true, .xmm12 = true, .xmm13 = true, .xmm14 = true, .xmm15 = true });
}

/// Makes room for `need` slots from the frame.
pub fn hGrow(c: *Ctx, frame_off: u64, need: u64) callconv(jcc) u64 {
    const s = storeOf(c);
    defer refresh(c);
    s.ensureStack(@intCast(frame_off / 8 + need)) catch |e| return codeOf(e);
    return 0;
}

/// Calls an imported function, as the interpreter does.
pub fn hCall(c: *Ctx, frame_off: u64, ins: *const mod.Ins, h: u64) callconv(jcc) u64 {
    const s = storeOf(c);
    defer refresh(c);
    const addr = instOf(c).funcs[ins.a];
    callOther(s, addr, @intCast(frame_off / 8 + h)) catch |e| return codeOf(e);
    return 0;
}

/// A call of the function `addr` with its arguments below `top`, through
/// the store. The results go where the arguments were.
fn callOther(s: *exec.Store, addr: u32, top: usize) exec.Error!void {
    const f = &s.funcs.items[addr];
    const np = mod.slots(f.type.params);
    const nr = mod.slots(f.type.results);
    var abuf: [16]u64 = undefined;
    var rbuf: [16]u64 = undefined;
    const args = if (np <= 16) abuf[0..np] else try s.gpa.alloc(u64, np);
    defer if (np > 16) s.gpa.free(args);
    const res = if (nr <= 16) rbuf[0..nr] else try s.gpa.alloc(u64, nr);
    defer if (nr > 16) s.gpa.free(res);
    @memcpy(args, s.stack[top - np .. top]);
    const saved = s.sp;
    s.sp = top - np;
    defer s.sp = saved;
    switch (f.kind) {
        .host => |hf| {
            try s.tickPub();
            try hf.call(hf.ctx, s, args, res);
        },
        .wasm => try s.invoke(addr, args, res),
    }
    try s.ensureStack(top - np + nr);
    @memcpy(s.stack[top - np .. top - np + nr], res);
}

/// `call_indirect`: gives 0 after a call through the store, a trap code
/// below 64, or the address of the code of a function of this instance.
pub fn hIndirect(c: *Ctx, frame_off: u64, ins: *const mod.Ins, h: u64) callconv(jcc) u64 {
    const s = storeOf(c);
    defer refresh(c);
    const inst = instOf(c);
    const top: usize = @intCast(frame_off / 8 + h);
    const i: u32 = @truncate(s.stack[top - 1]);
    const tab = inst.tables[@intCast(ins.b)];
    if (i >= tab.refs.items.len) return codeOf(error.UndefinedElement);
    const r = tab.refs.items[i];
    if (r == 0) return codeOf(error.UninitializedElement);
    const callee: u32 = @intCast(r - 1);
    const f = &s.funcs.items[callee];
    if (!f.type.subOf(&inst.module.types[ins.a])) return codeOf(error.IndirectCallMismatch);
    if (f.kind == .wasm and f.kind.wasm.inst == inst) {
        const code: *const Code = @ptrCast(@alignCast(inst.module.jit.?));
        const idx = (@intFromPtr(f.kind.wasm.func) - @intFromPtr(inst.module.funcs.ptr)) / @sizeOf(mod.Func);
        // The cache of the site: the next call with the same reference
        // jumps to the code without this helper. The reference is the
        // address of the function in the store, so the type and the
        // instance stay the same for it.
        if (c.ic != 0 and ins.b == 0) {
            const e: [*]u64 = @ptrFromInt(c.ic + 16 * c.ic_site);
            e[0] = r;
            e[1] = code.funcs[idx];
        }
        return code.funcs[idx];
    }
    if (f.kind == .wasm and f.kind.wasm.inst.dead) return codeOf(error.InstanceDeleted);
    callOther(s, callee, top - 1) catch |e| return codeOf(e);
    return 0;
}

var the_region: ?jmem.Region = null;
var region_mutex: std.atomic.Mutex = .unlocked;
/// The region when the system gives none: stopped, so each `append`
/// gives null and the module runs in the interpreter.
var dead_region: jmem.Region = .{ .base = undefined, .limit = 0, .page = 1, .stopped = true };

/// The executable region of the wasm JIT, for the process: 1 GiB of
/// address space, which the code fills page by page.
pub fn region() *jmem.Region {
    if (the_region == null) the_region = jmem.Region.init(1 << 30);
    return if (the_region) |*r| r else &dead_region;
}

pub fn lock() void {
    while (!region_mutex.tryLock()) {}
}

pub fn unlock() void {
    region_mutex.unlock();
}

pub fn freeCode(gpa: std.mem.Allocator, c: *Code) void {
    gpa.free(c.funcs);
    gpa.destroy(c);
}

/// Runs function `idx` of the module of `inst` in the JIT code. The
/// arguments are on top of the stack, and the results replace them.
pub fn run(s: *exec.Store, code: *const Code, inst: *exec.Instance, idx: usize) exec.Error!void {
    const f = &inst.module.funcs[idx];
    var ctx: Ctx = .{
        .units = @intFromPtr(s.units),
        .max_depth = s.max_frames,
        .store = @intFromPtr(s),
        .inst = @intFromPtr(inst),
        .globals = @intFromPtr(inst.globals.ptr),
        .frame_off = (s.sp - f.nparams) * 8,
    };
    // The native stack: the frames of the JIT use 32 bytes for each call,
    // so the maximum of frames needs 640,000 bytes. Nested runs share the
    // limit of the outermost run.
    const here = @frameAddress();
    const outer = s.jit_rsp_limit == 0;
    if (outer) s.jit_rsp_limit = here -| (1 << 20);
    defer if (outer) {
        s.jit_rsp_limit = 0;
    };
    ctx.rsp_limit = s.jit_rsp_limit;
    // The inline caches: two words for each site, and no cache when the
    // allocation fails.
    if (code.n_ic > 0 and inst.jit_ic.len == 0) {
        if (s.gpa.alloc(u64, 2 * @as(usize, code.n_ic))) |ic| {
            @memset(ic, std.math.maxInt(u64));
            inst.jit_ic = ic;
        } else |_| {}
    }
    if (inst.jit_ic.len > 0) ctx.ic = @intFromPtr(inst.jit_ic.ptr);
    if (code.guarded) ctx.trap_pc = code.trap_pc;
    refresh(&ctx);
    const rc = code.entry(&ctx, code.funcs[idx]);
    if (rc != 0) return errorOf(rc);
    s.sp = @intCast(ctx.frame_off / 8 + f.nresults);
}
