//! The Linux backend of `ztcl::sysinfo` (ztcl#1413). Each number comes
//! from a text file of the kernel in `/proc` or `/sys`, read with the
//! system calls of `std.os.linux`, so the build needs no libc:
//!
//!   host, uptime   /proc/sys/kernel/{hostname,osrelease}, /proc/cpuinfo,
//!                  /etc/passwd, /proc/uptime
//!   cpu            /proc/stat (ticks of 10 ms for each core),
//!                  /sys/devices/cpu_{core,atom}/cpus for the P and E
//!                  cores, cpufreq/scaling_cur_freq, /proc/loadavg
//!   mem            /proc/meminfo
//!   procs          /proc/PID/stat, the owner of /proc/PID (statx),
//!                  /proc/PID/cgroup, and /proc/PID/cmdline for `-detail`
//!   disks          /proc/diskstats: the whole disks
//!   fs             /proc/self/mountinfo and statfs of each mount point
//!   net            /proc/net/dev
//!   gpus           /sys/class/drm/cardN/device and its hwmon; with `-gpu`,
//!                  the DRM fdinfo of the open files of each process
//!   sensors        /sys/class/hwmon and /sys/class/thermal
//!   power          /sys/class/power_supply and /sys/class/powercap
//!   os_extra       /proc/pressure (PSI) and the cgroup v2 tree
//!
//! The parsers take the text of one file and give the values, so the
//! tests feed them made-up text. One call opens each file once and
//! closes it: the backend keeps no state between two calls. The keys and
//! the units are the ones of the procfs source of Dark Alley, so its
//! record and this sample are one shape.
//!
//! A file that the kernel refuses gives no value: a process of another
//! user still has its `stat`, so the table has each process. NVML for
//! NVIDIA cards (ztcl#1416) is not here, and `missing` says so.
//!
//! The state of each systemd unit comes from `ListUnits` of
//! `org.freedesktop.systemd1.Manager` on the system bus (ztcl#1417),
//! with the D-Bus client of `dbus_linux.zig`. The call only reads, and
//! waits at most `units_timeout` ms. A host with no system bus or no
//! systemd has no state, and `missing` gives the reason.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const sysinfo = @import("sysinfo.zig");
const value = @import("value.zig");
const interp = @import("interp/interp.zig");
const Ctx = sysinfo.Ctx;
const Dict = sysinfo.Dict;
const Value = value.Value;
const Error = interp.Error;
const Allocator = std.mem.Allocator;
const linux = std.os.linux;

/// USER_HZ: the kernel gives each CPU time of /proc in ticks of 10 ms.
const tick_ns = 10_000_000;
/// The page of the kernel: 4 KB on x86_64, and 16 KB or 64 KB on some arm64
/// kernels, such as the one of the Raspberry Pi 5. `statm` and `stat` count
/// in these pages.
fn pageSize() u64 {
    return std.heap.pageSize();
}

pub fn fill(x: *Ctx) Error!void {
    var users: Users = .{ .a = x.a };
    if (x.want(.host)) try hostPart(x, &users);
    if (x.want(.uptime)) {
        var buf: [256]u8 = undefined;
        if (readFile("/proc/uptime", &buf)) |t| {
            if (parseUptime(t)) |s| try x.out.int("uptime", s) else try x.miss("uptime", "/proc/uptime has no number");
        } else try x.miss("uptime", "no /proc/uptime");
    }
    if (x.want(.cpu)) try cpuPart(x);
    if (x.want(.mem)) try memPart(x);
    // The cgroups of os_extra need the cgroup of each process, and the
    // GPU time of each process needs the PIDs.
    var procs: ?Procs = null;
    if (x.want(.procs) or x.want(.os_extra) or (x.want(.gpus) and x.opts.gpu)) procs = try readProcs(x, &users);
    if (x.want(.procs)) try procsPart(x, procs.?);
    if (x.want(.disks)) try disksPart(x);
    if (x.want(.fs)) try fsPart(x);
    if (x.want(.net)) try netPart(x);
    if (x.want(.gpus)) try gpusPart(x, if (procs) |p| p.pids.items else &.{});
    if (x.want(.sensors)) try sensorsPart(x);
    if (x.want(.power)) try powerPart(x);
    if (x.want(.os_extra)) try extraPart(x, procs.?);
}

// ---- files ----

const O_RDONLY: linux.O = .{ .ACCMODE = .RDONLY, .CLOEXEC = true };
const O_DIR: linux.O = .{ .ACCMODE = .RDONLY, .CLOEXEC = true, .DIRECTORY = true };

fn ok(r: usize) bool {
    return linux.errno(r) == .SUCCESS;
}

/// The text of a file under `dir` (a descriptor, or AT.FDCWD), in `buf`,
/// or null when the file is absent or refused.
fn readAt(dir: i32, path: [*:0]const u8, buf: []u8) ?[]const u8 {
    const r = linux.openat(dir, path, O_RDONLY, 0);
    if (!ok(r)) return null;
    const fd: i32 = @intCast(r);
    defer _ = linux.close(fd);
    var n: usize = 0;
    while (n < buf.len) {
        const k = linux.read(fd, buf[n..].ptr, buf.len - n);
        if (!ok(k)) return null;
        if (k == 0) break;
        n += k;
    }
    return buf[0..n];
}

/// The text of a small file of /proc/PID, such as `stat`, with one read:
/// the kernel gives the whole file in the first read, so a second read
/// to find the end is one more system call. With 2,000 processes, a
/// sample makes 4,000 fewer calls.
fn readSmallAt(dir: i32, path: [*:0]const u8, buf: []u8) ?[]const u8 {
    const r = linux.openat(dir, path, O_RDONLY, 0);
    if (!ok(r)) return null;
    const fd: i32 = @intCast(r);
    defer _ = linux.close(fd);
    const k = linux.read(fd, buf.ptr, buf.len);
    if (!ok(k)) return null;
    return buf[0..k];
}

fn readFile(path: [*:0]const u8, buf: []u8) ?[]const u8 {
    return readAt(linux.AT.FDCWD, path, buf);
}

/// Like readFile, and tells a refused file (EACCES, EPERM) apart.
const Read = union(enum) { text: []const u8, absent, denied };

fn readCheck(path: [*:0]const u8, buf: []u8) Read {
    const r = linux.openat(linux.AT.FDCWD, path, O_RDONLY, 0);
    switch (linux.errno(r)) {
        .SUCCESS => {},
        .ACCES, .PERM => return .denied,
        else => return .absent,
    }
    const fd: i32 = @intCast(r);
    defer _ = linux.close(fd);
    const k = linux.read(fd, buf.ptr, buf.len);
    return switch (linux.errno(k)) {
        .SUCCESS => .{ .text = buf[0..k] },
        .ACCES, .PERM => .denied,
        else => .absent,
    };
}

/// The text of a file with a path of parts, as "/sys/class/hwmon/" ++ name ++ "/temp1_input".
fn readParts(parts: []const []const u8, buf: []u8) ?[]const u8 {
    var path: [512]u8 = undefined;
    const z = joinZ(&path, parts) orelse return null;
    return readFile(z, buf);
}

fn joinZ(out: []u8, parts: []const []const u8) ?[:0]const u8 {
    var n: usize = 0;
    for (parts) |p| {
        if (n + p.len + 1 > out.len) return null;
        @memcpy(out[n..][0..p.len], p);
        n += p.len;
    }
    out[n] = 0;
    return out[0..n :0];
}

/// An integer of the text of a file, with the spaces and the line break
/// around it.
fn intOf(t: ?[]const u8) ?i64 {
    const s = std.mem.trim(u8, t orelse return null, " \t\n");
    return std.fmt.parseInt(i64, s, 10) catch null;
}

fn intFile(parts: []const []const u8) ?i64 {
    var buf: [64]u8 = undefined;
    return intOf(readParts(parts, &buf));
}

fn exists(parts: []const []const u8) bool {
    var path: [512]u8 = undefined;
    const z = joinZ(&path, parts) orelse return false;
    var st: linux.Statx = undefined;
    return ok(linux.statx(linux.AT.FDCWD, z, 0, .{}, &st));
}

