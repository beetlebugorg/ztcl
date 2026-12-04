//! The Linux backend of `ztcl::sysinfo` (ztcl#1413). Each number comes
//! from a file of `/proc` or `/sys`, read with system calls in Zig, with
//! no helper program and no root:
//!
//!   host, uptime   uname, /proc/cpuinfo (the model), /proc/uptime,
//!                  /etc/passwd for the names of the users
//!   cpu            /proc/stat (ticks of AT_CLKTCK for each core),
//!                  /proc/loadavg, cpufreq of each core, and for the kinds
//!                  of cores /sys/devices/cpu_core and cpu_atom (Intel) or
//!                  the cpu_capacity of each core (Arm)
//!   mem            /proc/meminfo
//!   procs          /proc/PID/stat of each process; the owner of
//!                  /proc/PID (statx); /proc/PID/io for the processes of
//!                  the user; /proc/PID/cmdline for `-detail`
//!   disks          /proc/diskstats, for each disk of /sys/block other
//!                  than loop and ram devices
//!   fs             /proc/self/mountinfo and statfs, for each file
//!                  system on a block device
//!   net            /proc/net/dev, for each interface that is up
//!   sensors        /sys/class/hwmon: temp*, fan*, and power* inputs
//!   power          /sys/class/power_supply (the battery) and
//!                  /sys/class/powercap (the RAPL energy counters)
//!   os_extra       /proc/pressure: the stall time of the CPU, the memory,
//!                  and the I/O (PSI), in ns
//!
//! A process reads with one open, one read, and one close of its `stat`
//! file, and one statx of its folder for its owner. A file of a process
//! that ended between the list and the read is skipped. The CPU time is
//! in ticks of AT_CLKTCK (100 a second), and the backend gives ns. The
//! state is the letter of `stat`, with `D` (a wait on the disk) kept and
//! the rare letters folded into `S`, `I`, `T`, and `Z`.
//!
//! The GPUs (ztcl#1416) and the units of systemd (ztcl#1417) have their
//! own issues, so they are in `missing`. The RAPL counters need root on
//! a kernel after 5.10, and `missing` says so.
//!
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const sysinfo = @import("sysinfo.zig");
const value = @import("value.zig");
const interp = @import("interp.zig");
const Value = value.Value;
const Error = interp.Error;
const Ctx = sysinfo.Ctx;
const Dict = sysinfo.Dict;
const Allocator = std.mem.Allocator;
const L = std.os.linux;

const cols = [_][]const u8{ "pid", "ppid", "name", "user", "state", "cpu_ns", "rss", "vsz", "threads", "nice", "start", "energy_nj", "read_b", "write_b", "cmd" };

pub fn fill(x: *Ctx) Error!void {
    if (x.want(.host)) try hostPart(x);
    if (x.want(.uptime)) {
        if (uptimeSec()) |s| try x.out.int("uptime", s) else try x.miss("uptime", "/proc/uptime cannot be read");
    }
    if (x.want(.cpu)) try cpuPart(x);
    if (x.want(.mem)) try memPart(x);
    if (x.want(.procs)) try procsPart(x);
    if (x.want(.disks)) try disksPart(x);
    if (x.want(.fs)) try fsPart(x);
    if (x.want(.net)) try netPart(x);
    if (x.want(.gpus)) try x.miss("gpus", "the GPUs of Linux are not read yet: ztcl#1416");
    if (x.want(.sensors)) try sensorsPart(x);
    if (x.want(.power)) try powerPart(x);
    if (x.want(.os_extra)) try extraPart(x);
}

// ---- files ----

const no_fd: i32 = -1;

fn ok(rc: usize) bool {
    return L.errno(rc) == .SUCCESS;
}

/// Opens `path` under the folder `dir` (`L.AT.FDCWD` for a full path).
fn open(dir: i32, path: [*:0]const u8, folder: bool) ?i32 {
    const rc = L.openat(dir, path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true, .DIRECTORY = folder }, 0);
    if (!ok(rc)) return null;
    return @intCast(rc);
}

fn close(fd: i32) void {
    _ = L.close(fd);
}

/// The bytes of an open file, up to the size of `buf`.
fn readFd(fd: i32, buf: []u8) ?[]u8 {
    var n: usize = 0;
    while (n < buf.len) {
        const r = L.read(fd, buf[n..].ptr, buf.len - n);
        if (!ok(r)) return if (n > 0) buf[0..n] else null;
        if (r == 0) break;
        n += r;
    }
    return buf[0..n];
}

/// The bytes of a file, up to the size of `buf`, or null when it cannot
/// be opened or read.
fn readAt(dir: i32, path: [*:0]const u8, buf: []u8) ?[]u8 {
    const fd = open(dir, path, false) orelse return null;
    defer close(fd);
    return readFd(fd, buf);
}

/// A small file of /proc in one read: the kernel gives a file of one
/// page or less in one call, so a second read for its end is not
/// needed. Two system calls fewer for each file of each process.
fn readSmall(dir: i32, path: [*:0]const u8, buf: []u8) ?[]u8 {
    const fd = open(dir, path, false) orelse return null;
    defer close(fd);
    const r = L.read(fd, buf.ptr, buf.len);
    if (!ok(r)) return null;
    return buf[0..r];
}

