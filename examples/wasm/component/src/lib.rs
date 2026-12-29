//! The component example of docs/modules/wasm.md in Rust. Build it with
//! `cargo build --release --target wasm32-unknown-unknown` and
//! `wasm-tools component new target/wasm32-unknown-unknown/release/component_plugin.wasm -o rust.wasm`,
//! then run `ztcl --allow file,channels --tclsh host.tcl rust.wasm`.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

wit_bindgen::generate!({ world: "plugin", path: "plugin.wit" });

struct Plugin;

impl Guest for Plugin {
    fn look(news: String, old: Vec<Reading>) -> Result<Answer, String> {
        if news.is_empty() {
            return Err("no news".into());
        }
        log(&format!("{} readings", old.len()));
        if old.is_empty() {
            return Ok(Answer::Nothing);
        }
        let warmer = |r: Reading| Reading { name: format!("{news} {}", r.name), value: r.value + 1.0 };
        Ok(Answer::Show(old.into_iter().map(warmer).collect()))
    }
}

export!(Plugin);
