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
//! An ELF runtime loses its DWARF sections (`.debug_*`) that are past
//! each segment (`dropDebug`): a `ztcl` program that is built from source
//! has about 70 MB of them (ztcl#1456). The loader never maps them. The
//! programs of a release (tools/release/strip.tcl) and the runtimes of
//! `zig build runtimes` have none. The other sections stay, with their
//! headers, so the slot search below still works.
//!
//! The marker bytes are in the file once, in the slot. The code reads
//! the marker from its own slot, so no other constant has the bytes.
//! A Debug build for ELF can have old copies of the data outside each
//! section; `findSlot` then takes the copy in the data section.
//! The functions here use only byte slices, so the same code can run
//! in `ztcl.wasm`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;
const TclVersion = @import("../interp/interp.zig").TclVersion;
const sa = @import("scriptallow.zig");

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
    if (f == .elf) {
        if (try dropDebug(a, bin)) |small| {
            defer a.free(small);
            return bundleRaw(a, small, payload, at);
        }
    }
    return bundleRaw(a, bin, payload, at);
}

fn bundleRaw(a: Allocator, bin: []const u8, payload: []const u8, at: usize) Error![]u8 {
    const off = std.mem.alignForward(usize, bin.len, 16);
    const out = try a.alloc(u8, off + payload.len);
    @memcpy(out[0..bin.len], bin);
    @memset(out[bin.len..off], 0);
    @memcpy(out[off..], payload);
    std.mem.writeInt(u64, out[at + 16 ..][0..8], off, .little);
    std.mem.writeInt(u64, out[at + 24 ..][0..8], payload.len, .little);
    return out;
}

