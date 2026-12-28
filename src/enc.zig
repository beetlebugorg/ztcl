//! The `encoding` command. It is part of the channel capability.
//!
//! A string of ztcl is UTF-8 text. A surrogate half with no pair has the
//! three-byte form (ED A0 80 to ED BF BF), as in Tcl. A byte string is text where each
//! character is below 256. `convertto` makes a byte string from text,
//! and `convertfrom` makes text from a byte string. The encodings are
//! the ones with no table: `utf-8`, `iso8859-1`, `ascii`, `binary`,
//! `identity`, and the forms of Unicode of `encuni.zig`: UTF-16, UCS-2,
//! UTF-32, and CESU-8 (`unicode` is `utf-16`, little endian).
//!
//! The other encodings come from the `.enc` files of Tcl, on demand: a
//! file in a folder of `encoding dirs` (or in the `encoding` folder of
//! `$tcl_library` before a script sets that list), then the table of
//! the build (`encdata.zig`, the files of Tcl 9.1.0), as tclsh has them
//! in its zipfs (ztcl#1640). A file of a folder comes first, so a script
//! can give its own table. A file has one of four types:
//!
//! - `S` (single-byte) and `M` (multi-byte): a lead byte has a page of
//!   its own, and the other bytes are characters of page 0.
//! - `D` (double-byte): each character has two bytes.
//! - `E` (escape-driven): an escape sequence selects one of the other
//!   tables, as in `iso2022-jp`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const Value = value.Value;
const Interp = interp.Interp;
const Cmd = interp.Cmd;
const Error = interp.Error;
const fsroot = @import("fsroot.zig");
const vfs = @import("vfs.zig");
const sys = @import("sys.zig");
const encdata = @import("encdata.zig");
const encuni = @import("encuni.zig");
const ucd = @import("ucd.zig");

pub const names = [_][]const u8{ "ascii", "binary", "identity", "iso8859-1", "utf-8" } ++ encuni.names;

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// The names of the encodings that C packages made with
/// `Tcl_CreateEncoding` (`src/cext/encoding.zig`). `encoding names` lists
/// them. The loader of C packages sets it.
pub var package_names: ?*const fn (a: std.mem.Allocator) std.mem.Allocator.Error![]const []const u8 = null;

pub fn known(name: []const u8) bool {
    for (names) |n| if (eql(n, name)) return true;
    return false;
}

/// The encodings that Tcl 9 added: tclsh 8.6 knows none of them.
const only9 = [_][]const u8{ "cesu-8", "cp165", "ucs-2", "ucs-2be", "ucs-2le", "utf-16", "utf-16be", "utf-16le", "utf-32", "utf-32be", "utf-32le" };

/// Whether `name` is an encoding of the other version of Tcl: tclsh 9
/// has no `identity`, and tclsh 8.6 has none of `only9`.
pub fn hidden(it: *Interp, name: []const u8) bool {
    if (it.tcl9()) return eql(name, "identity");
    for (only9) |n| if (eql(n, name)) return true;
    return false;
}

/// An error for a name of no encoding: `unknown encoding "NAME"`.
pub fn need(it: *Interp, name: []const u8) Error!void {
    // `binary` names no encoding for the encoding command (it stays valid for channels).
    if (eql(name, "binary") or hidden(it, name) or (!known(name) and try lookup(it, name) == null)) {
        // A file that is no encoding file: LoadEncodingFile in tclEncoding.c.
        if (!eql(name, "binary") and !hidden(it, name) and validName(name) and try findFile(it, name) != null)
            return it.failWord("TCL LOOKUP ENCODING", name, "invalid encoding file \"{s}\"", .{name});
        return it.failWord("TCL LOOKUP ENCODING", name, "unknown encoding \"{s}\"", .{name});
    }
}

