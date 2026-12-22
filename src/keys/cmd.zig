//! The module `ztcl::keys`: the key decoder of the shell for scripts.
//!
//! A script that reads a raw terminal gets bytes. `ztcl::keys decode`
//! turns them into events with the decoder of the line editor
//! (`shell/keys.zig`), and gives back the bytes of a sequence that is
//! not complete yet. The script of the module keeps those bytes in a
//! decoder object: `ztcl::keys new` makes one, `$dec feed BYTES` gives
//! the events, and `$dec flush`, after a short wait with no bytes,
//! gives the rest (a lone Esc is the Escape key).
//!
//! Before the shell decoder sees a sequence, this file reads the forms
//! that the line editor has no use for: SGR mouse reports (`ESC [ <`),
//! focus reports (`ESC [ I`, `ESC [ O`), the resize report of mode 2048
//! (`ESC [ 48 ; rows ; cols ... t`), CSI u and the modifyOtherKeys form
//! (`ESC [ 27 ; mods ; code ~`), the function keys F1 to F12, and bytes
//! that are not UTF-8 (one U+FFFD for each). Each key form goes through
//! one function, `charEvent` or `named`, so the legacy form and the CSI
//! u form of a key give the same event. The keysyms are the ones of Tk.
//!
//! The command does no I/O and needs no capability.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("../interp/interp.zig");
const mods = @import("../modules.zig");
const value = @import("../value.zig");
const stringcmd = @import("../stringcmd.zig");
const more = @import("../more.zig");
const keys = @import("../shell/keys.zig");
const Interp = interp.Interp;
const Value = value.Value;
const Error = interp.Error;
const Cmd = interp.Cmd;

const script =
    \\namespace eval ::ztcl::keys {
    \\    variable next 0
    \\    variable buf
    \\    namespace export new decode
    \\    namespace ensemble create
    \\    proc new {} {
    \\        variable next
    \\        variable buf
    \\        set name ::ztcl::keys::decoder[incr next]
    \\        set buf($name) {}
    \\        proc $name {sub args} "::ztcl::keys::Call $name \$sub {*}\$args"
    \\        return $name
    \\    }
    \\    proc Call {name sub args} {
    \\        variable buf
    \\        switch -- $sub {
    \\            feed {
    \\                if {[llength $args] != 1} {
    \\                    return -code error -errorcode {TCL WRONGARGS} "wrong # args: should be \"$name feed bytes\""
    \\                }
    \\                lassign [decode $buf($name)[lindex $args 0]] events buf($name)
    \\                return $events
    \\            }
    \\            flush {
    \\                if {[llength $args] != 0} {
    \\                    return -code error -errorcode {TCL WRONGARGS} "wrong # args: should be \"$name flush\""
    \\                }
    \\                lassign [decode $buf($name) -flush] events buf($name)
    \\                return $events
    \\            }
    \\            delete {
    \\                unset buf($name)
    \\                rename $name {}
    \\                return
    \\            }
    \\            default {
    \\                return -code error -errorcode {TCL LOOKUP SUBCOMMAND} "bad subcommand \"$sub\": must be feed, flush, or delete"
    \\            }
    \\        }
    \\    }
    \\}
;

const modules_list = [_]mods.Module{.{
    .name = "ztcl::keys",
    .version = "1.0",
    .install = install,
    .script = script,
}};

pub const modules: []const mods.Module = &modules_list;

fn install(it: *Interp) Error!void {
    try it.register("ztcl::keys::decode", cmdDecode);
}

const Mods = packed struct { shift: bool = false, ctrl: bool = false, alt: bool = false, meta: bool = false };

/// One event before it is a dict.
const Event = union(enum) {
    key: struct { keysym: []const u8, char: []const u8, mods: Mods },
    paste: []const u8,
    mouse: struct { button: u8, x: i64, y: i64, action: []const u8, mods: Mods },
    focus: bool,
    resize: struct { rows: i64, cols: i64 },
};

/// The Tk keysyms of the printable ASCII characters other than letters
/// and digits, from space (0x20) to `~` (0x7E).
const punct = [_][]const u8{
    "space",     "exclam",     "quotedbl", "numbersign", "dollar", "percent", "ampersand", "apostrophe",
    "parenleft", "parenright", "asterisk", "plus",       "comma",  "minus",   "period",    "slash",
    "0",         "1",          "2",        "3",          "4",      "5",       "6",         "7",
    "8",         "9",          "colon",    "semicolon",  "less",   "equal",   "greater",   "question",
    "at",
};
const punct2 = [_][]const u8{ "bracketleft", "backslash", "bracketright", "asciicircum", "underscore", "grave" };
const punct3 = [_][]const u8{ "braceleft", "bar", "braceright", "asciitilde" };

