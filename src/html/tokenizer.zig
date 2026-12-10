//! The tokenizer of the HTML parser: the state machine of the HTML
//! Living Standard, 13.2.5 "Tokenization", with the preprocessing of the
//! input stream of 13.2.3.5.
//!
//! The input is the UTF-8 of a Tcl string. `prepare` turns each CR LF
//! and each CR into LF, and each byte that is not UTF-8 into U+FFFD, so
//! the machine reads a text with no CR. A lone surrogate in the WTF-8 form
//! (ED A0..BF xx) stays a code point, as in the input stream of the spec.
//!
//! `next` runs the machine until it emits a token other than a character,
//! and gives the characters before it first, as one token. The tree
//! builder reads one token at a time, so it can switch the state of the
//! tokenizer after a start tag (`state`) before the next token, and it
//! answers the question of the markup declaration open state ("is there
//! an adjusted current node that is not an HTML element?") through
//! `foreign`. The text of a token stays valid until the next call.
//!
//! Each state of the spec is one case of the `switch` of `run`, in the
//! order of the spec, with its section number. "Reconsume" moves `pos`
//! back over the current input character. The character reference states
//! (13.2.5.77 to 84) use the temporary buffer and the return state as the
//! spec says. The named reference state looks up the longest name with
//! `entities.longest`.
//!
//! Each parse error has its code of 13.2.2 and the byte offset of the
//! character where the spec raises it. The errors of the input stream
//! (surrogates, noncharacters, and controls) come when a character is
//! consumed the first time: a character that is reconsumed gives no
//! second error.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;
const entities = @import("entities.zig");
const bytescan = @import("bytescan");
const Set = bytescan.Set;

pub const State = enum(u8) {
    data,
    rcdata,
    rawtext,
    script_data,
    plaintext,
    tag_open,
    end_tag_open,
    tag_name,
    rcdata_lt,
    rcdata_end_tag_open,
    rcdata_end_tag_name,
    rawtext_lt,
    rawtext_end_tag_open,
    rawtext_end_tag_name,
    script_data_lt,
    script_data_end_tag_open,
    script_data_end_tag_name,
    script_data_escape_start,
    script_data_escape_start_dash,
    script_data_escaped,
    script_data_escaped_dash,
    script_data_escaped_dash_dash,
    script_data_escaped_lt,
    script_data_escaped_end_tag_open,
    script_data_escaped_end_tag_name,
    script_data_double_escape_start,
    script_data_double_escaped,
    script_data_double_escaped_dash,
    script_data_double_escaped_dash_dash,
    script_data_double_escaped_lt,
    script_data_double_escape_end,
    before_attribute_name,
    attribute_name,
    after_attribute_name,
    before_attribute_value,
    attribute_value_double,
    attribute_value_single,
    attribute_value_unquoted,
    after_attribute_value_quoted,
    self_closing_start_tag,
    bogus_comment,
    markup_declaration_open,
    comment_start,
    comment_start_dash,
    comment,
    comment_lt,
    comment_lt_bang,
    comment_lt_bang_dash,
    comment_lt_bang_dash_dash,
    comment_end_dash,
    comment_end,
    comment_end_bang,
    doctype,
    before_doctype_name,
    doctype_name,
    after_doctype_name,
    after_doctype_public_keyword,
    before_doctype_public_id,
    doctype_public_id_double,
    doctype_public_id_single,
    after_doctype_public_id,
    between_doctype_public_and_system_ids,
    after_doctype_system_keyword,
    before_doctype_system_id,
    doctype_system_id_double,
    doctype_system_id_single,
    after_doctype_system_id,
    bogus_doctype,
    cdata_section,
    cdata_section_bracket,
    cdata_section_end,
    pi_open,
    pi_target,
    after_pi_target,
    pi_data,
    pi_questionable,
    char_ref,
    named_char_ref,
    ambiguous_ampersand,
    numeric_char_ref,
    hex_char_ref_start,
    hex_char_ref,
    decimal_char_ref,
    numeric_char_ref_end,
};

comptime {
    // 13.2.5.1 to 13.2.5.84.
    std.debug.assert(@typeInfo(State).@"enum".field_names.len == 84);
}

/// The parse errors of 13.2.2 that the tokenizer raises. `code` gives the
/// name of the spec.
pub const ErrorCode = enum(u8) {
    abrupt_closing_of_empty_comment,
    abrupt_doctype_public_identifier,
    abrupt_doctype_system_identifier,
    absence_of_digits_in_numeric_character_reference,
    cdata_in_html_content,
    character_reference_outside_unicode_range,
    control_character_in_input_stream,
    control_character_reference,
    disallowed_processing_instruction_target,
    duplicate_attribute,
    end_tag_with_attributes,
    end_tag_with_trailing_solidus,
    eof_before_tag_name,
    eof_in_cdata,
    eof_in_comment,
    eof_in_doctype,
    eof_in_processing_instruction,
    eof_in_script_html_comment_like_text,
    eof_in_tag,
    incorrectly_closed_comment,
    incorrectly_opened_comment,
    invalid_character_sequence_after_doctype_name,
    invalid_first_character_of_processing_instruction_target,
    invalid_first_character_of_tag_name,
    invalid_processing_instruction_target,
    missing_attribute_value,
    missing_doctype_name,
    missing_doctype_public_identifier,
    missing_doctype_system_identifier,
    missing_end_tag_name,
    missing_quote_before_doctype_public_identifier,
    missing_quote_before_doctype_system_identifier,
    missing_semicolon_after_character_reference,
    missing_whitespace_after_doctype_public_keyword,
    missing_whitespace_after_doctype_system_keyword,
    missing_whitespace_before_doctype_name,
    missing_whitespace_between_attributes,
    missing_whitespace_between_doctype_public_and_system_identifiers,
    nested_comment,
    noncharacter_character_reference,
    noncharacter_in_input_stream,
    null_character_reference,
    surrogate_character_reference,
    surrogate_in_input_stream,
    unexpected_character_after_doctype_system_identifier,
    unexpected_character_in_attribute_name,
    unexpected_character_in_unquoted_attribute_value,
    unexpected_equals_sign_before_attribute_name,
    unexpected_null_character,
    unexpected_solidus_in_tag,
    unknown_named_character_reference,

    const names = blk: {
        @setEvalBranchQuota(10_000);
        const fields = @typeInfo(ErrorCode).@"enum".field_names;
        var out: [fields.len][]const u8 = undefined;
        for (fields, 0..) |f, i| {
            var buf: [f.len]u8 = undefined;
            for (f, 0..) |c, j| buf[j] = if (c == '_') '-' else c;
            const final = buf;
            out[i] = &final;
        }
        break :blk out;
    };

    /// The name of the error in the spec, such as `eof-in-tag`.
    pub fn code(e: ErrorCode) []const u8 {
        return names[@backingInt(e)];
    }
};

pub const ParseError = struct { code: ErrorCode, offset: usize };

pub const Attr = struct { name: []const u8, value: []const u8 };

pub const Tag = struct {
    name: []const u8,
    attrs: []const Attr,
    self_closing: bool,
};

pub const Doctype = struct {
    name: ?[]const u8,
    public_id: ?[]const u8,
    system_id: ?[]const u8,
    force_quirks: bool,
};

pub const Token = union(enum) {
    /// A run of characters, as UTF-8 (WTF-8 for a lone surrogate). It can
    /// hold U+0000: the tree builder handles it.
    character: []const u8,
    start_tag: Tag,
    end_tag: Tag,
    comment: []const u8,
    doctype: Doctype,
    pi: struct { target: []const u8, data: []const u8 },
    eof,
};

/// The input with each CR LF and CR as LF and each byte that is not
/// (WTF-)UTF-8 as U+FFFD: `input` itself when it has neither, else a new
/// buffer of `gpa`.
pub fn prepare(gpa: Allocator, input: []const u8) Allocator.Error![]const u8 {
    // The vector check of WTF-8 (`bytescan.wtf8End`) stops at a CR, and a
    // vector before an error; the character there goes one at a time.
    const cr = comptime Set.of("\r");
    var i: usize = 0;
    const clean = while (true) {
        i = bytescan.wtf8End(cr, input, i);
        if (i >= input.len) break true;
        if (input[i] == '\r') break false;
        const n = if (input[i] < 0x80) 1 else seqLen(input[i..]);
        if (n == 0) break false;
        i += n;
    };
    if (clean) return input;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.ensureTotalCapacity(gpa, input.len);
    // The text before the first change goes in as it is.
    out.appendSliceAssumeCapacity(input[0..i]);
    while (true) {
        const end = bytescan.wtf8End(cr, input, i);
        try out.appendSlice(gpa, input[i..end]);
        i = end;
        if (i >= input.len) break;
        if (input[i] == '\r') {
            try out.append(gpa, '\n');
            i += if (i + 1 < input.len and input[i + 1] == '\n') 2 else 1;
            continue;
        }
        const n = if (input[i] < 0x80) 1 else seqLen(input[i..]);
        if (n == 0) {
            try out.appendSlice(gpa, "\xef\xbf\xbd");
            i += 1;
        } else {
            try out.appendSlice(gpa, input[i .. i + n]);
            i += n;
        }
    }
    return out.toOwnedSlice(gpa);
}