/// The names of the entries of a folder, sorted in the order of the
/// numbers in them ("hwmon2" before "hwmon10"), that start with `prefix`.
fn listDir(a: Allocator, path: [*:0]const u8, prefix: []const u8) Allocator.Error![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    const r = linux.openat(linux.AT.FDCWD, path, O_DIR, 0);
    if (!ok(r)) return out.items;
    const fd: i32 = @intCast(r);
    defer _ = linux.close(fd);
    var buf: [8192]u8 align(8) = undefined;
    while (true) {
        const n = linux.getdents64(fd, &buf, buf.len);
        if (!ok(n) or n == 0) break;
        var off: usize = 0;
        while (off < n) {
            const d: *align(1) const linux.dirent64 = @ptrCast(&buf[off]);
            const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&buf[off + @offsetOf(linux.dirent64, "name")])), 0);
            off += d.reclen;
            if (name[0] == '.' or !std.mem.startsWith(u8, name, prefix)) continue;
            try out.append(a, try a.dupe(u8, name));
        }
    }
    std.mem.sort([]const u8, out.items, {}, lessNatural);
    return out.items;
}

/// "card2" before "card10": the digits compare as numbers.
fn lessNatural(_: void, x: []const u8, y: []const u8) bool {
    var i: usize = 0;
    var j: usize = 0;
    while (i < x.len and j < y.len) {
        if (std.ascii.isDigit(x[i]) and std.ascii.isDigit(y[j])) {
            const si = i;
            const sj = j;
            while (i < x.len and std.ascii.isDigit(x[i])) i += 1;
            while (j < y.len and std.ascii.isDigit(y[j])) j += 1;
            const a = std.fmt.parseInt(u64, x[si..i], 10) catch 0;
            const b = std.fmt.parseInt(u64, y[sj..j], 10) catch 0;
            if (a != b) return a < b;
        } else {
            if (x[i] != y[j]) return x[i] < y[j];
            i += 1;
            j += 1;
        }
    }
    return x.len - i < y.len - j;
}

/// The name of a user, from /etc/passwd, read at the first lookup of a
/// call. An unknown UID gives its number.
const Users = struct {
    a: Allocator,
    map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty,
    loaded: bool = false,

    fn name(u: *Users, uid: u32) Allocator.Error![]const u8 {
        if (!u.loaded) {
            u.loaded = true;
            const buf = try u.a.alloc(u8, 1 << 20);
            if (readFile("/etc/passwd", buf)) |t| {
                var it = parsePasswd(t);
                while (it.next()) |e| {
                    const r = try u.map.getOrPut(u.a, e.uid);
                    if (!r.found_existing) r.value_ptr.* = e.name;
                }
            }
        }
        if (u.map.get(uid)) |n| return n;
        const n = try std.fmt.allocPrint(u.a, "{d}", .{uid});
        try u.map.put(u.a, uid, n);
        return n;
    }
};

/// The name of the user `uid` in /etc/passwd, a copy in `a`, or null
/// when the file has no such user.
pub fn userName(a: Allocator, uid: u32) Allocator.Error!?[]const u8 {
    var buf: [1 << 16]u8 = undefined;
    const t = readFile("/etc/passwd", &buf) orelse return null;
    var it = parsePasswd(t);
    while (it.next()) |e| if (e.uid == uid) return try a.dupe(u8, e.name);
    return null;
}

// ---- parsers: the input of each is the text of one file ----

pub const PasswdEntry = struct { name: []const u8, uid: u32 };

pub const PasswdIter = struct {
    lines: std.mem.SplitIterator(u8, .scalar),

    pub fn next(p: *PasswdIter) ?PasswdEntry {
        while (p.lines.next()) |line| {
            if (line.len == 0 or line[0] == '#') continue;
            var f = std.mem.splitScalar(u8, line, ':');
            const n = f.next() orelse continue;
            _ = f.next() orelse continue;
            const uid = std.fmt.parseInt(u32, f.next() orelse continue, 10) catch continue;
            return .{ .name = n, .uid = uid };
        }
        return null;
    }
};

/// The entries of /etc/passwd: the name and the UID of each line.
pub fn parsePasswd(text: []const u8) PasswdIter {
    return .{ .lines = std.mem.splitScalar(u8, text, '\n') };
}

/// The seconds of /proc/uptime, with no fraction.
pub fn parseUptime(text: []const u8) ?i64 {
    var w = std.mem.tokenizeAny(u8, text, " \n");
    const s = w.next() orelse return null;
    const f = std.fmt.parseFloat(f64, s) catch return null;
    return @intFromFloat(f);
}

/// The CPU times of one line of /proc/stat, in ns: user (with nice),
/// system, idle, iowait, and other (irq, softirq, steal).
pub const Times = struct { user: u64 = 0, system: u64 = 0, idle: u64 = 0, iowait: u64 = 0, other: u64 = 0 };

pub const StatCpu = struct { total: ?Times = null, cores: std.ArrayList(Times) = .empty };

pub fn parseStatCpu(a: Allocator, text: []const u8) Allocator.Error!StatCpu {
    var out: StatCpu = .{};
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "cpu")) continue;
        var w = std.mem.tokenizeScalar(u8, line, ' ');
        const name = w.next().?;
        var v: [8]u64 = @splat(0);
        for (&v) |*n| n.* = std.fmt.parseInt(u64, w.next() orelse break, 10) catch 0;
        const t: Times = .{
            .user = (v[0] + v[1]) * tick_ns,
            .system = v[2] * tick_ns,
            .idle = v[3] * tick_ns,
            .iowait = v[4] * tick_ns,
            .other = (v[5] + v[6] + v[7]) * tick_ns,
        };
        if (name.len == 3) out.total = t else try out.cores.append(a, t);
    }
    return out;
}

/// The CPUs of a list as "0-3,8,10-11".
pub fn parseCpuList(a: Allocator, text: []const u8) Allocator.Error![]const u32 {
    var out: std.ArrayList(u32) = .empty;
    var parts = std.mem.splitScalar(u8, std.mem.trim(u8, text, " \n"), ',');
    while (parts.next()) |p| {
        if (std.mem.indexOfScalar(u8, p, '-')) |d| {
            const lo = std.fmt.parseInt(u32, p[0..d], 10) catch continue;
            const hi = std.fmt.parseInt(u32, p[d + 1 ..], 10) catch continue;
            var i = lo;
            while (i <= hi) : (i += 1) try out.append(a, i);
        } else {
            try out.append(a, std.fmt.parseInt(u32, p, 10) catch continue);
        }
    }
    return out.items;
}

/// The value of the first line "model name : TEXT" of /proc/cpuinfo.
pub fn parseModel(text: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "model name")) continue;
        const i = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        return std.mem.trim(u8, line[i + 1 ..], " \t");
    }
    return null;
}

pub const Mem = struct { total: u64, used: u64, avail: u64, cached: u64, swap_total: u64, swap_used: u64 };

/// /proc/meminfo in bytes. `cached` is the buff/cache of free(1):
/// Buffers, Cached, and SReclaimable.
pub fn parseMeminfo(text: []const u8) Mem {
    const keys = [_][]const u8{ "MemTotal", "MemFree", "MemAvailable", "Buffers", "Cached", "SReclaimable", "SwapTotal", "SwapFree" };
    var v: [keys.len]?u64 = @splat(null);
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const i = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        for (keys, 0..) |k, j| {
            if (std.mem.eql(u8, line[0..i], k)) {
                var w = std.mem.tokenizeScalar(u8, line[i + 1 ..], ' ');
                v[j] = (std.fmt.parseInt(u64, w.next() orelse break, 10) catch break) * 1024;
            }
        }
    }
    const total = v[0] orelse 0;
    const avail = v[2] orelse (v[1] orelse 0) + (v[3] orelse 0) + (v[4] orelse 0);
    const swap = v[6] orelse 0;
    return .{
        .total = total,
        .used = total -| avail,
        .avail = avail,
        .cached = (v[3] orelse 0) + (v[4] orelse 0) + (v[5] orelse 0),
        .swap_total = swap,
        .swap_used = swap -| (v[7] orelse 0),
    };
}

/// The facts of /proc/PID/stat. The name is between the first "(" and
/// the last ")", so a name with spaces and parentheses stays whole.
pub const Stat = struct { ppid: i64, name: []const u8, state: []const u8, cpu_ns: u64, threads: i64, nice: i64, start_ns: u64, vsz: u64, rss: u64 };

