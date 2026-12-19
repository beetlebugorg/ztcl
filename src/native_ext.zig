//! The native extensions of a project: commands in Rust or Go that
//! `ztcl build` links into the runtime (ztcl#2379,
//! docs/project-commands.md).
//!
//! Only `libztcl-runtime.a` (`zig build runtime-lib`, build option
//! `native_ext`) has this file. `ztcl build` links that library with the
//! archive of each language and a table, `ztcl_native_langs`, with
//! `ztcl_native_nlangs` entries (the crate that `ztcl build` writes in
//! `build/ext/native` has it, and cargo links the program): the name of the language, its init
//! function, and its dispatch function. The table is the only symbol
//! that the runtime needs from the link, so the library has no symbol of
//! Rust or Go.
//!
//! The script `ext/load.tcl` of the payload calls
//! `::ztcl::native::init LANG INDEX` in the namespace of each extension.
//! The init function of LANG registers the commands of the extension
//! INDEX: it calls `ztcl_native_cmd_create` with the id of each command
//! and its name, qualified with `namespace current` as in the wasm mode.
//! A call of the command calls the dispatch function of its language with
//! the id and the words as text. `ztcl_native_eval` runs a script in the
//! current frame. Text crosses as the modified UTF-8 of Tcl (U+0000 is
//! C0 80), as in the wasm mode.
//!
//! The code of a native extension runs in the process with no sandbox
//! and no limit, as `exec` does: a project turns it on with
//! `allow {native}`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("interp/interp.zig");
const Interp = interp.Interp;
const Error = interp.Error;
const Value = @import("value.zig").Value;
const zside = @import("cext/zside.zig");

/// True in `libztcl-runtime.a`.
pub const on = @hasDecl(@import("build_options"), "native_ext") and @import("build_options").native_ext;

/// A text of the boundary.
pub const Text = extern struct { ptr: ?[*]const u8 = null, len: usize = 0 };

/// A language of the link.
pub const Lang = extern struct {
    name: [*:0]const u8,
    init: *const fn (ip: *anyopaque, index: u32) callconv(.c) c_int,
    dispatch: *const fn (ip: *anyopaque, id: u32, argc: u32, argv: [*]const Text, out: *Text) callconv(.c) c_int,
};

extern const ztcl_native_langs: Lang;
extern const ztcl_native_nlangs: c_uint;

fn langs() []const Lang {
    // A build with no table, such as the unit tests, has no language.
    if (comptime !on) return &.{};
    const p: [*]const Lang = @ptrCast(&ztcl_native_langs);
    return p[0..ztcl_native_nlangs];
}

/// The language of the init or the command that runs: a command that an
/// extension registers is a command of its language.
var current: u32 = 0;
/// The text of the last result of `ztcl_native_eval`.
var reply: std.ArrayList(u8) = .empty;

const Target = struct { lang: u32, id: u32 };

// The functions that the extensions call, only in the library: a build
// with no extension has no table to link.
comptime {
    if (on) {
        @export(&cmdCreate, .{ .name = "ztcl_native_cmd_create" });
        @export(&eval, .{ .name = "ztcl_native_eval" });
    }
}

/// Adds `::ztcl::native::init` to `it`.
pub fn register(it: *Interp) Error!void {
    try it.register("::ztcl::native::init", cmdInit);
}

/// `::ztcl::native::init LANG INDEX`
fn cmdInit(it: *Interp, argv: []const Value, _: ?*interp.Cmd) Error!Value {
    if (argv.len != 3) return it.wrongArgs("::ztcl::native::init lang index");
    const name = try it.str(argv[1]);
    const index = try it.int(argv[2]);
    if (index < 0 or index > std.math.maxInt(u32)) return it.fail("bad index \"{d}\"", .{index});
    for (langs(), 0..) |l, k| {
        if (!std.mem.eql(u8, std.mem.span(l.name), name)) continue;
        const saved = current;
        current = @intCast(k);
        defer current = saved;
        if (l.init(it, @intCast(index)) != 0) return it.failCode("ZTCL NATIVE INIT", "the native extension {d} of {s} did not start", .{ index, name });
        return Value.empty;
    }
    return it.failCode("ZTCL NATIVE LANG", "no native extension of the language \"{s}\" is in this program", .{name});
}

