//! The subcommands of `ztcl::pdf` that read a PDF file (ticket P1 of
//! docs/dev/pdf.md): `open`, `status`, `get`, `stream`, `pageinfo`,
//! and `pages` and `info` of an open file. `typeset/cmd.zig` keeps the
//! handles and calls these. The reader itself is the module `pdf`
//! (`src/pdf/pdf.zig`), with no Tcl.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const pdf = @import("pdf");
const interp = @import("../interp/interp.zig");
const value = @import("../value.zig");
const more = @import("../more.zig");
const regex = @import("../regex.zig");
const limits = @import("../interp/limits.zig");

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
//
// Each string of a value is a copy in the memory of the interpreter. The
// bytes of a document go at `ztcl::pdf delete`, and a script can hold a
// value longer.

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
        .string => |s| list(it, &.{ .{ .str = "string" }, try more.bytesValue(it, try a.dupe(u8, s)) }),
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
    if (argv.len == 5) return setInfo(it, d, argv);
    if (argv.len != 3 and argv.len != 4) return it.wrongArgs("ztcl::pdf info doc ?key? ?value?");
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

// ---- Edits ----

/// The object of a typed value, as `get` gives it, in the arena of the
/// document.
fn fromTyped(it: *Interp, d: *Document, v: Value, depth: usize) Error!Object {
    const a = d.arena();
    const bad = "a PDF value is a typed list such as {{int 3}}, {{name Page}}, or {{dict {{Type {{name Page}}}}}}";
    if (depth > 64) return it.failCode("ZTCL PDF VALUE", "the value is nested more than 64 deep", .{});
    const items = try it.list(v);
    if (items.len == 0) return it.failCode("ZTCL PDF VALUE", bad, .{});
    const kind = try it.str(items[0]);
    const Kind = enum { null, bool, int, real, name, string, array, dict, ref, stream };
    const k = std.meta.stringToEnum(Kind, kind) orelse return it.failCode("ZTCL PDF VALUE", "unknown type \"{s}\": must be null, bool, int, real, name, string, array, dict, or ref", .{kind});
    const want: usize = switch (k) {
        .null => 1,
        .ref => 3,
        else => 2,
    };
    if (items.len != want) return it.failCode("ZTCL PDF VALUE", bad, .{});
    switch (k) {
        .null => return .null,
        .bool => return .{ .boolean = try boolOpt(it, items[1]) },
        .int => return .{ .int = try it.int(items[1]) },
        .real => {
            const n = items[1].asNumber() orelse return it.failCode("ZTCL PDF VALUE", "a real is a number, not \"{s}\"", .{try it.str(items[1])});
            const x: f64 = switch (n) {
                .int => |i| @floatFromInt(i),
                .double => |f| f,
                else => 0,
            };
            if (!std.math.isFinite(x)) return it.failCode("ZTCL PDF VALUE", "a real must be finite", .{});
            return .{ .real = x };
        },
        .name => return .{ .name = try a.dupe(u8, try it.str(items[1])) },
        .string => return .{ .string = try a.dupe(u8, try more.bytesOf(it, items[1])) },
        .ref => {
            const n = try it.int(items[1]);
            const g = try it.int(items[2]);
            if (n < 1 or n > pdf.doc.max_object or g < 0 or g > 65535) return it.failCode("ZTCL PDF VALUE", "no object has the number {d} {d}", .{ n, g });
            return .{ .ref = .{ .num = @intCast(n), .gen = @intCast(g) } };
        },
        .array => {
            const xs = try it.list(items[1]);
            const out = try a.alloc(Object, xs.len);
            for (xs, out) |x, *o| o.* = try fromTyped(it, d, x, depth + 1);
            return .{ .array = out };
        },
        .dict, .stream => {
            const xs = try it.list(items[1]);
            if (xs.len % 2 != 0) return it.failCode("ZTCL PDF VALUE", "a dict has keys and values in pairs", .{});
            const keys = try a.alloc([]const u8, xs.len / 2);
            const vals = try a.alloc(Object, xs.len / 2);
            for (keys, vals, 0..) |*key, *val, i| {
                key.* = try a.dupe(u8, try it.str(xs[2 * i]));
                val.* = try fromTyped(it, d, xs[2 * i + 1], depth + 1);
            }
            if (k == .stream) return .{ .stream = .{ .dict = .{ .keys = keys, .vals = vals }, .raw = "" } };
            return .{ .dict = .{ .keys = keys, .vals = vals } };
        },
    }
}

/// A value with `-data`: the bytes of a stream, with no filter.
fn withData(it: *Interp, d: *Document, o: Object, data: ?Value) Error!Object {
    const dv = data orelse {
        if (o == .stream) return it.failCode("ZTCL PDF VALUE", "a stream needs its data with -data", .{});
        return o;
    };
    const b = try more.bytesOf(it, dv);
    try charge(it, b.len);
    const dd: pdf.Dict = switch (o) {
        .stream => |s| s.dict,
        .dict => |x| x,
        else => return it.failCode("ZTCL PDF VALUE", "-data needs a value of the type stream or dict", .{}),
    };
    var nd = try pdf.doc.dictWith(d.arena(), dd, "Filter", null);
    nd = try pdf.doc.dictWith(d.arena(), nd, "DecodeParms", null);
    nd = try pdf.doc.dictWith(d.arena(), nd, "Length", null);
    return .{ .stream = .{ .dict = nd, .raw = try d.arena().dupe(u8, b) } };
}

pub fn editError(it: *Interp, e: pdf.edit.Error) Error {
    return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.TooLarge => it.failCode("ZTCL PDF SIZE", "the document has more objects than the limit", .{}),
        error.Damaged => it.failCode("ZTCL PDF DAMAGED", "the PDF file is damaged: it has no document catalog or page tree", .{}),
        error.Path => it.failCode("ZTCL PDF PATH", "the path names no value to change", .{}),
        error.NoPage => it.failCode("ZTCL PDF INDEX", "there is no such page", .{}),
    };
}

/// The options of a command: `-name value` pairs from `argv[from]`.
fn optValue(it: *Interp, argv: []const Value, from: usize, names: []const []const u8, out: []?Value, must: []const u8) Error!void {
    if ((argv.len - from) % 2 != 0) return it.failCode("TCL WRONGARGS", "an option has no value", .{});
    var i = from;
    while (i < argv.len) : (i += 2) {
        const o = try it.str(argv[i]);
        for (names, 0..) |n, k| {
            if (std.mem.eql(u8, o, n)) {
                out[k] = argv[i + 1];
                break;
            }
        } else return it.failWord("TCL LOOKUP INDEX option", o, "bad option \"{s}\": must be {s}", .{ o, must });
    }
}

