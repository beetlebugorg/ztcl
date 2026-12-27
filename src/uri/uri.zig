//! A parser and a formatter of URIs (RFC 3986), with the resolution of a
//! reference, the percent encoding, and the pairs of a query.
//!
//! `parse` cuts a text at the delimiters in the order of appendix B: the
//! scheme ends at the first `:` before any of `/?#`, the fragment starts
//! at the first `#`, and the query at the first `?`. After `//`, the
//! authority ends at the next `/`. Its user information ends at the last
//! `@`, and the user at the first `:`. Each part is then checked against
//! its character set, so a text outside the grammar is a fault. A part
//! is a slice of the text with its percent encoding, and a part with no
//! delimiter is null: `http://h?` has an empty query and `http://h` has
//! none. So the format of the parts gives the same text again.
//!
//! `format` checks each part the same way and also the rules between the
//! parts, so its result always parses to the same parts.
//!
//! `resolve` is the algorithm of section 5.2. The dot segments go out in
//! one pass with an output that is a stack of segments. A result with no
//! authority and a path that starts with `//` gets the prefix `/.`,
//! since the text would else have an authority (erratum 4547).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;
const List = std.ArrayList(u8);

pub const Part = enum { scheme, user, password, host, port, path, query, fragment };

/// The parts of a URI, with their percent encoding. RFC 3986 gives each
/// URI a path, which can be empty.
pub const Parts = struct {
    scheme: ?[]const u8 = null,
    user: ?[]const u8 = null,
    password: ?[]const u8 = null,
    host: ?[]const u8 = null,
    port: ?[]const u8 = null,
    path: []const u8 = "",
    query: ?[]const u8 = null,
    fragment: ?[]const u8 = null,

    pub fn get(p: Parts, part: Part) ?[]const u8 {
        return switch (part) {
            .path => p.path,
            inline else => |t| @field(p, @tagName(t)),
        };
    }

    pub fn set(p: *Parts, part: Part, s: []const u8) void {
        switch (part) {
            .path => p.path = s,
            inline else => |t| @field(p, @tagName(t)) = s,
        }
    }
};

/// Why a text is not a URI.
pub const Fault = struct {
    kind: Kind = .char,
    part: Part = .path,
    /// The place in the text of `parse`, or in the part of `format`.
    at: usize = 0,
    /// The byte of `char`, or the text of the `escape`.
    text: []const u8 = "",

    pub const Kind = enum {
        /// A byte that the part cannot hold.
        char,
        /// A `%` with no two hexadecimal digits after it.
        escape,
        /// A scheme that does not start with a letter, or is empty.
        scheme,
        /// A bad address in brackets.
        address,
        /// A user or a port with no host.
        no_host,
        /// A password with no user.
        no_user,
        /// A path after an authority that does not start with `/`.
        path_rootless,
        /// A path that starts with `//` with no authority.
        path_slashes,
        /// A `:` in the first segment with no scheme.
        path_colon,
    };
};

pub const Error = error{BadUri};

fn unreserved(c: u8) bool {
    return switch (c) {
        'a'...'z', 'A'...'Z', '0'...'9', '-', '.', '_', '~' => true,
        else => false,
    };
}

fn subDelim(c: u8) bool {
    return switch (c) {
        '!', '$', '&', '\'', '(', ')', '*', '+', ',', ';', '=' => true,
        else => false,
    };
}

/// True when the part can hold the byte with no percent encoding.
pub fn allowed(part: Part, c: u8) bool {
    return switch (part) {
        .scheme => std.ascii.isAlphanumeric(c) or c == '+' or c == '-' or c == '.',
        .port => std.ascii.isDigit(c),
        .user, .host => unreserved(c) or subDelim(c),
        .password => unreserved(c) or subDelim(c) or c == ':',
        .path => unreserved(c) or subDelim(c) or c == ':' or c == '@' or c == '/',
        .query, .fragment => unreserved(c) or subDelim(c) or c == ':' or c == '@' or c == '/' or c == '?',
    };
}

fn isEscape(s: []const u8, i: usize) bool {
    return i + 2 < s.len and std.ascii.isHex(s[i + 1]) and std.ascii.isHex(s[i + 2]);
}

/// The text of a bad escape at `i`: the `%` and up to two printable
/// ASCII characters after it.
pub fn escapeText(s: []const u8, i: usize) []const u8 {
    var end = i + 1;
    while (end < s.len and end < i + 3 and s[end] > 0x20 and s[end] < 0x7f) end += 1;
    return s[i..end];
}

