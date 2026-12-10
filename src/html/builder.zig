//! The tree builder of the HTML parser: tree construction, the HTML
//! Living Standard 13.2.6, on the tokens of tokenizer.zig, into the
//! node store of tree.zig.
//!
//! The builder pulls one token at a time from the tokenizer, so a start
//! tag can switch the state of the tokenizer before the next token. A
//! run of characters from the tokenizer is split into parts of one kind:
//! ASCII whitespace, U+0000, and the rest. Each part goes through the
//! dispatcher as one token. The rules treat each character of a part in
//! the same way, so a part gives the same tree as its characters one at a
//! time, and a rule that raises a parse error for each character counts
//! one error for each code point of the part.
//!
//! Each insertion mode is one function, named and numbered as in the
//! spec. A function returns true for "reprocess the token": the
//! dispatcher then runs the token again in the insertion mode of that
//! moment. "Process the token using the rules for" a mode calls the
//! function of that mode and passes its result on.
//!
//! The parser runs no script, has no sanitizer, and attaches no shadow
//! root, so the steps of the spec for those are left out: the scripting
//! flag of `Options` only picks the rules for `noscript`. Each parse
//! error of tree construction has a name of this file, since the spec
//! names only the errors of the tokenizer.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;
const bytescan = @import("bytescan");
const tk = @import("tokenizer.zig");
const tree = @import("tree.zig");
const select = @import("select.zig");
const stack = @import("stack.zig");
const Id = tree.Id;
const none = tree.none;
const Tag = tree.Tag;
const Ns = tree.Ns;

pub const Options = struct {
    /// The scripting flag: a `noscript` element holds raw text when it
    /// is on.
    scripting: bool = false,
    /// The bytes that the nodes of the parse may take (`Document.budget`),
    /// else `budget_per_byte` for each byte of the input and
    /// `budget_base`. A tag of 3 bytes makes a node of about 100.
    max_bytes: ?usize = null,
};

pub const budget_per_byte = 256;
pub const budget_base = 1 << 20;

/// The errors of a parse: no memory, or a document past its budget
/// (`Options.max_bytes`).
pub const Error = Allocator.Error || error{DocumentTooLarge};

pub const Mode = enum(u8) {
    initial,
    before_html,
    before_head,
    in_head,
    in_head_noscript,
    after_head,
    in_body,
    text,
    in_table,
    in_table_text,
    in_caption,
    in_column_group,
    in_table_body,
    in_row,
    in_cell,
    in_template,
    after_body,
    in_frameset,
    after_frameset,
    after_after_body,
    after_after_frameset,
};

/// A parse error: its code in the standard, such as `eof-in-tag`, and
/// the offset in the input (after `tokenizer.prepare`) of the token or
/// the character.
pub const ParseError = struct { code: []const u8, offset: usize };

const Kind = enum { chars, start, end, comment, doctype, pi, eof };
const CharKind = enum { ws, nul, other };

/// One token as the rules see it: a part of a run of characters, or
/// another token of the tokenizer. The rule for `image` changes the
/// name, so the token is a copy.
const T = struct {
    kind: Kind,
    tag: Tag = .other,
    name: []const u8 = "",
    attrs: []const tk.Attr = &.{},
    self_closing: bool = false,
    /// The characters of a part, the data of a comment, or the data of a
    /// processing instruction.
    text: []const u8 = "",
    ck: CharKind = .other,
    doctype: tk.Doctype = .{ .name = null, .public_id = null, .system_id = null, .force_quirks = false },
    pi_target: []const u8 = "",

    fn isStart(t: *const T, tag: Tag) bool {
        return t.kind == .start and t.tag == tag;
    }
    fn isEnd(t: *const T, tag: Tag) bool {
        return t.kind == .end and t.tag == tag;
    }
    fn startIn(t: *const T, tags: []const Tag) bool {
        return t.kind == .start and has(tags, t.tag);
    }
    fn endIn(t: *const T, tags: []const Tag) bool {
        return t.kind == .end and has(tags, t.tag);
    }
    fn attr(t: *const T, name: []const u8) ?[]const u8 {
        for (t.attrs) |a| if (std.mem.eql(u8, a.name, name)) return a.value;
        return null;
    }
};

fn has(tags: []const Tag, tag: Tag) bool {
    for (tags) |x| if (x == tag) return true;
    return false;
}

const ws_set = bytescan.Set.of("\t\n\x0c\r ");
const nul_set = bytescan.Set.of("\x00");

fn isWs(c: u8) bool {
    return c == '\t' or c == '\n' or c == 0x0c or c == '\r' or c == ' ';
}

/// The number of code points of UTF-8 text.
fn codePoints(s: []const u8) usize {
    var n: usize = 0;
    for (s) |c| {
        if (c & 0xc0 != 0x80) n += 1;
    }
    return n;
}

const Loc = struct { parent: Id, ref: Id };

const Scope = stack.Scope;

