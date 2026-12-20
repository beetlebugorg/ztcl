//! The encoding slots of the stubs table of Tcl 8.6. The native path
//! (`stubs.zig`) and the WebAssembly path (`wasm_stubs.zig`) use this
//! one file.
//!
//! The built-in encodings are the ones with no table: `utf-8`,
//! `iso8859-1`, `ascii`, `identity`, and `unicode` (UTF-16 in the byte
//! order of the host). The other encodings are the ones of ztcl
//! (`enc.zig`): the tables of the `.enc` files at each level, and the
//! forms of Unicode at the levels of Tcl 9. A package can add an
//! encoding with Tcl_CreateEncoding: its two procs convert the text, and
//! a later encoding of the same name hides the earlier one. `encoding
//! names` of ztcl lists the encodings of packages. A `Tcl_Encoding` is
//! the address of an `Enc`.
//!
//! The conversions of each level are the ones of `convert9.zig`, over
//! the encodings of `enc.zig`, with the rules of the level.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const abi = @import("abi.zig");
const builtin = @import("builtin");
const obj = @import("obj.zig");
const convert9 = @import("convert9.zig");
const enc = @import("../enc.zig");
const api = @import("api.zig");

const Obj = obj.Obj;
const Interp = obj.Interp;
const DString = obj.DString;
const OK = obj.OK;
const ERROR = obj.ERROR;
const gpa = std.heap.c_allocator;
const panicText = obj.panicText;

/// The slots of this file for the table builder of `table.zig`.
pub const slots = @This();

const START: c_int = 0x01;
const END: c_int = 0x02;
const NO_TERMINATE: c_int = 0x08;
const CHAR_LIMIT: c_int = 0x10;
const NOSPACE: c_int = -4;

pub const ConvertProc = *const fn (?*anyopaque, [*]const u8, c_int, c_int, ?*?*anyopaque, [*]u8, c_int, ?*c_int, ?*c_int, ?*c_int) callconv(.c) c_int;
pub const FreeProc = *const fn (?*anyopaque) callconv(.c) void;

/// `Tcl_EncodingType`.
pub const EncodingType = extern struct {
    name: ?[*:0]const u8,
    to_utf: ?ConvertProc,
    from_utf: ?ConvertProc,
    free: ?FreeProc,
    client_data: ?*anyopaque,
    null_size: c_int,
};

const Kind = enum { utf8, latin1, ascii, identity, unicode, package, ztcl };

const Enc = struct {
    name: [:0]const u8,
    kind: Kind,
    /// The type of an encoding of a package.
    type: EncodingType = undefined,
    /// The encoding of ztcl of the kind `.ztcl`.
    k9: convert9.Kind = .utf8,
    refs: usize = 1,
};

var utf8: Enc = .{ .name = "utf-8", .kind = .utf8 };
var latin1: Enc = .{ .name = "iso8859-1", .kind = .latin1 };
var ascii: Enc = .{ .name = "ascii", .kind = .ascii };
var identity: Enc = .{ .name = "identity", .kind = .identity };
var unicode: Enc = .{ .name = "unicode", .kind = .unicode };
const builtins = [_]*Enc{ &ascii, &identity, &latin1, &unicode, &utf8 };

var made: std.ArrayList(*Enc) = .empty;
var lock: std.atomic.Mutex = .unlocked;
var system: *Enc = &utf8;
var default_dir: ?[:0]u8 = null;
var search_path: ?*Obj = null;

fn lockAll() void {
    while (!lock.tryLock()) {}
}

fn find(name: []const u8) ?*Enc {
    lockAll();
    defer lock.unlock();
    var i = made.items.len;
    while (i > 0) {
        i -= 1;
        const e = made.items[i];
        if (std.mem.eql(u8, e.name, name)) {
            e.refs += 1;
            return e;
        }
    }
    for (builtins) |e| if (std.mem.eql(u8, e.name, name)) return e;
    // The tables of the .enc files, and at Tcl 9 the forms of Unicode.
    // Tcl 8.6 has no `binary` and no form of Unicode but `unicode`.
    {
        const k = convert9.kindOf(name) orelse return null;
        if (!wide and k != .table) return null;
        const e = gpa.create(Enc) catch panicText("out of memory");
        e.* = .{ .name = gpa.dupeSentinel(u8, name, 0) catch panicText("out of memory"), .kind = .ztcl, .k9 = k };
        made.append(gpa, e) catch panicText("out of memory");
        return e;
    }
}

