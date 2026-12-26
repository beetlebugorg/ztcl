//! Random tables and random answers for the protocols, from a fixed seed.
//!
//! Each round changes a few bytes of a fixture. A changed table gives a
//! table or `error.BadTable`, and each table that loads makes requests and
//! reads answers. A changed answer gives a value or an error. The tests
//! show that no input ends the program or loses memory.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const testing = std.testing;
const json = @import("proto_json.zig");
const pq = @import("proto_query.zig");
const restxml = @import("proto_restxml.zig");
const table = @import("table.zig");
const val = @import("val.zig");
const wire = @import("wire.zig");
const of = val.of;

const tables = [_][]const u8{
    @embedFile("testdata/svc-json.tbl"),
    @embedFile("testdata/svc-s3.tbl"),
    @embedFile("testdata/svc-restjson.tbl"),
};

fn mutate(r: std.Random, text: []u8) void {
    for (0..r.uintLessThan(usize, 4) + 1) |_| {
        const byte = if (r.boolean()) text[r.uintLessThan(usize, text.len)] else r.int(u8);
        text[r.uintLessThan(usize, text.len)] = byte;
    }
}

test "random tables" {
    var prng = std.Random.DefaultPrng.init(42);
    const r = prng.random();
    const inputs = [_]val.Val{
        of(.{ .FunctionName = "f", .Payload = "x" }),
        of(.{ .Bucket = "b", .Key = "k", .Metadata = .{ .a = "b" }, .Tagging = .{ .TagSet = .{.{ .Key = "k", .Value = "v" }} } }),
        of(.{ .Path = "p", .Labels = .{"a"}, .Tags = .{ .k = "v" } }),
        of(.{ .Name = "n", .Ids = .{"1"}, .Tags = .{ .a = "b" } }),
    };
    const answers = [_][]const u8{ "{\"Value\":\"v\",\"Ids\":[\"a\"]}", "<R><Contents><Key>k</Key></Contents></R>", "" };
    for (0..3_000) |n| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const text = try a.dupe(u8, tables[n % tables.len]);
        mutate(r, text);
        const cut = if (r.uintLessThan(u8, 8) == 0) r.uintLessThan(usize, text.len) else text.len;
        var fault: table.Diag = .{};
        const t = table.load(a, text[0..cut], &fault) catch |err| {
            try testing.expectEqual(error.BadTable, err);
            try testing.expect(fault.what.len > 0 and fault.line > 0);
            continue;
        };
        for (t.ops) |*op| {
            var diag: pq.Diag = .{};
            for (inputs) |input| {
                _ = json.encode(a, &t, op, input, &diag) catch {};
                _ = restxml.encode(a, &t, op, input, &diag) catch {};
                _ = pq.encode(a, &t, op, input, &diag) catch {};
            }
            for (answers) |body| {
                const ans: wire.Answer = .{ .status = 200, .headers = &.{.{ .name = "ETag", .value = "1" }}, .body = body };
                _ = json.decode(a, &t, op, ans) catch {};
                _ = restxml.decode(a, &t, op, ans) catch {};
            }
        }
    }
}

test "random answers" {
    var prng = std.Random.DefaultPrng.init(7);
    const r = prng.random();
    const seeds = [_][]const u8{
        "{\"Value\":\"v\\u00e9\",\"Raw\":\"aGk=\",\"When\":1.5,\"Ids\":[\"p\",null]}",
        "<R><IsTruncated>x</IsTruncated><Contents><Key>&#65;</Key><Size>1</Size></Contents></R>",
        "<Error><Code>a</Code></Error>",
        "{\"__type\":\"a#b\",\"message\":\"m\"}",
    };
    for (0..6_000) |n| {
        var f = try pq.Fixture.init(testing.allocator, tables[n % 2]);
        defer f.deinit();
        const a = f.arena.allocator();
        const body = try a.dupe(u8, seeds[n % seeds.len]);
        mutate(r, body);
        const ans: wire.Answer = .{ .status = 400, .headers = &.{}, .body = body[0..r.uintAtMost(usize, body.len)] };
        for (f.t.ops) |*op| {
            _ = json.decode(a, &f.t, op, ans) catch {};
            _ = restxml.decode(a, &f.t, op, ans) catch {};
        }
        _ = try json.decodeError(a, ans);
        _ = try restxml.decodeError(a, ans);
        _ = try pq.decodeError(a, 400, ans.body);
    }
}
