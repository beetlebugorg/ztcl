//! The reader of a cloud table of the format `ztcl-cloud-table 1`.
//!
//! The text has one record on each line (docs/dev/cloud-table.md). The
//! reader splits each line at single spaces, decodes `%XX` in each
//! value, and appends the record to the lists of ops, shapes, pages,
//! and waiters. It checks at each record that the names of a list grow
//! in byte order, so the lookups use binary search. A shape name in a
//! record is kept with its line, and resolved to the index of its shape
//! after the whole text is read. An `m` record goes to the last
//! structure, and an `a` record to the last waiter. All memory comes
//! from the arena of the caller. The reader has nothing that only one
//! provider has.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Kind = enum { structure, list, map, string, integer, long, boolean, double, float, timestamp, blob };
pub const Loc = enum { body, header, headers, querystring, uri, statusCode };
pub const Member = struct { name: []const u8, shape: u32, in: []const u8, out: []const u8, loc: Loc, req: bool, flat: bool, attr: bool };
pub const Shape = struct {
    name: []const u8,
    kind: Kind,
    members: []const Member = &.{},
    payload: []const u8 = "",
    item: u32 = 0,
    item_name: []const u8 = "",
    key: u32 = 0,
    value: u32 = 0,
    key_name: []const u8 = "",
    value_name: []const u8 = "",
    flat: bool = false,
    ts: []const u8 = "",
};
pub const Op = struct { name: []const u8, method: []const u8, uri: []const u8, in: ?u32, out: ?u32, wrap: []const u8, root: []const u8 };
pub const Page = struct { op: []const u8, in: []const u8, out: []const u8, limit: []const u8, result: []const u8 };
pub const Acceptor = struct { state: []const u8, matcher: []const u8, argument: []const u8, expected: []const u8 };
pub const Waiter = struct { name: []const u8, op: []const u8, delay: u32, max: u32, acceptors: []const Acceptor };
pub const Service = struct { provider: []const u8, name: []const u8, protocol: []const u8, version: []const u8, prefix: []const u8, sign: []const u8, signname: []const u8, target: []const u8, json: []const u8, xmlns: []const u8 };

fn byName(comptime T: type, comptime fname: []const u8) fn ([]const u8, T) std.math.Order {
    return struct {
        fn cmp(key: []const u8, item: T) std.math.Order {
            return std.mem.order(u8, key, @field(item, fname));
        }
    }.cmp;
}

pub const Table = struct {
    service: Service,
    ops: []const Op,
    shapes: []const Shape,
    pages: []const Page,
    waiters: []const Waiter,

    pub fn op(t: *const Table, name: []const u8) ?*const Op {
        const i = std.sort.binarySearch(Op, t.ops, name, byName(Op, "name")) orelse return null;
        return &t.ops[i];
    }
    pub fn shape(t: *const Table, i: u32) *const Shape {
        return &t.shapes[i];
    }
    pub fn shapeNamed(t: *const Table, name: []const u8) ?u32 {
        const i = std.sort.binarySearch(Shape, t.shapes, name, byName(Shape, "name")) orelse return null;
        return @intCast(i);
    }
    pub fn page(t: *const Table, op_name: []const u8) ?*const Page {
        const i = std.sort.binarySearch(Page, t.pages, op_name, byName(Page, "op")) orelse return null;
        return &t.pages[i];
    }
    pub fn waiter(t: *const Table, name: []const u8) ?*const Waiter {
        const i = std.sort.binarySearch(Waiter, t.waiters, name, byName(Waiter, "name")) orelse return null;
        return &t.waiters[i];
    }
};

pub const Diag = struct { line: u32 = 0, what: []const u8 = "" };

pub const max_shapes = 100_000;
pub const max_ops = 10_000;
pub const max_text = 64 << 20;

const Bad = error{ OutOfMemory, BadTable };

/// A shape name waiting for its index. The lists grow while the text
/// is read, so a ref names its slot by index.
const Ref = struct {
    name: []const u8,
    line: u32,
    index: usize,
    slot: enum { item, key, value, member, op_in, op_out },
};
/// The members of a structure, as a range of `Reader.members`.
const Range = struct { shape: usize, start: usize, end: usize };

