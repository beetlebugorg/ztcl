//! The edits of a document of the reader: objects by path, the pages,
//! the document information, and the metadata. Each edit goes through
//! `Document.setObject` and `newObject`, so the file stays as it was
//! and `write.zig` writes the changes.
//!
//! The commands of the pages first make the page tree flat: one node of
//! `/Type /Pages` with each page as a kid, and on each page the
//! attributes that it got from its parents (`/Resources`, `/MediaBox`,
//! `/CropBox`, `/Rotate`). Then a list of the references of the pages is
//! the whole tree, and removing, moving, or adding a page is a change of
//! the list.
//!
//! A page from another document comes with a deep copy of each object
//! that it reaches, with new numbers. A reference to a page or a node of
//! the page tree that is not copied becomes `null`, so that the copy of
//! one page does not bring the whole tree of the other document, by the
//! `/Parent` of the page or the `/P` of an annotation.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const obj = @import("obj.zig");
const doc_mod = @import("doc.zig");

const Document = doc_mod.Document;
const Object = obj.Object;
const Dict = obj.Dict;
const Ref = obj.Ref;

pub const Error = error{ OutOfMemory, TooLarge, Damaged, Path, NoPage };

/// The most objects that the copy of pages makes.
const max_copy = 1 << 20;

/// The catalog, with `key` set to `v` (or none for null).
pub fn setCatalog(d: *Document, key: []const u8, v: Object) Error!void {
    const c = d.catalog() orelse return error.Damaged;
    const nd = try doc_mod.dictWith(d.arena(), c, key, v);
    const root = d.trailer.get("Root") orelse return error.Damaged;
    if (root == .ref) return d.setObject(root.ref.num, .{ .dict = nd });
    try d.setTrailer("Root", .{ .dict = nd });
}

/// An entry of the document information: `/Title` and the others. A
/// text of ASCII goes in as it is, and other text as UTF-16BE.
pub fn setInfo(d: *Document, key: []const u8, utf8: []const u8) Error!void {
    const a = d.arena();
    const v: Object = if (utf8.len == 0) .null else .{ .string = try textString(a, utf8) };
    const io = d.trailer.get("Info");
    const cur = if (io) |x| d.resolve(x) else Object.null;
    const old: Dict = if (cur == .dict) cur.dict else .{};
    const nd: Object = .{ .dict = try doc_mod.dictWith(a, old, key, v) };
    if (io) |x| if (x == .ref) return d.setObject(x.ref.num, nd);
    const r = try d.newObject(nd);
    try d.setTrailer("Info", .{ .ref = r });
}

/// A text string of PDF (7.9.2.2): the bytes of ASCII, else UTF-16BE
/// with its byte order mark.
pub fn textString(a: std.mem.Allocator, utf8: []const u8) ![]const u8 {
    var ascii = true;
    for (utf8) |c| if (c >= 0x80) {
        ascii = false;
    };
    if (ascii) return a.dupe(u8, utf8);
    var u: std.ArrayList(u8) = .empty;
    try u.appendSlice(a, "\xfe\xff");
    var view = std.unicode.Utf8View.init(utf8) catch std.unicode.Utf8View.initUnchecked("");
    var it = view.iterator();
    while (it.nextCodepoint()) |cp| {
        if (cp >= 0x10000) {
            const x = cp - 0x10000;
            for ([2]u21{ 0xd800 + (x >> 10), 0xdc00 + (x & 0x3ff) }) |unit| try u.appendSlice(a, &.{ @intCast(unit >> 8), @truncate(unit) });
        } else try u.appendSlice(a, &.{ @intCast(cp >> 8), @truncate(cp) });
    }
    return u.items;
}

/// The XMP metadata of the catalog, put in a new stream.
pub fn setMetadata(d: *Document, xmp: []const u8) Error!void {
    const sd: Dict = .{
        .keys = &.{ "Type", "Subtype" },
        .vals = &.{ .{ .name = "Metadata" }, .{ .name = "XML" } },
    };
    const r = try d.newObject(.{ .stream = .{ .dict = sd, .raw = try d.arena().dupe(u8, xmp) } });
    try setCatalog(d, "Metadata", .{ .ref = r });
}