pub fn parseStat(text: []const u8) ?Stat {
    const open = std.mem.indexOfScalar(u8, text, '(') orelse return null;
    const close = std.mem.lastIndexOfScalar(u8, text, ')') orelse return null;
    if (close < open or close + 2 > text.len) return null;
    // The fields from 3 (state) on: field N of proc(5) is f[N - 3].
    var f: [22][]const u8 = undefined;
    var w = std.mem.tokenizeAny(u8, text[close + 2 ..], " \n");
    for (&f) |*s| s.* = w.next() orelse return null;
    const n = struct {
        fn u(s: []const u8) ?u64 {
            return std.fmt.parseInt(u64, s, 10) catch null;
        }
        fn i(s: []const u8) ?i64 {
            return std.fmt.parseInt(i64, s, 10) catch null;
        }
    };
    return .{
        .ppid = n.i(f[1]) orelse return null,
        .name = text[open + 1 .. close],
        .state = f[0],
        .cpu_ns = ((n.u(f[11]) orelse return null) + (n.u(f[12]) orelse return null)) * tick_ns,
        .nice = n.i(f[16]) orelse return null,
        .threads = n.i(f[17]) orelse return null,
        .start_ns = (n.u(f[19]) orelse return null) * tick_ns,
        .vsz = n.u(f[20]) orelse return null,
        .rss = (n.u(f[21]) orelse return null) * pageSize(),
    };
}

/// The path of the cgroup v2 line "0::PATH" of /proc/PID/cgroup.
pub fn parseCgroupPath(text: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "0::")) return line[3..];
    }
    return null;
}

/// The whole disks of /proc/diskstats: sdX, vdX, xvdX, hdX, nvmeNnN,
/// mmcblkN, dm-N, and mdN, with no partition.
pub fn isWholeDisk(name: []const u8) bool {
    const letters = [_][]const u8{ "sd", "vd", "xvd", "hd" };
    for (letters) |p| {
        if (std.mem.startsWith(u8, name, p) and name.len > p.len) {
            for (name[p.len..]) |ch| if (!std.ascii.isLower(ch)) return false;
            return true;
        }
    }
    if (std.mem.startsWith(u8, name, "nvme")) {
        const rest = name[4..];
        const k = std.mem.indexOfScalar(u8, rest, 'n') orelse return false;
        return allDigits(rest[0..k]) and allDigits(rest[k + 1 ..]);
    }
    if (std.mem.startsWith(u8, name, "mmcblk")) return allDigits(name[6..]);
    if (std.mem.startsWith(u8, name, "dm-")) return allDigits(name[3..]);
    if (std.mem.startsWith(u8, name, "md")) return allDigits(name[2..]);
    return false;
}

fn allDigits(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |ch| if (!std.ascii.isDigit(ch)) return false;
    return true;
}

pub const Disk = struct { name: []const u8, read_b: u64, write_b: u64, read_ops: u64, write_ops: u64, busy_ns: u64 };

pub fn parseDiskstats(a: Allocator, text: []const u8) Allocator.Error![]const Disk {
    var out: std.ArrayList(Disk) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        var w = std.mem.tokenizeScalar(u8, line, ' ');
        var f: [13][]const u8 = undefined;
        var n: usize = 0;
        while (n < f.len) : (n += 1) f[n] = w.next() orelse break;
        if (n < f.len or !isWholeDisk(f[2])) continue;
        const u = struct {
            fn p(s: []const u8) u64 {
                return std.fmt.parseInt(u64, s, 10) catch 0;
            }
        };
        try out.append(a, .{
            .name = f[2],
            .read_ops = u.p(f[3]),
            .read_b = u.p(f[5]) * 512,
            .write_ops = u.p(f[7]),
            .write_b = u.p(f[9]) * 512,
            .busy_ns = u.p(f[12]) * 1_000_000,
        });
    }
    return out.items;
}

pub const Net = struct { name: []const u8, rx_b: u64, tx_b: u64, rx_pk: u64, tx_pk: u64 };

/// /proc/net/dev: the counters of each interface.
pub fn parseNetdev(a: Allocator, text: []const u8) Allocator.Error![]const Net {
    var out: std.ArrayList(Net) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const i = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        var w = std.mem.tokenizeScalar(u8, line[i + 1 ..], ' ');
        var v: [16]u64 = undefined;
        var n: usize = 0;
        while (n < v.len) : (n += 1) v[n] = std.fmt.parseInt(u64, w.next() orelse break, 10) catch break;
        if (n < v.len) continue;
        try out.append(a, .{ .name = std.mem.trim(u8, line[0..i], " "), .rx_b = v[0], .rx_pk = v[1], .tx_b = v[8], .tx_pk = v[9] });
    }
    return out.items;
}

/// One file of /proc/pressure: "some" and "full", each with avg10,
/// avg60, and avg300.
pub fn psiDict(a: Allocator, text: []const u8) Allocator.Error!Value {
    var d: Dict = .init(a);
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        var w = std.mem.tokenizeScalar(u8, line, ' ');
        const kind = w.next() orelse continue;
        if (!std.mem.eql(u8, kind, "some") and !std.mem.eql(u8, kind, "full")) continue;
        while (w.next()) |kv| {
            const e = std.mem.indexOfScalar(u8, kv, '=') orelse continue;
            if (!std.mem.startsWith(u8, kv, "avg")) continue;
            const f = std.fmt.parseFloat(f64, kv[e + 1 ..]) catch continue;
            var key: [16]u8 = undefined;
            const k = std.fmt.bufPrint(&key, "{s}{s}", .{ kind, kv[3..e] }) catch continue;
            try d.real(k, f);
        }
    }
    return d.done();
}

/// The GPU use of one open DRM file of /proc/PID/fdinfo/FD.
pub const Fdinfo = struct {
    driver: []const u8 = "",
    pdev: []const u8 = "",
    client: []const u8 = "",
    busy_ns: u64 = 0,
    mem: u64 = 0,
};

pub fn parseFdinfo(text: []const u8) ?Fdinfo {
    var out: Fdinfo = .{};
    var total: u64 = 0;
    var legacy: u64 = 0;
    var has_total = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const i = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        const k = line[0..i];
        const v = std.mem.trim(u8, line[i + 1 ..], " \t");
        if (std.mem.eql(u8, k, "drm-driver")) {
            out.driver = v;
        } else if (std.mem.eql(u8, k, "drm-pdev")) {
            out.pdev = v;
        } else if (std.mem.eql(u8, k, "drm-client-id")) {
            out.client = v;
        } else if (std.mem.startsWith(u8, k, "drm-engine-capacity-")) {} else if (std.mem.startsWith(u8, k, "drm-engine-")) {
            var w = std.mem.tokenizeScalar(u8, v, ' ');
            out.busy_ns += std.fmt.parseInt(u64, w.next() orelse continue, 10) catch 0;
        } else if (std.mem.startsWith(u8, k, "drm-total-") or std.mem.startsWith(u8, k, "drm-memory-")) {
            var w = std.mem.tokenizeScalar(u8, v, ' ');
            const n = std.fmt.parseInt(u64, w.next() orelse continue, 10) catch continue;
            const unit = w.next() orelse "";
            const scale: u64 = if (unit.len == 0 or std.mem.eql(u8, unit, "B")) 1 else if (std.mem.eql(u8, unit, "KiB")) 1024 else if (std.mem.eql(u8, unit, "MiB")) 1 << 20 else if (std.mem.eql(u8, unit, "GiB")) 1 << 30 else continue;
            if (std.mem.startsWith(u8, k, "drm-total-")) {
                total += n * scale;
                has_total = true;
            } else legacy += n * scale;
        }
    }
    if (out.driver.len == 0) return null;
    out.mem = if (has_total) total else legacy;
    return out;
}

/// The systemd unit of a cgroup path: a .service or .scope leaf under
/// /system.slice, or under the user@UID.service of a user.
pub fn unitOf(path: []const u8) ?[]const u8 {
    const leaf = path[(std.mem.lastIndexOfScalar(u8, path, '/') orelse return null) + 1 ..];
    if (!std.mem.endsWith(u8, leaf, ".service") and !std.mem.endsWith(u8, leaf, ".scope")) return null;
    if (std.mem.startsWith(u8, path, "/system.slice/")) return leaf;
    if (std.mem.startsWith(u8, path, "/user.slice/user-")) {
        const at = std.mem.indexOf(u8, path, ".service/") orelse return null;
        if (std.mem.indexOf(u8, path[0..at], "/user@") != null and at + 9 < path.len) return leaf;
    }
    return null;
}