fn check(part: Part, s: []const u8, base: usize, f: *Fault) Error!void {
    if (part == .scheme and (s.len == 0 or !std.ascii.isAlphabetic(s[0]))) {
        f.* = .{ .kind = .scheme, .part = part, .at = base };
        return error.BadUri;
    }
    if (part == .host and s.len > 0 and s[0] == '[') {
        const good = s.len > 2 and s[s.len - 1] == ']' and
            (isIp6(s[1 .. s.len - 1]) or isIpFuture(s[1 .. s.len - 1]));
        if (good) return;
        f.* = .{ .kind = .address, .part = part, .at = base };
        return error.BadUri;
    }
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        if (allowed(part, s[i])) continue;
        if (s[i] == '%' and part != .scheme and part != .port) {
            if (isEscape(s, i)) {
                i += 2;
                continue;
            }
            f.* = .{ .kind = .escape, .part = part, .at = base + i, .text = escapeText(s, i) };
            return error.BadUri;
        }
        f.* = .{ .kind = .char, .part = part, .at = base + i, .text = s[i .. i + 1] };
        return error.BadUri;
    }
}

/// An IPv6 address of RFC 3986: groups of one to four hexadecimal digits,
/// at most one `::` for one or more groups, and an IPv4 address in place
/// of the last two groups.
pub fn isIp6(s: []const u8) bool {
    var groups: usize = 0;
    var gap = false;
    var i: usize = 0;
    if (std.mem.startsWith(u8, s, "::")) {
        gap = true;
        i = 2;
        if (i == s.len) return true;
    }
    while (true) {
        const end = std.mem.indexOfScalarPos(u8, s, i, ':') orelse s.len;
        const g = s[i..end];
        if (end == s.len and std.mem.indexOfScalar(u8, g, '.') != null) {
            if (!isIp4(g)) return false;
            groups += 2;
            break;
        }
        if (g.len == 0 or g.len > 4) return false;
        for (g) |c| if (!std.ascii.isHex(c)) return false;
        groups += 1;
        if (end == s.len) break;
        i = end + 1;
        if (i < s.len and s[i] == ':') {
            if (gap) return false;
            gap = true;
            i += 1;
            if (i == s.len) break;
        }
    }
    return if (gap) groups <= 7 else groups == 8;
}

fn isIp4(s: []const u8) bool {
    var n: usize = 0;
    var it = std.mem.splitScalar(u8, s, '.');
    while (it.next()) |d| {
        n += 1;
        if (d.len == 0 or d.len > 3 or (d.len > 1 and d[0] == '0')) return false;
        var v: usize = 0;
        for (d) |c| {
            if (!std.ascii.isDigit(c)) return false;
            v = v * 10 + (c - '0');
        }
        if (v > 255) return false;
    }
    return n == 4;
}

/// `v`, hexadecimal digits, `.`, and one or more characters.
fn isIpFuture(s: []const u8) bool {
    if (s.len == 0 or (s[0] != 'v' and s[0] != 'V')) return false;
    const dot = std.mem.indexOfScalar(u8, s, '.') orelse return false;
    if (dot < 2 or dot + 1 == s.len) return false;
    for (s[1..dot]) |c| if (!std.ascii.isHex(c)) return false;
    for (s[dot + 1 ..]) |c| if (!allowed(.password, c)) return false;
    return true;
}

