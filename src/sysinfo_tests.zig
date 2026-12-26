//! Tests of `ztcl::sysinfo` (`sysinfo.zig`, `sysinfo_macos.zig`,
//! `sysinfo_linux.zig`): the options, the shape of a sample, on macOS the
//! numbers of the host against the ones of sysctl and of the process
//! itself, and on Linux the parsers of /proc with made-up text and the
//! numbers of the host.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const tcl = @import("ztcl.zig");
const testing = std.testing;
const Cap = tcl.interp.Capability;
const on_mac = builtin.os.tag == .macos;
const on_linux = builtin.os.tag == .linux;
const lx = if (on_linux) @import("sysinfo_linux.zig") else struct {};

fn host(it: *tcl.Interp) !void {
    try it.init(testing.allocator);
    errdefer it.deinit();
    try it.allow(@backingInt(Cap.sysinfo));
}

fn eval(it: *tcl.Interp, s: []const u8) ![]const u8 {
    const v = it.eval(s) catch |e| {
        std.debug.print("error: {s}\n", .{it.str(it.result) catch "?"});
        return e;
    };
    return it.str(v);
}

test "sysinfo: the default interpreter has no ztcl::sysinfo" {
    var it: tcl.Interp = undefined;
    try it.init(testing.allocator);
    defer it.deinit();
    try testing.expect(it.findCommand("ztcl::sysinfo") == null);
    try testing.expect(it.findCommand("ztcl::sysinfo::sample") == null);
}

test "sysinfo: -parts os gives the OS and nothing else" {
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    const want = switch (builtin.os.tag) {
        .macos => "macos",
        .linux => "linux",
        .windows => "windows",
        else => @tagName(builtin.os.tag),
    };
    try testing.expectEqualStrings(want, try eval(&it, "dict get [ztcl::sysinfo sample -parts os] os"));
    try testing.expectEqualStrings("os missing", try eval(&it, "dict keys [ztcl::sysinfo::sample -parts os]"));
    try testing.expectEqualStrings("", try eval(&it, "dict get [ztcl::sysinfo::sample -parts os] missing"));
}

test "sysinfo: the errors of the options" {
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    try testing.expectEqualStrings(
        "bad part \"disk\": must be os, host, uptime, cpu, mem, procs, disks, fs, net, gpus, sensors, power, or os_extra",
        try eval(&it, "catch {ztcl::sysinfo sample -parts disk} m; set m"),
    );
    try testing.expectEqualStrings(
        "bad option \"-gpus\": must be -parts, -gpu, -detail, or -interval",
        try eval(&it, "catch {ztcl::sysinfo sample -gpus 1} m; set m"),
    );
    try testing.expectEqualStrings(
        "wrong # args: should be \"ztcl::sysinfo::sample ?-parts list? ?-gpu boolean? ?-detail pids? ?-interval ms?\"",
        try eval(&it, "catch {ztcl::sysinfo::sample -gpu} m; set m"),
    );
    try testing.expectEqualStrings(
        "unknown or ambiguous subcommand \"list\": must be sample",
        try eval(&it, "catch {ztcl::sysinfo list} m; set m"),
    );
}

test "sysinfo: each field is in the sample or has a reason" {
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    _ = try eval(&it,
        \\set s [ztcl::sysinfo sample]
        \\set bad {}
        \\foreach f {host uptime cpu mem procs disks fs net gpus sensors power os_extra} {
        \\    if {![dict exists $s $f] && ![llength [lsearch -all -glob [dict keys [dict get $s missing]] $f*]]} { lappend bad $f }
        \\}
    );
    try testing.expectEqualStrings("", try eval(&it, "set bad"));
}

