//! The optional `ztcl::win::registry` command: the registry of Windows
//! (capability `registry`, part of ztcl#111).
//!
//!     ztcl::win::registry get key name      ;# "" is the default value
//!     ztcl::win::registry set key ?name value ?type??
//!     ztcl::win::registry type key name
//!     ztcl::win::registry delete key ?name?
//!     ztcl::win::registry keys key ?pattern?
//!     ztcl::win::registry values key ?pattern?
//!
//! WARNING: the registry holds the settings of the user and of the
//! system, and a key such as `Run` starts a program at the next login.
//! The command reaches only the keys of `Interp.hosts.registry_allow` and the
//! keys below them, so the embedder lists the keys of its app. An empty
//! list reaches no key.
//!
//! A key is a root and a path, with `\` or `/` between the parts:
//! `HKEY_CURRENT_USER\Software\App`. The roots are `HKEY_CLASSES_ROOT`,
//! `HKEY_CURRENT_USER`, `HKEY_LOCAL_MACHINE`, `HKEY_USERS`, and
//! `HKEY_CURRENT_CONFIG`, and the short forms `HKCR`, `HKCU`, `HKLM`,
//! `HKU`, and `HKCC`. The check of the list compares the long form of
//! the root and the path, with no regard to case, part by part.
//!
//! The values, as in the `registry` package of Tcl: `sz` and
//! `expand_sz` are strings, `dword` and `qword` are integers,
//! `multi_sz` is a list, and `binary` and the other types are byte
//! strings (each byte is the character of its code). `set` makes the
//! key when it is absent, and its default type is `sz`. `delete` of a
//! key removes the key and each key below it. An absent key or value is
//! the error `ZTCL REGISTRY NOENT`, and a key outside the list is
//! `ZTCL REGISTRY DENIED`.
//!
//! `package require registry` gives the `registry` command of Tcl
//! (package `registry` 1.3.5 of Tcl 8.6, 1.4 and `tcl::registry` of Tcl
//! 9.1) on the same capability and list: see
//! `cmdTcl`.
//!
//! The command exists only on Windows.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const builtin = @import("builtin");
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const Interp = interp.Interp;
const Value = value.Value;
const Error = interp.Error;

pub const supported = builtin.os.tag == .windows;

const HKEY = *opaque {};
const LSTATUS = i32;
extern "advapi32" fn RegOpenKeyExW(key: HKEY, sub: ?[*:0]const u16, opts: u32, sam: u32, out: *HKEY) callconv(.winapi) LSTATUS;
extern "advapi32" fn RegCreateKeyExW(key: HKEY, sub: [*:0]const u16, reserved: u32, class: ?[*:0]const u16, opts: u32, sam: u32, sec: ?*anyopaque, out: *HKEY, disp: ?*u32) callconv(.winapi) LSTATUS;
extern "advapi32" fn RegQueryValueExW(key: HKEY, name: [*:0]const u16, reserved: ?*u32, kind: ?*u32, data: ?[*]u8, len: ?*u32) callconv(.winapi) LSTATUS;
extern "advapi32" fn RegSetValueExW(key: HKEY, name: [*:0]const u16, reserved: u32, kind: u32, data: [*]const u8, len: u32) callconv(.winapi) LSTATUS;
extern "advapi32" fn RegDeleteValueW(key: HKEY, name: [*:0]const u16) callconv(.winapi) LSTATUS;
extern "advapi32" fn RegDeleteTreeW(key: HKEY, sub: ?[*:0]const u16) callconv(.winapi) LSTATUS;
extern "advapi32" fn RegEnumKeyExW(key: HKEY, index: u32, name: [*]u16, len: *u32, reserved: ?*u32, class: ?[*]u16, class_len: ?*u32, time: ?*u64) callconv(.winapi) LSTATUS;
extern "advapi32" fn RegEnumValueW(key: HKEY, index: u32, name: [*]u16, len: *u32, reserved: ?*u32, kind: ?*u32, data: ?[*]u8, data_len: ?*u32) callconv(.winapi) LSTATUS;
extern "advapi32" fn RegCloseKey(key: HKEY) callconv(.winapi) LSTATUS;
extern "kernel32" fn FormatMessageW(flags: u32, source: ?*const anyopaque, id: u32, lang: u32, buf: [*]u16, size: u32, args: ?*anyopaque) callconv(.winapi) u32;