pub const Builder = struct {
    gpa: Allocator,
    doc: *tree.Document,
    tok: tk.Tokenizer,
    opts: Options,
    mode: Mode = .initial,
    original: Mode = .initial,
    templates: std.ArrayList(Mode) = .empty,
    /// The stack of open elements, with its index (stack.zig).
    open: stack.Stack,
    /// The list of active formatting elements: `none` is a marker.
    afe: std.ArrayList(Id) = .empty,
    head: Id = none,
    form: Id = none,
    frameset_ok: bool = true,
    foster: bool = false,
    /// The fragment case (13.4): the context element, else `none`.
    context: Id = none,
    /// The pending table character tokens.
    table_text: std.ArrayList(u8) = .empty,
    table_text_other: bool = false,
    /// The pending text (13.2.4.5).
    text: std.ArrayList(u8) = .empty,
    text_at: Loc = .{ .parent = none, .ref = none },
    /// A line feed at the start of the next token is dropped (`pre`,
    /// `listing`, `textarea`).
    skip_lf: bool = false,
    /// The self-closing flag of the start tag of the moment was
    /// acknowledged, or the tag had none.
    ack: bool = true,
    stopped: bool = false,
    /// The offset in the input of the token of the moment.
    at: usize = 0,
    errors: std.ArrayList(ParseError) = .empty,

    pub fn init(gpa: Allocator, doc: *tree.Document, src: []const u8, opts: Options) Builder {
        return .{ .gpa = gpa, .doc = doc, .tok = tk.Tokenizer.init(gpa, src), .opts = opts, .open = .init(doc) };
    }

    pub fn deinit(b: *Builder) void {
        b.tok.deinit();
        b.templates.deinit(b.gpa);
        b.open.deinit(b.gpa);
        b.afe.deinit(b.gpa);
        b.table_text.deinit(b.gpa);
        b.text.deinit(b.gpa);
        b.errors.deinit(b.gpa);
    }

    /// "Initialize an HTML fragment parser" (13.4), with a context
    /// element of its own that has no parent and no attributes. Gives
    /// the root `html` element.
    fn startFragment(b: *Builder, context: Context) Allocator.Error!Id {
        const d = b.doc;
        const lower = try d.allocator().alloc(u8, context.name.len);
        _ = std.ascii.lowerString(lower, context.name);
        const t: T = .{ .kind = .start, .tag = Tag.of(lower), .name = lower };
        b.context = try b.createElement(&t, context.ns);
        if (context.ns == .html) switch (t.tag) {
            .title, .textarea => b.tok.state = .rcdata,
            .style, .xmp, .iframe, .noembed, .noframes => b.tok.state = .rawtext,
            .script => b.tok.state = .script_data,
            .noscript => if (b.opts.scripting) {
                b.tok.state = .rawtext;
            },
            .plaintext => b.tok.state = .plaintext,
            else => {},
        };
        const root = try d.add(.{ .kind = .element, .tag = .html, .name = "html" });
        d.append(0, root);
        try b.push(root);
        if (b.isHtml(b.context, .template)) try b.templates.append(b.gpa, .in_template);
        b.resetMode();
        if (b.isHtml(b.context, .form)) b.form = b.context;
        return root;
    }

    /// Runs the parser to the end of the input.
    pub fn run(b: *Builder) Allocator.Error!void {
        b.tok.foreign = foreignCallback;
        b.tok.foreign_ctx = b;
        while (!b.stopped) {
            const tok = try b.tok.next();
            b.at = b.tok.pos;
            if (b.skip_lf) {
                b.skip_lf = false;
                if (tok == .character and tok.character.len > 0 and tok.character[0] == '\n') {
                    if (tok.character.len > 1) try b.chars(tok.character[1..]);
                    continue;
                }
            }
            switch (tok) {
                .character => |s| try b.chars(s),
                .start_tag => |tag| {
                    try b.flushText();
                    var t: T = .{ .kind = .start, .tag = Tag.of(tag.name), .name = tag.name, .attrs = tag.attrs, .self_closing = tag.self_closing };
                    b.ack = !tag.self_closing;
                    try b.dispatch(&t);
                    if (!b.ack) b.err("non-void-html-element-start-tag-with-trailing-solidus");
                    b.ack = true;
                },
                .end_tag => |tag| {
                    try b.flushText();
                    var t: T = .{ .kind = .end, .tag = Tag.of(tag.name), .name = tag.name };
                    try b.dispatch(&t);
                },
                .comment => |d| {
                    try b.flushText();
                    var t: T = .{ .kind = .comment, .text = d };
                    try b.dispatch(&t);
                },
                .doctype => |d| {
                    try b.flushText();
                    var t: T = .{ .kind = .doctype, .doctype = d };
                    try b.dispatch(&t);
                },
                .pi => |p| {
                    try b.flushText();
                    var t: T = .{ .kind = .pi, .pi_target = p.target, .text = p.data };
                    try b.dispatch(&t);
                },
                .eof => {
                    try b.flushText();
                    var t: T = .{ .kind = .eof };
                    try b.dispatch(&t);
                    break;
                },
            }
        }
        try b.flushText();
    }

    fn foreignCallback(ctx: *anyopaque) bool {
        const b: *Builder = @ptrCast(@alignCast(ctx));
        if (b.open.items().len == 0) return false;
        return b.doc.get(b.adjustedCurrent()).ns != .html;
    }

    /// Splits a run of characters into tokens of one kind: the rules
    /// tell whitespace, NUL, and other characters apart. In "in body" and
    /// "text", and in foreign content, whitespace and other characters go
    /// in the same way, but other characters set frameset-ok to "not ok":
    /// there a part with both is one token of other characters, and only
    /// NUL splits the run. A token for each word costs a dispatch each.
    fn chars(b: *Builder, s: []const u8) Allocator.Error!void {
        const merge = b.mode == .in_body or b.mode == .text;
        var i: usize = 0;
        while (i < s.len) {
            var j: usize = undefined;
            var ck: CharKind = undefined;
            if (s[i] == 0) {
                j = bytescan.skip(nul_set, s, i);
                ck = .nul;
            } else if (merge) {
                j = bytescan.find(nul_set, s, i);
                ck = if (bytescan.skip(ws_set, s[0..j], i) == j) .ws else .other;
            } else if (ws_set.has(s[i])) {
                j = bytescan.skip(ws_set, s, i);
                ck = .ws;
            } else {
                j = bytescan.find(comptime ws_set.with(nul_set), s, i);
                ck = .other;
            }
            var t: T = .{ .kind = .chars, .text = s[i..j], .ck = ck };
            try b.dispatch(&t);
            i = j;
        }
    }

    fn err(b: *Builder, code: []const u8) void {
        b.errors.append(b.gpa, .{ .code = code, .offset = b.at }) catch {};
    }

    /// A parse error for each code point of a part of characters.
    fn errChars(b: *Builder, code: []const u8, t: *const T) void {
        for (0..codePoints(t.text)) |_| b.err(code);
    }

    // The tree construction dispatcher.

    /// A token goes back to the rules ("reprocess the token") a bounded
    /// number of times, though with no fixed bound: the end of the file
    /// in "in template" pops one `template` each time, so 5,000 nested
    /// templates reprocess it 5,000 times. The other reprocessing steps
    /// change the insertion mode, or pop an element, toward a mode with a
    /// rule for the token.
    fn dispatch(b: *Builder, t: *T) Allocator.Error!void {
        while (true) {
            const again = if (b.htmlRules(t)) try b.step(b.mode, t) else try b.foreignContent(t);
            if (!again or b.stopped) return;
        }
    }

    fn htmlRules(b: *Builder, t: *const T) bool {
        if (b.open.items().len == 0) return true;
        const acn = b.adjustedCurrent();
        const n = b.doc.get(acn);
        if (n.ns == .html) return true;
        if (isMathTextPoint(n)) {
            if (t.kind == .start and t.tag != .mglyph and t.tag != .malignmark) return true;
            if (t.kind == .chars) return true;
        }
        if (n.ns == .mathml and n.tag == .annotation_xml and t.isStart(.svg)) return true;
        if (isHtmlPoint(n) and (t.kind == .start or t.kind == .chars)) return true;
        return t.kind == .eof;
    }

    fn step(b: *Builder, mode: Mode, t: *T) Allocator.Error!bool {
        return switch (mode) {
            .initial => b.initial(t),
            .before_html => b.beforeHtml(t),
            .before_head => b.beforeHead(t),
            .in_head => b.inHead(t),
            .in_head_noscript => b.inHeadNoscript(t),
            .after_head => b.afterHead(t),
            .in_body => b.inBody(t),
            .text => b.textMode(t),
            .in_table => b.inTable(t),
            .in_table_text => b.inTableText(t),
            .in_caption => b.inCaption(t),
            .in_column_group => b.inColumnGroup(t),
            .in_table_body => b.inTableBody(t),
            .in_row => b.inRow(t),
            .in_cell => b.inCell(t),
            .in_template => b.inTemplate(t),
            .after_body => b.afterBody(t),
            .in_frameset => b.inFrameset(t),
            .after_frameset => b.afterFrameset(t),
            .after_after_body => b.afterAfterBody(t),
            .after_after_frameset => b.afterAfterFrameset(t),
        };
    }

    // The stack of open elements (13.2.4.2).

    fn current(b: *const Builder) Id {
        return b.open.items()[b.open.items().len - 1];
    }

    fn adjustedCurrent(b: *const Builder) Id {
        if (b.context != none and b.open.items().len == 1) return b.context;
        return b.current();
    }

    fn node(b: *const Builder, id: Id) *tree.Node {
        return b.doc.get(id);
    }

    /// The node is an element of the HTML namespace with the tag.
    fn isHtml(b: *const Builder, id: Id, tag: Tag) bool {
        const n = b.doc.get(id);
        return n.kind == .element and n.ns == .html and n.tag == tag;
    }

    fn isHtmlIn(b: *const Builder, id: Id, tags: []const Tag) bool {
        const n = b.doc.get(id);
        return n.kind == .element and n.ns == .html and has(tags, n.tag);
    }

    // The stack of open elements (stack.zig).

    fn push(b: *Builder, id: Id) Allocator.Error!void {
        try b.open.push(b.gpa, id);
    }

    fn popNode(b: *Builder) Id {
        return b.open.pop();
    }

    fn pop(b: *Builder) void {
        _ = b.open.pop();
    }

    /// Pops elements until an HTML element with the tag is popped.
    fn popUntil(b: *Builder, tag: Tag) void {
        while (b.open.items().len > 0) {
            if (b.isHtml(b.popNode(), tag)) return;
        }
    }

    fn popUntilIn(b: *Builder, tags: []const Tag) void {
        while (b.open.items().len > 0) {
            if (b.isHtmlIn(b.popNode(), tags)) return;
        }
    }

    fn popUntilNode(b: *Builder, id: Id) void {
        while (b.open.items().len > 0) {
            if (b.popNode() == id) return;
        }
    }

    fn openIndex(b: *const Builder, id: Id) ?usize {
        return b.open.indexOf(id);
    }

    fn removeOpen(b: *Builder, id: Id) Allocator.Error!void {
        try b.open.remove(b.gpa, id);
    }

    fn hasTemplate(b: *const Builder) bool {
        return b.open.has(.template);
    }

    /// "Parsing template contents" (13.2.4.4): a `template` element is
    /// open, or the context element of the fragment is one.
    fn inTemplateContents(b: *const Builder) bool {
        return b.hasTemplate() or (b.context != none and b.isHtml(b.context, .template));
    }

    fn isSpecial(b: *const Builder, id: Id) bool {
        return stack.isSpecial(b.node(id));
    }

    /// "Has an element in scope": an HTML element with one of the tags.
    fn inScopeAny(b: *const Builder, tags: []const Tag, scope: Scope) bool {
        return b.open.inScope(tags, scope);
    }

    fn inScope(b: *const Builder, tag: Tag, scope: Scope) bool {
        return b.open.inScope(&.{tag}, scope);
    }

    fn nodeInScope(b: *const Builder, target: Id, scope: Scope) bool {
        return b.open.nodeInScope(target, scope);
    }

    // 13.2.6.3

    fn impliedEndTags(b: *Builder, except: Tag) void {
        while (b.open.items().len > 0) {
            const c = b.current();
            if (!b.isHtmlIn(c, &.{ .dd, .dt, .li, .optgroup, .option, .p, .rb, .rp, .rt, .rtc })) return;
            if (except != .other and b.isHtml(c, except)) return;
            b.pop();
        }
    }

    fn impliedEndTagsThoroughly(b: *Builder) void {
        while (b.open.items().len > 0) {
            const c = b.current();
            if (!b.isHtmlIn(c, &.{ .caption, .colgroup, .dd, .dt, .li, .optgroup, .option, .p, .rb, .rp, .rt, .rtc, .tbody, .td, .tfoot, .th, .thead, .tr })) return;
            b.pop();
        }
    }

    // The list of active formatting elements (13.2.4.3).

    fn afeIndex(b: *const Builder, id: Id) ?usize {
        var i = b.afe.items.len;
        while (i > 0) {
            i -= 1;
            if (b.afe.items[i] == id) return i;
        }
        return null;
    }

    fn sameElement(b: *const Builder, x: Id, y: Id) bool {
        const a = b.doc.get(x);
        const c = b.doc.get(y);
        if (a.ns != c.ns or !std.mem.eql(u8, a.name, c.name) or a.attrs.len != c.attrs.len) return false;
        outer: for (a.attrs) |p| {
            for (c.attrs) |q| {
                if (p.ns == q.ns and std.mem.eql(u8, p.name, q.name)) {
                    if (!std.mem.eql(u8, p.value, q.value)) return false;
                    continue :outer;
                }
            }
            return false;
        }
        return true;
    }

    /// "Push onto the list of active formatting elements", with the
    /// Noah's Ark clause.
    fn pushAfe(b: *Builder, id: Id) Allocator.Error!void {
        var count: usize = 0;
        var earliest: ?usize = null;
        var i = b.afe.items.len;
        while (i > 0) {
            i -= 1;
            const e = b.afe.items[i];
            if (e == none) break;
            if (b.sameElement(e, id)) {
                count += 1;
                earliest = i;
            }
        }
        if (count >= 3) _ = b.afe.orderedRemove(earliest.?);
        try b.afe.append(b.gpa, id);
    }

    fn pushMarker(b: *Builder) Allocator.Error!void {
        try b.afe.append(b.gpa, none);
    }

    fn clearAfeToMarker(b: *Builder) void {
        while (b.afe.pop()) |e| {
            if (e == none) return;
        }
    }

    fn reconstructAfe(b: *Builder) Allocator.Error!void {
        const items = b.afe.items;
        if (items.len == 0) return;
        const last = items[items.len - 1];
        if (last == none or b.openIndex(last) != null) return;
        var i = items.len - 1;
        while (i > 0) {
            const e = b.afe.items[i - 1];
            if (e == none or b.openIndex(e) != null) break;
            i -= 1;
        }
        while (i < b.afe.items.len) : (i += 1) {
            const new = try b.cloneElement(b.afe.items[i]);
            try b.insertAndPush(new);
            b.afe.items[i] = new;
        }
    }

    // Creating and inserting nodes (13.2.6.1).

    /// The appropriate place for inserting a node.
    fn place(b: *Builder, override: Id) Loc {
        var target = if (override != none) override else b.current();
        var ref: Id = none;
        if (b.foster and b.isHtmlIn(target, &.{ .table, .tbody, .tfoot, .thead, .tr })) {
            var last: ?usize = null;
            var i = b.open.items().len;
            while (i > 0) {
                i -= 1;
                const n = b.open.items()[i];
                if (b.isHtml(n, .template) or b.isHtml(n, .table)) {
                    last = i;
                    break;
                }
            }
            if (last) |li| {
                const lt = b.open.items()[li];
                if (b.isHtml(lt, .template)) {
                    target = lt;
                } else if (b.node(lt).parent != none) {
                    target = b.node(lt).parent;
                    ref = lt;
                } else {
                    target = b.open.items()[li - 1];
                }
            } else {
                return .{ .parent = b.open.items()[0], .ref = none };
            }
        }
        if (b.isHtml(target, .template)) return .{ .parent = b.node(target).content, .ref = none };
        return .{ .parent = target, .ref = ref };
    }

    fn hasElementChild(b: *const Builder, id: Id) bool {
        var c = b.node(id).first;
        while (c != none) : (c = b.node(c).next) {
            if (b.node(c).kind == .element) return true;
        }
        return false;
    }

    /// "Insert an element at the adjusted insertion location".
    fn insertAt(b: *Builder, id: Id, loc: Loc) void {
        if (b.node(id).parent != none) return;
        if (b.node(loc.parent).kind == .document and b.hasElementChild(loc.parent)) return;
        b.doc.insertBefore(loc.parent, id, loc.ref);
    }

    fn insertAndPush(b: *Builder, id: Id) Allocator.Error!void {
        try b.flushText();
        b.insertAt(id, b.place(none));
        try b.push(id);
    }

    /// "Create an element for the token" in a namespace, with the
    /// adjustments of foreign content for SVG and MathML.
    fn createElement(b: *Builder, t: *const T, ns: Ns) Allocator.Error!Id {
        const d = b.doc;
        const a = d.allocator();
        const name = if (ns == .svg) svgTagName(t.name) orelse try d.dupe(t.name) else try d.dupe(t.name);
        const attrs = try a.alloc(tree.Attr, t.attrs.len);
        for (t.attrs, attrs) |src, *dst| {
            dst.* = .{ .name = src.name, .value = try d.dupe(src.value) };
            var nm: []const u8 = src.name;
            if (ns == .mathml and std.mem.eql(u8, nm, "definitionurl")) nm = "definitionURL";
            if (ns == .svg) nm = svgAttrName(nm) orelse nm;
            if (ns != .html) {
                if (foreignAttr(nm)) |fa| {
                    dst.ns = fa.ns;
                    dst.name = fa.local;
                    continue;
                }
            }
            dst.name = if (nm.ptr == src.name.ptr) try d.dupe(nm) else nm;
        }
        const id = try d.add(.{ .kind = .element, .ns = ns, .tag = t.tag, .name = name, .attrs = attrs });
        const n = d.get(id);
        if (ns == .mathml and t.tag == .annotation_xml) {
            if (t.attr("encoding")) |enc| {
                n.html_point = std.ascii.eqlIgnoreCase(enc, "text/html") or std.ascii.eqlIgnoreCase(enc, "application/xhtml+xml");
            }
        }
        if (ns != .html) {
            for (attrs) |at| {
                if (at.ns != .xmlns) continue;
                if (std.mem.eql(u8, at.name, "xmlns") and !std.mem.eql(u8, at.value, ns.uri())) b.err("xmlns-attribute-mismatch");
                if (std.mem.eql(u8, at.name, "xlink") and !std.mem.eql(u8, at.value, "http://www.w3.org/1999/xlink")) b.err("xmlns-xlink-attribute-mismatch");
            }
        }
        if (ns == .html and t.tag == .template) {
            // `add` can move the array of the nodes: no pointer across it.
            const content = try d.add(.{ .kind = .fragment });
            d.get(id).content = content;
        }
        return id;
    }

    fn cloneElement(b: *Builder, id: Id) Allocator.Error!Id {
        const src = b.node(id).*;
        const new = try b.doc.add(.{ .kind = .element, .ns = src.ns, .tag = src.tag, .name = src.name, .attrs = src.attrs, .html_point = src.html_point });
        if (src.ns == .html and src.tag == .template) {
            const content = try b.doc.add(.{ .kind = .fragment });
            b.node(new).content = content;
        }
        return new;
    }

    /// "Insert a foreign element" and "insert an HTML element".
    fn insertElement(b: *Builder, t: *const T, ns: Ns) Allocator.Error!Id {
        try b.flushText();
        const id = try b.createElement(t, ns);
        b.insertAt(id, b.place(none));
        try b.push(id);
        return id;
    }

    fn insertHtml(b: *Builder, t: *const T) Allocator.Error!Id {
        return b.insertElement(t, .html);
    }

    /// Inserts an HTML element for a start tag with no attributes.
    fn insertHtmlNamed(b: *Builder, tag: Tag) Allocator.Error!Id {
        const t: T = .{ .kind = .start, .tag = tag, .name = @tagName(tag) };
        return b.insertHtml(&t);
    }

    fn insertChars(b: *Builder, s: []const u8) Allocator.Error!void {
        if (s.len == 0) return;
        const loc = b.place(none);
        if (b.text.items.len > 0 and (loc.parent != b.text_at.parent or loc.ref != b.text_at.ref)) try b.flushText();
        if (b.node(loc.parent).kind == .document) return;
        if (b.text.items.len == 0) b.text_at = loc;
        try b.text.appendSlice(b.gpa, s);
    }

    /// "Flush pending text".
    fn flushText(b: *Builder) Allocator.Error!void {
        if (b.text.items.len == 0) return;
        const loc = b.text_at;
        const prev = if (loc.ref != none) b.node(loc.ref).prev else b.node(loc.parent).last;
        const a = b.doc.allocator();
        if (prev != none and b.node(prev).kind == .text) {
            try b.node(prev).data.appendSlice(a, b.text.items);
        } else {
            const id = try b.doc.add(.{ .kind = .text });
            try b.node(id).data.appendSlice(a, b.text.items);
            b.doc.insertBefore(loc.parent, id, loc.ref);
        }
        b.text.clearRetainingCapacity();
    }

    fn insertComment(b: *Builder, t: *const T, at: ?Loc) Allocator.Error!void {
        const loc = at orelse b.place(none);
        const id = try b.doc.add(.{ .kind = .comment });
        try b.node(id).data.appendSlice(b.doc.allocator(), t.text);
        b.doc.insertBefore(loc.parent, id, loc.ref);
    }

    fn insertPi(b: *Builder, t: *const T, at: ?Loc) Allocator.Error!void {
        const loc = at orelse b.place(none);
        const id = try b.doc.add(.{ .kind = .pi, .name = try b.doc.dupe(t.pi_target) });
        try b.node(id).data.appendSlice(b.doc.allocator(), t.text);
        b.doc.insertBefore(loc.parent, id, loc.ref);
    }

    fn docLoc() Loc {
        return .{ .parent = 0, .ref = none };
    }

    // 13.2.6.2

    fn genericText(b: *Builder, t: *const T, state: tk.State) Allocator.Error!void {
        _ = try b.insertHtml(t);
        b.tok.state = state;
        b.original = b.mode;
        b.mode = .text;
    }

    // 13.2.4.1

    fn resetMode(b: *Builder) void {
        var i = b.open.items().len;
        while (i > 0) {
            i -= 1;
            var id = b.open.items()[i];
            const last = i == 0;
            if (last and b.context != none) id = b.context;
            const n = b.node(id);
            if (n.ns == .html) switch (n.tag) {
                .td, .th => if (!last) {
                    b.mode = .in_cell;
                    return;
                },
                .tr => {
                    b.mode = .in_row;
                    return;
                },
                .tbody, .thead, .tfoot => {
                    b.mode = .in_table_body;
                    return;
                },
                .caption => {
                    b.mode = .in_caption;
                    return;
                },
                .colgroup => {
                    b.mode = .in_column_group;
                    return;
                },
                .table => {
                    b.mode = .in_table;
                    return;
                },
                .template => {
                    b.mode = b.templates.items[b.templates.items.len - 1];
                    return;
                },
                .head => if (!last) {
                    b.mode = .in_head;
                    return;
                },
                .body => {
                    b.mode = .in_body;
                    return;
                },
                .frameset => {
                    b.mode = .in_frameset;
                    return;
                },
                .html => {
                    b.mode = if (b.head == none) .before_head else .after_head;
                    return;
                },
                else => {},
            };
            if (last) {
                b.mode = .in_body;
                return;
            }
        }
    }

    // 13.2.6.4.1
    fn initial(b: *Builder, t: *T) Allocator.Error!bool {
        switch (t.kind) {
            .chars => if (t.ck == .ws) return false,
            .comment => {
                try b.insertComment(t, docLoc());
                return false;
            },
            .pi => {
                try b.insertPi(t, docLoc());
                return false;
            },
            .doctype => {
                const d = t.doctype;
                const name = d.name orelse "";
                if (!std.mem.eql(u8, name, "html") or d.public_id != null or (d.system_id != null and !std.mem.eql(u8, d.system_id.?, "about:legacy-compat"))) b.err("bad-doctype");
                const id = try b.doc.add(.{ .kind = .doctype, .name = try b.doc.dupe(name), .public_id = try b.doc.dupe(d.public_id orelse ""), .system_id = try b.doc.dupe(d.system_id orelse "") });
                b.doc.append(0, id);
                b.doc.quirks = quirksOf(d);
                b.mode = .before_html;
                return false;
            },
            else => {},
        }
        b.err("expected-doctype");
        b.doc.quirks = .quirks;
        b.mode = .before_html;
        return true;
    }

    // 13.2.6.4.2
    fn beforeHtml(b: *Builder, t: *T) Allocator.Error!bool {
        switch (t.kind) {
            .doctype => {
                b.err("unexpected-doctype");
                return false;
            },
            .comment => {
                try b.insertComment(t, docLoc());
                return false;
            },
            .pi => {
                try b.insertPi(t, docLoc());
                return false;
            },
            .chars => if (t.ck == .ws) return false,
            .start => if (t.tag == .html) {
                const id = try b.createElement(t, .html);
                b.insertAt(id, docLoc());
                try b.push(id);
                b.mode = .before_head;
                return false;
            },
            .end => if (!has(&.{ .head, .body, .html, .br }, t.tag)) {
                b.err("unexpected-end-tag");
                return false;
            },
            .eof => {},
        }
        const h: T = .{ .kind = .start, .tag = .html, .name = "html" };
        const id = try b.createElement(&h, .html);
        b.insertAt(id, docLoc());
        try b.push(id);
        b.mode = .before_head;
        return true;
    }

    // 13.2.6.4.3
    fn beforeHead(b: *Builder, t: *T) Allocator.Error!bool {
        switch (t.kind) {
            .chars => if (t.ck == .ws) return false,
            .comment => {
                try b.insertComment(t, null);
                return false;
            },
            .pi => {
                try b.insertPi(t, null);
                return false;
            },
            .doctype => {
                b.err("unexpected-doctype");
                return false;
            },
            .start => {
                if (t.tag == .html) return b.inBody(t);
                if (t.tag == .head) {
                    b.head = try b.insertHtml(t);
                    b.mode = .in_head;
                    return false;
                }
            },
            .end => if (!has(&.{ .head, .body, .html, .br }, t.tag)) {
                b.err("unexpected-end-tag");
                return false;
            },
            .eof => {},
        }
        b.head = try b.insertHtmlNamed(.head);
        b.mode = .in_head;
        return true;
    }

    // 13.2.6.4.4
    fn inHead(b: *Builder, t: *T) Allocator.Error!bool {
        switch (t.kind) {
            .chars => if (t.ck == .ws) {
                try b.insertChars(t.text);
                return false;
            },
            .comment => {
                try b.insertComment(t, null);
                return false;
            },
            .pi => {
                try b.insertPi(t, null);
                return false;
            },
            .doctype => {
                b.err("unexpected-doctype");
                return false;
            },
            .start => switch (t.tag) {
                .html => return b.inBody(t),
                .base, .basefont, .bgsound, .link, .meta => {
                    _ = try b.insertHtml(t);
                    b.pop();
                    b.ack = true;
                    return false;
                },
                .title => {
                    try b.genericText(t, .rcdata);
                    return false;
                },
                .noscript => {
                    if (b.opts.scripting) {
                        try b.genericText(t, .rawtext);
                    } else {
                        _ = try b.insertHtml(t);
                        b.mode = .in_head_noscript;
                    }
                    return false;
                },
                .noframes, .style => {
                    try b.genericText(t, .rawtext);
                    return false;
                },
                .script => {
                    try b.flushText();
                    const loc = b.place(none);
                    const id = try b.createElement(t, .html);
                    b.insertAt(id, loc);
                    try b.push(id);
                    b.tok.state = .script_data;
                    b.original = b.mode;
                    b.mode = .text;
                    return false;
                },
                .template => {
                    try b.pushMarker();
                    b.frameset_ok = false;
                    b.mode = .in_template;
                    try b.templates.append(b.gpa, .in_template);
                    const id = try b.createElement(t, .html);
                    const loc = b.place(none);
                    try b.push(id);
                    b.insertAt(id, loc);
                    return false;
                },
                .head => {
                    b.err("unexpected-start-tag");
                    return false;
                },
                else => {},
            },
            .end => switch (t.tag) {
                .head => {
                    b.pop();
                    b.mode = .after_head;
                    return false;
                },
                .body, .html, .br => {},
                .template => {
                    try b.endTemplate();
                    return false;
                },
                else => {
                    b.err("unexpected-end-tag");
                    return false;
                },
            },
            .eof => {},
        }
        b.pop();
        b.mode = .after_head;
        return true;
    }

    fn endTemplate(b: *Builder) Allocator.Error!void {
        if (!b.hasTemplate()) {
            b.err("unexpected-end-tag");
            return;
        }
        b.impliedEndTagsThoroughly();
        if (!b.isHtml(b.current(), .template)) b.err("unexpected-end-tag");
        b.popUntil(.template);
        b.clearAfeToMarker();
        _ = b.templates.pop();
        b.resetMode();
    }

    // 13.2.6.4.5
    fn inHeadNoscript(b: *Builder, t: *T) Allocator.Error!bool {
        switch (t.kind) {
            .doctype => {
                b.err("unexpected-doctype");
                return false;
            },
            .start => switch (t.tag) {
                .html => return b.inBody(t),
                .basefont, .bgsound, .link, .meta, .noframes, .style => return b.inHead(t),
                .head, .noscript => {
                    b.err("unexpected-start-tag");
                    return false;
                },
                else => {},
            },
            .end => switch (t.tag) {
                .noscript => {
                    b.pop();
                    b.mode = .in_head;
                    return false;
                },
                .br => {},
                else => {
                    b.err("unexpected-end-tag");
                    return false;
                },
            },
            .chars => if (t.ck == .ws) return b.inHead(t),
            .comment, .pi => return b.inHead(t),
            .eof => {},
        }
        // One error: the characters go back to "in head", and from there
        // out of the head, as one token each.
        b.err(if (t.kind == .chars) "unexpected-char-in-noscript" else "unexpected-token-in-noscript");
        b.pop();
        b.mode = .in_head;
        return true;
    }

    // 13.2.6.4.6
    fn afterHead(b: *Builder, t: *T) Allocator.Error!bool {
        switch (t.kind) {
            .chars => if (t.ck == .ws) {
                try b.insertChars(t.text);
                return false;
            },
            .comment => {
                try b.insertComment(t, null);
                return false;
            },
            .pi => {
                try b.insertPi(t, null);
                return false;
            },
            .doctype => {
                b.err("unexpected-doctype");
                return false;
            },
            .start => switch (t.tag) {
                .html => return b.inBody(t),
                .body => {
                    _ = try b.insertHtml(t);
                    b.frameset_ok = false;
                    b.mode = .in_body;
                    return false;
                },
                .frameset => {
                    _ = try b.insertHtml(t);
                    b.mode = .in_frameset;
                    return false;
                },
                .base, .basefont, .bgsound, .link, .meta, .noframes, .script, .style, .template, .title => {
                    b.err("unexpected-start-tag-after-head");
                    const head = b.head;
                    try b.push(head);
                    const r = try b.inHead(t);
                    try b.removeOpen(head);
                    return r;
                },
                .head => {
                    b.err("unexpected-start-tag");
                    return false;
                },
                else => {},
            },
            .end => switch (t.tag) {
                .template => return b.inHead(t),
                .body, .html, .br => {},
                else => {
                    b.err("unexpected-end-tag");
                    return false;
                },
            },
            .eof => {},
        }
        _ = try b.insertHtmlNamed(.body);
        b.frameset_ok = true;
        b.mode = .in_body;
        return true;
    }

    /// The elements that may stay open at the end of the body.
    fn checkOpenAtEnd(b: *Builder) void {
        for (b.open.items()) |id| {
            if (!b.isHtmlIn(id, &.{ .dd, .dt, .li, .optgroup, .option, .p, .rb, .rp, .rt, .rtc, .tbody, .td, .tfoot, .th, .thead, .tr, .body, .html })) {
                b.err("expected-closing-tag-but-got-eof");
                return;
            }
        }
    }

    fn closeP(b: *Builder) void {
        b.impliedEndTags(.p);
        if (!b.isHtml(b.current(), .p)) b.err("unexpected-end-tag");
        b.popUntil(.p);
    }

    fn closePInButtonScope(b: *Builder) void {
        if (b.inScope(.p, .button)) b.closeP();
    }

    fn addMissingAttrs(b: *Builder, id: Id, t: *const T) Allocator.Error!void {
        const n = b.node(id);
        var list: std.ArrayList(tree.Attr) = .empty;
        const a = b.doc.allocator();
        try list.appendSlice(a, n.attrs);
        for (t.attrs) |at| {
            if (b.doc.attr(id, at.name) != null) continue;
            try list.append(a, .{ .name = try b.doc.dupe(at.name), .value = try b.doc.dupe(at.value) });
        }
        b.node(id).attrs = list.items;
    }

    // 13.2.6.4.7
    fn inBody(b: *Builder, t: *T) Allocator.Error!bool {
        switch (t.kind) {
            .chars => switch (t.ck) {
                .nul => b.errChars("unexpected-null-character", t),
                .ws => {
                    try b.reconstructAfe();
                    try b.insertChars(t.text);
                },
                .other => {
                    try b.reconstructAfe();
                    try b.insertChars(t.text);
                    b.frameset_ok = false;
                },
            },
            .comment => try b.insertComment(t, null),
            .pi => try b.insertPi(t, null),
            .doctype => b.err("unexpected-doctype"),
            .start => return b.inBodyStart(t),
            .end => return b.inBodyEnd(t),
            .eof => {
                if (b.templates.items.len > 0) return b.inTemplate(t);
                b.checkOpenAtEnd();
                b.stopped = true;
            },
        }
        return false;
    }

    fn inBodyStart(b: *Builder, t: *T) Allocator.Error!bool {
        switch (t.tag) {
            .html => {
                b.err("unexpected-start-tag");
                if (!b.hasTemplate()) try b.addMissingAttrs(b.open.items()[0], t);
            },
            .base, .basefont, .bgsound, .link, .meta, .noframes, .script, .style, .template, .title => return b.inHead(t),
            .body => {
                b.err("unexpected-start-tag");
                if (b.open.items().len == 1 or !b.isHtml(b.open.items()[1], .body) or b.hasTemplate()) return false;
                b.frameset_ok = false;
                try b.addMissingAttrs(b.open.items()[1], t);
            },
            .frameset => {
                b.err("unexpected-start-tag");
                if (b.open.items().len == 1 or !b.isHtml(b.open.items()[1], .body)) return false;
                if (!b.frameset_ok) return false;
                b.doc.remove(b.open.items()[1]);
                b.open.popTo(1);
                _ = try b.insertHtml(t);
                b.mode = .in_frameset;
            },
            .address, .article, .aside, .blockquote, .center, .details, .dialog, .dir, .div, .dl, .fieldset, .figcaption, .figure, .footer, .header, .hgroup, .main, .menu, .nav, .ol, .p, .search, .section, .summary, .ul => {
                b.closePInButtonScope();
                _ = try b.insertHtml(t);
            },
            .h1, .h2, .h3, .h4, .h5, .h6 => {
                b.closePInButtonScope();
                if (b.isHtmlIn(b.current(), &.{ .h1, .h2, .h3, .h4, .h5, .h6 })) {
                    b.err("unexpected-start-tag");
                    b.pop();
                }
                _ = try b.insertHtml(t);
            },
            .pre, .listing => {
                b.closePInButtonScope();
                _ = try b.insertHtml(t);
                b.skip_lf = true;
                b.frameset_ok = false;
            },
            .form => {
                if (b.form != none and !b.inTemplateContents()) {
                    b.err("unexpected-start-tag");
                    return false;
                }
                b.closePInButtonScope();
                const id = try b.insertHtml(t);
                if (!b.inTemplateContents()) b.form = id;
            },
            .li, .dd, .dt => {
                b.frameset_ok = false;
                // The walk down the stack closes the first `li` (or `dd`
                // or `dt`) above the first special element other than
                // `address`, `div`, and `p`.
                if (b.open.itemToClose(if (t.tag == .li) &.{.li} else &.{ .dd, .dt })) |item| {
                    const c = b.node(item).tag;
                    b.impliedEndTags(c);
                    if (!b.isHtml(b.current(), c)) b.err("unexpected-start-tag");
                    b.popUntil(c);
                }
                b.closePInButtonScope();
                _ = try b.insertHtml(t);
            },
            .plaintext => {
                b.closePInButtonScope();
                _ = try b.insertHtml(t);
                b.tok.state = .plaintext;
            },
            .button => {
                if (b.inScope(.button, .default)) {
                    b.err("unexpected-start-tag");
                    b.impliedEndTags(.other);
                    b.popUntil(.button);
                }
                try b.reconstructAfe();
                _ = try b.insertHtml(t);
                b.frameset_ok = false;
            },
            .a => {
                var i = b.afe.items.len;
                var existing: Id = none;
                while (i > 0) {
                    i -= 1;
                    const e = b.afe.items[i];
                    if (e == none) break;
                    if (b.isHtml(e, .a)) {
                        existing = e;
                        break;
                    }
                }
                if (existing != none) {
                    b.err("unexpected-start-tag-implies-end-tag");
                    try b.adoptionAgency(t);
                    if (b.afeIndex(existing)) |k| _ = b.afe.orderedRemove(k);
                    try b.removeOpen(existing);
                }
                try b.reconstructAfe();
                const id = try b.insertHtml(t);
                try b.pushAfe(id);
            },
            .b, .big, .code, .em, .font, .i, .s, .small, .strike, .strong, .tt, .u => {
                try b.reconstructAfe();
                const id = try b.insertHtml(t);
                try b.pushAfe(id);
            },
            .nobr => {
                try b.reconstructAfe();
                if (b.inScope(.nobr, .default)) {
                    b.err("unexpected-start-tag-implies-end-tag");
                    try b.adoptionAgency(t);
                    try b.reconstructAfe();
                }
                const id = try b.insertHtml(t);
                try b.pushAfe(id);
            },
            .applet, .marquee, .object => {
                try b.reconstructAfe();
                _ = try b.insertHtml(t);
                try b.pushMarker();
                b.frameset_ok = false;
            },
            .table => {
                if (b.doc.quirks != .quirks) b.closePInButtonScope();
                _ = try b.insertHtml(t);
                b.frameset_ok = false;
                b.mode = .in_table;
            },
            .area, .br, .embed, .img, .keygen, .wbr => {
                try b.reconstructAfe();
                _ = try b.insertHtml(t);
                b.pop();
                b.ack = true;
                b.frameset_ok = false;
            },
            .input => {
                if (b.context != none and b.isHtml(b.context, .select)) {
                    b.err("unexpected-start-tag");
                    return false;
                }
                if (b.inScope(.select, .default)) {
                    b.err("unexpected-start-tag");
                    b.popUntil(.select);
                }
                try b.reconstructAfe();
                _ = try b.insertHtml(t);
                b.pop();
                b.ack = true;
                const ty = t.attr("type");
                if (ty == null or !std.ascii.eqlIgnoreCase(ty.?, "hidden")) b.frameset_ok = false;
            },
            .param, .source, .track => {
                _ = try b.insertHtml(t);
                b.pop();
                b.ack = true;
            },
            .hr => {
                b.closePInButtonScope();
                if (b.inScope(.select, .default)) {
                    b.impliedEndTags(.other);
                    if (b.inScope(.option, .default) or b.inScope(.optgroup, .default)) b.err("unexpected-start-tag");
                }
                _ = try b.insertHtml(t);
                b.pop();
                b.ack = true;
                b.frameset_ok = false;
            },
            .image => {
                b.err("unexpected-start-tag-treated-as");
                t.tag = .img;
                t.name = "img";
                return true;
            },
            .textarea => {
                _ = try b.insertHtml(t);
                b.skip_lf = true;
                b.tok.state = .rcdata;
                b.original = b.mode;
                b.frameset_ok = false;
                b.mode = .text;
            },
            .xmp => {
                b.closePInButtonScope();
                try b.reconstructAfe();
                b.frameset_ok = false;
                try b.genericText(t, .rawtext);
            },
            .iframe => {
                b.frameset_ok = false;
                try b.genericText(t, .rawtext);
            },
            .noembed => try b.genericText(t, .rawtext),
            .noscript => if (b.opts.scripting) try b.genericText(t, .rawtext) else return b.anyOtherStart(t),
            .select => {
                if (b.context != none and b.isHtml(b.context, .select)) {
                    b.err("unexpected-start-tag");
                } else if (b.inScope(.select, .default)) {
                    b.err("unexpected-start-tag");
                    b.popUntil(.select);
                } else {
                    try b.reconstructAfe();
                    _ = try b.insertHtml(t);
                    b.frameset_ok = false;
                }
            },
            .option => {
                if (b.inScope(.select, .default)) {
                    b.impliedEndTags(.optgroup);
                    if (b.inScope(.option, .default)) b.err("unexpected-start-tag");
                } else if (b.isHtml(b.current(), .option)) {
                    b.pop();
                }
                try b.reconstructAfe();
                _ = try b.insertHtml(t);
            },
            .optgroup => {
                if (b.inScope(.select, .default)) {
                    b.impliedEndTags(.other);
                    if (b.inScope(.option, .default) or b.inScope(.optgroup, .default)) b.err("unexpected-start-tag");
                } else if (b.isHtml(b.current(), .option)) {
                    b.pop();
                }
                try b.reconstructAfe();
                _ = try b.insertHtml(t);
            },
            .rb, .rtc => {
                if (b.inScope(.ruby, .default)) {
                    b.impliedEndTags(.other);
                    if (!b.isHtml(b.current(), .ruby)) b.err("unexpected-start-tag");
                }
                _ = try b.insertHtml(t);
            },
            .rp, .rt => {
                if (b.inScope(.ruby, .default)) {
                    b.impliedEndTags(.rtc);
                    if (!b.isHtml(b.current(), .rtc) and !b.isHtml(b.current(), .ruby)) b.err("unexpected-start-tag");
                }
                _ = try b.insertHtml(t);
            },
            .math, .svg => {
                try b.reconstructAfe();
                _ = try b.insertElement(t, if (t.tag == .math) .mathml else .svg);
                if (t.self_closing) {
                    b.pop();
                    b.ack = true;
                }
            },
            .caption, .col, .colgroup, .frame, .head, .tbody, .td, .tfoot, .th, .thead, .tr => b.err("unexpected-start-tag-ignored"),
            else => return b.anyOtherStart(t),
        }
        return false;
    }

    fn anyOtherStart(b: *Builder, t: *T) Allocator.Error!bool {
        try b.reconstructAfe();
        _ = try b.insertHtml(t);
        return false;
    }

    fn inBodyEnd(b: *Builder, t: *T) Allocator.Error!bool {
        switch (t.tag) {
            .template => return b.inHead(t),
            .body, .html => {
                if (!b.inScope(.body, .default)) {
                    b.err("unexpected-end-tag");
                    return false;
                }
                b.checkOpenAtEnd();
                b.mode = .after_body;
                return t.tag == .html;
            },
            .address, .article, .aside, .blockquote, .button, .center, .details, .dialog, .dir, .div, .dl, .fieldset, .figcaption, .figure, .footer, .header, .hgroup, .listing, .main, .menu, .nav, .ol, .pre, .search, .section, .select, .summary, .ul => {
                if (!b.inScope(t.tag, .default)) {
                    b.err("unexpected-end-tag");
                    return false;
                }
                b.impliedEndTags(.other);
                if (!b.isHtml(b.current(), t.tag)) b.err("end-tag-too-early");
                b.popUntil(t.tag);
            },
            .form => {
                if (!b.inTemplateContents()) {
                    const f = b.form;
                    b.form = none;
                    if (f == none or !b.nodeInScope(f, .default)) {
                        b.err("unexpected-end-tag");
                        return false;
                    }
                    b.impliedEndTags(.other);
                    if (b.current() != f) b.err("end-tag-too-early");
                    try b.removeOpen(f);
                } else {
                    if (!b.inScope(.form, .default)) {
                        b.err("unexpected-end-tag");
                        return false;
                    }
                    b.impliedEndTags(.other);
                    if (!b.isHtml(b.current(), .form)) b.err("end-tag-too-early");
                    b.popUntil(.form);
                }
            },
            .p => {
                if (!b.inScope(.p, .button)) {
                    b.err("unexpected-end-tag");
                    _ = try b.insertHtmlNamed(.p);
                }
                b.closeP();
            },
            .li => {
                if (!b.inScope(.li, .list_item)) {
                    b.err("unexpected-end-tag");
                    return false;
                }
                b.impliedEndTags(.li);
                if (!b.isHtml(b.current(), .li)) b.err("end-tag-too-early");
                b.popUntil(.li);
            },
            .dd, .dt => {
                if (!b.inScope(t.tag, .default)) {
                    b.err("unexpected-end-tag");
                    return false;
                }
                b.impliedEndTags(t.tag);
                if (!b.isHtml(b.current(), t.tag)) b.err("end-tag-too-early");
                b.popUntil(t.tag);
            },
            .h1, .h2, .h3, .h4, .h5, .h6 => {
                const hs = [_]Tag{ .h1, .h2, .h3, .h4, .h5, .h6 };
                if (!b.inScopeAny(&hs, .default)) {
                    b.err("unexpected-end-tag");
                    return false;
                }
                b.impliedEndTags(.other);
                if (!b.isHtml(b.current(), t.tag)) b.err("end-tag-too-early");
                b.popUntilIn(&hs);
            },
            .a, .b, .big, .code, .em, .font, .i, .nobr, .s, .small, .strike, .strong, .tt, .u => try b.adoptionAgency(t),
            .applet, .marquee, .object => {
                if (!b.inScope(t.tag, .default)) {
                    b.err("unexpected-end-tag");
                    return false;
                }
                b.impliedEndTags(.other);
                if (!b.isHtml(b.current(), t.tag)) b.err("end-tag-too-early");
                b.popUntil(t.tag);
                b.clearAfeToMarker();
            },
            .br => {
                b.err("unexpected-end-tag-treated-as");
                var s: T = .{ .kind = .start, .tag = .br, .name = "br" };
                const ack = b.ack;
                _ = try b.inBodyStart(&s);
                b.ack = ack;
            },
            else => b.anyOtherEnd(t),
        }
        return false;
    }

    /// The "any other end tag" entry of "in body".
    fn anyOtherEnd(b: *Builder, t: *const T) void {
        const id = b.open.endTagTarget(t.tag, t.name) orelse {
            b.err("unexpected-end-tag");
            return;
        };
        b.impliedEndTagsExceptName(t.name);
        if (id != b.current()) b.err("unexpected-end-tag");
        b.popUntilNode(id);
    }

    fn impliedEndTagsExceptName(b: *Builder, name: []const u8) void {
        while (b.open.items().len > 0) {
            const c = b.current();
            if (!b.isHtmlIn(c, &.{ .dd, .dt, .li, .optgroup, .option, .p, .rb, .rp, .rt, .rtc })) return;
            if (std.mem.eql(u8, b.node(c).name, name)) return;
            b.pop();
        }
    }

    /// The adoption agency algorithm.
    fn adoptionAgency(b: *Builder, t: *const T) Allocator.Error!void {
        const subject = t.tag;
        const cur = b.current();
        if (b.isHtml(cur, subject) and b.afeIndex(cur) == null) {
            b.pop();
            return;
        }
        var outer: usize = 0;
        while (outer < 8) : (outer += 1) {
            // The formatting element.
            var fe: Id = none;
            var i = b.afe.items.len;
            while (i > 0) {
                i -= 1;
                const e = b.afe.items[i];
                if (e == none) break;
                if (b.isHtml(e, subject)) {
                    fe = e;
                    break;
                }
            }
            if (fe == none) return b.anyOtherEnd(t);
            const fe_open = b.openIndex(fe) orelse {
                b.err("adoption-agency-1.2");
                _ = b.afe.orderedRemove(b.afeIndex(fe).?);
                return;
            };
            if (!b.nodeInScope(fe, .default)) {
                b.err("adoption-agency-4.4");
                return;
            }
            if (fe != b.current()) b.err("adoption-agency-1.3");
            // The furthest block.
            var fb: Id = none;
            var k = fe_open + 1;
            while (k < b.open.items().len) : (k += 1) {
                if (b.isSpecial(b.open.items()[k])) {
                    fb = b.open.items()[k];
                    break;
                }
            }
            if (fb == none) {
                b.popUntilNode(fe);
                _ = b.afe.orderedRemove(b.afeIndex(fe).?);
                return;
            }
            const common = b.open.items()[fe_open - 1];
            var bookmark = b.afeIndex(fe).?;
            var bookmark_moved = false;
            var last = fb;
            var node_i = b.openIndex(fb).?;
            // The edits of the stack below are from `fe_open` up.
            const list = b.open.edit(fe_open);
            var inner: usize = 0;
            while (true) {
                inner += 1;
                node_i -= 1;
                var nd = list.items[node_i];
                if (nd == fe) break;
                var ai = b.afeIndex(nd);
                if (inner > 3 and ai != null) {
                    _ = b.afe.orderedRemove(ai.?);
                    if (ai.? < bookmark) bookmark -= 1;
                    ai = null;
                }
                if (ai == null) {
                    _ = list.orderedRemove(node_i);
                    continue;
                }
                const new = try b.cloneElement(nd);
                b.afe.items[ai.?] = new;
                list.items[node_i] = new;
                nd = new;
                if (!bookmark_moved) {
                    bookmark = ai.? + 1;
                    bookmark_moved = true;
                }
                b.doc.remove(last);
                b.doc.append(nd, last);
                last = nd;
            }
            b.doc.remove(last);
            const loc = b.place(common);
            if (!(b.node(loc.parent).kind == .document and b.hasElementChild(loc.parent))) {
                b.doc.insertBefore(loc.parent, last, loc.ref);
            }
            const new = try b.cloneElement(fe);
            b.doc.moveChildren(fb, new);
            b.doc.append(fb, new);
            const fi = b.afeIndex(fe).?;
            _ = b.afe.orderedRemove(fi);
            if (bookmark > fi) bookmark -= 1;
            try b.afe.insert(b.gpa, bookmark, new);
            _ = list.orderedRemove(std.mem.indexOfScalarPos(Id, list.items, fe_open, fe).?);
            try list.insert(b.gpa, std.mem.indexOfScalarPos(Id, list.items, fe_open, fb).? + 1, new);
            try b.open.endEdit(b.gpa, fe_open);
        }
    }

    // 13.2.6.4.8
    fn textMode(b: *Builder, t: *T) Allocator.Error!bool {
        switch (t.kind) {
            .chars => try b.insertChars(t.text),
            .eof => {
                b.err("eof-in-text");
                b.pop();
                b.mode = b.original;
                return true;
            },
            .end => {
                b.pop();
                b.mode = b.original;
            },
            else => {},
        }
        return false;
    }

    // 13.2.6.4.9
    fn inTable(b: *Builder, t: *T) Allocator.Error!bool {
        switch (t.kind) {
            .chars => if (b.isHtmlIn(b.current(), &.{ .table, .tbody, .template, .tfoot, .thead, .tr })) {
                b.table_text.clearRetainingCapacity();
                b.table_text_other = false;
                b.original = b.mode;
                b.mode = .in_table_text;
                return true;
            },
            .comment => {
                try b.insertComment(t, null);
                return false;
            },
            .pi => {
                try b.insertPi(t, null);
                return false;
            },
            .doctype => {
                b.err("unexpected-doctype");
                return false;
            },
            .start => switch (t.tag) {
                .caption => {
                    b.clearToTable();
                    try b.pushMarker();
                    _ = try b.insertHtml(t);
                    b.mode = .in_caption;
                    return false;
                },
                .colgroup => {
                    b.clearToTable();
                    _ = try b.insertHtml(t);
                    b.mode = .in_column_group;
                    return false;
                },
                .col => {
                    b.clearToTable();
                    _ = try b.insertHtmlNamed(.colgroup);
                    b.mode = .in_column_group;
                    return true;
                },
                .tbody, .tfoot, .thead => {
                    b.clearToTable();
                    _ = try b.insertHtml(t);
                    b.mode = .in_table_body;
                    return false;
                },
                .td, .th, .tr => {
                    b.clearToTable();
                    _ = try b.insertHtmlNamed(.tbody);
                    b.mode = .in_table_body;
                    return true;
                },
                .table => {
                    b.err("unexpected-start-tag-implies-end-tag");
                    if (!b.inScope(.table, .table)) return false;
                    b.popUntil(.table);
                    b.resetMode();
                    return true;
                },
                .style, .script, .template => return b.inHead(t),
                .input => {
                    const ty = t.attr("type");
                    if (ty != null and std.ascii.eqlIgnoreCase(ty.?, "hidden")) {
                        b.err("unexpected-hidden-input-in-table");
                        _ = try b.insertHtml(t);
                        b.pop();
                        b.ack = true;
                        return false;
                    }
                },
                .form => {
                    b.err("unexpected-form-in-table");
                    if (b.form != none and !b.inTemplateContents()) return false;
                    const id = try b.insertHtml(t);
                    if (!b.inTemplateContents()) b.form = id;
                    b.pop();
                    return false;
                },
                else => {},
            },
            .end => switch (t.tag) {
                .table => {
                    if (!b.inScope(.table, .table)) {
                        b.err("unexpected-end-tag");
                        return false;
                    }
                    b.popUntil(.table);
                    b.resetMode();
                    return false;
                },
                .body, .caption, .col, .colgroup, .html, .tbody, .td, .tfoot, .th, .thead, .tr => {
                    b.err("unexpected-end-tag");
                    return false;
                },
                .template => return b.inHead(t),
                else => {},
            },
            .eof => return b.inBody(t),
        }
        if (t.kind == .chars) b.errChars("foster-parenting-character", t) else b.err("unexpected-token-in-table");
        b.foster = true;
        defer b.foster = false;
        return b.inBody(t);
    }

    fn clearToTable(b: *Builder) void {
        while (!b.isHtmlIn(b.current(), &.{ .table, .template, .html })) b.pop();
    }

    fn clearToTableBody(b: *Builder) void {
        while (!b.isHtmlIn(b.current(), &.{ .tbody, .tfoot, .thead, .template, .html })) b.pop();
    }

    fn clearToTableRow(b: *Builder) void {
        while (!b.isHtmlIn(b.current(), &.{ .tr, .template, .html })) b.pop();
    }

    // 13.2.6.4.10
    fn inTableText(b: *Builder, t: *T) Allocator.Error!bool {
        if (t.kind == .chars) {
            if (t.ck == .nul) {
                b.errChars("unexpected-null-character", t);
            } else {
                if (t.ck == .other) b.table_text_other = true;
                try b.table_text.appendSlice(b.gpa, t.text);
            }
            return false;
        }
        if (b.table_text_other) {
            // The pending characters go through the anything-else entry of
            // "in table", with foster parenting.
            const s = try b.gpa.dupe(u8, b.table_text.items);
            defer b.gpa.free(s);
            b.foster = true;
            defer b.foster = false;
            var i: usize = 0;
            while (i < s.len) {
                const ck: CharKind = if (isWs(s[i])) .ws else .other;
                var j = i + 1;
                while (j < s.len and (if (isWs(s[j])) CharKind.ws else CharKind.other) == ck) j += 1;
                var p: T = .{ .kind = .chars, .text = s[i..j], .ck = ck };
                b.errChars("foster-parenting-character", &p);
                _ = try b.inBody(&p);
                i = j;
            }
        } else {
            try b.insertChars(b.table_text.items);
        }
        try b.flushText();
        b.mode = b.original;
        return true;
    }

    // 13.2.6.4.11
    fn inCaption(b: *Builder, t: *T) Allocator.Error!bool {
        if (t.isEnd(.caption) or t.startIn(&.{ .caption, .col, .colgroup, .tbody, .td, .tfoot, .th, .thead, .tr }) or t.isEnd(.table)) {
            if (!b.inScope(.caption, .table)) {
                b.err("unexpected-end-tag");
                return false;
            }
            b.impliedEndTags(.other);
            if (!b.isHtml(b.current(), .caption)) b.err("end-tag-too-early");
            b.popUntil(.caption);
            b.clearAfeToMarker();
            b.mode = .in_table;
            return !t.isEnd(.caption);
        }
        if (t.endIn(&.{ .body, .col, .colgroup, .html, .tbody, .td, .tfoot, .th, .thead, .tr })) {
            b.err("unexpected-end-tag");
            return false;
        }
        return b.inBody(t);
    }

    // 13.2.6.4.12
    fn inColumnGroup(b: *Builder, t: *T) Allocator.Error!bool {
        switch (t.kind) {
            .chars => if (t.ck == .ws) {
                try b.insertChars(t.text);
                return false;
            },
            .comment => {
                try b.insertComment(t, null);
                return false;
            },
            .pi => {
                try b.insertPi(t, null);
                return false;
            },
            .doctype => {
                b.err("unexpected-doctype");
                return false;
            },
            .start => switch (t.tag) {
                .html => return b.inBody(t),
                .col => {
                    _ = try b.insertHtml(t);
                    b.pop();
                    b.ack = true;
                    return false;
                },
                .template => return b.inHead(t),
                else => {},
            },
            .end => switch (t.tag) {
                .colgroup => {
                    if (!b.isHtml(b.current(), .colgroup)) {
                        b.err("unexpected-end-tag");
                        return false;
                    }
                    b.pop();
                    b.mode = .in_table;
                    return false;
                },
                .col => {
                    b.err("unexpected-end-tag");
                    return false;
                },
                .template => return b.inHead(t),
                else => {},
            },
            .eof => return b.inBody(t),
        }
        if (!b.isHtml(b.current(), .colgroup)) {
            if (t.kind == .chars) b.errChars("unexpected-char-in-colgroup", t) else b.err("unexpected-token-in-colgroup");
            return false;
        }
        b.pop();
        b.mode = .in_table;
        return true;
    }

    // 13.2.6.4.13
    fn inTableBody(b: *Builder, t: *T) Allocator.Error!bool {
        if (t.isStart(.tr)) {
            b.clearToTableBody();
            _ = try b.insertHtml(t);
            b.mode = .in_row;
            return false;
        }
        if (t.startIn(&.{ .th, .td })) {
            b.err("unexpected-cell-in-table-body");
            b.clearToTableBody();
            _ = try b.insertHtmlNamed(.tr);
            b.mode = .in_row;
            return true;
        }
        if (t.endIn(&.{ .tbody, .tfoot, .thead })) {
            if (!b.inScope(t.tag, .table)) {
                b.err("unexpected-end-tag");
                return false;
            }
            b.clearToTableBody();
            b.pop();
            b.mode = .in_table;
            return false;
        }
        if (t.startIn(&.{ .caption, .col, .colgroup, .tbody, .tfoot, .thead }) or t.isEnd(.table)) {
            if (!b.inScopeAny(&.{ .tbody, .thead, .tfoot }, .table)) {
                b.err("unexpected-token");
                return false;
            }
            b.clearToTableBody();
            b.pop();
            b.mode = .in_table;
            return true;
        }
        if (t.endIn(&.{ .body, .caption, .col, .colgroup, .html, .td, .th, .tr })) {
            b.err("unexpected-end-tag");
            return false;
        }
        return b.inTable(t);
    }

    // 13.2.6.4.14
    fn inRow(b: *Builder, t: *T) Allocator.Error!bool {
        if (t.startIn(&.{ .th, .td })) {
            b.clearToTableRow();
            _ = try b.insertHtml(t);
            b.mode = .in_cell;
            try b.pushMarker();
            return false;
        }
        if (t.isEnd(.tr)) {
            if (!b.inScope(.tr, .table)) {
                b.err("unexpected-end-tag");
                return false;
            }
            b.clearToTableRow();
            b.pop();
            b.mode = .in_table_body;
            return false;
        }
        if (t.startIn(&.{ .caption, .col, .colgroup, .tbody, .tfoot, .thead, .tr }) or t.isEnd(.table)) {
            if (!b.inScope(.tr, .table)) {
                b.err("unexpected-token");
                return false;
            }
            b.clearToTableRow();
            b.pop();
            b.mode = .in_table_body;
            return true;
        }
        if (t.endIn(&.{ .tbody, .tfoot, .thead })) {
            if (!b.inScope(t.tag, .table)) {
                b.err("unexpected-end-tag");
                return false;
            }
            if (!b.inScope(.tr, .table)) return false;
            b.clearToTableRow();
            b.pop();
            b.mode = .in_table_body;
            return true;
        }
        if (t.endIn(&.{ .body, .caption, .col, .colgroup, .html, .td, .th })) {
            b.err("unexpected-end-tag");
            return false;
        }
        return b.inTable(t);
    }

    // 13.2.6.4.15
    fn inCell(b: *Builder, t: *T) Allocator.Error!bool {
        if (t.endIn(&.{ .td, .th })) {
            if (!b.inScope(t.tag, .table)) {
                b.err("unexpected-end-tag");
                return false;
            }
            b.impliedEndTags(.other);
            if (!b.isHtml(b.current(), t.tag)) b.err("end-tag-too-early");
            b.popUntil(t.tag);
            b.clearAfeToMarker();
            b.mode = .in_row;
            return false;
        }
        if (t.startIn(&.{ .caption, .col, .colgroup, .tbody, .td, .tfoot, .th, .thead, .tr })) {
            if (!b.inScopeAny(&.{ .td, .th }, .table)) {
                // Only in the fragment case.
                b.err("unexpected-start-tag");
                return false;
            }
            b.closeCell();
            return true;
        }
        if (t.endIn(&.{ .body, .caption, .col, .colgroup, .html })) {
            b.err("unexpected-end-tag");
            return false;
        }
        if (t.endIn(&.{ .table, .tbody, .tfoot, .thead, .tr })) {
            if (!b.inScope(t.tag, .table)) {
                b.err("unexpected-end-tag");
                return false;
            }
            b.closeCell();
            return true;
        }
        return b.inBody(t);
    }

    fn closeCell(b: *Builder) void {
        b.impliedEndTags(.other);
        if (!b.isHtmlIn(b.current(), &.{ .td, .th })) b.err("end-tag-too-early");
        b.popUntilIn(&.{ .td, .th });
        b.clearAfeToMarker();
        b.mode = .in_row;
    }

    // 13.2.6.4.16
    fn inTemplate(b: *Builder, t: *T) Allocator.Error!bool {
        switch (t.kind) {
            .chars, .comment, .pi, .doctype => return b.inBody(t),
            .start => {
                const next: Mode = switch (t.tag) {
                    .base, .basefont, .bgsound, .link, .meta, .noframes, .script, .style, .template, .title => return b.inHead(t),
                    .caption, .colgroup, .tbody, .tfoot, .thead => .in_table,
                    .col => .in_column_group,
                    .tr => .in_table_body,
                    .td, .th => .in_row,
                    else => .in_body,
                };
                _ = b.templates.pop();
                try b.templates.append(b.gpa, next);
                b.mode = next;
                return true;
            },
            .end => {
                if (t.tag == .template) return b.inHead(t);
                b.err("unexpected-end-tag");
                return false;
            },
            .eof => {
                if (!b.hasTemplate()) {
                    b.stopped = true;
                    return false;
                }
                b.err("eof-in-template");
                b.popUntil(.template);
                b.clearAfeToMarker();
                _ = b.templates.pop();
                b.resetMode();
                return true;
            },
        }
    }

    // 13.2.6.4.17
    fn afterBody(b: *Builder, t: *T) Allocator.Error!bool {
        switch (t.kind) {
            .chars => if (t.ck == .ws) return b.inBody(t),
            .comment => {
                try b.insertComment(t, .{ .parent = b.open.items()[0], .ref = none });
                return false;
            },
            .pi => {
                try b.insertPi(t, .{ .parent = b.open.items()[0], .ref = none });
                return false;
            },
            .doctype => {
                b.err("unexpected-doctype");
                return false;
            },
            .start => if (t.tag == .html) return b.inBody(t),
            .end => if (t.tag == .html) {
                if (b.context != none) {
                    b.err("unexpected-end-tag");
                } else {
                    b.mode = .after_after_body;
                }
                return false;
            },
            .eof => {
                b.stopped = true;
                return false;
            },
        }
        if (t.kind == .chars) b.errChars("unexpected-char-after-body", t) else b.err("unexpected-token-after-body");
        b.mode = .in_body;
        return true;
    }

    // 13.2.6.4.18
    fn inFrameset(b: *Builder, t: *T) Allocator.Error!bool {
        switch (t.kind) {
            .chars => if (t.ck == .ws) {
                try b.insertChars(t.text);
                return false;
            },
            .comment => {
                try b.insertComment(t, null);
                return false;
            },
            .pi => {
                try b.insertPi(t, null);
                return false;
            },
            .doctype => {
                b.err("unexpected-doctype");
                return false;
            },
            .start => switch (t.tag) {
                .html => return b.inBody(t),
                .frameset => {
                    _ = try b.insertHtml(t);
                    return false;
                },
                .frame => {
                    _ = try b.insertHtml(t);
                    b.pop();
                    b.ack = true;
                    return false;
                },
                .noframes => return b.inHead(t),
                else => {},
            },
            .end => if (t.tag == .frameset) {
                if (b.current() == b.open.items()[0]) {
                    b.err("unexpected-end-tag");
                    return false;
                }
                b.pop();
                if (b.context == none and !b.isHtml(b.current(), .frameset)) b.mode = .after_frameset;
                return false;
            },
            .eof => {
                if (b.current() != b.open.items()[0]) b.err("eof-in-frameset");
                b.stopped = true;
                return false;
            },
        }
        if (t.kind == .chars) b.errChars("unexpected-char-in-frameset", t) else b.err("unexpected-token-in-frameset");
        return false;
    }

    // 13.2.6.4.19
    fn afterFrameset(b: *Builder, t: *T) Allocator.Error!bool {
        switch (t.kind) {
            .chars => if (t.ck == .ws) {
                try b.insertChars(t.text);
                return false;
            },
            .comment => {
                try b.insertComment(t, null);
                return false;
            },
            .pi => {
                try b.insertPi(t, null);
                return false;
            },
            .doctype => {
                b.err("unexpected-doctype");
                return false;
            },
            .start => switch (t.tag) {
                .html => return b.inBody(t),
                .noframes => return b.inHead(t),
                else => {},
            },
            .end => if (t.tag == .html) {
                b.mode = .after_after_frameset;
                return false;
            },
            .eof => {
                b.stopped = true;
                return false;
            },
        }
        if (t.kind == .chars) b.errChars("unexpected-char-after-frameset", t) else b.err("unexpected-token-after-frameset");
        return false;
    }

    // 13.2.6.4.20
    fn afterAfterBody(b: *Builder, t: *T) Allocator.Error!bool {
        switch (t.kind) {
            .comment => {
                try b.insertComment(t, docLoc());
                return false;
            },
            .pi => {
                try b.insertPi(t, docLoc());
                return false;
            },
            .doctype => return b.inBody(t),
            .chars => if (t.ck == .ws) return b.inBody(t),
            .start => if (t.tag == .html) return b.inBody(t),
            .eof => {
                b.stopped = true;
                return false;
            },
            .end => {},
        }
        if (t.kind == .chars) b.errChars("unexpected-char-after-body", t) else b.err("unexpected-token-after-body");
        b.mode = .in_body;
        return true;
    }

    // 13.2.6.4.21
    fn afterAfterFrameset(b: *Builder, t: *T) Allocator.Error!bool {
        switch (t.kind) {
            .comment => {
                try b.insertComment(t, docLoc());
                return false;
            },
            .pi => {
                try b.insertPi(t, docLoc());
                return false;
            },
            .doctype => return b.inBody(t),
            .chars => if (t.ck == .ws) return b.inBody(t),
            .start => {
                if (t.tag == .html) return b.inBody(t);
                if (t.tag == .noframes) return b.inHead(t);
            },
            .eof => {
                b.stopped = true;
                return false;
            },
            .end => {},
        }
        if (t.kind == .chars) b.errChars("unexpected-char-after-frameset", t) else b.err("unexpected-token-after-frameset");
        return false;
    }

    // 13.2.6.5
    fn foreignContent(b: *Builder, t: *T) Allocator.Error!bool {
        switch (t.kind) {
            .chars => switch (t.ck) {
                .nul => {
                    b.errChars("unexpected-null-character", t);
                    for (0..t.text.len) |_| try b.insertChars("\xef\xbf\xbd");
                },
                .ws => try b.insertChars(t.text),
                .other => {
                    try b.insertChars(t.text);
                    b.frameset_ok = false;
                },
            },
            .comment => try b.insertComment(t, null),
            .pi => try b.insertPi(t, null),
            .doctype => b.err("unexpected-doctype"),
            .start => {
                const breakout = has(&breakout_tags, t.tag) or
                    (t.tag == .font and (t.attr("color") != null or t.attr("face") != null or t.attr("size") != null));
                if (breakout) return b.breakOut(t);
                const ns = b.node(b.adjustedCurrent()).ns;
                _ = try b.insertElement(t, ns);
                if (t.self_closing) {
                    b.ack = true;
                    b.pop();
                }
            },
            .end => {
                if (t.tag == .br or t.tag == .p) return b.breakOut(t);
                const cur = b.current();
                if (t.tag == .script and b.node(cur).ns == .svg and std.mem.eql(u8, b.node(cur).name, "script")) {
                    b.pop();
                    return false;
                }
                var i = b.open.items().len - 1;
                if (!std.ascii.eqlIgnoreCase(b.node(b.open.items()[i]).name, t.name)) b.err("unexpected-end-tag");
                while (true) {
                    if (i == 0) return false;
                    const id = b.open.items()[i];
                    if (std.ascii.eqlIgnoreCase(b.node(id).name, t.name)) {
                        b.popUntilNode(id);
                        return false;
                    }
                    i -= 1;
                    if (b.node(b.open.items()[i]).ns == .html) return b.step(b.mode, t);
                }
            },
            .eof => unreachable,
        }
        return false;
    }

    fn breakOut(b: *Builder, t: *T) Allocator.Error!bool {
        b.err("unexpected-html-element-in-foreign-content");
        while (true) {
            const n = b.node(b.current());
            if (isMathTextPoint(n) or isHtmlPoint(n) or n.ns == .html) break;
            b.pop();
        }
        return b.step(b.mode, t);
    }
};