fn readFile(path: [*:0]const u8, buf: []u8) ?[]u8 {
    return readAt(L.AT.FDCWD, path, buf);
}

/// A whole file in memory of `a`, for the files that can be large.
fn readAlloc(a: Allocator, path: [*:0]const u8, max: usize) Allocator.Error!?[]u8 {
    const fd = open(L.AT.FDCWD, path, false) orelse return null;
    defer close(fd);
    var out: std.ArrayList(u8) = .empty;
    var chunk: [16384]u8 = undefined;
    while (out.items.len < max) {
        const r = L.read(fd, &chunk, chunk.len);
        if (!ok(r)) return null;
        if (r == 0) break;
        try out.appendSlice(a, chunk[0..r]);
    }
    return out.items;
}

/// The first integer of a file, such as a value of /sys.
fn readInt(dir: i32, path: [*:0]const u8) ?i64 {
    var buf: [64]u8 = undefined;
    const s = readAt(dir, path, &buf) orelse return null;
    return std.fmt.parseInt(i64, std.mem.trim(u8, s, " \t\n"), 10) catch null;
}

/// The first line of a file, with no space at its ends.
fn readLine(dir: i32, path: [*:0]const u8, buf: []u8) ?[]const u8 {
    const s = readAt(dir, path, buf) orelse return null;
    const line = if (std.mem.indexOfScalar(u8, s, '\n')) |i| s[0..i] else s;
    return std.mem.trim(u8, line, " \t\r");
}

/// Calls `f(ctx, name)` for each entry of the folder `fd`, other than
/// `.` and `..`.
fn eachEntry(fd: i32, ctx: anytype, comptime f: anytype) Error!void {
    var buf: [16384]u8 align(8) = undefined;
    while (true) {
        const n = L.getdents64(fd, &buf, buf.len);
        if (!ok(n) or n == 0) return;
        var off: usize = 0;
        while (off < n) {
            const d: *align(1) const L.dirent64 = @ptrCast(&buf[off]);
            const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&buf[off + @offsetOf(L.dirent64, "name")])), 0);
            off += d.reclen;
            if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) continue;
            try f(ctx, name);
        }
    }
}

/// `name` as a C string in `buf`.
fn z(buf: []u8, comptime fmt: []const u8, args: anytype) [*:0]const u8 {
    return (std.fmt.bufPrintSentinel(buf, fmt, args, 0) catch return "").ptr;
}

fn fields(s: []const u8) std.mem.TokenIterator(u8, .any) {
    return std.mem.tokenizeAny(u8, s, " \t\n");
}

fn num(s: []const u8) u64 {
    return std.fmt.parseInt(u64, s, 10) catch 0;
}

fn clkTck() u64 {
    const t = L.getauxval(17); // AT_CLKTCK
    return if (t == 0) 100 else t;
}

fn pageSize() u64 {
    const p = L.getauxval(6); // AT_PAGESZ
    return if (p == 0) 4096 else p;
}

// ---- users ----

/// The names of the users from /etc/passwd, read once for each sample.
/// A user with no line gives its number.
const Users = struct {
    a: Allocator,
    map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty,
    loaded: bool = false,

    fn name(u: *Users, uid: u32) Allocator.Error![]const u8 {
        if (!u.loaded) try u.load();
        if (u.map.get(uid)) |n| return n;
        const n = try std.fmt.allocPrint(u.a, "{d}", .{uid});
        try u.map.put(u.a, uid, n);
        return n;
    }

    fn load(u: *Users) Allocator.Error!void {
        u.loaded = true;
        const text = (try readAlloc(u.a, "/etc/passwd", 4 << 20)) orelse return;
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |line| {
            var it = std.mem.splitScalar(u8, line, ':');
            const n = it.next() orelse continue;
            _ = it.next() orelse continue;
            const id = std.fmt.parseInt(u32, it.next() orelse continue, 10) catch continue;
            const r = try u.map.getOrPut(u.a, id);
            if (!r.found_existing) r.value_ptr.* = n;
        }
    }
};

// ---- host and uptime ----

fn hostPart(x: *Ctx) Error!void {
    var d: Dict = .init(x.a);
    var u: L.utsname = undefined;
    if (ok(L.uname(&u))) {
        try d.text("name", std.mem.sliceTo(&u.nodename, 0));
        try d.put("kernel", .{ .str = try std.fmt.allocPrint(x.a, "Linux {s}", .{std.mem.sliceTo(&u.release, 0)}) });
    }
    var buf: [8192]u8 = undefined;
    if (readFile("/proc/stat", &buf)) |s| try d.int("cores", coreCount(s));
    if (try modelName(x.a)) |m| try d.text("model", m) else try x.miss("host.model", "/proc/cpuinfo has no model name");
    var users: Users = .{ .a = x.a };
    try d.text("user", try users.name(L.getuid()));
    try x.out.sub("host", &d);
}

