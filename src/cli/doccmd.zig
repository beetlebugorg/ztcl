//! `ztcl doc`: the pages of the commands and of the modules in the
//! terminal (ztcl#568).
//!
//!   ztcl doc NAME ?SUBCOMMAND?   the page of a command, a subcommand, or
//!                                a module
//!   ztcl doc -all                each name
//!
//! The program has the synopsis and the options of each command
//! (`reftable.zig`). The full pages are in the doc pack, which is not in
//! the program: 1.2 MB in the release, the runtime `docs` of
//! `runtimes.zig`. tools/release/docs.tcl writes it, and its file
//! `index.txt` has a line for each name: the name, a tab, and the files of
//! its text. The pack comes as `ztcl build --target` gets a runtime
//! (`release.zig`), with the check of the signature and the SHA-256:
//! with no question with `--yes` or ZTCL_RUNTIME_DOWNLOAD=1, and after a
//! question on a terminal. A script with neither one makes no request to
//! the network.
//!
//! With no pack, the command prints the short text of the program, and
//! one line of stderr says how to get the pages. It asks no question
//! then: a person who said no, or who has no network, would get it again
//! at each call. So the question is only for a name that the program
//! does not know, such as a module that is no command.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const runtimes = @import("runtimes.zig").R;
const reftable = @import("../shell/reftable.zig");
const isHelp = @import("usage.zig").isHelp;
const Io = std.Io;

pub const usage =
    \\usage: ztcl doc [--yes | --offline] NAME [SUBCOMMAND]
    \\       ztcl doc -all
    \\
    \\Prints the page of a command, a subcommand, or a module of ztcl, such as
    \\`ztcl doc lsort`, `ztcl doc string range`, or `ztcl doc ztcl::json`. -all
    \\lists each name.
    \\
    \\The pages are in the doc pack of the release, which is not in the program.
    \\`ztcl runtime install docs` or --yes downloads it, checks its signature, and
    \\keeps it in the cache of the user. After that, no page needs a network.
    \\Without the pack, the command prints the synopsis and the options. It asks
    \\for the download only for a name with no such text, such as a module.
    \\
    \\  --yes      download the doc pack with no question when it is missing
    \\  --offline  ask no question and make no request to the network
    \\
    \\`ztcl runtime install docs` gets the pack too, and `ztcl runtime remove docs`
    \\removes it.
    \\
    \\Environment:
    \\  ZTCL_RUNTIME_DOWNLOAD=1  download with no question, as --yes does
    \\
    \\More: https://beetlebug.org/ztcl/reference/
    \\
;

const reference = "https://beetlebug.org/ztcl/reference/";
const max_index = 1 << 20;
const max_page = 4 << 20;

pub fn run(io: Io, a: std.mem.Allocator, env: *const std.process.Environ.Map, args: []const [:0]const u8, out: *Io.Writer, err: *Io.Writer) !u8 {
    return runFrom(io, a, env, runtimes.sourceOf(env), args, out, err);
}

/// `run` with the doc pack from the release `src`.
fn runFrom(io: Io, a: std.mem.Allocator, env: *const std.process.Environ.Map, src: runtimes.Source, args: []const [:0]const u8, out: *Io.Writer, err: *Io.Writer) !u8 {
    var yes = false;
    var offline = false;
    var all = false;
    var words: std.ArrayList([]const u8) = .empty;
    for (args) |w| {
        if (isHelp(w)) {
            try out.writeAll(usage);
            return 0;
        }
        if (std.mem.eql(u8, w, "--yes")) {
            yes = true;
        } else if (std.mem.eql(u8, w, "--offline")) {
            offline = true;
        } else if (std.mem.eql(u8, w, "-all")) {
            all = true;
        } else if (words.items.len == 0 and w.len > 1 and w[0] == '-') {
            try err.print("ztcl doc: unknown option \"{s}\"\n{s}", .{ w, usage });
            return 64;
        } else try words.append(a, w);
    }
    if (all != (words.items.len == 0) or (yes and offline)) {
        try err.writeAll(usage);
        return 64;
    }
    if (all) return list(io, a, env, src, out);

    const joined = try std.mem.join(a, " ", words.items);
    const name = if (std.mem.startsWith(u8, joined, "::") and joined.len > 2) joined[2..] else joined;
    const consent: runtimes.Consent = if (offline) .never else runtimes.consentOf(env, yes);
    const short = try reftable.page(a, name);
    const no_question = consent == .ask and short != null;
    const index = try installed(io, a, env, src) orelse if (no_question) null else runtimes.obtainFrom(io, a, env, src, "docs", consent, err);
    if (index) |path| {
        if (try pages(io, a, path, name)) |text| {
            try out.writeAll(text);
            return 0;
        }
    } else if (no_question and src.key != null) {
        try err.writeAll("ztcl doc: this is the short text. For the full page, run `ztcl runtime install docs` one time, or give --yes.\n");
    } else try advise(io, a, env, src, consent, err);

    // The short text of the program.
    if (short) |text| {
        try out.print("{s}\n", .{text});
        if (index == null) try out.print("The full page with the description and the examples: {s}\n", .{reference});
        return 0;
    }
    try out.print("ztcl doc: no entry for {s}. ztcl doc -all lists each {s}.\n", .{ name, if (index == null) "command" else "name" });
    return 1;
}

