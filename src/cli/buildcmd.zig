//! `ztcl build [--target T] [--embed PATH]... -o OUT script.tcl...`
//! `ztcl build --wasm [--base FILE] [--embed PATH]... -o OUT script.tcl...`
//!
//! The native form writes a copy of the runtime binary of the target
//! with a zip payload (`src/cli/buildnative.zig`): the scripts, the files,
//! and the manifest. The runtime is the file of `--runtime`, or
//! `T/ztcl` in the folder of ZTCL_RUNTIME_DIR, or in
//! `../lib/ztcl/runtime/` next to the folder of the program, or for the
//! host target the program itself.
//!
//! The wasm form writes a copy of ztcl.wasm with the scripts and the files in it. The
//! module runs the scripts in order, as `ztcl a.tcl b.tcl` does. The
//! files of `--embed` are under `//zipfs:/app/` with the path as given.
//! A folder adds each file below it. See src/wasmbundle.zig.
//!
//! The base module is the file of `--base`, or of the environment
//! variable ZTCL_WASM, or `../lib/ztcl.wasm` next to the folder of the
//! program. The command needs no Zig toolchain.
//!
//! `ztcl build --component [--base FILE] [--allow LIST] [--root PATH] -o OUT.wasm
//! script.tcl...` writes a copy of the command component of WASI 0.3.2
//! with the payload of the native form in its core module. The base is
//! the file of `--base`, of ZTCL_COMPONENT, or
//! `../lib/ztcl.component.wasm` next to the folder of the program.
//!
//! `ztcl build` with no script and no `-o`, in the folder of a project,
//! builds the project of `ztcl.project` (runcmd.zig reads it): `main` is
//! the script, each path of `files` and `data` is an `--embed`, `allow`
//! and `tcl` are the defaults of `--allow` and `--tcl`, and the program
//! is `build/NAME` (`build/NAME.exe` for Windows). The keys `net`,
//! `limits`, `exec_timeout`, and `exec_env` go into the manifest of the
//! program. So the program has the files and the settings that `ztcl run`
//! gives the same script.
//!
//! `--aot` adds the tier 1 machine code of the procs of the scripts, and
//! of the embedded files with the extension .tcl, to the code region of
//! the runtime (`src/cli/buildaot.zig`). The runtime is a build of
//! `zig build -Daot-region` for the CPU and the system of this computer.
//! The layout record of the runtime comes from a run of `RUNTIME
//! --jit-layout`, or from the file of `--aot-layout` (the record in
//! hex). With `--aot` the JIT is off for the other code of the program,
//! so the program maps no executable memory.
//!
//! `ztcl version -m FILE` prints the manifest of a program that this
//! command made (`versionCmd`).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

/// Whether this build compiles AOT code (`--aot`): not on WebAssembly.
const has_aot = !@import("builtin").cpu.arch.isWasm();
const std = @import("std");
const Io = std.Io;
const tcl = @import("ztcl");
const project = tcl.project;
const wb = tcl.wasmbundle;
const runcmd = tcl.runcmd;

pub const usage =
    \\usage: ztcl build ?--target T? ?--runtime FILE? ?--allow LIST? ?--root PATH? ?--read-only A,B? ?--no-jit? ?--aot? ?--threads N ...? ?--tensor-threads N?
    \\                  [--tcl 8.6] [--compress] [--yes] [--embed PATH]... -o OUT script.tcl...
    \\       ztcl build [--target T] [--aot] [-json] in the folder of a project: build/NAME from ztcl.project
    \\                  with its commands in Rust (-json: the findings as lines of JSON)
    \\       ztcl build --strip [--keep LIST] [--drop-module LIST] [--trust-scan] [--check] [--profile]
    \\                  [--test FILE]... [--strip-manifest FILE] [--src DIR] [other options] -o OUT script.tcl...
    \\       ztcl build --wasm [--base ztcl.wasm] [--tcl 8.6] [--embed PATH]... -o OUT.wasm script.tcl...
    \\       ztcl build --component [--base ztcl.component.wasm] [--allow LIST] [--root PATH]
    \\                  [--compress] [--embed PATH]... -o OUT.wasm script.tcl...
    \\
;

