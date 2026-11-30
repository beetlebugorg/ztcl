//! The code region of the AOT runtime (docs/dev/aot-tasks/, task 06).
//!
//! A runtime of `zig build -Daot-region` has the symbol
//! `ztcl_aot_region`: 1 MiB in its own section of the text segment
//! (`__TEXT,__ztcl_aot` on Mach-O, `.text.ztcl_aot` on ELF), so the
//! loader maps it read and execute. Global assembly makes the section,
//! so its flags are those of code. The region starts with a header of
//! 64 bytes: a 16-byte marker, the size of the region as a u32 in little
//! endian, and zeros. Trap instructions fill the rest (`brk #0` on
//! arm64, `int3` on x86-64). `ztcl build --aot` finds the marker in the
//! runtime file, writes the machine code after the header, and signs the
//! Mach-O file again. At run time `code` gives the bytes after the
//! header, which the table of the payload (`aot.zig`) indexes.
//!
//! The marker bytes are in the file once, in the region: the code builds
//! them at run time from a masked copy with a key that it loads through
//! a volatile pointer, so the compiler cannot fold them into a constant.
//! The region is an extern symbol for Zig, so the compiler cannot fold a
//! read of the bytes that the build wrote after the link.
//!
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const options = @import("build_options");

/// The size of the region, with the header.
pub const size: usize = 1 << 20;
/// The bytes of the header before the code.
pub const header: usize = 64;

/// True when this binary has the region.
pub const built = options.aot_region;

const macho = builtin.os.tag.isDarwin();

comptime {
    if (built) {
        // The ELF form of the section does not link yet: on x86-64 Linux
        // the symbol stays undefined. Until a target has a form that its
        // tests run, the build says so.
        if (!(builtin.os.tag == .macos and builtin.cpu.arch == .aarch64))
            @compileError("-Daot-region has no code region for this target yet: it works on arm64 macOS");
        const arm = builtin.cpu.arch == .aarch64;
        const fill = if (arm)
            std.fmt.comptimePrint(".fill {d}, 4, 0xd4200000\n", .{(size - header) / 4})
        else
            std.fmt.comptimePrint(".fill {d}, 1, 0xcc\n", .{size - header});
        const head = std.fmt.comptimePrint(
            \\.ascii "ztcl.aot.code.v1"
            \\.long {d}
            \\.fill {d}, 4, 0
            \\
        , .{ size, (header - 20) / 4 });
        if (macho) {
            asm (".section __TEXT,__ztcl_aot,regular,pure_instructions\n" ++
                    ".p2align 14\n" ++
                    ".globl _ztcl_aot_region\n" ++
                    ".no_dead_strip _ztcl_aot_region\n" ++
                    "_ztcl_aot_region:\n" ++ head ++ fill ++
                    ".text\n");
        } else {
            asm (".section .text.ztcl_aot,\"ax\",@progbits\n" ++
                    ".p2align 16\n" ++
                    ".globl ztcl_aot_region\n" ++
                    ".type ztcl_aot_region,@object\n" ++
                    "ztcl_aot_region:\n" ++ head ++ fill ++
                    std.fmt.comptimePrint(".size ztcl_aot_region, {d}\n", .{size}) ++
                    ".text\n");
        }
    }
}

extern const ztcl_aot_region: [size]u8;

/// The marker with each byte masked by `mask_key`.
const masked = blk: {
    var m: [16]u8 = undefined;
    for ("ztcl.aot.code.v1", 0..) |c, i| m[i] = c ^ 0x5a;
    break :blk m;
};
var mask_key: u8 = 0x5a;

/// The marker of the region, built at run time.
pub fn marker() [16]u8 {
    const k = @as(*volatile u8, &mask_key).*;
    var m: [16]u8 = undefined;
    for (&m, masked) |*x, c| x.* = c ^ k;
    return m;
}

/// The bytes of the code part of the region of this binary, or null
/// when the binary has no region or its header is not valid.
pub fn code() ?[]const u8 {
    if (!built) return null;
    const r: *const [size]u8 = &ztcl_aot_region;
    const m = marker();
    if (!std.mem.eql(u8, r[0..16], &m)) return null;
    if (std.mem.readInt(u32, r[16..20], .little) != size) return null;
    return r[header..];
}

/// The region of a runtime file: the file offset of the code part and
/// its length.
pub const InFile = struct { off: usize, len: usize };

pub const FindError = error{ NoRegion, TwoRegions };

/// Finds the region in the bytes of a runtime file.
pub fn find(bin: []const u8) FindError!InFile {
    const m = marker();
    const at = std.mem.indexOf(u8, bin, &m) orelse return error.NoRegion;
    if (std.mem.indexOfPos(u8, bin, at + 1, &m) != null) return error.TwoRegions;
    if (bin.len - at < header) return error.NoRegion;
    const n = std.mem.readInt(u32, bin[at + 16 ..][0..4], .little);
    if (n <= header or bin.len - at < n) return error.NoRegion;
    return .{ .off = at + header, .len = n - header };
}

test "aotregion: find the region in a file" {
    var bin: [512]u8 = @splat(0);
    const m = marker();
    @memcpy(bin[100..116], &m);
    std.mem.writeInt(u32, bin[116..120], 256, .little);
    const r = try find(&bin);
    try std.testing.expectEqual(@as(usize, 164), r.off);
    try std.testing.expectEqual(@as(usize, 192), r.len);
    @memcpy(bin[400..416], &m);
    try std.testing.expectError(error.TwoRegions, find(&bin));
    try std.testing.expectError(error.NoRegion, find(bin[0..50]));
}

test "aotregion: the region of this binary" {
    if (!built) {
        try std.testing.expect(code() == null);
        return;
    }
    const c = code().?;
    try std.testing.expectEqual(size - header, c.len);
}
