//! A small IPv4 stack for the Wi-Fi of the Pi Zero 2 W, on the core of
//! the Wi-Fi driver (`wifi.serve`). It has what a debug link needs:
//!
//! - DHCP: a DISCOVER, then a REQUEST of the first OFFER. Until the ACK,
//!   the DISCOVER goes again each 2 s.
//! - ARP: an answer to a request for the address of the board.
//! - ICMP: an answer to an echo request (ping).
//! - UDP: the stats text to port 5140 of the host each second. The
//!   text comes from another core through `publish`, in two buffers.
//!   The next hop is the host when it is on the link (the mask of DHCP),
//!   else the router of DHCP; ARP gives its MAC address. With no host,
//!   the datagram is a broadcast of the link.
//!
//! - A script on UDP port 5141: chunks with the magic "ZTKS", the total
//!   length, and the offset (u32, little-endian), then the bytes. Each
//!   chunk gets an answer "ZTKA" with the count of bytes that the board
//!   has, so the sender sends a lost chunk again. A whole script goes to
//!   another core through `takeScript`.
//!
//! The frames are Ethernet II frames. The checksum of a UDP datagram is
//! 0 (no checksum), as IPv4 permits. There is no fragment.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcp = @import("tcp.zig");

pub const stats_port: u16 = 5140;
pub const script_port: u16 = 5141;
/// The most bytes of a UDP payload that one frame of the driver carries.
pub const max_payload = 512 - 12 - 4 - 42;

/// The function that sends a frame: `send` of the net driver.
pub var send: ?*const fn (frame: []const u8) bool = null;

/// Takes scripts and kernels from the network, and sends the state of the board
/// to it: for the work on the Zero. A board for a person turns this off before
/// the first frame.
pub var remote = true;

pub var mac: [6]u8 = .{ 0, 0, 0, 0, 0, 0 };
pub var ip: [4]u8 = .{ 0, 0, 0, 0 };
pub var mask: [4]u8 = .{ 255, 255, 255, 0 };
pub var router: [4]u8 = .{ 0, 0, 0, 0 };
/// The address of the host that gets the stats; 0.0.0.0: a broadcast.
pub var host: [4]u8 = .{ 0, 0, 0, 0 };
/// The MAC address of the next hop to the host, when ARP gave it.
var hop_mac: ?[6]u8 = null;
var next_arp: i64 = 0;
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

// ---- The observe snapshot ----
//
// A line of the observe service in push mode (`observe.snapshotLine` of
// ztcl), sent to the host on port 5142 in parts: "ZTKO", the number of
// the line (u32), the part and the count of parts (u16 each), then at
// most `obs_part` bytes. A relay on the host joins the parts and serves
// the clients of the panel. Core 0 fills the buffer only when core 3 has
// sent the last line, so neither core waits.

pub const observe_port: u16 = 5142;
const obs_part = 430;
var obs_buf: [32 * 1024]u8 = undefined;
var obs_len = std.atomic.Value(u32).init(0);
var obs_seq: u32 = 0;

/// Gives a snapshot line to send. False when the last one is not sent
/// yet, or the line is too long: the caller tries again later.
pub fn pushObserve(line: []const u8) bool {
    if (obs_len.load(.acquire) != 0 or line.len == 0 or line.len > obs_buf.len) return false;
    @memcpy(obs_buf[0..line.len], line);
    obs_len.store(@intCast(line.len), .release);
    return true;
}

fn sendObserve(m: [6]u8) void {
    const n = obs_len.load(.acquire);
    if (n == 0) return;
    obs_seq +%= 1;
    const parts: u16 = @intCast((n + obs_part - 1) / obs_part);
    var b: [12 + obs_part]u8 = undefined;
    @memcpy(b[0..4], "ZTKO");
    std.mem.writeInt(u32, b[4..8], obs_seq, .little);
    std.mem.writeInt(u16, b[10..12], parts, .little);
    var k: u16 = 0;
    while (k < parts) : (k += 1) {
        const off = @as(usize, k) * obs_part;
        const len = @min(obs_part, n - off);
        std.mem.writeInt(u16, b[8..10], k, .little);
        @memcpy(b[12..][0..len], obs_buf[off..][0..len]);
        _ = udpTo(m, host, observe_port, observe_port, ip, b[0 .. 12 + len]);
    }
    obs_len.store(0, .release);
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
    return udpTo(.{ 0xff, 0xff, 0xff, 0xff, 0xff, 0xff }, .{ 255, 255, 255, 255 }, src_port, dst_port, src_ip, payload);
}

