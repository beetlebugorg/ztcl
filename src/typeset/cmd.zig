//! The commands `ztcl::pdf` and `ztcl::typeset`.
//!
//! `ztcl::pdf` makes a PDF document: pages, text in embedded TrueType
//! fonts, rectangles, lines, images, links, named targets, the outline,
//! and the document information (`pdf.zig`). A handle `pdfN` is the
//! index N in the state of the interpreter. `ztcl::typeset` breaks
//! paragraphs into lines (`knuth.zig`), hyphenates words (`hyph.zig`),
//! and lays out Markdown chapters into the pages of a document
//! (`layout.zig`).
//!
//! The commands reach no file and no other resource of the host, so
//! they need no capability. A script reads the font and image files and
//! writes the bytes of the PDF. Each command uses compute units: one for
//! each 4,096 bytes that it reads or writes, and one for each 64 steps
//! of the line breaker. A font or an image has at most 64 MiB, and a
//! document has at most 100,000 pages.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const epubw = @import("epub.zig");
const interp = @import("../interp/interp.zig");
const mods = @import("../modules.zig");
const value = @import("../value.zig");
const more = @import("../more.zig");
const pdf = @import("pdf.zig");
const pathdata = @import("pathdata.zig");
const reader = @import("pdf");
const readcmd = @import("../pdf/cmd.zig");
const hyph = @import("hyph.zig");
const knuth = @import("knuth.zig");
const layout = @import("layout.zig");
const para = @import("para.zig");
const Font = @import("font.zig").Font;

const Interp = interp.Interp;
const Value = value.Value;
const Error = interp.Error;

const max_bytes = 64 << 20;
const max_pages = 100_000;

pub const modules_list = [_]mods.Module{
    .{ .name = "ztcl::pdf", .version = "1.0", .install = installPdf },
    .{ .name = "ztcl::typeset", .version = "1.0", .install = installTypeset },
};

pub const modules: []const mods.Module = &modules_list;

const FontRec = struct { data: []u8, font: Font };

/// A document of `ztcl::pdf`: one that the commands write, or one that
/// `open` read from a file (`src/pdf/cmd.zig`).
const Handle = union(enum) {
    write: *pdf.Doc,
    read: Read,
};

/// A document in the form of a file: of `open`, or of `create` after a
/// command of `open`. `layer` holds what the commands that draw put on
/// its pages until the next other command (`pdf.Doc.flushInto`).
const Read = struct {
    doc: *reader.Document,
    layer: ?*pdf.Doc = null,

    fn deinit(r: Read, gpa: std.mem.Allocator) void {
        r.doc.deinit();
        if (r.layer) |l| {
            l.deinit();
            gpa.destroy(l);
        }
    }
};

const State = struct {
    /// The documents by the number of their handle `pdfN`. A deleted
    /// document leaves null, and a number is never used again, so an
    /// old handle gives an error.
    docs: std.ArrayList(?Handle) = .empty,
    fonts: std.ArrayList(FontRec) = .empty,
    /// The hyphenator of each language of `hyph.langs`, made at its first use.
    hy: [hyph.langs.len]?hyph.Hyphenator = @splat(null),
    /// The hyphenator of the last `-patterns`, and a copy of its text, so
    /// that a loop with the same patterns makes it one time.
    own: ?struct { text: []u8, hy: hyph.Hyphenator } = null,
};

fn installPdf(it: *Interp) Error!void {
    try it.register("ztcl::pdf", pdfCmd);
}

fn installTypeset(it: *Interp) Error!void {
    try it.register("ztcl::typeset", typesetCmd);
}

/// Frees each document of `it`. `Interp.deinit` calls it.
pub fn closeAll(it: *Interp) void {
    const s: *State = @ptrCast(@alignCast(it.typeset_state orelse return));
    const gpa = it.heap.backing;
    for (s.docs.items) |d| if (d) |h| switch (h) {
        .write => |p| {
            p.deinit();
            gpa.destroy(p);
        },
        .read => |r| r.deinit(gpa),
    };
    s.docs.deinit(gpa);
    for (s.fonts.items) |f| gpa.free(f.data);
    s.fonts.deinit(gpa);
    for (&s.hy) |*o| if (o.*) |*h| h.deinit();
    if (s.own) |*o| {
        o.hy.deinit();
        gpa.free(o.text);
    }
    gpa.destroy(s);
    it.typeset_state = null;
}

fn state(it: *Interp) Error!*State {
    if (it.typeset_state) |p| return @ptrCast(@alignCast(p));
    const s = try it.heap.backing.create(State);
    s.* = .{};
    it.typeset_state = s;
    return s;
}

/// The hyphenator of `hyph.langs[lang]`; American English is 0.
fn hyphenator(it: *Interp, lang: usize) Error!*hyph.Hyphenator {
    const s = try state(it);
    if (s.hy[lang] == null) s.hy[lang] = try hyph.Hyphenator.initLang(it.heap.backing, lang);
    return &s.hy[lang].?;
}

/// The largest text of `-patterns`; the largest file of hyph-utf8 that
/// ztcl has is 272 KB.
const max_patterns = 1 << 20;

/// The hyphenator of the options `-lang` and `-patterns`. With a text of
/// patterns, `-lang` gives only the fewest letters at the ends of a word.
/// It lives until the next `-patterns`.
fn hyphenatorOf(it: *Interp, lang: ?Value, patterns: ?Value) Error!*hyph.Hyphenator {
    const v = patterns orelse return hyphenator(it, if (lang) |l| try checkLang(it, l) else 0);
    const known = if (lang) |l| hyph.findLang(try it.str(l)) else null;
    const text = try it.str(v);
    const s = try state(it);
    if (s.own == null or !std.mem.eql(u8, s.own.?.text, text)) {
        // The memory limit does not count the trie, which can have 16
        // bytes for each byte of the text.
        if (text.len > max_patterns) return it.failCode("ZTCL TYPESET SIZE", "the text of -patterns is larger than 1 MiB", .{});
        try charge(it, 1 + text.len / 8);
        const gpa = it.heap.backing;
        const copy = try gpa.dupe(u8, text);
        errdefer gpa.free(copy);
        const h = try hyph.Hyphenator.initText(gpa, text);
        if (s.own) |*o| {
            o.hy.deinit();
            gpa.free(o.text);
        }
        s.own = .{ .text = copy, .hy = h };
    }
    const h = &s.own.?.hy;
    h.left_min = if (known) |k| hyph.langs[k].left_min else 2;
    h.right_min = if (known) |k| hyph.langs[k].right_min else 2;
    return h;
}

fn charge(it: *Interp, units: u64) Error!void {
    if (units == 0) return;
    try it.spendUnits(units);
}

fn lookupHandle(it: *Interp, v: Value) Error!struct { h: Handle, index: usize } {
    const name = try it.str(v);
    const s = try state(it);
    if (std.mem.startsWith(u8, name, "pdf")) {
        if (std.fmt.parseInt(usize, name[3..], 10)) |i| {
            if (i < s.docs.items.len) if (s.docs.items[i]) |h| return .{ .h = h, .index = i };
        } else |_| {}
    }
    return it.failCode("ZTCL PDF HANDLE", "can not find document \"{s}\"", .{name});
}

/// A document of `create` that is not in the form of a file.
fn lookup(it: *Interp, v: Value) Error!*pdf.Doc {
    return switch ((try lookupHandle(it, v)).h) {
        .write => |d| d,
        .read => readOnly(it, v),
    };
}

fn readOnly(it: *Interp, v: Value) Error {
    return it.failCode("ZTCL PDF READONLY", "the document \"{s}\" is in the form of a file, and the command needs a document of create that no command of open changed", .{try it.str(v)});
}

/// A document in the form of a file, with what its layer drew in its
/// objects. A document of `create` takes the form of a file here.
fn lookupRead(it: *Interp, v: Value) Error!*reader.Document {
    const found = try lookupHandle(it, v);
    const r = switch (found.h) {
        .read => |r| r,
        .write => |d| blk: {
            const doc = d.toDocument() catch |e| return docError(it, e);
            const r: Read = .{ .doc = doc, .layer = d };
            (try state(it)).docs.items[found.index] = .{ .read = r };
            break :blk r;
        },
    };
    if (r.layer) |l| l.flushInto(r.doc) catch |e| return docError(it, e);
    return r.doc;
}

/// The document of a handle of `ztcl::pdf`, in the form of a file, for
/// a host that reads it from Zig, such as the canvas item of ztk that
/// draws a page. It is valid until the next command on the handle.
pub fn readDocument(it: *Interp, v: Value) Error!*reader.Document {
    return lookupRead(it, v);
}

/// The document that a command that draws draws on: a document of
/// `create`, or the layer of a document in the form of a file, with
/// the pages of the file.
fn lookupDraw(it: *Interp, v: Value) Error!*pdf.Doc {
    const found = try lookupHandle(it, v);
    switch (found.h) {
        .write => |d| return d,
        .read => |r| {
            const l = r.layer orelse blk: {
                const gpa = it.heap.backing;
                const l = try gpa.create(pdf.Doc);
                l.* = pdf.Doc.init(gpa);
                l.nextLayerNames();
                (try state(it)).docs.items[found.index].?.read.layer = l;
                break :blk l;
            };
            l.syncPages(r.doc) catch |e| return docError(it, e);
            return l;
        },
    }
}

/// The index of a page to draw on. A page of a file whose object has no
/// number of its own can not take a layer.
fn drawPage(it: *Interp, d: *pdf.Doc, v: Value) Error!u32 {
    const pg = try index(it, v, d.pages.items.len, "page");
    if (d.prefix.len > 0 and d.pages.items[pg].ref == null) return it.failCode("ZTCL PDF PAGE", "the page {d} is not an object of its own in the file, so it takes no drawing", .{pg});
    return pg;
}

fn num(it: *Interp, v: Value) Error!f32 {
    const n = v.asNumber() orelse return it.fail("expected number but got \"{s}\"", .{try it.str(v)});
    const d: f64 = switch (n) {
        .int => |i| @floatFromInt(i),
        .double => |x| x,
        else => unreachable,
    };
    if (!std.math.isFinite(d) or @abs(d) > 1e7) {
        // A huge number in the short form of an exponent, not 300 digits.
        if (@abs(d) < 1e15) return it.failCode("ZTCL PDF NUMBER", "the number {d} is outside the range of a PDF", .{d});
        return it.failCode("ZTCL PDF NUMBER", "the number {e} is outside the range of a PDF", .{d});
    }
    return @floatCast(d);
}

/// `x` as a double with the digits of the 32-bit number: the shortest
/// decimal text that reads back as `x`. A plain widening shows 10.24 as
/// 10.239999771118164.
fn short(x: f32) Value {
    var buf: [64]u8 = undefined;
    const text = std.fmt.bufPrint(&buf, "{e}", .{x}) catch return .{ .double = x };
    return .{ .double = std.fmt.parseFloat(f64, text) catch x };
}

fn index(it: *Interp, v: Value, count: usize, what: []const u8) Error!u32 {
    const i = try it.int(v);
    if (i < 0 or i >= count) return it.failCode("ZTCL PDF INDEX", "there is no {s} {d}", .{ what, i });
    return @intCast(i);
}

fn color(it: *Interp, v: Value) Error!pdf.Rgb {
    const items = try it.list(v);
    if (items.len != 3) return it.failCode("ZTCL PDF COLOR", "a color is a list of 3 numbers from 0 to 1", .{});
    var c: pdf.Rgb = undefined;
    for (items, 0..) |x, i| {
        c[i] = try num(it, x);
        if (!(c[i] >= 0 and c[i] <= 1)) return it.failCode("ZTCL PDF COLOR", "a color is a list of 3 numbers from 0 to 1", .{});
    }
    return c;
}

/// A boolean of Tcl: a number, or a word such as `no` or `true`.
fn boolean(it: *Interp, v: Value) Error!bool {
    return @import("../expr.zig").truthy(it, v);
}

/// The blend modes of `-blend`, in the order of `pdf.blend_modes`: the
/// names of `mix-blend-mode` of CSS.
const blend_names = [_][]const u8{ "normal", "multiply", "screen", "overlay", "darken", "lighten", "color-dodge", "color-burn", "hard-light", "soft-light", "difference", "exclusion", "hue", "saturation", "color", "luminosity" };

/// The index of the word `v` in `names`.
fn word(it: *Interp, v: Value, comptime what: []const u8, comptime names: []const []const u8) Error!u32 {
    const w = try it.str(v);
    for (names, 0..) |n, i| if (std.mem.eql(u8, w, n)) return @intCast(i);
    return it.failWord("TCL LOOKUP INDEX " ++ what, w, "bad " ++ what ++ " \"{s}\": must be {s}", .{ w, comptime blk: {
        var list: []const u8 = "";
        for (names, 0..) |n, i| list = list ++ (if (i == 0) "" else if (i + 1 == names.len) (if (names.len == 2) " or " else ", or ") else ", ") ++ n;
        break :blk list;
    } });
}

fn opacity(it: *Interp, v: Value) Error!f32 {
    const a = try num(it, v);
    if (!(a >= 0 and a <= 1)) return it.failCode("ZTCL PDF NUMBER", "an opacity is a number from 0 to 1", .{});
    return a;
}

/// The PDF path operators of the SVG path data `v`. The caller frees
/// them.
fn pathOps(it: *Interp, v: Value) Error![]u8 {
    const gpa = it.heap.backing;
    const data = try it.str(v);
    try charge(it, 1 + data.len / 64);
    var buf: std.ArrayList(u8) = .empty;
    errdefer buf.deinit(gpa);
    var at: usize = 0;
    pathdata.toPdf(gpa, &buf, data, pathdata.identity, &at) catch |e| return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.BadPath => it.failCode("ZTCL PDF PATH", "the path data is not valid at index {d}", .{at}),
        error.Range => it.failCode("ZTCL PDF NUMBER", "a number of the path data at index {d} is outside the range of a PDF", .{at}),
    };
    return buf.toOwnedSlice(gpa);
}

fn docError(it: *Interp, e: anyerror) Error {
    return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.BadFont => it.failCode("ZTCL PDF FONT", "the font is not a valid TrueType font", .{}),
        // A font: `image` gives the message of an image before this.
        error.Unsupported => it.failCode("ZTCL PDF UNSUPPORTED", "the font has a form that ztcl::pdf does not read (CFF outlines or a font collection)", .{}),
        error.BadAxis => it.failCode("ZTCL PDF AXIS", "an axis of -axes is not an axis of the font", .{}),
        error.BadImage => it.failCode("ZTCL PDF IMAGE", "the image is not a valid PNG or JPEG file", .{}),
        error.BadDest => it.failCode("ZTCL PDF DEST", "a link names a target that the document does not have", .{}),
        error.BadPage => it.failCode("ZTCL PDF INDEX", "there is no such page", .{}),
        error.OpenGroup => it.failCode("ZTCL PDF STATE", "a page has a group or a mask with no end", .{}),
        error.TooMuchWork => it.fail("compute limit reached", .{}),
        else => it.fail("ztcl::pdf: {s}", .{@errorName(e)}),
    };
}

fn bytesArg(it: *Interp, v: Value) Error![]const u8 {
    const b = try more.bytesOf(it, v);
    if (b.len > max_bytes) return it.failCode("ZTCL PDF SIZE", "the data has more than 64 MiB", .{});
    try charge(it, b.len / 4096);
    return b;
}

/// Reads `-name value` options from `argv`. Returns the value of each
/// name in `names`, or null.
fn options(it: *Interp, argv: []const Value, comptime names: []const []const u8, comptime usage: []const u8) Error![names.len]?Value {
    var out: [names.len]?Value = @splat(null);
    var i: usize = 0;
    outer: while (i < argv.len) : (i += 2) {
        const k = try it.str(argv[i]);
        inline for (names, 0..) |n, j| {
            if (std.mem.eql(u8, k, n)) {
                if (i + 1 >= argv.len) return it.wrongArgs(usage);
                out[j] = argv[i + 1];
                continue :outer;
            }
        }
        return it.failWord("TCL LOOKUP INDEX option", k, "unknown option \"{s}\": the options are {s}", .{ k, comptime blk: {
            var s: []const u8 = "";
            for (names, 0..) |n, j| s = s ++ (if (j == 0) "" else ", ") ++ n;
            break :blk s;
        } });
    }
    return out;
}

