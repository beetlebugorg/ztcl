//! The parser of WIT, the language of the interfaces of components
//! (docs/dev/wasm-component.md).
//!
//! `ztcl::wasm component -wit` and the generator of the WASI bindings
//! (tools/wasm/witgen) use it. The work has two parts:
//!
//! 1. A lexer splits the text into names, versions, and punctuation. It
//!    drops the comments.
//! 2. A parser of recursive descent reads the interfaces, the worlds,
//!    their `use` lines, the types, the resources, and the functions. A
//!    type keeps the name of another type as text. `resolve` finds the
//!    definition of a name, also through `use`.
//!
//! The text can be wrong or hostile. Each loop ends at the end of the
//! text, and the types of one item nest at most `max_nest` levels. All
//! memory comes from the allocator of the caller, which is an arena.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Error = error{ Syntax, OutOfMemory };

/// The levels of types inside types in one item of the text.
pub const max_nest = 100;

/// The place and the cause of `error.Syntax`.
pub const Diag = struct { msg: []const u8 = "", line: usize = 0, near: []const u8 = "" };

// The lexer.

pub const Kind = enum { id, version, punct, arrow, eof };

pub const Tok = struct {
    kind: Kind,
    text: []const u8,
    /// The name had a `%` in front of it, so it is not a keyword.
    escaped: bool = false,
};

pub fn lex(a: Allocator, text: []const u8, diag: *Diag) Error![]Tok {
    var out: std.ArrayList(Tok) = .empty;
    var i: usize = 0;
    while (true) {
        while (i < text.len) {
            if (std.ascii.isWhitespace(text[i])) {
                i += 1;
            } else if (std.mem.startsWith(u8, text[i..], "//")) {
                while (i < text.len and text[i] != '\n') i += 1;
            } else if (std.mem.startsWith(u8, text[i..], "/*")) {
                // A comment can have comments inside.
                const start = i;
                var open: usize = 1;
                i += 2;
                while (open > 0) : (i += 1) {
                    if (i + 1 >= text.len) {
                        diag.* = .{ .msg = "a comment has no end", .line = lineOf(text, start), .near = "/*" };
                        return error.Syntax;
                    }
                    if (std.mem.eql(u8, text[i..][0..2], "/*")) {
                        open += 1;
                    } else if (std.mem.eql(u8, text[i..][0..2], "*/")) {
                        open -= 1;
                    } else continue;
                    i += 1;
                }
            } else break;
        }
        if (i >= text.len) break;
        const c = text[i];
        const start = i;
        if (c == '%' or std.ascii.isAlphabetic(c) or c == '_') {
            const escaped = c == '%';
            if (escaped) i += 1;
            const s = i;
            while (i < text.len and (std.ascii.isAlphanumeric(text[i]) or text[i] == '-' or text[i] == '_')) i += 1;
            try out.append(a, .{ .kind = .id, .text = text[s..i], .escaped = escaped });
        } else if (std.ascii.isDigit(c)) {
            while (i < text.len) {
                const d = text[i];
                if (std.ascii.isAlphanumeric(d) or d == '-' or d == '+') {
                    i += 1;
                } else if (d == '.' and i + 1 < text.len and std.ascii.isAlphanumeric(text[i + 1])) {
                    i += 1;
                } else break;
            }
            try out.append(a, .{ .kind = .version, .text = text[start..i] });
        } else if (c == '-' and i + 1 < text.len and text[i + 1] == '>') {
            i += 2;
            try out.append(a, .{ .kind = .arrow, .text = text[start..i] });
        } else {
            i += 1;
            try out.append(a, .{ .kind = .punct, .text = text[start..i] });
        }
    }
    try out.append(a, .{ .kind = .eof, .text = text[text.len..] });
    return out.items;
}

fn lineOf(text: []const u8, at: usize) usize {
    return 1 + std.mem.count(u8, text[0..at], "\n");
}

// The model.

pub const Prim = enum { bool, u8, s8, u16, s16, u32, s32, u64, s64, f32, f64, char };

pub const Type = union(enum) {
    prim: Prim,
    string,
    list: *const Type,
    option: *const Type,
    result: struct { ok: ?*const Type, err: ?*const Type },
    tuple: []const Type,
    /// `own<R>` or `borrow<R>`: a handle.
    handle: []const u8,
    stream: ?*const Type,
    future: ?*const Type,
    named: []const u8,
};

