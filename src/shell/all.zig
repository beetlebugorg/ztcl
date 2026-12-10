//! The tests of the interactive shell of the `ztcl` program. `zig build test`
//! runs them with the tests of the interpreter.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

test {
    _ = @import("text.zig");
    _ = @import("keys.zig");
    _ = @import("history.zig");
    _ = @import("editor.zig");
    _ = @import("highlight.zig");
    _ = @import("render.zig");
    _ = @import("reftable.zig");
    _ = @import("usage.zig");
}