/// Runs the command. `args` are the words after `build`. Gives the exit
/// code.
pub fn run(io: Io, a: std.mem.Allocator, env: anytype, args: []const [:0]const u8, out: *Io.Writer) !u8 {
    var wasm = false;
    var component = false;
    var base: ?[]const u8 = null;
    var output: ?[]const u8 = null;
    var json = false;
    var ext_entries: []const wb.Entry = &.{};
    var discard_buf: [256]u8 = undefined;
    var discard_w: Io.Writer.Discarding = .init(&discard_buf);
    var embeds: std.ArrayList([]const u8) = .empty;
    var scripts: std.ArrayList([]const u8) = .empty;
    var nat: Native = .{};
    var strip: stripbuild.Flags = .{};
    var tcl_given = false;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg: []const u8 = args[i];
        const has_value = i + 1 < args.len;
        if (try strip.parse(a, args, &i)) {
            continue;
        } else if (std.mem.eql(u8, arg, "--wasm")) {
            wasm = true;
        } else if (std.mem.eql(u8, arg, "--component")) {
            component = true;
        } else if (std.mem.eql(u8, arg, "--base") and has_value) {
            i += 1;
            base = args[i];
        } else if (std.mem.eql(u8, arg, "--embed") and has_value) {
            i += 1;
            try embeds.append(a, args[i]);
        } else if (std.mem.eql(u8, arg, "--target") and has_value) {
            i += 1;
            nat.target = args[i];
        } else if (std.mem.eql(u8, arg, "--runtime") and has_value) {
            i += 1;
            nat.runtime = args[i];
        } else if (std.mem.eql(u8, arg, "--allow") and has_value) {
            i += 1;
            nat.allow = args[i];
        } else if (tcl.limitflags.isFlag(arg) and has_value) {
            // A limit flag of threads, for the program (its manifest).
            i += 1;
            var check: tcl.thread.Limits = .{};
            tcl.limitflags.parse(&check, arg, args[i]) catch {
                try out.print("ztcl build: {s} needs {s}: \"{s}\"\n", .{ arg, tcl.limitflags.need(arg), args[i] });
                return 1;
            };
            nat.limits = if (nat.limits.len == 0) try std.fmt.allocPrint(a, "{s} {s}", .{ arg, args[i] }) else try std.fmt.allocPrint(a, "{s} {s} {s}", .{ nat.limits, arg, args[i] });
        } else if (std.mem.eql(u8, arg, "--tensor-threads") and has_value) {
            i += 1;
            nat.tensor_threads = runcmd.tensorThreads(args[i]) orelse {
                try out.print("ztcl build: --tensor-threads needs a number of 1 or more: \"{s}\"\n", .{args[i]});
                return 1;
            };
        } else if (std.mem.eql(u8, arg, "--root") and has_value) {
            i += 1;
            nat.root = args[i];
        } else if (std.mem.eql(u8, arg, "--read-only") and has_value) {
            i += 1;
            nat.read_only = args[i];
        } else if (std.mem.eql(u8, arg, "--no-jit")) {
            nat.jit = false;
        } else if (std.mem.eql(u8, arg, "--aot")) {
            nat.aot = true;
        } else if (std.mem.eql(u8, arg, "--aot-layout") and has_value) {
            i += 1;
            nat.aot_layout = args[i];
        } else if (std.mem.eql(u8, arg, "--tcl") and has_value) {
            i += 1;
            tcl_given = true;
            nat.tcl = tcl.interp.TclVersion.parse(args[i]) orelse {
                try out.writeAll("ztcl build: --tcl needs 8.6, 9.0, or 9.1\n");
                return 2;
            };
        } else if (std.mem.eql(u8, arg, "-json") or std.mem.eql(u8, arg, "--json")) {
            json = true;
        } else if (std.mem.eql(u8, arg, "--compress")) {
            nat.compress = true;
        } else if (std.mem.eql(u8, arg, "--yes")) {
            nat.yes = true;
        } else if (std.mem.eql(u8, arg, "-o") and has_value) {
            i += 1;
            output = args[i];
        } else if (arg.len > 0 and arg[0] == '-') {
            try out.writeAll(usage);
            return 2;
        } else try scripts.append(a, arg);
    }
    // The project of this folder, with no script and no -o.
    if (output == null and scripts.items.len == 0 and !wasm and !component and !strip.on) {
        const cwd0 = Io.Dir.cwd();
        if (cwd0.access(io, runcmd.file_name, .{})) |_| {
            const proj = try runcmd.readProject(io, a, cwd0, "ztcl build", out) orelse return 1;
            // A firmware project: the script of its board, compiled to
            // build/NAME.hex (`ztcl avr build`).
            if (proj.kind == .firmware) {
                const name = proj.board.?;
                // A 6502 board: build/NAME.prg (`ztcl c64 build`).
                if (tcl.m6502.board.find(name)) |b6| {
                    cwd0.createDirPath(io, "build") catch |e| {
                        try out.print("ztcl build: build: {s}\n", .{@errorName(e)});
                        return 1;
                    };
                    const dest = try std.fmt.allocPrint(a, "build/{s}.prg", .{proj.name.?});
                    return @import("c64.zig").buildPrg(io, a, b6, proj.main.?, dest, out);
                }
                const board = tcl.avr.board.find(name) orelse {
                    try out.print("ztcl build: no board \"{s}\" in ztcl.project: see ztcl avr boards\n", .{name});
                    return 2;
                };
                cwd0.createDirPath(io, "build") catch |e| {
                    try out.print("ztcl build: build: {s}\n", .{@errorName(e)});
                    return 1;
                };
                const dest = try std.fmt.allocPrint(a, "build/{s}.hex", .{proj.name.?});
                return @import("avr.zig").buildHex(io, a, board, proj.main.?, dest, false, out);
            }
            if (proj.kind == .library) {
                try out.writeAll("ztcl build: a library has no main to build: build a program that uses it\n");
                return 2;
            }
            const main = proj.main orelse {
                try out.writeAll("ztcl build: ztcl.project has no key main\n");
                return 2;
            };
            if (proj.requires.len > 0) {
                try out.writeAll("ztcl build: ztcl build does not yet apply the key requires\n");
                return 2;
            }
            // The network policy, the limits of the threads, and the
            // settings of exec go into the program (ztcl#1370). A limit
            // flag of the command line comes after the limits of the
            // project, so it wins.
            const set = switch (try runcmd.settingsOf(a, "ztcl build", proj)) {
                .ok => |v| v,
                .err => |m| {
                    try out.print("ztcl build: {s}\n", .{m});
                    return 2;
                },
            };
            nat.net = set.net;
            nat.exec_timeout = set.exec_timeout;
            nat.exec_env = set.exec_env;
            if (nat.tensor_threads == 0) nat.tensor_threads = set.tensor_threads;
            if (set.limits.len > 0) nat.limits = if (nat.limits.len == 0) set.limits else try std.fmt.allocPrint(a, "{s} {s}", .{ set.limits, nat.limits });
            // The commands in Rust and Go of the project (ztcl#2379):
            // their modules and the script that loads them come first.
            const exts = try tcl.extensions.plan(io, a, cwd0, proj);
            if (exts.len > 0) {
                const ext_target = nat.target orelse bn.hostTarget();
                const opts: tcl.extensions.Opts = .{ .target = ext_target, .runtime_lib = try runtimeLib(io, a, env, ext_target) };
                const built = try tcl.extensions.buildWith(io, a, cwd0, exts, env, opts, if (json) &discard_w.writer else out);
                try tcl.extensions.report(a, built.diags, json, out);
                if (built.failed) return 1;
                ext_entries = built.entries;
                // The mode native: the program that cargo linked is the runtime.
                if (built.runtime) |r| nat.runtime = r;
            }
            try scripts.append(a, main);
            for ([_][]const []const u8{ proj.files, proj.data }) |list| for (list) |path| try embeds.append(a, path);
            if (nat.allow.len == 0) nat.allow = try project.joinCapabilities(a, proj.allow);
            if (nat.read_only.len == 0 and nat.write.len == 0 and (proj.read_only.len > 0 or proj.write.len > 0)) {
                // A relative folder is below the folder of the project
                // at the time of the build.
                const pdir = try cwd0.realPathFileAlloc(io, ".", a);
                nat.read_only = try std.mem.join(a, ",", try project.resolveFolders(a, pdir, proj.read_only));
                nat.write = try std.mem.join(a, ",", try project.resolveFolders(a, pdir, proj.write));
            }
            if (!tcl_given) if (proj.tcl) |v| {
                nat.tcl = v;
            };
            const target = nat.target orelse bn.hostTarget();
            const exe = if (std.mem.indexOf(u8, target, "windows") != null) ".exe" else "";
            cwd0.createDirPath(io, "build") catch |e| {
                try out.print("ztcl build: build: {s}\n", .{@errorName(e)});
                return 1;
            };
            output = try std.fmt.allocPrint(a, "build/{s}{s}", .{ proj.name orelse "main", exe });
        } else |_| {}
    }
    if (output == null or scripts.items.len == 0) {
        try out.writeAll(usage);
        return 2;
    }

    const cwd = Io.Dir.cwd();
    const base_path = base orelse env.get("ZTCL_WASM") orelse blk: {
        const dir = try std.process.executableDirPathAlloc(io, a);
        break :blk try std.fs.path.join(a, &.{ dir, "..", "lib", "ztcl.wasm" });
    };
    if (strip.on and component) {
        try out.writeAll("ztcl build: --strip does not work with --component yet\n");
        return 2;
    }
    if (!strip.on and (strip.check or strip.profile or strip.keep.items.len > 0 or strip.drop.items.len > 0 or strip.trust)) {
        try out.writeAll("ztcl build: --keep, --drop-module, --trust-scan, --check, and --profile need --strip\n");
        return 2;
    }
    if (strip.on and (strip.check or strip.profile) and (wasm or (nat.target != null and !std.mem.eql(u8, nat.target.?, bn.hostTarget())))) {
        try out.writeAll("ztcl build: --check and --profile run the program, so they need the target of this computer\n");
        return 2;
    }
    var base_path_s = base_path;
    const base_bytes = if (!wasm or strip.on) "" else cwd.readFileAlloc(io, base_path, a, .limited(64 << 20)) catch |e| {
        try out.print("ztcl build: {s}: {s}. Pass --base with the path of ztcl.wasm.\n", .{ base_path, @errorName(e) });
        return 1;
    };

    var entries: std.ArrayList(wb.Entry) = .empty;
    try entries.appendSlice(a, ext_entries);
    for (scripts.items) |path| {
        const data = cwd.readFileAlloc(io, path, a, .limited(64 << 20)) catch |e| {
            try runcmd.pathError(out, "ztcl build", path, e);
            return 1;
        };
        const name = try clean(a, path) orelse std.fs.path.basename(path);
        try entries.append(a, .{ .kind = .script, .name = name, .data = data });
    }
    for (embeds.items) |path| {
        const name = try clean(a, path) orelse {
            try out.print("ztcl build: {s}: use a relative path with no \"..\"\n", .{try tcl.scriptallow.cleaned(a, path)});
            return 1;
        };
        var dir = cwd.openDir(io, path, .{ .iterate = true }) catch |e| switch (e) {
            error.NotDir => {
                const data = cwd.readFileAlloc(io, path, a, .limited(64 << 20)) catch |e2| {
                    try runcmd.pathError(out, "ztcl build", path, e2);
                    return 1;
                };
                try entries.append(a, .{ .kind = .file, .name = name, .data = data });
                continue;
            },
            else => {
                try runcmd.pathError(out, "ztcl build", path, e);
                return 1;
            },
        };
        defer dir.close(io);
        var files: std.ArrayList([]const u8) = .empty;
        var walk = try dir.walk(a);
        defer walk.deinit();
        while (try walk.next(io)) |e| {
            if (e.kind != .file) continue;
            try files.append(a, try a.dupe(u8, e.path));
        }
        // The walk has no fixed order. A sort gives the same bytes on each build.
        std.mem.sort([]const u8, files.items, {}, lessThan);
        for (files.items) |rel| {
            const data = try dir.readFileAlloc(io, rel, a, .limited(64 << 20));
            const full = if (name.len == 0) rel else try std.fmt.allocPrint(a, "{s}/{s}", .{ name, rel });
            // `clean` takes no name with a colon. Windows has no such
            // file name, and Linux and macOS have.
            const entry_name = try clean(a, full) orelse {
                try out.print("ztcl build: {s}: the name of a file of a program has no \":\"\n", .{try tcl.scriptallow.cleaned(a, full)});
                return 1;
            };
            try entries.append(a, .{ .kind = .file, .name = entry_name, .data = data });
        }
    }

    if (component) return componentApp(io, a, env, base, nat, entries.items, output.?, out);
    var base_final = base_bytes;
    if (strip.on) {
        const target = nat.target orelse bn.hostTarget();
        const full = if (wasm) base_path else (try runtimePath(io, a, env, nat, target)) orelse "";
        const ctx: TestCtx = .{ .io = io, .a = a, .env = env, .nat = nat, .out = out };
        const r = try stripbuild.run(stripbuild.ztcl_tool, io, a, env, &strip, .{ .target = target, .wasm = wasm, .allow = nat.allow, .jit = nat.jit, .full_runtime = full }, entries.items, ctx, TestCtx.build, out) orelse return 1;
        if (!wasm) {
            nat.runtime = r.runtime;
            return native(io, a, env, nat, entries.items, output.?, out);
        }
        base_path_s = r.runtime;
        base_final = cwd.readFileAlloc(io, r.runtime, a, .limited(64 << 20)) catch |e| {
            try out.print("ztcl build: {s}: {s}\n", .{ r.runtime, @errorName(e) });
            return 1;
        };
    }
    if (!wasm) return native(io, a, env, nat, entries.items, output.?, out);
    if (nat.tcl != tcl.interp.TclVersion.host_default) try entries.append(a, .{ .kind = .setting, .name = "tcl", .data = nat.tcl.version() });
    const payload = try wb.encode(a, entries.items);
    const module = wb.patch(a, base_final, payload) catch |e| {
        try out.print("ztcl build: {s}: {s}\n", .{ base_path_s, switch (e) {
            error.NotWasm, error.BadModule => "not a ztcl.wasm module",
            error.NoSlot => "no bundle slot: use the ztcl.wasm of `zig build wasm`",
            error.AlreadyBundle => "the module is a bundle already",
            error.TooLarge => "the bundle is too large",
            error.OutOfMemory => "out of memory",
        } });
        return 1;
    };
    cwd.writeFile(io, .{ .sub_path = output.?, .data = module }) catch |e| {
        try out.print("ztcl build: {s}: {s}\n", .{ output.?, @errorName(e) });
        return 1;
    };
    try out.print("{s}: {d} bytes ({s}: {d} bytes, bundle: {d} bytes)\n", .{ output.?, module.len, std.fs.path.basename(base_path_s), base_final.len, payload.len });
    return 0;
}

