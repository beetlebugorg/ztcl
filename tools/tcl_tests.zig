//! The program of the Tcl unit tests: it calls the test host of
//! `src/testhost.zig`, which runs the files of `tests/unit/`.
//!
//! SPDX-License-Identifier: BSD-2-Clause

pub fn main(init: @import("std").process.Init) !void {
    return @import("ztcl").testhost.main(init);
}
