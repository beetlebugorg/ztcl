//! `ztcl init`: writes a new project from a template
//! (docs/dev/init-and-packages.md, section 1).
//!
//! A template is a list of files, each a path and a text that
//! `@embedFile` puts into the program, so `init` reads no file of an
//! install. The fill replaces six fields and no other text: `{{name}}`,
//! `{{Name}}` (the name with a capital first letter), `{{path}}` (the
//! import path of a library), `{{id}}`, `{{version}}` (the version of the
//! program, for `made-by`), and `{{tcl}}` (the Tcl release of
//! `--tcl`). It runs no Tcl. A template with another `{{` is an error of
//! the build. The paths of the files take the fields too, so
//! `lib/{{name}}.tcl` is the file of the name.
//!
//! `init` writes files only: no script of the template runs, no `git
//! init`, no network. It writes into a new folder, or with `--force` into
//! a folder that is not empty, and it never writes over a file. It prints
//! each file that it writes. ztk passes its own templates to `write`.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Io = std.Io;
const project = @import("project.zig");

pub const usage = "usage: ztcl init ?--library? ?--tcl 8.6|9.0|9.1? ?--force? NAME|PATH\n";

pub const File = struct { path: []const u8, text: []const u8 };

pub const Template = struct {
    name: []const u8,
    /// The number of the template, in `made-by`; a change increments it.
    number: u32,
    /// The Tcl release when `--tcl` is not given.
    tcl: []const u8,
    files: []const File,
};

pub const Fields = struct {
    name: []const u8,
    path: []const u8 = "",
    id: []const u8 = "",
    version: []const u8,
    tcl: []const u8,
};

const field_names = [_][]const u8{ "{{name}}", "{{Name}}", "{{path}}", "{{id}}", "{{version}}", "{{tcl}}" };

fn checked(comptime files: []const File) []const File {
    @setEvalBranchQuota(1_000_000);
    for (files) |f| for ([_][]const u8{ f.path, f.text }) |t| {
        var i: usize = 0;
        while (i + 1 < t.len) {
            if (fieldAt(t[i..])) |n| {
                i += n;
                continue;
            }
            // `{{{name}}}`: a brace and then a field.
            if (t[i] == '{' and t[i + 1] == '{' and fieldAt(t[i + 1 ..]) == null)
                @compileError("the template file " ++ f.path ++ " has a {{ that is not a field");
            i += 1;
        }
    };
    return files;
}

/// The length of the field at the start of `t`, or null.
fn fieldAt(t: []const u8) ?usize {
    for (field_names) |n| if (std.mem.startsWith(u8, t, n)) return n.len;
    return null;
}

pub const tool: Template = .{ .name = "tool", .number = 1, .tcl = "9.1", .files = checked(&.{
    .{ .path = "ztcl.project", .text = @embedFile("init/tool/ztcl.project") },
    .{ .path = "main.tcl", .text = @embedFile("init/tool/main.tcl") },
    .{ .path = "lib/{{name}}.tcl", .text = @embedFile("init/tool/lib/name.tcl") },
    .{ .path = "tests/{{name}}.test", .text = @embedFile("init/tool/tests/name.test") },
    .{ .path = "README.md", .text = @embedFile("init/tool/README.md") },
    .{ .path = ".gitignore", .text = @embedFile("init/tool/.gitignore") },
}) };

pub const library: Template = .{ .name = "library", .number = 1, .tcl = "8.6", .files = checked(&.{
    .{ .path = "ztcl.project", .text = @embedFile("init/library/ztcl.project") },
    .{ .path = "{{name}}.tcl", .text = @embedFile("init/library/name.tcl") },
    .{ .path = "tests/{{name}}.test", .text = @embedFile("init/library/tests/name.test") },
    .{ .path = "examples/hello.tcl", .text = @embedFile("init/library/examples/hello.tcl") },
    .{ .path = "docs/{{name}}.md", .text = @embedFile("init/library/docs/name.md") },
    .{ .path = "README.md", .text = @embedFile("init/library/README.md") },
    .{ .path = "LICENSE", .text = @embedFile("init/library/LICENSE") },
    .{ .path = ".gitignore", .text = @embedFile("init/library/.gitignore") },
}) };

