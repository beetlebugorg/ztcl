//! The commands in Rust and Go of a project: the extensions of
//! `ztcl run` and `ztcl build` (ztcl#2379, docs/project-commands.md).
//!
//! `plan` lists the extensions: the entries of the key `extensions` of
//! the project file, or else each folder of the project (the project
//! folder and the folders right under it) with a `Cargo.toml` or a
//! `go.mod`. `build` checks the sources of each one, compiles a crate
//! to `wasm32-wasip1` with cargo or a Go package to `wasip1` with
//! `go build -buildmode=c-shared`, and loads the module in a probe
//! interpreter, as the program will. The module goes into the program
//! as `ext/N-NAME.wasm`, and a first script, `ext/load.tcl`, loads each
//! one at start with `ztcl::wasm package` in its namespace (`::rust` or
//! `::go` by default). A module whose sources did not change comes from
//! `build/ext/cache`, with no cargo or go and no probe.
//!
//! Sources that cannot give a command are an error with a finding: a
//! code, the file and the line, what the build found, and the smallest
//! fix to copy, with the Tcl line that calls the command and the anchor
//! of the docs. The findings are for a person and for an AI agent
//! alike: `ztcl build -json` writes each one as a line of JSON. The
//! checks read the sources as text, before the compiler runs, so they
//! name the cause where the compiler would give a long error: Rust has
//! `bin-crate`, `no-sdk`, `no-commands`, `two-lists`, `signature`, and
//! `not-listed` (a warning); Go has `no-module`, `no-sdk`, `not-main`,
//! `no-import` (such as a program with code in `func main`),
//! `no-commands`, `no-main`, and `not-listed`, and its `signature`
//! comes from the error of go. The probe gives `clash` (a command with
//! the name of a command of the namespace) and `no-commands`. An entry
//! with `helper 1` gets no check of its commands.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const builtin = @import("builtin");
const project = @import("project.zig");
const wb = @import("../wasmbundle.zig");
const Interp = @import("../interp/interp.zig").Interp;
const vfs = @import("../vfs.zig");
const zipwrite = @import("../zipwrite.zig");

/// The name of the script that loads the modules.
pub const loader_name = "ext/load.tcl";

pub const docs_url = "https://beetlebug.org/ztcl/project-commands/";
/// The dependency line of the SDK for a fix.
pub const dep_line = "ztcl = { package = \"ztcl-ext\", git = \"https://github.com/beetlebugorg/ztcl\" }";

/// One extension.
pub const Ext = struct {
    /// The folder of the crate, relative to the project.
    path: []const u8,
    /// `rust` or `go`.
    lang: []const u8 = "rust",
    /// `wasm`, or `native`: Rust linked into the program.
    mode: []const u8 = "wasm",
    /// The namespace of its commands: `::` for the global one.
    ns: []const u8 = "::rust",
    /// Pairs of the name of the SDK and the name in Tcl.
    names: []const []const u8 = &.{},
    /// No check of its commands.
    helper: bool = false,
    /// The project has `native` in `allow`.
    native_ok: bool = false,
};

/// The options of `buildWith`.
pub const Opts = struct {
    /// The target of the program, such as `x86_64-linux`.
    target: []const u8 = @tagName(builtin.cpu.arch) ++ "-" ++ @tagName(builtin.os.tag),
    /// The file `libztcl-runtime.a` of the target, for the mode native.
    runtime_lib: ?[]const u8 = null,
    /// A build of `ztcl run`, which does not link a program.
    run: bool = false,
};

/// One finding of the build.
pub const Diag = struct {
    code: []const u8,
    /// `error` or `warning`.
    level: []const u8 = "error",
    file: []const u8,
    line: u32 = 0,
    message: []const u8,
    hint: []const u8 = "",
    /// The text to copy, or empty.
    fix: []const u8 = "",
    /// The Tcl line that calls a command, or empty.
    call: []const u8 = "",

    pub fn docs(d: Diag, a: Allocator) ![]const u8 {
        return std.fmt.allocPrint(a, "{s}#{s}", .{ docs_url, d.code });
    }
};

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// The extensions of the project in the current folder.
pub fn plan(io: Io, a: Allocator, dir: Io.Dir, proj: project.Project) ![]Ext {
    const exts = try planOf(io, a, dir, proj);
    for (exts) |*e| e.native_ok = has(proj.allow, "native");
    return exts;
}

fn planOf(io: Io, a: Allocator, dir: Io.Dir, proj: project.Project) ![]Ext {
    var out: std.ArrayList(Ext) = .empty;
    if (proj.extensions) |list| {
        for (list) |d| {
            var e: Ext = .{ .path = "" };
            var ns_given = false;
            for (d) |q| {
                if (eql(q.key, "path")) e.path = q.value;
                if (eql(q.key, "lang")) e.lang = q.value;
                if (eql(q.key, "mode")) e.mode = q.value;
                if (eql(q.key, "namespace")) ns_given = true;
                if (eql(q.key, "namespace")) e.ns = if (std.mem.trim(u8, q.value, " {}").len == 0) "::" else q.value;
                if (eql(q.key, "names")) {
                    var l: std.ArrayList([]const u8) = .empty;
                    var it = std.mem.tokenizeAny(u8, q.value, " \t\r\n");
                    while (it.next()) |w| try l.append(a, w);
                    e.names = l.items;
                }
                if (eql(q.key, "helper")) e.helper = eql(q.value, "1");
            }
            if (!langGiven(d) and isGo(io, a, dir, e.path)) e.lang = "go";
            if (!ns_given and eql(e.lang, "go")) e.ns = "::go";
            try out.append(a, e);
        }
        return out.items;
    }
    if (isFile(io, dir, "Cargo.toml")) try out.append(a, .{ .path = "." });
    if (isFile(io, dir, "go.mod")) try out.append(a, .{ .path = ".", .lang = "go", .ns = "::go" });
    var top = dir.openDir(io, ".", .{ .iterate = true }) catch return out.items;
    defer top.close(io);
    var names: std.ArrayList([]const u8) = .empty;
    var walk = top.iterate();
    while (try walk.next(io)) |e| {
        if (e.kind != .directory or e.name.len == 0 or e.name[0] == '.') continue;
        if (eql(e.name, "build") or eql(e.name, "target")) continue;
        const toml = try slashJoin(a, &.{ e.name, "Cargo.toml" });
        const mod = try slashJoin(a, &.{ e.name, "go.mod" });
        if (isFile(io, dir, toml) or isFile(io, dir, mod)) try names.append(a, try a.dupe(u8, e.name));
    }
    std.mem.sort([]const u8, names.items, {}, struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.lt);
    for (names.items) |n| try out.append(a, if (isGo(io, a, dir, n)) .{ .path = n, .lang = "go", .ns = "::go" } else .{ .path = n });
    return out.items;
}

fn langGiven(d: []const project.Pair) bool {
    for (d) |q| if (eql(q.key, "lang")) return true;
    return false;
}

fn isGo(io: Io, a: Allocator, dir: Io.Dir, path: []const u8) bool {
    if (std.mem.endsWith(u8, path, ".go")) return true;
    const mod = slashJoin(a, &.{ path, "go.mod" }) catch return false;
    return isFile(io, dir, mod);
}

fn isFile(io: Io, dir: Io.Dir, path: []const u8) bool {
    const st = dir.statFile(io, path, .{}) catch return false;
    return st.kind == .file;
}

/// What `build` gives: the entries for the program and the findings.
pub const Built = struct {
    /// The program that `ztcl build` links for the mode native, with
    /// the runtime and the crates: the runtime of the program.
    runtime: ?[]const u8 = null,
    entries: []const wb.Entry = &.{},
    diags: []const Diag = &.{},
    failed: bool = false,
};

/// A source file of a crate and its text.
const Source = struct { path: []const u8, text: []const u8 };

/// The `.rs` files below `src` of a crate.
fn sources(io: Io, a: Allocator, top: Io.Dir, crate: []const u8) ![]Source {
    return sourcesOf(io, a, top, try slashJoin(a, &.{ crate, "src" }), ".rs", true);
}

/// The `.go` files of a Go package, with no tests.
fn goSources(io: Io, a: Allocator, top: Io.Dir, pkg: []const u8) ![]Source {
    const all = try sourcesOf(io, a, top, pkg, ".go", false);
    var out: std.ArrayList(Source) = .empty;
    for (all) |x| if (!std.mem.endsWith(u8, x.path, "_test.go")) try out.append(a, x);
    return out.items;
}

/// The files with the end `ext` below the folder `src`, in all its
/// folders when `deep`.
fn sourcesOf(io: Io, a: Allocator, top: Io.Dir, src: []const u8, ext: []const u8, deep: bool) ![]Source {
    var out: std.ArrayList(Source) = .empty;
    var dir = top.openDir(io, src, .{ .iterate = true }) catch return out.items;
    defer dir.close(io);
    var w = try dir.walk(a);
    defer w.deinit();
    while (try w.next(io)) |e| {
        if (e.kind != .file or !std.mem.endsWith(u8, e.path, ext)) continue;
        if (!deep and std.mem.indexOfAny(u8, e.path, "/\\") != null) continue;
        const p = try slashJoin(a, &.{ src, e.path });
        const text = top.readFileAlloc(io, p, a, .limited(4 << 20)) catch continue;
        try out.append(a, .{ .path = p, .text = text });
    }
    std.mem.sort(Source, out.items, {}, struct {
        fn lt(_: void, x: Source, y: Source) bool {
            return std.mem.lessThan(u8, x.path, y.path);
        }
    }.lt);
    return out.items;
}

/// The path of a file of the project from its parts, with / on each
/// host, so a finding gives the same path on Windows. The walker of
/// Windows gives \ in a path, so it becomes / too.
fn slashJoin(a: Allocator, parts: []const []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    for (parts) |part| {
        if (part.len == 0) continue;
        const ends = out.items.len > 0 and (out.items[out.items.len - 1] == '/' or out.items[out.items.len - 1] == '\\');
        if (out.items.len > 0 and !ends) try out.append(a, '/');
        try out.appendSlice(a, part);
    }
    std.mem.replaceScalar(u8, out.items, '\\', '/');
    return out.items;
}

/// The line (from 1) of the byte `at` of `text`.
fn lineOf(text: []const u8, at: usize) u32 {
    return @intCast(std.mem.count(u8, text[0..at], "\n") + 1);
}

/// A `fn NAME(args: &[&str])` of a command, outside comments: the
/// name and the line.
const PubFn = struct { name: []const u8, line: u32, file: []const u8 };

