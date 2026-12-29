//! The tests of `ztcl::wasm`: calls, traps, limits, host functions,
//! memory, and the capabilities of WASI. The modules are hex text of
//! modules that `wasm-tools parse` made from the text format; the text
//! is in the comment above each one.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("../ztcl.zig");
const exec = @import("exec.zig");

// (module
//   (import "env" "cb" (func $cb (param i32) (result i32)))
//   (memory (export "memory") 1 100)
//   (global $g (export "g") (mut i64) (i64.const 5))
//   (data (i32.const 16) "hi there\00")
//   (func (export "div") (param i32 i32) (result i32) local.get 0 local.get 1 i32.div_s)
//   (func (export "spin") (loop br 0))
//   (func $rec (export "rec") (param i32) (result i32) local.get 0 call $rec)
//   (func (export "grow") (param i32) (result i32) local.get 0 memory.grow)
//   (func (export "twice") (param i32) (result i32) local.get 0 call $cb i32.const 2 i32.mul)
//   (func (export "pair") (param f64) (result f64 i64) local.get 0 f64.sqrt global.get $g)
//   (func (export "sum") (param i32 i32) (result i32) ...))
const test_mod = "0061736d0100000001150460017f017f60027f7f017f60000060017c027c7e020a0103656e760263620000030807010200000003010504010101640606017e0142050b073d09066d656d6f7279020001670300036469760001047370696e00020372656300030467726f7700040574776963650005047061697200060373756d00070a5d070700200020016d0b070003400c000b0b0600200010030b0600200040000b09002000100041026c0b070020009f23000b2b01017f024003402001450d01200220002d00006a2102200041016a2100200141016b21010c000b0b20020b0b0f010041100b09686920746865726500001f046e616d65010a020002636203037265630206010701020173070401000167";

// (module
//   (import "wasi_snapshot_preview1" "clock_time_get" (func (param i32 i64 i32) (result i32)))
//   (import "wasi_snapshot_preview1" "proc_exit" (func (param i32)))
//   (memory (export "memory") 1)
//   (func (export "now") (result i32) ...)  ;; clock_time_get into address 0
//   (func (export "_start") i32.const 3 call $exit))
const wasi_mod = "0061736d0100000001130460037f7e7f017f60017f006000017f600000024c0216776173695f736e617073686f745f70726576696577310e636c6f636b5f74696d655f676574000016776173695f736e617073686f745f70726576696577310970726f635f65786974000103030202030503010001071903066d656d6f72790200036e6f770002065f737461727400030a13020a0041004200410010000b0600410310010b0012046e616d65010b0200026374010465786974";

const setup = "package require ztcl::wasm\n" ++
    "proc cb {x} { return [expr {$x + 1}] }\n" ++
    "set m [ztcl::wasm new [binary decode hex " ++ test_mod ++ "]]\n" ++
    "set w [ztcl::wasm instantiate $m -imports {env {cb cb}}]\n";

fn run(script: []const u8, caps: u64, mem_limit: usize) ![]const u8 {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = 10_000_000;
    try it.deny(@backingInt(tcl.interp.Capability.clock));
    it.capabilities |= caps;
    it.mem_limit = mem_limit;
    const text = try std.mem.concat(std.testing.allocator, u8, &.{ setup, script });
    defer std.testing.allocator.free(text);
    const out = if (it.eval(text)) |v| try it.str(v) else |e| blk: {
        if (e != error.TclError) return e;
        break :blk try std.fmt.allocPrint(it.alloc(), "!{s}", .{try it.str(it.result)});
    };
    return std.testing.allocator.dupe(u8, out);
}

fn expect(script: []const u8, want: []const u8) !void {
    return expectCaps(script, want, 0);
}

fn expectCaps(script: []const u8, want: []const u8, caps: u64) !void {
    const got = try run(script, caps, 64 << 20);
    defer std.testing.allocator.free(got);
    std.testing.expectEqualStrings(want, got) catch |e| {
        std.debug.print("script: {s}\n", .{script});
        return e;
    };
}

test "ztcl::wasm: calls and results" {
    try expect("ztcl::wasm call $w div 7 2", "3");
    try expect("ztcl::wasm call $w div -7 2", "-3");
    try expect("ztcl::wasm call $w twice 20", "42");
    try expect("ztcl::wasm call $w pair 16", "4.0 5");
    try expect("ztcl::wasm call $w div -raw 4294967295 1", "4294967295");
    try expect("ztcl::wasm global $w g 9; ztcl::wasm call $w pair 1", "1.0 9");
    try expect("lindex [ztcl::wasm exports $m] 0", "memory");
    try expect("ztcl::wasm imports $m", "env cb func {i32 i32}");
    try expect("ztcl::wasm call $w div 1", "!the function \"div\" has 2 parameters and got 1 arguments");
}

test "ztcl::wasm: traps and limits" {
    try expect("catch {ztcl::wasm call $w div 1 0} msg o; list $msg [dict get $o -errorcode]", "{wasm trap: integer divide by zero} {ZTCL WASM TRAP {integer divide by zero}}");
    try expect("ztcl::wasm call $w div -2147483648 -1", "!wasm trap: integer overflow");
    try expect("ztcl::wasm call $w rec 1", "!wasm trap: call stack exhausted");
    try expect("catch {ztcl::wasm call $w spin -limit 1000} msg; set msg", "wasm trap: compute limit reached");
    // The global compute limit stops the loop as it stops a Tcl loop.
    try expect("ztcl::wasm call $w spin", "!compute limit reached");
}

