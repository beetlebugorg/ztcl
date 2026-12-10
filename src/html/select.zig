//! The `selectedcontent` elements of each `select` element after a parse
//! (HTML Standard 4.10.7 and 4.10.12): a clone of the children of the
//! selected `option`, or with `multiple` a clone of each option.
//!
//! The standard updates them in the insertion steps of `option` and
//! `selectedcontent`, in a microtask, and in the children parsed steps of
//! `option` and `select`. With no script the microtasks run after the
//! parse, and each one makes the content from the tree as it is then, so
//! one update of each `select` at the end gives the same tree. A
//! `select` in the content of a `template` is not connected, and the
//! standard updates none of its elements: the walk from the document
//! node never enters a template content.
//!
//! A `selectedcontent` element with a `select`, `option`, or
//! `selectedcontent` ancestor other than its nearest `select` is
//! disabled. So the walk skips the subtree of each of those elements:
//! each `select` that it reaches has none of them above it, and its own
//! walk skips them below it. The subtrees of those selects are apart,
//! and the update reads each node once. No walk recurses: a deep tree
//! needs no deep call stack.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tree = @import("tree.zig");
const Allocator = std.mem.Allocator;
const Document = tree.Document;
const Id = tree.Id;
const none = tree.none;

fn isHtml(d: *const Document, id: Id, name: []const u8) bool {
    const n = d.get(id);
    return n.kind == .element and n.ns == .html and std.mem.eql(u8, n.name, name);
}

/// The next node after `id` in tree order below `root`; with `skip`, the
/// descendants of `id` are left out.
fn nextIn(d: *const Document, root: Id, id: Id, skip: bool) Id {
    if (!skip and d.get(id).first != none) return d.get(id).first;
    var n = id;
    while (n != root) {
        if (d.get(n).next != none) return d.get(n).next;
        n = d.get(n).parent;
    }
    return none;
}

/// An element whose subtree holds no live `selectedcontent` of a
/// `select` above it.
fn closes(d: *const Document, id: Id) bool {
    return isHtml(d, id, "select") or isHtml(d, id, "option") or isHtml(d, id, "selectedcontent");
}

/// Updates the `selectedcontent` elements of each `select` of the tree
/// below `root`.
pub fn update(d: *Document, root: Id) Allocator.Error!void {
    const gpa = d.arena.child_allocator;
    var list: std.ArrayList(Id) = .empty;
    defer list.deinit(gpa);
    var outs: std.ArrayList(Id) = .empty;
    defer outs.deinit(gpa);
    var n = nextIn(d, root, root, false);
    while (n != none) {
        const skip = closes(d, n);
        if (isHtml(d, n, "select")) try updateSelect(d, gpa, n, &list, &outs);
        n = nextIn(d, root, n, skip);
    }
}

/// The list of options of `select` (4.10.7, "get the list of options").
/// The walk skips the subtree of an `optgroup`, and `optgroupOptions`
/// walks it: an `optgroup` in an `optgroup` is skipped there.
fn options(d: *const Document, gpa: Allocator, select: Id, out: *std.ArrayList(Id)) Allocator.Error!void {
    out.clearRetainingCapacity();
    var n = d.get(select).first;
    while (n != none) {
        if (isHtml(d, n, "optgroup")) try walkOptions(d, gpa, n, out);
        n = try stepOptions(d, gpa, select, n, out);
    }
}

fn walkOptions(d: *const Document, gpa: Allocator, root: Id, out: *std.ArrayList(Id)) Allocator.Error!void {
    var n = d.get(root).first;
    while (n != none) n = try stepOptions(d, gpa, root, n, out);
}

/// Takes in `n` if it is an option, and gives the next node of the walk
/// below `root`: the subtrees of `select`, `hr`, `option`, `datalist`,
/// `selectedcontent`, and `optgroup` are skipped.
fn stepOptions(d: *const Document, gpa: Allocator, root: Id, n: Id, out: *std.ArrayList(Id)) Allocator.Error!Id {
    if (isHtml(d, n, "option")) try out.append(gpa, n);
    const skip = isHtml(d, n, "select") or isHtml(d, n, "hr") or isHtml(d, n, "option") or
        isHtml(d, n, "datalist") or isHtml(d, n, "selectedcontent") or isHtml(d, n, "optgroup");
    return nextIn(d, root, n, skip);
}

/// The `selectedcontent` elements of `select` whose disabled is false
/// (4.10.12, "recalculate a selectedcontent element's disabledness").
fn targets(d: *const Document, gpa: Allocator, select: Id, out: *std.ArrayList(Id)) Allocator.Error!void {
    out.clearRetainingCapacity();
    var n = nextIn(d, select, select, false);
    while (n != none) {
        if (isHtml(d, n, "selectedcontent")) try out.append(gpa, n);
        n = nextIn(d, select, n, closes(d, n));
    }
}

