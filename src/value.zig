//! Values of the Tcl interpreter.
//!
//! A value is an integer, a double, a string, a list, a tensor
//! (`tensor/value.zig`), or a byte array (`Bytes`). Each kind has
//! one exact string form, and `toStr` makes that string only on demand.
//! A script cannot see the kind: `toStr` of a value, parsed again, gives
//! an equal value.
//!
//! A literal keeps its text. `0x10` stays the string "0x10" until a
//! command reads it as a number. Only a computed number is an int or a
//! double, and its string form is the canonical one.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const bytescan = @import("bytescan");
const builtin = @import("builtin");
const Heap = @import("heap.zig").Heap;
const Allocator = std.mem.Allocator;
pub const tensor = @import("tensor/value.zig");
pub const Tensor = tensor.Tensor;

/// The count of byte lanes of a vector loop, or null for a target with
/// no vectors. An arm64 target gets 16 lanes, the size of NEON: for a
/// CPU with SVE the standard library suggests 32, and a loop with 32
/// byte lanes gave wrong values in a build for such a CPU (the loop
/// counter of `string length` went past the end of the string).
pub fn byteLanes() ?comptime_int {
    if (builtin.cpu.arch.isAARCH64()) return 16;
    return std.simd.suggestVectorLength(u8);
}

pub const Value = union(enum) {
    int: i64,
    double: f64,
    str: []const u8,
    list: List,
    /// A typed buffer of numbers. The tag comes last, so the tags of the
    /// other kinds keep their numbers (`jit/layout.zig`).
    tensor: *Tensor,
    /// A byte array: one character from U+0000 to U+00FF for each byte.
    /// It comes after the tensor for the same reason.
    bytes: *Bytes,
    /// A long arithmetic series of `lseq`, kept as its start, step, and
    /// count (#2519). It comes last for the same reason.
    series: *Series,
    /// An integer of more than 1,024 bits, the result of an operation, in
    /// its binary form (#2643). Shorter ones above 64 bits are text. It
    /// comes last for the same reason.
    big: *Bigint,

    pub const empty: Value = .{ .str = "" };

    /// The address of the block of the value, or 0 for a number: the word
    /// that keeps the value in the pin list of the collector (gc.zig).
    pub fn addressOf(v: Value) usize {
        return switch (v) {
            .int, .double => 0,
            .str => |t| @intFromPtr(t.ptr),
            .list => |l| @intFromPtr(l.obj),
            inline .tensor, .bytes, .series, .big => |p| @intFromPtr(p),
        };
    }

    /// The string form. An int, a double, or a list allocates in `a`.
    pub inline fn toStr(v: Value, a: Allocator) Allocator.Error![]const u8 {
        if (v == .str) return v.str;
        return v.toStrSlow(a);
    }

    /// Not inline: with no recursion between this function and
    /// `listToString`, the compiler put it in each caller, and the
    /// concat of a string and an integer in the VM was 25% slower.
    noinline fn toStrSlow(v: Value, a: Allocator) Allocator.Error![]const u8 {
        return switch (v) {
            .str => |s| s,
            .int => |i| blk: {
                var buf: [24]u8 = undefined;
                break :blk a.dupe(u8, writeInt(&buf, i));
            },
            .double => |d| formatDouble(a, d),
            .list => |l| if (l.obj.str_for == l.len and l.obj.own_stamp == 0) l.obj.str else listToString(a, l.items()),
            .tensor => |t| t.text(a),
            .bytes => |b| b.text(a),
            .series => |s| (Value{ .list = try s.expand(a) }).toStrSlow(a),
            .big => |b| b.text(),
        };
    }

    /// The integer value, or null if the string form is not an integer.
    pub fn asInt(v: Value) ?i64 {
        return switch (v) {
            .int => |i| i,
            .double => null,
            .str => |s| parseInt(s),
            .list => |l| if (l.len == 1) l.items()[0].asInt() else null,
            .tensor, .series, .big => null,
            // A byte of 0x80 or more is not part of a number, in the
            // bytes and in their UTF-8 text.
            .bytes => |b| parseInt(b.data),
        };
    }

    /// As `asInt`, but null for an integer that does not fit in a signed
    /// 64-bit integer in all bases. `asInt` gives -1 for
    /// 0xffffffffffffffff.
    pub fn asIntStrict(v: Value) ?i64 {
        return switch (v) {
            .str => |s| parseIntStrict(s),
            .bytes => |b| parseIntStrict(b.data),
            .list => |l| if (l.len == 1) l.items()[0].asIntStrict() else null,
            .int, .double, .tensor, .series, .big => v.asInt(),
        };
    }

    /// The number value (an int or a double), or null.
    pub fn asNumber(v: Value) ?Value {
        switch (v) {
            .int, .double => return v,
            .str => |s| {
                if (parseInt(s)) |i| return .{ .int = i };
                if (parseDouble(s)) |d| return .{ .double = d };
                return null;
            },
            .list => |l| return if (l.len == 1) l.items()[0].asNumber() else null,
            .tensor, .series => return null,
            .bytes => |b| return (Value{ .str = b.data }).asNumber(),
            .big => |b| return .{ .double = b.toDouble() },
        }
    }

    /// The elements of the value as a list. A string is parsed.
    pub fn asList(v: Value, a: Allocator) ListError![]const Value {
        switch (v) {
            .list => |l| return l.items(),
            .int, .double, .big => {
                const one = try a.alloc(Value, 1);
                one[0] = v;
                return one;
            },
            .str => |s| return parseList(a, s),
            .tensor => |t| return tensorItems(a, t),
            .bytes => |b| return parseList(a, try b.text(a)),
            .series => |s| return (try s.expand(a)).items(),
        }
    }

    /// The value as a list value with room to grow.
    pub fn toList(v: Value, a: Allocator) ListError!List {
        if (v == .list) return v.list;
        const items = try v.asList(a);
        const obj = try a.create(ListObj);
        obj.* = .{ .buf = @constCast(items), .used = items.len };
        return .{ .obj = obj, .len = items.len };
    }

    pub fn isEmpty(v: Value) bool {
        return switch (v) {
            .str => |s| s.len == 0,
            .list => |l| l.len == 0,
            .bytes => |b| b.data.len == 0,
            else => false,
        };
    }
};

/// A byte array, the form of binary data, as the byte array of Tcl. The
/// bytes do not change after the value is made, so a copy of the value is
/// a copy of the pointer, and a slice of the bytes can be a new value
/// with the same block. The bytes are in a block with an alignment of 1,
/// so a scan of the collector does not read them.
///
/// The string form has the character with the number of each byte. It
/// is made at the first `text` call with the heap of the interpreter, and
/// is kept. Bytes with no byte of 0x80 or more are their own text.
pub const Bytes = struct {
    data: []const u8,
    /// The string form, after the first `text` call.
    str: ?[]const u8 = null,
    /// The `ptr` of the allocator that made the value: the heap of its
    /// interpreter. `text` keeps a text only in that allocator.
    owner: ?*anyopaque = null,

    pub fn text(b: *Bytes, a: Allocator) Allocator.Error![]const u8 {
        if (b.str) |s| return s;
        const s = try bytesToUtf8(a, b.data);
        if (b.owner == a.ptr) b.str = s;
        return s;
    }

    /// The byte count of the string form.
    pub fn textLen(b: *const Bytes) usize {
        if (b.str) |s| return s.len;
        return b.data.len + highCount(b.data);
    }
};

/// The order of two byte strings. Blocks of 32 bytes compare as vectors
/// until the first block with a difference.
pub fn orderBytes(x: []const u8, y: []const u8) std.math.Order {
    const V = @Vector(32, u8);
    const n = @min(x.len, y.len);
    var i: usize = 0;
    while (i + 32 <= n) : (i += 32) {
        const vx: V = x[i..][0..32].*;
        const vy: V = y[i..][0..32].*;
        if (!@reduce(.And, vx == vy)) break;
    }
    return std.mem.order(u8, x[i..], y[i..]);
}

/// The order of the UTF-8 text of the bytes `d` and the string `s`, as
/// `std.mem.order` of the two texts, with no text of `d`.
pub fn orderBytesText(d: []const u8, s: []const u8) std.math.Order {
    var i: usize = 0;
    var j: usize = 0;
    while (i < d.len) : (i += 1) {
        const t = byteText(d[i]);
        for (t) |b| {
            if (j == s.len) return .gt;
            if (b != s[j]) return std.math.order(b, s[j]);
            j += 1;
        }
    }
    return if (j == s.len) .eq else .lt;
}

/// The UTF-8 text of the character with the number `c`, with no
/// allocation.
pub fn byteText(c: u8) []const u8 {
    const t = &byte_texts[c];
    return t[0 .. @as(usize, 1) + (c >> 7)];
}