fn coreCount(stat: []const u8) usize {
    var n: usize = 0;
    var lines = std.mem.splitScalar(u8, stat, '\n');
    while (lines.next()) |line| {
        if (line.len > 3 and std.mem.startsWith(u8, line, "cpu") and std.ascii.isDigit(line[3])) n += 1;
    }
    return n;
}

/// The model of the CPU: `model name` on x86-64, else `Model` (a board
/// of Arm), or null.
fn modelName(a: Allocator) Allocator.Error!?[]const u8 {
    var buf: [16384]u8 = undefined;
    const s = readFile("/proc/cpuinfo", &buf) orelse return null;
    var lines = std.mem.splitScalar(u8, s, '\n');
    while (lines.next()) |line| {
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        const key = std.mem.trim(u8, line[0..colon], " \t");
        if (std.mem.eql(u8, key, "model name") or std.mem.eql(u8, key, "Model")) {
            return try a.dupe(u8, std.mem.trim(u8, line[colon + 1 ..], " \t"));
        }
    }
    return null;
}

fn uptimeSec() ?i64 {
    var buf: [128]u8 = undefined;
    const s = readFile("/proc/uptime", &buf) orelse return null;
    var it = fields(s);
    const first = it.next() orelse return null;
    const dot = std.mem.indexOfScalar(u8, first, '.') orelse first.len;
    return std.fmt.parseInt(i64, first[0..dot], 10) catch null;
}

// ---- cpu ----

/// The times of a `cpu` line of /proc/stat, in ns: user and nice are
/// `user`; system, irq, and softirq are `system`; steal is `other`. The
/// guest times are in `user` already.
fn cpuTimes(a: Allocator, line: []const u8, tick_ns: u64) Allocator.Error!Value {
    var it = fields(line);
    _ = it.next();
    var v: [8]u64 = @splat(0);
    for (&v) |*f| f.* = num(it.next() orelse break) *| tick_ns;
    var d: Dict = .init(a);
    try d.int("user", v[0] +| v[1]);
    try d.int("system", v[2] +| v[5] +| v[6]);
    try d.int("idle", v[3]);
    try d.int("iowait", v[4]);
    try d.int("other", v[7]);
    return d.done();
}

fn cpuPart(x: *Ctx) Error!void {
    var d: Dict = .init(x.a);
    const tick_ns = std.time.ns_per_s / clkTck();
    var buf: [65536]u8 = undefined;
    var count: usize = 0;
    if (readFile("/proc/stat", &buf)) |s| {
        var cores: std.ArrayList(Value) = .empty;
        var lines = std.mem.splitScalar(u8, s, '\n');
        while (lines.next()) |line| {
            if (!std.mem.startsWith(u8, line, "cpu")) continue;
            if (line.len > 3 and line[3] == ' ') {
                try d.put("total", try cpuTimes(x.a, line, tick_ns));
            } else if (line.len > 3 and std.ascii.isDigit(line[3])) {
                try cores.append(x.a, try cpuTimes(x.a, line, tick_ns));
            }
        }
        count = cores.items.len;
        try d.put("cores", try value.newList(x.a, cores.items));
    } else {
        try x.miss("cpu.total", "/proc/stat cannot be read");
    }
    try kindsOf(x, &d, count);
    // The clock of each core, in MHz.
    var freqs: std.ArrayList(Value) = .empty;
    var pb: [96]u8 = undefined;
    for (0..count) |i| {
        const khz = readInt(L.AT.FDCWD, z(&pb, "/sys/devices/system/cpu/cpu{d}/cpufreq/scaling_cur_freq", .{i})) orelse break;
        try freqs.append(x.a, sysinfo.intValue(@divTrunc(khz, 1000)));
    }
    if (count > 0 and freqs.items.len == count) {
        try d.put("freq", try value.newList(x.a, freqs.items));
    } else {
        try x.miss("cpu.freq", "the kernel gives no cpufreq for each core");
    }
    var lb: [128]u8 = undefined;
    if (readFile("/proc/loadavg", &lb)) |s| {
        var it = fields(s);
        var loads: [3]Value = undefined;
        for (&loads) |*l| l.* = .{ .double = std.fmt.parseFloat(f64, it.next() orelse "0") catch 0 };
        try d.put("load", try value.newList(x.a, &loads));
    }
    try x.out.sub("cpu", &d);
}

/// The performance cores and the efficiency cores: the CPU lists of
/// the hybrid PMUs of Intel, else the cores of the largest
/// `cpu_capacity` (Arm). A CPU with one kind of core has no `kinds`.
fn kindsOf(x: *Ctx, d: *Dict, count: usize) Error!void {
    var p: std.ArrayList(Value) = .empty;
    var e: std.ArrayList(Value) = .empty;
    var b1: [256]u8 = undefined;
    var b2: [256]u8 = undefined;
    if (readLine(L.AT.FDCWD, "/sys/devices/cpu_core/cpus", &b1)) |pl| {
        if (readLine(L.AT.FDCWD, "/sys/devices/cpu_atom/cpus", &b2)) |el| {
            try cpuList(x.a, pl, &p);
            try cpuList(x.a, el, &e);
        }
    } else if (count > 1 and count <= 4096) {
        const caps = try x.a.alloc(i64, count);
        var top: i64 = 0;
        var pb: [96]u8 = undefined;
        for (caps, 0..) |*c, i| {
            c.* = readInt(L.AT.FDCWD, z(&pb, "/sys/devices/system/cpu/cpu{d}/cpu_capacity", .{i})) orelse return;
            top = @max(top, c.*);
        }
        for (caps, 0..) |c, i| try (if (c == top) &p else &e).append(x.a, sysinfo.intValue(i));
    }
    if (p.items.len == 0 or e.items.len == 0) return;
    var k: Dict = .init(x.a);
    try k.put("p", try value.newList(x.a, p.items));
    try k.put("e", try value.newList(x.a, e.items));
    try d.sub("kinds", &k);
}

