//! The Raspberry Pi Zero 2 W back end of the subset compiler: the
//! profile of the board commands, and the AArch64 code of a checked
//! `front.Program` as a `kernel8.img` (docs/dev/pizero-plan.md).
//!
//! The image is the code, then the data: the texts of `puts` and of the
//! stops. The firmware of the GPU loads it at 0x80000 and starts each
//! core there. The start code parks cores 1 to 3 in `wfe`, puts the
//! stack of core 0 below the image, clears the static data after the
//! image (the start of the timer, the latch of the pins, the globals,
//! and the arrays), sets the PL011 UART on GPIO 14 and 15, and calls
//! the top level. The end of the script, or a stop, waits in `wfe` with
//! the code of the stop in x0.
//!
//! The code of an expression leaves its value in x0. A binary operator
//! computes its left side, pushes it (16 bytes, so sp stays aligned),
//! computes its right side, moves it to x1, and pops the left side to
//! x0. So each temporary value is on the stack, and a call keeps no
//! value in a register. x28 points at the static data for the whole
//! run. A proc gets its arguments in x0 to x7; it saves x29 and x30,
//! moves sp down by its slots, points x29 at them, and stores the
//! arguments. A slot is at x29 + 8 * i. A proc checks that x29 stays
//! above the limit of the stack.
//!
//! An int has 64 bits. An add, a subtract, a multiply, a negation, or a
//! left shift whose result does not fit stops the program with
//! `integer overflow`, where Tcl would go on with a bigger int. The
//! division rounds down and the remainder has the sign of the divisor,
//! as in Tcl (`expr.intOp`).
//!
//! The routines of the board (the pins, the clock, the UART, and the
//! printing of an int) are code after the procs, which the code calls
//! with `bl`. A routine may change x0 to x15 and keeps the rest.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const a64 = @import("../jit/a64.zig");
const board = @import("board.zig");
const front = @import("../subset/front.zig");
const sim = @import("sim.zig");

const Asm = a64.Asm;
const Label = a64.Label;
const Reg = a64.Reg;
const Expr = front.Expr;
const Stmt = front.Stmt;

/// The commands of the board, in the order of `profile.builtins`.
pub const Cmd = enum { pin_mode, pin_write, pin_read, pin_toggle, millis, after, uart_read, uart_write };

pub const profile: front.Profile = .{
    .name = "pizero2w",
    .array_cmd = "ztcl::board::array",
    .doubles = false,
    .int_bits = 64,
    .funcs = &.{ .int, .abs, .min, .max },
    .builtins = &.{
        .{ .cmd = "ztcl::board::pin", .sub = "mode", .args = &.{ .{ .value = .int }, .{ .word = &.{ "in", "out", "pullup" } } }, .usage = "ztcl::board::pin mode PIN in|out|pullup" },
        .{ .cmd = "ztcl::board::pin", .sub = "write", .args = &.{ .{ .value = .int }, .{ .value = .int } }, .usage = "ztcl::board::pin write PIN 0|1" },
        .{ .cmd = "ztcl::board::pin", .sub = "read", .args = &.{.{ .value = .int }}, .result = .int, .usage = "ztcl::board::pin read PIN" },
        .{ .cmd = "ztcl::board::pin", .sub = "toggle", .args = &.{.{ .value = .int }}, .usage = "ztcl::board::pin toggle PIN" },
        .{ .cmd = "clock", .sub = "milliseconds", .result = .int, .usage = "clock milliseconds" },
        .{ .cmd = "after", .args = &.{.{ .value = .int }}, .usage = "after MS" },
        .{ .cmd = "ztcl::board::uart", .sub = "read", .result = .int, .usage = "ztcl::board::uart read" },
        .{ .cmd = "ztcl::board::uart", .sub = "write", .args = &.{.{ .value = .int }}, .usage = "ztcl::board::uart write BYTE" },
    },
    .hints = &.{
        .{ .cmd = "gets", .text = "read the serial port one byte at a time with ztcl::board::uart read" },
        .{ .cmd = "vwait", .text = "there is no event loop. Use a while loop with clock milliseconds" },
    },
};

comptime {
    std.debug.assert(profile.builtins.len == std.enums.values(Cmd).len);
}

/// The codes of the stops, in x0 at the end of a run.
pub const Code = enum(u8) {
    done = 0,
    overflow = 1,
    divide = 2,
    index = 3,
    stack = 4,
    pin = 5,
    shift = 6,
    reserved = 7,

    pub fn text(c: Code) []const u8 {
        return switch (c) {
            .done => "done",
            .overflow => "integer overflow",
            .divide => "divide by zero",
            .index => "array index out of range",
            .stack => "stack overflow",
            .pin => "no such pin",
            .shift => "negative shift argument",
            .reserved => "the pin is reserved on this board",
        };
    }
};

pub const Image = struct {
    /// The bytes of kernel8.img: the code and the data.
    bytes: []const u8,
    code_bytes: u32,
    data_bytes: u32,
    /// The static data after the image, which the start code clears.
    static_bytes: u32,
};

pub const Error = error{ Subset, OutOfMemory };

/// The static data: the start of the timer, the latch of the pins, then
/// the globals and the arrays.
const off_t0 = 0;
const off_latch = 8;
const off_globals = 16;

const Routine = enum { stop, put_byte, puts_str, print_int, pin_read_ok, pin_write_ok, latch, pin_mode, pin_write, pin_read, pin_toggle, now_us, millis, after, uart_read, uart_write };

const gpio = board.periph + board.gpio_off;
const uart = board.periph + board.uart_off;
const timer = board.periph + board.timer_off;