/// An option is disabled with a `disabled` attribute, or in an
/// `optgroup` with one.
fn disabled(d: *const Document, option: Id) bool {
    if (d.attr(option, "disabled") != null) return true;
    const p = d.get(option).parent;
    return p != none and isHtml(d, p, "optgroup") and d.attr(p, "disabled") != null;
}

/// The display size of a select: its `size` as a non-negative integer,
/// else 4 with `multiple` and 1 without.
fn displaySize(d: *const Document, select: Id) u64 {
    if (d.attr(select, "size")) |v| {
        const t = std.mem.trim(u8, v, " \t\n\x0c\r");
        var end: usize = 0;
        while (end < t.len and std.ascii.isDigit(t[end])) end += 1;
        if (end > 0) return std.fmt.parseInt(u64, t[0..end], 10) catch std.math.maxInt(u64);
    }
    return if (d.attr(select, "multiple") != null) 4 else 1;
}

fn updateSelect(d: *Document, gpa: Allocator, select: Id, list: *std.ArrayList(Id), outs: *std.ArrayList(Id)) Allocator.Error!void {
    try targets(d, gpa, select, outs);
    if (outs.items.len == 0) return;
    try options(d, gpa, select, list);
    if (d.attr(select, "multiple") != null) {
        // "Clone multiple options into a selectedcontent".
        for (outs.items) |sc| {
            clear(d, sc);
            for (list.items) |o| {
                const copy = try shallow(d, o);
                try cloneChildren(d, gpa, o, copy);
                d.append(sc, copy);
            }
        }
        return;
    }
    // The selectedness setting algorithm: the last option with
    // `selected`, else the first enabled one when the display size is 1.
    var chosen: Id = none;
    for (list.items) |o| {
        if (d.attr(o, "selected") != null) chosen = o;
    }
    if (chosen == none and displaySize(d, select) == 1) {
        for (list.items) |o| {
            if (!disabled(d, o)) {
                chosen = o;
                break;
            }
        }
    }
    for (outs.items) |sc| {
        clear(d, sc);
        if (chosen != none) try cloneChildren(d, gpa, chosen, sc);
    }
}

fn clear(d: *Document, id: Id) void {
    while (d.get(id).first != none) d.remove(d.get(id).first);
}

/// A node that "clone an option's children" leaves out, with its
/// descendants.
fn excluded(d: *const Document, id: Id) bool {
    const n = d.get(id);
    if (n.kind != .element) return false;
    if (n.ns == .svg) return std.mem.eql(u8, n.name, "script");
    if (n.ns != .html) return false;
    for ([_][]const u8{ "script", "frame", "iframe", "embed", "object" }) |name| {
        if (std.mem.eql(u8, n.name, name)) return true;
    }
    return false;
}

/// A copy of the node `id` with no children, and for a template an empty
/// content. The copy shares the strings and the attributes of `id`, which
/// no step changes after the parse; only the text is its own.
fn shallow(d: *Document, id: Id) Allocator.Error!Id {
    const src = d.get(id).*;
    var copy: tree.Node = .{
        .kind = src.kind,
        .ns = src.ns,
        .tag = src.tag,
        .name = src.name,
        .attrs = src.attrs,
        .public_id = src.public_id,
        .system_id = src.system_id,
        .html_point = src.html_point,
    };
    try copy.data.appendSlice(d.allocator(), src.data.items);
    const c = try d.add(copy);
    if (src.content != none) {
        const frag = try d.add(.{ .kind = .fragment });
        d.get(c).content = frag;
    }
    return c;
}

/// Appends a deep copy of each child of `from` to `to`, with the
/// excluded nodes and their descendants left out. The walk goes down
/// the source with its links, and keeps `dst`, the copy of the parent of
/// `src`. A template content to copy goes on a list of work.
fn cloneChildren(d: *Document, gpa: Allocator, from: Id, to: Id) Allocator.Error!void {
    const Job = struct { from: Id, to: Id };
    var jobs: std.ArrayList(Job) = .empty;
    defer jobs.deinit(gpa);
    try jobs.append(gpa, .{ .from = from, .to = to });
    while (jobs.pop()) |job| {
        var src = d.get(job.from).first;
        var dst = job.to;
        while (src != none) {
            if (!excluded(d, src)) {
                const copy = try shallow(d, src);
                d.append(dst, copy);
                const content = d.get(src).content;
                if (content != none) try jobs.append(gpa, .{ .from = content, .to = d.get(copy).content });
                if (d.get(src).first != none) {
                    dst = copy;
                    src = d.get(src).first;
                    continue;
                }
            }
            // The next node: a sibling, else the sibling of a parent.
            while (true) {
                if (d.get(src).next != none) {
                    src = d.get(src).next;
                    break;
                }
                src = d.get(src).parent;
                if (src == job.from) {
                    src = none;
                    break;
                }
                dst = d.get(dst).parent;
            }
        }
    }
}
