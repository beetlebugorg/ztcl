//! The AVR back end of the subset compiler: the profile of the board
//! commands, and the code of a checked `front.Program` (docs/dev/avr-aot.md).
//!
//! The flash has the vectors, the data (the pin table, the texts of the
//! stops, and the strings of `puts`), the start code, the interrupt of
//! Timer0, the top level, the procs, and the routines of `rt.zig`. The
//! data comes before the code, so its byte addresses are below 64 KB.
//!
//! The code of an expression leaves its value in A (r22 to r25). A
//! binary operator computes its left side, pushes it, computes its
//! right side, moves it to B (r18 to r21), and pops the left side to A.
//! So each temporary value is on the stack, and a call keeps no value in
//! a register. A local variable has a slot in the frame of its proc at
//! Y + q. The globals, the arrays, and the millisecond counter are at
//! fixed addresses after the start of the SRAM, which the start code
//! clears. The SRAM above them is the stack.
//!
//! A proc call pushes the arguments in order and calls the proc. The
//! proc saves Y, moves SP down by the size of its locals, and points Y
//! at the new SP. Its slots are Y + 1 and up: the locals, then the saved
//! Y, the return address, and the arguments, the last argument first.
//! The caller moves SP back up past the arguments after the return. A
//! proc checks the stack at its entry: Y below the end of the static
//! data plus a margin stops the program with `stack`.
//!
//! An int has 32 bits. An add, a subtract, a multiply, a negation, or a
//! shift whose result does not fit stops the program with `overflow`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const enc = @import("enc.zig");
const rt_mod = @import("rt.zig");
const motion_mod = @import("motion.zig");
const board_mod = @import("board.zig");
const front = @import("../subset/front.zig");

const Asm = enc.Asm;
const Label = enc.Label;
const Rt = rt_mod.Rt;
const Code = rt_mod.Code;
const Board = board_mod.Board;
const Expr = front.Expr;
const Stmt = front.Stmt;

/// The commands of the board, in the order of `Cmd`.
pub const Cmd = enum { pin_mode, pin_write, pin_read, pin_toggle, adc, millis, after, uart_read, uart_write, eeprom_read, eeprom_write, lcd_clear, lcd_goto, lcd_pixel, lcd_line, lcd_fill, lcd_show, lcd_plot, lcd_get, lcd_at, pwm, st_moveto, st_move, st_position, st_target, st_busy, st_stop, st_zero, enc_count, enc_pressed, enc_zero };

pub const profile: front.Profile = .{
    .name = "avr",
    .array_cmd = "ztcl::board::array",
    .claim_cmd = "ztcl::board::claim",
    // Soft f64 is task 04 of docs/dev/avr-aot-tasks.
    .doubles = false,
    .funcs = &.{ .int, .abs, .min, .max },
    .builtins = &.{
        .{ .cmd = "ztcl::board::pin", .sub = "mode", .args = &.{ .{ .value = .int }, .{ .word = &.{ "in", "out", "pullup" } } }, .usage = "ztcl::board::pin mode PIN in|out|pullup" },
        .{ .cmd = "ztcl::board::pin", .sub = "write", .args = &.{ .{ .value = .int }, .{ .value = .int } }, .usage = "ztcl::board::pin write PIN 0|1" },
        .{ .cmd = "ztcl::board::pin", .sub = "read", .args = &.{.{ .value = .int }}, .result = .int, .usage = "ztcl::board::pin read PIN" },
        .{ .cmd = "ztcl::board::pin", .sub = "toggle", .args = &.{.{ .value = .int }}, .usage = "ztcl::board::pin toggle PIN" },
        .{ .cmd = "ztcl::board::adc", .args = &.{.{ .value = .int }}, .result = .int, .usage = "ztcl::board::adc CHANNEL" },
        .{ .cmd = "clock", .sub = "milliseconds", .result = .int, .usage = "clock milliseconds" },
        .{ .cmd = "after", .args = &.{.{ .value = .int }}, .usage = "after MS" },
        .{ .cmd = "ztcl::board::uart", .sub = "read", .result = .int, .usage = "ztcl::board::uart read" },
        .{ .cmd = "ztcl::board::uart", .sub = "write", .args = &.{.{ .value = .int }}, .usage = "ztcl::board::uart write BYTE" },
        .{ .cmd = "ztcl::board::eeprom", .sub = "read", .args = &.{.{ .value = .int }}, .result = .int, .usage = "ztcl::board::eeprom read ADDR" },
        .{ .cmd = "ztcl::board::eeprom", .sub = "write", .args = &.{ .{ .value = .int }, .{ .value = .int } }, .usage = "ztcl::board::eeprom write ADDR VALUE" },
        .{ .cmd = "ztcl::board::lcd", .sub = "clear", .usage = "ztcl::board::lcd clear" },
        .{ .cmd = "ztcl::board::lcd", .sub = "goto", .args = &.{ .{ .value = .int }, .{ .value = .int } }, .usage = "ztcl::board::lcd goto ROW COL" },
        .{ .cmd = "ztcl::board::lcd", .sub = "pixel", .args = &.{ .{ .value = .int }, .{ .value = .int }, .{ .value = .int } }, .usage = "ztcl::board::lcd pixel X Y ON" },
        .{ .cmd = "ztcl::board::lcd", .sub = "line", .args = &.{ .{ .value = .int }, .{ .value = .int }, .{ .value = .int }, .{ .value = .int }, .{ .value = .int } }, .usage = "ztcl::board::lcd line X0 Y0 X1 Y1 ON" },
        .{ .cmd = "ztcl::board::lcd", .sub = "fill", .args = &.{.{ .value = .int }}, .usage = "ztcl::board::lcd fill ON" },
        .{ .cmd = "ztcl::board::lcd", .sub = "show", .usage = "ztcl::board::lcd show" },
        .{ .cmd = "<lcd>", .sub = "plot", .args = &.{ .{ .value = .int }, .{ .value = .int }, .{ .value = .int } }, .usage = "<lcd> plot X Y ON" },
        .{ .cmd = "<lcd>", .sub = "get", .args = &.{ .{ .value = .int }, .{ .value = .int } }, .result = .int, .usage = "<lcd> get X Y" },
        .{ .cmd = "<lcd>", .sub = "at", .usage = "<lcd> at" },
        .{ .cmd = "ztcl::board::pwm", .args = &.{ .{ .value = .int }, .{ .value = .int } }, .usage = "ztcl::board::pwm PIN DUTY" },
        .{ .cmd = "<stepper>", .sub = "moveto", .args = &.{ .{ .value = .int }, .{ .value = .int } }, .usage = "<stepper> moveto POS" },
        .{ .cmd = "<stepper>", .sub = "move", .args = &.{ .{ .value = .int }, .{ .value = .int } }, .usage = "<stepper> move STEPS" },
        .{ .cmd = "<stepper>", .sub = "position", .args = &.{.{ .value = .int }}, .result = .int, .usage = "<stepper> position" },
        .{ .cmd = "<stepper>", .sub = "target", .args = &.{.{ .value = .int }}, .result = .int, .usage = "<stepper> target" },
        .{ .cmd = "<stepper>", .sub = "busy", .args = &.{.{ .value = .int }}, .result = .int, .usage = "<stepper> busy" },
        .{ .cmd = "<stepper>", .sub = "stop", .args = &.{.{ .value = .int }}, .usage = "<stepper> stop" },
        .{ .cmd = "<stepper>", .sub = "zero", .args = &.{.{ .value = .int }}, .usage = "<stepper> zero" },
        .{ .cmd = "<encoder>", .sub = "count", .args = &.{.{ .value = .int }}, .result = .int, .usage = "<encoder> count" },
        .{ .cmd = "<encoder>", .sub = "pressed", .args = &.{.{ .value = .int }}, .result = .int, .usage = "<encoder> pressed" },
        .{ .cmd = "<encoder>", .sub = "zero", .args = &.{.{ .value = .int }}, .usage = "<encoder> zero" },
    },
    .channels = &.{"lcd"},
    .text_cmd = "ztcl::board::lcd",
    .text_mark = @backingInt(Cmd.lcd_at),
    .library = @embedFile("lcd.tcl"),
    .forms = &.{
        .{ .cmd = "ztcl::board::lcd", .sub = "rect", .flag = "-fill", .proc = "lcd:rectfill", .nargs = 4, .usage = "ztcl::board::lcd rect X Y W H ?-fill?" },
        .{ .cmd = "ztcl::board::lcd", .sub = "rect", .proc = "lcd:rect", .nargs = 4, .usage = "ztcl::board::lcd rect X Y W H ?-fill?" },
        .{ .cmd = "ztcl::board::lcd", .sub = "circle", .flag = "-fill", .proc = "lcd:circlefill", .nargs = 3, .usage = "ztcl::board::lcd circle X Y R ?-fill?" },
        .{ .cmd = "ztcl::board::lcd", .sub = "circle", .proc = "lcd:circle", .nargs = 3, .usage = "ztcl::board::lcd circle X Y R ?-fill?" },
        .{ .cmd = "ztcl::board::lcd", .sub = "arc", .proc = "lcd:arc", .nargs = 5, .usage = "ztcl::board::lcd arc X Y R START EXTENT" },
        .{ .cmd = "ztcl::board::lcd", .sub = "invert", .proc = "lcd:invert", .nargs = 4, .usage = "ztcl::board::lcd invert X Y W H" },
    },
    .objects = &.{
        .{ .cmd = "ztcl::board::stepper", .methods = "<stepper>", .options = &.{ "-axis", "-step", "-dir", "-enable", "-invert-dir", "-speed", "-accel", "-idle-off" }, .usage = "ztcl::board::stepper NAME ?-axis NAME? ?-step PIN -dir PIN -enable PIN? ?-invert-dir 0|1? ?-speed STEPS/S? ?-accel STEPS/S2? ?-idle-off MS?" },
        .{ .cmd = "ztcl::board::encoder", .methods = "<encoder>", .options = &.{ "-a", "-b", "-button", "-steps-per-detent" }, .usage = "ztcl::board::encoder NAME -a PIN -b PIN ?-button PIN? ?-steps-per-detent 2|4?" },
    },
    .hints = &.{
        .{ .cmd = "gets", .text = "read the serial port one byte at a time with ztcl::board::uart read" },
        .{ .cmd = "vwait", .text = "there is no event loop. Use a while loop with clock milliseconds" },
    },
};

