# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Compute limit sweep of the op `lsplice` (#1657).
proc K {x y} {set x}
proc f {} { set l {a b c d}; for {set i 0} {$i < 4} {incr i} { set t [lindex $l $i]; set l [lreplace [K $l [set l {}]] $i $i [llength $l] $t] }; set l [linsert $l 0 [lindex $l end]]; return $l }
puts [f]
