//! `ztcl::vm program`: a program of a vendor that a guest runs, such as
//! Claude Code for the level vm of `ztk code claude`, downloaded on the
//! host, checked, and kept in the store of the user. ztcl does not ship
//! the program; the guest gets it read-only through a share.
//!
//!   ztcl::vm program fetch NAME ?-version V? ?-arch arm64|x86_64?
//!   ztcl::vm program path NAME ?-version V? ?-arch arm64|x86_64?
//!
//! The steps of `fetch`, each one a condition of the next:
//!
//! 1. The program is in the store (`programs/NAME/VERSION/`): no download.
//! 2. The manifest of the version and its signature, from the pinned URL of
//!    the vendor, at most 64 KiB and 4 KiB.
//! 3. The OpenPGP check of the manifest with the key of the vendor that
//!    ztcl has built in (`pgp.zig`).
//! 4. The entry of the platform (the build of musl), whose version must be
//!    the version of the URL: an old signed manifest at a new path is a
//!    rollback.
//! 5. The program, at most the size of its entry (and of `max_size`),
//!    into a folder of tmp/ of the store.
//! 6. The SHA-256 and the size of the file against the entry, the mode
//!    0o500, and one rename of the folder into `programs/` (vmstore.zig).
//!    No code runs the file before the rename.
//!
//! The version is pinned in this file; `-version` asks for another one.
//! The vendor URL is built in, so it needs no rule of the network policy,
//! as the release host of the images. The check has no expiry or
//! revocation of the key: a new key of the vendor needs a new release of
//! ztcl, as `pgp.zig` says.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("../interp/interp.zig");
const value = @import("../value.zig");
const vmstore = @import("../vmstore.zig");
const pgp = @import("pgp.zig");
const Interp = interp.Interp;
const Value = value.Value;
const Error = interp.Error;

pub const Program = struct {
    name: []const u8,
    /// The folder of the releases: BASE/VERSION/manifest.json and
    /// BASE/VERSION/PLATFORM/FILE.
    base: []const u8,
    file: []const u8,
    /// The version of this release of ztcl.
    version: []const u8,
    /// The most bytes of the program.
    max_size: u64,
    /// The trusted key.
    key: *const fn () pgp.Key,
};

pub const programs = [_]Program{.{
    .name = "claude-code",
    .base = "https://downloads.claude.ai/claude-code-releases/",
    .file = "claude",
    .version = "2.1.333",
    .max_size = 512 << 20,
    .key = pgp.claudeCodeKey,
}};

comptime {
    // The built-in key has the fingerprint of the setup page of the vendor.
    @setEvalBranchQuota(1_000_000);
    const k = pgp.parseKey(pgp.claude_code_packet) catch @compileError("the key of Claude Code does not parse");
    var hex: [40]u8 = undefined;
    _ = std.fmt.bufPrint(&hex, "{X}", .{&k.fingerprint}) catch unreachable;
    if (!std.mem.eql(u8, &hex, pgp.claude_code_fingerprint)) @compileError("the key of Claude Code has another fingerprint");
}

pub const FetchError = error{ Network, Status, Io, OutOfMemory, TooLarge };
pub const Hook = *const fn (ctx: ?*anyopaque, url: []const u8, fd: i32, max: u64) FetchError!void;

/// The platform of the build of musl of the vendor for an architecture.
pub fn platform(arch: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, arch, "arm64")) return "linux-arm64-musl";
    if (std.mem.eql(u8, arch, "x86_64")) return "linux-x64-musl";
    return null;
}

/// A version of digits and dots, such as 2.1.333.
pub fn validVersion(v: []const u8) bool {
    if (v.len == 0 or v.len > 32 or v[0] == '.' or v[v.len - 1] == '.') return false;
    for (v) |c| if (!std.ascii.isDigit(c) and c != '.') return false;
    return std.mem.indexOf(u8, v, "..") == null;
}

const Args = struct { p: *const Program, version: []const u8, arch: []const u8 };

fn parse(it: *Interp, args: []const Value, comptime use: []const u8) Error!Args {
    if (args.len < 1 or args.len % 2 != 1) return it.wrongArgs(use);
    const name = try it.str(args[0]);
    var p: ?*const Program = null;
    for (&programs) |*q| if (std.mem.eql(u8, q.name, name)) {
        p = q;
    };
    const prog = p orelse return it.failCode("ZTCL VM PROGRAM NAME", "unknown program \"{s}\": must be claude-code", .{name});
    var r: Args = .{ .p = prog, .version = prog.version, .arch = vmstore.host_arch };
    var i: usize = 1;
    while (i < args.len) : (i += 2) {
        const o = try it.str(args[i]);
        const v = try it.str(args[i + 1]);
        if (std.mem.eql(u8, o, "-version")) {
            if (!validVersion(v)) return it.failCode("ZTCL VM PROGRAM VERSION", "bad version \"{s}\": must be digits and dots", .{v});
            r.version = v;
        } else if (std.mem.eql(u8, o, "-arch")) {
            if (platform(v) == null) return it.failCode("ZTCL VM PROGRAM ARCH", "bad arch \"{s}\": must be arm64 or x86_64", .{v});
            r.arch = v;
        } else return it.failCode("TCL LOOKUP INDEX OPTION", "bad option \"{s}\": must be -arch or -version", .{o});
    }
    return r;
}

