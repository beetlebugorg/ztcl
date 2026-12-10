# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#! Usage Dashboard: a ztk window that shows a usage report of host.tcl.
#!
#! The top of the window has one bar for each tenant: the units used out
#! of the budget. The bottom has one row for each job, with its status,
#! its compute units, and its peak memory. The window reads only the
#! report file, so it shows the same picture for the same report.
#!
#!   ztk --root DIR dashboard.tcl REPORT.json

package require ztcl::json
set f [open [lindex $argv 0]]
set report [ztcl::json parse [read $f]]
close $f

proc group {n} {
    # 1234567 -> 1,234,567
    set s [string reverse $n]
    regsub -all {(\d{3})(?=\d)} $s {\1,} s
    return [string reverse $s]
}

wm title . "Usage Dashboard"
ttk::frame .top -padding 8
ttk::label .top.title -text "Usage by tenant" -font {TkHeadingFont 14 bold}
ttk::label .top.iso -text "isolation: [dict get $report isolation]"
pack .top.title -side left
pack .top.iso -side right
canvas .bars -width 720 -height [expr {30 + 46 * [llength [dict get $report tenants]]}] -background white -highlightthickness 0
ttk::treeview .jobs -columns {seq tenant job status cap units mem} -show headings -height [llength [dict get $report jobs]]
foreach {c w t} {seq 40 "#" tenant 80 Tenant job 150 Job status 110 Status cap 100 Cap units 100 Units mem 120 "Peak memory"} {
    .jobs heading $c -text $t
    .jobs column $c -width $w -anchor [expr {$c in {cap units mem seq} ? "e" : "w"}]
}
pack .top -fill x
pack .bars -fill x -padx 8
pack .jobs -fill both -expand 1 -padx 8 -pady 8

set colors {ok #1a7f37 refused #8250df compute-limit #b35900 memory-limit #b35900 error #c0392b}
foreach {s c} $colors { .jobs tag configure $s -foreground $c }
foreach j [dict get $report jobs] {
    .jobs insert {} end -tags [dict get $j status] -values [list [dict get $j seq] [dict get $j tenant] [dict get $j job] \
        [dict get $j status] [group [dict get $j cap]] [group [dict get $j units]] [group [dict get $j mem_peak]]]
}

set y 16
set x0 110
set w 520
foreach t [dict get $report tenants] {
    set used [dict get $t used]
    set budget [dict get $t budget]
    set frac [expr {min(1.0, double($used) / $budget)}]
    .bars create text 12 [expr {$y + 13}] -text [dict get $t tenant] -anchor w -font {TkDefaultFont 11 bold}
    .bars create rectangle $x0 $y [expr {$x0 + $w}] [expr {$y + 26}] -fill #e8edf3 -outline ""
    set fill [expr {$frac > 0.8 ? "#d64545" : "#3b82c4"}]
    .bars create rectangle $x0 $y [expr {$x0 + $w * $frac}] [expr {$y + 26}] -fill $fill -outline ""
    .bars create text [expr {$x0 + $w + 8}] [expr {$y + 13}] -anchor w \
        -text "[format %.1f [expr {100 * $frac}]]%"
    .bars create text $x0 [expr {$y + 36}] -anchor w -fill #555 \
        -text "[group $used] of [group $budget] units, [dict get $t jobs] jobs, [dict get $t refused] refused"
    incr y 46
}
