//! The writer of a document of the reader (ISO 32000-2, 7.5): a full
//! write, or an incremental update.
//!
//! A full write keeps only the objects that the trailer reaches, from
//! `/Root`, `/Info`, and `/Encrypt`, and numbers them again from 1 in
//! the order that it reaches them. A reference to a page that is not in
//! the page tree any more, such as a destination of a removed page,
//! becomes `null`, so that the page and what it holds go. With object
//! streams, each object that is no stream goes into an object stream of
//! at most 100 objects, and a cross-reference stream takes the place of
//! the table.
//!
//! An incremental update appends the changed and the new objects
//! (`Document.changed`) to the bytes of the file, with a section of the
//! kind of the last one and a `/Prev` to it, so the bytes before stay
//! the same: a signature of them stays good.
//!
//! An encrypted file stays encrypted with its keys and its first ID: each
//! string and stream gets the key of its new number, with the same
//! exceptions as the reader (`Document.streamMethod`). A file that the
//! reader can not decrypt is not written.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const obj = @import("obj.zig");
const doc_mod = @import("doc.zig");
const crypt = @import("crypt.zig");

const Document = doc_mod.Document;
const Object = obj.Object;
const Dict = obj.Dict;
const Ref = obj.Ref;

pub const Error = error{ OutOfMemory, TooLarge, Encrypted, Repaired };

pub const Options = struct {
    incremental: bool = false,
    object_streams: bool = false,
    /// Deflate each stream with no filter of more than 64 bytes, except
    /// XMP metadata.
    compress: bool = true,
    /// The IVs of AES, from the caller, for an encrypted file.
    rng: ?std.Random = null,
};

/// The most objects in an object stream.
const objstm_size = 100;

