//! The tests of `ztcl::wasm::host` and its import family `vm`: the
//! family is absent with no grant and with no capability `vm`, each bad
//! input gives an error code and the text of `last_error`, the compute
//! limit stops a module in an import, and a full run on KVM. The module
//! re-exports each import of the family, so a test calls an import with
//! `ztcl::wasm call`. The hex text came from `wasm-tools parse` of the
//! text in the comment.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const tcl = @import("../ztcl.zig");
const Capability = tcl.interp.Capability;

// (module
//   (import "vm" "last_error" (func $le (param i32 i32) (result i32)))
//   (import "vm" "create" (func $create (param i32 i32) (result i32)))
//   (import "vm" "start" (func $start (param i32) (result i32)))
//   (import "vm" "exec" (func $exec (param i32 i32 i32 i32 i32 i32) (result i32)))
//   (import "vm" "exit_code" (func $exit (param i32) (result i32)))
//   (import "vm" "output" (func $out (param i32 i32 i32 i32) (result i32)))
//   (import "vm" "status" (func $status (param i32) (result i32)))
//   (import "vm" "stop" (func $stop (param i32 i32) (result i32)))
//   (import "vm" "delete" (func $delete (param i32) (result i32)))
//   (import "vm" "snapshot" (func $snap (param i32 i32 i32) (result i32)))
//   (import "vm" "restore" (func $restore (param i32 i32) (result i32)))
//   (memory (export "memory") 1 4)
//   (func (export "spin") (loop (drop (call $status (i32.const 9))) (br 0)))
//   (func (export "grow") (param i32) (result i32) local.get 0 memory.grow)
//   (export "last_error" (func $le)) (export "create" (func $create))
//   ... and an export of the same name for each other import)
const vm_mod = "0061736d0100000001280660027f7f017f60017f017f60067f7f7f7f7f7f017f60047f7f7f7f017f60037f7f7f017f600000028a010b02766d0a6c6173745f6572726f72000002766d06637265617465000002766d057374617274000102766d0465786563000202766d09657869745f636f6465000102766d066f7574707574000302766d06737461747573000102766d0473746f70000002766d0664656c657465000102766d08736e617073686f74000402766d07726573746f7265000003030205010504010101040780010e066d656d6f72790200047370696e000b0467726f77000c0a6c6173745f6572726f72000006637265617465000105737461727400020465786563000309657869745f636f64650004066f757470757400050673746174757300060473746f7000070664656c657465000808736e617073686f74000907726573746f7265000a0a15020c000340410910061a0c000b0b0600200040000b0051046e616d65014a0b00026c6501066372656174650205737461727403046578656304046578697405036f75740606737461747573070473746f70080664656c6574650904736e61700a07726573746f7265";

// The setup of each test: the module $m, the procs `words` (a list of
// words in the form of the family), `put` (bytes at an address of the
// instance $w), and `err` (the text of last_error).
const setup = "package require ztcl::wasm::host\n" ++
    "set m [ztcl::wasm new [binary decode hex " ++ vm_mod ++ "]]\n" ++
    "proc words {args} { set b {}; foreach a $args { append b [binary format iu [string length $a]] $a }; return $b }\n" ++
    "proc put {at bytes} { ztcl::wasm memory $::w write $at $bytes; string length $bytes }\n" ++
    "proc err {} { set n [ztcl::wasm call $::w last_error 60000 1000]; ztcl::wasm memory $::w string 60000 [expr {min($n, 1000)}] }\n";

fn run(script: []const u8, caps: u32) ![]const u8 {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = 10_000_000;
    if (caps != 0) try it.allow(caps);
    const text = try std.mem.concat(std.testing.allocator, u8, &.{ setup, script });
    defer std.testing.allocator.free(text);
    const out = if (it.eval(text)) |v| try it.str(v) else |e| blk: {
        if (e != error.TclError) return e;
        break :blk try std.fmt.allocPrint(it.alloc(), "!{s}", .{try it.str(it.result)});
    };
    return std.testing.allocator.dupe(u8, out);
}

fn expectCaps(script: []const u8, want: []const u8, caps: u32) !void {
    const got = try run(script, caps);
    defer std.testing.allocator.free(got);
    std.testing.expectEqualStrings(want, got) catch |e| {
        std.debug.print("script: {s}\n", .{script});
        return e;
    };
}

const vm_cap = @backingInt(Capability.vm);
const grant = "set w [ztcl::wasm::host instantiate $m -grant {vm {-guests 2 -timeout 5000}}]\n";

