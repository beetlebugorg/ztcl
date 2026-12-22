//! The tests of `server.zig`: the requests that it reads, one test for
//! each kind of request that it must refuse, the responses, and the
//! rounds of `fuzz.zig` with a fixed seed.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const http1 = @import("server.zig");
const fuzz = @import("fuzz.zig");
const t = std.testing;

/// Parses a copy of `text`, because a chunked body changes its buffer.
const Case = struct {
    buf: [80 << 10]u8 = undefined,
    fields: [200]http1.Field = undefined,

    fn parse(c: *Case, text: []const u8, limits: http1.Limits) http1.ParseError!http1.Result {
        @memcpy(c.buf[0..text.len], text);
        return http1.parseRequest(c.buf[0..text.len], &c.fields, limits, .{});
    }
};

fn request(c: *Case, text: []const u8) !http1.Request {
    return switch (try c.parse(text, .{})) {
        .request => |r| r,
        .incomplete => error.Incomplete,
    };
}

/// Checks that `text` gives the error `want`, in one piece and one byte
/// at a time.
fn refuse(want: http1.ParseError, text: []const u8, limits: http1.Limits) !void {
    var c: Case = .{};
    try t.expectError(want, c.parse(text, limits));
    for (1..text.len + 1) |n| {
        const r = c.parse(text[0..n], limits) catch |e| return t.expectEqual(want, e);
        try t.expect(r == .incomplete);
    }
    return error.NotRefused;
}

/// `refuse` for a field line, with a good request around it.
fn refuseField(want: http1.ParseError, comptime lines: []const u8) !void {
    try refuse(want, "POST / HTTP/1.1\r\nHost: h\r\n" ++ lines ++ "\r\n\r\nhello", .{});
}

fn repeat(comptime text: []const u8, comptime n: usize) *const [text.len * n]u8 {
    const all: [n][text.len]u8 = @splat(text[0..text.len].*);
    return @ptrCast(&all);
}

const post = "POST /a HTTP/1.1\r\nHost: h\r\nContent-Length: 5\r\n\r\nhello";
const chunked = "POST / HTTP/1.1\r\nHost: h\r\nTransfer-Encoding: chunked\r\n\r\n";

test "a GET with three fields" {
    var c: Case = .{};
    const text = "GET /a/b?q=1 HTTP/1.1\r\nHost: example.com:80\r\nAccept:*/*\r\nX-T: \t a b \xc3\xa9 \r\n\r\n";
    const r = try request(&c, text ++ "GET /next");
    try t.expectEqualStrings("GET", r.method);
    try t.expectEqualStrings("/a/b?q=1", r.target);
    try t.expectEqual(1, r.minor);
    try t.expectEqual(3, r.fields.len);
    try t.expectEqualStrings("Host", r.fields[0].name);
    try t.expectEqualStrings("example.com:80", r.fields[0].value);
    try t.expectEqualStrings("*/*", r.fields[1].value);
    try t.expectEqualStrings("a b \xc3\xa9", r.get("x-t").?);
    try t.expectEqualStrings("", r.body);
    try t.expectEqual(text.len, r.len);
}

test "a POST, one byte at a time" {
    var c: Case = .{};
    const r = try request(&c, post);
    try t.expectEqualStrings("hello", r.body);
    for (0..post.len) |n| {
        const p = try c.parse(post[0..n], .{});
        try t.expect(p.incomplete.need >= 1 and p.incomplete.need <= post.len - n);
    }
    // The count is exact in a body.
    try t.expectEqual(4, (try c.parse(post[0 .. post.len - 4], .{})).incomplete.need);
}

