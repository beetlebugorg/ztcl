//! The hooks of the observe service (`observe.zig`) in the interpreter.
//!
//! The service lives above the core, so the core calls it through this
//! table: `Interp.init` and `Interp.initChild` call `added` at their
//! end, and `Interp.deinit` calls `removed` at its start. With no
//! service, each call is one atomic load of a null pointer and one
//! branch, and no hook runs on the path of a command: the service reads
//! the counters of each interpreter from its own thread.
//!
//! The stack of procs and the WebAssembly instances of an interpreter
//! change on its own thread, so the interpreter writes them: the service
//! sets `Slot.want` and the largest number in `counter.trip`, and the
//! next limit check takes the cold path `memPoint`, which calls
//! `publish`. `memPoint` sets `trip` again, so a request costs one visit
//! of the cold path. An idle interpreter makes no check and keeps its
//! last text. The slot is a seqlock: `seq` is odd while the interpreter
//! writes, and `read` copies the text only between two equal even
//! values. The slot lives in the interpreter, so it lives as long as the
//! node of the service.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Interp = @import("interp.zig").Interp;

pub const Hooks = struct {
    ctx: *anyopaque,
    add: *const fn (ctx: *anyopaque, it: *Interp) void,
    remove: *const fn (ctx: *anyopaque, it: *Interp) void,
};

/// The hooks of the running service, or null.
pub var hooks: std.atomic.Value(?*const Hooks) = .init(null);

pub inline fn added(it: *Interp) void {
    if (hooks.load(.acquire)) |h| h.add(h.ctx, it);
}

pub inline fn removed(it: *Interp) void {
    if (hooks.load(.acquire)) |h| h.remove(h.ctx, it);
}

/// Writes one line for each WebAssembly instance of an interpreter into
/// a buffer and gives the bytes written. `wasmrt/cmd.zig` sets it when it
/// installs `ztcl::wasm`, so the core needs no import of the engine.
pub var wasm_lines: ?*const fn (it: *Interp, out: []u8) usize = null;

/// The text that an interpreter publishes for the service.
pub const Slot = struct {
    want: std.atomic.Value(bool) = .init(false),
    seq: std.atomic.Value(u32) = .init(0),
    /// The line in the innermost proc (`Interp.proc_line`).
    line: u32 = 0,
    /// The count of proc frames.
    depth: u32 = 0,
    stack_len: u16 = 0,
    wasm_len: u16 = 0,
    /// The names of the procs, innermost first, each after a newline.
    stack: [512]u8 = undefined,
    /// The lines of `wasm_lines`.
    wasm: [512]u8 = undefined,
};

/// A copy of a slot.
pub const Copy = struct {
    line: u32 = 0,
    depth: u32 = 0,
    stack_len: usize = 0,
    wasm_len: usize = 0,
    stack: [512]u8 = undefined,
    wasm: [512]u8 = undefined,

    pub fn stackText(c: *const Copy) []const u8 {
        return c.stack[0..c.stack_len];
    }

    pub fn wasmText(c: *const Copy) []const u8 {
        return c.wasm[0..c.wasm_len];
    }
};

/// Asks `it` to publish at its next limit check. Another thread calls it.
pub fn request(it: *Interp) void {
    it.observe_slot.want.store(true, .monotonic);
    @atomicStore(usize, &it.counter.trip, std.math.maxInt(usize), .monotonic);
}

/// Writes the stack and the instances of `it` into its slot when the
/// service asked. `memPoint` calls it on the thread of `it`.
pub fn publish(it: *Interp) void {
    const s = &it.observe_slot;
    if (!s.want.load(.monotonic)) return;
    s.want.store(false, .monotonic);
    _ = s.seq.fetchAdd(1, .acq_rel);
    defer _ = s.seq.fetchAdd(1, .release);
    var n: usize = 0;
    var depth: u32 = 0;
    var f = it.frame;
    while (true) {
        if (f.argv.len > 0) {
            depth += 1;
            const name = switch (f.argv[0]) {
                .str => |t| t,
                else => "?",
            };
            if (n + name.len + 1 <= s.stack.len) {
                s.stack[n] = '\n';
                @memcpy(s.stack[n + 1 ..][0..name.len], name);
                n += name.len + 1;
            }
        }
        f = f.parent orelse break;
    }
    s.stack_len = @intCast(n);
    s.depth = depth;
    s.line = it.err.proc_line;
    s.wasm_len = if (wasm_lines) |w| @intCast(w(it, &s.wasm)) else 0;
}

/// Copies the slot of `it`, or gives false when the interpreter wrote it
/// during each try. Another thread calls it while `it` lives.
pub fn read(it: *const Interp, out: *Copy) bool {
    const s = &it.observe_slot;
    for (0..4) |_| {
        const a = s.seq.load(.acquire);
        if (a & 1 != 0) continue;
        out.line = @atomicLoad(u32, &s.line, .monotonic);
        out.depth = @atomicLoad(u32, &s.depth, .monotonic);
        out.stack_len = @min(@atomicLoad(u16, &s.stack_len, .monotonic), s.stack.len);
        out.wasm_len = @min(@atomicLoad(u16, &s.wasm_len, .monotonic), s.wasm.len);
        @memcpy(out.stack[0..out.stack_len], s.stack[0..out.stack_len]);
        @memcpy(out.wasm[0..out.wasm_len], s.wasm[0..out.wasm_len]);
        if (s.seq.load(.acquire) == a) return true;
    }
    return false;
}
