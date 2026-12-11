# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Runs after a test file. Prints the reason for each skipped test and
# the counts, also for a file that stops before its cleanupTests.
# tt_after, when set, is a script that runs first.
if {[info exists tt_after]} {catch $tt_after}
foreach why [lsort [array names tt_why]] {
    puts "skipped\t$why\t$tt_why($why)"
}
puts "pass $tt_pass fail $tt_fail skip $tt_skip"