/// The container ID of a cgroup path: docker-ID.scope or libpod-ID.scope.
pub fn containerOf(path: []const u8) ?[]const u8 {
    const leaf = path[(std.mem.lastIndexOfScalar(u8, path, '/') orelse return null) + 1 ..];
    if (!std.mem.endsWith(u8, leaf, ".scope")) return null;
    const body = leaf[0 .. leaf.len - 6];
    const id = if (std.mem.startsWith(u8, body, "docker-")) body[7..] else if (std.mem.startsWith(u8, body, "libpod-")) body[7..] else return null;
    if (id.len == 0) return null;
    for (id) |ch| if (!std.ascii.isDigit(ch) and !(ch >= 'a' and ch <= 'f')) return null;
    return id;
}

// ---- host, cpu, mem ----

fn hostPart(x: *Ctx, users: *Users) Error!void {
    var d: Dict = .init(x.a);
    var buf: [256]u8 = undefined;
    if (readFile("/proc/sys/kernel/hostname", &buf)) |t| try d.text("name", std.mem.trim(u8, t, " \n"));
    if (readFile("/proc/sys/kernel/osrelease", &buf)) |t| try d.text("kernel", std.mem.trim(u8, t, " \n"));
    const big = try x.a.alloc(u8, 1 << 20);
    if (readFile("/proc/stat", big)) |t| {
        const s = try parseStatCpu(x.a, t);
        try d.int("cores", s.cores.items.len);
    }
    if (readFile("/proc/cpuinfo", big)) |t| {
        if (parseModel(t)) |m| try d.text("model", m);
    }
    try d.text("user", try users.name(linux.getuid()));
    try x.out.sub("host", &d);
}

fn timesValue(a: Allocator, t: Times) Allocator.Error!Value {
    var d: Dict = .init(a);
    try d.int("user", t.user);
    try d.int("system", t.system);
    try d.int("idle", t.idle);
    try d.int("iowait", t.iowait);
    try d.int("other", t.other);
    return d.done();
}

fn cpuPart(x: *Ctx) Error!void {
    var d: Dict = .init(x.a);
    const big = try x.a.alloc(u8, 1 << 20);
    var ncores: usize = 0;
    if (readFile("/proc/stat", big)) |t| {
        const s = try parseStatCpu(x.a, t);
        if (s.total) |tot| try d.put("total", try timesValue(x.a, tot));
        var cores: std.ArrayList(Value) = .empty;
        for (s.cores.items) |c| try cores.append(x.a, try timesValue(x.a, c));
        try d.put("cores", try value.newList(x.a, cores.items));
        ncores = s.cores.items.len;
    } else {
        try x.miss("cpu.total", "no /proc/stat");
    }
    // A hybrid Intel CPU has the P cores in cpu_core and the E cores in
    // cpu_atom.
    var buf: [256]u8 = undefined;
    var kinds: Dict = .init(x.a);
    inline for (.{ .{ "p", "/sys/devices/cpu_core/cpus" }, .{ "e", "/sys/devices/cpu_atom/cpus" } }) |k| {
        if (readFile(k[1], &buf)) |t| {
            var l: std.ArrayList(Value) = .empty;
            for (try parseCpuList(x.a, t)) |i| try l.append(x.a, sysinfo.intValue(i));
            try kinds.put(k[0], try value.newList(x.a, l.items));
        }
    }
    if (kinds.len() > 0) try d.sub("kinds", &kinds);
    var freq: std.ArrayList(Value) = .empty;
    for (0..ncores) |i| {
        var num: [16]u8 = undefined;
        const n = std.fmt.bufPrint(&num, "{d}", .{i}) catch unreachable;
        const khz = intFile(&.{ "/sys/devices/system/cpu/cpu", n, "/cpufreq/scaling_cur_freq" }) orelse {
            freq.clearRetainingCapacity();
            break;
        };
        try freq.append(x.a, sysinfo.intValue(@divTrunc(khz, 1000)));
    }
    if (freq.items.len > 0) try d.put("freq", try value.newList(x.a, freq.items)) else try x.miss("cpu.freq", "no cpufreq in /sys/devices/system/cpu");
    if (readFile("/proc/loadavg", &buf)) |t| {
        var w = std.mem.tokenizeScalar(u8, t, ' ');
        var l: [3]Value = undefined;
        var n: usize = 0;
        while (n < 3) : (n += 1) l[n] = .{ .double = std.fmt.parseFloat(f64, w.next() orelse break) catch break };
        if (n == 3) try d.put("load", try value.newList(x.a, &l));
    }
    try x.out.sub("cpu", &d);
}

fn memPart(x: *Ctx) Error!void {
    var buf: [8192]u8 = undefined;
    const t = readFile("/proc/meminfo", &buf) orelse return x.miss("mem", "no /proc/meminfo");
    const m = parseMeminfo(t);
    var d: Dict = .init(x.a);
    try d.int("total", m.total);
    try d.int("used", m.used);
    try d.int("avail", m.avail);
    try d.int("cached", m.cached);
    try d.int("swap_total", m.swap_total);
    try d.int("swap_used", m.swap_used);
    try x.out.sub("mem", &d);
}

// ---- procs ----

const cols = [_][]const u8{ "pid", "ppid", "name", "user", "state", "cpu_ns", "rss", "vsz", "threads", "nice", "start", "cgroup", "cmd" };

/// The rows of the table, and the PID and the cgroup of each row for
/// os_extra and the GPU time.
const Procs = struct {
    rows: std.ArrayList(Value) = .empty,
    pids: std.ArrayList(i64) = .empty,
    cgroups: std.ArrayList([]const u8) = .empty,
};

fn readProcs(x: *Ctx, users: *Users) Error!Procs {
    const a = x.a;
    var out: Procs = .{};
    const r = linux.openat(linux.AT.FDCWD, "/proc", O_DIR, 0);
    if (!ok(r)) return out;
    const proc_fd: i32 = @intCast(r);
    defer _ = linux.close(proc_fd);
    const names = try listDir(a, "/proc", "");
    try x.charge(names.len);
    var row: [cols.len]Value = undefined;
    var buf: [4096]u8 = undefined;
    var path: [64]u8 = undefined;
    for (names) |pid_s| {
        if (!allDigits(pid_s)) continue;
        const pid = std.fmt.parseInt(i64, pid_s, 10) catch continue;
        const stat_text = readSmallAt(proc_fd, try pathZ(&path, pid_s, "/stat"), &buf) orelse continue;
        const st = parseStat(stat_text) orelse continue;
        @memset(&row, Value.empty);
        row[0] = sysinfo.intValue(pid);
        row[1] = sysinfo.intValue(st.ppid);
        row[2] = .{ .str = try a.dupe(u8, st.name) };
        row[4] = .{ .str = try a.dupe(u8, st.state) };
        row[5] = sysinfo.intValue(st.cpu_ns);
        row[6] = sysinfo.intValue(st.rss);
        row[7] = sysinfo.intValue(st.vsz);
        row[8] = sysinfo.intValue(st.threads);
        row[9] = sysinfo.intValue(st.nice);
        row[10] = sysinfo.intValue(st.start_ns);
        // The owner of /proc/PID is the real UID of the process.
        var sx: linux.Statx = undefined;
        if (ok(linux.statx(proc_fd, try pathZ(&path, pid_s, ""), 0, .{ .UID = true }, &sx))) {
            row[3] = .{ .str = try users.name(sx.uid) };
        }
        var cg: []const u8 = "";
        if (readSmallAt(proc_fd, try pathZ(&path, pid_s, "/cgroup"), &buf)) |t| {
            if (parseCgroupPath(t)) |p| cg = try a.dupe(u8, std.mem.trimEnd(u8, p, "\n"));
        }
        row[11] = .{ .str = cg };
        if (x.opts.isDetail(pid)) {
            const big = try a.alloc(u8, 1 << 16);
            if (readAt(proc_fd, try pathZ(&path, pid_s, "/cmdline"), big)) |t| {
                const s = try a.dupe(u8, std.mem.trimEnd(u8, t, "\x00"));
                std.mem.replaceScalar(u8, s, 0, ' ');
                row[12] = .{ .str = s };
            }
        }
        try out.rows.append(a, try value.newList(a, &row));
        try out.pids.append(a, pid);
        try out.cgroups.append(a, cg);
    }
    return out;
}

