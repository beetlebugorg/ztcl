//! The bindings generator of WASI 0.3 (docs/dev/wasi-tasks/05-wit-bindings.md).
//!
//! The generator reads the WIT files of `wit/` and a list of the needed
//! functions, and writes `src/wasi/p3.zig`. It works in four passes:
//!
//! 1. The lexer of src/wasmrt/wit.zig splits each file into names,
//!    versions, and punctuation, and it drops the comments.
//! 2. The parser of the same file reads the packages, the interfaces, their
//!    `use` lines, the type definitions, the resources, and the functions.
//!    The generator does not use the worlds. A file with no `package` line
//!    gets the package of the other files of its folder.
//! 3. For each needed function, the generator resolves each named type to
//!    its definition, also through `use`, and marks each definition that
//!    the function reaches.
//! 4. The writer gives one Zig struct for each interface: the marked types
//!    as `extern` types in the layout of the canonical ABI, and one struct
//!    for each function with its `extern` declaration. The parameters and
//!    the results follow the flattening of the canonical ABI. A synchronous
//!    import has at most 16 flat parameters and 1 flat result; past these,
//!    the parameters go in memory and the result goes to a return area. An
//!    `async func` uses the `[async-lower]` form: at most 4 flat
//!    parameters, the result always in a return area, and a status code as
//!    the core result. Each `stream<T>` and `future<T>` of a function gets
//!    the built-ins with the legacy names of docs/dev/wasi.md. The writer
//!    also computes the size and the alignment of each type from the rules
//!    of the canonical ABI, and writes a comptime check of each one against
//!    the Zig layout.
//!
//! The generator handles only the WIT types that WASI 0.3.2 uses. It gives
//! an error for a type that it does not know.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const wit = @import("wit");

pub const Source = struct {
    /// The folder of the file. The files of one folder are one package.
    dir: []const u8,
    path: []const u8,
    text: []const u8,
};

pub const Error = error{ Syntax, Unknown, OutOfMemory, WriteFailed };

const Type = wit.Type;
const Def = wit.Def;
const Iface = wit.Iface;

// The canonical ABI.

const Core = enum {
    i32,
    i64,
    f32,
    f64,

    fn zig(c: Core) []const u8 {
        return switch (c) {
            .i32 => "u32",
            .i64 => "u64",
            .f32 => "f32",
            .f64 => "f64",
        };
    }
};

const Layout = struct { size: u32, alignment: u32 };

/// A named type, resolved to the interface that defines it.
const Ref = struct { iface: *Iface, name: []const u8 };

const max_flat_params = 16;
const max_flat_results = 1;
const max_flat_async_params = 4;

fn alignTo(x: u32, a: u32) u32 {
    return (x + a - 1) / a * a;
}

fn discSize(n: usize) u32 {
    if (n <= 1 << 8) return 1;
    if (n <= 1 << 16) return 2;
    return 4;
}

fn flagsSize(n: usize) Error!u32 {
    if (n <= 8) return 1;
    if (n <= 16) return 2;
    if (n <= 32) return 4;
    return error.Unknown;
}