pub const Gen = struct {
    gpa: std.mem.Allocator,
    prog: front.Program,
    diag: *front.Diag,
    a: Asm,
    global_off: []u32 = &.{},
    array_off: []u32 = &.{},
    static_bytes: u32 = 0,
    proc_labels: []Label = &.{},
    routines: [std.enums.values(Routine).len]Label = undefined,
    strings: std.StringArrayHashMapUnmanaged(Label) = .empty,
    static_label: Label = undefined,
    frame_bytes: u32 = 0,
    exit: Label = undefined,
    loops: std.ArrayList(struct { brk: Label, cont: Label }) = .empty,
    line: u32 = 0,

    fn fail(g: *Gen, comptime fmt: []const u8, args: anytype) Error {
        g.diag.line = g.line;
        g.diag.msg = try std.fmt.allocPrint(g.gpa, fmt, args);
        return error.Subset;
    }

    /// Maps an error of the assembler.
    fn w(g: *Gen, r: a64.Error!void) Error!void {
        r catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            else => g.fail("the code does not fit the forms of AArch64: {s}", .{@errorName(err)}),
        };
    }

    fn label(g: *Gen) Error!Label {
        return g.a.newLabel();
    }

    fn rt(g: *Gen, r: Routine) Label {
        return g.routines[@backingInt(r)];
    }

    fn call(g: *Gen, r: Routine) Error!void {
        try g.w(g.a.bl(g.rt(r)));
    }

    fn push(g: *Gen, r: Reg) Error!void {
        try g.w(g.a.stpPre(r, .zr, .sp, -16));
    }

    fn pop(g: *Gen, r: Reg) Error!void {
        try g.w(g.a.ldpPost(r, if (r == .x17) .x16 else .x17, .sp, 16));
    }

    fn mov(g: *Gen, d: Reg, v: i64) Error!void {
        try g.w(g.a.movImm(d, v));
    }

    /// Stops with `code` at the current line.
    fn stop(g: *Gen, code: Code) Error!void {
        try g.mov(.x0, @backingInt(code));
        try g.mov(.x1, g.line);
        try g.w(g.a.b(g.rt(.stop)));
    }

    /// Stops with `code` unless `c` holds.
    fn stopUnless(g: *Gen, c: a64.Cond, code: Code) Error!void {
        const ok = try g.label();
        try g.w(g.a.bcond(c, ok));
        try g.stop(code);
        g.a.bind(ok);
    }

    fn ldStatic(g: *Gen, d: Reg, off: u32) Error!void {
        try g.w(g.a.load(.x, .{ .r = d }, .x28, off));
    }

    fn stStatic(g: *Gen, s: Reg, off: u32) Error!void {
        try g.w(g.a.store(.x, .{ .r = s }, .x28, off));
    }

    // ---- The image ----

    pub fn build(g: *Gen) Error!Image {
        g.a = Asm.init(g.gpa);
        for (&g.routines) |*l| l.* = try g.label();
        g.static_label = try g.label();
        var at: u32 = off_globals;
        g.global_off = try g.gpa.alloc(u32, g.prog.globals.len);
        for (g.global_off) |*o| {
            o.* = at;
            at += 8;
        }
        g.array_off = try g.gpa.alloc(u32, g.prog.arrays.len);
        for (g.prog.arrays, g.array_off) |ar, *o| {
            if (ar.ty != .int) return g.fail("array \"{s}\": doubles are not in the Pi back end yet", .{ar.name});
            o.* = at;
            at += 8 * ar.size;
        }
        g.static_bytes = (at + 15) & ~@as(u32, 15);
        for (g.prog.procs) |p| try g.collect(p.body);
        g.proc_labels = try g.gpa.alloc(Label, g.prog.procs.len);
        for (g.proc_labels) |*l| l.* = try g.label();

        try g.start();
        for (g.prog.procs, 0..) |p, i| {
            if (i != 0 and p.state != .done) continue;
            try g.genProc(@intCast(i));
        }
        try g.genRoutines();
        const code_bytes = g.a.here();

        // The data: each text, then the static data on 16 bytes.
        var it = g.strings.iterator();
        while (it.next()) |kv| {
            g.a.bind(kv.value_ptr.*);
            try g.bytes(kv.key_ptr.*);
        }
        while (g.a.here() % 16 != 0) try g.a.word(0);
        g.a.bind(g.static_label);
        g.a.finish() catch |err| return g.fail("the code is too large: {s}", .{@errorName(err)});
        const out = try g.gpa.dupe(u8, g.a.bytes());
        return .{
            .bytes = out,
            .code_bytes = code_bytes,
            .data_bytes = @intCast(out.len - code_bytes),
            .static_bytes = g.static_bytes,
        };
    }

    /// Appends `t` to the image, padded to 4 bytes.
    fn bytes(g: *Gen, t: []const u8) Error!void {
        var i: usize = 0;
        while (i < t.len) : (i += 4) {
            var four: [4]u8 = @splat(0);
            const n = @min(4, t.len - i);
            @memcpy(four[0..n], t[i..][0..n]);
            try g.a.word(std.mem.readInt(u32, &four, .little));
        }
    }

    fn string(g: *Gen, t: []const u8) Error!Label {
        if (g.strings.get(t)) |l| return l;
        const l = try g.label();
        try g.strings.put(g.gpa, t, l);
        return l;
    }

    /// Gives each text of `puts` its label.
    fn collect(g: *Gen, body: []const Stmt) Error!void {
        for (body) |s| switch (s.k) {
            .puts => |p| for (p.parts) |part| switch (part) {
                .text => |t| _ = try g.string(t),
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

    fn start(g: *Gen) Error!void {
        const a = &g.a;
        // Cores 1 to 3 wait for good.
        const main = try g.label();
        try a.word(0xD53800A1); // mrs x1, mpidr_el1
        try g.w(a.lslI(.x1, .x1, 62));
        try g.w(a.cbz(.x1, main));
        const park = try g.label();
        a.bind(park);
        try a.word(0xD503205F); // wfe
        try g.w(a.b(park));
        a.bind(main);
        try g.mov(.x9, board.load_addr);
        try g.w(a.movRR(.sp, .x9));
        // The static data starts at 0.
        try g.w(a.adr(.x28, g.static_label));
        try g.w(a.movRR(.x9, .x28));
        try g.mov(.x10, g.static_bytes / 8);
        const zero = try g.label();
        const zeroed = try g.label();
        a.bind(zero);
        try g.w(a.cbz(.x10, zeroed));
        try g.w(a.strU(.x, .{ .r = .zr }, .x9, 0));
        try g.w(a.addI(.x9, .x9, 8, false));
        try g.w(a.subI(.x10, .x10, 1, false));
        try g.w(a.b(zero));
        a.bind(zeroed);
        // The PL011 on GPIO 14 and 15 (function ALT0, 0b100), 8N1 at
        // 115200 baud with the FIFOs.
        try g.mov(.x9, uart);
        try g.w(a.strU(.w, .{ .r = .zr }, .x9, 0x30));
        try g.mov(.x10, gpio);
        try g.w(a.ldrU(.w, .{ .r = .x11 }, .x10, 0x04));
        try g.mov(.x12, ~@as(i64, 0o77 << 12));
        try g.w(a.opR(.@"and", .x11, .x11, .x12, .lsl, 0));
        try g.mov(.x12, 0o44 << 12);
        try g.w(a.opR(.orr, .x11, .x11, .x12, .lsl, 0));
        try g.w(a.strU(.w, .{ .r = .x11 }, .x10, 0x04));
        try g.mov(.x11, 0x7FF);
        try g.w(a.strU(.w, .{ .r = .x11 }, .x9, 0x44));
        try g.mov(.x11, board.uart_ibrd);
        try g.w(a.strU(.w, .{ .r = .x11 }, .x9, 0x24));
        try g.mov(.x11, board.uart_fbrd);
        try g.w(a.strU(.w, .{ .r = .x11 }, .x9, 0x28));
        try g.mov(.x11, 0x70);
        try g.w(a.strU(.w, .{ .r = .x11 }, .x9, 0x2C));
        try g.mov(.x11, 0x301);
        try g.w(a.strU(.w, .{ .r = .x11 }, .x9, 0x30));
        // `clock milliseconds` counts from here.
        try g.call(.now_us);
        try g.stStatic(.x0, off_t0);
        try g.w(a.bl(g.proc_labels[0]));
        try g.mov(.x0, 0);
        try g.halt();
    }

    fn halt(g: *Gen) Error!void {
        const l = try g.label();
        g.a.bind(l);
        try g.a.word(0xD503205F); // wfe
        try g.w(g.a.b(l));
    }

    // ---- Procs ----

    fn genProc(g: *Gen, id: u16) Error!void {
        const p = g.prog.procs[id];
        const a = &g.a;
        g.line = p.line;
        a.bind(g.proc_labels[id]);
        const slots: u32 = @intCast(p.slots.items.len);
        if (p.nargs > 8) return g.fail("proc \"{s}\" has {d} arguments: the Pi back end takes at most 8", .{ p.name, p.nargs });
        const frame = (slots * 8 + 15) & ~@as(u32, 15);
        if (frame > 4080) return g.fail("proc \"{s}\" has {d} variables: the Pi back end takes at most 510", .{ p.name, slots });
        g.frame_bytes = frame;
        g.exit = try g.label();
        try g.w(a.stpPre(.x29, .x30, .sp, -16));
        if (frame > 0) try g.w(a.subI(.sp, .sp, frame, false));
        try g.w(a.movRR(.x29, .sp));
        try g.mov(.x9, board.stack_limit);
        try g.w(a.cmpR(.x29, .x9, .lsl, 0));
        try g.stopUnless(.hs, .stack);
        for (0..slots) |i| {
            const r: Reg = if (i < p.nargs) @enumFromInt(i) else .zr;
            try g.w(a.strU(.x, .{ .r = r }, .x29, @intCast(8 * i)));
        }
        try g.block(p.body);
        try g.mov(.x0, 0);
        a.bind(g.exit);
        try g.w(a.movRR(.sp, .x29));
        if (frame > 0) try g.w(a.addI(.sp, .sp, frame, false));
        try g.w(a.ldpPost(.x29, .x30, .sp, 16));
        try g.w(a.ret());
    }

    // ---- Statements ----

    fn block(g: *Gen, body: []const Stmt) Error!void {
        for (body) |s| try g.stmt(s);
    }

    fn stmt(g: *Gen, s: Stmt) Error!void {
        const a = &g.a;
        g.line = s.line;
        switch (s.k) {
            .set_local => |x| {
                try g.expr(x.e);
                try g.w(a.strU(.x, .{ .r = .x0 }, .x29, 8 * @as(i64, x.slot)));
            },
            .set_global => |x| {
                try g.expr(x.e);
                try g.stStatic(.x0, g.global_off[x.id]);
            },
            .set_elem => |x| {
                try g.expr(x.index);
                try g.elemAddr(x.array, false);
                try g.push(.x9);
                try g.expr(x.e);
                try g.pop(.x9);
                try g.w(a.strU(.x, .{ .r = .x0 }, .x9, 0));
            },
            .append => |x| {
                try g.expr(x.e);
                try g.push(.x0);
                const len = g.global_off[g.prog.arrays[x.array].len.?];
                try g.ldStatic(.x0, len);
                try g.elemAddr(x.array, true);
                try g.pop(.x0);
                try g.w(a.strU(.x, .{ .r = .x0 }, .x9, 0));
                try g.ldStatic(.x1, len);
                try g.w(a.addI(.x1, .x1, 1, false));
                try g.stStatic(.x1, len);
            },
            .@"if" => |x| {
                const end = try g.label();
                for (x.arms) |arm| {
                    const next = try g.label();
                    g.line = s.line;
                    try g.expr(arm.cond);
                    try g.w(a.cbz(.x0, next));
                    try g.block(arm.body);
                    try g.w(a.b(end));
                    a.bind(next);
                }
                try g.block(x.els);
                a.bind(end);
            },
            .loop => |l| {
                const top = try g.label();
                const cont = try g.label();
                const brk = try g.label();
                a.bind(top);
                g.line = s.line;
                try g.expr(l.cond);
                try g.w(a.cbz(.x0, brk));
                try g.loops.append(g.gpa, .{ .brk = brk, .cont = cont });
                try g.block(l.body);
                _ = g.loops.pop();
                a.bind(cont);
                try g.block(l.step);
                try g.w(a.b(top));
                a.bind(brk);
            },
            .brk => try g.w(a.b(g.loops.items[g.loops.items.len - 1].brk)),
            .cont => try g.w(a.b(g.loops.items[g.loops.items.len - 1].cont)),
            .ret => |r| {
                if (r) |x| try g.expr(x) else try g.mov(.x0, 0);
                try g.w(a.b(g.exit));
            },
            .eval => |x| try g.expr(x),
            .puts => |p| {
                if (p.chan != 0) return g.fail("the Pi has no channel but stdout", .{});
                for (p.parts) |part| switch (part) {
                    .text => |t| {
                        try g.w(a.adr(.x0, g.strings.get(t).?));
                        try g.mov(.x1, @intCast(t.len));
                        try g.call(.puts_str);
                    },
                    .value => |x| {
                        try g.expr(x);
                        try g.call(.print_int);
                    },
                };
                if (p.newline) {
                    try g.mov(.x0, '\n');
                    try g.call(.put_byte);
                }
            },
        }
    }

    /// x9 = the address of element x0 of `array`, after the check of
    /// the index: below the size of an array, below the length of a
    /// list, or, for `append`, below the size of the list.
    fn elemAddr(g: *Gen, array: u16, append: bool) Error!void {
        const a = &g.a;
        const ar = g.prog.arrays[array];
        if (ar.len != null and !append) {
            try g.ldStatic(.x9, g.global_off[ar.len.?]);
        } else try g.mov(.x9, ar.size);
        try g.w(a.cmpR(.x0, .x9, .lsl, 0));
        try g.stopUnless(.lo, .index);
        try g.w(a.opR(.add, .x9, .x28, .x0, .lsl, 3));
        try g.w(a.addImm(.x9, .x9, g.array_off[array]));
    }

    // ---- Expressions ----

    /// The left side in x0 and the right side in x1.
    fn operands(g: *Gen, x: *const Expr, y: *const Expr) Error!void {
        try g.expr(x);
        switch (y.k) {
            .int => |v| return g.mov(.x1, v),
            .wide => |v| return g.mov(.x1, v),
            else => {},
        }
        try g.push(.x0);
        try g.expr(y);
        try g.w(g.a.movRR(.x1, .x0));
        try g.pop(.x0);
    }

    fn expr(g: *Gen, x: *const Expr) Error!void {
        const a = &g.a;
        if (x.ty == .double) return g.fail("doubles are not in the Pi back end yet", .{});
        const saved = g.line;
        defer g.line = saved;
        if (x.line != 0) g.line = x.line;
        switch (x.k) {
            .int => |v| try g.mov(.x0, v),
            .wide => |v| try g.mov(.x0, v),
            .dbl => unreachable,
            .local => |s| try g.w(a.ldrU(.x, .{ .r = .x0 }, .x29, 8 * @as(i64, s))),
            .global => |id| try g.ldStatic(.x0, g.global_off[id]),
            .elem => |el| {
                try g.expr(el.index);
                try g.elemAddr(el.array, false);
                try g.w(a.ldrU(.x, .{ .r = .x0 }, .x9, 0));
            },
            .un => |u| {
                try g.expr(u.a);
                switch (u.op) {
                    .neg => {
                        try g.w(a.opR(.subs, .x0, .zr, .x0, .lsl, 0));
                        try g.stopUnless(.vc, .overflow);
                    },
                    .not => {
                        try g.w(a.cmpR(.x0, .zr, .lsl, 0));
                        try g.w(a.cset(.x0, .eq));
                    },
                    .bitnot => {
                        try g.mov(.x1, -1);
                        try g.w(a.opR(.eor, .x0, .x0, .x1, .lsl, 0));
                    },
                }
            },
            .bin => |b| try g.binary(b.op, b.a, b.b),
            .cond => |c| {
                const other = try g.label();
                const end = try g.label();
                try g.expr(c[0]);
                try g.w(a.cbz(.x0, other));
                try g.expr(c[1]);
                try g.w(a.b(end));
                a.bind(other);
                try g.expr(c[2]);
                a.bind(end);
            },
            .call => |c| {
                if (c.args.len > 8) return g.fail("a call with {d} arguments: the Pi back end takes at most 8", .{c.args.len});
                for (c.args) |arg| {
                    try g.expr(arg);
                    try g.push(.x0);
                }
                var k = c.args.len;
                while (k > 0) {
                    k -= 1;
                    try g.pop(@enumFromInt(k));
                }
                try g.w(a.bl(g.proc_labels[c.proc]));
            },
            .builtin => |bi| try g.builtin(@enumFromInt(bi.id), bi.args),
            .func => |f| switch (f.f) {
                .int => try g.expr(f.args[0]),
                .double, .sqrt, .round => return g.fail("{s}() of a double is not in the Pi back end yet", .{@tagName(f.f)}),
                .abs => {
                    try g.expr(f.args[0]);
                    const pos = try g.label();
                    try g.w(a.cmpR(.x0, .zr, .lsl, 0));
                    try g.w(a.bcond(.ge, pos));
                    try g.w(a.opR(.subs, .x0, .zr, .x0, .lsl, 0));
                    try g.stopUnless(.vc, .overflow);
                    a.bind(pos);
                },
                .min, .max => {
                    try g.expr(f.args[0]);
                    for (f.args[1..]) |arg| {
                        try g.push(.x0);
                        try g.expr(arg);
                        try g.w(a.movRR(.x1, .x0));
                        try g.pop(.x0);
                        try g.w(a.cmpR(.x0, .x1, .lsl, 0));
                        try g.w(a.csel(true, .x0, .x0, .x1, if (f.f == .min) .le else .ge));
                    }
                },
            },
        }
    }

    fn binary(g: *Gen, op: front.BinOp, x: *const Expr, y: *const Expr) Error!void {
        const a = &g.a;
        switch (op) {
            .land, .lor => {
                // A short circuit, as in Tcl.
                const end = try g.label();
                try g.expr(x);
                if (op == .land) try g.w(a.cbz(.x0, end)) else try g.w(a.cbnz(.x0, end));
                try g.expr(y);
                a.bind(end);
                try g.w(a.cmpR(.x0, .zr, .lsl, 0));
                try g.w(a.cset(.x0, .ne));
                return;
            },
            else => {},
        }
        try g.operands(x, y);
        switch (op) {
            .add, .sub => {
                try g.w(a.opR(if (op == .add) .adds else .subs, .x0, .x0, .x1, .lsl, 0));
                try g.stopUnless(.vc, .overflow);
            },
            .mul => {
                try g.w(a.mul(.x2, .x0, .x1));
                try g.w(a.smulh(.x3, .x0, .x1));
                try g.w(a.cmpR(.x3, .x2, .asr, 63));
                try g.stopUnless(.eq, .overflow);
                try g.w(a.movRR(.x0, .x2));
            },
            .div, .mod => try g.divmod(op == .div),
            .shl => {
                try g.w(a.cmpR(.x1, .zr, .lsl, 0));
                try g.stopUnless(.ge, .shift);
                const small = try g.label();
                const done = try g.label();
                try g.w(a.cmpI(.x1, 64));
                try g.w(a.bcond(.lo, small));
                // A shift by 64 or more fits only for 0.
                try g.w(a.cmpR(.x0, .zr, .lsl, 0));
                try g.stopUnless(.eq, .overflow);
                try g.w(a.b(done));
                a.bind(small);
                try g.w(a.shiftR(.lslv, true, .x2, .x0, .x1));
                try g.w(a.shiftR(.asrv, true, .x3, .x2, .x1));
                try g.w(a.cmpR(.x3, .x0, .lsl, 0));
                try g.stopUnless(.eq, .overflow);
                try g.w(a.movRR(.x0, .x2));
                a.bind(done);
            },
            .shr => {
                try g.w(a.cmpR(.x1, .zr, .lsl, 0));
                try g.stopUnless(.ge, .shift);
                try g.mov(.x2, 63);
                try g.w(a.cmpR(.x1, .x2, .lsl, 0));
                try g.w(a.csel(true, .x1, .x2, .x1, .gt));
                try g.w(a.shiftR(.asrv, true, .x0, .x0, .x1));
            },
            .band => try g.w(a.opR(.@"and", .x0, .x0, .x1, .lsl, 0)),
            .bor => try g.w(a.opR(.orr, .x0, .x0, .x1, .lsl, 0)),
            .bxor => try g.w(a.opR(.eor, .x0, .x0, .x1, .lsl, 0)),
            .eq, .ne, .lt, .gt, .le, .ge => {
                try g.w(a.cmpR(.x0, .x1, .lsl, 0));
                try g.w(a.cset(.x0, switch (op) {
                    .eq => .eq,
                    .ne => .ne,
                    .lt => .lt,
                    .gt => .gt,
                    .le => .le,
                    else => .ge,
                }));
            },
            .land, .lor => unreachable,
        }
    }

    /// x0 = x0 / x1 or x0 % x1 with the rules of Tcl.
    fn divmod(g: *Gen, div: bool) Error!void {
        const a = &g.a;
        const done = try g.label();
        const normal = try g.label();
        try g.w(a.cmpR(.x1, .zr, .lsl, 0));
        try g.stopUnless(.ne, .divide);
        // x / -1 is -x, which does not fit for the least int.
        try g.mov(.x2, -1);
        try g.w(a.cmpR(.x1, .x2, .lsl, 0));
        try g.w(a.bcond(.ne, normal));
        if (div) {
            try g.w(a.opR(.subs, .x0, .zr, .x0, .lsl, 0));
            try g.stopUnless(.vc, .overflow);
        } else try g.mov(.x0, 0);
        try g.w(a.b(done));
        a.bind(normal);
        // q and r of the truncating divide, then the floor: when r is
        // not 0 and its sign differs from the divisor, q - 1 and r + b.
        try g.w(a.sdiv(.x2, .x0, .x1));
        try g.w(a.msub(.x3, .x2, .x1, .x0));
        const exact = try g.label();
        try g.w(a.cbz(.x3, exact));
        try g.w(a.opR(.eor, .x4, .x3, .x1, .lsl, 0));
        try g.w(a.cmpR(.x4, .zr, .lsl, 0));
        try g.w(a.bcond(.ge, exact));
        try g.w(a.subI(.x2, .x2, 1, false));
        try g.w(a.opR(.add, .x3, .x3, .x1, .lsl, 0));
        a.bind(exact);
        try g.w(a.movRR(.x0, if (div) .x2 else .x3));
        a.bind(done);
    }

    fn builtin(g: *Gen, c: Cmd, args: []const *Expr) Error!void {
        // A pin that is a number is checked here.
        switch (c) {
            .pin_mode, .pin_write, .pin_toggle, .pin_read => if (args[0].k == .int) {
                const pin = args[0].k.int;
                if (pin < 0 or pin >= board.pins) return g.fail("no such pin: {d}: the pins of {s} are GPIO 0 to {d}", .{ pin, board.name, board.pins - 1 });
                if (c != .pin_read) if (board.isReserved(pin)) |r| {
                    return g.fail("pin {d} is {s} on {s}: a script may not drive it", .{ pin, r.what, board.name });
                };
            },
            else => {},
        }
        switch (args.len) {
            0 => {},
            1 => try g.expr(args[0]),
            else => try g.operands(args[0], args[1]),
        }
        try g.mov(.x2, g.line);
        try g.call(switch (c) {
            .pin_mode => .pin_mode,
            .pin_write => .pin_write,
            .pin_read => .pin_read,
            .pin_toggle => .pin_toggle,
            .millis => .millis,
            .after => .after,
            .uart_read => .uart_read,
            .uart_write => .uart_write,
        });
    }

    // ---- The routines ----

    fn enter(g: *Gen, r: Routine) Error!void {
        g.a.bind(g.rt(r));
        try g.w(g.a.stpPre(.x29, .x30, .sp, -16));
    }

    fn leave(g: *Gen) Error!void {
        try g.w(g.a.ldpPost(.x29, .x30, .sp, 16));
        try g.w(g.a.ret());
    }

    /// Stops from a routine: x2 has the line.
    fn stopIn(g: *Gen, code: Code) Error!void {
        try g.mov(.x0, @backingInt(code));
        try g.w(g.a.movRR(.x1, .x2));
        try g.w(g.a.b(g.rt(.stop)));
    }

    fn genRoutines(g: *Gen) Error!void {
        const a = &g.a;

        // stop: x0 the code, x1 the line. Prints "\nerror: TEXT at line
        // N\n" and waits with the code in x0.
        a.bind(g.rt(.stop));
        try g.w(a.movRR(.x19, .x0));
        try g.w(a.movRR(.x20, .x1));
        try g.mov(.x9, board.load_addr);
        try g.w(a.movRR(.sp, .x9));
        try g.text("\nerror: ");
        const printed = try g.label();
        for (std.enums.values(Code)[1..]) |code| {
            const next = try g.label();
            try g.w(a.cmpI(.x19, @backingInt(code)));
            try g.w(a.bcond(.ne, next));
            try g.text(code.text());
            try g.w(a.b(printed));
            a.bind(next);
        }
        a.bind(printed);
        try g.text(" at line ");
        try g.w(a.movRR(.x0, .x20));
        try g.call(.print_int);
        try g.mov(.x0, '\n');
        try g.call(.put_byte);
        try g.w(a.movRR(.x0, .x19));
        try g.halt();

        // put_byte: w0 to the UART when its FIFO has room. Uses x2, x3.
        a.bind(g.rt(.put_byte));
        try g.mov(.x2, uart);
        const full = try g.label();
        a.bind(full);
        try g.w(a.ldrU(.w, .{ .r = .x3 }, .x2, 0x18));
        try g.w(a.lslI(.x3, .x3, 58)); // TXFF, bit 5, to the sign
        try g.w(a.cmpR(.x3, .zr, .lsl, 0));
        try g.w(a.bcond(.lt, full));
        try g.w(a.strU(.w, .{ .r = .x0 }, .x2, 0));
        try g.w(a.ret());

        // puts_str: x1 bytes from x0.
        try g.enter(.puts_str);
        try g.w(a.movRR(.x9, .x0));
        try g.w(a.movRR(.x10, .x1));
        const more = try g.label();
        const end = try g.label();
        a.bind(more);
        try g.w(a.cbz(.x10, end));
        try g.w(a.ldrU(.b, .{ .r = .x0 }, .x9, 0));
        try g.call(.put_byte);
        try g.w(a.addI(.x9, .x9, 1, false));
        try g.w(a.subI(.x10, .x10, 1, false));
        try g.w(a.b(more));
        a.bind(end);
        try g.leave();

        // print_int: x0 in decimal. The digits come from the negative
        // of the magnitude, which holds the least int too.
        try g.enter(.print_int);
        try g.w(a.subI(.sp, .sp, 32, false));
        try g.w(a.addI(.x10, .sp, 32, false));
        try g.w(a.movRR(.x9, .x0));
        try g.w(a.cmpR(.x0, .zr, .lsl, 0));
        try g.w(a.cset(.x11, .lt));
        const neg = try g.label();
        try g.w(a.bcond(.lt, neg));
        try g.w(a.opR(.sub, .x9, .zr, .x0, .lsl, 0));
        a.bind(neg);
        try g.mov(.x12, 10);
        const digit = try g.label();
        a.bind(digit);
        try g.w(a.sdiv(.x13, .x9, .x12));
        try g.w(a.msub(.x14, .x13, .x12, .x9));
        try g.w(a.opR(.sub, .x14, .zr, .x14, .lsl, 0));
        try g.w(a.addI(.x14, .x14, '0', false));
        try g.w(a.subI(.x10, .x10, 1, false));
        try g.w(a.strU(.b, .{ .r = .x14 }, .x10, 0));
        try g.w(a.movRR(.x9, .x13));
        try g.w(a.cbnz(.x9, digit));
        const pos = try g.label();
        try g.w(a.cbz(.x11, pos));
        try g.w(a.subI(.x10, .x10, 1, false));
        try g.mov(.x14, '-');
        try g.w(a.strU(.b, .{ .r = .x14 }, .x10, 0));
        a.bind(pos);
        try g.w(a.movRR(.x0, .x10));
        try g.w(a.addI(.x1, .sp, 32, false));
        try g.w(a.opR(.sub, .x1, .x1, .x10, .lsl, 0));
        try g.call(.puts_str);
        try g.w(a.addI(.sp, .sp, 32, false));
        try g.leave();

        // pin_read_ok, pin_write_ok: x0 a pin of the header, x2 the
        // line. A pin to write must not be reserved.
        for ([_]Routine{ .pin_read_ok, .pin_write_ok }) |r| {
            a.bind(g.rt(r));
            const bad = try g.label();
            try g.w(a.cmpI(.x0, board.pins));
            try g.w(a.bcond(.hs, bad));
            if (r == .pin_write_ok) {
                const res = try g.label();
                for (board.reserved) |x| {
                    try g.w(a.cmpI(.x0, x.pin));
                    try g.w(a.bcond(.eq, res));
                }
                try g.w(a.ret());
                a.bind(res);
                try g.stopIn(.reserved);
            } else try g.w(a.ret());
            a.bind(bad);
            try g.stopIn(.pin);
        }

        // latch: the latch of pin x0 to x1 != 0, in the copy of the
        // static data and in GPSET0 or GPCLR0.
        a.bind(g.rt(.latch));
        try g.mov(.x3, 1);
        try g.w(a.shiftR(.lslv, true, .x3, .x3, .x0));
        try g.ldStatic(.x4, off_latch);
        try g.mov(.x5, gpio);
        const clr = try g.label();
        const latched = try g.label();
        try g.w(a.cbz(.x1, clr));
        try g.w(a.opR(.orr, .x4, .x4, .x3, .lsl, 0));
        try g.w(a.strU(.w, .{ .r = .x3 }, .x5, 0x1C));
        try g.w(a.b(latched));
        a.bind(clr);
        try g.mov(.x6, -1);
        try g.w(a.opR(.eor, .x6, .x6, .x3, .lsl, 0));
        try g.w(a.opR(.@"and", .x4, .x4, .x6, .lsl, 0));
        try g.w(a.strU(.w, .{ .r = .x3 }, .x5, 0x28));
        a.bind(latched);
        try g.stStatic(.x4, off_latch);
        try g.w(a.ret());

        // pin_mode: pin x0, mode x1 (0 in, 1 out, 2 pullup).
        try g.enter(.pin_mode);
        try g.call(.pin_write_ok);
        try g.w(a.movRR(.x7, .x0));
        try g.w(a.movRR(.x8, .x1));
        // GPFSELn = pin / 10, three bits at 3 * (pin % 10).
        try g.mov(.x3, 10);
        try g.w(a.sdiv(.x4, .x0, .x3));
        try g.w(a.msub(.x5, .x4, .x3, .x0));
        try g.w(a.opR(.add, .x5, .x5, .x5, .lsl, 1));
        try g.mov(.x6, gpio);
        try g.w(a.opR(.add, .x6, .x6, .x4, .lsl, 2));
        try g.w(a.ldrU(.w, .{ .r = .x9 }, .x6, 0));
        try g.mov(.x10, 7);
        try g.w(a.shiftR(.lslv, true, .x10, .x10, .x5));
        try g.mov(.x11, -1);
        try g.w(a.opR(.eor, .x10, .x10, .x11, .lsl, 0));
        try g.w(a.opR(.@"and", .x9, .x9, .x10, .lsl, 0));
        try g.w(a.cmpI(.x1, 1));
        try g.w(a.cset(.x10, .eq));
        try g.w(a.shiftR(.lslv, true, .x10, .x10, .x5));
        try g.w(a.opR(.orr, .x9, .x9, .x10, .lsl, 0));
        try g.w(a.strU(.w, .{ .r = .x9 }, .x6, 0));
        // The pull: up for pullup, else off. GPPUD, 150 cycles,
        // GPPUDCLK0, 150 cycles, then both back to 0.
        try g.mov(.x6, gpio);
        try g.w(a.cmpI(.x8, 2));
        try g.w(a.cset(.x9, .eq));
        try g.w(a.opR(.add, .x9, .x9, .x9, .lsl, 0));
        try g.w(a.strU(.w, .{ .r = .x9 }, .x6, 0x94));
        try g.wait150();
        try g.mov(.x9, 1);
        try g.w(a.shiftR(.lslv, true, .x9, .x9, .x7));
        try g.w(a.strU(.w, .{ .r = .x9 }, .x6, 0x98));
        try g.wait150();
        try g.w(a.strU(.w, .{ .r = .zr }, .x6, 0x94));
        try g.w(a.strU(.w, .{ .r = .zr }, .x6, 0x98));
        // An input sets the latch to its pull, as the fake board does.
        const kept = try g.label();
        try g.w(a.cmpI(.x8, 1));
        try g.w(a.bcond(.eq, kept));
        try g.w(a.movRR(.x0, .x7));
        try g.w(a.cmpI(.x8, 2));
        try g.w(a.cset(.x1, .eq));
        try g.call(.latch);
        a.bind(kept);
        try g.leave();

        // pin_write: pin x0, level x1.
        try g.enter(.pin_write);
        try g.call(.pin_write_ok);
        try g.call(.latch);
        try g.leave();

        // pin_toggle: pin x0.
        try g.enter(.pin_toggle);
        try g.call(.pin_write_ok);
        try g.ldStatic(.x4, off_latch);
        try g.w(a.shiftR(.lsrv, true, .x4, .x4, .x0));
        try g.mov(.x1, 1);
        try g.w(a.opR(.@"and", .x1, .x1, .x4, .lsl, 0));
        try g.mov(.x4, 1);
        try g.w(a.opR(.eor, .x1, .x1, .x4, .lsl, 0));
        try g.call(.latch);
        try g.leave();

        // pin_read: x0 = the level of pin x0 in GPLEV0.
        try g.enter(.pin_read);
        try g.call(.pin_read_ok);
        try g.mov(.x3, gpio);
        try g.w(a.ldrU(.w, .{ .r = .x3 }, .x3, 0x34));
        try g.w(a.shiftR(.lsrv, true, .x3, .x3, .x0));
        try g.mov(.x0, 1);
        try g.w(a.opR(.@"and", .x0, .x0, .x3, .lsl, 0));
        try g.leave();

        // now_us: x0 = the 64-bit count of the system timer, read high,
        // low, high until the high half holds. Uses x2 to x5.
        a.bind(g.rt(.now_us));
        try g.mov(.x2, timer);
        const again = try g.label();
        a.bind(again);
        try g.w(a.ldrU(.w, .{ .r = .x3 }, .x2, 8));
        try g.w(a.ldrU(.w, .{ .r = .x4 }, .x2, 4));
        try g.w(a.ldrU(.w, .{ .r = .x5 }, .x2, 8));
        try g.w(a.cmpR(.x3, .x5, .lsl, 0));
        try g.w(a.bcond(.ne, again));
        try g.w(a.opR(.orr, .x0, .x4, .x3, .lsl, 32));
        try g.w(a.ret());

        // millis: the milliseconds from the start.
        try g.enter(.millis);
        try g.call(.now_us);
        try g.ldStatic(.x1, off_t0);
        try g.w(a.opR(.sub, .x0, .x0, .x1, .lsl, 0));
        try g.mov(.x1, 1000);
        try g.w(a.sdiv(.x0, .x0, .x1));
        try g.leave();

        // after: waits x0 ms; 0 or less waits for nothing.
        try g.enter(.after);
        const none = try g.label();
        try g.w(a.cmpR(.x0, .zr, .lsl, 0));
        try g.w(a.bcond(.le, none));
        try g.mov(.x1, 1000);
        try g.w(a.mul(.x6, .x0, .x1));
        try g.call(.now_us);
        try g.w(a.opR(.add, .x6, .x6, .x0, .lsl, 0));
        const wait = try g.label();
        a.bind(wait);
        try g.call(.now_us);
        try g.w(a.cmpR(.x0, .x6, .lsl, 0));
        try g.w(a.bcond(.lt, wait));
        a.bind(none);
        try g.leave();

        // uart_read: the next byte, or -1 when none came.
        a.bind(g.rt(.uart_read));
        try g.mov(.x2, uart);
        try g.w(a.ldrU(.w, .{ .r = .x3 }, .x2, 0x18));
        try g.w(a.lslI(.x3, .x3, 59)); // RXFE, bit 4, to the sign
        try g.w(a.cmpR(.x3, .zr, .lsl, 0));
        const has = try g.label();
        try g.w(a.bcond(.ge, has));
        try g.mov(.x0, -1);
        try g.w(a.ret());
        a.bind(has);
        try g.w(a.ldrU(.w, .{ .r = .x0 }, .x2, 0));
        try g.mov(.x3, 0xFF);
        try g.w(a.opR(.@"and", .x0, .x0, .x3, .lsl, 0));
        try g.w(a.ret());

        // uart_write: the low byte of x0.
        try g.enter(.uart_write);
        try g.mov(.x3, 0xFF);
        try g.w(a.opR(.@"and", .x0, .x0, .x3, .lsl, 0));
        try g.call(.put_byte);
        try g.leave();
    }

    fn wait150(g: *Gen) Error!void {
        try g.mov(.x10, 150);
        const l = try g.label();
        g.a.bind(l);
        try g.w(g.a.subsI(.x10, .x10, 1, false));
        try g.w(g.a.bcond(.ne, l));
    }

    /// Prints a fixed text from a routine.
    fn text(g: *Gen, t: []const u8) Error!void {
        try g.w(g.a.adr(.x0, try g.string(t)));
        try g.mov(.x1, @intCast(t.len));
        try g.call(.puts_str);
    }
};

/// Compiles a checked program.
pub fn build(gpa: std.mem.Allocator, prog: front.Program, diag: *front.Diag) Error!Image {
    var g: Gen = .{ .gpa = gpa, .prog = prog, .diag = diag, .a = undefined };
    return g.build();
}

const Interp = @import("../interp.zig").Interp;

/// Checks and compiles `text`. `a` is an arena: the image lives in it.
pub fn compile(a: std.mem.Allocator, text: []const u8, diag: *front.Diag) Error!Image {
    const it = try a.create(Interp);
    try it.init(a);
    defer it.deinit();
    const prog = try front.check(it, a, &profile, text, diag);
    return build(a, prog, diag);
}

pub const RunOptions = struct {
    max_cycles: u64 = 200_000_000,
    in: []const u8 = "",
    /// The pins that something outside drives, and their levels.
    drive: []const Drive = &.{},
};

pub const Drive = struct { pin: u6, level: u1 };

pub const RunResult = struct {
    out: []const u8,
    stop: sim.Stop,
    /// x0 at the stop: a `Code`.
    code: u64,
    cycles: u64,
    /// The latch of the pins and the function of each pin at the end.
    fsel: [6]u32,
    level: u64,
};

/// Runs an image in the simulator. The output lives in `gpa`.
pub fn simulate(gpa: std.mem.Allocator, img: Image, opts: RunOptions) !RunResult {
    // The image, its static data, and a margin.
    const ram = (board.load_addr + img.bytes.len + img.static_bytes + 0x1FFFF) & ~@as(u64, 0xFFFF);
    var c = try sim.Cpu.init(gpa, ram);
    defer c.deinit();
    c.load(board.load_addr, img.bytes);
    c.in = opts.in;
    for (opts.drive) |d| c.drive(d.pin, d.level);
    const st = c.run(opts.max_cycles);
    return .{
        .out = try gpa.dupe(u8, c.out.items),
        .stop = st,
        .code = c.x[0],
        .cycles = c.cycles,
        .fsel = c.fsel,
        .level = c.level,
    };
}
