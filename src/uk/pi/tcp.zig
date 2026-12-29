//! TCP clients and DNS for the Wi-Fi of the board, on the IPv4 stack of
//! `net.zig`. It is what a client of HTTPS needs, and no more.
//!
//! Two cores use a socket. Core 0 (the interpreter) calls `connect`,
//! `write`, `read`, and `close`. The core of the Wi-Fi calls `rx` with
//! each TCP segment and `tick` in its loop, and does all the protocol
//! work. Between them, each socket has two rings with one writer and one
//! reader each: the send ring (core 0 writes, the Wi-Fi core reads) and
//! the receive ring (the Wi-Fi core writes, core 0 reads). The counters
//! of a ring only grow; a counter modulo the size gives the place.
//!
//! The protocol:
//!
//! - A connect sends a SYN with an MSS that fits a frame of the driver
//!   (`mss`). The peer then sends no larger segment.
//! - The bytes of the send ring stay until the peer acknowledges them.
//!   The sender keeps at most the window of the peer, and at most
//!   `max_flight` bytes, in flight.
//! - With no acknowledgement for the retransmission time, the sender goes
//!   back to the first byte that has no acknowledgement and sends again
//!   (go-back-N), with the time doubled each time, to `max_rto_us`. After
//!   `max_tries`, the socket fails.
//! - The receiver takes only the next byte in order, and acknowledges each
//!   segment. Its window is the free room of the receive ring.
//! - A close sends a FIN after the send ring is empty. A socket is free
//!   again after its FIN has an acknowledgement and the peer closed, or
//!   after `linger_us`. Each connect takes a new local port, so no wait of
//!   TIME-WAIT is necessary.
//!
//! The next hop of a datagram is the address itself on the link, else the
//! router of DHCP. A small ARP cache gives its MAC address.
//!
//! DNS: one A query at a time, over UDP to the server of DHCP, sent again
//! each second, 5 times.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");

/// The link: the functions and the addresses of `net.zig`. A test gives
/// its own.
pub const Link = struct {
    send: *const fn (frame: []const u8) bool,
    arp_request: *const fn (target: [4]u8) void,
    mac: *const [6]u8,
    ip: *const [4]u8,
    mask: *const [4]u8,
    router: *const [4]u8,
};

pub var link: ?Link = null;

/// The most bytes of TCP data in one frame of the driver: 512 bytes, less
/// the 16 bytes of the chip, 14 of Ethernet, 20 of IP, and 20 of TCP.
/// The cable of the Pi 5 takes a full frame.
pub const mss: u16 = if (cable) 1460 else 512 - 16 - 14 - 20 - 20;
pub const sockets = if (cable) 16 else 4;
/// The Pi 5, which has much memory and no chip with small frames.
const cable = builtin.cpu.arch == .aarch64 and builtin.cpu.model == &std.Target.aarch64.cpu.cortex_a76 and builtin.os.tag == .freestanding;
// The rings are small: a request of HTTPS is a few KB, and a reply
// streams through 16 KB at the pace of the reader. 4 sockets take 96 KB.
const tx_size = if (cable) 32 * 1024 else 8 * 1024;
const rx_size = if (cable) 64 * 1024 else 16 * 1024;
const max_flight = 8 * @as(u32, mss);
const first_rto_us: i64 = 1_000_000;
const max_rto_us: i64 = 8_000_000;
const max_tries = 8;
const linger_us: i64 = 10_000_000;

pub const State = enum(u8) {
    free,
    /// Core 0 asked for a connect; the Wi-Fi core has not sent the SYN yet.
    asked,
    syn_sent,
    open,
    /// Core 0 closed: the FIN goes after the send ring.
    closing,
    /// The peer sent a RST, or the connect timed out.
    failed,
};

const Ring = struct {
    head: std.atomic.Value(u32) = .init(0), // the count written
    tail: std.atomic.Value(u32) = .init(0), // the count read
};

const Socket = struct {
    state: std.atomic.Value(State) = .init(.free),
    /// The peer closed its side: no more bytes come.
    peer_closed: std.atomic.Value(bool) = .init(false),
    close_asked: std.atomic.Value(bool) = .init(false),
    dst_ip: [4]u8 = .{ 0, 0, 0, 0 },
    dst_port: u16 = 0,
    src_port: u16 = 0,
    tx: Ring = .{},
    rx: Ring = .{},
    tx_buf: [tx_size]u8 = undefined,
    rx_buf: [rx_size]u8 = undefined,
    // The state of the Wi-Fi core only.
    iss: u32 = 0,
    /// The sequence number of the byte at the tail of the send ring.
    snd_una: u32 = 0,
    snd_nxt: u32 = 0,
    snd_wnd: u32 = 0,
    rcv_nxt: u32 = 0,
    /// The window in the last segment that the board sent.
    rcv_told: u32 = 0,
    fin_sent: bool = false,
    fin_acked: bool = false,
    rto_us: i64 = first_rto_us,
    rto_at: i64 = 0,
    tries: u32 = 0,
    closed_at: i64 = 0,
    ack_due: bool = false,
};

