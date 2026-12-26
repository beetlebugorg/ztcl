//! AWS Signature Version 4 for one HTTP request, with no I/O.
//!
//! The signature has four steps. First, the canonical request joins the
//! method, the encoded path, the encoded and sorted query, the encoded
//! and sorted headers, the signed header names, and the payload hash.
//! Second, the string to sign joins the algorithm, the time, the scope,
//! and the hash of the canonical request. Third, a chain of HMAC-SHA256
//! values derives a signing key from the secret, the date, the region,
//! the service, and `aws4_request`. Last, the signature is the lowercase
//! hex HMAC-SHA256 of the string to sign with that key. A presigned URL
//! puts the credential and the other `X-Amz-*` parameters in the query
//! and signs the `host` header only.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;
const Sha256 = std.crypto.hash.sha2.Sha256;
const HmacSha256 = std.crypto.auth.hmac.sha2.HmacSha256;

pub const Creds = struct {
    access_key: []const u8,
    secret_key: []const u8,
    token: []const u8 = "",
};

pub const Param = struct {
    name: []const u8,
    value: []const u8,
};

pub const Header = struct {
    name: []const u8,
    value: []const u8,
};

pub const Scope = struct {
    date_time: []const u8,
    region: []const u8,
    service: []const u8,
};

pub const Request = struct {
    method: []const u8,
    /// The path as it goes on the wire. An empty path means `/`.
    path: []const u8,
    /// The raw names and values, before the encoding.
    query: []const Param,
    /// Must have `host`, in any case.
    headers: []const Header,
    /// 64 lowercase hex digits, or `UNSIGNED-PAYLOAD`.
    payload_hash: []const u8,
    /// S3 rules: the path is encoded one time.
    s3: bool = false,
};

pub const Error = error{ OutOfMemory, BadDate, NoHost, BadScope, BadHash };

const hex_upper = "0123456789ABCDEF";

fn isDigit(c: u8) bool {
    return c >= '0' and c <= '9';
}

fn isLowerHex(c: u8) bool {
    return isDigit(c) or (c >= 'a' and c <= 'f');
}

fn isUnreserved(c: u8) bool {
    return (c >= 'A' and c <= 'Z') or
        (c >= 'a' and c <= 'z') or
        isDigit(c) or
        c == '-' or c == '_' or c == '.' or c == '~';
}

fn validDate(date_time: []const u8) bool {
    if (date_time.len != 16) return false;
    if (date_time[8] != 'T' or date_time[15] != 'Z') return false;
    for (date_time[0..8]) |c| if (!isDigit(c)) return false;
    for (date_time[9..15]) |c| if (!isDigit(c)) return false;
    return true;
}

fn validScopePart(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |c| {
        if (c == '/' or c <= ' ' or c == 0x7f) return false;
    }
    return true;
}

/// The host of a service, such as `ec2.us-east-1.amazonaws.com`. Make each
/// host name of a service here, also for ec2, sts, and each later service:
/// a region goes in the name, and `@evil.example#` in a URL is another host.
/// The regions of China have a domain of their own. The regions with `-iso`
/// have others, which this function does not have.
pub fn serviceHost(a: Allocator, prefix: []const u8, region: []const u8) error{ OutOfMemory, BadRegion }![]const u8 {
    if (!validRegion(region) or std.mem.indexOf(u8, region, "-iso") != null) return error.BadRegion;
    const end = if (std.mem.startsWith(u8, region, "cn-")) ".cn" else "";
    return std.fmt.allocPrint(a, "{s}.{s}.amazonaws.com{s}", .{ prefix, region, end });
}

/// True for the characters of a region such as `us-east-1`. The signer and
/// `serviceHost` use it.
pub fn validRegion(region: []const u8) bool {
    if (region.len == 0 or region.len > 63) return false;
    for (region) |c| switch (c) {
        'a'...'z', '0'...'9', '-' => {},
        else => return false,
    };
    return region[0] != '-' and region[region.len - 1] != '-';
}

fn validScope(scope: Scope) Error!void {
    if (!validDate(scope.date_time)) return error.BadDate;
    if (!validRegion(scope.region) or !validScopePart(scope.service)) return error.BadScope;
}

fn validPayloadHash(hash: []const u8) bool {
    if (std.mem.eql(u8, hash, "UNSIGNED-PAYLOAD")) return true;
    if (hash.len != 64) return false;
    for (hash) |c| if (!isLowerHex(c)) return false;
    return true;
}

/// Appends `s` with each byte that RFC 3986 does not call unreserved as
/// `%XX`. `keep_slash` keeps each `/`.
pub fn appendEncoded(out: *std.ArrayList(u8), a: Allocator, s: []const u8, keep_slash: bool) error{OutOfMemory}!void {
    for (s) |c| {
        if (isUnreserved(c) or (keep_slash and c == '/')) {
            try out.append(a, c);
        } else {
            try out.append(a, '%');
            try out.append(a, hex_upper[c >> 4]);
            try out.append(a, hex_upper[c & 0x0f]);
        }
    }
}

fn encodeAlloc(a: Allocator, s: []const u8) Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    try appendEncoded(&out, a, s, false);
    return out.toOwnedSlice(a);
}

const EncodedPair = struct {
    name: []const u8,
    value: []const u8,
};

fn encodedPairLess(x: EncodedPair, y: EncodedPair) bool {
    if (!std.mem.eql(u8, x.name, y.name)) return std.mem.lessThan(u8, x.name, y.name);
    return std.mem.lessThan(u8, x.value, y.value);
}

