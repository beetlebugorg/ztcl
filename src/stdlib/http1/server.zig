//! The server side of HTTP/1.1 on bytes, with no transport and no
//! allocator: `parseRequest` reads one request from a buffer, and
//! `writeResponse` writes one response.
//!
//! `parseRequest` scans the buffer from left to right and stops at the
//! first line or byte that breaks a rule or a limit. It keeps no state:
//! when the request is not complete it returns `incomplete` with a count
//! of bytes and a `Progress`, and the caller calls it again with a longer
//! buffer and that progress. The next call does not read the earlier
//! lines and chunks again, so the work stays linear for a client that
//! sends a byte at a time, and the result does not depend on how the
//! bytes arrive. When a call with a progress reaches the end, the parser
//! checks the request from the start one time more, so a wrong progress
//! never gives a request. Each search for the end of a line stops at the
//! limit of that line. The names and the values are slices of the
//! buffer. A chunked body is checked to its end first, and then its data
//! moves together in the buffer.
//!
//! The rules, with the section of RFC 9112 (or RFC 9110) for each:
//!
//!   - A line ends with CRLF. A bare LF or a bare CR is `bad_request`
//!     (2.2). One empty line before the request line is dropped (2.2).
//!   - The method is a token (3.1). The target starts with "/" (3.2.1)
//!     and has no white space, control, "#", or byte above 0x7e. One
//!     space is between the parts (3). CONNECT is refused, because its
//!     target is never a path (3.2.3).
//!   - The version is HTTP/1.1 or HTTP/1.0. Another one is `version`
//!     (2.3).
//!   - A field name is a token, with no white space before the colon
//!     (5.1). A line that starts with white space, as an obsolete line
//!     fold does, is `bad_request` (2.2, 5.2). A value has no control
//!     but the tab (RFC 9110, 5.5).
//!   - A request has at most one Host, with a valid value, and an
//!     HTTP/1.1 request has one (3.2).
//!   - The body is Content-Length bytes (6.2) or chunked (7.1). Both in
//!     one request, two different lengths, a length that is not a
//!     number, a transfer coding other than one `chunked`, and a
//!     transfer coding in HTTP/1.0 are `bad_request` (6.1, 6.3).
//!   - Chunk extensions and trailers are read and dropped (7.1.1,
//!     7.1.2). A length past 64 bits is above each limit (7.1; RFC
//!     9110, 8.6).
//!   - A body above its limit is `too_large` before the parser reads it.
//!   - `Expect: 100-continue` sets a flag (RFC 9110, 10.1.1).
//!
//! `writeResponse` checks each field before it writes a byte. A name
//! that is not a token, a value with CR, LF, NUL, or another control,
//! and a field that sets the framing are `bad_header`, so a script
//! cannot split a response (11.1; RFC 9110, 5.5).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const ascii = std.ascii;

/// The limits of a request, in bytes. A caller can lower each one.
pub const Limits = struct {
    /// The request line with its CRLF.
    request_line: usize = 8 << 10,
    /// The field lines with their CRLFs, and the empty line.
    header_block: usize = 32 << 10,
    /// The count of fields. The length of the `fields` argument of
    /// `parseRequest` is a limit too.
    headers: usize = 100,
    /// The body with no framing.
    body: usize = 1 << 20,
    /// The framing of a chunked body: the size lines, the extensions,
    /// the CRLFs, and the trailers. It bounds the buffer of a client
    /// that sends chunks of one byte.
    framing: usize = 256 << 10,

    /// The longest request within the limits: a buffer of this size is
    /// never too small.
    pub fn maxBytes(l: Limits) usize {
        return 2 +| l.request_line +| l.header_block +| l.body +| l.framing;
    }
};

pub const ParseError = error{
    bad_request,
    version,
    too_large,
    uri_too_long,
    header_too_large,
    /// The `Progress` is not one of this buffer: a mistake of the caller.
    bad_progress,
};

/// The status code of the response to a request with the error `e`. The
/// server closes the connection after it.
pub fn errorStatus(e: ParseError) u16 {
    return switch (e) {
        error.bad_request => 400,
        error.too_large => 413,
        error.uri_too_long => 414,
        error.header_too_large => 431,
        error.bad_progress => 500,
        error.version => 505,
    };
}