test "a chunked body" {
    var c: Case = .{};
    const one = try request(&c, chunked ++ "5;ext=1\r\nhello\r\n0\r\nX-T: 1\r\n\r\n");
    try t.expectEqualStrings("hello", one.body);
    try t.expectEqual(2, one.fields.len);
    const text = chunked ++ "5\r\nhello\r\n00A ; a=\"b;c\"\r\n, 0\r\n\r\nxyz\r\n000\r\n\r\n";
    const two = try request(&c, text ++ "GET");
    try t.expectEqualStrings("hello, 0\r\n\r\nxyz", two.body);
    try t.expectEqual(text.len, two.len);
    try t.expectEqualStrings("GET", c.buf[two.len..][0..3]);
    for (0..text.len) |n| {
        const p = try c.parse(text[0..n], .{});
        try t.expect(p.incomplete.need >= 1 and p.incomplete.need <= text.len - n);
        // An incomplete request leaves the buffer as it is.
        try t.expectEqualStrings(text[0..n], c.buf[0..n]);
    }
    const none = try request(&c, chunked ++ "0\r\n\r\n");
    try t.expectEqualStrings("", none.body);
}

test "HTTP/1.0 and the empty line before a request" {
    var c: Case = .{};
    const r = try request(&c, "\r\nGET / HTTP/1.0\r\n\r\n");
    try t.expectEqual(0, r.minor);
    try t.expectEqual(20, r.len);
    try refuse(error.bad_request, "\r\n\r\nGET / HTTP/1.0\r\n\r\n", .{});
}

test "refuse Content-Length with Transfer-Encoding" {
    try refuseField(error.bad_request, "Content-Length: 5\r\nTransfer-Encoding: chunked");
    try refuseField(error.bad_request, "Transfer-Encoding: chunked\r\nContent-Length: 5");
}

test "refuse two different lengths and a bad length" {
    try refuseField(error.bad_request, "Content-Length: 5\r\nContent-Length: 6");
    try refuseField(error.bad_request, "Content-Length: 5, 6");
    inline for (.{ "", "+5", "-5", "0x5", "5 5", "5,", "5a", "1_0" }) |v| {
        try refuseField(error.bad_request, "Content-Length: " ++ v);
    }
    var c: Case = .{};
    const r = try request(&c, "POST / HTTP/1.1\r\nHost: h\r\nContent-Length: 5, 5\r\ncontent-length: 5\r\n\r\nhello");
    try t.expectEqualStrings("hello", r.body);
}

test "refuse another transfer coding" {
    inline for (.{ "gzip", "gzip, chunked", "chunked, gzip", "chunked, chunked", "xchunked", "chunked;q=1", "" }) |v| {
        try refuseField(error.bad_request, "Transfer-Encoding: " ++ v);
    }
    try refuseField(error.bad_request, "Transfer-Encoding: chunked\r\nTransfer-Encoding: chunked");
    try refuse(error.bad_request, "POST / HTTP/1.0\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n", .{});
}

test "refuse a bare LF and a bare CR" {
    try refuse(error.bad_request, "GET / HTTP/1.1\nHost: h\r\n\r\n", .{});
    try refuse(error.bad_request, "GET / HTTP/1.1\r\nHost: h\n\r\n", .{});
    try refuse(error.bad_request, "GET / HTTP/1.1\r\nHost: h\r\n\n", .{});
    try refuse(error.bad_request, "\nGET / HTTP/1.1\r\nHost: h\r\n\r\n", .{});
    try refuse(error.bad_request, "GET /\r HTTP/1.1\r\nHost: h\r\n\r\n", .{});
    try refuseField(error.bad_request, "X: a\rb");
    try refuseField(error.bad_request, "X: a\r");
    inline for (.{
        "5\nhello\r\n0\r\n\r\n", "5;a\nhello\r\n0\r\n\r\n",       "5;a\rb\r\nhello\r\n0\r\n\r\n",
        "5\r\nhello\n0\r\n\r\n", "5\r\nhello\r0\r\n\r\n",         "5\r\nhello\r\n0\n\r\n",
        "5\r\nhelloXX0\r\n\r\n", "5\r\nhello\rX0\r\n\r\n",        "5\r\nhelloX\n0\r\n\r\n",
        "5\r\nhello\r\n0\r\n\n", "5\r\nhello\r\n0\r\nA: b\n\r\n",
    }) |body| try refuse(error.bad_request, chunked ++ body, .{});
}

