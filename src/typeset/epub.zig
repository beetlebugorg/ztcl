//! The EPUB 3 and HTML writer of the typesetter, for
//! `ztcl::typeset epub` and `ztcl::typeset html`.
//!
//! Each chapter goes through the Markdown reader of `md.zig`, and each
//! block becomes an element of XHTML: a heading `h1` to `h4` with its
//! id, a paragraph, a `pre` for code, `ul` or `ol` around a run of list
//! items, an `aside` with the class of its kind, a `figure` with its
//! picture and caption, and a `table` with the alignment of each
//! column. The text is escaped for XML, so each file is well formed.
//!
//! EPUB: one XHTML file for each chapter (`text/chN.xhtml`), the
//! navigation document (`nav.xhtml`) with a link to each chapter and
//! to each heading of level 2, the package file (`content.opf`) with
//! the manifest and the spine, and `META-INF/container.xml`. The
//! archive starts with the entry `mimetype`, stored, as the standard
//! asks. Pictures go in `images/` under their path in the Markdown. A
//! cross reference `#id` becomes a link to the file of the chapter
//! that has the id. The fonts of the caller go in `fonts/` as they
//! are, and the style sheet names them. The time of each zip entry is fixed and the
//! identifier comes from a hash of the text, the metadata, the pictures,
//! and the fonts, so the same book gives the same bytes, and a new
//! edition has its own identifier.
//!
//! HTML: one document with each chapter in a `section`, where a cross
//! reference stays `#id` and a picture stays at its path.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const md = @import("md.zig");
const zipwrite = @import("../zipwrite.zig");

const Allocator = std.mem.Allocator;
const Out = std.ArrayList(u8);

pub const Image = struct { path: []const u8, bytes: []const u8 };

/// The faces of a book, in the order of `Meta.fonts`.
pub const faces = [_][]const u8{ "serif", "italic", "bold", "bolditalic", "sans", "sansbold", "mono", "monobold" };

pub const Chapter = struct {
    name: []const u8,
    source: []const u8,
    images: []const Image = &.{},
};

pub const Meta = struct {
    title: []const u8 = "Untitled",
    author: []const u8 = "",
    lang: []const u8 = "en",
    /// The value of `dcterms:modified`.
    modified: []const u8 = "2000-01-01T00:00:00Z",
    /// The bytes of the font file of each face, or empty. For EPUB only.
    fonts: [faces.len][]const u8 = @splat(""),
};

pub const Error = error{ OutOfMemory, TooLarge };

/// `s` with `&`, `<`, `>`, and `"` escaped for XML. A control character
/// that XML 1.0 does not have becomes U+FFFD.
fn esc(a: Allocator, out: *Out, s: []const u8) !void {
    for (s) |c| switch (c) {
        '&' => try out.appendSlice(a, "&amp;"),
        '<' => try out.appendSlice(a, "&lt;"),
        '>' => try out.appendSlice(a, "&gt;"),
        '"' => try out.appendSlice(a, "&quot;"),
        0...8, 11, 12, 14...31 => try out.appendSlice(a, "\u{FFFD}"),
        else => try out.append(a, c),
    };
}

/// Where each id of the book is: its chapter index.
const Ids = std.StringHashMapUnmanaged(usize);

const Ctx = struct {
    a: Allocator,
    ids: *const Ids,
    /// With epub, links to ids of other chapters name their file.
    epub: bool,
    chapter: usize,
    /// The text of each id, for a cross reference with no text.
    titles: *const std.StringHashMapUnmanaged([]const u8),
    /// The name in the archive of a picture whose path has other bytes in
    /// an earlier chapter.
    renamed: *const std.StringHashMapUnmanaged([]const u8) = &.empty,
};

fn href(c: Ctx, out: *Out, link: []const u8) !void {
    if (c.epub and link.len > 1 and link[0] == '#') {
        if (c.ids.get(link[1..])) |ch| if (ch != c.chapter) {
            try out.print(c.a, "ch{d}.xhtml", .{ch + 1});
        };
    }
    try esc(c.a, out, link);
}

