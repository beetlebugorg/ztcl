# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The actions of the dev panel (main.tcl): runs of all, the changed, the
# marked, and the failed checks, the marks, and the palette of commands.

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
