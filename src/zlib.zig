//! The `zlib` command of Tcl 8.6: compress and decompress data in the
//! raw deflate form (RFC 1951), the zlib form (RFC 1950), and the gzip
//! form (RFC 1952), and the checksums CRC-32 and Adler-32.
//!
//! The compressor is the one of the Zig standard library
//! (`std.compress.flate.Compress`) in the raw form; this file writes the
//! header and the trailer of the zlib and gzip forms itself. Level 0
//! writes stored blocks. The decompressor is `inflate.zig`, which checks
//! each read and gives an error on bad input, where the decoder of the
//! standard library can panic. Its output buffer has a fixed size: the
//! first size is four times the input (or `bufferSize`), and on
//! `error.TooLong` the decode starts again with twice the size. The
//! memory limit of the interpreter stops a decode that grows too far.
//!
//! The command reaches nothing outside the interpreter, so it needs no
//! capability. Each call costs one compute unit for each 256 bytes of
//! input and output. `zlib push` and `zlib stream` (the transforms of
//! channels) are not here yet.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("interp.zig");
const value = @import("value.zig");
const more = @import("more.zig");
const inflate = @import("inflate");
const flate = std.compress.flate;

const Interp = interp.Interp;
const Value = interp.Value;
const Cmd = interp.Cmd;
const Error = interp.Error;

const data_code = "TCL ZLIB DATA";
const usage = "zlib option data ?...?";
const subs = [_][]const u8{ "adler32", "compress", "crc32", "decompress", "deflate", "gunzip", "gzip", "inflate", "push", "stream" };