fn commandFns(a: Allocator, s: Source) ![]PubFn {
    var out: std.ArrayList(PubFn) = .empty;
    var at: usize = 0;
    while (std.mem.indexOfPos(u8, s.text, at, "fn ")) |k| : (at = k + 3) {
        if (k > 0 and (std.ascii.isAlphanumeric(s.text[k - 1]) or s.text[k - 1] == '_')) continue;
        var e = k + 3;
        while (e < s.text.len and (std.ascii.isAlphanumeric(s.text[e]) or s.text[e] == '_')) e += 1;
        const name = s.text[k + 3 .. e];
        if (name.len == 0 or eql(name, "main")) continue;
        const rest = s.text[e..@min(s.text.len, e + 40)];
        if (std.mem.indexOf(u8, rest, "&[&str]") == null) continue;
        try out.append(a, .{ .name = name, .line = lineOf(s.text, k), .file = s.path });
    }
    return out.items;
}

/// The names in the `ztcl::commands!(...)` calls of the sources.
fn listedNames(a: Allocator, srcs: []const Source) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (srcs) |s| {
        var at: usize = 0;
        while (std.mem.indexOfPos(u8, s.text, at, "commands!(")) |k| : (at = k + 10) {
            const end = std.mem.indexOfScalarPos(u8, s.text, k, ')') orelse break;
            var it = std.mem.tokenizeAny(u8, s.text[k + 10 .. end], ", \t\r\n");
            while (it.next()) |n| try out.append(a, n);
        }
    }
    return out.items;
}

/// Whether `Cargo.toml` names the SDK: the package `ztcl-ext`, or a
/// dependency `ztcl`.
fn hasSdk(toml: []const u8) bool {
    if (std.mem.indexOf(u8, toml, "ztcl-ext") != null) return true;
    var lines = std.mem.splitScalar(u8, toml, '\n');
    while (lines.next()) |l| {
        const t = std.mem.trimStart(u8, l, " \t");
        if (std.mem.startsWith(u8, t, "ztcl ") or std.mem.startsWith(u8, t, "ztcl=") or std.mem.startsWith(u8, t, "ztcl.")) return true;
    }
    return false;
}

fn has(list: []const []const u8, name: []const u8) bool {
    for (list) |x| if (eql(x, name)) return true;
    return false;
}

/// The checks of a crate before cargo runs.
fn check(io: Io, a: Allocator, dir: Io.Dir, e: Ext, srcs: []const Source, diags: *std.ArrayList(Diag)) !bool {
    const toml_path = try slashJoin(a, &.{ e.path, "Cargo.toml" });
    const toml = dir.readFileAlloc(io, toml_path, a, .limited(1 << 20)) catch {
        try diags.append(a, .{ .code = "no-crate", .file = toml_path, .message = "the extension has no Cargo.toml", .hint = "an extension in Rust is a library crate: run `cargo init --lib` in its folder" });
        return false;
    };
    const fns = blk: {
        var l: std.ArrayList(PubFn) = .empty;
        for (srcs) |s| try l.appendSlice(a, try commandFns(a, s));
        break :blk l.items;
    };
    const example = if (fns.len > 0) fns[0].name else "greet";
    const ns_call = if (eql(e.ns, "::")) "" else std.mem.trimStart(u8, e.ns, ":");
    const call = try std.fmt.allocPrint(a, "{s}{s}{s} World", .{ ns_call, if (ns_call.len > 0) "::" else "", example });
    var ok = true;
    if (eql(e.mode, "native")) {
        // The crate is a dependency of the program: a library, of the
        // type rlib (`lib`, the default of a crate with src/lib.rs).
        const lib_rs = try slashJoin(a, &.{ e.path, "src", "lib.rs" });
        const typed = std.mem.indexOf(u8, toml, "crate-type") != null;
        const rlib = std.mem.indexOf(u8, toml, "\"rlib\"") != null or std.mem.indexOf(u8, toml, "\"lib\"") != null;
        if (if (typed) !rlib else !isFile(io, dir, lib_rs)) {
            try diags.append(a, .{
                .code = "no-rlib",
                .file = toml_path,
                .message = "the mode native links the crate into the program: it needs a library of the type rlib",
                .hint = "add rlib to the types of the crate, and keep the commands in src/lib.rs",
                .fix = "[lib]\ncrate-type = [\"cdylib\", \"rlib\"]",
                .call = call,
            });
            ok = false;
        }
    } else if (std.mem.indexOf(u8, toml, "cdylib") == null) {
        const main_rs = try slashJoin(a, &.{ e.path, "src", "main.rs" });
        const is_bin = isFile(io, dir, main_rs);
        try diags.append(a, .{
            .code = "bin-crate",
            .file = if (is_bin) main_rs else toml_path,
            .message = if (is_bin) "a bin crate with fn main: a command needs a library crate of the type cdylib" else "the crate is not of the type cdylib",
            .hint = "add the [lib] section to Cargo.toml, and move the commands to src/lib.rs",
            .fix = "[lib]\ncrate-type = [\"cdylib\"]",
            .call = call,
        });
        ok = false;
    }
    if (!hasSdk(toml)) {
        try diags.append(a, .{
            .code = "no-sdk",
            .file = toml_path,
            .message = "Cargo.toml has no dependency on the SDK of ztcl (the crate ztcl-ext)",
            .hint = "add the line to the [dependencies] section of Cargo.toml",
            .fix = dep_line,
            .call = call,
        });
        ok = false;
    }
    if (e.helper) return ok;
    const listed = try listedNames(a, srcs);
    var registers = listed.len > 0;
    for (srcs) |s| {
        if (std.mem.indexOf(u8, s.text, "ztcl::register(") != null) registers = true;
    }
    if (!registers) {
        const lib_rs = try slashJoin(a, &.{ e.path, "src", "lib.rs" });
        const found = if (fns.len > 0)
            try std.fmt.allocPrint(a, "fn {s}(args: &[&str]) at line {d}, and no ztcl::commands! call", .{ fns[0].name, fns[0].line })
        else
            "no ztcl::commands! call and no function of a command";
        const fix = if (fns.len > 0) blk: {
            var names: std.ArrayList(u8) = .empty;
            for (fns, 0..) |f, i| {
                if (i > 0) try names.appendSlice(a, ", ");
                try names.appendSlice(a, f.name);
            }
            break :blk try std.fmt.allocPrint(a, "ztcl::commands!({s});", .{names.items});
        } else "fn greet(args: &[&str]) -> Result<String, String> {\n    Ok(format!(\"hello {}\", args.join(\" \")))\n}\nztcl::commands!(greet);";
        try diags.append(a, .{
            .code = "no-commands",
            .file = if (fns.len > 0) fns[0].file else lib_rs,
            .line = if (fns.len > 0) fns[0].line else 0,
            .message = try std.fmt.allocPrint(a, "the crate registers no command: {s}", .{found}),
            .hint = "name each command in ztcl::commands! at the end of src/lib.rs; a command is fn(&[&str]) -> String or Result<String, String>",
            .fix = fix,
            .call = call,
        });
        return false;
    }
    for (fns) |f| {
        if (has(listed, f.name)) continue;
        try diags.append(a, .{
            .code = "not-listed",
            .level = "warning",
            .file = f.file,
            .line = f.line,
            .message = try std.fmt.allocPrint(a, "fn {s} has the signature of a command, and no ztcl::commands! names it", .{f.name}),
            .hint = "add it to ztcl::commands!, or give the entry helper 1 in the project file if it only helps",
            .fix = try std.fmt.allocPrint(a, "ztcl::commands!({s}, {s});", .{ try std.mem.join(a, ", ", listed), f.name }),
        });
    }
    // One `commands!` for each crate: each call defines the same exports.
    var calls: usize = 0;
    var second: ?PubFn = null;
    for (srcs) |src| {
        var at: usize = 0;
        while (std.mem.indexOfPos(u8, src.text, at, "commands!(")) |k| : (at = k + 10) {
            calls += 1;
            if (calls == 2) second = .{ .name = "", .line = lineOf(src.text, k), .file = src.path };
        }
    }
    if (second) |w| {
        try diags.append(a, .{
            .code = "two-lists",
            .file = w.file,
            .line = w.line,
            .message = try std.fmt.allocPrint(a, "the crate calls ztcl::commands! {d} times, and a crate has one list of commands", .{calls}),
            .hint = "put each command in one call of ztcl::commands!",
            .fix = try std.fmt.allocPrint(a, "ztcl::commands!({s});", .{try std.mem.join(a, ", ", listed)}),
        });
        ok = false;
    }
    // A function of `commands!` with other parameters.
    for (listed) |name| {
        const at = try findFn(a, srcs, name) orelse continue;
        const params = std.mem.trim(u8, at.params, " \t\r\n,");
        const colon = std.mem.indexOfScalar(u8, params, ':') orelse params.len;
        const ty = std.mem.trim(u8, params[@min(colon + 1, params.len)..], " \t\r\n");
        if (std.mem.indexOfScalar(u8, params, ',') == null and (eql(ty, "&[&str]") or std.mem.startsWith(u8, ty, "&'"))) continue;
        try diags.append(a, .{
            .code = "signature",
            .file = at.file,
            .line = at.line,
            .message = try std.fmt.allocPrint(a, "fn {s}({s}) is in ztcl::commands!, and a command has the one parameter args: &[&str]", .{ name, params }),
            .hint = "a command is fn(args: &[&str]) -> R, where R is String, &str, (), or Result<T, E> with T and E that have to_string; it reads its arguments from args",
            .fix = try std.fmt.allocPrint(a, "fn {s}(args: &[&str]) -> Result<String, String> {{\n    Ok(args.join(\" \"))\n}}", .{name}),
            .call = try std.fmt.allocPrint(a, "{s}::{s} a b", .{ std.mem.trimStart(u8, e.ns, ":"), name }),
        });
        ok = false;
    }
    return ok;
}

/// The definition `fn NAME(PARAMS)` in the sources.
fn findFn(a: Allocator, srcs: []const Source, name: []const u8) !?struct { file: []const u8, line: u32, params: []const u8 } {
    const pat = try std.fmt.allocPrint(a, "fn {s}(", .{name});
    for (srcs) |s| {
        var at: usize = 0;
        while (std.mem.indexOfPos(u8, s.text, at, pat)) |k| : (at = k + pat.len) {
            if (k > 0 and (std.ascii.isAlphanumeric(s.text[k - 1]) or s.text[k - 1] == '_')) continue;
            const open = k + pat.len;
            var depth: usize = 1;
            var j = open;
            while (j < s.text.len and depth > 0) : (j += 1) {
                if (s.text[j] == '(') depth += 1;
                if (s.text[j] == ')') depth -= 1;
            }
            if (depth != 0) return null;
            return .{ .file = s.path, .line = lineOf(s.text, k), .params = s.text[open .. j - 1] };
        }
    }
    return null;
}

/// The folders of the rustup of Homebrew. Homebrew installs rustup
/// keg-only, so these folders are not on PATH, and the cargo of the
/// formula `rust` comes first. That cargo has no targets of rustup.
const rustup_kegs = [_][]const u8{ "/opt/homebrew/opt/rustup/bin", "/usr/local/opt/rustup/bin" };

