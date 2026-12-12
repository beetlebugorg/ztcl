//! `ztcl runtime`: the runtimes of `ztcl build --target` and the SDKs of
//! `ztcl sdk` in the cache of the user (`release.zig`, `runtimes.zig`),
//! the same commands as `ztk runtime`.
//!
//!   ztcl runtime list                 each target, and where its runtime is
//!   ztcl runtime install TARGET...    download, check, and install runtimes
//!   ztcl runtime update               the runtimes of this version for each
//!                                     target with a runtime of another version
//!                                     in the cache, and no other version
//!   ztcl runtime remove TARGET...     remove runtimes from the cache
//!   ztcl runtime prune                remove the runtimes of the other
//!                                     versions of ztcl from the cache
//!   ztcl runtime path TARGET          the file of the runtime of TARGET
//!
//! `all` names each target for `install` and `remove`. Only `install` and
//! `update` reach the network, and each one is a command of the user, so
//! they ask no question. They accept `--yes` before or after the targets,
//! as `ztcl build` does, so one command line serves both; it has no
//! effect for them. Another word with `-` first is an error.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const bn = @import("buildnative.zig");
const runtimes = @import("runtimes.zig").R;
const release = @import("release.zig");
const Io = std.Io;

pub const usage =
    \\usage: ztcl runtime list
    \\       ztcl runtime install [--yes] TARGET...|all
    \\       ztcl runtime update [--yes]
    \\       ztcl runtime remove TARGET...|all
    \\       ztcl runtime prune
    \\       ztcl runtime path TARGET
    \\
    \\The runtime of a target is the program of ztcl that `ztcl build --target`
    \\puts the scripts in. `install` downloads it from the release of this
    \\version of ztcl on GitHub, checks the signature of the release and the
    \\SHA-256 of the file, and keeps it in the cache of the user. `install` and
    \\`update` ask no question, so --yes has no effect for them: they accept it
    \\for scripts that give it to each command of ztcl. An upgrade of ztcl keeps
    \\the runtimes of the old version: `list` shows them as outdated, `update`
    \\gets the runtimes of this version in their place, and `prune` removes them.
    \\
    \\Targets: x86_64-linux aarch64-linux x86_64-macos aarch64-macos
    \\         x86_64-windows aarch64-windows, and the SDKs of `ztcl sdk`:
    \\         sdk-x86_64-linux sdk-aarch64-linux sdk-x86_64-macos
    \\         sdk-aarch64-macos sdk-x86_64-windows, and the runtimes of the
    \\         commands in Rust of the mode native (libztcl-runtime.a):
    \\         native-x86_64-linux native-aarch64-linux native-x86_64-macos
    \\         native-aarch64-macos
    \\
    \\Environment:
    \\  ZTCL_RUNTIME_DOWNLOAD=1  download a missing runtime in `ztcl build` with no
    \\                           question, as --yes does
    \\  ZTCL_RUNTIME_URL=URL     the folder of the release, in place of GitHub
    \\
    \\More: https://beetlebug.org/ztcl/sdks/
    \\
;

pub fn run(io: Io, a: std.mem.Allocator, env: *const std.process.Environ.Map, args: []const [:0]const u8, out: *Io.Writer, err: *Io.Writer) !u8 {
    if (args.len == 0) {
        try err.writeAll(usage);
        return 2;
    }
    const sub = args[0];
    const rest = (try wordsOf(a, args[1..], err)) orelse {
        try err.writeAll(usage);
        return 2;
    };
    if (std.mem.eql(u8, sub, "list") and rest.len == 0) return list(io, a, env, out);
    if (std.mem.eql(u8, sub, "install") and rest.len > 0) return install(io, a, env, rest, out, err);
    if (std.mem.eql(u8, sub, "update") and rest.len == 0) return update(io, a, env, out, err);
    if (std.mem.eql(u8, sub, "remove") and rest.len > 0) return remove(io, a, env, rest, out, err);
    if (std.mem.eql(u8, sub, "prune") and rest.len == 0) return prune(io, a, env, out, err);
    if (std.mem.eql(u8, sub, "path") and rest.len == 1) return path(io, a, env, rest[0], out, err);
    try err.print("ztcl runtime: bad command \"{s}\"\n", .{sub});
    try err.writeAll(usage);
    return 2;
}