pub fn cmdZlib(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("zlib command arg ?...?");
    const name = try it.str(argv[1]);
    const sub = for (subs) |s| {
        if (std.mem.eql(u8, s, name)) break s;
    } else return it.failCode("TCL LOOKUP INDEX command", "bad command \"{s}\": must be adler32, compress, crc32, decompress, deflate, gunzip, gzip, inflate, push, or stream", .{name});
    const args = argv[2..];
    if (std.mem.eql(u8, sub, "adler32") or std.mem.eql(u8, sub, "crc32")) {
        if (args.len < 1 or args.len > 2) return if (sub[0] == 'a') it.wrongArgs("zlib adler32 data ?startValue?") else it.wrongArgs("zlib crc32 data ?startValue?");
        const data = try bytesOf(it, args[0]);
        try charge(it, data.len);
        const start: ?u32 = if (args.len == 2) @truncate(@as(u64, @bitCast(try it.int(args[1])))) else null;
        const sum = if (sub[0] == 'a') adler32(start orelse 1, data) else crc32(start orelse 0, data);
        return .{ .int = sum };
    }
    if (std.mem.eql(u8, sub, "compress") or std.mem.eql(u8, sub, "deflate")) {
        if (args.len < 1 or args.len > 2) return if (sub[0] == 'c') it.wrongArgs("zlib compress data ?level?") else it.wrongArgs("zlib deflate data ?level?");
        const level = if (args.len == 2) try levelOf(it, args[1]) else 6;
        const data = try bytesOf(it, args[0]);
        return out(it, try pack(it, data, level, if (sub[0] == 'c') .zlib else .raw, .{}));
    }
    if (std.mem.eql(u8, sub, "gzip")) {
        if (args.len < 1 or (args.len - 1) % 2 != 0) return it.wrongArgs("zlib gzip data ?-level level? ?-header header?");
        var level: u4 = 6;
        var head: GzipHead = .{};
        var i: usize = 1;
        while (i < args.len) : (i += 2) {
            const opt = try it.str(args[i]);
            if (std.mem.eql(u8, opt, "-level")) {
                level = try levelOf(it, args[i + 1]);
            } else if (std.mem.eql(u8, opt, "-header")) {
                const items = try it.list(args[i + 1]);
                if (items.len % 2 != 0) return it.fail("missing value to go with key", .{});
                var k: usize = 0;
                while (k < items.len) : (k += 2) {
                    const key = try it.str(items[k]);
                    if (std.mem.eql(u8, key, "filename")) head.name = try bytesOf(it, items[k + 1]);
                    if (std.mem.eql(u8, key, "comment")) head.comment = try bytesOf(it, items[k + 1]);
                    if (std.mem.eql(u8, key, "time")) head.time = @truncate(@as(u64, @bitCast(try it.int(items[k + 1]))));
                }
            } else return it.failWords(&.{ "TCL", "LOOKUP", "INDEX", "option", opt }, "bad option \"{s}\": must be -header or -level", .{opt});
        }
        const data = try bytesOf(it, args[0]);
        return out(it, try pack(it, data, level, .gzip, head));
    }
    if (std.mem.eql(u8, sub, "decompress") or std.mem.eql(u8, sub, "inflate")) {
        if (args.len < 1 or args.len > 2) return if (sub[0] == 'd') it.wrongArgs("zlib decompress data ?bufferSize?") else it.wrongArgs("zlib inflate data ?bufferSize?");
        const size: ?usize = if (args.len == 2) try sizeOf(it, args[1]) else null;
        const data = try bytesOf(it, args[0]);
        if (sub[0] == 'i') return out(it, (try unpack(it, data, size)).bytes);
        // The zlib form: a header of 2 bytes, the raw data, and the
        // Adler-32 of the output, big-endian.
        if (data.len < 2 or data[0] & 0x0f != 8 or data[0] >> 4 > 7 or (@as(u16, data[0]) << 8 | data[1]) % 31 != 0)
            return it.failCode(data_code, "incorrect header check", .{});
        if (data[1] & 0x20 != 0) return it.failCode(data_code, "need dictionary", .{});
        const r = try unpack(it, data[2..], size);
        const end = 2 + r.used;
        if (data.len - end < 4) return it.failCode(data_code, "unexpected end of data", .{});
        if (std.mem.readInt(u32, data[end..][0..4], .big) != adler32(1, r.bytes)) return it.failCode(data_code, "incorrect data check", .{});
        return out(it, r.bytes);
    }
    if (std.mem.eql(u8, sub, "gunzip")) {
        if (args.len != 1 and args.len != 3) return it.wrongArgs("zlib gunzip data ?-headerVar varName?");
        var head_var: ?[]const u8 = null;
        if (args.len == 3) {
            const opt = try it.str(args[1]);
            // Tcl accepts each prefix of the option, such as -header.
            if (opt.len < 2 or !std.mem.startsWith(u8, "-headerVar", opt)) return it.failWords(&.{ "TCL", "LOOKUP", "INDEX", "option", opt }, "bad option \"{s}\": must be -headerVar", .{opt});
            head_var = try it.str(args[2]);
        }
        const data = try bytesOf(it, args[0]);
        const g = try gunzip(it, data);
        if (head_var) |v| try it.setVar(v, g.head);
        return out(it, g.bytes);
    }
    return it.failCode("TCL ZLIB UNSUPPORTED", "zlib {s} is not supported yet: use zlib compress, deflate, or gzip on the whole data", .{sub});
}

/// The command `zlib::pkgconfig`: `list` gives the keys, `get KEY` the value.
pub fn cmdPkgconfig(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2 or argv.len > 3) return it.wrongArgs("zlib::pkgconfig subcommand ?arg?");
    const sub = try it.str(argv[1]);
    // Tcl accepts a unique prefix (Tcl_GetIndexFromObj in tclConfig.c, QueryConfigObjCmd).
    const is_list = sub.len > 0 and std.mem.startsWith(u8, "list", sub);
    const is_get = sub.len > 0 and std.mem.startsWith(u8, "get", sub);
    if (is_list) {
        if (argv.len != 2) return it.wrongArgs("zlib::pkgconfig list");
        return .{ .str = "zlibVersion" };
    }
    if (is_get) {
        if (argv.len != 3) return it.wrongArgs("zlib::pkgconfig get key");
        const key = try it.str(argv[2]);
        if (std.mem.eql(u8, key, "zlibVersion")) return .{ .str = "1.3.1" };
        // Tcl: tclConfig.c, QueryConfigObjCmd.
        return it.failWords(&.{ "TCL", "LOOKUP", "CONFIG", key }, "key not known", .{});
    }
    // An empty word matches both names, so Tcl_GetIndexFromObj says "ambiguous".
    return it.failWords(&.{ "TCL", "LOOKUP", "INDEX", "subcommand", sub }, "{s} subcommand \"{s}\": must be get or list", .{ if (sub.len == 0) "ambiguous" else "bad", sub });
}