/// The keys of a path, and its reference first or none for the trailer.
fn pathKeys(it: *Interp, path: Value) Error!struct { start: ?pdf.Ref, keys: []const []const u8 } {
    const elems = try it.list(path);
    var start: ?pdf.Ref = null;
    var from: usize = 0;
    if (elems.len > 0) {
        if (parseRef(try it.str(elems[0]))) |r| {
            start = r;
            from = 1;
        } else if (elems.len >= 3 and std.mem.eql(u8, try it.str(elems[2]), "R")) {
            const text = try std.fmt.allocPrint(it.alloc(), "{s} {s} R", .{ try it.str(elems[0]), try it.str(elems[1]) });
            if (parseRef(text)) |r| {
                start = r;
                from = 3;
            }
        }
    }
    const keys = try it.alloc().alloc([]const u8, elems.len - from);
    for (elems[from..], keys) |e, *k| k.* = try it.str(e);
    return .{ .start = start, .keys = keys };
}

/// `ztcl::pdf set doc path value ?-data bytes?`: changes a value of the
/// file. An empty path after a reference changes the whole object.
pub fn set(it: *Interp, d: *Document, argv: []const Value) Error!Value {
    if (argv.len != 5 and argv.len != 7) return it.wrongArgs("ztcl::pdf set doc path value ?-data bytes?");
    var opts: [1]?Value = .{null};
    try optValue(it, argv, 5, &.{"-data"}, &opts, "-data");
    const p = try pathKeys(it, argv[3]);
    if (p.start == null and p.keys.len == 0) return it.failCode("ZTCL PDF PATH", "the path names no value to change", .{});
    const v = try withData(it, d, try fromTyped(it, d, argv[4], 0), opts[0]);
    if (v == .stream and p.keys.len > 0) return it.failCode("ZTCL PDF VALUE", "a stream is an object of its own: make it with new and put its reference", .{});
    pdf.edit.setPath(d, p.start, p.keys, v) catch |e| return editError(it, e);
    return Value.empty;
}

/// `ztcl::pdf new doc value ?-data bytes?`: adds an object, and gives
/// its reference.
pub fn new(it: *Interp, d: *Document, argv: []const Value) Error!Value {
    if (argv.len != 4 and argv.len != 6) return it.wrongArgs("ztcl::pdf new doc value ?-data bytes?");
    var opts: [1]?Value = .{null};
    try optValue(it, argv, 4, &.{"-data"}, &opts, "-data");
    const v = try withData(it, d, try fromTyped(it, d, argv[3], 0), opts[0]);
    const r = d.newObject(v) catch |e| return editError(it, e);
    return .{ .str = try std.fmt.allocPrint(it.alloc(), "{d} 0 R", .{r.num}) };
}

/// `ztcl::pdf bytes doc ?-incremental bool? ?-objectstreams bool?
/// ?-compress bool?` of a file of `open`: the bytes of the document with
/// its changes.
pub fn save(it: *Interp, gpa: std.mem.Allocator, d: *Document, argv: []const Value) Error!Value {
    if (argv.len < 3 or argv.len % 2 != 1) return it.wrongArgs("ztcl::pdf bytes doc ?-incremental bool? ?-objectstreams bool? ?-compress bool?");
    var opts: [3]?Value = .{ null, null, null };
    try optValue(it, argv, 3, &.{ "-incremental", "-objectstreams", "-compress" }, &opts, "-compress, -incremental, or -objectstreams");
    var o: pdf.write.Options = .{};
    if (opts[0]) |v| o.incremental = try boolOpt(it, v);
    if (opts[1]) |v| o.object_streams = try boolOpt(it, v);
    if (opts[2]) |v| o.compress = try boolOpt(it, v);
    if (o.incremental and o.object_streams) return it.failCode("ZTCL PDF VALUE", "an incremental update keeps the form of the file: -objectstreams needs a full write", .{});
    try charge(it, d.bytes.len);
    const out = pdf.write.write(d, gpa, o) catch |e| return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.TooLarge => it.failCode("ZTCL PDF SIZE", "the document has more objects than the limit", .{}),
        error.Encrypted => it.failCode("ZTCL PDF ENCRYPTED", "the file is encrypted, and the reader has no key for its objects: it can not be written", .{}),
        error.Repaired => it.failCode("ZTCL PDF REPAIRED", "the reader repaired the file, so an update can not point to its table: write it with no -incremental", .{}),
    };
    defer gpa.free(out);
    try charge(it, out.len);
    return more.bytesValue(it, try it.alloc().dupe(u8, out));
}

/// A list of page numbers from 1, as indexes from 0.
fn pageList(it: *Interp, d: *Document, v: Value) Error![]usize {
    const items = try it.list(v);
    const out = try it.alloc().alloc(usize, items.len);
    for (items, out) |x, *o| o.* = try pageIndex(it, d, x);
    return out;
}

/// `ztcl::pdf remove doc pages`.
pub fn remove(it: *Interp, d: *Document, argv: []const Value) Error!Value {
    if (argv.len != 4) return it.wrongArgs("ztcl::pdf remove doc pages");
    const which = try pageList(it, d, argv[3]);
    pdf.edit.removePages(d, which) catch |e| return editError(it, e);
    return pageCount(it, d);
}

/// `ztcl::pdf move doc from to`, pages from 1.
pub fn move(it: *Interp, d: *Document, argv: []const Value) Error!Value {
    if (argv.len != 5) return it.wrongArgs("ztcl::pdf move doc from to");
    const from = try pageIndex(it, d, argv[3]);
    const to = try pageIndex(it, d, argv[4]);
    pdf.edit.movePage(d, from, to) catch |e| return editError(it, e);
    return Value.empty;
}

/// `ztcl::pdf insert doc at source ?pages?`: copies of pages of the
/// document `source` before the page `at`, or after the last page for
/// a number one past the count.
pub fn insert(it: *Interp, d: *Document, src: *Document, argv: []const Value) Error!Value {
    if (argv.len != 5 and argv.len != 6) return it.wrongArgs("ztcl::pdf insert doc at source ?pages?");
    const count = (d.pageList() catch |e| return openError(it, e)).len;
    const at = try it.int(argv[3]);
    if (at < 1 or at > count + 1) return it.failCode("ZTCL PDF INDEX", "there is no page {d} to insert before: the document has {d} pages", .{ at, count });
    const which: []usize = if (argv.len == 6) try pageList(it, src, argv[5]) else blk: {
        const n = (src.pageList() catch |e| return openError(it, e)).len;
        const all = try it.alloc().alloc(usize, n);
        for (all, 0..) |*x, i| x.* = i;
        break :blk all;
    };
    const src_pages = (src.pageList() catch |e| return openError(it, e)).len;
    try charge(it, src.bytes.len / 16 * which.len / @max(1, src_pages));
    pdf.edit.insertPages(d, @intCast(at - 1), src, which) catch |e| return editError(it, e);
    return pageCount(it, d);
}

