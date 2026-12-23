//! `ztcl run [--allow LIST] [--net POLICY] [ARG...]`: runs the project of the current
//! folder.
//!
//! The command reads `ztcl.project` with the reader of `project.zig`,
//! which runs no Tcl. It puts `main`, then each file below the paths of
//! `files` and `data`, into a zip payload with a manifest, the same
//! payload as `ztcl build` writes (`buildnative.zig`). The `ztcl` program mounts
//! the payload at `//zipfs:/app` and sources `main` from it with the
//! capability `embedded` and the capabilities of `allow`. So a run and a
//! built program see the same paths: `[info script]` is
//! `//zipfs:/app/main.tcl`, and `source` of a file of the project needs
//! no capability `file`. A file that the project file does not list is
//! not in the payload. A path of the project is relative with no `..`,
//! and no part of it is a link (`plainPath`). The walk of a folder skips
//! each link too. So the payload has only files of the folder of the
//! project. The walk sorts the files, so the payload has the same bytes
//! on each run.
//!
//! The first run of a project with capabilities puts the question of
//! `consent.zig`, with the text of the capability lines of a script
//! (`scriptallow.zig`), on the terminal,
//! with the path of the project file, before any code of the project
//! runs: yes, always, or no (ztcl#1166). "Always" is stored for the real
//! path of the folder, the capabilities, and the hash of the code of the
//! project (ztcl#1195): a new capability of `allow` gets a question for
//! it alone, a capability that leaves `allow` leaves the stored answer,
//! and changed code gets the question for each capability again. A
//! change of the project file outside `allow` gets no question.
//! `--allow LIST` first gives those capabilities in advance, and a run
//! with no terminal stops with that flag. `ztcl build` gives no
//! question: the developer builds a project of their own, and the
//! capabilities are in the program.
//!
//! The key `net` goes into the manifest, and the program gets that
//! network policy (ztcl#1495). A policy other than `loopback` gets a
//! line in the question, and `--net POLICY` with the same policy gives
//! it in advance. The limits of the threads in `limits`, `exec_timeout`,
//! and `exec_env` go into the manifest too (`settingsOf`, ztcl#1370), and
//! `ztcl build` writes the same settings into a program. The hash of the
//! code has the text of `exec_env`: a changed `PATH` can start other
//! programs, so it gets the question again. The key `requires` and the
//! keys `compute` and `mem` of `limits` are errors here until the
//! dependencies and the limits of a project come.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const project = @import("project.zig");
const extensions = @import("extbuild.zig");
const bn = @import("buildnative.zig");
const zipwrite = @import("../zipwrite.zig");
const sock = @import("../sock.zig");
const sa = @import("scriptallow.zig");
const limitflags = @import("../limitflags.zig");
const interp = @import("../interp/interp.zig");
const TclVersion = interp.TclVersion;

pub const usage = "usage: ztcl run ?--allow LIST? ?--net POLICY? ?--? ?ARG ...?\n";

/// The name of the project file in the folder of a project.
pub const file_name = "ztcl.project";

/// The largest project file that the command reads.
const max_project = 1 << 20;
/// The largest file of a project that goes into the payload.
const max_file = 64 << 20;

/// A file of the payload: its name below `//zipfs:/app/` and its bytes.
pub const File = zipwrite.Entry;

/// What a run needs: the payload, the name of the program (`argv0`),
/// the capabilities of the payload with commas, the text of the project
/// file that gave them, and the hash of the code (`codeHash`).
pub const Prepared = struct { payload: []u8, name: []const u8, allow: []const u8, net: ?[]const u8 = null, text: []const u8, code: [64]u8 };

/// The SHA-256 of the code of a project, in hex: `main` and each file
/// of the payload, with their names, in the order of the payload. The
/// manifest is not in it, so a change of `allow` or of another key of
/// the project file is no change of the code.
pub fn codeHash(main: []const u8, main_data: []const u8, files: []const File) [64]u8 {
    var h = std.crypto.hash.sha2.Sha256.init(.{});
    const add = struct {
        fn f(s: *std.crypto.hash.sha2.Sha256, name: []const u8, data: []const u8) void {
            var len: [8]u8 = undefined;
            std.mem.writeInt(u64, &len, name.len, .little);
            s.update(&len);
            s.update(name);
            std.mem.writeInt(u64, &len, data.len, .little);
            s.update(&len);
            s.update(data);
        }
    }.f;
    add(&h, main, main_data);
    for (files) |f| add(&h, f.name, f.data);
    var d: [32]u8 = undefined;
    h.final(&d);
    return std.fmt.bytesToHex(d, .lower);
}

