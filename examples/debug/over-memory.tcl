# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# A script that runs over its memory limit. lookup keeps each result in
# the array cache and never drops one, so the cache grows with each new
# key.
# Use: ztcl --mem 10000000 --report over-memory.tcl
proc lookup {key} {
    global cache
    if {![info exists cache($key)]} {
        set cache($key) [string repeat $key 40]
    }
    return $cache($key)
}
for {set i 0} {$i < 100000} {incr i} {
    lookup item-$i
}
puts "cached: [array size cache]"