/// The bytes of a value: a byte array as it is, or a string with one
/// byte for each character below 256.
fn bytesOf(it: *Interp, v: Value) Error![]const u8 {
    if (v == .bytes) return v.bytes.data;
    return more.toBytes(it, try it.str(v));
}

fn out(it: *Interp, data: []const u8) Error!Value {
    try charge(it, data.len);
    return try value.newBytes(it.alloc(), data);
}

fn charge(it: *Interp, n: usize) Error!void {
    try it.spendUnits(n / 256 + 1);
}

fn levelOf(it: *Interp, v: Value) Error!u4 {
    const n = try it.int(v);
    if (n < 0 or n > 9) return it.fail("level must be 0 to 9", .{});
    return @intCast(n);
}

fn sizeOf(it: *Interp, v: Value) Error!usize {
    const n = try it.int(v);
    if (n < 16 or n > 65536) return it.fail("buffer size must be 16 to 65536", .{});
    return @intCast(n);
}

pub fn adler32(start: u32, data: []const u8) u32 {
    return std.hash.Adler32.permute(start, data);
}

pub fn crc32(start: u32, data: []const u8) u32 {
    var c: std.hash.Crc32 = .{ .crc = start ^ 0xffff_ffff };
    c.update(data);
    return c.final();
}

const GzipHead = struct {
    name: ?[]const u8 = null,
    comment: ?[]const u8 = null,
    time: u32 = 0,
};

/// The compressed form of `data` in `container`.
fn pack(it: *Interp, data: []const u8, level: u4, container: flate.Container, head: GzipHead) Error![]const u8 {
    try charge(it, data.len);
    const a = it.alloc();
    var w: std.Io.Writer.Allocating = std.Io.Writer.Allocating.initCapacity(a, data.len / 2 + 64) catch return error.OutOfMemory;
    errdefer w.deinit();
    const ww = &w.writer;
    switch (container) {
        .zlib => {
            // CMF: deflate with a window of 32 KiB. FLG: the level and
            // the check bits.
            const lvl: u8 = if (level < 2) 0 else if (level < 6) 1 else if (level == 6) 2 else 3;
            const cmf: u16 = 0x78;
            var flg: u16 = @as(u16, lvl) << 6;
            flg += 31 - ((cmf << 8 | flg) % 31);
            ww.writeAll(&.{ @intCast(cmf), @intCast(flg) }) catch return error.OutOfMemory;
        },
        .gzip => {
            var flags: u8 = 0;
            if (head.name != null) flags |= 8;
            if (head.comment != null) flags |= 16;
            var t: [4]u8 = undefined;
            std.mem.writeInt(u32, &t, head.time, .little);
            const xfl: u8 = if (level == 9) 2 else if (level == 1) 4 else 0;
            ww.writeAll(&.{ 0x1f, 0x8b, 8, flags, t[0], t[1], t[2], t[3], xfl, 255 }) catch return error.OutOfMemory;
            if (head.name) |n| ww.writeAll(n) catch return error.OutOfMemory;
            if (head.name != null) ww.writeByte(0) catch return error.OutOfMemory;
            if (head.comment) |c| ww.writeAll(c) catch return error.OutOfMemory;
            if (head.comment != null) ww.writeByte(0) catch return error.OutOfMemory;
        },
        .raw => {},
    }
    if (level == 0) {
        storedBlocks(ww, data) catch return error.OutOfMemory;
    } else {
        const opts: flate.Compress.Options = switch (level) {
            1 => .level_1,
            2 => .level_2,
            3 => .level_3,
            4 => .level_4,
            5 => .level_5,
            6 => .level_6,
            7 => .level_7,
            8 => .level_8,
            else => .level_9,
        };
        const window = try a.alloc(u8, flate.max_window_len);
        defer a.free(window);
        var c = flate.Compress.init(ww, window, .raw, opts) catch return error.OutOfMemory;
        c.writer.writeAll(data) catch return error.OutOfMemory;
        c.finish() catch return error.OutOfMemory;
    }
    switch (container) {
        .zlib => {
            var s: [4]u8 = undefined;
            std.mem.writeInt(u32, &s, adler32(1, data), .big);
            ww.writeAll(&s) catch return error.OutOfMemory;
        },
        .gzip => {
            var s: [8]u8 = undefined;
            std.mem.writeInt(u32, s[0..4], crc32(0, data), .little);
            std.mem.writeInt(u32, s[4..8], @truncate(data.len), .little);
            ww.writeAll(&s) catch return error.OutOfMemory;
        },
        .raw => {},
    }
    return w.toOwnedSlice() catch error.OutOfMemory;
}

