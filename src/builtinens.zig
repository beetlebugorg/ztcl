//! The built-in ensembles of Tcl (ztcl#1492). In Tcl, `dict`, `string`,
//! `info`, and the other commands with subcommands are namespace
//! ensembles over commands such as `::tcl::dict::get`, and a script can
//! read and change their maps: tkchat adds `dict getwithdefault` with
//! `namespace ensemble configure ::dict -map`.
//!
//! In ztcl each of these commands stays one native command, so the
//! bytecode inlines `dict get` and the others. `builtinens_table.zig`
//! has the ensembles of Tcl 8.6 and 9.1, as `tools/gen/ensembles.tcl` reads
//! them from tclsh: the name, the namespace, the map, and the words of
//! ztcl that each one stands for (`dict`, or `binary encode` for
//! `::tcl::binary::encode`).
//!
//! - `register` notes the native function of each command of the table
//!   that the interpreter has, such as `dict` (`Interp.ens_base`). A
//!   command with that function, under any name, is the built-in
//!   ensemble: `namespace ensemble exists` gives 1, and `configure`
//!   reads the map of the table.
//! - The commands of the maps, such as `::tcl::dict::get`, are made the
//!   first time that a script names one of them, or a missing command
//!   in one of their namespaces (`Interp.commandKey`), and when a
//!   script configures a built-in ensemble. So a run that does not use
//!   them pays nothing. Each one calls the native command with its words
//!   and the arguments: `::tcl::dict::get d k` runs `dict get d k`.
//! - `namespace ensemble configure` with an option turns the command
//!   into an ensemble of `ns.zig` with the map of the table. Then the
//!   command is no longer the native one, so the guard of the bytecode
//!   (`vm_guard.recheck`) takes the slow path, and a call goes through the map.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("interp/interp.zig");
const Interp = interp.Interp;
const Value = @import("value.zig").Value;
const Error = interp.Error;
const Cmd = interp.Cmd;
const table = @import("builtinens_table.zig");

pub const Ens = table.Ens;
pub const Target = table.Target;

/// The commands of ztcl whose ensembles the table has, as
/// `tools/gen/ensembles.tcl` lists them.
pub const bases = [_][]const u8{ "array", "binary", "chan", "clock", "dict", "encoding", "file", "info", "namespace", "string", "tcl::prefix", "zipfs" };

const base_map = std.StaticStringMap(u8).initComptime(blk: {
    var kvs: [bases.len]struct { []const u8, u8 } = undefined;
    for (bases, 0..) |b, i| kvs[i] = .{ b, i };
    break :blk kvs;
});

/// The index in `bases` of a command name, or null.
pub fn baseIndex(name: []const u8) ?u8 {
    return base_map.get(name);
}

fn ensembles(it: *const Interp) []const Ens {
    return if (it.tcl == .v8_6) &table.ens_8_6 else &table.ens_9_1;
}

fn targets(it: *const Interp) []const Target {
    return if (it.tcl == .v8_6) &table.targets_8_6 else &table.targets_9_1;
}

fn eqlWords(a: []const []const u8, b: []const []const u8) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| if (!std.mem.eql(u8, x, y)) return false;
    return true;
}

fn byWords(it: *const Interp, words: []const []const u8) ?*const Ens {
    for (ensembles(it)) |*e| if (eqlWords(e.words, words)) return e;
    return null;
}

/// The built-in ensemble of the Tcl release in use that the command `c`
/// is, or null: the native command of a base, or a command of a map that
/// is an ensemble in Tcl, such as `::tcl::binary::encode`.
pub fn of(it: *const Interp, c: *const interp.Command) ?*const Ens {
    if (c.impl != .native) return null;
    const f = c.impl.native;
    if (f == &subCall) {
        const t: *const Target = @ptrCast(@alignCast(c.ctx orelse return null));
        return byWords(it, t.words);
    }
    for (it.ens_base, 0..) |g, i| if (g) |gf| if (gf == f) return byWords(it, &.{bases[i]});
    return null;
}

/// The words that a call of the built-in ensemble `c` stands for in Tcl:
/// `::tcl::string::length abc` for `string length abc`. Null when `c` is
/// no such ensemble or has no such subcommand.
pub fn mapped(it: *Interp, c: *const interp.Command, argv: []const Value) Error!?[]const Value {
    if (argv.len < 2) return null;
    const e = of(it, c) orelse return null;
    const sub = try it.str(argv[1]);
    var hit: ?[]const u8 = null;
    for (e.map) |m| {
        if (std.mem.eql(u8, m[0], sub)) {
            hit = m[1];
            break;
        }
        if (!e.prefixes or sub.len == 0 or !std.mem.startsWith(u8, m[0], sub)) continue;
        if (hit != null) return null;
        hit = m[1];
    }
    const words = try it.alloc().dupe(Value, argv[1..]);
    words[0] = .{ .str = try std.mem.concat(it.alloc(), u8, &.{ "::", hit orelse return null }) };
    return words;
}