/// A copy of the 64-bit little-endian ELF file `bin` with no data for
/// its `.debug_*` sections past the end of its segments, or null when
/// it has none or is not such a file. Each section keeps its header:
/// a dropped one has a size of 0. The bytes up to the end of the last
/// segment do not move, so the slot keeps its offset. The other
/// sections past the segments follow in the order of their headers,
/// then the table of the headers.
pub fn dropDebug(a: Allocator, bin: []const u8) Allocator.Error!?[]u8 {
    if (bin.len < 64 or !std.mem.eql(u8, bin[0..4], "\x7fELF") or bin[4] != 2 or bin[5] != 1) return null;
    const rd = struct {
        fn u(comptime T: type, b: []const u8, o: usize) T {
            return std.mem.readInt(T, b[o..][0..@sizeOf(T)], .little);
        }
    }.u;
    const phoff = std.math.cast(usize, rd(u64, bin, 0x20)) orelse return null;
    const shoff = std.math.cast(usize, rd(u64, bin, 0x28)) orelse return null;
    const phent: usize = rd(u16, bin, 0x36);
    const phnum: usize = rd(u16, bin, 0x38);
    const shent: usize = rd(u16, bin, 0x3a);
    const shnum: usize = rd(u16, bin, 0x3c);
    const shstr: usize = rd(u16, bin, 0x3e);
    if (phent < 56 or shent != 64 or shnum == 0 or shstr >= shnum) return null;
    if (phoff > bin.len or phnum * phent > bin.len - phoff) return null;
    if (shoff > bin.len or shnum * shent > bin.len - shoff) return null;
    // The end of the bytes that the loader reads.
    var load_end: usize = 64;
    for (0..phnum) |k| {
        const o = phoff + k * phent;
        const end = std.math.add(u64, rd(u64, bin, o + 8), rd(u64, bin, o + 32)) catch return null;
        load_end = @max(load_end, std.math.cast(usize, end) orelse return null);
    }
    load_end = @max(load_end, phoff + phnum * phent);
    if (load_end > bin.len) return null;
    const so = shoff + shstr * shent;
    const names_off = std.math.cast(usize, rd(u64, bin, so + 24)) orelse return null;
    const names_len = std.math.cast(usize, rd(u64, bin, so + 32)) orelse return null;
    if (names_off > bin.len or names_len > bin.len - names_off) return null;
    const names = bin[names_off..][0..names_len];
    const Sec = struct { off: usize, size: usize, debug: bool, nobits: bool };
    const secs = try a.alloc(Sec, shnum);
    defer a.free(secs);
    var any = false;
    for (secs, 0..) |*sec, k| {
        const o = shoff + k * shent;
        const name_at: usize = rd(u32, bin, o);
        const kind = rd(u32, bin, o + 4);
        const off = std.math.cast(usize, rd(u64, bin, o + 24)) orelse return null;
        const size = std.math.cast(usize, rd(u64, bin, o + 32)) orelse return null;
        const nobits = kind == 8 or kind == 0;
        if (!nobits and (off > bin.len or size > bin.len - off)) return null;
        const name = if (name_at < names.len) std.mem.sliceTo(names[name_at..], 0) else "";
        const debug = !nobits and size > 0 and off >= load_end and std.mem.startsWith(u8, name, ".debug");
        // A section past the segments that starts before them is not
        // a layout of a linker that this code knows.
        if (!nobits and off < load_end and off + size > load_end) return null;
        sec.* = .{ .off = off, .size = size, .debug = debug, .nobits = nobits };
        any = any or debug;
    }
    if (!any) return null;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    try out.appendSlice(a, bin[0..load_end]);
    const table = try a.dupe(u8, bin[shoff..][0 .. shnum * shent]);
    defer a.free(table);
    for (secs, 0..) |sec, k| {
        const o = k * shent;
        if (sec.nobits or sec.off < load_end) continue;
        if (sec.debug) {
            std.mem.writeInt(u64, table[o + 24 ..][0..8], out.items.len, .little);
            std.mem.writeInt(u64, table[o + 32 ..][0..8], 0, .little);
            continue;
        }
        const al = @max(1, std.math.cast(usize, rd(u64, table, o + 48)) orelse 1);
        const at = std.mem.alignForward(usize, out.items.len, if (std.math.isPowerOfTwo(al)) al else 1);
        try out.appendNTimes(a, 0, at - out.items.len);
        try out.appendSlice(a, bin[sec.off..][0..sec.size]);
        std.mem.writeInt(u64, table[o + 24 ..][0..8], at, .little);
    }
    const new_shoff = std.mem.alignForward(usize, out.items.len, 8);
    try out.appendNTimes(a, 0, new_shoff - out.items.len);
    try out.appendSlice(a, table);
    std.mem.writeInt(u64, out.items[0x28..0x30], new_shoff, .little);
    return try out.toOwnedSlice(a);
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

/// True for a value that cannot be in a line of the manifest: it has a
/// line end or a NUL. The reader of `ztcl.project` has the same rule.
pub fn badValue(text: []const u8) bool {
    return std.mem.indexOfAny(u8, text, "\r\n\x00") != null;
}

/// The count of `text`, or null: decimal digits only, and a value of 32
/// bits. Each count of a project file and of a manifest goes through
/// this function. `std.fmt.parseInt` takes a sign and underscores too,
/// such as `+5` and `1_000`, which are no counts of these files.
pub fn countOf(text: []const u8) ?u32 {
    if (text.len == 0) return null;
    for (text) |c| if (c < '0' or c > '9') return null;
    return std.fmt.parseInt(u32, text, 10) catch null;
}

/// The text of `.ztcl/manifest`: a line `KEY VALUE` for each setting.
/// Only `script` has more than one line.
pub const Manifest = struct {
    scripts: []const []const u8 = &.{},
    allow: []const u8 = "",
    root: ?[]const u8 = null,
    /// The read-only host folders, joined by commas (`--read-only`).
    read_only: []const u8 = "",
    /// The writable host folders, joined by commas (`--write`).
    writable: []const u8 = "",
    /// The JIT is on unless the manifest has `jit off`.
    jit: bool = true,
    /// The Tcl release of the program: `tcl 8.6` in the manifest, or
    /// 9.1.
    tcl: TclVersion = TclVersion.host_default,
    /// The limit flags of threads and their values, as on the command
    /// line (`limitflags.parseText`): `limits --threads 64`.
    limits: []const u8 = "",
    /// The network policy of `socket` (`sock.parsePolicy`), or empty for
    /// `loopback`: the key `net` of a project in the payload of
    /// `ztcl run`.
    net: []const u8 = "",
    /// The most threads of one `ztcl::tensor` kernel, as
    /// `--tensor-threads`, or 0 for the default of the library, 1
    /// (ztcl#1858).
    tensor_threads: u32 = 0,
    /// The time limit of a pipeline in milliseconds, or 0 for no limit:
    /// the key `exec_timeout` of a project (ztcl#1370).
    exec_timeout: u32 = 0,
    /// The environment of the programs of `exec` (`listedEnv`): the key
    /// `exec_env` of a project, with a line for each word. Null: the array
    /// `env`. Empty: no variable, one line with no word. A word is `NAME`
    /// with no space, or `NAME=VALUE`.
    exec_env: ?[]const []const u8 = null,

    /// The keys, in the order of `write`.
    const keys = [_][]const u8{ "script", "allow", "root", "read_only", "write", "jit", "tcl", "limits", "net", "tensor_threads", "exec_timeout", "exec_env" };

    /// The text of the manifest. A value with a line end or a NUL gives
    /// `error.BadName`, because it can add a line, such as `allow exec`.
    /// So does a word of `exec_env` that `parse` reads as another list:
    /// an empty word, or a name with a space.
    pub fn write(m: Manifest, a: Allocator) (error{BadName} || Allocator.Error)![]u8 {
        for (m.scripts) |s| if (badValue(s)) return error.BadName;
        for ([_][]const u8{ m.allow, m.root orelse "", m.read_only, m.writable, m.limits, m.net }) |v| if (badValue(v)) return error.BadName;
        if (m.exec_env) |words| for (words) |w| {
            if (badValue(w) or w.len == 0) return error.BadName;
            if (std.mem.indexOfScalar(u8, w, '=') == null and std.mem.indexOfScalar(u8, w, ' ') != null) return error.BadName;
        };
        var out: std.ArrayList(u8) = .empty;
        for (m.scripts) |s| try out.print(a, "script {s}\n", .{s});
        if (m.allow.len > 0) try out.print(a, "allow {s}\n", .{m.allow});
        if (m.root) |r| try out.print(a, "root {s}\n", .{r});
        if (m.read_only.len > 0) try out.print(a, "read_only {s}\n", .{m.read_only});
        if (m.writable.len > 0) try out.print(a, "write {s}\n", .{m.writable});
        if (!m.jit) try out.appendSlice(a, "jit off\n");
        if (m.tcl != TclVersion.host_default) try out.print(a, "tcl {s}\n", .{m.tcl.version()});
        if (m.limits.len > 0) try out.print(a, "limits {s}\n", .{m.limits});
        if (m.net.len > 0) try out.print(a, "net {s}\n", .{m.net});
        if (m.tensor_threads > 0) try out.print(a, "tensor_threads {d}\n", .{m.tensor_threads});
        if (m.exec_timeout > 0) try out.print(a, "exec_timeout {d}\n", .{m.exec_timeout});
        if (m.exec_env) |words| {
            for (words) |w| try out.print(a, "exec_env {s}\n", .{w});
            if (words.len == 0) try out.appendSlice(a, "exec_env \n");
        }
        return out.items;
    }

    /// Reads the text of a manifest. A line with an unknown key is
    /// skipped. A line that `write` cannot make gives `error.BadManifest`:
    /// a key before its place in `keys`, a repeated key other than
    /// `script` and `exec_env`, a value with a carriage return or a
    /// NUL, or an `exec_timeout` that is no number. So a line that a
    /// value added does not turn on a capability of `allow`, and a
    /// damaged time limit does not become no limit. The releases up to
    /// v1.0.0-beta.26 write the keys in this order too.
    pub fn parse(a: Allocator, text: []const u8) (error{BadManifest} || Allocator.Error)!Manifest {
        var last: usize = 0;
        var m: Manifest = .{};
        var scripts: std.ArrayList([]const u8) = .empty;
        var exec_env: std.ArrayList([]const u8) = .empty;
        var has_env = false;
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |line| {
            const sp = std.mem.indexOfScalar(u8, line, ' ') orelse continue;
            const key = line[0..sp];
            const val = line[sp + 1 ..];
            const place = for (keys, 0..) |k, i| {
                if (std.mem.eql(u8, k, key)) break i;
            } else continue;
            const many = place == 0 or std.mem.eql(u8, key, "exec_env");
            if (badValue(val) or place < last or (place == last and !many)) return error.BadManifest;
            last = place;
            if (std.mem.eql(u8, key, "script")) try scripts.append(a, val);
            if (std.mem.eql(u8, key, "allow")) m.allow = val;
            if (std.mem.eql(u8, key, "root")) m.root = val;
            if (std.mem.eql(u8, key, "read_only")) m.read_only = val;
            if (std.mem.eql(u8, key, "write")) m.writable = val;
            if (std.mem.eql(u8, key, "jit")) m.jit = !std.mem.eql(u8, val, "off");
            if (std.mem.eql(u8, key, "tcl")) m.tcl = TclVersion.parse(val) orelse m.tcl;
            if (std.mem.eql(u8, key, "limits")) m.limits = val;
            if (std.mem.eql(u8, key, "net")) m.net = val;
            if (std.mem.eql(u8, key, "tensor_threads")) m.tensor_threads = countOf(val) orelse 0;
            if (std.mem.eql(u8, key, "exec_timeout")) m.exec_timeout = countOf(val) orelse return error.BadManifest;
            if (std.mem.eql(u8, key, "exec_env")) {
                has_env = true;
                // A line with no `=` has names with spaces between them:
                // one name from `write`, and each name of the key from
                // `ztcl build` of v1.0.0-beta.28, which wrote one line.
                if (std.mem.indexOfScalar(u8, val, '=') == null) {
                    var names = std.mem.tokenizeScalar(u8, val, ' ');
                    while (names.next()) |n| try exec_env.append(a, n);
                } else try exec_env.append(a, val);
            }
        }
        if (has_env) m.exec_env = exec_env.items;
        m.scripts = scripts.items;
        return m;
    }
};

/// The environment of the words of `exec_env`: `NAME=VALUE` as it is,
/// and for `NAME` its string of `pairs`, the environment of the user. A
/// name that the user does not have is left out. The names of Windows
/// have no regard to case.
pub fn listedEnv(a: Allocator, pairs: []const [:0]const u8, words: []const []const u8) Allocator.Error![]const [:0]const u8 {
    const windows = @import("builtin").os.tag == .windows;
    var out: std.ArrayList([:0]const u8) = .empty;
    for (words) |w| {
        if (std.mem.indexOfScalar(u8, w, '=') != null) {
            try out.append(a, try a.dupeSentinel(u8, w, 0));
            continue;
        }
        for (pairs) |pair| {
            const name = pair[0 .. std.mem.indexOfScalar(u8, pair, '=') orelse continue];
            if (if (windows) std.ascii.eqlIgnoreCase(w, name) else std.mem.eql(u8, w, name)) {
                try out.append(a, pair);
                break;
            }
        }
    }
    return out.items;
}

/// The name of the manifest in the payload. A payload has one file of
/// each name (`zipread.zig` takes no archive with a name two times), so
/// no file of a program has this name: `taken_name` is the message.
pub const manifest_name = ".ztcl/manifest";
pub const taken_name = manifest_name ++ ": the manifest of the program has this name: give the file another name";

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
/// the network policy, the settings of `exec`, and the scripts of its
/// manifest, one on each line. A value has no control character
/// (`describe`). `a` is an arena.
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
    const m = Manifest.parse(a, text) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.BadManifest => return error.BadPayload,
    };
    var out: std.Io.Writer.Allocating = .init(a);
    describe(&out.writer, m) catch return error.OutOfMemory;
    return out.written();
}