// `mix`: a loop with 8 integers and 10 floats that all live over each turn,
// so the JIT has them in registers where the loop counts its units. Made
// with `zig build-exe mix.zig -target wasm32-freestanding -O ReleaseSmall
// -fno-entry --export=mix -fstrip` from:
//
// export fn mix(n: i32) i64 {
//     var a: i64 = 1;
//     var b: i64 = 2;
//     var c: i64 = 3;
//     var d: i64 = 5;
//     var e: i64 = 7;
//     var f: i64 = 11;
//     var g: i64 = 13;
//     var h: i64 = 17;
//     var p: f64 = 1.5;
//     var q: f64 = 2.5;
//     var r: f64 = 3.5;
//     var s: f64 = 4.5;
//     var t: f64 = 5.5;
//     var u: f64 = 6.5;
//     var v: f64 = 7.5;
//     var w: f64 = 8.5;
//     var x: f64 = 9.5;
//     var y: f64 = 10.5;
//     var i: i32 = 0;
//     while (i < n) : (i += 1) {
//         a = a *% 3 +% b;
//         b = b ^ (c +% i);
//         c = c +% d *% 5;
//         d = d ^ (e << 1);
//         e = e +% f;
//         f = f *% 7 +% g;
//         g = g ^ h;
//         h = h +% a;
//         p = p * 1.0000001 + q * 0.000001;
//         q = q + r * 0.5;
//         r = r * 0.999 + s;
//         s = s - t * 0.25;
//         t = t + u * 0.125;
//         u = u * 1.001 - v;
//         v = v + w * 0.0625;
//         w = w - x * 0.03125;
//         x = x + y * 0.015625;
//         y = y * 0.9999 + p * 0.0001;
//     }
//     const fl: i64 = @bitCast(p + q + r + s + t + u + v + w + x + y);
//     return a ^ b ^ c ^ d ^ e ^ f ^ g ^ h ^ fl;
// }
const mix_mod = "" ++
    "0061736d0100000001060160017f017e030201000405017001010105030100100609017f01418080c0000b071002066d656d6f72790200036d697800" ++
    "000ab30401b00407057e0a7c057e017c027e077c037e20004100200041004a1bad210142022102420b2103420d21044211210544000000000000f83f" ++
    "21064400000000000004402107440000000000000c4021084400000000000012402109440000000000001640210a440000000000001a40210b440000" ++
    "000000001e40210c440000000000002140210d440000000000002340210e440000000000002540210f42002110420721114205211242032113420121" ++
    "140240034020012010510d012007448dedb5a0f7c6b03ea2211520042005852116201120037c2117200f44000000000000903fa22118200e44000000" ++
    "000000a0bfa22119200d44000000000000b03fa2211a200b446abc74931804f03fa2200ca1211b200b44000000000000c03fa2211c200a4400000000" ++
    "0000d0bfa2211d20092008442b8716d9cef7ef3fa2a0211e2007200844000000000000e03fa2a02107200342077e20047c21032011420186211f2012" ++
    "42057e2120201020137c2121201442037e20027c221420057c2105201042017c2110200f441ea7e8482effef3fa220152006449bf2d71a0000f03fa2" ++
    "a02206442d431cebe2361a3fa2a0210f200e2018a0210e200d2019a0210d200c201aa0210c201b210b200a201ca0210a2009201da02109201e210820" ++
    "162104201721112012201f852112201320207c2113200220218521020c000b0b2005200f200e200d200c200b200a2009200820072006a0a0a0a0a0a0" ++
    "a0a0a0bd852004852003852011852012852013852002852014850b";

// `deep` and `deepf`: one long expression in a loop, 400 and 500
// instructions with no store to a local. Its sum stays on the operand stack,
// so the JIT has it in a scratch register at each place in the middle of the
// code where long code counts a unit. Written by hand:
//
// (module
//   (func (export "deep") (param i32) (result i64) (local $acc i64) (local $i i64)
//     (local.set $acc (i64.const 1))
//     (block (loop
//       (br_if 1 (i64.ge_u (local.get $i) (i64.extend_i32_u (local.get 0))))
//       local.get $acc
//       ;; 100 times, j from 1: add for an odd j, xor for an even one
//       local.get $i  i64.const (j % 60 + 1)  i64.mul  i64.add|i64.xor
//       i64.const 3  i64.mul  local.set $acc
//       (local.set $i (i64.add (local.get $i) (i64.const 1)))
//       (br 0)))
//     local.get $acc)
//   (func (export "deepf") (param i32) (result f64) (local $acc f64) (local $i i64)
//     ;; the same with f64: $acc starts at 1.0, and 100 times
//     ;; local.get $i  f64.convert_i64_u  f64.const (j / 64.0)  f64.mul  f64.add
//     ;; then f64.const 0.5  f64.mul  local.set $acc
//   ))
const deep_mod = "" ++
    "0061736d01000000010b0260017f017e60017f017c03030200010710020464656570000005646565706600010ab71002820502017e017e4201210102" ++
    "40034020022000ad5a0d012001200242027e7c200242037e85200242047e7c200242057e85200242067e7c200242077e85200242087e7c200242097e" ++
    "852002420a7e7c2002420b7e852002420c7e7c2002420d7e852002420e7e7c2002420f7e85200242107e7c200242117e85200242127e7c200242137e" ++
    "85200242147e7c200242157e85200242167e7c200242177e85200242187e7c200242197e852002421a7e7c2002421b7e852002421c7e7c2002421d7e" ++
    "852002421e7e7c2002421f7e85200242207e7c200242217e85200242227e7c200242237e85200242247e7c200242257e85200242267e7c200242277e" ++
    "85200242287e7c200242297e852002422a7e7c2002422b7e852002422c7e7c2002422d7e852002422e7e7c2002422f7e85200242307e7c200242317e" ++
    "85200242327e7c200242337e85200242347e7c200242357e85200242367e7c200242377e85200242387e7c200242397e852002423a7e7c2002423b7e" ++
    "852002423c7e7c200242017e85200242027e7c200242037e85200242047e7c200242057e85200242067e7c200242077e85200242087e7c200242097e" ++
    "852002420a7e7c2002420b7e852002420c7e7c2002420d7e852002420e7e7c2002420f7e85200242107e7c200242117e85200242127e7c200242137e" ++
    "85200242147e7c200242157e85200242167e7c200242177e85200242187e7c200242197e852002421a7e7c2002421b7e852002421c7e7c2002421d7e" ++
    "852002421e7e7c2002421f7e85200242207e7c200242217e85200242227e7c200242237e85200242247e7c200242257e85200242267e7c200242277e" ++
    "85200242287e7c200242297e8542037e2101200242017c21020c000b0b20010bb00b02017c017e44000000000000f03f21010240034020022000ad5a" ++
    "0d0120012002ba44000000000000903fa2a02002ba44000000000000a03fa2a02002ba44000000000000a83fa2a02002ba44000000000000b03fa2a0" ++
    "2002ba44000000000000b43fa2a02002ba44000000000000b83fa2a02002ba44000000000000bc3fa2a02002ba44000000000000c03fa2a02002ba44" ++
    "000000000000c23fa2a02002ba44000000000000c43fa2a02002ba44000000000000c63fa2a02002ba44000000000000c83fa2a02002ba4400000000" ++
    "0000ca3fa2a02002ba44000000000000cc3fa2a02002ba44000000000000ce3fa2a02002ba44000000000000d03fa2a02002ba44000000000000d13f" ++
    "a2a02002ba44000000000000d23fa2a02002ba44000000000000d33fa2a02002ba44000000000000d43fa2a02002ba44000000000000d53fa2a02002" ++
    "ba44000000000000d63fa2a02002ba44000000000000d73fa2a02002ba44000000000000d83fa2a02002ba44000000000000d93fa2a02002ba440000" ++
    "00000000da3fa2a02002ba44000000000000db3fa2a02002ba44000000000000dc3fa2a02002ba44000000000000dd3fa2a02002ba44000000000000" ++
    "de3fa2a02002ba44000000000000df3fa2a02002ba44000000000000e03fa2a02002ba44000000000080e03fa2a02002ba44000000000000e13fa2a0" ++
    "2002ba44000000000080e13fa2a02002ba44000000000000e23fa2a02002ba44000000000080e23fa2a02002ba44000000000000e33fa2a02002ba44" ++
    "000000000080e33fa2a02002ba44000000000000e43fa2a02002ba44000000000080e43fa2a02002ba44000000000000e53fa2a02002ba4400000000" ++
    "0080e53fa2a02002ba44000000000000e63fa2a02002ba44000000000080e63fa2a02002ba44000000000000e73fa2a02002ba44000000000080e73f" ++
    "a2a02002ba44000000000000e83fa2a02002ba44000000000080e83fa2a02002ba44000000000000e93fa2a02002ba44000000000080e93fa2a02002" ++
    "ba44000000000000ea3fa2a02002ba44000000000080ea3fa2a02002ba44000000000000eb3fa2a02002ba44000000000080eb3fa2a02002ba440000" ++
    "00000000ec3fa2a02002ba44000000000080ec3fa2a02002ba44000000000000ed3fa2a02002ba44000000000080ed3fa2a02002ba44000000000000" ++
    "ee3fa2a02002ba44000000000080ee3fa2a02002ba44000000000000ef3fa2a02002ba44000000000080ef3fa2a02002ba44000000000000f03fa2a0" ++
    "2002ba44000000000040f03fa2a02002ba44000000000080f03fa2a02002ba440000000000c0f03fa2a02002ba44000000000000f13fa2a02002ba44" ++
    "000000000040f13fa2a02002ba44000000000080f13fa2a02002ba440000000000c0f13fa2a02002ba44000000000000f23fa2a02002ba4400000000" ++
    "0040f23fa2a02002ba44000000000080f23fa2a02002ba440000000000c0f23fa2a02002ba44000000000000f33fa2a02002ba44000000000040f33f" ++
    "a2a02002ba44000000000080f33fa2a02002ba440000000000c0f33fa2a02002ba44000000000000f43fa2a02002ba44000000000040f43fa2a02002" ++
    "ba44000000000080f43fa2a02002ba440000000000c0f43fa2a02002ba44000000000000f53fa2a02002ba44000000000040f53fa2a02002ba440000" ++
    "00000080f53fa2a02002ba440000000000c0f53fa2a02002ba44000000000000f63fa2a02002ba44000000000040f63fa2a02002ba44000000000080" ++
    "f63fa2a02002ba440000000000c0f63fa2a02002ba44000000000000f73fa2a02002ba44000000000040f73fa2a02002ba44000000000080f73fa2a0" ++
    "2002ba440000000000c0f73fa2a02002ba44000000000000f83fa2a02002ba44000000000040f83fa2a02002ba44000000000080f83fa2a02002ba44" ++
    "0000000000c0f83fa2a02002ba44000000000000f93fa2a044000000000000e03fa22101200242017c21020c000b0b20010b";

