//! The protocol `rest-xml`, and the address of a S3 request.
//!
//! `rest.zig` makes the path, the query, and the headers. The body is the
//! raw payload, or the XML of a structure: one element for each member, in
//! the order of the table. An answer goes through the XML reader of
//! `proto_query.zig` with the names of `rest-xml`. `s3Address` moves a
//! bucket that is a DNS name from the path to the host.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;
const pq = @import("proto_query.zig");
const rest = @import("rest.zig");
const sigv4 = @import("sigv4.zig");
const table = @import("table.zig");
const val = @import("val.zig");
const wire = @import("wire.zig");
const xml = @import("xml.zig");

/// Appends the XML form of a text. A parser changes a carriage return to a
/// line feed, so the line ends are references. See "XML-related object key
/// constraints" at
/// https://docs.aws.amazon.com/AmazonS3/latest/userguide/object-keys.html
pub fn appendText(a: Allocator, out: *std.ArrayList(u8), text: []const u8) error{OutOfMemory}!void {
    for (text) |ch| switch (ch) {
        '&' => try out.appendSlice(a, "&amp;"),
        '<' => try out.appendSlice(a, "&lt;"),
        '>' => try out.appendSlice(a, "&gt;"),
        '"' => try out.appendSlice(a, "&quot;"),
        '\r' => try out.appendSlice(a, "&#13;"),
        '\n' => try out.appendSlice(a, "&#10;"),
        else => try out.append(a, ch),
    };
}

const Writer = struct {
    c: pq.Ctx,
    out: std.ArrayList(u8) = .empty,

    fn put(w: *Writer, text: []const u8) error{OutOfMemory}!void {
        try w.out.appendSlice(w.c.a, text);
    }

    fn attribute(w: *Writer, name: []const u8, text: []const u8) error{OutOfMemory}!void {
        try w.put(" ");
        try w.put(name);
        try w.put("=\"");
        try appendText(w.c.a, &w.out, text);
        try w.put("\"");
    }

    fn close(w: *Writer, name: []const u8) error{OutOfMemory}!void {
        try w.put("</");
        try w.put(name);
        try w.put(">");
    }

    /// The element `name` of a structure. The root element has the
    /// namespace `xmlns`.
    fn structure(w: *Writer, name: []const u8, s: *const table.Shape, v: val.Val, xmlns: []const u8) pq.ParamError!void {
        const c = &w.c;
        try c.check(s, v);
        try w.put("<");
        try w.put(name);
        if (xmlns.len > 0) try w.attribute("xmlns", xmlns);
        for (s.members) |m| {
            if (!m.attr or m.loc != .body) continue;
            const child = val.get(v, m.name) orelse continue;
            const at = try c.enter(m.name);
            if (std.mem.startsWith(u8, m.in, "xsi:"))
                try w.attribute("xmlns:xsi", "http://www.w3.org/2001/XMLSchema-instance");
            try w.attribute(m.in, try c.scalar(c.t.shape(m.shape), child, .iso));
            c.leave(at);
        }
        try w.put(">");
        for (s.members) |m| {
            if (m.attr or m.loc != .body) continue;
            const child = val.get(v, m.name) orelse continue;
            const at = try c.enter(m.name);
            try w.element(m.in, c.t.shape(m.shape), child, m.flat);
            c.leave(at);
        }
        try w.close(name);
    }

    fn element(w: *Writer, name: []const u8, s: *const table.Shape, v: val.Val, member_flat: bool) pq.ParamError!void {
        const c = &w.c;
        const flat = member_flat or s.flat;
        switch (s.kind) {
            .structure => return w.structure(name, s, v, ""),
            .list => {
                if (!flat) try w.open(name);
                for (try c.items(v), 1..) |item, n| {
                    const at = try c.enterItem(n);
                    const item_name = if (flat) name else pq.orElse(s.item_name, "member");
                    try w.element(item_name, c.t.shape(s.item), item, false);
                    c.leave(at);
                }
                if (!flat) try w.close(name);
            },
            .map => {
                if (!flat) try w.open(name);
                const entry = if (flat) name else "entry";
                for (try c.pairs(v)) |p| {
                    const at = try c.enter(p.key);
                    try w.open(entry);
                    try w.element(pq.orElse(s.key_name, "key"), c.t.shape(s.key), .{ .str = p.key }, false);
                    try w.element(pq.orElse(s.value_name, "value"), c.t.shape(s.value), p.val, false);
                    try w.close(entry);
                    c.leave(at);
                }
                if (!flat) try w.close(name);
            },
            else => {
                const text = try c.scalar(s, v, .iso);
                // XML 1.0 has no form for these characters.
                for (text) |ch| if (ch < ' ' and std.mem.indexOfScalar(u8, "\t\r\n", ch) == null) return c.fail("not an XML text");
                try w.open(name);
                try appendText(c.a, &w.out, text);
                try w.close(name);
            },
        }
    }

    fn open(w: *Writer, name: []const u8) error{OutOfMemory}!void {
        try w.put("<");
        try w.put(name);
        try w.put(">");
    }
};

