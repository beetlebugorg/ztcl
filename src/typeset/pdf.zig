//! A PDF writer, from ISO 32000-2 (PDF 2.0). The output is a PDF 1.7
//! file, which each PDF 2.0 reader opens too.
//!
//! A document has pages, fonts, images, links, named destinations, an
//! outline, and the document information. Each page has a content
//! stream of PDF operators that the calls append. At `write`, each
//! part becomes objects of a document of the reader with no file
//! (`Document.empty`), and the writer of the reader (`src/pdf/write.zig`)
//! writes it in full: the numbers, Flate for each stream of more than 64
//! bytes, the encryption, the cross-reference table, and the trailer.
//!
//! A font is a TrueType or OpenType font as a Type 0 font with the
//! encoding Identity-H: the codes of the text are glyph numbers
//! ("Composite fonts"). TrueType outlines go in as `FontFile2` of a
//! CIDFontType2, and CFF outlines as `FontFile3` of a CIDFontType0. The writer embeds a subset of each font (`subset.zig`), the
//! widths of the glyphs in use, and a ToUnicode map, so a reader
//! can copy and search the text. The subset tag is six letters from a
//! hash of the glyphs in use.
//!
//! An image is a PNG file (8 bits for each sample, no interlace) or a
//! JPEG file. The samples of a PNG go in as the Flate data of the file
//! with the PNG predictors, and an alpha channel goes in as a soft mask.
//! A JPEG goes in with no change, with the filter DCTDecode.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Font = @import("font.zig").Font;
const Glyph = @import("font.zig").Glyph;
const subset = @import("subset.zig");
pub const vary = @import("vary.zig");
const rd = @import("pdf");
const crypt = rd.crypt;

const Allocator = std.mem.Allocator;

pub const Error = error{ OutOfMemory, BadFont, Unsupported, BadAxis, BadImage, BadDest, BadPage, NoSave, NoGroup, OpenGroup, TooMuchWork, NotPdfa };

pub const Rgb = [3]f32;

const FontRec = struct {
    data: []u8,
    font: Font,
    used: []bool,
    /// The text of each glyph in use, for the ToUnicode map.
    text: std.AutoHashMapUnmanaged(u16, []u8) = .empty,
    /// The glyph that the last write found for PDF/A.
    broken: ?subset.Broken = null,
};

const Image = struct {
    width: u32,
    height: u32,
    /// The color space name: DeviceGray, DeviceRGB, or DeviceCMYK.
    space: []const u8,
    /// For a palette image: the palette bytes (RGB).
    palette: []u8 = &.{},
    bits: u8 = 8,
    filter: enum { flate, dct },
    /// The Flate data with the PNG predictor of `colors` samples, the
    /// already-compressed data, or the JPEG data.
    data: []u8,
    predictor: bool,
    colors: u8,
    alpha: ?[]u8 = null,
    /// The object of the image in a document of the reader, once it is
    /// there (`toDocument`, `flushInto`).
    ref: ?rd.Ref = null,

    fn free(im: Image, gpa: Allocator) void {
        gpa.free(im.data);
        gpa.free(im.palette);
        if (im.alpha) |a| gpa.free(a);
    }
};

const Link = struct {
    rect: [4]f32,
    uri: ?[]u8,
    dest: ?[]u8,
};

const Page = struct {
    width: f32,
    height: f32,
    content: std.ArrayList(u8) = .empty,
    links: std.ArrayList(Link) = .empty,
    fonts_used: std.ArrayList(u32) = .empty,
    images_used: std.ArrayList(u32) = .empty,
    gstates_used: std.ArrayList(u32) = .empty,
    shadings_used: std.ArrayList(u32) = .empty,
    frames: std.ArrayList(Frame) = .empty,
    /// The number of `save` with no `restore` yet. The content of the
    /// page ends with a `Q` for each.
    depth: u32 = 0,
    label: ?[]u8 = null,
    /// The object of the page in a document of the reader, for a layer
    /// that draws on a file of `open`; null for a new page of `create`.
    ref: ?rd.Ref = null,
};

const Dest = struct { page: u32, x: f32, y: f32 };

pub const Cap = enum { butt, round, square };
pub const Join = enum { miter, round, bevel };

/// The blend modes of PDF (ISO 32000-1, section 11.3.5), by name.
pub const blend_modes = [_][]const u8{ "Normal", "Multiply", "Screen", "Overlay", "Darken", "Lighten", "ColorDodge", "ColorBurn", "HardLight", "SoftLight", "Difference", "Exclusion", "Hue", "Saturation", "Color", "Luminosity" };

/// How `path` paints. A null field keeps the value of the state around
/// the path.
pub const PathStyle = struct {
    fill: ?Rgb = null,
    stroke: ?Rgb = null,
    width: ?f32 = null,
    cap: ?Cap = null,
    join: ?Join = null,
    miter: ?f32 = null,
    dash: ?[]const f32 = null,
    dash_phase: f32 = 0,
    evenodd: bool = false,
    fill_opacity: ?f32 = null,
    stroke_opacity: ?f32 = null,
    /// An index in `blend_modes`.
    blend: ?u8 = null,
    /// A shading of `addShading` that fills the path in place of `fill`.
    paint: ?u32 = null,
};

/// A color stop of a shading: an offset from 0 to 1 along it.
pub const Stop = struct { offset: f32, color: Rgb };

/// An axial (linear) or a radial shading. `coords` is x0 y0 x1 y1, or
/// x0 y0 r0 x1 y1 r1.
const Shading = struct { radial: bool, coords: [6]f32, stops: []Stop, extend: [2]bool };

/// A form XObject of page `page`: the drawing of a group or of a soft
/// mask.
const Form = struct { page: u32, content: []u8 };

/// A group or a mask that has a begin and no end yet: the content of the
/// page around it, and how it paints at its end.
const Frame = struct {
    mask: bool,
    saved: std.ArrayList(u8),
    depth: u32,
    opacity: ?f32,
    blend: ?u8,
    alpha: bool,
};

/// The entries of an ExtGState dictionary: `ca`, `CA`, and `BM`.
const GState = struct {
    fill: ?f32 = null,
    stroke: ?f32 = null,
    blend: ?u8 = null,
    /// A form of `forms` as a soft mask: of its alpha, or of its
    /// luminosity.
    smask: ?u32 = null,
    alpha: bool = false,
};

const OutlineItem = struct { title: []u8, level: u8, dest: Dest };

