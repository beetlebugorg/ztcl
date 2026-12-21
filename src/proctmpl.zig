//! The templates of procs (ztcl#2534): the children of one root that
//! define the same proc keep one record of it. Tk gives each safe child
//! the same library procs, and each proc cost its record, its parameters,
//! and its command in each child.
//!
//! A `proc` in a child makes its own proc as before, then looks in the
//! table of the root for a template with the same bytes: the name of its
//! namespace, the text of its parameters and of its body, and its place
//! in a file. The hash only finds the candidates; the full bytes decide.
//! A match makes the command of the child point at the template, and the
//! proc of the child becomes garbage. A miss copies the proc into a new
//! template, under the owner of the root, and the command points at it.
//! A template does not change: the first call, a `rename` to another
//! namespace, and `disasm` give the command a private copy (`own`), so a
//! child never writes a template and a redefine reaches no other interp.
//! The parse and the bytecode of the body stay in each interp: a command
//! site of a parse caches a lookup for the epoch of its own interp.
//!
//! The charge: the use of a template charges its size to the child, on
//! a hit and on a miss alike, as `codestore.share` does. So the count of
//! a child does not depend on what its siblings defined, and the size of
//! a template stays inside the memory limit of each child that uses it.
//! Each use is a record of the heap (`Heap.tuses`) that names the
//! command; after the mark of each collection, `sweep` gives back the
//! charge of each command that the mark did not reach, and drops each
//! template that no command reaches from the table.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const interp = @import("interp/interp.zig");
const heap_mod = @import("heap.zig");

const Interp = interp.Interp;
const Proc = interp.Proc;
const Command = interp.Command;
const Heap = heap_mod.Heap;
const Error = interp.Error;

/// A use of a template by a command of a heap.
pub const Use = struct {
    command: *Command,
    owner: ?*heap_mod.Owner,
    /// The bytes charged for the use.
    size: usize,
};

/// The bytes that a use of `p` charges.
pub fn sizeOf(p: *const Proc) usize {
    return @sizeOf(Proc) + p.params.len * @sizeOf(interp.Param);
}

fn rootOf(it: *Interp) *Interp {
    var r = it;
    while (r.parent) |p| r = p;
    return r;
}

fn text(it: *Interp, v: interp.Value) ?[]const u8 {
    return it.str(v) catch null;
}

fn hashOf(it: *Interp, p: *const Proc) ?u64 {
    var h = std.hash.Wyhash.init(0);
    h.update(p.ns);
    h.update(&.{0});
    h.update(text(it, p.params_text) orelse return null);
    h.update(&.{0});
    h.update(text(it, p.body) orelse return null);
    h.update(&.{0});
    h.update(p.file);
    h.update(std.mem.asBytes(&p.line));
    h.update(p.body_source);
    h.update(&.{0});
    h.update(p.body_value);
    return h.final();
}

fn same(it: *Interp, a: *const Proc, b: *const Proc) bool {
    const eql = std.mem.eql;
    if (a.line != b.line or a.lambda_ns != null or b.lambda_ns != null) return false;
    if (!eql(u8, a.ns, b.ns) or !eql(u8, a.file, b.file) or !eql(u8, a.body_source, b.body_source) or !eql(u8, a.body_value, b.body_value)) return false;
    const pa = text(it, a.params_text) orelse return false;
    const pb = text(it, b.params_text) orelse return false;
    const ba = text(it, a.body) orelse return false;
    const bb = text(it, b.body) orelse return false;
    return eql(u8, pa, pb) and eql(u8, ba, bb);
}