/// Cuts `text` into its parts. The parts are slices of `text`. A fault
/// goes in `f`.
pub fn parse(text: []const u8, f: *Fault) Error!Parts {
    var p: Parts = .{};
    var rest = text;
    if (std.mem.indexOfAny(u8, rest, ":/?#")) |i| {
        if (rest[i] == ':') {
            p.scheme = rest[0..i];
            rest = rest[i + 1 ..];
        }
    }
    if (std.mem.indexOfScalar(u8, rest, '#')) |i| {
        p.fragment = rest[i + 1 ..];
        rest = rest[0..i];
    }
    if (std.mem.indexOfScalar(u8, rest, '?')) |i| {
        p.query = rest[i + 1 ..];
        rest = rest[0..i];
    }
    if (std.mem.startsWith(u8, rest, "//")) {
        const end = std.mem.indexOfScalarPos(u8, rest, 2, '/') orelse rest.len;
        var auth = rest[2..end];
        rest = rest[end..];
        if (std.mem.lastIndexOfScalar(u8, auth, '@')) |i| {
            const info = auth[0..i];
            auth = auth[i + 1 ..];
            const colon = std.mem.indexOfScalar(u8, info, ':');
            p.user = info[0 .. colon orelse info.len];
            if (colon) |c| p.password = info[c + 1 ..];
        }
        // The port starts at the first `:` after an address in brackets.
        const from = if (auth.len > 0 and auth[0] == '[') std.mem.indexOfScalar(u8, auth, ']') orelse auth.len else 0;
        const colon = std.mem.indexOfScalarPos(u8, auth, from, ':');
        p.host = auth[0 .. colon orelse auth.len];
        if (colon) |c| p.port = auth[c + 1 ..];
    }
    p.path = rest;
    for (std.enums.values(Part)) |part| {
        const s = p.get(part) orelse continue;
        try check(part, s, @intFromPtr(s.ptr) - @intFromPtr(text.ptr), f);
    }
    return p;
}

/// Appends the text of `p` to `out`, after a check of each part and of
/// the rules between them. A host that is an IPv6 address with no
/// brackets gets them.
pub fn format(a: Allocator, out: *List, p: Parts, f: *Fault) (Error || Allocator.Error)!void {
    var q = p;
    var buf: [48]u8 = undefined;
    if (p.host) |h| {
        // The longest IPv6 address has 45 characters.
        if (h.len <= 45 and std.mem.indexOfScalar(u8, h, ':') != null and isIp6(h)) {
            buf[0] = '[';
            @memcpy(buf[1..][0..h.len], h);
            buf[h.len + 1] = ']';
            q.host = buf[0 .. h.len + 2];
        }
    }
    for (std.enums.values(Part)) |part| {
        if (q.get(part)) |s| try check(part, s, 0, f);
    }
    const kind: ?Fault.Kind = if (q.host == null and (q.user != null or q.password != null or q.port != null))
        .no_host
    else if (q.password != null and q.user == null)
        .no_user
    else if (q.host != null and q.path.len > 0 and q.path[0] != '/')
        .path_rootless
    else if (q.host == null and std.mem.startsWith(u8, q.path, "//"))
        .path_slashes
    else if (q.host == null and q.scheme == null and colonFirst(q.path))
        .path_colon
    else
        null;
    if (kind) |k| {
        f.* = .{ .kind = k, .part = switch (k) {
            .no_host => if (q.user != null) .user else if (q.password != null) .password else .port,
            .no_user => .password,
            else => .path,
        } };
        return error.BadUri;
    }
    try compose(a, out, q);
}

fn colonFirst(path: []const u8) bool {
    const i = std.mem.indexOfAny(u8, path, ":/") orelse return false;
    return path[i] == ':';
}

/// Section 5.3, with the user information in its parts.
fn compose(a: Allocator, out: *List, p: Parts) Allocator.Error!void {
    const pieces = [_]struct { []const u8, ?[]const u8, []const u8 }{
        .{ "", p.scheme, ":" },
        .{ "//", if (p.host != null) "" else null, "" },
        .{ "", p.user, "" },
        .{ ":", p.password, "" },
        .{ "@", if (p.user != null) "" else null, "" },
        .{ "", p.host, "" },
        .{ ":", p.port, "" },
        .{ "", p.path, "" },
        .{ "?", p.query, "" },
        .{ "#", p.fragment, "" },
    };
    for (pieces) |t| {
        const s = t[1] orelse continue;
        try out.appendSlice(a, t[0]);
        try out.appendSlice(a, s);
        try out.appendSlice(a, t[2]);
    }
}

/// Appends the target of the reference `r` with the base `b`, which has
/// a scheme (section 5.2.2).
pub fn resolve(a: Allocator, out: *List, b: Parts, r: Parts) Allocator.Error!void {
    var t = b;
    t.fragment = r.fragment;
    var path: List = .empty;
    defer path.deinit(a);
    // The two bytes are room for the prefix `/.`.
    try path.appendSlice(a, "/.");
    if (r.scheme != null or r.host != null) {
        t = r;
        if (r.scheme == null) t.scheme = b.scheme;
        try path.appendSlice(a, r.path);
    } else if (r.path.len == 0) {
        if (r.query != null) t.query = r.query;
        return compose(a, out, t);
    } else {
        t.query = r.query;
        if (r.path[0] != '/') {
            // Section 5.2.3: the segments of the base before its last one.
            if (b.host != null and b.path.len == 0) {
                try path.append(a, '/');
            } else if (std.mem.lastIndexOfScalar(u8, b.path, '/')) |i| {
                try path.appendSlice(a, b.path[0 .. i + 1]);
            }
        }
        try path.appendSlice(a, r.path);
    }
    const n = removeDots(path.items[2..]);
    const clean = path.items[2..][0..n];
    t.path = if (t.host == null and std.mem.startsWith(u8, clean, "//")) path.items[0 .. n + 2] else clean;
    try compose(a, out, t);
}

