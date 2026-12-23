//! Tests of the zip mounts (`vfs.zig`) and the `embedded` capability.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const cap = tcl.interp.Capability;

const deflate_zip = @embedFile("testdata/zip/python-deflate.zip");
const stored_zip = @embedFile("testdata/zip/python-stored.zip");

const ev = @import("testkit.zig").eval;

fn expectEv(it: *tcl.Interp, script: []const u8, want: []const u8) !void {
    try std.testing.expectEqualStrings(want, try ev(it, script));
}

/// The error message of a script that must fail.
fn evErr(it: *tcl.Interp, script: []const u8) ![]const u8 {
    if (it.eval(script)) |_| {
        std.debug.print("no error in {s}\n", .{script});
        return error.TestUnexpectedResult;
    } else |_| return it.str(it.result);
}

fn embedded(it: *tcl.Interp) !void {
    try it.init(std.testing.allocator);
    try it.allow(@backingInt(cap.embedded));
    try tcl.vfs.mountBytes(it, "app", "", deflate_zip);
}

test "vfs: zipfs is absent by default" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    for ([_][]const u8{ "zipfs", "open", "source", "file", "glob" }) |name| try std.testing.expect(it.findCommand(name) == null);
    try it.allow(@backingInt(cap.clock) | @backingInt(cap.event));
    try std.testing.expect(it.findCommand("zipfs") == null);
}

test "vfs: source, open, and file on an embedded mount" {
    var it: tcl.Interp = undefined;
    try embedded(&it);
    defer it.deinit();
    try expectEv(&it, "source //zipfs:/app/lib/util.tcl; hello", "hello from zip");
    try expectEv(&it, "set f [open //zipfs:/app/data/big.txt]; gets $f", "line 0 of the text");
    try expectEv(&it, "gets $f", "line 1 of the text");
    try expectEv(&it, "tell $f", "38");
    try expectEv(&it, "seek $f -21 end; gets $f", "line 499 of the text");
    try expectEv(&it, "eof $f", "0");
    try expectEv(&it, "gets $f; eof $f", "1");
    try expectEv(&it, "seek $f 0; string length [read $f]", "10390");
    try expectEv(&it, "close $f", "");
    try expectEv(&it, "file exists //zipfs:/app/lib/util.tcl", "1");
    try expectEv(&it, "file exists //zipfs:/app/lib/nope.tcl", "0");
    try expectEv(&it, "file isfile //zipfs:/app/lib/util.tcl", "1");
    try expectEv(&it, "file isdirectory //zipfs:/app/lib", "1");
    try expectEv(&it, "file isdirectory //zipfs:/app", "1");
    try expectEv(&it, "file isdirectory //zipfs:/", "1");
    try expectEv(&it, "file size //zipfs:/app/data/big.txt", "10390");
    try expectEv(&it, "file type //zipfs:/app/data", "directory");
    try expectEv(&it, "file readable //zipfs:/app/empty.txt", "1");
    try expectEv(&it, "file writable //zipfs:/app/empty.txt", "0");
    try expectEv(&it, "file normalize //zipfs:/app/lib/../data/./big.txt", "//zipfs:/app/data/big.txt");
    try expectEv(&it, "file stat //zipfs:/app/lib/util.tcl s; set s(size)", "40");
    try expectEv(&it, "file dirname //zipfs:/app/lib/util.tcl", "//zipfs:/app/lib");
    try expectEv(&it, "file join //zipfs:/app lib util.tcl", "//zipfs:/app/lib/util.tcl");
    try expectEv(&it, "glob //zipfs:/app/*", "//zipfs:/app/data //zipfs:/app/empty.txt //zipfs:/app/lib");
    try expectEv(&it, "glob -directory //zipfs:/app/lib -tails *.tcl", "util.tcl");
    try expectEv(&it, "glob -types d //zipfs:/app/*", "//zipfs:/app/data //zipfs:/app/lib");
    try expectEv(&it, "glob //zipfs:/*", "//zipfs:/app");
    try tcl.vfs.mountBytes(&it, "dot", "", @embedFile("testdata/zip/python-stored.zip"));
    try expectEv(&it, "glob -directory //zipfs:/ -tails .* d*", "dot");
    try expectEv(&it, "glob -nocomplain //zipfs:/app/*.none", "");
}