const Reader = struct {
    arena: Allocator,
    diag: *Diag,
    line: u32 = 0,
    ops: std.ArrayList(Op) = .empty,
    op_lines: std.ArrayList(u32) = .empty,
    shapes: std.ArrayList(Shape) = .empty,
    members: std.ArrayList(Member) = .empty,
    pages: std.ArrayList(Page) = .empty,
    waiters: std.ArrayList(Waiter) = .empty,
    acceptors: std.ArrayList(Acceptor) = .empty,
    refs: std.ArrayList(Ref) = .empty,
    ranges: std.ArrayList(Range) = .empty,
    /// The open structure: its index in `shapes` and its first member.
    open_struct: ?usize = null,
    open_member: usize = 0,
    open_waiter: ?usize = null,
    open_acceptor: usize = 0,

    fn fail(r: *Reader, what: []const u8) Bad {
        r.diag.* = .{ .line = r.line, .what = what };
        return error.BadTable;
    }

    /// Decodes `%XX` in a value; `-` alone is the empty string.
    fn value(r: *Reader, raw: []const u8) Bad![]const u8 {
        if (std.mem.eql(u8, raw, "-")) return "";
        return r.decode(raw);
    }

    fn decode(r: *Reader, raw: []const u8) Bad![]const u8 {
        if (std.mem.indexOfScalar(u8, raw, '%') == null) return raw;
        const out = try r.arena.alloc(u8, raw.len);
        var n: usize = 0;
        var i: usize = 0;
        while (i < raw.len) : (n += 1) {
            if (raw[i] != '%') {
                out[n] = raw[i];
                i += 1;
                continue;
            }
            if (i + 3 > raw.len) return r.fail("bad escape");
            const hi = std.fmt.charToDigit(raw[i + 1], 16) catch return r.fail("bad escape");
            const lo = std.fmt.charToDigit(raw[i + 2], 16) catch return r.fail("bad escape");
            out[n] = hi * 16 + lo;
            i += 3;
        }
        return out[0..n];
    }

    /// Checks that `name` comes after `prev` in byte order.
    fn order(r: *Reader, prev: ?[]const u8, name: []const u8) Bad!void {
        const p = prev orelse return;
        switch (std.mem.order(u8, p, name)) {
            .lt => {},
            .eq => return r.fail("duplicate name"),
            .gt => return r.fail("not sorted"),
        }
    }

    fn number(r: *Reader, raw: []const u8) Bad!u32 {
        if (raw.len == 0) return r.fail("bad number");
        for (raw) |c| if (c < '0' or c > '9') return r.fail("bad number");
        return std.fmt.parseInt(u32, raw, 10) catch r.fail("bad number");
    }

    fn closeStruct(r: *Reader) Bad!void {
        const s = r.open_struct orelse return;
        try r.ranges.append(r.arena, .{ .shape = s, .start = r.open_member, .end = r.members.items.len });
        r.open_struct = null;
    }

    fn closeWaiter(r: *Reader) Bad!void {
        const w = r.open_waiter orelse return;
        r.waiters.items[w].acceptors = try r.arena.dupe(Acceptor, r.acceptors.items[r.open_acceptor..]);
        r.open_waiter = null;
    }
};

/// Splits a record into its words. Fields after the positional words are
/// `key=value` or a bare flag.
const Words = struct {
    list: [32][]const u8 = undefined,
    n: usize = 0,
};

fn split(r: *Reader, line: []const u8) Bad!Words {
    var w: Words = .{};
    var it = std.mem.splitScalar(u8, line, ' ');
    while (it.next()) |word| {
        if (w.n == w.list.len) return r.fail("unknown field");
        w.list[w.n] = word;
        w.n += 1;
    }
    return w;
}

