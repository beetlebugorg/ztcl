//! The protocols `json` and `rest-json`: a JSON body for the request and the
//! answer.
//!
//! `encode` writes the JSON text itself, member by member in the order of
//! the table. `decode` reads the tokens of `std.json.Scanner` along the
//! shapes of the output, so it makes no tree of the JSON text. A value of a
//! key that the table does not have is skipped. A `rest-json` request puts
//! some members in the path, the query, and the headers with `rest.zig`.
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

const max_bytes = 16 << 20;
/// The most keys and values of an answer: the limit of the nodes of XML.
const max_tokens = (xml.Limits{}).max_nodes;

const Writer = struct {
    c: pq.Ctx,
    out: std.ArrayList(u8) = .empty,

    fn put(w: *Writer, text: []const u8) error{OutOfMemory}!void {
        try w.out.appendSlice(w.c.a, text);
    }

    fn string(w: *Writer, text: []const u8) error{OutOfMemory}!void {
        try w.put("\"");
        for (text) |ch| switch (ch) {
            '"' => try w.put("\\\""),
            '\\' => try w.put("\\\\"),
            0...0x1f => try w.out.print(w.c.a, "\\u{x:0>4}", .{ch}),
            else => try w.out.append(w.c.a, ch),
        };
        try w.put("\"");
    }

    /// The object of the members of `s`. `body_only` leaves out the members
    /// with a place other than the body.
    fn object(w: *Writer, s: *const table.Shape, v: val.Val, body_only: bool) pq.ParamError!void {
        try w.c.check(s, v);
        try w.put("{");
        var first = true;
        for (s.members) |m| {
            if (body_only and m.loc != .body) continue;
            const child = val.get(v, m.name) orelse continue;
            const at = try w.c.enter(m.name);
            if (!first) try w.put(",");
            first = false;
            try w.string(m.in);
            try w.put(":");
            try w.value(w.c.t.shape(m.shape), child);
            w.c.leave(at);
        }
        try w.put("}");
    }

    fn value(w: *Writer, s: *const table.Shape, v: val.Val) pq.ParamError!void {
        const c = &w.c;
        switch (s.kind) {
            .structure => try w.object(s, v, false),
            .list => {
                try w.put("[");
                for (try c.items(v), 1..) |item, n| {
                    const at = try c.enterItem(n);
                    if (n > 1) try w.put(",");
                    try w.value(c.t.shape(s.item), item);
                    c.leave(at);
                }
                try w.put("]");
            },
            .map => {
                try w.put("{");
                for (try c.pairs(v), 0..) |p, n| {
                    const at = try c.enter(p.key);
                    if (n > 0) try w.put(",");
                    try w.string(try c.scalar(c.t.shape(s.key), .{ .str = p.key }, .iso));
                    try w.put(":");
                    try w.value(c.t.shape(s.value), p.val);
                    c.leave(at);
                }
                try w.put("}");
            },
            else => {
                const text = try c.scalar(s, v, .unix);
                switch (s.kind) {
                    .string, .blob => try w.string(text),
                    .timestamp => if (pq.timeForm(s, .unix) == .unix) try w.put(text) else try w.string(text),
                    .double, .float => if (pq.isNumber(text))
                        try w.put(text)
                    else
                        try w.out.print(c.a, "{e}", .{std.fmt.parseFloat(f64, text) catch unreachable}),
                    else => try w.put(text),
                }
            },
        }
    }
};

fn isRest(t: *const table.Table) bool {
    return std.mem.eql(u8, t.service.protocol, "rest-json");
}

