//! The release of ztcl for `release.zig`: the runtimes of `ztcl build
//! --target`, one for each target of `buildnative.targets`, and the SDKs
//! of `ztcl sdk` (ztcl#2066). The public key of the manifests is the one
//! of ztk (`runtime-key.txt`, the build option `-Druntime-key`), so one
//! secret signs the releases of both programs.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const release = @import("release.zig");
const bn = @import("buildnative.zig");
const options = @import("build_options");

const targets = [_]release.Target{
    .{ .name = "x86_64-linux", .file = "ztcl", .kind = "Linux" },
    .{ .name = "aarch64-linux", .file = "ztcl", .kind = "Linux" },
    .{ .name = "x86_64-macos", .file = "ztcl", .kind = "macOS" },
    .{ .name = "aarch64-macos", .file = "ztcl", .kind = "macOS" },
    .{ .name = "x86_64-windows", .file = "ztcl.exe", .kind = "Windows" },
    .{ .name = "aarch64-windows", .file = "ztcl.exe", .kind = "Windows" },
    // The SDKs of `ztcl sdk`: a zip of the folder of tools/release/sdk.tcl.
    .{ .name = "sdk-x86_64-linux", .file = "ztcl.pc", .kind = "SDK Linux" },
    .{ .name = "sdk-aarch64-linux", .file = "ztcl.pc", .kind = "SDK Linux" },
    .{ .name = "sdk-x86_64-macos", .file = "ztcl.pc", .kind = "SDK macOS" },
    .{ .name = "sdk-aarch64-macos", .file = "ztcl.pc", .kind = "SDK macOS" },
    .{ .name = "sdk-x86_64-windows", .file = "ztcl.pc", .kind = "SDK Windows" },
    // The speech SDKs of `ztcl sdk install speech` (ztcl#2107):
    // libztcl-speech and its bindings, from `runtimes.tcl speech`.
    .{ .name = "speech-x86_64-linux", .file = "ztcl-speech.pc", .kind = "Speech SDK Linux" },
    .{ .name = "speech-aarch64-linux", .file = "ztcl-speech.pc", .kind = "Speech SDK Linux" },
    .{ .name = "speech-x86_64-macos", .file = "ztcl-speech.pc", .kind = "Speech SDK macOS" },
    .{ .name = "speech-aarch64-macos", .file = "ztcl-speech.pc", .kind = "Speech SDK macOS" },
    .{ .name = "speech-x86_64-windows", .file = "ztcl-speech.pc", .kind = "Speech SDK Windows" },
    // The runtime of the mode native of `ztcl build` (ztcl#2379):
    // libztcl-runtime.a of `zig build runtime-lib`, which cargo links
    // with the crates of a project.
    .{ .name = "native-x86_64-linux", .file = "libztcl-runtime.a", .kind = "Native runtime Linux" },
    .{ .name = "native-aarch64-linux", .file = "libztcl-runtime.a", .kind = "Native runtime Linux" },
    .{ .name = "native-x86_64-macos", .file = "libztcl-runtime.a", .kind = "Native runtime macOS" },
    .{ .name = "native-aarch64-macos", .file = "libztcl-runtime.a", .kind = "Native runtime macOS" },
};

comptime {
    // Each target of `ztcl build` has a runtime here.
    for (bn.targets) |t| {
        var found = false;
        for (targets) |r| {
            if (@import("std").mem.eql(u8, r.name, t.name) and @import("std").mem.eql(u8, r.file, t.file)) found = true;
        }
        if (!found) @compileError("runtimes.zig has no runtime of " ++ t.name);
    }
}

pub const R = release.Release(.{
    .name = "ztcl",
    .repo = "beetlebugorg/ztcl",
    .version = if (@hasDecl(options, "version")) options.version else "unknown",
    .key_hex = if (@hasDecl(options, "runtime_key")) options.runtime_key else "",
    .targets = &targets,
});
