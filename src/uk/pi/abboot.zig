//! The A/B boot of TclOS: the image of the card (`ztk.img`) is the
//! fallback, and `NEXT.IMG` on the same partition is the kernel to try.
//!
//! `BOOT.TXT` holds one line of state, padded with spaces to its size:
//!
//! - `none`: the fallback runs. Nothing changes.
//! - `try N`: a new kernel of N bytes is in `NEXT.IMG`. The fallback
//!   writes `trying N`, reads the kernel, and starts it with the chain
//!   loader.
//! - `trying N`: the last try did not reach the start of its code, so
//!   the fallback writes `bad N` and runs itself.
//! - `good N`: the kernel of `NEXT.IMG` started once, so the fallback
//!   starts it again at each boot.
//! - `bad N`: the fallback runs, until the next push.
//!
//! A chained kernel knows that it was chained by a mark in RAM at
//! `mark_addr`, below the park page: a word and the time of the system
//! timer. The fallback writes the mark just before the chain. The chained
//! kernel clears it at once, and takes it only when it is less than
//! `mark_us` old: a mark that a crash left in RAM is older than the 15 s of
//! the watchdog, or from before the reset of the timer. So the fallback is
//! in charge after each reset.
//!
//! The card and the Wi-Fi chip share the one SDIO host (`sdcard.zig`):
//! each step runs before the Wi-Fi starts, or after the other cores park
//! (`keep`).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const sdcard = @import("sdcard.zig");
const bootfile = @import("bootfile.zig");
const chain = @import("chain.zig");
const watchdog = @import("watchdog.zig");
const net = @import("net.zig");
const timer = @import("../a64/timer.zig");

pub const state_file = "BOOT.TXT";
pub const next_file = "NEXT.IMG";
/// The word of the mark: "TCLOSABN" in ASCII.
const mark_magic: u64 = 0x4e42_4153_4f4c_4354;
const mark_addr: usize = 0x6_fff0;
const mark_us: i64 = 5_000_000;

pub const State = enum { none, try_, trying, good, bad };

pub const Line = struct { state: State, size: u32 };

/// Reads a line of `BOOT.TXT`. A line it does not know is `none`.
pub fn parse(text: []const u8) Line {
    var it = std.mem.tokenizeAny(u8, text, " \t\r\n\x00");
    const word = it.next() orelse return .{ .state = .none, .size = 0 };
    const n = std.fmt.parseInt(u32, it.next() orelse "0", 10) catch 0;
    const st: State = if (std.mem.eql(u8, word, "try")) .try_ else if (std.mem.eql(u8, word, "trying")) .trying else if (std.mem.eql(u8, word, "good")) .good else if (std.mem.eql(u8, word, "bad")) .bad else .none;
    if (st != .none and n == 0) return .{ .state = .none, .size = 0 };
    return .{ .state = st, .size = n };
}

/// Writes a line into the 64 bytes of `out`, padded with spaces and a
/// newline at the end.
pub fn format(l: Line, out: *[64]u8) void {
    @memset(out, ' ');
    out[63] = '\n';
    const word = switch (l.state) {
        .none => "none",
        .try_ => "try",
        .trying => "trying",
        .good => "good",
        .bad => "bad",
    };
    _ = std.fmt.bufPrint(out[0..62], "{s} {d}", .{ word, l.size }) catch {};
}

const Mark = extern struct { magic: u64, at: i64 };

/// The mark of a push over the Wi-Fi: the kernel before the chain
/// writes it, with the size and the CRC-32 of the image in `kernel_buf`.
/// The pushed kernel then runs on trial, and keeps that image on the
/// card when it works (`keep`).
const PushMark = extern struct { magic: u64, at: i64, size: u32, crc: u32 };
const push_magic: u64 = 0x4846_5753_4f4c_4354; // "TCLOSWFH"
const push_addr: usize = 0x6_ffd0;

fn pushMark() *volatile PushMark {
    return @ptrFromInt(push_addr);
}

/// Called just before the chain of a kernel from the Wi-Fi.
pub fn markPush(img: []const u8) void {
    pushMark().* = .{ .magic = push_magic, .at = timer.monoNow(null), .size = @intCast(img.len), .crc = std.hash.Crc32.hash(img) };
    asm volatile ("dc civac, %[a]\n dsb sy"
        :
        : [a] "r" (push_addr),
        : .{ .memory = true });
}

