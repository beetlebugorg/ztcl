//! A small XML reader for the answers of cloud providers.
//!
//! The parser is iterative. A stack of open elements holds the tree
//! that it builds, and each text slice points into the input or into
//! the arena. It has no DTD, no external entity, and no validation.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Node = struct {
    name: []const u8,
    text: []const u8,
    children: []const Node,
};

pub const Limits = struct {
    max_bytes: usize = 16 << 20,
    max_depth: u32 = 64,
    max_nodes: u32 = 1_000_000,
};

pub const Error = error{ OutOfMemory, Syntax, Depth, TooLarge, TooMany, Dtd, Entity };

const Frame = struct {
    name: []const u8,
    full: []const u8,
    text: std.ArrayListUnmanaged(u8) = .empty,
    children: std.ArrayListUnmanaged(Node) = .empty,
};

const Started = union(enum) {
    open,
    empty: Node,
};

fn isWs(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\r' or c == '\n';
}

fn allWs(s: []const u8) bool {
    for (s) |c| {
        if (!isWs(c)) return false;
    }
    return true;
}

fn isNameStart(c: u8) bool {
    return (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or c == '_' or c == ':' or c >= 0x80;
}

fn isNameChar(c: u8) bool {
    return isNameStart(c) or (c >= '0' and c <= '9') or c == '-' or c == '.';
}

fn localName(full: []const u8) []const u8 {
    const colon = std.mem.lastIndexOfScalar(u8, full, ':') orelse return full;
    return full[colon + 1 ..];
}

fn skipWs(text: []const u8, i: *usize) bool {
    const start = i.*;
    while (i.* < text.len and isWs(text[i.*])) i.* += 1;
    return i.* != start;
}

fn skipComment(text: []const u8, i: usize) Error!usize {
    const end = std.mem.indexOfPos(u8, text, i + 4, "-->") orelse return error.Syntax;
    return end + 3;
}

fn skipPi(text: []const u8, i: usize) Error!usize {
    const end = std.mem.indexOfPos(u8, text, i + 2, "?>") orelse return error.Syntax;
    return end + 2;
}

fn hexValue(c: u8) ?u32 {
    return switch (c) {
        '0'...'9' => c - '0',
        'a'...'f' => c - 'a' + 10,
        'A'...'F' => c - 'A' + 10,
        else => null,
    };
}

fn appendDecoded(a: Allocator, out: *std.ArrayListUnmanaged(u8), raw: []const u8) Error!void {
    var i: usize = 0;
    while (i < raw.len) {
        const amp = std.mem.indexOfScalarPos(u8, raw, i, '&') orelse {
            try out.appendSlice(a, raw[i..]);
            return;
        };
        try out.appendSlice(a, raw[i..amp]);
        const semi = std.mem.indexOfScalarPos(u8, raw, amp + 1, ';') orelse return error.Entity;
        const ent = raw[amp + 1 .. semi];
        if (std.mem.eql(u8, ent, "lt")) {
            try out.append(a, '<');
        } else if (std.mem.eql(u8, ent, "gt")) {
            try out.append(a, '>');
        } else if (std.mem.eql(u8, ent, "amp")) {
            try out.append(a, '&');
        } else if (std.mem.eql(u8, ent, "quot")) {
            try out.append(a, '"');
        } else if (std.mem.eql(u8, ent, "apos")) {
            try out.append(a, '\'');
        } else if (ent.len > 1 and ent[0] == '#') {
            var cp: u32 = 0;
            if (ent[1] == 'x') {
                if (ent.len == 2) return error.Entity;
                for (ent[2..]) |c| {
                    const digit = hexValue(c) orelse return error.Entity;
                    cp = cp * 16 + digit;
                    if (cp > 0x10FFFF) return error.Entity;
                }
            } else {
                for (ent[1..]) |c| {
                    if (c < '0' or c > '9') return error.Entity;
                    cp = cp * 10 + (c - '0');
                    if (cp > 0x10FFFF) return error.Entity;
                }
            }
            if (cp == 0 or (cp >= 0xD800 and cp <= 0xDFFF)) return error.Entity;
            var buf: [4]u8 = undefined;
            const n = std.unicode.utf8Encode(@intCast(cp), &buf) catch return error.Entity;
            try out.appendSlice(a, buf[0..n]);
        } else {
            return error.Entity;
        }
        i = semi + 1;
    }
}

fn appendText(a: Allocator, frame: *Frame, raw: []const u8, decode: bool) Error!void {
    const start = frame.text.items.len;
    if (decode) {
        try appendDecoded(a, &frame.text, raw);
    } else {
        try frame.text.appendSlice(a, raw);
    }
    if (frame.children.items.len > 0) {
        if (!allWs(frame.text.items[start..])) return error.Syntax;
        frame.text.items.len = start;
    }
}

fn appendChild(a: Allocator, parent: *Frame, node: Node) Error!void {
    if (parent.children.items.len == 0) {
        if (!allWs(parent.text.items)) return error.Syntax;
        parent.text.items.len = 0;
    }
    try parent.children.append(a, node);
}

fn countNode(lim: Limits, nodes: *u32) Error!void {
    if (nodes.* >= lim.max_nodes) return error.TooMany;
    nodes.* += 1;
}

fn scanEndTag(text: []const u8, i: *usize, full: []const u8) Error!void {
    var k = i.* + 2;
    if (k >= text.len or !isNameStart(text[k])) return error.Syntax;
    const start = k;
    k += 1;
    while (k < text.len and isNameChar(text[k])) k += 1;
    if (!std.mem.eql(u8, text[start..k], full)) return error.Syntax;
    _ = skipWs(text, &k);
    if (k >= text.len or text[k] != '>') return error.Syntax;
    i.* = k + 1;
}

fn scanStartTag(
    a: Allocator,
    text: []const u8,
    i: *usize,
    lim: Limits,
    stack: *std.ArrayListUnmanaged(Frame),
    nodes: *u32,
) Error!Started {
    var k = i.* + 1;
    if (k >= text.len or !isNameStart(text[k])) return error.Syntax;
    const start = k;
    k += 1;
    while (k < text.len and isNameChar(text[k])) k += 1;
    const full = text[start..k];

    while (true) {
        const spaced = skipWs(text, &k);
        if (k >= text.len) return error.Syntax;
        if (text[k] == '>') {
            k += 1;
            break;
        }
        if (text[k] == '/' and k + 1 < text.len and text[k + 1] == '>') {
            if (stack.items.len >= lim.max_depth) return error.Depth;
            try countNode(lim, nodes);
            i.* = k + 2;
            return .{ .empty = .{ .name = localName(full), .text = "", .children = &.{} } };
        }
        if (!spaced or !isNameStart(text[k])) return error.Syntax;
        k += 1;
        while (k < text.len and isNameChar(text[k])) k += 1;
        _ = skipWs(text, &k);
        if (k >= text.len or text[k] != '=') return error.Syntax;
        k += 1;
        _ = skipWs(text, &k);
        if (k >= text.len or (text[k] != '"' and text[k] != '\'')) return error.Syntax;
        const quote = text[k];
        k += 1;
        while (k < text.len and text[k] != quote) {
            if (text[k] == '<') return error.Syntax;
            k += 1;
        }
        if (k >= text.len) return error.Syntax;
        k += 1;
    }

    if (stack.items.len >= lim.max_depth) return error.Depth;
    try countNode(lim, nodes);
    i.* = k;
    try stack.append(a, .{ .name = localName(full), .full = full });
    return .open;
}

/// Parses `text` into the tree of its root element. Each slice points into
/// the arena `a` or into `text`.
pub fn parse(a: Allocator, text: []const u8, lim: Limits) Error!Node {
    if (text.len > lim.max_bytes) return error.TooLarge;

    var stack: std.ArrayListUnmanaged(Frame) = .empty;
    var nodes: u32 = 0;
    var root: ?Node = null;
    var i: usize = 0;

    if (text.len >= 3 and text[0] == 0xEF and text[1] == 0xBB and text[2] == 0xBF) i = 3;

    while (true) {
        _ = skipWs(text, &i);
        if (i >= text.len) return error.Syntax;
        if (std.mem.startsWith(u8, text[i..], "<!--")) {
            i = try skipComment(text, i);
        } else if (std.mem.startsWith(u8, text[i..], "<?")) {
            i = try skipPi(text, i);
        } else if (std.mem.startsWith(u8, text[i..], "<!DOCTYPE")) {
            return error.Dtd;
        } else {
            break;
        }
    }
    if (i >= text.len or text[i] != '<') return error.Syntax;

    while (true) {
        if (stack.items.len == 0 and root != null) {
            while (true) {
                _ = skipWs(text, &i);
                if (i >= text.len) return root.?;
                if (std.mem.startsWith(u8, text[i..], "<!--")) {
                    i = try skipComment(text, i);
                } else if (std.mem.startsWith(u8, text[i..], "<?")) {
                    i = try skipPi(text, i);
                } else if (std.mem.startsWith(u8, text[i..], "<!DOCTYPE")) {
                    return error.Dtd;
                } else {
                    return error.Syntax;
                }
            }
        }

        if (i >= text.len) return error.Syntax;

        if (text[i] != '<') {
            if (stack.items.len == 0) return error.Syntax;
            const start = i;
            while (i < text.len and text[i] != '<') i += 1;
            try appendText(a, &stack.items[stack.items.len - 1], text[start..i], true);
            continue;
        }

        if (std.mem.startsWith(u8, text[i..], "<!--")) {
            i = try skipComment(text, i);
            continue;
        }
        if (std.mem.startsWith(u8, text[i..], "<?")) {
            i = try skipPi(text, i);
            continue;
        }
        if (std.mem.startsWith(u8, text[i..], "<!DOCTYPE")) return error.Dtd;
        if (std.mem.startsWith(u8, text[i..], "<![CDATA[")) {
            if (stack.items.len == 0) return error.Syntax;
            const end = std.mem.indexOfPos(u8, text, i + 9, "]]>") orelse return error.Syntax;
            try appendText(a, &stack.items[stack.items.len - 1], text[i + 9 .. end], false);
            i = end + 3;
            continue;
        }
        if (std.mem.startsWith(u8, text[i..], "</")) {
            if (stack.items.len == 0) return error.Syntax;
            try scanEndTag(text, &i, stack.items[stack.items.len - 1].full);
            const frame = stack.pop().?;
            const node = Node{
                .name = frame.name,
                .text = if (frame.children.items.len == 0) frame.text.items else "",
                .children = frame.children.items,
            };
            if (stack.items.len == 0) {
                root = node;
            } else {
                try appendChild(a, &stack.items[stack.items.len - 1], node);
            }
            continue;
        }
        if (std.mem.startsWith(u8, text[i..], "<!")) return error.Syntax;

        switch (try scanStartTag(a, text, &i, lim, &stack, &nodes)) {
            .open => {},
            .empty => |node| {
                if (stack.items.len == 0) {
                    root = node;
                } else {
                    try appendChild(a, &stack.items[stack.items.len - 1], node);
                }
            },
        }
    }
}

/// The first child with the local name `name`, or null.
pub fn child(n: Node, name: []const u8) ?Node {
    for (n.children) |c| {
        if (std.mem.eql(u8, c.name, name)) return c;
    }
    return null;
}

/// The text of the first child with the name `name`, or null.
pub fn childText(n: Node, name: []const u8) ?[]const u8 {
    const c = child(n, name) orelse return null;
    return c.text;
}

const ec2_answer =
    \\<?xml version="1.0" encoding="UTF-8"?>
    \\<DescribeInstancesResponse xmlns="http://ec2.amazonaws.com/doc/2016-11-15/">
    \\  <requestId>8f7724cf-496f-496e-8fe3-example</requestId>
    \\  <reservationSet><item><reservationId>r-1234567890abcdef0</reservationId>
    \\    <instancesSet><item><instanceId>i-1234567890abcdef0</instanceId>
    \\      <instanceState><code>16</code><name>running</name></instanceState>
    \\    </item></instancesSet></item></reservationSet>
    \\</DescribeInstancesResponse>
;

test "EC2 DescribeInstancesResponse" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const root = try parse(arena.allocator(), ec2_answer, .{});
    try std.testing.expectEqualStrings("DescribeInstancesResponse", root.name);
    try std.testing.expectEqualStrings("8f7724cf-496f-496e-8fe3-example", childText(root, "requestId").?);
    const reservation_set = child(root, "reservationSet").?;
    const reservation = child(reservation_set, "item").?;
    const instance = child(child(reservation, "instancesSet").?, "item").?;
    try std.testing.expectEqualStrings("i-1234567890abcdef0", childText(instance, "instanceId").?);
    try std.testing.expectEqualStrings("running", childText(child(instance, "instanceState").?, "name").?);
}