const pdf_usage = "ztcl::pdf create|open|font|page|text|measure|rect|line|path|save|restore|transform|clip|shading|group|mask|image|place|link|dest|outline|info|bytes|pages|pageinfo|status|get|stream|extract|display|search|set|new|insert|remove|move|pageset|metadata|annotations|annotate|annotset|annotdelete|delete ?arg ...?";

/// The subcommands of `ztcl::pdf`, in the order of the message of an
/// unknown one.
const pdf_subs = [_][]const u8{ "annotate", "annotations", "annotdelete", "annotset", "bytes", "clip", "create", "delete", "dest", "display", "extract", "font", "get", "group", "image", "info", "insert", "line", "link", "mask", "measure", "metadata", "move", "new", "open", "outline", "page", "pageinfo", "pages", "pageset", "path", "place", "rect", "remove", "restore", "save", "search", "set", "shading", "status", "stream", "text", "transform" };

/// The subcommands that draw, on a document of `create` or on the layer
/// of a document in the form of a file.
const draw_subs = std.StaticStringMap(void).initComptime(.{
    .{"font"},  .{"page"},    .{"text"},      .{"measure"}, .{"rect"},    .{"line"},
    .{"image"}, .{"place"},   .{"link"},      .{"dest"},    .{"outline"}, .{"path"},
    .{"save"},  .{"restore"}, .{"transform"}, .{"clip"},    .{"shading"}, .{"group"},
    .{"mask"},
});

/// The subcommands of a document in the form of a file. A document of
/// `create` takes that form at the first one.
const read_only_subs = std.StaticStringMap(void).initComptime(.{
    .{"status"},      .{"get"},      .{"stream"},   .{"pageinfo"},    .{"extract"}, .{"search"},   .{"display"},
    .{"set"},         .{"new"},      .{"remove"},   .{"move"},        .{"pageset"}, .{"metadata"}, .{"insert"},
    .{"annotations"}, .{"annotate"}, .{"annotset"}, .{"annotdelete"},
});

fn pdfCmd(it: *Interp, argv: []const Value, _: ?*interp.Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs(pdf_usage);
    const sub = try it.str(argv[1]);
    // The name of the subcommand is checked before the count of
    // arguments and the handle.
    for (pdf_subs) |name| {
        if (std.mem.eql(u8, sub, name)) break;
    } else return it.failWord("TCL LOOKUP SUBCOMMAND", sub, "unknown subcommand \"{s}\": must be {s}", .{ sub, comptime blk: {
        var list: []const u8 = "";
        for (pdf_subs, 0..) |name, i| list = list ++ (if (i == 0) "" else if (i + 1 == pdf_subs.len) ", or " else ", ") ++ name;
        break :blk list;
    } });
    const s = try state(it);
    const gpa = it.heap.backing;
    if (std.mem.eql(u8, sub, "create")) {
        const o = try options(it, argv[2..], &.{"-compress"}, "ztcl::pdf create ?-compress bool?");
        const compress = if (o[0]) |v| try boolean(it, v) else true;
        const d = try gpa.create(pdf.Doc);
        d.* = pdf.Doc.init(gpa);
        d.compress = compress;
        s.docs.append(gpa, .{ .write = d }) catch |e| {
            gpa.destroy(d);
            return e;
        };
        return .{ .str = try std.fmt.allocPrint(it.alloc(), "pdf{d}", .{s.docs.items.len - 1}) };
    }
    if (std.mem.eql(u8, sub, "open")) {
        const d = try readcmd.open(it, gpa, argv);
        s.docs.append(gpa, .{ .read = .{ .doc = d } }) catch |e| {
            d.deinit();
            return e;
        };
        return .{ .str = try std.fmt.allocPrint(it.alloc(), "pdf{d}", .{s.docs.items.len - 1}) };
    }
    if (argv.len < 3) return it.wrongArgs(pdf_usage);
    const found = try lookupHandle(it, argv[2]);
    if (std.mem.eql(u8, sub, "delete")) {
        if (argv.len != 3) return it.wrongArgs("ztcl::pdf delete doc");
        switch (found.h) {
            .write => |p| {
                p.deinit();
                gpa.destroy(p);
            },
            .read => |r| r.deinit(gpa),
        }
        s.docs.items[found.index] = null;
        return Value.empty;
    }
    // A command of open, on any document but the source of insert.
    if (!draw_subs.has(sub) and (found.h == .read or read_only_subs.has(sub))) {
        const rd = try lookupRead(it, argv[2]);
        if (std.mem.eql(u8, sub, "status")) {
            if (argv.len != 3) return it.wrongArgs("ztcl::pdf status doc");
            return readcmd.status(it, rd);
        }
        if (std.mem.eql(u8, sub, "get")) return readcmd.get(it, rd, argv);
        if (std.mem.eql(u8, sub, "stream")) return readcmd.stream(it, rd, argv);
        if (std.mem.eql(u8, sub, "pageinfo")) return readcmd.pageinfo(it, rd, argv);
        if (std.mem.eql(u8, sub, "pages")) {
            if (argv.len != 3) return it.wrongArgs("ztcl::pdf pages doc");
            return readcmd.pageCount(it, rd);
        }
        if (std.mem.eql(u8, sub, "info")) return readcmd.info(it, rd, argv);
        if (std.mem.eql(u8, sub, "extract")) return readcmd.extract(it, gpa, rd, argv);
        if (std.mem.eql(u8, sub, "display")) return readcmd.display(it, gpa, rd, argv);
        if (std.mem.eql(u8, sub, "search")) return readcmd.search(it, gpa, rd, argv);
        if (std.mem.eql(u8, sub, "set")) return readcmd.set(it, rd, argv);
        if (std.mem.eql(u8, sub, "new")) return readcmd.new(it, rd, argv);
        if (std.mem.eql(u8, sub, "bytes")) return readcmd.save(it, gpa, rd, argv);
        if (std.mem.eql(u8, sub, "remove")) return readcmd.remove(it, rd, argv);
        if (std.mem.eql(u8, sub, "move")) return readcmd.move(it, rd, argv);
        if (std.mem.eql(u8, sub, "pageset")) return readcmd.pageset(it, rd, argv);
        if (std.mem.eql(u8, sub, "metadata")) return readcmd.metadata(it, rd, argv);
        if (std.mem.eql(u8, sub, "annotations")) return readcmd.annotations(it, rd, argv);
        if (std.mem.eql(u8, sub, "annotate")) return readcmd.annotate(it, rd, argv);
        if (std.mem.eql(u8, sub, "annotset")) return readcmd.annotset(it, rd, argv);
        if (std.mem.eql(u8, sub, "annotdelete")) return readcmd.annotdelete(it, rd, argv);
        if (std.mem.eql(u8, sub, "insert")) {
            if (argv.len != 5 and argv.len != 6) return it.wrongArgs("ztcl::pdf insert doc at source ?pages?");
            return readcmd.insert(it, rd, try lookupRead(it, argv[4]), argv);
        }
    }
    const d = try lookupDraw(it, argv[2]);
    const file = d.prefix.len > 0;
    if (std.mem.eql(u8, sub, "font")) {
        const usage = "ztcl::pdf font doc bytes ?-axes list?";
        if (argv.len != 4 and argv.len != 6) return it.wrongArgs(usage);
        const opts = try options(it, argv[4..], &.{"-axes"}, usage);
        var axes: [16]pdf.vary.Axis = undefined;
        var n_axes: usize = 0;
        if (opts[0]) |list| {
            const items = try it.list(list);
            if (items.len % 2 != 0) return it.failCode("ZTCL PDF AXIS", "the axes are a list of tags and values, such as {{wght 700}}", .{});
            if (items.len / 2 > axes.len) return it.failCode("ZTCL PDF AXIS", "a font has at most 16 axes", .{});
            var k: usize = 0;
            while (k < items.len) : (k += 2) {
                const tag = try it.str(items[k]);
                if (tag.len == 0 or tag.len > 4) return it.failCode("ZTCL PDF AXIS", "an axis tag has 1 to 4 characters: \"{s}\"", .{tag});
                var tg: [4]u8 = @splat(' ');
                @memcpy(tg[0..tag.len], tag);
                axes[n_axes] = .{ .tag = tg, .value = try num(it, items[k + 1]) };
                n_axes += 1;
            }
        }
        const id = d.addFontInstance(try bytesArg(it, argv[3]), axes[0..n_axes]) catch |e| return docError(it, e);
        return .{ .int = id };
    }
    if (std.mem.eql(u8, sub, "page")) {
        if (argv.len != 3 and argv.len != 5) return it.wrongArgs("ztcl::pdf page doc ?width height?");
        if (d.pages.items.len >= max_pages) return it.failCode("ZTCL PDF SIZE", "a document has at most 100,000 pages", .{});
        const w: f32 = if (argv.len == 5) try num(it, argv[3]) else 595.276;
        const h: f32 = if (argv.len == 5) try num(it, argv[4]) else 841.89;
        if (w < 1 or h < 1 or w > 14400 or h > 14400) return it.failCode("ZTCL PDF NUMBER", "a page side is from 1 to 14400 points", .{});
        if (file) {
            const doc = (try lookupHandle(it, argv[2])).h.read.doc;
            _ = reader.edit.addPage(doc, w, h) catch |e| return readcmd.editError(it, e);
            d.syncPages(doc) catch |e| return docError(it, e);
            return .{ .int = @intCast(d.pages.items.len - 1) };
        }
        return .{ .int = d.addPage(w, h) catch |e| return docError(it, e) };
    }
    if (std.mem.eql(u8, sub, "text")) {
        const usage = "ztcl::pdf text doc page font size x y string ?-color rgb? ?-ligatures bool?";
        if (argv.len < 9) return it.wrongArgs(usage);
        const o = try options(it, argv[9..], &.{ "-color", "-ligatures" }, usage);
        const pg = try drawPage(it, d, argv[3]);
        const f = try index(it, argv[4], d.fonts.items.len, "font");
        const text = try it.str(argv[8]);
        try charge(it, 1 + text.len / 256);
        const w = d.text(pg, f, try num(it, argv[5]), try num(it, argv[6]), try num(it, argv[7]), text, if (o[0]) |c| try color(it, c) else .{ 0, 0, 0 }, if (o[1]) |l| try boolean(it, l) else true) catch |e| return docError(it, e);
        return short(w);
    }
    if (std.mem.eql(u8, sub, "measure")) {
        if (argv.len != 6) return it.wrongArgs("ztcl::pdf measure doc font size string");
        const f = try index(it, argv[3], d.fonts.items.len, "font");
        const text = try it.str(argv[5]);
        try charge(it, 1 + text.len / 256);
        const ft = d.font(f);
        const g = ft.shape(gpa, text, true) catch return error.OutOfMemory;
        defer gpa.free(g);
        var w: i64 = 0;
        for (g) |x| w += x.advance;
        return .{ .double = @as(f64, @floatFromInt(w)) * (try num(it, argv[4])) / ft.unitsPerEm() };
    }
    if (std.mem.eql(u8, sub, "rect")) {
        const usage = "ztcl::pdf rect doc page x y width height ?-fill rgb?";
        if (argv.len < 8) return it.wrongArgs(usage);
        const o = try options(it, argv[8..], &.{"-fill"}, usage);
        const pg = try drawPage(it, d, argv[3]);
        d.rect(pg, try num(it, argv[4]), try num(it, argv[5]), try num(it, argv[6]), try num(it, argv[7]), if (o[0]) |c| try color(it, c) else .{ 0, 0, 0 }) catch |e| return docError(it, e);
        return Value.empty;
    }
    if (std.mem.eql(u8, sub, "line")) {
        const usage = "ztcl::pdf line doc page x0 y0 x1 y1 ?-width w? ?-color rgb?";
        if (argv.len < 8) return it.wrongArgs(usage);
        const o = try options(it, argv[8..], &.{ "-width", "-color" }, usage);
        const pg = try drawPage(it, d, argv[3]);
        const width: f32 = if (o[0]) |v| try num(it, v) else 1;
        if (!(width >= 0)) return it.failCode("ZTCL PDF NUMBER", "a line width is 0 or more", .{});
        d.line(pg, try num(it, argv[4]), try num(it, argv[5]), try num(it, argv[6]), try num(it, argv[7]), width, if (o[1]) |c| try color(it, c) else .{ 0, 0, 0 }) catch |e| return docError(it, e);
        return Value.empty;
    }
    if (std.mem.eql(u8, sub, "path")) {
        const usage = "ztcl::pdf path doc page data ?-fill rgb? ?-stroke rgb? ?-width w? ?-cap butt|round|square? ?-join miter|round|bevel? ?-miter limit? ?-dash list? ?-dashoffset n? ?-rule nonzero|evenodd? ?-opacity a? ?-fillopacity a? ?-strokeopacity a? ?-blend mode? ?-paint shading?";
        if (argv.len < 5) return it.wrongArgs(usage);
        const o = try options(it, argv[5..], &.{ "-fill", "-stroke", "-width", "-cap", "-join", "-miter", "-dash", "-dashoffset", "-rule", "-opacity", "-fillopacity", "-strokeopacity", "-blend", "-paint" }, usage);
        const pg = try drawPage(it, d, argv[3]);
        var st: pdf.PathStyle = .{};
        if (o[0]) |v| st.fill = try color(it, v);
        if (o[1]) |v| st.stroke = try color(it, v);
        if (o[2]) |v| {
            st.width = try num(it, v);
            if (!(st.width.? >= 0)) return it.failCode("ZTCL PDF NUMBER", "a line width is 0 or more", .{});
        }
        if (o[3]) |v| st.cap = @fromBackingInt(@intCast(try word(it, v, "cap", &.{ "butt", "round", "square" })));
        if (o[4]) |v| st.join = @fromBackingInt(@intCast(try word(it, v, "join", &.{ "miter", "round", "bevel" })));
        if (o[5]) |v| {
            st.miter = try num(it, v);
            if (!(st.miter.? >= 1)) return it.failCode("ZTCL PDF NUMBER", "a miter limit is 1 or more", .{});
        }
        var dash: [16]f32 = undefined;
        if (o[6]) |v| {
            const items = try it.list(v);
            if (items.len > dash.len) return it.failCode("ZTCL PDF DASH", "a dash is a list of at most 16 lengths of 0 or more, not all 0", .{});
            var sum: f32 = 0;
            for (items, 0..) |x, i| {
                dash[i] = try num(it, x);
                if (!(dash[i] >= 0)) return it.failCode("ZTCL PDF DASH", "a dash is a list of at most 16 lengths of 0 or more, not all 0", .{});
                sum += dash[i];
            }
            if (items.len > 0 and sum == 0) return it.failCode("ZTCL PDF DASH", "a dash is a list of at most 16 lengths of 0 or more, not all 0", .{});
            st.dash = dash[0..items.len];
        }
        if (o[7]) |v| st.dash_phase = try num(it, v);
        if (o[8]) |v| st.evenodd = try word(it, v, "rule", &.{ "nonzero", "evenodd" }) == 1;
        if (o[9]) |v| {
            const a = try opacity(it, v);
            st.fill_opacity = a;
            st.stroke_opacity = a;
        }
        if (o[10]) |v| st.fill_opacity = try opacity(it, v);
        if (o[11]) |v| st.stroke_opacity = try opacity(it, v);
        if (o[12]) |v| st.blend = @intCast(try word(it, v, "blend", &blend_names));
        if (o[13]) |v| st.paint = try index(it, v, d.shadings.items.len, "shading");
        const ops = try pathOps(it, argv[4]);
        defer gpa.free(ops);
        if (ops.len > 0) d.path(pg, ops, st) catch |e| return docError(it, e);
        return Value.empty;
    }
    if (std.mem.eql(u8, sub, "save") or std.mem.eql(u8, sub, "restore")) {
        if (argv.len != 4) return if (sub[0] == 's') it.wrongArgs("ztcl::pdf save doc page") else it.wrongArgs("ztcl::pdf restore doc page");
        const pg = try drawPage(it, d, argv[3]);
        (if (sub[0] == 's') d.save(pg) else d.restore(pg)) catch |e| return switch (e) {
            error.NoSave => it.failCode("ZTCL PDF STATE", "the page {d} has no save to restore", .{pg}),
            else => docError(it, e),
        };
        return Value.empty;
    }
    if (std.mem.eql(u8, sub, "transform")) {
        if (argv.len != 5) return it.wrongArgs("ztcl::pdf transform doc page matrix");
        const pg = try drawPage(it, d, argv[3]);
        const items = try it.list(argv[4]);
        if (items.len != 6) return it.failCode("ZTCL PDF MATRIX", "a matrix is a list of 6 numbers: a b c d e f", .{});
        var m: [6]f32 = undefined;
        for (items, 0..) |x, i| m[i] = try num(it, x);
        d.transform(pg, m) catch |e| return docError(it, e);
        return Value.empty;
    }
    if (std.mem.eql(u8, sub, "shading")) {
        const usage = "ztcl::pdf shading doc ?-type linear|radial? -coords list -stops list ?-extend list?";
        if (argv.len < 7) return it.wrongArgs(usage);
        const o = try options(it, argv[3..], &.{ "-type", "-coords", "-stops", "-extend" }, usage);
        const radial = if (o[0]) |v| try word(it, v, "type", &.{ "linear", "radial" }) == 1 else false;
        const cv = o[1] orelse return it.failCode("ZTCL PDF SHADING", "a shading needs -coords and -stops", .{});
        const sv = o[2] orelse return it.failCode("ZTCL PDF SHADING", "a shading needs -coords and -stops", .{});
        const items = try it.list(cv);
        const n: usize = if (radial) 6 else 4;
        if (items.len != n) return if (radial)
            it.failCode("ZTCL PDF SHADING", "the -coords of a radial shading are x0 y0 r0 x1 y1 r1", .{})
        else
            it.failCode("ZTCL PDF SHADING", "the -coords of a linear shading are x0 y0 x1 y1", .{});
        var coords: [6]f32 = @splat(0);
        for (items, 0..) |x, i| coords[i] = try num(it, x);
        if (radial and !(coords[2] >= 0 and coords[5] >= 0)) return it.failCode("ZTCL PDF SHADING", "a radius is 0 or more", .{});
        const stop_msg = "-stops is a list of an offset from 0 to 1 and a color for each stop, from 1 to 64 stops, with offsets in order";
        const sl = try it.list(sv);
        if (sl.len == 0 or sl.len % 2 != 0 or sl.len > 128) return it.failCode("ZTCL PDF SHADING", stop_msg, .{});
        var stops: [64]pdf.Stop = undefined;
        for (0..sl.len / 2) |k| {
            const off = try num(it, sl[2 * k]);
            if (!(off >= 0 and off <= 1) or (k > 0 and off < stops[k - 1].offset)) return it.failCode("ZTCL PDF SHADING", stop_msg, .{});
            stops[k] = .{ .offset = off, .color = try color(it, sl[2 * k + 1]) };
        }
        var extend: [2]bool = .{ true, true };
        if (o[3]) |v| {
            const e = try it.list(v);
            if (e.len != 2) return it.failCode("ZTCL PDF SHADING", "-extend is a list of 2 booleans: before the start and after the end", .{});
            extend = .{ try boolean(it, e[0]), try boolean(it, e[1]) };
        }
        const id = d.addShading(radial, coords, stops[0 .. sl.len / 2], extend) catch |e| return docError(it, e);
        return .{ .int = id };
    }
    if (std.mem.eql(u8, sub, "group") or std.mem.eql(u8, sub, "mask")) {
        const mask = sub[0] == 'm';
        const mask_usage = "ztcl::pdf mask doc page begin|end ?-type luminosity|alpha?";
        const group_usage = "ztcl::pdf group doc page begin|end ?-opacity a? ?-blend mode?";
        if (argv.len < 5) return if (mask) it.wrongArgs(mask_usage) else it.wrongArgs(group_usage);
        const pg = try drawPage(it, d, argv[3]);
        const which = try word(it, argv[4], "action", &.{ "begin", "end" });
        if (which == 1) {
            if (argv.len != 5) return if (mask) it.wrongArgs(mask_usage) else it.wrongArgs(group_usage);
            d.end(pg, mask) catch |e| return switch (e) {
                error.NoGroup => it.failCode("ZTCL PDF STATE", "the page {d} has no {s} to end", .{ pg, sub }),
                else => docError(it, e),
            };
            return Value.empty;
        }
        if (mask) {
            const o = try options(it, argv[5..], &.{"-type"}, mask_usage);
            const alpha = if (o[0]) |v| try word(it, v, "type", &.{ "luminosity", "alpha" }) == 1 else false;
            d.begin(pg, true, null, null, alpha) catch |e| return docError(it, e);
        } else {
            const o = try options(it, argv[5..], &.{ "-opacity", "-blend" }, group_usage);
            const op: ?f32 = if (o[0]) |v| try opacity(it, v) else null;
            const bl: ?u8 = if (o[1]) |v| @intCast(try word(it, v, "blend", &blend_names)) else null;
            d.begin(pg, false, op, bl, false) catch |e| return docError(it, e);
        }
        return Value.empty;
    }
    if (std.mem.eql(u8, sub, "clip")) {
        const usage = "ztcl::pdf clip doc page data ?-rule nonzero|evenodd?";
        if (argv.len < 5) return it.wrongArgs(usage);
        const o = try options(it, argv[5..], &.{"-rule"}, usage);
        const pg = try drawPage(it, d, argv[3]);
        const evenodd = if (o[0]) |v| try word(it, v, "rule", &.{ "nonzero", "evenodd" }) == 1 else false;
        const ops = try pathOps(it, argv[4]);
        defer gpa.free(ops);
        // An empty path clips all.
        d.clip(pg, if (ops.len > 0) ops else "0 0 m\n", evenodd) catch |e| return docError(it, e);
        return Value.empty;
    }
    if (std.mem.eql(u8, sub, "image")) {
        if (argv.len != 4) return it.wrongArgs("ztcl::pdf image doc bytes");
        const id = d.addImage(try bytesArg(it, argv[3])) catch |e| return switch (e) {
            error.Unsupported => it.failCode("ZTCL PDF UNSUPPORTED", "the image has a form that ztcl::pdf does not read (an interlaced PNG, or a PNG with a bit depth other than 8)", .{}),
            else => docError(it, e),
        };
        const sz = d.imageSize(id);
        return value.wrapList(it.alloc(), try it.alloc().dupe(Value, &.{ .{ .int = id }, .{ .int = sz[0] }, .{ .int = sz[1] } }));
    }
    if (std.mem.eql(u8, sub, "place")) {
        if (argv.len != 9) return it.wrongArgs("ztcl::pdf place doc page image x y width height");
        const pg = try drawPage(it, d, argv[3]);
        const im = try index(it, argv[4], d.images.items.len, "image");
        d.image(pg, im, try num(it, argv[5]), try num(it, argv[6]), try num(it, argv[7]), try num(it, argv[8])) catch |e| return docError(it, e);
        return Value.empty;
    }
    if (std.mem.eql(u8, sub, "link")) {
        const usage = "ztcl::pdf link doc page x0 y0 x1 y1 -uri url|-dest name";
        if (argv.len != 10) return it.wrongArgs(usage);
        const pg = try drawPage(it, d, argv[3]);
        const r = [4]f32{ try num(it, argv[4]), try num(it, argv[5]), try num(it, argv[6]), try num(it, argv[7]) };
        const kind = try it.str(argv[8]);
        const target = try it.str(argv[9]);
        if (std.mem.eql(u8, kind, "-uri")) {
            d.link(pg, r, target, null) catch |e| return docError(it, e);
        } else if (std.mem.eql(u8, kind, "-dest")) {
            if (file) return readOnly(it, argv[2]);
            d.link(pg, r, null, target) catch |e| return docError(it, e);
        } else return it.wrongArgs(usage);
        return Value.empty;
    }
    if (std.mem.eql(u8, sub, "dest")) {
        if (argv.len != 7) return it.wrongArgs("ztcl::pdf dest doc name page x y");
        if (file) return readOnly(it, argv[2]);
        const pg = try index(it, argv[4], d.pages.items.len, "page");
        d.addDest(try it.str(argv[3]), pg, try num(it, argv[5]), try num(it, argv[6])) catch |e| return docError(it, e);
        return Value.empty;
    }
    if (std.mem.eql(u8, sub, "outline")) {
        if (argv.len != 7) return it.wrongArgs("ztcl::pdf outline doc title level page y");
        if (file) return readOnly(it, argv[2]);
        const lv = try it.int(argv[4]);
        if (lv < 1 or lv > 16) return it.failCode("ZTCL PDF INDEX", "the level {d} is outside 1 to 16", .{lv});
        const pg = try index(it, argv[5], d.pages.items.len, "page");
        d.addOutline(try it.str(argv[3]), @intCast(lv), pg, try num(it, argv[6])) catch |e| return docError(it, e);
        return Value.empty;
    }
    if (std.mem.eql(u8, sub, "info")) {
        if (argv.len != 5) return it.wrongArgs("ztcl::pdf info doc key value");
        const k = try it.str(argv[3]);
        for (pdf.Doc.info_keys, 0..) |name, i| {
            if (std.ascii.eqlIgnoreCase(name, k)) {
                d.setInfo(i, try it.str(argv[4])) catch |e| return docError(it, e);
                return Value.empty;
            }
        }
        return it.failWord("TCL LOOKUP INDEX key", k, "unknown key \"{s}\": the keys are Title, Author, Subject, and Keywords", .{k});
    }
    if (std.mem.eql(u8, sub, "bytes")) {
        const usage = "ztcl::pdf bytes doc ?-encrypt aes256|aes128? ?-password text? ?-ownerpassword text? ?-permissions list? ?-objectstreams bool?";
        if (argv.len % 2 == 0) return it.wrongArgs(usage);
        // -objectstreams, and the options of the encryption.
        var rest: std.ArrayList(Value) = .empty;
        var object_streams = false;
        var i: usize = 3;
        while (i < argv.len) : (i += 2) {
            if (std.mem.eql(u8, try it.str(argv[i]), "-objectstreams")) {
                object_streams = try boolean(it, argv[i + 1]);
            } else try rest.appendSlice(it.alloc(), argv[i .. i + 2]);
        }
        const enc = try encryptOptions(it, rest.items);
        const b = d.writeOpts(enc, object_streams) catch |e| return docError(it, e);
        defer gpa.free(b);
        try charge(it, b.len / 4096);
        return more.bytesValue(it, try it.alloc().dupe(u8, b));
    }
    if (std.mem.eql(u8, sub, "pages")) {
        if (argv.len != 3) return it.wrongArgs("ztcl::pdf pages doc");
        return .{ .int = @intCast(d.pages.items.len) };
    }
    unreachable;
}

