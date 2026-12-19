//! Helpers of the unit tests of several files: the result of a script
//! as text, a fake clock of the event loop, and the folders of a test.
//!
//! A test that makes a folder in `.zig-cache` passes its script or path
//! through `own`, which adds the pid of the test program to each name
//! `ztcl-NAME` after `.zig-cache/` or `.zig-cache ` (the form of `file
//! join`). Two test programs of one tree at the same time then use
//! their own folders: with one name, the start of a test in one deleted
//! the folder of the other.
//!
//! `eval` prints the script and its error when the script fails, so the
//! log of a failed test shows which script failed. The fake clock starts
//! at 0 and moves only when the event loop sleeps, so a test of timers
//! runs at once and gives the same result each time. The tests of one
//! process run one at a time, so they share the clock: a test that reads
//! it sets it to 0 first.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const Interp = @import("interp/interp.zig").Interp;

/// The result of `script` as text.
pub fn eval(it: *Interp, script: []const u8) ![]const u8 {
    const v = it.eval(script) catch |e| {
        std.debug.print("error in {s}: {s}\n", .{ script, it.str(it.result) catch "" });
        return e;
    };
    return it.str(v);
}

/// The id of the test program.
pub fn pid() u32 {
    if (@import("builtin").os.tag == .windows) return GetCurrentProcessId();
    if (@import("builtin").os.tag == .wasi) return 0;
    return @intCast(@import("sys.zig").os.getpid());
}
extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) u32;

/// `text` with the pid of the test program after each folder name
/// `ztcl-NAME` of `.zig-cache`, in memory of `a`.
pub fn own(a: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < text.len) {
        const at = std.mem.indexOfPos(u8, text, i, ".zig-cache") orelse break;
        var j = at + ".zig-cache".len;
        if (j < text.len and (text[j] == '/' or text[j] == ' ') and std.mem.startsWith(u8, text[j + 1 ..], "ztcl-")) {
            j += 1;
            while (j < text.len and (std.ascii.isAlphanumeric(text[j]) or text[j] == '-' or text[j] == '_')) j += 1;
            try out.appendSlice(a, text[i..j]);
            try out.print(a, "-{d}", .{pid()});
        } else try out.appendSlice(a, text[i..j]);
        i = j;
    }
    try out.appendSlice(a, text[i..]);
    return out.toOwnedSlice(a);
}

/// `own` with no `.zig-cache/` before each name, for an interpreter whose
/// root folder is `.zig-cache`. The root opens the folder through a link,
/// so the jail stays inside the cache when `.zig-cache` links to a shared
/// cache, as in the worktrees of `./dev start` (#2375).
pub fn ownIn(a: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error![]const u8 {
    const t = try own(a, text);
    defer a.free(t);
    return std.mem.replaceOwned(u8, a, t, ".zig-cache/", "");
}

/// Deletes the folder `.zig-cache/NAME-PID` of `own`, with its content.
pub fn removeOwn(comptime name: []const u8) void {
    var h: Interp = undefined;
    h.init(std.heap.page_allocator) catch return;
    defer h.deinit();
    h.allow(@backingInt(@import("caps.zig").Capability.file)) catch return;
    @import("fsroot.zig").setHost(&h) catch return;
    const script = own(h.alloc(), "file delete -force .zig-cache/" ++ name) catch return;
    _ = h.eval(script) catch {};
}

test "own adds the pid to each folder of .zig-cache" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const want = try std.fmt.allocPrint(a, "file delete .zig-cache/ztcl-x-{d}/a.txt; file join .zig-cache ztcl-y_2-{d}; .zig-cache/tmp/k", .{ pid(), pid() });
    try std.testing.expectEqualStrings(want, try own(a, "file delete .zig-cache/ztcl-x/a.txt; file join .zig-cache ztcl-y_2; .zig-cache/tmp/k"));
}

test "ownIn drops the folder .zig-cache" {
    const a = std.testing.allocator;
    const got = try ownIn(a, "file delete .zig-cache/ztcl-x/a.txt");
    defer a.free(got);
    const want = try std.fmt.allocPrint(a, "file delete ztcl-x-{d}/a.txt", .{pid()});
    defer a.free(want);
    try std.testing.expectEqualStrings(want, got);
}

/// The time of the fake clock, in microseconds.
pub var clock: i64 = 0;

pub fn now(_: ?*anyopaque) i64 {
    return clock;
}

pub fn sleep(_: ?*anyopaque, micros: i64) void {
    clock += micros;
}

/// Gives `it` the fake clock as the clock of its event loop.
pub fn fakeEvents(it: *Interp) void {
    it.hosts.event = .{ .now = now, .sleep = sleep };
}
