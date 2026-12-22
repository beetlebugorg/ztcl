//! The page layout of a book: Markdown chapters in, PDF pages out.
//!
//! The work goes in four steps:
//!
//! 1. Read each chapter (`md.zig`), give each heading its number, and
//!    collect the targets of the cross references. Run the code blocks
//!    with the flag `run` through the caller, and compare the output.
//! 2. Build the vertical list. Each paragraph goes through the line
//!    breaker (`knuth.zig`) and gives one item for each line. Each other
//!    block (a heading, a code block, an aside, a figure, the chapter
//!    opener) is one unit. Each item fills a whole number of lines of
//!    the baseline grid, so the body text of each page sits on the
//!    grid. A unit is centered in its lines.
//! 3. Break the list into pages. The builder fills a page item by item
//!    and ends it at the last legal break before the first item that does
//!    not fit. A break after the first line or before the last line of a
//!    paragraph is not legal (orphan and widow control), and a heading
//!    stays with the two lines after it. A figure that does not fit
//!    floats to the top of the next page, and a long code block splits.
//! 4. Render each page: the running head, the folio, the lines, the
//!    units, the links, the outline, and the targets. The index pages
//!    come last, from the index entries of each page.
//!
//! A paragraph runs through up to four passes of the line breaker: no
//! hyphens and tolerance 100, then hyphens and tolerance 200, then extra
//! stretch, then any break. The breaker sees two kinds of
//! microtypography, so the breaks take them into account. Margin
//! kerning: a period, a comma, a hyphen, or a quote at the end of a line
//! goes a part of its width into the margin, so the edge of the text
//! looks straight. Font expansion: each word of the text font can get
//! `expansion` (2% by default) wider or narrower with the spaces of its
//! line, and never more, so the spaces vary less.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const pdf = @import("pdf.zig");
const svg = @import("svg.zig");
const md = @import("md.zig");
const mdhtml = @import("../markdown/html.zig");
const knuth = @import("knuth.zig");
const hyph = @import("hyph.zig");
const fontmod = @import("font.zig");

const Glyph = fontmod.Glyph;
pub const Rgb = pdf.Rgb;
const Allocator = std.mem.Allocator;

pub const Fonts = struct {
    serif: u32,
    italic: u32,
    bold: u32,
    bold_italic: u32,
    sans: u32,
    sans_bold: u32,
    mono: u32,
    mono_bold: u32,
};

pub const Style = struct {
    page_w: f32 = 504,
    page_h: f32 = 666,
    inner: f32 = 72,
    outer: f32 = 90,
    /// From the top of the page to the first baseline.
    top: f32 = 84,
    lines: u32 = 38,
    leading: f32 = 13.5,
    size: f32 = 10,
    indent: f32 = 12,
    code_size: f32 = 8.2,
    code_leading: f32 = 11,
    code_pad: f32 = 6,
    mono_scale: f32 = 0.86,
    h1_size: f32 = 22,
    h2_size: f32 = 13,
    h3_size: f32 = 10.5,
    head_size: f32 = 7.5,
    tolerance: f32 = 200,
    hyphen_penalty: f32 = 50,
    /// The most that the letters of a word get wider or narrower to fill
    /// a line, as a share of their width (font expansion). 0 turns it off.
    expansion: f32 = 0.02,
    first_folio: u32 = 1,
    text: Rgb = .{ 0.08, 0.08, 0.08 },
    gray: Rgb = .{ 0.42, 0.42, 0.42 },
    link: Rgb = .{ 0.08, 0.2, 0.45 },
    code_bg: Rgb = .{ 0.955, 0.955, 0.95 },
    aside_bg: Rgb = .{ 0.95, 0.96, 0.975 },
    rule: Rgb = .{ 0.75, 0.75, 0.75 },
    /// The bar at the left of an aside.
    aside_bar: Rgb = .{ 0.45, 0.55, 0.7 },
    /// The color of the heading numbers and of the heading rules, or
    /// null for gray numbers.
    accent: ?Rgb = null,
    /// The headings in capitals: the titles of the chapters and the parts too.
    head_upper: bool = false,
    /// The headings in the bold sans face.
    head_bold: bool = false,
    /// The lines of the text grid that the opening of a chapter takes.
    opener_lines: u32 = 8,
    /// The number of a heading goes before its text, not in the margin.
    number_inline: bool = false,
    /// A rule above each heading of level 2.
    head_rule: bool = false,
    /// A table has a rule around each cell, as a form does.
    table_grid: bool = false,
    /// A label "Table N.M" above each table.
    table_label: bool = false,
    /// A thin frame around each code block.
    code_frame: bool = false,
    /// The folio of a page of a numbered chapter is the chapter and the
    /// page in it, such as "3-2", after `folio_word`.
    folio_chapter: bool = false,
    folio_word: []const u8 = "",
    chapter_word: []const u8 = "Chapter",
    /// The depth of the table of contents: 0 for none, 1 for the
    /// chapters, 2 and 3 for the headings of those levels too.
    toc: u8 = 0,
    toc_title: []const u8 = "Contents",
    /// Each chapter opener and each part page goes on a right-hand
    /// page (an odd folio), with a blank page before it when needed.
    recto: bool = false,
    /// The front matter of a book: a half title, a blank page, a title
    /// page, and a copyright page before the contents.
    front: ?Front = null,
};

/// The texts of the front matter. `notice` holds the lines of the
/// copyright page, split at each newline.
pub const Front = struct {
    title: []const u8 = "",
    subtitle: []const u8 = "",
    author: []const u8 = "",
    publisher: []const u8 = "",
    edition: []const u8 = "",
    notice: []const u8 = "",
};

pub const Chapter = struct {
    name: []const u8,
    source: []const u8,
    /// The chapter number, or 0 for no number.
    number: u32,
    /// The files of the figures of the chapter: PNG, JPEG, or SVG, by
    /// the path that the Markdown gives.
    images: []const ImageFile = &.{},
    /// A part page: `source` is the title of the part, and the chapters
    /// after it, up to the next part, are in it.
    part: bool = false,
};

pub const ImageFile = struct { path: []const u8, bytes: []const u8 };

pub const Runner = struct {
    ctx: *anyopaque,
    /// Runs `code` of language `lang` and returns its output in `a`.
    run: *const fn (ctx: *anyopaque, a: Allocator, lang: []const u8, code: []const u8) anyerror![]const u8,
};

pub const Stats = struct {
    pages: u32 = 0,
    lines: u32 = 0,
    hyphens: u32 = 0,
    overfull: u32 = 0,
    loose: u32 = 0,
    code_wide: u32 = 0,
    /// Pages that end 4 or more lines short inside a chapter.
    short_pages: u32 = 0,
    /// Lines of a justified paragraph set ragged because they were too
    /// loose.
    ragged: u32 = 0,
    checked: u32 = 0,
    widest_code: u32 = 0,
};

const BoxInfo = struct {
    font: u32 = 0,
    size: f32 = 0,
    glyphs: []Glyph = &.{},
    text: []const u8 = "",
    color: Rgb = .{ 0, 0, 0 },
    link: []const u8 = "",
    index: []const []const u8 = &.{},
    /// A key of the keyboard (`<kbd>`): a light fill and a thin frame.
    kbd: bool = false,
    /// The shift of the baseline of `<sup>` (up) and `<sub>` (down).
    rise: f32 = 0,
};

const Para = struct {
    items: []knuth.Item,
    infos: []BoxInfo,
    hyphen_font: u32,
    size: f32,
};

const Line = struct {
    para: u32,
    from: u32,
    to: u32,
    ratio: f32,
    x: f32,
    width: f32,
    first: bool,
    marker: []const u8 = "",
    /// A heading line keeps the natural width of its glue.
    ragged: bool = false,
    color: Rgb,
};

const UnitKind = enum { opener, part, heading, code, aside, figure, index_head, row };

const Unit = struct {
    kind: UnitKind,
    block: *const md.Block,
    chapter: u32,
    /// The lines of a code block in this unit.
    code_from: u32 = 0,
    code_to: u32 = 0,
    /// The heading lines (greedy breaks) or the aside lines.
    lines: []Line = &.{},
    /// The height of the content in points.
    height: f32 = 0,
    title: []const u8 = "",
    image: ?u32 = null,
    /// The SVG text of a figure drawn as vectors.
    svg_src: []const u8 = "",
    /// The caption lines of a figure.
    caption: []Line = &.{},
    /// The output block that goes under a code block, in the same box.
    extra: ?*const md.Block = null,
    /// For a row of a table: the unit of its header row.
    head: u32 = 0,
    /// For a row of a table with a row of more than one line: a thin
    /// rule goes between the rows.
    rules: bool = false,
    img_w: f32 = 0,
    img_h: f32 = 0,
    /// The lines of each cell of a table row.
    cells: []const []Line = &.{},
    /// The index of a table row, 0 for the header row.
    row: u32 = 0,
    last_row: bool = false,
    /// The number of a part page, from 1.
    part_no: u32 = 0,
    /// The left edge and the width of the table of a row.
    table_x: f32 = 0,
    table_w: f32 = 0,
    /// The width of each column of the table of a row, and the space at
    /// each side of a cell, for the rules of `table_grid`.
    cols: []const f32 = &.{},
    pad: f32 = 0,
    /// Where a chapter opener or a heading went: the PDF page, the folio,
    /// and the y of its link target, for the table of contents.
    page: u32 = 0,
    folio: u32 = 0,
    dest_y: f32 = 0,
};

const VItem = struct {
    kind: enum { line, unit },
    ref: u32,
    k: u32,
    k_top: u32,
    no_break_before: bool = false,
    page_break: bool = false,
    float: bool = false,
    chapter: u32,
};

const Target = struct { text: []const u8, dest: []const u8 };

const IndexMark = struct { term: []const u8, page: u32 };

const Mark = struct { chapter: []const u8, section: []const u8 };

