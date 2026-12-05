//! The built-in ensembles of Tcl (ztcl#1492). In Tcl, `dict`, `string`,
//! `info`, and the other commands with subcommands are namespace
//! ensembles over commands such as `::tcl::dict::get`, and a script can
//! read and change their maps: tkchat adds `dict getwithdefault` with
//! `namespace ensemble configure ::dict -map`.
//!
//! In ztcl each of these commands stays one native command, so the
//! bytecode inlines `dict get` and the others. `builtinens_table.zig`
//! has the ensembles of Tcl 8.6 and 9.1, as `tools/ensembles.tcl` reads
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
//!   (`vm.recheck`) takes the slow path, and a call goes through the map.
//!
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("interp.zig");
const Interp = interp.Interp;
const Value = @import("value.zig").Value;
const Error = interp.Error;
const Cmd = interp.Cmd;
const table = @import("builtinens_table.zig");

pub const Ens = table.Ens;
pub const Target = table.Target;

/// The commands of ztcl whose ensembles the table has, as
/// `tools/ensembles.tcl` lists them.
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

/// True when `interp hide` hid the native command `f` of a base: then
/// the commands of its map are gone too, as in a safe interp of tclsh.
/// The base is the native command or, after a change of its map, the
/// ensemble with the name of the base.
fn hidden(it: *const Interp, base: usize, f: interp.NativeFn) bool {
    var iter = it.hidden.valueIterator();
    while (iter.next()) |c| {
        if (c.*.impl == .native and c.*.impl.native == f) return true;
        if (std.mem.eql(u8, std.mem.trimStart(u8, c.*.name, ":"), bases[base])) return true;
    }
    return false;
}

/// Makes the commands of the maps of the Tcl release in use, one time:
/// each one whose base the interpreter has and whose name no command
/// has.
pub fn make(it: *Interp) Error!void {
    if (it.ens_made) return;
    it.ens_made = true;
    for (targets(it)) |*t| {
        const base = baseIndex(t.words[0]) orelse continue;
        const f = it.ens_base[base] orelse continue;
        if (hidden(it, base, f) or it.commands.contains(t.name)) continue;
        if (std.mem.lastIndexOf(u8, t.name, "::")) |i| _ = try it.internNs(t.name[0..i]);
        const c = try it.alloc().create(interp.Command);
        c.* = .{ .name = t.name, .impl = .{ .native = subCall }, .ctx = @ptrCast(@constCast(t)) };
        try it.commands.put(it.alloc(), t.name, c);
    }
    it.epoch += 1;
}

/// A command of a map: runs the native command of its base with its
/// words and the arguments. The call site of the bytecode goes with
/// other words, so the native command gets none.
fn subCall(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    const name = try it.str(argv[0]);
    const self = it.findCommand(name) orelse return it.fail("invalid command name \"{s}\"", .{name});
    if (self.impl != .native or self.impl.native != &subCall) return it.fail("invalid command name \"{s}\"", .{name});
    const t: *const Target = @ptrCast(@alignCast(self.ctx.?));
    const f = it.ens_base[baseIndex(t.words[0]).?] orelse return it.fail("invalid command name \"{s}\"", .{name});
    if (hidden(it, baseIndex(t.words[0]).?, f)) return it.fail("invalid command name \"{s}\"", .{name});
    const words = try it.alloc().alloc(Value, t.words.len + argv.len - 1);
    for (t.words, 0..) |w, i| words[i] = .{ .str = w };
    @memcpy(words[t.words.len..], argv[1..]);
    return f(it, words, null) catch |err| {
        if (err == error.TclError) try wrongArgsName(it, t.words, name);
        return err;
    };
}

/// A `wrong # args` error of the native command names the command as
/// the script called it, as Tcl does: `::tcl::dict::get` gives
/// `should be "::tcl::dict::get dictionary ?key ...?"`, not `dict get`.
fn wrongArgsName(it: *Interp, words: []const []const u8, name: []const u8) Error!void {
    if (!std.mem.eql(u8, try it.str(it.error_code), "TCL WRONGARGS")) return;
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