/// Sends a UDP datagram to DST_IP through the MAC address DST_MAC.
fn udpTo(dst_mac: [6]u8, dst_ip: [4]u8, src_port: u16, dst_port: u16, src_ip: [4]u8, payload: []const u8) bool {
    const f = send orelse return false;
    const total = 14 + 20 + 8 + payload.len;
    if (total > frame.len) return false;
    @memcpy(frame[0..6], &dst_mac);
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
    @memcpy(iph[16..20], &dst_ip);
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
    var got_mask: [4]u8 = mask;
    var got_router: [4]u8 = router;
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
        if (d[i] == 1 and len >= 4) @memcpy(&got_mask, v[0..4]);
        if (d[i] == 3 and len >= 4) @memcpy(&got_router, v[0..4]);
        if (d[i] == 6 and len >= 4) @memcpy(&tcp.dns_server, v[0..4]);
        if (d[i] == 42 and len >= 4) {
            @memcpy(&tcp.ntp_server, v[0..4]);
            @memcpy(&tcp.ntp_dhcp, v[0..4]);
        }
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
            mask = got_mask;
            router = got_router;
            hop_mac = null;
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
    if (hl < 20 or tl > p.len or tl < hl + 8) return;
    // A datagram from the host comes from the next hop to it: its source
    // MAC address is that hop, also when ARP gave no answer.
    if (dhcp == .bound and std.mem.eql(u8, p[12..16], &host)) hop_mac = f[6..12].*;
    if (p[9] == 1) return icmp(f[6..12], p[0..tl], hl);
    if (p[9] == 6 and dhcp == .bound and std.mem.eql(u8, p[16..20], &ip)) return tcp.rx(p[12..16].*, p[hl..tl]);
    if (p[9] != 17) return;
    const u = p[hl..tl];
    if (dhcp == .bound and std.mem.readInt(u16, u[2..4], .big) == 5353 and std.mem.readInt(u16, u[0..2], .big) == 53) return tcp.dnsRx(u[8..]);
    if (dhcp == .bound and std.mem.readInt(u16, u[2..4], .big) == 5123 and std.mem.readInt(u16, u[0..2], .big) == 123) return tcp.ntpRx(u[8..]);
    if (toDhcp(u)) return dhcpRecv(u[8..]);
    if (!remote) return;
    // A script or a kernel comes only from the host of the image, when
    // the image names one. An address can be false, so this stops a
    // mistake and not an attack.
    const any_host = std.mem.eql(u8, &host, &.{ 0, 0, 0, 0 });
    const dst = std.mem.readInt(u16, u[2..4], .big);
    if (dst == script_port and dhcp == .bound and (any_host or std.mem.eql(u8, p[12..16], &host))) {
        // One handler for each datagram: an answer can wait for credit, and
        // that wait reads new frames into the buffer of this one.
        const from = std.mem.readInt(u16, u[0..2], .big);
        const d = u[8..];
        if (std.mem.startsWith(u8, d, "ZTKS")) {
            scriptChunk(f[6..12].*, p[12..16].*, from, d);
        } else if (std.mem.startsWith(u8, d, "ZTKE")) {
            evalChunk(f[6..12].*, p[12..16].*, from, d);
        } else if (std.mem.startsWith(u8, d, "ZTKQ")) {
            evalQuery(f[6..12].*, p[12..16].*, from, d);
        } else kernelChunk(f[6..12].*, p[12..16].*, from, d);
    }
}

