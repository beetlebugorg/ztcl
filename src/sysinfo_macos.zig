//! The macOS backend of `ztcl::sysinfo` (ztcl#1414). Each number comes
//! from a public interface of the system, with no root and no helper
//! program:
//!
//!   host, uptime   sysctl (kern.hostname, kern.osrelease, hw.logicalcpu,
//!                  machdep.cpu.brand_string, kern.boottime), getpwuid_r
//!   cpu            host_processor_info (ticks of 10 ms for each core),
//!                  hw.perflevel* for the P and E cores, getloadavg
//!   mem            host_statistics64 (HOST_VM_INFO64), vm.pagesize,
//!                  hw.memsize, vm.swapusage
//!   procs          proc_listallpids, proc_pidinfo (PROC_PIDTASKALLINFO;
//!                  for a process of another user PROC_PIDTBSDINFO or
//!                  PROC_PIDT_SHORTBSDINFO, and KERN_PROC_PID for its start),
//!                  proc_pid_rusage (energy and disk I/O), and
//!                  KERN_PROCARGS2 for the command line of `-detail`
//!   disks          IOKit: "Statistics" of each IOBlockStorageDriver
//!   fs             getfsstat: the local volumes that the Finder shows,
//!                  and the data volume
//!   net            sysctl NET_RT_IFLIST2: the 64-bit counters of each
//!                  interface that is up
//!   gpus           IOKit: "PerformanceStatistics" of each IOAccelerator;
//!                  with `-gpu`, "AppUsage" of each user client
//!   power, sensors IOKit: AppleSmartBattery
//!   os_extra       notify_get_state of com.apple.system.thermalpressurelevel
//!
//! The CPU time of a task is in ticks of the Mach clock, and the backend
//! scales it with mach_timebase_info (125/3 ns on Apple silicon). IOKit
//! and CoreFoundation load with dlopen at the first call, as in
//! `mac.zig`, so the build needs no SDK. A process of another user gives
//! its BSD facts and its start only; its other cells are empty, and
//! `missing` says so.
//! The temperatures of the chip are only in a private API, and the power
//! of each part needs root, so both are in `missing`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const sysinfo = @import("sysinfo.zig");
const value = @import("value.zig");
const interp = @import("interp/interp.zig");
const Ctx = sysinfo.Ctx;
const Dict = sysinfo.Dict;
const Value = value.Value;
const Error = interp.Error;
const Allocator = std.mem.Allocator;

const c = struct {
    extern "c" fn sysctlbyname(name: [*:0]const u8, oldp: ?*anyopaque, oldlenp: ?*usize, newp: ?*const anyopaque, newlen: usize) c_int;
    extern "c" fn sysctl(name: [*]const c_int, namelen: c_uint, oldp: ?*anyopaque, oldlenp: ?*usize, newp: ?*const anyopaque, newlen: usize) c_int;
    extern "c" fn mach_host_self() u32;
    extern "c" var mach_task_self_: u32;
    extern "c" fn host_processor_info(host: u32, flavor: c_int, count: *u32, info: *?[*]c_int, info_count: *u32) c_int;
    extern "c" fn host_statistics64(host: u32, flavor: c_int, info: *anyopaque, count: *u32) c_int;
    extern "c" fn vm_deallocate(task: u32, addr: usize, size: usize) c_int;
    extern "c" fn mach_timebase_info(info: *Timebase) c_int;
    extern "c" fn getloadavg(loads: *[3]f64, n: c_int) c_int;
    extern "c" fn getuid() u32;
    extern "c" fn getpwuid_r(uid: u32, pw: *Passwd, buf: [*]u8, size: usize, result: *?*Passwd) c_int;
    extern "c" fn proc_listallpids(buf: ?*anyopaque, size: c_int) c_int;
    extern "c" fn proc_pidinfo(pid: c_int, flavor: c_int, arg: u64, buf: ?*anyopaque, size: c_int) c_int;
    extern "c" fn proc_pid_rusage(pid: c_int, flavor: c_int, buf: *anyopaque) c_int;
    extern "c" fn if_indextoname(index: c_uint, name: [*]u8) ?[*:0]u8;
    extern "c" fn notify_register_check(name: [*:0]const u8, token: *c_int) u32;
    extern "c" fn notify_get_state(token: c_int, state: *u64) u32;
    const getfsstat = @extern(*const fn (buf: ?*anyopaque, size: c_int, mode: c_int) callconv(.c) c_int, .{
        .name = if (builtin.cpu.arch == .x86_64) "getfsstat$INODE64" else "getfsstat",
    });
    extern "c" fn dlopen(path: [*:0]const u8, mode: c_int) ?*anyopaque;
    extern "c" fn dlsym(handle: *anyopaque, name: [*:0]const u8) ?*anyopaque;
};

const Timebase = extern struct { numer: u32, denom: u32 };

/// The first field of `struct passwd`, and room for the others.
const Passwd = extern struct { name: ?[*:0]u8, rest: [64]u8 };

const BsdInfo = extern struct {
    flags: u32,
    status: u32,
    xstatus: u32,
    pid: u32,
    ppid: u32,
    uid: u32,
    gid: u32,
    ruid: u32,
    rgid: u32,
    svuid: u32,
    svgid: u32,
    rfu_1: u32,
    comm: [16]u8,
    name: [32]u8,
    nfiles: u32,
    pgid: u32,
    pjobc: u32,
    e_tdev: u32,
    e_tpgid: u32,
    nice: i32,
    start_sec: u64,
    start_usec: u64,
};

