//! A fake of the EC2 and S3 calls of a cloud host, for the offline tests.
//!
//! `answer` takes a request in the form of the wire and gives the answer
//! that the service gives, from a list of instances and a list of objects.
//! A state such as `pending` moves on after each DescribeInstances, so the
//! tests need no clock. The faults change the next answers or one instance.
//! A test also acts as the host: it reads the user data of an instance,
//! writes its console, and puts its result with the URL of the user data.
//!
//! The fake does not check a signature. Only tests import this file.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;
const pq = @import("proto_query.zig");
const sigv4 = @import("sigv4.zig");
const wire = @import("wire.zig");
const appendText = @import("proto_restxml.zig").appendText;

pub const State = enum {
    pending,
    running,
    shutting_down,
    terminated,
    stopping,
    stopped,

    pub fn text(s: State) []const u8 {
        return if (s == .shutting_down) "shutting-down" else @tagName(s);
    }

    pub fn code(s: State) u8 {
        return switch (s) {
            .pending => 0,
            .running => 16,
            .shutting_down => 32,
            .terminated => 48,
            .stopping => 64,
            .stopped => 80,
        };
    }

    /// The state after an answer of DescribeInstances.
    fn next(s: State) State {
        return switch (s) {
            .pending => .running,
            .shutting_down => .terminated,
            .stopping => .stopped,
            else => s,
        };
    }
};

pub const Tag = struct { key: []const u8, value: []const u8 };

pub const Instance = struct {
    id: []const u8,
    state: State = .pending,
    image: []const u8,
    itype: []const u8,
    zone: []const u8,
    launched: i64,
    private_ip: []const u8,
    public_ip: []const u8,
    spot: bool,
    max_price: []const u8,
    http_tokens: []const u8,
    /// `InstanceInitiatedShutdownBehavior` is `terminate`.
    terminate_on_off: bool,
    client_token: []const u8,
    user_data: []const u8,
    tags: []const Tag,
    /// Why the instance ended, or "".
    reason: []const u8 = "",
    message: []const u8 = "",
    console: std.ArrayList(u8) = .empty,
};

pub const Object = struct {
    bucket: []const u8,
    key: []const u8,
    bytes: []const u8,

    fn is(o: Object, p: Place) bool {
        return std.mem.eql(u8, o.bucket, p.bucket) and std.mem.eql(u8, o.key, p.key);
    }
};

/// `name` is the action of EC2, or the method and the path of S3.
pub const Call = struct { host: []const u8, name: []const u8 };

const LaunchFault = struct { itype: []const u8, zone: []const u8, market: []const u8, code: []const u8 };

pub const Error = error{ OutOfMemory, UnknownHost };

const console_limit = 64 << 10;