const KEY_READ = 0x20019;
const KEY_WRITE = 0x20006;
const DELETE = 0x10000;
const ERROR_FILE_NOT_FOUND = 2;
const ERROR_ACCESS_DENIED = 5;
const ERROR_MORE_DATA = 234;
const ERROR_NO_MORE_ITEMS = 259;

const Type = enum(u32) { none = 0, sz = 1, expand_sz = 2, binary = 3, dword = 4, dword_big_endian = 5, link = 6, multi_sz = 7, resource_list = 8, full_resource_descriptor = 9, resource_requirements_list = 10, qword = 11 };

const roots = [_]struct { long: []const u8, short: []const u8, bits: u32 }{
    .{ .long = "HKEY_CLASSES_ROOT", .short = "HKCR", .bits = 0x80000000 },
    .{ .long = "HKEY_CURRENT_USER", .short = "HKCU", .bits = 0x80000001 },
    .{ .long = "HKEY_LOCAL_MACHINE", .short = "HKLM", .bits = 0x80000002 },
    .{ .long = "HKEY_USERS", .short = "HKU", .bits = 0x80000003 },
    .{ .long = "HKEY_CURRENT_CONFIG", .short = "HKCC", .bits = 0x80000005 },
};

/// A key: the index of its root and its path with `\` between the parts.
pub const Key = struct { root: usize, path: []const u8 };

/// Parses a key, or gives null for a bad root.
pub fn parseKey(a: std.mem.Allocator, text: []const u8) !?Key {
    const cut = std.mem.indexOfAny(u8, text, "\\/") orelse text.len;
    const head = text[0..cut];
    const root = for (roots, 0..) |r, i| {
        if (std.ascii.eqlIgnoreCase(head, r.long) or std.ascii.eqlIgnoreCase(head, r.short)) break i;
    } else return null;
    var path: std.ArrayList(u8) = .empty;
    var parts = std.mem.tokenizeAny(u8, if (cut < text.len) text[cut + 1 ..] else "", "\\/");
    while (parts.next()) |p| {
        if (path.items.len > 0) try path.append(a, '\\');
        try path.appendSlice(a, p);
    }
    return .{ .root = root, .path = path.items };
}

/// True when `key` is an entry of the list or below one.
pub fn allowed(a: std.mem.Allocator, list: []const []const u8, key: Key) !bool {
    for (list) |entry| {
        const e = (try parseKey(a, entry)) orelse continue;
        if (e.root != key.root) continue;
        if (e.path.len == 0) return true;
        if (key.path.len < e.path.len or !std.ascii.eqlIgnoreCase(key.path[0..e.path.len], e.path)) continue;
        if (key.path.len == e.path.len or key.path[e.path.len] == '\\') return true;
    }
    return false;
}

pub fn register(it: *Interp) std.mem.Allocator.Error!void {
    if (comptime supported) {
        try it.register("ztcl::win::registry", cmdRegistry);
        // `package require registry` renames it to `::registry`
        // (src/lib/registry.tcl).
        try it.register("ztcl::win::tclregistry", cmdTcl);
        // Tcl 9.1 has `tcl::registry` with no package.
        if (it.tcl9()) try it.register("tcl::registry", cmdTcl);
    }
}

const usage = "ztcl::win::registry delete|get|keys|set|type|values key ?arg ...?";