const TaskInfo = extern struct {
    virtual_size: u64,
    resident_size: u64,
    total_user: u64,
    total_system: u64,
    threads_user: u64,
    threads_system: u64,
    policy: i32,
    faults: i32,
    pageins: i32,
    cow_faults: i32,
    messages_sent: i32,
    messages_received: i32,
    syscalls_mach: i32,
    syscalls_unix: i32,
    csw: i32,
    threadnum: i32,
    numrunning: i32,
    priority: i32,
};

const TaskAllInfo = extern struct { bsd: BsdInfo, task: TaskInfo };

const ShortInfo = extern struct {
    pid: u32,
    ppid: u32,
    pgid: u32,
    status: u32,
    comm: [16]u8,
    flags: u32,
    uid: u32,
    gid: u32,
    ruid: u32,
    rgid: u32,
    svuid: u32,
    svgid: u32,
    rfu: u32,
};

comptime {
    std.debug.assert(@sizeOf(BsdInfo) == 136);
    std.debug.assert(@sizeOf(TaskInfo) == 96);
    std.debug.assert(@sizeOf(ShortInfo) == 64);
    std.debug.assert(@sizeOf(VmStats) == 152);
}

/// `rusage_info_v6`: a UUID, then 64-bit fields. The indexes of `v`:
const Rusage = extern struct { uuid: [16]u8, v: [80]u64 };
const ri_diskio_read = 16;
const ri_diskio_write = 17;
const ri_billed_energy = 31;
const ri_energy_nj = 40;

const VmStats = extern struct {
    free_count: u32,
    active_count: u32,
    inactive_count: u32,
    wire_count: u32,
    zero_fill_count: u64,
    reactivations: u64,
    pageins: u64,
    pageouts: u64,
    faults: u64,
    cow_faults: u64,
    lookups: u64,
    hits: u64,
    purges: u64,
    purgeable_count: u32,
    speculative_count: u32,
    decompressions: u64,
    compressions: u64,
    swapins: u64,
    swapouts: u64,
    compressor_page_count: u32,
    throttled_count: u32,
    external_page_count: u32,
    internal_page_count: u32,
    total_uncompressed_pages_in_compressor: u64,
};

const XswUsage = extern struct { total: u64, avail: u64, used: u64, pagesize: u32, encrypted: c_int };

const PROC_PIDTBSDINFO = 3;
const PROC_PIDTASKALLINFO = 2;
const PROC_PIDT_SHORTBSDINFO = 13;
const RUSAGE_INFO_V4 = 4;
const RUSAGE_INFO_V6 = 6;
const PROCESSOR_CPU_LOAD_INFO = 2;
const HOST_VM_INFO64 = 4;
/// The CPU ticks of host_processor_info are of 1/100 s.
const ns_per_tick = 10_000_000;

var host_port: std.atomic.Value(u32) = .init(0);

fn host() u32 {
    const p = host_port.load(.acquire);
    if (p != 0) return p;
    // Each call of mach_host_self adds a right, so the port is kept.
    const n = c.mach_host_self();
    host_port.store(n, .release);
    return n;
}

pub fn fill(x: *Ctx) Error!void {
    const now_ns = nowNs();
    const boot_ns = bootNs();
    if (x.want(.host)) try hostPart(x);
    if (x.want(.uptime)) {
        if (boot_ns) |b| try x.out.int("uptime", @divTrunc(now_ns - b, std.time.ns_per_s)) else try x.miss("uptime", "sysctl kern.boottime failed");
    }
    if (x.want(.cpu)) try cpuPart(x);
    if (x.want(.mem)) try memPart(x);
    if (x.want(.procs)) try procsPart(x, boot_ns orelse 0);
    if (x.want(.disks) or x.want(.gpus) or x.want(.power) or x.want(.sensors)) {
        if (iokit.load()) |io| {
            if (x.want(.disks)) try disksPart(x, io);
            if (x.want(.gpus)) try gpusPart(x, io);
            if (x.want(.power) or x.want(.sensors)) try batteryPart(x, io);
        } else {
            inline for (.{ "disks", "gpus", "power", "sensors" }) |n|
                if (x.want(@field(sysinfo.Part, n))) try x.miss(n, "IOKit did not load");
        }
    }
    if (x.want(.fs)) try fsPart(x);
    if (x.want(.net)) try netPart(x);
    if (x.want(.os_extra)) try extraPart(x);
}

// ---- small helpers ----

fn nowNs() i64 {
    var ts: std.c.timespec = undefined;
    _ = std.c.clock_gettime(std.c.CLOCK.REALTIME, &ts);
    return @as(i64, ts.sec) * std.time.ns_per_s + ts.nsec;
}

fn bootNs() ?i64 {
    var tv: extern struct { sec: i64, usec: i32, pad: i32 = 0 } = undefined;
    var n: usize = @sizeOf(@TypeOf(tv));
    if (c.sysctlbyname("kern.boottime", &tv, &n, null, 0) != 0) return null;
    return tv.sec * std.time.ns_per_s + @as(i64, tv.usec) * std.time.ns_per_us;
}

fn sysInt(name: [*:0]const u8) ?u64 {
    var buf: [8]u8 = @splat(0);
    var n: usize = 8;
    if (c.sysctlbyname(name, &buf, &n, null, 0) != 0) return null;
    return switch (n) {
        4 => std.mem.readInt(u32, buf[0..4], .little),
        8 => std.mem.readInt(u64, &buf, .little),
        else => null,
    };
}

fn sysStr(a: Allocator, name: [*:0]const u8) Allocator.Error!?[]const u8 {
    var n: usize = 0;
    if (c.sysctlbyname(name, null, &n, null, 0) != 0 or n == 0) return null;
    const buf = try a.alloc(u8, n);
    if (c.sysctlbyname(name, buf.ptr, &n, null, 0) != 0) return null;
    return std.mem.sliceTo(buf[0..n], 0);
}

