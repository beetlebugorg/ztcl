//! Tests of the DNS client of `socket` (ztcl#1279) with a name server on
//! loopback: the records, the network policy before and after a query,
//! and the answers that try to get past the policy. No test sends a
//! packet off the machine.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const tcl = @import("ztcl.zig");
const sys = tcl.sys;
const dns = tcl.dns;
const t = std.testing;
const ev = @import("testkit.zig").eval;

const on = sys.supported and (builtin.os.tag == .linux or builtin.os.tag.isDarwin() or builtin.os.tag == .windows);

/// The records of the test server, by name.
const Rec = struct { name: []const u8, kind: u16, a4: ?[4]u8 = null, a6: ?[16]u8 = null, cname: ?[]const u8 = null };
const records = [_]Rec{
    .{ .name = "a.example.test", .kind = dns.type_a, .a4 = .{ 192, 0, 2, 10 } },
    .{ .name = "a.example.test", .kind = dns.type_aaaa, .a6 = .{ 0x20, 0x01, 0x0d, 0xb8 } ++ @as([11]u8, @splat(0)) ++ [_]u8{0x10} },
    .{ .name = "c.example.test", .kind = dns.type_cname, .cname = "a.example.test" },
    .{ .name = "here.example.test", .kind = dns.type_a, .a4 = .{ 127, 0, 0, 1 } },
    .{ .name = "printer.local", .kind = dns.type_a, .a4 = .{ 127, 0, 0, 1 } },
    .{ .name = "scanner.local", .kind = dns.type_a, .a4 = .{ 192, 0, 2, 60 } },
    .{ .name = "meta.example.test", .kind = dns.type_a, .a4 = .{ 169, 254, 169, 254 } },
    .{ .name = "mix.example.test", .kind = dns.type_a, .a4 = .{ 10, 1, 2, 3 } },
    .{ .name = "mix.example.test", .kind = dns.type_a, .a4 = .{ 192, 168, 0, 9 } },
    .{ .name = "v6loop.example.test", .kind = dns.type_aaaa, .a6 = @as([15]u8, @splat(0)) ++ [_]u8{1} },
    .{ .name = "tc.example.test", .kind = dns.type_a, .a4 = .{ 192, 0, 2, 20 } },
    .{ .name = "slowv6.example.test", .kind = dns.type_a, .a4 = .{ 192, 0, 2, 40 } },
    .{ .name = "noedns.example.test", .kind = dns.type_a, .a4 = .{ 192, 0, 2, 30 } },
};

