//! Tests of ztcl::crypto: the vectors of RFC 8032 (Ed25519, tests 1 and
//! 2) and of RFC 6979 (ECDSA on P-256 with SHA-256, the message
//! "sample"), ML-DSA (FIPS 204) against keys and deterministic
//! signatures from OpenSSL 3.6, a changed message and a changed
//! signature, the errors, and the presence of the module in an interpreter with no capability.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("../ztcl.zig");
const modules = @import("../modules.zig");

fn eval(script: []const u8, want: []const u8) !void {
    if (modules.find("ztcl::crypto") == null) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = 50_000_000;
    const got = if (it.eval(script)) |v| try it.str(v) else |e| blk: {
        if (e != error.TclError) return e;
        break :blk try std.fmt.allocPrint(it.alloc(), "!{s}", .{try it.str(it.result)});
    };
    std.testing.expectEqualStrings(want, got) catch |e| {
        std.debug.print("script: {s}\n", .{script});
        return e;
    };
}

const setup =
    \\package require ztcl::crypto
    \\proc h {x} { binary decode hex $x }
    \\set seed1 [h 9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60]
    \\set pub1 [h d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a]
    \\set sig1 [h e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b]
    \\set seed2 [h 4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb]
    \\set pub2 [h 3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c]
    \\set sig2 [h 92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00]
    \\set ppub [h 0460fed4ba255a9d31c961eb74c6356d68c049b8923b61fa6ce669622e60f29fb67903fe1008b8bc99a41ae9e95628bc64f2f1b20c2d7e9f5177a3c294d4462299]
    \\set praw [h efd48b2aacb6a8fd1140dd9cd45e81d69d2c877b56aaf991c34d0ea84eaf3716f7cb1c942d657c41d436c7a1b6e29f65f3e900dbb9aff4064dc4ab2f843acda8]
    \\set pder [h 3046022100efd48b2aacb6a8fd1140dd9cd45e81d69d2c877b56aaf991c34d0ea84eaf3716022100f7cb1c942d657c41d436c7a1b6e29f65f3e900dbb9aff4064dc4ab2f843acda8]
    \\
;

fn evalSetup(comptime script: []const u8, want: []const u8) !void {
    try eval(setup ++ script, want);
}

test "Ed25519: the vectors of RFC 8032" {
    try evalSetup("expr {[ztcl::crypto pubkey ed25519 $seed1] eq $pub1}", "1");
    try evalSetup("expr {[ztcl::crypto sign ed25519 $seed1 {}] eq $sig1}", "1");
    try evalSetup("ztcl::crypto verify ed25519 $pub1 {} $sig1", "1");
    try evalSetup("expr {[ztcl::crypto sign ed25519 $seed2 [h 72]] eq $sig2}", "1");
    try evalSetup("ztcl::crypto verify ed25519 $pub2 [h 72] $sig2", "1");
}

test "Ed25519: a changed message, signature, or key fails" {
    try evalSetup("ztcl::crypto verify ed25519 $pub2 [h 73] $sig2", "0");
    try evalSetup("ztcl::crypto verify ed25519 $pub2 [h 72] [string replace $sig2 0 0 \\x93]", "0");
    try evalSetup("ztcl::crypto verify ed25519 $pub1 [h 72] $sig2", "0");
    try evalSetup("ztcl::crypto verify ed25519 $pub1 {} [string range $sig1 0 62]", "0");
}

test "Ed25519: sign and verify a long message" {
    try evalSetup("set m [string repeat \\xff\\x00abc 5000]; ztcl::crypto verify ed25519 [ztcl::crypto pubkey ed25519 $seed2] $m [ztcl::crypto sign ed25519 $seed2 $m]", "1");
}

test "ECDSA P-256: the vector of RFC 6979, DER and raw" {
    try evalSetup("ztcl::crypto verify ecdsa-p256-sha256 $ppub sample $pder", "1");
    try evalSetup("ztcl::crypto verify -encoding raw ecdsa-p256-sha256 $ppub sample $praw", "1");
    try evalSetup("ztcl::crypto verify -encoding der ecdsa-p256-sha256 $ppub sample $pder", "1");
    try evalSetup("ztcl::crypto verify ecdsa-p256-sha256 $ppub test $pder", "0");
    try evalSetup("ztcl::crypto verify -encoding raw ecdsa-p256-sha256 $ppub sample [string replace $praw 5 5 x]", "0");
    try evalSetup("ztcl::crypto verify ecdsa-p256-sha256 $ppub sample $praw", "0");
    try evalSetup("ztcl::crypto verify ecdsa-p256-sha256 $ppub sample garbage", "0");
}

