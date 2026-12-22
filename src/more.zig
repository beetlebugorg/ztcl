//! More commands: `lset`, `lsort`, and `binary`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const listsort = @import("listsort.zig");
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const ucd = @import("ucd.zig");
const cmds = @import("cmds.zig");
const listcmd = @import("listcmd.zig");
const bigint = @import("bigint.zig");
const Value = value.Value;
const Interp = interp.Interp;
const Cmd = interp.Cmd;
const Error = interp.Error;

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

// ---- lset ----

fn lsetRec(it: *Interp, list: Value, idxs: []const Value, v: Value) Error!Value {
    if (idxs.len == 0) return v;
    const items = try it.list(list);
    const n = try cmds.index(it, idxs[0], items.len);
    // The index of the length adds an item, at each level of the path.
    if (n < 0 or n > items.len) {
        if (it.tcl9()) return it.failCode("TCL VALUE INDEX OUTOFRANGE", "index \"{s}\" out of range", .{try it.str(idxs[0])});
        return it.failCode("TCL OPERATION LSET BADINDEX", "list index out of range", .{});
    }
    const at: usize = @intCast(n);
    const copy = try it.alloc().alloc(Value, @max(items.len, at + 1));
    @memcpy(copy[0..items.len], items);
    copy[at] = try lsetRec(it, if (at < items.len) items[at] else Value.empty, idxs[1..], v);
    return value.wrapList(it.alloc(), copy);
}

/// Writes `v` at `index` of the list in a plain cell. The cell keeps the
/// list as its own: a later call writes in place. Returns false for a
/// case that needs the general path: a cell that is not plain, an index
/// outside the list, or an index that is not valid.
pub fn lsetOwned(it: *Interp, cell: *interp.Var, index: Value, v: Value) Error!bool {
    const c = cell.target();
    if (c.v != .val and c.v != .owned) return false;
    const len = (try it.list(if (c.v == .val) c.v.val else c.v.owned)).len;
    const at = cmds.index(it, index, len) catch return false;
    if (at < 0 or at >= len) return false;
    const items = (try it.ownList(c)).?;
    items[@intCast(at)] = v;
    // The write changes the keys of a dict, so its marks go.
    const obj = c.v.owned.list.obj;
    obj.dict_len = 0;
    obj.index = null;
    return true;
}

/// Writes `v` at the path `idxs` (two or more indexes) of the list in a
/// plain cell. The cell owns the outer list, as in `lsetOwned`. An inner
/// list goes in place when it and each list above it on the path have
/// the stamp of the outer list. Each other inner list on the path gets a
/// copy with that stamp, and each list below a copy gets a copy too: a
/// copied list can share its items with another holder. The last index
/// can be the length of its list (`end+1`): the value goes at the end
/// of that list. Returns false before any write for a case that needs
/// the general path.
pub fn lsetOwnedPath(it: *Interp, cell: *interp.Var, idxs: []const Value, v: Value) Error!bool {
    const c = cell.target();
    if (c.v != .val and c.v != .owned) return false;
    // Each check comes before the first write.
    var cur = if (c.v == .val) c.v.val else c.v.owned;
    for (idxs, 0..) |ix, k| {
        const items = it.list(cur) catch return false;
        const at = cmds.index(it, ix, items.len) catch return false;
        const last = k + 1 == idxs.len;
        if (at < 0 or at > items.len or (at == items.len and !last)) return false;
        if (!last) cur = items[@intCast(at)];
    }
    var items = (try it.ownList(c)).?;
    var obj = c.v.owned.list.obj;
    const stamp = obj.own_stamp;
    var copied = stamp == 0;
    // The slot of the list that `items` holds.
    var slot: *Value = undefined;
    for (idxs, 0..) |ix, k| {
        const at: usize = @intCast(try cmds.index(it, ix, items.len));
        if (k + 1 == idxs.len and at == items.len) {
            // An append keeps the items before it, and a longer view of
            // a shared buffer is new to each other holder (`List.append`).
            const l = slot.list;
            const out = try l.append(it.alloc(), v);
            // A new buffer has no other holder.
            if (out.obj != l.obj) out.obj.own_stamp = stamp;
            slot.* = .{ .list = out };
            break;
        }
        // The write changes the keys of a dict, so its marks go.
        obj.dict_len = 0;
        obj.index = null;
        if (k + 1 == idxs.len) {
            items[at] = v;
            break;
        }
        slot = &items[at];
        const child = items[at];
        if (!copied and child == .list and child.list.obj.own_stamp == stamp) {
            obj = child.list.obj;
            obj.edited();
            items = @constCast(child.list.items());
            continue;
        }
        const from = try it.list(child);
        const l = try value.allocListFill(it.alloc(), from.len, from.len);
        @memcpy(l.obj.buf, from);
        l.obj.own_stamp = stamp;
        items[at] = .{ .list = l };
        copied = true;
        obj = l.obj;
        items = l.obj.buf;
    }
    return true;
}

/// `lset` on a plain variable: the general command writes through
/// `lsetOwned` or `lsetOwnedPath`. It then ends the ownership, because it
/// returns the list, unless the bytecode drops the result (`dropped`).
/// The result is then an empty string, and the cell keeps the list.
fn lsetPlain(it: *Interp, name: []const u8, idxs: []const Value, v: Value, dropped: bool) Error!?Value {
    if (std.mem.indexOfScalar(u8, name, '(') != null) return null;
    const cell = (if (dropped) try it.findOwnedVar(it.frame, name) else try it.findVar(it.frame, name, false)) orelse return null;
    const done = if (idxs.len == 1) try lsetOwned(it, cell, idxs[0], v) else try lsetOwnedPath(it, cell, idxs, v);
    if (!done) return null;
    if (dropped) return Value.empty;
    const c = cell.target();
    const out = c.v.owned;
    c.v = .{ .val = out };
    return out;
}

pub fn cmdLset(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 3) return it.wrongArgs("lset listVar ?index? ?index ...? value");
    const name = try it.str(argv[1]);
    const dropped = it.takeDropped(argv);
    // One index word is a list of indexes.
    var idxs = argv[2 .. argv.len - 1];
    if (idxs.len == 1) idxs = try listcmd.indexWords(it, idxs[0]);
    if (idxs.len >= 1 and dropped) {
        // An array element owns its list as a plain cell does.
        if (try it.elemPlace(name)) |p| {
            var ep = p;
            const done = if (idxs.len == 1) try lsetOwned(it, &ep.cell, idxs[0], argv[argv.len - 1]) else try lsetOwnedPath(it, &ep.cell, idxs, argv[argv.len - 1]);
            ep.finish(it);
            if (done) return Value.empty;
        }
    }
    if (idxs.len >= 1) {
        if (try lsetPlain(it, name, idxs, argv[argv.len - 1], dropped)) |out| return out;
    }
    const old = try it.getVar(name);
    const out = try lsetRec(it, old, idxs, argv[argv.len - 1]);
    try it.setVar(name, out);
    return out;
}

// ---- lsort ----

const Mode = enum { ascii, integer, real, nocase, dictionary, command };

/// The order of two strings with each character in lower case, as
/// TclUtfCasecmp does (tclUtf.c): a character of Unicode has its own
/// lower case, not only an ASCII letter.
fn foldOrder(x: []const u8, y: []const u8) std.math.Order {
    var i: usize = 0;
    var j: usize = 0;
    while (i < x.len and j < y.len) {
        const a = nextFolded(x, &i);
        const b = nextFolded(y, &j);
        if (a != b) return std.math.order(a, b);
    }
    return std.math.order(x.len - i, y.len - j);
}

fn nextFolded(s: []const u8, at: *usize) u21 {
    const c = s[at.*];
    if (c < 0x80) {
        at.* += 1;
        return ucd.toLower(c);
    }
    const n = std.unicode.utf8ByteSequenceLength(c) catch 1;
    if (n > 1 and at.* + n <= s.len) if (std.unicode.utf8Decode(s[at.*..][0..n])) |cp| {
        at.* += n;
        return ucd.toLower(cp);
    } else |_| {};
    at.* += 1;
    return c;
}

const Key = struct { pos: usize, v: Value, s: []const u8 = "", i: i64 = 0, f: f64 = 0 };

const SortCtx = struct {
    it: *Interp,
    mode: Mode = .ascii,
    desc: bool = false,
    command: []const Value = &.{},
    /// The first error of the compare command.
    err: ?Error = null,
    /// Precise builds: the mark of `Interp.beginBodies` for a direct
    /// call of `lsort`. Each compare command is then a direct call.
    mark: ?usize = null,

    fn order(c: *SortCtx, x: Key, y: Key) std.math.Order {
        const o: std.math.Order = switch (c.mode) {
            .ascii => asciiOrder(x.s, y.s, c.it.tcl == .v8_6),
            .nocase => foldOrder(x.s, y.s),
            .dictionary => dictOrder(x.s, y.s),
            .integer => std.math.order(x.i, y.i),
            .real => std.math.order(x.f, y.f),
            .command => c.callOrder(x.v, y.v),
        };
        return if (c.desc) o.invert() else o;
    }

    fn callOrder(c: *SortCtx, x: Value, y: Value) std.math.Order {
        if (c.err != null) return .eq;
        const it = c.it;
        const words = it.alloc().alloc(Value, c.command.len + 2) catch {
            c.err = error.OutOfMemory;
            return .eq;
        };
        @memcpy(words[0..c.command.len], c.command);
        words[c.command.len] = x;
        words[c.command.len + 1] = y;
        // Address 3 of the mark: the words of the call.
        it.moveKept(c.mark, 3, @intFromPtr(words.ptr));
        const r = (if (c.mark != null) it.callWordsDirect(words) else it.callWords(words)) catch |e| {
            c.err = e;
            // The trace has the compare command, as in Tcl.
            if (it.err.active) {
                const text = it.str(value.wrapList(it.alloc(), words) catch return .eq) catch return .eq;
                it.addErrorText(text) catch {};
                it.err.info.appendSlice(it.alloc(), "\n    (-compare command)") catch {};
            }
            return .eq;
        };
        const n = r.asInt() orelse {
            c.err = it.fail("-compare command returned non-integer result", .{});
            return .eq;
        };
        return std.math.order(n, 0);
    }
};