/// Removes the segments `.` and `..` in place (section 5.2.4) and gives
/// the length. The output is never longer than the input read so far.
fn removeDots(s: []u8) usize {
    var n: usize = 0;
    var in: []const u8 = s;
    while (in.len > 0) {
        if (std.mem.startsWith(u8, in, "../")) {
            in = in[3..];
        } else if (std.mem.startsWith(u8, in, "./") or std.mem.startsWith(u8, in, "/./")) {
            in = in[2..];
        } else if (std.mem.eql(u8, in, "/.")) {
            in = "/";
        } else if (std.mem.startsWith(u8, in, "/../")) {
            in = in[3..];
            n = std.mem.lastIndexOfScalar(u8, s[0..n], '/') orelse 0;
        } else if (std.mem.eql(u8, in, "/..")) {
            in = "/";
            n = std.mem.lastIndexOfScalar(u8, s[0..n], '/') orelse 0;
        } else if (std.mem.eql(u8, in, ".") or std.mem.eql(u8, in, "..")) {
            in = "";
        } else {
            const end = std.mem.indexOfScalarPos(u8, in, 1, '/') orelse in.len;
            std.mem.copyForwards(u8, s[n..], in[0..end]);
            n += end;
            in = in[end..];
        }
    }
    return n;
}

/// What `escape` keeps as it is.
pub const Set = enum {
    path,
    query,
    fragment,
    userinfo,
    all,
    /// `all`, with a space as `+`: a key or a value of a query.
    form,

    fn keeps(set: Set, c: u8) bool {
        return switch (set) {
            .path => allowed(.path, c),
            .query => allowed(.query, c),
            .fragment => allowed(.fragment, c),
            // With no `:`, which ends the user.
            .userinfo => allowed(.user, c),
            .all, .form => unreserved(c),
        };
    }
};

/// Appends `s` with each byte outside the set as `%XX`.
pub fn escape(a: Allocator, out: *List, s: []const u8, set: Set) Allocator.Error!void {
    try out.ensureUnusedCapacity(a, s.len);
    for (s) |c| {
        if (set.keeps(c)) {
            try out.append(a, c);
        } else if (c == ' ' and set == .form) {
            try out.append(a, '+');
        } else {
            const hex = "0123456789ABCDEF";
            try out.appendSlice(a, &.{ '%', hex[c >> 4], hex[c & 15] });
        }
    }
}

/// Appends `s` with each `%XX` as its byte, and with `plus` each `+` as
/// a space. The place of a bad escape goes in `at`.
pub fn unescape(a: Allocator, out: *List, s: []const u8, plus: bool, at: *usize) (Error || Allocator.Error)!void {
    try out.ensureUnusedCapacity(a, s.len);
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        if (s[i] == '%') {
            if (!isEscape(s, i)) {
                at.* = i;
                return error.BadUri;
            }
            out.appendAssumeCapacity(std.fmt.parseInt(u8, s[i + 1 .. i + 3], 16) catch unreachable);
            i += 2;
        } else {
            out.appendAssumeCapacity(if (plus and s[i] == '+') ' ' else s[i]);
        }
    }
}

const testing = std.testing;

fn expectParse(text: []const u8, want: Parts) !void {
    var f: Fault = .{};
    const p = try parse(text, &f);
    try testing.expectEqualDeep(want, p);
    var out: List = .empty;
    defer out.deinit(testing.allocator);
    try format(testing.allocator, &out, p, &f);
    try testing.expectEqualStrings(text, out.items);
}