pub const Doc = struct {
    gpa: Allocator,
    pages: std.ArrayList(Page) = .empty,
    fonts: std.ArrayList(*FontRec) = .empty,
    images: std.ArrayList(Image) = .empty,
    gstates: std.ArrayList(GState) = .empty,
    shadings: std.ArrayList(Shading) = .empty,
    forms: std.ArrayList(Form) = .empty,
    dests: std.StringHashMapUnmanaged(Dest) = .empty,
    outline: std.ArrayList(OutlineItem) = .empty,
    info: [4]?[]u8 = .{ null, null, null, null },
    /// Compress the streams. Off gives readable files for the tests.
    compress: bool = true,
    /// The compute units of the interpreter of the document, or null for
    /// no limit. The work on a CFF font takes its units from here while it
    /// runs, and gives `error.TooMuchWork` with none left.
    units: ?*u64 = null,
    /// Write PDF/A-2b. `write` gives `error.NotPdfa` for a document that
    /// breaks a rule of it, with the rule in `broken`.
    pdfa: bool = false,
    broken: []u8 = &.{},
    /// The prefix of the names of fonts and images in the content. A
    /// layer on a file of `open` has a new one after each flush, such as
    /// `Ztcl1R`, so that its names are not the names of the page, and a
    /// new subset of a font does not take the name of an older one.
    prefix: []const u8 = "",
    prefix_buf: [24]u8 = undefined,
    flushes: u32 = 0,

    const producer = "ztcl::pdf";
    pub const info_keys = [_][]const u8{ "Title", "Author", "Subject", "Keywords" };

    pub fn init(gpa: Allocator) Doc {
        return .{ .gpa = gpa };
    }

    fn freePage(d: *Doc, p: *Page) void {
        const gpa = d.gpa;
        p.content.deinit(gpa);
        freeLinks(gpa, p);
        p.links.deinit(gpa);
        p.fonts_used.deinit(gpa);
        p.images_used.deinit(gpa);
        p.gstates_used.deinit(gpa);
        p.shadings_used.deinit(gpa);
        for (p.frames.items) |*f| f.saved.deinit(gpa);
        p.frames.deinit(gpa);
        if (p.label) |l| gpa.free(l);
    }

    fn freeForms(d: *Doc) void {
        for (d.forms.items) |f| d.gpa.free(f.content);
        d.forms.clearRetainingCapacity();
    }

    fn freeLinks(gpa: Allocator, p: *Page) void {
        for (p.links.items) |l| {
            if (l.uri) |u| gpa.free(u);
            if (l.dest) |x| gpa.free(x);
        }
    }

    /// Makes the document a layer on a file of `open`, or gives the
    /// layer the names of its next flush.
    pub fn nextLayerNames(d: *Doc) void {
        d.flushes += 1;
        d.prefix = std.fmt.bufPrint(&d.prefix_buf, "Ztcl{d}R", .{d.flushes}) catch unreachable;
    }

    pub fn deinit(d: *Doc) void {
        d.gstates.deinit(d.gpa);
        for (d.shadings.items) |x| d.gpa.free(x.stops);
        d.shadings.deinit(d.gpa);
        d.freeForms();
        d.forms.deinit(d.gpa);
        const gpa = d.gpa;
        gpa.free(d.broken);
        for (d.pages.items) |*p| d.freePage(p);
        d.pages.deinit(gpa);
        for (d.fonts.items) |f| {
            gpa.free(f.data);
            gpa.free(f.used);
            var it = f.text.valueIterator();
            while (it.next()) |v| gpa.free(v.*);
            f.text.deinit(gpa);
            gpa.destroy(f);
        }
        d.fonts.deinit(gpa);
        for (d.images.items) |im| im.free(gpa);
        d.images.deinit(gpa);
        var dit = d.dests.keyIterator();
        while (dit.next()) |k| gpa.free(k.*);
        d.dests.deinit(gpa);
        for (d.outline.items) |o| gpa.free(o.title);
        d.outline.deinit(gpa);
        for (d.info) |v| if (v) |x| gpa.free(x);
    }

    /// Adds a font from the bytes of a TrueType or OpenType file. The doc
    /// keeps a copy.
    /// A variable font gives its default instance.
    pub fn addFont(d: *Doc, bytes: []const u8) Error!u32 {
        if (vary.isVariable(bytes)) return d.addFontInstance(bytes, &.{});
        const gpa = d.gpa;
        const rec = try gpa.create(FontRec);
        errdefer gpa.destroy(rec);
        const data = try gpa.dupe(u8, bytes);
        errdefer gpa.free(data);
        const ft = try Font.init(data);
        if (ft.face.isCff()) {
            // `init` of the face reads only the header of the CFF program.
            var arena: std.heap.ArenaAllocator = .init(gpa);
            defer arena.deinit();
            var work: rd.cff.Work = .{ .units = d.units };
            _ = rd.cff.Font.initPaid(arena.allocator(), ft.face.cff, &work) catch |e|
                return if (work.stopped == .units) error.TooMuchWork else e;
        }
        const used = try gpa.alloc(bool, ft.face.glyph_count);
        errdefer gpa.free(used);
        @memset(used, false);
        rec.* = .{ .data = data, .font = ft, .used = used };
        try d.fonts.append(gpa, rec);
        return @intCast(d.fonts.items.len - 1);
    }

    /// Adds the instance of a variable TrueType font at the values of
    /// `axes` (`vary.zig`). An axis that `axes` leaves out keeps its
    /// default. A font with no variations takes no axes.
    pub fn addFontInstance(d: *Doc, bytes: []const u8, axes: []const vary.Axis) Error!u32 {
        const data = vary.instance(d.gpa, bytes, axes) catch |e| return switch (e) {
            error.BadAxis => error.BadAxis,
            error.BadFont => error.BadFont,
            error.Unsupported => error.Unsupported,
            error.OutOfMemory => error.OutOfMemory,
        };
        defer d.gpa.free(data);
        return d.addFont(data);
    }

    pub fn font(d: *Doc, id: u32) *const Font {
        return &d.fonts.items[id].font;
    }

    pub fn addPage(d: *Doc, width: f32, height: f32) Error!u32 {
        try d.pages.append(d.gpa, .{ .width = width, .height = height });
        return @intCast(d.pages.items.len - 1);
    }

    fn page(d: *Doc, p: u32) Error!*Page {
        if (p >= d.pages.items.len) return error.BadPage;
        return &d.pages.items[p];
    }

    fn out(d: *Doc, p: *Page, comptime fmt: []const u8, args: anytype) Error!void {
        var buf: [256]u8 = undefined;
        const s = std.fmt.bufPrint(&buf, fmt, args) catch return error.OutOfMemory;
        try p.content.appendSlice(d.gpa, s);
    }

    fn useFont(d: *Doc, p: *Page, f: u32) Error!void {
        if (std.mem.indexOfScalar(u32, p.fonts_used.items, f) == null) try p.fonts_used.append(d.gpa, f);
    }

    /// Records the text of the glyphs of a shaped run, for the subset and
    /// the ToUnicode map.
    fn markGlyphs(d: *Doc, f: u32, glyphs: []const Glyph, src: []const u8) Error!void {
        const rec = d.fonts.items[f];
        for (glyphs) |g| {
            if (g.id < rec.used.len) rec.used[g.id] = true;
            const gop = try rec.text.getOrPut(d.gpa, g.id);
            if (!gop.found_existing) {
                const t = if (g.end <= src.len and g.start <= g.end) src[g.start..g.end] else "";
                gop.value_ptr.* = d.gpa.dupe(u8, t) catch |e| {
                    _ = rec.text.remove(g.id);
                    return e;
                };
            }
        }
    }

    /// Shows a shaped run of glyphs at (x, y), the left end of the
    /// baseline, in points from the lower-left corner. `text` is the input
    /// of the shaper. The extra space after each space glyph is `word`.
    pub fn glyphRun(d: *Doc, pg: u32, f: u32, size: f32, x: f32, y: f32, glyphs: []const Glyph, src: []const u8, color: Rgb) Error!void {
        return d.glyphRunScaled(pg, f, size, x, y, glyphs, src, color, 1);
    }

    /// Shows glyphs with a horizontal scale (the operator Tz): `hscale`
    /// 1.02 sets them 2% wider, for font expansion.
    pub fn glyphRunScaled(d: *Doc, pg: u32, f: u32, size: f32, x: f32, y: f32, glyphs: []const Glyph, src: []const u8, color: Rgb, hscale: f32) Error!void {
        if (glyphs.len == 0) return;
        const scaled = @abs(hscale - 1) > 0.0005;
        const p = try d.page(pg);
        try d.useFont(p, f);
        try d.markGlyphs(f, glyphs, src);
        const ft = &d.fonts.items[f].font;
        const upem = ft.unitsPerEm();
        try d.out(p, "BT\n{d:.3} {d:.3} {d:.3} rg\n/{s}F{d} {d:.2} Tf\n{d:.3} {d:.3} Td\n", .{ color[0], color[1], color[2], d.prefix, f, size, x, y });
        if (scaled) try d.out(p, "{d:.2} Tz\n", .{hscale * 100});
        try p.content.appendSlice(d.gpa, "[<");
        for (glyphs, 0..) |g, i| {
            try d.out(p, "{x:0>4}", .{g.id});
            const natural: i32 = ft.face.advance(g.id);
            if (g.advance != natural and i + 1 < glyphs.len) {
                // TJ moves left by n/1000 of the size for a positive n.
                const adj = -@as(f32, @floatFromInt(g.advance - natural)) * 1000.0 / upem;
                try d.out(p, "> {d:.1} <", .{adj});
            }
        }
        try p.content.appendSlice(d.gpa, ">] TJ\n");
        // Tz is part of the graphics state, so it goes back to 100.
        if (scaled) try p.content.appendSlice(d.gpa, "100 Tz\n");
        try p.content.appendSlice(d.gpa, "ET\n");
    }

    /// Shapes and shows `text` with the kerning and ligatures of the font.
    /// Returns the width in points.
    pub fn text(d: *Doc, pg: u32, f: u32, size: f32, x: f32, y: f32, s: []const u8, color: Rgb, ligatures: bool) Error!f32 {
        const glyphs = try d.fonts.items[f].font.shape(d.gpa, s, ligatures);
        defer d.gpa.free(glyphs);
        try d.glyphRun(pg, f, size, x, y, glyphs, s, color);
        var w: i64 = 0;
        for (glyphs) |g| w += g.advance;
        return @as(f32, @floatFromInt(w)) * size / d.fonts.items[f].font.unitsPerEm();
    }

    /// The width of `s` in font `f` at `size`, with no ligatures.
    pub fn measure(d: *Doc, f: u32, size: f32, s: []const u8) Error!f32 {
        const glyphs = try d.fonts.items[f].font.shape(d.gpa, s, false);
        defer d.gpa.free(glyphs);
        var w: i64 = 0;
        for (glyphs) |g| w += g.advance;
        return @as(f32, @floatFromInt(w)) * size / d.fonts.items[f].font.unitsPerEm();
    }

    /// Appends raw content operators to page `pg`: a path, a transform,
    /// or a state save. The caller keeps the operators balanced.
    pub fn raw(d: *Doc, pg: u32, s: []const u8) Error!void {
        const p = try d.page(pg);
        try p.content.appendSlice(d.gpa, s);
    }

    pub fn rect(d: *Doc, pg: u32, x: f32, y: f32, w: f32, h: f32, fill: Rgb) Error!void {
        const p = try d.page(pg);
        try d.out(p, "{d:.3} {d:.3} {d:.3} rg\n{d:.3} {d:.3} {d:.3} {d:.3} re f\n", .{ fill[0], fill[1], fill[2], x, y, w, h });
    }

    pub fn line(d: *Doc, pg: u32, x0: f32, y0: f32, x1: f32, y1: f32, width: f32, color: Rgb) Error!void {
        const p = try d.page(pg);
        try d.out(p, "{d:.3} {d:.3} {d:.3} RG\n{d:.3} w\n{d:.3} {d:.3} m {d:.3} {d:.3} l S\n", .{ color[0], color[1], color[2], width, x0, y0, x1, y1 });
    }

    /// Paints the path operators `ops` (of `pathdata.toPdf`) on page
    /// `pg`, in a state of its own between `q` and `Q`. A path with no
    /// fill and no stroke fills in black.
    pub fn path(d: *Doc, pg: u32, ops: []const u8, st: PathStyle) Error!void {
        const p = try d.page(pg);
        if (st.paint) |sh| {
            // The shading fills the inside of the path as a clip.
            try p.content.appendSlice(d.gpa, "q\n");
            try d.pathState(p, st);
            try p.content.appendSlice(d.gpa, ops);
            try d.out(p, "{s} n\n/{s}Sh{d} sh\nQ\n", .{ if (st.evenodd) "W*" else "W", d.prefix, sh });
            if (std.mem.indexOfScalar(u32, p.shadings_used.items, sh) == null) try p.shadings_used.append(d.gpa, sh);
            if (st.stroke == null) return;
            var rest = st;
            rest.paint = null;
            rest.fill = null;
            return d.path(pg, ops, rest);
        }
        try p.content.appendSlice(d.gpa, "q\n");
        try d.pathState(p, st);
        const fill: ?Rgb = st.fill orelse if (st.stroke == null) .{ 0, 0, 0 } else null;
        if (fill) |c| try d.out(p, "{d:.3} {d:.3} {d:.3} rg\n", .{ c[0], c[1], c[2] });
        if (st.stroke) |c| try d.out(p, "{d:.3} {d:.3} {d:.3} RG\n", .{ c[0], c[1], c[2] });
        if (st.width) |x| try d.out(p, "{d:.3} w\n", .{x});
        if (st.cap) |c| try d.out(p, "{d} J\n", .{@backingInt(c)});
        if (st.join) |j| try d.out(p, "{d} j\n", .{@backingInt(j)});
        if (st.miter) |m| try d.out(p, "{d:.3} M\n", .{m});
        if (st.dash) |ds| {
            try p.content.append(d.gpa, '[');
            for (ds, 0..) |x, i| try d.out(p, "{s}{d:.3}", .{ if (i > 0) " " else "", x });
            try d.out(p, "] {d:.3} d\n", .{st.dash_phase});
        }
        try p.content.appendSlice(d.gpa, ops);
        const op = if (fill != null and st.stroke != null)
            (if (st.evenodd) "B*" else "B")
        else if (fill != null)
            (if (st.evenodd) "f*" else "f")
        else
            "S";
        try d.out(p, "{s}\nQ\n", .{op});
    }

    fn pathState(d: *Doc, p: *Page, st: PathStyle) Error!void {
        if (st.fill_opacity != null or st.stroke_opacity != null or st.blend != null) {
            const g = try d.gstate(p, .{ .fill = st.fill_opacity, .stroke = st.stroke_opacity, .blend = st.blend });
            try d.out(p, "/{s}GS{d} gs\n", .{ d.prefix, g });
        }
    }

    /// A shading for `PathStyle.paint`: the colors of `stops` between
    /// two points (`radial` false) or two circles. The stops go in the
    /// order of their offsets, and the colors before the first and after
    /// the last are their own colors. `extend` paints on past each end.
    pub fn addShading(d: *Doc, radial: bool, coords: [6]f32, stops: []const Stop, extend: [2]bool) Error!u32 {
        const s = try d.gpa.dupe(Stop, stops);
        errdefer d.gpa.free(s);
        try d.shadings.append(d.gpa, .{ .radial = radial, .coords = coords, .stops = s, .extend = extend });
        return @intCast(d.shadings.items.len - 1);
    }

    /// Starts a group (`mask` false) or a soft mask on page `pg`: the
    /// drawing up to `end` goes in a form of its own. A group paints at
    /// its end with `opacity` and `blend` over the page as one picture.
    /// A mask at its end becomes the soft mask of the state of the page,
    /// of its luminosity, or of its alpha with `alpha`, up to the next
    /// `restore`.
    pub fn begin(d: *Doc, pg: u32, mask: bool, opacity: ?f32, blend: ?u8, alpha: bool) Error!void {
        const p = try d.page(pg);
        try p.frames.append(d.gpa, .{ .mask = mask, .saved = p.content, .depth = p.depth, .opacity = opacity, .blend = blend, .alpha = alpha });
        p.content = .empty;
        p.depth = 0;
    }

    /// Ends the last `begin` of page `pg`, of the same kind.
    pub fn end(d: *Doc, pg: u32, mask: bool) Error!void {
        const p = try d.page(pg);
        if (p.frames.items.len == 0 or p.frames.items[p.frames.items.len - 1].mask != mask) return error.NoGroup;
        while (p.depth > 0) : (p.depth -= 1) try p.content.appendSlice(d.gpa, "Q\n");
        try d.forms.ensureUnusedCapacity(d.gpa, 1);
        // The last step that can fail before the group leaves the page.
        const content = try p.content.toOwnedSlice(d.gpa);
        const f = p.frames.pop().?;
        const fi: u32 = @intCast(d.forms.items.len);
        d.forms.appendAssumeCapacity(.{ .page = pg, .content = content });
        p.content = f.saved;
        p.depth = f.depth;
        if (mask) {
            const g = try d.gstate(p, .{ .smask = fi, .alpha = f.alpha });
            try d.out(p, "/{s}GS{d} gs\n", .{ d.prefix, g });
            return;
        }
        try p.content.appendSlice(d.gpa, "q\n");
        if (f.opacity != null or f.blend != null) {
            const g = try d.gstate(p, .{ .fill = f.opacity, .stroke = f.opacity, .blend = f.blend });
            try d.out(p, "/{s}GS{d} gs\n", .{ d.prefix, g });
        }
        try d.out(p, "/{s}Fm{d} Do\nQ\n", .{ d.prefix, fi });
    }

    /// Fails when a page has a group or a mask with no end.
    fn checkFrames(d: *Doc) Error!void {
        for (d.pages.items) |p| if (p.frames.items.len > 0) return error.OpenGroup;
    }

    /// Puts the shadings and the forms of page `pg` in the resources
    /// `res`, and writes the forms with those resources. `form_first` is
    /// the object of form 0.
    fn formsAndShadings(d: *Doc, w: *Writer, pg: u32, p: Page, res: rd.Dict, form_first: u32) Error!rd.Dict {
        var r = res;
        if (p.shadings_used.items.len > 0) {
            var sh = w.doc.resolve(r.get("Shading") orelse .null).dictOf() orelse rd.Dict{};
            for (p.shadings_used.items) |x| sh = try rd.doc.dictWith(w.a, sh, try std.fmt.allocPrint(w.a, "{s}Sh{d}", .{ d.prefix, x }), try shadingDict(w, d.shadings.items[x]));
            r = try rd.doc.dictWith(w.a, r, "Shading", .{ .dict = sh });
        }
        var any = false;
        for (d.forms.items) |f| any = any or f.page == pg;
        if (!any) return r;
        var xo = w.doc.resolve(r.get("XObject") orelse .null).dictOf() orelse rd.Dict{};
        for (d.forms.items, 0..) |f, i| if (f.page == pg) {
            xo = try rd.doc.dictWith(w.a, xo, try std.fmt.allocPrint(w.a, "{s}Fm{d}", .{ d.prefix, i }), ref(form_first + @as(u32, @intCast(i))));
        };
        r = try rd.doc.dictWith(w.a, r, "XObject", .{ .dict = xo });
        for (d.forms.items, 0..) |f, i| if (f.page == pg) {
            var grp: DictB = .{ .a = w.a };
            try grp.put("Type", pname("Group"));
            try grp.put("S", pname("Transparency"));
            try grp.put("CS", pname("DeviceRGB"));
            var fd: DictB = .{ .a = w.a };
            try fd.put("Type", pname("XObject"));
            try fd.put("Subtype", pname("Form"));
            try fd.put("BBox", try w.arr(&.{ .{ .int = 0 }, .{ .int = 0 }, real(p.width, 3), real(p.height, 3) }));
            try fd.put("Group", grp.obj());
            try fd.put("Resources", .{ .dict = r });
            try w.stream(form_first + @as(u32, @intCast(i)), fd.done(), try w.a.dupe(u8, f.content));
        };
        return r;
    }

    /// The number of the graphics state `g`, used on page `p`.
    fn gstate(d: *Doc, p: *Page, g: GState) Error!u32 {
        const i: u32 = for (d.gstates.items, 0..) |x, i| {
            if (std.meta.eql(x, g)) break @intCast(i);
        } else blk: {
            try d.gstates.append(d.gpa, g);
            break :blk @intCast(d.gstates.items.len - 1);
        };
        if (std.mem.indexOfScalar(u32, p.gstates_used.items, i) == null) try p.gstates_used.append(d.gpa, i);
        return i;
    }

    /// Saves the graphics state of page `pg` (`q`).
    pub fn save(d: *Doc, pg: u32) Error!void {
        const p = try d.page(pg);
        try p.content.appendSlice(d.gpa, "q\n");
        p.depth += 1;
    }

    /// Restores the state of the last `save` (`Q`).
    pub fn restore(d: *Doc, pg: u32) Error!void {
        const p = try d.page(pg);
        if (p.depth == 0) return error.NoSave;
        try p.content.appendSlice(d.gpa, "Q\n");
        p.depth -= 1;
    }

    /// Multiplies the matrix of page `pg` by `m` (`cm`): the next
    /// drawing goes through `m` first.
    pub fn transform(d: *Doc, pg: u32, m: [6]f32) Error!void {
        const p = try d.page(pg);
        try d.out(p, "{d:.5} {d:.5} {d:.5} {d:.5} {d:.3} {d:.3} cm\n", .{ m[0], m[1], m[2], m[3], m[4], m[5] });
    }

    /// Cuts the drawing of page `pg` to the inside of the path `ops`
    /// until the next `restore`, or to the end of the page.
    pub fn clip(d: *Doc, pg: u32, ops: []const u8, evenodd: bool) Error!void {
        const p = try d.page(pg);
        try p.content.appendSlice(d.gpa, ops);
        try p.content.appendSlice(d.gpa, if (evenodd) "W* n\n" else "W n\n");
    }

    pub fn link(d: *Doc, pg: u32, r: [4]f32, uri: ?[]const u8, dest: ?[]const u8) Error!void {
        const p = try d.page(pg);
        const u = if (uri) |x| try d.gpa.dupe(u8, x) else null;
        errdefer if (u) |x| d.gpa.free(x);
        const de = if (dest) |x| try d.gpa.dupe(u8, x) else null;
        errdefer if (de) |x| d.gpa.free(x);
        try p.links.append(d.gpa, .{ .rect = r, .uri = u, .dest = de });
    }

    pub fn addDest(d: *Doc, name: []const u8, pg: u32, x: f32, y: f32) Error!void {
        _ = try d.page(pg);
        const gop = try d.dests.getOrPut(d.gpa, name);
        if (!gop.found_existing) {
            gop.key_ptr.* = d.gpa.dupe(u8, name) catch |e| {
                _ = d.dests.remove(name);
                return e;
            };
        }
        gop.value_ptr.* = .{ .page = pg, .x = x, .y = y };
    }

    pub fn addOutline(d: *Doc, title: []const u8, level: u8, pg: u32, y: f32) Error!void {
        _ = try d.page(pg);
        const t = try d.gpa.dupe(u8, title);
        errdefer d.gpa.free(t);
        try d.outline.append(d.gpa, .{ .title = t, .level = @max(level, 1), .dest = .{ .page = pg, .x = 0, .y = y } });
    }

    pub fn setInfo(d: *Doc, key: usize, v: []const u8) Error!void {
        // The copy comes first: when it fails, the old value stays.
        const copy = try d.gpa.dupe(u8, v);
        if (d.info[key]) |old| d.gpa.free(old);
        d.info[key] = copy;
    }

    pub fn setLabel(d: *Doc, pg: u32, label: []const u8) Error!void {
        const p = try d.page(pg);
        const copy = try d.gpa.dupe(u8, label);
        if (p.label) |l| d.gpa.free(l);
        p.label = copy;
    }

    pub fn image(d: *Doc, pg: u32, img: u32, x: f32, y: f32, w: f32, h: f32) Error!void {
        const p = try d.page(pg);
        if (img >= d.images.items.len) return error.BadImage;
        if (std.mem.indexOfScalar(u32, p.images_used.items, img) == null) try p.images_used.append(d.gpa, img);
        try d.out(p, "q {d:.3} 0 0 {d:.3} {d:.3} {d:.3} cm /{s}Im{d} Do Q\n", .{ w, h, x, y, d.prefix, img });
    }

    pub fn imageSize(d: *Doc, img: u32) [2]u32 {
        const im = d.images.items[img];
        return .{ im.width, im.height };
    }

    /// Adds a PNG or JPEG image from its bytes.
    pub fn addImage(d: *Doc, bytes: []const u8) Error!u32 {
        const im = if (bytes.len > 8 and std.mem.eql(u8, bytes[0..8], "\x89PNG\r\n\x1a\n"))
            try readPng(d.gpa, bytes)
        else if (bytes.len > 3 and bytes[0] == 0xff and bytes[1] == 0xd8)
            try readJpeg(d.gpa, bytes)
        else
            return error.BadImage;
        errdefer im.free(d.gpa);
        try d.images.append(d.gpa, im);
        return @intCast(d.images.items.len - 1);
    }

    // ---- the file ----

    /// The bytes of the PDF file. The caller frees them.
    pub fn write(d: *Doc) Error![]u8 {
        return d.writeWith(null);
    }

    /// The bytes of the PDF file, encrypted with `enc` when it is set.
    pub fn writeWith(d: *Doc, enc: ?Encrypt) Error![]u8 {
        return d.writeOpts(enc, false);
    }

    /// The bytes of the PDF file: each part becomes objects of a
    /// document with no file, and the writer of the reader writes it in
    /// full, with object streams when `object_streams` is set.
    pub fn writeOpts(d: *Doc, enc: ?Encrypt, object_streams: bool) Error![]u8 {
        const doc = rd.Document.empty(d.gpa) catch return error.OutOfMemory;
        defer doc.deinit();
        var csprng: std.Random.DefaultCsprng = undefined;
        _ = try d.build(doc, enc, &csprng);
        if (d.pdfa) try d.conform(doc);
        return rd.write.write(doc, d.gpa, .{
            .compress = d.compress,
            .object_streams = object_streams,
            .rng = if (enc != null) csprng.random() else null,
        }) catch |e| switch (e) {
            // Only a document of more objects than a file holds.
            error.OutOfMemory, error.TooLarge => error.OutOfMemory,
            // The keys are new, and the write is in full.
            error.Encrypted, error.Repaired => unreachable,
        };
    }

    /// Puts the metadata and the output intent of PDF/A-2b in the objects
    /// of the document, and checks them.
    fn conform(d: *Doc, doc: *rd.Document) Error!void {
        const a = doc.arena();
        // The check reads each content stream. A document that breaks a
        // rule gives no bytes to pay for, so the check pays first.
        var size: usize = 0;
        for (d.pages.items) |p| size += p.content.items.len;
        for (d.forms.items) |f| size += f.content.len;
        if (d.units) |u| {
            const cost = size / 4096 + 1;
            if (cost > u.*) {
                u.* = 0;
                return error.TooMuchWork;
            }
            u.* -= cost;
        }
        // PDF/A-2 permits no text with the glyph .notdef (6.2.11.8).
        for (d.fonts.items, 0..) |f, i| if (f.text.get(0)) |s| {
            return d.notPdfa("the font {d} has no glyph for \"{s}\"", .{ i, s });
        };
        for (d.fonts.items, 0..) |f, i| {
            var ids = f.text.keyIterator();
            while (ids.next()) |id| if (id.* >= f.used.len) return d.notPdfa("the font {d} has no glyph {d}", .{ i, id.* });
            if (f.text.count() == 0) continue;
            const b = f.broken orelse continue;
            const width = b.width orelse return d.notPdfa("the glyph {d} of the font {d} is damaged", .{ b.gid, i });
            return d.notPdfa("the glyph {d} of the font {d} has the width {d} in its outline and {d} in hmtx", .{ b.gid, i, width, f.font.face.advance(b.gid) });
        }
        rd.pdfa.mark(doc, .{
            .title = d.info[0],
            .author = d.info[1],
            .subject = d.info[2],
            .keywords = d.info[3],
            .producer = producer,
        }) catch return error.OutOfMemory;
        if (try rd.pdfa.check(doc, a)) |rule| return d.notPdfa("{s}", .{rule});
    }

    fn notPdfa(d: *Doc, comptime fmt: []const u8, args: anytype) Error {
        const s = try std.fmt.allocPrint(d.gpa, fmt, args);
        d.gpa.free(d.broken);
        d.broken = s;
        return error.NotPdfa;
    }

    /// The objects of the document in a new document of the reader with
    /// no file, which a script edits as a file of `open`. The document
    /// `d` stays to draw on it: each page gets the reference of its
    /// object, each image the reference of its object, and the names of
    /// its resources a prefix, so that they are new on each page.
    pub fn toDocument(d: *Doc) Error!*rd.Document {
        const doc = rd.Document.empty(d.gpa) catch return error.OutOfMemory;
        errdefer doc.deinit();
        var unused: std.Random.DefaultCsprng = undefined;
        const l = try d.build(doc, null, &unused);
        for (d.images.items, 0..) |*im, i| im.ref = .{ .num = l.image_base + @as(u32, @intCast(i)) * 2, .gen = 0 };
        d.dropDrawn();
        for (d.pages.items, 0..) |*p, i| p.ref = .{ .num = l.page_base + @as(u32, @intCast(i)) * 2, .gen = 0 };
        d.nextLayerNames();
        return doc;
    }

    const Layout = struct { image_base: u32, page_base: u32 };

    /// Forgets what the pages hold and which glyphs the fonts hold, once
    /// it is in a document of the reader.
    fn dropDrawn(d: *Doc) void {
        const gpa = d.gpa;
        for (d.pages.items) |*p| {
            p.content.clearRetainingCapacity();
            freeLinks(gpa, p);
            p.links.clearRetainingCapacity();
            p.fonts_used.clearRetainingCapacity();
            p.images_used.clearRetainingCapacity();
            p.gstates_used.clearRetainingCapacity();
            p.shadings_used.clearRetainingCapacity();
            p.depth = 0;
        }
        d.freeForms();
        for (d.fonts.items) |f| {
            @memset(f.used, false);
            var it = f.text.valueIterator();
            while (it.next()) |v| gpa.free(v.*);
            f.text.clearRetainingCapacity();
        }
    }

    /// Makes the pages of a layer on a file of `open` the pages of `doc`,
    /// in its order: a page keeps what it holds by the reference of its
    /// object, and a page of the file with no layer page gets one.
    pub fn syncPages(d: *Doc, doc: *rd.Document) Error!void {
        const gpa = d.gpa;
        const list = doc.pageList() catch return error.BadPage;
        var by: std.AutoHashMapUnmanaged(u32, usize) = .empty;
        defer by.deinit(gpa);
        for (d.pages.items, 0..) |p, i| if (p.ref) |r| try by.put(gpa, r.num, i);
        const taken = try gpa.alloc(bool, d.pages.items.len);
        defer gpa.free(taken);
        @memset(taken, false);
        var next: std.ArrayList(Page) = .empty;
        errdefer next.deinit(gpa);
        try next.ensureTotalCapacity(gpa, list.len);
        for (list) |rp| {
            if (rp.ref) |r| if (by.get(r.num)) |i| if (!taken[i]) {
                taken[i] = true;
                next.appendAssumeCapacity(d.pages.items[i]);
                continue;
            };
            const b = rp.media_box;
            next.appendAssumeCapacity(.{ .width = @floatCast(@abs(b[2] - b[0])), .height = @floatCast(@abs(b[3] - b[1])), .ref = rp.ref });
        }
        for (d.pages.items, taken) |*p, t| if (!t) d.freePage(p);
        d.pages.deinit(gpa);
        d.pages = next;
    }

    /// Puts what a layer drew on the pages of a file of `open` in the
    /// objects of `doc`, then forgets it. A page keeps its content in a
    /// pair `q` and `Q`, so that a change of the graphics state that it
    /// leaves does not move what the layer drew, and gets a content
    /// stream of its own after it. The fonts and the images of the page
    /// join its resources with the names of `prefix`, and its
    /// links join its annotations. Each font with glyphs in use gets a
    /// new subset of the glyphs since the last time.
    pub fn flushInto(d: *Doc, doc: *rd.Document) Error!void {
        try d.checkFrames();
        var any = false;
        for (d.pages.items) |p| if (p.ref != null and (p.content.items.len > 0 or p.links.items.len > 0)) {
            any = true;
        };
        if (!any) return d.dropDrawn();
        var w: Writer = .{ .doc = doc, .a = doc.arena() };
        const list = doc.pageList() catch return error.BadPage;
        const font_nums = try w.a.alloc(u32, d.fonts.items.len);
        for (d.fonts.items, 0..) |f, i| if (f.text.count() > 0) {
            font_nums[i] = try w.reserve(5);
            try d.writeFont(&w, f, font_nums[i]);
        };
        const form_first: u32 = if (d.forms.items.len > 0) try w.reserve(@intCast(d.forms.items.len)) else 0;
        for (d.pages.items, 0..) |*p, pi| {
            if (p.content.items.len == 0 and p.links.items.len == 0) continue;
            const r = p.ref orelse continue;
            const cur = (doc.load(r) orelse continue).dictOf() orelse continue;
            var res: rd.Dict = .{};
            for (list) |lp| if (lp.ref) |lr| if (lr.num == r.num) {
                if (lp.resources) |o| res = doc.resolve(o).dictOf() orelse .{};
                break;
            };
            if (p.fonts_used.items.len > 0) {
                var fonts = doc.resolve(res.get("Font") orelse .null).dictOf() orelse rd.Dict{};
                for (p.fonts_used.items) |f| fonts = try rd.doc.dictWith(w.a, fonts, try std.fmt.allocPrint(w.a, "{s}F{d}", .{ d.prefix, f }), ref(font_nums[f]));
                res = try rd.doc.dictWith(w.a, res, "Font", .{ .dict = fonts });
            }
            if (p.images_used.items.len > 0) {
                var xo = doc.resolve(res.get("XObject") orelse .null).dictOf() orelse rd.Dict{};
                for (p.images_used.items) |m| {
                    const im = &d.images.items[m];
                    if (im.ref == null) {
                        const n = try w.reserve(2);
                        try writeImage(&w, im.*, n);
                        im.ref = .{ .num = n, .gen = 0 };
                    }
                    xo = try rd.doc.dictWith(w.a, xo, try std.fmt.allocPrint(w.a, "{s}Im{d}", .{ d.prefix, m }), .{ .ref = im.ref.? });
                }
                res = try rd.doc.dictWith(w.a, res, "XObject", .{ .dict = xo });
            }
            if (p.gstates_used.items.len > 0) {
                var gs = doc.resolve(res.get("ExtGState") orelse .null).dictOf() orelse rd.Dict{};
                for (p.gstates_used.items) |g| gs = try rd.doc.dictWith(w.a, gs, try std.fmt.allocPrint(w.a, "{s}GS{d}", .{ d.prefix, g }), try gstateDict(w.a, d.gstates.items[g], form_first));
                res = try rd.doc.dictWith(w.a, res, "ExtGState", .{ .dict = gs });
            }
            res = try d.formsAndShadings(&w, @intCast(pi), p.*, res, form_first);
            var parts: std.ArrayList(Obj) = .empty;
            try parts.append(w.a, .{ .ref = try w.newStream("q\n") });
            if (cur.get("Contents")) |c| switch (doc.resolve(c)) {
                .array => |arr| try parts.appendSlice(w.a, arr),
                .stream => try parts.append(w.a, c),
                else => {},
            };
            try parts.append(w.a, .{ .ref = try w.newStream(try closed(w.a, "Q\n", p.*)) });
            var nd = try rd.doc.dictWith(w.a, cur, "Resources", .{ .dict = res });
            nd = try rd.doc.dictWith(w.a, nd, "Contents", .{ .array = parts.items });
            if (p.links.items.len > 0) {
                var annots: std.ArrayList(Obj) = .empty;
                if (cur.get("Annots")) |a| switch (doc.resolve(a)) {
                    .array => |arr| try annots.appendSlice(w.a, arr),
                    else => {},
                };
                for (p.links.items) |l| {
                    var an: DictB = .{ .a = w.a };
                    try an.put("Type", pname("Annot"));
                    try an.put("Subtype", pname("Link"));
                    try an.put("Rect", try w.arr(&.{ real(l.rect[0], 2), real(l.rect[1], 2), real(l.rect[2], 2), real(l.rect[3], 2) }));
                    try an.put("Border", try w.arr(&.{ .{ .int = 0 }, .{ .int = 0 }, .{ .int = 0 } }));
                    if (l.uri) |u| {
                        var act: DictB = .{ .a = w.a };
                        try act.put("S", pname("URI"));
                        try act.put("URI", .{ .string = try w.a.dupe(u8, u) });
                        try an.put("A", act.obj());
                    }
                    try annots.append(w.a, .{ .ref = doc.newObject(an.obj()) catch return error.OutOfMemory });
                }
                nd = try rd.doc.dictWith(w.a, nd, "Annots", .{ .array = annots.items });
            }
            try w.set(r.num, .{ .dict = nd });
        }
        d.dropDrawn();
        d.nextLayerNames();
    }

    /// Puts the objects of the document in `doc`, a document with no
    /// file, and its trailer. With `enc`, `csprng` gets the source of
    /// the IVs.
    fn build(d: *Doc, doc: *rd.Document, enc: ?Encrypt, csprng: *std.Random.DefaultCsprng) Error!Layout {
        try d.checkFrames();
        var w: Writer = .{ .doc = doc, .a = doc.arena() };
        // An encrypted file has a random /ID, known before the objects:
        // the key of revision 4 depends on it.
        var made: ?crypt.Made = null;
        var id: [16]u8 = @splat(0);
        if (enc) |e| {
            csprng.* = .init(e.seed[64..96].*);
            csprng.random().bytes(&id);
            made = crypt.create(e.revision, e.user, e.owner, crypt.permissionBits(e.permissions), &id, e.seed[0..64]);
        }

        // Fixed numbers: 1 catalog, 2 page tree, 3 info.
        var next: u32 = 4;
        const font_base = next;
        next += @intCast(d.fonts.items.len * 5);
        const image_base = next;
        next += @intCast(d.images.items.len * 2);
        const page_base = next;
        next += @intCast(d.pages.items.len * 2);
        const outline_root = next;
        next += 1;
        const outline_base = next;
        next += @intCast(d.outline.items.len);
        const form_first = next;
        next += @intCast(d.forms.items.len);
        var annot_next = next;

        var cat: DictB = .{ .a = w.a };
        try cat.put("Type", pname("Catalog"));
        try cat.put("Pages", ref(2));
        if (d.outline.items.len > 0) {
            try cat.put("Outlines", ref(outline_root));
            try cat.put("PageMode", pname("UseOutlines"));
        }
        if (try d.labels(&w)) |l| try cat.put("PageLabels", l);
        // Revision 6 is of PDF 2.0, or of PDF 1.7 with this extension.
        if (enc) |e| if (e.revision == 6) {
            var adbe: DictB = .{ .a = w.a };
            try adbe.put("BaseVersion", pname("1.7"));
            try adbe.put("ExtensionLevel", .{ .int = 8 });
            var ext: DictB = .{ .a = w.a };
            try ext.put("ADBE", adbe.obj());
            try cat.put("Extensions", ext.obj());
        };
        try w.set(1, cat.obj());

        const kids = try w.a.alloc(Obj, d.pages.items.len);
        for (kids, 0..) |*k, i| k.* = ref(page_base + @as(u32, @intCast(i)) * 2);
        var tree: DictB = .{ .a = w.a };
        try tree.put("Type", pname("Pages"));
        try tree.put("Count", .{ .int = @intCast(d.pages.items.len) });
        try tree.put("Kids", .{ .array = kids });
        try w.set(2, tree.obj());

        var info: DictB = .{ .a = w.a };
        try info.put("Producer", .{ .string = producer });
        for (d.info, 0..) |v, k| if (v) |s| try info.put(info_keys[k], .{ .string = try rd.edit.textString(w.a, s) });
        try w.set(3, info.obj());

        // A font with no glyph on a page stays out of the file.
        for (d.fonts.items, 0..) |f, i| if (f.text.count() > 0) try d.writeFont(&w, f, font_base + @as(u32, @intCast(i)) * 5);
        for (d.images.items, 0..) |im, i| try writeImage(&w, im, image_base + @as(u32, @intCast(i)) * 2);

        for (d.pages.items, 0..) |p, i| {
            const num = page_base + @as(u32, @intCast(i)) * 2;
            var fonts: DictB = .{ .a = w.a };
            for (p.fonts_used.items) |f| try fonts.put(try std.fmt.allocPrint(w.a, "{s}F{d}", .{ d.prefix, f }), ref(font_base + f * 5));
            var res: DictB = .{ .a = w.a };
            try res.put("Font", fonts.obj());
            if (p.images_used.items.len > 0) {
                var xo: DictB = .{ .a = w.a };
                for (p.images_used.items) |m| try xo.put(try std.fmt.allocPrint(w.a, "{s}Im{d}", .{ d.prefix, m }), ref(image_base + m * 2));
                try res.put("XObject", xo.obj());
            }
            if (p.gstates_used.items.len > 0) {
                var gs: DictB = .{ .a = w.a };
                for (p.gstates_used.items) |g| try gs.put(try std.fmt.allocPrint(w.a, "{s}GS{d}", .{ d.prefix, g }), try gstateDict(w.a, d.gstates.items[g], form_first));
                try res.put("ExtGState", gs.obj());
            }
            const res_all = try d.formsAndShadings(&w, @intCast(i), p, res.done(), form_first);
            var pg: DictB = .{ .a = w.a };
            try pg.put("Type", pname("Page"));
            try pg.put("Parent", ref(2));
            try pg.put("MediaBox", try w.arr(&.{ .{ .int = 0 }, .{ .int = 0 }, real(p.width, 3), real(p.height, 3) }));
            try pg.put("Contents", ref(num + 1));
            try pg.put("Resources", .{ .dict = res_all });
            if (p.links.items.len > 0) {
                const annots = try w.a.alloc(Obj, p.links.items.len);
                for (annots, 0..) |*x, k| x.* = ref(annot_next + @as(u32, @intCast(k)));
                try pg.put("Annots", .{ .array = annots });
            }
            try w.set(num, pg.obj());
            try w.stream(num + 1, .{}, try closed(w.a, "", p));
            for (p.links.items) |l| {
                var an: DictB = .{ .a = w.a };
                try an.put("Type", pname("Annot"));
                try an.put("Subtype", pname("Link"));
                try an.put("Rect", try w.arr(&.{ real(l.rect[0], 2), real(l.rect[1], 2), real(l.rect[2], 2), real(l.rect[3], 2) }));
                try an.put("Border", try w.arr(&.{ .{ .int = 0 }, .{ .int = 0 }, .{ .int = 0 } }));
                if (l.uri) |u| {
                    var act: DictB = .{ .a = w.a };
                    try act.put("S", pname("URI"));
                    try act.put("URI", .{ .string = try w.a.dupe(u8, u) });
                    try an.put("A", act.obj());
                } else if (l.dest) |dn| {
                    const de = d.dests.get(dn) orelse return error.BadDest;
                    try an.put("Dest", try w.arr(&.{ ref(page_base + de.page * 2), pname("XYZ"), real(de.x, 2), real(de.y, 2), .null }));
                }
                // The flag Print.
                if (d.pdfa) try an.put("F", .{ .int = 4 });
                try w.set(annot_next, an.obj());
                annot_next += 1;
            }
        }

        if (d.outline.items.len > 0) try d.writeOutline(&w, outline_root, outline_base, page_base);

        var trailer: DictB = .{ .a = w.a };
        try trailer.put("Root", ref(1));
        try trailer.put("Info", ref(3));
        if (made) |*m| {
            // The encryption dictionary, itself with no encryption.
            const r6 = m.ou_len == 48;
            var std_cf: DictB = .{ .a = w.a };
            try std_cf.put("AuthEvent", pname("DocOpen"));
            try std_cf.put("CFM", pname(if (r6) "AESV3" else "AESV2"));
            try std_cf.put("Length", .{ .int = if (r6) 32 else 16 });
            var cf: DictB = .{ .a = w.a };
            try cf.put("StdCF", std_cf.obj());
            var ed: DictB = .{ .a = w.a };
            try ed.put("Filter", pname("Standard"));
            try ed.put("V", .{ .int = if (r6) 5 else 4 });
            try ed.put("R", .{ .int = if (r6) 6 else 4 });
            try ed.put("Length", .{ .int = if (r6) 256 else 128 });
            try ed.put("CF", cf.obj());
            try ed.put("StmF", pname("StdCF"));
            try ed.put("StrF", pname("StdCF"));
            try ed.put("P", .{ .int = m.security.p });
            try ed.put("O", .{ .string = try w.a.dupe(u8, m.o[0..m.ou_len]) });
            try ed.put("U", .{ .string = try w.a.dupe(u8, m.u[0..m.ou_len]) });
            if (r6) {
                try ed.put("OE", .{ .string = try w.a.dupe(u8, &m.oe) });
                try ed.put("UE", .{ .string = try w.a.dupe(u8, &m.ue) });
                try ed.put("Perms", .{ .string = try w.a.dupe(u8, &m.perms) });
            }
            try w.set(annot_next, ed.obj());
            try trailer.put("Encrypt", ref(annot_next));
            try trailer.put("ID", try w.arr(&.{ .{ .string = try w.a.dupe(u8, &id) }, .{ .string = try w.a.dupe(u8, &id) } }));
            doc.encrypted = true;
            doc.encrypt_num = annot_next;
            doc.security = m.security;
        }
        doc.trailer = trailer.done();
        return .{ .image_base = image_base, .page_base = page_base };
    }

    /// The page labels of the catalog: a range of folios starts at each
    /// page whose label is not the one of the page before.
    fn labels(d: *Doc, w: *Writer) Error!?Obj {
        var any = false;
        for (d.pages.items) |p| if (p.label != null) {
            any = true;
        };
        if (!any) return null;
        var nums: std.ArrayList(Obj) = .empty;
        var prev: ?[]const u8 = null;
        for (d.pages.items, 0..) |p, i| {
            const l = p.label orelse "";
            // A label "roman:N" or "arabic:N" starts a range of folios.
            if (prev != null and std.mem.eql(u8, prev.?, l)) continue;
            prev = l;
            var it = std.mem.splitScalar(u8, l, ':');
            const style = it.next() orelse "";
            const start = std.fmt.parseInt(u32, it.next() orelse "1", 10) catch 1;
            const s: []const u8 = if (std.mem.eql(u8, style, "roman")) "r" else if (std.mem.eql(u8, style, "arabic")) "D" else "";
            if (s.len == 0) continue;
            var r: DictB = .{ .a = w.a };
            try r.put("S", pname(s));
            try r.put("St", .{ .int = start });
            try nums.append(w.a, .{ .int = @intCast(i) });
            try nums.append(w.a, r.obj());
        }
        var pl: DictB = .{ .a = w.a };
        try pl.put("Nums", .{ .array = nums.items });
        return pl.obj();
    }

    fn writeOutline(d: *Doc, w: *Writer, root: u32, base: u32, page_base: u32) Error!void {
        const items = d.outline.items;
        const n = items.len;
        // The parent, the previous and next sibling, and the first and
        // last child of each item, from the levels.
        const gpa = d.gpa;
        const parent = try gpa.alloc(?usize, n);
        defer gpa.free(parent);
        const prev = try gpa.alloc(?usize, n);
        defer gpa.free(prev);
        const nxt = try gpa.alloc(?usize, n);
        defer gpa.free(nxt);
        const first = try gpa.alloc(?usize, n);
        defer gpa.free(first);
        const last = try gpa.alloc(?usize, n);
        defer gpa.free(last);
        const count = try gpa.alloc(usize, n);
        defer gpa.free(count);
        @memset(parent, null);
        @memset(prev, null);
        @memset(nxt, null);
        @memset(first, null);
        @memset(last, null);
        @memset(count, 0);
        var stack: [16]usize = undefined;
        var depth: usize = 0;
        var top_first: ?usize = null;
        var top_last: ?usize = null;
        for (items, 0..) |it, i| {
            const level = @min(@as(usize, it.level), stack.len);
            while (depth >= level) depth -= 1;
            if (depth > 0) {
                const p = stack[depth - 1];
                parent[i] = p;
                if (last[p]) |l| {
                    nxt[l] = i;
                    prev[i] = l;
                } else first[p] = i;
                last[p] = i;
            } else {
                if (top_last) |l| {
                    nxt[l] = i;
                    prev[i] = l;
                } else top_first = i;
                top_last = i;
            }
            stack[depth] = i;
            depth += 1;
        }
        var i = n;
        while (i > 0) {
            i -= 1;
            if (parent[i]) |p| count[p] += 1 + count[i];
        }
        var top_count: usize = 0;
        for (parent) |p| if (p == null) {
            top_count += 1;
        };
        var top: DictB = .{ .a = w.a };
        try top.put("Type", pname("Outlines"));
        try top.put("First", ref(base + @as(u32, @intCast(top_first.?))));
        try top.put("Last", ref(base + @as(u32, @intCast(top_last.?))));
        try top.put("Count", .{ .int = @intCast(top_count) });
        try w.set(root, top.obj());
        for (items, 0..) |it, k| {
            var e: DictB = .{ .a = w.a };
            try e.put("Title", .{ .string = try rd.edit.textString(w.a, it.title) });
            try e.put("Parent", ref(if (parent[k]) |p| base + @as(u32, @intCast(p)) else root));
            if (prev[k]) |p| try e.put("Prev", ref(base + @as(u32, @intCast(p))));
            if (nxt[k]) |p| try e.put("Next", ref(base + @as(u32, @intCast(p))));
            if (first[k]) |p| {
                try e.put("First", ref(base + @as(u32, @intCast(p))));
                try e.put("Last", ref(base + @as(u32, @intCast(last[k].?))));
                try e.put("Count", .{ .int = -@as(i64, @intCast(count[k])) });
            }
            try e.put("Dest", try w.arr(&.{ ref(page_base + it.dest.page * 2), pname("XYZ"), .{ .int = 0 }, real(it.dest.y, 2), .null }));
            try w.set(base + @as(u32, @intCast(k)), e.obj());
        }
    }

    fn writeFont(d: *Doc, w: *Writer, f: *FontRec, num: u32) Error!void {
        const gpa = w.a;
        const ft = &f.font;
        const upem = ft.unitsPerEm();
        const scale = 1000.0 / upem;
        // The subset tag: six capital letters from a hash of the glyphs.
        var h = std.hash.Wyhash.init(num);
        for (f.used, 0..) |u, g| if (u) h.update(std.mem.asBytes(&@as(u32, @intCast(g))));
        var hv = h.final();
        var tag: [6]u8 = undefined;
        for (&tag) |*c| {
            c.* = 'A' + @as(u8, @intCast(hv % 26));
            hv /= 26;
        }
        const base_font = try std.fmt.allocPrint(w.a, "{s}+{s}", .{ &tag, ft.psName() });
        // Type 0 font.
        var t0: DictB = .{ .a = w.a };
        try t0.put("Type", pname("Font"));
        try t0.put("Subtype", pname("Type0"));
        try t0.put("BaseFont", pname(base_font));
        try t0.put("Encoding", pname("Identity-H"));
        try t0.put("DescendantFonts", try w.arr(&.{ref(num + 1)}));
        try t0.put("ToUnicode", ref(num + 3));
        try w.set(num, t0.obj());
        // CID font with the widths.
        var widths: std.ArrayList(Obj) = .empty;
        var g: usize = 0;
        while (g < f.used.len) {
            if (!f.used[g]) {
                g += 1;
                continue;
            }
            try widths.append(w.a, .{ .int = @intCast(g) });
            var run: std.ArrayList(Obj) = .empty;
            while (g < f.used.len and f.used[g]) : (g += 1) {
                try run.append(w.a, .{ .int = @intFromFloat(@round(@as(f32, @floatFromInt(ft.face.advance(@intCast(g)))) * scale)) });
            }
            try widths.append(w.a, .{ .array = run.items });
        }
        var csi: DictB = .{ .a = w.a };
        try csi.put("Registry", .{ .string = "Adobe" });
        try csi.put("Ordering", .{ .string = "Identity" });
        try csi.put("Supplement", .{ .int = 0 });
        var cid: DictB = .{ .a = w.a };
        try cid.put("Type", pname("Font"));
        const has_cff = ft.face.isCff();
        try cid.put("Subtype", pname(if (has_cff) "CIDFontType0" else "CIDFontType2"));
        try cid.put("BaseFont", pname(base_font));
        try cid.put("CIDSystemInfo", csi.obj());
        try cid.put("FontDescriptor", ref(num + 2));
        if (!has_cff) try cid.put("CIDToGIDMap", pname("Identity"));
        try cid.put("DW", .{ .int = 0 });
        try cid.put("W", .{ .array = widths.items });
        try w.set(num + 1, cid.obj());
        // Descriptor.
        var flags: u32 = 32; // nonsymbolic
        if (ft.fixed_pitch) flags |= 1;
        if (ft.serif) flags |= 2;
        if (ft.italic_angle != 0) flags |= 64;
        const s = struct {
            fn v(x: i32, sc: f32) Obj {
                return .{ .int = @intFromFloat(@round(@as(f32, @floatFromInt(x)) * sc)) };
            }
        };
        var fd: DictB = .{ .a = w.a };
        try fd.put("Type", pname("FontDescriptor"));
        try fd.put("FontName", pname(base_font));
        try fd.put("Flags", .{ .int = flags });
        try fd.put("FontBBox", try w.arr(&.{ s.v(ft.bbox[0], scale), s.v(ft.bbox[1], scale), s.v(ft.bbox[2], scale), s.v(ft.bbox[3], scale) }));
        try fd.put("ItalicAngle", real(ft.italic_angle, 2));
        try fd.put("Ascent", s.v(ft.face.ascent, scale));
        try fd.put("Descent", s.v(ft.face.descent, scale));
        try fd.put("CapHeight", s.v(ft.cap_height, scale));
        try fd.put("XHeight", s.v(ft.x_height, scale));
        try fd.put("StemV", .{ .int = 80 });
        try fd.put(if (has_cff) "FontFile3" else "FontFile2", ref(num + 4));
        try w.set(num + 2, fd.obj());
        // ToUnicode.
        var cmap: std.ArrayList(u8) = .empty;
        try cmap.appendSlice(w.a, "/CIDInit /ProcSet findresource begin\n12 dict begin\nbegincmap\n/CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def\n/CMapName /Adobe-Identity-UCS def\n/CMapType 2 def\n1 begincodespacerange\n<0000> <FFFF>\nendcodespacerange\n");
        var keys: std.ArrayList(u16) = .empty;
        defer keys.deinit(gpa);
        var kit = f.text.keyIterator();
        while (kit.next()) |k| try keys.append(gpa, k.*);
        std.mem.sort(u16, keys.items, {}, std.sort.asc(u16));
        var at: usize = 0;
        while (at < keys.items.len) {
            const chunk = @min(100, keys.items.len - at);
            var line_buf: [64]u8 = undefined;
            try cmap.appendSlice(w.a, std.fmt.bufPrint(&line_buf, "{d} beginbfchar\n", .{chunk}) catch unreachable);
            for (keys.items[at .. at + chunk]) |k| {
                try cmap.appendSlice(w.a, std.fmt.bufPrint(&line_buf, "<{x:0>4}> <", .{k}) catch unreachable);
                const t = f.text.get(k).?;
                var view = std.unicode.Utf8View.init(t) catch std.unicode.Utf8View.initUnchecked("");
                var cps = view.iterator();
                var any = false;
                while (cps.nextCodepoint()) |cp| {
                    any = true;
                    var u16buf: [2]u16 = undefined;
                    const n: usize = if (cp >= 0x10000) 2 else 1;
                    if (n == 2) {
                        const v = cp - 0x10000;
                        u16buf[0] = @intCast(0xd800 + (v >> 10));
                        u16buf[1] = @intCast(0xdc00 + (v & 0x3ff));
                    } else u16buf[0] = @intCast(cp);
                    for (u16buf[0..n]) |u| try cmap.appendSlice(w.a, std.fmt.bufPrint(&line_buf, "{x:0>4}", .{u}) catch unreachable);
                }
                if (!any) try cmap.appendSlice(w.a, "fffd");
                try cmap.appendSlice(w.a, ">\n");
            }
            try cmap.appendSlice(w.a, "endbfchar\n");
            at += chunk;
        }
        try cmap.appendSlice(w.a, "endcmap\nCMapName currentdict /CMap defineresource pop\nend\nend\n");
        try w.stream(num + 3, .{}, cmap.items);
        // The font program. The subset of a CFF font has a limit of its
        // own for its operators, for a document with no compute limit.
        var work: subset.Work = .{ .units = d.units };
        const prog = try subset.subset(w.a, &ft.face, base_font, f.used, &work, if (d.pdfa) &f.broken else null);
        var ff: DictB = .{ .a = w.a };
        if (has_cff) try ff.put("Subtype", pname("CIDFontType0C")) else try ff.put("Length1", .{ .int = @intCast(prog.len) });
        try w.stream(num + 4, ff.done(), prog);
    }
};

