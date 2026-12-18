//! The network scan of the Wi-Fi chip: the request of the iovar `escan`
//! and the parse of its result events. The facts and their sources are in
//! `docs/dev/research/wifi-escan.md`: the layout of `wl_escan_params_t`
//! (section 1), of `wl_escan_result_t` and `wl_bss_info_t` (section 2),
//! and the rules of the security (section 3).
//!
//! Any core asks for a scan with `start`. The Wi-Fi core sends the iovar,
//! parses each partial event into a table of 24 entries (the same SSID
//! keeps the strongest RSSI), and at the end of the scan it publishes the
//! sorted table in one of two cells and flips the index, as the status
//! text of `wifi.zig` does. Every length from the chip is checked.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub const Security = enum { open, wep, wpa2, wpa3 };

pub const Bss = struct {
    ssid_buf: [32]u8 = @splat(0),
    ssid_len: u8 = 0,
    rssi: i16 = 0,
    channel: u8 = 0,
    security: Security = .open,
};

pub const max_results = 24;

/// The event of the result, and its status values (notes, section 2).
pub const ev_escan_result = 69;
const st_success = 0;
const st_abort = 4;
const st_partial = 8;
const st_newscan = 9;
const st_newassoc = 10;

const bss_info_version = 109;
const bss_info_min = 128;

/// The 48 bytes of the event header come before the event data.
pub const event_header = 48;

/// The size of the request: 8 + 64 bytes and no channel list, as WHD
/// sends it (notes, section 1).
pub const request_len = 72;

/// Writes the request of a full active scan into OUT (notes, section 1).
pub fn buildRequest(out: *[request_len]u8) void {
    @memset(out, 0);
    std.mem.writeInt(u32, out[0..4], 1, .little); // version
    std.mem.writeInt(u16, out[4..6], 1, .little); // action START
    // sync_id 0, SSID_len 0: all networks.
    @memset(out[44..50], 0xff); // any BSSID
    out[50] = 2; // bss_type any
    out[51] = 0; // active
    inline for (.{ 52, 56, 60, 64 }) |o| std.mem.writeInt(i32, out[o..][0..4], -1, .little);
    // channel_num 0: all channels.
}

fn rd16(b: []const u8, o: usize) u16 {
    return std.mem.readInt(u16, b[o..][0..2], .little);
}

fn rd32(b: []const u8, o: usize) u32 {
    return std.mem.readInt(u32, b[o..][0..4], .little);
}

/// Reads one `wl_bss_info_t` record with its IEs. Null for a bad or a
/// hidden record.
pub fn parseBss(rec: []const u8) ?Bss {
    if (rec.len < bss_info_min) return null;
    if (rd32(rec, 0) != bss_info_version) return null;
    const length = rd32(rec, 4);
    if (length < bss_info_min or length > rec.len) return null;
    const r = rec[0..length];
    const ssid_len = r[18];
    if (ssid_len == 0 or ssid_len > 32) return null;
    const ie_off: usize = rd16(r, 116);
    const ie_len: usize = rd32(r, 120);
    if (ie_off < bss_info_min or ie_off > r.len or ie_len > r.len - ie_off) return null;
    var b: Bss = .{ .ssid_len = ssid_len, .rssi = std.mem.readInt(i16, r[78..80], .little) };
    @memcpy(b.ssid_buf[0..ssid_len], r[19..][0..ssid_len]);
    // An all-zero SSID is hidden too.
    if (std.mem.allEqual(u8, b.ssid_buf[0..ssid_len], 0)) return null;
    // The control channel for an HT BSS, else the low byte of the chanspec.
    b.channel = if (r[81] != 0) r[88] else @truncate(rd16(r, 72));
    b.security = security(r[ie_off..][0..ie_len], rd16(r, 16) & 0x0010 != 0);
    return b;
}

/// The security of a BSS from its IEs and the Privacy bit (notes,
/// section 3). A WPA1 IE counts as `wpa2`.
pub fn security(ies: []const u8, privacy: bool) Security {
    var i: usize = 0;
    var wpa1 = false;
    while (i + 2 <= ies.len) {
        const id = ies[i];
        const n: usize = ies[i + 1];
        if (i + 2 + n > ies.len) break;
        const d = ies[i + 2 ..][0..n];
        if (id == 48) return rsn(d);
        if (id == 221 and n >= 4 and std.mem.eql(u8, d[0..4], &.{ 0x00, 0x50, 0xf2, 0x01 })) wpa1 = true;
        i += 2 + n;
    }
    if (wpa1) return .wpa2;
    return if (privacy) .wep else .open;
}

