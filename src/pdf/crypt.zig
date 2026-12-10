//! The standard security handler of PDF (ISO 32000-2, 7.6.4): the
//! keys of revisions 2 to 6 from a user or an owner password, the key
//! of each object, and RC4 and AES in CBC mode for strings and streams.
//! `create` makes the entries of the encryption dictionary of a new file
//! from random bytes that the caller gives.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Md5 = std.crypto.hash.Md5;
const Sha256 = std.crypto.hash.sha2.Sha256;
const Sha384 = std.crypto.hash.sha2.Sha384;
const Sha512 = std.crypto.hash.sha2.Sha512;
const Aes128 = std.crypto.core.aes.Aes128;
const Aes256 = std.crypto.core.aes.Aes256;

pub const Error = error{ OutOfMemory, Password, Unsupported };

/// The cipher of strings or of streams.
pub const Method = enum { none, rc4, aesv2, aesv3 };

/// The padding of a password of revisions 2 to 4 (Algorithm 2).
const pad = [32]u8{
    0x28, 0xBF, 0x4E, 0x5E, 0x4E, 0x75, 0x8A, 0x41, 0x64, 0x00, 0x4E, 0x56, 0xFF, 0xFA, 0x01, 0x08,
    0x2E, 0x2E, 0x00, 0xB6, 0xD0, 0x68, 0x3E, 0x80, 0x2F, 0x0C, 0xA9, 0xFE, 0x64, 0x53, 0x69, 0x7A,
};

/// The permissions of `/P`, by bit (from 1).
pub const Permission = enum(u5) {
    print = 3,
    modify = 4,
    copy = 5,
    annotate = 6,
    fill = 9,
    accessibility = 10,
    assemble = 11,
    @"print-high" = 12,
};

/// `/P` with the permissions of `allowed` and the reserved bits set.
pub fn permissionBits(allowed: []const Permission) i32 {
    var p: u32 = 0xFFFFF0C0;
    for (allowed) |x| p |= @as(u32, 1) << (@backingInt(x) - 1);
    return @bitCast(p);
}

pub fn allows(p: i32, x: Permission) bool {
    return @as(u32, @bitCast(p)) & (@as(u32, 1) << (@backingInt(x) - 1)) != 0;
}

/// The entries of an encryption dictionary that the handler reads.
pub const Params = struct {
    v: i64 = 0,
    r: i64 = 0,
    /// `/Length` in bits.
    length: i64 = 40,
    o: []const u8 = "",
    u: []const u8 = "",
    oe: []const u8 = "",
    ue: []const u8 = "",
    perms: []const u8 = "",
    p: i64 = 0,
    encrypt_metadata: bool = true,
    /// The methods of `/StmF` and `/StrF` (V 4 and 5).
    stm: Method = .rc4,
    str: Method = .rc4,
    /// The method of embedded files, `/EFF`: the method of streams when
    /// the dictionary has none.
    eff: ?Method = null,
    /// The first element of the `/ID` of the trailer.
    id0: []const u8 = "",
};