pub const Ctx = struct {
    gpa: Allocator,
    a: Allocator,
    doc: *pdf.Doc,
    f: Fonts,
    st: Style,
    hy: *const hyph.Hyphenator,
    stats: Stats = .{},
    msgs: *std.ArrayList(u8),
    paras: std.ArrayList(Para) = .empty,
    lines: std.ArrayList(Line) = .empty,
    units: std.ArrayList(Unit) = .empty,
    items: std.ArrayList(VItem) = .empty,
    targets: std.StringHashMapUnmanaged(Target) = .empty,
    /// The heading of each file link: `name` (the chapter) or `name#slug`
    /// (a heading of the chapter), with the id of the heading.
    files: std.StringHashMapUnmanaged([]const u8) = .empty,
    /// The name of the chapter that addBlocks lays out.
    cur_name: []const u8 = "",
    /// The folio of each heading id, from the first pass, for the pages
    /// of the links. Null in the first pass.
    folios_in: ?*const std.StringHashMapUnmanaged(u32) = null,
    /// The folio of each heading id that this pass renders.
    folios_out: std.StringHashMapUnmanaged(u32) = .empty,
    index: std.ArrayList(IndexMark) = .empty,
    chapter_titles: std.ArrayList([]const u8) = .empty,
    /// The page that the render is on, for the index marks.
    cur_page: u32 = 0,
    /// The figure files of the chapter that addBlocks lays out.
    cur_images: []const ImageFile = &.{},
    /// The number of the last figure of the chapter.
    cur_figure: u32 = 0,
    /// The number of the last table of the chapter.
    cur_table: u32 = 0,
    /// The first folio of each numbered chapter, for `folio_chapter`.
    chapter_first: std.AutoHashMapUnmanaged(u32, u32) = .empty,
    cur_folio: u32 = 0,
    /// 1 when the book has parts: the chapters and the headings go one
    /// level down in the bookmarks.
    outline_shift: u8 = 0,
    steps: usize = 0,
    max_steps: usize = 200_000_000,

    fn msg(c: *Ctx, comptime fmt: []const u8, args: anytype) void {
        c.msgs.print(c.gpa, fmt ++ "\n", args) catch {};
    }

    fn L(c: *const Ctx) f32 {
        return c.st.leading;
    }

    fn measure(c: *const Ctx) f32 {
        return c.st.page_w - c.st.inner - c.st.outer;
    }

    // ---- shaping ----

    fn shape(c: *Ctx, font: u32, size: f32, text: []const u8, ligatures: bool) !BoxInfo {
        const ft = c.doc.font(font);
        const g = try ft.shape(c.a, text, ligatures);
        return .{ .font = font, .size = size, .glyphs = g, .text = text };
    }

    fn widthOf(c: *Ctx, b: BoxInfo) f32 {
        var w: i64 = 0;
        for (b.glyphs) |g| w += g.advance;
        return @as(f32, @floatFromInt(w)) * b.size / c.doc.font(b.font).unitsPerEm();
    }

    fn textWidth(c: *Ctx, font: u32, size: f32, text: []const u8) !f32 {
        return c.widthOf(try c.shape(font, size, text, true));
    }

    fn fontFor(c: *const Ctx, s: md.Style, sans: bool) u32 {
        if (s.code or s.kbd) return if (s.strong) c.f.mono_bold else c.f.mono;
        if (sans) return if (s.strong) c.f.sans_bold else c.f.sans;
        if (s.strong and s.em) return c.f.bold_italic;
        if (s.strong) return c.f.bold;
        if (s.em) return c.f.italic;
        return c.f.serif;
    }

    // ---- paragraphs ----

    const ParaOpts = struct {
        size: f32,
        sans: bool = false,
        indent: f32 = 0,
        /// A run-in label in the bold sans face, such as "Note:".
        label: []const u8 = "",
        color: Rgb,
    };

    /// Turns spans into the items of the line breaker.
    fn buildPara(c: *Ctx, spans: []const md.Span, o: ParaOpts) !Para {
        var items: std.ArrayList(knuth.Item) = .empty;
        var infos: std.ArrayList(BoxInfo) = .empty;
        var pending_index: std.ArrayList([]const u8) = .empty;
        var space_before = false;
        var last_number = false;
        if (o.label.len > 0) {
            var lb = try c.shape(c.f.sans_bold, o.size * 0.93, o.label, false);
            lb.color = o.color;
            try items.append(c.a, .{ .kind = .box, .width = c.widthOf(lb) });
            try infos.append(c.a, lb);
            space_before = true;
        }
        if (o.indent > 0) {
            try items.append(c.a, .{ .kind = .box, .width = o.indent });
            try infos.append(c.a, .{});
        }
        // The link that the spans are in: at its end comes its note, the
        // page of a link in the book or the URL of a link outside it.
        var open_link: []const u8 = "";
        var open_note: []const u8 = "";
        for (spans) |sp0| {
            var sp = sp0;
            if (sp.kind == .text and sp.link.len > 0) sp.link = try c.bookLink(sp0.link);
            if (!std.mem.eql(u8, sp0.link, open_link)) {
                try c.addNote(&items, &infos, open_note, o);
                open_link = sp0.link;
                open_note = if (sp.kind == .text and sp0.link.len > 0) try c.linkNote(sp0.link, sp.link, spans) else "";
            }
            if (sp.kind == .index) {
                // The entry goes with the box before it, or the next box.
                var at = infos.items.len;
                while (at > 0) : (at -= 1) {
                    if (items.items[at - 1].kind == .box and infos.items[at - 1].glyphs.len > 0) break;
                }
                if (at > 0) {
                    const old = infos.items[at - 1].index;
                    const nw = try c.a.alloc([]const u8, old.len + 1);
                    @memcpy(nw[0..old.len], old);
                    nw[old.len] = sp.text;
                    infos.items[at - 1].index = nw;
                } else try pending_index.append(c.a, sp.text);
                continue;
            }
            if (sp.kind == .tag) {
                c.msg("the HTML tag <{s}> is not in the book: its text stays", .{sp.text});
                continue;
            }
            if (sp.kind == .brk) {
                // A line break: the line ends here, ragged.
                try items.append(c.a, .{ .kind = .penalty, .penalty = knuth.inf_penalty });
                try infos.append(c.a, .{});
                try items.append(c.a, .{ .kind = .glue, .stretch = 100000 });
                try infos.append(c.a, .{});
                try items.append(c.a, .{ .kind = .penalty, .penalty = -knuth.inf_penalty });
                try infos.append(c.a, .{});
                space_before = false;
                continue;
            }
            var text = sp.text;
            if (sp.kind == .xref) {
                const t = c.targets.get(sp.link[1..]) orelse blk: {
                    c.msg("unknown cross reference \"{s}\"", .{sp.link});
                    break :blk Target{ .text = "??", .dest = "" };
                };
                text = t.text;
            }
            const font = c.fontFor(sp.style, o.sans);
            const base = if (sp.style.code or sp.style.kbd) o.size * c.st.mono_scale else o.size;
            const size = if (sp.style.sup or sp.style.sub) base * 0.7 else base;
            const rise: f32 = if (sp.style.sup) o.size * 0.33 else if (sp.style.sub) -o.size * 0.15 else 0;
            const color: Rgb = if (sp.link.len > 0) c.st.link else o.color;
            var i: usize = 0;
            while (i < text.len) {
                if (text[i] == ' ' or text[i] == '\n') {
                    while (i < text.len and (text[i] == ' ' or text[i] == '\n')) i += 1;
                    space_before = true;
                    continue;
                }
                var j = i;
                while (j < text.len and text[j] != ' ' and text[j] != '\n') j += 1;
                if (space_before and items.items.len > 0) {
                    const sw = c.widthOf(try c.shape(c.f.serif, o.size, " ", false));
                    // A unit stays on the line of its number: "87.7 %".
                    if (isUnit(text[i..j]) and last_number) {
                        try items.append(c.a, .{ .kind = .penalty, .penalty = knuth.inf_penalty });
                        try infos.append(c.a, .{});
                    }
                    try items.append(c.a, .{ .kind = .glue, .width = sw, .stretch = sw * 0.5, .shrink = sw * 0.33 });
                    try infos.append(c.a, .{});
                }
                space_before = false;
                last_number = text[i..j].len > 0 and std.ascii.isDigit(text[j - 1]);
                const from = infos.items.len;
                try c.addWord(&items, &infos, text[i..j], font, size, color, sp.link, sp.style.code or sp.style.kbd or isUrl(text[i..j]));
                for (infos.items[from..], items.items[from..]) |*inf, *item| if (inf.glyphs.len > 0) {
                    inf.kbd = sp.style.kbd;
                    inf.rise = rise;
                    // The frame of a key is part of its width.
                    if (inf.kbd) item.width += 2 * kbdPad(inf.size);
                    // With no mono font in `-fonts`, mono is the serif font.
                    const mono = font != c.f.serif and (font == c.f.mono or font == c.f.mono_bold);
                    if (!(sp.style.code or sp.style.kbd or mono)) c.microtype(item, inf.*);
                };
                if (pending_index.items.len > 0) {
                    infos.items[infos.items.len - 1].index = try pending_index.toOwnedSlice(c.a);
                }
                i = j;
            }
        }
        try c.addNote(&items, &infos, open_note, o);
        // The end: no break before the fill glue, then a forced break.
        try items.append(c.a, .{ .kind = .penalty, .penalty = knuth.inf_penalty });
        try infos.append(c.a, .{});
        try items.append(c.a, .{ .kind = .glue, .stretch = 100000 });
        try infos.append(c.a, .{});
        try items.append(c.a, .{ .kind = .penalty, .penalty = -knuth.inf_penalty });
        try infos.append(c.a, .{});
        return .{ .items = try items.toOwnedSlice(c.a), .infos = try infos.toOwnedSlice(c.a), .hyphen_font = if (o.sans) c.f.sans else c.f.serif, .size = o.size };
    }

    /// The link of a span for the PDF: `#id` for a link to a file of the
    /// book or to a heading of it, the URL for a link outside, or "" for a
    /// link to nothing that the book has (with a message).
    fn bookLink(c: *Ctx, url: []const u8) ![]const u8 {
        if (isOutside(url)) return url;
        if (c.resolve(url)) |id| return try std.fmt.allocPrint(c.a, "#{s}", .{id});
        c.msg("unknown link target \"{s}\"", .{url});
        return "";
    }

    fn isOutside(url: []const u8) bool {
        return std.mem.indexOf(u8, url, "://") != null or std.mem.startsWith(u8, url, "mailto:");
    }

    /// The id of the heading of the book that `url` names: `#id` or
    /// `#slug` of the chapter, or the path of a chapter, relative to the
    /// chapter, with an optional `#slug`.
    fn resolve(c: *Ctx, url: []const u8) ?[]const u8 {
        if (url.len == 0) return null;
        if (url[0] == '#') {
            if (c.targets.contains(url[1..])) return url[1..];
            const key = std.fmt.allocPrint(c.a, "{s}{s}", .{ c.cur_name, url }) catch return null;
            return c.files.get(key);
        }
        const hash = std.mem.indexOfScalar(u8, url, '#');
        const path = url[0 .. hash orelse url.len];
        const frag = if (hash) |h| url[h..] else "";
        const dir = if (std.mem.lastIndexOfScalar(u8, c.cur_name, '/')) |k| c.cur_name[0..k] else "";
        const norm = normPath(c.a, dir, path) catch return null;
        const ext = std.mem.indexOfScalar(u8, std.fs.path.basename(norm), '.') != null;
        const forms = [_][]const u8{ "", ".md", "/index.md", "/README.md" };
        for (forms, 0..) |f, k| {
            if (k > 0 and ext) break;
            const key = std.fmt.allocPrint(c.a, "{s}{s}{s}", .{ std.mem.trimEnd(u8, norm, "/"), f, frag }) catch return null;
            if (c.files.get(key)) |id| return id;
            if (k == 0 and frag.len > 0) {
                // The fragment can be the id of the heading, as in `#id`.
                if (c.targets.contains(frag[1..])) return frag[1..];
            }
        }
        return null;
    }

    /// The note after a link: " (page N)" for a link in the book that has
    /// text, or the URL of a link outside it whose text is not the URL.
    fn linkNote(c: *Ctx, url: []const u8, link: []const u8, spans: []const md.Span) ![]const u8 {
        if (link.len > 1 and link[0] == '#') {
            const id = link[1..];
            const folio: ?u32 = if (c.folios_in) |m| m.get(id) else 0;
            if (folio) |f| return try std.fmt.allocPrint(c.a, "(page {d})", .{if (f == 0) 100 else f});
            return "";
        }
        if (!isOutside(url)) return "";
        var text: std.ArrayList(u8) = .empty;
        for (spans) |x| if (std.mem.eql(u8, x.link, url)) try text.appendSlice(c.a, x.text);
        const shown = if (std.mem.startsWith(u8, url, "mailto:")) url[7..] else url;
        const bare = if (std.mem.indexOf(u8, shown, "://")) |k| shown[k + 3 ..] else shown;
        const t = std.mem.trim(u8, text.items, " ");
        if (std.mem.eql(u8, t, shown) or std.mem.eql(u8, t, bare) or std.mem.eql(u8, std.mem.trimEnd(u8, t, "/"), std.mem.trimEnd(u8, bare, "/"))) return "";
        return try std.fmt.allocPrint(c.a, "({s})", .{shown});
    }

    /// Adds the note of a link: a space, then the words of the note, with
    /// no break inside "(page N)".
    fn addNote(c: *Ctx, items: *std.ArrayList(knuth.Item), infos: *std.ArrayList(BoxInfo), note: []const u8, o: ParaOpts) !void {
        if (note.len == 0) return;
        const sw = c.widthOf(try c.shape(c.f.serif, o.size, " ", false));
        const page = std.mem.startsWith(u8, note, "(page ");
        try items.append(c.a, .{ .kind = .glue, .width = sw, .stretch = sw * 0.5, .shrink = sw * 0.33 });
        try infos.append(c.a, .{});
        const font = if (page) c.fontFor(.{}, o.sans) else c.f.mono;
        const size = if (page) o.size else o.size * c.st.mono_scale * 0.92;
        var words = std.mem.splitScalar(u8, note, ' ');
        var first = true;
        while (words.next()) |w| {
            if (!first) {
                try items.append(c.a, .{ .kind = .penalty, .penalty = knuth.inf_penalty });
                try infos.append(c.a, .{});
                try items.append(c.a, .{ .kind = .glue, .width = sw, .stretch = sw * 0.5, .shrink = sw * 0.33 });
                try infos.append(c.a, .{});
            }
            first = false;
            try c.addWord(items, infos, w, font, size, o.color, "", !page);
        }
    }

    fn addBox(c: *Ctx, items: *std.ArrayList(knuth.Item), infos: *std.ArrayList(BoxInfo), text: []const u8, font: u32, size: f32, color: Rgb, link: []const u8, ligatures: bool) !void {
        var b = try c.shape(font, size, text, ligatures);
        b.color = color;
        b.link = link;
        try items.append(c.a, .{ .kind = .box, .width = c.widthOf(b) });
        try infos.append(c.a, b);
    }

    fn addHyphen(c: *Ctx, items: *std.ArrayList(knuth.Item), infos: *std.ArrayList(BoxInfo), font: u32, size: f32, width: bool, penalty: f32) !void {
        const hw = if (width) c.widthOf(try c.shape(font, size, "-", false)) else 0;
        try items.append(c.a, .{ .kind = .penalty, .width = hw, .penalty = penalty, .flagged = true, .protrude = hw * 0.5 });
        try infos.append(c.a, .{ .font = font, .size = size });
    }

    /// Adds one word: boxes, with a hyphen penalty at each place that the
    /// patterns give, or after `::` and `/` in code.
    /// True for a word that is a unit after a number, such as `%` or `ms`.
    fn isUnit(w: []const u8) bool {
        const units = [_][]const u8{ "%", "ms", "s", "µs", "ns", "KB", "MB", "GB", "KiB", "MiB", "GiB", "pt", "px", "Hz", "kHz", "fps", "x", "×" };
        for (units) |u| if (std.mem.eql(u8, w, u)) return true;
        return false;
    }

    /// True for a word that is a URL: it breaks as code, after `/` and `.`.
    fn isUrl(w: []const u8) bool {
        return std.mem.indexOf(u8, w, "://") != null;
    }

    fn addWord(c: *Ctx, items: *std.ArrayList(knuth.Item), infos: *std.ArrayList(BoxInfo), word: []const u8, font: u32, size: f32, color: Rgb, link: []const u8, code: bool) !void {
        if (code) {
            // A word of code breaks with no hyphen after `::` or `/`, and
            // at a higher cost after `_`, `.`, `,`, `:`, `=`, or an open
            // bracket, with 3 or more characters on each side.
            var start: usize = 0;
            var i: usize = 0;
            while (i < word.len) : (i += 1) {
                const pair = i + 1 < word.len and word[i] == ':' and word[i + 1] == ':';
                const end = if (pair) i + 2 else i + 1;
                if (end + 3 > word.len or end < start + 3) continue;
                const cost: f32 = if (pair or word[i] == '/') 200 else switch (word[i]) {
                    '_', '.', ',', ':', '=', '(', '[', '{' => 400,
                    else => continue,
                };
                try c.addBox(items, infos, word[start..end], font, size, color, link, false);
                try items.append(c.a, .{ .kind = .penalty, .penalty = cost });
                try infos.append(c.a, .{});
                start = end;
                i = end - 1;
            }
            try c.addBox(items, infos, word[start..], font, size, color, link, false);
            return;
        }
        // Split at explicit hyphens and dashes.
        if (std.mem.indexOfScalar(u8, word, '-') != null and word.len > 2) {
            var it = std.mem.splitScalar(u8, word, '-');
            var first = true;
            var rest = word;
            while (it.next()) |part| {
                if (!first) {
                    try c.addBox(items, infos, "-", font, size, color, link, true);
                    try items.append(c.a, .{ .kind = .penalty, .penalty = c.st.hyphen_penalty, .flagged = true });
                    try infos.append(c.a, .{});
                }
                first = false;
                if (part.len > 0) try c.addBox(items, infos, part, font, size, color, link, true);
                rest = rest[@min(rest.len, part.len + 1)..];
            }
            return;
        }
        // The letters of the word, without the punctuation at each end.
        var a: usize = 0;
        while (a < word.len and !std.ascii.isAlphabetic(word[a])) a += 1;
        var b = word.len;
        while (b > a and !std.ascii.isAlphabetic(word[b - 1])) b -= 1;
        const core = word[a..b];
        var marks: [64]bool = undefined;
        const n = if (core.len >= 5 and core.len <= 64) c.hy.hyphenate(core, &marks) else 0;
        if (n == 0) {
            try c.addBox(items, infos, word, font, size, color, link, true);
            return;
        }
        var start: usize = 0;
        for (core, 0..) |_, k| {
            if (!marks[k]) continue;
            const end = a + k + 1;
            try c.addBox(items, infos, word[start..end], font, size, color, link, true);
            try c.addHyphen(items, infos, font, size, true, c.st.hyphen_penalty);
            start = end;
        }
        try c.addBox(items, infos, word[start..], font, size, color, link, true);
    }

    /// Breaks a paragraph into lines of `width` and appends them to
    /// `out`.
    fn breakPara(c: *Ctx, p: Para, para_id: u32, x: f32, width: f32, color: Rgb, out: *std.ArrayList(Line)) !void {
        const widths = [_]f32{width};
        const passes = [_]struct { tol: f32, hyph: bool, emerg: f32 }{
            .{ .tol = 100, .hyph = false, .emerg = 0 },
            .{ .tol = c.st.tolerance, .hyph = true, .emerg = 0 },
            .{ .tol = c.st.tolerance * 2, .hyph = true, .emerg = 1.5 * p.size },
            .{ .tol = 100000, .hyph = true, .emerg = 3 * p.size },
        };
        var items = p.items;
        var brks: ?[]knuth.Break = null;
        for (passes) |ps| {
            if (!ps.hyph) {
                const copy = try c.a.dupe(knuth.Item, p.items);
                for (copy) |*it| if (it.kind == .penalty and it.flagged and it.width > 0) {
                    it.penalty = knuth.inf_penalty;
                };
                items = copy;
            } else items = p.items;
            brks = try knuth.breakLines(c.a, items, &widths, .{ .tolerance = ps.tol, .emergency = ps.emerg, .max_steps = c.max_steps }, &c.steps);
            if (brks != null) break;
        }
        const br = brks orelse return c.greedy(p, para_id, x, width, color, out);
        var from: u32 = 0;
        for (br, 0..) |b, i| {
            // A line that would stretch to more than twice its stretch is
            // set ragged: its spaces keep their width.
            const very_loose = b.ratio > 2;
            if (b.ratio > 1 and !very_loose) c.stats.loose += 1;
            if (very_loose) c.stats.ragged += 1;
            if (b.ratio < -1) c.stats.overfull += 1;
            const it = p.items[b.pos];
            if (it.kind == .penalty and it.width > 0) c.stats.hyphens += 1;
            try out.append(c.a, .{ .para = para_id, .from = from, .to = @intCast(b.pos), .ratio = if (very_loose) 0 else b.ratio, .ragged = very_loose, .x = x, .width = width, .first = i == 0, .color = color });
            from = @intCast(b.pos + 1);
        }
    }

    /// A break with no tolerance: fill each line, for a box wider than
    /// the line.
    fn greedy(c: *Ctx, p: Para, para_id: u32, x: f32, width: f32, color: Rgb, out: *std.ArrayList(Line)) !void {
        var from: u32 = 0;
        var w: f32 = 0;
        var last_break: ?u32 = null;
        // The width of the line up to `last_break`.
        var w_break: f32 = 0;
        var i: u32 = 0;
        var first = true;
        while (i < p.items.len) : (i += 1) {
            const it = p.items[i];
            switch (it.kind) {
                .box => w += it.width,
                .glue => {
                    // A glue is a break only after a box, as in the
                    // breaker of Knuth: a penalty before it holds the line.
                    if (i > 0 and p.items[i - 1].kind == .box) {
                        last_break = i;
                        w_break = w;
                    }
                    w += it.width;
                },
                .penalty => if (it.penalty <= -knuth.inf_penalty) {
                    try out.append(c.a, .{ .para = para_id, .from = from, .to = i, .ratio = 0, .x = x, .width = width, .first = first, .color = color });
                    if (w > width + 0.01) c.stats.overfull += 1;
                    return;
                } else if (it.penalty < knuth.inf_penalty and it.width == 0) {
                    last_break = i;
                    w_break = w;
                },
            }
            if (w > width and last_break != null and last_break.? > from) {
                try out.append(c.a, .{ .para = para_id, .from = from, .to = last_break.?, .ratio = 0, .x = x, .width = width, .first = first, .color = color });
                if (w_break > width + 0.01) c.stats.overfull += 1;
                first = false;
                from = last_break.? + 1;
                i = from;
                w = 0;
                last_break = null;
                if (i < p.items.len) i -= 1 else break;
            }
        }
    }

    // ---- the vertical list ----

    fn addPara(c: *Ctx, spans: []const md.Span, indent: bool, x: f32, width: f32, marker: []const u8, chapter: u32, no_break_first: bool) !void {
        const p = try c.buildPara(spans, .{ .size = c.st.size, .indent = if (indent) c.st.indent else 0, .color = c.st.text });
        const id: u32 = @intCast(c.paras.items.len);
        try c.paras.append(c.gpa, p);
        var tmp: std.ArrayList(Line) = .empty;
        try c.breakPara(p, id, x, width, c.st.text, &tmp);
        const n = tmp.items.len;
        for (tmp.items, 0..) |ln, i| {
            var l = ln;
            if (i == 0) l.marker = marker;
            const li: u32 = @intCast(c.lines.items.len);
            try c.lines.append(c.gpa, l);
            c.stats.lines += 1;
            // Orphans and widows: no break after line 1 or before the last line.
            const nb = (i == 0 and no_break_first) or (i == 1) or (i > 0 and i == n - 1);
            try c.items.append(c.gpa, .{ .kind = .line, .ref = li, .k = 1, .k_top = 1, .no_break_before = nb, .chapter = chapter });
        }
    }

    fn bodyAsc(c: *const Ctx) f32 {
        return c.st.size * 0.72;
    }

    fn bodyDesc(c: *const Ctx) f32 {
        return c.st.size * 0.25;
    }

    /// The fewest grid lines for a unit of height `h` with `gap` above
    /// and below.
    fn linesFor(c: *const Ctx, h: f32, gap: f32, at_top: bool) u32 {
        const top_part: f32 = if (at_top) c.bodyAsc() else gap + c.bodyDesc();
        const need = top_part + h + gap + c.bodyAsc();
        const k = @ceil(need / c.L() - 1 - 0.001);
        return @intFromFloat(@max(1, k));
    }

    fn addUnit(c: *Ctx, u: Unit, gap: f32, opts: struct { no_break_before: bool = false, page_break: bool = false, float: bool = false, chapter: u32 }) !void {
        const id: u32 = @intCast(c.units.items.len);
        try c.units.append(c.gpa, u);
        try c.items.append(c.gpa, .{ .kind = .unit, .ref = id, .k = c.linesFor(u.height, gap, false), .k_top = c.linesFor(u.height, gap, true), .no_break_before = opts.no_break_before, .page_break = opts.page_break, .float = opts.float, .chapter = opts.chapter });
    }

    fn codeGap(c: *const Ctx) f32 {
        return c.L() * 0.45;
    }

    /// The lines of the code of a code unit: the lines of its output
    /// come after them.
    fn codeLines(u: Unit) u32 {
        return @intCast(std.mem.count(u8, u.block.text, "\n") + 1);
    }

    /// The height of a part of a code unit: its lines, and the rule
    /// between the code and the output when the part has both.
    fn codeUnitHeight(c: *const Ctx, u: Unit) f32 {
        const n = codeLines(u);
        const both = u.extra != null and u.code_from < n and u.code_to > n;
        return c.codeHeight(u.code_to - u.code_from) + if (both) c.st.code_pad else 0;
    }

    fn codeHeight(c: *const Ctx, n: u32) f32 {
        return @as(f32, @floatFromInt(n)) * c.st.code_leading + 2 * c.st.code_pad - (c.st.code_leading - c.st.code_size);
    }

    fn headingLines(c: *Ctx, b: *const md.Block, size: f32, width: f32) ![]Line {
        var spans = b.spans;
        const inline_number = c.st.number_inline and b.level >= 2 and b.number.len > 0;
        if (c.st.head_upper or c.st.head_bold or inline_number) {
            var list: std.ArrayList(md.Span) = .empty;
            if (inline_number) {
                try list.append(c.a, .{ .text = try std.fmt.allocPrint(c.a, "{s}\u{00a0}\u{00a0}\u{00a0}", .{b.number}), .style = .{ .strong = true } });
            }
            for (b.spans) |sp| {
                var t = sp;
                if (c.st.head_upper and sp.kind == .text and !sp.style.code) t.text = try upper(c.a, sp.text);
                if (c.st.head_bold) t.style.strong = true;
                try list.append(c.a, t);
            }
            spans = list.items;
        }
        const p = try c.buildPara(spans, .{ .size = size, .sans = true, .color = c.st.text });
        const id: u32 = @intCast(c.paras.items.len);
        try c.paras.append(c.gpa, p);
        var tmp: std.ArrayList(Line) = .empty;
        try c.greedy(p, id, 0, width, c.st.text, &tmp);
        // A heading line is ragged: its glue keeps the natural width.
        for (tmp.items) |*l| {
            l.ratio = 0;
            l.ragged = true;
        }
        return tmp.toOwnedSlice(c.a);
    }

    /// A heading stays with the block after it: no page break goes
    /// between them, or after the first line of that block (#1600). The
    /// items of the block start at `from`.
    /// Keeps the items from `from` on the page of the heading before
    /// them until `keep.*` lines are on it, across blocks: a heading
    /// before a list of one-line items keeps two items.
    fn keepWithHeading(c: *Ctx, from: usize, keep: *u32) void {
        for (c.items.items[from..]) |*item| {
            if (keep.* == 0) return;
            item.no_break_before = true;
            keep.* -|= @max(item.k, 1);
        }
    }

    fn addBlocks(c: *Ctx, blocks: []const md.Block, chapter: u32, x: f32, width: f32) !void {
        var after_break = true;
        // The lines that still go with the last heading on its page.
        var keep: u32 = 0;
        for (blocks, 0..) |*b, bi| {
            const before = c.items.items.len;
            defer if (b.kind == .heading) {
                keep = 2;
            } else c.keepWithHeading(before, &keep);
            switch (b.kind) {
                .heading => {
                    if (b.level == 1) {
                        const lines = try c.headingLines(b, c.st.h1_size, width);
                        const n_open = c.st.opener_lines;
                        const h = @as(f32, @floatFromInt(n_open)) * c.L();
                        try c.addUnit(.{ .kind = .opener, .block = b, .chapter = chapter, .lines = lines, .height = h }, 0, .{ .page_break = c.items.items.len > 0, .chapter = chapter });
                        // The opener has a fixed height of opener_lines lines.
                        const last = &c.items.items[c.items.items.len - 1];
                        last.k = @intCast(n_open);
                        last.k_top = @intCast(n_open);
                    } else {
                        const size = if (b.level == 2) c.st.h2_size else c.st.h3_size;
                        const lines = try c.headingLines(b, size, width);
                        const nl: f32 = @floatFromInt(lines.len);
                        try c.addUnit(.{ .kind = .heading, .block = b, .chapter = chapter, .lines = lines, .height = nl * size * 1.2 }, 0, .{ .chapter = chapter });
                        const last = &c.items.items[c.items.items.len - 1];
                        const extra: u32 = @intCast(lines.len - 1);
                        last.k = (if (b.level == 2) @as(u32, 3) else 2) + extra;
                        last.k_top = 2 + extra;
                    }
                    after_break = true;
                },
                .para => {
                    const prev_heading = bi > 0 and blocks[bi - 1].kind == .heading;
                    try c.addPara(b.spans, !after_break, x, width, "", chapter, prev_heading);
                    after_break = false;
                },
                .item => {
                    const marker = if (b.ordinal > 0) try std.fmt.allocPrint(c.a, "{d}.", .{b.ordinal}) else "\u{2022}";
                    const hang = c.st.indent * 1.25;
                    for (b.children, 0..) |*k, ki| {
                        if (k.kind == .para) {
                            try c.addPara(k.spans, false, x + hang, width - hang, if (ki == 0) marker else "", chapter, false);
                        } else try c.addBlocks(k[0..1], chapter, x + hang, width - hang);
                    }
                    after_break = true;
                },
                .code => {
                    // An output block after a code block goes in its box.
                    if (b.output and bi > 0 and blocks[bi - 1].kind == .code and !blocks[bi - 1].output) continue;
                    const wb = try c.wrapCode(b);
                    const n: u32 = @intCast(std.mem.count(u8, wb.text, "\n") + 1);
                    var u: Unit = .{ .kind = .code, .block = wb, .chapter = chapter, .code_from = 0, .code_to = n, .height = c.codeHeight(n) };
                    if (!b.output and bi + 1 < blocks.len and blocks[bi + 1].kind == .code and blocks[bi + 1].output) {
                        const o = try c.wrapCode(&blocks[bi + 1]);
                        const m: u32 = @intCast(std.mem.count(u8, o.text, "\n") + 1);
                        u.extra = o;
                        u.code_to = n + m;
                        u.height = c.codeUnitHeight(u);
                    }
                    try c.addUnit(u, c.codeGap(), .{ .chapter = chapter });
                    after_break = true;
                },
                .aside => {
                    var lines: std.ArrayList(Line) = .empty;
                    const pad = c.st.indent;
                    var first = true;
                    for (b.children) |*k| {
                        if (k.kind != .para) continue;
                        const label = if (first) asideLabel(b.aside) else "";
                        const p = try c.buildPara(k.spans, .{ .size = c.st.size * 0.92, .indent = 0, .color = c.st.text, .label = label });
                        first = false;
                        const id: u32 = @intCast(c.paras.items.len);
                        try c.paras.append(c.gpa, p);
                        try c.breakPara(p, id, x + pad, width - 2 * pad, c.st.text, &lines);
                    }
                    c.stats.lines += @intCast(lines.items.len);
                    const nl: f32 = @floatFromInt(lines.items.len);
                    // The lines sit on the grid inside the unit.
                    try c.addUnit(.{ .kind = .aside, .block = b, .chapter = chapter, .lines = try lines.toOwnedSlice(c.a), .height = nl * c.L() }, 0, .{ .chapter = chapter });
                    const last = &c.items.items[c.items.items.len - 1];
                    last.k = @as(u32, @intFromFloat(nl)) + 1;
                    last.k_top = last.k;
                    after_break = true;
                },
                .figure => {
                    try c.addFigure(b, chapter, width);
                    after_break = true;
                },
                .table => {
                    try c.addTable(b, chapter, x, width);
                    after_break = true;
                },
            }
        }
    }

    /// The natural width of the items of a line, with no stretch.
    fn naturalWidth(p: Para, from: u32, to: u32, first: bool) f32 {
        var start = from;
        if (!first) {
            while (start < to and p.items[start].kind != .box) start += 1;
        }
        var w: f32 = 0;
        for (p.items[start..to]) |it| {
            if (it.kind != .penalty) w += it.width;
        }
        return w;
    }

    /// Adds a table: one unit for each row, so a page can break between
    /// two rows but not after the header row. The width of a column is
    /// the natural width of its widest cell. If the columns do not fit,
    /// each column gets a part of the measure in proportion to its
    /// natural width, but no less than its widest word. The cells break
    /// with ragged lines and take the alignment of their column. Rules
    /// go above and below the header row and below the last row.
    /// Sets a figure: its picture at its natural size (1 px is 0.75 pt),
    /// no wider than the text and no taller than half the text of a page,
    /// centered, with the caption "Figure N.M" and the text of the
    /// Markdown under it. A figure with no file of its path is a message
    /// and a box of 6 lines.
    fn addFigure(c: *Ctx, b: *const md.Block, chapter: u32, width: f32) !void {
        c.cur_figure += 1;
        var u: Unit = .{ .kind = .figure, .block = b, .chapter = chapter, .height = 6 * c.L() };
        var nat: ?[2]f32 = null;
        for (c.cur_images) |f| if (std.mem.eql(u8, f.path, b.text)) {
            if (svg.isSvg(f.bytes)) {
                if (svg.size(f.bytes)) |sz| {
                    u.svg_src = f.bytes;
                    nat = sz;
                }
            } else if (c.doc.addImage(f.bytes)) |id| {
                u.image = id;
                const px = c.doc.imageSize(id);
                // A picture of more than 1200 px across is at twice the
                // density of a screen.
                const d: f32 = if (px[0] > 1200) 0.5 else 1;
                nat = .{ @as(f32, @floatFromInt(px[0])) * d, @as(f32, @floatFromInt(px[1])) * d };
            } else |_| {}
            break;
        };
        if (nat) |sz| {
            var w = @min(width, sz[0] * 0.75);
            var h = w * sz[1] / sz[0];
            const max_h = @as(f32, @floatFromInt(c.st.lines)) * c.L() * 0.5;
            if (h > max_h) {
                h = max_h;
                w = h * sz[0] / sz[1];
            }
            u.img_w = w;
            u.img_h = h;
        } else c.msg("line {d}: no file for the figure {s}", .{ b.line, b.text });
        // The caption: "Figure N.M" in sans bold, then the text.
        var spans: std.ArrayList(md.Span) = .empty;
        const label = if (chapter > 0) try std.fmt.allocPrint(c.a, "Figure {d}.{d}  ", .{ chapter, c.cur_figure }) else try std.fmt.allocPrint(c.a, "Figure {d}  ", .{c.cur_figure});
        try spans.append(c.a, .{ .text = label, .style = .{ .strong = true } });
        try spans.appendSlice(c.a, b.spans);
        const p = try c.buildPara(spans.items, .{ .size = c.st.size * 0.85, .sans = true, .color = c.st.gray });
        const id: u32 = @intCast(c.paras.items.len);
        try c.paras.append(c.gpa, p);
        var lines: std.ArrayList(Line) = .empty;
        try c.greedy(p, id, 0, width, c.st.gray, &lines);
        for (lines.items) |*l| {
            l.ratio = 0;
            l.ragged = true;
        }
        u.caption = try lines.toOwnedSlice(c.a);
        c.stats.lines += @intCast(u.caption.len);
        const img_lines: u32 = @intFromFloat(@ceil((if (nat != null) u.img_h else 5 * c.L()) / c.L()));
        u.height = @as(f32, @floatFromInt(img_lines + @as(u32, @intCast(u.caption.len)))) * c.L();
        try c.addUnit(u, 0, .{ .float = true, .chapter = chapter });
        // The picture, a line of space, the caption, and a line of space.
        const item = &c.items.items[c.items.items.len - 1];
        item.k = img_lines + @as(u32, @intCast(u.caption.len)) + 2;
        item.k_top = item.k - 1;
    }

    /// Sets a table. Its type is 92 % of the text, or smaller, down to
    /// 76 %, when the widest words of its columns do not fit.
    fn addTable(c: *Ctx, b: *const md.Block, chapter: u32, x: f32, width: f32) !void {
        c.cur_table += 1;
        if (c.st.table_label) {
            // "Table N.M" in sans bold, on its own line above the table.
            const label = if (chapter > 0) try std.fmt.allocPrint(c.a, "Table {d}.{d}", .{ chapter, c.cur_table }) else try std.fmt.allocPrint(c.a, "Table {d}", .{c.cur_table});
            const spans = [_]md.Span{.{ .text = label, .style = .{ .strong = true } }};
            const p = try c.buildPara(&spans, .{ .size = c.st.size * 0.85, .sans = true, .color = c.st.text });
            const id: u32 = @intCast(c.paras.items.len);
            try c.paras.append(c.gpa, p);
            var tmp: std.ArrayList(Line) = .empty;
            try c.greedy(p, id, x, width, c.st.text, &tmp);
            for (tmp.items) |ln| {
                var l = ln;
                l.ratio = 0;
                l.ragged = true;
                const li: u32 = @intCast(c.lines.items.len);
                try c.lines.append(c.gpa, l);
                c.stats.lines += 1;
                try c.items.append(c.gpa, .{ .kind = .line, .ref = li, .k = 1, .k_top = 1, .chapter = chapter });
            }
        }
        var scale: f32 = 0.92;
        while (scale > 0.76 + 0.001) : (scale -= 0.04) {
            if (try c.tableMinWidth(b, scale) <= width) break;
        }
        try c.addTableAt(b, chapter, x, width, scale);
    }

    /// The width of a table at the type size `scale`: the widest word of
    /// each column and the space around each cell.
    fn tableMinWidth(c: *Ctx, b: *const md.Block, scale: f32) !f32 {
        const size = c.st.size * scale;
        const pad = size * 0.54;
        var sum: f32 = 0;
        for (0..b.aligns.len) |k| {
            var widest: f32 = 0;
            for (b.rows, 0..) |row, ri| {
                var spans = row[k];
                if (ri == 0) {
                    spans = try c.a.dupe(md.Span, row[k]);
                    for (spans) |*sp| sp.style.strong = true;
                }
                const p = try c.buildPara(spans, .{ .size = if (ri == 0) size * 0.95 else size, .sans = ri == 0, .color = c.st.text });
                var word: f32 = 0;
                for (p.items, 0..) |it, ii| switch (it.kind) {
                    .box => word += it.width,
                    // A held glue (after a penalty) is inside the word.
                    .glue => if (ii > 0 and p.items[ii - 1].kind != .box) {
                        word += it.width;
                    } else {
                        widest = @max(widest, word);
                        word = 0;
                    },
                    .penalty => if (!it.flagged and it.width == 0 and it.penalty < knuth.inf_penalty) {
                        widest = @max(widest, word);
                        word = 0;
                    },
                };
                widest = @max(widest, word);
            }
            sum += widest + 2 * pad;
        }
        return sum;
    }

    fn addTableAt(c: *Ctx, b: *const md.Block, chapter: u32, x: f32, width: f32, scale: f32) !void {
        const ncol = b.aligns.len;
        const size = c.st.size * scale;
        const pad = size * 0.54;
        const paras = try c.a.alloc([]Para, b.rows.len);
        const natural = try c.a.alloc(f32, ncol);
        const widest_word = try c.a.alloc(f32, ncol);
        @memset(natural, 0);
        @memset(widest_word, 0);
        for (b.rows, paras, 0..) |row, *pr, ri| {
            pr.* = try c.a.alloc(Para, ncol);
            for (row, pr.*, 0..) |cell, *p, k| {
                var spans = cell;
                if (ri == 0) {
                    spans = try c.a.dupe(md.Span, cell);
                    for (spans) |*sp| sp.style.strong = true;
                }
                p.* = try c.buildPara(spans, .{ .size = if (ri == 0) size * 0.95 else size, .sans = ri == 0, .color = c.st.text });
                natural[k] = @max(natural[k], naturalWidth(p.*, 0, @intCast(p.items.len - 1), true));
                // A word is the boxes between two breaks with no hyphen: a
                // glue, or a break point of code such as `::` or `/`. The
                // parts of a word with hyphen points stay one word.
                var word: f32 = 0;
                for (p.items, 0..) |it, ii| switch (it.kind) {
                    .box => word += it.width,
                    .glue => if (ii > 0 and p.items[ii - 1].kind != .box) {
                        word += it.width;
                    } else {
                        widest_word[k] = @max(widest_word[k], word);
                        word = 0;
                    },
                    .penalty => if (!it.flagged and it.width == 0 and it.penalty < knuth.inf_penalty) {
                        widest_word[k] = @max(widest_word[k], word);
                        word = 0;
                    },
                };
                widest_word[k] = @max(widest_word[k], word);
            }
        }
        const room = width - @as(f32, @floatFromInt(ncol)) * 2 * pad;
        var total: f32 = 0;
        for (natural) |w| total += w;
        const cols = try c.a.alloc(f32, ncol);
        if (total <= room or total == 0) {
            @memcpy(cols, natural);
        } else try c.balanceColumns(paras, cols, natural, widest_word, room);
        var table_w: f32 = 0;
        for (cols) |w| table_w += w + 2 * pad;
        if (table_w > width + 0.01) {
            c.stats.overfull += 1;
            c.msg("line {d}: a table is {d:.1} pt wider than the text: its widest words do not fit", .{ b.line, table_w - width });
        }
        var head: u32 = 0;
        for (paras, 0..) |pr, ri| {
            const cells = try c.a.alloc([]Line, ncol);
            var most: usize = 1;
            var cx = x + pad;
            for (pr, cells, cols, b.aligns) |p, *cell, w, al| {
                const id: u32 = @intCast(c.paras.items.len);
                try c.paras.append(c.gpa, p);
                var tmp: std.ArrayList(Line) = .empty;
                try c.greedy(p, id, cx, w, c.st.text, &tmp);
                for (tmp.items) |*l| {
                    l.ratio = 0;
                    l.ragged = true;
                    const nw = naturalWidth(p, l.from, l.to, l.first);
                    if (nw < w) l.x += switch (al) {
                        .left => 0,
                        .center => (w - nw) / 2,
                        .right => w - nw,
                    };
                }
                cell.* = try tmp.toOwnedSlice(c.a);
                most = @max(most, cell.len);
                cx += w + 2 * pad;
            }
            c.stats.lines += @intCast(most);
            const last = ri == b.rows.len - 1;
            const nl: f32 = @floatFromInt(most);
            if (ri == 0) head = @intCast(c.units.items.len);
            try c.addUnit(.{ .kind = .row, .block = b, .chapter = chapter, .cells = cells, .row = @intCast(ri), .last_row = last, .table_x = x, .table_w = table_w, .cols = cols, .pad = pad, .height = nl * c.L(), .head = head }, 0, .{ .no_break_before = ri == 1 or (ri == 0 and c.st.table_label), .chapter = chapter });
            // The lines sit on the grid; the header row and the last row
            // take one more line for the space around the table.
            const item = &c.items.items[c.items.items.len - 1];
            item.k = @as(u32, @intCast(most)) + @intFromBool(ri == 0) + @intFromBool(last);
            // At the top of a page the header row has no space above it.
            item.k_top = @as(u32, @intCast(most)) + @intFromBool(last);
        }
        var multi = false;
        for (c.units.items[head..]) |u| {
            for (u.cells) |cell| multi = multi or cell.len > 1;
        }
        for (c.units.items[head..]) |*u| u.rules = multi;
    }

    /// Sets the widths of columns that do not fit at their natural width.
    /// Each column starts at its widest word, and the rest of `room` goes
    /// to the columns in the ratio of their natural width less that word,
    /// as in the automatic layout of an HTML table. Then a width of 3 pt at
    /// a time moves from one column to another while that makes the table
    /// shorter: the sum of the lines of the tallest cell of each row.
    fn balanceColumns(c: *Ctx, paras: []const []Para, cols: []f32, natural: []const f32, widest_word: []const f32, room: f32) !void {
        const ncol = cols.len;
        var min_sum: f32 = 0;
        var flex: f32 = 0;
        for (natural, widest_word) |n, ww| {
            min_sum += ww;
            flex += @max(0, n - ww);
        }
        const spare = @max(0, room - min_sum);
        for (cols, natural, widest_word) |*w, n, ww| {
            w.* = ww + if (flex > 0) spare * @max(0, n - ww) / flex else spare / @as(f32, @floatFromInt(ncol));
        }
        if (min_sum >= room) return;
        // The lines of each cell at the width of its column.
        const lines = try c.a.alloc([]u32, ncol);
        var scratch: std.ArrayList(Line) = .empty;
        for (lines, 0..) |*col, k| {
            col.* = try c.a.alloc(u32, paras.len);
            for (paras, col.*) |row, *n| n.* = try c.cellLines(row[k], cols[k], &scratch);
        }
        const trial = try c.a.alloc(u32, paras.len);
        const trial2 = try c.a.alloc(u32, paras.len);
        const step: f32 = 3;
        var rounds: u32 = 0;
        while (rounds < 400) : (rounds += 1) {
            const now = tableLines(lines, null, null, 0, 0);
            var best = now;
            var best_from: usize = 0;
            var best_to: usize = 0;
            for (0..ncol) |from| {
                if (cols[from] - step < widest_word[from]) continue;
                for (paras, trial) |row, *n| n.* = try c.cellLines(row[from], cols[from] - step, &scratch);
                for (0..ncol) |to| {
                    if (to == from) continue;
                    for (paras, trial2) |row, *n| n.* = try c.cellLines(row[to], cols[to] + step, &scratch);
                    const h = tableLines(lines, trial, trial2, from, to);
                    if (h < best) {
                        best = h;
                        best_from = from;
                        best_to = to;
                    }
                }
            }
            if (best >= now) break;
            cols[best_from] -= step;
            cols[best_to] += step;
            for (paras, lines[best_from]) |row, *n| n.* = try c.cellLines(row[best_from], cols[best_from], &scratch);
            for (paras, lines[best_to]) |row, *n| n.* = try c.cellLines(row[best_to], cols[best_to], &scratch);
        }
    }

    /// The lines of a cell set in `width` with the greedy breaker.
    fn cellLines(c: *Ctx, p: Para, width: f32, scratch: *std.ArrayList(Line)) !u32 {
        scratch.clearRetainingCapacity();
        const overfull = c.stats.overfull;
        try c.greedy(p, 0, 0, width, c.st.text, scratch);
        c.stats.overfull = overfull;
        return @intCast(@max(1, scratch.items.len));
    }

    /// The sum over the rows of the lines of the tallest cell, with the
    /// column `from` taken from `a` and the column `to` from `b` when they
    /// are given.
    fn tableLines(lines: []const []u32, a: ?[]const u32, b: ?[]const u32, from: usize, to: usize) u32 {
        var sum: u32 = 0;
        for (0..lines[0].len) |r| {
            var most: u32 = 1;
            for (lines, 0..) |col, k| {
                const n = if (a != null and k == from) a.?[r] else if (b != null and k == to) b.?[r] else col[r];
                most = @max(most, n);
            }
            sum += most;
        }
        return sum;
    }

    /// The mark at the start of a line that continues the line before:
    /// `cont` for code and output, `cont_comment` for a comment.
    const cont: u8 = 0x01;
    const cont_comment: u8 = 0x02;

    /// A copy of the code block `b` with each line that is wider than the
    /// box wrapped into lines that fit. A shell command breaks at a space
    /// and ends with ` \`, so that a copy still runs. Another line breaks
    /// at the last good point before the edge: after a space, `::`, `/`,
    /// `,`, `;`, `|`, an open bracket, or `=`; with no such point in the
    /// right half of the line, at the edge. Its next line starts with the
    /// mark `cont` (or `cont_comment` in a comment) and a hanging indent of
    /// 4 columns past the indent of the line.
    fn wrapCode(c: *Ctx, b: *const md.Block) !*const md.Block {
        const avail = c.measure() - 2 * c.st.code_pad;
        const adv = try c.textWidth(c.f.mono, c.st.code_size, "M");
        const cols: usize = @intFromFloat(@max(20, @floor(avail / adv)));
        const sh = std.mem.eql(u8, b.lang, "sh") or std.mem.eql(u8, b.lang, "console") or std.mem.eql(u8, b.lang, "shell");
        var out: std.ArrayList(u8) = .empty;
        var wrapped = false;
        var it = std.mem.splitScalar(u8, b.text, '\n');
        var first = true;
        while (it.next()) |line| {
            if (!first) try out.append(c.a, '\n');
            first = false;
            const n = std.unicode.utf8CountCodepoints(line) catch line.len;
            if (n > c.stats.widest_code) c.stats.widest_code = @intCast(n);
            if (n <= cols) {
                if (n > cols) {
                    c.stats.code_wide += 1;
                    c.msg("line {d}: a code line is wider than the text: {s}", .{ b.line, line });
                }
                try out.appendSlice(c.a, line);
                continue;
            }
            wrapped = true;
            var lead: usize = 0;
            while (lead < line.len and line[lead] == ' ') lead += 1;
            if (!b.output) if (trailingComment(line[lead..], b.lang)) |rel| {
                // A comment after code: it wraps as comment lines in its own
                // column, or goes on its own lines above the code when that
                // column leaves too little room.
                const cc = lead + rel;
                const code = std.mem.trimEnd(u8, line[0..cc], " ");
                const text = line[cc..];
                const mark_len: usize = if (std.mem.startsWith(u8, text, "//")) 2 else 1;
                const mark = text[0..mark_len];
                const body = std.mem.trimStart(u8, text[mark_len..], " ");
                if (code.len < cc and cc + mark_len + 1 + 16 <= cols) {
                    try out.appendSlice(c.a, line[0..cc]);
                    try wrapWords(c, &out, body, mark, cc, cols);
                    continue;
                }
                try out.appendNTimes(c.a, ' ', lead);
                try wrapWords(c, &out, body, mark, lead, cols);
                try out.append(c.a, '\n');
                try c.wrapLine(&out, code, lead, cols, sh, false);
                continue;
            };
            try c.wrapLine(&out, line, lead, cols, sh, !b.output and isCommentLine(line[lead..]));
        }
        if (!wrapped) return b;
        const nb = try c.a.create(md.Block);
        nb.* = b.*;
        nb.text = try out.toOwnedSlice(c.a);
        return nb;
    }

    fn isCommentLine(t: []const u8) bool {
        return std.mem.startsWith(u8, t, "#") or std.mem.startsWith(u8, t, "//");
    }

    /// The offset of a comment after code in `t` (a line with no indent):
    /// `#` or `;#` after a space, or `//`, outside quotes; null for none or
    /// for a line that is all comment.
    fn trailingComment(t: []const u8, lang: []const u8) ?usize {
        if (isCommentLine(t)) return null;
        const slashes = std.mem.eql(u8, lang, "js") or std.mem.eql(u8, lang, "javascript") or std.mem.eql(u8, lang, "ts") or std.mem.eql(u8, lang, "zig") or std.mem.eql(u8, lang, "c");
        var quote: u8 = 0;
        var i: usize = 1;
        while (i < t.len) : (i += 1) {
            const ch = t[i];
            if (quote != 0) {
                if (ch == '\\') i += 1 else if (ch == quote) quote = 0;
                continue;
            }
            if (ch == '"' or (ch == '\'' and !std.mem.eql(u8, lang, "tcl"))) {
                quote = ch;
                continue;
            }
            if (slashes) {
                if (ch == '/' and i + 1 < t.len and t[i + 1] == '/' and t[i - 1] == ' ') return i;
            } else if (ch == '#' and t[i - 1] == ' ') {
                // In Tcl a comment after code needs `;` before it.
                if (std.mem.eql(u8, lang, "tcl")) {
                    const before = std.mem.trimEnd(u8, t[0..i], " ");
                    if (before.len == 0 or before[before.len - 1] != ';') continue;
                }
                return i;
            }
        }
        return null;
    }

    /// Appends the words of `body` from column `col` as comment lines with
    /// the mark `mark`, each in `cols` columns; the first line is the rest
    /// of the line in `out`.
    fn wrapWords(c: *Ctx, out: *std.ArrayList(u8), body: []const u8, mark: []const u8, col: usize, cols: usize) !void {
        var x = col;
        var start_line = true;
        var words = std.mem.tokenizeScalar(u8, body, ' ');
        while (words.next()) |word| {
            if (start_line) {
                try out.appendSlice(c.a, mark);
                x += mark.len;
                start_line = false;
            } else if (x + 1 + word.len > cols) {
                try out.append(c.a, '\n');
                try out.appendNTimes(c.a, ' ', col);
                try out.appendSlice(c.a, mark);
                x = col + mark.len;
            }
            try out.append(c.a, ' ');
            try out.appendSlice(c.a, word);
            x += 1 + word.len;
        }
        if (start_line) try out.appendSlice(c.a, mark);
    }

    /// Appends `line` wrapped into lines of `cols` columns: see wrapCode.
    fn wrapLine(c: *Ctx, out: *std.ArrayList(u8), line: []const u8, lead: usize, cols: usize, sh: bool, comment: bool) !void {
        const trimmed = line[lead..];
        const shell_cmd = sh and std.mem.startsWith(u8, trimmed, "$ ");
        const hang = @min(lead + 4, cols / 2);
        var rest = line;
        var room = cols;
        while (true) {
            const tail_room = if (shell_cmd) room - 2 else room;
            if ((std.unicode.utf8CountCodepoints(rest) catch rest.len) <= room) {
                try out.appendSlice(c.a, rest);
                return;
            }
            // Columns are characters: the byte offset of the edge.
            const limit = colByte(rest, tail_room);
            var cut = breakAt(rest, limit, shell_cmd);
            if (cut == 0) cut = limit;
            try out.appendSlice(c.a, std.mem.trimEnd(u8, rest[0..cut], " "));
            if (shell_cmd) try out.appendSlice(c.a, " \\");
            try out.append(c.a, '\n');
            if (!shell_cmd) try out.append(c.a, if (comment) cont_comment else cont);
            rest = std.mem.trimStart(u8, rest[cut..], " ");
            // The mark takes no column: it sits in the hang.
            try out.appendNTimes(c.a, ' ', hang);
            room = cols - hang;
        }
    }

    /// The byte offset after the first `n` characters of the UTF-8 text `s`.
    fn colByte(s: []const u8, n: usize) usize {
        var i: usize = 0;
        var k: usize = 0;
        while (i < s.len and k < n) : (k += 1) {
            i += std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
        }
        return @min(i, s.len);
    }

    /// The column after which `line` breaks to fit in `room` columns, or 0
    /// when it has no good point in the right half. A shell command breaks
    /// only at a space outside quotes.
    fn breakAt(line: []const u8, room: usize, shell_only: bool) usize {
        var best: usize = 0;
        var quote: u8 = 0;
        var i: usize = 0;
        while (i < line.len and i < room) : (i += 1) {
            const ch = line[i];
            if (quote != 0) {
                if (ch == quote) quote = 0;
                if (shell_only) continue;
            } else if (shell_only and (ch == '\'' or ch == '"')) {
                quote = ch;
                continue;
            }
            const good = switch (ch) {
                ' ' => i > 0,
                '/', ',', ';', '|', '(', '[', '{', '=' => !shell_only,
                ':' => !shell_only and i + 1 < line.len and line[i + 1] == ':',
                else => false,
            };
            if (!good) continue;
            const end = if (ch == ':') i + 2 else i + 1;
            if (end <= room) best = end;
        }
        return if (best * 2 >= room) best else 0;
    }

    // ---- pages ----

    const PageItems = struct { items: []u32, chapter: u32, blank: bool = false };

    fn paginate(c: *Ctx) ![]PageItems {
        var pages: std.ArrayList(PageItems) = .empty;
        var deferred: std.ArrayList(u32) = .empty;
        var i: u32 = 0;
        const total = c.st.lines;
        while (i < c.items.items.len or deferred.items.len > 0) {
            // A chapter opener or a part page goes on a right-hand page:
            // a blank page comes first when the next folio is even.
            if (c.st.recto and deferred.items.len == 0 and i < c.items.items.len and c.items.items[i].page_break and
                (c.st.first_folio + @as(u32, @intCast(pages.items.len))) % 2 == 0)
            {
                try pages.append(c.a, .{ .items = &.{}, .chapter = 0, .blank = true });
            }
            var content: std.ArrayList(u32) = .empty;
            var used: u32 = 0;
            const page_chapter = if (i < c.items.items.len) c.items.items[i].chapter else 0;
            // Floats from the page before go at the top.
            const d: usize = 0;
            while (d < deferred.items.len) {
                const it = c.items.items[deferred.items[d]];
                const k = if (used == 0) it.k_top else it.k;
                if (used + k <= total) {
                    try content.append(c.a, deferred.items[d]);
                    used += k;
                    _ = deferred.orderedRemove(d);
                } else break;
            }
            // A table that goes on from the page before starts with its
            // header row again.
            if (i < c.items.items.len and content.items.len == 0) {
                const first = c.items.items[i];
                if (first.kind == .unit and c.units.items[first.ref].kind == .row and c.units.items[first.ref].row > 0) {
                    const h = c.units.items[first.ref].head;
                    var hu = c.units.items[h];
                    hu.last_row = false;
                    const id: u32 = @intCast(c.units.items.len);
                    try c.units.append(c.gpa, hu);
                    var most: u32 = 1;
                    for (hu.cells) |cell| most = @max(most, @as(u32, @intCast(cell.len)));
                    try c.items.insert(c.gpa, i, .{ .kind = .unit, .ref = id, .k = most + 1, .k_top = most, .chapter = first.chapter });
                    c.items.items[i + 1].no_break_before = true;
                }
            }
            var best: ?struct { len: usize, at: u32, used: u32 } = null;
            const start = i;
            while (i < c.items.items.len) {
                const it = &c.items.items[i];
                if (it.page_break and content.items.len > 0) break;
                if (!it.no_break_before and content.items.len > 0 and i > start) best = .{ .len = content.items.len, .at = i, .used = used };
                const k = if (used == 0) it.k_top else it.k;
                if (used + k <= total) {
                    try content.append(c.a, i);
                    used += k;
                    i += 1;
                    continue;
                }
                if (it.float and content.items.len > 0) {
                    try deferred.append(c.a, i);
                    i += 1;
                    continue;
                }
                // A code block or a table row splits when 2 or more of its
                // lines fit and 2 or more go on the next page.
                if (it.kind == .unit and c.units.items[it.ref].kind == .code and try c.splitCode(i, total - used, used == 0)) continue;
                if (it.kind == .unit and c.units.items[it.ref].kind == .row and try c.splitRow(i, total - used)) continue;
                if (it.kind == .unit and c.units.items[it.ref].kind == .aside and try c.splitAside(i, total - used)) continue;
                if (best) |b| {
                    if (b.at > start) {
                        content.shrinkRetainingCapacity(b.len);
                        // Drop deferred floats past the break: they come again.
                        var q: usize = 0;
                        while (q < deferred.items.len) {
                            if (deferred.items[q] >= b.at) _ = deferred.orderedRemove(q) else q += 1;
                        }
                        i = b.at;
                        break;
                    }
                }
                if (content.items.len == 0) {
                    try content.append(c.a, i);
                    i += 1;
                    c.msg("an item of {d} lines does not fit on a page", .{k});
                }
                break;
            }
            if (content.items.len == 0 and i >= c.items.items.len and deferred.items.len > 0) {
                // A float that fits on no page.
                try content.append(c.a, deferred.orderedRemove(0));
            }
            // A page that ends 4 or more lines short inside a chapter.
            if (i < c.items.items.len and c.items.items[i].chapter == page_chapter and !c.items.items[i].page_break and total - used >= 4) {
                c.stats.short_pages += 1;
                const nx = c.items.items[i];
                const what = if (nx.kind == .unit) @tagName(c.units.items[nx.ref].kind) else @tagName(nx.kind);
                c.msg("page {d} of chapter {d} is {d} lines short: the next item is a {s} of {d} lines", .{ pages.items.len + 1, page_chapter, total - used, what, nx.k });
            }
            try pages.append(c.a, .{ .items = try content.toOwnedSlice(c.a), .chapter = page_chapter });
        }
        return pages.toOwnedSlice(c.a);
    }

    /// Splits the code unit of item `i` so its first part fills `room`
    /// lines. Returns false when a part has fewer than 2 lines.
    fn splitCode(c: *Ctx, i: u32, room: u32, at_top: bool) !bool {
        const u = c.units.items[c.items.items[i].ref];
        const n = u.code_to - u.code_from;
        if (n < 4) return false;
        var a = u;
        var m: u32 = n - 2;
        while (m >= 2) : (m -= 1) {
            a.code_to = u.code_from + m;
            if (c.linesFor(c.codeUnitHeight(a), c.codeGap(), at_top) <= room) break;
        }
        if (m < 2) return false;
        a.code_to = u.code_from + m;
        a.height = c.codeUnitHeight(a);
        var b = u;
        b.code_from = u.code_from + m;
        b.height = c.codeUnitHeight(b);
        c.units.items[c.items.items[i].ref] = a;
        const it = c.items.items[i];
        c.items.items[i].k = c.linesFor(a.height, c.codeGap(), false);
        c.items.items[i].k_top = c.linesFor(a.height, c.codeGap(), true);
        const id: u32 = @intCast(c.units.items.len);
        try c.units.append(c.gpa, b);
        try c.items.insert(c.gpa, i + 1, .{ .kind = .unit, .ref = id, .k = c.linesFor(b.height, c.codeGap(), false), .k_top = c.linesFor(b.height, c.codeGap(), true), .chapter = it.chapter });
        return true;
    }

    /// Splits the table row of item `i` so its first part fills `room`
    /// lines: the lines of each cell up to the cut go in the first part.
    /// The header row does not split. Returns false when a part has
    /// fewer than 2 lines.
    fn splitRow(c: *Ctx, i: u32, room: u32) !bool {
        const u = c.units.items[c.items.items[i].ref];
        if (u.row == 0) return false;
        var most: u32 = 1;
        for (u.cells) |cell| most = @max(most, @as(u32, @intCast(cell.len)));
        if (most < 4) return false;
        const extra: u32 = @intFromBool(u.last_row);
        // The first part has no rule below it, and the second part keeps
        // the rule of the last row.
        if (room < 2) return false;
        const m = @min(room, most - 2);
        if (m < 2) return false;
        const first = try c.a.alloc([]Line, u.cells.len);
        const second = try c.a.alloc([]Line, u.cells.len);
        for (u.cells, first, second) |cell, *f, *s2| {
            const cut = @min(cell.len, m);
            f.* = cell[0..cut];
            s2.* = cell[cut..];
        }
        var a = u;
        a.cells = first;
        a.last_row = false;
        a.height = @as(f32, @floatFromInt(m)) * c.L();
        var b = u;
        b.cells = second;
        b.height = @as(f32, @floatFromInt(most - m)) * c.L();
        c.units.items[c.items.items[i].ref] = a;
        const it = c.items.items[i];
        c.items.items[i].k = m;
        c.items.items[i].k_top = m;
        const id: u32 = @intCast(c.units.items.len);
        try c.units.append(c.gpa, b);
        try c.items.insert(c.gpa, i + 1, .{ .kind = .unit, .ref = id, .k = most - m + extra, .k_top = most - m + extra, .chapter = it.chapter });
        return true;
    }

    /// Splits the aside of item `i` so its first part fills `room` lines:
    /// each part is a box of its own lines. Returns false when a part has
    /// fewer than 2 lines.
    fn splitAside(c: *Ctx, i: u32, room: u32) !bool {
        const u = c.units.items[c.items.items[i].ref];
        const n: u32 = @intCast(u.lines.len);
        if (n < 4 or room < 3) return false;
        // A part takes its lines and one line for the space of its box.
        const m = @min(room - 1, n - 2);
        if (m < 2) return false;
        var a = u;
        a.lines = u.lines[0..m];
        a.height = @as(f32, @floatFromInt(m)) * c.L();
        var b = u;
        b.lines = u.lines[m..];
        b.height = @as(f32, @floatFromInt(n - m)) * c.L();
        c.units.items[c.items.items[i].ref] = a;
        const it = c.items.items[i];
        c.items.items[i].k = m + 1;
        c.items.items[i].k_top = m + 1;
        const id: u32 = @intCast(c.units.items.len);
        try c.units.append(c.gpa, b);
        try c.items.insert(c.gpa, i + 1, .{ .kind = .unit, .ref = id, .k = n - m + 1, .k_top = n - m + 1, .chapter = it.chapter });
        return true;
    }

    // ---- render ----

    fn gridY(c: *const Ctx, line: f32) f32 {
        return c.st.page_h - c.st.top - line * c.L();
    }

    fn leftX(c: *const Ctx, folio: u32) f32 {
        return if (folio % 2 == 1) c.st.inner else c.st.outer;
    }

    fn renderPages(c: *Ctx, pages: []const PageItems) !void {
        var chapter_title: []const u8 = "";
        var section: []const u8 = "";
        for (pages, 0..) |pg, pi| {
            const p = try c.doc.addPage(c.st.page_w, c.st.page_h);
            c.cur_page = p;
            const folio: u32 = c.st.first_folio + @as(u32, @intCast(pi));
            c.cur_folio = folio;
            if (pg.chapter > 0 and !c.chapter_first.contains(pg.chapter)) try c.chapter_first.put(c.a, pg.chapter, folio);
            const x0 = c.leftX(folio);
            var used: i32 = 0;
            var opener = false;
            var part = false;
            var first_section: []const u8 = "";
            for (pg.items, 0..) |idx, n| {
                const it = c.items.items[idx];
                const k: i32 = @intCast(if (n == 0) it.k_top else it.k);
                switch (it.kind) {
                    .line => try c.renderLine(c.lines.items[it.ref], x0, c.gridY(@floatFromInt(used + k - 1))),
                    .unit => {
                        const u = &c.units.items[it.ref];
                        if (u.kind == .opener) {
                            opener = true;
                            chapter_title = u.title;
                        }
                        if (u.kind == .part) part = true;
                        if (u.kind == .heading and u.block.level == 2) {
                            section = u.title;
                            if (first_section.len == 0) first_section = u.title;
                        }
                        try c.renderUnit(u, x0, used, k, n == 0);
                    },
                }
                used += k;
            }
            try c.doc.setLabel(p, try std.fmt.allocPrint(c.a, "arabic:{d}", .{c.st.first_folio}));
            // A blank page and a part page have no running head and no folio.
            if (!pg.blank and !part) try c.renderHead(p, folio, x0, opener, chapter_title, if (first_section.len > 0) first_section else section, pg.chapter);
        }
        c.stats.pages = @intCast(pages.len);
    }

    /// The text of the folio FOLIO of a page of CHAPTER: the number, or
    /// with `folio_chapter` the chapter and the page in it, such as "3-2".
    fn folioText(c: *Ctx, folio: u32, chapter: u32) ![]const u8 {
        if (c.st.folio_chapter and chapter > 0) {
            if (c.chapter_first.get(chapter)) |first| {
                return std.fmt.allocPrint(c.a, "{s}{d}-{d}", .{ c.st.folio_word, chapter, folio - first + 1 });
            }
        }
        return std.fmt.allocPrint(c.a, "{s}{d}", .{ c.st.folio_word, folio });
    }

    fn renderHead(c: *Ctx, p: u32, folio: u32, x0: f32, opener: bool, chapter_title: []const u8, section: []const u8, chapter: u32) !void {
        const size = c.st.head_size;
        const num = try c.folioText(folio, chapter);
        const y_foot = c.gridY(@floatFromInt(c.st.lines - 1)) - 2.6 * c.L();
        if (opener) {
            const w = try c.textWidth(c.f.sans, size + 0.5, num);
            _ = try c.doc.text(p, c.f.sans, size + 0.5, x0 + (c.measure() - w) / 2, y_foot, num, c.st.gray, false);
            return;
        }
        const y = c.st.page_h - c.st.top + 2.2 * c.L();
        const verso = folio % 2 == 0;
        var label: []const u8 = undefined;
        if (verso) {
            label = if (chapter > 0)
                try std.fmt.allocPrint(c.a, "{s} {d}  \u{00b7}  {s}", .{ c.st.chapter_word, chapter, chapter_title })
            else
                chapter_title;
        } else label = section;
        const up = try upper(c.a, label);
        const tr = try c.tracked(c.f.sans, size, up, 0.08);
        const nw = try c.textWidth(c.f.sans_bold, size + 0.5, num);
        if (verso) {
            _ = try c.doc.text(p, c.f.sans_bold, size + 0.5, x0, y, num, c.st.text, false);
            try c.doc.glyphRun(p, c.f.sans, size, x0 + nw + 12, y, tr.glyphs, up, c.st.gray);
        } else {
            const lw = c.widthOf(tr);
            try c.doc.glyphRun(p, c.f.sans, size, x0 + c.measure() - nw - 12 - lw, y, tr.glyphs, up, c.st.gray);
            _ = try c.doc.text(p, c.f.sans_bold, size + 0.5, x0 + c.measure() - nw, y, num, c.st.text, false);
        }
    }

    /// A run with `em` of extra space after each glyph.
    fn tracked(c: *Ctx, font: u32, size: f32, text: []const u8, em: f32) !BoxInfo {
        const b = try c.shape(font, size, text, false);
        const add: i32 = @intFromFloat(em * c.doc.font(font).unitsPerEm());
        for (b.glyphs) |*g| g.advance += add;
        return b;
    }

    /// Sets the font expansion and the margin kerning of the box of a
    /// word of the text font.
    fn microtype(c: *Ctx, item: *knuth.Item, inf: BoxInfo) void {
        if (item.kind != .box or inf.glyphs.len == 0) return;
        const e = std.math.clamp(c.st.expansion, 0, 0.1);
        item.stretch = item.width * e;
        item.shrink = item.width * e;
        const last = lastCp(inf.text);
        item.protrude = protrusion(last) * charWidth(c, inf, last);
        const first = firstCp(inf.text);
        if (first == '\u{201c}' or first == '\u{2018}') item.protrude_left = protrusion(first) * charWidth(c, inf, first);
    }

    fn protrusion(cp: u21) f32 {
        return switch (cp) {
            '.', ',' => 0.6,
            '-', '\u{2013}' => 0.5,
            '\u{2019}', '\u{201d}', '\'' => 0.6,
            ':', ';' => 0.4,
            '\u{2018}', '\u{201c}' => 0.6,
            else => 0,
        };
    }

    fn lastCp(s: []const u8) u21 {
        if (s.len == 0) return 0;
        var i = s.len - 1;
        while (i > 0 and s[i] & 0xc0 == 0x80) i -= 1;
        return std.unicode.utf8Decode(s[i..]) catch 0;
    }

    fn firstCp(s: []const u8) u21 {
        if (s.len == 0) return 0;
        const n = std.unicode.utf8ByteSequenceLength(s[0]) catch return 0;
        if (n > s.len) return 0;
        return std.unicode.utf8Decode(s[0..n]) catch 0;
    }

    fn renderLine(c: *Ctx, l: Line, x0: f32, y: f32) !void {
        const p = c.paras.items[l.para];
        var start = l.from;
        if (!l.first) {
            while (start < l.to and p.items[start].kind != .box) start += 1;
        }
        const end = l.to;
        // Sums of the line, for the ratio with margin kerning.
        var w: f32 = 0;
        var box_y: f32 = 0;
        var glue_y: f32 = 0;
        var z_s: f32 = 0;
        var k = start;
        while (k < end) : (k += 1) {
            const it = p.items[k];
            switch (it.kind) {
                .box => {
                    w += it.width;
                    box_y += it.stretch;
                    z_s += it.shrink;
                },
                .glue => {
                    w += it.width;
                    glue_y += it.stretch;
                    z_s += it.shrink;
                },
                .penalty => {},
            }
        }
        const brk = p.items[end];
        const hyphen = brk.kind == .penalty and brk.width > 0;
        if (hyphen) w += brk.width;
        // The same margin kerning as the breaker used.
        const pr = knuth.protrudeRight(p.items, end);
        const pl = knuth.protrudeLeft(p.items, start);
        const last_line = brk.kind == .penalty and brk.penalty <= -knuth.inf_penalty;
        const target = l.width + pr + pl;
        var r: f32 = 0;
        if (w < target) {
            // A line that has no space and is too short for its letters
            // keeps its natural width.
            if (glue_y > 0 or target - w <= box_y) r = knuth.stretchRatio(target - w, box_y, glue_y);
        } else if (w > target) {
            r = if (z_s > 0) (target - w) / z_s else 0;
            if (r < -1) r = -1;
        }
        if ((last_line and w <= target) or (l.ragged and w <= target)) r = 0;
        var x = x0 + l.x - pl;
        if (l.marker.len > 0) {
            const mw = try c.textWidth(c.f.serif, c.st.size, l.marker);
            _ = try c.doc.text(c.cur_page, c.f.serif, c.st.size, x0 + l.x - mw - c.st.indent * 0.5, y, l.marker, c.st.text, false);
        }
        k = start;
        var link_from: ?f32 = null;
        var link_url: []const u8 = "";
        while (k < end) : (k += 1) {
            const it = p.items[k];
            switch (it.kind) {
                .box => {
                    const inf = p.infos[k];
                    var gx = x;
                    if (inf.kbd) {
                        // The key: a light fill and a thin frame around
                        // its letters, inside the width of its box.
                        const pad = kbdPad(inf.size);
                        const inset = pad * 0.35;
                        const bot = y - inf.size * 0.28;
                        const h = inf.size * 1.12;
                        const x0k = x + inset;
                        const x1k = x + it.width - inset;
                        try c.doc.rect(c.cur_page, x0k, bot, x1k - x0k, h, c.st.code_bg);
                        const lw: f32 = 0.4;
                        try c.doc.line(c.cur_page, x0k, bot, x1k, bot, lw, c.st.rule);
                        try c.doc.line(c.cur_page, x0k, bot + h, x1k, bot + h, lw, c.st.rule);
                        try c.doc.line(c.cur_page, x0k, bot, x0k, bot + h, lw, c.st.rule);
                        try c.doc.line(c.cur_page, x1k, bot, x1k, bot + h, lw, c.st.rule);
                        gx += pad;
                    }
                    // Font expansion: the box gets the share of the ratio
                    // of its stretch or shrink, and its letters a scale.
                    // Past a ratio of 1 only the spaces grow.
                    const dw = if (r >= 0) @min(r, 1) * it.stretch else r * it.shrink;
                    if (inf.glyphs.len > 0) {
                        const hscale = if (it.width > 0) 1 + dw / it.width else 1;
                        try c.doc.glyphRunScaled(c.cur_page, inf.font, inf.size, gx, y + inf.rise, inf.glyphs, inf.text, inf.color, hscale);
                        for (inf.index) |term| try c.index.append(c.a, .{ .term = term, .page = c.cur_folio });
                    }
                    if (inf.link.len > 0) {
                        if (link_from == null or !std.mem.eql(u8, link_url, inf.link)) {
                            try c.flushLink(&link_from, link_url, x, y);
                            link_from = x;
                            link_url = inf.link;
                        }
                    } else try c.flushLink(&link_from, link_url, x, y);
                    x += it.width + dw;
                },
                .glue => {
                    x += it.width + (if (r >= 0) r * it.stretch else r * it.shrink);
                },
                .penalty => {},
            }
        }
        if (hyphen) {
            const inf = p.infos[end];
            _ = try c.doc.text(c.cur_page, inf.font, inf.size, x, y, "-", l.color, false);
            x += brk.width;
        }
        try c.flushLink(&link_from, link_url, x, y);
    }

    /// The space on each side of the letters of a key (`<kbd>`).
    fn kbdPad(size: f32) f32 {
        return size * 0.3;
    }

    fn charWidth(c: *Ctx, inf: BoxInfo, cp: u21) f32 {
        const ft = c.doc.font(inf.font);
        return @as(f32, @floatFromInt(ft.advanceOf(cp))) * inf.size / ft.unitsPerEm();
    }

    fn flushLink(c: *Ctx, from: *?f32, url: []const u8, x: f32, y: f32) !void {
        const x1 = from.* orelse return;
        from.* = null;
        if (url.len == 0) return;
        const r = [4]f32{ x1, y - 3, x, y + c.st.size * 0.8 };
        if (url[0] == '#') {
            if (c.targets.get(url[1..])) |t| try c.doc.link(c.cur_page, r, null, t.dest);
        } else try c.doc.link(c.cur_page, r, url, null);
    }

    fn renderUnit(c: *Ctx, u: *Unit, x0: f32, used: i32, k: i32, at_top: bool) !void {
        const L_ = c.L();
        // The area between the text line before and the text line after.
        const top_y: f32 = if (at_top) c.gridY(0) + c.bodyAsc() else c.gridY(@floatFromInt(used - 1)) - c.bodyDesc();
        const bottom_y: f32 = c.gridY(@floatFromInt(used + k)) + c.bodyAsc();
        const page = c.cur_page;
        switch (u.kind) {
            .opener => {
                const b = u.block;
                const label = if (u.chapter > 0) try std.fmt.allocPrint(c.a, "{s} {d}", .{ c.st.chapter_word, u.chapter }) else "";
                const y_label = c.gridY(1);
                if (label.len > 0) {
                    const up = try upper(c.a, label);
                    const t = try c.tracked(c.f.sans_bold, 9, up, 0.12);
                    try c.doc.glyphRun(page, c.f.sans_bold, 9, x0, y_label, t.glyphs, up, c.st.gray);
                }
                var y = c.gridY(3);
                for (u.lines) |l| {
                    try c.renderHeadingLine(l, x0, y, c.f.sans_bold);
                    y -= c.st.h1_size * 1.15;
                }
                const rule_y = y + c.st.h1_size * 1.15 - c.st.h1_size * 0.55;
                try c.doc.line(page, x0, rule_y, x0 + c.measure(), rule_y, 0.6, c.st.rule);
                try c.doc.addDest(b.id, page, x0, c.gridY(0) + 20);
                try c.folios_out.put(c.a, b.id, c.cur_folio);
                try c.doc.addOutline(u.title, 1 + c.outline_shift, page, c.gridY(0) + 20);
                u.page = page;
                u.folio = c.cur_folio;
                u.dest_y = c.gridY(0) + 20;
            },
            .part => {
                // "PART II" and the title, in the middle of the measure, a
                // third of the way down the page.
                const label = try std.fmt.allocPrint(c.a, "PART {s}", .{try roman(c.a, u.part_no)});
                const t = try c.tracked(c.f.sans_bold, 10, label, 0.16);
                const y_label = c.gridY(@floatFromInt(c.st.lines / 3));
                try c.doc.glyphRun(page, c.f.sans_bold, 10, x0 + (c.measure() - c.widthOf(t)) / 2, y_label, t.glyphs, label, c.st.gray);
                var y = y_label - 2.6 * c.L();
                for (u.lines) |l| {
                    const w = naturalWidth(c.paras.items[l.para], l.from, l.to, l.first);
                    try c.renderHeadingLine(l, x0 + (c.measure() - w) / 2, y, c.f.sans_bold);
                    y -= c.st.h1_size * 1.15;
                }
                const rule_y = y + c.st.h1_size * 1.15 - c.st.h1_size * 0.7;
                try c.doc.line(page, x0 + c.measure() / 2 - 24, rule_y, x0 + c.measure() / 2 + 24, rule_y, 0.8, c.st.rule);
                try c.doc.addDest(u.block.id, page, x0, y_label + 20);
                try c.doc.addOutline(u.title, 1, page, y_label + 20);
                u.page = page;
                u.folio = c.cur_folio;
                u.dest_y = y_label + 20;
            },
            .heading => {
                const b = u.block;
                const size = if (b.level == 2) c.st.h2_size else c.st.h3_size;
                const nl: f32 = @floatFromInt(u.lines.len);
                // The last heading line sits a fixed space above the next text line.
                const after: f32 = if (b.level == 2) 1.45 * L_ else 1.3 * L_;
                var y = c.gridY(@floatFromInt(used + k)) + after + (nl - 1) * size * 1.2;
                if (at_top) y = @min(y, c.gridY(0));
                if (b.number.len > 0 and !c.st.number_inline) {
                    const nw = try c.textWidth(c.f.sans, size, b.number);
                    _ = try c.doc.text(page, c.f.sans, size, x0 - nw - 8, y, b.number, c.st.accent orelse c.st.gray, false);
                }
                if (c.st.head_rule and b.level == 2) {
                    const ry = y + size * 1.25;
                    try c.doc.line(page, x0, ry, x0 + c.measure(), ry, 0.8, c.st.accent orelse c.st.text);
                }
                const ytop = y;
                for (u.lines) |l| {
                    try c.renderHeadingLine(l, x0, y, c.f.sans_bold);
                    y -= size * 1.2;
                }
                if (b.id.len > 0) {
                    try c.doc.addDest(b.id, page, x0 - 30, ytop + size + 4);
                    try c.folios_out.put(c.a, b.id, c.cur_folio);
                }
                try c.doc.addOutline(u.title, b.level + c.outline_shift, page, ytop + size + 4);
                u.page = page;
                u.folio = c.cur_folio;
                u.dest_y = ytop + size + 4;
            },
            .code => {
                const b = u.block;
                const h = u.height;
                const mid = (top_y + bottom_y) / 2;
                const box_top = if (at_top) top_y else mid + h / 2;
                const box_w = c.measure();
                try c.doc.rect(page, x0, box_top - h, box_w, h, if (b.output) .{ 1, 1, 1 } else c.st.code_bg);
                if (b.output) try c.doc.rect(page, x0, box_top - h, 1.2, h, c.st.rule);
                if (c.st.code_frame) {
                    const yb = box_top - h;
                    try c.doc.line(page, x0, box_top, x0 + box_w, box_top, 0.5, c.st.text);
                    try c.doc.line(page, x0, yb, x0 + box_w, yb, 0.5, c.st.text);
                    try c.doc.line(page, x0 + box_w, yb, x0 + box_w, box_top, 0.5, c.st.text);
                    try c.doc.rect(page, x0, yb, 2.5, h, c.st.text);
                }
                var y = box_top - c.st.code_pad - c.st.code_size * 0.78;
                var it = std.mem.splitScalar(u8, b.text, '\n');
                var n: u32 = 0;
                while (it.next()) |line| : (n += 1) {
                    if (n < u.code_from) continue;
                    if (n >= u.code_to) break;
                    try c.renderCodeLine(b, line, x0 + c.st.code_pad, y);
                    y -= c.st.code_leading;
                }
                const nc: u32 = @intCast(std.mem.count(u8, b.text, "\n") + 1);
                if (u.extra) |o| if (u.code_to > nc) {
                    // A thin rule when the part has code too, then the
                    // lines of the output in the part.
                    if (u.code_from < nc) {
                        const ry = y + c.st.code_leading - c.st.code_size * 0.3 - c.st.code_pad * 0.5;
                        try c.doc.line(page, x0 + c.st.code_pad, ry, x0 + box_w - c.st.code_pad, ry, 0.4, c.st.rule);
                        y -= c.st.code_pad;
                    }
                    var ot = std.mem.splitScalar(u8, o.text, '\n');
                    var oi: u32 = nc;
                    while (ot.next()) |line| : (oi += 1) {
                        if (oi < u.code_from) continue;
                        if (oi >= u.code_to) break;
                        try c.renderCodeLine(o, line, x0 + c.st.code_pad, y);
                        y -= c.st.code_leading;
                    }
                };
            },
            .row => {
                const above: i32 = @intFromBool(u.row == 0 and !at_top);
                const first_base = c.gridY(@floatFromInt(used + above));
                var most: usize = 1;
                for (u.cells) |cell| {
                    var y = first_base;
                    for (cell) |l| {
                        try c.renderLine(l, x0, y);
                        y -= L_;
                    }
                    most = @max(most, cell.len);
                }
                // A rule sits in the middle of the space between two lines.
                const half = (L_ - c.bodyAsc() - c.bodyDesc()) / 2;
                const last_base = first_base - @as(f32, @floatFromInt(most - 1)) * L_;
                const x1 = x0 + u.table_x;
                const x2 = x1 + u.table_w;
                if (u.row == 0) {
                    const top = first_base + c.bodyAsc() + half;
                    try c.doc.line(page, x1, top, x2, top, 0.8, c.st.text);
                }
                const bot = last_base - c.bodyDesc() - half;
                if (c.st.table_grid) {
                    // A form: a rule under each row, and a rule at each side
                    // of each column, with a heavier frame.
                    const top = first_base + c.bodyAsc() + half;
                    const heavy = u.row == 0 or u.last_row;
                    try c.doc.line(page, x1, bot, x2, bot, if (heavy) 0.9 else 0.4, c.st.text);
                    var cx = x1;
                    for (u.cols, 0..) |w, ci| {
                        try c.doc.line(page, cx, top, cx, bot, if (ci == 0) 0.9 else 0.4, c.st.text);
                        cx += w + 2 * u.pad;
                    }
                    try c.doc.line(page, x2, top, x2, bot, 0.9, c.st.text);
                } else if (u.row == 0 or u.last_row) {
                    try c.doc.line(page, x1, bot, x2, bot, if (u.last_row) 0.8 else 0.5, if (u.last_row) c.st.text else c.st.rule);
                } else if (u.rules) {
                    // A hairline between rows of more than one line.
                    try c.doc.line(page, x1, bot, x2, bot, 0.25, c.st.rule);
                }
            },
            .aside => {
                const b = u.block;
                const n: f32 = @floatFromInt(u.lines.len);
                const first_base = c.gridY(@floatFromInt(used + 1)) + (if (at_top) L_ else 0);
                const last_base = first_base - (n - 1) * L_;
                const pad = 0.42 * L_;
                const box_top = first_base + c.bodyAsc() + pad;
                const box_bot = last_base - c.bodyDesc() - pad;
                const missing = std.mem.eql(u8, b.aside, "MISSING");
                try c.doc.rect(page, x0, box_bot, c.measure(), box_top - box_bot, if (missing) .{ 0.985, 0.96, 0.92 } else c.st.aside_bg);
                try c.doc.rect(page, x0, box_bot, 2, box_top - box_bot, if (missing) .{ 0.8, 0.55, 0.2 } else c.st.accent orelse c.st.aside_bar);
                var y = first_base;
                for (u.lines) |l| {
                    try c.renderLine(l, x0, y);
                    y -= L_;
                }
            },
            .figure => {
                // The picture fills the lines from the first line of the
                // unit; the caption sits on the grid under it.
                const first: i32 = used + @intFromBool(!at_top);
                const img_lines: i32 = @intFromFloat(@ceil((if (u.img_h > 0) u.img_h else 5 * L_) / L_));
                const box_top = c.gridY(@floatFromInt(first)) + c.bodyAsc();
                const box_bot = c.gridY(@floatFromInt(first + img_lines - 1)) - c.bodyDesc();
                const cx = x0 + (c.measure() - u.img_w) / 2;
                const ctop = (box_top + box_bot) / 2 + u.img_h / 2;
                if (u.image) |img| {
                    try c.doc.image(page, img, cx, ctop - u.img_h, u.img_w, u.img_h);
                } else if (u.svg_src.len > 0) {
                    svg.draw(c.a, c.doc, page, u.svg_src, .{ .sans = c.f.sans, .sans_bold = c.f.sans_bold, .mono = c.f.mono, .mono_bold = c.f.mono_bold }, cx, ctop, u.img_w) catch |e| switch (e) {
                        error.OutOfMemory => return error.OutOfMemory,
                        else => c.msg("the figure {s} has SVG that the reader cannot draw", .{u.block.text}),
                    };
                } else {
                    try c.doc.rect(page, x0, box_bot, c.measure(), box_top - box_bot, c.st.code_bg);
                }
                if (u.block.id.len > 0) try c.doc.addDest(u.block.id, page, x0, box_top);
                var y = c.gridY(@floatFromInt(first + img_lines));
                for (u.caption) |l| {
                    try c.renderLine(l, x0, y);
                    y -= L_;
                }
            },
            .index_head => {},
        }
    }

    fn renderHeadingLine(c: *Ctx, l: Line, x0: f32, y: f32, font: u32) !void {
        _ = font;
        try c.renderLine(l, x0, y);
    }

    // ---- code ----

    const TokKind = enum { plain, comment, prompt, keyword, output, string };

    fn renderCodeLine(c: *Ctx, b: *const md.Block, line_in: []const u8, x0: f32, y: f32) !void {
        var x = x0;
        const size = c.st.code_size;
        var line = line_in;
        if (line.len > 0 and (line[0] == cont or line[0] == cont_comment)) {
            // A hook arrow in the hanging indent, before the text.
            const is_comment = line[0] == cont_comment;
            line = line[1..];
            var sp: usize = 0;
            while (sp < line.len and line[sp] == ' ') sp += 1;
            const adv = try c.textWidth(c.f.mono, size, "M");
            const ax = x0 + @as(f32, @floatFromInt(sp)) * adv - adv * 1.6;
            const top = y + size * 0.62;
            const mid = y + size * 0.22;
            try c.doc.line(c.cur_page, ax, top, ax, mid, 0.5, c.st.gray);
            try c.doc.line(c.cur_page, ax, mid, ax + adv * 0.95, mid, 0.5, c.st.gray);
            try c.doc.line(c.cur_page, ax + adv * 0.95, mid, ax + adv * 0.6, mid + size * 0.17, 0.5, c.st.gray);
            try c.doc.line(c.cur_page, ax + adv * 0.95, mid, ax + adv * 0.6, mid - size * 0.17, 0.5, c.st.gray);
            if (is_comment) {
                _ = try c.doc.text(c.cur_page, c.f.mono, size, x0, y, line, c.st.gray, false);
                return;
            }
        }
        const Tok = struct { text: []const u8, kind: TokKind };
        var toks: std.ArrayList(Tok) = .empty;
        const sh = std.mem.eql(u8, b.lang, "sh") or std.mem.eql(u8, b.lang, "console") or std.mem.eql(u8, b.lang, "shell");
        const tcl = std.mem.eql(u8, b.lang, "tcl");
        if (b.output) {
            try toks.append(c.a, .{ .text = line, .kind = .output });
        } else if (sh) {
            if (std.mem.startsWith(u8, line, "$ ")) {
                try toks.append(c.a, .{ .text = "$ ", .kind = .prompt });
                const rest = line[2..];
                const hash = commentStart(rest);
                try toks.append(c.a, .{ .text = rest[0..hash], .kind = .plain });
                if (hash < rest.len) try toks.append(c.a, .{ .text = rest[hash..], .kind = .comment });
            } else if (std.mem.startsWith(u8, std.mem.trimStart(u8, line, " "), "#")) {
                try toks.append(c.a, .{ .text = line, .kind = .comment });
            } else try toks.append(c.a, .{ .text = line, .kind = if (b.run) .output else .plain });
        } else if (tcl) {
            const t = std.mem.trimStart(u8, line, " ");
            if (std.mem.startsWith(u8, t, "#")) {
                try toks.append(c.a, .{ .text = line, .kind = .comment });
            } else {
                // A keyword at the start of a command is bold.
                var i: usize = 0;
                var cmd_start = true;
                while (i < line.len) {
                    const ch = line[i];
                    if (ch == ' ' or ch == '\t') {
                        var j = i;
                        while (j < line.len and (line[j] == ' ' or line[j] == '\t')) j += 1;
                        try toks.append(c.a, .{ .text = line[i..j], .kind = .plain });
                        i = j;
                        continue;
                    }
                    if (ch == '[' or ch == '{' or ch == ';') {
                        try toks.append(c.a, .{ .text = line[i .. i + 1], .kind = .plain });
                        i += 1;
                        cmd_start = true;
                        continue;
                    }
                    if (ch == '"') {
                        var j = i + 1;
                        while (j < line.len and line[j] != '"') : (j += 1) {
                            if (line[j] == '\\') j += 1;
                        }
                        j = @min(j + 1, line.len);
                        try toks.append(c.a, .{ .text = line[i..j], .kind = .string });
                        i = j;
                        cmd_start = false;
                        continue;
                    }
                    var j = i;
                    while (j < line.len and line[j] != ' ' and line[j] != '\t' and line[j] != '[' and line[j] != ']' and line[j] != '{' and line[j] != '}' and line[j] != ';') j += 1;
                    if (j == i) j = i + 1;
                    const word = line[i..j];
                    try toks.append(c.a, .{ .text = word, .kind = if (cmd_start and isKeyword(word)) .keyword else .plain });
                    cmd_start = false;
                    i = j;
                }
            }
        } else try toks.append(c.a, .{ .text = line, .kind = .plain });
        for (toks.items) |t| {
            if (t.text.len == 0) continue;
            const font = if (t.kind == .keyword) c.f.mono_bold else c.f.mono;
            const color: Rgb = switch (t.kind) {
                .comment, .prompt => c.st.gray,
                .output => .{ 0.25, 0.25, 0.25 },
                .string => .{ 0.1, 0.1, 0.1 },
                else => c.st.text,
            };
            x += try c.doc.text(c.cur_page, font, size, x, y, t.text, color, false);
        }
    }

    /// A part page: "PART N" and the title, alone on a page.
    fn addPart(c: *Ctx, title: []const u8, n: u32, width: f32) !void {
        const b = try c.a.create(md.Block);
        const spans = try c.a.alloc(md.Span, 1);
        spans[0] = .{ .text = title };
        b.* = .{ .kind = .heading, .level = 1, .spans = spans, .id = try std.fmt.allocPrint(c.a, "part-{d}", .{n}) };
        const lines = try c.headingLines(b, c.st.h1_size, width);
        try c.addUnit(.{ .kind = .part, .block = b, .chapter = 0, .lines = lines, .title = title, .part_no = n }, 0, .{ .page_break = c.items.items.len > 0, .chapter = 0 });
        const last = &c.items.items[c.items.items.len - 1];
        last.k = c.st.lines;
        last.k_top = c.st.lines;
    }

    /// The front matter: the half title, a blank page, the title page,
    /// and the copyright page. Gives the count of its pages. Their
    /// labels are roman, from i.
    fn renderFront(c: *Ctx) !u32 {
        const fr = c.st.front orelse return 0;
        const mid = c.st.page_w / 2;
        const center = struct {
            fn f(cx: *Ctx, p: u32, font: u32, size: f32, m: f32, y: f32, text: []const u8, color: Rgb) !void {
                if (text.len == 0) return;
                const w = try cx.textWidth(font, size, text);
                _ = try cx.doc.text(p, font, size, m - w / 2, y, text, color, true);
            }
        }.f;
        const half = try c.doc.addPage(c.st.page_w, c.st.page_h);
        try c.doc.setLabel(half, "roman:1");
        try center(c, half, c.f.serif, c.st.h2_size, mid, c.st.page_h * 0.7, fr.title, c.st.text);
        _ = try c.doc.addPage(c.st.page_w, c.st.page_h);
        const tp = try c.doc.addPage(c.st.page_w, c.st.page_h);
        try center(c, tp, c.f.sans_bold, c.st.h1_size * 1.4, mid, c.st.page_h * 0.68, fr.title, c.st.text);
        try center(c, tp, c.f.serif, c.st.h2_size, mid, c.st.page_h * 0.68 - c.st.h1_size * 1.4 - 10, fr.subtitle, c.st.gray);
        try center(c, tp, c.f.serif, c.st.h2_size, mid, c.st.page_h * 0.42, fr.author, c.st.text);
        try center(c, tp, c.f.sans, c.st.size, mid, c.st.page_h * 0.42 - c.st.h2_size - 8, fr.edition, c.st.gray);
        try center(c, tp, c.f.sans_bold, c.st.size, mid, c.st.page_h * 0.12, fr.publisher, c.st.text);
        // The copyright page: the lines of the notice at the foot of a
        // left-hand page.
        const cp = try c.doc.addPage(c.st.page_w, c.st.page_h);
        var lines: std.ArrayList([]const u8) = .empty;
        var it = std.mem.splitScalar(u8, fr.notice, '\n');
        while (it.next()) |l| try lines.append(c.a, l);
        const size = c.st.size * 0.85;
        const lead = size * 1.4;
        var y = c.st.page_h * 0.1 + lead * @as(f32, @floatFromInt(lines.items.len));
        const x0 = c.leftX(4);
        for (lines.items) |l| {
            if (l.len > 0) _ = try c.doc.text(cp, c.f.serif, size, x0, y, l, c.st.text, true);
            y -= lead;
        }
        return 4;
    }

    // ---- the index ----

    /// Writes the table of contents on `pages`, or with null only counts
    /// the pages that it needs. Each entry is a chapter opener or a
    /// heading down to the depth of `toc`, with its folio at the right
    /// and a link to its place. A chapter entry has a line of space
    /// before it.
    fn renderToc(c: *Ctx, pages: ?[]const u32) !usize {
        if (c.st.toc == 0) return 0;
        const first_line: u32 = 6;
        var n_page: usize = 0;
        var line: u32 = first_line;
        const x0 = c.leftX(1);
        const right = x0 + c.measure();
        if (pages) |pg| if (pg.len > 0) {
            _ = try c.doc.text(pg[0], c.f.sans_bold, c.st.h1_size, x0, c.gridY(3.4), c.st.toc_title, c.st.text, true);
        };
        var any = false;
        for (c.units.items, 0..) |*u, ui| {
            // A part is level 0: above the chapters, always in the contents.
            const level: u8 = switch (u.kind) {
                .part => 0,
                .opener => 1,
                .heading => u.block.level,
                else => continue,
            };
            if (level > c.st.toc) continue;
            const need: u32 = if (level <= 1 and any) 2 else 1;
            any = true;
            if (line + need > c.st.lines) {
                n_page += 1;
                line = 0;
            } else line += need - 1;
            if (pages) |pg| {
                const p = pg[n_page];
                const y = c.gridY(@floatFromInt(line));
                const font = if (level <= 1) c.f.sans_bold else c.f.serif;
                const size = if (level == 0) c.st.size * 1.1 else if (level == 1) c.st.size else c.st.size * 0.95;
                const indent: f32 = @as(f32, @floatFromInt(level -| 1)) * 18;
                const label = if (level == 0)
                    try std.fmt.allocPrint(c.a, "Part {s}  {s}", .{ try roman(c.a, u.part_no), u.title })
                else if (level == 1 and u.chapter > 0)
                    try std.fmt.allocPrint(c.a, "{d}  {s}", .{ u.chapter, u.title })
                else if (u.block.number.len > 0)
                    try std.fmt.allocPrint(c.a, "{s}  {s}", .{ u.block.number, u.title })
                else
                    u.title;
                const folio = try c.folioText(u.folio, u.chapter);
                const fw = try c.textWidth(font, size, folio);
                // A long entry ends with an ellipsis before the folio.
                var text = label;
                const room = right - fw - 12 - (x0 + indent);
                if (try c.textWidth(font, size, text) > room) {
                    var end = text.len;
                    while (end > 0) {
                        end -= 1;
                        while (end > 0 and (text[end] & 0xC0) == 0x80) end -= 1;
                        const t = try std.fmt.allocPrint(c.a, "{s}\u{2026}", .{std.mem.trimEnd(u8, label[0..end], " ")});
                        if (try c.textWidth(font, size, t) <= room) {
                            text = t;
                            break;
                        }
                    }
                }
                _ = try c.doc.text(p, font, size, x0 + indent, y, text, c.st.text, true);
                _ = try c.doc.text(p, font, size, right - fw, y, folio, c.st.text, true);
                const dest = try std.fmt.allocPrint(c.a, "toc.{d}", .{ui});
                try c.doc.addDest(dest, u.page, x0, u.dest_y);
                try c.doc.link(p, .{ x0 + indent, y - c.bodyDesc(), right, y + c.bodyAsc() }, null, dest);
            }
            line += 1;
        }
        return if (any) n_page + 1 else 0;
    }

    fn renderIndex(c: *Ctx) !void {
        if (c.index.items.len == 0) return;
        const Entry = struct { term: []const u8, pages: std.ArrayList(u32) };
        var map: std.StringArrayHashMapUnmanaged(std.ArrayList(u32)) = .empty;
        for (c.index.items) |m| {
            const gop = try map.getOrPut(c.a, m.term);
            if (!gop.found_existing) gop.value_ptr.* = .empty;
            if (std.mem.indexOfScalar(u32, gop.value_ptr.items, m.page) == null) try gop.value_ptr.append(c.a, m.page);
        }
        var entries: std.ArrayList(Entry) = .empty;
        var it = map.iterator();
        while (it.next()) |e| try entries.append(c.a, .{ .term = e.key_ptr.*, .pages = e.value_ptr.* });
        std.mem.sort(Entry, entries.items, {}, struct {
            fn lt(_: void, x: Entry, y: Entry) bool {
                return std.ascii.lessThanIgnoreCase(sortKey(x.term), sortKey(y.term));
            }
        }.lt);
        // Two columns on pages of their own.
        const col_gap: f32 = 18;
        const col_w = (c.measure() - col_gap) / 2;
        var page_no: u32 = c.st.first_folio + c.stats.pages;
        var p = try c.doc.addPage(c.st.page_w, c.st.page_h);
        c.cur_page = p;
        var x0 = c.leftX(page_no);
        _ = try c.doc.text(p, c.f.sans_bold, c.st.h1_size, x0, c.gridY(3.4), "Index", c.st.text, true);
        try c.doc.addOutline("Index", 1, p, c.gridY(0) + 20);
        var line: u32 = 8;
        var col: u32 = 0;
        var letter: u8 = 0;
        for (entries.items) |e| {
            const first = std.ascii.toUpper(sortKey(e.term)[0]);
            const need: u32 = if (first != letter) 2 else 1;
            if (line + need > c.st.lines) {
                col += 1;
                line = if (page_no == c.st.first_folio + c.stats.pages) 8 else 0;
                if (col == 2) {
                    col = 0;
                    line = 0;
                    page_no += 1;
                    p = try c.doc.addPage(c.st.page_w, c.st.page_h);
                    c.cur_page = p;
                    x0 = c.leftX(page_no);
                }
            }
            const cx = x0 + @as(f32, @floatFromInt(col)) * (col_w + col_gap);
            if (first != letter) {
                if (line > 0 and line != 8) line += 1;
                letter = first;
            }
            var s: std.ArrayList(u8) = .empty;
            try s.appendSlice(c.a, e.term);
            for (e.pages.items, 0..) |pgn, i| try s.print(c.a, "{s}{d}", .{ if (i == 0) ", " else ", ", pgn });
            _ = try c.doc.text(p, c.f.serif, c.st.size * 0.9, cx, c.gridY(@floatFromInt(line)), s.items, c.st.text, true);
            line += 1;
        }
        c.stats.pages += page_no - (c.st.first_folio + c.stats.pages) + 1;
    }
};

