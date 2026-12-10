//! The root of libztcl-speech: the C ABI of the speech core
//! (`speech/capi.zig`), with no interpreter in the library.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
comptime {
    _ = @import("speech/capi.zig");
}
