//! The subcommands of `ztcl::pdf` that read a PDF file (ticket P1 of
//! docs/dev/pdf.md): `open`, `status`, `get`, `stream`, `pageinfo`,
//! and `pages` and `info` of an open file. `typeset/cmd.zig` keeps the
//! handles and calls these. The reader itself is the module `pdf`
//! (`src/pdf/pdf.zig`), with no Tcl.
//!
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const pdf = @import("pdf");
const interp = @import("../interp.zig");
const value = @import("../value.zig");
const more = @import("../more.zig");
const regex = @import("../regex.zig");

const Interp = interp.Interp;
const Value = value.Value;
const Error = interp.Error;
const Document = pdf.Document;
const Object = pdf.Object;

/// The largest file that `open` reads.
pub const max_file = 1 << 31;

fn charge(it: *Interp, bytes: usize) Error!void {
    if (bytes >= 4096) try it.spendUnits(bytes / 4096);
}

fn list(it: *Interp, items: []const Value) Error!Value {
    return value.wrapList(it.alloc(), try it.alloc().dupe(Value, items));
}

fn openError(it: *Interp, e: pdf.doc.Error) Error {
    return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.NotPdf => it.failCode("ZTCL PDF FORMAT", "the data is not a PDF file: it has no %PDF- header", .{}),
        error.Damaged => it.failCode("ZTCL PDF DAMAGED", "the PDF file is damaged: it has no document catalog", .{}),
        error.TooLarge => it.failCode("ZTCL PDF SIZE", "a stream of the PDF file is larger than the limit", .{}),
        error.Encrypted => it.failCode("ZTCL PDF ENCRYPTED", "the PDF file is encrypted with a security handler that is not supported", .{}),
        error.Password => it.failCode("ZTCL PDF PASSWORD", "the password does not open the PDF file", .{}),
    };
}

/// `ztcl::pdf open bytes ?-password text?`: gives the document.
pub fn open(it: *Interp, gpa: std.mem.Allocator, argv: []const Value) Error!*Document {
    const usage = "ztcl::pdf open bytes ?-password text?";
    if (argv.len != 3 and argv.len != 5) return it.wrongArgs(usage);
    var password: []const u8 = "";
    if (argv.len == 5) {
        const o = try it.str(argv[3]);
        if (!std.mem.eql(u8, o, "-password")) return it.failWord("TCL LOOKUP INDEX option", o, "bad option \"{s}\": must be -password", .{o});
        password = try it.str(argv[4]);
    }
    const b = try more.bytesOf(it, argv[2]);
    if (b.len > max_file) return it.failCode("ZTCL PDF SIZE", "the data has more than 2 GiB", .{});
    try charge(it, b.len);
    return Document.open(gpa, b, .{ .password = password }) catch |e| return openError(it, e);
}

/// The security of an encrypted file for `status`.
fn security(it: *Interp, d: *Document) Error!Value {
    const a = it.alloc();
    if (!d.encrypted) return Value.empty;
    var items: std.ArrayList(Value) = .empty;
    try items.appendSlice(a, &.{ .{ .str = "handler" }, try nameValue(it, d.handler) });
    if (d.security) |s| {
        const method: []const u8 = switch (s.stm) {
            .none => "none",
            .rc4 => "rc4",
            .aesv2 => "aes128",
            .aesv3 => "aes256",
        };
        try items.appendSlice(a, &.{
            .{ .str = "revision" }, .{ .int = s.r },
            .{ .str = "method" },   .{ .str = method },
            .{ .str = "bits" },     .{ .int = if (s.stm == .aesv3) 256 else @intCast(s.key_len * 8) },
            .{ .str = "owner" },    .{ .int = @intFromBool(s.owner) },
            .{ .str = "locked" },   .{ .int = @intFromBool(s.locked) },
        });
    }
    return value.wrapList(a, items.items);
}

/// The permissions of a file: each one for a file with no encryption
/// or opened with the owner password.
fn permissions(it: *Interp, d: *Document) Error!Value {
    const a = it.alloc();
    const crypt = pdf.crypt;
    var items: std.ArrayList(Value) = .empty;
    for (std.enums.values(crypt.Permission)) |p| {
        const ok = if (d.security) |s| s.owner or crypt.allows(s.p, p) else !d.encrypted;
        if (ok) try items.append(a, .{ .str = @tagName(p) });
    }
    return value.wrapList(a, items.items);
}

/// `ztcl::pdf status doc`.
pub fn status(it: *Interp, d: *Document) Error!Value {
    const a = it.alloc();
    const pages = d.pageList() catch |e| return openError(it, e);
    const cat = d.catalog();
    var tagged = false;
    if (cat) |c| if (d.get(c, "MarkInfo")) |mi| if (mi == .dict) if (d.get(mi.dict, "Marked")) |m| {
        tagged = m == .boolean and m.boolean;
    };
    var warns: std.ArrayList(Value) = .empty;
    for (d.warnings.items) |w| try warns.append(a, .{ .str = try a.dupe(u8, w) });
    return list(it, &.{
        .{ .str = "version" },     .{ .str = try a.dupe(u8, &d.version) },
        .{ .str = "pages" },       .{ .int = @intCast(pages.len) },
        .{ .str = "objects" },     .{ .int = @intCast(d.objectCount()) },
        .{ .str = "encrypted" },   .{ .int = @intFromBool(d.encrypted) },
        .{ .str = "security" },    try security(it, d),
        .{ .str = "permissions" }, try permissions(it, d),
        .{ .str = "repaired" },    .{ .int = @intFromBool(d.repaired) },
        .{ .str = "tagged" },      .{ .int = @intFromBool(tagged) },
        .{ .str = "warnings" },    try value.wrapList(a, warns.items),
    });
}

