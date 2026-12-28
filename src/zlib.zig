//! The `zlib` command of Tcl 8.6: compress and decompress data in the
//! raw deflate form (RFC 1951), the zlib form (RFC 1950), and the gzip
//! form (RFC 1952), and the checksums CRC-32 and Adler-32.
//!
//! The compressor is `deflate.zig`, which gives the bytes of zlib at each
//! level; this file writes the header and the trailer of the zlib and
//! gzip forms itself. The decompressor is `inflate.zig`, which checks
//! each read and gives an error on bad input, where the decoder of the
//! standard library can panic. Its output buffer has a fixed size: the
//! first size is four times the input (or `bufferSize`), and on
//! `error.TooLong` the decode starts again with twice the size. The
//! memory limit of the interpreter stops a decode that grows too far.
//!
//! The command reaches nothing outside the interpreter, so it needs no
//! capability. Each call costs one compute unit for each 256 bytes of
//! input and output. A compress stream keeps its compressor from put to
//! put, as zlib does; a decompress stream keeps the input in memory and
//! decodes the whole input that it holds.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const moremod = @import("more.zig");
const inflate = @import("inflate");
const flate = std.compress.flate;
const deflate = @import("deflate.zig");

const Interp = interp.Interp;
const Value = interp.Value;
const Cmd = interp.Cmd;
const Error = interp.Error;

const data_code = "TCL ZLIB DATA";
const usage = "zlib option data ?...?";
const subs = [_][]const u8{ "adler32", "compress", "crc32", "decompress", "deflate", "gunzip", "gzip", "inflate", "push", "stream" };

pub fn cmdZlib(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2) return if (it.tcl9()) it.wrongArgs("zlib subcommand ?arg ...?") else it.wrongArgs("zlib command arg ?...?");
    var name = try it.str(argv[1]);
    // Tcl 9.1 makes `zlib` an ensemble: a unique prefix of a name works.
    if (it.tcl9()) {
        const Sub = enum { adler32, compress, crc32, decompress, deflate, gunzip, gzip, inflate, push, stream };
        name = @tagName(try @import("tcl9.zig").pick(it, Sub, name, .{ .code = "TCL LOOKUP SUBCOMMAND" }));
    }
    const sub = for (subs) |s| {
        if (std.mem.eql(u8, s, name)) break s;
    } else return it.failCode("TCL LOOKUP INDEX command", "bad command \"{s}\": must be adler32, compress, crc32, decompress, deflate, gunzip, gzip, inflate, push, or stream", .{name});
    const args = argv[2..];
    if (std.mem.eql(u8, sub, "adler32") or std.mem.eql(u8, sub, "crc32")) {
        if (args.len < 1 or args.len > 2) return if (sub[0] == 'a') it.wrongArgs("zlib adler32 data ?startValue?") else it.wrongArgs("zlib crc32 data ?startValue?");
        const data = try bytesOf(it, args[0]);
        try charge(it, data.len);
        const start: ?u32 = if (args.len == 2) @bitCast(try it.cInt(args[1])) else null;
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
        var head_value: ?Value = null;
        var i: usize = 1;
        while (i < args.len) : (i += 2) switch (try pickWord(it, &.{ "-header", "-level" }, "option", try it.str(args[i]))) {
            0 => head_value = args[i + 1],
            else => level = try levelOf(it, args[i + 1]),
        };
        if (head_value) |v| try parseHeader(it, v, &head);
        const data = try bytesOf(it, args[0]);
        return out(it, try pack(it, data, level, .gzip, head));
    }
    if (std.mem.eql(u8, sub, "decompress") or std.mem.eql(u8, sub, "inflate")) {
        if (args.len < 1 or args.len > 2) return if (sub[0] == 'd') it.wrongArgs("zlib decompress data ?bufferSize?") else it.wrongArgs("zlib inflate data ?bufferSize?");
        const size: ?usize = if (args.len == 2) try sizeOf(it, args[1]) else null;
        const data = try padded(it, try bytesOf(it, args[0]));
        cut = false;
        if (sub[0] == 'i') return out(it, (unpack(it, data, size, null) catch |e| return oneShotErr(it, e)).bytes);
        return out(it, zlibDecode(it, data, size, null) catch |e| return oneShotErr(it, e));
    }
    if (std.mem.eql(u8, sub, "gunzip")) {
        // Tcl 8.6 takes one option, and Tcl 9.1 takes each one.
        if (args.len % 2 != 1 or (args.len > 3 and !it.tcl9())) return it.wrongArgs("zlib gunzip data ?-headerVar varName?");
        var head_var: ?[]const u8 = null;
        var i: usize = 1;
        while (i < args.len) : (i += 2) switch (try pickWord(it, &.{ "-buffersize", "-headerVar" }, "option", try it.str(args[i]))) {
            // The size is a hint for the first buffer. The output is the
            // same with each size, so it is checked and not used.
            0 => _ = try sizeOf(it, args[i + 1]),
            else => head_var = try it.str(args[i + 1]),
        };
        const data = try padded(it, try bytesOf(it, args[0]));
        cut = false;
        const g = gunzip(it, data, null) catch |e| return oneShotErr(it, e);
        if (head_var) |v| try it.setVar(v, g.head);
        return out(it, g.bytes);
    }
    if (std.mem.eql(u8, sub, "stream")) return newStream(it, args);
    return pushCmd(it, args);
}

/// The index of the name of `names` that `word` is or starts. An error
/// says `what`, such as "option". An empty word is no prefix.
fn pickWord(it: *Interp, names: []const []const u8, what: []const u8, word: []const u8) Error!usize {
    var hits: usize = 0;
    var found: usize = 0;
    for (names, 0..) |n, i| {
        if (std.mem.eql(u8, n, word)) return i;
        if (!std.mem.startsWith(u8, n, word)) continue;
        hits += 1;
        found = i;
    }
    if (hits == 1 and word.len > 0) return found;
    const a = it.alloc();
    var text: std.ArrayList(u8) = .empty;
    for (names, 0..) |n, i| {
        if (i > 0) try text.appendSlice(a, if (i + 1 < names.len) ", " else if (names.len == 2) " or " else ", or ");
        try text.appendSlice(a, n);
    }
    return it.failWords(&.{ "TCL", "LOOKUP", "INDEX", what, word }, "{s} {s} \"{s}\": {s}{s}", .{
        if (hits > 1) "ambiguous" else "bad",
        what,
        word,
        if (names.len == 0) "no valid options" else "must be ",
        text.items,
    });
}

const mode_names = [_][]const u8{ "compress", "decompress", "deflate", "gunzip", "gzip", "inflate" };

fn modeOf(it: *Interp, v: Value) Error!Mode {
    return @fromBackingInt(@intCast(try pickWord(it, &mode_names, "mode", try it.str(v))));
}

/// True when the last error of `zlib inflate`, `zlib decompress`, or
/// `zlib gunzip` comes from input that ends too soon.
threadlocal var cut: bool = false;

/// Gives the error of input that ends too soon, with no stream to wait.
fn cutFail(it: *Interp) Error {
    cut = true;
    return it.failCode(data_code, "unexpected end of data", .{});
}

/// Gives the input of a decode command with one zero byte at the end.
/// Tcl: tclZlib.c, Tcl_ZlibInflate gives zlib one byte more than the
/// data ("zlib can over-request input"). That byte is zero, so a cut
/// trailer can still decode or fail its check.
fn padded(it: *Interp, data: []const u8) Error![]const u8 {
    const buf = try it.alloc().alloc(u8, data.len + 1);
    @memcpy(buf[0..data.len], data);
    buf[data.len] = 0;
    return buf;
}

/// Gives the error of a decode command as Tcl does. Tcl: tclZlib.c,
/// Tcl_ZlibInflate and ConvertError: input that ends too soon gives
/// Z_STREAM_ERROR ("stream error"), and other bad data gives Z_DATA_ERROR
/// ("data error"). The messages of zlib go only to a channel of
/// `zlib push`.
fn oneShotErr(it: *Interp, e: Error) Error {
    if (e != error.TclError or it.err.code != .str or !std.mem.eql(u8, it.err.code.str, data_code)) return e;
    if (cut) return it.failCode("TCL ZLIB STREAM", "stream error", .{});
    return it.failCode(data_code, "data error", .{});
}