/// The length of the UTF-8 sequence at the start of `s` (a lone surrogate
/// counts), or 0 when it is not one.
fn seqLen(s: []const u8) usize {
    const b = s[0];
    const n: usize = if (b >= 0xc2 and b <= 0xdf) 2 else if (b >= 0xe0 and b <= 0xef) 3 else if (b >= 0xf0 and b <= 0xf4) 4 else return 0;
    if (s.len < n) return 0;
    for (s[1..n]) |c| if (c & 0xc0 != 0x80) return 0;
    // Overlong forms and code points past U+10FFFF.
    if (b == 0xe0 and s[1] < 0xa0) return 0;
    if (b == 0xf0 and s[1] < 0x90) return 0;
    if (b == 0xf4 and s[1] > 0x8f) return 0;
    return n;
}

/// The bytes that end a run of plain text: the controls but tab, line
/// feed, and form feed, and the lead bytes of the characters past ASCII
/// that can have an error of the input stream. The input is UTF-8 (WTF-8)
/// after `prepare`, so the other bytes past ASCII stay in the run: C2
/// starts the C1 controls (U+0080 to U+009F), ED the surrogates, EF the
/// noncharacters U+FDD0 to U+FDEF, U+FFFE, and U+FFFF, and F0 to F4 those
/// of the other planes. A state adds the bytes of its own rules.
const plain_stop = Set.range(0, 0x1f).without(Set.of("\t\n\x0c")).with(Set.of("\x7f\xc2\xed\xef")).with(Set.range(0xf0, 0xff));

/// The end of the run of `src` from `from` with no byte of `stop` and no
/// character with an error of the input stream. At a lead byte of
/// `plain_stop` the run goes on over a character with no error.
fn runEnd(comptime stop: Set, src: []const u8, from: usize) usize {
    var i = from;
    while (true) {
        i = bytescan.find(stop, src, i);
        if (i >= src.len or src[i] < 0x80) return i;
        const n = seqLen(src[i..]);
        if (n == 0) return i;
        const c = decode(src[i..]);
        if (isSurrogate(c) or isNoncharacter(c) or isControl(c)) return i;
        i += n;
    }
}

fn decode(s: []const u8) u21 {
    const b = s[0];
    if (b < 0x80) return b;
    if (b < 0xe0) return (@as(u21, b & 0x1f) << 6) | (s[1] & 0x3f);
    if (b < 0xf0) return (@as(u21, b & 0x0f) << 12) | (@as(u21, s[1] & 0x3f) << 6) | (s[2] & 0x3f);
    return (@as(u21, b & 0x07) << 18) | (@as(u21, s[1] & 0x3f) << 12) | (@as(u21, s[2] & 0x3f) << 6) | (s[3] & 0x3f);
}

/// Writes the UTF-8 (WTF-8 for a surrogate) of `c` and gives its length.
pub fn encode(c: u21, out: *[4]u8) u3 {
    if (c < 0x80) {
        out[0] = @intCast(c);
        return 1;
    }
    if (c < 0x800) {
        out[0] = @intCast(0xc0 | (c >> 6));
        out[1] = @intCast(0x80 | (c & 0x3f));
        return 2;
    }
    if (c < 0x10000) {
        out[0] = @intCast(0xe0 | (c >> 12));
        out[1] = @intCast(0x80 | ((c >> 6) & 0x3f));
        out[2] = @intCast(0x80 | (c & 0x3f));
        return 3;
    }
    out[0] = @intCast(0xf0 | (c >> 18));
    out[1] = @intCast(0x80 | ((c >> 12) & 0x3f));
    out[2] = @intCast(0x80 | ((c >> 6) & 0x3f));
    out[3] = @intCast(0x80 | (c & 0x3f));
    return 4;
}

fn isNoncharacter(c: u21) bool {
    return (c >= 0xfdd0 and c <= 0xfdef) or (c & 0xfffe) == 0xfffe;
}

fn isSurrogate(c: u21) bool {
    return c >= 0xd800 and c <= 0xdfff;
}

/// A control of Infra: C0 or U+007F to U+009F.
fn isControl(c: u32) bool {
    return c <= 0x1f or (c >= 0x7f and c <= 0x9f);
}

fn isAsciiWhitespace(c: u32) bool {
    return c == 0x09 or c == 0x0a or c == 0x0c or c == 0x0d or c == 0x20;
}

