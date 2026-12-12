//! The rows of `zig build api-dump` for the surfaces of the core: each
//! export of the C API of `ztcl::speech` (`speech/capi.zig`), each slot
//! of the Tcl C API that `tclSlot` makes (`cext/model.zig`) at the level
//! of `-Dtcl-api`, and each Tcl command that `tclCommand` makes. The C
//! API of ztcl (`capi.zig`) writes its own rows before these.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const builtin = @import("builtin");
const options = @import("build_options");
const tclcommand = @import("../tclcommand.zig");

/// The Zig signature of a core function for the table.
pub const signature = @import("../model.zig").signature;

const has_speech = @hasDecl(options, "mod_speech") and options.mod_speech and options.mod_tensor and !builtin.cpu.arch.isWasm();

/// Writes the rows of the speech API, the slots, and the commands.
pub fn write(w: *std.Io.Writer) !void {
    if (has_speech) try @import("../speech/capi.zig").dump(w);
    try @import("../cext/wrap.zig").dump(w, @import("../cext/model.zig"), "cext.model");
    if (has_speech) try tclcommand.dump(w, @import("../speech/cmd.zig").entries, "speech.cmd.entries");
}

test "the dump has the speech API, the slots, and the commands" {
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try write(&out.writer);
    const t = out.written();
    try std.testing.expect(std.mem.indexOf(u8, t, "tclslot\tTcl_GetWideIntFromObj\tint Tcl_GetWideIntFromObj(Tcl_Interp *, Tcl_Obj *, Tcl_WideInt *)\tcext.model.get_wide_int: ") != null);
    if (has_speech) try std.testing.expect(std.mem.indexOf(u8, t, "speech\tztcl_speech_close\tvoid ztcl_speech_close(ztcl_speech *)\t") != null);
    if (has_speech) try std.testing.expect(std.mem.indexOf(u8, t, "tclcommand\tztcl::speech::_digest\tztcl::speech::_digest path\tspeech.cmd.entries.digest: ") != null);
}