test "sysinfo macos: the host, the CPU, and the memory" {
    if (!on_mac) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    _ = try eval(&it, "set s [ztcl::sysinfo sample -parts {host uptime cpu mem}]");
    var n: c_int = 0;
    var len: usize = @sizeOf(c_int);
    try testing.expectEqual(@as(c_int, 0), std.c.sysctlbyname("hw.logicalcpu", &n, &len, null, 0));
    const cores = try std.fmt.allocPrint(testing.allocator, "{d}", .{n});
    defer testing.allocator.free(cores);
    try testing.expectEqualStrings(cores, try eval(&it, "dict get $s host cores"));
    try testing.expectEqualStrings(cores, try eval(&it, "llength [dict get $s cpu cores]"));
    try testing.expect(std.mem.startsWith(u8, try eval(&it, "dict get $s host kernel"), "Darwin "));
    try testing.expectEqualStrings("1", try eval(&it, "expr {[dict get $s uptime] > 0}"));
    // The total is the sum of the cores, and the CPU has run.
    try testing.expectEqualStrings("1", try eval(&it,
        \\set sum 0
        \\foreach c [dict get $s cpu cores] { incr sum [dict get $c user] }
        \\expr {$sum == [dict get $s cpu total user] && $sum > 0}
    ));
    try testing.expectEqualStrings("user system idle iowait other", try eval(&it, "dict keys [dict get $s cpu total]"));
    try testing.expectEqualStrings("3", try eval(&it, "llength [dict get $s cpu load]"));
    try testing.expectEqualStrings("1", try eval(&it, "dict exists $s missing cpu.freq"));
    try testing.expectEqualStrings("1", try eval(&it,
        \\dict with s mem {}
        \\expr {$total > 0 && $used > 0 && $used <= $total && $avail == $total - $used}
    ));
    // With P and E cores, each core has one kind.
    try testing.expectEqualStrings("1", try eval(&it,
        \\if {![dict exists $s cpu kinds]} { return 1 }
        \\expr {[llength [dict get $s cpu kinds p]] + [llength [dict get $s cpu kinds e]] == [dict get $s host cores]}
    ));
}

test "sysinfo macos: the process table has this process" {
    if (!on_mac) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    const pid = std.c.getpid();
    const set_pid = try std.fmt.allocPrint(testing.allocator, "set p {d}", .{pid});
    defer testing.allocator.free(set_pid);
    _ = try eval(&it, set_pid);
    const script =
        \\set s [ztcl::sysinfo sample -parts procs -detail $p]
        \\set cols [dict get $s procs cols]
        \\foreach r [dict get $s procs rows] { if {[lindex $r 0] == $p} { set me $r } }
        \\foreach c $cols v $me { set f($c) $v }
        \\list [llength $cols] [expr {[llength [dict get $s procs rows]] > 10}] [expr {$f(cpu_ns) > 0}] [expr {$f(rss) > 0}] [expr {$f(threads) >= 1}] [expr {$f(start) > 0}] [expr {$f(cmd) ne ""}] $f(state)
    ;
    const got = try eval(&it, script);
    // The test runner is running, so its state is R.
    try testing.expectEqualStrings("15 1 1 1 1 1 1 R", got);
    try testing.expectEqualStrings("pid ppid name user state cpu_ns rss vsz threads nice start energy_nj read_b write_b cmd", try eval(&it, "set cols"));
    // A process with no -detail has no command line.
    try testing.expectEqualStrings("", try eval(&it, "lindex [dict get [ztcl::sysinfo sample -parts procs] procs rows] 0 end"));
}

test "sysinfo macos: a process of root gives its BSD facts only" {
    if (!on_mac) return error.SkipZigTest;
    if (std.c.getuid() == 0) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    // launchd is process 1, of root. Its name, user, and state come from
    // PROC_PIDT_SHORTBSDINFO and its start from KERN_PROC_PID; the CPU
    // time, the memory, the threads, the energy, and the disk I/O need
    // its task, which only root gets.
    _ = try eval(&it,
        \\set s [ztcl::sysinfo sample -parts procs -detail 1]
        \\foreach r [dict get $s procs rows] { if {[lindex $r 0] == 1} { set one $r } }
        \\foreach c [dict get $s procs cols] v $one { set f($c) $v }
    );
    try testing.expectEqualStrings("launchd root", try eval(&it, "list $f(name) $f(user)"));
    try testing.expectEqualStrings("1", try eval(&it, "expr {$f(start) > 0 && $f(ppid) == 0}"));
    try testing.expectEqualStrings("{} {} {} {} {} {} {} {}", try eval(&it, "list $f(cpu_ns) $f(rss) $f(vsz) $f(threads) $f(energy_nj) $f(read_b) $f(write_b) $f(cmd)"));
    try testing.expectEqualStrings("1", try eval(&it, "dict exists $s missing procs.cpu_ns"));
}