test "vfs: the zipfs command" {
    var it: tcl.Interp = undefined;
    try embedded(&it);
    defer it.deinit();
    try expectEv(&it, "zipfs root", "//zipfs:/");
    try expectEv(&it, "zipfs mount", "//zipfs:/app {}");
    try expectEv(&it, "zipfs exists //zipfs:/app/lib/util.tcl", "1");
    try expectEv(&it, "zipfs exists //zipfs:/app/x", "0");
    try expectEv(&it, "lindex [zipfs info //zipfs:/app/data/big.txt] 1", "10390");
    try expectEv(&it, "zipfs list *.tcl", "//zipfs:/app/lib/util.tcl");
    // The process owns each path of zipfs: a file, a folder, the mount,
    // and the root. A missing path is not owned (zipfs.test).
    try expectEv(&it, "lmap p {app/lib/util.tcl app/lib app {} app/x} {file owned //zipfs:/$p}", "1 1 1 1 0");
    // The list has the mount point too, as in tclZipfs.c.
    try expectEv(&it, "llength [zipfs list]", "5");
    try expectEv(&it, "zipfs list -regexp {util\\.tcl$}", "//zipfs:/app/lib/util.tcl");
    try expectEv(&it, "zipfs list -re {util\\.tcl$}", "//zipfs:/app/lib/util.tcl");
    try expectEv(&it, "zipfs list -glob *.tcl", "//zipfs:/app/lib/util.tcl");
    try std.testing.expectEqualStrings("bad option \"-x\": must be -glob or -regexp", try evErr(&it, "zipfs list -x y"));
    try std.testing.expectEqualStrings("ambiguous option \"-\": must be -glob or -regexp", try evErr(&it, "zipfs list - y"));
    try std.testing.expect(std.mem.indexOf(u8, try evErr(&it, "zipfs mount a.zip x"), "file capability") != null);
    try std.testing.expect(std.mem.indexOf(u8, try evErr(&it, "zipfs unmount app"), "mount of the program") != null);
    // `glob -dir .` in a folder of zipfs keeps the `./` of each name.
    try expectEv(&it, "cd //zipfs:/app; set r [glob -dir . -tails lib]; lappend r {*}[glob -dir . li*]; set r", "lib ./lib");
}

test "vfs: embedded gives no host access and the mounts are read-only" {
    var it: tcl.Interp = undefined;
    try embedded(&it);
    defer it.deinit();
    try std.testing.expectEqualStrings("couldn't open \"/etc/hostname\": permission denied", try evErr(&it, "open /etc/hostname"));
    try std.testing.expectEqualStrings("couldn't read file \"/etc/hostname\": permission denied", try evErr(&it, "source /etc/hostname"));
    _ = try evErr(&it, "file exists /etc/hostname");
    _ = try evErr(&it, "glob /etc/*");
    _ = try evErr(&it, "file mkdir /x");
    _ = try evErr(&it, "file delete /etc/x");
    try std.testing.expectEqualStrings("file \"//zipfs:/app/new\" not created: operation not supported", try evErr(&it, "open //zipfs:/app/new w"));
    try std.testing.expectEqualStrings("can't delete \"//zipfs:/app/empty.txt\": read-only file system", try evErr(&it, "file delete //zipfs:/app/empty.txt"));
    _ = try evErr(&it, "file mkdir //zipfs:/app/d");
    _ = try evErr(&it, "open //zipfs:/app/lib");
    _ = try evErr(&it, "source //zipfs:/app/none.tcl");
    // A `..` above the root stays at the root.
    try expectEv(&it, "file exists //zipfs:/../../app/lib/util.tcl", "1");
}