var limit_clock_us: i64 = 0;

/// A clock for the time limits: each look is 10 ms later.
fn limitClock(_: ?*anyopaque) i64 {
    limit_clock_us += 10_000;
    return limit_clock_us;
}

/// The units that `it` and its chain can still spend.
fn unitsLeft(it: *tcl.Interp) u64 {
    return it.compute_limit + it.lim_hold;
}

test "ztcl::wasm: a limit of the interpreter stops a module at the limit, and not before (time, commands, and -limit)" {
    // In the JIT where there is one, and in the interpreter of the engine.
    try limitCases(true);
    try limitCases(false);
}

/// The result of `mix 30000` in the JIT and in the interpreter of the engine.
var mixed: [2]i64 = .{ 0, 0 };

fn limitCases(comptime jit_on: bool) !void {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    it.compute_limit = 1_000_000_000;
    exec.jit_test.asks = 0;
    limit_clock_us = 0;
    it.hosts.clock = .{ .now = limitClock };
    const Case = struct { []const u8, []const u8 };
    const in_child = "interp create c; c eval {" ++ setup ++ "}; c eval {ztcl::wasm jit " ++ (if (jit_on) "1" else "0") ++ "}; list";
    const spin = "list [catch {c eval {ztcl::wasm call $w spin}} m o] $m [dict get $o -errorcode]";
    const cases = [_]Case{
        .{ in_child, "" },
        // A time limit far away: a module that works for long ends well. It
        // stopped with "compute limit reached" after the first hundred units.
        .{ "c eval {proc job {} {global w; set n 0; for {set i 0} {$i < 20} {incr i} {incr n [ztcl::wasm call $w sum 0 60000]}; set n}}; set want [c eval job]; expr {$want != 0}", "1" },
        .{ "c limit time -seconds 100000; expr {[c eval job] == $want}", "1" },
        // Only a time limit, and a module that never ends: the time stops it.
        .{ "c limit time -seconds [expr {[clock seconds] + 2}]; " ++ spin, "1 {time limit exceeded} {TCL LIMIT TIME}" },
        .{ "c limit time -seconds {}; c eval {ztcl::wasm call $w div 6 3}", "2" },
        // Only a command limit.
        .{ "c limit commands -value [expr {[c eval {info cmdcount}] + 5000}]; " ++ spin, "1 {command count limit exceeded} {TCL LIMIT COMMANDS}" },
        .{ "c limit commands -value {}; c eval {ztcl::wasm call $w div 6 3}", "2" },
        // Both, and the time comes first.
        .{ "c limit time -seconds [expr {[clock seconds] + 2}]; list [catch {c eval {ztcl::wasm call $w spin -limit 100000000}} m o] $m [dict get $o -errorcode]", "1 {time limit exceeded} {TCL LIMIT TIME}" },
        // Both, and -limit comes first: the child can catch that one, and goes on.
        .{ "c limit time -seconds 100000; c eval {list [catch {ztcl::wasm call $w spin -limit 1000} m o] $m [dict get $o -errorcode] [ztcl::wasm call $w div 6 3]}", "1 {wasm trap: compute limit reached} {ZTCL WASM LIMIT} 2" },
    };
    for (cases ++ [_]Case{
        // The callback of a limit runs while the module waits for its units.
        // The callback takes the limit away, so it can run a script in the
        // child. A call into the engine of the child from there gets an
        // error, and the module goes on to its end.
        .{ "set log {}; c limit time -seconds [expr {[clock seconds] + 1}] -command {c limit time -seconds {}; lappend log [catch {c eval {ztcl::wasm call $w div 6 3}} m o] $m [dict get $o -errorcode]}; list [expr {[c eval job] == $want}] $log", "1 {1 {ztcl::wasm call: a module of this interpreter runs and waits for the callback of a limit} {ZTCL WASM BUSY}}" },
        .{ "c eval {ztcl::wasm call $w div 6 3}", "2" },
        // Each register of the code lives over the question for units: a
        // loop with 18 values gives the same result under a time limit, where
        // it asks at each hundred units, as with no limit.
        .{ "c eval {set x [ztcl::wasm instantiate [ztcl::wasm new [binary decode hex " ++ mix_mod ++ "]]]; set mixed [ztcl::wasm call $x mix 30000]; expr {$mixed != 0}}", "1" },
        .{ "c limit time -seconds 100000; set r [c eval {expr {[ztcl::wasm call $x mix 30000] == $mixed}}]; c limit time -seconds {}; set r", "1" },
        // The same for the scratch registers: a long expression keeps its
        // sum on the operand stack over each unit in the middle of the code.
        .{ "c eval {set y [ztcl::wasm instantiate [ztcl::wasm new [binary decode hex " ++ deep_mod ++ "]]]; set deep [list [ztcl::wasm call $y deep 3000] [ztcl::wasm call $y deepf 3000]]}", "-8163947065875280551 236560.9375" },
        .{ "c limit time -seconds 100000; set r [c eval {list [ztcl::wasm call $y deep 3000] [ztcl::wasm call $y deepf 3000]}]; c limit time -seconds {}; set r", "-8163947065875280551 236560.9375" },
    }) |c| {
        errdefer std.debug.print("script: {s}\n", .{c[0]});
        const out = if (it.eval(c[0])) |v| try it.str(v) else |e| blk: {
            if (e != error.TclError) return e;
            break :blk try std.fmt.allocPrint(it.alloc(), "!{s}", .{try it.str(it.result)});
        };
        try std.testing.expectEqualStrings(c[1], out);
    }
    // A -limit above the part of the units that a time limit gives out at a
    // time: the call stops at its limit, and takes no more units than that.
    const before = unitsLeft(&it);
    _ = try it.eval("c eval {catch {ztcl::wasm call $w spin -limit 50000}}");
    const used = before - unitsLeft(&it);
    try std.testing.expect(used >= 50_000);
    try std.testing.expect(used < 50_500);
    // Where the JIT can ask for units, the modules ran in it under the
    // limits, and its code asked for each part.
    mixed[@intFromBool(jit_on)] = try std.fmt.parseInt(i64, try it.str(try it.eval("c eval {set mixed}")), 10);
    if (!jit_on) try std.testing.expectEqual(mixed[0], mixed[1]);
    const jit = @import("jit.zig");
    if (jit.asks_for_units and jit_on) try std.testing.expect(exec.jit_test.asks > 1000) else try std.testing.expectEqual(@as(usize, 0), exec.jit_test.asks);
}

