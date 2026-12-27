//! The objects of the native path that cross the bridge with no copy
//! (docs/dev/api-layers.md, "Reference counts"):
//!
//! - A list of ztcl goes to C as a list object, a byte array as a byte
//!   array, and a tensor as an object of the type "ztcl". A `Box` holds the value and
//!   its interp, and pins the value (`Interp.hold`) until `TclFreeObj`
//!   frees the internal form. The text is made only when C asks for it.
//!   A list object keeps its box in `rep.two.p2` until C reads its
//!   elements (`obj.listRep`): then it makes the element objects, one
//!   level at a time, and lets the value go. A package that checks the
//!   name "list" of the type sees a list, as in Tcl. A byte array does
//!   the same with its bytes (`obj.byteRep`): `_tkinter` of Python
//!   compares the type, and gives `bytes` for it (ztk#2515).
//! - Back in ztcl, an object that still holds its value gives it, with
//!   no copy. A byte array of C becomes a byte array of ztcl, with one
//!   copy.
//! - An object of a type of a package becomes text in ztcl, and ztcl
//!   keeps the object: a table maps the address of the text to the
//!   object, with one reference. When the same text goes back to C, C
//!   gets the same object with its type. After a collection frees the
//!   text, the reference goes at the next crossing.
//!
//! The boxes and the table are per thread, as the interps of a thread.
//! When an interp goes, its objects keep their text and lose the value.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const obj = @import("obj.zig");
const host = @import("host.zig");
const zside = @import("zside.zig");
const interp_mod = @import("../interp/interp.zig");
const heap_mod = @import("../heap.zig");
const gc = @import("../gc.zig");
const value = @import("../value.zig");
const Value = value.Value;
const Interp = interp_mod.Interp;
pub const Obj = obj.Obj;
pub const text = obj.text;
const gpa = std.heap.c_allocator;
const panicText = obj.panicText;

const Box = struct {
    o: *Obj,
    it: *Interp,
    v: Value,
    prev: ?*Box = null,
    next: ?*Box = null,
};

/// The boxes of this thread, so a dying interp can let its objects go.
threadlocal var boxes: ?*Box = null;

pub const value_type: obj.ObjType = .{ .name = "ztcl", .free = &free, .dup = &dup, .update = &update, .set_from_any = null };

fn boxOf(o: *Obj) *Box {
    return @ptrCast(@alignCast(o.rep.two.p1.?));
}

fn link(o: *Obj, it: *Interp, v: Value) *Box {
    it.hold(v) catch panicText("out of memory");
    const b = gpa.create(Box) catch panicText("out of memory");
    b.* = .{ .o = o, .it = it, .v = v, .next = boxes };
    if (boxes) |n| n.prev = b;
    boxes = b;
    return b;
}

fn unlink(b: *Box) void {
    if (b.prev) |p| p.next = b.next else boxes = b.next;
    if (b.next) |n| n.prev = b.prev;
    b.it.release(b.v);
    gpa.destroy(b);
}

/// A new object with no reference for the value `v` of `it`: a list
/// object for a list, a byte array for a byte array, else an object of
/// the type "ztcl".
pub fn objOf(it: *Interp, v: Value) *Obj {
    obj.list_hooks = &hooks;
    const o = obj.newObj();
    o.bytes = null;
    if (v == .list) {
        const l = gpa.create(obj.ListRep) catch panicText("out of memory");
        l.* = .{};
        o.typePtr = &obj.list_type;
        o.rep = .{ .two = .{ .p1 = l, .p2 = link(o, it, v) } };
    } else if (v == .bytes) {
        obj.setByteRep(o, &.{});
        o.rep.two.p2 = link(o, it, v);
    } else {
        o.typePtr = &value_type;
        o.rep = .{ .two = .{ .p1 = link(o, it, v), .p2 = null } };
    }
    return o;
}

/// The box of `o`, or null when it holds no value.
fn boxIn(o: *const Obj) ?*Box {
    if (o.typePtr == &value_type) return @ptrCast(@alignCast(o.rep.two.p1.?));
    if (o.typePtr == &obj.list_type or o.typePtr == &obj.bytes_type) if (o.rep.two.p2) |p| return @ptrCast(@alignCast(p));
    return null;
}

/// True when `o` crosses back to ztcl as its object: it holds a value,
/// it is a byte array, or it has a type of a package.
pub fn crosses(o: *const Obj) bool {
    return boxIn(o) != null or obj.isByteArray(o) or isPackageType(o);
}

/// The value of `o` for `it`, or null when `o` holds no value of the
/// heap of `it`.
pub fn valueOf(it: *Interp, o: *Obj) ?Value {
    const b = boxIn(o) orelse return null;
    return if (b.it.heap == it.heap) b.v else null;
}

/// The value of an object that crosses (`crosses`), for `it`.
pub fn valueIn(it: *Interp, o: *Obj) interp_mod.Error!Value {
    if (valueOf(it, o)) |v| return v;
    if (obj.isByteArray(o)) return value.newBytes(it.alloc(), try it.alloc().dupe(u8, obj.byteRep(o).data.items));
    return hold(it, o, text(o));
}

