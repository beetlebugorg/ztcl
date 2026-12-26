//! The waiters, the pages, and the lists of a service, from its table.
//!
//! `wait` calls the operation of a waiter until an acceptor gives a state.
//! An acceptor compares the status, the error code, or the values at a path
//! such as `Reservations[].Instances[].State.Name`. `pages` calls an
//! operation again with the token of each answer and joins the lists. Both
//! make a call and a pause through a `Caller`, so they have no network and
//! no clock. `operations` and `help` only read the table.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;
const pq = @import("proto_query.zig");
const table = @import("table.zig");
const val = @import("val.zig");

/// The end of one call: the value of a 2xx answer, or the error of the
/// service.
pub const Outcome = struct {
    status: u16,
    result: union(enum) { ok: val.Val, api: pq.ApiError },
};

/// How `wait` and `pages` make a call. An error of `call`, such as an
/// operation that the policy does not permit, ends them.
pub const Caller = struct {
    ctx: *anyopaque,
    call: *const fn (ctx: *anyopaque, op: *const table.Op, input: val.Val) anyerror!Outcome,
    /// Unix seconds.
    now: *const fn (ctx: *anyopaque) i64,
    sleep_ms: *const fn (ctx: *anyopaque, ms: u32) anyerror!void,
};

pub const Waited = union(enum) {
    /// The value of the last answer. It is empty when the state came from an
    /// error, as for a waiter that waits until a thing is absent.
    success: val.Val,
    failure,
    /// The count of the tries.
    gave_up: u32,
    /// An error of the service that no acceptor has.
    api: Outcome,
};

/// Waits for `w`. `timeout_s` is the most seconds in total. The default
/// is the pause times the tries of the waiter. `a` must be an arena.
pub fn wait(a: Allocator, w: *const table.Waiter, op: *const table.Op, input: val.Val, timeout_s: ?u32, caller: Caller) !Waited {
    const limit: u64 = timeout_s orelse @as(u64, w.delay) * w.max;
    const start = caller.now(caller.ctx);
    var slept: u64 = 0;
    for (1..@as(u64, w.max) + 1) |tries| {
        const got = try caller.call(caller.ctx, op, input);
        const state = for (w.acceptors) |*x| {
            if (try accepts(a, x, got)) break x.state;
        } else if (got.result == .api) return .{ .api = got } else "retry";
        if (std.mem.eql(u8, state, "success"))
            return .{ .success = if (got.result == .ok) got.result.ok else .{ .map = &.{} } };
        if (std.mem.eql(u8, state, "failure")) return .failure;

        const last = tries == w.max;
        // The clock counts the time of the calls too. The pauses are the
        // least time, for a clock that does not move.
        const clock: u64 = @intCast(@max(0, caller.now(caller.ctx) -| start));
        const late = @max(clock, slept) + w.delay > limit;
        if (last or late) return .{ .gave_up = @intCast(tries) };
        try caller.sleep_ms(caller.ctx, w.delay *| 1000);
        slept += w.delay;
    }
    return .{ .gave_up = 0 };
}

fn accepts(a: Allocator, x: *const table.Acceptor, got: Outcome) error{OutOfMemory}!bool {
    if (std.mem.eql(u8, x.matcher, "status")) {
        var buf: [5]u8 = undefined;
        return std.mem.eql(u8, x.expected, std.fmt.bufPrint(&buf, "{d}", .{got.status}) catch unreachable);
    }
    const answer = switch (got.result) {
        .ok => |v| v,
        .api => |e| return std.mem.eql(u8, x.matcher, "error") and std.mem.eql(u8, x.expected, e.code),
    };
    const all = std.mem.eql(u8, x.matcher, "pathAll");
    if (!all and !std.mem.eql(u8, x.matcher, "pathAny") and !std.mem.eql(u8, x.matcher, "path")) return false;
    const found = try at(a, answer, x.argument);
    // `pathAll` ends at the first value that differs, and the others end at
    // the first value that is equal.
    for (found) |v| if (equals(v, x.expected) != all) return !all;
    return all and found.len > 0;
}

/// A text equals the expected text, or both are booleans of the same truth.
fn equals(v: val.Val, expected: []const u8) bool {
    if (v != .str) return false;
    if (std.mem.eql(u8, v.str, expected)) return true;
    const x = truth(v.str) orelse return false;
    const y = truth(expected) orelse return false;
    return x == y;
}