fn pathZ(out: []u8, pid: []const u8, rest: []const u8) Error![*:0]const u8 {
    return (joinZ(out, &.{ pid, rest }) orelse return error.OutOfMemory).ptr;
}

fn procsPart(x: *Ctx, p: Procs) Error!void {
    if (p.rows.items.len == 0) return x.miss("procs", "no process in /proc");
    var colv: [cols.len]Value = undefined;
    for (cols, &colv) |n, *v| v.* = .{ .str = n };
    var d: Dict = .init(x.a);
    try d.put("cols", try value.newList(x.a, &colv));
    try d.put("rows", try value.newList(x.a, p.rows.items));
    try x.out.sub("procs", &d);
}

// ---- disks, fs, net ----

fn disksPart(x: *Ctx) Error!void {
    const big = try x.a.alloc(u8, 1 << 18);
    const t = readFile("/proc/diskstats", big) orelse return x.miss("disks", "no /proc/diskstats");
    var d: Dict = .init(x.a);
    for (try parseDiskstats(x.a, t)) |k| {
        var e: Dict = .init(x.a);
        try e.int("read_b", k.read_b);
        try e.int("write_b", k.write_b);
        try e.int("read_ops", k.read_ops);
        try e.int("write_ops", k.write_ops);
        try e.int("busy_ns", k.busy_ns);
        try d.sub(k.name, &e);
    }
    try x.out.sub("disks", &d);
}

/// The file systems with no device of their own, which have no space to
/// show.
const virtual_fs = [_][]const u8{
    "proc",      "sysfs",           "cgroup",      "cgroup2",     "tmpfs",      "devtmpfs", "devpts",     "overlay",
    "squashfs",  "mqueue",          "debugfs",     "tracefs",     "securityfs", "pstore",   "bpf",        "configfs",
    "fusectl",   "hugetlbfs",       "autofs",      "binfmt_misc", "efivarfs",   "ramfs",    "rpc_pipefs", "nsfs",
    "selinuxfs", "fuse.gvfsd-fuse", "fuse.portal", "nfsd",
};

/// One mount of /proc/self/mountinfo: its point, type, and source.
pub const Mount = struct { point: []const u8, type: []const u8, dev: []const u8 };

/// The mounts of /proc/self/mountinfo with a file system that has space,
/// with the octal escapes (\040 for a space) undone.
pub fn parseMountinfo(a: Allocator, text: []const u8) Allocator.Error![]const Mount {
    var out: std.ArrayList(Mount) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const sep = std.mem.indexOf(u8, line, " - ") orelse continue;
        var w = std.mem.tokenizeScalar(u8, line[0..sep], ' ');
        var point: []const u8 = "";
        for (0..5) |_| point = w.next() orelse break;
        var r = std.mem.tokenizeScalar(u8, line[sep + 3 ..], ' ');
        const ty = r.next() orelse continue;
        const dev = r.next() orelse continue;
        var skip = false;
        for (virtual_fs) |v| if (std.mem.eql(u8, v, ty)) {
            skip = true;
        };
        if (skip or point.len == 0) continue;
        try out.append(a, .{ .point = try unescape(a, point), .type = ty, .dev = try unescape(a, dev) });
    }
    return out.items;
}

fn unescape(a: Allocator, s: []const u8) Allocator.Error![]const u8 {
    if (std.mem.indexOfScalar(u8, s, '\\') == null) return s;
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        if (s[i] == '\\' and i + 4 <= s.len) {
            if (std.fmt.parseInt(u8, s[i + 1 .. i + 4], 8)) |ch| {
                try out.append(a, ch);
                i += 3;
                continue;
            } else |_| {}
        }
        try out.append(a, s[i]);
    }
    return out.items;
}

pub const Statfs = extern struct {
    type: isize,
    bsize: isize,
    blocks: u64,
    bfree: u64,
    bavail: u64,
    files: u64,
    ffree: u64,
    fsid: [2]i32,
    namelen: isize,
    frsize: isize,
    flags: isize,
    spare: [4]isize,
};

/// The file systems of a disk of this computer: `statfs` answers at once.
const local_fs = [_][]const u8{
    "ext2",    "ext3", "ext4", "xfs",      "btrfs", "vfat", "msdos", "exfat", "f2fs",   "ntfs",    "ntfs3",
    "zfs",     "jfs",  "udf",  "bcachefs", "hfs",   "ufs",  "minix", "erofs", "nilfs2", "iso9660", "hfsplus",
    "fuseblk",
};

fn isLocal(ty: []const u8) bool {
    for (local_fs) |l| if (std.mem.eql(u8, l, ty)) return true;
    return false;
}

/// True when `statfs` of the mount `m` can wait for another computer or
/// program: it is no local file system, or its path goes through one.
pub fn mayWait(mounts: []const Mount, m: Mount) bool {
    if (!isLocal(m.type)) return true;
    for (mounts) |o| {
        if (isLocal(o.type) or o.point.len < 2 or !std.mem.startsWith(u8, m.point, o.point)) continue;
        if (m.point.len > o.point.len and m.point[o.point.len] == '/') return true;
    }
    return false;
}

/// The time for the answers of all mounts of `mayWait`, in ms.
const ask_ms = 500;

/// What the ask of a mount gave.
pub const Answer = union(enum) {
    room: Statfs,
    /// The call failed: the mount has no room to show, as before.
    failed,
    late,
    /// The call of an earlier sample still waits for this mount.
    waits,
    /// Each place has a call that still waits.
    no_place,
    no_thread,

    fn why(r: Answer) ?[]const u8 {
        return switch (r) {
            .room, .failed => null,
            .late => "no answer in 500 ms",
            .waits => "an earlier sample still waits for it",
            .no_place => "too many other mounts give no answer",
            .no_thread => "no thread for the call",
        };
    }
};

/// The call of `askAll`: statfs, or the one of a test.
pub const Call = *const fn (path: [*:0]const u8, sf: *Statfs) bool;

fn callStatfs(path: [*:0]const u8, sf: *Statfs) bool {
    return ok(linux.syscall2(.statfs, @intFromPtr(path), @intFromPtr(sf)));
}

/// A `statfs` in a thread of its own (ztcl#2680). The kernel holds the call
/// for as long as the server of a network drive is away, and nothing ends
/// it but the end of the program. So the sample waits for a time, and
/// leaves the thread. The place in `places` stays taken until the call ends:
/// the next sample starts no second thread for the same mount, and at most
/// `places.len` threads wait.
const Ask = struct {
    /// `free`: no use. `runs`: the thread asks, and a sample waits. `left`:
    /// the thread asks, and no sample waits. `done`: the sample reads the
    /// answer.
    const State = enum(u32) { free, taken, runs, left, done };

    state: std.atomic.Value(State) = .init(.free),
    path: [4096]u8 = undefined,
    len: usize = 0,
    call: Call = callStatfs,
    sf: Statfs = undefined,
    good: bool = false,

    var places: [16]Ask = @splat(.{});

    fn start(point: []const u8, call: Call) union(enum) { ask: *Ask, not: Answer } {
        for (&places) |*p| {
            if (p.state.load(.acquire) == .left and std.mem.eql(u8, p.path[0..p.len], point)) return .{ .not = .waits };
        }
        const p = for (&places) |*p| {
            if (p.state.cmpxchgStrong(.free, .taken, .acq_rel, .monotonic) == null) break p;
        } else return .{ .not = .no_place };
        if (joinZ(&p.path, &.{point}) == null) {
            p.give();
            return .{ .not = .failed };
        }
        p.len = point.len;
        p.call = call;
        p.state.store(.runs, .release);
        const th = std.Thread.spawn(.{ .stack_size = @import("sys.zig").small_stack }, run, .{p}) catch {
            p.give();
            return .{ .not = .no_thread };
        };
        th.detach();
        return .{ .ask = p };
    }

    fn run(p: *Ask) void {
        p.good = p.call(@ptrCast(&p.path), &p.sf);
        if (p.state.cmpxchgStrong(.runs, .done, .acq_rel, .acquire) != null) p.give();
    }

    /// Takes the answer when it is there, and gives the place back.
    fn take(p: *Ask) ?Answer {
        if (p.state.load(.acquire) != .done) return null;
        defer p.give();
        return if (p.good) .{ .room = p.sf } else .failed;
    }

    /// The end of the wait: the place is the one of the thread now, or the
    /// answer came at this moment.
    fn leave(p: *Ask) Answer {
        if (p.state.cmpxchgStrong(.runs, .left, .acq_rel, .acquire) == null) return .late;
        return p.take().?;
    }

    fn give(p: *Ask) void {
        p.state.store(.free, .release);
    }
};