fn cmdRegistry(it: *Interp, args: []const Value, _: ?*interp.Cmd) Error!Value {
    if (args.len < 3) return it.wrongArgs(usage);
    const sub = try it.str(args[1]);
    const a = it.alloc();
    const text = try it.str(args[2]);
    const key = (try parseKey(a, text)) orelse return it.failCode("ZTCL REGISTRY KEY", "bad key \"{s}\": the root must be HKEY_CLASSES_ROOT, HKEY_CURRENT_USER, HKEY_LOCAL_MACHINE, HKEY_USERS, or HKEY_CURRENT_CONFIG", .{text});
    if (!try allowed(a, it.hosts.registry_allow, key)) return it.failCode("ZTCL REGISTRY DENIED", "the embedder did not allow the key \"{s}\"", .{text});
    if (std.mem.eql(u8, sub, "get")) {
        if (args.len != 4) return it.wrongArgs("ztcl::win::registry get key name");
        const h = try open(it, key, KEY_READ, text);
        defer _ = RegCloseKey(h);
        const v = try query(it, h, try it.str(args[3]), text);
        return decode(it, v.kind, v.data);
    }
    if (std.mem.eql(u8, sub, "type")) {
        if (args.len != 4) return it.wrongArgs("ztcl::win::registry type key name");
        const h = try open(it, key, KEY_READ, text);
        defer _ = RegCloseKey(h);
        const v = try query(it, h, try it.str(args[3]), text);
        return .{ .str = if (std.enums.fromInt(Type, v.kind)) |t| @tagName(t) else "none" };
    }
    if (std.mem.eql(u8, sub, "set")) {
        if (args.len != 3 and args.len != 5 and args.len != 6) return it.wrongArgs("ztcl::win::registry set key ?name value ?type??");
        var h: HKEY = undefined;
        const wpath = try wide(a, key.path);
        const st = RegCreateKeyExW(rootKey(key.root), wpath, 0, null, 0, KEY_WRITE, null, &h, null);
        if (st != 0) return status(it, st, "could not make the key", text);
        defer _ = RegCloseKey(h);
        if (args.len == 3) return .{ .str = "" };
        const kind_name = if (args.len == 6) try it.str(args[5]) else "sz";
        const kind = std.meta.stringToEnum(Type, kind_name) orelse return it.fail("bad type \"{s}\": must be binary, dword, expand_sz, multi_sz, qword, or sz", .{kind_name});
        const data = try encode(it, kind, args[4]);
        const st2 = RegSetValueExW(h, try wide(a, try it.str(args[3])), 0, @backingInt(kind), data.ptr, @intCast(data.len));
        if (st2 != 0) return status(it, st2, "could not set the value", text);
        return .{ .str = "" };
    }
    if (std.mem.eql(u8, sub, "delete")) {
        if (args.len == 3) {
            if (key.path.len == 0) return it.failCode("ZTCL REGISTRY DENIED", "ztcl::win::registry does not delete a root key", .{});
            // With a name, RegDeleteTreeW removes the key and each key below it.
            const st = RegDeleteTreeW(rootKey(key.root), try wide(a, key.path));
            if (st != 0 and st != ERROR_FILE_NOT_FOUND) return status(it, st, "could not delete the key", text);
            return .{ .str = "" };
        }
        if (args.len != 4) return it.wrongArgs("ztcl::win::registry delete key ?name?");
        const h = try open(it, key, KEY_WRITE, text);
        defer _ = RegCloseKey(h);
        const st = RegDeleteValueW(h, try wide(a, try it.str(args[3])));
        if (st != 0 and st != ERROR_FILE_NOT_FOUND) return status(it, st, "could not delete the value", text);
        return .{ .str = "" };
    }
    if (std.mem.eql(u8, sub, "keys") or std.mem.eql(u8, sub, "values")) {
        if (args.len != 3 and args.len != 4) return it.wrongArgs("ztcl::win::registry keys|values key ?pattern?");
        const pat: ?[]const u8 = if (args.len == 4) try it.str(args[3]) else null;
        const h = try open(it, key, KEY_READ, text);
        defer _ = RegCloseKey(h);
        var out: std.ArrayList(Value) = .empty;
        var buf: [16384]u16 = undefined;
        var i: u32 = 0;
        while (true) : (i += 1) {
            var n: u32 = buf.len;
            const st = if (sub[0] == 'k') RegEnumKeyExW(h, i, &buf, &n, null, null, null, null) else RegEnumValueW(h, i, &buf, &n, null, null, null, null);
            if (st == ERROR_NO_MORE_ITEMS) break;
            if (st != 0) return status(it, st, "could not list the key", text);
            const name = try utf8(a, buf[0..n]);
            if (pat) |p| if (!@import("cmds.zig").globMatch(p, name, true)) continue;
            try out.append(a, .{ .str = name });
        }
        return value.newList(a, out.items);
    }
    return it.fail("bad option \"{s}\": must be delete, get, keys, set, type, or values", .{sub});
}

fn rootKey(i: usize) HKEY {
    const bits: i32 = @bitCast(roots[i].bits);
    return @ptrFromInt(@as(usize, @bitCast(@as(isize, bits))));
}

fn open(it: *Interp, key: Key, sam: u32, text: []const u8) Error!HKEY {
    var h: HKEY = undefined;
    const st = RegOpenKeyExW(rootKey(key.root), if (key.path.len == 0) null else try wide(it.alloc(), key.path), 0, sam, &h);
    if (st != 0) return status(it, st, "could not open the key", text);
    return h;
}

