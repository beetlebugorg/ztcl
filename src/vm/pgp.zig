//! The check of a release of a program that a guest of `ztcl::vm` runs and
//! that ztcl does not ship: the vendor signs a manifest of the release with
//! OpenPGP, and the manifest has the SHA-256 of each file. ztcl checks the
//! signature and the hash on the host, before the guest gets the file.
//!
//! The input comes from the network, so this file accepts one strict subset
//! of OpenPGP (RFC 9580) and refuses the rest:
//!
//! - an armored signature (`-----BEGIN PGP SIGNATURE-----`) of at most
//!   4 KiB, with a CRC-24 line that must match when it is there;
//! - exactly one packet: a version 4 signature of a binary document
//!   (type 0x00), RSA (algorithm 1), and SHA-512 (algorithm 10), with no
//!   packet before or after it and no partial lengths;
//! - a hashed creation time and a hashed issuer fingerprint (subpacket
//!   33, version 4) that equals the fingerprint of the trusted key. A
//!   critical subpacket of another type is an error. The signature does
//!   not cover the unhashed subpackets, so that area may only be empty or
//!   have one issuer key ID that matches the key: a change there fails;
//! - a key of exactly 4,096 bits: a version 4 public-key packet of RSA.
//!
//! The signed data is the document, the signature packet from its version
//! byte to the end of the hashed subpackets, and the trailer 0x04 0xFF
//! with the length of that part as 4 bytes. The check is the
//! EMSA-PKCS1-v1_5 encoding of the SHA-512 of that data, with the RSA of
//! the standard library (`std.crypto.Certificate.rsa`).
//!
//! The trusted key is a build constant: the public-key packet of the
//! releases of Claude Code (`keys/claude-code.pgp`, from
//! `https://downloads.claude.ai/keys/claude-code.asc`) with the fingerprint
//! that the vendor publishes in its setup page. A new key of the vendor
//! needs a new release of ztcl. An embedder can pass a key of its own.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const rsa = std.crypto.Certificate.rsa;
const Sha512 = std.crypto.hash.sha2.Sha512;
const Sha256 = std.crypto.hash.sha2.Sha256;
const Sha1 = std.crypto.hash.Sha1;

/// The bytes of a modulus of RSA-4096.
pub const modulus_len = 512;
/// The longest armored signature.
pub const max_armor = 4096;
/// The longest manifest.
pub const max_manifest = 64 * 1024;

pub const Error = error{ BadArmor, BadPacket, Unsupported, WrongKey, BadSignature, BadManifest, BadHash };

pub const Key = struct {
    fingerprint: [20]u8,
    n: [modulus_len]u8,
    e: [4]u8,
    e_len: u8,
};

/// The fingerprint of the release key of Claude Code, as its setup page
/// gives it.
pub const claude_code_fingerprint = "31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE";
/// The public-key packet (the body, with no header) of that key.
pub const claude_code_packet = @embedFile("keys/claude-code.pgp");

/// The key of the releases of Claude Code.
pub fn claudeCodeKey() Key {
    return parseKey(claude_code_packet) catch unreachable;
}

const Reader = struct {
    b: []const u8,
    i: usize = 0,

    fn take(r: *Reader, n: usize) Error![]const u8 {
        if (n > r.b.len - r.i) return error.BadPacket;
        defer r.i += n;
        return r.b[r.i..][0..n];
    }
    fn byte(r: *Reader) Error!u8 {
        return (try r.take(1))[0];
    }
    fn u16be(r: *Reader) Error!u16 {
        return std.mem.readInt(u16, (try r.take(2))[0..2], .big);
    }
    /// A multiprecision integer: a count of bits, then the bytes with no
    /// zero at the front.
    fn mpi(r: *Reader, max: usize) Error![]const u8 {
        const bits = try r.u16be();
        if (bits == 0) return error.BadPacket;
        const n = (@as(usize, bits) + 7) / 8;
        if (n > max) return error.Unsupported;
        const v = try r.take(n);
        if (@as(usize, bits) != (n - 1) * 8 + (8 - @clz(v[0]))) return error.BadPacket;
        return v;
    }
};

