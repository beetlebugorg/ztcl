//! The front end of the compilers of a strict subset of Tcl: the check of
//! a script against the profile of a target, and the typed tree that a
//! back end turns into code (docs/dev/avr-aot.md).
//!
//! The parser of ztcl reads the script (`interp.Parser`), and the parser
//! of `expr` reads each expression (`expr.compile`), so a script of the
//! subset is a script of Tcl with the same words. This file walks the
//! commands and the expression trees, and gives a `Program` or an error
//! with the line, the reason, and what to write in its place.
//!
//! The subset is static. A value is a 32-bit int or, where the profile
//! has them, a double. A variable has one type: the type of its first
//! `set`. A proc gets the types of its arguments from its first call, and
//! each other call must give the same types. A proc that returns a value
//! has one return type. The top level of the script is proc 0, and its
//! variables are the globals; a proc reaches a global with `global`.
//! Arrays have a fixed size, from the array command of the profile
//! (`ztcl::board::array name size ?int|double?`), at the top level. A list is a
//! global array with a length: `lappend` adds at the length, and the
//! bound pass (bound.zig) gives the array the most elements that the
//! program can add. Text exists only in `puts`.
//!
//! A profile names the commands of its target (`Builtin`): a command
//! and an optional subcommand, the kinds of the arguments, and the type
//! of the result. Each target adds its own hints for the commands that
//! the subset does not have. A back end reads the `Program` and needs no
//! part of Tcl.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("../interp/interp.zig");
const expr = @import("../expr.zig");
const Interp = interp.Interp;
const bound = @import("bound.zig");
const value_mod = @import("../value.zig");
const Value = value_mod.Value;

pub const Type = enum {
    int,
    double,

    pub fn name(t: Type) []const u8 {
        return @tagName(t);
    }
};

pub const UnOp = enum { neg, not, bitnot };

pub const BinOp = enum { add, sub, mul, div, mod, shl, shr, lt, gt, le, ge, eq, ne, band, bor, bxor, land, lor };

/// The math functions of `expr` that a profile can allow.
pub const Func = enum { int, double, abs, min, max, sqrt, round };

pub const Expr = struct {
    ty: Type,
    line: u32,
    k: Kind,

    pub const Kind = union(enum) {
        int: i32,
        dbl: f64,
        local: u16,
        global: u16,
        elem: struct { array: u16, index: *Expr },
        un: struct { op: UnOp, a: *Expr },
        bin: struct { op: BinOp, a: *Expr, b: *Expr },
        cond: [3]*Expr,
        call: struct { proc: u16, args: []*Expr },
        builtin: struct { id: u16, args: []*Expr },
        func: struct { f: Func, args: []*Expr },
    };
};

pub const Part = union(enum) { text: []const u8, value: *Expr };

pub const Arm = struct { cond: *Expr, body: []Stmt };

pub const Stmt = struct {
    line: u32,
    k: Kind,

    pub const Kind = union(enum) {
        set_local: struct { slot: u16, e: *Expr },
        set_global: struct { id: u16, e: *Expr },
        set_elem: struct { array: u16, index: *Expr, e: *Expr },
        /// `lappend`: the element goes at the length of the list, and the
        /// length grows by one.
        append: struct { array: u16, e: *Expr },
        @"if": struct { arms: []Arm, els: []Stmt },
        /// `while`, `for` with its step, and `foreach` over the list
        /// `over`. `trip` is the form of a `for` that the bound pass
        /// can count.
        loop: struct { cond: *Expr, body: []Stmt, step: []Stmt, over: ?u16 = null, trip: ?Trip = null },
        brk,
        cont,
        ret: ?*Expr,
        eval: *Expr,
        /// `chan`: 0 for the default channel, else 1 + the index of the
        /// channel in `Profile.channels`.
        puts: struct {
            parts: []Part,
            newline: bool,
            chan: u8 = 0,
            /// For the text of the graphics: x, y, and the scale.
            at: ?[]*Expr = null,
        },
    };
};

/// A `for` of the form `for {set V A} {$V < B} {incr V S}`.
pub const Trip = struct {
    pub const Var = union(enum) { local: u16, global: u16 };
    v: Var,
    init: *Expr,
    op: BinOp,
    limit: *Expr,
    step: i32,
};

pub const Proc = struct {
    name: []const u8,
    /// The types of the slots: the arguments first, then the locals.
    slots: std.ArrayList(Type) = .empty,
    nargs: u16 = 0,
    ret: ?Type = null,
    body: []Stmt = &.{},
    /// The line of the `proc` command.
    line: u32 = 0,
    state: enum { unused, checking, done } = .unused,
    text: []const u8 = "",
    params: []const []const u8 = &.{},
    body_line: u32 = 0,
};

pub const Global = struct { name: []const u8, ty: Type };
/// A fixed array, or a list: an array with its length in the global
/// `len`. The bound pass (bound.zig) sets the size of a list.
/// `byte`: an int array of 1 byte for each element, from 0 to 255, of a
/// profile with `byte_arrays`.
pub const Array = struct { name: []const u8, ty: Type, size: u32, len: ?u16 = null, line: u32 = 0, byte: bool = false };

pub const Claim = struct { name: []const u8, line: u32 };

/// A command that a script makes, as a Tk widget: `ztcl::board::stepper
/// y -axis y` makes the command `y`, and `y moveto 100` is a builtin of
/// the kind with the index of the object as its first argument.
pub const ObjectKind = struct {
    /// The command that makes an object: "ztcl::board::stepper".
    cmd: []const u8,
    /// The `cmd` of the builtins of the objects, whose first argument
    /// is the index of the object.
    methods: []const u8,
    /// The options, each with a value: "-axis".
    options: []const []const u8,
    usage: []const u8,
};

pub const Option = struct { key: []const u8, value: []const u8 };

/// A form of a command that the profile writes in the subset itself: a
/// proc of `Profile.library`, which the compiler checks and builds only
/// when a script uses the form. `cmd sub ARG... ?flag?` calls `proc` with
/// the args; with `flag`, the form takes the word `flag` last.
pub const LibForm = struct {
    cmd: []const u8,
    sub: []const u8,
    flag: ?[]const u8 = null,
    proc: []const u8,
    nargs: u8,
    usage: []const u8,
};

pub const Object = struct {
    kind: u16,
    name: []const u8,
    options: []const Option,
    line: u32,
};

pub const Program = struct {
    /// Proc 0 is the top level.
    procs: []Proc,
    globals: []Global,
    arrays: []Array,
    claims: []Claim = &.{},
    objects: []Object = &.{},
    /// The line of the first use of each builtin of the profile, and of
    /// each channel of `Profile.channels`; 0 for no use.
    builtin_lines: []u32 = &.{},
    channel_lines: []u32 = &.{},
    /// The literal byte lists of the arguments of kind `bytes`.
    data: []const []const u8 = &.{},
};

/// The kind of an argument of a builtin.
pub const ArgKind = union(enum) {
    /// A value of this type. An int converts to a double.
    value: Type,
    /// One of these words. The argument is the index of the word, an int.
    word: []const []const u8,
    /// A word that is a list of one or more of these words, as `{low high}`.
    /// The argument is the mask of the indexes, an int.
    flags: []const []const u8,
    /// A word that is a name of a value, such as a note. The form matches
    /// only a name; the next form of the same command takes the rest.
    name: Name,
    /// A literal list of ints from 0 to 255, such as `{1 2 255}`. The
    /// argument is the index of the list in `Program.data`.
    bytes,
};

pub const Name = struct {
    /// The value of a name, null when the text is not a name, a value
    /// below 0 when the name is out of range.
    parse: *const fn ([]const u8) ?i32,
    /// The range, for the error.
    range: []const u8,
};

pub const Builtin = struct {
    cmd: []const u8,
    sub: ?[]const u8 = null,
    args: []const ArgKind = &.{},
    result: ?Type = null,
    /// The text of the usage, for an error: "ztcl::board::pin write PIN VALUE".
    usage: []const u8,
};

pub const Hint = struct { cmd: []const u8, text: []const u8 };

pub const Profile = struct {
    /// The name of the target, for the errors: "the board".
    name: []const u8,
    builtins: []const Builtin,
    doubles: bool = true,
    /// The command that makes an array, or null for no arrays.
    array_cmd: ?[]const u8 = null,
    /// The command that claims a group of reserved pins at the top
    /// level (`ztcl::board::claim stepper`), or null. The back end checks the
    /// group.
    claim_cmd: ?[]const u8 = null,
    objects: []const ObjectKind = &.{},
    /// The text of the procs of `forms`, in the subset.
    library: []const u8 = "",
    forms: []const LibForm = &.{},
    funcs: []const Func = &.{ .int, .double, .abs, .min, .max },
    hints: []const Hint = &.{},
    /// A double in `puts`.
    puts_double: bool = false,
    /// The array command takes the type `byte`.
    byte_arrays: bool = false,
    /// The command whose subcommand `text X Y STRING ?-font small|big?`
    /// draws text in the graphics, such as "ztcl::board::lcd", and the
    /// index of its builtin that marks the use, `<lcd> at`.
    text_cmd: ?[]const u8 = null,
    text_mark: u16 = 0,
    /// The channels of `puts` other than stdout, such as "lcd".
    channels: []const []const u8 = &.{},
};

/// The hints for the commands that no profile has.
const common_hints = [_]Hint{
    .{ .cmd = "llength", .text = "a list is not in the subset. Keep the count in a variable" },
    .{ .cmd = "list", .text = "a list is made only by set: set l [list 1 2 3], or set l {}" },
    .{ .cmd = "dict", .text = "a dict grows at run time. Use fixed arrays" },
    .{ .cmd = "array", .text = "use ARRAY name SIZE for a fixed array" },
    .{ .cmd = "string", .text = "text exists only in puts. Put the text in puts" },
    .{ .cmd = "append", .text = "a string grows at run time. Write each part with puts -nonewline" },
    .{ .cmd = "format", .text = "text exists only in puts. Write the parts with puts -nonewline" },
    .{ .cmd = "eval", .text = "the compiler must know each command before the run" },
    .{ .cmd = "uplevel", .text = "the compiler must know each variable before the run. Pass the value as an argument, or use global" },
    .{ .cmd = "upvar", .text = "the compiler must know each variable before the run. Return the value, or use global" },
    .{ .cmd = "rename", .text = "the compiler must know each command before the run" },
    .{ .cmd = "info", .text = "the compiler must know each command and variable before the run" },
    .{ .cmd = "namespace", .text = "put the procs at the top level" },
    .{ .cmd = "catch", .text = "an error stops the program and prints its line. Check the values with if before the command" },
    .{ .cmd = "try", .text = "an error stops the program and prints its line. Check the values with if before the command" },
    .{ .cmd = "error", .text = "an error stops the program. Use puts, then return" },
    .{ .cmd = "unset", .text = "a variable lives for its proc" },
    .{ .cmd = "variable", .text = "use global in a proc" },
    .{ .cmd = "source", .text = "put the whole program in one file" },
    .{ .cmd = "package", .text = "put the whole program in one file" },
    .{ .cmd = "gets", .text = "read bytes one at a time" },
    .{ .cmd = "open", .text = "there are no files" },
    .{ .cmd = "exec", .text = "there are no processes" },
    .{ .cmd = "clock", .text = "there is no clock of the day" },
    .{ .cmd = "vwait", .text = "there is no event loop. Use a while loop" },
    .{ .cmd = "update", .text = "there is no event loop" },
    .{ .cmd = "apply", .text = "use a proc" },
};