/// The size and the CRC of the image of this kernel, when it came over
/// the Wi-Fi: it runs on trial.
pub var pushed: ?struct { size: u32, crc: u32 } = null;

/// The image of this kernel, still in `kernel_buf`, when it came over
/// the Wi-Fi and its bytes are whole.
pub fn pushedImage() ?[]const u8 {
    const p = pushed orelse return null;
    if (p.size > net.kernel_buf.len) return null;
    const img = net.kernel_buf[0..p.size];
    if (std.hash.Crc32.hash(img) != p.crc) return null;
    return img;
}

fn mark() *volatile Mark {
    return @ptrFromInt(mark_addr);
}

fn readState(dev: bootfile.Dev) ?Line {
    var buf: [64]u8 = undefined;
    bootfile.readPart(dev, state_file, &buf) catch return null;
    return parse(&buf);
}

fn writeState(dev: bootfile.Dev, l: Line) bool {
    var buf: [64]u8 = undefined;
    format(l, &buf);
    bootfile.writeInPlace(dev, state_file, &buf) catch return false;
    return true;
}

/// What the boot does with the state of the card.
pub const Step = struct {
    /// The line to write first, or null.
    write: ?Line = null,
    /// Start the kernel of NEXT.IMG.
    chain: bool = false,
    note: []const u8,
};

/// The step of the boot for a line of BOOT.TXT. CHAINED: the fallback
/// started this kernel a moment ago. ROOM: the bytes that a kernel can
/// have.
pub fn decide(l: Line, chained: bool, room: usize) Step {
    if (chained) return .{
        .write = if (l.state == .trying) .{ .state = .good, .size = l.size } else null,
        .note = "chained from the card",
    };
    return switch (l.state) {
        .none => .{ .note = "fallback" },
        .bad => .{ .note = "fallback: the last try failed" },
        .trying => .{ .write = .{ .state = .bad, .size = l.size }, .note = "fallback: the try did not start" },
        .try_, .good => if (l.size > room)
            .{ .note = "fallback: the next kernel is too large" }
        else
            .{
                .write = if (l.state == .try_) .{ .state = .trying, .size = l.size } else null,
                .chain = true,
                .note = "start NEXT.IMG",
            },
    };
}

/// What the boot did, for `tclos::boot`.
pub var note: []const u8 = "card not read";

/// Runs at the start of the kernel, before the Wi-Fi and the other
/// cores. It returns when this kernel runs on; a chain does not return.
pub fn atStart() void {
    readKeep();
    const t = timer.monoNow(null);
    const pm = pushMark().*;
    pushMark().* = .{ .magic = 0, .at = 0, .size = 0, .crc = 0 };
    if (pm.magic == push_magic and t >= pm.at and t - pm.at < mark_us) {
        // A push: this kernel runs on trial, and the card waits.
        pushed = .{ .size = pm.size, .crc = pm.crc };
        note = "pushed over the Wi-Fi: on trial";
        return;
    }
    const m = mark().*;
    const chained = m.magic == mark_magic and t >= m.at and t - m.at < mark_us;
    mark().* = .{ .magic = 0, .at = 0 };
    if (!sdcard.attach()) {
        note = "no card";
        return;
    }
    defer sdcard.detach();
    const dev = bootfile.sdDev();
    const l = readState(dev) orelse {
        note = "no BOOT.TXT";
        return;
    };
    const st = decide(l, chained, net.kernel_buf.len);
    note = st.note;
    if (st.write) |w| if (!writeState(dev, w)) {
        note = "fallback: BOOT.TXT not written";
        return;
    };
    if (!st.chain) return;
    const img = net.kernel_buf[0..l.size];
    bootfile.readPart(dev, next_file, img) catch {
        note = "fallback: NEXT.IMG not read";
        return;
    };
    sdcard.release();
    sdcard.detach();
    mark().* = .{ .magic = mark_magic, .at = timer.monoNow(null) };
    asm volatile ("dc civac, %[a]\n dsb sy"
        :
        : [a] "r" (mark_addr),
        : .{ .memory = true });
    chain.boot(img, 0);
}

