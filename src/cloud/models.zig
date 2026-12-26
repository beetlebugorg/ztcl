//! The tables of cloud services that the build puts in.
//!
//! Each entry has the provider, the service, and the text of a table
//! `ztcl-cloud-table 1`. tools/gen/cloud-models.tcl makes the tables from
//! the API models of botocore (licenses/botocore.txt). `find` gives the
//! text of one service, so the generic client can load it on demand. A
//! program that does not use this list does not have the tables.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub const Entry = struct {
    provider: []const u8,
    service: []const u8,
    text: []const u8,
};

/// The tables, in the order of the provider and the service.
pub const list: []const Entry = &.{
    .{ .provider = "aws", .service = "ec2", .text = @embedFile("models/aws/ec2.tbl") },
    .{ .provider = "aws", .service = "s3", .text = @embedFile("models/aws/s3.tbl") },
    .{ .provider = "aws", .service = "sts", .text = @embedFile("models/aws/sts.tbl") },
};

/// The text of the table of `provider` and `service`, else null.
pub fn find(provider: []const u8, service: []const u8) ?[]const u8 {
    for (list) |e|
        if (std.mem.eql(u8, e.provider, provider) and std.mem.eql(u8, e.service, service)) return e.text;
    return null;
}

test "find" {
    try std.testing.expect(find("aws", "s3") != null);
    try std.testing.expectEqual(null, find("aws", "s4"));
    try std.testing.expectEqual(null, find("other", "s3"));
}