pub const Diag = struct { line: u32 = 0, msg: []const u8 = "" };

pub const Error = error{ Subset, OutOfMemory };

const Scope = struct {
    proc: u16,
    /// name -> slot
    locals: std.StringHashMapUnmanaged(u16) = .empty,
    /// The names of `global`.
    globals: std.StringHashMapUnmanaged(void) = .empty,
    /// The depth of the loops, for break and continue.
    loops: u32 = 0,
};

pub const Front = struct {
    it: *Interp,
    a: std.mem.Allocator,
    profile: *const Profile,
    diag: *Diag,
    procs: std.ArrayList(Proc) = .empty,
    proc_ids: std.StringHashMapUnmanaged(u16) = .empty,
    globals: std.ArrayList(Global) = .empty,
    global_ids: std.StringHashMapUnmanaged(u16) = .empty,
    arrays: std.ArrayList(Array) = .empty,
    claims: std.ArrayList(Claim) = .empty,
    objects: std.ArrayList(Object) = .empty,
    data: std.ArrayList([]const u8) = .empty,
    object_ids: std.StringHashMapUnmanaged(u16) = .empty,
    library_loaded: bool = false,
    /// The short names of `namespace import`, and their full names.
    imports: std.StringHashMapUnmanaged([]const u8) = .empty,
    builtin_lines: []u32 = &.{},
    channel_lines: []u32 = &.{},
    array_ids: std.StringHashMapUnmanaged(u16) = .empty,
    scope: *Scope = undefined,
    /// The line of the script of the first line of the text in parse.
    base: u32 = 1,
    line: u32 = 1,

    fn fail(f: *Front, comptime fmt: []const u8, args: anytype) Error {
        f.diag.line = f.line;
        f.diag.msg = try std.fmt.allocPrint(f.a, fmt, args);
        return error.Subset;
    }

    fn fixArray(f: *Front, text: []const u8) ![]const u8 {
        const cmd = f.profile.array_cmd orelse "the array command";
        return std.mem.replaceOwned(u8, f.a, text, "ARRAY", cmd);
    }

    /// The error for a command that the subset does not have.
    fn notAllowed(f: *Front, name: []const u8) Error {
        // A short name of a command of the profile, with no import.
        for (f.profile.builtins) |b| if (tailOf(b.cmd)) |t| if (eql(t, name)) {
            return f.fail("\"{s}\" is {s}: add namespace import {s}::* at the top of the script", .{ name, b.cmd, b.cmd[0 .. b.cmd.len - t.len - 2] });
        };
        for (f.profile.hints) |h| if (std.mem.eql(u8, h.cmd, name)) {
            return f.fail("\"{s}\" is not in the subset of {s}: {s}", .{ name, f.profile.name, h.text });
        };
        for (common_hints) |h| if (std.mem.eql(u8, h.cmd, name)) {
            return f.fail("\"{s}\" is not in the subset of {s}: {s}", .{ name, f.profile.name, try f.fixArray(h.text) });
        };
        return f.fail("\"{s}\" is not a command of {s}. A proc of the script must come before its first call", .{ name, f.profile.name });
    }

    fn new(f: *Front, comptime T: type, v: T) Error!*T {
        const p = try f.a.create(T);
        p.* = v;
        return p;
    }

    fn mk(f: *Front, ty: Type, k: Expr.Kind) Error!*Expr {
        return f.new(Expr, .{ .ty = ty, .line = f.line, .k = k });
    }

    fn litText(f: *Front, w: *const interp.Word) Error!?[]const u8 {
        if (w.expand) return f.fail("{{*}} is not in the subset", .{});
        return switch (w.kind) {
            .lit => |v| try f.it.str(v),
            .single => |p| switch (p) {
                .lit => |s| s,
                else => null,
            },
            .multi => null,
        };
    }

    fn parse(f: *Front, text: []const u8) Error!*interp.Script {
        var p: interp.Parser = .{ .a = f.a, .src = text };
        return p.parseScript(false) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => f.fail("{s}", .{p.message}),
        };
    }

    // ---- The program ----

    /// Checks `text`, the whole script.
    pub fn program(f: *Front, text: []const u8) Error!Program {
        f.builtin_lines = try f.a.alloc(u32, f.profile.builtins.len);
        @memset(f.builtin_lines, 0);
        f.channel_lines = try f.a.alloc(u32, f.profile.channels.len);
        @memset(f.channel_lines, 0);
        try f.procs.append(f.a, .{ .name = "", .state = .checking });
        try f.proc_ids.put(f.a, "", 0);
        const script = try f.parse(text);
        // The procs of the library of the profile first: a proc added
        // during the checks would move the list of procs.
        if (f.profile.library.len > 0) try f.loadLibrary();
        // The procs first, so a call can come before the proc in the text
        // of a proc body.
        for (script.cmds) |*cmd| {
            f.line = cmd.line;
            const name = try f.litText(&cmd.words[0]) orelse continue;
            if (std.mem.eql(u8, name, "proc")) try f.defineProc(cmd);
        }
        var top: Scope = .{ .proc = 0 };
        f.scope = &top;
        const main_body = try f.block(script, 1);
        f.procs.items[0].body = main_body;
        f.procs.items[0].state = .done;
        var prog: Program = .{ .procs = f.procs.items, .globals = f.globals.items, .arrays = f.arrays.items, .claims = f.claims.items, .objects = f.objects.items, .builtin_lines = f.builtin_lines, .channel_lines = f.channel_lines, .data = f.data.items };
        var why: bound.Failure = .{};
        bound.solve(f.a, &prog, &why) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Unbounded => {
                const name = prog.arrays[bound.arrayOf(&prog, why.list)].name;
                f.line = why.line;
                return switch (why.why) {
                    .loop => f.fail("the list \"{s}\" has no bound: lappend runs here with no known count. Use for {{set i 0}} {{$i < 10}} {{incr i}} with a constant limit, or foreach over a list", .{name}),
                    .grows => f.fail("the list \"{s}\" has no bound: it grows with a list that grows with it", .{name}),
                    .foreach => f.fail("foreach walks a copy of \"{s}\" in Tcl: the subset cannot change the list in its foreach. Make a new list", .{name}),
                };
            },
        };
        for (prog.arrays) |ar| if (ar.len != null and ar.size > 65535) {
            f.line = ar.line;
            return f.fail("the list \"{s}\" can hold {d} elements, more than 65535", .{ ar.name, ar.size });
        };
        return prog;
    }

    fn defineProc(f: *Front, cmd: *interp.Cmd) Error!void {
        const w = cmd.words;
        if (w.len != 4) return f.fail("proc needs a name, the arguments, and a body", .{});
        const name = try f.litText(&w[1]) orelse return f.fail("the name of a proc must be a plain word", .{});
        if (std.mem.indexOf(u8, name, "::") != null) return f.fail("the name of a proc has no namespace: {s}", .{name});
        if (f.proc_ids.contains(name)) return f.fail("proc \"{s}\" is defined twice", .{name});
        for (f.profile.builtins) |b| if (std.mem.eql(u8, b.cmd, name)) return f.fail("proc \"{s}\" has the name of a command of {s}", .{ name, f.profile.name });
        const args = try f.litText(&w[2]) orelse return f.fail("the arguments of a proc must be a plain word", .{});
        var params: std.ArrayList([]const u8) = .empty;
        var it = std.mem.tokenizeAny(u8, args, " \t\r\n");
        while (it.next()) |p| {
            if (p[0] == '{') return f.fail("an argument with a default value is not in the subset: give each value at the call", .{});
            if (std.mem.eql(u8, p, "args")) return f.fail("\"args\" is not in the subset: give a fixed count of arguments", .{});
            try params.append(f.a, p);
        }
        const body = try f.litText(&w[3]) orelse return f.fail("the body of a proc must be in braces", .{});
        try f.proc_ids.put(f.a, name, @intCast(f.procs.items.len));
        try f.procs.append(f.a, .{ .name = name, .line = f.line, .text = body, .params = params.items, .nargs = @intCast(params.items.len), .body_line = f.base + w[3].line - 1 });
    }

    /// Checks proc `id` with the types of `args`, the first call.
    fn checkProc(f: *Front, id: u16, args: []const Type) Error!void {
        const p = &f.procs.items[id];
        p.state = .checking;
        var sc: Scope = .{ .proc = id };
        for (p.params, 0..) |name, i| {
            try p.slots.append(f.a, args[i]);
            try sc.locals.put(f.a, name, @intCast(i));
        }
        const saved = .{ f.scope, f.base, f.line };
        f.scope = &sc;
        // On an error, the scope of the caller comes back for the defers
        // of its loops; the line stays at the error.
        errdefer f.scope = saved[0];
        const script = try f.parse(p.text);
        const body = try f.block(script, p.body_line);
        f.procs.items[id].body = body;
        f.procs.items[id].state = .done;
        f.scope, f.base, f.line = saved;
    }

    fn block(f: *Front, script: *interp.Script, base: u32) Error![]Stmt {
        const saved = f.base;
        f.base = base;
        defer f.base = saved;
        var out: std.ArrayList(Stmt) = .empty;
        for (script.cmds) |*cmd| {
            f.line = base + cmd.line - 1;
            if (try f.statement(cmd)) |s| try out.append(f.a, s);
        }
        return out.items;
    }

    /// A body word: a braced script.
    fn bodyOf(f: *Front, w: *const interp.Word, what: []const u8) Error![]Stmt {
        const text = try f.litText(w) orelse return f.fail("the {s} must be in braces", .{what});
        const line = f.base + w.line - 1;
        const script = try f.parse(text);
        return f.block(script, line);
    }

    // ---- Variables ----

    const Ref = union(enum) { local: u16, global: u16, elem: struct { array: u16, index: *Expr } };

    fn findArray(f: *Front, name: []const u8) Error!?u16 {
        const id = f.array_ids.get(name) orelse return null;
        if (f.arrays.items[id].len != null) return f.fail("\"{s}\" is a list: read an element with [lindex ${s} $i]", .{ name, name });
        if (f.scope.proc != 0 and !f.scope.globals.contains(name)) return f.fail("array \"{s}\" is global: add \"global {s}\" at the top of the proc", .{ name, name });
        return id;
    }

    fn refType(f: *Front, r: Ref) Type {
        return switch (r) {
            .local => |s| f.procs.items[f.scope.proc].slots.items[s],
            .global => |g| f.globals.items[g].ty,
            .elem => |e| f.arrays.items[e.array].ty,
        };
    }

    /// A variable to read.
    fn readRef(f: *Front, name: []const u8, index: ?*Expr) Error!Ref {
        if (index) |ix| {
            const id = try f.findArray(name) orelse return f.fail("\"{s}\" is not an array: make it with {s} at the top level", .{ name, f.profile.array_cmd orelse "an array command" });
            return .{ .elem = .{ .array = id, .index = ix } };
        }
        if (f.array_ids.get(name)) |id| {
            if (f.arrays.items[id].len != null) return f.fail("\"{s}\" is a list: use [lindex ${s} $i], [llength ${s}], or foreach x ${s} {{...}}", .{ name, name, name, name });
            return f.fail("\"{s}\" is an array: read an element with ${s}($i)", .{ name, name });
        }
        if (f.scope.proc == 0 or f.scope.globals.contains(name)) {
            if (f.global_ids.get(name)) |g| return .{ .global = g };
        } else if (f.scope.locals.get(name)) |s| return .{ .local = s };
        if (f.scope.proc != 0 and f.global_ids.contains(name) and !f.scope.globals.contains(name))
            return f.fail("variable \"{s}\" is global: add \"global {s}\" at the top of the proc", .{ name, name });
        return f.fail("variable \"{s}\" is read before it is set", .{name});
    }

    /// A variable to write with a value of type `ty`. The first write
    /// makes the variable.
    fn writeRef(f: *Front, name: []const u8, index: ?*Expr, ty: Type) Error!Ref {
        if (index != null) {
            const r = try f.readRef(name, index);
            try f.sameType(name, f.refType(r), ty);
            return r;
        }
        if (f.array_ids.get(name)) |id| {
            if (f.arrays.items[id].len != null) return f.fail("\"{s}\" is a list: add with lappend {s} VALUE, change with lset {s} $i VALUE, or empty it with set {s} {{}}", .{ name, name, name, name });
            return f.fail("\"{s}\" is an array: write an element with set {s}($i) VALUE", .{ name, name });
        }
        if (f.scope.proc == 0 or f.scope.globals.contains(name)) {
            if (f.global_ids.get(name)) |g| {
                try f.sameType(name, f.globals.items[g].ty, ty);
                return .{ .global = g };
            }
            if (f.scope.proc != 0) return f.fail("global \"{s}\" must be set at the top level first", .{name});
            const id: u16 = @intCast(f.globals.items.len);
            try f.globals.append(f.a, .{ .name = name, .ty = ty });
            try f.global_ids.put(f.a, name, id);
            return .{ .global = id };
        }
        if (f.scope.locals.get(name)) |s| {
            try f.sameType(name, f.procs.items[f.scope.proc].slots.items[s], ty);
            return .{ .local = s };
        }
        const p = &f.procs.items[f.scope.proc];
        const s: u16 = @intCast(p.slots.items.len);
        try p.slots.append(f.a, ty);
        try f.scope.locals.put(f.a, name, s);
        return .{ .local = s };
    }

    fn sameType(f: *Front, name: []const u8, have: Type, ty: Type) Error!void {
        if (have != ty) return f.fail("variable \"{s}\" is {s} and gets {s} here: a variable has one type. Use {s}() on the value, or another variable", .{ name, have.name(), ty.name(), have.name() });
    }

    fn refExpr(f: *Front, r: Ref) Error!*Expr {
        const ty = f.refType(r);
        return f.mk(ty, switch (r) {
            .local => |s| .{ .local = s },
            .global => |g| .{ .global = g },
            .elem => |e| .{ .elem = .{ .array = e.array, .index = e.index } },
        });
    }

    fn setStmt(f: *Front, r: Ref, e: *Expr) Stmt.Kind {
        _ = f;
        return switch (r) {
            .local => |s| .{ .set_local = .{ .slot = s, .e = e } },
            .global => |g| .{ .set_global = .{ .id = g, .e = e } },
            .elem => |x| .{ .set_elem = .{ .array = x.array, .index = x.index, .e = e } },
        };
    }

    /// A name word of set or incr: `x` or `a($i)`.
    fn nameWord(f: *Front, w: *const interp.Word) Error!struct { []const u8, ?*Expr } {
        if (try f.litText(w)) |t| {
            if (std.mem.indexOfScalar(u8, t, '(')) |open| {
                if (t[t.len - 1] != ')') return f.fail("bad name \"{s}\"", .{t});
                return .{ t[0..open], try f.indexText(t[open + 1 .. t.len - 1]) };
            }
            return .{ t, null };
        }
        // a($i) parses as the parts "a(", $i, ")".
        if (w.kind == .multi) {
            const ps = w.kind.multi;
            if (ps.len >= 3 and ps[0] == .lit and ps[ps.len - 1] == .lit) {
                const head = ps[0].lit;
                const tail = ps[ps.len - 1].lit;
                if (head.len > 1 and head[head.len - 1] == '(' and std.mem.eql(u8, tail, ")") and ps.len == 3) {
                    return .{ head[0 .. head.len - 1], try f.partValue(ps[1]) };
                }
            }
        }
        return f.fail("the name of a variable must be a plain word, or name($i)", .{});
    }

    fn indexText(f: *Front, t: []const u8) Error!*Expr {
        const n = std.fmt.parseInt(i32, t, 10) catch return f.fail("the index \"{s}\" must be a number, $var, or [expr {{...}}]", .{t});
        return f.mk(.int, .{ .int = n });
    }

    fn indexOf(f: *Front, parts: ?[]const interp.Part) Error!?*Expr {
        const ps = parts orelse return null;
        if (ps.len != 1) return f.fail("the index of an array must be a number, $var, or [expr {{...}}]", .{});
        const e = try f.partValue(ps[0]);
        if (e.ty != .int) return f.fail("the index of an array must be an int", .{});
        return e;
    }

    // ---- Statements ----

    /// The full name of a command: without a leading ::, and with the
    /// namespace of its import.
    fn resolve(f: *Front, raw: []const u8) []const u8 {
        const name = if (std.mem.startsWith(u8, raw, "::")) raw[2..] else raw;
        if (std.mem.indexOf(u8, name, "::") != null) return name;
        return f.imports.get(name) orelse name;
    }

    /// `namespace import ?-force? PATTERN ...`: each command of the
    /// profile that PATTERN names, NS::* or NS::NAME, gets its short name.
    fn importStmt(f: *Front, w: []interp.Word) Error!void {
        if (w.len < 2 or !eql(try f.litText(&w[1]) orelse "", "import")) return f.fail("namespace of the subset has only namespace import ztcl::board::*", .{});
        if (f.scope.proc != 0) return f.fail("namespace import goes at the top level of the script", .{});
        for (w[2..]) |*pw| {
            var pat = try f.litText(pw) orelse return f.fail("the pattern of namespace import must be a plain word", .{});
            if (eql(pat, "-force")) continue;
            if (std.mem.startsWith(u8, pat, "::")) pat = pat[2..];
            const cut = std.mem.lastIndexOf(u8, pat, "::") orelse return f.fail("namespace import needs a namespace: namespace import ztcl::board::*", .{});
            const ns = pat[0..cut];
            const tail = pat[cut + 2 ..];
            var found = false;
            var names: std.ArrayList([]const u8) = .empty;
            for (f.profile.builtins) |b| try names.append(f.a, b.cmd);
            // The array command keeps its full name: a short array is the
            // array of Tcl.
            if (f.profile.claim_cmd) |c| try names.append(f.a, c);
            for (f.profile.objects) |o| try names.append(f.a, o.cmd);
            for (names.items) |full| {
                const t = tailOf(full) orelse continue;
                if (!eql(full[0 .. full.len - t.len - 2], ns)) continue;
                if (!eql(tail, "*") and !eql(tail, t)) continue;
                found = true;
                try f.imports.put(f.a, t, full);
            }
            if (!found) return f.fail("namespace import {s}: the namespace has no such command", .{pat});
        }
    }

    fn statement(f: *Front, cmd: *interp.Cmd) Error!?Stmt {
        const w = cmd.words;
        const name = f.resolve(try f.litText(&w[0]) orelse return f.fail("the name of a command must be a plain word", .{}));
        const line = f.line;
        const S = struct {
            fn s(l: u32, k: Stmt.Kind) ?Stmt {
                return .{ .line = l, .k = k };
            }
        };
        if (eql(name, "proc")) {
            if (f.scope.proc != 0) return f.fail("proc must be at the top level", .{});
            return null;
        }
        if (eql(name, "set")) {
            if (w.len == 2) return S.s(line, .{ .eval = try f.wordValue(&w[1]) });
            if (w.len != 3) return f.fail("set needs a name and a value", .{});
            if (try f.listSet(w)) |k| return S.s(line, k);
            const n = try f.nameWord(&w[1]);
            const e = try f.wordValue(&w[2]);
            const r = try f.writeRef(n[0], n[1], e.ty);
            return S.s(line, f.setStmt(r, e));
        }
        if (eql(name, "incr")) {
            if (w.len != 2 and w.len != 3) return f.fail("incr needs a name and an optional step", .{});
            const n = try f.nameWord(&w[1]);
            const r = try f.readRef(n[0], n[1]);
            if (f.refType(r) != .int) return f.fail("incr needs an int variable; \"{s}\" is a double", .{n[0]});
            const by = if (w.len == 3) try f.wordValue(&w[2]) else try f.mk(.int, .{ .int = 1 });
            if (by.ty != .int) return f.fail("the step of incr must be an int", .{});
            const sum = try f.mk(.int, .{ .bin = .{ .op = .add, .a = try f.refExpr(r), .b = by } });
            return S.s(line, f.setStmt(r, sum));
        }
        if (eql(name, "lappend")) return S.s(line, try f.lappendStmt(w));
        if (eql(name, "lset")) return S.s(line, try f.lsetStmt(w));
        if (eql(name, "foreach")) return S.s(line, try f.foreachStmt(w));
        if (eql(name, "namespace")) {
            try f.importStmt(w);
            return null;
        }
        if (eql(name, "if")) return S.s(line, try f.ifStmt(w));
        if (eql(name, "switch")) return S.s(line, try f.switchStmt(w));
        if (eql(name, "while")) {
            if (w.len != 3) return f.fail("while needs a condition and a body", .{});
            const cond = try f.condWord(&w[1]);
            f.scope.loops += 1;
            defer f.scope.loops -= 1;
            return S.s(line, .{ .loop = .{ .cond = cond, .body = try f.bodyOf(&w[2], "body of while"), .step = &.{} } });
        }
        if (eql(name, "for")) {
            if (w.len != 5) return f.fail("for needs a start, a condition, a step, and a body", .{});
            const init = try f.bodyOf(&w[1], "start of for");
            const cond = try f.condWord(&w[2]);
            const step = try f.bodyOf(&w[3], "step of for");
            f.scope.loops += 1;
            const body = try f.bodyOf(&w[4], "body of for");
            f.scope.loops -= 1;
            // The start runs once before the loop: an if with one arm that
            // is always true holds both.
            const all = try f.a.alloc(Stmt, init.len + 1);
            @memcpy(all[0..init.len], init);
            all[init.len] = .{ .line = line, .k = .{ .loop = .{ .cond = cond, .body = body, .step = step, .trip = tripOf(init, cond, step) } } };
            const always = try f.mk(.int, .{ .int = 1 });
            const arms = try f.a.alloc(Arm, 1);
            arms[0] = .{ .cond = always, .body = all };
            return S.s(line, .{ .@"if" = .{ .arms = arms, .els = &.{} } });
        }
        if (eql(name, "break") or eql(name, "continue")) {
            if (w.len != 1) return f.fail("{s} has no arguments", .{name});
            if (f.scope.loops == 0) return f.fail("{s} must be in a loop of this proc", .{name});
            return S.s(line, if (name[0] == 'b') .brk else .cont);
        }
        if (eql(name, "return")) return S.s(line, try f.returnStmt(w));
        if (eql(name, "global")) {
            if (f.scope.proc == 0) return null;
            for (w[1..]) |*gw| {
                const g = try f.litText(gw) orelse return f.fail("the name of a global must be a plain word", .{});
                if (f.scope.locals.contains(g)) return f.fail("\"{s}\" is a local of the proc: put global before the first set", .{g});
                try f.scope.globals.put(f.a, g, {});
            }
            return null;
        }
        if (eql(name, "puts")) return S.s(line, try f.putsStmt(w));
        if (f.profile.text_cmd) |tc| if (eql(name, tc) and w.len >= 2 and eql(try f.litText(&w[1]) orelse "", "text")) {
            return S.s(line, try f.textStmt(w));
        };
        if (eql(name, "expr")) return S.s(line, .{ .eval = try f.exprWords(w) });
        if (f.profile.array_cmd) |ac| if (eql(name, ac)) {
            try f.arrayCmd(w);
            return null;
        };
        if (f.profile.claim_cmd) |cc| if (eql(name, cc)) {
            if (f.scope.proc != 0) return f.fail("{s} goes at the top level of the script", .{cc});
            if (w.len != 2) return f.fail("wrong # args: should be \"{s} GROUP\"", .{cc});
            const g = try f.litText(&w[1]) orelse return f.fail("the group of {s} must be a plain word", .{cc});
            try f.claims.append(f.a, .{ .name = g, .line = line });
            return null;
        };
        for (f.profile.objects, 0..) |o, k| if (eql(name, o.cmd)) {
            try f.objectStmt(@intCast(k), o, w, line);
            return null;
        };
        return S.s(line, .{ .eval = try f.command(w, false) });
    }

    /// `KIND NAME ?-option value ...?` at the top level: the command NAME.
    fn objectStmt(f: *Front, kind: u16, o: ObjectKind, w: []interp.Word, line: u32) Error!void {
        if (f.scope.proc != 0) return f.fail("{s} goes at the top level of the script, as the compiler must know each command before the run", .{o.cmd});
        if (w.len < 2 or w.len % 2 != 0) return f.fail("usage: {s}", .{o.usage});
        const name = try f.litText(&w[1]) orelse return f.fail("the name of a {s} must be a plain word", .{o.cmd});
        if (name.len == 0 or std.mem.indexOf(u8, name, "::") != null) return f.fail("the name of a {s} is a plain word with no ::", .{o.cmd});
        if (f.object_ids.contains(name) or f.proc_ids.contains(name)) return f.fail("the command \"{s}\" exists", .{name});
        var opts: std.ArrayList(Option) = .empty;
        var i: usize = 2;
        while (i < w.len) : (i += 2) {
            const key = try f.litText(&w[i]) orelse return f.fail("an option of {s} must be a plain word", .{o.cmd});
            for (o.options) |known| {
                if (eql(known, key)) break;
            } else return f.fail("bad option \"{s}\": must be {s}", .{ key, try std.mem.join(f.a, ", ", o.options) });
            const v = try f.litText(&w[i + 1]) orelse return f.fail("the value of {s} must be known before the run: a number or a word, not a variable", .{key});
            try opts.append(f.a, .{ .key = key, .value = v });
        }
        try f.object_ids.put(f.a, name, @intCast(f.objects.items.len));
        try f.objects.append(f.a, .{ .kind = kind, .name = name, .options = opts.items, .line = line });
    }

    fn ifStmt(f: *Front, w: []interp.Word) Error!Stmt.Kind {
        var arms: std.ArrayList(Arm) = .empty;
        var els: []Stmt = &.{};
        var i: usize = 1;
        while (true) {
            if (i >= w.len) return f.fail("if needs a condition and a body", .{});
            const cond = try f.condWord(&w[i]);
            i += 1;
            if (i < w.len and eql(try f.litText(&w[i]) orelse "", "then")) i += 1;
            if (i >= w.len) return f.fail("if needs a body after the condition", .{});
            try arms.append(f.a, .{ .cond = cond, .body = try f.bodyOf(&w[i], "body of if") });
            i += 1;
            if (i >= w.len) break;
            const kw = try f.litText(&w[i]) orelse "";
            if (eql(kw, "elseif")) {
                i += 1;
                continue;
            }
            if (eql(kw, "else")) i += 1;
            if (i != w.len - 1) return f.fail("if has extra words", .{});
            els = try f.bodyOf(&w[i], "body of else");
            break;
        }
        return .{ .@"if" = .{ .arms = arms.items, .els = els } };
    }

    /// `switch ?-exact? ?--? SUBJECT {PATTERN BODY ...}` becomes a chain
    /// of `if`. A pattern is an int, or one character when the subject
    /// is `[format %c X]`, and `default` comes last. A body of `-` falls
    /// through to the next body, as in Tcl.
    fn switchStmt(f: *Front, w: []interp.Word) Error!Stmt.Kind {
        var i: usize = 1;
        while (i < w.len) : (i += 1) {
            const o = try f.litText(&w[i]) orelse break;
            if (eql(o, "--")) {
                i += 1;
                break;
            }
            if (eql(o, "-exact")) continue;
            if (o.len > 0 and o[0] == '-') return f.fail("switch {s} is not in the subset: the patterns are exact", .{o});
            break;
        }
        if (w.len != i + 2) return f.fail("switch of the subset takes one list of patterns and bodies: switch $x {{1 {{...}} default {{...}}}}", .{});
        // The subject, and the character mode of [format %c X].
        var chars = false;
        const subject = blk: {
            if (w[i].kind == .single) if (w[i].kind.single == .script) {
                const sc = w[i].kind.single.script;
                if (sc.cmds.len == 1 and sc.cmds[0].words.len == 3) {
                    const cw = sc.cmds[0].words;
                    if (eql(try f.litText(&cw[0]) orelse "", "format") and eql(try f.litText(&cw[1]) orelse "", "%c")) {
                        chars = true;
                        break :blk try f.wordValue(&cw[2]);
                    }
                }
            };
            break :blk try f.wordValue(&w[i]);
        };
        if (subject.ty != .int) return f.fail("the subject of switch must be an int", .{});
        // A local holds the subject, so that it runs once.
        const tmp = try std.fmt.allocPrint(f.a, "switch#{d}", .{f.line});
        const r = try f.writeRef(tmp, null, .int);
        var pre: std.ArrayList(Stmt) = .empty;
        try pre.append(f.a, .{ .line = f.line, .k = f.setStmt(r, subject) });

        const lw = &w[i + 1];
        const text = try f.litText(lw) orelse return f.fail("the patterns of switch must be in braces", .{});
        const line0 = f.base + lw.line - 1;
        var arms: std.ArrayList(Arm) = .empty;
        var els: []Stmt = &.{};
        var conds: std.ArrayList(*Expr) = .empty;
        var at: usize = 0;
        var has_default = false;
        while (true) {
            const pe = (value_mod.nextElement(text, at, null) catch return f.fail("the patterns of switch are not a list", .{})) orelse break;
            const be = (value_mod.nextElement(text, pe.next, null) catch return f.fail("the patterns of switch are not a list", .{})) orelse return f.fail("switch: the pattern \"{s}\" has no body", .{text[pe.start..pe.end]});
            at = be.next;
            f.line = line0 + @as(u32, @intCast(std.mem.count(u8, text[0..pe.start], "\n")));
            if (has_default) return f.fail("switch: default must be the last pattern", .{});
            const pat = text[pe.start..pe.end];
            const body = text[be.start..be.end];
            if (eql(pat, "default")) {
                has_default = true;
            } else {
                const n: i64 = if (chars) cblk: {
                    const len = std.unicode.utf8ByteSequenceLength(if (pat.len > 0) pat[0] else 0) catch 0;
                    if (pat.len == 0 or len != pat.len) return f.fail("switch: the subject is [format %c ...], so each pattern is one character, not \"{s}\"", .{pat});
                    break :cblk std.unicode.utf8Decode(pat) catch return f.fail("switch: \"{s}\" is not a character", .{pat});
                } else iblk: {
                    // switch compares text, so only the plain form of an
                    // int matches an int: 16, not 0x10 or 016.
                    const v = std.fmt.parseInt(i32, pat, 0) catch return f.fail("switch: the pattern \"{s}\" is not an int. For a character, switch on [format %c $code]", .{pat});
                    var buf: [16]u8 = undefined;
                    if (!eql(std.fmt.bufPrint(&buf, "{d}", .{v}) catch "", pat)) return f.fail("switch compares text: the pattern \"{s}\" matches no int. Write it as {d}", .{ pat, v });
                    break :iblk v;
                };
                try conds.append(f.a, try f.mk(.int, .{ .bin = .{ .op = .eq, .a = try f.refExpr(r), .b = try f.mk(.int, .{ .int = @intCast(n) }) } }));
            }
            if (eql(body, "-")) {
                if (has_default) return f.fail("switch: the body of default cannot be -", .{});
                continue;
            }
            const bline = line0 + @as(u32, @intCast(std.mem.count(u8, text[0..be.start], "\n")));
            const stmts = try f.block(try f.parse(body), bline);
            if (has_default) {
                els = stmts;
                break;
            }
            var cond = conds.items[0];
            for (conds.items[1..]) |c| cond = try f.mk(.int, .{ .bin = .{ .op = .lor, .a = cond, .b = c } });
            conds.clearRetainingCapacity();
            try arms.append(f.a, .{ .cond = cond, .body = stmts });
        }
        if (conds.items.len != 0) return f.fail("switch: the last pattern has the body -", .{});
        if (arms.items.len == 0)
            try pre.appendSlice(f.a, els)
        else
            try pre.append(f.a, .{ .line = f.line, .k = .{ .@"if" = .{ .arms = arms.items, .els = els } } });
        const arm = try f.a.alloc(Arm, 1);
        arm[0] = .{ .cond = try f.mk(.int, .{ .int = 1 }), .body = pre.items };
        return .{ .@"if" = .{ .arms = arm, .els = &.{} } };
    }

    // ---- Lists ----

    /// The list NAME. `create`: make it when it does not exist. A list is
    /// global, so that the compiler can bound its size.
    fn listId(f: *Front, name: []const u8, create: bool) Error!u16 {
        if (f.array_ids.get(name)) |id| {
            if (f.arrays.items[id].len == null) return f.fail("\"{s}\" is an array, not a list", .{name});
            if (f.scope.proc != 0 and !f.scope.globals.contains(name)) return f.fail("list \"{s}\" is global: add \"global {s}\" at the top of the proc", .{ name, name });
            return id;
        }
        if (!create) return f.fail("\"{s}\" is not a list: make it with set {s} {{}} or lappend {s} VALUE", .{ name, name, name });
        if (f.scope.proc != 0 and !f.scope.globals.contains(name)) return f.fail("a list of the subset is global, so that the compiler can bound its size: add \"global {s}\" at the top of the proc", .{name});
        if (f.global_ids.contains(name) or f.scope.locals.contains(name)) return f.fail("\"{s}\" holds a number, not a list", .{name});
        return f.hiddenList(name);
    }

    /// A new list, global in each scope.
    fn hiddenList(f: *Front, name: []const u8) Error!u16 {
        const len: u16 = @intCast(f.globals.items.len);
        try f.globals.append(f.a, .{ .name = try std.fmt.allocPrint(f.a, "{s}#len", .{name}), .ty = .int });
        const id: u16 = @intCast(f.arrays.items.len);
        try f.arrays.append(f.a, .{ .name = name, .ty = .int, .size = 0, .len = len, .line = f.line });
        try f.array_ids.put(f.a, name, id);
        return id;
    }

    /// The values of a word `[list A B ...]`, or null.
    fn listOfWord(f: *Front, w: *const interp.Word) Error!?[]*Expr {
        if (w.kind != .single or w.kind.single != .script) return null;
        const sc = w.kind.single.script;
        if (sc.cmds.len != 1 or !eql(try f.litText(&sc.cmds[0].words[0]) orelse "", "list")) return null;
        const words = sc.cmds[0].words[1..];
        const out = try f.a.alloc(*Expr, words.len);
        for (words, 0..) |*ew, i| out[i] = try f.wordValue(ew);
        return out;
    }

    /// A word `$name` that names a list.
    fn listWord(f: *Front, w: *const interp.Word) Error!u16 {
        if (w.kind == .single and w.kind.single == .variable) {
            const r = w.kind.single.variable;
            if (r.index() == null) return f.listId(r.name, false);
        }
        return f.fail("the subset reads a list from its variable: $name", .{});
    }

    /// An index of a list: an int, `end`, or `end-N`.
    fn listIndex(f: *Front, id: u16, w: *const interp.Word) Error!*Expr {
        if (try f.litText(w)) |t| if (std.mem.startsWith(u8, t, "end")) {
            var back: i32 = 0;
            if (t.len > 3) {
                if (t[3] != '-') return f.fail("the index \"{s}\" is not end or end-N", .{t});
                back = std.fmt.parseInt(i32, t[4..], 10) catch return f.fail("the index \"{s}\" is not end or end-N", .{t});
            }
            const len = try f.mk(.int, .{ .global = f.arrays.items[id].len.? });
            return f.mk(.int, .{ .bin = .{ .op = .sub, .a = len, .b = try f.mk(.int, .{ .int = back + 1 }) } });
        };
        const e = try f.wordValue(w);
        if (e.ty != .int) return f.fail("the index of a list must be an int", .{});
        return e;
    }

    fn elemValue(f: *Front, id: u16, e: *Expr) Error!*Expr {
        const ty = f.arrays.items[id].ty;
        if (e.ty == ty) return e;
        if (ty == .double) return f.toDouble(e);
        return f.fail("the list \"{s}\" holds ints, and this value is a double", .{f.arrays.items[id].name});
    }

    fn block1(f: *Front, body: []Stmt) Error!Stmt.Kind {
        const arms = try f.a.alloc(Arm, 1);
        arms[0] = .{ .cond = try f.mk(.int, .{ .int = 1 }), .body = body };
        return .{ .@"if" = .{ .arms = arms, .els = &.{} } };
    }

    /// `set l {}`, `set l {1 2 3}`, and `set l [list A B]`: the list
    /// empties, then takes the elements. Null when the value is not a
    /// list.
    fn listSet(f: *Front, w: []interp.Word) Error!?Stmt.Kind {
        const name = try f.litText(&w[1]) orelse return null;
        const is_list = if (f.array_ids.get(name)) |id| f.arrays.items[id].len != null else false;
        var elems: std.ArrayList(*Expr) = .empty;
        if (w[2].kind == .single and w[2].kind.single == .script) {
            const sc = w[2].kind.single.script;
            if (sc.cmds.len != 1 or !eql(try f.litText(&sc.cmds[0].words[0]) orelse "", "list")) {
                if (is_list) return f.fail("\"{s}\" is a list: set it to a list, such as [list 1 2]", .{name});
                return null;
            }
            for (sc.cmds[0].words[1..]) |*ew| try elems.append(f.a, try f.wordValue(ew));
        } else if (try f.litText(&w[2])) |t| {
            const items = value_mod.parseList(f.a, t) catch return null;
            if (items.len == 1 and !is_list) return null;
            for (items) |v| try elems.append(f.a, try f.number(v));
        } else {
            if (is_list) return f.fail("the subset does not copy a list: lappend each element with foreach", .{});
            return null;
        }
        const id = try f.listId(name, true);
        var body: std.ArrayList(Stmt) = .empty;
        const zero = try f.mk(.int, .{ .int = 0 });
        try body.append(f.a, .{ .line = f.line, .k = .{ .set_global = .{ .id = f.arrays.items[id].len.?, .e = zero } } });
        for (elems.items) |e| try body.append(f.a, .{ .line = f.line, .k = .{ .append = .{ .array = id, .e = try f.elemValue(id, e) } } });
        return try f.block1(body.items);
    }

    fn lappendStmt(f: *Front, w: []interp.Word) Error!Stmt.Kind {
        if (w.len < 2) return f.fail("wrong # args: should be \"lappend varName ?value ...?\"", .{});
        const name = try f.litText(&w[1]) orelse return f.fail("the name of a list must be a plain word", .{});
        const id = try f.listId(name, true);
        var body: std.ArrayList(Stmt) = .empty;
        for (w[2..]) |*ew| {
            const e = try f.elemValue(id, try f.wordValue(ew));
            try body.append(f.a, .{ .line = f.line, .k = .{ .append = .{ .array = id, .e = e } } });
        }
        return f.block1(body.items);
    }

    fn lsetStmt(f: *Front, w: []interp.Word) Error!Stmt.Kind {
        if (w.len != 4) return f.fail("lset of the subset takes a list, one index, and a value: lset l $i VALUE", .{});
        const name = try f.litText(&w[1]) orelse return f.fail("the name of a list must be a plain word", .{});
        const id = try f.listId(name, false);
        const index = try f.listIndex(id, &w[2]);
        const e = try f.elemValue(id, try f.wordValue(&w[3]));
        return .{ .set_elem = .{ .array = id, .index = index, .e = e } };
    }

    /// `foreach x $l BODY`: a loop over the indexes of the list.
    fn foreachStmt(f: *Front, w: []interp.Word) Error!Stmt.Kind {
        if (w.len != 4) return f.fail("foreach of the subset takes one variable and one list: foreach x $l {{...}}", .{});
        const vname = try f.litText(&w[1]) orelse return f.fail("the variable of foreach must be a plain word", .{});
        const line = f.line;
        // A literal list, such as {1 2 3}, goes into a hidden list first.
        var fill: []Stmt = &.{};
        const id = if (try f.listOfWord(&w[2])) |elems| blk: {
            const hid = try f.hiddenList(try std.fmt.allocPrint(f.a, "foreach#list#{d}", .{line}));
            fill = try f.a.alloc(Stmt, elems.len + 1);
            fill[0] = .{ .line = line, .k = .{ .set_global = .{ .id = f.arrays.items[hid].len.?, .e = try f.mk(.int, .{ .int = 0 }) } } };
            for (elems, 1..) |e, i| fill[i] = .{ .line = line, .k = .{ .append = .{ .array = hid, .e = try f.elemValue(hid, e) } } };
            break :blk hid;
        } else if (try f.litText(&w[2])) |t| blk: {
            const items = value_mod.parseList(f.a, t) catch return f.fail("the list of foreach is not a list", .{});
            const hid = try f.hiddenList(try std.fmt.allocPrint(f.a, "foreach#list#{d}", .{line}));
            fill = try f.a.alloc(Stmt, items.len + 1);
            fill[0] = .{ .line = line, .k = .{ .set_global = .{ .id = f.arrays.items[hid].len.?, .e = try f.mk(.int, .{ .int = 0 }) } } };
            for (items, 1..) |v, i| fill[i] = .{ .line = line, .k = .{ .append = .{ .array = hid, .e = try f.elemValue(hid, try f.number(v)) } } };
            break :blk hid;
        } else try f.listWord(&w[2]);
        const ar = f.arrays.items[id];
        const idx = try f.writeRef(try std.fmt.allocPrint(f.a, "foreach#{d}", .{line}), null, .int);
        const x = try f.writeRef(vname, null, ar.ty);
        f.scope.loops += 1;
        const inner = try f.bodyOf(&w[3], "body of foreach");
        f.scope.loops -= 1;
        f.line = line;
        const body = try f.a.alloc(Stmt, inner.len + 1);
        const get = try f.mk(ar.ty, .{ .elem = .{ .array = id, .index = try f.refExpr(idx) } });
        body[0] = .{ .line = line, .k = f.setStmt(x, get) };
        @memcpy(body[1..], inner);
        const step1 = try f.mk(.int, .{ .int = 1 });
        const step = try f.a.alloc(Stmt, 1);
        step[0] = .{ .line = line, .k = f.setStmt(idx, try f.mk(.int, .{ .bin = .{ .op = .add, .a = try f.refExpr(idx), .b = step1 } })) };
        const len = try f.mk(.int, .{ .global = ar.len.? });
        const cond = try f.mk(.int, .{ .bin = .{ .op = .lt, .a = try f.refExpr(idx), .b = len } });
        const all = try f.a.alloc(Stmt, fill.len + 2);
        @memcpy(all[0..fill.len], fill);
        all[fill.len] = .{ .line = line, .k = f.setStmt(idx, try f.mk(.int, .{ .int = 0 })) };
        all[fill.len + 1] = .{ .line = line, .k = .{ .loop = .{ .cond = cond, .body = body, .step = step, .over = id } } };
        return f.block1(all);
    }

    fn returnStmt(f: *Front, w: []interp.Word) Error!Stmt.Kind {
        if (f.scope.proc == 0) return f.fail("return at the top level is not in the subset: the program ends at the end of the script", .{});
        if (w.len > 2) return f.fail("return in the subset has one value and no options", .{});
        const p = &f.procs.items[f.scope.proc];
        if (w.len == 1) {
            if (p.ret != null) return f.fail("proc \"{s}\" returns a value on another path: return a value here too", .{p.name});
            return .{ .ret = null };
        }
        const e = try f.wordValue(&w[1]);
        if (p.ret) |t| if (t != e.ty) return f.fail("proc \"{s}\" returns {s} on another path and {s} here", .{ p.name, t.name(), e.ty.name() });
        p.ret = e.ty;
        return .{ .ret = e };
    }

    fn putsStmt(f: *Front, w: []interp.Word) Error!Stmt.Kind {
        var i: usize = 1;
        var newline = true;
        if (i < w.len and eql(try f.litText(&w[i]) orelse "", "-nonewline")) {
            newline = false;
            i += 1;
        }
        var chan: u8 = 0;
        if (w.len - i == 2) {
            const ch = try f.litText(&w[i]) orelse "";
            if (!eql(ch, "stdout")) {
                for (f.profile.channels, 0..) |c, n| if (eql(c, ch)) {
                    chan = @intCast(n + 1);
                };
                if (chan == 0) {
                    if (f.profile.channels.len == 0) return f.fail("puts writes to the serial port: leave out the channel, or use stdout", .{});
                    return f.fail("puts writes to stdout, the serial port, or to {s}: \"{s}\" is not a channel", .{ f.profile.channels[0], ch });
                }
                if (f.channel_lines[chan - 1] == 0) f.channel_lines[chan - 1] = f.line;
            }
            i += 1;
        }
        if (w.len - i != 1) return f.fail("puts needs one word", .{});
        var parts: std.ArrayList(Part) = .empty;
        const word = &w[i];
        switch (word.kind) {
            .lit => |v| try parts.append(f.a, .{ .text = try f.it.str(v) }),
            .single => |p| try f.putsPart(&parts, p),
            .multi => |ps| for (ps) |p| try f.putsPart(&parts, p),
        }
        return .{ .puts = .{ .parts = parts.items, .newline = newline, .chan = chan } };
    }

    /// `CMD text X Y STRING ?-font small|big?`: a puts of STRING to the
    /// graphics, at X, Y.
    fn textStmt(f: *Front, w: []interp.Word) Error!Stmt.Kind {
        const usage = "usage: {s} text X Y STRING ?-font small|big?";
        const tc = f.profile.text_cmd.?;
        if (w.len != 5 and w.len != 7) return f.fail(usage, .{tc});
        var scale: i32 = 1;
        if (w.len == 7) {
            if (!eql(try f.litText(&w[5]) orelse "", "-font")) return f.fail(usage, .{tc});
            const font = try f.litText(&w[6]) orelse return f.fail("the font of {s} text is a plain word: small or big", .{tc});
            scale = if (eql(font, "small")) 1 else if (eql(font, "big")) 2 else return f.fail("no font \"{s}\": the fonts are small and big", .{font});
        }
        const at = try f.a.alloc(*Expr, 3);
        at[0] = try f.wordValue(&w[2]);
        at[1] = try f.wordValue(&w[3]);
        at[2] = try f.mk(.int, .{ .int = scale });
        for (at[0..2]) |x| if (x.ty != .int) return f.fail("the place of {s} text is an int", .{tc});
        if (f.builtin_lines[f.profile.text_mark] == 0) f.builtin_lines[f.profile.text_mark] = f.line;
        var parts: std.ArrayList(Part) = .empty;
        switch (w[4].kind) {
            .lit => |v| try parts.append(f.a, .{ .text = try f.it.str(v) }),
            .single => |p| try f.putsPart(&parts, p),
            .multi => |ps| for (ps) |p| try f.putsPart(&parts, p),
        }
        return .{ .puts = .{ .parts = parts.items, .newline = false, .at = at } };
    }

    fn putsPart(f: *Front, parts: *std.ArrayList(Part), p: interp.Part) Error!void {
        switch (p) {
            .lit => |s| try parts.append(f.a, .{ .text = s }),
            else => {
                const e = try f.partValue(p);
                if (e.ty == .double and !f.profile.puts_double) return f.fail("puts of a double is not in the subset of {s} yet: write [expr {{int($x * 1000)}}] to print it as an int", .{f.profile.name});
                try parts.append(f.a, .{ .value = e });
            },
        }
    }

    fn arrayCmd(f: *Front, w: []interp.Word) Error!void {
        const ac = f.profile.array_cmd.?;
        if (f.scope.proc != 0) return f.fail("{s} must be at the top level", .{ac});
        const types = if (f.profile.byte_arrays) "int|double|byte" else "int|double";
        if (w.len != 3 and w.len != 4) return f.fail("usage: {s} name size ?{s}?", .{ ac, types });
        const name = try f.litText(&w[1]) orelse return f.fail("the name of an array must be a plain word", .{});
        if (f.array_ids.contains(name) or f.global_ids.contains(name)) return f.fail("\"{s}\" is already a variable", .{name});
        const st = try f.litText(&w[2]) orelse return f.fail("the size of an array must be a number", .{});
        const size = std.fmt.parseInt(u32, st, 10) catch return f.fail("the size of an array must be a number", .{});
        if (size == 0 or size > 65535) return f.fail("the size of an array must be 1 to 65535", .{});
        var ty: Type = .int;
        var byte = false;
        if (w.len == 4) {
            const t = try f.litText(&w[3]) orelse "";
            if (eql(t, "double")) {
                if (!f.profile.doubles) return f.fail("{s} has no doubles", .{f.profile.name});
                ty = .double;
            } else if (eql(t, "byte") and f.profile.byte_arrays) {
                byte = true;
            } else if (!eql(t, "int")) return f.fail("the type of an array is {s}", .{types});
        }
        try f.array_ids.put(f.a, name, @intCast(f.arrays.items.len));
        try f.arrays.append(f.a, .{ .name = name, .ty = ty, .size = size, .line = f.line, .byte = byte });
    }

    // ---- Values ----

    fn condWord(f: *Front, w: *const interp.Word) Error!*Expr {
        const text = try f.litText(w) orelse return f.fail("a condition must be in braces: {{$i < 10}}", .{});
        return f.exprText(text);
    }

    fn exprWords(f: *Front, w: []interp.Word) Error!*Expr {
        if (w.len != 2) return f.fail("expr needs one braced expression: expr {{...}}", .{});
        const text = try f.litText(&w[1]) orelse return f.fail("put braces around the expression: expr {{...}}", .{});
        return f.exprText(text);
    }

    fn exprText(f: *Front, text: []const u8) Error!*Expr {
        const node = expr.compile(f.it, text) catch |e| {
            if (e != error.TclError) return error.OutOfMemory;
            return f.fail("{s}", .{try f.it.str(f.it.result)});
        };
        return f.lower(node);
    }

    /// The value of a word: a number, $var, $a($i), or [command].
    fn wordValue(f: *Front, w: *const interp.Word) Error!*Expr {
        if (w.expand) return f.fail("{{*}} is not in the subset", .{});
        return switch (w.kind) {
            .lit => |v| f.number(v),
            .single => |p| f.partValue(p),
            .multi => f.fail("a word that joins text and values is allowed only in puts", .{}),
        };
    }

    fn partValue(f: *Front, p: interp.Part) Error!*Expr {
        return switch (p) {
            .lit => |s| f.number(.{ .str = s }),
            .variable => |r| f.refExpr(try f.readRef(r.name, try f.indexOf(r.index()))),
            .script => |s| f.subst(s),
        };
    }

    fn number(f: *Front, v: Value) Error!*Expr {
        const n = v.asNumber() orelse {
            const s = try f.it.str(v);
            if (eql(s, "true") or eql(s, "yes") or eql(s, "on")) return f.mk(.int, .{ .int = 1 });
            if (eql(s, "false") or eql(s, "no") or eql(s, "off")) return f.mk(.int, .{ .int = 0 });
            return f.fail("\"{s}\" is not a number: text exists only in puts", .{s});
        };
        return switch (n) {
            .int => |i| {
                if (i < std.math.minInt(i32) or i > std.math.maxInt(i32)) return f.fail("{d} does not fit in an int of {s}, 32 bits", .{ i, f.profile.name });
                return f.mk(.int, .{ .int = @intCast(i) });
            },
            .double => |d| {
                if (!f.profile.doubles) return f.fail("{s} has no doubles", .{f.profile.name});
                return f.mk(.double, .{ .dbl = d });
            },
            else => f.fail("\"{s}\" does not fit in an int of {s}, 32 bits", .{ try f.it.str(v), f.profile.name }),
        };
    }

    fn subst(f: *Front, s: *interp.Script) Error!*Expr {
        if (s.cmds.len != 1) return f.fail("a substitution holds one command", .{});
        const w = s.cmds[0].words;
        const name = try f.litText(&w[0]) orelse return f.fail("the name of a command must be a plain word", .{});
        if (eql(name, "expr")) return f.exprWords(w);
        if (eql(name, "set") and w.len == 2) return f.wordValue(&w[1]);
        return f.command(w, true);
    }

    /// A call of a builtin or of a proc. `value`: the result is used.
    fn command(f: *Front, w: []interp.Word, value: bool) Error!*Expr {
        const name = f.resolve((try f.litText(&w[0])) orelse return f.fail("the name of a command must be a plain word", .{}));
        if (eql(name, "llength")) {
            if (w.len != 2) return f.fail("wrong # args: should be \"llength $list\"", .{});
            const id = try f.listWord(&w[1]);
            return f.mk(.int, .{ .global = f.arrays.items[id].len.? });
        }
        if (eql(name, "lindex")) {
            if (w.len != 3) return f.fail("lindex of the subset takes a list and one index: lindex $l $i", .{});
            const id = try f.listWord(&w[1]);
            return f.mk(f.arrays.items[id].ty, .{ .elem = .{ .array = id, .index = try f.listIndex(id, &w[2]) } });
        }
        // `scan C %c` with a literal character is the code of the
        // character, an int known at compile time, as in Tcl.
        if (eql(name, "scan") and w.len == 3) {
            const fmt = try f.litText(&w[2]) orelse "";
            if (eql(fmt, "%c")) {
                const t = try f.litText(&w[1]) orelse return f.fail("scan of the subset takes a literal character: scan h %c", .{});
                const n = std.unicode.utf8ByteSequenceLength(if (t.len > 0) t[0] else 0) catch 0;
                if (t.len == 0 or n != t.len) return f.fail("scan of the subset takes one literal character: scan h %c", .{});
                const cp = std.unicode.utf8Decode(t) catch return f.fail("scan: \"{s}\" is not a character", .{t});
                return f.mk(.int, .{ .int = @intCast(cp) });
            }
        }
        // An object: the builtins of its kind, by the subcommand.
        if (f.object_ids.get(name)) |oid| {
            const obj = f.objects.items[oid];
            const kind = f.profile.objects[obj.kind];
            const sub = if (w.len >= 2) try f.litText(&w[1]) orelse "" else "";
            var forms: std.ArrayList(u8) = .empty;
            for (f.profile.builtins, 0..) |b, id| {
                if (!eql(b.cmd, kind.methods)) continue;
                if (eql(b.sub.?, sub)) return f.builtinOf(@intCast(id), b, w[2..], value, oid);
                try forms.appendSlice(f.a, "\n  ");
                try forms.appendSlice(f.a, name);
                try forms.appendSlice(f.a, b.usage[kind.methods.len..]);
            }
            return f.fail("no such form of {s}. The forms are:{s}", .{ name, forms.items });
        }
        // The forms of the library, by the command, the subcommand, and a
        // flag at the end.
        if (w.len >= 2) {
            const sub = try f.litText(&w[1]) orelse "";
            var known: ?LibForm = null;
            for (f.profile.forms) |form| {
                if (!eql(form.cmd, name) or !eql(form.sub, sub)) continue;
                known = form;
                const args = w[2..];
                const fits = if (form.flag) |fl|
                    args.len == form.nargs + 1 and eql(try f.litText(&args[args.len - 1]) orelse "", fl)
                else
                    args.len == form.nargs;
                if (!fits) continue;
                try f.loadLibrary();
                const id = f.proc_ids.get(form.proc).?;
                return f.procCall(id, form.proc, args[0..form.nargs], value);
            }
            if (known) |form| return f.fail("usage: {s}", .{form.usage});
        }
        // The builtins of the profile, by the command and the subcommand.
        var has_cmd = false;
        for (f.profile.builtins, 0..) |b, id| {
            if (!eql(b.cmd, name)) continue;
            has_cmd = true;
            var first: usize = 1;
            if (b.sub) |sub| {
                if (w.len < 2 or !eql(try f.litText(&w[1]) orelse "", sub)) continue;
                first = 2;
            }
            if (!try f.namesMatch(b, w[first..])) continue;
            return f.builtin(@intCast(id), b, w[first..], value);
        }
        if (has_cmd) {
            var list: std.ArrayList(u8) = .empty;
            for (f.profile.builtins) |b| if (eql(b.cmd, name)) {
                try list.appendSlice(f.a, "\n  ");
                try list.appendSlice(f.a, b.usage);
            };
            return f.fail("no such form of {s}. The forms are:{s}", .{ name, list.items });
        }
        const id = f.proc_ids.get(name) orelse return f.notAllowed(name);
        if (id == 0) return f.notAllowed(name);
        return f.procCall(id, name, w[1..], value);
    }

    /// The procs of the library of the profile, once.
    fn loadLibrary(f: *Front) Error!void {
        if (f.library_loaded) return;
        f.library_loaded = true;
        const saved = .{ f.base, f.line };
        defer f.base, f.line = saved;
        f.base = 1;
        const script = try f.parse(f.profile.library);
        for (script.cmds) |*cmd| {
            f.line = cmd.line;
            const n = try f.litText(&cmd.words[0]) orelse continue;
            if (eql(n, "proc")) try f.defineProc(cmd);
        }
    }

    /// A call of proc `id` with the words `w` as its arguments.
    fn procCall(f: *Front, id: u16, name: []const u8, w: []interp.Word, value: bool) Error!*Expr {
        const p = &f.procs.items[id];
        if (w.len != p.nargs) return f.fail("proc \"{s}\" takes {d} arguments and gets {d}", .{ name, p.nargs, w.len });
        var args = try f.a.alloc(*Expr, w.len);
        var types = try f.a.alloc(Type, w.len);
        for (w, 0..) |*aw, i| {
            args[i] = try f.wordValue(aw);
            types[i] = args[i].ty;
        }
        switch (p.state) {
            .unused => try f.checkProc(id, types),
            .checking, .done => for (types, 0..) |t, i| {
                const want = f.procs.items[id].slots.items[i];
                if (t != want) return f.fail("argument \"{s}\" of proc \"{s}\" is {s} at its first call and {s} here. Use {s}() on the value", .{ p.params[i], name, want.name(), t.name(), want.name() });
            },
        }
        const q = &f.procs.items[id];
        if (value and q.ret == null) {
            if (q.state == .checking) return f.fail("proc \"{s}\" calls itself before its first return: put a return of a value before the call", .{name});
            return f.fail("proc \"{s}\" returns no value", .{name});
        }
        return f.mk(q.ret orelse .int, .{ .call = .{ .proc = id, .args = args } });
    }

    /// False when an argument of kind `name` is not a name.
    fn namesMatch(f: *Front, b: Builtin, w: []interp.Word) Error!bool {
        if (b.args.len != w.len) return true;
        for (b.args, 0..) |k, i| switch (k) {
            .name => |n| {
                const t = try f.litText(&w[i]) orelse return false;
                if (n.parse(t) == null) return false;
            },
            else => {},
        };
        return true;
    }

    fn builtin(f: *Front, id: u16, b: Builtin, w: []interp.Word, value: bool) Error!*Expr {
        return f.builtinOf(id, b, w, value, null);
    }

    /// A builtin; with `obj`, a method: its first argument is the index
    /// of the object, and `w` has the others.
    fn builtinOf(f: *Front, id: u16, b: Builtin, w: []interp.Word, value: bool, obj: ?u16) Error!*Expr {
        const extra: usize = @intFromBool(obj != null);
        // The usage of a method names the object: "y moveto POS".
        const usage = if (obj) |o| blk: {
            const kind = f.profile.objects[f.objects.items[o].kind];
            break :blk try std.mem.concat(f.a, u8, &.{ f.objects.items[o].name, b.usage[kind.methods.len..] });
        } else b.usage;
        if (w.len + extra != b.args.len) return f.fail("usage: {s}", .{usage});
        if (f.builtin_lines[id] == 0) f.builtin_lines[id] = f.line;
        if (value and b.result == null) return f.fail("{s} returns no value", .{usage});
        var args = try f.a.alloc(*Expr, b.args.len);
        if (obj) |o| args[0] = try f.mk(.int, .{ .int = o });
        for (b.args[extra..], extra..) |k, i| switch (k) {
            .value => |t| {
                var e = try f.wordValue(&w[i - extra]);
                if (e.ty != t) {
                    if (t == .double) {
                        e = try f.mk(.double, .{ .func = .{ .f = .double, .args = try f.one(e) } });
                    } else return f.fail("usage: {s}. Argument {d} must be an int: use int()", .{ usage, i + 1 - extra });
                }
                args[i] = e;
            },
            .word => |words| {
                const t = try f.litText(&w[i - extra]) orelse return f.fail("usage: {s}", .{usage});
                for (words, 0..) |x, j| {
                    if (eql(x, t)) {
                        args[i] = try f.mk(.int, .{ .int = @intCast(j) });
                        break;
                    }
                } else return f.fail("usage: {s}. \"{s}\" is not one of: {s}", .{ usage, t, try std.mem.join(f.a, ", ", words) });
            },
            .flags => |words| {
                const t = try f.litText(&w[i - extra]) orelse return f.fail("usage: {s}", .{usage});
                var mask: i32 = 0;
                var it = std.mem.tokenizeAny(u8, t, " \t\r\n");
                while (it.next()) |x| {
                    for (words, 0..) |y, j| {
                        if (eql(x, y)) {
                            mask |= @as(i32, 1) << @intCast(j);
                            break;
                        }
                    } else return f.fail("usage: {s}. \"{s}\" is not one of: {s}", .{ usage, x, try std.mem.join(f.a, ", ", words) });
                }
                if (mask == 0) return f.fail("usage: {s}. The list needs one of: {s}", .{ usage, try std.mem.join(f.a, ", ", words) });
                args[i] = try f.mk(.int, .{ .int = mask });
            },
            .bytes => {
                const t = try f.litText(&w[i - extra]) orelse return f.fail("usage: {s}. The bytes must be a literal list", .{usage});
                const items = value_mod.parseList(f.a, t) catch return f.fail("usage: {s}. The bytes must be a list", .{usage});
                const out = try f.a.alloc(u8, items.len);
                for (items, 0..) |item, j| {
                    const e = try f.number(item);
                    if (e.k != .int or e.k.int < 0 or e.k.int > 255) return f.fail("usage: {s}. \"{s}\" is not a byte: 0 to 255", .{ usage, try f.it.str(item) });
                    out[j] = @intCast(e.k.int);
                }
                try f.data.append(f.a, out);
                args[i] = try f.mk(.int, .{ .int = @intCast(f.data.items.len - 1) });
            },
            .name => |n| {
                const t = try f.litText(&w[i - extra]) orelse return f.fail("usage: {s}", .{usage});
                const v = n.parse(t) orelse return f.fail("usage: {s}", .{usage});
                if (v < 0) return f.fail("usage: {s}. \"{s}\" is out of range: {s}", .{ usage, t, n.range });
                args[i] = try f.mk(.int, .{ .int = v });
            },
        };
        return f.mk(b.result orelse .int, .{ .builtin = .{ .id = id, .args = args } });
    }

    fn one(f: *Front, e: *Expr) Error![]*Expr {
        const l = try f.a.alloc(*Expr, 1);
        l[0] = e;
        return l;
    }

    // ---- Expressions ----

    fn lower(f: *Front, n: *const expr.Node) Error!*Expr {
        switch (n.*) {
            .constant => |v| return f.number(v),
            .variable => |r| return f.refExpr(try f.readRef(r.name, try f.indexOf(r.index()))),
            .script => |s| return f.subst(s),
            .parts => return f.fail("text in an expression is not in the subset", .{}),
            .call => |c| return f.fail("the function \"{s}\" is not in the subset of {s}", .{ c.name, f.profile.name }),
            .unary => |u| {
                const a = try f.lower(u.a);
                return switch (u.op) {
                    .pos => a,
                    .neg => f.mk(a.ty, .{ .un = .{ .op = .neg, .a = a } }),
                    .not => f.mk(.int, .{ .un = .{ .op = .not, .a = a } }),
                    .bitnot => {
                        if (a.ty != .int) return f.fail("\"~\" needs an int", .{});
                        return f.mk(.int, .{ .un = .{ .op = .bitnot, .a = a } });
                    },
                };
            },
            .raw => |x| return f.lower(x.a),
            .ternary => |t| {
                const c = try f.lower(t[0]);
                var x = try f.lower(t[1]);
                var y = try f.lower(t[2]);
                if (x.ty != y.ty) {
                    x = try f.toDouble(x);
                    y = try f.toDouble(y);
                }
                return f.mk(x.ty, .{ .cond = .{ c, x, y } });
            },
            .binary => |b| {
                const op: BinOp = switch (b.op) {
                    .add => .add,
                    .sub => .sub,
                    .mul => .mul,
                    .div => .div,
                    .mod => .mod,
                    .shl => .shl,
                    .shr => .shr,
                    .lt => .lt,
                    .gt => .gt,
                    .le => .le,
                    .ge => .ge,
                    .eq => .eq,
                    .ne => .ne,
                    .bitand => .band,
                    .bitor => .bor,
                    .bitxor => .bxor,
                    .land => .land,
                    .lor => .lor,
                    .pow => return f.fail("\"**\" is not in the subset of {s}: use *", .{f.profile.name}),
                    .streq, .strne, .strlt, .strgt, .strle, .strge => return f.fail("\"{s}\" compares text, and text exists only in puts: use == and != for numbers", .{b.op.text()}),
                    .in, .ni => return f.fail("\"{s}\" needs a list, and lists are not in the subset", .{b.op.text()}),
                };
                var x = try f.lower(b.a);
                var y = try f.lower(b.b);
                switch (op) {
                    .land, .lor => return f.mk(.int, .{ .bin = .{ .op = op, .a = x, .b = y } }),
                    .mod, .shl, .shr, .band, .bor, .bxor => if (x.ty != .int or y.ty != .int)
                        return f.fail("\"{s}\" needs two ints", .{b.op.text()}),
                    else => {},
                }
                if (x.ty != y.ty) {
                    x = try f.toDouble(x);
                    y = try f.toDouble(y);
                }
                const ty: Type = switch (op) {
                    .lt, .gt, .le, .ge, .eq, .ne => .int,
                    else => x.ty,
                };
                return f.mk(ty, .{ .bin = .{ .op = op, .a = x, .b = y } });
            },
            .func => |fc| {
                const func: Func = switch (fc.f) {
                    .int => .int,
                    .double => .double,
                    .abs => .abs,
                    .min => .min,
                    .max => .max,
                    .sqrt => .sqrt,
                    .round => .round,
                    .entier, .wide => .int,
                    else => return f.fail("the function \"{s}\" is not in the subset of {s}", .{ @tagName(fc.f), f.profile.name }),
                };
                if (std.mem.indexOfScalar(Func, f.profile.funcs, func) == null)
                    return f.fail("the function \"{s}\" is not in the subset of {s}", .{ @tagName(fc.f), f.profile.name });
                var args = try f.a.alloc(*Expr, fc.args.len);
                var any_double = false;
                for (fc.args, 0..) |an, i| {
                    args[i] = try f.lower(an);
                    if (args[i].ty == .double) any_double = true;
                }
                if (fc.args.len == 0) return f.fail("{s}() needs an argument", .{@tagName(fc.f)});
                const ty: Type = switch (func) {
                    .int, .round => .int,
                    .double, .sqrt => .double,
                    .abs => args[0].ty,
                    .min, .max => if (any_double) .double else .int,
                };
                if ((func == .double or func == .sqrt) and !f.profile.doubles) return f.fail("{s} has no doubles", .{f.profile.name});
                if (func == .min or func == .max) {
                    if (any_double) for (args) |*x| {
                        x.* = try f.toDouble(x.*);
                    };
                } else if (fc.args.len != 1) return f.fail("{s}() takes one argument", .{@tagName(fc.f)});
                if (func == .sqrt) args[0] = try f.toDouble(args[0]);
                if (func == .int and args[0].ty == .int) return args[0];
                if (func == .double and args[0].ty == .double) return args[0];
                return f.mk(ty, .{ .func = .{ .f = func, .args = args } });
            },
        }
    }

    fn toDouble(f: *Front, e: *Expr) Error!*Expr {
        if (e.ty == .double) return e;
        if (!f.profile.doubles) return f.fail("{s} has no doubles", .{f.profile.name});
        return f.mk(.double, .{ .func = .{ .f = .double, .args = try f.one(e) } });
    }
};