const byte_texts: [256][2]u8 = blk: {
    var t: [256][2]u8 = undefined;
    for (0..256) |c| t[c] = if (c < 0x80) .{ c, 0 } else .{ 0xC0 | (c >> 6), 0x80 | (c & 63) };
    break :blk t;
};

/// A byte array value of `data`. `data` must not change after the call.
pub fn newBytes(a: Allocator, data: []const u8) Allocator.Error!Value {
    const b = try a.create(Bytes);
    b.* = .{ .data = data, .owner = a.ptr };
    return .{ .bytes = b };
}

/// A byte array value of `data`, which has no byte of 0x80 or more: the
/// bytes are also the string form.
pub fn newAsciiBytes(a: Allocator, data: []const u8) Allocator.Error!Value {
    const b = try a.create(Bytes);
    b.* = .{ .data = data, .str = data, .owner = a.ptr };
    return .{ .bytes = b };
}

/// The count of bytes of 0x80 or more, a vector at a time.
pub fn highCount(raw: []const u8) usize {
    return bytescan.count(comptime bytescan.Set.range(0x80, 0xff), raw);
}

/// The UTF-8 text of bytes with one character for each byte. A first
/// pass counts the bytes of 0x80 or more for the exact size of the
/// output. Bytes with no such byte are their own text, with no copy. A
/// block of 32 bytes below 0x80 goes to the output as it is. The other
/// bytes go through a loop with no branch on the byte.
pub fn bytesToUtf8(a: Allocator, raw: []const u8) Allocator.Error![]const u8 {
    const high = highCount(raw);
    if (high == 0) return raw;
    // One byte more: the loop writes the second byte of each input byte.
    const out = try a.alloc(u8, raw.len + high + 1);
    return out[0..writeUtf8(out, raw)];
}

/// Appends the UTF-8 text of the bytes `raw` to `list`.
pub fn appendBytesText(a: Allocator, list: *std.ArrayList(u8), raw: []const u8) Allocator.Error!void {
    const n = raw.len + highCount(raw);
    try list.ensureUnusedCapacity(a, n + 1);
    const at = list.items.len;
    list.items.len += writeUtf8(list.allocatedSlice()[at..], raw);
}

/// Writes the UTF-8 text of `raw` to `out`, which has room for the text
/// and one byte more. Gives the byte count of the text.
fn writeUtf8(out: []u8, raw: []const u8) usize {
    const V = @Vector(32, u8);
    var o: usize = 0;
    var i: usize = 0;
    while (i < raw.len) {
        const n = @min(32, raw.len - i);
        if (n == 32) {
            const v: V = raw[i..][0..32].*;
            if (@reduce(.Max, v) < 0x80) {
                @memcpy(out[o..][0..32], raw[i..][0..32]);
                o += 32;
                i += 32;
                continue;
            }
        }
        for (raw[i .. i + n]) |c| {
            const h: usize = c >> 7;
            out[o] = if (h != 0) 0xC0 | (c >> 6) else c;
            out[o + 1] = 0x80 | (c & 63);
            o += 1 + h;
        }
        i += n;
    }
    return o;
}

/// The four elements of the string form of a tensor: `tensor`, the
/// dtype, the shape, and the values. The last two are views of the kept
/// string form.
fn tensorItems(a: Allocator, t: *Tensor) Allocator.Error![]const Value {
    const p = try t.parts(a);
    const out = try a.alloc(Value, 4);
    out[0] = .{ .str = "tensor" };
    out[1] = .{ .str = t.dtype.name() };
    out[2] = .{ .str = p[0] };
    out[3] = .{ .str = p[1] };
    return out;
}

/// The decimal text of an integer. It writes two digits at each step.
pub fn writeInt(buf: *[24]u8, i: i64) []const u8 {
    const pairs = "00010203040506070809" ++ "10111213141516171819" ++
        "20212223242526272829" ++ "30313233343536373839" ++
        "40414243444546474849" ++ "50515253545556575859" ++
        "60616263646566676869" ++ "70717273747576777879" ++
        "80818283848586878889" ++ "90919293949596979899";
    var w: usize = buf.len;
    var u: u64 = @abs(i);
    while (u >= 100) {
        const r: usize = @intCast(u % 100);
        u /= 100;
        w -= 2;
        buf[w..][0..2].* = pairs[r * 2 ..][0..2].*;
    }
    if (u >= 10) {
        w -= 2;
        buf[w..][0..2].* = pairs[@as(usize, @intCast(u)) * 2 ..][0..2].*;
    } else {
        w -= 1;
        buf[w] = '0' + @as(u8, @intCast(u));
    }
    if (i < 0) {
        w -= 1;
        buf[w] = '-';
    }
    return buf[w..];
}

test "the tag of a value is the byte of heap.record_tag, and its address the first word (#2526)" {
    const heap = @import("heap.zig");
    const text: []const u8 = "abc";
    const vals = [_]Value{ .{ .int = 7 }, .{ .double = 1.5 }, .{ .str = text } };
    for (vals) |v| try std.testing.expectEqual(@as(u8, @backingInt(v)), std.mem.asBytes(&v)[heap.record_tag]);
    const w: *const usize = @ptrCast(@alignCast(std.mem.asBytes(&vals[2])));
    try std.testing.expectEqual(@intFromPtr(text.ptr), w.*);
}

test "writeInt equals the standard format" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var prng = std.Random.DefaultPrng.init(3);
    const rng = prng.random();
    var buf: [24]u8 = undefined;
    const edge = [_]i64{ 0, 1, -1, 9, 10, -10, 99, 100, -100, 101, 999, 1000, std.math.maxInt(i64), std.math.minInt(i64), std.math.minInt(i64) + 1 };
    for (edge) |v| try std.testing.expectEqualStrings(try std.fmt.allocPrint(a, "{d}", .{v}), writeInt(&buf, v));
    for (0..5000) |_| {
        const v = rng.int(i64) >> rng.uintLessThan(u6, 63);
        try std.testing.expectEqualStrings(try std.fmt.allocPrint(a, "{d}", .{v}), writeInt(&buf, v));
    }
}

/// A list value: a view of the first `len` elements of a shared buffer.
/// An append writes after the view when the view ends at the used part
/// of the buffer. Other views of the buffer stay correct.
pub const List = struct {
    obj: *ListObj,
    len: usize,

    pub fn items(l: List) []const Value {
        return l.obj.buf[0..l.len];
    }

    /// The list with `v` at the end. Amortized constant time.
    pub fn append(l: List, a: Allocator, v: Value) Allocator.Error!List {
        const o = l.obj;
        if (o.used == l.len and o.used < o.buf.len) {
            o.buf[o.used] = v;
            o.used += 1;
            return .{ .obj = o, .len = l.len + 1 };
        }
        const cap = @max(8, l.len * 2);
        const n = try allocListFill(a, cap, l.len);
        const buf = n.obj.buf;
        @memcpy(buf[0..l.len], l.items());
        buf[l.len] = v;
        n.obj.used = l.len + 1;
        return .{ .obj = n.obj, .len = l.len + 1 };
    }
};

/// An integer of more than `min_bits` bits, in its binary form (#2643). A
/// loop on such integers does not read and write the digits at each step.
/// The value never changes. `bigint.zig` makes it and reads it.
pub const Bigint = struct {
    /// The magnitude, the low limb first. The bytes have no alignment, so
    /// the heap keeps them in a block that the collector does not scan.
    limbs: []align(1) const std.math.big.Limb,
    positive: bool,
    /// The decimal text. `text` makes it at the first read.
    str: ?[]const u8 = null,
    /// The heap of the value, which keeps the text.
    heap: Allocator,

    /// Above this size, the nearest double is infinite.
    pub const min_bits = 1024;

    /// The decimal text. The value keeps it, so that a list with the same
    /// integer many times makes it once: the steps are paid once too.
    pub fn text(b: *Bigint) Allocator.Error![]const u8 {
        if (b.str == null) b.str = try @import("bigint.zig").textOf(b.heap, b);
        return b.str.?;
    }

    pub fn toDouble(b: *const Bigint) f64 {
        return if (b.positive) std.math.inf(f64) else -std.math.inf(f64);
    }
};

