//! The tests of the fake of EC2 and S3, with the real tables.
//!
//! Each call goes through the protocol of its table: the test encodes the
//! input, gives the request to the fake, and decodes the answer.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const testing = std.testing;
const aws_boot = @import("aws_boot.zig");
const Fake = @import("fake_aws.zig").Fake;
const models = @import("models.zig");
const pq = @import("proto_query.zig");
const restxml = @import("proto_restxml.zig");
const sigv4 = @import("sigv4.zig");
const table = @import("table.zig");
const val = @import("val.zig");
const wire = @import("wire.zig");
const of = val.of;

var clock: i64 = 0;

fn now() i64 {
    return clock;
}

const Setup = struct {
    arena: std.heap.ArenaAllocator,
    fake: Fake,
    ec2: table.Table,
    s3: table.Table,
    /// The code of the last error of a service.
    code: []const u8 = "",

    fn init() !Setup {
        clock = 1_796_299_200; // 2026-12-03T12:00:00Z
        var s: Setup = .{ .arena = .init(testing.allocator), .fake = .init(testing.allocator, now), .ec2 = undefined, .s3 = undefined };
        errdefer s.arena.deinit();
        var diag: table.Diag = .{};
        s.ec2 = try table.load(s.arena.allocator(), models.find("aws", "ec2").?, &diag);
        s.s3 = try table.load(s.arena.allocator(), models.find("aws", "s3").?, &diag);
        return s;
    }

    fn deinit(s: *Setup) void {
        s.fake.deinit();
        s.arena.deinit();
    }

    /// A call of EC2. An error of the service is `error.Api`.
    fn call(s: *Setup, name: []const u8, input: val.Val) !val.Val {
        const a = s.arena.allocator();
        const op = s.ec2.op(name).?;
        var diag: pq.Diag = .{};
        const body = try pq.encode(a, &s.ec2, op, input, &diag);
        const w: wire.Wire = .{ .method = "POST", .path = "/", .query = &.{}, .headers = &.{}, .body = body };
        const ans = try s.fake.answer("ec2.us-east-1.amazonaws.com", &w);
        if (ans.status >= 300) {
            s.code = (try pq.decodeError(a, ans.status, ans.body)).code;
            return error.Api;
        }
        return pq.decode(a, &s.ec2, op, ans.body);
    }

    /// A call of S3.
    fn object(s: *Setup, name: []const u8, input: val.Val) !val.Val {
        const a = s.arena.allocator();
        const op = s.s3.op(name).?;
        var diag: pq.Diag = .{};
        var w = try restxml.encode(a, &s.s3, op, input, &diag);
        const host = try restxml.s3Address(a, "us-east-1", &w, val.get(input, "Bucket").?.str);
        const ans = try s.fake.answer(host, &w);
        if (ans.status >= 300) {
            s.code = (try restxml.decodeError(a, ans)).code;
            return error.Api;
        }
        return restxml.decode(a, &s.s3, op, ans);
    }

    fn expectCode(s: *Setup, got: anyerror!val.Val, code: []const u8) !void {
        try testing.expectError(error.Api, got);
        try testing.expectEqualStrings(code, s.code);
    }

    /// Launches an instance and gives its id.
    fn launch(s: *Setup, input: val.Val) ![]const u8 {
        const r = try s.call("RunInstances", input);
        return val.get(val.get(r, "Instances").?.list[0], "InstanceId").?.str;
    }

    /// The instances of an answer of DescribeInstances.
    fn describe(s: *Setup, input: val.Val) ![]const val.Val {
        const r = try s.call("DescribeInstances", input);
        var out: std.ArrayList(val.Val) = .empty;
        for (val.get(r, "Reservations").?.list) |x| try out.appendSlice(s.arena.allocator(), val.get(x, "Instances").?.list);
        return out.items;
    }

    fn expectState(s: *Setup, state: []const u8, reason: []const u8) !void {
        const i = (try s.describe(of(.{})))[0];
        try testing.expectEqualStrings(state, val.get(val.get(i, "State").?, "Name").?.str);
        const why = if (val.get(i, "StateReason")) |r| val.get(r, "Code").?.str else "";
        try testing.expectEqualStrings(reason, why);
    }
};