/// The finding of a Rust with no standard library of `triple`. On macOS
/// with a keg of rustup, the fix puts the folder of the keg first on PATH.
fn noTargetDiag(io: Io, a: Allocator, file: []const u8, triple: []const u8) !Diag {
    var keg: ?[]const u8 = null;
    if (comptime builtin.os.tag == .macos) for (rustup_kegs) |k| {
        const cargo_path = try std.fs.path.join(a, &.{ k, "cargo" });
        if (Io.Dir.cwd().access(io, cargo_path, .{})) |_| {
            keg = k;
            break;
        } else |_| {}
    };
    return noTargetFor(a, file, triple, keg);
}

fn noTargetFor(a: Allocator, file: []const u8, triple: []const u8, keg: ?[]const u8) !Diag {
    const message = try std.fmt.allocPrint(a, "Rust has no standard library of {s}", .{triple});
    const add = try std.fmt.allocPrint(a, "rustup target add {s}", .{triple});
    if (keg) |k| return .{
        .code = "no-target",
        .file = file,
        .message = message,
        .hint = "the cargo of rustup is not first on PATH: put its folder first, then add the target",
        .fix = try std.fmt.allocPrint(a, "export PATH=\"{s}:$PATH\"\n{s}", .{ k, add }),
    };
    return .{ .code = "no-target", .file = file, .message = message, .hint = "add the target to Rust", .fix = add };
}

/// The `signature` finding of a failed cargo, or null.
fn signatureDiag(a: Allocator, e: Ext, stderr: []const u8) !?Diag {
    if (std.mem.indexOf(u8, stderr, "commands!") == null and std.mem.indexOf(u8, stderr, "ztcl::register") == null) return null;
    if (std.mem.indexOf(u8, stderr, "Reply") == null and std.mem.indexOf(u8, stderr, "expected") == null) return null;
    var file: []const u8 = try slashJoin(a, &.{ e.path, "src", "lib.rs" });
    var line: u32 = 0;
    // The first location of the error: "--> src/lib.rs:12:5".
    if (std.mem.indexOf(u8, stderr, "--> ")) |k| {
        const end = std.mem.indexOfScalarPos(u8, stderr, k, '\n') orelse stderr.len;
        var parts = std.mem.splitScalar(u8, stderr[k + 4 .. end], ':');
        const f = parts.next() orelse "";
        if (f.len > 0) file = if (std.fs.path.isAbsolute(f) or eql(e.path, ".")) try a.dupe(u8, f) else try slashJoin(a, &.{ e.path, f });
        line = std.fmt.parseInt(u32, parts.next() orelse "0", 10) catch 0;
    }
    return .{
        .code = "signature",
        .file = file,
        .line = line,
        .message = "a function of ztcl::commands! does not have the signature of a command",
        .hint = "a command is fn(args: &[&str]) -> R, where R is String, &str, (), or Result<T, E> with T and E that have to_string",
        .fix = "fn NAME(args: &[&str]) -> Result<String, String> {\n    Ok(args.join(\" \"))\n}",
    };
}

/// The folder of a child process. macOS starts a child with posix_spawn,
/// which gives EBADF for the handle of the current folder (AT_FDCWD), so
/// the child inherits the current folder in place of that handle.
fn childCwd(dir: Io.Dir) std.process.Child.Cwd {
    return if (dir.handle == Io.Dir.cwd().handle) .inherit else .{ .dir = dir };
}

/// The path of the `.wasm` of the `cdylib` in the JSON lines of cargo.
fn artifact(a: Allocator, json_lines: []const u8) !?[]const u8 {
    var lines = std.mem.splitScalar(u8, json_lines, '\n');
    var found: ?[]const u8 = null;
    while (lines.next()) |l| {
        if (std.mem.indexOf(u8, l, "\"compiler-artifact\"") == null) continue;
        const parsed = std.json.parseFromSliceLeaky(std.json.Value, a, l, .{}) catch continue;
        const files = (parsed.object.get("filenames") orelse continue);
        if (files != .array) continue;
        for (files.array.items) |f| {
            if (f == .string and std.mem.endsWith(u8, f.string, ".wasm")) found = f.string;
        }
    }
    return found;
}

/// The key of the cache of a crate: the SHA-256 of its manifest, its
/// lock file, and its sources.
fn cacheKey(io: Io, a: Allocator, dir: Io.Dir, e: Ext, srcs: []const Source) ![]const u8 {
    var h = std.crypto.hash.sha2.Sha256.init(.{});
    const manifests: [2][]const u8 = if (eql(e.lang, "go")) .{ "go.mod", "go.sum" } else .{ "Cargo.toml", "Cargo.lock" };
    for (manifests) |n| {
        const p = try slashJoin(a, &.{ e.path, n });
        const t = dir.readFileAlloc(io, p, a, .limited(4 << 20)) catch "";
        h.update(n);
        h.update(&std.mem.toBytes(@as(u64, t.len)));
        h.update(t);
    }
    for (srcs) |s| {
        h.update(s.path);
        h.update(&std.mem.toBytes(@as(u64, s.text.len)));
        h.update(s.text);
    }
    var d: [32]u8 = undefined;
    h.final(&d);
    return std.fmt.allocPrint(a, "build/ext/cache/{x}.wasm", .{&d});
}

/// Runs cargo for one crate in `dir`. Gives the bytes of the module, or
/// null after a finding.
fn cargo(io: Io, a: Allocator, dir: Io.Dir, e: Ext, env: *const std.process.Environ.Map, diags: *std.ArrayList(Diag), out: *Io.Writer) !?[]const u8 {
    const manifest = try slashJoin(a, &.{ e.path, "Cargo.toml" });
    if (comptime builtin.cpu.arch.isWasm()) {
        try diags.append(a, .{ .code = "no-cargo", .file = manifest, .message = "a build in WebAssembly cannot run cargo" });
        return null;
    }
    try out.print("ztcl: cargo build of {s} for wasm32-wasip1\n", .{e.path});
    try out.flush();
    const r = std.process.run(a, io, .{
        .argv = &.{ "cargo", "build", "--release", "--target", "wasm32-wasip1", "--manifest-path", manifest, "--target-dir", "build/ext", "--message-format=json-render-diagnostics" },
        .cwd = childCwd(dir),
        .environ_map = env,
        .stdout_limit = .limited(64 << 20),
        .stderr_limit = .limited(16 << 20),
    }) catch |err| {
        try diags.append(a, .{
            .code = "no-cargo",
            .file = manifest,
            .message = try std.fmt.allocPrint(a, "cannot run cargo: {s}", .{@errorName(err)}),
            .hint = "install Rust (https://rustup.rs), then run: rustup target add wasm32-wasip1",
        });
        return null;
    };
    if (!r.term.success()) {
        if (try signatureDiag(a, e, r.stderr)) |d| {
            try diags.append(a, d);
        } else if (std.mem.indexOf(u8, r.stderr, "wasm32-wasip1") != null and std.mem.indexOf(u8, r.stderr, "may not be installed") != null) {
            try diags.append(a, try noTargetDiag(io, a, manifest, "wasm32-wasip1"));
        } else {
            const t = if (r.stderr.len > 4000) r.stderr[r.stderr.len - 4000 ..] else r.stderr;
            try diags.append(a, .{ .code = "compile", .file = manifest, .message = try std.fmt.allocPrint(a, "cargo failed:\n{s}", .{t}) });
        }
        return null;
    }
    const path = (try artifact(a, r.stdout)) orelse {
        try diags.append(a, .{ .code = "bin-crate", .file = manifest, .message = "cargo made no .wasm of a cdylib", .fix = "[lib]\ncrate-type = [\"cdylib\"]" });
        return null;
    };
    return dir.readFileAlloc(io, path, a, .limited(64 << 20)) catch |err| {
        try diags.append(a, .{ .code = "compile", .file = path, .message = try std.fmt.allocPrint(a, "cannot read the module: {s}", .{@errorName(err)}) });
        return null;
    };
}

/// The import path of the SDK of Go.
pub const go_sdk = "github.com/beetlebugorg/ztcl/sdk/go";
const go_init_fix = "func init() {\n\tztcl.Command(\"greet\", func(args []string) (string, error) {\n\t\treturn \"hello \" + strings.Join(args, \" \"), nil\n\t})\n}";

/// A `func NAME(args []string) (string, error)` of a Go source.
fn goCommandFns(a: Allocator, s: Source) ![]PubFn {
    var out: std.ArrayList(PubFn) = .empty;
    var at: usize = 0;
    while (std.mem.indexOfPos(u8, s.text, at, "func ")) |k| : (at = k + 5) {
        if (k > 0 and s.text[k - 1] != '\n') continue;
        var e = k + 5;
        while (e < s.text.len and (std.ascii.isAlphanumeric(s.text[e]) or s.text[e] == '_')) e += 1;
        const name = s.text[k + 5 .. e];
        if (name.len == 0 or e >= s.text.len or s.text[e] != '(') continue;
        const close = std.mem.indexOfScalarPos(u8, s.text, e, ')') orelse continue;
        const params = std.mem.trim(u8, s.text[e + 1 .. close], " \t");
        if (!std.mem.endsWith(u8, params, "[]string") or std.mem.indexOfScalar(u8, params, ',') != null) continue;
        const rest = s.text[close + 1 .. @min(s.text.len, close + 30)];
        if (!std.mem.startsWith(u8, std.mem.trimStart(u8, rest, " \t"), "(string, error)")) continue;
        try out.append(a, .{ .name = name, .line = lineOf(s.text, k), .file = s.path });
    }
    return out.items;
}

/// The name in Tcl of the Go function `name`: an exported `Greet` is
/// `greet`.
fn tclName(a: Allocator, name: []const u8) ![]const u8 {
    const t = try a.dupe(u8, name);
    if (t.len > 0) t[0] = std.ascii.toLower(t[0]);
    return t;
}

/// The line of `func main(` in the sources, and whether its body is
/// empty.
fn goMain(srcs: []const Source) ?struct { file: []const u8, line: u32, empty: bool } {
    for (srcs) |s| {
        var at: usize = 0;
        while (std.mem.indexOfPos(u8, s.text, at, "func main()")) |k| : (at = k + 11) {
            if (k > 0 and s.text[k - 1] != '\n') continue;
            const open = std.mem.indexOfScalarPos(u8, s.text, k, '{') orelse return null;
            var j = open + 1;
            while (j < s.text.len and std.ascii.isWhitespace(s.text[j])) j += 1;
            return .{ .file = s.path, .line = lineOf(s.text, k), .empty = j < s.text.len and s.text[j] == '}' };
        }
    }
    return null;
}

