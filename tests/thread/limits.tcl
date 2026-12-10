# The capability, max_threads, the memory limit of one thread, and cancel.
# thread-tests-flags: --allow interp --threads 8 --threads-process 1 --thread-compute 20000000 --thread-mem 67108864
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

set main [thread::id]

# 1. The capability is absent in a safe child and in a child of a thread.
interp create -safe sc
test cap-1 {sc eval {info commands thread::*}} {}
test cap-2 {sc eval {info commands tsv::*}} {}
interp delete sc
interp create c1
test cap-3 {c1 eval {info commands thread::*}} {}
interp delete c1
set t [thread::create]
test cap-4 {thread::send $t {interp create c; c eval {info commands thread::*}}} {}
test cap-5 {thread::send $t {llength [info commands thread::*]}} [llength [info commands thread::*]]
thread::release -wait $t

# 2. max_threads: the next create fails, and the count comes back after
# a join.
set ts {}
for {set i 0} {$i < 8} {incr i} {lappend ts [thread::create -joinable]}
testglob max-1 {thread::create} {!too many threads at the level interp: the limit is 8 (flag --threads)}
test max-1c {catch {thread::create}; set ::errorCode} {THREAD LIMIT interp}
set last [lindex $ts end]
thread::send $last {thread::release}
thread::join $last
test max-2 {set x [thread::create]; thread::release -wait $x} 0
foreach x [lrange $ts 0 end-1] {thread::send -async $x {thread::release}; thread::join $x}

# The level process has its own count (ztcl#1270): with
# --threads-process 1 the second process thread fails and names its
# level, and the threads of the level interp still start.
if {![catch {thread::create -isolation process -joinable {thread::wait}} p1]} {
    testglob max-p1 {thread::create -isolation process} {!too many threads at the level process: the limit is 1 (flag --threads-process)}
    test max-p2 {set x [thread::create]; thread::release -wait $x} 0
    thread::send -async $p1 {thread::release}
    thread::join $p1
}

# 3. The memory limit of one thread stops only that thread. The error
# goes to thread::errorproc and to the joiner. steps.tcl tests the step
# limit.
proc ::onerr {id info} {lappend ::errs [list $id [lindex [split $info \n] 0]]}
thread::errorproc ::onerr
set ::errs {}
set m [thread::create -joinable {set s x; while 1 {append s $s}}]
test mem-1 {thread::join $m} 1
test mem-2 {waitfor {llength $::errs}; lindex $::errs 0} [list $m {the thread used too much memory: its limit is -memory of thread::create, or --thread-mem}]

# -memory (ztcl#1268): a lower limit for one thread. Its error names the
# limit, and a value above the limit of the group gives that limit.
set ::errs {}
set m2 [thread::create -joinable -memory 4000000 {set s x; while 1 {append s $s}}]
test mem-3 {thread::join $m2} 1
test mem-4 {waitfor {llength $::errs}; lindex $::errs 0 1} {the thread used too much memory: its limit is -memory of thread::create, or --thread-mem}
test mem-5 {set t5 [thread::create -joinable -memory 4000000 {thread::wait}]; set r [thread::send $t5 {string length [string repeat x 1000000]}]; thread::release $t5; thread::join $t5; set r} 1000000
test mem-6 {thread::create -memory 0} {!bad memory limit "0": must be 1 or more}
test mem-7 {thread::create -memory x} {!expected integer but got "x"}
set big [thread::create -joinable -memory 999999999999 {set s x; while 1 {append s $s}}]
set ::errs {}
test mem-8 {thread::join $big} 1
# -stack (ztcl#1276): the stack of one thread. A deep recursion in a
# small stack stops with the error of the nesting limit, and the thread
# goes on.
set s1 [thread::create -stack 262144 {thread::wait}]
test stack-1 {thread::send $s1 {proc r {n} {r [expr {$n + 1}]}; catch {r 0} m; set m}} {too many nested evaluations (infinite loop?)}
test stack-2 {thread::send $s1 {expr {6 * 7}}} 42
thread::release $s1
# The most is 8 MiB on WebAssembly and 64 MiB on a native target.
testglob stack-3 {thread::create -stack 1000} {!bad stack size "1000": must be from 262144 to *}
test stack-4 {thread::create -stack x} {!expected integer but got "x"}
test stack-5 {thread::create -stack 262144 -isolation process} {!-stack needs -isolation interp}
test main-1 {expr {6 * 7}} 42

# 5. A thread passes its memory limit while 7 others run.
set ::errs {}
set run {}
for {set i 0} {$i < 7} {incr i} {
    lappend run [thread::create -joinable {
        set n 0
        while {![tsv::exists stop now]} {incr n; after 1}
        tsv::incr done n
    }]
}
set m [thread::create -joinable {set s x; while 1 {append s $s}}]
test mem7-1 {thread::join $m} 1
test mem7-2 {expr {[llength [thread::names]] >= 8}} 1
tsv::set stop now 1
foreach x $run {thread::join $x}
test mem7-3 {tsv::get done n} 7

# 6. thread::cancel of a thread in a bytecode loop, in a native loop, in
# vwait, in a mutex wait, and in a condition wait.
proc startloop {c script} {
    set ::started 0
    set sig "thread::send -async [thread::id] {set ::started 1}"
    thread::send -async $c [string map [list %S $sig] $script]
    vwait ::started
    after 20
}
set c [thread::create]
thread::send $c {set ::r {}}
set mx [thread::mutex create]
set cv [thread::cond create]
set cm [thread::mutex create]
thread::mutex lock $mx
foreach {name script} [list \
    bytecode {%S; while 1 {}} \
    native {%S; time {set x 1} 1000000000} \
    vwait {%S; vwait ::never} \
    mutex "%S; thread::mutex lock $mx" \
    cond "thread::mutex lock $cm; %S; thread::cond wait $cv $cm" \
] {
    startloop $c "set code \[catch {$script} msg\]; lappend ::r \[list $name \$code \$msg\]"
    thread::cancel $c
    test cancel-$name {waitfor {thread::send $c {llength $::r}}; thread::send $c {lindex $::r end}} [list $name 1 {eval canceled}]
    thread::send $c {set ::r {}}
}
thread::mutex unlock $mx
test cancel-cond-relock {thread::send $c [list thread::mutex unlock $cm]} {}
thread::release -wait $c
done