fn cstr(b: []const u8) []const u8 {
    return std.mem.sliceTo(b, 0);
}

fn timebase() Timebase {
    var tb: Timebase = .{ .numer = 1, .denom = 1 };
    if (c.mach_timebase_info(&tb) != 0 or tb.denom == 0) return .{ .numer = 1, .denom = 1 };
    return tb;
}

/// The name of a user, from a cache of the call.
const Users = struct {
    a: Allocator,
    map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty,

    fn name(u: *Users, uid: u32) Allocator.Error![]const u8 {
        if (u.map.get(uid)) |n| return n;
        var pw: Passwd = undefined;
        var res: ?*Passwd = null;
        var buf: [1024]u8 = undefined;
        const n: []const u8 = if (c.getpwuid_r(uid, &pw, &buf, buf.len, &res) == 0 and res != null and pw.name != null)
            try u.a.dupe(u8, std.mem.span(pw.name.?))
        else
            try std.fmt.allocPrint(u.a, "{d}", .{uid});
        try u.map.put(u.a, uid, n);
        return n;
    }
};

// ---- host, cpu, mem ----

fn hostPart(x: *Ctx) Error!void {
    var d: Dict = .init(x.a);
    if (try sysStr(x.a, "kern.hostname")) |s| try d.text("name", s);
    if (try sysStr(x.a, "kern.osrelease")) |s| try d.put("kernel", .{ .str = try std.fmt.allocPrint(x.a, "Darwin {s}", .{s}) });
    if (sysInt("hw.logicalcpu")) |n| try d.int("cores", n);
    if (try sysStr(x.a, "machdep.cpu.brand_string")) |s| try d.text("model", s);
    var users: Users = .{ .a = x.a };
    try d.text("user", try users.name(c.getuid()));
    try x.out.sub("host", &d);
}

fn cpuTimes(a: Allocator, user: u64, system: u64, idle: u64, other: u64) Allocator.Error!Value {
    var d: Dict = .init(a);
    try d.int("user", user);
    try d.int("system", system);
    try d.int("idle", idle);
    // macOS has no count of the time that waits on I/O.
    try d.int("iowait", 0);
    try d.int("other", other);
    return d.done();
}

fn cpuPart(x: *Ctx) Error!void {
    var d: Dict = .init(x.a);
    var count: u32 = 0;
    var info: ?[*]c_int = null;
    var info_n: u32 = 0;
    if (c.host_processor_info(host(), PROCESSOR_CPU_LOAD_INFO, &count, &info, &info_n) == 0 and info != null) {
        defer _ = c.vm_deallocate(c.mach_task_self_, @intFromPtr(info.?), @as(usize, info_n) * @sizeOf(c_int));
        var cores: std.ArrayList(Value) = .empty;
        var t: [4]u64 = @splat(0);
        for (0..count) |i| {
            // The ticks of user, system, idle, and nice, as unsigned counts.
            var k: [4]u64 = undefined;
            for (0..4) |j| k[j] = @as(u64, @as(u32, @bitCast(info.?[i * 4 + j]))) * ns_per_tick;
            for (0..4) |j| t[j] += k[j];
            try cores.append(x.a, try cpuTimes(x.a, k[0], k[1], k[2], k[3]));
        }
        try d.put("total", try cpuTimes(x.a, t[0], t[1], t[2], t[3]));
        try d.put("cores", try value.newList(x.a, cores.items));
    } else {
        try x.miss("cpu.total", "host_processor_info failed");
    }
    // Apple silicon: level 0 is the P cores, level 1 the E cores, and the
    // E cores have the first indexes.
    if ((sysInt("hw.nperflevels") orelse 1) >= 2) {
        const np = sysInt("hw.perflevel0.logicalcpu") orelse 0;
        const ne = sysInt("hw.perflevel1.logicalcpu") orelse 0;
        var kinds: Dict = .init(x.a);
        var p: std.ArrayList(Value) = .empty;
        var e: std.ArrayList(Value) = .empty;
        for (0..ne) |i| try e.append(x.a, sysinfo.intValue(i));
        for (0..np) |i| try p.append(x.a, sysinfo.intValue(ne + i));
        try kinds.put("p", try value.newList(x.a, p.items));
        try kinds.put("e", try value.newList(x.a, e.items));
        try d.sub("kinds", &kinds);
    }
    var loads: [3]f64 = undefined;
    if (c.getloadavg(&loads, 3) == 3) {
        try d.put("load", try value.newList(x.a, &.{ .{ .double = loads[0] }, .{ .double = loads[1] }, .{ .double = loads[2] } }));
    }
    try x.miss("cpu.freq", "macOS has no public interface for the clock of a core");
    try x.out.sub("cpu", &d);
}

fn memPart(x: *Ctx) Error!void {
    var d: Dict = .init(x.a);
    const total = sysInt("hw.memsize") orelse 0;
    // The counts of host_statistics64 are in pages of the kernel. An x86_64
    // process under Rosetta sees 4096 in hw.pagesize, and the kernel of
    // Apple silicon has pages of 16384: vm.pagesize gives the one of the
    // kernel in each case.
    const page = sysInt("vm.pagesize") orelse 4096;
    var vm: VmStats = undefined;
    var n: u32 = @sizeOf(VmStats) / @sizeOf(c_int);
    if (c.host_statistics64(host(), HOST_VM_INFO64, &vm, &n) == 0) {
        // "Memory used" of Activity Monitor: the app memory, the wired
        // memory, and the memory of the compressor.
        const app = @as(u64, vm.internal_page_count) -| vm.purgeable_count;
        const used = (app + vm.wire_count + vm.compressor_page_count) * page;
        try d.int("total", total);
        try d.int("used", @min(used, total));
        try d.int("avail", total -| used);
        try d.int("cached", (@as(u64, vm.external_page_count) + vm.purgeable_count) * page);
        try d.int("compressed", @as(u64, vm.compressor_page_count) * page);
    } else {
        try d.int("total", total);
        try x.miss("mem.used", "host_statistics64 failed");
    }
    var sw: XswUsage = undefined;
    var sn: usize = @sizeOf(XswUsage);
    if (c.sysctlbyname("vm.swapusage", &sw, &sn, null, 0) == 0) {
        try d.int("swap_total", sw.total);
        try d.int("swap_used", sw.used);
    }
    try x.out.sub("mem", &d);
}