fn truth(text: []const u8) ?bool {
    if (std.mem.eql(u8, text, "true") or std.mem.eql(u8, text, "1")) return true;
    if (std.mem.eql(u8, text, "false") or std.mem.eql(u8, text, "0")) return false;
    return null;
}

/// The values at a path. A part `NAME` takes a member of each current value,
/// and `NAME[]` takes each item of the list in that member. A member that is
/// absent gives no value.
pub fn at(a: Allocator, v: val.Val, path: []const u8) error{OutOfMemory}![]const val.Val {
    var current: []const val.Val = try a.dupe(val.Val, &.{v});
    var parts = std.mem.splitScalar(u8, path, '.');
    while (parts.next()) |part| {
        const each = std.mem.endsWith(u8, part, "[]");
        const name = if (each) part[0 .. part.len - 2] else part;
        var next: std.ArrayList(val.Val) = .empty;
        for (current) |x| {
            const child = val.get(x, name) orelse continue;
            if (!each) try next.append(a, child) else if (child == .list) try next.appendSlice(a, child.list);
        }
        current = next.items;
    }
    return current;
}

pub const max_pages = 100;

pub const Paged = union(enum) {
    ok: val.Val,
    /// The answers have more than `max_pages` pages.
    too_many,
    api: Outcome,
};

/// Calls an operation until an answer has no token. The result is the last
/// answer with the lists of each page in one list, and with no token. `a`
/// must be an arena.
pub fn pages(a: Allocator, page: *const table.Page, op: *const table.Op, input: val.Val, caller: Caller) !Paged {
    const lists = try a.alloc(std.ArrayList(val.Val), page.results.len);
    @memset(lists, .empty);
    var next = input;
    for (0..max_pages) |_| {
        const got = try caller.call(caller.ctx, op, next);
        const answer = switch (got.result) {
            .ok => |v| v,
            .api => return .{ .api = got },
        };
        for (lists, page.results) |*list, name| {
            const v = val.get(answer, name) orelse continue;
            if (v == .list) try list.appendSlice(a, v.list);
        }
        const token = val.get(answer, page.out) orelse val.Val{ .str = "" };
        if (token != .str or token.str.len == 0) {
            var last = try with(a, answer, page.out, null);
            for (lists, page.results) |list, name| {
                if (list.items.len > 0) last = try with(a, last, name, .{ .list = list.items });
            }
            return .{ .ok = last };
        }
        next = try with(a, input, page.in, token);
    }
    return .too_many;
}

/// A copy of the map `v` with the value of `key`, or without the key.
fn with(a: Allocator, v: val.Val, key: []const u8, new: ?val.Val) error{OutOfMemory}!val.Val {
    var out: std.ArrayList(val.Pair) = .empty;
    var place: ?usize = null;
    if (v == .map) for (v.map) |p| {
        if (std.mem.eql(u8, p.key, key)) place = out.items.len else try out.append(a, p);
    };
    if (new) |x| try out.insert(a, place orelse out.items.len, .{ .key = key, .val = x });
    return .{ .map = out.items };
}

/// The names of the operations of a table, in order.
pub fn operations(a: Allocator, t: *const table.Table) error{OutOfMemory}!val.Val {
    const out = try a.alloc(val.Val, t.ops.len);
    for (out, t.ops) |*v, op| v.* = .{ .str = op.name };
    return .{ .list = out };
}

/// The members of an operation: a map with `input` and `output`. Each has a
/// list of words for each member: the kind, then the kind of the items of a
/// list, the kind of the values of a map, or the name of a structure, and
/// then `required`.
pub fn help(a: Allocator, t: *const table.Table, op: *const table.Op) error{OutOfMemory}!val.Val {
    const out = try a.alloc(val.Pair, 2);
    for (out, [_][]const u8{ "input", "output" }, [_]?u32{ op.in, op.out }) |*side, name, shape| {
        const s = pq.structOf(t, shape);
        const members = try a.alloc(val.Pair, s.members.len);
        for (members, s.members) |*p, *m| {
            const kind = t.shape(m.shape);
            var words: std.ArrayList(val.Val) = .empty;
            try words.append(a, .{ .str = @tagName(kind.kind) });
            switch (kind.kind) {
                .list => try words.append(a, .{ .str = @tagName(t.shape(kind.item).kind) }),
                .map => try words.append(a, .{ .str = @tagName(t.shape(kind.value).kind) }),
                .structure => try words.append(a, .{ .str = kind.name }),
                else => {},
            }
            if (m.req) try words.append(a, .{ .str = "required" });
            p.* = .{ .key = m.name, .val = .{ .list = words.items } };
        }
        side.* = .{ .key = name, .val = .{ .map = members } };
    }
    return .{ .map = out };
}

