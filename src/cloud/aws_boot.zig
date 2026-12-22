//! The user data of an AWS host that runs one task and then ends.
//!
//! The user data is a MIME text with two parts. The first part runs at each
//! boot and sets a timer that powers the host off at its end of life. The
//! second part gets the input, runs the task, sends the result, and powers
//! the host off. `userData` copies the template `aws_boot.txt` in one pass
//! and puts a value at each mark, so a mark in the text of a task stays as
//! it is. The task goes in a here document whose end line has the random
//! digits of the caller.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Options = struct {
    /// 16 lowercase hex digits from the random source of the caller.
    hex: [16]u8,
    /// Unix seconds: the time of the launch.
    now: i64,
    /// Unix seconds: the end of the life of the host, at most `max_life`
    /// after `now`.
    expires: i64,
    /// The shell text of the task.
    task: []const u8,
    /// A presigned GET of the input archive, or "".
    in_url: []const u8 = "",
    /// The bytes of a small input archive, or "".
    in_inline: []const u8 = "",
    /// A presigned PUT of the result archive, or "".
    out_url: []const u8 = "",
    /// Runs the task as root.
    root: bool = false,
};

pub const Error = error{ OutOfMemory, TooLarge, Collision, BadUrl, Both, BadLife, BadTask };

/// The longest life of a host, in seconds: 24 hours.
pub const max_life = 24 * 60 * 60;

/// The limit of EC2 for the user data before base64.
const max_bytes = 16_384;
const template = @embedFile("aws_boot.txt");

/// The user data, not base64 encoded. The caller owns it. After
/// `error.Collision`, the caller makes a new `hex` and tries again.
pub fn userData(a: Allocator, o: Options) Error![]u8 {
    if (o.in_url.len > 0 and o.in_inline.len > 0) return error.Both;
    // A time in milliseconds is far past the longest life.
    const life = std.math.sub(i64, o.expires, o.now) catch return error.BadLife;
    if (o.now < 0 or life < 1 or life > max_life) return error.BadLife;
    // A shell drops a NUL, so the text that runs is not the text here.
    if (std.mem.indexOfScalar(u8, o.task, 0) != null) return error.BadTask;
    if (!validUrl(o.in_url) or !validUrl(o.out_url)) return error.BadUrl;
    // The template is ASCII, so a value over the limit is too large.
    if (o.task.len > max_bytes or o.in_inline.len > max_bytes) return error.TooLarge;
    // No line of the input can be equal to the end of its here document,
    // because base64 has no `_`.
    if (taskCollides(o)) return error.Collision;

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    var rest: []const u8 = template;
    while (std.mem.indexOfScalar(u8, rest, '@')) |at| {
        try out.appendSlice(a, rest[0..at]);
        rest = rest[at..];
        const mark = for (std.enums.values(Mark)) |m| {
            if (std.mem.startsWith(u8, rest, m.text())) break m;
        } else {
            try out.append(a, '@');
            rest = rest[1..];
            continue;
        };
        rest = rest[mark.text().len..];
        switch (mark) {
            .hex => try out.appendSlice(a, &o.hex),
            .exp => try out.print(a, "{d}", .{o.expires}),
            .life => try out.print(a, "{d}", .{life}),
            .in_url => try out.appendSlice(a, o.in_url),
            .out_url => try out.appendSlice(a, o.out_url),
            .in_lines => try appendLines(a, &out, o.in_inline),
            .run => if (!o.root) try out.appendSlice(a, "runuser -u ztcl --"),
            .task => try appendTask(a, &out, o.task),
        }
    }
    try out.appendSlice(a, rest);
    if (out.items.len > max_bytes) return error.TooLarge;
    return out.toOwnedSlice(a);
}

const Mark = enum {
    hex,
    exp,
    life,
    in_url,
    out_url,
    in_lines,
    run,
    task,

    fn text(m: Mark) []const u8 {
        return switch (m) {
            .hex => "@HEX@",
            .exp => "@EXP@",
            .life => "@LIFE@",
            .in_url => "@IN_URL@",
            .out_url => "@OUT_URL@",
            .in_lines => "@INLINE@",
            .run => "@RUN@",
            .task => "@TASK@",
        };
    }
};

