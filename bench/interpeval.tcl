#: allow interp
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Runs a pure list with a long word in a safe child with interp eval,
# as a docs site sends each page to its hooks (ztcl#2114).
set c [interp create -safe]
interp eval $c {proc f {a b page} {string length $page}}
set page [string repeat "<p>text of a page</p>\n" 2000]
set n 0
for {set i 0} {$i < 3000} {incr i} {
    incr n [interp eval $c [list f $i x $page]]
}
puts $n