fn status(it: *Interp, st: LSTATUS, what: []const u8, text: []const u8) Error {
    return switch (st) {
        ERROR_FILE_NOT_FOUND => it.failCode("ZTCL REGISTRY NOENT", "{s} \"{s}\": no such key or value", .{ what, text }),
        ERROR_ACCESS_DENIED => it.failCode("ZTCL REGISTRY ACCES", "{s} \"{s}\": permission denied", .{ what, text }),
        else => it.failCode("ZTCL REGISTRY ERROR", "{s} \"{s}\": error {d}", .{ what, text, st }),
    };
}

const Raw = struct { kind: u32, data: []const u8 };

fn query(it: *Interp, h: HKEY, name: []const u8, text: []const u8) Error!Raw {
    const a = it.alloc();
    const w = try wide(a, name);
    var kind: u32 = 0;
    var len: u32 = 0;
    var st = RegQueryValueExW(h, w, null, &kind, null, &len);
    while (true) {
        if (st != 0 and st != ERROR_MORE_DATA) return status(it, st, "could not read the value of", text);
        const data = try a.alloc(u8, len);
        st = RegQueryValueExW(h, w, null, &kind, data.ptr, &len);
        if (st == 0) return .{ .kind = kind, .data = data[0..len] };
    }
}

fn decode(it: *Interp, kind: u32, data: []const u8) Error!Value {
    const a = it.alloc();
    switch (kind) {
        @backingInt(Type.sz), @backingInt(Type.expand_sz) => return .{ .str = try utf8(a, trimNul(units(a, data) catch return error.OutOfMemory)) },
        @backingInt(Type.dword) => if (data.len >= 4) return .{ .int = std.mem.readInt(u32, data[0..4], .little) },
        @backingInt(Type.qword) => if (data.len >= 8) return .{ .int = @bitCast(std.mem.readInt(u64, data[0..8], .little)) },
        @backingInt(Type.multi_sz) => {
            const u = try units(a, data);
            var out: std.ArrayList(Value) = .empty;
            var parts = std.mem.splitScalar(u16, u, 0);
            while (parts.next()) |p| {
                if (p.len == 0) continue;
                try out.append(a, .{ .str = try utf8(a, p) });
            }
            return value.newList(a, out.items);
        },
        else => {},
    }
    // A byte string: each byte is the character of its code.
    var out: std.ArrayList(u8) = .empty;
    for (data) |b| {
        var tmp: [2]u8 = undefined;
        const n = std.unicode.utf8Encode(b, &tmp) catch unreachable;
        try out.appendSlice(a, tmp[0..n]);
    }
    return .{ .str = out.items };
}

fn encode(it: *Interp, kind: Type, v: Value) Error![]const u8 {
    const a = it.alloc();
    switch (kind) {
        .sz, .expand_sz, .link => {
            const w = try wide(a, try it.str(v));
            return std.mem.sliceAsBytes(w[0 .. w.len + 1]);
        },
        .dword => {
            const n = try it.int(v);
            if (n < 0 or n > std.math.maxInt(u32)) return it.fail("expected a dword from 0 to 4294967295 but got \"{d}\"", .{n});
            const out = try a.alloc(u8, 4);
            std.mem.writeInt(u32, out[0..4], @intCast(n), .little);
            return out;
        },
        .qword => {
            const out = try a.alloc(u8, 8);
            std.mem.writeInt(u64, out[0..8], @bitCast(try it.int(v)), .little);
            return out;
        },
        .multi_sz => {
            var out: std.ArrayList(u16) = .empty;
            for (try it.list(v)) |e| {
                const w = try wide(a, try it.str(e));
                try out.appendSlice(a, w);
                try out.append(a, 0);
            }
            try out.append(a, 0);
            return std.mem.sliceAsBytes(out.items);
        },
        else => {
            // A byte string: each character below 256 is one byte.
            const s = try it.str(v);
            var out: std.ArrayList(u8) = .empty;
            const view = std.unicode.Utf8View.init(s) catch return it.fail("a byte string must be valid UTF-8", .{});
            var iter = view.iterator();
            while (iter.nextCodepoint()) |c| {
                if (c > 0xff) return it.fail("a byte string has characters below 256 only", .{});
                try out.append(a, @intCast(c));
            }
            return out.items;
        },
    }
}

fn wide(a: std.mem.Allocator, s: []const u8) Error![:0]const u16 {
    return std.unicode.utf8ToUtf16LeAllocZ(a, s) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => std.unicode.utf8ToUtf16LeAllocZ(a, "") catch return error.OutOfMemory,
    };
}

