//! The core of `ztcl build` for native targets: a copy of a runtime
//! binary with a zip payload (docs/dev/static-build.md).
//!
//! Each runtime binary has the slot `ztcl_app_slot`: a 16-byte marker,
//! then the offset and the length of the payload in the file, each a
//! u64 in little endian. A zero length is "no payload". `bundle` finds
//! the marker in the runtime file, adds the payload at the end of the
//! file at an offset aligned to 16 bytes, and writes the offset and
//! the length into the slot of the copy. The loaders of ELF and PE map
//! only the ranges of their headers, so the payload is outside each
//! segment. A Mach-O file goes to `macho.zig`, which puts the payload
//! in `__LINKEDIT` and signs the file.
//!
//! The marker bytes are in the file once, in the slot. The code reads
//! the marker from its own slot, so no other constant has the bytes.
//! A Debug build for ELF can have old copies of the data outside each
//! section; `findSlot` then takes the copy in the data section.
//! The functions here use only byte slices, so the same code can run
//! in `ztcl.wasm`.
//!
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;
const TclVersion = @import("../interp.zig").TclVersion;

pub const slot_len = 32;

/// The slot of this binary. `ztcl build` writes the last 16 bytes of
/// the slot in a copy of the file.
pub export var ztcl_app_slot: [slot_len]u8 = ("ztcl.app.slot.v1" ++ @as([16]u8, @splat(0))).*;

fn slot() *volatile [slot_len]u8 {
    return &ztcl_app_slot;
}

/// The offset and the length of the payload of this binary, or null.
pub fn payloadRange() ?struct { off: u64, len: u64 } {
    const s = slot();
    var b: [slot_len]u8 = undefined;
    for (&b, 0..) |*x, i| x.* = s[i];
    const len = std.mem.readInt(u64, b[24..32], .little);
    if (len == 0) return null;
    return .{ .off = std.mem.readInt(u64, b[16..24], .little), .len = len };
}

fn marker() [16]u8 {
    const s = slot();
    var m: [16]u8 = undefined;
    for (&m, 0..) |*x, i| x.* = s[i];
    return m;
}

pub const Format = enum { elf, pe, macho };

/// The one marker of a 64-bit little-endian ELF file that is in a
/// section with data that a program can write, or null. The linker of
/// a Debug build leaves old copies of the data in parts of the file
/// that are in no section, so such a file has the marker bytes more
/// than once, and only the copy in the data section is the slot.
fn inData(bin: []const u8, m: *const [16]u8) ?usize {
    if (bin.len < 64 or !std.mem.eql(u8, bin[0..4], "\x7fELF") or bin[4] != 2 or bin[5] != 1) return null;
    const shoff = std.math.cast(usize, std.mem.readInt(u64, bin[0x28..0x30], .little)) orelse return null;
    const entsize: usize = std.mem.readInt(u16, bin[0x3a..0x3c], .little);
    const count: usize = std.mem.readInt(u16, bin[0x3c..0x3e], .little);
    if (entsize < 64) return null;
    var found: ?usize = null;
    var k: usize = 0;
    while (k < count) : (k += 1) {
        const o = std.math.add(usize, shoff, std.math.mul(usize, k, entsize) catch return null) catch return null;
        if (o > bin.len or bin.len - o < 64) return null;
        const kind = std.mem.readInt(u32, bin[o + 4 ..][0..4], .little);
        const flags = std.mem.readInt(u64, bin[o + 8 ..][0..8], .little);
        // SHT_PROGBITS with SHF_WRITE and SHF_ALLOC.
        if (kind != 1 or flags & 3 != 3) continue;
        const off = std.math.cast(usize, std.mem.readInt(u64, bin[o + 24 ..][0..8], .little)) orelse return null;
        const size = std.math.cast(usize, std.mem.readInt(u64, bin[o + 32 ..][0..8], .little)) orelse return null;
        if (off > bin.len or size > bin.len - off) return null;
        var from: usize = 0;
        while (std.mem.indexOfPos(u8, bin[off .. off + size], from, m)) |i| : (from = i + 1) {
            if (found != null) return null;
            found = off + i;
        }
    }
    return found;
}

pub const Error = error{ UnknownFormat, NoSlot, TwoSlots, AlreadyBundle, BadMachO, NoRoom } || Allocator.Error;

