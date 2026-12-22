//! The parts of a REST request that `rest-json` and `rest-xml` have in
//! common: the URI template, the query, and the headers.
//!
//! `uri` copies the template of the operation and puts the encoded value of
//! a member at each label. The static query of the template goes first, then
//! the members of the query in the order of the table. `headers` and
//! `decodeMeta` move the members between a value and the headers. A value
//! that can end a header line is an error, so a value cannot add a header.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;
const pq = @import("proto_query.zig");
const sigv4 = @import("sigv4.zig");
const table = @import("table.zig");
const val = @import("val.zig");
const wire = @import("wire.zig");

pub const Uri = struct { path: []const u8, query: []sigv4.Param };

/// The path and the query of a request. `a` must be an arena, as in each
/// function of this file.
pub fn uri(a: Allocator, template: []const u8, s: *const table.Shape, t: *const table.Table, input: val.Val, diag: *pq.Diag) pq.ParamError!Uri {
    var c: pq.Ctx = .{ .a = a, .t = t, .diag = diag };
    const mark = std.mem.indexOfScalar(u8, template, '?') orelse template.len;
    var path: std.ArrayList(u8) = .empty;
    var rest = template[0..mark];
    while (std.mem.indexOfScalar(u8, rest, '{')) |open| {
        const close = std.mem.indexOfScalarPos(u8, rest, open, '}') orelse break;
        try path.appendSlice(a, rest[0..open]);
        const text = rest[open + 1 .. close];
        const greedy = std.mem.endsWith(u8, text, "+");
        try label(&c, &path, s, input, if (greedy) text[0 .. text.len - 1] else text, greedy);
        rest = rest[close + 1 ..];
    }
    try path.appendSlice(a, rest);

    var query: std.ArrayList(sigv4.Param) = .empty;
    if (mark < template.len) {
        var items = std.mem.tokenizeScalar(u8, template[mark + 1 ..], '&');
        while (items.next()) |item| {
            const eq = std.mem.indexOfScalar(u8, item, '=') orelse item.len;
            try query.append(a, .{ .name = item[0..eq], .value = if (eq < item.len) item[eq + 1 ..] else "" });
        }
    }
    for (s.members) |m| {
        if (m.loc != .querystring) continue;
        const v = val.get(input, m.name) orelse continue;
        const at = try c.enter(m.name);
        try param(&c, &query, t.shape(m.shape), m.in, v);
        c.leave(at);
    }
    return .{ .path = path.items, .query = query.items };
}

fn label(c: *pq.Ctx, path: *std.ArrayList(u8), s: *const table.Shape, input: val.Val, name: []const u8, greedy: bool) pq.ParamError!void {
    for (s.members) |m| {
        if (m.loc != .uri or !std.mem.eql(u8, m.in, name)) continue;
        const v = val.get(input, m.name) orelse return c.failAt(m.name, "missing member");
        const at = try c.enter(m.name);
        c.any_bytes = true;
        const text = try c.scalar(c.t.shape(m.shape), v, .iso);
        c.any_bytes = false;
        if (text.len == 0) return c.fail("missing member");
        // A client or a server can remove such a segment, and the request
        // then goes to another path. The key of an object can have one.
        if (!(greedy and std.mem.eql(u8, c.t.service.signname, "s3"))) {
            var segments = std.mem.splitScalar(u8, text, '/');
            while (segments.next()) |x| {
                if (std.mem.eql(u8, x, ".") or std.mem.eql(u8, x, "..")) return c.fail("bad path segment");
            }
        }
        c.leave(at);
        return sigv4.appendEncoded(path, c.a, text, greedy);
    }
    return c.failAt(name, "missing member");
}

fn param(c: *pq.Ctx, query: *std.ArrayList(sigv4.Param), s: *const table.Shape, name: []const u8, v: val.Val) pq.ParamError!void {
    switch (s.kind) {
        .list => for (try c.items(v), 1..) |item, n| {
            const at = try c.enterItem(n);
            try query.append(c.a, .{ .name = name, .value = try c.scalar(c.t.shape(s.item), item, .iso) });
            c.leave(at);
        },
        .map => for (try c.pairs(v)) |p| {
            const at = try c.enter(p.key);
            // The value of a map in the query can be a list, never a map.
            const shape = c.t.shape(s.value);
            if (shape.kind == .map) return c.fail("wrong kind");
            try param(c, query, shape, p.key, p.val);
            c.leave(at);
        },
        else => try query.append(c.a, .{ .name = name, .value = try c.scalar(s, v, .iso) }),
    }
}