/// The words after the subcommand with each `--yes` taken out, or null
/// after a message for another flag.
fn wordsOf(a: std.mem.Allocator, args: []const [:0]const u8, err: *Io.Writer) !?[]const [:0]const u8 {
    var out: std.ArrayList([:0]const u8) = .empty;
    for (args) |w| {
        if (std.mem.eql(u8, w, "--yes")) continue;
        if (w.len > 1 and w[0] == '-') {
            try err.print("ztcl runtime: unknown option \"{s}\"\n", .{w});
            return null;
        }
        try out.append(a, w);
    }
    return out.items;
}

test "runtimecmd: --yes before or after the targets" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var buf: [256]u8 = undefined;
    var w: Io.Writer = .fixed(&buf);
    const words = (try wordsOf(a, &.{ "x86_64-windows", "--yes", "aarch64-windows" }, &w)).?;
    try std.testing.expectEqual(@as(usize, 2), words.len);
    try std.testing.expectEqualStrings("aarch64-windows", words[1]);
    try std.testing.expectEqual(@as(usize, 0), (try wordsOf(a, &.{"--yes"}, &w)).?.len);
    try std.testing.expect((try wordsOf(a, &.{ "x86_64-windows", "-y" }, &w)) == null);
    try std.testing.expectEqualStrings("ztcl runtime: unknown option \"-y\"\n", w.buffered());
}

/// Where the runtime of `t` is: next to this program, this program, the
/// cache, or nowhere.
const Where = enum { shipped, this_program, cache, missing };

fn whereOf(io: Io, a: std.mem.Allocator, env: *const std.process.Environ.Map, t: release.Target) !struct { Where, []const u8 } {
    const shipped = try std.fs.path.join(a, &.{ try std.process.executableDirPathAlloc(io, a), "..", "lib", "ztcl", "runtime", t.name, t.file });
    if (runtimes.exists(io, shipped)) return .{ .shipped, shipped };
    if (std.mem.eql(u8, t.name, bn.hostTarget())) return .{ .this_program, try std.process.executablePathAlloc(io, a) };
    const cached = try runtimes.cachedPath(a, env, t);
    if (runtimes.exists(io, cached)) return .{ .cache, cached };
    return .{ .missing, cached };
}

fn list(io: Io, a: std.mem.Allocator, env: *const std.process.Environ.Map, out: *Io.Writer) !u8 {
    try out.print("The runtimes of ztcl {s}:\n", .{runtimes.version});
    var others: usize = 0;
    for (runtimes.targets) |t| {
        const w, const p = try whereOf(io, a, env, t);
        // A runtime of another version of ztcl, which an upgrade keeps.
        const other = if (w == .missing) try runtimes.otherVersion(io, a, env, t) else null;
        const what = switch (w) {
            .shipped => "next to ztcl",
            .this_program => "this program",
            .cache => "in the cache",
            .missing => if (other) |o| (if (o.older) "outdated" else "newer") else "missing",
        };
        try out.print("  {s:<24} {s:<14} {s:<13}", .{ t.name, t.kind, what });
        if (other) |o| {
            others += 1;
            try out.print(" ztcl {s}: {s}", .{ o.version, o.path });
        } else if (w != .missing) try out.print(" {s}", .{p});
        try out.writeAll("\n");
    }
    if (others > 0) {
        const are = if (others == 1) "runtime is" else "runtimes are";
        try out.print("{d} {s} of another version of ztcl. `ztcl runtime update` gets the runtimes of ztcl {s} in their place, and `ztcl runtime prune` removes the old files.\n", .{ others, are, runtimes.version });
    }
    if (runtimes.publicKey() == null) try out.writeAll("This build of ztcl has no key for the signature of the runtimes, so it downloads none.\n");
    try out.flush();
    return 0;
}

/// The targets of the words: `all`, or names of `runtimes.targets`.
fn targetsOf(words: []const [:0]const u8, err: *Io.Writer, a: std.mem.Allocator) !?[]const release.Target {
    if (words.len == 1 and std.mem.eql(u8, words[0], "all")) return runtimes.targets;
    var out: std.ArrayList(release.Target) = .empty;
    for (words) |w| {
        const t = runtimes.find(w) orelse {
            try err.print("ztcl runtime: no target \"{s}\": `ztcl runtime list` has each one\n", .{w});
            return null;
        };
        try out.append(a, t);
    }
    return out.items;
}