/// `ztcl::pdf pageset doc page ?-rotate n? ?-mediabox box? ?-cropbox
/// box? ?-trimbox box? ?-bleedbox box? ?-artbox box?`.
pub fn pageset(it: *Interp, d: *Document, argv: []const Value) Error!Value {
    if (argv.len < 6 or argv.len % 2 != 0) return it.wrongArgs("ztcl::pdf pageset doc page option value ?option value ...?");
    const index = try pageIndex(it, d, argv[3]);
    const names = [_][]const u8{ "-rotate", "-mediabox", "-cropbox", "-trimbox", "-bleedbox", "-artbox" };
    const keys = [_][]const u8{ "Rotate", "MediaBox", "CropBox", "TrimBox", "BleedBox", "ArtBox" };
    var opts: [names.len]?Value = @splat(null);
    try optValue(it, argv, 4, &names, &opts, "-artbox, -bleedbox, -cropbox, -mediabox, -rotate, or -trimbox");
    // Check each value before the first change.
    var vals: [names.len]?Object = @splat(null);
    for (opts, &vals, 0..) |ov, *o, k| {
        const v = ov orelse continue;
        if (k == 0) {
            const r = try it.int(v);
            if (@mod(r, 90) != 0) return it.failCode("ZTCL PDF VALUE", "the rotation must be a multiple of 90, not {d}", .{r});
            o.* = .{ .int = @mod(r, 360) };
        } else {
            const b = try parseBox(it, v);
            if (b[2] - b[0] < 1 or b[3] - b[1] < 1) return it.failCode("ZTCL PDF BOX", "a box must be at least 1 point wide and high", .{});
            const arr = try d.arena().alloc(Object, 4);
            for (b, arr) |x, *y| y.* = .{ .real = x };
            o.* = .{ .array = arr };
        }
    }
    for (vals, keys) |ov, key| if (ov) |o| {
        pdf.edit.setPageKey(d, index, key, o) catch |e| return editError(it, e);
    };
    return Value.empty;
}

/// `ztcl::pdf metadata doc ?xmp?`: the XMP packet of the catalog, or a
/// new one.
pub fn metadata(it: *Interp, d: *Document, argv: []const Value) Error!Value {
    if (argv.len != 3 and argv.len != 4) return it.wrongArgs("ztcl::pdf metadata doc ?xmp?");
    if (argv.len == 4) {
        const x = try it.str(argv[3]);
        try charge(it, x.len);
        pdf.edit.setMetadata(d, x) catch |e| return editError(it, e);
        return Value.empty;
    }
    const c = d.catalog() orelse return Value.empty;
    const m = d.resolve(c.get("Metadata") orelse return Value.empty);
    if (m != .stream) return Value.empty;
    const data = d.streamData(m.stream) catch |e| return openError(it, e);
    try charge(it, data.len);
    return .{ .str = try pdf.text.bytesAsUtf8(it.alloc(), data) };
}