/// Gives the positional words of a record: `count` words that hold no
/// `=`, after the record word. A missing word is `unknown record`.
fn positional(r: *Reader, w: *const Words, count: usize) Bad!void {
    if (w.n < 1 + count) return r.fail("unknown record");
    for (w.list[1 .. 1 + count]) |word| {
        if (word.len == 0 or std.mem.indexOfScalar(u8, word, '=') != null) return r.fail("unknown record");
    }
}

fn field(word: []const u8) ?struct { key: []const u8, val: []const u8 } {
    const eq = std.mem.indexOfScalar(u8, word, '=') orelse return null;
    return .{ .key = word[0..eq], .val = word[eq + 1 ..] };
}

pub fn load(arena: Allocator, text: []const u8, diag: *Diag) Bad!Table {
    var r: Reader = .{ .arena = arena, .diag = diag };
    if (text.len > max_text) {
        r.line = 1;
        return r.fail("too large");
    }
    var service: Service = .{ .provider = "", .name = "", .protocol = "", .version = "", .prefix = "", .sign = "", .signname = "", .target = "", .json = "", .xmlns = "" };

    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        // The `\n` at the end of the last line leaves an empty piece.
        if (line.len == 0 and lines.index == null) break;
        r.line += 1;
        if (r.line == 1) {
            if (!std.mem.eql(u8, line, "ztcl-cloud-table 1")) return r.fail("not a table of version 1");
            continue;
        }
        const w = try split(&r, line);
        const rec = w.list[0];
        if (r.line == 2) {
            if (!std.mem.eql(u8, rec, "provider") or w.n != 2) return r.fail("no provider");
            positional(&r, &w, 1) catch return r.fail("no provider");
            service.provider = try r.decode(w.list[1]);
            continue;
        }
        if (r.line == 3) {
            if (!std.mem.eql(u8, rec, "service")) return r.fail("no service");
            positional(&r, &w, 1) catch return r.fail("no service");
            service.name = try r.decode(w.list[1]);
            for (w.list[2..w.n]) |word| {
                const f = field(word) orelse return r.fail("unknown field");
                const v = try r.value(f.val);
                inline for (.{ "protocol", "version", "prefix", "sign", "signname", "target", "json", "xmlns" }) |k| {
                    if (std.mem.eql(u8, f.key, k)) {
                        @field(service, k) = v;
                        break;
                    }
                } else return r.fail("unknown field");
            }
            continue;
        }
        if (std.mem.eql(u8, rec, "op")) {
            try readOp(&r, &w);
        } else if (std.mem.eql(u8, rec, "shape")) {
            try readShape(&r, &w);
        } else if (std.mem.eql(u8, rec, "m")) {
            try readMember(&r, &w);
        } else if (std.mem.eql(u8, rec, "page")) {
            try readPage(&r, &w);
        } else if (std.mem.eql(u8, rec, "wait")) {
            try readWait(&r, &w);
        } else if (std.mem.eql(u8, rec, "a")) {
            try readAcceptor(&r, &w);
        } else return r.fail("unknown record");
    }
    if (r.line < 1) {
        r.line = 1;
        return r.fail("not a table of version 1");
    }
    if (r.line < 2) {
        r.line = 2;
        return r.fail("no provider");
    }
    if (r.line < 3) {
        r.line = 3;
        return r.fail("no service");
    }
    try r.closeStruct();
    try r.closeWaiter();

    var t: Table = .{
        .service = service,
        .ops = r.ops.items,
        .shapes = r.shapes.items,
        .pages = r.pages.items,
        .waiters = r.waiters.items,
    };
    for (r.refs.items) |ref| {
        r.line = ref.line;
        const i = t.shapeNamed(ref.name) orelse return r.fail("unknown shape");
        switch (ref.slot) {
            .item => r.shapes.items[ref.index].item = i,
            .key => r.shapes.items[ref.index].key = i,
            .value => r.shapes.items[ref.index].value = i,
            .member => r.members.items[ref.index].shape = i,
            .op_in, .op_out => {
                if (t.shapes[i].kind != .structure) return r.fail("not a structure");
                if (ref.slot == .op_in) r.ops.items[ref.index].in = i else r.ops.items[ref.index].out = i;
            },
        }
    }
    for (r.ranges.items) |g| r.shapes.items[g.shape].members = r.members.items[g.start..g.end];
    r.line = 0;
    return t;
}