comptime {
    std.debug.assert(profile.builtins.len == std.enums.values(Cmd).len);
}

pub const Image = struct {
    words: []const u16,
    /// The bytes of the code, of the data, and of the static SRAM.
    code_bytes: u32,
    data_bytes: u32,
    static_bytes: u32,
};

pub const Error = error{ Subset, OutOfMemory };

const margin = 64;

const Frame = struct {
    /// The offset from Y of each slot.
    off: []u16,
    locals: u16,
    exit: Label,
};

pub const Gen = struct {
    gpa: std.mem.Allocator,
    board: *const Board,
    prog: front.Program,
    diag: *front.Diag,
    a: Asm,
    rt: Rt = undefined,
    data: rt_mod.Data = .{},
    /// The address of each global and each array.
    global_addr: []u16 = &.{},
    array_addr: []u16 = &.{},
    proc_labels: []Label = &.{},
    strings: std.StringHashMapUnmanaged(u32) = .empty,
    frame: Frame = undefined,
    proc: u16 = 0,
    loops: std.ArrayList(struct { brk: Label, cont: Label }) = .empty,
    line: u32 = 0,
    /// The steppers and encoders, and the address of the state of each
    /// object of the script.
    motion: motion_mod.Motion = .{},
    obj_base: []u16 = &.{},

    fn fail(g: *Gen, comptime fmt: []const u8, args: anytype) Error {
        g.diag.line = g.line;
        g.diag.msg = try std.fmt.allocPrint(g.gpa, fmt, args);
        return error.Subset;
    }

    fn e(g: *Gen, f: enc.Form, o: enc.Ops) Error!void {
        g.a.emit(f, o) catch |err| return g.encErr(err);
    }

    fn encErr(g: *Gen, err: enc.Error) Error {
        return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            else => g.fail("the code is too large: {s}", .{@errorName(err)}),
        };
    }

    fn label(g: *Gen) Error!Label {
        return g.a.newLabel() catch |err| g.encErr(err);
    }

    fn bind(g: *Gen, l: Label) void {
        g.a.bind(l);
    }

    fn jmp(g: *Gen, l: Label) Error!void {
        g.a.branch(.jmp, 0, l) catch |err| return g.encErr(err);
    }

    fn call(g: *Gen, l: Label) Error!void {
        g.a.branch(.call, 0, l) catch |err| return g.encErr(err);
    }

    fn rtCall(g: *Gen, r: rt_mod.Routine) Error!void {
        g.rt.call(r) catch |err| return g.encErr(err);
    }

    fn ldi(g: *Gen, r: u8, k: u32) Error!void {
        try g.e(.ldi, .{ .a = r, .k = @intCast(k & 0xff) });
    }

    /// r14:r15 = the line, for a routine that can stop.
    fn lineArg(g: *Gen) Error!void {
        try g.ldi(30, g.line);
        try g.ldi(31, g.line >> 8);
        try g.e(.movw, .{ .a = 14, .b = 30 });
    }

    fn stop(g: *Gen, code: Code) Error!void {
        g.rt.stopAt(code, g.line) catch |err| return g.encErr(err);
    }

    /// Jumps to `l` when A is 0. The long form reaches the whole flash.
    fn jumpIfZero(g: *Gen, l: Label) Error!void {
        try g.e(.mov, .{ .a = 0, .b = 22 });
        try g.e(.@"or", .{ .a = 0, .b = 23 });
        try g.e(.@"or", .{ .a = 0, .b = 24 });
        try g.e(.@"or", .{ .a = 0, .b = 25 });
        const skip = try g.label();
        g.a.branch(.brbc, @backingInt(enc.Flag.z), skip) catch |err| return g.encErr(err);
        try g.jmp(l);
        g.bind(skip);
    }

    // ---- The image ----

    pub fn build(g: *Gen) Error!Image {
        const b = g.board;
        g.a = Asm.init(g.gpa);
        g.rt = .{ .gpa = g.gpa, .board = b, .a = &g.a };
        const mcu = b.mcu;
        try g.lcdPins();

        // The static SRAM: the counter, the globals, the arrays.
        var at: u32 = mcu.ram_start;
        g.rt.millis_addr = @intCast(at);
        at += 4;
        g.global_addr = try g.gpa.alloc(u16, g.prog.globals.len);
        for (g.prog.globals, 0..) |gl, i| {
            g.global_addr[i] = @intCast(at);
            at += size(gl.ty);
        }
        g.array_addr = try g.gpa.alloc(u16, g.prog.arrays.len);
        for (g.prog.arrays, 0..) |ar, i| {
            if (ar.ty != .int) return g.fail("array \"{s}\": doubles are not in the AVR back end yet", .{ar.name});
            g.array_addr[i] = @intCast(@min(at, 0xffff));
            at += ar.size * size(ar.ty);
        }
        // The state of the steppers and the encoders.
        if (g.prog.objects.len > 0) {
            g.obj_base = try g.gpa.alloc(u16, g.prog.objects.len);
            var st: std.ArrayList(motion_mod.Stepper) = .empty;
            var en: std.ArrayList(motion_mod.Encoder) = .empty;
            for (g.prog.objects, 0..) |o, i| {
                g.obj_base[i] = @intCast(@min(at, 0xffff));
                g.line = o.line;
                if (o.kind == 0) {
                    var s = try g.stepperOf(o);
                    s.base = g.obj_base[i];
                    try st.append(g.gpa, s);
                    at += motion_mod.Stepper.size;
                } else {
                    var x = try g.encoderOf(o);
                    x.base = g.obj_base[i];
                    try en.append(g.gpa, x);
                    at += motion_mod.Encoder.size;
                }
            }
            g.motion = .{ .steppers = st.items, .encoders = en.items };
        }
        // The frame of the graphics and the marks of its rows.
        const bl = g.prog.builtin_lines;
        if (bl[@backingInt(Cmd.lcd_pixel)] != 0 or bl[@backingInt(Cmd.lcd_line)] != 0 or bl[@backingInt(Cmd.lcd_fill)] != 0 or bl[@backingInt(Cmd.lcd_show)] != 0 or bl[@backingInt(Cmd.lcd_plot)] != 0 or bl[@backingInt(Cmd.lcd_get)] != 0 or bl[@backingInt(Cmd.lcd_at)] != 0) {
            g.rt.gfx = @intCast(@min(at, 0xffff));
            g.rt.text = bl[@backingInt(Cmd.lcd_at)] != 0;
            at += 1024 + 8 + 3;
        }
        const static_end = at;
        if (static_end + margin + 64 > mcu.data_size) return g.fail("the globals and arrays need {d} bytes of SRAM, and {s} has {d}", .{ static_end - mcu.ram_start, mcu.name, mcu.data_size - mcu.ram_start });
        // The interrupt of the motion pushes 20 bytes more.
        g.rt.stack_limit = @intCast(static_end + margin + @as(u32, if (g.prog.objects.len > 0) 24 else 0));
        if (g.prog.objects.len > 0) g.rt.motion = g.motion;

        // The vectors, then the data, then the code.
        const start = try g.label();
        const isr = try g.label();
        const bad = try g.label();
        g.rt.vectors(start, isr, bad) catch |err| return g.encErr(err);
        g.data.base = g.a.here() * 2;
        try g.rt.data(&g.data);
        for (g.prog.procs) |p| try g.collect(p.body);
        if (g.data.bytes.items.len % 2 != 0) try g.data.bytes.append(g.gpa, 0);
        const data_bytes: u32 = @intCast(g.data.bytes.items.len);
        if (g.data.base + data_bytes > 0x10000) return g.fail("the strings of puts are more than 64 KB", .{});
        var i: usize = 0;
        while (i < g.data.bytes.items.len) : (i += 2) {
            try g.a.words.append(g.gpa, @as(u16, g.data.bytes.items[i + 1]) << 8 | g.data.bytes.items[i]);
        }

        g.proc_labels = try g.gpa.alloc(Label, g.prog.procs.len);
        for (g.proc_labels) |*l| l.* = try g.label();

        g.bind(start);
        g.rt.start(mcu.ram_start, @intCast(static_end)) catch |err| return g.encErr(err);
        try g.call(g.proc_labels[0]);
        g.rt.call(.done) catch |err| return g.encErr(err);
        g.bind(bad);
        g.line = 0;
        try g.stop(.irq);
        g.bind(isr);
        g.rt.isr() catch |err| return g.encErr(err);

        for (g.prog.procs, 0..) |_, id| {
            if (id != 0 and g.prog.procs[id].state != .done) continue;
            try g.genProc(@intCast(id));
        }
        g.rt.emitUsed() catch |err| return g.encErr(err);
        const words = g.a.finish() catch |err| return g.encErr(err);
        if (words.len > mcu.flash_words) return g.fail("the program needs {d} bytes of flash, and {s} has {d}", .{ words.len * 2, mcu.name, mcu.flash_words * 2 });
        return .{
            .words = words,
            .code_bytes = @intCast(words.len * 2 - data_bytes),
            .data_bytes = data_bytes,
            .static_bytes = static_end - mcu.ram_start,
        };
    }

    fn size(t: front.Type) u16 {
        return switch (t) {
            .int => 4,
            .double => 8,
        };
    }

    /// Puts the strings of `puts` in the data.
    fn collect(g: *Gen, body: []const Stmt) Error!void {
        for (body) |s| switch (s.k) {
            .puts => |p| for (p.parts) |part| switch (part) {
                .text => |t| {
                    if (g.strings.contains(t)) continue;
                    if (std.mem.indexOfScalar(u8, t, 0) != null) {
                        g.line = s.line;
                        return g.fail("a NUL character in puts is not in the subset", .{});
                    }
                    try g.strings.put(g.gpa, t, try g.data.string(g.gpa, t));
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
        g.proc = id;
        g.line = p.line;
        g.bind(g.proc_labels[id]);
        const slots = p.slots.items;
        var off = try g.gpa.alloc(u16, slots.len);
        var locals: u16 = 0;
        for (slots[p.nargs..], p.nargs..) |t, i| {
            off[i] = locals + 1;
            locals += size(t);
        }
        var up: u16 = locals + 3 + g.board.mcu.pc_bytes;
        var k = p.nargs;
        while (k > 0) {
            k -= 1;
            off[k] = up;
            up += size(slots[k]);
        }
        g.frame = .{ .off = off, .locals = locals, .exit = try g.label() };
        // The prologue.
        try g.e(.push, .{ .a = 28 });
        try g.e(.push, .{ .a = 29 });
        try g.e(.in, .{ .a = 28, .k = 0x3d });
        try g.e(.in, .{ .a = 29, .k = 0x3e });
        if (locals > 0) {
            try g.e(.subi, .{ .a = 28, .k = @intCast(locals & 0xff) });
            try g.e(.sbci, .{ .a = 29, .k = @intCast(locals >> 8) });
            g.rt.spFromY() catch |err| return g.encErr(err);
        }
        // The stack check: Y >= the limit.
        const ok = try g.label();
        try g.ldi(26, g.rt.stack_limit);
        try g.ldi(27, g.rt.stack_limit >> 8);
        try g.e(.cp, .{ .a = 28, .b = 26 });
        try g.e(.cpc, .{ .a = 29, .b = 27 });
        g.a.branch(.brbc, @backingInt(enc.Flag.c), ok) catch |err| return g.encErr(err);
        try g.stop(.stack);
        g.bind(ok);
        // The locals start at 0.
        for (slots[p.nargs..], p.nargs..) |t, i| {
            for (0..size(t)) |j| try g.stSlot(off[i] + @as(u16, @intCast(j)), 1);
        }
        try g.block(p.body);
        // A proc that ends with no return gives 0.
        try g.clearA();
        g.bind(g.frame.exit);
        if (locals > 0) {
            try g.e(.subi, .{ .a = 28, .k = @intCast((0x10000 - @as(u32, locals)) & 0xff) });
            try g.e(.sbci, .{ .a = 29, .k = @intCast(((0x10000 - @as(u32, locals)) >> 8) & 0xff) });
            g.rt.spFromY() catch |err| return g.encErr(err);
        }
        try g.e(.pop, .{ .a = 29 });
        try g.e(.pop, .{ .a = 28 });
        try g.e(.ret, .{});
    }

    fn clearA(g: *Gen) Error!void {
        try g.e(.eor, .{ .a = 22, .b = 22 });
        try g.e(.eor, .{ .a = 23, .b = 23 });
        try g.e(.movw, .{ .a = 24, .b = 22 });
    }

    /// Stores register r at Y + q. A q past 63 goes through Z.
    fn stSlot(g: *Gen, q: u16, r: u8) Error!void {
        if (q <= 63) return g.e(.std_y, .{ .a = r, .k = q });
        try g.zFromY(q);
        try g.e(.std_z, .{ .a = r, .k = 0 });
    }

    fn ldSlot(g: *Gen, r: u8, q: u16) Error!void {
        if (q <= 63) return g.e(.ldd_y, .{ .a = r, .k = q });
        try g.zFromY(q);
        try g.e(.ldd_z, .{ .a = r, .k = 0 });
    }

    fn zFromY(g: *Gen, q: u16) Error!void {
        const neg: u32 = 0x10000 - @as(u32, q);
        try g.e(.movw, .{ .a = 30, .b = 28 });
        try g.e(.subi, .{ .a = 30, .k = @intCast(neg & 0xff) });
        try g.e(.sbci, .{ .a = 31, .k = @intCast((neg >> 8) & 0xff) });
    }

    // ---- Statements ----

    fn block(g: *Gen, body: []const Stmt) Error!void {
        for (body) |s| try g.stmt(s);
    }

    fn stmt(g: *Gen, s: Stmt) Error!void {
        g.line = s.line;
        switch (s.k) {
            .set_local => |x| {
                try g.expr(x.e);
                for (0..4) |j| try g.stSlot(g.frame.off[x.slot] + @as(u16, @intCast(j)), @intCast(22 + j));
            },
            .set_global => |x| {
                try g.expr(x.e);
                for (0..4) |j| try g.e(.sts, .{ .a = @intCast(22 + j), .k = g.global_addr[x.id] + @as(i32, @intCast(j)) });
            },
            .set_elem => |x| {
                try g.elemAddr(x.array, x.index);
                try g.e(.push, .{ .a = 30 });
                try g.e(.push, .{ .a = 31 });
                try g.expr(x.e);
                try g.e(.pop, .{ .a = 31 });
                try g.e(.pop, .{ .a = 30 });
                for (0..4) |j| try g.e(.std_z, .{ .a = @intCast(22 + j), .k = @intCast(j) });
            },
            .append => |x| {
                // The value, then its place at the length of the list.
                try g.expr(x.e);
                try g.pushA();
                const at = g.global_addr[g.prog.arrays[x.array].len.?];
                for (0..4) |j| try g.e(.lds, .{ .a = @intCast(22 + j), .k = at + @as(i32, @intCast(j)) });
                try g.elemAddrA(x.array, true);
                try g.popA();
                for (0..4) |j| try g.e(.std_z, .{ .a = @intCast(22 + j), .k = @intCast(j) });
                // The length grows by one. It is below 65536.
                try g.e(.lds, .{ .a = 24, .k = at });
                try g.e(.lds, .{ .a = 25, .k = at + 1 });
                try g.e(.adiw, .{ .a = 24, .k = 1 });
                try g.e(.sts, .{ .a = 24, .k = at });
                try g.e(.sts, .{ .a = 25, .k = at + 1 });
            },
            .@"if" => |x| {
                const end = try g.label();
                for (x.arms) |arm| {
                    const next = try g.label();
                    g.line = s.line;
                    try g.expr(arm.cond);
                    try g.jumpIfZero(next);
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
                try g.expr(l.cond);
                try g.jumpIfZero(brk);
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
                if (r) |x| try g.expr(x) else try g.clearA();
                try g.jmp(g.frame.exit);
            },
            .eval => |x| try g.expr(x),
            .puts => |p| {
                // The bytes of `puts lcd` go to the display.
                if (p.at) |at| {
                    // The place of the text in the graphics, checked as
                    // the place of a pixel.
                    for (at[0..2], 0..) |x, i| {
                        try g.expr(x);
                        try g.lineArg();
                        try g.rtCall(if (i == 0) .gfx_x else .gfx_y);
                        try g.e(.push, .{ .a = 22 });
                    }
                    try g.e(.pop, .{ .a = 20 });
                    try g.e(.pop, .{ .a = 22 });
                    try g.ldi(18, @intCast(at[2].k.int));
                    try g.rtCall(.gfx_at);
                    try g.ldi(24, 2);
                    try g.e(.out, .{ .a = 24, .k = board_mod.reg.GPIOR1 - 0x20 });
                }
                defer if (p.at != null) g.e(.out, .{ .a = 1, .k = board_mod.reg.GPIOR1 - 0x20 }) catch {};
                if (p.chan == 1) {
                    try g.ldi(24, 1);
                    try g.e(.out, .{ .a = 24, .k = board_mod.reg.GPIOR1 - 0x20 });
                }
                defer if (p.chan == 1) g.e(.out, .{ .a = 1, .k = board_mod.reg.GPIOR1 - 0x20 }) catch {};
                for (p.parts) |part| switch (part) {
                    .text => |t| {
                        const addr = g.strings.get(t).?;
                        try g.ldi(30, addr);
                        try g.ldi(31, addr >> 8);
                        try g.rtCall(.puts_flash);
                    },
                    .value => |x| {
                        try g.expr(x);
                        try g.rtCall(.print_int);
                    },
                };
                if (p.newline) {
                    try g.ldi(24, '\n');
                    try g.rtCall(.put_byte);
                }
            },
        }
    }

    /// The pins of the display, when the program uses it.
    fn lcdPins(g: *Gen) Error!void {
        const lines = g.prog.builtin_lines;
        var line: u32 = 0;
        for ([_]u32{ lines[@backingInt(Cmd.lcd_clear)], lines[@backingInt(Cmd.lcd_goto)], g.prog.channel_lines[0], lines[@backingInt(Cmd.lcd_pixel)], lines[@backingInt(Cmd.lcd_line)], lines[@backingInt(Cmd.lcd_fill)], lines[@backingInt(Cmd.lcd_show)], lines[@backingInt(Cmd.lcd_plot)], lines[@backingInt(Cmd.lcd_get)], lines[@backingInt(Cmd.lcd_at)] }) |l| {
            if (l != 0 and (line == 0 or l < line)) line = l;
        }
        if (line == 0) return;
        g.line = line;
        const lcd = g.board.lcd orelse return g.fail("{s} has no display: ztcl::board::lcd and puts lcd need a board with one, such as cr10v3", .{g.board.name});
        var pins: [3]rt_mod.LcdLine = undefined;
        for ([_]u8{ lcd.cs, lcd.sid, lcd.sclk }, &pins) |n, *x| {
            const p = g.board.pins[n];
            const pin_addr: u16 = @backingInt(p.port);
            x.* = .{ .port = pin_addr + 2, .ddr = pin_addr + 1, .bit = p.bit };
        }
        g.rt.lcd = .{ .cs = pins[0], .sid = pins[1], .sclk = pins[2] };
    }

    /// Z = the address of element `index` of `array`, after the check
    /// of the index.
    fn elemAddr(g: *Gen, array: u16, index: *const Expr) Error!void {
        try g.expr(index);
        try g.elemAddrA(array, false);
    }

    /// Z = the address of element A of the array. The index must be
    /// below the size of an array, or below the length of a list; for
    /// `append`, below the size of the list.
    fn elemAddrA(g: *Gen, array: u16, append: bool) Error!void {
        const ar = g.prog.arrays[array];
        // 0 <= index < limit, unsigned.
        const ok = try g.label();
        const bad = try g.label();
        try g.e(.mov, .{ .a = 0, .b = 24 });
        try g.e(.@"or", .{ .a = 0, .b = 25 });
        g.a.branch(.brbc, @backingInt(enc.Flag.z), bad) catch |err| return g.encErr(err);
        if (ar.len != null and !append) {
            const at = g.global_addr[ar.len.?];
            try g.e(.lds, .{ .a = 26, .k = at });
            try g.e(.lds, .{ .a = 27, .k = at + 1 });
        } else {
            try g.ldi(26, ar.size);
            try g.ldi(27, ar.size >> 8);
        }
        try g.e(.cp, .{ .a = 22, .b = 26 });
        try g.e(.cpc, .{ .a = 23, .b = 27 });
        g.a.branch(.brbs, @backingInt(enc.Flag.c), ok) catch |err| return g.encErr(err);
        g.bind(bad);
        try g.stop(.index);
        g.bind(ok);
        try g.e(.movw, .{ .a = 30, .b = 22 });
        try g.e(.add, .{ .a = 30, .b = 30 });
        try g.e(.adc, .{ .a = 31, .b = 31 });
        try g.e(.add, .{ .a = 30, .b = 30 });
        try g.e(.adc, .{ .a = 31, .b = 31 });
        const base = g.array_addr[array];
        const neg: u32 = 0x10000 - @as(u32, base);
        try g.e(.subi, .{ .a = 30, .k = @intCast(neg & 0xff) });
        try g.e(.sbci, .{ .a = 31, .k = @intCast((neg >> 8) & 0xff) });
    }

    // ---- Expressions ----

    fn pushA(g: *Gen) Error!void {
        for ([_]u8{ 25, 24, 23, 22 }) |r| try g.e(.push, .{ .a = r });
    }

    fn popA(g: *Gen) Error!void {
        for ([_]u8{ 22, 23, 24, 25 }) |r| try g.e(.pop, .{ .a = r });
    }

    fn aToB(g: *Gen) Error!void {
        try g.e(.movw, .{ .a = 18, .b = 22 });
        try g.e(.movw, .{ .a = 20, .b = 24 });
    }

    /// The left side in A and the right side in B.
    fn operands(g: *Gen, x: *const Expr, y: *const Expr) Error!void {
        if (y.k == .int) {
            try g.expr(x);
            const v: u32 = @bitCast(y.k.int);
            for (0..4) |j| try g.ldi(@intCast(18 + j), v >> @intCast(8 * j));
            return;
        }
        try g.expr(x);
        try g.pushA();
        try g.expr(y);
        try g.aToB();
        try g.popA();
    }

    fn overflowCheck(g: *Gen) Error!void {
        const ok = try g.label();
        g.a.branch(.brbc, @backingInt(enc.Flag.v), ok) catch |err| return g.encErr(err);
        try g.stop(.overflow);
        g.bind(ok);
    }

    /// A = 1 when the flag of the last compare is in `set`, else 0.
    fn setIf(g: *Gen, f: enc.Form, flag: enc.Flag) Error!void {
        try g.ldi(22, 1);
        const done = try g.label();
        g.a.branch(f, @backingInt(flag), done) catch |err| return g.encErr(err);
        try g.ldi(22, 0);
        g.bind(done);
        try g.ldi(23, 0);
        try g.ldi(24, 0);
        try g.ldi(25, 0);
    }

    fn cmpAB(g: *Gen) Error!void {
        try g.e(.cp, .{ .a = 22, .b = 18 });
        try g.e(.cpc, .{ .a = 23, .b = 19 });
        try g.e(.cpc, .{ .a = 24, .b = 20 });
        try g.e(.cpc, .{ .a = 25, .b = 21 });
    }

    fn cmpBA(g: *Gen) Error!void {
        try g.e(.cp, .{ .a = 18, .b = 22 });
        try g.e(.cpc, .{ .a = 19, .b = 23 });
        try g.e(.cpc, .{ .a = 20, .b = 24 });
        try g.e(.cpc, .{ .a = 21, .b = 25 });
    }

    /// A = 1 when A is not 0, else 0.
    fn truthA(g: *Gen) Error!void {
        try g.e(.@"or", .{ .a = 22, .b = 23 });
        try g.e(.@"or", .{ .a = 22, .b = 24 });
        try g.e(.@"or", .{ .a = 22, .b = 25 });
        try g.setIf(.brbc, .z);
    }

    fn expr(g: *Gen, x: *const Expr) Error!void {
        if (x.ty == .double) return g.fail("doubles are not in the AVR back end yet", .{});
        const saved = g.line;
        defer g.line = saved;
        if (x.line != 0) g.line = x.line;
        switch (x.k) {
            .int => |v| {
                const u: u32 = @bitCast(v);
                for (0..4) |j| try g.ldi(@intCast(22 + j), u >> @intCast(8 * j));
            },
            .dbl => unreachable,
            .local => |s| for (0..4) |j| try g.ldSlot(@intCast(22 + j), g.frame.off[s] + @as(u16, @intCast(j))),
            .global => |id| for (0..4) |j| try g.e(.lds, .{ .a = @intCast(22 + j), .k = g.global_addr[id] + @as(i32, @intCast(j)) }),
            .elem => |el| {
                try g.elemAddr(el.array, el.index);
                for (0..4) |j| try g.e(.ldd_z, .{ .a = @intCast(22 + j), .k = @intCast(j) });
            },
            .un => |u| {
                try g.expr(u.a);
                switch (u.op) {
                    .neg => {
                        try g.aToB();
                        try g.clearA();
                        try g.e(.sub, .{ .a = 22, .b = 18 });
                        try g.e(.sbc, .{ .a = 23, .b = 19 });
                        try g.e(.sbc, .{ .a = 24, .b = 20 });
                        try g.e(.sbc, .{ .a = 25, .b = 21 });
                        try g.overflowCheck();
                    },
                    .not => {
                        try g.e(.@"or", .{ .a = 22, .b = 23 });
                        try g.e(.@"or", .{ .a = 22, .b = 24 });
                        try g.e(.@"or", .{ .a = 22, .b = 25 });
                        try g.setIf(.brbs, .z);
                    },
                    .bitnot => for (22..26) |r| try g.e(.com, .{ .a = @intCast(r) }),
                }
            },
            .bin => |b| try g.binary(b.op, b.a, b.b),
            .cond => |c| {
                const other = try g.label();
                const end = try g.label();
                try g.expr(c[0]);
                try g.jumpIfZero(other);
                try g.expr(c[1]);
                try g.jmp(end);
                g.bind(other);
                try g.expr(c[2]);
                g.bind(end);
            },
            .call => |c| {
                var bytes: u16 = 0;
                for (c.args) |arg| {
                    try g.expr(arg);
                    try g.pushA();
                    bytes += 4;
                }
                try g.call(g.proc_labels[c.proc]);
                if (bytes > 0) {
                    // SP up past the arguments; A keeps the result.
                    try g.e(.in, .{ .a = 26, .k = 0x3d });
                    try g.e(.in, .{ .a = 27, .k = 0x3e });
                    try g.e(.adiw, .{ .a = 26, .k = @intCast(@min(bytes, 63)) });
                    var left = bytes -| 63;
                    while (left > 0) : (left -|= 63) try g.e(.adiw, .{ .a = 26, .k = @intCast(@min(left, 63)) });
                    try g.e(.in, .{ .a = 0, .k = 0x3f });
                    try g.e(.bclr, .{ .b = 7 });
                    try g.e(.out, .{ .a = 27, .k = 0x3e });
                    try g.e(.out, .{ .a = 0, .k = 0x3f });
                    try g.e(.out, .{ .a = 26, .k = 0x3d });
                }
            },
            .builtin => |bi| try g.builtin(@fromBackingInt(@intCast(bi.id)), bi.args),
            .func => |f| switch (f.f) {
                .int, .double, .sqrt, .round => return g.fail("{s}() of a double is not in the AVR back end yet", .{@tagName(f.f)}),
                .abs => {
                    try g.expr(f.args[0]);
                    const pos = try g.label();
                    try g.e(.sbrs, .{ .a = 25, .b = 7 });
                    g.a.branch(.rjmp, 0, pos) catch |err| return g.encErr(err);
                    try g.aToB();
                    try g.clearA();
                    try g.e(.sub, .{ .a = 22, .b = 18 });
                    try g.e(.sbc, .{ .a = 23, .b = 19 });
                    try g.e(.sbc, .{ .a = 24, .b = 20 });
                    try g.e(.sbc, .{ .a = 25, .b = 21 });
                    try g.overflowCheck();
                    g.bind(pos);
                },
                .min, .max => {
                    try g.expr(f.args[0]);
                    for (f.args[1..]) |arg| {
                        try g.pushA();
                        try g.expr(arg);
                        try g.aToB();
                        try g.popA();
                        // Keep A when A < B for min, A >= B for max.
                        const keep = try g.label();
                        try g.cmpAB();
                        g.a.branch(if (f.f == .min) .brbs else .brbc, @backingInt(enc.Flag.s), keep) catch |err| return g.encErr(err);
                        try g.e(.movw, .{ .a = 22, .b = 18 });
                        try g.e(.movw, .{ .a = 24, .b = 20 });
                        g.bind(keep);
                    }
                },
            },
        }
    }

    fn binary(g: *Gen, op: front.BinOp, x: *const Expr, y: *const Expr) Error!void {
        switch (op) {
            .land, .lor => {
                // A short circuit, as in Tcl.
                const end = try g.label();
                const rhs = try g.label();
                try g.expr(x);
                try g.truthA();
                // land: 0 ends with 0. lor: 1 ends with 1.
                try g.e(.cpi, .{ .a = 22, .k = 0 });
                g.a.branch(if (op == .land) .brbc else .brbs, @backingInt(enc.Flag.z), rhs) catch |err| return g.encErr(err);
                try g.jmp(end);
                g.bind(rhs);
                try g.expr(y);
                try g.truthA();
                g.bind(end);
                return;
            },
            else => {},
        }
        try g.operands(x, y);
        switch (op) {
            .add => {
                try g.e(.add, .{ .a = 22, .b = 18 });
                try g.e(.adc, .{ .a = 23, .b = 19 });
                try g.e(.adc, .{ .a = 24, .b = 20 });
                try g.e(.adc, .{ .a = 25, .b = 21 });
                try g.overflowCheck();
            },
            .sub => {
                try g.e(.sub, .{ .a = 22, .b = 18 });
                try g.e(.sbc, .{ .a = 23, .b = 19 });
                try g.e(.sbc, .{ .a = 24, .b = 20 });
                try g.e(.sbc, .{ .a = 25, .b = 21 });
                try g.overflowCheck();
            },
            .band, .bor, .bxor => {
                const f: enc.Form = switch (op) {
                    .band => .@"and",
                    .bor => .@"or",
                    else => .eor,
                };
                for (0..4) |j| try g.e(f, .{ .a = @intCast(22 + j), .b = @intCast(18 + j) });
            },
            .mul, .div, .mod, .shl, .shr => {
                try g.lineArg();
                try g.rtCall(switch (op) {
                    .mul => .mul,
                    .div => .div,
                    .mod => .mod,
                    .shl => .shl,
                    else => .shr,
                });
            },
            .eq => {
                try g.cmpAB();
                try g.setIf(.brbs, .z);
            },
            .ne => {
                try g.cmpAB();
                try g.setIf(.brbc, .z);
            },
            .lt => {
                try g.cmpAB();
                try g.setIf(.brbs, .s);
            },
            .ge => {
                try g.cmpAB();
                try g.setIf(.brbc, .s);
            },
            .gt => {
                try g.cmpBA();
                try g.setIf(.brbs, .s);
            },
            .le => {
                try g.cmpBA();
                try g.setIf(.brbc, .s);
            },
            .land, .lor => unreachable,
        }
    }

    fn methodOf(c: Cmd) ?motion_mod.Method {
        return switch (c) {
            .st_moveto => .moveto,
            .st_move => .move,
            .st_position => .position,
            .st_target => .target,
            .st_busy => .busy,
            .st_stop => .stop,
            .st_zero => .zero,
            .enc_count => .count,
            .enc_pressed => .pressed,
            .enc_zero => .enc_zero,
            else => null,
        };
    }

    fn optInt(g: *Gen, o: front.Object, key: []const u8, lo: i64, hi: i64) Error!?i64 {
        for (o.options) |x| if (std.mem.eql(u8, x.key, key)) {
            const n = std.fmt.parseInt(i64, x.value, 0) catch return g.fail("{s} of {s}: \"{s}\" is not an integer", .{ key, o.name, x.value });
            if (n < lo or n > hi) return g.fail("{s} of {s}: {d} is outside {d} to {d}", .{ key, o.name, n, lo, hi });
            return n;
        };
        return null;
    }

    /// A pin of an object: on the board, not reserved but in a group.
    fn objPin(g: *Gen, o: front.Object, what: []const u8, n: i64) Error!motion_mod.Pin {
        if (n < 0 or n >= g.board.pins.len) return g.fail("{s} of {s}: {s} has no pin {d}", .{ what, o.name, g.board.name, n });
        if (g.board.isReserved(@intCast(n))) |r| if (r.group == null or !std.mem.eql(u8, r.group.?, "stepper"))
            return g.fail("{s} of {s}: pin {d} is {s} on {s}", .{ what, o.name, n, r.what, g.board.name });
        const p = g.board.pins[@intCast(n)];
        return .{ .pin = @backingInt(p.port), .bit = p.bit };
    }

    fn stepperOf(g: *Gen, o: front.Object) Error!motion_mod.Stepper {
        var step: ?i64 = try g.optInt(o, "-step", 0, 255);
        var dir: ?i64 = try g.optInt(o, "-dir", 0, 255);
        var en: ?i64 = try g.optInt(o, "-enable", 0, 255);
        var inv = (try g.optInt(o, "-invert-dir", 0, 1)) orelse -1;
        for (o.options) |x| if (std.mem.eql(u8, x.key, "-axis")) {
            const ax = for (g.board.axes) |ax| {
                if (std.mem.eql(u8, ax.name, x.value)) break ax;
            } else {
                var names: std.ArrayList(u8) = .empty;
                for (g.board.axes) |ax| {
                    try names.appendSlice(g.gpa, " ");
                    try names.appendSlice(g.gpa, ax.name);
                }
                return g.fail("{s} has no axis \"{s}\"; the axes are:{s}", .{ g.board.name, x.value, if (names.items.len == 0) " none" else names.items });
            };
            step = step orelse ax.step;
            dir = dir orelse ax.dir;
            en = en orelse ax.enable;
            if (inv < 0) inv = @intFromBool(ax.invert_dir);
        };
        if (step == null or dir == null) return g.fail("stepper {s} needs -axis, or -step and -dir", .{o.name});
        const speed = (try g.optInt(o, "-speed", 1, motion_mod.rate / 2)) orelse 1000;
        const accel = (try g.optInt(o, "-accel", 24, 10_000_000)) orelse 4000;
        const idle = (try g.optInt(o, "-idle-off", 0, 3_600_000)) orelse 0;
        const r: u64 = motion_mod.rate;
        return .{
            .step = try g.objPin(o, "-step", step.?),
            .dir = try g.objPin(o, "-dir", dir.?),
            .enable = if (en) |n| try g.objPin(o, "-enable", n) else null,
            .invert_dir = inv == 1,
            .vmax = @intCast((@as(u64, @intCast(speed)) << 24) / r),
            .accel = @intCast(@max(1, (@as(u64, @intCast(accel)) << 24) / (r * r))),
            .idle_ticks = @intCast(@as(u64, @intCast(idle)) * r / 1000),
            .base = 0,
        };
    }

    fn encoderOf(g: *Gen, o: front.Object) Error!motion_mod.Encoder {
        const pa = (try g.optInt(o, "-a", 0, 255)) orelse return g.fail("encoder {s} needs -a PIN and -b PIN", .{o.name});
        const pb = (try g.optInt(o, "-b", 0, 255)) orelse return g.fail("encoder {s} needs -a PIN and -b PIN", .{o.name});
        const btn = try g.optInt(o, "-button", 0, 255);
        const per = (try g.optInt(o, "-steps-per-detent", 2, 4)) orelse 4;
        if (per == 3) return g.fail("-steps-per-detent of {s}: 2 or 4", .{o.name});
        return .{
            .a = try g.objPin(o, "-a", pa),
            .b = try g.objPin(o, "-b", pb),
            .button = if (btn) |n| try g.objPin(o, "-button", n) else null,
            .shift = if (per == 2) 1 else 2,
            .base = 0,
        };
    }

    /// `ztcl::board::pwm PIN DUTY`: the pin a number, so the registers of
    /// its timer are known. Duty 0 and 255 turn the timer output off and
    /// drive the pin low or high, with no spike of fast PWM at 0.
    fn pwmCall(g: *Gen, args: []const *Expr) Error!void {
        if (args[0].k != .int) return g.fail("the pin of pwm is a number, so the compiler knows its timer", .{});
        const pin = args[0].k.int;
        const pw = for (g.board.pwm) |x| {
            if (x.pin == pin) break x;
        } else {
            var list: std.ArrayList(u8) = .empty;
            for (g.board.pwm, 0..) |x, i| {
                if (i > 0) try list.appendSlice(g.gpa, " ");
                try list.print(g.gpa, "{d}", .{x.pin});
            }
            return g.fail("pin {d} has no PWM on {s}; the PWM pins are: {s}", .{ pin, g.board.name, list.items });
        };
        const p = g.board.pins[@intCast(pin)];
        const port: u16 = @backingInt(p.port);
        try g.expr(args[1]);
        try g.lineArg();
        try g.rtCall(.pwm_duty);
        const rt = &g.rt;
        rt.setBit(port + 1, p.bit, true) catch |err| return g.encErr(err);
        const zero = try g.label();
        const full = try g.label();
        const end = try g.label();
        try g.e(.cpi, .{ .a = 22, .k = 0 });
        g.a.branch(.brbs, @backingInt(enc.Flag.z), zero) catch |err| return g.encErr(err);
        try g.e(.cpi, .{ .a = 22, .k = 255 });
        g.a.branch(.brbs, @backingInt(enc.Flag.z), full) catch |err| return g.encErr(err);
        try g.e(.lds, .{ .a = 24, .k = pw.tccra });
        try g.e(.ori, .{ .a = 24, .k = pw.wgm_a | pw.com });
        try g.e(.sts, .{ .a = 24, .k = pw.tccra });
        try g.ldi(24, pw.b_val);
        try g.e(.sts, .{ .a = 24, .k = pw.tccrb });
        if (pw.wide) try g.e(.sts, .{ .a = 1, .k = pw.ocr + 1 });
        try g.e(.sts, .{ .a = 22, .k = pw.ocr });
        try g.jmp(end);
        for ([_]Label{ zero, full }, [_]bool{ false, true }) |l, high| {
            g.bind(l);
            try g.e(.lds, .{ .a = 24, .k = pw.tccra });
            try g.e(.andi, .{ .a = 24, .k = ~pw.com });
            try g.e(.sts, .{ .a = 24, .k = pw.tccra });
            rt.setBit(port + 2, p.bit, high) catch |err| return g.encErr(err);
            if (!high) try g.jmp(end);
        }
        g.bind(end);
    }

    fn builtin(g: *Gen, c: Cmd, args: []const *Expr) Error!void {
        // The reserved pins of the board, when the pin is a number.
        switch (c) {
            .pin_mode, .pin_write, .pin_toggle, .pwm => if (args[0].k == .int) {
                const pin = args[0].k.int;
                if (pin >= 0) if (g.board.isReserved(@intCast(pin))) |r| {
                    return g.fail("pin {d} is {s} on {s}: a script may not drive it", .{ pin, r.what, g.board.name });
                };
            },
            else => {},
        }
        if (methodOf(c)) |m| {
            const base = g.obj_base[@intCast(args[0].k.int)];
            if (args.len > 1) try g.expr(args[1]);
            var shift: u2 = 2;
            for (g.motion.encoders) |x| if (x.base == base) {
                shift = x.shift;
            };
            return motion_mod.method(&g.rt, m, base, shift) catch |err| g.encErr(err);
        }
        switch (c) {
            .lcd_pixel, .lcd_line => {
                // Each coordinate checked, as a byte on the stack, then
                // in the registers of gfx_pixel and gfx_line.
                for (args, 0..) |x, i| {
                    try g.expr(x);
                    try g.lineArg();
                    try g.rtCall(if (i == args.len - 1) .gfx_on else if (i % 2 == 0) .gfx_x else .gfx_y);
                    try g.e(.push, .{ .a = 22 });
                }
                const regs: []const u8 = if (c == .lcd_pixel) &.{ 18, 20, 22 } else &.{ 18, 21, 19, 20, 22 };
                for (regs) |r| try g.e(.pop, .{ .a = r });
                return g.rtCall(if (c == .lcd_pixel) .gfx_pixel else .gfx_line);
            },
            .lcd_fill => {
                try g.expr(args[0]);
                try g.rtCall(.gfx_on);
                return g.rtCall(.gfx_fill);
            },
            .lcd_show => return g.rtCall(.gfx_show),
            .pwm => return g.pwmCall(args),
            .lcd_plot, .lcd_get => {
                // Each coordinate clipped to 0xff outside the display.
                for (args, 0..) |x, i| {
                    try g.expr(x);
                    try g.rtCall(if (i == 2) .gfx_on else if (i == 0) .gfx_cx else .gfx_cy);
                    try g.e(.push, .{ .a = 22 });
                }
                const regs: []const u8 = if (c == .lcd_plot) &.{ 18, 20, 22 } else &.{ 20, 22 };
                for (regs) |r| try g.e(.pop, .{ .a = r });
                return g.rtCall(if (c == .lcd_plot) .gfx_plot else .gfx_get);
            },
            else => {},
        }
        switch (args.len) {
            0 => {},
            1 => try g.expr(args[0]),
            else => try g.operands(args[0], args[1]),
        }
        switch (c) {
            .pin_mode, .pin_write, .pin_read, .pin_toggle, .adc, .eeprom_read, .eeprom_write, .lcd_goto => try g.lineArg(),
            else => {},
        }
        try g.rtCall(switch (c) {
            .pin_mode => .pin_mode,
            .pin_write => .pin_write,
            .pin_read => .pin_read,
            .pin_toggle => .pin_toggle,
            .adc => .adc,
            .millis => .millis,
            .after => .delay,
            .uart_read => .uart_read,
            .uart_write => blk: {
                try g.e(.mov, .{ .a = 24, .b = 22 });
                break :blk .put_byte;
            },
            .eeprom_read => .eeprom_read,
            .eeprom_write => .eeprom_write,
            .lcd_clear => .lcd_clear,
            .lcd_goto => .lcd_goto,
            else => unreachable,
        });
    }
};

/// Compiles a checked program for `board`.
pub fn build(gpa: std.mem.Allocator, board: *const Board, prog: front.Program, diag: *front.Diag) Error!Image {
    // `ztcl::board::claim GROUP` frees the reserved pins of GROUP. A pin with no
    // group, such as a heater, stays reserved.
    var b = board.*;
    var kept: std.ArrayList(board_mod.Reserved) = .empty;
    defer kept.deinit(gpa);
    for (prog.claims) |c| {
        var found = false;
        for (board.reserved) |r| if (r.group) |grp| if (std.mem.eql(u8, grp, c.name)) {
            found = true;
        };
        if (!found) {
            diag.line = c.line;
            diag.msg = try std.fmt.allocPrint(gpa, "{s} has no pins of the group \"{s}\" to claim", .{ board.name, c.name });
            return error.Subset;
        }
    }
    for (board.reserved) |r| {
        const claimed = if (r.group) |grp| for (prog.claims) |c| {
            if (std.mem.eql(u8, grp, c.name)) break true;
        } else false else false;
        if (!claimed) try kept.append(gpa, r);
    }
    b.reserved = kept.items;
    var g: Gen = .{ .gpa = gpa, .board = &b, .prog = prog, .diag = diag, .a = undefined };
    return g.build();
}

const Interp = @import("../interp/interp.zig").Interp;
const sim = @import("sim.zig");
const St7920 = @import("st7920.zig").St7920;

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
    /// The 4 text lines of the display of the board, or null for a board
    /// with no display; `lcd_bad` counts the frames that the display did
    /// not know.
    lcd: ?[4][16]u8 = null,
    lcd_bad: u32 = 0,
    /// The graphics RAM, when the program turned the graphics on.
    gdram: ?[64][16]u8 = null,
    stop: sim.Stop,
    /// GPIOR0 at the stop: a `rt.Code`.
    code: u8,
    cycles: u64,
};

pub const RunOptions = struct {
    max_cycles: u64 = 100_000_000,
    in: []const u8 = "",
    adc: [16]u16 = @splat(0),
    trace: ?*std.ArrayList(sim.Write) = null,
    /// The pins that something outside drives, and their levels.
    drive: []const Drive = &.{},
};

/// A pin that something outside drives to `level` from `at` ms of the run.
pub const Drive = struct { pin: u8, level: u1, at: u32 = 0 };

/// Runs an image in the simulator of `board`. The output lives in `gpa`.
pub fn simulate(gpa: std.mem.Allocator, board: *const Board, words: []const u16, opts: RunOptions) !RunResult {
    var c = try sim.Cpu.init(gpa, board.mcu);
    defer c.deinit();
    try c.load(0, words);
    try c.in.appendSlice(gpa, opts.in);
    c.adc_in = opts.adc;
    c.trace = opts.trace;
    for (opts.drive) |dr| {
        if (dr.pin >= board.pins.len or dr.at != 0) continue;
        const p = board.pins[dr.pin];
        c.drive(@backingInt(p.port), p.bit, dr.level);
    }
    var lcd: ?St7920 = null;
    if (board.lcd) |l| {
        var wires: [3]@import("st7920.zig").Line = undefined;
        for ([_]u8{ l.cs, l.sid, l.sclk }, &wires) |n, *w| w.* = .{ .port = @backingInt(board.pins[n].port) + 2, .bit = board.pins[n].bit };
        lcd = .{ .wires = wires };
        c.lcd = &lcd.?;
    }
    // The drives with a time, in the order of their times.
    var st: sim.Stop = .cycles;
    var done_at: u32 = 0;
    while (true) {
        var next: ?u32 = null;
        for (opts.drive) |dr| if (dr.at > done_at and (next == null or dr.at < next.?)) {
            next = dr.at;
        };
        const until = if (next) |n| @min(opts.max_cycles, @as(u64, n) * (board.f_cpu / 1000)) else opts.max_cycles;
        st = c.run(until);
        if (st != .cycles or next == null or until == opts.max_cycles) break;
        for (opts.drive) |dr| if (dr.at == next.? and dr.pin < board.pins.len) {
            const p = board.pins[dr.pin];
            c.drive(@backingInt(p.port), p.bit, dr.level);
        };
        done_at = next.?;
    }
    return .{
        .out = try gpa.dupe(u8, c.out.items),
        .stop = st,
        .code = c.data[sim.GPIOR0],
        .cycles = c.cycles,
        .lcd = if (lcd) |l| l.lines() else null,
        .lcd_bad = if (lcd) |l| l.bad else 0,
        .gdram = if (lcd) |l| (if (l.graphics) l.gdram else null) else null,
    };
}
