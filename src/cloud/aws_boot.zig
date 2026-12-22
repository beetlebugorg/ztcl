//! The user data of a host of `ztcl::vm -provider aws`.
//!
//! The text is the template `aws_boot.txt`: a MIME multipart with a boot
//! hook, which powers off the host at its expiry time, and a shell script,
//! which gets the input, runs the one task, sends the result, and powers
//! off. One pass over the template copies each byte and replaces each
//! `@NAME@` mark with its value, so a value is never scanned again. The
//! task and the input sit in here-documents whose end words hold the
//! random hex of the caller; a line equal to an end word is a collision,
//! and the caller tries again with a new hex. A URL may hold only the
//! bytes of RFC 3986, and no quote, so it is safe in single quotes.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;

const template = @embedFile("aws_boot.txt");

/// The largest user data that EC2 takes, before base64.
pub const max_size = 16384;

pub const Options = struct {
    /// 16 lowercase hex digits from the random source of the caller.
    hex: [16]u8,
    /// Unix seconds: the end of the life of the host.
    expires: i64,
    /// The shell text of the task.
    task: []const u8,
    /// A presigned GET of the input archive, or "".
    in_url: []const u8 = "",
    /// The bytes of a small input archive, or "".
    in_inline: []const u8 = "",
    /// A presigned PUT of the result archive, or "".
    out_url: []const u8 = "",
    /// Run the task as root.
    root: bool = false,
};

pub const Error = error{ OutOfMemory, TooLarge, Collision, BadUrl, Both };

fn urlByteOk(c: u8) bool {
    if (std.ascii.isAlphanumeric(c)) return true;
    return std.mem.indexOfScalar(u8, "-._~:/?#[]@!$&()*+,;=%", c) != null;
}

fn checkUrl(url: []const u8) Error!void {
    if (url.len == 0) return;
    if (!std.mem.startsWith(u8, url, "https://")) return error.BadUrl;
    for (url) |c| if (!urlByteOk(c)) return error.BadUrl;
}

/// True when a line of `text` equals `prefix` followed by `hex`.
fn hasLine(text: []const u8, prefix: []const u8, hex: []const u8) bool {
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |line| {
        if (line.len == prefix.len + hex.len and std.mem.startsWith(u8, line, prefix) and
            std.mem.endsWith(u8, line, hex)) return true;
    }
    return false;
}

/// The base64 of `data` in lines of 76 characters, with no newline after
/// the last line.
fn base64Lines(a: Allocator, data: []const u8) error{OutOfMemory}![]u8 {
    const enc = std.base64.standard.Encoder;
    const flat = try a.alloc(u8, enc.calcSize(data.len));
    defer a.free(flat);
    _ = enc.encode(flat, data);
    const breaks = if (flat.len == 0) 0 else (flat.len - 1) / 76;
    const out = try a.alloc(u8, flat.len + breaks);
    var o: usize = 0;
    var i: usize = 0;
    while (i < flat.len) : (i += 76) {
        if (i != 0) {
            out[o] = '\n';
            o += 1;
        }
        const end = @min(i + 76, flat.len);
        @memcpy(out[o..][0 .. end - i], flat[i..end]);
        o += end - i;
    }
    return out;
}

/// The user data, not base64 encoded. At most 16,384 bytes.
pub fn userData(a: Allocator, o: Options) Error![]u8 {
    if (o.in_url.len != 0 and o.in_inline.len != 0) return error.Both;
    try checkUrl(o.in_url);
    try checkUrl(o.out_url);
    const task = if (std.mem.endsWith(u8, o.task, "\n")) o.task[0 .. o.task.len - 1] else o.task;
    if (hasLine(task, "ZTCL_TASK_", &o.hex)) return error.Collision;
    const inline_text = try base64Lines(a, o.in_inline);
    defer a.free(inline_text);
    if (hasLine(inline_text, "ZTCL_IN_", &o.hex)) return error.Collision;
    var exp_buf: [24]u8 = undefined;
    const exp = std.fmt.bufPrint(&exp_buf, "{d}", .{o.expires}) catch unreachable;

    const marks = [_]struct { name: []const u8, value: []const u8 }{
        .{ .name = "@HEX@", .value = &o.hex },
        .{ .name = "@EXP@", .value = exp },
        .{ .name = "@IN_URL@", .value = o.in_url },
        .{ .name = "@OUT_URL@", .value = o.out_url },
        .{ .name = "@TASK@", .value = task },
        .{ .name = "@INLINE@", .value = inline_text },
        .{ .name = "@RUN@ ", .value = if (o.root) "" else "runuser -u ztcl -- " },
    };
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    var i: usize = 0;
    outer: while (i < template.len) {
        if (template[i] == '@') {
            for (marks) |m| {
                if (std.mem.startsWith(u8, template[i..], m.name)) {
                    try out.appendSlice(a, m.value);
                    i += m.name.len;
                    if (out.items.len > max_size) return error.TooLarge;
                    continue :outer;
                }
            }
        }
        try out.append(a, template[i]);
        i += 1;
    }
    if (out.items.len > max_size) return error.TooLarge;
    return out.toOwnedSlice(a);
}