fn toDhcp(u: []const u8) bool {
    return std.mem.readInt(u16, u[2..4], .big) == 68;
}

/// The next hop to the host: the host on the link, else the router.
fn hop() [4]u8 {
    for (0..4) |k| if ((host[k] & mask[k]) != (ip[k] & mask[k])) return router;
    return host;
}

pub fn arpRequest(target: [4]u8) void {
    const f = send orelse return;
    var b: [42]u8 = undefined;
    @memset(b[0..6], 0xff);
    @memcpy(b[6..12], &mac);
    put16(b[12..14], 0x0806);
    put16(b[14..16], 1);
    put16(b[16..18], 0x0800);
    b[18] = 6;
    b[19] = 4;
    put16(b[20..22], 1);
    @memcpy(b[22..28], &mac);
    @memcpy(b[28..32], &ip);
    @memset(b[32..38], 0);
    @memcpy(b[38..42], &target);
    _ = f(&b);
}

/// An answer to an echo request: the same data, type 0, from this board.
fn icmp(src_mac: []const u8, p: []const u8, hl: usize) void {
    if (dhcp != .bound or p.len < hl + 8 or p[hl] != 8) return;
    if (!std.mem.eql(u8, p[16..20], &ip)) return;
    const f = send orelse return;
    const total = 14 + p.len;
    if (total > frame.len) return;
    @memcpy(frame[0..6], src_mac);
    @memcpy(frame[6..12], &mac);
    put16(frame[12..14], 0x0800);
    const o = frame[14..total];
    @memcpy(o, p);
    @memcpy(o[12..16], p[16..20]);
    @memcpy(o[16..20], p[12..16]);
    o[8] = 64;
    put16(o[10..12], 0);
    put16(o[10..12], checksum(o[0..hl]));
    o[hl] = 0;
    put16(o[hl + 2 ..][0..2], 0);
    put16(o[hl + 2 ..][0..2], checksum(o[hl..]));
    _ = f(frame[0..total]);
}

fn arp(p: []const u8) void {
    if (p.len < 28 or dhcp != .bound) return;
    const op = std.mem.readInt(u16, p[6..8], .big);
    if (op == 2) {
        // A reply: the MAC address of the next hop.
        if (std.mem.eql(u8, p[14..18], &hop())) hop_mac = p[8..14].*;
        tcp.arpLearn(p[14..18].*, p[8..14].*);
        return;
    }
    if (op != 1) return; // a request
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
        .bound => {
            if (tcp.link == null) tcp.link = .{ .send = send.?, .arp_request = arpRequest, .mac = &mac, .ip = &ip, .mask = &mask, .router = &router };
            tcp.tick(now_us);
            if (!remote) return;
            const to_host = !std.mem.eql(u8, &host, &.{ 0, 0, 0, 0 });
            if (to_host and hop_mac == null and now_us >= next_arp) {
                arpRequest(hop());
                next_arp = now_us + 1_000_000;
            }
            if (to_host) if (hop_mac) |m| sendObserve(m);
            if (now_us >= next_stats) {
                next_stats = now_us + 1_000_000;
                if (have_text.load(.acquire)) {
                    const n = latest.load(.acquire);
                    // A frame of the chip is at most 512 bytes in this
                    // driver: 12 SDPCM + 4 BDC + 42 of the headers.
                    const t = texts[n][0..@min(lens[n], max_payload)];
                    if (!to_host) {
                        _ = udpBroadcast(stats_port, stats_port, ip, t);
                    } else if (hop_mac) |m| _ = udpTo(m, host, stats_port, stats_port, ip, t);
                }
                // A wait of core 0 on the network of 3 s or more: the Wi-Fi
                // core names it, since a hung core 0 sends no stats.
                if (netfd.waiting.load(.acquire) != .none) {
                    var wb: [96]u8 = undefined;
                    const waited = @divTrunc(now_us - netfd.wait_since.load(.monotonic), 1_000_000);
                    {
                        const w = std.fmt.bufPrint(&wb, "netwait {s} fd {x} {d}s polls {d} t {d}ms socks {s}", .{ @tagName(netfd.waiting.load(.acquire)), netfd.wait_fd.load(.monotonic), waited, netfd.polls.load(.monotonic), netfd.poll_timeout.load(.monotonic), tcp.statesText(&socks_buf) }) catch "netwait";
                        if (!to_host) {
                            _ = udpBroadcast(stats_port, stats_port, ip, w);
                        } else if (hop_mac) |m| _ = udpTo(m, host, stats_port, stats_port, ip, w);
                    }
                }
            }
        },
    }
}