test "vfs: a zip bomb stops at the memory limit" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(cap.embedded));
    // The central header of data/big.txt gives a size of 1 GiB.
    var buf: [deflate_zip.len]u8 = deflate_zip.*;
    var at = std.mem.indexOf(u8, &buf, "PK\x01\x02").?;
    while (!std.mem.eql(u8, buf[at + 46 ..][0..12], "data/big.txt")) at = std.mem.indexOfPos(u8, &buf, at + 1, "PK\x01\x02").?;
    std.mem.writeInt(u32, buf[at + 24 ..][0..4], 1 << 30, .little);
    try tcl.vfs.mountBytes(&it, "bomb", "", &buf);
    it.mem_limit = 64 << 20;
    _ = try evErr(&it, "open //zipfs:/bomb/data/big.txt");
    try expectEv(&it, "file size //zipfs:/bomb/data/big.txt", "1073741824");
    try expectEv(&it, "set f [open //zipfs:/bomb/lib/util.tcl]; read $f", "proc hello {} {return \"hello from zip\"}\n");
}

test "vfs: file copy from a mount to the disk" {
    var it: tcl.Interp = undefined;
    try embedded(&it);
    defer it.deinit();
    try it.allow(@backingInt(cap.file) | @backingInt(cap.channels));
    try tcl.fsroot.setHost(&it);
    // ztcl#1235: a file, a file into a folder, and a folder.
    try expectEv(&it, "set d .zig-cache/tmp/vfs-copy; file delete -force $d; file mkdir $d", "");
    try expectEv(&it, "file copy //zipfs:/app/lib/util.tcl $d/u.tcl; file size $d/u.tcl", "40");
    try expectEv(&it, "file copy //zipfs:/app/data/big.txt $d; file size $d/big.txt", "10390");
    try expectEv(&it, "file copy //zipfs:/app/lib $d/lib2; glob -tails -directory $d/lib2 *", "util.tcl");
    try expectEv(&it, "set f [open $d/u.tcl rb]; set x [read $f]; close $f; set f [open //zipfs:/app/lib/util.tcl rb]; set y [read $f]; close $f; string equal $x $y", "1");
    try std.testing.expect(std.mem.indexOf(u8, try evErr(&it, "file copy //zipfs:/app/lib/util.tcl $d/u.tcl"), "file already exists") != null);
    try expectEv(&it, "file copy -force //zipfs:/app/empty.txt $d/u.tcl; file size $d/u.tcl", "0");
    // The target stays read-only, and so does a rename of a file of a mount.
    try std.testing.expectEqualStrings("can't copy \"//zipfs:/app/x\": read-only file system", try evErr(&it, "file copy $d/u.tcl //zipfs:/app/x"));
    try std.testing.expect(std.mem.indexOf(u8, try evErr(&it, "file rename //zipfs:/app/empty.txt $d/e.txt"), "read-only file system") != null);
    try std.testing.expect(std.mem.indexOf(u8, try evErr(&it, "file copy //zipfs:/app/none $d/n"), "no such file") != null);
    try expectEv(&it, "file delete -force $d", "");
}

test "vfs: zipfs mount of a file in the jail" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag != .linux) return error.SkipZigTest;
    const linux = tcl.sys.os;
    var buf: [64:0]u8 = undefined;
    const root = try std.fmt.bufPrintSentinel(&buf, "/tmp/ztcl-vfs-{d}", .{linux.getpid()}, 0);
    _ = linux.mkdirat(linux.AT.FDCWD, root, 0o700);
    var pbuf: [80:0]u8 = undefined;
    const zpath = try std.fmt.bufPrintSentinel(&pbuf, "{s}/a.zip", .{root}, 0);
    const fd: i32 = @intCast(linux.openat(linux.AT.FDCWD, zpath, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o600));
    _ = linux.write(fd, stored_zip.ptr, stored_zip.len);
    _ = linux.close(fd);
    defer {
        _ = linux.unlinkat(linux.AT.FDCWD, zpath, 0);
        _ = linux.unlinkat(linux.AT.FDCWD, root, linux.AT.REMOVEDIR);
    }
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try tcl.fsroot.setRoot(&it, root);
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    try expectEv(&it, "zipfs mount /a.zip data", "//zipfs:/data");
    try expectEv(&it, "zipfs mount data", "/a.zip");
    // A relative path of an archive gives its normal path back.
    try expectEv(&it, "cd /; zipfs mount ./a.zip rel; set r [zipfs mount rel]; zipfs unmount rel; set r", "/a.zip");
    try expectEv(&it, "source //zipfs:/data/lib/util.tcl; hello", "hello from zip");
    try expectEv(&it, "file exists /a.zip", "1");
    try std.testing.expect(std.mem.indexOf(u8, try evErr(&it, "zipfs mount /a.zip data"), "already mounted") != null);
    try std.testing.expect(std.mem.indexOf(u8, try evErr(&it, "zipfs mount /none.zip other"), "no such file") != null);
    try expectEv(&it, "zipfs unmount data; file exists //zipfs:/data/lib/util.tcl", "0");
}