/// The base64 form for RunInstances. The caller owns it.
pub fn encode(a: Allocator, user_data: []const u8) error{OutOfMemory}![]u8 {
    const enc = std.base64.standard.Encoder;
    const out = try a.alloc(u8, enc.calcSize(user_data.len));
    _ = enc.encode(out, user_data);
    return out;
}

/// An empty URL, or a `https` URL whose bytes need no quotes in `'...'`.
fn validUrl(url: []const u8) bool {
    if (url.len == 0) return true;
    if (!std.mem.startsWith(u8, url, "https://")) return false;
    for (url) |c| {
        if (!std.ascii.isAlphanumeric(c) and std.mem.indexOfScalar(u8, "-._~:/?#[]@!$&()*+,;=%", c) == null) return false;
    }
    return true;
}

/// True when the task has the end line of its here document, or the line
/// between two parts of the MIME text.
fn taskCollides(o: Options) bool {
    if (std.mem.indexOf(u8, o.task, "--ztcl-" ++ o.hex) != null) return true;
    var lines = std.mem.splitScalar(u8, o.task, '\n');
    while (lines.next()) |line| if (std.mem.eql(u8, line, "ZTCL_TASK_" ++ o.hex)) return true;
    return false;
}

fn appendLines(a: Allocator, out: *std.ArrayList(u8), bytes: []const u8) error{OutOfMemory}!void {
    // 57 bytes give 76 characters.
    var i: usize = 0;
    while (i < bytes.len) : (i += 57) {
        if (i > 0) try out.append(a, '\n');
        try appendBase64(a, out, bytes[i..@min(i + 57, bytes.len)]);
    }
}

fn appendBase64(a: Allocator, out: *std.ArrayList(u8), bytes: []const u8) error{OutOfMemory}!void {
    const enc = std.base64.standard.Encoder;
    _ = enc.encode(try out.addManyAsSlice(a, enc.calcSize(bytes.len)), bytes);
}

/// Appends the task with no line end at its end. The parts of the MIME text
/// are `us-ascii`, and a MIME reader can change other bytes. A task with
/// such a byte is one line that evaluates its base64 form.
fn appendTask(a: Allocator, out: *std.ArrayList(u8), task: []const u8) error{OutOfMemory}!void {
    for (task) |c| if (c >= 0x80) {
        try out.appendSlice(a, "eval \"$(echo ");
        try appendBase64(a, out, task);
        try out.appendSlice(a, " | base64 -d)\"");
        return;
    };
    try out.appendSlice(a, if (std.mem.endsWith(u8, task, "\n")) task[0 .. task.len - 1] else task);
}

const testing = std.testing;

const base: Options = .{
    .hex = "0123456789abcdef".*,
    .now = 1_796_299_200,
    .expires = 1_796_300_100,
    .task = "uname -m\necho hi > \"$OUT/x\"",
    .out_url = "https://b1.s3.us-east-1.amazonaws.com/runs/o.tar?X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Signature=ab",
};

fn expectLine(text: []const u8, line: []const u8) !void {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |l| if (std.mem.eql(u8, l, line)) return;
    std.debug.print("no line: {s}\n", .{line});
    return error.TestExpectedEqual;
}

test "the user data of a task" {
    const a = testing.allocator;
    const got = try userData(a, base);
    defer a.free(got);
    try testing.expectEqualStrings(@embedFile("testdata/boot-user.txt"), got);

    var o = base;
    o.task = base.task ++ "\n";
    const same = try userData(a, o);
    defer a.free(same);
    try testing.expectEqualStrings(got, same);
}

test "a task as root" {
    const a = testing.allocator;
    var o = base;
    o.root = true;
    const got = try userData(a, o);
    defer a.free(got);
    try expectLine(got, "RUN=''");
}

