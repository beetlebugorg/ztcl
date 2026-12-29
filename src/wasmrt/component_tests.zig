//! The tests of components: the decoder, the links, and calls with
//! numbers. The components are hex text that `wasm-tools parse` made from
//! the text format, which is in the comment above each one. `wasm-tools
//! validate` gives an error for each component of `invalid` too.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("../ztcl.zig");
const mod = @import("module.zig");
const component = @import("component.zig");

// (component
//   (import "twice" (func $twice (param "x" s32) (result s32)))
//   (import "demo:host/clock@1.0.0" (instance $k (export "now" (func (result u64)))))
//   (core func $t (canon lower (func $twice)))
//   (core func $n (canon lower (func $k "now")))
//   (core module $m
//     (import "h" "twice" (func $twice (param i32) (result i32)))
//     (import "h" "now" (func $now (result i64)))
//     (global $c (mut i32) (i32.const 0))
//     (func (export "add") (param i32 i32) (result i32) (i32.add (local.get 0) (local.get 1)))
//     (func (export "id32") (param i32) (result i32) (local.get 0))
//     (func (export "id64") (param i64) (result i64) (local.get 0))
//     (func (export "idf") (param f32) (result f32) (local.get 0))
//     (func (export "idd") (param f64) (result f64) (local.get 0))
//     (func (export "four") (param i32) (result i32) (call $twice (call $twice (local.get 0))))
//     (func (export "now") (result i64) (call $now))
//     (func (export "spin") (loop (br 0)))
//     (func (export "trap") (global.set $c (i32.const 1)) (unreachable))
//     (func (export "count") (result i32)
//       (global.set $c (i32.add (global.get $c) (i32.const 1))) (global.get $c))
//     (func (export "after") (param i32) (drop (call $twice (local.get 0)))))
//   (core instance $i (instantiate $m (with "h" (instance (export "twice" (func $t)) (export "now" (func $n))))))
//   (func (export "add") (param "a" s32) (param "b" s32) (result s32) (canon lift (core func $i "add")))
//   (func (export "s8") (param "x" s8) (result s8) (canon lift (core func $i "id32")))
//   (func (export "u8") (param "x" u8) (result u8) (canon lift (core func $i "id32")))
//   (func (export "s16") (param "x" s16) (result s16) (canon lift (core func $i "id32")))
//   (func (export "u16") (param "x" u16) (result u16) (canon lift (core func $i "id32")))
//   (func (export "u32") (param "x" u32) (result u32) (canon lift (core func $i "id32")))
//   (func (export "s64") (param "x" s64) (result s64) (canon lift (core func $i "id64")))
//   (func (export "u64") (param "x" u64) (result u64) (canon lift (core func $i "id64")))
//   (func (export "f32") (param "x" f32) (result f32) (canon lift (core func $i "idf")))
//   (func (export "f64") (param "x" f64) (result f64) (canon lift (core func $i "idd")))
//   (func (export "is") (param "x" bool) (result bool) (canon lift (core func $i "id32")))
//   (func (export "ch") (param "x" char) (result char) (canon lift (core func $i "id32")))
//   (func (export "to-char") (param "x" u32) (result char) (canon lift (core func $i "id32")))
//   (func (export "low") (param "x" s32) (result u8) (canon lift (core func $i "id32")))
//   (func (export "four") (param "x" s32) (result s32) (canon lift (core func $i "four")))
//   (func (export "now") (result u64) (canon lift (core func $i "now")))
//   (func (export "spin") (canon lift (core func $i "spin")))
//   (func (export "trap") (canon lift (core func $i "trap")))
//   (func (export "count") (result s32) (canon lift (core func $i "count")))
//   (func (export "after") (result s32) (canon lift (core func $i "count") (post-return (core func $i "after")))))
const nums = "0061736d0d000100070801400101787a007a0a0a01000574776963650100071001420201400000770400036e6f7701000a1a01001564656d6f3a686f73742f636c6f636b40312e302e30050108050101000000060801010000036e6f7708050101000100019e020061736d01000000012a0960017f017f6000017e60027f7f017f60017e017e60017d017d60017c017c6000006000017f60017f00021302016805747769636500000168036e6f770001030c0b02000304050001060607080606017f0141000b074c0b036164640002046964333200030469643634000403696466000503696464000604666f75720007036e6f770008047370696e00090474726170000a05636f756e74000b056166746572000c0a4f0b0700200020016a0b040020000b040020000b040020000b040020000b08002000100010000b040010010b070003400c000b0b070041012400000b0b00230041016a240023000b0700200010001a0b001e046e616d650002016d010d020005747769636501036e6f7707040100016302180201020574776963650000036e6f77000100000101681200070b01400201617a01627a007a06090100000101036164640806010000020002070801400101787e007e060a010000010104696433320806010000030003070801400101787d007d060a010000010104696433320806010000040004070801400101787c007c060a010000010104696433320806010000050005070801400101787b007b060a01000001010469643332080601000006000607080140010178790079060a01000001010469643332080601000007000707080140010178780078060a01000001010469643634080601000008000807080140010178770077060a01000001010469643634080601000009000907080140010178760076060901000001010369646608060100000a000a07080140010178750075060901000001010369646408060100000b000b070801400101787f007f060a0100000101046964333208060100000c000c07080140010178740074060a0100000101046964333208060100000d000d07080140010178790074060a0100000101046964333208060100000e000e070801400101787a007d060a0100000101046964333208060100000f000f070801400101787a007a060a010000010104666f757208060100001000100705014000007706090100000101036e6f77080601000011001107050140000100060a0100000101047370696e080601000012001207050140000100060a0100000101047472617008060100001300130705014000007a060b010000010105636f756e7408060100001400140705014000007a0615020000010105636f756e7400000101056166746572080801000015010516150ba8011400036164640102000002733801030000027538010400000373313601050000037531360106000003753332010700000373363401080000037536340109000003663332010a000003663634010b0000026973010c0000026368010d000007746f2d63686172010e0000036c6f77010f000004666f757201100000036e6f7701110000047370696e0112000004747261700113000005636f756e7401140000056166746572011500003c0e636f6d706f6e656e742d6e616d65010900000200017401016e010600110100016d010600120101016901090101000574776963650105050100016b";