/// `versionCmd` on the standard output. Gives the exit code.
pub fn versionStart(io: Io, arena: std.mem.Allocator, words: []const [:0]const u8) !u8 {
    var buf: [4096]u8 = undefined;
    var out: Io.File.Writer = .initStreaming(tcl.sys.stdFile(.stdout()), io, &buf);
    defer out.interface.flush() catch {};
    return versionCmd(io, arena, words, &out.interface);
}

/// `ztcl version -m FILE`: writes the manifest of the program FILE to
/// `out` (`buildnative.describeProgram`), or the reason that the file
/// has none. `words` are the words after `version`. Gives the exit
/// status: 64 for other words, with the usage. `a` is an arena.
pub fn versionCmd(io: Io, a: std.mem.Allocator, words: []const [:0]const u8, out: *Io.Writer) !u8 {
    if (words.len != 2 or !std.mem.eql(u8, words[0], "-m")) {
        try out.writeAll("usage: ztcl version ?-m FILE?\n");
        return 64;
    }
    const path: []const u8 = words[1];
    // At most 4 GiB, or the largest size of a 32-bit target.
    const bin = Io.Dir.cwd().readFileAlloc(io, path, a, .limited(std.math.cast(usize, 4 << 30) orelse std.math.maxInt(usize))) catch |e| {
        try out.print("{s}: cannot read the file: {s}\n", .{ path, @errorName(e) });
        return 1;
    };
    const text = tcl.buildnative.describeProgram(a, bin) catch |e| {
        const why = switch (e) {
            error.NotProgram => "the file is not a program of ztcl build",
            error.BadPayload => "the payload of the program has no manifest that ztcl reads",
            error.OutOfMemory => "out of memory",
        };
        try out.print("{s}: {s}\n", .{ path, why });
        return 1;
    };
    try out.print("{s}: a program of ztcl build\n{s}", .{ path, text });
    return 0;
}

