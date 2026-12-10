//! A download of one URL into memory, for `ztk FILE.wasm` of a URL
//! (`wasmapp.zig`) and for the runtimes of `ztk bundle`
//! (`bundle/runtimes.zig`).
//!
//! The client of the standard library follows a redirect to any scheme,
//! so `get` follows each one itself: it resolves the Location against the
//! URL of now, in one of two buffers in turn (the URL of now points into
//! the other one), and stops at a URL of another scheme. A body larger
//! than the limit is an error before it is all in memory.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub const Error = error{ NotHttps, Network, Status, TooLarge, OutOfMemory };

/// The most redirects that `get` follows.
const max_redirects = 3;

/// The body of `url` in memory of `gpa`, at most `max` bytes. `scheme` is
/// `https`, or `http` for a test with a local server; each redirect must
/// keep it.
pub fn get(io: std.Io, gpa: std.mem.Allocator, url: []const u8, scheme: []const u8, max: u64) Error![]u8 {
    var uri = std.Uri.parse(url) catch return error.NotHttps;
    if (!std.ascii.eqlIgnoreCase(uri.scheme, scheme)) return error.NotHttps;
    var client: std.http.Client = .{ .allocator = gpa, .io = io };
    defer client.deinit();
    var places: [2][8192]u8 = undefined;
    var head_buf: [8192]u8 = undefined;
    var req: std.http.Client.Request = undefined;
    var response: std.http.Client.Response = undefined;
    var hop: usize = 0;
    while (true) : (hop += 1) {
        req = client.request(.GET, uri, .{ .redirect_behavior = .unhandled, .headers = .{ .accept_encoding = .omit } }) catch return error.Network;
        errdefer req.deinit();
        req.sendBodiless() catch return error.Network;
        response = req.receiveHead(&head_buf) catch return error.Network;
        if (response.head.status.class() != .redirect) break;
        if (hop == max_redirects) return error.Network;
        const location = response.head.location orelse return error.Network;
        const place = &places[hop % 2];
        if (location.len > place.len) return error.Network;
        @memcpy(place[0..location.len], location);
        var aux: []u8 = place;
        const next = uri.resolveInPlace(location.len, &aux) catch return error.Network;
        if (!std.ascii.eqlIgnoreCase(next.scheme, scheme)) return error.NotHttps;
        req.deinit();
        uri = next;
    }
    defer req.deinit();
    if (response.head.status != .ok) return error.Status;
    if (response.head.content_encoding != .identity) return error.Network;
    var transfer: [64]u8 = undefined;
    const r = response.reader(&transfer);
    var body: std.Io.Writer.Allocating = .init(gpa);
    errdefer body.deinit();
    var left: u64 = max + 1;
    while (true) {
        const n = r.stream(&body.writer, .limited(@intCast(@min(left, std.math.maxInt(usize))))) catch |e| switch (e) {
            error.EndOfStream => break,
            error.ReadFailed => return error.Network,
            error.WriteFailed => return error.OutOfMemory,
        };
        left -= n;
        if (left == 0) return error.TooLarge;
    }
    return body.toOwnedSlice();
}