/// The event of a character key: the code point `cp` with `m`. Control
/// with a letter or one of `@ [ \ ] ^ _` gives the control character.
fn charEvent(a: std.mem.Allocator, cp_in: u21, m_in: Mods) Error!Event {
    var cp = cp_in;
    var m = m_in;
    if (cp < 0x80 and std.ascii.isLower(@intCast(cp)) and m.shift) cp -= 32;
    if (cp < 0x80 and std.ascii.isUpper(@intCast(cp))) m.shift = true;
    var buf: [4]u8 = undefined;
    var ch: []const u8 = undefined;
    if (m.ctrl and cp >= 0x40 and cp < 0x80 and cp != 0x60 and cp < 0x7B) {
        buf[0] = @intCast(cp & 0x1F);
        ch = buf[0..1];
    } else if (m.ctrl and cp == ' ') {
        buf[0] = 0;
        ch = buf[0..1];
    } else {
        const n = std.unicode.utf8Encode(cp, &buf) catch 0;
        ch = buf[0..n];
    }
    const sym: []const u8 = if (cp >= 0x20 and cp <= 0x40)
        punct[cp - 0x20]
    else if (cp >= 0x5B and cp <= 0x60)
        punct2[cp - 0x5B]
    else if (cp >= 0x7B and cp <= 0x7E)
        punct3[cp - 0x7B]
    else blk: {
        var sb: [4]u8 = undefined;
        const n = std.unicode.utf8Encode(cp, &sb) catch 0;
        break :blk try a.dupe(u8, sb[0..n]);
    };
    return .{ .key = .{ .keysym = sym, .char = try a.dupe(u8, ch), .mods = m } };
}

fn named(sym: []const u8, ch: []const u8, m: Mods) Event {
    return .{ .key = .{ .keysym = sym, .char = ch, .mods = m } };
}

/// The modifiers of xterm and of CSI u: 1 + a mask (shift 1, alt 2,
/// ctrl 4, super or meta 8, meta 32).
fn modsOf(p: u32) Mods {
    if (p <= 1) return .{};
    const v = p - 1;
    return .{ .shift = v & 1 != 0, .alt = v & 2 != 0, .ctrl = v & 4 != 0, .meta = v & 40 != 0 };
}

/// The event of a code of CSI u or of modifyOtherKeys.
fn codeEvent(a: std.mem.Allocator, code: u32, m: Mods) Error!Event {
    return switch (code) {
        13 => named("Return", "\r", m),
        9 => if (m.shift) named("Tab", "", m) else named("Tab", "\t", m),
        27 => named("Escape", "\x1b", m),
        127, 8 => named("BackSpace", "\x08", m),
        else => charEvent(a, std.math.cast(u21, code) orelse 0xFFFD, m),
    };
}

/// The event of a key of the shell decoder.
fn fromKey(a: std.mem.Allocator, k: keys.Key) Error!Event {
    const m: Mods = .{ .shift = k.shift, .ctrl = k.ctrl, .alt = k.alt };
    return switch (k.code) {
        .char => |c| charEvent(a, c, m),
        .ctrl => |c| blk: {
            var mm = m;
            mm.ctrl = true;
            break :blk charEvent(a, if (c == '@') ' ' else c, mm);
        },
        .paste => |p| .{ .paste = try a.dupe(u8, p) },
        .special => |s| switch (s) {
            .enter => named("Return", "\r", m),
            .tab => named("Tab", "\t", m),
            .shift_tab => named("Tab", "", .{ .shift = true, .ctrl = m.ctrl, .alt = m.alt }),
            .backspace => named("BackSpace", "\x08", m),
            .escape => named("Escape", "\x1b", m),
            .up => named("Up", "", m),
            .down => named("Down", "", m),
            .left => named("Left", "", m),
            .right => named("Right", "", m),
            .home => named("Home", "", m),
            .end => named("End", "", m),
            .insert => named("Insert", "", m),
            .delete => named("Delete", "\x7f", m),
            .page_up => named("Prior", "", m),
            .page_down => named("Next", "", m),
            .f1 => named("F1", "", m),
        },
    };
}

const fkeys = [_][]const u8{ "F1", "F2", "F3", "F4", "F5", "F6", "F7", "F8", "F9", "F10", "F11", "F12" };