const breakout_tags = [_]Tag{
    .b,   .big,  .blockquote, .body,   .br,      .center, .code,   .dd,   .div, .dl,
    .dt,  .em,   .embed,      .h1,     .h2,      .h3,     .h4,     .h5,   .h6,  .head,
    .hr,  .i,    .img,        .li,     .listing, .menu,   .meta,   .nobr, .ol,  .p,
    .pre, .ruby, .s,          .small,  .span,    .strong, .strike, .sub,  .sup, .table,
    .tt,  .u,    .ul,         .@"var",
};

fn isMathTextPoint(n: *const tree.Node) bool {
    return n.kind == .element and n.ns == .mathml and has(&.{ .mi, .mo, .mn, .ms, .mtext }, n.tag);
}

fn isHtmlPoint(n: *const tree.Node) bool {
    if (n.kind != .element) return false;
    if (n.ns == .mathml) return n.tag == .annotation_xml and n.html_point;
    if (n.ns == .svg) return has(&.{ .foreignobject, .desc, .title }, n.tag);
    return false;
}

/// The quirks mode of a DOCTYPE token (13.2.6.4.1).
fn quirksOf(d: tk.Doctype) tree.Quirks {
    if (d.force_quirks) return .quirks;
    if (d.name == null or !std.mem.eql(u8, d.name.?, "html")) return .quirks;
    const pub_id = d.public_id;
    const sys = d.system_id;
    if (pub_id) |p| {
        for (quirks_public_exact) |q| if (std.ascii.eqlIgnoreCase(p, q)) return .quirks;
        for (quirks_public_prefix) |q| if (startsWithIgnoreCase(p, q)) return .quirks;
        if (sys == null) {
            if (startsWithIgnoreCase(p, "-//W3C//DTD HTML 4.01 Frameset//") or startsWithIgnoreCase(p, "-//W3C//DTD HTML 4.01 Transitional//")) return .quirks;
        }
    }
    if (sys) |s| if (std.ascii.eqlIgnoreCase(s, "http://www.ibm.com/data/dtd/v11/ibmxhtml1-transitional.dtd")) return .quirks;
    if (pub_id) |p| {
        if (startsWithIgnoreCase(p, "-//W3C//DTD XHTML 1.0 Frameset//") or startsWithIgnoreCase(p, "-//W3C//DTD XHTML 1.0 Transitional//")) return .limited_quirks;
        if (sys != null) {
            if (startsWithIgnoreCase(p, "-//W3C//DTD HTML 4.01 Frameset//") or startsWithIgnoreCase(p, "-//W3C//DTD HTML 4.01 Transitional//")) return .limited_quirks;
        }
    }
    return .no_quirks;
}