// ---- procs ----

const cols = [_][]const u8{ "pid", "ppid", "name", "user", "state", "cpu_ns", "rss", "vsz", "threads", "nice", "start", "energy_nj", "read_b", "write_b", "cmd" };

fn stateOf(status: u32, running: bool) []const u8 {
    return switch (status) {
        1 => "I",
        2 => if (running) "R" else "S",
        3 => "S",
        4 => "T",
        5 => "Z",
        else => "?",
    };
}

fn procsPart(x: *Ctx, boot_ns: i64) Error!void {
    const a = x.a;
    const tb = timebase();
    var users: Users = .{ .a = a };
    // The list grows between the two calls, so the buffer has room.
    const guess = c.proc_listallpids(null, 0);
    if (guess <= 0) return x.miss("procs", "proc_listallpids failed");
    const pids = try a.alloc(c_int, @as(usize, @intCast(guess)) + 256);
    const got = c.proc_listallpids(pids.ptr, @intCast(pids.len * @sizeOf(c_int)));
    if (got <= 0) return x.miss("procs", "proc_listallpids failed");
    const list = pids[0..@min(@as(usize, @intCast(got)), pids.len)];
    try x.charge(list.len);

    var rows: std.ArrayList(Value) = try .initCapacity(a, list.len);
    var refused: usize = 0;
    var row: [cols.len]Value = undefined;
    for (list) |pid| {
        @memset(&row, Value.empty);
        var all: TaskAllInfo = undefined;
        var bsd: BsdInfo = undefined;
        var task: ?TaskInfo = null;
        if (c.proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, &all, @sizeOf(TaskAllInfo)) == @sizeOf(TaskAllInfo)) {
            bsd = all.bsd;
            task = all.task;
        } else if (c.proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, @sizeOf(BsdInfo)) != @sizeOf(BsdInfo)) {
            var s: ShortInfo = undefined;
            // The process ended, or it gives only the short facts.
            if (c.proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &s, @sizeOf(ShortInfo)) != @sizeOf(ShortInfo)) continue;
            bsd = std.mem.zeroes(BsdInfo);
            bsd.pid = s.pid;
            bsd.ppid = s.ppid;
            bsd.status = s.status;
            bsd.uid = s.uid;
            bsd.comm = s.comm;
            bsd.nice = std.math.minInt(i32);
            if (startOf(pid)) |st| {
                bsd.start_sec = st[0];
                bsd.start_usec = st[1];
            }
        }
        if (task == null) refused += 1;
        row[0] = sysinfo.intValue(pid);
        row[1] = sysinfo.intValue(bsd.ppid);
        const nm = if (bsd.name[0] != 0) cstr(&bsd.name) else cstr(&bsd.comm);
        row[2] = .{ .str = try a.dupe(u8, nm) };
        row[3] = .{ .str = try users.name(bsd.uid) };
        row[4] = .{ .str = stateOf(bsd.status, if (task) |t| t.numrunning > 0 else false) };
        if (task) |t| {
            const ticks = t.total_user +| t.total_system;
            row[5] = sysinfo.intValue(@as(u64, @intCast(@as(u128, ticks) * tb.numer / tb.denom)));
            row[6] = sysinfo.intValue(t.resident_size);
            row[7] = sysinfo.intValue(t.virtual_size);
            row[8] = sysinfo.intValue(t.threadnum);
        }
        if (bsd.nice != std.math.minInt(i32)) row[9] = sysinfo.intValue(bsd.nice);
        if (bsd.start_sec != 0) {
            const start = @as(i64, @intCast(bsd.start_sec)) * std.time.ns_per_s + @as(i64, @intCast(bsd.start_usec)) * std.time.ns_per_us;
            row[10] = sysinfo.intValue(@max(start - boot_ns, 0));
        }
        if (task != null) {
            var ru: Rusage = undefined;
            if (c.proc_pid_rusage(pid, RUSAGE_INFO_V6, &ru) == 0) {
                row[11] = sysinfo.intValue(ru.v[ri_energy_nj]);
                row[12] = sysinfo.intValue(ru.v[ri_diskio_read]);
                row[13] = sysinfo.intValue(ru.v[ri_diskio_write]);
            } else if (c.proc_pid_rusage(pid, RUSAGE_INFO_V4, &ru) == 0) {
                row[11] = sysinfo.intValue(ru.v[ri_billed_energy]);
                row[12] = sysinfo.intValue(ru.v[ri_diskio_read]);
                row[13] = sysinfo.intValue(ru.v[ri_diskio_write]);
            }
        }
        if (x.opts.isDetail(pid)) {
            if (try cmdLine(a, pid)) |s| row[14] = .{ .str = s };
        }
        rows.appendAssumeCapacity(try value.newList(a, &row));
    }
    var colv: [cols.len]Value = undefined;
    for (cols, &colv) |n, *v| v.* = .{ .str = n };
    var d: Dict = .init(a);
    try d.put("cols", try value.newList(a, &colv));
    try d.put("rows", try value.newList(a, rows.items));
    try x.out.sub("procs", &d);
    if (refused > 0) try x.miss("procs.cpu_ns", "macOS gives the CPU time, the memory, the threads, the energy, and the disk I/O of a process of another user only to root");
}