pub const Server = struct {
    fd: sys.Fd,
    addr: sys.Addr,
    /// The TCP socket on the same port, for a truncated answer.
    tcp: sys.Fd = undefined,
    stop: std.atomic.Value(bool) = .init(false),
    queries: std.atomic.Value(u32) = .init(0),
    tcp_queries: std.atomic.Value(u32) = .init(0),
    /// The queries with an OPT record (RFC 6891).
    edns_queries: std.atomic.Value(u32) = .init(0),
    thread: ?std.Thread = null,
    /// Each answer is SERVFAIL.
    servfail: bool = false,

    pub fn start(s: *Server) !void {
        var lo = sys.parseAddr("127.0.0.1").?;
        s.fd = switch (sys.udpBind(lo)) {
            .fd => |x| x,
            .err => return error.SkipZigTest,
        };
        lo.port = sys.sockName(s.fd).?.port;
        s.addr = lo;
        s.tcp = switch (sys.listenAt(lo, false)) {
            .fd => |x| x,
            .err => {
                sys.close(s.fd);
                return error.SkipZigTest;
            },
        };
        s.thread = try std.Thread.spawn(.{}, loop, .{s});
    }

    pub fn end(s: *Server) void {
        s.stop.store(true, .release);
        if (s.thread) |th| th.join();
        sys.close(s.fd);
        sys.close(s.tcp);
    }

    /// One query over TCP: the full answer, with no TC bit.
    fn serveTcp(s: *Server, out: []u8) void {
        const c = sys.accept(s.tcp) orelse return;
        defer sys.close(c.fd);
        sys.setBlocking(c.fd, true);
        _ = s.tcp_queries.fetchAdd(1, .monotonic);
        var len_buf: [2]u8 = undefined;
        if (!readAll(c.fd, &len_buf)) return;
        var msg_buf: [512]u8 = undefined;
        const len = std.mem.readInt(u16, &len_buf, .big);
        if (len > msg_buf.len) return;
        const msg = msg_buf[0..len];
        if (!readAll(c.fd, msg)) return;
        var name: dns.NameBuf = .{};
        const qend = dns.readName(msg, 12, &name) orelse return;
        if (qend + 4 > len) return;
        const qtype = std.mem.readInt(u16, msg[qend..][0..2], .big);
        const r = reply(out[2..], msg[0 .. qend + 4], name.slice(), qtype, 0);
        std.mem.writeInt(u16, out[0..2], @intCast(r.len), .big);
        _ = sys.write(c.fd, out[0 .. r.len + 2]);
    }

    fn readAll(fd: sys.Fd, buf: []u8) bool {
        var got: usize = 0;
        while (got < buf.len) {
            switch (sys.read(fd, buf[got..])) {
                .n => |k| {
                    if (k == 0) return false;
                    got += k;
                },
                else => return false,
            }
        }
        return true;
    }

    fn loop(s: *Server) void {
        var buf: [512]u8 = undefined;
        var out: [1232]u8 = undefined;
        while (!s.stop.load(.acquire)) {
            var wants = [_]sys.Want{ .{ .fd = s.fd, .read = true }, .{ .fd = s.tcp, .read = true } };
            sys.poll(std.heap.page_allocator, &wants, 50);
            if (wants[1].can_read) s.serveTcp(&out);
            if (!wants[0].can_read) continue;
            const n, const from = sys.recvFrom(s.fd, &buf) orelse continue;
            _ = s.queries.fetchAdd(1, .monotonic);
            const msg = buf[0..n];
            var name: dns.NameBuf = .{};
            const qend = dns.readName(msg, 12, &name) orelse continue;
            if (qend + 4 > n) continue;
            const qtype = std.mem.readInt(u16, msg[qend..][0..2], .big);
            const q = name.slice();
            if (std.mem.eql(u8, q, "slow.example.test")) continue;
            // Only the A query gets an answer.
            if (std.mem.eql(u8, q, "slowv6.example.test") and qtype == dns.type_aaaa) continue;
            if (std.mem.eql(u8, q, "wrongid.example.test")) {
                // First a reply with another id, then the real one.
                var bad = reply(&out, msg[0 .. qend + 4], q, qtype, 0);
                bad[0] ^= 0xff;
                _ = sys.sendTo(s.fd, bad, from);
            }
            const has_opt = std.mem.readInt(u16, msg[10..12], .big) == 1 and n == qend + 4 + 11 and msg[qend + 4] == 0 and std.mem.readInt(u16, msg[qend + 5 ..][0..2], .big) == 41;
            if (has_opt) _ = s.edns_queries.fetchAdd(1, .monotonic);
            // A server of the time before EDNS: FORMERR to an OPT record.
            const formerr = has_opt and std.mem.eql(u8, q, "noedns.example.test");
            const rcode: u16 = if (s.servfail) 2 else if (formerr) 1 else if (std.mem.eql(u8, q, "gone.example.test")) 3 else 0;
            if (std.mem.eql(u8, q, "tc.example.test") and !s.servfail) {
                // The question with the TC bit and no record: the client
                // sends the question again over TCP.
                @memcpy(out[0 .. qend + 4], msg[0 .. qend + 4]);
                std.mem.writeInt(u16, out[2..4], 0x8380, .big);
                _ = sys.sendTo(s.fd, out[0 .. qend + 4], from);
                continue;
            }
            if (std.mem.eql(u8, q, "ptrloop.example.test")) {
                const r = loopReply(&out, msg[0 .. qend + 4]);
                _ = sys.sendTo(s.fd, r, from);
                continue;
            }
            _ = sys.sendTo(s.fd, reply(&out, msg[0 .. qend + 4], q, qtype, rcode), from);
        }
    }

    /// The reply: the question, then the CNAME and the records of the
    /// name. The owner of each record is a pointer to the question.
    fn reply(out: []u8, question: []const u8, q: []const u8, qtype: u16, rcode: u16) []u8 {
        @memcpy(out[0..question.len], question);
        std.mem.writeInt(u16, out[2..4], 0x8180 | rcode, .big);
        var w = question.len;
        var count: u16 = 0;
        var cur = q;
        for (records) |r| {
            if (r.kind == dns.type_cname and std.mem.eql(u8, r.name, cur)) {
                w += record(out[w..], 0xc00c, dns.type_cname, &.{});
                // The data of the CNAME: the target in labels.
                const len_at = w - 2;
                const data_at = w;
                var labels = std.mem.splitScalar(u8, r.cname.?, '.');
                while (labels.next()) |l| {
                    out[w] = @intCast(l.len);
                    @memcpy(out[w + 1 ..][0..l.len], l);
                    w += 1 + l.len;
                }
                out[w] = 0;
                w += 1;
                std.mem.writeInt(u16, out[len_at..][0..2], @intCast(w - data_at), .big);
                count += 1;
                cur = r.cname.?;
                // The records of the target follow with its full name.
                for (records) |x| {
                    if (!std.mem.eql(u8, x.name, cur) or x.kind != qtype) continue;
                    var lab = std.mem.splitScalar(u8, cur, '.');
                    while (lab.next()) |l| {
                        out[w] = @intCast(l.len);
                        @memcpy(out[w + 1 ..][0..l.len], l);
                        w += 1 + l.len;
                    }
                    out[w] = 0;
                    w += 1;
                    w += recordTail(out[w..], x);
                    count += 1;
                }
                break;
            }
        }
        if (std.mem.eql(u8, cur, q)) {
            for (records) |r| {
                if (!std.mem.eql(u8, r.name, q) or r.kind != qtype) continue;
                std.mem.writeInt(u16, out[w..][0..2], 0xc00c, .big);
                w += 2;
                w += recordTail(out[w..], r);
                count += 1;
            }
        }
        std.mem.writeInt(u16, out[6..8], count, .big);
        return out[0..w];
    }

    /// A record with a pointer owner and an empty data part.
    fn record(out: []u8, owner: u16, kind: u16, data: []const u8) usize {
        std.mem.writeInt(u16, out[0..2], owner, .big);
        std.mem.writeInt(u16, out[2..4], kind, .big);
        std.mem.writeInt(u16, out[4..6], 1, .big);
        std.mem.writeInt(u32, out[6..10], 60, .big);
        std.mem.writeInt(u16, out[10..12], @intCast(data.len), .big);
        @memcpy(out[12..][0..data.len], data);
        return 12 + data.len;
    }

    /// The type, class, TTL, and data of an address record.
    fn recordTail(out: []u8, r: Rec) usize {
        const data: []const u8 = if (r.a4) |*x| x else &r.a6.?;
        std.mem.writeInt(u16, out[0..2], r.kind, .big);
        std.mem.writeInt(u16, out[2..4], 1, .big);
        std.mem.writeInt(u32, out[4..8], 60, .big);
        std.mem.writeInt(u16, out[8..10], @intCast(data.len), .big);
        @memcpy(out[10..][0..data.len], data);
        return 10 + data.len;
    }

    /// An answer whose record owner is a pointer to itself.
    fn loopReply(out: []u8, question: []const u8) []u8 {
        @memcpy(out[0..question.len], question);
        std.mem.writeInt(u16, out[2..4], 0x8180, .big);
        std.mem.writeInt(u16, out[6..8], 1, .big);
        const at: u16 = @intCast(question.len);
        const w = question.len + record(out[question.len..], 0xc000 | at, dns.type_a, &.{ 192, 0, 2, 1 });
        return out[0..w];
    }
};

