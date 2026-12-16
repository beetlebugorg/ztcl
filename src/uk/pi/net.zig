//! A small IPv4 stack for the Wi-Fi of the Pi Zero 2 W, on the core of
//! the Wi-Fi driver (`wifi.serve`). It has what a debug link needs:
//!
//! - DHCP: a DISCOVER, then a REQUEST of the first OFFER. Until the ACK,
//!   the DISCOVER goes again each 2 s.
//! - ARP: an answer to a request for the address of the board.
//! - UDP: a broadcast of the stats text to port 5140 each second. The
//!   text comes from another core through `publish`, in two buffers.
//!
//! The frames are Ethernet II frames. The checksum of a UDP datagram is
//! 0 (no checksum), as IPv4 permits. There is no fragment and no route:
//! each datagram goes to the broadcast address of the link.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub const stats_port: u16 = 5140;

/// The function that sends a frame: `wifi.sendEth`.
pub var send: ?*const fn (frame: []const u8) bool = null;

pub var mac: [6]u8 = .{ 0, 0, 0, 0, 0, 0 };
pub var ip: [4]u8 = .{ 0, 0, 0, 0 };
var server: [4]u8 = .{ 0, 0, 0, 0 };
var offered: [4]u8 = .{ 0, 0, 0, 0 };
var xid: u32 = 0x7a7c_0001;

const Dhcp = enum { idle, discover, request, bound };
var dhcp: Dhcp = .idle;
var next_dhcp: i64 = 0;
var next_stats: i64 = 0;
pub var sent: u32 = 0;
pub var received: u32 = 0;

// ---- The stats text, from another core ----

var texts: [2][1024]u8 = undefined;
var lens: [2]u32 = .{ 0, 0 };
var latest = std.atomic.Value(u32).init(0);
var have_text = std.atomic.Value(bool).init(false);

/// Gives the text to send in the next stats datagram. One core calls it.
pub fn publish(text: []const u8) void {
    const n = 1 - latest.load(.acquire);
    const k = @min(text.len, texts[n].len);
    @memcpy(texts[n][0..k], text[0..k]);
    lens[n] = @intCast(k);
    latest.store(n, .release);
    have_text.store(true, .release);
}

// ---- Frames ----

var frame: [600]u8 = undefined;

fn put16(b: []u8, v: u16) void {
    std.mem.writeInt(u16, b[0..2], v, .big);
}

fn checksum(b: []const u8) u16 {
    var sum: u32 = 0;
    var i: usize = 0;
    while (i + 1 < b.len) : (i += 2) sum += std.mem.readInt(u16, b[i..][0..2], .big);
    if (i < b.len) sum += @as(u32, b[i]) << 8;
    while (sum >> 16 != 0) sum = (sum & 0xffff) + (sum >> 16);
    return ~@as(u16, @intCast(sum));
}

/// Sends a UDP datagram to the broadcast address of the link.
fn udpBroadcast(src_port: u16, dst_port: u16, src_ip: [4]u8, payload: []const u8) bool {
    const f = send orelse return false;
    const total = 14 + 20 + 8 + payload.len;
    if (total > frame.len) return false;
    @memset(frame[0..6], 0xff);
    @memcpy(frame[6..12], &mac);
    put16(frame[12..14], 0x0800);
    const iph = frame[14..34];
    iph[0] = 0x45;
    iph[1] = 0;
    put16(iph[2..4], @intCast(20 + 8 + payload.len));
    put16(iph[4..6], @truncate(sent));
    put16(iph[6..8], 0);
    iph[8] = 64;
    iph[9] = 17;
    put16(iph[10..12], 0);
    @memcpy(iph[12..16], &src_ip);
    @memset(iph[16..20], 0xff);
    put16(iph[10..12], checksum(iph));
    const u = frame[34..42];
    put16(u[0..2], src_port);
    put16(u[2..4], dst_port);
    put16(u[4..6], @intCast(8 + payload.len));
    put16(u[6..8], 0);
    @memcpy(frame[42..][0..payload.len], payload);
    sent +%= 1;
    return f(frame[0..total]);
}

// ---- DHCP ----

fn dhcpSend(kind: u8) void {
    var b: [300]u8 = @splat(0);
    b[0] = 1; // a request
    b[1] = 1; // Ethernet
    b[2] = 6;
    std.mem.writeInt(u32, b[4..8], xid, .big);
    put16(b[10..12], 0x8000); // answer by broadcast
    @memcpy(b[28..34], &mac);
    std.mem.writeInt(u32, b[236..240], 0x6382_5363, .big);
    var n: usize = 240;
    const opt = struct {
        fn add(buf: []u8, at: *usize, code: u8, data: []const u8) void {
            buf[at.*] = code;
            buf[at.* + 1] = @intCast(data.len);
            @memcpy(buf[at.* + 2 ..][0..data.len], data);
            at.* += 2 + data.len;
        }
    };
    opt.add(&b, &n, 53, &.{kind});
    if (kind == 3) {
        opt.add(&b, &n, 50, &offered);
        opt.add(&b, &n, 54, &server);
    }
    opt.add(&b, &n, 12, "ztk-pi");
    opt.add(&b, &n, 55, &.{ 1, 3, 6 });
    b[n] = 255;
    n += 1;
    _ = udpBroadcast(68, 67, .{ 0, 0, 0, 0 }, b[0..@max(n, 300)]);
}