fn startsWithIgnoreCase(s: []const u8, prefix: []const u8) bool {
    return s.len >= prefix.len and std.ascii.eqlIgnoreCase(s[0..prefix.len], prefix);
}

const quirks_public_exact = [_][]const u8{
    "-//W3O//DTD W3 HTML Strict 3.0//EN//",
    "-/W3C/DTD HTML 4.0 Transitional/EN",
    "HTML",
};

const quirks_public_prefix = [_][]const u8{
    "+//Silmaril//dtd html Pro v0r11 19970101//",
    "-//AS//DTD HTML 3.0 asWedit + extensions//",
    "-//AdvaSoft Ltd//DTD HTML 3.0 asWedit + extensions//",
    "-//IETF//DTD HTML 2.0 Level 1//",
    "-//IETF//DTD HTML 2.0 Level 2//",
    "-//IETF//DTD HTML 2.0 Strict Level 1//",
    "-//IETF//DTD HTML 2.0 Strict Level 2//",
    "-//IETF//DTD HTML 2.0 Strict//",
    "-//IETF//DTD HTML 2.0//",
    "-//IETF//DTD HTML 2.1E//",
    "-//IETF//DTD HTML 3.0//",
    "-//IETF//DTD HTML 3.2 Final//",
    "-//IETF//DTD HTML 3.2//",
    "-//IETF//DTD HTML 3//",
    "-//IETF//DTD HTML Level 0//",
    "-//IETF//DTD HTML Level 1//",
    "-//IETF//DTD HTML Level 2//",
    "-//IETF//DTD HTML Level 3//",
    "-//IETF//DTD HTML Strict Level 0//",
    "-//IETF//DTD HTML Strict Level 1//",
    "-//IETF//DTD HTML Strict Level 2//",
    "-//IETF//DTD HTML Strict Level 3//",
    "-//IETF//DTD HTML Strict//",
    "-//IETF//DTD HTML//",
    "-//Metrius//DTD Metrius Presentational//",
    "-//Microsoft//DTD Internet Explorer 2.0 HTML Strict//",
    "-//Microsoft//DTD Internet Explorer 2.0 HTML//",
    "-//Microsoft//DTD Internet Explorer 2.0 Tables//",
    "-//Microsoft//DTD Internet Explorer 3.0 HTML Strict//",
    "-//Microsoft//DTD Internet Explorer 3.0 HTML//",
    "-//Microsoft//DTD Internet Explorer 3.0 Tables//",
    "-//Netscape Comm. Corp.//DTD HTML//",
    "-//Netscape Comm. Corp.//DTD Strict HTML//",
    "-//O'Reilly and Associates//DTD HTML 2.0//",
    "-//O'Reilly and Associates//DTD HTML Extended 1.0//",
    "-//O'Reilly and Associates//DTD HTML Extended Relaxed 1.0//",
    "-//SQ//DTD HTML 2.0 HoTMetaL + extensions//",
    "-//SoftQuad Software//DTD HoTMetaL PRO 6.0::19990601::extensions to HTML 4.0//",
    "-//SoftQuad//DTD HoTMetaL PRO 4.0::19971010::extensions to HTML 4.0//",
    "-//Spyglass//DTD HTML 2.0 Extended//",
    "-//Sun Microsystems Corp.//DTD HotJava HTML//",
    "-//Sun Microsystems Corp.//DTD HotJava Strict HTML//",
    "-//W3C//DTD HTML 3 1995-03-24//",
    "-//W3C//DTD HTML 3.2 Draft//",
    "-//W3C//DTD HTML 3.2 Final//",
    "-//W3C//DTD HTML 3.2//",
    "-//W3C//DTD HTML 3.2S Draft//",
    "-//W3C//DTD HTML 4.0 Frameset//",
    "-//W3C//DTD HTML 4.0 Transitional//",
    "-//W3C//DTD HTML Experimental 19960712//",
    "-//W3C//DTD HTML Experimental 970421//",
    "-//W3C//DTD W3 HTML//",
    "-//W3O//DTD W3 HTML 3.0//",
    "-//WebTechs//DTD Mozilla HTML 2.0//",
    "-//WebTechs//DTD Mozilla HTML//",
};