/// Raw deflate data of stored blocks only: level 0.
fn storedBlocks(w: *std.Io.Writer, data: []const u8) std.Io.Writer.Error!void {
    var rest = data;
    while (true) {
        const n: u16 = @intCast(@min(rest.len, 65535));
        const last = rest.len <= 65535;
        try w.writeByte(if (last) 1 else 0);
        var hdr: [4]u8 = undefined;
        std.mem.writeInt(u16, hdr[0..2], n, .little);
        std.mem.writeInt(u16, hdr[2..4], ~n, .little);
        try w.writeAll(&hdr);
        try w.writeAll(rest[0..n]);
        rest = rest[n..];
        if (last) return;
    }
}

const Unpacked = struct { bytes: []const u8, used: usize };

/// Decodes the raw deflate data at the start of `data`. Gives the output
/// and the count of input bytes that the data used.
fn unpack(it: *Interp, data: []const u8, size: ?usize) Error!Unpacked {
    try charge(it, data.len);
    const a = it.alloc();
    var cap: usize = size orelse @max(data.len * 4, 1024);
    while (true) {
        const buf = try a.alloc(u8, cap);
        const r = inflate.inflateUsed(buf, data) catch |e| {
            a.free(buf);
            switch (e) {
                error.TooLong => {
                    try charge(it, cap);
                    cap *= 2;
                    continue;
                },
                error.BadData => return it.failCode(data_code, "invalid compressed data", .{}),
            }
        };
        return .{ .bytes = buf[0..r[0]], .used = r[1] };
    }
}

const Gunzipped = struct { bytes: []const u8, head: Value };

fn gunzip(it: *Interp, data: []const u8) Error!Gunzipped {
    const bad = "incorrect header check";
    if (data.len < 10 or data[0] != 0x1f or data[1] != 0x8b or data[2] != 8) return it.failCode(data_code, bad, .{});
    const flags = data[3];
    var p: usize = 10;
    if (flags & 4 != 0) {
        if (data.len < p + 2) return it.failCode(data_code, bad, .{});
        p += 2 + std.mem.readInt(u16, data[p..][0..2], .little);
    }
    var name: ?[]const u8 = null;
    var comment: ?[]const u8 = null;
    inline for (.{ 8, 16 }) |bit| {
        if (flags & bit != 0) {
            if (p > data.len) return it.failCode(data_code, bad, .{});
            const z = std.mem.indexOfScalarPos(u8, data, p, 0) orelse return it.failCode(data_code, bad, .{});
            if (bit == 8) name = data[p..z] else comment = data[p..z];
            p = z + 1;
        }
    }
    if (flags & 2 != 0) p += 2;
    if (p > data.len) return it.failCode(data_code, bad, .{});
    const r = try unpack(it, data[p..], null);
    const end = p + r.used;
    if (data.len - end < 8) return it.failCode(data_code, "unexpected end of data", .{});
    const crc = std.mem.readInt(u32, data[end..][0..4], .little);
    if (crc != crc32(0, r.bytes)) return it.failCode(data_code, "incorrect data check", .{});
    if (std.mem.readInt(u32, data[end + 4 ..][0..4], .little) != @as(u32, @truncate(r.bytes.len))) return it.failCode(data_code, "incorrect length check", .{});
    const a = it.alloc();
    var items: std.ArrayList(Value) = .empty;
    try items.appendSlice(a, &.{ .{ .str = "crc" }, .{ .int = crc } });
    if (comment) |c| try items.appendSlice(a, &.{ .{ .str = "comment" }, try value.newBytes(a, c) });
    if (name) |n| try items.appendSlice(a, &.{ .{ .str = "filename" }, try value.newBytes(a, n) });
    try items.appendSlice(a, &.{
        .{ .str = "os" },   .{ .int = data[9] },
        .{ .str = "size" }, .{ .int = @intCast(r.bytes.len) },
        .{ .str = "time" }, .{ .int = std.mem.readInt(u32, data[4..8], .little) },
        .{ .str = "type" }, .{ .str = "binary" },
    });
    return .{ .bytes = r.bytes, .head = try value.newList(a, items.items) };
}

