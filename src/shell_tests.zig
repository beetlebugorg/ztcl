//! The root of the tests of the shell (`zig build test-shell`): the files
//! of src/shell/, from src/ so that they can import src/tui/.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
test {
    _ = @import("shell/all.zig");
}
