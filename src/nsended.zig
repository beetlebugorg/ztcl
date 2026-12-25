//! The namespaces that `namespace delete` ended while a script ran in them.
//!
//! As in Tcl, such a namespace stays until its last frame ends. `ns.zig`
//! keeps the list `Interp.spaces.dying`, and `leftDying` ends each entry
//! that no frame needs. A walk of all frames for each entry at each return
//! is slow, so an entry keeps what holds it: a frame that runs (`at`), or a
//! coroutine that waits (`holder`). Only the end of the frame, or a switch
//! to the coroutine, makes a new walk necessary.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("interp/interp.zig");
const ns = @import("ns.zig");
const coro = @import("coro.zig");
const Interp = interp.Interp;

/// One of the namespaces that had the name `name`: the one of the table, or
/// an ended one that still runs. A script can delete a namespace that runs
/// and make it again, so a frame of one is no frame of the other. The
/// address of the name in a frame tells them apart.
pub const Generation = struct {
    name: []const u8,
    ended: bool = false,

    /// True when `space` is this namespace or a child of it.
    pub fn has(g: Generation, it: *const Interp, space: []const u8) bool {
        if (!ns.within(space, g.name)) return false;
        for (it.spaces.dying.items) |d| {
            if (g.ended and d.name.ptr == g.name.ptr) continue;
            if (d.name.ptr == space.ptr) return false;
            for (d.names) |n| if (n.ptr == space.ptr) return false;
        }
        if (!g.ended or !it.spaces.names.contains(g.name)) return true;
        const live = it.spaces.names.getKey(space) orelse return true;
        return live.ptr != space.ptr;
    }
};

/// True when a script runs in the namespace `d` or a child of it: the
/// current namespace `now`, or a frame, as a proc of `d` that calls a proc
/// of another namespace. The namespace still runs, as the activation count
/// of Tcl. The levels of `info frame` have each frame, also one that
/// `uplevel`, `next`, or an event script hides. Each coroutine has its own
/// levels. A coroutine that waits goes to `entry.holder`, and a frame that
/// runs to `entry.at`, so the namespace costs no more checks until this
/// coroutine runs or this frame ends.
pub fn runs(it: *Interp, d: Generation, now: []const u8, entry: ?*ns.Dying) bool {
    if (framesIn(it, it.frame, it.levels, d)) |f| {
        if (entry) |e| {
            e.at = f;
            e.at_coro = it.coro;
        }
        return true;
    }
    if (d.has(it, now)) return true;
    // While a coroutine runs, its record has the state of its resumer.
    var c = it.coro;
    while (c) |x| : (c = x.prev) {
        if (framesIn(it, x.saved.frame, x.saved.levels, d)) |f| {
            if (entry) |e| {
                e.at = f;
                e.at_coro = x.prev;
            }
            return true;
        }
        if (d.has(it, x.saved.ns)) return true;
    }
    if (!coro.canHold(it, d.name)) return false;
    c = it.coro_live;
    while (c) |x| : (c = x.next_live) if (counted(x) and !x.running and (d.has(it, x.saved.ns) or framesIn(it, x.saved.frame, x.saved.levels, d) != null)) {
        if (entry) |e| {
            e.holder = x;
            x.holds_ended = true;
        }
        return true;
    };
    return false;
}

/// The count of the waiting coroutines that `runs` looked at, for a test.
threadlocal var looks: usize = 0;

inline fn counted(_: *const coro.Coro) bool {
    if (@import("builtin").is_test) looks += 1;
    return true;
}

/// The count of the walks of `framesIn`, for a test.
threadlocal var walks: usize = 0;

/// The coroutine `c` runs now, so the namespaces that it held need a check.
pub fn released(it: *Interp, c: *const coro.Coro) void {
    for (it.spaces.dying.items) |*d| if (d.holder == c) {
        d.holder = null;
    };
}

/// The frame `f` ends, so the namespaces that it held need a check.
pub fn frameEnds(it: *Interp, f: *const interp.Frame) void {
    for (it.spaces.dying.items) |*d| if (d.at == f) {
        d.at = null;
    };
}

/// The coroutine `c` ended, and no frame of it holds a namespace now.
pub fn coroEnds(it: *Interp, c: *const coro.Coro) void {
    for (it.spaces.dying.items) |*d| if (d.at != null and d.at_coro == c) {
        d.at = null;
        it.spaces.leaving = true;
    };
}

/// The namespace `space` ended or starts again: a frame in it can now belong
/// to another entry with the same name, or a name above or below it.
pub fn forgetHolders(it: *Interp, space: []const u8) void {
    for (it.spaces.dying.items) |*d| if (ns.within(space, d.name) or ns.within(d.name, space)) {
        d.holder = null;
        d.at = null;
        it.spaces.leaving = true;
    };
}

/// True when the script that runs now is in a deleted namespace, also when
/// a new namespace has the same name: the address of the name tells them
/// apart.
pub fn inEnded(it: *const Interp) bool {
    for (it.spaces.dying.items) |d| {
        if (d.name.ptr == it.ns.ptr) return true;
        for (d.names) |n| if (n.ptr == it.ns.ptr) return true;
    }
    return false;
}