const W = struct {
    d: *Document,
    gpa: std.mem.Allocator,
    a: std.mem.Allocator,
    sec: ?*const crypt.Security,
    rng: ?std.Random,
    /// The number and the generation of the object that is being
    /// written, for its key: 0 for no encryption.
    num: u32 = 0,
    gen: u16 = 0,
    /// The new number of each old one, for a full write.
    map: ?*const std.AutoHashMapUnmanaged(u32, u32) = null,

    /// An IV of AES: random from the caller, else a hash of the key,
    /// the object, and the data, so that a write with no source of
    /// random bytes gives the same file each time.
    fn iv(w: *W, data: []const u8) [16]u8 {
        var b: [16]u8 = undefined;
        if (w.rng) |r| {
            r.bytes(&b);
            return b;
        }
        var h = std.crypto.hash.sha2.Sha256.init(.{});
        if (w.sec) |s| h.update(s.key[0..s.key_len]);
        var head: [6]u8 = undefined;
        std.mem.writeInt(u32, head[0..4], w.num, .little);
        std.mem.writeInt(u16, head[4..6], w.gen, .little);
        h.update(&head);
        h.update(data);
        var full_hash: [32]u8 = undefined;
        h.final(&full_hash);
        @memcpy(&b, full_hash[0..16]);
        return b;
    }

    fn name(w: *W, out: *std.ArrayList(u8), n: []const u8) !void {
        try out.append(w.a, '/');
        for (n) |c| switch (c) {
            0...0x20, 0x7f...0xff, '(', ')', '<', '>', '[', ']', '{', '}', '/', '%', '#' => try out.print(w.a, "#{X:0>2}", .{c}),
            else => try out.append(w.a, c),
        };
    }

    fn string(w: *W, out: *std.ArrayList(u8), s0: []const u8, clear: bool) !void {
        var s = s0;
        var hex = false;
        if (w.sec) |sec| if (w.num != 0 and !clear and sec.str != .none) {
            s = try sec.encrypt(w.a, sec.str, w.num, w.gen, s0, w.iv(s0));
            hex = true;
        };
        if (!hex) {
            var odd: usize = 0;
            for (s) |c| if (c < 0x20 or c >= 0x7f) {
                odd += 1;
            };
            hex = odd * 4 > s.len;
        }
        if (hex) return out.print(w.a, "<{x}>", .{s});
        try out.append(w.a, '(');
        for (s) |c| switch (c) {
            '(', ')', '\\' => try out.appendSlice(w.a, &.{ '\\', c }),
            '\n' => try out.appendSlice(w.a, "\\n"),
            '\r' => try out.appendSlice(w.a, "\\r"),
            0...0x09, 0x0b, 0x0c, 0x0e...0x1f, 0x7f...0xff => try out.print(w.a, "\\{o:0>3}", .{c}),
            else => try out.append(w.a, c),
        };
        try out.append(w.a, ')');
    }

    fn real(w: *W, out: *std.ArrayList(u8), x: f64) !void {
        if (!std.math.isFinite(x)) return out.append(w.a, '0');
        if (x == @trunc(x) and @abs(x) < 1e15) return out.print(w.a, "{d}", .{@as(i64, @intFromFloat(x))});
        var buf: [64]u8 = undefined;
        var s: []const u8 = std.fmt.bufPrint(&buf, "{d:.6}", .{x}) catch return out.append(w.a, '0');
        s = std.mem.trimEnd(u8, s, "0");
        s = std.mem.trimEnd(u8, s, ".");
        if (s.len == 0 or std.mem.eql(u8, s, "-")) s = "0";
        try out.appendSlice(w.a, s);
    }

    fn ref(w: *W, out: *std.ArrayList(u8), r: Ref) !void {
        if (w.map) |m| {
            const n = m.get(r.num) orelse return out.appendSlice(w.a, "null");
            return out.print(w.a, "{d} 0 R", .{n});
        }
        try out.print(w.a, "{d} {d} R", .{ r.num, r.gen });
    }

    /// An object that is no stream.
    fn value(w: *W, out: *std.ArrayList(u8), o: Object, depth: usize) error{OutOfMemory}!void {
        if (depth > 256) return out.appendSlice(w.a, "null");
        switch (o) {
            .null, .stream => try out.appendSlice(w.a, "null"),
            .boolean => |b| try out.appendSlice(w.a, if (b) "true" else "false"),
            .int => |i| try out.print(w.a, "{d}", .{i}),
            .real => |x| try w.real(out, x),
            .name => |n| try w.name(out, n),
            .string => |s| try w.string(out, s, false),
            .ref => |r| try w.ref(out, r),
            .array => |arr| {
                try out.append(w.a, '[');
                for (arr, 0..) |x, i| {
                    if (i > 0) try out.append(w.a, ' ');
                    try w.value(out, x, depth + 1);
                }
                try out.append(w.a, ']');
            },
            .dict => |dd| try w.dict(out, dd, depth),
        }
    }

    fn dict(w: *W, out: *std.ArrayList(u8), dd: Dict, depth: usize) !void {
        // The /Contents of a signature has no encryption (7.6.2).
        const sig = dd.get("ByteRange") != null;
        try out.appendSlice(w.a, "<<");
        for (dd.keys, dd.vals) |k, v| {
            if (v == .null) continue;
            try out.append(w.a, ' ');
            try w.name(out, k);
            try out.append(w.a, ' ');
            if (sig and std.mem.eql(u8, k, "Contents") and v == .string) {
                try w.string(out, v.string, true);
            } else try w.value(out, v, depth + 1);
        }
        try out.appendSlice(w.a, " >>");
    }

    /// An indirect object `num`, with `body` the object of the file.
    /// `clear` writes it with no encryption: the encryption dictionary.
    fn indirect(w: *W, out: *std.ArrayList(u8), num: u32, gen: u16, o: Object, clear: bool, compress: bool) !void {
        w.num = if (clear) 0 else num;
        w.gen = gen;
        try out.print(w.a, "{d} {d} obj\n", .{ num, gen });
        switch (o) {
            .stream => |s| {
                var dd = s.dict;
                var data = s.raw;
                // XMP metadata stays plain text, so that a program with no
                // PDF reader finds it (ISO 32000-1, 14.3.2).
                const xmp = if (dd.get("Type")) |x| x.isName("Metadata") else false;
                if (compress and !xmp and data.len > 64 and dd.get("Filter") == null) {
                    data = try zlib(w.a, data);
                    dd = try doc_mod.dictWith(w.a, dd, "Filter", .{ .name = "FlateDecode" });
                    dd = try doc_mod.dictWith(w.a, dd, "DecodeParms", null);
                }
                if (w.sec) |sec| if (!clear) {
                    const m = doc_mod.streamMethod(w.d, sec, dd);
                    if (m != .none) data = try sec.encrypt(w.a, m, num, gen, data, w.iv(data));
                };
                dd = try doc_mod.dictWith(w.a, dd, "Length", .{ .int = @intCast(data.len) });
                try w.dict(out, dd, 0);
                try out.appendSlice(w.a, "\nstream\n");
                try out.appendSlice(w.a, data);
                try out.appendSlice(w.a, "\nendstream");
            },
            else => try w.value(out, o, 0),
        }
        try out.appendSlice(w.a, "\nendobj\n");
        w.num = 0;
    }
};

