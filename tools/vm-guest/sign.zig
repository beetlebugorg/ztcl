//! Signs the manifest of a guest image with the runtime key of ztk, the
//! form of release 2 and later (src/vmimage.zig): the Ed25519 signature
//! of the bytes of the manifest, as 128 hex digits and a newline, in
//! MANIFEST.sig.
//!
//!   zig run tools/vm-guest/sign.zig -- rel/manifest.json
//!
//! The secret key is the seed of 64 hex digits in the environment variable
//! ZTK_RUNTIME_SIGNING_KEY (the secret of the same name). With no seed,
//! or a seed whose public key is not the runtime key of `vmimage.zig`,
//! the tool writes no file and fails. It never prints the seed.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const E = std.crypto.sign.Ed25519;

/// The runtime key of ztk (src/bundle/runtime-key.txt of ztk), as in
/// `release_keys` of src/vmimage.zig.
const runtime_key = "16324a5faddaffa1f7d857d826dbe737f439ccd3ae22ac27688cd0c5a8628f9e";

fn fail(comptime msg: []const u8) noreturn {
    std.debug.print("sign: " ++ msg ++ "\n", .{});
    std.process.exit(1);
}

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    if (args.len != 2) fail("usage: sign.zig MANIFEST");
    const hex = init.environ_map.get("ZTK_RUNTIME_SIGNING_KEY") orelse fail("no ZTK_RUNTIME_SIGNING_KEY");
    const t = std.mem.trim(u8, hex, " \t\r\n");
    if (t.len != 64) fail("ZTK_RUNTIME_SIGNING_KEY is not a seed of 64 hex digits");
    var seed: [32]u8 = undefined;
    _ = std.fmt.hexToBytes(&seed, t) catch fail("ZTK_RUNTIME_SIGNING_KEY is not a seed of 64 hex digits");
    defer std.crypto.secureZero(u8, &seed);
    const kp = E.KeyPair.generateDeterministic(seed) catch fail("a bad seed");
    var want: [32]u8 = undefined;
    _ = std.fmt.hexToBytes(&want, runtime_key) catch unreachable;
    if (!std.mem.eql(u8, &kp.public_key.toBytes(), &want)) fail("the seed is not the one of the runtime key");
    const io = init.io;
    const cwd = std.Io.Dir.cwd();
    const manifest = try cwd.readFileAlloc(io, args[1], a, .limited(1 << 20));
    const sig = try kp.sign(manifest, null);
    try sig.verify(manifest, kp.public_key);
    const out = try std.fmt.allocPrint(a, "{x}\n", .{&sig.toBytes()});
    const path = try std.fmt.allocPrint(a, "{s}.sig", .{args[1]});
    try cwd.writeFile(io, .{ .sub_path = path, .data = out });
}