/// The template for a `proc` of the child `it` with the words
/// `params_v` and `body`, run by the command `site` in the namespace
/// `space`, or null for a root, which makes its own proc. A miss makes
/// the template under the owner of the root, so a child allocates the
/// same on a hit and on a miss. A bad parameter list fails as it does
/// in `makeProc`.
pub fn find(it: *Interp, params_v: interp.Value, body: interp.Value, site: ?*interp.Cmd, space: []const u8) Error!?*Proc {
    if (it.parent == null) return null;
    const root = rootOf(it);
    if (root.heap != it.heap) return null;
    const h = it.heap;
    var key: Proc = .{ .params = &.{}, .has_args = false, .body = body, .params_text = params_v };
    if (site) |c| try @import("infoframe.zig").procOrigin(it, &key, c);
    key.ns = try it.internNs(space);
    const hash = hashOf(it, &key) orelse return null;
    try h.tuses.ensureUnusedCapacity(h.backing, 1);
    const gop = try root.proc_templates.getOrPut(h.backing, hash);
    if (!gop.found_existing) gop.value_ptr.* = null;
    var at = gop.value_ptr.*;
    while (at) |t| : (at = t.next_template) {
        if (same(it, t, &key)) return t;
    }
    // The template belongs to the root: it lives as long as a command
    // uses it, also after the child that made it.
    const keep = h.own;
    h.setOwner(root.mem_own);
    defer h.setOwner(keep);
    // The template keeps copies of its texts, so it keeps no block of
    // the child alive: a child that made it and a child that found it
    // leave the same garbage.
    const a = it.alloc();
    const pt = try a.dupe(u8, text(it, params_v) orelse return null);
    const bt = try a.dupe(u8, text(it, body) orelse return null);
    const t = try @import("cmds.zig").makeProc(it, .{ .str = pt }, .{ .str = bt });
    t.file = try a.dupe(u8, key.file);
    t.line = key.line;
    t.body_source = try a.dupe(u8, key.body_source);
    // The value of the body is often the body itself: `info frame` then
    // finds a command of the body by its address.
    t.body_value = if (std.mem.eql(u8, key.body_value, bt)) bt else try a.dupe(u8, key.body_value);
    t.ns = key.ns;
    t.template = true;
    t.next_template = gop.value_ptr.*;
    gop.value_ptr.* = t;
    return t;
}

/// Charges the use of the template `t` by the command `c` of `it`. A
/// child whose charge fails gets a private copy, as its own proc.
pub fn used(it: *Interp, c: *Command, t: *Proc) Error!void {
    const h = it.heap;
    const size = sizeOf(t);
    if (!h.chargeExtra(size)) {
        c.impl = .{ .proc = try copy(it, t) };
        return;
    }
    h.tuses.appendAssumeCapacity(.{ .command = c, .owner = h.own, .size = size });
}

/// The proc of command `c` that `it` can write: a template gives the
/// command a private copy first.
pub fn own(it: *Interp, c: *Command) Error!*Proc {
    const t = c.impl.proc;
    if (!t.template) return t;
    const p = try copy(it, t);
    c.impl = .{ .proc = p };
    return p;
}

/// A private copy of the template `t`, in the memory of `it`.
pub fn copy(it: *Interp, t: *const Proc) Error!*Proc {
    const p = try it.alloc().create(Proc);
    p.* = t.*;
    p.template = false;
    p.next_template = null;
    p.script = null;
    p.code = null;
    return p;
}

/// After a mark: gives back the charge of each command that the mark did
/// not reach, and drops from the table of `root` each template that the
/// mark did not reach.
pub fn sweep(root: *Interp, h: *Heap) void {
    var keep: usize = 0;
    for (h.tuses.items) |u| {
        if (heap_mod.isMarked(h, @intFromPtr(u.command))) {
            h.tuses.items[keep] = u;
            keep += 1;
            continue;
        }
        h.unchargeExtra(u.size, u.owner);
    }
    h.tuses.shrinkRetainingCapacity(keep);
    if (root.proc_templates.count() == 0) return;
    var it = root.proc_templates.iterator();
    while (it.next()) |e| {
        var link = e.value_ptr;
        while (link.*) |t| {
            if (heap_mod.isMarked(h, @intFromPtr(t))) {
                link = &t.next_template;
            } else link.* = t.next_template;
        }
    }
}

/// Forgets each template of `root`, for a reset or a compaction of its
/// heap. A command keeps its template, which stays a valid proc.
pub fn forget(root: *Interp) void {
    root.proc_templates.clearRetainingCapacity();
}
