//! The tests of the import families info, location, motion, and audio
//! of `ztcl::wasm::host` (host_device.tcl), with the fake host of the
//! device APIs (device_fake.zig): a family needs its capability, the
//! imports give the readings, a watch calls `app_event` with each
//! reading, `event_f64` gives NaN outside an event, the handles end, and
//! the grant limits the live handles. The module is
//! tests/wasm/device_mod.zig; its header has the command that made the
//! hex below.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("../ztcl.zig");
const Capability = tcl.interp.Capability;

const device_mod = "0061736d01000000012d0860027f7f017c60027f7f017f60047f7f7f7f017f60017f017f6000017f60037f7f7f017f6000017c60017f0002bb010b04696e666f096576656e745f663634000004696e666f0a6c6173745f6572726f72000104696e666f096576656e745f7374720002066d6f74696f6e036861730003086c6f636174696f6e0a7065726d697373696f6e0004086c6f636174696f6e03676574000504696e666f0663616e63656c000304696e666f057761746368000104696e666f0776696272617465000104696e666f0d6e6574776f726b5f666c616773000404696e666f0d626174746572795f6c6576656c000403121106040404040604040704040303030304040405017001010105030100110609017f01418080c0000b07c90113066d656d6f727902000f5f5f737461636b5f706f696e7465720300086e6f5f6576656e74000b096572726f725f627566000c0a6572726f725f74657874000d04776f7264000e08776f72645f6c656e000f066e756d62657200100863616c6c6261636b001105636f756e740012096170705f6576656e7400130b6861735f68656164696e67001407616c6c6f7765640015066c6f6361746500160473746f7000170d77617463685f6261747465727900180462757a7a001905666c616773001a056c6576656c001b0ab603111f0041002802b480c080004108410541002d00c080c080001b1080808080000b080041c180c080000b110041c180c080004180021081808080000b080041c882c080000b0b0041002802c482c080000b0b0041002b038883c080000b0b00410028029083c080000b0b00410028029483c080000b77004100200036029083c080004100410028029483c0800041016a36029483c08000410041002802b480c080004108410541002d00c080c080001b10808080800039038883c08000410041002802b880c080004107410541002d009883c080001b41c882c0800041c0001082808080003602c482c080000b0a0041031083808080000b08001084808080000b4200410041013a00c080c080004100419480c080003602b480c080004100418680c080003602b880c08000410041013a009883c080004100410020001085808080000b0a0020001086808080000b40004100418080c080003602b480c080004100418e80c080003602b880c08000410041003a00c080c08000410041003a009883c08000410020001087808080000b130041a080c0800020004102741088808080000b08001089808080000b0800108a808080000b0b4d0200418080c0000b346c6576656c006e6f7468696e67007374617465006c617469747564650000000064000000320000006400000032000000640000000041b480c0000b08000010000e001000";

const setup = "package require ztcl::wasm::host\n" ++
    "set m [ztcl::wasm new [binary decode hex " ++ device_mod ++ "]]\n" ++
    "proc call {args} { ztcl::wasm call $::w {*}$args }\n" ++
    "proc err {} { set n [call error_text]; ztcl::wasm memory $::w string [call error_buf] $n }\n";

const caps = @backingInt(Capability.package) | @backingInt(Capability.device) | @backingInt(Capability.location) |
    @backingInt(Capability.sensors) | @backingInt(Capability.audio) | @backingInt(Capability.event);

fn run(script: []const u8, c: u32, fake: bool) ![]const u8 {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = 10_000_000;
    @import("../testkit.zig").fakeEvents(&it);
    if (fake) it.hosts.device = tcl.device_fake.host;
    try it.allow(c);
    const text = try std.mem.concat(std.testing.allocator, u8, &.{ setup, script });
    defer std.testing.allocator.free(text);
    const out = if (it.eval(text)) |v| try it.str(v) else |e| blk: {
        if (e != error.TclError) return e;
        break :blk try std.fmt.allocPrint(it.alloc(), "!{s}", .{try it.str(it.result)});
    };
    return std.testing.allocator.dupe(u8, out);
}

fn expectRun(script: []const u8, want: []const u8, c: u32, fake: bool) !void {
    const got = try run(script, c, fake);
    defer std.testing.allocator.free(got);
    std.testing.expectEqualStrings(want, got) catch |e| {
        std.debug.print("script: {s}\n", .{script});
        return e;
    };
}

const grant = "set w [ztcl::wasm::host instantiate $m -grant {info {} location {} motion {}}]\n";

test "ztcl::wasm::host: each device family needs its capability" {
    const no_device = caps & ~@backingInt(Capability.device);
    try expectRun(grant, "!the import family info needs the capability device", no_device, true);
    try expectRun("ztcl::wasm::host instantiate $m -grant {audio {}}", "!the import family audio needs the capability audio", caps & ~@backingInt(Capability.audio), true);
    try expectRun("ztcl::wasm::host instantiate $m -grant {audio {-bytes 1}}", "!bad option \"-bytes\" of the family audio: must be -handles, or -max-bytes", caps, true);
    // With no grant, the imports do not exist.
    try expectRun("ztcl::wasm::host instantiate $m", "!missing import \"info\" \"event_f64\"", caps, true);
}

test "ztcl::wasm::host: the device families give the readings and the events" {
    try expectRun(grant ++
        \\set r [list [call level] [call flags] [call buzz 5] [call has_heading] [call allowed]]
        \\set h [call watch_battery 7]
        \\update
        \\set s [ztcl::wasm memory $w string [call word] [call word_len]]
        \\lappend r [call count] [call callback] [call number] $s [call no_event]
        \\lappend r [call stop $h] [call stop $h] [call stop 99] [err]
        \\call locate 9
        \\update
        \\lappend r [call count] [call callback] [call number] [call word_len]
        \\ztcl::wasm::host delete $w
        \\set r
    , "80 1 0 1 0 3 7 82.0 charging NaN 0 0 -2 {no handle 99} 4 9 42.3314 -9", caps, true);
}

test "ztcl::wasm::host: the grant limits the live handles of a family" {
    try expectRun("set w [ztcl::wasm::host instantiate $m -grant {info {-handles 1} location {} motion {}}]\n" ++
        \\set a [call watch_battery 1]
        \\set b [call watch_battery 2]
        \\list $a $b [err] [call stop $a] [call watch_battery 3]
    , "1 -7 {the module has 1 handles of info, the most of the grant} 0 2", caps, true);
}

test "ztcl::wasm::host: a family with no service gives unavailable" {
    // No device host: the commands exist, and each answer is unavailable.
    try expectRun(grant ++ "list [call level] [err]", "-6 {the battery is not available on this platform}", caps, false);
}

test "ztcl::wasm::host: an embedder gives the device events later" {
    // ztk queues an event that comes while the module runs: the module
    // sees no event until the embedder calls Deliver.
    try expectRun(grant ++
        \\set q {}
        \\set ::ztcl::wasm::host::device::deliver {apply {{ctx cb d} {lappend ::q [list $ctx $cb $d]}}}
        \\call watch_battery 5
        \\update
        \\set r [list [llength $q] [call count]]
        \\foreach e $q { ::ztcl::wasm::host::device::Deliver {*}$e }
        \\lappend r [call count] [call callback] [call number]
    , "3 0 3 5 82.0", caps, true);
}