fn isAlpha(c: u21) bool {
    return (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z');
}

fn isUpper(c: u21) bool {
    return c >= 'A' and c <= 'Z';
}

fn isDigit(c: u21) bool {
    return c >= '0' and c <= '9';
}

fn isAlnum(c: u21) bool {
    return isAlpha(c) or isDigit(c);
}

fn isHex(c: u21) bool {
    return isDigit(c) or (c >= 'a' and c <= 'f') or (c >= 'A' and c <= 'F');
}

fn lower(c: u21) u21 {
    return if (isUpper(c)) c + 0x20 else c;
}

/// 13.2.5.84: the code points of the C1 range that a numeric reference
/// gives as Windows-1252.
fn c1Replacement(c: u32) ?u21 {
    return switch (c) {
        0x80 => 0x20ac,
        0x82 => 0x201a,
        0x83 => 0x0192,
        0x84 => 0x201e,
        0x85 => 0x2026,
        0x86 => 0x2020,
        0x87 => 0x2021,
        0x88 => 0x02c6,
        0x89 => 0x2030,
        0x8a => 0x0160,
        0x8b => 0x2039,
        0x8c => 0x0152,
        0x8e => 0x017d,
        0x91 => 0x2018,
        0x92 => 0x2019,
        0x93 => 0x201c,
        0x94 => 0x201d,
        0x95 => 0x2022,
        0x96 => 0x2013,
        0x97 => 0x2014,
        0x98 => 0x02dc,
        0x99 => 0x2122,
        0x9a => 0x0161,
        0x9b => 0x203a,
        0x9c => 0x0153,
        0x9e => 0x017e,
        0x9f => 0x0178,
        else => null,
    };
}

/// The tag size at which `leaveAttrName` uses the hash set.
const attr_set_min = 16;

/// Hashes the attributes of `attr_set` by their names in `attr_bytes`.
const AttrContext = struct {
    t: *const Tokenizer,

    pub fn hash(c: AttrContext, i: u32) u64 {
        return std.hash.Wyhash.hash(0, c.t.attrName(i));
    }
    pub fn eql(c: AttrContext, a: u32, b: u32) bool {
        return std.mem.eql(u8, c.t.attrName(a), c.t.attrName(b));
    }
};

/// Looks up a name of `attr_set` before it has an index.
const NameAdapter = struct {
    t: *const Tokenizer,

    pub fn hash(_: NameAdapter, name: []const u8) u64 {
        return std.hash.Wyhash.hash(0, name);
    }
    pub fn eql(a: NameAdapter, name: []const u8, i: u32) bool {
        return std.mem.eql(u8, name, a.t.attrName(i));
    }
};

const RawAttr = struct {
    name_start: u32,
    name_end: u32,
    value_start: u32,
    value_end: u32,
    dropped: bool,
};

pub const Tokenizer = struct {
    gpa: Allocator,
    /// The prepared input (see `prepare`).
    src: []const u8,
    /// The offset after the current input character.
    pos: usize = 0,
    /// The bytes of the current input character: 0 at the end.
    cur_len: u3 = 0,
    /// The input up to this offset had its errors of the input stream.
    checked: usize = 0,
    state: State = .data,
    return_state: State = .data,

    /// The text of the characters emitted since the last token: a part
    /// of `src` from `text_start` to `text_end` while the characters are
    /// the input in order, else the bytes of `text`.
    text: std.ArrayList(u8) = .empty,
    text_start: usize = 0,
    text_end: usize = 0,
    text_owned: bool = false,
    /// The token after the text, once the machine emits it.
    queued: ?Token = null,
    at_eof: bool = false,

    /// The current tag token.
    is_end: bool = false,
    self_closing: bool = false,
    tag_name: std.ArrayList(u8) = .empty,
    attr_bytes: std.ArrayList(u8) = .empty,
    raw_attrs: std.ArrayList(RawAttr) = .empty,
    /// The indexes in `raw_attrs` of the names of the current tag, once it
    /// has `attr_set_min` attributes: the check of a duplicate is then one
    /// lookup, so a tag with many attributes takes linear time.
    attr_set: std.HashMapUnmanaged(u32, void, AttrContext, 80) = .empty,
    attrs: std.ArrayList(Attr) = .empty,
    /// The current comment, or the data of the current processing
    /// instruction.
    data: std.ArrayList(u8) = .empty,
    /// The current DOCTYPE token.
    dt_name: std.ArrayList(u8) = .empty,
    dt_public: std.ArrayList(u8) = .empty,
    dt_system: std.ArrayList(u8) = .empty,
    dt_has_name: bool = false,
    dt_has_public: bool = false,
    dt_has_system: bool = false,
    dt_quirks: bool = false,
    /// The target of the current processing instruction, and the offset
    /// of the character after it. An end of the input in the data of the
    /// instruction gives its error there, as html5lib-tests has it.
    pi_target: std.ArrayList(u8) = .empty,
    pi_end: usize = 0,
    temp: std.ArrayList(u8) = .empty,
    ref_code: u32 = 0,
    last_start_tag: std.ArrayList(u8) = .empty,
    has_last_start_tag: bool = false,

    errors: std.ArrayList(ParseError) = .empty,

    /// False: each character goes through `consume`, with no vector scan
    /// of a run. tools/fuzz/html-fuzz.zig compares the two forms.
    runs: bool = true,

    /// The question of 13.2.5.42 for `<![CDATA[`: true when there is an
    /// adjusted current node that is not an element in the HTML
    /// namespace. The tree builder sets it.
    foreign: ?*const fn (ctx: *anyopaque) bool = null,
    foreign_ctx: *anyopaque = undefined,

    pub fn init(gpa: Allocator, src: []const u8) Tokenizer {
        return .{ .gpa = gpa, .src = src };
    }

    pub fn deinit(t: *Tokenizer) void {
        const a = t.gpa;
        inline for (.{ &t.text, &t.tag_name, &t.attr_bytes, &t.data, &t.dt_name, &t.dt_public, &t.dt_system, &t.pi_target, &t.temp, &t.last_start_tag }) |l| l.deinit(a);
        t.raw_attrs.deinit(a);
        t.attr_set.deinit(a);
        t.attrs.deinit(a);
        t.errors.deinit(a);
    }

    /// Sets the last start tag, for the appropriate end tag of the
    /// RCDATA, RAWTEXT, and script data states.
    pub fn setLastStartTag(t: *Tokenizer, name: []const u8) Allocator.Error!void {
        t.last_start_tag.clearRetainingCapacity();
        try t.last_start_tag.appendSlice(t.gpa, name);
        t.has_last_start_tag = true;
    }

    /// The next token. After `.eof` each call gives `.eof` again.
    pub fn next(t: *Tokenizer) Allocator.Error!Token {
        t.text.clearRetainingCapacity();
        t.text_owned = false;
        t.text_start = 0;
        t.text_end = 0;
        if (t.queued) |q| {
            t.queued = null;
            return q;
        }
        if (t.at_eof) return .eof;
        try t.run();
        if (t.hasText()) return .{ .character = t.textSlice() };
        const q = t.queued.?;
        t.queued = null;
        return q;
    }

    fn hasText(t: *Tokenizer) bool {
        return if (t.text_owned) t.text.items.len > 0 else t.text_end > t.text_start;
    }

    fn textSlice(t: *Tokenizer) []const u8 {
        return if (t.text_owned) t.text.items else t.src[t.text_start..t.text_end];
    }

    // The input.

    /// Consumes the next input character, or gives null at the end.
    fn consume(t: *Tokenizer) ?u21 {
        if (t.pos >= t.src.len) {
            t.cur_len = 0;
            return null;
        }
        const b = t.src[t.pos];
        if (b < 0x80) {
            t.pos += 1;
            t.cur_len = 1;
            if (t.pos > t.checked) {
                t.checked = t.pos;
                if (b != 0 and isControl(b) and !isAsciiWhitespace(b)) t.errAt(.control_character_in_input_stream, t.pos - 1);
            }
            return b;
        }
        const n = seqLen(t.src[t.pos..]);
        const c = decode(t.src[t.pos..]);
        t.pos += n;
        t.cur_len = @intCast(n);
        if (t.pos > t.checked) {
            t.checked = t.pos;
            const at = t.pos - n;
            if (isSurrogate(c)) {
                t.errAt(.surrogate_in_input_stream, at);
            } else if (isNoncharacter(c)) {
                t.errAt(.noncharacter_in_input_stream, at);
            } else if (isControl(c)) {
                t.errAt(.control_character_in_input_stream, at);
            }
        }
        return c;
    }

    fn reconsume(t: *Tokenizer, s: State) void {
        t.pos -= t.cur_len;
        t.state = s;
    }

    /// Consumes `word` when the next characters are it, with the ASCII
    /// case ignored when `fold`.
    fn lookahead(t: *Tokenizer, word: []const u8, fold: bool) bool {
        if (t.src.len - t.pos < word.len) return false;
        const s = t.src[t.pos .. t.pos + word.len];
        const ok = if (fold) std.ascii.eqlIgnoreCase(s, word) else std.mem.eql(u8, s, word);
        if (!ok) return false;
        t.pos += word.len;
        t.cur_len = 1;
        if (t.pos > t.checked) t.checked = t.pos;
        return true;
    }

    // The errors.

    fn err(t: *Tokenizer, code: ErrorCode) void {
        t.errAt(code, t.pos - t.cur_len);
    }

    fn errAt(t: *Tokenizer, code: ErrorCode, offset: usize) void {
        t.errors.append(t.gpa, .{ .code = code, .offset = offset }) catch {};
    }

    // The characters.

    /// Emits the current input character as a character token.
    /// The end of the run at `pos` (`runEnd`), or `pos` with no `runs`.
    fn runTo(t: *Tokenizer, comptime stop: Set) usize {
        return if (t.runs) runEnd(stop, t.src, t.pos) else t.pos;
    }

    /// Appends the run of a tag name or an attribute name at `pos` to
    /// `list`, with the ASCII upper case letters in lower case.
    fn nameRun(t: *Tokenizer, comptime stop: Set, list: *std.ArrayList(u8)) Allocator.Error!void {
        const start = t.pos;
        t.pos = t.runTo(stop);
        if (t.pos == start) return;
        if (t.pos > t.checked) t.checked = t.pos;
        const at = list.items.len;
        try list.appendSlice(t.gpa, t.src[start..t.pos]);
        for (list.items[at..]) |*b| b.* = std.ascii.toLower(b.*);
    }

    /// Emits the run of characters at `pos` with no byte of `stop` and no
    /// error of the input stream, as one range.
    fn textRun(t: *Tokenizer, comptime stop: Set) Allocator.Error!void {
        const start = t.pos;
        t.pos = t.runTo(stop);
        if (t.pos > start) {
            if (t.pos > t.checked) t.checked = t.pos;
            try t.emitRange(start, t.pos);
        }
    }

    fn emitCur(t: *Tokenizer) Allocator.Error!void {
        try t.emitRange(t.pos - t.cur_len, t.pos);
    }

    /// Emits the characters of src[start..end] as character tokens.
    fn emitRange(t: *Tokenizer, start: usize, end: usize) Allocator.Error!void {
        if (!t.text_owned) {
            if (t.text_end == t.text_start) {
                t.text_start = start;
                t.text_end = end;
                return;
            }
            if (t.text_end == start) {
                t.text_end = end;
                return;
            }
            try t.ownText();
        }
        try t.text.appendSlice(t.gpa, t.src[start..end]);
    }

    fn ownText(t: *Tokenizer) Allocator.Error!void {
        try t.text.appendSlice(t.gpa, t.src[t.text_start..t.text_end]);
        t.text_owned = true;
    }

    fn emitStr(t: *Tokenizer, s: []const u8) Allocator.Error!void {
        if (!t.text_owned) try t.ownText();
        try t.text.appendSlice(t.gpa, s);
    }

    fn emitChar(t: *Tokenizer, c: u21) Allocator.Error!void {
        var buf: [4]u8 = undefined;
        const n = encode(c, &buf);
        try t.emitStr(buf[0..n]);
    }

    fn appendChar(t: *Tokenizer, list: *std.ArrayList(u8), c: u21) Allocator.Error!void {
        if (c < 0x80) return list.append(t.gpa, @intCast(c));
        var buf: [4]u8 = undefined;
        const n = encode(c, &buf);
        try list.appendSlice(t.gpa, buf[0..n]);
    }

    /// Appends the current input character, or U+FFFD for U+0000 with
    /// the error unexpected-null-character.
    fn appendCur(t: *Tokenizer, list: *std.ArrayList(u8), c: u21) Allocator.Error!void {
        if (c == 0) {
            t.err(.unexpected_null_character);
            return list.appendSlice(t.gpa, "\xef\xbf\xbd");
        }
        try list.appendSlice(t.gpa, t.src[t.pos - t.cur_len .. t.pos]);
    }

    // The tokens.

    fn emit(t: *Tokenizer, tok: Token) void {
        t.queued = tok;
    }

    fn emitEof(t: *Tokenizer) void {
        t.at_eof = true;
        t.queued = .eof;
    }

    fn newTag(t: *Tokenizer, end: bool) void {
        t.is_end = end;
        t.self_closing = false;
        t.tag_name.clearRetainingCapacity();
        t.attr_bytes.clearRetainingCapacity();
        t.raw_attrs.clearRetainingCapacity();
        t.attr_set.clearRetainingCapacity();
    }

    fn emitTag(t: *Tokenizer) Allocator.Error!void {
        t.closeAttr();
        t.attrs.clearRetainingCapacity();
        for (t.raw_attrs.items) |r| {
            if (r.dropped) continue;
            try t.attrs.append(t.gpa, .{
                .name = t.attr_bytes.items[r.name_start..r.name_end],
                .value = t.attr_bytes.items[r.value_start..r.value_end],
            });
        }
        const tag: Tag = .{ .name = t.tag_name.items, .attrs = t.attrs.items, .self_closing = t.self_closing };
        if (t.is_end) {
            if (t.attrs.items.len > 0) t.err(.end_tag_with_attributes);
            if (t.self_closing) t.err(.end_tag_with_trailing_solidus);
            t.emit(.{ .end_tag = tag });
        } else {
            try t.setLastStartTag(t.tag_name.items);
            t.emit(.{ .start_tag = tag });
        }
    }

    fn appropriate(t: *Tokenizer) bool {
        return t.is_end and t.has_last_start_tag and std.mem.eql(u8, t.tag_name.items, t.last_start_tag.items);
    }

    fn startAttr(t: *Tokenizer) Allocator.Error!void {
        t.closeAttr();
        const at: u32 = @intCast(t.attr_bytes.items.len);
        try t.raw_attrs.append(t.gpa, .{ .name_start = at, .name_end = at, .value_start = at, .value_end = at, .dropped = false });
    }

    /// Ends the value of the current attribute at the end of attr_bytes.
    fn closeAttr(t: *Tokenizer) void {
        if (t.raw_attrs.items.len == 0) return;
        const r = &t.raw_attrs.items[t.raw_attrs.items.len - 1];
        if (r.value_start == r.name_end) r.value_end = @intCast(t.attr_bytes.items.len);
    }

    /// The end of the name of the current attribute (13.2.5.33, "when the
    /// user agent leaves the attribute name state"): the value starts here,
    /// and a name that an earlier attribute has drops the attribute.
    fn leaveAttrName(t: *Tokenizer) Allocator.Error!void {
        const items = t.raw_attrs.items;
        const r = &items[items.len - 1];
        r.name_end = @intCast(t.attr_bytes.items.len);
        r.value_start = r.name_end;
        r.value_end = r.name_end;
        const name = t.attr_bytes.items[r.name_start..r.name_end];
        const last: u32 = @intCast(items.len - 1);
        if (last < attr_set_min) {
            for (items[0..last]) |o| {
                if (!o.dropped and std.mem.eql(u8, t.attr_bytes.items[o.name_start..o.name_end], name)) {
                    t.err(.duplicate_attribute);
                    r.dropped = true;
                    return;
                }
            }
            return;
        }
        const ctx: AttrContext = .{ .t = t };
        if (last == attr_set_min) {
            for (items[0..last], 0..) |o, i| {
                if (!o.dropped) try t.attr_set.putContext(t.gpa, @intCast(i), {}, ctx);
            }
        }
        const gop = try t.attr_set.getOrPutContextAdapted(t.gpa, name, NameAdapter{ .t = t }, ctx);
        if (gop.found_existing) {
            t.err(.duplicate_attribute);
            r.dropped = true;
        } else gop.key_ptr.* = last;
    }

    /// The name of attribute `i` of the current tag.
    fn attrName(t: *const Tokenizer, i: u32) []const u8 {
        const r = t.raw_attrs.items[i];
        return t.attr_bytes.items[r.name_start..r.name_end];
    }

    fn appendAttrValue(t: *Tokenizer, s: []const u8) Allocator.Error!void {
        try t.attr_bytes.appendSlice(t.gpa, s);
    }

    fn newComment(t: *Tokenizer) void {
        t.data.clearRetainingCapacity();
    }

    fn emitComment(t: *Tokenizer) void {
        t.emit(.{ .comment = t.data.items });
    }

    fn newDoctype(t: *Tokenizer) void {
        t.dt_name.clearRetainingCapacity();
        t.dt_public.clearRetainingCapacity();
        t.dt_system.clearRetainingCapacity();
        t.dt_has_name = false;
        t.dt_has_public = false;
        t.dt_has_system = false;
        t.dt_quirks = false;
    }

    fn emitDoctype(t: *Tokenizer) void {
        t.emit(.{ .doctype = .{
            .name = if (t.dt_has_name) t.dt_name.items else null,
            .public_id = if (t.dt_has_public) t.dt_public.items else null,
            .system_id = if (t.dt_has_system) t.dt_system.items else null,
            .force_quirks = t.dt_quirks,
        } });
    }

    /// "Convert the temporary buffer to a comment": `?` and the buffer.
    fn tempToComment(t: *Tokenizer) Allocator.Error!void {
        t.data.clearRetainingCapacity();
        try t.data.append(t.gpa, '?');
        try t.data.appendSlice(t.gpa, t.temp.items);
    }

    fn inAttr(t: *Tokenizer) bool {
        return switch (t.return_state) {
            .attribute_value_double, .attribute_value_single, .attribute_value_unquoted => true,
            else => false,
        };
    }

    /// 13.2.5.78 with the `&` before `pos`. The code points consumed as
    /// a character reference are the `&` and the name in the source, so
    /// a flush appends the source bytes, and a run of text stays a slice
    /// of the source.
    fn namedRef(t: *Tokenizer) Allocator.Error!void {
        const amp = t.pos - 1;
        t.state = t.return_state;
        const m = entities.longest(t.src[t.pos..]) orelse {
            try t.refOut(amp, t.pos, "&");
            t.state = .ambiguous_ampersand;
            return;
        };
        t.pos += m.len;
        t.cur_len = 1;
        if (t.pos > t.checked) t.checked = t.pos;
        const semi = t.src[t.pos - 1] == ';';
        const nxt: u8 = if (t.pos < t.src.len) t.src[t.pos] else 0;
        if (t.inAttr() and !semi and (nxt == '=' or isAlnum(nxt))) {
            try t.refOut(amp, t.pos, t.src[amp..t.pos]);
            return;
        }
        if (!semi) t.errAt(.missing_semicolon_after_character_reference, t.pos);
        if (t.inAttr()) try t.appendAttrValue(m.text) else try t.emitStr(m.text);
    }

    /// Flushes the source bytes `src[start..end]`, which are `s`: to the
    /// attribute value, or as text.
    fn refOut(t: *Tokenizer, start: usize, end: usize, s: []const u8) Allocator.Error!void {
        if (t.inAttr()) try t.appendAttrValue(s) else try t.emitRange(start, end);
    }

    /// "Flush code points consumed as a character reference".
    fn flushRef(t: *Tokenizer) Allocator.Error!void {
        if (t.inAttr()) {
            try t.appendAttrValue(t.temp.items);
        } else {
            try t.emitStr(t.temp.items);
        }
    }

    /// The anything-else case of the end tag name states of RCDATA,
    /// RAWTEXT, script data, and escaped script data: `</`, the temporary
    /// buffer, and a reconsume in `back`.
    fn notEndTag(t: *Tokenizer, back: State) Allocator.Error!void {
        try t.emitStr("</");
        try t.emitStr(t.temp.items);
        t.reconsume(back);
    }

    /// The end tag name states of 13.2.5.11, 14, 17, and 25.
    fn endTagName(t: *Tokenizer, back: State) Allocator.Error!void {
        const c = t.consume();
        if (c) |ch| switch (ch) {
            '\t', '\n', 0x0c, ' ' => if (t.appropriate()) {
                t.state = .before_attribute_name;
                return;
            },
            '/' => if (t.appropriate()) {
                t.state = .self_closing_start_tag;
                return;
            },
            '>' => if (t.appropriate()) {
                t.state = .data;
                try t.emitTag();
                return;
            },
            else => if (isAlpha(ch)) {
                try t.tag_name.append(t.gpa, @intCast(lower(ch)));
                try t.temp.append(t.gpa, @intCast(ch));
                return;
            },
        };
        try t.notEndTag(back);
    }

    /// Runs the machine until it emits a token other than a character.
    fn run(t: *Tokenizer) Allocator.Error!void {
        while (t.queued == null) {
            switch (t.state) {
                // 13.2.5.1
                .data => {
                    // The characters with no rule of their own, in one run.
                    try t.textRun(comptime plain_stop.with(Set.of("&<")));
                    const c = t.consume() orelse {
                        t.emitEof();
                        continue;
                    };
                    switch (c) {
                        '&' => {
                            t.return_state = .data;
                            t.state = .char_ref;
                        },
                        '<' => t.state = .tag_open,
                        0 => {
                            t.err(.unexpected_null_character);
                            try t.emitCur();
                        },
                        else => try t.emitCur(),
                    }
                },
                // 13.2.5.2
                .rcdata => {
                    try t.textRun(comptime plain_stop.with(Set.of("&<")));
                    const c = t.consume() orelse {
                        t.emitEof();
                        continue;
                    };
                    switch (c) {
                        '&' => {
                            t.return_state = .rcdata;
                            t.state = .char_ref;
                        },
                        '<' => t.state = .rcdata_lt,
                        0 => {
                            t.err(.unexpected_null_character);
                            try t.emitStr("\xef\xbf\xbd");
                        },
                        else => try t.emitCur(),
                    }
                },
                // 13.2.5.3, 13.2.5.4, 13.2.5.5
                .rawtext, .script_data, .plaintext => {
                    if (t.state == .plaintext) try t.textRun(plain_stop) else try t.textRun(comptime plain_stop.with(Set.of("<")));
                    const c = t.consume() orelse {
                        t.emitEof();
                        continue;
                    };
                    switch (c) {
                        '<' => switch (t.state) {
                            .rawtext => t.state = .rawtext_lt,
                            .script_data => t.state = .script_data_lt,
                            else => try t.emitCur(),
                        },
                        0 => {
                            t.err(.unexpected_null_character);
                            try t.emitStr("\xef\xbf\xbd");
                        },
                        else => try t.emitCur(),
                    }
                },
                // 13.2.5.6
                .tag_open => {
                    const c = t.consume();
                    if (c == null) {
                        t.err(.eof_before_tag_name);
                        try t.emitStr("<");
                        t.emitEof();
                    } else if (c.? == '!') {
                        t.state = .markup_declaration_open;
                    } else if (c.? == '/') {
                        t.state = .end_tag_open;
                    } else if (isAlpha(c.?)) {
                        t.newTag(false);
                        t.reconsume(.tag_name);
                    } else if (c.? == '?') {
                        t.temp.clearRetainingCapacity();
                        t.state = .pi_open;
                    } else {
                        t.err(.invalid_first_character_of_tag_name);
                        try t.emitStr("<");
                        t.reconsume(.data);
                    }
                },
                // 13.2.5.7
                .end_tag_open => {
                    const c = t.consume();
                    if (c == null) {
                        t.err(.eof_before_tag_name);
                        try t.emitStr("</");
                        t.emitEof();
                    } else if (isAlpha(c.?)) {
                        t.newTag(true);
                        t.reconsume(.tag_name);
                    } else if (c.? == '>') {
                        t.err(.missing_end_tag_name);
                        t.state = .data;
                    } else {
                        t.err(.invalid_first_character_of_tag_name);
                        t.newComment();
                        t.reconsume(.bogus_comment);
                    }
                },
                // 13.2.5.8
                .tag_name => {
                    try t.nameRun(comptime plain_stop.with(Set.of("\t\n\x0c />")), &t.tag_name);
                    const c = t.consume() orelse {
                        t.err(.eof_in_tag);
                        t.emitEof();
                        continue;
                    };
                    switch (c) {
                        '\t', '\n', 0x0c, ' ' => t.state = .before_attribute_name,
                        '/' => t.state = .self_closing_start_tag,
                        '>' => {
                            t.state = .data;
                            try t.emitTag();
                        },
                        else => if (isUpper(c)) {
                            try t.tag_name.append(t.gpa, @intCast(lower(c)));
                        } else {
                            try t.appendCur(&t.tag_name, c);
                        },
                    }
                },
                // 13.2.5.9, 13.2.5.12
                .rcdata_lt, .rawtext_lt => {
                    const back: State = if (t.state == .rcdata_lt) .rcdata else .rawtext;
                    const c = t.consume();
                    if (c != null and c.? == '/') {
                        t.temp.clearRetainingCapacity();
                        t.state = if (back == .rcdata) .rcdata_end_tag_open else .rawtext_end_tag_open;
                    } else {
                        try t.emitStr("<");
                        t.reconsume(back);
                    }
                },
                // 13.2.5.10, 13.2.5.13, 13.2.5.16
                .rcdata_end_tag_open, .rawtext_end_tag_open, .script_data_end_tag_open => {
                    const back: State, const name: State = switch (t.state) {
                        .rcdata_end_tag_open => .{ .rcdata, .rcdata_end_tag_name },
                        .rawtext_end_tag_open => .{ .rawtext, .rawtext_end_tag_name },
                        else => .{ .script_data, .script_data_end_tag_name },
                    };
                    const c = t.consume();
                    if (c != null and isAlpha(c.?)) {
                        t.newTag(true);
                        t.reconsume(name);
                    } else {
                        try t.emitStr("</");
                        t.reconsume(back);
                    }
                },
                // 13.2.5.11
                .rcdata_end_tag_name => try t.endTagName(.rcdata),
                // 13.2.5.14
                .rawtext_end_tag_name => try t.endTagName(.rawtext),
                // 13.2.5.15
                .script_data_lt => {
                    const c = t.consume();
                    if (c != null and c.? == '/') {
                        t.temp.clearRetainingCapacity();
                        t.state = .script_data_end_tag_open;
                    } else if (c != null and c.? == '!') {
                        t.state = .script_data_escape_start;
                        try t.emitStr("<!");
                    } else {
                        try t.emitStr("<");
                        t.reconsume(.script_data);
                    }
                },
                // 13.2.5.17
                .script_data_end_tag_name => try t.endTagName(.script_data),
                // 13.2.5.18, 13.2.5.19
                .script_data_escape_start, .script_data_escape_start_dash => {
                    const c = t.consume();
                    if (c != null and c.? == '-') {
                        t.state = if (t.state == .script_data_escape_start) .script_data_escape_start_dash else .script_data_escaped_dash_dash;
                        try t.emitStr("-");
                    } else {
                        t.reconsume(.script_data);
                    }
                },
                // 13.2.5.20
                .script_data_escaped => {
                    const c = t.consume() orelse {
                        t.err(.eof_in_script_html_comment_like_text);
                        t.emitEof();
                        continue;
                    };
                    switch (c) {
                        '-' => {
                            t.state = .script_data_escaped_dash;
                            try t.emitStr("-");
                        },
                        '<' => t.state = .script_data_escaped_lt,
                        0 => {
                            t.err(.unexpected_null_character);
                            try t.emitStr("\xef\xbf\xbd");
                        },
                        else => try t.emitCur(),
                    }
                },
                // 13.2.5.21, 13.2.5.22
                .script_data_escaped_dash, .script_data_escaped_dash_dash => {
                    const dash_dash = t.state == .script_data_escaped_dash_dash;
                    const c = t.consume() orelse {
                        t.err(.eof_in_script_html_comment_like_text);
                        t.emitEof();
                        continue;
                    };
                    switch (c) {
                        '-' => {
                            t.state = .script_data_escaped_dash_dash;
                            try t.emitStr("-");
                        },
                        '<' => t.state = .script_data_escaped_lt,
                        '>' => if (dash_dash) {
                            t.state = .script_data;
                            try t.emitStr(">");
                        } else {
                            t.state = .script_data_escaped;
                            try t.emitCur();
                        },
                        0 => {
                            t.err(.unexpected_null_character);
                            t.state = .script_data_escaped;
                            try t.emitStr("\xef\xbf\xbd");
                        },
                        else => {
                            t.state = .script_data_escaped;
                            try t.emitCur();
                        },
                    }
                },
                // 13.2.5.23
                .script_data_escaped_lt => {
                    const c = t.consume();
                    if (c != null and c.? == '/') {
                        t.temp.clearRetainingCapacity();
                        t.state = .script_data_escaped_end_tag_open;
                    } else if (c != null and isAlpha(c.?)) {
                        t.temp.clearRetainingCapacity();
                        try t.emitStr("<");
                        t.reconsume(.script_data_double_escape_start);
                    } else {
                        try t.emitStr("<");
                        t.reconsume(.script_data_escaped);
                    }
                },
                // 13.2.5.24
                .script_data_escaped_end_tag_open => {
                    const c = t.consume();
                    if (c != null and isAlpha(c.?)) {
                        t.newTag(true);
                        t.reconsume(.script_data_escaped_end_tag_name);
                    } else {
                        try t.emitStr("</");
                        t.reconsume(.script_data_escaped);
                    }
                },
                // 13.2.5.25
                .script_data_escaped_end_tag_name => try t.endTagName(.script_data_escaped),
                // 13.2.5.26, 13.2.5.31
                .script_data_double_escape_start, .script_data_double_escape_end => {
                    const start = t.state == .script_data_double_escape_start;
                    const c = t.consume();
                    const ch: u21 = c orelse 0x1fffff;
                    if (c != null and (ch == '\t' or ch == '\n' or ch == 0x0c or ch == ' ' or ch == '/' or ch == '>')) {
                        const is_script = std.mem.eql(u8, t.temp.items, "script");
                        t.state = if (is_script == start) .script_data_double_escaped else .script_data_escaped;
                        try t.emitCur();
                    } else if (c != null and isAlpha(ch)) {
                        try t.temp.append(t.gpa, @intCast(lower(ch)));
                        try t.emitCur();
                    } else {
                        t.reconsume(if (start) .script_data_escaped else .script_data_double_escaped);
                    }
                },
                // 13.2.5.27
                .script_data_double_escaped => {
                    const c = t.consume() orelse {
                        t.err(.eof_in_script_html_comment_like_text);
                        t.emitEof();
                        continue;
                    };
                    switch (c) {
                        '-' => {
                            t.state = .script_data_double_escaped_dash;
                            try t.emitStr("-");
                        },
                        '<' => {
                            t.state = .script_data_double_escaped_lt;
                            try t.emitStr("<");
                        },
                        0 => {
                            t.err(.unexpected_null_character);
                            try t.emitStr("\xef\xbf\xbd");
                        },
                        else => try t.emitCur(),
                    }
                },
                // 13.2.5.28, 13.2.5.29
                .script_data_double_escaped_dash, .script_data_double_escaped_dash_dash => {
                    const dash_dash = t.state == .script_data_double_escaped_dash_dash;
                    const c = t.consume() orelse {
                        t.err(.eof_in_script_html_comment_like_text);
                        t.emitEof();
                        continue;
                    };
                    switch (c) {
                        '-' => {
                            t.state = .script_data_double_escaped_dash_dash;
                            try t.emitStr("-");
                        },
                        '<' => {
                            t.state = .script_data_double_escaped_lt;
                            try t.emitStr("<");
                        },
                        '>' => if (dash_dash) {
                            t.state = .script_data;
                            try t.emitStr(">");
                        } else {
                            t.state = .script_data_double_escaped;
                            try t.emitCur();
                        },
                        0 => {
                            t.err(.unexpected_null_character);
                            t.state = .script_data_double_escaped;
                            try t.emitStr("\xef\xbf\xbd");
                        },
                        else => {
                            t.state = .script_data_double_escaped;
                            try t.emitCur();
                        },
                    }
                },
                // 13.2.5.30
                .script_data_double_escaped_lt => {
                    const c = t.consume();
                    if (c != null and c.? == '/') {
                        t.temp.clearRetainingCapacity();
                        t.state = .script_data_double_escape_end;
                        try t.emitStr("/");
                    } else {
                        t.reconsume(.script_data_double_escaped);
                    }
                },
                // 13.2.5.32
                .before_attribute_name => {
                    const c = t.consume();
                    if (c == null) {
                        t.reconsume(.after_attribute_name);
                        continue;
                    }
                    switch (c.?) {
                        '\t', '\n', 0x0c, ' ' => {},
                        '/', '>' => t.reconsume(.after_attribute_name),
                        '=' => {
                            t.err(.unexpected_equals_sign_before_attribute_name);
                            try t.startAttr();
                            try t.attr_bytes.append(t.gpa, '=');
                            t.state = .attribute_name;
                        },
                        else => {
                            try t.startAttr();
                            t.reconsume(.attribute_name);
                        },
                    }
                },
                // 13.2.5.33
                .attribute_name => {
                    try t.nameRun(comptime plain_stop.with(Set.of("\t\n\x0c />=\"'<")), &t.attr_bytes);
                    const c = t.consume();
                    if (c == null) {
                        try t.leaveAttrName();
                        t.reconsume(.after_attribute_name);
                        continue;
                    }
                    switch (c.?) {
                        '\t', '\n', 0x0c, ' ', '/', '>' => {
                            try t.leaveAttrName();
                            t.reconsume(.after_attribute_name);
                        },
                        '=' => {
                            try t.leaveAttrName();
                            t.state = .before_attribute_value;
                        },
                        '"', '\'', '<' => {
                            t.err(.unexpected_character_in_attribute_name);
                            try t.attr_bytes.append(t.gpa, @intCast(c.?));
                        },
                        else => if (isUpper(c.?)) {
                            try t.attr_bytes.append(t.gpa, @intCast(lower(c.?)));
                        } else {
                            try t.appendCur(&t.attr_bytes, c.?);
                        },
                    }
                },
                // 13.2.5.34
                .after_attribute_name => {
                    const c = t.consume() orelse {
                        t.err(.eof_in_tag);
                        t.emitEof();
                        continue;
                    };
                    switch (c) {
                        '\t', '\n', 0x0c, ' ' => {},
                        '/' => t.state = .self_closing_start_tag,
                        '=' => t.state = .before_attribute_value,
                        '>' => {
                            t.state = .data;
                            try t.emitTag();
                        },
                        else => {
                            try t.startAttr();
                            t.reconsume(.attribute_name);
                        },
                    }
                },
                // 13.2.5.35
                .before_attribute_value => {
                    const c = t.consume();
                    if (c == null) {
                        t.reconsume(.attribute_value_unquoted);
                        continue;
                    }
                    switch (c.?) {
                        '\t', '\n', 0x0c, ' ' => {},
                        '"' => t.state = .attribute_value_double,
                        '\'' => t.state = .attribute_value_single,
                        '>' => {
                            t.err(.missing_attribute_value);
                            t.state = .data;
                            try t.emitTag();
                        },
                        else => t.reconsume(.attribute_value_unquoted),
                    }
                },
                // 13.2.5.36, 13.2.5.37
                .attribute_value_double, .attribute_value_single => {
                    const quote: u8 = if (t.state == .attribute_value_double) '"' else '\'';
                    // The characters with no rule of their own, in one run.
                    const run_start = t.pos;
                    t.pos = if (quote == '"') t.runTo(comptime plain_stop.with(Set.of("&\""))) else t.runTo(comptime plain_stop.with(Set.of("&'")));
                    if (t.pos > run_start) {
                        try t.appendAttrValue(t.src[run_start..t.pos]);
                        if (t.pos > t.checked) t.checked = t.pos;
                    }
                    const c = t.consume() orelse {
                        t.err(.eof_in_tag);
                        t.emitEof();
                        continue;
                    };
                    if (c == quote) {
                        t.state = .after_attribute_value_quoted;
                    } else if (c == '&') {
                        t.return_state = t.state;
                        t.state = .char_ref;
                    } else {
                        try t.appendCur(&t.attr_bytes, c);
                    }
                },
                // 13.2.5.38
                .attribute_value_unquoted => {
                    const run_start = t.pos;
                    t.pos = t.runTo(comptime plain_stop.with(Set.of("\t\n\x0c &>\"'<=`")));
                    if (t.pos > run_start) {
                        try t.appendAttrValue(t.src[run_start..t.pos]);
                        if (t.pos > t.checked) t.checked = t.pos;
                    }
                    const c = t.consume() orelse {
                        t.err(.eof_in_tag);
                        t.emitEof();
                        continue;
                    };
                    switch (c) {
                        '\t', '\n', 0x0c, ' ' => t.state = .before_attribute_name,
                        '&' => {
                            t.return_state = .attribute_value_unquoted;
                            t.state = .char_ref;
                        },
                        '>' => {
                            t.state = .data;
                            try t.emitTag();
                        },
                        '"', '\'', '<', '=', '`' => {
                            t.err(.unexpected_character_in_unquoted_attribute_value);
                            try t.attr_bytes.append(t.gpa, @intCast(c));
                        },
                        else => try t.appendCur(&t.attr_bytes, c),
                    }
                },
                // 13.2.5.39
                .after_attribute_value_quoted => {
                    const c = t.consume() orelse {
                        t.err(.eof_in_tag);
                        t.emitEof();
                        continue;
                    };
                    switch (c) {
                        '\t', '\n', 0x0c, ' ' => t.state = .before_attribute_name,
                        '/' => t.state = .self_closing_start_tag,
                        '>' => {
                            t.state = .data;
                            try t.emitTag();
                        },
                        else => {
                            t.err(.missing_whitespace_between_attributes);
                            t.reconsume(.before_attribute_name);
                        },
                    }
                },
                // 13.2.5.40
                .self_closing_start_tag => {
                    const c = t.consume() orelse {
                        t.err(.eof_in_tag);
                        t.emitEof();
                        continue;
                    };
                    if (c == '>') {
                        t.self_closing = true;
                        t.state = .data;
                        try t.emitTag();
                    } else {
                        t.err(.unexpected_solidus_in_tag);
                        t.reconsume(.before_attribute_name);
                    }
                },
                // 13.2.5.41
                .bogus_comment => {
                    const c = t.consume() orelse {
                        t.emitComment();
                        // The end-of-file token follows the comment.
                        t.at_eof = true;
                        continue;
                    };
                    switch (c) {
                        '>' => {
                            t.state = .data;
                            t.emitComment();
                        },
                        else => try t.appendCur(&t.data, c),
                    }
                },
                // 13.2.5.42
                .markup_declaration_open => {
                    if (t.lookahead("--", false)) {
                        t.newComment();
                        t.state = .comment_start;
                    } else if (t.lookahead("DOCTYPE", true)) {
                        t.state = .doctype;
                    } else if (t.src.len - t.pos >= 7 and std.mem.eql(u8, t.src[t.pos .. t.pos + 7], "[CDATA[")) {
                        // The tree builder answers for the characters before
                        // this point first.
                        if (t.hasText()) return;
                        _ = t.lookahead("[CDATA[", false);
                        const foreign = if (t.foreign) |f| f(t.foreign_ctx) else false;
                        if (foreign) {
                            t.state = .cdata_section;
                        } else {
                            t.err(.cdata_in_html_content);
                            t.newComment();
                            try t.data.appendSlice(t.gpa, "[CDATA[");
                            t.state = .bogus_comment;
                        }
                    } else {
                        t.checkNext();
                        t.errAt(.incorrectly_opened_comment, t.pos);
                        t.newComment();
                        t.state = .bogus_comment;
                    }
                },
                // 13.2.5.43
                .comment_start => {
                    const c = t.consume();
                    if (c != null and c.? == '-') {
                        t.state = .comment_start_dash;
                    } else if (c != null and c.? == '>') {
                        t.err(.abrupt_closing_of_empty_comment);
                        t.state = .data;
                        t.emitComment();
                    } else {
                        t.reconsume(.comment);
                    }
                },
                // 13.2.5.44
                .comment_start_dash => {
                    const c = t.consume() orelse {
                        t.err(.eof_in_comment);
                        t.emitComment();
                        t.at_eof = true;
                        continue;
                    };
                    switch (c) {
                        '-' => t.state = .comment_end,
                        '>' => {
                            t.err(.abrupt_closing_of_empty_comment);
                            t.state = .data;
                            t.emitComment();
                        },
                        else => {
                            try t.data.append(t.gpa, '-');
                            t.reconsume(.comment);
                        },
                    }
                },
                // 13.2.5.45
                .comment => {
                    const run_start = t.pos;
                    t.pos = t.runTo(comptime plain_stop.with(Set.of("<-")));
                    if (t.pos > run_start) {
                        try t.data.appendSlice(t.gpa, t.src[run_start..t.pos]);
                        if (t.pos > t.checked) t.checked = t.pos;
                    }
                    const c = t.consume() orelse {
                        t.err(.eof_in_comment);
                        t.emitComment();
                        t.at_eof = true;
                        continue;
                    };
                    switch (c) {
                        '<' => {
                            try t.data.append(t.gpa, '<');
                            t.state = .comment_lt;
                        },
                        '-' => t.state = .comment_end_dash,
                        else => try t.appendCur(&t.data, c),
                    }
                },
                // 13.2.5.46
                .comment_lt => {
                    const c = t.consume();
                    if (c != null and c.? == '!') {
                        try t.data.append(t.gpa, '!');
                        t.state = .comment_lt_bang;
                    } else if (c != null and c.? == '<') {
                        try t.data.append(t.gpa, '<');
                    } else {
                        t.reconsume(.comment);
                    }
                },
                // 13.2.5.47
                .comment_lt_bang => {
                    const c = t.consume();
                    if (c != null and c.? == '-') t.state = .comment_lt_bang_dash else t.reconsume(.comment);
                },
                // 13.2.5.48
                .comment_lt_bang_dash => {
                    const c = t.consume();
                    if (c != null and c.? == '-') t.state = .comment_lt_bang_dash_dash else t.reconsume(.comment_end_dash);
                },
                // 13.2.5.49
                .comment_lt_bang_dash_dash => {
                    const c = t.consume();
                    if (c != null and c.? != '>') t.err(.nested_comment);
                    t.reconsume(.comment_end);
                },
                // 13.2.5.50
                .comment_end_dash => {
                    const c = t.consume() orelse {
                        t.err(.eof_in_comment);
                        t.emitComment();
                        t.at_eof = true;
                        continue;
                    };
                    if (c == '-') {
                        t.state = .comment_end;
                    } else {
                        try t.data.append(t.gpa, '-');
                        t.reconsume(.comment);
                    }
                },
                // 13.2.5.51
                .comment_end => {
                    const c = t.consume() orelse {
                        t.err(.eof_in_comment);
                        t.emitComment();
                        t.at_eof = true;
                        continue;
                    };
                    switch (c) {
                        '>' => {
                            t.state = .data;
                            t.emitComment();
                        },
                        '!' => t.state = .comment_end_bang,
                        '-' => try t.data.append(t.gpa, '-'),
                        else => {
                            try t.data.appendSlice(t.gpa, "--");
                            t.reconsume(.comment);
                        },
                    }
                },
                // 13.2.5.52
                .comment_end_bang => {
                    const c = t.consume() orelse {
                        t.err(.eof_in_comment);
                        t.emitComment();
                        t.at_eof = true;
                        continue;
                    };
                    switch (c) {
                        '-' => {
                            try t.data.appendSlice(t.gpa, "--!");
                            t.state = .comment_end_dash;
                        },
                        '>' => {
                            t.err(.incorrectly_closed_comment);
                            t.state = .data;
                            t.emitComment();
                        },
                        else => {
                            try t.data.appendSlice(t.gpa, "--!");
                            t.reconsume(.comment);
                        },
                    }
                },
                // 13.2.5.53
                .doctype => {
                    const c = t.consume() orelse {
                        t.err(.eof_in_doctype);
                        t.newDoctype();
                        t.dt_quirks = true;
                        t.emitDoctype();
                        t.at_eof = true;
                        continue;
                    };
                    switch (c) {
                        '\t', '\n', 0x0c, ' ' => t.state = .before_doctype_name,
                        '>' => t.reconsume(.before_doctype_name),
                        else => {
                            t.err(.missing_whitespace_before_doctype_name);
                            t.reconsume(.before_doctype_name);
                        },
                    }
                },
                // 13.2.5.54
                .before_doctype_name => {
                    const c = t.consume() orelse {
                        t.err(.eof_in_doctype);
                        t.newDoctype();
                        t.dt_quirks = true;
                        t.emitDoctype();
                        t.at_eof = true;
                        continue;
                    };
                    switch (c) {
                        '\t', '\n', 0x0c, ' ' => {},
                        '>' => {
                            t.err(.missing_doctype_name);
                            t.newDoctype();
                            t.dt_quirks = true;
                            t.state = .data;
                            t.emitDoctype();
                        },
                        else => {
                            t.newDoctype();
                            t.dt_has_name = true;
                            if (isUpper(c)) {
                                try t.dt_name.append(t.gpa, @intCast(lower(c)));
                            } else {
                                try t.appendCur(&t.dt_name, c);
                            }
                            t.state = .doctype_name;
                        },
                    }
                },
                // 13.2.5.55
                .doctype_name => {
                    const c = t.consume() orelse {
                        t.err(.eof_in_doctype);
                        t.dt_quirks = true;
                        t.emitDoctype();
                        t.at_eof = true;
                        continue;
                    };
                    switch (c) {
                        '\t', '\n', 0x0c, ' ' => t.state = .after_doctype_name,
                        '>' => {
                            t.state = .data;
                            t.emitDoctype();
                        },
                        else => if (isUpper(c)) {
                            try t.dt_name.append(t.gpa, @intCast(lower(c)));
                        } else {
                            try t.appendCur(&t.dt_name, c);
                        },
                    }
                },
                // 13.2.5.56
                .after_doctype_name => {
                    const c = t.consume() orelse {
                        t.err(.eof_in_doctype);
                        t.dt_quirks = true;
                        t.emitDoctype();
                        t.at_eof = true;
                        continue;
                    };
                    switch (c) {
                        '\t', '\n', 0x0c, ' ' => {},
                        '>' => {
                            t.state = .data;
                            t.emitDoctype();
                        },
                        else => {
                            t.pos -= t.cur_len;
                            if (t.lookahead("PUBLIC", true)) {
                                t.state = .after_doctype_public_keyword;
                            } else if (t.lookahead("SYSTEM", true)) {
                                t.state = .after_doctype_system_keyword;
                            } else {
                                _ = t.consume();
                                t.err(.invalid_character_sequence_after_doctype_name);
                                t.dt_quirks = true;
                                t.reconsume(.bogus_doctype);
                            }
                        },
                    }
                },
                // 13.2.5.57, 13.2.5.63
                .after_doctype_public_keyword, .after_doctype_system_keyword => {
                    const public = t.state == .after_doctype_public_keyword;
                    const c = t.consume() orelse {
                        t.err(.eof_in_doctype);
                        t.dt_quirks = true;
                        t.emitDoctype();
                        t.at_eof = true;
                        continue;
                    };
                    switch (c) {
                        '\t', '\n', 0x0c, ' ' => t.state = if (public) .before_doctype_public_id else .before_doctype_system_id,
                        '"', '\'' => {
                            t.err(if (public) .missing_whitespace_after_doctype_public_keyword else .missing_whitespace_after_doctype_system_keyword);
                            t.openId(public, c);
                        },
                        '>' => {
                            t.err(if (public) .missing_doctype_public_identifier else .missing_doctype_system_identifier);
                            t.dt_quirks = true;
                            t.state = .data;
                            t.emitDoctype();
                        },
                        else => {
                            t.err(if (public) .missing_quote_before_doctype_public_identifier else .missing_quote_before_doctype_system_identifier);
                            t.dt_quirks = true;
                            t.reconsume(.bogus_doctype);
                        },
                    }
                },
                // 13.2.5.58, 13.2.5.64
                .before_doctype_public_id, .before_doctype_system_id => {
                    const public = t.state == .before_doctype_public_id;
                    const c = t.consume() orelse {
                        t.err(.eof_in_doctype);
                        t.dt_quirks = true;
                        t.emitDoctype();
                        t.at_eof = true;
                        continue;
                    };
                    switch (c) {
                        '\t', '\n', 0x0c, ' ' => {},
                        '"', '\'' => t.openId(public, c),
                        '>' => {
                            t.err(if (public) .missing_doctype_public_identifier else .missing_doctype_system_identifier);
                            t.dt_quirks = true;
                            t.state = .data;
                            t.emitDoctype();
                        },
                        else => {
                            t.err(if (public) .missing_quote_before_doctype_public_identifier else .missing_quote_before_doctype_system_identifier);
                            t.dt_quirks = true;
                            t.reconsume(.bogus_doctype);
                        },
                    }
                },
                // 13.2.5.59, 60, 65, 66
                .doctype_public_id_double, .doctype_public_id_single, .doctype_system_id_double, .doctype_system_id_single => {
                    const public = t.state == .doctype_public_id_double or t.state == .doctype_public_id_single;
                    const quote: u21 = if (t.state == .doctype_public_id_double or t.state == .doctype_system_id_double) '"' else '\'';
                    const list = if (public) &t.dt_public else &t.dt_system;
                    const c = t.consume() orelse {
                        t.err(.eof_in_doctype);
                        t.dt_quirks = true;
                        t.emitDoctype();
                        t.at_eof = true;
                        continue;
                    };
                    if (c == quote) {
                        t.state = if (public) .after_doctype_public_id else .after_doctype_system_id;
                    } else if (c == '>') {
                        t.err(if (public) .abrupt_doctype_public_identifier else .abrupt_doctype_system_identifier);
                        t.dt_quirks = true;
                        t.state = .data;
                        t.emitDoctype();
                    } else {
                        try t.appendCur(list, c);
                    }
                },
                // 13.2.5.61
                .after_doctype_public_id => {
                    const c = t.consume() orelse {
                        t.err(.eof_in_doctype);
                        t.dt_quirks = true;
                        t.emitDoctype();
                        t.at_eof = true;
                        continue;
                    };
                    switch (c) {
                        '\t', '\n', 0x0c, ' ' => t.state = .between_doctype_public_and_system_ids,
                        '>' => {
                            t.state = .data;
                            t.emitDoctype();
                        },
                        '"', '\'' => {
                            t.err(.missing_whitespace_between_doctype_public_and_system_identifiers);
                            t.openId(false, c);
                        },
                        else => {
                            t.err(.missing_quote_before_doctype_system_identifier);
                            t.dt_quirks = true;
                            t.reconsume(.bogus_doctype);
                        },
                    }
                },
                // 13.2.5.62
                .between_doctype_public_and_system_ids => {
                    const c = t.consume() orelse {
                        t.err(.eof_in_doctype);
                        t.dt_quirks = true;
                        t.emitDoctype();
                        t.at_eof = true;
                        continue;
                    };
                    switch (c) {
                        '\t', '\n', 0x0c, ' ' => {},
                        '>' => {
                            t.state = .data;
                            t.emitDoctype();
                        },
                        '"', '\'' => t.openId(false, c),
                        else => {
                            t.err(.missing_quote_before_doctype_system_identifier);
                            t.dt_quirks = true;
                            t.reconsume(.bogus_doctype);
                        },
                    }
                },
                // 13.2.5.67
                .after_doctype_system_id => {
                    const c = t.consume() orelse {
                        t.err(.eof_in_doctype);
                        t.dt_quirks = true;
                        t.emitDoctype();
                        t.at_eof = true;
                        continue;
                    };
                    switch (c) {
                        '\t', '\n', 0x0c, ' ' => {},
                        '>' => {
                            t.state = .data;
                            t.emitDoctype();
                        },
                        else => {
                            // The force-quirks flag stays as it is.
                            t.err(.unexpected_character_after_doctype_system_identifier);
                            t.reconsume(.bogus_doctype);
                        },
                    }
                },
                // 13.2.5.68
                .bogus_doctype => {
                    const c = t.consume() orelse {
                        t.emitDoctype();
                        t.at_eof = true;
                        continue;
                    };
                    switch (c) {
                        '>' => {
                            t.state = .data;
                            t.emitDoctype();
                        },
                        0 => t.err(.unexpected_null_character),
                        else => {},
                    }
                },
                // 13.2.5.69
                .cdata_section => {
                    const c = t.consume() orelse {
                        t.err(.eof_in_cdata);
                        t.emitEof();
                        continue;
                    };
                    if (c == ']') t.state = .cdata_section_bracket else try t.emitCur();
                },
                // 13.2.5.70
                .cdata_section_bracket => {
                    const c = t.consume();
                    if (c != null and c.? == ']') {
                        t.state = .cdata_section_end;
                    } else {
                        try t.emitStr("]");
                        t.reconsume(.cdata_section);
                    }
                },
                // 13.2.5.71
                .cdata_section_end => {
                    const c = t.consume();
                    if (c != null and c.? == ']') {
                        try t.emitStr("]");
                    } else if (c != null and c.? == '>') {
                        t.state = .data;
                    } else {
                        try t.emitStr("]]");
                        t.reconsume(.cdata_section);
                    }
                },
                // 13.2.5.72
                .pi_open => {
                    const c = t.consume() orelse {
                        t.err(.eof_in_processing_instruction);
                        t.emitEof();
                        continue;
                    };
                    if (isAlpha(c) or c == '_') {
                        t.reconsume(.pi_target);
                    } else {
                        t.err(.invalid_first_character_of_processing_instruction_target);
                        try t.tempToComment();
                        t.reconsume(.bogus_comment);
                    }
                },
                // 13.2.5.73
                .pi_target => {
                    const c = t.consume() orelse {
                        t.err(.eof_in_processing_instruction);
                        t.emitEof();
                        continue;
                    };
                    switch (c) {
                        '\t', '\n', 0x0c, ' ', '?', '>' => {
                            const target = t.temp.items;
                            if (std.ascii.eqlIgnoreCase(target, "xml") or std.ascii.eqlIgnoreCase(target, "xml-stylesheet")) {
                                t.err(.disallowed_processing_instruction_target);
                                try t.tempToComment();
                                t.reconsume(.bogus_comment);
                            } else {
                                t.pi_target.clearRetainingCapacity();
                                try t.pi_target.appendSlice(t.gpa, target);
                                t.pi_end = t.pos - t.cur_len;
                                t.data.clearRetainingCapacity();
                                t.reconsume(.after_pi_target);
                            }
                        },
                        else => if (isAlnum(c) or c == '-' or c == '_') {
                            try t.temp.append(t.gpa, @intCast(c));
                        } else {
                            t.err(.invalid_processing_instruction_target);
                            try t.tempToComment();
                            t.reconsume(.bogus_comment);
                        },
                    }
                },
                // 13.2.5.74
                .after_pi_target => {
                    const c = t.consume();
                    if (c != null and (c.? == '\t' or c.? == '\n' or c.? == 0x0c or c.? == ' ')) continue;
                    t.reconsume(.pi_data);
                },
                // 13.2.5.75
                .pi_data => {
                    const c = t.consume() orelse {
                        t.errAt(.eof_in_processing_instruction, t.pi_end);
                        t.emitEof();
                        continue;
                    };
                    switch (c) {
                        '?' => t.state = .pi_questionable,
                        '>' => {
                            t.state = .data;
                            t.emit(.{ .pi = .{ .target = t.pi_target.items, .data = t.data.items } });
                        },
                        else => try t.data.appendSlice(t.gpa, t.src[t.pos - t.cur_len .. t.pos]),
                    }
                },
                // 13.2.5.76
                .pi_questionable => {
                    const c = t.consume() orelse {
                        t.errAt(.eof_in_processing_instruction, t.pi_end);
                        t.emitEof();
                        continue;
                    };
                    if (c == '>') {
                        t.state = .data;
                        t.emit(.{ .pi = .{ .target = t.pi_target.items, .data = t.data.items } });
                    } else {
                        try t.data.append(t.gpa, '?');
                        t.reconsume(.pi_data);
                    }
                },
                // 13.2.5.77
                .char_ref => {
                    // A named reference needs no temporary buffer: its
                    // flush is the bytes of the source (`namedRef`).
                    if (t.pos < t.src.len and isAlnum(t.src[t.pos])) {
                        t.state = .named_char_ref;
                        continue;
                    }
                    t.temp.clearRetainingCapacity();
                    try t.temp.append(t.gpa, '&');
                    const c = t.consume();
                    if (c != null and c.? == '#') {
                        try t.temp.append(t.gpa, '#');
                        t.state = .numeric_char_ref;
                    } else {
                        try t.flushRef();
                        t.reconsume(t.return_state);
                    }
                },
                // 13.2.5.78
                .named_char_ref => try t.namedRef(),
                // 13.2.5.79
                .ambiguous_ampersand => {
                    const c = t.consume();
                    if (c != null and isAlnum(c.?)) {
                        if (t.inAttr()) {
                            try t.attr_bytes.append(t.gpa, @intCast(c.?));
                        } else {
                            try t.emitCur();
                        }
                    } else if (c != null and c.? == ';') {
                        t.err(.unknown_named_character_reference);
                        t.reconsume(t.return_state);
                    } else {
                        t.reconsume(t.return_state);
                    }
                },
                // 13.2.5.80
                .numeric_char_ref => {
                    t.ref_code = 0;
                    const c = t.consume();
                    if (c != null and (c.? == 'x' or c.? == 'X')) {
                        try t.temp.append(t.gpa, @intCast(c.?));
                        t.state = .hex_char_ref_start;
                    } else if (c != null and isDigit(c.?)) {
                        t.reconsume(.decimal_char_ref);
                    } else {
                        t.err(.absence_of_digits_in_numeric_character_reference);
                        try t.flushRef();
                        t.reconsume(t.return_state);
                    }
                },
                // 13.2.5.81
                .hex_char_ref_start => {
                    const c = t.consume();
                    if (c != null and isHex(c.?)) {
                        t.reconsume(.hex_char_ref);
                    } else {
                        t.err(.absence_of_digits_in_numeric_character_reference);
                        try t.flushRef();
                        t.reconsume(t.return_state);
                    }
                },
                // 13.2.5.82, 13.2.5.83
                .hex_char_ref, .decimal_char_ref => {
                    const hex = t.state == .hex_char_ref;
                    const c = t.consume();
                    const ch = c orelse 0;
                    if (c != null and (if (hex) isHex(ch) else isDigit(ch))) {
                        const d: u32 = if (isDigit(ch)) ch - '0' else (lower(ch) - 'a' + 10);
                        // Past U+10FFFF the value only has to stay past it.
                        t.ref_code = @min(t.ref_code * (if (hex) @as(u32, 16) else 10) + d, 0x110000);
                    } else if (c != null and ch == ';') {
                        t.state = .numeric_char_ref_end;
                    } else {
                        t.err(.missing_semicolon_after_character_reference);
                        t.reconsume(.numeric_char_ref_end);
                    }
                },
                // 13.2.5.84
                .numeric_char_ref_end => {
                    var code = t.ref_code;
                    if (code == 0) {
                        t.errAt(.null_character_reference, t.pos);
                        code = 0xfffd;
                    } else if (code > 0x10ffff) {
                        t.errAt(.character_reference_outside_unicode_range, t.pos);
                        code = 0xfffd;
                    } else if (isSurrogate(@intCast(code))) {
                        t.errAt(.surrogate_character_reference, t.pos);
                        code = 0xfffd;
                    } else if (isNoncharacter(@intCast(code))) {
                        t.errAt(.noncharacter_character_reference, t.pos);
                    } else if (code == 0x0d or (isControl(code) and !isAsciiWhitespace(code))) {
                        t.errAt(.control_character_reference, t.pos);
                        if (c1Replacement(code)) |r| code = r;
                    }
                    t.temp.clearRetainingCapacity();
                    var buf: [4]u8 = undefined;
                    const n = encode(@intCast(code), &buf);
                    try t.temp.appendSlice(t.gpa, buf[0..n]);
                    try t.flushRef();
                    t.state = t.return_state;
                },
            }
        }
    }

    /// Starts a public or a system identifier with the quote `q`.
    fn openId(t: *Tokenizer, public: bool, q: u21) void {
        if (public) {
            t.dt_public.clearRetainingCapacity();
            t.dt_has_public = true;
            t.state = if (q == '"') .doctype_public_id_double else .doctype_public_id_single;
        } else {
            t.dt_system.clearRetainingCapacity();
            t.dt_has_system = true;
            t.state = if (q == '"') .doctype_system_id_double else .doctype_system_id_single;
        }
    }

    /// The errors of the input stream for the next input character, before
    /// an error that a look at it raises.
    fn checkNext(t: *Tokenizer) void {
        if (t.pos >= t.src.len or t.pos < t.checked) return;
        const save = t.cur_len;
        _ = t.consume();
        t.pos -= t.cur_len;
        t.cur_len = save;
    }

    /// The line and the column of a byte offset, both from 1. The column
    /// counts UTF-16 code units, as the DOM does: a code point past U+FFFF
    /// counts 2.
    pub fn lineCol(t: *const Tokenizer, offset: usize) struct { line: usize, col: usize } {
        var line: usize = 1;
        var col: usize = 1;
        var i: usize = 0;
        const end = @min(offset, t.src.len);
        while (i < end) {
            const b = t.src[i];
            if (b == '\n') {
                line += 1;
                col = 1;
                i += 1;
            } else {
                const n = if (b < 0x80) 1 else @max(seqLen(t.src[i..]), 1);
                col += if (n == 4) 2 else 1;
                i += n;
            }
        }
        return .{ .line = line, .col = col };
    }
};
