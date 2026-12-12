//! An entry of an API model: one core function, its doc text, and its
//! name on each surface. The adapters of the surfaces (`cext/wrap.zig`
//! for the slots of the Tcl C API) make the exports from the entry, at
//! compile time. The doc text is a string of the entry, because
//! `@typeInfo` gives no doc comments. See docs/dev/api-layers.md.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

/// The entry of the core function `f`. `o` has `doc`, the name of each
/// surface (`tcl_c`: a slot of the Tcl C API; `tcl`: the words of a Tcl
/// command for its usage message, with `args`, the names of the
/// arguments; `tcl_c_len`: each text argument of the slot is a pointer
/// and a `Tcl_Size`), and, when `f` can fail,
/// `errors`: the message function `fn (E, []const u8) Message` of the
/// error set of `f`, which gets the text of the first argument.
pub fn Fn(comptime f: anytype, comptime o: anytype) type {
    return struct {
        pub const func = f;
        pub const doc: []const u8 = o.doc;
        pub const tcl_c: []const u8 = if (@hasField(@TypeOf(o), "tcl_c")) o.tcl_c else "";
        pub const tcl_c_len: bool = if (@hasField(@TypeOf(o), "tcl_c_len")) o.tcl_c_len else false;
        pub const tcl: []const u8 = if (@hasField(@TypeOf(o), "tcl")) o.tcl else "";
        pub const args: []const []const u8 = if (@hasField(@TypeOf(o), "args")) o.args else &.{};
        pub const errors = if (@hasField(@TypeOf(o), "errors")) o.errors else {};
    };
}

/// The Zig signature of the function type `F` for a table, such as
/// `fn ([]const u8) !*Model`. An error set shows as `!` alone, because
/// the name of an inferred error set is long.
pub fn signature(comptime F: type) []const u8 {
    comptime {
        const info = @typeInfo(F).@"fn";
        var s: []const u8 = "fn (";
        for (info.param_types, 0..) |p, i| s = s ++ (if (i == 0) "" else ", ") ++ @typeName(p.?);
        const R = info.return_type.?;
        return s ++ ") " ++ switch (@typeInfo(R)) {
            .error_union => |e| "!" ++ @typeName(e.payload),
            else => @typeName(R),
        };
    }
}