/// The bytes of the document with its edits, in `gpa`.
pub fn write(d: *Document, gpa: std.mem.Allocator, opts: Options) Error![]u8 {
    if (d.encrypted) {
        const s = d.security orelse return error.Encrypted;
        if (s.locked) return error.Encrypted;
    }
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    var w: W = .{
        .d = d,
        .gpa = gpa,
        .a = arena.allocator(),
        .sec = if (d.security) |*s| s else null,
        .rng = opts.rng,
    };
    const out = if (opts.incremental) try incremental(&w, opts) else try full(&w, opts);
    return gpa.dupe(u8, out);
}

/// The objects of the trailer that a write keeps, by key.
const trailer_keys = [_][]const u8{ "Root", "Info", "Encrypt", "ID" };

/// The numbers of the pages of the page tree.
fn pageSet(w: *W) !std.AutoHashMapUnmanaged(u32, void) {
    var set: std.AutoHashMapUnmanaged(u32, void) = .empty;
    const pages = w.d.pageList() catch return set;
    for (pages) |p| if (p.ref) |r| try set.put(w.a, r.num, {});
    return set;
}

fn isPageOutside(o: Object, pages: *const std.AutoHashMapUnmanaged(u32, void), num: u32) bool {
    const dd = o.dictOf() orelse return false;
    const ty = dd.get("Type") orelse return false;
    return ty.isName("Page") and !pages.contains(num);
}

/// Adds the references of `o` to the work list.
fn refsOf(w: *W, o: Object, todo: *std.ArrayList(u32), depth: usize) !void {
    if (depth > 256) return;
    switch (o) {
        .ref => |r| try todo.append(w.a, r.num),
        .array => |arr| for (arr) |x| try refsOf(w, x, todo, depth + 1),
        .dict => |dd| for (dd.vals) |x| try refsOf(w, x, todo, depth + 1),
        .stream => |s| for (s.dict.vals) |x| try refsOf(w, x, todo, depth + 1),
        else => {},
    }
}