test "zlib: crc32 and adler32 of known values" {
    try std.testing.expectEqual(@as(u32, 0x352441c2), crc32(0, "abc"));
    try std.testing.expectEqual(@as(u32, 0x024d0127), adler32(1, "abc"));
    // A start value continues a checksum.
    try std.testing.expectEqual(crc32(0, "abcdef"), crc32(crc32(0, "abc"), "def"));
    try std.testing.expectEqual(adler32(1, "abcdef"), adler32(adler32(1, "abc"), "def"));
}

fn evalOk(script: []const u8) ![]const u8 {
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const v = it.eval(script) catch |e| {
        std.debug.print("script: {s}\nerror: {s}\n", .{ script, it.str(it.result) catch "" });
        return e;
    };
    return try std.testing.allocator.dupe(u8, try it.str(v));
}

test "zlib: each form gives the data back, at each level" {
    const got = try evalOk(
        \\set data [string repeat "line of text 0123456789\n" 500][binary format c* {0 1 2 255 254}]
        \\set out {}
        \\foreach level {0 1 6 9} {
        \\    lappend out [expr {[zlib decompress [zlib compress $data $level]] eq $data}]
        \\    lappend out [expr {[zlib inflate [zlib deflate $data $level]] eq $data}]
        \\    lappend out [expr {[zlib gunzip [zlib gzip $data -level $level]] eq $data}]
        \\}
        \\lappend out [expr {[string length [zlib compress $data 9]] < [string length $data] / 10}]
        \\lappend out [zlib decompress [zlib compress ""]] [zlib crc32 abc] [zlib adler32 abc]
        \\set out
    );
    defer std.testing.allocator.free(got);
    try std.testing.expectEqualStrings("1 1 1 1 1 1 1 1 1 1 1 1 1 {} 891568578 38600999", got);
}

test "zlib: bad data and the header of gzip" {
    const got = try evalOk(
        \\set out {}
        \\lappend out [catch {zlib decompress abcdef} e] $e $::errorCode
        \\set c [zlib compress hello]
        \\lappend out [catch {zlib decompress [string range $c 0 end-1]} e] $e
        \\lappend out [catch {zlib inflate \xff\xff\xff} e] $e
        \\set g [zlib gzip hi -header {filename a.txt comment note time 7}]
        \\lappend out [zlib gunzip $g -headerVar h] [dict get $h filename] [dict get $h comment] [dict get $h time] [dict get $h size]
        \\lappend out [catch {zlib compress x 10} e] $e
        \\set out
    );
    defer std.testing.allocator.free(got);
    try std.testing.expectEqualStrings("1 {incorrect header check} {TCL ZLIB DATA} 1 {unexpected end of data} 1 {invalid compressed data} hi a.txt note 7 2 1 {level must be 0 to 9}", got);
}
