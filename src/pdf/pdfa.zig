//! PDF/A-2b (ISO 19005-2, level B): the metadata and the output intent
//! of a file, and a check of its objects.
//!
//! `mark` puts in a document what level B needs and a plain PDF does not
//! have: an XMP packet with the part and the level, and an output intent
//! with the profile of sRGB, which gives `DeviceRGB` and `DeviceGray`
//! their meaning.
//!
//! `check` walks each object that the trailer reaches, and each content
//! stream, and gives the first rule that the document breaks. It has the
//! rules for what the writer of `ztcl::pdf` can make, and a rule against
//! each part of a PDF that PDF/A-2 forbids in all files:
//!
//! - the limits of 6.1.13: the ranges of the numbers, the lengths of
//!   strings and names, and 28 levels of `q`
//! - color: no `DeviceCMYK`, as the output intent is RGB
//! - fonts: each one has its program in the file
//! - images, form XObjects, and graphics states: no `Interpolate`, no
//!   `Alternates`, no OPI, no PostScript, no transfer function, and only
//!   the blend modes of PDF
//! - annotations: the types that PDF/A-2 permits, with the flag Print
//! - actions: no script, no launch of a program, no `AA`, and only the
//!   four named actions that go to a page
//! - no encryption, no embedded file, no LZW, and no external stream
//!
//! The check does not read the font programs or the samples of images, so
//! it is not a validator for files of other programs. The writer of
//! `ztcl::pdf` checks the outlines and the widths of the glyphs in use
//! when it makes the subset of a font (`cff_subset.zig`).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const obj = @import("obj.zig");
const doc_mod = @import("doc.zig");
const edit = @import("edit.zig");
const content = @import("content.zig");
const icc = @import("icc.zig");

const Allocator = std.mem.Allocator;
const Document = doc_mod.Document;
const Object = obj.Object;
const Dict = obj.Dict;

const max_name = 127;
const max_string = 32767;
const max_saves = 28;
const max_objects = 8_388_607;
const max_depth = 64;

/// The blend modes of ISO 32000-1, 11.3.5, and `Compatible`, the old name
/// of `Normal`.
const blend_modes = [_][]const u8{ "Normal", "Compatible", "Multiply", "Screen", "Overlay", "Darken", "Lighten", "ColorDodge", "ColorBurn", "HardLight", "SoftLight", "Difference", "Exclusion", "Hue", "Saturation", "Color", "Luminosity" };

/// The document information that goes in the XMP packet, in UTF-8.
pub const Info = struct {
    title: ?[]const u8 = null,
    author: ?[]const u8 = null,
    subject: ?[]const u8 = null,
    keywords: ?[]const u8 = null,
    producer: []const u8,
};

/// Adds `s` as the text of an XML element. A character that XML 1.0 does
/// not permit becomes U+FFFD.
fn xmlText(a: Allocator, out: *std.ArrayList(u8), s: []const u8) !void {
    var i: usize = 0;
    while (i < s.len) {
        // A byte that starts no character has the length 0.
        const n: usize = std.unicode.utf8ByteSequenceLength(s[i]) catch 0;
        const cp: u21 = if (n > 0 and i + n <= s.len) std.unicode.utf8Decode(s[i..][0..n]) catch 0 else 0;
        const permitted = switch (cp) {
            '\t', '\n', '\r', 0x20...0xd7ff, 0xe000...0xfffd, 0x10000...0x10ffff => true,
            else => false,
        };
        if (!permitted) {
            try out.appendSlice(a, "\u{fffd}");
            i += if (cp == 0) 1 else n;
            continue;
        }
        switch (cp) {
            '&' => try out.appendSlice(a, "&amp;"),
            '<' => try out.appendSlice(a, "&lt;"),
            '>' => try out.appendSlice(a, "&gt;"),
            else => try out.appendSlice(a, s[i..][0..n]),
        }
        i += n;
    }
}