test "sysinfo macos: the disks, the volumes, the network, and the thermal pressure" {
    if (!on_mac) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    _ = try eval(&it, "set s [ztcl::sysinfo sample -parts {fs net os_extra disks gpus} -gpu 1]");
    try testing.expectEqualStrings("1", try eval(&it, "expr {[dict get $s fs / size] >= [dict get $s fs / free]}"));
    try testing.expectEqualStrings("rx_b tx_b rx_pk tx_pk", try eval(&it, "dict keys [dict get $s net lo0]"));
    try testing.expectEqualStrings("1", try eval(&it, "expr {[dict get $s os_extra macos thermal] in {nominal fair serious critical}}"));
    // A virtual machine of CI may have no disk driver or GPU of IOKit;
    // then the reason is in missing.
    try testing.expectEqualStrings("1", try eval(&it,
        \\expr {([dict exists $s disks] && [dict size [dict get $s disks]] > 0
        \\       && [dict keys [lindex [dict get $s disks] 1]] eq {read_b write_b read_ops write_ops busy_ns})
        \\    || [dict exists $s missing disks]}
    ));
    try testing.expectEqualStrings("1", try eval(&it, "expr {[dict exists $s gpus] || [dict exists $s missing gpus]}"));
}

test "sysinfo linux: the parser of /proc/PID/stat keeps a name with spaces and parentheses" {
    if (!on_linux) return error.SkipZigTest;
    const st = lx.parseStat("4242 (a (b) c) S 1 4242 4242 0 -1 4194560 100 0 0 0 250 50 0 0 20 -5 3 0 1234 104857600 2560 18446744073709551615 0 0 0 0 0 0 0 0 0 0 0 0 17 2 0 0 0 0 0\n").?;
    try testing.expectEqualStrings("a (b) c", st.name);
    try testing.expectEqualStrings("S", st.state);
    try testing.expectEqual(@as(i64, 1), st.ppid);
    try testing.expectEqual(@as(u64, 3_000_000_000), st.cpu_ns);
    try testing.expectEqual(@as(i64, -5), st.nice);
    try testing.expectEqual(@as(i64, 3), st.threads);
    try testing.expectEqual(@as(u64, 12_340_000_000), st.start_ns);
    try testing.expectEqual(@as(u64, 104857600), st.vsz);
    try testing.expectEqual(@as(u64, 2560) * std.heap.pageSize(), st.rss);
    try testing.expect(lx.parseStat("12 (cut") == null);
}

test "sysinfo linux: the parsers of /proc/stat, /proc/meminfo, and a CPU list" {
    if (!on_linux) return error.SkipZigTest;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s = try lx.parseStatCpu(a, "cpu  100 5 30 800 2 1 1 0 0 0\ncpu0 50 5 15 400 1 1 0 0 0 0\ncpu1 50 0 15 400 1 0 1 0 0 0\nintr 1 2 3\n");
    try testing.expectEqual(@as(u64, 1_050_000_000), s.total.?.user);
    try testing.expectEqual(@as(u64, 20_000_000), s.total.?.other);
    try testing.expectEqual(@as(usize, 2), s.cores.items.len);
    try testing.expectEqual(@as(u64, 10_000_000), s.cores.items[1].other);
    const m = lx.parseMeminfo("MemTotal: 1000 kB\nMemFree: 100 kB\nMemAvailable: 600 kB\nBuffers: 10 kB\nCached: 200 kB\nSReclaimable: 30 kB\nSwapTotal: 500 kB\nSwapFree: 400 kB\n");
    try testing.expectEqual(@as(u64, 400 * 1024), m.used);
    try testing.expectEqual(@as(u64, 240 * 1024), m.cached);
    try testing.expectEqual(@as(u64, 100 * 1024), m.swap_used);
    try testing.expectEqualSlices(u32, &.{ 0, 1, 2, 3, 8, 10, 11 }, try lx.parseCpuList(a, "0-3,8,10-11\n"));
    try testing.expectEqualStrings("Made-up CPU", lx.parseModel("processor : 0\nmodel name\t: Made-up CPU\n").?);
    try testing.expectEqual(@as(i64, 12345), lx.parseUptime("12345.67 40000.00\n").?);
}