/// The C API of Tcl 9 converts with the rules of `convert9.zig`.
const wide = abi.version != .@"8.6";

fn kind9(e: *Enc) convert9.Kind {
    return switch (e.kind) {
        .utf8 => .utf8,
        .latin1 => .latin1,
        .ascii => .ascii,
        .identity => .identity,
        .unicode => .{ .form = .{ .unit = .utf16, .le = builtin.cpu.arch.endian() == .little } },
        .ztcl => e.k9,
        .package => unreachable,
    };
}

fn encOf(h: ?*anyopaque) *Enc {
    return if (h) |p| @ptrCast(@alignCast(p)) else system;
}

pub fn Tcl_GetEncoding(ip: ?*Interp, name: ?[*:0]const u8) callconv(.c) ?*anyopaque {
    const n = if (name) |p| std.mem.span(p) else return system;
    if (find(n)) |e| return e;
    if (ip) |i| {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(gpa);
        out.print(gpa, "unknown encoding \"{s}\"", .{n}) catch panicText("out of memory");
        obj.setResultText(i, out.items);
    }
    return null;
}

pub fn Tcl_FreeEncoding(h: ?*anyopaque) callconv(.c) void {
    const e: *Enc = @ptrCast(@alignCast(h orelse return));
    if (e.kind != .package) return;
    lockAll();
    e.refs -= 1;
    const last = e.refs == 0;
    if (last) {
        if (std.mem.indexOfScalar(*Enc, made.items, e)) |k| _ = made.orderedRemove(k);
    }
    lock.unlock();
    if (!last) return;
    if (e.type.free) |f| f(e.type.client_data);
    gpa.free(e.name);
    gpa.destroy(e);
}

pub fn Tcl_GetEncodingName(h: ?*anyopaque) callconv(.c) [*:0]const u8 {
    return encOf(h).name.ptr;
}

pub fn Tcl_GetEncodingNames(ip: *Interp) callconv(.c) void {
    const l = obj.Tcl_NewListObj(0, null);
    var names: std.ArrayList([]const u8) = .empty;
    defer names.deinit(gpa);
    for (builtins) |e| names.append(gpa, e.name) catch panicText("out of memory");
    lockAll();
    for (made.items) |e| {
        for (names.items) |n| {
            if (std.mem.eql(u8, n, e.name)) break;
        } else names.append(gpa, e.name) catch panicText("out of memory");
    }
    for (names.items) |n| _ = obj.Tcl_ListObjAppendElement(null, l, obj.Tcl_NewStringObj(n.ptr, @intCast(n.len)));
    lock.unlock();
    obj.Tcl_SetObjResult(ip, l);
}

pub fn Tcl_GetEncodingFromObj(ip: ?*Interp, o: *Obj, out: *?*anyopaque) callconv(.c) c_int {
    const t = obj.text(o);
    const z = gpa.dupeSentinel(u8, t, 0) catch panicText("out of memory");
    defer gpa.free(z);
    out.* = Tcl_GetEncoding(ip, z.ptr) orelse return ERROR;
    return OK;
}

pub fn Tcl_SetSystemEncoding(ip: ?*Interp, name: ?[*:0]const u8) callconv(.c) c_int {
    const n = name orelse {
        system = &utf8;
        return OK;
    };
    if (n[0] == 0) {
        system = &utf8;
        return OK;
    }
    const h = Tcl_GetEncoding(ip, n) orelse return ERROR;
    const old = system;
    system = @ptrCast(@alignCast(h));
    Tcl_FreeEncoding(old);
    if (ip) |i| setScriptSystem(i, std.mem.span(n));
    return OK;
}

/// Gives the system encoding to `encoding system` of the interp too, as
/// in Tcl, where both read one value. The result stays as it was.
fn setScriptSystem(ip: *Interp, name: []const u8) void {
    const host = @import("host.zig");
    const st = host.Tcl_SaveInterpState(ip, OK);
    const words = [_]*Obj{
        obj.Tcl_NewStringObj("encoding", 8),
        obj.Tcl_NewStringObj("system", 6),
        obj.Tcl_NewStringObj(name.ptr, @intCast(name.len)),
    };
    for (words) |w| obj.incr(w);
    _ = host.Tcl_EvalObjv(ip, 3, &words, 0x20000);
    for (words) |w| obj.decr(w);
    _ = host.Tcl_RestoreInterpState(ip, st);
}

