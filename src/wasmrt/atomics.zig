//! The threads of WebAssembly: the atomic instructions after the prefix
//! 0xFE, and the wait and notify of a shared memory.
//!
//! `compileFe` checks the operands of each instruction on the stack of
//! `Compiler` and writes one instruction, `op.fe` plus the opcode. A
//! load, store, read-modify-write, and compare-exchange has a width of
//! 1, 2, 4, or 8 bytes, in a group of 7 forms: i32, i64, i32 8u, i32
//! 16u, i64 8u, i64 16u, and i64 32u. Its alignment must be its width.
//!
//! `run` finds the address in the memory, traps when it is out of
//! bounds or not a multiple of the width, and runs the instruction
//! with an atomic operation of the CPU on the bytes of the memory.
//!
//! A wait and a notify meet in one table of waiters for the process,
//! under one lock. A wait reads the value under the lock, so a notify
//! after the store of another thread finds it. It then sleeps on its own
//! event until a notify takes it from the table or its time ends. The
//! table holds the address of the byte in the memory, so two modules on
//! one shared memory meet. A memory that is not shared has no other
//! thread: a wait traps and a notify wakes none.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const mod = @import("module.zig");
const exec = @import("exec.zig");
const thread = @import("../thread.zig");
const Compiler = mod.Compiler;
const DecodeError = mod.DecodeError;
const ValType = mod.ValType;
const Ins = mod.Ins;
const op = mod.op;
const I = ValType.i32;
const L = ValType.i64;

/// The width in bytes and the type of each form of a group of 7.
const widths = [7]u8{ 4, 8, 1, 2, 1, 2, 4 };
const types = [7]ValType{ I, L, I, I, L, L, L };

/// The form of a load, store, or read-modify-write, from its opcode.
fn form(sub: u32) usize {
    return if (sub < 0x1e) (sub - 0x10) % 7 else (sub - 0x1e) % 7;
}

/// The width in bytes of an access of opcode `sub`.
fn width(sub: u32) u8 {
    return switch (sub) {
        0x00, 0x01 => 4,
        0x02 => 8,
        else => widths[form(sub)],
    };
}

/// The opcodes after 0xFE.
pub fn compileFe(k: *Compiler) DecodeError!void {
    const r = k.r;
    const sub = try r.u32_();
    if (sub > 0x4e or (sub > 0x03 and sub < 0x10)) return r.fail("illegal opcode");
    k.c.m.features.threads = true;
    const code: u16 = @intCast(op.fe + sub);
    if (sub == 0x03) {
        if (try r.byte() != 0) return r.fail("malformed atomic fence");
        return k.emit(.{ .op = code });
    }
    const n = width(sub);
    const ma = try k.memarg(std.math.log2_int(u8, n));
    if (ma.align_ != std.math.log2_int(u8, n)) return k.err("atomic alignment must be natural");
    switch (sub) {
        0x00 => {
            try k.pop(I);
            try k.pop(ma.addr);
            try k.pushT(I);
        },
        0x01, 0x02 => {
            try k.pop(L);
            try k.pop(if (sub == 0x01) I else L);
            try k.pop(ma.addr);
            try k.pushT(I);
        },
        0x10...0x16 => {
            try k.pop(ma.addr);
            try k.pushT(types[form(sub)]);
        },
        0x17...0x1d => {
            try k.pop(types[form(sub)]);
            try k.pop(ma.addr);
        },
        0x1e...0x47 => {
            const t = types[form(sub)];
            try k.pop(t);
            try k.pop(ma.addr);
            try k.pushT(t);
        },
        else => {
            const t = types[form(sub)];
            try k.pop(t);
            try k.pop(t);
            try k.pop(ma.addr);
            try k.pushT(t);
        },
    }
    try k.emit(.{ .op = code, .a = ma.mem, .b = ma.off });
}

/// The bytes of an atomic access of `n` bytes: out of bounds, then not
/// aligned, traps.
fn at(m: *const exec.Memory, base: u64, off: u64, n: u8) exec.Trap![*]u8 {
    const p = try m.at(base, off, n);
    if (@intFromPtr(p) - @intFromPtr(m.bytes.ptr) & (n - 1) != 0) return error.UnalignedAtomic;
    return p;
}

fn Uint(comptime n: u8) type {
    return @Int(.unsigned, @as(u16, n) * 8);
}