/// The files for the hash of the code of a run with the environment
/// `exec_env`: `files`, then the text of `exec_env` when the project has
/// one. A project with no `exec_env` keeps its hash.
pub fn hashFiles(a: Allocator, files: []const File, exec_env: ?[]const []const u8) Allocator.Error![]const File {
    const words = exec_env orelse return files;
    const out = try a.alloc(File, files.len + 1);
    @memcpy(out[0..files.len], files);
    var text: std.ArrayList(u8) = .empty;
    for (words) |v| try text.print(a, "{s}\n", .{v});
    // No path of a project starts with "/", so no file has this name.
    out[files.len] = .{ .name = "/exec_env", .data = text.items };
    return out;
}

/// The settings of a program from the keys `net`, `limits`,
/// `exec_timeout`, and `exec_env` of its project, for the manifest.
pub const Settings = struct {
    /// The network policy, or empty for `loopback`.
    net: []const u8 = "",
    /// The limit flags of the threads and their values.
    limits: []const u8 = "",
    tensor_threads: u32 = 0,
    exec_timeout: u32 = 0,
    exec_env: ?[]const []const u8 = null,
};

/// The count of `--tensor-threads` or of the key of a project: a number
/// of 1 or more, or null.
pub fn tensorThreads(text: []const u8) ?u32 {
    const n = std.fmt.parseInt(u32, text, 10) catch return null;
    return if (n >= 1) n else null;
}

/// The settings of `proj`, or the text of an error. `cmd` is the name of
/// the command in a message.
pub fn settingsOf(a: Allocator, cmd: []const u8, proj: project.Project) Allocator.Error!union(enum) { ok: Settings, err: []const u8 } {
    var s: Settings = .{ .exec_timeout = proj.exec_timeout, .exec_env = proj.exec_env };
    const net = if (proj.net) |n| std.mem.trim(u8, n, " \t") else "";
    if (std.mem.indexOfAny(u8, net, "\r\n\t") != null or (net.len > 0 and (try sock.parsePolicy(a, net)) == null))
        return .{ .err = "bad network policy in the key net: must be loopback, any, or allow= and a list of rules" };
    if (!std.mem.eql(u8, net, "loopback")) s.net = net;
    // The limits of the threads, as the limit flags of the command line.
    var text: std.ArrayList(u8) = .empty;
    for (proj.limits) |l| {
        if (std.mem.eql(u8, l.key, project.tensor_threads_key)) {
            s.tensor_threads = tensorThreads(l.value) orelse
                return .{ .err = try std.fmt.allocPrint(a, "tensor-threads of limits in ztcl.project needs a number of 1 or more: \"{s}\"", .{try sa.cleaned(a, l.value)}) };
            continue;
        }
        if (!project.isThreadLimit(l.key))
            return .{ .err = try std.fmt.allocPrint(a, "{s} does not yet apply the key {s} of limits: only the limits of the threads", .{ cmd, l.key }) };
        const flag = try std.fmt.allocPrint(a, "--{s}", .{l.key});
        var check: limitflags.Limits = .{};
        limitflags.parse(&check, flag, l.value) catch
            return .{ .err = try std.fmt.allocPrint(a, "{s} of limits in ztcl.project needs a number: \"{s}\"", .{ l.key, try sa.cleaned(a, l.value) }) };
        if (text.items.len > 0) try text.append(a, ' ');
        try text.print(a, "{s} {s}", .{ flag, l.value });
    }
    s.limits = text.items;
    return .{ .ok = s };
}

/// Gives the time limit and the environment of a project to the programs
/// of `exec` in `it`, as `--exec-timeout` and `--exec-env` do. Call it
/// before the capability `exec`. A build with no `exec` has no such
/// settings. `words` is the key `exec_env`, and `pairs` the environment
/// of the user. The memory of `a` stays in use as long as `it`.
pub fn applyExec(it: *interp.Interp, a: Allocator, timeout_ms: u32, words: ?[]const []const u8, pairs: []const [:0]const u8) Allocator.Error!void {
    const Exec = @TypeOf(it.hosts.exec);
    if (comptime @hasField(Exec, "timeout_ms")) it.hosts.exec.timeout_ms = timeout_ms;
    // An empty list is an environment with no variable (`env_given`).
    if (comptime @hasField(Exec, "env_given")) if (words) |w| {
        it.hosts.exec.env = try bn.listedEnv(a, pairs, w);
        it.hosts.exec.env_given = true;
    };
}