pub const Security = struct {
    r: u8,
    key: [32]u8 = @splat(0),
    key_len: usize,
    stm: Method,
    str: Method,
    eff: Method = .none,
    p: i32,
    /// No password opened the keys of a file that encrypts only its
    /// embedded files: the document reads, and its embedded files stay
    /// encrypted.
    locked: bool = false,
    encrypt_metadata: bool,
    /// The password was the owner password.
    owner: bool = false,
    /// `/Perms` of revision 6 did not match the key and `/P`.
    perms_bad: bool = false,

    /// The key of an object (Algorithm 1). AESV3 has the key of the file.
    pub fn objectKey(s: *const Security, num: u32, gen: u16, m: Method, out: *[32]u8) []const u8 {
        if (m == .aesv3) {
            @memcpy(out[0..32], s.key[0..32]);
            return out[0..32];
        }
        var h = Md5.init(.{});
        h.update(s.key[0..s.key_len]);
        h.update(std.mem.asBytes(&std.mem.nativeToLittle(u32, num))[0..3]);
        h.update(std.mem.asBytes(&std.mem.nativeToLittle(u16, gen)));
        if (m == .aesv2) h.update("sAlT");
        var d: [16]u8 = undefined;
        h.final(&d);
        const n = @min(s.key_len + 5, 16);
        @memcpy(out[0..n], d[0..n]);
        return out[0..n];
    }

    /// The plain data of a string or stream of the object `num gen`.
    pub fn decrypt(s: *const Security, a: std.mem.Allocator, m: Method, num: u32, gen: u16, data: []const u8) ![]u8 {
        var kb: [32]u8 = undefined;
        const key = s.objectKey(num, gen, m, &kb);
        return switch (m) {
            .none => a.dupe(u8, data),
            .rc4 => blk: {
                const out = try a.dupe(u8, data);
                rc4(key, out);
                break :blk out;
            },
            .aesv2, .aesv3 => aesDecrypt(a, key, data),
        };
    }

    /// The encrypted data of a string or stream of the object `num gen`.
    /// AES needs 16 random bytes for its IV.
    pub fn encrypt(s: *const Security, a: std.mem.Allocator, m: Method, num: u32, gen: u16, data: []const u8, iv: [16]u8) ![]u8 {
        var kb: [32]u8 = undefined;
        const key = s.objectKey(num, gen, m, &kb);
        return switch (m) {
            .none => a.dupe(u8, data),
            .rc4 => blk: {
                const out = try a.dupe(u8, data);
                rc4(key, out);
                break :blk out;
            },
            .aesv2, .aesv3 => aesEncrypt(a, key, data, iv),
        };
    }
};

// ---- Ciphers ----

pub fn rc4(key: []const u8, data: []u8) void {
    var st: [256]u8 = undefined;
    for (&st, 0..) |*x, i| x.* = @intCast(i);
    var j: u8 = 0;
    for (0..256) |i| {
        j +%= st[i] +% key[i % key.len];
        std.mem.swap(u8, &st[i], &st[j]);
    }
    var i: u8 = 0;
    j = 0;
    for (data) |*b| {
        i +%= 1;
        j +%= st[i];
        std.mem.swap(u8, &st[i], &st[j]);
        b.* ^= st[st[i] +% st[j]];
    }
}

fn cbcDecrypt(comptime A: type, key: []const u8, iv: [16]u8, data: []u8) void {
    const ctx = A.initDec(key[0 .. A.key_bits / 8].*);
    var prev = iv;
    var i: usize = 0;
    while (i + 16 <= data.len) : (i += 16) {
        const c: [16]u8 = data[i..][0..16].*;
        var p: [16]u8 = undefined;
        ctx.decrypt(&p, &c);
        for (&p, prev) |*x, y| x.* ^= y;
        data[i..][0..16].* = p;
        prev = c;
    }
}

fn cbcEncrypt(comptime A: type, key: []const u8, iv: [16]u8, data: []u8) void {
    const ctx = A.initEnc(key[0 .. A.key_bits / 8].*);
    var prev = iv;
    var i: usize = 0;
    while (i + 16 <= data.len) : (i += 16) {
        var p: [16]u8 = data[i..][0..16].*;
        for (&p, prev) |*x, y| x.* ^= y;
        ctx.encrypt(&prev, &p);
        data[i..][0..16].* = prev;
    }
}

/// A key of AES: 32 bytes stay, and another length is padded or cut to
/// 16 bytes. A damaged file can give a key of 10 bytes for AESV2.
fn aesKey(key: []const u8, buf: *[32]u8) []const u8 {
    if (key.len == 32) return key;
    buf.* = @splat(0);
    const n = @min(key.len, 16);
    @memcpy(buf[0..n], key[0..n]);
    return buf[0..16];
}