/// The text `t` with the fields filled.
pub fn fill(a: std.mem.Allocator, t: []const u8, f: Fields) std.mem.Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    outer: while (i < t.len) {
        if (t[i] == '{') for (field_names) |n| if (std.mem.startsWith(u8, t[i..], n)) {
            if (std.mem.eql(u8, n, "{{Name}}")) {
                if (f.name.len > 0) try out.append(a, std.ascii.toUpper(f.name[0]));
                if (f.name.len > 1) try out.appendSlice(a, f.name[1..]);
            } else try out.appendSlice(a, if (std.mem.eql(u8, n, "{{name}}")) f.name else if (std.mem.eql(u8, n, "{{path}}")) f.path else if (std.mem.eql(u8, n, "{{id}}")) f.id else if (std.mem.eql(u8, n, "{{version}}")) f.version else f.tcl);
            i += n.len;
            continue :outer;
        };
        try out.append(a, t[i]);
        i += 1;
    }
    return out.toOwnedSlice(a);
}

/// The files of `tmpl` with the fields filled: their paths and texts.
pub fn render(a: std.mem.Allocator, tmpl: Template, f: Fields) std.mem.Allocator.Error![]const File {
    const out = try a.alloc(File, tmpl.files.len);
    for (tmpl.files, out) |src, *o| o.* = .{ .path = try fill(a, src.path, f), .text = try fill(a, src.text, f) };
    return out;
}

/// Writes the files of `tmpl` into the folder `dir` (relative to the
/// current folder), and prints each one to `out`. An error goes to
/// `err`, and the result is 1; else 0. With `force` the folder can have
/// files; a file of the template that is there already is an error in
/// each case, before any write.
pub fn write(io: Io, a: std.mem.Allocator, dir: []const u8, tmpl: Template, f: Fields, force: bool, out: *Io.Writer, err: *Io.Writer) !u8 {
    const cwd = Io.Dir.cwd();
    const files = try render(a, tmpl, f);
    if (cwd.openDir(io, dir, .{ .iterate = true })) |d_const| {
        var d = d_const;
        defer d.close(io);
        var it = d.iterate();
        const empty = (try it.next(io)) == null;
        if (!empty and !force) {
            try err.print("ztcl init: the folder {s} is not empty: give --force to write into it\n", .{dir});
            return 1;
        }
        for (files) |file| {
            if (d.access(io, file.path, .{})) |_| {
                try err.print("ztcl init: {s}/{s} is there already: init writes over no file\n", .{ dir, file.path });
                return 1;
            } else |_| {}
        }
    } else |_| {}
    try cwd.createDirPath(io, dir);
    var d = try cwd.openDir(io, dir, .{});
    defer d.close(io);
    for (files) |file| {
        if (std.fs.path.dirname(file.path)) |sub| try d.createDirPath(io, sub);
        try d.writeFile(io, .{ .sub_path = file.path, .data = file.text, .flags = .{ .exclusive = true } });
        try out.print("  {s}/{s}\n", .{ dir, file.path });
    }
    return 0;
}

