//! The battery: the example of docs/modules/wasm-device.md, with the import
//! family `info` of ztcl::wasm::host. Build it with
//! `cargo build --release --target wasm32-unknown-unknown`, then run
//! `ztcl --allow package,file,channels,event,device --fake-device host.tcl`.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

#[link(wasm_import_module = "tk")]
extern "C" {
    fn log(ptr: *const u8, len: usize);
}

fn say(text: &str) {
    unsafe { log(text.as_ptr(), text.len()) }
}

#[link(wasm_import_module = "info")]
extern "C" {
    fn battery_level() -> i32;
    fn watch(what: i32, cb: i32) -> i32;
    fn event_f64(key: *const u8, len: usize) -> f64;
}

const BATTERY: i32 = 1;

#[no_mangle]
pub extern "C" fn app_init() {
    let level = unsafe { battery_level() };
    if level < 0 {
        say("no battery level");
        return;
    }
    say(&format!("now {level} %"));
    // watched: battery = 0, network = 1
    unsafe { watch(0, BATTERY) };
}

#[no_mangle]
pub extern "C" fn app_event(cb: i32) {
    if cb == BATTERY {
        let key = "level";
        let level = unsafe { event_f64(key.as_ptr(), key.len()) };
        say(&format!("changed to {level} %"));
    }
}