/// The checks of a Go package before go runs.
fn goCheck(io: Io, a: Allocator, dir: Io.Dir, e: Ext, srcs: []const Source, diags: *std.ArrayList(Diag)) !bool {
    const mod_path = try slashJoin(a, &.{ e.path, "go.mod" });
    const ns_call = if (eql(e.ns, "::")) "" else std.mem.trimStart(u8, e.ns, ":");
    const sep = if (ns_call.len > 0) "::" else "";
    const mod = dir.readFileAlloc(io, mod_path, a, .limited(1 << 20)) catch {
        try diags.append(a, .{ .code = "no-module", .file = mod_path, .message = "the extension has no go.mod", .hint = "an extension in Go is a module: run these commands in its folder", .fix = "go mod init example.com/NAME\ngo get " ++ go_sdk ++ "@main" });
        return false;
    };
    var ok = true;
    if (std.mem.indexOf(u8, mod, go_sdk) == null) {
        try diags.append(a, .{
            .code = "no-sdk",
            .file = mod_path,
            .message = "go.mod has no requirement of the SDK of ztcl (" ++ go_sdk ++ ")",
            .hint = "run the command in the folder of the package",
            .fix = "go get " ++ go_sdk ++ "@main",
        });
        ok = false;
    }
    if (srcs.len == 0) {
        try diags.append(a, .{ .code = "no-commands", .file = e.path, .message = "the package has no .go file", .fix = "package main\n\nimport \"" ++ go_sdk ++ "\"\n\n" ++ go_init_fix ++ "\n\nfunc main() {}" });
        return false;
    }
    for (srcs) |src| {
        const k = std.mem.indexOf(u8, src.text, "\npackage ") orelse if (std.mem.startsWith(u8, src.text, "package ")) @as(usize, 0) else continue;
        const start = if (src.text[k] == '\n') k + 1 else k;
        const end = std.mem.indexOfAnyPos(u8, src.text, start, " \t\r\n") orelse src.text.len;
        const line_end = std.mem.indexOfScalarPos(u8, src.text, start, '\n') orelse src.text.len;
        const name = std.mem.trim(u8, src.text[start + 8 .. line_end], " \t\r");
        _ = end;
        if (eql(name, "main")) continue;
        try diags.append(a, .{
            .code = "not-main",
            .file = src.path,
            .line = lineOf(src.text, start),
            .message = try std.fmt.allocPrint(a, "the package is {s}: a module of commands is the package main", .{name}),
            .hint = "go build makes a module of the package main only; keep the other code in a package that main imports",
            .fix = "package main",
        });
        return false;
    }
    const imports = for (srcs) |src| {
        if (std.mem.indexOf(u8, src.text, "\"" ++ go_sdk ++ "\"") != null) break true;
    } else false;
    const fns = blk: {
        var l: std.ArrayList(PubFn) = .empty;
        for (srcs) |src| try l.appendSlice(a, try goCommandFns(a, src));
        break :blk l.items;
    };
    var calls: usize = 0;
    for (srcs) |src| calls += std.mem.count(u8, src.text, "ztcl.Command(");
    const example = if (fns.len > 0) try tclName(a, fns[0].name) else "greet";
    const call = try std.fmt.allocPrint(a, "{s}{s}{s} World", .{ ns_call, sep, example });
    const fix_init = if (fns.len > 0) b: {
        var t: std.ArrayList(u8) = .empty;
        try t.appendSlice(a, "func init() {\n");
        for (fns) |f| try t.print(a, "\tztcl.Command(\"{s}\", {s})\n", .{ try tclName(a, f.name), f.name });
        try t.appendSlice(a, "}");
        break :b t.items;
    } else go_init_fix;
    if (!e.helper and (!imports or calls == 0)) {
        const main = goMain(srcs);
        const found = if (main) |m| (if (m.empty)
            try std.fmt.allocPrint(a, "func main() at line {d}", .{m.line})
        else
            try std.fmt.allocPrint(a, "a program: func main() at line {d} runs code, and a module runs no main", .{m.line})) else "no func main";
        try diags.append(a, .{
            .code = if (!imports) "no-import" else "no-commands",
            .file = if (main) |m| m.file else srcs[0].path,
            .line = if (main) |m| m.line else 0,
            .message = if (!imports)
                try std.fmt.allocPrint(a, "the package does not import the SDK of ztcl, so it registers no command; found {s}", .{found})
            else
                try std.fmt.allocPrint(a, "the package registers no command: no ztcl.Command call; found {s}", .{found}),
            .hint = "import the SDK and call ztcl.Command for each command in a func init; func main stays empty",
            .fix = try std.fmt.allocPrint(a, "import \"{s}\"\n\n{s}\n\nfunc main() {{}}", .{ go_sdk, fix_init }),
            .call = call,
        });
        return false;
    }
    if (goMain(srcs) == null) {
        try diags.append(a, .{ .code = "no-main", .file = srcs[0].path, .message = "the package main has no func main, which go build needs", .fix = "func main() {}" });
        ok = false;
    }
    if (e.helper) return ok;
    for (fns) |f| {
        var used = false;
        for (srcs) |src| {
            var at: usize = 0;
            while (std.mem.indexOfPos(u8, src.text, at, "ztcl.Command(")) |k| : (at = k + 13) {
                const end = std.mem.indexOfScalarPos(u8, src.text, k, '\n') orelse src.text.len;
                if (std.mem.indexOf(u8, src.text[k..end], f.name) != null) used = true;
            }
        }
        if (used) continue;
        try diags.append(a, .{
            .code = "not-listed",
            .level = "warning",
            .file = f.file,
            .line = f.line,
            .message = try std.fmt.allocPrint(a, "func {s} has the signature of a command, and no ztcl.Command registers it", .{f.name}),
            .hint = "register it in func init, or give the entry helper 1 in the project file if it only helps",
            .fix = try std.fmt.allocPrint(a, "ztcl.Command(\"{s}\", {s})", .{ try tclName(a, f.name), f.name }),
        });
    }
    return ok;
}

/// The `signature` finding of a failed go build, or null: go says
/// "./main.go:12:25: cannot use NAME (...) as ztcl.Func value".
fn goSignatureDiag(a: Allocator, e: Ext, stderr: []const u8) !?Diag {
    const k = std.mem.indexOf(u8, stderr, "ztcl.Func") orelse return null;
    const line_start = if (std.mem.lastIndexOfScalar(u8, stderr[0..k], '\n')) |n| n + 1 else 0;
    const line_end = std.mem.indexOfScalarPos(u8, stderr, k, '\n') orelse stderr.len;
    const text = stderr[line_start..line_end];
    var parts = std.mem.splitScalar(u8, text, ':');
    const f = std.mem.trimStart(u8, parts.next() orelse "", "./");
    const line = std.fmt.parseInt(u32, parts.next() orelse "0", 10) catch 0;
    _ = parts.next();
    const msg = std.mem.trim(u8, parts.rest(), " ");
    return .{
        .code = "signature",
        .file = try slashJoin(a, &.{ e.path, f }),
        .line = line,
        .message = try std.fmt.allocPrint(a, "a command has the signature func(args []string) (string, error): go says: {s}", .{msg}),
        .hint = "a command gets the words after its name in args, and gives its result or an error",
        .fix = "func NAME(args []string) (string, error) {\n\treturn strings.Join(args, \" \"), nil\n}",
    };
}

/// Runs go for one package in `dir`. Gives the bytes of the module, or
/// null after a finding.
fn goBuild(io: Io, a: Allocator, dir: Io.Dir, e: Ext, env: *const std.process.Environ.Map, diags: *std.ArrayList(Diag), out: *Io.Writer) !?[]const u8 {
    const mod_path = try slashJoin(a, &.{ e.path, "go.mod" });
    if (comptime builtin.cpu.arch.isWasm()) {
        try diags.append(a, .{ .code = "no-go", .file = mod_path, .message = "a build in WebAssembly cannot run go" });
        return null;
    }
    try out.print("ztcl: go build of {s} for wasip1\n", .{e.path});
    try out.flush();
    dir.createDirPath(io, "build/ext/go") catch {};
    const abs = try dir.realPathFileAlloc(io, "build/ext/go", a);
    const wasm = try std.fmt.allocPrint(a, "{s}/{s}.wasm", .{ abs, std.fs.path.basename(if (eql(e.path, ".")) "main" else e.path) });
    var map = try env.clone(a);
    try map.put("GOOS", "wasip1");
    try map.put("GOARCH", "wasm");
    const pkg_abs = try dir.realPathFileAlloc(io, e.path, a);
    const r = std.process.run(a, io, .{
        .argv = &.{ "go", "build", "-buildmode=c-shared", "-trimpath", "-o", wasm, "." },
        .cwd = .{ .path = pkg_abs },
        .environ_map = &map,
        .stdout_limit = .limited(16 << 20),
        .stderr_limit = .limited(16 << 20),
    }) catch |err| {
        try diags.append(a, .{
            .code = "no-go",
            .file = mod_path,
            .message = try std.fmt.allocPrint(a, "cannot run go: {s}", .{@errorName(err)}),
            .hint = "install Go 1.24 or later (https://go.dev/dl)",
        });
        return null;
    };
    if (!r.term.success()) {
        if (try goSignatureDiag(a, e, r.stderr)) |d| {
            try diags.append(a, d);
        } else {
            const t = if (r.stderr.len > 4000) r.stderr[r.stderr.len - 4000 ..] else r.stderr;
            try diags.append(a, .{ .code = "compile", .file = mod_path, .message = try std.fmt.allocPrint(a, "go build failed:\n{s}", .{t}) });
        }
        return null;
    }
    return dir.readFileAlloc(io, wasm, a, .limited(64 << 20)) catch |err| {
        try diags.append(a, .{ .code = "compile", .file = wasm, .message = try std.fmt.allocPrint(a, "cannot read the module: {s}", .{@errorName(err)}) });
        return null;
    };
}

/// The name of the module of an extension in the program.
fn moduleName(a: Allocator, e: Ext, i: usize) ![]const u8 {
    const base = std.fs.path.basename(if (eql(e.path, ".")) "main" else e.path);
    return std.fmt.allocPrint(a, "ext/{d}-{s}.wasm", .{ i, base });
}

/// The folders of WASI of a module: the current folder as `/`. Rust
/// and Go resolve a relative path against `/`. In host mode it is the
/// folder of the program; with a root folder it is the root, the
/// current folder when the loader runs, and the root bounds each path.
const wasi_dirs = "{/ .}";

/// The start of the loader: `ztcl_ext_load` loads a module in the
/// namespace of its caller with the folder of `file`, or with no folder
/// when the program has no capability `file`. A module is next to the
/// loader: in the zip of the payload, or in a folder of a bundle, such
/// as the one of an app of ztk.
const loader_head = "# Made by ztcl build: the extensions of the project (ztcl#2379).\n" ++
    "package require ztcl::wasm\n" ++
    "proc ::ztcl_ext_load {m} {\n" ++
    "    set d //zipfs:/app/ext\n" ++
    "    set s [info script]\n" ++
    "    if {[string last / $s] > 0} {set d [string range $s 0 [string last / $s]-1]}\n" ++
    "    set m $d/$m\n" ++
    "    if {[catch {uplevel 1 [list ztcl::wasm package $m Ztcl -wasi {dirs " ++ wasi_dirs ++ "}]} r o]} {\n" ++
    "        if {![string match {ZTCL WASM CAPABILITY *} [dict get $o -errorcode]]} {return -options $o $r}\n" ++
    "        uplevel 1 [list ztcl::wasm package $m Ztcl]\n" ++
    "    }\n" ++
    "}\n";

