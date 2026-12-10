//! The fuzz run of the DNS client (`dns.zig`, ztcl#1279).
//!
//!   zig build dns-fuzz -- --seconds N [--seed S]
//!
//! Each round writes an answer with a random CNAME chain, random
//! records, compression pointers, result code, TC bit, and class of the
//! question, and checks the result and the addresses that `parseAnswer`
//! gives against the ones of the writer. Random names go through
//! `buildQuery`: only a name of the DNS form gives a query. It then reads
//! random changes of that answer and random bytes with `parseAnswer`
//! and `readName`, and random text with `parseResolvConf`: each one
//! ends with a result and stays in its bounds. ReleaseSafe checks each
//! bound and each integer, and the allocator checks for leaks.
//!
//! Copyright (c) 2026 Jeremy Collins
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
    result: dns.Answer = .addrs,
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

    // The result code and the TC bit (ztcl#1303 review): a wrong class
    // of the question is a bad answer whatever the code, then RCODE 3
    // is no name, another code a failed server, and TC a truncated one.
    const rcode: u16 = switch (r.uintLessThan(u8, 10)) {
        0 => 3,
        1 => 2,
        2 => 5,
        else => 0,
    };
    const tc = r.uintLessThan(u8, 8) == 0;
    const class: u16 = if (r.uintLessThan(u8, 10) == 0) 3 else 1;
    want.result = if (class != 1) .bad else if (rcode == 3) .no_name else if (rcode != 0) .server_fail else if (tc) .truncated else if (steps > 8) .bad else .addrs;
    try m.put16(id);
    try m.put16(0x8180 | rcode | @as(u16, if (tc) 0x0200 else 0));
    try m.put16(1);
    try m.put16(@intCast(n));
    try m.put16(0);
    try m.put16(0);
    try m.name(question, question, false);
    try m.put16(qtype);
    try m.put16(class);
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
    if (got != want.result) return error.WrongResult;
    if (want.result == .addrs) {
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
    const words = [_][]const u8{ "nameserver", " ", "\t", "\n", "\r", "#", ";", "1.2.3.4", "::1", "fe80::1%eth0", "search", "x", "300.1.1.1", "::ffff:1.2.3.4", "domain", "", "options", "ndots:3", "timeout:", "attempts:9", "rotate", "a.test.", "-" };
    var text: [400]u8 = undefined;
    var tl: usize = 0;
    while (tl + 16 < text.len and r.uintLessThan(u8, 40) != 0) {
        const w = words[r.uintLessThan(usize, words.len)];
        @memcpy(text[tl..][0..w.len], w);
        tl += w.len;
    }
    // A name of random bytes: a query only for a name of the DNS form,
    // and its question reads back as the name.
    var nb: [80]u8 = undefined;
    const nl = r.uintLessThan(usize, nb.len + 1);
    for (nb[0..nl]) |*c| c.* = switch (r.uintLessThan(u8, 6)) {
        0 => r.int(u8),
        1 => '.',
        2 => '-',
        else => 'a' + r.uintLessThan(u8, 26),
    };
    var qb: [300]u8 = undefined;
    if (dns.buildQuery(&qb, 1, nb[0..nl], dns.type_a)) |qm| {
        if (!dns.validName(nb[0..nl])) return error.QueryOfBadName;

        var back: dns.NameBuf = .{};
        _ = dns.readName(qm, 12, &back) orelse return error.QueryNotRead;
        const trimmed = std.mem.trimEnd(u8, nb[0..nl], ".");
        if (!std.ascii.eqlIgnoreCase(back.slice(), trimmed)) return error.QueryName;
    } else |_| if (dns.validName(nb[0..nl])) return error.GoodNameRefused;

    var conf: dns.Config = .{};
    dns.parseResolvConf(text[0..tl], &conf);
    if (conf.servers.len > dns.max_servers) return error.TooManyServers;
    if (conf.search_count > dns.max_search) return error.TooManySearchNames;
    var names: [dns.max_search + 1]dns.NameBuf = undefined;
    const n = dns.candidates(&conf, "host", &names);
    for (names[0..n]) |*x| if (x.len > 255) return error.LongName;
    for (conf.servers.slice()) |s| if (s.port != 53) return error.ServerPort;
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
