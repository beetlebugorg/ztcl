//! The capability lines of a script (ztcl#1127): `#: allow NAME ...` and
//! `#: root DIR`, in the comments before the first command.
//!
//!     #!/usr/bin/env ztcl
//!     #: allow thread meter event
//!     #: root .
//!
//! The lines are comments, so tclsh skips them. They are a request: the
//! runner reads them before the script runs, and the user gives each
//! capability that the command line has not given. A line of this form
//! after the first command is an error. `#: root` is a folder relative to
//! the folder of the script.
//!
//! This file has the parts with no I/O: the parse of the lines, the text
//! of the question, the answer, and the lines of the store of the answers
//! "always". The runner (`main.zig`) reads the file, the terminal, and
//! the store. An embedder and the WebAssembly build do not read the lines.
//!
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Capability = @import("../caps.zig").Capability;

/// The capabilities and the root folder of the lines of a script.
pub const Request = struct {
    /// The bits of `Capability`.
    allow: u32 = 0,
    /// The folder of `#: root`, as the line has it.
    root: ?[]const u8 = null,
};

pub const Parsed = union(enum) {
    ok: Request,
    /// The line of the error and its message.
    err: struct { line: usize, msg: []const u8 },
};

/// The lines of `#:` of `text`. A first line of `#!`, empty lines, and
/// comments can come before them. The first other line is the first
/// command, and a line of `#: allow` or `#: root` after it is an error.
pub fn parse(a: std.mem.Allocator, text: []const u8) !Parsed {
    var req: Request = .{};
    var root_line: usize = 0;
    var first_cmd: usize = 0;
    // A comment that ends in an odd count of backslashes goes on in the
    // next line, as in Tcl.
    var continued = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    var n: usize = 0;
    while (lines.next()) |raw| {
        n += 1;
        const line = std.mem.trimEnd(u8, raw, "\r");
        const t = std.mem.trimStart(u8, line, " \t");
        if (continued) {
            continued = oddBackslashes(t);
            continue;
        }
        if (first_cmd == 0) {
            if (n == 1 and std.mem.startsWith(u8, line, "#!")) continue;
            if (t.len == 0) continue;
            if (t[0] != '#') {
                first_cmd = n;
                continue;
            }
            continued = oddBackslashes(t);
            const d = directive(t) orelse continue;
            if (std.mem.eql(u8, d.key, "allow")) {
                if (d.rest.len == 0) return fail(a, n, "the line #: allow has no capability", .{});
                var words = std.mem.tokenizeAny(u8, d.rest, " \t,");
                while (words.next()) |name| {
                    const c = std.meta.stringToEnum(Capability, name) orelse
                        return fail(a, n, "unknown capability \"{s}\" in the line #: allow", .{name});
                    req.allow |= @backingInt(c);
                }
            } else if (std.mem.eql(u8, d.key, "root")) {
                if (d.rest.len == 0) return fail(a, n, "the line #: root has no folder", .{});
                if (req.root != null) return fail(a, n, "a second line #: root: the first is line {d}", .{root_line});
                req.root = d.rest;
                root_line = n;
            } else {
                return fail(a, n, "unknown key \"{s}\" in a line of #:: the keys are allow and root", .{d.key});
            }
            continue;
        }
        const d = directive(t) orelse continue;
        if (std.mem.eql(u8, d.key, "allow") or std.mem.eql(u8, d.key, "root"))
            return fail(a, n, "the line #: {s} is after the first command, line {d}: the lines of #: go before it", .{ d.key, first_cmd });
    }
    return .{ .ok = req };
}

fn fail(a: std.mem.Allocator, line: usize, comptime fmt: []const u8, args: anytype) !Parsed {
    return .{ .err = .{ .line = line, .msg = try std.fmt.allocPrint(a, fmt, args) } };
}

/// The key and the words of a line `#: KEY WORDS`, or null for a line
/// that does not start with `#:` or has no key.
fn directive(t: []const u8) ?struct { key: []const u8, rest: []const u8 } {
    if (!std.mem.startsWith(u8, t, "#:")) return null;
    const body = std.mem.trim(u8, t[2..], " \t");
    if (body.len == 0) return null;
    const end = std.mem.indexOfAny(u8, body, " \t") orelse body.len;
    return .{ .key = body[0..end], .rest = std.mem.trim(u8, body[end..], " \t") };
}

fn oddBackslashes(t: []const u8) bool {
    var k: usize = 0;
    while (k < t.len and t[t.len - 1 - k] == '\\') k += 1;
    return k % 2 == 1;
}

/// The names of the bits of `bits`, in the order of `Capability`, with
/// `sep` between them.
pub fn names(a: std.mem.Allocator, bits: u32, sep: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    inline for (@typeInfo(Capability).@"enum".field_names, @typeInfo(Capability).@"enum".field_values) |f_name, f_value| {
        if (bits & f_value != 0) {
            if (out.items.len > 0) try out.appendSlice(a, sep);
            try out.appendSlice(a, f_name);
        }
    }
    return out.items;
}