fn units(a: std.mem.Allocator, data: []const u8) ![]const u16 {
    const out = try a.alloc(u16, data.len / 2);
    for (out, 0..) |*u, i| u.* = std.mem.readInt(u16, data[i * 2 ..][0..2], .little);
    return out;
}

fn trimNul(u: []const u16) []const u16 {
    var n = u.len;
    while (n > 0 and u[n - 1] == 0) n -= 1;
    return u[0..n];
}

fn utf8(a: std.mem.Allocator, u: []const u16) Error![]const u8 {
    return std.unicode.utf16LeToUtf8Alloc(a, u) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        // An unpaired surrogate: the replacement character for each.
        else => {
            var out: std.ArrayList(u8) = .empty;
            var i: usize = 0;
            while (i < u.len) : (i += 1) {
                var c: u21 = u[i];
                if (c >= 0xd800 and c < 0xdc00 and i + 1 < u.len and u[i + 1] >= 0xdc00 and u[i + 1] < 0xe000) {
                    c = 0x10000 + ((c - 0xd800) << 10) + (u[i + 1] - 0xdc00);
                    i += 1;
                } else if (c >= 0xd800 and c < 0xe000) c = 0xfffd;
                var tmp: [4]u8 = undefined;
                const n = std.unicode.utf8Encode(c, &tmp) catch unreachable;
                try out.appendSlice(a, tmp[0..n]);
            }
            return out.items;
        },
    };
}

// The `registry` command of Tcl.
//
//     registry ?-32bit|-64bit? option keyName ?arg ...?
//
// The options, the forms of a key (`ROOT\path`, with `\` only), the
// types, and the error texts are those of the package `registry` 1.3.5
// of Tcl. A key outside `Interp.hosts.registry_allow` gives the error of a key
// that Windows refuses, `unable to open key: Access is denied.`, and so
// does a key of another computer (`\\host\ROOT\path`). `keys KEY NAME`,
// with a NAME of no pattern character, needs only the key KEY\NAME on the
// list: it says if that key exists. `broadcast` sends a message to each
// window of the desktop, outside the keys of the list, so it is an error.

const tcl_roots = [_]struct { name: []const u8, root: ?usize }{
    .{ .name = "HKEY_LOCAL_MACHINE", .root = 2 },
    .{ .name = "HKEY_USERS", .root = 3 },
    .{ .name = "HKEY_CLASSES_ROOT", .root = 0 },
    .{ .name = "HKEY_CURRENT_USER", .root = 1 },
    .{ .name = "HKEY_CURRENT_CONFIG", .root = 4 },
    .{ .name = "HKEY_PERFORMANCE_DATA", .root = null },
    .{ .name = "HKEY_DYN_DATA", .root = null },
};
const tcl_root_list = "HKEY_LOCAL_MACHINE, HKEY_USERS, HKEY_CLASSES_ROOT, HKEY_CURRENT_USER, HKEY_CURRENT_CONFIG, HKEY_PERFORMANCE_DATA, or HKEY_DYN_DATA";
const tcl_options = [_][]const u8{ "broadcast", "delete", "get", "keys", "set", "type", "values" };
const tcl_usage = [_][]const u8{ "keyName ?-timeout milliseconds?", "keyName ?valueName?", "keyName valueName", "keyName ?pattern?", "keyName ?valueName data ?type??", "keyName valueName", "keyName ?pattern?" };
const tcl_types = [_][]const u8{ "none", "sz", "expand_sz", "binary", "dword", "dword_big_endian", "link", "multi_sz", "resource_list", "full_resource_descriptor", "resource_requirements_list", "qword" };

const KEY_WOW64_64KEY = 0x100;
const KEY_WOW64_32KEY = 0x200;
const ERROR_BADKEY = 1010;

/// The index of `word` in `table`, or of the one name of `table` that
/// starts with it, as `Tcl_GetIndexFromObj`.
fn index(word: []const u8, table: []const []const u8) ?usize {
    var hit: ?usize = null;
    for (table, 0..) |n, i| {
        if (std.mem.eql(u8, n, word)) return i;
        if (word.len > 0 and std.mem.startsWith(u8, n, word)) {
            if (hit != null) return null;
            hit = i;
        }
    }
    return hit;
}