/// The request of a call. `a` must be an arena, as in each function of this
/// file.
pub fn encode(a: Allocator, t: *const table.Table, op: *const table.Op, input: val.Val, diag: *pq.Diag) pq.ParamError!wire.Wire {
    const s = pq.structOf(t, op.in);
    var w: Writer = .{ .c = .{ .a = a, .t = t, .diag = diag } };
    if (!isRest(t)) {
        try w.object(s, input, false);
        const version = pq.orElse(t.service.json, "1.0");
        const out = try a.alloc(sigv4.Header, 2);
        out[0] = .{ .name = "content-type", .value = try std.mem.concat(a, u8, &.{ "application/x-amz-json-", version }) };
        out[1] = .{ .name = "x-amz-target", .value = try std.mem.concat(a, u8, &.{ t.service.target, ".", op.name }) };
        return .{ .method = "POST", .path = "/", .query = &.{}, .headers = out, .body = w.out.items };
    }

    try w.c.check(s, input);
    const u = try rest.uri(a, op.uri, s, t, input, diag);
    var heads: std.ArrayList(sigv4.Header) = .empty;
    try rest.headers(a, s, t, input, &heads, diag);
    var is_json = false;
    if (rest.payload(s)) |m| {
        if (val.get(input, m.name)) |v| {
            const at = try w.c.enter(m.name);
            const shape = t.shape(m.shape);
            if (shape.kind == .blob or shape.kind == .string) {
                try w.put(if (v == .str) v.str else return w.c.fail("wrong kind"));
            } else {
                is_json = true;
                try w.value(shape, v);
            }
            w.c.leave(at);
        }
    } else for (s.members) |m| {
        if (m.loc != .body or val.get(input, m.name) == null) continue;
        is_json = true;
        try w.object(s, input, true);
        break;
    }
    if (is_json and wire.find(heads.items, "content-type") == null)
        try heads.append(a, .{ .name = "content-type", .value = "application/json" });
    return .{ .method = op.method, .path = u.path, .query = u.query, .headers = heads.items, .body = w.out.items };
}

const Reader = struct {
    a: Allocator,
    t: *const table.Table,
    s: std.json.Scanner,
    tokens: u32 = 0,

    const Token = std.json.Token;

    fn next(r: *Reader) pq.ReadError!Token {
        const token = r.s.nextAllocMax(r.a, .alloc_if_needed, max_bytes) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            else => error.Response,
        };
        if (r.s.stackHeight() > pq.max_depth) return error.Response;
        switch (token) {
            .object_end, .array_end, .end_of_document => {},
            else => r.tokens += 1,
        }
        if (r.tokens > max_tokens) return error.Response;
        return token;
    }

    fn text(token: Token) ?[]const u8 {
        return switch (token) {
            .string => |x| x,
            .allocated_string => |x| x,
            else => null,
        };
    }

    /// Reads to the end of the value that `token` starts.
    fn skip(r: *Reader, token: Token) pq.ReadError!void {
        if (token != .object_begin and token != .array_begin) return;
        const height = r.s.stackHeight();
        while (r.s.stackHeight() >= height) _ = try r.next();
    }

    /// Reads an object after its `{`. A `null` gives no member, and the last
    /// of two equal keys is the one that counts.
    fn members(r: *Reader, s: *const table.Shape, body_only: bool, out: *std.ArrayList(val.Pair)) pq.ReadError!void {
        const start = out.items.len;
        while (true) {
            const token = try r.next();
            if (token == .object_end) break;
            const key = text(token) orelse return error.Response;
            const first = try r.next();
            const m = for (s.members) |*m| {
                if (std.mem.eql(u8, m.out, key) and !(body_only and m.loc != .body)) break m;
            } else {
                try r.skip(first);
                continue;
            };
            if (first == .null) continue;
            const pair: val.Pair = .{ .key = m.name, .val = try r.value(r.t.shape(m.shape), first) };
            for (out.items[start..]) |*old| {
                if (std.mem.eql(u8, old.key, m.name)) {
                    old.* = pair;
                    break;
                }
            } else try out.append(r.a, pair);
        }
        rest.sort(s, out.items[start..]);
    }

    fn value(r: *Reader, s: *const table.Shape, token: Token) pq.ReadError!val.Val {
        switch (s.kind) {
            .structure => {
                if (token != .object_begin) return error.Response;
                var out: std.ArrayList(val.Pair) = .empty;
                try r.members(s, false, &out);
                return .{ .map = out.items };
            },
            .map => {
                if (token != .object_begin) return error.Response;
                var out: std.ArrayList(val.Pair) = .empty;
                while (true) {
                    const key_token = try r.next();
                    if (key_token == .object_end) {
                        if (try pq.repeatedKey(r.a, out.items) != null) return error.Response;
                        return .{ .map = out.items };
                    }
                    const key = text(key_token) orelse return error.Response;
                    const first = try r.next();
                    if (first == .null) continue;
                    try out.append(r.a, .{ .key = key, .val = try r.value(r.t.shape(s.value), first) });
                }
            },
            .list => {
                if (token != .array_begin) return error.Response;
                var out: std.ArrayList(val.Val) = .empty;
                while (true) {
                    const first = try r.next();
                    if (first == .array_end) return .{ .list = out.items };
                    if (first == .null) continue;
                    try out.append(r.a, try r.value(r.t.shape(s.item), first));
                }
            },
            .string => return .{ .str = text(token) orelse return error.Response },
            .blob => return pq.scalarOf(r.a, s, text(token) orelse return error.Response),
            .boolean => return .{ .str = switch (token) {
                .true => "true",
                .false => "false",
                else => return error.Response,
            } },
            .integer, .long, .double, .float, .timestamp => switch (token) {
                .number => |x| return pq.scalarOf(r.a, s, x),
                .allocated_number => |x| return pq.scalarOf(r.a, s, x),
                else => {
                    const got = text(token) orelse return error.Response;
                    // A time in a text form, and the numbers with no JSON
                    // form. See "Timestamps" and "NaN" at
                    // https://smithy.io/2.0/aws/protocols/aws-restjson1-protocol.html
                    const ok = switch (s.kind) {
                        .timestamp => s.ts.len > 0,
                        .double, .float => !pq.isNumber(got),
                        else => false,
                    };
                    return if (ok) pq.scalarOf(r.a, s, got) else error.Response;
                },
            },
        }
    }
};