fn full(w: *W, opts: Options) ![]u8 {
    const d = w.d;
    const a = w.a;
    const pages = try pageSet(w);
    // The objects that the trailer reaches, in order.
    var map: std.AutoHashMapUnmanaged(u32, u32) = .empty;
    var order: std.ArrayList(u32) = .empty;
    var todo: std.ArrayList(u32) = .empty;
    for (trailer_keys) |k| if (d.trailer.get(k)) |v| try refsOf(w, v, &todo, 0);
    var i: usize = 0;
    while (i < todo.items.len) : (i += 1) {
        const num = todo.items[i];
        if (map.contains(num) or num == 0) continue;
        const o = d.load(.{ .num = num, .gen = 0 }) orelse continue;
        if (isPageOutside(o, &pages, num)) continue;
        if (order.items.len >= doc_mod.max_object - 2) return error.TooLarge;
        try order.append(a, num);
        try map.put(a, num, @intCast(order.items.len));
        try refsOf(w, o, &todo, 0);
    }
    w.map = &map;

    var out: std.ArrayList(u8) = .empty;
    var version = d.version;
    if (!std.ascii.isDigit(version[0]) or version[1] != '.' or !std.ascii.isDigit(version[2])) version = "1.7".*;
    if (opts.object_streams and std.mem.order(u8, &version, "1.5") == .lt) version = "1.5".*;
    try out.print(a, "%PDF-{s}\n%\xe2\xe3\xcf\xd3\n", .{&version});
    const n = order.items.len;
    // The entry of each new number: an offset, or an object stream and
    // an index.
    const Entry = XEntry;
    var entries = try a.alloc(Entry, n + 1);
    entries[0] = .{ .kind = 0, .f1 = 0, .f2 = 65535 };
    var next: u32 = @intCast(n + 1);
    var packed_objs: std.ArrayList(u32) = .empty;
    for (order.items, 1..) |old, newn| {
        const o = d.load(.{ .num = old, .gen = 0 }).?;
        const clear = d.encrypt_num == old;
        if (opts.object_streams and o != .stream and !clear) {
            try packed_objs.append(a, @intCast(newn));
            continue;
        }
        entries[newn] = .{ .kind = 1, .f1 = out.items.len, .f2 = 0 };
        try w.indirect(&out, @intCast(newn), 0, o, clear, opts.compress);
    }
    // The object streams.
    var at: usize = 0;
    while (at < packed_objs.items.len) : (at += objstm_size) {
        const group = packed_objs.items[at..@min(packed_objs.items.len, at + objstm_size)];
        var head: std.ArrayList(u8) = .empty;
        var body: std.ArrayList(u8) = .empty;
        const stm_num = next;
        next += 1;
        for (group, 0..) |newn, k| {
            const o = d.load(.{ .num = order.items[newn - 1], .gen = 0 }).?;
            try head.print(a, "{d} {d} ", .{ newn, body.items.len });
            // The strings of an object stream have the encryption of the
            // stream, and none of their own.
            w.num = 0;
            try w.value(&body, o, 0);
            try body.append(a, '\n');
            entries[newn] = .{ .kind = 2, .f1 = stm_num, .f2 = @intCast(k) };
        }
        const data = try std.mem.concat(a, u8, &.{ head.items, body.items });
        const sd: Dict = .{
            .keys = &.{ "Type", "N", "First" },
            .vals = &.{ .{ .name = "ObjStm" }, .{ .int = @intCast(group.len) }, .{ .int = @intCast(head.items.len) } },
        };
        entries = try a.realloc(entries, @max(entries.len, stm_num + 1));
        entries[stm_num] = .{ .kind = 1, .f1 = out.items.len, .f2 = 0 };
        try w.indirect(&out, stm_num, 0, .{ .stream = .{ .dict = sd, .raw = data } }, false, true);
    }
    const trailer = try newTrailer(w, out.items);
    if (opts.object_streams) {
        const xnum = next;
        entries = try a.realloc(entries, xnum + 1);
        entries[xnum] = .{ .kind = 1, .f1 = out.items.len, .f2 = 0 };
        const xs = try xrefStream(w, SliceEntries{ .s = entries }, &.{.{ 0, xnum + 1 }}, trailer, null);
        const off = out.items.len;
        try w.indirect(&out, xnum, 0, xs, true, false);
        try out.print(a, "startxref\n{d}\n%%EOF\n", .{off});
    } else {
        const off = out.items.len;
        try out.print(a, "xref\n0 {d}\n", .{entries.len});
        for (entries) |e| {
            if (e.kind == 0) {
                try out.appendSlice(a, "0000000000 65535 f\r\n");
            } else try out.print(a, "{d:0>10} 00000 n\r\n", .{e.f1});
        }
        try out.appendSlice(a, "trailer\n");
        w.num = 0;
        try w.dict(&out, try doc_mod.dictWith(a, trailer, "Size", .{ .int = @intCast(entries.len) }), 0);
        try out.print(a, "\nstartxref\n{d}\n%%EOF\n", .{off});
    }
    return out.items;
}

