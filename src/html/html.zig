//! The HTML parser: the HTML Living Standard, 13.2 "Parsing HTML
//! documents" and 13.3 "Serializing HTML fragments" (ztcl#2112,
//! docs/references/html.md). This file is the root of the Zig module
//! `html` of build.zig, which imports only std and `bytescan`, so
//! `zig build html-test` builds and tests it with no build of ztcl. It
//! has the tokenizer with its table of named character references, the
//! tree, the tree builder, and the serializer. The command `ztcl::html`
//! is in cmd.zig, a file of the interpreter, which imports this module.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

pub const tokenizer = @import("tokenizer.zig");
pub const entities = @import("entities.zig");
pub const tree = @import("tree.zig");
pub const builder = @import("builder.zig");
pub const serialize = @import("serialize.zig");
pub const Tokenizer = tokenizer.Tokenizer;
pub const Token = tokenizer.Token;

test {
    _ = tokenizer;
    _ = entities;
    _ = @import("tokenizer_tests.zig");
    _ = tree;
    _ = builder;
    _ = @import("stack.zig");
    _ = @import("select.zig");
    _ = serialize;
}