// (component
//   (import "hi" (func $hi (param "x" s32)))
//   (core func $h (canon lower (func $hi)))
//   (core module $m (import "" "hi" (func $hi (param i32)))
//     (func $s (call $hi (i32.const 7))) (start $s))
//   (core instance (instantiate $m (with "" (instance (export "hi" (func $h)))))))
const start = "0061736d0d000100070801400101787a01000a07010002686901000805010100000001410061736d0100000001080260017f00600000020701000268690000030201010801010a08010600410710000b0013046e616d650002016d01080200026869010173020e020101026869000000000100120000270e636f6d706f6e656e742d6e616d650106000001000168010600110100016d0106010100026869";

// (component
//   (type $q (record (field "name" string) (field "at" (tuple f64 f64))))
//   (import "p" (type $p (eq $q)))
//   (import "send" (func (param "to" (list u8)) (param "mode" (enum "fast" "safe")) (result (result (option $p) (error string)))))
//   (import "set" (func (param "f" (flags "a" "b-c")) (param "v" (variant (case "none") (case "some" u32))))))
const types = "0061736d0d0001000711026f0275757202046e616d6573026174000a0701000170030001072405707d6d02046661737404736166656b026a01050173400202746f03046d6f64650400060a0901000473656e6401070724036e02016103622d637102046e6f6e65000004736f6d65017900400201660801760901000a08010003736574010a00190e636f6d706f6e656e742d6e616d6501080302010171020170";

const Case = struct { hex: []const u8, want: []const u8 };