/// `ztcl::pdf info doc key value` of a file of `open`: sets an entry of
/// the document information, or removes it for an empty value.
pub fn setInfo(it: *Interp, d: *Document, argv: []const Value) Error!Value {
    const key = try it.str(argv[3]);
    if (key.len == 0 or key.len > 127) return it.failCode("ZTCL PDF VALUE", "a key of the information is a name of 1 to 127 bytes", .{});
    pdf.edit.setInfo(d, key, try it.str(argv[4])) catch |e| return editError(it, e);
    return Value.empty;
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

/// A number with at most 3 decimals and no trailing zeros.
fn putNum(a: std.mem.Allocator, out: *std.ArrayList(u8), v: f64) Error!void {
    var buf: [64]u8 = undefined;
    var t: []const u8 = std.fmt.bufPrint(&buf, "{d:.3}", .{v}) catch "0";
    if (std.mem.indexOfScalar(u8, t, '.') != null) {
        t = std.mem.trimEnd(u8, t, "0");
        t = std.mem.trimEnd(u8, t, ".");
    }
    if (std.mem.eql(u8, t, "-0")) t = "0";
    try out.appendSlice(a, t);
}

/// A path of the display list as SVG path data.
fn pathValue(it: *Interp, segs: []const pdf.display.Seg) Error!Value {
    const a = it.alloc();
    var out: std.ArrayList(u8) = .empty;
    for (segs) |sg| {
        if (out.items.len > 0) try out.append(a, ' ');
        const pts: []const f64 = switch (sg) {
            .move => |p| blk: {
                try out.appendSlice(a, "M");
                break :blk &p;
            },
            .line => |p| blk: {
                try out.appendSlice(a, "L");
                break :blk &p;
            },
            .curve => |p| blk: {
                try out.appendSlice(a, "C");
                break :blk &p;
            },
            .close => blk: {
                try out.appendSlice(a, "Z");
                break :blk &.{};
            },
        };
        for (pts) |v| {
            try out.append(a, ' ');
            try putNum(a, &out, v);
        }
    }
    return .{ .str = out.items };
}

fn matrixValue(it: *Interp, m: [6]f64) Error!Value {
    var v: [6]Value = undefined;
    for (m, &v) |x, *o| {
        var out: std.ArrayList(u8) = .empty;
        try putNum(it.alloc(), &out, x);
        o.* = .{ .str = out.items };
    }
    return list(it, &v);
}

/// Numbers as a string of a Tcl list.
fn numsValue(it: *Interp, xs: []const f64) Error!Value {
    var out: std.ArrayList(u8) = .empty;
    for (xs, 0..) |x, i| {
        if (i > 0) try out.append(it.alloc(), ' ');
        try putNum(it.alloc(), &out, x);
    }
    return .{ .str = out.items };
}

fn hexColor(a: std.mem.Allocator, out: *std.ArrayList(u8), c: [3]f32) Error!void {
    try out.print(a, "#{x:0>2}{x:0>2}{x:0>2}", .{ @as(u8, @intFromFloat(@round(std.math.clamp(c[0], 0, 1) * 255))), @as(u8, @intFromFloat(@round(std.math.clamp(c[1], 0, 1) * 255))), @as(u8, @intFromFloat(@round(std.math.clamp(c[2], 0, 1) * 255))) });
}

/// The keys of a shading item.
fn shadingKeys(it: *Interp, kv: *std.ArrayList(Value), sh: pdf.display.shading.Shading) Error!void {
    const A = it.alloc();
    try kv.appendSlice(A, &.{
        .{ .str = "type" },   .{ .str = "shading" },
        .{ .str = "kind" },   .{ .str = @tagName(sh.kind) },
        .{ .str = "matrix" }, try matrixValue(it, sh.matrix),
    });
    switch (sh.kind) {
        .axial, .radial => {
            var stops: std.ArrayList(u8) = .empty;
            for (sh.stops, 0..) |st, i| {
                if (i > 0) try stops.append(A, ' ');
                try putNum(A, &stops, st.t);
                try stops.append(A, ' ');
                try hexColor(A, &stops, st.rgb);
            }
            try kv.appendSlice(A, &.{
                .{ .str = "coords" }, try numsValue(it, sh.coords[0..if (sh.kind == .axial) 4 else 6]),
                .{ .str = "extend" }, try numsValue(it, &.{ @floatFromInt(@intFromBool(sh.extend[0])), @floatFromInt(@intFromBool(sh.extend[1])) }),
                .{ .str = "stops" },  .{ .str = stops.items },
            });
        },
        .function => {
            var cols: std.ArrayList(u8) = .empty;
            for (sh.grid, 0..) |g, i| {
                if (i > 0) try cols.append(A, ' ');
                try hexColor(A, &cols, g);
            }
            try kv.appendSlice(A, &.{
                .{ .str = "domain" }, try numsValue(it, &sh.domain),
                .{ .str = "grid" },   .{ .str = cols.items },
            });
        },
        .triangles => {
            var out: std.ArrayList(Value) = .empty;
            for (sh.triangles) |t| {
                var b: std.ArrayList(u8) = .empty;
                for (t.p, 0..) |p, i| {
                    if (i > 0) try b.append(A, ' ');
                    try putNum(A, &b, p[0]);
                    try b.append(A, ' ');
                    try putNum(A, &b, p[1]);
                }
                for (t.c) |c| {
                    try b.append(A, ' ');
                    try hexColor(A, &b, c);
                }
                try out.append(A, .{ .str = b.items });
            }
            try kv.appendSlice(A, &.{ .{ .str = "triangles" }, try value.wrapList(A, out.items) });
        },
        .patches => {
            var out: std.ArrayList(Value) = .empty;
            for (sh.patches) |pt| {
                var b: std.ArrayList(u8) = .empty;
                for (pt.p, 0..) |p, i| {
                    if (i > 0) try b.append(A, ' ');
                    try putNum(A, &b, p[0]);
                    try b.append(A, ' ');
                    try putNum(A, &b, p[1]);
                }
                for (pt.c) |c| {
                    try b.append(A, ' ');
                    try hexColor(A, &b, c);
                }
                try out.append(A, .{ .str = b.items });
            }
            try kv.appendSlice(A, &.{ .{ .str = "patches" }, try value.wrapList(A, out.items) });
        },
    }
    var bg: std.ArrayList(u8) = .empty;
    if (sh.background) |c| try hexColor(A, &bg, c);
    try kv.appendSlice(A, &.{ .{ .str = "background" }, .{ .str = bg.items } });
}

fn refValue(it: *Interp, r: ?pdf.Ref) Error!Value {
    const x = r orelse return Value.empty;
    return .{ .str = try std.fmt.allocPrint(it.alloc(), "{d} {d} R", .{ x.num, x.gen }) };
}

/// `ztcl::pdf display doc page ?-annotations bool?`: the display list of
/// a page.
pub fn display(it: *Interp, gpa: std.mem.Allocator, d: *Document, argv: []const Value) Error!Value {
    const usage = "ztcl::pdf display doc page ?-annotations bool?";
    if (argv.len != 4 and argv.len != 6) return it.wrongArgs(usage);
    const index = try pageIndex(it, d, argv[3]);
    var annots = true;
    if (argv.len == 6) {
        const o = try it.str(argv[4]);
        if (!std.mem.eql(u8, o, "-annotations")) return it.failWord("TCL LOOKUP INDEX option", o, "bad option \"{s}\": must be -annotations", .{o});
        annots = try boolOpt(it, argv[5]);
    }
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    var cache: FontCache = .empty;
    // The work of the outline programs is one unit for 64 operators, and
    // the page ends when it needs more than the units that are left.
    var meter: pdf.display.Meter = .{ .left = (it.compute_limit +| it.lim_hold) *| 64 };
    const dl = pdf.display.pageMetered(d, arena.allocator(), index, &cache, annots, &meter) catch |e| return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.Limit => {
            try it.spendUnits(meter.used / 64 + 1);
            return limits.limitFail(it);
        },
        error.TooLarge => it.failCode("ZTCL PDF SIZE", "the content of the page is larger than the limit", .{}),
    };
    try charge(it, (dl.items.len + dl.clips.len + dl.groups.len) * 256);
    try it.spendUnits(meter.used / 64);
    const rule = struct {
        fn of(eo: bool) Value {
            return .{ .str = if (eo) "evenodd" else "nonzero" };
        }
    }.of;
    var items: std.ArrayList(Value) = .empty;
    for (dl.items) |item| {
        var kv: std.ArrayList(Value) = .empty;
        const A = it.alloc();
        switch (item.kind) {
            .fill => |f| try kv.appendSlice(A, &.{ .{ .str = "type" }, .{ .str = "fill" }, .{ .str = "path" }, try pathValue(it, f.path), .{ .str = "rule" }, rule(f.evenodd) }),
            .stroke => |st| {
                var dash: std.ArrayList(Value) = .empty;
                for (st.style.dash) |x| try dash.append(A, .{ .double = x });
                try kv.appendSlice(A, &.{
                    .{ .str = "type" },  .{ .str = "stroke" },
                    .{ .str = "path" },  try pathValue(it, st.path),
                    .{ .str = "width" }, .{ .double = st.style.width },
                    .{ .str = "cap" },   .{ .str = @tagName(st.style.cap) },
                    .{ .str = "join" },  .{ .str = @tagName(st.style.join) },
                    .{ .str = "miter" }, .{ .double = st.style.miter },
                    .{ .str = "dash" },  try value.wrapList(A, dash.items),
                    .{ .str = "phase" }, .{ .double = st.style.phase },
                });
            },
            .image => |im| try kv.appendSlice(A, &.{
                .{ .str = "type" },   .{ .str = "image" },
                .{ .str = "matrix" }, try matrixValue(it, im.matrix),
                .{ .str = "width" },  .{ .int = im.width },
                .{ .str = "height" }, .{ .int = im.height },
                .{ .str = "object" }, try refValue(it, im.ref),
                .{ .str = "mask" },   .{ .int = @intFromBool(im.mask) },
            }),
            .shading => |sh| try shadingKeys(it, &kv, sh),
            .pattern => |g| try kv.appendSlice(A, &.{ .{ .str = "type" }, .{ .str = "pattern" }, .{ .str = "cell" }, .{ .int = g } }),
            .glyph => |g| try kv.appendSlice(A, &.{
                .{ .str = "type" },   .{ .str = "glyph" },
                .{ .str = "font" },   .{ .str = try A.dupe(u8, g.font) },
                .{ .str = "object" }, try refValue(it, g.font_ref),
                .{ .str = "code" },   .{ .int = g.code },
                .{ .str = "text" },   .{ .str = try A.dupe(u8, g.text) },
                .{ .str = "matrix" }, try matrixValue(it, g.matrix),
                .{ .str = "mode" },   .{ .int = g.mode },
                .{ .str = "path" },   try pathValue(it, g.path),
            }),
        }
        try kv.appendSlice(A, &.{
            .{ .str = "color" }, try colorValue(it, item.paint.rgb),
            .{ .str = "alpha" }, .{ .double = std.math.round(@as(f64, item.paint.alpha) * 1000) / 1000 },
            .{ .str = "blend" }, .{ .str = pdf.display.blend_modes[item.paint.blend] },
            .{ .str = "clip" },  .{ .int = item.clip },
            .{ .str = "group" }, .{ .int = item.group },
            .{ .str = "smask" }, .{ .int = item.smask },
        });
        try items.append(A, try value.wrapList(A, kv.items));
    }
    var clips: std.ArrayList(Value) = .empty;
    for (dl.clips) |cl| try clips.append(it.alloc(), try list(it, &.{
        .{ .str = "parent" }, .{ .int = cl.parent },
        .{ .str = "path" },   try pathValue(it, cl.path),
        .{ .str = "rule" },   rule(cl.evenodd),
    }));
    var groups: std.ArrayList(Value) = .empty;
    for (dl.groups) |g| {
        const A = it.alloc();
        var kv: std.ArrayList(Value) = .empty;
        try kv.appendSlice(A, &.{ .{ .str = "kind" }, .{ .str = @tagName(g.kind) }, .{ .str = "parent" }, .{ .int = g.parent } });
        switch (g.kind) {
            .transparency => try kv.appendSlice(A, &.{
                .{ .str = "isolated" }, .{ .int = @intFromBool(g.isolated) },
                .{ .str = "knockout" }, .{ .int = @intFromBool(g.knockout) },
                .{ .str = "alpha" },    .{ .double = std.math.round(@as(f64, g.alpha) * 1000) / 1000 },
                .{ .str = "blend" },    .{ .str = pdf.display.blend_modes[g.blend] },
                .{ .str = "smask" },    .{ .int = g.smask },
            }),
            .luminosity => try kv.appendSlice(A, &.{ .{ .str = "backdrop" }, try colorValue(it, g.backdrop) }),
            .alpha => {},
            .tiling => {
                var bb: std.ArrayList(Value) = .empty;
                for (g.bbox) |x| try bb.append(A, .{ .double = x });
                try kv.appendSlice(A, &.{
                    .{ .str = "matrix" }, try matrixValue(it, g.matrix),
                    .{ .str = "bbox" },   try value.wrapList(A, bb.items),
                    .{ .str = "xstep" },  .{ .double = g.xstep },
                    .{ .str = "ystep" },  .{ .double = g.ystep },
                });
            },
        }
        try groups.append(A, try value.wrapList(A, kv.items));
    }
    return list(it, &.{ .{ .str = "items" }, try value.wrapList(it.alloc(), items.items), .{ .str = "clips" }, try value.wrapList(it.alloc(), clips.items), .{ .str = "groups" }, try value.wrapList(it.alloc(), groups.items) });
}

