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
//! "always". The `ztcl` program (`main.zig`) reads the file, the terminal, and
//! the store. An embedder and the WebAssembly build do not read the lines.
//!
//! The question shows each capability that the user gives, and the store
//! keeps only those, with the confinement of the files of that run: a
//! root folder, or `host` for each file of the user. A stored answer
//! counts only for the same file at the same path, the same text, and
//! the same confinement. A text of the script or of a folder name goes to
//! the terminal with no control code (`clean`).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Capability = @import("../caps.zig").Capability;

/// The capabilities and the root folder of the lines of a script.
pub const Request = struct {
    /// The bits of `Capability`.
    allow: u64 = 0,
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
                for (d.rest) |ch| if (ch < 0x20 or ch == 0x7f) return fail(a, n, "the line #: root has a control character", .{});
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
pub fn names(a: std.mem.Allocator, bits: u64, sep: []const u8) ![]const u8 {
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

/// `bits` with the capabilities that they include: `exec` includes `env`
/// (ztcl#1179), as `Interp.allowCommands` gives it.
pub fn withIncluded(bits: u64) u64 {
    if (bits & @backingInt(Capability.exec) == 0) return bits;
    return bits | @backingInt(Capability.env);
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
        .exec => "run programs, with the full power and the environment of your user account",
        .random => "entropy of the system",
        .env => "read the environment variables, the host name, and the folders of the user",
        .sqlite => "SQLite databases with sqlite3, in a build with the module sqlite",
        .thread => "threads: thread::*, tsv::*, and tpool::*",
        .embedded => "the files of the zip mounts of the program",
        .launch => "open URLs and files in other apps, with the full power of your user account",
        .registry => "the registry keys of --registry-allow",
        .keychain => "the keychain services of --keychain-allow",
        .defaults => "the defaults domains of --defaults-allow",
        .notify => "notifications of the system",
        .linux => "D-Bus calls to the services of the desktop and the system (Linux)",
        .screen => "Pictures of the screen, its displays, and its windows",
        .service => "tell the service manager (systemd) that the program is ready and alive",
        .vm => "Linux guests on the hypervisor",
        .cext => "load C packages, with the full power of your user account",
        .credential => "the credential services of --credential-allow",
        .meter => "the counts of compute units, time, memory, and I/O",
        .sysinfo => "read the processes, processors, memory, disks, and network of the machine",
        .signal => "send signals to the processes of the user and change their priority",
        .vm_downgrade => "install an older release of a guest image",
        .location => "the position of the device",
        .sensors => "the motion sensors of the device",
        .audio => "sounds and the audio session",
        .device => "vibration, battery, and network state of the device",
        .tui => "the terminal: raw keys and the screen",
        .gpu => "run ztcl::tensor kernels on the NVIDIA GPU",
        .mic => "the samples of a microphone or other sound input",
        .dde => "DDE: a dde server lets other programs of your desktop run scripts here",
    };
}

/// Writes `text` with no C0 control, DEL, or C1 control, and `?` for
/// each byte that is not part of UTF-8: a path or a folder name can hold
/// the codes of a terminal.
pub fn clean(w: *std.Io.Writer, text: []const u8) std.Io.Writer.Error!void {
    var i: usize = 0;
    while (i < text.len) {
        const len = std.unicode.utf8ByteSequenceLength(text[i]) catch 0;
        const cp: ?u21 = if (len > 0 and i + len <= text.len) std.unicode.utf8Decode(text[i..][0..len]) catch null else null;
        if (cp) |c| {
            if (!(c < 0x20 or (c >= 0x7f and c <= 0x9f))) try w.writeAll(text[i..][0..len]);
            i += len;
        } else {
            try w.writeByte('?');
            i += 1;
        }
    }
}

/// The text of `clean`, in the memory of `a`: for a message that has a
/// value of a file of another person.
pub fn cleaned(a: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error![]const u8 {
    var w: std.Io.Writer.Allocating = .init(a);
    clean(&w.writer, text) catch return error.OutOfMemory;
    return w.written();
}

/// The words that a person types for a capability, with its name.
const other_words = [_][2][]const u8{
    .{ "network", "socket" },  .{ "net", "socket" }, .{ "fs", "file" },
    .{ "filesystem", "file" }, .{ "disk", "file" },  .{ "process", "exec" },
    .{ "shell", "exec" },      .{ "time", "clock" }, .{ "environment", "env" },
    .{ "io", "channels" },
};

/// Writes `prefix` and the lines for a list of `--allow` or `--deny`
/// that has a word that is no capability: the word, a hint, the names
/// that most scripts need, and all names. The hint is the name of one of
/// `other_words`, else the name that is nearest to the word.
pub fn unknown(w: *std.Io.Writer, prefix: []const u8, list: []const u8) std.Io.Writer.Error!void {
    const cap_names = @typeInfo(Capability).@"enum".field_names;
    var it = std.mem.tokenizeScalar(u8, list, ',');
    const word = while (it.next()) |x| {
        if (std.meta.stringToEnum(Capability, x) == null) break x;
    } else return;
    try w.print("{s}unknown capability \"", .{prefix});
    try clean(w, word);
    try w.writeAll("\"");
    var best: ?[]const u8 = null;
    for (other_words) |o| {
        if (std.ascii.eqlIgnoreCase(word, o[0])) best = o[1];
    }
    var least: usize = 3;
    if (best == null) inline for (cap_names) |n| {
        const d = distance(word, n);
        if (d < least and d < n.len / 2 + 1) {
            least = d;
            best = n;
        }
    };
    if (std.ascii.eqlIgnoreCase(word, "all")) {
        try w.writeAll(": no word turns on each capability. Give each name, such as file,channels");
    } else if (std.mem.indexOfAny(u8, word, "; :+") != null) {
        try w.writeAll(": put a comma and no space between the names, such as file,channels");
    } else if (best) |n| try w.print(": did you mean {s}?", .{n});
    try w.writeAll("\nMost scripts need some of: file channels exec env socket event\nAll capabilities:");
    var col: usize = 80;
    inline for (cap_names) |n| {
        if (col + 1 + n.len > 76) {
            try w.writeAll("\n ");
            col = 1;
        }
        try w.print(" {s}", .{n});
        col += 1 + n.len;
    }
    try w.writeAll("\n");
}

/// Writes `prefix` and the reason that the script file `path` cannot be
/// read, in the words of tclsh. A name of a capability gets one more
/// line: `--allow file, channels` makes `channels` the script.
pub fn noScript(w: *std.Io.Writer, prefix: []const u8, path: []const u8, e: anyerror) std.Io.Writer.Error!void {
    const why = switch (e) {
        error.FileNotFound => "no such file or directory",
        error.IsDir => "illegal operation on a directory",
        error.AccessDenied, error.PermissionDenied => "permission denied",
        else => @errorName(e),
    };
    try w.print("{s}couldn't read file \"", .{prefix});
    try clean(w, path);
    try w.print("\": {s}\n", .{why});
    if (std.meta.stringToEnum(Capability, path) != null)
        try w.print("  {s} is a capability: write the list of --allow with no space, such as --allow file,{s}\n", .{ path, path });
}

/// The edit distance of two words: the least count of letters to add, to
/// remove, or to change. A word of more than 24 bytes is far from each
/// name.
fn distance(a: []const u8, b: []const u8) usize {
    if (a.len > 24 or b.len > 24) return 99;
    var row: [25]usize = undefined;
    for (&row, 0..) |*r, i| r.* = i;
    for (a, 1..) |x, i| {
        var diag = row[0];
        row[0] = i;
        for (b, 1..) |y, j| {
            const up = row[j];
            row[j] = @min(@min(up, row[j - 1]) + 1, diag + @intFromBool(std.ascii.toLower(x) != y));
            diag = up;
        }
    }
    return row[b.len];
}

test "an unknown capability gives a hint and all names" {
    var buf: [2048]u8 = undefined;
    const cases = [_][2][]const u8{
        .{ "files", "ztcl: unknown capability \"files\": did you mean file?\nMost scripts need some of: file " },
        .{ "file,Channel", "ztcl: unknown capability \"Channel\": did you mean channels?\n" },
        .{ "evnt", "ztcl: unknown capability \"evnt\": did you mean event?\n" },
        .{ "network", "ztcl: unknown capability \"network\": did you mean socket?\n" },
        .{ "FS", "ztcl: unknown capability \"FS\": did you mean file?\n" },
        .{ "all", "ztcl: unknown capability \"all\": no word turns on each capability. Give each name, such as file,channels\n" },
        .{ "file;channels", "ztcl: unknown capability \"file;channels\": put a comma and no space between the names, such as file,channels\n" },
        .{ "\x1b[31m", "ztcl: unknown capability \"[31m\"\n" },
        .{ "a-word-that-is-longer-than-each-name", "ztcl: unknown capability \"a-word-that-is-longer-than-each-name\"\n" },
    };
    for (cases) |c| {
        var w: std.Io.Writer = .fixed(&buf);
        try unknown(&w, "ztcl: ", c[0]);
        try std.testing.expect(std.mem.startsWith(u8, w.buffered(), c[1]));
        inline for (@typeInfo(Capability).@"enum".field_names) |n|
            try std.testing.expect(std.mem.indexOf(u8, w.buffered(), " " ++ n) != null);
    }
}

test "a script file that cannot be read gives the reason of tclsh" {
    var buf: [512]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try noScript(&w, "ztcl: ", "x.tcl", error.FileNotFound);
    try std.testing.expectEqualStrings("ztcl: couldn't read file \"x.tcl\": no such file or directory\n", w.buffered());
    w = .fixed(&buf);
    try noScript(&w, "ztcl: ", "channels", error.FileNotFound);
    try std.testing.expect(std.mem.endsWith(u8, w.buffered(), "\n  channels is a capability: write the list of --allow with no space, such as --allow file,channels\n"));
}

/// Where the files of the run are: the root folder, `root_outside` when
/// that folder is not the folder of the script or below it, and
/// `host_files` when file and channels reach each file of the user (no
/// root folder, or a root of the top of a disk or of the home folder).
pub const Files = struct {
    root: ?[]const u8 = null,
    root_outside: bool = false,
    host_files: bool = false,
    /// The network policy of a project (its key `net`) that the question
    /// shows, or null.
    net: ?[]const u8 = null,
};

/// The question for `script`: a line for each capability of `bits`, and
/// one for the root folder.
pub fn question(w: *std.Io.Writer, script: []const u8, bits: u64, files: Files) !void {
    try clean(w, script);
    try w.writeAll(" requests these capabilities:\n");
    inline for (@typeInfo(Capability).@"enum".field_names, @typeInfo(Capability).@"enum".field_values) |f_name, f_value| {
        if (bits & f_value != 0) {
            const c: Capability = @fromBackingInt(@intCast(f_value));
            const host = (c == .file or c == .channels) and files.host_files;
            const warn = fullPower(c) or host;
            try w.print("  {s:<10} {s}{s}{s}\n", .{
                f_name,
                if (warn) "WARNING: " else "",
                about(c),
                if (host) ", for each file of your user account" else "",
            });
        }
    }
    if (files.root) |r| {
        try w.print("  {s:<10} {s}file and channels stay inside ", .{ "root", if (files.root_outside or files.host_files) "WARNING: " else "" });
        try clean(w, r);
        if (files.host_files) {
            try w.writeAll(", which holds each file of your user account");
        } else if (files.root_outside) {
            try w.writeAll(", a folder above or beside the folder of the script");
        }
        try w.writeByte('\n');
    }
    if (files.net) |n| {
        if (std.mem.eql(u8, std.mem.trim(u8, n, " \t"), "any")) {
            try w.print("  {s:<10} WARNING: connections to each host of the network\n", .{"net"});
        } else {
            try w.print("  {s:<10} connections to the hosts of the policy ", .{"net"});
            try clean(w, n);
            try w.writeByte('\n');
        }
    }
    try w.writeAll("Run it with these? y: yes, this time  a: always, for this file with this text  n: no\n> ");
}

pub const Answer = enum { yes, always, no };

/// The answer of a line: y or yes, a or always, and each other text is no.
pub fn answer(line: []const u8) Answer {
    const t = std.mem.trim(u8, line, " \t\r\n");
    if (std.ascii.eqlIgnoreCase(t, "y") or std.ascii.eqlIgnoreCase(t, "yes")) return .yes;
    if (std.ascii.eqlIgnoreCase(t, "a") or std.ascii.eqlIgnoreCase(t, "always")) return .always;
    return .no;
}

/// The SHA-256 of the real path of a script and its text, in hex: the
/// key of the store. A copy of the text at another path gets the
/// question again.
pub fn hash(path: []const u8, text: []const u8) [64]u8 {
    var d: [32]u8 = undefined;
    var h = std.crypto.hash.sha2.Sha256.init(.{});
    h.update(path);
    h.update(&.{0});
    h.update(text);
    h.final(&d);
    return std.fmt.bytesToHex(d, .lower);
}

/// The confinement of the files of a run for the store: the root folder,
/// or `host`.
pub fn confinement(root: ?[]const u8) []const u8 {
    return root orelse "host";
}

/// True when `text` has no control character, so it can be a field of a
/// line of the store.
pub fn storable(text: []const u8) bool {
    for (text) |c| if (c < 0x20 or c == 0x7f) return false;
    return true;
}

/// True when a line of the store `store` gives `bits` to the file of
/// hash `key` with the confinement `confine`. A line is
/// `HASH<TAB>NAMES<TAB>CONFINEMENT`: the names of the capabilities with
/// commas, and the root folder or `host`. The confinement must be the
/// same. A line with another count of fields or a control character in
/// a field counts for no file.
pub fn stored(store: []const u8, key: []const u8, bits: u64, confine: []const u8) bool {
    if (!storable(confine)) return false;
    var lines = std.mem.splitScalar(u8, store, '\n');
    while (lines.next()) |line| {
        var fields: [3][]const u8 = undefined;
        var n: usize = 0;
        var f = std.mem.splitScalar(u8, line, '\t');
        while (f.next()) |x| : (n += 1) {
            if (n == 3 or !storable(x)) break;
            fields[n] = x;
        } else if (n == 3) {
            if (!std.mem.eql(u8, fields[0], key)) continue;
            const have = Capability.parse(fields[1]) orelse continue;
            if (have & bits != bits) continue;
            if (!std.mem.eql(u8, fields[2], confine)) continue;
            return true;
        }
    }
    return false;
}

/// The line of the store for the file of hash `key`: the capabilities
/// that the question showed, and the confinement.
pub fn storeLine(a: std.mem.Allocator, key: []const u8, bits: u64, confine: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a, "{s}\t{s}\t{s}\n", .{ key, try names(a, bits, ","), confine });
}

/// The key of a project in the store: the SHA-256 of the real path of
/// its folder, in hex. The key of a script hashes a file path and a
/// text, so the two kinds of key do not meet.
pub fn projectKey(folder: []const u8) [64]u8 {
    return hash("ztcl.project", folder);
}

/// The key of the tests of a project in the store, for the capabilities
/// of `test_allow` (`ztcl test`). An answer for the program gives the
/// tests no capability, and an answer for the tests gives the program
/// none.
pub fn testsKey(folder: []const u8) [64]u8 {
    return hash("ztcl.project test_allow", folder);
}

/// The stored answer "always" of a project: its capabilities, and the
/// hash of the code that it was given for.
pub const ProjectAnswer = struct { have: u64, code: []const u8 };

/// The fields of a line of a project in the store:
/// `KEY<TAB>NAMES<TAB>CONFINEMENT<TAB>CODE`. A line of a script has
/// three fields, so it is no line of a project, and the check of a
/// script counts no line of a project.
fn projectFields(line: []const u8) ?[4][]const u8 {
    var fields: [4][]const u8 = undefined;
    var n: usize = 0;
    var f = std.mem.splitScalar(u8, line, '\t');
    while (f.next()) |x| : (n += 1) {
        if (n == 4 or !storable(x)) return null;
        fields[n] = x;
    }
    return if (n == 4) fields else null;
}

/// The last line of the project of key `key` with the confinement
/// `confine` in the store `store`, or null.
pub fn projectStored(store: []const u8, key: []const u8, confine: []const u8) ?ProjectAnswer {
    var found: ?ProjectAnswer = null;
    var lines = std.mem.splitScalar(u8, store, '\n');
    while (lines.next()) |line| {
        const fields = projectFields(line) orelse continue;
        if (!std.mem.eql(u8, fields[0], key) or !std.mem.eql(u8, fields[2], confine)) continue;
        const have = Capability.parse(fields[1]) orelse continue;
        found = .{ .have = have, .code = fields[3] };
    }
    return found;
}

/// The store `store` with one line for the project of key `key`: the
/// lines of other files and projects stay, each line of this project
/// goes, and a line of `bits` for the code `code` comes at the end. With
/// no bits, the project has no line.
pub fn projectStore(a: std.mem.Allocator, store: []const u8, key: []const u8, bits: u64, confine: []const u8, code: []const u8) ![]const u8 {
    var w: std.Io.Writer.Allocating = .init(a);
    var lines = std.mem.splitScalar(u8, store, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        if (projectFields(line)) |fields| if (std.mem.eql(u8, fields[0], key)) continue;
        try w.writer.print("{s}\n", .{line});
    }
    if (bits != 0) try w.writer.print("{s}\t{s}\t{s}\t{s}\n", .{ key, try names(a, bits, ","), confine, code });
    return w.written();
}

/// The key of the network policy of a project in the store, apart from
/// the key of its capabilities.
pub fn netKey(folder: []const u8) [64]u8 {
    return hash("ztcl.project net", folder);
}

/// The fields of a line of the network policy of a project:
/// `KEY<TAB>net<TAB>POLICY<TAB>CODE`. The word `net` is no capability,
/// so the checks of a script and of the capabilities of a project count
/// no such line.
fn netFields(line: []const u8) ?[4][]const u8 {
    const f = projectFields(line) orelse return null;
    return if (std.mem.eql(u8, f[1], "net")) f else null;
}

/// True when the last line of the network policy of key `key` in the
/// store `store` gives the policy `policy` to the code `code`. A changed
/// policy or changed code gets the question again.
pub fn netStored(store: []const u8, key: []const u8, policy: []const u8, code: []const u8) bool {
    var found = false;
    var lines = std.mem.splitScalar(u8, store, '\n');
    while (lines.next()) |line| {
        const f = netFields(line) orelse continue;
        if (!std.mem.eql(u8, f[0], key)) continue;
        found = std.mem.eql(u8, f[2], policy) and std.mem.eql(u8, f[3], code);
    }
    return found;
}

/// The store `store` with one line of the network policy of key `key`:
/// the other lines stay, and the line of `policy` for the code `code`
/// comes at the end.
pub fn netStore(a: std.mem.Allocator, store: []const u8, key: []const u8, policy: []const u8, code: []const u8) ![]const u8 {
    var w: std.Io.Writer.Allocating = .init(a);
    var lines = std.mem.splitScalar(u8, store, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        if (netFields(line)) |f| if (std.mem.eql(u8, f[0], key)) continue;
        try w.writer.print("{s}\n", .{line});
    }
    try w.writer.print("{s}\tnet\t{s}\t{s}\n", .{ key, policy, code });
    return w.written();
}

test "the store keeps one line of the network policy of a project" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const clock = @backingInt(Capability.clock);
    const key = netKey("/home/u/proj");
    const pkey = projectKey("/home/u/proj");
    var s = try projectStore(a, "", &pkey, clock, "host", "c1");
    s = try netStore(a, s, &key, "allow=example.com:443", "c1");
    try std.testing.expect(netStored(s, &key, "allow=example.com:443", "c1"));
    try std.testing.expect(!netStored(s, &key, "any", "c1"));
    try std.testing.expect(!netStored(s, &key, "allow=example.com:443", "c2"));
    try std.testing.expect(!netStored(s, &pkey, "allow=example.com:443", "c1"));
    // The line of the policy is no answer for the capabilities.
    try std.testing.expectEqual(clock, projectStored(s, &pkey, "host").?.have);
    try std.testing.expect(projectStored(s, &key, "host") == null);
    try std.testing.expect(!stored(s, &key, 0, "allow=example.com:443"));
    s = try netStore(a, s, &key, "any", "c1");
    try std.testing.expect(netStored(s, &key, "any", "c1"));
    try std.testing.expectEqual(2, std.mem.count(u8, s, "\n"));
    var q: std.Io.Writer.Allocating = .init(a);
    try question(&q.writer, "/p/ztcl.project", 0, .{ .net = "any" });
    try std.testing.expect(std.mem.indexOf(u8, q.written(), "  net        WARNING: connections to each host of the network\n") != null);
}