const plain = of(.{ .ImageId = "ami-1", .InstanceType = "t4g.micro", .MinCount = "1", .MaxCount = "1" });
const spot = of(.{
    .ImageId = "ami-1",
    .InstanceType = "t4g.micro",
    .MinCount = "1",
    .MaxCount = "1",
    .InstanceInitiatedShutdownBehavior = "terminate",
    .InstanceMarketOptions = .{ .MarketType = "spot", .SpotOptions = .{ .MaxPrice = "0.01" } },
});
const tagged = of(.{
    .ImageId = "ami-1",
    .InstanceType = "t4g.micro",
    .MinCount = "1",
    .MaxCount = "1",
    .TagSpecifications = .{
        .{ .ResourceType = "volume", .Tags = .{.{ .Key = "v", .Value = "1" }} },
        .{ .ResourceType = "instance", .Tags = .{ .{ .Key = "ztcl:managed", .Value = "1" }, .{ .Key = "a & b", .Value = "<\u{e9}\">" } } },
    },
});

test "a launch, and the states of the instance" {
    var s = try Setup.init();
    defer s.deinit();
    const r = try s.call("RunInstances", tagged);
    const got = val.get(r, "Instances").?.list[0];
    const want = of(.{
        .InstanceId = "i-00000000000000001",
        .ImageId = "ami-1",
        .State = .{ .Code = "0", .Name = "pending" },
        .InstanceType = "t4g.micro",
        .Placement = .{ .AvailabilityZone = "us-east-1a" },
        .LaunchTime = "2026-12-03T12:00:00.000Z",
        .PrivateIpAddress = "10.0.0.1",
        .Tags = .{ .{ .Key = "ztcl:managed", .Value = "1" }, .{ .Key = "a & b", .Value = "<\u{e9}\">" } },
    });
    for (want.map) |p| try testing.expect(val.eql(p.val, val.get(got, p.key).?));
    try testing.expectEqual(null, val.get(got, "InstanceLifecycle"));
    try s.expectState("pending", "");
    const running = (try s.describe(of(.{})))[0];
    try testing.expect(val.eql(of(.{ .Code = "16", .Name = "running" }), val.get(running, "State").?));
    try testing.expectEqualStrings("198.51.100.1", val.get(running, "PublicIpAddress").?.str);
    try testing.expectEqual(3, s.fake.calls().len);
    try testing.expectEqualStrings("RunInstances", s.fake.calls()[0].name);
}

test "a launch that fails" {
    var s = try Setup.init();
    defer s.deinit();
    try s.fake.failLaunch("t4g.micro", "", "spot", "InsufficientInstanceCapacity");
    try s.fake.failLaunch("", "us-east-1b", "", "Unsupported");
    const run = "RunInstances";
    try s.expectCode(s.call(run, spot), "InsufficientInstanceCapacity");
    _ = try s.launch(plain);
    try s.expectCode(s.call(run, of(.{ .MinCount = "1", .MaxCount = "1", .Placement = .{ .AvailabilityZone = "us-east-1b" } })), "Unsupported");
    try s.expectCode(s.call(run, of(.{ .MinCount = "1", .MaxCount = "2" })), "InvalidParameterValue");
    try s.expectCode(s.call(run, of(.{ .MinCount = "1", .MaxCount = "1", .UserData = "?" })), "InvalidUserData.Malformed");
    try s.expectCode(s.call("DescribeRegions", of(.{})), "InvalidAction");
    try testing.expectEqual(1, s.fake.instances().len);
}

test "the filters" {
    var s = try Setup.init();
    defer s.deinit();
    const id = try s.launch(tagged);
    _ = try s.launch(plain);
    const running = of(.{ .Filters = .{.{ .Name = "instance-state-name", .Values = .{"running"} }} });
    try testing.expectEqual(0, (try s.describe(running)).len);
    try testing.expectEqual(2, (try s.describe(running)).len);
    const found = try s.describe(of(.{ .Filters = .{.{ .Name = "tag:ztcl:managed", .Values = .{ "0", "1" } }} }));
    try testing.expectEqual(1, found.len);
    try testing.expectEqualStrings(id, val.get(found[0], "InstanceId").?.str);
    try testing.expectEqual(1, (try s.describe(of(.{ .Filters = .{.{ .Name = "tag-key", .Values = .{"a & b"} }} }))).len);
    _ = try s.call("TerminateInstances", of(.{ .InstanceIds = .{"i-00000000000000001"} }));
    try testing.expectEqual(1, (try s.describe(running)).len);
    // Each filter must match.
    try testing.expectEqual(0, (try s.describe(of(.{ .Filters = .{
        .{ .Name = "tag-key", .Values = .{"a & b"} }, .{ .Name = "instance-state-name", .Values = .{"running"} },
    } }))).len);
    try testing.expectEqual(1, (try s.describe(of(.{ .InstanceIds = .{"i-00000000000000002"} }))).len);
    try s.expectCode(s.call("DescribeInstances", of(.{ .Filters = .{.{ .Name = "vpc-id", .Values = .{"*"} }} })), "InvalidParameterValue");
}

