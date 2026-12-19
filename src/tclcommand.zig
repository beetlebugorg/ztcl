//! The adapter `tclCommand`: it makes a Tcl command from an entry of an
//! API model (`model.zig`), at compile time. See docs/dev/api-layers.md.
//!
//! The core function of the entry takes Zig values. `tclCommand` reads
//! its type with `@typeInfo` and gives a `NativeFn` that converts the
//! words of the command to the arguments, calls the function, and
//! converts the result. The type of each parameter picks the rule of its
//! word, with the core rules of `scalar.zig`:
//!
//!   *Interp      the interp of the command (no word; first only)
//!   Value        the word as it is
//!   []const u8   the text of the word
//!   an integer   an integer word; a value outside the type is too large
//!   f64          a floating-point word
//!   bool         a boolean word, as `Tcl_GetBooleanFromObj` reads it
//!   an enum      a name of the enum, or a unique prefix of one, as
//!                `Tcl_GetIndexFromObj` reads it
//!   a struct     the last parameter only: `-name value` pairs, one for
//!                each field. Each field is `?T` of a type above, and
//!                null when the word is not given. A unique prefix of a
//!                name is enough.
//!
//! The words of the arguments come in the order of the parameters, and
//! the options come after them. The `args` of the entry name the words in
//! the usage message; the `tcl` of the entry gives the words of the
//! command. A wrong count of words gives the usage message of Tcl.
//!
//! The result converts the other way: void is the empty value, text and
//! a slice of text (a list) are values, an integer or a bool is an
//! integer, and f64 is a double. An error of the function goes through
//! the `errors` function of the entry, when it has one, and else it must
//! be an error of the interp.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const scalar = @import("scalar.zig");

const Interp = interp.Interp;
const Error = interp.Error;
const Value = value.Value;

/// The Tcl command of `entry`.
pub fn tclCommand(comptime entry: type) interp.NativeFn {
    return struct {
        fn run(it: *Interp, argv: []const Value, _: ?*interp.Cmd) Error!Value {
            return call(entry, it, argv);
        }
    }.run;
}

const Shape = struct {
    /// The first parameter is the interp.
    with_it: bool,
    /// The count of the parameters that take one word each.
    words: usize,
    /// The last parameter is a struct of options.
    opts: bool,
};

fn shapeOf(comptime F: type) Shape {
    const ps = @typeInfo(F).@"fn".param_types;
    const with_it = ps.len > 0 and ps[0].? == *Interp;
    const opts = ps.len > @intFromBool(with_it) and @typeInfo(ps[ps.len - 1].?) == .@"struct" and ps[ps.len - 1].? != Value;
    return .{ .with_it = with_it, .words = ps.len - @intFromBool(with_it) - @intFromBool(opts), .opts = opts };
}

/// The usage words of `entry`: the command, the names of the arguments,
/// and `?-name value?` for each option.
pub fn usage(comptime entry: type) []const u8 {
    comptime {
        const F = @TypeOf(entry.func);
        const sh = shapeOf(F);
        if (entry.args.len != sh.words) @compileError(entry.tcl ++ ": give one name in args for each argument");
        var u: []const u8 = entry.tcl;
        for (entry.args) |a| u = u ++ " " ++ a;
        if (sh.opts) {
            const ps = @typeInfo(F).@"fn".param_types;
            for (@typeInfo(ps[ps.len - 1].?).@"struct".field_names) |n| u = u ++ " ?-" ++ n ++ " value?";
        }
        return u;
    }
}

fn call(comptime entry: type, it: *Interp, argv: []const Value) Error!Value {
    const F = @TypeOf(entry.func);
    const ps = @typeInfo(F).@"fn".param_types;
    const sh = comptime shapeOf(F);
    const words = argv[1..];
    if (words.len < sh.words or (!sh.opts and words.len != sh.words) or (words.len - sh.words) % 2 != 0)
        return it.wrongArgs(comptime usage(entry));
    var args: std.meta.ArgsTuple(F) = undefined;
    const first = @intFromBool(sh.with_it);
    if (sh.with_it) args[0] = it;
    inline for (0..sh.words) |i| args[first + i] = try wordOf(ps[first + i].?, it, words[i]);
    if (sh.opts) args[ps.len - 1] = try optionsOf(ps[ps.len - 1].?, it, words[sh.words..]);
    const R = @typeInfo(F).@"fn".return_type.?;
    if (@typeInfo(R) == .error_union) {
        const r = @call(.auto, entry.func, args) catch |e| return failOf(entry, it, e, if (words.len > 0) words[0] else Value.empty);
        return resultOf(it, r);
    }
    return resultOf(it, @call(.auto, entry.func, args));
}

