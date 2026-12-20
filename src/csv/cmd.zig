//! The module `ztcl::csv`: a reader and a writer of CSV text (RFC 4180).
//!
//!   ztcl::csv read ?-sep C? ?-quote C? ?-header BOOL? TEXT
//!   ztcl::csv write ?-sep C? ?-quote C? ROWS
//!   ztcl::csv gets ?-sep C? ?-quote C? CHAN VAR
//!
//! `read` makes the index of the field ends in one pass (`index.zig`),
//! then cuts the fields at its places. A field that starts with the
//! quote loses its quotes, and each doubled quote in it becomes one. A
//! carriage return before a line feed outside quotes is part of the line
//! end. A quote after the close of a quoted field, or a quoted field with
//! no close, is an error with its row and column, and so is a quote in a
//! field that does not start with one. With `-header 1`, the first
//! row gives the keys, and each other row is a dict.
//!
//! `compat.tcl` gives the tcllib names `csv::split`, `csv::join`,
//! `csv::joinlist`, and `csv::iscomplete` on these commands.
//!
//! `write` quotes only a field that has the separator, the quote, a
//! carriage return, or a line feed, and ends each row with a line feed.
//!
//! The read pays one compute unit for each 4096 bytes and one for each
//! row, and checks the memory limit after each 4096 rows.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("../interp/interp.zig");
const value = @import("../value.zig");
const mods = @import("../modules.zig");
const expr = @import("../expr.zig");
const index = @import("index.zig");
const Interp = interp.Interp;
const Value = value.Value;
const Error = interp.Error;
const Cmd = interp.Cmd;

