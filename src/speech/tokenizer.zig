//! The tokens of a speech model to text, from a `tokenizer.json` of
//! Hugging Face (the BPE model of SentencePiece with byte fallback).
//!
//! `parse` reads `model.vocab` (a piece for each id) and `added_tokens`
//! (the special tokens). `decode` skips each special token, writes the
//! byte of each piece `<0xNN>`, changes the mark `▁` (U+2581) to a
//! space, and removes the first space, as the decoder chain `Replace`,
//! `ByteFallback`, `Fuse`, `Strip` of the file does. The model only
//! decodes, so the merges are not read.
//!
//! The file is hostile input: each id has a bound, each piece a length
//! bound, and an id with no piece decodes to nothing.
//!
//! A file with the decoder `ByteLevel` (the BPE of GPT-2, as in Whisper)
//! decodes each character of a piece to one byte by the inverse of the
//! table `bytes_to_unicode` of GPT-2: the printable bytes are their own
//! character, and the other bytes are U+0100 and on, in byte order.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");

pub const Error = error{BadTokenizer} || std.mem.Allocator.Error;

/// The largest vocabulary: 1,048,576 ids.
pub const max_vocab = 1 << 20;

pub const Tokenizer = struct {
    arena: std.heap.ArenaAllocator,
    pieces: [][]const u8,
    special: []bool,
    ids: std.StringHashMapUnmanaged(u32) = .empty,
    byte_level: bool = false,
    /// The rank of each merge "A\x00B" of `model.merges`, for `encode`.
    ranks: std.StringHashMapUnmanaged(u32) = .empty,

    pub fn deinit(t: *Tokenizer) void {
        t.arena.deinit();
    }

    /// The id of a piece or a special token, such as `<|en|>`.
    pub fn id(t: *const Tokenizer, piece: []const u8) ?u32 {
        return t.ids.get(piece);
    }

    /// The ids of one word (already normalized, with its `▁`) by the BPE
    /// merges, from the characters up, the lowest rank first. A piece
    /// that is not in the vocabulary goes to its bytes `<0xNN>`; a byte
    /// with no piece is dropped. The longest word is 256 bytes.
    pub fn encode(t: *const Tokenizer, gpa: std.mem.Allocator, word: []const u8, out: *std.ArrayList(u32)) !void {
        if (word.len == 0 or word.len > 256) return;
        var syms: std.ArrayList([]const u8) = .empty;
        defer syms.deinit(gpa);
        var i: usize = 0;
        while (i < word.len) {
            const n = std.unicode.utf8ByteSequenceLength(word[i]) catch 1;
            const end = @min(word.len, i + n);
            try syms.append(gpa, word[i..end]);
            i = end;
        }
        var key: std.ArrayList(u8) = .empty;
        defer key.deinit(gpa);
        while (syms.items.len > 1) {
            var best: ?usize = null;
            var best_rank: u32 = std.math.maxInt(u32);
            for (0..syms.items.len - 1) |j| {
                key.clearRetainingCapacity();
                try key.appendSlice(gpa, syms.items[j]);
                try key.append(gpa, 0);
                try key.appendSlice(gpa, syms.items[j + 1]);
                if (t.ranks.get(key.items)) |r| if (r < best_rank) {
                    best_rank = r;
                    best = j;
                };
            }
            const j = best orelse break;
            // The two pieces are next to each other in `word`.
            const a = syms.items[j];
            const b = syms.items[j + 1];
            syms.items[j] = a.ptr[0 .. a.len + b.len];
            _ = syms.orderedRemove(j + 1);
        }
        for (syms.items) |p| {
            if (t.ids.get(p)) |id_| {
                try out.append(gpa, id_);
                continue;
            }
            for (p) |b| {
                var buf: [6]u8 = undefined;
                const name = std.fmt.bufPrint(&buf, "<0x{X:0>2}>", .{b}) catch unreachable;
                if (t.ids.get(name)) |id_| try out.append(gpa, id_);
            }
        }
    }

    pub fn isSpecial(t: *const Tokenizer, i: u32) bool {
        return i < t.special.len and t.special[i];
    }

    /// Appends the text of `tokens` to `out`.
    pub fn decode(t: *const Tokenizer, gpa: std.mem.Allocator, tokens: []const u32, out: *std.ArrayList(u8)) !void {
        const start = out.items.len;
        for (tokens) |i| {
            if (i >= t.pieces.len or t.special[i]) continue;
            const p = t.pieces[i];
            if (t.byte_level) {
                const view = std.unicode.Utf8View.init(p) catch continue;
                var cps = view.iterator();
                while (cps.nextCodepoint()) |cp| if (gpt2Byte(cp)) |b| try out.append(gpa, b);
                continue;
            }
            if (byteOf(p)) |b| {
                try out.append(gpa, b);
                continue;
            }
            var rest = p;
            while (rest.len > 0) {
                if (std.mem.startsWith(u8, rest, "\u{2581}")) {
                    try out.append(gpa, ' ');
                    rest = rest[3..];
                } else {
                    try out.append(gpa, rest[0]);
                    rest = rest[1..];
                }
            }
        }
        if (out.items.len > start and out.items[start] == ' ') _ = out.orderedRemove(start);
    }
};