test "the store keeps one line for a project, with its code" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const clock = @backingInt(Capability.clock);
    const exec = @backingInt(Capability.exec);
    const key = projectKey("/home/u/proj");
    const script = try storeLine(a, &hash("/home/u/t.tcl", "puts hi"), clock, "host");
    try std.testing.expect(projectStored(script, &key, "host") == null);
    var s = try projectStore(a, script, &key, clock | exec, "host", "c1");
    const got = projectStored(s, &key, "host").?;
    try std.testing.expectEqual(clock | exec, got.have);
    try std.testing.expectEqualStrings("c1", got.code);
    // The line of the script stays, and its check counts no line of a
    // project.
    try std.testing.expect(std.mem.startsWith(u8, s, script));
    try std.testing.expect(!stored(s, &key, clock, "host"));
    // A new answer takes the place of the old line.
    s = try projectStore(a, s, &key, clock, "host", "c2");
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, s, &key));
    try std.testing.expectEqual(clock, projectStored(s, &key, "host").?.have);
    try std.testing.expectEqualStrings("c2", projectStored(s, &key, "host").?.code);
    // Another confinement, and no bits: no line.
    try std.testing.expect(projectStored(s, &key, "/srv") == null);
    s = try projectStore(a, s, &key, 0, "host", "c2");
    try std.testing.expect(projectStored(s, &key, "host") == null);
    try std.testing.expectEqualStrings(script, s);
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
    try std.testing.expectEqualStrings("the line #: root has a control character", (try parse(a, "#: root a\x1bb\n")).err.msg);
}

