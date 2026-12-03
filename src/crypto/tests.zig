//! Tests of ztcl::crypto: the vectors of RFC 8032 (Ed25519, tests 1 and
//! 2) and of RFC 6979 (ECDSA on P-256 with SHA-256, the message
//! "sample"), a changed message and a changed signature, the errors,
//! and the presence of the module in an interpreter with no capability.
//!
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
    try evalSetup("list [catch {ztcl::crypto verify rsa $pub1 {} $sig1} m o] $m [dict get $o -errorcode]", "1 {bad algorithm \"rsa\": must be ed25519 or ecdsa-p256-sha256} {ZTCL CRYPTO ALG}");
    try evalSetup("list [catch {ztcl::crypto verify ed25519 abc {} $sig1} m o] $m [dict get $o -errorcode]", "1 {an Ed25519 public key is 32 bytes} {ZTCL CRYPTO KEY}");
    try evalSetup("list [catch {ztcl::crypto verify ecdsa-p256-sha256 $pub1 {} $pder} m o] $m [dict get $o -errorcode]", "1 {the bytes are no SEC 1 point of P-256} {ZTCL CRYPTO KEY}");
    try evalSetup("list [catch {ztcl::crypto sign ed25519 abc x} m o] $m [dict get $o -errorcode]", "1 {an Ed25519 seed is 32 bytes} {ZTCL CRYPTO KEY}");
    try evalSetup("catch {ztcl::crypto sign ecdsa-p256-sha256 $seed1 x} m; set m", "bad algorithm \"ecdsa-p256-sha256\": must be ed25519");
    try evalSetup("catch {ztcl::crypto verify -encoding raw ed25519 $pub1 {} $sig1} m; set m", "-encoding is for ecdsa-p256-sha256");
    try evalSetup("catch {ztcl::crypto verify -encoding pem ecdsa-p256-sha256 $ppub {} $pder} m; set m", "bad encoding \"pem\": must be der or raw");
    try evalSetup("catch {ztcl::crypto verify ed25519 $pub1 {}} m; set m", "wrong # args: should be \"ztcl::crypto verify ?-encoding der|raw? algorithm publickey message signature\"");
}

test "ztcl::crypto is in an interpreter with no capability, with no key generation" {
    try eval("package require ztcl::crypto; lsort [info commands ::ztcl::crypto::*]", "::ztcl::crypto::pubkey ::ztcl::crypto::sign ::ztcl::crypto::verify");
}
