//! `ztcl fmt`: the command of `fmt.zig` (ztcl#566). It reads the files and
//! the folders of its words and writes each file that changes.
//!
//! Before a file changes, `fmt.same` has to find the same words in the old
//! and in the new text. The new text goes into a file beside the old one,
//! which then takes its name, so a full disk loses no program.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const fmt = @import("../fmt.zig");
const lsp = @import("../lsp.zig");
const sys = @import("../sys.zig");
const vetcmd = @import("vetcmd.zig");
const Plain = vetcmd.Plain;
const isHelp = @import("usage.zig").isHelp;
const eql = std.mem.eql;

pub const usage =
    \\usage: ztcl fmt [-l] [-d] FILE|FOLDER ...
    \\       ztcl fmt - < FILE
    \\
    \\Writes Tcl source in one format, and changes only blanks and ends of lines
    \\between words. It runs none of the code. In a FOLDER it takes the files *.tcl,
    \\*.tm, and *.test. With - it reads stdin and writes to stdout.
    \\
    \\The format: four spaces for each level, one space between words, and at most
    \\one empty line in a row. Columns that you lined up in lines of the same
    \\command stay. A text in quotes, data in braces, and a block of a command that
    \\ztcl does not know stay as they are. When your program has a command of its
    \\own with a known name, such as time or test, its braces count as a script.
    \\
    \\  -l  print the names of the files that would change, and write nothing
    \\  -d  print what would change as a diff, and write nothing
    \\
    \\The status is 0, or 1 when -l or -d finds a file that would change, and 2 when
    \\a file cannot be read, parsed, or written.
    \\
;

const Mode = enum { write, list, diff };

const Files = struct {
    io: Io,
    gpa: Allocator,
    /// The paths of a folder.
    a: Allocator,
    out: *Io.Writer,
    err: *Io.Writer,
    mode: Mode,
    count: usize = 0,
    changed: bool = false,
    failed: bool = false,

    pub fn full(r: *Files) bool {
        return r.count >= vetcmd.max_files;
    }

    pub fn fail(r: *Files, path: []const u8, e: anyerror) !void {
        r.failed = true;
        try r.err.print("ztcl fmt: cannot read {f}: {t}\n", .{ Plain{ .s = path }, e });
    }

    pub fn file(r: *Files, path: []const u8) !void {
        r.count += 1;
        var arena: std.heap.ArenaAllocator = .init(r.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const src = Io.Dir.cwd().readFileAlloc(r.io, path, a, .limited(vetcmd.max_file)) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return r.fail(path, e),
        };
        // The same program gives the same output on each platform.
        const shown = if (std.fs.path.sep == '\\') try std.mem.replaceOwned(u8, a, path, "\\", "/") else path;
        const got = (try r.text(a, shown, src)) orelse return;
        if (eql(u8, src, got)) return;
        r.changed = true;
        switch (r.mode) {
            .list => try r.out.print("{f}\n", .{Plain{ .s = shown }}),
            .diff => try diff(a, r.out, shown, src, got),
            .write => r.replace(a, path, got) catch |e| {
                r.failed = true;
                try r.err.print("ztcl fmt: cannot write {f}: {t}\n", .{ Plain{ .s = shown }, e });
            },
        }
    }

    /// The new text, or null after a message.
    fn text(r: *Files, a: Allocator, shown: []const u8, src: []const u8) !?[]const u8 {
        const got = fmt.format(a, src) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Parse => {
                r.failed = true;
                var idx = try lsp.Index.build(r.gpa, src);
                defer idx.deinit();
                if (idx.diags.len > 0) {
                    try r.err.print("ztcl fmt: {f}:{d}: {f}\n", .{ Plain{ .s = shown }, idx.diags[0].range.start.line + 1, Plain{ .s = idx.diags[0].message } });
                } else try r.err.print("ztcl fmt: cannot parse {f}\n", .{Plain{ .s = shown }});
                return null;
            },
        };
        const right = fmt.same(a, src, got) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Parse => false,
        };
        if (right) return got;
        r.failed = true;
        try r.err.print("ztcl fmt: a mistake of ztcl: the new text of {f} is another program, so the file stays as it is\n", .{Plain{ .s = shown }});
        return null;
    }

    fn replace(r: *Files, a: Allocator, path: []const u8, got: []const u8) !void {
        const cwd = Io.Dir.cwd();
        // A link stays a link: the file that it names changes.
        const real = cwd.realPathFileAlloc(r.io, path, a) catch path;
        const st = try cwd.statFile(r.io, real, .{});
        // A file that nobody may write is not for us either.
        const old = try cwd.openFile(r.io, real, .{ .mode = .read_write });
        old.close(r.io);
        var new = try cwd.createFileAtomic(r.io, real, .{ .permissions = st.permissions, .replace = true });
        defer new.deinit(r.io);
        try new.file.writeStreamingAll(r.io, got);
        // The umask took bits away.
        new.file.setPermissions(r.io, st.permissions) catch {};
        try new.replace(r.io);
    }
};

/// The start from the program: `args` are the words after `fmt`. Gives the
/// exit code.
pub fn start(io: Io, gpa: Allocator, args: []const [:0]const u8) !u8 {
    var out_buf: [8192]u8 = undefined;
    var out: Io.File.Writer = .initStreaming(sys.stdFile(.stdout()), io, &out_buf);
    defer out.interface.flush() catch {};
    var err_buf: [1024]u8 = undefined;
    var err: Io.File.Writer = .initStreaming(sys.stdFile(.stderr()), io, &err_buf);
    defer err.interface.flush() catch {};
    return run(io, gpa, args, &out.interface, &err.interface);
}