/// The keys of the trailer of a new section: those of `trailer_keys`,
/// with an ID whose second part is new.
fn newTrailer(w: *W, written: []const u8) !Dict {
    const d = w.d;
    var t: Dict = .{};
    for (trailer_keys) |k| {
        if (std.mem.eql(u8, k, "ID")) continue;
        if (d.trailer.get(k)) |v| t = try doc_mod.dictWith(w.a, t, k, v);
    }
    var h = std.crypto.hash.Md5.init(.{});
    h.update(written[written.len -| 4096..]);
    var len: [8]u8 = undefined;
    std.mem.writeInt(u64, &len, written.len, .little);
    h.update(&len);
    var id1: [16]u8 = undefined;
    h.final(&id1);
    // An encrypted file keeps the first ID that its keys come from,
    // empty for none.
    var id0: []const u8 = if (d.security != null) "" else try w.a.dupe(u8, &id1);
    if (d.trailer.get("ID")) |idv| {
        const id = d.resolve(idv);
        if (id == .array and id.array.len > 0) {
            const f = d.resolve(id.array[0]);
            if (f == .string) id0 = f.string;
        }
    }
    const arr = try w.a.alloc(Object, 2);
    arr[0] = .{ .string = id0 };
    arr[1] = .{ .string = try w.a.dupe(u8, &id1) };
    return doc_mod.dictWith(w.a, t, "ID", .{ .array = arr });
}

const XEntry = struct { kind: u8, f1: u64, f2: u32 };

/// A cross-reference stream of the entries, with the subsections
/// `ranges` of first number and count. `entries` gives the entry of a
/// number with `get`.
fn xrefStream(w: *W, entries: anytype, ranges: []const [2]u32, trailer: Dict, prev: ?usize) !Object {
    var top: u64 = 0;
    for (ranges) |r| for (r[0]..r[0] + r[1]) |k| {
        top = @max(top, entries.get(@intCast(k)).f1);
    };
    var w1: u8 = 1;
    while (w1 < 8 and top >> @intCast(w1 * 8) != 0) w1 += 1;
    var data: std.ArrayList(u8) = .empty;
    var index: std.ArrayList(Object) = .empty;
    for (ranges) |r| {
        try index.append(w.a, .{ .int = r[0] });
        try index.append(w.a, .{ .int = r[1] });
        for (r[0]..r[0] + r[1]) |k| {
            const e = entries.get(@intCast(k));
            try data.append(w.a, e.kind);
            var j: u8 = w1;
            while (j > 0) : (j -= 1) try data.append(w.a, @truncate(e.f1 >> @intCast((j - 1) * 8)));
            try data.appendSlice(w.a, &.{ @truncate(e.f2 >> 8), @truncate(e.f2) });
        }
    }
    const size = ranges[ranges.len - 1][0] + ranges[ranges.len - 1][1];
    var dd = trailer;
    dd = try doc_mod.dictWith(w.a, dd, "Type", .{ .name = "XRef" });
    dd = try doc_mod.dictWith(w.a, dd, "Size", .{ .int = size });
    const ws = try w.a.alloc(Object, 3);
    ws[0] = .{ .int = 1 };
    ws[1] = .{ .int = w1 };
    ws[2] = .{ .int = 2 };
    dd = try doc_mod.dictWith(w.a, dd, "W", .{ .array = ws });
    dd = try doc_mod.dictWith(w.a, dd, "Index", .{ .array = index.items });
    if (prev) |p| dd = try doc_mod.dictWith(w.a, dd, "Prev", .{ .int = @intCast(p) });
    dd = try doc_mod.dictWith(w.a, dd, "Filter", .{ .name = "FlateDecode" });
    return .{ .stream = .{ .dict = dd, .raw = try zlib(w.a, data.items) } };
}

