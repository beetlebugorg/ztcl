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
w frame $SIDE.head panehead
L $SIDE.head.t h2 "Log"
w frame $SIDE.head.grow grow
L $SIDE.head.s muted ""
set LOG [w text $SIDE.text {source grow} -wrap none -height 10]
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

# ---- The views -----------------------------------------------------------

set ::view checks
set ::marked [dict create]

proc showView {view} {
    set ::view $view
    foreach v {checks runs tools} {
        ztk::class .app.body.nav.$v [expr {$v eq $view ? "add" : "remove"}] selected
    }
    .app.body.pw.main.head.title configure -text [dict get {checks Checks runs History tools Commands} $view]
    render
}

# The columns of each view: id, heading, width.
proc columns {spec} {
    set T $::T
    $T configure -columns [lmap {id h w} [lrange $spec 3 end] {set id}]
    lassign $spec - h0 w0
    $T heading #0 -text $h0 -anchor w
    $T column #0 -width $w0 -minwidth $w0 -stretch 0
    foreach {id h w} [lrange $spec 3 end] {
        $T heading $id -text $h -anchor w
        set grow [expr {$id in {reason what help}}]
        $T column $id -width $w -minwidth [expr {$grow ? 120 : $w}] -stretch $grow
    }
}

# Draws the main list of the view, and keeps the selection.
proc render {} {
    set T $::T
    set sel [$T selection]
    set open [dict create]
    foreach a [$T children {}] {dict set open $a [$T item $a -open]}
    $T delete [$T children {}]
    switch -- $::view {
        checks {renderChecks $open}
        runs {renderRuns}
        tools {renderTools}
    }
    .app.body.pw.main.head.count configure -text [switch -- $::view {
        checks {format "%d checks in %d areas" [dict size [panel::checks]] [llength [panel::areas]]}
        runs {format "%d runs" [llength [$T children {}]]}
        tools {format "%d commands" [llength [$T children {}]]}
    }]
    set keep [lmap s $sel {if {[$T exists $s]} {set s} else continue}]
    if {[llength $keep]} {$T selection set $keep}
    renderTiles
}

proc renderChecks {open} {
    set T $::T
    columns {- Check 220 state State 90 time Time 60 trend Trend 60 reason Reason 300}
    set h [panel::history]
    set live $panel::live
    set areas [dict create]
    dict for {name c} [panel::checks] {dict lappend areas [dict get $c area] $name}
    dict for {area names} $areas {
        set fails 0
        set id area:$area
        $T insert {} end -id $id -text $area -open [expr {[dict exists $open $id] ? [dict get $open $id] : 1}]
        foreach name $names {
            set past [expr {[dict exists $h $name] ? [dict get $h $name] : {}}]
            set last [expr {[llength $past] ? [lindex $past 0] : {}}]
            set state [expr {[dict exists $live $name] ? [dict get $live $name] : ([llength $last] ? [dict get $last state] : "none")}]
            if {$state eq "fail"} {incr fails}
            set time [expr {[llength $last] && $state ne "queued" ? "[dict get $last secs] s" : ""}]
            if {$state eq "run" && [dict exists $panel::started $name]} {
                set time "[expr {([clock milliseconds] - [dict get $panel::started $name]) / 1000}] s"
            }
            set reason [expr {[llength $last] && $state in {fail skip} ? [dict get $last reason] : ""}]
            set m [expr {[dict exists $::marked $name] ? "▸ " : ""}]
            $T insert $id end -id $name -text "$m$name" -image mark-$state -tags [list $state] -values [list \
                $::word($state) $time \
                [expr {$state in {ok fail} ? [panel::trend [lmap r $past {dict get $r secs}]] : ""}] $reason]
        }
        $T item $id -values [list [expr {$fails ? "$fails failed" : ""}] "" "" "[llength $names] checks"]
    }
}

proc renderRuns {} {
    set T $::T
    columns {- When 140 what What 360 ok Ok 50 fail Failed 60 skip Skipped 70 secs Time 70}
    foreach r [panel::runs] {
        set state [expr {![dict get $r done] ? "run" : ([dict get $r fail] ? "fail" : "ok")}]
        $T insert {} end -id run:[dict get $r id] -text [dict get $r when] -tags [list $state] \
            -values [list [dict get $r what] [dict get $r ok] [dict get $r fail] [dict get $r skip] "[dict get $r secs] s"]
    }
}

proc renderTools {} {
    set T $::T
    columns {- Command 200 help Description 600}
    dict for {cmd line} $::dev::commands {
        $T insert {} end -id tool:$cmd -text "./dev $cmd" -values [list $line] -open 1
        dict for {sub spec} [dict get $::dev::subs $cmd] {
            $T insert tool:$cmd end -id tool:$cmd:$sub -text $sub -values [list [lindex $spec 0]]
        }
    }
}