fn lessThan(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

/// The name of a path in the bundle: separators are `/`, and `.` and
/// empty parts go away. Gives null for an absolute path or a path with
/// `..`.
fn clean(a: std.mem.Allocator, path: []const u8) !?[]const u8 {
    var parts: std.ArrayList([]const u8) = .empty;
    var iter = std.mem.tokenizeAny(u8, path, "/\\");
    if (path.len > 0 and (path[0] == '/' or path[0] == '\\')) return null;
    while (iter.next()) |w| {
        if (std.mem.eql(u8, w, ".")) continue;
        if (std.mem.eql(u8, w, "..") or std.mem.indexOfScalar(u8, w, ':') != null) return null;
        try parts.append(a, w);
    }
    return try std.mem.join(a, "/", parts.items);
}

const bn = tcl.buildnative;
const stripbuild = tcl.stripbuild;

/// The runtime of `target`: `--runtime`, then ZTCL_RUNTIME_DIR, then
/// `../lib/ztcl/runtime/` next to the program, then for the host target
/// the program itself, then the cache of the user (`ztcl runtime`), with a
/// download when the user consents. Null for an unknown target.
fn runtimePath(io: Io, a: std.mem.Allocator, env: anytype, nat: Native, target: []const u8) !?[]const u8 {
    if (nat.runtime) |r| return r;
    var file: ?[]const u8 = null;
    for (bn.targets) |t| if (std.mem.eql(u8, t.name, target)) {
        file = t.file;
    };
    if (file == null) return null;
    const exe_dir = try std.process.executableDirPathAlloc(io, a);
    if (env.get("ZTCL_RUNTIME_DIR")) |d| return try std.fs.path.join(a, &.{ d, target, file.? });
    const shipped = try std.fs.path.join(a, &.{ exe_dir, "..", "lib", "ztcl", "runtime", target, file.? });
    if (Io.Dir.cwd().access(io, shipped, .{})) |_| return shipped else |_| {}
    if (std.mem.eql(u8, target, bn.hostTarget())) return try std.process.executablePathAlloc(io, a);
    // The cache of `ztcl runtime install` (ztcl#2066), and with the
    // consent of the user a download into it.
    const R = tcl.runtimes.R;
    if (R.find(target)) |t| {
        const cached = try R.cachedPath(a, env, t);
        if (R.exists(io, cached)) return cached;
        var err_buf: [512]u8 = undefined;
        var err_w: Io.File.Writer = .initStreaming(tcl.sys.stdFile(.stderr()), io, &err_buf);
        defer err_w.interface.flush() catch {};
        if (R.obtain(io, a, env, target, R.consentOf(env, nat.yes), &err_w.interface)) |p| return p;
    }
    return shipped;
}

/// The file `libztcl-runtime.a` of `target`, for the extensions of the
/// mode native (ztcl#2379): ZTCL_RUNTIME_LIB, then
/// `../lib/ztcl/runtime/TARGET/` next to the program. Null if none.
fn runtimeLib(io: Io, a: std.mem.Allocator, env: anytype, target: []const u8) !?[]const u8 {
    if (env.get("ZTCL_RUNTIME_LIB")) |p| return p;
    const exe_dir = std.process.executableDirPathAlloc(io, a) catch return null;
    const shipped = try std.fs.path.join(a, &.{ exe_dir, "..", "lib", "ztcl", "runtime", target, "libztcl-runtime.a" });
    Io.Dir.cwd().access(io, shipped, .{}) catch return null;
    return shipped;
}

/// The binaries of `--check` and `--profile`.
const TestCtx = struct {
    io: Io,
    a: std.mem.Allocator,
    env: *const std.process.Environ.Map,
    nat: Native,
    out: *Io.Writer,

    fn build(c: TestCtx, runtime: ?[]const u8, entries: []const wb.Entry, path: []const u8) anyerror!bool {
        var nat = c.nat;
        nat.runtime = runtime;
        var discard: Io.Writer.Allocating = .init(c.a);
        const code = try native(c.io, c.a, c.env, nat, entries, path, &discard.writer);
        if (code != 0) try c.out.writeAll(discard.written());
        return code == 0;
    }
};

const Native = struct {
    target: ?[]const u8 = null,
    runtime: ?[]const u8 = null,
    allow: []const u8 = "",
    root: ?[]const u8 = null,
    read_only: []const u8 = "",
    write: []const u8 = "",
    jit: bool = true,
    compress: bool = false,
    /// `--yes`: download a missing runtime with no question (ztcl#2066).
    yes: bool = false,
    /// `--aot`, and the file of `--aot-layout`.
    aot: bool = false,
    aot_layout: ?[]const u8 = null,
    /// The Tcl release of the program.
    tcl: tcl.interp.TclVersion = tcl.interp.TclVersion.host_default,
    /// The limit flags of threads of the program, with their values.
    limits: []const u8 = "",
    /// `--tensor-threads N` or the key `tensor-threads` of `limits`.
    tensor_threads: u32 = 0,
    /// The keys `net`, `exec_timeout`, and `exec_env` of a project.
    net: []const u8 = "",
    exec_timeout: u32 = 0,
    exec_env: ?[]const []const u8 = null,
};

/// The zip archive of the entries and the manifest. Gives null after a
/// message.
fn appPayload(a: std.mem.Allocator, nat: Native, entries: []const wb.Entry, out: *Io.Writer) !?[]u8 {
    var zips: std.ArrayList(tcl.zipwrite.Entry) = .empty;
    var names: std.ArrayList([]const u8) = .empty;
    for (entries) |e| {
        for (zips.items) |z| if (std.mem.eql(u8, z.name, e.name)) {
            try out.print("ztcl build: {s} is in the input twice\n", .{e.name});
            return null;
        };
        // A second file with the name of the manifest gives a program
        // that cannot start.
        if (std.mem.eql(u8, e.name, bn.manifest_name)) {
            try out.writeAll("ztcl build: " ++ bn.taken_name ++ "\n");
            return null;
        }
        try zips.append(a, .{ .name = e.name, .data = e.data });
        if (e.kind == .script) try names.append(a, e.name);
    }
    const manifest: bn.Manifest = .{ .scripts = names.items, .allow = nat.allow, .root = nat.root, .read_only = nat.read_only, .writable = nat.write, .jit = nat.jit and !nat.aot, .tcl = nat.tcl, .limits = nat.limits, .tensor_threads = nat.tensor_threads, .net = nat.net, .exec_timeout = nat.exec_timeout, .exec_env = nat.exec_env };
    try zips.append(a, .{ .name = bn.manifest_name, .data = manifest.write(a) catch |e| switch (e) {
        error.BadName => {
            try out.writeAll("ztcl build: the name of a script, a folder, or a setting of the program has a line end or a NUL\n");
            return null;
        },
        error.OutOfMemory => return error.OutOfMemory,
    } });
    const payload = tcl.zipwrite.write(a, zips.items, nat.compress) catch |e| {
        try out.print("ztcl build: the payload: {s}\n", .{@errorName(e)});
        return null;
    };
    // The program reads the payload with `zipread.zig`. A payload that
    // the reader does not take gives a program that cannot start, so the
    // build stops here.
    _ = tcl.zipread.Archive.parse(a, payload) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            try out.print("ztcl build: the payload: {s}: the program cannot read it\n", .{@errorName(e)});
            return null;
        },
    };
    return payload;
}