/// Appends the canonical query, with no trailing newline.
fn appendCanonicalQuery(out: *std.ArrayList(u8), a: Allocator, query: []const Param) Error!void {
    const pairs = try a.alloc(EncodedPair, query.len);
    for (query, 0..) |p, i| {
        pairs[i] = .{
            .name = try encodeAlloc(a, p.name),
            .value = try encodeAlloc(a, p.value),
        };
    }
    // Insertion sort. It moves only on a strict less, so equal pairs keep
    // the order of the input.
    var i: usize = 1;
    while (i < pairs.len) : (i += 1) {
        var j = i;
        while (j > 0 and encodedPairLess(pairs[j], pairs[j - 1])) : (j -= 1) {
            std.mem.swap(EncodedPair, &pairs[j - 1], &pairs[j]);
        }
    }
    for (pairs, 0..) |p, k| {
        if (k > 0) try out.append(a, '&');
        try out.appendSlice(a, p.name);
        try out.append(a, '=');
        try out.appendSlice(a, p.value);
    }
}

fn canonicalQuery(a: Allocator, query: []const Param) Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    try appendCanonicalQuery(&out, a, query);
    return out.toOwnedSlice(a);
}

/// Appends the canonical path, with no trailing newline.
fn appendCanonicalPath(out: *std.ArrayList(u8), a: Allocator, path: []const u8, s3: bool) Error!void {
    const p = if (path.len == 0) "/" else path;
    if (s3) {
        try out.appendSlice(a, p);
    } else {
        try appendEncoded(out, a, p, true);
    }
}

const NormHeader = struct {
    name: []const u8,
    value: []const u8,
};

fn normalizeValue(a: Allocator, value: []const u8) Error![]u8 {
    var start: usize = 0;
    var end = value.len;
    while (start < end and (value[start] == ' ' or value[start] == '\t')) start += 1;
    while (end > start and (value[end - 1] == ' ' or value[end - 1] == '\t')) end -= 1;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    var i = start;
    while (i < end) {
        if (value[i] == ' ') {
            try out.append(a, ' ');
            while (i < end and value[i] == ' ') i += 1;
        } else {
            try out.append(a, value[i]);
            i += 1;
        }
    }
    return out.toOwnedSlice(a);
}

fn appendNormHeader(a: Allocator, list: *std.ArrayList(NormHeader), h: Header) Error!void {
    const name = try a.alloc(u8, h.name.len);
    for (h.name, 0..) |c, i| name[i] = std.ascii.toLower(c);
    const value = try normalizeValue(a, h.value);
    try list.append(a, .{ .name = name, .value = value });
}

const HeaderParts = struct {
    /// Each `name:value` ends with a newline.
    text: []const u8,
    /// The names joined with `;`.
    signed: []const u8,
};

fn canonicalHeaders(a: Allocator, headers: []const Header, extra: []const Header) Error!HeaderParts {
    var list: std.ArrayList(NormHeader) = .empty;
    var saw_host = false;
    for (headers) |h| {
        if (std.ascii.eqlIgnoreCase(h.name, "host")) saw_host = true;
        try appendNormHeader(a, &list, h);
    }
    for (extra) |h| {
        if (std.ascii.eqlIgnoreCase(h.name, "host")) saw_host = true;
        try appendNormHeader(a, &list, h);
    }
    if (!saw_host) return error.NoHost;

    // The sort is stable, so the values of one name keep the input order.
    var i: usize = 1;
    while (i < list.items.len) : (i += 1) {
        var j = i;
        while (j > 0 and std.mem.lessThan(u8, list.items[j].name, list.items[j - 1].name)) : (j -= 1) {
            std.mem.swap(NormHeader, &list.items[j - 1], &list.items[j]);
        }
    }

    var text: std.ArrayList(u8) = .empty;
    var signed: std.ArrayList(u8) = .empty;
    i = 0;
    var first = true;
    while (i < list.items.len) {
        var j = i + 1;
        while (j < list.items.len and std.mem.eql(u8, list.items[j].name, list.items[i].name)) j += 1;
        if (!first) try signed.append(a, ';');
        first = false;
        try signed.appendSlice(a, list.items[i].name);
        try text.appendSlice(a, list.items[i].name);
        try text.append(a, ':');
        var k = i;
        while (k < j) : (k += 1) {
            if (k > i) try text.append(a, ',');
            try text.appendSlice(a, list.items[k].value);
        }
        try text.append(a, '\n');
        i = j;
    }
    return .{
        .text = try text.toOwnedSlice(a),
        .signed = try signed.toOwnedSlice(a),
    };
}

const Canonical = struct {
    text: []const u8,
    signed: []const u8,
};

fn makeCanonical(a: Allocator, req: Request, extra: []const Header) Error!Canonical {
    const headers = try canonicalHeaders(a, req.headers, extra);
    var text: std.ArrayList(u8) = .empty;
    try text.appendSlice(a, req.method);
    try text.append(a, '\n');
    try appendCanonicalPath(&text, a, req.path, req.s3);
    try text.append(a, '\n');
    try appendCanonicalQuery(&text, a, req.query);
    try text.append(a, '\n');
    try text.appendSlice(a, headers.text);
    try text.append(a, '\n');
    try text.appendSlice(a, headers.signed);
    try text.append(a, '\n');
    try text.appendSlice(a, req.payload_hash);
    return .{ .text = try text.toOwnedSlice(a), .signed = headers.signed };
}

/// The canonical request of `req` and the extra headers. The extra
/// headers are signed with the headers of `req`.
pub fn canonicalRequest(a: Allocator, req: Request, extra: []const Header) Error![]u8 {
    if (!validPayloadHash(req.payload_hash)) return error.BadHash;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const canonical = try makeCanonical(arena.allocator(), req, extra);
    return a.dupe(u8, canonical.text);
}

