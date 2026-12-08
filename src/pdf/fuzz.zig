//! A mutation fuzzer of the PDF reader: the lexer, the parser, the
//! cross-reference reader, the repair, the object streams, the filters,
//! and the page tree.
//!
//!   zig build pdf-fuzz -- [--seconds N] [--seed N]
//!
//! Each round takes a seed file and changes it: bit flips, new bytes,
//! cuts, copies of runs, and PDF tokens put in at random places (large
//! and negative numbers, references, `/Length`, `/Prev`, stream and
//! dictionary delimiters). The result goes to `Document.open`, then
//! each object loads, each stream decodes, and the page tree is walked.
//! Each step must end with a value or an error, and never with a crash,
//! a leak, or a loop without end. The test runs 10,000 inputs from a
//! fixed seed, and each filter gets random bytes.
//!
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Io = std.Io;
const doc_mod = @import("doc.zig");
const filter = @import("filter.zig");
const crypt = @import("crypt.zig");
const obj = @import("obj.zig");

const Document = doc_mod.Document;

const tokens = [_][]const u8{
    " 0 0 R ",                " 1 0 R ",                            " 99999999 0 R ",                                                                       " -1 ",
    " 4294967296 ",           " 9223372036854775807 ",              " 1e400 ",                                                                              " << ",
    " >> ",                   " [ ",                                " ] ",                                                                                  " ( ",
    " ) ",                    " < ",                                " > ",                                                                                  " /Length 0 ",
    " /Length 99999999 ",     " /Length 6 0 R ",                    " /Prev 0 ",                                                                            " /Prev 9 ",
    " stream\n",              "\nendstream ",                       " endobj ",                                                                             " obj ",
    " /Kids [1 0 R 2 0 R] ",  " /Type /Pages ",                     " /Type /ObjStm /N 9999 /First 0 ",                                                     " /W [8 8 8] ",
    " /Filter /FlateDecode ", " /Filter [/AHx /A85 /LZW /RL /Fl] ", " /DecodeParms << /Predictor 15 /Columns 99999999 /Colors 64 /BitsPerComponent 16 >> ", " /Index [0 99999999] ",
    " xref\n0 1\n",           " trailer ",                          " startxref\n0\n",                                                                      " %%EOF ",
    " /XRefStm 0 ",           "#",                                  "\\",                                                                                   " /Rotate 45 ",
    // The encryption dictionary: revisions, crypt filters, and lengths.
    " /R 2 ",                 " /R 6 ",                             " /R 99 ",                                                                              " /V 4 ",
    " /Length 40 ",           " /Length 7 ",                        " /CF << /StdCF << /CFM /AESV2 >> >> ",                                                 " /StmF /Identity ",
    " /StrF /StdCF ",         " /CFM /AESV3 ",                      " /CFM /V2 ",                                                                           " /EFF /StdCF ",
    " /Encrypt 6 0 R ",       " /Encrypt << >> ",                   " /Filter /Crypt ",                                                                     " /EncryptMetadata false ",
    " /U <00> ",              " /O () ",                            " /ByteRange [0 1 2 3] ",                                                               " /Type /EmbeddedFile ",
};

fn mutate(r: std.Random, buf: *std.ArrayList(u8), gpa: std.mem.Allocator) !void {
    const rounds = 1 + r.uintLessThan(usize, 6);
    for (0..rounds) |_| {
        const n = buf.items.len;
        if (n == 0) return;
        const i = r.uintLessThan(usize, n);
        switch (r.uintLessThan(u8, 8)) {
            0 => buf.items[i] ^= @as(u8, 1) << r.int(u3),
            1 => buf.items[i] = r.int(u8),
            2 => buf.shrinkRetainingCapacity(i),
            3 => {
                // A copy of a run to another place.
                const j = r.uintLessThan(usize, n);
                const k = @min(r.uintLessThan(usize, 64) + 1, n - @max(i, j));
                var tmp: [64]u8 = undefined;
                @memcpy(tmp[0..k], buf.items[i..][0..k]);
                @memcpy(buf.items[j..][0..k], tmp[0..k]);
            },
            4, 5 => {
                const tok = tokens[r.uintLessThan(usize, tokens.len)];
                if (n + tok.len > 1 << 20) return;
                try buf.insertSlice(gpa, i, tok);
            },
            6 => {
                // A digit changed: offsets, lengths, and counts.
                if (std.ascii.isDigit(buf.items[i])) buf.items[i] = '0' + r.uintLessThan(u8, 10);
            },
            else => {
                // A run removed.
                const k = @min(r.uintLessThan(usize, 32) + 1, n - i);
                std.mem.copyForwards(u8, buf.items[i .. n - k], buf.items[i + k .. n]);
                buf.shrinkRetainingCapacity(n - k);
            },
        }
    }
}