/// The order of `lsort -dictionary`: case does not count except as a
/// tie-break, and a run of digits compares as a number.
pub fn dictOrder(a: []const u8, b: []const u8) std.math.Order {
    var i: usize = 0;
    var j: usize = 0;
    var tie: std.math.Order = .eq;
    while (i < a.len and j < b.len) {
        if (std.ascii.isDigit(a[i]) and std.ascii.isDigit(b[j])) {
            var zi = i;
            while (zi < a.len and a[zi] == '0') zi += 1;
            var zj = j;
            while (zj < b.len and b[zj] == '0') zj += 1;
            var ei = zi;
            while (ei < a.len and std.ascii.isDigit(a[ei])) ei += 1;
            var ej = zj;
            while (ej < b.len and std.ascii.isDigit(b[ej])) ej += 1;
            if (ei - zi != ej - zj) return std.math.order(ei - zi, ej - zj);
            const o = std.mem.order(u8, a[zi..ei], b[zj..ej]);
            if (o != .eq) return o;
            if (tie == .eq) tie = std.math.order(zi - i, zj - j);
            i = ei;
            j = ej;
            continue;
        }
        const x = std.ascii.toLower(a[i]);
        const y = std.ascii.toLower(b[j]);
        if (x != y) return std.math.order(x, y);
        // An upper case letter sorts before the same lower case letter.
        if (tie == .eq and a[i] != b[j]) tie = std.math.order(a[i], b[j]);
        i += 1;
        j += 1;
    }
    if (i < a.len) return .gt;
    if (j < b.len) return .lt;
    return tie;
}

/// A key of the sort of strings: the first 8 bytes of the string, big
/// endian and with zeros after its end, the string, and the position of
/// its element. Two keys with another prefix compare by it alone, in the
/// order of the bytes; the full strings decide a tie. The string is in
/// the key, so a compare reads no other array.
const StrKey = struct { pre: u64, s: [*]const u8, len: u32, pos: u32 };

const StrCtx = struct {
    mode: Mode,
    desc: bool,
    /// Tcl 8.6: a NUL sorts as the byte 0xC0 (`asciiOrder`).
    nul_high: bool,

    fn less(c: *const StrCtx, x: StrKey, y: StrKey) bool {
        const xs = x.s[0..x.len];
        const ys = y.s[0..y.len];
        const o: std.math.Order = if (x.pre != y.pre) std.math.order(x.pre, y.pre) else switch (c.mode) {
            .nocase => foldOrder(xs, ys),
            .dictionary => dictOrder(xs, ys),
            else => asciiOrder(xs, ys, c.nul_high),
        };
        return o == (if (c.desc) std.math.Order.gt else std.math.Order.lt);
    }
};

/// The order of `lsort -ascii`: the order of the bytes, with a NUL as
/// the byte 0xC0. Tcl keeps a NUL as the two bytes C0 80, so a NUL sorts
/// after each ASCII character and before each other character. Valid
/// UTF-8 has no byte 0xC0, so two strings that differ at a NUL differ at
/// that byte. `string compare` keeps the order of the characters. Tcl 9
/// keeps a NUL as the byte 0, so with `nul_high` false a NUL sorts first
/// (cmdIL-1.37 of Tcl 9.1).
fn asciiOrder(a: []const u8, b: []const u8, nul_high: bool) std.math.Order {
    if (!nul_high) return std.mem.order(u8, a, b);
    const n = @min(a.len, b.len);
    const i = std.mem.indexOfDiff(u8, a[0..n], b[0..n]) orelse return std.math.order(a.len, b.len);
    return std.math.order(nulHigh(a[i]), nulHigh(b[i]));
}

fn nulHigh(c: u8) u8 {
    return if (c == 0) 0xC0 else c;
}

/// The first 8 bytes of a string as a key whose order is the order of
/// the strings when the keys differ: lower case for `-nocase`, a NUL as
/// 0xC0 for `-ascii` (`asciiOrder`), and zeros after a short string.
fn prefixOf(s: []const u8, lower: bool, nul_high: bool) u64 {
    var b: [8]u8 = @splat(0);
    const n = @min(s.len, 8);
    for (b[0..n], s[0..n]) |*d, c| d.* = if (lower) std.ascii.toLower(c) else if (nul_high) nulHigh(c) else c;
    return std.mem.readInt(u64, &b, .big);
}

/// Tests only: false sorts strings by compare alone, to compare the two
/// sorts.
pub var radix_strings = true;

/// The least count of strings that `radixStrings` sorts. A shorter
/// list takes the sort by compare.
const radix_min = 256;

/// Sorts strings by the radix sort of their prefixes, then each run of
/// equal prefixes by compare. The order of two prefixes that differ is
/// the order of their strings (`StrCtx.less`), and both sorts are
/// stable, so the order is that of the sort by compare. Random text has
/// few equal prefixes, so most of the work is the radix sort, with no
/// read of the text.
fn radixStrings(a: std.mem.Allocator, sk: []StrKey, sc: *const StrCtx) Error!void {
    const n = sk.len;
    const pairs = try a.alloc(listsort.Pair, n);
    const scratch = try a.alloc(listsort.Pair, n);
    // The complement of the prefix sorts the other way.
    for (sk, pairs, 0..) |k, *p, i| p.* = .{ .key = if (sc.desc) ~k.pre else k.pre, .pos = @intCast(i) };
    listsort.radix(pairs, scratch);
    // Puts sk[pairs[i].pos] at i, one cycle of the order at a time, with
    // no second array. A visited entry gets the position `done`.
    const done = std.math.maxInt(u32);
    for (0..n) |start| {
        if (pairs[start].pos == done) continue;
        const first = sk[start];
        var j = start;
        while (true) {
            const k: usize = pairs[j].pos;
            pairs[j].pos = done;
            if (k == start) {
                sk[j] = first;
                break;
            }
            sk[j] = sk[k];
            j = k;
        }
    }
    // The radix scratch is free now: it holds the merge buffer of the
    // runs of equal prefixes, which is at most n / 2 + 1 keys.
    const bytes = std.mem.sliceAsBytes(scratch);
    const tmp = std.mem.bytesAsSlice(StrKey, @as([]align(@alignOf(StrKey)) u8, @alignCast(bytes[0 .. bytes.len / @sizeOf(StrKey) * @sizeOf(StrKey)])));
    std.debug.assert(tmp.len >= n / 2 + 1);
    var i: usize = 0;
    while (i < n) {
        var j = i + 1;
        while (j < n and sk[j].pre == sk[i].pre) j += 1;
        if (j - i >= 2) listsort.sort(StrKey, sk[i..j], tmp, sc, StrCtx.less);
        i = j;
    }
}

/// The result of `fastSort`.
const Sorted = union(enum) {
    /// The keys are in order as they are.
    same,
    /// The positions of the keys in order.
    perm: []const u32,
    /// The keys are for `mergeSort`.
    none,
};

/// Sorts `keys` with the sorts of listsort.zig: a radix sort of
/// integers and reals, and a sort by compare of strings, in the order of
/// `mergeSort` for each mode but `-command`. `none` leaves the keys to
/// `mergeSort`: a real that is NaN (it is equal to each number there), a
/// string longer than 4 GB, or a list longer than the positions of a key.
fn fastSort(it: *Interp, keys: []const Key, ctx: *const SortCtx) Error!Sorted {
    const n = keys.len;
    if (n < 2) return .same;
    if (n > std.math.maxInt(u32)) return .none;
    const a = it.alloc();
    var perm: []const u32 = undefined;
    switch (ctx.mode) {
        .command => return .none,
        .integer, .real => {
            const pairs = try a.alloc(listsort.Pair, n);
            for (keys, pairs, 0..) |k, *p, i| {
                if (ctx.mode == .real and std.math.isNan(k.f)) return .none;
                const key = if (ctx.mode == .integer) listsort.intKey(k.i) else listsort.realKey(k.f);
                // The complement of the key sorts the other way, and a
                // stable sort keeps equal keys in their order.
                p.* = .{ .key = if (ctx.desc) ~key else key, .pos = @intCast(i) };
            }
            // A list in order costs one pass.
            var sorted = true;
            for (pairs[0 .. n - 1], pairs[1..]) |x, y| if (x.key > y.key) {
                sorted = false;
                break;
            };
            if (sorted) return .same;
            if (n < 64) {
                var i: usize = 1;
                while (i < n) : (i += 1) {
                    const x = pairs[i];
                    var j = i;
                    while (j > 0 and pairs[j - 1].key > x.key) : (j -= 1) pairs[j] = pairs[j - 1];
                    pairs[j] = x;
                }
            } else listsort.radix(pairs, try a.alloc(listsort.Pair, n));
            const p = try a.alloc(u32, n);
            for (pairs, p) |x, *d| d.* = x.pos;
            perm = p;
        },
        .ascii, .nocase, .dictionary => {
            const nul_high = ctx.it.tcl == .v8_6;
            const sk = try a.alloc(StrKey, n);
            // A folded compare of non-ASCII text has no byte prefix.
            var wide = false;
            if (ctx.mode == .nocase) for (keys) |k| if (!isAscii(k.s)) {
                wide = true;
                break;
            };
            for (keys, sk, 0..) |k, *d, i| {
                if (k.s.len > std.math.maxInt(u32)) return .none;
                d.* = .{ .pre = if (ctx.mode == .dictionary or wide) 0 else prefixOf(k.s, ctx.mode == .nocase, nul_high), .s = k.s.ptr, .len = @intCast(k.s.len), .pos = @intCast(i) };
            }
            const sc: StrCtx = .{ .mode = ctx.mode, .desc = ctx.desc, .nul_high = nul_high };
            if (radix_strings and ctx.mode != .dictionary and !wide and n >= radix_min) {
                try radixStrings(a, sk, &sc);
            } else listsort.sort(StrKey, sk, try a.alloc(StrKey, n / 2 + 1), &sc, StrCtx.less);
            const p = try a.alloc(u32, n);
            for (sk, p) |x, *d| d.* = x.pos;
            perm = p;
        },
    }
    return .{ .perm = perm };
}

fn mergeSort(keys: []Key, tmp: []Key, ctx: *SortCtx) void {
    if (keys.len < 2) return;
    const mid = keys.len / 2;
    mergeSort(keys[0..mid], tmp[0..mid], ctx);
    mergeSort(keys[mid..], tmp[mid..], ctx);
    @memcpy(tmp[0..keys.len], keys);
    var i: usize = 0;
    var j: usize = mid;
    for (keys) |*k| {
        // The right element goes first only when the left one is
        // greater. A compare command gets the left element first, as in
        // Tcl, so a command that gives 1 for each pair reverses two.
        if (j < keys.len and (i >= mid or ctx.order(tmp[i], tmp[j]) == .gt)) {
            k.* = tmp[j];
            j += 1;
        } else {
            k.* = tmp[i];
            i += 1;
        }
    }
}

const lsort_options = [_][]const u8{ "-ascii", "-command", "-decreasing", "-dictionary", "-increasing", "-index", "-indices", "-integer", "-nocase", "-real", "-stride", "-unique" };

/// The option of `lsort` that `word` names: the option itself, or a
/// prefix of one option only, as in Tcl. `-in` is a prefix of three, so
/// it is ambiguous, and `-` too.
fn lsortOption(it: *Interp, word: []const u8) Error![]const u8 {
    var hit: []const u8 = "";
    var count: usize = 0;
    for (lsort_options) |o| {
        if (eql(o, word)) return o;
        if (word.len > 0 and std.mem.startsWith(u8, o, word)) {
            hit = o;
            count += 1;
        }
    }
    if (count == 1) return hit;
    return it.failWords(&.{ "TCL", "LOOKUP", "INDEX", "option", word }, "{s} option \"{s}\": must be -ascii, -command, -decreasing, -dictionary, -increasing, -index, -indices, -integer, -nocase, -real, -stride, or -unique", .{ if (count > 1 or word.len == 0) "ambiguous" else "bad", word });
}