/// The string to sign: the algorithm, the time, the scope
/// `YYYYMMDD/REGION/SERVICE/aws4_request`, and the hash of `canonical`.
pub fn stringToSign(a: Allocator, scope: Scope, canonical: []const u8) Error![]u8 {
    try validScope(scope);
    const hash = sha256Hex(canonical);
    return std.fmt.allocPrint(
        a,
        "AWS4-HMAC-SHA256\n{s}\n{s}/{s}/{s}/aws4_request\n{s}",
        .{ scope.date_time, scope.date_time[0..8], scope.region, scope.service, hash[0..] },
    );
}

/// HMAC-SHA256 of `data` with the key `prefix ++ key`. The joined key
/// goes in a stack buffer, or as its SHA-256 when it is longer than one
/// block, as HMAC does with a long key. The buffer is zeroed after use.
fn hmacPrefixed(out: *[HmacSha256.mac_length]u8, prefix: []const u8, key: []const u8, data: []const u8) void {
    var buf: [Sha256.block_length]u8 = undefined;
    defer std.crypto.secureZero(u8, &buf);
    const len = prefix.len + key.len;
    const joined: []const u8 = if (len > Sha256.block_length) blk: {
        var h = Sha256.init(.{});
        h.update(prefix);
        h.update(key);
        h.final(buf[0..Sha256.digest_length]);
        break :blk buf[0..Sha256.digest_length];
    } else blk: {
        @memcpy(buf[0..prefix.len], prefix);
        @memcpy(buf[prefix.len..len], key);
        break :blk buf[0..len];
    };
    var ctx = HmacSha256.init(joined);
    ctx.update(data);
    ctx.final(out);
    std.crypto.secureZero(u8, std.mem.asBytes(&ctx));
}

/// The signing key: HMAC-SHA256 chained from `AWS4` and the secret over
/// the date, the region, the service, and `aws4_request`.
pub fn signingKey(secret: []const u8, scope: Scope) [32]u8 {
    var date: [8]u8 = @splat(0);
    const n = @min(scope.date_time.len, date.len);
    @memcpy(date[0..n], scope.date_time[0..n]);
    var k_date: [32]u8 = undefined;
    var k_region: [32]u8 = undefined;
    var k_service: [32]u8 = undefined;
    var out: [32]u8 = undefined;
    hmacPrefixed(&k_date, "AWS4", secret, &date);
    HmacSha256.create(&k_region, scope.region, &k_date);
    HmacSha256.create(&k_service, scope.service, &k_region);
    HmacSha256.create(&out, "aws4_request", &k_service);
    std.crypto.secureZero(u8, &k_date);
    std.crypto.secureZero(u8, &k_region);
    std.crypto.secureZero(u8, &k_service);
    return out;
}

/// The lowercase hex SHA-256 of `data`.
pub fn sha256Hex(data: []const u8) [64]u8 {
    var digest: [Sha256.digest_length]u8 = undefined;
    Sha256.hash(data, &digest, .{});
    return std.fmt.bytesToHex(digest, .lower);
}

fn hmacHex(key: []const u8, data: []const u8) [64]u8 {
    var mac: [HmacSha256.mac_length]u8 = undefined;
    HmacSha256.create(&mac, data, key);
    const out = std.fmt.bytesToHex(mac, .lower);
    std.crypto.secureZero(u8, &mac);
    return out;
}

fn scopeText(a: Allocator, scope: Scope) Error![]u8 {
    return std.fmt.allocPrint(
        a,
        "{s}/{s}/{s}/aws4_request",
        .{ scope.date_time[0..8], scope.region, scope.service },
    );
}

fn dupHeader(a: Allocator, name: []const u8, value: []const u8) Error!Header {
    const n = try a.dupe(u8, name);
    errdefer a.free(n);
    const v = try a.dupe(u8, value);
    return .{ .name = n, .value = v };
}

/// The headers to add to the request, in this order: `x-amz-date`,
/// `x-amz-security-token` (only with a token), `x-amz-content-sha256`
/// (only for S3), and `authorization`. The caller frees the result with
/// `freeHeaders`.
pub fn sign(a: Allocator, req: Request, scope: Scope, creds: Creds) Error![]Header {
    try validScope(scope);
    if (!validPayloadHash(req.payload_hash)) return error.BadHash;

    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const ta = arena.allocator();

    var extra_buf: [3]Header = undefined;
    var n: usize = 0;
    extra_buf[n] = .{ .name = "x-amz-date", .value = scope.date_time };
    n += 1;
    if (creds.token.len > 0) {
        extra_buf[n] = .{ .name = "x-amz-security-token", .value = creds.token };
        n += 1;
    }
    if (req.s3) {
        extra_buf[n] = .{ .name = "x-amz-content-sha256", .value = req.payload_hash };
        n += 1;
    }
    const extra = extra_buf[0..n];

    const canonical = try makeCanonical(ta, req, extra);
    const sts = try stringToSign(ta, scope, canonical.text);
    var key = signingKey(creds.secret_key, scope);
    const signature = hmacHex(&key, sts);
    std.crypto.secureZero(u8, &key);
    const credential = try std.fmt.allocPrint(ta, "{s}/{s}", .{ creds.access_key, try scopeText(ta, scope) });
    const authorization = try std.fmt.allocPrint(
        ta,
        "AWS4-HMAC-SHA256 Credential={s}, SignedHeaders={s}, Signature={s}",
        .{ credential, canonical.signed, signature[0..] },
    );

    const out = try a.alloc(Header, n + 1);
    var made: usize = 0;
    errdefer {
        for (out[0..made]) |h| {
            a.free(h.name);
            a.free(h.value);
        }
        a.free(out);
    }
    for (extra) |h| {
        out[made] = try dupHeader(a, h.name, h.value);
        made += 1;
    }
    out[made] = try dupHeader(a, "authorization", authorization);
    made += 1;
    return out;
}