/// An RSN IE: version, group suite, pairwise count and suites, then the
/// AKM count and suites. An AKM of type 8 or 9 is WPA3 (SAE).
fn rsn(d: []const u8) Security {
    if (d.len < 8) return .wpa2;
    const pc: usize = rd16(d, 6);
    var o: usize = 8 + pc * 4;
    if (o + 2 > d.len) return .wpa2;
    const ac: usize = rd16(d, o);
    o += 2;
    var sae = false;
    var psk = false;
    var k: usize = 0;
    while (k < ac and o + 4 <= d.len) : ({
        k += 1;
        o += 4;
    }) {
        if (!std.mem.eql(u8, d[o..][0..3], &.{ 0x00, 0x0f, 0xac })) continue;
        switch (d[o + 3]) {
            8, 9 => sae = true,
            else => psk = true,
        }
    }
    // WPA2/WPA3 transition mode shows as WPA2: a device of WPA2 joins.
    return if (sae and !psk) .wpa3 else .wpa2;
}

// The state of the Wi-Fi core: the table of the running scan.
var work: [max_results]Bss = undefined;
var work_n: usize = 0;

// The published table, in two cells with an index.
var cells: [2][max_results]Bss = undefined;
var counts: [2]usize = .{ 0, 0 };
var cur: u32 = 0;

var running = std.atomic.Value(bool).init(false);
var requested = std.atomic.Value(bool).init(false);

/// Asks for a scan, from any core. False when a scan runs.
pub fn start() bool {
    if (running.swap(true, .acq_rel)) return false;
    requested.store(true, .release);
    return true;
}

pub fn isRunning() bool {
    return running.load(.acquire);
}

/// For the Wi-Fi core: true once for each request of `start`.
pub fn takeRequest() bool {
    if (!requested.load(.acquire)) return false;
    requested.store(false, .release);
    work_n = 0;
    return true;
}

/// For the Wi-Fi core: the send of the request failed.
pub fn failed() void {
    running.store(false, .release);
}

/// The published results, strongest first, from any core. Gives the
/// count that it wrote.
pub fn results(out: []Bss) usize {
    const c = @atomicLoad(u32, &cur, .acquire);
    const n = @min(counts[c], out.len);
    @memcpy(out[0..n], cells[c][0..n]);
    return n;
}

fn add(b: Bss) void {
    for (work[0..work_n]) |*w| {
        if (w.ssid_len == b.ssid_len and std.mem.eql(u8, w.ssid_buf[0..w.ssid_len], b.ssid_buf[0..b.ssid_len])) {
            if (b.rssi > w.rssi) w.* = b;
            return;
        }
    }
    if (work_n < max_results) {
        work[work_n] = b;
        work_n += 1;
        return;
    }
    // The table is full: a stronger BSS takes the place of the weakest.
    var weak: usize = 0;
    for (work[0..work_n], 0..) |w, i| {
        if (w.rssi < work[weak].rssi) weak = i;
    }
    if (b.rssi > work[weak].rssi) work[weak] = b;
}

fn stronger(_: void, a: Bss, b: Bss) bool {
    return a.rssi > b.rssi;
}

fn publish() void {
    std.mem.sort(Bss, work[0..work_n], {}, stronger);
    const n = 1 - @atomicLoad(u32, &cur, .acquire);
    cells[n] = undefined;
    @memcpy(cells[n][0..work_n], work[0..work_n]);
    counts[n] = work_n;
    @atomicStore(u32, &cur, n, .release);
}

/// For the Wi-Fi core: an event message M, from the status field on
/// (STATUS) with the event data DATA after the 48 byte header. A partial
/// result adds a BSS. The end of the scan publishes the table.
pub fn onEvent(status: u32, data: []const u8) void {
    if (!running.load(.acquire)) return;
    switch (status) {
        st_partial => {
            // buflen u32, version u32, sync_id u16, bss_count u16.
            if (data.len < 12 or rd16(data, 10) != 1) return;
            if (parseBss(data[12..])) |b| add(b);
        },
        st_success, st_abort, st_newscan, st_newassoc => {
            publish();
            running.store(false, .release);
        },
        else => {},
    }
}

// Test records, built by hand after the layout of the notes.
fn testRec(buf: []u8, ssid: []const u8, rssi: i16, chan: u16, cap: u16, ies: []const u8) []u8 {
    @memset(buf, 0);
    std.mem.writeInt(u32, buf[0..4], bss_info_version, .little);
    std.mem.writeInt(u32, buf[4..8], @intCast(128 + ies.len), .little);
    std.mem.writeInt(u16, buf[16..18], cap, .little);
    buf[18] = @intCast(ssid.len);
    @memcpy(buf[19..][0..ssid.len], ssid);
    std.mem.writeInt(u16, buf[72..74], chan, .little);
    std.mem.writeInt(i16, buf[78..80], rssi, .little);
    std.mem.writeInt(u16, buf[116..118], 128, .little);
    std.mem.writeInt(u32, buf[120..124], @intCast(ies.len), .little);
    @memcpy(buf[128..][0..ies.len], ies);
    return buf[0 .. 128 + ies.len];
}