/// A version 4 public-key packet of RSA-4096 (the body of the packet).
pub fn parseKey(packet: []const u8) Error!Key {
    if (packet.len < 6 or packet.len > 1024) return error.BadPacket;
    var r = Reader{ .b = packet };
    if (try r.byte() != 4) return error.Unsupported;
    _ = try r.take(4);
    if (try r.byte() != 1) return error.Unsupported;
    const n = try r.mpi(modulus_len);
    const e = try r.mpi(4);
    if (r.i != packet.len) return error.BadPacket;
    if (n.len != modulus_len) return error.Unsupported;
    var k: Key = .{ .fingerprint = undefined, .n = undefined, .e = .{ 0, 0, 0, 0 }, .e_len = @intCast(e.len) };
    @memcpy(&k.n, n);
    @memcpy(k.e[0..e.len], e);
    var h = Sha1.init(.{});
    h.update(&.{ 0x99, @intCast(packet.len >> 8), @truncate(packet.len) });
    h.update(packet);
    h.final(&k.fingerprint);
    return k;
}

fn crc24(data: []const u8) u32 {
    var c: u32 = 0xB704CE;
    for (data) |b| {
        c ^= @as(u32, b) << 16;
        for (0..8) |_| {
            c <<= 1;
            if (c & 0x1000000 != 0) c ^= 0x1864CFB;
        }
    }
    return c & 0xFFFFFF;
}

/// The bytes of an armored signature, in `out`.
pub fn dearmor(out: []u8, text: []const u8) Error![]u8 {
    if (text.len > max_armor) return error.BadArmor;
    var lines = std.mem.splitScalar(u8, text, '\n');
    var b64: [max_armor]u8 = undefined;
    var n: usize = 0;
    var state: enum { begin, headers, body, sum, end } = .begin;
    var sum: ?[]const u8 = null;
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, " \t\r");
        switch (state) {
            .begin => {
                if (line.len == 0) continue;
                if (!std.mem.eql(u8, line, "-----BEGIN PGP SIGNATURE-----")) return error.BadArmor;
                state = .headers;
            },
            .headers => {
                if (line.len == 0) {
                    state = .body;
                } else if (std.mem.indexOf(u8, line, ": ") == null) return error.BadArmor;
            },
            .body, .sum => {
                if (std.mem.eql(u8, line, "-----END PGP SIGNATURE-----")) {
                    state = .end;
                } else if (state == .sum) {
                    return error.BadArmor;
                } else if (line.len == 5 and line[0] == '=') {
                    sum = line[1..];
                    state = .sum;
                } else {
                    if (n + line.len > b64.len) return error.BadArmor;
                    @memcpy(b64[n..][0..line.len], line);
                    n += line.len;
                }
            },
            .end => if (line.len != 0) return error.BadArmor,
        }
    }
    if (state != .end or n == 0) return error.BadArmor;
    const d = std.base64.standard.Decoder;
    const len = d.calcSizeForSlice(b64[0..n]) catch return error.BadArmor;
    if (len > out.len) return error.BadArmor;
    d.decode(out[0..len], b64[0..n]) catch return error.BadArmor;
    if (sum) |s| {
        var c: [3]u8 = undefined;
        d.decode(&c, s) catch return error.BadArmor;
        if (std.mem.readInt(u24, &c, .big) != crc24(out[0..len])) return error.BadArmor;
    }
    return out[0..len];
}