pub fn Tcl_CreateEncoding(t: *const EncodingType) callconv(.c) ?*anyopaque {
    const e = gpa.create(Enc) catch panicText("out of memory");
    e.* = .{ .name = gpa.dupeSentinel(u8, std.mem.span(t.name orelse ""), 0) catch panicText("out of memory"), .kind = .package, .type = t.* };
    lockAll();
    defer lock.unlock();
    // The reference is the one of the caller. The encoding leaves the
    // list when its last reference goes.
    made.append(gpa, e) catch panicText("out of memory");
    if (!api.stubs_module) enc.package_names = &packageNames;
    return e;
}

/// The names of the encodings of packages, for `encoding names`.
fn packageNames(a: std.mem.Allocator) std.mem.Allocator.Error![]const []const u8 {
    lockAll();
    defer lock.unlock();
    var out: std.ArrayList([]const u8) = .empty;
    for (made.items) |e| {
        if (e.kind == .package) try out.append(a, try a.dupe(u8, e.name));
    }
    return out.items;
}

/// The system encoding of the environment of the process, as
/// `enc.fromEnvironment` gives it from LC_ALL, LC_CTYPE, and LANG.
pub fn Tcl_GetEncodingNameFromEnvironment(ds: *DString) callconv(.c) [*:0]const u8 {
    obj.Tcl_DStringInit(ds);
    obj.dsAppend(ds, envName(processEnv()));
    return @ptrCast(ds.string);
}

/// The encoding name of the locale variables of `env`. Windows gives
/// utf-8, as Tcl 9 on Windows 10 and later does. A build that cannot read
/// the environment, such as a package in wasm, gives utf-8 too: the
/// encoding of the locale of most hosts, and not the iso8859-1 of a C
/// locale that no variable set (#2529).
fn envName(env: []const [:0]const u8) []const u8 {
    if (builtin.os.tag == .windows or !envReadable()) return "utf-8";
    return enc.envEncoding(env);
}

/// True when `processEnv` can read the environment of the process. A
/// package in wasm has an `environ` of wasi-libc, but the engine gives it
/// no variables.
fn envReadable() bool {
    return builtin.link_libc and builtin.os.tag != .windows and !builtin.cpu.arch.isWasm();
}

/// The locale variables of the environment of the process.
fn processEnv() []const [:0]const u8 {
    const S = struct {
        threadlocal var buf: [3][:0]const u8 = undefined;
    };
    if (comptime !envReadable()) return &.{};
    var n: usize = 0;
    var p = std.c.environ;
    while (p[0]) |e| : (p += 1) {
        const pair = std.mem.span(e);
        for ([_][]const u8{ "LC_ALL=", "LC_CTYPE=", "LANG=" }) |k| {
            if (std.mem.startsWith(u8, pair, k) and n < S.buf.len) {
                S.buf[n] = pair;
                n += 1;
            }
        }
    }
    return S.buf[0..n];
}

/// `Tcl_GetEncodingNameForUser` of Tcl 9: the encoding of the user. On
/// Unix it is the encoding of the environment, as in Tcl.
pub fn Tcl_GetEncodingNameForUser(ds: *DString) callconv(.c) [*:0]const u8 {
    return Tcl_GetEncodingNameFromEnvironment(ds);
}

test "Tcl_GetEncodingNameFromEnvironment reads the locale variables" {
    // On Windows the name comes from the code page, as in Tcl, and the
    // locale variables have no part in it (#2419).
    const c_name = if (builtin.os.tag == .windows or !envReadable()) "utf-8" else "iso8859-1";
    try std.testing.expectEqualStrings(c_name, envName(&.{"LANG=C"}));
    try std.testing.expectEqualStrings(c_name, envName(&.{}));
    try std.testing.expectEqualStrings("utf-8", envName(&.{ "LC_ALL=", "LANG=en_US.UTF-8" }));
}

pub fn Tcl_GetDefaultEncodingDir() callconv(.c) ?[*:0]const u8 {
    return if (default_dir) |d| d.ptr else null;
}

pub fn Tcl_SetDefaultEncodingDir(path: ?[*:0]const u8) callconv(.c) void {
    if (default_dir) |d| gpa.free(d);
    default_dir = if (path) |p| gpa.dupeSentinel(u8, std.mem.span(p), 0) catch panicText("out of memory") else null;
}