/// An arithmetic series of `lseq`, as Tcl 9 keeps one (#2519): the
/// start, the step, and the count, with no item made. `llength`,
/// `lindex`, `lrange`, `lreverse`, and `foreach` read it in place. Each
/// other reader takes its items from `expand`, which makes them once:
/// the series keeps the list, so a second reader pays nothing.
pub const Series = struct {
    all_int: bool,
    len: u64,
    int_start: i64 = 0,
    int_step: i64 = 0,
    /// The start and the step of a series of doubles, and the scale of
    /// its rounding: each item has the decimal places of the arguments.
    d0: f64 = 0,
    st: f64 = 0,
    scale: f64 = 1,
    /// The place of item 0 in the series of `lseq`, and the direction:
    /// `lrange` and `lreverse` keep the start and the step, so each item
    /// is the same number as in the series that `lseq` made.
    off: u64 = 0,
    rev: bool = false,
    list: ?List = null,

    /// The most items that `expand` makes: the limit of a list of `lseq`.
    pub const max_items: u64 = 1 << 24;
    /// Set when `expand` fails for a series with more items. `expand` has
    /// no interpreter, so `Interp.limitError` reads this and gives the
    /// error of Tcl (#2616).
    pub threadlocal var too_long: bool = false;
    /// The count above which `lseq`, `lrange`, and `lreverse` keep a
    /// series in place of a list.
    pub const lazy_min: u64 = 1024;

    /// The item `k`, below `len`.
    pub fn at(s: *const Series, i: u64) Value {
        const k = if (s.rev) s.off - i else s.off + i;
        if (s.all_int) return .{ .int = s.int_start +% @as(i64, @intCast(k)) *% s.int_step };
        // The first item is the start itself, also for an infinite step.
        const d = if (k == 0) s.d0 else s.d0 + @as(f64, @floatFromInt(k)) * s.st;
        return .{ .double = if (s.scale == 1) d else @round(d * s.scale) / s.scale };
    }

    /// The `n` items from `from`, reversed or not: the result of
    /// `lrange` and of `lreverse`. A short part is a list.
    pub fn slice(s: *const Series, a: Allocator, from: u64, n: u64, reverse: bool) Allocator.Error!Value {
        const last = from + n - 1;
        const first = if (reverse) last else from;
        if (n <= lazy_min) {
            const k: usize = @intCast(n);
            const l = try allocListFill(a, k, k);
            for (l.obj.buf[0..k], 0..) |*o, j| o.* = s.at(if (reverse) last - j else from + j);
            return .{ .list = l };
        }
        const out = try a.create(Series);
        out.* = s.*;
        out.len = n;
        out.list = null;
        out.off = if (s.rev) s.off - first else s.off + first;
        out.rev = s.rev != reverse;
        return .{ .series = out };
    }

    /// The items as a list, made at the first call.
    pub fn expand(s: *Series, a: Allocator) Allocator.Error!List {
        if (s.list) |l| return l;
        if (s.len > max_items) {
            too_long = true;
            return error.OutOfMemory;
        }
        const n: usize = @intCast(s.len);
        const l = try allocListFill(a, n, n);
        for (l.obj.buf[0..n], 0..) |*o, k| o.* = s.at(k);
        s.list = l;
        return l;
    }
};

pub const ListObj = struct {
    buf: []Value,
    used: usize,
    /// The length of the longest view that is a valid dict with unique
    /// keys. Each shorter view of even length is also a valid dict.
    /// Zero means that no view has this mark.
    dict_len: usize = 0,
    /// The hash table of the keys in `buf[0..dict_len]`, made at the
    /// first lookup in a large dict.
    index: ?*DictIndex = null,
    /// The stamp of the owned buffer that holds this buffer, or 0. A
    /// cell that owns its list gives the outer buffer a new stamp
    /// (`newOwnStamp`). A write through the cell copies an inner buffer
    /// one time and gives the copy the stamp of the outer buffer. When
    /// each buffer on the path has that stamp, only the path holds the
    /// buffer, and the write goes in place. A read that gives an inner
    /// buffer to another place sets its stamp to 0 (`dropStamp`).
    own_stamp: u64 = 0,
    /// The string form of the first `str_for` items, made by
    /// `Interp.str` (#1656). A list that no place owns has fixed items
    /// below its length, so the string stays right for a view of that
    /// length. Each write in place calls `edited`. `none` means no
    /// string.
    str: []const u8 = &.{},
    str_for: usize = none,

    pub const none = std.math.maxInt(usize);

    /// Ends the string form: a write in place changes the items.
    pub inline fn edited(o: *ListObj) void {
        o.str_for = none;
    }
};

var own_clock: u64 = 1;
/// wasm32 has no atomic operation on 64 bits, so a threaded wasm build
/// takes this lock around the counter.
var own_lock: std.atomic.Mutex = .unlocked;

/// A stamp that no other buffer of the process has had.
pub fn newOwnStamp() u64 {
    if (comptime !builtin.single_threaded and !builtin.cpu.arch.isWasm()) {
        return @atomicRmw(u64, &own_clock, .Add, 1, .monotonic);
    }
    if (comptime !builtin.single_threaded) {
        while (!own_lock.tryLock()) {}
    }
    defer if (comptime !builtin.single_threaded) own_lock.unlock();
    own_clock += 1;
    return own_clock - 1;
}

/// Ends the single holder of the buffer of `v`, when `v` is a list: a
/// read gave it to another place.
pub inline fn dropStamp(v: Value) void {
    if (v == .list) v.list.obj.own_stamp = 0;
}

/// One place of a dict hash table: the hash of a key and the position
/// of the key in the buffer.
pub const DictSlot = struct {
    hash: u32,
    pos: u32,

    pub const empty_pos = std.math.maxInt(u32);
};

/// An open-addressing table with linear probing. The size is a power of
/// two. A dict that loses a key gets a new buffer, or, when a cell owns
/// it, the table moves its later entries back (`dict.indexRemove`), so
/// there are no deleted places.
pub const DictIndex = struct {
    slots: []DictSlot,
    count: usize,
};

/// A new list value that owns a copy of `items`.
pub fn newList(a: Allocator, items: []const Value) Allocator.Error!Value {
    const l = try allocListFill(a, items.len, items.len);
    @memcpy(l.obj.buf, items);
    return .{ .list = l };
}

/// The places of the list object at the start of one block. The buffer
/// follows it, so a new list is one allocation.
const head_places = (@sizeOf(ListObj) + @sizeOf(Value) - 1) / @sizeOf(Value);

/// A list of `n` items in one block: the list object, then the buffer.
/// The items have no value yet.
pub fn allocList(a: Allocator, n: usize) Allocator.Error!List {
    return allocListFill(a, n, 0);
}

// The mark reads the items of a list as records (`Heap.markValues`,
// #2526): the numbers of `heap.zig` must be those of `Value` and
// `ListObj`. A test below checks the place of the tag.
comptime {
    const heap = @import("heap.zig");
    std.debug.assert(@sizeOf(Value) == heap.record_size);
    std.debug.assert(head_places * @sizeOf(Value) == heap.values_head);
    std.debug.assert(@backingInt(std.meta.Tag(Value).int) == 0);
    std.debug.assert(@backingInt(std.meta.Tag(Value).double) == 1);
    std.debug.assert(heap.plain_tags == 0b11);
}

/// A list of `n` items, as `allocList`, whose first `filled` items the
/// caller writes next with `@memcpy`, with no allocation and no safe
/// point before the last of them (`Heap.allocFill`). The heap clears only
/// the rest. A store of one item (`buf[i] = v`) can skip the padding of
/// the value, and the old words there stay, so a caller that stores items
/// one by one counts them out of `filled`.
pub fn allocListFill(a: Allocator, n: usize, filled: usize) Allocator.Error!List {
    const places = head_places + n;
    const bytes = std.math.mul(usize, places, @sizeOf(Value)) catch return error.OutOfMemory;
    const keep = (head_places + filled) * @sizeOf(Value);
    const raw = Heap.allocFill(a, bytes, .of(Value), keep) orelse return error.OutOfMemory;
    const block: [*]Value = @ptrCast(@alignCast(raw));
    // The places of the head: the object may not fill them.
    @memset(raw[0 .. head_places * @sizeOf(Value)], 0);
    const obj: *ListObj = @ptrCast(block);
    obj.* = .{ .buf = block[head_places..places], .used = n };
    Heap.markValues(a, @intFromPtr(raw), true);
    return .{ .obj = obj, .len = n };
}

/// The items `from` to `to` (one past the last) of a list. A long range
/// that covers most of the buffer is a view: a new list object over the
/// same buffer, with no copy of the items. A list that is not owned has
/// fixed items below its length (a write to a cell copies the buffer
/// first, `Interp.ownList`), and a pointer into the middle of a block
/// keeps the block, so the view stays valid. A short range is a copy, so
/// that it keeps no large buffer. The rule of the length follows
/// `ListSpanMerited` of `generic/tclListObj.c` in Tcl 9.1: 101 items or
/// more, at least half of the used items, and at least 3/8 of the buffer.
pub fn sublist(a: Allocator, l: List, from: usize, to: usize) Allocator.Error!Value {
    const n = to - from;
    const obj = l.obj;
    if (n < 101 or n < obj.used / 2 or n < obj.buf.len / 2 - obj.buf.len / 8)
        return newList(a, l.items()[from..to]);
    const view = try a.create(ListObj);
    view.* = .{ .buf = obj.buf[from..to], .used = n };
    return .{ .list = .{ .obj = view, .len = n } };
}