/// Writes the lines of `ztcl version -m` for the manifest `m`. A person
/// reads them to see what a program of another person can do. The
/// manifest of such a program can have the codes of a terminal in a
/// value, which move the cursor and write over the line `allow`. So each
/// value goes through `clean`, with no control character.
fn describe(w: *std.Io.Writer, m: Manifest) std.Io.Writer.Error!void {
    try w.print("tcl {s}\n", .{m.tcl.version()});
    try describeLine(w, "allow", if (m.allow.len > 0) m.allow else "(none)");
    try w.print("jit {s}\n", .{if (m.jit) "on" else "off"});
    if (m.root) |r| try describeLine(w, "root", r);
    if (m.read_only.len > 0) try describeLine(w, "read_only", m.read_only);
    if (m.writable.len > 0) try describeLine(w, "write", m.writable);
    if (m.net.len > 0) try describeLine(w, "net", m.net);
    if (m.exec_timeout > 0) try w.print("exec_timeout {d}\n", .{m.exec_timeout});
    if (m.exec_env) |words| {
        for (words) |word| try describeLine(w, "exec_env", word);
        if (words.len == 0) try w.writeAll("exec_env (none)\n");
    }
    for (m.scripts) |s| try describeLine(w, "script", s);
}

fn describeLine(w: *std.Io.Writer, key: []const u8, val: []const u8) std.Io.Writer.Error!void {
    try w.print("{s} ", .{key});
    try sa.clean(w, val);
    try w.writeByte('\n');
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

/// A small ELF file for the tests: one segment of 0x100 bytes with the
/// slot, then the sections `.debug_info`, `.symtab`, and `.debug_line`,
/// then the names and the table of 5 headers.
fn testElf(a: Allocator) ![]u8 {
    var b: std.ArrayList(u8) = .empty;
    errdefer b.deinit(a);
    try b.appendNTimes(a, 0, 0x100);
    @memcpy(b.items[0..6], "\x7fELF\x02\x01");
    std.mem.writeInt(u64, b.items[0x20..0x28], 64, .little);
    std.mem.writeInt(u16, b.items[0x36..0x38], 56, .little);
    std.mem.writeInt(u16, b.items[0x38..0x3a], 1, .little);
    std.mem.writeInt(u16, b.items[0x3a..0x3c], 64, .little);
    std.mem.writeInt(u16, b.items[0x3c..0x3e], 5, .little);
    std.mem.writeInt(u16, b.items[0x3e..0x40], 4, .little);
    std.mem.writeInt(u32, b.items[64..68], 1, .little); // PT_LOAD
    std.mem.writeInt(u64, b.items[64 + 32 ..][0..8], 0x100, .little);
    const m = marker();
    @memcpy(b.items[0xc0..0xd0], &m);
    const debug_info = b.items.len;
    try b.appendNTimes(a, 'D', 1000);
    const symtab = b.items.len;
    try b.appendNTimes(a, 'S', 48);
    const debug_line = b.items.len;
    try b.appendNTimes(a, 'L', 500);
    const names = b.items.len;
    const text = "\x00.debug_info\x00.symtab\x00.debug_line\x00.shstrtab\x00";
    try b.appendSlice(a, text);
    try b.appendNTimes(a, 0, std.mem.alignForward(usize, b.items.len, 8) - b.items.len);
    const shoff = b.items.len;
    std.mem.writeInt(u64, b.items[0x28..0x30], shoff, .little);
    const H = struct { name: u32, kind: u32, off: usize, size: usize, al: u64 };
    const hs = [_]H{
        .{ .name = 0, .kind = 0, .off = 0, .size = 0, .al = 0 },
        .{ .name = 1, .kind = 1, .off = debug_info, .size = 1000, .al = 1 },
        .{ .name = 13, .kind = 2, .off = symtab, .size = 48, .al = 8 },
        .{ .name = 21, .kind = 1, .off = debug_line, .size = 500, .al = 1 },
        .{ .name = 33, .kind = 3, .off = names, .size = text.len, .al = 1 },
    };
    for (hs) |h| {
        var e: [64]u8 = @splat(0);
        std.mem.writeInt(u32, e[0..4], h.name, .little);
        std.mem.writeInt(u32, e[4..8], h.kind, .little);
        std.mem.writeInt(u64, e[24..32], h.off, .little);
        std.mem.writeInt(u64, e[32..40], h.size, .little);
        std.mem.writeInt(u64, e[48..56], h.al, .little);
        try b.appendSlice(a, &e);
    }
    return b.toOwnedSlice(a);
}

test "buildnative: bundle drops the DWARF sections of an ELF runtime" {
    const a = std.testing.allocator;
    const bin = try testElf(a);
    defer a.free(bin);
    const out = try bundle(a, bin, "PAYLOAD", "t", &.{});
    defer a.free(out);
    // 1,500 bytes of DWARF less, and the payload at the end.
    try std.testing.expect(out.len < bin.len - 1400);
    try std.testing.expectEqualStrings("PAYLOAD", out[out.len - 7 ..]);
    try std.testing.expectEqual(@as(u64, out.len - 7), std.mem.readInt(u64, out[0xd0..0xd8], .little));
    // Each header stays; the symbols and the names keep their bytes.
    const shoff: usize = @intCast(std.mem.readInt(u64, out[0x28..0x30], .little));
    const sizes = [_]u64{ 0, 0, 48, 0, 43 };
    for (sizes, 0..) |want, k| {
        const o = shoff + k * 64;
        try std.testing.expectEqual(want, std.mem.readInt(u64, out[o + 32 ..][0..8], .little));
    }
    const sym: usize = @intCast(std.mem.readInt(u64, out[shoff + 2 * 64 + 24 ..][0..8], .little));
    try std.testing.expectEqualSlices(u8, &@as([48]u8, @splat('S')), out[sym..][0..48]);
    try std.testing.expectEqual(@as(usize, 0), sym % 8);
    const nm: usize = @intCast(std.mem.readInt(u64, out[shoff + 4 * 64 + 24 ..][0..8], .little));
    try std.testing.expectEqualStrings(".debug_info", std.mem.sliceTo(out[nm + 1 ..], 0));
    // A file with no DWARF section stays as it is.
    try std.testing.expect(try dropDebug(a, out[0 .. out.len - 7]) == null);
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
    // The threads of ztcl::tensor are a line of their own (ztcl#1858).
    const tt: Manifest = .{ .scripts = &.{"main.tcl"}, .tensor_threads = 6 };
    const tt_text = try tt.write(arena.allocator());
    try std.testing.expectEqualStrings("script main.tcl\ntensor_threads 6\n", tt_text);
    try std.testing.expectEqual(@as(u32, 6), (try Manifest.parse(arena.allocator(), tt_text)).tensor_threads);
    try std.testing.expectEqual(@as(u32, 0), dflt.tensor_threads);
    // The environment of exec: a line for each variable. No line is no
    // list, and one line with no text is a list with no variable.
    const ex: Manifest = .{ .scripts = &.{"main.tcl"}, .exec_timeout = 500, .exec_env = &.{ "PATH", "A=b c" } };
    const ex_text = try ex.write(arena.allocator());
    try std.testing.expectEqualStrings("script main.tcl\nexec_timeout 500\nexec_env PATH\nexec_env A=b c\n", ex_text);
    const ex_back = try Manifest.parse(arena.allocator(), ex_text);
    try std.testing.expectEqual(@as(u32, 500), ex_back.exec_timeout);
    try std.testing.expectEqual(@as(usize, 2), ex_back.exec_env.?.len);
    try std.testing.expectEqualStrings("A=b c", ex_back.exec_env.?[1]);
    const none: Manifest = .{ .scripts = &.{"main.tcl"}, .exec_env = &.{} };
    try std.testing.expectEqual(@as(usize, 0), (try Manifest.parse(arena.allocator(), try none.write(arena.allocator()))).exec_env.?.len);
    try std.testing.expectEqual(@as(u32, 0), dflt.exec_timeout);
    try std.testing.expect(dflt.exec_env == null);
}

test "buildnative: listedEnv gives only the variables of the list" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const pairs = [_][:0]const u8{ "ZT_A=1", "ZT_AB=2", "ZT_B=x=y", "=C:=C:\\", "ZT_C" };
    const got = try listedEnv(arena.allocator(), &pairs, &.{ "ZT_A", "ZT_B", "ZT_C", "ZT_NONE", "ZT_D=new value" });
    try std.testing.expectEqual(@as(usize, 3), got.len);
    try std.testing.expectEqualStrings("ZT_D=new value", got[2]);
    try std.testing.expectEqualStrings("ZT_A=1", got[0]);
    try std.testing.expectEqualStrings("ZT_B=x=y", got[1]);
    try std.testing.expectEqual(@as(usize, 0), (try listedEnv(arena.allocator(), &pairs, &.{})).len);
}

