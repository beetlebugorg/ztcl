# The default count limit of the level interp (ztcl#1270): 100 threads
# start, answer, and end with no flag.
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

set ts {}
for {set i 0} {$i < 100} {incr i} {lappend ts [thread::create -joinable {thread::wait}]}
test count-1 {llength $ts} 100
set sum 0
foreach t $ts {incr sum [thread::send $t {expr 1}]}
test count-2 {set sum} 100
foreach t $ts {thread::release $t}
set codes 0
foreach t $ts {incr codes [thread::join $t]}
test count-3 {set codes} 0
test count-4 {llength [thread::names]} 1
done
