//! The JIT tier of the wasm engine: the backend of the target, and the
//! runtime that each backend shares (`jit_rt.zig`). The callers
//! (`exec.zig`, `cmd.zig`, `module.zig`) use this file only.
//!
//! x86-64 Linux and Windows have `jit_x64.zig`, and arm64 macOS and Linux
//! `jit_a64.zig`. Elsewhere, such as iOS, which forbids code made at run
//! time, `supported` is false and the engine interprets.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const builtin = @import("builtin");
const rt = @import("jit_rt.zig");
const backend = if (builtin.cpu.arch == .aarch64) @import("jit_a64.zig") else @import("jit_x64.zig");

pub const supported = backend.supported;
/// True when the code of the backend asks the store for more compute units
/// (`Store.more_units`) when its count is used.
pub const asks_for_units = backend.asks_for_units;
pub const Code = rt.Code;
pub const compile = backend.compile;
pub const run = rt.run;
pub const lock = rt.lock;
pub const unlock = rt.unlock;
pub const freeCode = rt.freeCode;
pub const fits = rt.fits;

/// The machine code of the last compile, for `wasm-bench -dump`.
pub fn lastCode() []const u8 {
    return backend.last_code;
}