/// The encoding of a locale name or a codeset name, from `localeTable`
/// of `unix/tclUnixInit.c` of Tcl at `core-8-6-16`, as HP-UX does not
/// list it. The test (unixInit.test 3.2) gives one name; the table gives
/// the rest.
const locale_table = std.StaticStringMap([]const u8).initComptime(.{
    .{ "ansi-1251", "cp1251" },        .{ "ansi_x3.4-1968", "iso8859-1" }, .{ "ascii", "ascii" },
    .{ "big5", "big5" },               .{ "cp1250", "cp1250" },            .{ "cp1251", "cp1251" },
    .{ "cp1252", "cp1252" },           .{ "cp1253", "cp1253" },            .{ "cp1254", "cp1254" },
    .{ "cp1255", "cp1255" },           .{ "cp1256", "cp1256" },            .{ "cp1257", "cp1257" },
    .{ "cp1258", "cp1258" },           .{ "cp437", "cp437" },              .{ "cp737", "cp737" },
    .{ "cp775", "cp775" },             .{ "cp850", "cp850" },              .{ "cp852", "cp852" },
    .{ "cp855", "cp855" },             .{ "cp857", "cp857" },              .{ "cp860", "cp860" },
    .{ "cp861", "cp861" },             .{ "cp862", "cp862" },              .{ "cp863", "cp863" },
    .{ "cp864", "cp864" },             .{ "cp865", "cp865" },              .{ "cp866", "cp866" },
    .{ "cp869", "cp869" },             .{ "cp874", "cp874" },              .{ "cp932", "cp932" },
    .{ "cp936", "cp936" },             .{ "cp949", "cp949" },              .{ "cp950", "cp950" },
    .{ "dingbats", "dingbats" },       .{ "ebcdic", "ebcdic" },            .{ "euc-cn", "euc-cn" },
    .{ "euc-jp", "euc-jp" },           .{ "euc-kr", "euc-kr" },            .{ "eucjp", "euc-jp" },
    .{ "euckr", "euc-kr" },            .{ "euctw", "euc-cn" },             .{ "gb12345", "gb12345" },
    .{ "gb1988", "gb1988" },           .{ "gb2312", "gb2312" },            .{ "gb2312-1980", "gb2312" },
    .{ "gb2312-raw", "gb2312-raw" },   .{ "greek8", "cp869" },             .{ "ibm1250", "cp1250" },
    .{ "ibm1251", "cp1251" },          .{ "ibm1252", "cp1252" },           .{ "ibm1253", "cp1253" },
    .{ "ibm1254", "cp1254" },          .{ "ibm1255", "cp1255" },           .{ "ibm1256", "cp1256" },
    .{ "ibm1257", "cp1257" },          .{ "ibm1258", "cp1258" },           .{ "ibm437", "cp437" },
    .{ "ibm737", "cp737" },            .{ "ibm775", "cp775" },             .{ "ibm850", "cp850" },
    .{ "ibm852", "cp852" },            .{ "ibm855", "cp855" },             .{ "ibm857", "cp857" },
    .{ "ibm860", "cp860" },            .{ "ibm861", "cp861" },             .{ "ibm862", "cp862" },
    .{ "ibm863", "cp863" },            .{ "ibm864", "cp864" },             .{ "ibm865", "cp865" },
    .{ "ibm866", "cp866" },            .{ "ibm869", "cp869" },             .{ "ibm874", "cp874" },
    .{ "ibm932", "cp932" },            .{ "ibm936", "cp936" },             .{ "ibm949", "cp949" },
    .{ "ibm950", "cp950" },            .{ "iso-2022", "iso2022" },         .{ "iso-2022-jp", "iso2022-jp" },
    .{ "iso-2022-kr", "iso2022-kr" },  .{ "iso-8859-1", "iso8859-1" },     .{ "iso-8859-10", "iso8859-10" },
    .{ "iso-8859-13", "iso8859-13" },  .{ "iso-8859-14", "iso8859-14" },   .{ "iso-8859-15", "iso8859-15" },
    .{ "iso-8859-16", "iso8859-16" },  .{ "iso-8859-2", "iso8859-2" },     .{ "iso-8859-3", "iso8859-3" },
    .{ "iso-8859-4", "iso8859-4" },    .{ "iso-8859-5", "iso8859-5" },     .{ "iso-8859-6", "iso8859-6" },
    .{ "iso-8859-7", "iso8859-7" },    .{ "iso-8859-8", "iso8859-8" },     .{ "iso-8859-9", "iso8859-9" },
    .{ "iso2022", "iso2022" },         .{ "iso2022-jp", "iso2022-jp" },    .{ "iso2022-kr", "iso2022-kr" },
    .{ "iso8859-1", "iso8859-1" },     .{ "iso8859-10", "iso8859-10" },    .{ "iso8859-13", "iso8859-13" },
    .{ "iso8859-14", "iso8859-14" },   .{ "iso8859-15", "iso8859-15" },    .{ "iso8859-16", "iso8859-16" },
    .{ "iso8859-2", "iso8859-2" },     .{ "iso8859-3", "iso8859-3" },      .{ "iso8859-4", "iso8859-4" },
    .{ "iso8859-5", "iso8859-5" },     .{ "iso8859-6", "iso8859-6" },      .{ "iso8859-7", "iso8859-7" },
    .{ "iso8859-8", "iso8859-8" },     .{ "iso8859-9", "iso8859-9" },      .{ "iso88591", "iso8859-1" },
    .{ "iso885915", "iso8859-15" },    .{ "iso88592", "iso8859-2" },       .{ "iso88595", "iso8859-5" },
    .{ "iso88596", "iso8859-6" },      .{ "iso88597", "iso8859-7" },       .{ "iso88598", "iso8859-8" },
    .{ "iso88599", "iso8859-9" },      .{ "ja", "euc-jp" },                .{ "ja_jp", "euc-jp" },
    .{ "ja_jp.euc", "euc-jp" },        .{ "ja_jp.eucjp", "euc-jp" },       .{ "ja_jp.jis", "iso2022-jp" },
    .{ "ja_jp.mscode", "shiftjis" },   .{ "ja_jp.sjis", "shiftjis" },      .{ "ja_jp.ujis", "euc-jp" },
    .{ "japan", "euc-jp" },            .{ "japanese", "euc-jp" },          .{ "japanese-sjis", "shiftjis" },
    .{ "japanese-ujis", "euc-jp" },    .{ "japanese.euc", "euc-jp" },      .{ "japanese.sjis", "shiftjis" },
    .{ "jis0201", "jis0201" },         .{ "jis0208", "jis0208" },          .{ "jis0212", "jis0212" },
    .{ "jp_jp", "shiftjis" },          .{ "ko", "euc-kr" },                .{ "ko_kr", "euc-kr" },
    .{ "ko_kr.euc", "euc-kr" },        .{ "ko_kw.euckw", "euc-kr" },       .{ "koi8-r", "koi8-r" },
    .{ "koi8-u", "koi8-u" },           .{ "korean", "euc-kr" },            .{ "ksc5601", "ksc5601" },
    .{ "maccenteuro", "macCentEuro" }, .{ "maccroatian", "macCroatian" },  .{ "maccyrillic", "macCyrillic" },
    .{ "macdingbats", "macDingbats" }, .{ "macgreek", "macGreek" },        .{ "maciceland", "macIceland" },
    .{ "macjapan", "macJapan" },       .{ "macroman", "macRoman" },        .{ "macromania", "macRomania" },
    .{ "macthai", "macThai" },         .{ "macturkish", "macTurkish" },    .{ "macukraine", "macUkraine" },
    .{ "roman8", "iso8859-1" },        .{ "ru", "iso8859-5" },             .{ "ru_ru", "iso8859-5" },
    .{ "ru_su", "iso8859-5" },         .{ "shiftjis", "shiftjis" },        .{ "sjis", "shiftjis" },
    .{ "symbol", "symbol" },           .{ "tis-620", "tis-620" },          .{ "tis620", "tis-620" },
    .{ "turkish8", "cp857" },          .{ "utf8", "utf-8" },               .{ "zh", "cp936" },
    .{ "zh_cn.gb2312", "euc-cn" },     .{ "zh_cn.gbk", "euc-cn" },         .{ "zh_cz.gb2312", "euc-cn" },
    .{ "zh_tw", "euc-tw" },            .{ "zh_tw.big5", "big5" },
});

/// The system encoding of the environment `env` (`NAME=VALUE` pairs), as
/// `Tcl_GetEncodingNameFromEnvironment` of `unix/tclUnixInit.c` gives it:
/// the first of LC_ALL, LC_CTYPE, and LANG that is not empty, in lower
/// case, is a name of the table or of an encoding; else its codeset
/// after the dot is, with its `@` modifier; else iso8859-1. Tcl first
/// asks the C library (`nl_langinfo(CODESET)`) for a locale that the host
/// has; ztcl does not link it, so it gives the result of Tcl for a locale
/// that the host does not have: `de_DE.UTF-8@euro` is iso8859-1.
pub fn fromEnvironment(it: *Interp, env: []const [:0]const u8) []const u8 {
    var locale: []const u8 = "";
    for ([_][]const u8{ "LC_ALL", "LC_CTYPE", "LANG" }) |key| {
        for (env) |pair| {
            if (pair.len > key.len and std.mem.startsWith(u8, pair, key) and pair[key.len] == '=') {
                locale = pair[key.len + 1 ..];
                break;
            }
        }
        if (locale.len > 0) break;
    }
    var buf: [64]u8 = undefined;
    if (locale.len == 0 or locale.len > buf.len) return "iso8859-1";
    const low = std.ascii.lowerString(&buf, locale);
    if (usable(it, low)) |e| return e;
    if (std.mem.indexOfScalar(u8, low, '.')) |dot| if (usable(it, low[dot + 1 ..])) |e| return e;
    return "iso8859-1";
}

/// The encoding of the locale variables of `env` with no interp, as
/// `fromEnvironment` gives it with only the built-in encodings: for the
/// stubs of the C API (`cext/encoding.zig`).
pub fn envEncoding(env: []const [:0]const u8) []const u8 {
    var locale: []const u8 = "";
    for ([_][]const u8{ "LC_ALL", "LC_CTYPE", "LANG" }) |key| {
        for (env) |pair| {
            if (pair.len > key.len and std.mem.startsWith(u8, pair, key) and pair[key.len] == '=') {
                locale = pair[key.len + 1 ..];
                break;
            }
        }
        if (locale.len > 0) break;
    }
    var buf: [64]u8 = undefined;
    if (locale.len == 0 or locale.len > buf.len) return "iso8859-1";
    const low = std.ascii.lowerString(&buf, locale);
    if (builtinName(low)) |e| return e;
    if (std.mem.indexOfScalar(u8, low, '.')) |dot| if (builtinName(low[dot + 1 ..])) |e| return e;
    return "iso8859-1";
}