test "refuse a space before the colon and a bad name" {
    try refuseField(error.bad_request, "Content-Length : 5");
    try refuseField(error.bad_request, "X\t: 5");
    try refuseField(error.bad_request, ": 5");
    try refuseField(error.bad_request, "no colon");
    try refuseField(error.bad_request, "a(b: 5");
    try refuseField(error.bad_request, "a\x00b: 5");
}

test "refuse a line fold" {
    try refuseField(error.bad_request, "X: a\r\n b");
    try refuseField(error.bad_request, "X: a\r\n\tb: c");
    try refuse(error.bad_request, "GET / HTTP/1.1\r\n Host: h\r\n\r\n", .{});
    try refuse(error.bad_request, chunked ++ "0\r\nX: a\r\n b: c\r\n\r\n", .{});
}

test "refuse a control in a value" {
    inline for (.{ "a\x00b", "a\x0bb", "a\x7fb" }) |v| try refuseField(error.bad_request, "X: " ++ v);
}

test "refuse a bad Host" {
    try refuse(error.bad_request, "GET / HTTP/1.1\r\n\r\n", .{});
    try refuse(error.bad_request, "GET / HTTP/1.1\r\nHost: a\r\nhost: a\r\n\r\n", .{});
    try refuse(error.bad_request, "GET / HTTP/1.1\r\nHost: a/b\r\n\r\n", .{});
    try refuse(error.bad_request, "GET / HTTP/1.1\r\nHost: u@a\r\n\r\n", .{});
}

test "refuse a bad request line and another version" {
    inline for (.{
        "GET http://x/ HTTP/1.1", "OPTIONS * HTTP/1.1", "CONNECT h:1 HTTP/1.1", "CONNECT /a HTTP/1.1", "GET /  HTTP/1.1",
        "GET / HTTP/1.1 ",        " GET / HTTP/1.1",    "GET\t/ HTTP/1.1",      "G(T / HTTP/1.1",      "GET / http/1.1",
        "GET / HTTP/1.10",        "GET / HTTP/11",      "GET /",                "GET /a b HTTP/1.1",   "GET /#a HTTP/1.1",
        "GET /\xff HTTP/1.1",     "GET /\x01 HTTP/1.1",
    }) |line| try refuse(error.bad_request, line ++ "\r\nHost: h\r\n\r\n", .{});
    inline for (.{ "HTTP/2.0", "HTTP/0.9", "HTTP/1.2" }) |v| {
        try refuse(error.version, "GET / " ++ v ++ "\r\nHost: h\r\n\r\n", .{});
    }
}

test "the limits of the request line, the header block, and the fields" {
    var c: Case = .{};
    // 8 KiB with the CRLF passes, and one byte more does not.
    const a: [32 << 10]u8 = @splat('a');
    const line = "GET / HTTP/1.1\r\n";
    try t.expect(try c.parse("GET /" ++ a[0 .. 8192 - line.len] ++ " HTTP/1.1\r\n", .{}) == .incomplete);
    try t.expectError(error.uri_too_long, c.parse("GET /" ++ a[0 .. 8193 - line.len] ++ " HTTP/1.1\r\n", .{}));
    try t.expectError(error.uri_too_long, c.parse(a[0..8192], .{}));

    const block = "Host: h\r\nX: \r\n\r\n";
    const full = line ++ "Host: h\r\nX: " ++ a[0 .. (32 << 10) - block.len] ++ "\r\n\r\n";
    try t.expectEqual(full.len, (try request(&c, full)).len);
    try t.expectError(error.header_too_large, c.parse(line ++ "Host: h\r\nX: " ++ a[0 .. (32 << 10) + 1 - block.len] ++ "\r\n\r\n", .{}));

    const many = line ++ "Host: h\r\n" ++ repeat("X: 1\r\n", 99);
    try t.expectEqual(100, (try request(&c, many ++ "\r\n")).fields.len);
    try t.expectError(error.header_too_large, c.parse(many ++ "X: 1\r\n\r\n", .{}));

    const get = line ++ "Host: h\r\nX: 1\r\n\r\n";
    try refuse(error.uri_too_long, get, .{ .request_line = line.len - 1 });
    try refuse(error.header_too_large, get, .{ .header_block = get.len - line.len - 1 });
    try refuse(error.header_too_large, get, .{ .headers = 1 });
    // No limit refuses an empty buffer: the bytes decide the error.
    try t.expect(try c.parse("", .{ .request_line = 0 }) == .incomplete);
    var one: [1]http1.Field = undefined;
    var buf = get.*;
    try t.expectError(error.header_too_large, http1.parseRequest(&buf, &one, .{}, .{}));
}