const testing = std.testing;
const of = val.of;
const fixture = @embedFile("testdata/ec2-fixture.tbl");

/// A caller with a list of answers. It gives the last one again.
const Script = struct {
    answers: []const Outcome,
    inputs: std.ArrayList(val.Val) = .empty,
    slept_ms: u64 = 0,
    /// The seconds of each call on the clock.
    slow: i64 = 0,
    f: pq.Fixture,

    fn init(answers: []const Outcome) !Script {
        return .{ .answers = answers, .f = try pq.Fixture.init(testing.allocator, fixture) };
    }

    fn deinit(s: *Script) void {
        s.f.deinit();
    }

    fn call(ctx: *anyopaque, _: *const table.Op, input: val.Val) anyerror!Outcome {
        const s: *Script = @ptrCast(@alignCast(ctx));
        if (s.answers.len == 0) return error.Denied;
        try s.inputs.append(s.f.arena.allocator(), input);
        return s.answers[@min(s.inputs.items.len, s.answers.len) - 1];
    }

    fn now(ctx: *anyopaque) i64 {
        const s: *Script = @ptrCast(@alignCast(ctx));
        return 1_796_299_200 + s.slow * @as(i64, @intCast(s.inputs.items.len));
    }

    fn sleep(ctx: *anyopaque, ms: u32) anyerror!void {
        const s: *Script = @ptrCast(@alignCast(ctx));
        s.slept_ms += ms;
    }

    fn caller(s: *Script) Caller {
        return .{ .ctx = s, .call = call, .now = now, .sleep_ms = sleep };
    }

    fn run(s: *Script, name: []const u8, timeout_s: ?u32) !Waited {
        const w = s.f.t.waiter(name).?;
        return wait(s.f.arena.allocator(), w, s.f.t.op(w.op).?, of(.{ .InstanceIds = .{"i-1"} }), timeout_s, s.caller());
    }

    fn list(s: *Script, input: val.Val) !Paged {
        const p = s.f.t.page("DescribeInstances").?;
        return pages(s.f.arena.allocator(), p, s.f.t.op(p.op).?, input, s.caller());
    }
};

fn ok(v: val.Val) Outcome {
    return .{ .status = 200, .result = .{ .ok = v } };
}

fn hosts(comptime state: []const u8) Outcome {
    return ok(of(.{ .Reservations = .{.{ .Instances = .{.{ .State = .{ .Name = state } }} }} }));
}

fn failed(status: u16, code: []const u8) Outcome {
    return .{ .status = status, .result = .{ .api = .{ .code = code, .message = "", .request_id = "" } } };
}

test "a waiter that succeeds" {
    var s = try Script.init(&.{ hosts("pending"), hosts("running") });
    defer s.deinit();
    const got = try s.run("InstanceRunning", null);
    try testing.expect(val.eql(hosts("running").result.ok, got.success));
    try testing.expectEqual(2, s.inputs.items.len);
    try testing.expectEqual(15_000, s.slept_ms);
    try testing.expect(val.eql(of(.{ .InstanceIds = .{"i-1"} }), s.inputs.items[1]));

    var retry = try Script.init(&.{ failed(400, "InvalidInstanceID.NotFound"), hosts("running") });
    defer retry.deinit();
    try testing.expect(try retry.run("InstanceRunning", null) == .success);
    try testing.expectEqual(2, retry.inputs.items.len);

    // The status 200 with another state is a retry.
    var ended = try Script.init(&.{ hosts("running"), hosts("terminated") });
    defer ended.deinit();
    try testing.expect(try ended.run("InstanceTerminated", null) == .success);
    try testing.expectEqual(2, ended.inputs.items.len);
}