/// Frees the headers that `sign` gives.
pub fn freeHeaders(a: Allocator, h: []Header) void {
    for (h) |header| {
        a.free(header.name);
        a.free(header.value);
    }
    a.free(h);
}

/// The full query string of a presigned URL, with `X-Amz-Signature` last.
/// Only the `host` header is signed. The payload hash is
/// `UNSIGNED-PAYLOAD`.
pub fn presign(
    a: Allocator,
    method: []const u8,
    host: []const u8,
    path: []const u8,
    query: []const Param,
    scope: Scope,
    creds: Creds,
    expires_s: u32,
    s3: bool,
) Error![]u8 {
    try validScope(scope);

    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const ta = arena.allocator();

    const credential = try std.fmt.allocPrint(ta, "{s}/{s}", .{ creds.access_key, try scopeText(ta, scope) });
    const expires = try std.fmt.allocPrint(ta, "{d}", .{expires_s});
    var params: std.ArrayList(Param) = .empty;
    try params.appendSlice(ta, query);
    try params.append(ta, .{ .name = "X-Amz-Algorithm", .value = "AWS4-HMAC-SHA256" });
    try params.append(ta, .{ .name = "X-Amz-Credential", .value = credential });
    try params.append(ta, .{ .name = "X-Amz-Date", .value = scope.date_time });
    try params.append(ta, .{ .name = "X-Amz-Expires", .value = expires });
    if (creds.token.len > 0) {
        try params.append(ta, .{ .name = "X-Amz-Security-Token", .value = creds.token });
    }
    try params.append(ta, .{ .name = "X-Amz-SignedHeaders", .value = "host" });

    const query_text = try canonicalQuery(ta, params.items);
    const headers = [_]Header{.{ .name = "host", .value = host }};
    const req = Request{
        .method = method,
        .path = path,
        .query = params.items,
        .headers = &headers,
        .payload_hash = "UNSIGNED-PAYLOAD",
        .s3 = s3,
    };
    const canonical = try makeCanonical(ta, req, &.{});
    const sts = try stringToSign(ta, scope, canonical.text);
    var key = signingKey(creds.secret_key, scope);
    const signature = hmacHex(&key, sts);
    std.crypto.secureZero(u8, &key);

    const suffix = "&X-Amz-Signature=";
    const out = try a.alloc(u8, query_text.len + suffix.len + signature.len);
    @memcpy(out[0..query_text.len], query_text);
    @memcpy(out[query_text.len..][0..suffix.len], suffix);
    @memcpy(out[query_text.len + suffix.len ..], signature[0..]);
    return out;
}

const creds_a = Creds{
    .access_key = "AKIDEXAMPLE",
    .secret_key = "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY",
};

const creds_b = Creds{
    .access_key = "AKIAIOSFODNN7EXAMPLE",
    .secret_key = "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
};

const empty_hash = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";

fn checkVector(
    req: Request,
    extra: []const Header,
    scope: Scope,
    creds: Creds,
    expected_canonical: []const u8,
    expected_sts: []const u8,
    expected_key_hex: []const u8,
    expected_signature: []const u8,
) !void {
    const a = std.testing.allocator;
    const canonical = try canonicalRequest(a, req, extra);
    defer a.free(canonical);
    try std.testing.expectEqualStrings(expected_canonical, canonical);
    const sts = try stringToSign(a, scope, canonical);
    defer a.free(sts);
    try std.testing.expectEqualStrings(expected_sts, sts);
    const key = signingKey(creds.secret_key, scope);
    const key_hex = std.fmt.bytesToHex(key, .lower);
    try std.testing.expectEqualStrings(expected_key_hex, &key_hex);
    const signature = hmacHex(&key, sts);
    try std.testing.expectEqualStrings(expected_signature, &signature);
}

test "1: get-vanilla" {
    const scope = Scope{ .date_time = "20150830T123600Z", .region = "us-east-1", .service = "service" };
    const headers = [_]Header{.{ .name = "Host", .value = "example.amazonaws.com" }};
    const extra = [_]Header{.{ .name = "x-amz-date", .value = scope.date_time }};
    const req = Request{
        .method = "GET",
        .path = "/",
        .query = &.{},
        .headers = &headers,
        .payload_hash = empty_hash,
    };
    try checkVector(
        req,
        &extra,
        scope,
        creds_a,
        "GET\n/\n\nhost:example.amazonaws.com\nx-amz-date:20150830T123600Z\n\nhost;x-amz-date\n" ++ empty_hash,
        "AWS4-HMAC-SHA256\n20150830T123600Z\n20150830/us-east-1/service/aws4_request\n" ++
            "bb579772317eb040ac9ed261061d46c1f17a8133879d6129b6e1c25292927e63",
        "938127b5336810ddb6a5d6af445fcac9e371f9ed418ed386b022aed82901be75",
        "5fa00fa31553b73ebf1942676e86291e8372ff2a2260956d9b8aae1d763fbf31",
    );

    const out = try sign(std.testing.allocator, req, scope, creds_a);
    defer freeHeaders(std.testing.allocator, out);
    try std.testing.expectEqual(@as(usize, 2), out.len);
    try std.testing.expectEqualStrings("x-amz-date", out[0].name);
    try std.testing.expectEqualStrings("20150830T123600Z", out[0].value);
    try std.testing.expectEqualStrings("authorization", out[1].name);
    try std.testing.expectEqualStrings(
        "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20150830/us-east-1/service/aws4_request, " ++
            "SignedHeaders=host;x-amz-date, " ++
            "Signature=5fa00fa31553b73ebf1942676e86291e8372ff2a2260956d9b8aae1d763fbf31",
        out[1].value,
    );
}