test "buildnative: the manifest has one line for each setting" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The writer: a value with a line end or a NUL is an error.
    for ([_][]const u8{ "x\nallow exec", "x\rallow exec", "x\x00" }) |bad| {
        for ([_]Manifest{
            .{ .scripts = &.{ "main.tcl", bad } },
            .{ .allow = bad },
            .{ .root = bad },
            .{ .read_only = bad },
            .{ .writable = bad },
            .{ .limits = bad },
            .{ .net = bad },
            .{ .exec_env = &.{ "A", bad } },
        }) |m| try std.testing.expectError(error.BadName, m.write(a));
    }
    // A word of exec_env that the reader gives back as another list: a
    // name with a space, read as two names, and an empty word.
    for ([_][]const u8{ "A B", "" }) |bad| {
        const m: Manifest = .{ .scripts = &.{"main.tcl"}, .exec_env = &.{ "PATH", bad } };
        try std.testing.expectError(error.BadName, m.write(a));
    }
    // Each setting at once, and an unknown key.
    const all: Manifest = .{ .scripts = &.{ "ext/load.tcl", "main.tcl" }, .allow = "file", .root = "/r", .read_only = "/a,/b", .writable = "/c", .jit = false, .tcl = .v8_6, .limits = "--threads 2", .net = "any", .tensor_threads = 3, .exec_timeout = 5, .exec_env = &.{ "PATH", "A=b c" } };
    const text = try all.write(a);
    const back = try Manifest.parse(a, try std.mem.concat(a, u8, &.{ text, "later x\n" }));
    try std.testing.expectEqualStrings(text, try back.write(a));
}

