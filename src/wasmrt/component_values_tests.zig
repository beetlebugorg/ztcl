//! The tests of the values of components: texts, lists, records, and
//! choices in both directions, and a component that breaks the rules of
//! the canonical ABI. The component is hex text that `wasm-tools parse`
//! made from the text format, which is in the comment above it.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("../ztcl.zig");

// (component
//   (type $reading' (record (field "name" string) (field "value" f64)))
//   (import "reading" (type $reading (eq $reading')))
//   (type $state' (enum "off" "on" "auto"))
//   (import "state" (type $state (eq $state')))
//   (type $marks' (flags "a" "b" "c" "d" "e" "f" "g" "h" "i"))
//   (import "marks" (type $marks (eq $marks')))
//   (type $any' (variant (case "none") (case "u" u32) (case "f" f32) (case "d" f64) (case "l" u64) (case "s" string) (case "r" $reading)))
//   (import "any" (type $any (eq $any')))
//   (type $all' (record (field "list" (list $reading)) (field "tuple" (tuple u8 s64 char)) (field "opt" (option (option string)))
//     (field "res" (result u8 (error string))) (field "done" (result)) (field "state" $state) (field "marks" $marks)
//     (field "bytes" (list u8)) (field "any" (list $any)) (field "ok" bool)))
//   (import "all" (type $all (eq $all')))
//   (import "give" (func $give (param "x" $any) (result $any)))
//   (import "both" (func $both (param "x" $all) (result $all)))
//   (import "cb" (func $cb))
//   (core module $m
//     (import "" "cb" (func $cb))
//     (memory (export "m") 4)
//     (global $mode (mut i32) (i32.const 0))
//     (global $c (mut i32) (i32.const 1024))
//     (func (export "mode") (param i32) (global.set $mode (local.get 0)))
//     (func $r (export "r") (param i32 i32 i32 i32) (result i32)
//       (if (i32.eq (global.get $mode) (i32.const 1)) (then (return (i32.const 1025))))
//       (if (i32.eq (global.get $mode) (i32.const 2)) (then (return (i32.const -16))))
//       (if (i32.eq (global.get $mode) (i32.const 3)) (then (call $cb)))
//       (if (i32.eq (global.get $mode) (i32.const 4)) (then (unreachable)))
//       (if (i32.eq (global.get $mode) (i32.const 5)) (then (drop (memory.grow (i32.const 1)))))
//       (global.set $c (i32.and (i32.add (global.get $c) (i32.sub (local.get 2) (i32.const 1))) (i32.sub (i32.const 0) (local.get 2))))
//       (global.get $c) (global.set $c (i32.add (global.get $c) (local.get 3))))
//     (func (export "id") (param i32) (result i32) (local.get 0))
//     (func (export "two") (param i32 i32) (result i32)
//       (i32.store (i32.const 8) (local.get 0)) (i32.store (i32.const 12) (local.get 1)) (i32.const 8))
//     (func (export "one") (param i32) (result i32) (i32.store (i32.const 8) (local.get 0)) (i32.const 8))
//     (func (export "len") (param i32 i32) (result i32) (local.get 1))
//     (func (export "share") (param i32) (result i32) (local $i i32)
//       (loop
//         (i32.store (i32.add (i32.const 1024) (i32.mul (local.get $i) (i32.const 8))) (i32.const 131072))
//         (i32.store (i32.add (i32.const 1028) (i32.mul (local.get $i) (i32.const 8))) (i32.const 60000))
//         (br_if 0 (i32.lt_u (local.tee $i (i32.add (local.get $i) (i32.const 1))) (local.get 0))))
//       (i32.store (i32.const 8) (i32.const 1024)) (i32.store (i32.const 12) (local.get 0)) (i32.const 8)))
//   (core func $cb' (canon lower (func $cb)))
//   (core instance $i (instantiate $m (with "" (instance (export "cb" (func $cb'))))))
//   (alias core export $i "m" (core memory $mem))
//   (alias core export $i "r" (core func $r))
//   (core func $give' (canon lower (func $give) (memory $mem) (realloc $r)))
//   (core func $both' (canon lower (func $both) (memory $mem) (realloc $r)))
//   (core module $n
//     (import "" "give" (func $give (param i32 i64 i32 f64 i32)))
//     (import "" "both" (func $both (param i32 i32)))
//     (func (export "give") (param i32 i64 i32 f64) (result i32)
//       (call $give (local.get 0) (local.get 1) (local.get 2) (local.get 3) (i32.const 64)) (i32.const 64))
//     (func (export "both") (param i32) (result i32) (call $both (local.get 0) (i32.const 64)) (i32.const 64)))
//   (core instance $j (instantiate $n (with "" (instance (export "give" (func $give')) (export "both" (func $both'))))))
//   (func (export "mode") (param "x" u32) (canon lift (core func $i "mode")))
//   (func (export "give") (param "x" $any) (result $any) (canon lift (core func $j "give") (memory $mem) (realloc $r)))
//   (func (export "both") (param "x" $all) (result $all) (canon lift (core func $j "both") (memory $mem) (realloc $r)))
//   (func (export "len") (param "x" (list $any)) (result u32) (canon lift (core func $i "len") (memory $mem) (realloc $r)))
//   (func (export "size") (param "x" string) (result u32) (canon lift (core func $i "len") (memory $mem) (realloc $r)))
//   (func (export "share") (param "n" u32) (result (list string)) (canon lift (core func $i "share") (memory $mem)))
//   (func (export "text") (param "at" u32) (param "n" u32) (result string) (canon lift (core func $i "two") (memory $mem)))
//   (func (export "bytes") (param "at" u32) (param "n" u32) (result (list u8)) (canon lift (core func $i "two") (memory $mem)))
//   (func (export "nums") (param "at" u32) (param "n" u32) (result (list u32)) (canon lift (core func $i "two") (memory $mem)))
//   (func (export "pair") (param "at" u32) (result (tuple u32 u32)) (canon lift (core func $i "id") (memory $mem)))
//   (func (export "state") (param "x" u32) (result $state) (canon lift (core func $i "id")))
//   (func (export "marks") (param "x" u32) (result $marks) (canon lift (core func $i "id")))
//   (func (export "opt") (param "x" u32) (result (option u8)) (canon lift (core func $i "one") (memory $mem)))
//   (func (export "res") (param "x" u32) (result (result u8 (error u8))) (canon lift (core func $i "one") (memory $mem)))
//   (func (export "any") (param "x" u32) (result $any) (canon lift (core func $i "one") (memory $mem))))
const vals = "0061736d0d0001000710017202046e616d65730576616c7565750a0d01000772656164696e67030000070f016d03036f6666026f6e046175746f0a0b01000573746174650300020715016e090161016201630164016501660167016801690a0b0100056d61726b730300040728017107046e6f6e650000017501790001660176000164017500016c017700017301730001720101000a09010003616e7903000607550970016f037d78746b736b0a6a017d01736a0000707d7007720a046c69737408057475706c6509036f70740b037265730c04646f6e650d05737461746503056d61726b73050562797465730e03616e790f026f6b7f0a09010003616c6c030010070801400101780700070a09010004676976650112070801400101781100110a09010004626f74680113070501400001000a070100026362011401f1020061736d01000000011b0560000060017f0060047f7f7f7f017f60017f017f60027f7f017f020701000263620000030807010203040304030503010004060c027f0141000b7f014180080b072f08016d0200046d6f646500010172000202696400030374776f0004036f6e650005036c656e000605736861726500070ac901070600200024000b5200230041014604404181080f0b2300410246044041700f0b2300410346044010000b23004104460440000b23004105460440410140001a0b2301200241016b6a410020026b7124012301230120036a24010b040020000b120041082000360200410c200136020041080b0b004108200036020041080b040020010b4401017f0340418008200141086c6a41808008360200418408200141086c6a41e0d403360200200141016a22012000490d000b4108418008360200410c200036020041080b0027046e616d650002016d010802000263620201720206010701010169070a0200046d6f646501016308050101000200020e0201010263620000000001001200060d0200020101016d00000101017208110201000002030004010100010203000401018b010061736d01000000011b0460057f7e7f7c7f0060027f7f0060047f7e7f7c017f60017f017f02110200046769766500000004626f746800010303020203070f020467697665000204626f746800030a21021200200020012002200341c000100041c0000b0c00200041c000100141c0000b0018046e616d650002016e010d020004676976650104626f746802170201020467697665000204626f7468000300010100120207080140010178790100060a0100000101046d6f6465080601000004001507080140010178070007060a01000001030467697665080a0100000502030004011607080140010178110011060a010000010304626f7468080a01000006020300040117070a0270074001017818007906090100000101036c656e080a010000070203000401190708014001017873007906090100000101036c656e080a0100000802030004011a070a0270734001016e79001b060b01000001010573686172650808010000090103001c070c01400202617479016e790073060901000001010374776f08080100000a0103001d070e02707d400202617479016e79001e060901000001010374776f08080100000b0103001f070e027079400202617479016e790020060901000001010374776f08080100000c01030021070d026f02797940010261747900220608010000010102696408080100000d01030023070801400101787900030608010000010102696408060100000e0024070801400101787900050608010000010102696408060100000f0025070a026b7d4001017879002606090100000101036f6e6508080100001001030027070d026a017d017d4001017879002806090100000101036f6e65080801000011010300290708014001017879000706090100000101036f6e650808010000120103002a0b88010f00046d6f64650103000004676976650104000004626f746801050000036c656e010600000473697a650107000005736861726501080000047465787401090000056279746573010a0000046e756d73010b00000470616972010c0000057374617465010d0000056d61726b73010e0000036f7074010f0000037265730110000003616e7901110000a9010e636f6d706f6e656e742d6e616d6501190000040003636227010172020567697665270305626f746827010800020100036d656d010900110200016d01016e010900120201016903016a011201030004676976650104626f7468020263620149030a000872656164696e6727010772656164696e6702067374617465270305737461746504066d61726b732705056d61726b730604616e79270703616e791004616c6c271103616c6c";