test "a body above its limit is refused before it arrives" {
    var c: Case = .{};
    const head = "POST / HTTP/1.1\r\nHost: h\r\nContent-Length: ";
    try t.expectEqual(1 << 20, (try c.parse(head ++ "1048576\r\n\r\n", .{})).incomplete.need);
    try t.expectError(error.too_large, c.parse(head ++ "1048577\r\n\r\n", .{}));
    try t.expectError(error.too_large, c.parse(head ++ "18446744073709551616\r\n\r\n", .{}));
    try t.expectError(error.too_large, c.parse(chunked ++ "100001\r\n", .{}));
    try refuse(error.too_large, chunked ++ "3\r\nabc\r\n3\r\n", .{ .body = 5 });
}

test "refuse a chunk size that overflows and a bad size" {
    try refuse(error.too_large, chunked ++ "ffffffffffffffff\r\n", .{});
    try refuse(error.too_large, chunked ++ "10000000000000005\r\nhello\r\n0\r\n\r\n", .{});
    // With a size that wraps, the second chunk would pass the limit.
    try refuse(error.too_large, chunked ++ "1\r\na\r\nffffffffffffffff\r\n", .{});
    inline for (.{ "", "g", "0x5", "-1", "+5", " 5", "5 ", "5 5", "5,a", ";a", "5;\x00", "5;a=\x7f" }) |size| {
        try refuse(error.bad_request, chunked ++ size ++ "\r\nhello\r\n0\r\n\r\n", .{});
    }
    try refuse(error.bad_request, chunked ++ "4\r\nhello\r\n0\r\n\r\n", .{});
}

test "the framing of a chunked body has a limit" {
    var c: Case = .{};
    const body = "1;abc\r\na\r\n0\r\nX: 1\r\n\r\n";
    try t.expect(try c.parse(chunked ++ body, .{ .framing = body.len - 1 }) == .request);
    try refuse(error.too_large, chunked ++ body, .{ .framing = body.len - 2 });
    try refuse(error.too_large, chunked ++ "5;" ++ repeat("a", 100), .{ .framing = 64 });
    try refuse(error.too_large, chunked ++ repeat("0", 100), .{ .framing = 64 });
}

/// Checks that a request that arrives in pieces of `step` bytes costs
/// work in proportion to its length.
fn expectLinear(text: []const u8, step: usize) !void {
    var c: Case = .{};
    @memcpy(c.buf[0..text.len], text);
    http1.bytes_read = 0;
    var at: http1.Progress = .{};
    var n: usize = 0;
    while (true) {
        n = @min(text.len, n + step);
        switch (try http1.parseRequest(c.buf[0..n], &c.fields, .{}, at)) {
            .request => break,
            .incomplete => |i| at = i.progress,
        }
        try t.expect(n < text.len);
    }
    try t.expectEqual(text.len, n);
    try t.expect(http1.bytes_read >= text.len / 2 and http1.bytes_read <= 10 * text.len);
}

