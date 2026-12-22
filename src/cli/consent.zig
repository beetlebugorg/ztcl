//! The question for the consent of the user before a run: the
//! capabilities of the lines of a script (ztcl#1127), and the
//! capabilities and the network policy of a project (`ztcl run`,
//! ztcl#1166, ztcl#1495). `ztk run` asks the same question with these
//! functions, so the two programs share one store of the answers
//! "always" (`~/.ztcl_allow`) and one text of the question.
//!
//! `ask` reads the store, puts the question on the terminal (stdin and
//! stderr), and writes the answer "always" to the store. With no
//! terminal it writes the flags that give the request on the command
//! line, and the run stops. The keys typed before the question are
//! dropped, so a script or a paste cannot answer it.
//!
//! `askProject` asks for a project: the capabilities of `allow` that
//! `--allow` and the store do not give, and the policy of `net` other
//! than `loopback` that `--net` and the store do not give. A stored
//! answer of the capabilities holds for the real path of the folder and
//! the hash of the code (ztcl#1195). The stored policy holds for the
//! same folder, the same policy, and the same code.
//!
//! The functions give an `Outcome` and do not exit: the caller ends the
//! process with `Outcome.status`. The parts with no I/O (the text of the
//! question and the lines of the store) are in `scriptallow.zig`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const sa = @import("scriptallow.zig");
const Capability = @import("../caps.zig").Capability;
const sys = @import("../sys.zig");
const localsock = @import("../localsock.zig");

/// What a question needs from the program.
pub const Asker = struct {
    io: Io,
    a: Allocator,
    /// The standard input: the answer.
    in: *Io.Reader,
    /// The standard error: the messages of a run that stops.
    out: *Io.Writer,
    /// HOME, or USERPROFILE on Windows: the folder of the store.
    home: ?[]const u8,
    /// The name of the command in a message, such as "ztcl run".
    cmd: []const u8 = "ztcl run",
};

/// The end of a question: the run goes on, the user said no, or the run
/// stops with no question (no terminal, or no real path of the folder).
pub const Outcome = enum {
    run,
    refused,
    stopped,

    /// The exit status of a run that does not go on.
    pub fn status(o: Outcome) u8 {
        return switch (o) {
            .run => 0,
            .refused => 1,
            .stopped => 2,
        };
    }
};

/// A request: the file that it comes from, its key in the store, the
/// capabilities, the root folder, the files of the run, and the
/// confinement for the store. A request of a project has the hash of its
/// code, the stored capabilities that stay, whether the code changed
/// since the stored answer, and the key of its network policy when the
/// question shows one (`files.net`).
pub const Request = struct {
    shown: []const u8,
    key: [64]u8,
    need: u64,
    want_root: ?[]const u8 = null,
    files: sa.Files,
    confine: []const u8,
    project: ?struct { code: []const u8, keep: u64, changed: bool, net_key: ?[64]u8 = null } = null,
};

/// The path of the store of the answers "always".
pub fn storePath(a: Allocator, home: ?[]const u8) ?[]const u8 {
    const h = home orelse return null;
    return std.fs.path.join(a, &.{ h, ".ztcl_allow" }) catch null;
}

/// The store of the answers "always": its path, and its text, or no text
/// when it is no regular file of the user or others can write it.
pub fn readStore(q: Asker) struct { path: ?[]const u8, text: []const u8 } {
    const path = storePath(q.a, q.home);
    const text: []const u8 = if (path) |p| blk: {
        localsock.checkFile(p) catch break :blk "";
        break :blk Io.Dir.cwd().readFileAlloc(q.io, p, q.a, .limited(1 << 20)) catch "";
    } else "";
    return .{ .path = path, .text = text };
}

/// Writes `text` as the store of the answers at `path`, through a new
/// file and a rename: mode 0600, or on Windows a protected DACL of the
/// user only, so the check of the next run counts the store. False when
/// it cannot be written.
pub fn saveStore(q: Asker, path: []const u8, text: []const u8) bool {
    const tmp = std.fmt.allocPrint(q.a, "{s}.new", .{path}) catch return false;
    localsock.writeSecret(tmp, text) catch return false;
    Io.Dir.cwd().rename(tmp, Io.Dir.cwd(), path, q.io) catch return false;
    return true;
}

fn stop(q: Asker, text: []const u8) Outcome {
    q.out.writeAll(text) catch {};
    q.out.flush() catch {};
    return .stopped;
}

