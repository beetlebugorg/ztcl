//! The fuzzer of the HTML tokenizer (src/html/, ztcl#2112).
//!
//!   zig build html-fuzz -- [--seconds N] [--count N] [--seed N]
//!
//! It makes random texts from pieces of HTML and random bytes (CR, NUL,
//! controls, bad UTF-8, noncharacters, lone surrogates) and checks each:
//!
//! - `prepare` gives the bytes of a scalar form, one byte at a time;
//! - the tokens and the errors with the vector scans of runs are those of
//!   the tokenizer with no runs (`Tokenizer.runs`), each character
//!   through `consume`;
//! - no crash, and no leak (a leak check of the debug allocator).
//!
//! Then it checks that the time is linear: for each pattern, the time of
//! 2n repeats is at most 3 times the time of n repeats. The run stops at
//! the first failure and prints the input and its seed.
//!
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Io = std.Io;
const html = @import("html");
const tk = html.tokenizer;

const pieces = [_][]const u8{
    "a",                                        "b c",                               " ",           "\t",         "\n",          "\r",        "\r\n",         "\x0c",       "\x00",        "\x01",
    "\x7f",                                     "<",                                 ">",           "</",         "/>",          "<a",        "<a b",         "<a b=c",     "<a b='c'",    "<a b=\"c\"",
    "<A B=C>",                                  "</a>",                              "<p>",         "</p>",       "<br/>",       "=",         "\"",           "'",          "`",           "&",
    "&amp",                                     "&amp;",                             "&notin;",     "&notit;",    "&#",          "&#x",       "&#65;",        "&#x41;",     "&#0;",        "&#x110000;",
    "&#xd800;",                                 "&#128;",                            "&AElig",      "<!--",       "-->",         "--!>",      "<!-",          "-",          "--",          "<!---->",
    "<!DOCTYPE",                                " html",                             " PUBLIC",     " SYSTEM",    " \"-//W3C//", "<![CDATA[", "]]>",          "<?",         "<?xml",       "?>",
    "<script>",                                 "</script",                          "<!--<script", "<style>",    "</style>",    "<title>",   "</title>",     "<textarea>", "<plaintext>", "<xmp>",
    "é",
    "\u{00a0}",                                 "\u{fffe}",                          "\u{fdd0}",    "\u{10ffff}", "\u{1f600}",   "\u{80}",    "\xed\xa0\x80", "\xc0\xaf",   "\xe0\x80",    "\xff",
    "\xf4\x90\x80\x80",                         "\xc3",
    "日本語",
    "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx", "                                 ",
};

fn gen(r: std.Random, out: *std.ArrayList(u8), a: std.mem.Allocator) !void {
    out.clearRetainingCapacity();
    const n = r.uintLessThan(usize, 60);
    for (0..n) |_| {
        if (r.uintLessThan(u8, 8) == 0) {
            try out.append(a, r.int(u8));
        } else try out.appendSlice(a, pieces[r.uintLessThan(usize, pieces.len)]);
    }
}

/// The scalar form of `prepare`: CR LF and CR as LF, and each byte that
/// starts no sequence of WTF-8 as U+FFFD.
fn prepareRef(a: std.mem.Allocator, in: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < in.len) {
        const b = in[i];
        if (b == '\r') {
            try out.append(a, '\n');
            i += if (i + 1 < in.len and in[i + 1] == '\n') 2 else 1;
            continue;
        }
        if (b < 0x80) {
            try out.append(a, b);
            i += 1;
            continue;
        }
        const n: usize = if (b >= 0xc2 and b <= 0xdf) 2 else if (b >= 0xe0 and b <= 0xef) 3 else if (b >= 0xf0 and b <= 0xf4) 4 else 0;
        var ok = n > 0 and i + n <= in.len;
        if (ok) for (in[i + 1 .. i + n]) |c| {
            if (c & 0xc0 != 0x80) ok = false;
        };
        if (ok and b == 0xe0 and in[i + 1] < 0xa0) ok = false;
        if (ok and b == 0xf0 and in[i + 1] < 0x90) ok = false;
        if (ok and b == 0xf4 and in[i + 1] > 0x8f) ok = false;
        if (ok) {
            try out.appendSlice(a, in[i .. i + n]);
            i += n;
        } else {
            try out.appendSlice(a, "\u{fffd}");
            i += 1;
        }
    }
    return out.toOwnedSlice(a);
}