fn builtinName(name: []const u8) ?[]const u8 {
    const e = locale_table.get(name) orelse name;
    if (eql(e, "binary")) return null;
    for (names) |n| if (eql(n, e)) return n;
    return null;
}

/// The encoding of `name` through the table or as the name of an
/// encoding of this build, or null.
fn usable(it: *Interp, name: []const u8) ?[]const u8 {
    const e = locale_table.get(name) orelse name;
    // `binary` is a word of `fconfigure -encoding`, and no encoding of
    // Tcl: a locale never gives it.
    if (hidden(it, e) or eql(e, "binary")) return null;
    // `name` can be in the buffer of the caller: give a name that lives on.
    for (names) |n| if (eql(n, e)) return n;
    const t = lookup(it, e) catch return null;
    if (t == null) return null;
    return it.alloc().dupe(u8, e) catch null;
}

/// Appends one character as UTF-8.
fn put(a: std.mem.Allocator, out: *std.ArrayList(u8), cp: u21) !void {
    var buf: [4]u8 = undefined;
    try out.appendSlice(a, buf[0..ucd.encode(cp, &buf)]);
}

/// The characters of a text. A surrogate half in the three-byte form is
/// one character. A byte that starts no valid sequence is one character
/// with the value of the byte.
const Chars = struct {
    text: []const u8,
    at: usize = 0,

    fn next(c: *Chars) ?u21 {
        if (c.at >= c.text.len) return null;
        const b = c.text[c.at];
        const n = std.unicode.utf8ByteSequenceLength(b) catch 1;
        if (n > 1 and c.at + n <= c.text.len) {
            if (std.unicode.wtf8Decode(c.text[c.at .. c.at + n])) |cp| {
                c.at += n;
                return cp;
            } else |_| {}
        }
        c.at += 1;
        return b;
    }
};

/// What a conversion does with a byte or a character that the encoding
/// has no form for. `strict` stops the conversion with an error, as Tcl
/// 9.1 does by default. `replace` puts U+FFFD (or `?` in a byte
/// encoding). `tcl8` is the behavior of Tcl 8.6: a bad byte is the
/// character of the same value.
pub const Profile = enum { replace, strict, tcl8 };

/// The profile of a conversion with no `-profile` option.
pub fn defaultProfile(it: *const Interp) Profile {
    return if (it.tcl9()) .strict else .tcl8;
}

pub fn parseProfile(it: *Interp, v: Value) Error!Profile {
    const t = try it.str(v);
    return std.meta.stringToEnum(Profile, t) orelse
        it.failCode(try std.fmt.allocPrint(it.alloc(), "TCL ENCODING PROFILE {s}", .{t}), "bad profile name \"{s}\": must be replace, strict, or tcl8", .{t});
}

/// The output of a conversion, and the index of the first byte or
/// character that `strict` stopped at. The output of `encode` is bytes,
/// and the output of `decode` is text.
pub const Result = struct { text: []const u8, fail: ?usize = null };

fn uniProfile(p: Profile) encuni.Profile {
    return switch (p) {
        .strict => .strict,
        .replace => .replace,
        .tcl8 => .tcl8,
    };
}

/// The bytes of a text in an encoding.
pub fn encode(it: *Interp, name: []const u8, text: []const u8, profile: Profile) Error!Result {
    const a = it.alloc();
    var out: std.ArrayList(u8) = .empty;
    // As in tclsh 8.6: `identity` is the form that the text holds, the
    // modified UTF-8, so U+0000 goes out as C0 80.
    if (eql(name, "identity") and !it.tcl9()) {
        var chars: Chars = .{ .text = text };
        while (true) {
            const start = chars.at;
            const cp = chars.next() orelse break;
            if (cp == 0) {
                try out.appendSlice(a, &[_]u8{ 0xC0, 0x80 });
            } else try out.appendSlice(a, text[start..chars.at]);
        }
        return .{ .text = out.items };
    }
    // A string is UTF-8, so its bytes are the output.
    if (eql(name, "utf-8") or eql(name, "identity")) {
        // Two things of Tcl 9 have no UTF-8 form of their own. At a lone
        // surrogate half `strict` stops with the bytes before it, and
        // `replace` writes U+FFFD. A byte that starts no form of UTF-8 is
        // the character of the byte in cp1252 (encoding-24.17 of Tcl 9.1).
        if (it.tcl9() and eql(name, "utf-8") and value.highCount(text) > 0) {
            var chars: Chars = .{ .text = text };
            // The bytes of `text` before `done` are in `out`.
            var done: usize = 0;
            var at: usize = 0;
            while (true) : (at += 1) {
                const start = chars.at;
                const cp = chars.next() orelse break;
                const half = cp >= 0xD800 and cp < 0xE000;
                const lone = chars.at - start == 1 and cp >= 0x80;
                if (half and profile == .strict) {
                    if (done == 0) return .{ .text = text[0..start], .fail = at };
                    try out.appendSlice(a, text[done..start]);
                    return .{ .text = out.items, .fail = at };
                }
                if (!lone and !(half and profile == .replace)) continue;
                try out.appendSlice(a, text[done..start]);
                try put(a, &out, if (lone) encuni.tcl8Byte(text[start]) else 0xFFFD);
                done = chars.at;
            }
            if (done > 0) {
                try out.appendSlice(a, text[done..]);
                return .{ .text = out.items };
            }
        }
        return .{ .text = text };
    }
    if (encuni.form(name)) |f| {
        const r = try encuni.encode(a, f, text, uniProfile(profile));
        return .{ .text = r.text, .fail = r.fail };
    }
    if (!known(name)) {
        const e = (try lookup(it, name)) orelse {
            try need(it, name);
            unreachable;
        };
        var st: State = .{ .profile = profile };
        try fromUtf(it, e, &st, text, true, &out);
        return .{ .text = out.items, .fail = st.fail };
    }
    var chars: Chars = .{ .text = text };
    // The byte 0x7F of ascii is no code in Tcl 8.6, as in its table.
    const limit: u21 = if (eql(name, "ascii")) (if (it.tcl9()) 0x7f else 0x7e) else 0xff;
    var at: usize = 0;
    while (chars.next()) |cp| : (at += 1) {
        if (eql(name, "binary")) {
            try out.append(a, @intCast(cp & 0xff));
        } else if (cp > limit and profile == .strict) {
            return .{ .text = out.items, .fail = at };
        } else try out.append(a, if (cp > limit) '?' else @intCast(cp));
    }
    return .{ .text = out.items };
}

/// The text of the raw bytes `raw` in the encoding `name`, with the
/// profile replace, as `exec -encoding` of Tcl 9.1 reads the output of a
/// program.
pub fn decodeBytes(it: *Interp, name: []const u8, raw: []const u8) Error![]const u8 {
    return (try decode(it, name, raw, .replace)).text;
}