pub fn format(bin: []const u8) ?Format {
    if (bin.len < 64) return null;
    if (std.mem.eql(u8, bin[0..4], "\x7fELF")) return .elf;
    if (std.mem.eql(u8, bin[0..2], "MZ")) return .pe;
    const m = std.mem.readInt(u32, bin[0..4], .little);
    if (m == 0xfeedfacf) return .macho;
    return null;
}

/// The offset of the slot in a runtime file.
pub fn findSlot(bin: []const u8) Error!usize {
    const m = marker();
    const at = std.mem.indexOf(u8, bin, &m) orelse return error.NoSlot;
    if (std.mem.indexOfPos(u8, bin, at + 1, &m) != null) return inData(bin, &m) orelse error.TwoSlots;
    if (bin.len - at < slot_len) return error.NoSlot;
    return at;
}

/// A copy of the runtime `bin` with `payload`. `ident` is the
/// identifier of a Mach-O signature, and `ents` its entitlements.
pub fn bundle(a: Allocator, bin: []const u8, payload: []const u8, ident: []const u8, ents: []const []const u8) Error![]u8 {
    const f = format(bin) orelse return error.UnknownFormat;
    const at = try findSlot(bin);
    if (std.mem.readInt(u64, bin[at + 24 ..][0..8], .little) != 0) return error.AlreadyBundle;
    if (f == .macho) return @import("macho.zig").bundleEnts(a, bin, payload, at, ident, ents);
    const off = std.mem.alignForward(usize, bin.len, 16);
    const out = try a.alloc(u8, off + payload.len);
    @memcpy(out[0..bin.len], bin);
    @memset(out[bin.len..off], 0);
    @memcpy(out[off..], payload);
    std.mem.writeInt(u64, out[at + 16 ..][0..8], off, .little);
    std.mem.writeInt(u64, out[at + 24 ..][0..8], payload.len, .little);
    return out;
}

/// The targets of `--target`, with the name of the runtime file.
pub const targets = [_]struct { name: []const u8, file: []const u8 }{
    .{ .name = "x86_64-linux", .file = "ztcl" },
    .{ .name = "aarch64-linux", .file = "ztcl" },
    .{ .name = "x86_64-macos", .file = "ztcl" },
    .{ .name = "aarch64-macos", .file = "ztcl" },
    .{ .name = "x86_64-windows", .file = "ztcl.exe" },
    .{ .name = "aarch64-windows", .file = "ztcl.exe" },
};

/// The target name of the host.
pub fn hostTarget() []const u8 {
    const builtin = @import("builtin");
    return @tagName(builtin.cpu.arch) ++ "-" ++ @tagName(builtin.os.tag);
}

/// The text of `.ztcl/manifest`.
pub const Manifest = struct {
    scripts: []const []const u8 = &.{},
    allow: []const u8 = "",
    root: ?[]const u8 = null,
    /// The JIT is on unless the manifest has `jit off`.
    jit: bool = true,
    /// The Tcl release of the program: `tcl 8.6` in the manifest, or
    /// 9.1.
    tcl: TclVersion = TclVersion.host_default,
    /// The limit flags of threads and their values, as on the command
    /// line (`limitflags.parseText`): `limits --threads 64`.
    limits: []const u8 = "",

    pub fn write(m: Manifest, a: Allocator) Allocator.Error![]u8 {
        var out: std.ArrayList(u8) = .empty;
        for (m.scripts) |s| try out.print(a, "script {s}\n", .{s});
        if (m.allow.len > 0) try out.print(a, "allow {s}\n", .{m.allow});
        if (m.root) |r| try out.print(a, "root {s}\n", .{r});
        if (!m.jit) try out.appendSlice(a, "jit off\n");
        if (m.tcl != TclVersion.host_default) try out.print(a, "tcl {s}\n", .{m.tcl.version()});
        if (m.limits.len > 0) try out.print(a, "limits {s}\n", .{m.limits});
        return out.items;
    }

    /// Reads the text of a manifest. Unknown lines are skipped.
    pub fn parse(a: Allocator, text: []const u8) Allocator.Error!Manifest {
        var m: Manifest = .{};
        var scripts: std.ArrayList([]const u8) = .empty;
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |line| {
            const sp = std.mem.indexOfScalar(u8, line, ' ') orelse continue;
            const key = line[0..sp];
            const val = line[sp + 1 ..];
            if (std.mem.eql(u8, key, "script")) try scripts.append(a, val);
            if (std.mem.eql(u8, key, "allow")) m.allow = val;
            if (std.mem.eql(u8, key, "root")) m.root = val;
            if (std.mem.eql(u8, key, "jit")) m.jit = !std.mem.eql(u8, val, "off");
            if (std.mem.eql(u8, key, "tcl")) m.tcl = TclVersion.parse(val) orelse m.tcl;
            if (std.mem.eql(u8, key, "limits")) m.limits = val;
        }
        m.scripts = scripts.items;
        return m;
    }
};