/// The tokens and errors of `src` as text. Adjacent character tokens
/// join, as the two forms can cut a run in other places.
fn tokens(a: std.mem.Allocator, src: []const u8, runs: bool) ![]u8 {
    var t = tk.Tokenizer.init(a, src);
    defer t.deinit();
    t.runs = runs;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(a);
    var n: usize = 0;
    while (true) : (n += 1) {
        if (n > 4 * src.len + 16) return error.TooManyTokens;
        const tok = try t.next();
        if (tok == .character) {
            try text.appendSlice(a, tok.character);
            continue;
        }
        if (text.items.len > 0) {
            try out.print(a, "T {any}\n", .{text.items});
            text.clearRetainingCapacity();
        }
        switch (tok) {
            .character => unreachable,
            .start_tag, .end_tag => |g| {
                try out.print(a, "{s} {s} {}", .{ if (tok == .start_tag) "S" else "E", g.name, g.self_closing });
                for (g.attrs) |at| try out.print(a, " {s}={any}", .{ at.name, at.value });
                try out.append(a, '\n');
            },
            .comment => |c| try out.print(a, "C {any}\n", .{c}),
            .doctype => |d| try out.print(a, "D {?s} {?s} {?s} {}\n", .{ d.name, d.public_id, d.system_id, d.force_quirks }),
            .pi => |p| try out.print(a, "P {s} {any}\n", .{ p.target, p.data }),
            .eof => break,
        }
        // A start tag of a text element switches the state, as the tree
        // builder does, so the runs of RCDATA, RAWTEXT, script data, and
        // PLAINTEXT get their share of the inputs.
        if (tok == .start_tag) {
            const name = tok.start_tag.name;
            const st: ?tk.State = if (std.mem.eql(u8, name, "title") or std.mem.eql(u8, name, "textarea"))
                .rcdata
            else if (std.mem.eql(u8, name, "style") or std.mem.eql(u8, name, "xmp"))
                .rawtext
            else if (std.mem.eql(u8, name, "script"))
                .script_data
            else if (std.mem.eql(u8, name, "plaintext"))
                .plaintext
            else
                null;
            if (st) |s| {
                t.state = s;
                try t.setLastStartTag(name);
            }
        }
    }
    for (t.errors.items) |e| {
        if (e.offset > src.len) return error.ErrorPastEnd;
        try out.print(a, "! {s} {d}\n", .{ e.code.code(), e.offset });
    }
    return out.toOwnedSlice(a);
}

fn check(a: std.mem.Allocator, input: []const u8) !void {
    const src = try tk.prepare(a, input);
    defer if (src.ptr != input.ptr) a.free(src);
    const want_src = try prepareRef(a, input);
    defer a.free(want_src);
    if (!std.mem.eql(u8, src, want_src)) return error.PrepareDiffers;
    const fast = try tokens(a, src, true);
    defer a.free(fast);
    const slow = try tokens(a, src, false);
    defer a.free(slow);
    if (!std.mem.eql(u8, fast, slow)) {
        std.debug.print("with runs:\n{s}\nwith no runs:\n{s}\n", .{ fast, slow });
        return error.TokensDiffer;
    }
}

/// A tag of 10 to 60 attributes with names from a few letters: the
/// attributes must be the first of each name in order, with one error
/// for each other one, also past the size at which the tokenizer checks
/// with a hash set.
fn checkAttrs(a: std.mem.Allocator, r: std.Random) !void {
    var src: std.ArrayList(u8) = .empty;
    defer src.deinit(a);
    var want: std.ArrayList([]const u8) = .empty;
    defer {
        for (want.items) |w| a.free(w);
        want.deinit(a);
    }
    try src.appendSlice(a, "<a");
    var dups: usize = 0;
    const n = r.intRangeAtMost(usize, 10, 60);
    for (0..n) |_| {
        var name: [3]u8 = undefined;
        const len = r.intRangeAtMost(usize, 1, 3);
        for (name[0..len]) |*c| c.* = "abcX"[r.uintLessThan(usize, 4)];
        try src.print(a, " {s}={d}", .{ name[0..len], want.items.len });
        const low = try std.ascii.allocLowerString(a, name[0..len]);
        for (want.items) |w| {
            if (std.mem.eql(u8, w, low)) {
                dups += 1;
                a.free(low);
                break;
            }
        } else try want.append(a, low);
    }
    try src.append(a, '>');
    var t = tk.Tokenizer.init(a, src.items);
    defer t.deinit();
    const tok = try t.next();
    if (tok.start_tag.attrs.len != want.items.len) return error.AttrCount;
    for (tok.start_tag.attrs, want.items) |got, w| {
        if (!std.mem.eql(u8, got.name, w)) return error.AttrName;
    }
    if (t.errors.items.len != dups) return error.DuplicateErrors;
}