fn incremental(w: *W, opts: Options) ![]u8 {
    const d = w.d;
    const a = w.a;
    const prev = d.startxref orelse return error.Repaired;
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, d.bytes);
    if (out.items.len == 0 or out.items[out.items.len - 1] != '\n') try out.append(a, '\n');
    var nums: std.ArrayList(u32) = .empty;
    var it = d.changed.keyIterator();
    while (it.next()) |k| try nums.append(a, k.*);
    std.sort.pdq(u32, nums.items, {}, std.sort.asc(u32));
    const Entry = XEntry;
    var entries: std.AutoHashMapUnmanaged(u32, Entry) = .empty;
    for (nums.items) |num| {
        const o = d.changed.get(num).?;
        try entries.put(a, num, .{ .kind = 1, .f1 = out.items.len, .f2 = 0 });
        try w.indirect(&out, num, 0, o, d.encrypt_num == num, opts.compress);
    }
    var size: u32 = d.highestNumber() + 1;
    const trailer = try newTrailer(w, out.items);
    // The subsections: runs of numbers in a row.
    var ranges: std.ArrayList([2]u32) = .empty;
    if (d.xref_is_stream) {
        const xnum = size;
        size += 1;
        try entries.put(a, xnum, .{ .kind = 1, .f1 = out.items.len, .f2 = 0 });
        try nums.append(a, xnum);
    }
    for (nums.items) |num| {
        if (ranges.items.len > 0) {
            const last = &ranges.items[ranges.items.len - 1];
            if (last[0] + last[1] == num) {
                last[1] += 1;
                continue;
            }
        }
        try ranges.append(a, .{ num, 1 });
    }
    if (d.xref_is_stream) {
        const xnum = size - 1;
        if (ranges.items.len == 0) try ranges.append(a, .{ xnum, 1 });
        const xs = try xrefStream(w, MapEntries{ .m = &entries }, ranges.items, trailer, prev);
        const xs_dict = try doc_mod.dictWith(a, xs.stream.dict, "Size", .{ .int = size });
        const off = out.items.len;
        try w.indirect(&out, xnum, 0, .{ .stream = .{ .dict = xs_dict, .raw = xs.stream.raw } }, true, false);
        try out.print(a, "startxref\n{d}\n%%EOF\n", .{off});
        return out.items;
    }
    const off = out.items.len;
    try out.appendSlice(a, "xref\n");
    for (ranges.items) |r| {
        try out.print(a, "{d} {d}\n", .{ r[0], r[1] });
        for (r[0]..r[0] + r[1]) |k| try out.print(a, "{d:0>10} 00000 n\r\n", .{entries.get(@intCast(k)).?.f1});
    }
    var tr = try doc_mod.dictWith(a, trailer, "Size", .{ .int = size });
    tr = try doc_mod.dictWith(a, tr, "Prev", .{ .int = @intCast(prev) });
    try out.appendSlice(a, "trailer\n");
    w.num = 0;
    try w.dict(&out, tr, 0);
    try out.print(a, "\nstartxref\n{d}\n%%EOF\n", .{off});
    return out.items;
}

const SliceEntries = struct {
    s: []const XEntry,
    fn get(e: SliceEntries, k: u32) XEntry {
        return e.s[k];
    }
};

const MapEntries = struct {
    m: *const std.AutoHashMapUnmanaged(u32, XEntry),
    fn get(e: MapEntries, k: u32) XEntry {
        return e.m.get(k) orelse .{ .kind = 0, .f1 = 0, .f2 = 0 };
    }
};

/// Data as a zlib stream.
pub fn zlib(a: std.mem.Allocator, data: []const u8) ![]u8 {
    var aw: std.Io.Writer.Allocating = try .initCapacity(a, data.len / 2 + 64);
    const window = try a.alloc(u8, std.compress.flate.max_window_len);
    var c = std.compress.flate.Compress.init(&aw.writer, window, .zlib, .default) catch return error.OutOfMemory;
    c.writer.writeAll(data) catch return error.OutOfMemory;
    c.finish() catch return error.OutOfMemory;
    return aw.written();
}

const tt = std.testing;
const edit = @import("edit.zig");