pub fn testInterp(it: *tcl.Interp, s: *const Server, policy: []const u8) !void {
    try it.init(t.allocator);
    try it.allow(@backingInt(tcl.interp.Capability.socket) | @backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.event));
    it.hosts.net = (try tcl.sock.parsePolicy(it.alloc(), policy)).?;
    const list = try it.alloc().alloc(sys.Addr, 1);
    list[0] = s.addr;
    it.hosts.dns_servers = list;
    it.hosts.dns_timeout_ms = 1500;
}

test "dns: the client reads A, AAAA, a CNAME chain, and a missing name" {
    if (!on) return error.SkipZigTest;
    var s: Server = undefined;
    s = .{ .fd = undefined, .addr = undefined };
    try s.start();
    defer s.end();
    const a = t.allocator;
    var out: std.ArrayList(sys.Addr) = .empty;
    defer out.deinit(a);
    try t.expectEqual(dns.Lookup.found, try dns.lookup(a, &.{s.addr}, "a.example.test", 2000, &out));
    try t.expectEqual(@as(usize, 2), out.items.len);
    try t.expectEqualSlices(u8, &.{ 192, 0, 2, 10 }, out.items[0].bytes[0..4]);
    try t.expect(out.items[1].v6 and out.items[1].bytes[15] == 0x10);
    out.clearRetainingCapacity();
    try t.expectEqual(dns.Lookup.found, try dns.lookup(a, &.{s.addr}, "C.Example.Test", 2000, &out));
    try t.expectEqual(@as(usize, 2), out.items.len);
    out.clearRetainingCapacity();
    try t.expectEqual(dns.Lookup.no_name, try dns.lookup(a, &.{s.addr}, "gone.example.test", 2000, &out));
    // A reply with another id is dropped, and the real one counts.
    try t.expectEqual(dns.Lookup.found, try dns.lookup(a, &.{s.addr}, "wrongid.example.test", 2000, &out));
    // A compression pointer that loops is a bad answer: no address.
    out.clearRetainingCapacity();
    try t.expectEqual(dns.Lookup.timeout, try dns.lookup(a, &.{s.addr}, "ptrloop.example.test", 300, &out));
    try t.expectEqual(@as(usize, 0), out.items.len);
    try t.expectEqual(dns.Lookup.timeout, try dns.lookup(a, &.{s.addr}, "slow.example.test", 300, &out));
    try t.expectEqual(dns.Lookup.no_server, try dns.lookup(a, &.{}, "a.example.test", 300, &out));
}

test "dns: options edns0 sends an OPT record, and FORMERR gets the query again with none" {
    if (!on) return error.SkipZigTest;
    var s: Server = undefined;
    s = .{ .fd = undefined, .addr = undefined };
    try s.start();
    defer s.end();
    const a = t.allocator;
    var out: std.ArrayList(sys.Addr) = .empty;
    defer out.deinit(a);
    var c: dns.Config = .{};
    dns.parseResolvConf("options edns0\n", &c);
    try t.expect(c.edns);
    c.servers.items[0] = s.addr;
    c.servers.len = 1;
    var r = try dns.search(a, &c, "a.example.test", 2000, null, &out);
    try t.expectEqual(dns.Lookup.found, r.result);
    try t.expectEqual(@as(u32, 2), s.edns_queries.load(.monotonic));
    out.clearRetainingCapacity();
    const q0 = s.queries.load(.monotonic);
    r = try dns.search(a, &c, "noedns.example.test", 2000, null, &out);
    try t.expectEqual(dns.Lookup.found, r.result);
    try t.expectEqual(@as(usize, 1), out.items.len);
    // The first two queries had the record, the next two none.
    try t.expectEqual(q0 + 4, s.queries.load(.monotonic));
    try t.expectEqual(@as(u32, 4), s.edns_queries.load(.monotonic));
    // With no option, no record.
    c.edns = false;
    _ = try dns.search(a, &c, "a.example.test", 2000, null, &out);
    try t.expectEqual(@as(u32, 4), s.edns_queries.load(.monotonic));
}

fn suffixOk(_: *const anyopaque, name: []const u8) bool {
    return std.mem.endsWith(u8, name, ".example.test");
}

