//! The module `ztcl::keys`: the bytes of a terminal to events.
//!
//!   ztcl::keys new        gives a decoder, a command
//!   DECODER feed BYTES    gives the list of the events of BYTES
//!   DECODER flush         gives the events of a sequence with no end
//!   DECODER delete
//!
//! The decoder is `decoder.zig`, which the shell uses too. This file
//! turns its events into dicts with the keysyms of Tk. The module does no
//! I/O, so it needs no capability.
//!
//! The memory of a decoder comes from the counting allocator of the
//! interpreter, so the memory limit counts the bytes of a paste that
//! waits for its end. `feed` pays for its bytes and for each event.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const cmds = @import("../cmds.zig");
const decoder = @import("decoder.zig");
const interp = @import("../interp/interp.zig");
const mods = @import("../modules.zig");
const more = @import("../more.zig");
const value = @import("../value.zig");
const Interp = interp.Interp;
const Error = interp.Error;
const Cmd = interp.Cmd;
const Value = value.Value;
const Decoder = decoder.Decoder;

const modules_list = [_]mods.Module{.{
    .name = "ztcl::keys",
    .version = "1.0",
    .install = install,
    .script =
    \\namespace eval ::ztcl::keys {
    \\    namespace export new
    \\    namespace ensemble create
    \\}
    ,
}};

pub const modules: []const mods.Module = &modules_list;

/// The decoders of one interpreter.
const State = struct {
    open: std.ArrayList(*Decoder) = .empty,
    /// The number of the last decoder, for its name.
    last: usize = 0,
};

fn install(it: *Interp) Error!void {
    try it.register("ztcl::keys::new", cmdNew);
}

/// Frees each decoder of `it`: the end of the interpreter.
pub fn closeAll(it: *Interp) void {
    const s: *State = @ptrCast(@alignCast(it.keys_state orelse return));
    const gpa = it.heap.backing;
    for (s.open.items) |d| free(d, gpa);
    s.open.deinit(gpa);
    gpa.destroy(s);
    it.keys_state = null;
}

fn free(d: *Decoder, gpa: std.mem.Allocator) void {
    d.deinit();
    gpa.destroy(d);
}

fn state(it: *Interp) Error!*State {
    if (it.keys_state) |p| return @ptrCast(@alignCast(p));
    const s = try it.heap.backing.create(State);
    s.* = .{};
    it.keys_state = s;
    return s;
}

fn cmdNew(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 1) return it.wrongArgs("ztcl::keys new");
    const gpa = it.heap.backing;
    const a = it.alloc();
    const s = try state(it);
    s.last += 1;
    const name = try std.fmt.allocPrint(a, "::ztcl::keys::decoder{d}", .{s.last});
    const c = try a.create(interp.Command);
    try s.open.ensureUnusedCapacity(gpa, 1);
    const d = try gpa.create(Decoder);
    errdefer gpa.destroy(d);
    d.* = .init(gpa);
    // The table has the names with no `::` at the start.
    const full = name[2..];
    c.* = .{ .name = full, .impl = .{ .native = decoderCmd }, .ctx = d, .on_delete = gone };
    try it.commands.put(a, full, c);
    s.open.appendAssumeCapacity(d);
    it.epoch += 1;
    return .{ .str = name };
}

fn gone(it: *Interp, c: *interp.Command) void {
    const d: *Decoder = @ptrCast(@alignCast(c.ctx orelse return));
    c.ctx = null;
    const s: *State = @ptrCast(@alignCast(it.keys_state orelse return));
    const i = std.mem.findScalar(*Decoder, s.open.items, d) orelse return;
    _ = s.open.swapRemove(i);
    free(d, it.heap.backing);
}