/// Writes the command component of WASI 0.3.2 with the app payload.
fn componentApp(io: Io, a: std.mem.Allocator, env: anytype, base: ?[]const u8, nat: Native, entries: []const wb.Entry, output: []const u8, out: *Io.Writer) !u8 {
    if (nat.allow.len > 0 and tcl.interp.Capability.parse(nat.allow) == null) {
        try tcl.scriptallow.unknown(out, "ztcl build: ", nat.allow);
        return 2;
    }
    const cwd = Io.Dir.cwd();
    const base_path = base orelse env.get("ZTCL_COMPONENT") orelse blk: {
        const dir = try std.process.executableDirPathAlloc(io, a);
        break :blk try std.fs.path.join(a, &.{ dir, "..", "lib", "ztcl.component.wasm" });
    };
    const base_bytes = cwd.readFileAlloc(io, base_path, a, .limited(max_runtime)) catch |e| {
        try out.print("ztcl build: {s}: {s}. Pass --base with the path of ztcl.component.wasm.\n", .{ base_path, @errorName(e) });
        return 1;
    };
    const payload = try appPayload(a, nat, entries, out) orelse return 1;
    const bin = wb.patchComponent(a, base_bytes, payload) catch |e| {
        try out.print("ztcl build: {s}: {s}\n", .{ base_path, switch (e) {
            error.NotWasm, error.BadModule => "not a component of `zig build wasi-component`",
            error.NoSlot => "no bundle slot: use the ztcl.component.wasm of this version of ztcl",
            error.AlreadyBundle => "the component is a bundle already",
            error.TooLarge => "the bundle is too large",
            error.OutOfMemory => "out of memory",
        } });
        return 1;
    };
    cwd.writeFile(io, .{ .sub_path = output, .data = bin }) catch |e| {
        try out.print("ztcl build: {s}: {s}\n", .{ output, @errorName(e) });
        return 1;
    };
    try out.print("{s}: {d} bytes ({s}: {d} bytes, payload: {d} bytes)\n", .{ output, bin.len, std.fs.path.basename(base_path), base_bytes.len, payload.len });
    return 0;
}

