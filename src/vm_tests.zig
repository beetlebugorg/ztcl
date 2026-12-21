//! Tests of ztcl::vm: the guests on Windows, the store of images, the
//! fetch of an image, the capability and its limits, and the releases.
//! The tests moved from tests.zig with no change (#537, item 3 of the
//! review); tests.zig imports this file.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const testkit = @import("testkit.zig");

test "ztcl::vm on Windows: a guest boots, and vsock and exec reach its agent" {
    const builtin = @import("builtin");
    if (comptime !(builtin.os.tag == .windows and builtin.cpu.arch == .x86_64)) return error.SkipZigTest;
    @import("whp.zig").probe() catch return error.SkipZigTest;
    // The x86-64 guest of tools/vm-guest (the artifact vm-guest-x86_64)
    // in zig-out/vm-guest, with the agent of docs/dev/vm-agent.md.
    std.Io.Dir.cwd().access(std.testing.io, "zig-out/vm-guest/bzImage", .{}) catch return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.vm) | @backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setRoot(&it, "zig-out/vm-guest");
    const ev = struct {
        fn f(x: *tcl.Interp, s: []const u8) ![]const u8 {
            const v = x.eval(s) catch |e| {
                std.debug.print("tcl error: {s}\n", .{x.str(x.result) catch ""});
                return e;
            };
            return x.str(v);
        }
    }.f;
    try std.testing.expectEqualStrings("bad -prefault \"-1\": must be 0 or more", try ev(&it, "catch {ztcl::vm create -kernel bzImage -prefault -1} m; set m"));
    try std.testing.expectEqualStrings("vm1", try ev(&it, "ztcl::vm create -kernel bzImage -initrd initramfs.cpio.gz -memory 128 -prefault 64"));
    _ = try ev(&it, "ztcl::vm start vm1");
    try std.testing.expectEqualStrings("running", try ev(&it, "ztcl::vm status vm1"));
    // The probe of the agent: 16 bytes of its boot clock, then an echo.
    _ = try ev(&it, "set ch [ztcl::vm vsock vm1 1025 -timeout 10000]");
    try std.testing.expectEqualStrings("16", try ev(&it, "string length [read $ch 16]"));
    try std.testing.expectEqualStrings("ping", try ev(&it, "puts -nonewline $ch ping; flush $ch; read $ch 4"));
    _ = try ev(&it, "close $ch");
    // A program of the guest through the agent.
    try std.testing.expectEqualStrings("0 {hi\n}", try ev(&it, "set r [ztcl::vm exec vm1 /bin/busybox echo hi]; list [dict get $r exit] [dict get $r stdout]"));
    _ = try ev(&it, "ztcl::vm stop vm1");
    try std.testing.expectEqualStrings("stopped", try ev(&it, "ztcl::vm status vm1"));
    _ = try ev(&it, "ztcl::vm delete vm1");
    // A share of a folder of the root (virtio-fs with a DAX window), read
    // and written in the guest. The init of the test image mounts share0
    // at /mnt/share at boot and writes from-guest.txt in it.
    _ = try ev(&it, "file delete -force share-test; file mkdir share-test/sub; set f [open share-test/sub/in.txt w]; puts -nonewline $f {from the host}; close $f");
    _ = try ev(&it, "set v [ztcl::vm create -kernel bzImage -initrd initramfs.cpio.gz -memory 128 -share {share-test /mnt rw}]; ztcl::vm start $v");
    _ = try ev(&it, "close [ztcl::vm vsock $v 1025 -timeout 10000]; ztcl::vm mount $v share0 /mnt");
    try std.testing.expectEqualStrings("from the host", try ev(&it, "dict get [ztcl::vm exec $v /bin/busybox cat /mnt/sub/in.txt] stdout"));
    try std.testing.expectEqualStrings("0", try ev(&it, "dict get [ztcl::vm exec $v /bin/busybox sh -c {echo -n from the guest > /mnt/out.txt && /bin/busybox mkdir /mnt/made && /bin/busybox mv /mnt/sub/in.txt /mnt/made/moved.txt}] exit"));
    try std.testing.expectEqualStrings("from-guest.txt in.txt made out.txt sub", try ev(&it, "lsort [list in.txt {*}[lmap x [glob -tails -directory share-test *] {set x}]]"));
    try std.testing.expectEqualStrings("written by the guest\n", try ev(&it, "set f [open share-test/from-guest.txt]; set t [read $f]; close $f; set t"));
    try std.testing.expectEqualStrings("from the guest", try ev(&it, "set f [open share-test/out.txt]; set t [read $f]; close $f; set t"));
    try std.testing.expectEqualStrings("from the host", try ev(&it, "set f [open share-test/made/moved.txt]; set t [read $f]; close $f; set t"));
    const ls = try ev(&it, "dict get [ztcl::vm exec $v /bin/busybox ls -l /mnt/out.txt] stdout");
    try std.testing.expect(std.mem.indexOf(u8, ls, " 14 ") != null);
    _ = try ev(&it, "ztcl::vm stop $v; ztcl::vm delete $v; file delete -force share-test");
}