/// A file of three pages with a table, an outline to page 3, and a
/// page tree of two levels with an inherited media box.
fn sample(a: std.mem.Allocator) ![]u8 {
    var b: std.ArrayList(u8) = .empty;
    try b.appendSlice(a, "%PDF-1.4\n");
    const objs = [_][]const u8{
        "<< /Type /Catalog /Pages 2 0 R /Outlines 9 0 R >>",
        "<< /Type /Pages /Kids [3 0 R 6 0 R] /Count 3 /MediaBox [0 0 200 100] >>",
        "<< /Type /Page /Parent 2 0 R /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>",
        "", // 4: the content of page 1.
        "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
        "<< /Type /Pages /Parent 2 0 R /Kids [7 0 R 8 0 R] /Count 2 /Rotate 90 >>",
        "<< /Type /Page /Parent 6 0 R /Resources << /Font << /F1 5 0 R >> >> /Contents 11 0 R >>",
        "<< /Type /Page /Parent 6 0 R /MediaBox [0 0 300 300] >>",
        "<< /Type /Outlines /First 10 0 R /Last 10 0 R /Count 1 >>",
        "<< /Title (Three) /Parent 9 0 R /Dest [8 0 R /Fit] >>",
        "", // 11: the content of page 2.
    };
    var offs: [11]usize = undefined;
    for (objs, 1..) |o, n| {
        offs[n - 1] = b.items.len;
        const content: ?[]const u8 = switch (n) {
            4 => "BT /F1 12 Tf 10 50 Td (One) Tj ET",
            11 => "BT /F1 12 Tf 10 50 Td (Two) Tj ET",
            else => null,
        };
        if (content) |s| {
            try b.print(a, "{d} 0 obj << /Length {d} >> stream\n{s}\nendstream endobj\n", .{ n, s.len, s });
        } else try b.print(a, "{d} 0 obj {s} endobj\n", .{ n, o });
    }
    const xref = b.items.len;
    try b.appendSlice(a, "xref\n0 12\n0000000000 65535 f \n");
    for (offs) |o| try b.print(a, "{d:0>10} 00000 n \n", .{o});
    try b.print(a, "trailer << /Size 12 /Root 1 0 R >>\nstartxref\n{d}\n%%EOF\n", .{xref});
    return b.items;
}

fn reopen(bytes: []const u8) !*Document {
    const d = try Document.open(tt.allocator, bytes, .{});
    errdefer d.deinit();
    try tt.expect(!d.repaired);
    return d;
}

fn contentOf(d: *Document, i: usize) ![]const u8 {
    const p = (try d.pageList())[i];
    return d.streamData(d.resolve(p.dict.get("Contents") orelse return "").stream);
}

test "a full write, with and without object streams, reads back" {
    var arena = std.heap.ArenaAllocator.init(tt.allocator);
    defer arena.deinit();
    const d = try Document.open(tt.allocator, try sample(arena.allocator()), .{});
    defer d.deinit();
    try edit.setPath(d, null, &.{ "Root", "PageMode" }, .{ .name = "UseOutlines" });
    try edit.setInfo(d, "Title", "Café notes");
    for ([_]bool{ false, true }) |os| {
        const out = try write(d, tt.allocator, .{ .object_streams = os });
        defer tt.allocator.free(out);
        const e = try reopen(out);
        defer e.deinit();
        const pages = try e.pageList();
        try tt.expectEqual(@as(usize, 3), pages.len);
        try tt.expectEqual(@as(i64, 90), pages[1].rotate);
        try tt.expectEqual(@as(f64, 300), pages[2].media_box[2]);
        try tt.expectEqualStrings("BT /F1 12 Tf 10 50 Td (Two) Tj ET", try contentOf(e, 1));
        try tt.expect(e.catalog().?.get("PageMode").?.isName("UseOutlines"));
        const info = e.resolve(e.trailer.get("Info").?).dict;
        try tt.expectEqualStrings("\xfe\xff\x00C\x00a\x00f\x00\xe9\x00 \x00n\x00o\x00t\x00e\x00s", info.get("Title").?.string);
        try tt.expectEqualStrings(if (os) "1.5" else "1.4", &e.version);
    }
}