test "ztcl::wasm::host: the family vm is absent by default" {
    // No grant: the imports do not exist, with or without the capability.
    try expectCaps("ztcl::wasm instantiate $m", "!missing import \"vm\" \"last_error\"", 0);
    try expectCaps("ztcl::wasm instantiate $m", "!missing import \"vm\" \"last_error\"", vm_cap);
    try expectCaps("ztcl::wasm::host instantiate $m", "!missing import \"vm\" \"last_error\"", vm_cap);
    // A grant with no capability vm.
    try expectCaps("catch {ztcl::wasm::host instantiate $m -grant {vm {}}} msg o; list $msg [dict get $o -errorcode]", "{the import family vm needs the capability vm} {ZTCL WASM GRANT vm}", 0);
    // Tcl commands of the host script cannot stand in for the family.
    try expectCaps("ztcl::wasm::host instantiate $m -grant {vm {}} -imports {vm {}}", "!the module name \"vm\" is in -imports and in -grant", vm_cap);
    try expectCaps("ztcl::wasm::host instantiate $m -grant {tk {}}", "!no import family \"tk\": must be vm, info, location, motion, audio", vm_cap);
    try expectCaps("ztcl::wasm::host instantiate $m -grant {vm {-bogus 1}}", "!bad option \"-bogus\" of the family vm: must be -fixed, -guests, -max-bytes, -options, -snapshots, or -timeout", vm_cap);
    try expectCaps("ztcl::wasm::host instantiate $m -grant {vm {-guests 0}}", "!the value of -guests must be an integer above 0: \"0\"", vm_cap);
    try expectCaps("ztcl::wasm::host instantiate $m -grant {vm {-options {-snapshot}}}", "!the option -snapshot of create is for restore: give -snapshots", vm_cap);
    try expectCaps("ztcl::wasm::host families", "vm info location motion audio", 0);
    try expectCaps("ztcl::wasm::host bogus", "!unknown subcommand \"bogus\": must be delete, families, or instantiate", 0);
}

test "ztcl::wasm::host: bad inputs of the family vm give error codes" {
    const cases = [_][2][]const u8{
        // A wrong handle.
        .{ "ztcl::wasm call $w start 9", "-2 {no guest with the handle 9}" },
        .{ "ztcl::wasm call $w status -1", "-2 {no guest with the handle -1}" },
        .{ "ztcl::wasm call $w output 3 1 0 0", "-2 {no guest with the handle 3}" },
        // A range outside the memory, a pointer above 2 GiB, and a huge length.
        .{ "ztcl::wasm call $w create 65530 100", "-3 {the range 65530 to 65630 is outside the memory of 65536 bytes}" },
        .{ "ztcl::wasm call $w create -5 4", "-3 {the range 4294967291 to 4294967295 is outside the memory of 65536 bytes}" },
        .{ "ztcl::wasm call $w create 0 -1", "-4 {the length 4294967295 is more than the limit of 67108864 bytes}" },
        .{ "ztcl::wasm call $w start 9; ztcl::wasm call $w last_error 65530 100", "-3 {no guest with the handle 9}" },
        // The memory can grow between two calls: each call checks the size.
        .{ "ztcl::wasm call $w grow 1; ztcl::wasm call $w create 65536 [put 65536 [words -kernel x]]", "-8 {the grant does not permit the option -kernel}" },
        .{ "put 0 [binary format iu 1]; ztcl::wasm call $w create 0 2", "-9 {the list of words ends in the length of a word}" },
        // Bad lists of words and options that the grant does not permit.
        .{ "put 0 [binary format iu 1000]; ztcl::wasm call $w create 0 4", "-9 {a word of 1000 bytes is longer than the rest of the list}" },
        .{ "ztcl::wasm call $w create 0 [put 0 [words -memory]]", "-9 {the options of create are not pairs of an option and a value}" },
        .{ "ztcl::wasm call $w create 0 [put 0 [words -kernel /boot/vmlinuz]]", "-8 {the grant does not permit the option -kernel}" },
        .{ "ztcl::wasm call $w create 0 [put 0 [words -share {/ /mnt rw}]]", "-8 {the grant does not permit the option -share}" },
        // Snapshots need a folder in the grant, and a plain name.
        .{ "ztcl::wasm call $w restore 0 [put 0 a]", "-8 {the grant has no folder for snapshots}" },
    };
    for (cases) |c| {
        const script = try std.mem.concat(std.testing.allocator, u8, &.{ grant, "list [", c[0], "] [err]" });
        defer std.testing.allocator.free(script);
        try expectCaps(script, c[1], vm_cap);
    }
    try expectCaps("set w [ztcl::wasm::host instantiate $m -grant {vm {-snapshots s}}]; list [ztcl::wasm call $w restore 0 [put 0 ../x]] [err]", "-9 {bad name of a snapshot \"../x\": use letters, digits, '.', '_', and '-'}", vm_cap);
    try expectCaps("set w [ztcl::wasm::host instantiate $m -grant {vm {-fixed {-memory 64}}}]; list [ztcl::wasm call $w create 0 [put 0 [words -memory 2048]]] [err]", "-8 {the host fixes the option -memory}", vm_cap);
    // last_error gives the full length and writes at most the capacity.
    try expectCaps(grant ++ "ztcl::wasm call $w start 9; list [ztcl::wasm call $w last_error 0 2] [ztcl::wasm memory $w read 0 3]", "26 no\x00", vm_cap);
    // A call after the delete of the instance has no instance.
    try expectCaps(grant ++ "ztcl::wasm::host delete $w; catch {ztcl::wasm call $w start 1} msg; set msg", "can not find wasm instance \"wasm0\"", vm_cap);
}