test "dns: the search list of resolv.conf, its order, and its stops" {
    if (!on) return error.SkipZigTest;
    var s: Server = undefined;
    s = .{ .fd = undefined, .addr = undefined };
    try s.start();
    defer s.end();
    const a = t.allocator;
    var out: std.ArrayList(sys.Addr) = .empty;
    defer out.deinit(a);
    var c: dns.Config = .{};
    dns.parseResolvConf("search nothere.test example.test\n", &c);
    c.servers.items[0] = s.addr;
    c.servers.len = 1;
    // "a.nothere.test" has no record, so the next search name answers.
    var r = try dns.search(a, &c, "a", 2000, null, &out);
    try t.expectEqual(dns.Lookup.found, r.result);
    try t.expectEqualStrings("a.example.test", r.name.slice());
    try t.expectEqual(@as(usize, 2), out.items.len);
    // A missing name goes to the next candidate: the name itself, which
    // has no record.
    out.clearRetainingCapacity();
    r = try dns.search(a, &c, "gone", 2000, null, &out);
    try t.expectEqual(dns.Lookup.found, r.result);
    try t.expectEqual(@as(usize, 0), out.items.len);
    // A name with a dot at its end is only itself.
    r = try dns.search(a, &c, "gone.example.test.", 2000, null, &out);
    try t.expectEqual(dns.Lookup.no_name, r.result);
    // A time out ends the search: the other candidates get no query.
    c.wait_ms = 200;
    c.attempts = 1;
    const before = s.queries.load(.monotonic);
    const meter = @import("meter.zig");
    const begin = meter.monoNs();
    r = try dns.search(a, &c, "slow.example.test", 5000, null, &out);
    try t.expectEqual(dns.Lookup.timeout, r.result);
    try t.expect(meter.monoNs() - begin < 2 * std.time.ns_per_s);
    try t.expectEqual(before + 2, s.queries.load(.monotonic));
    // The filter: a candidate that it refuses gets no query.
    c.wait_ms = 2000;
    const f: dns.Filter = .{ .ctx = &c, .ok = suffixOk };
    const q0 = s.queries.load(.monotonic);
    r = try dns.search(a, &c, "a", 2000, f, &out);
    try t.expectEqualStrings("a.example.test", r.name.slice());
    try t.expectEqual(q0 + 2, s.queries.load(.monotonic));
    r = try dns.search(a, &c, "a.other.test.", 2000, f, &out);
    try t.expect(r.refused);
    try t.expectEqual(q0 + 2, s.queries.load(.monotonic));
}

test "dns: a truncated answer goes again over TCP" {
    if (!on) return error.SkipZigTest;
    var s: Server = undefined;
    s = .{ .fd = undefined, .addr = undefined };
    try s.start();
    defer s.end();
    const a = t.allocator;
    var out: std.ArrayList(sys.Addr) = .empty;
    defer out.deinit(a);
    try t.expectEqual(dns.Lookup.found, try dns.lookup(a, &.{s.addr}, "tc.example.test", 2000, &out));
    try t.expectEqual(@as(usize, 1), out.items.len);
    try t.expectEqualSlices(u8, &.{ 192, 0, 2, 20 }, out.items[0].bytes[0..4]);
    // The A and the AAAA answers were both truncated: two TCP queries.
    try t.expectEqual(@as(u32, 2), s.tcp_queries.load(.monotonic));
}

test "dns: SERVFAIL goes to the next server at once" {
    if (!on) return error.SkipZigTest;
    var bad: Server = undefined;
    bad = .{ .fd = undefined, .addr = undefined, .servfail = true };
    try bad.start();
    defer bad.end();
    var good: Server = undefined;
    good = .{ .fd = undefined, .addr = undefined };
    try good.start();
    defer good.end();
    const a = t.allocator;
    var out: std.ArrayList(sys.Addr) = .empty;
    defer out.deinit(a);
    const meter = @import("meter.zig");
    const begin = meter.monoNs();
    try t.expectEqual(dns.Lookup.found, try dns.lookup(a, &.{ bad.addr, good.addr }, "a.example.test", 5000, &out));
    // Far below the 2 s of one try at the first server.
    try t.expect(meter.monoNs() - begin < 1500 * std.time.ns_per_ms);
    try t.expectEqual(@as(usize, 2), out.items.len);
}

test "dns: a name with a byte outside the DNS form gives an error and sends no query" {
    if (!on) return error.SkipZigTest;
    var s: Server = undefined;
    s = .{ .fd = undefined, .addr = undefined };
    try s.start();
    defer s.end();
    var it: tcl.Interp = undefined;
    try testInterp(&it, &s, "any");
    defer it.deinit();
    try t.expectEqualStrings("couldn't open socket: bad host name \"a b.example.test\": a name has letters, digits, hyphens, underscores, and dots", try ev(&it, "catch {socket {a b.example.test} 80} m; set m"));
    try t.expectEqualStrings("couldn't open socket: bad host name \"caf\u{e9}.test\": a name has letters, digits, hyphens, underscores, and dots", try ev(&it, "catch {socket caf\\u00e9.test 80} m; set m"));
    try t.expectEqual(@as(u32, 0), s.queries.load(.monotonic));
}

test "dns: the policy loopback sends no query, and allow queries only the names of its host rules" {
    if (!on) return error.SkipZigTest;
    var s: Server = undefined;
    s = .{ .fd = undefined, .addr = undefined };
    try s.start();
    defer s.end();
    {
        var it: tcl.Interp = undefined;
        try testInterp(&it, &s, "loopback");
        defer it.deinit();
        try t.expectEqualStrings("{couldn't open socket: the network policy loopback allows no DNS lookup of \"a.example.test\"} {ZTCL NET DENIED}", try ev(&it, "catch {socket a.example.test 80} m o; list $m [dict get $o -errorcode]"));
        // A literal address and localhost need no query.
        try t.expectEqualStrings("1", try ev(&it, "catch {socket localhost 1}"));
    }
    try t.expectEqual(@as(u32, 0), s.queries.load(.monotonic));
    {
        var it: tcl.Interp = undefined;
        try testInterp(&it, &s, "allow=*.example.test:443");
        defer it.deinit();
        // No host rule for the name, or not for the port: no query.
        try t.expectEqualStrings("ZTCL NET DENIED", try ev(&it, "catch {socket a.other.test 443} m o; dict get $o -errorcode"));
        try t.expectEqualStrings("ZTCL NET DENIED", try ev(&it, "catch {socket a.example.test 80} m o; dict get $o -errorcode"));
    }
    try t.expectEqual(@as(u32, 0), s.queries.load(.monotonic));
}