fn sortKey(t: []const u8) []const u8 {
    var i: usize = 0;
    while (i < t.len and !std.ascii.isAlphanumeric(t[i])) i += 1;
    return if (i < t.len) t[i..] else t;
}

fn isKeyword(w: []const u8) bool {
    const kw = [_][]const u8{ "proc", "set", "if", "else", "elseif", "foreach", "for", "while", "return", "puts", "package", "namespace", "expr", "incr", "list", "dict", "string", "try", "catch", "switch", "lappend", "variable", "global", "upvar", "error", "throw", "break", "continue", "apply", "coroutine", "yield", "oo::class", "method", "constructor" };
    for (kw) |k| if (std.mem.eql(u8, k, w)) return true;
    return false;
}

fn commentStart(s: []const u8) usize {
    var i: usize = 0;
    var q: u8 = 0;
    while (i < s.len) : (i += 1) {
        const ch = s[i];
        if (q != 0) {
            if (ch == q) q = 0;
            continue;
        }
        if (ch == '\'' or ch == '"') q = ch;
        if (ch == '#' and (i == 0 or s[i - 1] == ' ')) {
            // Keep the spaces before the comment with the command.
            return i;
        }
    }
    return s.len;
}

fn asideLabel(kind: []const u8) []const u8 {
    if (std.mem.eql(u8, kind, "NOTE")) return "Note:";
    if (std.mem.eql(u8, kind, "HINT")) return "Hint:";
    if (std.mem.eql(u8, kind, "WARNING")) return "Warning:";
    if (std.mem.eql(u8, kind, "MISSING")) return "Not yet in ztcl:";
    return "";
}