/// A key of Tcl: the text of the script, the root, and the path after
/// the root as the script wrote it.
const TclKey = struct { text: []const u8, root: usize, path: []const u8 };

fn tclKey(it: *Interp, text: []const u8) Error!TclKey {
    var rest = text;
    var remote = false;
    if (std.mem.startsWith(u8, rest, "\\\\")) {
        remote = true;
        rest = rest[2..];
        const cut = std.mem.indexOfScalar(u8, rest, '\\') orelse rest.len;
        rest = if (cut < rest.len) rest[cut + 1 ..] else "";
    } else if (std.mem.startsWith(u8, rest, "\\")) {
        return it.failCode("REGISTRY BADKEY", "bad key \"{s}\": must start with a valid root", .{text});
    }
    const cut = std.mem.indexOfScalar(u8, rest, '\\') orelse rest.len;
    const name = rest[0..cut];
    var names: [tcl_roots.len][]const u8 = undefined;
    for (tcl_roots, 0..) |r, i| names[i] = r.name;
    const i = index(name, &names) orelse return it.failCode("REGISTRY BADROOT", "bad root name \"{s}\": must be " ++ tcl_root_list, .{name});
    const root = tcl_roots[i].root;
    if (remote or root == null) return denied(it);
    return .{ .text = text, .root = root.?, .path = if (cut < rest.len) rest[cut + 1 ..] else "" };
}

fn denied(it: *Interp) Error {
    return it.failCode("ZTCL REGISTRY DENIED", "unable to open key: Access is denied.", .{});
}

/// True when the list has `key`, with `sub` after its path when `sub`
/// is not empty.
fn tclAllowed(it: *Interp, key: TclKey, sub: []const u8) Error!bool {
    const a = it.alloc();
    var path: std.ArrayList(u8) = .empty;
    try path.appendSlice(a, roots[key.root].long);
    for ([_][]const u8{ key.path, sub }) |part| {
        if (part.len == 0) continue;
        try path.append(a, '\\');
        try path.appendSlice(a, part);
    }
    const k = (try parseKey(a, path.items)) orelse return false;
    return allowed(a, it.hosts.registry_allow, k);
}

/// The text of a code of Windows, as FormatMessage gives it.
fn sysText(it: *Interp, st: LSTATUS) Error![]const u8 {
    var buf: [512]u16 = undefined;
    // FORMAT_MESSAGE_FROM_SYSTEM | FORMAT_MESSAGE_IGNORE_INSERTS
    var n = FormatMessageW(0x1000 | 0x200, null, @bitCast(st), 0, &buf, buf.len, null);
    while (n > 0 and (buf[n - 1] == '\r' or buf[n - 1] == '\n' or buf[n - 1] == ' ')) n -= 1;
    if (n == 0) return std.fmt.allocPrint(it.alloc(), "error {d}", .{st});
    return utf8(it.alloc(), buf[0..n]);
}

fn tclFail(it: *Interp, st: LSTATUS, comptime fmt: []const u8, args: anytype) Error {
    const a = it.alloc();
    const head = try std.fmt.allocPrint(a, fmt, args);
    const msg = try sysText(it, st);
    const code = try std.fmt.allocPrint(a, "WINDOWS {d} {{{s}}}", .{ st, msg });
    return it.failCode(code, "{s}{s}", .{ head, msg });
}

fn tclOpen(it: *Interp, key: TclKey, sam: u32) Error!HKEY {
    var h: HKEY = undefined;
    const st = RegOpenKeyExW(rootKey(key.root), if (key.path.len == 0) null else try wide(it.alloc(), key.path), 0, sam, &h);
    if (st != 0) return tclFail(it, st, "unable to open key: ", .{});
    return h;
}

