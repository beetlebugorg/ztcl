//! The tests of the threads of `ztcl::wasm`: a shared memory that two
//! workers of `thread::create` import with its handle, the atomics and
//! wait and notify across threads, a grow that each holder sees, and the
//! memory limit of a worker, which stops a grow of the creator. The hex
//! text came from `wasm-tools parse` of the text in the comments.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("../ztcl.zig");
const testing = std.testing;

// (module (memory (export "mem") 1 1024 shared)
//  (func (export "add") (param i32) (result i32) (i32.atomic.rmw.add (i32.const 0) (local.get 0)))
//  (func (export "load") (param i32) (result i32) (i32.atomic.load (local.get 0)))
//  (func (export "notify") (result i32) (memory.atomic.notify (i32.const 4) (i32.const 1))))
const own_mod = "0061736d01000000010a0260017f017f6000017f03040300000105050103018008071d04036d656d0200036164640000046c6f61640001066e6f7469667900020a20030a0041002000fe1e02000b08002000fe1002000b0a0041044101fe0002000b";

// (module (import "env" "memory" (memory 1 1024 shared))
//  (func (export "add") (param i32) (result i32) (i32.atomic.rmw.add (i32.const 0) (local.get 0)))
//  (func (export "wait") (result i32) (memory.atomic.wait32 (i32.const 4) (i32.const 0) (i64.const -1)))
//  (func (export "grow") (param i32) (result i32) (memory.grow (local.get 0))))
const imp_mod = "0061736d01000000010a0260017f017f6000017f02110103656e76066d656d6f72790203018008030403000100071503036164640000047761697400010467726f7700020a20030a0041002000fe1e02000b0c0041044100427ffe0102000b0600200040000b";

const script = "package require ztcl::wasm\n" ++
    "set a [ztcl::wasm instantiate [ztcl::wasm new [binary decode hex " ++ own_mod ++ "]]]\n" ++
    "set h [ztcl::wasm memory $a share mem]\n" ++
    "set w \"package require ztcl::wasm; set b \\[ztcl::wasm instantiate \\[ztcl::wasm new \\[binary decode hex " ++ imp_mod ++ "\\]\\] -imports {env {memory $h}}\\]\"\n" ++
    "set t1 [thread::create]\n" ++
    "set t2 [thread::create]\n" ++
    "thread::send $t1 $w\n" ++
    "thread::send $t2 $w\n" ++
    // The worker waits with no end; a notify that wakes no thread came
    // before its wait, so the creator notifies again.
    "thread::send -async $t1 {set ::got [ztcl::wasm call $b wait]}\n" ++
    "while {[ztcl::wasm call $a notify] == 0} {}\n" ++
    "lappend out [thread::send $t1 {set ::got}]\n" ++
    "thread::send -async $t2 {for {set i 0} {$i < 1000} {incr i} {ztcl::wasm call $b add 1}}\n" ++
    "for {set i 0} {$i < 1000} {incr i} {ztcl::wasm call $a add 1}\n" ++
    "thread::send $t2 {set x 1}\n" ++
    "lappend out [ztcl::wasm call $a load 0]\n" ++
    "lappend out [thread::send $t2 {ztcl::wasm call $b grow 1}] [ztcl::wasm memory $a size]\n" ++
    // A worker with 8 MB: no holder grows the memory past its room.
    "set t3 [thread::create -memory 8000000]\n" ++
    "thread::send $t3 $w\n" ++
    "lappend out [ztcl::wasm memory $a grow 200] [thread::send $t3 {ztcl::wasm call $b grow 200}] [ztcl::wasm memory $a grow 10]\n" ++
    "lappend out [catch {ztcl::wasm memory $a share nope} msg] $msg\n" ++
    "set out";

test "ztcl::wasm: a shared memory in two threads (#2550)" {
    if (!tcl.thread.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.thread));
    try it.allow(@backingInt(tcl.interp.Capability.package));
    const v = it.eval(script) catch |e| {
        std.debug.print("error: {s}\n", .{try it.str(it.result)});
        return e;
    };
    try testing.expectEqualStrings("0 2000 1 2 -1 -1 2 1 {the instance has no memory \"nope\"}", try it.str(v));
}

test "ztcl::wasm: a handle of a deleted shared memory (#2550)" {
    var it: tcl.Interp = undefined;
    try it.init(testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.package));
    const v = try it.eval("package require ztcl::wasm\n" ++
        "set a [ztcl::wasm instantiate [ztcl::wasm new [binary decode hex " ++ own_mod ++ "]]]\n" ++
        "set h [ztcl::wasm memory $a share]\n" ++
        "ztcl::wasm delete $a\n" ++
        "list [catch {ztcl::wasm instantiate [ztcl::wasm new [binary decode hex " ++ imp_mod ++ "]] -imports [list env [list memory $h]]} msg] [string equal $msg \"the shared memory $h is deleted\"]");
    try testing.expectEqualStrings("1 1", try it.str(v));
}