test "the work is linear for a request in small pieces" {
    inline for (.{ 1, 4, 6, 1000 }) |step| {
        // Small chunks, trailers, a long extension, a chunk after it, a
        // long target, many fields, and a body with a length.
        try expectLinear(chunked ++ repeat("1\r\na\r\n", 5000) ++ "0\r\n\r\n", step);
        try expectLinear(chunked ++ "0\r\n" ++ repeat("a:\r\n", 8000) ++ "\r\n", step);
        try expectLinear(chunked ++ "7d0;" ++ repeat("a", 20000) ++ "\r\n" ++ repeat("b", 2000) ++ "\r\n0\r\n\r\n", step);
        try expectLinear("GET /" ++ repeat("a", 8000) ++ " HTTP/1.1\r\nHost: h\r\n" ++ repeat("X: " ++ "12345678" ++ "\r\n", 90) ++ "\r\n", step);
        try expectLinear("POST / HTTP/1.1\r\nHost: h\r\nX: " ++ repeat("a", 20000) ++ "\r\nContent-Length: 20000\r\n\r\n" ++ repeat("b", 20000), step);
    }
}

test "a wrong progress gives an error" {
    var c: Case = .{};
    const text = chunked ++ "5\r\nhello\r\n0\r\n\r\n";
    @memcpy(c.buf[0..text.len], text);
    const max = std.math.maxInt(usize);
    for ([_]http1.Progress{
        .{ .pos = text.len + 1 },
        .{ .pos = max, .seen = max },
        .{ .pos = 1, .seen = text.len },
        // The end of the text, as the end of a header block or a body.
        .{ .stage = .fields, .pos = text.len - 2 },
        .{ .stage = .length, .pos = chunked.len, .size = 3 },
        .{ .stage = .trailers, .pos = chunked.len - 2 },
        .{ .stage = .chunk_size, .pos = chunked.len, .total = max, .framing = 0 },
        .{ .stage = .chunk_size, .pos = chunked.len, .framing = max },
    }) |at| {
        if (http1.parseRequest(c.buf[0..text.len], &c.fields, .{}, at)) |_| return error.NotRefused else |_| {}
        try t.expectEqualStrings(text, c.buf[0..text.len]);
    }
    try t.expectError(error.bad_progress, http1.parseRequest(c.buf[0..text.len], &c.fields, .{}, .{ .stage = .length, .pos = chunked.len, .size = 3 }));
    const wait = (try http1.parseRequest(c.buf[0..text.len], &c.fields, .{}, .{ .stage = .chunk_data, .pos = 9, .size = max })).incomplete;
    try t.expect(wait.need > text.len);
}

test "Expect: 100-continue" {
    var c: Case = .{};
    const head = "POST / HTTP/1.1\r\nHost: h\r\nExpect: 100-Continue\r\n";
    try t.expect(!(try c.parse(head, .{})).incomplete.expect_continue);
    const wait = (try c.parse(head ++ "Content-Length: 2\r\n\r\n", .{})).incomplete;
    try t.expect(wait.expect_continue);
    try t.expectEqual(2, wait.need);
    // The flag stays set in the next call.
    const next = head ++ "Content-Length: 2\r\n\r\na";
    @memcpy(c.buf[0..next.len], next);
    try t.expect((try http1.parseRequest(c.buf[0..next.len], &c.fields, .{}, wait.progress)).incomplete.expect_continue);
    try t.expect((try request(&c, head ++ "Content-Length: 2\r\n\r\nab")).expect_continue);
    try t.expect((try c.parse(head ++ "Transfer-Encoding: chunked\r\n\r\n", .{})).incomplete.expect_continue);
    // A request with no body and an HTTP/1.0 request do not wait.
    try t.expect(!(try request(&c, head ++ "\r\n")).expect_continue);
    try t.expect(!(try request(&c, "POST / HTTP/1.0\r\nExpect: 100-continue\r\nContent-Length: 1\r\n\r\na")).expect_continue);
}