test "the parts of a URI" {
    try expectParse("http://u:p@h.example:80/a/b;c?q=1#f", .{ .scheme = "http", .user = "u", .password = "p", .host = "h.example", .port = "80", .path = "/a/b;c", .query = "q=1", .fragment = "f" });
    // The examples of section 1.1.2.
    try expectParse("ftp://ftp.is.co.za/rfc/rfc1808.txt", .{ .scheme = "ftp", .host = "ftp.is.co.za", .path = "/rfc/rfc1808.txt" });
    try expectParse("ldap://[2001:db8::7]/c=GB?objectClass?one", .{ .scheme = "ldap", .host = "[2001:db8::7]", .path = "/c=GB", .query = "objectClass?one" });
    try expectParse("mailto:John.Doe@example.com", .{ .scheme = "mailto", .path = "John.Doe@example.com" });
    try expectParse("tel:+1-816-555-1212", .{ .scheme = "tel", .path = "+1-816-555-1212" });
    try expectParse("telnet://192.0.2.16:80/", .{ .scheme = "telnet", .host = "192.0.2.16", .port = "80", .path = "/" });
    try expectParse("urn:oasis:names:specification:docbook:dtd:xml:4.1.2", .{ .scheme = "urn", .path = "oasis:names:specification:docbook:dtd:xml:4.1.2" });
    // References with no scheme.
    try expectParse("", .{});
    try expectParse("//h", .{ .host = "h" });
    try expectParse("a/b:c", .{ .path = "a/b:c" });
    try expectParse("?a:b", .{ .query = "a:b" });
}

test "a part that is empty and there" {
    try expectParse("http://h?", .{ .scheme = "http", .host = "h", .query = "" });
    try expectParse("http://h#", .{ .scheme = "http", .host = "h", .fragment = "" });
    try expectParse("http://h/?#", .{ .scheme = "http", .host = "h", .path = "/", .query = "", .fragment = "" });
    try expectParse("http://h:/", .{ .scheme = "http", .host = "h", .port = "", .path = "/" });
    try expectParse("http://@h", .{ .scheme = "http", .user = "", .host = "h" });
    try expectParse("http://:@h", .{ .scheme = "http", .user = "", .password = "", .host = "h" });
    try expectParse("file:///x", .{ .scheme = "file", .host = "", .path = "/x" });
    try expectParse("a:", .{ .scheme = "a" });
    try expectParse("//", .{ .host = "" });
}

test "the faults of parse" {
    const cases = [_]struct { []const u8, Fault.Kind, Part, usize }{
        .{ ":x", .scheme, .scheme, 0 },
        .{ "1a:x", .scheme, .scheme, 0 },
        .{ "a_b:x", .char, .scheme, 1 },
        .{ "a%41:x", .char, .scheme, 1 },
        .{ "http://a b/", .char, .host, 8 },
        .{ "http://h:8x/", .char, .port, 10 },
        .{ "http://h:%30/", .char, .port, 9 },
        .{ "http://::1/", .char, .port, 8 },
        .{ "http://a@b@h/", .char, .user, 8 },
        .{ "http://u:p@q@h/", .char, .password, 10 },
        .{ "http://h/[x]", .char, .path, 9 },
        .{ "/a b", .char, .path, 2 },
        .{ "/a?b c", .char, .query, 4 },
        .{ "/a#b#c", .char, .fragment, 4 },
        .{ "/\xc3\xa9", .char, .path, 1 },
        .{ "/%", .escape, .path, 1 },
        .{ "/%4", .escape, .path, 1 },
        .{ "/%4g", .escape, .path, 1 },
        .{ "/x?%zz", .escape, .query, 3 },
        .{ "http://%x/", .escape, .host, 7 },
        .{ "http://[::1", .address, .host, 7 },
        .{ "http://[::1]x/", .address, .host, 7 },
        .{ "http://[]/", .address, .host, 7 },
        .{ "http://[1.2.3.4]/", .address, .host, 7 },
        .{ "http://[fe80::1%25en0]/", .address, .host, 7 },
    };
    for (cases) |c| {
        errdefer std.debug.print("case: {s}\n", .{c[0]});
        var f: Fault = .{};
        try testing.expectError(error.BadUri, parse(c[0], &f));
        try testing.expectEqual(c[1], f.kind);
        try testing.expectEqual(c[2], f.part);
        try testing.expectEqual(c[3], f.at);
    }
}

