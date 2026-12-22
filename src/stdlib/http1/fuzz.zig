//! The fuzz run of `server.zig`.
//!
//!   zig build http1-fuzz -- --seconds N [--seed S]
//!
//! Each round makes a request from good and bad parts, changes some of
//! its bytes in half of the rounds, and picks random limits. It parses
//! the request in one piece, then from prefixes that grow by random
//! steps, with the progress of the last call or, in half of the rounds,
//! with none. The first prefix with a result other than `incomplete` must
//! give the result of the one piece. A request that no change touched
//! and that passes must have the body that the round put in it. The
//! round also checks each limit, gives the parser a random progress, which
//! must never give another request, and writes a response with random
//! fields. The parser has no allocator, so the limits of the buffers are
//! its only memory. ReleaseSafe checks each bound and each integer.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const http1 = @import("server.zig");
const Random = std.Random;

/// The counts of the results of the one-piece parses.
pub const Stats = struct {
    requests: usize = 0,
    incomplete: usize = 0,
    /// In the order of `kinds`.
    errors: [kinds.len]usize = @splat(0),

    pub const kinds = [_]http1.ParseError{ error.bad_request, error.version, error.too_large, error.uri_too_long, error.header_too_large };
};

fn pick(r: Random, comptime good: []const []const u8, comptime bad: []const []const u8) []const u8 {
    if (r.uintLessThan(u8, 30) == 0) return bad[r.uintLessThan(usize, bad.len)];
    return good[r.uintLessThan(usize, good.len)];
}

/// Writes a request to `w` and its body to `body`.
fn make(r: Random, w: *std.Io.Writer, body: *std.Io.Writer) !void {
    if (r.uintLessThan(u8, 8) == 0) try w.writeAll("\r\n");
    try w.writeAll(pick(r, &.{ "GET", "POST", "M-SEARCH" }, &.{ "", "G T", "\r\n", "G\x00" }));
    try w.writeAll(" ");
    try w.writeAll(pick(r, &.{ "/", "/a?b=c", "/%00/very/long/path/of/a/request" }, &.{ "*", "http://x/", "/a b", "/\x7f" }));
    try w.writeAll(" ");
    try w.writeAll(pick(r, &.{ "HTTP/1.1", "HTTP/1.1", "HTTP/1.0" }, &.{ "HTTP/2.0", "HTTP/3.0", "HTTP/1.1 ", "http/1.1" }));
    try w.writeAll(pick(r, &.{"\r\n"}, &.{ "\n", "\r", "\r\r\n" }));
    try w.writeAll(pick(r, &.{"Host: h\r\n"}, &.{ "", "Host: h\r\nHost: h\r\n", "Host: a b\r\n" }));
    for (0..r.uintLessThan(usize, 6)) |_| {
        try w.writeAll(pick(r, &.{ "X-A: b\r\n", "Expect: 100-continue\r\n", "accept:\t*/*\t\r\n", "E:\r\n" }, &.{ " fold\r\n", "X : a\r\n", "X: a\n", "X: \r\r\n", ":\r\n", "\r\n" }));
    }
    var data: [64]u8 = undefined;
    r.bytes(&data);
    switch (r.uintLessThan(u8, 3)) {
        0 => {},
        1 => {
            const n = r.uintLessThan(usize, data.len);
            try w.print("Content-Length: {d}\r\n", .{n});
            try w.writeAll(pick(r, &.{""}, &.{ "Content-Length: 7\r\n", "Transfer-Encoding: chunked\r\n", "Content-Length: 99999999999999999999999\r\n" }));
            try body.writeAll(data[0..n]);
            try w.writeAll("\r\n");
            try w.writeAll(data[0..n]);
            return;
        },
        else => {
            try w.writeAll(pick(r, &.{"Transfer-Encoding: chunked\r\n\r\n"}, &.{ "Transfer-Encoding: gzip\r\n\r\n", "Transfer-Encoding: chunked\r\nTransfer-Encoding: chunked\r\n\r\n" }));
            for (0..r.uintLessThan(usize, 5)) |_| {
                const n = 1 + r.uintLessThan(usize, 20);
                try w.print("{x}", .{n});
                try w.writeAll(pick(r, &.{ "", ";a=b", " ;c" }, &.{ " ", "\t", ";\x00", "00000000000000000" }));
                try w.writeAll(pick(r, &.{"\r\n"}, &.{ "\n", "\r" }));
                try body.writeAll(data[0..n]);
                try w.writeAll(data[0..n]);
                try w.writeAll(pick(r, &.{"\r\n"}, &.{ "\n", "\r", "" }));
            }
            try w.writeAll("0\r\n");
            try w.writeAll(pick(r, &.{ "", "T: 1\r\n" }, &.{ " T: 1\r\n", "T : 1\r\n" }));
        },
    }
    try w.writeAll("\r\n");
}