/// The frame of the code of a level.
pub fn frameOf(lv: *interp.Level) ?*const interp.Frame {
    return switch (lv.kind) {
        .proc, .lambda, .method => @alignCast(@fieldParentPtr("lv", lv)),
        .script, .words => lv.frame,
    };
}

/// A frame of the chain `top`, or of the levels, that is in `d`.
fn framesIn(it: *const Interp, top: *interp.Frame, levels: ?*interp.Level, d: Generation) ?*const interp.Frame {
    if (@import("builtin").is_test) walks += 1;
    var f: ?*interp.Frame = top;
    while (f) |x| : (f = x.parent) if (d.has(it, x.space)) return x;
    var l = levels;
    while (l) |lv| : (l = lv.next) {
        const x = frameOf(lv) orelse continue;
        if (d.has(it, x.space)) return x;
    }
    return null;
}

/// Ends the namespaces that `namespace delete` left while they ran,
/// once the current namespace `now` is outside them.
pub fn leftDying(it: *Interp, now: []const u8) void {
    var k: usize = 0;
    // The entries that only a coroutine that waits holds.
    var parked: usize = 0;
    defer it.spaces.leaving = parked < it.spaces.dying.items.len;
    while (k < it.spaces.dying.items.len) {
        const d = &it.spaces.dying.items[k];
        // The coroutine of the frame waits: the frame stays until it runs.
        if (d.at != null and d.holder == null) if (d.at_coro) |c| if (!c.running) {
            d.holder = c;
            c.holds_ended = true;
        };
        if (d.holder != null or d.at != null or runs(it, .{ .name = d.name, .ended = true }, now, d)) {
            parked += @intFromBool(d.holder != null);
            k += 1;
            continue;
        }
        ns.endDying(it, it.spaces.dying.swapRemove(k)) catch {};
        // A script of the end can change the list.
        k = 0;
        parked = 0;
    }
}

test "each ended namespace that a coroutine holds costs one look for each switch (ztcl#2599)" {
    if (!coro.supported or comptime !@import("features.zig").on("oo")) return error.SkipZigTest;
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    looks = 0;
    // The coroutines wait in a method of an object that has ended. The end
    // of one frees one object, so no other object needs a new check.
    const left = try it.eval(
        \\oo::class create A {method w {} {yield; set x 1}}
        \\for {set i 0} {$i < 40} {incr i} {A create o$i; coroutine c$i o$i w; o$i destroy}
        \\for {set i 0} {$i < 40} {incr i} {c$i}
        \\llength [info class instances A]
    );
    try std.testing.expectEqualStrings("0", try it.str(left));
    try std.testing.expect(looks > 0 and looks < 2 * 40 * 40);
    try std.testing.expectEqual(0, it.spaces.dying.items.len);
}

test "yieldto fails in a deleted namespace, and not in a new one of the same name" {
    if (!coro.supported) return error.SkipZigTest;
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const got = try it.eval(
        \\namespace eval A {proc g {} {namespace delete ::A; namespace eval ::A {}; yieldto string cat x}}
        \\lappend r [catch {coroutine c A::g} e] $e
        \\proc h {} {yield; namespace eval ::A {yieldto string cat x}}
        \\coroutine d h; namespace delete A; namespace eval A {}
        \\lappend r [catch d e] $e
    );
    try std.testing.expectEqualStrings("1 {yieldto called in deleted namespace} 0 x", try it.str(got));
}

test "an ended namespace costs no walk while the frame that holds it runs (ztcl#2599)" {
    if (comptime !@import("features.zig").on("oo")) return error.SkipZigTest;
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    walks = 0;
    // Each method ends its object and calls a method of a new one, so 60
    // ended objects wait for their frames. A check of each one at each
    // return needs 1,800 walks, and the list needs 5 for each object. The
    // depth is 60, because a level has about 43 KB of native stack in a Debug
    // build with no JIT: 200 levels went over `max_native` (5 MB) there, and
    // the script failed with "too many nested evaluations".
    const n = 60;
    const left = try it.eval(
        \\oo::class create A {method nest {k n} {my destroy; if {$k < $n} {[A new] nest [expr {$k + 1}] $n}; set y 1}}
        \\[A new] nest 1 60
        \\llength [info class instances A]
    );
    try std.testing.expectEqualStrings("0", try it.str(left));
    try std.testing.expect(walks >= n and walks < 10 * n);
    try std.testing.expectEqual(0, it.spaces.dying.items.len);
}

test "a frame of a coroutine holds an ended namespace until it ends (ztcl#2599)" {
    if (!coro.supported or comptime !@import("features.zig").on("oo")) return error.SkipZigTest;
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // The object ends in the coroutine, which then waits. One coroutine
    // runs to its end, and `rename` ends the other one.
    const got = try it.eval(
        \\oo::class create A {method w {} {my destroy; yield; lappend ::log [llength [info class instances A]]; yield}}
        \\foreach i {1 2} {A create o$i; coroutine c$i o$i w}
        \\set log {}; c1; lappend log [llength [info class instances A]]; c1; lappend log [llength [info class instances A]]
        \\rename c2 {}; lappend log [llength [info class instances A]]
    );
    try std.testing.expectEqualStrings("0 0 0 0", try it.str(got));
    try std.testing.expectEqual(0, it.spaces.dying.items.len);
}