fn spans(c: Ctx, out: *Out, ss: []const md.Span) !void {
    for (ss) |s| switch (s.kind) {
        .index, .tag => {},
        .brk => try out.appendSlice(c.a, "<br/>"),
        .xref => {
            try out.appendSlice(c.a, "<a href=\"");
            try href(c, out, s.link);
            try out.appendSlice(c.a, "\">");
            const txt = if (s.text.len > 0) s.text else c.titles.get(if (s.link.len > 0 and s.link[0] == '#') s.link[1..] else s.link) orelse s.link;
            try esc(c.a, out, txt);
            try out.appendSlice(c.a, "</a>");
        },
        .text => {
            const tags = [_]struct { on: bool, name: []const u8 }{
                .{ .on = s.link.len > 0, .name = "a" },
                .{ .on = s.style.strong, .name = "strong" },
                .{ .on = s.style.em, .name = "em" },
                .{ .on = s.style.code, .name = "code" },
                .{ .on = s.style.kbd, .name = "kbd" },
                .{ .on = s.style.sup, .name = "sup" },
                .{ .on = s.style.sub, .name = "sub" },
            };
            for (tags) |tg| if (tg.on) {
                if (tg.name[0] == 'a') {
                    try out.appendSlice(c.a, "<a href=\"");
                    try href(c, out, s.link);
                    try out.appendSlice(c.a, "\">");
                } else try out.print(c.a, "<{s}>", .{tg.name});
            };
            try esc(c.a, out, s.text);
            var k = tags.len;
            while (k > 0) {
                k -= 1;
                if (tags[k].on) try out.print(c.a, "</{s}>", .{tags[k].name});
            }
        },
    };
}

fn idAttr(c: Ctx, out: *Out, id: []const u8) !void {
    if (id.len == 0) return;
    try out.appendSlice(c.a, " id=\"");
    try esc(c.a, out, id);
    try out.append(c.a, '"');
}

fn imagePath(c: Ctx, out: *Out, file: []const u8) !void {
    if (c.epub) try out.appendSlice(c.a, "../images/");
    try esc(c.a, out, c.renamed.get(file) orelse file);
}

fn blocks(c: Ctx, out: *Out, bs: []const md.Block) Error!void {
    var i: usize = 0;
    while (i < bs.len) {
        const b = bs[i];
        if (b.kind == .item) {
            const list = if (b.ordinal > 0) "ol" else "ul";
            try out.print(c.a, "<{s}>\n", .{list});
            while (i < bs.len and bs[i].kind == .item and (bs[i].ordinal > 0) == (b.ordinal > 0)) : (i += 1) {
                try out.appendSlice(c.a, "<li>");
                // The text of an item is a paragraph in its children:
                // one paragraph alone goes in the item with no `p`.
                const kids = bs[i].children;
                if (kids.len == 1 and kids[0].kind == .para) {
                    try spans(c, out, kids[0].spans);
                } else if (kids.len > 0) {
                    try out.append(c.a, '\n');
                    try blocks(c, out, kids);
                }
                try out.appendSlice(c.a, "</li>\n");
            }
            try out.print(c.a, "</{s}>\n", .{list});
            continue;
        }
        switch (b.kind) {
            .item => unreachable,
            .heading => {
                const lv = @min(@max(b.level, 1), 6);
                try out.print(c.a, "<h{d}", .{lv});
                try idAttr(c, out, b.id);
                try out.append(c.a, '>');
                if (b.number.len > 0) {
                    try esc(c.a, out, b.number);
                    try out.append(c.a, ' ');
                }
                try spans(c, out, b.spans);
                try out.print(c.a, "</h{d}>\n", .{lv});
            },
            .para => {
                try out.appendSlice(c.a, "<p");
                try idAttr(c, out, b.id);
                try out.append(c.a, '>');
                try spans(c, out, b.spans);
                try out.appendSlice(c.a, "</p>\n");
            },
            .code => {
                try out.appendSlice(c.a, "<pre");
                if (b.output) try out.appendSlice(c.a, " class=\"output\"");
                try out.appendSlice(c.a, "><code");
                if (b.lang.len > 0) {
                    try out.appendSlice(c.a, " class=\"language-");
                    try esc(c.a, out, b.lang);
                    try out.append(c.a, '"');
                }
                try out.append(c.a, '>');
                try esc(c.a, out, b.text);
                try out.appendSlice(c.a, "</code></pre>\n");
            },
            .aside => {
                try out.appendSlice(c.a, "<aside class=\"");
                for (b.aside) |ch| try out.append(c.a, std.ascii.toLower(ch));
                if (b.aside.len == 0) try out.appendSlice(c.a, "quote");
                try out.appendSlice(c.a, "\">\n");
                try blocks(c, out, b.children);
                try out.appendSlice(c.a, "</aside>\n");
            },
            .figure => {
                try out.appendSlice(c.a, "<figure");
                try idAttr(c, out, b.id);
                try out.appendSlice(c.a, "><img src=\"");
                try imagePath(c, out, b.text);
                try out.appendSlice(c.a, "\" alt=\"");
                for (b.spans) |s| try esc(c.a, out, s.text);
                try out.appendSlice(c.a, "\"/>");
                if (b.spans.len > 0) {
                    try out.appendSlice(c.a, "<figcaption>");
                    try spans(c, out, b.spans);
                    try out.appendSlice(c.a, "</figcaption>");
                }
                try out.appendSlice(c.a, "</figure>\n");
            },
            .table => {
                try out.appendSlice(c.a, "<table>\n");
                for (b.rows, 0..) |row, r| {
                    const cell = if (r == 0) "th" else "td";
                    try out.appendSlice(c.a, "<tr>");
                    for (row, 0..) |sp, k| {
                        try out.print(c.a, "<{s}", .{cell});
                        if (k < b.aligns.len and b.aligns[k] != .left) try out.print(c.a, " style=\"text-align: {s}\"", .{@tagName(b.aligns[k])});
                        try out.append(c.a, '>');
                        try spans(c, out, sp);
                        try out.print(c.a, "</{s}>", .{cell});
                    }
                    try out.appendSlice(c.a, "</tr>\n");
                }
                try out.appendSlice(c.a, "</table>\n");
            },
        }
        i += 1;
    }
}

