//! The commands in Rust of a project: the extensions of `ztcl build`
//! (ztcl#2379, docs/project-commands.md).
//!
//! `plan` lists the extensions: the entries of the key `extensions` of
//! the project file, or else each folder of the project (the project
//! folder and the folders right under it) with a `Cargo.toml`. `build`
//! checks each crate, compiles it to `wasm32-wasip1` with cargo, and
//! loads the module in a probe interpreter, as the program will. The
//! module goes into the program as `ext/NAME.wasm`, and a first script,
//! `ext/load.tcl`, loads each one at start with `ztcl::wasm package` in
//! its namespace (`::rust` by default).
//!
//! A crate that cannot give a command is an error with a diagnostic: a
//! code, the file and the line, what the build found, and the smallest
//! fix to copy, with the Tcl line that calls the command and the anchor
//! of the docs. The diagnostics are for a person and for an AI agent
//! alike: `ztcl build -json` writes each one as a line of JSON. The cases:
//! `bin-crate` (a crate with no `cdylib`), `no-sdk` (no dependency on the
//! SDK), `no-commands` (no `ztcl::commands!` or `ztcl::register` in the
//! sources), `not-listed` (a `fn` of the signature of a command that
//! no `commands!` names: a warning), `signature` (a function of
//! `commands!` with another signature: the compile error of cargo), and
//! `clash` (a command that has the name of a command of Tcl). An entry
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
const Interp = @import("../interp.zig").Interp;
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
    /// `wasm`, or `native` (not yet).
    mode: []const u8 = "wasm",
    /// The namespace of its commands: `::` for the global one.
    ns: []const u8 = "::rust",
    /// Pairs of the name of the SDK and the name in Tcl.
    names: []const []const u8 = &.{},
    /// No check of its commands.
    helper: bool = false,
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
    var top = dir.openDir(io, ".", .{ .iterate = true }) catch return out.items;
    defer top.close(io);
    var names: std.ArrayList([]const u8) = .empty;
    var walk = top.iterate();
    while (try walk.next(io)) |e| {
        if (e.kind != .directory or e.name.len == 0 or e.name[0] == '.') continue;
        if (eql(e.name, "build") or eql(e.name, "target")) continue;
        const toml = try std.fs.path.join(a, &.{ e.name, "Cargo.toml" });
        if (isFile(io, dir, toml)) try names.append(a, try a.dupe(u8, e.name));
    }
    std.mem.sort([]const u8, names.items, {}, struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.lt);
    for (names.items) |n| try out.append(a, .{ .path = n });
    return out.items;
}

fn langGiven(d: []const project.Pair) bool {
    for (d) |q| if (eql(q.key, "lang")) return true;
    return false;
}

fn isGo(io: Io, a: Allocator, dir: Io.Dir, path: []const u8) bool {
    if (std.mem.endsWith(u8, path, ".go")) return true;
    const mod = std.fs.path.join(a, &.{ path, "go.mod" }) catch return false;
    return isFile(io, dir, mod);
}

fn isFile(io: Io, dir: Io.Dir, path: []const u8) bool {
    const st = dir.statFile(io, path, .{}) catch return false;
    return st.kind == .file;
}

/// What `build` gives: the entries for the program and the findings.
pub const Built = struct {
    entries: []const wb.Entry = &.{},
    diags: []const Diag = &.{},
    failed: bool = false,
};

/// A source file of a crate and its text.
const Source = struct { path: []const u8, text: []const u8 };