/// The text of bytes in an encoding.
pub fn decode(it: *Interp, name: []const u8, input: []const u8, profile: Profile) Error!Result {
    const a = it.alloc();
    const raw: struct { items: []const u8 } = .{ .items = input };
    var out: std.ArrayList(u8) = .empty;
    // ASCII bytes are their own text in the encodings with ASCII.
    if (value.highCount(input) == 0 and (eql(name, "utf-8") or eql(name, "identity") or eql(name, "ascii") or eql(name, "iso8859-1") or eql(name, "binary"))) return .{ .text = input };
    if (eql(name, "utf-8") or eql(name, "identity")) {
        if (profile == .tcl8) {
            // As in Tcl 8.6: a high and a low surrogate half in a row are
            // one character, and C0 80 is NUL. Tcl 9 keeps each half a
            // character of its own (encoding-15.4 of Tcl 9.1).
            var bytes: Chars = .{ .text = raw.items };
            while (true) {
                const start = bytes.at;
                const cp = bytes.next() orelse break;
                if (raw.items[start] == 0xC0 and bytes.at == start + 1 and bytes.at < raw.items.len and raw.items[bytes.at] == 0x80) {
                    bytes.at += 1;
                    try put(a, &out, 0);
                    continue;
                }
                if (cp >= 0xD800 and cp < 0xDC00 and !it.tcl9()) {
                    const at = bytes.at;
                    if (bytes.next()) |lo| {
                        if (lo >= 0xDC00 and lo < 0xE000 and bytes.at - at == 3) {
                            try put(a, &out, 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00));
                            continue;
                        }
                    }
                    bytes.at = at;
                }
                // A byte that starts no form is its own character in
                // Tcl 8.6, and the character of the byte in cp1252 in
                // Tcl 9 (encoding-24.17 of Tcl 9.1).
                if (bytes.at - start == 1 and cp >= 0x80) {
                    try put(a, &out, if (it.tcl9()) encuni.tcl8Byte(raw.items[start]) else raw.items[start]);
                    continue;
                }
                try put(a, &out, cp);
            }
            return .{ .text = out.items };
        }
        const r = raw.items;
        var i: usize = 0;
        while (i < r.len) {
            const n = std.unicode.utf8ByteSequenceLength(r[i]) catch 0;
            if (n > 0 and i + n <= r.len) {
                if (std.unicode.utf8Decode(r[i .. i + n])) |cp| {
                    try put(a, &out, cp);
                    i += n;
                    continue;
                } else |_| {}
            }
            if (profile == .strict) return .{ .text = out.items, .fail = i };
            try put(a, &out, 0xFFFD);
            // As in Tcl, C0 80 and an encoded surrogate half are one bad
            // sequence. Each other bad byte is one.
            var skip: usize = 1;
            if (i + 2 <= r.len and r[i] == 0xC0 and r[i + 1] == 0x80) {
                skip = 2;
            } else if (i + 3 <= r.len and r[i] == 0xED and r[i + 1] >= 0xA0 and r[i + 1] <= 0xBF and r[i + 2] & 0xC0 == 0x80) {
                skip = 3;
            }
            i += skip;
        }
        return .{ .text = out.items };
    }
    if (encuni.form(name)) |f| {
        const r = try encuni.decode(a, f, raw.items, uniProfile(profile));
        return .{ .text = r.text, .fail = r.fail };
    }
    if (!known(name)) {
        const e = (try lookup(it, name)) orelse {
            try need(it, name);
            unreachable;
        };
        var st: State = .{ .profile = profile };
        _ = try toUtf(it, e, &st, raw.items, true, std.math.maxInt(usize), &out);
        return .{ .text = out.items, .fail = st.fail };
    }
    const ascii = eql(name, "ascii");
    if (!ascii) return .{ .text = try value.bytesToUtf8(a, raw.items) };
    for (raw.items, 0..) |b, i| {
        if (ascii and b > 0x7f) {
            if (profile == .strict) return .{ .text = out.items, .fail = i };
            // With `tcl8`, the byte stays as the character of the byte,
            // as in Tcl 8.6.
            try put(a, &out, if (profile == .replace) 0xFFFD else if (it.tcl9()) encuni.tcl8Byte(b) else b);
        } else try put(a, &out, b);
    }
    return .{ .text = out.items };
}

pub fn cmdEncoding(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("encoding subcommand ?arg ...?");
    const a = it.alloc();
    const word = try it.str(argv[1]);
    const Sub = enum { convertfrom, convertto, dirs, names, profiles, system, user };
    // tclsh 8.6.16 and 9.0.4 both give the message and the code of an
    // unknown subcommand.
    const which = try @import("tcl9.zig").pick(it, Sub, word, .{ .v9_1 = &.{ .profiles, .user }, .code = "TCL LOOKUP SUBCOMMAND" });
    const args = argv[2..];
    switch (which) {
        .names => {
            if (args.len != 0) return it.wrongArgs("encoding names");
            var out: std.ArrayList(Value) = .empty;
            // Tcl does not list `binary`.
            for (names) |n| {
                if (!eql(n, "binary") and !hidden(it, n)) try out.append(a, .{ .str = n });
            }
            // The encoding files of the folders, and the loaded encodings.
            // An encoding of the other version of Tcl is not listed.
            var seen: std.StringHashMapUnmanaged(void) = .empty;
            for (names) |n| try seen.put(a, n, {});
            for (only9) |n| if (hidden(it, n)) try seen.put(a, n, {});
            for (try folders(it)) |d| {
                const rel = (fsroot.normal(it, d) catch continue) orelse continue;
                const files = switch (fsroot.listDir(it, rel) catch continue) {
                    .ok => |x| x,
                    .err => continue,
                };
                for (files) |f| {
                    if (!std.mem.endsWith(u8, f, ".enc") or f.len == 4) continue;
                    const n = f[0 .. f.len - 4];
                    if ((try seen.getOrPut(a, n)).found_existing) continue;
                    try out.append(a, .{ .str = n });
                }
            }
            // The tables of the build.
            if (!it.enc_dirs_set) for (try encdata.names(a)) |n| {
                if ((try seen.getOrPut(a, n)).found_existing) continue;
                try out.append(a, .{ .str = n });
            };
            if (package_names) |f| for (try f(a)) |n| {
                if ((try seen.getOrPut(a, n)).found_existing) continue;
                try out.append(a, .{ .str = n });
            };
            var loaded = it.enc_tables.keyIterator();
            while (loaded.next()) |n| {
                if ((try seen.getOrPut(a, n.*)).found_existing) continue;
                try out.append(a, .{ .str = n.* });
            }
            return value.wrapList(a, out.items);
        },
        .profiles => {
            if (args.len != 0) return it.wrongArgs("encoding profiles");
            return .{ .str = "replace strict tcl8" };
        },
        .user => {
            if (args.len != 0) return it.wrongArgs("encoding user "); // Tcl gives an empty usage after the name (EncodingUserObjCmd, tclCmdAH.c).
            return .{ .str = it.user_encoding orelse it.sys_encoding };
        },
        .system => {
            if (args.len > 1) return it.wrongArgs("encoding system ?encoding?");
            if (args.len == 1) {
                const name = try it.str(args[0]);
                try need(it, name);
                if (it.user_encoding == null) it.user_encoding = it.sys_encoding;
                // Tcl frees an encoding of a file when nothing holds it, so the
                // old system encoding is looked up again next time
                // (Tcl_FreeEncoding in tclEncoding.c).
                if (!eql(it.sys_encoding, name)) _ = it.enc_tables.remove(it.sys_encoding);
                it.sys_encoding = try a.dupe(u8, name);
                return Value.empty;
            }
            return .{ .str = it.sys_encoding };
        },
        .dirs => {
            if (args.len > 1) return it.wrongArgs("encoding dirs ?dirList?");
            if (args.len == 1) {
                _ = it.list(args[0]) catch return it.fail("expected directory list but got \"{s}\"", .{try it.str(args[0])});
                it.enc_dirs = args[0];
                it.enc_dirs_set = true;
                // Tcl frees an encoding of a file that nothing holds, so a new
                // list of folders finds the files again. The system encoding
                // stays (Tcl_FreeEncoding in tclEncoding.c).
                var keep: ?Encoding = null;
                if (it.enc_tables.get(it.sys_encoding)) |e| keep = e;
                it.enc_tables.clearRetainingCapacity();
                if (keep) |e| try it.enc_tables.put(a, it.sys_encoding, e);
                return args[0];
            }
            if (it.enc_dirs_set) return it.enc_dirs;
            var out: std.ArrayList(Value) = .empty;
            for (try folders(it)) |d| try out.append(a, .{ .str = d });
            return value.wrapList(a, out.items);
        },
        .convertfrom, .convertto => return convert(it, which == .convertto, args),
    }
}