/// `ztcl::pdf pages doc` of an open file.
pub fn pageCount(it: *Interp, d: *Document) Error!Value {
    const pages = d.pageList() catch |e| return openError(it, e);
    return .{ .int = @intCast(pages.len) };
}

// ---- Values ----

fn nameValue(it: *Interp, n: []const u8) Error!Value {
    return .{ .str = try pdf.text.bytesAsUtf8(it.alloc(), n) };
}

/// The typed form of an object: `{int 3}`, `{name Page}`, `{dict {...}}`.
fn typed(it: *Interp, o: Object) Error!Value {
    const a = it.alloc();
    return switch (o) {
        .null => list(it, &.{.{ .str = "null" }}),
        .boolean => |b| list(it, &.{ .{ .str = "bool" }, .{ .str = if (b) "true" else "false" } }),
        .int => |i| list(it, &.{ .{ .str = "int" }, .{ .int = i } }),
        .real => |r| list(it, &.{ .{ .str = "real" }, .{ .double = r } }),
        .name => |n| list(it, &.{ .{ .str = "name" }, try nameValue(it, n) }),
        .string => |s| list(it, &.{ .{ .str = "string" }, try more.bytesValue(it, s) }),
        .ref => |r| list(it, &.{ .{ .str = "ref" }, .{ .int = r.num }, .{ .int = r.gen } }),
        .array => |arr| blk: {
            const items = try a.alloc(Value, arr.len);
            for (arr, items) |x, *v| v.* = try typed(it, x);
            break :blk list(it, &.{ .{ .str = "array" }, try value.wrapList(a, items) });
        },
        .dict => |dd| list(it, &.{ .{ .str = "dict" }, try dictTyped(it, dd) }),
        .stream => |s| list(it, &.{ .{ .str = "stream" }, try dictTyped(it, s.dict) }),
    };
}

fn dictTyped(it: *Interp, dd: pdf.Dict) Error!Value {
    const a = it.alloc();
    const items = try a.alloc(Value, dd.keys.len * 2);
    for (dd.keys, dd.vals, 0..) |k, v, i| {
        items[2 * i] = try nameValue(it, k);
        items[2 * i + 1] = try typed(it, v);
    }
    return value.wrapList(a, items);
}

/// The plain form: numbers, names as words, text strings as text,
/// arrays as lists, dictionaries as dicts, and `N G R` for a reference.
fn plain(it: *Interp, o: Object) Error!Value {
    const a = it.alloc();
    return switch (o) {
        .null => Value.empty,
        .boolean => |b| .{ .int = @intFromBool(b) },
        .int => |i| .{ .int = i },
        .real => |r| .{ .double = r },
        .name => |n| nameValue(it, n),
        .string => |s| .{ .str = try pdf.text.decode(a, s) },
        .ref => |r| .{ .str = try std.fmt.allocPrint(a, "{d} {d} R", .{ r.num, r.gen }) },
        .array => |arr| blk: {
            const items = try a.alloc(Value, arr.len);
            for (arr, items) |x, *v| v.* = try plain(it, x);
            break :blk value.wrapList(a, items);
        },
        .dict => |dd| dictPlain(it, dd),
        .stream => |s| dictPlain(it, s.dict),
    };
}

fn dictPlain(it: *Interp, dd: pdf.Dict) Error!Value {
    const a = it.alloc();
    const items = try a.alloc(Value, dd.keys.len * 2);
    for (dd.keys, dd.vals, 0..) |k, v, i| {
        items[2 * i] = try nameValue(it, k);
        items[2 * i + 1] = try plain(it, v);
    }
    return value.wrapList(a, items);
}

// ---- Paths ----

/// The object at PATH: from the trailer, or from `N G R` when that is
/// the first element. Each step follows references.
fn walk(it: *Interp, d: *Document, path: Value) Error!Object {
    const elems = try it.list(path);
    var cur: Object = .{ .dict = d.trailer };
    var start: usize = 0;
    // A reference first: one element `N G R`, or three elements N, G,
    // and R, as `{*}` of a reference gives.
    if (elems.len > 0) {
        if (parseRef(try it.str(elems[0]))) |r| {
            cur = .{ .ref = r };
            start = 1;
        } else if (elems.len >= 3 and std.mem.eql(u8, try it.str(elems[2]), "R")) {
            const text = try std.fmt.allocPrint(it.alloc(), "{s} {s} R", .{ try it.str(elems[0]), try it.str(elems[1]) });
            if (parseRef(text)) |r| {
                cur = .{ .ref = r };
                start = 3;
            }
        }
    }
    for (elems[start..], start..) |e, i| {
        const r = d.resolve(cur);
        const key = try it.str(e);
        switch (r) {
            .dict, .stream => {
                const dd = r.dictOf().?;
                cur = dd.get(key) orelse return it.failCode("ZTCL PDF PATH", "the dictionary at {s} has no key \"{s}\"", .{ try pathText(it, elems[0..i]), key });
            },
            .array => |arr| {
                const n = std.fmt.parseInt(usize, key, 10) catch return it.failCode("ZTCL PDF PATH", "the array at {s} has no element \"{s}\"", .{ try pathText(it, elems[0..i]), key });
                if (n >= arr.len) return it.failCode("ZTCL PDF PATH", "the array at {s} has {d} elements: there is no element {d}", .{ try pathText(it, elems[0..i]), arr.len, n });
                cur = arr[n];
            },
            else => return it.failCode("ZTCL PDF PATH", "the object at {s} is not a dictionary or an array", .{try pathText(it, elems[0..i])}),
        }
    }
    return cur;
}