fn decoderCmd(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    const name = try it.str(argv[0]);
    const self = it.findCommand(name) orelse return it.fail("invalid command name \"{s}\"", .{name});
    const d: *Decoder = @ptrCast(@alignCast(self.ctx orelse return it.fail("invalid command name \"{s}\"", .{name})));
    if (argv.len < 2) return it.wrongArgs("DECODER feed|flush|delete ?bytes?");
    const sub = try it.str(argv[1]);
    if (std.mem.eql(u8, sub, "feed")) {
        if (argv.len != 3) return it.wrongArgs("DECODER feed bytes");
        // The bytes 0x80 to 0xFF have the first bytes 0xC2 and 0xC3 in a
        // string, so a higher byte is a character that is no byte.
        if (argv[2] != .bytes) for (try it.str(argv[2])) |c| if (c > 0xC3)
            return it.failCode("ZT KEYS BYTES", "the bytes have a character above U+00FF: read the terminal with -translation binary", .{});
        const bytes = try more.bytesOf(it, argv[2]);
        // The decoder reads a byte at most a few times.
        try cmds.chargeWork(it, bytes.len *| 4);
        try d.feed(bytes);
        return events(it, d, false);
    }
    if (std.mem.eql(u8, sub, "flush")) {
        if (argv.len != 2) return it.wrongArgs("DECODER flush");
        return events(it, d, true);
    }
    if (std.mem.eql(u8, sub, "delete")) {
        if (argv.len != 2) return it.wrongArgs("DECODER delete");
        _ = try it.callWords(&.{ .{ .str = "::rename" }, argv[0], .{ .str = "" } });
        return Value.empty;
    }
    return it.failCode(try std.fmt.allocPrint(it.alloc(), "TCL LOOKUP SUBCOMMAND {s}", .{try quoted(it, sub)}), "unknown subcommand \"{s}\": must be delete, feed, or flush", .{sub});
}

/// `s` as one element of a list, for an error code.
fn quoted(it: *Interp, s: []const u8) Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try value.appendElement(it.alloc(), &out, s, false);
    return out.items;
}

/// The events that are ready, as a list of dicts.
fn events(it: *Interp, d: *Decoder, flush: bool) Error!Value {
    const a = it.alloc();
    var out: std.ArrayList(Value) = .empty;
    var work: cmds.Meter = .{};
    while (d.event(flush)) |e| {
        // The dict of an event has at most 14 words.
        try work.add(it, 14 * cmds.entry_units);
        try out.append(a, try dictOf(it, e));
    }
    return value.newList(a, out.items);
}

fn word(s: []const u8) Value {
    return .{ .str = s };
}

fn dictOf(it: *Interp, e: decoder.Event) Error!Value {
    const a = it.alloc();
    return switch (e) {
        .key => |k| switch (k.code) {
            .paste => |text| value.newList(a, &.{ word("type"), word("paste"), word("text"), word(try validText(it, text)) }),
            else => keyDict(it, k),
        },
        .mouse => |m| value.newList(a, &.{
            word("type"),   word("mouse"),
            word("action"), word(@tagName(m.action)),
            word("button"), .{ .int = m.button },
            word("x"),      .{ .int = m.x },
            word("y"),      .{ .int = m.y },
            word("mods"),   try modList(it, m.shift, m.ctrl, m.alt, false),
        }),
        .focus => |in| value.newList(a, &.{ word("type"), word("focus"), word("state"), word(if (in) "in" else "out") }),
        .resize => |r| value.newList(a, &.{ word("type"), word("resize"), word("cols"), .{ .int = r.cols }, word("rows"), .{ .int = r.rows } }),
    };
}

fn modList(it: *Interp, shift: bool, ctrl: bool, alt: bool, meta: bool) Error!Value {
    var buf: [4]Value = undefined;
    var n: usize = 0;
    for ([_]bool{ shift, ctrl, alt, meta }, [_][]const u8{ "Shift", "Control", "Alt", "Meta" }) |on, name| if (on) {
        buf[n] = word(name);
        n += 1;
    };
    if (n == 0) return Value.empty;
    return value.newList(it.alloc(), buf[0..n]);
}

fn keyDict(it: *Interp, k: decoder.Key) Error!Value {
    const a = it.alloc();
    var shift = k.shift;
    var ctrl = k.ctrl;
    var text: []const u8 = "";
    const sym: []const u8 = switch (k.code) {
        .char => |c| blk: {
            const b = try a.alloc(u8, std.unicode.utf8CodepointSequenceLength(c) catch 3);
            _ = std.unicode.utf8Encode(c, b) catch @memcpy(b, "\u{FFFD}");
            // A key with Ctrl, Alt, or Meta is a command, so it has no text.
            if (!k.ctrl and !k.alt and !k.meta) text = b;
            // Shift is part of a capital letter, as in `tui::send`.
            if (c < 0x80 and std.ascii.isUpper(@intCast(c))) shift = true;
            break :blk keysym(c) orelse b;
        },
        .ctrl => |c| blk: {
            ctrl = true;
            // A terminal sends the same byte for Ctrl-@ and Ctrl-space.
            if (c == '@') break :blk "space";
            const u = if (shift) std.ascii.toUpper(c) else c;
            break :blk keysym(u) orelse try a.dupe(u8, &.{u});
        },
        .special => |s| blk: {
            if (s == .shift_tab) shift = true;
            break :blk specialSym(s);
        },
        .paste => unreachable,
    };
    return value.newList(a, &.{
        word("type"),   word("key"),
        word("keysym"), word(sym),
        word("char"),   word(text),
        word("mods"),   try modList(it, shift, ctrl, k.alt, k.meta),
    });
}

