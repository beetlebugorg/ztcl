//! Line breaking with the total-fit algorithm of Knuth and Plass
//! ("Breaking Paragraphs into Lines", Software: Practice and Experience
//! 11, 1981, pages 1119 to 1184).
//!
//! A paragraph is a list of boxes, glue, and penalties. A box has a
//! fixed width. Glue has a width, a stretch, and a shrink. A penalty is
//! a place where a line can end, with a cost and a width that shows only
//! at the end of a line (the hyphen). A line can also end at glue after
//! a box. The algorithm keeps a list of active nodes: the breaks that
//! can start the next line. For each place where a line can end, it
//! computes the adjustment ratio of the line from each active node, and
//! the demerits of the break: (l + 100 |r|^3)^2 plus the square of the
//! penalty, with extra demerits for two hyphens in a row and for lines
//! of very different tightness next to each other (the four fitness
//! classes of the paper). It keeps the best break of each class. An
//! active node goes out when a line from it is too long. The result is
//! the path of breaks with the fewest total demerits.
//!
//! A pass with a tolerance that no line can meet gives no result. Then
//! the caller runs a second pass with a higher tolerance, and a last
//! pass with `emergency` stretch, which gives each line more stretch
//! (TeX has the same idea as \emergencystretch).
//!
//! Microtypography is part of the breaks, not a step after them. A box
//! can have a stretch and a shrink: font expansion, where the letters
//! of a line get a little wider or narrower with the spaces. The sums
//! of a line count them as glue up to a ratio of 1. The letters get no
//! wider than their stretch, so past a ratio of 1 only the spaces grow,
//! and the ratio is that of the spaces (`stretchRatio`). An item can also protrude into the
//! margin: `protrude` is the width of the end of a box (or of the hyphen
//! of a penalty) that goes past the right edge when a line ends there,
//! and `protrude_left` the width of the start of a box that goes past
//! the left edge when a line starts with it. A line with a protrusion
//! has that much more room. This follows the description of Hàn Thế
//! Thành ("Micro-typographic extensions to the TeX typesetting system",
//! 2000), in our own form.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub const inf_penalty: f32 = 10000;

pub const Item = struct {
    kind: enum { box, glue, penalty },
    width: f32 = 0,
    stretch: f32 = 0,
    shrink: f32 = 0,
    penalty: f32 = 0,
    flagged: bool = false,
    /// The width past the right edge when a line ends after this box,
    /// or with the hyphen of this penalty.
    protrude: f32 = 0,
    /// The width past the left edge when a line starts with this box.
    protrude_left: f32 = 0,
};

/// The width that a line ending at break `b` puts into the right margin.
pub fn protrudeRight(items: []const Item, b: usize) f32 {
    const it = items[b];
    if (it.kind == .penalty and it.width > 0) return it.protrude;
    if (b > 0 and items[b - 1].kind == .box) return items[b - 1].protrude;
    return 0;
}

/// The width that a line starting at item `from` puts into the left
/// margin: the `protrude_left` of its first box, after the glue and
/// penalties at its start.
pub fn protrudeLeft(items: []const Item, from: usize) f32 {
    var i = from;
    while (i < items.len) : (i += 1) switch (items[i].kind) {
        .box => return items[i].protrude_left,
        .penalty => if (items[i].penalty <= -inf_penalty) return 0,
        .glue => {},
    };
    return 0;
}

/// The ratio of a line that is `short` narrower than its width.
/// `box_y` is the stretch of its boxes and `glue_y` that of its spaces.
/// Up to 1, both stretch by the ratio. Past 1, the boxes stay at their
/// full stretch, and the ratio is the part of its stretch that each
/// space needs for the rest. With no stretch left the ratio is 10000.
pub fn stretchRatio(short: f32, box_y: f32, glue_y: f32) f32 {
    if (short <= box_y + glue_y) return if (short > 0) short / (box_y + glue_y) else 0;
    return if (glue_y > 0) (short - box_y) / glue_y else 10000;
}