pub fn cmdLsort(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("lsort ?-option value ...? list");
    var ctx: SortCtx = .{ .it = it };
    var unique = false;
    var indices = false;
    var nocase = false;
    var idx: []const Value = &.{};
    var stride: usize = 1;
    var has_stride = false;
    var oi: usize = 1;
    const last = argv.len - 1;
    while (oi < last) : (oi += 1) {
        const s = try lsortOption(it, try it.str(argv[oi]));
        if (eql(s, "-ascii")) {
            ctx.mode = if (nocase) .nocase else .ascii;
        } else if (eql(s, "-integer")) {
            ctx.mode = .integer;
        } else if (eql(s, "-real")) {
            ctx.mode = .real;
        } else if (eql(s, "-nocase")) {
            nocase = true;
            if (ctx.mode == .ascii) ctx.mode = .nocase;
        } else if (eql(s, "-dictionary")) {
            ctx.mode = .dictionary;
        } else if (eql(s, "-increasing")) {
            ctx.desc = false;
        } else if (eql(s, "-decreasing")) {
            ctx.desc = true;
        } else if (eql(s, "-unique")) {
            unique = true;
        } else if (eql(s, "-indices")) {
            indices = true;
        } else if (eql(s, "-index")) {
            if (oi + 1 >= last) return it.failCode("TCL ARGUMENT MISSING", "\"-index\" option must be followed by list index", .{});
            oi += 1;
            idx = try it.list(argv[oi]);
            try cmds.checkSelect(it, idx);
        } else if (eql(s, "-command")) {
            if (oi + 1 >= last) return it.failCode("TCL ARGUMENT MISSING", "\"-command\" option must be followed by comparison command", .{});
            oi += 1;
            ctx.mode = .command;
            ctx.command = try it.list(argv[oi]);
        } else if (eql(s, "-stride")) {
            if (oi + 1 >= last) return it.failCode("TCL ARGUMENT MISSING", "\"-stride\" option must be followed by stride length", .{});
            oi += 1;
            const n = try it.int86(argv[oi]);
            if (n < 2) return it.failCode("TCL OPERATION LSORT BADSTRIDE", "stride length must be at least 2", .{});
            stride = @intCast(n);
            has_stride = true;
        } else unreachable;
    }
    const items = try it.list(argv[last]);
    if (has_stride) {
        if (items.len % stride != 0) return it.failCode("TCL OPERATION LSORT BADSTRIDE", "list size must be a multiple of the stride length", .{});
        // The first index selects the element of the group.
        if (idx.len > 0) {
            const n = try cmds.index(it, idx[0], stride);
            if (n < 0 or n >= stride) return it.fail("when used with \"-stride\", the leading \"-index\" value must be within the group", .{});
        }
    }
    const count = items.len / stride;
    // A merge sort of n keys does at most n * ceil(log2(n)) compares.
    try cmds.chargeEntries(it, count *| std.math.log2_int_ceil(usize, @max(count, 1)));
    const keys = try it.alloc().alloc(Key, count);
    for (keys, 0..) |*k, g| {
        var kv = items[g * stride];
        var path = idx;
        if (has_stride and path.len > 0) {
            kv = items[g * stride + @as(usize, @intCast(try cmds.index(it, path[0], stride)))];
            path = path[1..];
        }
        for (path) |ix| {
            const sub = try it.list(kv);
            const n = try cmds.index(it, ix, sub.len);
            if (n < 0 or n >= sub.len) return it.failCode("TCL OPERATION LSORT INDEXFAILED", "element {s} missing from sublist \"{s}\"", .{ try listcmd.indexLabel(it, ix, n), try it.str(kv) });
            kv = sub[@intCast(n)];
        }
        k.* = .{ .pos = g, .v = kv };
        switch (ctx.mode) {
            .ascii, .nocase, .dictionary => k.s = try it.str(kv),
            // Tcl 8.6 reads an integer up to 2^64 - 1 as its low 64 bits.
            .integer => k.i = if (it.tcl == .v8_6) (try bigint.wide86(it, kv)) orelse try wideFail86(it, kv) else try it.int(kv),
            .real => {
                const n = kv.asNumber() orelse return it.failCode("TCL VALUE NUMBER", "expected floating-point number but got {s}", .{try it.gotText(kv)});
                k.f = switch (n) {
                    .int => |i| @floatFromInt(i),
                    .double => |d| d,
                    else => unreachable,
                };
                if (std.math.isNan(k.f)) return it.failCode("TCL VALUE DOUBLE NAN", "floating point value is Not a Number", .{});
            },
            .command => {},
        }
    }
    // A merge sort with its buffer in the arena: it is stable, as the
    // sort of Tcl is, and a compare command that sorts again uses
    // little native stack.
    // The compare command runs on the native stack of lsort: a coroutine
    // cannot yield in it, as in Tcl.
    @import("coro.zig").hold(it, 1);
    defer @import("coro.zig").hold(it, -1);
    // A sort of strings or numbers takes the sorts of listsort.zig, and a
    // compare command keeps the merge sort and the order of its calls,
    // which a script sees.
    const sorted = try fastSort(it, keys, &ctx);
    if (sorted == .none) {
        const tmp = try it.alloc().alloc(Key, keys.len);
        // Each value of the sort is in `keys` or `tmp` at each compare.
        ctx.mark = try it.beginBodies(argv, &.{ @intFromPtr(keys.ptr), @intFromPtr(tmp.ptr), @intFromPtr(items.ptr), 0, @intFromPtr(ctx.command.ptr) });
        defer {
            it.endBodies(ctx.mark);
            ctx.mark = null;
        }
        mergeSort(keys, tmp, &ctx);
    }
    if (ctx.err) |e| return e;
    const perm: ?[]const u32 = if (sorted == .perm) sorted.perm else null;
    var out: std.ArrayList(Value) = .empty;
    try out.ensureTotalCapacity(it.alloc(), items.len);
    for (0..keys.len) |i| {
        const k = if (perm) |p| keys[p[i]] else keys[i];
        if (unique and i + 1 < keys.len and ctx.order(k, if (perm) |p| keys[p[i + 1]] else keys[i + 1]) == .eq) continue;
        if (indices) {
            const base = k.pos * stride;
            for (0..stride) |j| out.appendAssumeCapacity(.{ .int = @intCast(base + j) });
        } else out.appendSliceAssumeCapacity(items[k.pos * stride ..][0..stride]);
    }
    if (ctx.err) |e| return e;
    return value.wrapList(it.alloc(), out.items);
}

// ---- binary ----

/// The count of bytes at the start of `s` that `b64_simd.asciiPrefix`
/// finds with no top bit: 0 when the vector loops do not run here.
pub fn asciiPrefix(s: []const u8) usize {
    return if (simd64()) b64_simd.asciiPrefix(s) else 0;
}

/// True when no byte has the top bit. The scan reads 8 bytes at a time.
fn isAscii(s: []const u8) bool {
    var i: usize = 0;
    if (s.len >= 256 and simd64()) i = b64_simd.asciiPrefix(s);
    while (i + 8 <= s.len) : (i += 8) {
        if (std.mem.readInt(u64, s[i..][0..8], .little) & 0x8080808080808080 != 0) return false;
    }
    while (i < s.len) : (i += 1) if (s[i] >= 0x80) return false;
    return true;
}

/// The bytes of a string: each character below 256 is one byte. One
/// allocation: a string has at least one byte for each character.
pub fn toBytes(it: *Interp, s: []const u8) Error![]const u8 {
    // A string that `binary` made or read before has its byte form.
    if (s.len >= bytes_form_min) if (it.heap.cachedBytes(s)) |b| return b;
    if (isAscii(s)) return s;
    const out = try it.alloc().alloc(u8, s.len);
    var o: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        const c = s[i];
        if (c < 0x80) {
            out[o] = c;
            o += 1;
            i += 1;
            continue;
        }
        // U+0080 to U+00FF, the common case of binary data.
        if ((c == 0xC2 or c == 0xC3) and i + 1 < s.len and s[i + 1] & 0xC0 == 0x80) {
            out[o] = (c & 0x1F) << 6 | (s[i + 1] & 0x3F);
            o += 1;
            i += 2;
            continue;
        }
        const n = std.unicode.utf8ByteSequenceLength(c) catch 1;
        if (n == 1 or i + n > s.len) {
            out[o] = c;
            o += 1;
            i += 1;
            continue;
        }
        // A surrogate half is one character, as in `encoding`.
        const cp = std.unicode.wtf8Decode(s[i .. i + n]) catch {
            out[o] = c;
            o += 1;
            i += 1;
            continue;
        };
        out[o] = @truncate(cp);
        o += 1;
        i += n;
    }
    if (s.len >= bytes_form_min) it.heap.putBytes(s, out[0..o]);
    return out[0..o];
}

/// A shorter string gets no byte form: its conversion costs less than
/// the lookup.
const bytes_form_min = 256;

/// The bytes of a value: the bytes of a byte array with no copy, or the
/// bytes of the string form (`toBytes`).
pub fn bytesOf(it: *Interp, v: Value) Error![]const u8 {
    if (v == .bytes) return v.bytes.data;
    return toBytes(it, try it.str(v));
}

/// The bytes of a value for `binary scan`, `binary encode`, and `encoding
/// convertfrom`. Tcl 9.1 refuses a character above U+00FF, as
/// Tcl_GetBytesFromObj does; Tcl 8.6 keeps its low byte.
pub fn bytesStrict(it: *Interp, v: Value) Error![]const u8 {
    if (v == .bytes or !it.tcl9()) return bytesOf(it, v);
    const s = try it.str(v);
    if (!isAscii(s)) {
        var i: usize = 0;
        var at: usize = 0;
        while (i < s.len) : (at += 1) {
            const n = std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
            if (n > 1 and i + n <= s.len) {
                const cp = std.unicode.wtf8Decode(s[i .. i + n]) catch 0;
                if (cp > 0xFF) return it.failCode("TCL VALUE BYTES", "expected code point values below 0xff but value at byte offset {d} was 0x{x}", .{ at, cp });
            }
            i += n;
        }
    }
    return toBytes(it, s);
}

/// The text of `v` for `binary decode`: one byte for each character. No
/// form of `binary decode` has a character above U+00FF, so such a
/// character is a byte with the top bit, which each form refuses or
/// skips. The low 6 bits stay, since `uuLoose` reads them.
fn decodeText(it: *Interp, v: Value) Error![]const u8 {
    const b = try bytesOf(it, v);
    if (v == .bytes) return b;
    const s = try it.str(v);
    if (b.len == s.len) return b;
    const out = try it.alloc().dupe(u8, b);
    var i: usize = 0;
    for (out) |*x| {
        const d = ucd.next(s, i);
        if (d.cp > 0xFF) x.* = 0x80 | @as(u8, @as(u7, @truncate(d.cp)));
        i += d.len;
    }
    return out;
}

