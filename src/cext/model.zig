//! The model of the slots of the Tcl C API that the adapter `tclSlot`
//! (`wrap.zig`) makes from core functions: one entry for each slot, with
//! the core function, the doc text, and the name of the slot.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const model = @import("../model.zig");
const scalar = @import("../scalar.zig");
const ucd = @import("../ucd.zig");
const stringcmd = @import("../stringcmd.zig");
const obj = @import("obj.zig");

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

pub const num_utf_chars = model.Fn(obj.charCountSize, .{ .doc = "The count of characters of modified UTF-8 text.", .tcl_c = "Tcl_NumUtfChars", .tcl_c_len = true });

fn match(s: []const u8, pattern: []const u8) bool {
    return stringcmd.globMatch(pattern, s, false);
}
fn caseMatch(s: []const u8, pattern: []const u8, nocase: bool) bool {
    return stringcmd.globMatch(pattern, s, nocase);
}
pub const string_match = model.Fn(match, .{ .doc = "The glob match of `string match`.", .tcl_c = "Tcl_StringMatch" });
pub const string_case_match = model.Fn(caseMatch, .{ .doc = "The glob match of `string match`, with no case when `nocase`.", .tcl_c = "Tcl_StringCaseMatch" });

// The case maps and the classes of characters.
pub const to_lower = model.Fn(ucd.toLower, .{ .doc = "The lowercase of a character.", .tcl_c = "Tcl_UniCharToLower" });
pub const to_upper = model.Fn(ucd.toUpper, .{ .doc = "The uppercase of a character.", .tcl_c = "Tcl_UniCharToUpper" });
pub const to_title = model.Fn(ucd.toTitle, .{ .doc = "The titlecase of a character.", .tcl_c = "Tcl_UniCharToTitle" });
pub const is_alnum = model.Fn(ucd.isAlnum, .{ .doc = "True for a letter or a digit.", .tcl_c = "Tcl_UniCharIsAlnum" });
pub const is_alpha = model.Fn(ucd.isAlpha, .{ .doc = "True for a letter.", .tcl_c = "Tcl_UniCharIsAlpha" });
pub const is_digit = model.Fn(ucd.isDigit, .{ .doc = "True for a decimal digit.", .tcl_c = "Tcl_UniCharIsDigit" });
pub const is_lower = model.Fn(ucd.isLower, .{ .doc = "True for a lowercase letter.", .tcl_c = "Tcl_UniCharIsLower" });
pub const is_upper = model.Fn(ucd.isUpper, .{ .doc = "True for an uppercase letter.", .tcl_c = "Tcl_UniCharIsUpper" });
pub const is_space = model.Fn(ucd.isSpace, .{ .doc = "True for a space character of Tcl.", .tcl_c = "Tcl_UniCharIsSpace" });
pub const is_word_char = model.Fn(ucd.isWordChar, .{ .doc = "True for a letter, a digit, or a connector.", .tcl_c = "Tcl_UniCharIsWordChar" });
pub const is_control = model.Fn(ucd.isControl, .{ .doc = "True for a control or format character.", .tcl_c = "Tcl_UniCharIsControl" });
pub const is_graph = model.Fn(ucd.isGraph, .{ .doc = "True for a visible character.", .tcl_c = "Tcl_UniCharIsGraph" });
pub const is_print = model.Fn(ucd.isPrint, .{ .doc = "True for a visible character or a space.", .tcl_c = "Tcl_UniCharIsPrint" });
pub const is_punct = model.Fn(ucd.isPunct, .{ .doc = "True for a punctuation character.", .tcl_c = "Tcl_UniCharIsPunct" });
