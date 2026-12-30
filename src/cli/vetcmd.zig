//! `ztcl vet`: the command of `vet.zig` (ztcl#567). It reads the files
//! and the folders of its words, and prints one line for each finding, or
//! the list as JSON.
//!
//! The command runs no code of the files. It makes one interpreter with
//! no capability to ask for the names of the commands: the ones that
//! ztcl has, and the ones of a module of the program when a file has
//! `package require` of it.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const interp = @import("../interp/interp.zig");
const modules = @import("../modules.zig");
const lsp = @import("../lsp.zig");
const sys = @import("../sys.zig");
const vet = @import("../vet.zig");
const reftable = @import("../shell/reftable.zig");
const features = @import("../features_table.zig").table;
const isHelp = @import("usage.zig").isHelp;

pub const usage =
    \\usage: ztcl vet [-json] [-whole] [-known NAME,NAME] [FILE|FOLDER ...]
    \\
    \\Finds mistakes in Tcl code, and runs none of it. With no FILE it checks the
    \\current folder. In a FOLDER it reads the files *.tcl, *.tm, and *.test.
    \\
    \\Checks:
    \\  syntax   a brace, bracket, or quote with no end
    \\  command  a command that no file defines and that ztcl does not have
    \\  args     a call with a wrong count of arguments
    \\  expr     an expression with no braces
    \\  unset    a read of a variable that nothing in the proc sets
    \\  unused   a variable that is set in a proc and never read
    \\  return   a return in the script of catch, which does not end the proc
    \\
    \\Give the files of one program together: a name that one of them defines is
    \\known in all. A package that ztcl does not know, or a `source` with its path
    \\in a variable, can define any command. The check `command` is then off, and
    \\the last line on stderr names the commands that it did not check. -whole says
    \\that the files are the whole program, and keeps the check on.
    \\
    \\  -json             print a list of objects with file, line, column, check, and message
    \\  -whole            nothing but these files and ztcl defines a command
    \\  -known NAME,NAME  commands that a program in Zig or C adds, or a loader of the files
    \\
    \\The status is 0 with no finding, 1 with a finding, and 2 when a file cannot
    \\be read.
    \\
;

pub const max_file = 16 << 20;
pub const max_files = 20000;

/// Text of a file for a terminal. A control character is `\x1b`, so that the
/// file of a stranger cannot color the terminal or write a line of its own.
pub const Plain = struct {
    s: []const u8,

    pub fn format(p: Plain, w: *Io.Writer) Io.Writer.Error!void {
        for (p.s, 0..) |c, i| {
            // The bytes C2 80 to C2 9F are the controls U+0080 to U+009F.
            const c1 = c >= 0x80 and c < 0xa0 and i > 0 and p.s[i - 1] == 0xc2;
            if (c < 0x20 or c == 0x7f or c1) try w.print("\\x{x:0>2}", .{c}) else try w.writeByte(c);
        }
    }
};

test "vet: a control character of a file does not reach the terminal" {
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("a\\x1b[31m\\x0ab\xc2\\x9bé", try std.fmt.bufPrint(&buf, "{f}", .{Plain{ .s = "a\x1b[31m\nb\xc2\x9bé" }}));
}

/// The findings as JSON. A byte that is no UTF-8 becomes U+FFFD, as the writer
/// makes a list of numbers of such a text.
fn writeJson(a: Allocator, findings: []const vet.Finding, out: *Io.Writer) !void {
    const list = try a.dupe(vet.Finding, findings);
    for (list) |*f| {
        f.file = try std.fmt.allocPrint(a, "{f}", .{std.unicode.fmtUtf8(f.file)});
        f.message = try std.fmt.allocPrint(a, "{f}", .{std.unicode.fmtUtf8(f.message)});
    }
    try std.json.Stringify.value(list, .{ .whitespace = .indent_1 }, out);
}

test "vet: a name that is no UTF-8 is a text in JSON" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buf: [256]u8 = undefined;
    var out: Io.Writer = .fixed(&buf);
    try writeJson(arena.allocator(), &.{.{ .file = "b\xff.tcl", .line = 1, .column = 2, .check = .command, .message = "é\xfe" }}, &out);
    try std.testing.expect(std.mem.indexOf(u8, out.buffered(), "\"b\u{fffd}.tcl\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.buffered(), "\"é\u{fffd}\"") != null);
}