/// The SVG element names with capitals (13.2.6.5), by their lower case.
const svg_tags = std.StaticStringMap([]const u8).initComptime(.{
    .{ "altglyph", "altGlyph" },                     .{ "altglyphdef", "altGlyphDef" },
    .{ "altglyphitem", "altGlyphItem" },             .{ "animatecolor", "animateColor" },
    .{ "animatemotion", "animateMotion" },           .{ "animatetransform", "animateTransform" },
    .{ "clippath", "clipPath" },                     .{ "feblend", "feBlend" },
    .{ "fecolormatrix", "feColorMatrix" },           .{ "fecomponenttransfer", "feComponentTransfer" },
    .{ "fecomposite", "feComposite" },               .{ "feconvolvematrix", "feConvolveMatrix" },
    .{ "fediffuselighting", "feDiffuseLighting" },   .{ "fedisplacementmap", "feDisplacementMap" },
    .{ "fedistantlight", "feDistantLight" },         .{ "fedropshadow", "feDropShadow" },
    .{ "feflood", "feFlood" },                       .{ "fefunca", "feFuncA" },
    .{ "fefuncb", "feFuncB" },                       .{ "fefuncg", "feFuncG" },
    .{ "fefuncr", "feFuncR" },                       .{ "fegaussianblur", "feGaussianBlur" },
    .{ "feimage", "feImage" },                       .{ "femerge", "feMerge" },
    .{ "femergenode", "feMergeNode" },               .{ "femorphology", "feMorphology" },
    .{ "feoffset", "feOffset" },                     .{ "fepointlight", "fePointLight" },
    .{ "fespecularlighting", "feSpecularLighting" }, .{ "fespotlight", "feSpotLight" },
    .{ "fetile", "feTile" },                         .{ "feturbulence", "feTurbulence" },
    .{ "foreignobject", "foreignObject" },           .{ "glyphref", "glyphRef" },
    .{ "lineargradient", "linearGradient" },         .{ "radialgradient", "radialGradient" },
    .{ "textpath", "textPath" },
});

