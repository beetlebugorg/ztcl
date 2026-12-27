//! The module `ztcl::highlight`: the classes of source code by ranges.
//!
//!   ztcl::highlight LANGUAGE TEXT
//!   ztcl::highlight language FILENAME ?FIRSTLINE?
//!   ztcl::highlight languages
//!
//! `scan.zig` gives a class to each byte. This file joins the bytes of
//! one class to ranges with character offsets. It needs no capability.
//!
//! The scan stops at 1 MB, and the rest of the text has no class. It pays
//! one compute unit for each 1,024 bytes and one for each 64 ranges.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const cmds = @import("../cmds.zig");
const interp = @import("../interp/interp.zig");
const langs = @import("langs.zig");
const mods = @import("../modules.zig");
const scan = @import("scan.zig");
const value = @import("../value.zig");
const Interp = interp.Interp;
const Error = interp.Error;
const Cmd = interp.Cmd;
const Value = value.Value;

const modules_list = [_]mods.Module{.{
    .name = "ztcl::highlight",
    .version = "1.0",
    .install = install,
}};

pub const modules: []const mods.Module = &modules_list;

/// The bytes that the scan reads.
const max_scan = 1 << 20;

fn install(it: *Interp) Error!void {
    try it.register("ztcl::highlight", cmd);
}

fn cmd(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    const a = it.alloc();
    if (argv.len < 2) return it.wrongArgs("ztcl::highlight language text");
    const name = try it.str(argv[1]);
    if (std.mem.eql(u8, name, "languages")) {
        if (argv.len != 2) return it.wrongArgs("ztcl::highlight languages");
        var names: [langs.table.len]Value = undefined;
        for (&names, &langs.table) |*n, *l| n.* = .{ .str = l.name };
        return value.newList(a, &names);
    }
    if (std.mem.eql(u8, name, "language")) {
        if (argv.len != 3 and argv.len != 4) return it.wrongArgs("ztcl::highlight language fileName ?firstLine?");
        const first = if (argv.len == 4) try it.str(argv[3]) else "";
        return .{ .str = langs.ofFile(try it.str(argv[2]), first).name };
    }
    if (argv.len != 3) return it.wrongArgs("ztcl::highlight language text");
    const l = langs.byName(name) orelse
        return it.failCode("ZT HIGHLIGHT LANGUAGE", "ztcl::highlight: no language \"{s}\"", .{name});
    return ranges(it, l, try it.str(argv[2]));
}

fn ranges(it: *Interp, l: *const scan.Lang, whole: []const u8) Error!Value {
    var n = @min(whole.len, max_scan);
    // The cut is between two characters.
    while (n < whole.len and n > 0 and whole[n] & 0xC0 == 0x80) n -= 1;
    const s = whole[0..n];
    try cmds.chargeWork(it, s.len * 4);
    const gpa = it.heap.backing;
    const classes = try gpa.alloc(scan.Class, s.len);
    defer gpa.free(classes);
    l.scan(l, s, classes);

    const a = it.alloc();
    var out: std.ArrayList(Value) = .empty;
    var work: cmds.Meter = .{};
    var at: i64 = 0;
    var start: i64 = 0;
    var class: scan.Class = .plain;
    for (s, classes) |c, k| {
        // The class of the first byte is the class of the character.
        if (c & 0xC0 == 0x80) continue;
        if (k != class) {
            if (class != .plain) {
                try work.add(it, cmds.entry_units);
                try out.appendSlice(a, &.{ .{ .int = start }, .{ .int = at }, .{ .str = @tagName(class) } });
            }
            start = at;
            class = k;
        }
        at += 1;
    }
    if (class != .plain) try out.appendSlice(a, &.{ .{ .int = start }, .{ .int = at }, .{ .str = @tagName(class) } });
    return value.newList(a, out.items);
}