/// Components that ztcl does not read. The first two have a lowered import
/// in the place of a function of the component.
const unsupported = [_]Case{
    // (component (import "f" (func $f)) (core func $g (canon lower (func $f))) (func (export "x") (canon lift (core func $g))))
    .{ .hex = "0061736d0d000100070501400001000a06010001660100080501010000000705014000010008060100000000010b0701000178010100001e0e636f6d706f6e656e742d6e616d65010600000100016701050101000166", .want = "an import in the place of a function of the component" },
    // (component (import "f" (func $f)) (core func $g (canon lower (func $f))) (core module $m (func (export "a"))) (core instance $i (instantiate $m)) (func (export "x") (canon lift (core func $i "a") (post-return (core func $g)))))
    .{ .hex = "0061736d0d000100070501400001000a0601000166010008050101000000012a0061736d0100000001040160000003020100070501016100000a040102000b0009046e616d650002016d02040100000007050140000100060701000001000161080801000001010500010b0701000178010100002e0e636f6d706f6e656e742d6e616d650106000001000167010600110100016d010600120100016901050101000166", .want = "an import in the place of a function of the component" },
    // (component (import "f" (type (sub resource))))
    .{ .hex = "0061736d0d0001000a06010001660301", .want = "a resource" },
    // (component (component))
    .{ .hex = "0061736d0d00010004080061736d0d000100", .want = "a component inside a component" },
    // (component (type (func async)))
    .{ .hex = "0061736d0d00010007050143000100", .want = "an async function" },
    // (component (core type (func)))
    .{ .hex = "0061736d0d000100030401600000", .want = "a core type" },
    // (component (instance $i) (export "a:b/c" (instance $i)))
    .{ .hex = "0061736d0d00010005030101000b0b010005613a622f6305000000160e636f6d706f6e656e742d6e616d6501050501000169", .want = "an instance of a component" },
    // (component (core module $m (memory (export "m") i64 1) (func (export "a"))) (core instance $i (instantiate $m)) (func (export "x") (canon lift (core func $i "a") (memory (core memory $i "m")))))
    .{ .hex = "0061736d0d00010001330061736d01000000010401600000030201000503010401070902016d0200016100000a040102000b0009046e616d650002016d02040100000007050140000100060d0200000100016100020100016d080801000000010300000b0701000178010000001f0e636f6d706f6e656e742d6e616d65010600110100016d0106001201000169", .want = "a shared memory or a memory of 64 bits" },
    // (component (core module $m (memory (export "m") 1) (func (export "a"))) (core instance $i (instantiate $m)) (func (export "x") (canon lift (core func $i "a") (memory (core memory $i "m")) string-encoding=utf16)))
    .{ .hex = "0061736d0d00010001330061736d01000000010401600000030201000503010001070902016d0200016100000a040102000b0009046e616d650002016d02040100000007050140000100060d0200000100016100020100016d08090100000002030001000b0701000178010000001f0e636f6d706f6e656e742d6e616d65010600110100016d0106001201000169", .want = "a text encoding other than UTF-8" },
};

const invalid = [_]Case{
    // (component (core module $m (func (export "a") (param i64))) (core instance $i (instantiate $m)) (func (export "x") (param "a" s32) (canon lift (core func $i "a"))))
    .{ .hex = "0061736d0d000100012b0061736d0100000001050160017e0003020100070501016100000a040102000b0009046e616d650002016d020401000000070801400101617a010006070100000100016108060100000000000b0701000178010000001f0e636f6d706f6e656e742d6e616d65010600110100016d0106001201000169", .want = "the core function has another type than its lifted type" },
    // (component (core module $m (memory (export "m") 1) (func (export "a") (param i32 i32))) (core instance $i (instantiate $m)) (func (export "x") (param "a" string) (canon lift (core func $i "a") (memory (core memory $i "m")))))
    .{ .hex = "0061736d0d00010001350061736d0100000001060160027f7f00030201000503010001070902016d0200016100000a040102000b0009046e616d650002016d02040100000007080140010161730100060d0200000100016100020100016d080801000000010300000b0701000178010000001f0e636f6d706f6e656e742d6e616d65010600110100016d0106001201000169", .want = "the option realloc is missing" },
    // (component (import "f" (func $f (param "a" string))) (core func (canon lower (func $f))))
    .{ .hex = "0061736d0d000100070801400101617301000a060100016601000805010100000000160e636f6d706f6e656e742d6e616d6501050101000166", .want = "the option memory is missing" },
    // (component (core module $a (func (export "f") (param i64))) (core module $b (import "a" "f" (func (param i32)))) (core instance $x (instantiate $a)) (core instance (instantiate $b (with "a" (instance $x)))))
    .{ .hex = "0061736d0d000100012b0061736d0100000001050160017e0003020100070501016600000a040102000b0009046e616d650002016101230061736d0100000001050160017f000207010161016600000009046e616d6500020162020b020000000001010161120000220e636f6d706f6e656e742d6e616d6501090011020001610101620106001201000178", .want = "an import of a core module has another type" },
    // (component (core module $b (import "a" "f" (func (param i32)))) (core instance (instantiate $b)))
    .{ .hex = "0061736d0d00010001230061736d0100000001050160017f000207010161016600000009046e616d650002016202040100000000170e636f6d706f6e656e742d6e616d650106001101000162", .want = "a core module misses an import" },
    // (component (import "a-b" (func)) (import "A-b" (func)))
    .{ .hex = "0061736d0d000100070501400001000a08010003612d620100070501400001000a08010003412d620101", .want = "a name is there two times" },
    // (component (import "a_b" (func)))
    .{ .hex = "0061736d0d000100070501400001000a08010003615f620100", .want = "malformed name" },
    // (component (type (record)))
    .{ .hex = "0061736d0d0001000703017200", .want = "a record with no fields" },
    // (component (type (flags)))
    .{ .hex = "0061736d0d0001000703016e00", .want = "a type with no names" },
    // (component (type (enum)))
    .{ .hex = "0061736d0d0001000703016d00", .want = "a type with no names" },
    // (component (type (variant)))
    .{ .hex = "0061736d0d0001000703017100", .want = "a variant with no cases" },
    // (component (type (tuple)))
    .{ .hex = "0061736d0d0001000703016f00", .want = "a tuple with no values" },
};