test "an inline input" {
    const a = testing.allocator;
    var o = base;
    o.in_inline = &@as([100]u8, @splat('a'));
    const got = try userData(a, o);
    defer a.free(got);
    const start = "<<'ZTCL_IN_0123456789abcdef' || fail input\n";
    const at = std.mem.indexOf(u8, got, start).? + start.len;
    const end = std.mem.indexOfPos(u8, got, at, "\nZTCL_IN_0123456789abcdef\n").?;
    var lines = std.mem.splitScalar(u8, got[at..end], '\n');
    try testing.expectEqual(76, lines.next().?.len);
    try testing.expectEqual(60, lines.next().?.len);
    try testing.expectEqual(null, lines.next());
}

test "a mark in a task stays as it is" {
    const a = testing.allocator;
    var o = base;
    o.task = "echo @HEX@ @OUT_URL@ @TASK@ '@' $@ a@b";
    const got = try userData(a, o);
    defer a.free(got);
    try expectLine(got, o.task);
}

test "the errors" {
    const a = testing.allocator;
    const cases = [_]struct { Error, []const u8, []const u8, []const u8, []const u8 }{
        .{ error.Collision, "a\nZTCL_TASK_0123456789abcdef\nb", "", "", "" },
        .{ error.Collision, "ZTCL_TASK_0123456789abcdef", "", "", "" },
        .{ error.Collision, "cat <<E\n--ztcl-0123456789abcdef--\nE", "", "", "" },
        .{ error.BadUrl, "a", "https://a/'b", "", "" },
        .{ error.BadUrl, "a", "", "", "https://a/ b" },
        .{ error.BadUrl, "a", "", "", "https://a/\nb" },
        .{ error.BadUrl, "a", "", "", "https://a/\u{e9}" },
        .{ error.BadUrl, "a", "http://a/b", "", "" },
        .{ error.Both, "a", "https://a/b", "x", "" },
        .{ error.TooLarge, &@as([16_000]u8, @splat('a')), "", "", "" },
        .{ error.TooLarge, "a", "", &@as([12_000]u8, @splat('a')), "" },
    };
    for (cases) |c| {
        var o = base;
        o.task = c[1];
        o.in_url = c[2];
        o.in_inline = c[3];
        o.out_url = c[4];
        try testing.expectError(c[0], userData(a, o));
    }
    var o = base;
    o.task = " ZTCL_TASK_0123456789abcdef\nZTCL_TASK_0123456789abcde0";
    a.free(try userData(a, o));
    // The second text is a proof of the review: with the NUL, a shell reads
    // the end of the here document, and the last line runs as root.
    for ([_][]const u8{ "echo a\x00b", "echo one\nZTCL_TASK_0123456789abcdef\x00\necho OUTSIDE uid=$(id -u)" }) |task| {
        o.task = task;
        try testing.expectError(error.BadTask, userData(a, o));
    }
}

test "the life of a host" {
    const a = testing.allocator;
    var o = base;
    for ([_]i64{
        base.now, base.now - 1, base.now + max_life + 1, 0, -1, base.expires * 1000, std.math.maxInt(i64), std.math.minInt(i64),
    }) |expires| {
        o.expires = expires;
        try testing.expectError(error.BadLife, userData(a, o));
    }
    o.expires = base.expires;
    o.now = base.now * 1000;
    try testing.expectError(error.BadLife, userData(a, o));
    o = base;
    for ([_]i64{ 1, max_life }) |life| {
        o.expires = base.now + life;
        a.free(try userData(a, o));
    }
}

/// Runs a shell on the file `name` of `dir`, or skips the test.
fn shell(dir: std.testing.TmpDir, argv: []const []const u8) ![]u8 {
    var buf: [4096]u8 = undefined;
    const n = try dir.dir.realPath(testing.io, &buf);
    const r = std.process.run(testing.allocator, testing.io, .{ .argv = argv, .cwd = .{ .path = buf[0..n] } }) catch |err| switch (err) {
        error.FileNotFound => return error.SkipZigTest,
        else => return err,
    };
    defer testing.allocator.free(r.stderr);
    errdefer testing.allocator.free(r.stdout);
    try testing.expectEqualStrings("", r.stderr);
    try testing.expect(r.term.success());
    return r.stdout;
}