fn writeImage(w: *Writer, im: Image, num: u32) Error!void {
    var dd: DictB = .{ .a = w.a };
    try dd.put("Type", pname("XObject"));
    try dd.put("Subtype", pname("Image"));
    try dd.put("Width", .{ .int = @intCast(im.width) });
    try dd.put("Height", .{ .int = @intCast(im.height) });
    try dd.put("BitsPerComponent", .{ .int = @intCast(im.bits) });
    if (im.palette.len > 0) {
        try dd.put("ColorSpace", try w.arr(&.{ pname("Indexed"), pname("DeviceRGB"), .{ .int = @intCast(im.palette.len / 3 - 1) }, .{ .string = im.palette } }));
    } else try dd.put("ColorSpace", pname(im.space));
    if (im.alpha != null) try dd.put("SMask", ref(num + 1));
    switch (im.filter) {
        .dct => try dd.put("Filter", pname("DCTDecode")),
        .flate => {
            try dd.put("Filter", pname("FlateDecode"));
            if (im.predictor) {
                var dp: DictB = .{ .a = w.a };
                try dp.put("Predictor", .{ .int = 15 });
                try dp.put("Colors", .{ .int = @intCast(im.colors) });
                try dp.put("BitsPerComponent", .{ .int = @intCast(im.bits) });
                try dp.put("Columns", .{ .int = @intCast(im.width) });
                try dd.put("DecodeParms", dp.obj());
            }
        },
    }
    try w.stream(num, dd.done(), im.data);
    if (im.alpha) |a| {
        var sm: DictB = .{ .a = w.a };
        try sm.put("Type", pname("XObject"));
        try sm.put("Subtype", pname("Image"));
        try sm.put("Width", .{ .int = @intCast(im.width) });
        try sm.put("Height", .{ .int = @intCast(im.height) });
        try sm.put("BitsPerComponent", .{ .int = 8 });
        try sm.put("ColorSpace", pname("DeviceGray"));
        try w.stream(num + 1, sm.done(), a);
    }
}