/// The plain text of the spans of a heading, for a title.
fn plain(a: Allocator, ss: []const md.Span) ![]const u8 {
    var out: Out = .empty;
    for (ss) |s| if (s.kind == .text or s.kind == .xref) try out.appendSlice(a, s.text);
    return out.items;
}

const Book = struct {
    parsed: []const []md.Block,
    ids: Ids = .empty,
    titles: std.StringHashMapUnmanaged([]const u8) = .empty,
};

fn read(a: Allocator, chapters: []const Chapter) Error!Book {
    const parsed = try a.alloc([]md.Block, chapters.len);
    var b: Book = .{ .parsed = parsed };
    for (chapters, 0..) |ch, n| {
        parsed[n] = try md.parse(a, ch.source);
        try note(a, &b, parsed[n], n);
    }
    return b;
}

fn note(a: Allocator, b: *Book, bs: []const md.Block, n: usize) Error!void {
    for (bs) |blk| {
        if (blk.id.len > 0) {
            try b.ids.put(a, blk.id, n);
            try b.titles.put(a, blk.id, try plain(a, blk.spans));
        }
        try note(a, b, blk.children, n);
    }
}

const css =
    \\body { font-family: serif; line-height: 1.4; }
    \\pre { white-space: pre-wrap; font-size: 0.9em; }
    \\aside { border-left: 3px solid #888; padding-left: 1em; }
    \\figure { text-align: center; }
    \\img { max-width: 100%; }
    \\table { border-collapse: collapse; }
    \\th, td { border: 1px solid #888; padding: 0.2em 0.5em; }
    \\
;

fn head(a: Allocator, out: *Out, m: Meta, title: []const u8, sheet: ?[]const u8) !void {
    try out.appendSlice(a, "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE html>\n<html xmlns=\"http://www.w3.org/1999/xhtml\"");
    if (sheet != null) try out.appendSlice(a, " xmlns:epub=\"http://www.idpf.org/2007/ops\"");
    try out.appendSlice(a, " lang=\"");
    try esc(a, out, m.lang);
    try out.appendSlice(a, "\" xml:lang=\"");
    try esc(a, out, m.lang);
    try out.appendSlice(a, "\">\n<head>\n<meta charset=\"UTF-8\"/>\n<title>");
    try esc(a, out, title);
    try out.appendSlice(a, "</title>\n");
    if (sheet) |h| try out.print(a, "<link rel=\"stylesheet\" type=\"text/css\" href=\"{s}\"/>\n", .{h}) else {
        try out.appendSlice(a, "<style>\n");
        try out.appendSlice(a, css);
        try out.appendSlice(a, "</style>\n");
    }
    try out.appendSlice(a, "</head>\n<body>\n");
}

/// One XHTML document of the book. The result lives in `a`.
pub fn html(a: Allocator, chapters: []const Chapter, m: Meta) Error![]u8 {
    const b = try read(a, chapters);
    var out: Out = .empty;
    try head(a, &out, m, m.title, null);
    for (b.parsed, 0..) |bs, n| {
        try out.appendSlice(a, "<section>\n");
        try blocks(.{ .a = a, .ids = &b.ids, .epub = false, .chapter = n, .titles = &b.titles }, &out, bs);
        try out.appendSlice(a, "</section>\n");
    }
    try out.appendSlice(a, "</body>\n</html>\n");
    return out.items;
}

fn mediaType(path: []const u8) []const u8 {
    const ext = std.fs.path.extension(path);
    const types = [_][2][]const u8{ .{ ".png", "image/png" }, .{ ".jpg", "image/jpeg" }, .{ ".jpeg", "image/jpeg" }, .{ ".gif", "image/gif" }, .{ ".svg", "image/svg+xml" }, .{ ".webp", "image/webp" } };
    for (types) |ty| if (std.ascii.eqlIgnoreCase(ext, ty[0])) return ty[1];
    return "application/octet-stream";
}

/// Adds a part of the book to its identifier. The length goes in too, so
/// two parts do not give the hash of two others with the same joined text.
fn hashPart(h: *std.hash.Wyhash, part: []const u8) void {
    var len: [8]u8 = undefined;
    std.mem.writeInt(u64, &len, part.len, .little);
    h.update(&len);
    h.update(part);
}

const FontKind = struct { ext: []const u8, media: []const u8 };

/// The kind of a font file from its first bytes: one of the core font
/// types of EPUB 3, or null.
pub fn fontKind(bytes: []const u8) ?FontKind {
    if (bytes.len < 4) return null;
    const kinds = [_]struct { [4]u8, FontKind }{
        .{ .{ 0, 1, 0, 0 }, .{ .ext = "ttf", .media = "font/ttf" } },
        .{ "true".*, .{ .ext = "ttf", .media = "font/ttf" } },
        .{ "OTTO".*, .{ .ext = "otf", .media = "font/otf" } },
        .{ "wOFF".*, .{ .ext = "woff", .media = "font/woff" } },
        .{ "wOF2".*, .{ .ext = "woff2", .media = "font/woff2" } },
    };
    for (kinds) |k| if (std.mem.eql(u8, &k[0], bytes[0..4])) return k[1];
    return null;
}

/// The style sheet of the archive with a rule for each font, and the
/// entry and the line of the manifest of each font file. Two faces with
/// the same bytes share one file.
fn fontFiles(a: Allocator, entries: *std.ArrayList(zipwrite.Entry), manifest: *Out, m: Meta) Error![]const u8 {
    var sheet: Out = .empty;
    var files: [faces.len][]const u8 = undefined;
    var family: [3]bool = @splat(false);
    for (m.fonts, faces, 0..) |bytes, face, n| {
        const kind = fontKind(bytes) orelse continue;
        files[n] = for (m.fonts[0..n], files[0..n]) |old, file| {
            if (std.mem.eql(u8, old, bytes)) break file;
        } else new: {
            const file = try std.fmt.allocPrint(a, "fonts/{s}.{s}", .{ face, kind.ext });
            try entries.append(a, .{ .name = try std.fmt.allocPrint(a, "OEBPS/{s}", .{file}), .data = bytes });
            try manifest.print(a, "<item id=\"font-{s}\" href=\"{s}\" media-type=\"{s}\"/>\n", .{ face, file, kind.media });
            break :new file;
        };
        const f: usize = if (n < 4) 0 else if (n < 6) 1 else 2;
        family[f] = true;
        try sheet.print(a, "@font-face {{ font-family: \"book {s}\"; font-weight: {s}; font-style: {s}; src: url({s}); }}\n", .{
            ([_][]const u8{ "serif", "sans", "mono" })[f],
            if (std.mem.startsWith(u8, face, "bold") or std.mem.endsWith(u8, face, "bold")) "bold" else "normal",
            if (std.mem.endsWith(u8, face, "italic")) "italic" else "normal",
            files[n],
        });
    }
    try sheet.appendSlice(a, css);
    if (family[0]) try sheet.appendSlice(a, "body { font-family: \"book serif\", serif; }\n");
    if (family[1]) try sheet.appendSlice(a, "h1, h2, h3, h4, h5, h6, th { font-family: \"book sans\", sans-serif; }\n");
    if (family[2]) try sheet.appendSlice(a, "pre, code, kbd { font-family: \"book mono\", monospace; }\n");
    return sheet.items;
}

/// The bytes of an EPUB 3 archive of the book. The result lives in `a`.
pub fn epub(a: Allocator, chapters: []const Chapter, m: Meta) Error![]u8 {
    const b = try read(a, chapters);
    var entries: std.ArrayList(zipwrite.Entry) = .empty;
    try entries.append(a, .{ .name = "mimetype", .data = "application/epub+zip" });
    try entries.append(a, .{ .name = "META-INF/container.xml", .data =
        \\<?xml version="1.0" encoding="UTF-8"?>
        \\<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
        \\<rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
        \\</container>
        \\
    });
    var manifest: Out = .empty;
    try entries.append(a, .{ .name = "OEBPS/style.css", .data = try fontFiles(a, &entries, &manifest, m) });
    var nav: Out = .empty;
    try head(a, &nav, m, m.title, "style.css");
    try nav.appendSlice(a, "<nav epub:type=\"toc\" id=\"toc\"><h1>Contents</h1>\n<ol>\n");
    var spine: Out = .empty;
    var hash = std.hash.Wyhash.init(0);
    for ([_][]const u8{ m.title, m.author, m.lang, m.modified }) |part| hashPart(&hash, part);
    for (m.fonts) |part| hashPart(&hash, part);
    // The bytes of each picture by its name in the archive: two chapters
    // with the same picture share one entry.
    var pictures: std.StringHashMapUnmanaged([]const u8) = .empty;
    for (b.parsed, 0..) |bs, n| {
        hashPart(&hash, chapters[n].name);
        hashPart(&hash, chapters[n].source);
        for (chapters[n].images) |img| {
            hashPart(&hash, img.path);
            hashPart(&hash, img.bytes);
        }
        hash.update("\n");
        var page: Out = .empty;
        const title = chapters[n].name;
        try head(a, &page, m, title, "../style.css");
        var renamed: std.StringHashMapUnmanaged([]const u8) = .empty;
        for (chapters[n].images) |img| {
            var name = img.path;
            if (pictures.get(name)) |old| {
                if (std.mem.eql(u8, old, img.bytes)) continue;
                name = try std.fmt.allocPrint(a, "ch{d}/{s}", .{ n + 1, img.path });
                try renamed.put(a, img.path, name);
            }
            try pictures.put(a, name, img.bytes);
            const k = entries.items.len;
            try entries.append(a, .{ .name = try std.fmt.allocPrint(a, "OEBPS/images/{s}", .{name}), .data = img.bytes });
            try manifest.print(a, "<item id=\"img{d}\" href=\"images/", .{k});
            try esc(a, &manifest, name);
            try manifest.print(a, "\" media-type=\"{s}\"/>\n", .{mediaType(name)});
        }
        try blocks(.{ .a = a, .ids = &b.ids, .epub = true, .chapter = n, .titles = &b.titles, .renamed = &renamed }, &page, bs);
        try page.appendSlice(a, "</body>\n</html>\n");
        try entries.append(a, .{ .name = try std.fmt.allocPrint(a, "OEBPS/text/ch{d}.xhtml", .{n + 1}), .data = page.items });
        try manifest.print(a, "<item id=\"ch{d}\" href=\"text/ch{d}.xhtml\" media-type=\"application/xhtml+xml\"/>\n", .{ n + 1, n + 1 });
        try spine.print(a, "<itemref idref=\"ch{d}\"/>\n", .{n + 1});
        try nav.print(a, "<li><a href=\"text/ch{d}.xhtml\">", .{n + 1});
        try esc(a, &nav, title);
        try nav.appendSlice(a, "</a>");
        var subs: usize = 0;
        for (bs) |blk| if (blk.kind == .heading and blk.level == 2 and blk.id.len > 0) {
            if (subs == 0) try nav.appendSlice(a, "\n<ol>\n");
            subs += 1;
            try nav.print(a, "<li><a href=\"text/ch{d}.xhtml#", .{n + 1});
            try esc(a, &nav, blk.id);
            try nav.appendSlice(a, "\">");
            try esc(a, &nav, try plain(a, blk.spans));
            try nav.appendSlice(a, "</a></li>\n");
        };
        if (subs > 0) try nav.appendSlice(a, "</ol>\n");
        try nav.appendSlice(a, "</li>\n");
    }
    try nav.appendSlice(a, "</ol>\n</nav>\n</body>\n</html>\n");
    try entries.append(a, .{ .name = "OEBPS/nav.xhtml", .data = nav.items });
    var opf: Out = .empty;
    try opf.appendSlice(a, "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" unique-identifier=\"uid\">\n<metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">\n");
    try opf.print(a, "<dc:identifier id=\"uid\">urn:ztcl:{x:0>16}</dc:identifier>\n<dc:title>", .{hash.final()});
    try esc(a, &opf, m.title);
    try opf.appendSlice(a, "</dc:title>\n<dc:language>");
    try esc(a, &opf, m.lang);
    try opf.appendSlice(a, "</dc:language>\n");
    if (m.author.len > 0) {
        try opf.appendSlice(a, "<dc:creator>");
        try esc(a, &opf, m.author);
        try opf.appendSlice(a, "</dc:creator>\n");
    }
    try opf.appendSlice(a, "<meta property=\"dcterms:modified\">");
    try esc(a, &opf, m.modified);
    try opf.appendSlice(a, "</meta>\n</metadata>\n<manifest>\n<item id=\"nav\" href=\"nav.xhtml\" media-type=\"application/xhtml+xml\" properties=\"nav\"/>\n<item id=\"css\" href=\"style.css\" media-type=\"text/css\"/>\n");
    try opf.appendSlice(a, manifest.items);
    try opf.appendSlice(a, "</manifest>\n<spine>\n");
    try opf.appendSlice(a, spine.items);
    try opf.appendSlice(a, "</spine>\n</package>\n");
    try entries.append(a, .{ .name = "OEBPS/content.opf", .data = opf.items });
    // Stored, so the entry mimetype is not compressed.
    return zipwrite.write(a, entries.items, false);
}

const t = std.testing;

test "html escapes text and links cross references" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const out = try html(arena.allocator(), &.{
        .{ .name = "One", .source = "# One {#one}\n\nA < b & *c*.\n\n- x\n- y\n" },
        .{ .name = "Two", .source = "# Two\n\nSee [](#one).\n" },
    }, .{});
    try t.expect(std.mem.indexOf(u8, out, "A &lt; b &amp; <em>c</em>.") != null);
    try t.expect(std.mem.indexOf(u8, out, "<ul>\n<li>x</li>\n<li>y</li>\n</ul>") != null);
    try t.expect(std.mem.indexOf(u8, out, "<a href=\"#one\">One</a>") != null);
}

test "epub has mimetype first and links across chapters" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const chs = [_]Chapter{
        .{ .name = "One", .source = "# One {#one}\n\n## Part {#p}\n\nText.\n" },
        .{ .name = "Two", .source = "# Two\n\nSee [](#one).\n\n![Cap](a.png)\n", .images = &.{.{ .path = "a.png", .bytes = "PNG" }} },
    };
    const z = try epub(a, &chs, .{ .title = "B" });
    try t.expectEqualStrings("PK\x03\x04", z[0..4]);
    // The name of the first entry is at offset 30, its data after it.
    try t.expectEqualStrings("mimetypeapplication/epub+zip", z[30..58]);
    try t.expect(std.mem.indexOf(u8, z, "href=\"ch1.xhtml#one\"") != null);
    try t.expect(std.mem.indexOf(u8, z, "src=\"../images/a.png\"") != null);
    try t.expect(std.mem.indexOf(u8, z, "text/ch1.xhtml#p") != null);
    try t.expect(std.mem.indexOf(u8, z, "media-type=\"image/png\"") != null);
    try t.expectEqualSlices(u8, z, try epub(a, &chs, .{ .title = "B" }));
}

test "epub has the font files, one file for two faces with the same bytes (#1563)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: Meta = .{ .title = "B" };
    m.fonts[0] = "\x00\x01\x00\x00serif";
    m.fonts[3] = "OTTObolditalic";
    m.fonts[6] = "wOF2mono";
    m.fonts[7] = "wOF2mono";
    const z = try epub(a, &.{.{ .name = "One", .source = "# One\n" }}, m);
    for ([_][]const u8{
        "<item id=\"font-serif\" href=\"fonts/serif.ttf\" media-type=\"font/ttf\"/>",
        "<item id=\"font-bolditalic\" href=\"fonts/bolditalic.otf\" media-type=\"font/otf\"/>",
        "<item id=\"font-mono\" href=\"fonts/mono.woff2\" media-type=\"font/woff2\"/>",
        "font-family: \"book serif\"; font-weight: bold; font-style: italic; src: url(fonts/bolditalic.otf);",
        "font-family: \"book mono\"; font-weight: bold; font-style: normal; src: url(fonts/mono.woff2);",
        "body { font-family: \"book serif\", serif; }",
    }) |want| try t.expectEqual(1, std.mem.count(u8, z, want));
    try t.expectEqual(0, std.mem.count(u8, z, "font-monobold"));
    try t.expectEqual(0, std.mem.count(u8, z, "book sans"));
    try t.expectEqual(null, fontKind("GIF89a"));
    try t.expectEqual(null, fontKind(""));
}