const setup = "package require ztcl::wasm\n" ++
    "proc twice {x} { expr {2 * $x} }\n" ++
    "set c [ztcl::wasm component [binary decode hex " ++ nums ++ "]]\n" ++
    "set imports {twice twice demo:host/clock@1.0.0 {now {expr 18446744073709551615}}}\n" ++
    "set w [ztcl::wasm instantiate $c -imports $imports]\n";

/// Runs `script` and compares its result. An error is "!MESSAGE".
fn expect(script: []const u8, want: []const u8) !void {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = 10_000_000;
    it.mem_limit = 64 << 20;
    const text = try std.mem.concat(std.testing.allocator, u8, &.{ setup, script });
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

fn bytesOf(a: std.mem.Allocator, hex: []const u8) ![]u8 {
    const out = try a.alloc(u8, hex.len / 2);
    return std.fmt.hexToBytes(out, hex);
}

test "component: numbers go in and out" {
    try expect("ztcl::wasm call $w add 40 2", "42");
    try expect("ztcl::wasm call $w add -1 -1", "-2");
    try expect("list [ztcl::wasm call $w s8 -128] [ztcl::wasm call $w u8 255]", "-128 255");
    try expect("list [ztcl::wasm call $w s16 -32768] [ztcl::wasm call $w u16 65535]", "-32768 65535");
    try expect("ztcl::wasm call $w u32 4294967295", "4294967295");
    try expect("ztcl::wasm call $w s64 -9223372036854775808", "-9223372036854775808");
    try expect("ztcl::wasm call $w u64 18446744073709551615", "18446744073709551615");
    try expect("list [ztcl::wasm call $w f32 0.5] [ztcl::wasm call $w f64 0.1]", "0.5 0.1");
    try expect("list [ztcl::wasm call $w is yes] [ztcl::wasm call $w is 0]", "1 0");
    try expect("ztcl::wasm call $w ch \u{20ac}", "\u{20ac}");
    try expect("string equal [ztcl::wasm call $w ch \\x00] \\x00", "1");
}

test "component: an argument of another type is an error before the code runs" {
    try expect("ztcl::wasm call $w u8 256", "!expected u8 but got \"256\"");
    try expect("ztcl::wasm call $w u8 -1", "!expected u8 but got \"-1\"");
    try expect("ztcl::wasm call $w s8 128", "!expected s8 but got \"128\"");
    try expect("ztcl::wasm call $w u32 4294967296", "!expected u32 but got \"4294967296\"");
    try expect("ztcl::wasm call $w u64 18446744073709551616", "!expected u64 but got \"18446744073709551616\"");
    try expect("ztcl::wasm call $w f64 x", "!expected f64 but got \"x\"");
    try expect("ztcl::wasm call $w is 2x", "!expected bool but got \"2x\"");
    try expect("ztcl::wasm call $w ch ab", "!expected char but got \"ab\"");
    try expect("ztcl::wasm call $w ch {}", "!expected char but got \"\"");
    try expect("ztcl::wasm call $w add 1", "!the function \"add\" has 2 parameters and got 1 arguments");
    try expect("ztcl::wasm call $w gone", "!the component has no function \"gone\"");
    try expect("catch {ztcl::wasm call $w u8 256}; ztcl::wasm call $w add 1 2", "3");
}

test "component: a value from the code is cut or checked" {
    try expect("ztcl::wasm call $w low 511", "255");
    try expect("ztcl::wasm call $w to-char 1114112", "!wasm trap: invalid character");
    try expect("ztcl::wasm call $w to-char 55296", "!wasm trap: invalid character");
}

test "component: imports are Tcl commands" {
    try expect("ztcl::wasm call $w four 5", "20");
    try expect("ztcl::wasm call $w now", "18446744073709551615");
    try expect("proc twice {x} { error no }; ztcl::wasm call $w four 5", "!no");
    try expect("proc twice {x} { return word }; ztcl::wasm call $w four 5", "!expected s32 but got \"word\"");
    try expect("ztcl::wasm instantiate $c", "!missing imports \"twice\", \"demo:host/clock@1.0.0 now\"");
    try expect("ztcl::wasm instantiate $c -imports {twice twice}", "!missing import \"demo:host/clock@1.0.0 now\"");
    try expect("ztcl::wasm instantiate $c -imports {twice {} demo:host/clock@1.0.0 {now x}}", "!the command for the import \"twice\" is empty");
    try expect("ztcl::wasm instantiate $c -wasi {}", "!bad option \"-wasi\" for a component: must be -imports, -limit, or -most");
}

test "component: a start function calls an import, and an error ends the instance" {
    const s = "set d [ztcl::wasm component [binary decode hex " ++ start ++ "]]\n";
    try expect(s ++ "ztcl::wasm instantiate $d -imports {hi {lappend got}}; set got", "7");
    try expect(s ++ "ztcl::wasm instantiate $d -imports {hi error}", "!7");
    // The command makes more instances while the first one is not ready.
    try expect(s ++
        \\proc hi {x} { global d i; if {[incr i] < 9} { ztcl::wasm instantiate $d -imports {hi hi} } }
        \\list [ztcl::wasm instantiate $d -imports {hi hi}] $i
    , "wasmcinst9 9");
}

test "component: an error in a call ends the use of the instance" {
    const broken = "!an earlier call of the component instance ended with an error: make a new instance";
    try expect("ztcl::wasm call $w trap", "!wasm trap: unreachable");
    try expect("catch {ztcl::wasm call $w trap}; ztcl::wasm call $w add 1 2", broken);
}

test "component: limits" {
    try expect("ztcl::wasm call $w spin -limit 5000 --", "!wasm trap: compute limit reached");
    try expect("ztcl::wasm call $w add -limit 5000 1 2", "3");
    try expect("catch {ztcl::wasm call $w spin -limit 5000}; ztcl::wasm call $w add 1 2", "!an earlier call of the component instance ended with an error: make a new instance");
    try expect("ztcl::wasm call $w spin", "!compute limit reached");
}

test "component: no import after the return, and no call inside a call" {
    try expect("ztcl::wasm call $w after", "!wasm trap: cannot leave component instance");
    try expect("proc twice {x} { ztcl::wasm call $::w add 1 2 }; ztcl::wasm call $w four 5", "!a call of the component instance runs");
    try expect("proc twice {x} { ztcl::wasm delete $::w }; ztcl::wasm call $w four 5", "!a call of the component instance runs");
    try expect("proc twice {x} { catch {ztcl::wasm delete $::c}; return 1 }; ztcl::wasm call $w four 5", "1");
}

test "component: two instances share nothing" {
    try expect(
        \\set v [ztcl::wasm instantiate $c -imports $imports]
        \\ztcl::wasm call $w count
        \\list [ztcl::wasm call $w count] [ztcl::wasm call $v count]
    , "2 1");
}

test "component: handles" {
    try expect("list $c $w", "wasmcomp0 wasmcinst0");
    try expect("ztcl::wasm delete $c; ztcl::wasm call $w add 1 2", "3");
    try expect("ztcl::wasm delete $c; ztcl::wasm info $c", "!can not find wasm component \"wasmcomp0\"");
    try expect("ztcl::wasm delete $w; ztcl::wasm call $w add 1 2", "!can not find wasm component instance \"wasmcinst0\"");
    try expect("ztcl::wasm delete $w $c; ztcl::wasm delete $w", "!can not find wasm component instance \"wasmcinst0\"");
    try expect("ztcl::wasm info $c", "modules 1 instances 1 imports 2 exports 20");
}

test "component: the types of the functions" {
    try expect("ztcl::wasm imports $c", "{} twice func {{x s32} s32} demo:host/clock@1.0.0 now func {{} u64}");
    try expect("lrange [ztcl::wasm exports $w] 0 2", "add func {{a s32 b s32} s32}");
    try expect("ztcl::wasm imports [ztcl::wasm component [binary decode hex " ++ types ++ "]]", "{} send func {{to {list u8} mode {enum {fast safe}}} {result {option {record {name string at {tuple {f64 f64}}}}} string}} " ++
        "{} set func {{f {flags {a b-c}} v {variant {none {} some u32}}} {}}");
}

test "component: the names of the types stay after delete" {
    try expect("set d [ztcl::wasm component [binary decode hex " ++ types ++ "]]\n" ++
        \\set x [ztcl::wasm imports $d]
        \\set y [list [lindex $x 1] [lindex $x 3 0 2] [lindex $x 3 0 3 1] [lindex $x 7 0 1 1] [lindex $x 7 0 3 1]]
        \\ztcl::wasm delete $d
        \\set y
    , "send mode {fast safe} {a b-c} {none {} some u32}");
}

test "component: what ztcl does not read is an error with its name" {
    for (unsupported) |x| try expectDecode(x, error.Unsupported);
}

test "component: an invalid component is an error" {
    for (invalid) |x| try expectDecode(x, error.Invalid);
    try expect("ztcl::wasm component {}", "!malformed component: the bytes do not begin as a component at byte 0");
    try expect("ztcl::wasm component", "!wrong # args: should be \"ztcl::wasm component bytes ?-wit text? ?-world name?\"");
}

fn expectDecode(x: Case, want: anyerror) !void {
    const a = std.testing.allocator;
    const bytes = try bytesOf(a, x.hex);
    defer a.free(bytes);
    var diag: mod.Diag = .{};
    if (component.decode(a, bytes, &diag)) |c| {
        c.deinit();
        std.debug.print("no error, want: {s}\n", .{x.want});
        return error.TestUnexpectedResult;
    } else |e| {
        try std.testing.expectEqualStrings(x.want, diag.msg);
        try std.testing.expectEqual(want, e);
    }
}

test "component: a component that imports WASI is an error with the names" {
    // (component (import "wasi:io/poll@0.2.9" (instance (export "pollable" (type (sub resource))))))
    try expect("ztcl::wasm component [binary decode hex 0061736d0d0001000710014201040008706f6c6c61626c6503010a17010012776173693a696f2f706f6c6c40302e322e390500]", "!the component imports WASI, which ztcl does not give to a component: wasi:io/poll@0.2.9. " ++
        "In Rust, build the plugin for the target wasm32-unknown-unknown");
}

fn decodeOnce(a: std.mem.Allocator, bytes: []const u8) !void {
    var diag: mod.Diag = .{};
    const c = component.decode(a, bytes, &diag) catch |e| return if (e == error.OutOfMemory) e else {};
    c.deinit();
}

test "component: damaged bytes" {
    const a = std.testing.allocator;
    for ([_][]const u8{ nums, types, start }) |hex| {
        const bytes = try bytesOf(a, hex);
        defer a.free(bytes);
        for (0..bytes.len) |n| try decodeOnce(a, bytes[0..n]);
        for (bytes) |*b| {
            const old = b.*;
            defer b.* = old;
            for ([_]u8{ 0, 1, 2, 4, 0x40, 0x7f, 0x80, 0xff, old +% 1, old -% 1 }) |x| {
                b.* = x;
                try decodeOnce(a, bytes);
            }
        }
    }
}

test "component: no memory" {
    const a = std.testing.allocator;
    const bytes = try bytesOf(a, types);
    defer a.free(bytes);
    // A resize in place depends on the addresses that the system gives. With
    // no resize, each run makes the same number of allocations.
    var fixed: std.testing.FailingAllocator = .init(a, .{ .resize_fail_index = 0 });
    try std.testing.checkAllAllocationFailures(fixed.allocator(), decodeOnce, .{bytes});
}