/// `n` in roman numerals in capitals, as on a part page.
fn roman(a: Allocator, n: u32) ![]u8 {
    const vals = [_]u32{ 1000, 900, 500, 400, 100, 90, 50, 40, 10, 9, 5, 4, 1 };
    const syms = [_][]const u8{ "M", "CM", "D", "CD", "C", "XC", "L", "XL", "X", "IX", "V", "IV", "I" };
    var out: std.ArrayList(u8) = .empty;
    var rest = n;
    for (vals, syms) |v, sym| {
        while (rest >= v) : (rest -= v) try out.appendSlice(a, sym);
    }
    return out.toOwnedSlice(a);
}

fn upper(a: Allocator, s: []const u8) ![]u8 {
    const out = try a.dupe(u8, s);
    for (out) |*ch| ch.* = std.ascii.toUpper(ch.*);
    return out;
}

fn plainText(a: Allocator, spans: []const md.Span) ![]const u8 {
    var s: std.ArrayList(u8) = .empty;
    for (spans) |sp| if (sp.kind == .text) try s.appendSlice(a, sp.text);
    return s.toOwnedSlice(a);
}

/// Compares the output of a run with the expected text, line by line,
/// with the trailing spaces of each line and the last newlines removed.
/// With `glob`, `*` in an expected line matches any text.
fn sameOutput(got: []const u8, want: []const u8, glob: bool) bool {
    var g = std.mem.splitScalar(u8, std.mem.trimEnd(u8, got, "\n"), '\n');
    var w = std.mem.splitScalar(u8, std.mem.trimEnd(u8, want, "\n"), '\n');
    while (true) {
        const a = g.next();
        const b = w.next();
        if (a == null and b == null) return true;
        if (a == null or b == null) return false;
        const x = std.mem.trimEnd(u8, a.?, " \t\r");
        const y = std.mem.trimEnd(u8, b.?, " \t\r");
        if (glob) {
            if (!globMatch(y, x)) return false;
        } else if (!std.mem.eql(u8, x, y)) return false;
    }
}