pub const manifest_name = ".ztcl/manifest";

/// The line of `ztcl version` with no newline: the version of the
/// program, the Tcl release that a script gets by default, the target,
/// the build mode, and the commit when the build has it (`-Dcommit`).
pub fn versionLine(a: Allocator) Allocator.Error![]u8 {
    const builtin = @import("builtin");
    const options = @import("build_options");
    const version: []const u8 = if (@hasDecl(options, "version")) options.version else "unknown";
    const commit: []const u8 = if (@hasDecl(options, "commit")) options.commit else "";
    var out: std.ArrayList(u8) = .empty;
    try out.print(a, "ztcl {s} ({s}) {s}-{s}-{s} {s}", .{ version, TclVersion.host_default.patchLevel(), @tagName(builtin.cpu.arch), @tagName(builtin.os.tag), @tagName(builtin.abi), @tagName(builtin.mode) });
    if (commit.len > 0) try out.print(a, " {s}", .{commit});
    return out.items;
}

pub const DescribeError = error{ NotProgram, BadPayload } || Allocator.Error;

/// The text of `ztcl version -m` for the bytes of a program of `ztcl
/// build`: the Tcl release, the capabilities, the JIT, the root folder,
/// and the scripts of its manifest, one on each line. `a` is an arena.
pub fn describeProgram(a: Allocator, bin: []const u8) DescribeError![]u8 {
    const at = findSlot(bin) catch return error.NotProgram;
    const off = std.mem.readInt(u64, bin[at + 16 ..][0..8], .little);
    const len = std.mem.readInt(u64, bin[at + 24 ..][0..8], .little);
    if (len == 0) return error.NotProgram;
    if (off > bin.len or bin.len - off < len) return error.BadPayload;
    var z = @import("../zipread.zig").Archive.parse(a, bin[@intCast(off)..][0..@intCast(len)]) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.BadPayload,
    };
    const entry = z.find(manifest_name) orelse return error.BadPayload;
    const text = z.extract(a, entry) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.BadPayload,
    };
    const m = try Manifest.parse(a, text);
    var out: std.ArrayList(u8) = .empty;
    try out.print(a, "tcl {s}\nallow {s}\njit {s}\n", .{ m.tcl.version(), if (m.allow.len > 0) m.allow else "(none)", if (m.jit) "on" else "off" });
    if (m.root) |r| try out.print(a, "root {s}\n", .{r});
    for (m.scripts) |s| try out.print(a, "script {s}\n", .{s});
    return out.items;
}

test "buildnative: bundle writes the slot of an ELF copy" {
    const a = std.testing.allocator;
    var bin: [200]u8 = @splat(0);
    @memcpy(bin[0..4], "\x7fELF");
    const m = marker();
    @memcpy(bin[100..116], &m);
    const out = try bundle(a, &bin, "PAYLOAD", "t", &.{});
    defer a.free(out);
    try std.testing.expectEqual(@as(usize, 208 + 7), out.len);
    try std.testing.expectEqual(@as(u64, 208), std.mem.readInt(u64, out[116..124], .little));
    try std.testing.expectEqual(@as(u64, 7), std.mem.readInt(u64, out[124..132], .little));
    try std.testing.expectEqualStrings("PAYLOAD", out[208..]);
    try std.testing.expectError(error.AlreadyBundle, bundle(a, out, "x", "t", &.{}));
    @memcpy(bin[150..166], &m);
    try std.testing.expectError(error.TwoSlots, bundle(a, &bin, "x", "t", &.{}));
    try std.testing.expectError(error.UnknownFormat, bundle(a, "nope", "x", "t", &.{}));
}