/// The request of a call. `a` must be an arena, as in each function of this
/// file.
pub fn encode(a: Allocator, t: *const table.Table, op: *const table.Op, input: val.Val, diag: *pq.Diag) pq.ParamError!wire.Wire {
    const s = pq.structOf(t, op.in);
    var w: Writer = .{ .c = .{ .a = a, .t = t, .diag = diag } };
    try w.c.check(s, input);
    const u = try rest.uri(a, op.uri, s, t, input, diag);
    var heads: std.ArrayList(sigv4.Header) = .empty;
    try rest.headers(a, s, t, input, &heads, diag);

    var is_xml = false;
    if (rest.payload(s)) |m| {
        if (val.get(input, m.name)) |v| {
            const at = try w.c.enter(m.name);
            const shape = t.shape(m.shape);
            if (shape.kind == .blob or shape.kind == .string) {
                try w.put(if (v == .str) v.str else return w.c.fail("wrong kind"));
            } else {
                if (shape.kind != .structure) return w.c.fail("wrong kind");
                is_xml = true;
                try w.structure(m.in, shape, v, t.service.xmlns);
            }
            w.c.leave(at);
        }
    } else if (op.root.len > 0) {
        is_xml = true;
        try w.structure(op.root, s, input, t.service.xmlns);
    }
    if (is_xml) {
        if (wire.find(heads.items, "content-type") == null)
            try heads.append(a, .{ .name = "content-type", .value = "application/xml" });
        if (std.mem.eql(u8, t.service.signname, "s3") and wire.find(heads.items, "content-md5") == null) {
            var hash: [std.crypto.hash.Md5.digest_length]u8 = undefined;
            std.crypto.hash.Md5.hash(w.out.items, &hash, .{});
            try heads.append(a, .{ .name = "content-md5", .value = try pq.base64(a, &hash) });
        }
    }
    return .{ .method = op.method, .path = u.path, .query = u.query, .headers = heads.items, .body = w.out.items };
}

/// A bucket that can be a part of the host name.
fn isDnsName(bucket: []const u8) bool {
    if (bucket.len < 3 or bucket.len > 63) return false;
    for (bucket) |ch| switch (ch) {
        'a'...'z', '0'...'9', '-' => {},
        else => return false,
    };
    return bucket[0] != '-' and bucket[bucket.len - 1] != '-';
}

/// The host of a S3 request. A bucket that is a DNS name goes in the host,
/// and the first segment of the path goes away. Other buckets stay in the
/// path. `error.BadRegion` is a region that is no part of a host name.
pub fn s3Address(a: Allocator, region: []const u8, w: *wire.Wire, bucket: []const u8) error{ OutOfMemory, BadRegion }![]const u8 {
    if (!sigv4.validRegion(region)) return error.BadRegion;
    if (!isDnsName(bucket)) return std.fmt.allocPrint(a, "s3.{s}.amazonaws.com", .{region});
    if (std.mem.startsWith(u8, w.path, "/") and std.mem.startsWith(u8, w.path[1..], bucket)) {
        const tail = w.path[1 + bucket.len ..];
        if (tail.len == 0) w.path = "/" else if (tail[0] == '/') w.path = tail;
    }
    return std.fmt.allocPrint(a, "{s}.s3.{s}.amazonaws.com", .{ bucket, region });
}