/// A byte array value of `b`, a result of `binary`. `b` must not change
/// after the call.
pub fn bytesValue(it: *Interp, b: []const u8) Error!Value {
    if (b.len == 0) return Value.empty;
    return value.newBytes(it.alloc(), b);
}

/// A byte array value of `b`, which has no byte of 0x80 or more.
fn asciiValue(it: *Interp, b: []const u8) Error!Value {
    if (b.len == 0) return Value.empty;
    return value.newAsciiBytes(it.alloc(), b);
}

/// The string of bytes: a byte above 127 becomes the character with
/// that number. One allocation of the exact size.
pub fn fromBytes(it: *Interp, b: []const u8) Error![]const u8 {
    if (isAscii(b)) return b;
    var high: usize = 0;
    for (b) |c| high += c >> 7;
    // One byte more for the store of the second byte after the last
    // character. Each byte writes two bytes with no branch, and the
    // place moves by one or two: binary data has no pattern for the
    // branch predictor.
    const out = try it.alloc().alloc(u8, b.len + high + 1);
    var o: usize = 0;
    for (b) |c| {
        const hi = c >> 7;
        out[o] = if (hi != 0) 0xC0 | (c >> 6) else c;
        out[o + 1] = 0x80 | (c & 0x3F);
        o += 1 + hi;
    }
    return out[0 .. b.len + high];
}

const Field = struct { type: u8, unsigned: bool, count: ?usize, star: bool };

/// The largest count of a field of `binary format`: the size limit of
/// a value, as for `string repeat` and the width of `format`, 256 MiB.
/// The memory limit is checked before each allocation.
const format_max: usize = 1 << 28;
const scan_max: usize = std.math.maxInt(usize);

/// The next field of a format, or null at its end. A count above `max`
/// is an error: `binary format` makes the bytes of each count, so its
/// limit keeps the memory small, and `binary scan` reads only the bytes
/// that the value has, so it takes each count, as Tcl does: a count past
/// the end of the value gives no variable.
fn nextField(it: *Interp, fmt: []const u8, pos: *usize, max: usize) Error!?Field {
    while (pos.* < fmt.len and fmt[pos.*] == ' ') pos.* += 1;
    if (pos.* >= fmt.len) return null;
    var f: Field = .{ .type = fmt[pos.*], .unsigned = false, .count = null, .star = false };
    pos.* += 1;
    if (pos.* < fmt.len and fmt[pos.*] == 'u') {
        f.unsigned = true;
        pos.* += 1;
    }
    if (pos.* < fmt.len and fmt[pos.*] == '*') {
        f.star = true;
        pos.* += 1;
    } else if (pos.* < fmt.len and std.ascii.isDigit(fmt[pos.*])) {
        var n: usize = 0;
        while (pos.* < fmt.len and std.ascii.isDigit(fmt[pos.*])) : (pos.* += 1) {
            n = n *| 10 +| (fmt[pos.*] - '0');
        }
        if (n > max) return it.fail("the count of a binary field is too large", .{});
        f.count = n;
    }
    return f;
}

/// The size and the byte order of a number field, or null.
fn numSpec(t: u8) ?struct { size: usize, big: bool, float: bool } {
    return switch (t) {
        'c' => .{ .size = 1, .big = false, .float = false },
        's', 't' => .{ .size = 2, .big = false, .float = false },
        'S' => .{ .size = 2, .big = true, .float = false },
        'i', 'n' => .{ .size = 4, .big = false, .float = false },
        'I' => .{ .size = 4, .big = true, .float = false },
        'w', 'm' => .{ .size = 8, .big = false, .float = false },
        'W' => .{ .size = 8, .big = true, .float = false },
        'f', 'r' => .{ .size = 4, .big = false, .float = true },
        'R' => .{ .size = 4, .big = true, .float = true },
        'd', 'q' => .{ .size = 8, .big = false, .float = true },
        'Q' => .{ .size = 8, .big = true, .float = true },
        else => null,
    };
}

/// Writes `bytes` at the place `cur.*` of `out`, over the bytes there,
/// and moves `cur.*` past them. The output grows when it is shorter.
fn putAt(a: std.mem.Allocator, out: *std.ArrayList(u8), cur: *usize, bytes: []const u8) std.mem.Allocator.Error!void {
    const end = cur.* + bytes.len;
    if (end > out.items.len) try out.appendNTimes(a, 0, end - out.items.len);
    @memcpy(out.items[cur.*..end], bytes);
    cur.* = end;
}

/// `binary format`. Each field writes at a cursor: `X` and `@` move it
/// back, and a later field writes over the bytes there and keeps the
/// bytes after it, as Tcl does, so `a*X3a2 foobar x` is "foox\x00r". The
/// result is each byte up to the furthest place written.
fn binaryFormat(it: *Interp, argv: []const Value) Error!Value {
    if (argv.len < 3) return it.wrongArgs("binary format formatString ?arg ...?");
    const a = it.alloc();
    const fmt = try it.str(argv[2]);
    var out: std.ArrayList(u8) = .empty;
    var cur: usize = 0;
    var tmp: std.ArrayList(u8) = .empty;
    var arg: usize = 3;
    var pos: usize = 0;
    while (try nextField(it, fmt, &pos, format_max)) |f| {
        tmp.clearRetainingCapacity();
        if (f.type == 'x') {
            if (f.star) return it.fail("cannot use \"*\" in format string with \"x\"", .{});
            try tmp.appendNTimes(a, 0, f.count orelse 1);
            try putAt(a, &out, &cur, tmp.items);
            continue;
        }
        if (f.type == 'X') {
            cur = if (f.star) 0 else cur - @min(f.count orelse 1, cur);
            continue;
        }
        if (f.type == '@') {
            const n = if (f.star) out.items.len else f.count orelse return it.fail("missing count for \"@\" field specifier", .{});
            if (n > out.items.len) try out.appendNTimes(a, 0, n - out.items.len);
            cur = n;
            continue;
        }
        if (arg >= argv.len) return it.fail("not enough arguments for all format specifiers", .{});
        const v = argv[arg];
        arg += 1;
        if (f.type == 'a' or f.type == 'A') {
            const bytes = try bytesOf(it, v);
            const n = if (f.star) bytes.len else f.count orelse 1;
            try tmp.appendSlice(a, bytes[0..@min(n, bytes.len)]);
            if (n > bytes.len) try tmp.appendNTimes(a, if (f.type == 'a') 0 else ' ', n - bytes.len);
            try putAt(a, &out, &cur, tmp.items);
            continue;
        }
        if (f.type == 'h' or f.type == 'H' or f.type == 'b' or f.type == 'B') {
            const digits = try it.str(v);
            const bits: usize = if (f.type == 'h' or f.type == 'H') 4 else 1;
            const n = if (f.star) digits.len else f.count orelse 1;
            const per = 8 / bits;
            try tmp.appendNTimes(a, 0, (n + per - 1) / per);
            for (0..@min(n, digits.len)) |k| {
                const d = std.fmt.charToDigit(digits[k], if (bits == 4) 16 else 2) catch
                    return it.fail("expected {s} string but got \"{s}\" instead", .{ if (bits == 4) "hexadecimal" else "binary", digits });
                const in_byte = k % per;
                const high_first = f.type == 'H' or f.type == 'B';
                const shift: u3 = @intCast(if (high_first) (per - 1 - in_byte) * bits else in_byte * bits);
                tmp.items[k / per] |= @as(u8, d) << shift;
            }
            try putAt(a, &out, &cur, tmp.items);
            continue;
        }
        const spec = numSpec(f.type) orelse return it.fail("bad field specifier \"{c}\"", .{f.type});
        var vals: []const Value = &.{v};
        if (f.count != null or f.star) {
            vals = try it.list(v);
            if (f.count) |n| {
                if (n > vals.len) return it.fail("number of elements in list does not match count", .{});
                vals = vals[0..n];
            }
        }
        for (vals) |x| {
            var bits: u64 = 0;
            if (spec.float) {
                var d = try it.real(x);
                // Tcl 8.6 gives the largest finite float for a double beyond
                // the float range. Tcl 9.1 does it up to the middle between that float and
                // Inf, and gives Inf above the middle.
                if (spec.size == 4 and !std.math.isNan(d) and @abs(d) > std.math.floatMax(f32) and (!it.tcl9() or @abs(d) <= 0x1.ffffffp127))
                    d = std.math.copysign(@as(f64, std.math.floatMax(f32)), d);
                bits = if (spec.size == 8) @bitCast(d) else @as(u32, @bitCast(@as(f32, @floatCast(d))));
            } else bits = @bitCast(try fieldInt(it, x));
            for (0..spec.size) |k| {
                const sh: u6 = @intCast(8 * (if (spec.big) spec.size - 1 - k else k));
                try tmp.append(a, @truncate(bits >> sh));
            }
        }
        try putAt(a, &out, &cur, tmp.items);
    }
    return bytesValue(it, out.items);
}

/// The error of Tcl 8.6 for a key of `lsort -integer` that `wide86`
/// does not read: an overflow for an integer of more than 64 bits.
fn wideFail86(it: *Interp, v: Value) Error!i64 {
    if (v != .double and bigint.isIntegerText(try it.str(v))) {
        const msg = "integer value too large to represent";
        return it.failCode("ARITH IOVERFLOW {" ++ msg ++ "}", msg, .{});
    }
    return it.int(v);
}

/// The integer of a field of `binary format`, as in Tcl: Tcl 8.6 takes
/// an integer from -2**63 to 2**64-1 and gives an overflow error for a
/// larger one, and Tcl 9.1 takes the low 64 bits of any integer. The
/// field keeps the low bytes of the result.
fn fieldInt(it: *Interp, x: Value) Error!i64 {
    return it.int(x) catch |e| {
        if (x == .double) return e;
        if (!bigint.isIntegerText(try it.str(x))) return e;
        if (it.tcl == .v8_6) {
            const hi = try bigint.compare(it, x, .{ .str = "18446744073709551615" });
            const lo = try bigint.compare(it, x, .{ .str = "-9223372036854775808" });
            if (hi == .gt or lo == .lt) {
                const msg = "integer value too large to represent";
                return it.failCode("ARITH IOVERFLOW {" ++ msg ++ "}", msg, .{});
            }
        }
        return bigint.low64(it, x);
    };
}