/// The result of `script`, or the message and the `-errorcode` of its
/// error as `message | code`.
fn pdfOutcome(it: *Interp, script: []const u8) ![]const u8 {
    try it.setVar("script", .{ .str = script });
    return it.str(try it.eval("if {[catch $script m o]} {set m \"$m | [dict get $o -errorcode]\"}; set m"));
}

/// An interpreter with `ztcl::pdf`, the files of the host for a font of
/// the book, a document `$d` with the page `$p`, and the font `$f`.
fn pdfTestInterp(it: *Interp) !void {
    try it.init(std.testing.allocator);
    errdefer it.deinit();
    try it.allow(@backingInt(interp.Capability.channels) | @backingInt(interp.Capability.file));
    try @import("../fsroot.zig").setHost(it);
    _ = try it.eval(
        \\package require ztcl::pdf
        \\set fh [open book/fonts/SourceSerif4-Regular.ttf rb]; set bytes [read $fh]; close $fh
        \\set d [ztcl::pdf create]
        \\set p [ztcl::pdf page $d]
        \\set f [ztcl::pdf font $d $bytes]
    );
}

test "ztcl::pdf: the commands that draw draw on a file of open (#2022)" {
    var it: Interp = undefined;
    try pdfTestInterp(&it);
    defer it.deinit();
    _ = try it.eval(
        \\ztcl::pdf text $d $p $f 12 72 700 "First"
        \\set r [ztcl::pdf open [ztcl::pdf bytes $d]]
        \\set rf [ztcl::pdf font $r $bytes]
        \\ztcl::pdf text $r 0 $rf 12 72 600 "Second"
    );
    try std.testing.expectEqualStrings("First\n\nSecond", try pdfOutcome(&it, "ztcl::pdf extract $r 1"));
    // A text after a flush has a font of its own: the one before keeps
    // its glyphs.
    try std.testing.expectEqualStrings("First\n\nSecond\n\nThird", try pdfOutcome(&it, "ztcl::pdf text $r 0 $rf 12 72 500 Third; ztcl::pdf extract $r 1"));
    try std.testing.expectEqualStrings("1 1", try pdfOutcome(&it, "list [ztcl::pdf pages [ztcl::pdf open [ztcl::pdf bytes $r]]] [ztcl::pdf page $r 100 100]"));
    try std.testing.expectEqualStrings("Fourth", try pdfOutcome(&it, "ztcl::pdf text $r 1 $rf 12 10 50 Fourth; ztcl::pdf extract $r 2"));
    try std.testing.expectEqualStrings("1", try pdfOutcome(&it, "ztcl::pdf link $r 0 0 0 10 10 -uri https://example.com/; llength [ztcl::pdf get $r {Root Pages Kids 0 Annots} -plain 1]"));
    const ro = "the document \"pdf1\" is in the form of a file, and the command needs a document of create that no command of open changed | ZTCL PDF READONLY";
    try std.testing.expectEqualStrings(ro, try pdfOutcome(&it, "ztcl::pdf dest $r top 0 0 0"));
    try std.testing.expectEqualStrings(ro, try pdfOutcome(&it, "ztcl::pdf outline $r Top 1 0 0"));
    try std.testing.expectEqualStrings(ro, try pdfOutcome(&it, "ztcl::pdf link $r 0 0 0 1 1 -dest top"));
    try std.testing.expectEqualStrings("there is no page 2 | ZTCL PDF INDEX", try pdfOutcome(&it, "ztcl::pdf rect $r 2 0 0 1 1"));
}

test "ztcl::pdf: font takes a variable font and the values of its axes (#2131)" {
    var it: Interp = undefined;
    try pdfTestInterp(&it);
    defer it.deinit();
    _ = try it.eval(
        \\set fh [open src/typeset/data/vary-test.ttf rb]; set vf [read $fh]; close $fh
        \\set v0 [ztcl::pdf font $d $vf]
        \\set v1 [ztcl::pdf font $d $vf -axes {wght 900}]
        \\ztcl::pdf text $d $p $v1 12 72 700 "AB A"
    );
    // The advance of A is 600 units in the default instance and 680 at
    // `wght` 900.
    try std.testing.expectEqualStrings("12.0 13.6", try pdfOutcome(&it, "list [format %.1f [ztcl::pdf measure $d $v0 20 A]] [format %.1f [ztcl::pdf measure $d $v1 20 A]]"));
    try std.testing.expectEqualStrings("AB A", try pdfOutcome(&it, "ztcl::pdf extract [ztcl::pdf open [ztcl::pdf bytes $d]] 1"));
    try std.testing.expectEqualStrings("an axis of -axes is not an axis of the font | ZTCL PDF AXIS", try pdfOutcome(&it, "ztcl::pdf font $d $vf -axes {wdth 50}"));
    try std.testing.expectEqualStrings("an axis of -axes is not an axis of the font | ZTCL PDF AXIS", try pdfOutcome(&it, "ztcl::pdf font $d $bytes -axes {wght 700}"));
    try std.testing.expectEqualStrings("the axes are a list of tags and values, such as {wght 700} | ZTCL PDF AXIS", try pdfOutcome(&it, "ztcl::pdf font $d $vf -axes wght"));
    try std.testing.expectEqualStrings("an axis tag has 1 to 4 characters: \"weight\" | ZTCL PDF AXIS", try pdfOutcome(&it, "ztcl::pdf font $d $vf -axes {weight 700}"));
}