// (module
//   (tag $e (param i32))
//   (tag $f)
//   (func $thrower (param i32) (local.get 0) (throw $e))
//   (func (export "catch") (param i32) (result i32)
//     (block $h (result i32)
//       (try_table (catch $e $h) (call $thrower (local.get 0)))
//       (i32.const -1)))
//   (func $rethrow (param i32)
//     (block $h (result exnref)
//       (try_table (catch_all_ref $h) (call $thrower (local.get 0)))
//       (return))
//     (throw_ref))
//   (func (export "rethrow") (param i32) (result i32)
//     (block $h (result i32)
//       (try_table (catch $e $h) (call $rethrow (local.get 0)))
//       (i32.const -1)))
//   (func (export "uncaught") (throw $f))
//   (func (export "nullref") (throw_ref (ref.null exn)))
//   (func $deep (param i32)
//     (if (i32.eqz (local.get 0)) (then (throw $f)))
//     (call $deep (i32.sub (local.get 0) (i32.const 1))))
//   (func (export "deep") (param i32) (result i32)
//     (block $h
//       (try_table (catch $f $h) (call $deep (local.get 0)))
//       (return (i32.const 0)))
//     (i32.const 1))
//   (func (export "spin")
//     (loop $l
//       (block $h (try_table (catch_all $h) (throw $f)))
//       (br $l)))
//   (func $down (param i32)
//     (call $down (i32.add (local.get 0) (i32.const 1))))
//   (func (export "overflow") (result i32)
//     (block $h
//       (try_table (catch_all $h) (call $down (i32.const 0)))
//       (return (i32.const 0)))
//     (i32.const 1)))
const exn_mod = "0061736d0100000001110460017f0060000060017f017f6000017f030c0b00020002010100020100030d05020000000107410705636174636800010772657468726f77000308756e6361756768740004076e756c6c726566000504646565700007047370696e0008086f766572666c6f77000a0aa5010b0600200008000b1200027f1f4001000000200010000b417f0b0b110002691f40010300200010000b0f0b0a0b1200027f1f4001000000200010020b417f0b0b040008010b0500d0690a0b1100200045044008010b200041016b10060b150002401f4001000100200010060b41000f0b41010b1200034002401f4001020008010b0b0c000b0b0900200041016a10090b140002401f40010200410010090b41000f0b41010b0053046e616d65011f0400077468726f776572020772657468726f770604646565700904646f776e0322060101000168020100016803010001680701000168080200016c0101680a010001680b0702000165010166";

test "ztcl::wasm: exceptions: catch, rethrow, and the limits of an unwind (#2547)" {
    const load = "set e [ztcl::wasm instantiate [ztcl::wasm new [binary decode hex " ++ exn_mod ++ "]]]\n";
    try expect(load ++ "ztcl::wasm call $e catch 42", "42");
    try expect(load ++ "ztcl::wasm call $e rethrow 7", "7");
    try expect(load ++ "ztcl::wasm call $e uncaught", "!wasm trap: uncaught exception");
    try expect(load ++ "ztcl::wasm call $e nullref", "!wasm trap: null exception reference");
    try expect(load ++ "ztcl::wasm call $e deep 5000", "1");
    // A trap is no exception: no catch_all takes it.
    try expect(load ++ "ztcl::wasm call $e overflow", "!wasm trap: call stack exhausted");
    // Each throw uses compute, so a loop of throws stops.
    try expect(load ++ "catch {ztcl::wasm call $e spin -limit 1000} msg; set msg", "wasm trap: compute limit reached");
    try expect(load ++ "expr {[lsearch [dict get [ztcl::wasm info [ztcl::wasm new [binary decode hex " ++ exn_mod ++ "]]] features] exceptions] >= 0}", "1");
}

test "ztcl::wasm: 200 live instances each run and read their memory" {
    // On macOS the system can map no more pages of code for the JIT when
    // many modules live; the calls then run in the interpreter.
    try expect("set n 0\n" ++
        "for {set i 0} {$i < 200} {incr i} {\n" ++
        "  set x [ztcl::wasm instantiate [ztcl::wasm new [binary decode hex " ++ test_mod ++ "]] -imports {env {cb cb}}]\n" ++
        "  ztcl::wasm memory $x write 100 [binary format c3 {1 2 3}]\n" ++
        "  incr n [ztcl::wasm call $x sum 100 3]\n" ++
        "}\n" ++
        "set n", "1200");
}