/// Asks for the room of each path of `points`, for `ms` at most in all. A
/// place whose answer came goes to the next path, so the count of the paths
/// has no limit.
pub fn askAll(points: []const []const u8, answers: []Answer, ms: i64, call: Call) void {
    const Active = struct { ask: *Ask, i: usize };
    var active: [Ask.places.len]Active = undefined;
    var n: usize = 0;
    var next: usize = 0;
    const end = awakeMs() + ms;
    while (true) {
        while (next < points.len) : (next += 1) switch (Ask.start(points[next], call)) {
            .ask => |p| {
                active[n] = .{ .ask = p, .i = next };
                n += 1;
            },
            .not => |r| {
                // A place of this sample gets free later.
                if (r == .no_place and n > 0) break;
                answers[next] = r;
            },
        };
        const late = awakeMs() >= end;
        var k: usize = 0;
        while (k < n) {
            const x = active[k];
            answers[x.i] = x.ask.take() orelse if (late) x.ask.leave() else {
                k += 1;
                continue;
            };
            n -= 1;
            active[k] = active[n];
        }
        if (n == 0 and next == points.len) return;
        if (late) {
            for (answers[next..]) |*r| r.* = .no_place;
            return;
        }
        const pause: linux.timespec = .{ .sec = 0, .nsec = 200_000 };
        _ = linux.nanosleep(&pause, null);
    }
}

fn awakeMs() i64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(i64, ts.sec) * 1000 + @divFloor(ts.nsec, 1_000_000);
}

fn fsPart(x: *Ctx) Error!void {
    const big = try x.a.alloc(u8, 1 << 18);
    const t = readFile("/proc/self/mountinfo", big) orelse return x.miss("fs", "no /proc/self/mountinfo");
    var d: Dict = .init(x.a);
    const mounts = try parseMountinfo(x.a, t);
    var far: std.ArrayList([]const u8) = .empty;
    for (mounts) |m| if (mayWait(mounts, m)) try far.append(x.a, m.point);
    const answers = try x.a.alloc(Answer, far.items.len);
    askAll(far.items, answers, ask_ms, callStatfs);
    var at: usize = 0;
    for (mounts) |m| {
        var path: [4096]u8 = undefined;
        var sf: Statfs = undefined;
        if (at < far.items.len and far.items[at].ptr == m.point.ptr) {
            defer at += 1;
            if (answers[at].why()) |why| try x.miss(try std.fmt.allocPrint(x.a, "fs.{s}", .{m.point}), why);
            if (answers[at] != .room) continue;
            sf = answers[at].room;
        } else {
            const z = joinZ(&path, &.{m.point}) orelse continue;
            if (!callStatfs(z.ptr, &sf)) continue;
        }
        const unit: u64 = @intCast(if (sf.frsize > 0) sf.frsize else sf.bsize);
        if (sf.blocks == 0) continue;
        var e: Dict = .init(x.a);
        try e.int("size", sf.blocks * unit);
        try e.int("free", sf.bavail * unit);
        try e.text("type", m.type);
        try e.text("dev", m.dev);
        try d.sub(m.point, &e);
    }
    try x.out.sub("fs", &d);
}

fn netPart(x: *Ctx) Error!void {
    const big = try x.a.alloc(u8, 1 << 16);
    const t = readFile("/proc/net/dev", big) orelse return x.miss("net", "no /proc/net/dev");
    var d: Dict = .init(x.a);
    for (try parseNetdev(x.a, t)) |n| {
        var e: Dict = .init(x.a);
        try e.int("rx_b", n.rx_b);
        try e.int("tx_b", n.tx_b);
        try e.int("rx_pk", n.rx_pk);
        try e.int("tx_pk", n.tx_pk);
        try d.sub(n.name, &e);
    }
    try x.out.sub("net", &d);
}

// ---- gpus ----

fn gpusPart(x: *Ctx, pids: []const i64) Error!void {
    const a = x.a;
    const cards = try listDir(a, "/sys/class/drm", "card");
    var d: Dict = .init(a);
    var nvidia = false;
    // The GPU time of each process, by the PCI slot of the card.
    var use: std.StringArrayHashMapUnmanaged(std.AutoArrayHashMapUnmanaged(i64, [2]u64)) = .empty;
    if (x.opts.gpu) use = try gpuUse(x, pids);
    for (cards) |card| {
        if (!allDigits(card[4..])) continue;
        const base = "/sys/class/drm/";
        var buf: [4096]u8 = undefined;
        const vendor_id = std.mem.trim(u8, readParts(&.{ base, card, "/device/vendor" }, &buf) orelse "", " \n");
        const vendor = if (std.mem.eql(u8, vendor_id, "0x1002")) "amd" else if (std.mem.eql(u8, vendor_id, "0x8086")) "intel" else if (std.mem.eql(u8, vendor_id, "0x10de")) "nvidia" else "other";
        var did_buf: [64]u8 = undefined;
        const did = std.mem.trim(u8, readParts(&.{ base, card, "/device/device" }, &did_buf) orelse "", " \n");
        var driver: []const u8 = vendor;
        var pdev: []const u8 = "";
        if (readParts(&.{ base, card, "/device/uevent" }, &buf)) |t| {
            var lines = std.mem.splitScalar(u8, t, '\n');
            while (lines.next()) |line| {
                if (std.mem.startsWith(u8, line, "DRIVER=")) driver = try a.dupe(u8, line[7..]);
                if (std.mem.startsWith(u8, line, "PCI_SLOT_NAME=")) pdev = try a.dupe(u8, line[14..]);
            }
        }
        var g: Dict = .init(a);
        var name_buf: [256]u8 = undefined;
        const product = std.mem.trim(u8, readParts(&.{ base, card, "/device/product_name" }, &name_buf) orelse "", " \n");
        if (product.len > 0) try g.text("name", product) else try g.put("name", .{ .str = try std.fmt.allocPrint(a, "{s} {s}", .{ driver, did }) });
        try g.text("vendor", vendor);
        if (std.mem.eql(u8, vendor, "nvidia")) {
            nvidia = true;
            try g.text("reason", "NVML needs ztcl#1416");
            try d.sub(card, &g);
            continue;
        }
        if (intFile(&.{ base, card, "/device/gpu_busy_percent" })) |v| try g.int("busy_pct", v);
        if (intFile(&.{ base, card, "/device/mem_info_vram_used" })) |v| try g.int("mem_used", v);
        if (intFile(&.{ base, card, "/device/mem_info_vram_total" })) |v| try g.int("mem_total", v);
        var hw_path: [256]u8 = undefined;
        const hw_dir = joinZ(&hw_path, &.{ base, card, "/device/hwmon" }) orelse continue;
        const hws = try listDir(a, hw_dir, "hwmon");
        if (hws.len > 0) {
            if (intFile(&.{ hw_dir, "/", hws[0], "/temp1_input" })) |v| try g.int("temp_mc", v);
            if (intFile(&.{ hw_dir, "/", hws[0], "/power1_average" }) orelse intFile(&.{ hw_dir, "/", hws[0], "/power1_input" })) |v| try g.int("power_mw", @divTrunc(v, 1000));
        }
        if (x.opts.gpu) {
            var p: Dict = .init(a);
            if (use.get(pdev)) |m| {
                var it = m.iterator();
                while (it.next()) |e| {
                    var u: Dict = .init(a);
                    try u.int("busy_ns", e.value_ptr[0]);
                    try u.int("mem", e.value_ptr[1]);
                    var key: [24]u8 = undefined;
                    try p.sub(std.fmt.bufPrint(&key, "{d}", .{e.key_ptr.*}) catch unreachable, &u);
                }
            }
            try g.sub("procs", &p);
        }
        try d.sub(card, &g);
    }
    if (d.len() == 0) return x.miss("gpus", "no card in /sys/class/drm");
    if (nvidia) try x.miss("gpus.nvidia", "NVML needs ztcl#1416");
    try x.out.sub("gpus", &d);
}