/// The `Trip` of `for {set V A} {$V OP B} {incr V S}`, or null.
fn tripOf(init: []const Stmt, cond: *const Expr, step: []const Stmt) ?Trip {
    if (init.len != 1 or step.len != 1) return null;
    const V = Trip.Var;
    const v: V, const start: *Expr = switch (init[0].k) {
        .set_local => |x| .{ .{ .local = x.slot }, x.e },
        .set_global => |x| .{ .{ .global = x.id }, x.e },
        else => return null,
    };
    const same = struct {
        fn f(e: *const Expr, w: V) bool {
            return switch (e.k) {
                .local => |l| w == .local and w.local == l,
                .global => |g| w == .global and w.global == g,
                else => false,
            };
        }
    }.f;
    if (cond.k != .bin) return null;
    const c = cond.k.bin;
    switch (c.op) {
        .lt, .le, .gt, .ge, .ne => {},
        else => return null,
    }
    if (!same(c.a, v)) return null;
    const by: *Expr = switch (step[0].k) {
        .set_local => |x| if (v == .local and v.local == x.slot) x.e else return null,
        .set_global => |x| if (v == .global and v.global == x.id) x.e else return null,
        else => return null,
    };
    if (by.k != .bin or by.k.bin.op != .add or !same(by.k.bin.a, v) or by.k.bin.b.k != .int) return null;
    return .{ .v = v, .init = start, .op = c.op, .limit = c.b, .step = by.k.bin.b.k.int };
}