test "2: IAM ListUsers" {
    const scope = Scope{ .date_time = "20150830T123600Z", .region = "us-east-1", .service = "iam" };
    const query = [_]Param{
        .{ .name = "Action", .value = "ListUsers" },
        .{ .name = "Version", .value = "2010-05-08" },
    };
    const headers = [_]Header{
        .{ .name = "Host", .value = "iam.amazonaws.com" },
        .{ .name = "Content-Type", .value = "application/x-www-form-urlencoded; charset=utf-8" },
    };
    const extra = [_]Header{.{ .name = "x-amz-date", .value = scope.date_time }};
    const req = Request{
        .method = "GET",
        .path = "/",
        .query = &query,
        .headers = &headers,
        .payload_hash = empty_hash,
    };
    try checkVector(
        req,
        &extra,
        scope,
        creds_a,
        "GET\n/\nAction=ListUsers&Version=2010-05-08\n" ++
            "content-type:application/x-www-form-urlencoded; charset=utf-8\n" ++
            "host:iam.amazonaws.com\n" ++
            "x-amz-date:20150830T123600Z\n\n" ++
            "content-type;host;x-amz-date\n" ++ empty_hash,
        "AWS4-HMAC-SHA256\n20150830T123600Z\n20150830/us-east-1/iam/aws4_request\n" ++
            "f536975d06c0309214f805bb90ccff089219ecd68b2577efef23edd43b7e1a59",
        "c4afb1cc5771d871763a393e44b703571b55cc28424d1a5e86da6ed3c154a4b9",
        "5d672d79c15b13162d9279b0855cfba6789a8edb4c82c400e06b5924a6f2b5d7",
    );
}

test "3: query order and header spaces" {
    const scope = Scope{ .date_time = "20150830T123600Z", .region = "us-east-1", .service = "service" };
    const query = [_]Param{
        .{ .name = "Param2", .value = "value2" },
        .{ .name = "Param1", .value = "value1" },
        .{ .name = "a b", .value = "c/d~" },
    };
    const headers = [_]Header{
        .{ .name = "Host", .value = "example.amazonaws.com" },
        .{ .name = "My-Header1", .value = "   a   b   c " },
    };
    const extra = [_]Header{.{ .name = "x-amz-date", .value = scope.date_time }};
    const req = Request{
        .method = "GET",
        .path = "/",
        .query = &query,
        .headers = &headers,
        .payload_hash = empty_hash,
    };
    try checkVector(
        req,
        &extra,
        scope,
        creds_a,
        "GET\n/\nParam1=value1&Param2=value2&a%20b=c%2Fd~\n" ++
            "host:example.amazonaws.com\n" ++
            "my-header1:a b c\n" ++
            "x-amz-date:20150830T123600Z\n\n" ++
            "host;my-header1;x-amz-date\n" ++ empty_hash,
        "AWS4-HMAC-SHA256\n20150830T123600Z\n20150830/us-east-1/service/aws4_request\n" ++
            "371aaa2594bd2f86d77b078e9986ad9f166c21f9c58b3c35cef458672166f3a0",
        "938127b5336810ddb6a5d6af445fcac9e371f9ed418ed386b022aed82901be75",
        "224a6ee7eceee52554f85b7d56f79ba5a4359d4e08cf90b9f396839a27a5ce2e",
    );
}

const ec2_scope = Scope{ .date_time = "20261203T120000Z", .region = "us-east-1", .service = "ec2" };
const ec2_headers = [_]Header{
    .{ .name = "Host", .value = "ec2.us-east-1.amazonaws.com" },
    .{ .name = "Content-Type", .value = "application/x-www-form-urlencoded; charset=utf-8" },
};
const ec2_creds = Creds{
    .access_key = "AKIDEXAMPLE",
    .secret_key = "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY",
    .token = "FQoGZXIvYXdzEXAMPLETOKEN",
};
const ec2_body_hash = "42420ce9029de839d49c7d7a173f8cb8c354731442c50a6d663459a5d148fbf8";

fn ec2Request() Request {
    return .{
        .method = "POST",
        .path = "/",
        .query = &.{},
        .headers = &ec2_headers,
        .payload_hash = ec2_body_hash,
    };
}

fn ec2Extra() [2]Header {
    return .{
        .{ .name = "x-amz-date", .value = ec2_scope.date_time },
        .{ .name = "x-amz-security-token", .value = ec2_creds.token },
    };
}

test "4: EC2 POST with a session token" {
    const extra = ec2Extra();
    try checkVector(
        ec2Request(),
        &extra,
        ec2_scope,
        ec2_creds,
        "POST\n/\n\n" ++
            "content-type:application/x-www-form-urlencoded; charset=utf-8\n" ++
            "host:ec2.us-east-1.amazonaws.com\n" ++
            "x-amz-date:20261203T120000Z\n" ++
            "x-amz-security-token:FQoGZXIvYXdzEXAMPLETOKEN\n\n" ++
            "content-type;host;x-amz-date;x-amz-security-token\n" ++ ec2_body_hash,
        "AWS4-HMAC-SHA256\n20261203T120000Z\n20261203/us-east-1/ec2/aws4_request\n" ++
            "7ffd85246c35c7f0c8267ddf318f6dae5493dd5065a3501055e43c7ea886e75c",
        "6d06d8d92db5652a50fa8de473ec2567dee479809b40fef2c7d107d40865ab8d",
        "01504503dadb577ad99bf37e57d13439f18e8dd8e8c973b6b56e120cba013833",
    );

    const out = try sign(std.testing.allocator, ec2Request(), ec2_scope, ec2_creds);
    defer freeHeaders(std.testing.allocator, out);
    try std.testing.expectEqual(@as(usize, 3), out.len);
    try std.testing.expectEqualStrings("x-amz-date", out[0].name);
    try std.testing.expectEqualStrings("x-amz-security-token", out[1].name);
    try std.testing.expectEqualStrings(ec2_creds.token, out[1].value);
    try std.testing.expectEqualStrings("authorization", out[2].name);
    try std.testing.expectEqualStrings(
        "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20261203/us-east-1/ec2/aws4_request, " ++
            "SignedHeaders=content-type;host;x-amz-date;x-amz-security-token, " ++
            "Signature=01504503dadb577ad99bf37e57d13439f18e8dd8e8c973b6b56e120cba013833",
        out[2].value,
    );
}