/// The script that loads each module at start, and gives a command
/// the name of `names`. With the capability `file`, a module has the
/// current folder of the program as the folder `/` of WASI: a relative
/// path of Rust or Go is a path in it, inside the root folder. With no
/// `file` it has no folder.
pub fn loader(a: Allocator, exts: []const Ext, names: []const []const u8) ![]const u8 {
    var s: std.ArrayList(u8) = .empty;
    var wasm = false;
    for (exts) |e| wasm = wasm or !eql(e.mode, "native");
    try s.appendSlice(a, if (wasm) loader_head else loader_head[0 .. std.mem.indexOfScalar(u8, loader_head, '\n').? + 1]);
    var k: u32 = 0;
    for (exts, names) |e, n| {
        if (eql(e.mode, "native")) {
            try s.print(a, "namespace eval {s} {{\n    ::ztcl::native::init rust {d}\n", .{ e.ns, k });
            k += 1;
        } else try s.print(a, "namespace eval {s} {{\n    ::ztcl_ext_load {s}\n", .{ e.ns, std.fs.path.basename(n) });
        var j: usize = 0;
        while (j + 1 < e.names.len) : (j += 2) try s.print(a, "    rename {s} {s}\n", .{ e.names[j], e.names[j + 1] });
        try s.appendSlice(a, "}\n");
    }
    if (wasm) try s.appendSlice(a, "rename ::ztcl_ext_load {}\n");
    return s.items;
}

