//! The module `ztcl::template`: templates in the style of Handlebars.
//!
//! The parse and the code generation are Zig (`parse.zig`, `gen.zig`).
//! The Tcl commands of the package are the thin layer of
//! `template.tcl`: they keep the cache of compiled procs, the partials,
//! the options of `build`, and the files. They call one native command:
//!
//!     ztcl::template::_body TEXT HELPERS ?NS?
//!
//! It gives the body of the Tcl proc of the template TEXT. HELPERS is the
//! list of the names of the helpers that exist when the template
//! compiles, and NS is the namespace of a built file, or empty for a proc
//! in memory. A bad template is an error with the code `ZTCL TEMPLATE`.
//! The procs need the runtime of `rt.tcl`
//! (`src/template/rt.tcl`, the module `ztcl::template::rt`), which a built file can carry with it.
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
}

const Known = struct {
    names: []const Value,
    it: *Interp,

    fn has(ctx: ?*anyopaque, name: []const u8) bool {
        const k: *Known = @ptrCast(@alignCast(ctx.?));
        for (k.names) |v| {
            const s = k.it.str(v) catch return false;
            if (std.mem.eql(u8, s, name)) return true;
        }
        return false;
    }
};

fn cmdBody(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 3 or argv.len > 4) return it.wrongArgs("ztcl::template::_body text helpers ?ns?");
    const text = try it.str(argv[1]);
    try it.spendUnits(text.len / 256 + 1);
    var known: Known = .{ .names = try it.list(argv[2]), .it = it };
    var arena: std.heap.ArenaAllocator = .init(it.alloc());
    defer arena.deinit();
    var d: parse.Diag = .{};
    var g: gen.Gen = .{
        .a = arena.allocator(),
        .d = &d,
        .ns = if (argv.len == 4) try it.str(argv[3]) else "",
        .known = Known.has,
        .known_ctx = &known,
    };
    const body = g.body(text) catch |e| switch (e) {
        error.Template => return it.failCode("ZTCL TEMPLATE", "{s}", .{d.msg}),
        error.OutOfMemory => return error.OutOfMemory,
    };
    return .{ .str = try it.alloc().dupe(u8, body) };
}