/// The index of the doc pack on this computer, or null: next to the
/// program, as a package of a system puts it, or in the cache.
fn installed(io: Io, a: std.mem.Allocator, env: *const std.process.Environ.Map, src: runtimes.Source) !?[]const u8 {
    if (std.process.executableDirPathAlloc(io, a)) |dir| {
        const shipped = try std.fs.path.join(a, &.{ dir, "..", "lib", "ztcl", "runtime", "docs", "index.txt" });
        if (runtimes.exists(io, shipped)) return shipped;
    } else |_| {}
    const base = runtimes.cacheBase(a, env) catch return null;
    const cached = try std.fs.path.join(a, &.{ base, src.version, "docs", "index.txt" });
    return if (runtimes.exists(io, cached)) cached else null;
}

/// Says on stderr how to get the pages. `obtainFrom` has the message for a
/// script that gives no consent, so this adds nothing there.
fn advise(io: Io, a: std.mem.Allocator, env: *const std.process.Environ.Map, src: runtimes.Source, consent: runtimes.Consent, err: *Io.Writer) !void {
    if (src.key == null) {
        try err.writeAll("ztcl doc: this build of ztcl has no key for the signature of the doc pack, so it downloads none.\n");
        return;
    }
    if (consent == .ask and !(Io.File.stdin().isTty(io) catch false)) return;
    const base = runtimes.cacheBase(a, env) catch {
        try err.writeAll("ztcl doc: no folder for the cache of the user, so there is no place for the doc pack.\n");
        return;
    };
    try err.print(
        \\ztcl doc: the full pages need the doc pack, one download: `ztcl runtime install docs`.
        \\With no network here, run that command on a computer with ztcl {s} and a network,
        \\and copy the folder of the file that it prints to {s}.
        \\
    , .{ src.version, try std.fs.path.join(a, &.{ base, src.version, "docs" }) });
}

/// The files of `name` in the text of an index, or null.
fn filesOf(index: []const u8, name: []const u8) ?[]const u8 {
    var lines = std.mem.tokenizeAny(u8, index, "\r\n");
    while (lines.next()) |l| {
        if (l[0] == '#') continue;
        const tab = std.mem.indexOfScalar(u8, l, '\t') orelse continue;
        if (std.mem.eql(u8, l[0..tab], name)) return l[tab + 1 ..];
    }
    return null;
}

/// True for a path of the doc pack: letters, digits, and `. _ - /`, with
/// no `..` and no `/` at the start. So it has no drive and no backslash.
fn plainPath(f: []const u8) bool {
    if (f.len == 0 or f[0] == '/' or std.mem.indexOf(u8, f, "..") != null) return false;
    for (f) |c| if (!std.ascii.isAlphanumeric(c) and std.mem.indexOfScalar(u8, "._-/", c) == null) return false;
    return true;
}

