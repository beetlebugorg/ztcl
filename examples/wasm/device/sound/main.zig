//! The sound example of docs/modules/wasm-device.md in Zig, with the import
//! family `audio` of ztcl::wasm::host. Build it with
//! `zig build-exe main.zig -target wasm32-freestanding -fno-entry -rdynamic -O ReleaseSmall -femit-bin=zig.wasm`,
//! then run `ztcl --allow package,file,channels,event,audio --fake-device host.tcl zig`.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

extern "tk" fn log(ptr: [*]const u8, len: usize) void;

fn say(comptime form: []const u8, args: anytype) void {
    var buf: [128]u8 = undefined;
    const text = std.fmt.bufPrint(&buf, form, args) catch return;
    log(text.ptr, text.len);
}

const audio = struct {
    extern "audio" fn set_session(session: i32) i32;
    extern "audio" fn play(data: [*]const u8, len: usize, volume: f64, plays: u32, cb: i32) i32;
    extern "audio" fn event_str(key: [*]const u8, len: usize, buf: [*]u8, cap: usize) i32;
};

// A WAV file next to the source, in the module.
const ding = @embedFile("src/ding.wav");

export fn app_init() void {
    // session: ambient = 0, playback = 1, solo = 2
    _ = audio.set_session(0);
    if (audio.play(ding, ding.len, 0.8, 1, 1) < 0) say("the sound did not play", .{});
}

export fn app_event(cb: i32) void {
    _ = cb;
    var buf: [16]u8 = undefined;
    const key = "status";
    const n = audio.event_str(key, key.len, &buf, buf.len);
    if (n > 0) say("the sound ended: {s}", .{buf[0..@min(@as(usize, @intCast(n)), buf.len)]});
}