pub const Gen = struct {
    a: Allocator,
    ifaces: wit.Ifaces = .empty,
    /// The definitions that the needed functions reach, by interface.
    marked: std.AutoArrayHashMapUnmanaged(*Iface, std.StringArrayHashMapUnmanaged(void)) = .empty,

    pub fn parse(g: *Gen, sources: []const Source) Error!void {
        // The package of each folder comes from its `package` lines.
        var pkgs: std.StringHashMapUnmanaged(wit.Pkg) = .empty;
        var diag: wit.Diag = .{};
        const toks = try g.a.alloc([]const wit.Tok, sources.len);
        for (sources, toks) |s, *t| {
            t.* = wit.lex(g.a, s.text, &diag) catch |e| return report(s, diag, e);
            if (wit.package(t.*)) |pkg| try pkgs.put(g.a, s.dir, pkg);
        }
        var worlds: wit.Worlds = .empty;
        for (sources, toks) |s, t| {
            const pkg = pkgs.get(s.dir) orelse {
                std.debug.print("{s}: no package line in its folder\n", .{s.path});
                return error.Syntax;
            };
            var p: wit.Parser = .{ .a = g.a, .text = s.text, .toks = t, .pkg = pkg, .ifaces = &g.ifaces, .worlds = &worlds, .diag = &diag, .unstable = true };
            p.file() catch |e| return report(s, diag, e);
        }
    }

    fn report(s: Source, diag: wit.Diag, e: wit.Error) Error {
        if (e == error.Syntax) std.debug.print("{s}:{d}: {s} at \"{s}\"\n", .{ s.path, diag.line, diag.msg, diag.near });
        return e;
    }

    fn resolve(g: *Gen, it: *const Iface, n: []const u8) Error!Ref {
        const r = wit.resolve(&g.ifaces, it, n) orelse {
            std.debug.print("{s}: no type {s}\n", .{ it.id, n });
            return error.Unknown;
        };
        return .{ .iface = g.ifaces.get(r.iface.id).?, .name = r.name };
    }

    /// The name in the Zig file, such as `filesystem_types`.
    fn zigName(g: *Gen, it: *const Iface) Error![]const u8 {
        return snake(g.a, try std.fmt.allocPrint(g.a, "{s}-{s}", .{ it.pkg.name, it.name }));
    }

    fn def(_: *Gen, r: Ref) Def {
        return r.iface.defs.get(r.name).?;
    }

    fn mark(g: *Gen, it: *Iface, t: Type) Error!void {
        switch (t) {
            .prim, .string => {},
            .list, .option => |e| try g.mark(it, e.*),
            .stream, .future => |e| if (e) |x| try g.mark(it, x.*),
            .result => |r| {
                if (r.ok) |x| try g.mark(it, x.*);
                if (r.err) |x| try g.mark(it, x.*);
            },
            .tuple => |ts| for (ts) |x| try g.mark(it, x),
            .handle, .named => |n| {
                const r = try g.resolve(it, n);
                const gop = try g.marked.getOrPut(g.a, r.iface);
                if (!gop.found_existing) gop.value_ptr.* = .empty;
                if (gop.value_ptr.contains(r.name)) return;
                try gop.value_ptr.put(g.a, r.name, {});
                switch (g.def(r)) {
                    .alias => |x| try g.mark(r.iface, x),
                    .record => |fs| for (fs) |f| try g.mark(r.iface, f.ty),
                    .variant => |cs| for (cs) |c| if (c.ty) |x| try g.mark(r.iface, x),
                    .@"enum", .flags, .resource => {},
                }
            },
        }
    }

    fn layout(g: *Gen, it: *Iface, t: Type) Error!Layout {
        return switch (t) {
            .prim => |p| switch (p) {
                .bool, .u8, .s8 => .{ .size = 1, .alignment = 1 },
                .u16, .s16 => .{ .size = 2, .alignment = 2 },
                .u32, .s32, .f32, .char => .{ .size = 4, .alignment = 4 },
                .u64, .s64, .f64 => .{ .size = 8, .alignment = 8 },
            },
            .string, .list => .{ .size = 8, .alignment = 4 },
            .handle, .stream, .future => .{ .size = 4, .alignment = 4 },
            .option => |e| g.variantLayout(it, &.{ null, e.* }),
            .result => |r| g.variantLayout(it, &.{ if (r.ok) |x| x.* else null, if (r.err) |x| x.* else null }),
            .tuple => |ts| g.recordLayout(it, ts),
            .named => |n| {
                const r = try g.resolve(it, n);
                return switch (g.def(r)) {
                    .alias => |x| g.layout(r.iface, x),
                    .record => |fs| blk: {
                        const ts = try g.a.alloc(Type, fs.len);
                        for (fs, ts) |f, *x| x.* = f.ty;
                        break :blk g.recordLayout(r.iface, ts);
                    },
                    .variant => |cs| blk: {
                        const ts = try g.a.alloc(?Type, cs.len);
                        for (cs, ts) |c, *x| x.* = c.ty;
                        break :blk g.variantLayout(r.iface, ts);
                    },
                    .@"enum" => |ns| .{ .size = discSize(ns.len), .alignment = discSize(ns.len) },
                    .flags => |ns| blk: {
                        const s = try flagsSize(ns.len);
                        break :blk .{ .size = s, .alignment = s };
                    },
                    .resource => .{ .size = 4, .alignment = 4 },
                };
            },
        };
    }

    fn recordLayout(g: *Gen, it: *Iface, ts: []const Type) Error!Layout {
        var off: u32 = 0;
        var al: u32 = 1;
        for (ts) |t| {
            const l = try g.layout(it, t);
            off = alignTo(off, l.alignment) + l.size;
            al = @max(al, l.alignment);
        }
        return .{ .size = alignTo(off, al), .alignment = al };
    }

    fn variantLayout(g: *Gen, it: *Iface, cs: []const ?Type) Error!Layout {
        const d = discSize(cs.len);
        var size: u32 = 0;
        var al: u32 = 1;
        for (cs) |c| if (c) |t| {
            const l = try g.layout(it, t);
            size = @max(size, l.size);
            al = @max(al, l.alignment);
        };
        const total = @max(d, al);
        return .{ .size = alignTo(alignTo(d, al) + size, total), .alignment = total };
    }

    fn flatten(g: *Gen, it: *Iface, t: Type, out: *std.ArrayList(Core)) Error!void {
        switch (t) {
            .prim => |p| try out.append(g.a, switch (p) {
                .u64, .s64 => .i64,
                .f32 => .f32,
                .f64 => .f64,
                else => .i32,
            }),
            .string, .list => try out.appendSlice(g.a, &.{ .i32, .i32 }),
            .handle, .stream, .future => try out.append(g.a, .i32),
            .option => |e| try g.flattenVariant(it, &.{ null, e.* }, out),
            .result => |r| try g.flattenVariant(it, &.{ if (r.ok) |x| x.* else null, if (r.err) |x| x.* else null }, out),
            .tuple => |ts| for (ts) |x| try g.flatten(it, x, out),
            .named => |n| {
                const r = try g.resolve(it, n);
                switch (g.def(r)) {
                    .alias => |x| try g.flatten(r.iface, x, out),
                    .record => |fs| for (fs) |f| try g.flatten(r.iface, f.ty, out),
                    .variant => |cs| {
                        const ts = try g.a.alloc(?Type, cs.len);
                        for (cs, ts) |c, *x| x.* = c.ty;
                        try g.flattenVariant(r.iface, ts, out);
                    },
                    .@"enum", .resource => try out.append(g.a, .i32),
                    .flags => |ns| {
                        _ = try flagsSize(ns.len);
                        try out.append(g.a, .i32);
                    },
                }
            },
        }
    }

    fn flattenVariant(g: *Gen, it: *Iface, cs: []const ?Type, out: *std.ArrayList(Core)) Error!void {
        try out.append(g.a, .i32);
        var joined: std.ArrayList(Core) = .empty;
        for (cs) |c| if (c) |t| {
            var one: std.ArrayList(Core) = .empty;
            try g.flatten(it, t, &one);
            for (one.items, 0..) |x, i| {
                if (i < joined.items.len) {
                    const y = joined.items[i];
                    joined.items[i] = if (x == y) x else if ((x == .i32 and y == .f32) or (x == .f32 and y == .i32)) .i32 else .i64;
                } else try joined.append(g.a, x);
            }
        };
        try out.appendSlice(g.a, joined.items);
    }

    /// The streams and the futures of a function, in the order of the
    /// built-ins: the parameters and then the result, the inner type of a
    /// stream or a future before it.
    fn streams(g: *Gen, it: *Iface, t: Type, out: *std.ArrayList(Type), seen: *std.ArrayList([]const u8)) Error!void {
        switch (t) {
            .prim, .string, .handle => {},
            .list, .option => |e| try g.streams(it, e.*, out, seen),
            .stream, .future => |e| {
                if (e) |x| try g.streams(it, x.*, out, seen);
                try out.append(g.a, t);
            },
            .result => |r| {
                if (r.ok) |x| try g.streams(it, x.*, out, seen);
                if (r.err) |x| try g.streams(it, x.*, out, seen);
            },
            .tuple => |ts| for (ts) |x| try g.streams(it, x, out, seen),
            .named => |n| {
                const r = try g.resolve(it, n);
                switch (g.def(r)) {
                    .alias => |x| try g.streams(r.iface, x, out, seen),
                    .record => |fs| for (fs) |f| try g.streams(r.iface, f.ty, out, seen),
                    .variant => |cs| for (cs) |c| if (c.ty) |x| try g.streams(r.iface, x, out, seen),
                    .@"enum", .flags, .resource => {},
                }
            },
        }
    }

    /// The Zig expression of a type, as seen from the struct of `from`.
    fn zigType(g: *Gen, w: *Writer, from: *Iface, it: *Iface, t: Type) Error!void {
        switch (t) {
            .prim => |p| try w.writeAll(switch (p) {
                .bool => "bool",
                .u8 => "u8",
                .s8 => "i8",
                .u16 => "u16",
                .s16 => "i16",
                .u32, .char => "u32",
                .s32 => "i32",
                .u64 => "u64",
                .s64 => "i64",
                .f32 => "f32",
                .f64 => "f64",
            }),
            .string => try w.writeAll("String"),
            .handle, .stream, .future => try w.writeAll("u32"),
            .list => |e| {
                try w.writeAll("List(");
                try g.zigType(w, from, it, e.*);
                try w.writeAll(")");
            },
            .option => |e| {
                try w.writeAll("Option(");
                try g.zigType(w, from, it, e.*);
                try w.writeAll(")");
            },
            .result => |r| {
                try w.writeAll("Result(");
                if (r.ok) |x| try g.zigType(w, from, it, x.*) else try w.writeAll("void");
                try w.writeAll(", ");
                if (r.err) |x| try g.zigType(w, from, it, x.*) else try w.writeAll("void");
                try w.writeAll(")");
            },
            .tuple => |ts| {
                try w.writeAll("extern struct { ");
                for (ts, 0..) |x, i| {
                    try w.print("@\"{d}\": ", .{i});
                    try g.zigType(w, from, it, x);
                    try w.writeAll(if (i + 1 < ts.len) ", " else " ");
                }
                try w.writeAll("}");
            },
            .named => |n| {
                const r = try g.resolve(it, n);
                if (r.iface != from) try w.print("{s}.", .{try g.zigName(r.iface)});
                try w.print("{f}", .{std.zig.fmtId(try camel(g.a, r.name))});
            },
        }
    }

    fn typeText(g: *Gen, from: *Iface, it: *Iface, t: Type) Error![]const u8 {
        var aw: Writer.Allocating = .init(g.a);
        try g.zigType(&aw.writer, from, it, t);
        return aw.written();
    }

    /// Writes the bindings of the needed functions. Each line of `needed`
    /// is an interface and the name of a core import:
    /// `wasi:filesystem/types@0.3.2 [method]descriptor.stat`.
    pub fn write(g: *Gen, w: *Writer, needed: []const u8) Error!void {
        var want: std.AutoArrayHashMapUnmanaged(*Iface, std.ArrayList([]const u8)) = .empty;
        var lines = std.mem.tokenizeScalar(u8, needed, '\n');
        while (lines.next()) |raw| {
            const line = std.mem.trim(u8, raw, " \t\r");
            if (line.len == 0 or line[0] == '#') continue;
            var parts = std.mem.tokenizeAny(u8, line, " \t");
            const iid = parts.next().?;
            const fname = parts.next() orelse {
                std.debug.print("needed: no function in \"{s}\"\n", .{line});
                return error.Syntax;
            };
            const it = g.ifaces.get(iid) orelse {
                std.debug.print("needed: no interface {s}\n", .{iid});
                return error.Unknown;
            };
            if (std.mem.startsWith(u8, fname, "[resource-drop]")) {
                try g.mark(it, .{ .handle = fname["[resource-drop]".len..] });
            } else {
                const f = it.funcs.get(fname) orelse {
                    std.debug.print("needed: no function {s} in {s}\n", .{ fname, iid });
                    return error.Unknown;
                };
                for (f.params) |p| try g.mark(it, p.ty);
                if (f.result) |r| try g.mark(it, r);
            }
            const gop = try want.getOrPut(g.a, it);
            if (!gop.found_existing) gop.value_ptr.* = .empty;
            try gop.value_ptr.append(g.a, fname);
        }

        try w.writeAll(header);
        // The interfaces in the order of their names.
        var all: std.ArrayList(*Iface) = .empty;
        for (g.ifaces.values()) |it| if (want.contains(it) or g.marked.contains(it)) try all.append(g.a, it);
        std.mem.sort(*Iface, all.items, {}, struct {
            fn lt(_: void, x: *Iface, y: *Iface) bool {
                return std.mem.lessThan(u8, x.id, y.id);
            }
        }.lt);
        for (all.items) |it| {
            try w.print("\n/// The interface `{s}`.\npub const {s} = struct {{\n", .{ it.id, try g.zigName(it) });
            try w.print("    const module = \"{s}\";\n", .{it.id});
            var checks: std.ArrayList(u8) = .empty;
            if (g.marked.get(it)) |set| {
                // The definitions in the order of the WIT file.
                for (it.defs.keys()) |n| if (set.contains(n)) try g.writeDef(w, it, n, &checks);
            }
            if (want.get(it)) |fs| for (fs.items) |f| try g.writeFunc(w, it, f);
            if (checks.items.len > 0) try w.print("\n    comptime {{\n{s}    }}\n", .{checks.items});
            try w.writeAll("};\n");
        }
    }

    fn writeDef(g: *Gen, w: *Writer, it: *Iface, n: []const u8, checks: *std.ArrayList(u8)) Error!void {
        const zn = try camel(g.a, n);
        const id = std.zig.fmtId(zn);
        const d = it.defs.get(n).?;
        try w.writeAll("\n");
        switch (d) {
            .alias => |t| try w.print("    pub const {f} = {s};\n", .{ id, try g.typeText(it, it, t) }),
            .resource => {
                try w.print("    /// A handle of the resource `{s}`.\n    pub const {f} = u32;\n", .{ n, id });
            },
            .record => |fs| {
                try w.print("    pub const {f} = extern struct {{\n", .{id});
                for (fs) |f| try w.print("        {f}: {s},\n", .{ fieldId(try snake(g.a, f.name)), try g.typeText(it, it, f.ty) });
                try w.writeAll("    };\n");
            },
            .@"enum" => |ns| try g.writeEnum(w, "    ", id, ns),
            .flags => |ns| {
                const bits = 8 * try flagsSize(ns.len);
                try w.print("    pub const {f} = packed struct(u{d}) {{\n", .{ id, bits });
                for (ns) |f| try w.print("        {f}: bool = false,\n", .{fieldId(try snake(g.a, f))});
                if (ns.len < bits) try w.print("        _: u{d} = 0,\n", .{bits - ns.len});
                try w.writeAll("    };\n");
            },
            .variant => |cs| {
                var payload = false;
                for (cs) |c| payload = payload or c.ty != null;
                const names = try g.a.alloc([]const u8, cs.len);
                for (cs, names) |c, *x| x.* = c.name;
                if (!payload) {
                    try g.writeEnum(w, "    ", id, names);
                } else {
                    try w.print("    pub const {f} = extern struct {{\n        tag: Tag,\n        payload: extern union {{\n", .{id});
                    for (cs) |c| if (c.ty) |t| try w.print("            {f}: {s},\n", .{ fieldId(try snake(g.a, c.name)), try g.typeText(it, it, t) });
                    try w.writeAll("        },\n\n");
                    try g.writeEnum(w, "        ", std.zig.fmtId("Tag"), names);
                    try w.writeAll("    };\n");
                }
            },
        }
        const l = try g.layout(it, .{ .named = n });
        try checks.print(g.a, "        check({f}, {d}, {d});\n", .{ id, l.size, l.alignment });
    }

    fn writeEnum(g: *Gen, w: *Writer, indent: []const u8, id: std.zig.FormatId, ns: []const []const u8) Error!void {
        try w.print("{s}pub const {f} = enum(u{d}) {{\n", .{ indent, id, 8 * discSize(ns.len) });
        for (ns) |n| try w.print("{s}    {f},\n", .{ indent, fieldId(try snake(g.a, n)) });
        try w.print("{s}}};\n", .{indent});
    }

    fn writeFunc(g: *Gen, w: *Writer, it: *Iface, core: []const u8) Error!void {
        if (std.mem.startsWith(u8, core, "[resource-drop]")) {
            const r = core["[resource-drop]".len..];
            try w.print("\n    /// Drops a handle of `{s}`.\n", .{r});
            try writeExtern(w, "    ", try std.fmt.allocPrint(g.a, "drop_{s}", .{try snake(g.a, r)}), it.id, core, "(handle: u32) void");
            return;
        }
        const f = it.funcs.get(core).?;
        // The struct name: the WIT name with the resource in front.
        var wit_name = core;
        if (std.mem.indexOfScalar(u8, core, ']')) |i| wit_name = core[i + 1 ..];
        const sname = try snake(g.a, wit_name);
        try w.print("\n    /// `{s}`\n    pub const {f} = struct {{\n", .{ f.wit, std.zig.fmtId(sname) });
        var checks: std.ArrayList(u8) = .empty;

        var flat: std.ArrayList(Core) = .empty;
        var names: std.ArrayList([]const u8) = .empty;
        for (f.params) |p| {
            const start = flat.items.len;
            try g.flatten(it, p.ty, &flat);
            const k = flat.items.len - start;
            const base = try snake(g.a, p.name);
            for (0..k) |i| try names.append(g.a, if (k == 1) base else try std.fmt.allocPrint(g.a, "{s}_{d}", .{ base, i }));
        }
        var rflat: std.ArrayList(Core) = .empty;
        if (f.result) |r| try g.flatten(it, r, &rflat);

        const max_params: usize = if (f.is_async) max_flat_async_params else max_flat_params;
        const spill = flat.items.len > max_params;
        const ret_area = f.result != null and (f.is_async or rflat.items.len > max_flat_results);
        if (spill) {
            try w.writeAll("        /// The parameters in memory.\n        pub const Params = extern struct {\n");
            const ts = try g.a.alloc(Type, f.params.len);
            for (f.params, ts) |p, *x| {
                x.* = p.ty;
                try w.print("            {f}: {s},\n", .{ fieldId(try snake(g.a, p.name)), try g.typeText(it, it, p.ty) });
            }
            try w.writeAll("        };\n");
            const l = try g.recordLayout(it, ts);
            try checks.print(g.a, "            check(Params, {d}, {d});\n", .{ l.size, l.alignment });
        }
        if (ret_area) {
            const t = f.result.?;
            try w.print("        /// The return area.\n        pub const Ret = {s};\n", .{try g.typeText(it, it, t)});
            const l = try g.layout(it, t);
            try checks.print(g.a, "            check(Ret, {d}, {d});\n", .{ l.size, l.alignment });
        }

        const import = try std.fmt.allocPrint(g.a, "{s}{s}", .{ if (f.is_async) "[async-lower]" else "", core });
        var sig: Writer.Allocating = .init(g.a);
        const sw = &sig.writer;
        try sw.writeAll("(");
        var first = true;
        if (spill) {
            try sw.writeAll("params: u32");
            first = false;
        } else for (flat.items, names.items) |c, n| {
            if (!first) try sw.writeAll(", ");
            first = false;
            try sw.print("{f}: {s}", .{ std.zig.fmtId(n), c.zig() });
        }
        if (ret_area) try sw.print("{s}ret: u32", .{if (first) "" else ", "});
        const rtype = if (f.is_async) "u32" else if (ret_area or rflat.items.len == 0) "void" else rflat.items[0].zig();
        try sw.print(") {s}", .{rtype});
        try writeExtern(w, "        ", "call", it.id, import, sig.written());

        // The built-ins of the streams and the futures of the function.
        var sts: std.ArrayList(Type) = .empty;
        var seen: std.ArrayList([]const u8) = .empty;
        for (f.params) |p| try g.streams(it, p.ty, &sts, &seen);
        if (f.result) |r| try g.streams(it, r, &sts, &seen);
        for (sts.items, 0..) |st, i| {
            const is_stream = st == .stream;
            const kind = if (is_stream) "stream" else "future";
            const elem = if (is_stream) st.stream else st.future;
            try w.print("\n        /// The built-ins of `{s}` {d} of this function.\n        pub const {s}{d} = struct {{\n", .{ kind, i, kind, i });
            if (elem) |e| {
                try w.print("            pub const Elem = {s};\n", .{try g.typeText(it, it, e.*)});
                const l = try g.layout(it, e.*);
                try checks.print(g.a, "            check({s}{d}.Elem, {d}, {d});\n", .{ kind, i, l.size, l.alignment });
            } else try w.writeAll("            pub const Elem = void;\n");
            const ops = if (is_stream) [_][3][]const u8{
                .{ "new", "", "() u64" },
                .{ "read", "[async-lower]", "(end: u32, ptr: u32, len: u32) u32" },
                .{ "write", "[async-lower]", "(end: u32, ptr: u32, len: u32) u32" },
                .{ "cancel-read", "", "(end: u32) u32" },
                .{ "cancel-write", "", "(end: u32) u32" },
                .{ "drop-readable", "", "(end: u32) void" },
                .{ "drop-writable", "", "(end: u32) void" },
            } else [_][3][]const u8{
                .{ "new", "", "() u64" },
                .{ "read", "[async-lower]", "(end: u32, ptr: u32) u32" },
                .{ "write", "[async-lower]", "(end: u32, ptr: u32) u32" },
                .{ "cancel-read", "", "(end: u32) u32" },
                .{ "cancel-write", "", "(end: u32) u32" },
                .{ "drop-readable", "", "(end: u32) void" },
                .{ "drop-writable", "", "(end: u32) void" },
            };
            for (ops) |op| {
                const iname = try std.fmt.allocPrint(g.a, "{s}[{s}-{s}-{d}]{s}", .{ op[1], kind, op[0], i, core });
                try writeExtern(w, "            ", try snake(g.a, op[0]), it.id, iname, op[2]);
            }
            try w.writeAll("        };\n");
        }
        if (checks.items.len > 0) try w.print("\n        comptime {{\n{s}        }}\n", .{checks.items});
        try w.writeAll("    };\n");
    }
};