/// The end of a run with no terminal for the question: the flags that
/// give the request on the command line.
fn noTerminal(q: Asker, req: Request) !Outcome {
    const names = try sa.names(q.a, req.need, ",");
    var w: Io.Writer.Allocating = .init(q.a);
    try sa.clean(&w.writer, req.shown);
    try w.writer.writeAll(" requests");
    var parts: usize = 0;
    if (req.need != 0) {
        try w.writer.print(" the capabilities {s}", .{names});
        parts += 1;
    }
    if (req.want_root) |r| {
        if (parts > 0) try w.writer.writeAll(" and");
        try w.writer.writeAll(" the root folder ");
        try sa.clean(&w.writer, r);
        parts += 1;
    }
    if (req.files.net) |n| {
        if (parts > 0) try w.writer.writeAll(" and");
        try w.writer.writeAll(" the network policy ");
        try sa.clean(&w.writer, n);
    }
    try w.writer.writeAll(". With no terminal for a question, give them on the command line:");
    if (req.need != 0) try w.writer.print(" --allow {s}", .{names});
    if (req.want_root) |r| {
        try w.writer.writeAll(" --root ");
        try sa.clean(&w.writer, r);
    }
    if (req.files.net) |n| {
        try w.writer.writeAll(" --net ");
        try sa.clean(&w.writer, n);
    }
    try w.writer.writeAll("\n");
    return stop(q, w.written());
}

/// Gives `.run` when a stored answer "always" or the answer of the user
/// gives the request `req`.
pub fn ask(q: Asker, req: Request) !Outcome {
    const a = q.a;
    const path = req.shown;
    const need = req.need;
    const net = req.files.net;
    const read = readStore(q);
    // The stored answer of a project counts in askProject.
    if (req.project == null and sa.stored(read.text, &req.key, need, req.confine)) return .run;

    const tty = (Io.File.stdin().isTty(q.io) catch false) and (Io.File.stderr().isTty(q.io) catch false);
    if (!tty) return noTerminal(q, req);
    q.out.flush() catch {};
    // The keys typed or pasted before the question are dropped: the
    // bytes that the reader holds, and the input queue of the terminal.
    q.in.toss(q.in.bufferedLen());
    flushInput();
    var qa: Io.Writer.Allocating = .init(a);
    if (req.project) |pr| if (pr.changed) try qa.writer.writeAll("The code of the project changed since the answer \"always\" for it.\n");
    try sa.question(&qa.writer, path, need, req.files);
    _ = sys.write(2, qa.written());
    flushInput();
    const line = q.in.takeDelimiterExclusive('\n') catch "";
    _ = q.in.take(1) catch {};
    switch (sa.answer(line)) {
        .no => {
            _ = sys.write(2, if (need == 0) "not run: the network policy was not given\n" else "not run: the capabilities were not given\n");
            return .refused;
        },
        .yes => {},
        .always => if (!sa.storable(req.confine) or !sa.storable(&req.key) or (net != null and !sa.storable(net.?))) {
            _ = sys.write(2, "the answer is not stored: the folder name has a control character\n");
        } else if (read.path) |p| {
            // Only what the question showed, with the confinement of this
            // run. A project keeps one line of capabilities: its stored
            // capabilities that stay, the new ones, and the hash of its
            // code; and one line of its network policy.
            var all = read.text;
            if (req.project) |pr| {
                if (need != 0) all = try sa.projectStore(a, all, &req.key, sa.withIncluded(pr.keep | need), req.confine, pr.code);
                if (net) |n| if (pr.net_key) |nk| {
                    all = try sa.netStore(a, all, &nk, n, pr.code);
                };
            } else {
                all = try std.mem.concat(a, u8, &.{ all, try sa.storeLine(a, &req.key, need, req.confine) });
            }
            if (!saveStore(q, p, all)) _ = sys.write(2, "the answer is not stored: the file of the answers cannot be written\n");
        },
    }
    return .run;
}

/// A project to ask for: the capabilities of its key `allow`, its key
/// `net`, and the hash of its code (`runcmd.Prepared`).
pub const Project = struct {
    allow: []const u8,
    net: ?[]const u8,
    code: [64]u8,
    /// The folder of the project file, absolute or from this folder;
    /// null for this folder. The question names its project file, and
    /// the answer is stored for it (ztcl#2393).
    folder: ?[]const u8 = null,
    /// The request is for the tests of the project: `allow` has the
    /// capabilities of its key `test-allow` (`ztcl test`, ztcl#1371). The
    /// question names that key, and the store has a line for it alone.
    tests: bool = false,
};

/// The answer in advance of the command line: `--allow LIST` and
/// `--net POLICY`.
pub const Given = struct {
    allow: u64 = 0,
    net: ?[]const u8 = null,
};