test "ztcl::pdf: a document of create takes the form of a file at a command of open (#2022)" {
    var it: Interp = undefined;
    try pdfTestInterp(&it);
    defer it.deinit();
    _ = try it.eval(
        \\ztcl::pdf text $d $p $f 12 72 700 "Before"
        \\ztcl::pdf outline $d Top 1 $p 700
        \\ztcl::pdf set $d {Root Lang} {string en}
        \\ztcl::pdf text $d $p $f 12 72 600 "After"
    );
    try std.testing.expectEqualStrings("Before\n\nAfter|en", try pdfOutcome(&it, "join [list [ztcl::pdf extract $d 1] [ztcl::pdf get $d {Root Lang} -plain 1]] |"));
    try std.testing.expectEqualStrings("Top", try pdfOutcome(&it, "ztcl::pdf get $d {Root Outlines First Title} -plain 1"));
    try std.testing.expectEqualStrings("the document \"pdf0\" is in the form of a file, and the command needs a document of create that no command of open changed | ZTCL PDF READONLY", try pdfOutcome(&it, "ztcl::pdf outline $d Two 1 0 0"));
    // -objectstreams for a document of create.
    try std.testing.expectEqualStrings("1 Before", try pdfOutcome(&it, "set c [ztcl::pdf create]; set cf [ztcl::pdf font $c $bytes]; ztcl::pdf text $c [ztcl::pdf page $c] $cf 12 72 700 Before; set b [ztcl::pdf bytes $c -objectstreams 1]; list [regexp ObjStm $b] [ztcl::pdf extract [ztcl::pdf open $b] 1]"));
}

test "ztcl::pdf: path, save, restore, transform, and clip write the operators of PDF (#1568)" {
    var it: Interp = undefined;
    try pdfTestInterp(&it);
    defer it.deinit();
    _ = try it.eval(
        \\proc content {doc} {
        \\    set r [ztcl::pdf open [ztcl::pdf bytes $doc]]
        \\    ztcl::pdf stream $r {Root Pages Kids 0 Contents}
        \\}
        \\set c [ztcl::pdf create -compress 0]
        \\ztcl::pdf page $c
        \\ztcl::pdf path $c 0 "M10 10 L20 10 Q30 30 10 20 Z" -fill {1 0 0} -stroke {0 0 1} -width 2 -cap round -join bevel -miter 4 -dash {3 1} -dashoffset 1 -rule evenodd -opacity 0.5 -blend multiply
        \\ztcl::pdf save $c 0
        \\ztcl::pdf transform $c 0 {1 0 0 -1 5 5}
        \\ztcl::pdf clip $c 0 "M0 0 h5 v5 z" -rule evenodd
        \\ztcl::pdf path $c 0 "M0 0 A2 2 0 0 1 4 0" -stroke {0 0 0}
        \\ztcl::pdf save $c 0
    );
    // Each save with no restore gets a Q at the end of the page.
    try std.testing.expectEqualStrings(
        \\q
        \\/GS0 gs
        \\1.000 0.000 0.000 rg
        \\0.000 0.000 1.000 RG
        \\2.000 w
        \\1 J
        \\2 j
        \\4.000 M
        \\[3.000 1.000] 1.000 d
        \\10 10 m
        \\20 10 l
        \\26.667 23.333 23.333 26.667 10 20 c
        \\h
        \\B*
        \\Q
        \\q
        \\1.00000 0.00000 0.00000 -1.00000 5.000 5.000 cm
        \\0 0 m
        \\5 0 l
        \\5 5 l
        \\h
        \\W* n
        \\q
        \\0.000 0.000 0.000 RG
        \\0 0 m
        \\0 -1.105 0.895 -2 2 -2 c
        \\3.105 -2 4 -1.105 4 0 c
        \\S
        \\Q
        \\q
        \\Q
        \\Q
        \\
    , try pdfOutcome(&it, "content $c"));
    try std.testing.expectEqualStrings("Type ExtGState ca 0.5 CA 0.5 BM Multiply", try pdfOutcome(&it, "ztcl::pdf get [ztcl::pdf open [ztcl::pdf bytes $c]] {Root Pages Kids 0 Resources ExtGState GS0} -plain 1"));
    // A path with no fill and no stroke fills in black; the same state
    // has one name; a restore closes a save.
    _ = try it.eval(
        \\set c [ztcl::pdf create -compress 0]
        \\ztcl::pdf page $c
        \\ztcl::pdf save $c 0
        \\ztcl::pdf path $c 0 "M0 0 H1 V1" -fillopacity 0.25
        \\ztcl::pdf restore $c 0
        \\ztcl::pdf path $c 0 "" 
        \\ztcl::pdf path $c 0 "M0 0 H1" -fillopacity 0.25 -strokeopacity 1
        \\ztcl::pdf path $c 0 "M0 0 H1" -fillopacity 0.25
    );
    try std.testing.expectEqualStrings("q\nq\n/GS0 gs\n0.000 0.000 0.000 rg\n0 0 m\n1 0 l\n1 1 l\nf\nQ\nQ\nq\n/GS1 gs\n0.000 0.000 0.000 rg\n0 0 m\n1 0 l\nf\nQ\nq\n/GS0 gs\n0.000 0.000 0.000 rg\n0 0 m\n1 0 l\nf\nQ\n", try pdfOutcome(&it, "content $c"));
}

test "ztcl::pdf: path and clip on a file of open, and the errors of the graphics (#1568)" {
    var it: Interp = undefined;
    try pdfTestInterp(&it);
    defer it.deinit();
    _ = try it.eval(
        \\ztcl::pdf path $d $p "M0 0 H10 V10 Z" -opacity 0.5
        \\set r [ztcl::pdf open [ztcl::pdf bytes $d]]
        \\ztcl::pdf save $r 0
        \\ztcl::pdf path $r 0 "M0 0 H10 V10 Z" -blend screen
    );
    // The new state takes the name of the layer, next to the old one.
    try std.testing.expectEqualStrings("GS0 Ztcl1RGS0", try pdfOutcome(&it, "set b [ztcl::pdf open [ztcl::pdf bytes $r]]; lsort [dict keys [ztcl::pdf get $b {Root Pages Kids 0 Resources ExtGState} -plain 1]]"));
    try std.testing.expectEqualStrings("Q\n", try pdfOutcome(&it, "string range [ztcl::pdf stream $b {Root Pages Kids 0 Contents 2}] end-1 end"));
    const cases = [_][2][]const u8{
        .{ "ztcl::pdf path $d $p {M0 0 L1}", "the path data is not valid at index 7 | ZTCL PDF PATH" },
        .{ "ztcl::pdf path $d $p {L1 1}", "the path data is not valid at index 0 | ZTCL PDF PATH" },
        .{ "ztcl::pdf clip $d $p {M0 0 X}", "the path data is not valid at index 5 | ZTCL PDF PATH" },
        .{ "ztcl::pdf path $d $p {M1e8 0}", "a number of the path data at index 6 is outside the range of a PDF | ZTCL PDF NUMBER" },
        .{ "ztcl::pdf restore $d $p", "the page 0 has no save to restore | ZTCL PDF STATE" },
        .{ "ztcl::pdf path $d $p {M0 0} -cap flat", "bad cap \"flat\": must be butt, round, or square | TCL LOOKUP INDEX cap flat" },
        .{ "ztcl::pdf clip $d $p {M0 0} -rule odd", "bad rule \"odd\": must be nonzero or evenodd | TCL LOOKUP INDEX rule odd" },
        .{ "ztcl::pdf path $d $p {M0 0} -blend Multiply", "bad blend \"Multiply\": must be normal, multiply, screen, overlay, darken, lighten, color-dodge, color-burn, hard-light, soft-light, difference, exclusion, hue, saturation, color, or luminosity | TCL LOOKUP INDEX blend Multiply" },
        .{ "ztcl::pdf path $d $p {M0 0} -opacity 2", "an opacity is a number from 0 to 1 | ZTCL PDF NUMBER" },
        .{ "ztcl::pdf path $d $p {M0 0} -miter 0.5", "a miter limit is 1 or more | ZTCL PDF NUMBER" },
        .{ "ztcl::pdf path $d $p {M0 0} -dash {0 0}", "a dash is a list of at most 16 lengths of 0 or more, not all 0 | ZTCL PDF DASH" },
        .{ "ztcl::pdf path $d $p {M0 0} -dash {1 -1}", "a dash is a list of at most 16 lengths of 0 or more, not all 0 | ZTCL PDF DASH" },
        .{ "ztcl::pdf transform $d $p {1 0 0 1}", "a matrix is a list of 6 numbers: a b c d e f | ZTCL PDF MATRIX" },
        .{ "ztcl::pdf transform $d $p {1 0 0 1 0 1e300}", "the number 1e300 is outside the range of a PDF | ZTCL PDF NUMBER" },
        .{ "ztcl::pdf transform $d $p {1 0 0 1 0 x}", "expected number but got \"x\" | NONE" },
        .{ "ztcl::pdf save $d", "wrong # args: should be \"ztcl::pdf save doc page\" | TCL WRONGARGS" },
        .{ "ztcl::pdf path $d $p {M0 0} -fill", "wrong # args: should be \"ztcl::pdf path doc page data ?-fill rgb? ?-stroke rgb? ?-width w? ?-cap butt|round|square? ?-join miter|round|bevel? ?-miter limit? ?-dash list? ?-dashoffset n? ?-rule nonzero|evenodd? ?-opacity a? ?-fillopacity a? ?-strokeopacity a? ?-blend mode? ?-paint shading?\" | TCL WRONGARGS" },
    };
    for (cases) |c| try std.testing.expectEqualStrings(c[1], try pdfOutcome(&it, c[0]));
}

test "ztcl::pdf: shading, group, and mask write shadings, forms, and soft masks (#1568)" {
    var it: Interp = undefined;
    try pdfTestInterp(&it);
    defer it.deinit();
    _ = try it.eval(
        \\set c [ztcl::pdf create -compress 0]
        \\ztcl::pdf page $c 200 100
        \\set lin [ztcl::pdf shading $c -coords {0 0 100 0} -stops {0 {1 0 0} 1 {0 0 1}}]
        \\set rad [ztcl::pdf shading $c -type radial -coords {50 50 0 50 50 40} -stops {0.25 {1 1 1} 0.5 {0 1 0} 1 {0 0 0}} -extend {0 1}]
        \\ztcl::pdf path $c 0 {M0 0 H10 V10 Z} -paint $rad -stroke {0 0 0} -rule evenodd
        \\ztcl::pdf group $c 0 begin -opacity 0.5 -blend screen
        \\ztcl::pdf mask $c 0 begin -type alpha
        \\ztcl::pdf path $c 0 {M0 0 H10 V10 Z} -paint $lin
        \\ztcl::pdf mask $c 0 end
        \\ztcl::pdf save $c 0
        \\ztcl::pdf rect $c 0 0 0 5 5
        \\ztcl::pdf group $c 0 end
        \\set r [ztcl::pdf open [ztcl::pdf bytes $c]]
        \\set res {Root Pages Kids 0 Resources}
    );
    try std.testing.expectEqualStrings("0 1", try pdfOutcome(&it, "list $lin $rad"));
    try std.testing.expectEqualStrings(
        \\q
        \\0 0 m
        \\10 0 l
        \\10 10 l
        \\h
        \\W* n
        \\/Sh1 sh
        \\Q
        \\q
        \\0.000 0.000 0.000 RG
        \\0 0 m
        \\10 0 l
        \\10 10 l
        \\h
        \\S
        \\Q
        \\q
        \\/GS1 gs
        \\/Fm1 Do
        \\Q
        \\
    , try pdfOutcome(&it, "ztcl::pdf stream $r {Root Pages Kids 0 Contents}"));
    // The mask is form 0, inside the group (form 1); the save in the
    // group closes at its end.
    try std.testing.expectEqualStrings("/GS0 gs\nq\n0.000 0.000 0.000 rg\n0.000 0.000 5.000 5.000 re f\nQ\n", try pdfOutcome(&it, "ztcl::pdf stream $r [list {*}$res XObject Fm1]"));
    try std.testing.expectEqualStrings("Type Mask S Alpha G {6 0 R}", try pdfOutcome(&it, "ztcl::pdf get $r [list {*}$res ExtGState GS0 SMask] -plain 1"));
    try std.testing.expectEqualStrings("Type ExtGState ca 0.5 CA 0.5 BM Screen", try pdfOutcome(&it, "ztcl::pdf get $r [list {*}$res ExtGState GS1] -plain 1"));
    try std.testing.expectEqualStrings("Form Transparency 0 0 200 100", try pdfOutcome(&it, "list [ztcl::pdf get $r [list {*}$res XObject Fm0 Subtype] -plain 1] [ztcl::pdf get $r [list {*}$res XObject Fm0 Group S] -plain 1] {*}[ztcl::pdf get $r [list {*}$res XObject Fm0 BBox] -plain 1]"));
    // Three stops and a pad before the first: a function of type 3.
    try std.testing.expectEqualStrings("ShadingType 3 ColorSpace DeviceRGB Coords {50 50 0 50 50 40} Function {FunctionType 3 Domain {0 1} Functions {{FunctionType 2 Domain {0 1} C0 {1 1 1} C1 {1 1 1} N 1} {FunctionType 2 Domain {0 1} C0 {1 1 1} C1 {0 1 0} N 1} {FunctionType 2 Domain {0 1} C0 {0 1 0} C1 {0 0 0} N 1}} Bounds {0.25 0.5} Encode {0 1 0 1 0 1}} Extend {0 1}", try pdfOutcome(&it, "ztcl::pdf get $r [list {*}$res Shading Sh1] -plain 1"));
    try std.testing.expectEqualStrings("FunctionType 2 Domain {0 1} C0 {1 0 0} C1 {0 0 1} N 1", try pdfOutcome(&it, "ztcl::pdf get $r [list {*}$res Shading Sh0 Function] -plain 1"));
    const cases = [_][2][]const u8{
        .{ "ztcl::pdf shading $d -coords {0 0 1 1} -extend {1 1}", "a shading needs -coords and -stops | ZTCL PDF SHADING" },
        .{ "ztcl::pdf shading $d -coords {0 0 1} -stops {0 {0 0 0}}", "the -coords of a linear shading are x0 y0 x1 y1 | ZTCL PDF SHADING" },
        .{ "ztcl::pdf shading $d -type radial -coords {0 0 1 1} -stops {0 {0 0 0}}", "the -coords of a radial shading are x0 y0 r0 x1 y1 r1 | ZTCL PDF SHADING" },
        .{ "ztcl::pdf shading $d -type radial -coords {0 0 -1 0 0 1} -stops {0 {0 0 0}}", "a radius is 0 or more | ZTCL PDF SHADING" },
        .{ "ztcl::pdf shading $d -coords {0 0 1 1} -stops {0.5 {0 0 0} 0.25 {1 1 1}}", "-stops is a list of an offset from 0 to 1 and a color for each stop, from 1 to 64 stops, with offsets in order | ZTCL PDF SHADING" },
        .{ "ztcl::pdf shading $d -coords {0 0 1 1} -stops {0 {0 0 0} 1}", "-stops is a list of an offset from 0 to 1 and a color for each stop, from 1 to 64 stops, with offsets in order | ZTCL PDF SHADING" },
        .{ "ztcl::pdf shading $d -coords {0 0 1 1} -stops {0 {0 0 0}} -extend 1", "-extend is a list of 2 booleans: before the start and after the end | ZTCL PDF SHADING" },
        .{ "ztcl::pdf shading $d -type conic -coords {0 0 1 1} -stops {0 {0 0 0}}", "bad type \"conic\": must be linear or radial | TCL LOOKUP INDEX type conic" },
        .{ "ztcl::pdf path $d $p {M0 0} -paint 5", "there is no shading 5 | ZTCL PDF INDEX" },
        .{ "ztcl::pdf group $d $p end", "the page 0 has no group to end | ZTCL PDF STATE" },
        .{ "ztcl::pdf group $d $p start", "bad action \"start\": must be begin or end | TCL LOOKUP INDEX action start" },
        .{ "ztcl::pdf mask $d $p begin -type red", "bad type \"red\": must be luminosity or alpha | TCL LOOKUP INDEX type red" },
        .{ "ztcl::pdf group $d $p begin -opacity 3", "an opacity is a number from 0 to 1 | ZTCL PDF NUMBER" },
        .{ "ztcl::pdf mask $d $p", "wrong # args: should be \"ztcl::pdf mask doc page begin|end ?-type luminosity|alpha?\" | TCL WRONGARGS" },
        .{ "ztcl::pdf group $d $p end extra", "wrong # args: should be \"ztcl::pdf group doc page begin|end ?-opacity a? ?-blend mode?\" | TCL WRONGARGS" },
        // A group with no end stops bytes and the commands of open, and
        // an end of the other kind is no end.
        .{ "ztcl::pdf group $d $p begin; ztcl::pdf bytes $d", "a page has a group or a mask with no end | ZTCL PDF STATE" },
        .{ "ztcl::pdf mask $d $p end", "the page 0 has no mask to end | ZTCL PDF STATE" },
        .{ "ztcl::pdf extract $d 1", "a page has a group or a mask with no end | ZTCL PDF STATE" },
        .{ "ztcl::pdf group $d $p end; expr {[string length [ztcl::pdf bytes $d]] > 0}", "1" },
    };
    for (cases) |c| try std.testing.expectEqualStrings(c[1], try pdfOutcome(&it, c[0]));
}

