//! The table of the commands of an interpreter: the names with their namespaces, the shadow entries, and the objects of TclOO.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const I = @import("interp.zig");
const Interp = I.Interp;
const std = @import("std");
const Allocator = std.mem.Allocator;
const value = @import("../value.zig");
const vm = @import("../vm.zig");
const Command = I.Command;
const removeTidy = I.removeTidy;
const host_margin: usize = 128;

pub const Commands = struct {
    /// The map keeps each key as a full name, with its leading "::", so
    /// a stored name reads as a name from the global namespace (#1905).
    /// The hash and the compare skip the leading "::", so a lookup takes
    /// either form with no copy, and each name gives back the key with
    /// no "::", as before.
    pub const Map = std.HashMapUnmanaged([]const u8, *Command, Ctx, std.hash_map.default_max_load_percentage);
    pub const Ctx = struct {
        pub fn hash(_: Ctx, k: []const u8) u64 {
            return std.hash.Wyhash.hash(0, bare(k));
        }
        pub fn eql(_: Ctx, x: []const u8, y: []const u8) bool {
            return std.mem.eql(u8, bare(x), bare(y));
        }
    };
    map: Map = .empty,
    /// The count of the commands of each namespace, by the name of the
    /// namespace without "::" ("" for the global namespace), for the
    /// fast path of `namespace delete` (`ns.NsIndex`). It is valid only
    /// when `per_ns_valid` is true.
    per_ns: std.StringHashMapUnmanaged(u32) = .empty,
    per_ns_valid: bool = false,
    /// The removes of `per_ns` since its last rehash (`removeTidy`).
    per_ns_removed: u32 = 0,
    /// The keys with "::" whose last part is an inlined name. It is
    /// valid only when `counted` is true.
    shadows: u32 = 0,
    counted: bool = false,
    /// A key that is not of the forms of the commands of an object,
    /// `oo::Obj<digits>` and `oo::Obj<digits>::NAME`, has the text "Obj".
    /// It never goes back to false. `Interp.addCommand` reads it.
    obj_text: bool = false,
    /// The count of keys `oo::Obj<digits>::NAME` with a NAME other than
    /// `my` and `myclass`. `Interp.siteNs` reads it.
    obj_ns_cmds: u32 = 0,
    /// The removals since the last rehash: each leaves a tombstone.
    removed: u32 = 0,
    /// The shared table of a safe child (#2554): the plain natives that
    /// each safe child of one parent has. No one changes it. A key of
    /// `map` hides the same key of `base`, and `gone` holds the keys of
    /// `base` that the child deleted. `hid` counts the keys of `base`
    /// that `map` or `gone` hides.
    base: ?*const Commands = null,
    gone: std.HashMapUnmanaged([]const u8, void, Ctx, std.hash_map.default_max_load_percentage) = .empty,
    hid: u32 = 0,
    /// The allocator of `gone`, set by `share`.
    gone_alloc: ?Allocator = null,
    /// The records of a shared table, one after the other: the place of a
    /// record is its bit in `seen`.
    records: []Command = &.{},
    /// During the setup of a safe child that starts from `base`: a set
    /// bit for each record of `base` that the child has. A command that
    /// equals its record of `base` needs no record in the heap of the
    /// child: 700 dead records left its pages half full (ztcl#2569).
    /// A key of `map` has no bit, so the bit alone answers for a record.
    /// `share` ends the setup, and `gone` takes the place of the bits.
    seen: []u64 = &.{},
    /// True while `register` can use a record of `base` (`adopt`).
    adopting: bool = false,

    pub const empty: Commands = .{};

    /// The name without its leading "::".
    pub fn bare(k: []const u8) []const u8 {
        return if (k.len >= 2 and k[0] == ':' and k[1] == ':') k[2..] else k;
    }

    /// True for a key with "::" whose last part is an inlined name. The
    /// test reads only the end of the key: for each length of an
    /// inlined name that ends with the last byte, it checks for "::"
    /// before that many bytes. The leading "::" of a key does not count.
    fn shadow(stored: []const u8) bool {
        const key = bare(stored);
        var lens = vm.inline_lens[if (key.len > 0) key[key.len - 1] else 0];
        while (lens != 0) : (lens &= lens - 1) {
            const k = @ctz(lens);
            if (key.len < k + 2) break;
            const at = key.len - k;
            if (key[at - 1] == ':' and key[at - 2] == ':') return vm.isInlineName(key[at..]);
        }
        return false;
    }

    /// `shadow` for a key and its command. A command of `tsv.zig` such
    /// as `tsv::set` is no shadow while its key is in the namespace
    /// `tsv`, so the inline forms stay on. Compiled code in the
    /// namespace `tsv` runs the core command.
    pub fn shadowOf(key: []const u8, c: *const Command) bool {
        if (!shadow(key)) return false;
        return !(c.tsv_op and std.mem.startsWith(u8, bare(key), "tsv::"));
    }

    /// The count of shadows. The first call reads each key.
    pub fn shadowCount(t: *Commands) u32 {
        if (!t.counted) {
            var n: u32 = 0;
            var iter = t.iterator();
            while (iter.next()) |e| {
                if (shadowOf(e.key_ptr.*, e.value_ptr.*)) n += 1;
            }
            t.shadows = n;
            t.counted = true;
        }
        return t.shadows;
    }

    pub fn count(t: *const Commands) u32 {
        const b = t.base orelse return t.map.count();
        return t.map.count() + b.map.count() - t.hid;
    }

    pub fn get(t: *const Commands, key: []const u8) ?*Command {
        if (t.map.get(key)) |c| return c;
        const b = t.base orelse return null;
        if (t.gone.count() != 0 and t.gone.contains(key)) return null;
        const c = b.map.get(key) orelse return null;
        return if (t.has(c)) c else null;
    }

    fn bitOf(b: *const Commands, c: *const Command) usize {
        return @divExact(@intFromPtr(c) - @intFromPtr(b.records.ptr), @sizeOf(Command));
    }

    /// False for a record of `base` that a child in its setup does not have.
    fn has(t: *const Commands, c: *const Command) bool {
        if (t.seen.len == 0) return true;
        const i = bitOf(t.base.?, c);
        return t.seen[i >> 6] >> @intCast(i & 63) & 1 != 0;
    }

    fn setSeen(t: *Commands, c: *const Command, on: bool) void {
        const i = bitOf(t.base.?, c);
        const m = @as(u64, 1) << @intCast(i & 63);
        if (on) t.seen[i >> 6] |= m else t.seen[i >> 6] &= ~m;
    }

    /// Starts the setup of a safe child from the shared table `b`. The
    /// child has none of its commands yet.
    pub fn startFrom(t: *Commands, a: Allocator, b: *const Commands) Allocator.Error!void {
        std.debug.assert(t.base == null and t.map.count() == 0);
        if (b.records.len == 0) return;
        t.seen = try a.alloc(u64, (b.records.len + 63) / 64);
        @memset(t.seen, 0);
        t.base = b;
        t.gone_alloc = a;
        t.hid = b.map.count();
        t.adopting = true;
    }

    /// Gives the child the command `name` from the shared table, when the
    /// record there is the same as a new one for `f`. False: the caller
    /// makes a record.
    pub fn adopt(t: *Commands, name: []const u8, f: I.NativeFn) bool {
        if (!t.adopting) return false;
        const bc = t.base.?.map.get(name) orelse return false;
        if (t.map.contains(name) or !same(&.{ .name = name, .impl = .{ .native = f } }, bc)) return false;
        if (t.has(bc)) return true;
        t.setSeen(bc, true);
        t.hid -= 1;
        // `share` counts again.
        t.counted = false;
        t.per_ns_valid = false;
        if (oddObjText(name)) t.obj_text = true;
        if (objNsExtra(name)) t.obj_ns_cmds += 1;
        return true;
    }

    /// The entry of `base` under `key` that `map` and `gone` do not hide.
    fn inBase(t: *const Commands, key: []const u8) ?Map.KV {
        const b = t.base orelse return null;
        if (t.gone.count() != 0 and t.gone.contains(key)) return null;
        if (t.map.contains(key)) return null;
        const e = b.map.getEntry(key) orelse return null;
        if (!t.has(e.value_ptr.*)) return null;
        return .{ .key = e.key_ptr.*, .value = e.value_ptr.* };
    }

    /// True when the command of `key` is an entry of the shared table:
    /// a change of the command copies it first (`Interp.ownCommand`).
    pub fn isShared(t: *const Commands, key: []const u8) bool {
        return t.inBase(key) != null;
    }

    /// The stored key of `key`, without its leading "::".
    pub fn getKey(t: *const Commands, key: []const u8) ?[]const u8 {
        return bare(t.fullKey(key) orelse return null);
    }

    /// The stored key of `key`: the full name, with "::".
    pub fn fullKey(t: *const Commands, key: []const u8) ?[]const u8 {
        if (t.map.getKey(key)) |k| return k;
        return (t.inBase(key) orelse return null).key;
    }

    pub fn contains(t: *const Commands, key: []const u8) bool {
        return t.get(key) != null;
    }

    /// True when `c` and `b` are the same plain native: a command that
    /// a child can read from the shared table.
    pub fn plain(c: *const Command) bool {
        return c.impl == .native and c.ctx == null and c.traces == null and c.on_delete == null and !c.imported and !c.tsv_op;
    }

    fn same(c: *const Command, b: *const Command) bool {
        return plain(c) and plain(b) and c.impl.native == b.impl.native and c.needs == b.needs and std.mem.eql(u8, c.name, b.name);
    }

    /// Makes a shared table of the plain natives of `t`, in memory of `a`.
    pub fn makeBase(t: *const Commands, a: Allocator) Allocator.Error!*Commands {
        const b = try a.create(Commands);
        b.* = .{};
        var total: usize = 0;
        var all = t.iterator();
        while (all.next()) |e| total += @intFromBool(plain(e.value_ptr.*));
        b.records = try a.alloc(Command, total);
        var at: usize = 0;
        var iter = t.iterator();
        while (iter.next()) |e| {
            const c = e.value_ptr.*;
            if (!plain(c)) continue;
            const n = &b.records[at];
            at += 1;
            n.* = c.*;
            n.name = try a.dupe(u8, c.name);
            try b.put(a, try a.dupe(u8, e.key_ptr.*), n);
        }
        return b;
    }

    /// Reads the commands of `t` that equal those of `b` from `b`, and
    /// drops their own entries. The counts start again.
    pub fn share(t: *Commands, a: Allocator, b: *const Commands) Allocator.Error!void {
        std.debug.assert(t.base == null or (t.seen.len != 0 and t.base == b));
        // A key of `base` that the child does not have goes into `gone`,
        // so a child with fewer capabilities sees no more commands.
        var bi = b.map.iterator();
        while (bi.next()) |e| {
            if (t.seen.len != 0 and t.has(e.value_ptr.*)) continue;
            if (!t.map.contains(e.key_ptr.*)) try t.gone.put(a, e.key_ptr.*, {});
        }
        t.seen = &.{};
        t.adopting = false;
        var drop: std.ArrayList([]const u8) = .empty;
        defer drop.deinit(a);
        var iter = t.map.iterator();
        while (iter.next()) |e| {
            const bc = b.map.get(e.key_ptr.*) orelse continue;
            if (same(e.value_ptr.*, bc)) try drop.append(a, e.key_ptr.*);
        }
        for (drop.items) |k| _ = t.map.remove(k);
        // A new map of the size of the own entries: the old one had room
        // for each command.
        var small: Map = .empty;
        try small.ensureTotalCapacity(a, t.map.count());
        var hid: u32 = t.gone.count();
        var mi = t.map.iterator();
        while (mi.next()) |e| {
            small.putAssumeCapacityNoClobber(e.key_ptr.*, e.value_ptr.*);
            if (b.map.contains(e.key_ptr.*)) hid += 1;
        }
        t.map.deinit(a);
        t.map = small;
        t.removed = 0;
        t.base = b;
        t.gone_alloc = a;
        t.hid = hid;
        t.counted = false;
        t.per_ns = .empty;
        t.per_ns_valid = false;
        t.per_ns_removed = 0;
        t.obj_text = t.obj_text or b.obj_text;
        var n: u32 = 0;
        var ki = t.keyIterator();
        while (ki.next()) |k| {
            if (objNsExtra(k.*)) n += 1;
        }
        t.obj_ns_cmds = n;
    }

    /// An entry of `iterator`: the key without its leading "::". The
    /// pointer to the key is valid until the next call of `next`.
    pub const Entry = struct { key_ptr: *const []const u8, value_ptr: **Command };

    /// The own entries first, then the entries of `base` that the own
    /// map and `gone` do not hide. A caller writes through `value_ptr`
    /// only to replace an imported command, which is never in `base`.
    pub const Iterator = struct {
        t: *const Commands,
        inner: Map.Iterator,
        in_base: bool = false,
        cur: []const u8 = "",
        pub fn next(i: *Iterator) ?Entry {
            while (true) {
                const e = i.inner.next() orelse {
                    if (i.in_base) return null;
                    const b = i.t.base orelse return null;
                    i.in_base = true;
                    i.inner = b.map.iterator();
                    continue;
                };
                if (i.in_base and i.t.seen.len != 0) {
                    if (!i.t.has(e.value_ptr.*)) continue;
                } else if (i.in_base and (i.t.map.contains(e.key_ptr.*) or (i.t.gone.count() != 0 and i.t.gone.contains(e.key_ptr.*)))) continue;
                i.cur = bare(e.key_ptr.*);
                return .{ .key_ptr = &i.cur, .value_ptr = e.value_ptr };
            }
        }
    };

    pub const KeyIterator = struct {
        inner: Iterator,
        pub fn next(i: *KeyIterator) ?*const []const u8 {
            const e = i.inner.next() orelse return null;
            return e.key_ptr;
        }
    };

    pub fn iterator(t: *const Commands) Iterator {
        return .{ .t = t, .inner = t.map.iterator() };
    }

    pub fn keyIterator(t: *const Commands) KeyIterator {
        return .{ .inner = t.iterator() };
    }

    /// The namespace of a key, without "::".
    pub fn spaceOf(key: []const u8) []const u8 {
        const k = bare(key);
        return if (std.mem.lastIndexOf(u8, k, "::")) |i| k[0..i] else "";
    }

    /// The count of the commands of the namespace `space`. Valid only
    /// when `per_ns_valid` is true.
    pub fn countIn(t: *const Commands, space: []const u8) u32 {
        return t.per_ns.get(space) orelse 0;
    }

    /// Counts the commands of each namespace again.
    pub fn recount(t: *Commands, a: Allocator) Allocator.Error!void {
        t.per_ns = .empty;
        t.per_ns_removed = 0;
        t.per_ns_valid = false;
        var iter = t.keyIterator();
        while (iter.next()) |k| {
            const gop = try t.per_ns.getOrPut(a, spaceOf(k.*));
            gop.value_ptr.* = if (gop.found_existing) gop.value_ptr.* + 1 else 1;
        }
        t.per_ns_valid = true;
    }

    /// Puts `c` under `key`. A new key is stored with its leading "::".
    pub fn put(t: *Commands, a: Allocator, key: []const u8, c: *Command) Allocator.Error!void {
        t.tidy();
        // A key of `base` that the child had: the new entry hides it, and
        // the counts see no new key.
        var from_base: ?*Command = null;
        if (t.base) |b| if (!t.map.contains(key)) if (b.map.get(key)) |bc| {
            if (!t.has(bc)) {
                // A child in its setup: a new key, still hidden.
            } else if (t.gone.count() != 0 and t.gone.remove(key)) {
                // Deleted before: a new key for the counts, still hidden.
            } else {
                from_base = bc;
                t.hid += 1;
                if (t.seen.len != 0) t.setSeen(bc, false);
            }
        };
        const gop = try t.map.getOrPut(a, key);
        if (from_base) |bc| {
            gop.key_ptr.* = try withColons(a, key);
            if (t.counted) {
                const was = shadowOf(key, bc);
                const now = shadowOf(key, c);
                if (now and !was) t.shadows += 1;
                if (was and !now) t.shadows -= 1;
            }
            gop.value_ptr.* = c;
            return;
        }
        if (!gop.found_existing) {
            gop.key_ptr.* = try withColons(a, key);
            if (t.per_ns_valid) {
                const n = t.per_ns.getOrPut(a, spaceOf(gop.key_ptr.*)) catch |e| {
                    t.per_ns_valid = false;
                    return e;
                };
                n.value_ptr.* = if (n.found_existing) n.value_ptr.* + 1 else 1;
            }
            if (oddObjText(key)) t.obj_text = true;
            if (objNsExtra(key)) t.obj_ns_cmds += 1;
        }
        if (t.counted) {
            const was = gop.found_existing and shadowOf(key, gop.value_ptr.*);
            const now = shadowOf(key, c);
            if (now and !was) t.shadows += 1;
            if (was and !now) t.shadows -= 1;
        }
        gop.value_ptr.* = c;
    }

    /// True when `key` has the text "Obj" outside the forms
    /// `oo::Obj<digits>` and `oo::Obj<digits>::NAME`, where NAME has no
    /// "Obj".
    fn oddObjText(stored: []const u8) bool {
        const key = bare(stored);
        const rest = if (std.mem.startsWith(u8, key, "oo::Obj")) key["oo::Obj".len..] else key;
        return std.mem.indexOf(u8, rest, "Obj") != null;
    }

    /// The object name `oo::Obj<digits>` of a key of that form, or of
    /// the form `oo::Obj<digits>::NAME`; else null.
    pub fn objPart(stored: []const u8) ?[]const u8 {
        const key = bare(stored);
        if (!std.mem.startsWith(u8, key, "oo::Obj")) return null;
        var i: usize = "oo::Obj".len;
        while (i < key.len and std.ascii.isDigit(key[i])) i += 1;
        if (i == "oo::Obj".len) return null;
        if (i == key.len or std.mem.startsWith(u8, key[i..], "::")) return key[0..i];
        return null;
    }

    /// True for a key `oo::Obj<digits>::NAME` with a NAME other than
    /// `my` and `myclass`.
    fn objNsExtra(stored: []const u8) bool {
        const key = bare(stored);
        const obj = objPart(key) orelse return false;
        if (obj.len == key.len) return false;
        const name = key[obj.len + 2 ..];
        return !std.mem.eql(u8, name, "my") and !std.mem.eql(u8, name, "myclass");
    }

    /// True when `ns` is a namespace name of the form `oo::Obj<digits>`,
    /// other than `oo::Obj1` and `oo::Obj2`, the namespaces of the root
    /// classes, which have no path of `newObject`.
    pub fn isObjNs(ns: []const u8) bool {
        const obj = objPart(ns) orelse return false;
        if (obj.len != ns.len) return false;
        return !(ns.len == "oo::Obj1".len and (ns[ns.len - 1] == '1' or ns[ns.len - 1] == '2'));
    }

    /// Removes the tombstones of the map when they fill half of the slots
    /// that hold no key.
    /// A removal of std leaves a tombstone and gives its slot back to
    /// the count of free slots, so the map does not grow, and a new key
    /// takes a tombstone only when its probe run passes one. A script
    /// that makes and destroys objects in a loop fills each free slot
    /// with a tombstone. A lookup of a name that is not in the map then
    /// reads the whole map, and the interpreter looks up such names on
    /// each call from a namespace. The rehash moves the keys in place
    /// and allocates nothing. An insert can move the keys too, so no
    /// caller keeps a pointer into the map across `put`. The map holds
    /// keys in at most 80% of its slots, so each rehash follows at least
    /// capacity / 10 removals, and its cost for each removal stays
    /// constant.
    pub fn tidy(t: *Commands) void {
        const room = t.map.capacity() - t.map.count();
        if (t.removed == 0 or t.removed < room / 2) return;
        t.map.rehash(Ctx{});
        t.removed = 0;
    }

    fn withColons(a: Allocator, key: []const u8) Allocator.Error![]const u8 {
        if (key.len >= 2 and key[0] == ':' and key[1] == ':') return key;
        const k = try a.alloc(u8, key.len + 2);
        k[0] = ':';
        k[1] = ':';
        @memcpy(k[2..], key);
        return k;
    }

    pub const KV = struct { key: []const u8, value: *Command };

    pub fn remove(t: *Commands, key: []const u8) bool {
        return t.fetchRemove(key) != null;
    }

    /// Removes `key`, and gives the key without its leading "::".
    pub fn fetchRemove(t: *Commands, key: []const u8) ?KV {
        // A key of `base` goes into `gone`. Its room comes first, so a
        // failed allocation leaves the table as it was.
        var base_key: ?[]const u8 = null;
        if (t.seen.len != 0) {
            // A child in its setup: the bit goes, and `share` fills `gone`.
            if (t.base.?.map.getEntry(key)) |e| if (t.has(e.value_ptr.*)) {
                t.setSeen(e.value_ptr.*, false);
                t.hid += 1;
                t.counted = false;
                t.per_ns_valid = false;
                if (objNsExtra(e.key_ptr.*)) t.obj_ns_cmds -= 1;
                return .{ .key = bare(e.key_ptr.*), .value = e.value_ptr.* };
            };
        } else if (t.base) |b| if (b.map.getKey(key)) |bk| if (!(t.gone.count() != 0 and t.gone.contains(key))) {
            t.gone.ensureUnusedCapacity(t.gone_alloc.?, 1) catch return null;
            base_key = bk;
        };
        const kv = if (t.map.fetchRemove(key)) |own| blk: {
            t.removed +|= 1;
            break :blk own;
        } else blk: {
            const bk = base_key orelse return null;
            t.gone.putAssumeCapacity(bk, {});
            t.hid += 1;
            break :blk Map.KV{ .key = bk, .value = t.base.?.map.get(key).? };
        };
        if (base_key) |bk| if (!t.gone.contains(bk)) t.gone.putAssumeCapacity(bk, {});
        if (t.counted and shadowOf(kv.key, kv.value)) t.shadows -= 1;
        if (t.per_ns_valid) {
            const space = spaceOf(kv.key);
            if (t.per_ns.getPtr(space)) |n| {
                n.* -= 1;
                if (n.* == 0) _ = removeTidy(&t.per_ns, &t.per_ns_removed, space);
            } else t.per_ns_valid = false;
        }
        if (objNsExtra(kv.key)) t.obj_ns_cmds -= 1;
        return .{ .key = bare(kv.key), .value = kv.value };
    }

    pub fn ensureTotalCapacity(t: *Commands, a: Allocator, n: u32) Allocator.Error!void {
        return t.map.ensureTotalCapacity(a, n);
    }

    /// For a copy of a table: `key` is a full key of another table.
    pub fn getOrPutAssumeCapacity(t: *Commands, key: []const u8) Map.GetOrPutResult {
        std.debug.assert(key.len >= 2 and key[0] == ':' and key[1] == ':');
        const gop = t.map.getOrPutAssumeCapacity(key);
        if (t.counted and !gop.found_existing and shadow(key)) t.shadows += 1;
        t.per_ns_valid = false;
        if (!gop.found_existing and oddObjText(key)) t.obj_text = true;
        if (!gop.found_existing and objNsExtra(key)) t.obj_ns_cmds += 1;
        return gop;
    }
};

/// One result of `vm.shadowReached`: the namespace, the epoch of the
/// check, and the result. A change of a command or of a namespace path
/// changes the epoch.
pub const ShadowSeen = struct {
    ns: [*]const u8 = undefined,
    len: usize = 0,
    epoch: u32 = 0,
    reached: bool = false,
};

/// Where `puts` writes.
pub const Output = struct {
    ctx: ?*anyopaque = null,
    write: *const fn (ctx: ?*anyopaque, bytes: []const u8) void,
    /// The output of `puts stderr`, with `err_ctx`. With null it goes to
    /// `write`, as the output of `puts stdout` does.
    err: ?*const fn (ctx: ?*anyopaque, bytes: []const u8) void = null,
    err_ctx: ?*anyopaque = null,
};