fn pathText(it: *Interp, elems: []const Value) Error![]const u8 {
    if (elems.len == 0) return "the trailer";
    var out: std.ArrayList(u8) = .empty;
    try out.append(it.alloc(), '{');
    for (elems, 0..) |e, i| {
        if (i > 0) try out.append(it.alloc(), ' ');
        try out.appendSlice(it.alloc(), try it.str(e));
    }
    try out.append(it.alloc(), '}');
    return out.items;
}

/// `N G R` as a reference.
fn parseRef(s: []const u8) ?pdf.Ref {
    var words = std.mem.tokenizeAny(u8, s, " \t\n");
    const n = words.next() orelse return null;
    const g = words.next() orelse return null;
    const r = words.next() orelse return null;
    if (words.next() != null or !std.mem.eql(u8, r, "R")) return null;
    return .{
        .num = std.fmt.parseInt(u32, n, 10) catch return null,
        .gen = std.fmt.parseInt(u16, g, 10) catch return null,
    };
}

fn boolOpt(it: *Interp, v: Value) Error!bool {
    return @import("../expr.zig").truthy(it, v);
}

/// `ztcl::pdf get doc path ?-plain bool? ?-resolve bool?`.
pub fn get(it: *Interp, d: *Document, argv: []const Value) Error!Value {
    const usage = "ztcl::pdf get doc path ?-plain bool? ?-resolve bool?";
    if (argv.len < 4 or argv.len % 2 != 0) return it.wrongArgs(usage);
    var plain_form = false;
    var resolve = false;
    var i: usize = 4;
    while (i < argv.len) : (i += 2) {
        const o = try it.str(argv[i]);
        if (std.mem.eql(u8, o, "-plain")) {
            plain_form = try boolOpt(it, argv[i + 1]);
        } else if (std.mem.eql(u8, o, "-resolve")) {
            resolve = try boolOpt(it, argv[i + 1]);
        } else return it.failWord("TCL LOOKUP INDEX option", o, "bad option \"{s}\": must be -plain or -resolve", .{o});
    }
    var o = try walk(it, d, argv[3]);
    if (resolve) o = d.resolve(o);
    return if (plain_form) plain(it, o) else typed(it, o);
}

/// `ztcl::pdf stream doc path ?-raw bool?`: the decoded data of the
/// stream at PATH. A stream in an image filter that the reader does not
/// decode gives the data of that filter: a JPEG file for DCTDecode.
pub fn stream(it: *Interp, d: *Document, argv: []const Value) Error!Value {
    const usage = "ztcl::pdf stream doc path ?-raw bool?";
    if (argv.len != 4 and argv.len != 6) return it.wrongArgs(usage);
    var raw = false;
    if (argv.len == 6) {
        const o = try it.str(argv[4]);
        if (!std.mem.eql(u8, o, "-raw")) return it.failWord("TCL LOOKUP INDEX option", o, "bad option \"{s}\": must be -raw", .{o});
        raw = try boolOpt(it, argv[5]);
    }
    const o = d.resolve(try walk(it, d, argv[3]));
    if (o != .stream) return it.failCode("ZTCL PDF TYPE", "the object at {s} is not a stream", .{try pathText(it, try it.list(argv[3]))});
    if (raw) {
        try charge(it, o.stream.raw.len);
        return more.bytesValue(it, try it.alloc().dupe(u8, o.stream.raw));
    }
    const r = d.streamDecode(o.stream) catch |e| return openError(it, e);
    try charge(it, r.data.len);
    return more.bytesValue(it, try it.alloc().dupe(u8, r.data));
}

fn boxValue(it: *Interp, b: [4]f64) Error!Value {
    return list(it, &.{ .{ .double = b[0] }, .{ .double = b[1] }, .{ .double = b[2] }, .{ .double = b[3] } });
}

fn clip(b: [4]f64, by: [4]f64) [4]f64 {
    const r: [4]f64 = .{ @max(b[0], by[0]), @max(b[1], by[1]), @min(b[2], by[2]), @min(b[3], by[3]) };
    // A box outside the media box: the media box.
    if (r[2] <= r[0] or r[3] <= r[1]) return by;
    return r;
}

/// `ztcl::pdf pageinfo doc n`, with N from 1.
pub fn pageinfo(it: *Interp, d: *Document, argv: []const Value) Error!Value {
    if (argv.len != 4) return it.wrongArgs("ztcl::pdf pageinfo doc page");
    const pages = d.pageList() catch |e| return openError(it, e);
    const n = try it.int(argv[3]);
    if (n < 1 or n > pages.len) return it.failCode("ZTCL PDF INDEX", "there is no page {d}: the document has {d} pages", .{ n, pages.len });
    const index: usize = @intCast(n - 1);
    const p = pages[index];
    const a = it.alloc();
    const media = p.media_box;
    const crop = clip(p.crop_box orelse media, media);
    const bleed = clip(d.box(p.dict, "BleedBox") orelse crop, crop);
    const trim = clip(d.box(p.dict, "TrimBox") orelse crop, crop);
    const art = clip(d.box(p.dict, "ArtBox") orelse crop, crop);
    const w = crop[2] - crop[0];
    const h = crop[3] - crop[1];
    const turned = p.rotate == 90 or p.rotate == 270;
    const label = pdf.labels.pageLabel(d, a, index) catch null;
    const ref: Value = if (p.ref) |r| .{ .str = try std.fmt.allocPrint(a, "{d} {d} R", .{ r.num, r.gen }) } else Value.empty;
    return list(it, &.{
        .{ .str = "size" },     try list(it, &.{ .{ .double = if (turned) h else w }, .{ .double = if (turned) w else h } }),
        .{ .str = "rotate" },   .{ .int = p.rotate },
        .{ .str = "mediabox" }, try boxValue(it, media),
        .{ .str = "cropbox" },  try boxValue(it, crop),
        .{ .str = "bleedbox" }, try boxValue(it, bleed),
        .{ .str = "trimbox" },  try boxValue(it, trim),
        .{ .str = "artbox" },   try boxValue(it, art),
        .{ .str = "label" },    if (label) |l| .{ .str = l } else .{ .str = try std.fmt.allocPrint(a, "{d}", .{n}) },
        .{ .str = "ref" },      ref,
    });
}