fn svgTagName(name: []const u8) ?[]const u8 {
    return svg_tags.get(name);
}

/// The SVG attribute names with capitals (13.2.6.1), by their lower case.
const svg_attrs = std.StaticStringMap([]const u8).initComptime(.{
    .{ "attributename", "attributeName" },             .{ "attributetype", "attributeType" },
    .{ "basefrequency", "baseFrequency" },             .{ "baseprofile", "baseProfile" },
    .{ "calcmode", "calcMode" },                       .{ "clippathunits", "clipPathUnits" },
    .{ "diffuseconstant", "diffuseConstant" },         .{ "edgemode", "edgeMode" },
    .{ "filterunits", "filterUnits" },                 .{ "glyphref", "glyphRef" },
    .{ "gradienttransform", "gradientTransform" },     .{ "gradientunits", "gradientUnits" },
    .{ "kernelmatrix", "kernelMatrix" },               .{ "kernelunitlength", "kernelUnitLength" },
    .{ "keypoints", "keyPoints" },                     .{ "keysplines", "keySplines" },
    .{ "keytimes", "keyTimes" },                       .{ "lengthadjust", "lengthAdjust" },
    .{ "limitingconeangle", "limitingConeAngle" },     .{ "markerheight", "markerHeight" },
    .{ "markerunits", "markerUnits" },                 .{ "markerwidth", "markerWidth" },
    .{ "maskcontentunits", "maskContentUnits" },       .{ "maskunits", "maskUnits" },
    .{ "numoctaves", "numOctaves" },                   .{ "pathlength", "pathLength" },
    .{ "patterncontentunits", "patternContentUnits" }, .{ "patterntransform", "patternTransform" },
    .{ "patternunits", "patternUnits" },               .{ "pointsatx", "pointsAtX" },
    .{ "pointsaty", "pointsAtY" },                     .{ "pointsatz", "pointsAtZ" },
    .{ "preservealpha", "preserveAlpha" },             .{ "preserveaspectratio", "preserveAspectRatio" },
    .{ "primitiveunits", "primitiveUnits" },           .{ "refx", "refX" },
    .{ "refy", "refY" },                               .{ "repeatcount", "repeatCount" },
    .{ "repeatdur", "repeatDur" },                     .{ "requiredextensions", "requiredExtensions" },
    .{ "requiredfeatures", "requiredFeatures" },       .{ "specularconstant", "specularConstant" },
    .{ "specularexponent", "specularExponent" },       .{ "spreadmethod", "spreadMethod" },
    .{ "startoffset", "startOffset" },                 .{ "stddeviation", "stdDeviation" },
    .{ "stitchtiles", "stitchTiles" },                 .{ "surfacescale", "surfaceScale" },
    .{ "systemlanguage", "systemLanguage" },           .{ "tablevalues", "tableValues" },
    .{ "targetx", "targetX" },                         .{ "targety", "targetY" },
    .{ "textlength", "textLength" },                   .{ "viewbox", "viewBox" },
    .{ "viewtarget", "viewTarget" },                   .{ "xchannelselector", "xChannelSelector" },
    .{ "ychannelselector", "yChannelSelector" },       .{ "zoomandpan", "zoomAndPan" },
});