test "an incremental update keeps the bytes of the file" {
    var arena = std.heap.ArenaAllocator.init(tt.allocator);
    defer arena.deinit();
    const src = try sample(arena.allocator());
    const d = try Document.open(tt.allocator, src, .{});
    defer d.deinit();
    try edit.setInfo(d, "Author", "Ana");
    const out = try write(d, tt.allocator, .{ .incremental = true });
    defer tt.allocator.free(out);
    try tt.expectEqualStrings(src, out[0..src.len]);
    const e = try reopen(out);
    defer e.deinit();
    try tt.expectEqual(@as(usize, 3), (try e.pageList()).len);
    try tt.expectEqualStrings("Ana", e.resolve(e.trailer.get("Info").?).dict.get("Author").?.string);
    // A second update on the first, with an xref stream after the full
    // write with object streams.
    try edit.setInfo(e, "Author", "Bo");
    const out2 = try write(e, tt.allocator, .{ .incremental = true });
    defer tt.allocator.free(out2);
    const f = try reopen(out2);
    defer f.deinit();
    try tt.expectEqualStrings("Bo", f.resolve(f.trailer.get("Info").?).dict.get("Author").?.string);
    const full_os = try write(f, tt.allocator, .{ .object_streams = true });
    defer tt.allocator.free(full_os);
    const g = try reopen(full_os);
    defer g.deinit();
    try edit.setPageKey(g, 0, "Rotate", .{ .int = 180 });
    const out3 = try write(g, tt.allocator, .{ .incremental = true });
    defer tt.allocator.free(out3);
    try tt.expectEqualStrings(full_os, out3[0..full_os.len]);
    const h = try reopen(out3);
    defer h.deinit();
    try tt.expectEqual(@as(i64, 180), (try h.pageList())[0].rotate);
    try tt.expectEqualStrings("Bo", h.resolve(h.trailer.get("Info").?).dict.get("Author").?.string);
}

test "remove, move, and insert pages, and a copy from another document" {
    var arena = std.heap.ArenaAllocator.init(tt.allocator);
    defer arena.deinit();
    const bytes = try sample(arena.allocator());
    const d = try Document.open(tt.allocator, bytes, .{});
    defer d.deinit();
    const other = try Document.open(tt.allocator, bytes, .{});
    defer other.deinit();
    try edit.movePage(d, 0, 2);
    try edit.removePages(d, &.{1});
    // Pages: Two, One. Then page 1 of the other file (One) at the start.
    try edit.insertPages(d, 0, other, &.{0});
    const out = try write(d, tt.allocator, .{});
    defer tt.allocator.free(out);
    const e = try reopen(out);
    defer e.deinit();
    const pages = try e.pageList();
    try tt.expectEqual(@as(usize, 3), pages.len);
    try tt.expectEqualStrings("BT /F1 12 Tf 10 50 Td (One) Tj ET", try contentOf(e, 0));
    try tt.expectEqualStrings("BT /F1 12 Tf 10 50 Td (Two) Tj ET", try contentOf(e, 1));
    try tt.expectEqualStrings("BT /F1 12 Tf 10 50 Td (One) Tj ET", try contentOf(e, 2));
    // The inherited rotation of page 2 is on the page now.
    try tt.expectEqual(@as(i64, 90), pages[1].rotate);
    // The removed page 3 is gone, and the outline points at nothing.
    const item = e.resolve(e.resolve(e.catalog().?.get("Outlines").?).dict.get("First").?).dict;
    try tt.expectEqual(Object.null, item.get("Dest").?.array[0]);
    try tt.expect(std.mem.indexOf(u8, out, "[0 0 300 300]") == null);
    try tt.expectError(error.NoPage, edit.movePage(d, 0, 9));
    try tt.expectError(error.Path, edit.setPath(d, null, &.{ "Root", "Nope", "x" }, .null));
}

test "a repaired file has no incremental update" {
    const bytes = "%PDF-1.4\n1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj\n2 0 obj << /Type /Pages /Kids [] /Count 0 >> endobj\ntrailer << /Root 1 0 R >>\n";
    const d = try Document.open(tt.allocator, bytes, .{});
    defer d.deinit();
    try tt.expectError(error.Repaired, write(d, tt.allocator, .{ .incremental = true }));
    const out = try write(d, tt.allocator, .{});
    defer tt.allocator.free(out);
    const e = try reopen(out);
    defer e.deinit();
    try tt.expectEqual(@as(usize, 0), (try e.pageList()).len);
}