/// `ztcl::pdf info doc ?key?` of an open file: the document information
/// as text.
pub fn info(it: *Interp, d: *Document, argv: []const Value) Error!Value {
    if (argv.len != 3 and argv.len != 4) return it.wrongArgs("ztcl::pdf info doc ?key?");
    const a = it.alloc();
    const dict: pdf.Dict = blk: {
        const o = d.get(d.trailer, "Info") orelse break :blk .{};
        break :blk if (o == .dict) o.dict else .{};
    };
    if (argv.len == 4) {
        const key = try it.str(argv[3]);
        const v = d.get(dict, key) orelse return Value.empty;
        return plain(it, v);
    }
    var items: std.ArrayList(Value) = .empty;
    for (dict.keys) |k| {
        const v = d.get(dict, k) orelse continue;
        try items.append(a, try nameValue(it, k));
        try items.append(a, try plain(it, v));
    }
    return value.wrapList(a, items.items);
}

// ---- Text ----

/// The index from 0 of a page number from 1.
fn pageIndex(it: *Interp, d: *Document, v: Value) Error!usize {
    const pages = d.pageList() catch |e| return openError(it, e);
    const n = try it.int(v);
    if (n < 1 or n > pages.len) return it.failCode("ZTCL PDF INDEX", "there is no page {d}: the document has {d} pages", .{ n, pages.len });
    return @intCast(n - 1);
}

fn extractError(it: *Interp, e: pdf.extract.Error) Error {
    return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.TooLarge => it.failCode("ZTCL PDF SIZE", "the content of the page is larger than the limit", .{}),
    };
}

/// The text of a page, in `a`, with the fonts of `cache`.
fn pageOf(it: *Interp, d: *Document, a: std.mem.Allocator, index: usize, cache: *FontCache, annots: bool, box: ?[4]f64) Error!pdf.extract.Page {
    var pg = pdf.extract.pageWith(d, a, index, cache, annots) catch |e| return extractError(it, e);
    try charge(it, pg.chars.len * 64);
    if (box) |b| {
        var keep: std.ArrayList(pdf.extract.Char) = .empty;
        for (pg.chars) |ch| {
            const cx = (ch.box[0] + ch.box[2]) / 2;
            const cy = (ch.box[1] + ch.box[3]) / 2;
            if (cx >= b[0] and cx <= b[2] and cy >= b[1] and cy <= b[3]) try keep.append(a, ch);
        }
        pg = pdf.extract.layout(a, keep.items) catch |e| return extractError(it, e);
    }
    return pg;
}

const FontCache = std.AutoHashMapUnmanaged(u32, *pdf.fonts.Font);

fn colorValue(it: *Interp, c: [3]f32) Error!Value {
    var b: [7]u8 = undefined;
    const s = std.fmt.bufPrint(&b, "#{x:0>2}{x:0>2}{x:0>2}", .{ @as(u8, @intFromFloat(@round(c[0] * 255))), @as(u8, @intFromFloat(@round(c[1] * 255))), @as(u8, @intFromFloat(@round(c[2] * 255))) }) catch unreachable;
    return .{ .str = try it.alloc().dupe(u8, s) };
}

fn charsValue(it: *Interp, chars: []const pdf.extract.Char) Error!Value {
    var out: std.ArrayList(u8) = .empty;
    try pdf.extract.charsText(it.alloc(), &out, chars);
    return .{ .str = out.items };
}

/// The dictionary of a word or a char: its text, box, font, size, and
/// color, from the first char.
fn itemValue(it: *Interp, chars: []const pdf.extract.Char, box: [4]f64) Error!Value {
    const c0 = chars[0];
    return list(it, &.{
        .{ .str = "text" },  try charsValue(it, chars),
        .{ .str = "box" },   try boxValue(it, box),
        .{ .str = "font" },  .{ .str = try it.alloc().dupe(u8, c0.font) },
        .{ .str = "size" },  .{ .double = c0.size },
        .{ .str = "color" }, try colorValue(it, c0.color),
    });
}

fn parseBox(it: *Interp, v: Value) Error![4]f64 {
    const items = try it.list(v);
    const msg = "a box is a list of four numbers: x0 y0 x1 y1";
    if (items.len != 4) return it.failCode("ZTCL PDF BOX", msg, .{});
    var b: [4]f64 = undefined;
    for (items, &b) |x, *o| {
        const n = x.asNumber() orelse return it.failCode("ZTCL PDF BOX", msg, .{});
        o.* = switch (n) {
            .int => |k| @floatFromInt(k),
            .double => |f| f,
            else => return it.failCode("ZTCL PDF BOX", msg, .{}),
        };
        if (!std.math.isFinite(o.*)) return it.failCode("ZTCL PDF BOX", msg, .{});
    }
    return .{ @min(b[0], b[2]), @min(b[1], b[3]), @max(b[0], b[2]), @max(b[1], b[3]) };
}