fn readOp(r: *Reader, w: *const Words) Bad!void {
    try positional(r, w, 3);
    const name = try r.decode(w.list[1]);
    try r.order(if (r.ops.items.len > 0) r.ops.items[r.ops.items.len - 1].name else null, name);
    if (r.ops.items.len == max_ops) return r.fail("too large");
    var o: Op = .{ .name = name, .method = try r.decode(w.list[2]), .uri = try r.decode(w.list[3]), .in = null, .out = null, .wrap = "", .root = "" };
    var in_name: ?[]const u8 = null;
    var out_name: ?[]const u8 = null;
    for (w.list[4..w.n]) |word| {
        const f = field(word) orelse return r.fail("unknown field");
        if (std.mem.eql(u8, f.key, "in")) {
            in_name = if (std.mem.eql(u8, f.val, "-")) null else try r.decode(f.val);
        } else if (std.mem.eql(u8, f.key, "out")) {
            out_name = if (std.mem.eql(u8, f.val, "-")) null else try r.decode(f.val);
        } else if (std.mem.eql(u8, f.key, "wrap")) {
            o.wrap = try r.value(f.val);
        } else if (std.mem.eql(u8, f.key, "root")) {
            o.root = try r.value(f.val);
        } else return r.fail("unknown field");
    }
    const at = r.ops.items.len;
    try r.ops.append(r.arena, o);
    if (in_name) |n| try r.refs.append(r.arena, .{ .name = n, .line = r.line, .index = at, .slot = .op_in });
    if (out_name) |n| try r.refs.append(r.arena, .{ .name = n, .line = r.line, .index = at, .slot = .op_out });
}

fn readShape(r: *Reader, w: *const Words) Bad!void {
    try positional(r, w, 2);
    try r.closeStruct();
    const name = try r.decode(w.list[1]);
    try r.order(if (r.shapes.items.len > 0) r.shapes.items[r.shapes.items.len - 1].name else null, name);
    if (r.shapes.items.len == max_shapes) return r.fail("too large");
    const kind = std.meta.stringToEnum(Kind, w.list[2]) orelse return r.fail("unknown field");
    var s: Shape = .{ .name = name, .kind = kind };
    var next: usize = 3;
    var item_name: []const u8 = "";
    var key_name: []const u8 = "";
    var value_name: []const u8 = "";
    switch (kind) {
        .list => {
            try positional(r, w, 3);
            item_name = try r.decode(w.list[3]);
            next = 4;
        },
        .map => {
            try positional(r, w, 4);
            key_name = try r.decode(w.list[3]);
            value_name = try r.decode(w.list[4]);
            next = 5;
        },
        else => {},
    }
    for (w.list[next..w.n]) |word| {
        if (field(word)) |f| {
            const v = try r.value(f.val);
            if (kind == .structure and std.mem.eql(u8, f.key, "payload")) {
                s.payload = v;
            } else if (kind == .list and std.mem.eql(u8, f.key, "m")) {
                s.item_name = v;
            } else if (kind == .map and std.mem.eql(u8, f.key, "k")) {
                s.key_name = v;
            } else if (kind == .map and std.mem.eql(u8, f.key, "v")) {
                s.value_name = v;
            } else if (kind != .structure and kind != .list and kind != .map and std.mem.eql(u8, f.key, "ts")) {
                s.ts = v;
            } else return r.fail("unknown field");
        } else if ((kind == .list or kind == .map) and std.mem.eql(u8, word, "flat")) {
            s.flat = true;
        } else return r.fail("unknown field");
    }
    const at = r.shapes.items.len;
    try r.shapes.append(r.arena, s);
    switch (kind) {
        .structure => {
            r.open_struct = at;
            r.open_member = r.members.items.len;
        },
        .list => try r.refs.append(r.arena, .{ .name = item_name, .line = r.line, .index = at, .slot = .item }),
        .map => {
            try r.refs.append(r.arena, .{ .name = key_name, .line = r.line, .index = at, .slot = .key });
            try r.refs.append(r.arena, .{ .name = value_name, .line = r.line, .index = at, .slot = .value });
        },
        else => {},
    }
}