/// The GPU time and memory of each process, by the PCI slot of the card,
/// from the DRM fdinfo of its open files. A client that two files share
/// counts once.
fn gpuUse(x: *Ctx, pids: []const i64) Error!std.StringArrayHashMapUnmanaged(std.AutoArrayHashMapUnmanaged(i64, [2]u64)) {
    const a = x.a;
    var out: std.StringArrayHashMapUnmanaged(std.AutoArrayHashMapUnmanaged(i64, [2]u64)) = .empty;
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    var buf: [4096]u8 = undefined;
    for (pids) |pid| {
        var dir: [64]u8 = undefined;
        const fd_dir = std.fmt.bufPrintSentinel(&dir, "/proc/{d}/fd", .{pid}, 0) catch continue;
        const fds = try listDir(a, fd_dir, "");
        for (fds) |fd| {
            var link: [64]u8 = undefined;
            const lz = joinZ(&link, &.{ fd_dir, "/", fd }) orelse continue;
            var target: [256]u8 = undefined;
            const n = linux.readlinkat(linux.AT.FDCWD, lz, &target, target.len);
            if (!ok(n) or !std.mem.startsWith(u8, target[0..n], "/dev/dri/")) continue;
            var info: [64]u8 = undefined;
            const iz = std.fmt.bufPrintSentinel(&info, "/proc/{d}/fdinfo/{s}", .{ pid, fd }, 0) catch continue;
            const t = readFile(iz, &buf) orelse continue;
            const f = parseFdinfo(t) orelse continue;
            const id = try std.fmt.allocPrint(a, "{s}/{s}/{s}", .{ f.driver, f.pdev, f.client });
            if ((try seen.getOrPut(a, id)).found_existing) continue;
            const card = try out.getOrPut(a, try a.dupe(u8, f.pdev));
            if (!card.found_existing) card.value_ptr.* = .empty;
            const p = try card.value_ptr.getOrPut(a, pid);
            if (!p.found_existing) p.value_ptr.* = .{ 0, 0 };
            p.value_ptr[0] += f.busy_ns;
            p.value_ptr[1] += f.mem;
        }
    }
    return out;
}

// ---- sensors, power ----

fn sensorsPart(x: *Ctx) Error!void {
    const a = x.a;
    var d: Dict = .init(a);
    var chips: std.ArrayList([]const u8) = .empty;
    for (try listDir(a, "/sys/class/hwmon", "hwmon")) |hw| {
        var dir_buf: [128]u8 = undefined;
        const dir = joinZ(&dir_buf, &.{ "/sys/class/hwmon/", hw }) orelse continue;
        var nb: [64]u8 = undefined;
        var chip: []const u8 = std.mem.trim(u8, readParts(&.{ dir, "/name" }, &nb) orelse hw, " \n");
        for (chips.items) |c| if (std.mem.eql(u8, c, chip)) {
            chip = try std.fmt.allocPrint(a, "{s}-{s}", .{ chip, hw });
            break;
        };
        chip = try a.dupe(u8, chip);
        try chips.append(a, chip);
        const files = try listDir(a, dir, "");
        for (files) |f| {
            const kind: []const u8 = if (std.mem.startsWith(u8, f, "temp")) "temp" else if (std.mem.startsWith(u8, f, "fan")) "fan" else if (std.mem.startsWith(u8, f, "power")) "power" else continue;
            const us = std.mem.indexOfScalar(u8, f, '_') orelse continue;
            const which = f[us + 1 ..];
            if (!allDigits(f[kind.len..us])) continue;
            const is_power = std.mem.eql(u8, kind, "power");
            if (!std.mem.eql(u8, which, "input") and !(is_power and std.mem.eql(u8, which, "average"))) continue;
            // A power sensor with an average shows the average.
            if (is_power and std.mem.eql(u8, which, "input") and exists(&.{ dir, "/", f[0..us], "_average" })) continue;
            const v = intFile(&.{ dir, "/", f }) orelse continue;
            var e: Dict = .init(a);
            try e.text("kind", kind);
            if (is_power) {
                try e.int("value", @divTrunc(v, 1000));
                try e.text("unit", "mW");
            } else {
                try e.int("value", v);
                try e.text("unit", if (std.mem.eql(u8, kind, "temp")) "mC" else "rpm");
            }
            var lb: [128]u8 = undefined;
            if (readParts(&.{ dir, "/", f[0..us], "_label" }, &lb)) |l| {
                try e.text("label", std.mem.trim(u8, l, " \n"));
            } else {
                try e.put("label", .{ .str = try std.fmt.allocPrint(a, "{s} {s}", .{ chip, f[0..us] }) });
            }
            try d.sub(try std.fmt.allocPrint(a, "{s}-{s}", .{ chip, f[0..us] }), &e);
        }
    }
    for (try listDir(a, "/sys/class/thermal", "thermal_zone")) |z| {
        const v = intFile(&.{ "/sys/class/thermal/", z, "/temp" }) orelse continue;
        var e: Dict = .init(a);
        try e.text("kind", "temp");
        try e.int("value", v);
        try e.text("unit", "mC");
        var tb: [64]u8 = undefined;
        try e.text("label", std.mem.trim(u8, readParts(&.{ "/sys/class/thermal/", z, "/type" }, &tb) orelse z, " \n"));
        try d.sub(z, &e);
    }
    if (d.len() == 0) return x.miss("sensors", "no hwmon chip or thermal zone in /sys/class");
    try x.out.sub("sensors", &d);
}

fn powerPart(x: *Ctx) Error!void {
    const a = x.a;
    var d: Dict = .init(a);
    var buf: [64]u8 = undefined;
    // The battery of the system: a supply of the type Battery that is not
    // the battery of a device, such as a mouse.
    const base = "/sys/class/power_supply/";
    for (try listDir(a, base, "")) |s| {
        const ty = std.mem.trim(u8, readParts(&.{ base, s, "/type" }, &buf) orelse "", " \n");
        if (!std.mem.eql(u8, ty, "Battery")) continue;
        var sb: [64]u8 = undefined;
        if (std.mem.eql(u8, std.mem.trim(u8, readParts(&.{ base, s, "/scope" }, &sb) orelse "", " \n"), "Device")) continue;
        var b: Dict = .init(a);
        if (intFile(&.{ base, s, "/capacity" })) |v| try b.int("pct", v);
        if (readParts(&.{ base, s, "/status" }, &buf)) |t| {
            // "Not charging" of the kernel is "not charging", as on macOS.
            try b.text("state", try std.ascii.allocLowerString(a, std.mem.trim(u8, t, " \n")));
        }
        if (intFile(&.{ base, s, "/power_now" })) |pw| {
            try b.int("power_mw", @divTrunc(pw, 1000));
        } else if (intFile(&.{ base, s, "/current_now" })) |ua| {
            if (intFile(&.{ base, s, "/voltage_now" })) |uv| try b.int("power_mw", @divTrunc(ua * uv, 1_000_000_000));
        }
        try d.sub("battery", &b);
        break;
    }
    if (d.len() == 0) try x.miss("power.battery", "no battery in /sys/class/power_supply");
    // RAPL: each zone with energy_uj. Since Linux 5.10 only root reads it,
    // unless a udev rule gives a group read access.
    var energy: Dict = .init(a);
    var denied = false;
    const pc = "/sys/class/powercap/";
    for (try listDir(a, pc, "intel-rapl:")) |z| {
        var path: [128]u8 = undefined;
        const ez = joinZ(&path, &.{ pc, z, "/energy_uj" }) orelse continue;
        var eb: [64]u8 = undefined;
        const uj = switch (readCheck(ez, &eb)) {
            .text => |t| intOf(t) orelse continue,
            .denied => {
                denied = true;
                continue;
            },
            .absent => continue,
        };
        var nb: [64]u8 = undefined;
        var name: []const u8 = std.mem.trim(u8, readParts(&.{ pc, z, "/name" }, &nb) orelse "", " \n");
        if (name.len == 0 or energy.items.items.len > 0 and hasKey(&energy, name)) name = z;
        var e: Dict = .init(a);
        try e.int("uj", uj);
        if (intFile(&.{ pc, z, "/max_energy_range_uj" })) |m| try e.int("max_uj", m);
        try energy.sub(name, &e);
    }
    if (energy.len() > 0) {
        try d.sub("energy", &energy);
    } else if (denied) {
        try x.miss("power.energy", "energy_uj needs read access: root, or a udev rule for a group");
    } else {
        try x.miss("power.energy", "no RAPL counter in /sys/class/powercap");
    }
    if (d.len() == 0) return x.miss("power", "no battery and no RAPL counter in /sys/class");
    try x.out.sub("power", &d);
}