pub const Field = struct { name: []const u8, ty: Type };
pub const Case = struct { name: []const u8, ty: ?Type };

pub const Def = union(enum) {
    alias: Type,
    record: []const Field,
    variant: []const Case,
    @"enum": []const []const u8,
    flags: []const []const u8,
    resource,
};

pub const Func = struct {
    /// The name of the core import, such as `[method]descriptor.stat`.
    core: []const u8,
    /// The WIT text of the declaration, for the doc comment.
    wit: []const u8,
    params: []const Field,
    result: ?Type,
    is_async: bool,
};

pub const Use = struct { iface: []const u8, name: []const u8 };

pub const Iface = struct {
    /// The full name, such as `wasi:filesystem/types@0.3.2`.
    id: []const u8,
    pkg: Pkg,
    name: []const u8,
    defs: std.StringArrayHashMapUnmanaged(Def) = .empty,
    uses: std.StringArrayHashMapUnmanaged(Use) = .empty,
    funcs: std.StringArrayHashMapUnmanaged(Func) = .empty,
};

/// A world. Its scope has its types, its `use` lines, and the functions that
/// it imports.
pub const World = struct {
    scope: Iface,
    /// The imported interfaces: the name of each import, and the name of the
    /// interface in `Parser.ifaces`.
    ifaces: std.StringArrayHashMapUnmanaged([]const u8) = .empty,
    exports: std.StringArrayHashMapUnmanaged(Func) = .empty,
    /// The first exported interface.
    export_iface: ?[]const u8 = null,
    /// The full names of the worlds of its `include` lines.
    includes: std.ArrayList([]const u8) = .empty,
};

/// A named type, resolved to the interface that defines it.
pub const Ref = struct { iface: *const Iface, name: []const u8, def: *const Def };

pub const Ifaces = std.StringArrayHashMapUnmanaged(*Iface);
pub const Worlds = std.StringArrayHashMapUnmanaged(*World);

/// The most `use` lines between a name and its definition. Each use of the
/// name walks them again, so a long chain with many uses costs much time.
pub const max_uses = 20;

/// The definition of the name `n` in `it`, or null when there is none
/// within `max_uses` lines.
pub fn resolve(ifaces: *const Ifaces, it: *const Iface, n: []const u8) ?Ref {
    var at = it;
    var nm = n;
    for (0..max_uses + 1) |_| {
        if (at.defs.getPtr(nm)) |d| return .{ .iface = at, .name = nm, .def = d };
        const u = at.uses.get(nm) orelse return null;
        at = ifaces.get(u.iface) orelse return null;
        nm = u.name;
    }
    return null;
}

/// The package of the first `package` line, or null.
pub fn package(toks: []const Tok) ?Pkg {
    var i: usize = 0;
    while (i + 3 < toks.len) : (i += 1) {
        if (toks[i].kind != .id or toks[i].escaped or !std.mem.eql(u8, toks[i].text, "package")) continue;
        var pkg: Pkg = .{ .ns = toks[i + 1].text, .name = toks[i + 3].text, .version = null };
        if (i + 5 < toks.len and std.mem.eql(u8, toks[i + 4].text, "@")) pkg.version = toks[i + 5].text;
        return pkg;
    }
    return null;
}

pub const Pkg = struct { ns: []const u8, name: []const u8, version: ?[]const u8 };

// The parser.

const Names = std.StringHashMapUnmanaged(void);

/// A label: words of letters and digits with one hyphen between them. A
/// word has letters of one case, and the first one begins with a letter.
pub fn isLabel(s: []const u8) bool {
    if (s.len == 0 or !std.ascii.isAlphabetic(s[0])) return false;
    var it = std.mem.splitScalar(u8, s, '-');
    while (it.next()) |w| {
        if (w.len == 0) return false;
        var lower = false;
        var upper = false;
        for (w) |ch| switch (ch) {
            'a'...'z' => lower = true,
            'A'...'Z' => upper = true,
            '0'...'9' => {},
            else => return false,
        };
        if (lower and upper) return false;
    }
    return true;
}

