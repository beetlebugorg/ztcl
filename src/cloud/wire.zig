//! The request and the answer of a service on the wire, before the
//! signature and the transport.
//!
//! The protocols make a `Wire` from the parameters of a call and read an
//! `Answer`. The path is in the form of the wire. The names and values of
//! the query are raw, because the signer and the transport encode them.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const sigv4 = @import("sigv4.zig");

pub const Wire = struct {
    method: []const u8,
    path: []const u8,
    query: []const sigv4.Param,
    headers: []const sigv4.Header,
    body: []const u8,
};

pub const Answer = struct {
    status: u16,
    headers: []const sigv4.Header,
    body: []const u8,
};

/// The value of the first header with the name `name` in any case.
pub fn header(ans: Answer, name: []const u8) ?[]const u8 {
    return find(ans.headers, name);
}

pub fn find(headers: []const sigv4.Header, name: []const u8) ?[]const u8 {
    for (headers) |h| if (std.ascii.eqlIgnoreCase(h.name, name)) return h.value;
    return null;
}

test "header finds the first header in any case" {
    const ans: Answer = .{ .status = 200, .body = "", .headers = &.{
        .{ .name = "ETag", .value = "1" }, .{ .name = "etag", .value = "2" },
    } };
    try std.testing.expectEqualStrings("1", header(ans, "ETAG").?);
    try std.testing.expectEqual(null, header(ans, "E"));
}
