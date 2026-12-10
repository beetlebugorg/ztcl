//! The root of `zig build wasm-fuzz`, the differential fuzzer of the wasm
//! JIT in `wasmrt/fuzz.zig`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

pub const main = @import("wasmrt/fuzz.zig").main;
