// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause
// Gives the folder of libztcl-speech to the linker: ZTCL_LIB_DIR, as from
// `zig build libspeech` (zig-out/lib).
fn main() {
    println!("cargo:rerun-if-env-changed=ZTCL_LIB_DIR");
    if let Ok(dir) = std::env::var("ZTCL_LIB_DIR") {
        println!("cargo:rustc-link-search=native={dir}");
        println!("cargo:rustc-link-arg=-Wl,-rpath,{dir}");
    }
    println!("cargo:rustc-link-lib=dylib=ztcl-speech");
}