test "buildnative: a line that the writer cannot make is an error" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{
        "script m.tcl\nread_only /usr\nallow exec\n",
        "script m.tcl\nwrite /tmp\nallow exec\n",
        "script m.tcl\nallow file\nallow exec\n",
        "script m.tcl\nnet any\nnet any\n",
        "script m.tcl\nlimits --threads 2\nroot /\n",
        "script m.tcl\nallow file\nscript n.tcl\n",
        "script m.tcl\nexec_env A=1\nallow exec\n",
        "script m.tcl\nallow exec\r\n",
        "script m.tcl\nroot /x\x00\n",
        "script m.tcl\nallow exec\nexec_timeout 5s\n",
        "script m.tcl\nallow exec\nexec_timeout \n",
        "script m.tcl\nallow exec\nexec_timeout +5\n",
        "script m.tcl\nallow exec\nexec_timeout 1_000\n",
    }) |text| try std.testing.expectError(error.BadManifest, Manifest.parse(a, text));
}

test "buildnative: the manifests of v1.0.0-beta.26 stay valid" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // From a program that `ztcl build` of v1.0.0-beta.26 made.
    const m = try Manifest.parse(a, "script main.tcl\nallow file,channels\nread_only /usr,/etc\nwrite /tmp\ntcl 8.6\nlimits --threads 2\n");
    try std.testing.expectEqualStrings("file,channels", m.allow);
    try std.testing.expectEqualStrings("/usr,/etc", m.read_only);
    try std.testing.expectEqualStrings("/tmp", m.writable);
    try std.testing.expectEqualStrings("--threads 2", m.limits);
    try std.testing.expectEqual(TclVersion.v8_6, m.tcl);
    // The two forms of `ztk bundle` of v1.0.0-beta.26: a program with
    // commands in Rust, and an app of the Raspberry Pi, with an empty
    // `allow` and the line `ztk`.
    const k = try Manifest.parse(a, "script ext/load.tcl\nscript main.tcl\nallow file,socket\nroot /srv\ntcl 8.6\nlimits --threads 2\n");
    try std.testing.expectEqual(@as(usize, 2), k.scripts.len);
    try std.testing.expectEqualStrings("file,socket", k.allow);
    try std.testing.expectEqualStrings("/srv", k.root.?);
    const pi = try Manifest.parse(a, "script main.tcl\nallow \nztk\n");
    try std.testing.expectEqualStrings("main.tcl", pi.scripts[0]);
    try std.testing.expectEqualStrings("", pi.allow);
}