/// The body of the one packet of `raw`, which must have the tag `tag`.
fn onePacket(raw: []const u8, tag: u8) Error![]const u8 {
    var r = Reader{ .b = raw };
    const c = try r.byte();
    if (c & 0x80 == 0) return error.BadPacket;
    var ptag: u8 = undefined;
    var len: usize = undefined;
    if (c & 0x40 != 0) {
        ptag = c & 0x3f;
        const l0 = try r.byte();
        if (l0 < 192) {
            len = l0;
        } else if (l0 < 224) {
            len = ((@as(usize, l0) - 192) << 8) + try r.byte() + 192;
        } else if (l0 == 255) {
            len = std.mem.readInt(u32, (try r.take(4))[0..4], .big);
        } else return error.Unsupported;
    } else {
        ptag = (c >> 2) & 0xf;
        len = switch (c & 3) {
            0 => try r.byte(),
            1 => try r.u16be(),
            2 => std.mem.readInt(u32, (try r.take(4))[0..4], .big),
            else => return error.Unsupported,
        };
    }
    if (ptag != tag) return error.Unsupported;
    const body = try r.take(len);
    if (r.i != raw.len) return error.BadPacket;
    return body;
}

const Sig = struct {
    /// From the version byte to the end of the hashed subpackets.
    hashed: []const u8,
    left16: [2]u8,
    s: [modulus_len]u8,
    issuer: [20]u8,
    keyid: [8]u8,
    has_keyid: bool,
};

/// The subpackets of one area; `hashed` says which.
fn subpackets(area: []const u8, hashed: bool, sig: *Sig) Error!void {
    var r = Reader{ .b = area };
    var created = false;
    var issuer = false;
    while (r.i < area.len) {
        const o = try r.byte();
        const len: usize = if (o < 192) o else if (o < 255)
            ((@as(usize, o) - 192) << 8) + try r.byte() + 192
        else
            std.mem.readInt(u32, (try r.take(4))[0..4], .big);
        if (len == 0) return error.BadPacket;
        const p = try r.take(len);
        const kind = p[0] & 0x7f;
        if (!hashed) {
            // The signature does not cover this area: only the issuer
            // key ID (the low 8 bytes of the fingerprint) may be there.
            if (kind != 16 or p.len != 9) return error.Unsupported;
            @memcpy(&sig.keyid, p[1..9]);
            sig.has_keyid = true;
            continue;
        }
        switch (kind) {
            2 => {
                if (p.len != 5) return error.BadPacket;
                created = true;
            },
            33 => {
                if (p.len != 22 or p[1] != 4) return error.Unsupported;
                @memcpy(&sig.issuer, p[2..22]);
                issuer = true;
            },
            else => if (p[0] & 0x80 != 0) return error.Unsupported,
        }
    }
    if (hashed and !(created and issuer)) return error.BadPacket;
}

fn parseSig(body: []const u8) Error!Sig {
    var sig: Sig = undefined;
    sig.has_keyid = false;
    var r = Reader{ .b = body };
    if (try r.byte() != 4) return error.Unsupported;
    if (try r.byte() != 0x00) return error.Unsupported;
    if (try r.byte() != 1) return error.Unsupported;
    if (try r.byte() != 10) return error.Unsupported;
    const hl = try r.u16be();
    try subpackets(try r.take(hl), true, &sig);
    sig.hashed = body[0..r.i];
    const ul = try r.u16be();
    try subpackets(try r.take(ul), false, &sig);
    @memcpy(&sig.left16, try r.take(2));
    const s = try r.mpi(modulus_len);
    if (r.i != body.len) return error.BadPacket;
    @memset(&sig.s, 0);
    @memcpy(sig.s[modulus_len - s.len ..], s);
    return sig;
}