/// A new list value that owns `buf` (no copy).
pub fn wrapList(a: Allocator, buf: []Value) Allocator.Error!Value {
    Heap.markValues(a, @intFromPtr(buf.ptr), false);
    const obj = try a.create(ListObj);
    obj.* = .{ .buf = buf, .used = buf.len };
    return .{ .list = .{ .obj = obj, .len = buf.len } };
}

pub const ListError = error{ OutOfMemory, BadList };

// ---- Numbers ----

fn isSpace(c: u8) bool {
    return c == ' ' or (c >= 9 and c <= 13);
}

pub fn trimSpace(s: []const u8) []const u8 {
    var b: usize = 0;
    var e: usize = s.len;
    while (b < e and isSpace(s[b])) b += 1;
    while (e > b and isSpace(s[e - 1])) e -= 1;
    return s[b..e];
}

/// True while an interpreter that follows Tcl 8.6 runs: a leading zero
/// makes an integer octal. In Tcl 9.1 an integer with a leading zero is
/// decimal, and only 0o is octal. `Interp.evalTop` sets it.
pub threadlocal var octal_zero: bool = true;

/// True while an interpreter that follows Tcl 8.6 runs: in a list, a
/// `\u` escape of a high surrogate and one of a low surrogate after it
/// are one character. In Tcl 9 each half is a character of its own, as
/// in a script (cmdAH-4.3.13 of Tcl 9.1). `Interp.evalTop` sets it.
pub threadlocal var list_join_halves: bool = true;

/// An integer in the forms of Tcl 8.6: decimal, 0x, 0o, 0b, and a
/// leading 0 for octal (decimal in Tcl 9.1, see `octal_zero`). Spaces
/// around it are allowed.
pub fn parseInt(text: []const u8) ?i64 {
    return parseIntMode(text, true);
}

/// As `parseInt`, but a value that does not fit in a signed 64-bit
/// integer gives null for all bases.
pub fn parseIntStrict(text: []const u8) ?i64 {
    return parseIntMode(text, false);
}

fn parseIntMode(text: []const u8, wrap: bool) ?i64 {
    if (parseIntRaw(text, wrap)) |n| return n;
    const t = tcl9Form(text) orelse return null;
    return parseIntRaw(t, wrap);
}

/// The text of a number of Tcl 9.1 in the forms of Tcl 8.6, or null.
/// Tcl 9.1 allows `_` between two digits (TIP 551) and the prefix `0d`
/// for a decimal integer (TIP 472): `1_000` is 1000, and `0d10` is 10.
/// The result is in a buffer of the thread, valid until the next call.
/// A number of more than `form_max` characters is not converted.
pub fn tcl9Form(text: []const u8) ?[]const u8 {
    if (octal_zero) return null;
    var s = trimSpace(text);
    if (s.len == 0 or s.len > form_max) return null;
    var n: usize = 0;
    if (s[0] == '-' or s[0] == '+') {
        form_buf[0] = s[0];
        n = 1;
        s = s[1..];
    }
    // Each form starts with a digit or a point after the sign. A long
    // text that is no number, such as an operand of `<` in `expr`, ends
    // here with no read of its characters.
    if (s.len == 0 or (s[0] != '.' and !std.ascii.isDigit(s[0]))) return null;
    var hex = false;
    var changed = false;
    if (s.len >= 2 and s[0] == '0') switch (s[1]) {
        'd', 'D' => {
            s = s[2..];
            if (s.len == 0) return null;
            for (s) |c| if (c != '_' and !std.ascii.isDigit(c)) return null;
            changed = true;
        },
        'x', 'X', 'b', 'B', 'o', 'O' => {
            hex = s[1] == 'x' or s[1] == 'X';
            @memcpy(form_buf[n .. n + 2], s[0..2]);
            n += 2;
            s = s[2..];
        },
        else => {},
    };
    for (s, 0..) |c, i| {
        if (c == '_') {
            // A run of `_` has a digit on each side.
            const digit = if (hex) &std.ascii.isHex else &std.ascii.isDigit;
            if (i == 0 or (s[i - 1] != '_' and !digit(s[i - 1]))) return null;
            var j = i + 1;
            while (j < s.len and s[j] == '_') j += 1;
            if (j == s.len or !digit(s[j])) return null;
            changed = true;
            continue;
        }
        form_buf[n] = c;
        n += 1;
    }
    if (!changed) return null;
    return form_buf[0..n];
}

const form_max = 4096;
threadlocal var form_buf: [form_max]u8 = undefined;

fn parseIntRaw(text: []const u8, wrap: bool) ?i64 {
    var s = trimSpace(text);
    if (s.len == 0) return null;
    var neg = false;
    if (s[0] == '-' or s[0] == '+') {
        neg = s[0] == '-';
        s = s[1..];
        if (s.len == 0) return null;
    }
    var base: u8 = 10;
    if (s.len >= 2 and s[0] == '0') {
        switch (s[1]) {
            'x', 'X' => base = 16,
            'o', 'O' => base = 8,
            'b', 'B' => base = 2,
            else => {},
        }
        if (base != 10) {
            s = s[2..];
            if (s.len == 0) return null;
        } else if (octal_zero) {
            // A leading zero means octal when all digits are octal.
            base = 8;
            s = s[1..];
        }
    }
    var acc: u64 = 0;
    for (s) |c| {
        const d: u8 = switch (c) {
            '0'...'9' => c - '0',
            'a'...'f' => c - 'a' + 10,
            'A'...'F' => c - 'A' + 10,
            else => return null,
        };
        if (d >= base) return null;
        acc = std.math.mul(u64, acc, base) catch return null;
        acc = std.math.add(u64, acc, d) catch return null;
    }
    if (neg) {
        if (acc > @as(u64, 1) << 63) return null;
        return @bitCast(0 -% acc);
    }
    if (base == 10 or !wrap) {
        if (acc > std.math.maxInt(i64)) return null;
        return @intCast(acc);
    }
    // A hex, octal, or binary literal wraps to 64 bits.
    return @bitCast(acc);
}

/// The result of `scanNumber`.
pub const Num = struct { ok: bool, end: usize, double: bool };

/// The forms that `scanNumber` reads, as the flags of `TclParseNumber`.
pub const ScanOptions = struct {
    /// Skip white space and one sign at the start, and the white space
    /// after the number (no `TCL_PARSE_NO_WHITESPACE`).
    prefix: bool = false,
    /// Integers only (`TCL_PARSE_INTEGER_ONLY`): the scan stops at a
    /// point, an exponent, and a word such as Inf.
    int_only: bool = false,
    /// The forms of Tcl 9.1: a leading 0 is a decimal digit, `0d` is the
    /// prefix of a decimal integer, and `_` can stand between two digits.
    nine: bool = false,
};