/// The boxes of the chars of a match: one for each line.
// ---- Annotations ----

/// The numbers of a list, each finite.
fn floats(it: *Interp, v: Value, what: []const u8) Error![]f64 {
    const items = try it.list(v);
    const out = try it.alloc().alloc(f64, items.len);
    for (items, out) |x, *o| {
        const n = x.asNumber() orelse return it.failCode("ZTCL PDF VALUE", "{s} is a list of numbers", .{what});
        o.* = switch (n) {
            .int => |k| @floatFromInt(k),
            .double => |f| f,
            else => return it.failCode("ZTCL PDF VALUE", "{s} is a list of numbers", .{what}),
        };
        if (!std.math.isFinite(o.*)) return it.failCode("ZTCL PDF VALUE", "{s} is a list of numbers", .{what});
    }
    return out;
}

fn annotError(it: *Interp, e: pdf.annot.Error) Error {
    return switch (e) {
        error.NoAnnot => it.failCode("ZTCL PDF INDEX", "there is no such annotation on the page", .{}),
        error.NoRect => it.failCode("ZTCL PDF VALUE", "the annotation needs -rect, or points to make it from", .{}),
        error.OutOfMemory, error.TooLarge, error.Damaged, error.Path, error.NoPage => |x| editError(it, x),
    };
}

const annot_opts = [_][]const u8{ "-rect", "-contents", "-author", "-color", "-interior", "-width", "-opacity", "-quads", "-line", "-vertices", "-ink", "-uri", "-page", "-icon", "-open", "-size" };
const annot_must = "-author, -color, -contents, -icon, -ink, -interior, -line, -open, -opacity, -page, -quads, -rect, -size, -uri, -vertices, or -width";

