# The path slots of tcl.h, called from C by the commands of embed.c, for
# tools/libztcl/check.tcl. The output is the same on libtcl8.6.
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
set paths {a a/b /a/b /a//b/ ~ ~/a a/~b ./~b {} . ../a}
set joins {{a b} {a /b} {/a b c} {a ~b} {a ./~b} {a {} b} {a/ b/} {/ a} {}}
if {$tcl_platform(platform) eq "windows"} {
    lappend paths C: C:/ C:a C:/a/b {C:\a\b} {a\b} {\a\b} {~\a} c:a/b "C:\\"
    lappend joins {C: a} {C:/ a} {a C:b} {a C:/b} {C:/a {\b}} {{a\b} c} {C:/a ..} {c: x y}
}
foreach p $paths {
    puts [list split $p [fsplit $p]]
}
foreach j $joins {
    puts [list join $j [fjoin $j]]
}
puts [list cwd [expr {[fcwd] eq [pwd]}]]
# `cd` moves the folder of the process, so Tcl_FSGetCwd of C sees it
# (ztcl#1635).
set here [pwd]
cd ..
puts [list cwd-after-cd [expr {[fcwd] eq [pwd] && [pwd] ne $here}]]
cd $here
puts [list cwd-back [expr {[fcwd] eq $here}]]