test "ztcl::pdf: the palette of an image is encrypted with the other strings of a file" {
    var it: Interp = undefined;
    try pdfTestInterp(&it);
    defer it.deinit();
    try it.allow(@backingInt(interp.Capability.random));
    try std.testing.expectEqualStrings("1", try pdfOutcome(&it,
        \\set fh [open docs/images/pdf/labels.png rb]; set png [read $fh]; close $fh
        \\ztcl::pdf place $d $p [lindex [ztcl::pdf image $d $png] 0] 0 0 10 10
        \\set plain [ztcl::pdf open [ztcl::pdf bytes $d]]
        \\set enc [ztcl::pdf open [ztcl::pdf bytes $d -encrypt aes128 -password pw] -password pw]
        \\set path {Root Pages Kids 0 Resources XObject Im0 ColorSpace 3}
        \\string equal [ztcl::pdf get $plain $path] [ztcl::pdf get $enc $path]
    ));
}

test "ztcl::pdf: -compress and -ligatures read the booleans of Tcl (#760)" {
    var it: Interp = undefined;
    try pdfTestInterp(&it);
    defer it.deinit();
    _ = try it.eval("proc size {v} {set x [ztcl::pdf create -compress $v]; ztcl::pdf page $x; for {set i 0} {$i < 20} {incr i} {ztcl::pdf rect $x 0 $i $i 10 10}; set n [string length [ztcl::pdf bytes $x]]; ztcl::pdf delete $x; set n}");
    // Each false word gives the size of 0, and each true word the size of 1.
    try std.testing.expectEqualStrings("1 1 1 1 1 1 1", try pdfOutcome(&it, "list [expr {[size 1] < [size 0]}] [expr {[size no] == [size 0]}] [expr {[size false] == [size 0]}] [expr {[size off] == [size 0]}] [expr {[size yes] == [size 1]}] [expr {[size 2] == [size 1]}] [expr {[size on] == [size 1]}]"));
    try std.testing.expectEqualStrings("expected boolean value but got \"x\" | TCL VALUE NUMBER", try pdfOutcome(&it, "ztcl::pdf create -compress x"));
    try std.testing.expectEqualStrings("expected boolean value but got \"x\" | TCL VALUE NUMBER", try pdfOutcome(&it, "ztcl::pdf text $d $p $f 10 72 700 fi -ligatures x"));
    // A refused -compress makes no document: the handles before and
    // after it have numbers that follow.
    try std.testing.expectEqualStrings("1", try pdfOutcome(&it, "set a [ztcl::pdf create]; catch {ztcl::pdf create -compress x}; set b [ztcl::pdf create]; expr {[string range $b 3 end] - [string range $a 3 end]}"));
}

test "ztcl::pdf: a color and a line width outside their range are errors (#760)" {
    var it: Interp = undefined;
    try pdfTestInterp(&it);
    defer it.deinit();
    const color_msg = "a color is a list of 3 numbers from 0 to 1 | ZTCL PDF COLOR";
    try std.testing.expectEqualStrings(color_msg, try pdfOutcome(&it, "ztcl::pdf text $d $p $f 10 72 700 x -color {2 0 0}"));
    try std.testing.expectEqualStrings(color_msg, try pdfOutcome(&it, "ztcl::pdf rect $d $p 0 0 10 10 -fill {0 -0.5 0}"));
    try std.testing.expectEqualStrings(color_msg, try pdfOutcome(&it, "ztcl::pdf text $d $p $f 10 72 700 x -color red"));
    try std.testing.expectEqualStrings("", try pdfOutcome(&it, "ztcl::pdf line $d $p 0 0 100 100 -width 0 -color {0 0.5 1}"));
    try std.testing.expectEqualStrings("a line width is 0 or more | ZTCL PDF NUMBER", try pdfOutcome(&it, "ztcl::pdf line $d $p 0 0 100 100 -width -1"));
}

test "ztcl::pdf: the subcommand is checked before the handle, and each lookup has a code (#760)" {
    var it: Interp = undefined;
    try pdfTestInterp(&it);
    defer it.deinit();
    const sub = "unknown subcommand \"{s}\": must be annotate, annotations, annotdelete, annotset, bytes, clip, create, delete, dest, display, extract, font, get, group, image, info, insert, line, link, mask, measure, metadata, move, new, open, outline, page, pageinfo, pages, pageset, path, place, rect, remove, restore, save, search, set, shading, status, stream, text, or transform | TCL LOOKUP SUBCOMMAND {s}";
    try std.testing.expectEqualStrings(std.fmt.comptimePrint(sub, .{ "bogus", "bogus" }), try pdfOutcome(&it, "ztcl::pdf bogus"));
    try std.testing.expectEqualStrings(std.fmt.comptimePrint(sub, .{ "bogus", "bogus" }), try pdfOutcome(&it, "ztcl::pdf bogus x"));
    try std.testing.expectEqualStrings(std.fmt.comptimePrint(sub, .{ "bogus", "bogus" }), try pdfOutcome(&it, "ztcl::pdf bogus $d"));
    try std.testing.expectEqualStrings(std.fmt.comptimePrint(sub, .{ "pa", "pa" }), try pdfOutcome(&it, "ztcl::pdf pa $d"));
    // A known subcommand keeps the checks of the count and the handle.
    try std.testing.expectEqualStrings("wrong # args: should be \"" ++ pdf_usage ++ "\" | TCL WRONGARGS", try pdfOutcome(&it, "ztcl::pdf page"));
    try std.testing.expectEqualStrings("can not find document \"x\" | ZTCL PDF HANDLE", try pdfOutcome(&it, "ztcl::pdf page x"));
    try std.testing.expectEqualStrings("unknown option \"-bogus\": the options are -color, -ligatures | TCL LOOKUP INDEX option -bogus", try pdfOutcome(&it, "ztcl::pdf text $d $p $f 10 72 700 x -bogus 1"));
    try std.testing.expectEqualStrings("unknown key \"Bogus\": the keys are Title, Author, Subject, and Keywords | TCL LOOKUP INDEX key Bogus", try pdfOutcome(&it, "ztcl::pdf info $d Bogus x"));
}

test "ztcl::pdf: a font with no glyph is a bad font (#873)" {
    var it: Interp = undefined;
    try pdfTestInterp(&it);
    defer it.deinit();
    // The font of the test with `numGlyphs` of its `maxp` table at 0.
    // `ztcl::pdf bytes` wrote outside a slice of no element for it.
    _ = try it.eval(
        \\binary scan $bytes @4Su n
        \\set bad $bytes
        \\for {set i 0} {$i < $n} {incr i} {
        \\    binary scan $bytes @[expr {12 + 16 * $i}]a4IuIu tag sum off
        \\    if {$tag eq "maxp"} {set bad [string replace $bytes [expr {$off + 4}] [expr {$off + 5}] \0\0]}
        \\}
    );
    try std.testing.expectEqualStrings("0", try it.str(try it.eval("expr {$bad eq $bytes}")));
    try std.testing.expectEqualStrings("1 {ZTCL PDF FONT}", try it.str(try it.eval("list [catch {ztcl::pdf font $d $bad} m o] [dict get $o -errorcode]")));
    // The document still writes with its good font.
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("ztcl::pdf text $d $p $f 12 10 10 A; expr {[string length [ztcl::pdf bytes $d]] > 1000}")));
}

test "ztcl::pdf: text gives the width of measure, and a 16-bit PNG has the message of an image (#760)" {
    var it: Interp = undefined;
    try pdfTestInterp(&it);
    defer it.deinit();
    try std.testing.expectEqualStrings("1", try pdfOutcome(&it, "set w [ztcl::pdf text $d $p $f 24 72 700 {Hello, PDF}]; expr {$w eq [ztcl::pdf measure $d $f 24 {Hello, PDF}] && [string length $w] < 10}"));
    // A PNG of 1 by 1 with 16 bits for each sample: the signature, IHDR,
    // and IEND.
    try std.testing.expectEqualStrings("the image has a form that ztcl::pdf does not read (an interlaced PNG, or a PNG with a bit depth other than 8) | ZTCL PDF UNSUPPORTED", try pdfOutcome(&it, "ztcl::pdf image $d [binary format H* 89504e470d0a1a0a0000000d494844520000000100000001100000000000000000000000000049454e44ae426082]"));
    try std.testing.expectEqualStrings("the font has a form that ztcl::pdf does not read (CFF outlines or a font collection) | ZTCL PDF UNSUPPORTED", try pdfOutcome(&it, "ztcl::pdf font $d [binary format H* 4f54544f000000000000000000000000]"));
}

const ts_usage = "ztcl::typeset hyphenate|break|justify|svg|pages|font|book|markdown|epub|html ?arg ...?";

fn typesetCmd(it: *Interp, argv: []const Value, _: ?*interp.Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs(ts_usage);
    const sub = try it.str(argv[1]);
    if (std.mem.eql(u8, sub, "hyphenate")) return cmdHyphenate(it, argv);
    if (std.mem.eql(u8, sub, "break")) return cmdBreak(it, argv);
    if (std.mem.eql(u8, sub, "justify")) return cmdJustify(it, argv);
    if (std.mem.eql(u8, sub, "svg")) return cmdSvg(it, argv);
    if (std.mem.eql(u8, sub, "pages")) return cmdPages(it, argv);
    if (std.mem.eql(u8, sub, "font")) return cmdFont(it, argv);
    if (std.mem.eql(u8, sub, "book")) return cmdBook(it, argv, "ztcl::typeset book doc chapters -fonts dict ?-style dict? ?-run prefix? ?-front dict?");
    if (std.mem.eql(u8, sub, "epub")) return cmdEpub(it, argv, true);
    if (std.mem.eql(u8, sub, "html")) return cmdEpub(it, argv, false);
    if (std.mem.eql(u8, sub, "markdown")) {
        // One unnumbered chapter: `markdown doc text ?options?`.
        const usage = "ztcl::typeset markdown doc text -fonts dict ?-style dict? ?-run prefix?";
        if (argv.len < 4) return it.wrongArgs(usage);
        const chapter = try value.wrapList(it.alloc(), try it.alloc().dupe(Value, &.{ .{ .str = "markdown" }, .{ .int = 0 }, argv[3] }));
        const words = try it.alloc().alloc(Value, argv.len);
        words[0] = argv[0];
        words[1] = argv[1];
        words[2] = argv[2];
        words[3] = try value.wrapList(it.alloc(), try it.alloc().dupe(Value, &.{chapter}));
        @memcpy(words[4..], argv[4..]);
        return cmdBook(it, words, usage);
    }
    return it.failWord("TCL LOOKUP SUBCOMMAND", sub, "unknown subcommand \"{s}\": must be book, break, epub, font, html, hyphenate, justify, markdown, pages, or svg", .{sub});
}

/// The error of a value or an option of `ztcl::typeset` that is outside
/// its range or has the wrong form.
fn badValue(it: *Interp, comptime fmt: []const u8, args: anytype) Error {
    return it.failCode("ZTCL TYPESET VALUE", fmt, args);
}

fn cmdHyphenate(it: *Interp, argv: []const Value) Error!Value {
    const usage = "ztcl::typeset hyphenate word ?-lang language? ?-patterns text?";
    if (argv.len < 3) return it.wrongArgs(usage);
    const o = try options(it, argv[3..], &.{ "-lang", "-patterns" }, usage);
    const h = try hyphenatorOf(it, o[0], o[1]);
    const w = try it.str(argv[2]);
    var marks: [64]bool = undefined;
    if (w.len > 64 or h.hyphenate(w, &marks) == 0) return .{ .str = w };
    var out: std.ArrayList(u8) = .empty;
    for (w, 0..) |c, i| {
        try out.append(it.alloc(), c);
        if (marks[i]) try out.append(it.alloc(), '-');
    }
    return .{ .str = out.items };
}

fn fontLookup(it: *Interp, v: Value) Error!*const Font {
    const name = try it.str(v);
    const s = try state(it);
    if (std.mem.startsWith(u8, name, "font")) {
        if (std.fmt.parseInt(usize, name[4..], 10)) |i| {
            if (i < s.fonts.items.len) return &s.fonts.items[i].font;
        } else |_| {}
    }
    return it.failCode("ZTCL TYPESET HANDLE", "can not find font \"{s}\"", .{name});
}

/// `ztcl::typeset font load bytes`, `font metrics font size`, and
/// `font measure font size string`.
fn cmdFont(it: *Interp, argv: []const Value) Error!Value {
    const usage = "ztcl::typeset font load bytes | metrics font size | measure font size string";
    if (argv.len < 4) return it.wrongArgs(usage);
    const sub = try it.str(argv[2]);
    const s = try state(it);
    const gpa = it.heap.backing;
    if (std.mem.eql(u8, sub, "load")) {
        if (argv.len != 4) return it.wrongArgs("ztcl::typeset font load bytes");
        const data = try gpa.dupe(u8, try bytesArg(it, argv[3]));
        errdefer gpa.free(data);
        const f = Font.init(data) catch |e| return docError(it, e);
        try s.fonts.append(gpa, .{ .data = data, .font = f });
        return .{ .str = try std.fmt.allocPrint(it.alloc(), "font{d}", .{s.fonts.items.len - 1}) };
    }
    const f = try fontLookup(it, argv[3]);
    if (std.mem.eql(u8, sub, "metrics")) {
        if (argv.len != 5) return it.wrongArgs("ztcl::typeset font metrics font size");
        const k = (try num(it, argv[4])) / f.unitsPerEm();
        const sc = struct {
            fn v(x: anytype, kk: f32) Value {
                return short(@as(f32, @floatFromInt(x)) * kk);
            }
        };
        return value.wrapList(it.alloc(), try it.alloc().dupe(Value, &.{
            .{ .str = "family" },     .{ .str = try it.alloc().dupe(u8, f.face.family()) },
            .{ .str = "name" },       .{ .str = try it.alloc().dupe(u8, f.psName()) },
            .{ .str = "ascent" },     sc.v(f.face.ascent, k),
            .{ .str = "descent" },    sc.v(f.face.descent, k),
            .{ .str = "linegap" },    sc.v(f.face.line_gap, k),
            .{ .str = "capheight" },  sc.v(f.cap_height, k),
            .{ .str = "xheight" },    sc.v(f.x_height, k),
            .{ .str = "unitsperem" }, .{ .int = f.face.units_per_em },
            .{ .str = "glyphs" },     .{ .int = f.face.glyph_count },
            .{ .str = "fixed" },      .{ .int = @intFromBool(f.fixed_pitch) },
        }));
    }
    if (std.mem.eql(u8, sub, "measure")) {
        if (argv.len != 6) return it.wrongArgs("ztcl::typeset font measure font size string");
        const text = try it.str(argv[5]);
        try charge(it, 1 + text.len / 256);
        const g = f.shape(gpa, text, true) catch return error.OutOfMemory;
        defer gpa.free(g);
        var w: i64 = 0;
        for (g) |x| w += x.advance;
        return .{ .double = @as(f64, @floatFromInt(w)) * (try num(it, argv[4])) / f.unitsPerEm() };
    }
    return it.wrongArgs(usage);
}

const break_opts = [_][]const u8{ "-width", "-font", "-size", "-method", "-hyphenate", "-indent", "-tolerance", "-align", "-lang", "-patterns" };