/// The numbers of a CPU list such as `0-7,16`.
fn cpuList(a: Allocator, s: []const u8, out: *std.ArrayList(Value)) Allocator.Error!void {
    var parts = std.mem.tokenizeScalar(u8, s, ',');
    while (parts.next()) |part| {
        const dash = std.mem.indexOfScalar(u8, part, '-');
        const lo = std.fmt.parseInt(u32, if (dash) |i| part[0..i] else part, 10) catch continue;
        const hi = if (dash) |i| std.fmt.parseInt(u32, part[i + 1 ..], 10) catch continue else lo;
        if (hi < lo or hi - lo > 4096) continue;
        var c = lo;
        while (c <= hi) : (c += 1) try out.append(a, sysinfo.intValue(c));
    }
}

// ---- memory ----

fn memPart(x: *Ctx) Error!void {
    var buf: [8192]u8 = undefined;
    const s = readFile("/proc/meminfo", &buf) orelse return x.miss("mem", "/proc/meminfo cannot be read");
    var total: ?u64 = null;
    var avail: ?u64 = null;
    var cached: ?u64 = null;
    var swap_total: ?u64 = null;
    var swap_free: ?u64 = null;
    var zswap: ?u64 = null;
    var lines = std.mem.splitScalar(u8, s, '\n');
    while (lines.next()) |line| {
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        const key = line[0..colon];
        var it = fields(line[colon + 1 ..]);
        const kb = num(it.next() orelse continue) *| 1024;
        const slot: *?u64 = if (std.mem.eql(u8, key, "MemTotal")) &total else if (std.mem.eql(u8, key, "MemAvailable")) &avail else if (std.mem.eql(u8, key, "Cached")) &cached else if (std.mem.eql(u8, key, "SwapTotal")) &swap_total else if (std.mem.eql(u8, key, "SwapFree")) &swap_free else if (std.mem.eql(u8, key, "Zswap")) &zswap else continue;
        slot.* = kb;
    }
    var d: Dict = .init(x.a);
    if (total) |t| {
        try d.int("total", t);
        // `used` is the memory that the kernel cannot give back at once.
        if (avail) |av| {
            try d.int("used", t -| av);
            try d.int("avail", @min(av, t));
        }
    }
    if (cached) |c| try d.int("cached", c);
    if (swap_total) |st| {
        try d.int("swap_total", st);
        try d.int("swap_used", st -| (swap_free orelse st));
    }
    if (zswap) |zs| try d.int("compressed", zs) else try x.miss("mem.compressed", "zswap is off");
    try x.out.sub("mem", &d);
}

// ---- processes ----

/// The letter of a state of `stat`, folded into the letters of the
/// table, with `D` kept.
fn stateOf(c: u8) []const u8 {
    return switch (c) {
        'R' => "R",
        'D' => "D",
        'I', 'P' => "I",
        'T', 't' => "T",
        'Z', 'X', 'x' => "Z",
        else => "S",
    };
}

/// The fields of a `stat` file of a process. `f[k]` is field k + 3 of
/// proc(5): 4 ppid, 14 utime, 15 stime, 19 nice, 20 threads, 22 start,
/// 23 vsize, 24 rss.
const Stat = struct { name: []const u8, state: u8, f: [22]u64 };

fn parseStat(s: []const u8) ?Stat {
    // The name is in parentheses, and it can hold a space or a `)`.
    const lp = std.mem.indexOfScalar(u8, s, '(') orelse return null;
    const rp = std.mem.lastIndexOfScalar(u8, s, ')') orelse return null;
    if (rp < lp or rp + 2 > s.len) return null;
    var out: Stat = .{ .name = s[lp + 1 .. rp], .state = '?', .f = @splat(0) };
    var it = fields(s[rp + 1 ..]);
    var k: usize = 0;
    while (it.next()) |w| : (k += 1) {
        if (k == 0) {
            out.state = w[0];
        } else if (k < out.f.len) {
            // A negative field (nice, the priority) parses as signed.
            out.f[k] = if (w[0] == '-') @bitCast(std.fmt.parseInt(i64, w, 10) catch 0) else num(w);
        } else break;
    }
    return out;
}