test "request layout" {
    var r: [request_len]u8 = undefined;
    buildRequest(&r);
    try std.testing.expectEqual(@as(u32, 1), rd32(&r, 0));
    try std.testing.expectEqual(@as(u16, 1), rd16(&r, 4));
    try std.testing.expectEqual(@as(u8, 0xff), r[49]);
    try std.testing.expectEqual(@as(u8, 2), r[50]);
    try std.testing.expectEqual(@as(i32, -1), std.mem.readInt(i32, r[64..68], .little));
    try std.testing.expectEqual(@as(u32, 0), rd32(&r, 68));
}

test "open and wpa2 and hidden" {
    var buf: [200]u8 = undefined;
    const open = parseBss(testRec(&buf, "cafe", -60, 0x1006, 0, &.{})).?;
    try std.testing.expectEqualStrings("cafe", open.ssid_buf[0..open.ssid_len]);
    try std.testing.expectEqual(@as(i16, -60), open.rssi);
    try std.testing.expectEqual(@as(u8, 6), open.channel);
    try std.testing.expectEqual(Security.open, open.security);
    const rsn_psk = [_]u8{ 48, 20, 1, 0, 0, 0x0f, 0xac, 4, 1, 0, 0x00, 0x0f, 0xac, 4, 1, 0, 0x00, 0x0f, 0xac, 2, 0, 0 };
    const w2 = parseBss(testRec(&buf, "home", -50, 11, 0x0010, &rsn_psk)).?;
    try std.testing.expectEqual(Security.wpa2, w2.security);
    var sae = rsn_psk;
    sae[19] = 8;
    const w3 = parseBss(testRec(&buf, "new", -50, 1, 0x0010, &sae)).?;
    try std.testing.expectEqual(Security.wpa3, w3.security);
    const wep = parseBss(testRec(&buf, "old", -50, 1, 0x0010, &.{})).?;
    try std.testing.expectEqual(Security.wep, wep.security);
    try std.testing.expect(parseBss(testRec(&buf, "", -40, 1, 0, &.{})) == null);
}

test "bad frames are dropped" {
    var buf: [200]u8 = undefined;
    const ok = testRec(&buf, "x", -1, 1, 0, &.{ 0, 1, 0 });
    try std.testing.expect(parseBss(ok[0..100]) == null);
    try std.testing.expect(parseBss(ok[0 .. ok.len - 1]) == null);
    std.mem.writeInt(u32, buf[120..124], 0xffff_fff0, .little);
    try std.testing.expect(parseBss(ok) == null);
    std.mem.writeInt(u32, buf[120..124], 3, .little);
    buf[18] = 33;
    try std.testing.expect(parseBss(ok) == null);
    buf[18] = 1;
    std.mem.writeInt(u16, buf[116..118], 64, .little);
    try std.testing.expect(parseBss(ok) == null);
    // An IE that runs past the end is not read.
    try std.testing.expectEqual(Security.open, security(&.{ 48, 200, 1 }, false));
}

test "scan merges, sorts, publishes" {
    var buf: [212]u8 = undefined;
    var ev: [212 + 12]u8 = undefined;
    try std.testing.expect(start());
    try std.testing.expect(!start());
    try std.testing.expect(takeRequest());
    const rows = [_]struct { []const u8, i16 }{ .{ "a", -70 }, .{ "b", -40 }, .{ "a", -55 } };
    for (rows) |row| {
        const rec = testRec(&buf, row[0], row[1], 1, 0, &.{});
        @memset(&ev, 0);
        std.mem.writeInt(u16, ev[10..12], 1, .little);
        @memcpy(ev[12..][0..rec.len], rec);
        onEvent(st_partial, ev[0 .. 12 + rec.len]);
    }
    try std.testing.expect(isRunning());
    onEvent(st_success, &.{});
    try std.testing.expect(!isRunning());
    var out: [4]Bss = undefined;
    try std.testing.expectEqual(@as(usize, 2), results(&out));
    try std.testing.expectEqual(@as(u8, 'b'), out[0].ssid_buf[0]);
    try std.testing.expectEqual(@as(i16, -55), out[1].rssi);
}