test "EC2 error answer" {
    const text = "<Response><Errors><Error><Code>InsufficientInstanceCapacity</Code><Message>We currently do not have sufficient t4g.micro capacity &amp; more.</Message></Error></Errors><RequestID>ea966190-example</RequestID></Response>";
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const root = try parse(arena.allocator(), text, .{});
    const failure = child(child(root, "Errors").?, "Error").?;
    try std.testing.expectEqualStrings("InsufficientInstanceCapacity", childText(failure, "Code").?);
    try std.testing.expectEqualStrings("We currently do not have sufficient t4g.micro capacity & more.", childText(failure, "Message").?);
    try std.testing.expectEqualStrings("ea966190-example", childText(root, "RequestID").?);
}

test "prefix gives the local name" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const root = try parse(arena.allocator(), "<s3:Key xmlns:s3=\"x\">a</s3:Key>", .{});
    try std.testing.expectEqualStrings("Key", root.name);
    try std.testing.expectEqualStrings("a", root.text);
}

test "entities" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const root = try parse(arena.allocator(), "<a>&lt;&gt;&amp;&quot;&apos;&#65;&#x42;&#x1F600;</a>", .{});
    try std.testing.expectEqualStrings("<>&\"'AB\xF0\x9F\x98\x80", root.text);

    for ([_][]const u8{ "&#xD800;", "&#0;", "&#x110000;", "&nbsp;", "&" }) |entity| {
        var buf: [32]u8 = undefined;
        const text = try std.fmt.bufPrint(&buf, "<a>{s}</a>", .{entity});
        try std.testing.expectError(error.Entity, parse(arena.allocator(), text, .{}));
    }
}