fn readMember(r: *Reader, w: *const Words) Bad!void {
    try positional(r, w, 2);
    if (r.open_struct == null) return r.fail("member outside a structure");
    const name = try r.decode(w.list[1]);
    const shape_name = try r.decode(w.list[2]);
    var m: Member = .{ .name = name, .shape = 0, .in = name, .out = name, .loc = .body, .req = false, .flat = false, .attr = false };
    for (w.list[3..w.n]) |word| {
        if (field(word)) |f| {
            if (std.mem.eql(u8, f.key, "in")) {
                m.in = try r.value(f.val);
            } else if (std.mem.eql(u8, f.key, "out")) {
                m.out = try r.value(f.val);
            } else if (std.mem.eql(u8, f.key, "loc")) {
                m.loc = std.meta.stringToEnum(Loc, try r.decode(f.val)) orelse return r.fail("unknown field");
            } else return r.fail("unknown field");
        } else if (std.mem.eql(u8, word, "req")) {
            m.req = true;
        } else if (std.mem.eql(u8, word, "flat")) {
            m.flat = true;
        } else if (std.mem.eql(u8, word, "attr")) {
            m.attr = true;
        } else return r.fail("unknown field");
    }
    try r.refs.append(r.arena, .{ .name = shape_name, .line = r.line, .index = r.members.items.len, .slot = .member });
    try r.members.append(r.arena, m);
}

fn readPage(r: *Reader, w: *const Words) Bad!void {
    try positional(r, w, 1);
    const name = try r.decode(w.list[1]);
    try r.order(if (r.pages.items.len > 0) r.pages.items[r.pages.items.len - 1].op else null, name);
    var p: Page = .{ .op = name, .in = "", .out = "", .limit = "", .result = "" };
    for (w.list[2..w.n]) |word| {
        const f = field(word) orelse return r.fail("unknown field");
        const v = try r.value(f.val);
        inline for (.{ "in", "out", "limit", "result" }) |k| {
            if (std.mem.eql(u8, f.key, k)) {
                @field(p, k) = v;
                break;
            }
        } else return r.fail("unknown field");
    }
    try r.pages.append(r.arena, p);
}

fn readWait(r: *Reader, w: *const Words) Bad!void {
    try positional(r, w, 1);
    try r.closeWaiter();
    const name = try r.decode(w.list[1]);
    try r.order(if (r.waiters.items.len > 0) r.waiters.items[r.waiters.items.len - 1].name else null, name);
    var x: Waiter = .{ .name = name, .op = "", .delay = 0, .max = 0, .acceptors = &.{} };
    for (w.list[2..w.n]) |word| {
        const f = field(word) orelse return r.fail("unknown field");
        if (std.mem.eql(u8, f.key, "op")) {
            x.op = try r.value(f.val);
        } else if (std.mem.eql(u8, f.key, "delay")) {
            x.delay = try r.number(f.val);
        } else if (std.mem.eql(u8, f.key, "max")) {
            x.max = try r.number(f.val);
        } else return r.fail("unknown field");
    }
    try r.waiters.append(r.arena, x);
    r.open_waiter = r.waiters.items.len - 1;
    r.open_acceptor = r.acceptors.items.len;
}

fn readAcceptor(r: *Reader, w: *const Words) Bad!void {
    try positional(r, w, 4);
    if (w.n != 5) return r.fail("unknown field");
    if (r.open_waiter == null) return r.fail("unknown record");
    try r.acceptors.append(r.arena, .{
        .state = try r.value(w.list[1]),
        .matcher = try r.value(w.list[2]),
        .argument = try r.value(w.list[3]),
        .expected = try r.value(w.list[4]),
    });
}

const testing = std.testing;
const fixture = @embedFile("testdata/ec2-fixture.tbl");