/// The encryption of a file of `writeWith`.
pub const Encrypt = struct {
    /// 4: AES with a 128-bit key. 6: AES with a 256-bit key.
    revision: u8 = 6,
    user: []const u8 = "",
    owner: []const u8,
    permissions: []const crypt.Permission,
    /// Random bytes: 64 for the keys and 32 for the IVs and the /ID.
    seed: [96]u8,
};

const Obj = rd.Object;

/// The objects of a file in the making, in a document of the reader with
/// no file. Each one is in the arena of that document.
const Writer = struct {
    doc: *rd.Document,
    a: Allocator,

    fn set(w: *Writer, num: u32, o: Obj) Error!void {
        w.doc.setObject(num, o) catch return error.OutOfMemory;
    }

    /// A stream: the writer deflates it when the document compresses.
    fn stream(w: *Writer, num: u32, dict: rd.Dict, data: []const u8) Error!void {
        try w.set(num, .{ .stream = .{ .dict = dict, .raw = data } });
    }

    /// The first number of `n` new objects in a row.
    fn reserve(w: *Writer, n: u32) Error!u32 {
        const first = (w.doc.newObject(.null) catch return error.OutOfMemory).num;
        for (1..n) |_| _ = w.doc.newObject(.null) catch return error.OutOfMemory;
        return first;
    }

    /// A new stream object of `data`, copied.
    fn newStream(w: *Writer, data: []const u8) Error!rd.Ref {
        return w.doc.newObject(.{ .stream = .{ .dict = .{}, .raw = try w.a.dupe(u8, data) } }) catch error.OutOfMemory;
    }

    fn arr(w: *Writer, items: []const Obj) Error!Obj {
        return .{ .array = try w.a.dupe(Obj, items) };
    }
};