pub const Field = struct { name: []const u8, value: []const u8 };

pub const Request = struct {
    method: []const u8,
    /// The path and the query, as the client sent them.
    target: []const u8,
    /// The minor version: 1 for HTTP/1.1 and 0 for HTTP/1.0.
    minor: u1,
    fields: []const Field,
    body: []const u8,
    /// The request has `Expect: 100-continue` and a body.
    expect_continue: bool,
    /// The bytes of the request in the buffer. The next request starts
    /// after them.
    len: usize,

    /// The value of the first field `name`, in any case.
    pub fn get(r: Request, name: []const u8) ?[]const u8 {
        for (r.fields) |f| if (ascii.eqlIgnoreCase(f.name, name)) return f.value;
        return null;
    }
};

pub const Result = union(enum) {
    request: Request,
    incomplete: struct {
        /// The request needs at least this count of bytes more.
        need: usize,
        /// The header block is complete, and the client can wait for
        /// `100 Continue` before it sends the body. Each `incomplete`
        /// of the body has the flag. The server sends the 100 only one
        /// time for a request.
        expect_continue: bool,
        /// The argument of the next call.
        progress: Progress,
    },
};

/// The place where the next call continues. It has offsets and no
/// slices, so the caller can move the buffer. The first call for a
/// request has the default.
pub const Progress = struct {
    stage: enum { request_line, fields, length, chunk_size, chunk_data, trailers } = .request_line,
    /// The start of the line or of the data that is not complete.
    pos: usize = 0,
    /// The bytes after `pos` that have no line end.
    seen: usize = 0,
    /// The start of the field lines.
    fields: usize = 0,
    /// The start of the body.
    body: usize = 0,
    /// The size of the body, or of the chunk at `pos`.
    size: usize = 0,
    /// The data and the framing of the chunks up to `pos`.
    total: usize = 0,
    framing: usize = 0,
    expect: bool = false,
};

/// The count of bytes that the parser read, for the test of its work.
pub var bytes_read: if (builtin.is_test) usize else void = if (builtin.is_test) 0 else {};

fn countRead(n: usize) void {
    if (builtin.is_test) bytes_read += n;
}

/// Reads the request at the start of `buf`. `from` is `.{}`, or the
/// progress of the last call on the same bytes with fewer of them. The
/// slices of the result point into `buf` and `fields`. Only a complete
/// chunked request changes `buf`: its body moves over its framing, so
/// parse it once.
pub fn parseRequest(buf: []u8, fields: []Field, limits: Limits, from: Progress) ParseError!Result {
    if (from.pos > buf.len or from.seen > buf.len - from.pos) return error.bad_progress;
    var p: Parser = .{ .buf = buf, .fields = fields, .limits = limits, .at = from };
    p.run() catch |e| switch (e) {
        error.incomplete => return .{ .incomplete = .{ .need = p.need, .expect_continue = p.at.expect, .progress = p.at } },
        else => |x| return x,
    };
    if (!std.meta.eql(from, Progress{})) {
        const end = p.at.pos;
        p.at = .{};
        p.run() catch return error.bad_progress;
        if (p.at.pos != end) return error.bad_progress;
    }
    return .{ .request = p.finish() };
}