fn convert(it: *Interp, to: bool, args_in: []const Value) Error!Value {
    var args = args_in;
    var profile = defaultProfile(it);
    var fail_var: ?[]const u8 = null;
    // The options of Tcl 9.1: -profile and -failindex, before the
    // encoding and the data. As EncodingConvertParseOptions in
    // tclCmdAH.c: a word before the last two must be an option (a
    // unique prefix is enough), and each option has a value.
    if (it.tcl9()) {
        if (args.len == 0) {
            if (to) return it.wrongArgs("encoding convertto ?-profile profile? ?-failindex var? encoding data\" or \"encoding convertto data");
            return it.wrongArgs("encoding convertfrom ?-profile profile? ?-failindex var? encoding data\" or \"encoding convertfrom data");
        }
        while (args.len > 2) {
            const o = try it.str(args[0]);
            const is_p = o.len > 0 and std.mem.startsWith(u8, "-profile", o);
            const is_f = o.len > 0 and std.mem.startsWith(u8, "-failindex", o);
            if (is_p == is_f) {
                const what: []const u8 = if (is_p) "ambiguous" else "bad";
                return it.failCode(try std.fmt.allocPrint(it.alloc(), "TCL LOOKUP INDEX option {s}", .{o}), "{s} option \"{s}\": must be -profile or -failindex", .{ what, o });
            }
            if (args.len == 3) {
                if (to) return it.wrongArgs("::tcl::encoding::convertto ?-profile profile? ?-failindex var? encoding data\" or \"::tcl::encoding::convertto data");
                return it.wrongArgs("::tcl::encoding::convertfrom ?-profile profile? ?-failindex var? encoding data\" or \"::tcl::encoding::convertfrom data");
            }
            if (is_p) {
                profile = try parseProfile(it, args[1]);
            } else {
                fail_var = try it.str(args[1]);
            }
            args = args[2..];
        }
    }
    if (args.len < 1 or args.len > 2) {
        if (to) return it.wrongArgs("encoding convertto ?encoding? data");
        return it.wrongArgs("encoding convertfrom ?encoding? data");
    }
    const name = if (args.len == 2) try it.str(args[0]) else it.sys_encoding;
    try need(it, name);
    const more = @import("more.zig");
    const data = if (to) try it.str(args[args.len - 1]) else try more.bytesStrict(it, args[args.len - 1]);
    const r = if (to) try encode(it, name, data, profile) else try decode(it, name, data, profile);
    // For convertto, `fail` is the index of a character. As in Tcl, the
    // message has that index, and the error code and -failindex have the
    // index of its first byte in the UTF-8 text. Tcl keeps NUL as two
    // bytes (C0 80), so a NUL before it counts two.
    var cp: u21 = 0;
    var at: usize = 0;
    if (r.fail) |f| if (to) {
        var c: Chars = .{ .text = data };
        var k: usize = 0;
        while (true) : (k += 1) {
            const start = c.at;
            const x = c.next() orelse break;
            if (k == f) {
                cp = x;
                break;
            }
            at += if (x == 0) 2 else c.at - start;
        }
    } else {
        at = f;
    };
    if (fail_var) |fv| {
        try it.setVar(fv, .{ .int = if (r.fail != null) @intCast(at) else -1 });
        return if (to) more.bytesValue(it, r.text) else .{ .str = r.text };
    }
    if (r.fail) |f| {
        const code = try std.fmt.allocPrint(it.alloc(), "TCL ENCODING ILLEGALSEQUENCE {d}", .{at});
        if (to) return it.failCode(code, "unexpected character at index {d}: 'U+{X:0>6}'", .{ f, cp });
        return it.failCode(code, "unexpected byte sequence starting at index {d}: '\\x{X:0>2}'", .{ f, data[f] });
    }
    return if (to) more.bytesValue(it, r.text) else .{ .str = r.text };
}

// The table encodings.

const Page = [256]u16;

/// A table of an `.enc` file of type S, D, or M. A null page has no
/// characters.
pub const Table = struct {
    to: [256]?*Page = @splat(null),
    from: [256]?*Page = @splat(null),
    /// True for the first byte of a character of two bytes.
    lead: [256]bool = @splat(false),
    /// The bytes of a character with no code in the table.
    fallback: u16 = '?',

    pub fn toChar(t: *const Table, hi: u8, lo: u8) u16 {
        return if (t.to[hi]) |p| p[lo] else 0;
    }

    pub fn fromChar(t: *const Table, cp: u21) u16 {
        if (cp > 0xffff) return 0;
        return if (t.from[cp >> 8]) |p| p[cp & 0xff] else 0;
    }
};

/// An escape-driven encoding: a list of tables, each with the escape
/// sequence that selects it.
pub const Escape = struct {
    init: []const u8 = "",
    final: []const u8 = "",
    subs: []Sub = &.{},
    /// True for the first byte of a sequence.
    lead: [256]bool = @splat(false),

    const Sub = struct { name: []const u8, seq: []const u8, table: ?*const Table = null };
};

/// `utf16` is the `unicode` encoding of a channel: UTF-16, little endian.
/// `wide` is another form of Unicode of encuni.zig, such as UTF-32.
pub const Encoding = union(enum) {
    table: *const Table,
    escape: *Escape,
    utf16,
    wide: encuni.Form,

    /// The count of bytes of a line end.
    pub fn unit(e: Encoding) usize {
        return switch (e) {
            .table, .escape => 1,
            .utf16 => 2,
            .wide => |f| switch (f.unit) {
                .utf16, .ucs2 => 2,
                .utf32 => 4,
                .cesu8 => 1,
            },
        };
    }

    /// True when a unit has its low byte last.
    pub fn bigEndian(e: Encoding) bool {
        return e == .wide and !e.wide.le;
    }
};

/// The state of a conversion that continues: the current table of an
/// escape-driven encoding, and true after the output of `init`.
pub const State = struct {
    sub: usize = 0,
    started: bool = false,
    /// What a bad byte or character does. `tcl8` is the old behavior.
    profile: Profile = .tcl8,
    /// With `strict`: the index of the byte (toUtf) or of the character
    /// (fromUtf) that stopped the conversion.
    fail: ?usize = null,
};

