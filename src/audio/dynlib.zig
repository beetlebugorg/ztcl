//! The loader of the shared libraries of the sound devices (ztcl#2563).
//!
//! `alsa.zig` and `alsa_in.zig` load `libasound.so.2` at run time. A
//! program with a dynamic libc loads it with `dlopen`. A static musl
//! program has a `dlopen` that opens nothing, so an embedder with a loader
//! of its own, such as the ELF loader of ztk, gives it here with
//! `setLoader`: a set of three functions that take the place of `dlopen`,
//! `dlsym`, and `dlclose`. With no loader, `open` calls `dlopen` when the
//! program can load a library, and gives null when it cannot.
//! `available` tells the two cases apart, so that the caller can name
//! the cause in its error (`missing`).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const builtin = @import("builtin");

/// The functions of a loader: they act as `dlopen` (with RTLD_NOW),
/// `dlsym`, and `dlclose`.
pub const Loader = struct {
    open: *const fn (name: [*:0]const u8) ?*anyopaque,
    sym: *const fn (lib: *anyopaque, name: [*:0]const u8) ?*anyopaque,
    close: *const fn (lib: *anyopaque) void,
};

/// The loader of the embedder, or null for `dlopen`. Set it before the
/// first open of a device; the threads of the devices read it.
var loader: ?Loader = null;

/// True when `dlopen` can open a library: a libc that is not static
/// musl.
pub const can_dlopen = builtin.link_libc and !(builtin.abi.isMusl() and builtin.link_mode == .static);

/// The error text of a program that cannot load the library `name`.
pub const missing = "this static program cannot load libasound.so.2: use the linux-gnu release of ztcl, or an embedder loader (tcl.dynlib)";

/// Sets the loader of the embedder; null goes back to `dlopen`.
pub fn setLoader(l: ?Loader) void {
    loader = l;
}

/// True when `open` can load a library: a loader is set, or `dlopen`
/// works.
pub fn available() bool {
    return loader != null or can_dlopen;
}

pub fn open(name: [*:0]const u8) ?*anyopaque {
    if (loader) |l| return l.open(name);
    if (comptime !can_dlopen) return null;
    return std.c.dlopen(name, .{ .NOW = true });
}

pub fn sym(lib: *anyopaque, name: [*:0]const u8) ?*anyopaque {
    if (loader) |l| return l.sym(lib, name);
    if (comptime !can_dlopen) return null;
    return std.c.dlsym(lib, name);
}

/// False until the first `close`.
var kept: std.atomic.Value(bool) = .init(false);

/// Gives back the library of one `open`. The first call keeps it, so the
/// library stays loaded until the process ends. ALSA holds its configuration
/// in a global variable and frees it at no unload: each load after an unload
/// read it again, and 105 KB of memory stayed each time.
pub fn close(lib: *anyopaque) void {
    if (!kept.swap(true, .acq_rel)) return;
    if (loader) |l| return l.close(lib);
    if (comptime !can_dlopen) return;
    _ = std.c.dlclose(lib);
}

const Fake = struct {
    var opened: usize = 0;
    var closed: usize = 0;
    var byte: u8 = 0;
    fn open(name: [*:0]const u8) ?*anyopaque {
        opened += 1;
        return if (std.mem.eql(u8, std.mem.span(name), "libasound.so.2")) @ptrCast(&byte) else null;
    }
    fn sym(_: *anyopaque, name: [*:0]const u8) ?*anyopaque {
        return if (std.mem.eql(u8, std.mem.span(name), "snd_x")) @ptrCast(&byte) else null;
    }
    fn close(_: *anyopaque) void {
        closed += 1;
    }
};

test "the loader of the embedder takes the place of dlopen (#2563)" {
    setLoader(.{ .open = Fake.open, .sym = Fake.sym, .close = Fake.close });
    defer setLoader(null);
    kept.store(false, .release);
    try std.testing.expect(available());
    const h = open("libasound.so.2").?;
    try std.testing.expect(sym(h, "snd_x") != null);
    try std.testing.expect(sym(h, "snd_y") == null);
    // The first close keeps the library loaded, and each later one is a pair
    // of its open.
    close(h);
    try std.testing.expectEqual(@as(usize, 0), Fake.closed);
    close(open("libasound.so.2").?);
    try std.testing.expectEqual(@as(usize, 1), Fake.closed);
    try std.testing.expect(open("libnone.so") == null);
    try std.testing.expectEqual(@as(usize, 3), Fake.opened);
    try std.testing.expectEqual(@as(usize, 1), Fake.closed);
}

test "the library of the first open stays loaded, and each later one goes" {
    setLoader(.{ .open = Fake.open, .sym = Fake.sym, .close = Fake.close });
    defer setLoader(null);
    kept.store(false, .release);
    Fake.opened = 0;
    Fake.closed = 0;
    for (0..3) |_| close(open("libasound.so.2").?);
    try std.testing.expectEqual(3, Fake.opened);
    try std.testing.expectEqual(2, Fake.closed);
}