/// The value of a 2xx answer. The result can point into the answer. S3 can
/// put an error in an answer with the status 200: that is `error.Response`,
/// and `decodeError` reads it.
pub fn decode(a: Allocator, t: *const table.Table, op: *const table.Op, ans: wire.Answer) pq.ReadError!val.Val {
    const s = pq.structOf(t, op.out);
    var out: std.ArrayList(val.Pair) = .empty;
    try rest.decodeMeta(a, s, t, ans, &out);
    const payload = rest.payload(s);
    const raw = if (payload) |m| switch (t.shape(m.shape).kind) {
        .blob, .string => true,
        else => false,
    } else false;
    if (raw) {
        try out.append(a, .{ .key = payload.?.name, .val = .{ .str = ans.body } });
    } else if (ans.body.len > 0) {
        const root = try pq.parseXml(a, ans.body);
        if (std.mem.eql(u8, root.name, "Error")) return error.Response;
        if (payload) |m| {
            try out.append(a, .{ .key = m.name, .val = try pq.valueOf(a, t, t.shape(m.shape), root, .rest) });
        } else if (rootMember(s, root)) |m| {
            try out.append(a, .{ .key = m.name, .val = try pq.valueOf(a, t, t.shape(m.shape), root, .rest) });
        } else {
            try pq.members(a, t, s, root, .rest, &out);
        }
    }
    rest.sort(s, out.items);
    return .{ .map = out.items };
}

/// The member that is the root element itself. The answer of
/// GetBucketLocation has the region as the text of its root. See the sample
/// response at
/// https://docs.aws.amazon.com/AmazonS3/latest/API/API_GetBucketLocation.html
fn rootMember(s: *const table.Shape, root: xml.Node) ?*const table.Member {
    if (root.children.len > 0 or root.text.len == 0) return null;
    for (s.members) |*m| if (m.loc == .body and std.mem.eql(u8, m.out, root.name)) return m;
    return null;
}

/// The error of an answer with a status of 300 and up.
pub fn decodeError(a: Allocator, ans: wire.Answer) error{OutOfMemory}!pq.ApiError {
    const header_id = wire.header(ans, "x-amz-request-id") orelse "";
    if (pq.parseXml(a, ans.body)) |root| {
        const failure = if (std.mem.eql(u8, root.name, "Error"))
            root
        else if (std.mem.eql(u8, root.name, "ErrorResponse")) xml.child(root, "Error") else null;
        if (failure) |f| if (xml.childText(f, "Code")) |code| return .{
            .code = code,
            .message = xml.childText(f, "Message") orelse "",
            .request_id = xml.childText(f, "RequestId") orelse xml.childText(root, "RequestId") orelse header_id,
        };
    } else |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Response => {},
    }
    const code = switch (ans.status) {
        301 => "PermanentRedirect",
        403 => "Forbidden",
        404 => "NotFound",
        else => try pq.httpCode(a, ans.status),
    };
    return .{ .code = code, .message = "", .request_id = header_id };
}

const testing = std.testing;
const of = val.of;
const Fixture = pq.Fixture;
const s3_table = @embedFile("testdata/svc-s3.tbl");
const xml_type: sigv4.Header = .{ .name = "content-type", .value = "application/xml" };

fn call(f: *Fixture, op: []const u8, input: val.Val) pq.ParamError!wire.Wire {
    return encode(f.arena.allocator(), &f.t, f.t.op(op).?, input, &f.diag);
}

fn read(f: *Fixture, op: []const u8, ans: wire.Answer) pq.ReadError!val.Val {
    return decode(f.arena.allocator(), &f.t, f.t.op(op).?, ans);
}

fn answer(body: []const u8) wire.Answer {
    return .{ .status = 200, .headers = &.{}, .body = body };
}

const put_input = of(.{
    .Bucket = "b1",
    .Key = "runs/a b.tar",
    .Body = "hello",
    .ContentType = "application/x-tar",
    .Metadata = .{ .run = "r1" },
});

test "the request of PutObject, and its address" {
    var f = try Fixture.init(testing.allocator, s3_table);
    defer f.deinit();
    const a = f.arena.allocator();
    var w = try call(&f, "PutObject", put_input);
    try testing.expectEqualDeep(wire.Wire{
        .method = "PUT",
        .path = "/b1/runs/a%20b.tar",
        .query = &.{.{ .name = "x-id", .value = "PutObject" }},
        .headers = &.{
            .{ .name = "Content-Type", .value = "application/x-tar" },
            .{ .name = "x-amz-meta-run", .value = "r1" },
        },
        .body = "hello",
    }, w);
    try testing.expectEqualStrings("b1x.s3.us-east-1.amazonaws.com", try s3Address(a, "us-east-1", &w, "b1x"));
    try testing.expectEqualStrings("/b1/runs/a%20b.tar", w.path);
    try f.expectBad(call(&f, "PutObject", of(.{ .Bucket = "b1" })), "missing member", "Key");
}