const known = std.StaticStringMap(void).initComptime(blk: {
    var kvs: [table.names.len]struct { []const u8 } = undefined;
    for (table.names, 0..) |n, i| kvs[i] = .{n};
    break :blk kvs;
});

fn knownName(full: []const u8) bool {
    if (known.has(full)) return true;
    const i = std.mem.lastIndexOf(u8, full, "::") orelse return false;
    return known.has(full[0..i]);
}

/// True when the name of a missing command can be a command of a map:
/// a command of a map, or a name in a namespace of one, such as
/// `::tcl::dict::getwithdefault`, from the global namespace or from the
/// current one.
pub fn wanted(it: *const Interp, name: []const u8) bool {
    const n = std.mem.trimStart(u8, name, ":");
    if (knownName(n)) return true;
    if (name.len >= 2 and name[0] == ':' and name[1] == ':') return false;
    if (it.ns.len == 0 or it.ns.len + 2 + n.len > 256) return false;
    var buf: [256]u8 = undefined;
    const full = std.fmt.bufPrint(&buf, "{s}::{s}", .{ it.ns, n }) catch return false;
    return knownName(full);
}

/// Notes that `interp hide` hid (or `interp expose` gave back) the
/// command `c`. When `c` is the command of a base, the commands of its map
/// fail while it is hidden. tclsh keeps them; the sandbox does not, so a
/// hidden `file` leaves no way to `::tcl::file::delete`.
pub fn noteHidden(it: *Interp, c: *const interp.Command, on: bool) void {
    for (it.ens_cmd, 0..) |b, i| if (b == c) {
        it.ens_hidden[i] = on;
    };
}

/// Notes that a script replaces or removes the command `c`. When `c` is a
/// command of a map, such as `::tcl::info::loaded`, a call of the
/// ensemble must reach what now has its name, as in Tcl, where `info
/// loaded` goes through the map. So the base (`info`), and each
/// ensemble of a map between the base and `c` (`::tcl::binary::encode`
/// for `::tcl::binary::encode::base64`), becomes an ensemble of
/// `ns.zig`, as `namespace ensemble configure` makes it.
pub fn replaced(it: *Interp, c: *const interp.Command) Error!void {
    if (c.impl != .native or c.impl.native != &subCall) return;
    try replacedTarget(it, @ptrCast(@alignCast(c.ctx orelse return)));
}

/// Notes that a script makes a command named `name`, which can replace
/// a command of a map (`replaced`), made or not yet made.
pub fn defining(it: *Interp, name: []const u8) Error!void {
    if (!it.ens_made and wanted(it, name)) try make(it);
    if (it.commands.get(std.mem.trimStart(u8, name, ":"))) |old| try replaced(it, old);
}

fn replacedTarget(it: *Interp, t: *const Target) Error!void {
    const ns = @import("ns.zig");
    const base = baseIndex(t.words[0]) orelse return;
    if (it.ens_cmd[base]) |b| _ = try ns.builtinEnsemble(it, @constCast(b), true);
    var k: usize = 2;
    while (k < t.words.len) : (k += 1) {
        for (targets(it)) |*o| {
            if (!eqlWords(o.words, t.words[0..k])) continue;
            const m = it.commands.get(o.name) orelse continue;
            if (m.impl == .native and m.impl.native == &subCall) _ = try ns.builtinEnsemble(it, m, true);
        }
    }
}

/// Makes the commands of the maps of the Tcl release in use, one time:
/// each one whose base the interpreter has and whose name no command
/// has.
pub fn make(it: *Interp) Error!void {
    if (it.ens_made) return;
    it.ens_made = true;
    var taken: std.ArrayList(*const Target) = .empty;
    for (targets(it)) |*t| {
        const base = baseIndex(t.words[0]) orelse continue;
        if (it.ens_base[base] == null) continue;
        if (it.commands.contains(t.name)) {
            // A script made this command first, such as a proc
            // `::tcl::info::loaded`: the ensemble calls it.
            try taken.append(it.alloc(), t);
            continue;
        }
        if (std.mem.lastIndexOf(u8, t.name, "::")) |i| _ = try it.internNs(t.name[0..i]);
        const c = try it.alloc().create(interp.Command);
        c.* = .{ .name = t.name, .impl = .{ .native = subCall }, .ctx = @ptrCast(@constCast(t)) };
        try it.commands.put(it.alloc(), t.name, c);
    }
    it.epoch += 1;
    for (taken.items) |t| try replacedTarget(it, t);
}