var socks: [sockets]Socket = @splat(.{});
var next_port: u16 = 49152;
var now: i64 = 0;

// ---- The API of core 0 ----

/// Opens a connection to IP:PORT. Gives the socket, or null when all are
/// in use. `state` then gives `open` or `failed`.
pub fn connect(ip: [4]u8, port: u16) ?u8 {
    for (&socks, 0..) |*s, i| {
        if (s.state.load(.acquire) != .free) continue;
        s.dst_ip = ip;
        s.dst_port = port;
        s.src_port = next_port;
        next_port = if (next_port == 65535) 49152 else next_port + 1;
        s.tx.head.store(0, .release);
        s.tx.tail.store(0, .release);
        s.rx.head.store(0, .release);
        s.rx.tail.store(0, .release);
        s.peer_closed.store(false, .release);
        s.close_asked.store(false, .release);
        s.state.store(.asked, .release);
        return @intCast(i);
    }
    return null;
}

/// The address and the port of the peer of socket ID.
pub fn peer(id: u8) struct { ip: [4]u8, port: u16 } {
    return .{ .ip = socks[id].dst_ip, .port = socks[id].dst_port };
}

/// One letter for the state of each socket, for the status text:
/// f free, a asked, s syn sent, o open, c closing, x failed.
pub fn statesText(out: *[sockets]u8) []const u8 {
    for (&socks, 0..) |*s, i| out[i] = switch (s.state.load(.acquire)) {
        .free => 'f',
        .asked => 'a',
        .syn_sent => 's',
        .open => 'o',
        .closing => 'c',
        .failed => 'x',
    };
    return out[0..socks.len];
}

pub fn state(id: u8) State {
    return socks[id].state.load(.acquire);
}

/// No more bytes come: the peer closed, and the ring is empty.
pub fn eof(id: u8) bool {
    const s = &socks[id];
    if (s.state.load(.acquire) == .failed) return true;
    return s.peer_closed.load(.acquire) and s.rx.head.load(.acquire) == s.rx.tail.load(.acquire);
}

/// Puts bytes in the send ring. Gives the count that fit.
pub fn write(id: u8, data: []const u8) usize {
    const s = &socks[id];
    const st = s.state.load(.acquire);
    if (st != .open and st != .syn_sent and st != .asked) return 0;
    const head = s.tx.head.load(.monotonic);
    const tail = s.tx.tail.load(.acquire);
    const n: u32 = @intCast(@min(data.len, tx_size - (head -% tail)));
    for (0..n) |k| s.tx_buf[(head +% @as(u32, @intCast(k))) % tx_size] = data[k];
    s.tx.head.store(head +% n, .release);
    return n;
}

/// The free room of the send ring.
pub fn writable(id: u8) usize {
    const s = &socks[id];
    return tx_size - (s.tx.head.load(.acquire) -% s.tx.tail.load(.acquire));
}

/// Takes bytes from the receive ring. Gives the count.
pub fn read(id: u8, out: []u8) usize {
    const s = &socks[id];
    const head = s.rx.head.load(.acquire);
    const tail = s.rx.tail.load(.monotonic);
    const n: u32 = @intCast(@min(out.len, head -% tail));
    for (0..n) |k| out[k] = s.rx_buf[(tail +% @as(u32, @intCast(k))) % rx_size];
    s.rx.tail.store(tail +% n, .release);
    return n;
}

pub fn readable(id: u8) usize {
    const s = &socks[id];
    return s.rx.head.load(.acquire) -% s.rx.tail.load(.acquire);
}

/// Closes the socket: the bytes of the send ring still go, then a FIN.
/// The socket becomes free later; the caller must not use it again.
pub fn close(id: u8) void {
    socks[id].close_asked.store(true, .release);
}

// ---- ARP ----

const ArpEntry = struct { ip: [4]u8 = .{ 0, 0, 0, 0 }, mac: [6]u8 = undefined, used: bool = false };
var arp_cache: [8]ArpEntry = @splat(.{});
var arp_next: usize = 0;
var arp_asked_at: i64 = -1_000_000_000;

/// An ARP reply of the network: `net.zig` calls this.
pub fn arpLearn(ip: [4]u8, mac: [6]u8) void {
    for (&arp_cache) |*e| if (e.used and std.mem.eql(u8, &e.ip, &ip)) {
        e.mac = mac;
        return;
    };
    arp_cache[arp_next] = .{ .ip = ip, .mac = mac, .used = true };
    arp_next = (arp_next + 1) % arp_cache.len;
}