test "ztcl::wasm::host: the compute limit stops a module in a loop of imports" {
    // The loop ends with an error that no catch sees, and no unit is left.
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = 200_000;
    try it.allow(vm_cap);
    try std.testing.expectError(error.TclError, it.eval(setup ++ grant ++ "ztcl::wasm call $w spin"));
    try std.testing.expectEqual(@as(u64, 0), it.compute_limit);
    try expectCaps(grant ++ "catch {ztcl::wasm call $w spin -limit 5000} msg; set msg", "compute limit reached", vm_cap);
}

test "ztcl::wasm::host: a module runs a program in a guest on KVM" {
    if (comptime !(builtin.os.tag == .linux and builtin.cpu.arch == .x86_64)) return error.SkipZigTest;
    const io = std.testing.io;
    // The guest of tools/vm-guest (bzImage and agent.cpio) in
    // zig-out/vm-guest. A host with no KVM gives the code -6
    // (unavailable) for create.
    std.Io.Dir.cwd().access(io, "zig-out/vm-guest/bzImage", .{}) catch return error.SkipZigTest;
    std.Io.Dir.cwd().access(io, "zig-out/vm-guest/agent.cpio", .{}) catch return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(vm_cap | @backingInt(Capability.file));
    try tcl.fsroot.setRoot(&it, "zig-out/vm-guest");
    const text = try std.mem.concat(std.testing.allocator, u8, &.{
        setup,
        \\set w [ztcl::wasm::host instantiate $m -grant {vm {-fixed {-kernel bzImage -initrd agent.cpio -cmdline "rdinit=/sbin/agent quiet"} -guests 1 -timeout 10000}}]
        \\set g [ztcl::wasm call $w create 0 [put 0 [words -memory 64]]]
    });
    defer std.testing.allocator.free(text);
    const g = try it.str(try it.eval(text));
    if (std.mem.eql(u8, g, "-6")) return error.SkipZigTest;
    const v = it.eval(
        \\set out [list $g [ztcl::wasm call $w create 0 [put 0 [words -memory 64]]] [err]]
        \\lappend out [ztcl::wasm call $w start $g] [ztcl::wasm call $w status $g]
        \\set n [put 100 [words /bin/busybox sh -c {/bin/busybox cat; echo err >&2; exit 3}]]
        \\put 1000 in
        \\lappend out [ztcl::wasm call $w exec $g 100 $n 1000 2 0] [ztcl::wasm call $w exit_code $g]
        \\set k [ztcl::wasm call $w output $g 1 2000 100]
        \\lappend out [ztcl::wasm memory $w read 2000 $k]
        \\set k [ztcl::wasm call $w output $g 2 2000 100]
        \\lappend out [ztcl::wasm memory $w read 2000 $k]
        \\set n [put 100 [words /bin/busybox sleep 5]]
        \\lappend out [ztcl::wasm call $w exec $g 100 $n 0 0 300]
        \\lappend out [ztcl::wasm call $w stop $g 1] [ztcl::wasm call $w status $g]
        \\set n [put 100 [words /bin/busybox true]]
        \\lappend out [ztcl::wasm call $w exec $g 100 $n 0 0 0]
        \\lappend out [ztcl::wasm call $w delete $g] [ztcl::wasm call $w delete $g]
        \\ztcl::wasm::host delete $w
        \\set out
    ) catch |e| {
        std.debug.print("tcl error: {s}\n", .{it.str(it.result) catch ""});
        return e;
    };
    try std.testing.expectEqualStrings("1 -7 {the module has 1 guests, the limit of the grant} 0 2 0 3 in {err\n} -5 0 6 -10 0 -2", try it.str(v));
}