test "the address of a bucket" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_][4][]const u8{
        .{ "b-1", "/b-1/runs/a%20b.tar", "b-1.s3.us-east-1.amazonaws.com", "/runs/a%20b.tar" },
        .{ "b-1", "/b-1", "b-1.s3.us-east-1.amazonaws.com", "/" },
        .{ "b-1", "/b-1/", "b-1.s3.us-east-1.amazonaws.com", "/" },
        .{ "b-1", "/b-1//k", "b-1.s3.us-east-1.amazonaws.com", "//k" },
        .{ "My.Bucket", "/My.Bucket/k", "s3.us-east-1.amazonaws.com", "/My.Bucket/k" },
        .{ "a.b", "/a.b/k", "s3.us-east-1.amazonaws.com", "/a.b/k" },
        .{ "b1", "/b1/k", "s3.us-east-1.amazonaws.com", "/b1/k" },
        .{ "-ab", "/-ab/k", "s3.us-east-1.amazonaws.com", "/-ab/k" },
        .{ "ab-", "/ab-/k", "s3.us-east-1.amazonaws.com", "/ab-/k" },
        .{ "", "/k", "s3.us-east-1.amazonaws.com", "/k" },
        .{ &@as([63]u8, @splat('a')), "/x", @as([63]u8, @splat('a')) ++ ".s3.us-east-1.amazonaws.com", "/x" },
        .{ &@as([64]u8, @splat('a')), "/x", "s3.us-east-1.amazonaws.com", "/x" },
    };
    for (cases) |c| {
        var w: wire.Wire = .{ .method = "GET", .path = c[1], .query = &.{}, .headers = &.{}, .body = "" };
        try testing.expectEqualStrings(c[2], try s3Address(a, "us-east-1", &w, c[0]));
        try testing.expectEqualStrings(c[3], w.path);
    }
}

test "a region cannot change the host" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    for ([_][]const u8{ "@evil.example#", "x\r\nX-Evil: 1", "evil.example/", "" }) |region| {
        for ([_][]const u8{ "bkt", "My.Bucket" }) |bucket| {
            var w: wire.Wire = .{ .method = "GET", .path = "/bkt/k", .query = &.{}, .headers = &.{}, .body = "" };
            try testing.expectError(error.BadRegion, s3Address(arena.allocator(), region, &w, bucket));
            try testing.expectEqualStrings("/bkt/k", w.path);
        }
    }
}

test "the path that goes on the wire is the path that is signed" {
    var f = try Fixture.init(testing.allocator, s3_table);
    defer f.deinit();
    const a = f.arena.allocator();
    var key: [255]u8 = undefined;
    for (&key, 1..) |*k, i| k.* = @intCast(i);
    var w = try call(&f, "PutObject", .{ .map = &.{
        .{ .key = "Bucket", .val = .{ .str = "bkt" } }, .{ .key = "Key", .val = .{ .str = &key } },
    } });
    const host = try s3Address(a, "us-east-1", &w, "bkt");
    const text = try sigv4.canonicalRequest(a, .{
        .method = w.method,
        .path = w.path,
        .query = w.query,
        .headers = &.{.{ .name = "host", .value = host }},
        .payload_hash = "UNSIGNED-PAYLOAD",
        .s3 = true,
    }, &.{});
    var lines = std.mem.splitScalar(u8, text, '\n');
    try testing.expectEqualStrings("PUT", lines.next().?);
    try testing.expectEqualStrings(w.path, lines.next().?);
    try testing.expectEqualStrings("x-id=PutObject", lines.next().?);
    for (w.path) |ch| try testing.expect(ch > ' ' and ch < 0x7f and ch != '?' and ch != '#');
}