test "sh reads the two scripts, and runs a task with other bytes" {
    const a = testing.allocator;
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const quotes = "printf '%s|' \"caf\u{e9} \u{2603}\" 'a\"b' \"c'd\" 50% '&' '$x'\ncat <<E\n\\$y `echo z`\nE\n";
    const tasks = [_][]const u8{ base.task, quotes, "echo 'a b' \"c&d\" % \\' \\\"" };
    for (tasks) |task| {
        var o = base;
        o.task = task;
        o.in_inline = "abc";
        const got = try userData(a, o);
        defer a.free(got);
        for (got) |c| try testing.expect(c < 0x80);
        const hook_mark = "#cloud-boothook\n";
        const hook = std.mem.indexOf(u8, got, hook_mark).? + hook_mark.len;
        const hook_end = std.mem.indexOfPos(u8, got, hook, "\n--ztcl-").?;
        const script = std.mem.indexOfPos(u8, got, hook_end, "#!/bin/sh\n").?;
        const script_end = std.mem.indexOfPos(u8, got, script, "\n--ztcl-").?;
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "hook.sh", .data = got[hook .. hook_end + 1] });
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "main.sh", .data = got[script .. script_end + 1] });
        a.free(try shell(tmp, &.{ "/bin/sh", "-n", "hook.sh" }));
        a.free(try shell(tmp, &.{ "/bin/sh", "-n", "main.sh" }));
    }
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(a);
    try appendTask(a, &out, quotes);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "task.sh", .data = out.items });
    const text = try shell(tmp, &.{ "/bin/sh", "task.sh" });
    defer a.free(text);
    try testing.expectEqualStrings("caf\u{e9} \u{2603}|a\"b|c'd|50%|&|$x|$y z\n", text);
}

/// The programs that a host has and a test host does not have. `systemd-run`
/// makes a session in place of a scope, and `systemctl kill` ends it. The
/// metadata service gives a Spot notice at once.
const stubs = [_][2][]const u8{
    .{ "systemctl", "case $* in 'poweroff --force --force') echo OFF >>console;; kill*) pkill -KILL -s \"$(cat scope)\";; esac" },
    .{ "systemd-run", "while [ \"${1#--}\" != \"$1\" ]; do shift; done\nexec setsid -w sh -c 'echo $$ >scope; exec \"$@\"' sh \"$@\"" },
    .{ "runuser", "shift 3; [ \"$3\" = 'kill -KILL -1' ] || exec \"$@\"" },
    .{ "tar", "[ -e full ] && [ ! -e run/ztcl ] && exit 2; exec /usr/bin/env PATH=/usr/bin:/bin tar \"$@\"" },
    .{ "curl", "case \"$*\" in *api/token) echo t;; *instance-action) echo '{}';; *) while [ \"$1\" != -T ]; do shift; done; cp \"$2\" up.tar; echo UPLOAD >>console;; esac" },
    .{ "useradd", ":" },
    .{ "chown", ":" },
};