/// The state for the status text: the mask, the router, the next hop,
/// and the counts.
var socks_buf: [tcp.sockets]u8 = undefined;
const netfd = @import("netfd.zig");

pub fn describe(buf: []u8) []const u8 {
    const h = hop();
    const head = std.fmt.bufPrint(buf, "{d}.{d}.{d}.{d}/{d}.{d}.{d}.{d} gw {d}.{d}.{d}.{d} hop {d}.{d}.{d}.{d} {s} tx {d} rx {d} ab {d} cw {d} rssi {d} {d}M pm {d} k {d} rx {d}us tx {d}us loops {d} mail {d}/{x}", .{
        ip[0],                                      ip[1],                                                                   ip[2],                                                                   ip[3],
        mask[0],                                    mask[1],                                                                 mask[2],                                                                 mask[3],
        router[0],                                  router[1],                                                               router[2],                                                               router[3],
        h[0],                                       h[1],                                                                    h[2],                                                                    h[3],
        if (hop_mac != null) "known" else "no MAC", sent,                                                                    received,                                                                @import("wifi.zig").rx_aborts,
        @import("wifi.zig").credit_waits,           @import("wifi.zig").rssi,                                                @divTrunc(@import("wifi.zig").rate, 2),                                  @import("wifi.zig").pm,
        k_got,                                      @divTrunc(@import("wifi.zig").rx_us, @max(1, @import("wifi.zig").rx_n)), @divTrunc(@import("wifi.zig").tx_us, @max(1, @import("wifi.zig").tx_n)), @import("wifi.zig").loops,
        @import("wifi.zig").mails,                  @import("wifi.zig").last_mail,
    }) catch return "net";
    const w = netfd.waiting.load(.acquire);
    const waited = if (w == .none) 0 else @divTrunc(@import("../a64/timer.zig").monoNow(null) - netfd.wait_since.load(.monotonic), 1_000_000);
    const tail = std.fmt.bufPrint(buf[head.len..], " wait {s} {x} {d}s socks {s}", .{ @tagName(w), netfd.wait_fd.load(.monotonic), waited, tcp.statesText(&socks_buf) }) catch return head;
    return buf[0 .. head.len + tail.len];
}

// ---- A script from the host ----

var script_buf: [1024 * 1024]u8 = undefined;
var script_got: u32 = 0;
var script_total: u32 = 0;
/// The length of a whole script that waits for `takeScript`, or 0.
var script_ready = std.atomic.Value(u32).init(0);

fn scriptChunk(src_mac: [6]u8, src_ip: [4]u8, src_port: u16, d: []const u8) void {
    if (d.len < 12 or !std.mem.eql(u8, d[0..4], "ZTKS")) return;
    const total = std.mem.readInt(u32, d[4..8], .little);
    const off = std.mem.readInt(u32, d[8..12], .little);
    const data = d[12..];
    // A new script starts at offset 0, when no script waits.
    if (off == 0 and script_ready.load(.acquire) == 0 and total <= script_buf.len) {
        script_total = total;
        script_got = 0;
    }
    if (total == script_total and off == script_got and off + data.len <= total) {
        @memcpy(script_buf[off..][0..data.len], data);
        script_got += @intCast(data.len);
        if (script_got == script_total and script_total > 0) script_ready.store(script_total, .release);
    }
    var ack: [8]u8 = undefined;
    @memcpy(ack[0..4], "ZTKA");
    std.mem.writeInt(u32, ack[4..8], script_got, .little);
    _ = udpTo(src_mac, src_ip, script_port, src_port, ip, &ack);
}