pub fn Tcl_GetEncodingSearchPath() callconv(.c) *Obj {
    if (search_path == null) {
        search_path = obj.Tcl_NewListObj(0, null);
        obj.incr(search_path.?);
    }
    return search_path.?;
}

pub fn Tcl_SetEncodingSearchPath(path: *Obj) callconv(.c) c_int {
    if (obj.toList(null, path) == null) return ERROR;
    obj.incr(path);
    if (search_path) |old| obj.decr(old);
    search_path = path;
    return OK;
}

// ---- Conversions ----

/// The bytes of the terminator of text in the encoding `h`.
pub fn nullLength(h: ?*anyopaque) usize {
    const e = encOf(h);
    return nullSize(e);
}

fn nullSize(e: *Enc) usize {
    return switch (e.kind) {
        .package => @intCast(@max(e.type.null_size, 1)),
        else => convert9.nullSize(kind9(e)),
    };
}

/// The byte count of external text that ends with `size` zero bytes.
fn externalLen(src: [*]const u8, size: usize) usize {
    var n: usize = 0;
    while (true) : (n += size) {
        if (std.mem.allEqual(u8, src[n..][0..size], 0)) return n;
    }
}

fn convert(ip: ?*Interp, h: ?*anyopaque, to: bool, src0: ?[*]const u8, len: abi.Size, flags0: c_int, state: ?*?*anyopaque, dst: [*]u8, dst_len: abi.Size, read: ?*c_int, wrote: ?*c_int, chars: ?*c_int) c_int {
    _ = ip;
    const e = encOf(h);
    var flags = flags0;
    if (state == null) flags |= START | END;
    const src: [*]const u8 = src0 orelse "";
    const n: usize = if (src0 == null) 0 else if (len >= 0) @intCast(len) else if (to) externalLen(src, nullSize(e)) else std.mem.len(@as([*:0]const u8, @ptrCast(src)));
    const term: usize = if (flags & NO_TERMINATE != 0) 0 else if (to) 1 else nullSize(e);
    const room: usize = @intCast(@max(dst_len, 0));
    const space = room -| term;
    const max_chars: usize = if (flags & CHAR_LIMIT != 0 and chars != null) @intCast(@max(chars.?.*, 0)) else std.math.maxInt(usize);
    if (e.kind == .package) {
        const p = (if (to) e.type.to_utf else e.type.from_utf) orelse return OK;
        var r: c_int = 0;
        var w: c_int = 0;
        var c: c_int = 0;
        var st: ?*anyopaque = null;
        const rc = p(e.type.client_data, src, @intCast(n), flags, state orelse &st, dst, @intCast(space), &r, &w, &c);
        if (term > 0 and room >= term) @memset(dst[@intCast(w)..][0..term], 0);
        if (read) |x| x.* = r;
        if (wrote) |x| x.* = w;
        if (chars) |x| x.* = c;
        return rc;
    }
    var st: usize = if (state) |p| @intFromPtr(p.*) else 0;
    const k = kind9(e);
    const g = if (to) convert9.toUtf(k, src[0..n], flags, &st, dst[0..space], max_chars) else convert9.fromUtf(k, src[0..n], flags, &st, dst[0..space]);
    if (state) |p| p.* = @ptrFromInt(st);
    if (term > 0 and room >= term) @memset(dst[g.wrote..][0..term], 0);
    if (read) |x| x.* = @intCast(g.read);
    if (wrote) |x| x.* = @intCast(g.wrote);
    if (chars) |x| x.* = @intCast(g.chars);
    return g.rc;
}

pub fn Tcl_ExternalToUtf(ip: ?*Interp, h: ?*anyopaque, src: ?[*]const u8, len: abi.Size, flags: c_int, state: ?*?*anyopaque, dst: [*]u8, dst_len: abi.Size, read: ?*c_int, wrote: ?*c_int, chars: ?*c_int) callconv(.c) c_int {
    return convert(ip, h, true, src, len, flags, state, dst, dst_len, read, wrote, chars);
}

pub fn Tcl_UtfToExternal(ip: ?*Interp, h: ?*anyopaque, src: ?[*]const u8, len: abi.Size, flags: c_int, state: ?*?*anyopaque, dst: [*]u8, dst_len: abi.Size, read: ?*c_int, wrote: ?*c_int, chars: ?*c_int) callconv(.c) c_int {
    return convert(ip, h, false, src, len, flags, state, dst, dst_len, read, wrote, chars);
}