/// True for a capability that gives the script the power of the user:
/// a program, an app, or a C package runs outside the root folder and
/// outside each limit.
fn fullPower(c: Capability) bool {
    return c == .exec or c == .launch or c == .cext;
}

/// One line of the question for each capability.
fn about(c: Capability) []const u8 {
    return switch (c) {
        .package => "package require of Tcl packages",
        .interp => "child interpreters",
        .clock => "the clock: clock, time, and timerate",
        .channels => "open, read, and write files and channels",
        .file => "the file command: names, copies, deletes, and attributes",
        .event => "the event loop: after, vwait, update, and fileevent",
        .socket => "network sockets",
        .exec => "run programs, with the full power of your user account",
        .random => "entropy of the system",
        .env => "the host name and the folders of the user",
        .sqlite => "the sqlite3 command",
        .thread => "threads: thread::*, tsv::*, and tpool::*",
        .embedded => "the files of the zip mounts of the program",
        .launch => "open URLs and files in other apps, with the full power of your user account",
        .registry => "the registry keys of --registry-allow",
        .keychain => "the keychain services of --keychain-allow",
        .defaults => "the defaults domains of --defaults-allow",
        .notify => "notifications of the system",
        .vm => "Linux guests on the hypervisor",
        .cext => "load C packages, with the full power of your user account",
        .credential => "the credential services of --credential-allow",
        .meter => "the counts of compute units, time, memory, and I/O",
        .vm_downgrade => "install an older release of a guest image",
        .location => "the position of the device",
        .sensors => "the motion sensors of the device",
        .audio => "sounds and the audio session",
        .device => "vibration, battery, and network state of the device",
        .tui => "the terminal: raw keys and the screen",
    };
}

/// The question for `script`: a line for each capability of `bits`, and
/// one for the root folder `root`. `host_files` is true when file or
/// channels reach each file of the user: no root folder of the command
/// line or of the script.
pub fn question(w: *std.Io.Writer, script: []const u8, bits: u32, root: ?[]const u8, host_files: bool) !void {
    try w.print("{s} requests these capabilities:\n", .{script});
    inline for (@typeInfo(Capability).@"enum".field_names, @typeInfo(Capability).@"enum".field_values) |f_name, f_value| {
        if (bits & f_value != 0) {
            const c: Capability = @fromBackingInt(@intCast(f_value));
            const host = (c == .file or c == .channels) and host_files;
            const warn = fullPower(c) or host;
            try w.print("  {s:<10} {s}{s}{s}\n", .{
                f_name,
                if (warn) "WARNING: " else "",
                about(c),
                if (host) ", for each file of your user account (no root folder)" else "",
            });
        }
    }
    if (root) |r| try w.print("  {s:<10} file and channels stay inside {s}\n", .{ "root", r });
    try w.writeAll("Run it with these? y: yes, this time  a: always, for this text of the file  n: no\n> ");
}

pub const Answer = enum { yes, always, no };

/// The answer of a line: y or yes, a or always, and each other text is no.
pub fn answer(line: []const u8) Answer {
    const t = std.mem.trim(u8, line, " \t\r\n");
    if (std.ascii.eqlIgnoreCase(t, "y") or std.ascii.eqlIgnoreCase(t, "yes")) return .yes;
    if (std.ascii.eqlIgnoreCase(t, "a") or std.ascii.eqlIgnoreCase(t, "always")) return .always;
    return .no;
}

/// The SHA-256 of the text of a script, in hex: the key of the store.
pub fn hash(text: []const u8) [64]u8 {
    var d: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(text, &d, .{});
    return std.fmt.bytesToHex(d, .lower);
}

/// True when a line of the store `store` gives `bits` and `root` to the
/// text of hash `key`. A line is `HASH<TAB>NAMES<TAB>ROOT`: the names of
/// the capabilities with commas, and the root folder or an empty field.
pub fn stored(store: []const u8, key: []const u8, bits: u32, root: ?[]const u8) bool {
    var lines = std.mem.splitScalar(u8, store, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        var f = std.mem.splitScalar(u8, line, '\t');
        if (!std.mem.eql(u8, f.next() orelse continue, key)) continue;
        const have = Capability.parse(f.next() orelse continue) orelse continue;
        const r = f.rest();
        if (have & bits != bits) continue;
        if (root) |want| if (!std.mem.eql(u8, r, want)) continue;
        return true;
    }
    return false;
}

/// The line of the store for the text of hash `key`.
pub fn storeLine(a: std.mem.Allocator, key: []const u8, bits: u32, root: ?[]const u8) ![]const u8 {
    return std.fmt.allocPrint(a, "{s}\t{s}\t{s}\n", .{ key, try names(a, bits, ","), root orelse "" });
}