test "vfs: open with the flag b reads each byte of a file of a zip mount" {
    // A file of each byte value, then CR LF and a lone CR, which a text
    // channel turns into other characters.
    var data: [260]u8 = undefined;
    for (0..256) |i| data[i] = @intCast(i);
    @memcpy(data[256..260], "\r\n\rx");
    for ([_]bool{ false, true }) |compress| {
        const zip = try tcl.zipwrite.write(std.testing.allocator, &.{.{ .name = "d/bytes.bin", .data = &data }}, compress);
        defer std.testing.allocator.free(zip);
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.allow(@backingInt(cap.embedded));
        try tcl.vfs.mountBytes(&it, "app", "", zip);
        const want =
            \\set want {}
            \\for {set i 0} {$i < 256} {incr i} {append want [format %c $i]}
            \\append want "\r\n\rx"
        ;
        _ = try ev(&it, want);
        for ([_][]const u8{ "rb", "{RDONLY BINARY}" }) |mode| {
            const script = try std.fmt.allocPrint(std.testing.allocator, "set f [open //zipfs:/app/d/bytes.bin {s}]; set got [read $f]; set c [list [fconfigure $f -translation] [fconfigure $f -encoding]]; close $f; list [string length $got] [string equal $got $want] $c", .{mode});
            defer std.testing.allocator.free(script);
            try expectEv(&it, script, "260 1 {lf binary}");
        }
        // The text form changes the line ends, as before.
        try expectEv(&it, "set f [open //zipfs:/app/d/bytes.bin]; set got [read $f]; close $f; expr {[string length $got] != 260}", "1");
        // Each mode that writes opens the file in memory, as in Tcl 9.1.
        // The first, wb, truncates it.
        for ([_][]const u8{ "wb", "ab", "r+b" }) |mode| {
            const script = try std.fmt.allocPrint(std.testing.allocator, "set f [open //zipfs:/app/d/bytes.bin {s}]; close $f; file size //zipfs:/app/d/bytes.bin", .{mode});
            defer std.testing.allocator.free(script);
            try std.testing.expectEqualStrings("0", try ev(&it, script));
        }
    }
}

test "vfs: a script unmounts its mountdata, and a UNC path is no mount point" {
    var it: tcl.Interp = undefined;
    try embedded(&it);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    const a = std.testing.allocator;
    const b64 = try a.alloc(u8, std.base64.standard.Encoder.calcSize(stored_zip.len));
    defer a.free(b64);
    _ = std.base64.standard.Encoder.encode(b64, stored_zip);
    const set = try std.fmt.allocPrint(a, "set d [binary decode base64 {s}]; zipfs mountdata $d m", .{b64});
    defer a.free(set);
    try expectEv(&it, set, "//zipfs:/m");
    try expectEv(&it, "llength [zipfs mount]", "4");
    try expectEv(&it, "zipfs mount m", "Memory Buffer");
    try expectEv(&it, "zipfs unmount m; zipfs mount", "//zipfs:/app {}");
    try std.testing.expectEqualStrings("Invalid mount path \"//unc/share/foo\"", try evErr(&it, "zipfs mountdata $d //unc/share/foo"));
    // On Windows a backslash is a separator, so `\\srv\share` is a UNC
    // path too, and no mount point (#2612).
    if (@import("builtin").os.tag == .windows) {
        try std.testing.expectEqualStrings("Invalid mount path \"\\\\srv\\share\"", try evErr(&it, "zipfs mountdata $d {\\\\srv\\share}"));
        try expectEv(&it, "zipfs mountdata $d {\\bs}", "//zipfs:/bs");
        try expectEv(&it, "zipfs unmount bs; zipfs mount", "//zipfs:/app {}");
    }
    try expectEv(&it, "zipfs mount", "//zipfs:/app {}");
}

