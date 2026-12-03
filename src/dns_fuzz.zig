//! The fuzz run of the DNS client (`dns.zig`, ztcl#1279).
//!
//!   zig build dns-fuzz -- --seconds N [--seed S]
//!
//! Each round writes a good answer with a random CNAME chain, random
//! records, and compression pointers, and checks the addresses that
//! `parseAnswer` gives against the ones of the writer. It then reads
//! random changes of that answer and random bytes with `parseAnswer`
//! and `readName`, and random text with `parseResolvConf`: each one
//! ends with a result and stays in its bounds. ReleaseSafe checks each
//! bound and each integer, and the allocator checks for leaks.
//!
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const dns = @import("dns.zig");
const sys = @import("sys.zig");

const labels = [_][]const u8{ "a", "b", "www", "example", "com", "x", "cdn", "local" };

/// A random name of 1 to 4 labels from a small set, so that names
/// often match.
fn randomName(r: std.Random, buf: []u8) []const u8 {
    var w: usize = 0;
    const n = 1 + r.uintLessThan(usize, 4);
    for (0..n) |i| {
        if (i > 0) {
            buf[w] = '.';
            w += 1;
        }
        const l = labels[r.uintLessThan(usize, labels.len)];
        @memcpy(buf[w..][0..l.len], l);
        w += l.len;
    }
    return buf[0..w];
}

const Msg = struct {
    buf: [1232]u8 = undefined,
    len: usize = 0,

    fn put(m: *Msg, bytes: []const u8) error{Full}!void {
        if (m.len + bytes.len > m.buf.len) return error.Full;
        @memcpy(m.buf[m.len..][0..bytes.len], bytes);
        m.len += bytes.len;
    }

    fn put16(m: *Msg, v: u16) error{Full}!void {
        var b: [2]u8 = undefined;
        std.mem.writeInt(u16, &b, v, .big);
        try m.put(&b);
    }

    /// A name: the pointer to the question (offset 12) when `name` is
    /// the question and `ptr`, else the labels.
    fn name(m: *Msg, n: []const u8, question: []const u8, ptr: bool) error{Full}!void {
        if (ptr and std.mem.eql(u8, n, question)) return m.put16(0xc000 | 12);
        var it = std.mem.splitScalar(u8, n, '.');
        while (it.next()) |l| {
            try m.put(&.{@intCast(l.len)});
            try m.put(l);
        }
        try m.put(&.{0});
    }
};

const Want = struct {
    addrs: [dns.max_addrs]sys.Addr = undefined,
    len: usize = 0,
    bad: bool = false,
};

/// Writes an answer for `question` and `qtype` into `m`, and the result
/// that `parseAnswer` must give into `want`.
fn writeAnswer(r: std.Random, m: *Msg, id: u16, question: []const u8, qtype: u16, want: *Want) error{Full}!void {
    var names: [12][64]u8 = undefined;
    var chain: [12][]const u8 = undefined;
    // The chain: question -> c1 -> ... -> last, with distinct names.
    const steps = r.uintLessThan(usize, 11);
    chain[0] = question;
    for (1..steps + 1) |i| {
        chain[i] = std.fmt.bufPrint(&names[i], "c{d}.chain", .{i}) catch unreachable;
    }
    const last = chain[steps];
    want.bad = steps > 8;
    const ptr = r.boolean();

    // The records, in a random order of kinds: the CNAME chain, the
    // addresses of `last`, and others of other names and types.
    const Kind = enum { cname, addr, other_addr, other_type };
    var recs: [48]struct { kind: Kind, step: usize } = undefined;
    var n: usize = 0;
    for (0..steps) |s| {
        recs[n] = .{ .kind = .cname, .step = s };
        n += 1;
    }
    const extra = r.uintLessThan(usize, recs.len - n);
    for (0..extra) |_| {
        recs[n] = .{ .kind = switch (r.uintLessThan(u8, 4)) {
            0, 1 => .addr,
            2 => .other_addr,
            else => .other_type,
        }, .step = 0 };
        n += 1;
    }
    r.shuffle(@TypeOf(recs[0]), recs[0..n]);

    try m.put16(id);
    try m.put16(0x8180);
    try m.put16(1);
    try m.put16(@intCast(n));
    try m.put16(0);
    try m.put16(0);
    try m.name(question, question, false);
    try m.put16(qtype);
    try m.put16(1);
    for (recs[0..n]) |rec| {
        switch (rec.kind) {
            .cname => {
                try m.name(chain[rec.step], question, ptr);
                try m.put16(dns.type_cname);
                try m.put16(1);
                try m.put(&.{ 0, 0, 0, 60 });
                var t: Msg = .{};
                try t.name(chain[rec.step + 1], question, false);
                try m.put16(@intCast(t.len));
                try m.put(t.buf[0..t.len]);
            },
            .addr, .other_addr => {
                var other: [64]u8 = undefined;
                const owner = if (rec.kind == .addr) last else randomName(r, &other);
                const kind = if (r.boolean()) dns.type_a else dns.type_aaaa;
                const size: usize = if (kind == dns.type_a) 4 else 16;
                try m.name(owner, question, ptr);
                try m.put16(kind);
                try m.put16(1);
                try m.put(&.{ 0, 0, 0, 60 });
                try m.put16(@intCast(size));
                var data: [16]u8 = undefined;
                r.bytes(&data);
                try m.put(data[0..size]);
                // The same name in another case is the same name.
                const match = std.ascii.eqlIgnoreCase(owner, last);
                if (match and kind == qtype and want.len < dns.max_addrs) {
                    var addr: sys.Addr = .{ .v6 = kind == dns.type_aaaa };
                    @memcpy(addr.bytes[0..size], data[0..size]);
                    want.addrs[want.len] = addr;
                    want.len += 1;
                }
            },
            .other_type => {
                try m.name(last, question, ptr);
                try m.put16(16); // TXT
                try m.put16(1);
                try m.put(&.{ 0, 0, 0, 60 });
                try m.put16(3);
                try m.put(&.{ 2, 'h', 'i' });
            },
        }
    }
}