/// The number scan of `TclParseNumber` (generic/tclStrToD.c of Tcl
/// 8.6.16) for the forms of Tcl 8.6, or of Tcl 9.1 with `nine`. `end` is the end of the longest
/// number at the start of `s`, or the stop of the scan when no number is
/// there. The parse of `Tcl_ParseExpr`, the diagnostics of `expr`, and
/// the index of `string is -failindex` use it.
pub fn scanNumber(s: []const u8, o: ScanOptions) Num {
    const State = enum { initial, zero, zero_x, hex, zero_b, binary, zero_o, octal, bad_octal, zero_d, prefix_decimal, decimal, leading_point, fraction, exp_start, exp_sign, exponent, i, in, inf, infi, infin, infini, infinit, infinity, n, na, nan, nan_paren, nan_hex, nan_finish };
    var state: State = .initial;
    var accept: State = .initial;
    var accept_at: usize = 0;
    var explicit_octal = false;
    var nan_digits: usize = 0;
    var p: usize = 0;
    if (o.prefix) {
        while (p < s.len and isSpace(s[p])) p += 1;
        if (p < s.len and (s[p] == '+' or s[p] == '-')) p += 1;
    }
    scan: while (true) : (p += 1) {
        var c: u8 = if (p < s.len) s[p] else 0;
        if (c == '_' and o.nine) {
            // A run of `_` between two digits has no meaning. Any other
            // `_` ends the number.
            var q = p + 1;
            while (q < s.len and s[q] == '_') q += 1;
            const base: u8 = switch (state) {
                .zero, .decimal, .prefix_decimal, .exponent => 10,
                .fraction => if (s[p - 1] == '.') 0 else 10,
                .hex => 16,
                .octal => 8,
                .binary => 2,
                else => 0,
            };
            if (q < s.len and base > 0) if (std.fmt.charToDigit(s[q], base)) |_| {
                p = q;
                c = s[q];
            } else |_| {};
        }
        state: switch (state) {
            .initial => switch (c) {
                '0' => state = .zero,
                '1'...'9' => state = .decimal,
                '.' => if (o.int_only) break :scan else {
                    state = .leading_point;
                },
                'I', 'i' => if (o.int_only) break :scan else {
                    state = .i;
                },
                'N', 'n' => if (o.int_only) break :scan else {
                    state = .n;
                },
                else => break :scan,
            },
            .zero => {
                accept = .zero;
                accept_at = p;
                switch (c) {
                    'x', 'X' => state = .zero_x,
                    'b', 'B' => state = .zero_b,
                    'o', 'O' => {
                        explicit_octal = true;
                        state = .zero_o;
                    },
                    'd', 'D' => if (o.nine) {
                        state = .zero_d;
                    } else continue :state .octal,
                    else => if (o.nine) {
                        state = .decimal;
                        continue :state .decimal;
                    } else continue :state .octal,
                }
            },
            .octal, .zero_o => {
                if (state == .octal) {
                    accept = .octal;
                    accept_at = p;
                }
                switch (c) {
                    '0'...'7' => state = .octal,
                    else => continue :state .bad_octal,
                }
            },
            .bad_octal => {
                if (explicit_octal or o.int_only) break :scan;
                switch (c) {
                    '0'...'9' => state = .bad_octal,
                    '.' => state = .fraction,
                    'E', 'e' => state = .exp_start,
                    else => break :scan,
                }
            },
            .hex, .zero_x => {
                if (state == .hex) {
                    accept = .hex;
                    accept_at = p;
                }
                if (std.ascii.isHex(c)) state = .hex else break :scan;
            },
            .binary, .zero_b => {
                if (state == .binary) {
                    accept = .binary;
                    accept_at = p;
                }
                if (c == '0' or c == '1') state = .binary else break :scan;
            },
            .prefix_decimal, .zero_d => {
                if (state == .prefix_decimal) {
                    accept = .decimal;
                    accept_at = p;
                }
                if (std.ascii.isDigit(c)) state = .prefix_decimal else break :scan;
            },
            .decimal => {
                accept = .decimal;
                accept_at = p;
                switch (c) {
                    '0'...'9' => {},
                    '.' => if (o.int_only) break :scan else {
                        state = .fraction;
                    },
                    'E', 'e' => if (o.int_only) break :scan else {
                        state = .exp_start;
                    },
                    else => break :scan,
                }
            },
            .fraction => {
                accept = .fraction;
                accept_at = p;
                switch (c) {
                    'E', 'e' => state = .exp_start,
                    '0'...'9' => {},
                    else => break :scan,
                }
            },
            .leading_point => if (std.ascii.isDigit(c)) {
                state = .fraction;
            } else break :scan,
            .exp_start => switch (c) {
                '+', '-' => state = .exp_sign,
                else => continue :state .exp_sign,
            },
            .exp_sign => if (std.ascii.isDigit(c)) {
                state = .exponent;
            } else break :scan,
            .exponent => {
                accept = .exponent;
                accept_at = p;
                if (!std.ascii.isDigit(c)) break :scan;
            },
            .i => if (c == 'n' or c == 'N') {
                state = .in;
            } else break :scan,
            .in => if (c == 'f' or c == 'F') {
                state = .inf;
            } else break :scan,
            .inf => {
                accept = .inf;
                accept_at = p;
                if (c == 'i' or c == 'I') state = .infi else break :scan;
            },
            .infi => if (c == 'n' or c == 'N') {
                state = .infin;
            } else break :scan,
            .infin => if (c == 'i' or c == 'I') {
                state = .infini;
            } else break :scan,
            .infini => if (c == 't' or c == 'T') {
                state = .infinit;
            } else break :scan,
            .infinit => if (c == 'y' or c == 'Y') {
                state = .infinity;
            } else break :scan,
            .n => if (c == 'a' or c == 'A') {
                state = .na;
            } else break :scan,
            .na => if (c == 'n' or c == 'N') {
                state = .nan;
            } else break :scan,
            .nan => {
                accept = .nan;
                accept_at = p;
                if (c == '(') state = .nan_paren else break :scan;
            },
            .nan_hex, .nan_paren => {
                if (state == .nan_hex and c == ')') {
                    state = .nan_finish;
                } else if (isSpace(c)) {} else if (nan_digits < 13 and std.ascii.isHex(c)) {
                    nan_digits += 1;
                    state = .nan_hex;
                } else break :scan;
            },
            .nan_finish, .infinity => {
                accept = state;
                accept_at = p;
                break :scan;
            },
        }
        if (p >= s.len) break;
    }
    if (accept == .initial) return .{ .ok = false, .end = p, .double = false };
    const double = switch (accept) {
        .fraction, .exponent, .inf, .infinity, .nan, .nan_finish => true,
        else => false,
    };
    var end = accept_at;
    if (o.prefix) {
        while (end < s.len and isSpace(s[end])) end += 1;
    }
    return .{ .ok = true, .end = end, .double = double };
}

pub fn parseDouble(text: []const u8) ?f64 {
    if (parseDoubleRaw(text)) |d| return d;
    const t = tcl9Form(text) orelse return null;
    return parseDoubleRaw(t);
}

fn parseDoubleRaw(text: []const u8) ?f64 {
    var s = trimSpace(text);
    if (s.len == 0) return null;
    var t = s;
    if (t[0] == '-' or t[0] == '+') t = t[1..];
    // One sign only: "++1.0" and "+-1.0" are no numbers.
    if (t.len > 0 and (t[0] == '-' or t[0] == '+')) return null;
    if (std.ascii.eqlIgnoreCase(t, "inf") or std.ascii.eqlIgnoreCase(t, "infinity")) {
        return if (s[0] == '-') -std.math.inf(f64) else std.math.inf(f64);
    }
    const neg = s[0] == '-';
    if (std.ascii.eqlIgnoreCase(t, "nan")) return if (neg) -std.math.nan(f64) else std.math.nan(f64);
    if (t.len > 4 and std.ascii.eqlIgnoreCase(t[0..4], "nan(") and t[t.len - 1] == ')') {
        // Follows tclStrToD.c, TclParseNumber and MakeNaN: "NaN(hex)" gives a quiet NaN.
        // The payload keeps 51 bits. The quiet bit is always set.
        const hex = std.mem.trim(u8, t[4 .. t.len - 1], " \t");
        if (hex.len == 0 or hex.len > 13) return null;
        // `parseUnsigned` permits a sign and `_`.
        if (std.mem.indexOfAny(u8, hex, "+-_") != null) return null;
        const payload = std.fmt.parseUnsigned(u64, hex, 16) catch return null;
        const sign: u64 = if (neg) @as(u64, 1) << 63 else 0;
        const bits: u64 = 0x7ff8000000000000 | (payload & 0x0007ffffffffffff) | sign;
        return @bitCast(bits);
    }
    var digits = false;
    for (t) |c| switch (c) {
        '0'...'9' => digits = true,
        '.', 'e', 'E', '+', '-' => {},
        else => return null,
    };
    if (!digits) return null;
    // Digits alone with a leading zero are an octal integer, as in Tcl:
    // "08" is an invalid octal number and not the double 8.0.
    if (t.len > 1 and t[0] == '0' and std.mem.indexOfAny(u8, t, ".eE") == null) return null;
    if (s[0] == '+') s = s[1..];
    return std.fmt.parseFloat(f64, s) catch null;
}

/// The value of `tcl_precision` of the running interpreter. Zero is
/// the shortest form. The interpreter sets it at each top-level eval.
pub threadlocal var precision: u8 = 0;