/// Runs the instruction `ins` of `op.fe` on the stack and gives the new
/// `sp`.
pub fn run(s: *exec.Store, inst: *exec.Instance, st: [*]u64, sp_in: usize, ins: Ins) exec.Error!usize {
    var sp = sp_in;
    const sub = ins.op - op.fe;
    if (sub == 0x03) {
        // A fence orders the accesses of this thread.
        _ = @atomicRmw(u32, &fence_word, .Add, 0, .seq_cst);
        return sp;
    }
    const m = inst.mems[ins.a];
    switch (sub) {
        0x00 => {
            sp -= 1;
            const p = try at(m, st[sp - 1], ins.b, 4);
            st[sp - 1] = if (m.shared) notify(p, @truncate(st[sp])) else 0;
        },
        0x01, 0x02 => {
            sp -= 2;
            const n: u8 = if (sub == 0x01) 4 else 8;
            const p = try at(m, st[sp - 1], ins.b, n);
            if (!m.shared) return error.ExpectedShared;
            const want = if (n == 4) st[sp] & 0xffff_ffff else st[sp];
            st[sp - 1] = try wait(s, p, n, want, @bitCast(st[sp + 1]));
        },
        inline 0x10...0x4e => |c| {
            const n = comptime width(c);
            const U = Uint(n);
            switch (c) {
                0x10...0x16 => {
                    const p = try at(m, st[sp - 1], ins.b, n);
                    st[sp - 1] = @atomicLoad(U, @as(*U, @ptrCast(@alignCast(p))), .seq_cst);
                },
                0x17...0x1d => {
                    sp -= 2;
                    const p = try at(m, st[sp], ins.b, n);
                    @atomicStore(U, @as(*U, @ptrCast(@alignCast(p))), @truncate(st[sp + 1]), .seq_cst);
                },
                0x1e...0x47 => {
                    sp -= 1;
                    const p = try at(m, st[sp - 1], ins.b, n);
                    const rmw: std.builtin.AtomicRmwOp = comptime switch ((c - 0x1e) / 7) {
                        0 => .Add,
                        1 => .Sub,
                        2 => .And,
                        3 => .Or,
                        4 => .Xor,
                        else => .Xchg,
                    };
                    const old = @atomicRmw(U, @as(*U, @ptrCast(@alignCast(p))), rmw, @truncate(st[sp]), .seq_cst);
                    st[sp - 1] = old;
                },
                else => {
                    sp -= 2;
                    const p = try at(m, st[sp - 1], ins.b, n);
                    const ptr: *U = @ptrCast(@alignCast(p));
                    // The expected value wraps to the width of the access.
                    const want: U = @truncate(st[sp]);
                    const old = @cmpxchgStrong(U, ptr, want, @truncate(st[sp + 1]), .seq_cst, .seq_cst) orelse want;
                    st[sp - 1] = old;
                },
            }
        },
        else => unreachable,
    }
    return sp;
}

var fence_word: u32 = 0;

// ---- Wait and notify ----

const Waiter = struct {
    addr: usize,
    ev: thread.Event = .{},
    woken: bool = false,
    next: ?*Waiter = null,
};

var lock: thread.Lock = .{};
var waiters: ?*Waiter = null;

/// Waits on the `n` bytes at `p` while they hold `want`, at most
/// `timeout` nanoseconds, or with no end when it is negative. Gives 0
/// when a notify woke it, 1 when the value differs, and 2 at the end of
/// the time.
fn wait(s: *exec.Store, p: [*]u8, n: u8, want: u64, timeout: i64) exec.Error!u64 {
    lock.lock();
    defer lock.unlock();
    const now: u64 = if (n == 4)
        @atomicLoad(u32, @as(*u32, @ptrCast(@alignCast(p))), .seq_cst)
    else
        @atomicLoad(u64, @as(*u64, @ptrCast(@alignCast(p))), .seq_cst);
    if (now != want) return 1;
    if (timeout == 0 or !thread.supported) return 2;
    // The table holds the oldest first.
    var w: Waiter = .{ .addr = @intFromPtr(p) };
    var tail = &waiters;
    while (tail.*) |x| tail = &x.next;
    tail.* = &w;
    const end: ?i96 = if (timeout < 0) null else thread.nowNs() + timeout;
    var stop = false;
    while (!w.woken) {
        // Asks as a loop does, so the stop of a call reaches a wait too.
        // Only a `give` that always has units to give is asked: one with
        // `active` gives a part of counted units, and a wait uses none.
        if (s.more_units) |h| if (h.active == null and h.give(h.ctx) == 0) {
            stop = true;
            break;
        };
        var ns: u64 = thread.slice_ns;
        if (end) |e| {
            const left = e - thread.nowNs();
            if (left <= 0) break;
            ns = @min(ns, @as(u64, @intCast(left)));
        }
        w.ev.wait(&lock, ns);
    }
    if (w.woken) return 0;
    // The time ended: take the waiter from the table.
    var link = &waiters;
    while (link.*) |x| : (link = &x.next) if (x == &w) {
        link.* = x.next;
        break;
    };
    if (stop) return error.ComputeLimit;
    return 2;
}

/// Wakes at most `count` waiters on the address `p`, the oldest first,
/// and gives the count it woke.
fn notify(p: [*]u8, count: u32) u64 {
    lock.lock();
    defer lock.unlock();
    var woke: u64 = 0;
    var link = &waiters;
    while (woke < count) {
        const w = link.* orelse break;
        if (w.addr != @intFromPtr(p)) {
            link = &w.next;
            continue;
        }
        link.* = w.next;
        w.woken = true;
        w.ev.signal();
        woke += 1;
    }
    return woke;
}