test "dots in a bucket and in a key, and bytes that have no form" {
    var f = try Fixture.init(testing.allocator, s3_table);
    defer f.deinit();
    try f.expectBad(call(&f, "PutObject", of(.{ .Bucket = "..", .Key = "k" })), "bad path segment", "Bucket");
    try testing.expectEqualStrings("/my.bkt/../other/k", (try call(&f, "PutObject", of(.{ .Bucket = "my.bkt", .Key = "../other/k" }))).path);
    const meta = of(.{ .Bucket = "b1", .Key = "k", .Metadata = .{ .a = "x\x01\x7f" } });
    try f.expectBad(call(&f, "PutObject", meta), "bad header value", "Metadata.a");
    for ([_][]const u8{ "a\x01", "a\x00", "\xff" }, [_][]const u8{ "not an XML text", "not an XML text", "not UTF-8" }) |text, what| {
        const tag: val.Val = .{ .map = &.{.{ .key = "Key", .val = .{ .str = text } }} };
        const tagging: val.Val = .{ .map = &.{.{ .key = "TagSet", .val = .{ .list = &.{tag} } }} };
        const input: val.Val = .{ .map = &.{ .{ .key = "Bucket", .val = .{ .str = "b1" } }, .{ .key = "Tagging", .val = tagging } } };
        try f.expectBad(call(&f, "PutBucketTagging", input), what, "Tagging.TagSet.1.Key");
    }
    const list = "<R><Contents><Size>[exec rm]</Size></Contents></R>";
    try testing.expectError(error.Response, read(&f, "ListObjectsV2", answer(list)));
    const length: wire.Answer = .{ .status = 200, .headers = &.{.{ .name = "Content-Length", .value = "[exit]" }}, .body = "" };
    try testing.expectError(error.Response, read(&f, "GetObject", length));
}

fn md5(a: Allocator, body: []const u8) !sigv4.Header {
    var hash: [16]u8 = undefined;
    std.crypto.hash.Md5.hash(body, &hash, .{});
    return .{ .name = "content-md5", .value = try pq.base64(a, &hash) };
}

test "the request of PutBucketTagging" {
    var f = try Fixture.init(testing.allocator, s3_table);
    defer f.deinit();
    const a = f.arena.allocator();
    const op = "PutBucketTagging";
    const open = "<Tagging xmlns=\"http://s3.amazonaws.com/doc/2006-03-01/\"><TagSet>";
    const close = "</TagSet></Tagging>";
    const w = try call(&f, op, of(.{ .Bucket = "b1", .Tagging = .{ .TagSet = .{.{ .Key = "k", .Value = "a<b" }} } }));
    const body = open ++ "<Tag><Key>k</Key><Value>a&lt;b</Value></Tag>" ++ close;
    try testing.expectEqualStrings(body, w.body);
    try testing.expectEqualDeep(wire.Wire{
        .method = "PUT",
        .path = "/b1",
        .query = &.{.{ .name = "tagging", .value = "" }},
        .headers = &.{ xml_type, try md5(a, body) },
        .body = body,
    }, w);
    // The two tags of the sample request of
    // https://docs.aws.amazon.com/AmazonS3/latest/API/API_PutObjectTagging.html
    const two = try call(&f, op, of(.{ .Bucket = "b1", .Tagging = .{ .TagSet = .{
        .{ .Key = "tag1", .Value = "val1" }, .{ .Key = "tag2", .Value = "val2" },
    } } }));
    try testing.expectEqualStrings(open ++ "<Tag><Key>tag1</Key><Value>val1</Value></Tag>" ++
        "<Tag><Key>tag2</Key><Value>val2</Value></Tag>" ++ close, two.body);

    try f.expectBad(call(&f, op, of(.{ .Bucket = "b1", .Tagging = .{} })), "missing member", "Tagging.TagSet");
    try f.expectBad(call(&f, op, of(.{ .Bucket = "b1", .Tagging = "x" })), "wrong kind", "Tagging");
}

test "the bytes that an XML text must escape" {
    var f = try Fixture.init(testing.allocator, s3_table);
    defer f.deinit();
    const a = f.arena.allocator();
    const text = " a&b<c>\"d\" 'e'%f\r\n\t]]>\u{e9}\u{2603} &amp; ";
    const w = try call(&f, "PutBucketTagging", of(.{
        .Bucket = "b1",
        .Tagging = .{ .TagSet = .{.{ .Key = text, .Value = "" }} },
    }));
    const root = try xml.parse(a, w.body, .{});
    const tag = xml.child(xml.child(root, "TagSet").?, "Tag").?;
    try testing.expectEqualStrings(text, xml.childText(tag, "Key").?);
    try testing.expectEqualStrings("", xml.childText(tag, "Value").?);
    try testing.expect(std.mem.indexOf(u8, w.body, "'e'%f&#13;&#10;\t]]&gt;") != null);
    const key = try call(&f, "PutObject", of(.{ .Bucket = "b1", .Key = "a&b/\"c\" %/\u{e9}+=" }));
    try testing.expectEqualStrings("/b1/a%26b/%22c%22%20%25/%C3%A9%2B%3D", key.path);
}

