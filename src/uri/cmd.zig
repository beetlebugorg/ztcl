//! The module `ztcl::uri`: URIs of RFC 3986 on `uri.zig`.
//!
//!   ztcl::uri parse URI
//!   ztcl::uri format DICT
//!   ztcl::uri resolve BASE REF
//!   ztcl::uri escape ?-part PART? STRING
//!   ztcl::uri unescape STRING
//!   ztcl::uri query parse STRING
//!   ztcl::uri query format LIST
//!
//! A part in a dict keeps its percent encoding, since a decoded part
//! cannot tell `%2F` from `/`. `escape` encodes the UTF-8 bytes of a
//! string, and `unescape` gives the string of the bytes, which must be
//! UTF-8. `query parse` gives a list with a key and a value for each
//! pair, so a key that comes twice stays, and the list is also a dict.
//!
//! The module needs no capability. Each command pays one compute unit
//! and one for each 256 bytes of its input, and `query` pays one for each
//! pair. The message of a fault has no text of a password.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("../interp/interp.zig");
const value = @import("../value.zig");
const mods = @import("../modules.zig");
const uri = @import("uri.zig");
const Interp = interp.Interp;
const Value = value.Value;
const Error = interp.Error;
const Cmd = interp.Cmd;

const modules_list = [_]mods.Module{.{
    .name = "ztcl::uri",
    .version = "1.0",
    .install = install,
    .script =
    \\namespace eval ::ztcl::uri {
    \\    namespace export parse format resolve escape unescape query
    \\    namespace eval query {
    \\        namespace export parse format
    \\        namespace ensemble create
    \\    }
    \\    namespace ensemble create
    \\}
    ,
}};

pub const modules: []const mods.Module = &modules_list;

fn install(it: *Interp) Error!void {
    try it.register("ztcl::uri::parse", cmdParse);
    try it.register("ztcl::uri::format", cmdFormat);
    try it.register("ztcl::uri::resolve", cmdResolve);
    try it.register("ztcl::uri::escape", cmdEscape);
    try it.register("ztcl::uri::unescape", cmdUnescape);
    try it.register("ztcl::uri::query::parse", cmdQueryParse);
    try it.register("ztcl::uri::query::format", cmdQueryFormat);
}

fn pay(it: *Interp, bytes: usize) Error!void {
    try it.spendUnits(bytes / 256 + 1);
}

/// The error of a fault. `whole` is true for a place in the full URI.
fn fail(it: *Interp, f: uri.Fault, whole: bool) Error {
    const part = @tagName(f.part);
    const of = if (whole) "" else " of the part";
    switch (f.kind) {
        .scheme => return it.failCode("ZTCL URI SCHEME", "a scheme must start with a letter", .{}),
        .address => return it.failCode("ZTCL URI HOST", "bad address in brackets in the host", .{}),
        .no_host => return it.failCode("ZTCL URI HOST", "the part {s} needs the part host", .{part}),
        .no_user => return it.failCode("ZTCL URI USER", "the part password needs the part user", .{}),
        .path_rootless => return it.failCode("ZTCL URI PATH", "a path after a host must be empty or start with \"/\"", .{}),
        .path_slashes => return it.failCode("ZTCL URI PATH", "a path with no host must not start with \"//\"", .{}),
        .path_colon => return it.failCode("ZTCL URI PATH", "a path with no scheme and no host must have no \":\" in its first segment", .{}),
        .escape => {
            if (f.part == .password) return it.failCode("ZTCL URI ESCAPE", "bad percent escape in the password", .{});
            return it.failCode("ZTCL URI ESCAPE", "bad percent escape \"{s}\" in the {s}", .{ f.text, part });
        },
        .char => {
            const c = f.text[0];
            if (f.part == .password) return it.failCode("ZTCL URI CHAR", "bad character in the password", .{});
            if (c >= 0x80) return it.failCode("ZTCL URI CHAR", "bad character in the {s} at index {d}{s}: a character outside ASCII needs a percent escape", .{ part, f.at, of });
            if (c < 0x20 or c == 0x7f) return it.failCode("ZTCL URI CHAR", "bad control character in the {s} at index {d}{s}", .{ part, f.at, of });
            return it.failCode("ZTCL URI CHAR", "bad character \"{c}\" in the {s} at index {d}{s}", .{ c, part, f.at, of });
        },
    }
}

fn parseArg(it: *Interp, v: Value) Error!uri.Parts {
    const text = try it.str(v);
    try pay(it, text.len);
    var f: uri.Fault = .{};
    return uri.parse(text, &f) catch return fail(it, f, true);
}

fn cmdParse(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("ztcl::uri parse uri");
    const p = try parseArg(it, argv[1]);
    const a = it.alloc();
    var kv: std.ArrayList(Value) = .empty;
    for (std.enums.values(uri.Part)) |part| {
        const s = p.get(part) orelse continue;
        try kv.append(a, .{ .str = @tagName(part) });
        try kv.append(a, .{ .str = try a.dupe(u8, s) });
    }
    return value.newList(a, kv.items);
}

/// The elements of a dict or of a list of pairs.
fn pairs(it: *Interp, v: Value) Error![]const Value {
    const items = try it.list(v);
    if (items.len % 2 != 0) return it.failCode("TCL VALUE DICTIONARY", "missing value to go with key", .{});
    return items;
}