/// Writes the first `p` significant digits of the exact decimal value
/// of a finite positive double, rounded half to even. Returns the
/// decimal exponent of the first digit.
///
/// The double is m * 2^e. For e >= 0 the integer m * 2^e is exact. For
/// e < 0 the integer m * 5^-e has the same digits as m * 2^e, with the
/// decimal point -e places from the right.
pub fn exactDigits(x: f64, p: usize, out: []u8) i32 {
    const bits: u64 = @bitCast(x);
    const raw_exp: i32 = @intCast((bits >> 52) & 0x7ff);
    var m: u64 = bits & ((@as(u64, 1) << 52) - 1);
    var e: i32 = raw_exp - 1075;
    if (raw_exp == 0) e = -1074 else m |= @as(u64, 1) << 52;
    // The limbs hold base 10^9, least significant first.
    var limbs: [140]u32 = undefined;
    var n: usize = 0;
    var rest = m;
    while (rest != 0) : (rest /= 1_000_000_000) {
        limbs[n] = @intCast(rest % 1_000_000_000);
        n += 1;
    }
    var times: u32 = @intCast(@abs(e));
    const factor: u64 = if (e >= 0) 2 else 5;
    const chunk: u32 = if (e >= 0) 29 else 13;
    const chunk_mul: u64 = std.math.powi(u64, factor, chunk) catch unreachable;
    while (times > 0) {
        const k = @min(times, chunk);
        const mul: u64 = if (k == chunk) chunk_mul else std.math.powi(u64, factor, k) catch unreachable;
        var carry: u64 = 0;
        for (limbs[0..n]) |*l| {
            const v = @as(u64, l.*) * mul + carry;
            l.* = @intCast(v % 1_000_000_000);
            carry = v / 1_000_000_000;
        }
        while (carry != 0) : (carry /= 1_000_000_000) {
            limbs[n] = @intCast(carry % 1_000_000_000);
            n += 1;
        }
        times -= k;
    }
    // The decimal text, most significant digit first.
    var text: [1300]u8 = undefined;
    var len: usize = 0;
    var i = n;
    while (i > 0) {
        i -= 1;
        var chunk_buf: [9]u8 = undefined;
        var v = limbs[i];
        var d: usize = 9;
        while (d > 0) {
            d -= 1;
            chunk_buf[d] = @intCast('0' + v % 10);
            v /= 10;
        }
        var from: usize = 0;
        if (len == 0) {
            while (from < 8 and chunk_buf[from] == '0') from += 1;
        }
        @memcpy(text[len..][0 .. 9 - from], chunk_buf[from..]);
        len += 9 - from;
    }
    var exp: i32 = @as(i32, @intCast(len)) - 1;
    if (e < 0) exp += e;
    // Copy `p` digits and round on the exact tail.
    for (0..p) |k| out[k] = if (k < len) text[k] else '0';
    if (p < len) {
        const next = text[p];
        var tail_zero = true;
        for (text[p + 1 .. len]) |c| {
            if (c != '0') {
                tail_zero = false;
                break;
            }
        }
        const odd = (out[p - 1] - '0') % 2 == 1;
        if (next > '5' or (next == '5' and (!tail_zero or odd))) {
            var k = p;
            while (k > 0) {
                k -= 1;
                if (out[k] == '9') {
                    out[k] = '0';
                } else {
                    out[k] += 1;
                    break;
                }
            } else {
                out[0] = '1';
                exp += 1;
            }
        }
    }
    return exp;
}

/// The string form of a double as Tcl prints it: the shortest digits
/// that read back to the same double, with ".0" on a whole number.
pub fn formatDouble(a: Allocator, x: f64) Allocator.Error![]const u8 {
    if (std.math.isNan(x)) {
        // A NaN with a payload shows it in hex, with no quiet bit, as
        // NaN(123456789abc) (binary-64.2).
        const sign = if (std.math.signbit(x)) "-" else "";
        const payload = @as(u64, @bitCast(x)) & 0x7_ffff_ffff_ffff;
        if (payload == 0) return if (sign.len > 0) "-NaN" else "NaN";
        return std.fmt.allocPrint(a, "{s}NaN({x})", .{ sign, payload });
    }
    if (std.math.isInf(x)) return if (x < 0) "-Inf" else "Inf";
    var buf: [64]u8 = undefined;
    var digs: [32]u8 = undefined;
    var n: usize = 0;
    var exp: i32 = 0;
    var neg = false;
    if (precision != 0 and x != 0) {
        neg = x < 0;
        exp = exactDigits(@abs(x), precision, &digs);
        n = precision;
        while (n > 1 and digs[n - 1] == '0') n -= 1;
    } else {
        const sci = std.fmt.bufPrint(&buf, "{e}", .{x}) catch unreachable;
        // sci is "[-]d[.ddd]e[-]x".
        const epos = std.mem.indexOfScalar(u8, sci, 'e').?;
        exp = std.fmt.parseInt(i32, sci[epos + 1 ..], 10) catch unreachable;
        var mant = sci[0..epos];
        neg = mant[0] == '-';
        if (neg) mant = mant[1..];
        for (mant) |c| if (c != '.') {
            digs[n] = c;
            n += 1;
        };
    }
    var out: std.ArrayList(u8) = .empty;
    if (neg) try out.append(a, '-');
    if (exp < -4 or exp >= 17) {
        try out.append(a, digs[0]);
        if (n > 1) {
            try out.append(a, '.');
            try out.appendSlice(a, digs[1..n]);
        }
        const ae: u32 = @abs(exp);
        const pad: []const u8 = if (precision != 0 and ae < 10) "0" else "";
        try out.print(a, "e{c}{s}{d}", .{ @as(u8, if (exp < 0) 0x2d else 0x2b), pad, ae });
    } else if (exp < 0) {
        try out.appendSlice(a, "0.");
        try out.appendNTimes(a, '0', @intCast(-exp - 1));
        try out.appendSlice(a, digs[0..n]);
    } else {
        const int_len: usize = @intCast(exp + 1);
        if (n <= int_len) {
            try out.appendSlice(a, digs[0..n]);
            try out.appendNTimes(a, '0', int_len - n);
            try out.appendSlice(a, ".0");
        } else {
            try out.appendSlice(a, digs[0..int_len]);
            try out.append(a, '.');
            try out.appendSlice(a, digs[int_len..n]);
        }
    }
    return out.items;
}

// ---- Lists ----

/// Reads one backslash sequence at `s[i]` (the backslash). Appends the
/// result to `out` and returns the index after the sequence. A high
/// surrogate and a `\u` escape of a low surrogate after it are one
/// character, as in Tcl 8.6; `backslashHalves` keeps them two, as in
/// Tcl 9.1.
pub fn backslash(a: Allocator, s: []const u8, i: usize, out: *std.ArrayList(u8)) Allocator.Error!usize {
    return backslashHalves(a, s, i, out, true);
}

/// `backslash`, with `join` false for the rule of Tcl 9.1: each `\u`
/// escape of a surrogate is a character of its own.
pub fn backslashHalves(a: Allocator, s: []const u8, i: usize, out: *std.ArrayList(u8), join: bool) Allocator.Error!usize {
    if (i + 1 >= s.len) {
        try out.append(a, '\\');
        return i + 1;
    }
    const c = s[i + 1];
    var j = i + 2;
    switch (c) {
        'a' => try out.append(a, 7),
        'b' => try out.append(a, 8),
        'f' => try out.append(a, 12),
        'n' => try out.append(a, '\n'),
        'r' => try out.append(a, '\r'),
        't' => try out.append(a, '\t'),
        'v' => try out.append(a, 11),
        '\n' => {
            while (j < s.len and (s[j] == ' ' or s[j] == '\t')) j += 1;
            try out.append(a, ' ');
        },
        '0'...'7' => {
            // A third digit counts only if the value stays in a byte, as in
            // TclParseBackslash in generic/tclParse.c of Tcl (core-8-6-16).
            var v: u32 = c - '0';
            var k: usize = 1;
            while (k < 3 and j < s.len and s[j] >= '0' and s[j] <= '7' and v * 8 + (s[j] - '0') <= 0xff) : (k += 1) {
                v = v * 8 + (s[j] - '0');
                j += 1;
            }
            try appendCodepoint(a, out, v);
        },
        'x', 'u', 'U' => {
            const max: usize = if (c == 'x') 2 else if (c == 'u') 4 else 8;
            var v: u32 = 0;
            var k: usize = 0;
            // `\U` stops once the value passes 0x10FFF, so it never passes
            // U+10FFFF. Later digits stay as text. This follows ParseHex in
            // generic/tclParse.c of Tcl (core-8-6-16).
            while (k < max and j < s.len and std.ascii.isHex(s[j]) and (c != 'U' or v <= 0x10fff)) : (k += 1) {
                v = v *% 16 + (std.fmt.charToDigit(s[j], 16) catch unreachable);
                j += 1;
            }
            if (k == 0) {
                try out.append(a, c);
                return j;
            }
            // A high surrogate and a `\u` escape of a low surrogate after
            // it are one character, as in Tcl 8.6.
            if (join and c == 'u' and v >= 0xd800 and v < 0xdc00 and j + 6 <= s.len and s[j] == '\\' and s[j + 1] == 'u') {
                const lo = std.fmt.parseInt(u32, s[j + 2 .. j + 6], 16) catch 0;
                if (lo >= 0xdc00 and lo < 0xe000 and std.ascii.isHex(s[j + 2])) {
                    try appendCodepoint(a, out, 0x10000 + ((v - 0xd800) << 10) + (lo - 0xdc00));
                    return j + 6;
                }
            }
            try appendCodepoint(a, out, v);
        },
        else => {
            // The sequence is the whole character after the backslash, as
            // in TclParseBackslash: the token of the C API covers it.
            const n = std.unicode.utf8ByteSequenceLength(c) catch 1;
            while (j < s.len and j < i + 1 + n and s[j] & 0xc0 == 0x80) j += 1;
            try out.appendSlice(a, s[i + 1 .. j]);
        },
    }
    return j;
}