test "ztcl::vm image: install, list, and create -image through the store" {
    if (comptime !@import("vmstore.zig").supported) return error.SkipZigTest;
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    // A release folder in the jail: the signed manifest of the fixtures
    // and its arm64 kernel, the 4 bytes "test".
    try tmp.dir.createDirPath(std.testing.io, "jail/rel");
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "jail/rel/manifest.json", .data = @embedFile("vmimage_fixtures/manifest.json") });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "jail/rel/manifest.json.sig", .data = @embedFile("vmimage_fixtures/manifest.json.sig.good") });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "jail/rel/Image", .data = "test" });
    const jail = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/jail", .{tmp.sub_path});
    defer a.free(jail);
    const store = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/store", .{tmp.sub_path});
    defer a.free(store);
    var it: tcl.Interp = undefined;
    try it.init(a);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.vm) | @backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setRoot(&it, jail);
    it.hosts.vm.image_store = store;
    const ev = struct {
        fn f(x: *tcl.Interp, s: []const u8) ![]const u8 {
            const v = x.eval(s) catch |e| {
                std.debug.print("tcl error: {s}\n", .{x.str(x.result) catch ""});
                return e;
            };
            return x.str(v);
        }
    }.f;
    // The fixture has files for arm64 only, and install needs the files
    // of the host.
    if (comptime std.mem.eql(u8, @import("vmstore.zig").host_arch, "arm64")) {
        try std.testing.expectEqualStrings("ztcl-guest-test 3", try ev(&it, "set r [ztcl::vm image install /rel]; list [dict get $r name] [dict get $r counter]"));
        try std.testing.expect(std.mem.indexOf(u8, try ev(&it, "ztcl::vm image list"), "ztcl-guest-test") != null);
    } else {
        try std.testing.expectEqualStrings("ZTCL VM IMAGE MISSING", try ev(&it, "catch {ztcl::vm image install /rel}; join [lrange $::errorCode 0 3] { }"));
        try std.testing.expectEqualStrings("", try ev(&it, "ztcl::vm image list"));
    }
    // A downgrade needs its own capability, and -force is no downgrade.
    try std.testing.expectEqualStrings("ZTCL VM DOWNGRADE", try ev(&it, "catch {ztcl::vm image install /rel -allow-downgrade}; join [lrange $::errorCode 0 2] { }"));
    try std.testing.expectEqualStrings("1", try ev(&it, "catch {ztcl::vm image install /rel -force}"));
    // create -image on the Windows Hypervisor Platform. KVM has no
    // -image yet.
    if (comptime @import("builtin").os.tag != .windows) return;
    @import("whp.zig").probe() catch return;
    try std.testing.expectEqualStrings("-image gives the kernel, the initramfs, and the command line: no -kernel, -initrd, or -cmdline with it", try ev(&it, "catch {ztcl::vm create -image ztcl-guest-test -kernel /rel/Image} m; set m"));
    try std.testing.expectEqualStrings("ZTCL VM IMAGE NAME", try ev(&it, "catch {ztcl::vm create -image no-such-image}; join [lrange $::errorCode 0 3] { }"));
}

fn failedFetch(_: ?*anyopaque, _: []const u8, _: i32, _: u64) tcl.microvm.FetchError!void {
    return error.Network;
}

