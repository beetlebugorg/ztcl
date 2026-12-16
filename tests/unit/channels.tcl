# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# The cases of the channels: the line ends of the input.

test {gets and read in the mode auto drop an LF that comes after the CR in a later read} {
    lassign [chan pipe] r w
    fconfigure $w -translation binary -buffering none
    fconfigure $r -translation auto -blocking 0
    puts -nonewline $w "a\r"
    set out [list [gets $r]]
    puts -nonewline $w "\nbc\r"
    lappend out [read $r]
    puts -nonewline $w "\nd\n"
    lappend out [gets $r] [gets $r]
    close $w
    close $r
    set out
} {a {bc
} d {}} -allow channels