// ---- A question of the host ----
//
// The host sends a script that core 0 evaluates in the running interp,
// between two steps of the event loop, and reads the result. The app of
// the board runs on.
//
// "ZTKE" ID TOTAL OFFSET DATA: a part of the script, in order. The answer
// is "ZTKe" ID GOT STATE. A new ID starts a new question, when no other
// one runs.
// "ZTKQ" ID OFFSET: a part of the result. The answer is "ZTKq" ID STATE
// TOTAL OFFSET DATA, with at most 400 bytes of data.
// Each number has 4 bytes, little-endian. STATE is 0 while the script
// comes, 1 while it waits or runs, 2 for a good result, 3 for an error,
// and 4 when another question runs.
//
// The ID 0xffffffff asks for the last 24 samples of core 0 and the count
// of its samples, 0xfffffffe for those of core 1, and 0xfffffffd of core
// 2. The core of the Wi-Fi answers alone, also when the core hangs.

var ev_buf: [256 * 1024]u8 = undefined;
var ev_reply: [1024 * 1024]u8 = undefined;
var ev_id: u32 = 0;
var ev_total: u32 = 0;
var ev_got: u32 = 0;
var ev_len: u32 = 0;
var ev_state = std.atomic.Value(u32).init(0);
const ev_part = 400;

fn le(b: []const u8, at: usize) u32 {
    return std.mem.readInt(u32, b[at..][0..4], .little);
}

fn evalChunk(src_mac: [6]u8, src_ip: [4]u8, src_port: u16, d: []const u8) void {
    if (d.len < 16) return;
    const id = le(d, 4);
    const total = le(d, 8);
    const off = le(d, 12);
    const data = d[16..];
    var state = ev_state.load(.acquire);
    if (id != ev_id and state != 1 and off == 0 and total > 0 and total <= ev_buf.len) {
        ev_id = id;
        ev_total = total;
        ev_got = 0;
        state = 0;
        ev_state.store(0, .release);
    }
    if (id == ev_id and state == 0 and total == ev_total and off == ev_got and data.len <= ev_total - ev_got) {
        @memcpy(ev_buf[off..][0..data.len], data);
        ev_got += @intCast(data.len);
        if (ev_got == ev_total) {
            state = 1;
            ev_state.store(1, .release);
        }
    }
    var ack: [16]u8 = undefined;
    @memcpy(ack[0..4], "ZTKe");
    std.mem.writeInt(u32, ack[4..8], id, .little);
    std.mem.writeInt(u32, ack[8..12], if (id == ev_id) ev_got else 0, .little);
    std.mem.writeInt(u32, ack[12..16], if (id == ev_id) state else 4, .little);
    _ = udpTo(src_mac, src_ip, script_port, src_port, ip, &ack);
}

fn evalQuery(src_mac: [6]u8, src_ip: [4]u8, src_port: u16, d: []const u8) void {
    if (d.len < 12) return;
    const id = le(d, 4);
    const off = le(d, 8);
    var out: [20 + ev_part]u8 = undefined;
    var n: usize = 0;
    var total: u32 = 0;
    var state: u32 = 4;
    const probe = @import("probe.zig");
    if (0xffff_ffff - id < probe.cores) {
        const core = 0xffff_ffff - id;
        const last = probe.samples(core);
        std.mem.writeInt(u64, out[20..28], last, .little);
        n = 8;
        var i = last -| 24;
        while (i < last) : (i += 1) {
            const s = probe.sample(core, i);
            std.mem.writeInt(u64, out[20 + n ..][0..8], s.pc, .little);
            std.mem.writeInt(u64, out[28 + n ..][0..8], s.lr, .little);
            n += 16;
        }
        state = 2;
        total = @intCast(n);
    } else if (id == ev_id) {
        state = ev_state.load(.acquire);
        if (state == 2 or state == 3) {
            total = ev_len;
            if (off < total) {
                n = @min(ev_part, total - off);
                @memcpy(out[20..][0..n], ev_reply[off..][0..n]);
            }
        }
    }
    @memcpy(out[0..4], "ZTKq");
    std.mem.writeInt(u32, out[4..8], id, .little);
    std.mem.writeInt(u32, out[8..12], state, .little);
    std.mem.writeInt(u32, out[12..16], total, .little);
    std.mem.writeInt(u32, out[16..20], off, .little);
    _ = udpTo(src_mac, src_ip, script_port, src_port, ip, out[0 .. 20 + n]);
}