fn reader(a: Allocator, t: *const table.Table, body: []const u8) pq.ReadError!Reader {
    if (body.len > max_bytes) return error.Response;
    return .{ .a = a, .t = t, .s = .initCompleteInput(a, body) };
}

/// The value of a 2xx answer. The result can point into the answer.
pub fn decode(a: Allocator, t: *const table.Table, op: *const table.Op, ans: wire.Answer) pq.ReadError!val.Val {
    const s = pq.structOf(t, op.out);
    const is_rest = isRest(t);
    var out: std.ArrayList(val.Pair) = .empty;
    if (is_rest) try rest.decodeMeta(a, s, t, ans, &out);
    // An operation with no output can have an answer with no body.
    if (ans.body.len == 0 and (is_rest or op.out == null)) return .{ .map = out.items };

    const payload = if (is_rest) rest.payload(s) else null;
    if (payload) |m| {
        const shape = t.shape(m.shape);
        const v: val.Val = if (shape.kind == .blob or shape.kind == .string) .{ .str = ans.body } else v: {
            var r = try reader(a, t, ans.body);
            const v = try r.value(shape, try r.next());
            if (try r.next() != .end_of_document) return error.Response;
            break :v v;
        };
        try out.append(a, .{ .key = m.name, .val = v });
    } else {
        var r = try reader(a, t, ans.body);
        if (try r.next() != .object_begin) return error.Response;
        try r.members(s, is_rest, &out);
        if (try r.next() != .end_of_document) return error.Response;
    }
    rest.sort(s, out.items);
    return .{ .map = out.items };
}

/// The text fields of an error body.
const Fields = struct { __type: []const u8 = "", code: []const u8 = "", message: []const u8 = "", Message: []const u8 = "" };

fn errorFields(a: Allocator, t: *const table.Table, body: []const u8, out: *Fields) pq.ReadError!void {
    var r = try reader(a, t, body);
    if (try r.next() != .object_begin) return;
    while (true) {
        const key = Reader.text(try r.next()) orelse return;
        const first = try r.next();
        if (Reader.text(first)) |v| {
            inline for (@typeInfo(Fields).@"struct".field_names) |name| {
                if (std.mem.eql(u8, key, name)) @field(out, name) = v;
            }
        } else try r.skip(first);
    }
}