fn cmdTcl(it: *Interp, args: []const Value, _: ?*interp.Cmd) Error!Value {
    const a = it.alloc();
    // The usage names the command as the call named it, as
    // Tcl_WrongNumArgs: `registry`, or `tcl::registry` of Tcl 9.1.
    const cmd_name = try it.str(args[0]);
    var view: u32 = 0;
    var mode: []const u8 = "";
    var at: usize = 1;
    if (args.len >= 2) {
        const w = try it.str(args[1]);
        if (w.len > 0 and w[0] == '-') {
            if (std.mem.eql(u8, w, "-32bit")) view = KEY_WOW64_32KEY else if (std.mem.eql(u8, w, "-64bit")) view = KEY_WOW64_64KEY else return it.failCode("TCL LOOKUP INDEX mode", "bad mode \"{s}\": must be -32bit or -64bit", .{w});
            mode = w;
            at = 2;
        }
    }
    if (args.len < at + 1) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s} ?-32bit|-64bit? option ?arg ...?\"", .{cmd_name});
    const word = try it.str(args[at]);
    const op = index(word, &tcl_options) orelse return it.failCode("TCL LOOKUP INDEX option", "bad option \"{s}\": must be broadcast, delete, get, keys, set, type, or values", .{word});
    const rest = args[at + 1 ..];
    const n = rest.len;
    const ok = switch (op) {
        0 => n == 1 or n == 3,
        1 => n == 1 or n == 2,
        2, 5 => n == 2,
        3, 6 => n == 1 or n == 2,
        4 => n == 1 or n == 3 or n == 4,
        else => unreachable,
    };
    if (!ok) {
        const sep = if (mode.len > 0) " " else "";
        return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s}{s}{s} {s} {s}\"", .{ cmd_name, sep, mode, tcl_options[op], tcl_usage[op] });
    }
    if (op == 0) {
        if (n == 3 and !std.mem.eql(u8, try it.str(rest[1]), "-timeout")) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s} broadcast keyName ?-timeout milliseconds?\"", .{cmd_name});
        return it.failCode("ZTCL REGISTRY DENIED", "unable to broadcast \"{s}\": permission denied", .{try it.str(rest[0])});
    }
    const key = try tclKey(it, try it.str(rest[0]));
    const read = KEY_READ | view;
    switch (op) {
        1 => {
            if (n == 1) {
                if (key.path.len == 0) return it.failCode("REGISTRY BADKEY", "bad key: cannot delete root keys", .{});
                if (!try tclAllowed(it, key, "")) return denied(it);
                const cut = std.mem.lastIndexOfScalar(u8, key.path, '\\');
                const parent: TclKey = .{ .text = key.text, .root = key.root, .path = if (cut) |c| key.path[0..c] else "" };
                const tail = if (cut) |c| key.path[c + 1 ..] else key.path;
                if (tail.len == 0) return tclFail(it, ERROR_BADKEY, "unable to delete key: ", .{});
                var h: HKEY = undefined;
                const st = RegOpenKeyExW(rootKey(parent.root), if (parent.path.len == 0) null else try wide(a, parent.path), 0, KEY_READ | KEY_WRITE | DELETE | view, &h);
                if (st == ERROR_FILE_NOT_FOUND) return Value.empty;
                if (st != 0) return tclFail(it, st, "unable to delete key: ", .{});
                defer _ = RegCloseKey(h);
                const st2 = RegDeleteTreeW(h, try wide(a, tail));
                if (st2 != 0 and st2 != ERROR_FILE_NOT_FOUND) return tclFail(it, st2, "unable to delete key: ", .{});
                return Value.empty;
            }
            if (!try tclAllowed(it, key, "")) return denied(it);
            const h = try tclOpen(it, key, KEY_READ | KEY_WRITE | view);
            defer _ = RegCloseKey(h);
            const name = try it.str(rest[1]);
            const st = RegDeleteValueW(h, try wide(a, name));
            if (st != 0) return tclFail(it, st, "unable to delete value \"{s}\" from key \"{s}\": ", .{ name, key.text });
            return Value.empty;
        },
        2, 5 => {
            if (!try tclAllowed(it, key, "")) return denied(it);
            const h = try tclOpen(it, key, read);
            defer _ = RegCloseKey(h);
            const name = try it.str(rest[1]);
            const w = try wide(a, name);
            var kind: u32 = 0;
            var len: u32 = 0;
            var st = RegQueryValueExW(h, w, null, &kind, null, &len);
            var data: []u8 = &.{};
            while (st == 0 or st == ERROR_MORE_DATA) {
                data = try a.alloc(u8, len);
                st = RegQueryValueExW(h, w, null, &kind, data.ptr, &len);
                if (st == 0) break;
            }
            if (st != 0) {
                if (op == 2) return tclFail(it, st, "unable to get value \"{s}\" from key \"{s}\": ", .{ name, key.text });
                return tclFail(it, st, "unable to get type of value \"{s}\" from key \"{s}\": ", .{ name, key.text });
            }
            if (op == 5) return if (kind < tcl_types.len) .{ .str = tcl_types[kind] } else .{ .int = kind };
            return tclDecode(it, kind, data[0..len]);
        },
        3, 6 => {
            const pat: ?[]const u8 = if (n == 2) try it.str(rest[1]) else null;
            // A name with no pattern character asks for one key.
            const literal = if (pat) |p| op == 3 and std.mem.indexOfAny(u8, p, "*?[]\\") == null else false;
            if (!try tclAllowed(it, key, "") and !(literal and try tclAllowed(it, key, pat.?))) return denied(it);
            const h = try tclOpen(it, key, read);
            defer _ = RegCloseKey(h);
            var out: std.ArrayList(Value) = .empty;
            var buf: [16384]u16 = undefined;
            var i: u32 = 0;
            while (true) : (i += 1) {
                var len: u32 = buf.len;
                const st = if (op == 3) RegEnumKeyExW(h, i, &buf, &len, null, null, null, null) else RegEnumValueW(h, i, &buf, &len, null, null, null, null);
                if (st == ERROR_NO_MORE_ITEMS) break;
                if (st != 0) return tclFail(it, st, "unable to enumerate {s} of key \"{s}\": ", .{ if (op == 3) "subkeys" else "values", key.text });
                const name = try utf8(a, buf[0..len]);
                if (pat) |p| if (!@import("cmds.zig").globMatch(p, name, false)) continue;
                try out.append(a, .{ .str = name });
            }
            return value.newList(a, out.items);
        },
        4 => {
            if (!try tclAllowed(it, key, "")) return denied(it);
            var h: HKEY = undefined;
            const st = RegCreateKeyExW(rootKey(key.root), try wide(a, key.path), 0, null, 0, KEY_READ | KEY_WRITE | view, null, &h, null);
            if (st != 0) return tclFail(it, st, "unable to open key: ", .{});
            defer _ = RegCloseKey(h);
            if (n == 1) return Value.empty;
            const name = try it.str(rest[1]);
            var kind: u32 = 1;
            if (n == 4) {
                const t = try it.str(rest[3]);
                kind = if (index(t, &tcl_types)) |k| @intCast(k) else blk: {
                    const v = std.fmt.parseInt(u32, t, 0) catch return it.failCode("TCL LOOKUP INDEX type", "bad type \"{s}\": must be none, sz, expand_sz, binary, dword, dword_big_endian, link, multi_sz, resource_list, full_resource_descriptor, resource_requirements_list, or qword", .{t});
                    break :blk v;
                };
            }
            const data = try tclEncode(it, kind, rest[2]);
            const st2 = RegSetValueExW(h, try wide(a, name), 0, kind, data.ptr, @intCast(data.len));
            if (st2 != 0) return tclFail(it, st2, "unable to set value \"{s}\" in key \"{s}\": ", .{ name, key.text });
            return Value.empty;
        },
        else => unreachable,
    }
}