/// Checks the signature `raw` (the bytes of the packet) of `data`.
pub fn verifyRaw(key: Key, data: []const u8, raw: []const u8) Error!void {
    const sig = try parseSig(try onePacket(raw, 2));
    if (!std.crypto.timing_safe.eql([20]u8, sig.issuer, key.fingerprint)) return error.WrongKey;
    if (sig.has_keyid and !std.mem.eql(u8, &sig.keyid, key.fingerprint[12..20])) return error.WrongKey;
    var trailer: [6]u8 = .{ 4, 0xff, 0, 0, 0, 0 };
    std.mem.writeInt(u32, trailer[2..6], @intCast(sig.hashed.len), .big);
    var d: [Sha512.digest_length]u8 = undefined;
    var h = Sha512.init(.{});
    h.update(data);
    h.update(sig.hashed);
    h.update(&trailer);
    h.final(&d);
    if (!std.mem.eql(u8, d[0..2], &sig.left16)) return error.BadSignature;
    const pk = rsa.PublicKey.fromBytes(key.e[0..key.e_len], &key.n) catch return error.Unsupported;
    rsa.PKCS1v1_5Signature.concatVerify(modulus_len, &sig.s, &.{ data, sig.hashed, &trailer }, pk, Sha512) catch return error.BadSignature;
}

/// Checks the armored signature `armored` of `data` with `key`.
pub fn verify(key: Key, data: []const u8, armored: []const u8) Error!void {
    var buf: [max_armor]u8 = undefined;
    return verifyRaw(key, data, try dearmor(&buf, armored));
}

/// The file of one platform in a manifest of the releases of Claude Code:
/// `{"version": V, "platforms": {P: {"checksum": HEX, "size": N}}}`.
pub const Entry = struct {
    version: []const u8,
    sha256: [32]u8,
    size: u64,
};

/// The entry of `platform` in a signed manifest. Call it only after
/// `verify` of the manifest. `version` is in `arena`.
pub fn entry(arena: std.mem.Allocator, manifest: []const u8, platform: []const u8) Error!Entry {
    if (manifest.len > max_manifest) return error.BadManifest;
    const v = std.json.parseFromSliceLeaky(std.json.Value, arena, manifest, .{}) catch return error.BadManifest;
    if (v != .object) return error.BadManifest;
    const ver = v.object.get("version") orelse return error.BadManifest;
    const plats = v.object.get("platforms") orelse return error.BadManifest;
    if (ver != .string or plats != .object) return error.BadManifest;
    const p = plats.object.get(platform) orelse return error.BadManifest;
    if (p != .object) return error.BadManifest;
    const sum = p.object.get("checksum") orelse return error.BadManifest;
    const size = p.object.get("size") orelse return error.BadManifest;
    if (sum != .string or sum.string.len != 64 or size != .integer or size.integer <= 0) return error.BadManifest;
    var e: Entry = .{ .version = ver.string, .sha256 = undefined, .size = @intCast(size.integer) };
    _ = std.fmt.hexToBytes(&e.sha256, sum.string) catch return error.BadManifest;
    return e;
}

/// Checks the size and the SHA-256 of a file against its entry.
pub fn checkFile(e: Entry, data: []const u8) Error!void {
    if (data.len != e.size) return error.BadHash;
    var d: [32]u8 = undefined;
    Sha256.hash(data, &d, .{});
    if (!std.crypto.timing_safe.eql([32]u8, d, e.sha256)) return error.BadHash;
}

const t = std.testing;
const fixture_manifest = @embedFile("testdata/claude-code-2.1.333.json");
const fixture_sig = @embedFile("testdata/claude-code-2.1.333.json.sig");

test "the built-in key has the fingerprint of the vendor" {
    const k = claudeCodeKey();
    var hex: [40]u8 = undefined;
    _ = std.fmt.bufPrint(&hex, "{X}", .{&k.fingerprint}) catch unreachable;
    try t.expectEqualStrings(claude_code_fingerprint, &hex);
}

test "a signed manifest of the vendor passes, and its entry reads" {
    try verify(claudeCodeKey(), fixture_manifest, fixture_sig);
    var a = std.heap.ArenaAllocator.init(t.allocator);
    defer a.deinit();
    const e = try entry(a.allocator(), fixture_manifest, "linux-arm64");
    try t.expectEqualStrings("2.1.333", e.version);
    try t.expectEqual(@as(u64, 397076048), e.size);
    try t.expectError(error.BadManifest, entry(a.allocator(), fixture_manifest, "plan9-mips"));
    try t.expectError(error.BadHash, checkFile(e, "not the program"));
}