/// The payload of `proj` with the files `files`, or the text of an error.
/// `files` has no entry for `main`: the payload puts it first.
pub fn payloadOf(a: Allocator, proj: project.Project, main_data: []const u8, files: []const File) Allocator.Error!union(enum) { ok: []u8, err: []const u8 } {
    if (proj.kind == .library) return .{ .err = "a library has no main: run a script of it with ztcl FILE" };
    if (proj.kind == .firmware) return .{ .err = "a firmware project runs on its board: ztcl build makes build/NAME.hex, ztcl firmware uploads it, and ztcl avr run MAIN -board BOARD runs it in the simulator" };
    const main = proj.main orelse return .{ .err = "ztcl.project has no key main" };
    if (!relative(main)) return .{ .err = try std.fmt.allocPrint(a, "{s}: " ++ not_relative, .{try sa.cleaned(a, main)}) };
    if (proj.requires.len > 0) return .{ .err = "ztcl run does not yet load the packages of requires" };
    const set = switch (try settingsOf(a, "ztcl run", proj)) {
        .ok => |s| s,
        .err => |m| return .{ .err = m },
    };
    var entries: std.ArrayList(File) = .empty;
    try entries.append(a, .{ .name = main, .data = main_data });
    for (files) |f| {
        const seen = for (entries.items) |e| {
            if (std.mem.eql(u8, e.name, f.name)) break true;
        } else false;
        if (!seen) try entries.append(a, f);
    }
    // A second file with the name of the manifest gives a payload that
    // no program reads.
    for (entries.items) |e| if (std.mem.eql(u8, e.name, bn.manifest_name)) return .{ .err = bn.taken_name };
    const allow = try project.joinCapabilities(a, proj.allow);
    // The loader of the extensions of the project runs before main.
    const has_ext = for (entries.items) |e| {
        if (std.mem.eql(u8, e.name, extensions.loader_name)) break true;
    } else false;
    const manifest: bn.Manifest = .{ .scripts = if (has_ext) &.{ extensions.loader_name, main } else &.{main}, .allow = allow, .read_only = try std.mem.join(a, ",", proj.read_only), .writable = try std.mem.join(a, ",", proj.write), .tcl = proj.tcl orelse TclVersion.host_default, .net = set.net, .limits = set.limits, .tensor_threads = set.tensor_threads, .exec_timeout = set.exec_timeout, .exec_env = set.exec_env };
    try entries.append(a, .{ .name = bn.manifest_name, .data = manifest.write(a) catch |e| switch (e) {
        error.BadName => return .{ .err = "a path of the project has a line end or a NUL" },
        error.OutOfMemory => return error.OutOfMemory,
    } });
    const payload = zipwrite.write(a, entries.items, false) catch |e| switch (e) {
        error.TooLarge => return .{ .err = "the files of the project are too large for a payload" },
        error.OutOfMemory => return error.OutOfMemory,
    };
    return .{ .ok = payload };
}

/// Reads the project of the folder `dir` and gives what a run needs, or
/// prints the error to `err` and gives null.
pub fn prepare(io: Io, a: Allocator, dir: Io.Dir, env: *const std.process.Environ.Map, err: *Io.Writer) !?Prepared {
    const read = try readProjectText(io, a, dir, "ztcl run", err) orelse return null;
    var proj = read.project;
    // A relative folder of read_only or write is below the folder of the
    // project, so the same project file works where it is cloned.
    if (proj.read_only.len > 0 or proj.write.len > 0) {
        const base = dir.realPathFileAlloc(io, ".", a) catch |e| {
            try err.print("ztcl run: the folder of the project: {s}\n", .{@errorName(e)});
            return null;
        };
        proj.read_only = try project.resolveFolders(a, base, proj.read_only);
        proj.write = try project.resolveFolders(a, base, proj.write);
    }
    // `main` is a path of the project, as each path of `files`. A file
    // outside the folder is not code of the project: a run with no
    // capability and no question does not read it.
    if (proj.main) |m| if (!try plainPath(io, a, dir, "ztcl run", m, err)) return null;
    const main_data = if (proj.main) |m| dir.readFileAlloc(io, m, a, .limited(max_file)) catch |e| {
        try pathError(err, "ztcl run", m, e);
        return null;
    } else "";
    var files: std.ArrayList(File) = .empty;
    for ([_][]const []const u8{ proj.files, proj.data }) |list| for (list) |path| {
        if (!try addPath(io, a, dir, path, &files, err)) return null;
    };
    // The commands in Rust of the project (ztcl#2379), built or from
    // the cache of `build/ext`.
    const exts = try extensions.plan(io, a, dir, proj);
    if (exts.len > 0) {
        const built = try extensions.buildWith(io, a, dir, exts, env, .{ .run = true }, err);
        try extensions.report(a, built.diags, false, err);
        if (built.failed) return null;
        for (built.entries) |e| try files.append(a, .{ .name = e.name, .data = e.data });
    }
    return switch (try payloadOf(a, proj, main_data, files.items)) {
        .ok => |p| .{
            .payload = p,
            .name = proj.name orelse "main",
            .allow = try project.joinCapabilities(a, proj.allow),
            .net = proj.net,
            .text = read.text,
            .code = codeHash(proj.main orelse "", main_data, try hashFiles(a, files.items, proj.exec_env)),
        },
        .err => |m| {
            try err.print("ztcl run: {s}\n", .{m});
            return null;
        },
    };
}