/// `ztcl::pdf extract doc page ?-format text|words|chars|lines? ?-box
/// box? ?-annotations bool?`: the text of a page.
pub fn extract(it: *Interp, gpa: std.mem.Allocator, d: *Document, argv: []const Value) Error!Value {
    const usage = "ztcl::pdf extract doc page ?-format text|words|chars|lines? ?-box box? ?-annotations bool?";
    if (argv.len < 4 or argv.len % 2 != 0) return it.wrongArgs(usage);
    const index = try pageIndex(it, d, argv[3]);
    const Format = enum { text, words, chars, lines };
    var format: Format = .text;
    var box: ?[4]f64 = null;
    var annots = true;
    var i: usize = 4;
    while (i < argv.len) : (i += 2) {
        const o = try it.str(argv[i]);
        if (std.mem.eql(u8, o, "-format")) {
            const f = try it.str(argv[i + 1]);
            format = std.meta.stringToEnum(Format, f) orelse return it.failWord("TCL LOOKUP INDEX format", f, "bad format \"{s}\": must be text, words, chars, or lines", .{f});
        } else if (std.mem.eql(u8, o, "-box")) {
            box = try parseBox(it, argv[i + 1]);
        } else if (std.mem.eql(u8, o, "-annotations")) {
            annots = try boolOpt(it, argv[i + 1]);
        } else return it.failWord("TCL LOOKUP INDEX option", o, "bad option \"{s}\": must be -annotations, -box, or -format", .{o});
    }
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var cache: FontCache = .empty;
    const pg = try pageOf(it, d, a, index, &cache, annots, box);
    var items: std.ArrayList(Value) = .empty;
    switch (format) {
        .text => {
            const s = pdf.extract.pageText(a, pg, null) catch return error.OutOfMemory;
            return .{ .str = try it.alloc().dupe(u8, s) };
        },
        .chars => for (pg.chars) |ch| {
            if (ch.text.len == 0) continue;
            try items.append(it.alloc(), try itemValue(it, (&ch)[0..1], ch.box));
        },
        .words => for (pg.words) |w| try items.append(it.alloc(), try itemValue(it, pg.chars[w.first..w.end], w.box)),
        .lines => for (pg.lines) |l| {
            var out: std.ArrayList(u8) = .empty;
            for (pg.words[l.first..l.end], 0..) |w, k| {
                if (k > 0) try out.append(it.alloc(), ' ');
                try pdf.extract.charsText(it.alloc(), &out, pg.chars[w.first..w.end]);
            }
            try items.append(it.alloc(), try list(it, &.{
                .{ .str = "text" },  .{ .str = out.items },
                .{ .str = "box" },   try boxValue(it, l.box),
                .{ .str = "block" }, .{ .int = @intFromBool(l.block) },
            }));
        },
    }
    return value.wrapList(it.alloc(), items.items);
}

/// The boxes of the chars of a match: one for each line.
fn matchBoxes(it: *Interp, chars: []const pdf.extract.Char, idx: []const u32) Error!Value {
    var boxes: std.ArrayList(Value) = .empty;
    var cur: ?[4]f64 = null;
    var last: ?*const pdf.extract.Char = null;
    for (idx) |ci| {
        if (ci == std.math.maxInt(u32)) continue;
        const ch = &chars[ci];
        if (last) |l| if (l.dir != ch.dir or @abs(l.base - ch.base) > 0.5 * @max(l.size, ch.size)) {
            try boxes.append(it.alloc(), try boxValue(it, cur.?));
            cur = null;
        };
        if (cur) |*b| {
            b[0] = @min(b[0], ch.box[0]);
            b[1] = @min(b[1], ch.box[1]);
            b[2] = @max(b[2], ch.box[2]);
            b[3] = @max(b[3], ch.box[3]);
        } else cur = ch.box;
        last = ch;
    }
    if (cur) |b| try boxes.append(it.alloc(), try boxValue(it, b));
    return value.wrapList(it.alloc(), boxes.items);
}

/// `ztcl::pdf search doc pattern ?-pages list? ?-nocase bool? ?-regexp
/// bool? ?-limit n?`: the matches of a text or a pattern on the pages.
pub fn search(it: *Interp, gpa: std.mem.Allocator, d: *Document, argv: []const Value) Error!Value {
    const usage = "ztcl::pdf search doc pattern ?-pages list? ?-nocase bool? ?-regexp bool? ?-limit n?";
    if (argv.len < 4 or argv.len % 2 != 0) return it.wrongArgs(usage);
    const pat = try it.str(argv[3]);
    var nocase = false;
    var is_re = false;
    var limit: usize = std.math.maxInt(usize);
    var pages: std.ArrayList(usize) = .empty;
    var i: usize = 4;
    while (i < argv.len) : (i += 2) {
        const o = try it.str(argv[i]);
        if (std.mem.eql(u8, o, "-nocase")) {
            nocase = try boolOpt(it, argv[i + 1]);
        } else if (std.mem.eql(u8, o, "-regexp")) {
            is_re = try boolOpt(it, argv[i + 1]);
        } else if (std.mem.eql(u8, o, "-limit")) {
            const n = try it.int(argv[i + 1]);
            if (n < 0) return it.failCode("ZTCL PDF VALUE", "the limit is {d}: it must be 0 or more", .{n});
            limit = if (n == 0) std.math.maxInt(usize) else @intCast(n);
        } else if (std.mem.eql(u8, o, "-pages")) {
            pages.clearRetainingCapacity();
            for (try it.list(argv[i + 1])) |p| try pages.append(it.alloc(), try pageIndex(it, d, p));
        } else return it.failWord("TCL LOOKUP INDEX option", o, "bad option \"{s}\": must be -limit, -nocase, -pages, or -regexp", .{o});
    }
    if (pat.len == 0) return it.failCode("ZTCL PDF VALUE", "the pattern is empty", .{});
    if (pages.items.len == 0) {
        const all = d.pageList() catch |e| return openError(it, e);
        for (0..all.len) |p| try pages.append(it.alloc(), p);
    }
    const re = try regex.compile(it, pat, .{ .nocase = nocase, .syntax = if (is_re) .are else .literal });
    var out: std.ArrayList(Value) = .empty;
    pages: for (pages.items) |p| {
        // A page at a time: the fonts are read again for each page, and
        // the memory of a page goes when the next one starts.
        var page_arena = std.heap.ArenaAllocator.init(gpa);
        defer page_arena.deinit();
        const pa = page_arena.allocator();
        var cache: FontCache = .empty;
        const pg = try pageOf(it, d, pa, p, &cache, true, null);
        var map: std.ArrayList(u32) = .empty;
        const text = pdf.extract.pageText(pa, pg, &map) catch return error.OutOfMemory;
        // A line end is a space, so that a phrase matches over it.
        std.mem.replaceScalar(u8, text, '\n', ' ');
        try charge(it, text.len);
        var m = try regex.Matcher.init(it, re, text);
        var from: usize = 0;
        while (from <= text.len and try m.search(from)) {
            const lo = m.spans[0].?;
            const hi = m.spans[1].?;
            const b0 = m.caps[0].?;
            const b1 = m.caps[1].?;
            if (hi > lo) {
                try out.append(it.alloc(), try list(it, &.{
                    .{ .str = "page" },  .{ .int = @intCast(p + 1) },
                    .{ .str = "text" },  .{ .str = try it.alloc().dupe(u8, text[b0..b1]) },
                    .{ .str = "boxes" }, try matchBoxes(it, pg.chars, map.items[lo..hi]),
                }));
                if (out.items.len >= limit) break :pages;
            }
            // The next search starts after the match, or after one char
            // for an empty match.
            from = if (b1 > b0) b1 else b1 + (std.unicode.utf8ByteSequenceLength(text[b1]) catch 1) * @intFromBool(b1 < text.len) + @intFromBool(b1 >= text.len);
        }
    }
    return value.wrapList(it.alloc(), out.items);
}