fn loadFixture(a: Allocator) !void {
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    var d: Diag = .{};
    const t = try load(arena.allocator(), fixture, &d);
    try testing.expectEqualStrings("aws", t.service.provider);
    try testing.expectEqualStrings("ec2", t.service.protocol);
    try testing.expectEqualStrings("", t.service.target);
    try testing.expectEqual(2, t.ops.len);
    try testing.expectEqual(23, t.shapes.len);
    try testing.expectEqual(1, t.pages.len);
    try testing.expectEqual(2, t.waiters.len);
}

test "the fixture loads" {
    try loadFixture(testing.allocator);
}

test "the fixture loads with each allocation failure" {
    try testing.checkAllAllocationFailures(testing.allocator, loadFixture, .{});
}

fn memberOf(t: *const Table, shape_name: []const u8, name: []const u8) !Member {
    const s = t.shape(t.shapeNamed(shape_name) orelse return error.TestUnexpectedResult);
    for (s.members) |m| if (std.mem.eql(u8, m.name, name)) return m;
    return error.TestUnexpectedResult;
}

test "the ops, members, pages, and waiters of the fixture" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var d: Diag = .{};
    const t = try load(arena.allocator(), fixture, &d);

    const di = t.op("DescribeInstances").?;
    try testing.expectEqualStrings("DescribeInstancesRequest", t.shape(di.in.?).name);
    try testing.expectEqualStrings("DescribeInstancesResult", t.shape(di.out.?).name);
    const filters = try memberOf(&t, "DescribeInstancesRequest", "Filters");
    try testing.expectEqualStrings("Filter", filters.in);
    try testing.expectEqualStrings("Filter", filters.out);
    const fl = t.shape(filters.shape);
    try testing.expectEqual(Kind.list, fl.kind);
    try testing.expectEqualStrings("Filter", fl.item_name);
    try testing.expectEqualStrings("Filter", t.shape(fl.item).name);
    try testing.expectEqual(Kind.structure, t.shape(fl.item).kind);

    try testing.expect((try memberOf(&t, "TerminateInstancesRequest", "InstanceIds")).req);
    try testing.expect(!(try memberOf(&t, "TerminateInstancesRequest", "DryRun")).req);
    const mr = try memberOf(&t, "DescribeInstancesRequest", "MaxResults");
    try testing.expectEqualStrings("MaxResults", mr.in);
    try testing.expectEqualStrings("maxResults", mr.out);
    try testing.expectEqual(Kind.integer, t.shape(mr.shape).kind);

    const p = t.page("DescribeInstances").?;
    try testing.expectEqualStrings("NextToken", p.in);
    try testing.expectEqualStrings("MaxResults", p.limit);
    try testing.expectEqualStrings("Reservations", p.result);

    const w = t.waiter("InstanceRunning").?;
    try testing.expectEqual(3, w.acceptors.len);
    try testing.expectEqual(15, w.delay);
    try testing.expectEqualStrings("error", w.acceptors[2].matcher);
    try testing.expectEqualStrings("", w.acceptors[2].argument);
    try testing.expectEqualStrings("InvalidInstanceID.NotFound", w.acceptors[2].expected);
    try testing.expectEqual(2, t.waiter("InstanceTerminated").?.acceptors.len);

    try testing.expect(t.op("Nope") == null);
    try testing.expect(t.shapeNamed("Nope") == null);
    try testing.expect(t.page("Nope") == null);
    try testing.expect(t.waiter("Nope") == null);
    try testing.expectEqualStrings("", di.root);
}

const head = "ztcl-cloud-table 1\nprovider aws\nservice s protocol=json\n";

fn expectBad(text: []const u8, line: u32, what: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var d: Diag = .{};
    try testing.expectError(error.BadTable, load(arena.allocator(), text, &d));
    try testing.expectEqualStrings(what, d.what);
    try testing.expectEqual(line, d.line);
}