fn install(io: Io, a: std.mem.Allocator, env: *const std.process.Environ.Map, words: []const [:0]const u8, out: *Io.Writer, err: *Io.Writer) !u8 {
    const ts = (try targetsOf(words, err, a)) orelse return 2;
    if (runtimes.publicKey() == null) {
        try err.writeAll("ztcl runtime: this build of ztcl has no key for the signature of the runtimes, so it downloads none: use a release of ztcl, or give a runtime to ztcl build with --runtime\n");
        return 1;
    }
    const m = runtimes.fetchManifest(io, a, env) catch |e| {
        try err.print("ztcl runtime: the manifest of the runtimes of ztcl {s}: {s}\n", .{ runtimes.version, runtimes.describe(e) });
        return 1;
    };
    var failed = false;
    for (ts) |t| {
        const dest = try runtimes.cachedPath(a, env, t);
        const e = m.entry(t.name) orelse {
            try err.print("ztcl runtime: the release of ztcl {s} has no runtime of {s}\n", .{ runtimes.version, t.name });
            failed = true;
            continue;
        };
        try out.print("{s}: downloading {d:.1} MB\n", .{ t.name, @as(f64, @floatFromInt(e.size)) / 1e6 });
        try out.flush();
        runtimes.install(io, a, env, e, dest) catch |x| {
            try err.print("ztcl runtime: {s}: {s}\n", .{ t.name, runtimes.describe(x) });
            failed = true;
            continue;
        };
        try out.print("{s}: installed {s}\n", .{ t.name, dest });
    }
    try out.flush();
    return if (failed) 1 else 0;
}

fn remove(io: Io, a: std.mem.Allocator, env: *const std.process.Environ.Map, words: []const [:0]const u8, out: *Io.Writer, err: *Io.Writer) !u8 {
    const ts = (try targetsOf(words, err, a)) orelse return 2;
    const dir = runtimes.cacheDir(a, env) catch {
        try err.writeAll("ztcl runtime: no folder for the cache of the user\n");
        return 1;
    };
    for (ts) |t| {
        // The note of a runtime of another release (ztcl#1418).
        Io.Dir.cwd().deleteFile(io, try std.fs.path.join(a, &.{ dir, try runtimes.fromName(a, t) })) catch {};
        const sub = try std.fs.path.join(a, &.{ dir, t.name });
        if (!runtimes.exists(io, sub)) continue;
        Io.Dir.cwd().deleteTree(io, sub) catch |e| {
            try err.print("ztcl runtime: {s}: {s}\n", .{ sub, @errorName(e) });
            return 1;
        };
        try out.print("{s}: removed\n", .{t.name});
    }
    try out.flush();
    return 0;
}

/// Installs the runtimes of this version for each target with a runtime of
/// another version in the cache, then removes the other versions.
fn update(io: Io, a: std.mem.Allocator, env: *const std.process.Environ.Map, out: *Io.Writer, err: *Io.Writer) !u8 {
    const base = runtimes.cacheBase(a, env) catch {
        try err.writeAll("ztcl runtime: no folder for the cache of the user\n");
        return 1;
    };
    var olds: std.ArrayList([]const u8) = .empty;
    var want: std.ArrayList([:0]const u8) = .empty;
    if (Io.Dir.cwd().openDir(io, base, .{ .iterate = true })) |d| {
        var dir = d;
        defer dir.close(io);
        var it = dir.iterate();
        while (try it.next(io)) |v| {
            if (v.kind != .directory or std.mem.eql(u8, v.name, runtimes.version)) continue;
            try olds.append(a, try a.dupe(u8, v.name));
            var sub = try dir.openDir(io, v.name, .{ .iterate = true });
            defer sub.close(io);
            var ti = sub.iterate();
            while (try ti.next(io)) |t| {
                if (runtimes.find(t.name) == null) continue;
                for (want.items) |w| {
                    if (std.mem.eql(u8, w, t.name)) break;
                } else try want.append(a, try a.dupeSentinel(u8, t.name, 0));
            }
        }
    } else |_| {}
    if (want.items.len == 0) {
        try out.print("The cache has no runtime of another version of ztcl, so it stays as it is for ztcl {s}.\n", .{runtimes.version});
        try out.flush();
        return 0;
    }
    const code = try install(io, a, env, want.items, out, err);
    if (code != 0) return code;
    for (olds.items) |v| {
        const sub = try std.fs.path.join(a, &.{ base, v });
        Io.Dir.cwd().deleteTree(io, sub) catch {};
        try out.print("removed the runtimes of ztcl {s}\n", .{v});
    }
    try out.flush();
    return 0;
}