test "the status of each error" {
    try t.expectEqual(400, http1.errorStatus(error.bad_request));
    try t.expectEqual(413, http1.errorStatus(error.too_large));
    try t.expectEqual(414, http1.errorStatus(error.uri_too_long));
    try t.expectEqual(431, http1.errorStatus(error.header_too_large));
    try t.expectEqual(500, http1.errorStatus(error.bad_progress));
    try t.expectEqual(505, http1.errorStatus(error.version));
}

fn expectResponse(want: []const u8, r: http1.Response) !void {
    var buf: [512]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try http1.writeResponse(&w, r);
    try t.expectEqualStrings(want, w.buffered());
}

test "a response" {
    const fields = [_]http1.Field{ .{ .name = "x-a", .value = "1" }, .{ .name = "x-b", .value = "" } };
    try expectResponse("HTTP/1.1 200 OK\r\ncontent-length: 5\r\nx-a: 1\r\nx-b: \r\n\r\nhello", .{ .fields = &fields, .body = "hello" });
    try expectResponse("HTTP/1.1 404 Not Found\r\ncontent-length: 0\r\ndate: Sun, 06 Nov 1994 08:49:37 GMT\r\n\r\n", .{ .status = 404, .date = 784111777 });
    try expectResponse("HTTP/1.1 299 \r\ncontent-length: 0\r\ndate: Thu, 01 Jan 1970 00:00:00 GMT\r\n\r\n", .{ .status = 299, .date = 0 });
    try expectResponse("HTTP/1.1 200 OK\r\ncontent-length: 0\r\ndate: Fri, 31 Dec 9999 23:59:59 GMT\r\n\r\n", .{ .date = std.math.maxInt(u64) });
    try expectResponse("HTTP/1.1 200 OK\r\ncontent-length: 0\r\nDate: x\r\n\r\n", .{ .date = 0, .fields = &.{.{ .name = "Date", .value = "x" }} });
    try expectResponse("HTTP/1.1 200 OK\r\ncontent-length: 5\r\n\r\n", .{ .body = "hello", .head = true });
    try expectResponse("HTTP/1.1 204 No Content\r\n\r\n", .{ .status = 204, .body = "hello" });
    try expectResponse("HTTP/1.1 205 Reset Content\r\ncontent-length: 0\r\n\r\n", .{ .status = 205, .body = "hello" });
    try expectResponse("HTTP/1.1 304 Not Modified\r\n\r\n", .{ .status = 304 });
    try expectResponse("HTTP/1.1 100 Continue\r\n\r\n", .{ .status = 100 });
}

test "refuse a field that splits a response, with no byte written" {
    var buf: [512]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    for ([_]http1.Field{
        .{ .name = "x", .value = "a\r\nSet-Cookie: x" }, .{ .name = "x", .value = "a\nb" },
        .{ .name = "x", .value = "a\rb" },               .{ .name = "x", .value = "a\x00b" },
        .{ .name = "x\r\ny", .value = "a" },             .{ .name = "x\x00", .value = "a" },
        .{ .name = "x y", .value = "a" },                .{ .name = "", .value = "a" },
        .{ .name = "Content-Length", .value = "3" },     .{ .name = "transfer-encoding", .value = "chunked" },
    }) |bad| {
        try t.expectError(error.bad_header, http1.writeResponse(&w, .{ .fields = &.{ .{ .name = "ok", .value = "1" }, bad } }));
    }
    try t.expectError(error.bad_status, http1.writeResponse(&w, .{ .status = 99 }));
    try t.expectError(error.bad_status, http1.writeResponse(&w, .{ .status = 600 }));
    try t.expectEqual(0, w.end);
}

test "fuzz: one piece and split input agree" {
    var prng = std.Random.DefaultPrng.init(1393);
    var stats: fuzz.Stats = .{};
    for (0..3000) |_| try fuzz.round(prng.random(), &stats);
    // The rounds reach each kind of result.
    try t.expect(stats.requests > 300 and stats.incomplete > 100);
    for (stats.errors) |n| try t.expect(n > 10);
}