fn dhcpRecv(d: []const u8) void {
    if (d.len < 240 or d[0] != 2) return;
    if (std.mem.readInt(u32, d[4..8], .big) != xid) return;
    if (!std.mem.eql(u8, d[28..34], &mac)) return;
    var kind: u8 = 0;
    var sid: [4]u8 = .{ 0, 0, 0, 0 };
    var i: usize = 240;
    while (i + 1 < d.len and d[i] != 255) {
        if (d[i] == 0) {
            i += 1;
            continue;
        }
        const len = d[i + 1];
        if (i + 2 + len > d.len) break;
        const v = d[i + 2 ..][0..len];
        if (d[i] == 53 and len >= 1) kind = v[0];
        if (d[i] == 54 and len >= 4) @memcpy(&sid, v[0..4]);
        i += 2 + len;
    }
    switch (kind) {
        2 => if (dhcp == .discover) { // an OFFER
            @memcpy(&offered, d[16..20]);
            server = sid;
            dhcp = .request;
            dhcpSend(3);
        },
        5 => if (dhcp == .request) { // an ACK
            @memcpy(&ip, d[16..20]);
            dhcp = .bound;
        },
        6 => dhcp = .discover, // a NAK
        else => {},
    }
}

// ---- Input ----

/// Takes one Ethernet frame from the Wi-Fi driver.
pub fn rx(f: []const u8) void {
    if (f.len < 14) return;
    received +%= 1;
    const kind = std.mem.readInt(u16, f[12..14], .big);
    const p = f[14..];
    if (kind == 0x0806) return arp(p);
    if (kind != 0x0800 or p.len < 20 or p[0] >> 4 != 4) return;
    const hl = @as(usize, p[0] & 0x0f) * 4;
    const tl = std.mem.readInt(u16, p[2..4], .big);
    if (hl < 20 or tl > p.len or tl < hl + 8 or p[9] != 17) return;
    const u = p[hl..tl];
    const dst = std.mem.readInt(u16, u[2..4], .big);
    if (dst == 68) dhcpRecv(u[8..]);
}

fn arp(p: []const u8) void {
    if (p.len < 28 or dhcp != .bound) return;
    if (std.mem.readInt(u16, p[6..8], .big) != 1) return; // a request
    if (!std.mem.eql(u8, p[24..28], &ip)) return;
    const f = send orelse return;
    var b: [42]u8 = undefined;
    @memcpy(b[0..6], p[8..14]);
    @memcpy(b[6..12], &mac);
    put16(b[12..14], 0x0806);
    put16(b[14..16], 1);
    put16(b[16..18], 0x0800);
    b[18] = 6;
    b[19] = 4;
    put16(b[20..22], 2); // a reply
    @memcpy(b[22..28], &mac);
    @memcpy(b[28..32], &ip);
    @memcpy(b[32..38], p[8..14]);
    @memcpy(b[38..42], p[14..18]);
    _ = f(&b);
}

// ---- The loop ----

/// The work of one turn of the loop of the Wi-Fi core, at the time
/// `now_us`.
pub fn tick(now_us: i64) void {
    switch (dhcp) {
        .idle => {
            dhcp = .discover;
            next_dhcp = 0;
        },
        .discover, .request => if (now_us >= next_dhcp) {
            dhcp = .discover;
            xid +%= 1;
            dhcpSend(1);
            next_dhcp = now_us + 2_000_000;
        },
        .bound => if (now_us >= next_stats) {
            next_stats = now_us + 1_000_000;
            if (have_text.load(.acquire)) {
                const n = latest.load(.acquire);
                _ = udpBroadcast(stats_port, stats_port, ip, texts[n][0..lens[n]]);
            }
        },
    }
}

/// True when the board has an address.
pub fn bound() bool {
    return dhcp == .bound;
}

test "the checksum of an IPv4 header" {
    // The example header of RFC 1071 style checks: a header whose sum is
    // 0xffff gives 0.
    const h = [_]u8{ 0x45, 0x00, 0x00, 0x73, 0x00, 0x00, 0x40, 0x00, 0x40, 0x11, 0xb8, 0x61, 0xc0, 0xa8, 0x00, 0x01, 0xc0, 0xa8, 0x00, 0xc7 };
    try std.testing.expectEqual(@as(u16, 0), checksum(&h));
}