fn binaryScan(it: *Interp, argv: []const Value) Error!Value {
    if (argv.len < 4) return it.wrongArgs("binary scan value formatString ?varName ...?");
    const a = it.alloc();
    const data = try bytesStrict(it, argv[2]);
    const fmt = try it.str(argv[3]);
    var arg: usize = 4;
    var pos: usize = 0;
    var at: usize = 0;
    var done: i64 = 0;
    while (try nextField(it, fmt, &pos, scan_max)) |f| {
        if (f.type == 'x') {
            at = if (f.star) data.len else @min(data.len, at + (f.count orelse 1));
            continue;
        }
        if (f.type == 'X') {
            at = if (f.star) 0 else at - @min(at, f.count orelse 1);
            continue;
        }
        if (f.type == '@') {
            at = if (f.star) data.len else @min(data.len, f.count orelse return it.fail("missing count for \"@\" field specifier", .{}));
            continue;
        }
        if (numSpec(f.type) == null and std.mem.indexOfScalar(u8, "aAbBhHC", f.type) == null) return it.fail("bad field specifier \"{c}\"", .{f.type});
        if (arg >= argv.len) return it.fail("not enough arguments for all format specifiers", .{});
        const name = try it.str(argv[arg]);
        arg += 1;
        const rest = data.len - at;
        // `C` is in Tcl 9.1 only: the bytes of the field before its
        // first zero byte (TIP 586).
        const c_string = f.type == 'C' and it.tcl9();
        if (f.type == 'a' or f.type == 'A' or c_string) {
            const n = if (f.star) rest else f.count orelse 1;
            if (n > rest) break;
            var bytes = data[at .. at + n];
            if (f.type == 'A') bytes = std.mem.trimEnd(u8, bytes, " \x00");
            if (c_string) bytes = bytes[0 .. std.mem.indexOfScalar(u8, bytes, 0) orelse bytes.len];
            try it.setVar(name, try bytesValue(it, bytes));
            at += n;
            done += 1;
            continue;
        }
        if (f.type == 'h' or f.type == 'H' or f.type == 'b' or f.type == 'B') {
            const bits: usize = if (f.type == 'h' or f.type == 'H') 4 else 1;
            const per = 8 / bits;
            const n = if (f.star) rest * per else f.count orelse 1;
            if ((n + per - 1) / per > rest) break;
            const text = try a.alloc(u8, n);
            for (text, 0..) |*ch, k| {
                const in_byte = k % per;
                const high_first = f.type == 'H' or f.type == 'B';
                const shift: u3 = @intCast(if (high_first) (per - 1 - in_byte) * bits else in_byte * bits);
                const d = (data[at + k / per] >> shift) & (if (bits == 4) @as(u8, 15) else 1);
                ch.* = "0123456789abcdef"[d];
            }
            try it.setVar(name, .{ .str = text });
            at += (n + per - 1) / per;
            done += 1;
            continue;
        }
        const spec = numSpec(f.type) orelse return it.fail("bad field specifier \"{c}\"", .{f.type});
        const n = if (f.star) rest / spec.size else f.count orelse 1;
        if (n > rest / spec.size) break;
        const vals = try a.alloc(Value, n);
        for (vals) |*x| {
            var bits: u64 = 0;
            for (0..spec.size) |k| {
                const sh: u6 = @intCast(8 * (if (spec.big) spec.size - 1 - k else k));
                bits |= @as(u64, data[at + k]) << sh;
            }
            at += spec.size;
            if (spec.float) {
                x.* = .{ .double = if (spec.size == 8) @bitCast(bits) else @as(f32, @bitCast(@as(u32, @truncate(bits)))) };
            } else if (f.unsigned and spec.size == 8 and bits > std.math.maxInt(i64)) {
                // An unsigned 64-bit value above the largest i64 is a bigint.
                const text = try std.fmt.allocPrint(a, "{d}", .{bits});
                x.* = (try bigint.canonical(it, text)) orelse .{ .str = text };
            } else if (f.unsigned or spec.size == 8) {
                x.* = .{ .int = @bitCast(bits) };
            } else {
                const sh: u6 = @intCast(64 - 8 * spec.size);
                x.* = .{ .int = @as(i64, @bitCast(bits << sh)) >> sh };
            }
        }
        const single = f.count == null and !f.star;
        try it.setVar(name, if (single) vals[0] else try value.wrapList(a, vals));
        done += 1;
    }
    return .{ .int = done };
}

pub fn cmdBinary(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("binary subcommand ?arg ...?");
    const word = try it.str(argv[1]);
    // A unique prefix is the subcommand, as in Tcl: `binary f` is
    // `binary format`.
    const names = [_][]const u8{ "decode", "encode", "format", "scan" };
    var sub: []const u8 = "";
    for (names) |name| {
        if (word.len > 0 and std.mem.startsWith(u8, name, word)) {
            if (sub.len > 0) {
                sub = "";
                break;
            }
            sub = name;
        }
    }
    if (eql(sub, "format")) return binaryFormat(it, argv);
    if (eql(sub, "scan")) return binaryScan(it, argv);
    if (eql(sub, "encode") or eql(sub, "decode")) return binaryCode(it, argv, eql(sub, "encode"));
    return it.fail("unknown or ambiguous subcommand \"{s}\": must be decode, encode, format, or scan", .{word});
}

fn uuChar(v: u32) u8 {
    return if (v == 0) '`' else @intCast(v + 32);
}

/// `binary encode uuencode` and `binary decode uuencode`.
fn uuCode(it: *Interp, argv: []const Value, encode: bool) Error!Value {
    const a = it.alloc();
    if (argv.len < 4) {
        if (encode) return it.wrongArgs("binary encode uuencode ?-maxlen len? ?-wrapchar char? data");
        return it.wrongArgs("binary decode uuencode ?options? data");
    }
    var strict = false;
    var maxlen: i64 = 61;
    var wrap: []const u8 = "\n";
    var i: usize = 3;
    while (i < argv.len - 1) : (i += 1) {
        const o = try it.str(argv[i]);
        if (!encode and eql(o, "-strict")) {
            strict = true;
        } else if (encode and eql(o, "-maxlen") and i + 1 < argv.len - 1) {
            i += 1;
            maxlen = try it.int86(argv[i]);
            if (maxlen < 5 or maxlen > 85) return it.failCode("TCL BINARY ENCODE LINE_LENGTH", "line length out of range", .{});
        } else if (encode and eql(o, "-wrapchar") and i + 1 < argv.len - 1) {
            i += 1;
            wrap = try it.str(argv[i]);
            // A decoder reads the text up to the newline as a part of
            // the line, so only a tab, VT, FF, and CR can be there.
            for (wrap) |c| switch (c) {
                '\t', 0x0B, 0x0C, '\r' => {},
                '\n' => break,
                else => return it.failCode("TCL BINARY ENCODE WRAPCHAR", "invalid wrapchar; will defeat decoding", .{}),
            };
        } else if (encode) {
            return it.fail("bad option \"{s}\": must be -maxlen or -wrapchar", .{o});
        } else return it.fail("bad option \"{s}\": must be -strict", .{o});
    }
    const src = argv[argv.len - 1];
    const data = try if (encode) bytesStrict(it, src) else decodeText(it, src);
    var out: std.ArrayList(u8) = .empty;
    if (encode) {
        const bytes = data;
        const per_line: usize = @intCast(@divFloor(maxlen - 1, 4) * 3);
        var k: usize = 0;
        while (k < bytes.len) {
            const n = @min(per_line, bytes.len - k);
            try out.append(a, uuChar(@intCast(n)));
            var g: usize = 0;
            while (g < n) : (g += 3) {
                const left = n - g;
                const b0: u32 = bytes[k + g];
                const b1: u32 = if (left > 1) bytes[k + g + 1] else 0;
                const b2: u32 = if (left > 2) bytes[k + g + 2] else 0;
                try out.append(a, uuChar(b0 >> 2));
                try out.append(a, uuChar((b0 & 3) << 4 | b1 >> 4));
                if (left > 1) try out.append(a, uuChar((b1 & 15) << 2 | b2 >> 6));
                if (left > 2) try out.append(a, uuChar(b2 & 63));
            }
            try out.appendSlice(a, wrap);
            k += n;
        }
        return if (isAscii(wrap)) asciiValue(it, out.items) else bytesValue(it, out.items);
    }
    return bytesValue(it, if (strict) try uuStrict(it, src, data) else try uuLoose(it, src, data));
}

/// `binary decode uuencode -strict`, as Tcl reads it: the groups of
/// `uuLoose`, with these checks. A character outside the 64 of uuencode
/// is an error, and so is white space other than a space before a
/// length character. A newline in a group, also at its start, is an
/// error: a whole line stops before its newline; other white space sets a place as a
/// character outside the 64 does in `uuLoose`. At the
/// end of the text a short group has the value 32 in each missing place,
/// and a line with fewer bytes than its length is an error. The newline
/// after a whole line is skipped.
fn uuStrict(it: *Interp, src: Value, data: []const u8) Error![]const u8 {
    const a = it.alloc();
    var out: std.ArrayList(u8) = .empty;
    const short = "short uuencode data";
    var pos: usize = 0;
    while (pos < data.len) {
        const c = data[pos];
        if (c < ' ' or c > '`') return badChar(it, "uuencode character", src, pos);
        const want: usize = (c - 32) & 63;
        pos += 1;
        var made: usize = 0;
        while (true) {
            var vals = [4]u32{ 32, 32, 32, 32 };
            var have: usize = 0;
            var cut = false;
            while (have < 4 and pos < data.len) {
                const d = data[pos];
                if (d == '\n') {
                    cut = true;
                    break;
                }
                pos += 1;
                // White space sets the place that the next character
                // sets again, as in `uuLoose`.
                vals[have] = (d -% 32) & 63;
                if (d != ' ' and std.ascii.isWhitespace(d)) continue;
                if (d < ' ' or d > '`') return badChar(it, "uuencode character", src, pos - 1);
                have += 1;
            }
            // A whole line stops before its newline, so a newline in a
            // group, also at its start, cuts the line short.
            if (cut) return it.failCode("TCL BINARY DECODE SHORT", short, .{});
            const v = vals[0] << 18 | vals[1] << 12 | vals[2] << 6 | vals[3];
            for ([3]u8{ @truncate(v >> 16), @truncate(v >> 8), @truncate(v) }) |b| {
                if (made < want) {
                    try out.append(a, b);
                    made += 1;
                }
            }
            if (made >= want or pos >= data.len) break;
        }
        if (made < want) return it.failCode("TCL BINARY DECODE SHORT", short, .{});
        if (pos < data.len and data[pos] == '\n') pos += 1;
    }
    return out.items;
}