test "dns: an answer for a name of a host rule cannot point at this machine or its network" {
    if (!on) return error.SkipZigTest;
    var s: Server = undefined;
    s = .{ .fd = undefined, .addr = undefined };
    try s.start();
    defer s.end();
    var it: tcl.Interp = undefined;
    try testInterp(&it, &s, "allow=*.example.test:1-65535");
    defer it.deinit();
    // DNS rebinding: loopback, the metadata address, a private address.
    for ([_][]const u8{ "here", "meta", "v6loop" }) |n| {
        const script = try std.fmt.allocPrint(it.alloc(), "catch {{socket {s}.example.test 80}} m o; list $m [dict get $o -errorcode]", .{n});
        const want = try std.fmt.allocPrint(it.alloc(), "{{couldn't open socket: the network policy does not allow the host \"{s}.example.test\"}} {{ZTCL NET DENIED}}", .{n});
        try t.expectEqualStrings(want, try ev(&it, script));
    }
    // Two private addresses: no address is left.
    try t.expectEqualStrings("ZTCL NET DENIED", try ev(&it, "catch {socket mix.example.test 80} m o; dict get $o -errorcode"));
    // The missing name and the timeout have their own errors.
    try t.expectEqualStrings("POSIX ENOENT {host is unknown}", try ev(&it, "catch {socket gone.example.test 80} m o; dict get $o -errorcode"));
    try t.expectEqualStrings("couldn't open socket: the DNS lookup of \"slow.example.test\" timed out", try ev(&it, "catch {socket slow.example.test 80} m; set m"));
}

test "dns: an address rule lets a name of a host rule reach this machine" {
    if (!on) return error.SkipZigTest;
    var s: Server = undefined;
    s = .{ .fd = undefined, .addr = undefined };
    try s.start();
    defer s.end();
    var it: tcl.Interp = undefined;
    try testInterp(&it, &s, "allow=here.example.test,127.0.0.1");
    defer it.deinit();
    // here.example.test is 127.0.0.1: the connection goes to a server of
    // the test.
    const got = try ev(&it,
        \\set srv [socket -server {apply {{c a p} {close $c}}} -myaddr 127.0.0.1 0]
        \\set c [socket here.example.test [lindex [fconfigure $srv -sockname] 2]]
        \\set peer [lindex [fconfigure $c -peername] 0]
        \\close $c; close $srv
        \\set peer
    );
    try t.expectEqualStrings("127.0.0.1", got);
    try t.expect(s.queries.load(.monotonic) >= 1);
}

test "dns: a rule of in: takes peers, and allows no connection out and no DNS answer (#2542)" {
    if (!on) return error.SkipZigTest;
    var s: Server = undefined;
    s = .{ .fd = undefined, .addr = undefined };
    try s.start();
    defer s.end();
    var it: tcl.Interp = undefined;
    try testInterp(&it, &s, "allow=here.example.test,in:127.0.0.0/8");
    defer it.deinit();
    // The rule takes the server's address and port.
    const port = try ev(&it, "set srv [socket -server {apply {{c a p} {set ::peer $a; close $c}}} -myaddr 127.0.0.1 0]; lindex [fconfigure $srv -sockname] 2");
    // It allows no connection out to its range.
    const out = try std.fmt.allocPrint(it.alloc(), "catch {{socket 127.0.0.1 {s}}} m o; dict get $o -errorcode", .{port});
    try t.expectEqualStrings("ZTCL NET DENIED", try ev(&it, out));
    // A DNS answer in its range is refused: the guard against rebinding holds.
    const name = try std.fmt.allocPrint(it.alloc(), "catch {{socket here.example.test {s}}} m o; dict get $o -errorcode", .{port});
    try t.expectEqualStrings("ZTCL NET DENIED", try ev(&it, name));
    // A peer of the range connects, and the server takes it.
    var other: tcl.Interp = undefined;
    try other.init(t.allocator);
    defer other.deinit();
    try other.allow(@backingInt(tcl.interp.Capability.socket) | @backingInt(tcl.interp.Capability.channels));
    const dial = try std.fmt.allocPrint(other.alloc(), "close [socket 127.0.0.1 {s}]", .{port});
    _ = try ev(&other, dial);
    it.hosts.event = .{ .now = evNow, .sleep = evSleep };
    try t.expectEqualStrings("127.0.0.1", try ev(&it, "after 2000 {set ::peer timeout}; vwait ::peer; close $srv; set ::peer"));
    // A rule with a port takes only that port, and a rule of in: names
    // an address, not a host.
    it.hosts.net = (try tcl.sock.parsePolicy(it.alloc(), "allow=in:127.0.0.1:1")).?;
    try t.expectEqualStrings("ZTCL NET DENIED", try ev(&it, "catch {socket -server {apply {{c a p} {}}} -myaddr 127.0.0.1 0} m o; dict get $o -errorcode"));
    try t.expect((try tcl.sock.parsePolicy(it.alloc(), "allow=in:printer.example.test:80")) == null);
}