/// Loads `bytes` in a new interpreter, in a namespace of its own, and
/// checks what it registers: `no-commands` for none, `clash` for a
/// command, after `names`, that the namespace of the entry already has.
fn probe(a: Allocator, e: Ext, bytes: []const u8, diags: *std.ArrayList(Diag)) !bool {
    var it: Interp = undefined;
    try it.init(a);
    defer it.deinit();
    vfs.mountBytes(&it, "probe", "", try zipwrite.write(a, &.{.{ .name = "m.wasm", .data = bytes }}, false)) catch return error.OutOfMemory;
    const got = it.eval(
        \\package require ztcl::wasm
        \\namespace eval ::ztcl_probe {ztcl::wasm package //zipfs:/probe/m.wasm Ztcl}
        \\lmap c [lsort [info commands ::ztcl_probe::*]] {namespace tail $c}
    ) catch {
        try diags.append(a, .{ .code = "load", .file = e.path, .message = try std.fmt.allocPrint(a, "the module does not load: {s}", .{it.str(it.result) catch ""}) });
        return false;
    };
    const names = try it.list(got);
    for (names) |v| {
        var n = try it.str(v);
        var k: usize = 0;
        while (k + 1 < e.names.len) : (k += 2) {
            if (eql(e.names[k], n)) n = e.names[k + 1];
        }
        const q = try std.fmt.allocPrint(a, "info commands {{{s}::{s}}}", .{ if (eql(e.ns, "::")) "" else e.ns, n });
        const there = try it.eval(q);
        if ((try it.str(there)).len == 0) continue;
        try diags.append(a, .{
            .code = "clash",
            .file = e.path,
            .message = try std.fmt.allocPrint(a, "the command {s} of the crate has the name of the command {s}::{s} of Tcl", .{ n, if (eql(e.ns, "::")) "" else e.ns, n }),
            .hint = "give the command another name with names, or keep it in a namespace of its own",
            .fix = try std.fmt.allocPrint(a, "extensions {{{{path {s} namespace ::rust}}}}", .{e.path}),
        });
        return false;
    }
    if (names.len == 0 and !e.helper) {
        try diags.append(a, .{
            .code = "no-commands",
            .file = e.path,
            .message = "the module registers no command when it loads",
            .hint = if (eql(e.lang, "go")) "call ztcl.Command for each command in a func init" else "name each command in ztcl::commands! at the end of src/lib.rs",
            .fix = if (eql(e.lang, "go")) go_init_fix else "ztcl::commands!(greet);",
        });
        return false;
    }
    return true;
}

/// Checks and builds each extension of the project in `dir`. A module
/// whose sources did not change since the last build comes from the
/// cache in `build/ext/cache`, with no run of cargo or go. `env` is the
/// environment of cargo and go.
pub fn build(io: Io, a: Allocator, dir: Io.Dir, exts: []const Ext, env: *const std.process.Environ.Map, out: *Io.Writer) !Built {
    return buildWith(io, a, dir, exts, env, .{}, out);
}

/// `build` with the target and the runtime library of the mode native.
pub fn buildWith(io: Io, a: Allocator, dir: Io.Dir, exts: []const Ext, env: *const std.process.Environ.Map, opts: Opts, out: *Io.Writer) !Built {
    var diags: std.ArrayList(Diag) = .empty;
    var entries: std.ArrayList(wb.Entry) = .empty;
    var names: std.ArrayList([]const u8) = .empty;
    var natives: std.ArrayList(Ext) = .empty;
    var failed = false;
    for (exts, 0..) |e, i| {
        const go = eql(e.lang, "go");
        const native = eql(e.mode, "native");
        if (native and !try nativeAllowed(a, e, opts, &diags)) {
            failed = true;
            continue;
        }
        const srcs = if (go) try goSources(io, a, dir, e.path) else try sources(io, a, dir, e.path);
        if (!(if (go) try goCheck(io, a, dir, e, srcs, &diags) else try check(io, a, dir, e, srcs, &diags))) {
            failed = true;
            continue;
        }
        if (native) {
            try natives.append(a, e);
            try names.append(a, "");
            continue;
        }
        var key = try cacheKey(io, a, dir, e, srcs);
        var cached = true;
        const bytes = dir.readFileAlloc(io, key, a, .limited(64 << 20)) catch blk: {
            cached = false;
            const b = (if (go) try goBuild(io, a, dir, e, env, &diags, out) else try cargo(io, a, dir, e, env, &diags, out)) orelse {
                failed = true;
                continue;
            };
            // The first run of cargo writes Cargo.lock.
            key = try cacheKey(io, a, dir, e, srcs);
            break :blk b;
        };
        // A module of the cache passed the probe when it was built.
        if (!cached and !try probe(a, e, bytes, &diags)) {
            failed = true;
            continue;
        }
        dir.createDirPath(io, "build/ext/cache") catch {};
        dir.writeFile(io, .{ .sub_path = key, .data = bytes }) catch {};
        const name = try moduleName(a, e, i);
        try names.append(a, name);
        try entries.append(a, .{ .kind = .file, .name = name, .data = bytes });
    }
    var runtime: ?[]const u8 = null;
    if (!failed and natives.items.len > 0) {
        runtime = try link(io, a, dir, natives.items, opts, env, &diags, out);
        if (runtime == null) failed = true;
    }
    if (!failed and names.items.len > 0) {
        try entries.insert(a, 0, .{ .kind = .script, .name = loader_name, .data = try loader(a, exts, names.items) });
    }
    return .{ .entries = entries.items, .diags = diags.items, .failed = failed, .runtime = runtime };
}

/// The Rust target of a target of `ztcl build`: musl on Linux, for a
/// static program, as the runtimes of ztcl.
pub fn rustTriple(target: []const u8) ?[]const u8 {
    const map = [_][2][]const u8{
        .{ "x86_64-linux", "x86_64-unknown-linux-musl" },
        .{ "aarch64-linux", "aarch64-unknown-linux-musl" },
        .{ "x86_64-macos", "x86_64-apple-darwin" },
        .{ "aarch64-macos", "aarch64-apple-darwin" },
    };
    for (map) |m| if (eql(m[0], target)) return m[1];
    return null;
}

/// The checks of an entry of the mode native before its sources.
fn nativeAllowed(a: Allocator, e: Ext, opts: Opts, diags: *std.ArrayList(Diag)) !bool {
    if (eql(e.lang, "go")) {
        try diags.append(a, .{ .code = "not-yet", .file = e.path, .message = "this version of ztcl builds Go only in the mode wasm", .hint = "the mode native of Go comes in a later version (ztcl#2379)", .fix = try std.fmt.allocPrint(a, "extensions {{{{path {s} mode wasm}}}}", .{e.path}) });
        return false;
    }
    if (!e.native_ok) {
        try diags.append(a, .{
            .code = "native-not-allowed",
            .file = "ztcl.project",
            .message = "an extension of the mode native runs as code of the program, with no sandbox: the project must allow it",
            .hint = "add native to allow in ztcl.project, or use the mode wasm",
            .fix = "allow {native}",
        });
        return false;
    }
    if (opts.run) {
        try diags.append(a, .{ .code = "native-run", .file = e.path, .message = "ztcl run does not link a program for the mode native", .hint = "build the program with ztcl build, then run build/NAME" });
        return false;
    }
    if (rustTriple(opts.target) == null) {
        try diags.append(a, .{ .code = "native-target", .file = e.path, .message = try std.fmt.allocPrint(a, "the mode native has no runtime for the target {s}", .{opts.target}), .hint = "build for x86_64-linux, aarch64-linux, x86_64-macos, or aarch64-macos, or use the mode wasm" });
        return false;
    }
    if (opts.runtime_lib == null) {
        try diags.append(a, .{
            .code = "no-runtime-lib",
            .file = e.path,
            .message = try std.fmt.allocPrint(a, "no libztcl-runtime.a of the target {s}", .{opts.target}),
            .hint = "set ZTCL_RUNTIME_LIB to the file, or make it in a checkout of ztcl with `zig build runtime-lib -Dapp-target=TARGET`",
        });
        return false;
    }
    return true;
}

/// The name of the package of a crate: `name` of its `[package]`.
fn packageName(toml: []const u8) ?[]const u8 {
    const at = std.mem.indexOf(u8, toml, "[package]") orelse return null;
    var lines = std.mem.splitScalar(u8, toml[at + "[package]".len ..], '\n');
    while (lines.next()) |l0| {
        const l = std.mem.trim(u8, l0, " \t\r");
        if (l.len > 0 and l[0] == '[') return null;
        if (!std.mem.startsWith(u8, l, "name")) continue;
        const rest = std.mem.trimStart(u8, l["name".len..], " \t");
        if (rest.len == 0 or rest[0] != '=') continue;
        const v = std.mem.trim(u8, rest[1..], " \t\"'");
        return if (v.len > 0) v else null;
    }
    return null;
}

/// The folder of the crate that links the program of the mode native.
pub const native_dir = "build/ext/native";

/// The crate of the program of the mode native: a bin crate with no
/// `main` of its own, as `main` is the one of `libztcl-runtime.a`. It
/// depends on each crate of `natives`, as `ext0`, `ext1`, ..., and has
/// the table `ztcl_native_langs` of `src/native_ext.zig`. Gives the
/// text of `Cargo.toml`, `build.rs`, and `src/main.rs`.
pub fn wrapper(a: Allocator, natives: []const Ext, packages: []const []const u8, lib_dir: []const u8) ![3][]const u8 {
    var toml: std.ArrayList(u8) = .empty;
    try toml.appendSlice(a, "# Made by ztcl build: the program of the mode native (ztcl#2379).\n[package]\nname = \"ztcl-native\"\nversion = \"0.0.0\"\nedition = \"2021\"\npublish = false\n\n[workspace]\n\n[dependencies]\n");
    for (natives, packages, 0..) |e, p, k| {
        const rel = if (eql(e.path, ".")) "../../.." else try std.fmt.allocPrint(a, "../../../{s}", .{e.path});
        try toml.print(a, "ext{d} = {{ package = \"{s}\", path = \"{s}\" }}\n", .{ k, p, rel });
    }
    try toml.appendSlice(a, "\n[profile.release]\nopt-level = \"s\"\n");
    var lib_esc: std.ArrayList(u8) = .empty;
    for (lib_dir) |c| {
        if (c == '\\' or c == '"') try lib_esc.append(a, '\\');
        try lib_esc.append(a, c);
    }
    const build_rs = try std.fmt.allocPrint(a, "// Made by ztcl build (ztcl#2379).\nfn main() {{\n    println!(\"cargo:rustc-link-search=native={s}\");\n    println!(\"cargo:rustc-link-lib=static=ztcl-runtime\");\n}}\n", .{lib_esc.items});
    var main: std.ArrayList(u8) = .empty;
    try main.appendSlice(a,
        \\// Made by ztcl build: the table of the extensions of the mode native
        \\// (ztcl#2379, src/native_ext.zig). `main` is in libztcl-runtime.a.
        \\#![no_main]
        \\use std::ffi::c_void;
        \\
        \\#[repr(C)]
        \\pub struct Lang {
        \\    name: *const u8,
        \\    init: extern "C" fn(*mut c_void, u32) -> i32,
        \\    dispatch: unsafe extern "C" fn(*mut c_void, u32, u32, *const c_void, *mut c_void) -> i32,
        \\}
        \\unsafe impl Sync for Lang {}
        \\
        \\extern "C" {
        \\    fn ztcl_native_rust_dispatch(ip: *mut c_void, id: u32, argc: u32, argv: *const c_void, out: *mut c_void) -> i32;
        \\}
        \\
        \\extern "C" fn init(ip: *mut c_void, index: u32) -> i32 {
        \\    match index {
        \\
    );
    for (0..natives.len) |k| try main.print(a, "        {d} => ext{d}::__ztcl_native_init(ip),\n", .{ k, k });
    try main.appendSlice(a,
        \\        _ => 1,
        \\    }
        \\}
        \\
        \\#[no_mangle]
        \\pub static ztcl_native_langs: [Lang; 1] = [Lang { name: b"rust\0".as_ptr(), init, dispatch: ztcl_native_rust_dispatch }];
        \\#[no_mangle]
        \\pub static ztcl_native_nlangs: u32 = 1;
        \\
    );
    return .{ toml.items, build_rs, main.items };
}

/// Links the program of the mode native with cargo: the runtime, and
/// the crates of `natives`. Gives the path of the program, or null
/// after a finding.
fn link(io: Io, a: Allocator, dir: Io.Dir, natives: []const Ext, opts: Opts, env: *const std.process.Environ.Map, diags: *std.ArrayList(Diag), out: *Io.Writer) !?[]const u8 {
    const triple = rustTriple(opts.target).?;
    var packages: std.ArrayList([]const u8) = .empty;
    for (natives) |e| {
        const toml_path = try slashJoin(a, &.{ e.path, "Cargo.toml" });
        const toml = dir.readFileAlloc(io, toml_path, a, .limited(1 << 20)) catch "";
        try packages.append(a, packageName(toml) orelse {
            try diags.append(a, .{ .code = "no-crate", .file = toml_path, .message = "Cargo.toml has no name in [package]", .fix = "[package]\nname = \"hello\"" });
            return null;
        });
    }
    if (comptime builtin.cpu.arch.isWasm()) {
        try diags.append(a, .{ .code = "no-cargo", .file = natives[0].path, .message = "a build in WebAssembly cannot run cargo" });
        return null;
    }
    const lib = opts.runtime_lib.?;
    const lib_abs = Io.Dir.cwd().realPathFileAlloc(io, lib, a) catch {
        try diags.append(a, .{ .code = "no-runtime-lib", .file = lib, .message = "the file libztcl-runtime.a is not there", .hint = "set ZTCL_RUNTIME_LIB to the file of the target" });
        return null;
    };
    const files = try wrapper(a, natives, packages.items, std.fs.path.dirname(lib_abs) orelse ".");
    try dir.createDirPath(io, native_dir ++ "/src");
    try dir.writeFile(io, .{ .sub_path = native_dir ++ "/Cargo.toml", .data = files[0] });
    try dir.writeFile(io, .{ .sub_path = native_dir ++ "/build.rs", .data = files[1] });
    try dir.writeFile(io, .{ .sub_path = native_dir ++ "/src/main.rs", .data = files[2] });
    try out.print("ztcl: cargo build of the program of the mode native for {s}\n", .{triple});
    try out.flush();
    const r = std.process.run(a, io, .{
        .argv = &.{ "cargo", "build", "--release", "--target", triple, "--manifest-path", native_dir ++ "/Cargo.toml", "--target-dir", native_dir ++ "/target", "--message-format=json-render-diagnostics" },
        .cwd = childCwd(dir),
        .environ_map = env,
        .stdout_limit = .limited(64 << 20),
        .stderr_limit = .limited(16 << 20),
    }) catch |err| {
        try diags.append(a, .{
            .code = "no-cargo",
            .file = natives[0].path,
            .message = try std.fmt.allocPrint(a, "cannot run cargo: {s}", .{@errorName(err)}),
            .hint = try std.fmt.allocPrint(a, "install Rust (https://rustup.rs), then run: rustup target add {s}", .{triple}),
        });
        return null;
    };
    if (!r.term.success()) {
        for (natives) |e| if (try signatureDiag(a, e, r.stderr)) |d| {
            try diags.append(a, d);
            return null;
        };
        if (std.mem.indexOf(u8, r.stderr, triple) != null and std.mem.indexOf(u8, r.stderr, "may not be installed") != null) {
            try diags.append(a, try noTargetDiag(io, a, natives[0].path, triple));
        } else {
            const t = if (r.stderr.len > 4000) r.stderr[r.stderr.len - 4000 ..] else r.stderr;
            try diags.append(a, .{ .code = "compile", .file = natives[0].path, .message = try std.fmt.allocPrint(a, "cargo failed:\n{s}", .{t}) });
        }
        return null;
    }
    return try std.fmt.allocPrint(a, native_dir ++ "/target/{s}/release/ztcl-native", .{triple});
}

/// Writes the findings: as text, or with `json` one line of JSON each.
pub fn report(a: Allocator, diags: []const Diag, json: bool, out: *Io.Writer) !void {
    for (diags) |d0| {
        var d = d0;
        if (std.mem.startsWith(u8, d.file, "./")) d.file = d.file[2..];
        if (json) {
            try out.print("{f}\n", .{std.json.fmt(.{
                .code = d.code,
                .level = d.level,
                .file = d.file,
                .line = d.line,
                .message = d.message,
                .hint = d.hint,
                .fix = d.fix,
                .call = d.call,
                .docs = try d.docs(a),
            }, .{})});
            continue;
        }
        if (d.line > 0) {
            try out.print("ztcl build: {s}[{s}] {s}:{d}: {s}\n", .{ d.level, d.code, d.file, d.line, d.message });
        } else try out.print("ztcl build: {s}[{s}] {s}: {s}\n", .{ d.level, d.code, d.file, d.message });
        if (d.hint.len > 0) try out.print("  hint: {s}\n", .{d.hint});
        if (d.fix.len > 0) {
            try out.writeAll("  fix:\n");
            var lines = std.mem.splitScalar(u8, d.fix, '\n');
            while (lines.next()) |l| if (l.len == 0) try out.writeAll("\n") else try out.print("    {s}\n", .{l});
        }
        if (d.call.len > 0) try out.print("  then in Tcl: {s}\n", .{d.call});
        try out.print("  docs: {s}  example: examples/extensions/\n", .{try d.docs(a)});
    }
}

const testing = std.testing;

/// The findings of `check` for a crate in `rust/` of a temp folder with
/// the files `files` (pairs of a name and a text).
fn checkOf(a: Allocator, e: Ext, files: []const [2][]const u8) ![]const Diag {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    for (files) |f| {
        if (std.fs.path.dirname(f[0])) |d| try tmp.dir.createDirPath(io, d);
        try tmp.dir.writeFile(io, .{ .sub_path = f[0], .data = f[1] });
    }
    var diags: std.ArrayList(Diag) = .empty;
    _ = try check(io, a, tmp.dir, e, try sources(io, a, tmp.dir, e.path), &diags);
    return diags.items;
}

const good_toml = "[package]\nname = \"h\"\n[lib]\ncrate-type = [\"cdylib\"]\n[dependencies]\n" ++ dep_line ++ "\n";

test "extensions: the findings of a crate" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const e: Ext = .{ .path = "rust" };
    // A good crate.
    try testing.expectEqual(@as(usize, 0), (try checkOf(a, e, &.{ .{ "rust/Cargo.toml", good_toml }, .{ "rust/src/lib.rs", "fn greet(args: &[&str]) -> String { args.join(\" \") }\nztcl::commands!(greet);\n" } })).len);
    // A bin crate with no SDK.
    var d = try checkOf(a, e, &.{ .{ "rust/Cargo.toml", "[package]\nname = \"h\"\n" }, .{ "rust/src/main.rs", "fn main() {}\n" } });
    try testing.expectEqualStrings("bin-crate", d[0].code);
    try testing.expectEqualStrings("rust/src/main.rs", d[0].file);
    try testing.expectEqualStrings("a bin crate with fn main: a command needs a library crate of the type cdylib", d[0].message);
    try testing.expectEqualStrings("[lib]\ncrate-type = [\"cdylib\"]", d[0].fix);
    try testing.expectEqualStrings("rust::greet World", d[0].call);
    try testing.expectEqualStrings("no-sdk", d[1].code);
    try testing.expectEqualStrings("Cargo.toml has no dependency on the SDK of ztcl (the crate ztcl-ext)", d[1].message);
    try testing.expectEqualStrings(dep_line, d[1].fix);
    try testing.expectEqualStrings("no-commands", d[2].code);
    // A function of a command, and no commands!.
    d = try checkOf(a, e, &.{ .{ "rust/Cargo.toml", good_toml }, .{ "rust/src/lib.rs", "// one\npub fn greet(args: &[&str]) -> String { String::new() }\nfn hi(args: &[&str]) -> String { String::new() }\n" } });
    try testing.expectEqual(@as(usize, 1), d.len);
    try testing.expectEqualStrings("no-commands", d[0].code);
    try testing.expectEqual(@as(u32, 2), d[0].line);
    try testing.expectEqualStrings("the crate registers no command: fn greet(args: &[&str]) at line 2, and no ztcl::commands! call", d[0].message);
    try testing.expectEqualStrings("ztcl::commands!(greet, hi);", d[0].fix);
    try testing.expectEqualStrings("https://beetlebug.org/ztcl/project-commands/#no-commands", try d[0].docs(a));
    // Two lists.
    d = try checkOf(a, e, &.{ .{ "rust/Cargo.toml", good_toml }, .{ "rust/src/lib.rs", "fn a(args: &[&str]) -> String { String::new() }\nfn b(args: &[&str]) -> String { String::new() }\nztcl::commands!(a);\nztcl::commands!(b);\n" } });
    try testing.expectEqual(@as(usize, 1), d.len);
    try testing.expectEqualStrings("two-lists", d[0].code);
    try testing.expectEqual(@as(u32, 4), d[0].line);
    try testing.expectEqualStrings("the crate calls ztcl::commands! 2 times, and a crate has one list of commands", d[0].message);
    try testing.expectEqualStrings("ztcl::commands!(a, b);", d[0].fix);
    // A function that commands! does not name: a warning.
    d = try checkOf(a, e, &.{ .{ "rust/Cargo.toml", good_toml }, .{ "rust/src/lib.rs", "fn a(args: &[&str]) -> String { String::new() }\nfn b(args: &[&str]) -> String { String::new() }\nztcl::commands!(a);\n" } });
    try testing.expectEqual(@as(usize, 1), d.len);
    try testing.expectEqualStrings("not-listed", d[0].code);
    try testing.expectEqualStrings("warning", d[0].level);
    try testing.expectEqualStrings("fn b has the signature of a command, and no ztcl::commands! names it", d[0].message);
    try testing.expectEqualStrings("ztcl::commands!(a, b);", d[0].fix);
    // helper 1 checks no commands.
    try testing.expectEqual(@as(usize, 0), (try checkOf(a, .{ .path = "rust", .helper = true }, &.{ .{ "rust/Cargo.toml", good_toml }, .{ "rust/src/lib.rs", "pub fn util() {}\n" } })).len);
    // A function of commands! with another signature.
    d = try checkOf(a, .{ .path = "rust", .ns = "::m" }, &.{ .{ "rust/Cargo.toml", good_toml }, .{ "rust/src/lib.rs", "\nfn add(args: &[&str], x: i32) -> i64 { 0 }\nztcl::commands!(add);\n" } });
    try testing.expectEqual(@as(usize, 1), d.len);
    try testing.expectEqualStrings("signature", d[0].code);
    try testing.expectEqual(@as(u32, 2), d[0].line);
    try testing.expectEqualStrings("fn add(args: &[&str], x: i32) is in ztcl::commands!, and a command has the one parameter args: &[&str]", d[0].message);
    try testing.expectEqualStrings("m::add a b", d[0].call);
}