test "ztcl::vm image fetch -url needs a host of the network policy" {
    if (comptime !@import("vmstore.zig").supported) return error.SkipZigTest;
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const store = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/store", .{tmp.sub_path});
    defer a.free(store);
    var it: tcl.Interp = undefined;
    try it.init(a);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.vm) | @backingInt(tcl.interp.Capability.socket));
    it.hosts.vm.image_store = store;
    it.hosts.vm.fetch = failedFetch;
    // The default policy allows loopback only: the hook never sees the
    // other host.
    try std.testing.expectEqualStrings("ZTCL NET DENIED", try it.str(try it.eval("catch {ztcl::vm image fetch -url https://192.0.2.1/rel/}; join [lrange $::errorCode 0 2] { }")));
    try std.testing.expectEqualStrings("ZTCL VM FETCH", try it.str(try it.eval("catch {ztcl::vm image fetch -url http://127.0.0.1:1/rel/}; join [lrange $::errorCode 0 2] { }")));
}

test "ztcl::vm on Windows: create -image boots the signed test release with its verity root" {
    const builtin = @import("builtin");
    if (comptime !(builtin.os.tag == .windows and builtin.cpu.arch == .x86_64)) return error.SkipZigTest;
    @import("whp.zig").probe() catch return error.SkipZigTest;
    // The release of tools/vm-guest/fetch-test-image.tcl in
    // zig-out/vm-image-test, signed with the test key that a test build
    // trusts.
    std.Io.Dir.cwd().access(std.testing.io, "zig-out/vm-image-test/manifest.json", .{}) catch return error.SkipZigTest;
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const store = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer a.free(store);
    var it: tcl.Interp = undefined;
    try it.init(a);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.vm) | @backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setRoot(&it, "zig-out");
    it.hosts.vm.image_store = store;
    const ev = struct {
        fn f(x: *tcl.Interp, s: []const u8) ![]const u8 {
            const v = x.eval(s) catch |e| {
                std.debug.print("tcl error: {s}\n", .{x.str(x.result) catch ""});
                return e;
            };
            return x.str(v);
        }
    }.f;
    try std.testing.expectEqualStrings("ztcl-guest-test", try ev(&it, "dict get [ztcl::vm image install /vm-image-test] name"));
    _ = try ev(&it, "set v [ztcl::vm create -image ztcl-guest-test -memory 256]; ztcl::vm start $v");
    // The agent of the image answers its probe, then runs a program of
    // the root: a squashfs on dm-verity over the first disk.
    _ = try ev(&it, "set ch [ztcl::vm vsock $v 1025 -timeout 15000]; read $ch 16; close $ch");
    const mounts = try ev(&it, "dict get [ztcl::vm exec $v /bin/busybox cat /proc/mounts] stdout");
    try std.testing.expect(std.mem.indexOf(u8, mounts, "/dev/root / squashfs ro") != null);
    const cmdline = try ev(&it, "dict get [ztcl::vm exec $v /bin/busybox cat /proc/cmdline] stdout");
    try std.testing.expect(std.mem.indexOf(u8, cmdline, "verity") != null);
    _ = try ev(&it, "ztcl::vm stop $v; ztcl::vm delete $v");
    // The pool: a guest of the pool is paused at its create, booted to the
    // agent, and the refill of the first create boots it. A Windows that
    // runs one guest in a process at a time has no pool.
    if (!@import("whp.zig").manyGuests()) return;
    it.hosts.vm.pool_size = 1;
    var from_pool = false;
    var k: usize = 0;
    while (k < 100 and !from_pool) : (k += 1) {
        _ = try ev(&it, "set v [ztcl::vm create -image ztcl-guest-test -memory 256]");
        from_pool = std.mem.eql(u8, try ev(&it, "ztcl::vm status $v"), "paused");
        if (!from_pool) {
            _ = try ev(&it, "ztcl::vm delete $v");
            tcl.proc.sleepMs(100);
        }
    }
    try std.testing.expect(from_pool);
    _ = try ev(&it, "ztcl::vm start $v; set ch [ztcl::vm vsock $v 1025 -timeout 15000]; read $ch 16; close $ch");
    try std.testing.expectEqualStrings("0", try ev(&it, "dict get [ztcl::vm exec $v /bin/busybox true] exit"));
    _ = try ev(&it, "ztcl::vm stop $v; ztcl::vm delete $v");
}

