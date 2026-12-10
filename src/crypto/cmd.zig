//! The module ztcl::crypto: hashes, HMACs, and signatures on bytes.
//!
//! `hash` gives the SHA-256, SHA-384, or SHA-512 digest of the bytes of
//! a value (FIPS 180-4), and `hmac` gives the HMAC of the bytes with a
//! key (RFC 2104), from `std.crypto.hash.sha2` and
//! `std.crypto.auth.hmac.sha2`. Each byte of the data is one character
//! below 256, as `binary` gives it, so the commands are binary safe.
//!
//! `verify` checks an Ed25519 signature (RFC 8032) or an ECDSA signature
//! on P-256 with SHA-256 (FIPS 186-5) of a message. `sign` makes the
//! Ed25519 signature of a message with a given seed of 32 bytes, and
//! `pubkey` gives the public key of a seed. Each primitive is from
//! `std.crypto`: `sign.Ed25519` and `sign.ecdsa.EcdsaP256Sha256`.
//!
//! The commands are pure functions of their arguments. They read no
//! entropy: Ed25519 signs with no noise, so a seed and a message give
//! the same signature each time. So the module needs no capability, and
//! the default interpreter has it. A command that makes a new key needs
//! entropy and is not in this module.
//!
//! The arguments and the results are byte strings, as `binary` gives
//! them. A key is raw bytes: 32 bytes for Ed25519, and a SEC 1 point of
//! 33 or 65 bytes for P-256. An ECDSA signature is DER by default, as
//! X.509 and WebAuthn give it, or the 64 bytes of r and s with
//! `-encoding raw`.
//!
//! Each command charges one compute unit for each 4,096 bytes of the
//! message, and 64 units for the work on the curve.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("../interp.zig");
const mods = @import("../modules.zig");
const cmds = @import("../cmds.zig");
const more = @import("../more.zig");
const value = @import("../value.zig");
const Interp = interp.Interp;
const Value = value.Value;
const Error = interp.Error;
const Cmd = interp.Cmd;
const Ed25519 = std.crypto.sign.Ed25519;
const P256 = std.crypto.sign.ecdsa.EcdsaP256Sha256;

const modules_list = [_]mods.Module{.{
    .name = "ztcl::crypto",
    .version = "1.0",
    .install = install,
    .script =
    \\namespace eval ::ztcl::crypto {
    \\    namespace export verify sign pubkey hash hmac
    \\    namespace ensemble create
    \\}
    ,
}};

pub const modules: []const mods.Module = &modules_list;

fn install(it: *Interp) Error!void {
    try it.register("ztcl::crypto::verify", cmdVerify);
    try it.register("ztcl::crypto::sign", cmdSign);
    try it.register("ztcl::crypto::pubkey", cmdPubkey);
    try it.register("ztcl::crypto::hash", cmdHash);
    try it.register("ztcl::crypto::hmac", cmdHmac);
}

/// The compute units of one curve operation.
const curve_units = 64;

fn charge(it: *Interp, msg: []const u8) Error!void {
    try cmds.chargeWork(it, msg.len);
    try it.spendUnits(curve_units);
}

const Alg = enum { ed25519, @"ecdsa-p256-sha256" };

fn algOf(it: *Interp, v: Value) Error!Alg {
    const s = try it.str(v);
    return std.meta.stringToEnum(Alg, s) orelse
        it.failCode("ZTCL CRYPTO ALG", "bad algorithm \"{s}\": must be ed25519 or ecdsa-p256-sha256", .{s});
}

fn badKey(it: *Interp, comptime text: []const u8) Error {
    return it.failCode("ZTCL CRYPTO KEY", text, .{});
}

/// ztcl::crypto verify ?-encoding der|raw? ALG PUBLIC MESSAGE SIGNATURE
fn cmdVerify(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    const usage = "ztcl::crypto verify ?-encoding der|raw? algorithm publickey message signature";
    var args = argv[1..];
    var raw = false;
    if (args.len == 6) {
        if (!std.mem.eql(u8, try it.str(args[0]), "-encoding")) return it.failCode("TCL LOOKUP INDEX option", "bad option \"{s}\": must be -encoding", .{try it.str(args[0])});
        const e = try it.str(args[1]);
        if (std.mem.eql(u8, e, "raw")) {
            raw = true;
        } else if (!std.mem.eql(u8, e, "der")) {
            return it.failCode("TCL LOOKUP INDEX value", "bad encoding \"{s}\": must be der or raw", .{e});
        }
        args = args[2..];
    } else if (args.len != 4) return it.wrongArgs(usage);
    const alg = try algOf(it, args[0]);
    const pk = try more.bytesOf(it, args[1]);
    const msg = try more.bytesOf(it, args[2]);
    const sig = try more.bytesOf(it, args[3]);
    try charge(it, msg);
    const ok = switch (alg) {
        .ed25519 => blk: {
            if (raw) return it.failCode("ZTCL CRYPTO ENCODING", "-encoding is for ecdsa-p256-sha256", .{});
            if (pk.len != Ed25519.PublicKey.encoded_length) return badKey(it, "an Ed25519 public key is 32 bytes");
            if (sig.len != Ed25519.Signature.encoded_length) break :blk false;
            const key = Ed25519.PublicKey.fromBytes(pk[0..32].*) catch return badKey(it, "the bytes are no Ed25519 public key");
            const s = Ed25519.Signature.fromBytes(sig[0..64].*);
            s.verify(msg, key) catch break :blk false;
            break :blk true;
        },
        .@"ecdsa-p256-sha256" => blk: {
            const key = P256.PublicKey.fromSec1(pk) catch return badKey(it, "the bytes are no SEC 1 point of P-256");
            const s = if (raw) r: {
                if (sig.len != P256.Signature.encoded_length) break :blk false;
                break :r P256.Signature.fromBytes(sig[0..64].*);
            } else P256.Signature.fromDer(sig) catch break :blk false;
            s.verify(msg, key) catch break :blk false;
            break :blk true;
        },
    };
    return .{ .int = @intFromBool(ok) };
}