test "vfs: zipfs list names the mount point, find walks the folders above it, and cd enters a mount" {
    var it: tcl.Interp = undefined;
    try embedded(&it);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    const zip = try tcl.zipwrite.write(std.testing.allocator, &.{.{ .name = "d/a.txt", .data = "hi" }}, false);
    defer std.testing.allocator.free(zip);
    try tcl.vfs.mountBytes(&it, "x/y", "", zip);
    try expectEv(&it, "lsort [zipfs list //zipfs:/x*]", "//zipfs:/x/y //zipfs:/x/y/d/a.txt");
    try expectEv(&it, "lsort [zipfs find //zipfs:/x]", "//zipfs:/x/y //zipfs:/x/y/d //zipfs:/x/y/d/a.txt");
    try expectEv(&it, "cd //zipfs:/x/y; pwd", "//zipfs:/x/y");
    // A relative path is then a path of the mount.
    try expectEv(&it, "list [glob d/*] [file isfile d/a.txt] [zipfs find d]", "d/a.txt 1 d/a.txt");
    try expectEv(&it, "set f [open d/a.txt]; set s [read $f]; close $f; set s", "hi");
    try expectEv(&it, "cd d; pwd", "//zipfs:/x/y/d");
    try std.testing.expectEqualStrings("couldn't change working directory to \"nope\": no such file or directory", try evErr(&it, "cd nope"));
    try expectEv(&it, "cd //zipfs:/; pwd", "//zipfs:/");
}

test "vfs: a script writes a file of a zip mount in memory" {
    var it: tcl.Interp = undefined;
    try embedded(&it);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    const zip = try tcl.zipwrite.write(std.testing.allocator, &.{.{ .name = "d/a.txt", .data = "0123456789" }}, true);
    defer std.testing.allocator.free(zip);
    try tcl.vfs.mountBytes(&it, "w", "", zip);
    try expectEv(&it, "set f [open //zipfs:/w/d/a.txt r+]; seek $f 3; puts -nonewline $f xyz; close $f; set f [open //zipfs:/w/d/a.txt]; set s [read $f]; close $f; list $s [file size //zipfs:/w/d/a.txt]", "012xyz6789 10");
    try expectEv(&it, "set f [open //zipfs:/w/d/a.txt a]; puts -nonewline $f AB; close $f; set f [open //zipfs:/w/d/a.txt]; set s [read $f]; close $f; set s", "012xyz6789AB");
    try expectEv(&it, "set f [open //zipfs:/w/d/a.txt w]; puts -nonewline $f new; close $f; set f [open //zipfs:/w/d/a.txt]; set s [read $f]; close $f; set s", "new");
    try std.testing.expectEqualStrings("file \"//zipfs:/w/d/b.txt\" not created: operation not supported", try evErr(&it, "open //zipfs:/w/d/b.txt w"));
    // A channel left open ends with the interpreter.
    _ = try ev(&it, "open //zipfs:/w/d/a.txt w");
}

test "vfs: file attributes and file system of a path of zipfs" {
    var it: tcl.Interp = undefined;
    try embedded(&it);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    const zip = try tcl.zipwrite.write(std.testing.allocator, &.{.{ .name = "a.txt", .data = "hello" }}, false);
    defer std.testing.allocator.free(zip);
    try tcl.vfs.mountBytes(&it, "m", "", zip);
    try expectEv(&it, "dict get [file attributes //zipfs:/m/a.txt] -uncompsize", "5");
    try expectEv(&it, "list [file attributes //zipfs:/m/a.txt -crc] [file attributes //zipfs:/m -mount] [file attributes //zipfs:/ -archive]", "907060870 //zipfs:/m {}");
    try std.testing.expectEqualStrings("unsupported operation", try evErr(&it, "file attributes //zipfs:/m/a.txt -crc 1"));
    try std.testing.expectEqualStrings("file not found: no such file or directory", try evErr(&it, "file attributes //zipfs:/m/none"));
    try expectEv(&it, "file system //zipfs:/m/none", "zipfs zip");
    try std.testing.expectEqualStrings("file \"//zipfs:/m/none\" not found: no such file or directory", try evErr(&it, "open //zipfs:/m/none"));
}

