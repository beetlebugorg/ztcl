//! The position: the example of docs/modules/wasm-device.md, with the import
//! family `location` of ztcl::wasm::host. Build it with
//! `cargo build --release --target wasm32-unknown-unknown`, then run
//! `ztcl --allow package,file,channels,event,location --fake-device host.tcl`.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

#[link(wasm_import_module = "tk")]
extern "C" {
    fn log(ptr: *const u8, len: usize);
}

fn say(text: &str) {
    unsafe { log(text.as_ptr(), text.len()) }
}

#[link(wasm_import_module = "location")]
extern "C" {
    fn get(accuracy: i32, timeout_ms: u32, cb: i32) -> i32;
    fn event_f64(key: *const u8, len: usize) -> f64;
    fn event_str(key: *const u8, len: usize, buf: *mut u8, cap: usize) -> i32;
}

const FIX: i32 = 1;

fn number(key: &str) -> f64 {
    unsafe { event_f64(key.as_ptr(), key.len()) }
}

fn text(key: &str) -> String {
    let mut buf = [0u8; 64];
    let n = unsafe { event_str(key.as_ptr(), key.len(), buf.as_mut_ptr(), buf.len()) };
    if n < 0 {
        return String::new();
    }
    String::from_utf8_lossy(&buf[..(n as usize).min(buf.len())]).into_owned()
}

#[no_mangle]
pub extern "C" fn app_init() {
    // accuracy: best = 0; at most 10 s. The OS asks for the permission.
    unsafe { get(0, 10_000, FIX) };
}

#[no_mangle]
pub extern "C" fn app_event(cb: i32) {
    if cb != FIX {
        return;
    }
    let lat = number("latitude");
    if lat.is_nan() {
        say(&format!("no position: {}", text("error")));
    } else {
        say(&format!("at {lat}, {}, within {} m", number("longitude"), number("accuracy")));
    }
}
