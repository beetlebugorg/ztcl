//! The 6502 back end of the subset compiler, for the C64 and the C128:
//! the profile of the board commands, the code of a checked
//! `front.Program`, the `.prg` file, and a run in the simulator
//! (docs/dev/6502-plan.md).
//!
//! An int has 16 bits on this target. A constant that does not fit is an
//! error of the build; a result that does not fit stops the program with
//! `integer overflow`, as on AVR.
//!
//! The image is the BASIC line `10 SYS N` (board.zig), then the start
//! code at N, the procs, the routines of rt.zig, and the strings of
//! `puts` in PETSCII. The static RAM follows the image: the bytes of the
//! runtime, the globals, and the arrays; the start code clears it. The
//! software stack grows down from the end of the free RAM to the end of
//! the static RAM plus a margin.
//!
//! The code of an expression leaves its value in ACC (zero page). A
//! binary operator computes its left side and pushes it on the software
//! stack, computes its right side, and pops the left side to ACC with
//! the right side in B; a constant right side goes to B with no push. A
//! call pushes the arguments in order and does a JSR; the proc pushes FP,
//! moves SP down by its locals, and points FP at them. A slot is at
//! FP + q: the locals from 0, then the saved FP, then the arguments, the
//! last first. The caller drops the arguments after the return; the
//! result is in ACC. The return addresses are on the 6502 stack, and
//! `enter` checks both stacks.
//!
//! An element of a list or an array, and a compare, is a call of a
//! routine of rt.zig: the code of an element is the JSR and 6 bytes of
//! data. A list of int constants is a table in the image that the
//! routine `copy` puts in the list. A multiply, a divide, or a remainder
//! by a power of two is a shift or a mask.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const enc = @import("enc.zig");
const rt_mod = @import("rt.zig");
const board_mod = @import("board.zig");
const sim = @import("sim.zig");
const nes = @import("nes.zig");
const nes_sim = @import("nes_sim.zig");
const front = @import("../subset/front.zig");

const Asm = enc.Asm;
const Label = enc.Label;
const Rt = rt_mod.Rt;
const Code = rt_mod.Code;
const Board = board_mod.Board;
const Expr = front.Expr;
const Stmt = front.Stmt;

/// The commands of the board, in the order of `profile.builtins`.
pub const Cmd = enum { after, sid_volume, sid_freq, sid_pulse, sid_wave, sid_gate, sid_adsr, sid_filter, sid_note_name, sid_note, peek_at, peek, poke_at, poke, data, raster_at, raster, raster_off, copy, fill, peekw_at, peekw, chr, far, farpeek, farpeekw };

pub const waves = [_][]const u8{ "triangle", "saw", "pulse", "noise" };
const filter_modes = [_][]const u8{ "low", "band", "high" };
const filter_voices = [_][]const u8{ "1", "2", "3" };
const addr_name: front.Name = .{ .parse = addrValue, .range = "-32768 to 65535" };

/// An address of `peek` and `poke` as a literal: 0 to 65535 in decimal,
/// `0x` and hex digits, or a negative int for the same 16 bits. Null when
/// the text is no literal address, so the form of an int takes it; -1
/// when it is out of range.
fn addrValue(text: []const u8) ?i32 {
    // A negative int from -32768 to -1 is the address of its 16 bits, as
    // an int address is.
    if (text.len > 1 and text[0] == '-') {
        const n = std.fmt.parseInt(u32, text[1..], 10) catch |e| return if (e == error.Overflow) -1 else null;
        return if (n == 0 or n > 32768) -1 else @intCast(65536 - n);
    }
    const hex = std.mem.startsWith(u8, text, "0x");
    const digits = if (hex) text[2..] else text;
    if (digits.len == 0) return null;
    const v = std.fmt.parseInt(u32, digits, if (hex) 16 else 10) catch |e| return if (e == error.Overflow) -1 else null;
    return if (v > 65535) -1 else @intCast(v);
}

/// The SID register value of a note name `c4` or `a#3`: octave 0 to 9, in range up to a#7.
/// Null when the text is no name, -1 when the register does not fit 16
/// bits. A4 is 440 Hz, the clock is the PAL clock of the C64.
fn noteValue(text: []const u8) ?i32 {
    if (text.len < 2 or text.len > 3) return null;
    const semi: i32 = switch (text[0]) {
        'c' => 0,
        'd' => 2,
        'e' => 4,
        'f' => 5,
        'g' => 7,
        'a' => 9,
        'b' => 11,
        else => return null,
    };
    const sharp = text.len == 3;
    if (sharp and text[1] != '#') return null;
    const o = text[text.len - 1];
    if (o < '0' or o > '9') return null;
    const n: i32 = 12 * (@as(i32, o - '0') + 1) + semi + @intFromBool(sharp);
    const reg = @round(440.0 * @exp2(@as(f64, @floatFromInt(n - 69)) / 12.0) * 16777216.0 / 985248.0);
    return if (reg > 65535) -1 else @intFromFloat(reg);
}

pub const profile: front.Profile = .{
    .name = "the 6502",
    .array_cmd = "ztcl::board::array",
    .doubles = false,
    .funcs = &.{ .int, .abs, .min, .max },
    .builtins = &.{
        .{ .cmd = "after", .args = &.{.{ .value = .int }}, .usage = "after MS" },
        .{ .cmd = "ztcl::board::sid", .sub = "volume", .args = &.{.{ .value = .int }}, .usage = "ztcl::board::sid volume 0-15" },
        .{ .cmd = "ztcl::board::sid", .sub = "freq", .args = &.{ .{ .value = .int }, .{ .value = .int } }, .usage = "ztcl::board::sid freq VOICE HZ" },
        .{ .cmd = "ztcl::board::sid", .sub = "pulse", .args = &.{ .{ .value = .int }, .{ .value = .int } }, .usage = "ztcl::board::sid pulse VOICE 0-4095" },
        .{ .cmd = "ztcl::board::sid", .sub = "wave", .args = &.{ .{ .value = .int }, .{ .word = &waves } }, .usage = "ztcl::board::sid wave VOICE triangle|saw|pulse|noise" },
        .{ .cmd = "ztcl::board::sid", .sub = "gate", .args = &.{ .{ .value = .int }, .{ .value = .int } }, .usage = "ztcl::board::sid gate VOICE 0|1" },
        .{ .cmd = "ztcl::board::sid", .sub = "adsr", .args = &.{ .{ .value = .int }, .{ .value = .int }, .{ .value = .int }, .{ .value = .int }, .{ .value = .int } }, .usage = "ztcl::board::sid adsr VOICE A D S R" },
        .{ .cmd = "ztcl::board::sid", .sub = "filter", .args = &.{ .{ .flags = &filter_modes }, .{ .value = .int }, .{ .value = .int }, .{ .flags = &filter_voices } }, .usage = "ztcl::board::sid filter low|band|high ... CUTOFF RESONANCE VOICES" },
        .{ .cmd = "ztcl::board::sid", .sub = "note", .args = &.{ .{ .value = .int }, .{ .name = .{ .parse = noteValue, .range = "c0 to a#7" } }, .{ .value = .int } }, .usage = "ztcl::board::sid note VOICE NOTE MS" },
        .{ .cmd = "ztcl::board::sid", .sub = "note", .args = &.{ .{ .value = .int }, .{ .value = .int }, .{ .value = .int } }, .usage = "ztcl::board::sid note VOICE NOTE MS" },
        .{ .cmd = "ztcl::board::peek", .args = &.{.{ .name = addr_name }}, .result = .int, .usage = "ztcl::board::peek ADDR" },
        .{ .cmd = "ztcl::board::peek", .args = &.{.{ .value = .int }}, .result = .int, .usage = "ztcl::board::peek ADDR" },
        .{ .cmd = "ztcl::board::poke", .args = &.{ .{ .name = addr_name }, .{ .value = .int } }, .usage = "ztcl::board::poke ADDR VALUE" },
        .{ .cmd = "ztcl::board::poke", .args = &.{ .{ .value = .int }, .{ .value = .int } }, .usage = "ztcl::board::poke ADDR VALUE" },
        .{ .cmd = "ztcl::board::data", .args = &.{ .{ .name = addr_name }, .bytes }, .usage = "ztcl::board::data ADDR BYTES" },
        .{ .cmd = "ztcl::board::raster", .sub = "on", .args = &.{.{ .name = addr_name }}, .usage = "ztcl::board::raster on TABLE" },
        .{ .cmd = "ztcl::board::raster", .sub = "on", .args = &.{.{ .value = .int }}, .usage = "ztcl::board::raster on TABLE" },
        .{ .cmd = "ztcl::board::raster", .sub = "off", .usage = "ztcl::board::raster off" },
        .{ .cmd = "ztcl::board::copy", .args = &.{ .{ .value = .int }, .{ .value = .int }, .{ .value = .int } }, .usage = "ztcl::board::copy DST SRC COUNT" },
        .{ .cmd = "ztcl::board::fill", .args = &.{ .{ .value = .int }, .{ .value = .int }, .{ .value = .int } }, .usage = "ztcl::board::fill DST COUNT VALUE" },
        .{ .cmd = "ztcl::board::peekw", .args = &.{.{ .name = addr_name }}, .result = .int, .usage = "ztcl::board::peekw ADDR" },
        .{ .cmd = "ztcl::board::peekw", .args = &.{.{ .value = .int }}, .result = .int, .usage = "ztcl::board::peekw ADDR" },
        .{ .cmd = "ztcl::board::chr", .args = &.{ .{ .name = addr_name }, .bytes }, .usage = "ztcl::board::chr ADDR BYTES" },
        .{ .cmd = "ztcl::board::far", .args = &.{ .{ .name = addr_name }, .{ .name = addr_name }, .bytes }, .usage = "ztcl::board::far BANK ADDR BYTES" },
        .{ .cmd = "ztcl::board::farpeek", .args = &.{ .{ .value = .int }, .{ .value = .int } }, .result = .int, .usage = "ztcl::board::farpeek BANK ADDR" },
        .{ .cmd = "ztcl::board::farpeekw", .args = &.{ .{ .value = .int }, .{ .value = .int } }, .result = .int, .usage = "ztcl::board::farpeekw BANK ADDR" },
    },
    .hints = &.{
        .{ .cmd = "vwait", .text = "there is no event loop. Use a while loop with after" },
    },
};

comptime {
    std.debug.assert(profile.builtins.len == std.enums.values(Cmd).len);
}

pub const Image = struct {
    /// The address of the first byte of `bytes`: the load address.
    load: u16,
    /// The address of the start code.
    entry_addr: u16,
    /// An NES cartridge: `bytes` is the PRG ROM, with its mapper and its
    /// CHR ROM.
    nes: bool = false,
    mapper: u8 = 0,
    chr: []const u8 = &.{},
    /// The BASIC line, the code, and the data.
    bytes: []const u8,
    /// The address of the static RAM; its first byte is the status.
    static_addr: u16,
    static_bytes: u32,
    /// The first address of each proc and each routine of the runtime,
    /// in the order of the addresses, for a profile.
    marks: []const Mark = &.{},

    pub const Mark = struct { addr: u16, name: []const u8 };

    pub fn entry(img: Image) u16 {
        return img.entry_addr;
    }

    /// The `.prg` file: the load address, then the bytes. For the NES,
    /// the `.nes` file.
    pub fn prg(img: Image, a: std.mem.Allocator) ![]u8 {
        if (img.nes) return nes.file(a, img.bytes, img.chr, img.mapper);
        const out = try a.alloc(u8, img.bytes.len + 2);
        out[0] = @truncate(img.load);
        out[1] = @intCast(img.load >> 8);
        @memcpy(out[2..], img.bytes);
        return out;
    }
};

pub const Error = error{ Subset, OutOfMemory };

/// The bytes between the static RAM and the lowest point of the stack.
const margin = 64;

/// The least room of the software stack of an NES program, in its 2 KB
/// of RAM.
const nes_stack = 128;

const Frame = struct {
    off: []u8,
    locals: u8,
    exit: Label,
    /// The offset in the static RAM of a static frame, or null for a
    /// frame on the stack.
    base: ?u32 = null,
};