/// The largest runtime that `ztcl build` reads: a Debug runtime with
/// debug info and the modules is past 256 MiB (the AOT build of the
/// full CI, ztcl Q345).
const max_runtime = 1 << 30;

fn native(io: Io, a: std.mem.Allocator, env: anytype, nat: Native, entries: []const wb.Entry, output: []const u8, out: *Io.Writer) !u8 {
    const target = nat.target orelse bn.hostTarget();
    var file: ?[]const u8 = null;
    for (bn.targets) |t| if (std.mem.eql(u8, t.name, target)) {
        file = t.file;
    };
    if (file == null) {
        try out.print("ztcl build: unknown target \"{s}\". The targets are:", .{target});
        for (bn.targets) |t| try out.print(" {s}", .{t.name});
        try out.writeAll("\n");
        return 2;
    }
    if (nat.allow.len > 0 and tcl.interp.Capability.parse(nat.allow) == null) {
        try tcl.scriptallow.unknown(out, "ztcl build: ", nat.allow);
        return 2;
    }
    const cwd = Io.Dir.cwd();
    const rt_path = (try runtimePath(io, a, env, nat, target)).?;
    const runtime = cwd.readFileAlloc(io, rt_path, a, .limited(max_runtime)) catch |e| {
        try out.print("ztcl build: the runtime of {s}: {s}: {s}. Make it with `zig build runtimes`, or pass --runtime.\n", .{ target, rt_path, @errorName(e) });
        return 1;
    };
    var all = entries;
    var aot_line: []const u8 = "";
    if (nat.aot) {
        // A build of ztcl for WebAssembly has no compiler of AOT code: its
        // compiler needs the page allocator and the code generators of a
        // native host.
        if (comptime !has_aot) {
            try out.writeAll("ztcl build: --aot needs a ztcl for Linux, macOS, or Windows: this build is for WebAssembly\n");
            return 1;
        }
        const r = try aotCode(io, a, nat, target, rt_path, runtime, entries, out) orelse return 1;
        all = r.entries;
        aot_line = r.line;
    }
    const payload = try appPayload(a, nat, all, out) orelse return 1;
    // The Mach-O signature of an app has the entitlement of the JIT, which
    // a signature with the hardened runtime needs for MAP_JIT, and with
    // `vm` the entitlement of Virtualization.framework. ELF and PE files
    // have no entitlements.
    const vm_bit = @backingInt(tcl.interp.Capability.vm);
    const wants_vm = nat.allow.len > 0 and (tcl.interp.Capability.parse(nat.allow) orelse 0) & vm_bit != 0;
    const ents: []const []const u8 = if (wants_vm)
        &.{ "com.apple.security.cs.allow-jit", "com.apple.security.virtualization" }
    else
        &.{"com.apple.security.cs.allow-jit"};
    const bin = bn.bundle(a, runtime, payload, std.fs.path.basename(output), ents) catch |e| {
        try out.print("ztcl build: {s}: {s}\n", .{ rt_path, switch (e) {
            error.UnknownFormat => "not an ELF, PE, or Mach-O file",
            error.NoSlot => "no app slot: use a runtime of this version of ztcl",
            error.TwoSlots => "two app slots",
            error.AlreadyBundle => "the runtime is a bundle already",
            error.BadMachO => "a Mach-O file with a form that ztcl build does not read",
            error.NoRoom => "no space for a code signature after the load commands: use a runtime of `zig build runtimes`",
            error.OutOfMemory => "out of memory",
        } });
        return 1;
    };
    cwd.writeFile(io, .{ .sub_path = output, .data = bin, .flags = .{ .permissions = .executable_file } }) catch |e| {
        try out.print("ztcl build: {s}: {s}\n", .{ output, @errorName(e) });
        return 1;
    };
    try out.print("{s}: {d} bytes ({s} runtime: {d} bytes, payload: {d} bytes)\n{s}", .{ output, bin.len, target, runtime.len, payload.len, aot_line });
    return 0;
}