/// A value of Tcl from the data of a value: sz and expand_sz are strings,
/// dword, dword_big_endian, and qword are integers, multi_sz is a list
/// that ends at its first empty string, and each other type is a byte
/// string.
fn tclDecode(it: *Interp, kind: u32, data: []const u8) Error!Value {
    const a = it.alloc();
    switch (kind) {
        1, 2 => {
            const u = try units(a, data);
            const end = std.mem.indexOfScalar(u16, u, 0) orelse u.len;
            return .{ .str = try utf8(a, u[0..end]) };
        },
        5 => if (data.len >= 4) return .{ .int = std.mem.readInt(u32, data[0..4], .big) },
        7 => {
            const u = try units(a, data);
            var out: std.ArrayList(Value) = .empty;
            var parts = std.mem.splitScalar(u16, u, 0);
            while (parts.next()) |p| {
                if (p.len == 0) break;
                try out.append(a, .{ .str = try utf8(a, p) });
            }
            return value.newList(a, out.items);
        },
        4, 11 => return decode(it, kind, data),
        else => {},
    }
    return decode(it, @backingInt(Type.binary), data);
}

fn tclEncode(it: *Interp, kind: u32, v: Value) Error![]const u8 {
    return switch (kind) {
        1, 2 => encode(it, .sz, v),
        7 => encode(it, .multi_sz, v),
        11 => encode(it, .qword, v),
        4, 5 => {
            const x = try it.int(v);
            const out = try it.alloc().alloc(u8, 4);
            std.mem.writeInt(u32, out[0..4], @truncate(@as(u64, @bitCast(x))), if (kind == 4) .little else .big);
            return out;
        },
        else => encode(it, .binary, v),
    };
}