/// Opens the bytes and reads all that the reader can reach.
pub fn exercise(gpa: std.mem.Allocator, bytes: []const u8) void {
    const d = Document.open(gpa, bytes, .{ .max_stream = 1 << 20 }) catch return;
    defer d.deinit();
    var nums: std.ArrayList(u32) = .empty;
    defer nums.deinit(gpa);
    var it = d.entries.keyIterator();
    while (it.next()) |k| nums.append(gpa, k.*) catch return;
    for (nums.items) |n| {
        const o = d.load(.{ .num = n, .gen = 0 }) orelse continue;
        if (o == .stream) _ = d.streamDecode(o.stream) catch {};
    }
    const pages = d.pageList() catch return;
    for (pages) |p| {
        _ = d.box(p.dict, "CropBox");
        if (p.dict.get("Contents")) |c| {
            const v = d.resolve(c);
            if (v == .stream) _ = d.streamDecode(v.stream) catch {};
        }
    }
}

// ---- Seeds ----

/// Data as a zlib stream of stored deflate blocks.
fn stored(gpa: std.mem.Allocator, out: *std.ArrayList(u8), data: []const u8) !void {
    try out.appendSlice(gpa, &.{ 0x78, 0x01 });
    try out.append(gpa, 1);
    const len: u16 = @intCast(data.len);
    try out.appendSlice(gpa, &std.mem.toBytes(std.mem.nativeToLittle(u16, len)));
    try out.appendSlice(gpa, &std.mem.toBytes(std.mem.nativeToLittle(u16, ~len)));
    try out.appendSlice(gpa, data);
    try out.appendSlice(gpa, &.{ 0, 0, 0, 0 });
}

/// The seed files: a table, a cross-reference stream with an object
/// stream, and a hybrid file.
/// A file encrypted with revision `r` and an empty user password: an
/// encrypted title, a content stream, and an object stream for r 4.
fn encryptedSeed(gpa: std.mem.Allocator, r: u8) ![]u8 {
    var rand: [64]u8 = undefined;
    for (&rand, 0..) |*x, i| x.* = @intCast((i * 31 + r) % 256);
    const id0 = "0123456789abcdef";
    const m = crypt.create(r, "", "owner", crypt.permissionBits(&.{ .print, .copy }), id0, &rand);
    const s = &m.security;
    var b: std.ArrayList(u8) = .empty;
    errdefer b.deinit(gpa);
    try b.appendSlice(gpa, "%PDF-1.7\n");
    var offs: [7]usize = @splat(0);
    offs[1] = b.items.len;
    try b.appendSlice(gpa, "1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj\n");
    offs[2] = b.items.len;
    try b.appendSlice(gpa, "2 0 obj << /Type /Pages /Kids [3 0 R] /Count 1 /MediaBox [0 0 200 100] >> endobj\n");
    offs[3] = b.items.len;
    try b.appendSlice(gpa, "3 0 obj << /Type /Page /Parent 2 0 R /Contents 4 0 R /Resources << /Font << /F1 << /Type /Font /Subtype /Type1 /BaseFont /Helvetica >> >> >> >> endobj\n");
    offs[4] = b.items.len;
    const content = try s.encrypt(gpa, s.stm, 4, 0, "BT /F1 12 Tf 10 50 Td (Hidden text) Tj ET", @splat(5));
    defer gpa.free(content);
    try b.print(gpa, "4 0 obj << /Length {d} >> stream\n", .{content.len});
    try b.appendSlice(gpa, content);
    try b.appendSlice(gpa, "\nendstream endobj\n");
    offs[5] = b.items.len;
    const title = try s.encrypt(gpa, s.str, 5, 0, "A locked seed", @splat(6));
    defer gpa.free(title);
    try b.print(gpa, "5 0 obj << /Title <{x}> >> endobj\n", .{title});
    offs[6] = b.items.len;
    const r6 = m.ou_len == 48;
    try b.print(gpa, "6 0 obj << /Filter /Standard /V {d} /R {d} /Length {d} /P {d} /O <{x}> /U <{x}>", .{
        @as(u8, if (r6) 5 else if (r == 4) 4 else if (r == 3) 2 else 1), r, @as(u16, if (r6) 256 else if (r == 2) 40 else 128), s.p, m.o[0..m.ou_len], m.u[0..m.ou_len],
    });
    if (r >= 4) try b.print(gpa, " /CF << /StdCF << /CFM /{s} >> >> /StmF /StdCF /StrF /StdCF", .{if (r6) "AESV3" else "AESV2"});
    if (r6) try b.print(gpa, " /OE <{x}> /UE <{x}> /Perms <{x}>", .{ &m.oe, &m.ue, &m.perms });
    try b.appendSlice(gpa, " >> endobj\n");
    const xref = b.items.len;
    try b.appendSlice(gpa, "xref\n0 7\n0000000000 65535 f \n");
    for (1..7) |i| try b.print(gpa, "{d:0>10} 00000 n \n", .{offs[i]});
    try b.print(gpa, "trailer << /Size 7 /Root 1 0 R /Info 5 0 R /Encrypt 6 0 R /ID [<{x}> <{x}>] >>\nstartxref\n{d}\n%%EOF\n", .{ id0, id0, xref });
    return b.toOwnedSlice(gpa);
}