/// The function key of `ESC [ N ~`, or null.
fn tildeF(n: u32) ?[]const u8 {
    return switch (n) {
        11...15 => fkeys[n - 11],
        17...21 => fkeys[n - 12],
        23, 24 => fkeys[n - 13],
        else => null,
    };
}

const Step = union(enum) {
    /// Wait for more bytes.
    wait,
    /// Let the shell decoder read the sequence.
    shell,
    /// Drop `n` bytes, with an event or none.
    done: struct { n: usize, ev: ?Event },
};

/// Reads the forms of this file at the start of `b`.
fn step(a: std.mem.Allocator, b: []const u8, flush: bool) Error!Step {
    const c = b[0];
    if (c >= 0x80) {
        const n = std.unicode.utf8ByteSequenceLength(c) catch return .{ .done = .{ .n = 1, .ev = try charEvent(a, 0xFFFD, .{}) } };
        if (b.len < n) {
            // A short sequence is bad when a byte after the first is not
            // a continuation byte, or when no more bytes come.
            for (b[1..]) |x| if (x & 0xC0 != 0x80) return .{ .done = .{ .n = 1, .ev = try charEvent(a, 0xFFFD, .{}) } };
            if (!flush) return .wait;
            return .{ .done = .{ .n = 1, .ev = try charEvent(a, 0xFFFD, .{}) } };
        }
        const cp = std.unicode.utf8Decode(b[0..n]) catch return .{ .done = .{ .n = 1, .ev = try charEvent(a, 0xFFFD, .{}) } };
        return .{ .done = .{ .n = n, .ev = try charEvent(a, cp, .{}) } };
    }
    if (c != 0x1B or b.len < 2) return .shell;
    if (b[1] == 'O') {
        if (b.len < 3) return .shell;
        return switch (b[2]) {
            'P'...'S' => .{ .done = .{ .n = 3, .ev = named(fkeys[b[2] - 'P'], "", .{}) } },
            else => .shell,
        };
    }
    if (b[1] != '[') return .shell;
    if (std.mem.startsWith(u8, b, "\x1b[200~") or std.mem.startsWith(u8, "\x1b[200~", b)) return .shell;
    var j: usize = 2;
    while (j < b.len and (b[j] < 0x40 or b[j] > 0x7E)) j += 1;
    if (j >= b.len) return .shell;
    const final = b[j];
    const body = b[2..j];
    const n = j + 1;
    if (body.len > 0 and body[0] == '<') {
        if (final != 'M' and final != 'm') return .{ .done = .{ .n = n, .ev = null } };
        var p: [3]u32 = .{ 0, 1, 1 };
        var it = std.mem.splitScalar(u8, body[1..], ';');
        for (&p) |*v| v.* = std.fmt.parseInt(u32, it.next() orelse "", 10) catch v.*;
        const cb = p[0];
        const m: Mods = .{ .shift = cb & 4 != 0, .alt = cb & 8 != 0, .ctrl = cb & 16 != 0 };
        const action: []const u8 = if (cb & 64 != 0) "wheel" else if (cb & 32 != 0) "move" else if (final == 'M') "press" else "release";
        const button: u8 = if (cb & 64 != 0) @intCast(4 + (cb & 3)) else if (cb & 3 == 3) 0 else @intCast((cb & 3) + 1);
        return .{ .done = .{ .n = n, .ev = .{ .mouse = .{ .button = button, .x = @as(i64, p[1]) - 1, .y = @as(i64, p[2]) - 1, .action = action, .mods = m } } } };
    }
    if (body.len == 0 and (final == 'I' or final == 'O')) return .{ .done = .{ .n = n, .ev = .{ .focus = final == 'I' } } };
    var p: [4]u32 = .{ 1, 1, 0, 0 };
    var np: usize = 0;
    var it = std.mem.splitScalar(u8, body, ';');
    while (it.next()) |w| : (np += 1) {
        if (np == p.len) break;
        // A CSI u code can have `:` and the shifted key after it.
        const head = w[0 .. std.mem.indexOfScalar(u8, w, ':') orelse w.len];
        p[np] = std.fmt.parseInt(u32, head, 10) catch p[np];
    }
    switch (final) {
        'u' => return .{ .done = .{ .n = n, .ev = try codeEvent(a, p[0], modsOf(p[1])) } },
        't' => if (p[0] == 48 and np >= 3) return .{ .done = .{ .n = n, .ev = .{ .resize = .{ .rows = p[1], .cols = p[2] } } } },
        '~' => {
            if (p[0] == 27 and np >= 3) return .{ .done = .{ .n = n, .ev = try codeEvent(a, p[2], modsOf(p[1])) } };
            if (tildeF(p[0])) |f| return .{ .done = .{ .n = n, .ev = named(f, "", modsOf(p[1])) } };
            switch (p[0]) {
                1...8 => return .shell,
                else => {},
            }
        },
        'P'...'S' => return .{ .done = .{ .n = n, .ev = named(fkeys[final - 'P'], "", modsOf(p[1])) } },
        'A', 'B', 'C', 'D', 'H', 'F', 'Z' => return .shell,
        else => {},
    }
    // A sequence that is not a key: no event.
    return .{ .done = .{ .n = n, .ev = null } };
}

