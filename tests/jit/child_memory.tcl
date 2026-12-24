# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# jit-diff-flags: --allow interp --gc on
#
# The memory limit of a child does not count the list of a method that
# ended (ztcl#2624). A list has about 32 to 40 MB, and the limit has room
# for one. A method runs in a native command, and `my` runs one in a
# native command more. The original Tcl has no memory limit, so the
# expected output is written by hand.

foreach kind {one two} {
    foreach n {32000 36000 40000} {
        interp create c
        c eval {
            oo::class create Maker {
                method fill n {
                    set l {}
                    for {set i 0} {$i < $n} {incr i} {
                        lappend l [string repeat [format %c [expr {65 + $i % 26}]] 1000]
                    }
                    llength $l
                }
                method two n {my fill $n; my fill $n}
            }
            Maker create o
            proc one n {o fill $n}
            proc two n {o two $n}
        }
        interp limit c memory -value 64000000
        set got {}
        for {set i 0} {$i < 4} {incr i} {
            catch {c eval [list $kind $n]} m
            lappend got $m
        }
        puts "$kind: $got"
        interp delete c
    }
}