test "a waiter that fails" {
    var s = try Script.init(&.{ hosts("pending"), hosts("terminated") });
    defer s.deinit();
    try testing.expect(try s.run("InstanceRunning", null) == .failure);

    var api = try Script.init(&.{failed(403, "UnauthorizedOperation")});
    defer api.deinit();
    const got = try api.run("InstanceRunning", null);
    try testing.expectEqualStrings("UnauthorizedOperation", got.api.result.api.code);
    try testing.expectEqual(1, api.inputs.items.len);

    var denied = try Script.init(&.{});
    defer denied.deinit();
    try testing.expectError(error.Denied, denied.run("InstanceRunning", null));
}

test "a waiter that gives up" {
    const Case = struct { ?u32, i64, u32 };
    const cases = [_]Case{
        .{ null, 0, 40 },  .{ 30, 0, 3 },      .{ 29, 0, 2 },
        .{ 0, 0, 1 },      .{ 10_000, 0, 40 },
        // Each call takes 20 s: 20 + 15 is more than 30.
        .{ 30, 20, 1 },
        // The default limit is 600 s: 30 tries of 20 s, and no pause is left.
        .{ null, 20, 30 },
    };
    for (cases) |c| {
        var s = try Script.init(&.{hosts("pending")});
        defer s.deinit();
        s.slow = c[1];
        const got = try s.run("InstanceRunning", c[0]);
        try testing.expectEqual(c[2], got.gave_up);
        try testing.expectEqual(c[2], s.inputs.items.len);
        try testing.expectEqual(15_000 * (c[2] - 1), s.slept_ms);
    }
}

test "the values at a path, and the matchers" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const v = of(.{ .Reservations = .{
        .{ .Instances = .{.{ .State = .{ .Name = "a" } }} },
        .{ .Instances = .{ .{ .State = .{ .Name = "b" } }, .{ .State = .{ .Name = "c" } }, .{ .X = "1" } } },
        .{ .Y = "1" },
    }, .On = "true", .Name = "a" });
    const deep = "Reservations[].Instances[].State.Name";
    try testing.expect(val.eql(of(.{ "a", "b", "c" }), .{ .list = try at(a, v, deep) }));
    try testing.expectEqual(0, (try at(a, v, "Name[].X")).len);
    try testing.expectEqual(0, (try at(a, v, "Reservations.Instances")).len);

    const Case = struct { []const u8, []const u8, []const u8, bool };
    const cases = [_]Case{
        .{ "path", "Name", "a", true },         .{ "path", "Name", "b", false },
        .{ "path", "On", "1", true },           .{ "path", "On", "0", false },
        .{ "path", "On", "yes", false },        .{ "path", "None", "a", false },
        .{ "pathAny", deep, "c", true },        .{ "pathAny", deep, "d", false },
        .{ "pathAll", deep, "a", false },       .{ "pathAll", "Name", "a", true },
        .{ "pathAll", "None[].X", "a", false }, .{ "status", "", "200", true },
        .{ "status", "", "404", false },        .{ "error", "", "a", false },
        .{ "other", "Name", "a", false },
    };
    for (cases) |c| {
        const x: table.Acceptor = .{ .state = "success", .matcher = c[0], .argument = c[1], .expected = c[2] };
        try testing.expectEqual(c[3], try accepts(a, &x, ok(v)));
    }
    const absent: table.Waiter = .{ .name = "", .op = "", .delay = 1, .max = 1, .acceptors = &.{
        .{ .state = "success", .matcher = "status", .argument = "", .expected = "404" },
    } };
    var s = try Script.init(&.{failed(404, "NotFound")});
    defer s.deinit();
    const got = try wait(a, &absent, &s.f.t.ops[0], of(.{}), null, s.caller());
    try testing.expect(val.eql(of(.{}), got.success));
}