/// The data of the zlib form: a header of 2 bytes, the raw data, and the
/// Adler-32 of the output, big-endian.
/// `more`, when it is not null, is for a stream: input that ends inside the
/// data sets it and gives an empty result, and the caller waits for more
/// input. Each other error is real and goes up at once.
fn zlibDecode(it: *Interp, data: []const u8, size: ?usize, more: ?*More) Error![]const u8 {
    if (more != null and data.len < 2 and (data.len == 0 or (data[0] & 0x0f == 8 and data[0] >> 4 <= 7))) {
        more.?.set = true;
        return "";
    }
    if (data.len < 2 and more == null) return cutFail(it);
    if (data.len < 2 or data[0] & 0x0f != 8 or data[0] >> 4 > 7 or (@as(u16, data[0]) << 8 | data[1]) % 31 != 0)
        return it.failCode(data_code, "incorrect header check", .{});
    // FDICT: the Adler-32 of the dictionary follows the header.
    var head: usize = 2;
    if (data[1] & 0x20 != 0) {
        if (data.len < 6) {
            if (more) |m| {
                m.set = true;
                return "";
            }
            return cutFail(it);
        }
        const id = std.mem.readInt(u32, data[2..6], .big);
        if (dict_now.len == 0 or adler32(1, dict_now) != id) {
            // The words of the error code outlive this frame, so the
            // number goes in memory of the interp, not on the stack.
            const text = try std.fmt.allocPrint(it.alloc(), "{d}", .{id});
            return it.failWords(&.{ "TCL", "ZLIB", "NEED_DICT", text }, "need dictionary", .{});
        }
        head = 6;
    }
    const r = try unpack(it, data[head..], size, more);
    if (more) |m| if (m.set) return m.part;
    const end = head + r.used;
    if (data.len - end < 4 and more != null) {
        more.?.set = true;
        return r.bytes;
    }
    if (data.len - end < 4) return cutFail(it);
    if (std.mem.readInt(u32, data[end..][0..4], .big) != sumOf(.zlib, r.bytes)) return it.failCode(data_code, "incorrect data check", .{});
    used_now = end + 4;
    return r.bytes;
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
/// byte for each character below 256. Tcl 9.1 refuses a character above
/// U+00FF, as Tcl_GetBytesFromObj does (io-30).
fn bytesOf(it: *Interp, v: Value) Error![]const u8 {
    return moremod.bytesStrict(it, v);
}

fn out(it: *Interp, data: []const u8) Error!Value {
    try charge(it, data.len);
    return try value.newBytes(it.alloc(), data);
}

fn charge(it: *Interp, n: usize) Error!void {
    try it.spendUnits(n / 256 + 1);
}

fn levelOf(it: *Interp, v: Value) Error!u4 {
    const n = try it.cInt(v);
    if (n < 0 or n > 9) return it.failCode("TCL VALUE COMPRESSIONLEVEL", "level must be 0 to 9", .{});
    return @intCast(n);
}

fn sizeOf(it: *Interp, v: Value) Error!usize {
    const n = try it.int86(v);
    if (n < 16 or n > 65536) return it.failCode("TCL VALUE BUFFERSIZE", "buffer size must be 16 to 65536", .{});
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

/// The gzip header of a dict: `filename`, `comment`, and `time`. Each text is
/// below 256 bytes and has no character above 0xFF (tclZlib.c, GenerateHeader).
fn parseHeader(it: *Interp, v: Value, head: *GzipHead) Error!void {
    const items = try it.list(v);
    if (items.len % 2 != 0) return it.failCode("TCL VALUE DICTIONARY", "missing value to go with key", .{});
    var k: usize = 0;
    while (k < items.len) : (k += 2) {
        const key = try it.str(items[k]);
        const is_name = std.mem.eql(u8, key, "filename");
        if (is_name or std.mem.eql(u8, key, "comment")) {
            const label: []const u8 = if (is_name) "Filename" else "Comment";
            if (items[k + 1] != .bytes) {
                var iter = std.unicode.Utf8View.initUnchecked(try it.str(items[k + 1])).iterator();
                while (iter.nextCodepoint()) |cp| {
                    if (cp > 0xff) return it.fail("{s} contains characters > 0xFF", .{label});
                }
            }
            const b = try bytesOf(it, items[k + 1]);
            if (b.len >= 256) return it.fail("{s} too large for zip", .{label});
            if (is_name) head.name = b else head.comment = b;
        } else if (std.mem.eql(u8, key, "time")) {
            head.time = @truncate(@as(u64, @bitCast(try it.int(items[k + 1]))));
        } else if (std.mem.eql(u8, key, "os")) {
            head.os = @truncate(@as(u32, @bitCast(try it.cInt(items[k + 1]))));
        } else if (std.mem.eql(u8, key, "type")) {
            const t = try it.str(items[k + 1]);
            if (std.mem.eql(u8, t, "text")) {
                head.text = true;
            } else if (!std.mem.eql(u8, t, "binary")) return it.failWords(&.{ "TCL", "LOOKUP", "INDEX", "type", t }, "bad type \"{s}\": must be binary or text", .{t});
        } else if (std.mem.eql(u8, key, "crc")) {
            head.hcrc = try @import("expr.zig").truthy(it, items[k + 1]);
        }
    }
    head.given = true;
}

pub const GzipHead = struct {
    name: ?[]const u8 = null,
    comment: ?[]const u8 = null,
    time: u32 = 0,
    /// True when the script gave a header: zlib then writes its OS byte
    /// (0 by default), else `default_os`.
    given: bool = false,
    os: u8 = 0,
    text: bool = false,
    /// The header ends with the low 16 bits of its CRC-32.
    hcrc: bool = false,
};

/// The OS byte of a gzip header with no -header os: the OS_CODE of libz
/// for the build target, as the tclsh of that host writes it.
const default_os: u8 = switch (@import("builtin").os.tag) {
    .macos, .ios, .tvos, .watchos, .visionos => 19,
    .windows => 10,
    else => 3,
};

/// The compressed form of `data` in `container`.
fn pack(it: *Interp, data: []const u8, level: u4, container: flate.Container, head: GzipHead) Error![]const u8 {
    try charge(it, data.len);
    const a = it.alloc();
    var w: std.Io.Writer.Allocating = std.Io.Writer.Allocating.initCapacity(a, data.len / 2 + 64) catch return error.OutOfMemory;
    errdefer w.deinit();
    const ww = &w.writer;
    try writeHead(ww, container, level, head);
    const d = try newDeflate(it, level, container);
    defer d.destroy();
    try deflateRaw(it, ww, d, data, .finish, null);
    try writeTail(ww, container, switch (container) {
        .zlib => adler32(1, data),
        .gzip => crc32(0, data),
        .raw => 0,
    }, data.len);
    return w.toOwnedSlice() catch error.OutOfMemory;
}

/// The header of the zlib or gzip form.
fn writeHead(ww: *std.Io.Writer, container: flate.Container, level: u4, head: GzipHead) Error!void {
    switch (container) {
        .zlib => {
            // CMF: deflate with a window of 32 KiB. FLG: the level and
            // the check bits.
            const lvl: u8 = if (level < 2) 0 else if (level < 6) 1 else if (level == 6) 2 else 3;
            const cmf: u16 = 0x78;
            var flg: u16 = @as(u16, lvl) << 6;
            if (dict_now.len > 0) flg |= 0x20;
            flg += 31 - ((cmf << 8 | flg) % 31);
            ww.writeAll(&.{ @intCast(cmf), @intCast(flg) }) catch return error.OutOfMemory;
            // FDICT: the Adler-32 of the dictionary, which the compressor
            // puts in its window before the data.
            if (dict_now.len > 0) {
                var id: [4]u8 = undefined;
                std.mem.writeInt(u32, &id, adler32(1, dict_now), .big);
                ww.writeAll(&id) catch return error.OutOfMemory;
            }
        },
        .gzip => {
            // zlib: deflate.c, deflate: the gzip header, with the fields of
            // deflateSetHeader when the script gave a header.
            var hb: [10]u8 = undefined;
            var flags: u8 = 0;
            if (head.text) flags |= 1;
            if (head.hcrc) flags |= 2;
            if (head.name != null) flags |= 8;
            if (head.comment != null) flags |= 16;
            var t: [4]u8 = undefined;
            std.mem.writeInt(u32, &t, head.time, .little);
            // XFL is 2 at level 9 and 4 below level 2.
            const xfl: u8 = if (level == 9) 2 else if (level < 2) 4 else 0;
            const os: u8 = if (head.given) head.os else default_os;
            hb = .{ 0x1f, 0x8b, 8, flags, t[0], t[1], t[2], t[3], xfl, os };
            var crc = crc32(0, &hb);
            ww.writeAll(&hb) catch return error.OutOfMemory;
            inline for (.{ head.name, head.comment }) |field| {
                if (field) |f| {
                    ww.writeAll(f) catch return error.OutOfMemory;
                    ww.writeByte(0) catch return error.OutOfMemory;
                    crc = crc32(crc, f);
                    crc = crc32(crc, "\x00");
                }
            }
            if (head.hcrc) {
                ww.writeAll(&.{ @truncate(crc), @truncate(crc >> 8) }) catch return error.OutOfMemory;
            }
        },
        .raw => {},
    }
}

/// A compressor at `level` with the preset dictionary of the stream at
/// work. zlib takes no dictionary in the gzip form.
fn newDeflate(it: *Interp, level: u4, container: flate.Container) Error!*deflate.Deflate {
    return deflate.Deflate.create(it.alloc(), level, if (container == .gzip) "" else dict_now);
}

/// Compresses `data` with `d` and writes the raw deflate bytes to `ww`.
/// `buf` is the size of the output buffer of each call of zlib, or null
/// for one that never fills (`deflate.Deflate.compress`).
fn deflateRaw(it: *Interp, ww: *std.Io.Writer, d: *deflate.Deflate, data: []const u8, flush: deflate.Flush, buf: ?u32) Error!void {
    const a = it.alloc();
    var o: std.ArrayList(u8) = .empty;
    defer o.deinit(a);
    try d.compress(&o, data, flush, buf);
    ww.writeAll(o.items) catch return error.OutOfMemory;
}

/// The trailer of the zlib or gzip form: the checksum of the data.
fn writeTail(ww: *std.Io.Writer, container: flate.Container, sum: u32, len: usize) Error!void {
    switch (container) {
        .zlib => {
            var s: [4]u8 = undefined;
            std.mem.writeInt(u32, &s, sum, .big);
            ww.writeAll(&s) catch return error.OutOfMemory;
        },
        .gzip => {
            var s: [8]u8 = undefined;
            std.mem.writeInt(u32, s[0..4], sum, .little);
            std.mem.writeInt(u32, s[4..8], @truncate(len), .little);
            ww.writeAll(&s) catch return error.OutOfMemory;
        },
        .raw => {},
    }
}

/// The state of a stream decode that ends inside the data: `set` is true,
/// and `part` holds the bytes that decode before the end. `full` is true
/// when the decode stopped at a full step and the input holds more blocks.
const More = struct { set: bool = false, full: bool = false, part: []const u8 = "" };

/// The output of one step of a stream decode. A stream gives a step to
/// the script before it decodes the next one (#2660).
const stream_step = 256 * 1024;

/// The preset dictionary of the stream at work (`Stream.dict`): the
/// header of the zlib form names it, and a decode starts with it as the
/// output before the data, so the data can copy from it.
threadlocal var dict_now: []const u8 = "";

/// The decompress stream at work: `unpack` goes on from its mark in
/// place of a decode of all of its input (#2533). The checksum and the
/// length of the trailer count from it too, so no decode of another
/// value may run while `pump` has it set.
threadlocal var stream_now: ?*Stream = null;

/// `unpack` for a stream: the decode goes on from the mark of the
/// stream, so each block of its input decodes one time. `data` starts
/// with the first byte of the input that no earlier call dropped, and
/// only grows. A call decodes one step of output.
fn unpackStream(it: *Interp, s: *Stream, data: []const u8, more: *More) Error!Unpacked {
    const a = it.alloc();
    s.body = @intFromPtr(data.ptr) - @intFromPtr(s.input.items.ptr);
    if (s.dec.items.len == 0 and s.mark.n == 0) {
        const d = dict_now;
        try s.dec.appendSlice(a, d);
        s.mark.n = d.len;
        s.keep = d.len;
        s.dec_dict = d;
    }
    if (!s.full) try charge(it, data.len -| s.mark.pos);
    const stop = s.mark.n + stream_step;
    while (true) {
        if (s.dec.capacity < s.mark.n + 1024) try s.dec.ensureTotalCapacity(a, @max(2 * s.dec.capacity, s.mark.n + std.math.clamp(data.len * 4, 1024, stream_step)));
        const room = s.dec.allocatedSlice();
        const r = inflate.inflateResume(room, data, &s.mark, stop);
        s.dec.items.len = r.n;
        const e = r.err orelse return .{ .bytes = s.dec.items[s.keep..], .used = r.used };
        switch (e) {
            error.TooLong => {
                try charge(it, s.dec.capacity);
                s.dec.items.len = s.mark.n;
                try s.dec.ensureTotalCapacity(a, 2 * s.dec.capacity);
            },
            error.Truncated, error.Full => {
                if (e == error.Full) try charge(it, stream_step);
                more.set = true;
                more.full = e == error.Full;
                more.part = s.dec.items[s.keep..];
                return .{ .bytes = more.part, .used = 0 };
            },
            error.BadData => return it.failCode(data_code, "{s}", .{if (it.tcl9()) inflate.msg else "invalid compressed data"}),
        }
    }
}

/// The checksum of all the output of a decode that ends with `bytes`: a
/// stream dropped the output before them, and has its checksum.
fn sumOf(comptime form: enum { gzip, zlib }, bytes: []const u8) u32 {
    const start: u32 = if (stream_now) |s| s.run else @intFromBool(form == .zlib);
    return if (form == .gzip) crc32(start, bytes) else adler32(start, bytes);
}

/// The bytes that the raw deflate `data` gives before it ends. Tcl gives
/// the same on a cut stream (tclZlib.c, Tcl_ZlibStreamGet: Z_BUF_ERROR is no error).
fn partialBytes(it: *Interp, data: []const u8) Error![]const u8 {
    const a = it.alloc();
    var cap: usize = @max(data.len * 4, 1024);
    while (true) {
        const d = dict_now;
        const buf = try a.alloc(u8, d.len + cap);
        @memcpy(buf[0..d.len], d);
        const r = inflate.inflatePartialFrom(buf, data, d.len);
        if (r.err) |e| if (e == error.TooLong) {
            a.free(buf);
            try charge(it, cap);
            cap *= 2;
            continue;
        };
        return buf[d.len..r.n];
    }
}

const Unpacked = struct { bytes: []const u8, used: usize };

/// Decodes the raw deflate data at the start of `data`. Gives the output
/// and the count of input bytes that the data used.
fn unpack(it: *Interp, data: []const u8, size: ?usize, more: ?*More) Error!Unpacked {
    if (stream_now) |s| if (more) |m| return unpackStream(it, s, data, m);
    try charge(it, data.len);
    const a = it.alloc();
    var cap: usize = size orelse @max(data.len * 4, 1024);
    const d = dict_now;
    var buf = try a.alloc(u8, d.len + cap);
    @memcpy(buf[0..d.len], d);
    // A larger buffer gets the output of the whole blocks, and the decode
    // goes on after them.
    var mark: inflate.Mark = .{ .n = d.len };
    while (true) {
        const r = inflate.inflateResume(buf, data, &mark, std.math.maxInt(usize));
        if (r.err) |e| {
            if (e == error.TooLong) {
                try charge(it, cap);
                cap *= 2;
                const more_room = try a.alloc(u8, d.len + cap);
                @memcpy(more_room[0..mark.n], buf[0..mark.n]);
                a.free(buf);
                buf = more_room;
                continue;
            }
            a.free(buf);
            switch (e) {
                // `TooLong` is above, and no output reaches the stop.
                error.TooLong, error.Full => unreachable,
                error.Truncated => {
                    // Tcl: tclZlib.c, ConvertError: Z_BUF_ERROR, and `zlib::inflate` of cut data.
                    if (more) |m| {
                        m.set = true;
                        m.part = try partialBytes(it, data);
                        return .{ .bytes = m.part, .used = 0 };
                    }
                    cut = true;
                    return it.failCode(data_code, "invalid compressed data", .{});
                },
                error.BadData => return it.failCode(data_code, "{s}", .{if (it.tcl9()) inflate.msg else "invalid compressed data"}),
            }
        }
        return .{ .bytes = buf[d.len..r.n], .used = r.used };
    }
}

const Gunzipped = struct { bytes: []const u8, head: Value };

fn gunzip(it: *Interp, data: []const u8, more: ?*More) Error!Gunzipped {
    const bad = "incorrect header check";
    const none: Gunzipped = .{ .bytes = "", .head = Value.empty };
    // A stream waits for the rest of a header that is cut but good so far.
    const magic = [_]u8{ 0x1f, 0x8b, 8 };
    const good = data.len < 3 and std.mem.eql(u8, data, magic[0..data.len]);
    if (more != null and (good or (data.len < 10 and data.len >= 3 and std.mem.eql(u8, data[0..3], &magic)))) {
        more.?.set = true;
        return none;
    }
    if (more == null and (data.len < 2 or (data.len < 10 and data[0] == 0x1f and data[1] == 0x8b))) return cutFail(it);
    if (data.len < 10 or data[0] != 0x1f or data[1] != 0x8b or data[2] != 8) return it.failCode(data_code, bad, .{});
    const flags = data[3];
    var p: usize = 10;
    if (flags & 4 != 0) {
        if (data.len < p + 2) {
            if (more) |m| {
                m.set = true;
                return none;
            }
            return cutFail(it);
        }
        p += 2 + std.mem.readInt(u16, data[p..][0..2], .little);
    }
    var name: ?[]const u8 = null;
    var comment: ?[]const u8 = null;
    inline for (.{ 8, 16 }) |bit| {
        if (flags & bit != 0) {
            const z = (if (p > data.len) null else std.mem.indexOfScalarPos(u8, data, p, 0)) orelse {
                if (more) |m| {
                    m.set = true;
                    return none;
                }
                return cutFail(it);
            };
            if (bit == 8) name = data[p..z] else comment = data[p..z];
            p = z + 1;
        }
    }
    if (flags & 2 != 0) p += 2;
    if (p > data.len) {
        if (more) |m| {
            m.set = true;
            return none;
        }
        return cutFail(it);
    }
    // As in Tcl, a stream has its header from the first decode on.
    if (stream_now) |s| if (s.head_value.isEmpty()) {
        s.head_value = try headOf(it, data, name, comment, null);
    };
    const r = try unpack(it, data[p..], null, more);
    if (more) |m| if (m.set) return .{ .bytes = m.part, .head = Value.empty };
    const end = p + r.used;
    if (data.len - end < 8 and more != null) {
        more.?.set = true;
        return .{ .bytes = r.bytes, .head = Value.empty };
    }
    if (data.len - end < 4) return cutFail(it);
    const crc = std.mem.readInt(u32, data[end..][0..4], .little);
    if (crc != sumOf(.gzip, r.bytes)) return it.failCode(data_code, "incorrect data check", .{});
    if (data.len - end < 8) return cutFail(it);
    const size = r.bytes.len + if (stream_now) |s| s.gone else 0;
    if (std.mem.readInt(u32, data[end + 4 ..][0..4], .little) != @as(u32, @truncate(size))) return it.failCode(data_code, "incorrect length check", .{});
    used_now = end + 8;
    return .{ .bytes = r.bytes, .head = try headOf(it, data, name, comment, if (more != null) null else size) };
}

/// The dict of a gzip header, as Tcl gives it: `crc` is 1 when the header
/// has a sum of its own, and a time of 0 is left out. `data` is the input, which a stream frees
/// before the script is done with the dict, so the texts are copies.
fn headOf(it: *Interp, data: []const u8, name: ?[]const u8, comment: ?[]const u8, size: ?usize) Error!Value {
    const a = it.alloc();
    var items: std.ArrayList(Value) = .empty;
    try items.appendSlice(a, &.{ .{ .str = "crc" }, .{ .int = @intFromBool(data[3] & 2 != 0) } });
    if (comment) |c| try items.appendSlice(a, &.{ .{ .str = "comment" }, try value.newBytes(a, try a.dupe(u8, c)) });
    if (name) |n| try items.appendSlice(a, &.{ .{ .str = "filename" }, try value.newBytes(a, try a.dupe(u8, n)) });
    try items.appendSlice(a, &.{ .{ .str = "os" }, .{ .int = data[9] } });
    if (size) |n| try items.appendSlice(a, &.{ .{ .str = "size" }, .{ .int = @intCast(n) } });
    const time = std.mem.readInt(u32, data[4..8], .little);
    if (time != 0) try items.appendSlice(a, &.{ .{ .str = "time" }, .{ .int = time } });
    try items.appendSlice(a, &.{ .{ .str = "type" }, .{ .str = if (data[3] & 1 != 0) "text" else "binary" } });
    return value.newList(a, items.items);
}

test "zlib: crc32 and adler32 of known values" {
    try std.testing.expectEqual(@as(u32, 0x352441c2), crc32(0, "abc"));
    try std.testing.expectEqual(@as(u32, 0x024d0127), adler32(1, "abc"));
    // A start value continues a checksum.
    try std.testing.expectEqual(crc32(0, "abcdef"), crc32(crc32(0, "abc"), "def"));
    try std.testing.expectEqual(adler32(1, "abcdef"), adler32(adler32(1, "abc"), "def"));
}

test "zlib: Tcl 9.1 refuses a character above U+00FF, 8.6 keeps its low byte (io-30)" {
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try std.testing.expectEqualStrings(
        "1 {expected code point values below 0xff but value at byte offset 1 was 0x100} {TCL VALUE BYTES}",
        try it.str(try it.eval(
            \\set c [catch {zlib crc32 a\u0100} e o]
            \\list $c $e [dict get $o -errorcode]
        )),
    );
    try it.setTclVersion(.v8_6);
    try std.testing.expectEqualStrings("1027557401", try it.str(try it.eval(
        \\catch {zlib crc32 a\u0100} e
        \\set e
    )));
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

test "zlib: a stream with a preset dictionary" {
    const got = try evalOk(
        \\set d "the quick brown fox"
        \\set data [string repeat "the quick brown fox jumps " 20]
        \\set s [zlib stream compress]
        \\$s put -dictionary $d -finalize $data
        \\set c [$s get]
        \\$s close
        \\set out [list [catch {zlib decompress $c} e o] $e [dict get $o -errorcode] [zlib adler32 $d]]
        \\set t [zlib stream decompress -dictionary $d]
        \\$t put $c
        \\lappend out [expr {[$t get] eq $data}]
        \\$t close
        \\set t [zlib stream decompress]
        \\$t put -dictionary wrong $c
        \\lappend out [catch {$t get} e] $e
        \\$t close
        \\set out
    );
    defer std.testing.allocator.free(got);
    try std.testing.expectEqualStrings("1 {need dictionary} {TCL ZLIB NEED_DICT 1200490292} 1200490292 1 1 {need dictionary}", got);
}

test "zlib: a -dictionary after the start of a decode does not change it" {
    const got = try evalOk(
        \\set data [string repeat "hello world " 100]
        \\set out {}
        \\foreach {pack unpack} {deflate inflate compress decompress} {
        \\    set z [zlib $pack $data]
        \\    foreach new [list [string repeat x 5000] ab] {
        \\        set s [zlib stream $unpack]
        \\        $s put [string range $z 0 9]
        \\        set got [$s get]
        \\        $s put -dictionary $new [string range $z 10 end]
        \\        append got [$s get]
        \\        lappend out [expr {$got eq $data}]
        \\        $s close
        \\    }
        \\}
        \\set d "the quick brown fox"
        \\set s [zlib stream compress -dictionary $d]
        \\$s put -finalize "$d jumps over $d"
        \\set z [$s get]
        \\set s [zlib stream decompress -dictionary $d]
        \\$s put [string range $z 0 end-6]
        \\set got [$s get]
        \\$s put -dictionary other [string range $z end-5 end]
        \\append got [$s get]
        \\lappend out $got
    );
    defer std.testing.allocator.free(got);
    try std.testing.expectEqualStrings("1 1 1 1 {the quick brown fox jumps over the quick brown fox}", got);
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
    try std.testing.expectEqualStrings("1 {data error} {TCL ZLIB DATA} 1 {data error} 1 {data error} hi a.txt note 7 2 1 {level must be 0 to 9}", got);
}

test "zlib: the compressor gives the bytes of zlib" {
    // The lengths and CRC-32s of the output of tclsh 9.1 with zlib 1.3:
    // levels 0 to 9, stored blocks past 64 KiB, a stream with a preset
    // dictionary and flushes, the stored blocks of a stream, and the XFL
    // and OS bytes of gzip.
    const got = try evalOk(
        \\set out {}
        \\set t {}
        \\for {set i 0} {$i < 3000} {incr i} { append t "line [expr {$i * 7919 % 1000}] of the text, " }
        \\set r {}
        \\set x 1
        \\for {set i 0} {$i < 70000} {incr i} { set x [expr {($x * 69069 + 1) & 0xffffffff}]; lappend r [expr {$x >> 24}] }
        \\set r [binary format c* $r]
        \\foreach lv {0 1 3 4 6 9} { set c [zlib compress $t $lv]; lappend out [string length $c] [zlib crc32 $c] }
        \\set c [zlib deflate $r 0]; lappend out [string length $c] [zlib crc32 $c]
        \\set c [zlib deflate $r$t 6]; lappend out [string length $c] [zlib crc32 $c]
        \\set s [zlib stream compress -level 6 -dictionary "line of the text"]
        \\$s put [string range $t 0 999]
        \\$s put -flush [string range $t 1000 4999]
        \\$s put -fullflush [string range $t 5000 9999]
        \\$s put -finalize [string range $t 10000 end]
        \\set c [$s get]; $s close
        \\lappend out [string length $c] [zlib crc32 $c]
        \\set s [zlib stream deflate -level 0]
        \\$s put [string repeat x 300000]
        \\$s finalize
        \\set c [$s get]; $s close
        \\lappend out [string length $c] [zlib crc32 $c]
        \\binary scan [zlib gzip abc -level 1] H* h; lappend out $h
        \\set out
    );
    defer std.testing.allocator.free(got);
    try std.testing.expectEqualStrings(std.fmt.comptimePrint("65686 2338627820 3515 1560028178 3518 3677726191 3353 104087525 3228 623314170 2841 777552048 70010 1146732095 73949 909777432 4161 4237138602 300030 3131276535 1f8b08000000000004{x:0>2}4b4c4a0600c241243503000000", .{default_os}), got);
}

// ---- zlib stream ----

pub const Mode = enum { compress, decompress, deflate, gunzip, gzip, inflate };

/// One `zlib stream`. A compress stream holds the data that no block has
/// taken yet. A decompress stream decodes a step when the script asks for
/// more than it has queued. It drops the input of each whole block, and all
/// but the last 32 KB of the output that it gave (#2660).
pub const Stream = struct {
    mode: Mode,
    level: u4 = 6,
    head: GzipHead = .{},
    input: std.ArrayList(u8) = .empty,
    output: std.ArrayList(u8) = .empty,
    opos: usize = 0,
    sum: u32,
    total: usize = 0,
    started: bool = false,
    done: bool = false,
    /// Decompress: the bytes of output queued, and the input length at the last decode.
    emitted: usize = 0,
    seen: usize = 0,
    head_value: Value = Value.empty,
    /// The preset dictionary of the zlib and raw forms, or empty.
    dict: []const u8 = "",
    /// The compressor of a compress stream, from the first put to the end.
    def: ?*deflate.Deflate = null,
    /// The write side of `zlib push`: a flush of no data flushes.
    push: bool = false,
    /// Decompress, at the end of the stream: the count of the bytes of
    /// input in the stream. The bytes after it are the data of the
    /// channel after the stream, which `chan pop` gives back.
    used: usize = 0,
    /// Decompress: the output of the deflate data so far, after the
    /// dictionary, and the place where the decode goes on (#2533).
    dec: std.ArrayList(u8) = .empty,
    mark: inflate.Mark = .{},
    /// The count of the bytes at the start of `dec` that are only there
    /// for the data to copy from: the dictionary, or the output of the
    /// blocks before.
    keep: usize = 0,
    /// The count and the checksum of the output that `dec` holds no more.
    gone: usize = 0,
    run: u32,
    /// The place of the deflate data in `input`, after the header.
    body: usize = 0,
    /// The last decode stopped at a full step: `input` has more blocks.
    full: bool = false,
    /// The dictionary at the start of `dec`. A `-dictionary` that a
    /// script gives after the start changes only `dict`.
    dec_dict: []const u8 = "",

    /// The dictionary of a decode: the one that started `dec`, or `dict`
    /// when no decode started.
    fn decodeDict(s: *const Stream) []const u8 {
        return if (s.dec.items.len == 0 and s.mark.n == 0) s.dict else s.dec_dict;
    }

    /// Drops the input and the output of whole blocks that no later
    /// block needs. A drop moves the rest, so it waits until it drops as
    /// much as it moves.
    fn dropDecoded(s: *Stream) void {
        const whole = s.mark.n - s.keep;
        const from = s.mark.n -| std.compress.flate.max_window_len / 2;
        if (from >= s.dec.items.len - from) {
            const bytes = s.dec.items[s.keep..s.mark.n];
            switch (s.mode) {
                .gunzip => s.run = crc32(s.run, bytes),
                .decompress => s.run = adler32(s.run, bytes),
                else => {},
            }
            s.gone += whole;
            s.emitted -= whole;
            s.dec.replaceRangeAssumeCapacity(0, from, "");
            s.mark.n -= from;
            s.keep = s.mark.n;
        }
        if (s.mark.pos > 0 and s.mark.pos >= s.input.items.len - s.body - s.mark.pos) {
            s.input.replaceRangeAssumeCapacity(s.body, s.mark.pos, "");
            s.seen -= s.mark.pos;
            s.mark.pos = 0;
        }
    }

    /// The checksum of a decompress stream is the one of the bytes that
    /// it gave, as in Tcl.
    fn addSum(s: *Stream, bytes: []const u8) void {
        switch (s.mode) {
            .gunzip => s.sum = crc32(s.sum, bytes),
            .decompress => s.sum = adler32(s.sum, bytes),
            else => {},
        }
    }

    fn dropDeflate(s: *Stream) void {
        if (s.def) |d| d.destroy();
        s.def = null;
    }

    fn copy(s: *const Stream, it: *Interp, from: *Interp) Error!Stream {
        const a = it.alloc();
        var n = s.*;
        n.input = .empty;
        try n.input.appendSlice(a, s.input.items);
        n.output = .empty;
        try n.output.appendSlice(a, s.output.items);
        n.dec = .empty;
        try n.dec.appendSlice(a, s.dec.items);
        n.dict = try a.dupe(u8, s.dict);
        n.dec_dict = try a.dupe(u8, s.dec_dict);
        if (s.head.name) |v| n.head.name = try a.dupe(u8, v);
        if (s.head.comment) |v| n.head.comment = try a.dupe(u8, v);
        n.head_value = .{ .str = try a.dupe(u8, try from.str(s.head_value)) };
        if (s.def) |d| n.def = try d.copy(a);
        return n;
    }

    fn container(s: *const Stream) flate.Container {
        return switch (s.mode) {
            .compress, .decompress => .zlib,
            .gzip, .gunzip => .gzip,
            .deflate, .inflate => .raw,
        };
    }

    fn compressing(s: *const Stream) bool {
        return s.mode == .compress or s.mode == .deflate or s.mode == .gzip;
    }

    fn initSum(m: Mode) u32 {
        return if (m == .gzip or m == .gunzip) 0 else 1;
    }
};

fn newStream(it: *Interp, args: []const Value) Error!Value {
    if (args.len % 2 != 1) return it.wrongArgs("zlib stream mode ?-option value...?");
    const mode = try modeOf(it, args[0]);
    const names: []const []const u8 = switch (mode) {
        .compress, .deflate => &.{ "-dictionary", "-level" },
        .gzip => &.{ "-header", "-level" },
        .decompress, .inflate => &.{"-dictionary"},
        .gunzip => &.{},
    };
    const a = it.alloc();
    const s = try a.create(Stream);
    s.* = .{ .mode = mode, .sum = Stream.initSum(mode), .run = Stream.initSum(mode) };
    // As in Tcl, each name is checked before a value, and the level before
    // the other values. The last value of an option counts.
    var level: ?Value = null;
    var head_value: ?Value = null;
    var dict: ?Value = null;
    var i: usize = 1;
    while (i < args.len) : (i += 2) {
        const opt = names[try pickWord(it, names, "option", try it.str(args[i]))];
        switch (opt[1]) {
            'l' => level = args[i + 1],
            'h' => head_value = args[i + 1],
            else => dict = args[i + 1],
        }
    }
    if (level) |v| s.level = try levelOf(it, v);
    if (dict) |v| s.dict = try a.dupe(u8, try bytesOf(it, v));
    if (head_value) |v| try parseHeader(it, v, &s.head);
    // Tcl: tclZlib.c, Tcl_ZlibStreamInit: the name is ::tcl::zlib::streamcmd_N.
    var name: []const u8 = undefined;
    while (true) {
        it.zlib_streams += 1;
        name = try std.fmt.allocPrint(a, "::tcl::zlib::streamcmd_{d}", .{it.zlib_streams});
        if (it.findCommand(name) == null) break;
    }
    const command = try a.create(interp.Command);
    // The table keys have no leading "::".
    command.* = .{ .name = name[2..], .impl = .{ .native = streamCmd }, .ctx = s };
    try it.putCommand(a, name[2..], command);
    it.epoch += 1;
    return .{ .str = name };
}

/// The size of the output buffer of each call of zlib for a put of `n`
/// bytes, as in Tcl: the bound of zlib and 100 bytes, at most 65,535.
/// The stored blocks of level 0, and a second empty block of a flush
/// whose first one does not fit, depend on it.
fn streamBuf(d: *const deflate.Deflate, n: usize) u32 {
    return @intCast(@min(d.bound(n) + 100, 65535));
}

/// The flush of a put: `sync` is -flush, `full` is -fullflush.
pub const Flush = enum { none, sync, full, finalize };

const stream_subs = [_][]const u8{ "add", "checksum", "close", "eof", "finalize", "flush", "fullflush", "get", "header", "put", "reset" };

pub fn streamCmd(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    const self_name = try it.str(argv[0]);
    const self = it.findCommand(self_name) orelse return it.fail("invalid command name \"{s}\"", .{self_name});
    const s: *Stream = @ptrCast(@alignCast(self.ctx.?));
    if (argv.len < 2) return it.wrongArgs("option data ?...?");
    const sub = stream_subs[try pickWord(it, &stream_subs, "option", try it.str(argv[1]))];
    const args = argv[2..];
    const is = struct {
        fn f(a: []const u8, b: []const u8) bool {
            return std.mem.eql(u8, a, b);
        }
    }.f;
    if (is(sub, "close")) {
        if (args.len != 0) return it.wrongArgs("close");
        _ = it.commands.fetchRemove(self.name);
        it.epoch += 1;
        drop(it, &s.input);
        drop(it, &s.dec);
        drop(it, &s.output);
        s.dropDeflate();
        s.opos = 0;
        return Value.empty;
    }
    if (is(sub, "checksum")) {
        if (args.len != 0) return it.wrongArgs("checksum");
        return .{ .int = s.sum };
    }
    if (is(sub, "eof")) {
        if (args.len != 0) return it.wrongArgs("eof");
        return .{ .int = @intFromBool(s.done and s.opos >= s.output.items.len) };
    }
    if (is(sub, "header")) {
        if (args.len != 0) return it.wrongArgs("header");
        return s.head_value;
    }
    if (is(sub, "reset")) {
        if (args.len != 0) return it.wrongArgs("reset");
        s.input.clearRetainingCapacity();
        s.output.clearRetainingCapacity();
        s.dropDeflate();
        s.opos = 0;
        s.sum = Stream.initSum(s.mode);
        s.total = 0;
        s.started = false;
        s.done = false;
        s.emitted = 0;
        s.seen = 0;
        drop(it, &s.dec);
        s.mark = .{};
        s.keep = 0;
        s.gone = 0;
        s.run = s.sum;
        s.full = false;
        s.head_value = Value.empty;
        return Value.empty;
    }
    if (is(sub, "get")) {
        if (args.len > 1) return it.wrongArgs("get ?count?");
        var most: usize = std.math.maxInt(usize);
        if (args.len == 1) {
            // A negative count is all the data. Below -1, a stream of Tcl
            // 8.6 that compresses gives none.
            const c = try it.cInt(args[0]);
            if (c >= 0) most = @intCast(c) else if (c < -1 and s.compressing() and !it.tcl9()) most = 0;
        }
        try pump(it, s, most);
        return getOut(it, s, most);
    }
    var flush: Flush = .none;
    var payload: []const u8 = "";
    var most: usize = std.math.maxInt(usize);
    if (is(sub, "finalize")) {
        if (args.len != 0) return it.wrongArgs("finalize");
        flush = .finalize;
    } else if (is(sub, "flush") or is(sub, "fullflush")) {
        if (args.len != 0) return it.wrongArgs("flush");
        flush = if (sub.len == 5) .sync else .full;
    } else {
        // add and put: ?-flush|-fullflush|-finalize? ?-dictionary d? ?data?,
        // and -buffer of add. The last word is the data in each form, as in
        // Tcl: with no other word it is the subcommand, so `$s put` puts
        // the text "put".
        const names: []const []const u8 = if (sub[0] == 'a')
            &.{ "-buffer", "-dictionary", "-finalize", "-flush", "-fullflush" }
        else
            &.{ "-dictionary", "-finalize", "-flush", "-fullflush" };
        var dict: ?[]const u8 = null;
        var i: usize = 0;
        while (i + 1 < args.len) : (i += 1) {
            const o = names[try pickWord(it, names, "option", try it.str(args[i]))];
            if (is(o, "-buffer")) {
                if (i + 2 >= args.len) return it.failCode("TCL ZIP NOVAL", "\"-buffer\" option must be followed by integer decompression buffersize", .{});
                i += 1;
                const n = try it.cInt(args[i]);
                if (n < 1 or n > 65536) return it.failCode("TCL VALUE BUFFERSIZE", "buffer size must be 1 to 65536", .{});
                most = @intCast(n);
            } else if (is(o, "-dictionary")) {
                if (i + 2 >= args.len) return it.failCode("TCL ZIP NOVAL", "\"-dictionary\" option must be followed by compression dictionary bytes", .{});
                i += 1;
                dict = try bytesOf(it, args[i]);
            } else {
                if (flush != .none) return it.failCode("TCL ZIP EXCLUSIVE", "\"-flush\", \"-fullflush\" and \"-finalize\" options are mutually exclusive", .{});
                flush = if (is(o, "-flush")) .sync else if (is(o, "-fullflush")) .full else .finalize;
            }
        }
        payload = try bytesOf(it, argv[argv.len - 1]);
        if (dict) |d| s.dict = try it.alloc().dupe(u8, d);
    }
    try feed(it, s, flush, payload);
    if (sub[0] != 'a') return Value.empty;
    // add is put and then get.
    try pump(it, s, most);
    return getOut(it, s, most);
}

/// Frees a list of a stream. `clearAndFree` keeps the old address in the
/// list, and the collector then keeps the bytes for as long as the stream.
fn drop(it: *Interp, list: *std.ArrayList(u8)) void {
    list.deinit(it.alloc());
    list.* = .empty;
}

/// The next bytes of the output of `s`, at most `most` of them.
fn getOut(it: *Interp, s: *Stream, most: usize) Error!Value {
    const n = @min(s.output.items.len - s.opos, most);
    const bytes = try it.alloc().dupe(u8, s.output.items[s.opos..][0..n]);
    const r = try value.newBytes(it.alloc(), bytes);
    s.addSum(bytes);
    s.opos += n;
    if (s.opos == s.output.items.len) {
        // One block of deflate can give many MB.
        if (s.output.capacity > 2 * stream_step) drop(it, &s.output) else s.output.clearRetainingCapacity();
        s.opos = 0;
    }
    return r;
}

/// Gives `payload` to the stream, and ends a block or the data as `flush` says.
pub fn feed(it: *Interp, s: *Stream, flush: Flush, payload: []const u8) Error!void {
    try charge(it, payload.len);
    const before = dict_now;
    dict_now = s.dict;
    defer dict_now = before;
    const a = it.alloc();
    if (s.compressing()) {
        if (s.done) {
            // No data after the end is fine, as in Tcl.
            if (payload.len == 0) return;
            return it.failCode("TCL ZLIB STREAM", "stream error", .{});
        }
        // As in Tcl, a put of no data does nothing unless it ends the
        // stream, so `flush` alone gives no bytes.
        if (payload.len == 0 and flush != .finalize and !s.push) return;
        switch (s.mode) {
            .gzip => s.sum = crc32(s.sum, payload),
            .compress => s.sum = adler32(s.sum, payload),
            else => {},
        }
        s.total += payload.len;
        // As zlib's deflate at each put: the header at the first, then
        // the blocks that the data ends, and the flush.
        var w: std.Io.Writer.Allocating = std.Io.Writer.Allocating.initCapacity(a, 4096) catch return error.OutOfMemory;
        defer w.deinit();
        const ww = &w.writer;
        if (!s.started) {
            s.started = true;
            s.def = try newDeflate(it, s.level, s.container());
            try writeHead(ww, s.container(), s.level, s.head);
            const d = s.def.?;
            d.head_len = @intCast(w.written().len);
            d.wrap = switch (s.container()) {
                .raw => 0,
                .zlib => 1,
                .gzip => 2,
            };
            if (s.head.given) {
                if (s.head.name) |n| d.gz_extra += @intCast(n.len + 1);
                if (s.head.comment) |c| d.gz_extra += @intCast(c.len + 1);
                if (s.head.hcrc) d.gz_extra += 2;
            }
        }
        try deflateRaw(it, ww, s.def.?, payload, switch (flush) {
            .none => .none,
            .sync => .sync,
            .full => .full,
            .finalize => .finish,
        }, streamBuf(s.def.?, payload.len));
        if (flush == .finalize) {
            try writeTail(ww, s.container(), s.sum, s.total);
            s.done = true;
            s.dropDeflate();
        }
        try s.output.appendSlice(a, w.written());
        return;
    }
    // A decompress stream. Put only queues the data, as in Tcl (tclZlib.c,
    // Tcl_ZlibStreamPut). `pump` decodes it, at get or at a read.
    // The stream ends for Tcl when the script has all its output.
    if (s.done) {
        if (s.opos < s.output.items.len) return;
        return it.failCode("TCL ZIP CLOSED", "already past compressed stream end", .{});
    }
    try s.input.appendSlice(a, payload);
}

/// Decodes the input of a decompress stream and queues the new output,
/// until more than `want` bytes are in the queue or the input ends.
/// Input that ends inside the data gives the part that decodes, with no
/// error. Each other error goes up at once, a limit or memory error too.
/// A data error says "data error", as in Tcl.
/// True while a channel pumps: the error of the zlib stream goes up with
/// the message of zlib (Tcl 9.1, ZlibTransformInput).
threadlocal var chan_mode: bool = false;

/// The count of the bytes of input that the last decode of a whole
/// stream used.
var used_now: usize = 0;

pub fn pump(it: *Interp, s: *Stream, want: usize) Error!void {
    if (s.done or s.compressing()) return;
    const before = dict_now;
    dict_now = s.decodeDict();
    defer dict_now = before;
    const was = stream_now;
    stream_now = s;
    defer stream_now = was;
    // One byte more than `want`, so `eof` is right after a `get` of the
    // last bytes.
    while (s.output.items.len - s.opos <= want) {
        if (!s.full and s.input.items.len == s.seen) return;
        var more: More = .{};
        used_now = s.input.items.len;
        const r = decodeStream(it, s, &more) catch |e| {
            if (e == error.TclError and !chan_mode and it.err.code == .str and std.mem.eql(u8, it.err.code.str, data_code))
                it.result = .{ .str = "data error" };
            return e;
        };
        if (s.opos > 0) {
            s.output.replaceRangeAssumeCapacity(0, s.opos, "");
            s.opos = 0;
        }
        if (r.len > s.emitted) try s.output.appendSlice(it.alloc(), r[s.emitted..]);
        s.emitted = r.len;
        s.seen = s.input.items.len;
        s.full = more.full;
        if (more.set) {
            s.dropDecoded();
            continue;
        }
        // Only the bytes after the stream stay, for `chan pop`.
        s.input.replaceRangeAssumeCapacity(0, used_now, "");
        s.used = 0;
        s.done = true;
        if (s.input.items.len == 0) drop(it, &s.input);
        drop(it, &s.dec);
        return;
    }
}

fn decodeStream(it: *Interp, s: *Stream, more: *More) Error![]const u8 {
    const data = s.input.items;
    return switch (s.mode) {
        .inflate => blk: {
            const u = try unpack(it, data, null, more);
            used_now = u.used;
            break :blk u.bytes;
        },
        .decompress => try zlibDecode(it, data, null, more),
        else => blk: {
            const g = try gunzip(it, data, more);
            if (more.set) break :blk g.bytes;
            s.head_value = g.head;
            break :blk g.bytes;
        },
    };
}

// ---- zlib push ----

/// The state of `zlib push`: a channel transform. The write side
/// compresses and the read side decompresses, both in the form of the
/// mode. `chanxform.zig` calls `handle` in place of a Tcl handler.
pub const Push = struct {
    wr: Stream,
    rd: Stream,
    /// The `-dictionary` of the channel: each side uses it.
    dict: []const u8 = "",

    /// Runs the method of a transform and gives its bytes. `write`
    /// holds the data, `flush` and `finalize` end the output.
    pub fn handle(z: *Push, it: *Interp, method: []const u8, data: ?[]const u8) Error![]const u8 {
        const is = std.mem.eql;
        z.wr.dict = z.dict;
        z.rd.dict = z.dict;
        if (is(u8, method, "write") or is(u8, method, "read")) {
            const s = if (method[0] == 'w') &z.wr else &z.rd;
            if (s.compressing()) {
                try feed(it, s, .none, data.?);
            } else if (!s.done) {
                try feed(it, s, .none, data.?);
                chan_mode = true;
                defer chan_mode = false;
                try pump(it, s, std.math.maxInt(usize));
            }
            return take(it, s);
        }
        if (is(u8, method, "flush")) {
            if (!z.wr.done) try feed(it, &z.wr, .finalize, "");
            return take(it, &z.wr);
        }
        if (is(u8, method, "drain")) {
            chan_mode = true;
            defer chan_mode = false;
            try pump(it, &z.rd, std.math.maxInt(usize));
            return take(it, &z.rd);
        }
        return "";
    }

    /// A sync flush of the write side: the bytes go below.
    pub fn syncFlush(z: *Push, it: *Interp) Error![]const u8 {
        if (z.wr.done) return "";
        z.wr.dict = z.dict;
        try feed(it, &z.wr, .sync, "");
        return take(it, &z.wr);
    }

    /// A copy in the heap of `it`. `from` owns the heap of `z`.
    pub fn copy(z: *const Push, it: *Interp, from: *Interp) Error!*Push {
        const n = try it.alloc().create(Push);
        n.* = .{ .wr = try z.wr.copy(it, from), .rd = try z.rd.copy(it, from), .dict = try it.alloc().dupe(u8, z.dict) };
        return n;
    }

    pub fn checksum(z: *const Push, writable: bool) u32 {
        return if (writable) z.wr.sum else z.rd.sum;
    }
};

fn take(it: *Interp, s: *Stream) Error![]const u8 {
    const r = try it.alloc().dupe(u8, s.output.items[s.opos..]);
    s.addSum(r);
    s.output.clearRetainingCapacity();
    s.opos = 0;
    return r;
}

/// `zlib push mode channel ?-dictionary d? ?-header h? ?-level n? ?-limit n?`.
fn pushCmd(it: *Interp, args: []const Value) Error!Value {
    if (args.len < 2) return it.wrongArgs("zlib push mode channel ?options...?");
    const mode = try modeOf(it, args[0]);
    if (comptime !@import("sys.zig").channels) return it.fail("zlib push is not available", .{});
    const c = try @import("chan.zig").findChannel(it, args[1]);
    // Only a mode that decompresses has the read limit.
    const reads = switch (mode) {
        .decompress, .inflate, .gunzip => true,
        .compress, .deflate, .gzip => false,
    };
    if (reads and !c.readable) return it.failCode("TCL ZIP UNREADABLE", "decompression may only be applied to readable channels", .{});
    if (!reads and !c.writable) return it.failCode("TCL ZIP UNWRITABLE", "compression may only be applied to writable channels", .{});
    const wm: Mode, const rm: Mode = switch (mode) {
        .compress, .decompress => .{ .compress, .decompress },
        .deflate, .inflate => .{ .deflate, .inflate },
        .gzip, .gunzip => .{ .gzip, .gunzip },
    };
    const a = it.alloc();
    const z = try a.create(Push);
    z.* = .{ .wr = .{ .mode = wm, .sum = Stream.initSum(wm), .run = Stream.initSum(wm), .push = true }, .rd = .{ .mode = rm, .sum = Stream.initSum(rm), .run = Stream.initSum(rm) } };
    var head_value: ?Value = null;
    var i: usize = 2;
    while (i < args.len) : (i += 2) {
        const names = [_][]const u8{ "-dictionary", "-header", "-level", "-limit" };
        const opt = names[try pickWord(it, names[0..if (reads) 4 else 3], "option", try it.str(args[i]))];
        if (i + 1 >= args.len) return it.failCode("TCL ZIP NOVAL", "value missing for {s} option", .{opt});
        if (std.mem.eql(u8, opt, "-level")) {
            z.wr.level = try levelOf(it, args[i + 1]);
        } else if (std.mem.eql(u8, opt, "-header")) {
            if ((try it.list(args[i + 1])).len % 2 != 0) return it.failCode("TCL VALUE DICTIONARY", "missing value to go with key", .{});
            head_value = args[i + 1];
        } else if (std.mem.eql(u8, opt, "-dictionary")) {
            if (mode == .gzip or mode == .gunzip) return it.failCode("TCL ZIP BADOPT", "a compression dictionary may not be set in the gzip format", .{});
            z.dict = try a.dupe(u8, try bytesOf(it, args[i + 1]));
        } else {
            // Tcl: tclZlib.c, ZlibTransformInput: `-limit` sizes the read buffer. The
            // channel here reads whole chunks, so the value is checked and kept unused.
            const n = try it.cInt(args[i + 1]);
            if (n < 1 or n > 65536) return it.failCode("TCL VALUE BUFFERSIZE", "read ahead limit must be 1 to 65536", .{});
        }
    }
    // Only gzip writes a header, so another mode reads no key of it.
    if (mode == .gzip) if (head_value) |v| try parseHeader(it, v, &z.wr.head);
    return @import("chanxform.zig").pushNative(it, c, z);
}

test "zlib: stream put of a decompress stream" {
    const got = try evalOk(
        \\set out {}
        \\set s [zlib stream decompress]
        \\lappend out [string match ::tcl::zlib::streamcmd_* $s]
        \\set z [zlib compress hello]
        \\$s put [string range $z 0 4]
        \\$s put [string range $z 5 end]
        \\lappend out [$s get] [$s eof]
        \\$s close
        \\# Put queues the data. Get gives a data error.
        \\set s [zlib stream decompress]
        \\lappend out [catch {$s put "garbage data"}] [catch {$s get} m] $m
        \\set s [zlib stream inflate]
        \\lappend out [catch {$s put "\x07"}] [catch {$s get}]
        \\# Cut input gives the part that decodes, with no error.
        \\set s [zlib stream gunzip]
        \\$s put [string range [zlib gzip hello] 0 end-3]
        \\lappend out [catch {$s finalize}] [$s get]
        \\# A put after the end is an error.
        \\set s [zlib stream decompress]
        \\$s put $z
        \\$s get
        \\lappend out [catch {$s put -finalize {}} m] $m
        \\set out
    );
    defer std.testing.allocator.free(got);
    try std.testing.expectEqualStrings("1 hello 1 0 1 {data error} 0 1 0 hello 1 {already past compressed stream end}", got);
}

test "zlib: the options of gunzip and gzip (#2599)" {
    const script =
        \\set r {}
        \\proc t s {if {[catch {uplevel #0 $s} m o]} {set m [lrange [dict get $o -errorcode] 0 2]}; lappend ::r $m}
        \\set z [zlib gzip hello -he {filename f}]
        \\foreach n {16 65536 15 65537 -1 4294967312 x} {t {zlib gunzip $z -buffersize $n}}
        \\t {zlib gunzip $z -b 100}
        \\t {zlib gunzip $z -h h; dict get $h filename}
        \\t {zlib gunzip $z - 100}
        \\t {zlib gunzip $z -headerVar h -buffersize 20}
        \\t {zlib gunzip bad -buffersize 5}
        \\t {zlib gunzip bad -buffersize 50}
        \\t {zlib gunzip [zlib gzip a -l 0]}
        \\t {zlib gzip a -header x}
        \\t {zlib gzip a -header {type x}}
        \\t {zlib gzip a -header x -level 10}
        \\t {zlib decompress [zlib compress a] 5}
        \\foreach s {{zlib gunzip $z -x 1} {zlib gzip a - 1}} {catch $s m; lappend r $m}
        \\join $r ,
    ;
    for ([_]interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "hello,hello,TCL VALUE BUFFERSIZE,TCL VALUE BUFFERSIZE,TCL VALUE BUFFERSIZE,ARITH IOVERFLOW {integer value too large to represent},TCL VALUE INTEGER,hello,f,TCL LOOKUP INDEX,TCL WRONGARGS,TCL VALUE BUFFERSIZE,TCL ZLIB DATA,a,TCL VALUE DICTIONARY,TCL LOOKUP INDEX,TCL VALUE COMPRESSIONLEVEL,TCL VALUE BUFFERSIZE,bad option \"-x\": must be -buffersize or -headerVar,ambiguous option \"-\": must be -header or -level",
        "hello,hello,TCL VALUE BUFFERSIZE,TCL VALUE BUFFERSIZE,TCL VALUE BUFFERSIZE,TCL VALUE BUFFERSIZE,TCL VALUE NUMBER,hello,f,TCL LOOKUP INDEX,hello,TCL VALUE BUFFERSIZE,TCL ZLIB DATA,a,TCL VALUE DICTIONARY,TCL LOOKUP INDEX,TCL VALUE COMPRESSIONLEVEL,TCL VALUE BUFFERSIZE,bad option \"-x\": must be -buffersize or -headerVar,ambiguous option \"-\": must be -header or -level",
    }) |v, want| {
        var it: Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "zlib: the options of a stream (#2599)" {
    const script =
        \\set r {}
        \\proc t s {if {[catch {uplevel #0 $s} m o]} {set m [lrange [dict get $o -errorcode] 0 2]}; lappend ::r $m}
        \\foreach m {comp deflate gz decompress inflate gunzip} {
        \\    foreach o {-dictionary -level -header -d -x {}} {
        \\        if {[catch {zlib stream $m $o [expr {$o eq "-level" ? 5 : {}}]} s]} {lappend r $s} else {lappend r ok; $s close}
        \\    }
        \\}
        \\foreach w {{} x d {compress -level} {gzip -header {type x}}} {t "zlib stream $w"}
        \\set z [zlib compress hello]
        \\set s [zlib stream decompress]
        \\t {$s add -buffer 1 $z}
        \\t {$s add -buf 2 {}}
        \\t {$s add}
        \\t {$s add}
        \\t {$s put a}
        \\$s close
        \\set s [zlib stream compress]
        \\t {zlib decompress [$s add -fin hello]}
        \\foreach w {{put -buffer 5 {}} {add -buffer 0 {}} {add -buffer 5} {put -flush -dictionary q} {put -flush -finalize {}} {add -f a} {put -x a} {put {}} {put -finalize {}} {put f} add f} {t "\$s $w"}
        \\$s close
        \\join $r ,
    ;
    for ([_]interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "ok,ok,bad option \"-header\": must be -dictionary or -level,ok,bad option \"-x\": must be -dictionary or -level,ambiguous option \"\": must be -dictionary or -level,ok,ok,bad option \"-header\": must be -dictionary or -level,ok,bad option \"-x\": must be -dictionary or -level,ambiguous option \"\": must be -dictionary or -level,bad option \"-dictionary\": must be -header or -level,ok,ok,bad option \"-d\": must be -header or -level,bad option \"-x\": must be -header or -level,ambiguous option \"\": must be -header or -level,ok,bad option \"-level\": must be -dictionary,bad option \"-header\": must be -dictionary,ok,bad option \"-x\": must be -dictionary,bad option \"\": must be -dictionary,ok,bad option \"-level\": must be -dictionary,bad option \"-header\": must be -dictionary,ok,bad option \"-x\": must be -dictionary,bad option \"\": must be -dictionary,bad option \"-dictionary\": no valid options,bad option \"-level\": no valid options,bad option \"-header\": no valid options,bad option \"-d\": no valid options,bad option \"-x\": no valid options,bad option \"\": no valid options,TCL WRONGARGS,TCL LOOKUP INDEX,TCL LOOKUP INDEX,TCL WRONGARGS,TCL LOOKUP INDEX,h,el,lo,TCL ZIP CLOSED,TCL ZIP CLOSED,hello,TCL LOOKUP INDEX,TCL VALUE BUFFERSIZE,TCL ZIP NOVAL,TCL ZIP NOVAL,TCL ZIP EXCLUSIVE,TCL LOOKUP INDEX,TCL LOOKUP INDEX,,,TCL ZLIB STREAM,TCL ZLIB STREAM,TCL LOOKUP INDEX",
        "ok,ok,bad option \"-header\": must be -dictionary or -level,ok,bad option \"-x\": must be -dictionary or -level,ambiguous option \"\": must be -dictionary or -level,ok,ok,bad option \"-header\": must be -dictionary or -level,ok,bad option \"-x\": must be -dictionary or -level,ambiguous option \"\": must be -dictionary or -level,bad option \"-dictionary\": must be -header or -level,ok,ok,bad option \"-d\": must be -header or -level,bad option \"-x\": must be -header or -level,ambiguous option \"\": must be -header or -level,ok,bad option \"-level\": must be -dictionary,bad option \"-header\": must be -dictionary,ok,bad option \"-x\": must be -dictionary,bad option \"\": must be -dictionary,ok,bad option \"-level\": must be -dictionary,bad option \"-header\": must be -dictionary,ok,bad option \"-x\": must be -dictionary,bad option \"\": must be -dictionary,bad option \"-dictionary\": no valid options,bad option \"-level\": no valid options,bad option \"-header\": no valid options,bad option \"-d\": no valid options,bad option \"-x\": no valid options,bad option \"\": no valid options,TCL WRONGARGS,TCL LOOKUP INDEX,TCL LOOKUP INDEX,TCL WRONGARGS,TCL LOOKUP INDEX,h,el,lo,TCL ZIP CLOSED,TCL ZIP CLOSED,hello,TCL LOOKUP INDEX,TCL VALUE BUFFERSIZE,TCL ZIP NOVAL,TCL ZIP NOVAL,TCL ZIP EXCLUSIVE,TCL LOOKUP INDEX,TCL LOOKUP INDEX,,,TCL ZLIB STREAM,TCL ZLIB STREAM,TCL LOOKUP INDEX",
    }) |v, want| {
        var it: Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "zlib: add and put of a stream after its end, and with no data (#2599)" {
    const script =
        \\set r {}
        \\proc t s {if {[catch {uplevel #0 $s} m o]} {set m [lrange [dict get $o -errorcode] 0 2]} else {binary scan $m H* m}; lappend ::r $m}
        \\foreach c {put add {put -finalize} {put {}} {add {}} {add -buffer 3 {}} {add -finalize {}} {add x}} {
        \\    set s [zlib stream compress]
        \\    $s put -finalize hello
        \\    t "$s $c"
        \\    t "$s add {}"
        \\    t "$s add {}"
        \\    t "$s get"
        \\    $s close
        \\    set s [zlib stream compress]
        \\    t "$s $c"
        \\    t "$s finalize"
        \\    t {zlib decompress [$s get]}
        \\    $s close
        \\}
        \\join $r ,
    ;
    for ([_]interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "TCL ZLIB STREAM,789ccb48cdc9c90700062c0215,,,,,707574,TCL ZLIB STREAM,789ccb48cdc9c90700062c0215,,,789c,,TCL ZLIB DATA,TCL ZLIB STREAM,789ccb48cdc9c90700062c0215,,,,,2d66696e616c697a65,,789ccb48cdc9c90700062c0215,,,,,,789ccb48cdc9c90700062c0215,,,,,,,789ccb,48cdc9c90700062c0215,,,,,,789ccb48cdc9c90700062c0215,,,,789c030000000001,,TCL ZLIB STREAM,TCL ZLIB STREAM,789ccb48cdc9c90700062c0215,,,789c,,TCL ZLIB DATA",
        "TCL ZLIB STREAM,789ccb48cdc9c90700062c0215,,,,,707574,TCL ZLIB STREAM,789ccb48cdc9c90700062c0215,,,789c,,TCL ZLIB DATA,TCL ZLIB STREAM,789ccb48cdc9c90700062c0215,,,,,2d66696e616c697a65,,789ccb48cdc9c90700062c0215,,,,,,789ccb48cdc9c90700062c0215,,,,,,,789ccb,48cdc9c90700062c0215,,,,,,789ccb48cdc9c90700062c0215,,,,789c030000000001,,TCL ZLIB STREAM,TCL ZLIB STREAM,789ccb48cdc9c90700062c0215,,,789c,,TCL ZLIB DATA",
    }) |v, want| {
        var it: Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "zlib: the count of get of a stream (#2599)" {
    const script =
        \\set r {}
        \\proc t s {if {[catch {uplevel #0 $s} m o]} {set m [lrange [dict get $o -errorcode] 0 2]} else {binary scan $m H* m}; lappend ::r $m}
        \\foreach m {compress decompress} {
        \\    foreach n {-1 -2 0 3 99 4294967295 4294967294 4294967296 -2147483649 0xffffffffffffffff x} {
        \\        set s [zlib stream $m]
        \\        if {$m eq "compress"} {$s put -finalize hello} else {$s put [zlib compress hello]}
        \\        t "$s get $n"
        \\        t "$s get"
        \\        $s close
        \\    }
        \\}
        \\set s [zlib stream decompress]
        \\$s put garbage!
        \\t {$s get x}
        \\t {$s get -1}
        \\join $r ,
    ;
    for ([_]interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "789ccb48cdc9c90700062c0215,,,789ccb48cdc9c90700062c0215,,789ccb48cdc9c90700062c0215,789ccb,48cdc9c90700062c0215,789ccb48cdc9c90700062c0215,,789ccb48cdc9c90700062c0215,,,789ccb48cdc9c90700062c0215,ARITH IOVERFLOW {integer value too large to represent},789ccb48cdc9c90700062c0215,789ccb48cdc9c90700062c0215,,ARITH IOVERFLOW {integer value too large to represent},789ccb48cdc9c90700062c0215,TCL VALUE INTEGER,789ccb48cdc9c90700062c0215,68656c6c6f,,68656c6c6f,,,68656c6c6f,68656c,6c6f,68656c6c6f,,68656c6c6f,,68656c6c6f,,ARITH IOVERFLOW {integer value too large to represent},68656c6c6f,68656c6c6f,,ARITH IOVERFLOW {integer value too large to represent},68656c6c6f,TCL VALUE INTEGER,68656c6c6f,TCL VALUE INTEGER,TCL ZLIB DATA",
        "789ccb48cdc9c90700062c0215,,789ccb48cdc9c90700062c0215,,,789ccb48cdc9c90700062c0215,789ccb,48cdc9c90700062c0215,789ccb48cdc9c90700062c0215,,789ccb48cdc9c90700062c0215,,789ccb48cdc9c90700062c0215,,ARITH IOVERFLOW {integer value too large to represent},789ccb48cdc9c90700062c0215,ARITH IOVERFLOW {integer value too large to represent},789ccb48cdc9c90700062c0215,789ccb48cdc9c90700062c0215,,TCL VALUE NUMBER,789ccb48cdc9c90700062c0215,68656c6c6f,,68656c6c6f,,,68656c6c6f,68656c,6c6f,68656c6c6f,,68656c6c6f,,68656c6c6f,,ARITH IOVERFLOW {integer value too large to represent},68656c6c6f,ARITH IOVERFLOW {integer value too large to represent},68656c6c6f,68656c6c6f,,TCL VALUE NUMBER,68656c6c6f,TCL VALUE NUMBER,TCL ZLIB DATA",
    }) |v, want| {
        var it: Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "zlib: a stream checks the option names before the values (#2599)" {
    const script =
        \\set r {}
        \\foreach c {{compress -level 99 -x 1} {gzip -level 99 -x 1} {gzip -header x -x 1} {gzip -header x -level 99} {gzip -level 99 -header x} {gzip -header x -header {}} {compress -level x -level 5} {compress -level 5 -level x} {decompress -dictionary {} -level 99}} {
        \\    if {[catch {zlib stream {*}$c} m o]} {lappend r "$m | [lrange [dict get $o -errorcode] 0 2]"} else {lappend r ok; $m close}
        \\}
        \\join $r ,
    ;
    for ([_]interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "bad option \"-x\": must be -dictionary or -level | TCL LOOKUP INDEX,bad option \"-x\": must be -header or -level | TCL LOOKUP INDEX,bad option \"-x\": must be -header or -level | TCL LOOKUP INDEX,level must be 0 to 9 | TCL VALUE COMPRESSIONLEVEL,level must be 0 to 9 | TCL VALUE COMPRESSIONLEVEL,ok,ok,expected integer but got \"x\" | TCL VALUE INTEGER,bad option \"-level\": must be -dictionary | TCL LOOKUP INDEX",
        "bad option \"-x\": must be -dictionary or -level | TCL LOOKUP INDEX,bad option \"-x\": must be -header or -level | TCL LOOKUP INDEX,bad option \"-x\": must be -header or -level | TCL LOOKUP INDEX,level must be 0 to 9 | TCL VALUE COMPRESSIONLEVEL,level must be 0 to 9 | TCL VALUE COMPRESSIONLEVEL,ok,ok,expected integer but got \"x\" | TCL VALUE NUMBER,bad option \"-level\": must be -dictionary | TCL LOOKUP INDEX",
    }) |v, want| {
        var it: Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "zlib: a compute limit error of a stream put goes up" {
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("set big [zlib gzip [string repeat abcdefgh 200000]]; set s [zlib stream gunzip]");
    it.compute_limit = 20;
    _ = try it.eval("$s put $big");
    try std.testing.expectError(error.TclError, it.eval("$s get"));
    try std.testing.expect(!std.mem.eql(u8, "data error", try it.str(it.result)));
}

test "zlib: a decompress stream gives the bytes of one decode at any split of its input (#2533)" {
    const got = try evalOk(
        \\set data {}
        \\for {set i 0} {$i < 30000} {incr i} { append data "[expr {($i * 7919) % 1013}] [expr {$i % 5 ? {abc} : {xyz}}]\n" }
        \\set dict [string range $data 0 4000]
        \\set ok 1
        \\set seed 2533
        \\foreach mode {gunzip decompress inflate} pack {gzip compress deflate} {
        \\    set z [zlib $pack $data]
        \\    for {set round 0} {$round < 6} {incr round} {
        \\        set s [zlib stream $mode]
        \\        set out {}
        \\        set i 0
        \\        while {$i < [string length $z]} {
        \\            set seed [expr {($seed * 1103515245 + 12345) % 2147483648}]
        \\            set n [expr {1 + $seed % 7000}]
        \\            $s put [string range $z $i [expr {$i + $n - 1}]]
        \\            incr i $n
        \\            append out [$s get]
        \\        }
        \\        append out [$s get]
        \\        $s close
        \\        if {$out ne $data} { set ok "$mode $round" }
        \\    }
        \\}
        \\set s [zlib stream inflate -dictionary $dict]
        \\set z [zlib stream deflate -dictionary $dict]
        \\$z put $data
        \\$z finalize
        \\set zz [$z get]
        \\$z close
        \\set out {}
        \\for {set i 0} {$i < [string length $zz]} {incr i 333} { $s put [string range $zz $i $i+332]; append out [$s get] }
        \\$s close
        \\if {$out ne $data} { set ok dict }
        \\set ok
    );
    defer std.testing.allocator.free(got);
    try std.testing.expectEqualStrings("1", got);
}

test "zlib: a decompress stream drops what it gave (#2660)" {
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const got = try it.eval(
        \\set ok {}
        \\foreach pack {gzip compress deflate} mode {gunzip decompress inflate} {
        \\    set s [zlib stream $pack]
        \\    set sum 0
        \\    for {set i 0} {$i < 200} {incr i} {
        \\        set part [string repeat "$i abcdefgh [expr {$i * 7919}]\n" 2000]
        \\        set sum [zlib crc32 $part $sum]
        \\        $s put $part
        \\    }
        \\    $s finalize
        \\    set z [$s get]
        \\    $s close
        \\    set $mode [zlib stream $mode]
        \\    [set $mode] put $z
        \\    set got 0
        \\    while {[set b [[set $mode] get 10000]] ne ""} { set got [zlib crc32 $b $got] }
        \\    lappend ok [expr {$got == $sum}] [[set $mode] eof]
        \\    if {$mode eq "gunzip"} { lappend ok [expr {[$gunzip checksum] == $sum}] }
        \\}
        \\set ok
    );
    try std.testing.expectEqualStrings("1 1 1 1 1 1 1", try it.str(got));
    for ([_][]const u8{ "gunzip", "decompress", "inflate" }) |name| {
        const command = it.findCommand(try it.str(try it.getVar(name))) orelse return error.NoStream;
        const s: *Stream = @ptrCast(@alignCast(command.ctx.?));
        // Each stream gave about 10 MB.
        try std.testing.expect(s.output.capacity + s.dec.capacity + s.input.capacity <= 2 * stream_step);
    }
}

test "zlib: the header, the checksum, and eof of a stream that has more to give (#2660)" {
    // The same as tclsh 8.6.14, but for `comment`. The header has no `size`.
    const got = try evalOk(
        \\set data {}
        \\for {set i 0} {$i < 200000} {incr i} { append data [expr {$i * 7919 % 100003}] }
        \\set s [zlib stream gunzip]
        \\$s put [zlib gzip $data -header {filename a.txt comment hi time 1000000000}]
        \\set r [list [string length [$s get 10]] [expr {[$s checksum] == [zlib crc32 [string range $data 0 9]]}] [$s eof] [$s header]]
        \\set rest [expr {[string length $data] - 10}]
        \\lappend r [expr {[string length [$s get $rest]] == $rest}] [expr {[$s checksum] == [zlib crc32 $data]}] [$s eof] [dict exists [$s header] size] [string length [$s get]]
    );
    defer std.testing.allocator.free(got);
    try std.testing.expectEqualStrings("10 1 0 {crc 0 comment hi filename a.txt os 0 time 1000000000 type binary} 1 1 1 0 0", got);
}
