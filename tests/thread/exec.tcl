# The capability exec in a thread of the level process: the programs
# start in the sandbox of the thread, and with -write they change only
# the listed paths (Linux and macOS).
# thread-tests-host-flags: --allow exec,channels,file,env
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

set here [pwd]
set caps {exec channels file event}
# tcl_platform is the same on each platform in ztcl, so the folder
# with a drive letter tells Windows.
set win [regexp {^[A-Za-z]:} $here]
set echo [expr {$win ? {cmd.exe /c echo hi} : {/bin/sh -c {echo hi}}}]
set shell [expr {$win ? "cmd.exe" : "/bin/sh"}]

# 1. Errors.
test exec-1 {catch {thread::create -write [list $here] {}} m; set m} {-write needs -files host}
test exec-2 {catch {thread::create -isolation process -files host -write {rel/path} {}} m; set m} {bad write path "rel/path": must be an absolute path}

if {[catch {thread::create -isolation process -files host -caps $caps} t opts]} {
    if {[lindex [dict get $opts -errorcode] 2] ni {LEVEL START}} {
        test exec-3 {set t} ok
    }
    puts "skip: $t"
} else {
    # 2. A program starts, and the files of the host are there.
    test exec-4 {string trim [thread::send $t [list exec {*}$echo]]} hi
    test exec-5 {catch {thread::create -isolation process -caps {exec}} m o; list $m [dict get $o -errorcode]} \
        {{exec in an isolated thread needs -files host} {ZTCL ISOLATION HOSTFILES}}
    test exec-6 {catch {thread::create -isolation process -files host -caps {channels file} -write [list $here]} m; set m} \
        {-write needs the exec capability in the thread and -isolation process}
    # 3. A program on a PTY in the thread.
    thread::send $t [list set shell $shell]
    test exec-7 {thread::send $t {
        set p [ztcl::pty spawn -env {PATH /usr/bin:/bin} $shell]
        fconfigure $p -blocking 0
        puts -nonewline $p "echo pty-ok\r"
        flush $p
        set o ""
        for {set i 0} {$i < 300 && [string first "pty-ok\r\n" $o] < 0} {incr i} {append o [read $p]; after 10}
        set pid [ztcl::pty pid $p]
        close $p
        list [string match *pty-ok* $o] [expr {$pid > 0}]
    }} {1 1}
    thread::release $t

    # 4. The write list.
    if {!$win} {
        file mkdir $here/in
        set t [thread::create -isolation process -files host -caps $caps -write [list $here/in]]
        test exec-8 {thread::send $t [list exec /bin/sh -c "echo a > $here/in/a.txt; cat $here/in/a.txt"]} a
        test exec-9 {list [catch {thread::send $t [list exec /bin/sh -c "echo b > $here/b.txt"]}] [file exists $here/b.txt]} {1 0}
        test exec-10 {thread::send $t {exec /bin/sh -c {cat /etc/hostname /dev/null > /dev/null; echo read-ok}}} read-ok
        thread::release $t
    } else {
        test exec-11 {catch {thread::create -isolation process -files host -caps $caps -write [list $here]} m; set m} \
            {-write is not available on Windows yet}
    }
}
done
