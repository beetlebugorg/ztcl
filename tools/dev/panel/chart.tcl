# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The charts of the dev panel and of the report of a run: a line chart of
# one metric over the runs, drawn on a canvas. The panel draws them in the
# Metrics tab, and ./dev check report draws them in ztk --headless and
# saves each canvas as a PNG.
#
#   chart::line CANVAS X Y W H TITLE UNIT VALUES COLORS
#
# VALUES are the values over the runs, oldest first. COLORS is a dict of
# the tokens of app.css: fg, muted, faint, border, accent, ok, bad, card.
# The chart has the title with the last value and its change against the
# median of the runs before it, a line with a dot on each run, the last
# dot larger, and the lowest and highest value at the left.

namespace eval chart {}

# A number in a short form: 1234567 is 1.23M, 0.5 stays 0.5.
proc chart::short {v} {
    set a [expr {abs($v)}]
    if {$a >= 1e9} {return [format %.3gG [expr {$v / 1e9}]]}
    if {$a >= 1e6} {return [format %.3gM [expr {$v / 1e6}]]}
    if {$a >= 1e4} {return [format %.3gk [expr {$v / 1e3}]]}
    if {$v == int($v)} {return [expr {int($v)}]}
    return [format %.3g $v]
}

# The change of the last value against the median of the values before
# it, as "+12%", or "" with fewer than 3 values.
proc chart::change {values} {
    if {[llength $values] < 3} {return ""}
    set before [lsort -real [lrange $values 0 end-1]]
    set median [lindex $before [expr {[llength $before] / 2}]]
    if {$median == 0} {return ""}
    set pct [expr {round(100.0 * ([lindex $values end] - $median) / $median)}]
    if {abs($pct) < 1} {return "same"}
    format %+d%% $pct
}

proc chart::line {c x y w h title unit values colors} {
    set col [dict merge {fg #222 muted #666 faint #999 border #ddd accent #234 ok #2a6 bad #c33 card #fff} $colors]
    set last [lindex $values end]
    set head "$title  [short $last] $unit"
    $c create text $x [expr {$y + 2}] -anchor nw -text $head -fill [dict get $col fg] -font {Inter 11 bold}
    set ch [change $values]
    if {$ch ne "" && $ch ne "same"} {
        # A rise is red and a fall green: most metrics are better low.
        set color [expr {[string index $ch 0] eq "+" ? [dict get $col bad] : [dict get $col ok]}]
        $c create text [expr {$x + $w}] [expr {$y + 2}] -anchor ne -text $ch -fill $color -font {Inter 11 bold}
    }
    set top [expr {$y + 22}]
    set bottom [expr {$y + $h - 4}]
    set left [expr {$x + 44}]
    set right [expr {$x + $w - 6}]
    $c create line $left $bottom $right $bottom -fill [dict get $col border]
    if {![llength $values]} return
    set lo [tcl::mathfunc::min {*}$values]
    set hi [tcl::mathfunc::max {*}$values]
    if {$hi == $lo} {set hi [expr {$lo + 1}]; set lo [expr {$lo - 1}]}
    $c create text [expr {$left - 6}] $top -anchor ne -text [short $hi] -fill [dict get $col faint] -font {Inter 9}
    $c create text [expr {$left - 6}] $bottom -anchor se -text [short $lo] -fill [dict get $col faint] -font {Inter 9}
    set n [llength $values]
    set step [expr {$n > 1 ? double($right - $left) / ($n - 1) : 0}]
    set points {}
    set i 0
    foreach v $values {
        set px [expr {$n > 1 ? $left + $i * $step : ($left + $right) / 2.0}]
        set py [expr {$bottom - double($v - $lo) / ($hi - $lo) * ($bottom - $top)}]
        lappend points $px $py
        incr i
    }
    if {$n > 1} {$c create line {*}$points -fill [dict get $col accent] -width 2}
    foreach {px py} $points {
        $c create oval [expr {$px - 2}] [expr {$py - 2}] [expr {$px + 2}] [expr {$py + 2}] \
            -fill [dict get $col accent] -outline ""
    }
    lassign [lrange $points end-1 end] px py
    $c create oval [expr {$px - 4}] [expr {$py - 4}] [expr {$px + 4}] [expr {$py + 4}] \
        -fill [dict get $col card] -outline [dict get $col accent] -width 2
}