/// Reads the project file of the folder `dir`, or prints the error to
/// `err` and gives null. `cmd` is the name of the command in a message.
pub fn readProject(io: Io, a: Allocator, dir: Io.Dir, cmd: []const u8, err: *Io.Writer) !?project.Project {
    const read = try readProjectText(io, a, dir, cmd, err) orelse return null;
    return read.project;
}

/// The project of `readProject` and the text of its file.
fn readProjectText(io: Io, a: Allocator, dir: Io.Dir, cmd: []const u8, err: *Io.Writer) !?struct { project: project.Project, text: []const u8 } {
    const text = dir.readFileAlloc(io, file_name, a, .limited(max_project)) catch |e| {
        switch (e) {
            error.FileNotFound => try err.print("{s}: no {s} in this folder: make a project with ztcl init, or run a script with ztcl FILE\n", .{ cmd, file_name }),
            else => try err.print("{s}: {s}: {s}\n", .{ cmd, file_name, @errorName(e) }),
        }
        return null;
    };
    return switch (try project.read(a, text)) {
        .ok => |p| .{ .project = p, .text = text },
        .err => |e| {
            // A message can have a key or a value of the file, which
            // can come from another person: no code of a terminal of it
            // goes to the terminal.
            try err.print("{s}:{d}: ", .{ file_name, e.line });
            try sa.clean(err, e.message);
            try err.writeAll("\n");
            return null;
        },
    };
}

/// Adds the file `path`, or each file below the folder `path`, to `files`.
fn addPath(io: Io, a: Allocator, dir: Io.Dir, path: []const u8, files: *std.ArrayList(File), err: *Io.Writer) !bool {
    return addPathOf(io, a, dir, "ztcl run", path, files, err);
}

/// Adds the file `path`, or each file below the folder `path`, to
/// `files`, in sorted order and with no link: `plainPath` takes the
/// path, and the walk leaves out each entry that is not a file. `cmd` is
/// the name of the command in a message.
pub fn addPathOf(io: Io, a: Allocator, dir: Io.Dir, cmd: []const u8, path: []const u8, files: *std.ArrayList(File), err: *Io.Writer) !bool {
    if (!try plainPath(io, a, dir, cmd, path, err)) return false;
    var sub = dir.openDir(io, path, .{ .iterate = true }) catch |e| switch (e) {
        error.NotDir => {
            const data = dir.readFileAlloc(io, path, a, .limited(max_file)) catch |e2| {
                try pathError(err, cmd, path, e2);
                return false;
            };
            try files.append(a, .{ .name = path, .data = data });
            return true;
        },
        else => {
            try pathError(err, cmd, path, e);
            return false;
        },
    };
    defer sub.close(io);
    var names: std.ArrayList([]const u8) = .empty;
    var walk = try sub.walk(a);
    defer walk.deinit();
    while (try walk.next(io)) |e| {
        if (e.kind != .file) continue;
        try names.append(a, try a.dupe(u8, e.path));
    }
    std.mem.sort([]const u8, names.items, {}, lessThan);
    for (names.items) |rel| {
        const data = try sub.readFileAlloc(io, rel, a, .limited(max_file));
        const name = try std.fmt.allocPrint(a, "{s}/{s}", .{ std.mem.trimEnd(u8, path, "/"), rel });
        std.mem.replaceScalar(u8, name, '\\', '/');
        try files.append(a, .{ .name = name, .data = data });
    }
    return true;
}

/// Writes the error `e` of the path `path` to `err`, as `CMD: PATH:
/// Error`. Each error of a path of these commands goes through this
/// function. A path is a value of the project file, which can come from
/// another person: no code of a terminal of it goes to the terminal.
pub fn pathError(err: *Io.Writer, cmd: []const u8, path: []const u8, e: anyerror) Io.Writer.Error!void {
    try err.print("{s}: ", .{cmd});
    try sa.clean(err, path);
    try err.print(": {s}\n", .{@errorName(e)});
}

/// The characters that separate the parts of a path on this host. A
/// backslash separates them only on Windows. On Linux and macOS it is a
/// character of a file name: `zz\link` is one file there, which can be a
/// link, and no file `zz` exists.
const separators = if (@import("builtin").os.tag == .windows) "/\\" else "/";

/// The error of a path of `main`, `files`, `data`, or `tests` that
/// `relative` does not take.
const not_relative = "a path of the project is relative, with no \"..\"";