/// The base64 form for RunInstances.
pub fn encode(a: Allocator, user_data: []const u8) error{OutOfMemory}![]u8 {
    const enc = std.base64.standard.Encoder;
    const out = try a.alloc(u8, enc.calcSize(user_data.len));
    _ = enc.encode(out, user_data);
    return out;
}

const t = std.testing;
const test_hex = "0123456789abcdef".*;
const test_task = "uname -m\necho hi > \"$OUT/x\"";
const test_out = "https://b1.s3.us-east-1.amazonaws.com/runs/o.tar?X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Signature=ab";

test "aws_boot: user data of a task" {
    const got = try userData(t.allocator, .{ .hex = test_hex, .expires = 1796300100, .task = test_task, .out_url = test_out });
    defer t.allocator.free(got);
    try t.expectEqualStrings(@embedFile("testdata/boot-user.txt"), got);
    try t.expectEqual(@as(usize, 2278), got.len);
}

test "aws_boot: root task" {
    const got = try userData(t.allocator, .{ .hex = test_hex, .expires = 1796300100, .task = test_task, .out_url = test_out, .root = true });
    defer t.allocator.free(got);
    try t.expect(std.mem.indexOf(u8, got, "\n{ sh -c 'cd /work && OUT=/out exec sh /var/lib/ztcl/task.sh' </dev/null 2>&1; echo $? > \"$Z/meta/exit\"; } | tee ") != null);
    try t.expect(std.mem.indexOf(u8, got, "runuser") == null);
}

test "aws_boot: inline input" {
    var data: [100]u8 = undefined;
    for (&data, 0..) |*b, n| b.* = @intCast(n);
    const got = try userData(t.allocator, .{ .hex = test_hex, .expires = 1, .task = "true", .in_inline = &data });
    defer t.allocator.free(got);
    const start = (std.mem.indexOf(u8, got, "ZTCL_IN_0123456789abcdef' || fail input\n") orelse return error.TestUnexpectedResult) + 40;
    const end = std.mem.indexOfPos(u8, got, start, "\nZTCL_IN_0123456789abcdef\n") orelse return error.TestUnexpectedResult;
    var it = std.mem.splitScalar(u8, got[start..end], '\n');
    try t.expectEqual(@as(usize, 76), it.next().?.len);
    try t.expectEqual(@as(usize, 60), it.next().?.len);
    try t.expect(it.next() == null);
}

test "aws_boot: errors" {
    const a = t.allocator;
    try t.expectError(error.Collision, userData(a, .{ .hex = test_hex, .expires = 1, .task = "a\nZTCL_TASK_0123456789abcdef\nb" }));
    try t.expectError(error.BadUrl, userData(a, .{ .hex = test_hex, .expires = 1, .task = "a", .out_url = "https://x/'y" }));
    try t.expectError(error.BadUrl, userData(a, .{ .hex = test_hex, .expires = 1, .task = "a", .in_url = "http://x/y" }));
    try t.expectError(error.Both, userData(a, .{ .hex = test_hex, .expires = 1, .task = "a", .in_url = "https://x/y", .in_inline = "z" }));
    const big = try a.alloc(u8, 16000);
    defer a.free(big);
    @memset(big, 'x');
    try t.expectError(error.TooLarge, userData(a, .{ .hex = test_hex, .expires = 1, .task = big }));
}

test "aws_boot: sh -n of both parts" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows or builtin.os.tag == .freestanding) return error.SkipZigTest;
    std.Io.Dir.cwd().access(t.io, "/bin/sh", .{}) catch return error.SkipZigTest;
    const a = t.allocator;
    const got = try userData(a, .{ .hex = test_hex, .expires = 1796300100, .task = test_task, .out_url = test_out });
    defer a.free(got);
    const sep = "\n--ztcl-0123456789abcdef";
    const p1 = std.mem.indexOf(u8, got, "#cloud-boothook\n").? + "#cloud-boothook\n".len;
    const e1 = std.mem.indexOfPos(u8, got, p1, sep).?;
    const p2 = std.mem.indexOfPos(u8, got, e1, "\n#!/bin/sh\n").? + 1;
    const e2 = std.mem.indexOfPos(u8, got, p2, sep).?;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    for ([_][]const u8{ got[p1..e1], got[p2..e2] }) |part| {
        try tmp.dir.writeFile(t.io, .{ .sub_path = "p.sh", .data = part });
        const path = try tmp.dir.realPathFileAlloc(t.io, "p.sh", a);
        defer a.free(path);
        const r = try std.process.run(a, t.io, .{ .argv = &.{ "/bin/sh", "-n", path } });
        defer a.free(r.stdout);
        defer a.free(r.stderr);
        try t.expectEqual(std.process.Child.Term{ .exited = 0 }, r.term);
    }
}

test "aws_boot: encode" {
    const got = try encode(t.allocator, "abc");
    defer t.allocator.free(got);
    try t.expectEqualStrings("YWJj", got);
}