// ---- Tests ----

fn outcome(it: *Interp, script: []const u8) ![]const u8 {
    try it.setVar("script", .{ .str = script });
    return it.str(try it.eval("if {[catch $script m o]} {set m \"$m | [dict get $o -errorcode]\"}; set m"));
}

fn testInterp(it: *Interp) !void {
    try it.init(std.testing.allocator);
    errdefer it.deinit();
    // A file that the writer makes: two pages, a rectangle, a link, the
    // information, and an outline.
    _ = try it.eval(
        \\package require ztcl::pdf
        \\set w [ztcl::pdf create]
        \\set p1 [ztcl::pdf page $w 300 200]
        \\set p2 [ztcl::pdf page $w]
        \\ztcl::pdf rect $w $p1 10 10 50 20 -fill {1 0 0}
        \\ztcl::pdf link $w $p1 10 10 60 30 -uri https://example.com/
        \\ztcl::pdf info $w Title "Café’s notes"
        \\ztcl::pdf outline $w Start 1 $p1 190
        \\set bytes [ztcl::pdf bytes $w]
        \\set d [ztcl::pdf open $bytes]
    );
}

const tt = std.testing;

test "ztcl::pdf open: a file of the writer reads back" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    try tt.expectEqualStrings("2", try it.str(try it.eval("ztcl::pdf pages $d")));
    try tt.expectEqualStrings("1.7 2 0 0", try it.str(try it.eval("set s [ztcl::pdf status $d]; list [dict get $s version] [dict get $s pages] [dict get $s encrypted] [dict get $s repaired]")));
    try tt.expectEqualStrings("300.0 200.0", try it.str(try it.eval("dict get [ztcl::pdf pageinfo $d 1] size")));
    try tt.expectEqualStrings("595.276 841.89", try it.str(try it.eval("lmap x [dict get [ztcl::pdf pageinfo $d 2] size] {format %g $x}")));
    try tt.expectEqualStrings("1", try it.str(try it.eval("dict get [ztcl::pdf pageinfo $d 1] label")));
    try tt.expectEqualStrings("name Catalog", try it.str(try it.eval("ztcl::pdf get $d {Root Type}")));
    try tt.expectEqualStrings("Catalog", try it.str(try it.eval("ztcl::pdf get $d {Root Type} -plain 1")));
    try tt.expectEqualStrings("Café’s notes", try it.str(try it.eval("ztcl::pdf info $d Title")));
    try tt.expectEqualStrings("Café’s notes", try it.str(try it.eval("dict get [ztcl::pdf info $d] Title")));
    // A reference, followed with -resolve and from its own path.
    try tt.expectEqualStrings("ref", try it.str(try it.eval("lindex [ztcl::pdf get $d {Root Pages}] 0")));
    try tt.expectEqualStrings("dict", try it.str(try it.eval("lindex [ztcl::pdf get $d {Root Pages} -resolve 1] 0")));
    try tt.expectEqualStrings("2", try it.str(try it.eval("set r [dict get [ztcl::pdf pageinfo $d 1] ref]; ztcl::pdf get $d [list {*}[ztcl::pdf get $d [list $r Parent] -plain 1] Count] -plain 1")));
    // The link and its URI.
    try tt.expectEqualStrings("https://example.com/", try it.str(try it.eval("ztcl::pdf get $d [list $r Annots 0 A URI] -plain 1")));
    // The content of page 1, decoded, has the rectangle.
    try tt.expectEqualStrings("1", try it.str(try it.eval("expr {[string first { re} [ztcl::pdf stream $d [list $r Contents]]] > 0}")));
    try tt.expectEqualStrings("1", try it.str(try it.eval("expr {[string length [ztcl::pdf stream $d [list $r Contents] -raw 1]] > 0}")));
}