/// The XMP packet: the document information in the schemas of Dublin Core
/// and of PDF, and the part and the level of PDF/A.
fn packet(a: Allocator, info: Info) ![]const u8 {
    var o: std.ArrayList(u8) = .empty;
    try o.appendSlice(a, "<?xpacket begin=\"\u{feff}\" id=\"W5M0MpCehiHzreSzNTczkc9d\"?>\n" ++
        "<x:xmpmeta xmlns:x=\"adobe:ns:meta/\">\n" ++
        "<rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\">\n" ++
        "<rdf:Description rdf:about=\"\" xmlns:dc=\"http://purl.org/dc/elements/1.1/\"" ++
        " xmlns:pdf=\"http://ns.adobe.com/pdf/1.3/\" xmlns:pdfaid=\"http://www.aiim.org/pdfa/ns/id/\">\n" ++
        "<pdfaid:part>2</pdfaid:part>\n<pdfaid:conformance>B</pdfaid:conformance>\n");
    const items = [_]struct { ?[]const u8, []const u8, []const u8 }{
        .{ info.title, "<dc:title><rdf:Alt><rdf:li xml:lang=\"x-default\">", "</rdf:li></rdf:Alt></dc:title>\n" },
        .{ info.author, "<dc:creator><rdf:Seq><rdf:li>", "</rdf:li></rdf:Seq></dc:creator>\n" },
        .{ info.subject, "<dc:description><rdf:Alt><rdf:li xml:lang=\"x-default\">", "</rdf:li></rdf:Alt></dc:description>\n" },
        .{ info.keywords, "<pdf:Keywords>", "</pdf:Keywords>\n" },
        .{ info.producer, "<pdf:Producer>", "</pdf:Producer>\n" },
    };
    for (items) |it| if (it[0]) |v| {
        try o.appendSlice(a, it[1]);
        try xmlText(a, &o, v);
        try o.appendSlice(a, it[2]);
    };
    try o.appendSlice(a, "</rdf:Description>\n</rdf:RDF>\n</x:xmpmeta>\n<?xpacket end=\"w\"?>");
    return o.items;
}

/// Puts the XMP packet and the output intent in the catalog.
pub fn mark(d: *Document, info: Info) edit.Error!void {
    const a = d.arena();
    try edit.setMetadata(d, try packet(a, info));
    const profile = try d.newObject(.{ .stream = .{
        .dict = .{ .keys = &.{"N"}, .vals = &.{.{ .int = 3 }} },
        .raw = icc.srgb,
    } });
    const name = "sRGB IEC61966-2.1";
    const intents = try a.alloc(Object, 1);
    intents[0] = .{ .dict = .{
        .keys = &.{ "Type", "S", "OutputConditionIdentifier", "RegistryName", "Info", "DestOutputProfile" },
        .vals = try a.dupe(Object, &.{ .{ .name = "OutputIntent" }, .{ .name = "GTS_PDFA1" }, .{ .string = name }, .{ .string = "http://www.color.org" }, .{ .string = name }, .{ .ref = profile } }),
    } };
    try edit.setCatalog(d, "OutputIntents", .{ .array = intents });
}