const setup =
    \\package require ztcl::wasm
    \\proc same x {set ::got $x}
    \\proc called {} {set ::called 1}
    \\set called 0
    \\proc new args {ztcl::wasm instantiate $::c -imports {give same both same cb called} {*}$args}
    \\proc fail args {catch $args r; return $r}
    \\set all [dict create list {{name a value 1.5} {name {} value -2.0}} tuple [list 255 -9 \u20ac] opt x \
    \\    res {error no} done ok state auto marks {a i} bytes [binary format H* 00ff80] any {none {s {b c}} {l 3}} ok 1]
    \\
;

/// Runs `script` with a new instance `$w` and compares its result. An
/// error is "!MESSAGE".
fn expect(script: []const u8, want: []const u8) !void {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.tcl = .v9_0;
    it.compute_limit = 10_000_000;
    it.mem_limit = 64 << 20;
    const text = try std.mem.concat(std.testing.allocator, u8, &.{ setup, "set hex ", vals, "\nset c [ztcl::wasm component [binary decode hex $hex]]\nset w [new]\n", script });
    defer std.testing.allocator.free(text);
    const got = if (it.eval(text)) |v| try it.str(v) else |e| blk: {
        if (e != error.TclError) return e;
        break :blk try std.fmt.allocPrint(it.alloc(), "!{s}", .{try it.str(it.result)});
    };
    std.testing.expectEqualStrings(want, got) catch |e| {
        std.debug.print("script: {s}\n", .{script});
        return e;
    };
}