fn seedOf(it: *Interp, v: Value) Error!Ed25519.KeyPair {
    const seed = try more.bytesOf(it, v);
    if (seed.len != Ed25519.KeyPair.seed_length) return badKey(it, "an Ed25519 seed is 32 bytes");
    return Ed25519.KeyPair.generateDeterministic(seed[0..32].*) catch badKey(it, "the seed gives no key");
}

fn edOnly(it: *Interp, v: Value) Error!void {
    const s = try it.str(v);
    if (!std.mem.eql(u8, s, "ed25519")) return it.failCode("ZTCL CRYPTO ALG", "bad algorithm \"{s}\": must be ed25519", .{s});
}

/// ztcl::crypto sign ed25519 SEED MESSAGE
fn cmdSign(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 4) return it.wrongArgs("ztcl::crypto sign algorithm seed message");
    try edOnly(it, argv[1]);
    const kp = try seedOf(it, argv[2]);
    const msg = try more.bytesOf(it, argv[3]);
    try charge(it, msg);
    const sig = kp.sign(msg, null) catch return badKey(it, "the seed gives no key");
    return more.bytesValue(it, try it.alloc().dupe(u8, &sig.toBytes()));
}

/// ztcl::crypto pubkey ed25519 SEED
fn cmdPubkey(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 3) return it.wrongArgs("ztcl::crypto pubkey algorithm seed");
    try edOnly(it, argv[1]);
    const kp = try seedOf(it, argv[2]);
    try charge(it, "");
    return more.bytesValue(it, try it.alloc().dupe(u8, &kp.public_key.toBytes()));
}

const sha2 = std.crypto.hash.sha2;
const hmac2 = std.crypto.auth.hmac.sha2;
const HashAlg = enum { md5, sha1, sha256, sha384, sha512 };

fn hashAlgOf(it: *Interp, v: Value) Error!HashAlg {
    const s = try it.str(v);
    return std.meta.stringToEnum(HashAlg, s) orelse
        it.failCode("ZTCL CRYPTO ALG", "bad algorithm \"{s}\": must be md5, sha1, sha256, sha384, or sha512", .{s});
}

fn bytesResult(it: *Interp, b: []const u8) Error!Value {
    return more.bytesValue(it, try it.alloc().dupe(u8, b));
}

/// ztcl::crypto hash md5|sha1|sha256|sha384|sha512 DATA. MD5 and SHA-1
/// are for formats that name them, such as the handshake of a WebSocket
/// (RFC 6455) and the checksums of old files: they are not safe against
/// an attacker.
fn cmdHash(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 3) return it.wrongArgs("ztcl::crypto hash algorithm data");
    const alg = try hashAlgOf(it, argv[1]);
    const data = try more.bytesOf(it, argv[2]);
    try cmds.chargeWork(it, data.len);
    switch (alg) {
        inline else => |a| {
            const H = switch (a) {
                .md5 => std.crypto.hash.Md5,
                .sha1 => std.crypto.hash.Sha1,
                .sha256 => sha2.Sha256,
                .sha384 => sha2.Sha384,
                .sha512 => sha2.Sha512,
            };
            var out: [H.digest_length]u8 = undefined;
            H.hash(data, &out, .{});
            return bytesResult(it, &out);
        },
    }
}

/// ztcl::crypto hmac md5|sha1|sha256|sha384|sha512 KEY DATA
fn cmdHmac(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 4) return it.wrongArgs("ztcl::crypto hmac algorithm key data");
    const alg = try hashAlgOf(it, argv[1]);
    const key = try more.bytesOf(it, argv[2]);
    const data = try more.bytesOf(it, argv[3]);
    try cmds.chargeWork(it, data.len + key.len);
    switch (alg) {
        inline else => |a| {
            const M = switch (a) {
                .md5 => std.crypto.auth.hmac.HmacMd5,
                .sha1 => std.crypto.auth.hmac.HmacSha1,
                .sha256 => hmac2.HmacSha256,
                .sha384 => hmac2.HmacSha384,
                .sha512 => hmac2.HmacSha512,
            };
            var out: [M.mac_length]u8 = undefined;
            M.create(&out, data, key);
            return bytesResult(it, &out);
        },
    }
}