test "5: JSON protocol" {
    const scope = Scope{ .date_time = "20261203T120000Z", .region = "us-east-1", .service = "ssm" };
    const body_hash = "4a8dd2ccb159ad00f98ca81cc708f2db672f571b8b7254f642f66bfb53097d19";
    const headers = [_]Header{
        .{ .name = "Host", .value = "ssm.us-east-1.amazonaws.com" },
        .{ .name = "Content-Type", .value = "application/x-amz-json-1.1" },
        .{ .name = "X-Amz-Target", .value = "AmazonSSM.GetParameter" },
    };
    const extra = [_]Header{.{ .name = "x-amz-date", .value = scope.date_time }};
    const req = Request{
        .method = "POST",
        .path = "/",
        .query = &.{},
        .headers = &headers,
        .payload_hash = body_hash,
    };
    try checkVector(
        req,
        &extra,
        scope,
        creds_a,
        "POST\n/\n\n" ++
            "content-type:application/x-amz-json-1.1\n" ++
            "host:ssm.us-east-1.amazonaws.com\n" ++
            "x-amz-date:20261203T120000Z\n" ++
            "x-amz-target:AmazonSSM.GetParameter\n\n" ++
            "content-type;host;x-amz-date;x-amz-target\n" ++ body_hash,
        "AWS4-HMAC-SHA256\n20261203T120000Z\n20261203/us-east-1/ssm/aws4_request\n" ++
            "5943e8792d6399b46125e8c2f73b51f9a3edd884a71f88930224d59e7535fa3d",
        "a5266238818d84fed777d3fba581619e388f5eb7a4e65535dfb3d3053b460954",
        "194bfad917b96455b608d14ceec06407495a4efa299f5f78d827dbb277d6d35b",
    );
}

test "6: S3 PUT" {
    const scope = Scope{ .date_time = "20130524T000000Z", .region = "us-east-1", .service = "s3" };
    const body_hash = "44ce7dd67c959e0d3524ffac1771dfbba87d2b6b4b4e99e42034a8b803f8b072";
    const headers = [_]Header{
        .{ .name = "Date", .value = "Fri, 24 May 2013 00:00:00 GMT" },
        .{ .name = "Host", .value = "examplebucket.s3.amazonaws.com" },
        .{ .name = "x-amz-storage-class", .value = "REDUCED_REDUNDANCY" },
    };
    const extra = [_]Header{
        .{ .name = "x-amz-date", .value = scope.date_time },
        .{ .name = "x-amz-content-sha256", .value = body_hash },
    };
    const req = Request{
        .method = "PUT",
        .path = "/test%24file.text",
        .query = &.{},
        .headers = &headers,
        .payload_hash = body_hash,
        .s3 = true,
    };
    try checkVector(
        req,
        &extra,
        scope,
        creds_b,
        "PUT\n/test%24file.text\n\n" ++
            "date:Fri, 24 May 2013 00:00:00 GMT\n" ++
            "host:examplebucket.s3.amazonaws.com\n" ++
            "x-amz-content-sha256:" ++ body_hash ++ "\n" ++
            "x-amz-date:20130524T000000Z\n" ++
            "x-amz-storage-class:REDUCED_REDUNDANCY\n\n" ++
            "date;host;x-amz-content-sha256;x-amz-date;x-amz-storage-class\n" ++ body_hash,
        "AWS4-HMAC-SHA256\n20130524T000000Z\n20130524/us-east-1/s3/aws4_request\n" ++
            "9e0e90d9c76de8fa5b200d8c849cd5b8dc7a3be3951ddb7f6a76b4158342019d",
        "dbb893acc010964918f1fd433add87c70e8b0db6be30c1fbeafefa5ec6ba8378",
        "98ad721746da40c64f1a55b78f14c238d841ea1380cd77a1b5971af0ece108bd",
    );

    const out = try sign(std.testing.allocator, req, scope, creds_b);
    defer freeHeaders(std.testing.allocator, out);
    try std.testing.expectEqual(@as(usize, 3), out.len);
    try std.testing.expectEqualStrings("x-amz-date", out[0].name);
    try std.testing.expectEqualStrings("x-amz-content-sha256", out[1].name);
    try std.testing.expectEqualStrings(body_hash, out[1].value);
    try std.testing.expectEqualStrings("authorization", out[2].name);
}