fn globMatch(p: []const u8, s: []const u8) bool {
    if (p.len == 0) return s.len == 0;
    if (p[0] == '*') {
        var i: usize = 0;
        while (i <= s.len) : (i += 1) if (globMatch(p[1..], s[i..])) return true;
        return false;
    }
    return s.len > 0 and s[0] == p[0] and globMatch(p[1..], s[1..]);
}

/// Runs the code blocks with the flag `run` and compares the output.
fn checkBlocks(c: *Ctx, runner: Runner, ch: Chapter, blocks: []const md.Block) !void {
    for (blocks, 0..) |*b, i| {
        if (b.kind == .aside or b.kind == .item) try checkBlocks(c, runner, ch, b.children);
        if (b.kind != .code or !b.run) continue;
        if (std.mem.eql(u8, b.lang, "sh")) {
            // Each `$ ` line is a command; the lines after it are its output.
            var cmds: std.ArrayList([]const u8) = .empty;
            var outs: std.ArrayList(std.ArrayList(u8)) = .empty;
            var it = std.mem.splitScalar(u8, b.text, '\n');
            while (it.next()) |l| {
                if (std.mem.startsWith(u8, l, "$ ")) {
                    try cmds.append(c.a, l[2..]);
                    try outs.append(c.a, .empty);
                } else if (outs.items.len > 0) {
                    const o = &outs.items[outs.items.len - 1];
                    try o.appendSlice(c.a, l);
                    try o.append(c.a, '\n');
                }
            }
            for (cmds.items, outs.items) |cmd, want| {
                c.stats.checked += 1;
                const got = runner.run(runner.ctx, c.a, "sh", cmd) catch |e| {
                    c.msg("{s}:{d}: the command `{s}` failed: {s}", .{ ch.name, b.line, cmd, @errorName(e) });
                    continue;
                };
                if (!sameOutput(got, want.items, b.glob)) c.msg("{s}:{d}: the output of `{s}` differs.\n--- expected\n{s}--- got\n{s}", .{ ch.name, b.line, cmd, want.items, got });
            }
        } else {
            c.stats.checked += 1;
            const got = runner.run(runner.ctx, c.a, b.lang, b.text) catch |e| {
                c.msg("{s}:{d}: the {s} block failed: {s}", .{ ch.name, b.line, b.lang, @errorName(e) });
                continue;
            };
            const want: []const u8 = if (i + 1 < blocks.len and blocks[i + 1].kind == .code and blocks[i + 1].output) blocks[i + 1].text else "";
            const glob = b.glob or (i + 1 < blocks.len and blocks[i + 1].glob);
            if (!sameOutput(got, want, glob)) c.msg("{s}:{d}: the output of the {s} block differs.\n--- expected\n{s}\n--- got\n{s}", .{ ch.name, b.line, b.lang, want, got });
        }
    }
}