const Walk = struct {
    d: *Document,
    a: Allocator,
    seen: std.AutoHashMapUnmanaged(u32, void) = .empty,
    /// The references to visit, each with the key that it is under.
    todo: std.ArrayList(struct { num: u32, gen: u16, key: []const u8 }) = .empty,
    /// The rule that the document breaks.
    broken: []const u8 = "",

    const Error = error{ OutOfMemory, Broken };

    fn fail(w: *Walk, comptime fmt: []const u8, args: anytype) Error {
        w.broken = try std.fmt.allocPrint(w.a, fmt, args);
        return error.Broken;
    }

    fn visit(w: *Walk, key: []const u8, o: Object, depth: usize) Error!void {
        if (depth > max_depth) return w.fail("the objects have more than {d} levels", .{max_depth});
        switch (o) {
            .null, .boolean => {},
            .int => |i| if (i < std.math.minInt(i32) or i > std.math.maxInt(i32)) return w.fail("the integer {d} is outside the range of PDF/A", .{i}),
            .real => |r| if (!(@abs(r) <= 3.403e38)) return w.fail("a number is outside the range of PDF/A", .{}),
            .name => |n| {
                if (n.len > max_name) return w.fail("a name has more than {d} bytes", .{max_name});
                try w.colorName(n);
            },
            .string => |s| if (s.len > max_string) return w.fail("the text of {s} has more than {d} bytes", .{ key, max_string }),
            .array => |items| for (items) |x| try w.visit(key, x, depth + 1),
            .ref => |r| {
                const g = try w.seen.getOrPut(w.a, r.num);
                if (g.found_existing) return;
                if (w.seen.count() > max_objects) return w.fail("the file has more than {d} objects", .{max_objects});
                try w.todo.append(w.a, .{ .num = r.num, .gen = r.gen, .key = key });
            },
            .dict => |dd| {
                try w.dict(key, dd);
                try w.entries(dd, depth);
            },
            .stream => |s| {
                for ([_][]const u8{ "F", "FFilter", "FDecodeParms" }) |k| if (s.dict.get(k) != null) return w.fail("a stream has its data in another file", .{});
                try w.dict(key, s.dict);
                try w.entries(s.dict, depth);
                if (w.is(s.dict, "Subtype", "Form")) try w.operators(try w.data(s));
            },
        }
    }

    fn entries(w: *Walk, dd: Dict, depth: usize) Error!void {
        for (dd.keys, dd.vals) |k, v| {
            if (k.len > max_name) return w.fail("a name has more than {d} bytes", .{max_name});
            try w.visit(k, v, depth + 1);
        }
    }

    fn colorName(w: *Walk, n: []const u8) Error!void {
        if (std.mem.eql(u8, n, "DeviceCMYK")) return w.fail("a color is CMYK, and the output intent is sRGB", .{});
    }

    fn is(w: *Walk, dd: Dict, key: []const u8, name: []const u8) bool {
        return w.d.resolve(dd.get(key) orelse return false).isName(name);
    }

    fn has(w: *Walk, dd: Dict, key: []const u8) bool {
        return w.d.resolve(dd.get(key) orelse return false) != .null;
    }

    fn data(w: *Walk, s: obj.Stream) Error![]const u8 {
        return w.d.streamDataIn(w.a, s) catch |e| switch (e) {
            error.OutOfMemory => error.OutOfMemory,
            else => w.fail("a stream is damaged", .{}),
        };
    }

    /// The rules of one dictionary, by its key and its type.
    fn dict(w: *Walk, key: []const u8, dd: Dict) Error!void {
        const eql = std.mem.eql;
        if (dd.get("AA") != null) return w.fail("an object has additional actions (AA)", .{});
        if (dd.get("EF") != null) return w.fail("the document has an embedded file", .{});
        if (dd.get("Filter")) |f| {
            const v = w.d.resolve(f);
            const one = [_]Object{v};
            for (if (v == .array) v.array else &one) |x| {
                const r = w.d.resolve(x);
                for ([_][]const u8{ "LZWDecode", "LZW", "Crypt" }) |n| if (r.isName(n)) return w.fail("a stream has the filter {s}", .{n});
            }
        }
        for ([_][]const u8{ "A", "OpenAction", "Next" }) |k| if (eql(u8, key, k)) {
            const s = w.d.resolve(dd.get("S") orelse .null);
            for ([_][]const u8{ "GoTo", "GoToR", "GoToE", "Thread", "URI", "Named", "SubmitForm" }) |n| {
                if (s.isName(n)) break;
            } else return w.fail("the document has an action of the type {s}", .{if (s == .name) s.name else "none"});
            if (s.isName("Named")) for ([_][]const u8{ "NextPage", "PrevPage", "FirstPage", "LastPage" }) |n| {
                if (w.is(dd, "N", n)) break;
            } else return w.fail("a named action does not go to the next, the previous, the first, or the last page", .{});
        };
        if (eql(u8, key, "Annots")) try w.annotation(dd);
        if (w.is(dd, "Type", "ExtGState") or eql(u8, key, "ExtGState")) {
            if (dd.get("TR") != null or dd.get("HTP") != null) return w.fail("a graphics state has a transfer function or a halftone phase", .{});
            if (dd.get("TR2")) |x| if (!w.d.resolve(x).isName("Default")) return w.fail("a graphics state has a transfer function", .{});
            if (dd.get("BM")) |x| {
                // An array is a list of modes: a reader takes the first
                // one that it has.
                const v = w.d.resolve(x);
                const one = [_]Object{v};
                for (if (v == .array) v.array else &one) |m| {
                    const mode = w.d.resolve(m);
                    for (blend_modes) |n| {
                        if (mode.isName(n)) break;
                    } else return w.fail("a graphics state has a blend mode that is not in ISO 32000-1", .{});
                }
            }
        }
        if (w.is(dd, "Subtype", "Image")) {
            if (dd.get("Interpolate")) |x| if (w.d.resolve(x) != .boolean or w.d.resolve(x).boolean) return w.fail("an image has Interpolate", .{});
            if (dd.get("Alternates") != null) return w.fail("an image has Alternates", .{});
        }
        if ((w.is(dd, "Subtype", "Image") or w.is(dd, "Subtype", "Form")) and dd.get("OPI") != null) return w.fail("an image or a form has OPI information", .{});
        if (w.is(dd, "Subtype", "PS") or dd.get("PS") != null) return w.fail("the document has a PostScript XObject", .{});
        if (w.is(dd, "Subtype", "Form") and dd.get("Ref") != null) return w.fail("a form refers to another file", .{});
        if (w.is(dd, "Type", "Font") and !w.is(dd, "Subtype", "Type0") and !w.is(dd, "Subtype", "Type3")) {
            const fd = w.d.resolve(dd.get("FontDescriptor") orelse .null).dictOf() orelse Dict{};
            if (!w.has(fd, "FontFile") and !w.has(fd, "FontFile2") and !w.has(fd, "FontFile3")) return w.fail("a font has no program in the file", .{});
            if (w.is(dd, "Subtype", "CIDFontType2") and !w.has(dd, "CIDToGIDMap")) return w.fail("a font has no CIDToGIDMap", .{});
        }
        if (w.is(dd, "Type", "Page")) {
            const b = w.d.box(dd, "MediaBox") orelse return w.fail("a page has no MediaBox", .{});
            for ([_]f64{ @abs(b[2] - b[0]), @abs(b[3] - b[1]) }) |side| if (!(side >= 3 and side <= 14400)) return w.fail("a page side is not from 3 to 14,400 points", .{});
            const c = w.d.resolve(dd.get("Contents") orelse .null);
            const one = [_]Object{c};
            var ops: std.ArrayList(u8) = .empty;
            for (if (c == .array) c.array else &one) |x| {
                const s = w.d.resolve(x);
                if (s != .stream) continue;
                try ops.appendSlice(w.a, try w.data(s.stream));
                try ops.append(w.a, '\n');
            }
            try w.operators(ops.items);
        }
    }

    fn annotation(w: *Walk, dd: Dict) Error!void {
        const types = [_][]const u8{ "Text", "Link", "FreeText", "Line", "Square", "Circle", "Polygon", "PolyLine", "Highlight", "Underline", "Squiggly", "StrikeOut", "Stamp", "Caret", "Ink", "Popup", "FileAttachment", "Widget", "PrinterMark", "TrapNet", "Watermark", "Redact" };
        for (types) |n| {
            if (w.is(dd, "Subtype", n)) break;
        } else return w.fail("an annotation has a type that PDF/A-2 does not permit", .{});
        if (w.is(dd, "Subtype", "Popup")) return;
        const f = w.d.resolve(dd.get("F") orelse .null).integer() orelse 0;
        // Print is on. Invisible, Hidden, NoView, and ToggleNoView are off.
        if (f & 4 == 0 or f & (1 | 2 | 32 | 256) != 0) return w.fail("an annotation is not visible or does not print", .{});
        if (!w.is(dd, "Subtype", "Link") and !w.has(dd, "AP")) return w.fail("an annotation has no appearance", .{});
    }

    /// The rules of a content stream.
    fn operators(w: *Walk, bytes: []const u8) Error!void {
        var arena: std.heap.ArenaAllocator = .init(w.a);
        defer arena.deinit();
        var r: content.Reader = .init(arena.allocator(), bytes);
        var saves: usize = 0;
        while (r.next()) |op| {
            if (std.mem.eql(u8, op.name, "q")) {
                saves += 1;
                if (saves > max_saves) return w.fail("a page has more than {d} levels of save", .{max_saves});
            } else if (std.mem.eql(u8, op.name, "Q")) {
                saves -|= 1;
            } else if (std.ascii.eqlIgnoreCase(op.name, "k")) {
                try w.colorName("DeviceCMYK");
            }
            for (op.args) |x| switch (x) {
                .string => |s| if (s.len > max_string) return w.fail("a string of a page has more than {d} bytes", .{max_string}),
                .name => |n| try w.colorName(n),
                else => {},
            };
        }
    }

    fn all(w: *Walk) Error!void {
        const d = w.d;
        if (d.trailer.get("Encrypt") != null) return w.fail("the file is encrypted", .{});
        const cat = d.catalog() orelse return w.fail("the file has no catalog", .{});
        const meta = d.resolve(cat.get("Metadata") orelse .null);
        if (meta != .stream) return w.fail("the document has no XMP metadata", .{});
        const xmp = try w.data(meta.stream);
        for ([_][]const u8{ "<pdfaid:part>2<", "<pdfaid:conformance>B<" }) |s| {
            if (std.mem.indexOf(u8, xmp, s) == null) return w.fail("the XMP metadata does not name PDF/A-2b", .{});
        }
        const intents = d.resolve(cat.get("OutputIntents") orelse .null);
        if (intents != .array or intents.array.len != 1) return w.fail("the document has no output intent", .{});
        const intent = d.resolve(intents.array[0]).dictOf() orelse Dict{};
        const profile = d.resolve(intent.get("DestOutputProfile") orelse .null);
        if (!w.is(intent, "S", "GTS_PDFA1") or profile != .stream) return w.fail("the document has no output intent of PDF/A", .{});
        const bytes = try w.data(profile.stream);
        if (bytes.len < 128 or !std.mem.eql(u8, bytes[36..40], "acsp") or !std.mem.eql(u8, bytes[16..20], "RGB ")) return w.fail("the output intent has no RGB profile", .{});
        for (d.trailer.keys, d.trailer.vals) |k, v| try w.visit(k, v, 0);
        while (w.todo.pop()) |r| {
            const o = d.load(.{ .num = r.num, .gen = r.gen }) orelse continue;
            try w.visit(r.key, o, 0);
        }
    }
};