test "component values: each case of a variant goes both ways" {
    try expect("ztcl::wasm call $w give none", "none");
    try expect("ztcl::wasm call $w give {u 7}", "u 7");
    try expect("ztcl::wasm call $w give {f 0.5}", "f 0.5");
    try expect("ztcl::wasm call $w give {d 0.1}", "d 0.1");
    try expect("ztcl::wasm call $w give {l 18446744073709551615}", "l 18446744073709551615");
    try expect("ztcl::wasm call $w give {r {name a value 1}}", "r {name a value 1.0}");
    try expect("string equal [ztcl::wasm call $w give \"s h\\u00e9\"] \"s h\\u00e9\"", "1");
}

test "component values: a record of many types goes both ways" {
    try expect("set r [ztcl::wasm call $w both $all]; foreach k [dict keys $all] {if {[dict get $r $k] ne [dict get $all $k] || [dict get $got $k] ne [dict get $all $k]} {lappend bad $k $r}}; list [dict keys $r] [info exists bad]", "{list tuple opt res done state marks bytes any ok} 0");
    try expect("dict get [ztcl::wasm call $w both [dict create ok yes {*}[dict remove $all ok]]] ok", "1");
    try expect("dict get [ztcl::wasm call $w both [dict replace $all opt {}]] opt", "");
    try expect("dict get [ztcl::wasm call $w both [dict replace $all opt {{}}]] opt", "{}");
    try expect("string length [dict get [ztcl::wasm call $w both [dict replace $all bytes [string repeat \\xff 5000]]] bytes]", "5000");
}