test "epub has an identifier of its own for each edition (#1563)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ch: Chapter = .{ .name = "One", .source = "![A](a.png)\n", .images = &.{.{ .path = "a.png", .bytes = "PNG1" }} };
    var picture = ch;
    picture.images = &.{.{ .path = "a.png", .bytes = "PNG2" }};
    var font: Meta = .{ .title = "B" };
    font.fonts[0] = "OTTO";
    const books = [_][]const u8{
        try epub(a, &.{ch}, .{ .title = "B" }),
        try epub(a, &.{ch}, .{ .title = "C" }),
        try epub(a, &.{picture}, .{ .title = "B" }),
        try epub(a, &.{ch}, font),
    };
    var ids: [books.len][]const u8 = undefined;
    for (books, 0..) |z, n| {
        const at = std.mem.indexOf(u8, z, "urn:ztcl:").?;
        ids[n] = z[at..][0..25];
        for (ids[0..n]) |old| try t.expect(!std.mem.eql(u8, old, ids[n]));
    }
}

test "epub has one entry for a picture of two chapters, and drops control characters" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const z = try epub(a, &.{
        .{ .name = "One", .source = "![A](a.png)\n", .images = &.{.{ .path = "a.png", .bytes = "PNG1" }} },
        .{ .name = "Two", .source = "![A](a.png)\n", .images = &.{.{ .path = "a.png", .bytes = "PNG1" }} },
        .{ .name = "Three", .source = "![A](a.png)\n\n```\nx\x1by\n```\n", .images = &.{.{ .path = "a.png", .bytes = "PNG2" }} },
    }, .{ .title = "B" });
    try t.expectEqual(2, std.mem.count(u8, z, "<item id=\"img"));
    try t.expectEqual(2, std.mem.count(u8, z, "src=\"../images/a.png\""));
    try t.expectEqual(1, std.mem.count(u8, z, "src=\"../images/ch3/a.png\""));
    try t.expectEqual(1, std.mem.count(u8, z, "x\u{FFFD}y"));
}