/// The keys of the options of `annotate` and `annotset`, checked before
/// any change.
fn annotSpec(it: *Interp, d: *Document, argv: []const Value, from: usize) Error!pdf.annot.Spec {
    var opts: [annot_opts.len]?Value = @splat(null);
    try optValue(it, argv, from, &annot_opts, &opts, annot_must);
    var s: pdf.annot.Spec = .{};
    if (opts[0]) |v| s.rect = try parseBox(it, v);
    if (opts[1]) |v| s.contents = try it.str(v);
    if (opts[2]) |v| s.author = try it.str(v);
    for ([_]usize{ 3, 4 }) |k| if (opts[k]) |v| {
        const c = try floats(it, v, "a color");
        if (c.len != 0 and c.len != 3) return it.failCode("ZTCL PDF VALUE", "a color is a list of 3 numbers from 0 to 1, or empty for none", .{});
        for (c) |x| if (x < 0 or x > 1) return it.failCode("ZTCL PDF VALUE", "a color is a list of 3 numbers from 0 to 1, or empty for none", .{});
        if (k == 3) s.color = c else s.interior = c;
    };
    if (opts[5]) |v| {
        const w = try floats(it, v, "the width");
        if (w.len != 1 or w[0] < 0 or w[0] > 1000) return it.failCode("ZTCL PDF VALUE", "the width is a number from 0 to 1000", .{});
        s.width = w[0];
    }
    if (opts[6]) |v| {
        const o = try floats(it, v, "the opacity");
        if (o.len != 1 or o[0] < 0 or o[0] > 1) return it.failCode("ZTCL PDF VALUE", "the opacity is a number from 0 to 1", .{});
        s.opacity = o[0];
    }
    if (opts[7]) |v| {
        const q = try floats(it, v, "the quadrilaterals");
        if (q.len == 0 or q.len % 8 != 0) return it.failCode("ZTCL PDF VALUE", "the quadrilaterals are 8 numbers each: upper left, upper right, lower left, lower right", .{});
        s.quads = q;
    }
    if (opts[8]) |v| {
        const l = try floats(it, v, "a line");
        if (l.len != 4) return it.failCode("ZTCL PDF VALUE", "a line is 4 numbers: x1 y1 x2 y2", .{});
        s.line = .{ l[0], l[1], l[2], l[3] };
    }
    if (opts[9]) |v| {
        const p = try floats(it, v, "the vertices");
        if (p.len < 4 or p.len % 2 != 0) return it.failCode("ZTCL PDF VALUE", "the vertices are pairs of numbers, at least 2 points", .{});
        s.vertices = p;
    }
    if (opts[10]) |v| {
        const paths = try it.list(v);
        const out = try it.alloc().alloc([]const f64, paths.len);
        for (paths, out) |p, *o| {
            o.* = try floats(it, p, "a path of ink");
            if (o.len < 2 or o.len % 2 != 0) return it.failCode("ZTCL PDF VALUE", "a path of ink is pairs of numbers", .{});
        }
        if (out.len == 0) return it.failCode("ZTCL PDF VALUE", "the ink is a list of paths", .{});
        s.ink = out;
    }
    if (opts[11]) |v| s.uri = try it.str(v);
    if (opts[12]) |v| s.page = try pageIndex(it, d, v);
    if (opts[13]) |v| {
        const n = try it.str(v);
        if (n.len == 0 or n.len > 127) return it.failCode("ZTCL PDF VALUE", "an icon is a name of 1 to 127 bytes", .{});
        s.icon = n;
    }
    if (opts[14]) |v| s.open = try boolOpt(it, v);
    if (opts[15]) |v| {
        const z = try floats(it, v, "the size");
        if (z.len != 1 or z[0] <= 0 or z[0] > 1000) return it.failCode("ZTCL PDF VALUE", "the size is a number above 0, up to 1000", .{});
        s.size = z[0];
    }
    return s;
}

fn annotIndex(it: *Interp, v: Value) Error!usize {
    const n = try it.int(v);
    if (n < 1) return it.failCode("ZTCL PDF INDEX", "there is no such annotation on the page", .{});
    return @intCast(n - 1);
}

/// `ztcl::pdf annotations doc page`: the annotations of a page.
pub fn annotations(it: *Interp, d: *Document, argv: []const Value) Error!Value {
    if (argv.len != 4) return it.wrongArgs("ztcl::pdf annotations doc page");
    const index = try pageIndex(it, d, argv[3]);
    const infos = pdf.annot.list(d, it.alloc(), index) catch |e| return annotError(it, e);
    try charge(it, infos.len * 256);
    const A = it.alloc();
    var out: std.ArrayList(Value) = .empty;
    for (infos, 1..) |x, n| {
        const m = x.model;
        var kv: std.ArrayList(Value) = .empty;
        const ty: []const u8 = if (m.type) |t| @tagName(t) else try std.ascii.allocLowerString(A, x.subtype);
        const rgb = struct {
            fn of(i: *Interp, c: ?[3]f64) Error!Value {
                const v = c orelse return Value.empty;
                return colorValue(i, .{ @floatCast(std.math.clamp(v[0], 0, 1)), @floatCast(std.math.clamp(v[1], 0, 1)), @floatCast(std.math.clamp(v[2], 0, 1)) });
            }
        }.of;
        try kv.appendSlice(A, &.{
            .{ .str = "index" },    .{ .int = @intCast(n) },
            .{ .str = "type" },     .{ .str = ty },
            .{ .str = "rect" },     try boxValue(it, m.rect),
            .{ .str = "contents" }, .{ .str = try A.dupe(u8, m.contents) },
            .{ .str = "author" },   .{ .str = try A.dupe(u8, x.author) },
            .{ .str = "color" },    try rgb(it, m.color),
            .{ .str = "opacity" },  .{ .double = m.opacity },
            .{ .str = "flags" },    .{ .int = x.flags },
            .{ .str = "object" },   try refValue(it, x.ref),
        });
        if (m.type) |t| switch (t) {
            .square, .circle, .polygon, .line, .polyline, .ink, .freetext => {
                try kv.appendSlice(A, &.{ .{ .str = "width" }, .{ .double = m.width } });
                if (t != .ink and t != .freetext and t != .polyline) try kv.appendSlice(A, &.{ .{ .str = "interior" }, try rgb(it, m.interior) });
                switch (t) {
                    .line => try kv.appendSlice(A, &.{ .{ .str = "line" }, if (m.line) |l| try numsValue(it, &l) else Value.empty }),
                    .polygon, .polyline => try kv.appendSlice(A, &.{ .{ .str = "vertices" }, try numsValue(it, m.vertices) }),
                    .ink => {
                        var paths: std.ArrayList(Value) = .empty;
                        for (m.ink) |p| try paths.append(A, try numsValue(it, p));
                        try kv.appendSlice(A, &.{ .{ .str = "ink" }, try value.wrapList(A, paths.items) });
                    },
                    .freetext => try kv.appendSlice(A, &.{ .{ .str = "size" }, .{ .double = m.size } }),
                    else => {},
                }
            },
            .highlight, .underline, .squiggly, .strikeout => try kv.appendSlice(A, &.{ .{ .str = "quads" }, try numsValue(it, m.quads) }),
            .text => try kv.appendSlice(A, &.{ .{ .str = "icon" }, .{ .str = try A.dupe(u8, x.icon) }, .{ .str = "open" }, .{ .int = @intFromBool(x.open) } }),
            .link => try kv.appendSlice(A, &.{
                .{ .str = "uri" },  .{ .str = try A.dupe(u8, x.uri) },
                .{ .str = "page" }, if (x.dest) |p| Value{ .int = @intCast(p + 1) } else Value.empty,
            }),
        };
        try out.append(A, try value.wrapList(A, kv.items));
    }
    return value.wrapList(A, out.items);
}

