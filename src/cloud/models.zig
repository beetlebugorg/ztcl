//! The list of the cloud tables in the build.
//!
//! Each entry holds the text of one table of the format
//! `ztcl-cloud-table 1` (docs/dev/cloud-table.md), found by provider and
//! service with a linear scan. The list has no table yet.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub const Entry = struct { provider: []const u8, service: []const u8, text: []const u8 };

pub const list: []const Entry = &.{};

/// The text of the table of a service, or null.
pub fn find(provider: []const u8, service: []const u8) ?[]const u8 {
    for (list) |e| {
        if (std.mem.eql(u8, e.provider, provider) and std.mem.eql(u8, e.service, service)) return e.text;
    }
    return null;
}

test "find gives null with no table" {
    try std.testing.expect(find("aws", "ec2") == null);
}
