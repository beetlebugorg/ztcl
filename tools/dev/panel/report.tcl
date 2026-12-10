# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The report of a run of ./dev check, drawn in ztk --headless with the
# code of the panel (./dev report, tools/dev/report.tcl):
#
#   ztk --headless --allow exec,env,event,file report.tcl RUN OUT ?BASE?
#
# It reads the run RUN, writes to the folder OUT, and links the pictures
# of the summary under the URL BASE.
#
# For each check of the run it draws a card on a canvas: the mark of the
# state, the time and the peak memory, the bar of the cases, the reason
# and the signature of a failure, and a graph of each metric over the
# last runs (chart.tcl). ztk::snapshot makes a PNG of the canvas. The
# panel itself, with the results of the run, is the first picture.

lassign $argv run out base
set argv0 report
source [file join [file dirname [file normalize [info script]]] main.tcl]

set base [string trimright $base /]
set link [expr {$base eq "" ? "" : "$base/"}]
file mkdir $out/checks $out/shots $out/run

proc save {widget path} {
    update
    set f [open $path wb]
    puts -nonewline $f [binary decode base64 [ztk::snapshot $widget]]
    close $f
}

proc colors {} {
    set d [dict create]
    foreach k {fg muted faint border accent ok bad card bg run} {dict set d $k [dict get $::tok $k]}
    return $d
}

# The text of a number of bytes in KiB, as MiB or GiB.
proc kib {n} {
    if {$n >= 1048576} {return [format "%.1f GiB" [expr {$n / 1048576.0}]]}
    if {$n >= 1024} {return [format "%d MiB" [expr {$n / 1024}]]}
    return "$n KiB"
}

# A sparkline of values in block characters, for the table of Markdown.
proc spark {values} {
    if {[llength $values] < 2} {return ""}
    set lo [tcl::mathfunc::min {*}$values]
    set hi [tcl::mathfunc::max {*}$values]
    set blocks [split ▁▂▃▄▅▆▇█ ""]
    join [lmap v [lrange $values end-11 end] {
        lindex $blocks [expr {$hi == $lo ? 3 : int(round(7.0 * ($v - $lo) / ($hi - $lo)))}]
    }] ""
}

# Draws the card of one check on the canvas, and gives its height.
proc card {c name r} {
    set col [colors]
    set W 720
    $c delete all
    set state [dict get $r state]
    set color [dict get $col [dict get {ok ok fail bad skip muted run run} $state]]
    $c create rectangle 0 0 $W 2000 -fill [dict get $col card] -outline ""
    $c create oval 16 18 28 30 -fill $color -outline ""
    $c create text 38 24 -anchor w -text $name -font {Inter 14 bold} -fill [dict get $col fg]
    set info [dict get [panel::checks] $name]
    $c create text [expr {[font measure {Inter 14 bold} $name] + 50}] 25 -anchor w \
        -text [dict get $info area] -font {Inter 11} -fill [dict get $col muted]
    set right "$::word($state)  ·  [dict get $r secs] s"
    if {[dict exists $r metrics peak-memory]} {append right "  ·  peak [lindex [dict get $r metrics peak-memory] 0] MiB"}
    $c create text [expr {$W - 16}] 24 -anchor e -text $right -font {Inter 11} -fill $color
    set y 44
    if {[dict get $info about] ne ""} {
        set id [$c create text 16 $y -anchor nw -width [expr {$W - 32}] -text [dict get $info about] \
            -font {Inter 11} -fill [dict get $col muted]]
        set y [expr {[lindex [$c bbox $id] 3] + 10}]
    }
    if {$state eq "fail"} {
        set story [panel::failure $name]
        set id [$c create text 16 $y -anchor nw -width [expr {$W - 32}] -font {"JetBrains Mono" 10} \
            -fill [dict get $col bad] -text "[dict get $r reason]\nsignature [dict get $r sig]  $story"]
        set y [expr {[lindex [$c bbox $id] 3] + 10}]
    }
    set cases [dict get $r cases]
    if {[llength $cases]} {
        set n(ok) 0; set n(fail) 0; set n(skip) 0
        foreach k $cases {incr n([lindex $k 1])}
        set total [llength $cases]
        set x 16
        foreach s {ok fail skip} {
            set w [expr {($W - 32) * $n($s) / double($total)}]
            if {$w > 0} {$c create rectangle $x $y [expr {$x + $w}] [expr {$y + 8}] -outline "" \
                -fill [dict get $col [dict get {ok ok fail bad skip faint} $s]]}
            set x [expr {$x + $w}]
        }
        incr y 14
        $c create text 16 $y -anchor nw -font {Inter 11} -fill [dict get $col fg] \
            -text "$n(ok) passed  ·  $n(fail) failed  ·  $n(skip) skipped"
        incr y 20
        foreach k [lrange [lsearch -all -inline -index 1 $cases fail] 0 4] {
            $c create text 24 $y -anchor nw -font {"JetBrains Mono" 10} -fill [dict get $col bad] \
                -text "✗ [lindex $k 0]  [string range [lindex $k 2] 0 70]"
            incr y 16
        }
        incr y 6
    }
    set i 0
    dict for {m s} [panel::series $name 30 $::run] {
        set x [expr {$i % 2 ? 368 : 16}]
        if {$i && $i % 2 == 0} {incr y 112}
        chart::line $c $x $y 336 100 $m [dict get $s unit] [dict get $s values] $col
        incr i
    }
    if {$i} {incr y 112}
    return [expr {$y + 8}]
}