pub fn seeds(gpa: std.mem.Allocator) ![7][]u8 {
    var out: [7][]u8 = undefined;
    out[6] = try encryptedSeed(gpa, 2);
    out[3] = try encryptedSeed(gpa, 3);
    out[4] = try encryptedSeed(gpa, 4);
    out[5] = try encryptedSeed(gpa, 6);
    // 1: a table.
    {
        var b: std.ArrayList(u8) = .empty;
        try b.appendSlice(gpa, "%PDF-1.7\n");
        var offs: [7]usize = undefined;
        offs[1] = b.items.len;
        try b.appendSlice(gpa, "1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj\n");
        offs[2] = b.items.len;
        try b.appendSlice(gpa, "2 0 obj << /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 /MediaBox [0 0 200 100] >> endobj\n");
        offs[3] = b.items.len;
        try b.appendSlice(gpa, "3 0 obj << /Type /Page /Parent 2 0 R /Contents 5 0 R /Resources << /Font << /F1 << /Type /Font /Subtype /Type1 /BaseFont /Helvetica >> >> >> >> endobj\n");
        offs[4] = b.items.len;
        try b.appendSlice(gpa, "4 0 obj << /Type /Page /Parent 2 0 R /Contents [5 0 R] /Rotate 90 >> endobj\n");
        offs[5] = b.items.len;
        try b.appendSlice(gpa, "5 0 obj << /Length 6 0 R /Filter /ASCIIHexDecode >> stream\n42 54 20 2F 46 31 20 31 32 20 54 66 20 28 48 69 29 20 54 6A 20 45 54>\nendstream endobj\n");
        offs[6] = b.items.len;
        try b.appendSlice(gpa, "6 0 obj 69 endobj\n");
        const xref = b.items.len;
        try b.appendSlice(gpa, "xref\n0 7\n0000000000 65535 f \n");
        for (1..7) |i| try b.print(gpa, "{d:0>10} 00000 n \n", .{offs[i]});
        try b.print(gpa, "trailer << /Size 7 /Root 1 0 R /Info << /Title (A seed) >> >>\nstartxref\n{d}\n%%EOF\n", .{xref});
        out[0] = try b.toOwnedSlice(gpa);
    }
    // 2: a cross-reference stream and an object stream with Flate and
    // the PNG Up predictor.
    {
        var b: std.ArrayList(u8) = .empty;
        defer b.deinit(gpa);
        try b.appendSlice(gpa, "%PDF-1.5\n");
        const o1 = "<< /Type /Catalog /Pages 2 0 R >>";
        const o2 = "<< /Type /Pages /Kids [3 0 R] /Count 1 >>";
        const head = std.fmt.comptimePrint("1 0 2 {d} ", .{o1.len + 1});
        const stm_body = head ++ o1 ++ " " ++ o2;
        const off3 = b.items.len;
        try b.appendSlice(gpa, "3 0 obj << /Type /Page /Parent 2 0 R /MediaBox [0 0 50 50] >> endobj\n");
        const off4 = b.items.len;
        var data: std.ArrayList(u8) = .empty;
        defer data.deinit(gpa);
        try stored(gpa, &data, stm_body);
        try b.print(gpa, "4 0 obj << /Type /ObjStm /N 2 /First {d} /Filter /FlateDecode /Length {d} >> stream\n", .{ head.len, data.items.len });
        try b.appendSlice(gpa, data.items);
        try b.appendSlice(gpa, "\nendstream endobj\n");
        const off5 = b.items.len;
        // Rows of 1 + 4 + 1 bytes: type, offset or stream, index.
        const rows = [_][6]u8{
            .{ 0, 0, 0, 0, 0, 0 },
            .{ 2, 0, 0, 0, 4, 0 },
            .{ 2, 0, 0, 0, 4, 1 },
            .{ 1, 0, 0, 0, @intCast(off3), 0 },
            .{ 1, 0, 0, @intCast(off4 >> 8), @intCast(off4 & 0xff), 0 },
            .{ 1, 0, 0, @intCast(off5 >> 8), @intCast(off5 & 0xff), 0 },
        };
        // The PNG Up predictor: each row is the difference from the one above.
        var raw: std.ArrayList(u8) = .empty;
        defer raw.deinit(gpa);
        for (rows, 0..) |row, y| {
            try raw.append(gpa, 2);
            for (0..6) |x| try raw.append(gpa, row[x] -% (if (y > 0) rows[y - 1][x] else 0));
        }
        data.clearRetainingCapacity();
        try stored(gpa, &data, raw.items);
        try b.print(gpa, "5 0 obj << /Type /XRef /Size 6 /W [1 4 1] /Root 1 0 R /Filter /FlateDecode /DecodeParms << /Predictor 12 /Columns 6 >> /Length {d} >> stream\n", .{data.items.len});
        try b.appendSlice(gpa, data.items);
        try b.print(gpa, "\nendstream endobj\nstartxref\n{d}\n%%EOF\n", .{off5});
        out[1] = try b.toOwnedSlice(gpa);
    }
    // 3: the table file with an update that appends a section with a
    // /Prev, an LZW stream, and an ASCII85 one.
    {
        var b: std.ArrayList(u8) = .empty;
        try b.appendSlice(gpa, out[0]);
        const prev = std.mem.lastIndexOf(u8, out[0], "startxref\n").? + "startxref\n".len;
        const prev_off = std.fmt.parseInt(usize, std.mem.trim(u8, out[0][prev..std.mem.indexOfPos(u8, out[0], prev, "\n").?], " "), 10) catch 0;
        const off7 = b.items.len;
        try b.appendSlice(gpa, "7 0 obj << /Length 9 /Filter /LZWDecode >> stream\n\x80\x0b\x60\x50\x22\x0c\x0c\x85\x01\nendstream endobj\n");
        const off8 = b.items.len;
        try b.appendSlice(gpa, "8 0 obj << /Filter /ASCII85Decode >> stream\n87cURD]i,\"Ebo7~>\nendstream endobj\n");
        const xref = b.items.len;
        try b.print(gpa, "xref\n7 2\n{d:0>10} 00000 n \n{d:0>10} 00000 n \ntrailer << /Size 9 /Root 1 0 R /Prev {d} >>\nstartxref\n{d}\n%%EOF\n", .{ off7, off8, prev_off, xref });
        out[2] = try b.toOwnedSlice(gpa);
    }
    return out;
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var seconds: u64 = 10;
    var seed: u64 = 1;
    var k: usize = 1;
    while (k + 1 < args.len) : (k += 2) {
        const v = std.fmt.parseInt(u64, args[k + 1], 10) catch 0;
        if (std.mem.eql(u8, args[k], "--seconds")) {
            seconds = v;
        } else if (std.mem.eql(u8, args[k], "--seed")) {
            seed = v;
        } else {
            std.debug.print("usage: pdf-fuzz [--seconds N] [--seed N]\n", .{});
            std.process.exit(2);
        }
    }
    const ss = try seeds(gpa);
    defer {
        for (ss) |s| gpa.free(s);
    }
    var prng = std.Random.DefaultPrng.init(seed);
    const r = prng.random();
    const start = Io.Clock.awake.now(io);
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(gpa);
    var rounds: u64 = 0;
    while (true) : (rounds += 1) {
        if (rounds % 256 == 0) {
            const secs = @divFloor(start.untilNow(io, .awake).toNanoseconds(), std.time.ns_per_s);
            if (secs >= seconds) break;
        }
        buf.clearRetainingCapacity();
        try buf.appendSlice(gpa, ss[r.uintLessThan(usize, ss.len)]);
        try mutate(r, &buf, gpa);
        exercise(gpa, buf.items);
    }
    std.debug.print("{d} rounds, {d} s\n", .{ rounds, seconds });
}