test "the end of an instance" {
    var s = try Setup.init();
    defer s.deinit();
    const id = try s.launch(plain);
    const first = of(.{ .InstanceIds = .{"i-00000000000000001"} });
    try testing.expect(val.eql(of(.{ .TerminatingInstances = .{.{
        .InstanceId = "i-00000000000000001",
        .CurrentState = .{ .Code = "32", .Name = "shutting-down" },
        .PreviousState = .{ .Code = "0", .Name = "pending" },
    }} }), try s.call("TerminateInstances", first)));
    const reason = "Client.UserInitiatedShutdown";
    try s.expectState("shutting-down", reason);
    try s.expectState("terminated", reason);
    _ = try s.call("TerminateInstances", first);
    s.fake.powerOff(id);
    try s.expectState("terminated", reason);
    for ([_][]const u8{ "TerminateInstances", "DescribeInstances" }) |op|
        try s.expectCode(s.call(op, of(.{ .InstanceIds = .{"i-1"} })), "InvalidInstanceID.NotFound");
}

test "the console" {
    var s = try Setup.init();
    defer s.deinit();
    const id = try s.launch(plain);
    const a = s.arena.allocator();
    const input = of(.{ .InstanceId = "i-00000000000000001", .Latest = "1" });
    const long: [64 << 10]u8 = @splat('x');
    try testing.expectEqualStrings("", val.get(try s.call("GetConsoleOutput", input), "Output").?.str);
    try s.fake.console(id, "ztcl| hi");
    try s.fake.console(id, "ztcl| <\u{e9}>");
    const out = val.get(try s.call("GetConsoleOutput", input), "Output").?.str;
    try testing.expectEqualStrings("ztcl| hi\nztcl| <\u{e9}>", try pq.unbase64(a, out));
    try s.fake.console(id, &long);
    const last = val.get(try s.call("GetConsoleOutput", input), "Output").?.str;
    try testing.expectEqualStrings(&long, try pq.unbase64(a, last));
    try s.expectCode(s.call("GetConsoleOutput", of(.{ .InstanceId = "i-1" })), "InvalidInstanceID.NotFound");
}

test "a Spot notice, a lost host, and a host that powers off" {
    const Way = enum { notice, lose, off, stop };
    for ([_]Way{ .notice, .lose, .off, .stop }) |way| {
        var s = try Setup.init();
        defer s.deinit();
        const id = try s.launch(if (way == .stop) plain else spot);
        _ = try s.describe(of(.{}));
        const i = (try s.describe(of(.{})))[0];
        try testing.expectEqual(way != .stop, val.get(i, "InstanceLifecycle") != null);
        switch (way) {
            .notice => {
                try s.fake.spotNotice(id);
                try testing.expectEqualStrings(
                    "ztcl-event spot-notice {\"action\":\"terminate\",\"time\":\"2026-12-03T12:02:00Z\"}",
                    s.fake.instances()[0].console.items,
                );
                try s.expectState("shutting-down", "Server.SpotInstanceTermination");
                try s.expectState("terminated", "Server.SpotInstanceTermination");
            },
            .lose => {
                s.fake.lose(id);
                try s.expectState("terminated", "Server.InternalError");
            },
            .off => {
                s.fake.powerOff(id);
                try s.expectState("shutting-down", "Client.InstanceInitiatedShutdown");
                try s.expectState("terminated", "Client.InstanceInitiatedShutdown");
            },
            .stop => {
                s.fake.powerOff(id);
                try s.expectState("stopping", "Client.InstanceInitiatedShutdown");
                try s.expectState("stopped", "Client.InstanceInitiatedShutdown");
            },
        }
    }
}

test "the faults of a call" {
    var s = try Setup.init();
    defer s.deinit();
    const get = of(.{ .Bucket = "bkt", .Key = "k" });
    s.fake.throttle(2);
    try s.expectCode(s.call("DescribeInstances", of(.{})), "RequestLimitExceeded");
    try testing.expectError(error.Api, s.object("GetObject", get));
    _ = try s.call("DescribeInstances", of(.{}));
    s.fake.badXml(1);
    // A call of S3 does not use the fault.
    try s.expectCode(s.object("GetObject", get), "NoSuchKey");
    try testing.expectError(error.Response, s.call("DescribeInstances", of(.{})));
    _ = try s.call("DescribeInstances", of(.{}));
    const w: wire.Wire = .{ .method = "GET", .path = "/", .query = &.{}, .headers = &.{}, .body = "" };
    for ([_][]const u8{ "example.com", "iam.amazonaws.com" }) |host|
        try testing.expectError(error.UnknownHost, s.fake.answer(host, &w));
    try testing.expectEqual(501, (try s.fake.answer("bkt.s3.us-east-1.amazonaws.com", &w)).status);
}

