//! `ztcl sdk`: the SDK of ztcl for the programs in C, Go, and Rust
//! (docs/sdks.md), the same commands as `ztk sdk`. The SDK of this
//! computer is the runtime `sdk-TARGET` of the release (`runtimes.zig`):
//! one zip with lib/ (libztcl-embed.a), include/ (ztcl.h), ztcl.pc,
//! rust/ (the crate of the Rust binding), and the license files. The
//! download and its checks are the ones of `ztcl runtime install`.
//!
//!   ztcl sdk install [speech]   download, check, and install the SDK
//!   ztcl sdk path [speech]      the folder of the SDK
//!   ztcl sdk env [speech] [-shell sh|pwsh|cmd]
//!                         the lines of the shell that give the SDK to
//!                         go, cargo, cc, and pkg-config
//!
//! With `speech`, the SDK is the speech SDK, the runtime
//! `speech-TARGET` (ztcl#2107): libztcl-speech, the C ABI of
//! `ztcl::speech`, with ztcl/speech.h, ztcl-speech.pc, and the Go and
//! Rust bindings of speech.
//!
//! `env` writes ZTCL_SDK (the folder), ZTCL_LIB_DIR (the libraries, for
//! the build.rs of the Rust binding), CGO_LDFLAGS (the libraries, and
//! the run path of the program), PKG_CONFIG_PATH, and RUSTFLAGS (the run
//! path of a Rust program). On Windows it puts the folder of the DLLs on
//! PATH in place of a run path, because Windows has no run path.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const bn = @import("buildnative.zig");
const runtimes = @import("runtimes.zig").R;
const release = @import("release.zig");
const Io = std.Io;

pub const usage =
    \\usage: ztcl sdk install [speech]
    \\       ztcl sdk path [speech]
    \\       ztcl sdk env [speech] [-shell sh|pwsh|cmd]
    \\
    \\The SDK of libztk links a program in C, Go, or Rust with ztcl: the
    \\libraries, the headers, ztcl.pc of pkg-config, and the Rust binding.
    \\`install` downloads the SDK of this version of ztcl and of this computer
    \\from the release on GitHub, checks the signature of the release and the
    \\SHA-256 of the SDK, and keeps it in the cache of the user. Nothing
    \\compiles. With `speech`, each command is for the speech SDK:
    \\libztcl-speech, the C ABI of ztcl::speech, and its Go and Rust
    \\bindings. `env` prints the lines of the shell for go, cargo, and cc:
    \\
    \\  eval "$(ztcl sdk env)"                       sh, bash, zsh
    \\  ztcl sdk env -shell pwsh | Invoke-Expression PowerShell
    \\
    \\Environment:
    \\  ZTCL_RUNTIME_URL=URL  the folder of the release, in place of GitHub
    \\
    \\More: https://beetlebug.org/ztcl/sdks/
    \\
;

/// The shells of `env`.
pub const Shell = enum { sh, pwsh, cmd };

/// The name of the runtime of the SDK of this computer: `sdk-TARGET`,
/// or `speech-TARGET` for the speech SDK.
pub fn targetName(a: std.mem.Allocator, speech: bool) ![]const u8 {
    return std.fmt.allocPrint(a, "{s}-{s}", .{ if (speech) "speech" else "sdk", bn.hostTarget() });
}

pub fn run(io: Io, a: std.mem.Allocator, env: *const std.process.Environ.Map, args: []const [:0]const u8, out: *Io.Writer, err: *Io.Writer) !u8 {
    if (args.len == 0) {
        try err.writeAll(usage);
        return 2;
    }
    const sub = args[0];
    var rest = args[1..];
    const speech = rest.len > 0 and std.mem.eql(u8, rest[0], "speech");
    if (speech) rest = rest[1..];
    const name = try targetName(a, speech);
    const what: []const u8 = if (speech) "speech SDK" else "SDK";
    const t = runtimes.find(name) orelse {
        try err.print("ztcl sdk: ztcl has no {s} for {s}\n", .{ what, bn.hostTarget() });
        return 1;
    };
    if (std.mem.eql(u8, sub, "install") and rest.len == 0) {
        const p = runtimes.obtain(io, a, env, t.name, .yes, err) orelse return 1;
        try out.print("{s}\n", .{std.fs.path.dirname(p) orelse p});
        try out.flush();
        return 0;
    }
    if (std.mem.eql(u8, sub, "path") and rest.len == 0) {
        const dir = (try folder(io, a, env, t, speech, err)) orelse return 1;
        try out.print("{s}\n", .{dir});
        try out.flush();
        return 0;
    }
    if (std.mem.eql(u8, sub, "env")) {
        var shell: Shell = if (builtin.os.tag == .windows) .pwsh else .sh;
        if (rest.len == 2 and std.mem.eql(u8, rest[0], "-shell")) {
            shell = std.meta.stringToEnum(Shell, rest[1]) orelse {
                try err.print("ztcl sdk env: bad shell \"{s}\": sh, pwsh, or cmd\n", .{rest[1]});
                return 2;
            };
        } else if (rest.len != 0) {
            try err.writeAll(usage);
            return 2;
        }
        const dir = (try folder(io, a, env, t, speech, err)) orelse return 1;
        try writeEnv(out, a, dir, shell, builtin.os.tag == .windows);
        try out.flush();
        return 0;
    }
    try err.print("ztcl sdk: bad command \"{s}\"\n", .{sub});
    try err.writeAll(usage);
    return 2;
}