/// The `.rs` files below `src` of a crate.
fn sources(io: Io, a: Allocator, top: Io.Dir, crate: []const u8) ![]Source {
    var out: std.ArrayList(Source) = .empty;
    const src = try std.fs.path.join(a, &.{ crate, "src" });
    var dir = top.openDir(io, src, .{ .iterate = true }) catch return out.items;
    defer dir.close(io);
    var w = try dir.walk(a);
    defer w.deinit();
    while (try w.next(io)) |e| {
        if (e.kind != .file or !std.mem.endsWith(u8, e.path, ".rs")) continue;
        const p = try std.fs.path.join(a, &.{ src, e.path });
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
    const toml_path = try std.fs.path.join(a, &.{ e.path, "Cargo.toml" });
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
    if (std.mem.indexOf(u8, toml, "cdylib") == null) {
        const main_rs = try std.fs.path.join(a, &.{ e.path, "src", "main.rs" });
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
        const lib_rs = try std.fs.path.join(a, &.{ e.path, "src", "lib.rs" });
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

/// The `signature` finding of a failed cargo, or null.
fn signatureDiag(a: Allocator, e: Ext, stderr: []const u8) !?Diag {
    if (std.mem.indexOf(u8, stderr, "commands!") == null and std.mem.indexOf(u8, stderr, "ztcl::register") == null) return null;
    if (std.mem.indexOf(u8, stderr, "Reply") == null and std.mem.indexOf(u8, stderr, "expected") == null) return null;
    var file: []const u8 = try std.fs.path.join(a, &.{ e.path, "src", "lib.rs" });
    var line: u32 = 0;
    // The first location of the error: "--> src/lib.rs:12:5".
    if (std.mem.indexOf(u8, stderr, "--> ")) |k| {
        const end = std.mem.indexOfScalarPos(u8, stderr, k, '\n') orelse stderr.len;
        var parts = std.mem.splitScalar(u8, stderr[k + 4 .. end], ':');
        const f = parts.next() orelse "";
        if (f.len > 0) file = if (std.fs.path.isAbsolute(f) or eql(e.path, ".")) try a.dupe(u8, f) else try std.fs.path.join(a, &.{ e.path, f });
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
    for ([_][]const u8{ "Cargo.toml", "Cargo.lock" }) |n| {
        const p = try std.fs.path.join(a, &.{ e.path, n });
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
fn cargo(io: Io, a: Allocator, dir: Io.Dir, e: Ext, diags: *std.ArrayList(Diag), out: *Io.Writer) !?[]const u8 {
    const manifest = try std.fs.path.join(a, &.{ e.path, "Cargo.toml" });
    if (comptime builtin.cpu.arch.isWasm()) {
        try diags.append(a, .{ .code = "no-cargo", .file = manifest, .message = "a build in WebAssembly cannot run cargo" });
        return null;
    }
    try out.print("ztcl: cargo build of {s} for wasm32-wasip1\n", .{e.path});
    try out.flush();
    const r = std.process.run(a, io, .{
        .argv = &.{ "cargo", "build", "--release", "--target", "wasm32-wasip1", "--manifest-path", manifest, "--target-dir", "build/ext", "--message-format=json-render-diagnostics" },
        .cwd = .{ .dir = dir },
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
            try diags.append(a, .{ .code = "no-target", .file = manifest, .message = "Rust has no standard library of wasm32-wasip1", .hint = "add the target to Rust", .fix = "rustup target add wasm32-wasip1" });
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

/// The name of the module of an extension in the program.
fn moduleName(a: Allocator, e: Ext, i: usize) ![]const u8 {
    const base = std.fs.path.basename(if (eql(e.path, ".")) "main" else e.path);
    return std.fmt.allocPrint(a, "ext/{d}-{s}.wasm", .{ i, base });
}

/// The script that loads each module at start, and gives a command
/// the name of `names`.
pub fn loader(a: Allocator, exts: []const Ext, names: []const []const u8) ![]const u8 {
    var s: std.ArrayList(u8) = .empty;
    try s.appendSlice(a, "# Made by ztcl build: the extensions of the project (ztcl#2379).\npackage require ztcl::wasm\n");
    for (exts, names) |e, n| {
        try s.print(a, "namespace eval {s} {{\n    ztcl::wasm package //zipfs:/app/{s} Ztcl\n", .{ e.ns, n });
        var k: usize = 0;
        while (k + 1 < e.names.len) : (k += 2) try s.print(a, "    rename {s} {s}\n", .{ e.names[k], e.names[k + 1] });
        try s.appendSlice(a, "}\n");
    }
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
            .hint = "name each command in ztcl::commands! at the end of src/lib.rs",
            .fix = "ztcl::commands!(greet);",
        });
        return false;
    }
    return true;
}

/// Checks and builds each extension of the project in `dir`. A module
/// whose sources did not change since the last build comes from the
/// cache in `build/ext/cache`, with no run of cargo.
pub fn build(io: Io, a: Allocator, dir: Io.Dir, exts: []const Ext, out: *Io.Writer) !Built {
    var diags: std.ArrayList(Diag) = .empty;
    var entries: std.ArrayList(wb.Entry) = .empty;
    var names: std.ArrayList([]const u8) = .empty;
    var failed = false;
    for (exts, 0..) |e, i| {
        if (eql(e.lang, "go") or eql(e.mode, "native")) {
            try diags.append(a, .{
                .code = "not-yet",
                .file = e.path,
                .message = try std.fmt.allocPrint(a, "this version of ztcl builds only extensions in Rust of mode wasm, not {s} of mode {s}", .{ e.lang, e.mode }),
                .hint = "Go and the mode native come in a later version (ztcl#2379)",
            });
            failed = true;
            continue;
        }
        const srcs = try sources(io, a, dir, e.path);
        if (!try check(io, a, dir, e, srcs, &diags)) {
            failed = true;
            continue;
        }
        var key = try cacheKey(io, a, dir, e, srcs);
        const bytes = dir.readFileAlloc(io, key, a, .limited(64 << 20)) catch blk: {
            const b = (try cargo(io, a, dir, e, &diags, out)) orelse {
                failed = true;
                continue;
            };
            // The first run of cargo writes Cargo.lock.
            key = try cacheKey(io, a, dir, e, srcs);
            break :blk b;
        };
        if (!try probe(a, e, bytes, &diags)) {
            failed = true;
            continue;
        }
        dir.createDirPath(io, "build/ext/cache") catch {};
        dir.writeFile(io, .{ .sub_path = key, .data = bytes }) catch {};
        const name = try moduleName(a, e, i);
        try names.append(a, name);
        try entries.append(a, .{ .kind = .file, .name = name, .data = bytes });
    }
    if (!failed and names.items.len > 0) {
        try entries.insert(a, 0, .{ .kind = .script, .name = loader_name, .data = try loader(a, exts, names.items) });
    }
    return .{ .entries = entries.items, .diags = diags.items, .failed = failed };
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
            while (lines.next()) |l| try out.print("    {s}\n", .{l});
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
    try testing.expectEqual(@as(usize, 2), scanned.len);
    try testing.expectEqualStrings("alpha", scanned[0].path);
    try testing.expectEqualStrings("zed", scanned[1].path);
    const pairs = [_][]const project.Pair{
        &.{ .{ .key = "path", .value = "gopkg" }, .{ .key = "names", .value = "Greet greet" } },
        &.{ .{ .key = "path", .value = "alpha" }, .{ .key = "namespace", .value = "{}" } },
    };
    const given = try plan(io, a, tmp.dir, .{ .kind = .app, .extensions = &pairs });
    try testing.expectEqualStrings("go", given[0].lang);
    try testing.expectEqualStrings("::go", given[0].ns);
    try testing.expectEqualStrings("::", given[1].ns);
    try testing.expectEqualStrings(
        \\# Made by ztcl build: the extensions of the project (ztcl#2379).
        \\package require ztcl::wasm
        \\namespace eval ::go {
        \\    ztcl::wasm package //zipfs:/app/ext/0-gopkg.wasm Ztcl
        \\    rename Greet greet
        \\}
        \\
    , try loader(a, given[0..1], &.{"ext/0-gopkg.wasm"}));
    // Go is for a later version.
    var w: Io.Writer.Allocating = .init(a);
    const b = try build(io, a, tmp.dir, given[0..1], &w.writer);
    try testing.expect(b.failed);
    try testing.expectEqualStrings("not-yet", b.diags[0].code);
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