const Parser = struct {
    buf: []u8,
    fields: []Field,
    limits: Limits,
    at: Progress,
    need: usize = 0,
    /// The fields of the request, from `head`.
    req: Request = undefined,
    chunked: bool = false,

    const Error = ParseError || error{incomplete};

    fn more(p: *Parser, n: usize) error{incomplete} {
        p.need = n;
        return error.incomplete;
    }

    /// The next line with no CRLF. The line with its CRLF has at most
    /// `max` bytes, else the error is `long`.
    fn line(p: *Parser, max: usize, long: ParseError) Error![]const u8 {
        const rest = p.buf[p.at.pos..];
        const window = rest[0..@min(rest.len, max)];
        const old = @min(p.at.seen, window.len);
        const n = std.mem.indexOfScalarPos(u8, window, old, '\n') orelse {
            countRead(window.len - old);
            if (rest.len >= max) return long;
            p.at.seen = window.len;
            return p.more(1);
        };
        countRead(2 * n - old + 1);
        if (n == 0 or std.mem.indexOfScalar(u8, rest[0..n], '\r') != n - 1) return error.bad_request;
        p.at.pos += n + 1;
        p.at.seen = 0;
        return rest[0 .. n - 1];
    }

    /// Checks the request from `p.at` to its end, with no change of the
    /// buffer. `p.at.pos` is then the end.
    fn run(p: *Parser) Error!void {
        const at = &p.at;
        while (true) switch (at.stage) {
            .request_line => {
                if (p.buf.len == 0) return p.more(1);
                if (at.pos == 0 and p.buf[0] == '\r') {
                    if (p.buf.len == 1) return p.more(1);
                    if (p.buf[1] == '\n') at.* = .{ .pos = 2 };
                }
                _ = try requestLine(try p.line(p.limits.request_line, error.uri_too_long));
                at.fields = at.pos;
                at.stage = .fields;
            },
            .fields => {
                const text = try p.line(p.limits.header_block -| (at.pos -| at.fields), error.header_too_large);
                if (text.len > 0) {
                    _ = try field(text);
                    continue;
                }
                const size = try p.head();
                at.body = at.pos;
                at.expect = p.req.expect_continue;
                at.size = size;
                at.stage = if (p.chunked) .chunk_size else .length;
            },
            .length => {
                const have = p.buf.len - at.pos;
                if (have < at.size) return p.more(at.size - have);
                at.pos += at.size;
                return;
            },
            .chunk_size => {
                const start = at.pos;
                const size = try chunkSize(try p.line(p.limits.framing -| at.framing, error.too_large));
                at.framing += at.pos - start;
                if (size == 0) {
                    at.stage = .trailers;
                    continue;
                }
                if (size > p.limits.body -| at.total or p.limits.framing - at.framing < 2) return error.too_large;
                at.framing += 2;
                at.size = @intCast(size);
                at.total += at.size;
                at.stage = .chunk_data;
            },
            .chunk_data => {
                const rest = p.buf[at.pos..];
                if (rest.len > at.size and rest[at.size] != '\r') return error.bad_request;
                if (rest.len -| at.size < 2) return p.more(at.size - @min(rest.len, at.size) +| 2 - (rest.len -| at.size));
                if (rest[at.size + 1] != '\n') return error.bad_request;
                at.pos += at.size + 2;
                at.stage = .chunk_size;
            },
            .trailers => {
                const start = at.pos;
                const text = try p.line(p.limits.framing -| at.framing, error.too_large);
                at.framing += at.pos - start;
                if (text.len == 0) return;
                _ = try field(text);
            },
        };
    }

    /// Reads the complete head, which ends at `p.at.pos`, into `p.req`.
    /// Gives the length of a body that is not chunked.
    fn head(p: *Parser) ParseError!usize {
        const start: usize = if (std.mem.startsWith(u8, p.buf, "\r\n")) 2 else 0;
        countRead(p.at.pos);
        var lines = std.mem.splitSequence(u8, p.buf[start..p.at.pos], "\r\n");
        p.req = try requestLine(lines.first());
        const minor = p.req.minor;

        var count: usize = 0;
        var host = false;
        var expect = false;
        var chunked = false;
        var length: ?u64 = null;
        while (lines.next()) |text| {
            if (text.len == 0) break;
            const f = try field(text);
            if (count >= @min(p.fields.len, p.limits.headers)) return error.header_too_large;
            p.fields[count] = f;
            count += 1;
            if (ascii.eqlIgnoreCase(f.name, "host")) {
                if (host or !isHost(f.value)) return error.bad_request;
                host = true;
            } else if (ascii.eqlIgnoreCase(f.name, "content-length")) {
                // One value, or a list of equal values (RFC 9112, 6.3).
                var it = std.mem.splitScalar(u8, f.value, ',');
                while (it.next()) |part| {
                    const n = try number(std.mem.trim(u8, part, " \t"), 10);
                    if (length) |old| if (old != n) return error.bad_request;
                    length = n;
                }
            } else if (ascii.eqlIgnoreCase(f.name, "transfer-encoding")) {
                if (chunked or minor == 0 or !ascii.eqlIgnoreCase(f.value, "chunked")) return error.bad_request;
                chunked = true;
            } else if (ascii.eqlIgnoreCase(f.name, "expect")) {
                var it = std.mem.splitScalar(u8, f.value, ',');
                while (it.next()) |part| {
                    if (ascii.eqlIgnoreCase(std.mem.trim(u8, part, " \t"), "100-continue")) expect = true;
                }
            }
        }
        if (lines.rest().len > 0) return error.bad_progress;
        if (minor == 1 and !host) return error.bad_request;
        if (chunked and length != null) return error.bad_request;
        const size = length orelse 0;
        if (size > p.limits.body) return error.too_large;
        p.req.fields = p.fields[0..count];
        p.req.expect_continue = expect and minor == 1 and (chunked or size > 0);
        p.chunked = chunked;
        return @intCast(size);
    }

    /// The request, after a `run` from its start. It moves the data of
    /// the chunks to the start of the body.
    fn finish(p: *Parser) Request {
        var r = p.req;
        r.len = p.at.pos;
        if (!p.chunked) {
            r.body = p.buf[p.at.body..p.at.pos];
            return r;
        }
        countRead(p.at.pos - p.at.body);
        var from = p.at.body;
        var out = p.at.body;
        while (out - p.at.body < p.at.total) {
            const end = std.mem.indexOfScalarPos(u8, p.buf, from, '\n').?;
            const size: usize = @intCast(chunkSize(p.buf[from .. end - 1]) catch unreachable);
            @memmove(p.buf[out..][0..size], p.buf[end + 1 ..][0..size]);
            out += size;
            from = end + 1 + size + 2;
        }
        r.body = p.buf[p.at.body..out];
        return r;
    }
};