const Reader = struct {
    io: Io,
    a: Allocator,
    err: *Io.Writer,
    v: *vet.Vet,
    failed: bool = false,

    fn fail(r: *Reader, path: []const u8, e: anyerror) !void {
        r.failed = true;
        try r.err.print("ztcl vet: cannot read {f}: {t}\n", .{ Plain{ .s = path }, e });
    }

    fn file(r: *Reader, path: []const u8) !void {
        const src = Io.Dir.cwd().readFileAlloc(r.io, path, r.a, .limited(max_file)) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return r.fail(path, e),
        };
        // The same program gives the same output on each platform.
        const shown = if (std.fs.path.sep == '\\') try std.mem.replaceOwned(u8, r.a, path, "\\", "/") else path;
        try r.v.add(shown, src);
    }

    fn full(r: *Reader) bool {
        return r.v.files.items.len >= max_files;
    }
};

/// Gives each Tcl file below the folder `path` to `r.file`. `ztcl fmt` uses it too.
pub fn folder(r: anytype, path: []const u8, depth: u32) !void {
    var dir = Io.Dir.cwd().openDir(r.io, path, .{ .iterate = true }) catch |e| return r.fail(path, e);
    defer dir.close(r.io);
    var names: std.ArrayList(struct { name: []const u8, dir: bool }) = .empty;
    var it = dir.iterate();
    while (it.next(r.io) catch |e| return r.fail(path, e)) |ent| {
        const is_dir = ent.kind == .directory;
        if (!is_dir and ent.kind != .file) continue;
        if (ent.name[0] == '.' or (is_dir and skipped(ent.name))) continue;
        if (!is_dir and !isTcl(ent.name)) continue;
        try names.append(r.a, .{ .name = try r.a.dupe(u8, ent.name), .dir = is_dir });
    }
    for (names.items) |n| {
        if (r.full()) return;
        const p = if (std.mem.eql(u8, path, ".")) n.name else try std.fs.path.join(r.a, &.{ path, n.name });
        if (!n.dir) try r.file(p) else if (depth < 64) try folder(r, p, depth + 1);
    }
}

fn skipped(name: []const u8) bool {
    return std.mem.eql(u8, name, "node_modules") or std.mem.eql(u8, name, "zig-out") or std.mem.eql(u8, name, "zig-pkg");
}

fn isTcl(name: []const u8) bool {
    for ([_][]const u8{ ".tcl", ".tm", ".test" }) |x| if (std.mem.endsWith(u8, name, x)) return true;
    return false;
}

/// The commands of the interpreter and of the modules of the program.
const Names = struct {
    a: Allocator,
    it: *interp.Interp,

    const list_script =
        \\apply {{} {
        \\    set todo ::
        \\    set out {}
        \\    while {[llength $todo]} {
        \\        set todo [lassign $todo ns]
        \\        lappend todo {*}[namespace children $ns]
        \\        foreach c [info commands [string trimright $ns :]::*] {lappend out [string range $c 2 end]}
        \\    }
        \\    return $out
        \\}}
    ;

    fn list(n: *Names, v: *vet.Vet) Allocator.Error!void {
        const got = n.it.eval(list_script) catch return;
        const text = n.it.str(got) catch return;
        var words = std.mem.tokenizeScalar(u8, text, ' ');
        while (words.next()) |w| try v.extra.put(v.a, try v.a.dupe(u8, std.mem.trim(u8, w, "{}")), {});
    }

    fn listed(n: *Names, v: *vet.Vet) Allocator.Error!bool {
        try n.list(v);
        return true;
    }

    /// The packages of `src/lib/` that keep to the namespace of their name.
    fn inLibrary(name: []const u8) bool {
        for ([_][]const u8{ "http", "cookiejar", "msgcat", "platform", "platform::shell", "opt", "safe", "ztcl::websocket", "ztcl::cdp", "ztcl::browser" }) |p| if (std.mem.eql(u8, p, name)) return true;
        return false;
    }

    /// Loads a module of the program and adds its commands. False for
    /// each other package.
    fn load(ctx: *anyopaque, v: *vet.Vet, name: []const u8) Allocator.Error!bool {
        const n: *Names = @ptrCast(@alignCast(ctx));
        if (std.mem.eql(u8, name, "Tcl") or std.mem.eql(u8, name, "TclOO")) return true;
        if (std.mem.eql(u8, name, "tcltest")) {
            _ = n.it.eval(@import("testcmd.zig").tcltest) catch return false;
        } else {
            const ours = modules.find(name) != null;
            if (!ours and !inLibrary(name) and reftable.entry(name) == null) return false;
            // A module can need a capability, and a package of the library
            // needs its file. Then each name of its namespace is known.
            const cmd = try std.fmt.allocPrint(n.a, "package require {s}", .{name});
            if (ours) {
                if (n.it.eval(cmd)) |_| return n.listed(v) else |_| {}
            }
            try v.spaces.append(v.a, name);
            return true;
        }
        return n.listed(v);
    }
};