test "the XML of lists, maps, an attribute, and a root" {
    var f = try Fixture.init(testing.allocator, "ztcl-cloud-table 1\nprovider aws\n" ++
        "service s protocol=rest-xml version=1 prefix=s sign=v4 signname=s target=- json=- xmlns=-\n" ++
        \\op X POST /x in=S out=S wrap=- root=Doc
        \\shape Blob blob
        \\shape Bool boolean
        \\shape Date timestamp
        \\shape Grantee structure
        \\m Type String in=xsi:type out=xsi:type attr
        \\m Id String in=ID out=ID
        \\shape List list String
        \\shape Map map String String
        \\shape Named map String String k=K v=V
        \\shape S structure
        \\m H String loc=header
        \\m L List
        \\m F List in=f out=f flat
        \\m M Map
        \\m N Named in=n out=n flat
        \\m G Grantee
        \\m B Blob
        \\m O Bool
        \\m D Date
        \\shape String string
        \\
    );
    defer f.deinit();
    const input = of(.{
        .H = "h",
        .L = .{ "a", "b" },
        .F = .{ "c", "d" },
        .M = .{ .k = "v" },
        .N = .{ .@"x&" = "y", .z = "" },
        .G = .{ .Type = "Canonical\"User", .Id = "i" },
        .B = "hi",
        .O = "0",
        .D = "0",
    });
    const w = try call(&f, "X", input);
    try testing.expectEqualStrings("<Doc><L><member>a</member><member>b</member></L><f>c</f><f>d</f>" ++
        "<M><entry><key>k</key><value>v</value></entry></M><n><K>x&amp;</K><V>y</V></n><n><K>z</K><V></V></n>" ++
        "<G xmlns:xsi=\"http://www.w3.org/2001/XMLSchema-instance\" xsi:type=\"Canonical&quot;User\"><ID>i</ID></G>" ++
        "<B>aGk=</B><O>false</O><D>1970-01-01T00:00:00Z</D></Doc>", w.body);
    // MD5 is only for S3.
    try testing.expectEqualDeep(@as([]const sigv4.Header, &.{ .{ .name = "H", .value = "h" }, xml_type }), w.headers);
    try testing.expect(val.eql(of(.{
        .H = "h",
        .L = .{ "a", "b" },
        .F = .{ "c", "d" },
        .M = .{ .k = "v" },
        .N = .{ .@"x&" = "y", .z = "" },
        .G = .{ .Id = "i" },
        .B = "hi",
        .O = "false",
        .D = "1970-01-01T00:00:00Z",
    }), try read(&f, "X", .{ .status = 200, .headers = w.headers, .body = w.body })));
    try testing.expectEqualStrings("<Doc></Doc>", (try call(&f, "X", of(.{}))).body);
}

test "the answer of GetObject" {
    var f = try Fixture.init(testing.allocator, s3_table);
    defer f.deinit();
    const headers = [_]sigv4.Header{ .{ .name = "Content-Length", .value = "5" }, .{ .name = "ETag", .value = "\"e1\"" } };
    try testing.expect(val.eql(
        of(.{ .Body = "hello", .ContentLength = "5", .ETag = "\"e1\"" }),
        try read(&f, "GetObject", .{ .status = 200, .headers = &headers, .body = "hello" }),
    ));
    try testing.expect(val.eql(of(.{ .Body = "" }), try read(&f, "GetObject", answer(""))));
    // An object is raw, so its XML is no error.
    try testing.expect(val.eql(of(.{ .Body = "<Error/>" }), try read(&f, "GetObject", answer("<Error/>"))));
    try testing.expect(val.eql(of(.{}), try read(&f, "PutBucketTagging", answer(""))));
}