/// The encoding `name` of an `.enc` file. It is null when no folder has
/// the file and the build has no table of that name, or when the file is
/// not an encoding file. A loaded encoding stays
/// in the interpreter.
pub fn lookup(it: *Interp, name: []const u8) Error!?Encoding {
    if (it.enc_tables.get(name)) |e| return e;
    if (!validName(name)) return null;
    // The embedded files stand for the folder `$tcl_library/encoding`: a
    // script that sets `encoding dirs` has only the files of its folders.
    const text = (try findFile(it, name)) orelse (if (it.enc_dirs_set) null else try encdata.file(it.alloc(), name)) orelse return null;
    const e = (try parse(it, name, text)) orelse return null;
    try it.enc_tables.put(it.alloc(), try it.alloc().dupe(u8, name), e);
    return e;
}

fn validName(name: []const u8) bool {
    return !(name.len == 0 or std.mem.indexOfAny(u8, name, "/\\\x00") != null or eql(name, ".") or eql(name, ".."));
}

/// The folders of the encoding files: the list of `encoding dirs`, or
/// `$tcl_library/encoding` before a script sets that list.
fn folders(it: *Interp) Error![]const []const u8 {
    const a = it.alloc();
    var dirs: std.ArrayList([]const u8) = .empty;
    if (it.enc_dirs_set) {
        for (it.list(it.enc_dirs) catch &.{}) |d| try dirs.append(a, try it.str(d));
    } else if (it.getVarOpt("::tcl_library") catch null) |lib| try dirs.append(a, try std.fmt.allocPrint(a, "{s}/encoding", .{try it.str(lib)}));
    return dirs.items;
}

fn findFile(it: *Interp, name: []const u8) Error!?[]const u8 {
    for (try folders(it)) |d| {
        const path = try std.fmt.allocPrint(it.alloc(), "{s}/{s}.enc", .{ d, name });
        if (try readFile(it, path)) |t| return t;
    }
    return null;
}

/// The bytes of a file, or null when the file cannot be read.
fn readFile(it: *Interp, path: []const u8) Error!?[]const u8 {
    const a = it.alloc();
    if (vfs.gate(it, path, .channels, "couldn't read file") catch return null) |h| return vfs.read(it, h, "couldn't read file", path) catch null;
    const rel = (fsroot.normal(it, path) catch return null) orelse return null;
    const fd = switch (fsroot.openRel(it, rel, .{}, 0) catch return null) {
        .fd => |x| x,
        .err => return null,
    };
    defer sys.close(fd);
    var text: std.ArrayList(u8) = .empty;
    while (true) {
        try text.ensureUnusedCapacity(a, 16384);
        const got = switch (sys.readFile(fd, text.unusedCapacitySlice())) {
            .n => |x| x,
            .err => return null,
        };
        if (got == 0) break;
        text.items.len += got;
        try it.checkMem();
    }
    return text.items;
}

/// The hexadecimal digits of a text, with white space between them.
const Hex = struct {
    text: []const u8,
    at: usize = 0,

    fn digits(h: *Hex, n: usize) ?u16 {
        var v: u16 = 0;
        var k: usize = 0;
        while (k < n) {
            if (h.at >= h.text.len) return null;
            const c = h.text[h.at];
            h.at += 1;
            if (c == ' ' or c == '\t' or c == '\r' or c == '\n') {
                if (k == 0) continue;
                return null;
            }
            v = (v << 4) | (std.fmt.charToDigit(c, 16) catch return null);
            k += 1;
        }
        return v;
    }
};

fn parse(it: *Interp, name: []const u8, text: []const u8) Error!?Encoding {
    const a = it.alloc();
    var lines = std.mem.splitScalar(u8, text, '\n');
    var kind: u8 = 0;
    while (lines.next()) |raw| {
        const l = std.mem.trim(u8, raw, " \t\r");
        if (l.len == 0 or l[0] == '#') continue;
        kind = l[0];
        break;
    }
    if (kind == 'E') return try parseEscape(it, &lines);
    if (kind != 'S' and kind != 'D' and kind != 'M') return null;
    var head = std.mem.tokenizeAny(u8, lines.next() orelse return null, " \t\r");
    const fallback = std.fmt.parseInt(u16, head.next() orelse return null, 16) catch return null;
    const symbol = !eql(head.next() orelse "0", "0");
    const count = std.fmt.parseInt(usize, head.next() orelse return null, 10) catch return null;
    const t = try a.create(Table);
    t.* = .{ .fallback = fallback };
    var hex: Hex = .{ .text = lines.rest() };
    for (0..@min(count, 256)) |_| {
        const hi = hex.digits(2) orelse return null;
        const p = try a.create(Page);
        for (p) |*v| v.* = hex.digits(4) orelse return null;
        t.to[@as(u8, @truncate(hi))] = p;
    }
    for (1..256) |hi| t.lead[hi] = kind == 'D' or t.to[hi] != null;
    if (kind == 'D') t.lead[0] = true;
    // The inverse table. A later code of a character replaces an
    // earlier one.
    for (0..256) |hi| {
        const p = t.to[hi] orelse continue;
        for (p, 0..) |cp, lo| {
            if (cp == 0) continue;
            (try fromPage(a, t, cp >> 8))[cp & 0xff] = @intCast((hi << 8) | lo);
        }
    }
    if (kind == 'M') {
        if (t.from[0]) |p| {
            if (p['\\'] == 0) p['\\'] = '\\';
        }
    }
    if (symbol) {
        // A symbol font shows the characters of page 0 as they are.
        const p = try fromPage(a, t, 0);
        for (0..256) |lo| {
            if (t.toChar(0, @intCast(lo)) != 0) p[lo] = @intCast(lo);
        }
    }
    // An `R` section gives more codes for the inverse table: each line
    // has the code, then the characters that take it.
    const rest = text[@min(hex.at + (text.len - lines.rest().len), text.len)..];
    var more = std.mem.splitScalar(u8, rest, '\n');
    var in_r = false;
    while (more.next()) |raw| {
        const l = std.mem.trim(u8, raw, " \t\r");
        if (l.len == 0) continue;
        if (!in_r) {
            if (l[0] != 'R') break;
            in_r = true;
            continue;
        }
        var words = std.mem.tokenizeAny(u8, l, " \t");
        const to = std.fmt.parseInt(u16, words.next() orelse continue, 16) catch continue;
        if (to == 0) continue;
        while (words.next()) |w| {
            const from = std.fmt.parseInt(u16, w, 16) catch continue;
            if (from != 0) (try fromPage(a, t, from >> 8))[from & 0xff] = to;
        }
    }
    if (!it.tcl9()) try fix86(it, name, t);
    return .{ .table = t };
}

/// The bytes of page 0 of the table of `name` that Tcl 8.6 maps and
/// Tcl 9.1 does not: the tables of ztcl are those of 9.1, and the C1
/// controls (0x80 to 0x9F), the byte 0x7F of `ascii` and `tis-620`, and
/// the bytes 0x9F and 0xA7 of `cp864` came back to the character of
/// their value in 8.6.
fn fix86(it: *Interp, name: []const u8, t: *Table) Error!void {
    const p = t.to[0] orelse return;
    const inv = try fromPage(it.alloc(), t, 0);
    // tclsh 8.6 reads these bytes of koi8-t and tis-620, and writes none.
    const one_way = eql(name, "koi8-t") or eql(name, "tis-620");
    for (0x80..0xA0) |lo| {
        if (!t.lead[lo] and p[lo] == 0) {
            p[lo] = @intCast(lo);
            if (!one_way) inv[lo] = @intCast(lo);
        }
    }
    if (eql(name, "ascii") or eql(name, "tis-620")) {
        p[0x7F] = 0;
        inv[0x7F] = 0;
    }
    if (eql(name, "cp864")) {
        p[0x9F] = 0x9F;
        inv[0x9F] = 0x9F;
        (try fromPage(it.alloc(), t, 0xFE))[0x73] = 0;
        p[0xA7] = 0;
        (try fromPage(it.alloc(), t, 0x20))[0xAC] = 0;
    }
}