/// The best time of 3 runs of the tokenizer on n repeats of `pat`.
fn timeOf(a: std.mem.Allocator, io: Io, pat: []const u8, n: usize) !u64 {
    const s = try a.alloc(u8, pat.len * n);
    defer a.free(s);
    for (0..n) |k| @memcpy(s[k * pat.len ..][0..pat.len], pat);
    const src = try tk.prepare(a, s);
    defer if (src.ptr != s.ptr) a.free(src);
    var best: u64 = std.math.maxInt(u64);
    for (0..3) |_| {
        const t0 = Io.Clock.awake.now(io);
        var t = tk.Tokenizer.init(a, src);
        defer t.deinit();
        while (try t.next() != .eof) {}
        best = @min(best, @as(u64, @intCast(t0.untilNow(io, .awake).toNanoseconds())));
    }
    return @max(best, 1);
}

/// The best time of 3 runs on a tag of `n` attributes with distinct
/// names.
fn distinctTime(a: std.mem.Allocator, io: Io, n: usize) !u64 {
    var s: std.ArrayList(u8) = .empty;
    defer s.deinit(a);
    try s.appendSlice(a, "<a");
    for (0..n) |k| try s.print(a, " x{d}", .{k});
    try s.append(a, '>');
    var best: u64 = std.math.maxInt(u64);
    for (0..3) |_| {
        const t0 = Io.Clock.awake.now(io);
        var t = tk.Tokenizer.init(a, s.items);
        defer t.deinit();
        while (try t.next() != .eof) {}
        best = @min(best, @as(u64, @intCast(t0.untilNow(io, .awake).toNanoseconds())));
    }
    return @max(1, best);
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var count: u64 = std.math.maxInt(u64);
    var seconds: u64 = 10;
    var seed: u64 = 1;
    var k: usize = 1;
    while (k + 1 < args.len) : (k += 2) {
        const v = try std.fmt.parseInt(u64, args[k + 1], 10);
        if (std.mem.eql(u8, args[k], "--seconds")) seconds = v else if (std.mem.eql(u8, args[k], "--count")) count = v else if (std.mem.eql(u8, args[k], "--seed")) seed = v else {
            std.debug.print("usage: html-fuzz [--seconds N] [--count N] [--seed N]\n", .{});
            std.process.exit(2);
        }
    }
    if (count != std.math.maxInt(u64) and k == args.len) seconds = std.math.maxInt(u64);
    var dbg: std.heap.DebugAllocator(.{}) = .init;
    const a = dbg.allocator();
    var buf: std.ArrayList(u8) = .empty;
    const start = Io.Clock.awake.now(io);
    var i: u64 = 0;
    while (i < count) : (i += 1) {
        if (i % 256 == 0) {
            const secs = @divFloor(start.untilNow(io, .awake).toNanoseconds(), std.time.ns_per_s);
            if (secs >= seconds) break;
        }
        // One seed for each input, so a failure gives its input again.
        var prng = std.Random.DefaultPrng.init(seed +% i);
        try gen(prng.random(), &buf, a);
        checkAttrs(a, prng.random()) catch |e| {
            std.debug.print("seed {d}: {s} in a tag of many attributes\n", .{ seed +% i, @errorName(e) });
            std.process.exit(1);
        };
        check(a, buf.items) catch |e| {
            std.debug.print("seed {d}: {s}\n{any}\n", .{ seed +% i, @errorName(e), buf.items });
            std.process.exit(1);
        };
    }
    const patterns = [_][]const u8{
        "a",          "<a b=c ",    "<a b c d ", "<a b=\"",       "&amp",     "&#x41", "&a",   "<!--",
        "<!-- a --!", "<!DOCTYPE ", "<![CDATA[", "</",            "<?x ",     "<a ",
        "é",
        "\x00",       "&notin",     "<a b='&am", "<!-- - -- ---", "</a b=c ", "x\r\n", "\xff",
    };
    for (patterns) |p| {
        // A time can jump on a busy machine: a pattern fails when two
        // measures in a row grow faster than the input.
        for (0..2) |round| {
            const small = try timeOf(a, io, p, 20_000);
            const big = try timeOf(a, io, p, 40_000);
            if (big <= small * 3 or big <= 2_000_000) break;
            if (round == 1) {
                std.debug.print("pattern {any}: {d} ns for 20000 repeats, {d} ns for 40000\n", .{ p, small, big });
                std.process.exit(1);
            }
        }
    }
    // A tag of distinct attribute names: the check of duplicates must
    // take linear time.
    for (0..2) |round| {
        const few = try distinctTime(a, io, 20_000);
        const many = try distinctTime(a, io, 40_000);
        if (many <= few * 3 or many <= 2_000_000) break;
        if (round == 1) {
            std.debug.print("distinct attributes: {d} ns for 20000, {d} ns for 40000\n", .{ few, many });
            std.process.exit(1);
        }
    }
    buf.deinit(a);
    if (dbg.deinit() == .leak) {
        std.debug.print("leak\n", .{});
        std.process.exit(1);
    }
    std.debug.print("html-fuzz: {d} inputs, {d} patterns: ok\n", .{ i, patterns.len });
}