/// The first rule of PDF/A-2b that the document breaks, in `a`, or null.
pub fn check(d: *Document, a: Allocator) error{OutOfMemory}!?[]const u8 {
    var w: Walk = .{ .d = d, .a = a };
    w.all() catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Broken => return w.broken,
    };
    return null;
}

const t = std.testing;

/// A document of one page with the content `ops`, the annotation `annot`,
/// and the resources `res`.
fn testDoc(ops: []const u8, annot: Dict, res: Dict) !*Document {
    const d = try Document.empty(t.allocator);
    errdefer d.deinit();
    const a = d.arena();
    const box = try a.dupe(Object, &.{ .{ .int = 0 }, .{ .int = 0 }, .{ .int = 100 }, .{ .int = 100 } });
    try d.setObject(4, .{ .stream = .{ .dict = .{}, .raw = ops } });
    try d.setObject(3, .{ .dict = .{
        .keys = &.{ "Type", "Parent", "MediaBox", "Contents", "Resources", "Annots" },
        .vals = try a.dupe(Object, &.{ .{ .name = "Page" }, .{ .ref = .{ .num = 2, .gen = 0 } }, .{ .array = box }, .{ .ref = .{ .num = 4, .gen = 0 } }, .{ .dict = res }, .{ .array = try a.dupe(Object, &.{.{ .dict = annot }}) } }),
    } });
    try d.setObject(2, .{ .dict = .{
        .keys = &.{ "Type", "Count", "Kids" },
        .vals = try a.dupe(Object, &.{ .{ .name = "Pages" }, .{ .int = 1 }, .{ .array = try a.dupe(Object, &.{.{ .ref = .{ .num = 3, .gen = 0 } }}) } }),
    } });
    try d.setObject(1, .{ .dict = .{
        .keys = &.{ "Type", "Pages" },
        .vals = try a.dupe(Object, &.{ .{ .name = "Catalog" }, .{ .ref = .{ .num = 2, .gen = 0 } } }),
    } });
    try d.setTrailer("Root", .{ .ref = .{ .num = 1, .gen = 0 } });
    return d;
}