/// A dictionary built key by key.
const DictB = struct {
    a: Allocator,
    keys: std.ArrayList([]const u8) = .empty,
    vals: std.ArrayList(Obj) = .empty,

    fn put(b: *DictB, k: []const u8, v: Obj) Error!void {
        try b.keys.append(b.a, k);
        try b.vals.append(b.a, v);
    }

    fn done(b: *DictB) rd.Dict {
        return .{ .keys = b.keys.items, .vals = b.vals.items };
    }

    fn obj(b: *DictB) Obj {
        return .{ .dict = b.done() };
    }
};

/// The content of page `p` after `head`, with a `Q` for each `save`
/// that has no `restore`.
fn closed(a: Allocator, head: []const u8, p: Page) Error![]u8 {
    const out = try a.alloc(u8, head.len + p.content.items.len + 2 * p.depth);
    @memcpy(out[0..head.len], head);
    @memcpy(out[head.len..][0..p.content.items.len], p.content.items);
    var i = head.len + p.content.items.len;
    while (i < out.len) : (i += 2) @memcpy(out[i..][0..2], "Q\n");
    return out;
}

fn gstateDict(a: Allocator, g: GState, form_first: u32) Error!Obj {
    var b: DictB = .{ .a = a };
    try b.put("Type", pname("ExtGState"));
    if (g.fill) |x| try b.put("ca", real(x, 3));
    if (g.stroke) |x| try b.put("CA", real(x, 3));
    if (g.blend) |x| try b.put("BM", pname(blend_modes[x]));
    if (g.smask) |x| {
        var m: DictB = .{ .a = a };
        try m.put("Type", pname("Mask"));
        try m.put("S", pname(if (g.alpha) "Alpha" else "Luminosity"));
        try m.put("G", ref(form_first + x));
        try b.put("SMask", m.obj());
    }
    return b.obj();
}