test "the errors of ztcl::crypto" {
    try evalSetup("list [catch {ztcl::crypto verify rsa $pub1 {} $sig1} m o] $m [dict get $o -errorcode]", "1 {bad algorithm \"rsa\": must be ed25519, ml-dsa-44, ml-dsa-65, ml-dsa-87, or ecdsa-p256-sha256} {ZTCL CRYPTO ALG}");
    try evalSetup("list [catch {ztcl::crypto verify ed25519 abc {} $sig1} m o] $m [dict get $o -errorcode]", "1 {an Ed25519 public key is 32 bytes} {ZTCL CRYPTO KEY}");
    try evalSetup("list [catch {ztcl::crypto verify ecdsa-p256-sha256 $pub1 {} $pder} m o] $m [dict get $o -errorcode]", "1 {the bytes are no SEC 1 point of P-256} {ZTCL CRYPTO KEY}");
    try evalSetup("list [catch {ztcl::crypto sign ed25519 abc x} m o] $m [dict get $o -errorcode]", "1 {an Ed25519 seed is 32 bytes} {ZTCL CRYPTO KEY}");
    try evalSetup("catch {ztcl::crypto sign ecdsa-p256-sha256 $seed1 x} m; set m", "bad algorithm \"ecdsa-p256-sha256\": must be ed25519, ml-dsa-44, ml-dsa-65, or ml-dsa-87");
    try evalSetup("catch {ztcl::crypto verify -encoding raw ed25519 $pub1 {} $sig1} m; set m", "-encoding is for ecdsa-p256-sha256");
    try evalSetup("catch {ztcl::crypto verify -encoding pem ecdsa-p256-sha256 $ppub {} $pder} m; set m", "bad encoding \"pem\": must be der or raw");
    try evalSetup("catch {ztcl::crypto verify ed25519 $pub1 {}} m; set m", "wrong # args: should be \"ztcl::crypto verify ?-encoding der|raw? algorithm publickey message signature\"");
}

// The SHA-256 of the public key and of the signature of "abc" from the
// seed 00 01 .. 1f. OpenSSL 3.6.5 made them: `openssl genpkey -algorithm
// ML-DSA-44 -pkeyopt hexseed:...`, and `openssl pkeyutl -sign -rawin
// -pkeyopt deterministic:1`, with the empty context.
const ml_setup =
    \\set ms [h 000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f]
    \\proc d {x} { binary encode hex [ztcl::crypto hash sha256 $x] }
    \\
;

fn mlKat(comptime alg: []const u8, comptime pk_hash: []const u8, comptime sig_hash: []const u8) !void {
    try evalSetup(ml_setup ++ "d [ztcl::crypto pubkey " ++ alg ++ " $ms]", pk_hash);
    try evalSetup(ml_setup ++ "d [ztcl::crypto sign " ++ alg ++ " $ms abc]", sig_hash);
    try evalSetup(ml_setup ++ "ztcl::crypto verify " ++ alg ++ " [ztcl::crypto pubkey " ++ alg ++ " $ms] abc [ztcl::crypto sign " ++ alg ++ " $ms abc]", "1");
}

test "ML-DSA: the keys and signatures of OpenSSL" {
    try mlKat("ml-dsa-44", "9f107644c1084526af3bc8098680b05499a2325a644e388fb4f970e058d19d46", "9c2afc5db0e15c199977be79eaee52ca0b538a1b6f8039dcac032a06120cfa87");
    try mlKat("ml-dsa-65", "d666806e11cee19a7c989f7445f90dd419cf4d2d51db8c0fdb4c0f0a542238c9", "4b01e98dfaa062b0ef64c949f50d2ee923d82f721379727d160ce6fccaa8a6e6");
    try mlKat("ml-dsa-87", "91dc389cfaa01470b7f66eee45a4ae9026d154817c754dfe22298b3fa241ffcd", "91e6609815657b405b6868f9d7ef71ee7882e62a3f5609657156007cdd9a2137");
}