pub const Fake = struct {
    arena: std.heap.ArenaAllocator,
    now: *const fn () i64,
    hosts: std.ArrayList(Instance) = .empty,
    store: std.ArrayList(Object) = .empty,
    log: std.ArrayList(Call) = .empty,
    faults: std.ArrayList(LaunchFault) = .empty,
    throttled: u32 = 0,
    broken: u32 = 0,
    requests: u32 = 0,

    pub fn init(a: Allocator, now: *const fn () i64) Fake {
        return .{ .arena = .init(a), .now = now };
    }

    pub fn deinit(f: *Fake) void {
        f.arena.deinit();
    }

    // ---- Faults

    /// Each launch that matches gives `code`. An empty field matches each
    /// value. `market` is `spot` or `on-demand`.
    pub fn failLaunch(f: *Fake, itype: []const u8, zone: []const u8, market: []const u8, code: []const u8) error{OutOfMemory}!void {
        const a = f.arena.allocator();
        try f.faults.append(a, .{
            .itype = try a.dupe(u8, itype),
            .zone = try a.dupe(u8, zone),
            .market = try a.dupe(u8, market),
            .code = try a.dupe(u8, code),
        });
    }

    /// The next `count` calls give 503 and `RequestLimitExceeded`.
    pub fn throttle(f: *Fake, count: u32) void {
        f.throttled = count;
    }

    /// The next `count` answers of EC2 are not XML.
    pub fn badXml(f: *Fake, count: u32) void {
        f.broken = count;
    }

    /// The host gets the notice of the end of a Spot instance, and EC2 ends
    /// the instance.
    pub fn spotNotice(f: *Fake, id: []const u8) error{OutOfMemory}!void {
        const i = f.instance(id) orelse return;
        const a = f.arena.allocator();
        const time = try (pq.Time{ .secs = f.now() + 120 }).write(a, .iso);
        try f.console(id, try std.fmt.allocPrint(a, "ztcl-event spot-notice {{\"action\":\"terminate\",\"time\":\"{s}\"}}", .{time}));
        end(i, .shutting_down, "Server.SpotInstanceTermination", "Spot instance termination");
    }

    /// The instance fails with no result.
    pub fn lose(f: *Fake, id: []const u8) void {
        end(f.instance(id) orelse return, .terminated, "Server.InternalError", "Internal error");
    }

    // ---- The host side

    /// The user data of the instance, decoded.
    pub fn userData(f: *Fake, id: []const u8) ?[]const u8 {
        return (f.instance(id) orelse return null).user_data;
    }

    /// Adds a line to the console of the instance.
    pub fn console(f: *Fake, id: []const u8, line: []const u8) error{OutOfMemory}!void {
        const i = f.instance(id) orelse return;
        const a = f.arena.allocator();
        if (i.console.items.len > 0) try i.console.append(a, '\n');
        try i.console.appendSlice(a, line);
    }

    /// The object of the presigned GET in the user data. A URL that ended
    /// gives null.
    pub fn input(f: *Fake, id: []const u8) error{OutOfMemory}!?[]const u8 {
        const place = try f.presigned(id, "IN_URL='") orelse return null;
        return (f.object(place) orelse return null).bytes;
    }

    /// Writes the object of the presigned PUT in the user data. A URL that
    /// ended gives false.
    pub fn putResult(f: *Fake, id: []const u8, bytes: []const u8) error{OutOfMemory}!bool {
        const place = try f.presigned(id, "OUT_URL='") orelse return false;
        try f.put(place, bytes);
        return true;
    }

    /// The host powers itself off.
    pub fn powerOff(f: *Fake, id: []const u8) void {
        const i = f.instance(id) orelse return;
        end(i, if (i.terminate_on_off) .shutting_down else .stopping, "Client.InstanceInitiatedShutdown", "Instance initiated shutdown");
    }

    // ---- Checks

    pub fn instances(f: *Fake) []const Instance {
        return f.hosts.items;
    }

    pub fn objects(f: *Fake) []const Object {
        return f.store.items;
    }

    pub fn calls(f: *Fake) []const Call {
        return f.log.items;
    }

    // ---- The two services

    /// The answer to a request. It stays valid until `deinit`.
    pub fn answer(f: *Fake, host: []const u8, w: *const wire.Wire) Error!wire.Answer {
        const a = f.arena.allocator();
        const domain = ".amazonaws.com";
        if (!std.mem.endsWith(u8, host, domain)) return error.UnknownHost;
        const name = host[0 .. host.len - domain.len];
        f.requests += 1;
        if (std.mem.startsWith(u8, name, "ec2.")) {
            const params = try formOf(a, w.body);
            const action = get(params, "Action");
            try f.log.append(a, .{ .host = try a.dupe(u8, host), .name = action });
            if (try f.busy()) |ans| return ans;
            if (f.broken > 0) {
                f.broken -= 1;
                return .{ .status = 200, .headers = &.{}, .body = "not xml" };
            }
            return f.ec2(action, params);
        }

        const place = if (std.mem.indexOf(u8, name, ".s3.")) |i|
            try placeOf(a, name[0..i], w.path)
        else if (std.mem.startsWith(u8, name, "s3."))
            try placeOf(a, "", w.path)
        else
            return error.UnknownHost;
        try f.log.append(a, .{
            .host = try a.dupe(u8, host),
            .name = try std.mem.concat(a, u8, &.{ w.method, " ", w.path }),
        });
        if (try f.busy()) |ans| return ans;
        return f.s3(w, place);
    }

    fn busy(f: *Fake) error{OutOfMemory}!?wire.Answer {
        if (f.throttled == 0) return null;
        f.throttled -= 1;
        return try f.fault(503, "RequestLimitExceeded", "Request limit exceeded.");
    }

    fn fault(f: *Fake, status: u16, code: []const u8, message: []const u8) error{OutOfMemory}!wire.Answer {
        var x: Xml = .{ .a = f.arena.allocator() };
        try x.out.appendSlice(x.a, "<Response><Errors><Error>");
        try x.leaf("Code", code);
        try x.leaf("Message", message);
        try x.out.appendSlice(x.a, "</Error></Errors>");
        try x.leaf("RequestID", try f.requestId());
        try x.close("Response");
        return .{ .status = status, .headers = &.{}, .body = x.out.items };
    }

    fn requestId(f: *Fake) error{OutOfMemory}![]const u8 {
        return std.fmt.allocPrint(f.arena.allocator(), "req-{d}", .{f.requests});
    }

    fn ec2(f: *Fake, action: []const u8, params: []const sigv4.Param) error{OutOfMemory}!wire.Answer {
        if (std.mem.eql(u8, action, "RunInstances")) return f.runInstances(params);
        if (std.mem.eql(u8, action, "DescribeInstances")) return f.describeInstances(params);
        if (std.mem.eql(u8, action, "TerminateInstances")) return f.terminateInstances(params);
        if (std.mem.eql(u8, action, "GetConsoleOutput")) return f.consoleOutput(params);
        return f.fault(400, "InvalidAction", "The action is not valid for this web service.");
    }

    fn runInstances(f: *Fake, params: []const sigv4.Param) error{OutOfMemory}!wire.Answer {
        const a = f.arena.allocator();
        for ([_][]const u8{ "MinCount", "MaxCount" }) |name| {
            if (!std.mem.eql(u8, get(params, name), "1"))
                return f.fault(400, "InvalidParameterValue", try std.fmt.allocPrint(a, "{s} must be 1.", .{name}));
        }
        const token = get(params, "ClientToken");
        if (token.len > 0) for (f.hosts.items) |*i| {
            if (std.mem.eql(u8, i.client_token, token)) return f.launched(i);
        };
        const itype = get(params, "InstanceType");
        const zone = pq.orElse(get(params, "Placement.AvailabilityZone"), "us-east-1a");
        const spot = std.mem.eql(u8, get(params, "InstanceMarketOptions.MarketType"), "spot");
        for (f.faults.items) |x| {
            if (matches(x.itype, itype) and matches(x.zone, zone) and matches(x.market, if (spot) "spot" else "on-demand"))
                return f.fault(400, x.code, "The fake does not launch this instance.");
        }
        const user_data = pq.unbase64(a, get(params, "UserData")) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Response => return f.fault(400, "InvalidUserData.Malformed", "Invalid BASE64 encoding of user data."),
        };
        const n = f.hosts.items.len + 1;
        try f.hosts.append(a, .{
            .id = try std.fmt.allocPrint(a, "i-{x:0>17}", .{n}),
            .image = get(params, "ImageId"),
            .itype = itype,
            .zone = zone,
            .launched = f.now(),
            .private_ip = try std.fmt.allocPrint(a, "10.0.0.{d}", .{n}),
            .public_ip = try std.fmt.allocPrint(a, "198.51.100.{d}", .{n}),
            .spot = spot,
            .max_price = get(params, "InstanceMarketOptions.SpotOptions.MaxPrice"),
            .http_tokens = get(params, "MetadataOptions.HttpTokens"),
            .terminate_on_off = std.mem.eql(u8, get(params, "InstanceInitiatedShutdownBehavior"), "terminate"),
            .client_token = token,
            .user_data = user_data,
            .tags = try tagsOf(a, params),
        });
        return f.launched(&f.hosts.items[n - 1]);
    }

    fn launched(f: *Fake, i: *const Instance) error{OutOfMemory}!wire.Answer {
        var x = try f.response("RunInstances");
        try x.leaf("reservationId", "r-1");
        try x.open("instancesSet");
        try x.instance(i);
        try x.close("instancesSet");
        return x.done("RunInstances");
    }

    fn describeInstances(f: *Fake, params: []const sigv4.Param) error{OutOfMemory}!wire.Answer {
        const a = f.arena.allocator();
        const ids = try listOf(a, params, "InstanceId");
        if (try f.unknownId(ids)) |ans| return ans;
        var filters: std.ArrayList(Filter) = .empty;
        while (true) {
            const prefix = try std.fmt.allocPrint(a, "Filter.{d}.", .{filters.items.len + 1});
            const name = find(params, try std.mem.concat(a, u8, &.{ prefix, "Name" })) orelse break;
            if (!std.mem.startsWith(u8, name, "tag:") and !std.mem.eql(u8, name, "tag-key") and !std.mem.eql(u8, name, "instance-state-name"))
                return f.fault(400, "InvalidParameterValue", try std.fmt.allocPrint(a, "The filter '{s}' is invalid", .{name}));
            try filters.append(a, .{ .name = name, .values = try listOf(a, params, try std.mem.concat(a, u8, &.{ prefix, "Value" })) });
        }
        var x = try f.response("DescribeInstances");
        try x.open("reservationSet");
        for (f.hosts.items) |*i| {
            if (ids.len > 0 and !contains(ids, i.id)) continue;
            for (filters.items) |filter| {
                if (!filter.accepts(i)) break;
            } else {
                try x.open("item");
                try x.leaf("reservationId", "r-1");
                try x.open("instancesSet");
                try x.instance(i);
                try x.close("instancesSet");
                try x.close("item");
            }
        }
        try x.close("reservationSet");
        for (f.hosts.items) |*i| i.state = i.state.next();
        return x.done("DescribeInstances");
    }

    fn terminateInstances(f: *Fake, params: []const sigv4.Param) error{OutOfMemory}!wire.Answer {
        const ids = try listOf(f.arena.allocator(), params, "InstanceId");
        if (try f.unknownId(ids)) |ans| return ans;
        var x = try f.response("TerminateInstances");
        try x.open("instancesSet");
        for (ids) |id| {
            const i = f.instance(id).?;
            const before = i.state;
            if (before != .shutting_down) end(i, .shutting_down, "Client.UserInitiatedShutdown", "User initiated shutdown");
            try x.open("item");
            try x.leaf("instanceId", id);
            try x.state("currentState", i.state);
            try x.state("previousState", before);
            try x.close("item");
        }
        try x.close("instancesSet");
        return x.done("TerminateInstances");
    }

    fn consoleOutput(f: *Fake, params: []const sigv4.Param) error{OutOfMemory}!wire.Answer {
        const a = f.arena.allocator();
        const id = get(params, "InstanceId");
        if (try f.unknownId(&.{id})) |ans| return ans;
        const lines = f.instance(id).?.console.items;
        var x = try f.response("GetConsoleOutput");
        try x.leaf("instanceId", id);
        try x.leaf("timestamp", try timeText(a, f.now()));
        try x.leaf("output", try pq.base64(a, lines[lines.len -| console_limit..]));
        return x.done("GetConsoleOutput");
    }

    fn unknownId(f: *Fake, ids: []const []const u8) error{OutOfMemory}!?wire.Answer {
        for (ids) |id| {
            if (f.instance(id) != null) continue;
            const text = try std.fmt.allocPrint(f.arena.allocator(), "The instance ID '{s}' does not exist", .{id});
            return try f.fault(400, "InvalidInstanceID.NotFound", text);
        }
        return null;
    }

    fn response(f: *Fake, action: []const u8) error{OutOfMemory}!Xml {
        var x: Xml = .{ .a = f.arena.allocator() };
        try x.out.print(x.a, "<{s}Response xmlns=\"http://ec2.amazonaws.com/doc/2016-11-15/\">", .{action});
        try x.leaf("requestId", try f.requestId());
        return x;
    }

    fn s3(f: *Fake, w: *const wire.Wire, place: Place) error{OutOfMemory}!wire.Answer {
        const a = f.arena.allocator();
        const id = try a.dupe(sigv4.Header, &.{.{ .name = "x-amz-request-id", .value = try f.requestId() }});
        const head = std.mem.eql(u8, w.method, "HEAD");
        if (std.mem.eql(u8, w.method, "PUT") and place.key.len > 0) {
            try f.put(place, w.body);
            return .{ .status = 200, .headers = id, .body = "" };
        }
        if (std.mem.eql(u8, w.method, "DELETE") and place.key.len > 0) {
            for (f.store.items, 0..) |o, i| if (o.is(place)) {
                _ = f.store.orderedRemove(i);
                break;
            };
            return .{ .status = 204, .headers = id, .body = "" };
        }
        if ((head or std.mem.eql(u8, w.method, "GET")) and place.key.len > 0) {
            const o = f.object(place) orelse {
                if (head) return .{ .status = 404, .headers = id, .body = "" };
                return f.s3Fault(404, "NoSuchKey", "The specified key does not exist.");
            };
            const headers = try a.dupe(sigv4.Header, &.{
                id[0], .{ .name = "Content-Length", .value = try std.fmt.allocPrint(a, "{d}", .{o.bytes.len}) },
            });
            return .{ .status = 200, .headers = headers, .body = if (head) "" else o.bytes };
        }
        return f.s3Fault(501, "NotImplemented", "The fake does not have this call.");
    }

    fn s3Fault(f: *Fake, status: u16, code: []const u8, message: []const u8) error{OutOfMemory}!wire.Answer {
        var x: Xml = .{ .a = f.arena.allocator() };
        try x.open("Error");
        try x.leaf("Code", code);
        try x.leaf("Message", message);
        try x.leaf("RequestId", try f.requestId());
        try x.close("Error");
        return .{ .status = status, .headers = &.{}, .body = x.out.items };
    }

    fn put(f: *Fake, place: Place, bytes: []const u8) error{OutOfMemory}!void {
        const a = f.arena.allocator();
        const copy = try a.dupe(u8, bytes);
        if (f.object(place)) |o| {
            o.bytes = copy;
            return;
        }
        try f.store.append(a, .{ .bucket = place.bucket, .key = place.key, .bytes = copy });
    }

    fn object(f: *Fake, place: Place) ?*Object {
        for (f.store.items) |*o| if (o.is(place)) return o;
        return null;
    }

    fn instance(f: *Fake, id: []const u8) ?*Instance {
        for (f.hosts.items) |*i| if (std.mem.eql(u8, i.id, id)) return i;
        return null;
    }

    /// The place of the presigned URL after `mark` in the user data, or null
    /// when there is none or its time is past.
    fn presigned(f: *Fake, id: []const u8, mark: []const u8) error{OutOfMemory}!?Place {
        const a = f.arena.allocator();
        const text = f.userData(id) orelse return null;
        const start = (std.mem.indexOf(u8, text, mark) orelse return null) + mark.len;
        const stop = std.mem.indexOfScalarPos(u8, text, start, '\'') orelse return null;
        const scheme = "https://";
        if (!std.mem.startsWith(u8, text[start..stop], scheme)) return null;
        const url = text[start + scheme.len .. stop];
        const slash = std.mem.indexOfScalar(u8, url, '/') orelse return null;
        const question = std.mem.indexOfScalarPos(u8, url, slash, '?') orelse return null;
        const query = try formOf(a, url[question + 1 ..]);

        const d = get(query, "X-Amz-Date"); // YYYYMMDDTHHMMSSZ
        if (d.len != 16) return null;
        const iso = try std.fmt.allocPrint(a, "{s}-{s}-{s}:{s}:{s}", .{ d[0..4], d[4..6], d[6..11], d[11..13], d[13..16] });
        const signed = pq.Time.parse(iso) orelse return null;
        const life = std.fmt.parseInt(u32, get(query, "X-Amz-Expires"), 10) catch return null;
        if (signed.secs + life <= f.now()) return null;

        const bucket_end = std.mem.indexOf(u8, url[0..slash], ".s3.") orelse 0;
        return try placeOf(a, url[0..bucket_end], url[slash..question]);
    }
};