test "ztcl::wasm: memory" {
    try expect("ztcl::wasm memory $w string 16", "hi there");
    try expect("ztcl::wasm memory $w write 100 [binary format c3 {1 2 3}]; ztcl::wasm call $w sum 100 3", "6");
    try expect("ztcl::wasm memory $w write 100 [binary format c3 {1 2 3}]; binary scan [ztcl::wasm memory $w read 100 3] c3 v; set v", "1 2 3");
    try expect("ztcl::wasm call $w grow 2", "1");
    try expect("ztcl::wasm call $w grow 1000", "-1");
    try expect("ztcl::wasm memory $w read 65530 10", "!the range 65530 to 65540 is outside the memory of 65536 bytes");
    // The memory limit of the interpreter caps memory.grow.
    const got = try run("ztcl::wasm call $w grow 90", 0, 2 << 20);
    defer std.testing.allocator.free(got);
    try std.testing.expectEqualStrings("-1", got);
}

/// The output and the memory count of `script` after `setup`.
/// The test allocator, but no block grows at its address. An arena asks its
/// child to grow its last block in place, and takes a new block when the
/// child says no, with the old one still in the memory count. If the child
/// says yes depends on the addresses after the block, so the count of two
/// equal runs in one process can differ (ztcl#2469: 392,056 and 394,608
/// bytes on x86-64 Linux with no JIT). With this child each run counts the
/// same.
const no_grow: std.mem.Allocator = .{ .ptr = undefined, .vtable = &.{
    .alloc = noGrowAlloc,
    .resize = noGrowResize,
    .remap = noGrowRemap,
    .free = noGrowFree,
} };

fn noGrowAlloc(_: *anyopaque, len: usize, al: std.mem.Alignment, ra: usize) ?[*]u8 {
    return std.testing.allocator.rawAlloc(len, al, ra);
}

fn noGrowResize(_: *anyopaque, m: []u8, al: std.mem.Alignment, n: usize, ra: usize) bool {
    return n <= m.len and std.testing.allocator.rawResize(m, al, n, ra);
}

fn noGrowRemap(_: *anyopaque, m: []u8, al: std.mem.Alignment, n: usize, ra: usize) ?[*]u8 {
    return if (noGrowResize(undefined, m, al, n, ra)) m.ptr else null;
}

fn noGrowFree(_: *anyopaque, m: []u8, al: std.mem.Alignment, ra: usize) void {
    std.testing.allocator.rawFree(m, al, ra);
}

fn runCount(script: []const u8) !struct { []const u8, usize } {
    var it: tcl.Interp = undefined;
    try it.init(no_grow);
    defer it.deinit();
    it.compute_limit = 10_000_000;
    try it.deny(@backingInt(tcl.interp.Capability.clock));
    const text = try std.mem.concat(std.testing.allocator, u8, &.{ setup, script });
    defer std.testing.allocator.free(text);
    const v = try it.eval(text);
    return .{ try std.testing.allocator.dupe(u8, try it.str(v)), it.counter.used };
}

test "ztcl::wasm: guard pages give the same results, traps, and memory count (#2469)" {
    const guard = @import("guard.zig");
    // A load past the end of 1 page, a grow, the same load, and a load
    // past the end of 2 pages, in the JIT code of `sum`.
    const script =
        \\set r {}
        \\lappend r [catch {ztcl::wasm call $w sum 65530 10} e] $e
        \\lappend r [ztcl::wasm call $w grow 1]
        \\lappend r [ztcl::wasm call $w sum 65530 10]
        \\lappend r [catch {ztcl::wasm call $w sum 131070 10} e] $e
    ;
    if (guard.active()) return error.SkipZigTest;
    // The first run in the process makes caches of the process, so its
    // memory count differs: the second run is the reference.
    const warm, _ = try runCount(script);
    std.testing.allocator.free(warm);
    const off, const off_used = try runCount(script);
    defer std.testing.allocator.free(off);
    // Equal runs count the same, or the compare below proves nothing.
    {
        const again, const again_used = try runCount(script);
        defer std.testing.allocator.free(again);
        try std.testing.expectEqual(off_used, again_used);
    }
    // As the `ztcl` program asks for them: they come with the first use,
    // here the first call of a module that has no memory.
    if (!guard.enableAtFirstUse()) return error.SkipZigTest;
    {
        // With no `setup`, as that makes a memory.
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        const v = try it.eval("package require ztcl::wasm; ztcl::wasm call [ztcl::wasm instantiate [ztcl::wasm new [binary decode hex " ++ simd_mod ++ "]]] lane 21");
        try std.testing.expectEqualStrings("42", try it.str(v));
    }
    const on, const on_used = try runCount(script);
    if (!guard.active()) return error.SkipZigTest;
    defer std.testing.allocator.free(on);
    try std.testing.expectEqualStrings(off, on);
    try std.testing.expect(std.mem.startsWith(u8, on, "1 "));
    try std.testing.expectEqual(off_used, on_used);
}

test "ztcl::wasm: the memories of a child count in the interpreter that has the heap" {
    if (!@import("guard.zig").enableAtFirstUse()) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    // The child makes memories of 64 KiB until its parent has no room, and
    // the delete gives each byte back. The child `stay` goes with `it`.
    _ = try it.eval("package require ztcl::wasm; proc fill c { interp create $c; $c eval {package require ztcl::wasm; set m [ztcl::wasm new [binary decode hex " ++ copy_mod ++ "]]; set n 0; while {$n < 200 && ![catch {ztcl::wasm instantiate $m}]} {incr n}; set n} }");
    const before = it.memUsed();
    it.mem_limit = before + (4 << 20);
    const n = try it.int(try it.eval("fill gone"));
    try std.testing.expect(n >= 40 and n <= 64);
    try std.testing.expect(it.memUsed() > before + (2 << 20));
    const m = try it.int(try it.eval("interp delete gone; fill stay"));
    try std.testing.expect(m >= 40 and m <= 64);
}