/// Appends the headers of a request to `out`.
pub fn headers(a: Allocator, s: *const table.Shape, t: *const table.Table, input: val.Val, out: *std.ArrayList(sigv4.Header), diag: *pq.Diag) pq.ParamError!void {
    var c: pq.Ctx = .{ .a = a, .t = t, .diag = diag };
    for (s.members) |m| {
        if (m.loc != .header and m.loc != .headers) continue;
        const v = val.get(input, m.name) orelse continue;
        const at = try c.enter(m.name);
        const shape = t.shape(m.shape);
        if (m.loc == .headers) {
            if (shape.kind != .map) return c.fail("wrong kind");
            for (try c.pairs(v)) |p| {
                const inner = try c.enter(p.key);
                const name = try std.mem.concat(a, u8, &.{ m.in, p.key });
                if (!isToken(name)) return c.fail("bad header name");
                try out.append(a, .{ .name = name, .value = try headerValue(&c, t.shape(shape.value), p.val) });
                c.leave(inner);
            }
        } else if (shape.kind == .list) {
            var text: std.ArrayList(u8) = .empty;
            const items = try c.items(v);
            for (items, 1..) |item, n| {
                const inner = try c.enterItem(n);
                if (n > 1) try text.append(a, ',');
                const item_shape = t.shape(shape.item);
                try appendItem(a, &text, item_shape, try headerValue(&c, item_shape, item));
                c.leave(inner);
            }
            if (items.len > 0) try out.append(a, .{ .name = m.in, .value = text.items });
        } else {
            try out.append(a, .{ .name = m.in, .value = try headerValue(&c, shape, v) });
        }
        c.leave(at);
    }
}

fn headerValue(c: *pq.Ctx, s: *const table.Shape, v: val.Val) pq.ParamError![]const u8 {
    const text = try c.scalar(s, v, .http);
    // RFC 9110, section 5.5: a tab, and no other control character.
    for (text) |ch| if ((ch < ' ' and ch != '\t') or ch == 0x7f) return c.fail("bad header value");
    return text;
}

/// A string with a comma or a quote is a quoted string of RFC 9110, section
/// 5.6.4, so that it stays one item.
fn appendItem(a: Allocator, out: *std.ArrayList(u8), s: *const table.Shape, text: []const u8) error{OutOfMemory}!void {
    if (s.kind != .string or std.mem.indexOfAny(u8, text, ",\"") == null) return out.appendSlice(a, text);
    try out.append(a, '"');
    for (text) |ch| {
        if (ch == '"' or ch == '\\') try out.append(a, '\\');
        try out.append(a, ch);
    }
    try out.append(a, '"');
}

/// The characters of a header name: RFC 9110, section 5.6.2.
fn isToken(name: []const u8) bool {
    for (name) |ch| {
        if (!std.ascii.isAlphanumeric(ch) and std.mem.indexOfScalar(u8, "!#$%&'*+-.^_`|~", ch) == null) return false;
    }
    return name.len > 0;
}

/// Appends the members that the status and the headers of an answer have.
pub fn decodeMeta(a: Allocator, s: *const table.Shape, t: *const table.Table, ans: wire.Answer, out: *std.ArrayList(val.Pair)) pq.ReadError!void {
    for (s.members) |m| {
        const shape = t.shape(m.shape);
        const v: val.Val = switch (m.loc) {
            .statusCode => .{ .str = try std.fmt.allocPrint(a, "{d}", .{ans.status}) },
            .header => if (wire.header(ans, m.out)) |text| try metaValue(a, t, shape, text) else continue,
            .headers => v: {
                if (shape.kind != .map) return error.Response;
                var pairs: std.ArrayList(val.Pair) = .empty;
                for (ans.headers) |h| {
                    if (!std.ascii.startsWithIgnoreCase(h.name, m.out)) continue;
                    const key = try std.ascii.allocLowerString(a, h.name[m.out.len..]);
                    try pairs.append(a, .{ .key = key, .val = try pq.scalarOf(a, t.shape(shape.value), h.value) });
                }
                if (pairs.items.len == 0) continue;
                if (try pq.repeatedKey(a, pairs.items) != null) return error.Response;
                break :v .{ .map = pairs.items };
            },
            .body, .querystring, .uri => continue,
        };
        try out.append(a, .{ .key = m.name, .val = v });
    }
}