/// `ztcl init ARG ...`: the words after `init`. Gives the exit status.
pub fn run(io: Io, a: std.mem.Allocator, args: []const []const u8, out: *Io.Writer, err: *Io.Writer) !u8 {
    const options = @import("build_options");
    const version: []const u8 = if (@hasDecl(options, "version")) options.version else "unknown";
    var lib = false;
    var force = false;
    var tcl: ?[]const u8 = null;
    var target: ?[]const u8 = null;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const w = args[i];
        if (std.mem.eql(u8, w, "--library")) {
            lib = true;
        } else if (std.mem.eql(u8, w, "--force")) {
            force = true;
        } else if (std.mem.eql(u8, w, "--tcl")) {
            i += 1;
            if (i >= args.len) return usageError(err);
            if (!std.mem.eql(u8, args[i], "8.6") and !std.mem.eql(u8, args[i], "9.1")) {
                try err.print("ztcl init: bad tcl \"{s}\": must be 8.6, 9.0, or 9.1\n", .{args[i]});
                return 64;
            }
            tcl = args[i];
        } else if (std.mem.eql(u8, w, "--id")) {
            try err.print("ztcl init: --id is for an app: ztk init makes apps\n", .{});
            return 64;
        } else if (w.len > 0 and w[0] == '-') {
            return usageError(err);
        } else if (target == null) {
            target = w;
        } else return usageError(err);
    }
    const t = target orelse return usageError(err);
    // The folder and the name are the last element of the path.
    const trimmed = std.mem.trimEnd(u8, t, "/");
    const name = std.fs.path.basenamePosix(trimmed);
    if (!project.validName(name)) {
        try err.print("ztcl init: bad name \"{s}\": a name has only a-z, 0-9, - and _, and starts with a letter\n", .{name});
        return 64;
    }
    if (!lib and std.mem.indexOfScalar(u8, trimmed, '/') != null) {
        try err.print("ztcl init: a path is for a library: give --library, or a name\n", .{});
        return 64;
    }
    const tmpl = if (lib) library else tool;
    const f: Fields = .{ .name = name, .path = trimmed, .version = version, .tcl = tcl orelse tmpl.tcl };
    try out.print("ztcl init: a {s} in {s}:\n", .{ tmpl.name, name });
    const status = try write(io, a, name, tmpl, f, force, out, err);
    if (status == 0) try out.print("Next: cd {s}\n", .{name});
    return status;
}

fn usageError(err: *Io.Writer) !u8 {
    try err.writeAll(usage);
    return 64;
}

const testing = std.testing;

/// Compares each file of `tmpl` for the fields with its golden copy in
/// `tests/init/GOLDEN/` (the tests run from the root of the repository).
fn expectGolden(tmpl: Template, f: Fields, golden: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = testing.io;
    const files = try render(a, tmpl, f);
    for (files) |file| {
        const path = try std.fs.path.join(a, &.{ "tests", "init", golden, file.path });
        const want = Io.Dir.cwd().readFileAlloc(io, path, a, .limited(1 << 20)) catch |e| {
            std.debug.print("no golden copy {s}: {s}\n", .{ path, @errorName(e) });
            return e;
        };
        // A checkout with CRLF line ends has the same text.
        const plain = try std.mem.replaceOwned(u8, a, want, "\r\n", "\n");
        testing.expectEqualStrings(plain, file.text) catch |e| {
            std.debug.print("the golden copy {s} differs\n", .{path});
            return e;
        };
    }
}

test "init: the tool and the library match their golden copies" {
    try expectGolden(tool, .{ .name = "foobar", .path = "foobar", .version = "VERSION", .tcl = "9.1" }, "tool");
    try expectGolden(library, .{ .name = "foobar", .path = "github.com/me/foobar", .version = "VERSION", .tcl = "8.6" }, "library");
}

test "init: the project file of each template reads with no error" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_]Template{ tool, library }) |tmpl| {
        const files = try render(a, tmpl, .{ .name = "foobar", .path = "github.com/me/foobar", .version = "1.0.0", .tcl = tmpl.tcl });
        const p = switch (try project.read(a, files[0].text)) {
            .ok => |p| p,
            .err => |e| {
                std.debug.print("{s}: line {d}: {s}\n", .{ tmpl.name, e.line, e.message });
                return error.TestUnexpectedResult;
            },
        };
        try testing.expectEqualStrings("foobar", p.name orelse std.fs.path.basenamePosix(p.path.?));
    }
}

test "init: the fill of the fields, and a field in braces" {
    const a = testing.allocator;
    const t = try fill(a, "provides {{{name}}} {{Name}} {{x}} {", .{ .name = "foo", .version = "1", .tcl = "9.1" });
    defer a.free(t);
    try testing.expectEqualStrings("provides {foo} Foo {{x}} {", t);
}