/// The error of an answer with a status of 300 and up.
pub fn decodeError(a: Allocator, ans: wire.Answer) error{OutOfMemory}!pq.ApiError {
    var fields: Fields = .{};
    // The reader does not use a shape here.
    errorFields(a, undefined, ans.body, &fields) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Response => {},
    };
    // The order is that of "Operation error serialization" at
    // https://smithy.io/2.0/aws/protocols/aws-restjson1-protocol.html: the
    // text after the first `:` goes first, because it can have a `#`.
    var code = wire.header(ans, "x-amzn-ErrorType") orelse pq.orElse(fields.__type, fields.code);
    code = code[0 .. std.mem.indexOfScalar(u8, code, ':') orelse code.len];
    if (std.mem.lastIndexOfScalar(u8, code, '#')) |i| code = code[i + 1 ..];
    return .{
        .code = if (code.len > 0) code else try pq.httpCode(a, ans.status),
        .message = pq.orElse(fields.message, fields.Message),
        .request_id = wire.header(ans, "x-amzn-RequestId") orelse "",
    };
}

const testing = std.testing;
const of = val.of;
const Fixture = pq.Fixture;
const json_table = @embedFile("testdata/svc-json.tbl");
const rest_table = @embedFile("testdata/svc-restjson.tbl");

fn call(f: *Fixture, op: []const u8, input: val.Val) pq.ParamError!wire.Wire {
    return encode(f.arena.allocator(), &f.t, f.t.op(op).?, input, &f.diag);
}

fn read(f: *Fixture, op: []const u8, ans: wire.Answer) pq.ReadError!val.Val {
    return decode(f.arena.allocator(), &f.t, f.t.op(op).?, ans);
}

fn answer(body: []const u8) wire.Answer {
    return .{ .status = 200, .headers = &.{}, .body = body };
}

fn expectWire(want: wire.Wire, got: wire.Wire) !void {
    try testing.expectEqualStrings(want.body, got.body);
    try testing.expectEqualStrings(want.path, got.path);
    try testing.expectEqualDeep(want, got);
}

test "json: the request of GetThing" {
    var f = try Fixture.init(testing.allocator, json_table);
    defer f.deinit();
    try expectWire(.{
        .method = "POST",
        .path = "/",
        .query = &.{},
        .headers = &.{
            .{ .name = "content-type", .value = "application/x-amz-json-1.1" },
            .{ .name = "x-amz-target", .value = "AmazonSSM.GetThing" },
        },
        .body =
        \\{"Name":"x\"y","Decrypt":true,"Count":3,"Since":1796299200,"Tags":{"a":"b"},"Ids":["p","q"]}
        ,
    }, try call(&f, "GetThing", of(.{
        .Name = "x\"y",
        .Decrypt = "1",
        .Count = "3",
        .Since = "1796299200",
        .Tags = .{ .a = "b" },
        .Ids = .{ "p", "q" },
    })));
    try f.expectBad(call(&f, "GetThing", of(.{})), "missing member", "Name");
    try f.expectBad(call(&f, "GetThing", of(.{ .Name = "a", .Ids = .{ "a", .{ .b = "c" } } })), "wrong kind", "Ids.2");
    try testing.expectEqualStrings(
        \\{"Name":"","Count":7,"Since":1796299200.5}
    , (try call(&f, "GetThing", of(.{ .Name = "", .Count = "007", .Since = "2026-12-03T12:00:00.5Z" }))).body);
}

test "json: the bytes that a string must escape" {
    var f = try Fixture.init(testing.allocator, json_table);
    defer f.deinit();
    const text = "a b&c%d/e\\\t\n\x00\x1f\x7f'\u{e9}\u{2603}\u{1f600}";
    const w = try call(&f, "GetThing", .{ .map = &.{
        .{ .key = "Name", .val = .{ .str = text } },
        .{ .key = "Tags", .val = .{ .map = &.{.{ .key = "k\"\n", .val = .{ .str = "}" } }} } },
    } });
    try testing.expectEqualStrings("{\"Name\":\"a b&c%d/e\\\\\\u0009\\u000a\\u0000\\u001f\x7f'\u{e9}\u{2603}\u{1f600}\"," ++
        "\"Tags\":{\"k\\\"\\u000a\":\"}\"}}", w.body);
    // A JSON parser gives the same text back.
    const parsed = try std.json.parseFromSliceLeaky(std.json.Value, f.arena.allocator(), w.body, .{});
    try testing.expectEqualStrings(text, parsed.object.get("Name").?.string);
}

