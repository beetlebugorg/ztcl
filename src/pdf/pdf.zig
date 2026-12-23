//! The PDF module (docs/dev/pdf.md): the reader of PDF files, with no
//! Tcl. `src/pdf/cmd.zig` has the commands of `ztcl::pdf` that use it.
//!
//! The build compiles this module with the runtime safety checks on in
//! each mode: ReleaseSafe where the program is ReleaseFast or
//! ReleaseSmall (`build.zig`, `pdfModules`), as the input is untrusted.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

pub const obj = @import("obj.zig");
pub const lex = @import("lex.zig");
pub const parse = @import("parse.zig");
pub const filter = @import("filter.zig");
pub const doc = @import("doc.zig");
pub const crypt = @import("crypt.zig");
pub const text = @import("text.zig");
pub const cmap = @import("cmap.zig");
pub const content = @import("content.zig");
pub const fonts = @import("fonts.zig");
pub const extract = @import("extract.zig");
pub const display = @import("display.zig");
pub const glyph = @import("glyph.zig");
pub const pen = @import("pen.zig");
pub const cff = @import("cff.zig");
pub const cff_subset = @import("cff_subset.zig");
const type1 = @import("type1.zig");
pub const pdfa = @import("pdfa.zig");
const icc = @import("icc.zig");
pub const labels = @import("labels.zig");
pub const write = @import("write.zig");
pub const edit = @import("edit.zig");
pub const annot = @import("annot.zig");

pub const Object = obj.Object;
pub const Dict = obj.Dict;
pub const Ref = obj.Ref;
pub const Document = doc.Document;

test {
    _ = obj;
    _ = lex;
    _ = parse;
    _ = filter;
    _ = doc;
    _ = crypt;
    _ = text;
    _ = cmap;
    _ = content;
    _ = fonts;
    _ = extract;
    _ = display;
    _ = pen;
    _ = glyph;
    _ = cff;
    _ = cff_subset;
    _ = type1;
    _ = pdfa;
    _ = icc;
    _ = @import("function.zig");
    _ = @import("shading.zig");
    _ = @import("optional.zig");
    _ = write;
    _ = edit;
    _ = labels;
    _ = @import("fuzz.zig");
    _ = annot;
}