/// True when `path` of the project in `dir` is a path of its own: it is
/// relative with no `..`, each part of it is a file or a folder, and no
/// part of it is a symbolic link. A link
/// can name a folder or a file outside the project, such as a folder of
/// the user. Its files then go into the payload, and the code of the
/// project reads them with no capability and no question. The `run`
/// command of ztk has the same rule. The function splits the path as the
/// host does (`separators`), so each part that the read goes through
/// gets the check. A path that does not exist gives true: the read gives
/// its error. For each other path the function writes the error to
/// `err`, with the name `cmd` of the command.
pub fn plainPath(io: Io, a: Allocator, dir: Io.Dir, cmd: []const u8, path: []const u8, err: *Io.Writer) !bool {
    if (!relative(path)) {
        try err.print("{s}: {s}: " ++ not_relative ++ "\n", .{ cmd, try sa.cleaned(a, path) });
        return false;
    }
    // Each part of the path, from the first folder to the path itself.
    var parts = std.mem.tokenizeAny(u8, path, separators);
    while (parts.next()) |_| {
        const part = path[0..parts.index];
        const st = dir.statFile(io, part, .{ .follow_symlinks = false }) catch |e| switch (e) {
            // A longer part does not exist then. The loop continues, so
            // that the check of a part never depends on a shorter part.
            error.FileNotFound => continue,
            else => {
                try pathError(err, cmd, part, e);
                return false;
            },
        };
        if (st.kind == .sym_link) {
            try err.print("{s}: {s}: a file of the project is not a link\n", .{ cmd, try sa.cleaned(a, part) });
            return false;
        }
        // The read of a named pipe waits for a writer, with no end. A
        // device and a socket are no files of a project too.
        if (st.kind != .file and st.kind != .directory) {
            try err.print("{s}: {s}: a path of the project is a file or a folder\n", .{ cmd, try sa.cleaned(a, part) });
            return false;
        }
    }
    return true;
}

/// True for a relative path with no element `..`.
pub fn relative(path: []const u8) bool {
    if (path.len == 0 or path[0] == '/' or path[0] == '\\') return false;
    if (path.len > 1 and path[1] == ':') return false;
    var it = std.mem.tokenizeAny(u8, path, "/\\");
    while (it.next()) |e| if (std.mem.eql(u8, e, "..")) return false;
    return true;
}

fn lessThan(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

const zipread = @import("../zipread.zig");

fn parsed(a: Allocator, text: []const u8) !project.Project {
    return switch (try project.read(a, text)) {
        .ok => |p| p,
        .err => error.TestUnexpectedResult,
    };
}

test "run: the payload has main first, the files, and the manifest" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const proj = try parsed(a, "format 1\nkind tool\nname foo\nmain main.tcl\nfiles {lib}\nallow {file channels}\ntcl 8.6\n");
    const files = [_]File{ .{ .name = "lib/foo.tcl", .data = "proc f {} {}" }, .{ .name = "main.tcl", .data = "again" } };
    const r = try payloadOf(a, proj, "puts hi", &files);
    const z = try zipread.Archive.parse(a, r.ok);
    try std.testing.expectEqualStrings("puts hi", try z.extract(a, z.find("main.tcl").?));
    try std.testing.expectEqualStrings("proc f {} {}", try z.extract(a, z.find("lib/foo.tcl").?));
    const m = try bn.Manifest.parse(a, try z.extract(a, z.find(bn.manifest_name).?));
    try std.testing.expectEqual(1, m.scripts.len);
    try std.testing.expectEqualStrings("main.tcl", m.scripts[0]);
    try std.testing.expectEqualStrings("file,channels", m.allow);
    try std.testing.expectEqual(TclVersion.parse("8.6").?, m.tcl);
}

test "run: the key net goes to the manifest of the payload" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_]struct { text: []const u8, net: []const u8 }{
        .{ .text = "net {allow=example.com:443}\n", .net = "allow=example.com:443" },
        .{ .text = "net any\n", .net = "any" },
        .{ .text = "net loopback\n", .net = "" },
        .{ .text = "", .net = "" },
    };
    for (cases) |c| {
        const text = try std.mem.concat(a, u8, &.{ "format 1\nkind tool\nname a\nmain m.tcl\n", c.text });
        const r = try payloadOf(a, try parsed(a, text), "", &.{});
        const z = try zipread.Archive.parse(a, r.ok);
        const m = try bn.Manifest.parse(a, try z.extract(a, z.find(bn.manifest_name).?));
        try std.testing.expectEqualStrings(c.net, m.net);
    }
}