fn free(o: *Obj) callconv(.c) void {
    unlink(boxIn(o).?);
}

fn dup(src: *Obj, dst: *Obj) callconv(.c) void {
    const b = boxIn(src).?;
    dst.rep = .{ .two = .{ .p1 = link(dst, b.it, b.v), .p2 = null } };
    dst.typePtr = &value_type;
}

/// Sets the text of `o` from its value.
fn update(o: *Obj) callconv(.c) void {
    const b = boxIn(o).?;
    const s = b.it.str(b.v) catch panicText("out of memory");
    obj.setText(o, zside.toModified(b.it, s) catch panicText("out of memory"));
}

const hooks: obj.ListHooks = .{ .fill = &fill, .text = &update, .drop = &drop, .bytes = &fillBytes };

/// Makes the element objects of the list object `o`, and lets its value
/// go. Each element crosses as it does in a call.
fn fill(o: *Obj, l: *obj.ListRep) void {
    const b = boxIn(o).?;
    const vals = b.v.list.items();
    l.items.ensureTotalCapacity(gpa, vals.len) catch panicText("out of memory");
    for (vals) |e| {
        const eo = host.objOf(zside.argOf(b.it, e) catch panicText("out of memory"));
        obj.incr(eo);
        l.items.appendAssumeCapacity(eo);
    }
    o.rep.two.p2 = null;
    unlink(b);
}

fn fillBytes(o: *Obj, r: *obj.ByteRep) void {
    const b = boxIn(o).?;
    r.data.appendSlice(gpa, b.v.bytes.data) catch panicText("out of memory");
    o.rep.two.p2 = null;
    unlink(b);
}

fn drop(p: *anyopaque) void {
    unlink(@ptrCast(@alignCast(p)));
}

/// Lets the objects of `it` go: a list object makes its elements, a
/// byte array copies its bytes, and each other object keeps its text and loses its value. The root interp
/// of a heap also lets go of the objects of packages that its values
/// hold. `cext.drop` calls it.
pub fn forget(it: *Interp) void {
    var p = boxes;
    while (p) |b| {
        p = b.next;
        if (b.it != it) continue;
        if (b.o.typePtr == &obj.list_type) {
            _ = obj.listRep(b.o);
            continue;
        }
        if (b.o.typePtr == &obj.bytes_type) {
            _ = obj.byteRep(b.o);
            continue;
        }
        _ = obj.text(b.o);
        b.o.typePtr = null;
        unlink(b);
    }
    if (it.parent != null) return;
    var e = held.iterator();
    while (e.next()) |x| {
        if (x.value_ptr.heap != it.heap) continue;
        dead.append(gpa, x.value_ptr.o) catch panicText("out of memory");
        held.removeByPtr(x.key_ptr);
    }
    drain();
}

// ---- The objects of packages that ztcl holds ----

const Held = struct { o: *Obj, len: usize, heap: *heap_mod.Heap };

/// The objects of packages that values of ztcl hold, by the address of
/// their text in the heap.
threadlocal var held: std.AutoHashMapUnmanaged(usize, Held) = .empty;
/// The objects whose text a collection freed: they lose the reference
/// of ztcl at the next crossing, outside the collection.
threadlocal var dead: std.ArrayList(*Obj) = .empty;

/// True for an object of a type of a package: not a type of libztcl.
pub fn isPackageType(o: *const Obj) bool {
    const t = o.typePtr orelse return false;
    inline for (.{ &obj.wide_type, &obj.big_type, &obj.double_type, &obj.bignum_type, &obj.list_type, &obj.bytes_type, &obj.index_type, &value_type, &@import("lists.zig").dict_type, &@import("strings.zig").string_type, &@import("fs.zig").path_type }) |x| {
        if (t == x) return false;
    }
    return true;
}

/// The text of the object `o` of a package, as a value of `it` that
/// holds `o`.
pub fn hold(it: *Interp, o: *Obj, s: []const u8) interp_mod.Error!Value {
    drain();
    const v = try zside.fromModified(it, s, true);
    if (v.len == 0) return Value.empty;
    gc.weak_hook = &sweep;
    try held.put(gpa, @intFromPtr(v.ptr), .{ .o = o, .len = v.len, .heap = it.heap });
    obj.incr(o);
    return .{ .str = v };
}

/// The object of a package that the text `s` of `it` holds, or null.
pub fn heldOf(it: *Interp, s: []const u8) ?*Obj {
    drain();
    if (s.len == 0) return null;
    const h = held.get(@intFromPtr(s.ptr)) orelse return null;
    return if (h.len == s.len and h.heap == it.heap) h.o else null;
}

/// After the mark of a collection: the entries whose text is dead.
fn sweep(h: *heap_mod.Heap) void {
    var e = held.iterator();
    while (e.next()) |x| {
        if (x.value_ptr.heap != h or heap_mod.isMarked(h, x.key_ptr.*)) continue;
        dead.append(gpa, x.value_ptr.o) catch return;
        held.removeByPtr(x.key_ptr);
    }
}

fn drain() void {
    while (dead.pop()) |o| obj.decr(o);
}