fn metaValue(a: Allocator, t: *const table.Table, s: *const table.Shape, text: []const u8) pq.ReadError!val.Val {
    if (s.kind != .list) return pq.scalarOf(a, s, text);
    const item = t.shape(s.item);
    var out: std.ArrayList(val.Val) = .empty;
    var i: usize = 0;
    while (i <= text.len) {
        var one: std.ArrayList(u8) = .empty;
        while (i < text.len and (text[i] == ' ' or text[i] == '\t')) i += 1;
        if (i < text.len and text[i] == '"') {
            i += 1;
            while (i < text.len and text[i] != '"') : (i += 1) {
                if (text[i] == '\\' and i + 1 < text.len) i += 1;
                try one.append(a, text[i]);
            }
            if (i == text.len) return error.Response;
            i = std.mem.indexOfScalarPos(u8, text, i, ',') orelse text.len;
        } else {
            const end = std.mem.indexOfScalarPos(u8, text, i, ',') orelse text.len;
            try one.appendSlice(a, std.mem.trimEnd(u8, text[i..end], " \t"));
            i = end;
        }
        i += 1;
        try out.append(a, try pq.scalarOf(a, item, one.items));
    }
    return .{ .list = out.items };
}

/// Puts the pairs of an answer in the order of the members of the table.
pub fn sort(s: *const table.Shape, pairs: []val.Pair) void {
    std.mem.sort(val.Pair, pairs, s, struct {
        fn at(shape: *const table.Shape, name: []const u8) usize {
            for (shape.members, 0..) |m, i| if (std.mem.eql(u8, m.name, name)) return i;
            return shape.members.len;
        }
        fn less(shape: *const table.Shape, x: val.Pair, y: val.Pair) bool {
            return at(shape, x.key) < at(shape, y.key);
        }
    }.less);
}

/// The member with the payload of a structure, or null.
pub fn payload(s: *const table.Shape) ?*const table.Member {
    if (s.payload.len == 0) return null;
    for (s.members) |*m| if (std.mem.eql(u8, m.name, s.payload)) return m;
    return null;
}

const testing = std.testing;
const of = val.of;

const meta_table = "ztcl-cloud-table 1\nprovider aws\n" ++
    "service svc protocol=rest-json version=1 prefix=svc sign=v4 signname=svc target=- json=- xmlns=-\n" ++
    \\op X GET /a/{Id}/{Path+}?v%3D1&flag in=S out=S wrap=-
    \\shape Blob blob
    \\shape Bool boolean
    \\shape Lists map String StrList
    \\shape Meta map String String
    \\shape S structure
    \\m Id String loc=uri
    \\m Path String loc=uri
    \\m When Time in=when out=when loc=querystring
    \\m On Bool in=on out=on loc=querystring
    \\m More Lists loc=querystring
    \\m Date Time loc=header
    \\m Names StrList in=X-Names out=X-Names loc=header
    \\m Raw Blob in=X-Raw out=X-Raw loc=header
    \\m Meta Meta in=X-Meta- out=X-Meta- loc=headers
    \\shape StrList list String
    \\shape String string
    \\shape Time timestamp
    \\
;

test "the labels and the query" {
    var f = try pq.Fixture.init(testing.allocator, meta_table);
    defer f.deinit();
    const a = f.arena.allocator();
    const op = f.t.op("X").?;
    const s = f.t.shape(op.in.?);
    const u = try uri(a, op.uri, s, &f.t, of(.{
        .Id = "a/b c?d#e%f&\u{e9}",
        .Path = "x y/\u{2603}//z+=",
        .When = "0",
        .On = "ON",
        .More = .{ .@"k &" = .{ "1", "a b" }, .j = .{"%"} },
    }), &f.diag);
    try testing.expectEqualStrings("/a/a%2Fb%20c%3Fd%23e%25f%26%C3%A9/x%20y/%E2%98%83//z%2B%3D", u.path);
    const want = [_]sigv4.Param{
        .{ .name = "v", .value = "1" },                       .{ .name = "flag", .value = "" },
        .{ .name = "when", .value = "1970-01-01T00:00:00Z" }, .{ .name = "on", .value = "true" },
        .{ .name = "k &", .value = "1" },                     .{ .name = "k &", .value = "a b" },
        .{ .name = "j", .value = "%" },
    };
    try testing.expectEqualDeep(@as([]const sigv4.Param, &want), u.query);
    try f.expectBad(uri(a, op.uri, s, &f.t, of(.{ .Id = "1" }), &f.diag), "missing member", "Path");
    try f.expectBad(uri(a, op.uri, s, &f.t, of(.{ .Id = "", .Path = "p" }), &f.diag), "missing member", "Id");
    for ([_][]const u8{ ".", ".." }) |dots| {
        const id: val.Val = .{ .map = &.{ .{ .key = "Id", .val = .{ .str = dots } }, .{ .key = "Path", .val = .{ .str = "p" } } } };
        try f.expectBad(uri(a, op.uri, s, &f.t, id, &f.diag), "bad path segment", "Id");
    }
    for ([_][]const u8{ "..", "../a", "a/../b", "a/.", "a/b/.." }) |dots| {
        const path: val.Val = .{ .map = &.{ .{ .key = "Id", .val = .{ .str = "i" } }, .{ .key = "Path", .val = .{ .str = dots } } } };
        try f.expectBad(uri(a, op.uri, s, &f.t, path, &f.diag), "bad path segment", "Path");
    }
    _ = try uri(a, op.uri, s, &f.t, of(.{ .Id = "...", .Path = "..a/.b/c.." }), &f.diag);
    try f.expectBad(uri(a, "/{Nope}", s, &f.t, of(.{}), &f.diag), "missing member", "Nope");
}

