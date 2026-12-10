# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The detail pane of the dev panel: the records of the check at the cursor
# in four tabs (docs/dev/dev-tool.md, the contract of a check).
#
#   Log       the output of the check; it follows the end while it runs
#   Cases     each case with its state and detail, the failures first
#   Metrics   a line chart of each metric over the last 30 runs (chart.tcl)
#   Shots     the pictures of the check, with a mark on the ones that changed
#
# The head has the name, the area, the description, and the story of a
# failure from its signature: new, again N, or flaky.

namespace eval side {
    variable shown ""
}

proc side::build {S} {
    w frame $S.head panehead
    L $S.head.t h2 "Log"
    w frame $S.head.grow grow
    L $S.head.story {} ""
    L $S.about muted "" -wraplength 360 -justify left
    ttk::notebook $S.tabs
    ztk::class $S.tabs add grow
    # Log
    set f [w frame $S.tabs.log tabpage]
    set ::LOG [w text $f.text {source grow} -wrap none -height 10]
    # Cases
    set f [w frame $S.tabs.cases tabpage]
    ttk::treeview $f.t -columns {state detail} -show {tree headings}
    ztk::class $f.t add grow
    $f.t heading #0 -text Case -anchor w
    $f.t heading state -text State -anchor w
    $f.t heading detail -text Detail -anchor w
    $f.t column #0 -width 220
    $f.t column state -width 70 -stretch 0
    $f.t column detail -width 240
    # Metrics
    set f [w frame $S.tabs.metrics tabpage]
    canvas $f.c -highlightthickness 0 -borderwidth 0 -yscrollcommand [list $f.y set]
    ztk::class $f.c add {chartcanvas grow}
    ttk::scrollbar $f.y -orient vertical -command [list $f.c yview]
    # Shots
    set f [w frame $S.tabs.shots {tabpage stack}]
    ttk::treeview $f.list -columns {} -show tree -height 4
    ztk::class $f.list add shotlist
    L $f.img shot "" -anchor center
    ztk::class $f.img add grow
    bind $f.list <<TreeviewSelect>> [list side::showShot $f]
    foreach {tab text} {log Log cases Cases metrics Metrics shots Shots} {
        $S.tabs add $S.tabs.$tab -text $text
    }
    bind $S.tabs <<NotebookTabChanged>> {set side::shown ""; side::show}
}

proc side::help {} {
    set L $::LOG
    $L delete 1.0 end
    $L insert end "Pick a check to see its log, its cases, its metrics, and its pictures.\n"
    $L insert end "The log follows a check while it runs.\n\n"
    $L insert end "a      run each check\nc      run the checks of the changed areas\n"
    $L insert end "space  mark a check\nr      run the marked checks, or the checks at the cursor\n"
    $L insert end "F      run the failed checks again\nx      stop the run\nCtrl-K run a command of ./dev\n"
    $L insert end "1 2 3  the views: checks, history, commands\n"
}

# Shows the records of the check at the cursor in the tab that is open.
proc side::show {} {
    variable shown
    set S $::SIDE
    set row [lindex [$::T selection] 0]
    if {$::view ne "checks" || $row eq "" || [string match area:* $row]} {
        $S.head.t configure -text "Log"
        $S.head.story configure -text ""
        ztk::class $S.head.story remove chip
        $S.about configure -text ""
        if {$shown ne "help"} {side::help; set shown help}
        return
    }
    set c [dict get [panel::checks] $row]
    $S.head.t configure -text "$row  ·  [dict get $c area]"
    $S.about configure -text [dict get $c about]
    set story [panel::failure $row]
    set text [switch -glob -- $story {
        new {string cat "new failure"}
        flaky {string cat "flaky"}
        again* {string cat "failed [lindex $story 1] times"}
        default {string cat ""}
    }]
    $S.head.story configure -text $text
    # The chip shows only with a story.
    ztk::class $S.head.story [expr {$text ne "" ? "add" : "remove"}] chip
    set tab [lindex [split [$S.tabs select] .] end]
    if {$tab eq "log"} {
        set text [panel::logOf $row]
        set L $::LOG
        set follow [expr {[lindex [$L yview] 1] >= 0.999}]
        if {[$L get 1.0 end-1c] ne $text} {
            $L delete 1.0 end
            $L insert end [join [lmap l [split $text \n] {if {[string match "##dev *" $l]} continue; set l}] \n]
            if {$follow} {$L see end}
        }
        set shown ""
        return
    }
    set r [panel::records $row]
    set key [list $tab $row $r]
    if {$key eq $shown} return
    set shown $key
    side::$tab $S.tabs.$tab $row $r
}

proc side::cases {f row r} {
    set t $f.t
    $t delete [$t children {}]
    set cases [dict get $r cases]
    # The failures first, then the order of the run.
    set order [concat [lsearch -all -inline -index 1 $cases fail] [lsearch -all -inline -index 1 -not $cases fail]]
    set i 0
    foreach c $order {
        lassign $c name state detail
        $t insert {} end -id c[incr i] -text $name -image mark-[dict get {ok ok fail fail skip skip} $state] \
            -values [list $::word($state) $detail] -tags $state
    }
    if {![llength $cases]} {$t insert {} end -text "This check records no cases." -tags none}
}

proc side::metrics {f row r} {
    set c $f.c
    $c delete all
    set colors [dict create fg [dict get $::tok fg] muted [dict get $::tok muted] faint [dict get $::tok faint] \
        border [dict get $::tok border] accent [dict get $::tok accent] ok [dict get $::tok ok] \
        bad [dict get $::tok bad] card [dict get $::tok card]]
    set w [expr {max(240, [winfo width $c] - 8)}]
    set y 4
    dict for {m s} [panel::series $row] {
        chart::line $c 4 $y $w 96 $m [dict get $s unit] [dict get $s values] $colors
        incr y 112
    }
    if {$y == 4} {$c create text 8 8 -anchor nw -text "No run of this check yet." -fill [dict get $::tok muted]}
    $c configure -scrollregion [list 0 0 $w $y]
}

proc side::shots {f row r} {
    $f.list delete [$f.list children {}]
    set i 0
    foreach s [dict get $r shots] {
        lassign $s path hash title
        $f.list insert {} end -id s[incr i] -text [expr {$title ne "" ? $title : [file tail $path]}] -values {}
        set ::side::shot(s$i) $s
    }
    if {$i} {
        $f.list selection set s1
    } else {
        $f.img configure -image "" -text "This check took no pictures."
    }
}

proc side::showShot {f} {
    set id [lindex [$f.list selection] 0]
    if {$id eq "" || ![info exists ::side::shot($id)]} return
    lassign $::side::shot($id) path hash title
    catch {image delete side-shot}
    if {[string tolower [file extension $path]] in {.png .svg .gif} && [file exists $path]} {
        image create photo side-shot -file $path
        # Scale a large picture down to the width of the pane.
        set pw [expr {max(200, [winfo width $f] - 16)}]
        set iw [image width side-shot]
        if {$iw > $pw} {
            set k [expr {int(ceil(double($iw) / $pw))}]
            image create photo side-small
            side-small copy side-shot -subsample $k $k
            image delete side-shot
            image create photo side-shot
            side-shot copy side-small
            image delete side-small
        }
        $f.img configure -image side-shot -text ""
    } else {
        $f.img configure -image "" -text "[file tail $path]\n(no preview of this kind of file)"
    }
}