/// The anchor of a heading as GitHub makes it: the text in lower case,
/// each space a `-`, and no punctuation but `-` and `_`.
fn slugOf(a: Allocator, title: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (title) |ch| {
        if (std.ascii.isAlphanumeric(ch) or ch == '-' or ch == '_' or ch >= 0x80) {
            try out.append(a, std.ascii.toLower(ch));
        } else if (ch == ' ') try out.append(a, '-');
    }
    return out.toOwnedSlice(a);
}

/// `path` relative to the folder `dir`, with each `.` and `..` resolved.
fn normPath(a: Allocator, dir: []const u8, path: []const u8) ![]const u8 {
    var parts: std.ArrayList([]const u8) = .empty;
    if (path.len == 0 or path[0] != '/') {
        var it = std.mem.tokenizeScalar(u8, dir, '/');
        while (it.next()) |x| try parts.append(a, x);
    }
    var it = std.mem.tokenizeScalar(u8, path, '/');
    while (it.next()) |x| {
        if (std.mem.eql(u8, x, ".")) continue;
        if (std.mem.eql(u8, x, "..")) {
            if (parts.items.len > 0) _ = parts.pop();
            continue;
        }
        try parts.append(a, x);
    }
    const j = try std.mem.join(a, "/", parts.items);
    return if (path.len > 0 and path[path.len - 1] == '/') try std.fmt.allocPrint(a, "{s}/", .{j}) else j;
}