fn modsList(a: std.mem.Allocator, m: Mods) Error!Value {
    var l: [4]Value = undefined;
    var n: usize = 0;
    const names = [_][]const u8{ "Shift", "Control", "Alt", "Meta" };
    const on = [_]bool{ m.shift, m.ctrl, m.alt, m.meta };
    for (names, on) |name, b| if (b) {
        l[n] = .{ .str = name };
        n += 1;
    };
    return value.newList(a, l[0..n]);
}

fn dict(a: std.mem.Allocator, e: Event) Error!Value {
    return switch (e) {
        .key => |k| value.newList(a, &.{ .{ .str = "type" }, .{ .str = "key" }, .{ .str = "keysym" }, .{ .str = k.keysym }, .{ .str = "char" }, .{ .str = k.char }, .{ .str = "mods" }, try modsList(a, k.mods) }),
        .paste => |t| value.newList(a, &.{ .{ .str = "type" }, .{ .str = "paste" }, .{ .str = "text" }, .{ .str = t } }),
        .mouse => |m| value.newList(a, &.{ .{ .str = "type" }, .{ .str = "mouse" }, .{ .str = "button" }, .{ .int = m.button }, .{ .str = "x" }, .{ .int = m.x }, .{ .str = "y" }, .{ .int = m.y }, .{ .str = "action" }, .{ .str = m.action }, .{ .str = "mods" }, try modsList(a, m.mods) }),
        .focus => |in| value.newList(a, &.{ .{ .str = "type" }, .{ .str = "focus" }, .{ .str = "focus" }, .{ .str = if (in) "in" else "out" } }),
        .resize => |r| value.newList(a, &.{ .{ .str = "type" }, .{ .str = "resize" }, .{ .str = "rows" }, .{ .int = r.rows }, .{ .str = "cols" }, .{ .int = r.cols } }),
    };
}

/// `ztcl::keys decode bytes ?-flush?`: a list of the events and the
/// bytes that wait for more.
fn cmdDecode(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    const usage = "ztcl::keys decode bytes ?-flush?";
    if (argv.len != 2 and argv.len != 3) return it.wrongArgs(usage);
    var flush = false;
    if (argv.len == 3) {
        const o = try it.str(argv[2]);
        if (!std.mem.eql(u8, o, "-flush")) return it.failCode("TCL LOOKUP INDEX option", "bad option \"{s}\": must be -flush", .{o});
        flush = true;
    }
    const bytes = try more.bytesOf(it, argv[1]);
    try stringcmd.chargeWork(it, bytes.len);
    const a = it.alloc();
    var d = keys.Decoder.init(a);
    defer d.deinit();
    try d.feed(bytes);
    var out: std.ArrayList(Value) = .empty;
    while (d.buf.items.len > 0) {
        const b = d.buf.items;
        switch (try step(a, b, flush)) {
            .wait => break,
            .done => |r| {
                std.mem.copyForwards(u8, d.buf.items, b[r.n..]);
                d.buf.items.len -= r.n;
                if (r.ev) |e| try out.append(a, try dict(a, e));
                continue;
            },
            .shell => {},
        }
        if (try d.next(false)) |k| {
            try out.append(a, try dict(a, try fromKey(a, k)));
            continue;
        }
        if (!flush) break;
        // A whole paste start waits for its end, even at a flush.
        if (std.mem.startsWith(u8, b, "\x1b[200~")) break;
        // An incomplete sequence at a flush: Escape, then the bytes
        // after it as keys.
        std.mem.copyForwards(u8, d.buf.items, b[1..]);
        d.buf.items.len -= 1;
        try out.append(a, try dict(a, named("Escape", "\x1b", .{})));
    }
    const rest = try a.dupe(u8, d.buf.items);
    return value.newList(a, &.{ try value.wrapList(a, out.items), try value.newBytes(a, rest) });
}