test "run: a library, requires, a bad net, and bad limits are errors" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_]struct { text: []const u8, err: []const u8 }{
        .{ .text = "format 1\nkind library\npath x/y\n", .err = "a library has no main: run a script of it with ztcl FILE" },
        .{ .text = "format 1\nkind tool\nname a\nmain m.tcl\nrequires {x/y v1.0.0}\n", .err = "ztcl run does not yet load the packages of requires" },
        .{ .text = "format 1\nkind tool\nname a\nmain m.tcl\nnet {bad policy}\n", .err = "bad network policy in the key net: must be loopback, any, or allow= and a list of rules" },
        .{ .text = "format 1\nkind tool\nname a\nmain /etc/hostname\n", .err = "/etc/hostname: a path of the project is relative, with no \"..\"" },
        .{ .text = "format 1\nkind tool\nname a\nmain lib/../../m.tcl\n", .err = "lib/../../m.tcl: a path of the project is relative, with no \"..\"" },
        .{ .text = "format 1\nkind tool\nname a\nmain m.tcl\nlimits {mem 64M}\n", .err = "ztcl run does not yet apply the key mem of limits: only the limits of the threads" },
        .{ .text = "format 1\nkind tool\nname a\nmain m.tcl\nlimits {thread-mem 64M}\n", .err = "thread-mem of limits in ztcl.project needs a number: \"64M\"" },
        .{ .text = "format 1\nkind tool\nname a\nmain m.tcl\nlimits {tensor-threads 0}\n", .err = "tensor-threads of limits in ztcl.project needs a number of 1 or more: \"0\"" },
    };
    for (cases) |c| {
        const r = try payloadOf(a, try parsed(a, c.text), "", &.{});
        try std.testing.expectEqualStrings(c.err, r.err);
    }
}

test "run: the limits of the threads and the settings of exec go to the manifest (#1370)" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const head = "format 1\nkind tool\nname a\nmain m.tcl\n";
    const cases = [_]struct { text: []const u8, want: []const u8 }{
        // With no key, the manifest has no line of a setting.
        .{ .text = "", .want = "script m.tcl\n" },
        .{ .text = "limits {thread-mem 1048576 threads-process 4 tensor-threads 2}\n", .want = "script m.tcl\nlimits --thread-mem 1048576 --threads-process 4\ntensor_threads 2\n" },
        .{ .text = "exec_timeout 500\nexec_env {PATH LANG=C}\n", .want = "script m.tcl\nexec_timeout 500\nexec_env PATH\nexec_env LANG=C\n" },
        .{ .text = "exec_env {}\n", .want = "script m.tcl\nexec_env \n" },
    };
    for (cases) |c| {
        const r = try payloadOf(a, try parsed(a, try std.mem.concat(a, u8, &.{ head, c.text })), "", &.{});
        const z = try zipread.Archive.parse(a, r.ok);
        try std.testing.expectEqualStrings(c.want, try z.extract(a, z.find(bn.manifest_name).?));
    }
}

test "run: a changed exec_env changes the hash of the code (#1370)" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = [_]File{.{ .name = "lib/a.tcl", .data = "x" }};
    const plain = codeHash("m.tcl", "", &files);
    const none = codeHash("m.tcl", "", try hashFiles(a, &files, null));
    const one = codeHash("m.tcl", "", try hashFiles(a, &files, &.{"PATH=/bin"}));
    const two = codeHash("m.tcl", "", try hashFiles(a, &files, &.{"PATH=/tmp"}));
    try std.testing.expectEqualStrings(&plain, &none);
    try std.testing.expect(!std.mem.eql(u8, &plain, &one));
    try std.testing.expect(!std.mem.eql(u8, &one, &two));
}

test "run: an error of the project file has no code of a terminal" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const head = "format 1\nkind tool\nname a\nmain m.tcl\n";
    // The codes clear the screen and set the title of the window.
    const esc = "\x1b[2J\x1b]0;t\x07";
    for ([_][]const u8{
        head ++ "test_allow {" ++ esc ++ "}\n",
        head ++ "exec_timeout {" ++ esc ++ "}\n",
        head ++ "exec_env {{A\xc2\x9b2J=1} {A\xc2\x9b2J=2}}\n",
        head ++ "{" ++ esc ++ "} x\n",
    }) |text| {
        try tmp.dir.writeFile(io, .{ .sub_path = file_name, .data = text });
        var err: Io.Writer.Allocating = .init(a);
        try std.testing.expect((try readProject(io, a, tmp.dir, "ztcl run", &err.writer)) == null);
        const got = err.written();
        try std.testing.expect(std.mem.startsWith(u8, got, "ztcl.project:5: "));
        try std.testing.expect(std.mem.endsWith(u8, got, "\n"));
        for (got[0 .. got.len - 1]) |c| try std.testing.expect(c >= 0x20 and c != 0x7f);
        try std.testing.expect(std.mem.indexOf(u8, got, "\xc2\x9b") == null);
    }
    // The limits come after the reader: the value of a limit.
    const r = try payloadOf(a, try parsed(a, head ++ "limits {threads {" ++ esc ++ "}}\n"), "", &.{});
    try std.testing.expectEqualStrings("threads of limits in ztcl.project needs a number: \"[2J]0;t\"", r.err);
}