pub const Params = struct {
    /// The most badness of a line: 100 |r|^3 for the ratio r.
    tolerance: f32 = 200,
    line_penalty: f32 = 10,
    flagged_demerits: f32 = 3000,
    fitness_demerits: f32 = 10000,
    /// Extra stretch of each line, in points.
    emergency: f32 = 0,
    /// The most compute work: the count of node visits.
    max_steps: usize = 50_000_000,
};

pub const Break = struct {
    /// The index of the item where the line ends.
    pos: usize,
    ratio: f32,
};

const Node = struct {
    pos: usize,
    line: usize,
    fitness: u2,
    width: f32,
    stretch: f32,
    /// The part of the stretch that is in boxes.
    box_stretch: f32,
    shrink: f32,
    demerits: f64,
    prev: ?u32,
    next: ?u32,
    /// The node of the break before this one, for the result.
    link: ?u32,
    ratio: f32,
    /// The protrusion into the left margin of the line after this break.
    left: f32 = 0,
};

pub const Error = error{ OutOfMemory, TooMuchWork };

/// Breaks `items` into lines. `widths[i]` is the width of line i, and
/// the last width is the width of the lines after it. Returns null when
/// no path of breaks meets the tolerance. The caller frees the result.
pub fn breakLines(gpa: std.mem.Allocator, items: []const Item, widths: []const f32, p: Params, steps: *usize) Error!?[]Break {
    var nodes: std.ArrayList(Node) = .empty;
    defer nodes.deinit(gpa);
    try nodes.append(gpa, .{ .pos = 0, .line = 0, .fitness = 1, .width = 0, .stretch = 0, .box_stretch = 0, .shrink = 0, .demerits = 0, .prev = null, .next = null, .link = null, .ratio = 0, .left = protrudeLeft(items, 0) });
    var head: ?u32 = 0;
    var sum_w: f32 = 0;
    var sum_y: f32 = 0;
    var sum_box: f32 = 0;
    var sum_z: f32 = 0;

    for (items, 0..) |it, b| {
        const can_break = switch (it.kind) {
            .box => false,
            .glue => b > 0 and items[b - 1].kind == .box,
            .penalty => it.penalty < inf_penalty,
        };
        if (can_break) {
            try tryBreak(gpa, &nodes, &head, items, b, widths, p, sum_w, sum_y, sum_box, sum_z, steps);
            if (head == null) return null;
        }
        switch (it.kind) {
            .box => {
                sum_w += it.width;
                sum_y += it.stretch;
                sum_box += it.stretch;
                sum_z += it.shrink;
            },
            .glue => {
                sum_w += it.width;
                sum_y += it.stretch;
                sum_z += it.shrink;
            },
            .penalty => {},
        }
    }
    // The best active node at the end of the paragraph.
    var best: ?u32 = null;
    var k = head;
    while (k) |i| : (k = nodes.items[i].next) {
        if (nodes.items[i].pos != items.len - 1) continue;
        if (best == null or nodes.items[i].demerits < nodes.items[best.?].demerits) best = i;
    }
    const last = best orelse return null;
    var count: usize = 0;
    var n: ?u32 = last;
    while (n) |i| : (n = nodes.items[i].link) {
        if (nodes.items[i].link != null) count += 1;
    }
    const out = try gpa.alloc(Break, count);
    n = last;
    var at = count;
    while (n) |i| : (n = nodes.items[i].link) {
        if (nodes.items[i].link == null) break;
        at -= 1;
        out[at] = .{ .pos = nodes.items[i].pos, .ratio = nodes.items[i].ratio };
    }
    return out;
}