test "the pages of a list" {
    const one = of(.{ .Reservations = .{ .{ .Id = "1" }, .{ .Id = "2" } }, .NextToken = "t1" });
    const two = of(.{ .Reservations = .{.{ .Id = "3" }}, .NextToken = "t2" });
    const three = of(.{ .Reservations = .{.{ .Id = "4" }}, .Other = "x" });
    var s = try Script.init(&.{ ok(one), ok(two), ok(three) });
    defer s.deinit();
    const got = try s.list(of(.{ .MaxResults = "5" }));
    try testing.expect(val.eql(
        of(.{ .Reservations = .{ .{ .Id = "1" }, .{ .Id = "2" }, .{ .Id = "3" }, .{ .Id = "4" } }, .Other = "x" }),
        got.ok,
    ));
    try testing.expectEqual(3, s.inputs.items.len);
    try testing.expect(val.eql(of(.{ .MaxResults = "5" }), s.inputs.items[0]));
    try testing.expect(val.eql(of(.{ .MaxResults = "5", .NextToken = "t1" }), s.inputs.items[1]));
    try testing.expect(val.eql(of(.{ .MaxResults = "5", .NextToken = "t2" }), s.inputs.items[2]));

    // The last page can have no list, and a token can be empty.
    var last = try Script.init(&.{ ok(two), ok(of(.{ .NextToken = "" })) });
    defer last.deinit();
    const joined = try last.list(of(.{ .NextToken = "t0" }));
    try testing.expect(val.eql(of(.{ .Reservations = .{.{ .Id = "3" }} }), joined.ok));
    try testing.expect(val.eql(of(.{ .NextToken = "t2" }), last.inputs.items[1]));

    const none = of(.{ .Reservations = val.Val{ .list = &.{} } });
    var empty = try Script.init(&.{ok(none)});
    defer empty.deinit();
    try testing.expect(val.eql(none, (try empty.list(of(.{}))).ok));
}

test "the pages of two lists" {
    const one = of(.{ .Contents = .{.{ .Key = "a" }}, .CommonPrefixes = .{"x/"}, .Next = "t" });
    const two = of(.{ .Contents = .{.{ .Key = "b" }}, .KeyCount = "1" });
    var s = try Script.init(&.{ ok(one), ok(two) });
    defer s.deinit();
    const page: table.Page = .{ .op = "", .in = "Token", .out = "Next", .limit = "", .results = &.{ "Contents", "CommonPrefixes" } };
    const got = try pages(s.f.arena.allocator(), &page, &s.f.t.ops[0], of(.{}), s.caller());
    try testing.expect(val.eql(
        of(.{ .Contents = .{ .{ .Key = "a" }, .{ .Key = "b" } }, .KeyCount = "1", .CommonPrefixes = .{"x/"} }),
        got.ok,
    ));
}

test "too many pages, and an error on a page" {
    const page = ok(of(.{ .NextToken = "t" }));
    var s = try Script.init(&.{page});
    defer s.deinit();
    try testing.expect(try s.list(of(.{})) == .too_many);
    try testing.expectEqual(max_pages, s.inputs.items.len);
    var api = try Script.init(&.{ page, failed(400, "InvalidParameterValue") });
    defer api.deinit();
    try testing.expectEqual(400, (try api.list(of(.{}))).api.status);
}

test "the lists of operations and members" {
    var f = try pq.Fixture.init(testing.allocator, fixture);
    defer f.deinit();
    const a = f.arena.allocator();
    try testing.expect(val.eql(of(.{ "DescribeInstances", "TerminateInstances" }), try operations(a, &f.t)));
    try testing.expect(val.eql(of(.{
        .input = .{ .InstanceIds = .{ "list", "string", "required" }, .DryRun = .{"boolean"} },
        .output = .{ .TerminatingInstances = .{ "list", "structure" } },
    }), try help(a, &f.t, f.t.op("TerminateInstances").?)));

    var q = try pq.Fixture.init(testing.allocator, "ztcl-cloud-table 1\nprovider aws\n" ++
        "service s protocol=query version=1 prefix=s sign=v4 signname=s target=- json=- xmlns=-\n" ++
        "op X POST / in=S out=- wrap=-\nshape M map T T\nshape S structure\nm A M\nm B S req\nshape T string\n");
    defer q.deinit();
    try testing.expect(val.eql(of(.{
        .input = .{ .A = .{ "map", "string" }, .B = .{ "structure", "S", "required" } },
        .output = .{},
    }), try help(q.arena.allocator(), &q.t, q.t.op("X").?)));
}

fn allSteps(gpa: Allocator) !void {
    var f = try pq.Fixture.init(gpa, fixture);
    defer f.deinit();
    const a = f.arena.allocator();
    _ = try operations(a, &f.t);
    _ = try help(a, &f.t, f.t.op("TerminateInstances").?);
    _ = try at(a, hosts("a").result.ok, "Reservations[].Instances[].State.Name");
    _ = try with(a, of(.{ .a = "1" }), "b", .{ .str = "2" });
}

test "every allocation failure" {
    try testing.checkAllAllocationFailures(testing.allocator, allSteps, .{});
}