fn printable(b: u8) bool {
    return (b >= 33 and b <= 126) or (b >= 161 and b <= 172) or b >= 174;
}

/// The byte of a character of a piece of the byte-level BPE.
fn gpt2Byte(cp: u21) ?u8 {
    if (cp < 256) return if (printable(@intCast(cp))) @intCast(cp) else null;
    var n: u21 = 256;
    for (0..256) |b| {
        if (printable(@intCast(b))) continue;
        if (n == cp) return @intCast(b);
        n += 1;
    }
    return null;
}

/// The byte of a piece `<0xNN>`.
fn byteOf(p: []const u8) ?u8 {
    if (p.len != 6 or !std.mem.startsWith(u8, p, "<0x") or p[5] != '>') return null;
    return std.fmt.parseInt(u8, p[3..5], 16) catch null;
}

fn bad() Error {
    return error.BadTokenizer;
}

fn idOf(v: std.json.Value) Error!u32 {
    if (v != .integer or v.integer < 0 or v.integer >= max_vocab) return bad();
    return @intCast(v.integer);
}

pub fn parse(gpa: std.mem.Allocator, text: []const u8) Error!Tokenizer {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    errdefer arena.deinit();
    const a = arena.allocator();
    const root = std.json.parseFromSliceLeaky(std.json.Value, a, text, .{}) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return bad(),
    };
    if (root != .object) return bad();
    const model = root.object.get("model") orelse return bad();
    if (model != .object) return bad();
    const vocab = model.object.get("vocab") orelse return bad();
    if (vocab != .object) return bad();
    const added: []const std.json.Value = if (root.object.get("added_tokens")) |x| (if (x == .array) x.array.items else return bad()) else &.{};

    var n: usize = 0;
    var vi = vocab.object.iterator();
    while (vi.next()) |kv| n = @max(n, @as(usize, try idOf(kv.value_ptr.*)) + 1);
    for (added) |x| {
        if (x != .object) return bad();
        n = @max(n, @as(usize, try idOf(x.object.get("id") orelse return bad())) + 1);
    }
    var t: Tokenizer = .{ .arena = undefined, .pieces = try a.alloc([]const u8, n), .special = try a.alloc(bool, n) };
    @memset(t.pieces, "");
    @memset(t.special, false);
    vi = vocab.object.iterator();
    while (vi.next()) |kv| {
        const i = try idOf(kv.value_ptr.*);
        t.pieces[i] = kv.key_ptr.*;
        try t.ids.put(a, kv.key_ptr.*, i);
    }
    for (added) |x| {
        const i = try idOf(x.object.get("id").?);
        const c = x.object.get("content") orelse return bad();
        if (c != .string) return bad();
        t.pieces[i] = c.string;
        const sp = x.object.get("special");
        t.special[i] = if (sp) |s| (s == .bool and s.bool) else false;
        try t.ids.put(a, c.string, i);
    }
    if (root.object.get("decoder")) |d| {
        if (d == .object) if (d.object.get("type")) |ty| {
            t.byte_level = ty == .string and std.mem.eql(u8, ty.string, "ByteLevel");
        };
    }
    if (model.object.get("merges")) |ms| {
        if (ms != .array) return bad();
        for (ms.array.items, 0..) |x, r| {
            var pa: []const u8 = undefined;
            var pb: []const u8 = undefined;
            switch (x) {
                .array => |pair| {
                    if (pair.items.len != 2 or pair.items[0] != .string or pair.items[1] != .string) return bad();
                    pa = pair.items[0].string;
                    pb = pair.items[1].string;
                },
                .string => |str| {
                    const sp = std.mem.indexOfScalar(u8, str, ' ') orelse return bad();
                    pa = str[0..sp];
                    pb = str[sp + 1 ..];
                },
                else => return bad(),
            }
            const key = try std.mem.concat(a, u8, &.{ pa, "\x00", pb });
            const gop = try t.ranks.getOrPut(a, key);
            if (!gop.found_existing) gop.value_ptr.* = @intCast(r);
        }
    }
    t.arena = arena;
    return t;
}