test "dns: a name below local goes to mDNS with no search name, and the policy holds" {
    if (!on) return error.SkipZigTest;
    var s: Server = undefined;
    s = .{ .fd = undefined, .addr = undefined };
    try s.start();
    defer s.end();
    const a = t.allocator;
    // The test server stands in for the group of RFC 6762.
    var conf: dns.Config = .{};
    conf.mdns = s.addr;
    dns.parseResolvConf("search example.test\n", &conf);
    try t.expect(dns.isLocal("printer.local") and dns.isLocal("PRINTER.LOCAL.") and dns.isLocal("local"));
    try t.expect(!dns.isLocal("notlocal") and !dns.isLocal("local.example.test"));
    const p = dns.plan(&conf, "scanner.local", null);
    try t.expectEqual(@as(usize, 1), p.n);
    var out: std.ArrayList(sys.Addr) = .empty;
    defer out.deinit(a);
    const r = try dns.run(a, &conf, &p, 3000, &out);
    try t.expectEqual(dns.Lookup.found, r.result);
    try t.expectEqualSlices(u8, &.{ 192, 0, 2, 60 }, out.items[0].bytes[0..4]);
    // A name with no responder is a missing name after the wait.
    out.clearRetainingCapacity();
    const gone = dns.plan(&conf, "gone.local", null);
    try t.expectEqual(dns.Lookup.no_name, (try dns.run(a, &conf, &gone, 3000, &out)).result);

    // Through socket: the policy loopback sends no query, a host rule
    // alone cannot reach this machine, and an address rule can.
    const before = s.queries.load(.monotonic);
    var it: tcl.Interp = undefined;
    try testInterp(&it, &s, "loopback");
    it.hosts.mdns_target = s.addr;
    try t.expectEqualStrings("ZTCL NET DENIED", try ev(&it, "catch {socket printer.local 80} m o; dict get $o -errorcode"));
    try t.expectEqual(before, s.queries.load(.monotonic));
    it.hosts.net = (try tcl.sock.parsePolicy(it.alloc(), "allow=printer.local")).?;
    try t.expectEqualStrings("couldn't open socket: the network policy does not allow the host \"printer.local\"", try ev(&it, "catch {socket printer.local 80} m; set m"));
    it.hosts.net = (try tcl.sock.parsePolicy(it.alloc(), "allow=printer.local,127.0.0.1")).?;
    const got = try ev(&it,
        \\set srv [socket -server {apply {{c a p} {close $c}}} -myaddr 127.0.0.1 0]
        \\set c [socket printer.local [lindex [fconfigure $srv -sockname] 2]]
        \\set peer [lindex [fconfigure $c -peername] 0]
        \\close $c; close $srv
        \\set peer
    );
    try t.expectEqualStrings("127.0.0.1", got);
    it.deinit();
}

pub fn evNow(_: ?*anyopaque) i64 {
    return tcl.proc.nowMs() * 1000;
}

pub fn evSleep(_: ?*anyopaque, micros: i64) void {
    tcl.proc.sleepMs(@intCast(@max(1, @divFloor(micros, 1000))));
}

test "dns: socket -async returns before the answer, and the channel gets its result" {
    if (!on or !tcl.dnsjob.supported) return error.SkipZigTest;
    var s: Server = undefined;
    s = .{ .fd = undefined, .addr = undefined };
    try s.start();
    defer s.end();
    const meter = @import("meter.zig");
    {
        var it: tcl.Interp = undefined;
        try testInterp(&it, &s, "allow=*.example.test,127.0.0.1");
        defer it.deinit();
        it.hosts.event = .{ .now = evNow, .sleep = evSleep };
        // No answer comes: the call returns at once, and the error of the
        // channel is the time out.
        const begin = meter.monoNs();
        try t.expectEqualStrings("1", try ev(&it, "set s [socket -async slow.example.test 80]; fconfigure $s -connecting"));
        try t.expect(meter.monoNs() - begin < 500 * std.time.ns_per_ms);
        try t.expectEqualStrings("{connection timed out} 0", try ev(&it, "fileevent $s writable {set ::w 1}; vwait ::w; list [fconfigure $s -error] [fconfigure $s -connecting]"));
        _ = try ev(&it, "close $s");
        // An answer for a name of a host rule that points at the cloud
        // metadata address fails the policy check at its end.
        try t.expectEqualStrings("permission denied", try ev(&it, "set s [socket -async meta.example.test 80]; fileevent $s writable {set ::w 2}; vwait ::w; set e [fconfigure $s -error]; close $s; set e"));
        // The answer 127.0.0.1 with its address rule: the connect goes
        // on in the background and ends at a server of the test.
        const got = try ev(&it,
            \\set srv [socket -server {apply {{c a p} {close $c}}} -myaddr 127.0.0.1 0]
            \\set c [socket -async here.example.test [lindex [fconfigure $srv -sockname] 2]]
            \\fileevent $c writable {set ::w 3}
            \\vwait ::w
            \\set r [list [fconfigure $c -error] [lindex [fconfigure $c -peername] 0]]
            \\close $c; close $srv
            \\set r
        );
        try t.expectEqualStrings("{} 127.0.0.1", got);
        // A close before the answer leaves the lookup to its thread.
        _ = try ev(&it, "close [socket -async slow.example.test 80]");
        // A blocking write waits for the lookup and the connect.
        try t.expectEqualStrings("1 {connection timed out}", try ev(&it, "set s [socket -async slow.example.test 80]; fconfigure $s -blocking 1; list [catch {puts $s x; flush $s}] [fconfigure $s -error]"));
    }
    {
        var it: tcl.Interp = undefined;
        try testInterp(&it, &s, "loopback");
        defer it.deinit();
        // The checks of the policy stay in the call.
        try t.expectEqualStrings("ZTCL NET DENIED", try ev(&it, "catch {socket -async a.example.test 80} m o; dict get $o -errorcode"));
    }
}