fn tryBreak(gpa: std.mem.Allocator, nodes: *std.ArrayList(Node), head: *?u32, items: []const Item, b: usize, widths: []const f32, p: Params, sum_w: f32, sum_y: f32, sum_box: f32, sum_z: f32, steps: *usize) Error!void {
    const it = items[b];
    const pen: f32 = if (it.kind == .penalty) it.penalty else 0;
    const forced = it.kind == .penalty and pen <= -inf_penalty;
    const flagged = it.kind == .penalty and it.flagged;
    // The hyphen counts, and the protrusion into the right margin gives
    // room.
    const extra: f32 = (if (it.kind == .penalty) it.width else 0) - protrudeRight(items, b);

    var best_d: [4]f64 = @splat(std.math.inf(f64));
    var best_node: [4]?u32 = @splat(null);
    var best_ratio: [4]f32 = @splat(0);
    var best_line: [4]usize = @splat(0);
    var min_d: f64 = std.math.inf(f64);

    var prev: ?u32 = null;
    var k = head.*;
    while (k) |a| {
        steps.* += 1;
        if (steps.* > p.max_steps) return error.TooMuchWork;
        const node = nodes.items[a];
        const next = node.next;
        const line_w = widths[@min(node.line, widths.len - 1)];
        const len = sum_w - node.width + extra - node.left;
        var ratio: f32 = 0;
        if (len < line_w) {
            const box_y = sum_box - node.box_stretch;
            const glue_y = sum_y - node.stretch - box_y + p.emergency;
            ratio = stretchRatio(line_w - len, box_y, glue_y);
        } else if (len > line_w) {
            const z = sum_z - node.shrink;
            ratio = if (z > 0) (line_w - len) / z else -10000;
        }
        if (ratio < -1 or forced) {
            // Take the node out.
            if (prev) |q| nodes.items[q].next = next else head.* = next;
        } else prev = a;
        const bad: f64 = 100 * std.math.pow(f64, @abs(ratio), 3);
        if (ratio >= -1 and bad <= p.tolerance) {
            var d: f64 = std.math.pow(f64, p.line_penalty + bad, 2);
            if (pen >= 0) d += pen * pen else if (pen > -inf_penalty) d -= pen * pen;
            if (flagged and items[node.pos].kind == .penalty and items[node.pos].flagged) d += p.flagged_demerits;
            const fit: u2 = if (ratio < -0.5) 0 else if (ratio <= 0.5) 1 else if (ratio <= 1) 2 else 3;
            if (@abs(@as(i8, fit) - @as(i8, node.fitness)) > 1) d += p.fitness_demerits;
            d += node.demerits;
            if (d < best_d[fit]) {
                best_d[fit] = d;
                best_node[fit] = a;
                best_ratio[fit] = ratio;
                best_line[fit] = node.line + 1;
                if (d < min_d) min_d = d;
            }
        }
        k = next;
    }
    if (min_d == std.math.inf(f64)) return;
    // The totals after the break: skip the glue and penalties that follow
    // it, up to the next box or forced break.
    var w = sum_w;
    var y = sum_y;
    var z = sum_z;
    var i = b;
    var left: f32 = 0;
    while (i < items.len) : (i += 1) {
        const x = items[i];
        switch (x.kind) {
            .box => {
                left = x.protrude_left;
                break;
            },
            .glue => {
                w += x.width;
                y += x.stretch;
                z += x.shrink;
            },
            .penalty => if (x.penalty <= -inf_penalty and i > b) break,
        }
    }
    for (0..4) |f| {
        const bn = best_node[f] orelse continue;
        if (best_d[f] > min_d + p.fitness_demerits) continue;
        const id: u32 = @intCast(nodes.items.len);
        try nodes.append(gpa, .{ .pos = b, .line = best_line[f], .fitness = @intCast(f), .width = w, .stretch = y, .box_stretch = sum_box, .shrink = z, .demerits = best_d[f], .prev = null, .next = head.*, .link = bn, .ratio = best_ratio[f], .left = left });
        head.* = id;
    }
}

test "knuth: a forced end gives one line" {
    const gpa = std.testing.allocator;
    const items = [_]Item{
        .{ .kind = .box, .width = 10 },
        .{ .kind = .glue, .width = 3, .stretch = 2, .shrink = 1 },
        .{ .kind = .box, .width = 10 },
        .{ .kind = .glue, .stretch = 10000 },
        .{ .kind = .penalty, .penalty = -inf_penalty },
    };
    var steps: usize = 0;
    const br = (try breakLines(gpa, &items, &.{100}, .{}, &steps)).?;
    defer gpa.free(br);
    try std.testing.expectEqual(@as(usize, 1), br.len);
    try std.testing.expectEqual(@as(usize, 4), br[0].pos);
}

