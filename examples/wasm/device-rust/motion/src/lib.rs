//! The motion sensors: the example of docs/modules/wasm-device.md, with the import
//! family `motion` of ztcl::wasm::host. Build it with
//! `cargo build --release --target wasm32-unknown-unknown`, then run
//! `ztcl --allow package,file,channels,event,sensors --fake-device host.tcl`.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

#[link(wasm_import_module = "tk")]
extern "C" {
    fn log(ptr: *const u8, len: usize);
}

fn say(text: &str) {
    unsafe { log(text.as_ptr(), text.len()) }
}

#[link(wasm_import_module = "motion")]
extern "C" {
    fn has(kind: i32) -> i32;
    fn watch(kind: i32, interval_ms: u32, cb: i32) -> i32;
    fn cancel(h: i32) -> i32;
    fn event_f64(key: *const u8, len: usize) -> f64;
}

// kind: accelerometer = 0, gyroscope = 1, rotation = 2, heading = 3
const HEADING: i32 = 3;
static mut WATCH: i32 = 0;
static mut COUNT: i32 = 0;

#[no_mangle]
pub extern "C" fn app_init() {
    if unsafe { has(HEADING) } != 1 {
        say("no compass");
        return;
    }
    unsafe { WATCH = watch(HEADING, 100, 1) };
}

#[no_mangle]
pub extern "C" fn app_event(_cb: i32) {
    let key = "magnetic";
    let deg = unsafe { event_f64(key.as_ptr(), key.len()) };
    say(&format!("heading {deg}°"));
    unsafe {
        COUNT += 1;
        if COUNT == 3 {
            cancel(WATCH);
        }
    }
}