/// The start of a process from KERN_PROC_PID, which each user can read:
/// `kinfo_proc` starts with `p_starttime`, a timeval.
fn startOf(pid: c_int) ?[2]u64 {
    var buf: [1024]u8 align(8) = undefined;
    var n: usize = buf.len;
    const mib = [_]c_int{ 1, 14, 1, pid };
    if (c.sysctl(&mib, mib.len, &buf, &n, null, 0) != 0 or n < 16) return null;
    const sec = std.mem.readInt(i64, buf[0..8], .little);
    const usec = std.mem.readInt(i32, buf[8..12], .little);
    if (sec <= 0 or usec < 0) return null;
    return .{ @intCast(sec), @intCast(usec) };
}

/// The command line of a process from KERN_PROCARGS2: argc, the path of
/// the program, then argc strings. Null for a process of another user.
fn cmdLine(a: Allocator, pid: c_int) Allocator.Error!?[]const u8 {
    const max = sysInt("kern.argmax") orelse 262144;
    const buf = try a.alloc(u8, @intCast(max));
    var n: usize = buf.len;
    const mib = [_]c_int{ 1, 49, pid };
    if (c.sysctl(&mib, mib.len, buf.ptr, &n, null, 0) != 0 or n < 4) return null;
    const argc = std.mem.readInt(i32, buf[0..4], .little);
    var i: usize = 4;
    // The path of the program, then the zeros after it.
    while (i < n and buf[i] != 0) i += 1;
    while (i < n and buf[i] == 0) i += 1;
    var out: std.ArrayList(u8) = .empty;
    var k: i32 = 0;
    while (k < argc and i < n) : (k += 1) {
        const start = i;
        while (i < n and buf[i] != 0) i += 1;
        if (k > 0) try out.append(a, ' ');
        try out.appendSlice(a, buf[start..i]);
        i += 1;
    }
    return out.items;
}

// ---- fs, net, os_extra ----

const Statfs = extern struct {
    bsize: u32,
    iosize: i32,
    blocks: u64,
    bfree: u64,
    bavail: u64,
    files: u64,
    ffree: u64,
    fsid: [2]i32,
    owner: u32,
    type: u32,
    flags: u32,
    fssubtype: u32,
    fstypename: [16]u8,
    mntonname: [1024]u8,
    mntfromname: [1024]u8,
    flags_ext: u32,
    reserved: [7]u32,
};

const MNT_NOWAIT = 2;
const MNT_LOCAL = 0x1000;
const MNT_DONTBROWSE = 0x100000;

fn fsPart(x: *Ctx) Error!void {
    const n0 = c.getfsstat(null, 0, MNT_NOWAIT);
    if (n0 <= 0) return x.miss("fs", "getfsstat failed");
    const buf = try x.a.alloc(Statfs, @as(usize, @intCast(n0)) + 8);
    const n = c.getfsstat(buf.ptr, @intCast(buf.len * @sizeOf(Statfs)), MNT_NOWAIT);
    if (n <= 0) return x.miss("fs", "getfsstat failed");
    var d: Dict = .init(x.a);
    for (buf[0..@intCast(n)]) |*s| {
        const on = cstr(&s.mntonname);
        // The volumes that the Finder shows, and the data volume, which
        // holds the files of the users.
        if (s.flags & MNT_LOCAL == 0) continue;
        if (s.flags & MNT_DONTBROWSE != 0 and !std.mem.eql(u8, on, "/System/Volumes/Data")) continue;
        var m: Dict = .init(x.a);
        try m.int("size", @as(u64, s.blocks) * s.bsize);
        try m.int("free", @as(u64, s.bavail) * s.bsize);
        try m.text("type", cstr(&s.fstypename));
        const from = cstr(&s.mntfromname);
        try m.text("dev", if (std.mem.startsWith(u8, from, "/dev/")) from[5..] else from);
        try d.sub(on, &m);
    }
    try x.out.sub("fs", &d);
}

const IfData64 = extern struct {
    type: u8,
    typelen: u8,
    physical: u8,
    addrlen: u8,
    hdrlen: u8,
    recvquota: u8,
    xmitquota: u8,
    unused1: u8,
    mtu: u32,
    metric: u32,
    baudrate: u64,
    ipackets: u64,
    ierrors: u64,
    opackets: u64,
    oerrors: u64,
    collisions: u64,
    ibytes: u64,
    obytes: u64,
    imcasts: u64,
    omcasts: u64,
    iqdrops: u64,
    noproto: u64,
    recvtiming: u32,
    xmittiming: u32,
    lastchange: [2]u32,
};

const IfMsghdr2 = extern struct {
    msglen: u16,
    version: u8,
    type: u8,
    addrs: i32,
    flags: i32,
    index: u16,
    snd_len: i32,
    snd_maxlen: i32,
    snd_drops: i32,
    timer: i32,
    data: IfData64,
};

const RTM_IFINFO2 = 0x12;
const IFF_UP = 0x1;