test "ML-DSA: the lengths, and a changed message, signature, or key fails" {
    const pre = ml_setup ++
        \\set pk [ztcl::crypto pubkey ml-dsa-65 $ms]
        \\set sg [ztcl::crypto sign ml-dsa-65 $ms abc]
        \\
    ;
    try evalSetup(pre ++ "list [string length $pk] [string length $sg]", "1952 3309");
    try evalSetup(pre ++ "ztcl::crypto verify ml-dsa-65 $pk abd $sg", "0");
    try evalSetup(pre ++ "ztcl::crypto verify ml-dsa-65 $pk abc [string replace $sg 9 9 [format %c [expr {[scan [string index $sg 9] %c] ^ 1}]]]", "0");
    try evalSetup(pre ++ "ztcl::crypto verify ml-dsa-65 $pk abc [string range $sg 0 end-1]", "0");
    try evalSetup(pre ++ "ztcl::crypto verify ml-dsa-65 [ztcl::crypto pubkey ml-dsa-65 $seed1] abc $sg", "0");
    try evalSetup(pre ++ "ztcl::crypto verify ml-dsa-44 [ztcl::crypto pubkey ml-dsa-44 $ms] abc $sg", "0");
    try evalSetup(pre ++ "list [catch {ztcl::crypto verify ml-dsa-87 $pk abc $sg} m o] $m [dict get $o -errorcode]", "1 {an ML-DSA-87 public key is 2592 bytes} {ZTCL CRYPTO KEY}");
    try evalSetup(pre ++ "list [catch {ztcl::crypto sign ml-dsa-65 abc x} m o] $m [dict get $o -errorcode]", "1 {an ML-DSA-65 seed is 32 bytes} {ZTCL CRYPTO KEY}");
    try evalSetup(pre ++ "catch {ztcl::crypto verify -encoding raw ml-dsa-65 $pk abc $sg} m; set m", "-encoding is for ecdsa-p256-sha256");
}

test "ML-DSA: sign and verify a long message" {
    try evalSetup("set m [string repeat \\xff\\x00abc 5000]; ztcl::crypto verify ml-dsa-44 [ztcl::crypto pubkey ml-dsa-44 $seed2] $m [ztcl::crypto sign ml-dsa-44 $seed2 $m]", "1");
}

test "ztcl::crypto is in an interpreter with no capability, with no key generation" {
    try eval("package require ztcl::crypto; lsort [info commands ::ztcl::crypto::*]", "::ztcl::crypto::hash ::ztcl::crypto::hmac ::ztcl::crypto::pubkey ::ztcl::crypto::sign ::ztcl::crypto::verify");
}

fn hx(comptime script: []const u8, want: []const u8) !void {
    try eval("package require ztcl::crypto; binary encode hex [" ++ script ++ "]", want);
}