// A child with a limit of 4 MB takes what it can, in each way. All of it
// counts for `interp limit memory`, in the child and in each limited
// interpreter above it, and each byte comes back.
test "ztcl::wasm: what a module of a child takes counts in its memory limit" {
    if (comptime @import("builtin").single_threaded) return error.SkipZigTest;
    _ = @import("guard.zig").enableAtFirstUse();
    const Case = struct { mod: []const u8, take: []const u8, most: usize = 4_000_000 };
    const cases = [_]Case{
        // Many small modules, each with a memory of one page.
        .{ .mod = copy_mod, .take = "set n 0; while {$n < 400 && ![catch {ztcl::wasm instantiate $m}]} {incr n}" },
        // One memory of pages of one byte that grows, and one with pages of 64 KiB.
        .{ .mod = page1_mod, .take = "set w [ztcl::wasm instantiate $m]; set n 0; while {$n < 400 && [ztcl::wasm call $w grow 65536] != -1} {incr n}" },
        .{ .mod = grow_mod, .take = "set w [ztcl::wasm instantiate $m]; set n 0; while {$n < 400 && [ztcl::wasm call $w grow 1] != -1} {incr n}" },
        // A shared memory that grows.
        .{ .mod = grow_shared_mod, .take = "set w [ztcl::wasm instantiate $m]; set n 0; while {$n < 400 && [ztcl::wasm call $w grow 1] != -1} {incr n}" },
        // Tables of 100,000 references.
        .{ .mod = table_mod, .take = "set n 0; while {$n < 400 && ![catch {ztcl::wasm instantiate $m}]} {incr n}" },
        // A loop with a throw and a catch: the store keeps each exception, in a
        // list that grows by half. One step past the limit ends the call.
        .{ .mod = throw_mod, .take = "set w [ztcl::wasm instantiate $m]; catch {ztcl::wasm call $w f}", .most = 6_000_000 },
    };
    for (cases, 0..) |c, i| for ([_]bool{ false, true }) |inner| {
        errdefer std.debug.print("case {d}, a child of the child: {}\n", .{ i, inner });
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        it.compute_limit = 200_000_000;
        try it.allow(@backingInt(tcl.interp.Capability.interp));
        _ = try it.eval("interp create c; interp limit c memory -value 4000000");
        if (inner) _ = try it.eval("interp create {c d}");
        const before = it.memUsed();
        const text = try std.mem.concat(std.testing.allocator, u8, &.{ "catch {interp eval ", if (inner) "{c d}" else "c", " {package require ztcl::wasm; set m [ztcl::wasm new [binary decode hex ", c.mod, "]]; ", c.take, "}}" });
        defer std.testing.allocator.free(text);
        _ = try it.eval(text);
        const own = it.children.get("c").?.it.mem_own.?;
        errdefer std.debug.print("{d} bytes\n", .{own.outside});
        try std.testing.expect(own.outside >= 2 << 20 and own.outside <= c.most);
        try std.testing.expect(it.memUsed() <= before + 2_000_000 + c.most);
        // A value of the child has no room now. The child holds it: a precise
        // build counts no string that it dropped (ztcl#2659).
        try std.testing.expectEqualStrings("1", try it.str(try it.eval("catch {interp eval c {set big [string repeat x 3000000]; string length $big}}")));
        if (inner) {
            _ = try it.eval("interp limit c memory -value 40000000; interp eval c {interp delete d}");
            try std.testing.expectEqual(@as(usize, 0), own.outside);
        }
        _ = try it.eval("interp delete c");
        it.collect();
        try std.testing.expect(it.memUsed() < before + (1 << 20));
    };
}

// A memory of 1 page of 64 KiB with the export grow, plain and shared (at
// most 1,000 pages).
const grow_mod = "0061736d010000000106016001" ++ "7f017f" ++ "030201000503010001070801" ++ "0467726f770000" ++ "0a08010600200040000b";
const grow_shared_mod = "0061736d010000000106016001" ++ "7f017f" ++ "030201000505010301e807070801" ++ "0467726f770000" ++ "0a08010600200040000b";
// A table of 100,000 references to functions.
const table_mod = "0061736d010000000406017000a08d06";
// f: a loop that throws and catches with no end.
const throw_mod = "0061736d0100000001040160000003020100" ++ "0d03010000" ++ "0705010166" ++ "0000" ++ "0a14011200034002401f40010200" ++ "08000b0b0c000b0b";

// SIMD in the JIT (#2469): a v128 select after a compare, a v128 local,
// and a call that gives a v128.
//   (func (export "sel") (param i32 i32) (result i64)
//     v128.const i64x2 1 2  v128.const i64x2 3 4
//     local.get 0  local.get 1  i32.lt_s  select  i64x2.extract_lane 1)
//   (func (export "dot") (param f32 f32) (result f32) (local v128)
//     local.get 0 f32x4.splat  local.get 1 f32x4.splat  f32x4.mul
//     local.tee 2  local.get 2  f32x4.add  f32x4.extract_lane 3)
//   (func $v (param i32) (result v128) local.get 0 i32x4.splat i32.const 1 i32x4.shl)
//   (func (export "lane") (param i32) (result i32) local.get 0 call $v i32x4.extract_lane 2)
const simd_mod = "0061736d0100000001170460027f7f017e60027d7d017d60017f017b60017f017f030504000102030714030373656c000003646f740001046c616e6500030a61042f00fd0c01000000000000000200000000000000fd0c0300000000000000040000000000000020002001481bfd1d010b1901017b2000fd132001fd13fde60122022002fde401fd1f030b0b002000fd114101fdab010b090020001002fd1b020b000b046e616d65010401020176";

test "ztcl::wasm: SIMD in the JIT (#2469)" {
    const m = "set s [ztcl::wasm instantiate [ztcl::wasm new [binary decode hex " ++ simd_mod ++ "]]]\n";
    try expect(m ++ "list [ztcl::wasm call $s sel 1 2] [ztcl::wasm call $s sel 2 1]", "2 4");
    try expect(m ++ "ztcl::wasm call $s dot 1.5 2.0", "6.0");
    try expect(m ++ "ztcl::wasm call $s lane 21", "42");
}

// A memory64 memory $a of 1 page and a memory $b of 1 page, with the
// exports put, get (a), copy (one byte of a to 5 of b), getb, size, and
// grow (a).
const multi_mod = "0061736d01000000011d0660027e7f0060017e017f60017e0060017f017f6000017e60017e017e0307060001020304050505020401000107290603707574000003676574000104636f70790002046765746200030473697a6500040467726f7700050a35060900200020013a00000b070020002d00000b0c00410520004101fc0a01000b080020002d4001000b04003f000b0600200040000b000e046e616d65060702000161010162";

test "ztcl::wasm: multiple memories and memory64 (#2548)" {
    const m = "set m [ztcl::wasm instantiate [ztcl::wasm new [binary decode hex " ++ multi_mod ++ "]]]\n";
    try expect(m ++ "ztcl::wasm call $m put 65535 7; ztcl::wasm call $m get 65535", "7");
    try expect(m ++ "ztcl::wasm call $m put 65535 7; ztcl::wasm call $m copy 65535; ztcl::wasm call $m getb 5", "7");
    try expect(m ++ "catch {ztcl::wasm call $m get 65536}", "1");
    try expect(m ++ "catch {ztcl::wasm call $m get -1}", "1");
    try expect(m ++ "list [ztcl::wasm call $m grow 1] [ztcl::wasm call $m size]", "1 2");
    try expect(m ++ "ztcl::wasm call $m grow 0x1000000000000", "-1");
    try expect(m ++ "dict get [ztcl::wasm info [ztcl::wasm new [binary decode hex " ++ multi_mod ++ "]]] features", "bulk_memory multi_memory memory64");
}

// A memory m of 1 page, and c (to, from, count): one copy inside of m.
const copy_mod = "0061736d0100000001070160037f7f7f00030201000503010001070902016d0200016300000a0e010c00200020012002fc0a00000b";