fn netPart(x: *Ctx) Error!void {
    const mib = [_]c_int{ 4, 17, 0, 0, 6, 0 };
    var n: usize = 0;
    if (c.sysctl(&mib, mib.len, null, &n, null, 0) != 0) return x.miss("net", "sysctl NET_RT_IFLIST2 failed");
    const buf = try x.a.alloc(u8, n + 4096);
    n = buf.len;
    if (c.sysctl(&mib, mib.len, buf.ptr, &n, null, 0) != 0) return x.miss("net", "sysctl NET_RT_IFLIST2 failed");
    var d: Dict = .init(x.a);
    var off: usize = 0;
    while (off + 4 <= n) {
        const len = std.mem.readInt(u16, buf[off..][0..2], .little);
        if (len == 0) break;
        if (buf[off + 3] == RTM_IFINFO2 and off + @sizeOf(IfMsghdr2) <= n) {
            const m = std.mem.bytesToValue(IfMsghdr2, buf[off..][0..@sizeOf(IfMsghdr2)]);
            var name: [16]u8 = @splat(0);
            if (m.flags & IFF_UP != 0 and c.if_indextoname(m.index, &name) != null) {
                var e: Dict = .init(x.a);
                try e.int("rx_b", m.data.ibytes);
                try e.int("tx_b", m.data.obytes);
                try e.int("rx_pk", m.data.ipackets);
                try e.int("tx_pk", m.data.opackets);
                try d.sub(cstr(&name), &e);
            }
        }
        off += len;
    }
    try x.out.sub("net", &d);
}

fn extraPart(x: *Ctx) Error!void {
    var token: c_int = 0;
    var level: u64 = 0;
    if (c.notify_register_check("com.apple.system.thermalpressurelevel", &token) != 0 or c.notify_get_state(token, &level) != 0) {
        return x.miss("os_extra.macos", "notify_get_state of the thermal pressure failed");
    }
    var m: Dict = .init(x.a);
    try m.text("thermal", switch (level) {
        0 => "nominal",
        1 => "fair",
        2 => "serious",
        else => "critical",
    });
    var d: Dict = .init(x.a);
    try d.sub("macos", &m);
    try x.out.sub("os_extra", &d);
    try x.miss("os_extra.launchd", "no public API lists the launchd jobs");
}

// ---- IOKit ----

const iokit = struct {
    const Ref = *anyopaque;
    const utf8: u32 = 0x08000100;
    const kCFNumberSInt64Type = 4;

    const Fns = struct {
        IOServiceMatching: *const fn ([*:0]const u8) callconv(.c) ?Ref,
        IOServiceGetMatchingServices: *const fn (u32, Ref, *u32) callconv(.c) c_int,
        IOServiceGetMatchingService: *const fn (u32, Ref) callconv(.c) u32,
        IOIteratorNext: *const fn (u32) callconv(.c) u32,
        IOObjectRelease: *const fn (u32) callconv(.c) c_int,
        IORegistryEntryCreateCFProperty: *const fn (u32, Ref, ?Ref, u32) callconv(.c) ?Ref,
        IORegistryEntryGetChildIterator: *const fn (u32, [*:0]const u8, *u32) callconv(.c) c_int,
        IORegistryEntryGetChildEntry: *const fn (u32, [*:0]const u8, *u32) callconv(.c) c_int,
        CFRelease: *const fn (Ref) callconv(.c) void,
        CFStringCreateWithCString: *const fn (?Ref, [*:0]const u8, u32) callconv(.c) ?Ref,
        CFStringGetCString: *const fn (Ref, [*]u8, isize, u32) callconv(.c) u8,
        CFDictionaryGetValue: *const fn (Ref, Ref) callconv(.c) ?Ref,
        CFNumberGetValue: *const fn (Ref, c_int, *anyopaque) callconv(.c) u8,
        CFBooleanGetValue: *const fn (Ref) callconv(.c) u8,
        CFArrayGetCount: *const fn (Ref) callconv(.c) isize,
        CFArrayGetValueAtIndex: *const fn (Ref, isize) callconv(.c) ?Ref,
        CFGetTypeID: *const fn (Ref) callconv(.c) usize,
        CFNumberGetTypeID: *const fn () callconv(.c) usize,
        CFStringGetTypeID: *const fn () callconv(.c) usize,
        CFBooleanGetTypeID: *const fn () callconv(.c) usize,
        CFDictionaryGetTypeID: *const fn () callconv(.c) usize,
        CFArrayGetTypeID: *const fn () callconv(.c) usize,
    };

    var fns: Fns = undefined;
    var state: std.atomic.Value(u8) = .init(0);
    var lock: std.atomic.Mutex = .unlocked;

    /// The functions, from the frameworks at the first call; null when a
    /// framework or a name is missing.
    fn load() ?*const Fns {
        if (state.load(.acquire) == 0) {
            while (!lock.tryLock()) std.atomic.spinLoopHint();
            defer lock.unlock();
            if (state.load(.acquire) == 0) state.store(if (open()) 1 else 2, .release);
        }
        return if (state.load(.acquire) == 1) &fns else null;
    }

    fn open() bool {
        const cf = c.dlopen("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation", 1) orelse return false;
        const io = c.dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", 1) orelse return false;
        inline for (@typeInfo(Fns).@"struct".field_names) |name| {
            const h = if (name[0] == 'I') io else cf;
            const p = c.dlsym(h, name ++ "") orelse return false;
            @field(fns, name) = @ptrCast(@alignCast(p));
        }
        return true;
    }

    fn key(f: *const Fns, k: [*:0]const u8) ?Ref {
        return f.CFStringCreateWithCString(null, k, utf8);
    }

    /// A property of a registry entry; the caller releases it.
    fn prop(f: *const Fns, e: u32, k: [*:0]const u8) ?Ref {
        const ks = key(f, k) orelse return null;
        defer f.CFRelease(ks);
        return f.IORegistryEntryCreateCFProperty(e, ks, null, 0);
    }

    fn get(f: *const Fns, d: Ref, k: [*:0]const u8) ?Ref {
        const ks = key(f, k) orelse return null;
        defer f.CFRelease(ks);
        return f.CFDictionaryGetValue(d, ks);
    }

    fn num(f: *const Fns, v: ?Ref) ?i64 {
        const r = v orelse return null;
        if (f.CFGetTypeID(r) == f.CFNumberGetTypeID()) {
            var out: i64 = 0;
            if (f.CFNumberGetValue(r, kCFNumberSInt64Type, &out) != 0) return out;
        } else if (f.CFGetTypeID(r) == f.CFBooleanGetTypeID()) {
            return f.CFBooleanGetValue(r);
        }
        return null;
    }

    fn propNum(f: *const Fns, e: u32, k: [*:0]const u8) ?i64 {
        const v = prop(f, e, k) orelse return null;
        defer f.CFRelease(v);
        return num(f, v);
    }

    fn text(f: *const Fns, v: ?Ref, buf: []u8) ?[]const u8 {
        const r = v orelse return null;
        if (f.CFGetTypeID(r) != f.CFStringGetTypeID()) return null;
        if (f.CFStringGetCString(r, buf.ptr, @intCast(buf.len), utf8) == 0) return null;
        return std.mem.sliceTo(buf, 0);
    }

    fn isDict(f: *const Fns, v: ?Ref) bool {
        return v != null and f.CFGetTypeID(v.?) == f.CFDictionaryGetTypeID();
    }

    /// An iterator of the services of a class, or null.
    fn services(f: *const Fns, class: [*:0]const u8) ?u32 {
        const m = f.IOServiceMatching(class) orelse return null;
        var iter: u32 = 0;
        // The call consumes the matching dict.
        if (f.IOServiceGetMatchingServices(0, m, &iter) != 0) return null;
        return iter;
    }
};

