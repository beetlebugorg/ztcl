//! The battery example of docs/modules/wasm-device.md in Zig, with the import
//! family `info` of ztcl::wasm::host. Build it with
//! `zig build-exe main.zig -target wasm32-freestanding -fno-entry -rdynamic -O ReleaseSmall -femit-bin=zig.wasm`,
//! then run `ztcl --allow package,file,channels,event,device --fake-device host.tcl zig`.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

extern "tk" fn log(ptr: [*]const u8, len: usize) void;

fn say(comptime form: []const u8, args: anytype) void {
    var buf: [128]u8 = undefined;
    const text = std.fmt.bufPrint(&buf, form, args) catch return;
    log(text.ptr, text.len);
}

const info = struct {
    extern "info" fn battery_level() i32;
    extern "info" fn watch(what: i32, cb: i32) i32;
    extern "info" fn event_f64(key: [*]const u8, len: usize) f64;
};

const battery = 1;

export fn app_init() void {
    const level = info.battery_level();
    if (level < 0) return say("no battery level", .{});
    say("now {d} %", .{level});
    // watched: battery = 0, network = 1
    _ = info.watch(0, battery);
}

export fn app_event(cb: i32) void {
    if (cb == battery) {
        const key = "level";
        say("changed to {d} %", .{info.event_f64(key, key.len)});
    }
}