/// Half of the limits are those of `Limits`, and half are small.
fn limitsOf(r: Random) http1.Limits {
    var l: http1.Limits = .{};
    inline for (.{ "request_line", "header_block", "headers", "body", "framing" }) |name| {
        if (r.uintLessThan(u8, 8) == 0) @field(l, name) = r.uintLessThan(usize, 80);
    }
    return l;
}

fn expect(ok: bool) !void {
    if (!ok) return error.FuzzFailed;
}

fn sameRequest(a: http1.Request, b: http1.Request) !void {
    const eql = std.mem.eql;
    try expect(eql(u8, a.method, b.method) and eql(u8, a.target, b.target) and a.minor == b.minor);
    try expect(eql(u8, a.body, b.body) and a.len == b.len and a.expect_continue == b.expect_continue);
    try expect(a.fields.len == b.fields.len);
    for (a.fields, b.fields) |x, y| try expect(eql(u8, x.name, y.name) and eql(u8, x.value, y.value));
}

pub fn round(r: Random, stats: *Stats) !void {
    var text_buf: [2048]u8 = undefined;
    var body_buf: [2048]u8 = undefined;
    var tw: std.Io.Writer = .fixed(&text_buf);
    var bw: std.Io.Writer = .fixed(&body_buf);
    try make(r, &tw, &bw);
    // The start of the next request.
    if (r.boolean()) try tw.writeAll("GET / HT");
    var text = tw.buffered();
    const changed = r.boolean();
    if (changed) {
        for (0..r.uintLessThan(usize, 4)) |_| {
            const at = r.uintLessThan(usize, text.len);
            text[at] = if (r.boolean()) r.int(u8) else "\r\n :;,0\x00"[r.uintLessThan(usize, 8)];
        }
        if (r.uintLessThan(u8, 4) == 0) text = text[0..r.uintLessThan(usize, text.len + 1)];
    }
    const limits = limitsOf(r);

    var one_buf: [2048]u8 = undefined;
    @memcpy(one_buf[0..text.len], text);
    var one_fields: [100]http1.Field = undefined;
    const one = http1.parseRequest(one_buf[0..text.len], &one_fields, limits, .{});
    if (one) |x| switch (x) {
        .request => |q| {
            stats.requests += 1;
            try expect(q.len <= text.len and q.len <= limits.maxBytes());
            try expect(q.body.len <= limits.body and q.fields.len <= limits.headers);
            try expect(std.mem.eql(u8, one_buf[q.len..text.len], text[q.len..]));
        },
        .incomplete => stats.incomplete += 1,
    } else |e| {
        for (Stats.kinds, &stats.errors) |k, *n| n.* += @intFromBool(k == e);
    }

    var buf: [2048]u8 = undefined;
    var fields: [100]http1.Field = undefined;
    var n: usize = 0;
    const step = 1 + r.uintLessThan(usize, 40);
    // The least length at which the result can come.
    var least: usize = 0;
    var at: http1.Progress = .{};
    const keep = r.boolean();
    while (true) {
        @memcpy(buf[0..n], text[0..n]);
        if (http1.parseRequest(buf[0..n], &fields, limits, at)) |x| switch (x) {
            .request => |q| {
                try expect(n >= least);
                try sameRequest((try one).request, q);
                break;
            },
            .incomplete => |i| {
                try expect(i.need >= 1 and n +| i.need <= limits.maxBytes());
                try expect(std.mem.eql(u8, buf[0..n], text[0..n]));
                if (keep) at = i.progress;
                least = @max(least, n + i.need);
                if (n == text.len) {
                    try expect((try one).incomplete.need == i.need);
                    break;
                }
            },
        } else |e| {
            if (one) |_| return error.FuzzFailed else |x| try expect(x == e);
            break;
        }
        n = @min(text.len, n + 1 + r.uintLessThan(usize, step));
    }

    // A request ends at `len`, and at no byte before it.
    // A progress of another request.
    var wrong: http1.Progress = .{ .stage = r.enumValue(@FieldType(http1.Progress, "stage")), .expect = r.boolean() };
    inline for (.{ "pos", "seen", "fields", "body", "size", "total", "framing" }) |name| {
        @field(wrong, name) = switch (r.uintLessThan(u8, 8)) {
            0 => r.int(usize),
            1...4 => r.uintLessThan(usize, text.len + 2),
            else => 0,
        };
    }
    @memcpy(buf[0..text.len], text);
    if (http1.parseRequest(buf[0..text.len], &fields, limits, wrong)) |x| {
        if (x == .request) try sameRequest((try one).request, x.request);
    } else |_| {}

    const res = one catch return response(r);
    if (res == .request) {
        const len = res.request.len;
        @memcpy(buf[0..len], text[0..len]);
        try expect(try http1.parseRequest(buf[0 .. len - 1], &fields, limits, .{}) == .incomplete);
        const q = (try http1.parseRequest(buf[0..len], &fields, limits, .{})).request;
        try sameRequest(res.request, q);
        // A bad part that passes, such as an empty line in the fields,
        // ends the request before its body.
        if (!changed and q.body.len > 0) try expect(std.mem.eql(u8, q.body, bw.buffered()));
    }
    try response(r);
}

