# A ztk window that writes a story with the 15M model of llama2.c.
#
#   ztk demo.tcl
#   ztk --headless --screenshot demo.png demo.tcl -auto 60
#
# The window has a prompt entry, a seed field, a temperature field, a
# Generate button, a Stop button, the text, and a status line with the
# count of tokens. The generation runs in the event loop: each event
# (`after 0`) runs forward passes for at most 25 ms, so the window draws
# and gets clicks between two events.
#
# With `-auto N`, the script starts at once, stops after N new tokens,
# and then ends, so that `--screenshot` writes the last frame.
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

source [file join [file dirname [file normalize [info script]]] lib llm.tcl]

set auto 0
if {[lindex $argv 0] eq "-auto"} {set auto [lindex $argv 1]}

set prompt "Once upon a time"
set seed 42
set temp 0.8
set status "Loading the model..."
set running 0

wm title . "ztcl llm: stories15M"
ttk::frame .bar -padding 6
ttk::label .bar.pl -text Prompt
ttk::entry .bar.prompt -textvariable prompt -width 36
ttk::label .bar.sl -text Seed
ttk::entry .bar.seed -textvariable seed -width 8
ttk::label .bar.tl -text Temp
ttk::entry .bar.temp -textvariable temp -width 5
ttk::button .bar.go -text Generate -command Start
ttk::button .bar.stop -text Stop -command Stop -state disabled
pack .bar.pl .bar.prompt .bar.sl .bar.seed .bar.tl .bar.temp .bar.go .bar.stop -side left -padx 3
text .out -wrap word -width 72 -height 18 -font {TkDefaultFont 12}
ttk::label .status -textvariable status -padding 6 -anchor w
pack .bar -fill x
pack .out -fill both -expand 1 -padx 6
pack .status -fill x

proc Load {} {
    set t0 [clock milliseconds]
    lassign [llm open [file join $::llm::home data stories15M.bin] [file join $::llm::home data tokenizer.bin]] ::model ::tok
    set ::status "Ready. The model loaded in [expr {[clock milliseconds] - $t0}] ms."
    if {$::auto} {Start}
}

proc Start {} {
    if {$::running} return
    if {![string is integer -strict $::seed] || ![string is double -strict $::temp]} {
        set ::status "The seed must be an integer and the temperature a number."
        return
    }
    set ::gen [llm start $::model $::tok $::prompt -seed $::seed -temp $::temp -topp 0.9 -steps 256]
    .out delete 1.0 end
    .out insert end $::prompt
    set ::running 1
    set ::ntok 0
    set ::busy 0
    set ::longest 0
    set ::t0 [clock microseconds]
    .bar.go state disabled
    .bar.stop state !disabled
    after 0 Step
}

proc Step {} {
    if {!$::running} return
    # Run steps for at most 25 ms, then give the event loop a turn, so the
    # window draws and gets clicks between two events.
    set s0 [clock microseconds]
    set text ""
    while {[clock microseconds] - $s0 < 25000} {
        append text [llm step ::gen]
        if {[dict get $::gen done] || ($::auto && [llength [dict get $::gen out]] >= $::auto)} break
    }
    set dt [expr {[clock microseconds] - $s0}]
    incr ::busy $dt
    if {$dt > $::longest} {set ::longest $dt}
    if {$text ne ""} {
        .out insert end [encoding convertfrom utf-8 $text]
        .out see end
    }
    set ::ntok [llength [dict get $::gen out]]
    set ::status [format "%d tokens, position %d" $::ntok [dict get $::gen pos]]
    if {[dict get $::gen done] || ($::auto && $::ntok >= $::auto)} {
        Stop
        return
    }
    after 0 Step
}

proc Stop {} {
    set ::running 0
    .bar.go state !disabled
    .bar.stop state disabled
    if {$::auto} {
        set ::status "$::status. Stopped after $::ntok tokens (seed $::seed)."
        puts stderr [format "steps %.1f ms of %.1f ms, longest event %.1f ms" [expr {$::busy / 1e3}] [expr {([clock microseconds] - $::t0) / 1e3}] [expr {$::longest / 1e3}]]
    }
}

after 50 Load