/// The part of a name after its last ::, or null.
fn tailOf(name: []const u8) ?[]const u8 {
    const i = std.mem.lastIndexOf(u8, name, "::") orelse return null;
    return name[i + 2 ..];
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// Checks `text` against `profile`. On an error, `diag` has the line and
/// the message, and the result is error.Subset.
pub fn check(it: *Interp, a: std.mem.Allocator, profile: *const Profile, text: []const u8, diag: *Diag) Error!Program {
    var f: Front = .{ .it = it, .a = a, .profile = profile, .diag = diag };
    return f.program(text);
}

// ---- Tests ----

const test_profile: Profile = .{
    .name = "the test board",
    .array_cmd = "t::array",
    .builtins = &.{
        .{ .cmd = "t::led", .args = &.{.{ .value = .int }}, .usage = "t::led VALUE" },
        .{ .cmd = "t::pin", .sub = "mode", .args = &.{ .{ .value = .int }, .{ .word = &.{ "in", "out" } } }, .usage = "t::pin mode PIN in|out" },
        .{ .cmd = "t::pin", .sub = "read", .args = &.{.{ .value = .int }}, .result = .int, .usage = "t::pin read PIN" },
    },
};

fn testCheck(text: []const u8, diag: *Diag, arena: *std.heap.ArenaAllocator) Error!Program {
    const it = try arena.allocator().create(Interp);
    try it.init(std.testing.allocator);
    defer it.deinit();
    return check(it, arena.allocator(), &test_profile, text, diag);
}

fn expectError(text: []const u8, line: u32, part: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var d: Diag = .{};
    try std.testing.expectError(error.Subset, testCheck(text, &d, &arena));
    std.testing.expect(std.mem.indexOf(u8, d.msg, part) != null) catch |e| {
        std.debug.print("message: {s}\n", .{d.msg});
        return e;
    };
    try std.testing.expectEqual(line, d.line);
}

test "a program with procs, globals, arrays, and builtins" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var d: Diag = .{};
    const p = try testCheck(
        \\t::array buf 8
        \\proc sq {x} { return [expr {$x * $x}] }
        \\proc fill {n} {
        \\    global buf
        \\    for {set i 0} {$i < $n} {incr i} { set buf($i) [sq $i] }
        \\}
        \\set total 0
        \\fill 8
        \\t::pin mode 13 out
        \\while {$total < 100} {
        \\    incr total [t::pin read 2]
        \\    if {$total > 50} break
        \\}
        \\puts "total $total, half [expr {$total / 2.0 > 1}]"
    , &d, &arena);
    try std.testing.expectEqual(@as(usize, 3), p.procs.len);
    try std.testing.expectEqual(Type.int, p.procs[1].ret.?);
    try std.testing.expectEqual(Type.int, p.procs[1].slots.items[0]);
    try std.testing.expectEqual(@as(usize, 1), p.globals.len);
    try std.testing.expectEqual(@as(u32, 8), p.arrays[0].size);
}