const Procs = struct {
    x: *Ctx,
    proc_fd: i32,
    users: Users,
    me: u32,
    tick_ns: u64,
    page: u64,
    rows: std.ArrayList(Value) = .empty,

    fn add(p: *Procs, name: []const u8) Error!void {
        if (name.len == 0 or !std.ascii.isDigit(name[0])) return;
        const pid = std.fmt.parseInt(i64, name, 10) catch return;
        const a = p.x.a;
        var pb: [48]u8 = undefined;
        var buf: [1024]u8 = undefined;
        const st = parseStat(readSmall(p.proc_fd, z(&pb, "{s}/stat", .{name}), &buf) orelse return) orelse return;
        const f = st.f;
        var row: [cols.len]Value = @splat(Value.empty);
        row[0] = sysinfo.intValue(pid);
        row[1] = sysinfo.intValue(f[1]);
        row[2] = .{ .str = try a.dupe(u8, st.name) };
        var stx: L.Statx = undefined;
        const uid: ?u32 = if (ok(L.statx(p.proc_fd, z(&pb, "{s}", .{name}), 0, .{ .UID = true }, &stx))) stx.uid else null;
        if (uid) |u| row[3] = .{ .str = try p.users.name(u) };
        row[4] = .{ .str = stateOf(st.state) };
        row[5] = sysinfo.intValue((f[11] +| f[12]) *| p.tick_ns);
        row[6] = sysinfo.intValue(f[21] *| p.page);
        row[7] = sysinfo.intValue(f[20]);
        row[8] = sysinfo.intValue(f[17]);
        row[9] = sysinfo.intValue(@as(i64, @bitCast(f[16])));
        row[10] = sysinfo.intValue(f[19] *| p.tick_ns);
        // The I/O of a process of another user needs root.
        if (uid != null and (uid.? == p.me or p.me == 0)) {
            var ib: [512]u8 = undefined;
            if (readSmall(p.proc_fd, z(&pb, "{s}/io", .{name}), &ib)) |io| {
                row[12] = sysinfo.intValue(ioField(io, "read_bytes"));
                row[13] = sysinfo.intValue(ioField(io, "write_bytes"));
            }
        }
        if (p.x.opts.isDetail(pid)) {
            if (try cmdLine(a, p.proc_fd, name)) |c| row[14] = .{ .str = c };
        }
        try p.rows.append(a, try value.newList(a, &row));
    }
};

fn ioField(io: []const u8, key: []const u8) u64 {
    var lines = std.mem.splitScalar(u8, io, '\n');
    while (lines.next()) |line| {
        if (line.len > key.len and std.mem.startsWith(u8, line, key) and line[key.len] == ':') {
            return num(std.mem.trim(u8, line[key.len + 1 ..], " "));
        }
    }
    return 0;
}

/// The command line of a process: its words, with a space between two.
fn cmdLine(a: Allocator, proc_fd: i32, name: []const u8) Allocator.Error!?[]const u8 {
    var pb: [48]u8 = undefined;
    const fd = open(proc_fd, z(&pb, "{s}/cmdline", .{name}), false) orelse return null;
    defer close(fd);
    var out: std.ArrayList(u8) = .empty;
    var chunk: [4096]u8 = undefined;
    while (out.items.len < 1 << 20) {
        const r = L.read(fd, &chunk, chunk.len);
        if (!ok(r) or r == 0) break;
        try out.appendSlice(a, chunk[0..r]);
    }
    const s = std.mem.trimEnd(u8, out.items, "\x00");
    if (s.len == 0) return null;
    for (@constCast(s)) |*c| {
        if (c.* == 0) c.* = ' ';
    }
    return s;
}

fn procsPart(x: *Ctx) Error!void {
    const proc_fd = open(L.AT.FDCWD, "/proc", true) orelse return x.miss("procs", "/proc cannot be read");
    defer close(proc_fd);
    var p: Procs = .{ .x = x, .proc_fd = proc_fd, .users = .{ .a = x.a }, .me = L.getuid(), .tick_ns = std.time.ns_per_s / clkTck(), .page = pageSize() };
    try p.rows.ensureTotalCapacity(x.a, 512);
    try eachEntry(proc_fd, &p, Procs.add);
    try x.charge(p.rows.items.len);
    var colv: [cols.len]Value = undefined;
    for (cols, &colv) |n, *v| v.* = .{ .str = n };
    var d: Dict = .init(x.a);
    try d.put("cols", try value.newList(x.a, &colv));
    try d.put("rows", try value.newList(x.a, p.rows.items));
    try x.out.sub("procs", &d);
    try x.miss("procs.energy_nj", "Linux counts no energy for each process");
    if (p.me != 0) try x.miss("procs.read_b", "Linux gives the I/O of a process of another user only to root");
}

// ---- disks ----