test "the lines of #: before the first command" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try parse(a, "#!/usr/bin/env ztcl\n# A tool.\n\n#: allow thread meter,event\r\n  #: root .\nputs hi\n");
    const r = p.ok;
    try std.testing.expectEqual(@backingInt(Capability.thread) | @backingInt(Capability.meter) | @backingInt(Capability.event), r.allow);
    try std.testing.expectEqualStrings(".", r.root.?);
    // The names in the order of `Capability`.
    try std.testing.expectEqualStrings("event,thread,meter", try names(a, r.allow, ","));
    // No lines: no request.
    const none = (try parse(a, "puts hi\n# #: allow exec\n")).ok;
    try std.testing.expectEqual(@as(u32, 0), none.allow);
    try std.testing.expect(none.root == null);
    // A `#:` with no key and other comments are plain comments.
    try std.testing.expectEqual(@as(u32, 0), (try parse(a, "#:\n#: \n# allow exec\nputs x\n")).ok.allow);
}

test "a line of #: after the first command is an error" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try parse(a, "#: allow clock\nset x 1\nproc f {} {\n    #: allow exec\n}\n");
    try std.testing.expectEqual(@as(usize, 4), p.err.line);
    try std.testing.expectEqualStrings("the line #: allow is after the first command, line 2: the lines of #: go before it", p.err.msg);
    try std.testing.expectEqual(@as(usize, 2), (try parse(a, "puts hi\n#: root /\n")).err.line);
    // The next line of a comment that ends in a backslash is a comment.
    try std.testing.expectEqual(@backingInt(Capability.exec), (try parse(a, "# one \\\nputs two\n#: allow exec\n")).ok.allow);
}

test "the errors of a line of #:" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("unknown capability \"files\" in the line #: allow", (try parse(a, "#: allow file files\n")).err.msg);
    try std.testing.expectEqualStrings("the line #: allow has no capability", (try parse(a, "#: allow\n")).err.msg);
    try std.testing.expectEqualStrings("the line #: root has no folder", (try parse(a, "#: root  \n")).err.msg);
    const two = (try parse(a, "#: root a\n#: root b\n")).err;
    try std.testing.expectEqual(@as(usize, 2), two.line);
    try std.testing.expectEqualStrings("a second line #: root: the first is line 1", two.msg);
    try std.testing.expectEqualStrings("unknown key \"permit\" in a line of #:: the keys are allow and root", (try parse(a, "#: permit exec\n")).err.msg);
}

test "the question names each capability, and warns for the power of the user" {
    var buf: [1024]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    const bits = @backingInt(Capability.file) | @backingInt(Capability.exec) | @backingInt(Capability.event);
    try question(&w, "app.tcl", bits, null, true);
    try std.testing.expectEqualStrings(
        \\app.tcl requests these capabilities:
        \\  file       WARNING: the file command: names, copies, deletes, and attributes, for each file of your user account (no root folder)
        \\  event      the event loop: after, vwait, update, and fileevent
        \\  exec       WARNING: run programs, with the full power of your user account
        \\Run it with these? y: yes, this time  a: always, for this text of the file  n: no
        \\
    ++ "> ", w.buffered());
    w = .fixed(&buf);
    try question(&w, "app.tcl", @backingInt(Capability.file), "/home/u/app", false);
    try std.testing.expect(std.mem.indexOf(u8, w.buffered(), "WARNING") == null);
    try std.testing.expect(std.mem.indexOf(u8, w.buffered(), "  root       file and channels stay inside /home/u/app\n") != null);
}

test "the answers and the store" {
    try std.testing.expectEqual(Answer.yes, answer("y\r\n"));
    try std.testing.expectEqual(Answer.yes, answer(" YES "));
    try std.testing.expectEqual(Answer.always, answer("a"));
    try std.testing.expectEqual(Answer.always, answer("Always\n"));
    try std.testing.expectEqual(Answer.no, answer(""));
    try std.testing.expectEqual(Answer.no, answer("yes please"));
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const k = hash("#: allow thread\nputs hi\n");
    const bits = @backingInt(Capability.thread) | @backingInt(Capability.meter);
    const store = try std.mem.concat(a, u8, &.{ "junk line\n", try storeLine(a, &k, bits, "/srv/app") });
    try std.testing.expect(stored(store, &k, @backingInt(Capability.thread), "/srv/app"));
    try std.testing.expect(stored(store, &k, bits, null));
    // A capability that the line does not have, another root, and a
    // changed file.
    try std.testing.expect(!stored(store, &k, @backingInt(Capability.exec), "/srv/app"));
    try std.testing.expect(!stored(store, &k, @backingInt(Capability.thread), "/srv/other"));
    const k2 = hash("#: allow thread\nputs hi!\n");
    try std.testing.expect(!stored(store, &k2, @backingInt(Capability.thread), "/srv/app"));
}