fn end(i: *Instance, state: State, code: []const u8, message: []const u8) void {
    if (i.state == .terminated) return;
    i.state = state;
    i.reason = code;
    i.message = message;
}

fn matches(want: []const u8, got: []const u8) bool {
    return want.len == 0 or std.mem.eql(u8, want, got);
}

fn contains(items: []const []const u8, one: []const u8) bool {
    for (items) |i| if (std.mem.eql(u8, i, one)) return true;
    return false;
}

const Filter = struct {
    name: []const u8,
    values: []const []const u8,

    fn accepts(x: Filter, i: *const Instance) bool {
        if (std.mem.eql(u8, x.name, "instance-state-name")) return contains(x.values, i.state.text());
        const key = if (std.mem.startsWith(u8, x.name, "tag:")) x.name["tag:".len..] else null;
        for (i.tags) |t| {
            if (key) |k| {
                if (std.mem.eql(u8, t.key, k) and contains(x.values, t.value)) return true;
            } else if (contains(x.values, t.key)) return true;
        }
        return false;
    }
};

const Place = struct { bucket: []const u8, key: []const u8 };

/// The bucket and the key of a path. With no bucket in the host, the bucket
/// is the first segment.
fn placeOf(a: Allocator, bucket: []const u8, path: []const u8) error{OutOfMemory}!Place {
    const key = if (std.mem.startsWith(u8, path, "/")) path[1..] else path;
    if (bucket.len > 0) return .{ .bucket = try a.dupe(u8, bucket), .key = try percent(a, key) };
    const slash = std.mem.indexOfScalar(u8, key, '/') orelse key.len;
    return .{ .bucket = try percent(a, key[0..slash]), .key = try percent(a, key[@min(slash + 1, key.len)..]) };
}