/// The question of `ztcl run` and `ztk run`: the capabilities of the
/// project file of its folder (`p.folder`, or this folder) that `--allow` and the stored answer have
/// not given, with the same store and the same question as the
/// capability lines of a script, and its network policy when it is not
/// `loopback` and `--net` and the store have not given it. "Always" is
/// stored for the real path of the folder, the capabilities, and the
/// hash of the code of the project (ztcl#1195). A new capability of
/// `allow` gets a question for it alone, a capability that leaves `allow`
/// leaves the stored answer, and changed code gets the question for each
/// capability and for the policy again. The capabilities of a run turn
/// on the files of the user, as in tclsh.
pub fn askProject(q: Asker, p: Project, given: Given) !Outcome {
    const a = q.a;
    const allow = Capability.parse(p.allow) orelse 0;
    // `exec` includes `env`: a given or stored `exec` covers `env`.
    const need = allow & ~sa.withIncluded(given.allow);
    // A policy other than `loopback` needs consent. `--net` with the same
    // policy is the answer in advance.
    const policy: ?[]const u8 = if (p.net) |n| blk: {
        const t = std.mem.trim(u8, n, " \t");
        if (t.len == 0 or std.mem.eql(u8, t, "loopback")) break :blk null;
        if (given.net) |g| if (std.mem.eql(u8, std.mem.trim(u8, g, " \t"), t)) break :blk null;
        break :blk t;
    } else null;
    // A build with no terminal channels has no question: the project
    // runs only with what the command line gives.
    if (comptime !sys.supported) {
        if (need == 0 and policy == null) return .run;
        const shown = if (p.folder) |f| try std.fs.path.join(a, &.{ f, "ztcl.project" }) else try std.fmt.allocPrint(a, "{s}: ztcl.project", .{q.cmd});
        return noTerminal(q, .{ .shown = shown, .key = undefined, .need = need, .files = .{ .net = policy }, .confine = "host" });
    }
    // The key needs the real path: with another path, an answer of one
    // folder counts for each folder with the same project file.
    const folder = Io.Dir.cwd().realPathFileAlloc(q.io, p.folder orelse ".", a) catch {
        if (need == 0 and policy == null) return .run;
        return stop(q, try std.fmt.allocPrint(a, "{s}: the real path of this folder cannot be read\n", .{q.cmd}));
    };
    const key = if (p.tests) sa.testsKey(folder) else sa.projectKey(folder);
    const net_key = sa.netKey(folder);
    const confine = sa.confinement(null);
    const store = readStore(q);
    const prev = sa.projectStored(store.text, &key, confine);
    const changed = if (prev) |pv| !std.mem.eql(u8, pv.code, &p.code) else false;
    const keep: u64 = if (prev) |pv| (if (changed) 0 else sa.withIncluded(pv.have) & allow) else 0;
    // A capability that left `allow` leaves the stored answer, so it
    // gets the question again when it comes back.
    if (prev) |pv| if (!changed and pv.have != keep) if (store.path) |sp| {
        if (!saveStore(q, sp, try sa.projectStore(a, store.text, &key, keep, confine, pv.code)))
            _ = sys.write(2, "the answer is not stored: the file of the answers cannot be written\n");
    };
    var show = need & ~keep;
    // The line of `exec` names the environment, so `env` gets no line of
    // its own next to it.
    if (show & @backingInt(Capability.exec) != 0) show &= ~@backingInt(Capability.env);
    const net = if (policy) |n| (if (sa.netStored(store.text, &net_key, n, &p.code)) null else n) else null;
    if (show == 0 and net == null) return .run;
    const file = try std.fs.path.join(a, &.{ folder, "ztcl.project" });
    const shown = if (p.tests) try std.fmt.allocPrint(a, "{s} (test-allow)", .{file}) else file;
    return try ask(q, .{
        .shown = shown,
        .key = key,
        .need = show,
        .files = .{ .host_files = true, .net = net },
        .confine = confine,
        .project = .{ .code = &p.code, .keep = keep, .changed = changed, .net_key = net_key },
    });
}

extern "kernel32" fn FlushConsoleInputBuffer(h: std.os.windows.HANDLE) callconv(.winapi) i32;
extern "kernel32" fn GetStdHandle(which: u32) callconv(.winapi) ?std.os.windows.HANDLE;
extern "c" fn ioctl(fd: c_int, request: c_ulong, ...) c_int;

/// Drops the input that the terminal holds and that no read took yet.
pub fn flushInput() void {
    switch (builtin.os.tag) {
        .windows => if (GetStdHandle(@bitCast(@as(i32, -10)))) |hd| {
            _ = FlushConsoleInputBuffer(hd);
        },
        .linux => _ = std.os.linux.ioctl(0, std.os.linux.T.CFLSH, 0),
        .macos => {
            var which: c_int = 1;
            // TIOCFLUSH of macOS: _IOW('t', 16, int), with FREAD.
            _ = ioctl(0, 0x80047410, &which);
        },
        else => {},
    }
}

test "askProject names the project file of its folder (ztcl#2393)" {
    const a = std.testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(a);
    defer arena.deinit();
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "proj");
    const base = try tmp.dir.realPathFileAlloc(io, ".", arena.allocator());
    const folder = try std.fs.path.join(arena.allocator(), &.{ base, "proj" });
    var in: Io.Reader = .fixed("");
    var out: Io.Writer.Allocating = .init(arena.allocator());
    const q: Asker = .{ .io = io, .a = arena.allocator(), .in = &in, .out = &out.writer, .home = base };
    const got = try askProject(q, .{ .allow = "file", .net = null, .code = @splat('0'), .folder = folder }, .{});
    try std.testing.expect(got != .run);
    const want = try std.fs.path.join(arena.allocator(), &.{ folder, "ztcl.project" });
    try std.testing.expect(std.mem.indexOf(u8, out.written(), want) != null);
}
