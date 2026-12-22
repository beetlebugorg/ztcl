# Hyphenates words with the patterns of a file, for a language that is
# not in ztcl.
#
#   ztcl --allow file,channels hyphenate.tcl FILE.pat.txt WORD ...
#
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
package require ztcl::typeset

set f [open [lindex $argv 0]]
fconfigure $f -encoding utf-8
set patterns [read $f]
close $f
foreach word [lrange $argv 1 end] {
    puts [ztcl::typeset hyphenate $word -patterns $patterns]
}