fn svgAttrName(name: []const u8) ?[]const u8 {
    return svg_attrs.get(name);
}

const ForeignAttr = struct { ns: tree.AttrNs, local: []const u8 };

/// "Adjust foreign attributes" (13.2.6.1).
fn foreignAttr(name: []const u8) ?ForeignAttr {
    const map = std.StaticStringMap(ForeignAttr).initComptime(.{
        .{ "xlink:actuate", ForeignAttr{ .ns = .xlink, .local = "actuate" } },
        .{ "xlink:arcrole", ForeignAttr{ .ns = .xlink, .local = "arcrole" } },
        .{ "xlink:href", ForeignAttr{ .ns = .xlink, .local = "href" } },
        .{ "xlink:role", ForeignAttr{ .ns = .xlink, .local = "role" } },
        .{ "xlink:show", ForeignAttr{ .ns = .xlink, .local = "show" } },
        .{ "xlink:title", ForeignAttr{ .ns = .xlink, .local = "title" } },
        .{ "xlink:type", ForeignAttr{ .ns = .xlink, .local = "type" } },
        .{ "xml:lang", ForeignAttr{ .ns = .xml, .local = "lang" } },
        .{ "xml:space", ForeignAttr{ .ns = .xml, .local = "space" } },
        .{ "xmlns", ForeignAttr{ .ns = .xmlns, .local = "xmlns" } },
        .{ "xmlns:xlink", ForeignAttr{ .ns = .xmlns, .local = "xlink" } },
    });
    return map.get(name);
}