test "dns: the cache keeps an answer for its TTL, and the policy checks each use" {
    if (!on) return error.SkipZigTest;
    var s: Server = undefined;
    s = .{ .fd = undefined, .addr = undefined };
    try s.start();
    defer s.end();
    var it: tcl.Interp = undefined;
    try testInterp(&it, &s, "any");
    defer it.deinit();
    it.hosts.event = .{ .now = evNow, .sleep = evSleep };
    _ = try ev(&it, "set srv [socket -server {apply {{c a p} {close $c}}} -myaddr 127.0.0.1 0]; set port [lindex [fconfigure $srv -sockname] 2]");
    _ = try ev(&it, "close [socket here.example.test $port]");
    const q = s.queries.load(.monotonic);
    try t.expect(q >= 2);
    // The second lookup, also of -async, sends no query.
    _ = try ev(&it, "close [socket here.example.test $port]");
    _ = try ev(&it, "set c [socket -async here.example.test $port]; fileevent $c writable {set ::w 1}; vwait ::w; close $c");
    try t.expectEqual(q, s.queries.load(.monotonic));
    // A missing name is kept too.
    _ = try ev(&it, "catch {socket gone.example.test 80}");
    const q2 = s.queries.load(.monotonic);
    try t.expectEqualStrings("couldn't open socket: host is unreachable (Name or service not known)", try ev(&it, "catch {socket gone.example.test 80} m; set m"));
    try t.expectEqual(q2, s.queries.load(.monotonic));
    // The answer 169.254.169.254: a policy that allows the name but not
    // that address refuses it, and keeps the answer. The next use
    // refuses it again with no new query. The policy refuses before a
    // connect: a connect to that address waits 75 s on macOS, longer
    // than the TTL of the answer.
    it.hosts.net = (try tcl.sock.parsePolicy(it.alloc(), "allow=*.example.test:80")).?;
    try t.expectEqualStrings("ZTCL NET DENIED", try ev(&it, "catch {socket meta.example.test 80} m o; dict get $o -errorcode"));
    const q3 = s.queries.load(.monotonic);
    try t.expect(q3 > q2);
    try t.expectEqualStrings("ZTCL NET DENIED", try ev(&it, "catch {socket meta.example.test 80} m o; dict get $o -errorcode"));
    try t.expectEqual(q3, s.queries.load(.monotonic));
    _ = try ev(&it, "close $srv");
}

test "dns: the cache drops the entry that ends first when it is full" {
    var c: dns.Cache = .{};
    defer c.deinit(t.allocator);
    var p: dns.Plan = .{};
    var addr: [1]sys.Addr = .{sys.parseAddr("192.0.2.1").?};
    for (0..dns.Cache.max_cached + 1) |i| {
        var buf: [16]u8 = undefined;
        const host = try std.fmt.bufPrint(&buf, "h{d}", .{i});
        // h0 has the shortest TTL, so h64 takes its place.
        try c.put(t.allocator, dns.Cache.key(host, &p), .{ .result = .found, .ttl = if (i == 0) 5 else 60 }, &addr);
    }
    try t.expectEqual(@as(usize, dns.Cache.max_cached), c.entries.items.len);
    try t.expect(c.get(dns.Cache.key("h0", &p)) == null);
    try t.expect(c.get(dns.Cache.key("h64", &p)) != null);
    try t.expect(c.get(dns.Cache.key("h1", &p)) != null);
    // A time out is not kept, and a TTL of 0 is not kept.
    try c.put(t.allocator, dns.Cache.key("t", &p), .{ .result = .timeout }, &.{});
    try t.expect(c.get(dns.Cache.key("t", &p)) == null);
    try c.put(t.allocator, dns.Cache.key("z", &p), .{ .result = .found, .ttl = 0 }, &addr);
    try t.expect(c.get(dns.Cache.key("z", &p)) == null);
    p.n = 1;
    p.names[0] = .{};
    try t.expect(c.get(dns.Cache.key("h1", &p)) == null);
    _ = &addr;
}

test "dns: the policy keeps the local addresses of a DNS answer apart" {
    const sock = tcl.sock;
    for ([_][]const u8{ "127.0.0.1", "10.0.0.1", "172.16.0.1", "172.31.255.1", "192.168.1.1", "169.254.169.254", "100.64.0.1", "0.0.0.0", "224.0.0.1", "::1", "::", "fc00::1", "fd12::1", "fe80::1", "ff02::1", "::ffff:7f00:1", "::ffff:a00:1" }) |x| {
        if (!sock.isLocal(sys.parseAddr(x).?)) {
            std.debug.print("not local: {s}\n", .{x});
            return error.TestUnexpectedResult;
        }
    }
    for ([_][]const u8{ "192.0.2.1", "8.8.8.8", "172.32.0.1", "100.128.0.1", "2001:db8::1", "::ffff:c000:201" }) |x| {
        try t.expect(!sock.isLocal(sys.parseAddr(x).?));
    }
}

test "dns: rounds of the fuzz of the answer reader (dns_fuzz.zig)" {
    var prng = std.Random.DefaultPrng.init(0x1279);
    for (0..3000) |_| try @import("dns_fuzz.zig").round(t.allocator, prng.random());
}

test "dns: the resolver of Windows gives the addresses of localhost" {
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    var out: std.ArrayList(sys.Addr) = .empty;
    defer out.deinit(t.allocator);
    // GetAddrInfoExW answers localhost on this machine, with no query.
    try t.expectEqual(sys.win.SystemLookup.found, try sys.win.systemLookup(t.allocator, "localhost", 5000, null, &out));
    try t.expect(out.items.len > 0);
    for (out.items) |addr| try t.expect(tcl.sock.isLocal(addr));
}

/// A fake `Interp.hosts.net_ask`: it counts the questions, keeps the last host
/// and port, and with `grant` sets the policy `to`.
const FakeAsk = struct {
    asks: u32 = 0,
    host: [64]u8 = undefined,
    host_len: usize = 0,
    port: u16 = 0,
    grant: bool = false,
    to: []const u8 = "",

    fn ask(ctx: ?*anyopaque, it: *tcl.Interp, host: []const u8, port: u16) bool {
        const f: *FakeAsk = @ptrCast(@alignCast(ctx.?));
        f.asks += 1;
        f.host_len = @min(host.len, f.host.len);
        @memcpy(f.host[0..f.host_len], host[0..f.host_len]);
        f.port = port;
        if (!f.grant) return false;
        it.hosts.net = (tcl.sock.parsePolicy(it.alloc(), f.to) catch return false).?;
        return true;
    }
};

