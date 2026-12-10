//! The root of the stubs library of C packages in WebAssembly
//! (`src/cext/wasm_stubs.zig`). The root is in `src/`, so the files of
//! the library can import `src/value.zig`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

pub const wasm_stubs = @import("cext/wasm_stubs.zig");

comptime {
    _ = wasm_stubs;
}

test {
    _ = wasm_stubs;
    _ = @import("cext/obj.zig");
    _ = @import("cext/host.zig");
    _ = @import("cext/hash.zig");
    _ = @import("cext/va.zig");
    _ = @import("cext/threads.zig");
    _ = @import("cext/dl.zig");
    _ = @import("cext/encoding.zig");
    if (@import("builtin").os.tag == .windows) _ = @import("cext/pthread_windows.zig");
}