/// The folder of the SDK, or null with the reason on `err`.
fn folder(io: Io, a: std.mem.Allocator, env: *const std.process.Environ.Map, t: release.Target, speech: bool, err: *Io.Writer) !?[]const u8 {
    const p = try runtimes.cachedPath(a, env, t);
    if (!runtimes.exists(io, p)) {
        try err.writeAll(if (speech)
            "ztcl sdk: the speech SDK is not on this computer: run `ztcl sdk install speech`\n"
        else
            "ztcl sdk: the SDK is not on this computer: run `ztcl sdk install`\n");
        return null;
    }
    return std.fs.path.dirname(p) orelse p;
}

/// Writes the lines of `shell` for the SDK in `dir`. `windows`: the SDK
/// of Windows, with its DLLs in bin/ and no run path.
pub fn writeEnv(out: *Io.Writer, a: std.mem.Allocator, dir: []const u8, shell: Shell, windows: bool) !void {
    const sep: []const u8 = if (windows) "\\" else "/";
    const lib = try std.fmt.allocPrint(a, "{s}{s}lib", .{ dir, sep });
    const bin = try std.fmt.allocPrint(a, "{s}{s}bin", .{ dir, sep });
    const ld = if (windows)
        try std.fmt.allocPrint(a, "-L{s}", .{lib})
    else
        try std.fmt.allocPrint(a, "-L{s} -Wl,-rpath,{s}", .{ lib, lib });
    const vars = [_][2][]const u8{
        .{ "ZTCL_SDK", dir },
        .{ "ZTCL_LIB_DIR", lib },
        .{ "CGO_LDFLAGS", ld },
        .{ "PKG_CONFIG_PATH", dir },
    };
    for (vars) |v| try setLine(out, shell, v[0], v[1]);
    // The run path of a Rust program: the build.rs of a crate cannot give
    // it to the program of another crate.
    if (!windows) try setLine(out, shell, "RUSTFLAGS", try std.fmt.allocPrint(a, "-C link-arg=-Wl,-rpath,{s}", .{lib}));
    if (windows) switch (shell) {
        .sh => try out.print("export PATH='{s}':\"$PATH\"\n", .{bin}),
        .pwsh => try out.print("$env:PATH = \"{s};\" + $env:PATH\n", .{bin}),
        .cmd => try out.print("set \"PATH={s};%PATH%\"\n", .{bin}),
    };
}

fn setLine(out: *Io.Writer, shell: Shell, name: []const u8, value: []const u8) !void {
    switch (shell) {
        .sh => {
            try out.print("export {s}='", .{name});
            for (value) |c| if (c == '\'') try out.writeAll("'\\''") else try out.writeByte(c);
            try out.writeAll("'\n");
        },
        .pwsh => {
            try out.print("$env:{s} = '", .{name});
            for (value) |c| if (c == '\'') try out.writeAll("''") else try out.writeByte(c);
            try out.writeAll("'\n");
        },
        .cmd => try out.print("set \"{s}={s}\"\n", .{ name, value }),
    }
}

test "sdkcmd: the runtime of the speech SDK" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const name = try targetName(arena.allocator(), true);
    try t.expect(std.mem.startsWith(u8, name, "speech-"));
    const r = runtimes.find(name) orelse return error.SkipZigTest;
    try t.expectEqualStrings("ztcl-speech.pc", r.file);
    try t.expect(runtimes.find(try targetName(arena.allocator(), false)) != null);
}

test "sdkcmd: the lines of each shell" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    var buf: Io.Writer.Allocating = .init(arena.allocator());
    try writeEnv(&buf.writer, arena.allocator(), "/opt/a b/sdk", .sh, false);
    try t.expectEqualStrings(
        \\export ZTCL_SDK='/opt/a b/sdk'
        \\export ZTCL_LIB_DIR='/opt/a b/sdk/lib'
        \\export CGO_LDFLAGS='-L/opt/a b/sdk/lib -Wl,-rpath,/opt/a b/sdk/lib'
        \\export PKG_CONFIG_PATH='/opt/a b/sdk'
        \\export RUSTFLAGS='-C link-arg=-Wl,-rpath,/opt/a b/sdk/lib'
        \\
    , buf.written());
    buf.clearRetainingCapacity();
    try writeEnv(&buf.writer, arena.allocator(), "C:\\Tools\\o'k\\sdk", .pwsh, true);
    try t.expectEqualStrings(
        \\$env:ZTCL_SDK = 'C:\Tools\o''k\sdk'
        \\$env:ZTCL_LIB_DIR = 'C:\Tools\o''k\sdk\lib'
        \\$env:CGO_LDFLAGS = '-LC:\Tools\o''k\sdk\lib'
        \\$env:PKG_CONFIG_PATH = 'C:\Tools\o''k\sdk'
        \\$env:PATH = "C:\Tools\o'k\sdk\bin;" + $env:PATH
        \\
    , buf.written());
}