fn result(it: *Interp, s: vmstore.Store, r: Args, status: []const u8) Error!Value {
    const a = it.alloc();
    const dir = s.programDir(a, r.p.name, r.version) catch return it.failCode("ZTCL VM PROGRAM", "bad name", .{});
    var items = [_]Value{
        .{ .str = "status" },  .{ .str = status },
        .{ .str = "version" }, .{ .str = try a.dupe(u8, r.version) },
        .{ .str = "dir" },     .{ .str = dir },
        .{ .str = "file" },    .{ .str = r.p.file },
    };
    return value.wrapList(a, try a.dupe(Value, &items));
}

/// `program path`: the folder of a program in the store, with no download.
pub fn path(it: *Interp, s: vmstore.Store, args: []const Value) Error!Value {
    const r = try parse(it, args, "ztcl::vm program path name ?-version v? ?-arch a?");
    if (!s.hasProgram(it.alloc(), r.p.name, r.version, r.p.file))
        return it.failCode("ZTCL VM PROGRAM MISSING", "the store has no {s} {s}: fetch it with ztcl::vm program fetch", .{ r.p.name, r.version });
    return result(it, s, r, "current");
}

/// `program fetch`.
pub fn fetch(it: *Interp, s: vmstore.Store, hook: Hook, ctx: ?*anyopaque, args: []const Value) Error!Value {
    const r = try parse(it, args, "ztcl::vm program fetch name ?-version v? ?-arch a?");
    const a = it.alloc();
    if (s.hasProgram(a, r.p.name, r.version, r.p.file)) return result(it, s, r, "current");
    var t = s.tempDir(a) catch return it.failCode("ZTCL VM STORE", "no folder for the download", .{});
    defer t.remove(a, s);
    const root = try std.fmt.allocPrint(a, "{s}{s}/", .{ r.p.base, r.version });
    try download(it, hook, ctx, t, a, root, "manifest.json", "manifest.json", pgp.max_manifest);
    try download(it, hook, ctx, t, a, root, "manifest.json.sig", "manifest.json.sig", pgp.max_armor);
    const manifest = vmstore.readAll(a, t.fd, "manifest.json", pgp.max_manifest) catch return it.failCode("ZTCL VM STORE", "the manifest did not come in", .{});
    const sig = vmstore.readAll(a, t.fd, "manifest.json.sig", pgp.max_armor) catch return it.failCode("ZTCL VM STORE", "the signature did not come in", .{});
    pgp.verify(r.p.key(), manifest, sig) catch |e|
        return it.failCode("ZTCL VM PROGRAM SIGNATURE", "the manifest of {s} {s} is not signed by its vendor: {s}", .{ r.p.name, r.version, @errorName(e) });
    const plat = platform(r.arch).?;
    const e = pgp.entry(a, manifest, plat) catch
        return it.failCode("ZTCL VM PROGRAM MANIFEST", "the signed manifest has no {s}", .{plat});
    if (!std.mem.eql(u8, e.version, r.version))
        return it.failCode("ZTCL VM PROGRAM VERSION", "the signed manifest at {s} is of version {s}", .{ r.version, e.version });
    if (e.size > r.p.max_size)
        return it.failCode("ZTCL VM PROGRAM SIZE", "the program has {d} bytes, more than the most of {d}", .{ e.size, r.p.max_size });
    const rel = try std.fmt.allocPrint(a, "{s}/{s}", .{ plat, r.p.file });
    try download(it, hook, ctx, t, a, root, rel, r.p.file, e.size);
    s.addProgram(a, t, r.p.name, r.version, r.p.file, e.sha256, e.size) catch |err| switch (err) {
        error.Hash => return it.failCode("ZTCL VM PROGRAM HASH", "the program does not have the SHA-256 and the size of its signed manifest", .{}),
        error.OutOfMemory => return error.OutOfMemory,
        else => return it.failCode("ZTCL VM STORE", "the program did not go into the store: {s}", .{@errorName(err)}),
    };
    return result(it, s, r, "installed");
}

fn download(it: *Interp, hook: Hook, ctx: ?*anyopaque, t: vmstore.Temp, a: std.mem.Allocator, root: []const u8, name: []const u8, as: []const u8, max: u64) Error!void {
    const fd = t.create(a, as) catch return it.failCode("ZTCL VM STORE", "no file for the download", .{});
    defer @import("../sys.zig").close(fd);
    const url = try std.fmt.allocPrint(a, "{s}{s}", .{ root, name });
    hook(ctx, url, fd, max) catch |e| return it.failCode("ZTCL VM FETCH", "the download of {s} failed: {s}", .{ url, @errorName(e) });
}

test "program: the versions and the platforms" {
    try std.testing.expect(validVersion("2.1.333"));
    for ([_][]const u8{ "", ".1", "1.", "1..2", "2.1.x", "../2" }) |v| try std.testing.expect(!validVersion(v));
    try std.testing.expectEqualStrings("linux-arm64-musl", platform("arm64").?);
    try std.testing.expectEqualStrings("linux-x64-musl", platform("x86_64").?);
    try std.testing.expect(platform("riscv64") == null);
    try std.testing.expect(validVersion(programs[0].version));
}