pub const Gen = struct {
    gpa: std.mem.Allocator,
    board: *const Board,
    prog: front.Program,
    diag: *front.Diag,
    a: Asm = undefined,
    rt: Rt = undefined,
    static_l: Label = 0,
    /// The label of the arrays: the static RAM, or the free RAM below
    /// the load address of the board.
    array_l: Label = 0,
    /// The offset in the static RAM of each global and each array.
    global_off: []u32 = &.{},
    /// The address in the zero page of a global, or 0 for none.
    global_zp: []u8 = &.{},
    /// The offset in the static RAM of the copy of the bytes of the zero
    /// page that the globals use.
    zp_save: u32 = 0,
    array_off: []u32 = &.{},
    /// The bytes of ztcl::board::data, with their addresses.
    placed: std.ArrayList(struct { addr: u16, bytes: []const u8 }) = .empty,
    /// The bytes of ztcl::board::chr, with their addresses in the CHR ROM.
    chr_placed: std.ArrayList(struct { addr: u32, bytes: []const u8 }) = .empty,
    /// The bytes of ztcl::board::far, with their banks and addresses.
    far_placed: std.ArrayList(struct { bank: u8, addr: u16, bytes: []const u8 }) = .empty,
    /// The routines of the fixed area of a UxROM cartridge.
    fixed: ?nes.Fixed = null,
    proc_labels: []Label = &.{},
    strings: std.StringArrayHashMapUnmanaged(Label) = .empty,
    frame: Frame = undefined,
    loops: std.ArrayList(struct { brk: Label, cont: Label }) = .empty,
    line: u32 = 0,
    /// The last stop of an overflow: its line, its offset in the code,
    /// and its label.
    ovf_stop: ?struct { line: u32, at: usize, label: Label } = null,
    /// The conditional jumps, in the order of the code. The first pass
    /// writes each as an inverted branch over a JMP, and keeps the
    /// label and the address of the JMP. The second pass writes a
    /// short branch for each jump whose target was in reach of a
    /// branch: the code only gets smaller, so it stays in reach.
    sites: std.ArrayList(struct { label: Label, at: u32 }) = .empty,
    short: ?[]const bool = null,
    site_i: u32 = 0,
    /// True in the run of `set` of a constant at the start of the top
    /// level: the start clears each global, so a `set` of 0 there needs
    /// no code. A `set` of another constant there puts the value in the
    /// image, with no code, for a global outside the zero page.
    lead: bool = false,
    /// The values of the globals that the image holds: the offset in the
    /// static RAM and the value.
    inits: std.ArrayList(struct { off: u32, v: u16 }) = .empty,
    /// The index in the run of the last `set` of each global, and the
    /// index of the `set` that `stmt` is at.
    lead_last: []u32 = &.{},
    lead_i: u32 = 0,
    /// The offset in the static RAM of the frame of each proc that is
    /// not recursive, or null.
    frame_at: []?u32 = &.{},

    /// A load or a store of byte `i` of global `id`: in the zero page,
    /// or in the static RAM.
    fn glob(g: *Gen, op: enc.Op, id: u16, i: u1) Error!void {
        const z = g.global_zp[id];
        if (z != 0) return g.o(op, .zp, z + @as(u16, i));
        return g.st(op, .abs, g.global_off[id] + i);
    }

    /// The size of the frame of a proc: the locals, 2 bytes, and the
    /// arguments, as `enter` makes it on the stack.
    fn frameSize(p: anytype) u32 {
        return 2 * @as(u32, @intCast(p.slots.items.len)) + 2;
    }

    /// A proc that no chain of calls leads back to has its frame in the
    /// static RAM: a load of a variable is LDA abs, with no Y and no
    /// (FP),Y, and the call needs no `enter` and no `leave`. Two procs
    /// that can be in one chain of calls have frames that do not
    /// overlap; the others share bytes. The offset of a frame is the
    /// longest chain of frames of its callers, as the overlays of a
    /// linker. The end of the frames, from `at`.
    fn staticFrames(g: *Gen, at: u32) Error!u32 {
        const n = g.prog.procs.len;
        g.frame_at = try g.gpa.alloc(?u32, n);
        @memset(g.frame_at, null);
        const calls = try g.gpa.alloc(std.DynamicBitSetUnmanaged, n);
        const dummy = try g.gpa.alloc(u64, g.prog.globals.len + 1);
        for (g.prog.procs, 0..) |p, i| {
            calls[i] = try .initEmpty(g.gpa, n);
            countStmts(dummy, &calls[i], p.body, 1);
        }
        // A proc is recursive when a call from it leads back to it.
        const seen = try std.DynamicBitSetUnmanaged.initEmpty(g.gpa, n);
        var stack: std.ArrayList(usize) = .empty;
        var rec = try std.DynamicBitSetUnmanaged.initEmpty(g.gpa, n);
        for (0..n) |p| {
            var vis = try seen.clone(g.gpa);
            stack.clearRetainingCapacity();
            var it = calls[p].iterator(.{});
            while (it.next()) |c| try stack.append(g.gpa, c);
            while (stack.pop()) |q| {
                if (q == p) {
                    rec.set(p);
                    break;
                }
                if (vis.isSet(q)) continue;
                vis.set(q);
                var it2 = calls[q].iterator(.{});
                while (it2.next()) |c| try stack.append(g.gpa, c);
            }
        }
        // The offsets: each callee after the frame of each caller.
        const off = try g.gpa.alloc(u32, n);
        @memset(off, 0);
        var changed = true;
        var rounds: usize = 0;
        while (changed and rounds <= n) : (rounds += 1) {
            changed = false;
            for (0..n) |c| {
                const end = off[c] + (if (rec.isSet(c)) 0 else frameSize(g.prog.procs[c]));
                var it = calls[c].iterator(.{});
                while (it.next()) |q| if (off[q] < end) {
                    off[q] = end;
                    changed = true;
                };
            }
        }
        var top = at;
        for (0..n) |p| {
            if (rec.isSet(p) or g.prog.procs[p].slots.items.len == 0) continue;
            g.frame_at[p] = at + off[p];
            top = @max(top, at + off[p] + frameSize(g.prog.procs[p]));
        }
        return top;
    }

    /// Puts the globals with the most uses in the bytes of the zero page
    /// of the board: a use in a loop counts 8 times, in a loop in a loop
    /// 64 times. A global that is the length of a list stays in the
    /// static RAM: the runtime has its address.
    fn zpGlobals(g: *Gen) Error!void {
        const n = g.prog.globals.len;
        g.global_zp = try g.gpa.alloc(u8, n);
        @memset(g.global_zp, 0);
        const lo = g.board.zp_lo;
        const slots = (g.board.zp_hi -| lo) / 2;
        if (slots == 0 or n == 0) return;
        const uses = try g.gpa.alloc(u64, n);
        @memset(uses, 0);
        for (g.prog.procs) |p| countStmts(uses, null, p.body, 1);
        for (g.prog.arrays) |ar| if (ar.len) |l| {
            uses[l] = 0;
        };
        const order = try g.gpa.alloc(u16, n);
        for (order, 0..) |*slot, i| slot.* = @intCast(i);
        std.mem.sort(u16, order, uses, struct {
            fn gt(u: []u64, x: u16, y: u16) bool {
                return u[x] > u[y] or (u[x] == u[y] and x < y);
            }
        }.gt);
        for (order[0..@min(n, slots)], 0..) |id, k| {
            if (uses[id] == 0) break;
            g.global_zp[id] = lo + @as(u8, @intCast(2 * k));
        }
    }

    fn countStmts(uses: []u64, calls: ?*std.DynamicBitSetUnmanaged, body: []const Stmt, w: u64) void {
        for (body) |s| switch (s.k) {
            .set_local => |x| countExpr(uses, calls, x.e, w),
            .set_global => |x| {
                uses[x.id] += w;
                countExpr(uses, calls, x.e, w);
            },
            .set_elem => |x| {
                countExpr(uses, calls, x.index, w);
                countExpr(uses, calls, x.e, w);
            },
            .append => |x| countExpr(uses, calls, x.e, w),
            .@"if" => |x| {
                for (x.arms) |arm| {
                    countExpr(uses, calls, arm.cond, w);
                    countStmts(uses, calls, arm.body, w);
                }
                countStmts(uses, calls, x.els, w);
            },
            .loop => |x| {
                const lw = w *| 8;
                countExpr(uses, calls, x.cond, lw);
                countStmts(uses, calls, x.body, lw);
                countStmts(uses, calls, x.step, lw);
            },
            .brk, .cont => {},
            .ret => |r| if (r) |e| countExpr(uses, calls, e, w),
            .eval => |e| countExpr(uses, calls, e, w),
            .puts => |p| {
                for (p.parts) |part| switch (part) {
                    .text => {},
                    .value => |e| countExpr(uses, calls, e, w),
                };
                if (p.at) |at| for (at) |e| countExpr(uses, calls, e, w);
            },
        };
    }

    /// True when a body has `ztcl::board::raster on`.
    fn rasterStmts(body: []const Stmt) bool {
        for (body) |s| switch (s.k) {
            .set_local => |x| if (rasterExpr(x.e)) return true,
            .set_global => |x| if (rasterExpr(x.e)) return true,
            .set_elem => |x| if (rasterExpr(x.index) or rasterExpr(x.e)) return true,
            .append => |x| if (rasterExpr(x.e)) return true,
            .@"if" => |x| {
                for (x.arms) |arm| if (rasterExpr(arm.cond) or rasterStmts(arm.body)) return true;
                if (rasterStmts(x.els)) return true;
            },
            .loop => |x| if (rasterExpr(x.cond) or rasterStmts(x.body) or rasterStmts(x.step)) return true,
            .brk, .cont => {},
            .ret => |r| if (r) |e| if (rasterExpr(e)) return true,
            .eval => |e| if (rasterExpr(e)) return true,
            .puts => |p| for (p.parts) |part| switch (part) {
                .text => {},
                .value => |e| if (rasterExpr(e)) return true,
            },
        };
        return false;
    }
    fn rasterExpr(x: *const Expr) bool {
        return switch (x.k) {
            .int, .dbl, .local, .global => false,
            .elem => |e| rasterExpr(e.index),
            .un => |u| rasterExpr(u.a),
            .bin => |bn| rasterExpr(bn.a) or rasterExpr(bn.b),
            .cond => |c| for (c) |e| {
                if (rasterExpr(e)) break true;
            } else false,
            .call => |c| for (c.args) |e| {
                if (rasterExpr(e)) break true;
            } else false,
            .builtin => |bi| blk: {
                const c: Cmd = @fromBackingInt(@intCast(bi.id));
                if (c == .raster_at or c == .raster) break :blk true;
                for (bi.args) |e| if (rasterExpr(e)) break :blk true;
                break :blk false;
            },
            .func => |f| for (f.args) |e| {
                if (rasterExpr(e)) break true;
            } else false,
        };
    }

    fn countExpr(uses: []u64, calls: ?*std.DynamicBitSetUnmanaged, x: *const Expr, w: u64) void {
        switch (x.k) {
            .int, .dbl, .local => {},
            .global => |id| uses[id] += w,
            .elem => |e| countExpr(uses, calls, e.index, w),
            .un => |u| countExpr(uses, calls, u.a, w),
            .bin => |bn| {
                countExpr(uses, calls, bn.a, w);
                countExpr(uses, calls, bn.b, w);
            },
            .cond => |c| for (c) |e| countExpr(uses, calls, e, w),
            .call => |c| {
                if (calls) |cs| cs.set(c.proc);
                for (c.args) |e| countExpr(uses, calls, e, w);
            },
            .builtin => |bi| for (bi.args) |e| countExpr(uses, calls, e, w),
            .func => |f| for (f.args) |e| countExpr(uses, calls, e, w),
        }
    }

    fn fail(g: *Gen, comptime fmt: []const u8, args: anytype) Error {
        g.diag.line = g.line;
        g.diag.msg = try std.fmt.allocPrint(g.gpa, fmt, args);
        return error.Subset;
    }

    fn encErr(g: *Gen, err: enc.Error) Error {
        return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            else => g.fail("the code is too large: {s}", .{@errorName(err)}),
        };
    }

    fn o(g: *Gen, op: enc.Op, mode: enc.Mode, v: u16) Error!void {
        g.a.op(op, mode, v) catch |e| return g.encErr(e);
    }
    fn o0(g: *Gen, op: enc.Op) Error!void {
        g.a.op0(op) catch |e| return g.encErr(e);
    }
    fn label(g: *Gen) Error!Label {
        return g.a.newLabel() catch |e| g.encErr(e);
    }
    fn bind(g: *Gen, l: Label) void {
        g.a.bind(l);
    }
    fn jmp(g: *Gen, l: Label) Error!void {
        g.a.jmp(l) catch |e| return g.encErr(e);
    }
    fn branch(g: *Gen, op: enc.Op, l: Label) Error!void {
        g.a.branch(op, l) catch |e| return g.encErr(e);
    }

    fn invert(op: enc.Op) enc.Op {
        return switch (op) {
            .bcc => .bcs,
            .bcs => .bcc,
            .beq => .bne,
            .bne => .beq,
            .bmi => .bpl,
            .bpl => .bmi,
            .bvc => .bvs,
            else => .bvc,
        };
    }

    /// Jumps to `l` when the branch `op` is not taken: a short branch
    /// when the first pass found `l` in reach, else `op` over a JMP.
    fn jumpUnless(g: *Gen, op: enc.Op, l: Label) Error!void {
        const i = g.site_i;
        g.site_i += 1;
        if (g.short) |sh| {
            if (i < sh.len and sh[i]) return g.branch(invert(op), l);
        }
        const skip = try g.label();
        try g.branch(op, skip);
        if (g.short == null) try g.sites.append(g.gpa, .{ .label = l, .at = g.a.here() });
        try g.jmp(l);
        g.bind(skip);
    }

    /// Jumps to `l` when the branch `op` is taken.
    fn jumpIf(g: *Gen, op: enc.Op, l: Label) Error!void {
        return g.jumpUnless(invert(op), l);
    }
    fn rtCall(g: *Gen, r: rt_mod.Routine) Error!void {
        g.rt.call(r) catch |e| return g.encErr(e);
    }
    fn stop(g: *Gen, code: Code) Error!void {
        g.rt.stopAt(code, g.line) catch |e| return g.encErr(e);
    }
    /// An operation on the static RAM at `off`.
    /// The mark of an offset in the free RAM below the load address, in
    /// place of the static RAM: the frames of the procs when they fit.
    const low_tag: u32 = 1 << 24;

    /// The label and the offset of the static offset `off`.
    fn statRef(g: *Gen, off: u32) struct { Label, u32 } {
        return if (off >= low_tag) .{ g.array_l, off - low_tag } else .{ g.static_l, off };
    }

    fn st(g: *Gen, op: enc.Op, mode: enc.Mode, off: u32) Error!void {
        const l, const so = g.statRef(off);
        g.a.opL(op, mode, l, @intCast(so), .word) catch |e| return g.encErr(e);
    }
    fn acc(g: *Gen, i: u8) u16 {
        return g.board.zp.acc + i;
    }
    fn bz(g: *Gen, i: u8) u16 {
        return g.board.zp.b + i;
    }
    fn tz(g: *Gen, i: u8) u16 {
        return g.board.zp.t + i;
    }

    /// ACC = v.
    fn ldAcc(g: *Gen, v: u16) Error!void {
        try g.o(.lda, .imm, v & 0xff);
        try g.o(.sta, .zp, g.acc(0));
        try g.o(.lda, .imm, v >> 8);
        try g.o(.sta, .zp, g.acc(1));
    }

    /// The line of the routines that can stop.
    fn setLine(g: *Gen) Error!void {
        const l: u16 = @intCast(@min(g.line, 0xffff));
        try g.o(.lda, .imm, l & 0xff);
        g.rt.lineOp(.sta, 0) catch |e| return g.encErr(e);
        try g.o(.lda, .imm, l >> 8);
        g.rt.lineOp(.sta, 1) catch |e| return g.encErr(e);
    }

    /// Jumps to `l` when ACC is 0.
    fn jumpIfZero(g: *Gen, l: Label) Error!void {
        try g.o(.lda, .zp, g.acc(0));
        try g.o(.ora, .zp, g.acc(1));
        try g.jumpUnless(.bne, l);
    }

    // ---- The image ----

    pub fn build(g: *Gen) Error!Image {
        const b = g.board;
        const org = b.org();
        g.a = .init(g.gpa, org);
        if (b.nes) {
            g.a.io_lo = 0x2000;
            g.a.io_hi = 0x10000;
        }
        g.static_l = try g.label();
        const limit_l = try g.label();
        g.rt = .{ .a = &g.a, .board = b, .static_l = g.static_l, .limit_l = limit_l };
        // A program with `raster on` on a board with a port at $01 runs
        // with the KERNAL off while the interrupt is on.
        if (b.port_run != 0) for (g.prog.procs) |p| {
            if (rasterStmts(p.body)) g.rt.fast = true;
        };

        // The static RAM: the runtime, the globals, the arrays.
        var at: u32 = rt_mod.static.size;
        g.zp_save = at;
        if (!b.nes) at += b.zp_hi - b.zp_lo;
        try g.zpGlobals();
        const globals_start = at;
        g.global_off = try g.gpa.alloc(u32, g.prog.globals.len);
        for (g.prog.globals, 0..) |gl, i| {
            if (gl.ty != .int) return g.fail("global \"{s}\": doubles are not in the 6502 back end", .{gl.name});
            g.global_off[i] = at;
            at += 2;
        }
        const globals_end = at;
        g.array_off = try g.gpa.alloc(u32, g.prog.arrays.len);
        var arrays_size: u32 = 0;
        for (g.prog.arrays) |ar| arrays_size += ar.size * 2;
        // The arrays, then the frames of the procs, go below the load
        // address when they fit there.
        const low_room: u32 = if (b.low_hi > b.low_lo) b.low_hi - b.low_lo else 0;
        const low = arrays_size > 0 and arrays_size <= low_room;
        const frames_size = try g.staticFrames(0);
        const low_used: u32 = if (low) arrays_size else 0;
        const frames_low = frames_size > 0 and low_used + frames_size <= low_room;
        g.array_l = if (low or frames_low) try g.label() else g.static_l;
        var arr_at: u32 = if (low) 0 else at;
        for (g.prog.arrays, 0..) |ar, i| {
            g.line = ar.line;
            if (ar.ty != .int) return g.fail("array \"{s}\": doubles are not in the 6502 back end", .{ar.name});
            if (ar.size > 0x4000) return g.fail("array \"{s}\" has {d} elements: the most on the 6502 is 16384", .{ ar.name, ar.size });
            g.array_off[i] = arr_at;
            arr_at += ar.size * 2;
        }
        if (!low) at = arr_at;
        if (low or frames_low) g.a.bindAt(g.array_l, b.low_lo);
        for (g.frame_at) |*f| if (f.*) |fo| {
            f.* = if (frames_low) low_tag + low_used + fo else at + fo;
        };
        if (!frames_low) at += frames_size;
        const static_size = at;
        // The software stack goes in the rest of the low RAM when its
        // margin and 256 bytes fit there; it grows down from low_hi.
        const low_all: u32 = low_used + (if (frames_low) frames_size else 0);
        const stack_low = b.low_hi > b.low_lo and low_all + margin + 256 <= low_room;
        // The run of `set` of a constant at the start of the top level.
        g.lead_last = try g.gpa.alloc(u32, g.prog.globals.len);
        @memset(g.lead_last, std.math.maxInt(u32));
        var lead_n: u32 = 0;
        if (g.prog.procs.len > 0) for (g.prog.procs[0].body) |s| {
            if (s.k != .set_global or s.k.set_global.e.k != .int) break;
            const x = s.k.set_global;
            g.line = s.line;
            const v = try g.int16(x.e.k.int);
            // The last `set` of a global in the run gives its value.
            g.lead_last[x.id] = lead_n;
            lead_n += 1;
            if (g.global_zp[x.id] == 0) try g.inits.append(g.gpa, .{ .off = g.global_off[x.id], .v = v });
        };

        for (g.prog.procs) |p| try g.collect(p.body);
        g.proc_labels = try g.gpa.alloc(Label, g.prog.procs.len);
        for (g.proc_labels) |*l| l.* = try g.label();

        // The start: set the port of the ROMs, clear the static RAM, keep
        // the 6502 stack of BASIC, set up the software stack, and the
        // lowercase set. On the NES the reset code sets up the machine
        // and calls the start.
        if (b.nes) {
            // The routines of the fixed area have the same addresses for
            // each handler, so a first layout gives them now.
            if (b.prg_banks > 2) g.fixed = nes.fixedArea(g.gpa, org, 0, g.tz(0), g.acc(0)) catch |e| return g.encErr(e);
            const body = try g.label();
            nes.reset(&g.a, body, if (g.fixed) |f| f.chr_copy else 0) catch |e| return g.encErr(e);
            g.bind(body);
        }
        try g.o0(.cld);
        if (b.port_run != 0) {
            try g.o(.lda, .imm, b.port_run);
            try g.o(.sta, .zp, 1);
        }
        const stack_l = try g.label();
        // With no value other than 0, the start clears the globals.
        for (g.inits.items) |x| {
            if (x.v != 0) break;
        } else g.inits.clearRetainingCapacity();
        if (b.nes) {
            // The ROM cannot hold the globals: the start stores them.
            try g.clearStatic(0, static_size);
            for (g.inits.items) |x| {
                if (x.v & 0xff != 0) {
                    try g.o(.lda, .imm, x.v & 0xff);
                    try g.st(.sta, .abs, x.off);
                }
                if (x.v >> 8 != 0) {
                    try g.o(.lda, .imm, x.v >> 8);
                    try g.st(.sta, .abs, x.off + 1);
                }
            }
            g.inits.clearRetainingCapacity();
        } else if (g.inits.items.len > 0) {
            // The image holds the globals: clear the static RAM before
            // them and after them.
            try g.clearStatic(g.static_l, 0, globals_start);
            try g.clearStatic(g.static_l, globals_end, static_size - globals_end);
        } else try g.clearStatic(g.static_l, 0, static_size);
        if (low or frames_low) try g.clearStatic(g.array_l, 0, low_used + (if (frames_low) frames_size else 0));
        try g.o0(.tsx);
        try g.st(.stx, .abs, rt_mod.static.saved_s);
        if (b.zp_hi > b.zp_lo and !b.nes) {
            // Keep the bytes of the zero page of the globals.
            const l = try g.label();
            try g.o(.ldx, .imm, b.zp_hi - b.zp_lo - 1);
            g.bind(l);
            try g.o(.lda, .zpx, b.zp_lo);
            try g.st(.sta, .absx, g.zp_save);
            try g.o(.lda, .imm, 0);
            try g.o(.sta, .zpx, b.zp_lo);
            try g.o0(.dex);
            try g.branch(.bpl, l);
        }
        for ([_]u8{ b.zp.sp, b.zp.fp }) |z| {
            try g.a_op_l(.lda, stack_l, .lo);
            try g.o(.sta, .zp, z);
            try g.a_op_l(.lda, stack_l, .hi);
            try g.o(.sta, .zp, z + 1);
        }
        if (!b.nes) {
            try g.o(.lda, .imm, 14);
            try g.o(.jsr, .abs, rt_mod.chrout);
        }
        try g.o(.lda, .imm, 14);
        g.rt.chroutCall() catch |e| return g.encErr(e);
        g.a.jsr(g.proc_labels[0]) catch |e| return g.encErr(e);
        try g.st(.ldx, .abs, rt_mod.static.saved_s);
        try g.o0(.txs);
        try g.rtCall(.zp_back);
        if (b.port_end != 0) {
            try g.o(.lda, .imm, b.port_end);
            try g.o(.sta, .zp, 1);
        }
        try g.o0(.rts);

        for (g.prog.procs, 0..) |p, id| {
            if (id != 0 and p.state != .done) continue;
            try g.genProc(@intCast(id));
        }
        g.rt.emitUsed() catch |e| return g.encErr(e);
        // The strings of puts.
        const strings_at = g.a.here();
        for (g.strings.keys(), g.strings.values()) |text, l| {
            g.bind(l);
            for (text) |c| g.a.byte(rt_mod.petscii(c).?) catch |e| return g.encErr(e);
            g.a.byte(0) catch |e| return g.encErr(e);
        }
        var static_addr: u32 = undefined;
        var bytes: []u8 = undefined;
        var chr: []u8 = &.{};
        var nmi_at: u32 = 0;
        if (b.nes) {
            const h = nes.handlers(&g.a, if (g.fixed) |f| f.nmi_exit else 0) catch |e| return g.encErr(e);
            static_addr = b.ram_lo;
            const end = static_addr + static_size;
            g.line = 0;
            if (end + margin + nes_stack > b.ram_end) return g.fail("the static RAM and the stack need {d} bytes, and {s} has {d} from {d}", .{ end + margin + nes_stack - static_addr, b.name, b.ram_end - static_addr, static_addr });
            g.a.bindAt(stack_l, b.ram_end);
            g.a.bindAt(g.static_l, static_addr);
            g.a.bindAt(limit_l, end + margin);
            const code = g.a.finish() catch |e| return g.encErr(e);
            const code_end = org + code.len;
            const code_top: u32 = if (g.fixed != null) nes.fixed else nes.chrout;
            if (code_end > code_top) return g.fail("the code needs {d} bytes, and the PRG ROM of {s} has {d}", .{ code.len, b.name, code_top - org });
            for (g.placed.items) |p| {
                if (p.addr < code_end) return g.fail("the code ends at {d}, and ztcl::board::data at {d} overlaps it", .{ code_end, p.addr });
            }
            bytes = try g.gpa.alloc(u8, 0x10000 - @as(u32, org));
            @memset(bytes, 0xff);
            @memcpy(bytes[0..code.len], code);
            for (g.placed.items) |p| @memcpy(bytes[p.addr - org ..][0..p.bytes.len], p.bytes);
            @memcpy(bytes[nes.chrout - org ..][0..nes.chrout_code.len], &nes.chrout_code);
            nmi_at = g.a.labels.items[h.nmi].?;
            var vectors = [3]u32{ nmi_at, org, g.a.labels.items[h.irq].? };
            if (g.fixed != null) {
                const f = nes.fixedArea(g.gpa, org, @intCast(nmi_at), g.tz(0), g.acc(0)) catch |e| return g.encErr(e);
                @memcpy(bytes[nes.fixed - org ..][0..f.code.len], &f.code);
                @memcpy(bytes[nes.chrout - org ..][0..nes.chrout_code.len], &nes.chrout_code);
                vectors = .{ f.nmi, f.reset, f.irq };
            }
            for (vectors, 0..) |v, i| {
                bytes[0xfffa - org + 2 * i] = @truncate(v);
                bytes[0xfffa - org + 2 * i + 1] = @intCast(v >> 8);
            }
            chr = try g.gpa.alloc(u8, b.chr_size);
            @memset(chr, 0);
            for (g.chr_placed.items) |p| @memcpy(chr[p.addr..][0..p.bytes.len], p.bytes);
            if (b.prg_banks > 2) {
                // The PRG ROM in the order of the banks: bank 0 is
                // $8000 to $BFFF of the image, the last bank is $C000 to
                // $FFFF, and the banks between hold the far data and the
                // tiles.
                const prg = try g.gpa.alloc(u8, @as(usize, b.prg_banks) * 0x4000);
                @memset(prg, 0xff);
                @memcpy(prg[0..0x4000], bytes[0..0x4000]);
                @memcpy(prg[prg.len - 0x4000 ..], bytes[0x4000..0x8000]);
                @memcpy(prg[nes.chr_bank * 0x4000 ..][0..chr.len], chr);
                for (g.far_placed.items) |p| @memcpy(prg[@as(usize, p.bank) * 0x4000 + p.addr - 0x8000 ..][0..p.bytes.len], p.bytes);
                bytes = prg;
                chr = &.{};
            }
        } else {
            static_addr = g.a.here();
            const end = static_addr + static_size;
            // Data in the RAM of the program puts the top of the stack below
            // it.
            var stack_top: u32 = b.ram_end;
            for (g.placed.items) |p| {
                if (p.addr < b.ram_end) stack_top = @min(stack_top, p.addr);
            }
            if (end + margin + 256 > stack_top) {
                g.line = 0;
                const need = end + margin + 256 - b.load;
                if (stack_top < b.ram_end) return g.fail("the program, its data, and its stack need {d} bytes, and {s} has {d} below ztcl::board::data at {d}", .{ need, b.name, stack_top - b.load, stack_top });
                return g.fail("the program, its data, and its stack need {d} bytes, and {s} has {d} for a program", .{ need, b.name, b.ram_end - b.load });
            }
            g.a.bindAt(stack_l, stack_top);
            g.a.bindAt(g.static_l, static_addr);
            g.a.bindAt(limit_l, end + margin);
            const code = g.a.finish() catch |e| return g.encErr(e);
            // The bytes of ztcl::board::data follow, at their addresses.
            var top: usize = b.load + 12 + code.len;
            for (g.placed.items) |p| top = @max(top, p.addr + p.bytes.len);
            if (g.inits.items.len > 0) top = @max(top, static_addr + globals_end);
            bytes = try g.gpa.alloc(u8, top - b.load);
            @memset(bytes, 0);
            bytes[0..12].* = board_mod.stub(b.load);
            @memcpy(bytes[12..][0..code.len], code);
            for (g.placed.items) |p| @memcpy(bytes[p.addr - b.load ..][0..p.bytes.len], p.bytes);
            for (g.inits.items) |x| {
                bytes[static_addr - b.load + x.off] = @truncate(x.v);
                bytes[static_addr - b.load + x.off + 1] = @intCast(x.v >> 8);
            }
        const static_addr = g.a.here();
        const end = static_addr + static_size;
        // Data in the RAM of the program puts the top of the stack below
        // it.
        var stack_top: u32 = b.ram_end;
        for (g.placed.items) |p| {
            if (p.addr < b.ram_end) stack_top = @min(stack_top, p.addr);
        }
        const stack_need: u32 = if (stack_low) 0 else margin + 256;
        if (end + stack_need > stack_top) {
            g.line = 0;
            const need = end + stack_need - b.load;
            if (stack_top < b.ram_end) return g.fail("the program, its data, and its stack need {d} bytes, and {s} has {d} below ztcl::board::data at {d}", .{ need, b.name, stack_top - b.load, stack_top });
            return g.fail("the program, its data, and its stack need {d} bytes, and {s} has {d} for a program", .{ need, b.name, b.ram_end - b.load });
        }
        g.a.bindAt(g.static_l, static_addr);
        if (stack_low) {
            g.a.bindAt(stack_l, b.low_hi);
            g.a.bindAt(limit_l, b.low_lo + low_all + margin);
        } else {
            g.a.bindAt(stack_l, stack_top);
            g.a.bindAt(limit_l, end + margin);
        }
        const code = g.a.finish() catch |e| return g.encErr(e);
        // The bytes of ztcl::board::data follow, at their addresses.
        var top: usize = b.load + 12 + code.len;
        for (g.placed.items) |p| top = @max(top, p.addr + p.bytes.len);
        if (g.inits.items.len > 0) top = @max(top, static_addr + globals_end);
        const bytes = try g.gpa.alloc(u8, top - b.load);
        @memset(bytes, 0);
        bytes[0..12].* = board_mod.stub(b.load);
        @memcpy(bytes[12..][0..code.len], code);
        for (g.placed.items) |p| @memcpy(bytes[p.addr - b.load ..][0..p.bytes.len], p.bytes);
        for (g.inits.items) |x| {
            bytes[static_addr - b.load + x.off] = @truncate(x.v);
            bytes[static_addr - b.load + x.off + 1] = @intCast(x.v >> 8);
        }
        // The marks of the profile: the start, each proc, and each
        // routine, by address.
        var marks: std.ArrayList(Image.Mark) = .empty;
        try marks.append(g.gpa, .{ .addr = org, .name = "start" });
        if (nmi_at != 0) try marks.append(g.gpa, .{ .addr = @intCast(nmi_at), .name = "nmi" });
        for (g.prog.procs, 0..) |p, id| {
            if (g.a.labels.items[g.proc_labels[id]]) |pos| try marks.append(g.gpa, .{ .addr = @intCast(pos), .name = if (id == 0) "top" else p.name });
        }
        // A routine has the name "rt." and its name, apart from the procs.
        inline for (comptime std.enums.values(rt_mod.Routine)) |r| {
            if (g.rt.labels[@backingInt(r)]) |l| {
                if (g.a.labels.items[l]) |pos| try marks.append(g.gpa, .{ .addr = @intCast(pos), .name = "rt." ++ @tagName(r) });
            }
        }
        if (g.strings.count() > 0) try marks.append(g.gpa, .{ .addr = @intCast(strings_at), .name = "strings" });
        std.mem.sort(Image.Mark, marks.items, {}, struct {
            fn lt(_: void, x: Image.Mark, y: Image.Mark) bool {
                return x.addr < y.addr;
            }
        }.lt);
        return .{ .load = b.load, .entry_addr = org, .bytes = bytes, .static_addr = @intCast(static_addr), .static_bytes = static_size, .marks = marks.items, .nes = b.nes, .mapper = b.mapper, .chr = chr };
    }

    /// The loop that clears `count` bytes of the static RAM from `from`.
    fn clearStatic(g: *Gen, l: Label, from: u32, count: u32) Error!void {
        g.a.opL(.lda, .imm, l, @intCast(from), .lo) catch |e| return g.encErr(e);
        try g.o(.sta, .zp, g.tz(0));
        g.a.opL(.lda, .imm, l, @intCast(from), .hi) catch |e| return g.encErr(e);
        try g.o(.sta, .zp, g.tz(1));
        const w = g.board.zp.w;
        try g.o(.lda, .imm, @intCast(count & 0xff));
        try g.o(.sta, .zp, w);
        try g.o(.lda, .imm, @intCast((count >> 8) & 0xff));
        try g.o(.sta, .zp, w + 1);
        try g.o(.ldy, .imm, 0);
        {
            const top = try g.label();
            const done = try g.label();
            const nc = try g.label();
            const nb = try g.label();
            g.bind(top);
            try g.o(.lda, .zp, w);
            try g.o(.ora, .zp, w + 1);
            try g.branch(.beq, done);
            try g.o(.lda, .imm, 0);
            try g.o(.sta, .indy, g.tz(0));
            try g.o(.inc, .zp, g.tz(0));
            try g.branch(.bne, nc);
            try g.o(.inc, .zp, g.tz(1));
            g.bind(nc);
            try g.o(.lda, .zp, w);
            try g.branch(.bne, nb);
            try g.o(.dec, .zp, w + 1);
            g.bind(nb);
            try g.o(.dec, .zp, w);
            try g.jmp(top);
            g.bind(done);
        }
    }

    fn a_op_l(g: *Gen, op: enc.Op, l: Label, part: enc.Part) Error!void {
        g.a.opL(op, .imm, l, 0, part) catch |e| return g.encErr(e);
    }

    /// The strings of `puts`, each once.
    fn collect(g: *Gen, body: []const Stmt) Error!void {
        for (body) |s| switch (s.k) {
            .puts => |p| for (p.parts) |part| switch (part) {
                .text => |t| {
                    if (g.strings.contains(t)) continue;
                    for (t) |c| if (rt_mod.petscii(c) == null) {
                        g.line = s.line;
                        return g.fail("the character 0x{x:0>2} of puts has no PETSCII form on {s}", .{ c, g.board.name });
                    };
                    try g.strings.put(g.gpa, t, try g.label());
                },
                .value => {},
            },
            .@"if" => |x| {
                for (x.arms) |arm| try g.collect(arm.body);
                try g.collect(x.els);
            },
            .loop => |l| {
                try g.collect(l.body);
                try g.collect(l.step);
            },
            else => {},
        };
    }

    // ---- Procs ----

    fn genProc(g: *Gen, id: u16) Error!void {
        const p = g.prog.procs[id];
        g.lead = id == 0;
        g.line = p.line;
        g.bind(g.proc_labels[id]);
        const slots = p.slots.items;
        for (slots) |t| if (t != .int) return g.fail("proc \"{s}\": doubles are not in the 6502 back end", .{p.name});
        const nlocals = slots.len - p.nargs;
        const top = 2 * nlocals + 2 * @as(usize, p.nargs) + 2;
        if (top > 256) return g.fail("proc \"{s}\" has {d} arguments and variables: the most on the 6502 is 126", .{ p.name, slots.len });
        const off = try g.gpa.alloc(u8, slots.len);
        for (0..nlocals) |j| off[p.nargs + j] = @intCast(2 * j);
        for (0..p.nargs) |i| off[i] = @intCast(2 * nlocals + 2 + 2 * (p.nargs - 1 - i));
        g.frame = .{ .off = off, .locals = @intCast(2 * nlocals), .exit = try g.label(), .base = g.frame_at[id] };
        if (g.frame.base) |base| {
            // A static frame: the check of the 6502 stack and the locals
            // to 0. The caller puts the arguments in the frame.
            const ok = try g.label();
            try g.o0(.tsx);
            try g.o(.cpx, .imm, 0x30);
            try g.branch(.bcs, ok);
            try g.stop(.stack);
            g.bind(ok);
            if (nlocals > 0) {
                try g.o(.lda, .imm, 0);
                try g.o(.ldx, .imm, @intCast(2 * nlocals));
                const l = try g.label();
                g.bind(l);
                try g.st(.sta, .absx, base - 1);
                try g.o0(.dex);
                try g.branch(.bne, l);
            }
            try g.block(p.body);
            try g.ldAcc(0);
            g.bind(g.frame.exit);
            try g.o0(.rts);
            return;
        }
        if (slots.len == 0) {
            // A proc with no arguments and no locals needs no frame:
            // only the check of the 6502 stack of `enter`, inline.
            const ok = try g.label();
            try g.o0(.tsx);
            try g.o(.cpx, .imm, 0x30);
            try g.branch(.bcs, ok);
            try g.stop(.stack);
            g.bind(ok);
            try g.block(p.body);
            try g.ldAcc(0);
            g.bind(g.frame.exit);
            try g.o0(.rts);
            return;
        }
        try g.setLine();
        try g.o(.ldx, .imm, g.frame.locals);
        try g.rtCall(.enter);
        try g.block(p.body);
        try g.ldAcc(0);
        g.bind(g.frame.exit);
        try g.o(.ldx, .imm, g.frame.locals);
        try g.rtCall(.leave);
        try g.o0(.rts);
    }

    // ---- Statements ----

    fn block(g: *Gen, body: []const Stmt) Error!void {
        var i: usize = 0;
        while (i < body.len) {
            if (try g.listFill(body[i..])) |n| {
                i += n;
                continue;
            }
            try g.stmt(body[i]);
            i += 1;
        }
    }

    /// `set l {1 2 3 ...}` with 4 or more int constants: the front gives
    /// the length 0 and an append for each element. The code is a table
    /// of the elements and a copy of the table to the list, in place of
    /// the code of each append. The bound pass gives the list room for
    /// each element. The count of statements it takes, or null.
    fn listFill(g: *Gen, body: []const Stmt) Error!?usize {
        if (body.len < 5) return null;
        const s0 = switch (body[0].k) {
            .set_global => |x| x,
            else => return null,
        };
        if (s0.e.k != .int or s0.e.k.int != 0) return null;
        const arr = switch (body[1].k) {
            .append => |x| x.array,
            else => return null,
        };
        const ar = g.prog.arrays[arr];
        if (ar.len == null or ar.len.? != s0.id) return null;
        var n: usize = 0;
        while (1 + n < body.len) : (n += 1) switch (body[1 + n].k) {
            .append => |x| if (x.array != arr or x.e.k != .int) break,
            else => break,
        };
        if (n < 4 or n > ar.size) return null;
        g.line = body[0].line;
        const table = try g.label();
        const over = try g.label();
        try g.jmp(over);
        g.bind(table);
        for (body[1 .. 1 + n]) |s| {
            const v = try g.int16(s.k.append.e.k.int);
            g.a.word(v) catch |e| return g.encErr(e);
        }
        g.bind(over);
        const len = g.global_off[s0.id];
        try g.o(.lda, .imm, @intCast(n & 0xff));
        try g.st(.sta, .abs, len);
        try g.o(.lda, .imm, @intCast(n >> 8));
        try g.st(.sta, .abs, len + 1);
        // T = the table, W = the list, W + 2 = the count of bytes.
        const w = g.board.zp.w;
        const base: i32 = @intCast(g.array_off[arr]);
        try g.a_op_l(.lda, table, .lo);
        try g.o(.sta, .zp, g.tz(0));
        try g.a_op_l(.lda, table, .hi);
        try g.o(.sta, .zp, g.tz(1));
        g.a.opL(.lda, .imm, g.array_l, base, .lo) catch |e| return g.encErr(e);
        try g.o(.sta, .zp, w);
        g.a.opL(.lda, .imm, g.array_l, base, .hi) catch |e| return g.encErr(e);
        try g.o(.sta, .zp, w + 1);
        try g.o(.lda, .imm, @intCast((2 * n) & 0xff));
        try g.o(.sta, .zp, w + 2);
        try g.o(.lda, .imm, @intCast((2 * n) >> 8));
        try g.o(.sta, .zp, w + 3);
        try g.rtCall(.copy);
        return 1 + n;
    }

    /// True when ACC holds the 2 bytes of the static RAM at `off` now:
    /// a load of them needs no code.
    fn accHolds(g: *Gen, l0: Label, off0: u32) bool {
        const l, const off = if (l0 == g.static_l) g.statRef(off0) else .{ l0, off0 };
        const e = enc.Asm.numKey;
        const k = enc.Asm.labelKey;
        return g.a.equal(e(.zp, g.acc(0)).?, k(.abs, l, @intCast(off), .word).?) and
            g.a.equal(e(.zp, g.acc(1)).?, k(.abs, l, @intCast(off + 1), .word).?);
    }

    /// LDA or STA of byte i of the variable at q of the frame.
    fn slotOp(g: *Gen, op: enc.Op, q: u8, i: u8) Error!void {
        if (g.frame.base) |base| return g.st(op, .abs, base + q + i);
        try g.o(.ldy, .imm, q + i);
        try g.o(op, .indy, g.board.zp.fp);
    }

    fn stAccSlot(g: *Gen, q: u8) Error!void {
        if (g.frame.base != null) {
            for (0..2) |i| {
                try g.o(.lda, .zp, g.acc(@intCast(i)));
                try g.slotOp(.sta, q, @intCast(i));
            }
            return;
        }
        try g.o(.ldy, .imm, q);
        try g.o(.lda, .zp, g.acc(0));
        try g.o(.sta, .indy, g.board.zp.fp);
        try g.o0(.iny);
        try g.o(.lda, .zp, g.acc(1));
        try g.o(.sta, .indy, g.board.zp.fp);
    }

    /// (T) = ACC.
    fn stAccT(g: *Gen) Error!void {
        try g.o(.ldy, .imm, 0);
        try g.o(.lda, .zp, g.acc(0));
        try g.o(.sta, .indy, g.tz(0));
        try g.o0(.iny);
        try g.o(.lda, .zp, g.acc(1));
        try g.o(.sta, .indy, g.tz(0));
    }

    fn stmt(g: *Gen, s: Stmt) Error!void {
        g.line = s.line;
        if (s.k != .set_global or s.k.set_global.e.k != .int) g.lead = false;
        switch (s.k) {
            .set_local => |x| {
                // A constant goes to the slot with no copy in ACC.
                if (x.e.k == .int) {
                    const v = try g.int16(x.e.k.int);
                    try g.o(.lda, .imm, v & 0xff);
                    try g.slotOp(.sta, g.frame.off[x.slot], 0);
                    if (v >> 8 != v & 0xff) try g.o(.lda, .imm, v >> 8);
                    try g.slotOp(.sta, g.frame.off[x.slot], 1);
                    return;
                }
                if (g.frame.base) |base| {
                    const dst: Opnd = .{ .stat = base + g.frame.off[x.slot] };
                    if (try g.addInPlace(dst, .{ .local = x.slot }, x.e)) return;
                }
                try g.expr(x.e);
                try g.stAccSlot(g.frame.off[x.slot]);
            },
            .set_global => |x| {
                // A constant goes to the global with no copy in ACC.
                if (x.e.k == .int) {
                    const v = try g.int16(x.e.k.int);
                    if (g.lead) {
                        // The image holds a global outside the zero
                        // page. In the zero page, only the last `set` of
                        // the run counts, and the start clears it.
                        const i = g.lead_i;
                        g.lead_i += 1;
                        if (g.global_zp[x.id] == 0 or v == 0 or g.lead_last[x.id] != i) return;
                    }
                    try g.o(.lda, .imm, v & 0xff);
                    try g.glob(.sta, x.id, 0);
                    if (v >> 8 != v & 0xff) try g.o(.lda, .imm, v >> 8);
                    try g.glob(.sta, x.id, 1);
                    return;
                }
                if (try g.addInPlace(.{ .glob = x.id }, .{ .global = x.id }, x.e)) return;
                try g.expr(x.e);
                try g.o(.lda, .zp, g.acc(0));
                try g.glob(.sta, x.id, 0);
                try g.o(.lda, .zp, g.acc(1));
                try g.glob(.sta, x.id, 1);
            },
            .set_elem => |x| {
                try g.expr(x.index);
                try g.elemAddr(x.array, false);
                // Keep T on the stack while the value is computed.
                try g.o(.lda, .zp, g.tz(0));
                try g.o(.sta, .zp, g.acc(0));
                try g.o(.lda, .zp, g.tz(1));
                try g.o(.sta, .zp, g.acc(1));
                try g.rtCall(.push);
                try g.expr(x.e);
                try g.rtCall(.pop_t);
                try g.stAccT();
            },
            .append => |x| {
                try g.expr(x.e);
                try g.rtCall(.push);
                const len = g.global_off[g.prog.arrays[x.array].len.?];
                try g.st(.lda, .abs, len);
                try g.o(.sta, .zp, g.acc(0));
                try g.st(.lda, .abs, len + 1);
                try g.o(.sta, .zp, g.acc(1));
                try g.elemAddr(x.array, true);
                try g.rtCall(.pop_left);
                try g.stAccT();
                const nc = try g.label();
                try g.st(.inc, .abs, len);
                try g.branch(.bne, nc);
                try g.st(.inc, .abs, len + 1);
                g.bind(nc);
            },
            .@"if" => |x| {
                const end = try g.label();
                for (x.arms) |arm| {
                    const next = try g.label();
                    g.line = s.line;
                    try g.jumpIfFalse(arm.cond, next);
                    try g.block(arm.body);
                    try g.jmp(end);
                    g.bind(next);
                }
                try g.block(x.els);
                g.bind(end);
            },
            .loop => |l| {
                const top = try g.label();
                const cont = try g.label();
                const brk = try g.label();
                g.bind(top);
                g.line = s.line;
                try g.jumpIfFalse(l.cond, brk);
                try g.loops.append(g.gpa, .{ .brk = brk, .cont = cont });
                try g.block(l.body);
                _ = g.loops.pop();
                g.bind(cont);
                try g.block(l.step);
                try g.jmp(top);
                g.bind(brk);
            },
            .brk => try g.jmp(g.loops.items[g.loops.items.len - 1].brk),
            .cont => try g.jmp(g.loops.items[g.loops.items.len - 1].cont),
            .ret => |r| {
                if (r) |x| try g.expr(x) else try g.ldAcc(0);
                try g.jmp(g.frame.exit);
            },
            .eval => |x| try g.expr(x),
            .puts => |p| {
                if (p.chan != 0) return g.fail("puts has no channels on {s}", .{g.board.name});
                for (p.parts) |part| switch (part) {
                    .text => |t| {
                        const l = g.strings.get(t).?;
                        try g.a_op_l(.lda, l, .lo);
                        try g.o(.sta, .zp, g.tz(0));
                        try g.a_op_l(.lda, l, .hi);
                        try g.o(.sta, .zp, g.tz(1));
                        try g.rtCall(.puts_str);
                    },
                    .value => |x| {
                        try g.expr(x);
                        try g.rtCall(.print_int);
                    },
                };
                if (p.newline) {
                    try g.o(.lda, .imm, 13);
                    g.rt.chroutCall() catch |e| return g.encErr(e);
                }
            },
        }
    }

    /// T = the address of element ACC of the array. The index must be
    /// below the size of an array, or below the length of a list; for
    /// `append`, below the size of the list.
    fn elemAddr(g: *Gen, array: u16, append: bool) Error!void {
        // The routine reads 6 bytes after the JSR: the base of the
        // array, the address of the length of the list or the size of
        // the array, and the line for the stop.
        const ar = g.prog.arrays[array];
        const list = ar.len != null and !append;
        try g.rtCall(if (list) .elem_list else .elem_fix);
        const base: i32 = @intCast(g.array_off[array]);
        g.a.wordL(g.array_l, base) catch |e| return g.encErr(e);
        if (list) {
            g.a.wordL(g.static_l, @intCast(g.global_off[ar.len.?])) catch |e| return g.encErr(e);
        } else {
            g.a.word(@intCast(ar.size)) catch |e| return g.encErr(e);
        }
        g.a.word(@intCast(@min(g.line, 0xffff))) catch |e| return g.encErr(e);
    }

    // ---- Expressions ----

    /// The stop of an overflow: a BVS to the stop of an earlier check of
    /// the same line, when it is in reach of a branch, else a stop of
    /// its own. A line with 2 or more adds has one stop.
    /// ACC = a variable op a constant, for + - & | ^: each byte goes
    /// from the variable through the operation to ACC, with no copy of
    /// the variable in ACC first. A byte of 0 in a + skips its ADC.
    fn varConstOp(g: *Gen, op: front.BinOp, e: *const Expr, v: u16) Error!void {
        return g.varConstTo(op, e, v, g.acc(0));
    }
    fn varConstTo(g: *Gen, op: front.BinOp, e: *const Expr, v: u16, to: u16) Error!void {
        const f: enc.Op = switch (op) {
            .add => .adc,
            .sub => .sbc,
            .band => .@"and",
            .bor => .ora,
            else => .eor,
        };
        const arith = op == .add or op == .sub;
        // + with a low byte of 0: the low byte is a copy, and the carry
        // of the high byte is 0.
        const skip_lo = op == .add and (v & 0xff) == 0;
        if (arith and !skip_lo) try g.o0(if (op == .add) .clc else .sec);
        for (0..2) |i| {
            const part: u16 = if (i == 0) v & 0xff else v >> 8;
            const idx: u8 = @intCast(i);
            if (op == .band and part == 0) {
                try g.o(.lda, .imm, 0);
            } else {
                switch (e.k) {
                    .global => |id| try g.glob(.lda, id, @intCast(i)),
                    .local => |sl| try g.slotOp(.lda, g.frame.off[sl], idx),
                    else => unreachable,
                }
                const keep = if (arith) (i == 0 and skip_lo) else ((op == .band and part == 0xff) or (op != .band and part == 0));
                if (!keep) {
                    if (i == 1 and skip_lo) try g.o0(.clc);
                    try g.o(f, .imm, part);
                }
            }
            try g.o(.sta, .zp, to + idx);
        }
        if (arith) try g.overflowCheck();
    }

    /// The 2 bytes at `to` in the zero page = an address (as
    /// addrExpr): a constant, a variable, or a variable op a constant go
    /// there with no copy in ACC.
    fn addrTo(g: *Gen, x: *const Expr, to: u16) Error!void {
        var c: ?u16 = null;
        if (x.k == .int and x.k.int >= 0 and x.k.int <= 65535) c = @intCast(x.k.int) else if (constVal(x)) |v| c = @bitCast(@as(i16, @intCast(v)));
        if (c) |v| {
            try g.o(.lda, .imm, v & 0xff);
            try g.o(.sta, .zp, to);
            if (v >> 8 != v & 0xff) try g.o(.lda, .imm, v >> 8);
            try g.o(.sta, .zp, to + 1);
            return;
        }
        if (g.lowSimple(x)) {
            for (0..2) |i| {
                switch (x.k) {
                    .global => |id| try g.glob(.lda, id, @intCast(i)),
                    .local => |sl| try g.slotOp(.lda, g.frame.off[sl], @intCast(i)),
                    else => unreachable,
                }
                try g.o(.sta, .zp, to + @as(u16, @intCast(i)));
            }
            return;
        }
        if (x.k == .bin) {
            const b = x.k.bin;
            if (b.op == .add or b.op == .sub or b.op == .band or b.op == .bor or b.op == .bxor) {
                const yc = constVal(b.b);
                const xc = constVal(b.a);
                const other: ?*const Expr = if (yc != null) b.a else if (xc != null and b.op != .sub) b.b else null;
                if (other) |e| if (constVal(e) == null and g.lowSimple(e)) {
                    return g.varConstTo(b.op, e, try g.int16(if (yc) |cv| cv else xc.?), to);
                };
            }
        }
        try g.addrExpr(x);
        try g.o(.lda, .zp, g.acc(0));
        try g.o(.sta, .zp, to);
        try g.o(.lda, .zp, g.acc(1));
        try g.o(.sta, .zp, to + 1);
    }

    /// A global, or a local in a static frame.
    fn plainVar(g: *Gen, x: *const Expr) bool {
        return x.k == .global or (x.k == .local and g.frame.base != null);
    }
    /// An operation on byte i of a variable that plainVar accepts.
    fn varOp(g: *Gen, op: enc.Op, x: *const Expr, i: u1) Error!void {
        switch (x.k) {
            .global => |id| try g.glob(op, id, i),
            .local => |sl| try g.slotOp(op, g.frame.off[sl], i),
            else => unreachable,
        }
    }

    fn overflowCheck(g: *Gen) Error!void {
        const here = g.a.bytes.items.len;
        if (g.ovf_stop) |s| {
            if (s.line == g.line and here + 2 - s.at <= 128) return g.branch(.bvs, s.label);
        }
        const ok = try g.label();
        try g.branch(.bvc, ok);
        const stub = try g.label();
        g.bind(stub);
        g.ovf_stop = .{ .line = g.line, .at = g.a.bytes.items.len, .label = stub };
        try g.stop(.overflow);
        g.bind(ok);
    }

    /// ACC = -ACC, with the check.
    fn negAcc(g: *Gen) Error!void {
        try g.o0(.sec);
        try g.o(.lda, .imm, 0);
        try g.o(.sbc, .zp, g.acc(0));
        try g.o(.sta, .zp, g.acc(0));
        try g.o(.lda, .imm, 0);
        try g.o(.sbc, .zp, g.acc(1));
        try g.o(.sta, .zp, g.acc(1));
        try g.overflowCheck();
    }

    /// ACC = X, an int 0 or 1.
    fn accFromX(g: *Gen) Error!void {
        try g.o(.stx, .zp, g.acc(0));
        try g.o(.lda, .imm, 0);
        try g.o(.sta, .zp, g.acc(1));
    }

    /// ACC = 1 when ACC is not 0, else 0.
    fn truthAcc(g: *Gen) Error!void {
        const d = try g.label();
        try g.o(.ldx, .imm, 0);
        try g.o(.lda, .zp, g.acc(0));
        try g.o(.ora, .zp, g.acc(1));
        try g.branch(.beq, d);
        try g.o0(.inx);
        g.bind(d);
        try g.accFromX();
    }

    /// N = 1 when x < y, signed, for the zero page words x and y.
    /// An operand of a compare: a 16-bit int in the zero page, or a
    /// constant.
    /// An operand of 2 bytes: the zero page, a constant, the static RAM,
    /// or a global.
    const Opnd = union(enum) { zp: u16, imm: u16, stat: u32, glob: u16 };

    fn opO(g: *Gen, op: enc.Op, v: Opnd, i: u1) Error!void {
        switch (v) {
            .zp => |z| try g.o(op, .zp, z + i),
            .imm => |k| try g.o(op, .imm, if (i == 0) k & 0xff else k >> 8),
            .stat => |off| try g.st(op, .abs, off + i),
            .glob => |id| try g.glob(op, id, i),
        }
    }

    /// The operand of a constant, a global, or a variable of a static
    /// frame: a compare reads it in place, with no copy to ACC or B.
    fn memOpnd(g: *Gen, x: *const Expr) Error!?Opnd {
        return switch (x.k) {
            .int => |v| .{ .imm = try g.int16(v) },
            .global => |id| .{ .glob = id },
            .local => |sl| if (g.frame.base) |base| .{ .stat = base + g.frame.off[sl] } else null,
            else => null,
        };
    }

    /// A variable: a slot of the frame or a global.
    const Var = union(enum) { local: u16, global: u16 };

    fn isVar(x: *const Expr, v: Var) bool {
        return switch (v) {
            .local => |sl| x.k == .local and x.k.local == sl,
            .global => |id| x.k == .global and x.k.global == id,
        };
    }

    /// `set v [expr {$v + y}]`, `{y + $v}`, or `{$v - y}`, as `incr`
    /// makes it, with y a constant or a variable: an add in the memory
    /// of v, with no copy to ACC. False for any other expression.
    fn addInPlace(g: *Gen, dst: Opnd, v: Var, e: *const Expr) Error!bool {
        if (e.k != .bin) return false;
        const b = e.k.bin;
        if (b.op != .add and b.op != .sub) return false;
        const y = if (isVar(b.a, v)) b.b else if (b.op == .add and isVar(b.b, v)) b.a else return false;
        const yo = (try g.memOpnd(y)) orelse return false;
        const saved = g.line;
        defer g.line = saved;
        if (e.line != 0) g.line = e.line;
        const op: enc.Op = if (b.op == .add) .adc else .sbc;
        try g.o0(if (b.op == .add) .clc else .sec);
        for (0..2) |i| {
            try g.opO(.lda, dst, @intCast(i));
            try g.opO(op, yo, @intCast(i));
            try g.opO(.sta, dst, @intCast(i));
        }
        try g.overflowCheck();
        return true;
    }

    /// The two operands of a compare: in place when they can be, else
    /// one side in ACC. Null when both sides need code that uses B.
    fn cmpOpnds(g: *Gen, x: *const Expr, y: *const Expr) Error!?[2]Opnd {
        const acc_v: Opnd = .{ .zp = g.acc(0) };
        const mx = try g.memOpnd(x);
        const my = try g.memOpnd(y);
        if (mx != null and my != null) return .{ mx.?, my.? };
        if (my) |v| {
            try g.expr(x);
            return .{ acc_v, v };
        }
        // Tcl reads the left side first: a variable on the left goes
        // after the right side only when the right side has no effect.
        if (mx) |v| if (x.k == .int or pure(y)) {
            try g.expr(y);
            return .{ v, acc_v };
        };
        return null;
    }

    /// lessN with operands that can be constants.
    fn lessO(g: *Gen, x: Opnd, y: Opnd) Error!void {
        const d = try g.label();
        try g.opO(.lda, x, 0);
        try g.opO(.cmp, y, 0);
        try g.opO(.lda, x, 1);
        try g.opO(.sbc, y, 1);
        try g.branch(.bvc, d);
        try g.o(.eor, .imm, 0x80);
        g.bind(d);
    }

    fn lessN(g: *Gen, x: u16, y: u16) Error!void {
        const d = try g.label();
        try g.o(.lda, .zp, x);
        try g.o(.cmp, .zp, y);
        try g.o(.lda, .zp, x + 1);
        try g.o(.sbc, .zp, y + 1);
        try g.branch(.bvc, d);
        try g.o(.eor, .imm, 0x80);
        g.bind(d);
    }

    /// Jumps to `l` when the condition `x` is 0. A compare branches on
    /// the flags, with no 0 or 1 in ACC, and `&&` tests each side in
    /// turn, as the short circuit of Tcl does.
    fn jumpIfFalse(g: *Gen, x: *const Expr, l: Label) Error!void {
        // A constant condition needs no test.
        if (x.k == .int) {
            if (x.k.int == 0) try g.jmp(l);
            return;
        }
        if (x.k == .bin) {
            const b = x.k.bin;
            switch (b.op) {
                .land => {
                    try g.jumpIfFalse(b.a, l);
                    try g.jumpIfFalse(b.b, l);
                    return;
                },
                .lt, .ge, .gt, .le => {
                    // A constant or a variable is an operand in place.
                    if (try g.cmpOpnds(b.a, b.b)) |ops| {
                        const l_v = ops[0];
                        const r_v = ops[1];
                        if (b.op == .lt or b.op == .ge) try g.lessO(l_v, r_v) else try g.lessO(r_v, l_v);
                        try g.jumpUnless(if (b.op == .lt or b.op == .gt) .bmi else .bpl, l);
                        return;
                    }
                    try g.operands(b.a, b.b);
                    // N = 1 when left < right for lt and ge, and when
                    // right < left for gt and le.
                    if (b.op == .lt or b.op == .ge) try g.lessN(g.acc(0), g.bz(0)) else try g.lessN(g.bz(0), g.acc(0));
                    try g.jumpUnless(if (b.op == .lt or b.op == .gt) .bmi else .bpl, l);
                    return;
                },
                .eq, .ne => {
                    // eq: a jump when a byte differs. ne: a jump when
                    // both bytes are equal.
                    const skip = try g.label();
                    if (try g.cmpOpnds(b.a, b.b)) |ops| {
                        try g.opO(.lda, ops[0], 0);
                        try g.opO(.cmp, ops[1], 0);
                        if (b.op == .eq) try g.jumpIf(.bne, l) else try g.branch(.bne, skip);
                        try g.opO(.lda, ops[0], 1);
                        try g.opO(.cmp, ops[1], 1);
                        try g.jumpUnless(if (b.op == .eq) .beq else .bne, l);
                        g.bind(skip);
                        return;
                    }
                    try g.operands(b.a, b.b);
                    try g.o(.lda, .zp, g.acc(0));
                    try g.o(.cmp, .zp, g.bz(0));
                    if (b.op == .eq) try g.jumpIf(.bne, l) else try g.branch(.bne, skip);
                    try g.o(.lda, .zp, g.acc(1));
                    try g.o(.cmp, .zp, g.bz(1));
                    try g.jumpUnless(if (b.op == .eq) .beq else .bne, l);
                    g.bind(skip);
                    return;
                },
                else => {},
            }
        }
        // `!` of a variable in its place: a jump when a byte is not 0.
        if (x.k == .un and x.k.un.op == .not) {
            const v = x.k.un.a;
            if ((v.k == .global or v.k == .local) and g.wordSimple(v)) {
                try g.opByte(.lda, v, 0);
                try g.opByte(.ora, v, 1);
                return g.jumpUnless(.beq, l);
            }
        }
        // A variable in its place: LDA and ORA of its bytes, with no copy
        // to ACC.
        if ((x.k == .global or x.k == .local) and g.wordSimple(x)) {
            try g.opByte(.lda, x, 0);
            try g.opByte(.ora, x, 1);
            return g.jumpUnless(.bne, l);
        }
        try g.expr(x);
        try g.jumpIfZero(l);
    }

    /// True when the value is the only effect of `x`: no proc call, and
    /// no builtin but a read of memory. A stop is no effect here.
    /// True when `x` calls no proc.
    fn noCall(x: *const Expr) bool {
        return switch (x.k) {
            .int, .dbl, .local, .global => true,
            .elem => |e| noCall(e.index),
            .un => |u| noCall(u.a),
            .bin => |bn| noCall(bn.a) and noCall(bn.b),
            .cond => |c| noCall(c[0]) and noCall(c[1]) and noCall(c[2]),
            .call => false,
            .builtin => |bi| for (bi.args) |arg| {
                if (!noCall(arg)) break false;
            } else true,
            .func => |f| for (f.args) |arg| {
                if (!noCall(arg)) break false;
            } else true,
        };
    }

    /// A call of a proc with a static frame: each argument goes to its
    /// slot of the frame, with no push, no copy, and no drop. An argument
    /// that calls a proc can change the frame, which shares bytes with
    /// the frames of other procs: then the arguments go on the stack
    /// first, and to the frame after the last one.
    fn callStatic(g: *Gen, id: u16, base: u32, args: []const *const Expr) Error!void {
        const p = g.prog.procs[id];
        const nl = p.slots.items.len - p.nargs;
        const n = args.len;
        var direct = true;
        for (args) |arg| if (!noCall(arg)) {
            direct = false;
        };
        for (args, 0..) |arg, i| {
            try g.expr(arg);
            if (direct) {
                const at = base + 2 * @as(u32, @intCast(nl)) + 2 + 2 * @as(u32, @intCast(n - 1 - i));
                for (0..2) |j| {
                    try g.o(.lda, .zp, g.acc(@intCast(j)));
                    try g.st(.sta, .abs, at + @as(u32, @intCast(j)));
                }
            } else try g.rtCall(.push);
        }
        if (!direct) {
            for (0..n) |i| {
                const at = base + 2 * @as(u32, @intCast(nl)) + 2 + 2 * @as(u32, @intCast(n - 1 - i));
                try g.o(.ldy, .imm, @intCast(2 * (n - 1 - i)));
                try g.o(.lda, .indy, g.board.zp.sp);
                try g.st(.sta, .abs, at);
                try g.o0(.iny);
                try g.o(.lda, .indy, g.board.zp.sp);
                try g.st(.sta, .abs, at + 1);
            }
            try g.o(.ldx, .imm, @intCast(2 * n));
            try g.rtCall(.drop);
        }
        g.a.jsr(g.proc_labels[id]) catch |e| return g.encErr(e);
    }

    fn pure(x: *const Expr) bool {
        return switch (x.k) {
            .int, .dbl, .local, .global => true,
            .elem => |e| pure(e.index),
            .un => |u| pure(u.a),
            .bin => |bn| pure(bn.a) and pure(bn.b),
            .cond => |c| pure(c[0]) and pure(c[1]) and pure(c[2]),
            .call => false,
            .builtin => |bi| blk: {
                const c: Cmd = @fromBackingInt(@intCast(bi.id));
                if (c != .peek and c != .peek_at and c != .peekw and c != .peekw_at) break :blk false;
                for (bi.args) |arg| if (!pure(arg)) break :blk false;
                break :blk true;
            },
            .func => |f| blk: {
                for (f.args) |arg| if (!pure(arg)) break :blk false;
                break :blk true;
            },
        };
    }

    /// Pure, with no element of an array: the code of the expression
    /// does not change T, so T can hold a pointer while it runs.
    fn keepsT(x: *const Expr) bool {
        return switch (x.k) {
            .int, .dbl, .local, .global => true,
            .elem, .call => false,
            .un => |u| keepsT(u.a),
            .bin => |bn| keepsT(bn.a) and keepsT(bn.b),
            .cond => |c| keepsT(c[0]) and keepsT(c[1]) and keepsT(c[2]),
            .builtin => |bi| blk: {
                const c: Cmd = @fromBackingInt(@intCast(bi.id));
                if (c != .peek and c != .peek_at and c != .peekw and c != .peekw_at) break :blk false;
                for (bi.args) |arg| if (!keepsT(arg)) break :blk false;
                break :blk true;
            },
            .func => |f| blk: {
                for (f.args) |arg| if (!keepsT(arg)) break :blk false;
                break :blk true;
            },
        };
    }

    fn fit16(v: i32) ?i32 {
        return if (v < -32768 or v > 32767) null else v;
    }

    /// The value of an expression of constants when each step fits in
    /// 16 bits, as `-16384 + 40 * 3`: the build computes it, and the
    /// code loads it. A step that does not fit stays in the code, which
    /// stops with the overflow as before.
    fn constVal(x: *const Expr) ?i32 {
        return switch (x.k) {
            .int => |v| fit16(v),
            .un => |u| if (u.op == .neg) (if (constVal(u.a)) |v| fit16(-v) else null) else null,
            .bin => |b| blk: {
                const l = constVal(b.a) orelse break :blk null;
                const r = constVal(b.b) orelse break :blk null;
                break :blk switch (b.op) {
                    .add => fit16(l + r),
                    .sub => fit16(l - r),
                    .mul => fit16(l * r),
                    .band => l & r,
                    .bor => l | r,
                    .bxor => l ^ r,
                    else => null,
                };
            },
            else => null,
        };
    }

    /// A value whose low byte one LDA loads: a constant, a global, or a
    /// variable of a static frame.
    fn lowSimple(g: *Gen, x: *const Expr) bool {
        if (constVal(x) != null) return true;
        return switch (x.k) {
            .global => true,
            .local => g.frame.base != null,
            else => false,
        };
    }

    /// A = the low byte of a value that lowSimple accepts.
    fn ldaLow(g: *Gen, x: *const Expr) Error!void {
        if (constVal(x)) |v| return g.o(.lda, .imm, @as(u16, @bitCast(@as(i16, @intCast(v)))) & 0xff);
        switch (x.k) {
            .global => |id| try g.glob(.lda, id, 0),
            .local => |sl| try g.slotOp(.lda, g.frame.off[sl], 0),
            else => unreachable,
        }
    }

    /// A value whose two bytes are each one operand: a constant, a
    /// global, or a variable of a static frame.
    fn wordSimple(g: *Gen, x: *const Expr) bool {
        return g.lowSimple(x);
    }

    /// OP with byte i of a value that wordSimple accepts as the operand.
    fn opByte(g: *Gen, op: enc.Op, x: *const Expr, i: u1) Error!void {
        if (constVal(x)) |v| {
            const w: u16 = @bitCast(@as(i16, @intCast(v)));
            return g.o(op, .imm, if (i == 0) w & 0xff else w >> 8);
        }
        switch (x.k) {
            .global => |id| try g.glob(op, id, i),
            .local => |sl| try g.slotOp(op, g.frame.off[sl], i),
            else => unreachable,
        }
    }

    /// True when lowByte gives the low byte of x: a value that lowSimple
    /// accepts, or + - & | ^ of such a value and a value of lowByte.
    fn lowable(g: *Gen, x: *const Expr) bool {
        if (g.lowSimple(x)) return true;
        if (x.k != .bin) return false;
        const b = x.k.bin;
        return switch (b.op) {
            .add, .sub, .band, .bor, .bxor => g.lowSimple(b.b) and g.lowable(b.a),
            else => false,
        };
    }

    /// A = the low byte of a value that lowable accepts. Only the low
    /// byte goes to a byte of memory, and the low byte of a sum does not
    /// depend on the high bytes, so a sum here has no stop of an
    /// overflow, as in Tcl, which has no overflow.
    fn lowByte(g: *Gen, x: *const Expr) Error!void {
        if (g.lowSimple(x)) return g.ldaLow(x);
        const b = x.k.bin;
        try g.lowByte(b.a);
        const f: enc.Op = switch (b.op) {
            .add => .adc,
            .sub => .sbc,
            .band => .@"and",
            .bor => .ora,
            else => .eor,
        };
        if (b.op == .add) try g.o0(.clc);
        if (b.op == .sub) try g.o0(.sec);
        try g.opByte(f, b.b, 0);
    }

    /// The left side in ACC and the right side in B.
    fn operands(g: *Gen, x: *const Expr, y: *const Expr) Error!void {
        // A constant on the left, or a variable on the left and a right
        // side with no effect, goes after the right side: no push and
        // no pop. Tcl reads the left side first, and the order gives the
        // same value here.
        const y_simple = y.k == .int or y.k == .local or y.k == .global;
        if (!y_simple and (x.k == .int or ((x.k == .local or x.k == .global) and pure(y)))) {
            try g.expr(y);
            try g.o(.lda, .zp, g.acc(0));
            try g.o(.sta, .zp, g.bz(0));
            try g.o(.lda, .zp, g.acc(1));
            try g.o(.sta, .zp, g.bz(1));
            try g.expr(x);
            return;
        }
        // A variable on the right goes to B with no push and no pop.
        switch (y.k) {
            .local => |sl| {
                try g.expr(x);
                const q = g.frame.off[sl];
                if (g.frame.base != null) {
                    for (0..2) |i| {
                        try g.slotOp(.lda, q, @intCast(i));
                        try g.o(.sta, .zp, g.bz(@intCast(i)));
                    }
                    return;
                }
                try g.o(.ldy, .imm, q);
                try g.o(.lda, .indy, g.board.zp.fp);
                try g.o(.sta, .zp, g.bz(0));
                try g.o0(.iny);
                try g.o(.lda, .indy, g.board.zp.fp);
                try g.o(.sta, .zp, g.bz(1));
                return;
            },
            .global => |id| {
                try g.expr(x);
                try g.glob(.lda, id, 0);
                try g.o(.sta, .zp, g.bz(0));
                try g.glob(.lda, id, 1);
                try g.o(.sta, .zp, g.bz(1));
                return;
            },
            else => {},
        }
        try g.expr(x);
        if (y.k == .int) {
            const v = try g.int16(y.k.int);
            try g.o(.lda, .imm, v & 0xff);
            try g.o(.sta, .zp, g.bz(0));
            try g.o(.lda, .imm, v >> 8);
            try g.o(.sta, .zp, g.bz(1));
            return;
        }
        try g.rtCall(.push);
        try g.expr(y);
        try g.rtCall(.pop_left);
    }

    fn int16(g: *Gen, v: i32) Error!u16 {
        if (v < -32768 or v > 32767) return g.fail("the int {d} does not fit in the 16 bits of an int on the 6502", .{v});
        return @bitCast(@as(i16, @intCast(v)));
    }

    fn expr(g: *Gen, x: *const Expr) Error!void {
        if (x.ty == .double) return g.fail("doubles are not in the 6502 back end", .{});
        const saved = g.line;
        defer g.line = saved;
        if (x.line != 0) g.line = x.line;
        if (x.k == .bin or x.k == .un) {
            if (constVal(x)) |v| return g.ldAcc(@bitCast(@as(i16, @intCast(v))));
        }
        switch (x.k) {
            .int => |v| try g.ldAcc(try g.int16(v)),
            .dbl => unreachable,
            .local => |s| {
                const q = g.frame.off[s];
                if (g.frame.base) |base| {
                    if (g.accHolds(g.static_l, base + q)) return;
                    for (0..2) |i| {
                        try g.slotOp(.lda, q, @intCast(i));
                        try g.o(.sta, .zp, g.acc(@intCast(i)));
                    }
                    return;
                }
                try g.o(.ldy, .imm, q);
                try g.o(.lda, .indy, g.board.zp.fp);
                try g.o(.sta, .zp, g.acc(0));
                try g.o0(.iny);
                try g.o(.lda, .indy, g.board.zp.fp);
                try g.o(.sta, .zp, g.acc(1));
            },
            .global => |id| {
                if (g.global_zp[id] != 0) {
                    const z = g.global_zp[id];
                    const e = enc.Asm.numKey;
                    if (g.a.equal(e(.zp, g.acc(0)).?, e(.zp, z).?) and g.a.equal(e(.zp, g.acc(1)).?, e(.zp, z + 1).?)) return;
                } else if (g.accHolds(g.static_l, g.global_off[id])) return;
                try g.glob(.lda, id, 0);
                try g.o(.sta, .zp, g.acc(0));
                try g.glob(.lda, id, 1);
                try g.o(.sta, .zp, g.acc(1));
            },
            .elem => |el| {
                try g.expr(el.index);
                try g.elemAddr(el.array, false);
                try g.o(.ldy, .imm, 0);
                try g.o(.lda, .indy, g.tz(0));
                try g.o(.sta, .zp, g.acc(0));
                try g.o0(.iny);
                try g.o(.lda, .indy, g.tz(0));
                try g.o(.sta, .zp, g.acc(1));
            },
            .un => |u| {
                try g.expr(u.a);
                switch (u.op) {
                    .neg => try g.negAcc(),
                    .not => {
                        try g.truthAcc();
                        try g.o(.lda, .zp, g.acc(0));
                        try g.o(.eor, .imm, 1);
                        try g.o(.sta, .zp, g.acc(0));
                    },
                    .bitnot => for (0..2) |i| {
                        try g.o(.lda, .zp, g.acc(@intCast(i)));
                        try g.o(.eor, .imm, 0xff);
                        try g.o(.sta, .zp, g.acc(@intCast(i)));
                    },
                }
            },
            .bin => |b| try g.binary(b.op, b.a, b.b),
            .cond => |c| {
                const other = try g.label();
                const end = try g.label();
                try g.jumpIfFalse(c[0], other);
                try g.expr(c[1]);
                try g.jmp(end);
                g.bind(other);
                try g.expr(c[2]);
                g.bind(end);
            },
            .call => |c| {
                if (g.frame_at[c.proc]) |base| return g.callStatic(c.proc, base, c.args);
                for (c.args) |arg| {
                    try g.expr(arg);
                    try g.rtCall(.push);
                }
                g.a.jsr(g.proc_labels[c.proc]) catch |e| return g.encErr(e);
                if (c.args.len > 0) {
                    try g.o(.ldx, .imm, @intCast(2 * c.args.len));
                    try g.rtCall(.drop);
                }
            },
            .builtin => |bi| try g.builtin(@fromBackingInt(@intCast(bi.id)), bi.args),
            .func => |f| switch (f.f) {
                .int => try g.expr(f.args[0]),
                .double, .sqrt, .round => return g.fail("{s}() is not in the 6502 back end", .{@tagName(f.f)}),
                .abs => {
                    try g.expr(f.args[0]);
                    const pos = try g.label();
                    try g.o(.lda, .zp, g.acc(1));
                    try g.branch(.bpl, pos);
                    try g.negAcc();
                    g.bind(pos);
                },
                .min, .max => {
                    // The first two as the operands of a binary operator:
                    // a constant or a variable needs no push and no pop.
                    for (f.args[1..], 1..) |arg, n| {
                        if (n == 1) {
                            try g.operands(f.args[0], arg);
                        } else {
                            try g.rtCall(.push);
                            try g.expr(arg);
                            try g.rtCall(.pop_left);
                        }
                        // Keep ACC when ACC < B for min, ACC >= B for max.
                        const keep = try g.label();
                        try g.lessN(g.acc(0), g.bz(0));
                        try g.branch(if (f.f == .min) .bmi else .bpl, keep);
                        for (0..2) |i| {
                            try g.o(.lda, .zp, g.bz(@intCast(i)));
                            try g.o(.sta, .zp, g.acc(@intCast(i)));
                        }
                        g.bind(keep);
                    }
                },
            },
        }
    }

    /// ACC >>= k, arithmetic, k from 1 to 15. 8 or more moves the high
    /// byte to the low byte and fills the high byte with the sign; up to
    /// 2 more shifts, or a shift of 1 or 2, are inline: CMP #$80 puts the
    /// sign in C for the ROR.
    fn shrConst(g: *Gen, k0: u8) Error!void {
        var k = k0;
        if (k >= 8) {
            try g.o(.lda, .zp, g.acc(1));
            try g.o(.sta, .zp, g.acc(0));
            try g.o(.lda, .imm, 0);
            try g.o(.ldx, .zp, g.acc(1));
            const pos = try g.label();
            try g.branch(.bpl, pos);
            try g.o(.lda, .imm, 0xff);
            g.bind(pos);
            try g.o(.sta, .zp, g.acc(1));
            k -= 8;
        }
        if (k == 0) return;
        if (k > 2) {
            try g.o(.ldx, .imm, k);
            return g.rtCall(.shr_x);
        }
        try g.o(.lda, .zp, g.acc(1));
        for (0..k) |_| {
            try g.o(.cmp, .imm, 0x80);
            try g.o0(.ror);
            try g.o(.ror, .zp, g.acc(0));
        }
        try g.o(.sta, .zp, g.acc(1));
    }

    /// k when `x` is the int constant 2^k, with k from 1 to 14.
    fn pow2(x: *const Expr) ?u8 {
        if (x.k != .int) return null;
        const v = x.k.int;
        if (v < 2 or v > 16384 or v & (v - 1) != 0) return null;
        return @intCast(@ctz(@as(u32, @intCast(v))));
    }

    /// A constant from 3 to 255 that is not a power of two, or 256 times
    /// a power of two up to 8.
    fn mulSmall(x: *const Expr) ?u16 {
        if (x.k != .int) return null;
        const v = x.k.int;
        if (v < 3 or v > 2048) return null;
        const c: u16 = @intCast(v);
        if (c >= 256) {
            if (c & 0xff != 0 or (c >> 8) & ((c >> 8) - 1) != 0) return null;
            return c;
        }
        return if (c & (c - 1) != 0) c else null;
    }

    /// ACC = ACC * C, with the overflow stop, for a constant of mulSmall.
    /// 256 times is a move of the low byte, when the high byte is the
    /// sign of the low byte; then a double is ASL of the low byte and ADC
    /// of the high byte to itself, so V is the signed overflow of the 16
    /// bits. The others go to the routine mulc, with no loop of 16 steps.
    fn mulConst(g: *Gen, c0: u16) Error!void {
        var c = c0;
        if (c < 256) {
            try g.o(.lda, .imm, c);
            try g.o(.sta, .zp, g.bz(0));
            try g.setLine();
            try g.rtCall(.mulc);
            return;
        }
        try g.o(.lda, .zp, g.acc(0));
        try g.o0(.asl);
        try g.o(.lda, .zp, g.acc(1));
        try g.o(.adc, .imm, 0);
        const ok = try g.label();
        try g.branch(.beq, ok);
        try g.o0(.clv);
        try g.o(.lda, .imm, 0x40);
        try g.o(.adc, .imm, 0x40);
        g.bind(ok);
        try g.overflowCheck();
        try g.o(.lda, .zp, g.acc(0));
        try g.o(.sta, .zp, g.acc(1));
        try g.o(.lda, .imm, 0);
        try g.o(.sta, .zp, g.acc(0));
        c >>= 8;
        while (c > 1) : (c >>= 1) {
            try g.o(.asl, .zp, g.acc(0));
            try g.o(.lda, .zp, g.acc(1));
            try g.o(.adc, .zp, g.acc(1));
            try g.o(.sta, .zp, g.acc(1));
            try g.overflowCheck();
        }
    }

    fn binary(g: *Gen, op: front.BinOp, x: *const Expr, y: *const Expr) Error!void {
        switch (op) {
            .land, .lor => {
                // A short circuit, as in Tcl.
                const end = try g.label();
                const rhs = try g.label();
                try g.expr(x);
                try g.o(.lda, .zp, g.acc(0));
                try g.o(.ora, .zp, g.acc(1));
                if (op == .land) {
                    // 0 ends with 0, and ACC is 0.
                    try g.branch(.bne, rhs);
                } else {
                    try g.branch(.beq, rhs);
                    try g.ldAcc(1);
                }
                try g.jmp(end);
                g.bind(rhs);
                try g.expr(y);
                try g.truthAcc();
                g.bind(end);
                return;
            },
            // A multiply, a divide, or a remainder by a constant power of
            // two is a shift or a mask: the same results and the same
            // overflow stop, with no loop of 16 steps. Division rounds
            // down in Tcl, as the arithmetic shift does.
            .mul, .div, .mod => {
                if (op == .mul) {
                    const cy = mulSmall(y);
                    const cx = mulSmall(x);
                    if (cy != null or cx != null) {
                        const c = if (cy) |c| c else cx.?;
                        try g.expr(if (cy != null) x else y);
                        try g.mulConst(c);
                        return;
                    }
                }
                const swap = op == .mul and pow2(x) != null and pow2(y) == null;
                const v = if (swap) x else y;
                const other = if (swap) y else x;
                if (pow2(v)) |k| {
                    try g.expr(other);
                    if (op == .mod) {
                        const m: u16 = @intCast((@as(u32, 1) << @intCast(k)) - 1);
                        try g.o(.lda, .zp, g.acc(0));
                        try g.o(.@"and", .imm, m & 0xff);
                        try g.o(.sta, .zp, g.acc(0));
                        try g.o(.lda, .zp, g.acc(1));
                        try g.o(.@"and", .imm, m >> 8);
                        try g.o(.sta, .zp, g.acc(1));
                        return;
                    }
                    if (op == .div) return g.shrConst(k);
                    if (k >= 1 and k <= 7) {
                        try g.setLine();
                        try g.o(.ldx, .imm, k);
                        return g.rtCall(.shl_x);
                    }
                    try g.o(.lda, .imm, k);
                    try g.o(.sta, .zp, g.bz(0));
                    try g.o(.lda, .imm, 0);
                    try g.o(.sta, .zp, g.bz(1));
                    try g.setLine();
                    try g.rtCall(.shl);
                    return;
                }
            },
            // A right shift by a constant from 1 to 15 needs no checks of
            // the count.
            .shr => if (y.k == .int and y.k.int >= 1 and y.k.int <= 15) {
                try g.expr(x);
                return g.shrConst(@intCast(y.k.int));
            },
            // A left shift by a constant from 1 to 7: one check of the
            // overflow, then the shifts.
            .shl => if (y.k == .int and y.k.int >= 1 and y.k.int <= 7) {
                try g.expr(x);
                try g.setLine();
                try g.o(.ldx, .imm, @intCast(y.k.int));
                return g.rtCall(.shl_x);
            },
            else => {},
        }
        // Two operands of + - & | ^ that are each a constant, a global, or
        // a variable of a static frame: each byte is LDA, the op with the
        // other side, and STA, with no copy to ACC or B first.
        // A constant on the left of + & | ^ goes to the right.
        const sw = op != .sub and constVal(x) != null and constVal(y) == null and g.wordSimple(y);
        const lx = if (sw) y else x;
        const ry = if (sw) x else y;
        if ((op == .add or op == .sub or op == .band or op == .bor or op == .bxor) and
            g.wordSimple(lx) and g.wordSimple(ry) and constVal(lx) == null and
            (constVal(ry) == null or op == .add or op == .sub))
        {
            const f: enc.Op = switch (op) {
                .add => .adc,
                .sub => .sbc,
                .band => .@"and",
                .bor => .ora,
                else => .eor,
            };
            if (op == .add) try g.o0(.clc);
            if (op == .sub) try g.o0(.sec);
            for (0..2) |i| {
                try g.opByte(.lda, lx, @intCast(i));
                try g.opByte(f, ry, @intCast(i));
                try g.o(.sta, .zp, g.acc(@intCast(i)));
            }
            if (op == .add or op == .sub) try g.overflowCheck();
            return;
        }
        // A constant operand of + - & | ^ is the operand of ADC, SBC, AND,
        // ORA, or EOR: no load of B. The constant can be on either side
        // of + & | ^.
        if (op == .add or op == .sub or op == .band or op == .bor or op == .bxor) {
            const yc = constVal(y);
            const xc = constVal(x);
            const other: ?*const Expr = if (yc != null) x else if (xc != null and op != .sub) y else null;
            if (other) |e| {
                const v = try g.int16(if (yc) |c| c else xc.?);
                if (constVal(e) == null and g.lowSimple(e)) return g.varConstOp(op, e, v);
                try g.expr(e);
                const f: enc.Op = switch (op) {
                    .add => .adc,
                    .sub => .sbc,
                    .band => .@"and",
                    .bor => .ora,
                    else => .eor,
                };
                if (op == .add) try g.o0(.clc);
                if (op == .sub) try g.o0(.sec);
                for (0..2) |i| {
                    const part: u16 = if (i == 0) v & 0xff else v >> 8;
                    // An AND with $FF or an ORA or EOR with 0 keeps the
                    // byte; an AND with 0 clears it.
                    if (op != .add and op != .sub) {
                        if ((op == .band and part == 0xff) or (op != .band and part == 0)) continue;
                    }
                    if (op == .band and part == 0) {
                        try g.o(.lda, .imm, 0);
                    } else {
                        try g.o(.lda, .zp, g.acc(@intCast(i)));
                        try g.o(f, .imm, part);
                    }
                    try g.o(.sta, .zp, g.acc(@intCast(i)));
                }
                if (op == .add or op == .sub) try g.overflowCheck();
                return;
            }
        }
        // One side a global or a variable of a static frame: the other
        // side goes to ACC, and the op reads the variable from its place,
        // with no copy to B. + & | ^ can swap their sides.
        if (op == .add or op == .sub or op == .band or op == .bor or op == .bxor) {
            const commute = op != .sub;
            const v: ?*const Expr = if (g.wordSimple(y)) y else if (commute and g.wordSimple(x) and pure(y)) x else null;
            if (v) |side| {
                const other = if (side == y) x else y;
                try g.expr(other);
        // A variable operand of + - & | ^ is the operand of ADC, SBC,
        // AND, ORA, or EOR, with no copy in B: on the right, or on the
        // left of + & | ^ when the right side has no effect.
        if (op == .add or op == .sub or op == .band or op == .bor or op == .bxor) {
            const yv = g.plainVar(y);
            const xv = g.plainVar(x);
            const m: ?*const Expr = if (yv) y else if (xv and op != .sub and pure(y)) x else null;
            if (m) |mv| {
                const e = if (mv == y) x else y;
                const f: enc.Op = switch (op) {
                    .add => .adc,
                    .sub => .sbc,
                    .band => .@"and",
                    .bor => .ora,
                    else => .eor,
                };
                if (op == .add) try g.o0(.clc);
                if (op == .sub) try g.o0(.sec);
                for (0..2) |i| {
                    try g.o(.lda, .zp, g.acc(@intCast(i)));
                    try g.opByte(f, side, @intCast(i));
                const ev = g.plainVar(e);
                if (!ev) try g.expr(e);
                if (op == .add) try g.o0(.clc);
                if (op == .sub) try g.o0(.sec);
                for (0..2) |i| {
                    if (ev) try g.varOp(.lda, e, @intCast(i)) else try g.o(.lda, .zp, g.acc(@intCast(i)));
                    try g.varOp(f, mv, @intCast(i));
                    try g.o(.sta, .zp, g.acc(@intCast(i)));
                }
                if (op == .add or op == .sub) try g.overflowCheck();
                return;
            }
        }
        try g.operands(x, y);
        const a0 = g.acc(0);
        const b0 = g.bz(0);
        switch (op) {
            .add, .sub => {
                try g.o0(if (op == .add) .clc else .sec);
                for (0..2) |i| {
                    try g.o(.lda, .zp, a0 + @as(u16, @intCast(i)));
                    try g.o(if (op == .add) .adc else .sbc, .zp, b0 + @as(u16, @intCast(i)));
                    try g.o(.sta, .zp, a0 + @as(u16, @intCast(i)));
                }
                try g.overflowCheck();
            },
            .band, .bor, .bxor => {
                const f: enc.Op = switch (op) {
                    .band => .@"and",
                    .bor => .ora,
                    else => .eor,
                };
                for (0..2) |i| {
                    try g.o(.lda, .zp, a0 + @as(u16, @intCast(i)));
                    try g.o(f, .zp, b0 + @as(u16, @intCast(i)));
                    try g.o(.sta, .zp, a0 + @as(u16, @intCast(i)));
                }
            },
            .mul, .div, .mod, .shl, .shr => {
                try g.setLine();
                try g.rtCall(switch (op) {
                    .mul => .mul,
                    .div => .div,
                    .mod => .mod,
                    .shl => .shl,
                    else => .shr,
                });
            },
            .eq, .ne => {
                const d = try g.label();
                try g.o(.ldx, .imm, @intFromBool(op == .ne));
                try g.o(.lda, .zp, a0);
                try g.o(.cmp, .zp, b0);
                try g.branch(.bne, d);
                try g.o(.lda, .zp, a0 + 1);
                try g.o(.cmp, .zp, b0 + 1);
                try g.branch(.bne, d);
                try g.o0(if (op == .eq) .inx else .dex);
                g.bind(d);
                try g.accFromX();
            },
            .lt => try g.rtCall(.lt),
            .ge => try g.rtCall(.ge),
            .gt => try g.rtCall(.gt),
            .le => try g.rtCall(.le),
            .land, .lor => unreachable,
        }
    }

    /// ACC = an address: a literal from 0 to 65535, or an int whose 16
    /// bits are the address.
    fn addrExpr(g: *Gen, x: *const Expr) Error!void {
        if (x.k == .int and x.k.int >= 0 and x.k.int <= 65535) return g.ldAcc(@intCast(x.k.int));
        if (constVal(x)) |v| return g.ldAcc(@bitCast(@as(i16, @intCast(v))));
        return g.expr(x);
    }

    fn builtin(g: *Gen, c: Cmd, args: []const *Expr) Error!void {
        if (g.board.nes) switch (c) {
            .sid_volume, .sid_freq, .sid_pulse, .sid_wave, .sid_gate, .sid_adsr, .sid_filter, .sid_note, .sid_note_name => return g.fail("{s} has no SID: poke the APU at $4000", .{g.board.name}),
            .raster_at, .raster, .raster_off => return g.fail("{s} has no raster interrupt: the NMI comes at each vblank", .{g.board.name}),
            else => {},
        };
        switch (c) {
            .chr => {
                // The bytes go into the CHR ROM of the cartridge at ADDR.
                const addr: u32 = @intCast(args[0].k.int);
                const bytes = g.prog.data[@intCast(args[1].k.int)];
                const b = g.board;
                if (!b.nes) return g.fail("ztcl::board::chr: {s} has no CHR ROM", .{b.name});
                if (addr + bytes.len > b.chr_size) return g.fail("ztcl::board::chr: the bytes from {d} to {d} are not in the CHR ROM of {s}, 0 to {d}", .{ addr, addr + bytes.len, b.name, b.chr_size });
                for (g.chr_placed.items) |q| {
                    if (addr < q.addr + q.bytes.len and q.addr < addr + bytes.len) return g.fail("ztcl::board::chr: the bytes at {d} and the bytes at {d} overlap", .{ addr, q.addr });
                }
                try g.chr_placed.append(g.gpa, .{ .addr = addr, .bytes = bytes });
                return;
            },
            .far => {
                // The bytes go into bank BANK of the PRG ROM at ADDR, from
                // $8000 to $BFFF.
                const b = g.board;
                const bank: u32 = @intCast(args[0].k.int);
                const addr: u32 = @intCast(args[1].k.int);
                const bytes = g.prog.data[@intCast(args[2].k.int)];
                if (b.prg_banks <= 2) return g.fail("ztcl::board::far: {s} has no banks of PRG ROM: see the board nes-uxrom", .{b.name});
                if (bank < 1 or bank > nes.chr_bank) return g.fail("ztcl::board::far: no bank {d}: the banks of data are 1 to {d}", .{ bank, nes.chr_bank });
                if (addr < 0x8000 or addr + bytes.len > 0xc000) return g.fail("ztcl::board::far: the bytes from {d} to {d} are not in the window of a bank, 32768 to 49152", .{ addr, addr + bytes.len });
                if (bank == nes.chr_bank and addr < 0x8000 + b.chr_size) return g.fail("ztcl::board::far: bank {d} holds the tiles from 32768 to {d}", .{ bank, 0x8000 + b.chr_size });
                for (g.far_placed.items) |q| {
                    if (q.bank == bank and addr < q.addr + q.bytes.len and q.addr < addr + bytes.len) return g.fail("ztcl::board::far: the bytes at {d} and the bytes at {d} of bank {d} overlap", .{ addr, q.addr, bank });
                }
                try g.far_placed.append(g.gpa, .{ .bank = @intCast(bank), .addr = @intCast(addr), .bytes = bytes });
                return;
            },
            .farpeek, .farpeekw => {
                // T = ADDR and X = BANK, then the routine of the fixed
                // area reads 2 bytes into ACC.
                const b = g.board;
                if (b.prg_banks <= 2) return g.fail("ztcl::board::{s}: {s} has no banks of PRG ROM: see the board nes-uxrom", .{ @tagName(c), b.name });
                const kb = constVal(args[0]);
                if (kb == null) {
                    if (!pure(args[0]) or !pure(args[1])) return g.fail("ztcl::board::{s}: the bank and the address are a constant, a variable, or an expression of them", .{@tagName(c)});
                    try g.expr(args[0]);
                    try g.o(.lda, .zp, g.acc(0));
                    try g.o0(.pha);
                }
                try g.addrExpr(args[1]);
                try g.o(.lda, .zp, g.acc(0));
                try g.o(.sta, .zp, g.tz(0));
                try g.o(.lda, .zp, g.acc(1));
                try g.o(.sta, .zp, g.tz(1));
                if (kb) |k| {
                    try g.o(.ldx, .imm, @as(u16, @bitCast(@as(i16, @intCast(k)))) & 0xff);
                } else {
                    try g.o0(.pla);
                    try g.o0(.tax);
                }
                try g.o(.jsr, .abs, g.fixed.?.farpeek);
                if (c == .farpeek) {
                    try g.o(.lda, .imm, 0);
                    try g.o(.sta, .zp, g.acc(1));
                }
                return;
            },
            // A literal address is the operand of LDA or STA; an int is a
            // pointer in ACC or T, its 16 bits read as an address.
            .peek_at => {
                try g.o(.lda, .abs, @intCast(args[0].k.int));
                try g.o(.sta, .zp, g.acc(0));
                try g.o(.lda, .imm, 0);
                try g.o(.sta, .zp, g.acc(1));
                return;
            },
            .peekw_at => {
                const at: u16 = @intCast(args[0].k.int);
                try g.o(.lda, .abs, at);
                try g.o(.sta, .zp, g.acc(0));
                try g.o(.lda, .abs, at +% 1);
                try g.o(.sta, .zp, g.acc(1));
                return;
            },
            .peekw => {
                try g.addrExpr(args[0]);
                try g.o(.ldy, .imm, 1);
                try g.o(.lda, .indy, g.acc(0));
                try g.o0(.tax);
                try g.o0(.dey);
                try g.o(.lda, .indy, g.acc(0));
                try g.o(.sta, .zp, g.acc(0));
                try g.o(.stx, .zp, g.acc(1));
                return;
            },
            .peek => {
                try g.addrExpr(args[0]);
                try g.o(.ldy, .imm, 0);
                try g.o(.lda, .indy, g.acc(0));
                try g.o(.sta, .zp, g.acc(0));
                try g.o(.sty, .zp, g.acc(1));
                return;
            },
            .poke_at => {
                if (g.lowSimple(args[1])) try g.ldaLow(args[1]) else {
                    try g.expr(args[1]);
                    try g.o(.lda, .zp, g.acc(0));
                }
                try g.o(.sta, .abs, @intCast(args[0].k.int));
                return;
            },
            .poke => {
                // A constant address is the operand of STA. A value that
                // one LDA loads needs no push and no pop: ACC holds the
                // address, and LDA reads the value from its place.
                if (constVal(args[0])) |v| {
                    if (g.lowable(args[1])) {
                        try g.lowByte(args[1]);
                    } else {
                    if (g.lowSimple(args[1])) try g.ldaLow(args[1]) else {
                        try g.expr(args[1]);
                        try g.o(.lda, .zp, g.acc(0));
                    }
                    try g.o(.sta, .abs, @as(u16, @bitCast(@as(i16, @intCast(v)))));
                    return;
                }
                if (g.lowable(args[1])) {
                    try g.addrExpr(args[0]);
                    try g.lowByte(args[1]);
                    try g.o(.ldy, .imm, 0);
                    try g.o(.sta, .indy, g.acc(0));
                    return;
                }
                // Two sides with no effect: the value first, its byte on
                // the stack of the 6502 while the address goes to ACC.
                // The order gives the same result, and a stop is on the
                // line of the poke.
                if (pure(args[0]) and pure(args[1])) {
                    try g.expr(args[1]);
                    try g.o(.lda, .zp, g.acc(0));
                    try g.o0(.pha);
                    try g.addrExpr(args[0]);
                    try g.o0(.pla);
                    try g.o(.ldy, .imm, 0);
                    try g.o(.sta, .indy, g.acc(0));
                    return;
                }
                try g.addrExpr(args[0]);
                try g.rtCall(.push);
                try g.expr(args[1]);
                try g.rtCall(.pop_t);
                try g.o(.ldy, .imm, 0);
                try g.o(.lda, .zp, g.acc(0));
                try g.o(.sta, .indy, g.tz(0));
                return;
            },
            .data => {
                // The bytes go into the image at ADDR: LOAD puts them
                // there, and the code has no copy.
                const addr: u32 = @intCast(args[0].k.int);
                const bytes = g.prog.data[@intCast(args[1].k.int)];
                const b = g.board;
                if (b.data_hi == 0) return g.fail("ztcl::board::data has no memory on {s}", .{b.name});
                const in_data = addr >= b.data_lo and addr + bytes.len <= b.data_hi;
                const in_ram = !b.nes and addr >= b.load + 12 and addr + bytes.len <= b.ram_end;
                if (!in_data and !in_ram) return g.fail("ztcl::board::data: the bytes from {d} to {d} are not in the RAM of the program, {d} to {d}, or in the data memory of {s}, {d} to {d}", .{ addr, addr + bytes.len, b.load + 12, b.ram_end, b.name, b.data_lo, b.data_hi });
                for (g.placed.items) |q| {
                    if (addr < q.addr + q.bytes.len and q.addr < addr + bytes.len) return g.fail("ztcl::board::data: the bytes at {d} and the bytes at {d} overlap", .{ addr, q.addr });
                }
                try g.placed.append(g.gpa, .{ .addr = @intCast(addr), .bytes = bytes });
                return;
            },
            .raster_at, .raster => {
                if (c == .raster_at) try g.ldAcc(@intCast(args[0].k.int)) else try g.addrExpr(args[0]);
                try g.rtCall(if (g.rt.fast) .raster_hw_on else .raster_on);
                return;
            },
            .raster_off => {
                try g.rtCall(.raster_off);
                return;
            },
            .copy, .fill => {
                // copy: W = DST, T = SRC, W + 2 = COUNT. fill: W = DST,
                // W + 2 = COUNT, B = VALUE. A COUNT of 0 or below does
                // nothing.
                const w = g.board.zp.w;
                // A constant COUNT above 0 and pure addresses need no
                // stack and no test of the count: SRC goes to T, then
                // DST to W, and the code of DST keeps T.
                const count = constVal(args[if (c == .copy) 2 else 1]);
                if (count != null and count.? > 0 and keepsT(args[0]) and
                    (if (c == .copy) keepsT(args[1]) else g.lowSimple(args[2])))
                {
                    const n: u16 = @intCast(count.?);
                    if (c == .copy) try g.addrTo(args[1], g.tz(0));
                    try g.addrTo(args[0], w);
                    if (c == .fill) {
                        try g.ldaLow(args[2]);
                        try g.o(.sta, .zp, g.bz(0));
                    }
                    try g.o(.lda, .imm, n & 0xff);
                    try g.o(.sta, .zp, w + 2);
                    try g.o(.lda, .imm, n >> 8);
                    try g.o(.sta, .zp, w + 3);
                    try g.rtCall(if (c == .copy) .copy else .fill);
                    return;
                }
                const skip = try g.label();
                try g.addrExpr(args[0]);
                try g.rtCall(.push);
                if (c == .copy) try g.addrExpr(args[1]) else try g.expr(args[1]);
                try g.rtCall(.push);
                try g.expr(args[2]);
                if (c == .copy) {
                    try g.o(.lda, .zp, g.acc(0));
                    try g.o(.sta, .zp, w + 2);
                    try g.o(.lda, .zp, g.acc(1));
                    try g.o(.sta, .zp, w + 3);
                    try g.rtCall(.pop_t);
                    try g.o(.lda, .zp, g.tz(0));
                    try g.o(.sta, .zp, g.bz(0));
                    try g.o(.lda, .zp, g.tz(1));
                    try g.o(.sta, .zp, g.bz(1));
                } else {
                    try g.o(.lda, .zp, g.acc(0));
                    try g.o(.sta, .zp, g.bz(0));
                    try g.rtCall(.pop_t);
                    try g.o(.lda, .zp, g.tz(0));
                    try g.o(.sta, .zp, w + 2);
                    try g.o(.lda, .zp, g.tz(1));
                    try g.o(.sta, .zp, w + 3);
                }
                try g.rtCall(.pop_t);
                try g.o(.lda, .zp, g.tz(0));
                try g.o(.sta, .zp, w);
                try g.o(.lda, .zp, g.tz(1));
                try g.o(.sta, .zp, w + 1);
                if (c == .copy) {
                    try g.o(.lda, .zp, g.bz(0));
                    try g.o(.sta, .zp, g.tz(0));
                    try g.o(.lda, .zp, g.bz(1));
                    try g.o(.sta, .zp, g.tz(1));
                }
                try g.o(.lda, .zp, w + 3);
                try g.branch(.bmi, skip);
                try g.o(.ora, .zp, w + 2);
                try g.branch(.beq, skip);
                try g.rtCall(if (c == .copy) .copy else .fill);
                g.bind(skip);
                return;
            },
            else => {},
        }
        if (c == .sid_note or c == .sid_note_name) {
            // Set the frequency, gate on, wait MS, gate off.
            try g.expr(args[0]);
            try g.rtCall(.push);
            if (c == .sid_note) {
                try g.expr(args[1]);
            } else {
                try g.ldAcc(@intCast(args[1].k.int));
            }
            try g.setLine();
            try g.rtCall(if (c == .sid_note) .sid_freq else .sid_reg);
            try g.ldAcc(1);
            try g.rtCall(.sid_gate);
            try g.expr(args[2]);
            try g.setLine();
            try g.rtCall(.delay);
            try g.ldAcc(0);
            try g.rtCall(.sid_gate);
            try g.o(.ldx, .imm, 2);
            try g.rtCall(.drop);
            return;
        }
        for (args, 0..) |arg, i| {
            try g.expr(arg);
            if (i + 1 < args.len) try g.rtCall(.push);
        }
        try g.setLine();
        try g.rtCall(switch (c) {
            .after => .delay,
            .sid_volume => .sid_volume,
            .sid_freq => .sid_freq,
            .sid_pulse => .sid_pulse,
            .sid_wave => .sid_wave,
            .sid_gate => .sid_gate,
            .sid_adsr => .sid_adsr,
            .sid_filter => .sid_filter,
            .sid_note, .sid_note_name, .peek_at, .peek, .poke_at, .poke, .data, .raster_at, .raster, .raster_off, .copy, .fill, .peekw_at, .peekw, .chr, .far, .farpeek, .farpeekw => unreachable,
        });
        if (args.len > 1) {
            try g.o(.ldx, .imm, @intCast(2 * (args.len - 1)));
            try g.rtCall(.drop);
        }
    }
};

/// Compiles a checked program for `board`.
/// Two passes: the first finds the conditional jumps that a short
/// branch reaches, and the second writes them as short branches. `gpa`
/// is an arena, so the first pass needs no free.
pub fn build(gpa: std.mem.Allocator, board: *const Board, prog: front.Program, diag: *front.Diag) Error!Image {
    var g1: Gen = .{ .gpa = gpa, .board = board, .prog = prog, .diag = diag };
    // An error of the first pass, such as code that does not fit, comes
    // again from the second pass, or goes away with the smaller code.
    _ = g1.build() catch {};
    const short = try gpa.alloc(bool, g1.sites.items.len);
    for (g1.sites.items, short) |site, *sh| {
        sh.* = false;
        if (site.label >= g1.a.labels.items.len) continue;
        const t = g1.a.labels.items[site.label] orelse continue;
        const d = @as(i64, t) - @as(i64, site.at);
        sh.* = d >= -128 and d <= 127;
    }
    var g: Gen = .{ .gpa = gpa, .board = board, .prog = prog, .diag = diag, .short = short };
    return g.build();
}

const Interp = @import("../interp/interp.zig").Interp;

/// Checks and compiles `text` for `board`. `a` is an arena: the image
/// lives in it.
pub fn compile(a: std.mem.Allocator, board: *const Board, text: []const u8, diag: *front.Diag) Error!Image {
    const it = try a.create(Interp);
    try it.init(a);
    defer it.deinit();
    const prog = try front.check(it, a, &profile, text, diag);
    return build(a, board, prog, diag);
}

pub const RunResult = struct {
    out: []const u8,
    stop: sim.Stop,
    /// The status byte at the stop: a `rt.Code`.
    code: u8,
    cycles: u64,
    /// On the NES: the frames, the counts of the budget, and the PNG of
    /// each frame of `shots`.
    frames: u64 = 0,
    work_max: u64 = 0,
    works: u64 = 0,
    late: u64 = 0,
    vblank_max: u64 = 0,
    bad: u64 = 0,
    pngs: []const struct { frame: u64, png: []u8 } = &.{},
};

pub const RunOptions = struct {
    max_cycles: u64 = 100_000_000,
    /// The cycles of each mark of the image, when not null: one count
    /// for each mark, in the order of `Image.marks`.
    profile: ?[]u64 = null,
    /// The writes to the SID, when not null.
    sid: ?*std.ArrayList(sim.SidWrite) = null,
    /// On the NES: the writes to the APU, the pad of each frame, the
    /// frames to keep as PNG, and the most frames, 0 for no limit.
    apu: ?*std.ArrayList(nes_sim.ApuWrite) = null,
    pads: []const u8 = &.{},
    shots: []const u64 = &.{},
    max_frames: u64 = 0,
};

/// Runs an image in the simulator. The output lives in `gpa`.
pub fn simulate(gpa: std.mem.Allocator, img: Image, opts: RunOptions) !RunResult {
    var c = try sim.Cpu.init(gpa);
    defer c.deinit();
    // A UxROM cartridge has more PRG ROM than the 32 KB of the CPU: bank 0
    // at $8000 and the last bank at $C000.
    const banked = img.nes and img.bytes.len > 0x8000;
    if (banked) {
        try c.load(0x8000, img.bytes[0..0x4000]);
        try c.load(0xc000, img.bytes[img.bytes.len - 0x4000 ..]);
    } else try c.load(img.load, img.bytes);
    c.pc = img.entry();
    c.sid = opts.sid;
    var machine: ?*nes_sim.Nes = null;
    defer if (machine) |m| {
        m.deinit();
        gpa.destroy(m);
    };
    if (img.nes) {
        const m = try gpa.create(nes_sim.Nes);
        m.* = .{ .gpa = gpa, .chr = img.chr, .mapper = img.mapper, .pads = opts.pads, .shots = opts.shots, .apu = opts.apu };
        if (banked) {
            m.chr_ram = try gpa.alloc(u8, 0x2000);
            @memset(m.chr_ram, 0);
            m.chr = m.chr_ram;
            m.prg = img.bytes;
        }
        machine = m;
        c.nes = m;
        c.max_frames = opts.max_frames;
    }
    var counts: ?*[0x10000]u64 = null;
    if (opts.profile != null) {
        counts = try gpa.create([0x10000]u64);
        @memset(counts.?, 0);
    }
    defer if (counts) |p| gpa.destroy(p);
    c.profile = counts;
    const st = c.run(opts.max_cycles);
    if (opts.profile) |out| {
        @memset(out, 0);
        // Each address counts for the last mark at or below it; the
        // KERNAL and the code below the first mark count for none.
        var m: usize = 0;
        for (counts.?, 0..) |n, at| {
            if (n == 0) continue;
            while (m + 1 < img.marks.len and img.marks[m + 1].addr <= at) m += 1;
            if (img.marks.len > 0 and img.marks[m].addr <= at) out[m] += n;
        }
    }
    var r: RunResult = .{
        .out = try gpa.dupe(u8, c.out.items),
        .stop = st,
        .code = c.mem[img.static_addr + rt_mod.static.status],
        .cycles = c.cycles,
    };
    if (machine) |m| {
        r.frames = m.frames;
        r.work_max = m.work_max;
        r.works = m.works;
        r.late = m.late;
        r.vblank_max = m.vblank_max;
        r.bad = m.bad;
        const ps = try gpa.alloc(@typeInfo(@TypeOf(r.pngs)).pointer.child, m.pngs.items.len);
        for (m.pngs.items, ps) |p, *q| q.* = .{ .frame = p.frame, .png = try gpa.dupe(u8, p.png) };
        r.pngs = ps;
    }
    return r;
}