test "json: the answer of GetThing" {
    var f = try Fixture.init(testing.allocator, json_table);
    defer f.deinit();
    const op = "GetThing";
    try testing.expect(val.eql(
        of(.{ .Value = "v", .Raw = "hi", .When = "1796299200.5", .Ids = .{"p"} }),
        try read(&f, op, answer(
            \\{"Value":"v","Raw":"aGk=","When":1796299200.5,"Ids":["p"],"Extra":1,"Nope":null}
        )),
    ));
    try testing.expect(val.eql(
        of(.{ .Value = "\u{e9}\"\n\u{1f600}", .Ids = .{ "a", "b" } }),
        try read(&f, op, answer(
            \\ {"Ids": ["a", null, "b"], "Raw": null, "X": {"Value": [{"a": []}]}, "Value": "1", "Value": "\u00e9\"\n\ud83d\ude00"}
        )),
    ));
    const bad = [_][]const u8{
        "",                "[1]",                "null",         "{\"Value\":5}", "{\"Value\":\"a\"} x",  "{\"Value\":\"a\"",
        "{\"Raw\":\"?\"}", "{\"When\":\"now\"}", "{\"Ids\":{}}", "{\"Ids\":[1]}", "{\"Value\":\"\xff\"}", "{\"Value\":true}",
    };
    for (bad) |body| try testing.expectError(error.Response, read(&f, op, answer(body)));
}

// The sample request and response of
// https://docs.aws.amazon.com/systems-manager/latest/APIReference/API_GetParameter.html
test "json: GetParameter of the documents" {
    var f = try Fixture.init(testing.allocator, "ztcl-cloud-table 1\nprovider aws\n" ++
        "service ssm protocol=json version=2014-11-06 prefix=ssm sign=v4 signname=ssm target=AmazonSSM json=1.1 xmlns=-\n" ++
        \\op GetParameter POST / in=Request out=Result wrap=-
        \\shape Date timestamp
        \\shape Long long
        \\shape Parameter structure
        \\m Name String
        \\m Type String
        \\m Value String
        \\m Version Long
        \\m LastModifiedDate Date
        \\shape Request structure
        \\m Name String req
        \\shape Result structure
        \\m Parameter Parameter
        \\shape String string
        \\
    );
    defer f.deinit();
    const w = try call(&f, "GetParameter", of(.{ .Name = "MyGitHubPassword" }));
    try testing.expectEqualStrings("{\"Name\":\"MyGitHubPassword\"}", w.body);
    try testing.expectEqualStrings("AmazonSSM.GetParameter", w.headers[1].value);
    try testing.expect(val.eql(of(.{ .Parameter = .{
        .Name = "MyGitHubPassword",
        .Type = "SecureString",
        .Value = "AYA39c3b3042cd2aEXAMPLE/AKIAIOSFODNN7EXAMPLE/fh983hg9awEXAMPLE==",
        .Version = "3",
        .LastModifiedDate = "1582657288.8",
    } }), try read(&f, "GetParameter", answer(
        \\{
        \\    "Parameter": {
        \\        "ARN": "arn:aws:ssm:us-east-2:111122223333:parameter/MyGitHubPassword",
        \\        "DataType": "text",
        \\        "LastModifiedDate": 1582657288.8,
        \\        "Name": "MyGitHubPassword",
        \\        "Type": "SecureString",
        \\        "Value": "AYA39c3b3042cd2aEXAMPLE/AKIAIOSFODNN7EXAMPLE/fh983hg9awEXAMPLE==",
        \\        "Version": 3
        \\    }
        \\}
    ))));
}