/// The whole conversion of `src` into `ds`, in steps of the free space
/// of the DString.
fn convertAll(h: ?*anyopaque, to: bool, src0: ?[*]const u8, len: abi.Size, ds: *DString) [*:0]u8 {
    obj.Tcl_DStringInit(ds);
    const e = encOf(h);
    const src: [*]const u8 = src0 orelse "";
    var n: usize = if (src0 == null) 0 else if (len >= 0) @intCast(len) else if (to) externalLen(src, nullSize(e)) else std.mem.len(@as([*:0]const u8, @ptrCast(src)));
    var at: usize = 0;
    var state: ?*anyopaque = null;
    var flags: c_int = START | END;
    while (true) {
        const free: usize = @as(usize, @intCast(ds.space)) - @as(usize, @intCast(ds.length));
        var r: c_int = 0;
        var w: c_int = 0;
        const rc = convert(null, h, to, src + at, @intCast(n), flags, &state, ds.string + @as(usize, @intCast(ds.length)), @intCast(free), &r, &w, null);
        ds.length += w;
        at += @intCast(r);
        n -= @intCast(r);
        flags &= ~START;
        if (rc != NOSPACE or (r == 0 and w == 0 and free > 16)) break;
        obj.dsReserve(ds, @as(usize, @intCast(ds.space)) * 2);
    }
    // The text ends with the zero bytes of the encoding.
    const term: usize = if (to) 1 else nullSize(e);
    obj.dsReserve(ds, @as(usize, @intCast(ds.length)) + term);
    @memset(ds.string[@intCast(ds.length)..][0..term], 0);
    return @ptrCast(ds.string);
}

pub fn Tcl_ExternalToUtfDString(h: ?*anyopaque, src: ?[*]const u8, len: abi.Size, ds: *DString) callconv(.c) [*:0]u8 {
    return convertAll(h, true, src, len, ds);
}

pub fn Tcl_UtfToExternalDString(h: ?*anyopaque, src: ?[*]const u8, len: abi.Size, ds: *DString) callconv(.c) [*:0]u8 {
    return convertAll(h, false, src, len, ds);
}

/// `Tcl_WinUtfToTChar` of Encoding.3: UTF-8 to the TCHAR of Windows (UTF-16
/// with UNICODE), in `ds`. A negative `len` means up to
/// the zero byte.
pub fn Tcl_WinUtfToTChar(src: ?[*]const u8, len: c_int, ds: *DString) callconv(.c) [*:0]u8 {
    return convertAll(&unicode, false, src, len, ds);
}

/// `Tcl_WinTCharToUtf` of Encoding.3: the TCHAR text `src` of `len`
/// bytes to UTF-8 in `ds`. A negative `len` means up to the zero TCHAR.
pub fn Tcl_WinTCharToUtf(src: ?[*]const u8, len: c_int, ds: *DString) callconv(.c) [*:0]u8 {
    return convertAll(&unicode, true, src, len, ds);
}

test "Tcl_WinUtfToTChar and Tcl_WinTCharToUtf go between UTF-8 and UTF-16" {
    var ds: DString = undefined;
    const w = Tcl_WinUtfToTChar("h\xc3\xa9\xf0\x9f\x98\x80", -1, &ds);
    try std.testing.expectEqual(@as(c_int, 8), ds.length);
    const want = [_]u16{ 'h', 0xe9, 0xd83d, 0xde00, 0 };
    try std.testing.expectEqualSlices(u8, std.mem.sliceAsBytes(&want), w[0..10]);
    var back: DString = undefined;
    const u = Tcl_WinTCharToUtf(w, -1, &back);
    // At Tcl 8.6, a character above U+FFFF comes back as the forms of
    // its two surrogate halves. At Tcl 9, it is one character (#2429).
    const round = if (api.level == .v8_6) "h\xc3\xa9\xed\xa0\xbd\xed\xb8\x80" else "h\xc3\xa9\xf0\x9f\x98\x80";
    try std.testing.expectEqualStrings(round, std.mem.span(u));
    const part = Tcl_WinTCharToUtf(w, 4, &back);
    try std.testing.expectEqualStrings("h\xc3\xa9", std.mem.span(part));
    obj.Tcl_DStringFree(&ds);
    obj.Tcl_DStringFree(&back);
}