/// A shading of type 2 or 3 with its stops as a function of type 2 for
/// two stops, or of type 3 that stitches one of type 2 for each pair.
fn shadingDict(w: *Writer, sh: Shading) Error!Obj {
    var stops: std.ArrayList(Stop) = .empty;
    if (sh.stops[0].offset > 0) try stops.append(w.a, .{ .offset = 0, .color = sh.stops[0].color });
    try stops.appendSlice(w.a, sh.stops);
    const last = sh.stops[sh.stops.len - 1];
    if (last.offset < 1) try stops.append(w.a, .{ .offset = 1, .color = last.color });
    const s = stops.items;
    const pair = struct {
        fn f(wr: *Writer, a: Stop, b: Stop) Error!Obj {
            var fd: DictB = .{ .a = wr.a };
            try fd.put("FunctionType", .{ .int = 2 });
            try fd.put("Domain", try wr.arr(&.{ .{ .int = 0 }, .{ .int = 1 } }));
            try fd.put("C0", try wr.arr(&.{ real(a.color[0], 4), real(a.color[1], 4), real(a.color[2], 4) }));
            try fd.put("C1", try wr.arr(&.{ real(b.color[0], 4), real(b.color[1], 4), real(b.color[2], 4) }));
            try fd.put("N", .{ .int = 1 });
            return fd.obj();
        }
    }.f;
    var func: Obj = undefined;
    if (s.len == 2) {
        func = try pair(w, s[0], s[1]);
    } else {
        const fs = try w.a.alloc(Obj, s.len - 1);
        const bounds = try w.a.alloc(Obj, s.len - 2);
        const encode = try w.a.alloc(Obj, 2 * (s.len - 1));
        for (fs, 0..) |*x, i| x.* = try pair(w, s[i], s[i + 1]);
        for (bounds, 0..) |*x, i| x.* = real(s[i + 1].offset, 4);
        for (encode, 0..) |*x, i| x.* = .{ .int = @intCast(i % 2) };
        var fd: DictB = .{ .a = w.a };
        try fd.put("FunctionType", .{ .int = 3 });
        try fd.put("Domain", try w.arr(&.{ .{ .int = 0 }, .{ .int = 1 } }));
        try fd.put("Functions", .{ .array = fs });
        try fd.put("Bounds", .{ .array = bounds });
        try fd.put("Encode", .{ .array = encode });
        func = fd.obj();
    }
    const n: usize = if (sh.radial) 6 else 4;
    const coords = try w.a.alloc(Obj, n);
    for (coords, 0..) |*x, i| x.* = real(sh.coords[i], 3);
    var b: DictB = .{ .a = w.a };
    try b.put("ShadingType", .{ .int = if (sh.radial) 3 else 2 });
    try b.put("ColorSpace", pname("DeviceRGB"));
    try b.put("Coords", .{ .array = coords });
    try b.put("Function", func);
    try b.put("Extend", try w.arr(&.{ .{ .boolean = sh.extend[0] }, .{ .boolean = sh.extend[1] } }));
    return b.obj();
}