test "buildnative: the exec_env line of v1.0.0-beta.28 has each name" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // `ztcl build` of v1.0.0-beta.28 wrote the names of the key on one
    // line, with spaces between them (ztcl#1372).
    const m = try Manifest.parse(a, "script main.tcl\nallow exec\nexec_env PATH HOME\n");
    try std.testing.expectEqual(@as(usize, 2), m.exec_env.?.len);
    try std.testing.expectEqualStrings("PATH", m.exec_env.?[0]);
    try std.testing.expectEqualStrings("HOME", m.exec_env.?[1]);
    const pairs = [_][:0]const u8{ "HOME=/h", "LANG=C", "PATH=/bin" };
    const env = try listedEnv(a, &pairs, m.exec_env.?);
    try std.testing.expectEqual(@as(usize, 2), env.len);
    try std.testing.expectEqualStrings("PATH=/bin", env[0]);
    try std.testing.expectEqualStrings("HOME=/h", env[1]);
    // The empty line of that release is a list with no name.
    try std.testing.expectEqual(@as(usize, 0), (try Manifest.parse(a, "script main.tcl\nexec_env \n")).exec_env.?.len);
    // A value with a space stays one word.
    const v = try Manifest.parse(a, "script main.tcl\nexec_env PATH\nexec_env A=b c\n");
    try std.testing.expectEqual(@as(usize, 2), v.exec_env.?.len);
    try std.testing.expectEqualStrings("A=b c", v.exec_env.?[1]);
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
    const manifest: Manifest = .{ .scripts = &.{ "main.tcl", "lib/util.tcl" }, .allow = "file,channels", .jit = false, .tcl = .v8_6, .net = "any", .exec_timeout = 500, .exec_env = &.{"PATH=/bin"} };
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
    try std.testing.expectEqualStrings("tcl 8.6\nallow file,channels\njit off\nnet any\nexec_timeout 500\nexec_env PATH=/bin\nscript main.tcl\nscript lib/util.tcl\n", try describeProgram(a, program));
    // A payload that is not a zip.
    const bad = try bundle(a, &bin, "PAYLOAD", "t", &.{});
    try std.testing.expectError(error.BadPayload, describeProgram(a, bad));
}