const annot_types = "circle, freetext, highlight, ink, line, link, polygon, polyline, square, squiggly, strikeout, text, or underline";

/// `ztcl::pdf annotate doc page type ?option value ...?`: adds an
/// annotation, and gives its number on the page.
pub fn annotate(it: *Interp, d: *Document, argv: []const Value) Error!Value {
    if (argv.len < 5) return it.wrongArgs("ztcl::pdf annotate doc page type ?option value ...?");
    const index = try pageIndex(it, d, argv[3]);
    const tn = try it.str(argv[4]);
    const ty = std.meta.stringToEnum(pdf.annot.Type, tn) orelse return it.failWord("TCL LOOKUP INDEX type", tn, "bad type \"{s}\": must be {s}", .{ tn, annot_types });
    const s = try annotSpec(it, d, argv, 5);
    const n = pdf.annot.add(d, index, ty, s) catch |e| return annotError(it, e);
    return .{ .int = @intCast(n) };
}

/// `ztcl::pdf annotset doc page index option value ?option value ...?`:
/// changes an annotation and draws it again.
pub fn annotset(it: *Interp, d: *Document, argv: []const Value) Error!Value {
    if (argv.len < 7) return it.wrongArgs("ztcl::pdf annotset doc page index option value ?option value ...?");
    const index = try pageIndex(it, d, argv[3]);
    const n = try annotIndex(it, argv[4]);
    const s = try annotSpec(it, d, argv, 5);
    pdf.annot.set(d, index, n, s) catch |e| return annotError(it, e);
    return Value.empty;
}

/// `ztcl::pdf annotdelete doc page index`: removes an annotation.
pub fn annotdelete(it: *Interp, d: *Document, argv: []const Value) Error!Value {
    if (argv.len != 5) return it.wrongArgs("ztcl::pdf annotdelete doc page index");
    const index = try pageIndex(it, d, argv[3]);
    const n = try annotIndex(it, argv[4]);
    pdf.annot.delete(d, index, n) catch |e| return annotError(it, e);
    return Value.empty;
}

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
    try tt.expectEqualStrings("the document \"pdf1\" is in the form of a file, and the command needs a document of create that no command of open changed | ZTCL PDF READONLY", try outcome(&it, "ztcl::pdf dest $d top 0 0 0"));
    // A document of create takes the form of a file at a command of open.
    try tt.expectEqualStrings("0", try it.str(try it.eval("dict get [ztcl::pdf status [ztcl::pdf create]] pages")));
    try tt.expectEqualStrings("bad option \"-x\": must be -plain or -resolve | TCL LOOKUP INDEX option -x", try outcome(&it, "ztcl::pdf get $d {} -x 1"));
    // A deleted document: its handle is never used again.
    _ = try it.eval("ztcl::pdf delete $d; set d2 [ztcl::pdf open $bytes]");
    try tt.expectEqualStrings("can not find document \"pdf1\" | ZTCL PDF HANDLE", try outcome(&it, "ztcl::pdf pages $d"));
    try tt.expectEqualStrings("pdf3", try it.str(try it.eval("set d2")));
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
    try tt.expectEqualStrings("bad option \"-x\": must be -encrypt, -objectstreams, -ownerpassword, -password, -pdfa, or -permissions | TCL LOOKUP INDEX option -x", try outcome(&it, "ztcl::pdf bytes $w -x 1"));
    try tt.expectEqualStrings("wrong # args: should be \"ztcl::pdf bytes doc ?-encrypt aes256|aes128? ?-password text? ?-ownerpassword text? ?-permissions list? ?-objectstreams bool? ?-pdfa level?\" | TCL WRONGARGS", try outcome(&it, "ztcl::pdf bytes $w -password"));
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
    try tt.expectEqualStrings("", try it.str(try it.eval("set n [ztcl::pdf create]; ztcl::pdf page $n; ztcl::pdf extract $n 1")));
    // The text of the writer's own file: it has none.
    try tt.expectEqualStrings("", try it.str(try it.eval("ztcl::pdf extract $d 1")));
}

test "ztcl::pdf: a value stays valid after the delete of its document" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    try it.allow(@backingInt(interp.Capability.random));
    const font = @embedFile("../typeset/data/vary-test.ttf");
    try it.setVar("font", try more.bytesValue(&it, font));
    // The names, the keys, and the strings of a file with annotations, an
    // XMP packet, page labels, and encryption. Each command runs two
    // times. The first value becomes a string at once, and the second one
    // only after the delete and the garbage.
    _ = try it.eval(
        \\ztcl::pdf text $w $p1 [ztcl::pdf font $w $font] 12 72 100 "AB A"
        \\set d [ztcl::pdf open [ztcl::pdf bytes $w -encrypt aes128]]
        \\ztcl::pdf set $d {Root PageLabels} {dict {Nums {array {{int 0} {dict {S {name r} P {string Pre}}}}}}}
        \\ztcl::pdf metadata $d {<x>a packet of XMP</x>}
        \\ztcl::pdf annotate $d 1 text -rect {10 10 30 30} -contents note -author Ada -icon Comment
        \\ztcl::pdf annotate $d 1 link -rect {40 40 60 60} -uri https://example.com/
        \\set file [ztcl::pdf bytes $d]
        \\proc uses {cmd} {
        \\    set r [ztcl::pdf open $::file]
        \\    set cmd [string map [list DOC $r] $cmd]
        \\    set want [string range "-[eval $cmd]" 1 end]
        \\    set got [eval $cmd]
        \\    ztcl::pdf delete $r
        \\    set junk {}
        \\    for {set i 0} {$i < 2000} {incr i} { lappend junk [string repeat [format %c [expr {65 + $i % 26}]] 60] }
        \\    if {$want eq {}} { return "$cmd: no value" }
        \\    if {$got ne $want} { return "$cmd: not the same value" }
        \\    return {}
        \\}
    );
    try tt.expectEqualStrings("", try it.str(try it.eval(
        \\set bad {}
        \\foreach cmd {
        \\    {ztcl::pdf status DOC}
        \\    {ztcl::pdf get DOC {}}
        \\    {ztcl::pdf get DOC {} -plain 1}
        \\    {ztcl::pdf get DOC Root -resolve 1}
        \\    {ztcl::pdf get DOC {Root Type}}
        \\    {ztcl::pdf get DOC {Root Type} -plain 1}
        \\    {ztcl::pdf get DOC Info -resolve 1}
        \\    {ztcl::pdf get DOC {Info Title}}
        \\    {ztcl::pdf get DOC {Info Title} -plain 1}
        \\    {ztcl::pdf get DOC {Root Pages Kids 0} -resolve 1}
        \\    {ztcl::pdf get DOC {Root Pages Kids 0} -resolve 1 -plain 1}
        \\    {ztcl::pdf get DOC {Root Metadata} -resolve 1}
        \\    {ztcl::pdf stream DOC {Root Metadata}}
        \\    {ztcl::pdf stream DOC {Root Metadata} -raw 1}
        \\    {ztcl::pdf metadata DOC}
        \\    {ztcl::pdf info DOC}
        \\    {ztcl::pdf info DOC Title}
        \\    {ztcl::pdf pageinfo DOC 1}
        \\    {ztcl::pdf extract DOC 1}
        \\    {ztcl::pdf extract DOC 1 -format words}
        \\    {ztcl::pdf extract DOC 1 -format chars}
        \\    {ztcl::pdf extract DOC 1 -format lines}
        \\    {ztcl::pdf search DOC A}
        \\    {ztcl::pdf display DOC 1}
        \\    {ztcl::pdf annotations DOC 1}
        \\    {ztcl::pdf bytes DOC}
        \\} { set m [uses $cmd]; if {$m ne {}} { lappend bad $m } }
        \\join $bad \n
    )));
}