/// Appends a character as UTF-8. A surrogate half has the three-byte
/// form, as in Tcl. A value above U+10FFFF is U+FFFD.
pub fn appendCodepoint(a: Allocator, out: *std.ArrayList(u8), cp: u32) Allocator.Error!void {
    var b: [4]u8 = undefined;
    const c: u21 = if (cp > 0x10ffff) 0xfffd else @intCast(cp);
    const n = std.unicode.wtf8Encode(c, &b) catch unreachable;
    try out.appendSlice(a, b[0..n]);
}

/// The place of one element in the text of a list.
pub const Element = struct {
    /// The bytes of the element, without its braces or quotes.
    start: usize,
    end: usize,
    /// The place after the element and its closing brace or quote.
    next: usize,
    kind: enum { bare, braced, quoted },
    /// The element has backslash sequences to substitute: a bare or a
    /// quoted element with a backslash.
    escaped: bool,
};

/// The end of the backslash sequence at `s[i]` for the split of a list.
/// A backslash and a newline take the spaces and tabs after them, as in
/// TclParseBackslash of generic/tclParse.c of Tcl (core-8-6-16). Each
/// other sequence ends after the character after the backslash, at the
/// latest, so no space, brace, or quote is inside it.
fn skipBackslash(s: []const u8, i: usize) usize {
    var j = i + 2;
    if (i + 1 < s.len and s[i + 1] == '\n') {
        while (j < s.len and (s[j] == ' ' or s[j] == '\t')) j += 1;
    }
    return @min(j, s.len);
}

/// The next element of the text `s` of a list at or after `i`, or null
/// at the end. The first fault of the text goes in `fault` when it is
/// not null. The rules follow TclFindElement of generic/tclUtil.c of Tcl
/// (core-8-6-16).
pub fn nextElement(s: []const u8, from: usize, fault: ?*ListFault) error{BadList}!?Element {
    var i = from;
    while (i < s.len and isSpace(s[i])) i += 1;
    if (i >= s.len) return null;
    const bad = struct {
        fn at(f: ?*ListFault, v: ListFault) error{BadList} {
            if (f) |p| p.* = v;
            return error.BadList;
        }
    };
    switch (s[i]) {
        '{' => {
            var depth: usize = 1;
            const start = i + 1;
            i += 1;
            while (i < s.len) {
                switch (s[i]) {
                    '\\' => {
                        i = skipBackslash(s, i);
                        continue;
                    },
                    '{' => depth += 1,
                    '}' => {
                        depth -= 1;
                        if (depth == 0) break;
                    },
                    else => {},
                }
                i += 1;
            }
            if (i >= s.len) return bad.at(fault, .{ .kind = .brace, .rest = "" });
            const end = i;
            i += 1;
            if (i < s.len and !isSpace(s[i])) return bad.at(fault, .{ .kind = .after_brace, .rest = junk(s[i..]) });
            return .{ .start = start, .end = end, .next = i, .kind = .braced, .escaped = false };
        },
        '"' => {
            const start = i + 1;
            var escaped = false;
            i += 1;
            while (i < s.len and s[i] != '"') {
                if (s[i] == '\\') {
                    escaped = true;
                    i = skipBackslash(s, i);
                } else i += 1;
            }
            if (i >= s.len) return bad.at(fault, .{ .kind = .quote, .rest = "" });
            const end = i;
            i += 1;
            if (i < s.len and !isSpace(s[i])) return bad.at(fault, .{ .kind = .after_quote, .rest = junk(s[i..]) });
            return .{ .start = start, .end = end, .next = i, .kind = .quoted, .escaped = escaped };
        },
        else => {
            const start = i;
            var escaped = false;
            while (i < s.len and !isSpace(s[i])) {
                if (s[i] == '\\') {
                    escaped = true;
                    i = skipBackslash(s, i);
                } else i += 1;
            }
            return .{ .start = start, .end = i, .next = i, .kind = .bare, .escaped = escaped };
        },
    }
}

/// Splits a string into list elements by the rules of Tcl lists.
pub fn parseList(a: Allocator, s: []const u8) ListError![]const Value {
    var out: std.ArrayList(Value) = .empty;
    var i: usize = 0;
    while (try nextElement(s, i, null)) |e| : (i = e.next) {
        if (!e.escaped) {
            try out.append(a, .{ .str = s[e.start..e.end] });
            continue;
        }
        var buf: std.ArrayList(u8) = .empty;
        var k = e.start;
        while (k < e.end) {
            if (s[k] == '\\') {
                k = try backslashHalves(a, s[0..e.end], k, &buf, list_join_halves);
            } else {
                try buf.append(a, s[k]);
                k += 1;
            }
        }
        try out.append(a, .{ .str = buf.items });
    }
    return out.items;
}

pub const ListFault = struct {
    kind: enum { brace, quote, after_brace, after_quote },
    rest: []const u8,

    /// The message of Tcl for the fault, in `a`.
    pub fn text(f: ListFault, a: Allocator) Allocator.Error![]const u8 {
        return switch (f.kind) {
            .brace => "unmatched open brace in list",
            .quote => "unmatched open quote in list",
            .after_brace => std.fmt.allocPrint(a, "list element in braces followed by \"{s}\" instead of space", .{f.rest}),
            .after_quote => std.fmt.allocPrint(a, "list element in quotes followed by \"{s}\" instead of space", .{f.rest}),
        };
    }

    /// The error code of Tcl for the fault.
    pub fn code(f: ListFault) []const u8 {
        return switch (f.kind) {
            .brace => "TCL VALUE LIST BRACE",
            .quote => "TCL VALUE LIST QUOTE",
            .after_brace, .after_quote => "TCL VALUE LIST JUNK",
        };
    }
};

/// The first syntax fault of the text of a list, or null.
pub fn listFault(s: []const u8) ?ListFault {
    var fault: ListFault = undefined;
    var i: usize = 0;
    while (true) {
        const e = (nextElement(s, i, &fault) catch return fault) orelse return null;
        i = e.next;
    }
}

/// The text after a closed element, up to a space or 20 bytes.
fn junk(s: []const u8) []const u8 {
    var n: usize = 0;
    while (n < s.len and n < 20 and !isSpace(s[n])) n += 1;
    return s[0..n];
}

/// The string form of a list: each element quoted so that `parseList`
/// gives the same elements back.
///
/// An element that is a list needs its own string form first. A script
/// can nest lists to any depth, so the walk is a loop with one record on
/// the heap for each level: a call for each level ran off the native
/// stack at about 40,000 levels. A record has the elements of its list,
/// the index of the next element, and the text so far. When a list is
/// done, its text goes into the list above as one element.
pub fn listToString(a: Allocator, items: []const Value) Allocator.Error![]const u8 {
    // A list with a list in it goes to the loop with its own records,
    // as a call, so a list with no list in it has the short loop below.
    for (items) |it| if (it == .list) return @call(.never_inline, nestedToString, .{ a, items });
    var out: std.ArrayList(u8) = .empty;
    for (items, 0..) |it, n| {
        if (n > 0) try out.append(a, ' ');
        switch (it) {
            .int => |i| try out.print(a, "{d}", .{i}),
            .double => |d| try out.appendSlice(a, try formatDouble(a, d)),
            .str => |s| try appendElement(a, &out, s, n == 0),
            .tensor => |t| try appendElement(a, &out, try t.text(a), n == 0),
            .bytes => |b| try appendElement(a, &out, try b.text(a), n == 0),
            .series, .big => try appendElement(a, &out, try it.toStr(a), n == 0),
            .list => unreachable,
        }
    }
    return out.items;
}