test "component values: a wrong value is an error and the instance stays good" {
    try expect("list [string range [fail ztcl::wasm call $w both [dict remove $all ok]] 0 91] [ztcl::wasm call $w size abc]", "{expected a dict with the keys list, tuple, opt, res, done, state, marks, bytes, any, ok but } 3");
    try expect("list [string range [fail ztcl::wasm call $w both [dict replace $all more 1]] 0 91] [ztcl::wasm call $w size abc]", "{expected a dict with the keys list, tuple, opt, res, done, state, marks, bytes, any, ok but } 3");
    try expect("list [string range [fail ztcl::wasm call $w both [dict replace $all opt {1 2}]] 0 91] [ztcl::wasm call $w size abc]", "{expected an empty list or a list of one value but got \"1 2\"} 3");
    try expect("list [string range [fail ztcl::wasm call $w both [dict replace $all tuple {1 2}]] 0 91] [ztcl::wasm call $w size abc]", "{expected a tuple of 3 values but got 2} 3");
    try expect("list [string range [fail ztcl::wasm call $w both [dict replace $all state no]] 0 91] [ztcl::wasm call $w size abc]", "{expected one of off, on, auto but got \"no\"} 3");
    try expect("list [string range [fail ztcl::wasm call $w both [dict replace $all marks {a z}]] 0 91] [ztcl::wasm call $w size abc]", "{expected one of a, b, c, d, e, f, g, h, i but got \"z\"} 3");
    try expect("list [string range [fail ztcl::wasm call $w both [dict replace $all done {ok 1}]] 0 91] [ztcl::wasm call $w size abc]", "{expected a case with no value but got \"ok 1\"} 3");
    try expect("list [string range [fail ztcl::wasm call $w both [dict replace $all res ok]] 0 91] [ztcl::wasm call $w size abc]", "{expected a case and its value but got \"ok\"} 3");
    try expect("list [string range [fail ztcl::wasm call $w both [dict replace $all list {{name a}}]] 0 91] [ztcl::wasm call $w size abc]", "{expected a dict with the keys name, value but got \"name a\"} 3");
    try expect("list [string range [fail ztcl::wasm call $w both {a b c}] 0 91] [ztcl::wasm call $w size abc]", "{missing value to go with key} 3");
    try expect("list [string range [fail ztcl::wasm call $w give {}] 0 91] [ztcl::wasm call $w size abc]", "{expected one of none, u, f, d, l, s, r but got \"\"} 3");
    try expect("list [string range [fail ztcl::wasm call $w give {s a b}] 0 91] [ztcl::wasm call $w size abc]", "{expected a case, or a list of a case and its value but got \"s a b\"} 3");
    try expect("list [string range [fail ztcl::wasm call $w give [list s \\ud800]] 0 91] [ztcl::wasm call $w size abc]", "{the text has a surrogate, which is no character of UTF-8} 3");
    try expect("fail ztcl::wasm call $w both [dict replace $all bytes \\u20ac]", "expected code point values below 0xff but value at byte offset 0 was 0x20ac");
}