fn pname(s: []const u8) Obj {
    return .{ .name = s };
}

fn ref(num: u32) Obj {
    return .{ .ref = .{ .num = num, .gen = 0 } };
}

/// A number rounded to `places` decimals, so that a value of f32 such
/// as 595.28 does not get the digits of its binary form.
fn real(x: f32, comptime places: u8) Obj {
    const m = std.math.pow(f64, 10, places);
    return .{ .real = @round(@as(f64, x) * m) / m };
}

pub fn zlib(gpa: Allocator, data: []const u8) Error![]u8 {
    var aw: std.Io.Writer.Allocating = try .initCapacity(gpa, data.len / 2 + 64);
    errdefer aw.deinit();
    const window = try gpa.alloc(u8, std.compress.flate.max_window_len);
    defer gpa.free(window);
    var c = std.compress.flate.Compress.init(&aw.writer, window, .zlib, .default) catch return error.OutOfMemory;
    c.writer.writeAll(data) catch return error.OutOfMemory;
    c.finish() catch return error.OutOfMemory;
    return aw.toOwnedSlice();
}

fn inflate(gpa: Allocator, data: []const u8, limit: usize) Error![]u8 {
    var in: std.Io.Reader = .fixed(data);
    var aw: std.Io.Writer.Allocating = .init(gpa);
    errdefer aw.deinit();
    var d = std.compress.flate.Decompress.init(&in, .zlib, &.{});
    _ = d.reader.streamRemaining(&aw.writer) catch return error.BadImage;
    if (aw.written().len > limit) return error.BadImage;
    return aw.toOwnedSlice();
}