test "extensions: the plan, the loader, and the report" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    for ([_][]const u8{ "zed", "alpha", "target", ".hidden" }) |n| {
        try tmp.dir.createDirPath(io, n);
        try tmp.dir.writeFile(io, .{ .sub_path = try std.fs.path.join(a, &.{ n, "Cargo.toml" }), .data = "" });
    }
    try tmp.dir.createDirPath(io, "gopkg");
    try tmp.dir.writeFile(io, .{ .sub_path = "gopkg/go.mod", .data = "" });
    const scanned = try plan(io, a, tmp.dir, .{ .kind = .app });
    try testing.expectEqual(@as(usize, 3), scanned.len);
    try testing.expectEqualStrings("alpha", scanned[0].path);
    try testing.expectEqualStrings("gopkg", scanned[1].path);
    try testing.expectEqualStrings("::go", scanned[1].ns);
    try testing.expectEqualStrings("zed", scanned[2].path);
    const pairs = [_][]const project.Pair{
        &.{ .{ .key = "path", .value = "gopkg" }, .{ .key = "names", .value = "Greet greet" } },
        &.{ .{ .key = "path", .value = "alpha" }, .{ .key = "namespace", .value = "{}" } },
    };
    const given = try plan(io, a, tmp.dir, .{ .kind = .app, .extensions = &pairs });
    try testing.expectEqualStrings("go", given[0].lang);
    try testing.expectEqualStrings("::go", given[0].ns);
    try testing.expectEqualStrings("::", given[1].ns);
    try testing.expectEqualStrings(
        \\namespace eval ::go {
        \\    ::ztcl_ext_load 0-gopkg.wasm
        \\    rename Greet greet
        \\}
        \\rename ::ztcl_ext_load {}
        \\
    , (try loader(a, given[0..1], &.{"ext/0-gopkg.wasm"}))[loader_head.len..]);
    var w: Io.Writer.Allocating = .init(a);
    var env: std.process.Environ.Map = .init(a);
    const b = try build(io, a, tmp.dir, given[0..1], &env, &w.writer);
    try testing.expect(b.failed);
    try testing.expectEqualStrings("no-sdk", b.diags[0].code);
    // The mode native: the findings before cargo, in their order.
    const nat: Ext = .{ .path = "alpha", .mode = "native" };
    const cases = [_]struct { e: Ext, opts: Opts, code: []const u8 }{
        .{ .e = nat, .opts = .{}, .code = "native-not-allowed" },
        .{ .e = .{ .path = "g", .lang = "go", .mode = "native", .native_ok = true }, .opts = .{}, .code = "not-yet" },
        .{ .e = .{ .path = "alpha", .mode = "native", .native_ok = true }, .opts = .{ .run = true }, .code = "native-run" },
        .{ .e = .{ .path = "alpha", .mode = "native", .native_ok = true }, .opts = .{ .target = "x86_64-windows" }, .code = "native-target" },
        .{ .e = .{ .path = "alpha", .mode = "native", .native_ok = true }, .opts = .{ .target = "x86_64-linux" }, .code = "no-runtime-lib" },
    };
    for (cases) |c| {
        const n = try buildWith(io, a, tmp.dir, &.{c.e}, &env, c.opts, &w.writer);
        try testing.expect(n.failed);
        try testing.expectEqualStrings(c.code, n.diags[0].code);
    }
    w.clearRetainingCapacity();
    try report(a, &.{.{ .code = "no-sdk", .file = "./r/Cargo.toml", .line = 3, .message = "m", .fix = "f\ng" }}, true, &w.writer);
    try report(a, &.{.{ .code = "no-sdk", .file = "r/Cargo.toml", .message = "m", .hint = "h", .fix = "f\ng", .call = "c" }}, false, &w.writer);
    try testing.expectEqualStrings(
        \\{"code":"no-sdk","level":"error","file":"r/Cargo.toml","line":3,"message":"m","hint":"","fix":"f\ng","call":"","docs":"https://beetlebug.org/ztcl/project-commands/#no-sdk"}
        \\ztcl build: error[no-sdk] r/Cargo.toml: m
        \\  hint: h
        \\  fix:
        \\    f
        \\    g
        \\  then in Tcl: c
        \\  docs: https://beetlebug.org/ztcl/project-commands/#no-sdk  example: examples/extensions/
        \\
    , w.written());
}

test "the program of the mode native" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings("hello-x", packageName("[package]\nversion = \"1\"\nname = \"hello-x\"\n").?);
    try testing.expect(packageName("[lib]\nname = \"x\"\n") == null);
    try testing.expectEqualStrings("x86_64-unknown-linux-musl", rustTriple("x86_64-linux").?);
    try testing.expect(rustTriple("wasm32-wasi") == null);
    const exts = [_]Ext{
        .{ .path = "web" },
        .{ .path = "fast", .mode = "native", .names = &.{ "greet", "hi" } },
        .{ .path = ".", .mode = "native", .ns = "::" },
    };
    try testing.expectEqualStrings(
        \\namespace eval ::rust {
        \\    ::ztcl_ext_load 0-web.wasm
        \\}
        \\namespace eval ::rust {
        \\    ::ztcl::native::init rust 0
        \\    rename greet hi
        \\}
        \\namespace eval :: {
        \\    ::ztcl::native::init rust 1
        \\}
        \\rename ::ztcl_ext_load {}
        \\
    , (try loader(a, &exts, &.{ "ext/0-web.wasm", "", "" }))[loader_head.len..]);
    // With no module of wasm, the loader has no helper.
    try testing.expectEqualStrings(
        \\# Made by ztcl build: the extensions of the project (ztcl#2379).
        \\namespace eval :: {
        \\    ::ztcl::native::init rust 0
        \\}
        \\
    , try loader(a, exts[2..], &.{""}));
    const f = try wrapper(a, exts[1..], &.{ "fast", "top" }, "/opt/ztcl \"lib\"");
    try testing.expect(std.mem.indexOf(u8, f[0], "ext0 = { package = \"fast\", path = \"../../../fast\" }\next1 = { package = \"top\", path = \"../../..\" }\n") != null);
    try testing.expect(std.mem.indexOf(u8, f[0], "\n[workspace]\n") != null);
    try testing.expect(std.mem.indexOf(u8, f[1], "native=/opt/ztcl \\\"lib\\\"\"") != null);
    try testing.expect(std.mem.indexOf(u8, f[2], "        0 => ext0::__ztcl_native_init(ip),\n        1 => ext1::__ztcl_native_init(ip),\n        _ => 1,") != null);
    // A crate of the mode native is a library of the type rlib.
    const nat: Ext = .{ .path = "rust", .mode = "native", .native_ok = true };
    const lib_rs: [2][]const u8 = .{ "rust/src/lib.rs", "pub fn greet(args: &[&str]) -> String { String::new() }\nztcl::commands!(greet);\n" };
    var d = try checkOf(a, nat, &.{ .{ "rust/Cargo.toml", good_toml }, lib_rs });
    try testing.expectEqualStrings("no-rlib", d[0].code);
    try testing.expectEqualStrings("[lib]\ncrate-type = [\"cdylib\", \"rlib\"]", d[0].fix);
    d = try checkOf(a, nat, &.{ .{ "rust/Cargo.toml", "[package]\nname = \"h\"\n[dependencies]\n" ++ dep_line ++ "\n" }, lib_rs });
    try testing.expectEqual(@as(usize, 0), d.len);
    d = try checkOf(a, nat, &.{ .{ "rust/Cargo.toml", "[package]\nname = \"h\"\n[lib]\ncrate-type = [\"cdylib\", \"rlib\"]\n[dependencies]\n" ++ dep_line ++ "\n" }, lib_rs });
    try testing.expectEqual(@as(usize, 0), d.len);
}