proc renderTiles {} {
    set done [lsearch -inline -index 0 -not [lmap r [panel::runs] {list [expr {![dict get $r done]}] $r}] 1]
    if {[llength $done]} {
        set r [lindex $done 1]
        set text "✓ [dict get $r ok]"
        if {[dict get $r fail]} {append text "   ✗ [dict get $r fail]"}
        .app.sum.last.v configure -text "$text   · [ago [dict get $r start]]"
    } else {
        .app.sum.last.v configure -text "none yet"
    }
    if {[panel::running]} {
        set n [dict size $panel::live]
        set finished [llength [lmap s [dict values $panel::live] {if {$s in {ok fail skip}} {set s} else continue}]]
        set now [lmap {k s} $panel::live {if {$s eq "run"} {set k} else continue}]
        .app.sum.now.v configure -text "$finished of $n   [join $now ", "]"
        .app.bar.stop configure -state normal
    } else {
        .app.sum.now.v configure -text "idle"
        .app.bar.stop configure -state disabled
    }
}

# A time in ms as "now", "3 min ago", "2 h ago", or a date.
proc ago {ms} {
    set s [expr {([clock milliseconds] - $ms) / 1000}]
    if {$s < 60} {return "now"}
    if {$s < 3600} {return "[expr {$s / 60}] min ago"}
    if {$s < 86400} {return "[expr {$s / 3600}] h ago"}
    clock format [expr {$ms / 1000}] -format "%b %d"
}

# ---- The log of the row at the cursor -------------------------------------

proc showLog {} {
    set T $::T
    set row [lindex [$T selection] 0]
    set L $::LOG
    if {$::view ne "checks" || $row eq "" || [string match area:* $row]} {
        .app.body.pw.side.head.s configure -text ""
        $L delete 1.0 end
        $L insert end "Pick a check to see its log. The log follows a check while it runs.\n\n"
        $L insert end "a      run each check\nc      run the checks of the changed areas\n"
        $L insert end "space  mark a check\nr      run the marked checks, or the checks at the cursor\n"
        $L insert end "F      run the failed checks again\nx      stop the run\nCtrl-K run a command of ./dev\n"
        $L insert end "1 2 3  the views: checks, history, commands\n"
        return
    }
    set text [panel::logOf $row]
    set follow [expr {[lindex [$L yview] 1] >= 0.999}]
    .app.body.pw.side.head.s configure -text "$row  ·  [dict get [panel::checks] $row area]"
    if {[$L get 1.0 end-1c] ne $text} {
        $L delete 1.0 end
        $L insert end $text
        if {$follow} {$L see end}
    }
}

# ---- The actions -----------------------------------------------------------

proc runChecks {args} {
    if {![panel::start {*}$args]} return
    showView checks
    tick
}
proc runChanged {} {runChecks -changed origin/main}
proc runMarked {} {
    set names [dict keys $::marked]
    if {![llength $names]} {
        set names [lmap s [$::T selection] {if {[string match area:* $s]} {string range $s 5 end} else {set s}}]
        set areas [lmap s [$::T selection] {if {[string match area:* $s]} {string range $s 5 end} else continue}]
        set names [lmap s $names {if {$s in $areas} continue; set s}]
        if {[llength $areas]} {runChecks -area $areas {*}$names; return}
    }
    if {[llength $names]} {runChecks {*}$names}
}
proc runFailed {} {
    set names {}
    dict for {name past} [panel::history] {
        if {[dict get [lindex $past 0] state] eq "fail"} {lappend names $name}
    }
    if {[llength $names]} {runChecks {*}$names}
}
proc toggleMark {} {
    foreach s [$::T selection] {
        if {[string match *:* $s]} continue
        if {[dict exists $::marked $s]} {dict unset ::marked $s} else {dict set ::marked $s 1}
    }
    render
}

# The palette: one line that runs a command of the dev tool, such as
# `check run unit` or `suite run string.test`.
proc palette {} {
    if {[winfo exists .pal]} {focus .pal.e; return}
    toplevel .pal
    wm title .pal "Run"
    wm transient .pal .
    label .pal.l -text "./dev" -anchor w
    entry .pal.e -width 60
    pack .pal.l -side left -padx 8 -pady 8
    pack .pal.e -side left -fill x -expand 1 -padx 8 -pady 8
    bind .pal.e <Return> {
        set words [.pal.e get]
        destroy .pal
        if {[lrange $words 0 1] eq {check run}} {
            runChecks {*}[lrange $words 2 end]
        } else {
            .app.body.pw.side.head.s configure -text "./dev $words"
            $::LOG delete 1.0 end
            catch {exec [dev::path dev] {*}$words 2>@1} out
            $::LOG insert end $out
        }
    }
    bind .pal.e <Escape> {destroy .pal}
    focus .pal.e
}

# Reads the events of the run of now, and draws again when they change.
proc tick {} {
    set new [panel::poll]
    if {[llength $new] || [panel::running]} {render}
    showLog
    if {[panel::running]} {after 250 tick} else {render}
}

bind $T <<TreeviewSelect>> showLog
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