fn readPng(gpa: Allocator, b: []const u8) Error!Image {
    var at: usize = 8;
    var width: u32 = 0;
    var height: u32 = 0;
    var depth: u8 = 0;
    var ctype: u8 = 0;
    var interlace: u8 = 0;
    var palette: []const u8 = &.{};
    var idat: std.ArrayList(u8) = .empty;
    defer idat.deinit(gpa);
    while (at + 12 <= b.len) {
        const len = std.mem.readInt(u32, b[at..][0..4], .big);
        const kind = b[at + 4 ..][0..4];
        if (len > b.len - at - 12) return error.BadImage;
        const body = b[at + 8 ..][0..len];
        if (std.mem.eql(u8, kind, "IHDR")) {
            if (len < 13) return error.BadImage;
            width = std.mem.readInt(u32, body[0..4], .big);
            height = std.mem.readInt(u32, body[4..8], .big);
            depth = body[8];
            ctype = body[9];
            interlace = body[12];
        } else if (std.mem.eql(u8, kind, "PLTE")) {
            palette = body;
        } else if (std.mem.eql(u8, kind, "IDAT")) {
            try idat.appendSlice(gpa, body);
        } else if (std.mem.eql(u8, kind, "IEND")) break;
        at += 12 + len;
    }
    if (width == 0 or height == 0 or width > 1 << 15 or height > 1 << 15) return error.BadImage;
    if (depth != 8 or interlace != 0) return error.Unsupported;
    const colors: u8 = switch (ctype) {
        0 => 1,
        2 => 3,
        3 => 1,
        4 => 2,
        6 => 4,
        else => return error.BadImage,
    };
    const space: []const u8 = if (ctype == 2 or ctype == 6) "DeviceRGB" else "DeviceGray";
    if (ctype == 0 or ctype == 2 or ctype == 3) {
        const pal = try gpa.dupe(u8, if (ctype == 3) palette else "");
        errdefer gpa.free(pal);
        if (ctype == 3 and (pal.len == 0 or pal.len % 3 != 0)) return error.BadImage;
        return .{ .width = width, .height = height, .space = space, .palette = pal, .filter = .flate, .data = try idat.toOwnedSlice(gpa), .predictor = true, .colors = colors };
    }
    // An alpha channel: unfilter, then split the color and the alpha.
    const stride = @as(usize, width) * colors;
    // The rows of the largest image need more than 4 GiB, which is more
    // than the usize of a 32-bit target holds.
    const size = std.math.cast(usize, (@as(u64, stride) + 1) * height) orelse return error.BadImage;
    const raw = try inflate(gpa, idat.items, size);
    defer gpa.free(raw);
    if (raw.len < size) return error.BadImage;
    const pix = try gpa.alloc(u8, stride * height);
    defer gpa.free(pix);
    for (0..height) |y| {
        const ft = raw[y * (stride + 1)];
        const src = raw[y * (stride + 1) + 1 ..][0..stride];
        const dst = pix[y * stride ..][0..stride];
        const up: ?[]const u8 = if (y > 0) pix[(y - 1) * stride ..][0..stride] else null;
        for (0..stride) |i| {
            const a: u8 = if (i >= colors) dst[i - colors] else 0;
            const u: u8 = if (up) |p| p[i] else 0;
            const c: u8 = if (i >= colors and up != null) up.?[i - colors] else 0;
            dst[i] = src[i] +% switch (ft) {
                0 => 0,
                1 => a,
                2 => u,
                3 => @as(u8, @intCast((@as(u16, a) + u) / 2)),
                4 => paeth(a, u, c),
                else => return error.BadImage,
            };
        }
    }
    const cn = colors - 1;
    const color = try gpa.alloc(u8, @as(usize, width) * height * cn);
    defer gpa.free(color);
    const alpha = try gpa.alloc(u8, @as(usize, width) * height);
    defer gpa.free(alpha);
    for (0..@as(usize, width) * height) |p| {
        @memcpy(color[p * cn ..][0..cn], pix[p * colors ..][0..cn]);
        alpha[p] = pix[p * colors + cn];
    }
    const zc = try zlib(gpa, color);
    errdefer gpa.free(zc);
    return .{ .width = width, .height = height, .space = space, .filter = .flate, .data = zc, .predictor = false, .colors = cn, .alpha = try gpa.dupe(u8, alpha) };
}

fn paeth(a: u8, b: u8, c: u8) u8 {
    const p: i16 = @as(i16, a) + b - c;
    const pa = @abs(p - a);
    const pb = @abs(p - b);
    const pc = @abs(p - c);
    if (pa <= pb and pa <= pc) return a;
    if (pb <= pc) return b;
    return c;
}

fn readJpeg(gpa: Allocator, b: []const u8) Error!Image {
    var at: usize = 2;
    while (at + 4 <= b.len) {
        if (b[at] != 0xff) return error.BadImage;
        const marker = b[at + 1];
        const len = std.mem.readInt(u16, b[at + 2 ..][0..2], .big);
        // SOF0 to SOF15, except DHT (C4), JPG (C8), and DAC (CC).
        if (marker >= 0xc0 and marker <= 0xcf and marker != 0xc4 and marker != 0xc8 and marker != 0xcc) {
            if (at + 10 > b.len) return error.BadImage;
            const h = std.mem.readInt(u16, b[at + 5 ..][0..2], .big);
            const w = std.mem.readInt(u16, b[at + 7 ..][0..2], .big);
            const comps = b[at + 9];
            const space: []const u8 = switch (comps) {
                1 => "DeviceGray",
                3 => "DeviceRGB",
                4 => "DeviceCMYK",
                else => return error.BadImage,
            };
            return .{ .width = w, .height = h, .space = space, .filter = .dct, .data = try gpa.dupe(u8, b), .predictor = false, .colors = comps };
        }
        // The sum is made in a usize: `2 + len` in 16 bits does not hold a
        // length of 0xfffe or more.
        at += 2 + @as(usize, len);
    }
    return error.BadImage;
}