fn fromPage(a: std.mem.Allocator, t: *Table, hi: usize) !*Page {
    if (t.from[hi]) |p| return p;
    const p = try a.create(Page);
    p.* = @splat(0);
    t.from[hi] = p;
    return p;
}

/// The words of a line of an escape-driven file, as a Tcl list: a word
/// in braces is as it is, and a backslash starts an escape.
fn escapeWords(a: std.mem.Allocator, line: []const u8) ![]const []const u8 {
    var words: std.ArrayList([]const u8) = .empty;
    var i: usize = 0;
    while (i < line.len) {
        while (i < line.len and std.ascii.isWhitespace(line[i])) i += 1;
        if (i >= line.len) break;
        if (line[i] == '{') {
            const end = std.mem.indexOfScalarPos(u8, line, i, '}') orelse line.len;
            try words.append(a, line[i + 1 .. end]);
            i = end + 1;
            continue;
        }
        var w: std.ArrayList(u8) = .empty;
        while (i < line.len and !std.ascii.isWhitespace(line[i])) {
            if (line[i] == '\\' and i + 1 < line.len) {
                i += 1;
                if (line[i] == 'x') {
                    var v: u8 = 0;
                    var k: usize = 0;
                    i += 1;
                    while (k < 2 and i < line.len) : (k += 1) {
                        const d = std.fmt.charToDigit(line[i], 16) catch break;
                        v = (v << 4) | d;
                        i += 1;
                    }
                    try w.append(a, v);
                    continue;
                }
            }
            try w.append(a, line[i]);
            i += 1;
        }
        try words.append(a, w.items);
    }
    return words.items;
}

fn parseEscape(it: *Interp, lines: *std.mem.SplitIterator(u8, .scalar)) Error!?Encoding {
    const a = it.alloc();
    const x = try a.create(Escape);
    x.* = .{};
    var subs: std.ArrayList(Escape.Sub) = .empty;
    while (lines.next()) |raw| {
        const w = try escapeWords(a, std.mem.trim(u8, raw, " \t\r"));
        if (w.len < 2) continue;
        if (eql(w[0], "name")) continue;
        if (eql(w[0], "init")) {
            x.init = w[1];
        } else if (eql(w[0], "final")) {
            x.final = w[1];
        } else try subs.append(a, .{ .name = w[0], .seq = w[1] });
    }
    x.subs = subs.items;
    for (x.subs) |s| {
        if (s.seq.len > 0) x.lead[s.seq[0]] = true;
    }
    if (x.init.len > 0) x.lead[x.init[0]] = true;
    if (x.final.len > 0) x.lead[x.final[0]] = true;
    if (x.subs.len == 0) return null;
    return .{ .escape = x };
}

/// The table of the encoding `ascii` or `iso8859-1`, for the escape
/// encodings that select them.
fn latinTable(a: std.mem.Allocator, ascii: bool, tcl9: bool) !*const Table {
    const t = try a.create(Table);
    t.* = .{};
    const to = try a.create(Page);
    const from = try a.create(Page);
    for (0..256) |i| {
        const v: u16 = if (ascii and (i >= 0x80 or (!tcl9 and i == 0x7F))) 0 else @intCast(i);
        to[i] = v;
        from[i] = v;
    }
    t.to[0] = to;
    t.from[0] = from;
    return t;
}

/// The table of sub-encoding `k`. It loads the table on first use.
pub fn subTable(it: *Interp, x: *Escape, k: usize) Error!*const Table {
    const s = &x.subs[k];
    if (s.table) |t| return t;
    if (eql(s.name, "ascii") or eql(s.name, "iso8859-1")) {
        s.table = try latinTable(it.alloc(), eql(s.name, "ascii"), it.tcl9());
    } else if (try lookup(it, s.name)) |e| switch (e) {
        .table => |t| s.table = t,
        .escape, .utf16, .wide => {},
    };
    return s.table orelse it.failWord("TCL LOOKUP ENCODING", s.name, "unknown encoding \"{s}\"", .{s.name});
}

/// The encoding `name` for a channel. It is null for an encoding that
/// a channel converts with no table: `utf-8`, `identity`, `binary`, and
/// `iso8859-1`. `unicode` is `utf16`.
pub fn forChannel(it: *Interp, name: []const u8) Error!?Encoding {
    if (hidden(it, name)) return null;
    if (eql(name, "unicode") or eql(name, "utf-16") or eql(name, "utf-16le")) return .utf16;
    if (encuni.form(name)) |f| return .{ .wide = f };
    if (eql(name, "ascii")) {
        if (it.enc_tables.get(name)) |e| return e;
        const e: Encoding = .{ .table = try latinTable(it.alloc(), true, it.tcl9()) };
        try it.enc_tables.put(it.alloc(), "ascii", e);
        return e;
    }
    return lookup(it, name);
}

pub const Got = struct { used: usize, chars: usize };

/// The character of a byte that a table has no code for. Tcl 9 takes the
/// one of cp1252 for 0x80 to 0x9F, and Tcl 8.6 the number of the byte.
fn byteChar(it: *Interp, b: u8) u16 {
    return if (it.tcl9()) @intCast(encuni.tcl8Byte(b)) else b;
}

