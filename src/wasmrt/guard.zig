//! Guard pages for the linear memories of WebAssembly. The embedder
//! turns them on for the process with `enable`, or with `want` at the
//! first memory that can have them. They are off by default: a library
//! installs no signal handler unless its embedder asks. A program that
//! only wants them has no handler and no region for the code of the wasm
//! JIT before it makes such a memory.
//!
//! With guard pages on, a memory of 32-bit addresses and pages of 64 KiB
//! is the start of a reservation of 8 GiB (`span`). Only the pages of
//! its size can be read and written. The other pages have no access. An
//! address of the JIT code is a 32-bit index plus an offset below 2 GiB,
//! so each access falls inside the reservation, and an access past the
//! size faults. The JIT code then needs no bounds check (`jit_x64.zig`,
//! `jit_a64.zig`), and a grow moves no byte.
//!
//! The fault handler takes SIGSEGV and SIGBUS. When the program counter
//! is in the region of the wasm JIT and the fault address is in the
//! reservation of the memory of the run, the handler makes the machine
//! code go to its trap exit (`Ctx.trap_pc`) with the trap code of an out
//! of bounds access in the register of the trap code (rax on x86-64, x0
//! on arm64). The context register of the JIT code (rbx, x19) gives the
//! run. Each other fault goes to the handler that was there before.
//!
//! The layouts of `ucontext_t` and `siginfo_t` follow the definitions of
//! the Zig standard library (`std/debug/cpu_context.zig`, MIT license).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const posix = std.posix;
const linux = std.os.linux;
const jit = @import("jit.zig");
const rt = @import("jit_rt.zig");

const os = builtin.os.tag;
const arch = builtin.cpu.arch;

/// True on a system where this file has a fault handler: Linux on
/// x86-64 and arm64, and arm64 macOS, with the JIT.
pub const supported = jit.supported and (os == .linux or (os == .macos and arch == .aarch64)) and
    (arch == .x86_64 or arch == .aarch64);

/// The bytes of a reservation: a 32-bit index plus an offset below 2 GiB
/// stays below 6 GiB.
pub const span: usize = 8 << 30;

var on = std.atomic.Value(bool).init(false);
var wanted = std.atomic.Value(bool).init(false);
var enable_lock: std.atomic.Mutex = .unlocked;
var code_lo: usize = 0;
var code_hi: usize = 0;
var old_segv: posix.Sigaction = undefined;
var old_bus: posix.Sigaction = undefined;

/// True after a successful `enable`.
pub fn active() bool {
    if (comptime !supported) return false;
    return on.load(.acquire);
}

/// Turns on guard pages later: at the first memory that can have them.
pub fn want() void {
    if (comptime !supported) return;
    wanted.store(true, .release);
}

/// True when a new memory gets guard pages. After `want`, the first call
/// turns them on. When the system refuses, no later call asks again, and
/// each memory gets bounds checks.
pub fn ready() bool {
    if (comptime !supported) return false;
    if (on.load(.acquire)) return true;
    // Another thread can have turned them on between the two looks.
    if (!wanted.load(.acquire)) return on.load(.acquire);
    const ok = enable();
    wanted.store(false, .release);
    return ok;
}

/// Turns on guard pages for the process: installs the fault handler.
/// Gives false when the system has no form of them here, or no region
/// for the JIT. A memory made before the call stays without guard
/// pages, and its instances run their JIT code with bounds checks.
pub fn enable() bool {
    if (comptime !supported) return false;
    while (!enable_lock.tryLock()) {}
    defer enable_lock.unlock();
    if (on.load(.acquire)) return true;
    rt.lock();
    const r = rt.region();
    rt.unlock();
    if (r.limit == 0 or r.stopped) return false;
    code_lo = @intFromPtr(r.base);
    code_hi = code_lo + r.limit;
    var act: posix.Sigaction = .{ .handler = .{ .sigaction = onFault }, .mask = posix.sigemptyset(), .flags = posix.SA.SIGINFO | posix.SA.ONSTACK };
    posix.sigaction(.SEGV, &act, &old_segv);
    posix.sigaction(.BUS, &act, &old_bus);
    on.store(true, .release);
    return true;
}

/// A new reservation with the first `bytes` readable and writable, or
/// null when the system gives none.
pub fn reserve(bytes: usize) ?[]u8 {
    if (comptime !supported) return null;
    if (bytes > span) return null;
    const p: [*]u8 = if (comptime os == .linux) blk: {
        const rc = linux.mmap(null, span, .{}, .{ .TYPE = .PRIVATE, .ANONYMOUS = true, .NORESERVE = true }, -1, 0);
        if (linux.errno(rc) != .SUCCESS) return null;
        break :blk @ptrFromInt(rc);
    } else blk: {
        const q = std.c.mmap(null, span, .{}, .{ .TYPE = .PRIVATE, .ANONYMOUS = true, .NORESERVE = true }, -1, 0);
        if (q == std.c.MAP_FAILED) return null;
        break :blk @ptrCast(q);
    };
    if (bytes > 0 and !open(p, 0, bytes)) {
        free(p[0..0]);
        return null;
    }
    return p[0..bytes];
}