fn specialSym(s: decoder.Special) []const u8 {
    return switch (s) {
        .enter => "Return",
        .tab, .shift_tab => "Tab",
        .backspace => "BackSpace",
        .escape => "Escape",
        .up => "Up",
        .down => "Down",
        .left => "Left",
        .right => "Right",
        .home => "Home",
        .end => "End",
        .insert => "Insert",
        .delete => "Delete",
        .page_up => "Prior",
        .page_down => "Next",
        inline else => |f| comptime blk: {
            const name = @tagName(f);
            break :blk "F" ++ name[1..];
        },
    };
}

/// The names of the signs of ASCII and of Latin-1 as keysyms of X11,
/// which Tk uses. A letter and a digit of ASCII is its own name, and so is
/// here a character above U+00FF.
fn keysym(c: u21) ?[]const u8 {
    return switch (c) {
        0x20...0x2F => signs_20[c - 0x20],
        0x3A...0x40 => signs_3a[c - 0x3A],
        0x5B...0x60 => signs_5b[c - 0x5B],
        0x7B...0x7E => signs_7b[c - 0x7B],
        0xA0...0xFF => latin1[c - 0xA0],
        else => null,
    };
}

const signs_20 = [16][]const u8{ "space", "exclam", "quotedbl", "numbersign", "dollar", "percent", "ampersand", "apostrophe", "parenleft", "parenright", "asterisk", "plus", "comma", "minus", "period", "slash" };
const signs_3a = [7][]const u8{ "colon", "semicolon", "less", "equal", "greater", "question", "at" };
const signs_5b = [6][]const u8{ "bracketleft", "backslash", "bracketright", "asciicircum", "underscore", "grave" };
const signs_7b = [4][]const u8{ "braceleft", "bar", "braceright", "asciitilde" };
const latin1 = [96][]const u8{
    "nobreakspace", "exclamdown",  "cent",        "sterling",       "currency",    "yen",     "brokenbar",     "section",
    "diaeresis",    "copyright",   "ordfeminine", "guillemotleft",  "notsign",     "hyphen",  "registered",    "macron",
    "degree",       "plusminus",   "twosuperior", "threesuperior",  "acute",       "mu",      "paragraph",     "periodcentered",
    "cedilla",      "onesuperior", "masculine",   "guillemotright", "onequarter",  "onehalf", "threequarters", "questiondown",
    "Agrave",       "Aacute",      "Acircumflex", "Atilde",         "Adiaeresis",  "Aring",   "AE",            "Ccedilla",
    "Egrave",       "Eacute",      "Ecircumflex", "Ediaeresis",     "Igrave",      "Iacute",  "Icircumflex",   "Idiaeresis",
    "ETH",          "Ntilde",      "Ograve",      "Oacute",         "Ocircumflex", "Otilde",  "Odiaeresis",    "multiply",
    "Oslash",       "Ugrave",      "Uacute",      "Ucircumflex",    "Udiaeresis",  "Yacute",  "THORN",         "ssharp",
    "agrave",       "aacute",      "acircumflex", "atilde",         "adiaeresis",  "aring",   "ae",            "ccedilla",
    "egrave",       "eacute",      "ecircumflex", "ediaeresis",     "igrave",      "iacute",  "icircumflex",   "idiaeresis",
    "eth",          "ntilde",      "ograve",      "oacute",         "ocircumflex", "otilde",  "odiaeresis",    "division",
    "oslash",       "ugrave",      "uacute",      "ucircumflex",    "udiaeresis",  "yacute",  "thorn",         "ydiaeresis",
};

/// The text of a paste, with U+FFFD for each byte that is not valid
/// UTF-8.
fn validText(it: *Interp, b: []const u8) Error![]const u8 {
    const a = it.alloc();
    if (std.unicode.utf8ValidateSlice(b)) return a.dupe(u8, b);
    var out: std.ArrayList(u8) = .empty;
    try out.ensureTotalCapacity(a, b.len);
    var i: usize = 0;
    while (i < b.len) {
        const n = decoder.utf8Len(b[i..]);
        if (n > 0 and std.unicode.utf8ValidateSlice(b[i..][0..n])) {
            try out.appendSlice(a, b[i..][0..n]);
            i += n;
        } else {
            try out.appendSlice(a, "\u{FFFD}");
            i += 1;
        }
    }
    return out.items;
}