fn disksPart(x: *Ctx, f: *const iokit.Fns) Error!void {
    const iter = iokit.services(f, "IOBlockStorageDriver") orelse return x.miss("disks", "IOKit lists no IOBlockStorageDriver");
    defer _ = f.IOObjectRelease(iter);
    var d: Dict = .init(x.a);
    while (true) {
        const e = f.IOIteratorNext(iter);
        if (e == 0) break;
        defer _ = f.IOObjectRelease(e);
        // The BSD name is on the IOMedia below the driver.
        var media: u32 = 0;
        if (f.IORegistryEntryGetChildEntry(e, "IOService", &media) != 0) continue;
        defer _ = f.IOObjectRelease(media);
        var nb: [64]u8 = undefined;
        const name_ref = iokit.prop(f, media, "BSD Name") orelse continue;
        defer f.CFRelease(name_ref);
        const name = iokit.text(f, name_ref, &nb) orelse continue;
        const st = iokit.prop(f, e, "Statistics") orelse continue;
        defer f.CFRelease(st);
        if (!iokit.isDict(f, st)) continue;
        var m: Dict = .init(x.a);
        const g = struct {
            fn n(ff: *const iokit.Fns, s: *anyopaque, k: [*:0]const u8) i64 {
                return @max(iokit.num(ff, iokit.get(ff, s, k)) orelse 0, 0);
            }
        };
        try m.int("read_b", g.n(f, st, "Bytes (Read)"));
        try m.int("write_b", g.n(f, st, "Bytes (Write)"));
        try m.int("read_ops", g.n(f, st, "Operations (Read)"));
        try m.int("write_ops", g.n(f, st, "Operations (Write)"));
        // The time of the reads and of the writes, in ns: the time with
        // the disk busy, when the two do not overlap.
        try m.int("busy_ns", g.n(f, st, "Total Time (Read)") +| g.n(f, st, "Total Time (Write)"));
        try d.sub(name, &m);
    }
    try x.out.sub("disks", &d);
}

fn gpusPart(x: *Ctx, f: *const iokit.Fns) Error!void {
    const iter = iokit.services(f, "IOAccelerator") orelse return x.miss("gpus", "IOKit lists no IOAccelerator");
    defer _ = f.IOObjectRelease(iter);
    var d: Dict = .init(x.a);
    var index: usize = 0;
    while (true) {
        const e = f.IOIteratorNext(iter);
        if (e == 0) break;
        defer _ = f.IOObjectRelease(e);
        var g: Dict = .init(x.a);
        var buf: [128]u8 = undefined;
        if (iokit.prop(f, e, "model")) |r| {
            defer f.CFRelease(r);
            if (iokit.text(f, r, &buf)) |s| try g.text("name", s);
        }
        var cb: [128]u8 = undefined;
        if (iokit.prop(f, e, "IOClass")) |r| {
            defer f.CFRelease(r);
            if (iokit.text(f, r, &cb)) |s| {
                const vendor = if (std.mem.startsWith(u8, s, "AGX")) "apple" else if (std.mem.indexOf(u8, s, "Intel") != null) "intel" else if (std.mem.indexOf(u8, s, "AMD") != null) "amd" else "";
                if (vendor.len > 0) try g.text("vendor", vendor);
            }
        }
        if (iokit.prop(f, e, "PerformanceStatistics")) |st| {
            defer f.CFRelease(st);
            if (iokit.isDict(f, st)) {
                if (iokit.num(f, iokit.get(f, st, "Device Utilization %"))) |v| try g.int("busy_pct", v);
                if (iokit.num(f, iokit.get(f, st, "In use system memory"))) |v| try g.int("mem_used", v);
                var eng: Dict = .init(x.a);
                if (iokit.num(f, iokit.get(f, st, "Renderer Utilization %"))) |v| try eng.int("render", v);
                if (iokit.num(f, iokit.get(f, st, "Tiler Utilization %"))) |v| try eng.int("tiler", v);
                if (eng.len() > 0) try g.sub("engines", &eng);
            }
        }
        if (x.opts.gpu) try gpuProcs(x, f, e, &g);
        try d.sub(try std.fmt.allocPrint(x.a, "gpu{d}", .{index}), &g);
        index += 1;
    }
    try x.out.sub("gpus", &d);
    try x.miss("gpus.mem_total", "the GPU of a Mac shares the memory of the system");
    try x.miss("gpus.temp_mc", "the temperatures of the chip are only in a private API");
}