test "component values: an address or a length outside the memory is a trap" {
    try expect("ztcl::wasm call $w text 4294967295 2", "!wasm trap: out of bounds memory access");
    try expect("ztcl::wasm call $w text 262144 0", "");
    try expect("ztcl::wasm call $w text 262144 1", "!wasm trap: out of bounds memory access");
    try expect("ztcl::wasm call $w text 1 262144", "!wasm trap: out of bounds memory access");
    try expect("ztcl::wasm call $w bytes 4294967295 4294967295", "!wasm trap: out of bounds memory access");
    try expect("ztcl::wasm call $w nums 2 1", "!wasm trap: unaligned pointer");
    try expect("ztcl::wasm call $w nums 262140 1", "0");
    try expect("ztcl::wasm call $w nums 262144 1", "!wasm trap: out of bounds memory access");
    try expect("ztcl::wasm call $w nums 8 1073741824", "!the values of the call have more bytes than its limit (-most)");
    try expect("ztcl::wasm call $w nums 8 536870913", "!the values of the call have more bytes than its limit (-most)");
    try expect("ztcl::wasm call $w pair 2", "!wasm trap: unaligned pointer");
    try expect("ztcl::wasm call $w pair 262140", "!wasm trap: out of bounds memory access");
    try expect("binary encode hex [ztcl::wasm call $w bytes 262140 4]", "00000000");
}

test "component values: a number of no case is a trap" {
    try expect("ztcl::wasm call $w state 2", "auto");
    try expect("ztcl::wasm call $w state 3", "!wasm trap: unknown case");
    try expect("ztcl::wasm call $w state 256", "!wasm trap: unknown case");
    try expect("ztcl::wasm call $w marks 257", "a i");
    try expect("ztcl::wasm call $w marks 4294967295", "a b c d e f g h i");
    try expect("ztcl::wasm call $w opt 0", "");
    try expect("ztcl::wasm call $w opt 1", "0");
    try expect("ztcl::wasm call $w opt 2", "!wasm trap: unknown case");
    try expect("ztcl::wasm call $w res 2", "!wasm trap: unknown case");
    try expect("ztcl::wasm call $w any 6", "r {name {} value 0.0}");
    try expect("ztcl::wasm call $w any 7", "!wasm trap: unknown case");
}

test "component values: the realloc function gives a wrong address, calls an import, or traps" {
    try expect("ztcl::wasm call $w mode 1; list [fail ztcl::wasm call $w len none] [fail ztcl::wasm call $w mode 0] $called", "{wasm trap: unaligned pointer} {an earlier call of the component instance ended with an error: make a new instance} 0");
    try expect("ztcl::wasm call $w mode 2; list [fail ztcl::wasm call $w len none] [fail ztcl::wasm call $w mode 0] $called", "{wasm trap: out of bounds memory access} {an earlier call of the component instance ended with an error: make a new instance} 0");
    try expect("ztcl::wasm call $w mode 3; list [fail ztcl::wasm call $w len none] [fail ztcl::wasm call $w mode 0] $called", "{wasm trap: cannot leave component instance} {an earlier call of the component instance ended with an error: make a new instance} 0");
    try expect("ztcl::wasm call $w mode 4; list [fail ztcl::wasm call $w len none] [fail ztcl::wasm call $w mode 0] $called", "{wasm trap: unreachable} {an earlier call of the component instance ended with an error: make a new instance} 0");
    try expect("ztcl::wasm call $w mode 5; ztcl::wasm call $w len {{s abc} none}", "2");
}

