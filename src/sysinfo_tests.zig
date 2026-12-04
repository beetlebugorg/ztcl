//! Tests of `ztcl::sysinfo` (`sysinfo.zig`, `sysinfo_macos.zig`,
//! `sysinfo_linux.zig`): the options, the shape of a sample, and on
//! macOS and Linux the numbers of the host against the ones of the
//! system and of the process itself.
//!
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const tcl = @import("ztcl.zig");
const testing = std.testing;
const Cap = tcl.interp.Capability;
const on_mac = builtin.os.tag == .macos;
const on_linux = builtin.os.tag == .linux;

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

test "sysinfo linux: the host, the CPU, and the memory" {
    if (!on_linux) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    _ = try eval(&it, "set s [ztcl::sysinfo sample -parts {host uptime cpu mem}]");
    try testing.expect(std.mem.startsWith(u8, try eval(&it, "dict get $s host kernel"), "Linux "));
    try testing.expectEqualStrings("1", try eval(&it, "expr {[dict get $s host cores] == [llength [dict get $s cpu cores]] && [dict get $s host cores] > 0}"));
    try testing.expectEqualStrings("1", try eval(&it, "expr {[dict get $s uptime] > 0}"));
    try testing.expectEqualStrings("user system idle iowait other", try eval(&it, "dict keys [dict get $s cpu total]"));
    // The line `cpu` of /proc/stat is the sum of the cores, read at the
    // same time; the kernel rounds each core, so allow a tick of each.
    try testing.expectEqualStrings("1", try eval(&it,
        \\set sum 0
        \\foreach c [dict get $s cpu cores] { incr sum [dict get $c idle] }
        \\expr {abs($sum - [dict get $s cpu total idle]) <= 10000000 * [llength [dict get $s cpu cores]] && $sum > 0}
    ));
    try testing.expectEqualStrings("3", try eval(&it, "llength [dict get $s cpu load]"));
    try testing.expectEqualStrings("1", try eval(&it, "expr {[dict exists $s cpu freq] || [dict exists $s missing cpu.freq]}"));
    try testing.expectEqualStrings("1", try eval(&it,
        \\dict with s mem {}
        \\expr {$total > 0 && $used > 0 && $used <= $total && $avail == $total - $used}
    ));
}

test "sysinfo linux: the process table has this process" {
    if (!on_linux) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    const set_pid = try std.fmt.allocPrint(testing.allocator, "set p {d}", .{std.os.linux.getpid()});
    defer testing.allocator.free(set_pid);
    _ = try eval(&it, set_pid);
    const got = try eval(&it,
        \\set s [ztcl::sysinfo sample -parts procs -detail $p]
        \\set cols [dict get $s procs cols]
        \\foreach r [dict get $s procs rows] { if {[lindex $r 0] == $p} { set me $r } }
        \\foreach c $cols v $me { set f($c) $v }
        \\list [llength $cols] [expr {[llength [dict get $s procs rows]] > 1}] [expr {$f(cpu_ns) >= 0}] [expr {$f(rss) > 0}] [expr {$f(threads) >= 1}] [expr {$f(start) > 0}] [expr {$f(cmd) ne ""}] [string is integer -strict $f(read_b)] $f(energy_nj) $f(state)
    );
    // The test runner is running, so its state is R.
    try testing.expectEqualStrings("15 1 1 1 1 1 1 1 {} R", got);
    try testing.expectEqualStrings("pid ppid name user state cpu_ns rss vsz threads nice start energy_nj read_b write_b cmd", try eval(&it, "set cols"));
    try testing.expectEqualStrings("1", try eval(&it, "dict exists $s missing procs.energy_nj"));
    // Process 1 is in the table, with no parent.
    try testing.expectEqualStrings("0", try eval(&it, "foreach r [dict get $s procs rows] { if {[lindex $r 0] == 1} { set one $r } }; lindex $one 1"));
    // A process with no -detail has no command line.
    try testing.expectEqualStrings("", try eval(&it, "lindex [dict get [ztcl::sysinfo sample -parts procs] procs rows] 0 end"));
}

test "sysinfo linux: the volumes, the disks, the network, and the pressure" {
    if (!on_linux) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    _ = try eval(&it, "set s [ztcl::sysinfo sample -parts {fs disks net sensors power gpus os_extra}]");
    try testing.expectEqualStrings("1", try eval(&it,
        \\set good 1
        \\dict for {point m} [dict get $s fs] {
        \\    if {[dict keys $m] ne {size free type dev} || [dict get $m size] < [dict get $m free]} { set good 0 }
        \\}
        \\set good
    ));
    try testing.expectEqualStrings("1", try eval(&it,
        \\set good 1
        \\dict for {d m} [dict get $s disks] { if {[dict keys $m] ne {read_b write_b read_ops write_ops busy_ns}} { set good 0 } }
        \\set good
    ));
    // The loopback interface is up on each Linux.
    try testing.expectEqualStrings("rx_b tx_b rx_pk tx_pk", try eval(&it, "dict keys [dict get $s net lo]"));
    try testing.expectEqualStrings("1", try eval(&it, "dict exists $s missing gpus"));
    try testing.expectEqualStrings("1", try eval(&it, "dict exists $s os_extra linux"));
    try testing.expectEqualStrings("1", try eval(&it, "expr {[dict exists $s os_extra linux pressure] || [dict exists $s missing os_extra.linux.pressure]}"));
    try testing.expectEqualStrings("1", try eval(&it, "expr {[dict exists $s power battery] || [dict exists $s missing power.battery]}"));
}