/// Keeps a kernel that came over the Wi-Fi: the other cores park, the
/// card takes the SDIO host, the kernel goes to `NEXT.IMG` with `try N`,
/// and the board resets, so the fallback starts it. With an error the
/// board resets too, and the fallback runs.
pub fn keep(img: []const u8, others: u32, progress: ?bootfile.Progress) noreturn {
    // The SD host is shared with the Wi-Fi chip: the write runs as a card
    // job of the Wi-Fi core (`wifi.withCard`), which attaches the card
    // between two polls and gives the host back to the chip after it.
    // Core 0 cannot attach the card itself while the Wi-Fi core owns the
    // host (measured: "no card" in `last_keep`).
    var job: KeepJob = .{ .img = img, .progress = progress };
    @import("wifi.zig").withCard(KeepJob.run, &job);
    chain.parkOthers(others);
    markKeep(job.result);
    watchdog.reset();
}

const KeepJob = struct {
    img: []const u8,
    progress: ?bootfile.Progress,
    result: []const u8 = "no card",

    fn run(ctx: ?*anyopaque) void {
        const j: *KeepJob = @ptrCast(@alignCast(ctx.?));
        const dev = bootfile.sdDev();
        if (bootfile.writeInPlaceWith(dev, next_file, j.img, j.progress)) |_| {
            j.result = if (writeState(dev, .{ .state = .try_, .size = @intCast(j.img.len) })) "kept" else "BOOT.TXT not written";
        } else |e| {
            j.result = @errorName(e);
        }
    }
};

/// The result of the last `keep`, in RAM below the push mark: the reset
/// of the watchdog keeps the RAM, so the next kernel reads it
/// (`last_keep`, `tclos::boot`).
const keep_addr: usize = 0x6_ff80;
const keep_magic: u64 = 0x5045_454b_534f_4c43; // "CLOSKEEP"
const KeepMark = extern struct { magic: u64, len: u64, text: [32]u8 };

fn keepMark() *volatile KeepMark {
    return @ptrFromInt(keep_addr);
}

fn markKeep(text: []const u8) void {
    const k = keepMark();
    const n = @min(text.len, 32);
    for (0..n) |i| k.text[i] = text[i];
    k.len = n;
    k.magic = keep_magic;
    asm volatile ("dc civac, %[a]\n dsb sy"
        :
        : [a] "r" (keep_addr),
        : .{ .memory = true });
}

var keep_buf: [32]u8 = undefined;
/// What the last `keep` before this boot did, or "".
pub var last_keep: []const u8 = "";

fn readKeep() void {
    const k = keepMark();
    if (k.magic != keep_magic) return;
    const n: usize = @intCast(@min(k.len, 32));
    for (0..n) |i| keep_buf[i] = k.text[i];
    last_keep = keep_buf[0..n];
    k.magic = 0;
}

test "a line of BOOT.TXT reads back" {
    var b: [64]u8 = undefined;
    format(.{ .state = .trying, .size = 21557768 }, &b);
    const l = parse(&b);
    try std.testing.expectEqual(State.trying, l.state);
    try std.testing.expectEqual(@as(u32, 21557768), l.size);
    try std.testing.expectEqual(State.none, parse("none      \n").state);
    try std.testing.expectEqual(State.none, parse("try").state);
    try std.testing.expectEqual(State.none, parse("junk 5").state);
}

test "the boot tries a new kernel once, and falls back after a failed try" {
    const room = 1 << 20;
    // A push: try, then the chained kernel marks it good.
    var st = decide(.{ .state = .try_, .size = 900 }, false, room);
    try std.testing.expect(st.chain);
    try std.testing.expectEqual(State.trying, st.write.?.state);
    st = decide(.{ .state = .trying, .size = 900 }, true, room);
    try std.testing.expect(!st.chain);
    try std.testing.expectEqual(State.good, st.write.?.state);
    // A good kernel starts at each boot, with no write.
    st = decide(.{ .state = .good, .size = 900 }, false, room);
    try std.testing.expect(st.chain and st.write == null);
    // A reset during the try: bad, and the fallback runs from then on.
    st = decide(.{ .state = .trying, .size = 900 }, false, room);
    try std.testing.expect(!st.chain);
    try std.testing.expectEqual(State.bad, st.write.?.state);
    st = decide(.{ .state = .bad, .size = 900 }, false, room);
    try std.testing.expect(!st.chain and st.write == null);
    // A kernel larger than the room is not read.
    st = decide(.{ .state = .try_, .size = room + 1 }, false, room);
    try std.testing.expect(!st.chain and st.write == null);
    // The chained kernel writes nothing for a state other than trying.
    try std.testing.expect(decide(.{ .state = .good, .size = 900 }, true, room).write == null);
}
