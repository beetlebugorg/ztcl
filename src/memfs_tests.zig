//! Tests of the file system in memory (`memfs.zig`): the file commands
//! and the file channels in a root in memory, their errors, the memory
//! limit, the capability, and the load and the reports of the embedder.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const memfs = @import("memfs.zig");
const cap = tcl.interp.Capability;

const ev = @import("testkit.zig").eval;

/// The reports of `Hooks.changed`, as one text.
const Log = struct {
    text: std.ArrayList(u8) = .empty,
    last: [512]u8 = undefined,

    fn changed(ctx: ?*anyopaque, path: []const u8) void {
        const l: *Log = @ptrCast(@alignCast(ctx.?));
        l.text.appendSlice(std.testing.allocator, path) catch return;
        l.text.append(std.testing.allocator, ' ') catch return;
    }

    fn now(_: ?*anyopaque) i64 {
        return 1700000000;
    }

    fn hooks(l: *Log) memfs.Hooks {
        return .{ .ctx = l, .changed = changed, .now = now };
    }

    /// The reports since the last call, in a copy: a clear of the list
    /// makes its bytes undefined.
    fn take(l: *Log) []const u8 {
        const t = std.mem.trimEnd(u8, l.text.items, " ");
        @memcpy(l.last[0..t.len], t);
        l.text.clearRetainingCapacity();
        return l.last[0..t.len];
    }
};

fn evalError(it: *tcl.Interp, script: []const u8) ![]const u8 {
    if (it.eval(script)) |_| return error.TestUnexpectedResult else |_| {}
    return it.str(it.result);
}

test "memfs: the file commands are absent by default, and file needs the capability file" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try memfs.mount(&it, .{});
    try std.testing.expect(it.findCommand("file") == null);
    try std.testing.expect(it.findCommand("glob") == null);
    try std.testing.expect(it.findCommand("open") == null);
    try std.testing.expectError(error.TclError, it.eval("open /a.txt w"));
    // As in the jail of a host: channels gives open, and file gives file
    // and glob.
    try it.allow(@backingInt(cap.channels));
    try std.testing.expect(it.findCommand("file") == null);
    try std.testing.expect(it.findCommand("glob") == null);
}

test "memfs: write, read, append, seek, and the size" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try memfs.mount(&it, .{});
    try it.allow(@backingInt(cap.file) | @backingInt(cap.channels));
    try std.testing.expectEqualStrings("hello world", try ev(&it, "set f [open /a.txt w]; puts -nonewline $f hello; close $f; set f [open a.txt a]; puts -nonewline $f { world}; close $f; set f [open /a.txt]; set d [read $f]; close $f; set d"));
    try std.testing.expectEqualStrings("11 1 0", try ev(&it, "list [file size /a.txt] [file isfile /a.txt] [file isdirectory /a.txt]"));
    try std.testing.expectEqualStrings("world 6", try ev(&it, "set f [open /a.txt r+]; seek $f 6; set w [read $f]; seek $f -5 end; set t [tell $f]; close $f; list $w [expr {$t - 0}]"));
    try std.testing.expectEqualStrings("hello", try ev(&it, "set f [open /a.txt r+]; chan truncate $f 5; close $f; set f [open /a.txt]; set d [read $f]; close $f; set d"));
    try std.testing.expectEqualStrings("", try ev(&it, "set f [open /a.txt w]; close $f; set f [open /a.txt]; set d [read $f]; close $f; set d"));
}

test "seek to an offset below the smallest integer is an error (#2599)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try memfs.mount(&it, .{});
    try it.allow(@backingInt(cap.file) | @backingInt(cap.channels));
    // The read buffer has the second line, so the place of the script is
    // before the place of the file.
    try std.testing.expectEqualStrings("1 {POSIX EINVAL {invalid argument}}", try ev(&it, "set f [open /a.txt w+]; puts $f aa\\nbb; seek $f 0; gets $f; set r [catch {seek $f -9223372036854775808 current} m o]; close $f; list $r [dict get $o -errorcode]"));
}

test "memfs: folders, glob, rename, copy, and delete" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try memfs.mount(&it, .{});
    try it.allow(@backingInt(cap.file) | @backingInt(cap.channels));
    _ = try ev(&it, "file mkdir /data/photos; foreach n {b a c} {set f [open /data/$n.json w]; puts $f $n; close $f}");
    try std.testing.expectEqualStrings("/data/a.json /data/b.json /data/c.json", try ev(&it, "lsort [glob /data/*.json]"));
    try std.testing.expectEqualStrings("a.json b.json c.json photos", try ev(&it, "lsort [glob -tails -directory /data *]"));
    // A write to a new file, then a rename over the old one, as a store does.
    try std.testing.expectEqualStrings("new", try ev(&it, "set f [open /data/a.json.new w]; puts -nonewline $f new; close $f; file rename -force /data/a.json.new /data/a.json; set f [open /data/a.json]; set d [read $f]; close $f; set d"));
    try std.testing.expectEqualStrings("0", try ev(&it, "file exists /data/a.json.new"));
    try std.testing.expectEqualStrings("b\n", try ev(&it, "file copy /data/b.json /data/photos/b.json; set f [open /data/photos/b.json]; set d [read $f]; close $f; set d"));
    try std.testing.expectEqualStrings("1 0", try ev(&it, "file rename /data/photos /data/pictures; list [file exists /data/pictures/b.json] [file exists /data/photos]"));
    try std.testing.expectEqualStrings("0", try ev(&it, "file delete -force /data; file exists /data"));
    try std.testing.expectEqualStrings("", try ev(&it, "glob -nocomplain /*"));
}

