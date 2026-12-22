//! The tables of cloud services that the build puts in.
//!
//! Each entry has the provider, the service, and the text of a table
//! `ztcl-cloud-table 1`. The list is empty until a build adds the
//! tables of real services. `find` gives the text of one service, so
//! the generic client can load it on demand.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub const Entry = struct {
    provider: []const u8,
    service: []const u8,
    text: []const u8,
};

pub const list: []const Entry = &.{};

/// The text of the table of `provider` and `service`, else null.
pub fn find(provider: []const u8, service: []const u8) ?[]const u8 {
    for (list) |e|
        if (std.mem.eql(u8, e.provider, provider) and std.mem.eql(u8, e.service, service)) return e.text;
    return null;
}

test "no table in this build" {
    try std.testing.expectEqual(0, list.len);
    try std.testing.expect(find("aws", "ec2") == null);
}
