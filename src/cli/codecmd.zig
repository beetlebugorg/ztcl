//! `ztcl code`: runs the tools of the module `ztcl::code` with short
//! output, for a coding agent that calls the runner from a shell.
//!
//!   ztcl code 'SCRIPT'       runs the script and prints each result
//!   ztcl code CMD ARG ...    runs one command with the words as they are
//!   ztcl code                runs the script of stdin
//!
//! `main.zig` turns on `file`, channels, `exec`, `clock`, `socket`, and `env`
//! with the files of the host, and gives each program of `exec` the
//! environment of the runner. The network policy of `socket` allows
//! the loopback addresses and the host and port of `ZTCL_CODE_LLM`, the
//! model server of `digest`. A script runs one
//! command at a time through `ztcl::code::script`, which prints the
//! result of each command at once, so the output of the commands before
//! an error stays. An error prints `error: MESSAGE` and gives the exit
//! code 1.
//!
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Io = std.Io;
const tcl = @import("ztcl");

/// The capabilities of code mode.
pub const allow = "file,channels,exec,clock,socket,env";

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

/// Runs WORDS and gives the exit code.
pub fn run(it: *tcl.Interp, out: *Io.Writer, in: *Io.Reader, words: []const []const u8) !u8 {
    const a = it.alloc();
    var list: std.ArrayList(tcl.Value) = .empty;
    for (words) |w| try list.append(a, .{ .str = w });
    try it.setVar("argv", try tcl.value.wrapList(a, list.items));
    const text: []const u8 = if (words.len == 0 or (words.len == 1 and std.mem.eql(u8, words[0], "-")))
        try in.allocRemaining(a, .limited(64 << 20))
    else if (words.len == 1) words[0] else "";
    try it.setVar("ztcl_code_text", .{ .str = text });
    const body = if (words.len > 1)
        \\set ztcl_code_r [{*}$argv]
        \\if {$ztcl_code_r ne ""} {puts $ztcl_code_r}
    else
        \\ztcl::code::script $ztcl_code_text
        ;
    try it.setVar("ztcl_code_body", .{ .str = body });
    // The error goes to stdout after the output of the commands before it.
    const script =
        \\package require ztcl::code
        \\namespace path [lsort -unique [concat [namespace path] ::ztcl::code]]
        \\set ztcl_code_ok [expr {![catch $ztcl_code_body ztcl_code_msg]}]
        \\if {!$ztcl_code_ok} {puts "error: $ztcl_code_msg"}
        \\flush stdout
        \\set ztcl_code_ok
    ;
    const r = it.eval(script) catch |e| {
        const msg = if (e == error.TclError) it.str(it.result) catch "out of memory" else @errorName(e);
        try out.print("error: {s}\n", .{msg});
        return 1;
    };
    return if ((r.asInt() orelse 0) == 1) 0 else 1;
}