fn paraOptions(it: *Interp, argv: []const Value, comptime usage: []const u8) Error!para.Options {
    const o = try options(it, argv, &break_opts, usage);
    var po: para.Options = .{ .width = if (o[0]) |v| try num(it, v) else return badValue(it, "-width is needed", .{}) };
    if (po.width <= 0) return badValue(it, "-width must be more than 0", .{});
    if (o[1]) |v| po.font = try fontLookup(it, v);
    if (o[2]) |v| po.size = try num(it, v) else if (po.font != null) {
        po.size = 10;
    }
    if (o[3]) |v| {
        const m = try it.str(v);
        po.method = std.meta.stringToEnum(para.Method, m) orelse return it.failWord("TCL LOOKUP INDEX method", m, "unknown method \"{s}\": must be total or greedy", .{m});
    }
    if (o[4]) |v| po.hyphenate = (v.asInt() orelse 1) != 0;
    if (o[5]) |v| po.indent = try num(it, v);
    if (o[6]) |v| po.tolerance = try num(it, v);
    if (o[7]) |v| {
        const al = try it.str(v);
        po.@"align" = std.meta.stringToEnum(para.Align, al) orelse return it.failWord("TCL LOOKUP INDEX alignment", al, "unknown alignment \"{s}\": must be justify, left, right, or center", .{al});
    }
    po.hy = try hyphenatorOf(it, o[8], o[9]);
    po.max_steps = @intCast(@min(@as(u64, it.compute_limit) *| 64, std.math.maxInt(usize)));
    return po;
}

/// The index in `hyph.langs` of the language `v`.
fn checkLang(it: *Interp, v: Value) Error!usize {
    const l = try it.str(v);
    return hyph.findLang(l) orelse it.failCode("ZTCL TYPESET LANG", "no hyphenation patterns for \"{s}\": the languages are " ++ hyph.lang_names ++ "; -patterns takes the text of others", .{l});
}

fn runBreak(it: *Interp, a: std.mem.Allocator, text: []const u8, po: para.Options) Error!para.Result {
    try charge(it, 1 + text.len / 256);
    const r = para.breakText(a, text, po) catch |e| return docError(it, e);
    try charge(it, r.steps / 64);
    return r;
}

/// `ztcl::typeset break text -width w ?options?`: a list of lines, each
/// a dict of text, ratio, width, hyphen, and words {x word ...}.
fn cmdBreak(it: *Interp, argv: []const Value) Error!Value {
    const usage = "ztcl::typeset break text -width w ?-font font? ?-size points? ?-method total|greedy? ?-hyphenate bool? ?-indent n? ?-tolerance n? ?-align justify|left|right|center? ?-lang language? ?-patterns text?";
    if (argv.len < 5) return it.wrongArgs(usage);
    const po = try paraOptions(it, argv[3..], usage);
    var arena = std.heap.ArenaAllocator.init(it.heap.backing);
    defer arena.deinit();
    const r = try runBreak(it, arena.allocator(), try it.str(argv[2]), po);
    const A = it.alloc();
    var lines: std.ArrayList(Value) = .empty;
    for (r.lines) |l| {
        var text: std.ArrayList(u8) = .empty;
        var words: std.ArrayList(Value) = .empty;
        for (l.words, 0..) |w, i| {
            if (i > 0) try text.append(A, ' ');
            try text.appendSlice(A, w.text);
            try words.append(A, short(w.x));
            try words.append(A, .{ .str = try A.dupe(u8, w.text) });
        }
        try lines.append(A, try value.wrapList(A, try A.dupe(Value, &.{
            .{ .str = "text" },   .{ .str = text.items },
            .{ .str = "ratio" },  short(l.ratio),
            .{ .str = "width" },  short(l.width),
            .{ .str = "hyphen" }, .{ .int = @intFromBool(l.hyphen) },
            .{ .str = "words" },  try value.wrapList(A, words.items),
        })));
    }
    return value.wrapList(A, lines.items);
}

/// `ztcl::typeset justify text -width columns`: the text as lines of
/// characters, for a terminal.
fn cmdJustify(it: *Interp, argv: []const Value) Error!Value {
    const usage = "ztcl::typeset justify text -width columns ?-method total|greedy? ?-hyphenate bool? ?-indent n? ?-align justify|left|right|center?";
    if (argv.len < 5) return it.wrongArgs(usage);
    var po = try paraOptions(it, argv[3..], usage);
    if (po.font != null) return badValue(it, "justify works on a grid of characters: give no -font", .{});
    po.width = @floor(po.width);
    var arena = std.heap.ArenaAllocator.init(it.heap.backing);
    defer arena.deinit();
    var out: std.ArrayList(u8) = .empty;
    const A = it.alloc();
    // Each blank line starts a new paragraph.
    var paras = std.mem.splitSequence(u8, try it.str(argv[2]), "\n\n");
    var first = true;
    while (paras.next()) |ptext| {
        if (std.mem.trim(u8, ptext, " \t\r\n").len == 0) continue;
        if (!first) try out.append(A, '\n');
        first = false;
        const r = try runBreak(it, arena.allocator(), ptext, po);
        for (r.lines) |l| {
            var col: usize = 0;
            for (l.words) |w| {
                const x: usize = @intFromFloat(@round(@max(0, w.x)));
                while (col < x) : (col += 1) try out.append(A, ' ');
                try out.appendSlice(A, w.text);
                col += std.unicode.utf8CountCodepoints(w.text) catch w.text.len;
            }
            try out.append(A, '\n');
        }
    }
    return .{ .str = out.items };
}

/// `ztcl::typeset svg text -width w -font font ?options? ?-family css?`:
/// an SVG image of the paragraph. Each line is a `<text>` element, and
/// each word has its own x, so a browser shows the same breaks.
fn cmdSvg(it: *Interp, argv: []const Value) Error!Value {
    const usage = "ztcl::typeset svg text -width w -font font ?-size points? ?-leading points? ?-family css-family? ?break options?";
    if (argv.len < 5) return it.wrongArgs(usage);
    // Take -leading and -family out of the options of break.
    var rest: std.ArrayList(Value) = .empty;
    var leading: ?f32 = null;
    var family: []const u8 = "";
    var i: usize = 3;
    while (i < argv.len) : (i += 2) {
        if (i + 1 >= argv.len) return it.wrongArgs(usage);
        const k = try it.str(argv[i]);
        if (std.mem.eql(u8, k, "-leading")) {
            leading = try num(it, argv[i + 1]);
        } else if (std.mem.eql(u8, k, "-family")) {
            family = try it.str(argv[i + 1]);
        } else {
            try rest.append(it.alloc(), argv[i]);
            try rest.append(it.alloc(), argv[i + 1]);
        }
    }
    const po = try paraOptions(it, rest.items, usage);
    const f = po.font orelse return badValue(it, "svg needs -font", .{});
    if (family.len == 0) family = f.face.family();
    const lead = leading orelse po.size * 1.35;
    var arena = std.heap.ArenaAllocator.init(it.heap.backing);
    defer arena.deinit();
    const r = try runBreak(it, arena.allocator(), try it.str(argv[2]), po);
    const A = it.alloc();
    var out: std.ArrayList(u8) = .empty;
    const h = lead * @as(f32, @floatFromInt(r.lines.len)) + po.size * 0.4;
    try out.print(A, "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"{d:.1}\" height=\"{d:.1}\" viewBox=\"0 0 {d:.1} {d:.1}\">\n", .{ po.width, h, po.width, h });
    // The family is a CSS string: a family name such as "Source Serif 4"
    // with no quotes is not valid CSS, because "4" is no identifier, and
    // a browser then ignores the attribute.
    var quoted: std.ArrayList(u8) = .empty;
    try quoted.append(A, '\'');
    for (family) |ch| {
        if (ch == '\'' or ch == '\\') try quoted.append(A, '\\');
        try quoted.append(A, ch);
    }
    try quoted.append(A, '\'');
    try out.print(A, "<g font-family=\"", .{});
    try xmlText(A, &out, quoted.items);
    try out.print(A, "\" font-size=\"{d:.2}\" xml:space=\"preserve\">\n", .{po.size});
    for (r.lines, 0..) |l, li| {
        const y = po.size + lead * @as(f32, @floatFromInt(li));
        try out.print(A, "<text y=\"{d:.2}\">", .{y});
        for (l.words) |w| {
            try out.print(A, "<tspan x=\"{d:.2}\">", .{w.x});
            try xmlText(A, &out, w.text);
            try out.appendSlice(A, "</tspan>");
        }
        try out.appendSlice(A, "</text>\n");
    }
    try out.appendSlice(A, "</g>\n</svg>\n");
    return .{ .str = out.items };
}

fn xmlText(a: std.mem.Allocator, out: *std.ArrayList(u8), s: []const u8) !void {
    for (s) |c| switch (c) {
        '<' => try out.appendSlice(a, "&lt;"),
        '>' => try out.appendSlice(a, "&gt;"),
        '&' => try out.appendSlice(a, "&amp;"),
        '"' => try out.appendSlice(a, "&quot;"),
        else => try out.append(a, c),
    };
}

/// `ztcl::typeset pages counts -lines n ?-columns c? ?-gap g?`
fn cmdPages(it: *Interp, argv: []const Value) Error!Value {
    const usage = "ztcl::typeset pages counts -lines n ?-columns c? ?-gap lines?";
    if (argv.len < 5) return it.wrongArgs(usage);
    const o = try options(it, argv[3..], &.{ "-lines", "-columns", "-gap" }, usage);
    const per = try it.int(o[0] orelse return it.wrongArgs(usage));
    const cols = if (o[1]) |v| try it.int(v) else 1;
    const gap = if (o[2]) |v| try it.int(v) else 0;
    if (per < 1 or per > 10000 or cols < 1 or cols > 100 or gap < 0 or gap > 100) return badValue(it, "-lines is 1 to 10000, -columns 1 to 100, -gap 0 to 100", .{});
    const items = try it.list(argv[2]);
    var arena = std.heap.ArenaAllocator.init(it.heap.backing);
    defer arena.deinit();
    const a = arena.allocator();
    const counts = try a.alloc(u32, items.len);
    var total: u64 = 0;
    for (items, 0..) |v, i| {
        const n = try it.int(v);
        if (n < 0 or n > 1_000_000) return badValue(it, "a line count is 0 to 1,000,000", .{});
        counts[i] = @intCast(n);
        total += counts[i];
    }
    try charge(it, 1 + total / 64);
    const pg = para.pages(a, counts, @intCast(per), @intCast(cols), @intCast(gap)) catch return error.OutOfMemory;
    const A = it.alloc();
    var pv: std.ArrayList(Value) = .empty;
    for (pg) |page| {
        var cv: std.ArrayList(Value) = .empty;
        for (page) |col| {
            var xs: std.ArrayList(Value) = .empty;
            for (col) |p| try xs.append(A, try value.wrapList(A, try A.dupe(Value, &.{ .{ .int = p.para }, .{ .int = p.from }, .{ .int = p.to } })));
            try cv.append(A, try value.wrapList(A, xs.items));
        }
        try pv.append(A, try value.wrapList(A, cv.items));
    }
    return value.wrapList(A, pv.items);
}

const RunCtx = struct { it: *Interp, prefix: []const Value };

fn runBlock(ctx: *anyopaque, a: std.mem.Allocator, lang: []const u8, code: []const u8) anyerror![]const u8 {
    const rc: *RunCtx = @ptrCast(@alignCast(ctx));
    const it = rc.it;
    const words = try it.alloc().alloc(Value, rc.prefix.len + 2);
    @memcpy(words[0..rc.prefix.len], rc.prefix);
    words[rc.prefix.len] = .{ .str = try it.alloc().dupe(u8, lang) };
    words[rc.prefix.len + 1] = .{ .str = try it.alloc().dupe(u8, code) };
    const r = it.evalWords(words) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.RunFailed,
    };
    return a.dupe(u8, try it.str(r));
}

const style_fields = [_][]const u8{ "page_w", "page_h", "inner", "outer", "top", "leading", "size", "indent", "code_size", "code_leading", "code_pad", "mono_scale", "h1_size", "h2_size", "h3_size", "head_size", "tolerance", "hyphen_penalty" };

/// The style keys of a color, as "#rrggbb", and of a flag, 0 or 1.
const color_fields = [_][]const u8{ "text", "gray", "link", "code_bg", "aside_bg", "aside_bar", "rule" };
const flag_fields = [_][]const u8{ "head_upper", "head_bold", "number_inline", "list_space", "head_rule", "table_grid", "table_label", "code_frame", "folio_chapter" };

fn colorField(key: []const u8) ?[]const u8 {
    for (color_fields) |f| if (std.mem.eql(u8, key, f)) return f;
    return null;
}

fn flagField(key: []const u8) ?[]const u8 {
    for (flag_fields) |f| if (std.mem.eql(u8, key, f)) return f;
    return null;
}

/// A color "#rrggbb" as the three parts from 0 to 1.
fn parseColor(it: *Interp, v: Value) Error!layout.Rgb {
    const txt = try it.str(v);
    if (txt.len != 7 or txt[0] != '#') return badValue(it, "a color is #rrggbb: \"{s}\"", .{txt});
    var out: layout.Rgb = undefined;
    for (0..3) |i| {
        const n = std.fmt.parseInt(u8, txt[1 + 2 * i .. 3 + 2 * i], 16) catch return badValue(it, "a color is #rrggbb: \"{s}\"", .{txt});
        out[i] = @as(f32, @floatFromInt(n)) / 255.0;
    }
    return out;
}