fn percent(a: Allocator, text: []const u8) error{OutOfMemory}![]const u8 {
    return std.Uri.percentDecodeInPlace(try a.dupe(u8, text));
}

/// The decoded pairs of a form body or of a query.
fn formOf(a: Allocator, text: []const u8) error{OutOfMemory}![]const sigv4.Param {
    var out: std.ArrayList(sigv4.Param) = .empty;
    var pairs = std.mem.tokenizeScalar(u8, text, '&');
    while (pairs.next()) |p| {
        const eq = std.mem.indexOfScalar(u8, p, '=') orelse p.len;
        try out.append(a, .{ .name = try percent(a, p[0..eq]), .value = try percent(a, p[@min(eq + 1, p.len)..]) });
    }
    return out.items;
}

fn find(params: []const sigv4.Param, name: []const u8) ?[]const u8 {
    for (params) |p| if (std.mem.eql(u8, p.name, name)) return p.value;
    return null;
}

fn get(params: []const sigv4.Param, name: []const u8) []const u8 {
    return find(params, name) orelse "";
}

/// The values of `NAME.1`, `NAME.2`, and so on.
fn listOf(a: Allocator, params: []const sigv4.Param, name: []const u8) error{OutOfMemory}![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    while (true) {
        const item = try std.fmt.allocPrint(a, "{s}.{d}", .{ name, out.items.len + 1 });
        try out.append(a, find(params, item) orelse return out.items);
    }
}

