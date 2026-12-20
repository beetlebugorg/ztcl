//! The root of `zig build wasm-bench`: the program is in
//! `wasmrt/bench.zig`. The root is in `src/` so that the engine can import
//! the JIT of `src/jit/`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

pub const main = @import("wasmrt/bench.zig").main;