fn cmdFormat(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("ztcl::uri format dict");
    const items = try pairs(it, argv[1]);
    var p: uri.Parts = .{};
    var n: usize = 0;
    var i: usize = 0;
    while (i < items.len) : (i += 2) {
        const key = try it.str(items[i]);
        const part = std.meta.stringToEnum(uri.Part, key) orelse
            return it.failCode("ZTCL URI PART", "bad part \"{s}\": must be scheme, user, password, host, port, path, query, or fragment", .{key});
        const s = try it.str(items[i + 1]);
        n += key.len + s.len;
        p.set(part, s);
    }
    try pay(it, n);
    var out: std.ArrayList(u8) = .empty;
    var f: uri.Fault = .{};
    uri.format(it.alloc(), &out, p, &f) catch |e| switch (e) {
        error.BadUri => return fail(it, f, false),
        error.OutOfMemory => return error.OutOfMemory,
    };
    return .{ .str = try out.toOwnedSlice(it.alloc()) };
}

fn cmdResolve(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 3) return it.wrongArgs("ztcl::uri resolve base ref");
    const b = try parseArg(it, argv[1]);
    if (b.scheme == null) return it.failCode("ZTCL URI BASE", "the base has no scheme", .{});
    const r = try parseArg(it, argv[2]);
    var out: std.ArrayList(u8) = .empty;
    try uri.resolve(it.alloc(), &out, b, r);
    return .{ .str = try out.toOwnedSlice(it.alloc()) };
}

/// The UTF-8 text of a value. A surrogate half has no UTF-8.
fn utf8(it: *Interp, v: Value) Error![]const u8 {
    const s = try it.str(v);
    if (!std.unicode.utf8ValidateSlice(s)) return it.failCode("ZTCL URI UTF8", "the string has a surrogate half, which has no UTF-8", .{});
    return s;
}

fn cmdEscape(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2 and argv.len != 4) return it.wrongArgs("ztcl::uri escape ?-part part? string");
    var set: uri.Set = .all;
    if (argv.len == 4) {
        const o = try it.str(argv[1]);
        if (!std.mem.eql(u8, o, "-part")) return it.failCode("ZTCL URI OPTION", "bad option \"{s}\": must be -part", .{o});
        const w = try it.str(argv[2]);
        const got = std.meta.stringToEnum(uri.Set, w) orelse .form;
        if (got == .form) return it.failCode("ZTCL URI PART", "bad part \"{s}\": must be path, query, fragment, userinfo, or all", .{w});
        set = got;
    }
    const s = try utf8(it, argv[argv.len - 1]);
    try pay(it, s.len);
    var out: std.ArrayList(u8) = .empty;
    try uri.escape(it.alloc(), &out, s, set);
    return .{ .str = try out.toOwnedSlice(it.alloc()) };
}

fn unescape(it: *Interp, s: []const u8, plus: bool) Error!Value {
    var out: std.ArrayList(u8) = .empty;
    var at: usize = 0;
    uri.unescape(it.alloc(), &out, s, plus, &at) catch |e| switch (e) {
        error.BadUri => return it.failCode("ZTCL URI ESCAPE", "bad percent escape \"{s}\"", .{uri.escapeText(s, at)}),
        error.OutOfMemory => return error.OutOfMemory,
    };
    if (!std.unicode.utf8ValidateSlice(out.items)) return it.failCode("ZTCL URI UTF8", "the percent escapes are not UTF-8", .{});
    return .{ .str = try out.toOwnedSlice(it.alloc()) };
}

fn cmdUnescape(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("ztcl::uri unescape string");
    const s = try utf8(it, argv[1]);
    try pay(it, s.len);
    return unescape(it, s, false);
}

fn cmdQueryParse(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("ztcl::uri query parse string");
    const s = try utf8(it, argv[1]);
    try pay(it, s.len);
    const a = it.alloc();
    var kv: std.ArrayList(Value) = .empty;
    var fields = std.mem.splitScalar(u8, s, '&');
    while (fields.next()) |field| {
        if (field.len == 0) continue;
        const eq = std.mem.indexOfScalar(u8, field, '=') orelse field.len;
        try kv.append(a, try unescape(it, field[0..eq], true));
        try kv.append(a, try unescape(it, field[@min(eq + 1, field.len)..], true));
        if (kv.items.len % 4096 == 0) {
            try it.spendUnits(2048);
            try it.memCheck();
        }
    }
    try it.spendUnits(kv.items.len % 4096 / 2);
    return value.newList(a, kv.items);
}

fn cmdQueryFormat(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("ztcl::uri query format list");
    const items = try pairs(it, argv[1]);
    const a = it.alloc();
    var out: std.ArrayList(u8) = .empty;
    var n: usize = 0;
    for (items, 0..) |v, i| {
        if (i > 0) try out.append(a, if (i % 2 == 0) '&' else '=');
        const s = try utf8(it, v);
        n += s.len;
        try uri.escape(a, &out, s, .form);
    }
    try pay(it, n);
    try it.spendUnits(items.len / 2);
    return .{ .str = try out.toOwnedSlice(a) };
}