/// The GPU time of each process: the "AppUsage" of each user client of
/// the accelerator, whose creator is "pid N, NAME".
fn gpuProcs(x: *Ctx, f: *const iokit.Fns, accel: u32, g: *Dict) Error!void {
    var iter: u32 = 0;
    if (f.IORegistryEntryGetChildIterator(accel, "IOService", &iter) != 0) return;
    defer _ = f.IOObjectRelease(iter);
    var times: std.AutoArrayHashMapUnmanaged(i64, i64) = .empty;
    while (true) {
        const e = f.IOIteratorNext(iter);
        if (e == 0) break;
        defer _ = f.IOObjectRelease(e);
        var buf: [128]u8 = undefined;
        const cr = iokit.prop(f, e, "IOUserClientCreator") orelse continue;
        defer f.CFRelease(cr);
        const s = iokit.text(f, cr, &buf) orelse continue;
        if (!std.mem.startsWith(u8, s, "pid ")) continue;
        const end = std.mem.indexOfScalar(u8, s, ',') orelse s.len;
        const pid = std.fmt.parseInt(i64, s[4..end], 10) catch continue;
        const usage = iokit.prop(f, e, "AppUsage") orelse continue;
        defer f.CFRelease(usage);
        if (f.CFGetTypeID(usage) != f.CFArrayGetTypeID()) continue;
        var sum: i64 = 0;
        const n = f.CFArrayGetCount(usage);
        var i: isize = 0;
        while (i < n) : (i += 1) {
            const item = f.CFArrayGetValueAtIndex(usage, i);
            if (!iokit.isDict(f, item)) continue;
            sum +|= @max(iokit.num(f, iokit.get(f, item.?, "accumulatedGPUTime")) orelse 0, 0);
        }
        const r = try times.getOrPut(x.a, pid);
        r.value_ptr.* = if (r.found_existing) r.value_ptr.* +| sum else sum;
    }
    var p: Dict = .init(x.a);
    var it = times.iterator();
    while (it.next()) |kv| {
        var one: Dict = .init(x.a);
        try one.int("busy_ns", kv.value_ptr.*);
        try p.sub(try std.fmt.allocPrint(x.a, "{d}", .{kv.key_ptr.*}), &one);
    }
    try g.sub("procs", &p);
}

fn batteryPart(x: *Ctx, f: *const iokit.Fns) Error!void {
    const m = f.IOServiceMatching("AppleSmartBattery") orelse return;
    const e = f.IOServiceGetMatchingService(0, m);
    var sensors: Dict = .init(x.a);
    if (e == 0) {
        if (x.want(.power)) try x.miss("power.battery", "this Mac has no battery");
    } else {
        defer _ = f.IOObjectRelease(e);
        if (x.want(.power)) {
            var b: Dict = .init(x.a);
            const cur = iokit.propNum(f, e, "CurrentCapacity") orelse 0;
            const max = iokit.propNum(f, e, "MaxCapacity") orelse 100;
            try b.int("pct", if (max > 0) @divTrunc(cur * 100, max) else 0);
            const charging = (iokit.propNum(f, e, "IsCharging") orelse 0) != 0;
            const external = (iokit.propNum(f, e, "ExternalConnected") orelse 0) != 0;
            const full = (iokit.propNum(f, e, "FullyCharged") orelse 0) != 0;
            // The states of the power supply class of Linux, in lower case.
            try b.text("state", if (charging) "charging" else if (full and external) "full" else if (external) "not charging" else "discharging");
            if (iokit.propNum(f, e, "Amperage")) |amp| {
                const volt = iokit.propNum(f, e, "Voltage") orelse 0;
                try b.int("power_mw", @divTrunc(@as(i64, @intCast(@abs(amp))) * volt, 1000));
            }
            var p: Dict = .init(x.a);
            try p.sub("battery", &b);
            try x.out.sub("power", &p);
        }
        if (x.want(.sensors)) {
            // The temperature of the battery is in units of 0.01 °C: a
            // property of the battery, or a key of "BatteryData" of the
            // battery or of its AppleSmartBatteryPack.
            if (iokit.propNum(f, e, "Temperature") orelse batteryData(f, e, "Temperature") orelse packData(f, "Temperature")) |t| {
                var s: Dict = .init(x.a);
                try s.text("kind", "temp");
                try s.int("value", t * 10);
                try s.text("unit", "mC");
                try s.text("label", "Battery");
                try sensors.sub("battery", &s);
            }
        }
    }
    if (x.want(.power)) try x.miss("power.energy", "the power of each part needs powermetrics, which needs root");
    if (x.want(.sensors)) {
        try x.out.sub("sensors", &sensors);
        try x.miss("sensors.soc", "the temperatures of the chip are only in a private API");
    }
}

fn batteryData(f: *const iokit.Fns, e: u32, k: [*:0]const u8) ?i64 {
    const d = iokit.prop(f, e, "BatteryData") orelse return null;
    defer f.CFRelease(d);
    if (!iokit.isDict(f, d)) return null;
    return iokit.num(f, iokit.get(f, d, k));
}

fn packData(f: *const iokit.Fns, k: [*:0]const u8) ?i64 {
    const m = f.IOServiceMatching("AppleSmartBatteryPack") orelse return null;
    const e = f.IOServiceGetMatchingService(0, m);
    if (e == 0) return null;
    defer _ = f.IOObjectRelease(e);
    return batteryData(f, e, k);
}