const modules_list = [_]mods.Module{.{
    .name = "ztcl::csv",
    .version = "1.0",
    .aliases = &.{.{ .name = "csv", .version = "0.8.1", .script = @embedFile("compat.tcl") }},
    .install = install,
    .script =
    \\namespace eval ::ztcl::csv {
    \\    namespace export read write gets
    \\    namespace ensemble create
    \\    # gets ?-sep C? ?-quote C? CHAN VAR: reads lines until the quotes
    \\    # close, puts the fields of the row in VAR, and gives their count,
    \\    # or -1 at the end of the channel.
    \\    proc gets {args} {
    \\        if {[llength $args] < 2 || [llength $args] % 2} {
    \\            return -code error -errorcode {TCL WRONGARGS} {wrong # args: should be "ztcl::csv gets ?-sep c? ?-quote c? chan varName"}
    \\        }
    \\        set opts [lrange $args 0 end-2]
    \\        lassign [lrange $args end-1 end] chan var
    \\        upvar 1 $var row
    \\        set q \"
    \\        foreach {o v} $opts {
    \\            if {$o eq "-quote"} {set q $v} elseif {$o ne "-sep"} {
    \\                return -code error -errorcode {ZT CSV OPTION} "bad option \"$o\": must be -sep or -quote"
    \\            }
    \\        }
    \\        ::ztcl::csv::read {*}$opts {}
    \\        if {[::gets $chan text] < 0} {return -1}
    \\        while {([string length $text] - [string length [string map [list $q {}] $text]]) % 2} {
    \\            if {[::gets $chan more] < 0} break
    \\            append text \n $more
    \\        }
    \\        set rows [::ztcl::csv::read {*}$opts $text]
    \\        set row [expr {[llength $rows] ? [lindex $rows 0] : [list {}]}]
    \\        return [llength $row]
    \\    }
    \\}
    ,
}};

pub const modules: []const mods.Module = &modules_list;

fn install(it: *Interp) Error!void {
    try it.register("ztcl::csv::read", cmdRead);
    try it.register("ztcl::csv::write", cmdWrite);
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

const Opts = struct { d: index.Dialect = .{}, header: bool = false };

/// The options before the last word. `header` says if `-header` is one.
fn options(it: *Interp, argv: []const Value, comptime header: bool, comptime usage: []const u8) Error!Opts {
    var o: Opts = .{};
    if (argv.len < 2 or argv.len % 2 != 0) return it.wrongArgs(usage);
    var i: usize = 1;
    while (i + 1 < argv.len) : (i += 2) {
        const w = try it.str(argv[i]);
        if (eql(w, "-sep") or eql(w, "-quote")) {
            const c = try it.str(argv[i + 1]);
            if (c.len != 1 or c[0] == '\n' or c[0] == '\r')
                return it.failCode("ZT CSV OPTION", "{s} must be one byte other than a line end, not \"{s}\"", .{ w, c });
            if (eql(w, "-sep")) o.d.sep = c[0] else o.d.quote = c[0];
        } else if (header and eql(w, "-header")) {
            o.header = try expr.truthy(it, argv[i + 1]);
        } else {
            return it.failCode("ZT CSV OPTION", "bad option \"{s}\": must be " ++ (if (header) "-sep, -quote, or -header" else "-sep or -quote"), .{w});
        }
    }
    if (o.d.sep == o.d.quote) return it.failCode("ZT CSV OPTION", "-sep and -quote must differ", .{});
    return o;
}

fn cmdRead(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    const usage = "ztcl::csv read ?-sep c? ?-quote c? ?-header bool? text";
    const o = try options(it, argv, true, usage);
    return read(it, try it.str(argv[argv.len - 1]), o);
}

fn badQuote(it: *Interp, row: usize, col: usize, what: []const u8) Error {
    return it.failCode("ZT CSV QUOTE", "{s} in row {d} column {d}", .{ what, row, col });
}

/// The text of one field from `st` to `en`, with no line end.
fn field(it: *Interp, text: []const u8, st: usize, en: usize, d: index.Dialect, row: usize, col: usize) Error!Value {
    const f = text[st..en];
    if (f.len == 0 or f[0] != d.quote) {
        if (std.mem.indexOfScalar(u8, f, d.quote) != null) return badQuote(it, row, col, "a quote in a field with no quotes");
        return .{ .str = try it.alloc().dupe(u8, f) };
    }
    var out: std.ArrayList(u8) = .empty;
    var j: usize = 1;
    while (j < f.len) {
        const c = f[j];
        if (c != d.quote) {
            const k = std.mem.indexOfScalarPos(u8, f, j, d.quote) orelse f.len;
            try out.appendSlice(it.alloc(), f[j..k]);
            j = k;
        } else if (j + 1 < f.len and f[j + 1] == d.quote) {
            try out.append(it.alloc(), d.quote);
            j += 2;
        } else if (j + 1 == f.len) {
            return .{ .str = try out.toOwnedSlice(it.alloc()) };
        } else {
            return badQuote(it, row, col, "text after a closing quote");
        }
    }
    return badQuote(it, row, col, "a quoted field with no closing quote");
}

pub fn read(it: *Interp, text: []const u8, o: Opts) Error!Value {
    const a = it.alloc();
    if (text.len >= std.math.maxInt(u32)) return it.failCode("ZT CSV LIMIT", "input of 4 GiB or more", .{});
    var ends: std.ArrayList(u32) = .empty;
    defer ends.deinit(a);
    _ = try index.index(a, text, o.d, &ends);
    try it.spendUnits(text.len / 4096 + 1);

    var rows: std.ArrayList(Value) = .empty;
    var fields: std.ArrayList(Value) = .empty;
    var keys: []const Value = &.{};
    var st: usize = 0;
    var e: usize = 0;
    while (st < text.len) {
        const at: usize = if (e < ends.items.len) ends.items[e] else text.len;
        e += 1;
        const line_end = at == text.len or text[at] == '\n';
        var en = at;
        if (line_end and en > st and text[en - 1] == '\r') en -= 1;
        try fields.append(a, try field(it, text, st, en, o.d, rows.items.len + @intFromBool(keys.len > 0) + 1, fields.items.len + 1));
        st = at + 1;
        if (!line_end) {
            // A separator at the very end: one more empty field.
            if (st == text.len) try fields.append(a, .{ .str = "" }) else continue;
        }
        const items = try fields.toOwnedSlice(a);
        if (o.header and keys.len == 0 and rows.items.len == 0) {
            keys = items;
            continue;
        }
        try rows.append(a, if (o.header) try asDict(a, keys, items) else try value.newList(a, items));
        if (rows.items.len % 4096 == 0) {
            try it.spendUnits(4096);
            try it.memCheck();
        }
    }
    try it.spendUnits(rows.items.len % 4096);
    return value.newList(a, rows.items);
}

fn asDict(a: std.mem.Allocator, keys: []const Value, items: []const Value) !Value {
    const n = @max(keys.len, items.len);
    const kv = try a.alloc(Value, 2 * n);
    for (0..n) |i| {
        kv[2 * i] = if (i < keys.len) keys[i] else .{ .str = try std.fmt.allocPrint(a, "{d}", .{i + 1}) };
        kv[2 * i + 1] = if (i < items.len) items[i] else .{ .str = "" };
    }
    return value.newList(a, kv);
}

fn cmdWrite(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    const usage = "ztcl::csv write ?-sep c? ?-quote c? rows";
    const o = try options(it, argv, false, usage);
    const a = it.alloc();
    var out: std.ArrayList(u8) = .empty;
    const rows = try it.list(argv[argv.len - 1]);
    for (rows) |row| {
        for (try it.list(row), 0..) |f, i| {
            if (i > 0) try out.append(a, o.d.sep);
            const s = try it.str(f);
            const need = for (s) |c| {
                if (c == o.d.sep or c == o.d.quote or c == '\n' or c == '\r') break true;
            } else false;
            if (!need) {
                try out.appendSlice(a, s);
                continue;
            }
            try out.append(a, o.d.quote);
            for (s) |c| {
                if (c == o.d.quote) try out.append(a, c);
                try out.append(a, c);
            }
            try out.append(a, o.d.quote);
        }
        try out.append(a, '\n');
    }
    try it.spendUnits(out.items.len / 4096 + rows.len + 1);
    return .{ .str = try out.toOwnedSlice(a) };
}