/// `listToString` for a list with a list in it, with a loop and no
/// recursion: a list of 200,000 nested lists used the native stack up.
fn nestedToString(a: Allocator, items: []const Value) Allocator.Error![]const u8 {
    const Level = struct { items: []const Value, n: usize = 0, out: std.ArrayList(u8) = .empty };
    var first: Level = .{ .items = items };
    // The levels below the first, which is on the stack: a list with no
    // list in it allocates no record.
    var stack: std.ArrayList(Level) = .empty;
    var cur: *Level = &first;
    while (true) {
        if (cur.n == cur.items.len) {
            const text = cur.out.items;
            if (stack.items.len == 0) return text;
            _ = stack.pop();
            cur = if (stack.items.len == 0) &first else &stack.items[stack.items.len - 1];
            try appendElement(a, &cur.out, text, cur.n == 0);
            cur.n += 1;
            continue;
        }
        if (cur.n > 0) try cur.out.append(a, ' ');
        switch (cur.items[cur.n]) {
            .int => |i| try cur.out.print(a, "{d}", .{i}),
            .double => |d| try cur.out.appendSlice(a, try formatDouble(a, d)),
            .str => |s| try appendElement(a, &cur.out, s, cur.n == 0),
            .tensor => |t| try appendElement(a, &cur.out, try t.text(a), cur.n == 0),
            .bytes => |b| try appendElement(a, &cur.out, try b.text(a), cur.n == 0),
            .series => |sr| try appendElement(a, &cur.out, try (Value{ .series = sr }).toStr(a), cur.n == 0),
            .big => |b| try appendElement(a, &cur.out, try (Value{ .big = b }).toStr(a), cur.n == 0),
            .list => |l| {
                // A list that has its string uses it, as `toStr` does:
                // the text of a script stays as it was (#284).
                if (l.obj.str_for == l.len and l.obj.own_stamp == 0) {
                    try appendElement(a, &cur.out, l.obj.str, cur.n == 0);
                    cur.n += 1;
                    continue;
                }
                // The append can move the records, so `cur` is read again.
                try stack.append(a, .{ .items = l.items() });
                cur = &stack.items[stack.items.len - 1];
                continue;
            },
        }
        cur.n += 1;
    }
}

/// Appends one list element with the quotes that it needs.
pub fn appendElement(a: Allocator, out: *std.ArrayList(u8), s: []const u8, first: bool) Allocator.Error!void {
    if (s.len == 0) return out.appendSlice(a, "{}");
    // Tcl braces an element when a character asks for braces, and uses
    // backslashes when only `]` or an inner `"` needs a quote, or when
    // braces cannot hold the element.
    var want_brace = (first and s[0] == '#') or s[0] == '{' or s[0] == '"';
    var want_escape = false;
    var depth: isize = 0;
    var balanced = true;
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        const c = s[i];
        switch (c) {
            '{' => depth += 1,
            '}' => {
                depth -= 1;
                if (depth < 0) balanced = false;
            },
            '\\' => {
                want_brace = true;
                if (i + 1 >= s.len or s[i + 1] == '\n') balanced = false;
                i += 1;
            },
            ' ', '\t', '\n', '\r', 11, 12, ';', '$', '[' => want_brace = true,
            ']', '"' => want_escape = true,
            else => {},
        }
    }
    if (depth != 0) balanced = false;
    if (!want_brace and !want_escape and balanced) return out.appendSlice(a, s);
    if (balanced and (want_brace or !want_escape)) {
        try out.append(a, '{');
        try out.appendSlice(a, s);
        return out.append(a, '}');
    }
    for (s, 0..) |c, k| {
        if (first and k == 0 and c == '#') try out.append(a, '\\');
        switch (c) {
            '{', '}' => {
                if (!balanced) try out.append(a, '\\');
                try out.append(a, c);
            },
            '\\', ' ', ';', '"', '$', '[', ']' => {
                try out.append(a, '\\');
                try out.append(a, c);
            },
            '\t' => try out.appendSlice(a, "\\t"),
            '\n' => try out.appendSlice(a, "\\n"),
            '\r' => try out.appendSlice(a, "\\r"),
            11 => try out.appendSlice(a, "\\v"),
            12 => try out.appendSlice(a, "\\f"),
            else => try out.append(a, c),
        }
    }
}

test "numbers keep the forms of Tcl" {
    try std.testing.expectEqual(@as(?i64, 16), parseInt("0x10"));
    try std.testing.expectEqual(@as(?i64, 8), parseInt("010"));
    try std.testing.expectEqual(@as(?i64, -5), parseInt(" -5 "));
    try std.testing.expectEqual(@as(?i64, null), parseInt("1.0"));
    try std.testing.expectEqual(@as(?i64, null), parseInt("08"));
    try std.testing.expectEqual(@as(?f64, 1.5), parseDouble("1.5"));
    try std.testing.expectEqual(@as(?f64, null), parseDouble("abc"));
}

test "a double prints with the shortest digits" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_]struct { f64, []const u8 }{
        .{ 1.0, "1.0" },                      .{ 0.1, "0.1" },                  .{ -2.5, "-2.5" },
        .{ 1e20, "1e+20" },                   .{ 1.5e-7, "1.5e-7" },            .{ 123456.789, "123456.789" },
        .{ 0.0001, "0.0001" },                .{ 1e16, "10000000000000000.0" }, .{ 3.0e15, "3000000000000000.0" },
        .{ 1.0 / 3.0, "0.3333333333333333" },
    };
    for (cases) |c| {
        try std.testing.expectEqualStrings(c[1], try formatDouble(a, c[0]));
    }
}

test "each power of 2 reads back from its text (#2586)" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The gap below a power of 2 is half the gap above it, and Tcl 8.6.16
    // gives a text for more than 200 of them that reads back to another double.
    var x: f64 = std.math.floatTrueMin(f64);
    while (!std.math.isInf(x)) : (x *= 2) try std.testing.expectEqual(x, parseDouble(try formatDouble(a, x)).?);
    try std.testing.expectEqualStrings("4.656612873077393e-10", try formatDouble(a, 0x1p-31));
    try std.testing.expectEqualStrings("1.7800590868057611e-307", try formatDouble(a, 0x1p-1019));
}

test "a list round-trips through its string form" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const items = [_]Value{ .{ .str = "a b" }, .{ .str = "" }, .{ .str = "{" }, .{ .int = 3 }, .{ .str = "x\\" }, .{ .str = "$v" } };
    const s = try listToString(a, &items);
    try std.testing.expectEqualStrings("{a b} {} \\{ 3 x\\\\ {$v}", s);
    const back = try parseList(a, s);
    try std.testing.expectEqual(items.len, back.len);
    for (items, back) |x, y| try std.testing.expectEqualStrings(try x.toStr(a), try y.toStr(a));
    try std.testing.expectError(error.BadList, parseList(a, "{a b"));
    try std.testing.expectError(error.BadList, parseList(a, "{a}b"));
}

test "nextElement gives the place of each element, as TclFindElement" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s = " {x y} \"q\\n\" z ";
    var e = (try nextElement(s, 0, null)).?;
    try std.testing.expectEqualStrings("x y", s[e.start..e.end]);
    try std.testing.expect(e.kind == .braced and !e.escaped);
    e = (try nextElement(s, e.next, null)).?;
    try std.testing.expectEqualStrings("q\\n", s[e.start..e.end]);
    try std.testing.expect(e.kind == .quoted and e.escaped);
    e = (try nextElement(s, e.next, null)).?;
    try std.testing.expectEqualStrings("z", s[e.start..e.end]);
    try std.testing.expect((try nextElement(s, e.next, null)) == null);
    // A backslash and a newline take the spaces after them, so the
    // element goes on.
    const l = try parseList(a, "a\\\n   b");
    try std.testing.expectEqual(@as(usize, 1), l.len);
    try std.testing.expectEqualStrings("a b", l[0].str);
    var f: ListFault = undefined;
    try std.testing.expectError(error.BadList, nextElement("{a}b", 0, &f));
    try std.testing.expect(f.kind == .after_brace);
    try std.testing.expect(listFault("\"a").?.kind == .quote);
}

test "the text of bytes and the compares of bytes with text" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var prng = std.Random.DefaultPrng.init(17);
    const r = prng.random();
    for (0..300) |k| {
        var x: [80]u8 = undefined;
        var y: [80]u8 = undefined;
        const nx = r.uintAtMost(usize, x.len);
        const ny = r.uintAtMost(usize, y.len);
        for (x[0..nx]) |*b| b.* = if (k % 3 == 0) r.uintLessThan(u8, 0x80) else r.int(u8);
        // A common start, so that the vector loop runs.
        @memcpy(y[0..@min(nx, ny)], x[0..@min(nx, ny)]);
        if (ny > 0 and r.boolean()) y[r.uintLessThan(usize, ny)] = r.int(u8);
        const tx = try bytesToUtf8(a, x[0..nx]);
        const ty = try bytesToUtf8(a, y[0..ny]);
        try std.testing.expectEqual(nx + highCount(x[0..nx]), tx.len);
        try std.testing.expect(std.unicode.utf8ValidateSlice(tx));
        const want = std.mem.order(u8, tx, ty);
        try std.testing.expectEqual(want, orderBytes(x[0..nx], y[0..ny]));
        try std.testing.expectEqual(want, orderBytesText(x[0..nx], ty));
    }
}
