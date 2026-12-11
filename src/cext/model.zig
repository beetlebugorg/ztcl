//! The model of the slots of the Tcl C API that the adapter `tclSlot`
//! (`wrap.zig`) makes from core functions: one entry for each slot, with
//! the core function, the doc text, and the name of the slot.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const model = @import("../model.zig");
const scalar = @import("../scalar.zig");

pub const get_wide_int = model.Fn(scalar.wideOf, .{
    .doc = "The wide integer of a value.",
    .tcl_c = "Tcl_GetWideIntFromObj",
    .errors = scalar.message,
});

pub const get_int = model.Fn(scalar.intOf, .{
    .doc = "The C int of a value, with the low 32 bits of an unsigned int.",
    .tcl_c = "Tcl_GetIntFromObj",
    .errors = scalar.message,
});

pub const get_double = model.Fn(scalar.doubleOf, .{
    .doc = "The double of a value.",
    .tcl_c = "Tcl_GetDoubleFromObj",
    .errors = scalar.message,
});

pub const get_boolean = model.Fn(scalar.truthOf, .{
    .doc = "The truth of a number or a boolean word.",
    .tcl_c = "Tcl_GetBooleanFromObj",
    .errors = scalar.message,
});

pub const get_int_for_index = model.Fn(scalar.indexOf, .{
    .doc = "The place of an index word in a sequence whose last place is `end`.",
    .tcl_c = "Tcl_GetIntForIndex",
    .errors = scalar.message,
});