test "buildnative: ztcl version -m writes no code of a terminal" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The codes move the cursor up and clear the lines below it, so the
    // next text is in the place of the line `allow`.
    const up = "\x1b[9A\x1b[0J";
    const manifest: Manifest = .{
        .scripts = &.{"main.tcl" ++ up},
        .allow = "exec,file",
        .root = "/r\x07",
        .net = "allow=" ++ up ++ "x.example:1",
        .exec_env = &.{ "A=" ++ up ++ "allow (none)", "B=\xc2\x9b2K\x7f" },
    };
    const payload = try @import("../zipwrite.zig").write(a, &.{.{ .name = manifest_name, .data = try manifest.write(a) }}, false);
    var bin: [200]u8 = @splat(0);
    @memcpy(bin[0..4], "\x7fELF");
    const m = marker();
    @memcpy(bin[100..116], &m);
    const text = try describeProgram(a, try bundle(a, &bin, payload, "t", &.{}));
    // No C0 control but the line ends, no DEL, and no C1 control.
    for (text) |c| try std.testing.expect(c == '\n' or (c >= 0x20 and c != 0x7f));
    try std.testing.expect(std.mem.indexOf(u8, text, "\xc2\x9b") == null);
    const want = try std.fmt.allocPrint(a, "tcl {s}\nallow exec,file\njit on\nroot /r\nnet allow=[9A[0Jx.example:1\nexec_env A=[9A[0Jallow (none)\nexec_env B=2K\nscript main.tcl[9A[0J\n", .{TclVersion.host_default.version()});
    try std.testing.expectEqualStrings(want, text);
}