test "ztcl::wasm: a copy onto its own source, in both directions" {
    try expect(
        \\set m [ztcl::wasm instantiate [ztcl::wasm new [binary decode hex
    ++ " " ++ copy_mod ++ "]]]\n" ++
        \\set text ""
        \\for {set i 0} {$i < 800} {incr i} { append text [format %c [expr {33 + ($i * $i + $i / 7) % 90}]] }
        \\set bad {}
        \\foreach n {0 1 3 8 15 16 17 31 33 64 100 255 300} {
        \\    foreach by {-150 -65 -33 -16 -9 -8 -1 0 1 7 8 15 17 32 63 129 200} {
        \\        set to [expr {200 + $by}]
        \\        ztcl::wasm memory $m write 0 $text
        \\        ztcl::wasm call $m c $to 200 $n
        \\        set want $text
        \\        if {$n} { set want [string replace $text $to [expr {$to + $n - 1}] [string range $text 200 [expr {199 + $n}]]] }
        \\        if {[ztcl::wasm memory $m read 0 800] ne $want} { lappend bad "$n $by" }
        \\    }
        \\}
        \\list $bad [catch {ztcl::wasm call $m c 65000 0 537}] [catch {ztcl::wasm call $m c 0 65536 0}]
    , "{} 1 0");
}

test "ztcl::wasm: the work of a loop with a long body counts" {
    // The function f counts its param down to 0 in a loop, and `body` runs in
    // each pass. `pad N` is 4 instructions, N times.
    const m =
        \\proc u n { set o ""; while 1 { set b [expr {$n & 127}]; set n [expr {$n >> 7}]
        \\    if {$n} { append o [format %02x [expr {$b | 128}]] } else { return $o[format %02x $b] } } }
        \\proc sec {i b} { return $i[u [expr {[string length $b] / 2}]]$b }
        \\proc units {body n} {
        \\    set code 000340${body}200041016b22000d000b0b
        \\    set code 01[u [expr {[string length $code] / 2}]]$code
        \\    set hex 0061736d01000000[sec 01 0160017f00][sec 03 0100][sec 07 0101660000][sec 0a $code]
        \\    set i [ztcl::wasm instantiate [ztcl::wasm new [binary decode hex $hex]]]
        \\    set low 0; set high 1000000
        \\    while {$high - $low > 1} {
        \\        set mid [expr {($low + $high) / 2}]
        \\        if {[catch {ztcl::wasm call $i f -limit $mid -- $n}]} { set low $mid } else { set high $mid }
        \\    }
        \\    return [expr {double($high) / $n}]
        \\}
        \\proc pad n { string repeat 200041076c1a $n }
        \\
    ;
    // A short body is one unit for each pass, as before.
    try expect(m ++ "set r [units [pad 10] 1000]; expr {$r >= 1 && $r < 1.01}", "1");
    // 40,000 instructions in a pass.
    try expect(m ++ "set r [units [pad 10000] 10]; expr {$r > 600 && $r < 640}", "1");
    // 1,000 blocks of 61 instructions, each with a branch around 8 more.
    try expect(m ++ "set r [units [string repeat 0240[pad 14]41010d00[pad 2]0b 1000] 10]; expr {$r > 900}", "1");
    // The same with an `if` that never runs its body, and with an `else`.
    try expect(m ++ "set r [units [string repeat [pad 14]41000440[pad 2]0b 1000] 10]; expr {$r > 850}", "1");
    try expect(m ++ "set r [units [string repeat 41010440[pad 14]05[pad 20]0b 1000] 10]; expr {$r > 850}", "1");
}

// A memory of 3 pages of 1 byte, with the exports mem, size, grow, and
// load.
const page1_mod = "0061736d01000000010a026000017f60017f017f030403000101050401080300071c04036d656d02000473697a6500000467726f770001046c6f616400020a150304003f000b0600200040000b070020002d00000b";

test "ztcl::wasm: a page of 1 byte (#2551)" {
    const m = "set m [ztcl::wasm instantiate [ztcl::wasm new [binary decode hex " ++ page1_mod ++ "]]]\n";
    try expect(m ++ "list [ztcl::wasm call $m size] [ztcl::wasm memory $m size]", "3 3");
    try expect(m ++ "list [ztcl::wasm call $m grow 5] [ztcl::wasm call $m size] [ztcl::wasm call $m load 7]", "3 8 0");
    try expect(m ++ "catch {ztcl::wasm call $m load 3}", "1");
    try expect(m ++ "ztcl::wasm call $m grow 0xfffffffd", "-1");
}

// A type $ii (i32 -> i32), a function $double, and the exports apply
// (call_ref of $double), null (call_ref of a null), and orzero
// (br_on_null of a null gives 0).
const callref_mod = "0061736d0100000001060160017f017f03050400000000071903056170706c790001046e756c6c0002066f727a65726f0003090501030001000a2b040700200041026c0b08002000d20014000b08002000d00014000b0f00027f4100d000d5001a1a41010b0b001f046e616d650109010006646f75626c65030601030100016204050100026969";

test "ztcl::wasm: typed function references (#2537)" {
    const m = "set m [ztcl::wasm instantiate [ztcl::wasm new [binary decode hex " ++ callref_mod ++ "]]]\n";
    try expect(m ++ "ztcl::wasm call $m apply 21", "42");
    try expect(m ++ "list [catch {ztcl::wasm call $m null 1} msg] $msg", "1 {wasm trap: null function reference}");
    try expect(m ++ "ztcl::wasm call $m orzero 0", "0");
    try expect(m ++ "lsearch -inline [dict get [ztcl::wasm info [ztcl::wasm new [binary decode hex " ++ callref_mod ++ "]]] features] typed_refs", "typed_refs");
}

/// A struct with a mutable i32 field, an array of mutable i8, and i31:
/// point(x) gives x + 1 after a struct.set, bytes(n) gives the length of
/// an array of n bytes of 300 plus its first byte (44), i31(x) gives x
/// through ref.i31, and oob reads past an array of 2.
const gc_mod = "0061736d010000000113045f027f017e005e780160017f017f6000017f03050402020203071d0405706f696e7400000562797465730001036933310002036f6f6200030a5704230101630020004205fb0000210120012001fb02000041016afb0500002001fb0200000b1b0101640141ac022000fb060121012001fb0f20014100fb0d016a0b08002000fb1cfb1d0b0c004102fb07014102fb0d010b0029046e616d65020b0200010101700101010161040a020002707401036172720a09010002000178010179";

test "ztcl::wasm: GC structs, arrays, and i31 (#2537)" {
    const m = "set m [ztcl::wasm instantiate [ztcl::wasm new [binary decode hex " ++ gc_mod ++ "]]]\n";
    try expect(m ++ "ztcl::wasm call $m point 41", "42");
    try expect(m ++ "ztcl::wasm call $m bytes 7", "51");
    try expect(m ++ "ztcl::wasm call $m i31 -5", "-5");
    try expect(m ++ "list [catch {ztcl::wasm call $m oob} msg] $msg", "1 {wasm trap: out of bounds array access}");
    try expect(m ++ "lsearch -inline [dict get [ztcl::wasm info [ztcl::wasm new [binary decode hex " ++ gc_mod ++ "]]] features] gc", "gc");
}

/// churn(n) makes n structs of 16 bytes and drops each one.
const churn_mod = "0061736d01000000010b025f027e007e0060017f000302010107090105636875726e00000a18011600034042014202fb00001a200041016b22000d000b0b";

test "ztcl::wasm: GC objects count toward the memory limit (#2537)" {
    // The collection frees the dropped structs (#2565): the loop runs
    // in a limit of 2 MiB.
    const got = try run("set m [ztcl::wasm instantiate [ztcl::wasm new [binary decode hex " ++ churn_mod ++ "]]]\nztcl::wasm call $m churn 1000000", 0, 2 << 20);
    defer std.testing.allocator.free(got);
    try std.testing.expectEqualStrings("", got);
}

// (module (memory 1 1 shared)
//  (func (export "add") (param i32) (result i32) (i32.atomic.rmw.add (i32.const 0) (local.get 0)))
//  (func (export "wait") (param i64) (result i32) (memory.atomic.wait32 (i32.const 0) (i32.const 0) (local.get 0)))
//  (func (export "notify") (result i32) (memory.atomic.notify (i32.const 0) (i32.const 1)))
//  (func (export "bad") (result i32) (i32.atomic.load (i32.const 2))))
const atomic_mod = "0061736d01000000010f0360017f017f60017e017f6000017f03050400010202050401030101071d0403616464000004776169740001066e6f7469667900020362616400030a2d040a0041002000fe1e02000b0c00410041002000fe0102000b0a0041004101fe0002000b08004102fe1002000b";

test "ztcl::wasm: atomics and wait on a shared memory (#2550)" {
    const m = "set a [ztcl::wasm instantiate [ztcl::wasm new [binary decode hex " ++ atomic_mod ++ "]]]\n";
    // The value is 0: a wait of 1 ms times out (2), and a wait on
    // another value returns at once (1).
    try expect(m ++ "list [ztcl::wasm call $a wait 1000000] [ztcl::wasm call $a add 5] [ztcl::wasm call $a add 1] [ztcl::wasm call $a wait 0]", "2 0 5 1");
    try expect(m ++ "ztcl::wasm call $a notify", "0");
    try expect(m ++ "ztcl::wasm call $a bad", "!wasm trap: unaligned atomic");
    try expect(m ++ "lsearch -inline [dict get [ztcl::wasm info [ztcl::wasm new [binary decode hex " ++ atomic_mod ++ "]]] features] threads", "threads");
}

test "ztcl::wasm: an i64 argument is a pattern of 64 bits (#2599)" {
    // The value in the memory is 5, so each wait returns at once (1),
    // and an argument of more than 64 bits is an error.
    const script = setup ++ "set a [ztcl::wasm instantiate [ztcl::wasm new [binary decode hex " ++ atomic_mod ++ "]]]\n" ++
        \\ztcl::wasm call $a add 5
        \\set r {}
        \\foreach v {0xcbf29ce484222325 14695981039346656037 -1 18446744073709551616} {
        \\    lappend r [catch {ztcl::wasm call $a wait $v} m] $m
        \\}
        \\set r
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }) |v| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        it.compute_limit = 10_000_000;
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings("0 1 0 1 0 1 1 {integer value too large to represent}", try it.str(try it.eval(script)));
    }
}