/// Appends the text of the bytes `src` to `out`, at most `limit`
/// characters. The first bytes of a character with no end stay: `used`
/// stops before them, unless `end` is true.
pub fn toUtf(it: *Interp, e: Encoding, st: *State, src: []const u8, end: bool, limit: usize, out: *std.ArrayList(u8)) Error!Got {
    const a = it.alloc();
    var i: usize = 0;
    var n: usize = 0;
    switch (e) {
        .wide => |f| {
            const r = encuni.span(f, src, end, limit);
            const d = try encuni.decode(a, f, src[0..r.used], uniProfile(st.profile));
            try out.appendSlice(a, d.text);
            if (d.fail == null) return .{ .used = r.used, .chars = r.chars };
            st.fail = d.fail_byte;
            return .{ .used = d.fail_byte, .chars = encuni.span(f, src[0..d.fail_byte], true, limit).chars };
        },
        .utf16 => {
            while (i + 1 < src.len and n < limit) : (n += 1) {
                var cp: u21 = @as(u21, src[i]) | (@as(u21, src[i + 1]) << 8);
                if (cp >= 0xD800 and cp < 0xDC00) {
                    // The second half of a pair is not here yet.
                    if (i + 3 >= src.len and !end) break;
                    if (i + 3 < src.len) {
                        const lo: u21 = @as(u21, src[i + 2]) | (@as(u21, src[i + 3]) << 8);
                        if (lo >= 0xDC00 and lo < 0xE000) {
                            cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00);
                            i += 2;
                        } else if (st.profile == .strict) {
                            // A high half with no low half (io-20).
                            st.fail = i;
                            break;
                        } else if (st.profile == .replace) cp = 0xFFFD;
                    } else {
                        // The end of the input cuts the pair.
                        if (st.profile == .strict) {
                            st.fail = i;
                            break;
                        }
                        if (st.profile == .replace) cp = 0xFFFD;
                    }
                } else if (cp >= 0xDC00 and cp < 0xE000) {
                    // A low half that opens no pair (io-20).
                    if (st.profile == .strict) {
                        st.fail = i;
                        break;
                    }
                    if (st.profile == .replace) cp = 0xFFFD;
                }
                try put(a, out, cp);
                i += 2;
            }
            // One byte is left: the end of the input cuts a unit (io-20).
            if (end and i + 1 >= src.len and i < src.len and n < limit) {
                if (st.profile == .strict) {
                    st.fail = i;
                } else {
                    try put(a, out, 0xFFFD);
                    i += 1;
                    n += 1;
                }
            }
        },
        .table => |t| while (i < src.len and n < limit) : (n += 1) {
            const b = src[i];
            var two = false;
            var ch: u16 = undefined;
            if (t.lead[b]) {
                if (i + 1 >= src.len) {
                    if (!end) break;
                    // A lead byte with nothing after it: TableToUtfProc.
                    if (st.profile == .strict) {
                        st.fail = i;
                        break;
                    }
                    ch = if (st.profile == .replace) 0xFFFD else byteChar(it, b);
                } else {
                    ch = t.toChar(b, src[i + 1]);
                    two = true;
                }
            } else ch = t.toChar(0, b);
            // A code with no character is the character of its byte.
            if (ch == 0 and b != 0) {
                if (st.profile == .strict) {
                    st.fail = if (two) i + 1 else i;
                    break;
                }
                ch = if (st.profile == .replace) 0xFFFD else byteChar(it, b);
                two = false;
            }
            try put(a, out, ch);
            i += if (two) 2 else 1;
        },
        .escape => |x| {
            var tab: ?*const Table = null;
            while (i < src.len and n < limit) {
                const b = src[i];
                if (x.lead[b]) {
                    const left = src.len - i;
                    const at = src[i..];
                    var longest = @max(x.init.len, x.final.len);
                    var checked: usize = 0;
                    if (x.init.len <= left) checked += 1;
                    if (x.init.len > 0 and std.mem.startsWith(u8, at, x.init)) {
                        i += x.init.len;
                        continue;
                    }
                    if (x.final.len <= left) checked += 1;
                    if (x.final.len > 0 and std.mem.startsWith(u8, at, x.final)) {
                        i += x.final.len;
                        continue;
                    }
                    var hit: ?usize = null;
                    for (x.subs, 0..) |s, k| {
                        longest = @max(longest, s.seq.len);
                        if (s.seq.len > left) continue;
                        checked += 1;
                        if (s.seq.len > 0 and std.mem.startsWith(u8, at, s.seq)) {
                            hit = k;
                            break;
                        }
                    }
                    if (hit) |k| {
                        st.sub = k;
                        tab = null;
                        i += x.subs[k].seq.len;
                        continue;
                    }
                    // An unknown sequence is dropped. A sequence that
                    // can continue in the next bytes waits for them.
                    if (checked == x.subs.len + 2 or end) {
                        if (st.profile == .strict) {
                            st.fail = i;
                            break;
                        }
                        if (st.profile == .replace or it.tcl9()) {
                            try put(a, out, 0xFFFD);
                            n += 1;
                        }
                        i = @min(src.len, i + longest);
                        continue;
                    }
                    break;
                }
                const t = tab orelse try subTable(it, x, st.sub);
                tab = t;
                var hi: u8 = 0;
                var lo = b;
                if (t.lead[b]) {
                    if (i + 1 >= src.len) {
                        if (end and it.tcl9()) {
                            if (st.profile == .strict) {
                                st.fail = i;
                            } else {
                                try put(a, out, 0xFFFD);
                                n += 1;
                                i += 1;
                            }
                        }
                        break;
                    }
                    hi = b;
                    lo = src[i + 1];
                    i += 1;
                }
                try put(a, out, t.toChar(hi, lo));
                i += 1;
                n += 1;
            }
        },
    }
    return .{ .used = i, .chars = n };
}

fn putWord(a: std.mem.Allocator, out: *std.ArrayList(u8), t: *const Table, word: u16) !void {
    if (t.lead[word >> 8]) try out.append(a, @intCast(word >> 8));
    try out.append(a, @truncate(word));
}

/// Appends the bytes of the text `text` to `out`. With `end`, an
/// escape-driven encoding goes back to its first table and adds its
/// `final` bytes.
pub fn fromUtf(it: *Interp, e: Encoding, st: *State, text: []const u8, end: bool, out: *std.ArrayList(u8)) Error!void {
    const a = it.alloc();
    var chars: Chars = .{ .text = text };
    var nchar: usize = 0;
    switch (e) {
        .wide => |f| {
            const r = try encuni.encode(a, f, text, uniProfile(st.profile));
            try out.appendSlice(a, r.text);
            if (r.fail) |k| st.fail = k;
        },
        .utf16 => while (chars.next()) |cp_in| : (nchar += 1) {
            // Tcl 9 refuses a lone surrogate with the profile strict, and
            // writes U+FFFD with replace (io-19).
            var cp = cp_in;
            if (cp >= 0xD800 and cp < 0xE000) switch (st.profile) {
                .strict => {
                    st.fail = nchar;
                    break;
                },
                .replace => cp = 0xFFFD,
                .tcl8 => {},
            };
            if (cp >= 0x10000) {
                const v = cp - 0x10000;
                const hi: u21 = 0xD800 + (v >> 10);
                const lo: u21 = 0xDC00 + (v & 0x3ff);
                try out.appendSlice(a, &.{ @truncate(hi), @truncate(hi >> 8), @truncate(lo), @truncate(lo >> 8) });
            } else try out.appendSlice(a, &.{ @truncate(cp), @truncate(cp >> 8) });
        },
        .table => |t| while (chars.next()) |cp| : (nchar += 1) {
            var word = t.fromChar(cp);
            if (word == 0 and cp != 0) {
                if (st.profile == .strict) {
                    st.fail = nchar;
                    break;
                }
                word = t.fallback;
            }
            try putWord(a, out, t, word);
        },
        .escape => |x| {
            if (!st.started) {
                st.started = true;
                st.sub = 0;
                try out.appendSlice(a, x.init);
            }
            var t = try subTable(it, x, st.sub);
            while (chars.next()) |cp| : (nchar += 1) {
                var word = t.fromChar(cp);
                if (word == 0 and cp != 0) {
                    const old = st.sub;
                    var hit: ?usize = null;
                    for (0..x.subs.len) |k| {
                        const tk = try subTable(it, x, k);
                        word = tk.fromChar(cp);
                        if (word != 0) {
                            hit = k;
                            t = tk;
                            break;
                        }
                    }
                    if (hit) |k| {
                        st.sub = k;
                    } else {
                        if (st.profile == .strict) {
                            st.fail = nchar;
                            break;
                        }
                        t = try subTable(it, x, old);
                        word = t.fallback;
                    }
                    if (st.sub != old) try out.appendSlice(a, x.subs[st.sub].seq);
                }
                try putWord(a, out, t, word);
            }
            if (end and st.fail == null) {
                if (st.sub != 0) try out.appendSlice(a, x.subs[0].seq);
                try out.appendSlice(a, x.final);
                st.* = .{ .profile = st.profile };
            }
        },
    }
}