/// The text of `name` from the doc pack with the index at `path`, or null.
/// A name with two files, such as a module with an entry in the command
/// reference, has both texts.
fn pages(io: Io, a: std.mem.Allocator, path: []const u8, name: []const u8) !?[]const u8 {
    const cwd = Io.Dir.cwd();
    const index = cwd.readFileAlloc(io, path, a, .limited(max_index)) catch return null;
    const files = filesOf(index, name) orelse return null;
    const dir = std.fs.path.dirname(path) orelse return null;
    var text: std.ArrayList(u8) = .empty;
    var it = std.mem.tokenizeScalar(u8, files, ' ');
    while (it.next()) |f| {
        if (!plainPath(f)) return null;
        const one = cwd.readFileAlloc(io, try std.fs.path.join(a, &.{ dir, f }), a, .limited(max_page)) catch return null;
        if (text.items.len > 0) try text.appendSlice(a, "\n");
        try text.appendSlice(a, one);
    }
    return if (text.items.len > 0) text.items else null;
}

/// Each command of the program, then the names of the doc pack that are no
/// command of it and no subcommand. It makes no request to the network.
fn list(io: Io, a: std.mem.Allocator, env: *const std.process.Environ.Map, src: runtimes.Source, out: *Io.Writer) !u8 {
    for (try reftable.allNames(a)) |n| try out.print("{s}\n", .{n});
    const path = try installed(io, a, env, src) orelse return 0;
    const index = Io.Dir.cwd().readFileAlloc(io, path, a, .limited(max_index)) catch return 0;
    var lines = std.mem.tokenizeAny(u8, index, "\r\n");
    while (lines.next()) |l| {
        const name = l[0 .. std.mem.indexOfScalar(u8, l, '\t') orelse continue];
        if (l[0] == '#' or std.mem.indexOfScalar(u8, name, ' ') != null or reftable.entry(name) != null) continue;
        try out.print("{s}\n", .{name});
    }
    return 0;
}

test "ztcl doc: a path of the pack has no drive, no backslash, and no way up (#568)" {
    for ([_][]const u8{ "ref/lsort.txt", "modules/web-audio.txt", "ref/string.range.txt", "ref/tcl_x.txt" }) |f| try std.testing.expect(plainPath(f));
    for ([_][]const u8{ "", "/etc/passwd", "../x", "ref/../../x", "C:x", "C:\\x", "\\x", "ref\\x", "a b", "x\x00" }) |f| try std.testing.expect(!plainPath(f));
}