test "ztcl::vm: the capability, the jail of its paths, and the limits" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try std.testing.expectEqualStrings("0", try it.str(try it.eval("llength [info commands ztcl::vm]")));
    try it.allow(@backingInt(tcl.interp.Capability.vm) | @backingInt(tcl.interp.Capability.interp));
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("llength [info commands ztcl::vm]")));
    // A child interp has no `vm`, so the limits count the guests of one
    // interpreter.
    try std.testing.expectEqualStrings("0", try it.str(try it.eval("interp create k; k eval {llength [info commands ztcl::vm]}")));
    const builtin = @import("builtin");
    const on_kvm = builtin.os.tag == .linux and builtin.cpu.arch == .x86_64;
    const on_whp = builtin.os.tag == .windows and builtin.cpu.arch == .x86_64;
    if (builtin.os.tag != .macos and !on_kvm and !on_whp) {
        try std.testing.expectEqualStrings("ZTCL VM UNAVAILABLE", try it.str(try it.eval("catch {ztcl::vm create -kernel Image}; set ::errorCode")));
        return;
    }
    if (on_kvm) {
        // A host without access to /dev/kvm gives the fix in the error.
        @import("kvm.zig").probe() catch {
            try std.testing.expectEqualStrings("ZTCL VM UNAVAILABLE", try it.str(try it.eval("catch {ztcl::vm create -kernel Image}; set ::errorCode")));
            return;
        };
    }
    if (on_whp) {
        // A host with no hypervisor gives the fix in the error.
        @import("whp.zig").probe() catch {
            try std.testing.expectEqualStrings("ZTCL VM UNAVAILABLE", try it.str(try it.eval("catch {ztcl::vm create -kernel Image}; set ::errorCode")));
            return;
        };
    }
    try std.testing.expectEqualStrings("ZTCL VM KERNEL", try it.str(try it.eval("catch {ztcl::vm create}; set ::errorCode")));
    try std.testing.expectEqualStrings("ZTCL VM NOFILE", try it.str(try it.eval("catch {ztcl::vm create -kernel Image}; set ::errorCode")));
    try std.testing.expectEqualStrings("ZTCL VM LIMIT", try it.str(try it.eval("catch {ztcl::vm create -cpus 5}; set ::errorCode")));
    try std.testing.expectEqualStrings("ZTCL VM LIMIT", try it.str(try it.eval("catch {ztcl::vm create -memory 4096}; set ::errorCode")));
    try std.testing.expectEqualStrings("ZTCL VM NAME", try it.str(try it.eval("catch {ztcl::vm start vm9}; set ::errorCode")));

    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setHost(&it);
    _ = try it.eval(try testkit.own(it.alloc(), "file mkdir .zig-cache/ztcl-vm-test/share; close [open .zig-cache/ztcl-vm-test/Image w]"));
    try tcl.fsroot.setRoot(&it, try testkit.own(it.alloc(), ".zig-cache/ztcl-vm-test"));
    defer testkit.removeOwn("ztcl-vm-test");
    try std.testing.expectEqualStrings("POSIX EACCES {permission denied}", try it.str(try it.eval("catch {ztcl::vm create -kernel ../../build.zig}; set ::errorCode")));
    if (on_kvm or on_whp) {
        {
            try std.testing.expectEqualStrings("-image gives the kernel, the initramfs, and the command line: no -kernel, -initrd, or -cmdline with it", try it.str(try it.eval("catch {ztcl::vm create -image x -kernel Image} m; set m")));
            // A share is a folder below the root folder.
            _ = try it.eval("ztcl::vm delete [ztcl::vm create -kernel Image -share {share /mnt rw}]");
            try std.testing.expectEqualStrings("ENOTDIR", try it.str(try it.eval("catch {ztcl::vm create -kernel Image -share {Image /mnt}}; lindex $::errorCode 1")));
        }
        try std.testing.expectEqualStrings("bad mode \"rx\": must be ro or rw", try it.str(try it.eval("catch {ztcl::vm create -kernel Image -disk {Image rx}} m; set m")));
        // An empty kernel fails at the start, and the guest stays.
        _ = try it.eval("set v [ztcl::vm create -kernel Image]");
        try std.testing.expectEqualStrings("ZTCL VM KERNEL", try it.str(try it.eval("catch {ztcl::vm start $v}; set ::errorCode")));
        try std.testing.expectEqualStrings("created", try it.str(try it.eval("ztcl::vm status $v")));
        _ = try it.eval("ztcl::vm delete $v");
        return;
    }
    try std.testing.expectEqualStrings("bad mode \"rx\": must be ro or rw", try it.str(try it.eval("catch {ztcl::vm create -kernel Image -share {share /mnt rx}} m; set m")));
    // The test program has no entitlement for the framework.
    try std.testing.expectEqualStrings("ZTCL VM ENTITLEMENT", try it.str(try it.eval("catch {ztcl::vm create -kernel Image -share {share /mnt}}; set ::errorCode")));
}