/// The question of the host, or null. Core 0 evaluates it, then calls
/// `doneEval`.
pub fn takeEval() ?[]const u8 {
    if (ev_state.load(.acquire) != 1) return null;
    return ev_buf[0..ev_total];
}

/// The result for the host: OUTPUT, then RESULT. What does not fit is cut.
pub fn doneEval(good: bool, output: []const u8, result: []const u8) void {
    const a = @min(output.len, ev_reply.len);
    @memcpy(ev_reply[0..a], output[0..a]);
    const b = @min(result.len, ev_reply.len - a);
    @memcpy(ev_reply[a..][0..b], result[0..b]);
    ev_len = @intCast(a + b);
    ev_state.store(if (good) 2 else 3, .release);
}

// ---- A kernel from the host ----
//
// Chunks with the magic "ZTKK", the total length, the CRC-32 of the whole
// image, and the offset, then 1408 bytes (fewer in the last chunk). The
// chunks come in any order, and the host sends many before an answer.
// Each chunk gets the answer "ZTKB" with its offset, the count of chunks
// that the board has, and the state: 0 while the chunks come, 1 for a
// whole image with the right CRC, 2 for a wrong CRC, 3 for an image
// that is not a kernel of ztk (no script slot), 4 for a gzip stream that
// does not inflate. The magic "ZTKZ" sends a gzip image, which the board
// inflates after the CRC check. A whole image goes
// to core 0 through `takeKernel`, which starts it (`chain.boot`).

/// The RAM for a new image: the top of the RAM, which the heap does not
/// use. `pi.init` sets it.
pub var kernel_buf: []u8 = &.{};
/// The RAM for a gzip image ("ZTKZ"), below `kernel_buf`.
pub var zip_buf: []u8 = &.{};
var k_zip = false;
const kchunk = 1408;
var kbits: [64 * 1024 * 1024 / kchunk / 8]u8 = undefined;
var k_total: u32 = 0;
var k_crc: u32 = 0;
var k_got: u32 = 0;
var k_state: u32 = 0;
var kernel_ready = std.atomic.Value(u32).init(0);

fn kernelChunk(src_mac: [6]u8, src_ip: [4]u8, src_port: u16, d: []const u8) void {
    if (d.len < 16) return;
    const zip = std.mem.eql(u8, d[0..4], "ZTKZ");
    if (!zip and !std.mem.eql(u8, d[0..4], "ZTKK")) return;
    const total = std.mem.readInt(u32, d[4..8], .little);
    const crc = std.mem.readInt(u32, d[8..12], .little);
    const off = std.mem.readInt(u32, d[12..16], .little);
    const data = d[16..];
    if (kernel_ready.load(.acquire) == 0) {
        // The length comes from the network: the check is before the sum.
        const room = if (zip) zip_buf.len else kernel_buf.len;
        if (total == 0 or total > room) return;
        const n = (total + kchunk - 1) / kchunk;
        if (total != k_total or crc != k_crc or zip != k_zip) {
            if (n > kbits.len * 8) return;
            k_total = total;
            k_crc = crc;
            k_zip = zip;
            k_got = 0;
            k_state = 0;
            @memset(kbits[0 .. (n + 7) / 8], 0);
        }
        const dst = if (zip) zip_buf else kernel_buf;
        if (off % kchunk == 0 and off < total) {
            const i = off / kchunk;
            const bit = @as(u8, 1) << @intCast(i & 7);
            if (data.len == @min(kchunk, total - off) and kbits[i >> 3] & bit == 0) {
                @memcpy(dst[off..][0..data.len], data);
                kbits[i >> 3] |= bit;
                k_got += 1;
                if (k_got == n) finishKernel(dst[0..total], crc, zip);
            }
        }
    }
    var ack: [16]u8 = undefined;
    @memcpy(ack[0..4], "ZTKB");
    std.mem.writeInt(u32, ack[4..8], off, .little);
    std.mem.writeInt(u32, ack[8..12], k_got, .little);
    std.mem.writeInt(u32, ack[12..16], k_state, .little);
    _ = udpTo(src_mac, src_ip, script_port, src_port, ip, &ack);
}