/// `ztcl::typeset book doc -fonts dict ?-style dict? ?-run prefix? chapters`
fn cmdBook(it: *Interp, argv: []const Value, comptime usage: []const u8) Error!Value {
    if (argv.len < 6) return it.wrongArgs(usage);
    // Only book takes -front; markdown comes here with its own usage.
    const book_opts = [_][]const u8{ "-fonts", "-style", "-run", "-front" };
    const o = try options(it, argv[4..], if (comptime std.mem.indexOf(u8, usage, "-front") != null) &book_opts else book_opts[0..3], usage);
    const d = try lookup(it, argv[2]);
    const fd = o[0] orelse return it.wrongArgs(usage);
    const fitems = try it.list(fd);
    if (fitems.len % 2 != 0) return badValue(it, "the -fonts value is not a dict", .{});
    var fonts: layout.Fonts = undefined;
    var have: u8 = 0;
    const font_keys = [_][]const u8{ "serif", "italic", "bold", "bolditalic", "sans", "sansbold", "mono", "monobold" };
    var i: usize = 0;
    while (i < fitems.len) : (i += 2) {
        const k = try it.str(fitems[i]);
        const id = try index(it, fitems[i + 1], d.fonts.items.len, "font");
        inline for (font_keys, 0..) |name, j| {
            if (std.mem.eql(u8, k, name)) {
                @field(fonts, @typeInfo(layout.Fonts).@"struct".field_names[j]) = id;
                have |= @as(u8, 1) << j;
            }
        }
    }
    // Only serif is needed. Each other face falls back to a near face.
    if (have & 1 == 0) return it.failCode("ZTCL TYPESET FONTS", "-fonts needs at least the key serif", .{});
    if (have & 2 == 0) fonts.italic = fonts.serif;
    if (have & 4 == 0) fonts.bold = fonts.serif;
    if (have & 8 == 0) fonts.bold_italic = if (have & 4 != 0) fonts.bold else fonts.italic;
    if (have & 16 == 0) fonts.sans = fonts.serif;
    if (have & 32 == 0) fonts.sans_bold = if (have & 16 != 0) fonts.sans else fonts.bold;
    if (have & 64 == 0) fonts.mono = fonts.serif;
    if (have & 128 == 0) fonts.mono_bold = fonts.mono;
    var st: layout.Style = .{};
    if (o[1]) |sv| {
        const sitems = try it.list(sv);
        if (sitems.len % 2 != 0) return badValue(it, "the -style value is not a dict", .{});
        var k: usize = 0;
        sk: while (k < sitems.len) : (k += 2) {
            const key = try it.str(sitems[k]);
            inline for (style_fields) |f| {
                if (std.mem.eql(u8, key, f)) {
                    @field(st, f) = try num(it, sitems[k + 1]);
                    continue :sk;
                }
            }
            if (std.mem.eql(u8, key, "lines")) {
                const n = try it.int(sitems[k + 1]);
                if (n < 4 or n > 200) return badValue(it, "lines is from 4 to 200", .{});
                st.lines = @intCast(n);
            } else if (std.mem.eql(u8, key, "opener_lines")) {
                const n = try it.int(sitems[k + 1]);
                if (n < 5 or n > 20) return badValue(it, "opener_lines is from 5 to 20", .{});
                st.opener_lines = @intCast(n);
            } else if (std.mem.eql(u8, key, "first_folio")) {
                const n = try it.int(sitems[k + 1]);
                if (n < 1 or n > 1_000_000) return badValue(it, "first_folio is from 1 to 1,000,000", .{});
                st.first_folio = @intCast(n);
            } else if (std.mem.eql(u8, key, "chapter_word")) {
                st.chapter_word = try it.str(sitems[k + 1]);
            } else if (std.mem.eql(u8, key, "toc")) {
                const n = try it.int(sitems[k + 1]);
                if (n < 0 or n > 3) return badValue(it, "toc is from 0 to 3", .{});
                st.toc = @intCast(n);
            } else if (std.mem.eql(u8, key, "toc_title")) {
                st.toc_title = try it.str(sitems[k + 1]);
            } else if (std.mem.eql(u8, key, "recto")) {
                const n = try it.int(sitems[k + 1]);
                if (n < 0 or n > 1) return badValue(it, "recto is 0 or 1", .{});
                st.recto = n == 1;
            } else if (std.mem.eql(u8, key, "folio_word")) {
                st.folio_word = try it.str(sitems[k + 1]);
            } else if (std.mem.eql(u8, key, "accent")) {
                st.accent = try parseColor(it, sitems[k + 1]);
            } else if (colorField(key)) |f| {
                const v = try parseColor(it, sitems[k + 1]);
                inline for (color_fields) |name| {
                    if (std.mem.eql(u8, f, name)) @field(st, name) = v;
                }
            } else if (flagField(key)) |f| {
                const n = try it.int(sitems[k + 1]);
                if (n < 0 or n > 1) return badValue(it, "{s} is 0 or 1", .{f});
                inline for (flag_fields) |name| {
                    if (std.mem.eql(u8, f, name)) @field(st, name) = n == 1;
                }
            } else return it.failWord("TCL LOOKUP INDEX {style key}", key, "unknown style key \"{s}\"", .{key});
        }
        if (st.leading <= 0 or st.size <= 0 or st.code_leading <= 0 or st.page_w - st.inner - st.outer < 36) return badValue(it, "the style gives no room for text", .{});
    }
    // The front matter: a dict of title, subtitle, author, publisher,
    // edition, and notice.
    const front_opt: ?Value = if (o.len > 3) o[3] else null;
    if (front_opt) |fv| {
        const fitems2 = try it.list(fv);
        if (fitems2.len % 2 != 0) return badValue(it, "the -front value is not a dict", .{});
        var fr: layout.Front = .{};
        var k: usize = 0;
        fk: while (k < fitems2.len) : (k += 2) {
            const key = try it.str(fitems2[k]);
            inline for (@typeInfo(layout.Front).@"struct".field_names) |name| {
                if (std.mem.eql(u8, key, name)) {
                    @field(fr, name) = try it.str(fitems2[k + 1]);
                    continue :fk;
                }
            }
            return it.failWord("TCL LOOKUP INDEX {front key}", key, "unknown front key \"{s}\"", .{key});
        }
        st.front = fr;
    }
    // The chapters: a list of {name number text ?images? ?kind?}.
    const citems = try it.list(argv[3]);
    const gpa = it.heap.backing;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var chapters: std.ArrayList(layout.Chapter) = .empty;
    for (citems) |cv| {
        const c = try it.list(cv);
        if (c.len < 3 or c.len > 5) return badValue(it, "a chapter is a list of {{name number text ?images? ?kind?}}", .{});
        var part = false;
        if (c.len == 5) {
            const kind = try it.str(c[4]);
            if (std.mem.eql(u8, kind, "part")) part = true else if (!std.mem.eql(u8, kind, "chapter")) return badValue(it, "the kind of a chapter is chapter or part", .{});
        }
        const n = try it.int(c[1]);
        if (n < 0 or n > 10000) return badValue(it, "a chapter number is from 0 to 10000", .{});
        const text = try it.str(c[2]);
        try charge(it, text.len / 1024);
        // The figure files: a dict of the path in the Markdown and the
        // bytes of the file.
        var images: std.ArrayList(layout.ImageFile) = .empty;
        if (c.len >= 4) {
            const kv = try it.list(c[3]);
            if (kv.len % 2 != 0) return badValue(it, "the images of a chapter are a dict of a path and the bytes of its file", .{});
            var k: usize = 0;
            while (k < kv.len) : (k += 2) {
                const bytes = try bytesArg(it, kv[k + 1]);
                try charge(it, bytes.len / 1024);
                try images.append(a, .{ .path = try a.dupe(u8, try it.str(kv[k])), .bytes = try a.dupe(u8, bytes) });
            }
        }
        try chapters.append(a, .{ .name = try a.dupe(u8, try it.str(c[0])), .source = try a.dupe(u8, text), .number = @intCast(n), .images = images.items, .part = part });
    }
    var rc: RunCtx = .{ .it = it, .prefix = if (o[2]) |r| try it.list(r) else &.{} };
    const runner: ?layout.Runner = if (o[2] != null) .{ .ctx = &rc, .run = runBlock } else null;
    var msgs: std.ArrayList(u8) = .empty;
    defer msgs.deinit(gpa);
    const limit: usize = @intCast(@min(@as(u64, it.compute_limit) *| 64, std.math.maxInt(usize)));
    const stats = layout.typeset(gpa, a, d, fonts, st, try hyphenator(it, 0), chapters.items, runner, &msgs, limit) catch |e| return docError(it, e);
    try charge(it, stats.lines);
    var out: std.ArrayList(Value) = .empty;
    inline for (@typeInfo(layout.Stats).@"struct".field_names) |name| {
        try out.append(it.alloc(), .{ .str = name });
        try out.append(it.alloc(), .{ .int = @field(stats, name) });
    }
    var ml: std.ArrayList(Value) = .empty;
    var lines = std.mem.splitScalar(u8, std.mem.trimEnd(u8, msgs.items, "\n"), '\n');
    if (msgs.items.len > 0) while (lines.next()) |l| try ml.append(it.alloc(), .{ .str = try it.alloc().dupe(u8, l) });
    try out.append(it.alloc(), .{ .str = "messages" });
    try out.append(it.alloc(), try value.wrapList(it.alloc(), ml.items));
    return value.wrapList(it.alloc(), out.items);
}

/// `epub chapters ?-front dict?` gives the bytes of an EPUB 3 archive,
/// and `html chapters ?-front dict?` one XHTML document. The chapters
/// have the form of `book`; the front keys title and author and the key
/// lang fill the metadata.
fn cmdEpub(it: *Interp, argv: []const Value, comptime is_epub: bool) Error!Value {
    const usage = if (is_epub) "ztcl::typeset epub chapters ?-front dict?" else "ztcl::typeset html chapters ?-front dict?";
    if (argv.len < 3) return it.wrongArgs(usage);
    const o = try options(it, argv[3..], &.{"-front"}, usage);
    var m: epubw.Meta = .{};
    if (o[0]) |fv| {
        const fi = try it.list(fv);
        if (fi.len % 2 != 0) return badValue(it, "the -front value is not a dict", .{});
        var k: usize = 0;
        while (k < fi.len) : (k += 2) {
            const key = try it.str(fi[k]);
            const v = try it.str(fi[k + 1]);
            if (std.mem.eql(u8, key, "title")) m.title = v else if (std.mem.eql(u8, key, "author")) m.author = v else if (std.mem.eql(u8, key, "lang")) m.lang = v else if (std.mem.eql(u8, key, "modified")) m.modified = v else {
                // The other keys of book (subtitle, publisher, ...) are allowed.
                const known = [_][]const u8{ "subtitle", "publisher", "edition", "notice" };
                for (known) |n| {
                    if (std.mem.eql(u8, key, n)) break;
                } else return it.failWord("TCL LOOKUP INDEX {front key}", key, "unknown front key \"{s}\"", .{key});
            }
        }
    }
    const gpa = it.heap.backing;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const citems = try it.list(argv[2]);
    const chapters = try a.alloc(epubw.Chapter, citems.len);
    for (citems, chapters) |cv, *ch| {
        const c = try it.list(cv);
        if (c.len < 3 or c.len > 5) return badValue(it, "a chapter is a list of {{name number text ?images? ?kind?}}", .{});
        const text = try it.str(c[2]);
        try charge(it, text.len / 256 + 1);
        var images: std.ArrayList(epubw.Image) = .empty;
        if (c.len >= 4) {
            const kv = try it.list(c[3]);
            if (kv.len % 2 != 0) return badValue(it, "the images of a chapter are a dict of a path and the bytes of its file", .{});
            var k: usize = 0;
            while (k < kv.len) : (k += 2) {
                const bytes = try bytesArg(it, kv[k + 1]);
                try charge(it, bytes.len / 1024);
                try images.append(a, .{ .path = try a.dupe(u8, try it.str(kv[k])), .bytes = try a.dupe(u8, bytes) });
            }
        }
        ch.* = .{ .name = try a.dupe(u8, try it.str(c[0])), .source = try a.dupe(u8, text), .images = images.items };
    }
    if (is_epub) {
        const z = epubw.epub(a, chapters, m) catch |e| return docError(it, e);
        return more.bytesValue(it, try it.alloc().dupe(u8, z));
    }
    const h = epubw.html(a, chapters, m) catch |e| return docError(it, e);
    return .{ .str = try it.alloc().dupe(u8, h) };
}

const t = std.testing;

/// The result of `script`, or the message and the `-errorcode` of its
/// error as `message | code`.
fn outcome(it: *Interp, script: []const u8) ![]const u8 {
    try it.setVar("script", .{ .str = script });
    return it.str(try it.eval("if {[catch $script m o]} {set m \"$m | [dict get $o -errorcode]\"}; set m"));
}

/// An interpreter with both modules, the files of the host for a font of
/// the book, a document `$d`, and the font as `$font` and as `$f` of the
/// document.
fn testInterp(it: *Interp) !void {
    try it.init(t.allocator);
    errdefer it.deinit();
    try it.allow(@backingInt(interp.Capability.channels) | @backingInt(interp.Capability.file));
    try @import("../fsroot.zig").setHost(it);
    _ = try it.eval(
        \\package require ztcl::pdf
        \\package require ztcl::typeset
        \\set fh [open book/fonts/SourceSerif4-Regular.ttf rb]; set bytes [read $fh]; close $fh
        \\set font [ztcl::typeset font load $bytes]
        \\set d [ztcl::pdf create]
        \\set f [ztcl::pdf font $d $bytes]
    );
}

test "ztcl::typeset: markdown names itself in its usage (#762)" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    const usage = "wrong # args: should be \"ztcl::typeset markdown doc text -fonts dict ?-style dict? ?-run prefix?\" | TCL WRONGARGS";
    try t.expectEqualStrings(usage, try outcome(&it, "ztcl::typeset markdown"));
    try t.expectEqualStrings(usage, try outcome(&it, "ztcl::typeset markdown $d x"));
    try t.expectEqualStrings(usage, try outcome(&it, "ztcl::typeset markdown $d x -style {}"));
    try t.expectEqualStrings("wrong # args: should be \"ztcl::typeset book doc chapters -fonts dict ?-style dict? ?-run prefix? ?-front dict?\" | TCL WRONGARGS", try outcome(&it, "ztcl::typeset book $d {}"));
}

test "ztcl::typeset: -patterns takes the patterns of a language that is not in the program (#1565)" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    try t.expectEqualStrings("no hyphenation patterns for \"de\": the languages are da, en-us, es, fr, it, or pt; -patterns takes the text of others | ZTCL TYPESET LANG", try outcome(&it, "ztcl::typeset hyphenate wort -lang de"));
    try t.expectEqualStrings("ab-ba xy-xy abb-aa", try outcome(&it,
        \\list [ztcl::typeset hyphenate abba -lang de -patterns "b1b"] [ztcl::typeset hyphenate xyxy -patterns "y1x"] [ztcl::typeset hyphenate abbaa -patterns "b1b abb-aa"]
    ));
    try t.expectEqualStrings("the text of -patterns is larger than 1 MiB | ZTCL TYPESET SIZE", try outcome(&it, "ztcl::typeset hyphenate abba -patterns [string repeat {b1b } 262145]"));
    try t.expectEqualStrings("ab-ba", try outcome(&it, "ztcl::typeset hyphenate abba -patterns [string repeat {b1b } 262144]"));
    // The program's own patterns come back, and break takes the option.
    try t.expectEqualStrings("type-set-ting abba", try outcome(&it, "list [ztcl::typeset hyphenate typesetting] [ztcl::typeset hyphenate abba]"));
    try t.expectEqualStrings("ab- babb", try outcome(&it, "lmap l [ztcl::typeset break abbabb -width 5 -patterns b1b] {dict get $l text}"));
}

test "ztcl::typeset: an unknown subcommand, option, and value have error codes (#762)" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    const sub = "unknown subcommand \"{s}\": must be book, break, epub, font, html, hyphenate, justify, markdown, pages, or svg | TCL LOOKUP SUBCOMMAND {s}";
    try t.expectEqualStrings(std.fmt.comptimePrint(sub, .{ "bogus", "bogus" }), try outcome(&it, "ztcl::typeset bogus"));
    try t.expectEqualStrings(std.fmt.comptimePrint(sub, .{ "h", "h" }), try outcome(&it, "ztcl::typeset h x"));
    try t.expectEqualStrings("unknown option \"-bogus\": the options are -width, -font, -size, -method, -hyphenate, -indent, -tolerance, -align, -lang, -patterns | TCL LOOKUP INDEX option -bogus", try outcome(&it, "ztcl::typeset justify x -width 5 -bogus 1"));
    try t.expectEqualStrings("unknown method \"bogus\": must be total or greedy | TCL LOOKUP INDEX method bogus", try outcome(&it, "ztcl::typeset break x -width 7 -method bogus"));
    try t.expectEqualStrings("unknown alignment \"up\": must be justify, left, right, or center | TCL LOOKUP INDEX alignment up", try outcome(&it, "ztcl::typeset break x -width 7 -align up"));
    try t.expectEqualStrings("-lines is 1 to 10000, -columns 1 to 100, -gap 0 to 100 | ZTCL TYPESET VALUE", try outcome(&it, "ztcl::typeset pages {3} -lines 0"));
    try t.expectEqualStrings("-width must be more than 0 | ZTCL TYPESET VALUE", try outcome(&it, "ztcl::typeset break x -width 0"));
    try t.expectEqualStrings("a chapter is a list of {name number text ?images? ?kind?} | ZTCL TYPESET VALUE", try outcome(&it, "ztcl::typeset book $d {x} -fonts [list serif $f]"));
    try t.expectEqualStrings("unknown style key \"bogus\" | TCL LOOKUP INDEX {style key} bogus", try outcome(&it, "ztcl::typeset markdown $d x -fonts [list serif $f] -style {bogus 1}"));
    // The codes of before stay.
    try t.expectEqualStrings("can not find font \"font9\" | ZTCL TYPESET HANDLE", try outcome(&it, "ztcl::typeset font metrics font9 10"));
    try t.expectEqualStrings("-fonts needs at least the key serif | ZTCL TYPESET FONTS", try outcome(&it, "ztcl::typeset markdown $d x -fonts {}"));
}

test "ztcl::typeset: font metrics and break -font give the digits of a 32-bit number (#762)" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    try t.expectEqualStrings("10.36 6.7 4.75", try outcome(&it, "set m [ztcl::typeset font metrics $font 10]; list [dict get $m ascent] [dict get $m capheight] [dict get $m xheight]"));
    // No number of a line has more than the 9 digits of a 32-bit number.
    try t.expectEqualStrings("0", try outcome(&it,
        \\set long 0
        \\foreach line [ztcl::typeset break "The quick brown fox jumps over the lazy dog and runs away" -width 120 -font $font -size 12] {
        \\    foreach n [list [dict get $line ratio] [dict get $line width] {*}[dict keys [dict get $line words]]] {
        \\        if {[string length [string map {- {} . {}} $n]] > 9} {incr long}
        \\    }
        \\}
        \\set long
    ));
}

