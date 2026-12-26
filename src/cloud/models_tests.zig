//! The tests of the tables of the build with the protocols.
//!
//! Each test loads the table of a real service and makes a request or reads
//! an answer with it. The expected texts are those of the tests of the
//! protocols and of the documents of AWS.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const testing = std.testing;
const models = @import("models.zig");
const pq = @import("proto_query.zig");
const restxml = @import("proto_restxml.zig");
const table = @import("table.zig");
const val = @import("val.zig");
const wire = @import("wire.zig");
const of = val.of;

fn load(service: []const u8) !pq.Fixture {
    return pq.Fixture.init(testing.allocator, models.find("aws", service).?);
}

fn body(f: *pq.Fixture, op: []const u8, input: val.Val) ![]u8 {
    return pq.encode(f.arena.allocator(), &f.t, f.t.op(op).?, input, &f.diag);
}

fn has(s: *const table.Shape, name: []const u8) bool {
    for (s.members) |m| if (std.mem.eql(u8, m.name, name)) return true;
    return false;
}

test "each table loads" {
    for (models.list) |e| {
        var f = try pq.Fixture.init(testing.allocator, e.text);
        defer f.deinit();
        try testing.expectEqualStrings(e.provider, f.t.service.provider);
        try testing.expectEqualStrings(e.service, f.t.service.name);
        for (f.t.pages) |p| {
            const o = f.t.op(p.op).?;
            try testing.expect(has(f.t.shape(o.in.?), p.in));
            try testing.expect(has(f.t.shape(o.out.?), p.out));
            for (p.results) |name| try testing.expect(has(f.t.shape(o.out.?), name));
        }
    }
    var ec2 = try load("ec2");
    defer ec2.deinit();
    try testing.expect(ec2.t.ops.len > 500);
    for ([_][]const u8{ "InstanceRunning", "InstanceTerminated" }) |name| try testing.expect(ec2.t.waiter(name) != null);
    var s3 = try load("s3");
    defer s3.deinit();
    for ([_][]const u8{ "PutObject", "GetObject", "DeleteObject", "ListObjectsV2" }) |name| try testing.expect(s3.t.op(name) != null);
}

test "the operations with another host, with no signature, and with two lists" {
    var s3 = try load("s3");
    defer s3.deinit();
    // The host of this one starts with a value of the request.
    try testing.expectEqual(null, s3.t.op("WriteGetObjectResponse"));
    const page = s3.t.page("ListObjectsV2").?;
    try testing.expectEqualStrings("NextContinuationToken", page.out);
    try testing.expectEqualStrings("Contents", page.results[0]);
    try testing.expectEqualStrings("CommonPrefixes", page.results[1]);
    var sts = try load("sts");
    defer sts.deinit();
    for (sts.t.ops) |op| {
        const open = std.mem.eql(u8, op.name, "AssumeRoleWithSAML") or std.mem.eql(u8, op.name, "AssumeRoleWithWebIdentity");
        try testing.expectEqual(open, op.unsigned);
    }
}

test "ec2: DescribeInstances and RunInstances" {
    var f = try load("ec2");
    defer f.deinit();
    try testing.expectEqualStrings(
        "Action=DescribeInstances&Version=2016-11-15&InstanceId.1=i-1&InstanceId.2=i-2" ++
            "&Filter.1.Name=tag%3Aztcl%3Amanaged&Filter.1.Value.1=1&MaxResults=5",
        try body(&f, "DescribeInstances", of(.{
            .Filters = .{.{ .Name = "tag:ztcl:managed", .Values = .{"1"} }},
            .InstanceIds = .{ "i-1", "i-2" },
            .MaxResults = "5",
        })),
    );
    const run = try body(&f, "RunInstances", of(.{
        .ImageId = "ami-1",
        .InstanceType = "t4g.micro",
        .MinCount = "1",
        .MaxCount = "1",
        .InstanceInitiatedShutdownBehavior = "terminate",
        .MetadataOptions = .{ .HttpTokens = "required", .HttpPutResponseHopLimit = "1" },
        .InstanceMarketOptions = .{
            .MarketType = "spot",
            .SpotOptions = .{ .SpotInstanceType = "one-time", .InstanceInterruptionBehavior = "terminate" },
        },
        .TagSpecifications = .{.{ .ResourceType = "instance", .Tags = .{.{ .Key = "ztcl:managed", .Value = "1" }} }},
        .UserData = "dGVzdA==",
    }));
    for ([_][]const u8{
        "MetadataOptions.HttpTokens=required",
        "InstanceMarketOptions.SpotOptions.SpotInstanceType=one-time",
        "TagSpecification.1.ResourceType=instance",
        "TagSpecification.1.Tag.1.Key=ztcl%3Amanaged",
        "UserData=dGVzdA%3D%3D",
    }) |want| {
        var pairs = std.mem.splitScalar(u8, run, '&');
        while (pairs.next()) |p| {
            if (std.mem.eql(u8, p, want)) break;
        } else {
            std.debug.print("no pair {s} in {s}\n", .{ want, run });
            return error.TestExpectedEqual;
        }
    }
}