test "ztcl::pdf open: the errors and their codes" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    try tt.expectEqualStrings("the data is not a PDF file: it has no %PDF- header | ZTCL PDF FORMAT", try outcome(&it, "ztcl::pdf open hello"));
    try tt.expectEqualStrings("the PDF file is damaged: it has no document catalog | ZTCL PDF DAMAGED", try outcome(&it, "ztcl::pdf open {%PDF-1.4 no objects}"));
    try tt.expectEqualStrings("there is no page 3: the document has 2 pages | ZTCL PDF INDEX", try outcome(&it, "ztcl::pdf pageinfo $d 3"));
    try tt.expectEqualStrings("the dictionary at {Root} has no key \"Nope\" | ZTCL PDF PATH", try outcome(&it, "ztcl::pdf get $d {Root Nope}"));
    try tt.expectEqualStrings("the array at {Root Pages Kids} has 2 elements: there is no element 5 | ZTCL PDF PATH", try outcome(&it, "ztcl::pdf get $d {Root Pages Kids 5}"));
    try tt.expectEqualStrings("the object at {Root Type} is not a dictionary or an array | ZTCL PDF PATH", try outcome(&it, "ztcl::pdf get $d {Root Type x}"));
    try tt.expectEqualStrings("the object at {Root} is not a stream | ZTCL PDF TYPE", try outcome(&it, "ztcl::pdf stream $d Root"));
    try tt.expectEqualStrings("the document \"pdf1\" was opened from a file and can not be changed yet | ZTCL PDF READONLY", try outcome(&it, "ztcl::pdf rect $d 0 0 0 1 1"));
    try tt.expectEqualStrings("the document \"pdf0\" was made by create and has no file to read yet | ZTCL PDF WRITEONLY", try outcome(&it, "ztcl::pdf status $w"));
    try tt.expectEqualStrings("bad option \"-x\": must be -plain or -resolve | TCL LOOKUP INDEX option -x", try outcome(&it, "ztcl::pdf get $d {} -x 1"));
    // A deleted document: its handle is never used again.
    _ = try it.eval("ztcl::pdf delete $d; set d2 [ztcl::pdf open $bytes]");
    try tt.expectEqualStrings("can not find document \"pdf1\" | ZTCL PDF HANDLE", try outcome(&it, "ztcl::pdf pages $d"));
    try tt.expectEqualStrings("pdf2", try it.str(try it.eval("set d2")));
}

test "ztcl::pdf open: a file cut at each length opens or gives an error" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    // Each cut ends with a document or an error, never a crash; the
    // cuts past the end of the last object open by the repair.
    _ = try it.eval(
        \\set ok 0
        \\for {set n 0} {$n < [string length $bytes]} {incr n 7} {
        \\    if {![catch {ztcl::pdf open [string range $bytes 0 $n]} x]} {
        \\        incr ok
        \\        catch {ztcl::pdf status $x}
        \\        catch {ztcl::pdf pageinfo $x 1}
        \\        ztcl::pdf delete $x
        \\    }
        \\}
    );
    try tt.expect((try it.int(try it.eval("set ok"))) > 0);
}

test "ztcl::pdf bytes -encrypt: a file opens with each password and has its permissions" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    // The keys need the entropy of the system.
    try tt.expectEqualStrings("an encrypted file needs the capability random for its keys | ZTCL PDF CAPABILITY", try outcome(&it, "ztcl::pdf bytes $w -encrypt aes256"));
    try it.allow(@backingInt(interp.Capability.random));
    for ([_][]const u8{ "aes256", "aes128" }) |m| {
        try it.setVar("m", .{ .str = m });
        _ = try it.eval("set e [ztcl::pdf bytes $w -encrypt $m -password u -ownerpassword o -permissions {print copy}]");
        try tt.expectEqualStrings("the password does not open the PDF file | ZTCL PDF PASSWORD", try outcome(&it, "ztcl::pdf open $e"));
        try tt.expectEqualStrings("the password does not open the PDF file | ZTCL PDF PASSWORD", try outcome(&it, "ztcl::pdf open $e -password x"));
        _ = try it.eval("set r [ztcl::pdf open $e -password u]; set s [ztcl::pdf status $r]");
        try tt.expectEqualStrings(if (std.mem.eql(u8, m, "aes256")) "6 aes256 256 0" else "4 aes128 128 0", try it.str(try it.eval("lmap k {revision method bits owner} {dict get [dict get $s security] $k}")));
        try tt.expectEqualStrings("print copy accessibility", try it.str(try it.eval("dict get $s permissions")));
        // The strings and the streams read as in the plain file.
        try tt.expectEqualStrings("Café’s notes", try it.str(try it.eval("ztcl::pdf info $r Title")));
        try tt.expectEqualStrings("1", try it.str(try it.eval("set pr [dict get [ztcl::pdf pageinfo $r 1] ref]; expr {[string first { re} [ztcl::pdf stream $r [list $pr Contents]]] > 0}")));
        try tt.expectEqualStrings("https://example.com/", try it.str(try it.eval("ztcl::pdf get $r [list $pr Annots 0 A URI] -plain 1")));
        // The owner password gives each permission.
        try tt.expectEqualStrings("1 8", try it.str(try it.eval("set s [ztcl::pdf status [ztcl::pdf open $e -password o]]; list [dict get [dict get $s security] owner] [llength [dict get $s permissions]]")));
    }
    // No password: anyone opens the file, and the random owner password
    // keeps the permissions.
    try tt.expectEqualStrings("0 print accessibility", try it.str(try it.eval("set s [ztcl::pdf status [ztcl::pdf open [ztcl::pdf bytes $w -permissions print]]]; list [dict get [dict get $s security] owner] {*}[dict get $s permissions]")));
    // Two files differ: each has its own keys.
    try tt.expectEqualStrings("0", try it.str(try it.eval("string equal [ztcl::pdf bytes $w -encrypt aes256] [ztcl::pdf bytes $w -encrypt aes256]")));
    // The plain file stays the same bytes.
    try tt.expectEqualStrings("1", try it.str(try it.eval("string equal [ztcl::pdf bytes $w] $bytes")));
    try tt.expectEqualStrings("bad method \"rc4\": must be aes256 or aes128 | TCL LOOKUP INDEX method rc4", try outcome(&it, "ztcl::pdf bytes $w -encrypt rc4"));
    try tt.expectEqualStrings("bad permission \"read\": must be print, print-high, modify, copy, annotate, fill, assemble, or accessibility | TCL LOOKUP INDEX permission read", try outcome(&it, "ztcl::pdf bytes $w -permissions {print read}"));
    try tt.expectEqualStrings("bad option \"-x\": must be -encrypt, -password, -ownerpassword, or -permissions | TCL LOOKUP INDEX option -x", try outcome(&it, "ztcl::pdf bytes $w -x 1"));
    try tt.expectEqualStrings("wrong # args: should be \"ztcl::pdf bytes doc ?-encrypt aes256|aes128? ?-password text? ?-ownerpassword text? ?-permissions list?\" | TCL WRONGARGS", try outcome(&it, "ztcl::pdf bytes $w -password"));
    try tt.expectEqualStrings("bad option \"-pw\": must be -password | TCL LOOKUP INDEX option -pw", try outcome(&it, "ztcl::pdf open $bytes -pw x"));
}