test "each error gives its text and its line" {
    try expectBad("ztcl-cloud-table 2\n", 1, "not a table of version 1");
    try expectBad("", 1, "not a table of version 1");
    try expectBad("ztcl-cloud-table 1\nservice s\n", 2, "no provider");
    try expectBad("ztcl-cloud-table 1\nprovider aws\nop A GET /\n", 3, "no service");
    try expectBad("ztcl-cloud-table 1\nprovider aws\n", 3, "no service");
    try expectBad(head ++ "foo A\n", 4, "unknown record");
    try expectBad(head ++ "\n", 4, "unknown record");
    try expectBad(head ++ "op in=X\n", 4, "unknown record");
    try expectBad(head ++ "shape S string foo=1\n", 4, "unknown field");
    try expectBad(head ++ "shape S structure\nm A S bogus\n", 5, "unknown field");
    try expectBad("ztcl-cloud-table 1\nprovider aws\nservice s foo=1\n", 3, "unknown field");
    try expectBad(head ++ "shape S string ts=a%2\n", 4, "bad escape");
    try expectBad(head ++ "shape S string ts=%zz\n", 4, "bad escape");
    try expectBad(head ++ "shape L list Nope\n", 4, "unknown shape");
    try expectBad(head ++ "op A GET / in=Nope out=-\n", 4, "unknown shape");
    try expectBad(head ++ "shape S string\nshape S string\n", 5, "duplicate name");
    try expectBad(head ++ "op A GET /\nop A GET /\n", 5, "duplicate name");
    try expectBad(head ++ "page A\npage A\n", 5, "duplicate name");
    try expectBad(head ++ "wait A op=X delay=1 max=1\nwait A op=X delay=1 max=1\n", 5, "duplicate name");
    try expectBad(head ++ "shape T string\nshape S string\n", 5, "not sorted");
    try expectBad(head ++ "shape S string\nm A S\n", 5, "member outside a structure");
    try expectBad(head ++ "m A S\n", 4, "member outside a structure");
    try expectBad(head ++ "wait A op=X delay=x max=1\n", 4, "bad number");
    try expectBad(head ++ "wait A op=X delay=1 max=4294967296\n", 4, "bad number");
    try expectBad(head ++ "wait A op=X delay=+1 max=1\n", 4, "bad number");
    try expectBad(head ++ "op A GET / in=S\nshape S string\n", 4, "not a structure");
}

test "too many ops is too large" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var text: std.ArrayList(u8) = .empty;
    try text.appendSlice(arena.allocator(), head);
    for (0..max_ops + 1) |i| try text.print(arena.allocator(), "op A{d:0>6} GET /\n", .{i});
    var d: Diag = .{};
    try testing.expectError(error.BadTable, load(arena.allocator(), text.items, &d));
    try testing.expectEqualStrings("too large", d.what);
    try testing.expectEqual(4 + max_ops, d.line);
}

test "escapes decode and root is read" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var d: Diag = .{};
    const t = try load(arena.allocator(), head ++
        "op A GET /a%20b in=S out=- wrap=- root=Root\nop B POST / in=- out=S wrap=W%3dx\n" ++
        "shape S structure payload=-\nm X S in=- out=%25\n", &d);
    try testing.expectEqualStrings("/a b", t.ops[0].uri);
    try testing.expectEqualStrings("Root", t.ops[0].root);
    try testing.expect(t.ops[0].out == null);
    try testing.expectEqualStrings("", t.ops[1].root);
    try testing.expect(t.ops[1].in == null);
    try testing.expectEqualStrings("W=x", t.ops[1].wrap);
    try testing.expectEqualStrings("", t.shapes[0].payload);
    try testing.expectEqualStrings("", t.shapes[0].members[0].in);
    try testing.expectEqualStrings("%", t.shapes[0].members[0].out);
}

test "each cut prefix of the fixture gives an error or a table" {
    var i: usize = 0;
    while (i < fixture.len) : (i += 1) {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        var d: Diag = .{};
        _ = load(arena.allocator(), fixture[0..i], &d) catch |e| {
            try testing.expect(e == error.BadTable);
            continue;
        };
    }
}