fn disksPart(x: *Ctx) Error!void {
    var buf: [65536]u8 = undefined;
    const s = readFile("/proc/diskstats", &buf) orelse return x.miss("disks", "/proc/diskstats cannot be read");
    var d: Dict = .init(x.a);
    var lines = std.mem.splitScalar(u8, s, '\n');
    var pb: [96]u8 = undefined;
    while (lines.next()) |line| {
        var it = fields(line);
        _ = it.next() orelse continue;
        _ = it.next() orelse continue;
        const name = it.next() orelse continue;
        // The whole disks, with no partition, loop, or RAM disk.
        if (std.mem.startsWith(u8, name, "loop") or std.mem.startsWith(u8, name, "ram")) continue;
        if (!ok(L.faccessat(L.AT.FDCWD, z(&pb, "/sys/block/{s}", .{name}), L.F_OK, 0))) continue;
        var v: [10]u64 = @splat(0);
        for (&v) |*f| f.* = num(it.next() orelse break);
        var m: Dict = .init(x.a);
        // A sector of /proc/diskstats is 512 bytes on each disk.
        try m.int("read_b", v[2] *| 512);
        try m.int("write_b", v[6] *| 512);
        try m.int("read_ops", v[0]);
        try m.int("write_ops", v[4]);
        try m.int("busy_ns", v[9] *| std.time.ns_per_ms);
        try d.sub(name, &m);
    }
    try x.out.sub("disks", &d);
}

// ---- file systems ----

const KStatfs = extern struct {
    kind: i64,
    bsize: i64,
    blocks: u64,
    bfree: u64,
    bavail: u64,
    files: u64,
    ffree: u64,
    fsid: [2]i32,
    namelen: i64,
    frsize: i64,
    flags: i64,
    spare: [4]i64,
};

/// A path of mountinfo with its octal escapes (`\040` for a space).
fn unescape(a: Allocator, s: []const u8) Allocator.Error![]u8 {
    var out = try a.alloc(u8, s.len);
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) : (n += 1) {
        if (s[i] == '\\' and i + 4 <= s.len) {
            if (std.fmt.parseInt(u8, s[i + 1 .. i + 4], 8)) |c| {
                out[n] = c;
                i += 4;
                continue;
            } else |_| {}
        }
        out[n] = s[i];
        i += 1;
    }
    return a.realloc(out, n);
}

fn fsPart(x: *Ctx) Error!void {
    const text = (try readAlloc(x.a, "/proc/self/mountinfo", 4 << 20)) orelse return x.miss("fs", "/proc/self/mountinfo cannot be read");
    var d: Dict = .init(x.a);
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        // ID PARENT MAJ:MIN ROOT POINT OPTIONS [TAGS] - TYPE SOURCE SUPER
        const sep = std.mem.indexOf(u8, line, " - ") orelse continue;
        var head = fields(line[0..sep]);
        _ = head.next();
        _ = head.next();
        _ = head.next();
        const root = head.next() orelse continue;
        const point_raw = head.next() orelse continue;
        var tail = fields(line[sep + 3 ..]);
        const kind = tail.next() orelse continue;
        const source = tail.next() orelse continue;
        // The file systems on a block device, and ZFS; a bind mount of
        // a folder shows the same device again.
        const block = std.mem.startsWith(u8, source, "/dev/");
        if (!block and !std.mem.eql(u8, kind, "zfs")) continue;
        if (!std.mem.eql(u8, root, "/") and !std.mem.eql(u8, kind, "btrfs")) continue;
        const point = try unescape(x.a, point_raw);
        const r = try seen.getOrPut(x.a, point);
        if (r.found_existing) continue;
        const pz = try x.a.dupeSentinel(u8, point, 0);
        var k: KStatfs = undefined;
        if (!ok(L.syscall2(.statfs, @intFromPtr(pz.ptr), @intFromPtr(&k)))) continue;
        const unit: u64 = @intCast(@max(if (k.frsize > 0) k.frsize else k.bsize, 0));
        var m: Dict = .init(x.a);
        try m.int("size", k.blocks *| unit);
        try m.int("free", k.bavail *| unit);
        try m.text("type", kind);
        try m.text("dev", if (block) source[5..] else source);
        try d.sub(point, &m);
    }
    try x.out.sub("fs", &d);
}

// ---- network ----

fn netPart(x: *Ctx) Error!void {
    var buf: [65536]u8 = undefined;
    const s = readFile("/proc/net/dev", &buf) orelse return x.miss("net", "/proc/net/dev cannot be read");
    var d: Dict = .init(x.a);
    var lines = std.mem.splitScalar(u8, s, '\n');
    var pb: [96]u8 = undefined;
    while (lines.next()) |line| {
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        const name = std.mem.trim(u8, line[0..colon], " ");
        if (name.len == 0 or name.len > 32) continue;
        // IFF_UP in the flags of the interface.
        var fb: [32]u8 = undefined;
        if (readLine(L.AT.FDCWD, z(&pb, "/sys/class/net/{s}/flags", .{name}), &fb)) |fl| {
            const flags = std.fmt.parseInt(u32, std.mem.trimStart(u8, fl, "0x"), 16) catch 1;
            if (flags & 1 == 0) continue;
        }
        var it = fields(line[colon + 1 ..]);
        var v: [10]u64 = @splat(0);
        for (&v) |*f| f.* = num(it.next() orelse break);
        var m: Dict = .init(x.a);
        try m.int("rx_b", v[0]);
        try m.int("tx_b", v[8]);
        try m.int("rx_pk", v[1]);
        try m.int("tx_pk", v[9]);
        try d.sub(name, &m);
    }
    try x.out.sub("net", &d);
}

// ---- sensors ----

