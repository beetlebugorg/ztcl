# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#! CSV Report: the window of csv-report. Drop a CSV file on the window, or
#! give its path as the argument. The window shows the spending of each
#! category as bars on a canvas and the sums by month in a table. The
#! parsing and the sums are the procs of csvlib.tcl, the same as the
#! command line tool.
#!
#!   ztk csv-window.tcl ?FILE.csv? ?-drop FILE.csv? ?-shot?
#!
#! -drop sends the virtual event of a drop of the file to the drop area,
#! with `event generate`, so a headless test runs the same binding as a
#! drop from a file manager.
#!
#! ztk turns on file, channels, and clock. The window reads the dropped
#! file only. -shot loads the file, draws, and prints the
#! summary, for the headless screenshot of the tests.

source [file join [file dirname [file normalize [info script]]] csvlib.tcl]

wm title . "CSV Report"
ttk::frame .top -padding 8
ttk::label .top.title -text "CSV Report" -font {TkHeadingFont 14 bold}
ttk::label .top.file -textvariable ::file_text
pack .top.title -side left
pack .top.file -side right
label .drop -text "Drop a CSV file here" -relief groove -height 2 -background #eef3fb
canvas .bars -width 520 -height 220 -background white -highlightthickness 0
ttk::treeview .months -columns {month sum} -show headings -height 5
.months heading month -text Month
.months heading sum -text Sum
ttk::label .summary -textvariable ::summary -padding 6
pack .top -fill x
pack .drop -fill x -padx 8
pack .summary -anchor w -padx 8
pack .bars -fill both -expand 1 -padx 8 -pady 4
pack .months -fill x -padx 8 -pady {0 8}

set ::file_text "no file"
set ::summary ""

tkdnd::drop_target register .drop DND_Files
bind .drop <<Drop:DND_Files>> {load_file [lindex %D 0]}

proc load_file {path} {
    if {[catch {
        set f [open $path]
        set text [read $f]
        close $f
        set r [report::build [csv::parse $text]]
    } err]} {
        set ::summary "Cannot read [file tail $path]: $err"
        return
    }
    set ::file_text [file tail $path]
    set income 0
    dict for {k v} [dict get $r by_category] { if {$v > 0} { set income [expr {$income + $v}] } }
    set ::summary [format "%d rows, %d skipped. Income %.2f, net %s" [dict get $r rows] [dict get $r skipped] $income [dict get $r total]]
    draw_bars [dict get $r by_category]
    .months delete [.months children {}]
    dict for {m v} [dict get $r by_month] { .months insert {} end -values [list $m $v] }
}

# One bar for each category of spending, longest first, on one scale.
# Income goes in the summary line, so it does not shrink the bars.
proc draw_bars {cats} {
    .bars delete all
    set w [winfo width .bars]
    if {$w < 100} { set w [.bars cget -width] }
    set spend {}
    dict for {k v} $cats { if {$v < 0} { lappend spend $k [expr {-$v}] } }
    set spend [lsort -stride 2 -index 1 -real -decreasing $spend]
    set max 1
    foreach {k v} $spend { if {$v > $max} { set max $v } }
    set x0 130
    set len [expr {$w - $x0 - 90}]
    set y 12
    .bars create text 8 $y -text "Spending by category" -anchor w -font {TkDefaultFont 10 bold}
    incr y 16
    foreach {k v} $spend {
        .bars create text 8 [expr {$y + 9}] -text $k -anchor w
        .bars create rectangle $x0 $y [expr {$x0 + $len * $v / $max}] [expr {$y + 18}] -fill #d9534f -outline ""
        .bars create text [expr {$w - 8}] [expr {$y + 9}] -text [format %.2f $v] -anchor e
        incr y 26
    }
}

if {[set i [lsearch $argv -drop]] >= 0} {
    update
    event generate .drop <<Drop:DND_Files>> -data [list [file normalize [lindex $argv $i+1]]]
} elseif {[llength $argv] && [lindex $argv 0] ne "-shot"} {
    update
    load_file [file normalize [lindex $argv 0]]
}
# With -shot the script ends here. In a headless run the event loop then
# has no work, so the run ends, and ztk writes --screenshot. (An `exit`
# ends the process before ztk writes the file.)
if {"-shot" in $argv} {
    update
    puts $::summary
}