fn nextHop(l: Link, dst: [4]u8) [4]u8 {
    for (0..4) |k| if ((dst[k] & l.mask[k]) != (l.ip[k] & l.mask[k])) return l.router.*;
    return dst;
}

/// The MAC address of the next hop to DST, or null after an ARP request.
fn macOf(l: Link, dst: [4]u8) ?[6]u8 {
    const h = nextHop(l, dst);
    for (arp_cache) |e| if (e.used and std.mem.eql(u8, &e.ip, &h)) return e.mac;
    if (now - arp_asked_at >= 500_000) {
        arp_asked_at = now;
        l.arp_request(h);
    }
    return null;
}

// ---- Frames ----

var obuf: [@as(usize, mss) + 14 + 20 + 20 + 4]u8 = undefined;

fn put16(b: []u8, v: u16) void {
    std.mem.writeInt(u16, b[0..2], v, .big);
}

fn put32(b: []u8, v: u32) void {
    std.mem.writeInt(u32, b[0..4], v, .big);
}

fn sum16(b: []const u8, start: u32) u32 {
    var s = start;
    var i: usize = 0;
    while (i + 1 < b.len) : (i += 2) s += std.mem.readInt(u16, b[i..][0..2], .big);
    if (i < b.len) s += @as(u32, b[i]) << 8;
    return s;
}

fn fold(s0: u32) u16 {
    var s = s0;
    while (s >> 16 != 0) s = (s & 0xffff) + (s >> 16);
    return ~@as(u16, @intCast(s));
}

var ip_id: u16 = 1;

/// Sends an IPv4 datagram of PROTO with the payload in `obuf[34..][0..len]`.
/// For TCP and UDP the caller has written the header; this fills its
/// checksum with the pseudo header.
fn sendIp(l: Link, dst: [4]u8, proto: u8, len: usize) bool {
    const m = macOf(l, dst) orelse return false;
    @memcpy(obuf[0..6], &m);
    @memcpy(obuf[6..12], l.mac);
    put16(obuf[12..14], 0x0800);
    const h = obuf[14..34];
    h[0] = 0x45;
    h[1] = 0;
    put16(h[2..4], @intCast(20 + len));
    put16(h[4..6], ip_id);
    ip_id +%= 1;
    put16(h[6..8], 0x4000); // do not fragment
    h[8] = 64;
    h[9] = proto;
    put16(h[10..12], 0);
    @memcpy(h[12..16], l.ip);
    @memcpy(h[16..20], &dst);
    put16(h[10..12], fold(sum16(h, 0)));
    const p = obuf[34..][0..len];
    var pseudo = sum16(l.ip, 0);
    pseudo = sum16(&dst, pseudo);
    pseudo += proto;
    pseudo += @as(u32, @intCast(len));
    const at: usize = if (proto == 6) 16 else 6;
    put16(p[at..][0..2], 0);
    var c = fold(sum16(p, pseudo));
    if (proto == 17 and c == 0) c = 0xffff;
    put16(p[at..][0..2], c);
    return l.send(obuf[0 .. 34 + len]);
}

const FIN = 0x01;
const SYN = 0x02;
const RST = 0x04;
const PSH = 0x08;
const ACK = 0x10;

fn rxFree(s: *Socket) u32 {
    return rx_size - (s.rx.head.load(.monotonic) -% s.rx.tail.load(.acquire));
}

/// Sends a segment of S with FLAGS, sequence SEQ, and DATA.
fn segment(l: Link, s: *Socket, flags: u8, seq: u32, data: []const u8) bool {
    const opt: usize = if (flags & SYN != 0) 4 else 0;
    const t = obuf[34..];
    put16(t[0..2], s.src_port);
    put16(t[2..4], s.dst_port);
    put32(t[4..8], seq);
    put32(t[8..12], if (flags & ACK != 0) s.rcv_nxt else 0);
    t[12] = @intCast((20 + opt) / 4 << 4);
    t[13] = flags;
    const wnd = @min(rxFree(s), 65535);
    put16(t[14..16], @intCast(wnd));
    put16(t[16..18], 0);
    put16(t[18..20], 0);
    if (opt != 0) {
        t[20] = 2;
        t[21] = 4;
        put16(t[22..24], mss);
    }
    @memcpy(t[20 + opt ..][0..data.len], data);
    if (!sendIp(l, s.dst_ip, 6, 20 + opt + data.len)) return false;
    s.rcv_told = wnd;
    s.ack_due = false;
    return true;
}

fn free(s: *Socket) void {
    s.state.store(.free, .release);
}

fn fail(s: *Socket) void {
    s.state.store(.failed, .release);
    s.closed_at = now;
}

// ---- The Wi-Fi core ----

