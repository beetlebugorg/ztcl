# The wait of the main thread ends when each other thread is idle: it
# waits for a message with no timer, no channel handler, and no script
# that runs (ztcl#1254). A thread with work keeps the wait.
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

# An idle thread: the wait of the main thread ends at once.
test idle-1 {set t [thread::create]; thread::wait; thread::release $t; set x ok} ok
test idle-2 {set t [thread::create {thread::wait}]; thread::wait; thread::release $t; set x ok} ok
test idle-3 {set t [thread::create {vwait forever}]; thread::wait; thread::release $t; set x ok} ok
# vwait of the main thread with only idle threads: no message can come.
test idle-4 {set t [thread::create]; set r [catch {vwait ::never} m]; thread::release $t; list $r $m} {1 {can't wait for variable "::never": would wait forever}}

# A timer of the thread: the wait ends after the timer and its script.
tsv::set idle timer 0
test busy-1 {
    set t [thread::create {after 200 {tsv::set idle timer 1}; vwait forever}]
    thread::wait
    thread::release $t
    tsv::get idle timer
} 1
# A queued script: the wait ends after it ran.
tsv::set idle queued 0
test busy-2 {
    set t [thread::create]
    thread::send -async $t {after 200; tsv::set idle queued 1}
    thread::send -async $t {tsv::incr idle queued}
    thread::wait
    thread::release $t
    tsv::get idle queued
} 2
# A script of the start: the wait ends after it.
tsv::set idle start 0
test busy-3 {
    set t [thread::create {after 200; tsv::set idle start 1; thread::wait}]
    thread::wait
    thread::release $t
    tsv::get idle start
} 1
# A result that comes back to the main thread is a message of its own
# queue: vwait gets it.
test busy-4 {
    set t [thread::create]
    thread::send -async $t {after 100; expr {6 * 7}} ::r
    vwait ::r
    thread::release $t
    set ::r
} 42
done