/// The findings of `goCheck` for a package in `go/` of a temp folder.
fn goCheckOf(a: Allocator, files: []const [2][]const u8) ![]const Diag {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    for (files) |f| {
        if (std.fs.path.dirname(f[0])) |d| try tmp.dir.createDirPath(io, d);
        try tmp.dir.writeFile(io, .{ .sub_path = f[0], .data = f[1] });
    }
    const e: Ext = .{ .path = "go", .lang = "go", .ns = "::go" };
    var diags: std.ArrayList(Diag) = .empty;
    _ = try goCheck(io, a, tmp.dir, e, try goSources(io, a, tmp.dir, e.path), &diags);
    return diags.items;
}

const good_mod = "module x\n\ngo 1.24\n\nrequire " ++ go_sdk ++ " v0.0.0\n";

test "extensions: the loader gives a module the folder of file" {
    var it: Interp = undefined;
    try it.init(testing.allocator);
    defer it.deinit();
    // A fake ztcl::wasm package, which fails as the real one does in a
    // program with no capability file, and logs the namespace and the
    // options of each load.
    _ = try it.eval(
        \\set ::log {}
        \\set ::file_cap 1
        \\namespace eval ::ztcl {}
        \\proc ::ztcl::wasm {sub m prefix args} {
        \\    if {[llength $args] && !$::file_cap} {
        \\        return -code error -errorcode {ZTCL WASM CAPABILITY file} "the WASI option dirs needs the capability file"
        \\    }
        \\    if {$m eq "bad"} {error "the module does not load"}
        \\    lappend ::log $m [uplevel 1 namespace current] $args
        \\}
    );
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const script = try loader(arena.allocator(), &.{ .{ .path = "a" }, .{ .path = "b", .ns = "::go" } }, &.{ "ext/0-a.wasm", "ext/1-b.wasm" });
    const body = script[std.mem.indexOf(u8, script, "proc ").?..];
    _ = try it.eval(body);
    // With no script, as in this eval, the modules are in the zip.
    try testing.expectEqualStrings("//zipfs:/app/ext/0-a.wasm ::rust {-wasi {dirs {/ .}}} //zipfs:/app/ext/1-b.wasm ::go {-wasi {dirs {/ .}}}", try it.str(try it.eval("set ::log")));
    try testing.expectEqualStrings("", try it.str(try it.eval("info commands ::ztcl_ext_load")));
    _ = try it.eval("set ::log {}; set ::file_cap 0");
    _ = try it.eval(body);
    try testing.expectEqualStrings("//zipfs:/app/ext/0-a.wasm ::rust {} //zipfs:/app/ext/1-b.wasm ::go {}", try it.str(try it.eval("set ::log")));
    // In a folder, the modules are next to the loader.
    _ = try it.eval("set ::log {}; set ::file_cap 1");
    _ = try it.eval(try std.fmt.allocPrint(arena.allocator(), "info script /app/ext/load.tcl\n{s}", .{body}));
    try testing.expectEqualStrings("/app/ext/0-a.wasm ::rust {-wasi {dirs {/ .}}} /app/ext/1-b.wasm ::go {-wasi {dirs {/ .}}}", try it.str(try it.eval("set ::log")));
    // Another error of the load stays an error.
    _ = try it.eval("info script {}");
    _ = try it.eval(loader_head[std.mem.indexOf(u8, loader_head, "proc ").?..]);
    _ = try it.eval("proc ::ztcl::wasm {sub m args} {error \"the module does not load\"}");
    try testing.expectError(error.TclError, it.eval("::ztcl_ext_load bad"));
    try testing.expectEqualStrings("the module does not load", try it.str(it.result));
}

// A module that opens f.txt in the folder of fd 3 and writes "hi" in
// it: `w` gives the errno of path_open or of fd_write (made with
// wasi_snapshot_preview1 path_open and fd_write, no source text).
const write_mod = "0061736d01000000011a0360097f7f7f7f7f7e7e7f7f017f60047f7f7f7f017f6000017f02460216776173695f736e617073686f745f707265766965773109706174685f6f70656e000016776173695f736e617073686f745f70726576696577310866645f77726974650001030201020503010001070e02066d656d6f72790200017700020a34013201017f4103410041104105410942c0004200410041e40010002200044020000f0b41e40028020041c000410141e80010010b0b20030041100b05662e7478740041200b0268690041c0000b082000000002000000";

test "extensions: a module writes in the root folder, not in the folder of the process" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(io, ".", testing.allocator);
    defer testing.allocator.free(root);
    var it: Interp = undefined;
    try it.init(testing.allocator);
    defer it.deinit();
    it.capabilities |= @backingInt(@import("../interp/interp.zig").Capability.file);
    try @import("../fsroot.zig").setRoot(&it, root);
    const got = try it.eval("package require ztcl::wasm\nset c [ztcl::wasm new [binary decode hex " ++ write_mod ++ "]]\n" ++
        "list [ztcl::wasm call [ztcl::wasm instantiate $c -wasi {dirs " ++ wasi_dirs ++ "}] w] [ztcl::wasm call [ztcl::wasm instantiate $c -wasi {}] w]");
    // 8 is EBADF: with no folder, fd 3 is not open.
    try testing.expectEqualStrings("0 8", try it.str(got));
    var buf: [8]u8 = undefined;
    try testing.expectEqualStrings("hi", try tmp.dir.readFile(io, "f.txt", &buf));
    try testing.expectError(error.FileNotFound, Io.Dir.cwd().access(io, "f.txt", .{}));
}

test "extensions: the findings of a Go package" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const good = "package main\n\nimport \"" ++ go_sdk ++ "\"\n\nfunc Greet(args []string) (string, error) { return \"\", nil }\n\nfunc init() {\n\tztcl.Command(\"greet\", Greet)\n}\n\nfunc main() {}\n";
    try testing.expectEqual(@as(usize, 0), (try goCheckOf(a, &.{ .{ "go/go.mod", good_mod }, .{ "go/main.go", good }, .{ "go/main_test.go", "package hello\n" } })).len);
    // No go.mod.
    var d = try goCheckOf(a, &.{.{ "go/main.go", good }});
    try testing.expectEqualStrings("no-module", d[0].code);
    // No SDK in go.mod.
    d = try goCheckOf(a, &.{ .{ "go/go.mod", "module x\n" }, .{ "go/main.go", good } });
    try testing.expectEqualStrings("no-sdk", d[0].code);
    try testing.expectEqualStrings("go.mod has no requirement of the SDK of ztcl (github.com/beetlebugorg/ztcl/sdk/go)", d[0].message);
    try testing.expectEqualStrings("go get github.com/beetlebugorg/ztcl/sdk/go@main", d[0].fix);
    // A program: a plain func main, and no import of the SDK.
    d = try goCheckOf(a, &.{ .{ "go/go.mod", good_mod }, .{ "go/main.go", "package main\n\nimport \"fmt\"\n\nfunc Greet(args []string) (string, error) { return \"\", nil }\n\nfunc main() {\n\tfmt.Println(\"hi\")\n}\n" } });
    try testing.expectEqual(@as(usize, 1), d.len);
    try testing.expectEqualStrings("no-import", d[0].code);
    try testing.expectEqualStrings("go/main.go", d[0].file);
    try testing.expectEqual(@as(u32, 7), d[0].line);
    try testing.expectEqualStrings("the package does not import the SDK of ztcl, so it registers no command; found a program: func main() at line 7 runs code, and a module runs no main", d[0].message);
    try testing.expectEqualStrings("import \"" ++ go_sdk ++ "\"\n\nfunc init() {\n\tztcl.Command(\"greet\", Greet)\n}\n\nfunc main() {}", d[0].fix);
    try testing.expectEqualStrings("go::greet World", d[0].call);
    // An import, and no ztcl.Command.
    d = try goCheckOf(a, &.{ .{ "go/go.mod", good_mod }, .{ "go/main.go", "package main\n\nimport \"" ++ go_sdk ++ "\"\n\nvar _ = ztcl.Eval\n\nfunc main() {}\n" } });
    try testing.expectEqualStrings("no-commands", d[0].code);
    try testing.expectEqualStrings("the package registers no command: no ztcl.Command call; found func main() at line 7", d[0].message);
    // Not the package main.
    d = try goCheckOf(a, &.{ .{ "go/go.mod", good_mod }, .{ "go/main.go", "// A.\npackage hello\n" } });
    try testing.expectEqualStrings("not-main", d[0].code);
    try testing.expectEqual(@as(u32, 2), d[0].line);
    try testing.expectEqualStrings("the package is hello: a module of commands is the package main", d[0].message);
    // No func main.
    d = try goCheckOf(a, &.{ .{ "go/go.mod", good_mod }, .{ "go/main.go", "package main\n\nimport \"" ++ go_sdk ++ "\"\n\nfunc init() { ztcl.Command(\"a\", nil) }\n" } });
    try testing.expectEqualStrings("no-main", d[0].code);
    // A function of a command that no ztcl.Command registers.
    d = try goCheckOf(a, &.{ .{ "go/go.mod", good_mod }, .{ "go/main.go", good ++ "\nfunc Shout(args []string) (string, error) { return \"\", nil }\n" } });
    try testing.expectEqual(@as(usize, 1), d.len);
    try testing.expectEqualStrings("not-listed", d[0].code);
    try testing.expectEqualStrings("func Shout has the signature of a command, and no ztcl.Command registers it", d[0].message);
    try testing.expectEqualStrings("ztcl.Command(\"shout\", Shout)", d[0].fix);
    // The error of go for a command of another signature.
    const sig = (try goSignatureDiag(a, .{ .path = "go" }, "# x\n./main.go:12:25: cannot use f (variable of type func(a []string) string) as ztcl.Func value in argument to ztcl.Command\n")).?;
    try testing.expectEqualStrings("go/main.go", sig.file);
    try testing.expectEqual(@as(u32, 12), sig.line);
    try testing.expectEqualStrings("a command has the signature func(args []string) (string, error): go says: cannot use f (variable of type func(a []string) string) as ztcl.Func value in argument to ztcl.Command", sig.message);
}

test "a child of the current folder inherits it" {
    try testing.expect(childCwd(Io.Dir.cwd()) == .inherit);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try testing.expect(childCwd(tmp.dir) == .dir);
}

test "a finding path uses / and has no empty part" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings("src/lib.rs", try slashJoin(a, &.{ "", "src", "lib.rs" }));
    try testing.expectEqualStrings("C:/w/src/lib.rs", try slashJoin(a, &.{ "C:\\w\\", "src\\lib.rs" }));
    try testing.expectEqualStrings("a/b", try slashJoin(a, &.{ "a/", "", "b" }));
}

test "the no-target fix puts the keg of rustup first on PATH" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const plain = try noTargetFor(a, "rust/Cargo.toml", "wasm32-wasip1", null);
    try testing.expectEqualStrings("rustup target add wasm32-wasip1", plain.fix);
    const keg = try noTargetFor(a, "rust/Cargo.toml", "wasm32-wasip1", "/opt/homebrew/opt/rustup/bin");
    try testing.expectEqualStrings("export PATH=\"/opt/homebrew/opt/rustup/bin:$PATH\"\nrustup target add wasm32-wasip1", keg.fix);
    try testing.expectEqualStrings("no-target", keg.code);
}