/// `binary decode uuencode` with no `-strict`, as Tcl reads it. Each
/// line is a length character and then groups of 4 characters, at least
/// one group, until the line has its bytes; the next character starts
/// the next line, with or without a newline. White space other than a
/// space before a length character is skipped. In a group, a character outside the 64 of
/// uuencode sets the place that the next character then sets again, and
/// a place with no character has the value 32. A group gives its bytes
/// up to the length of the line. A length character outside the 64 is
/// an error.
fn uuLoose(it: *Interp, src: Value, data: []const u8) Error![]const u8 {
    const a = it.alloc();
    var out: std.ArrayList(u8) = .empty;
    var pos: usize = 0;
    while (pos < data.len) {
        const c = data[pos];
        // A space is the length 0, so it is not skipped.
        if (c != ' ' and std.ascii.isWhitespace(c)) {
            pos += 1;
            continue;
        }
        if (c < ' ' or c > '`') return badChar(it, "uuencode character", src, pos);
        const want: usize = (c - 32) & 63;
        pos += 1;
        var made: usize = 0;
        while (true) {
            var vals = [4]u32{ 32, 32, 32, 32 };
            var have: usize = 0;
            while (have < 4 and pos < data.len) : (pos += 1) {
                const d = data[pos];
                vals[have] = (d -% 32) & 63;
                if (d >= ' ' and d <= '`') have += 1;
            }
            const v = vals[0] << 18 | vals[1] << 12 | vals[2] << 6 | vals[3];
            for ([3]u8{ @truncate(v >> 16), @truncate(v >> 8), @truncate(v) }) |b| {
                if (made < want) {
                    try out.append(a, b);
                    made += 1;
                }
            }
            if (made >= want or pos >= data.len) break;
        }
    }
    return out.items;
}

const b64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

const b64_simd = @import("b64_simd");

/// True when the vector loops of `b64_simd` run on this CPU. On x86-64
/// the module has the AVX2 features of src/crypto, so it needs the
/// check of `aead.impl`.
fn simd64() bool {
    if (!b64_simd.enabled) return false;
    if (@import("builtin").cpu.arch != .x86_64) return true;
    return @import("tls/aead.zig").impl() == .x86_avx2;
}

const hex_digits = "0123456789abcdef";

/// `binary encode` and `binary decode` for hex and base64.
fn binaryCode(it: *Interp, argv: []const Value, encode: bool) Error!Value {
    const a = it.alloc();
    if (argv.len < 3) return it.wrongArgs("binary encode|decode format ?-option value ...? data");
    const form = try it.str(argv[2]);
    const is_hex = eql(form, "hex");
    if (eql(form, "uuencode")) return uuCode(it, argv, encode);
    if (!is_hex and !eql(form, "base64")) return it.fail("unknown or ambiguous subcommand \"{s}\": must be base64, hex, or uuencode", .{form});
    if (argv.len < 4) {
        if (encode) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"binary encode {s} {s}\"", .{ form, if (is_hex) "data" else "?-maxlen len? ?-wrapchar char? data" });
        return it.failCode("TCL WRONGARGS", "wrong # args: should be \"binary decode {s} ?options? data\"", .{form});
    }
    var strict = false;
    var maxlen: usize = 0;
    var wrap: []const u8 = "\n";
    var i: usize = 3;
    while (i < argv.len - 1) : (i += 1) {
        const o = try it.str(argv[i]);
        if (!encode and eql(o, "-strict")) {
            strict = true;
        } else if (encode and !is_hex and eql(o, "-maxlen") and i + 1 < argv.len - 1) {
            i += 1;
            const n = try it.int86(argv[i]);
            if (n < 0) return it.failCode("TCL BINARY ENCODE LINE_LENGTH", "line length out of range", .{});
            maxlen = @intCast(n);
        } else if (encode and !is_hex and eql(o, "-wrapchar") and i + 1 < argv.len - 1) {
            i += 1;
            wrap = try it.str(argv[i]);
        } else if (encode) {
            if (is_hex) return it.fail("wrong # args: should be \"binary encode hex data\"", .{});
            return it.fail("bad option \"{s}\": must be -maxlen or -wrapchar", .{o});
        } else return it.fail("bad option \"{s}\": must be -strict", .{o});
    }
    const src = argv[argv.len - 1];
    const data = try if (encode) bytesStrict(it, src) else decodeText(it, src);
    var out: std.ArrayList(u8) = .empty;
    if (encode) {
        const bytes = data;
        if (is_hex) {
            const hex = try a.alloc(u8, bytes.len * 2);
            const did = if (simd64()) b64_simd.hexEncode(hex, bytes) else 0;
            for (bytes[did..], did..) |b, k| hex[2 * k ..][0..2].* = .{ hex_digits[b >> 4], hex_digits[b & 15] };
            return asciiValue(it, hex);
        }
        const text = try encode64(a, bytes);
        if (maxlen == 0 or text.len <= maxlen) return asciiValue(it, text);
        // The lines of `maxlen` characters, with `wrap` after each full
        // line but the last.
        const breaks = (text.len - 1) / maxlen;
        const wrapped = try a.alloc(u8, text.len + breaks * wrap.len);
        var o: usize = 0;
        var k: usize = 0;
        while (k < text.len) : (k += maxlen) {
            const line = text[k..@min(text.len, k + maxlen)];
            @memcpy(wrapped[o..][0..line.len], line);
            o += line.len;
            if (k + maxlen < text.len) {
                @memcpy(wrapped[o..][0..wrap.len], wrap);
                o += wrap.len;
            }
        }
        return if (isAscii(wrap)) asciiValue(it, wrapped) else .{ .str = wrapped };
    }
    if (is_hex) {
        const hbuf = try a.alloc(u8, data.len / 2);
        // Whole blocks of hex digits; the loop below does the rest.
        const did = if (simd64()) b64_simd.hexDecode(hbuf, data) else 0;
        var made: usize = did / 2;
        var half: ?u8 = null;
        for (data[did..], did..) |ch, pos| {
            const d = std.fmt.charToDigit(ch, 16) catch {
                if (!strict and std.ascii.isWhitespace(ch)) continue;
                return badChar(it, "hexadecimal digit", src, pos);
            };
            if (half) |h| {
                hbuf[made] = h << 4 | d;
                made += 1;
                half = null;
            } else half = d;
        }
        // Tcl drops a last digit that has no pair, also with -strict.
        out.items = hbuf[0..made];
        return bytesValue(it, out.items);
    }
    // Each four characters give three bytes at most.
    const buf = try a.alloc(u8, data.len / 4 * 3 + 3);
    var made: usize = 0;
    // Groups of four valid characters give three bytes each. The first
    // other character ends this loop, and the loop below goes on from it.
    var start: usize = 0;
    if (simd64()) {
        start = b64_simd.decode(buf, data);
        made = start / 4 * 3;
    }
    while (start + 4 <= data.len) : (start += 4) {
        const d0 = b64_value[data[start]];
        const d1 = b64_value[data[start + 1]];
        const d2 = b64_value[data[start + 2]];
        const d3 = b64_value[data[start + 3]];
        if ((d0 | d1 | d2 | d3) >= 64) break;
        const v = @as(u32, d0) << 18 | @as(u32, d1) << 12 | @as(u32, d2) << 6 | d3;
        buf[made] = @truncate(v >> 16);
        buf[made + 1] = @truncate(v >> 8);
        buf[made + 2] = @truncate(v);
        made += 3;
    }
    // The rest goes in groups of four places, as in Tcl. With no
    // -strict, a character outside the alphabet has no place. A "=" in
    // place 2 or 3 is padding: the group is the last one, and only a "="
    // can fill its other places. With no -strict, a "=" in place 0 or 1
    // has the value 0, and in place 1 it is padding also. The end of the
    // text fills places 2 and 3 with padding.
    var pos = start;
    while (pos < data.len) {
        var v: u32 = 0;
        var cut: usize = 0;
        var slot: usize = 0;
        while (slot < 4) {
            var ch: u8 = '=';
            if (pos < data.len) {
                ch = data[pos];
                pos += 1;
            } else if (slot <= 1) {
                if (strict and slot == 1) return badBase64(it, src, pos - 1);
                cut = 3;
                break;
            }
            const d = b64_value[ch];
            if (cut > 0) {
                if (ch == '=' and slot > 1) {
                    v <<= 6;
                    cut += 1;
                } else if (strict) {
                    return badBase64(it, src, pos - 1);
                } else continue;
            } else if (d < 64) {
                v = v << 6 | d;
            } else if (ch == '=' and (slot > 1 or !strict)) {
                v <<= 6;
                if (slot > 0) cut += 1;
            } else if (strict) {
                return badBase64(it, src, pos - 1);
            } else continue;
            slot += 1;
        }
        const three = [3]u8{ @truncate(v >> 16), @truncate(v >> 8), @truncate(v) };
        const keep = 3 - @min(cut, 3);
        @memcpy(buf[made..][0..keep], three[0..keep]);
        made += keep;
        if (cut > 0) {
            // The text ends at the padding. -strict permits no more text.
            if (strict and pos < data.len) return badBase64(it, src, pos - 1);
            break;
        }
    }
    return bytesValue(it, buf[0..made]);
}

fn badBase64(it: *Interp, src: Value, pos: usize) Error {
    return badChar(it, "base64 character", src, pos);
}

/// The error of a character that a decoder cannot read, as in Tcl: Tcl
/// 9.1 adds the number of the character. `pos` counts the characters of
/// the text `src`.
fn badChar(it: *Interp, comptime kind: []const u8, src: Value, pos: usize) Error {
    const code = "TCL BINARY DECODE INVALID";
    const s = try it.str(src);
    var i: usize = 0;
    for (0..pos) |_| i += ucd.next(s, i).len;
    const d = ucd.next(s, i);
    const ch = s[i..][0..d.len];
    if (it.tcl == .v8_6) return it.failCode(code, "invalid " ++ kind ++ " \"{s}\" at position {d}", .{ ch, pos });
    return it.failCode(code, "invalid " ++ kind ++ " \"{s}\" (U+{X:0>6}) at position {d}", .{ ch, d.cp, pos });
}

/// The value of each base64 character, and 255 for any other byte.
const b64_value: [256]u8 = blk: {
    var t: [256]u8 = @splat(255);
    for (b64, 0..) |c, i| t[c] = @intCast(i);
    break :blk t;
};

/// The two base64 characters of each 12-bit value.
const b64_pairs: [4096][2]u8 = blk: {
    @setEvalBranchQuota(20000);
    var t: [4096][2]u8 = undefined;
    for (0..4096) |v| t[v] = .{ b64[v >> 6], b64[v & 63] };
    break :blk t;
};

/// The base64 text of `bytes` with no line breaks. One allocation.
fn encode64(a: std.mem.Allocator, bytes: []const u8) Error![]const u8 {
    const out = try a.alloc(u8, (bytes.len + 2) / 3 * 4);
    var o: usize = 0;
    var k: usize = 0;
    if (simd64()) {
        k = b64_simd.encode(out, bytes);
        o = k / 3 * 4;
    }
    // Two characters for each 12 bits, from one table.
    while (k + 3 <= bytes.len) : (k += 3) {
        const v = @as(u32, bytes[k]) << 16 | @as(u32, bytes[k + 1]) << 8 | bytes[k + 2];
        out[o..][0..2].* = b64_pairs[v >> 12];
        out[o + 2 ..][0..2].* = b64_pairs[v & 0xfff];
        o += 4;
    }
    const rest = bytes.len - k;
    if (rest > 0) {
        const v = @as(u32, bytes[k]) << 16 | (if (rest > 1) @as(u32, bytes[k + 1]) << 8 else 0);
        out[o] = b64[v >> 18];
        out[o + 1] = b64[(v >> 12) & 63];
        out[o + 2] = if (rest > 1) b64[(v >> 6) & 63] else '=';
        out[o + 3] = '=';
    }
    return out;
}