fn cbcDecryptKey(key0: []const u8, iv: [16]u8, data: []u8) void {
    var kb: [32]u8 = undefined;
    const key = aesKey(key0, &kb);
    if (key.len == 32) cbcDecrypt(Aes256, key, iv, data) else cbcDecrypt(Aes128, key, iv, data);
}

/// AES-CBC with the IV in the first 16 bytes and the padding of PKCS #5.
/// Data that is not a whole count of blocks loses its last part, and a
/// bad padding stays, as other readers do with damaged files.
fn aesDecrypt(a: std.mem.Allocator, key: []const u8, data: []const u8) ![]u8 {
    if (data.len < 32) return a.alloc(u8, 0);
    const n = (data.len - 16) / 16 * 16;
    const out = try a.dupe(u8, data[16..][0..n]);
    cbcDecryptKey(key, data[0..16].*, out);
    const last = out[n - 1];
    if (last >= 1 and last <= 16) {
        for (out[n - last ..]) |b| if (b != last) return out;
        return a.realloc(out, n - last) catch out[0 .. n - last];
    }
    return out;
}

fn aesEncrypt(a: std.mem.Allocator, key0: []const u8, data: []const u8, iv: [16]u8) ![]u8 {
    var kb: [32]u8 = undefined;
    const key = aesKey(key0, &kb);
    const padn = 16 - data.len % 16;
    const out = try a.alloc(u8, 16 + data.len + padn);
    out[0..16].* = iv;
    @memcpy(out[16..][0..data.len], data);
    @memset(out[16 + data.len ..], @intCast(padn));
    if (key.len == 32) cbcEncrypt(Aes256, key, iv, out[16..]) else cbcEncrypt(Aes128, key, iv, out[16..]);
    return out;
}

// ---- Revisions 2 to 4 ----

fn padded(pw: []const u8) [32]u8 {
    var out: [32]u8 = undefined;
    const n = @min(pw.len, 32);
    @memcpy(out[0..n], pw[0..n]);
    @memcpy(out[n..], pad[0 .. 32 - n]);
    return out;
}

fn keyLen(p: Params) usize {
    if (p.r == 2) return 5;
    // AESV2 has a key of 128 bits, whatever /Length says.
    if (p.v >= 4 and (p.stm == .aesv2 or p.str == .aesv2)) return 16;
    // A length of 5 to 16 is in bytes, as some writers give it.
    const bits = std.math.clamp(if (p.length >= 5 and p.length <= 16) p.length * 8 else p.length, 40, 128);
    return @intCast(@divFloor(bits, 8));
}

/// The key of the file from a user password (Algorithm 2).
fn fileKey(p: Params, upw: [32]u8, out: *[32]u8) usize {
    const n = keyLen(p);
    var h = Md5.init(.{});
    h.update(&upw);
    h.update(p.o[0..@min(p.o.len, 32)]);
    h.update(std.mem.asBytes(&std.mem.nativeToLittle(u32, @as(u32, @truncate(@as(u64, @bitCast(p.p)))))));
    h.update(p.id0);
    if (p.r >= 4 and !p.encrypt_metadata) h.update(&.{ 0xff, 0xff, 0xff, 0xff });
    var d: [16]u8 = undefined;
    h.final(&d);
    if (p.r >= 3) {
        for (0..50) |_| Md5.hash(d[0..n], &d, .{});
    }
    @memcpy(out[0..n], d[0..n]);
    return n;
}

/// `/U` of a key (Algorithms 4 and 5): 32 bytes, of which revisions 3
/// and 4 check the first 16.
fn userEntry(p: Params, key: []const u8) [32]u8 {
    if (p.r == 2) {
        var u = pad;
        rc4(key, &u);
        return u;
    }
    var h = Md5.init(.{});
    h.update(&pad);
    h.update(p.id0);
    var x: [32]u8 = @splat(0);
    h.final(x[0..16]);
    xorRounds(key, x[0..16], 0, 19);
    return x;
}