/// Makes the bytes from `old` to `new` of the reservation at `p`
/// readable and writable. Their pages are zero.
pub fn grow(p: [*]u8, old: usize, new: usize) bool {
    if (comptime !supported) return false;
    if (new > span) return false;
    return open(p, old, new);
}

fn open(p: [*]u8, from: usize, to: usize) bool {
    // Each size is a multiple of 64 KiB, so of the page of the system.
    if (to <= from) return true;
    if (comptime os == .linux) {
        return linux.errno(linux.mprotect(p + from, to - from, .{ .READ = true, .WRITE = true })) == .SUCCESS;
    } else {
        return std.c.mprotect(@ptrCast(@alignCast(p + from)), to - from, .{ .READ = true, .WRITE = true }) == 0;
    }
}

/// Frees the reservation of the memory `bytes`.
pub fn free(bytes: []u8) void {
    if (comptime !supported) return;
    if (comptime os == .linux) {
        _ = linux.munmap(bytes.ptr, span);
    } else {
        _ = std.c.munmap(@ptrCast(@alignCast(bytes.ptr)), span);
    }
}

// ---- The fault handler ----

/// The registers of a signal that the handler reads and writes.
const Regs = switch (os) {
    .linux => switch (arch) {
        .x86_64 => extern struct {
            _flags: usize,
            _link: usize,
            _stack: [3]usize,
            r8: u64,
            r9: u64,
            r10: u64,
            r11: u64,
            r12: u64,
            r13: u64,
            r14: u64,
            r15: u64,
            rdi: u64,
            rsi: u64,
            rbp: u64,
            rbx: u64,
            rdx: u64,
            rax: u64,
            rcx: u64,
            rsp: u64,
            rip: u64,
        },
        .aarch64 => extern struct {
            _flags: usize,
            _link: usize,
            _stack: [3]usize,
            _sigmask: u64,
            _unused: [120]u8,
            _fault_address: u64 align(16),
            x: [30]u64,
            lr: u64,
            sp: u64,
            pc: u64,
        },
        else => void,
    },
    // arm64 macOS: `uc_mcontext` is a pointer at byte 48 of the
    // `ucontext_t`.
    else => extern struct {
        _far: u64 align(16),
        _esr: u64,
        x: [30]u64,
        lr: u64,
        sp: u64,
        pc: u64,
    },
};

fn regsOf(uc: *anyopaque) *Regs {
    if (comptime os == .linux) return @ptrCast(@alignCast(uc));
    const words: [*]const usize = @ptrCast(@alignCast(uc));
    return @ptrFromInt(words[6]);
}

/// The fault address of `siginfo_t`: byte 16 on Linux, byte 24 on macOS.
fn faultAddr(info: *const posix.siginfo_t) usize {
    const bytes: [*]const u8 = @ptrCast(info);
    const at: usize = if (comptime os == .linux) 16 else 24;
    return std.mem.readInt(usize, bytes[at..][0..@sizeOf(usize)], builtin.cpu.arch.endian());
}

fn onFault(sig: posix.SIG, info: *const posix.siginfo_t, uc: ?*anyopaque) callconv(.c) void {
    if (uc) |u| {
        const r = regsOf(u);
        const pc: usize = if (comptime arch == .x86_64) r.rip else r.pc;
        if (pc >= code_lo and pc < code_hi) {
            const ctx: *const rt.Ctx = @ptrFromInt(if (comptime arch == .x86_64) r.rbx else r.x[19]);
            const addr = faultAddr(info);
            if (ctx.trap_pc != 0 and addr -% ctx.mem_base < span) {
                if (comptime arch == .x86_64) {
                    r.rax = rt.T.oob;
                    r.rip = ctx.trap_pc;
                } else {
                    r.x[0] = rt.T.oob;
                    r.pc = ctx.trap_pc;
                }
                return;
            }
        }
    }
    chain(sig, info, uc);
}

/// Gives a fault that is not a trap to the handler before this one.
fn chain(sig: posix.SIG, info: *const posix.siginfo_t, uc: ?*anyopaque) void {
    const old = if (sig == .BUS) &old_bus else &old_segv;
    if (old.flags & posix.SA.SIGINFO != 0) {
        if (old.handler.sigaction) |f| return f(sig, info, uc);
    }
    const h = old.handler.handler;
    if (h == posix.SIG.DFL or h == posix.SIG.IGN) {
        // The default action: the fault comes again at the return and
        // ends the process.
        var dfl: posix.Sigaction = .{ .handler = .{ .handler = posix.SIG.DFL }, .mask = posix.sigemptyset(), .flags = 0 };
        posix.sigaction(sig, &dfl, null);
        return;
    }
    if (h) |f| f(sig);
}