/// A request with the method, the target, and the version of `text`.
fn requestLine(text: []const u8) error{ bad_request, version }!Request {
    var parts = std.mem.splitScalar(u8, text, ' ');
    const method = parts.first();
    const target = parts.next() orelse return error.bad_request;
    const version = parts.next() orelse return error.bad_request;
    if (parts.next() != null or !isToken(method)) return error.bad_request;
    // The target of CONNECT is a host and a port (RFC 9112, 3.2.3).
    if (std.mem.eql(u8, method, "CONNECT")) return error.bad_request;
    if (target.len == 0 or target[0] != '/') return error.bad_request;
    for (target) |c| if (!ascii.isPrint(c) or c == '#') return error.bad_request;
    if (version.len != 8 or !std.mem.startsWith(u8, version, "HTTP/") or version[6] != '.' or
        !ascii.isDigit(version[5]) or !ascii.isDigit(version[7])) return error.bad_request;
    if (version[5] != '1' or version[7] > '1') return error.version;
    return .{
        .method = method,
        .target = target,
        .minor = @intCast(version[7] - '0'),
        .fields = &.{},
        .body = "",
        .expect_continue = false,
        .len = 0,
    };
}

/// The size of a size line of a chunk. The extensions have no control
/// but the tab, and are dropped.
fn chunkSize(text: []const u8) error{bad_request}!u64 {
    var n: usize = 0;
    while (n < text.len and ascii.isHex(text[n])) n += 1;
    const ext = text[n..];
    if (ext.len > 0 and (!isValue(ext) or std.mem.trimStart(u8, ext, " \t").len == 0 or
        std.mem.trimStart(u8, ext, " \t")[0] != ';')) return error.bad_request;
    return number(text[0..n], 16);
}

/// The value of a string of one digit or more. A value past 64 bits is
/// the largest u64.
fn number(text: []const u8, base: u8) error{bad_request}!u64 {
    if (text.len == 0) return error.bad_request;
    var n: u64 = 0;
    for (text) |c| n = n *| base +| (std.fmt.charToDigit(c, base) catch return error.bad_request);
    return n;
}