test "sysinfo linux: the parsers of disks, mounts, the network, cgroups, and DRM fdinfo" {
    if (!on_linux) return error.SkipZigTest;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const d = try lx.parseDiskstats(a,
        \\   8       0 sda 1000 0 20000 0 2000 0 40000 0 0 1500 0 0 0 0 0
        \\   8       1 sda1 900 0 18000 0 1900 0 38000 0 0 1400 0 0 0 0 0
        \\ 259       0 nvme0n1 5000 0 100000 0 3000 0 60000 0 0 2500 0 0 0 0 0
        \\ 259       1 nvme0n1p1 1 0 1 0 1 0 1 0 0 1 0 0 0 0 0
        \\   7       0 loop0 1 0 1 0 0 0 0 0 0 1 0 0 0 0 0
    );
    try testing.expectEqual(@as(usize, 2), d.len);
    try testing.expectEqualStrings("nvme0n1", d[1].name);
    try testing.expectEqual(@as(u64, 20000 * 512), d[0].read_b);
    try testing.expectEqual(@as(u64, 1_500_000_000), d[0].busy_ns);
    const mt = try lx.parseMountinfo(a,
        \\22 1 8:1 / / rw,relatime shared:1 - ext4 /dev/sda1 rw
        \\23 22 0:5 / /proc rw - proc proc rw
        \\24 22 8:2 / /media/My\040Disk rw - vfat /dev/sdb1 rw
    );
    try testing.expectEqual(@as(usize, 2), mt.len);
    try testing.expectEqualStrings("/media/My Disk", mt[1].point);
    try testing.expectEqualStrings("vfat", mt[1].type);
    // A mount that can wait for another computer, also by its path (#2680).
    const nets = [_]lx.Mount{
        .{ .point = "/", .type = "ext4", .dev = "/dev/sda1" },
        .{ .point = "/mnt/nas", .type = "nfs4", .dev = "nas:/share" },
        .{ .point = "/mnt/nas/usb", .type = "ext4", .dev = "/dev/sdb1" },
        .{ .point = "/mnt/nas2", .type = "xfs", .dev = "/dev/sdc1" },
        .{ .point = "/srv/cloud", .type = "fuse.sshfs", .dev = "a:" },
    };
    for (nets, [_]bool{ false, true, true, false, true }) |m, want| try testing.expectEqual(want, lx.mayWait(&nets, m));
    const n = try lx.parseNetdev(a,
        \\Inter-|   Receive                                                |  Transmit
        \\ face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs drop fifo colls carrier compressed
        \\    lo:  123456     100    0    0    0     0          0         0   123456     100    0    0    0     0       0          0
        \\wlp2s0: 98765432  65432    0    0    0     0          0         0  1234567    9876    0    0    0     0       0          0
    );
    try testing.expectEqual(@as(usize, 2), n.len);
    try testing.expectEqualStrings("wlp2s0", n[1].name);
    try testing.expectEqual(@as(u64, 9876), n[1].tx_pk);
    try testing.expectEqualStrings("/system.slice/demo.service", lx.parseCgroupPath("0::/system.slice/demo.service\n").?);
    try testing.expectEqualStrings("demo.service", lx.unitOf("/system.slice/demo.service").?);
    try testing.expectEqualStrings("app.scope", lx.unitOf("/user.slice/user-1000.slice/user@1000.service/app.scope").?);
    try testing.expect(lx.unitOf("/user.slice/user-1000.slice/session-2.scope") == null);
    try testing.expectEqualStrings("0a1b2c", lx.containerOf("/system.slice/docker-0a1b2c.scope").?);
    try testing.expect(lx.containerOf("/system.slice/docker-xyz.scope") == null);
    const f = lx.parseFdinfo("pos:\t0\ndrm-driver:\tamdgpu\ndrm-pdev:\t0000:03:00.0\ndrm-client-id:\t7\ndrm-engine-gfx:\t5000 ns\ndrm-engine-compute:\t1000 ns\ndrm-engine-capacity-gfx:\t2\ndrm-memory-vram:\t4 MiB\n").?;
    try testing.expectEqualStrings("0000:03:00.0", f.pdev);
    try testing.expectEqual(@as(u64, 6000), f.busy_ns);
    try testing.expectEqual(@as(u64, 4 << 20), f.mem);
    try testing.expect(lx.parseFdinfo("pos:\t0\nflags:\t02\n") == null);
}