test "vm: the image releases, the highest version first" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const json =
        \\[{"tag_name":"vm-image-v2","draft":false},{"tag_name":"v0.9.0","draft":false},
        \\ {"tag_name":"vm-image-v10","draft":false},{"tag_name":"vm-image-v11","draft":true},
        \\ {"tag_name":"vm-image-v1.5"},{"tag_name":"vm-image-vx"},{"tag_name":"vm-image-latest"},{"name":"no tag"}]
    ;
    const tags = try @import("microvm.zig").imageTags(arena.allocator(), json);
    try std.testing.expectEqual(@as(usize, 3), tags.len);
    try std.testing.expectEqualStrings("vm-image-v10", tags[0]);
    try std.testing.expectEqualStrings("vm-image-v2", tags[1]);
    try std.testing.expectEqualStrings("vm-image-v1.5", tags[2]);
    try std.testing.expectEqual(@as(usize, 0), (try @import("microvm.zig").imageTags(arena.allocator(), "[]")).len);
    try std.testing.expectError(error.NotList, @import("microvm.zig").imageTags(arena.allocator(), "{}"));
}

/// A mirror of the vendor for `ztcl::vm program fetch`: the signed
/// manifest of 2.1.333 of the fixtures at each version, and 4 bytes for
/// the program. Mode 1 changes one byte of the manifest.
const ProgramMirror = struct {
    mode: u8 = 0,
    urls: u8 = 0,
    fn fetch(ctx: ?*anyopaque, url: []const u8, fd: i32, max: u64) tcl.microvm.FetchError!void {
        const m: *ProgramMirror = @ptrCast(@alignCast(ctx.?));
        m.urls += 1;
        if (!std.mem.startsWith(u8, url, "https://downloads.claude.ai/claude-code-releases/")) return error.Status;
        var manifest: [@embedFile("vm/testdata/claude-code-2.1.333.json").len]u8 = @embedFile("vm/testdata/claude-code-2.1.333.json").*;
        if (m.mode == 1) manifest[20] ^= 1;
        const data: []const u8 = if (std.mem.endsWith(u8, url, "/manifest.json"))
            &manifest
        else if (std.mem.endsWith(u8, url, "/manifest.json.sig"))
            @embedFile("vm/testdata/claude-code-2.1.333.json.sig")
        else if (std.mem.endsWith(u8, url, "-musl/claude"))
            "test"
        else
            return error.Status;
        if (data.len > max) return error.TooLarge;
        switch (@import("sys.zig").write(fd, data)) {
            .n => |n| if (n != data.len) return error.Io,
            else => return error.Io,
        }
    }
};