test "the objects of S3" {
    var s = try Setup.init();
    defer s.deinit();
    const key = "runs/a b&\u{e9}%.tar";
    // The second bucket is not a DNS name, so it is in the path.
    inline for (.{ "bkt", "My.Bucket" }) |bucket| {
        const at = of(.{ .Bucket = bucket, .Key = key });
        try s.expectCode(s.object("HeadObject", at), "NotFound");
        _ = try s.object("PutObject", of(.{ .Bucket = bucket, .Key = key, .Body = "one" }));
        _ = try s.object("PutObject", of(.{ .Bucket = bucket, .Key = key, .Body = "\x00two" }));
        try testing.expectEqual(1, s.fake.objects().len);
        try testing.expectEqualStrings(bucket, s.fake.objects()[0].bucket);
        try testing.expectEqualStrings(key, s.fake.objects()[0].key);
        const got = try s.object("GetObject", at);
        try testing.expectEqualStrings("\x00two", val.get(got, "Body").?.str);
        try testing.expectEqualStrings("4", val.get(got, "ContentLength").?.str);
        _ = try s.object("HeadObject", at);
        for (0..2) |_| _ = try s.object("DeleteObject", at);
        try s.expectCode(s.object("GetObject", at), "NoSuchKey");
    }
    try testing.expectEqualStrings("HEAD /runs/a%20b%26%C3%A9%25.tar", s.fake.calls()[0].name);
}

test "the input and the result of a host" {
    var s = try Setup.init();
    defer s.deinit();
    const a = s.arena.allocator();
    const host = "bkt.s3.us-east-1.amazonaws.com";
    const scope: sigv4.Scope = .{ .date_time = "20261203T120000Z", .region = "us-east-1", .service = "s3" };
    // The keys of the examples in the documents of AWS.
    const creds: sigv4.Creds = .{ .access_key = "AKIAIOSFODNN7EXAMPLE", .secret_key = "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY" };
    var urls: [2][]const u8 = undefined;
    for (&urls, [_][]const u8{ "GET", "PUT" }, [_][]const u8{ "/runs/in%20a.tar", "/runs/out.tar" }) |*url, method, path| {
        const query = try sigv4.presign(a, method, host, path, &.{}, scope, creds, 600, true);
        url.* = try std.fmt.allocPrint(a, "https://{s}{s}?{s}", .{ host, path, query });
    }
    const text = try aws_boot.userData(a, .{
        .hex = "0123456789abcdef".*,
        .now = clock,
        .expires = clock + 600,
        .task = "true",
        .in_url = urls[0],
        .out_url = urls[1],
    });
    const encoded: val.Pair = .{ .key = "UserData", .val = .{ .str = try aws_boot.encode(a, text) } };
    const id = try s.launch(.{ .map = try std.mem.concat(a, val.Pair, &.{ plain.map, &.{encoded} }) });
    try testing.expectEqualStrings(text, s.fake.userData(id).?);

    try testing.expectEqual(null, try s.fake.input(id));
    _ = try s.object("PutObject", of(.{ .Bucket = "bkt", .Key = "runs/in a.tar", .Body = "in" }));
    try testing.expectEqualStrings("in", (try s.fake.input(id)).?);
    clock += 599;
    try testing.expect(try s.fake.putResult(id, "out"));
    const got = try s.object("GetObject", of(.{ .Bucket = "bkt", .Key = "runs/out.tar" }));
    try testing.expectEqualStrings("out", val.get(got, "Body").?.str);
    clock += 1;
    try testing.expect(!try s.fake.putResult(id, "late"));
    try testing.expectEqual(null, try s.fake.input(id));
    // A host with no URL has no input and no result.
    const other = try s.launch(plain);
    try testing.expect(!try s.fake.putResult(other, "out"));
}

test "one client token gives one instance" {
    var s = try Setup.init();
    defer s.deinit();
    const input = of(.{ .MinCount = "1", .MaxCount = "1", .ClientToken = "t1" });
    const id = try s.launch(input);
    try testing.expectEqualStrings(id, try s.launch(input));
    try testing.expectEqual(1, s.fake.instances().len);
    _ = try s.launch(plain);
    _ = try s.launch(plain);
    try testing.expectEqual(3, s.fake.instances().len);
}