test "ztcl doc: the doc pack downloads once with consent, and never with --offline (ztcl#568)" {
    const release = @import("release.zig");
    const zipwrite = @import("../zipwrite.zig");
    const t = std.testing;
    const io = t.io;
    const Ed25519 = std.crypto.sign.Ed25519;
    const Sha256 = std.crypto.hash.sha2.Sha256;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(io, ".", a);
    var env: std.process.Environ.Map = .init(a);
    try env.put("HOME", root);
    try env.put("XDG_CACHE_HOME", root);
    try env.put("LOCALAPPDATA", root);

    // A release 9.8.7 with a signed manifest and a small doc pack.
    const v = "9.8.7";
    const zip = try zipwrite.write(a, &.{
        .{ .name = "index.txt", .data = "# names\nlsort\tref/lsort.txt\nstring range\tref/string.range.txt\nztcl::avr\tmodules/avr.txt\nztcl::json\tref/json.txt modules/json.txt\nbad\t../x.txt\n" },
        .{ .name = "ref/lsort.txt", .data = "the full page of lsort\n" },
        .{ .name = "ref/string.range.txt", .data = "the page of string range\n" },
        .{ .name = "ref/json.txt", .data = "the entry\n" },
        .{ .name = "modules/avr.txt", .data = "the module avr\n" },
        .{ .name = "modules/json.txt", .data = "the module\n" },
    }, false);
    var digest: [Sha256.digest_length]u8 = undefined;
    Sha256.hash(zip, &digest, .{});
    const kp = Ed25519.KeyPair.generateDeterministic(@as([32]u8, @splat(5))) catch unreachable;
    const manifest = try std.fmt.allocPrint(a, "{{\"version\":\"{s}\",\"runtimes\":[{{\"target\":\"docs\",\"file\":\"sdk.zip\",\"asset\":\"docs.gz\",\"size\":{d},\"sha256\":\"{s}\"}}]}}", .{ v, zip.len, std.fmt.bytesToHex(digest, .lower) });
    const sig = std.fmt.bytesToHex((try kp.sign(manifest, null)).toBytes(), .lower);
    const good = [_][2][]const u8{
        .{ "/v" ++ v ++ "/ztcl-runtimes-" ++ v ++ ".json", manifest },
        .{ "/v" ++ v ++ "/ztcl-runtimes-" ++ v ++ ".json.sig", &sig },
        .{ "/v" ++ v ++ "/docs.gz", try release.testGzip(a, zip) },
    };
    var server: release.TestRelease = .{ .server = try (try Io.net.IpAddress.parseIp4("127.0.0.1", 0)).listen(io, .{ .reuse_address = true }), .routes = &good };
    const th = try std.Thread.spawn(.{}, release.TestRelease.run, .{&server});
    defer server.finish(th);
    const base = try std.fmt.allocPrint(a, "http://127.0.0.1:{d}", .{server.server.socket.address.getPort()});
    const src: runtimes.Source = .{ .key = kp.public_key, .base = base, .list = base, .version = v };

    const Case = struct {
        args: []const [:0]const u8,
        code: u8 = 0,
        out: []const u8,
        err: []const u8 = "",
        /// The requests of the server after the case.
        requests: u32,
        src: ?runtimes.Source = null,
    };
    const other = Ed25519.KeyPair.generateDeterministic(@as([32]u8, @splat(6))) catch unreachable;
    var stranger = src;
    stranger.key = other.public_key;
    for ([_]Case{
        // --offline: the short text of the program, and no request.
        .{ .args = &.{ "--offline", "lsort" }, .out = "lsort ?OPTION ...? LIST\n", .err = "`ztcl runtime install docs`", .requests = 0 },
        .{ .args = &.{ "--offline", "ztcl::avr" }, .code = 1, .out = "no entry for ztcl::avr", .err = "With no network here", .requests = 0 },
        .{ .args = &.{ "--offline", "--yes", "lsort" }, .code = 64, .out = "", .err = "usage: ztcl doc", .requests = 0 },
        .{ .args = &.{ "lsort", "-all" }, .code = 64, .out = "", .err = "usage: ztcl doc", .requests = 0 },
        .{ .args = &.{}, .code = 64, .out = "", .err = "usage: ztcl doc", .requests = 0 },
        // A pack with the signature of another key does not install.
        .{ .args = &.{ "--yes", "lsort" }, .out = "lsort ?OPTION ...? LIST\n", .err = "the signature of the manifest", .requests = 2, .src = stranger },
        // A name that the program knows asks nothing, on a terminal too.
        .{ .args = &.{"lsort"}, .out = "lsort ?OPTION ...? LIST\n", .err = "ztcl doc: this is the short text.", .requests = 2 },
        // --yes downloads the pack one time.
        .{ .args = &.{ "--yes", "lsort" }, .out = "the full page of lsort\n", .err = "ztcl: downloading the doc pack", .requests = 5 },
        .{ .args = &.{"lsort"}, .out = "the full page of lsort\n", .requests = 5 },
        .{ .args = &.{ "string", "range" }, .out = "the page of string range\n", .requests = 5 },
        .{ .args = &.{ "--offline", "::ztcl::json" }, .out = "the entry\n\nthe module\n", .requests = 5 },
        .{ .args = &.{"-all"}, .out = "\nztcl::avr\n", .requests = 5 },
        // A name that the pack does not have, and one with a bad path.
        .{ .args = &.{"lindex"}, .out = "lindex LIST", .requests = 5 },
        .{ .args = &.{"bad"}, .code = 1, .out = "no entry for bad. ztcl doc -all lists each name.", .requests = 5 },
    }) |c| {
        var out: Io.Writer.Allocating = .init(a);
        var err: Io.Writer.Allocating = .init(a);
        errdefer std.debug.print("ztcl doc {f}: out <{s}> err <{s}>\n", .{ std.json.fmt(c.args, .{}), out.written(), err.written() });
        try t.expectEqual(c.code, try runFrom(io, a, &env, c.src orelse src, c.args, &out.writer, &err.writer));
        try t.expect(std.mem.indexOf(u8, out.written(), c.out) != null);
        try t.expect(std.mem.indexOf(u8, err.written(), c.err) != null);
        if (c.err.len == 0) try t.expectEqualStrings("", err.written());
        try t.expectEqual(c.requests, server.requests.load(.monotonic));
    }
}