/// RC4 with the key and then with the key XOR i, for i from `from` to
/// `to` in that order.
fn xorRounds(key: []const u8, data: []u8, from: u8, to: u8) void {
    var k: [16]u8 = undefined;
    var i: i16 = from;
    const step: i16 = if (to >= from) 1 else -1;
    while (true) : (i += step) {
        for (key, 0..) |b, j| k[j] = b ^ @as(u8, @intCast(i));
        rc4(k[0..key.len], data);
        if (i == to) break;
    }
}

/// The RC4 key from an owner password (Algorithm 3, steps a to d).
fn ownerKey(p: Params, opw: []const u8, out: *[16]u8) usize {
    const n = keyLen(p);
    var d: [16]u8 = undefined;
    Md5.hash(&padded(opw), &d, .{});
    if (p.r >= 3) {
        for (0..50) |_| Md5.hash(&d, &d, .{});
    }
    @memcpy(out[0..n], d[0..n]);
    return n;
}

fn tryUser(p: Params, upw: [32]u8, s: *Security) bool {
    s.key_len = fileKey(p, upw, &s.key);
    const u = userEntry(p, s.key[0..s.key_len]);
    const m: usize = if (p.r == 2) 32 else 16;
    if (p.u.len < m) return false;
    return std.crypto.timing_safe.eql([16]u8, u[0..16].*, p.u[0..16].*) and
        (m == 16 or std.crypto.timing_safe.eql([16]u8, u[16..32].*, p.u[16..32].*));
}

fn tryOwner(p: Params, opw: []const u8, s: *Security) bool {
    if (p.o.len < 32) return false;
    var kb: [16]u8 = undefined;
    const n = ownerKey(p, opw, &kb);
    var x: [32]u8 = p.o[0..32].*;
    if (p.r == 2) rc4(kb[0..n], &x) else xorRounds(kb[0..n], &x, 19, 0);
    return tryUser(p, x, s);
}

// ---- Revisions 5 and 6 ----

/// The hash of a password (Algorithm 2.A of revision 5, 2.B of 6).
fn hash(r: i64, pw: []const u8, salt: []const u8, udata: []const u8) [32]u8 {
    var k: [64]u8 = undefined;
    var h = Sha256.init(.{});
    h.update(pw);
    h.update(salt);
    h.update(udata);
    h.final(k[0..32]);
    if (r == 5) return k[0..32].*;
    var klen: usize = 32;
    // At most 127 + 64 + 48 bytes, 64 times.
    var k1: [(127 + 64 + 48) * 64]u8 = undefined;
    var i: usize = 0;
    var last: u8 = 0;
    while (i < 64 or last > i - 32) : (i += 1) {
        const one = pw.len + klen + udata.len;
        for (0..64) |j| {
            const at = k1[j * one ..];
            @memcpy(at[0..pw.len], pw);
            @memcpy(at[pw.len..][0..klen], k[0..klen]);
            @memcpy(at[pw.len + klen ..][0..udata.len], udata);
        }
        const e = k1[0 .. one * 64];
        cbcEncrypt(Aes128, k[0..16], k[16..32].*, e);
        var sum: u32 = 0;
        for (e[0..16]) |b| sum += b;
        switch (sum % 3) {
            0 => {
                Sha256.hash(e, k[0..32], .{});
                klen = 32;
            },
            1 => {
                Sha384.hash(e, k[0..48], .{});
                klen = 48;
            },
            else => {
                Sha512.hash(e, k[0..64], .{});
                klen = 64;
            },
        }
        last = e[e.len - 1];
    }
    return k[0..32].*;
}