test "sts: GetCallerIdentity" {
    var f = try load("sts");
    defer f.deinit();
    try testing.expectEqualStrings("Action=GetCallerIdentity&Version=2011-06-15", try body(&f, "GetCallerIdentity", of(.{})));
}

test "s3: an object, a namespace, a flat list, and a region" {
    var f = try load("s3");
    defer f.deinit();
    const a = f.arena.allocator();
    const put = try restxml.encode(a, &f.t, f.t.op("PutObject").?, of(.{
        .Bucket = "b1",
        .Key = "runs/a b.tar",
        .Body = "hello",
        .ContentType = "application/x-tar",
        .Metadata = .{ .run = "r1" },
    }), &f.diag);
    try testing.expectEqualDeep(wire.Wire{
        .method = "PUT",
        .path = "/b1/runs/a%20b.tar",
        .query = &.{},
        .headers = &.{
            .{ .name = "Content-Type", .value = "application/x-tar" },
            .{ .name = "x-amz-meta-run", .value = "r1" },
        },
        .body = "hello",
    }, put);

    // The form of the example of
    // https://docs.aws.amazon.com/AmazonS3/latest/userguide/object-keys.html
    const del = try restxml.encode(a, &f.t, f.t.op("DeleteObjects").?, of(.{
        .Bucket = "b1",
        .Delete = .{ .Objects = .{ .{ .Key = "/some/prefix/objectwith\rcarriagereturn" }, .{ .Key = "a&b" } } },
    }), &f.diag);
    try testing.expectEqualStrings("<Delete xmlns=\"http://s3.amazonaws.com/doc/2006-03-01/\">" ++
        "<Object><Key>/some/prefix/objectwith&#13;carriagereturn</Key></Object><Object><Key>a&amp;b</Key></Object></Delete>", del.body);

    const list =
        \\<ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">
        \\  <Contents><Key>a</Key></Contents><Contents><Key>b</Key></Contents>
        \\  <CommonPrefixes><Prefix>photos/</Prefix></CommonPrefixes>
        \\</ListBucketResult>
    ;
    try testing.expect(val.eql(
        of(.{ .Contents = .{ .{ .Key = "a" }, .{ .Key = "b" } }, .CommonPrefixes = .{.{ .Prefix = "photos/" }} }),
        try restxml.decode(a, &f.t, f.t.op("ListObjectsV2").?, .{ .status = 200, .headers = &.{}, .body = list }),
    ));

    // The sample response of
    // https://docs.aws.amazon.com/AmazonS3/latest/API/API_GetBucketLocation.html
    const where =
        \\<?xml version="1.0" encoding="UTF-8"?>
        \\<LocationConstraint xmlns="http://s3.amazonaws.com/doc/2006-03-01/">us-west-2</LocationConstraint>
    ;
    try testing.expect(val.eql(
        of(.{ .LocationConstraint = "us-west-2" }),
        try restxml.decode(a, &f.t, f.t.op("GetBucketLocation").?, .{ .status = 200, .headers = &.{}, .body = where }),
    ));
}