const t = std.testing;

test "the seeds open, with their pages and streams" {
    const ss = try seeds(t.allocator);
    defer for (ss) |s| t.allocator.free(s);
    for (ss, 0..) |s, i| {
        const d = try Document.open(t.allocator, s, .{});
        defer d.deinit();
        try t.expect(!d.repaired);
        const pages = try d.pageList();
        try t.expectEqual(@as(usize, if (i == 0 or i == 2) 2 else 1), pages.len);
    }
    // The encrypted seeds: RC4 of revisions 3 and 2, and AES-128 and
    // AES-256, with an empty user password and "owner".
    for ([_]usize{ 3, 4, 5, 6 }) |i| {
        for ([_][]const u8{ "", "owner" }) |pw| {
            const e = try Document.open(t.allocator, ss[i], .{ .password = pw });
            defer e.deinit();
            try t.expectEqual(pw.len > 0, e.security.?.owner);
            const info = e.resolve(e.trailer.get("Info").?).dict;
            try t.expectEqualStrings("A locked seed", info.get("Title").?.string);
            const c = e.load(.{ .num = 4, .gen = 0 }).?.stream;
            try t.expectEqualStrings("BT /F1 12 Tf 10 50 Td (Hidden text) Tj ET", try e.streamData(c));
        }
        try t.expectError(error.Password, Document.open(t.allocator, ss[i], .{ .password = "wrong" }));
    }
    // The object stream and the predictor of seed 2.
    const d = try Document.open(t.allocator, ss[1], .{});
    defer d.deinit();
    try t.expect(d.catalog().?.get("Pages") != null);
    try t.expectEqual(@as(f64, 50), (try d.pageList())[0].media_box[2]);
    // The LZW and ASCII85 streams of the update of seed 3.
    const d3 = try Document.open(t.allocator, ss[2], .{});
    defer d3.deinit();
    const s7 = d3.load(.{ .num = 7, .gen = 0 }).?.stream;
    try t.expectEqualSlices(u8, &.{ 45, 45, 45, 45, 45, 65, 45, 45, 45, 66 }, try d3.streamData(s7));
    try t.expectEqualStrings("Hello World", try d3.streamData(d3.load(.{ .num = 8, .gen = 0 }).?.stream));
}