test "json: the numbers and the forms of a timestamp" {
    var f = try Fixture.init(testing.allocator, "ztcl-cloud-table 1\nprovider aws\n" ++
        "service s protocol=json version=1 prefix=s sign=v4 signname=s target=T json=- xmlns=-\n" ++
        \\op X POST / in=S out=S wrap=-
        \\shape Double double
        \\shape Iso timestamp ts=iso8601
        \\shape List list Double
        \\shape Rfc timestamp ts=rfc822
        \\shape S structure
        \\m D List
        \\m I Iso
        \\m R Rfc
        \\
    );
    defer f.deinit();
    const w = try call(&f, "X", of(.{
        .D = .{ "1.50", "-0", "1E+5", ".5", "0x10", "01", "+2", "1_0", "3." },
        .I = "0",
        .R = "0",
    }));
    try testing.expectEqualStrings("application/x-amz-json-1.0", w.headers[0].value);
    try testing.expectEqualStrings("{\"D\":[1.50,-0,1E+5,5e-1,1.6e1,1e0,2e0,1e1,3e0]," ++
        "\"I\":\"1970-01-01T00:00:00Z\",\"R\":\"Thu, 01 Jan 1970 00:00:00 GMT\"}", w.body);
    for ([_][]const u8{ "nan", "inf", "", "x", "1e999" }) |bad| {
        const input: val.Val = .{ .map = &.{.{ .key = "D", .val = .{ .list = &.{.{ .str = bad }} } }} };
        try f.expectBad(call(&f, "X", input), "not a number", "D.1");
    }
    try testing.expect(val.eql(
        of(.{ .D = .{ "NaN", "1e3" }, .I = "1970-01-01T00:00:00Z" }),
        try read(&f, "X", answer("{\"D\":[\"NaN\",1e3],\"I\":\"1970-01-01T00:00:00Z\"}")),
    ));
    try testing.expectError(error.Response, read(&f, "X", answer("{\"D\":[\"1\"]}")));
}

test "the error of an answer" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const body =
        \\{"__type":"com.amazonaws.ssm#ParameterNotFound","message":"nope"}
    ;
    const id: sigv4.Header = .{ .name = "x-amzn-requestid", .value = "r3" };
    const e = try decodeError(a, .{ .status = 400, .headers = &.{id}, .body = body });
    try testing.expectEqualStrings("ParameterNotFound", e.code);
    try testing.expectEqualStrings("nope", e.message);
    try testing.expectEqualStrings("r3", e.request_id);
    const code: sigv4.Header = .{ .name = "x-amzn-ErrorType", .value = "Throttled:http://internal" };
    const h = try decodeError(a, .{ .status = 400, .headers = &.{ code, id }, .body = body });
    try testing.expectEqualStrings("Throttled", h.code);
    // The four forms of
    // https://smithy.io/2.0/aws/protocols/aws-restjson1-protocol.html
    for ([_][]const u8{
        "FooError",
        "FooError:http://internal.amazon.com/coral/com.amazon.coral.validate/",
        "aws.protocoltests.restjson#FooError",
        "aws.protocoltests.restjson#FooError:http://internal.amazon.com/coral/com.amazon.coral.validate/",
        "FooError:http://a#b",
    }) |text| {
        const forms = [_]wire.Answer{
            .{ .status = 400, .headers = &.{.{ .name = "X-Amzn-Errortype", .value = text }}, .body = "" },
            .{ .status = 400, .headers = &.{}, .body = try std.fmt.allocPrint(a, "{{\"x\":[{{}}],\"code\":\"{s}\",\"Message\":\"m\"}}", .{text}) },
        };
        for (forms) |form| try testing.expectEqualStrings("FooError", (try decodeError(a, form)).code);
        try testing.expectEqualStrings("m", (try decodeError(a, forms[1])).message);
    }
    for ([_][]const u8{ "", "<html>", "[]", "{\"code\":5}" }) |text| {
        const none = try decodeError(a, .{ .status = 503, .headers = &.{}, .body = text });
        try testing.expectEqualStrings("Http503", none.code);
        try testing.expectEqualStrings("", none.message);
        try testing.expectEqualStrings("", none.request_id);
    }
}

