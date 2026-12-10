# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Writes the time of each entry of changes/ for the Changelog page of the
# site: one line for each file, with the name, a tab, and the ISO 8601 UTC
# time of the commit that added the file. A file that git does not know
# has the time of now. Both the local build (tools/docs/site.tcl) and the
# build of the site in CI run it.
#
# Use: ztcl --allow file,channels,exec --tclsh tools/docs/change-times.tcl ROOT OUT

lassign $argv root out
set now [clock format [clock seconds] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
set tsv {}
foreach f [lsort [glob -nocomplain -tails -directory [file join $root changes] *.md]] {
    if {$f eq "README.md"} { continue }
    set t ""
    catch {
        set t [string trim [exec env TZ=UTC git -C $root log --diff-filter=A -1 \
            --date=format-local:%Y-%m-%dT%H:%M:%SZ --format=%cd -- changes/$f]]
    }
    if {$t eq ""} { set t $now }
    append tsv $f \t $t \n
}
file mkdir [file dirname $out]
set ch [open $out w]
puts -nonewline $ch $tsv
close $ch
