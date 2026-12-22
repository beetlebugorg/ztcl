//! Two values that the `ztcl` program gets from its command line and its
//! environment, with no interpreter: the Tcl level of the name of the
//! program, and the network policy of `ztcl code`.
//!
//! The file is in the library and not in main.zig, so that the unit tests
//! of src/ztcl.zig reach its tests: no test program has main.zig
//! (ztcl#2588).
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

/// The Tcl level of a program name: 9.1 for `tclsh` and `tclsh9.1`, 8.6
/// for `tclsh8.6`, and null for each other name. The name can have a
/// folder before it and `.exe` after it.
pub fn tclshLevel(arg0: []const u8) ?[]const u8 {
    var name = std.fs.path.basename(arg0);
    if (std.ascii.endsWithIgnoreCase(name, ".exe")) name = name[0 .. name.len - 4];
    if (std.mem.eql(u8, name, "tclsh") or std.mem.eql(u8, name, "tclsh9.1")) return "9.1";
    if (std.mem.eql(u8, name, "tclsh8.6")) return "8.6";
    return null;
}

test tclshLevel {
    try std.testing.expectEqualStrings("9.1", tclshLevel("tclsh").?);
    try std.testing.expectEqualStrings("9.1", tclshLevel("/usr/local/bin/tclsh9.1").?);
    try std.testing.expectEqualStrings("8.6", tclshLevel("bin/tclsh8.6.EXE").?);
    // A backslash is a separator only on Windows.
    if (@import("builtin").os.tag == .windows) try std.testing.expectEqualStrings("8.6", tclshLevel("C:\\bin\\tclsh8.6.EXE").?);
    try std.testing.expect(tclshLevel("ztcl") == null);
    try std.testing.expect(tclshLevel("tclsh8.5") == null);
}

/// The value of `--net`: the loopback addresses, and the host and the
/// port of the URL of the model server when the URL is http.
pub fn netPolicy(a: std.mem.Allocator, url: ?[]const u8) ![]const u8 {
    const loop = "allow=127.0.0.0/8,::1";
    const u = url orelse return loop;
    if (!std.mem.startsWith(u8, u, "http://")) return loop;
    const rest = u["http://".len..];
    const end = std.mem.indexOfScalar(u8, rest, '/') orelse rest.len;
    const hostport = rest[0..end];
    if (hostport.len == 0 or std.mem.indexOfAny(u8, hostport, ", ") != null) return loop;
    const port = if (std.mem.indexOfScalar(u8, hostport, ':') == null) ":80" else "";
    return std.fmt.allocPrint(a, "{s},{s}{s}", .{ loop, hostport, port });
}

test netPolicy {
    const a = std.testing.allocator;
    try std.testing.expectEqualStrings("allow=127.0.0.0/8,::1", try netPolicy(a, null));
    const s = try netPolicy(a, "http://192.168.1.5:8080/v1/chat/completions");
    defer a.free(s);
    try std.testing.expectEqualStrings("allow=127.0.0.0/8,::1,192.168.1.5:8080", s);
}