test "json: the types of an answer, a repeated key, and bytes that are not UTF-8" {
    var f = try Fixture.init(testing.allocator, "ztcl-cloud-table 1\nprovider aws\n" ++
        "service s protocol=json version=1 prefix=s sign=v4 signname=s target=T json=- xmlns=-\n" ++
        "op X POST / in=S out=S wrap=-\nshape I integer\nshape M map T T\nshape S structure\nm N I\nm M M\nshape T string\n");
    defer f.deinit();
    for ([_][]const u8{ "{\"N\":1.5e400}", "{\"N\":1.5}", "{\"N\":\"1\"}", "{\"M\":{\"a\":\"1\",\"\\u0061\":\"2\"}}" }) |body|
        try testing.expectError(error.Response, read(&f, "X", answer(body)));
    try f.expectBad(call(&f, "X", of(.{ .M = .{ .@"\xff\xc0\xa2" = "v" } })), "not UTF-8", "M.\xff\xc0\xa2");
    try f.expectBad(call(&f, "X", of(.{ .M = .{ .a = "\xff" } })), "not UTF-8", "M.a");
}

test "rest-json: the request of Invoke" {
    var f = try Fixture.init(testing.allocator, rest_table);
    defer f.deinit();
    try expectWire(.{
        .method = "POST",
        .path = "/2015-03-31/functions/my%2Ffn/invocations",
        .query = &.{ .{ .name = "x-id", .value = "Invoke" }, .{ .name = "Qualifier", .value = "1" } },
        .headers = &.{.{ .name = "X-Amz-Log-Type", .value = "Tail" }},
        .body = "{\"a\":1}",
    }, try call(&f, "Invoke", of(.{ .FunctionName = "my/fn", .Qualifier = "1", .LogType = "Tail", .Payload = "{\"a\":1}" })));
    try f.expectBad(call(&f, "Invoke", of(.{ .FunctionName = "f", .LogType = "a\nb" })), "bad header value", "LogType");
    try f.expectBad(call(&f, "Invoke", of(.{ .FunctionName = "f", .Payload = .{"a"} })), "wrong kind", "Payload");
    try f.expectBad(call(&f, "Invoke", of(.{ .FunctionName = "f", .Nope = "" })), "unknown member", "Nope");
}

test "rest-json: the request of PutTags" {
    var f = try Fixture.init(testing.allocator, rest_table);
    defer f.deinit();
    try expectWire(.{
        .method = "PUT",
        .path = "/tags/a%20b/c",
        .query = &.{ .{ .name = "label", .value = "x" }, .{ .name = "label", .value = "y" } },
        .headers = &.{ .{ .name = "x-meta-one", .value = "1" }, .{ .name = "content-type", .value = "application/json" } },
        .body = "{\"Tags\":{\"k\":\"v\"}}",
    }, try call(&f, "PutTags", of(.{
        .Path = "a b/c",
        .Tags = .{ .k = "v" },
        .Labels = .{ "x", "y" },
        .Extra = .{ .one = "1" },
    })));
    try f.expectBad(call(&f, "PutTags", of(.{ .Path = "" })), "missing member", "Path");
    try f.expectBad(call(&f, "PutTags", of(.{ .Path = "../2015-03-31/functions/f" })), "bad path segment", "Path");
    try f.expectBad(call(&f, "Invoke", of(.{ .FunctionName = ".." })), "bad path segment", "FunctionName");
    const empty = try call(&f, "PutTags", of(.{ .Path = "p" }));
    try testing.expectEqual(0, empty.body.len);
    try testing.expectEqual(0, empty.headers.len);
}

test "rest-json: the answers" {
    var f = try Fixture.init(testing.allocator, rest_table);
    defer f.deinit();
    try testing.expect(val.eql(
        of(.{ .StatusCode = "200", .LogResult = "bG9n", .Payload = "{\"ok\":true}" }),
        try read(&f, "Invoke", .{
            .status = 200,
            .headers = &.{.{ .name = "X-AMZ-LOG-RESULT", .value = "bG9n" }},
            .body = "{\"ok\":true}",
        }),
    ));
    try testing.expect(val.eql(of(.{ .StatusCode = "200" }), try read(&f, "Invoke", answer(""))));
    try testing.expect(val.eql(of(.{}), try read(&f, "PutTags", answer(""))));
}

