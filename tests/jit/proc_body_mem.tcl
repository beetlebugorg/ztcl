# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# jit-diff-flags: --mem 3000000
# Differential test: the memory limit trips inside a hot recursive proc
# body of tier 2 (docs/dev/tier2-procs.md). Each mode must stop at the
# same command with the same error.
proc grow {n acc} {
    if {$n == 0} { return [string length $acc] }
    return [grow [expr {$n - 1}] [string repeat $acc 2]]
}
for {set i 0} {$i < 50} {incr i} { grow 8 ab }
puts [grow 8 ab]
puts [catch {grow 40 ab} msg]
puts $msg