/// Parses a document: the input is UTF-8.
/// Parses `input` into `doc`, and gives the count of the parse errors.
/// With `errors`, it also appends each error, of the tokenizer and of the
/// tree builder, in the order of their offsets.
pub fn parse(gpa: Allocator, doc: *tree.Document, input: []const u8, opts: Options, errors: ?*std.ArrayList(ParseError)) Error!usize {
    const src = try tk.prepare(gpa, input);
    defer if (src.ptr != input.ptr) gpa.free(src);
    var b = Builder.init(gpa, doc, src, opts);
    defer b.deinit();
    setBudget(doc, input.len, opts);
    b.run() catch |e| return overBudget(doc, e);
    return finish(&b, errors) catch |e| overBudget(doc, e);
}

/// The context element of a fragment: its namespace and its local name,
/// such as `td`, or `foreignObject` in SVG.
pub const Context = struct { ns: Ns = .html, name: []const u8 };

/// Parses `input` as the content of an element `context`, as the HTML
/// fragment parsing algorithm (13.4) does. The nodes of the fragment are
/// the children of the `html` element that it appends to `doc` and gives
/// back, with the count of the parse errors.
pub fn parseFragment(gpa: Allocator, doc: *tree.Document, input: []const u8, context: Context, opts: Options, errors: ?*std.ArrayList(ParseError)) Error!struct { root: Id, errors: usize } {
    const src = try tk.prepare(gpa, input);
    defer if (src.ptr != input.ptr) gpa.free(src);
    var b = Builder.init(gpa, doc, src, opts);
    defer b.deinit();
    setBudget(doc, input.len, opts);
    const root = b.startFragment(context) catch |e| return overBudget(doc, e);
    b.run() catch |e| return overBudget(doc, e);
    const n = finish(&b, errors) catch |e| return overBudget(doc, e);
    return .{ .root = root, .errors = n };
}

fn setBudget(doc: *tree.Document, len: usize, opts: Options) void {
    doc.over_budget = false;
    doc.budget = opts.max_bytes orelse std.math.add(usize, std.math.mul(usize, len, budget_per_byte) catch std.math.maxInt(usize), budget_base) catch std.math.maxInt(usize);
}

fn overBudget(doc: *const tree.Document, e: Allocator.Error) Error {
    return if (doc.over_budget) error.DocumentTooLarge else e;
}

fn finish(b: *Builder, errors: ?*std.ArrayList(ParseError)) Allocator.Error!usize {
    // The updates of the selectedcontent elements that the standard
    // queues during the parse run after it.
    try select.update(b.doc, 0);
    if (errors) |list| {
        const at = list.items.len;
        for (b.tok.errors.items) |e| try list.append(b.gpa, .{ .code = e.code.code(), .offset = e.offset });
        try list.appendSlice(b.gpa, b.errors.items);
        // Each list is in order: a stable sort keeps the errors of the
        // tokenizer before those of the builder at one offset.
        std.sort.block(ParseError, list.items[at..], {}, struct {
            fn lt(_: void, x: ParseError, y: ParseError) bool {
                return x.offset < y.offset;
            }
        }.lt);
    }
    return b.tok.errors.items.len + b.errors.items.len;
}

test "builder: a small document" {
    const a = std.testing.allocator;
    var d = try tree.Document.init(a);
    defer d.deinit();
    _ = try parse(a, &d, "<!DOCTYPE html><title>T</title><p>One<p>Two<b>x</p>y", .{}, null);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(a);
    try d.dump(a, 0, &out);
    try std.testing.expectEqualStrings(
        \\| <!DOCTYPE html>
        \\| <html>
        \\|   <head>
        \\|     <title>
        \\|       "T"
        \\|   <body>
        \\|     <p>
        \\|       "One"
        \\|     <p>
        \\|       "Two"
        \\|       <b>
        \\|         "x"
        \\|     <b>
        \\|       "y"
    ++ "\n", out.items);
}