toplevel .card
canvas .card.c -width 720 -height 400 -highlightthickness 0 -borderwidth 0
pack .card.c
wm geometry .card 720x400

# The panel with the results of the run.
update
after 600
save . $out/panel.png

set events [dev::events::read $run]
set names {}
foreach e $events {if {[lindex $e 1] eq "end"} {lappend names [lindex $e 2]}}
set totals [dict create ok 0 fail 0 skip 0]
set rows {}
set failed {}
foreach name $names {
    set r [panel::recordsIn $run $name]
    dict incr totals [dict get $r state]
    set h [card .card.c $name $r]
    .card.c configure -height $h
    wm geometry .card 720x$h
    save .card.c $out/checks/$name.png
    foreach s [dict get $r shots] {
        lassign $s path hash title
        if {![file exists $path]} continue
        file mkdir $out/shots/$name
        file copy -force $path $out/shots/$name/[file tail $path]
    }
    lappend rows [list $name $r]
    if {[dict get $r state] eq "fail"} {lappend failed [list $name $r]}
}
file copy -force [dev::path .dev runs $run events.tsv] $out/run/events.tsv
foreach f [glob -nocomplain [dev::path .dev runs $run]/*.log] {file copy -force $f $out/run/}

# ---- The summary ---------------------------------------------------------

set first [lindex $events 0 0]
set last [lindex $events end 0]
set md "## ztcl checks: ✓ [dict get $totals ok] passed · ✗ [dict get $totals fail] failed · – [dict get $totals skip] skipped · [expr {($last - $first) / 60000}] min\n\n"
append md "!\[The dev panel with the results of the run\](${link}panel.png)\n\n"
if {[llength $failed]} {
    append md "### Failures\n\n| Check | Reason | Signature |\n|---|---|---|\n"
    foreach f $failed {
        lassign $f name r
        set story [panel::failure $name]
        append md "| `$name` | [string map {| \\|} [dict get $r reason]] | `[dict get $r sig]` $story |\n"
    }
    append md \n
}
append md "### Checks\n\n| | Check | Time | Peak | Cases | Metrics |\n|---|---|---|---|---|---|\n"
foreach row $rows {
    lassign $row name r
    set mark [dict get {ok ✓ fail ✗ skip – run ●} [dict get $r state]]
    set series [panel::series $name 12 $run]
    set time "[dict get $r secs] s"
    if {[dict exists $series time]} {append time " [spark [dict get $series time values]]"}
    set peak [expr {[dict exists $r metrics peak-memory] ? "[lindex [dict get $r metrics peak-memory] 0] MiB" : ""}]
    set cases [dict get $r cases]
    set caseText [expr {[llength $cases] ? "[llength [lsearch -all -index 1 $cases ok]]/[llength $cases]" : ""}]
    set metrics [lmap {m s} $series {
        if {$m in {time peak-memory}} continue
        string cat $m " " [chart::short [lindex [dict get $s values] end]] [dict get $s unit] " " [spark [dict get $s values]]
    }]
    append md "| $mark | \[`$name`\](${link}checks/$name.png) | $time | $peak | $caseText | [join [lrange $metrics 0 2] {<br>}] |\n"
}
append md "\n"
foreach a [panel::areas] {
    set here [lmap row $rows {if {[dict get [panel::checks] [lindex $row 0] area] eq $a} {lindex $row 0} else continue}]
    if {![llength $here]} continue
    append md "<details><summary>$a: [llength $here] checks</summary>\n\n"
    foreach name $here {append md "!\[$name\](${link}checks/$name.png)\n"}
    append md "\n</details>\n\n"
}
dev::write $out/summary.md $md
exit 0