fn try56(p: Params, pw: []const u8, s: *Security, owner: bool) bool {
    const entry = if (owner) p.o else p.u;
    const key_entry = if (owner) p.oe else p.ue;
    if (entry.len < 48 or key_entry.len < 32 or (owner and p.u.len < 48)) return false;
    const udata: []const u8 = if (owner) p.u[0..48] else "";
    const h = hash(p.r, pw, entry[32..40], udata);
    if (!std.crypto.timing_safe.eql([32]u8, h, entry[0..32].*)) return false;
    const ik = hash(p.r, pw, entry[40..48], udata);
    var fk: [32]u8 = key_entry[0..32].*;
    cbcDecrypt(Aes256, &ik, @splat(0), &fk);
    s.key = fk;
    s.key_len = 32;
    return true;
}

/// Checks `/Perms` against the key (Algorithm 13).
fn checkPerms(p: Params, s: *Security) void {
    if (p.perms.len < 16) {
        s.perms_bad = true;
        return;
    }
    const ctx = Aes256.initDec(s.key);
    var b: [16]u8 = undefined;
    ctx.decrypt(&b, p.perms[0..16]);
    const pv: u32 = std.mem.readInt(u32, b[0..4], .little);
    s.perms_bad = !std.mem.eql(u8, b[9..12], "adb") or pv != @as(u32, @truncate(@as(u64, @bitCast(p.p))));
}

// ---- Opening ----

/// A password of revisions 2 to 4: the bytes of PDFDocEncoding, which
/// is Latin-1 for the characters below U+0100.
fn latin1(pw: []const u8, out: *[32]u8) []const u8 {
    var n: usize = 0;
    var view = std.unicode.Utf8View.init(pw) catch return pw[0..@min(pw.len, 32)];
    var it = view.iterator();
    while (it.nextCodepoint()) |c| {
        if (n == 32) break;
        if (c > 0xFF) return pw[0..@min(pw.len, 32)];
        out[n] = @intCast(c);
        n += 1;
    }
    return out[0..n];
}

/// The security of a file from the entries of its encryption dictionary
/// and a password: the user password, else the owner password. An
/// empty password opens a file with no user password.
pub fn open(p: Params, password: []const u8) Error!Security {
    var s: Security = .{
        .r = 0,
        .key_len = 0,
        .stm = p.stm,
        .str = p.str,
        .eff = p.eff orelse p.stm,
        .p = @truncate(p.p),
        .encrypt_metadata = p.encrypt_metadata,
    };
    switch (p.r) {
        2, 3, 4 => {
            s.r = @intCast(p.r);
            if (p.v < 4) {
                s.stm = .rc4;
                s.str = .rc4;
                s.eff = .rc4;
            }
            var lb: [32]u8 = undefined;
            const pw = latin1(password, &lb);
            if (tryUser(p, padded(pw), &s)) return s;
            if (tryOwner(p, pw, &s)) {
                s.owner = true;
                return s;
            }
            return error.Password;
        },
        5, 6 => {
            s.r = @intCast(p.r);
            // The password as given, then after SASLprep.
            var buf: [512]u8 = undefined;
            const prepped = saslprep(password, &buf);
            for ([2][]const u8{ password, prepped }, 0..) |cand, i| {
                if (i == 1 and std.mem.eql(u8, cand, password)) break;
                const pw = cand[0..@min(cand.len, 127)];
                if (try56(p, pw, &s, true)) {
                    s.owner = true;
                } else if (!try56(p, pw, &s, false)) continue;
                checkPerms(p, &s);
                return s;
            }
            return error.Password;
        },
        else => return error.Unsupported,
    }
}