test "tokenizer: decode skips special tokens and joins bytes" {
    const gpa = std.testing.allocator;
    var t = try parse(gpa,
        \\{"added_tokens":[{"id":0,"content":"<|end|>","special":true}],
        \\ "model":{"type":"BPE","vocab":{"<|end|>":0,"▁Hello":1,"▁wor":2,"ld":3,"<0xC3>":4,"<0xA9>":5}}}
    );
    defer t.deinit();
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try t.decode(gpa, &.{ 1, 2, 3, 4, 5, 0, 99 }, &out);
    try std.testing.expectEqualStrings("Hello world\u{e9}", out.items);
    try std.testing.expectEqual(@as(?u32, 0), t.id("<|end|>"));
}

test "tokenizer: byte-level pieces decode to their bytes" {
    const gpa = std.testing.allocator;
    var t = try parse(gpa,
        \\{"decoder":{"type":"ByteLevel"},"model":{"vocab":{"\u0120Hello":0,"\u00c3\u00a9":1,"\u010a":2}}}
    );
    defer t.deinit();
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try t.decode(gpa, &.{ 0, 1, 2 }, &out);
    try std.testing.expectEqualStrings("Hello\u{e9}\n", out.items);
}

test "tokenizer: encode merges by rank and falls back to bytes" {
    const gpa = std.testing.allocator;
    var t = try parse(gpa,
        \\{"model":{"vocab":{"a":0,"b":1,"ab":2,"abb":3,"<0x7A>":4},"merges":[["a","b"],"ab b"]}}
    );
    defer t.deinit();
    var out: std.ArrayList(u32) = .empty;
    defer out.deinit(gpa);
    try t.encode(gpa, "abbaz", &out);
    try std.testing.expectEqualSlices(u32, &.{ 3, 0, 4 }, out.items);
}

test "tokenizer: bad files give an error" {
    const gpa = std.testing.allocator;
    const cases = [_][]const u8{
        "{}",
        \\{"model":{"vocab":{"a":-1}}}
        ,
        \\{"model":{"vocab":{"a":99999999999}}}
        ,
        \\{"model":{"vocab":[]}}
        ,
        \\{"model":{"vocab":{}},"added_tokens":[{"id":1}]}
        ,
        "[",
    };
    for (cases) |c| try std.testing.expectError(error.BadTokenizer, parse(gpa, c));
}

test "tokenizer: fuzz of mutated files" {
    const gpa = std.testing.allocator;
    const good =
        \\{"added_tokens":[{"id":0,"content":"<|end|>","special":true}],"model":{"vocab":{"<|end|>":0,"a":1,"<0x41>":2}}}
    ;
    var prng = std.Random.DefaultPrng.init(7);
    const r = prng.random();
    var buf: [good.len]u8 = undefined;
    for (0..3000) |_| {
        @memcpy(&buf, good);
        for (0..r.intRangeAtMost(usize, 1, 3)) |_| buf[r.uintLessThan(usize, buf.len)] = r.int(u8);
        var t = parse(gpa, &buf) catch continue;
        defer t.deinit();
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(gpa);
        try t.decode(gpa, &.{ 0, 1, 2, 3, 1000 }, &out);
    }
}