/// Takes a TCP segment from SRC; `net.zig` calls this. P is the TCP
/// header and the data.
pub fn rx(src: [4]u8, p: []const u8) void {
    const l = link orelse return;
    if (p.len < 20) return;
    const sport = std.mem.readInt(u16, p[0..2], .big);
    const dport = std.mem.readInt(u16, p[2..4], .big);
    const seq = std.mem.readInt(u32, p[4..8], .big);
    const ack = std.mem.readInt(u32, p[8..12], .big);
    const off = @as(usize, p[12] >> 4) * 4;
    const flags = p[13];
    const wnd = std.mem.readInt(u16, p[14..16], .big);
    if (off < 20 or off > p.len) return;
    const data = p[off..];
    for (&socks) |*s| {
        const st = s.state.load(.acquire);
        if (st == .free or st == .asked) continue;
        if (s.src_port != dport or s.dst_port != sport or !std.mem.eql(u8, &s.dst_ip, &src)) continue;
        if (flags & RST != 0) {
            if (st != .failed) fail(s);
            return;
        }
        if (st == .syn_sent) {
            if (flags & (SYN | ACK) != SYN | ACK or ack != s.iss +% 1) return;
            s.rcv_nxt = seq +% 1;
            s.snd_una = ack;
            s.snd_nxt = ack;
            s.snd_wnd = wnd;
            s.tries = 0;
            s.rto_us = first_rto_us;
            s.state.store(.open, .release);
            _ = segment(l, s, ACK, s.snd_nxt, &.{});
            return;
        }
        if (st == .failed) return;
        if (flags & ACK != 0) acked(s, ack, wnd);
        // The data: only the next byte in order.
        if (data.len > 0 or flags & FIN != 0) {
            if (seq == s.rcv_nxt and !s.peer_closed.load(.monotonic)) {
                const n: u32 = @intCast(@min(data.len, rxFree(s)));
                const head = s.rx.head.load(.monotonic);
                for (0..n) |k| s.rx_buf[(head +% @as(u32, @intCast(k))) % rx_size] = data[k];
                s.rx.head.store(head +% n, .release);
                s.rcv_nxt +%= n;
                if (flags & FIN != 0 and n == data.len) {
                    s.rcv_nxt +%= 1;
                    s.peer_closed.store(true, .release);
                }
            }
            s.ack_due = true;
        }
        if (s.ack_due) _ = segment(l, s, ACK, s.snd_nxt, &.{});
        return;
    }
    // A segment for no socket: a RST, unless it is one.
    if (flags & RST != 0) return;
}

/// An acknowledgement up to ACK, with the window WND.
fn acked(s: *Socket, ack: u32, wnd: u16) void {
    s.snd_wnd = wnd;
    const end = s.snd_nxt +% @intFromBool(s.fin_sent);
    // In (snd_una, end]: new bytes have an acknowledgement.
    const span = ack -% s.snd_una;
    if (span == 0 or span > end -% s.snd_una) return;
    var data_n = span;
    if (s.fin_sent and ack == end) {
        s.fin_acked = true;
        data_n -= 1;
    }
    s.tx.tail.store(s.tx.tail.load(.monotonic) +% data_n, .release);
    s.snd_una = ack;
    if (s.fin_acked) s.snd_una -%= 1;
    s.tries = 0;
    s.rto_us = first_rto_us;
    s.rto_at = now + s.rto_us;
}

/// The work of one turn of the loop of the Wi-Fi core.
pub fn tick(now_us: i64) void {
    now = now_us;
    const l = link orelse return;
    dnsTick(l);
    ntpTick(l);
    for (&socks) |*s| {
        switch (s.state.load(.acquire)) {
            .free => {},
            .asked => {
                s.iss = @truncate(@as(u64, @bitCast(now_us)) *% 2654435761);
                s.snd_una = s.iss;
                s.snd_nxt = s.iss +% 1;
                s.fin_sent = false;
                s.fin_acked = false;
                s.tries = 0;
                s.rto_us = first_rto_us;
                s.rto_at = now + s.rto_us;
                s.state.store(.syn_sent, .release);
                _ = segment(l, s, SYN, s.iss, &.{});
            },
            .syn_sent => if (now >= s.rto_at) {
                s.tries += 1;
                if (s.tries > max_tries or s.close_asked.load(.acquire)) {
                    fail(s);
                    continue;
                }
                s.rto_us = @min(s.rto_us * 2, max_rto_us);
                s.rto_at = now + s.rto_us;
                _ = segment(l, s, SYN, s.iss, &.{});
            },
            .open, .closing => sendMore(l, s),
            .failed => if (s.close_asked.load(.acquire) and now - s.closed_at >= 0) free(s),
        }
    }
}