test "ztcl::vm program: the checks of fetch and path, with no network" {
    if (comptime !@import("vmstore.zig").supported) return error.SkipZigTest;
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const store = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/store", .{tmp.sub_path});
    defer a.free(store);
    var it: tcl.Interp = undefined;
    try it.init(a);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.vm));
    it.hosts.vm.image_store = store;
    var mirror: ProgramMirror = .{};
    it.hosts.vm.fetch = ProgramMirror.fetch;
    it.hosts.vm.fetch_ctx = &mirror;
    const code = struct {
        fn f(x: *tcl.Interp, s: []const u8) ![]const u8 {
            const script = try std.fmt.allocPrint(std.testing.allocator, "catch {{{s}}}; join [lrange $::errorCode 0 3] {{ }}", .{s});
            defer std.testing.allocator.free(script);
            return x.str(try x.eval(script));
        }
    }.f;
    // A fetch needs socket; path does not.
    try std.testing.expectEqualStrings("ZTCL VM NONET", try code(&it, "ztcl::vm program fetch claude-code"));
    try std.testing.expectEqualStrings("ZTCL VM PROGRAM MISSING", try code(&it, "ztcl::vm program path claude-code"));
    try std.testing.expectEqual(@as(u8, 0), mirror.urls);
    try it.allow(@backingInt(tcl.interp.Capability.vm) | @backingInt(tcl.interp.Capability.socket));
    // The arguments.
    try std.testing.expectEqualStrings("ZTCL VM PROGRAM NAME", try code(&it, "ztcl::vm program fetch other"));
    try std.testing.expectEqualStrings("ZTCL VM PROGRAM VERSION", try code(&it, "ztcl::vm program fetch claude-code -version ../1"));
    try std.testing.expectEqualStrings("ZTCL VM PROGRAM ARCH", try code(&it, "ztcl::vm program fetch claude-code -arch riscv64"));
    try std.testing.expectEqualStrings("TCL LOOKUP INDEX OPTION", try code(&it, "ztcl::vm program fetch claude-code -size 1"));
    try std.testing.expectEqualStrings("TCL LOOKUP SUBCOMMAND", try code(&it, "ztcl::vm program get claude-code"));
    try std.testing.expectEqualStrings("TCL WRONGARGS", try code(&it, "ztcl::vm program fetch"));
    try std.testing.expectEqual(@as(u8, 0), mirror.urls);
    // The manifest is signed, and has the build; the 4 bytes of the
    // program are not the bytes of its entry.
    try std.testing.expectEqualStrings("ZTCL VM PROGRAM HASH", try code(&it, "ztcl::vm program fetch claude-code -arch x86_64"));
    try std.testing.expectEqual(@as(u8, 3), mirror.urls);
    try std.testing.expectEqualStrings("ZTCL VM PROGRAM HASH", try code(&it, "ztcl::vm program fetch claude-code -arch arm64"));
    // The signed manifest of 2.1.333 at the path of another version is
    // a rollback.
    try std.testing.expectEqualStrings("ZTCL VM PROGRAM VERSION", try code(&it, "ztcl::vm program fetch claude-code -version 2.1.334"));
    // A changed manifest fails its signature, and no program comes.
    mirror.mode = 1;
    mirror.urls = 0;
    try std.testing.expectEqualStrings("ZTCL VM PROGRAM SIGNATURE", try code(&it, "ztcl::vm program fetch claude-code"));
    try std.testing.expectEqual(@as(u8, 2), mirror.urls);
    // No failed fetch left a program, or a folder in tmp/ of the store.
    try std.testing.expectEqualStrings("ZTCL VM PROGRAM MISSING", try code(&it, "ztcl::vm program path claude-code -arch x86_64"));
    var tmpdir = try tmp.dir.openDir(std.testing.io, "store/tmp", .{ .iterate = true });
    defer tmpdir.close(std.testing.io);
    var walk = tmpdir.iterate();
    try std.testing.expect(try walk.next(std.testing.io) == null);
}

test "a guest probes its disks in order unless its image names them by PARTUUID (#2574)" {
    const probe = @import("microvm.zig").asyncProbe;
    try std.testing.expectEqualStrings("", probe("root=/dev/dm-0 dm-mod.waitfor=/dev/vda,/dev/vdb"));
    try std.testing.expectEqualStrings("", probe("root=/dev/dm-0 quiet"));
    try std.testing.expectEqualStrings("driver_async_probe=virtio-pci ", probe("dm-mod.waitfor=PARTUUID=6a1d4b2e-0000-4000-8000-000000000001"));
}