test "memfs: cd, pwd, and relative paths" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try memfs.mount(&it, .{});
    try it.allow(@backingInt(cap.file) | @backingInt(cap.channels));
    try std.testing.expectEqualStrings("/sub 1", try ev(&it, "file mkdir sub; cd sub; set f [open x.txt w]; close $f; list [pwd] [file exists /sub/x.txt]"));
}

test "memfs: the errors of the jail" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try memfs.mount(&it, .{});
    try it.allow(@backingInt(cap.file) | @backingInt(cap.channels));
    _ = try ev(&it, "file mkdir /d/e; set f [open /d/f.txt w]; close $f");
    try std.testing.expectEqualStrings("couldn't open \"/nope.txt\": no such file or directory", try evalError(&it, "open /nope.txt"));
    try std.testing.expectEqualStrings("POSIX ENOENT {no such file or directory}", try ev(&it, "set ::errorCode"));
    try std.testing.expectEqualStrings("POSIX EEXIST {file already exists}", try ev(&it, "catch {open /d/f.txt {WRONLY CREAT EXCL}}; set ::errorCode"));
    try std.testing.expectEqualStrings("POSIX EISDIR {illegal operation on a directory}", try ev(&it, "catch {open /d w}; set ::errorCode"));
    try std.testing.expectEqualStrings("POSIX ENOTDIR {not a directory}", try ev(&it, "catch {open /d/f.txt/x w}; set ::errorCode"));
    try std.testing.expectEqualStrings("1", try ev(&it, "catch {file delete /d}"));
    try std.testing.expectEqualStrings("1", try ev(&it, "file exists /d/e"));
    try std.testing.expectEqualStrings("1", try ev(&it, "catch {open ../../x w}"));
    try std.testing.expectEqualStrings("1", try ev(&it, "catch {file rename /d /d/e/inner}"));
}

test "memfs: the bytes count in the memory limit" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try memfs.mount(&it, .{});
    try it.allow(@backingInt(cap.file) | @backingInt(cap.channels));
    it.mem_limit = 8 << 20;
    const before = it.counter.used;
    _ = try ev(&it, "set f [open /big w]; puts -nonewline $f [string repeat x 1000000]; close $f; unset -nocomplain f");
    try std.testing.expect(it.counter.used >= before + 1_000_000);
    try std.testing.expect(it.eval("set f [open /huge w]; fconfigure $f -buffering none; for {set i 0} {$i < 40} {incr i} {puts -nonewline $f [string repeat y 1000000]}") == error.TclError);
}

test "memfs: the load and the reports of the embedder" {
    var log: Log = .{};
    defer log.text.deinit(std.testing.allocator);
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const fs = try memfs.mount(&it, log.hooks());
    try memfs.load(fs, "store/collection.json", "{}", 5);
    try memfs.loadDir(fs, "store/photos");
    try it.allow(@backingInt(cap.file) | @backingInt(cap.channels));
    try std.testing.expectEqualStrings("{{}} 5 1", try ev(&it, "set f [open /store/collection.json]; set d [read $f]; close $f; list $d [file mtime /store/collection.json] [file isdirectory /store/photos]"));
    try std.testing.expectEqualStrings("", log.take());
    _ = try ev(&it, "set f [open /store/sets.json w]; puts -nonewline $f {[]}; close $f");
    try std.testing.expectEqualStrings("store/sets.json", log.take());
    try std.testing.expectEqualStrings("[]", memfs.get(fs, "store/sets.json").?.data);
    try std.testing.expectEqual(@as(i64, 1700000000), memfs.get(fs, "/store/sets.json").?.mtime);
    _ = try ev(&it, "file mkdir /store/new");
    try std.testing.expectEqualStrings("store/new", log.take());
    _ = try ev(&it, "file rename /store/photos /store/pictures");
    try std.testing.expectEqualStrings("store/photos store/pictures", log.take());
    try std.testing.expect(memfs.get(fs, "store/photos") == null);
    _ = try ev(&it, "file delete /store/sets.json");
    try std.testing.expectEqualStrings("store/sets.json", log.take());
    try std.testing.expect(memfs.get(fs, "store/sets.json") == null);
    // A channel that reads reports nothing.
    _ = try ev(&it, "set f [open /store/collection.json]; read $f; close $f");
    try std.testing.expectEqualStrings("", log.take());
}

test "memfs: ztcl::file sync reports a written file before the close" {
    var log: Log = .{};
    defer log.text.deinit(std.testing.allocator);
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const fs = try memfs.mount(&it, log.hooks());
    try it.allow(@backingInt(cap.file) | @backingInt(cap.channels));
    _ = try ev(&it, "set f [open /a.txt w]; puts -nonewline $f hi; ztcl::file sync $f");
    try std.testing.expectEqualStrings("a.txt", log.take());
    try std.testing.expectEqualStrings("hi", memfs.get(fs, "a.txt").?.data);
    _ = try ev(&it, "close $f");
    try std.testing.expectEqualStrings("", log.take());
}

test "memfs: a child interpreter shares the root" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try memfs.mount(&it, .{});
    _ = try ev(&it, "set x 1");
    var child: tcl.Interp = undefined;
    try child.init(std.testing.allocator);
    defer child.deinit();
    try tcl.fsroot.shareRoot(&it, &child);
    try it.allow(@backingInt(cap.file) | @backingInt(cap.channels));
    try child.allow(@backingInt(cap.file) | @backingInt(cap.channels));
    _ = try ev(&it, "set f [open /a.txt w]; puts -nonewline $f {from the parent}; close $f");
    try std.testing.expectEqualStrings("from the parent", try ev(&child, "set f [open /a.txt]; set d [read $f]; close $f; set d"));
}