test "buildnative: the manifest" {
    const a = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const m: Manifest = .{ .scripts = &.{ "main.tcl", "lib/a.tcl" }, .allow = "embedded,clock", .jit = false };
    const text = try m.write(arena.allocator());
    try std.testing.expectEqualStrings("script main.tcl\nscript lib/a.tcl\nallow embedded,clock\njit off\n", text);
    const back = try Manifest.parse(arena.allocator(), text);
    try std.testing.expectEqual(@as(usize, 2), back.scripts.len);
    try std.testing.expectEqualStrings("lib/a.tcl", back.scripts[1]);
    try std.testing.expect(!back.jit);
    const dflt = try Manifest.parse(arena.allocator(), "script main.tcl\n");
    try std.testing.expect(dflt.jit);
    try std.testing.expectEqual(TclVersion.v9_1, dflt.tcl);
    // The release 8.6 is a line of its own, and 9.1 needs none.
    const old: Manifest = .{ .scripts = &.{"main.tcl"}, .tcl = .v8_6 };
    const old_text = try old.write(arena.allocator());
    try std.testing.expectEqualStrings("script main.tcl\ntcl 8.6\n", old_text);
    try std.testing.expectEqual(TclVersion.v8_6, (try Manifest.parse(arena.allocator(), old_text)).tcl);
    // The limit flags of threads are one line, as on the command line.
    const lim: Manifest = .{ .scripts = &.{"main.tcl"}, .limits = "--threads 64 --threads-process 4" };
    const lim_text = try lim.write(arena.allocator());
    try std.testing.expectEqualStrings("script main.tcl\nlimits --threads 64 --threads-process 4\n", lim_text);
    try std.testing.expectEqualStrings("--threads 64 --threads-process 4", (try Manifest.parse(arena.allocator(), lim_text)).limits);
}

test "buildnative: the version line and the manifest of a program for ztcl version" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const builtin = @import("builtin");
    // `ztcl VERSION (TCL) ARCH-OS-ABI MODE`, and the commit of -Dcommit.
    const line = try versionLine(a);
    var words = std.mem.tokenizeScalar(u8, line, ' ');
    try std.testing.expectEqualStrings("ztcl", words.next().?);
    try std.testing.expect(words.next().?.len > 0);
    try std.testing.expectEqualStrings(try std.fmt.allocPrint(a, "({s})", .{TclVersion.host_default.patchLevel()}), words.next().?);
    try std.testing.expectEqualStrings(try std.fmt.allocPrint(a, "{s}-{s}-{s}", .{ @tagName(builtin.cpu.arch), @tagName(builtin.os.tag), @tagName(builtin.abi) }), words.next().?);
    try std.testing.expectEqualStrings(@tagName(builtin.mode), words.next().?);
    try std.testing.expect(std.mem.indexOfScalar(u8, line, '\n') == null);

    // A program: a file with the slot, and a zip with the manifest.
    const manifest: Manifest = .{ .scripts = &.{ "main.tcl", "lib/util.tcl" }, .allow = "file,channels", .jit = false, .tcl = .v8_6 };
    const payload = try @import("../zipwrite.zig").write(a, &.{
        .{ .name = "main.tcl", .data = "puts hi\n" },
        .{ .name = manifest_name, .data = try manifest.write(a) },
    }, false);
    var bin: [200]u8 = @splat(0);
    @memcpy(bin[0..4], "\x7fELF");
    const m = marker();
    @memcpy(bin[100..116], &m);
    try std.testing.expectError(error.NotProgram, describeProgram(a, &bin));
    try std.testing.expectError(error.NotProgram, describeProgram(a, "a script"));
    const program = try bundle(a, &bin, payload, "t", &.{});
    try std.testing.expectEqualStrings("tcl 8.6\nallow file,channels\njit off\nscript main.tcl\nscript lib/util.tcl\n", try describeProgram(a, program));
    // A payload that is not a zip.
    const bad = try bundle(a, &bin, "PAYLOAD", "t", &.{});
    try std.testing.expectError(error.BadPayload, describeProgram(a, bad));
}