/// SASLprep (RFC 4013) of a password of revisions 5 and 6, for the
/// characters that passwords have: those of table B.1 go, the spaces of
/// table C.1.2 are U+0020, and the forms of NFKC of Latin-1, of the
/// full-width forms, and of the ligatures of Latin are applied. A
/// password that is not UTF-8 stays as it is.
pub fn saslprep(pw: []const u8, buf: *[512]u8) []const u8 {
    var n: usize = 0;
    var view = std.unicode.Utf8View.init(pw) catch return pw;
    var it = view.iterator();
    while (it.nextCodepoint()) |c| {
        const repl: []const u21 = switch (c) {
            0x00AD, 0x034F, 0x1806, 0x180B...0x180D, 0x200B...0x200D, 0x2060, 0xFE00...0xFE0F, 0xFEFF => &.{},
            0x00A0, 0x1680, 0x2000...0x200A, 0x202F, 0x205F, 0x3000 => &.{' '},
            0x00AA => &.{'a'},
            0x00BA => &.{'o'},
            0x00B2 => &.{'2'},
            0x00B3 => &.{'3'},
            0x00B9 => &.{'1'},
            0x00B5 => &.{0x03BC},
            0x00BC => &.{ '1', 0x2044, '4' },
            0x00BD => &.{ '1', 0x2044, '2' },
            0x00BE => &.{ '3', 0x2044, '4' },
            0xFB00 => &.{ 'f', 'f' },
            0xFB01 => &.{ 'f', 'i' },
            0xFB02 => &.{ 'f', 'l' },
            0xFB03 => &.{ 'f', 'f', 'i' },
            0xFB04 => &.{ 'f', 'f', 'l' },
            0xFB05, 0xFB06 => &.{ 's', 't' },
            else => &.{},
        };
        const one = [1]u21{if (c >= 0xFF01 and c <= 0xFF5E) c - 0xFF01 + 0x21 else c};
        const keep = switch (c) {
            0x00AD, 0x034F, 0x1806, 0x180B...0x180D, 0x200B...0x200D, 0x2060, 0xFE00...0xFE0F, 0xFEFF => false,
            else => repl.len == 0,
        };
        for (if (keep) &one else repl) |x| {
            var e: [4]u8 = undefined;
            const k = std.unicode.utf8Encode(x, &e) catch continue;
            if (n + k > buf.len) return buf[0..n];
            @memcpy(buf[n..][0..k], e[0..k]);
            n += k;
        }
    }
    return buf[0..n];
}

// ---- Making ----

pub const Made = struct {
    security: Security,
    o: [48]u8,
    u: [48]u8,
    oe: [32]u8,
    ue: [32]u8,
    perms: [16]u8,
    /// The length of `/O` and `/U`: 32 for revision 4, 48 for 6.
    ou_len: usize,
};