const Hwmon = struct {
    x: *Ctx,
    dir: i32,
    chip: []const u8,
    out: *Dict,

    fn add(h: *Hwmon, name: []const u8) Error!void {
        const kind: []const u8, const unit: []const u8, const scale: i64 = if (std.mem.startsWith(u8, name, "temp") and std.mem.endsWith(u8, name, "_input"))
            .{ "temp", "mC", 1 }
        else if (std.mem.startsWith(u8, name, "fan") and std.mem.endsWith(u8, name, "_input"))
            .{ "fan", "rpm", 1 }
        else if (std.mem.startsWith(u8, name, "power") and (std.mem.endsWith(u8, name, "_input") or std.mem.endsWith(u8, name, "_average")))
            .{ "power", "mW", 1000 }
        else
            return;
        const base = name[0..std.mem.indexOfScalar(u8, name, '_').?];
        var pb: [96]u8 = undefined;
        const v = readInt(h.dir, z(&pb, "{s}", .{name})) orelse return;
        var lb: [96]u8 = undefined;
        const key = try std.fmt.allocPrint(h.x.a, "{s}/{s}", .{ h.chip, base });
        const label = readLine(h.dir, z(&pb, "{s}_label", .{base}), &lb) orelse key;
        var s: Dict = .init(h.x.a);
        try s.text("kind", kind);
        try s.int("value", @divTrunc(v, scale));
        try s.text("unit", unit);
        try s.text("label", label);
        try h.out.sub(key, &s);
    }
};

const HwmonList = struct {
    x: *Ctx,
    root: i32,
    out: *Dict,

    fn add(l: *HwmonList, name: []const u8) Error!void {
        var pb: [64]u8 = undefined;
        const dir = open(l.root, z(&pb, "{s}", .{name}), true) orelse return;
        defer close(dir);
        var nb: [64]u8 = undefined;
        const chip = try l.x.a.dupe(u8, readLine(dir, "name", &nb) orelse name);
        var h: Hwmon = .{ .x = l.x, .dir = dir, .chip = chip, .out = l.out };
        try eachEntry(dir, &h, Hwmon.add);
    }
};

fn sensorsPart(x: *Ctx) Error!void {
    var d: Dict = .init(x.a);
    if (open(L.AT.FDCWD, "/sys/class/hwmon", true)) |root| {
        defer close(root);
        var l: HwmonList = .{ .x = x, .root = root, .out = &d };
        try eachEntry(root, &l, HwmonList.add);
    }
    if (d.len() == 0) try x.miss("sensors", "/sys/class/hwmon has no sensor");
    try x.out.sub("sensors", &d);
}

// ---- power ----

const Supplies = struct {
    x: *Ctx,
    root: i32,
    battery: ?Value = null,

    fn add(s: *Supplies, name: []const u8) Error!void {
        if (s.battery != null) return;
        var pb: [64]u8 = undefined;
        const dir = open(s.root, z(&pb, "{s}", .{name}), true) orelse return;
        defer close(dir);
        var tb: [32]u8 = undefined;
        const kind = readLine(dir, "type", &tb) orelse return;
        if (!std.mem.eql(u8, kind, "Battery")) return;
        var b: Dict = .init(s.x.a);
        if (readInt(dir, "capacity")) |c| try b.int("pct", c);
        var sb: [32]u8 = undefined;
        if (readLine(dir, "status", &sb)) |st| {
            const low = try std.ascii.allocLowerString(s.x.a, st);
            try b.text("state", low);
        }
        if (readInt(dir, "power_now")) |uw| {
            try b.int("power_mw", @divTrunc(@as(i64, @intCast(@abs(uw))), 1000));
        } else if (readInt(dir, "current_now")) |ua| {
            const uv = readInt(dir, "voltage_now") orelse 0;
            try b.int("power_mw", @divTrunc(@as(i64, @intCast(@abs(ua))) * uv, 1_000_000_000));
        }
        s.battery = try b.done();
    }
};

const Zones = struct {
    x: *Ctx,
    root: i32,
    out: *Dict,
    refused: bool = false,

    fn add(zs: *Zones, name: []const u8) Error!void {
        // intel-rapl:0 is a package, intel-rapl:0:0 one of its parts.
        if (!std.mem.startsWith(u8, name, "intel-rapl:") and !std.mem.startsWith(u8, name, "amd-rapl:")) return;
        var pb: [96]u8 = undefined;
        const dir = open(zs.root, z(&pb, "{s}", .{name}), true) orelse return;
        defer close(dir);
        var nb: [64]u8 = undefined;
        var zname = try zs.x.a.dupe(u8, readLine(dir, "name", &nb) orelse name);
        // A part has the name of its package before its own.
        const first = std.mem.indexOfScalar(u8, name, ':').?;
        if (std.mem.indexOfScalarPos(u8, name, first + 1, ':')) |second| {
            var parent: [96]u8 = undefined;
            const pname = readLine(zs.root, z(&pb, "{s}/name", .{name[0..second]}), &parent) orelse name[0..second];
            zname = try std.fmt.allocPrint(zs.x.a, "{s}/{s}", .{ pname, zname });
        }
        const uj = readInt(dir, "energy_uj") orelse {
            zs.refused = true;
            return;
        };
        var m: Dict = .init(zs.x.a);
        try m.int("uj", uj);
        if (readInt(dir, "max_energy_range_uj")) |mx| try m.int("max_uj", mx);
        try zs.out.sub(zname, &m);
    }
};