test "7: S3 presigned GET" {
    const scope = Scope{ .date_time = "20130524T000000Z", .region = "us-east-1", .service = "s3" };
    const query = [_]Param{
        .{ .name = "X-Amz-Algorithm", .value = "AWS4-HMAC-SHA256" },
        .{ .name = "X-Amz-Credential", .value = "AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request" },
        .{ .name = "X-Amz-Date", .value = "20130524T000000Z" },
        .{ .name = "X-Amz-Expires", .value = "86400" },
        .{ .name = "X-Amz-SignedHeaders", .value = "host" },
    };
    const headers = [_]Header{.{ .name = "host", .value = "examplebucket.s3.amazonaws.com" }};
    const req = Request{
        .method = "GET",
        .path = "/test.txt",
        .query = &query,
        .headers = &headers,
        .payload_hash = "UNSIGNED-PAYLOAD",
        .s3 = true,
    };
    const canonical_query =
        "X-Amz-Algorithm=AWS4-HMAC-SHA256&" ++
        "X-Amz-Credential=AKIAIOSFODNN7EXAMPLE%2F20130524%2Fus-east-1%2Fs3%2Faws4_request&" ++
        "X-Amz-Date=20130524T000000Z&" ++
        "X-Amz-Expires=86400&" ++
        "X-Amz-SignedHeaders=host";
    try checkVector(
        req,
        &.{},
        scope,
        creds_b,
        "GET\n/test.txt\n" ++ canonical_query ++ "\n" ++
            "host:examplebucket.s3.amazonaws.com\n\n" ++
            "host\n" ++
            "UNSIGNED-PAYLOAD",
        "AWS4-HMAC-SHA256\n20130524T000000Z\n20130524/us-east-1/s3/aws4_request\n" ++
            "3bfa292879f6447bbcda7001decf97f4a54dc650c8942174ae0a9121cf58ad04",
        "dbb893acc010964918f1fd433add87c70e8b0db6be30c1fbeafefa5ec6ba8378",
        "aeeed9bbccd4d02ee5c0109b86d86835f995330da4c265957d157751f604d404",
    );

    const out = try presign(
        std.testing.allocator,
        "GET",
        "examplebucket.s3.amazonaws.com",
        "/test.txt",
        &.{},
        scope,
        creds_b,
        86400,
        true,
    );
    defer std.testing.allocator.free(out);
    try std.testing.expectEqualStrings(
        canonical_query ++ "&X-Amz-Signature=aeeed9bbccd4d02ee5c0109b86d86835f995330da4c265957d157751f604d404",
        out,
    );
}

test "8: double encoding of the path" {
    const scope = Scope{ .date_time = "20150830T123600Z", .region = "us-east-1", .service = "service" };
    const headers = [_]Header{.{ .name = "Host", .value = "example.amazonaws.com" }};
    const extra = [_]Header{.{ .name = "x-amz-date", .value = scope.date_time }};
    const req = Request{
        .method = "GET",
        .path = "/a%20b",
        .query = &.{},
        .headers = &headers,
        .payload_hash = empty_hash,
    };
    try checkVector(
        req,
        &extra,
        scope,
        creds_a,
        "GET\n/a%2520b\n\n" ++
            "host:example.amazonaws.com\n" ++
            "x-amz-date:20150830T123600Z\n\n" ++
            "host;x-amz-date\n" ++ empty_hash,
        "AWS4-HMAC-SHA256\n20150830T123600Z\n20150830/us-east-1/service/aws4_request\n" ++
            "16c699a018e1b9a0f43057b42c6f48782b1737dd64b2913ec0ca21a04654e58d",
        "938127b5336810ddb6a5d6af445fcac9e371f9ed418ed386b022aed82901be75",
        "08c33fd523b5dc18699a2c38863929f12203a282c033d442d45b59a096458aa6",
    );
}

fn errorRequest() Request {
    const headers = [_]Header{.{ .name = "Host", .value = "example.amazonaws.com" }};
    return .{
        .method = "GET",
        .path = "/",
        .query = &.{},
        .headers = &headers,
        .payload_hash = empty_hash,
    };
}

test "9: error.BadDate" {
    const a = std.testing.allocator;
    const bad = [_][]const u8{
        "2015083T123600Z",
        "20150830T12360Z",
        "20150830T1236000Z",
        "20150830X123600Z",
        "20150830T123600Y",
        "20150830T12360aZ",
    };
    for (bad) |date_time| {
        const scope = Scope{ .date_time = date_time, .region = "us-east-1", .service = "service" };
        try std.testing.expectError(error.BadDate, sign(a, errorRequest(), scope, creds_a));
        try std.testing.expectError(error.BadDate, stringToSign(a, scope, "canonical"));
    }
}

test "9: error.NoHost" {
    const a = std.testing.allocator;
    const scope = Scope{ .date_time = "20150830T123600Z", .region = "us-east-1", .service = "service" };
    const req = Request{
        .method = "GET",
        .path = "/",
        .query = &.{},
        .headers = &.{},
        .payload_hash = empty_hash,
    };
    try std.testing.expectError(error.NoHost, sign(a, req, scope, creds_a));
    try std.testing.expectError(error.NoHost, canonicalRequest(a, req, &.{}));
}

test "9: error.BadScope" {
    const a = std.testing.allocator;
    const bad = [_]Scope{
        .{ .date_time = "20150830T123600Z", .region = "", .service = "service" },
        .{ .date_time = "20150830T123600Z", .region = "us-east-1", .service = "" },
        .{ .date_time = "20150830T123600Z", .region = "us/east-1", .service = "service" },
        .{ .date_time = "20150830T123600Z", .region = "us east-1", .service = "service" },
        .{ .date_time = "20150830T123600Z", .region = "us-east-1", .service = "ser\x01vice" },
        .{ .date_time = "20150830T123600Z", .region = "us-east-1", .service = "service\x7f" },
    };
    for (bad) |scope| {
        try std.testing.expectError(error.BadScope, sign(a, errorRequest(), scope, creds_a));
        try std.testing.expectError(error.BadScope, stringToSign(a, scope, "canonical"));
    }
}

test "9: a region that is no part of a host name" {
    for ([_][]const u8{
        "", "@evil.example#", "x\r\nX-Evil: 1", "evil.example/", "us.east", "US-EAST-1", "us_east", "a:1", "a%2e", "-a", "a-", "\u{e9}",
    }) |region| {
        try std.testing.expect(!validRegion(region));
        const scope: Scope = .{ .date_time = "20261203T120000Z", .region = region, .service = "s3" };
        try std.testing.expectError(error.BadScope, stringToSign(std.testing.allocator, scope, "x"));
    }
    for ([_][]const u8{ "us-east-1", "ap-southeast-7", "us-gov-west-1" }) |region| try std.testing.expect(validRegion(region));
}