test "ztcl::pdf status: a file with no encryption" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    try tt.expectEqualStrings("0 {} 8", try it.str(try it.eval("set s [ztcl::pdf status $d]; list [dict get $s encrypted] [dict get $s security] [llength [dict get $s permissions]]")));
}

test "ztcl::pdf extract and search: the text of a page, its words, and the matches" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    // A file with no table: the repair finds its objects.
    _ = try it.eval(
        \\set c {BT /F1 12 Tf 1 0 0 rg 10 100 Td (Hello world) Tj 0 -14 Td (Hello again) Tj ET}
        \\set t [ztcl::pdf open "%PDF-1.4
        \\1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj
        \\2 0 obj << /Type /Pages /Kids \[3 0 R\] /Count 1 >> endobj
        \\3 0 obj << /Type /Page /Parent 2 0 R /MediaBox \[0 0 200 200\] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >> endobj
        \\4 0 obj << /Length [string length $c] >> stream
        \\$c
        \\endstream endobj
        \\5 0 obj << /Type /Font /Subtype /Type1 /BaseFont /Helvetica >> endobj
        \\trailer << /Root 1 0 R >>
        \\%%EOF"]
    );
    try tt.expectEqualStrings("Hello world\nHello again", try it.str(try it.eval("ztcl::pdf extract $t 1")));
    try tt.expectEqualStrings("Hello world Hello again", try it.str(try it.eval("lmap x [ztcl::pdf extract $t 1 -format words] {dict get $x text}")));
    try tt.expectEqualStrings("Helvetica 12.0 #ff0000", try it.str(try it.eval("set wd [lindex [ztcl::pdf extract $t 1 -format words] 0]; list [dict get $wd font] [dict get $wd size] [dict get $wd color]")));
    // "world" after "Hello " in Helvetica of 12 points: from 10 + 12 * 2.556 to 12 * 2.389 more.
    try tt.expectEqualStrings("40.67 69.34", try it.str(try it.eval("set b [dict get [lindex [ztcl::pdf extract $t 1 -format words] 1] box]; format {%.2f %.2f} [lindex $b 0] [lindex $b 2]")));
    try tt.expectEqualStrings("22", try it.str(try it.eval("llength [ztcl::pdf extract $t 1 -format chars]")));
    try tt.expectEqualStrings("{Hello again} 0", try it.str(try it.eval("set l [lindex [ztcl::pdf extract $t 1 -format lines] 1]; list [dict get $l text] [dict get $l block]")));
    try tt.expectEqualStrings("Hello again", try it.str(try it.eval("ztcl::pdf extract $t 1 -box {0 80 200 95}")));
    try tt.expectEqualStrings("{page 1 text Hello} {page 1 text Hello}", try it.str(try it.eval("lmap m [ztcl::pdf search $t hello -nocase 1] {dict remove $m boxes}")));
    try tt.expectEqualStrings("0", try it.str(try it.eval("llength [ztcl::pdf search $t hello]")));
    try tt.expectEqualStrings("{world Hello}", try it.str(try it.eval("lmap m [ztcl::pdf search $t {w\\w+\\s+H\\w+} -regexp 1] {dict get $m text}")));
    // A match over two lines has a box on each.
    try tt.expectEqualStrings("2", try it.str(try it.eval("llength [dict get [lindex [ztcl::pdf search $t {world Hello} -limit 1] 0] boxes]")));
    try tt.expectEqualStrings("1", try it.str(try it.eval("llength [ztcl::pdf search $t Hello -limit 1]")));
    try tt.expectEqualStrings("bad format \"html\": must be text, words, chars, or lines | TCL LOOKUP INDEX format html", try outcome(&it, "ztcl::pdf extract $t 1 -format html"));
    try tt.expectEqualStrings("there is no page 2: the document has 1 pages | ZTCL PDF INDEX", try outcome(&it, "ztcl::pdf search $t x -pages {1 2}"));
    try tt.expectEqualStrings("a box is a list of four numbers: x0 y0 x1 y1 | ZTCL PDF BOX", try outcome(&it, "ztcl::pdf extract $t 1 -box {0 0 1}"));
    try tt.expectEqualStrings("the pattern is empty | ZTCL PDF VALUE", try outcome(&it, "ztcl::pdf search $t {}"));
    try tt.expectEqualStrings("the document \"pdf0\" was made by create and has no file to read yet | ZTCL PDF WRITEONLY", try outcome(&it, "ztcl::pdf extract $w 1"));
    // The text of the writer's own file: it has none.
    try tt.expectEqualStrings("", try it.str(try it.eval("ztcl::pdf extract $d 1")));
}