test "the headers of a request and of an answer" {
    var f = try pq.Fixture.init(testing.allocator, meta_table);
    defer f.deinit();
    const a = f.arena.allocator();
    const s = f.t.shape(f.t.op("X").?.in.?);
    var out: std.ArrayList(sigv4.Header) = .empty;
    const input = of(.{
        .Date = "2026-12-03T12:00:00Z",
        .Names = .{ "a b", "c,d", "e\"\\", "\u{e9}" },
        .Raw = "\x00\n",
        .Meta = .{ .one = "1" },
    });
    try headers(a, s, &f.t, input, &out, &f.diag);
    const want = [_]sigv4.Header{
        .{ .name = "Date", .value = "Thu, 03 Dec 2026 12:00:00 GMT" },
        .{ .name = "X-Names", .value = "a b,\"c,d\",\"e\\\"\\\\\",\u{e9}" },
        .{ .name = "X-Raw", .value = "AAo=" },
        .{ .name = "X-Meta-one", .value = "1" },
    };
    try testing.expectEqualDeep(@as([]const sigv4.Header, &want), out.items);

    var pairs: std.ArrayList(val.Pair) = .empty;
    try decodeMeta(a, s, &f.t, .{ .status = 200, .headers = out.items, .body = "" }, &pairs);
    try testing.expect(val.eql(of(.{
        .Date = "Thu, 03 Dec 2026 12:00:00 GMT",
        .Names = .{ "a b", "c,d", "e\"\\", "\u{e9}" },
        .Raw = "\x00\n",
        .Meta = .{ .one = "1" },
    }), .{ .map = pairs.items }));
    for ([_][]const u8{ "X-Raw", "X-Names", "Date" }, [_][]const u8{ "?", "\"a", "[exit]" }) |name, text| {
        const ans: wire.Answer = .{ .status = 200, .headers = &.{.{ .name = name, .value = text }}, .body = "" };
        try testing.expectError(error.Response, decodeMeta(a, s, &f.t, ans, &pairs));
    }

    const twice: wire.Answer = .{ .status = 200, .headers = &.{
        .{ .name = "X-Meta-a", .value = "1" }, .{ .name = "x-meta-A", .value = "2" },
    }, .body = "" };
    try testing.expectError(error.Response, decodeMeta(a, s, &f.t, twice, &pairs));

    const bad = "bad header value";
    try f.expectBad(headers(a, s, &f.t, of(.{ .Names = .{ "a", "b\r\nX: 1" } }), &out, &f.diag), bad, "Names.2");
    try f.expectBad(headers(a, s, &f.t, of(.{ .Meta = .{ .k = "\n" } }), &out, &f.diag), bad, "Meta.k");
    try f.expectBad(headers(a, s, &f.t, of(.{ .Meta = .{ .k = "x\x01" } }), &out, &f.diag), bad, "Meta.k");
    try f.expectBad(headers(a, s, &f.t, of(.{ .Meta = .{ .k = "x\x7f" } }), &out, &f.diag), bad, "Meta.k");
    try f.expectBad(headers(a, s, &f.t, of(.{ .Meta = .{ .k = "\xff" } }), &out, &f.diag), "not UTF-8", "Meta.k");
    try headers(a, s, &f.t, of(.{ .Meta = .{ .k = "a\tb" } }), &out, &f.diag);
    for ([_][]const u8{ "a:b", "a b", "a\r\nb", "\u{e9}" }) |key| {
        const v: val.Val = .{ .map = &.{.{ .key = "Meta", .val = .{ .map = &.{.{ .key = key, .val = .{ .str = "1" } }} } }} };
        try testing.expectError(error.Param, headers(a, s, &f.t, v, &out, &f.diag));
        try testing.expectEqualStrings("bad header name", f.diag.what);
    }
}