test "each byte in each part" {
    // The reserved characters that each part holds, from the grammar. A
    // delimiter in the text of `parse` starts a new part, so `format`
    // checks one part at a time.
    const sub = "!$&'()*+,;=";
    const Row = struct { Part, []const u8 };
    const rows = [_]Row{
        .{ .user, sub },            .{ .password, sub ++ ":" },
        .{ .host, sub },            .{ .path, sub ++ ":@/" },
        .{ .query, sub ++ ":@/?" }, .{ .fragment, sub ++ ":@/?" },
    };
    for (rows) |row| for (0..256) |i| {
        const c: u8 = @intCast(i);
        const plain = std.ascii.isAlphanumeric(c) or std.mem.indexOfScalar(u8, "-._~", c) != null;
        const want = plain or std.mem.indexOfScalar(u8, row[1], c) != null;
        errdefer std.debug.print("part {t} byte {d}\n", .{ row[0], c });
        var p: Parts = .{ .scheme = "s", .user = "u", .host = "h", .path = "/" };
        const s = [_]u8{ '/', c };
        p.set(row[0], if (row[0] == .path) &s else s[1..]);
        var f: Fault = .{};
        var out: List = .empty;
        defer out.deinit(testing.allocator);
        if (format(testing.allocator, &out, p, &f)) |_| {
            try testing.expect(want);
            try testing.expectEqualDeep(p, try parse(out.items, &f));
        } else |e| {
            try testing.expectEqual(error.BadUri, e);
            try testing.expect(!want);
            try testing.expectEqual(row[0], f.part);
        }
    };
}

test "the rules between the parts" {
    const cases = [_]struct { Parts, Fault.Kind }{
        .{ .{ .port = "1" }, .no_host },
        .{ .{ .user = "u" }, .no_host },
        .{ .{ .password = "p", .host = "h" }, .no_user },
        .{ .{ .host = "h", .path = "x" }, .path_rootless },
        .{ .{ .scheme = "a", .path = "//x" }, .path_slashes },
        .{ .{ .path = "a:b" }, .path_colon },
        .{ .{ .scheme = "" }, .scheme },
        .{ .{ .host = "1:2" }, .char },
    };
    for (cases) |c| {
        var f: Fault = .{};
        var out: List = .empty;
        defer out.deinit(testing.allocator);
        try testing.expectError(error.BadUri, format(testing.allocator, &out, c[0], &f));
        try testing.expectEqual(c[1], f.kind);
    }
    var f: Fault = .{};
    var out: List = .empty;
    defer out.deinit(testing.allocator);
    try format(testing.allocator, &out, .{ .host = "::1", .port = "80" }, &f);
    try testing.expectEqualStrings("//[::1]:80", out.items);
}

test "the addresses of IPv6" {
    for ([_][]const u8{
        "::",              "::1",                "1::",            "1:2:3:4:5:6:7:8",     "2001:db8::7",
        "1:2:3:4:5:6:7::", "::2:3:4:5:6:7:8",    "::ffff:1.2.3.4", "1:2:3:4:5:6:1.2.3.4", "1::1.2.3.4",
        "ABCD:ef01::",     "1:2:3:4:5::1.2.3.4",
    }) |s| {
        errdefer std.debug.print("address: {s}\n", .{s});
        try testing.expect(isIp6(s));
    }
    for ([_][]const u8{
        "",            ":",                     "1",       "1:2:3:4:5:6:7",    "1:2:3:4:5:6:7:8:9",
        ":::",         "1::2::3",               "12345::", "g::",              "1:2:3:4:5:6:7:8::",
        "::1:",        ":1::",                  "::1.2.3", "::1.2.3.256",      "::01.2.3.4",
        "::1.2.3.4:5", "1:2:3:4:5:6:7:1.2.3.4", "1.2.3.4", "1:2:3:4::5:6:7:8", "1:",
    }) |s| {
        errdefer std.debug.print("address: {s}\n", .{s});
        try testing.expect(!isIp6(s));
    }
    try testing.expect(isIpFuture("v1F.a:b"));
    for ([_][]const u8{ "v.a", "v1.", "vg.a", "v1", "v1.a/b", "x1.a" }) |s| try testing.expect(!isIpFuture(s));
}

fn expectResolve(base: []const u8, ref: []const u8, want: []const u8) !void {
    errdefer std.debug.print("base {s} reference {s}\n", .{ base, ref });
    var f: Fault = .{};
    var out: List = .empty;
    defer out.deinit(testing.allocator);
    try resolve(testing.allocator, &out, try parse(base, &f), try parse(ref, &f));
    try testing.expectEqualStrings(want, out.items);
    _ = try parse(out.items, &f);
}