test "CDATA" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const root = try parse(arena.allocator(), "<a><![CDATA[<b>&]]></a>", .{});
    try std.testing.expectEqualStrings("<b>&", root.text);
}

test "DOCTYPE gives Dtd" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectError(error.Dtd, parse(arena.allocator(), "<!DOCTYPE a [<!ENTITY x \"y\">]><a>&x;</a>", .{}));
    try std.testing.expectError(error.Dtd, parse(arena.allocator(), "<a><!DOCTYPE a></a>", .{}));
}

test "depth limit" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buf: [1024]u8 = undefined;
    var n: usize = 0;
    for (0..64) |_| {
        @memcpy(buf[n..][0..3], "<a>");
        n += 3;
    }
    for (0..64) |_| {
        @memcpy(buf[n..][0..4], "</a>");
        n += 4;
    }
    _ = try parse(arena.allocator(), buf[0..n], .{});

    n = 0;
    for (0..65) |_| {
        @memcpy(buf[n..][0..3], "<a>");
        n += 3;
    }
    try std.testing.expectError(error.Depth, parse(arena.allocator(), buf[0..n], .{}));

    const deep = try std.testing.allocator.alloc(u8, 100_000 * 7);
    defer std.testing.allocator.free(deep);
    n = 0;
    for (0..100_000) |_| {
        @memcpy(deep[n..][0..3], "<a>");
        n += 3;
    }
    for (0..100_000) |_| {
        @memcpy(deep[n..][0..4], "</a>");
        n += 4;
    }
    try std.testing.expectError(error.Depth, parse(arena.allocator(), deep, .{}));
}