/// Numbers the headings and records the targets of the cross references.
fn collect(c: *Ctx, ch: Chapter, blocks: []md.Block, sec: *u32, fig: *u32) !void {
    for (blocks) |*b| {
        switch (b.kind) {
            .heading => {
                const title = try plainText(c.a, b.spans);
                var text: []const u8 = title;
                if (b.level == 1) {
                    if (ch.number > 0) text = try std.fmt.allocPrint(c.a, "{s} {d}", .{ c.st.chapter_word, ch.number });
                    if (b.id.len == 0) b.id = try std.fmt.allocPrint(c.a, "chapter-{d}", .{ch.number});
                } else if (b.level == 2) {
                    sec.* += 1;
                    if (ch.number > 0) {
                        b.number = try std.fmt.allocPrint(c.a, "{d}.{d}", .{ ch.number, sec.* });
                        text = try std.fmt.allocPrint(c.a, "Section {s}", .{b.number});
                    }
                } else text = try std.fmt.allocPrint(c.a, "\u{201c}{s}\u{201d}", .{title});
                const given = b.id.len > 0;
                if (b.id.len == 0) b.id = try std.fmt.allocPrint(c.a, "h-{d}-{d}", .{ ch.number, b.line });
                try c.targets.put(c.a, b.id, .{ .text = text, .dest = b.id });
                if (b.level == 1 and !c.files.contains(ch.name)) try c.files.put(c.a, ch.name, b.id);
                // Two forms of the anchor: the one of GitHub, and the one of
                // the HTML of ztcl::markdown, which a site of the same files
                // has ("one-two" for "One & Two", where GitHub has "one--two").
                for ([_][]const u8{ try slugOf(c.a, title), try mdhtml.slug(c.a, title) }) |sl| {
                    const slug_key = try std.fmt.allocPrint(c.a, "{s}#{s}", .{ ch.name, sl });
                    if (!c.files.contains(slug_key)) try c.files.put(c.a, slug_key, b.id);
                }
                if (given) try c.files.put(c.a, try std.fmt.allocPrint(c.a, "{s}#{s}", .{ ch.name, b.id }), b.id);
            },
            .figure => {
                fig.* += 1;
                if (b.id.len > 0) try c.targets.put(c.a, b.id, .{ .text = try std.fmt.allocPrint(c.a, "Figure {d}.{d}", .{ ch.number, fig.* }), .dest = b.id });
            },
            .aside, .item => try collect(c, ch, b.children, sec, fig),
            else => {},
        }
    }
}