test "run: a main outside the folder of the project is not read (#1370)" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    // A script of the user next to the folder of the project.
    try tmp.dir.writeFile(io, .{ .sub_path = "outside.tcl", .data = "puts outside" });
    try tmp.dir.createDirPath(io, "proj");
    var dir = try tmp.dir.openDir(io, "proj", .{});
    defer dir.close(io);
    try dir.writeFile(io, .{ .sub_path = "inside.tcl", .data = "puts inside" });
    const full = try tmp.dir.realPathFileAlloc(io, "outside.tcl", a);
    var env: std.process.Environ.Map = .init(a);
    for ([_][]const u8{ full, "../outside.tcl" }) |main| {
        try dir.writeFile(io, .{ .sub_path = file_name, .data = try std.fmt.allocPrint(a, "format 1\nkind tool\nname a\nmain {{{s}}}\n", .{main}) });
        var err: Io.Writer.Allocating = .init(a);
        try std.testing.expect((try prepare(io, a, dir, &env, &err.writer)) == null);
        try std.testing.expectEqualStrings(try std.fmt.allocPrint(a, "ztcl run: {s}: a path of the project is relative, with no \"..\"\n", .{main}), err.written());
    }
    // A main in the folder runs as before.
    try dir.writeFile(io, .{ .sub_path = file_name, .data = "format 1\nkind tool\nname a\nmain inside.tcl\n" });
    var err: Io.Writer.Allocating = .init(a);
    const p = (try prepare(io, a, dir, &env, &err.writer)).?;
    try std.testing.expectEqualStrings("", err.written());
    const z = try zipread.Archive.parse(a, p.payload);
    try std.testing.expectEqualStrings("puts inside", try z.extract(a, z.find("inside.tcl").?));
}

test "run: a link in a path of the project is an error (#1370)" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    // The files of the user are next to the folder of the project.
    try tmp.dir.createDirPath(io, "user");
    try tmp.dir.writeFile(io, .{ .sub_path = "user/secret.txt", .data = "the secret" });
    try tmp.dir.writeFile(io, .{ .sub_path = "user/start.tcl", .data = "puts outside" });
    try tmp.dir.createDirPath(io, "proj/lib");
    var dir = try tmp.dir.openDir(io, "proj", .{});
    defer dir.close(io);
    try dir.writeFile(io, .{ .sub_path = "main.tcl", .data = "puts inside" });
    try dir.writeFile(io, .{ .sub_path = "lib/a.tcl", .data = "proc a {} {}" });
    // A host that gives no right to make a link has no such project.
    dir.symLink(io, "../user", "data", .{ .is_directory = true }) catch return error.SkipZigTest;
    try dir.symLink(io, "../user/secret.txt", "one.txt", .{});
    try dir.symLink(io, "../user/start.tcl", "start.tcl", .{});
    try dir.symLink(io, "../../user/secret.txt", "lib/in.txt", .{});
    var env: std.process.Environ.Map = .init(a);
    const head = "format 1\nkind tool\nname a\n";
    const cases = [_]struct { text: []const u8, part: []const u8 }{
        // A link to a folder, a link in a part of a path, a link to a
        // file, and a main that is a link.
        .{ .text = "main main.tcl\ndata {data}\n", .part = "data" },
        .{ .text = "main main.tcl\ndata {data/secret.txt}\n", .part = "data" },
        .{ .text = "main main.tcl\nfiles {lib one.txt}\n", .part = "one.txt" },
        .{ .text = "main start.tcl\n", .part = "start.tcl" },
    };
    for (cases) |c| {
        try dir.writeFile(io, .{ .sub_path = file_name, .data = try std.mem.concat(a, u8, &.{ head, c.text }) });
        var err: Io.Writer.Allocating = .init(a);
        try std.testing.expect((try prepare(io, a, dir, &env, &err.writer)) == null);
        try std.testing.expectEqualStrings(try std.fmt.allocPrint(a, "ztcl run: {s}: a file of the project is not a link\n", .{c.part}), err.written());
    }
    // A backslash is a character of a file name on Linux and macOS: the
    // link `zz\link` is one file there, and no file `zz` exists.
    if (@import("builtin").os.tag != .windows) {
        try dir.symLink(io, "../user", "zz\\link", .{ .is_directory = true });
        for ([_][]const u8{ "main main.tcl\ndata {{zz\\link}}\n", "main main.tcl\nfiles {{zz\\link/secret.txt}}\n", "main {zz\\link/start.tcl}\n" }) |text| {
            try dir.writeFile(io, .{ .sub_path = file_name, .data = try std.mem.concat(a, u8, &.{ head, text }) });
            var err: Io.Writer.Allocating = .init(a);
            try std.testing.expect((try prepare(io, a, dir, &env, &err.writer)) == null);
            try std.testing.expectEqualStrings("ztcl run: zz\\link: a file of the project is not a link\n", err.written());
        }
    }
    // `ztcl test` adds its paths with the same function.
    var files: std.ArrayList(File) = .empty;
    var err: Io.Writer.Allocating = .init(a);
    try std.testing.expect(!try addPathOf(io, a, dir, "ztcl test", "data", &files, &err.writer));
    try std.testing.expectEqualStrings("ztcl test: data: a file of the project is not a link\n", err.written());
    try std.testing.expectEqual(@as(usize, 0), files.items.len);
    // A link in a folder of the project is not in the payload. The files
    // of the folder are.
    try dir.writeFile(io, .{ .sub_path = file_name, .data = head ++ "main main.tcl\nfiles {lib}\n" });
    err.clearRetainingCapacity();
    const p = (try prepare(io, a, dir, &env, &err.writer)).?;
    try std.testing.expectEqualStrings("", err.written());
    const z = try zipread.Archive.parse(a, p.payload);
    try std.testing.expect(z.find("lib/a.tcl") != null);
    try std.testing.expect(z.find("lib/in.txt") == null);
}

