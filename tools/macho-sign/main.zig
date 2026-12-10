//! `macho-sign [--dylib-versions COMPAT CURRENT] IN OUT IDENT
//! [ENTITLEMENT ...]`: writes OUT, a copy of the Mach-O file IN with a
//! new ad hoc signature and the entitlements, each with the value true
//! (`src/cli/macho.zig`). `zig build` signs the macOS `ztcl` with it, so
//! `ztcl::vm` runs with no `codesign` step. With `--dylib-versions`, the
//! `LC_ID_DYLIB` of the library IN gets the two versions first, each as
//! `X.Y.Z`: the linker of Zig writes no compatibility version, and
//! libztcl has the versions of its Tcl level (ztcl#1359).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const macho = @import("macho");

pub fn main(init: std.process.Init) !u8 {
    const a = init.gpa;
    const io = init.io;
    var args = try init.minimal.args.toSlice(init.arena.allocator());
    var versions: ?[2]u32 = null;
    if (args.len >= 4 and std.mem.eql(u8, args[1], "--dylib-versions")) {
        versions = .{ macho.parseVersion(args[2]) orelse return usage(), macho.parseVersion(args[3]) orelse return usage() };
        args = args[3..];
    }
    if (args.len < 4) return usage();
    const cwd = std.Io.Dir.cwd();
    const bin = try cwd.readFileAlloc(io, args[1], a, .limited(1 << 30));
    defer a.free(bin);
    if (versions) |v| try macho.setDylibVersions(bin, v[0], v[1]);
    const out = try macho.sign(a, bin, args[3], args[4..]);
    defer a.free(out);
    try cwd.writeFile(io, .{ .sub_path = args[2], .data = out, .flags = .{ .permissions = .executable_file } });
    return 0;
}

fn usage() u8 {
    std.debug.print("usage: macho-sign [--dylib-versions COMPAT CURRENT] IN OUT IDENT [ENTITLEMENT ...]\n", .{});
    return 2;
}