fn failOf(comptime entry: type, it: *Interp, e: anytype, first: Value) Error {
    if (@TypeOf(entry.errors) == void) return e;
    const m = entry.errors(e, try it.str(first));
    return it.failCode(m.code, "{s}{s}{s}", .{ m.head, m.word, m.tail });
}

/// The argument of type `T` from `w`.
fn wordOf(comptime T: type, it: *Interp, w: Value) Error!T {
    if (T == Value) return w;
    if (T == []const u8) return it.str(w);
    switch (@typeInfo(T)) {
        .int => {
            const n = scalar.wideOf(try scalarOf(it, w)) catch |f| return fault(it, f, w);
            return std.math.cast(T, n) orelse fault(it, error.TooLarge, w);
        },
        .float => return @floatCast(scalar.doubleOf(try scalarOf(it, w)) catch |f| return fault(it, f, w)),
        .bool => return scalar.truthOf(try scalarOf(it, w)) catch |f| return fault(it, f, w),
        .@"enum" => |info| {
            const key = try it.str(w);
            const names = comptime namesOf(info.field_names);
            const what = comptime lastWord(@typeName(T));
            switch (scalar.pick(&names, key, false)) {
                .found => |i| inline for (info.field_names, 0..) |n, j| {
                    if (j == i) return @field(T, n);
                } else unreachable,
                .bad => return badName(it, "bad", what, &names, "", key),
                .ambiguous => return badName(it, "ambiguous", what, &names, "", key),
            }
        },
        else => @compileError("tclCommand: no rule for an argument of type " ++ @typeName(T)),
    }
}

/// The options of struct `T` from the `-name value` pairs of `words`.
fn optionsOf(comptime T: type, it: *Interp, words: []const Value) Error!T {
    const info = @typeInfo(T).@"struct";
    var out: T = .{};
    const names = comptime namesOf(info.field_names);
    var i: usize = 0;
    while (i < words.len) : (i += 2) {
        const name = try it.str(words[i]);
        // A word with no dash names no option.
        const key = if (name.len > 0 and name[0] == '-') name[1..] else "\x00";
        switch (scalar.pick(&names, key, false)) {
            .found => |k| inline for (info.field_names, info.field_types, 0..) |n, FT, j| {
                if (j == k) @field(out, n) = try wordOf(@typeInfo(FT).optional.child, it, words[i + 1]);
            },
            .bad => return badName(it, "bad", "option", &names, "-", name),
            .ambiguous => return badName(it, "ambiguous", "option", &names, "-", name),
        }
    }
    return out;
}

fn namesOf(comptime list: []const [:0]const u8) [list.len][]const u8 {
    var out: [list.len][]const u8 = undefined;
    for (list, &out) |n, *o| o.* = n;
    return out;
}

/// The last word of a type name, such as `mode` of `speech.mode`, in
/// lower case.
fn lastWord(comptime name: []const u8) []const u8 {
    comptime {
        const start = if (std.mem.lastIndexOfScalar(u8, name, '.')) |d| d + 1 else 0;
        var out: [name.len - start]u8 = undefined;
        for (name[start..], &out) |c, *o| o.* = std.ascii.toLower(c);
        const final = out;
        return &final;
    }
}

/// The error of `Tcl_GetIndexFromObj` for `key`, which names no entry or
/// more than one.
fn badName(it: *Interp, comptime kind: []const u8, comptime what: []const u8, names: []const []const u8, prefix: []const u8, key: []const u8) Error {
    const a = it.alloc();
    var w: std.ArrayList(u8) = .empty;
    try w.print(a, kind ++ " " ++ what ++ " \"{s}\": must be ", .{key});
    try scalar.appendNames(a, &w, names, prefix);
    return it.failWords(&.{ "TCL", "LOOKUP", "INDEX", what, key }, "{s}", .{w.items});
}

/// `v` as a value of the kind int, double, or str for `scalar.zig`.
fn scalarOf(it: *Interp, v: Value) Error!Value {
    return switch (v) {
        .int, .double, .str => v,
        else => .{ .str = try it.str(v) },
    };
}