/// A command of a native extension.
fn command(it: *Interp, argv: []const Value, call: ?*interp.Cmd) Error!Value {
    const site: ?*interp.Command = blk: {
        const c = call orelse break :blk null;
        const r = c.resolved orelse break :blk null;
        if (c.epoch != it.epoch or c.ns != it.ns.ptr or r.impl != .native or r.impl.native != &command) break :blk null;
        break :blk r;
    };
    const self = site orelse it.findCommand(try it.str(argv[0])) orelse return it.fail("invalid command name", .{});
    const t: *const Target = @ptrCast(@alignCast(self.ctx.?));
    const a = it.alloc();
    const words = try a.alloc(Text, argv.len);
    for (argv, words) |v, *w| {
        const s = try zside.toModified(it, try it.str(v));
        w.* = .{ .ptr = s.ptr, .len = s.len };
    }
    const saved = current;
    current = t.lang;
    defer current = saved;
    var out: Text = .{};
    const code = langs()[t.lang].dispatch(it, t.id, @intCast(words.len), words.ptr, &out);
    const text = try zside.fromModified(it, if (out.ptr) |p| p[0..out.len] else "", true);
    if (code == 0) return .{ .str = text };
    return it.fail("{s}", .{text});
}

/// Creates the command `name` with the id `id` of the language of the
/// init or the command that runs.
fn cmdCreate(ip: *anyopaque, id: u32, name: [*]const u8, len: usize) callconv(.c) c_int {
    const it: *Interp = @ptrCast(@alignCast(ip));
    const n = zside.fromModified(it, name[0..len], true) catch return 1;
    const t = it.alloc().create(Target) catch return 1;
    t.* = .{ .lang = current, .id = id };
    _ = zside.command(it, n, command, t) catch return 1;
    return 0;
}

/// Runs `script` in the current frame. `out` gets the result or the
/// error message, valid until the next call.
fn eval(ip: *anyopaque, script: [*]const u8, len: usize, out: *Text) callconv(.c) c_int {
    const it: *Interp = @ptrCast(@alignCast(ip));
    const code: c_int, const v: []const u8 = blk: {
        const t = zside.fromModified(it, script[0..len], true) catch break :blk .{ 1, "out of memory" };
        const r = it.scriptOfText(t) catch break :blk .{ 1, it.str(it.result) catch "out of memory" };
        const val = it.evalScript(r) catch break :blk .{ 1, it.str(it.result) catch "out of memory" };
        break :blk .{ 0, it.str(val) catch "out of memory" };
    };
    const m = zside.toModified(it, v) catch v;
    reply.clearRetainingCapacity();
    reply.appendSlice(std.heap.c_allocator, m) catch return 1;
    out.* = .{ .ptr = reply.items.ptr, .len = reply.items.len };
    return code;
}

test "the native extensions are absent by default" {
    const testing = std.testing;
    var it: Interp = undefined;
    try it.init(testing.allocator);
    defer it.deinit();
    try testing.expect(!on);
    try testing.expectEqualStrings("", try it.str(try it.eval("info commands ::ztcl::native::*")));
    // The runtime registers the command; with no table it has no language.
    try register(&it);
    try testing.expectError(error.TclError, it.eval("::ztcl::native::init rust 0"));
    try testing.expectEqualStrings("no native extension of the language \"rust\" is in this program", try it.str(it.result));
    try testing.expectError(error.TclError, it.eval("::ztcl::native::init rust -1"));
    try testing.expectEqualStrings("bad index \"-1\"", try it.str(it.result));
    try testing.expectError(error.TclError, it.eval("::ztcl::native::init rust"));
}