/// `--aot`: writes the code of the procs into the region of `runtime`,
/// and gives the entries with the table and the line of the counts.
/// Gives null after a message.
fn aotCode(io: Io, a: std.mem.Allocator, nat: Native, target: []const u8, rt_path: []const u8, runtime: []u8, entries: []const wb.Entry, out: *Io.Writer) !?struct { entries: []const wb.Entry, line: []const u8 } {
    if (!std.mem.eql(u8, target, bn.hostTarget())) {
        try out.print("ztcl build: --aot needs the target of this computer ({s})\n", .{bn.hostTarget()});
        return null;
    }
    const lay = tcl.jit.parts.layout;
    const hex = if (nat.aot_layout) |path| Io.Dir.cwd().readFileAlloc(io, path, a, .limited(4096)) catch |e| {
        try out.print("ztcl build: {s}: {s}\n", .{ path, @errorName(e) });
        return null;
    } else blk: {
        const abs = try std.fs.path.resolveAlloc(a, &.{rt_path});
        const r = std.process.run(a, io, .{ .argv = &.{ abs, "--jit-layout" } }) catch |e| {
            try out.print("ztcl build: {s} --jit-layout: {s}\n", .{ rt_path, @errorName(e) });
            return null;
        };
        break :blk r.stdout;
    };
    const text = std.mem.trim(u8, hex, " \t\r\n");
    var record: [lay.record_len]u8 = undefined;
    const ok = text.len == 2 * record.len and (std.fmt.hexToBytes(&record, text) catch null) != null and lay.decode(&record) != null;
    if (!ok) {
        try out.print("ztcl build: {s}: no layout record of the JIT: use a runtime of this version of ztcl with the JIT\n", .{nat.aot_layout orelse rt_path});
        return null;
    }
    var scripts: std.ArrayList(tcl.buildaot.Script) = .empty;
    // The scripts, and each embedded file with the extension .tcl, which
    // a script can `source`.
    for (entries) |e| if (e.kind == .script or std.mem.endsWith(u8, e.name, ".tcl")) try scripts.append(a, .{ .name = e.name, .text = e.data });
    const r = tcl.buildaot.compile(a, std.heap.smp_allocator, runtime, &record, nat.tcl, scripts.items) catch |e| {
        try out.print("ztcl build: {s}: {s}\n", .{ rt_path, switch (e) {
            error.NoRegion => "no code region: use a runtime of `zig build -Daot-region`",
            error.TwoRegions => "two code regions",
            error.BadLayout => "a layout record of another version",
            error.OutOfMemory => "out of memory",
        } });
        return null;
    };
    const table = r.table orelse {
        try out.print("ztcl build: the program needs {d} bytes of code and the runtime has {d}\n", .{ r.code_len, r.region_len });
        return null;
    };
    var list: std.ArrayList(wb.Entry) = .empty;
    try list.appendSlice(a, entries);
    try list.append(a, .{ .kind = .file, .name = tcl.jit.parts.aot.table_name, .data = table });
    const line = try std.fmt.allocPrint(a, "aot: {d} of {d} procs, {d} of {d} bytes of the code region\n", .{ r.funcs, r.procs, r.code_len, r.region_len });
    return .{ .entries = list.items, .line = line };
}
