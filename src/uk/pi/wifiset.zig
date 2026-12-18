//! The Wi-Fi settings of TclOS on the boot card: the file `WIFI.TXT`.
//!
//! The name and the password of the network stay on the card, never in
//! the image of the kernel. The file has one line, padded with spaces to
//! its size:
//!
//!     wifi 1 SSIDHEX PASSHEX
//!
//! Each field is the bytes in lowercase hex, so a name or a password with
//! spaces or other bytes needs no quoting. A file that does not start
//! with `wifi 1 ` holds no network. Only the parent interpreter of TclOS
//! reads the file: a program never sees the password.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub const file_name = "WIFI.TXT";
/// The size of the file. An SSID has at most 32 bytes (IEEE 802.11
/// 9.4.2.2), and a WPA2 passphrase at most 63 characters (IEEE 802.11
/// annex J.4.1), so the hex of both fits with room.
pub const file_size = 256;

pub const max_ssid = 32;
pub const max_pass = 63;

pub const Net = struct {
    ssid_buf: [max_ssid]u8 = undefined,
    ssid_len: u8 = 0,
    pass_buf: [max_pass]u8 = undefined,
    pass_len: u8 = 0,

    pub fn ssid(n: *const Net) []const u8 {
        return n.ssid_buf[0..n.ssid_len];
    }
    pub fn pass(n: *const Net) []const u8 {
        return n.pass_buf[0..n.pass_len];
    }

    /// The network of SSID and PASS, or null when one is too long or the
    /// SSID is empty. An empty password is an open network.
    pub fn init(s: []const u8, p: []const u8) ?Net {
        if (s.len == 0 or s.len > max_ssid or p.len > max_pass) return null;
        var n: Net = .{};
        @memcpy(n.ssid_buf[0..s.len], s);
        n.ssid_len = @intCast(s.len);
        @memcpy(n.pass_buf[0..p.len], p);
        n.pass_len = @intCast(p.len);
        return n;
    }
};

const head = "wifi 1 ";

/// The network of the text of the file, or null.
pub fn parse(text: []const u8) ?Net {
    if (!std.mem.startsWith(u8, text, head)) return null;
    var it = std.mem.tokenizeAny(u8, text[head.len..], " \r\n");
    const sh = it.next() orelse return null;
    const ph = it.next() orelse "";
    var s: [max_ssid]u8 = undefined;
    var p: [max_pass]u8 = undefined;
    if (sh.len % 2 != 0 or sh.len / 2 > max_ssid) return null;
    if (ph.len % 2 != 0 or ph.len / 2 > max_pass) return null;
    const sb = std.fmt.hexToBytes(&s, sh) catch return null;
    const pb = std.fmt.hexToBytes(&p, ph) catch return null;
    return Net.init(sb, pb);
}

/// The text of the file for N, padded with spaces to `file_size`. Null
/// for no network: the file then holds only spaces.
pub fn format(n: ?Net, out: *[file_size]u8) void {
    @memset(out, ' ');
    const net = n orelse return;
    var w: usize = 0;
    @memcpy(out[0..head.len], head);
    w = head.len;
    const hex = "0123456789abcdef";
    for (net.ssid()) |b| {
        out[w] = hex[b >> 4];
        out[w + 1] = hex[b & 15];
        w += 2;
    }
    w += 1;
    for (net.pass()) |b| {
        out[w] = hex[b >> 4];
        out[w + 1] = hex[b & 15];
        w += 2;
    }
    out[file_size - 1] = '\n';
}

test "wifiset: a network goes to the text and back" {
    var buf: [file_size]u8 = undefined;
    const n = Net.init("home net", "pass word with spaces").?;
    format(n, &buf);
    try std.testing.expect(std.mem.startsWith(u8, &buf, "wifi 1 686f6d65206e6574 "));
    const back = parse(&buf).?;
    try std.testing.expectEqualStrings("home net", back.ssid());
    try std.testing.expectEqualStrings("pass word with spaces", back.pass());
}

test "wifiset: an open network has no password" {
    var buf: [file_size]u8 = undefined;
    format(Net.init("cafe", "").?, &buf);
    const back = parse(&buf).?;
    try std.testing.expectEqualStrings("cafe", back.ssid());
    try std.testing.expectEqual(@as(usize, 0), back.pass().len);
}

test "wifiset: no network, and bad text" {
    var buf: [file_size]u8 = undefined;
    format(null, &buf);
    try std.testing.expect(parse(&buf) == null);
    try std.testing.expect(parse("wifi 1 6") == null);
    try std.testing.expect(parse("wifi 1 zz") == null);
    try std.testing.expect(parse("wifi 2 6162") == null);
    try std.testing.expect(Net.init("", "x") == null);
    const a33: [33]u8 = @splat('a');
    const b64: [64]u8 = @splat('b');
    try std.testing.expect(Net.init(&a33, "") == null);
    try std.testing.expect(Net.init("a", &b64) == null);
}

test "wifiset: the longest name and password fit" {
    var buf: [file_size]u8 = undefined;
    const s: [max_ssid]u8 = @splat('s');
    const p: [max_pass]u8 = @splat('p');
    format(Net.init(&s, &p).?, &buf);
    const back = parse(&buf).?;
    try std.testing.expectEqual(@as(usize, max_ssid), back.ssid().len);
    try std.testing.expectEqual(@as(usize, max_pass), back.pass().len);
}