/// The security of a new file: revision 4 with AESV2 and a 128-bit key,
/// or revision 6 with AESV3 and a 256-bit key. Revisions 2 and 3 with
/// RC4 are for tests of the reader. `rand` gives 64 random bytes. `id0`
/// is the first element of `/ID` of the file.
pub fn create(r: u8, user: []const u8, owner: []const u8, p: i32, id0: []const u8, rand: *const [64]u8) Made {
    var made: Made = .{
        .security = .{ .r = r, .key_len = 0, .stm = .aesv2, .str = .aesv2, .p = p, .encrypt_metadata = true },
        .o = @splat(0),
        .u = @splat(0),
        .oe = @splat(0),
        .ue = @splat(0),
        .perms = @splat(0),
        .ou_len = 32,
    };
    if (r == 6) {
        const up = user[0..@min(user.len, 127)];
        const op = owner[0..@min(owner.len, 127)];
        const fk = rand[0..32].*;
        made.security.key = fk;
        made.security.key_len = 32;
        made.security.stm = .aesv3;
        made.security.str = .aesv3;
        made.ou_len = 48;
        // U: the hash, the validation salt, and the key salt.
        @memcpy(made.u[32..48], rand[32..48]);
        made.u[0..32].* = hash(6, up, made.u[32..40], "");
        made.ue = fk;
        cbcEncrypt(Aes256, &hash(6, up, made.u[40..48], ""), @splat(0), &made.ue);
        @memcpy(made.o[32..48], rand[48..64]);
        made.o[0..32].* = hash(6, op, made.o[32..40], &made.u);
        made.oe = fk;
        cbcEncrypt(Aes256, &hash(6, op, made.o[40..48], &made.u), @splat(0), &made.oe);
        var b: [16]u8 = undefined;
        std.mem.writeInt(u32, b[0..4], @bitCast(p), .little);
        @memset(b[4..8], 0xff);
        b[8] = 'T';
        @memcpy(b[9..12], "adb");
        @memcpy(b[12..16], rand[60..64]);
        Aes256.initEnc(fk).encrypt(&made.perms, &b);
        return made;
    }
    // Revisions 2 to 4 (Algorithms 3, 2, and 5).
    var lbu: [32]u8 = undefined;
    var lbo: [32]u8 = undefined;
    const up = latin1(user, &lbu);
    const op = latin1(owner, &lbo);
    const params: Params = .{ .v = if (r == 2) 1 else if (r == 3) 2 else 4, .r = r, .length = if (r == 2) 40 else 128, .p = p, .id0 = id0 };
    if (r < 4) {
        made.security.stm = .rc4;
        made.security.str = .rc4;
    }
    var ok: [16]u8 = undefined;
    const n = ownerKey(params, op, &ok);
    var o = padded(up);
    if (r == 2) rc4(ok[0..n], &o) else xorRounds(ok[0..n], &o, 0, 19);
    @memcpy(made.o[0..32], &o);
    var p2 = params;
    p2.o = made.o[0..32];
    made.security.key_len = fileKey(p2, padded(up), &made.security.key);
    const u = userEntry(p2, made.security.key[0..made.security.key_len]);
    if (r == 2) {
        @memcpy(made.u[0..32], &u);
    } else {
        @memcpy(made.u[0..16], u[0..16]);
        @memcpy(made.u[16..32], rand[32..48]);
    }
    return made;
}

const t = std.testing;

test "SASLprep of a password" {
    var buf: [512]u8 = undefined;
    try t.expectEqualStrings("SaSLprep", saslprep("S\u{AA}SL\u{AD}prep", &buf));
    try t.expectEqualStrings("a b", saslprep("a\u{A0}b", &buf));
    try t.expectEqualStrings("AB fi", saslprep("\u{FF21}\u{FF22} \u{FB01}", &buf));
    try t.expectEqualStrings("æøå", saslprep("æøå", &buf));
    try t.expectEqualStrings("\xff\xfe", saslprep("\xff\xfe", &buf));
}

test "RC4 and the padding of a password" {
    var d = "Plaintext".*;
    rc4("Key", &d);
    try t.expectEqualSlices(u8, &.{ 0xBB, 0xF3, 0x16, 0xE8, 0xD9, 0x40, 0xAF, 0x0A, 0xD3 }, &d);
    try t.expectEqualSlices(u8, "ab" ++ pad[0..30], &padded("ab"));
}

test "AES-CBC with the padding of PKCS #5 goes and comes back" {
    const a = t.allocator;
    const key: [16]u8 = @splat(7);
    for ([_][]const u8{ "", "x", "0123456789abcdef", "a longer text of more than one block" }) |msg| {
        const c = try aesEncrypt(a, &key, msg, @splat(3));
        defer a.free(c);
        try t.expect(c.len % 16 == 0 and c.len > msg.len);
        const p = try aesDecrypt(a, &key, c);
        defer a.free(p);
        try t.expectEqualStrings(msg, p);
    }
    // A cut cipher text gives a shorter text and no error.
    const p = try aesDecrypt(a, &key, "short");
    defer a.free(p);
    try t.expectEqual(0, p.len);
}