fn fault(it: *Interp, f: scalar.Fault, w: Value) Error {
    const m = scalar.message(f, try it.str(w));
    return it.failCode(m.code, "{s}{s}{s}", .{ m.head, m.word, m.tail });
}

/// The value of the result `r` of a core function.
fn resultOf(it: *Interp, r: anytype) Error!Value {
    const T = @TypeOf(r);
    if (T == void) return Value.empty;
    if (T == Value) return r;
    if (T == []const u8 or T == []u8) return .{ .str = r };
    if (T == []const []const u8) {
        const items = try it.alloc().alloc(Value, r.len);
        for (items, r) |*o, s| o.* = .{ .str = s };
        return value.newList(it.alloc(), items);
    }
    return switch (@typeInfo(T)) {
        .int, .comptime_int => .{ .int = @intCast(r) },
        .float => .{ .double = r },
        .bool => .{ .int = @intFromBool(r) },
        .@"enum" => .{ .str = @tagName(r) },
        else => @compileError("tclCommand: no rule for a result of type " ++ @typeName(T)),
    };
}

const Mode = enum { fast, full, fine };

const Opts = struct { count: ?u8 = null, mode: ?Mode = null, loud: ?bool = null };

fn sample(it: *Interp, name: []const u8, n: i64, o: Opts) Error![]const u8 {
    return std.fmt.allocPrint(it.alloc(), "{s} {d} {d} {s} {}", .{ name, n, o.count orelse 0, if (o.mode) |m| @tagName(m) else "-", o.loud orelse false });
}

const BadE = error{Broken};

fn broken(_: f64) BadE!void {
    return error.Broken;
}

fn brokenMessage(_: BadE, word: []const u8) scalar.Message {
    return .{ .code = "TEST BROKEN", .head = "broken by \"", .word = word, .tail = "\"" };
}

fn pickMode(m: Mode) Mode {
    return m;
}

/// Writes one line for each entry of `entries`, for `zig build
/// api-dump`: the surface, the words of the command, its usage, and the
/// core function, separated by tabs. `prefix` names the container of
/// the entries.
pub fn dump(w: anytype, comptime entries: type, comptime prefix: []const u8) !void {
    inline for (comptime std.meta.declarations(entries)) |dn| {
        const e = @field(entries, dn);
        if (@TypeOf(e) != type or !@hasDecl(e, "tcl") or e.tcl.len == 0) continue;
        try w.print("tclcommand\t{s}\t{s}\t{s}.{s}: {s}\n", .{ e.tcl, comptime usage(e), prefix, dn, comptime @import("model.zig").signature(@TypeOf(e.func)) });
    }
}

test "tclCommand parses the words by the types of the function" {
    const model = @import("model.zig");
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.register("t", tclCommand(model.Fn(sample, .{ .doc = "", .tcl = "t", .args = &.{ "name", "n" } })));
    try it.register("b", tclCommand(model.Fn(broken, .{ .doc = "", .tcl = "b", .args = &.{"x"}, .errors = brokenMessage })));
    try it.register("m", tclCommand(model.Fn(pickMode, .{ .doc = "", .tcl = "m", .args = &.{"mode"} })));
    const cases = [_][2][]const u8{
        .{ "t a 0x10", "a 16 0 - false" },
        .{ "t a 3 -count 7 -mode fu -l yes", "a 3 7 full true" },
        .{ "t a", "wrong # args: should be \"t name n ?-count value? ?-mode value? ?-loud value?\"" },
        .{ "t a 1 -count", "wrong # args: should be \"t name n ?-count value? ?-mode value? ?-loud value?\"" },
        .{ "t a x", "expected integer but got \"x\"" },
        .{ "t a 1 -count 300", "integer value too large to represent" },
        .{ "t a 1 -mode f", "ambiguous mode \"f\": must be fast, full, or fine" },
        .{ "t a 1 -x 2", "bad option \"-x\": must be -count, -mode, or -loud" },
        .{ "t a 1 -loud maybe", "expected boolean value but got \"maybe\"" },
        .{ "b 1.5", "broken by \"1.5\"" },
        .{ "m fi", "fine" },
        .{ "list [catch {m z} r o] [dict get $o -errorcode]", "1 {TCL LOOKUP INDEX mode z}" },
        .{ "list [catch {b 2} r o] [dict get $o -errorcode]", "1 {TEST BROKEN}" },
    };
    for (cases) |c| {
        const v = it.eval(c[0]) catch it.result;
        try std.testing.expectEqualStrings(c[1], try it.str(v));
    }
}