/// The tags of the specifications of the type `instance`.
fn tagsOf(a: Allocator, params: []const sigv4.Param) error{OutOfMemory}![]const Tag {
    var out: std.ArrayList(Tag) = .empty;
    var n: usize = 1;
    while (true) : (n += 1) {
        const prefix = try std.fmt.allocPrint(a, "TagSpecification.{d}.", .{n});
        const kind = find(params, try std.mem.concat(a, u8, &.{ prefix, "ResourceType" })) orelse return out.items;
        if (!std.mem.eql(u8, kind, "instance")) continue;
        var m: usize = 1;
        while (true) : (m += 1) {
            const key = find(params, try std.fmt.allocPrint(a, "{s}Tag.{d}.Key", .{ prefix, m })) orelse break;
            const value = get(params, try std.fmt.allocPrint(a, "{s}Tag.{d}.Value", .{ prefix, m }));
            try out.append(a, .{ .key = key, .value = value });
        }
    }
}

/// `YYYY-MM-DDTHH:MM:SS.000Z`, the form of the times of EC2.
fn timeText(a: Allocator, secs: i64) error{OutOfMemory}![]const u8 {
    const iso = try (pq.Time{ .secs = secs }).write(a, .iso);
    return std.mem.concat(a, u8, &.{ iso[0 .. iso.len - 1], ".000Z" });
}

