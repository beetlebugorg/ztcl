//! The module of the tests of the import families info, location,
//! motion, and audio (src/wasmrt/host_device_tests.zig). It exports a
//! function for each import that a test calls, and `app_event`, which
//! keeps the callback, the count of the events, and two keys of the
//! event: the f64 of `num_key` and the text of `str_key`.
//!
//!   zig build-exe tests/wasm/device_mod.zig -target wasm32-freestanding \
//!     -fno-entry -rdynamic -O ReleaseSmall -femit-bin=device_mod.wasm
//!
//! The hex of the file is in host_device_tests.zig.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

extern "info" fn battery_level() i32;
extern "info" fn network_flags() i32;
extern "info" fn vibrate(ptr: [*]const u32, len: u32) i32;
extern "info" fn watch(what: i32, cb: i32) i32;
extern "info" fn cancel(h: i32) i32;
extern "info" fn last_error(buf: [*]u8, cap: u32) i32;
extern "info" fn event_f64(ptr: [*]const u8, len: u32) f64;
extern "info" fn event_str(ptr: [*]const u8, len: u32, buf: [*]u8, cap: u32) i32;
extern "location" fn get(acc: i32, timeout: u32, cb: i32) i32;
extern "location" fn permission() i32;
extern "motion" fn has(kind: i32) i32;

var events: i32 = 0;
var last_cb: i32 = 0;
var num: f64 = 0;
var text: [64]u8 = undefined;
var text_len: i32 = 0;
var num_key: []const u8 = "level";
var str_key: []const u8 = "state";
var err: [256]u8 = undefined;

export fn level() i32 {
    return battery_level();
}

export fn flags() i32 {
    return network_flags();
}

export fn buzz(n: u32) i32 {
    const times = [_]u32{ 100, 50, 100, 50, 100 };
    return vibrate(&times, n * 4);
}

export fn watch_battery(cb: i32) i32 {
    num_key = "level";
    str_key = "state";
    return watch(0, cb);
}

export fn stop(h: i32) i32 {
    return cancel(h);
}

export fn locate(cb: i32) i32 {
    num_key = "latitude";
    str_key = "nothing";
    return get(0, 0, cb);
}

export fn allowed() i32 {
    return permission();
}

export fn has_heading() i32 {
    return has(3);
}

export fn app_event(cb: i32) void {
    events += 1;
    last_cb = cb;
    num = event_f64(num_key.ptr, num_key.len);
    text_len = event_str(str_key.ptr, str_key.len, &text, text.len);
}

export fn count() i32 {
    return events;
}

export fn callback() i32 {
    return last_cb;
}

export fn number() f64 {
    return num;
}

export fn word_len() i32 {
    return text_len;
}

export fn word() [*]const u8 {
    return &text;
}

export fn error_text() i32 {
    return last_error(&err, err.len);
}

export fn error_buf() [*]const u8 {
    return &err;
}

/// event_f64 outside of app_event: NaN.
export fn no_event() f64 {
    return event_f64(num_key.ptr, num_key.len);
}