// (module (func (export "f")))
const bare_mod = "0061736d0100000001040160000003020100070501016600000a040102000b";

test "ztcl::wasm: the order and the text of argument errors (#714)" {
    try expect("ztcl::wasm memory $w read -1 4", "!the range -1 to 3 is outside the memory of 65536 bytes");
    try expect("ztcl::wasm package x.wasm Add -wasi", "!wrong # args: should be \"ztcl::wasm package fileName ?prefix? ?-wasi dict?\"");
    try expect("catch {ztcl::wasm call $w div -bogus 1 2} msg o; list $msg [dict get $o -errorcode]", "{bad option \"-bogus\": must be -limit, -raw, or --} {TCL LOOKUP INDEX option}");
    try expect("ztcl::wasm call $w div -7 2", "-3");
    try expect("catch {ztcl::wasm call $w div -inf 1} msg; string match {bad option*} $msg", "0");
    const bare = "set b [ztcl::wasm instantiate [ztcl::wasm new [binary decode hex " ++ bare_mod ++ "]]]\n";
    try expect(bare ++ "ztcl::wasm memory $b bogus", "!unknown subcommand \"bogus\": must be grow, read, share, size, string, or write");
    try expect(bare ++ "ztcl::wasm memory $b s 16", "!unknown subcommand \"s\": must be grow, read, share, size, string, or write");
    try expect(bare ++ "ztcl::wasm memory $b size", "!the instance has no memory");
}

test "ztcl::wasm: capabilities" {
    try expect("ztcl::wasm load x.wasm", "!ztcl::wasm load needs the capability file");
    try expect("ztcl::wasm instantiate $m -wasi {dirs {. .}}", "!the WASI option dirs needs the capability file");
    const wasi_setup = "set c [ztcl::wasm new [binary decode hex " ++ wasi_mod ++ "]]\n";
    // ENOTCAPABLE (76) with no clock capability.
    try expect(wasi_setup ++ "ztcl::wasm call [ztcl::wasm instantiate $c -wasi {}] now", "76");
    // The steady clock: 1 µs at each read, in ns at address 0.
    try expect(wasi_setup ++ "set i [ztcl::wasm instantiate $c -wasi {clock steady}]\nztcl::wasm call $i now\nlist [ztcl::wasm call $i now] [binary scan [ztcl::wasm memory $i read 0 8] w t] $t", "0 1 2000");
    try expect(wasi_setup ++ "ztcl::wasm instantiate $c -wasi {clock tick}", "!bad clock \"tick\": must be host or steady");
    try expect(wasi_setup ++ "ztcl::wasm call [ztcl::wasm instantiate $c -wasi {clock host}] now", "76");
    try expect(wasi_setup ++ "ztcl::wasm run $c", "3");
    try expect(wasi_setup ++ "ztcl::wasm instantiate $c", "!missing import \"wasi_snapshot_preview1\" \"clock_time_get\"");
}

test {
    _ = @import("cext.zig");
}

test {
    _ = @import("host_tests.zig");
    _ = @import("host_device_tests.zig");
    _ = @import("threads_tests.zig");
    _ = @import("cont_tests.zig");
    _ = @import("gc_tests.zig");
    _ = @import("component_tests.zig");
    _ = @import("component_values_tests.zig");
    _ = @import("component_wit_tests.zig");
}