/// Removes the folder of each other version of ztcl from the cache.
fn prune(io: Io, a: std.mem.Allocator, env: *const std.process.Environ.Map, out: *Io.Writer, err: *Io.Writer) !u8 {
    const base = runtimes.cacheBase(a, env) catch {
        try err.writeAll("ztcl runtime: no folder for the cache of the user\n");
        return 1;
    };
    var olds: std.ArrayList([]const u8) = .empty;
    if (Io.Dir.cwd().openDir(io, base, .{ .iterate = true })) |d| {
        var dir = d;
        defer dir.close(io);
        var it = dir.iterate();
        while (try it.next(io)) |v| {
            if (v.kind == .directory and !std.mem.eql(u8, v.name, runtimes.version)) try olds.append(a, try a.dupe(u8, v.name));
        }
    } else |_| {}
    if (olds.items.len == 0) try out.print("The cache has no runtime of another version of ztcl.\n", .{});
    for (olds.items) |v| {
        Io.Dir.cwd().deleteTree(io, try std.fs.path.join(a, &.{ base, v })) catch |e| {
            try err.print("ztcl runtime: cannot remove the runtimes of ztcl {s}: {s}\n", .{ v, @errorName(e) });
            return 1;
        };
        try out.print("removed the runtimes of ztcl {s}\n", .{v});
    }
    try out.flush();
    return 0;
}

fn path(io: Io, a: std.mem.Allocator, env: *const std.process.Environ.Map, name: []const u8, out: *Io.Writer, err: *Io.Writer) !u8 {
    const t = runtimes.find(name) orelse {
        try err.print("ztcl runtime: no target \"{s}\": `ztcl runtime list` has each one\n", .{name});
        return 2;
    };
    const w, const p = try whereOf(io, a, env, t);
    if (w == .missing) {
        try err.print("ztcl runtime: no runtime of {s}: `ztcl runtime install {s}`\n", .{ name, name });
        return 1;
    }
    try out.print("{s}\n", .{p});
    try out.flush();
    return 0;
}

test "runtimecmd: list shows the runtimes of another version, and prune removes them" {
    const t = std.testing;
    const io = t.io;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const home = try tmp.dir.realPathFileAlloc(io, ".", a);
    var env: std.process.Environ.Map = .init(a);
    try env.put("HOME", home);
    try env.put("XDG_CACHE_HOME", home);
    // Windows reads the cache of LOCALAPPDATA.
    try env.put("LOCALAPPDATA", home);
    const base = try runtimes.cacheBase(a, &env);
    // The runtimes of an old ztcl and of a newer one, as an upgrade and a
    // downgrade leave them. The runtime of the host is this program, so
    // the test leaves it out.
    var made: usize = 0;
    for ([_][2][]const u8{ .{ "0.0.1", "aarch64-windows" }, .{ "0.0.1", "x86_64-windows" }, .{ "0.0.1", "x86_64-linux" }, .{ "99.0.0", "sdk-aarch64-macos" } }) |v| {
        const t2 = runtimes.find(v[1]).?;
        if (std.mem.eql(u8, t2.name, bn.hostTarget())) continue;
        made += 1;
        const dir = try std.fs.path.join(a, &.{ base, v[0], t2.name });
        try Io.Dir.cwd().createDirPath(io, dir);
        try Io.Dir.cwd().writeFile(io, .{ .sub_path = try std.fs.path.join(a, &.{ dir, t2.file }), .data = "x" });
    }
    var buf: [4096]u8 = undefined;
    var w: Io.Writer = .fixed(&buf);
    _ = try list(io, a, &env, &w);
    const text = w.buffered();
    try t.expect(std.mem.indexOf(u8, text, "outdated      ztcl 0.0.1: ") != null);
    try t.expect(std.mem.indexOf(u8, text, "newer         ztcl 99.0.0: ") != null);
    const want = try std.fmt.allocPrint(a, "{d} runtimes are of another version of ztcl. `ztcl runtime update` gets the runtimes of ztcl ", .{made});
    try t.expect(std.mem.indexOf(u8, text, want) != null);
    var buf2: [512]u8 = undefined;
    var w2: Io.Writer = .fixed(&buf2);
    try t.expectEqual(@as(u8, 0), try prune(io, a, &env, &w2, &w2));
    try t.expect(std.mem.indexOf(u8, w2.buffered(), "removed the runtimes of ztcl 0.0.1\n") != null);
    try t.expect(runtimes.otherVersion(io, a, &env, runtimes.find("aarch64-windows").?) catch null == null);
    try t.expect(runtimes.newer("1.10.0", "1.9.0"));
    try t.expect(!runtimes.newer("1.0.0-beta.2", "1.0.0"));
}