/// Writes `pub const NAME = @extern(...)` for the core import `import` of
/// `module`. `sig` is the parameter list and the result: `(end: u32) u32`.
/// `@extern` keeps the Zig name apart from the name of the import, so a
/// function struct `now` can hold the import `now`.
fn writeExtern(w: *Writer, indent: []const u8, name: []const u8, module: []const u8, import: []const u8, sig: []const u8) Error!void {
    const close = std.mem.lastIndexOfScalar(u8, sig, ')').?;
    try w.print("{s}pub const {f} = @extern(*const fn {s} callconv(.c){s}, .{{ .name = \"{s}\", .library_name = \"{s}\" }});\n", .{ indent, std.zig.fmtId(name), sig[0 .. close + 1], sig[close + 1 ..], import, module });
}

const header =
    \\//! The canonical ABI imports of WASI 0.3.2 that ztcl uses. `zig build
    \\//! witgen` writes this file from `wit/` and `tools/wasm/witgen/needed.txt`.
    \\//! Do not edit it. Each address and each handle is a `u32`, so the
    \\//! layouts are the same on each target. A comptime check compares the
    \\//! layout of each type with the size and the alignment of the canonical
    \\//! ABI.
    \\//!
    \\//! Copyright (c) 2026 Jeremy Collins
    \\//! SPDX-License-Identifier: BSD-2-Clause
    \\
    \\/// A `list<T>` in memory: the address of the first element and the count.
    \\pub fn List(comptime T: type) type {
    \\    return extern struct {
    \\        ptr: u32,
    \\        len: u32,
    \\
    \\        pub const Elem = T;
    \\    };
    \\}
    \\
    \\pub const String = List(u8);
    \\
    \\/// An `option<T>`: the case byte, 0 for `none` and 1 for `some`.
    \\pub fn Option(comptime T: type) type {
    \\    return extern struct { tag: u8, value: T };
    \\}
    \\
    \\/// A `result<T, E>`: the case byte, 0 for `ok` and 1 for `err`. `void`
    \\/// is a case with no value.
    \\pub fn Result(comptime T: type, comptime E: type) type {
    \\    if (T == void and E == void) return extern struct { tag: u8 };
    \\    if (E == void) return extern struct { tag: u8, payload: extern union { ok: T } };
    \\    if (T == void) return extern struct { tag: u8, payload: extern union { err: E } };
    \\    return extern struct { tag: u8, payload: extern union { ok: T, err: E } };
    \\}
    \\
    \\fn check(comptime T: type, comptime size: usize, comptime alignment: usize) void {
    \\    if (@sizeOf(T) != size or @alignOf(T) != alignment) @compileError("the layout of " ++ @typeName(T) ++ " is not the layout of the canonical ABI");
    \\}
    \\