const Xml = struct {
    a: Allocator,
    out: std.ArrayList(u8) = .empty,

    fn open(x: *Xml, name: []const u8) error{OutOfMemory}!void {
        try x.out.print(x.a, "<{s}>", .{name});
    }

    fn close(x: *Xml, name: []const u8) error{OutOfMemory}!void {
        try x.out.print(x.a, "</{s}>", .{name});
    }

    fn leaf(x: *Xml, name: []const u8, text: []const u8) error{OutOfMemory}!void {
        try x.open(name);
        try appendText(x.a, &x.out, text);
        try x.close(name);
    }

    fn done(x: *Xml, action: []const u8) error{OutOfMemory}!wire.Answer {
        try x.out.print(x.a, "</{s}Response>", .{action});
        return .{ .status = 200, .headers = &.{}, .body = x.out.items };
    }

    fn state(x: *Xml, name: []const u8, s: State) error{OutOfMemory}!void {
        try x.out.print(x.a, "<{s}><code>{d}</code><name>{s}</name></{s}>", .{ name, s.code(), s.text(), name });
    }

    fn instance(x: *Xml, i: *const Instance) error{OutOfMemory}!void {
        try x.open("item");
        try x.leaf("instanceId", i.id);
        try x.leaf("imageId", i.image);
        try x.state("instanceState", i.state);
        try x.leaf("instanceType", i.itype);
        try x.open("placement");
        try x.leaf("availabilityZone", i.zone);
        try x.close("placement");
        try x.leaf("launchTime", try timeText(x.a, i.launched));
        try x.leaf("privateIpAddress", i.private_ip);
        if (i.state == .running) try x.leaf("ipAddress", i.public_ip);
        if (i.spot) try x.leaf("instanceLifecycle", "spot");
        if (i.reason.len > 0) {
            try x.open("stateReason");
            try x.leaf("code", i.reason);
            try x.leaf("message", i.message);
            try x.close("stateReason");
        }
        try x.open("tagSet");
        for (i.tags) |t| {
            try x.open("item");
            try x.leaf("key", t.key);
            try x.leaf("value", t.value);
            try x.close("item");
        }
        try x.close("tagSet");
        try x.close("item");
    }
};