fn sendMore(l: Link, s: *Socket) void {
    if (s.close_asked.load(.acquire) and s.state.load(.monotonic) == .open) {
        s.state.store(.closing, .release);
        s.closed_at = now;
    }
    const closing = s.state.load(.monotonic) == .closing;
    if (closing and ((s.fin_acked and s.peer_closed.load(.monotonic)) or now - s.closed_at >= linger_us)) {
        free(s);
        return;
    }
    // A timeout: back to the first byte with no acknowledgement.
    const in_flight = s.snd_nxt -% s.snd_una;
    if ((in_flight > 0 or (s.fin_sent and !s.fin_acked)) and now >= s.rto_at) {
        s.tries += 1;
        if (s.tries > max_tries) {
            fail(s);
            return;
        }
        s.snd_nxt = s.snd_una;
        s.fin_sent = false;
        s.rto_us = @min(s.rto_us * 2, max_rto_us);
        s.rto_at = now + s.rto_us;
    }
    // New segments in the window.
    const tail = s.tx.tail.load(.monotonic);
    const head = s.tx.head.load(.acquire);
    const queued = head -% tail;
    var sent_any = false;
    while (true) {
        const at = s.snd_nxt -% s.snd_una;
        if (at >= queued) break;
        const room = @min(s.snd_wnd, max_flight);
        if (at >= room) break;
        const n: u32 = @min(@as(u32, mss), queued - at, room - at);
        var buf: [mss]u8 = undefined;
        for (0..n) |k| buf[k] = s.tx_buf[(tail +% at +% @as(u32, @intCast(k))) % tx_size];
        if (!segment(l, s, ACK | PSH, s.snd_nxt, buf[0..n])) break;
        if (s.snd_nxt == s.snd_una) s.rto_at = now + s.rto_us;
        s.snd_nxt +%= n;
        sent_any = true;
    }
    // The FIN, after the last byte.
    if (closing and !s.fin_sent and s.snd_nxt -% s.snd_una == queued) {
        if (segment(l, s, ACK | FIN, s.snd_nxt, &.{})) {
            if (s.snd_nxt == s.snd_una) s.rto_at = now + s.rto_us;
            s.fin_sent = true;
        }
        sent_any = true;
    }
    // A window update after core 0 read: the peer can stop at a full ring.
    if (!sent_any and (s.ack_due or rxFree(s) >= s.rcv_told + 2 * @as(u32, mss) and s.rcv_told < rx_size / 2)) {
        _ = segment(l, s, ACK, s.snd_nxt, &.{});
    }
}

// ---- DNS ----

pub var dns_server: [4]u8 = .{ 0, 0, 0, 0 };
const dns_port: u16 = 53;
const dns_local: u16 = 5353;

pub const DnsState = enum(u8) { idle, asked, waiting, done, failed };
var dns_state = std.atomic.Value(DnsState).init(.idle);
var dns_name: [253]u8 = undefined;
var dns_len: usize = 0;
var dns_id: u16 = 0x5a01;
var dns_answer: [4]u8 = undefined;
var dns_tries: u32 = 0;
var dns_at: i64 = 0;

/// Core 0: starts the lookup of NAME. False while another one runs.
pub fn resolve(name: []const u8) bool {
    const st = dns_state.load(.acquire);
    if (st == .asked or st == .waiting) return false;
    if (name.len == 0 or name.len > dns_name.len) return false;
    @memcpy(dns_name[0..name.len], name);
    dns_len = name.len;
    dns_state.store(.asked, .release);
    return true;
}

/// Core 0: the result of the lookup: null while it runs.
pub fn resolved() ?DnsResult {
    return switch (dns_state.load(.acquire)) {
        .done => .{ .ip = dns_answer },
        .failed => .failed,
        .idle => .failed,
        else => null,
    };
}

pub const DnsResult = union(enum) { ip: [4]u8, failed };

fn dnsTick(l: Link) void {
    switch (dns_state.load(.acquire)) {
        .asked => {
            dns_id +%= 1;
            dns_tries = 0;
            dns_at = now;
            dns_state.store(.waiting, .release);
            dnsSend(l);
        },
        .waiting => if (now - dns_at >= 1_000_000) {
            dns_tries += 1;
            if (dns_tries >= 5) {
                dns_state.store(.failed, .release);
                return;
            }
            dns_at = now;
            dnsSend(l);
        },
        else => {},
    }
}

/// Writes the query of `dns_name` into Q. Gives its length, or null.
pub fn dnsQuery(q: []u8, id: u16, name: []const u8) ?usize {
    if (q.len < 12 + name.len + 2 + 4) return null;
    put16(q[0..2], id);
    put16(q[2..4], 0x0100); // a query, recursion desired
    put16(q[4..6], 1);
    @memset(q[6..12], 0);
    var at: usize = 12;
    var it = std.mem.splitScalar(u8, name, '.');
    while (it.next()) |label| {
        if (label.len == 0 or label.len > 63) return null;
        q[at] = @intCast(label.len);
        @memcpy(q[at + 1 ..][0..label.len], label);
        at += 1 + label.len;
    }
    q[at] = 0;
    put16(q[at + 1 ..][0..2], 1); // A
    put16(q[at + 3 ..][0..2], 1); // IN
    return at + 5;
}