test "sysinfo linux: the host, the CPU, the memory, and the process table" {
    if (!on_linux) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    _ = try eval(&it, "set s [ztcl::sysinfo sample]");
    try testing.expectEqualStrings("1", try eval(&it, "expr {[dict get $s host cores] == [llength [dict get $s cpu cores]] && [dict get $s host cores] > 0}"));
    try testing.expectEqualStrings("user system idle iowait other", try eval(&it, "dict keys [dict get $s cpu total]"));
    try testing.expectEqualStrings("1", try eval(&it, "expr {[dict get $s uptime] > 0 && [llength [dict get $s cpu load]] == 3}"));
    try testing.expectEqualStrings("1", try eval(&it,
        \\dict with s mem {}
        \\expr {$total > 0 && $used > 0 && $used <= $total && $avail == $total - $used}
    ));
    try testing.expectEqualStrings("pid ppid name user state cpu_ns rss vsz threads nice start cgroup cmd", try eval(&it, "dict get $s procs cols"));
    // This test process is in the table with its numbers, and process 1
    // has a parent of 0.
    const set_pid = try std.fmt.allocPrint(testing.allocator, "set p {d}", .{std.os.linux.getpid()});
    defer testing.allocator.free(set_pid);
    _ = try eval(&it, set_pid);
    try testing.expectEqualStrings("1 1 1 1", try eval(&it,
        \\set s [ztcl::sysinfo sample -parts procs -detail $p]
        \\foreach r [dict get $s procs rows] { if {[lindex $r 0] == $p} { set me $r }; if {[lindex $r 0] == 1} { set one $r } }
        \\foreach c [dict get $s procs cols] v $me { set f($c) $v }
        \\list [expr {$f(rss) > 0 && $f(threads) >= 1 && $f(start) > 0}] [expr {$f(cmd) ne ""}] [expr {$f(user) ne ""}] [expr {[lindex $one 1] == 0}]
    ));
    // A process with no -detail has no command line.
    try testing.expectEqualStrings("", try eval(&it, "lindex [dict get [ztcl::sysinfo sample -parts procs] procs rows] 0 end"));
    // The volume of / has space, and lo has counters.
    try testing.expectEqualStrings("1", try eval(&it, "set s [ztcl::sysinfo sample -parts {fs net}]; expr {![dict exists $s fs /] || [dict get $s fs / size] >= [dict get $s fs / free]}"));
    try testing.expectEqualStrings("rx_b tx_b rx_pk tx_pk", try eval(&it, "dict keys [dict get $s net lo]"));
}

fn signalHost(it: *tcl.Interp) !void {
    try it.init(testing.allocator);
    errdefer it.deinit();
    try it.allow(@backingInt(Cap.signal));
}

test "sysinfo signal: absent by default and apart from sysinfo" {
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    try testing.expect(it.findCommand("ztcl::sysinfo::signal") == null);
    try testing.expect(it.findCommand("ztcl::sysinfo::nice") == null);
    var only: tcl.Interp = undefined;
    try signalHost(&only);
    defer only.deinit();
    try testing.expect(only.findCommand("ztcl::sysinfo::sample") == null);
    try testing.expectEqualStrings(
        "unknown or ambiguous subcommand \"sample\": must be nice or signal",
        try eval(&only, "catch {ztcl::sysinfo sample} m; set m"),
    );
}