test "component values: the limit counts each byte, and the same bytes again" {
    try expect("llength [ztcl::wasm call $w share 17]", "17");
    try expect("ztcl::wasm call $w share 18", "!the values of the call have more bytes than its limit (-most)");
    try expect("llength [ztcl::wasm call $w share -most 2000000 18]", "18");
    try expect("set w [new -most 10]; ztcl::wasm call $w size 0123456789", "10");
    try expect("set w [new -most 10]; ztcl::wasm call $w size 0123456789a", "!the values of the call have more bytes than its limit (-most)");
    try expect("set w [new -most 10]; ztcl::wasm call $w size -most 11 0123456789a", "11");
    try expect("set w [new -most 10]; ztcl::wasm call $w bytes 0 11", "!the values of the call have more bytes than its limit (-most)");
    try expect("ztcl::wasm call $w size -most -1 a", "!the value of -most must be from 0 to 2147483647");
}

test "component values: a text that is not UTF-8 is a trap" {
    // The text begins at its own length, and the byte of 200 is C8.
    try expect("ztcl::wasm call $w text 8 200", "!wasm trap: invalid UTF-8");
}

test "component values: a wrong result of a Tcl command ends the call" {
    try expect("proc same x {return {u -1}}; list [fail ztcl::wasm call $w give none] [fail ztcl::wasm call $w size a]", "{expected u32 but got \"-1\"} {an earlier call of the component instance ended with an error: make a new instance}");
    try expect("proc same x {error no}; ztcl::wasm call $w give none", "!no");
    try expect("proc same x {ztcl::wasm call $::w size a}; ztcl::wasm call $w give none", "!a call of the component instance runs");
}

test "component values: a damaged component does not crash the host" {
    try expect(
        \\set bytes [binary decode hex $hex]
        \\for {set i 8} {$i < [string length $bytes]} {incr i 5} {
        \\    binary scan [string index $bytes $i] cu b
        \\    foreach d {1 128} {
        \\        set x [string replace $bytes $i $i [binary format c [expr {$b ^ $d}]]]
        \\        if {[catch {ztcl::wasm component $x} c]} continue
        \\        if {![catch {new} w]} {
        \\            foreach call {{give {s abc}} {share 3} {any 6}} {catch {ztcl::wasm call $w {*}$call -limit 100000}}
        \\            catch {ztcl::wasm call $w both $all}
        \\            ztcl::wasm delete $w
        \\        }
        \\        ztcl::wasm delete $c
        \\    }
        \\}
        \\set i done
    , "done");
}

test "component values: a call at the memory limit is an error" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval(setup ++ "set c [ztcl::wasm component [binary decode hex " ++ vals ++ "]]\nset text [string repeat x 50000]\nset r 0\n");
    var fails: usize = 0;
    var n: usize = 0;
    while (n < 40) : (n += 1) {
        _ = try it.eval("set w [new]; ztcl::wasm call $w size a; unset -nocomplain got r");
        it.mem_limit = it.memUsed() + n * 10_000;
        const ok = if (it.eval("set r [ztcl::wasm call $w give [list s $text]]; set r 1")) |_| true else |_| false;
        it.mem_limit = std.math.maxInt(usize);
        if (!ok) fails += 1;
        _ = try it.eval("ztcl::wasm delete $w");
        if (n == 39) try std.testing.expect(ok);
    }
    try std.testing.expect(fails > 0);
}