/// Lays out `chapters` into new pages of `doc`. Messages (failed runs,
/// unknown references, wide code) go in `msgs`; the caller decides if
/// they are errors. `arena` holds the work data.
pub fn typeset(gpa: Allocator, arena: Allocator, doc: *pdf.Doc, fonts: Fonts, style: Style, hy: *const hyph.Hyphenator, chapters: []const Chapter, runner: ?Runner, msgs: *std.ArrayList(u8), max_steps: usize) !Stats {
    if (!hasBookLinks(chapters)) return typesetPass(gpa, arena, doc, fonts, style, hy, chapters, runner, msgs, max_steps, null, null);
    // A link to a heading of the book shows its page, so a first pass on
    // a scratch document finds the folio of each heading. The text "(page
    // 100)" holds the place of each page in it.
    var scratch = pdf.Doc.init(gpa);
    defer scratch.deinit();
    scratch.compress = false;
    for (doc.fonts.items) |f| _ = try scratch.addFont(f.data);
    var first_arena = std.heap.ArenaAllocator.init(gpa);
    defer first_arena.deinit();
    var first_msgs: std.ArrayList(u8) = .empty;
    defer first_msgs.deinit(gpa);
    var folios: std.StringHashMapUnmanaged(u32) = .empty;
    _ = try typesetPass(gpa, first_arena.allocator(), &scratch, fonts, style, hy, chapters, null, &first_msgs, max_steps, null, &folios);
    var kept: std.StringHashMapUnmanaged(u32) = .empty;
    var it = folios.iterator();
    while (it.next()) |e| try kept.put(arena, try arena.dupe(u8, e.key_ptr.*), e.value_ptr.*);
    return typesetPass(gpa, arena, doc, fonts, style, hy, chapters, runner, msgs, max_steps, &kept, null);
}

/// True if a chapter has a link that is not outside the book: a link to
/// a heading or to a file, which then shows its page.
fn hasBookLinks(chapters: []const Chapter) bool {
    for (chapters) |ch| {
        if (ch.part) continue;
        var at: usize = 0;
        while (std.mem.indexOfPos(u8, ch.source, at, "](")) |k| {
            at = k + 2;
            if (k > 0 and ch.source[k - 1] == '[') continue;
            const end = std.mem.indexOfScalarPos(u8, ch.source, at, ')') orelse continue;
            const url = ch.source[at..end];
            if (url.len > 0 and !Ctx.isOutside(url) and std.mem.indexOfAny(u8, url, " \n") == null) return true;
        }
    }
    return false;
}

fn typesetPass(gpa: Allocator, arena: Allocator, doc: *pdf.Doc, fonts: Fonts, style: Style, hy: *const hyph.Hyphenator, chapters: []const Chapter, runner: ?Runner, msgs: *std.ArrayList(u8), max_steps: usize, folios_in: ?*const std.StringHashMapUnmanaged(u32), folios_out: ?*std.StringHashMapUnmanaged(u32)) !Stats {
    var c: Ctx = .{ .gpa = gpa, .a = arena, .doc = doc, .f = fonts, .st = style, .hy = hy, .msgs = msgs, .max_steps = max_steps, .folios_in = folios_in };
    defer if (folios_out) |fo| {
        fo.* = c.folios_out;
    };
    defer {
        c.paras.deinit(gpa);
        c.lines.deinit(gpa);
        c.units.deinit(gpa);
        c.items.deinit(gpa);
    }
    const parsed = try arena.alloc([]md.Block, chapters.len);
    for (chapters, 0..) |ch, i| {
        if (ch.part) {
            parsed[i] = &.{};
            c.outline_shift = 1;
            continue;
        }
        parsed[i] = try md.parse(arena, ch.source);
        var sec: u32 = 0;
        var fig: u32 = 0;
        try collect(&c, ch, parsed[i], &sec, &fig);
        if (runner) |r| try checkBlocks(&c, r, ch, parsed[i]);
    }
    const m = c.measure();
    var part_no: u32 = 0;
    for (chapters, 0..) |ch, i| {
        if (ch.part) {
            part_no += 1;
            try c.addPart(ch.source, part_no, m);
            continue;
        }
        const start_units = c.units.items.len;
        c.cur_images = ch.images;
        c.cur_name = ch.name;
        c.cur_figure = 0;
        c.cur_table = 0;
        try c.addBlocks(parsed[i], ch.number, 0, m);
        for (c.units.items[start_units..]) |*u| {
            if (u.kind == .heading or u.kind == .opener) u.title = try plainText(arena, u.block.spans);
        }
    }
    const pages = try c.paginate();
    // The pages of the contents come first, so they are added before the
    // pages of the text, and filled after them, when the folios are known.
    const front_pages = try c.renderFront();
    const toc_pages = try arena.alloc(u32, try c.renderToc(null));
    for (toc_pages, 0..) |*tp, i| {
        tp.* = try c.doc.addPage(c.st.page_w, c.st.page_h);
        if (i == 0 and front_pages == 0) try c.doc.setLabel(tp.*, "roman:1");
    }
    // The text starts on a right-hand page.
    var lead: u32 = front_pages + @as(u32, @intCast(toc_pages.len));
    if (c.st.recto and lead % 2 == 1) {
        _ = try c.doc.addPage(c.st.page_w, c.st.page_h);
        lead += 1;
    }
    try c.renderPages(pages);
    try c.renderIndex();
    _ = try c.renderToc(toc_pages);
    c.stats.pages += lead;
    return c.stats;
}