/// The share of a kernel that came so far, while one comes, else null.
pub fn kernelProgress() ?f32 {
    if (kernel_ready.load(.acquire) != 0 or k_total == 0) return null;
    const n = (k_total + kchunk - 1) / kchunk;
    return @as(f32, @floatFromInt(k_got)) / @as(f32, @floatFromInt(n));
}

/// Checks a whole image: its CRC, then for a gzip image the inflate into
/// `kernel_buf`, then the script slot of ztk. A good image goes to core 0.
fn finishKernel(got: []const u8, crc: u32, zip: bool) void {
    var len: usize = got.len;
    if (std.hash.Crc32.hash(got) != crc) {
        k_state = 2;
    } else if (zip) {
        len = inflate(got) orelse 0;
        k_state = if (len == 0) 4 else 0;
    }
    if (k_state == 0) {
        const img = kernel_buf[0..len];
        if (len < 1024 * 1024 or std.mem.indexOf(u8, img, "ZTK-SCRIPT-SLOT!") == null) {
            k_state = 3;
        } else {
            k_state = 1;
            kernel_ready.store(@intCast(len), .release);
        }
    }
    if (k_state != 1) {
        k_total = 0;
        k_crc = 0;
    }
}

var inflate_window: [std.compress.flate.max_window_len]u8 = undefined;

/// Inflates the gzip image GZ into `kernel_buf`. Gives the length, or
/// null for a bad stream or an image too large.
fn inflate(gz: []const u8) ?usize {
    var in: std.Io.Reader = .fixed(gz);
    var d: std.compress.flate.Decompress = .init(&in, .gzip, &inflate_window);
    var out: std.Io.Writer = .fixed(kernel_buf);
    const n = d.reader.streamRemaining(&out) catch return null;
    return n;
}

/// A whole kernel image from the host, or null.
pub fn takeKernel() ?[]const u8 {
    const n = kernel_ready.load(.acquire);
    if (n == 0) return null;
    return kernel_buf[0..n];
}

/// A whole script from the host, once, or null. The caller runs it, then
/// calls `doneScript` so that the next one can come.
pub fn takeScript() ?[]const u8 {
    const n = script_ready.load(.acquire);
    if (n == 0) return null;
    return script_buf[0..n];
}