test "node limit" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const ten = "<a><b/><b/><b/><b/><b/><b/><b/><b/><b/></a>";
    _ = try parse(arena.allocator(), ten, .{ .max_nodes = 10 });
    const eleven = "<a><b/><b/><b/><b/><b/><b/><b/><b/><b/><b/></a>";
    try std.testing.expectError(error.TooMany, parse(arena.allocator(), eleven, .{ .max_nodes = 10 }));
}

test "byte limit" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buf: [101]u8 = undefined;
    @memset(&buf, 'x');
    try std.testing.expectError(error.TooLarge, parse(arena.allocator(), &buf, .{ .max_bytes = 100 }));
}

test "syntax errors" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const bad = [_][]const u8{
        "<a><b>x</a></b>",
        "<a>",
        "<a></b>",
        "<a x=\"<\">",
        "<a>t<b/></a>",
        "",
        "<a/><b/>",
    };
    for (bad) |text| {
        try std.testing.expectError(error.Syntax, parse(arena.allocator(), text, .{}));
    }
}

test "each prefix of the EC2 answer gives an error" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    for (0..ec2_answer.len) |n| {
        if (parse(arena.allocator(), ec2_answer[0..n], .{})) |_| {
            return error.TestUnexpectedResult;
        } else |_| {}
    }
}