/// Writes a response with random fields. It is refused, or it has one
/// line for each field.
fn response(r: Random) !void {
    var bytes: [6][4]u8 = undefined;
    var fields: [3]http1.Field = undefined;
    for (&fields, 0..) |*f, i| {
        for (bytes[i * 2 ..][0..2]) |*s| for (s) |*c| {
            c.* = if (r.uintLessThan(u8, 60) == 0) r.int(u8) else 'a' + r.uintLessThan(u8, 26);
        };
        f.* = .{ .name = &bytes[i * 2], .value = &bytes[i * 2 + 1] };
    }
    var buf: [256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    http1.writeResponse(&w, .{ .fields = &fields }) catch |e| return expect(e == error.bad_header and w.end == 0);
    const out = w.buffered();
    try expect(std.mem.count(u8, out, "\r\n") == 2 + fields.len + 1);
    try expect(std.mem.count(u8, out, "\n") == std.mem.count(u8, out, "\r\n"));
    try expect(std.mem.count(u8, out, "\r") == std.mem.count(u8, out, "\r\n"));
}

fn nowNs() u64 {
    var ts: std.os.linux.timespec = undefined;
    _ = std.os.linux.clock_gettime(.MONOTONIC, &ts);
    return @as(u64, @intCast(ts.sec)) * std.time.ns_per_s + @as(u64, @intCast(ts.nsec));
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var seconds: u64 = 10;
    var seed: u64 = 1;
    var i: usize = 1;
    while (i + 1 < args.len) : (i += 2) {
        if (std.mem.eql(u8, args[i], "--seconds")) seconds = try std.fmt.parseInt(u64, args[i + 1], 10) else if (std.mem.eql(u8, args[i], "--seed")) seed = try std.fmt.parseInt(u64, args[i + 1], 10) else return error.BadOption;
    }
    var prng = std.Random.DefaultPrng.init(seed);
    var stats: Stats = .{};
    var rounds: usize = 0;
    const end = nowNs() + seconds * std.time.ns_per_s;
    while (nowNs() < end) : (rounds += 1000) {
        for (0..1000) |_| try round(prng.random(), &stats);
    }
    std.debug.print("http1 fuzz: {d} rounds, {d} requests, {d} incomplete, errors {any}, seed {d}, no failure\n", .{ rounds, stats.requests, stats.incomplete, stats.errors, seed });
}