fn dnsSend(l: Link) void {
    const u = obuf[34..];
    const n = dnsQuery(u[8..300], dns_id, dns_name[0..dns_len]) orelse {
        dns_state.store(.failed, .release);
        return;
    };
    put16(u[0..2], dns_local);
    put16(u[2..4], dns_port);
    put16(u[4..6], @intCast(8 + n));
    _ = sendIp(l, dns_server, 17, 8 + n);
}

/// A UDP datagram to the DNS port of the board; `net.zig` calls this
/// with the payload.
pub fn dnsRx(d: []const u8) void {
    if (dns_state.load(.acquire) != .waiting) return;
    if (dnsAnswer(d, dns_id)) |ip| {
        dns_answer = ip;
        dns_state.store(.done, .release);
    } else if (d.len >= 4 and std.mem.readInt(u16, d[0..2], .big) == dns_id and d[3] & 0x0f != 0) {
        dns_state.store(.failed, .release);
    }
}

/// The first A record of the answer D to the query ID.
pub fn dnsAnswer(d: []const u8, id: u16) ?[4]u8 {
    if (d.len < 12 or std.mem.readInt(u16, d[0..2], .big) != id) return null;
    if (d[2] & 0x80 == 0 or d[3] & 0x0f != 0) return null;
    const qd = std.mem.readInt(u16, d[4..6], .big);
    const an = std.mem.readInt(u16, d[6..8], .big);
    var at: usize = 12;
    for (0..qd) |_| {
        at = skipName(d, at) orelse return null;
        at += 4;
    }
    for (0..an) |_| {
        at = skipName(d, at) orelse return null;
        if (at + 10 > d.len) return null;
        const typ = std.mem.readInt(u16, d[at..][0..2], .big);
        const len = std.mem.readInt(u16, d[at + 8 ..][0..2], .big);
        at += 10;
        if (at + len > d.len) return null;
        if (typ == 1 and len == 4) return d[at..][0..4].*;
        at += len;
    }
    return null;
}

fn skipName(d: []const u8, start: usize) ?usize {
    var at = start;
    while (at < d.len) {
        const n = d[at];
        if (n == 0) return at + 1;
        if (n & 0xc0 == 0xc0) return if (at + 2 <= d.len) at + 2 else null;
        at += 1 + n;
    }
    return null;
}

// ---- SNTP ----

/// The server of the time: option 42 of DHCP, else time.google.com.
pub var ntp_server: [4]u8 = .{ 216, 239, 35, 0 };
/// time.google.com, for a server of DHCP that does not answer: many
/// routers name themselves in option 42 and run no server of the time.
const ntp_public: [4]u8 = .{ 216, 239, 35, 0 };
var ntp_unanswered: u32 = 0;
/// The server of option 42 of DHCP, or zeros.
pub var ntp_dhcp: [4]u8 = .{ 0, 0, 0, 0 };
const ntp_port: u16 = 123;
const ntp_local: u16 = 5123;
/// The Unix time in ns at monotonic time 0, once the server answered.
var wall_offset = std.atomic.Value(i64).init(0);
var ntp_synced = std.atomic.Value(bool).init(false);
var ntp_at: i64 = 0;
var ntp_sent_at: i64 = 0;
/// The tests of TCP turn the queries off.
var ntp_on = true;
/// The seconds from 1900 (NTP) to 1970 (Unix).
const ntp_epoch: i64 = 2_208_988_800;

/// The Unix time in ns, or null before the first answer of the server.
pub fn wallNs(mono_us: i64) ?i64 {
    if (!ntp_synced.load(.acquire)) return null;
    return wall_offset.load(.monotonic) + mono_us * 1000;
}

fn ntpTick(l: Link) void {
    if (!ntp_on) return;
    // A query each 2 s until the first answer, then each 15 minutes.
    const every: i64 = if (ntp_synced.load(.monotonic)) 900_000_000 else 2_000_000;
    if (now - ntp_at < every and ntp_at != 0) return;
    ntp_at = now;
    if (!ntp_synced.load(.monotonic)) {
        ntp_unanswered += 1;
        // After 5 queries with no answer, the other server.
        if (ntp_unanswered % 5 == 0) {
            const other = if (std.mem.eql(u8, &ntp_server, &ntp_public)) ntp_dhcp else ntp_public;
            if (!std.mem.eql(u8, &other, &.{ 0, 0, 0, 0 })) ntp_server = other;
        }
    }
    const u = obuf[34..];
    put16(u[0..2], ntp_local);
    put16(u[2..4], ntp_port);
    put16(u[4..6], 8 + 48);
    const q = u[8..56];
    @memset(q, 0);
    q[0] = 0x23; // no leap warning, version 4, a client
    ntp_sent_at = now;
    _ = sendIp(l, ntp_server, 17, 8 + 48);
}