test "ztcl::pdf set, new, the pages, and bytes of a file of open" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    // $d has two pages: 300 by 200, and A4.
    _ = try it.eval(
        \\set e [ztcl::pdf open $bytes]
        \\ztcl::pdf set $e {Root Lang} {string en}
        \\set r [ztcl::pdf new $e {dict {Type {name Note}}}]
        \\ztcl::pdf set $e {Root Note} [list ref {*}[lrange $r 0 1]]
        \\ztcl::pdf info $e Author "Zoë"
        \\ztcl::pdf insert $e 3 $d 1
        \\ztcl::pdf move $e 3 1
        \\ztcl::pdf pageset $e 2 -rotate 90 -cropbox {0 0 100 100}
        \\ztcl::pdf remove $e 3
        \\set full [ztcl::pdf bytes $e]
        \\set f [ztcl::pdf open $full]
    );
    try tt.expectEqualStrings("2", try it.str(try it.eval("ztcl::pdf pages $f")));
    try tt.expectEqualStrings("en Note Zoë", try it.str(try it.eval("list [ztcl::pdf get $f {Root Lang} -plain 1] [ztcl::pdf get $f {Root Note Type} -plain 1] [ztcl::pdf info $f Author]")));
    try tt.expectEqualStrings("{300.0 200.0} 0 {100.0 100.0} 90", try it.str(try it.eval("list [dict get [ztcl::pdf pageinfo $f 1] size] [dict get [ztcl::pdf pageinfo $f 1] rotate] [dict get [ztcl::pdf pageinfo $f 2] size] [dict get [ztcl::pdf pageinfo $f 2] rotate]")));
    // An update keeps the bytes; object streams make a file of 1.5 or later.
    try tt.expectEqualStrings("1 1", try it.str(try it.eval("set g [ztcl::pdf open $full]; ztcl::pdf info $g Title New; set u [ztcl::pdf bytes $g -incremental 1]; list [string equal $full [string range $u 0 [string length $full]-1]] [expr {[ztcl::pdf info [ztcl::pdf open $u] Title] eq {New}}]")));
    try tt.expectEqualStrings("%PDF-1.7 2", try it.str(try it.eval("set o [ztcl::pdf bytes $e -objectstreams 1]; list [string range $o 0 7] [ztcl::pdf pages [ztcl::pdf open $o]]")));
    try tt.expectEqualStrings("hello", try it.str(try it.eval("ztcl::pdf stream $e [ztcl::pdf new $e {dict {}} -data hello]")));
    try tt.expectEqualStrings("<x/>", try it.str(try it.eval("ztcl::pdf metadata $e <x/>; ztcl::pdf metadata [ztcl::pdf open [ztcl::pdf bytes $e]]")));
    try tt.expectEqualStrings("the path names no value to change | ZTCL PDF PATH", try outcome(&it, "ztcl::pdf set $e {Root Nope Deeper} {int 1}"));
    try tt.expectEqualStrings("unknown type \"text\": must be null, bool, int, real, name, string, array, dict, or ref | ZTCL PDF VALUE", try outcome(&it, "ztcl::pdf set $e {Root Lang} {text en}"));
    try tt.expectEqualStrings("a stream needs its data with -data | ZTCL PDF VALUE", try outcome(&it, "ztcl::pdf new $e {stream {}}"));
    try tt.expectEqualStrings("the rotation must be a multiple of 90, not 45 | ZTCL PDF VALUE", try outcome(&it, "ztcl::pdf pageset $e 1 -rotate 45"));
    try tt.expectEqualStrings("there is no page 4 to insert before: the document has 2 pages | ZTCL PDF INDEX", try outcome(&it, "ztcl::pdf insert $e 4 $d"));
    try tt.expectEqualStrings("an incremental update keeps the form of the file: -objectstreams needs a full write | ZTCL PDF VALUE", try outcome(&it, "ztcl::pdf bytes $e -incremental 1 -objectstreams 1"));
    try tt.expectEqualStrings("1", try it.str(try it.eval("set n [ztcl::pdf create]; ztcl::pdf page $n; ztcl::pdf page $n; ztcl::pdf remove $n 1")));
    // An encrypted file stays encrypted with its password.
    try it.allow(@backingInt(interp.Capability.random));
    try tt.expectEqualStrings("1 2 Ana", try it.str(try it.eval("set s [ztcl::pdf open [ztcl::pdf bytes $w -password pw] -password pw]; ztcl::pdf info $s Author Ana; set sb [ztcl::pdf bytes $s]; list [catch {ztcl::pdf open $sb}] [ztcl::pdf pages [set s2 [ztcl::pdf open $sb -password pw]]] [ztcl::pdf info $s2 Author]")));
}