test "the question names each capability, and warns for the power of the user" {
    var buf: [1024]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    const bits = @backingInt(Capability.file) | @backingInt(Capability.exec) | @backingInt(Capability.event);
    try question(&w, "app.tcl", bits, .{ .host_files = true });
    try std.testing.expectEqualStrings(
        \\app.tcl requests these capabilities:
        \\  file       WARNING: the file command: names, copies, deletes, and attributes, for each file of your user account
        \\  event      the event loop: after, vwait, update, and fileevent
        \\  exec       WARNING: run programs, with the full power and the environment of your user account
        \\Run it with these? y: yes, this time  a: always, for this file with this text  n: no
        \\
    ++ "> ", w.buffered());
    w = .fixed(&buf);
    try question(&w, "app.tcl", @backingInt(Capability.file), .{ .root = "/home/u/app" });
    try std.testing.expect(std.mem.indexOf(u8, w.buffered(), "WARNING") == null);
    try std.testing.expect(std.mem.indexOf(u8, w.buffered(), "  root       file and channels stay inside /home/u/app\n") != null);
    // A root above the script, and the home folder.
    w = .fixed(&buf);
    try question(&w, "app.tcl", @backingInt(Capability.file), .{ .root = "/home/u", .root_outside = true });
    try std.testing.expect(std.mem.indexOf(u8, w.buffered(), "  root       WARNING: file and channels stay inside /home/u, a folder above or beside the folder of the script\n") != null);
    w = .fixed(&buf);
    try question(&w, "app.tcl", @backingInt(Capability.file), .{ .root = "/", .root_outside = true, .host_files = true });
    try std.testing.expect(std.mem.indexOf(u8, w.buffered(), "  file       WARNING: ") != null);
    try std.testing.expect(std.mem.indexOf(u8, w.buffered(), "stay inside /, which holds each file of your user account\n") != null);
    // A path and a folder name with codes of a terminal.
    w = .fixed(&buf);
    try question(&w, "a\x1b[2Jpp.tcl", 0, .{ .root = "x\ny\x1b]0;t\x07\xc2\x9b" });
    try std.testing.expect(std.mem.indexOf(u8, w.buffered(), "a[2Jpp.tcl requests") != null);
    try std.testing.expect(std.mem.indexOf(u8, w.buffered(), "stay inside xy]0;t\n") != null);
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
    const k = hash("/srv/app/a.tcl", "#: allow thread\nputs hi\n");
    const bits = @backingInt(Capability.thread) | @backingInt(Capability.meter);
    const store = try std.mem.concat(a, u8, &.{ "junk line\n", try storeLine(a, &k, bits, "/srv/app") });
    try std.testing.expect(stored(store, &k, @backingInt(Capability.thread), "/srv/app"));
    // A capability that the line does not have, another root, the files
    // of the host, a changed file, and the same text at another path.
    try std.testing.expect(!stored(store, &k, @backingInt(Capability.exec), "/srv/app"));
    try std.testing.expect(!stored(store, &k, @backingInt(Capability.thread), "/srv/other"));
    try std.testing.expect(!stored(store, &k, @backingInt(Capability.thread), confinement(null)));
    const k2 = hash("/srv/app/a.tcl", "#: allow thread\nputs hi!\n");
    try std.testing.expect(!stored(store, &k2, @backingInt(Capability.thread), "/srv/app"));
    const k3 = hash("/tmp/a.tcl", "#: allow thread\nputs hi\n");
    try std.testing.expect(!stored(store, &k3, @backingInt(Capability.thread), "/srv/app"));
    // A line of 4 fields, a line with a control character, and a
    // confinement with a newline count for no file.
    const forged = try std.fmt.allocPrint(a, "{s}\texec\thost\textra\n{s}\texec\tho\x1bst\n", .{ &k, &k });
    try std.testing.expect(!stored(forged, &k, @backingInt(Capability.exec), "host"));
    try std.testing.expect(!stored(forged, &k, @backingInt(Capability.exec), "ho\x1bst"));
    const two = try storeLine(a, &k, @backingInt(Capability.exec), "x\ny");
    try std.testing.expect(!stored(two, &k, @backingInt(Capability.exec), "x\ny"));
    try std.testing.expect(!storable("x\ny") and !storable("a\tb") and storable("/srv/app"));
    // A line with CR LF ends in a field with a control character.
    const crlf = try std.fmt.allocPrint(a, "{s}\texec\thost\r\n", .{&k});
    try std.testing.expect(!stored(crlf, &k, @backingInt(Capability.exec), "host"));
}
