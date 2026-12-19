//! The motion example of docs/modules/wasm-device.md in Zig, with the import
//! family `motion` of ztcl::wasm::host. Build it with
//! `zig build-exe main.zig -target wasm32-freestanding -fno-entry -rdynamic -O ReleaseSmall -femit-bin=zig.wasm`,
//! then run `ztcl --allow package,file,channels,event,sensors --fake-device host.tcl zig`.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

extern "tk" fn log(ptr: [*]const u8, len: usize) void;

fn say(comptime form: []const u8, args: anytype) void {
    var buf: [128]u8 = undefined;
    const text = std.fmt.bufPrint(&buf, form, args) catch return;
    log(text.ptr, text.len);
}

const motion = struct {
    extern "motion" fn has(kind: i32) i32;
    extern "motion" fn watch(kind: i32, interval_ms: u32, cb: i32) i32;
    extern "motion" fn cancel(h: i32) i32;
    extern "motion" fn event_f64(key: [*]const u8, len: usize) f64;
};

// kind: accelerometer = 0, gyroscope = 1, rotation = 2, heading = 3
const heading = 3;
var handle: i32 = 0;
var count: i32 = 0;

export fn app_init() void {
    if (motion.has(heading) != 1) return say("no compass", .{});
    handle = motion.watch(heading, 100, 1);
}

export fn app_event(cb: i32) void {
    _ = cb;
    const key = "magnetic";
    say("heading {d}\u{b0}", .{motion.event_f64(key, key.len)});
    count += 1;
    if (count == 3) _ = motion.cancel(handle);
}