/// A UDP datagram to the SNTP port of the board.
pub fn ntpRx(d: []const u8) void {
    if (ntpTime(d)) |unix_ns| {
        // The answer left the server about half the round trip ago.
        const half = @divTrunc(now - ntp_sent_at, 2);
        wall_offset.store(unix_ns - (now - half) * 1000, .monotonic);
        ntp_synced.store(true, .release);
    }
}

/// The transmit time of an answer of a server, in Unix ns.
pub fn ntpTime(d: []const u8) ?i64 {
    if (d.len < 48 or d[0] & 0x07 != 4) return null;
    if (d[1] == 0 or d[1] > 15) return null; // a kiss of death or no stratum
    const sec = std.mem.readInt(u32, d[40..44], .big);
    const frac = std.mem.readInt(u32, d[44..48], .big);
    const unix = @as(i64, sec) - ntp_epoch;
    if (unix < 1_700_000_000) return null;
    return unix * 1_000_000_000 + @as(i64, @intCast((@as(u64, frac) * 1_000_000_000) >> 32));
}

// ---- Tests: a peer in memory ----

const testing = std.testing;
var t_mac: [6]u8 = .{ 2, 0, 0, 0, 0, 1 };
var t_ip: [4]u8 = .{ 192, 168, 1, 10 };
var t_mask: [4]u8 = .{ 255, 255, 255, 0 };
var t_router: [4]u8 = .{ 192, 168, 1, 1 };
var t_frames: [64][512]u8 = undefined;
var t_lens: [64]usize = undefined;
var t_n: usize = 0;
var t_arps: u32 = 0;

fn tSend(f: []const u8) bool {
    @memcpy(t_frames[t_n][0..f.len], f);
    t_lens[t_n] = f.len;
    t_n += 1;
    return true;
}

fn tArp(_: [4]u8) void {
    t_arps += 1;
}

fn tReset() void {
    socks = @splat(.{});
    arp_cache = @splat(.{});
    t_n = 0;
    t_arps = 0;
    ntp_on = false;
    link = .{ .send = tSend, .arp_request = tArp, .mac = &t_mac, .ip = &t_ip, .mask = &t_mask, .router = &t_router };
}

/// The TCP part of the frame K that the board sent.
fn tTcp(k: usize) []const u8 {
    return t_frames[k][34..t_lens[k]];
}

/// A segment from the peer to socket S.
fn tPeer(s: *Socket, flags: u8, seq: u32, ack: u32, wnd: u16, data: []const u8) void {
    var b: [600]u8 = undefined;
    put16(b[0..2], s.dst_port);
    put16(b[2..4], s.src_port);
    put32(b[4..8], seq);
    put32(b[8..12], ack);
    b[12] = 5 << 4;
    b[13] = flags;
    put16(b[14..16], wnd);
    @memset(b[16..20], 0);
    @memcpy(b[20..][0..data.len], data);
    rx(s.dst_ip, b[0 .. 20 + data.len]);
}

test "a connect waits for ARP, sends a SYN with the MSS, and opens on the SYN-ACK" {
    tReset();
    const id = connect(.{ 93, 184, 216, 34 }, 443).?;
    tick(0);
    // No MAC of the router yet: an ARP request, no frame.
    try testing.expectEqual(@as(usize, 0), t_n);
    try testing.expectEqual(@as(u32, 1), t_arps);
    arpLearn(t_router, .{ 2, 0, 0, 0, 0, 0xfe });
    tick(1_500_000); // the time of the SYN goes again
    try testing.expectEqual(@as(usize, 1), t_n);
    const syn = tTcp(0);
    try testing.expectEqual(@as(u8, SYN), syn[13]);
    try testing.expectEqual(@as(u16, 443), std.mem.readInt(u16, syn[2..4], .big));
    try testing.expectEqual(mss, std.mem.readInt(u16, syn[22..24], .big));
    // The frame goes to the MAC of the router.
    try testing.expectEqualSlices(u8, &.{ 2, 0, 0, 0, 0, 0xfe }, t_frames[0][0..6]);
    const s = &socks[id];
    tPeer(s, SYN | ACK, 1000, s.iss +% 1, 8000, &.{});
    try testing.expectEqual(State.open, state(id));
    try testing.expectEqual(@as(u8, ACK), tTcp(1)[13]);
}