// ---- Objects by path ----

/// A copy of `o` with the value at `keys` replaced by `v`: a key of a
/// dictionary or a stream, or an index of an array. A null value
/// removes the key of a dictionary. An index one past the end of an
/// array adds to it.
pub fn replaceIn(a: std.mem.Allocator, o: Object, keys: []const []const u8, v: Object) Error!Object {
    if (keys.len == 0) return v;
    const k = keys[0];
    switch (o) {
        .dict, .stream => {
            const dd = o.dictOf().?;
            const child = dd.get(k);
            if (child == null and keys.len > 1) return error.Path;
            const nv = if (keys.len == 1) v else try replaceIn(a, child.?, keys[1..], v);
            const nd = try doc_mod.dictWith(a, dd, k, nv);
            if (o == .stream) return .{ .stream = .{ .dict = nd, .raw = o.stream.raw } };
            return .{ .dict = nd };
        },
        .array => |arr| {
            const n = std.fmt.parseInt(usize, k, 10) catch return error.Path;
            if (n > arr.len or (n == arr.len and keys.len > 1)) return error.Path;
            var out = try a.alloc(Object, if (n == arr.len) arr.len + 1 else arr.len);
            @memcpy(out[0..arr.len], arr);
            out[n] = if (keys.len == 1) v else try replaceIn(a, arr[n], keys[1..], v);
            return .{ .array = out };
        },
        else => return error.Path,
    }
}

/// Sets the value at a path: `start` is the trailer for null, else an
/// object. The change goes on the last indirect object of the path, as
/// a new version of it.
pub fn setPath(d: *Document, start: ?Ref, keys: []const []const u8, v: Object) Error!void {
    const a = d.arena();
    // The last reference of the path, and the keys after it.
    var anchor: ?Ref = start;
    var from: usize = 0;
    var cur: Object = if (start) |r| d.load(r) orelse return error.Path else .{ .dict = d.trailer };
    for (keys[0..keys.len -| 1], 0..) |k, i| {
        const next: Object = switch (cur) {
            .dict, .stream => cur.dictOf().?.get(k) orelse return error.Path,
            .array => |arr| blk: {
                const n = std.fmt.parseInt(usize, k, 10) catch return error.Path;
                if (n >= arr.len) return error.Path;
                break :blk arr[n];
            },
            else => return error.Path,
        };
        if (next == .ref) {
            anchor = next.ref;
            from = i + 1;
            cur = d.load(next.ref) orelse return error.Path;
        } else cur = next;
    }
    if (anchor) |r| {
        const base = d.load(r) orelse return error.Path;
        return d.setObject(r.num, try replaceIn(a, base, keys[from..], v));
    }
    const nt = try replaceIn(a, .{ .dict = d.trailer }, keys, v);
    d.trailer = nt.dict;
}

// ---- Pages ----

/// Makes the page tree flat, and gives its node and the references of
/// its pages. A page with no reference gets one.
pub fn flatPages(d: *Document) Error!struct { root: Ref, pages: []Ref } {
    const a = d.arena();
    const list = d.pageList() catch return error.Damaged;
    const pv = (d.catalog() orelse return error.Damaged).get("Pages");
    const root: Ref = if (pv != null and pv.? == .ref) pv.?.ref else try d.newObject(.null);
    const refs = try a.alloc(Ref, list.len);
    for (list, refs) |p, *r| {
        var dd = p.dict;
        dd = try doc_mod.dictWith(a, dd, "Parent", .{ .ref = root });
        if (dd.get("Resources") == null) if (p.resources) |res| {
            dd = try doc_mod.dictWith(a, dd, "Resources", res);
        };
        if (dd.get("MediaBox") == null) dd = try doc_mod.dictWith(a, dd, "MediaBox", try boxObject(a, p.media_box));
        if (dd.get("CropBox") == null) if (p.crop_box) |cb| {
            dd = try doc_mod.dictWith(a, dd, "CropBox", try boxObject(a, cb));
        };
        if (dd.get("Rotate") == null and p.rotate != 0) dd = try doc_mod.dictWith(a, dd, "Rotate", .{ .int = p.rotate });
        r.* = p.ref orelse try d.newObject(.null);
        try d.setObject(r.num, .{ .dict = dd });
    }
    return .{ .root = root, .pages = refs };
}