pub fn run(io: Io, gpa: Allocator, args: []const [:0]const u8, out: *Io.Writer, err: *Io.Writer) !u8 {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var r: Files = .{ .io = io, .gpa = gpa, .a = arena.allocator(), .out = out, .err = err, .mode = .write };
    var words = args;
    while (words.len > 0 and words[0].len > 1 and words[0][0] == '-') : (words = words[1..]) {
        if (isHelp(words[0])) {
            try out.writeAll(usage);
            return 0;
        }
        if (eql(u8, words[0], "--")) {
            words = words[1..];
            break;
        }
        if (eql(u8, words[0], "-l")) {
            r.mode = .list;
        } else if (eql(u8, words[0], "-d")) {
            r.mode = .diff;
        } else {
            try err.print("ztcl fmt: unknown option {s}\n{s}", .{ words[0], usage });
            return 64;
        }
    }
    if (words.len == 0) {
        try err.writeAll(usage);
        return 64;
    }
    if (words.len == 1 and eql(u8, words[0], "-")) {
        var buf: [1 << 16]u8 = undefined;
        var in: Io.File.Reader = .initStreaming(sys.stdFile(.stdin()), io, &buf);
        const src = try in.interface.allocRemaining(r.a, .limited(vetcmd.max_file));
        const got = (try r.text(r.a, "stdin", src)) orelse return 2;
        const new = !eql(u8, src, got);
        switch (r.mode) {
            .write => try out.writeAll(got),
            .list => if (new) try out.writeAll("stdin\n"),
            .diff => if (new) try diff(r.a, out, "stdin", src, got),
        }
        return @intFromBool(new and r.mode != .write);
    }
    for (words) |w| {
        const st = Io.Dir.cwd().statFile(io, w, .{}) catch |e| {
            try r.fail(w, e);
            continue;
        };
        if (st.kind == .directory) try vetcmd.folder(&r, w, 0) else try r.file(w);
    }
    if (r.failed) return 2;
    return @intFromBool(r.changed and r.mode != .write);
}

// ---- The diff ----

const context = 3;

fn split(a: Allocator, src: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var i: usize = 0;
    while (i < src.len) {
        const e = if (std.mem.indexOfScalarPos(u8, src, i, '\n')) |k| k + 1 else src.len;
        try out.append(a, src[i..e]);
        i = e;
    }
    return out.items;
}

/// Writes a unified diff. A format leaves most lines at their place, so a
/// look at the next lines finds where both texts meet again.
fn diff(a: Allocator, out: *Io.Writer, path: []const u8, old: []const u8, new: []const u8) !void {
    const x = try split(a, old);
    const y = try split(a, new);
    try out.print("--- {f}\n+++ {f}\n", .{ Plain{ .s = path }, Plain{ .s = path } });
    const Change = struct { x: usize, xe: usize, y: usize, ye: usize };
    var all: std.ArrayList(Change) = .empty;
    var i: usize = 0;
    var j: usize = 0;
    while (i < x.len or j < y.len) {
        if (i < x.len and j < y.len and eql(u8, x[i], y[j])) {
            i += 1;
            j += 1;
            continue;
        }
        const m = meet(x[i..], y[j..]);
        try all.append(a, .{ .x = i, .xe = i + m[0], .y = j, .ye = j + m[1] });
        i += m[0];
        j += m[1];
    }
    var k: usize = 0;
    while (k < all.items.len) {
        var e = k + 1;
        while (e < all.items.len and all.items[e].x - all.items[e - 1].xe <= 2 * context) e += 1;
        const first = all.items[k];
        const last = all.items[e - 1];
        const lead = @min(first.x, context);
        const trail = @min(x.len - last.xe, context);
        const xn = last.xe + trail - (first.x - lead);
        const yn = last.ye + trail - (first.y - lead);
        try out.print("@@ -{d},{d} +{d},{d} @@\n", .{ first.x - lead + @intFromBool(xn > 0), xn, first.y - lead + @intFromBool(yn > 0), yn });
        try lines(out, ' ', x[first.x - lead .. first.x]);
        for (all.items[k..e], k..) |c, n| {
            try lines(out, '-', x[c.x..c.xe]);
            try lines(out, '+', y[c.y..c.ye]);
            try lines(out, ' ', x[c.xe..if (n + 1 < e) all.items[n + 1].x else c.xe + trail]);
        }
        k = e;
    }
}

/// How many lines of each text come before the next line that both have.
fn meet(x: []const []const u8, y: []const []const u8) [2]usize {
    var sum: usize = 1;
    while (sum < 200) : (sum += 1) {
        for (0..sum + 1) |i| {
            const j = sum - i;
            if (i >= x.len or j >= y.len) continue;
            // An empty line or a brace alone is in many places.
            if (!eql(u8, x[i], y[j])) continue;
            const two = (i + 1 == x.len and j + 1 == y.len) or (i + 1 < x.len and j + 1 < y.len and eql(u8, x[i + 1], y[j + 1]));
            if (two or std.mem.trim(u8, x[i], " \t\r\n{}").len > 0) return .{ i, j };
        }
    }
    // Each word stays, so the same count of lines on both sides moves on.
    return .{ @min(x.len, 1), @min(y.len, 1) };
}

fn lines(out: *Io.Writer, sign: u8, all: []const []const u8) !void {
    for (all) |l| {
        try out.writeByte(sign);
        try out.writeAll(l);
        if (l.len == 0 or l[l.len - 1] != '\n') try out.writeAll("\n\\ No newline at end of file\n");
    }
}
