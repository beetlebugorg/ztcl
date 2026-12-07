//! The module `ztcl::template`: templates in the style of Handlebars.
//!
//! The parse and the code generation are Zig (`parse.zig`, `gen.zig`).
//! The Tcl commands of the package are the thin layer of
//! `template.tcl`: they keep the cache of compiled procs, the partials,
//! the options of `build`, and the files. They call one native command:
//!
//!     ztcl::template::_body TEXT HELPERS ?NS? ?PARTIALS?
//!
//! It gives the body of the Tcl proc of the template TEXT. HELPERS is a
//! dict of the helpers that exist when the template compiles: the name
//! and the command. NS is the namespace of a built file, or empty for a
//! proc in memory. With PARTIALS, the list of the partials that exist,
//! the proc calls these helpers and partials directly (`gen.Gen.direct`). A bad template is an error with the code `ZTCL TEMPLATE`.
//! The procs need the runtime of `rt.tcl`
//! (`src/template/rt.tcl`, the module `ztcl::template::rt`), which a built file can carry with it.
//!
//! `ztcl::template::esc` is the escape of `{{x}}` in a compiled template:
//! it tests 16 bytes at a time with a vector compare of the seven bytes.
//!
//! The module needs no capability. Each call costs one compute unit for
//! each 256 bytes of the template.
//!
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("../interp.zig");
const mods = @import("../modules.zig");
const parse = @import("parse.zig");
const gen = @import("gen.zig");

const Interp = interp.Interp;
const Value = interp.Value;
const Cmd = interp.Cmd;
const Error = interp.Error;

const modules_list = [_]mods.Module{ .{
    .name = "ztcl::template::rt",
    .version = "1.0",
    .script = @embedFile("rt.tcl"),
}, .{
    .name = "ztcl::template",
    .version = "1.0",
    .install = install,
    .script = @embedFile("template.tcl"),
} };

pub const modules: []const mods.Module = &modules_list;

fn install(it: *Interp) Error!void {
    try it.register("ztcl::template::_body", cmdBody);
    try it.register("ztcl::template::esc", cmdEsc);
}

/// The HTML entity of each byte that `{{x}}` escapes, or null.
fn entity(c: u8) ?[]const u8 {
    return switch (c) {
        '&' => "&amp;",
        '<' => "&lt;",
        '>' => "&gt;",
        '"' => "&quot;",
        '\'' => "&#x27;",
        '`' => "&#x60;",
        '=' => "&#x3D;",
        else => null,
    };
}

const V = @Vector(16, u8);

/// A mask of the bytes of `v` that `{{x}}` escapes: bit i for byte i.
inline fn specials(v: V) u16 {
    var m: u16 = 0;
    inline for ("&<>\"'`=") |c| m |= @as(u16, @bitCast(v == @as(V, @splat(c))));
    return m;
}

/// The index of the first byte of `s` at or after `from` that `{{x}}`
/// escapes, or s.len. It tests 16 bytes at a time.
fn nextSpecial(s: []const u8, from: usize) usize {
    var i = from;
    while (i + 16 <= s.len) : (i += 16) {
        const m = specials(s[i..][0..16].*);
        if (m != 0) return i + @ctz(m);
    }
    while (i < s.len) : (i += 1) if (entity(s[i]) != null) return i;
    return s.len;
}

/// ztcl::template::esc TEXT: TEXT with the escapes of `{{x}}`, the same
/// as the `string map` of a built file. A text with nothing to escape is
/// the same value, with no copy. The runs between the escaped bytes go
/// in with one copy each.
fn cmdEsc(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("ztcl::template::esc text");
    const s = try it.str(argv[1]);
    var at = nextSpecial(s, 0);
    if (at == s.len) return argv[1];
    const a = it.alloc();
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    try out.ensureTotalCapacity(a, s.len + 16);
    var from: usize = 0;
    while (at < s.len) {
        try out.appendSlice(a, s[from..at]);
        try out.appendSlice(a, entity(s[at]).?);
        from = at + 1;
        at = nextSpecial(s, from);
    }
    try out.appendSlice(a, s[from..]);
    return .{ .str = try out.toOwnedSlice(a) };
}

fn cmdBody(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 3 or argv.len > 5) return it.wrongArgs("ztcl::template::_body text helpers ?ns? ?partials?");
    const text = try it.str(argv[1]);
    try it.spendUnits(text.len / 256 + 1);
    var arena: std.heap.ArenaAllocator = .init(it.alloc());
    defer arena.deinit();
    const a = arena.allocator();
    const pairs = try it.list(argv[2]);
    if (pairs.len % 2 != 0) return it.failCode("ZTCL TEMPLATE", "the helpers are not a dict", .{});
    const helpers = try a.alloc(gen.Helper, pairs.len / 2);
    for (helpers, 0..) |*h, i| h.* = .{ .name = try it.str(pairs[2 * i]), .cmd = try it.str(pairs[2 * i + 1]) };
    var partials: []const []const u8 = &.{};
    if (argv.len == 5) {
        const ps = try it.list(argv[4]);
        const out = try a.alloc([]const u8, ps.len);
        for (out, ps) |*o, p| o.* = try it.str(p);
        partials = out;
    }
    var d: parse.Diag = .{};
    var g: gen.Gen = .{
        .a = a,
        .d = &d,
        .ns = if (argv.len >= 4) try it.str(argv[3]) else "",
        .helpers = helpers,
        .partials = partials,
        .direct = argv.len == 5,
    };
    const body = g.body(text) catch |e| switch (e) {
        error.Template => return it.failCode("ZTCL TEMPLATE", "{s}", .{d.msg}),
        error.OutOfMemory => return error.OutOfMemory,
    };
    return .{ .str = try it.alloc().dupe(u8, body) };
}

test "template esc: the vector scan finds the same byte as a byte loop" {
    var prng = std.Random.DefaultPrng.init(42);
    const r = prng.random();
    const pool = "ab&<>\"'`=xyz\xc3\xa9 ";
    var buf: [80]u8 = undefined;
    for (0..4000) |_| {
        const n = r.uintLessThan(usize, buf.len);
        for (buf[0..n]) |*c| c.* = if (r.uintLessThan(u8, 6) == 0) pool[r.uintLessThan(usize, pool.len)] else 'q';
        const from = if (n == 0) 0 else r.uintLessThan(usize, n);
        var want: usize = n;
        for (from..n) |i| if (entity(buf[i]) != null) {
            want = i;
            break;
        };
        try std.testing.expectEqual(want, nextSpecial(buf[0..n], from));
    }
}
