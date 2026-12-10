//! ztinit: the first process of a boot image (docs/dev/boot-images.md,
//! section 6, stage 1 of beetlebugorg/ztk#657).
//!
//! The kernel starts it from the initramfs as PID 1. It mounts /proc,
//! /sys, and /dev, mounts the root of the image read-only, moves into it,
//! and starts the runtime with the settings of /app/boot.conf
//! (`src/image/bootconf.zig`). The runtime is never PID 1, so a crash of
//! the app does not panic the kernel. After each end of the runtime,
//! `bootconf.decide` gives the next step: exit code 0 powers the device
//! off, and an error restarts the runtime until the restart policy stops
//! it. ztinit writes a mark with the time of the boot clock at each step
//! to the console.
//!
//! The kernel command line names the root: `ztinit.root=DEV` (the default
//! is /dev/dm-0, the device of `dm-mod.create` with the verity table) and
//! `ztinit.rootfstype=TYPE` (the default is squashfs).
//!
//! `ztinit --dry ROOT` runs the steps after the move into the root with
//! the folder ROOT in its place, as any process, with no mount and no
//! power off, for the test of the restart policy (the check ztinit of ./dev check). The
//! data partition, the watchdog, and the network are later stages.
//!
//! The program uses no libc: `zig build ztinit` builds it for x86-64 and
//! arm64 Linux.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const linux = std.os.linux;
const bootconf = @import("bootconf");
const cmdline = @import("cmdline");

const ms_move = 8192;

fn ok(rc: usize) bool {
    return linux.errno(rc) == .SUCCESS;
}

/// The milliseconds of the boot clock.
fn bootMs() u64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.BOOTTIME, &ts);
    return @as(u64, @intCast(ts.sec)) * 1000 + @as(u64, @intCast(ts.nsec)) / 1_000_000;
}

/// Writes `ztinit: MS ms TEXT` to the console.
fn mark(comptime fmt: []const u8, args: anytype) void {
    var buf: [512]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    w.print("ztinit: {d} ms ", .{bootMs()}) catch {};
    w.print(fmt, args) catch {};
    w.writeByte('\n') catch {};
    _ = linux.write(2, w.buffered().ptr, w.buffered().len);
}

fn mkdir(path: [*:0]const u8) void {
    _ = linux.mkdir(path, 0o755);
}

/// Waits with no end: the device stays on with its console, and each
/// orphan is reaped.
fn hold() noreturn {
    while (true) {
        var st: i32 = 0;
        if (!ok(linux.wait4(-1, &st, 0, null))) {
            const ts: linux.timespec = .{ .sec = 3600, .nsec = 0 };
            _ = linux.nanosleep(&ts, null);
        }
    }
}

fn powerOff() noreturn {
    mark("power off", .{});
    linux.sync();
    _ = linux.reboot(.MAGIC1, .MAGIC2, .POWER_OFF, null);
    hold();
}

/// The mounts of the first process, and the move into the root of the
/// image.
fn enterRoot() bool {
    mkdir("/proc");
    mkdir("/sys");
    mkdir("/dev");
    _ = linux.mount("proc", "/proc", "proc", 0, 0);
    _ = linux.mount("sys", "/sys", "sysfs", 0, 0);
    _ = linux.mount("dev", "/dev", "devtmpfs", 0, 0);
    mark("start", .{});

    var line: [4096]u8 = undefined;
    const text = readFile("/proc/cmdline", &line) orelse "";
    var b1: [256]u8 = undefined;
    var b2: [64]u8 = undefined;
    const dev = cmdline.get(text, "ztinit.root", &b1) orelse "/dev/dm-0";
    const fstype = cmdline.get(text, "ztinit.rootfstype", &b2) orelse "squashfs";
    var devz: [257]u8 = undefined;
    var typz: [65]u8 = undefined;
    const d = z(&devz, dev) orelse return false;
    const t = z(&typz, fstype) orelse return false;

    mkdir("/newroot");
    // The device of the root can come a little after the start: 5 s at
    // most.
    var tries: u32 = 0;
    while (!ok(linux.mount(d, "/newroot", t, linux.MS.RDONLY, 0))) : (tries += 1) {
        if (tries == 50) {
            mark("no root: {s} ({s})", .{ dev, fstype });
            return false;
        }
        const ts: linux.timespec = .{ .sec = 0, .nsec = 100_000_000 };
        _ = linux.nanosleep(&ts, null);
    }
    // /proc, /sys, and /dev go into the root, and the root becomes /.
    for ([_][2][*:0]const u8{ .{ "/proc", "/newroot/proc" }, .{ "/sys", "/newroot/sys" }, .{ "/dev", "/newroot/dev" } }) |m| {
        if (!ok(linux.mount(m[0], m[1], null, ms_move, 0))) {
            mark("the root has no folder {s}", .{std.mem.sliceTo(m[1], 0)});
            return false;
        }
    }
    if (!ok(linux.chdir("/newroot")) or !ok(linux.mount(".", "/", null, ms_move, 0)) or !ok(linux.chroot(".")) or !ok(linux.chdir("/"))) {
        mark("the move into the root failed", .{});
        return false;
    }
    _ = linux.mount("tmp", "/tmp", "tmpfs", 0, 0);
    _ = linux.mount("run", "/run", "tmpfs", 0, 0);
    mark("root {s} ({s})", .{ dev, fstype });
    return true;
}