test "hash: the vectors of FIPS 180-4" {
    try hx("ztcl::crypto hash sha256 abc", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
    try hx("ztcl::crypto hash sha256 {}", "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855");
    try hx("ztcl::crypto hash sha256 abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq", "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1");
    try hx("ztcl::crypto hash sha384 abc", "cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed8086072ba1e7cc2358baeca134c825a7");
    try hx("ztcl::crypto hash sha512 abc", "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f");
}

test "hash: each byte value, from binary and from a string" {
    // The 256 bytes 0 to 255: each character below 256 is one byte.
    try hx("set l {}; for {set i 0} {$i < 256} {incr i} { lappend l $i }; ztcl::crypto hash sha256 [binary format c* $l]", "40aff2e9d2d8922e47afd4648e6967497158785fbd1da870e7110266bf944880");
    try hx("set s {}; for {set i 0} {$i < 256} {incr i} { append s [format %c $i] }; ztcl::crypto hash sha256 $s", "40aff2e9d2d8922e47afd4648e6967497158785fbd1da870e7110266bf944880");
}

test "hmac: the vectors of RFC 4231 (tests 1, 2, and 6)" {
    try hx("ztcl::crypto hmac sha256 [string repeat \\x0b 20] {Hi There}", "b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7");
    try hx("ztcl::crypto hmac sha384 [string repeat \\x0b 20] {Hi There}", "afd03944d84895626b0825f4ab46907f15f9dadbe4101ec682aa034c7cebc59cfaea9ea9076ede7f4af152e8b2fa9cb6");
    try hx("ztcl::crypto hmac sha512 [string repeat \\x0b 20] {Hi There}", "87aa7cdea5ef619d4ff0b4241a1d6cb02379f4e2ce4ec2787ad0b30545e17cdedaa833b7d6b8a702038b274eaea3f4e4be9d914eeb61f1702e696c203a126854");
    try hx("ztcl::crypto hmac sha256 Jefe {what do ya want for nothing?}", "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843");
    try hx("ztcl::crypto hmac sha384 Jefe {what do ya want for nothing?}", "af45d2e376484031617f78d2b58a6b1b9c7ef464f5a01b47e42ec3736322445e8e2240ca5e69e2c78b3239ecfab21649");
    try hx("ztcl::crypto hmac sha512 Jefe {what do ya want for nothing?}", "164b7a7bfcf819e2e395fbe73b56e0a387bd64222e831fd610270cd7ea2505549758bf75c05a994a6d034f65f8f0e6fdcaeab1a34d4a6b4b636e070a38bce737");
    try hx("ztcl::crypto hmac sha256 [string repeat \\xaa 131] {Test Using Larger Than Block-Size Key - Hash Key First}", "60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54");
    try hx("ztcl::crypto hmac sha512 [string repeat \\xaa 131] {Test Using Larger Than Block-Size Key - Hash Key First}", "80b24263c7c1a3ebb71493c1dd7be8b49b46d1f41b4aeec1121b013783f8f3526b56d037e05f2598bd0fd2215d6a1e5295e64f73f63f0aec8b915a985d786598");
}

test "the errors of hash and hmac" {
    try eval("package require ztcl::crypto; list [catch {ztcl::crypto hash sha3 x} m o] $m [dict get $o -errorcode]", "1 {bad algorithm \"sha3\": must be md5, sha1, sha256, sha384, or sha512} {ZTCL CRYPTO ALG}");
    // The digests of RFC 1321 and FIPS 180-4, and the accept key of the
    // handshake example of RFC 6455, 1.3.
    try eval("package require ztcl::crypto; binary encode hex [ztcl::crypto hash md5 abc]", "900150983cd24fb0d6963f7d28e17f72");
    try eval("package require ztcl::crypto; binary encode hex [ztcl::crypto hash sha1 abc]", "a9993e364706816aba3e25717850c26c9cd0d89d");
    try eval("package require ztcl::crypto; binary encode base64 [ztcl::crypto hash sha1 dGhlIHNhbXBsZSBub25jZQ==258EAFA5-E914-47DA-95CA-C5AB0DC85B11]", "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=");
    try eval("package require ztcl::crypto; binary encode hex [ztcl::crypto hmac sha1 key {The quick brown fox jumps over the lazy dog}]", "de7c9b85b8b78aa6bc8a7a36f70a90701c9db4d9");
    try eval("package require ztcl::crypto; catch {ztcl::crypto hmac sha256 k} m; set m", "wrong # args: should be \"ztcl::crypto hmac algorithm key data\"");
}

/// A hook of the embedder that gives the bytes 0, 1, 2, ... in turn.
fn countFill(ctx: ?*anyopaque, buf: []u8) bool {
    const next: *u8 = @ptrCast(ctx.?);
    for (buf) |*b| {
        b.* = next.*;
        next.* +%= 1;
    }
    return true;
}

fn noFill(_: ?*anyopaque, _: []u8) bool {
    return false;
}

fn evalRandom(host: ?tcl.interp.RandomHost, script: []const u8, want: []const u8) !void {
    if (modules.find("ztcl::crypto") == null) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.hosts.random = host;
    try it.allow(@backingInt(tcl.interp.Capability.random));
    const got = if (it.eval(script)) |v| try it.str(v) else |e| blk: {
        if (e != error.TclError) return e;
        break :blk try std.fmt.allocPrint(it.alloc(), "!{s} {s}", .{ try it.str(it.result), try it.str(try it.eval("set ::errorCode")) });
    };
    try std.testing.expectEqualStrings(want, got);
}

test "random: the bytes of the hook of the embedder (ztcl#2536)" {
    var next: u8 = 0;
    const host: tcl.interp.RandomHost = .{ .ctx = &next, .fill = countFill };
    try evalRandom(host, "package require ztcl::crypto; list [binary encode hex [ztcl::crypto random 4]] [binary encode hex [ztcl::crypto::random 3]] [string length [ztcl::crypto random 0]]", "00010203 040506 0");
    try evalRandom(host, "ztcl::crypto::random -1", "!bad count \"-1\": must be from 0 to 65536 ZTCL CRYPTO RANDOM");
    try evalRandom(host, "ztcl::crypto::random 65537", "!bad count \"65537\": must be from 0 to 65536 ZTCL CRYPTO RANDOM");
    try evalRandom(host, "ztcl::crypto::random", "!wrong # args: should be \"ztcl::crypto random count\" TCL WRONGARGS");
}

test "random: no hook, or a hook with no entropy, is an error and no PRNG (ztcl#2536)" {
    const msg = "!no entropy: the embedder gives no source of random bytes ZTCL CRYPTO RANDOM";
    try evalRandom(null, "ztcl::crypto::random 8", msg);
    try evalRandom(.{ .fill = noFill }, "ztcl::crypto::random 8", msg);
}

test "random: absent without the capability, and the ensemble does not list it (ztcl#2536)" {
    try eval("package require ztcl::crypto; list [info commands ztcl::crypto::random] [catch {ztcl::crypto random 4} m] $m", "{} 1 {unknown or ambiguous subcommand \"random\": must be hash, hmac, pubkey, sign, or verify}");
}