test "data goes in segments of the MSS, and comes back in order" {
    tReset();
    arpLearn(t_router, .{ 2, 0, 0, 0, 0, 0xfe });
    const id = connect(.{ 8, 8, 8, 8 }, 80).?;
    tick(0);
    const s = &socks[id];
    tPeer(s, SYN | ACK, 5000, s.iss +% 1, 60000, &.{});
    var msg: [1000]u8 = undefined;
    for (&msg, 0..) |*b, i| b.* = @truncate(i);
    try testing.expectEqual(@as(usize, 1000), write(id, &msg));
    t_n = 0;
    tick(10);
    // 1000 bytes: 442, 442, 116.
    try testing.expectEqual(@as(usize, 3), t_n);
    try testing.expectEqual(@as(usize, 20 + mss), tTcp(0).len);
    try testing.expectEqual(@as(usize, 20 + 116), tTcp(2).len);
    // The peer acknowledges all: the ring is empty.
    tPeer(s, ACK, 5001, s.snd_nxt, 60000, &.{});
    try testing.expectEqual(@as(usize, tx_size), writable(id));
    // A reply, then one out of order that the board drops.
    tPeer(s, ACK | PSH, 5001, s.snd_nxt, 60000, "hello ");
    tPeer(s, ACK | PSH, 5020, s.snd_nxt, 60000, "late");
    tPeer(s, ACK | PSH | FIN, 5007, s.snd_nxt, 60000, "world");
    var got: [32]u8 = undefined;
    const n = read(id, &got);
    try testing.expectEqualStrings("hello world", got[0..n]);
    try testing.expect(eof(id));
}

test "a lost segment goes again after the timeout" {
    tReset();
    arpLearn(t_router, .{ 2, 0, 0, 0, 0, 0xfe });
    const id = connect(.{ 8, 8, 8, 8 }, 80).?;
    tick(0);
    const s = &socks[id];
    tPeer(s, SYN | ACK, 1, s.iss +% 1, 60000, &.{});
    _ = write(id, "abc");
    t_n = 0;
    tick(100);
    try testing.expectEqual(@as(usize, 1), t_n);
    tick(500_000);
    try testing.expectEqual(@as(usize, 1), t_n);
    tick(1_200_000);
    try testing.expectEqual(@as(usize, 2), t_n);
    try testing.expectEqualStrings("abc", tTcp(1)[20..]);
    // A close: the FIN after the acknowledgement of the data.
    tPeer(s, ACK, 2, s.snd_nxt, 60000, &.{});
    close(id);
    tick(1_300_000);
    try testing.expectEqual(@as(u8, ACK | FIN), tTcp(t_n - 1)[13]);
    tPeer(s, ACK | FIN, 2, s.snd_nxt +% 1, 60000, &.{});
    tick(1_400_000);
    try testing.expectEqual(State.free, state(id));
}

test "a RST fails the socket" {
    tReset();
    arpLearn(t_router, .{ 2, 0, 0, 0, 0, 0xfe });
    const id = connect(.{ 8, 8, 8, 8 }, 80).?;
    tick(0);
    tPeer(&socks[id], RST | ACK, 0, socks[id].iss +% 1, 0, &.{});
    try testing.expectEqual(State.failed, state(id));
    try testing.expect(eof(id));
}

test "a DNS query and its answer" {
    var q: [300]u8 = undefined;
    const n = dnsQuery(&q, 0x1234, "api.anthropic.com").?;
    try testing.expectEqualSlices(u8, "\x03api\x09anthropic\x03com\x00", q[12 .. n - 4]);
    // The answer: the question, then a CNAME and an A record.
    var a: [200]u8 = undefined;
    @memcpy(a[0..n], q[0..n]);
    a[2] = 0x81;
    a[3] = 0x80;
    put16(a[6..8], 2);
    var at = n;
    const rr1 = [_]u8{ 0xc0, 0x0c, 0, 5, 0, 1, 0, 0, 0, 60, 0, 2, 0xc0, 0x0c };
    @memcpy(a[at..][0..rr1.len], &rr1);
    at += rr1.len;
    const rr2 = [_]u8{ 0xc0, 0x0c, 0, 1, 0, 1, 0, 0, 0, 60, 0, 4, 160, 79, 104, 10 };
    @memcpy(a[at..][0..rr2.len], &rr2);
    at += rr2.len;
    try testing.expectEqual([4]u8{ 160, 79, 104, 10 }, dnsAnswer(a[0..at], 0x1234).?);
    try testing.expectEqual(@as(?[4]u8, null), dnsAnswer(a[0..at], 0x1235));
}

test "the time of an answer of SNTP" {
    var d: [48]u8 = @splat(0);
    d[0] = 0x24; // version 4, a server
    d[1] = 2;
    // 2026-12-17 00:00:00 UTC is Unix 1_797_465_600.
    std.mem.writeInt(u32, d[40..44], @intCast(1_797_465_600 + ntp_epoch), .big);
    std.mem.writeInt(u32, d[44..48], 1 << 31, .big);
    try testing.expectEqual(@as(i64, 1_797_465_600_500_000_000), ntpTime(&d).?);
    d[1] = 0;
    try testing.expectEqual(@as(?i64, null), ntpTime(&d));
}
