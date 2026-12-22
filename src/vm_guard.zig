//! The guard of the inline forms of the bytecode (`vm.zig`).
//!
//! A compiled body runs a core command such as `set` or `lindex` inline
//! only while the name is the original command. The guard compares the
//! epoch of the interpreter with the last epoch that passed the check.
//! After a change, `recheck` looks up each inlined name: in the global
//! namespace, and in the namespaces that the current code reaches.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("interp/interp.zig");
const cmds = @import("cmds.zig");
const Interp = interp.Interp;

const inline_names = [_][]const u8{
    "set",     "incr",   "expr",     "if",       "while",   "for",
    "foreach", "return", "break",    "continue", "lappend", "dict",
    "append",  "lindex", "llength",  "string",   "switch",  "lassign",
    "lset",    "lmap",   "lreplace", "linsert",  "info",    "lrange",
    "global",
};

/// True when a core command changed: the guard then jumps to the
/// general path, and uses no step.
pub inline fn guardJumps(it: *Interp) bool {
    const jumps = it.epoch != it.safe_epoch and !recheck(it);
    if (comptime interp.check_caches) {
        if (!jumps and !freshSafe(it)) std.debug.panic("check-caches: an inline form runs, but a core command changed (safe_epoch {d}, epoch {d})", .{ it.safe_epoch, it.epoch });
    }
    return jumps;
}

/// `-Dcheck-caches`: the condition of `recheck` with no epoch.
fn freshSafe(it: *Interp) bool {
    if (!baseSafe(it)) return false;
    return !(it.commands.shadowCount() != 0 and findShadow(it));
}

/// True when each inlined name is the original core command, in the
/// global namespace, and the current namespace reaches no other command
/// of the same name. Runs one time for each change of the epoch, and
/// one time after each change of the namespace while a namespace has a
/// command with an inlined name (`Interp.setNs`).
///
/// The check has two parts. The global part does one lookup for each
/// inlined name, and runs one time for each epoch (`base_epoch`). The
/// part of the namespace runs only when the command table has a key in
/// a namespace with an inlined name. It looks up each inlined name in
/// the current namespace and in each namespace of its path, the same
/// places as the lookup of a command (`Interp.resolveKey`). A command
/// such as `::foo::string` thus turns off the inline forms only for code
/// that runs in `::foo`, or in a namespace with `::foo` in its path.
fn recheck(it: *Interp) bool {
    if (it.unsafe_epoch == it.epoch or it.ns_unsafe_epoch == it.epoch) return false;
    if (it.base_epoch != it.epoch) {
        if (!baseSafe(it)) {
            it.unsafe_epoch = it.epoch;
            return false;
        }
        it.base_epoch = it.epoch;
    }
    if (it.commands.shadowCount() != 0 and shadowReached(it)) {
        it.ns_unsafe_epoch = it.epoch;
        return false;
    }
    it.safe_epoch = it.epoch;
    return true;
}

/// The global part of `recheck`.
fn baseSafe(it: *Interp) bool {
    if (it.traces.strict != 0 or it.no_inline) return false;
    inline for (inline_names) |name| {
        const c = it.commands.get(name);
        const original = c != null and c.?.impl == .native and c.?.impl.native == comptime cmds.coreFn(name).?;
        if (!original) {
            // The one inline form of `info` is `info exists`. A change of
            // the map of the ensemble `info` that keeps its `exists`, such
            // as the `loaded` of ztk, keeps each inline form. Else each
            // loop of the program ran on the general path, and a precise
            // build then reached no collection in a loop (ztcl#2316).
            if (comptime !std.mem.eql(u8, name, "info")) return false;
            if (c == null or !@import("ns.zig").keepsInfoExists(it, c.?)) return false;
        }
    }
    return true;
}

/// True when the current namespace, or a namespace of its path, has a
/// command with an inlined name. The interpreter keeps the last two
/// results (`Interp.shadow_seen`).
fn shadowReached(it: *Interp) bool {
    if (it.ns.len == 0 and it.spaces.path_count == 0) return false;
    for (&it.shadow_seen) |*e| {
        if (e.epoch == it.epoch and e.len == it.ns.len and e.ns == it.ns.ptr) return e.reached;
    }
    const reached = findShadow(it);
    it.shadow_seen[it.shadow_next] = .{ .ns = it.ns.ptr, .len = it.ns.len, .epoch = it.epoch, .reached = reached };
    it.shadow_next +%= 1;
    return reached;
}

/// `shadowReached` with no cache.
fn findShadow(it: *Interp) bool {
    if (it.ns.len != 0 and spaceShadows(it, it.ns)) return true;
    if (it.nsPath(it.ns)) |path| {
        for (path) |space| if (space.len != 0 and spaceShadows(it, space)) return true;
    }
    return false;
}

const longest_inline = blk: {
    var n: usize = 0;
    for (inline_names) |name| n = @max(n, name.len);
    break :blk n;
};

/// True when the namespace `space` has a command with an inlined name.
/// A name too long for the buffer counts as a shadow.
fn spaceShadows(it: *Interp, space: []const u8) bool {
    var buf: [256]u8 = undefined;
    if (space.len + 2 + longest_inline > buf.len) return true;
    @memcpy(buf[0..space.len], space);
    buf[space.len] = ':';
    buf[space.len + 1] = ':';
    const at = space.len + 2;
    inline for (inline_names) |name| {
        @memcpy(buf[at..][0..name.len], name);
        const key = buf[0 .. at + name.len];
        if (it.commands.get(key)) |c| {
            if (interp.Commands.shadowOf(key, c)) return true;
        }
    }
    return false;
}

/// The inlined names as a table that compares only the names of the
/// same length.
const inline_table = blk: {
    var pairs: [inline_names.len]struct { []const u8 } = undefined;
    for (inline_names, 0..) |n, k| pairs[k] = .{n};
    break :blk std.StaticStringMap(void).initComptime(pairs);
};

/// For each byte, a bit for each length of an inlined name that ends
/// with the byte.
pub const inline_lens: [256]u16 = blk: {
    var t: [256]u16 = @splat(0);
    for (inline_names) |n| t[n[n.len - 1]] |= 1 << n.len;
    break :blk t;
};

pub fn isInlineName(s: []const u8) bool {
    return inline_table.has(s);
}