test "the host of a service" {
    const a = std.testing.allocator;
    for ([_][3][]const u8{
        .{ "ec2", "us-east-1", "ec2.us-east-1.amazonaws.com" },
        .{ "sts", "us-gov-west-1", "sts.us-gov-west-1.amazonaws.com" },
        .{ "bkt.s3", "cn-north-1", "bkt.s3.cn-north-1.amazonaws.com.cn" },
    }) |c| {
        const host = try serviceHost(a, c[0], c[1]);
        defer a.free(host);
        try std.testing.expectEqualStrings(c[2], host);
    }
    for ([_][]const u8{ "@evil.example#", "", "us-iso-east-1", "us-isob-east-1", "eu-isoe-west-1" }) |region|
        try std.testing.expectError(error.BadRegion, serviceHost(a, "ec2", region));
}

test "9: error.BadHash" {
    const a = std.testing.allocator;
    const scope = Scope{ .date_time = "20150830T123600Z", .region = "us-east-1", .service = "service" };
    const bad = [_][]const u8{
        "",
        "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b85",
        "E3B0C44298FC1C149AFBF4C8996FB92427AE41E4649B934CA495991B7852B855",
        "unsigned-payload",
        "UNSIGNED-PAYLOAD ",
    };
    for (bad) |hash| {
        var req = errorRequest();
        req.payload_hash = hash;
        try std.testing.expectError(error.BadHash, sign(a, req, scope, creds_a));
        try std.testing.expectError(error.BadHash, canonicalRequest(a, req, &.{}));
    }
}

test "10: the secret key is in no output" {
    const a = std.testing.allocator;
    const out = try sign(a, ec2Request(), ec2_scope, ec2_creds);
    defer freeHeaders(a, out);
    for (out) |h| {
        try std.testing.expect(std.mem.indexOf(u8, h.name, ec2_creds.secret_key) == null);
        try std.testing.expect(std.mem.indexOf(u8, h.value, ec2_creds.secret_key) == null);
    }

    const scope = Scope{ .date_time = "20130524T000000Z", .region = "us-east-1", .service = "s3" };
    const url = try presign(a, "GET", "examplebucket.s3.amazonaws.com", "/test.txt", &.{}, scope, creds_b, 86400, true);
    defer a.free(url);
    try std.testing.expect(std.mem.indexOf(u8, url, creds_b.secret_key) == null);
}

fn test4Alloc(a: Allocator) !void {
    const out = try sign(a, ec2Request(), ec2_scope, ec2_creds);
    defer freeHeaders(a, out);
    if (out.len != 3) return error.TestUnexpectedResult;
}

test "11: sign frees each allocation and passes allocation failures" {
    const a = std.testing.allocator;
    const out = try sign(a, ec2Request(), ec2_scope, ec2_creds);
    defer freeHeaders(a, out);
    try std.testing.expectEqual(@as(usize, 3), out.len);
    try std.testing.checkAllAllocationFailures(a, test4Alloc, .{});
}

test "UTF-8, empty values, repeated headers, and tabs" {
    const a = std.testing.allocator;
    const query = [_]Param{
        .{ .name = "b", .value = "" },
        .{ .name = "a", .value = "\xe1\x88\xb4" },
        .{ .name = "a", .value = "+ /" },
    };
    const headers = [_]Header{
        .{ .name = "Host", .value = "example.amazonaws.com" },
        .{ .name = "X-B", .value = "\t two  " },
        .{ .name = "x-b", .value = "one" },
    };
    const req = Request{
        .method = "GET",
        .path = "/%E1%88%B4/x",
        .query = &query,
        .headers = &headers,
        .payload_hash = "UNSIGNED-PAYLOAD",
    };
    const canonical = try canonicalRequest(a, req, &.{});
    defer a.free(canonical);
    try std.testing.expectEqualStrings(
        "GET\n/%25E1%2588%25B4/x\na=%2B%20%2F&a=%E1%88%B4&b=\n" ++
            "host:example.amazonaws.com\nx-b:two,one\n\nhost;x-b\nUNSIGNED-PAYLOAD",
        canonical,
    );
}

test "presign sorts the query of the caller and adds the token" {
    const a = std.testing.allocator;
    const scope = Scope{ .date_time = "20130524T000000Z", .region = "us-east-1", .service = "s3" };
    const creds = Creds{ .access_key = creds_b.access_key, .secret_key = creds_b.secret_key, .token = "T/1" };
    const query = [_]Param{.{ .name = "versionId", .value = "v 1" }};
    const url = try presign(a, "GET", "examplebucket.s3.amazonaws.com", "/test.txt", &query, scope, creds, 60, true);
    defer a.free(url);
    const want = "X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Credential=AKIAIOSFODNN7EXAMPLE%2F20130524%2Fus-east-1%2Fs3%2Faws4_request" ++
        "&X-Amz-Date=20130524T000000Z&X-Amz-Expires=60&X-Amz-Security-Token=T%2F1&X-Amz-SignedHeaders=host&versionId=v%201&X-Amz-Signature=";
    try std.testing.expectEqualStrings(want, url[0..want.len]);
    try std.testing.expectEqual(want.len + 64, url.len);
}

test "a secret longer than one block" {
    var long: [100]u8 = undefined;
    @memset(&long, 'k');
    var key: [HmacSha256.mac_length]u8 = undefined;
    hmacPrefixed(&key, "AWS4", &long, "x");
    var joined: [104]u8 = undefined;
    @memcpy(joined[0..4], "AWS4");
    @memcpy(joined[4..], &long);
    var want: [HmacSha256.mac_length]u8 = undefined;
    HmacSha256.create(&want, "x", &joined);
    try std.testing.expectEqualSlices(u8, &want, &key);
}