fn repeat(comptime s: []const u8, comptime n: usize) [s.len * n]u8 {
    @setEvalBranchQuota(100_000);
    var out: [s.len * n]u8 = undefined;
    for (0..n) |i| @memcpy(out[i * s.len ..][0..s.len], s);
    return out;
}

const good_link: Dict = .{ .keys = &.{ "Subtype", "F" }, .vals = &.{ .{ .name = "Link" }, .{ .int = 4 } } };

fn expectRule(want: ?[]const u8, ops: []const u8, annot: Dict, res: Dict) !void {
    const d = try testDoc(ops, annot, res);
    defer d.deinit();
    try mark(d, .{ .producer = "test" });
    const got = try check(d, d.arena());
    if (want) |s| try t.expectEqualStrings(s, got orelse "") else try t.expectEqual(@as(?[]const u8, null), got);
}

test "pdfa: the check gives the rule that a document breaks (#1560)" {
    try expectRule(null, "q 1 0 0 rg 0 0 5 5 re f Q", good_link, .{});
    try expectRule(null, &repeat("q ", 28), good_link, .{});
    try expectRule("a page has more than 28 levels of save", &repeat("q ", 29), good_link, .{});
    try expectRule("a color is CMYK, and the output intent is sRGB", "0 0 0 1 k", good_link, .{});
    const link: []const []const u8 = &.{ "Subtype", "F", "A" };
    try expectRule("an annotation is not visible or does not print", "", .{ .keys = &.{"Subtype"}, .vals = &.{.{ .name = "Link" }} }, .{});
    try expectRule("an annotation is not visible or does not print", "", .{ .keys = link, .vals = &.{ .{ .name = "Link" }, .{ .int = 6 }, .null } }, .{});
    try expectRule("an annotation has a type that PDF/A-2 does not permit", "", .{ .keys = link, .vals = &.{ .{ .name = "Movie" }, .{ .int = 4 }, .null } }, .{});
    try expectRule("an annotation has no appearance", "", .{ .keys = link, .vals = &.{ .{ .name = "Ink" }, .{ .int = 4 }, .null } }, .{});
    const js: Object = .{ .dict = .{ .keys = &.{ "S", "JS" }, .vals = &.{ .{ .name = "JavaScript" }, .{ .string = "1" } } } };
    try expectRule("the document has an action of the type JavaScript", "", .{ .keys = link, .vals = &.{ .{ .name = "Link" }, .{ .int = 4 }, js } }, .{});
    const page_action = struct {
        fn of(comptime n: []const u8) Dict {
            return .{ .keys = &.{ "Subtype", "F", "A" }, .vals = &.{ .{ .name = "Link" }, .{ .int = 4 }, .{ .dict = .{ .keys = &.{ "S", "N" }, .vals = &.{ .{ .name = "Named" }, .{ .name = n } } } } } };
        }
    }.of;
    try expectRule(null, "", page_action("NextPage"), .{});
    try expectRule("a named action does not go to the next, the previous, the first, or the last page", "", page_action("Print"), .{});
    const cases = [_]struct { []const u8, Dict }{
        .{ "a font has no program in the file", .{ .keys = &.{ "Type", "Subtype" }, .vals = &.{ .{ .name = "Font" }, .{ .name = "Type1" } } } },
        .{ "an image has Interpolate", .{ .keys = &.{ "Subtype", "Interpolate" }, .vals = &.{ .{ .name = "Image" }, .{ .boolean = true } } } },
        .{ "a graphics state has a transfer function", .{ .keys = &.{ "Type", "TR2" }, .vals = &.{ .{ .name = "ExtGState" }, .{ .name = "Identity" } } } },
        .{ "a graphics state has a blend mode that is not in ISO 32000-1", .{ .keys = &.{ "Type", "BM" }, .vals = &.{ .{ .name = "ExtGState" }, .{ .name = "Glow" } } } },
        .{ "a graphics state has a blend mode that is not in ISO 32000-1", .{ .keys = &.{ "Type", "BM" }, .vals = &.{ .{ .name = "ExtGState" }, .{ .array = &.{ .{ .name = "Multiply" }, .{ .name = "Glow" } } } } } },
        .{ "an image or a form has OPI information", .{ .keys = &.{ "Subtype", "OPI" }, .vals = &.{ .{ .name = "Image" }, .{ .dict = .{} } } } },
        .{ "the document has a PostScript XObject", .{ .keys = &.{"Subtype"}, .vals = &.{.{ .name = "PS" }} } },
        .{ "the integer 2147483648 is outside the range of PDF/A", .{ .keys = &.{"X"}, .vals = &.{.{ .int = 1 << 31 }} } },
        .{ "a stream has the filter LZWDecode", .{ .keys = &.{"Filter"}, .vals = &.{.{ .name = "LZWDecode" }} } },
        .{ "the document has an embedded file", .{ .keys = &.{"EF"}, .vals = &.{.{ .dict = .{} }} } },
        .{ "an object has additional actions (AA)", .{ .keys = &.{"AA"}, .vals = &.{.{ .dict = .{} }} } },
        .{ "a name has more than 127 bytes", .{ .keys = &.{"X"}, .vals = &.{.{ .name = &repeat("n", 128) }} } },
        .{ "the text of X has more than 32767 bytes", .{ .keys = &.{"X"}, .vals = &.{.{ .string = &repeat("s", 32768) }} } },
    };
    for (cases) |c| try expectRule(c[0], "", good_link, .{ .keys = &.{"R"}, .vals = &.{.{ .dict = c[1] }} });

    const d = try testDoc("", good_link, .{});
    defer d.deinit();
    try t.expectEqualStrings("the document has no XMP metadata", (try check(d, d.arena())).?);
}

test "pdfa: the XMP packet has the document information as XML text" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const p = try packet(arena.allocator(), .{ .title = "a<b & \u{e9}\x01\xff", .producer = "p" });
    try t.expect(std.mem.indexOf(u8, p, "x-default\">a&lt;b &amp; \u{e9}\u{fffd}\u{fffd}</rdf:li>") != null);
    try t.expect(std.mem.indexOf(u8, p, "dc:creator>") == null);
    try t.expect(std.unicode.utf8ValidateSlice(p));
}
