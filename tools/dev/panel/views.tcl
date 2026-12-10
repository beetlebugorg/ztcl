# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The views of the dev panel (main.tcl): the list of the checks with their
# states, the past runs, and the commands of ./dev, and the tiles.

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
