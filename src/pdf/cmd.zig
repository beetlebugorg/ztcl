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