test "ztcl::typeset: book sets a table and a table of contents with roman folios and links (#1562)" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    // One page of contents before the 2 pages of the text: 3 pages.
    try t.expectEqualStrings("3", try outcome(&it,
        \\set one "# One\n\n## Part\n\n| A | B |\n| :-- | --: |\n| x | 1 |\n| y | 2 |\n"
        \\set two "# Two\n\nText."
        \\dict get [ztcl::typeset book $d [list [list one 1 $one] [list two 2 $two]] -fonts [list serif $f] -style {toc 2 toc_title Inhalt}] pages
    ));
    const bytes = try outcome(&it, "ztcl::pdf bytes $d");
    try t.expect(std.mem.indexOf(u8, bytes, "/S /r /St 1") != null);
    try t.expect(std.mem.indexOf(u8, bytes, "/S /D /St 1") != null);
    // One link for each entry: two chapters and one section.
    try t.expectEqual(@as(usize, 3), std.mem.count(u8, bytes, "/Subtype /Link"));
    // A table wider than the measure is a message; a long entry of the
    // contents ends with an ellipsis.
    try t.expectEqualStrings("1", try outcome(&it,
        \\set w [string repeat x 60]
        \\set r [ztcl::typeset book $d [list [list w 1 "# [string repeat Long 30]\n\n| $w | $w |\n| - | - |\n| a | b |\n"]] -fonts [list serif $f] -style {toc 1}]
        \\llength [lsearch -all [dict get $r messages] {*a table is*}]
    ));
    try t.expectEqualStrings("toc is from 0 to 3 | ZTCL TYPESET VALUE", try outcome(&it, "ztcl::typeset book $d {} -fonts [list serif $f] -style {toc 4}"));
}

test "ztcl::typeset: book takes the keys of the look of a manual: colors, flags, and folios" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    // A ruled table with its label, a framed code block, numbered headings
    // in capitals with a rule, and folios such as "Page 1-1".
    try t.expectEqualStrings("1", try outcome(&it,
        \\set one "# One\n\n## Part\n\n| A | B |\n| :-- | --: |\n| x | 1 |\n\n```\ncode\n```\n"
        \\set st {head_upper 1 head_bold 1 number_inline 1 head_rule 1 table_grid 1 table_label 1 code_frame 1 folio_chapter 1 opener_lines 6 folio_word {Page } accent #9e2a1b text #1e1c18 gray #575146 link #9e2a1b code_bg #f5f2ea aside_bg #f5f2ea aside_bar #9e2a1b rule #8a836f}
        \\dict get [ztcl::typeset book $d [list [list one 1 $one]] -fonts [list serif $f] -style $st] pages
    ));
    try t.expectEqualStrings("a color is #rrggbb: \"red\" | ZTCL TYPESET VALUE", try outcome(&it, "ztcl::typeset book $d {} -fonts [list serif $f] -style {accent red}"));
    try t.expectEqualStrings("a color is #rrggbb: \"#12345g\" | ZTCL TYPESET VALUE", try outcome(&it, "ztcl::typeset book $d {} -fonts [list serif $f] -style {rule #12345g}"));
    try t.expectEqualStrings("opener_lines is from 5 to 20 | ZTCL TYPESET VALUE", try outcome(&it, "ztcl::typeset book $d {} -fonts [list serif $f] -style {opener_lines 4}"));
    try t.expectEqualStrings("table_grid is 0 or 1 | ZTCL TYPESET VALUE", try outcome(&it, "ztcl::typeset book $d {} -fonts [list serif $f] -style {table_grid 2}"));
}

test "ztcl::typeset: book leaves a line of the grid below the box of an aside, and below a list with list_space" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    // The lines of 15 points between two texts of the book. The box of an
    // aside goes into the line below it, so the next text stands one further.
    _ = try it.eval(
        \\proc steps {md from to args} {
        \\    set d [ztcl::pdf create]
        \\    set f [ztcl::pdf font $d $::bytes]
        \\    ztcl::typeset book $d [list [list one 1 $md]] -fonts [list serif $f] -style [list size 10.4 leading 15 {*}$args]
        \\    set r [ztcl::pdf open [ztcl::pdf bytes $d]]
        \\    lassign [lmap w [list $from $to] {lindex [dict get [lindex [ztcl::pdf search $r $w] 0] boxes] 0 1}] a b
        \\    ztcl::pdf delete $d; ztcl::pdf delete $r
        \\    return [expr {round(($a - $b) / 15.0)}]
        \\}
        \\set aside "# One\n\nText.\n\n> \[!NOTE]\n> The boxed words.\n\n"
        \\set list "# One\n\nText.\n\n- first\n- second\n\n"
    );
    try t.expectEqualStrings("2 2 2 2", try outcome(&it, "list [steps ${aside}Below. boxed Below] [steps \"${aside}- point\" boxed point] [steps \"${aside}> \\[!NOTE]\\n> Another.\" boxed Another] [steps \"${list}> \\[!NOTE]\\n> Another.\" second Another]"));
    try t.expectEqualStrings("1 2 1", try outcome(&it, "list [steps ${list}Below. second Below] [steps ${list}Below. second Below list_space 1] [steps $list first second list_space 1]"));
    try t.expectEqualStrings("list_space is 0 or 1 | ZTCL TYPESET VALUE", try outcome(&it, "steps $list first second list_space 2"));
}

test "ztcl::typeset: book sets front matter, parts, and chapters on right-hand pages (#1591)" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    // With no recto: 4 pages of front matter, 1 of contents, the part
    // page, and the 2 chapters.
    try t.expectEqualStrings("8", try outcome(&it,
        \\set ch [list [list p 0 Start {} part] [list a 1 "# One\n\nText."] [list b 2 "# Two\n\nText."]]
        \\set front {title Book subtitle {A test} author Someone publisher Press notice "Line one.\nLine two."}
        \\dict get [ztcl::typeset book $d $ch -fonts [list serif $f] -style {toc 1} -front $front] pages
    ));
    // With recto: a blank page after the contents, and a blank page
    // before each chapter that would start on an even folio: the part
    // is folio 1, the chapters 3 and 5.
    try t.expectEqualStrings("11", try outcome(&it,
        \\dict get [ztcl::typeset book $d $ch -fonts [list serif $f] -style {toc 1 recto 1} -front $front] pages
    ));
    const bytes = try outcome(&it, "ztcl::pdf bytes $d");
    try t.expect(std.mem.indexOf(u8, bytes, "/S /r /St 1") != null);
    try t.expect(std.mem.indexOf(u8, bytes, "/S /D /St 1") != null);
    try t.expectEqualStrings("the kind of a chapter is chapter or part | ZTCL TYPESET VALUE", try outcome(&it, "ztcl::typeset book $d {{x 0 T {} volume}} -fonts [list serif $f]"));
    try t.expectEqualStrings("unknown front key \"isbn\" | TCL LOOKUP INDEX {front key} isbn", try outcome(&it, "ztcl::typeset book $d {} -fonts [list serif $f] -front {isbn 1}"));
    try t.expectEqualStrings("recto is 0 or 1 | ZTCL TYPESET VALUE", try outcome(&it, "ztcl::typeset book $d {} -fonts [list serif $f] -style {recto 2}"));
}

test "ztcl::typeset: book wraps long code lines and splits a long table row and code across pages (#1577)" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    // A code line of 200 columns wraps, with a comment after it and a shell
    // command with ` \`: nothing goes past the margin.
    try t.expectEqualStrings("0 0", try outcome(&it,
        \\set long "set x \[list [string repeat {alpha::beta } 18]\] ;# [string repeat {note } 20]"
        \\set sh "\$ ztcl [string repeat {--allow file } 15]"
        \\set r [ztcl::typeset book $d [list [list c 1 "# C\n\n```tcl\n$long\n```\n\n```sh\n$sh\n```\n"]] -fonts [list serif $f]]
        \\list [dict get $r code_wide] [dict get $r overfull]
    ));
    // A table of many rows of several lines goes across pages with no page
    // that ends short, and its columns fit in the measure.
    try t.expectEqualStrings("0 0", try outcome(&it,
        \\set rows "| Name | Text |\n| - | - |\n"
        \\for {set i 0} {$i < 30} {incr i} { append rows "| row $i | [string repeat {word } 40] |\n" }
        \\set r [ztcl::typeset book $d [list [list t 1 "# T\n\n$rows"]] -fonts [list serif $f]]
        \\list [dict get $r short_pages] [dict get $r overfull]
    ));
}

/// The options of `bytes` that encrypt the file, or null for none.
fn encryptOptions(it: *Interp, opts: []const Value) Error!?pdf.Encrypt {
    if (opts.len == 0) return null;
    var revision: u8 = 6;
    var user: []const u8 = "";
    var owner: ?[]const u8 = null;
    var perms: std.ArrayList(reader.crypt.Permission) = .empty;
    var all = true;
    var i: usize = 0;
    while (i < opts.len) : (i += 2) {
        const o = try it.str(opts[i]);
        const v = opts[i + 1];
        if (std.mem.eql(u8, o, "-encrypt")) {
            const m = try it.str(v);
            if (std.mem.eql(u8, m, "aes256")) {
                revision = 6;
            } else if (std.mem.eql(u8, m, "aes128")) {
                revision = 4;
            } else return it.failWord("TCL LOOKUP INDEX method", m, "bad method \"{s}\": must be aes256 or aes128", .{m});
        } else if (std.mem.eql(u8, o, "-password")) {
            user = try it.str(v);
        } else if (std.mem.eql(u8, o, "-ownerpassword")) {
            owner = try it.str(v);
        } else if (std.mem.eql(u8, o, "-permissions")) {
            all = false;
            perms.clearRetainingCapacity();
            for (try it.list(v)) |pv| {
                const name = try it.str(pv);
                const p = std.meta.stringToEnum(reader.crypt.Permission, name) orelse
                    return it.failWord("TCL LOOKUP INDEX permission", name, "bad permission \"{s}\": must be print, print-high, modify, copy, annotate, fill, assemble, or accessibility", .{name});
                try perms.append(it.alloc(), p);
            }
        } else return it.failWord("TCL LOOKUP INDEX option", o, "bad option \"{s}\": must be -encrypt, -objectstreams, -ownerpassword, -password, or -permissions", .{o});
    }
    if (it.capabilities & @backingInt(interp.Capability.random) == 0)
        return it.failCode("ZTCL PDF CAPABILITY", "an encrypted file needs the capability random for its keys", .{});
    // The keys and IVs, and a random owner password when none is given,
    // so that the permissions hold for each reader.
    var seed: [96 + 16]u8 = undefined;
    // A WebAssembly build has no entropy of the system.
    if (comptime @import("builtin").cpu.arch.isWasm())
        return it.failCode("ZTCL PDF CAPABILITY", "an encrypted file needs the entropy of the system, which a WebAssembly build has not", .{});
    @import("../isoproto.zig").entropy(&seed);
    const owner_pw = owner orelse try std.fmt.allocPrint(it.alloc(), "{x}", .{seed[96..112]});
    if (all) {
        try perms.appendSlice(it.alloc(), std.enums.values(reader.crypt.Permission));
    } else {
        // A screen reader may always read the text (PDF 2.0, 7.6.4.2).
        try perms.append(it.alloc(), .accessibility);
    }
    return .{ .revision = revision, .user = user, .owner = owner_pw, .permissions = perms.items, .seed = seed[0..96].* };
}

test "ztcl::typeset: book keeps a heading with the lines after it (#1600)" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    // A heading at the foot of a page goes to the next page with the two
    // lines of the list after it.
    try t.expectEqualStrings("0", try outcome(&it,
        \\set src "# H\n\n[string repeat {Line of text. } 300]\n\n## Last\n\n- one\n- two\n"
        \\set bad 0
        \\for {set n 12} {$n < 40} {incr n} {
        \\    set x [ztcl::pdf create -compress 0]; set fx [ztcl::pdf font $x $bytes]
        \\    ztcl::typeset book $x [list [list h 1 $src]] -fonts [list serif $fx] -style [list lines $n]
        \\    set b [ztcl::pdf bytes $x]; ztcl::pdf delete $x
        \\    set head [lindex [regexp -all -inline {/Dest \[(\d+) 0 R /XYZ 0 } $b] end]
        \\    set last 0
        \\    foreach {- p} [regexp -all -inline {(\d+) 0 obj\s*<< /Type /Page } $b] { set last [expr {max($last, $p)}] }
        \\    if {$head != $last} { incr bad }
        \\}
        \\set bad
    ));
}

test "ztcl::typeset: book sets inline HTML (#1598)" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    // Inline HTML: a key, a superscript, and a break set with no message;
    // another tag is a message, and its text stays.
    try t.expectEqualStrings("{{the HTML tag <span> is not in the book: its text stays}}", try outcome(&it,
        \\set r [ztcl::typeset book $d [list [list k 1 "# K\n\nPress <kbd>Ctrl</kbd>, x<sup>2</sup><br>and <span>this</span>."]] -fonts [list serif $f]]
        \\list [dict get $r messages]
    ));
}

test "ztcl::typeset: book links to chapters and headings with their pages (#1599)" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    // A link to another chapter and to a heading of it goes to its place
    // in the book; a link to a file that is not in the book is a message.
    try t.expectEqualStrings("1 {{unknown link target \"gone.md\"}}", try outcome(&it,
        \\set x [ztcl::pdf create -compress 0]; set fx [ztcl::pdf font $x $bytes]
        \\set one "# One\n\nSee \[two\](two.md), \[its part\](two.md#the-part), and \[gone\](gone.md)."
        \\set two "# Two\n\n## The part\n\nText."
        \\set r [ztcl::typeset book $x [list [list docs/one.md 1 $one] [list docs/two.md 2 $two]] -fonts [list serif $fx]]
        \\set b [ztcl::pdf bytes $x]; ztcl::pdf delete $x
        \\list [expr {[regexp -all {/Subtype /Link[^>]*/Dest} $b] >= 2}] [dict get $r messages]
    ));
}

test "ztcl::typeset: book links to a heading by the anchor of GitHub and of the site (#2444)" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    // "One & Two" has the anchor one--two on GitHub and one-two in the
    // HTML of ztcl::markdown: a link of either form goes to the heading.
    try t.expectEqualStrings("1 {}", try outcome(&it,
        \\set x [ztcl::pdf create -compress 0]; set fx [ztcl::pdf font $x $bytes]
        \\set a "# A\n\n## One & Two\n\nText."
        \\set b "# B\n\nSee \[one\](../README.md#one-two) and \[two\](../README.md#one--two)."
        \\set r [ztcl::typeset book $x [list [list README.md 1 $a] [list docs/b.md 2 $b]] -fonts [list serif $fx]]
        \\set p [ztcl::pdf bytes $x]; ztcl::pdf delete $x
        \\list [expr {[regexp -all {/Subtype /Link[^>]*/Dest} $p] >= 2}] [dict get $r messages]
    ));
}

test "ztcl::pdf: readDocument gives the document of a handle to a host in Zig (ztk#1756)" {
    var it: Interp = undefined;
    try pdfTestInterp(&it);
    defer it.deinit();
    _ = try it.eval("ztcl::pdf text $d $p $f 12 72 700 Hello");
    const d = try readDocument(&it, try it.eval("set d"));
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var cache: std.AutoHashMapUnmanaged(u32, *reader.fonts.Font) = .empty;
    const dl = try reader.display.page(d, arena.allocator(), 0, &cache, true);
    var glyphs: usize = 0;
    for (dl.items) |item| glyphs += @intFromBool(item.kind == .glyph);
    try std.testing.expectEqual(@as(usize, 5), glyphs);
    try std.testing.expectEqualStrings("can not find document \"pdf9\" | ZTCL PDF HANDLE", try pdfOutcome(&it, "ztcl::pdf pages pdf9"));
    try std.testing.expectError(error.TclError, readDocument(&it, .{ .str = "pdf9" }));
}

test "ztcl::typeset: epub and html write a book (#1563)" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    try t.expectEqualStrings("PK 1", try outcome(&it,
        \\set z [ztcl::typeset epub {{One 1 "# One\n\nText."}} -front {title T lang de}]
        \\list [string range $z 0 1] [expr {[string first "<dc:language>de" $z] > 0}]
    ));
    try t.expectEqualStrings("1", try outcome(&it,
        \\set h [ztcl::typeset html {{One 1 "# One\n\nA & b."}}]
        \\expr {[string first "<p>A &amp; b.</p>" $h] > 0}
    ));
    try t.expectEqualStrings("unknown front key \"x\" | TCL LOOKUP INDEX {front key} x", try outcome(&it, "ztcl::typeset html {} -front {x 1}"));
}