fn powerPart(x: *Ctx) Error!void {
    var p: Dict = .init(x.a);
    if (open(L.AT.FDCWD, "/sys/class/power_supply", true)) |root| {
        defer close(root);
        var s: Supplies = .{ .x = x, .root = root };
        try eachEntry(root, &s, Supplies.add);
        if (s.battery) |b| try p.put("battery", b) else try x.miss("power.battery", "this machine has no battery");
    } else try x.miss("power.battery", "this machine has no battery");
    var e: Dict = .init(x.a);
    var refused = false;
    if (open(L.AT.FDCWD, "/sys/class/powercap", true)) |root| {
        defer close(root);
        var zs: Zones = .{ .x = x, .root = root, .out = &e };
        try eachEntry(root, &zs, Zones.add);
        refused = zs.refused;
    }
    if (e.len() > 0) {
        try p.sub("energy", &e);
    } else if (refused) {
        try x.miss("power.energy", "the RAPL energy counters need root");
    } else {
        try x.miss("power.energy", "the kernel has no RAPL energy counter");
    }
    try x.out.sub("power", &p);
}

// ---- os_extra ----

fn extraPart(x: *Ctx) Error!void {
    var lin: Dict = .init(x.a);
    var psi: Dict = .init(x.a);
    var buf: [512]u8 = undefined;
    var pb: [64]u8 = undefined;
    for ([_][]const u8{ "cpu", "memory", "io" }) |res| {
        const s = readFile(z(&pb, "/proc/pressure/{s}", .{res}), &buf) orelse continue;
        var r: Dict = .init(x.a);
        var lines = std.mem.splitScalar(u8, s, '\n');
        while (lines.next()) |line| {
            var it = fields(line);
            const which = it.next() orelse continue;
            while (it.next()) |w| {
                if (std.mem.startsWith(u8, w, "total=")) {
                    // The stall time in µs since the boot.
                    const key = try std.fmt.allocPrint(x.a, "{s}_ns", .{which});
                    try r.int(key, num(w[6..]) *| std.time.ns_per_us);
                }
            }
        }
        try psi.sub(res, &r);
    }
    if (psi.len() > 0) try lin.sub("pressure", &psi) else try x.miss("os_extra.linux.pressure", "the kernel has no PSI (/proc/pressure)");
    var d: Dict = .init(x.a);
    try d.sub("linux", &lin);
    try x.out.sub("os_extra", &d);
    try x.miss("os_extra.systemd", "the units of systemd are not read yet: ztcl#1417");
}

test "sysinfo linux: a stat line with a space and a parenthesis in the name" {
    const line = "4242 (a) b) S 1 4242 4242 0 -1 4194560 100 0 0 0 250 50 0 0 20 -5 3 0 1234 8192000 300 18446744073709551615";
    const st = parseStat(line).?;
    try std.testing.expectEqualStrings("a) b", st.name);
    try std.testing.expectEqual(@as(u8, 'S'), st.state);
    try std.testing.expectEqual(@as(u64, 1), st.f[1]);
    try std.testing.expectEqual(@as(u64, 250), st.f[11]);
    try std.testing.expectEqual(@as(u64, 50), st.f[12]);
    try std.testing.expectEqual(@as(i64, -5), @as(i64, @bitCast(st.f[16])));
    try std.testing.expectEqual(@as(u64, 3), st.f[17]);
    try std.testing.expectEqual(@as(u64, 1234), st.f[19]);
    try std.testing.expectEqual(@as(u64, 8192000), st.f[20]);
    try std.testing.expectEqual(@as(u64, 300), st.f[21]);
    try std.testing.expect(parseStat("no parenthesis") == null);
}

test "sysinfo linux: the small parsers" {
    const a = std.testing.allocator;
    try std.testing.expectEqualStrings("D", stateOf('D'));
    try std.testing.expectEqualStrings("I", stateOf('P'));
    try std.testing.expectEqualStrings("S", stateOf('W'));
    try std.testing.expectEqualStrings("Z", stateOf('X'));
    var l: std.ArrayList(Value) = .empty;
    defer l.deinit(a);
    try cpuList(a, "0-2,8,10-11", &l);
    try std.testing.expectEqual(@as(usize, 6), l.items.len);
    try std.testing.expectEqual(@as(i64, 8), l.items[3].int);
    const u = try unescape(a, "/mnt/a\\040b\\134c");
    defer a.free(u);
    try std.testing.expectEqualStrings("/mnt/a b\\c", u);
    try std.testing.expectEqual(@as(u64, 4096), ioField("rchar: 9\nread_bytes: 4096\nwrite_bytes: 8\n", "read_bytes"));
    try std.testing.expectEqual(@as(u64, 0), ioField("rchar: 9\n", "read_bytes"));
    try std.testing.expectEqual(@as(usize, 2), coreCount("cpu  1 2\ncpu0 1\ncpu1 1\nintr 5\n"));
}