fn hasKey(d: *const Dict, k: []const u8) bool {
    var i: usize = 0;
    while (i < d.items.items.len) : (i += 2) {
        if (d.items.items[i] == .str and std.mem.eql(u8, d.items.items[i].str, k)) return true;
    }
    return false;
}

// ---- os_extra: PSI and the cgroup tree ----

fn extraPart(x: *Ctx, p: Procs) Error!void {
    const a = x.a;
    var l: Dict = .init(a);
    var buf: [1024]u8 = undefined;
    var psi: Dict = .init(a);
    inline for (.{ "cpu", "memory", "io" }) |k| {
        if (readFile("/proc/pressure/" ++ k, &buf)) |t| try psi.put(k, try psiDict(a, t));
    }
    if (psi.len() > 0) try l.sub("psi", &psi) else try x.miss("os_extra.psi", "no /proc/pressure: the kernel has no PSI");
    var root: []const u8 = "";
    for ([_][]const u8{ "/sys/fs/cgroup", "/sys/fs/cgroup/unified" }) |r| {
        if (exists(&.{ r, "/cgroup.controllers" })) {
            root = r;
            break;
        }
    }
    if (root.len == 0) {
        try x.miss("os_extra.cgroups", "no cgroup v2 tree in /sys/fs/cgroup");
        try x.miss("os_extra.units", "the units come from the cgroup v2 tree, and it is not there");
    } else {
        const states = try unitStates(x, bus.system_address);
        try cgroupsPart(x, root, p, &l, states);
    }
    var d: Dict = .init(a);
    try d.sub("linux", &l);
    try x.out.sub("os_extra", &d);
}

/// Each cgroup that has a process, and each parent of one: its CPU time,
/// memory, disk I/O, and count of processes, and the systemd units.
fn cgroupsPart(x: *Ctx, root: []const u8, p: Procs, l: *Dict, states: ?UnitStates) Error!void {
    const a = x.a;
    var count: std.StringArrayHashMapUnmanaged(i64) = .empty;
    for (p.cgroups.items) |path| {
        if (path.len == 0) continue;
        var q = path;
        while (true) {
            const e = try count.getOrPut(a, q);
            if (!e.found_existing) e.value_ptr.* = 0;
            e.value_ptr.* += 1;
            if (std.mem.eql(u8, q, "/")) break;
            const cut = std.mem.lastIndexOfScalar(u8, q, '/') orelse break;
            q = if (cut == 0) "/" else q[0..cut];
        }
    }
    const S = struct {
        pub fn lessThan(ctx: @This(), i: usize, j: usize) bool {
            return std.mem.lessThan(u8, ctx.keys[i], ctx.keys[j]);
        }
        keys: []const []const u8,
    };
    count.sort(S{ .keys = count.keys() });
    try x.charge(count.count());
    var cgroups: Dict = .init(a);
    var units: Dict = .init(a);
    var buf: [4096]u8 = undefined;
    for (count.keys(), count.values()) |path, n| {
        const dir: []const u8 = if (std.mem.eql(u8, path, "/")) root else try std.fmt.allocPrint(a, "{s}{s}", .{ root, path });
        var e: Dict = .init(a);
        var cpu_ns: ?i64 = null;
        var mem: ?i64 = null;
        if (readParts(&.{ dir, "/cpu.stat" }, &buf)) |t| {
            var lines = std.mem.splitScalar(u8, t, '\n');
            while (lines.next()) |line| {
                if (std.mem.startsWith(u8, line, "usage_usec ")) {
                    if (std.fmt.parseInt(i64, line[11..], 10)) |us| cpu_ns = us * 1000 else |_| {}
                }
            }
        }
        if (cpu_ns) |v| try e.int("cpu_ns", v);
        mem = intFile(&.{ dir, "/memory.current" });
        if (mem) |v| try e.int("mem", v);
        if (readParts(&.{ dir, "/io.stat" }, &buf)) |t| {
            var r: u64 = 0;
            var w: u64 = 0;
            var it = std.mem.tokenizeAny(u8, t, " \n");
            while (it.next()) |f| {
                if (std.mem.startsWith(u8, f, "rbytes=")) r += std.fmt.parseInt(u64, f[7..], 10) catch 0;
                if (std.mem.startsWith(u8, f, "wbytes=")) w += std.fmt.parseInt(u64, f[7..], 10) catch 0;
            }
            try e.int("io_r", r);
            try e.int("io_w", w);
        }
        try e.int("procs", n);
        if (unitOf(path)) |u| {
            try e.text("unit", u);
            var ud: Dict = .init(a);
            if (cpu_ns) |v| try ud.int("cpu_ns", v);
            if (mem) |v| try ud.int("mem", v);
            try ud.int("procs", n);
            if (states) |st| if (st.getPtr(u)) |se| {
                try putState(&ud, se.state);
                se.seen = true;
            };
            try units.sub(u, &ud);
        }
        if (containerOf(path)) |id| try e.text("container", id);
        try cgroups.sub(path, &e);
    }
    try l.sub("cgroups", &cgroups);
    // The units with no process, such as a failed or an inactive one,
    // in the order of their names.
    if (states) |st| {
        const S2 = struct {
            pub fn lessThan(ctx: @This(), i: usize, j: usize) bool {
                return std.mem.lessThan(u8, ctx.keys[i], ctx.keys[j]);
            }
            keys: []const []const u8,
        };
        var rest = try st.clone(a);
        rest.sort(S2{ .keys = rest.keys() });
        for (rest.keys(), rest.values()) |name, e| {
            if (e.seen) continue;
            var ud: Dict = .init(a);
            try putState(&ud, e.state);
            try units.sub(name, &ud);
        }
    }
    try l.sub("units", &units);
}

const bus = @import("dbus_linux.zig");

/// The time limit of `ListUnits`, in ms.
pub const units_timeout = 2000;

/// The states of a unit: the load state, the active state, and the sub
/// state of systemd.
pub const UnitState = [3][]const u8;
const UnitEntry = struct { state: UnitState, seen: bool = false };
pub const UnitStates = std.StringArrayHashMapUnmanaged(UnitEntry);

fn putState(d: *Dict, st: UnitState) !void {
    try d.text("load", st[0]);
    try d.text("active", st[1]);
    try d.text("sub", st[2]);
}

/// The states of the units of the systemd of the bus at `address`, or
/// null with the reason in `missing`.
pub fn unitStates(x: *Ctx, address: []const u8) Error!?UnitStates {
    const it = x.it;
    const a = x.a;
    // The error of the bus goes to `missing`, and the result of the
    // interpreter stays as it was.
    const keep = it.result;
    defer it.result = keep;
    var c = bus.connect(it, address, bus.deadlineIn(units_timeout)) catch |e| switch (e) {
        error.TclError => {
            try x.miss("units.state", "no D-Bus system bus: the state of a unit comes from systemd over D-Bus");
            return null;
        },
        else => return e,
    };
    defer c.close(a);
    const reply = bus.call(it, &c, .{
        .dest = "org.freedesktop.systemd1",
        .path = "/org/freedesktop/systemd1",
        .interface = "org.freedesktop.systemd1.Manager",
        .member = "ListUnits",
    }, &.{}) catch |e| switch (e) {
        error.TclError => {
            try x.miss("units.state", try a.dupe(u8, it.str(it.result) catch "ListUnits of systemd failed"));
            return null;
        },
        else => return e,
    };
    if (reply.kind == .err) {
        try x.miss("units.state", if (bus.noService(&reply)) "no systemd on the D-Bus system bus" else try std.fmt.allocPrint(a, "ListUnits of systemd failed: {s}", .{reply.error_name}));
        return null;
    }
    if (!std.mem.startsWith(u8, reply.signature, "a(sssss")) {
        try x.miss("units.state", "ListUnits of systemd gave another signature");
        return null;
    }
    var out: UnitStates = .empty;
    const body = try it.list(try bus.bodyList(it, &reply));
    const rows = try it.list(body[0]);
    try x.charge(rows.len);
    for (rows) |row| {
        // (name, description, load, active, sub, ...)
        const f = try it.list(row);
        if (f.len < 5) continue;
        try out.put(a, try it.str(f[0]), .{ .state = .{ try it.str(f[2]), try it.str(f[3]), try it.str(f[4]) } });
    }
    return out;
}