test "10,000 fuzz inputs from a fixed seed" {
    const ss = try seeds(t.allocator);
    defer for (ss) |s| t.allocator.free(s);
    var prng = std.Random.DefaultPrng.init(0x7064_6621);
    const r = prng.random();
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(t.allocator);
    for (0..10_000) |round| {
        buf.clearRetainingCapacity();
        if (round % 16 == 0) {
            // Random bytes after a header.
            try buf.appendSlice(t.allocator, "%PDF-1.7\n");
            const n = r.uintLessThan(usize, 2048);
            try buf.ensureUnusedCapacity(t.allocator, n);
            for (0..n) |_| buf.appendAssumeCapacity(r.int(u8));
        } else {
            try buf.appendSlice(t.allocator, ss[r.uintLessThan(usize, ss.len)]);
            try mutate(r, &buf, t.allocator);
        }
        exercise(t.allocator, buf.items);
    }
}

test "each filter takes random bytes and random parameters" {
    var prng = std.Random.DefaultPrng.init(0x6669_6c74);
    const r = prng.random();
    const names = [_][]const u8{ "FlateDecode", "LZWDecode", "ASCII85Decode", "ASCIIHexDecode", "RunLengthDecode" };
    var in: [1024]u8 = undefined;
    for (0..20_000) |_| {
        const n = r.uintLessThan(usize, in.len);
        r.bytes(in[0..n]);
        // A valid zlib header half of the time, so the deflate decoder
        // reads past it.
        if (n >= 2 and r.boolean()) {
            in[0] = 0x78;
            in[1] = 0x9c;
        }
        const preds = [_]i64{ 1, 2, 10, 11, 12, 13, 14, 15, 99 };
        const parms: obj.Dict = .{
            .keys = &.{ "Predictor", "Columns", "Colors", "BitsPerComponent", "EarlyChange" },
            .vals = &.{
                .{ .int = preds[r.uintLessThan(usize, preds.len)] },
                .{ .int = r.intRangeAtMost(i64, -5, 300) },
                .{ .int = r.intRangeAtMost(i64, -5, 70) },
                .{ .int = r.intRangeAtMost(i64, 0, 17) },
                .{ .int = r.intRangeAtMost(i64, 0, 1) },
            },
        };
        const f = names[r.uintLessThan(usize, names.len)];
        const res = filter.decode(t.allocator, in[0..n], &.{.{ .name = f, .parms = if (r.boolean()) parms else null }}, 1 << 16) catch continue;
        t.allocator.free(res.data);
    }
}
