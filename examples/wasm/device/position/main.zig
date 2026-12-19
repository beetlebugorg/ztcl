//! The position example of docs/modules/wasm-device.md in Zig, with the import
//! family `location` of ztcl::wasm::host. Build it with
//! `zig build-exe main.zig -target wasm32-freestanding -fno-entry -rdynamic -O ReleaseSmall -femit-bin=zig.wasm`,
//! then run `ztcl --allow package,file,channels,event,location --fake-device host.tcl zig`.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

extern "tk" fn log(ptr: [*]const u8, len: usize) void;

fn say(comptime form: []const u8, args: anytype) void {
    var buf: [128]u8 = undefined;
    const text = std.fmt.bufPrint(&buf, form, args) catch return;
    log(text.ptr, text.len);
}

const location = struct {
    extern "location" fn get(accuracy: i32, timeout_ms: u32, cb: i32) i32;
    extern "location" fn event_f64(key: [*]const u8, len: usize) f64;
    extern "location" fn event_str(key: [*]const u8, len: usize, buf: [*]u8, cap: usize) i32;
};

const fix = 1;

fn number(key: []const u8) f64 {
    return location.event_f64(key.ptr, key.len);
}

export fn app_init() void {
    // accuracy: best = 0; at most 10 s. The OS asks for the permission.
    _ = location.get(0, 10_000, fix);
}

export fn app_event(cb: i32) void {
    if (cb != fix) return;
    const lat = number("latitude");
    if (std.math.isNan(lat)) {
        var buf: [64]u8 = undefined;
        const key = "error";
        const n = location.event_str(key, key.len, &buf, buf.len);
        const len: usize = if (n < 0) 0 else @min(@as(usize, @intCast(n)), buf.len);
        return say("no position: {s}", .{buf[0..len]});
    }
    say("at {d}, {d}, within {d} m", .{ lat, number("longitude"), number("accuracy") });
}