/// Runs the script of a host in a folder in place of `/`. Checks the files of
/// the result, and gives the console.
fn simulate(a: Allocator, task: []const u8, life: i64, files: []const u8) ![]u8 {
    const now = std.Io.Clock.real.now(testing.io).toSeconds();
    const text = try userData(a, .{ .hex = base.hex, .now = now, .expires = now + life, .task = task, .out_url = base.out_url });
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [4096]u8 = undefined;
    const root = buf[0..try tmp.dir.realPath(testing.io, &buf)];
    var script = text[std.mem.lastIndexOf(u8, text, "#!/bin/sh\n").?..std.mem.lastIndexOf(u8, text, "\n--ztcl-").?];
    for ([_][2][]const u8{
        .{ ">/dev/console", ">>@/console" }, .{ "/usr/bin/systemctl", "@/systemctl" }, .{ "/usr/sbin/poweroff", "false" }, .{ "/run/ztcl", "@/run/ztcl" }, .{ "/var/lib/ztcl", "@/z" },
        .{ " /work", " @/work" },            .{ "OUT=/out", "OUT=@/out" },             .{ " /out", " @/out" },             .{ "-C / out", "-C @ out" },    .{ "@", root },
    }) |r| script = try std.mem.replaceOwned(u8, a, script, r[0], r[1]);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "main.sh", .data = script });
    for (stubs) |s| {
        const body = try std.mem.concat(a, u8, &.{ "#!/bin/sh\ncd ", root, "\n", s[1], "\n" });
        try tmp.dir.writeFile(testing.io, .{ .sub_path = s[0], .data = body, .flags = .{ .permissions = .executable_file } });
    }
    const r = try std.process.run(a, testing.io, .{
        .argv = &.{ "/bin/sh", "-c", "PATH=$PWD:$PATH; export PATH; exec sh main.sh >log 2>&1 </dev/null" },
        .cwd = .{ .path = root },
    });
    try testing.expect(r.term.success());
    const list = try std.process.run(a, testing.io, .{ .argv = &.{ "/bin/sh", "-c", "tar -tf up.tar | LC_ALL=C sort" }, .cwd = .{ .path = root } });
    try testing.expectEqualStrings(files, list.stdout);
    return tmp.dir.readFileAlloc(testing.io, "console", a, .limited(1 << 20));
}

test "the script of a host sends the result of each task" {
    if (@import("builtin").os.tag != .linux) return error.SkipZigTest;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const Case = struct { []const u8, i64, []const u8, []const u8, bool };
    for ([_]Case{
        .{ "echo hi", 900, "0", "hi", false },
        .{ "exit 7", 900, "7", "", false },
        // A child that stays does not hold the host.
        .{ "echo start; (trap '' TERM HUP; sleep 60) & echo end", 900, "0", "end", false },
        // A line with no end does not hide the event after it.
        .{ "printf partial", 900, "0", "partial", false },
        // The task that does not end has a result too.
        .{ "echo start; sleep 60", 2, "124", "start", false },
        // A child in a session of its own keeps the output open.
        .{ "echo start; setsid sleep 20 & echo end", 900, "0", "end", false },
        // With no space for the output, the code and the log arrive.
        .{ "echo r > $OUT/r; touch ../full; echo full; exit 3", 900, "3", "full", true },
    }) |c| {
        const start = std.Io.Clock.awake.now(testing.io);
        const got = try simulate(a, c[0], c[1], if (c[4]) "meta/\nmeta/exit\nmeta/log\nmeta/partial\n" else "meta/\nmeta/exit\nmeta/log\nout/\n");
        try testing.expect(start.durationTo(std.Io.Clock.awake.now(testing.io)).toSeconds() < 30);
        errdefer std.debug.print("task: {s}\nconsole: {s}\n", .{ c[0], got });
        for ([_][]const u8{ "ztcl-event state input", "ztcl-event spot-notice {}", "ztcl-event state task" }) |line| try expectLine(got, line);
        if (c[3].len > 0) try expectLine(got, try std.mem.concat(a, u8, &.{ "ztcl| ", c[3] }));
        const tail = try std.mem.concat(a, u8, &.{ "\nztcl-event exit ", c[2], if (c[4]) "\n\nztcl-event state partial" else "", "\nUPLOAD\n\nztcl-event state done\nOFF\n" });
        try testing.expect(std.mem.endsWith(u8, got, tail));
    }
}

fn allSteps(a: Allocator) !void {
    var o = base;
    o.in_inline = "abc";
    a.free(try userData(a, o));
}

test "the base64 form, and every allocation failure" {
    const got = try encode(testing.allocator, "abc");
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("YWJj", got);
    try testing.checkAllAllocationFailures(testing.allocator, allSteps, .{});
}