test "vfs: Tcl 9 stat, access, and errors of writes, and a mount on the root" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(cap.embedded));
    try it.setTclVersion(.v9_1);
    try tcl.vfs.mountBytes(&it, "", "", deflate_zip);
    try expectEv(&it, "file exists //zipfs:/lib/util.tcl", "1");
    try expectEv(&it, "dict get [file stat //zipfs:/lib/util.tcl] mode", "33133");
    // Tcl on Windows leaves blksize and blocks out of file stat.
    if (@import("builtin").os.tag == .windows)
        try expectEv(&it, "dict exists [file stat //zipfs:/lib] blksize", "0")
    else
        try expectEv(&it, "dict get [file stat //zipfs:/lib] blksize", "0");
    try expectEv(&it, "list [file executable //zipfs:/lib/util.tcl] [file writable //zipfs:/lib/util.tcl] [file writable //zipfs:/lib]", "0 1 0");
    try expectEv(&it, "list [file dirname //zipfs:/lib] [file dirname //zipfs:/]", "//zipfs:/ //zipfs:/");
    try std.testing.expectEqualStrings("can't create directory \"//zipfs:/new\": operation not supported", try evErr(&it, "file mkdir //zipfs:/new"));
    try std.testing.expectEqualStrings("error deleting \"//zipfs:/lib/util.tcl\": operation not supported", try evErr(&it, "file delete //zipfs:/lib/util.tcl"));
    try expectEv(&it, "file delete //zipfs:/nope; file mkdir //zipfs:/lib", "");
    // The errors of ZipFSFindTOC of tclZipfs.c.
    try std.testing.expectEqualStrings("archive directory end signature not found", try evErr(&it, "zipfs mountdata [string repeat x 40] //zipfs:/x"));
}

test "vfs: with a mount on the root, a folder above another mount is a folder" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(cap.embedded));
    try tcl.vfs.mountBytes(&it, "", "", deflate_zip);
    try tcl.vfs.mountBytes(&it, "a/b", "", deflate_zip);
    // As in zipfs.test zipfs-find-root-path of Tcl 9.1.
    try expectEv(&it, "list [file isdirectory //zipfs:/a] [glob -dir //zipfs:/a *]", "1 //zipfs:/a/b");
}

test "vfs: zipfs info of a mount point gives the offset of the archive" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(cap.embedded));
    // Four bytes before the archive, as junk-at-start.zip of zipfs.test.
    try tcl.vfs.mountBytes(&it, "j", "", "junk" ++ stored_zip);
    try expectEv(&it, "lrange [zipfs info //zipfs:/j] 1 end", "0 0 4");
    try expectEv(&it, "zipfs exists //zipfs:/j/lib/util.tcl", "1");
}

test "vfs: an earlier mount keeps its files under a later mount" {
    const a = std.testing.allocator;
    const outer = try tcl.zipwrite.write(a, &.{ .{ .name = "d/f", .data = "outer" }, .{ .name = "top", .data = "t" } }, false);
    defer a.free(outer);
    const inner = try tcl.zipwrite.write(a, &.{ .{ .name = "f", .data = "inner" }, .{ .name = "g", .data = "new" } }, false);
    defer a.free(inner);
    var it: tcl.Interp = undefined;
    try it.init(a);
    defer it.deinit();
    try it.allow(@backingInt(cap.embedded));
    try tcl.vfs.mountBytes(&it, "m", "", outer);
    try tcl.vfs.mountBytes(&it, "m/d", "", inner);
    // As zipfs.test zipfs-mount-nested-2: d/f stays with the first
    // mount, and the folder shows the names of both.
    try expectEv(&it, "set f [open //zipfs:/m/d/f]; set r [read $f]; close $f; set r", "outer");
    try expectEv(&it, "lsort [glob -tails -dir //zipfs:/m/d *]", "f g");
    try expectEv(&it, "set f [open //zipfs:/m/d/g]; set r [read $f]; close $f; set r", "new");
}