test "the files of revision 4 and 6 open with each password, and not with a wrong one" {
    var rand: [64]u8 = undefined;
    for (&rand, 0..) |*b, i| b.* = @intCast(i * 7 % 256);
    const id0 = "0123456789abcdef";
    const perm = permissionBits(&.{ .print, .accessibility });
    for ([_]u8{ 4, 6 }) |r| {
        const m = create(r, "user", "owner", perm, id0, &rand);
        const p: Params = .{
            .v = if (r == 6) 5 else 4,
            .r = r,
            .length = if (r == 6) 256 else 128,
            .o = m.o[0..m.ou_len],
            .u = m.u[0..m.ou_len],
            .oe = &m.oe,
            .ue = &m.ue,
            .perms = &m.perms,
            .p = perm,
            .stm = m.security.stm,
            .str = m.security.str,
            .id0 = id0,
        };
        const su = try open(p, "user");
        try t.expect(!su.owner and !su.perms_bad);
        try t.expectEqualSlices(u8, m.security.key[0..m.security.key_len], su.key[0..su.key_len]);
        const so = try open(p, "owner");
        try t.expect(so.owner);
        try t.expectEqualSlices(u8, su.key[0..su.key_len], so.key[0..so.key_len]);
        try t.expectError(error.Password, open(p, "nope"));
        try t.expectError(error.Password, open(p, ""));
        // A string of an object goes and comes back.
        const c = try su.encrypt(t.allocator, su.str, 12, 0, "secret", @splat(9));
        defer t.allocator.free(c);
        const back = try so.decrypt(t.allocator, so.str, 12, 0, c);
        defer t.allocator.free(back);
        try t.expectEqualStrings("secret", back);
        try t.expect(allows(su.p, .print) and !allows(su.p, .copy));
    }
}

test "revisions 2 and 3 with RC4, from the owner password to the user password" {
    // A file of revision 3 made with the algorithms of the standard: O
    // from the owner password, then the key and U from the user password.
    const id0 = "fedcba9876543210";
    inline for (.{ 2, 3 }) |r| {
        var p: Params = .{ .v = if (r == 2) 1 else 2, .r = r, .length = if (r == 2) 40 else 128, .p = permissionBits(&.{.print}), .id0 = id0 };
        var ok: [16]u8 = undefined;
        const n = ownerKey(p, "boss", &ok);
        var o = padded("reader");
        if (r == 2) rc4(ok[0..n], &o) else xorRounds(ok[0..n], &o, 0, 19);
        p.o = &o;
        var key: [32]u8 = undefined;
        const kn = fileKey(p, padded("reader"), &key);
        const u = userEntry(p, key[0..kn]);
        p.u = &u;
        const s1 = try open(p, "reader");
        try t.expect(!s1.owner);
        const s2 = try open(p, "boss");
        try t.expect(s2.owner);
        try t.expectEqualSlices(u8, s1.key[0..s1.key_len], s2.key[0..s2.key_len]);
        try t.expectError(error.Password, open(p, "x"));
    }
}

test "AES with a key of a damaged file: a short key and a long one" {
    const a = t.allocator;
    var s: Security = .{ .r = 4, .key_len = 5, .stm = .aesv2, .str = .aesv2, .p = -1, .encrypt_metadata = true };
    s.key[0..5].* = "short".*;
    const c = try s.encrypt(a, .aesv2, 1, 0, "data", @splat(1));
    defer a.free(c);
    const p = try s.decrypt(a, .aesv2, 1, 0, c);
    defer a.free(p);
    try t.expectEqualStrings("data", p);
    // A key of 20 bytes for AESV3 is cut, and works the same way.
    var kb: [32]u8 = undefined;
    try t.expectEqual(16, aesKey("01234567890123456789", &kb).len);
}

test "a damaged encryption dictionary gives an error and no crash" {
    try t.expectError(error.Unsupported, open(.{ .r = 9 }, ""));
    try t.expectError(error.Password, open(.{ .r = 3, .o = "short" }, ""));
    try t.expectError(error.Password, open(.{ .r = 6, .u = "short" }, ""));
    try t.expectError(error.Password, open(.{ .r = 4, .length = -5 }, ""));
}