test "sysinfo signal: the errors" {
    var it: tcl.Interp = undefined;
    try signalHost(&it);
    defer it.deinit();
    // A PID of 0 or less never reaches kill(2): it would reach a group.
    for ([_][]const u8{ "0", "-1" }) |pid| {
        var buf: [96]u8 = undefined;
        const want = try std.fmt.bufPrint(&buf, "bad process id \"{s}\": must be a process id greater than 0", .{pid});
        var sbuf: [64]u8 = undefined;
        try testing.expectEqualStrings(want, try eval(&it, try std.fmt.bufPrint(&sbuf, "catch {{ztcl::sysinfo signal {s} TERM}} m; set m", .{pid})));
    }
    try testing.expectEqualStrings(
        "bad signal \"FOO\": must be HUP, INT, QUIT, KILL, USR1, USR2, ALRM, TERM, CONT, STOP, TSTP, or WINCH",
        try eval(&it, "catch {ztcl::sysinfo signal 12 FOO} m; set m"),
    );
    try testing.expectEqualStrings(
        "bad nice value \"20\": must be from -20 to 19",
        try eval(&it, "catch {ztcl::sysinfo nice 12 20} m; set m"),
    );
    try testing.expectEqualStrings(
        "wrong # args: should be \"ztcl::sysinfo::signal pid name\"",
        try eval(&it, "catch {ztcl::sysinfo signal 12} m; set m"),
    );
}

test "sysinfo signal linux: TERM ends a child, and nice changes the priority" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    const linux = std.os.linux;
    var it: tcl.Interp = undefined;
    try signalHost(&it);
    defer it.deinit();
    const r = linux.fork();
    if (linux.errno(r) != .SUCCESS) return error.SkipZigTest;
    const child: i32 = @intCast(r);
    if (child == 0) {
        // The child makes raw calls only, then waits for a signal.
        while (true) _ = linux.pause();
    }
    var buf: [96]u8 = undefined;
    try testing.expectEqualStrings("", try eval(&it, try std.fmt.bufPrint(&buf, "ztcl::sysinfo nice {d} 7", .{child})));
    const prio = linux.syscall2(.getpriority, 0, @intCast(child));
    // The raw call gives 20 - nice.
    try testing.expectEqual(@as(usize, 13), prio);
    try testing.expectEqualStrings("", try eval(&it, try std.fmt.bufPrint(&buf, "ztcl::sysinfo signal {d} SIGTERM", .{child})));
    var buf2: [96]u8 = undefined;
    var status: i32 = 0;
    _ = linux.waitpid(child, &status, 0);
    const s: u32 = @bitCast(status);
    try testing.expect(linux.W.IFSIGNALED(s));
    try testing.expectEqual(linux.SIG.TERM, linux.W.TERMSIG(s));
    // The child is gone: the error of the OS.
    try testing.expectEqualStrings(
        try std.fmt.bufPrint(&buf, "{{no such process \"{d}\"}} {{POSIX ESRCH {{no such process}}}}", .{child}),
        try eval(&it, try std.fmt.bufPrint(&buf2, "catch {{ztcl::sysinfo signal {d} TERM}} m; list $m $::errorCode", .{child})),
    );
}

test "sysinfo on Linux: more mounts than places, and one that never answers (#2680)" {
    if (comptime !on_linux) return error.SkipZigTest;
    const fake = struct {
        var open: std.atomic.Value(bool) = .init(false);
        var calls: std.atomic.Value(u32) = .init(0);
        fn call(path: [*:0]const u8, sf: *lx.Statfs) bool {
            _ = calls.fetchAdd(1, .acq_rel);
            const away = std.mem.eql(u8, std.mem.span(path), "/away");
            while (away and !open.load(.acquire)) testing.io.sleep(.fromMilliseconds(1), .awake) catch {};
            sf.blocks = path[2];
            return true;
        }
    };
    var points: [41][]const u8 = @splat("/a");
    points[7] = "/away";
    points[40] = "/z";
    var answers: [41]lx.Answer = undefined;
    for (0..2) |round| {
        lx.askAll(&points, &answers, 300, fake.call);
        for (answers, 0..) |r, i| {
            if (i != 7) try testing.expect(r == .room);
        }
        try testing.expect(if (round == 0) answers[7] == .late else answers[7] == .waits);
    }
    try testing.expectEqual(@as(u32, 81), fake.calls.load(.acquire));
    // The answer that comes late gives its place back.
    fake.open.store(true, .release);
    for (0..500) |_| {
        lx.askAll(points[7..8], answers[7..8], 300, fake.call);
        if (answers[7] == .room) break;
        try testing.io.sleep(.fromMilliseconds(1), .awake);
    } else return error.NoAnswer;
}
