//! The PDF module (docs/dev/pdf.md): the reader of PDF files, with no
//! Tcl. `src/pdf/cmd.zig` has the commands of `ztcl::pdf` that use it.
//!
//! The build compiles this module with the runtime safety checks on in
//! each mode: ReleaseSafe where the program is ReleaseFast or
//! ReleaseSmall (`build.zig`, `pdfModules`), as the input is untrusted.
//!
//! SPDX-License-Identifier: BSD-2-Clause

pub const obj = @import("obj.zig");
pub const lex = @import("lex.zig");
pub const parse = @import("parse.zig");
pub const filter = @import("filter.zig");
pub const doc = @import("doc.zig");
pub const crypt = @import("crypt.zig");
pub const text = @import("text.zig");
pub const labels = @import("labels.zig");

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
    _ = labels;
    _ = @import("fuzz.zig");
}