/// True when `c` is the command that `make` made for the words `words`,
/// and the base command of its first word is the native `base`.
pub fn isOriginalSub(it: *const Interp, c: *const interp.Command, words: []const []const u8, base: interp.NativeFn) bool {
    if (c.impl != .native or c.impl.native != &subCall) return false;
    const t: *const Target = @ptrCast(@alignCast(c.ctx.?));
    if (t.words.len != words.len) return false;
    for (t.words, words) |x, y| if (!std.mem.eql(u8, x, y)) return false;
    const i = baseIndex(words[0]) orelse return false;
    const f = it.ens_base[i] orelse return false;
    return f == base and !it.ens_hidden[i];
}

/// A command of a map: runs the native command of its base with its
/// words and the arguments. The call site of the bytecode goes with
/// other words, so the native command gets none.
fn subCall(it: *Interp, argv: []const Value, site: ?*Cmd) Error!Value {
    const name = try it.str(argv[0]);
    // A hidden command is not in the table (namespace-7.7).
    const self = it.findCommand(name) orelse it.hidden.get(name) orelse return it.fail("invalid command name \"{s}\"", .{name});
    // Under an execution trace, the original function of the command is
    // in its traces.
    const impl = if (self.traces) |tr| tr.orig orelse self.impl else self.impl;
    if (impl != .native or impl.native != &subCall) return it.fail("invalid command name \"{s}\"", .{name});
    const t: *const Target = @ptrCast(@alignCast(self.ctx.?));
    const f = it.ens_base[baseIndex(t.words[0]).?] orelse return it.fail("invalid command name \"{s}\"", .{name});
    if (it.ens_hidden[baseIndex(t.words[0]).?] and !safeFileSub(it, t)) return it.fail("invalid command name \"{s}\"", .{name});
    const words = try it.alloc().alloc(Value, t.words.len + argv.len - 1);
    for (t.words, 0..) |w, i| words[i] = .{ .str = w };
    @memcpy(words[t.words.len..], argv[1..]);
    // A body word of the call keeps its place for `info frame`, as the
    // body of the subcommand (`Interp.scriptOf`).
    it.sub_site = if (site) |c| .{ .cmd = c, .shift = @intCast(t.words.len - 1) } else null;
    defer it.sub_site = null;
    return f(it, words, null) catch |err| {
        if (err == error.TclError) try wrongArgsName(it, t.words, name);
        return err;
    };
}

/// True for a subcommand of a hidden `file` that a safe child keeps
/// under the rule of Tcl (`file_guard`): `::tcl::file::split` runs, and
/// `::tcl::file::isdirectory` does not (safe-15.1).
fn safeFileSub(it: *const Interp, t: *const Target) bool {
    if (!it.file_guard or t.words.len != 2 or !std.mem.eql(u8, t.words[0], "file")) return false;
    return !@import("child.zig").fileHidden(it, t.words[1]);
}

/// A `wrong # args` error of the native command names the command as
/// the script called it, as Tcl does: `::tcl::dict::get` gives
/// `should be "::tcl::dict::get dictionary ?key ...?"`, not `dict get`.
fn wrongArgsName(it: *Interp, words: []const []const u8, name: []const u8) Error!void {
    if (!std.mem.eql(u8, try it.str(it.err.code), "TCL WRONGARGS")) return;
    const msg = try it.str(it.result);
    const head = "wrong # args: should be \"";
    if (!std.mem.startsWith(u8, msg, head)) return;
    var rest = msg[head.len..];
    for (words, 0..) |w, i| {
        if (i > 0) {
            if (!std.mem.startsWith(u8, rest, " ")) return;
            rest = rest[1..];
        }
        if (!std.mem.startsWith(u8, rest, w)) return;
        rest = rest[w.len..];
    }
    if (rest.len > 0 and rest[0] != ' ' and rest[0] != '"') return;
    it.result = .{ .str = try std.mem.concat(it.alloc(), u8, &.{ head, name, rest }) };
}

test "builtinens: each target names a base, and each ensemble of a map has a target" {
    for ([_][]const Ens{ &table.ens_8_6, &table.ens_9_1 }, [_][]const Target{ &table.targets_8_6, &table.targets_9_1 }) |ens, tgts| {
        for (tgts) |t| try std.testing.expect(baseIndex(t.words[0]) != null);
        for (ens) |e| {
            try std.testing.expect(baseIndex(e.words[0]) != null);
            if (e.words.len == 1) continue;
            const found = for (tgts) |t| {
                if (std.mem.eql(u8, t.name, e.name)) break true;
            } else false;
            try std.testing.expect(found);
        }
    }
}