fn field(text: []const u8) error{bad_request}!Field {
    const colon = std.mem.indexOfScalar(u8, text, ':') orelse return error.bad_request;
    const value = std.mem.trim(u8, text[colon + 1 ..], " \t");
    if (!isToken(text[0..colon]) or !isValue(value)) return error.bad_request;
    return .{ .name = text[0..colon], .value = value };
}

/// A token of RFC 9110, 5.6.2.
fn isToken(s: []const u8) bool {
    for (s) |c| if (!ascii.isAlphanumeric(c) and std.mem.indexOfScalar(u8, "!#$%&'*+-.^_`|~", c) == null) return false;
    return s.len > 0;
}

/// The bytes of a field value of RFC 9110, 5.5.
fn isValue(s: []const u8) bool {
    for (s) |c| if (ascii.isControl(c) and c != '\t') return false;
    return true;
}

/// The bytes of a host and a port (RFC 9110, 7.2; RFC 3986, 3.2.2). An
/// empty value is valid.
fn isHost(s: []const u8) bool {
    for (s) |c| if (!ascii.isAlphanumeric(c) and std.mem.indexOfScalar(u8, "-._~!$&'()*+,;=%:[]", c) == null) return false;
    return true;
}

pub const Response = struct {
    status: u16 = 200,
    fields: []const Field = &.{},
    body: []const u8 = "",
    /// The time of the field `date`, in seconds since 1970. With null,
    /// and when `fields` has a `date`, the writer adds none.
    date: ?u64 = null,
    /// The response to a HEAD request: the length of the body, and no
    /// body.
    head: bool = false,
};

pub const WriteError = error{ bad_header, bad_status, WriteFailed };

/// Writes a response. On `bad_header` and `bad_status` it wrote no byte.
/// A status 1xx, 204, or 304 has no body (RFC 9112, 6.3), so the writer
/// sends neither `body` nor a content-length for it. A status 205 has a
/// content-length of 0 and no body (RFC 9110, 15.3.6).
pub fn writeResponse(w: *std.Io.Writer, r: Response) WriteError!void {
    if (r.status < 100 or r.status > 599) return error.bad_status;
    var date = r.date;
    for (r.fields) |f| {
        if (!isToken(f.name) or !isValue(f.value)) return error.bad_header;
        if (ascii.eqlIgnoreCase(f.name, "content-length") or
            ascii.eqlIgnoreCase(f.name, "transfer-encoding")) return error.bad_header;
        if (ascii.eqlIgnoreCase(f.name, "date")) date = null;
    }
    const phrase = @as(std.http.Status, @fromBackingInt(@intCast(r.status))).phrase() orelse "";
    try w.print("HTTP/1.1 {d} {s}\r\n", .{ r.status, phrase });
    const has_body = r.status >= 200 and r.status != 204 and r.status != 304;
    const body = if (r.status == 205) "" else r.body;
    if (has_body) try w.print("content-length: {d}\r\n", .{body.len});
    if (date) |t| try writeDate(w, t);
    for (r.fields) |f| try w.print("{s}: {s}\r\n", .{ f.name, f.value });
    try w.writeAll("\r\n");
    if (has_body and !r.head) try w.writeAll(body);
}

/// The field `date` in the form IMF-fixdate (RFC 9110, 5.6.7). The form
/// ends with the year 9999.
fn writeDate(w: *std.Io.Writer, seconds: u64) error{WriteFailed}!void {
    const t: std.time.epoch.EpochSeconds = .{ .secs = @min(seconds, 253402300799) };
    const day = t.getEpochDay();
    const year = day.calculateYearDay();
    const month = year.calculateMonthDay();
    const clock = t.getDaySeconds();
    // 1970-01-01 is a Thursday.
    const names = [_][]const u8{ "Thu", "Fri", "Sat", "Sun", "Mon", "Tue", "Wed" };
    const months = [_][]const u8{ "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" };
    try w.print("date: {s}, {d:0>2} {s} {d:0>4} {d:0>2}:{d:0>2}:{d:0>2} GMT\r\n", .{
        names[day.day % 7],      month.day_index + 1,        months[month.month.numeric() - 1], year.year,
        clock.getHoursIntoDay(), clock.getMinutesIntoHour(), clock.getSecondsIntoMinute(),
    });
}

test {
    _ = @import("server_tests.zig");
}
