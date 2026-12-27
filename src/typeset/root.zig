//! The typesetter: the modules of `src/typeset/`, for the commands and
//! the tests.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

pub const ttf = @import("ttf.zig");
pub const font = @import("font.zig");
pub const subset = @import("subset.zig");
pub const vary = @import("vary.zig");
pub const pdf = @import("pdf.zig");
pub const hyph = @import("hyph.zig");
pub const knuth = @import("knuth.zig");
pub const md = @import("md.zig");
pub const layout = @import("layout.zig");
pub const para = @import("para.zig");

test {
    _ = hyph;
    _ = knuth;
    _ = md;
    _ = para;
    _ = vary;
    _ = @import("book_tests.zig");
    _ = @import("font_tests.zig");
    _ = @import("svg.zig");
    _ = @import("epub.zig");
    _ = @import("pathdata.zig");
    _ = @import("cmd.zig");
    _ = @import("cmd_tests.zig");
    _ = @import("cff_tests.zig");
    _ = @import("pdfa_tests.zig");
    _ = @import("../pdf/cmd.zig");
}