test "the references of RFC 3986 section 5.4" {
    const cases = [_][2][]const u8{
        .{ "g:h", "g:h" },
        .{ "g", "http://a/b/c/g" },
        .{ "./g", "http://a/b/c/g" },
        .{ "g/", "http://a/b/c/g/" },
        .{ "/g", "http://a/g" },
        .{ "//g", "http://g" },
        .{ "?y", "http://a/b/c/d;p?y" },
        .{ "g?y", "http://a/b/c/g?y" },
        .{ "#s", "http://a/b/c/d;p?q#s" },
        .{ "g#s", "http://a/b/c/g#s" },
        .{ "g?y#s", "http://a/b/c/g?y#s" },
        .{ ";x", "http://a/b/c/;x" },
        .{ "g;x", "http://a/b/c/g;x" },
        .{ "g;x?y#s", "http://a/b/c/g;x?y#s" },
        .{ "", "http://a/b/c/d;p?q" },
        .{ ".", "http://a/b/c/" },
        .{ "./", "http://a/b/c/" },
        .{ "..", "http://a/b/" },
        .{ "../", "http://a/b/" },
        .{ "../g", "http://a/b/g" },
        .{ "../..", "http://a/" },
        .{ "../../", "http://a/" },
        .{ "../../g", "http://a/g" },
        // Section 5.4.2.
        .{ "../../../g", "http://a/g" },
        .{ "../../../../g", "http://a/g" },
        .{ "/./g", "http://a/g" },
        .{ "/../g", "http://a/g" },
        .{ "g.", "http://a/b/c/g." },
        .{ ".g", "http://a/b/c/.g" },
        .{ "g..", "http://a/b/c/g.." },
        .{ "..g", "http://a/b/c/..g" },
        .{ "./../g", "http://a/b/g" },
        .{ "./g/.", "http://a/b/c/g/" },
        .{ "g/./h", "http://a/b/c/g/h" },
        .{ "g/../h", "http://a/b/c/h" },
        .{ "g;x=1/./y", "http://a/b/c/g;x=1/y" },
        .{ "g;x=1/../y", "http://a/b/c/y" },
        .{ "g?y/./x", "http://a/b/c/g?y/./x" },
        .{ "g?y/../x", "http://a/b/c/g?y/../x" },
        .{ "g#s/./x", "http://a/b/c/g#s/./x" },
        .{ "g#s/../x", "http://a/b/c/g#s/../x" },
        .{ "http:g", "http:g" },
    };
    for (cases) |c| try expectResolve("http://a/b/c/d;p?q", c[0], c[1]);
}

test "more references" {
    try expectResolve("http://a", "g", "http://a/g");
    try expectResolve("http://a?q", "", "http://a?q");
    try expectResolve("http://a?q#f", "?", "http://a?");
    try expectResolve("http://a/b#f", "", "http://a/b");
    try expectResolve("http://u:p@a:8/b", "c", "http://u:p@a:8/c");
    try expectResolve("http://u:p@a:8/b", "//c", "http://c");
    try expectResolve("mailto:a@b", "c", "mailto:c");
    try expectResolve("http://a/b", "//c/../d", "http://c/d");
    // A path with no authority that starts with `//` (erratum 4547).
    try expectResolve("a:/b", "..//c", "a:/.//c");
    try expectResolve("a:/b", "/.//c", "a:/.//c");
    try expectResolve("a:/b", "x:/..//c", "x:/.//c");
    try expectResolve("http://h/b", "/.//c", "http://h//c");
}

test "escape and unescape" {
    const cases = [_]struct { Set, []const u8, []const u8 }{
        .{ .all, "a/b c?d&e=\xc3\xa9%+~", "a%2Fb%20c%3Fd%26e%3D%C3%A9%25%2B~" },
        .{ .path, "a/b c?d#e[f]@g:h", "a/b%20c%3Fd%23e%5Bf%5D@g:h" },
        .{ .query, "a/b?c#d e&f", "a/b?c%23d%20e&f" },
        .{ .fragment, "a/b?c#d", "a/b?c%23d" },
        .{ .userinfo, "a:b@c/d", "a%3Ab%40c%2Fd" },
        .{ .form, "a b+c&d=e\x00", "a+b%2Bc%26d%3De%00" },
    };
    for (cases) |c| {
        var out: List = .empty;
        defer out.deinit(testing.allocator);
        try escape(testing.allocator, &out, c[1], c[0]);
        try testing.expectEqualStrings(c[2], out.items);
        var back: List = .empty;
        defer back.deinit(testing.allocator);
        var at: usize = 0;
        try unescape(testing.allocator, &back, out.items, c[0] == .form, &at);
        try testing.expectEqualStrings(c[1], back.items);
    }
    for ([_][]const u8{ "ab%", "ab%4", "ab%4g", "ab% 1", "ab%+1" }) |s| {
        var out: List = .empty;
        defer out.deinit(testing.allocator);
        var at: usize = 0;
        try testing.expectError(error.BadUri, unescape(testing.allocator, &out, s, false, &at));
        try testing.expectEqual(2, at);
    }
}