fn z(buf: []u8, s: []const u8) ?[*:0]const u8 {
    if (s.len + 1 > buf.len) return null;
    @memcpy(buf[0..s.len], s);
    buf[s.len] = 0;
    return @ptrCast(buf.ptr);
}

fn readFile(path: [*:0]const u8, buf: []u8) ?[]const u8 {
    const rc = linux.open(path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (!ok(rc)) return null;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    var n: usize = 0;
    while (n < buf.len) {
        const r = linux.read(fd, buf[n..].ptr, buf.len - n);
        if (!ok(r) or r == 0) break;
        n += r;
    }
    return buf[0..n];
}

/// The settings of /app/boot.conf under `root`, or the defaults when the
/// file is not there. A bad file stops the boot with its line.
fn settings(root: []const u8, buf: []u8) ?bootconf.Conf {
    var pb: [512]u8 = undefined;
    const path = std.fmt.bufPrintSentinel(&pb, "{s}/app/boot.conf", .{root}, 0) catch return null;
    const text = readFile(path, buf) orelse return .{};
    var diag: bootconf.Diag = .{};
    return bootconf.parse(text, &diag) catch {
        mark("/app/boot.conf:{d}: {s}", .{ diag.line, diag.msg });
        return null;
    };
}

/// Starts the runtime of `c` under `root` and gives its pid. The runtime
/// gets the console as its input and output, a session of its own, and a
/// small environment.
fn start(c: bootconf.Conf, root: []const u8) ?i32 {
    var buf: [4][]const u8 = undefined;
    const args = bootconf.argv(c, &buf);
    var area: [1024]u8 = undefined;
    var at: usize = 0;
    var argv: [5:null]?[*:0]const u8 = @splat(null);
    for (args, 0..) |arg, i| {
        // The runtime and the script are paths in the root.
        const s = if (i == 0 or i == args.len - 1) std.fmt.bufPrint(area[at..], "{s}{s}\x00", .{ root, arg }) catch return null else std.fmt.bufPrint(area[at..], "{s}\x00", .{arg}) catch return null;
        argv[i] = @ptrCast(area[at..].ptr);
        at += s.len;
    }
    const envp = [_:null]?[*:0]const u8{ "HOME=/tmp", "TERM=linux", "PATH=/runtime", "ZTINIT=1" };
    const pid = linux.fork();
    if (!ok(pid)) return null;
    if (pid == 0) {
        _ = linux.setsid();
        const rc = linux.execve(argv[0].?, &argv, &envp);
        // A runtime that does not start is an end with an error: its
        // cause goes to the console, and the restart policy applies.
        mark("the runtime {s} does not start: {s}", .{ std.mem.sliceTo(argv[0].?, 0), @tagName(linux.errno(rc)) });
        linux.exit_group(127);
    }
    return @intCast(pid);
}

/// The loop of the runtime: start it, wait for its end, and follow the step
/// of the restart policy. A step of power off or stop ends the loop with
/// it.
fn run(c: bootconf.Conf, root: []const u8) bootconf.Next {
    var ends: [16]u64 = @splat(0);
    var n_ends: usize = 0;
    while (true) {
        const pid = start(c, root) orelse {
            mark("the runtime {s} does not start", .{c.runtime});
            return .stop;
        };
        mark("runtime {s} pid {d}", .{ c.runtime, pid });
        // Each orphan that the first process gets is reaped here too.
        var st: i32 = 0;
        while (true) {
            const w = linux.wait4(-1, &st, 0, null);
            if (!ok(w)) continue;
            if (@as(i32, @intCast(w)) == pid) break;
        }
        const ust: u32 = @bitCast(st);
        const code: u8 = if (linux.W.IFEXITED(ust)) linux.W.EXITSTATUS(ust) else 128 +| @as(u8, @truncate(@backingInt(linux.W.TERMSIG(ust))));
        const now = bootMs();
        const next = bootconf.decide(c.restart, code, now, ends[0..n_ends]);
        mark("the runtime ended with {d}: {s}", .{ code, @tagName(next) });
        if (next != .restart) return next;
        // The times of the last ends with an error, the newest last.
        if (n_ends == ends.len) {
            std.mem.copyForwards(u64, ends[0 .. ends.len - 1], ends[1..]);
            n_ends -= 1;
        }
        ends[n_ends] = now;
        n_ends += 1;
    }
}

pub fn main(init: std.process.Init.Minimal) void {
    const argv = init.args.vector;
    var conf_buf: [4096]u8 = undefined;
    if (argv.len == 3 and std.mem.eql(u8, std.mem.sliceTo(argv[1], 0), "--dry")) {
        const root = std.mem.sliceTo(argv[2], 0);
        const c = settings(root, &conf_buf) orelse linux.exit_group(2);
        const next = run(c, root);
        linux.exit_group(if (next == .power_off) 0 else 1);
    }
    if (linux.getpid() != 1) {
        const msg = "ztinit is the first process of a boot image. ztinit --dry ROOT runs a test of the restart policy.\n";
        _ = linux.write(2, msg.ptr, msg.len);
        linux.exit_group(2);
    }
    if (!enterRoot()) hold();
    const c = settings("", &conf_buf) orelse hold();
    switch (run(c, "")) {
        .power_off => powerOff(),
        .stop, .restart => {
            mark("the app stays stopped: the restart policy is {s}", .{@tagName(c.restart)});
            hold();
        },
    }
}