// ---- scan ----

/// The set of characters of `%[...]`.
const CharSet = struct {
    negate: bool = false,
    /// The ASCII characters, one test for each.
    ascii: [4]u32 = @splat(0),
    /// The ranges with a character above U+007F.
    wide: std.ArrayList([2]u21) = .empty,

    fn add(set: *CharSet, a: std.mem.Allocator, x: u21, y: u21) !void {
        const lo = @min(x, y);
        const hi = @max(x, y);
        var c = lo;
        while (c <= @min(hi, 127)) : (c += 1) set.ascii[c >> 5] |= @as(u32, 1) << @intCast(c & 31);
        if (hi > 127) try set.wide.append(a, .{ lo, hi });
    }

    fn has(set: *const CharSet, c: u21) bool {
        const hit = if (c < 128)
            set.ascii[c >> 5] >> @intCast(c & 31) & 1 != 0
        else for (set.wide.items) |r| {
            if (c >= r[0] and c <= r[1]) break true;
        } else false;
        return hit != set.negate;
    }

    /// Reads the set of the format `f` after its `[`, and gives the
    /// place after the `]`, or null when there is none. A `-` or a `]`
    /// in the first place is a member. A character before a `-` is not
    /// yet a member: it is the start of a range, and only a `-` before
    /// the `]` adds it with the `-`. So `+--` has only `-`, and in
    /// `a-c-e` the second range is `a` to `e`, as in Tcl.
    fn read(set: *CharSet, a: std.mem.Allocator, f: []const u8, from: usize) !?usize {
        var i = from;
        if (i < f.len and f[i] == '^') {
            set.negate = true;
            i += 1;
        }
        var start: u21 = 0;
        if (i < f.len and (f[i] == ']' or f[i] == '-')) {
            start = f[i];
            try set.add(a, start, start);
            i += 1;
        }
        while (i < f.len and f[i] != ']') {
            const d = ucd.next(f, i);
            i += d.len;
            if (i >= f.len) break;
            if (f[i] == '-') {
                start = d.cp;
            } else if (d.cp != '-') {
                try set.add(a, d.cp, d.cp);
            } else if (f[i] == ']') {
                try set.add(a, start, start);
                try set.add(a, '-', '-');
            } else {
                const end = ucd.next(f, i);
                try set.add(a, start, end.cp);
                i += end.len;
            }
        }
        return if (i < f.len) i + 1 else null;
    }
};

/// The length in bytes of the character of `s` at `i` when it is white
/// space, or 0. Tcl skips the white space of Unicode.
fn wsLen(s: []const u8, i: usize) usize {
    const d = ucd.next(s, i);
    return if (ucd.isSpace(d.cp)) d.len else 0;
}

/// The place after the white space of `s` at `from`.
fn skipWs(s: []const u8, from: usize) usize {
    var i = from;
    while (i < s.len) {
        const n = wsLen(s, i);
        if (n == 0) break;
        i += n;
    }
    return i;
}

/// The count of the first characters of `s` that are the first ones of
/// `word`, in any case.
fn foldedStart(s: []const u8, word: []const u8) usize {
    var n: usize = 0;
    while (n < @min(s.len, word.len) and std.ascii.toLower(s[n]) == word[n]) n += 1;
    return n;
}

/// Marks a position of `%n$` that received no value.
const unset_mark: Value = .{ .str = "\x00unset" };

fn isMark(v: Value) bool {
    return v == .str and v.str.ptr == unset_mark.str.ptr;
}

/// Stores a scanned value: in order, or at the index of `%n$`.
fn place(a: std.mem.Allocator, out: *std.ArrayList(Value), target: ?usize, v: Value) !void {
    const k = target orelse return out.append(a, v);
    while (out.items.len <= k) try out.append(a, unset_mark);
    out.items[k] = v;
}

const bad_conv = "bad scan conversion character \"{s}\"";
const mixed = "cannot mix \"%\" and \"%n$\" conversion specifiers";
const unassigned = "variable is not assigned by any conversion specifiers";
const unsigned_big = "unsigned bignum scans are invalid";