fn parseEc2WithAllocator(a: Allocator, text: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const root = try parse(arena.allocator(), text, .{});
    if (childText(root, "requestId") == null) return error.Invalid;
}

test "EC2 answer with every allocation failure" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, parseEc2WithAllocator, .{ec2_answer});
}

test "BOM, comments, and processing instructions" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const text = "\xEF\xBB\xBF<?xml version=\"1.0\"?><!--a--><r><?go?><x/><!--b--></r><!--c--><?d?>";
    const root = try parse(arena.allocator(), text, .{});
    try std.testing.expectEqualStrings("r", root.name);
    try std.testing.expectEqual(1, root.children.len);
    try std.testing.expectEqualStrings("x", root.children[0].name);
}

test "mixed content and white space" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const root = try parse(arena.allocator(), "<a> \n<b>t</b>\t<c/> </a>", .{});
    try std.testing.expectEqualStrings("", root.text);
    try std.testing.expectEqual(2, root.children.len);
    try std.testing.expectError(error.Syntax, parse(arena.allocator(), "<a>x<b/></a>", .{}));
    try std.testing.expectError(error.Syntax, parse(arena.allocator(), "<a><b/>x</a>", .{}));
}

test "deep nesting uses the heap" {
    const count = 10_000;
    const buf = try std.testing.allocator.alloc(u8, count * 7);
    defer std.testing.allocator.free(buf);
    var n: usize = 0;
    for (0..count) |_| {
        @memcpy(buf[n..][0..3], "<a>");
        n += 3;
    }
    for (0..count) |_| {
        @memcpy(buf[n..][0..4], "</a>");
        n += 4;
    }
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const lim: Limits = .{ .max_depth = count, .max_nodes = count };
    const root = try parse(arena.allocator(), buf, lim);
    try std.testing.expectEqualStrings("a", root.name);
}