pub const Parser = struct {
    a: Allocator,
    text: []const u8,
    toks: []const Tok,
    pos: usize = 0,
    pkg: Pkg,
    ifaces: *Ifaces,
    worlds: *Worlds,
    diag: *Diag,
    /// Read the items of `@unstable` too. Without it they are an error.
    unstable: bool = false,
    nest: u32 = 0,

    /// The token `n` places after the next one. The last token is the end.
    fn after(p: *const Parser, n: usize) Tok {
        return p.toks[@min(p.pos + n, p.toks.len - 1)];
    }

    fn peek(p: *Parser) Tok {
        return p.toks[p.pos];
    }

    fn next(p: *Parser) Tok {
        const t = p.toks[p.pos];
        if (t.kind != .eof) p.pos += 1;
        return t;
    }

    fn fail(p: *Parser, what: []const u8) Error {
        const t = p.peek();
        p.diag.* = .{ .msg = what, .line = lineOf(p.text, @intFromPtr(t.text.ptr) - @intFromPtr(p.text.ptr)), .near = t.text };
        return error.Syntax;
    }

    fn isPunct(p: *Parser, s: []const u8) bool {
        const t = p.peek();
        return t.kind == .punct and std.mem.eql(u8, t.text, s);
    }

    fn isWord(p: *Parser, s: []const u8) bool {
        const t = p.peek();
        return t.kind == .id and !t.escaped and std.mem.eql(u8, t.text, s);
    }

    fn expect(p: *Parser, s: []const u8) Error!void {
        if (!p.isPunct(s)) return p.fail(try std.fmt.allocPrint(p.a, "expected \"{s}\"", .{s}));
        _ = p.next();
    }

    fn accept(p: *Parser, s: []const u8) bool {
        if (!p.isPunct(s)) return false;
        _ = p.next();
        return true;
    }

    fn word(p: *Parser, s: []const u8) bool {
        if (!p.isWord(s)) return false;
        _ = p.next();
        return true;
    }

    /// The comma after an item of a list that ends with `close`.
    fn comma(p: *Parser, close: []const u8) Error!void {
        if (p.accept(",") or p.isPunct(close)) return;
        return p.fail(try std.fmt.allocPrint(p.a, "expected \",\" or \"{s}\"", .{close}));
    }

    /// Skips the rest of a `package` or a `use` line of the file.
    fn skipLine(p: *Parser) Error!void {
        while (!p.isPunct(";")) {
            if (p.isPunct("{")) return p.fail("a package inside a file is not supported");
            if (p.next().kind == .eof) return p.expect(";");
        }
        _ = p.next();
    }

    fn name(p: *Parser) Error![]const u8 {
        const t = p.peek();
        if (t.kind != .id) return p.fail("expected a name");
        if (!isLabel(t.text)) return p.fail("a name must have words of letters and digits with \"-\" between them");
        _ = p.next();
        return t.text;
    }

    /// Skips the gates before an item: `@since(version = 0.3.0)`.
    fn gates(p: *Parser) Error!void {
        while (p.isPunct("@")) {
            _ = p.next();
            if (!p.unstable and p.isWord("unstable")) return p.fail("an unstable item is not supported");
            _ = try p.name();
            if (p.isPunct("(")) try p.skipGroup("(", ")");
        }
    }

    fn skipGroup(p: *Parser, open: []const u8, close: []const u8) Error!void {
        try p.expect(open);
        var depth: usize = 1;
        while (depth > 0) {
            const t = p.next();
            if (t.kind == .eof) return p.fail("unclosed group");
            if (t.kind == .punct and std.mem.eql(u8, t.text, open)) depth += 1;
            if (t.kind == .punct and std.mem.eql(u8, t.text, close)) depth -= 1;
        }
    }

    fn ifaceId(p: *Parser, pkg: Pkg, iface: []const u8) Error![]const u8 {
        if (pkg.version) |v| return std.fmt.allocPrint(p.a, "{s}:{s}/{s}@{s}", .{ pkg.ns, pkg.name, iface, v });
        return std.fmt.allocPrint(p.a, "{s}:{s}/{s}", .{ pkg.ns, pkg.name, iface });
    }

    /// Reads one file.
    pub fn file(p: *Parser) Error!void {
        while (p.peek().kind != .eof) {
            try p.gates();
            if (p.isWord("package") or p.isWord("use")) {
                try p.skipLine();
            } else if (p.word("interface")) {
                const n = try p.name();
                _ = try p.interface(try p.ifaceId(p.pkg, n), n);
            } else if (p.word("world")) {
                try p.world();
            } else return p.fail("expected an interface or a world");
        }
    }

    fn interface(p: *Parser, id: []const u8, iname: []const u8) Error!*Iface {
        if (p.ifaces.contains(id)) return p.fail("this interface is there twice");
        const it = try p.a.create(Iface);
        it.* = .{ .id = id, .pkg = p.pkg, .name = iname };
        try p.ifaces.put(p.a, id, it);
        try p.expect("{");
        while (!p.accept("}")) {
            try p.gates();
            if (try p.typeItem(it)) continue;
            if (p.word("resource")) {
                try p.resource(it);
                continue;
            }
            const start = p.peek().text;
            const n = try p.newName(it);
            try p.expect(":");
            try it.funcs.put(p.a, n, try p.func(n, null, start));
        }
        return it;
    }

    /// A name that is not in `it` yet.
    fn newName(p: *Parser, it: *const Iface) Error![]const u8 {
        const t = p.peek();
        if (it.defs.contains(t.text) or it.uses.contains(t.text) or it.funcs.contains(t.text)) return p.fail("this name is there twice");
        return p.name();
    }

    /// A `use` line or a definition of a type. False when the next item is
    /// something else.
    fn typeItem(p: *Parser, it: *Iface) Error!bool {
        if (p.word("use")) {
            try p.useLine(it);
        } else if (p.word("type")) {
            const n = try p.newName(it);
            try p.expect("=");
            const t = try p.ty();
            try p.expect(";");
            try it.defs.put(p.a, n, .{ .alias = t });
        } else if (p.word("record")) {
            const n = try p.newName(it);
            try it.defs.put(p.a, n, .{ .record = try p.fields("{", "}") });
        } else if (p.word("variant")) {
            const n = try p.newName(it);
            try it.defs.put(p.a, n, .{ .variant = try p.cases() });
        } else if (p.word("enum")) {
            const n = try p.newName(it);
            try it.defs.put(p.a, n, .{ .@"enum" = try p.names() });
        } else if (p.word("flags")) {
            const n = try p.newName(it);
            try it.defs.put(p.a, n, .{ .flags = try p.names() });
        } else return false;
        return true;
    }

    fn world(p: *Parser) Error!void {
        const wname = try p.name();
        const id = try p.ifaceId(p.pkg, wname);
        if (p.worlds.contains(id)) return p.fail("this world is there twice");
        const w = try p.a.create(World);
        w.* = .{ .scope = .{ .id = id, .pkg = p.pkg, .name = wname } };
        try p.worlds.put(p.a, id, w);
        try p.expect("{");
        while (!p.accept("}")) {
            try p.gates();
            if (try p.typeItem(&w.scope)) continue;
            if (p.word("include")) {
                try w.includes.append(p.a, try p.path());
                if (p.isWord("with")) return p.fail("other names in an \"include\" are not supported");
                try p.expect(";");
            } else if (p.word("import")) {
                try p.worldItem(w, true);
            } else if (p.word("export")) {
                try p.worldItem(w, false);
            } else return p.fail("expected an import, an export, or a type");
        }
    }

    fn worldItem(p: *Parser, w: *World, is_import: bool) Error!void {
        const start = p.peek().text;
        const plain = p.after(1);
        // `name: func` and `name: interface`, but `ns:pkg/name`.
        const named = plain.kind == .punct and plain.text[0] == ':' and blk: {
            const kind = p.after(2);
            break :blk kind.kind == .id and !kind.escaped and (std.mem.eql(u8, kind.text, "func") or std.mem.eql(u8, kind.text, "async") or std.mem.eql(u8, kind.text, "interface"));
        };
        if (!named) {
            const id = try p.path();
            try p.expect(";");
            if (!is_import) {
                w.export_iface = w.export_iface orelse id;
            } else try w.ifaces.put(p.a, id, id);
            return;
        }
        const twice = if (is_import) w.ifaces.contains(p.peek().text) else w.exports.contains(p.peek().text);
        if (twice) return p.fail("this name is there twice");
        const n = if (is_import) try p.newName(&w.scope) else try p.name();
        try p.expect(":");
        if (p.word("interface")) {
            // No interface of the text has a name with a second "/".
            const id = try std.fmt.allocPrint(p.a, "{s}/{s}/{s}", .{ w.scope.id, if (is_import) "import" else "export", n });
            _ = try p.interface(id, n);
            if (!is_import) {
                w.export_iface = w.export_iface orelse n;
            } else try w.ifaces.put(p.a, n, id);
            return;
        }
        const f = try p.func(n, null, start);
        try (if (is_import) &w.scope.funcs else &w.exports).put(p.a, n, f);
    }

    /// The name of an interface or a world: `name` or `ns:pkg/name@1.0.0`.
    fn path(p: *Parser) Error![]const u8 {
        const first = try p.name();
        if (!p.accept(":")) return p.ifaceId(p.pkg, first);
        const pkg = try p.name();
        try p.expect("/");
        const iname = try p.name();
        var version: ?[]const u8 = null;
        if (p.accept("@")) {
            if (p.peek().kind != .version) return p.fail("expected a version");
            version = p.next().text;
        }
        return p.ifaceId(.{ .ns = first, .name = pkg, .version = version }, iname);
    }

    fn useLine(p: *Parser, it: *Iface) Error!void {
        const target = try p.path();
        try p.expect(".");
        try p.expect("{");
        while (!p.accept("}")) {
            const n = p.peek().text;
            if (p.after(1).kind == .id) {
                _ = try p.name();
                if (!p.word("as")) return p.fail("expected \"as\", \",\", or \"}\"");
            }
            const local = try p.newName(it);
            try it.uses.put(p.a, local, .{ .iface = target, .name = n });
            try p.comma("}");
        }
        try p.expect(";");
    }

    fn resource(p: *Parser, it: *Iface) Error!void {
        const r = try p.newName(it);
        try it.defs.put(p.a, r, .resource);
        if (p.isPunct(";")) {
            _ = p.next();
            return;
        }
        try p.expect("{");
        while (!p.isPunct("}")) {
            try p.gates();
            const start = p.peek().text;
            if (p.isWord("constructor")) {
                _ = p.next();
                const params = try p.fields("(", ")");
                var result: Type = .{ .handle = r };
                if (p.peek().kind == .arrow) {
                    _ = p.next();
                    result = try p.ty();
                }
                try p.expect(";");
                const core = try std.fmt.allocPrint(p.a, "[constructor]{s}", .{r});
                try it.funcs.put(p.a, core, .{ .core = core, .wit = try p.span(start), .params = params, .result = result, .is_async = false });
                continue;
            }
            const n = try p.name();
            try p.expect(":");
            var static = false;
            if (p.isWord("static")) {
                _ = p.next();
                static = true;
            }
            const core = try std.fmt.allocPrint(p.a, "[{s}]{s}.{s}", .{ if (static) "static" else "method", r, n });
            try it.funcs.put(p.a, core, try p.func(core, if (static) null else r, start));
        }
        _ = p.next();
    }

    /// The source text from `start` to the last token, with each run of
    /// white space as one space.
    fn span(p: *Parser, start: []const u8) Error![]const u8 {
        const last = p.toks[p.pos - 1].text;
        const raw = start.ptr[0 .. @intFromPtr(last.ptr) + last.len - @intFromPtr(start.ptr)];
        var out: std.ArrayList(u8) = .empty;
        var space = false;
        for (raw) |c| {
            if (std.ascii.isWhitespace(c)) {
                space = true;
                continue;
            }
            if (space and out.items.len > 0 and c != ')' and c != ',' and out.items[out.items.len - 1] != '(') try out.append(p.a, ' ');
            space = false;
            try out.append(p.a, c);
        }
        return out.items;
    }

    fn func(p: *Parser, core: []const u8, self: ?[]const u8, start: []const u8) Error!Func {
        var is_async = false;
        if (p.isWord("async")) {
            _ = p.next();
            is_async = true;
        }
        if (!p.isWord("func")) return p.fail("expected \"func\"");
        _ = p.next();
        var params = try p.fields("(", ")");
        if (self) |r| {
            const all = try p.a.alloc(Field, params.len + 1);
            all[0] = .{ .name = "self", .ty = .{ .handle = r } };
            @memcpy(all[1..], params);
            params = all;
        }
        var result: ?Type = null;
        if (p.peek().kind == .arrow) {
            _ = p.next();
            result = try p.ty();
        }
        try p.expect(";");
        return .{ .core = core, .wit = try p.span(start), .params = params, .result = result, .is_async = is_async };
    }

    fn fields(p: *Parser, open: []const u8, close: []const u8) Error![]const Field {
        try p.expect(open);
        var out: std.ArrayList(Field) = .empty;
        var seen: Names = .empty;
        while (true) {
            try p.gates();
            if (p.isPunct(close)) break;
            const n = try p.uniqueName(&seen);
            try p.expect(":");
            try out.append(p.a, .{ .name = n, .ty = try p.ty() });
            try p.comma(close);
        }
        _ = p.next();
        return out.items;
    }

    fn cases(p: *Parser) Error![]const Case {
        try p.expect("{");
        var out: std.ArrayList(Case) = .empty;
        var seen: Names = .empty;
        while (true) {
            try p.gates();
            if (p.isPunct("}")) break;
            const n = try p.uniqueName(&seen);
            var t: ?Type = null;
            if (p.isPunct("(")) {
                _ = p.next();
                t = try p.ty();
                try p.expect(")");
            }
            try out.append(p.a, .{ .name = n, .ty = t });
            try p.comma("}");
        }
        _ = p.next();
        return out.items;
    }

    fn names(p: *Parser) Error![]const []const u8 {
        try p.expect("{");
        var out: std.ArrayList([]const u8) = .empty;
        var seen: Names = .empty;
        while (true) {
            try p.gates();
            if (p.isPunct("}")) break;
            try out.append(p.a, try p.uniqueName(&seen));
            try p.comma("}");
        }
        _ = p.next();
        return out.items;
    }

    fn uniqueName(p: *Parser, seen: *Names) Error![]const u8 {
        if (seen.contains(p.peek().text)) return p.fail("this name is there twice");
        const n = try p.name();
        try seen.put(p.a, n, {});
        return n;
    }

    fn boxed(p: *Parser, t: Type) Error!*const Type {
        const b = try p.a.create(Type);
        b.* = t;
        return b;
    }

    /// An optional type in angle brackets: `stream<u8>` or `stream`.
    fn optArg(p: *Parser) Error!?*const Type {
        if (!p.isPunct("<")) return null;
        _ = p.next();
        const t = try p.boxed(try p.ty());
        try p.expect(">");
        return t;
    }

    fn ty(p: *Parser) Error!Type {
        if (p.nest >= max_nest) return p.fail("types nest more than 100 levels");
        p.nest += 1;
        defer p.nest -= 1;
        const t = p.peek();
        if (t.kind != .id) return p.fail("expected a type");
        _ = p.next();
        if (t.escaped) return .{ .named = t.text };
        const w = t.text;
        if (std.meta.stringToEnum(Prim, w)) |prim| return .{ .prim = prim };
        if (std.mem.eql(u8, w, "string")) return .string;
        if (std.mem.eql(u8, w, "list")) {
            try p.expect("<");
            const e = try p.boxed(try p.ty());
            if (p.isPunct(",")) return p.fail("fixed-size lists are not supported");
            try p.expect(">");
            return .{ .list = e };
        }
        if (std.mem.eql(u8, w, "option")) {
            try p.expect("<");
            const e = try p.boxed(try p.ty());
            try p.expect(">");
            return .{ .option = e };
        }
        if (std.mem.eql(u8, w, "result")) {
            if (!p.isPunct("<")) return .{ .result = .{ .ok = null, .err = null } };
            _ = p.next();
            var ok: ?*const Type = null;
            if (p.isWord("_")) {
                _ = p.next();
            } else ok = try p.boxed(try p.ty());
            var err: ?*const Type = null;
            if (p.isPunct(",")) {
                _ = p.next();
                err = try p.boxed(try p.ty());
            }
            try p.expect(">");
            return .{ .result = .{ .ok = ok, .err = err } };
        }
        if (std.mem.eql(u8, w, "tuple")) {
            try p.expect("<");
            var out: std.ArrayList(Type) = .empty;
            while (!p.isPunct(">")) {
                try out.append(p.a, try p.ty());
                try p.comma(">");
            }
            _ = p.next();
            return .{ .tuple = out.items };
        }
        if (std.mem.eql(u8, w, "own") or std.mem.eql(u8, w, "borrow")) {
            try p.expect("<");
            const r = try p.name();
            try p.expect(">");
            return .{ .handle = r };
        }
        if (std.mem.eql(u8, w, "stream")) return .{ .stream = try p.optArg() };
        if (std.mem.eql(u8, w, "future")) return .{ .future = try p.optArg() };
        if (std.mem.eql(u8, w, "map")) return p.fail("map is not supported");
        return .{ .named = w };
    }
};