test "ListObjectsV2" {
    var f = try Fixture.init(testing.allocator, s3_table);
    defer f.deinit();
    const op = "ListObjectsV2";
    const w = try call(&f, op, of(.{ .Bucket = "b1", .Prefix = "runs/" }));
    try testing.expectEqualStrings("/b1", w.path);
    try testing.expectEqualDeep(@as([]const sigv4.Param, &.{
        .{ .name = "list-type", .value = "2" }, .{ .name = "prefix", .value = "runs/" },
    }), w.query);
    const body = "<ListBucketResult xmlns=\"http://s3.amazonaws.com/doc/2006-03-01/\"><IsTruncated>false</IsTruncated>" ++
        "<Contents><Key>a</Key><Size>1</Size></Contents><Contents><Key>b</Key><Size>2</Size></Contents></ListBucketResult>";
    try testing.expect(val.eql(
        of(.{ .IsTruncated = "false", .Contents = .{ .{ .Key = "a", .Size = "1" }, .{ .Key = "b", .Size = "2" } } }),
        try read(&f, op, answer(body)),
    ));
    try testing.expectError(error.Response, read(&f, op, answer(body[0 .. body.len - 1])));
    try testing.expectError(error.Response, read(&f, op, answer("<Error><Code>SlowDown</Code></Error>")));
    // The sample response with a continuation token of
    // https://docs.aws.amazon.com/AmazonS3/latest/API/API_ListObjectsV2.html
    try testing.expect(val.eql(of(.{
        .IsTruncated = "true",
        .Contents = .{.{ .Key = "happyface.jpg", .Size = "11" }},
        .NextContinuationToken = "1ueGcxLPRx1Tr/XYExHnhbYLgveDs2J/wm36Hy4vbOwM=",
    }), try read(&f, op, answer(
        \\<ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">
        \\  <Name>bucket</Name>
        \\  <Prefix></Prefix>
        \\  <NextContinuationToken>1ueGcxLPRx1Tr/XYExHnhbYLgveDs2J/wm36Hy4vbOwM=</NextContinuationToken>
        \\  <KeyCount>1000</KeyCount>
        \\  <MaxKeys>1000</MaxKeys>
        \\  <IsTruncated>true</IsTruncated>
        \\  <Contents>
        \\    <Key>happyface.jpg</Key>
        \\    <LastModified>2014-11-21T19:40:05.000Z</LastModified>
        \\    <ETag>"70ee1738b6b21e2c8a43f3a5ab0eee71"</ETag>
        \\    <Size>11</Size>
        \\    <StorageClass>STANDARD</StorageClass>
        \\  </Contents>
        \\</ListBucketResult>
    ))));
}

test "the error of an answer" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const inner = "<Code>NoSuchKey</Code><Message>The specified key does not exist.</Message>";
    const id: sigv4.Header = .{ .name = "x-amz-request-id", .value = "r5" };
    for ([_][]const u8{
        "<Error>" ++ inner ++ "<RequestId>r4</RequestId></Error>",
        "<ErrorResponse><Error>" ++ inner ++ "</Error><RequestId>r4</RequestId></ErrorResponse>",
    }) |body| {
        const e = try decodeError(a, .{ .status = 404, .headers = &.{id}, .body = body });
        try testing.expectEqualStrings("NoSuchKey", e.code);
        try testing.expectEqualStrings("The specified key does not exist.", e.message);
        try testing.expectEqualStrings("r4", e.request_id);
    }
    const cases = [_]struct { u16, []const u8, []const u8 }{
        .{ 404, "", "NotFound" },        .{ 403, "", "Forbidden" }, .{ 301, "", "PermanentRedirect" },
        .{ 503, "<Error/>", "Http503" }, .{ 500, "no", "Http500" },
    };
    for (cases) |c| {
        const e = try decodeError(a, .{ .status = c[0], .headers = &.{id}, .body = c[1] });
        try testing.expectEqualStrings(c[2], e.code);
        try testing.expectEqualStrings("", e.message);
        try testing.expectEqualStrings("r5", e.request_id);
    }
}

fn allSteps(gpa: Allocator) !void {
    var f = try Fixture.init(gpa, s3_table);
    defer f.deinit();
    var w = try call(&f, "PutObject", put_input);
    _ = try s3Address(f.arena.allocator(), "us-east-1", &w, "bkt");
    _ = try call(&f, "PutBucketTagging", of(.{ .Bucket = "b1", .Tagging = .{ .TagSet = .{.{ .Key = "k" }} } }));
    _ = try read(&f, "ListObjectsV2", answer("<R><Contents><Key>a</Key></Contents></R>"));
    _ = try decodeError(f.arena.allocator(), .{ .status = 500, .headers = &.{}, .body = "<a>" });
}

test "every allocation failure" {
    try testing.checkAllAllocationFailures(testing.allocator, allSteps, .{});
}
