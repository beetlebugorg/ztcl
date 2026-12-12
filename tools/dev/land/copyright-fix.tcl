# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The fixer of the check copyright for ./dev land: in each file of the
# arguments with an SPDX line of BSD-2-Clause and no copyright line, it
# adds "Copyright (c) 2026 Jeremy Collins" before the SPDX line, with the
# comment prefix of the SPDX line.
#
# Use: ztcl --allow file,channels,exec --tclsh tools/dev/land/copyright-fix.tcl FILE...

foreach f $argv {
    if {![file isfile $f]} continue
    set ch [open $f]
    set text [read $ch]
    close $ch
    if {[string first "Copyright (c)" $text] >= 0} continue
    if {![regexp -indices -line {^(.*)SPDX-License-Identifier: BSD-2-Clause} $text all prefix]} continue
    set at [lindex $all 0]
    set pre [string range $text {*}$prefix]
    set text "[string range $text 0 $at-1]${pre}Copyright (c) 2026 Jeremy Collins\n[string range $text $at end]"
    set ch [open $f w]
    puts -nonewline $ch $text
    close $ch
    puts "copyright: $f"
}
