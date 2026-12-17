# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Compute limit sweep: a loop at the top level stops at the same unit
# with the JIT as with no JIT (#629).
set s 0
for {set i 0} {$i < 300} {incr i} { set s [expr {$s + $i}] }
puts $s