fn boxObject(a: std.mem.Allocator, b: [4]f64) !Object {
    const arr = try a.alloc(Object, 4);
    for (b, arr) |x, *o| o.* = .{ .real = x };
    return .{ .array = arr };
}

/// Puts the pages of the flat tree `root`.
pub fn setPages(d: *Document, root: Ref, pages: []const Ref) Error!void {
    const a = d.arena();
    const kids = try a.alloc(Object, pages.len);
    for (pages, kids) |r, *k| k.* = .{ .ref = r };
    const node: Dict = .{
        .keys = &.{ "Type", "Kids", "Count" },
        .vals = try a.dupe(Object, &.{ .{ .name = "Pages" }, .{ .array = kids }, .{ .int = @intCast(pages.len) } }),
    };
    try d.setObject(root.num, .{ .dict = node });
    const c = d.catalog() orelse return error.Damaged;
    const pv = c.get("Pages");
    if (pv == null or pv.? != .ref or pv.?.ref.num != root.num) try setCatalog(d, "Pages", .{ .ref = root });
}

/// Removes the pages of `which`, numbers from 0.
pub fn removePages(d: *Document, which: []const usize) Error!void {
    const t = try flatPages(d);
    var keep: std.ArrayList(Ref) = .empty;
    for (t.pages, 0..) |r, i| {
        if (std.mem.indexOfScalar(usize, which, i) == null) try keep.append(d.arena(), r);
    }
    try setPages(d, t.root, keep.items);
}

/// Moves the page `from` to the place `to`, numbers from 0.
pub fn movePage(d: *Document, from: usize, to: usize) Error!void {
    const t = try flatPages(d);
    if (from >= t.pages.len or to >= t.pages.len) return error.NoPage;
    const r = t.pages[from];
    var list: std.ArrayList(Ref) = .empty;
    try list.appendSlice(d.arena(), t.pages);
    _ = list.orderedRemove(from);
    try list.insert(d.arena(), to, r);
    try setPages(d, t.root, list.items);
}

/// Sets an attribute of the page `index` (from 0), such as `/Rotate` or
/// `/CropBox`.
/// Adds an empty page of `width` by `height` points after the last one.
pub fn addPage(d: *Document, width: f64, height: f64) Error!Ref {
    const a = d.arena();
    const t = try flatPages(d);
    const n = try d.newObject(.null);
    const keys = try a.dupe([]const u8, &.{ "Type", "Parent", "MediaBox", "Resources" });
    const vals = try a.dupe(Object, &.{ .{ .name = "Page" }, .{ .ref = t.root }, try boxObject(a, .{ 0, 0, width, height }), .{ .dict = .{} } });
    try d.setObject(n.num, .{ .dict = .{ .keys = keys, .vals = vals } });
    const list = try a.alloc(Ref, t.pages.len + 1);
    @memcpy(list[0..t.pages.len], t.pages);
    list[t.pages.len] = n;
    try setPages(d, t.root, list);
    return n;
}

pub fn setPageKey(d: *Document, index: usize, key: []const u8, v: Object) Error!void {
    const t = try flatPages(d);
    if (index >= t.pages.len) return error.NoPage;
    const r = t.pages[index];
    const cur = d.load(r) orelse return error.Damaged;
    const dd = cur.dictOf() orelse return error.Damaged;
    try d.setObject(r.num, .{ .dict = try doc_mod.dictWith(d.arena(), dd, key, v) });
}