test "rest-json: a payload that is a structure, and a member of the headers" {
    var f = try Fixture.init(testing.allocator, "ztcl-cloud-table 1\nprovider aws\n" ++
        "service s protocol=rest-json version=1 prefix=s sign=v4 signname=s target=- json=- xmlns=-\n" ++
        \\op X POST / in=P out=P wrap=-
        \\op Y POST / in=B out=B wrap=-
        \\shape B structure
        \\m H String loc=header
        \\m A String in=a out=a
        \\shape P structure payload=Doc
        \\m Type String in=Content-Type out=Content-Type loc=header
        \\m Doc B
        \\shape String string
        \\
    );
    defer f.deinit();
    const w = try call(&f, "X", of(.{ .Doc = .{ .A = "1" }, .Type = "text/x" }));
    try testing.expectEqualStrings("{\"a\":\"1\"}", w.body);
    try testing.expectEqual(1, w.headers.len);
    try testing.expect(val.eql(of(.{ .Doc = .{ .A = "1" } }), try read(&f, "X", answer("{\"a\":\"1\"}"))));
    try testing.expectError(error.Response, read(&f, "X", answer("{} {}")));
    // The body does not give a member of the headers.
    try testing.expect(val.eql(of(.{ .A = "1" }), try read(&f, "Y", answer("{\"H\":\"x\",\"a\":\"1\"}"))));
}

test "the limits of an answer" {
    var f = try Fixture.init(testing.allocator, json_table);
    defer f.deinit();
    const deep = "{\"X\":" ++ @as([63]u8, @splat('[')) ++ @as([63]u8, @splat(']')) ++ "}";
    try testing.expect(val.eql(of(.{}), try read(&f, "GetThing", answer(deep))));
    const deeper = "{\"X\":" ++ @as([64]u8, @splat('[')) ++ @as([64]u8, @splat(']')) ++ "}";
    try testing.expectError(error.Response, read(&f, "GetThing", answer(deeper)));
    const big = try testing.allocator.alloc(u8, max_bytes + 1);
    defer testing.allocator.free(big);
    @memset(big, ' ');
    @memcpy(big[0..2], "{}");
    try testing.expectError(error.Response, read(&f, "GetThing", answer(big)));
    try testing.expect(val.eql(of(.{}), try read(&f, "GetThing", answer(big[0..max_bytes]))));

    // The object, the key, the list, and the items count.
    const gpa = testing.allocator;
    var many: std.ArrayList(u8) = .empty;
    defer many.deinit(gpa);
    try many.appendSlice(gpa, "{\"Ids\":[\"\"");
    for (0..max_tokens - 4) |_| try many.appendSlice(gpa, ",\"\"");
    try many.appendSlice(gpa, "]}");
    const got = try read(&f, "GetThing", answer(many.items));
    try testing.expectEqual(max_tokens - 3, val.get(got, "Ids").?.list.len);
    many.items.len -= 2;
    try many.appendSlice(gpa, ",\"\"]}");
    try testing.expectError(error.Response, read(&f, "GetThing", answer(many.items)));
    // A value that no shape has counts too.
    @memcpy(many.items[2..5], "Xds");
    try testing.expectError(error.Response, read(&f, "GetThing", answer(many.items)));
}

fn allSteps(gpa: Allocator) !void {
    var f = try Fixture.init(gpa, json_table);
    defer f.deinit();
    _ = try call(&f, "GetThing", of(.{ .Name = "x\"y", .Count = "3", .Tags = .{ .a = "b" }, .Ids = .{"p"} }));
    _ = try read(&f, "GetThing", answer("{\"Value\":\"\\u00e9\",\"Raw\":\"aGk=\",\"Ids\":[\"p\"]}"));
    var r = try Fixture.init(gpa, rest_table);
    defer r.deinit();
    _ = try call(&r, "Invoke", of(.{ .FunctionName = "my/fn", .Qualifier = "1", .LogType = "Tail", .Payload = "{}" }));
    _ = try decodeError(r.arena.allocator(), answer("{\"code\":\"a\"}"));
}

test "every allocation failure" {
    try testing.checkAllAllocationFailures(testing.allocator, allSteps, .{});
}