;

/// A field name: a primitive name such as `type` needs no quotes.
fn fieldId(name: []const u8) std.zig.FormatId {
    return std.zig.fmtIdFlags(name, .{ .allow_primitive = true });
}

/// `descriptor-stat` to `descriptor_stat`, and `.` to `_`.
fn snake(a: Allocator, s: []const u8) Error![]const u8 {
    const out = try a.dupe(u8, s);
    for (out) |*c| {
        if (c.* == '-' or c.* == '.') c.* = '_';
    }
    return out;
}

/// `descriptor-stat` to `DescriptorStat`.
fn camel(a: Allocator, s: []const u8) Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var up = true;
    for (s) |c| {
        if (c == '-') {
            up = true;
            continue;
        }
        try out.append(a, if (up) std.ascii.toUpper(c) else c);
        up = false;
    }
    return out.items;
}

pub fn generate(a: Allocator, sources: []const Source, needed: []const u8) Error![]const u8 {
    var g: Gen = .{ .a = a };
    try g.parse(sources);
    var aw: Writer.Allocating = .init(a);
    try g.write(&aw.writer, needed);
    return aw.written();
}

test "the layout and the flattening of the canonical ABI" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text =
        \\package t:p@1.0.0;
        \\interface i {
        \\  use j.{e};
        \\  variant err { a, b, other(option<string>) }
        \\  flags fl { x, y }
        \\  record r { %type: u8, n: u64, o: option<u32> }
        \\  resource res {
        \\    m: async func(a: u64, b: u64, c: string) -> result<r, err>;
        \\  }
        \\  f: func(x: list<u8>, y: fl) -> tuple<stream<u8>, future<result<_, err>>>;
        \\  g: func() -> e;
        \\}
        \\interface j { enum e { p, q } }
    ;
    const out = try generate(a, &.{.{ .dir = "t", .path = "t.wit", .text = text }}, "t:p/i@1.0.0 [method]res.m\nt:p/i@1.0.0 f\nt:p/i@1.0.0 g\n");
    // The record: u8 at 0, u64 at 8, option<u32> at 16; size 24, alignment 8.
    try std.testing.expect(std.mem.indexOf(u8, out, "check(R, 24, 8);") != null);
    // option<string> is 12 bytes, so the variant is 16 bytes.
    try std.testing.expect(std.mem.indexOf(u8, out, "check(Err, 16, 4);") != null);
    // The async method has 5 flat parameters, so they go in memory.
    try std.testing.expect(std.mem.indexOf(u8, out, "fn (params: u32, ret: u32) callconv(.c) u32, .{ .name = \"[async-lower][method]res.m\"") != null);
    // Two flat results go to a return area.
    try std.testing.expect(std.mem.indexOf(u8, out, "fn (x_0: u32, x_1: u32, y: u32, ret: u32) callconv(.c) void, .{ .name = \"f\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "fn () callconv(.c) u64, .{ .name = \"[stream-new-0]f\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "fn (end: u32, ptr: u32) callconv(.c) u32, .{ .name = \"[async-lower][future-read-1]f\"") != null);
    // A type of another interface through `use`.
    try std.testing.expect(std.mem.indexOf(u8, out, "fn () callconv(.c) u32, .{ .name = \"g\", .library_name = \"t:p/i@1.0.0\" }") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "pub const E = enum(u8) {") != null);
}