/// `scan string format ?varName ...?`. With no variables, the result
/// is the list of the values.
pub fn cmdScan(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 3) return it.wrongArgs("scan string format ?varName ...?");
    const a = it.alloc();
    const s = try it.str(argv[1]);
    const f = try it.str(argv[2]);
    const vars = argv[3..];
    var out: std.ArrayList(Value) = .empty;
    var si: usize = 0;
    var fi: usize = 0;
    var wanted: usize = 0;
    // The conversions done, also with `*`. When the input ends before
    // the first one, the result is an underflow.
    var done: usize = 0;
    var under = false;
    var stopped = false;
    var no_unsigned = false;
    var saw_xpg = false;
    var saw_seq = false;
    var used: std.ArrayList(usize) = .empty;
    // With no variables, an index of `%n$` is at most this count.
    var conversions: usize = 0;
    for (f, 0..) |x, k| {
        if (x == '%' and (k + 1 >= f.len or f[k + 1] != '%')) conversions += 1;
    }
    while (fi < f.len) {
        const c = f[fi];
        const ws = wsLen(f, fi);
        if (ws > 0) {
            if (!stopped) si = skipWs(s, si);
            fi += ws;
            continue;
        }
        if (c != '%' or (fi + 1 < f.len and f[fi + 1] == '%')) {
            if (c == '%') fi += 1;
            const lit = f[fi..][0..ucd.next(f, fi).len];
            fi += lit.len;
            if (!stopped) {
                if (std.mem.startsWith(u8, s[si..], lit)) {
                    si += lit.len;
                } else {
                    if (si >= s.len and done == 0) under = true;
                    stopped = true;
                }
            }
            continue;
        }
        fi += 1;
        var suppress = false;
        if (fi < f.len and f[fi] == '*') {
            suppress = true;
            fi += 1;
        }
        var width: usize = 0;
        var width_at = fi;
        while (fi < f.len and std.ascii.isDigit(f[fi])) : (fi += 1) width = width *| 10 +| (f[fi] - '0');
        var target: ?usize = null;
        if (fi < f.len and f[fi] == '$') {
            if (suppress) return it.failCode("TCL FORMAT BADTYPE", bad_conv, .{"$"});
            if (saw_seq) return it.failCode("TCL FORMAT MIXEDSPECTYPES", mixed, .{});
            saw_xpg = true;
            // With no variables, the index sets the length of the result.
            if (width == 0 or width > (if (vars.len > 0) vars.len else @max(conversions, 1 << 16))) return it.failCode("TCL FORMAT INDEXRANGE", "\"%n$\" argument index out of range", .{});
            target = width - 1;
            fi += 1;
            width = 0;
            width_at = fi;
            while (fi < f.len and std.ascii.isDigit(f[fi])) : (fi += 1) width = width *| 10 +| (f[fi] - '0');
            try used.append(a, target.?);
        } else if (!suppress) {
            if (saw_xpg) return it.failCode("TCL FORMAT MIXEDSPECTYPES", mixed, .{});
            saw_seq = true;
        }
        // `ll` makes an integer of any size. In Tcl 8.6, `h`, `l`, and
        // `L` change nothing. In Tcl 9.1 an integer with no `l` has 32
        // bits, `L` is `ll`, and `j`, `q`, `z`, and `t` are `l`
        // (TIP 697). A pointer of ztcl has 64 bits in `tcl_platform`.
        const nine = it.tcl9();
        // A conversion has one size, and `h` is a size that each letter
        // can have.
        const has_width = fi > width_at;
        const size: u8 = if (fi < f.len) f[fi] else 0;
        const longs: usize = switch (size) {
            'l' => if (fi + 1 < f.len and f[fi + 1] == 'l') 2 else 1,
            'L' => if (nine) 2 else 0,
            'j', 'q', 'z', 't' => @intFromBool(nine),
            else => 0,
        };
        if (longs > 0 or size == 'h' or size == 'L') fi += if (size == 'l') longs else 1;
        if (!suppress and target == null and vars.len > 0 and wanted >= vars.len) {
            return it.failCode("TCL FORMAT FIELDVARMISMATCH", "different numbers of variable names and field specifiers", .{});
        }
        const big = longs >= 2;
        const narrow = nine and longs == 0;
        // The end of the format is the conversion U+0000, as in Tcl.
        const letter = if (fi < f.len) f[fi..][0..ucd.next(f, fi).len] else "\x00";
        var conv = letter[0];
        fi += letter.len;
        if (conv == 'E' or conv == 'G') conv = 'e';
        if (conv == 'X') conv = 'x';
        if (conv == 'c' and has_width) return it.failCode("TCL FORMAT BADWIDTH", "field width may not be specified in %c conversion", .{});
        if (conv == 'u' and big and !nine) return it.failCode("TCL FORMAT BADUNSIGNED", unsigned_big, .{});
        if ((longs > 0 or size == 'L') and std.mem.indexOfScalar(u8, "csn[", conv) != null) {
            return it.failCode("TCL FORMAT BADSIZE", "field size modifier may not be specified in %{c} conversion", .{conv});
        }
        // The set of `%[...]`.
        var set: CharSet = .{};
        if (conv == '[') {
            fi = try set.read(a, f, fi) orelse return it.failCode("TCL FORMAT BRACKET", "unmatched [ in format string", .{});
        } else if (std.mem.indexOfScalar(u8, "dioxbucsefgn", conv) == null) {
            return it.failCode("TCL FORMAT BADTYPE", bad_conv, .{letter});
        }
        if (!suppress) wanted += 1;
        if (stopped) continue;
        if (conv == 'n') {
            done += 1;
            if (!suppress) try place(a, &out, target, .{ .int = @intCast(cmds.charCount(s[0..si])) });
            continue;
        }
        if (conv != 'c' and conv != '[') si = skipWs(s, si);
        if (si >= s.len) {
            if (done == 0) under = true;
            stopped = true;
            continue;
        }
        // The width counts characters.
        var limit = s.len;
        if (width != 0) {
            limit = si;
            var k: usize = 0;
            while (k < width and limit < s.len) : (k += 1) limit += ucd.next(s, limit).len;
        }
        // A number that ends too early is an underflow when it has all
        // the characters of its width, or with no width at the end of
        // the input.
        const cut = if (width != 0) si +| width else s.len;
        var v: Value = undefined;
        switch (conv) {
            'c' => {
                const d = ucd.next(s, si);
                si += d.len;
                v = .{ .int = d.cp };
            },
            's' => {
                const start = si;
                while (si < limit and wsLen(s, si) == 0) si += ucd.next(s, si).len;
                v = .{ .str = s[start..si] };
            },
            '[' => {
                const start = si;
                while (si < limit) {
                    const d = ucd.next(s, si);
                    if (!set.has(d.cp)) break;
                    si += d.len;
                }
                if (si == start) {
                    stopped = true;
                    continue;
                }
                v = .{ .str = s[start..si] };
            },
            'f', 'e', 'g' => {
                const start = si;
                if (si < limit and (s[si] == '-' or s[si] == '+')) si += 1;
                const inf = foldedStart(s[si..limit], "infinity");
                if (inf >= 3) {
                    const neg = s[start] == '-';
                    si += if (inf == 8) 8 else 3;
                    done += 1;
                    if (!suppress) try place(a, &out, target, .{ .double = if (neg) -std.math.inf(f64) else std.math.inf(f64) });
                    continue;
                }
                // Only `%*f` reads a NaN. The start of one is a number
                // that ends too early.
                const nan = foldedStart(s[si..limit], "nan");
                if (nan == 3 and suppress) {
                    si += value.scanNumber(s[si..limit], .{}).end;
                    done += 1;
                    continue;
                }
                const word = inf + if (nan < 3) nan else 0;
                const from = si;
                si += word;
                while (word == 0 and si < limit and std.ascii.isDigit(s[si])) si += 1;
                if (word == 0 and si < limit and s[si] == '.') {
                    si += 1;
                    while (si < limit and std.ascii.isDigit(s[si])) si += 1;
                }
                // An exponent has a digit before it.
                if (si < limit and (s[si] == 'e' or s[si] == 'E') and std.mem.indexOfAny(u8, s[from..si], "0123456789") != null) {
                    var e = si + 1;
                    if (e < limit and (s[e] == '-' or s[e] == '+')) e += 1;
                    if (e < limit and std.ascii.isDigit(s[e])) {
                        while (e < limit and std.ascii.isDigit(s[e])) e += 1;
                        si = e;
                    }
                }
                const d = std.fmt.parseFloat(f64, s[start..si]) catch {
                    if (si == cut and done == 0) under = true;
                    stopped = true;
                    continue;
                };
                // Digits alone are an integer, which has no -0.
                const integer = d == 0 and std.mem.indexOfAny(u8, s[start..si], ".eE") == null;
                v = .{ .double = if (integer) 0 else d };
            },
            else => {
                var neg = false;
                if (si < limit and (s[si] == '-' or s[si] == '+')) {
                    neg = s[si] == '-';
                    si += 1;
                }
                var base: u8 = switch (conv) {
                    'x' => 16,
                    'o' => 8,
                    'b' => 2,
                    else => 10,
                };
                // The prefix of the base: 0x for `%i` and `%x`, 0b for
                // `%b`. A prefix with no digit after it is the digit 0.
                var prefix = false;
                if (conv == 'i' and si < limit and s[si] == '0') {
                    base = 8;
                    if (si + 1 < limit and (s[si + 1] == 'x' or s[si + 1] == 'X')) {
                        base = 16;
                        si += 2;
                        prefix = true;
                    }
                } else if (si + 1 < limit and s[si] == '0' and ((conv == 'x' and (s[si + 1] == 'x' or s[si + 1] == 'X')) or (conv == 'b' and (s[si + 1] == 'b' or s[si + 1] == 'B')))) {
                    si += 2;
                    prefix = true;
                }
                if (prefix and (si >= limit or (std.fmt.charToDigit(s[si], base) catch null) == null)) si -= 2;
                const digits = si;
                var n: u64 = 0;
                var over = false;
                while (si < limit) : (si += 1) {
                    const d = std.fmt.charToDigit(s[si], base) catch break;
                    const m = @mulWithOverflow(n, @as(u64, base));
                    const sum = @addWithOverflow(m[0], @as(u64, d));
                    if (m[1] != 0 or sum[1] != 0) over = true;
                    n = sum[0];
                }
                if (si == digits) {
                    if (si == cut and done == 0) under = true;
                    stopped = true;
                    continue;
                }
                if (big and conv == 'u' and neg) {
                    // Tcl 9.1 reads `%llu` at any size, and a negative
                    // integer has no unsigned form of that size. An
                    // error of the rest of the format comes first.
                    if (n != 0 or over) no_unsigned = no_unsigned or !suppress;
                    v = .{ .int = 0 };
                } else if (big and (over or n > std.math.maxInt(i64))) {
                    // The text with its sign and base, as bigint reads it.
                    const pre: []const u8 = switch (base) {
                        16 => "0x",
                        8 => "0o",
                        2 => "0b",
                        else => "",
                    };
                    const text = try std.fmt.allocPrint(a, "{s}{s}{s}", .{ if (neg) "-" else "", pre, s[digits..si] });
                    v = (try bigint.canonical(it, text)) orelse return it.fail("integer value too large to represent", .{});
                } else {
                    // Tcl 8.6 keeps the low 64 bits of an integer that 64
                    // bits hold with no sign. Tcl 9.1 does so only for one
                    // above 0 with no size. Another integer becomes the
                    // largest or the smallest one.
                    const holds = !over and (!nine or (narrow and !neg) or n <= @as(u64, std.math.maxInt(i64)) + @intFromBool(neg));
                    var x: i64 = if (neg) std.math.minInt(i64) else std.math.maxInt(i64);
                    if (holds) x = @bitCast(if (neg) 0 -% n else n);
                    // The same for 32 bits: an integer up to 4294967295
                    // keeps its low 32 bits.
                    if (narrow) x = if (x >= std.math.minInt(i32) and x <= std.math.maxInt(u32))
                        @as(i32, @truncate(x))
                    else if (neg) std.math.minInt(i32) else std.math.maxInt(i32);
                    // `%u` gives a negative integer as the unsigned
                    // integer of the same 64 bits.
                    v = if (conv == 'u' and x < 0) .{ .str = try std.fmt.allocPrint(a, "{d}", .{@as(u64, @bitCast(x))}) } else .{ .int = x };
                }
            },
        }
        done += 1;
        if (!suppress) try place(a, &out, target, v);
    }
    if (!saw_xpg and wanted < vars.len) return it.failCode("TCL FORMAT UNASSIGNED", unassigned, .{});
    if (saw_xpg) {
        const size = if (vars.len > 0) vars.len else blk: {
            var top: usize = 0;
            for (used.items) |u| top = @max(top, u + 1);
            break :blk top;
        };
        // The errors of the positions, after the errors of the format.
        const times = try a.alloc(u8, size);
        @memset(times, 0);
        for (used.items) |u| times[u] +|= 1;
        for (times) |t| {
            if (t > 1) return it.failCode("TCL FORMAT POLYASSIGNED", "variable is assigned by multiple \"%n$\" conversion specifiers", .{});
            if (t == 0 and vars.len > 0) return it.failCode("TCL FORMAT UNASSIGNED", unassigned, .{});
        }
        if (no_unsigned) return it.failCode("TCL FORMAT BADUNSIGNED", unsigned_big, .{});
        while (out.items.len < size) try out.append(a, unset_mark);
        if (vars.len == 0) {
            for (out.items) |*v| if (isMark(v.*)) {
                v.* = Value.empty;
            };
            if (under) return Value.empty;
            return value.wrapList(a, out.items);
        }
        var n: i64 = 0;
        var failed: ?Value = null;
        for (out.items, 0..) |v, i| {
            if (isMark(v)) continue;
            try setEach(it, vars[i], v, &failed);
            n += 1;
        }
        if (failed) |m| {
            it.result = m;
            return error.TclError;
        }
        return .{ .int = if (under) -1 else n };
    }
    if (no_unsigned) return it.failCode("TCL FORMAT BADUNSIGNED", unsigned_big, .{});
    if (vars.len == 0) {
        if (under) return Value.empty;
        while (out.items.len < wanted) try out.append(a, Value.empty);
        return value.wrapList(a, out.items);
    }
    var failed: ?Value = null;
    for (out.items, 0..) |v, i| try setEach(it, vars[i], v, &failed);
    if (failed) |m| {
        it.result = m;
        return error.TclError;
    }
    return .{ .int = if (under) -1 else @intCast(out.items.len) };
}

/// Sets one variable of `scan`. After an error the other variables are
/// still set, as in Tcl, and `failed` keeps the first message.
fn setEach(it: *Interp, name: Value, v: Value, failed: *?Value) Error!void {
    it.setVar(try it.str(name), v) catch |e| {
        if (e != error.TclError) return e;
        if (failed.* == null) failed.* = it.result;
    };
}

test "lsort: the radix sort of strings gives the order of the sort by compare" {
    // Random words with shared prefixes, short words, upper case, equal
    // words, NUL bytes, and non-ASCII text.
    const setup =
        \\expr {srand(7)}
        \\set l {}
        \\set parts {a ab abc abcdefgh abcdefghi ABCDEFGH Abc "" x zz 0 01 1}
        \\lappend parts "x\u0000" "x\u0000y" "\u00e9t\u00e9" "\u00e9"
        \\for {set i 0} {$i < 3000} {incr i} {
        \\    set w [lindex $parts [expr {int(rand() * [llength $parts])}]]
        \\    append w [lindex $parts [expr {int(rand() * [llength $parts])}]]
        \\    if {rand() < 0.5} {append w [format %x [expr {int(rand() * 1000)}]]}
        \\    lappend l $w
        \\}
    ;
    const sorts = [_][]const u8{ "lsort $l", "lsort -decreasing $l", "lsort -nocase $l", "lsort -nocase -decreasing $l", "lsort -indices $l", "lsort -unique $l", "lsort -stride 2 -index 1 $l", "lsort -nocase [lsearch -all -inline -regexp $l {^[a-zA-Z0-9]*$}]", "lsort -nocase -decreasing [lsearch -all -inline -regexp $l {^[a-zA-Z0-9]*$}]" };
    for (sorts) |cmd| {
        var res: [2][]u8 = undefined;
        for (0..2) |k| {
            radix_strings = k == 1;
            defer radix_strings = true;
            var it: Interp = undefined;
            try it.init(std.testing.allocator);
            defer it.deinit();
            _ = try it.eval(setup);
            const v = try it.eval(cmd);
            res[k] = try std.testing.allocator.dupe(u8, try it.str(v));
        }
        defer for (res) |r| std.testing.allocator.free(r);
        try std.testing.expectEqualStrings(res[0], res[1]);
    }
}

test "lsort: a NUL sorts after each ASCII character, as in Tcl 8.6" {
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const v = try it.eval(
        \\set r {}
        \\foreach x [lsort [list a\x00 a\x01 a\x7f a\u00e9 b]] {lappend r [string length $x]-[scan [string index $x end] %c]}
        \\set r
    );
    try std.testing.expectEqualStrings("2-1 2-127 2-0 2-233 1-98", try it.str(v));
}

test "lsort: a NUL sorts first in Tcl 9, as in cmdIL-1.37" {
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.tcl = .v9_1;
    const v = try it.eval(
        \\set r {}
        \\foreach x [lsort -ascii [list \x7f \x00 \x80 \uffff]] {lappend r [scan $x %c]}
        \\set r
    );
    try std.testing.expectEqualStrings("0 127 128 65535", try it.str(v));
}