test "fuzz: parse, format, and parse is a fixed point" {
    // Delimiters are common in the input, so each part comes up.
    const alphabet = "::://///???##@@[]..%%4aFzv1-~!$&'()*+,;= \xc3";
    var prng: std.Random.DefaultPrng = .init(0x3986);
    const r = prng.random();
    var buf: [40]u8 = undefined;
    var good: usize = 0;
    var same: usize = 0;
    var out: List = .empty;
    defer out.deinit(testing.allocator);
    for (0..200_000) |_| {
        const text = buf[0..r.uintAtMost(usize, buf.len)];
        const start: []const u8 = switch (r.uintLessThan(u8, 4)) {
            0 => "a://",
            1 => "//[::1]",
            2 => "a:",
            else => "",
        };
        for (text) |*c| c.* = alphabet[r.uintLessThan(usize, alphabet.len)];
        if (text.len >= start.len) @memcpy(text[0..start.len], start);
        var f: Fault = .{};
        const p = parse(text, &f) catch {
            try testing.expect(f.at <= text.len);
            continue;
        };
        good += 1;
        errdefer std.debug.print("text: {s}\n", .{text});
        out.clearRetainingCapacity();
        try format(testing.allocator, &out, p, &f);
        try testing.expectEqualStrings(text, out.items);
        try testing.expectEqualDeep(p, try parse(out.items, &f));
        // The target of a reference is a URI too, and resolves to itself.
        out.clearRetainingCapacity();
        try resolve(testing.allocator, &out, try parse("s:/b/c", &f), p);
        const one = try testing.allocator.dupe(u8, out.items);
        defer testing.allocator.free(one);
        out.clearRetainingCapacity();
        try resolve(testing.allocator, &out, try parse("s:/b/c", &f), try parse(one, &f));
        try testing.expectEqualStrings(one, out.items);
        // std.Uri needs a scheme, and it takes texts outside the grammar.
        // Where it takes a text of the grammar, the parts are the same.
        const s = std.Uri.parse(text) catch continue;
        if (p.scheme == null) continue;
        same += 1;
        try testing.expectEqualStrings(p.scheme.?, s.scheme);
        try testing.expectEqualStrings(p.path, s.path.percent_encoded);
        try testing.expectEqualDeep(p.query, if (s.query) |q| q.percent_encoded else null);
        try testing.expectEqualDeep(p.fragment, if (s.fragment) |q| q.percent_encoded else null);
        if (p.host) |h| if (h.len > 0) try testing.expectEqualStrings(h, s.host.?.percent_encoded);
    }
    try testing.expect(good > 1000);
    try testing.expect(same > 100);
}

test "fuzz: random parts" {
    const alphabet = "a1:/?#@[]%.-+ ";
    var prng: std.Random.DefaultPrng = .init(0x672);
    const r = prng.random();
    var good: usize = 0;
    var out: List = .empty;
    defer out.deinit(testing.allocator);
    for (0..200_000) |_| {
        var bufs: [8][3]u8 = undefined;
        var p: Parts = .{};
        for (std.enums.values(Part), &bufs) |part, *b| {
            if (r.boolean()) continue;
            const s = b[0..r.uintAtMost(usize, 3)];
            for (s) |*c| c.* = if (r.boolean()) 'a' + r.uintLessThan(u8, 6) else alphabet[r.uintLessThan(usize, alphabet.len)];
            p.set(part, s);
        }
        var f: Fault = .{};
        out.clearRetainingCapacity();
        format(testing.allocator, &out, p, &f) catch continue;
        // An address with no brackets gets them.
        if (p.host) |h| if (std.mem.indexOfScalar(u8, h, ':') != null) continue;
        good += 1;
        try testing.expectEqualDeep(p, try parse(out.items, &f));
    }
    try testing.expect(good > 1000);
}