test "the errors name the line and the fix" {
    // An error in a proc that a loop calls first, with the loop open.
    try expectError("proc f {} {\n  set l [list 1]\n}\nwhile 1 {\n  f\n}\n", 2, "global l");
    try expectError("set l 1\nlappend l 2", 2, "holds a number, not a list");
    try expectError("set l {}\nwhile 1 {\n  lappend l 1\n}", 2, "has no bound");
    try expectError("set x 1\nset x 1.5", 2, "has one type");
    try expectError("puts $y", 1, "read before it is set");
    try expectError("set s hello", 1, "text exists only in puts");
    try expectError("t::pin mode 3 sideways", 1, "in, out");
    try expectError("t::pin blink 3", 1, "t::pin mode PIN in|out");
    try expectError("proc f {a} {return $a}\nf 1\nf 1.5", 3, "Use int()");
    try expectError("set x [expr {\"a\" eq \"b\"}]", 1, "compares text");
    try expectError("set l {1 2}\nforeach x $l {lappend l $x}", 2, "walks a copy");
    try expectError("set g 1\nproc f {} { return $g }\nset y [f]", 2, "global g");
    try expectError("frob 1", 1, "not a command of the test board");
    try expectError("set x [expr {2 ** 3}]", 1, "use *");
    try expectError("set x 5000000000", 1, "32 bits");
    try expectError("while {1} {}\nbreak", 2, "in a loop");
}

test "the bound of each list" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var d: Diag = .{};
    const p = try testCheck(
        \\set a {}
        \\for {set i 0} {$i < 10} {incr i} { lappend a $i }
        \\set n 4
        \\set b {}
        \\for {set r 0} {$r < 100} {incr r} {
        \\    set b {}
        \\    for {set c 0} {$c < $n} {incr c} { lappend b $c }
        \\}
        \\set e {}
        \\foreach x $a { if {$x % 2 == 0} { lappend e $x } }
        \\set k {1 2 3}
        \\lappend k 4
    , &d, &arena);
    var sizes: [4]u32 = undefined;
    var n: usize = 0;
    for (p.arrays) |ar| if (ar.len != null) {
        sizes[n] = ar.size;
        n += 1;
    };
    try std.testing.expectEqual(@as(usize, 4), n);
    try std.testing.expectEqualSlices(u32, &.{ 10, 4, 10, 4 }, &sizes);
}