const Copy = struct {
    d: *Document,
    src: *Document,
    map: std.AutoHashMapUnmanaged(u32, Ref) = .empty,
    /// The objects to copy: a list and no recursion, so that a long
    /// chain of references, such as the `/Next` of an outline, does not
    /// go deep in the stack.
    todo: std.ArrayList([2]Ref) = .empty,
    count: usize = 0,

    fn drain(c: *Copy) Error!void {
        while (c.todo.pop()) |pair| {
            const o = c.src.load(pair[0]) orelse Object.null;
            try c.d.setObject(pair[1].num, try c.object(o, 0));
        }
    }

    /// The copy of an object of `src`, with its references to new
    /// objects of `d`.
    fn object(c: *Copy, o: Object, depth: usize) Error!Object {
        if (depth > 256) return .null;
        const a = c.d.arena();
        switch (o) {
            .ref => |r| return c.ref(r),
            .array => |arr| {
                const out = try a.alloc(Object, arr.len);
                for (arr, out) |x, *y| y.* = try c.object(x, depth + 1);
                return .{ .array = out };
            },
            .dict => |dd| return .{ .dict = try c.dict(dd, depth) },
            .stream => |s| return .{ .stream = .{ .dict = try c.dict(s.dict, depth), .raw = try a.dupe(u8, s.raw) } },
            .name => |n| return .{ .name = try a.dupe(u8, n) },
            .string => |s| return .{ .string = try a.dupe(u8, s) },
            else => return o,
        }
    }

    fn dict(c: *Copy, dd: Dict, depth: usize) Error!Dict {
        const a = c.d.arena();
        const keys = try a.alloc([]const u8, dd.keys.len);
        const vals = try a.alloc(Object, dd.vals.len);
        for (dd.keys, dd.vals, keys, vals) |k, v, *nk, *nv| {
            nk.* = try a.dupe(u8, k);
            nv.* = try c.object(v, depth + 1);
        }
        return .{ .keys = keys, .vals = vals };
    }

    fn ref(c: *Copy, r: Ref) Error!Object {
        if (c.map.get(r.num)) |n| return .{ .ref = n };
        const o = c.src.load(r) orelse return .null;
        // A page or a node of the tree that is not copied.
        if (o.dictOf()) |dd| if (dd.get("Type")) |ty| if (ty.isName("Page") or ty.isName("Pages")) return .null;
        c.count += 1;
        if (c.count > max_copy) return error.TooLarge;
        const n = try c.d.newObject(.null);
        try c.map.put(c.d.arena(), r.num, n);
        try c.todo.append(c.d.arena(), .{ r, n });
        return .{ .ref = n };
    }
};

/// Puts copies of the pages `which` (from 0) of `src` before the page
/// `at` of `d` (its count adds them at the end). `src` can be `d`.
pub fn insertPages(d: *Document, at: usize, src: *Document, which: []const usize) Error!void {
    const a = d.arena();
    const t = try flatPages(d);
    if (at > t.pages.len) return error.NoPage;
    const spages = src.pageList() catch return error.Damaged;
    var c: Copy = .{ .d = d, .src = src };
    var added: std.ArrayList(Ref) = .empty;
    // The numbers of the new pages first, so that the references
    // between the copied pages hold.
    for (which) |i| {
        if (i >= spages.len) return error.NoPage;
        const p = spages[i];
        const n = try d.newObject(.null);
        if (p.ref) |r| if (!c.map.contains(r.num)) try c.map.put(a, r.num, n);
        try added.append(a, n);
    }
    for (which, added.items) |i, n| {
        const p = spages[i];
        var dd = p.dict;
        dd = try doc_mod.dictWith(a, dd, "Parent", null);
        if (dd.get("Resources") == null) if (p.resources) |res| {
            dd = try doc_mod.dictWith(a, dd, "Resources", res);
        };
        if (dd.get("MediaBox") == null) dd = try doc_mod.dictWith(a, dd, "MediaBox", try boxObject(a, p.media_box));
        if (dd.get("CropBox") == null) if (p.crop_box) |cb| {
            dd = try doc_mod.dictWith(a, dd, "CropBox", try boxObject(a, cb));
        };
        if (dd.get("Rotate") == null and p.rotate != 0) dd = try doc_mod.dictWith(a, dd, "Rotate", .{ .int = p.rotate });
        var copied = try c.dict(dd, 0);
        copied = try doc_mod.dictWith(a, copied, "Parent", .{ .ref = t.root });
        try d.setObject(n.num, .{ .dict = copied });
    }
    try c.drain();
    var list: std.ArrayList(Ref) = .empty;
    try list.appendSlice(a, t.pages[0..at]);
    try list.appendSlice(a, added.items);
    try list.appendSlice(a, t.pages[at..]);
    try setPages(d, t.root, list.items);
}