fn fixtureRaw(buf: []u8) []u8 {
    return dearmor(buf, fixture_sig) catch unreachable;
}

test "a changed manifest, a changed signature, and another key fail" {
    var m: [fixture_manifest.len]u8 = fixture_manifest.*;
    m[10] ^= 1;
    try t.expectError(error.BadSignature, verify(claudeCodeKey(), &m, fixture_sig));
    var buf: [max_armor]u8 = undefined;
    const r = fixtureRaw(&buf);
    // The last byte of the RSA value: a bad padding after the decryption.
    r[r.len - 1] ^= 1;
    try t.expectError(error.BadSignature, verifyRaw(claudeCodeKey(), fixture_manifest, r));
    var k = claudeCodeKey();
    k.fingerprint[0] ^= 1;
    try t.expectError(error.WrongKey, verify(k, fixture_manifest, fixture_sig));
}

test "a wrong algorithm, a truncation, and an extra packet fail" {
    var buf: [max_armor]u8 = undefined;
    const r = fixtureRaw(&buf);
    // Old format header of 3 bytes, then version, type, key algorithm, hash.
    const hash_at = 3 + 3;
    r[hash_at] = 8; // SHA-256
    try t.expectError(error.Unsupported, verifyRaw(claudeCodeKey(), fixture_manifest, r));
    r[hash_at] = 10;
    try t.expectError(error.BadPacket, verifyRaw(claudeCodeKey(), fixture_manifest, r[0 .. r.len - 1]));
    var more: [max_armor + 8]u8 = undefined;
    @memcpy(more[0..r.len], r);
    @memcpy(more[r.len..][0..3], &[_]u8{ 0xc2, 0x01, 0x00 });
    try t.expectError(error.BadPacket, verifyRaw(claudeCodeKey(), fixture_manifest, more[0 .. r.len + 3]));
    try t.expectError(error.BadArmor, verify(claudeCodeKey(), fixture_manifest, fixture_sig[0 .. fixture_sig.len / 2]));
    var arm: [fixture_sig.len]u8 = fixture_sig.*;
    const eq = std.mem.lastIndexOfScalar(u8, &arm, '=').?;
    arm[eq + 1] = if (arm[eq + 1] == 'A') 'B' else 'A';
    try t.expectError(error.BadArmor, verify(claudeCodeKey(), fixture_manifest, &arm));
}

test "fuzz: no changed signature passes or crashes" {
    var buf: [max_armor]u8 = undefined;
    const good = fixtureRaw(&buf);
    var prng = std.Random.DefaultPrng.init(0x7a74636c);
    const rnd = prng.random();
    var m: [max_armor]u8 = undefined;
    for (0..3000) |_| {
        var len = good.len;
        @memcpy(m[0..len], good);
        switch (rnd.intRangeAtMost(u8, 0, 2)) {
            0 => {
                const flips = rnd.intRangeAtMost(u8, 1, 4);
                for (0..flips) |_| m[rnd.uintLessThan(usize, len)] ^= @as(u8, 1) << rnd.int(u3);
            },
            1 => len = rnd.uintLessThan(usize, len),
            else => m[rnd.uintLessThan(usize, len)] = rnd.int(u8),
        }
        if (std.mem.eql(u8, m[0..len], good)) continue;
        if (verifyRaw(claudeCodeKey(), fixture_manifest, m[0..len])) |_| return error.TestUnexpectedResult else |_| {}
    }
    var k = claudeCodeKey();
    for (0..200) |_| {
        var p: [claude_code_packet.len]u8 = claude_code_packet.*;
        p[rnd.uintLessThan(usize, p.len)] ^= @as(u8, 1) << rnd.int(u3);
        k = parseKey(&p) catch continue;
        if (verify(k, fixture_manifest, fixture_sig)) |_| return error.TestUnexpectedResult else |_| {}
    }
}
