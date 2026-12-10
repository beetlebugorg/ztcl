# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The dev panel: the window of ./dev gui (docs/dev/dev-tool.md). It shows
# the checks of the tree with their last results, runs them, and shows a
# run live: the state of each check, the time, and the log at the end.
#
#   ztk --allow exec,env,event tools/dev/panel/main.tcl
#
# The window is one column: the toolbar, the tiles, and the body. The
# body has the list of views at the left, the main list, and the log of
# the row at the cursor at the right. model.tcl reads the checks and the
# runs; this file draws them, and a timer reads the events of a run 4
# times a second.
#
# Keys: space marks a row, r runs the marked rows (or the row at the
# cursor), a runs each check, c the checks of the changed areas, F the
# checks that failed again, x stops the run, Ctrl-K opens the palette,
# 1 2 3 pick a view, q quits.
#
# The look and the layout are app.css: each frame has a class, and flex
# lays out its children, on a grid of 4 px.

set here [file dirname [file normalize [info script]]]
namespace eval ::dev {variable embedded 1}
source [file join $here .. .. dev.tcl]
dev::load
source [file join $here model.tcl]
source [file join $here records.tcl]
source [file join $here chart.tcl]
source [file join $here side.tcl]

if {[info commands ztk::style] eq ""} {
    puts stderr "the dev panel needs ztk: https://beetlebug.org/ztk/install/"
    exit 1
}
# ztk::style add takes the text, so the panel runs from any folder.
ztk::style add [dev::read [file join $here app.css]]
wm title . "ztcl dev"
wm geometry . 1180x720
wm minsize . 900 560

# The marks of each state, so a state shows with no color too.
# The word of each state in the list.
array set word {ok passed fail failed skip skipped run running queued waiting none ""}

# Makes a widget with its classes of app.css. The classes lay out the
# window with flex: no widget is packed.
proc w {cmd path classes args} {
    $cmd $path {*}$args
    if {$classes ne ""} {ztk::class $path add {*}$classes}
    return $path
}
proc L {path classes text args} {w label $path $classes -text $text -anchor w {*}$args}

# ---- The toolbar and the tiles ---------------------------------------

w frame .app app
pack .app -fill both -expand 1

w frame .app.bar toolbar
L .app.bar.logo logo dev
w frame .app.bar.t col
L .app.bar.t.title app-title "ztcl dev"
L .app.bar.t.sub {mono muted} ""
w frame .app.bar.grow grow
w button .app.bar.stop ghost -text Stop -command panel::stop -state disabled
w button .app.bar.failed {} -text "Run failed" -command runFailed
w button .app.bar.changed {} -text "Run changed" -command runChanged
w button .app.bar.all primary -text "Run all" -command runChecks

w frame .app.sum summary
foreach {id cap} {last "Last run" now "Now" changed "Changed since main"} {
    w frame .app.sum.$id tile
    L .app.sum.$id.cap section [string toupper $cap]
    L .app.sum.$id.v big "-"
}

# ---- The body: views, list, log ----------------------------------------

w frame .app.body body
w frame .app.body.nav nav
L .app.body.nav.h section VIEWS
set k 1
foreach {view name} {checks Checks runs History tools Commands} {
    set n [w frame .app.body.nav.$view navitem]
    L $n.n navname $name
    w frame $n.grow grow
    L $n.k key $k
    foreach c [list $n $n.n $n.grow $n.k] {bind $c <Button-1> [list showView $view]}
    incr k
}

ttk::panedwindow .app.body.pw -orient horizontal
ztk::class .app.body.pw add grow
set M [w frame .app.body.pw.main main]
w frame $M.head head
L $M.head.title h2 ""
w frame $M.head.grow grow
L $M.head.count muted ""
w frame $M.list {list grow}
set T [ttk::treeview $M.list.t -columns {state time trend reason} -selectmode extended]
ztk::class $T add grow
ttk::scrollbar $M.list.y -orient vertical -command [list $T yview]
$T configure -yscrollcommand [list $M.list.y set]

set SIDE [w frame .app.body.pw.side side]
side::build $SIDE
.app.body.pw add $M -weight 3
.app.body.pw add $SIDE -weight 2
# The list gets 60 % of the width at the start; the sash moves it.
bind .app.body.pw <Map> {
    bind .app.body.pw <Map> {}
    after idle {.app.body.pw sashpos 0 [expr {int([winfo width .app.body.pw] * 0.6)}]}
}

# The colors of the states, from the tokens of app.css for the scheme of
# the system: the first :root block is light, the second dark.
proc tokens {} {
    set css [dev::read [file join $::here app.css]]
    set blocks [regexp -all -inline {:root \{([^\}]*)\}} $css]
    set dark [expr {[ztk::style scheme] eq "dark"}]
    set d [dict create]
    foreach {- k v} [regexp -all -inline -- {--([a-z0-9-]+):\s*([^;]+);} [lindex $blocks [expr {$dark ? 3 : 1}]]] {
        dict set d $k [string trim $v]
    }
    return $d
}
set tok [tokens]

# The mark of a state: a small picture beside the name, so the names
# keep the color of the text. A dot for a result and for a run, a ring
# for a check that waits, a bar for a skip, and an empty mark for a check
# that did not run, so the names stay in one column.
proc markImage {state} {
    set img [image create photo mark-$state -width 14 -height 14]
    set color [dict get $::tok [dict get {ok ok fail bad run run queued faint skip muted none faint} $state]]
    for {set y 0} {$y < 14} {incr y} {
        for {set x 0} {$x < 14} {incr x} {
            set d [expr {hypot($x - 6.5, $y - 6.5)}]
            set on [switch -- $state {
                none {expr 0}
                queued {expr {$d >= 3.2 && $d <= 4.6}}
                skip {expr {$y >= 6 && $y <= 7 && $x >= 3 && $x <= 10}}
                default {expr {$d <= 4.6}}
            }]
            if {$on} {$img put $color -to $x $y [expr {$x + 1}] [expr {$y + 1}]}
        }
    }
    return $img
}
foreach state {ok fail run queued skip none} {markImage $state}
# A row that runs or failed has a soft tint; a check that did not run
# has the faint color.
$T tag configure run -background [dict get $tok run-soft]
$T tag configure fail -background [dict get $tok bad-soft]
$T tag configure none -foreground [dict get $tok muted]

source [file join $here views.tcl]

source [file join $here actions.tcl]

proc tick {} {
    set new [panel::poll]
    if {[llength $new] || [panel::running]} {render}
    side::show
    if {[panel::running]} {after 250 tick} else {render}
}

bind $T <<TreeviewSelect>> {set side::shown ""; side::show}
bind . <space> toggleMark
foreach {key cmd} {a runChecks c runChanged r runMarked F runFailed x panel::stop
        1 {showView checks} 2 {showView runs} 3 {showView tools} q exit} {
    bind . <Key-$key> $cmd
}
bind . <Control-k> palette

set tree [panel::tree]
.app.bar.t.sub configure -text "[dict get $tree branch]  ·  [dict get $tree head]"
set changed [dict get $tree changed]
.app.sum.changed.v configure -text [expr {[llength $changed] == [llength [panel::areas]] ? "each area" : [llength $changed] ? [join $changed ", "] : "no area"}]
showView checks
focus $T
# Each second: a run that a terminal started shows live too.
proc refresh {} {
    if {![panel::running] && [panel::adopt]} {tick}
    after 1000 refresh
}
if {[panel::adopt]} {tick}
refresh