test "knuth: margin kerning gives a line room" {
    const gpa = std.testing.allocator;
    // Two boxes of 50 and a space with no shrink: 103 does not fit 102,
    // unless the period at the end goes 1.5 into the margin.
    var items = [_]Item{
        .{ .kind = .box, .width = 50 },
        .{ .kind = .glue, .width = 3, .stretch = 2 },
        .{ .kind = .box, .width = 50 },
        .{ .kind = .penalty, .penalty = -inf_penalty },
    };
    var steps: usize = 0;
    try std.testing.expect((try breakLines(gpa, &items, &.{102}, .{}, &steps)) == null);
    items[2].protrude = 1.5;
    const br = (try breakLines(gpa, &items, &.{102}, .{}, &steps)).?;
    defer gpa.free(br);
    try std.testing.expectEqual(@as(usize, 1), br.len);
    try std.testing.expectEqual(@as(f32, 1.5), protrudeRight(&items, 3));
}

test "knuth: the stretch of a box counts in the ratio" {
    const gpa = std.testing.allocator;
    // A line of 100 with 2 of space stretch: 110 needs a ratio of 5 with
    // the glue alone, and 10 / (2 + 8) = 1 with font expansion.
    var items = [_]Item{
        .{ .kind = .box, .width = 47 },
        .{ .kind = .glue, .width = 6, .stretch = 2 },
        .{ .kind = .box, .width = 47 },
        .{ .kind = .penalty, .penalty = -inf_penalty },
    };
    var steps: usize = 0;
    try std.testing.expect((try breakLines(gpa, &items, &.{110}, .{}, &steps)) == null);
    items[0].stretch = 4;
    items[2].stretch = 4;
    const br = (try breakLines(gpa, &items, &.{110}, .{}, &steps)).?;
    defer gpa.free(br);
    try std.testing.expectApproxEqAbs(@as(f32, 1), br[0].ratio, 0.001);
}

test "knuth: a quote at the start of a line goes into the left margin" {
    const gpa = std.testing.allocator;
    // The second line starts with a box whose quote goes 2 into the
    // margin, so 52 fits in 50.
    var items = [_]Item{
        .{ .kind = .box, .width = 50 },
        .{ .kind = .penalty, .penalty = -inf_penalty },
        .{ .kind = .box, .width = 52, .protrude_left = 2 },
        .{ .kind = .penalty, .penalty = -inf_penalty },
    };
    var steps: usize = 0;
    const br = (try breakLines(gpa, &items, &.{50}, .{}, &steps)).?;
    defer gpa.free(br);
    try std.testing.expectEqual(@as(usize, 2), br.len);
    try std.testing.expectEqual(@as(f32, 0), br[1].ratio);
    try std.testing.expectEqual(@as(f32, 2), protrudeLeft(&items, 2));
}

test "knuth: past a ratio of 1 only the spaces stretch" {
    const gpa = std.testing.allocator;
    // The line is 16 short: the boxes give 4 and the space 12, which is
    // 6 times its stretch of 2. At a ratio of 1 the two forms are equal.
    const items = [_]Item{
        .{ .kind = .box, .width = 47, .stretch = 2 },
        .{ .kind = .glue, .width = 6, .stretch = 2 },
        .{ .kind = .box, .width = 47, .stretch = 2 },
        .{ .kind = .penalty, .penalty = -inf_penalty },
    };
    var steps: usize = 0;
    const br = (try breakLines(gpa, &items, &.{116}, .{ .tolerance = 100_000 }, &steps)).?;
    defer gpa.free(br);
    try std.testing.expectApproxEqAbs(@as(f32, 6), br[0].ratio, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 1), stretchRatio(6, 4, 2), 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), stretchRatio(3, 4, 2), 0.001);
}
