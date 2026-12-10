//! A sound: the example of docs/modules/wasm-device.md, with the import
//! family `audio` of ztcl::wasm::host. Build it with
//! `cargo build --release --target wasm32-unknown-unknown`, then run
//! `ztcl --allow package,file,channels,event,audio --fake-device host.tcl`.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

#[link(wasm_import_module = "tk")]
extern "C" {
    fn log(ptr: *const u8, len: usize);
}

fn say(text: &str) {
    unsafe { log(text.as_ptr(), text.len()) }
}

#[link(wasm_import_module = "audio")]
extern "C" {
    fn set_session(session: i32) -> i32;
    fn play(data: *const u8, len: usize, volume: f64, plays: u32, cb: i32) -> i32;
    fn event_str(key: *const u8, len: usize, buf: *mut u8, cap: usize) -> i32;
}

// A WAV file of the crate, in the module.
static DING: &[u8] = include_bytes!("ding.wav");

#[no_mangle]
pub extern "C" fn app_init() {
    // session: ambient = 0, playback = 1, solo = 2
    unsafe { set_session(0) };
    let h = unsafe { play(DING.as_ptr(), DING.len(), 0.8, 1, 1) };
    if h < 0 {
        say("the sound did not play");
    }
}

#[no_mangle]
pub extern "C" fn app_event(_cb: i32) {
    let key = "status";
    let mut buf = [0u8; 16];
    let n = unsafe { event_str(key.as_ptr(), key.len(), buf.as_mut_ptr(), buf.len()) };
    if n > 0 {
        say(&format!("the sound ended: {}", String::from_utf8_lossy(&buf[..n as usize])));
    }
}