/// The start from the program: `args` are the words after `vet`. Gives
/// the exit code.
pub fn start(io: Io, gpa: Allocator, arena: Allocator, args: []const [:0]const u8) !u8 {
    var out_buf: [8192]u8 = undefined;
    var out: Io.File.Writer = .initStreaming(sys.stdFile(.stdout()), io, &out_buf);
    defer out.interface.flush() catch {};
    var err_buf: [1024]u8 = undefined;
    var err: Io.File.Writer = .initStreaming(sys.stdFile(.stderr()), io, &err_buf);
    defer err.interface.flush() catch {};
    return run(io, gpa, arena, args, &out.interface, &err.interface);
}

pub fn run(io: Io, gpa: Allocator, a: Allocator, args: []const [:0]const u8, out: *Io.Writer, err: *Io.Writer) !u8 {
    var json = false;
    var whole = false;
    var known: std.ArrayList([]const u8) = .empty;
    var words = args;
    while (words.len > 0 and words[0].len > 1 and words[0][0] == '-') : (words = words[1..]) {
        if (isHelp(words[0])) {
            try out.writeAll(usage);
            return 0;
        }
        if (std.mem.eql(u8, words[0], "--")) {
            words = words[1..];
            break;
        }
        if (std.mem.eql(u8, words[0], "-json") or std.mem.eql(u8, words[0], "--json")) {
            json = true;
            continue;
        }
        if (std.mem.eql(u8, words[0], "-whole")) {
            whole = true;
            continue;
        }
        if (std.mem.eql(u8, words[0], "-known") and words.len > 1) {
            words = words[1..];
            var it = std.mem.tokenizeScalar(u8, words[0], ',');
            while (it.next()) |w| try known.append(a, w);
            continue;
        }
        try err.print("ztcl vet: unknown option {s}\n{s}", .{ words[0], usage });
        return 64;
    }
    var it: interp.Interp = undefined;
    try it.init(gpa);
    defer it.deinit();
    var names: Names = .{ .a = a, .it = &it };
    var v: vet.Vet = .{ .a = a, .whole = whole, .ctx = &names, .load = Names.load };
    try names.list(&v);
    // The interpreter has no capability, so it lacks the commands of them.
    for (features) |f| if (f.kind == .capability) for (f.commands) |c| {
        if (std.mem.endsWith(u8, c, "::")) try v.spaces.append(a, c[0 .. c.len - 2]) else try v.extra.put(a, c, {});
    };
    for (known.items) |w| try v.extra.put(a, w, {});

    var r: Reader = .{ .io = io, .a = a, .err = err, .v = &v };
    if (words.len == 0) {
        try folder(&r, ".", 0);
        // A large folder takes a while.
        try err.print("ztcl vet: the folder ., {d} file{s}\n", .{ v.files.items.len, if (v.files.items.len == 1) "" else "s" });
        try err.flush();
    }
    for (words) |w| {
        const st = Io.Dir.cwd().statFile(io, w, .{}) catch |e| {
            try r.fail(w, e);
            continue;
        };
        if (st.kind == .directory) try folder(&r, w, 0) else try r.file(w);
    }
    try v.run();
    // The parser of the interpreter finds each open delimiter.
    for (v.files.items) |f| {
        var idx = try lsp.Index.build(gpa, f.src);
        defer idx.deinit();
        for (idx.diags) |d| try v.findings.append(a, .{
            .file = f.path,
            .line = d.range.start.line + 1,
            .column = d.range.start.character + 1,
            .check = .syntax,
            .message = try a.dupe(u8, d.message),
        });
    }
    v.sort();
    if (json) {
        try writeJson(a, v.findings.items, out);
        try out.writeByte('\n');
    } else for (v.findings.items) |f| try out.print("{f}:{d}: {f}\n", .{ Plain{ .s = f.file }, f.line, Plain{ .s = f.message } });
    try out.flush();
    // After the findings, so that nobody takes the list for a full one.
    if (v.opaque_at) |o| if (v.unchecked > 0) {
        try err.print("ztcl vet: NOT CHECKED: {d} call{s} of commands that ztcl does not know:", .{ v.unchecked, if (v.unchecked == 1) "" else "s" });
        const shown = @min(v.unchecked_names.items.len, 8);
        for (v.unchecked_names.items[0..shown], 0..) |n, k| try err.print("{s} {f}", .{ if (k > 0) "," else "", Plain{ .s = n } });
        if (v.unchecked_names.items.len > shown) try err.print(", and {d} more", .{v.unchecked_names.items.len - shown});
        try err.print("\n  because {f}:{d}: {f}.\n", .{ Plain{ .s = o.file }, o.line, Plain{ .s = o.message } });
        if (!whole) try err.writeAll("  If these files are the whole program, use -whole.\n");
    };
    if (r.failed) return 2;
    return if (v.findings.items.len > 0) 1 else 0;
}