pub fn doneScript() void {
    script_ready.store(0, .release);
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

/// A UDP datagram to the push port, as a frame of the driver, for the tests.
fn testFrame(buf: []u8, d: []const u8) []const u8 {
    @memset(buf[0..42], 0);
    put16(buf[12..14], 0x0800);
    buf[14] = 0x45;
    put16(buf[16..18], @intCast(28 + d.len));
    buf[23] = 17;
    put16(buf[34..36], 5141);
    put16(buf[36..38], script_port);
    @memcpy(buf[42..][0..d.len], d);
    return buf[0 .. 42 + d.len];
}

var test_rx: [1500]u8 = undefined;
var test_sends: u32 = 0;

/// A send that waits: a new frame lands in the buffer of the last one.
fn testSend(f: []const u8) bool {
    _ = f;
    test_sends += 1;
    var d: [16]u8 = @splat(0);
    @memcpy(d[0..4], "ZTKK");
    std.mem.writeInt(u32, d[4..8], 4096, .little);
    _ = testFrame(&test_rx, &d);
    return true;
}

test "a kernel length near 4 GB gives no overflow and no answer" {
    var room: [4096]u8 = undefined;
    kernel_buf = &room;
    send = testSend;
    dhcp = .bound;
    defer {
        kernel_buf = &.{};
        send = null;
        dhcp = .idle;
    }
    var d: [16]u8 = @splat(0);
    @memcpy(d[0..4], "ZTKK");
    std.mem.writeInt(u32, d[4..8], 0xffff_ffff, .little);
    test_sends = 0;
    rx(testFrame(&test_rx, &d));
    try std.testing.expectEqual(0, test_sends);
    try std.testing.expectEqual(0, k_total);
}

test "the frame that comes during the answer to a script chunk is not read as a kernel chunk" {
    var room: [4096]u8 = undefined;
    kernel_buf = &room;
    send = testSend;
    dhcp = .bound;
    defer {
        kernel_buf = &.{};
        send = null;
        dhcp = .idle;
    }
    // As long as the header of a kernel chunk, which reads no shorter one.
    var d: [16]u8 = @splat(0);
    @memcpy(d[0..4], "ZTKS");
    std.mem.writeInt(u32, d[4..8], 5, .little);
    test_sends = 0;
    rx(testFrame(&test_rx, &d));
    try std.testing.expectEqual(1, test_sends);
    try std.testing.expectEqual(0, k_total);
}

var test_out: [600]u8 = undefined;
var test_out_len: usize = 0;

fn testKeep(f: []const u8) bool {
    @memcpy(test_out[0..f.len], f);
    test_out_len = f.len;
    return true;
}

test "a question comes in parts, runs once, and its result goes back in parts" {
    send = testKeep;
    dhcp = .bound;
    defer {
        send = null;
        dhcp = .idle;
    }
    var buf: [600]u8 = undefined;
    const src = "set a 1; set b 2";
    for ([_]usize{ 0, 10, 0 }) |off| {
        var d: [26]u8 = undefined;
        @memcpy(d[0..4], "ZTKE");
        std.mem.writeInt(u32, d[4..8], 7, .little);
        std.mem.writeInt(u32, d[8..12], src.len, .little);
        std.mem.writeInt(u32, d[12..16], @intCast(off), .little);
        const n: usize = @min(10, src.len - off);
        @memcpy(d[16..][0..n], src[off..][0..n]);
        rx(testFrame(&buf, d[0 .. 16 + n]));
    }
    try std.testing.expectEqualStrings(src, takeEval().?);
    // The state 1, and no result yet.
    try std.testing.expectEqual(@as(u32, 1), le(test_out[42..], 12));
    var long: [900]u8 = @splat('x');
    long[899] = 'y';
    doneEval(true, "out\n", &long);
    try std.testing.expect(takeEval() == null);
    var q: [12]u8 = undefined;
    @memcpy(q[0..4], "ZTKQ");
    std.mem.writeInt(u32, q[4..8], 7, .little);
    std.mem.writeInt(u32, q[8..12], 800, .little);
    rx(testFrame(&buf, &q));
    const a = test_out[42..test_out_len];
    try std.testing.expectEqualStrings("ZTKq", a[0..4]);
    try std.testing.expectEqual(@as(u32, 2), le(a, 8));
    try std.testing.expectEqual(@as(u32, 904), le(a, 12));
    try std.testing.expectEqual(@as(usize, 104), a.len - 20);
    try std.testing.expectEqual(@as(u8, 'y'), a[a.len - 1]);
    // An offset past the end, and a question of another host.
    std.mem.writeInt(u32, q[8..12], 0xffff_fff0, .little);
    rx(testFrame(&buf, &q));
    try std.testing.expectEqual(@as(usize, 42 + 20), test_out_len);
    host = .{ 10, 0, 0, 1 };
    defer host = .{ 0, 0, 0, 0 };
    test_out_len = 0;
    rx(testFrame(&buf, &q));
    try std.testing.expectEqual(@as(usize, 0), test_out_len);
}