/// One round. `a` must check for leaks.
pub fn round(a: std.mem.Allocator, r: std.Random) !void {
    var qbuf: [64]u8 = undefined;
    const question = randomName(r, &qbuf);
    const qtype = if (r.boolean()) dns.type_a else dns.type_aaaa;
    const id = r.int(u16);
    var m: Msg = .{};
    var want: Want = .{};
    writeAnswer(r, &m, id, question, qtype, &want) catch return; // too big for one message
    var out: std.ArrayList(sys.Addr) = .empty;
    defer out.deinit(a);
    const got = try dns.parseAnswer(a, m.buf[0..m.len], id, question, qtype, &out);
    if (want.bad) {
        if (got != .bad) return error.ChainNotBad;
    } else {
        if (got != .addrs) return error.GoodAnswerNotRead;
        if (out.items.len != want.len) return error.AddressCount;
        for (out.items, want.addrs[0..want.len]) |x, y| {
            if (x.v6 != y.v6 or !std.mem.eql(u8, &x.bytes, &y.bytes)) return error.AddressMismatch;
        }
    }

    // Changes of the good answer, then random bytes.
    var bad = m;
    for (0..1 + r.uintLessThan(usize, 8)) |_| {
        if (bad.len == 0) break;
        const at = r.uintLessThan(usize, bad.len);
        switch (r.uintLessThan(u8, 4)) {
            0 => bad.buf[at] ^= @as(u8, 1) << r.int(u3),
            1 => bad.buf[at] = r.int(u8),
            2 => bad.len = at,
            else => bad.buf[at] = 0xc0 | r.uintLessThan(u8, 4),
        }
    }
    try check(a, bad.buf[0..bad.len], id, question, qtype);
    var junk: [600]u8 = undefined;
    const jl = r.uintLessThan(usize, junk.len + 1);
    r.bytes(junk[0..jl]);
    if (jl >= 2 and r.boolean()) std.mem.writeInt(u16, junk[0..2], id, .big);
    if (jl >= 4 and r.boolean()) junk[2] |= 0x80;
    try check(a, junk[0..jl], id, question, qtype);

    // A resolv.conf text from random words.
    const words = [_][]const u8{ "nameserver", " ", "\t", "\n", "\r", "#", ";", "1.2.3.4", "::1", "fe80::1%eth0", "search", "x", "300.1.1.1", "::ffff:1.2.3.4", "domain", "" };
    var text: [400]u8 = undefined;
    var tl: usize = 0;
    while (tl + 16 < text.len and r.uintLessThan(u8, 40) != 0) {
        const w = words[r.uintLessThan(usize, words.len)];
        @memcpy(text[tl..][0..w.len], w);
        tl += w.len;
    }
    var servers: dns.Servers = .{};
    dns.parseResolvConf(text[0..tl], &servers);
    if (servers.len > dns.max_servers) return error.TooManyServers;
    for (servers.slice()) |s| if (s.port != 53) return error.ServerPort;
}

/// `parseAnswer` and `readName` on a message that may be bad: each one
/// ends, and stays in its bounds.
fn check(a: std.mem.Allocator, msg: []const u8, id: u16, question: []const u8, qtype: u16) !void {
    var out: std.ArrayList(sys.Addr) = .empty;
    defer out.deinit(a);
    _ = try dns.parseAnswer(a, msg, id, question, qtype, &out);
    if (out.items.len > dns.max_addrs) return error.TooManyAddresses;
    var pos: usize = 0;
    while (pos < msg.len) : (pos += 1) {
        var n: dns.NameBuf = .{};
        if (dns.readName(msg, pos, &n)) |after| {
            if (after > msg.len or after <= pos) return error.NameEnd;
            if (n.len > 255) return error.NameLength;
        }
    }
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var seconds: u64 = 10;
    var seed: u64 = 1;
    var i: usize = 1;
    while (i + 1 < args.len) : (i += 2) {
        if (std.mem.eql(u8, args[i], "--seconds")) seconds = try std.fmt.parseInt(u64, args[i + 1], 10) else if (std.mem.eql(u8, args[i], "--seed")) seed = try std.fmt.parseInt(u64, args[i + 1], 10) else return error.BadOption;
    }
    var dbg: std.heap.DebugAllocator(.{}) = .init;
    defer if (dbg.deinit() == .leak) @panic("dns-fuzz: a leak");
    var prng = std.Random.DefaultPrng.init(seed);
    const meter = @import("meter.zig");
    const end = meter.monoNs() + seconds * std.time.ns_per_s;
    var rounds: usize = 0;
    while (meter.monoNs() < end) : (rounds += 1) try round(dbg.allocator(), prng.random());
    std.debug.print("dns-fuzz: {d} rounds, seed {d}\n", .{ rounds, seed });
}