test "dns: net_ask asks the embedder at a refusal, and the new policy is checked again (ztk#1937)" {
    if (!on) return error.SkipZigTest;
    var s: Server = undefined;
    s = .{ .fd = undefined, .addr = undefined };
    try s.start();
    defer s.end();
    var it: tcl.Interp = undefined;
    try testInterp(&it, &s, "loopback");
    defer it.deinit();
    var f: FakeAsk = .{};
    it.hosts.net_ask = FakeAsk.ask;
    it.hosts.net_ask_ctx = &f;
    const port = try ev(&it, "set srv [socket -server {apply {{c a p} {close $c}}} -myaddr 127.0.0.1 0]; lindex [fconfigure $srv -sockname] 2");
    const connect = try std.fmt.allocPrint(it.alloc(), "if {{[catch {{close [socket here.example.test {s}]}} m o]}} {{dict get $o -errorcode}} else {{set _ ok}}", .{port});
    // A no: the error of the policy, and no query.
    try t.expectEqualStrings("ZTCL NET DENIED", try ev(&it, connect));
    try t.expectEqual(@as(u32, 1), f.asks);
    try t.expectEqualStrings("here.example.test", f.host[0..f.host_len]);
    try t.expectEqual(try std.fmt.parseInt(u16, port, 10), f.port);
    try t.expectEqual(@as(u32, 0), s.queries.load(.monotonic));
    // A yes with a policy that allows the name and its address: the
    // lookup and the connection go on.
    f.grant = true;
    f.to = "allow=here.example.test,127.0.0.1";
    try t.expectEqualStrings("ok", try ev(&it, connect));
    try t.expectEqual(@as(u32, 2), f.asks);
    // An allowed connection asks nothing.
    try t.expectEqualStrings("ok", try ev(&it, connect));
    try t.expectEqual(@as(u32, 2), f.asks);
    // An address that the policy refuses after the lookup asks too. A
    // yes that does not allow it still gives the error of the policy.
    it.hosts.net = (try tcl.sock.parsePolicy(it.alloc(), "allow=here.example.test")).?;
    f.to = "allow=here.example.test";
    try t.expectEqualStrings("ZTCL NET DENIED", try ev(&it, connect));
    try t.expectEqual(@as(u32, 3), f.asks);
    // A literal address that the policy refuses: a yes opens it.
    f.to = "loopback";
    const literal = try std.fmt.allocPrint(it.alloc(), "if {{[catch {{close [socket 127.0.0.1 {s}]}} m o]}} {{dict get $o -errorcode}} else {{set _ ok}}", .{port});
    try t.expectEqualStrings("ok", try ev(&it, literal));
    try t.expectEqual(@as(u32, 4), f.asks);
    try t.expectEqualStrings("127.0.0.1", f.host[0..f.host_len]);
}

/// The two least free descriptors of the process.
fn freeFds() ![2]usize {
    const p = sys.pipe() orelse return error.TooManyFiles;
    sys.close(p[0]);
    sys.close(p[1]);
    return .{ @intCast(p[0]), @intCast(p[1]) };
}

test "dns: a closed socket -async that waits for its lookup leaves no descriptor (#2600)" {
    if (!on or !tcl.dnsjob.supported) return error.SkipZigTest;
    var s: Server = undefined;
    s = .{ .fd = undefined, .addr = undefined };
    try s.start();
    defer s.end();
    var it: tcl.Interp = undefined;
    try testInterp(&it, &s, "allow=*.example.test,127.0.0.1");
    defer it.deinit();
    const before = (try freeFds())[1];
    _ = try ev(&it, "for {set i 0} {$i < 300} {incr i} {close [socket -async slow.example.test 80]}");
    // Each running lookup has the write end of its pipe and a socket or
    // two. A closed channel left the read end as the least one.
    try t.expect((try freeFds())[1] < before + 4 * tcl.dnsjob.max_jobs);
}

test "dns: a lookup with one free descriptor fails at once (#2600)" {
    if (!on or !tcl.dnsjob.supported) return error.SkipZigTest;
    var s: Server = undefined;
    s = .{ .fd = undefined, .addr = undefined };
    try s.start();
    defer s.end();
    var it: tcl.Interp = undefined;
    try testInterp(&it, &s, "allow=*.example.test,127.0.0.1");
    defer it.deinit();
    it.hosts.event = .{ .now = evNow, .sleep = evSleep };
    _ = try ev(&it, "package require ztcl::dns");
    // One descriptor is enough for a lookup in the call, which waits for the
    // name server, and too few for the pipe of a lookup in a thread.
    for ([_][2][]const u8{
        .{ "socket -async slow.example.test 80", "couldn't open socket" },
        .{ "ztcl::dns resolve slow.example.test", "couldn't resolve \"slow.example.test\"" },
        .{ "ztcl::dns resolve -command list slow.example.test", "couldn't resolve \"slow.example.test\"" },
    }) |c| {
        const script = try std.fmt.allocPrint(it.alloc(), "catch {{{s}}} m o; list $m [dict get $o -errorcode]", .{c[0]});
        const all = try std.posix.getrlimit(.NOFILE);
        try std.posix.setrlimit(.NOFILE, .{ .cur = @intCast((try freeFds())[0] + 1), .max = all.max });
        const begin = tcl.proc.nowMs();
        const got = ev(&it, script);
        const took = tcl.proc.nowMs() - begin;
        try std.posix.setrlimit(.NOFILE, all);
        const want = try std.fmt.allocPrint(it.alloc(), "{{{s}: too many open files}} {{POSIX EMFILE {{too many open files}}}}", .{c[1]});
        try t.expectEqualStrings(want, try got);
        try t.expect(took < 1000);
    }
}
