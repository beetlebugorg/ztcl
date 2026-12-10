# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# A good plugin: it makes the first letter of each word upper case.
proc run {text} {
    set out {}
    foreach line [split $text \n] {
        set words {}
        foreach w [split $line " "] { lappend words [string totitle $w] }
        lappend out [join $words " "]
    }
    return [join $out \n]
}