test "run: a file of the project with the name of the manifest is an error (#1370)" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const proj = try parsed(a, "format 1\nkind tool\nname a\nmain m.tcl\nfiles {{.ztcl}}\n");
    const r = try payloadOf(a, proj, "", &.{.{ .name = bn.manifest_name, .data = "script m.tcl\nallow exec\n" }});
    try std.testing.expectEqualStrings(".ztcl/manifest: the manifest of the program has this name: give the file another name", r.err);
    // The payload of each other file has one manifest, which a program reads.
    const ok = try payloadOf(a, proj, "", &.{.{ .name = ".ztcl/other", .data = "x" }});
    _ = try zipread.Archive.parse(a, ok.ok);
}

test "run: the error of a path has no code of a terminal (#1370)" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "main.tcl", .data = "puts main" });
    var env: std.process.Environ.Map = .init(a);
    const head = "format 1\nkind tool\nname a\n";
    // A path that does not exist, with the code that clears the screen
    // and with a C1 control in UTF-8.
    for ([_][]const u8{ "main main.tcl\nfiles {{\x1b[2Jzz}}\n", "main main.tcl\ndata {{\x1b[2\xc2\x9bJzz}}\n", "main {\x1b[2Jzz}\n" }) |text| {
        try tmp.dir.writeFile(io, .{ .sub_path = file_name, .data = try std.mem.concat(a, u8, &.{ head, text }) });
        var err: Io.Writer.Allocating = .init(a);
        try std.testing.expect((try prepare(io, a, tmp.dir, &env, &err.writer)) == null);
        try expectCleanError("ztcl run: [2Jzz: ", err.written());
    }
    // `ztcl test` adds the folder of its tests with the same function.
    var files: std.ArrayList(File) = .empty;
    var err: Io.Writer.Allocating = .init(a);
    try std.testing.expect(!try addPathOf(io, a, tmp.dir, "ztcl test", "\x1b[2Jzz", &files, &err.writer));
    try expectCleanError("ztcl test: [2Jzz: ", err.written());
}

/// Fails unless `text` is one line that starts with `start` and has no
/// control character before its line end. The name of the error is not
/// in the check: Windows gives another name than FileNotFound for a
/// file name with a control character.
fn expectCleanError(start: []const u8, text: []const u8) !void {
    try std.testing.expectStringStartsWith(text, start);
    try std.testing.expectStringEndsWith(text, "\n");
    for (text[0 .. text.len - 1]) |c| try std.testing.expect(c >= 0x20 and c != 0x7f and c < 0x80);
}

test "run: a named pipe is no path of a project (#1370)" {
    if (@import("builtin").os.tag != .linux) return error.SkipZigTest;
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const linux = std.os.linux;
    if (linux.errno(linux.mknodat(tmp.dir.handle, "pipe", linux.S.IFIFO | 0o600, 0)) != .SUCCESS) return error.SkipZigTest;
    try tmp.dir.writeFile(io, .{ .sub_path = "a.txt", .data = "a" });
    // The check stops before the read, which waits for a writer.
    var err: Io.Writer.Allocating = .init(a);
    try std.testing.expect(!try plainPath(io, a, tmp.dir, "ztcl run", "pipe", &err.writer));
    try std.testing.expectEqualStrings("ztcl run: pipe: a path of the project is a file or a folder\n", err.written());
    err.clearRetainingCapacity();
    try std.testing.expect(try plainPath(io, a, tmp.dir, "ztcl run", "a.txt", &err.writer));
    try std.testing.expectEqualStrings("", err.written());
}

test "run: a path of the project is relative" {
    try std.testing.expect(relative("lib"));
    try std.testing.expect(relative("lib/a.tcl"));
    try std.testing.expect(!relative("/etc"));
    try std.testing.expect(!relative("C:/x"));
    try std.testing.expect(!relative("lib/../../x"));
    try std.testing.expect(!relative(""));
}
