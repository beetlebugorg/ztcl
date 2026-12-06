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
# The look is app.css with ztk. Under the wish of Tk 8.6, the panel runs
# with the colors of Tk.

set here [file dirname [file normalize [info script]]]
namespace eval ::dev {variable embedded 1}
source [file join $here .. .. dev.tcl]
dev::load
source [file join $here model.tcl]

set ztk [expr {[info commands ztk::style] ne ""}]
# ztk::style add takes the text, so the panel runs from any folder.
if {$ztk} {ztk::style add [dev::read [file join $here app.css]]}
wm title . "ztcl dev"
wm geometry . 1180x720
wm minsize . 900 560

# The marks of each state: a mark and a color class, so a state shows
# with no color too.
array set mark {ok ✓ fail ✗ skip – run ● queued ○ none ""}

proc cls {w name} {
    if {$::ztk} {ztk::class $w add $name}
}

# ---- The toolbar and the tiles ---------------------------------------

frame .bar
cls .bar toolbar
label .bar.title -text "ztcl dev" -font {-weight bold}
label .bar.tree -anchor w
cls .bar.tree muted
pack .bar.title -side left -padx {12 8} -pady 8
pack .bar.tree -side left -fill x -expand 1
# The keys of the buttons are in the help of the log pane.
foreach {name text cmd} {
    all {Run all} {runChecks}
    changed {Run changed} {runChanged}
    failed {Run failed} {runFailed}
    stop Stop {panel::stop}
} {
    button .bar.$name -text $text -command $cmd
}
pack .bar.all .bar.changed .bar.failed -side right -padx {0 8} -pady 6
cls .bar.all primary
cls .bar.stop ghost

frame .tiles
cls .tiles tiles
foreach t {last now changed} {
    frame .tiles.$t
    cls .tiles.$t tile
    label .tiles.$t.k -anchor w
    label .tiles.$t.v -anchor w
    cls .tiles.$t.v value
    cls .tiles.$t.k muted
    pack .tiles.$t.k .tiles.$t.v -side top -fill x -padx 10
    pack .tiles.$t -side left -fill x -expand 1 -padx 6 -pady 6
}
.tiles.last.k configure -text "Last run"
.tiles.now.k configure -text "Now"
.tiles.changed.k configure -text "Changed since main"

# ---- The body: views, list, log ----------------------------------------

frame .body
frame .body.nav
cls .body.nav side
foreach {n view text} {1 checks Checks 2 runs Runs 3 tools Tools} {
    button .body.nav.$view -text $text -anchor w -command [list showView $view]
    pack .body.nav.$view -side top -fill x -padx 6 -pady 2
}

ttk::panedwindow .body.pw -orient horizontal
frame .body.pw.main
ttk::treeview .body.pw.main.t -columns {state time trend reason} -selectmode extended
set T .body.pw.main.t
ttk::scrollbar .body.pw.main.y -orient vertical -command [list $T yview]
$T configure -yscrollcommand [list .body.pw.main.y set]
pack .body.pw.main.y -side right -fill y
pack $T -fill both -expand 1

# The colors of the states, from the tokens of app.css for the scheme of
# the system: the first :root block is light, the second dark.
proc tokens {} {
    set css [dev::read [file join $::here app.css]]
    set blocks [regexp -all -inline {:root \{([^\}]*)\}} $css]
    set dark [expr {$::ztk && [ztk::style scheme] eq "dark"}]
    set d [dict create]
    foreach {- k v} [regexp -all -inline -- {--([a-z0-9-]+):\s*([^;]+);} [lindex $blocks [expr {$dark ? 3 : 1}]]] {
        dict set d $k [string trim $v]
    }
    return $d
}
set tok [tokens]
foreach {state fg} {ok ok fail bad skip muted run run queued faint none faint} {
    if {[dict exists $tok $fg]} {$T tag configure $state -foreground [dict get $tok $fg]}
}

frame .body.pw.log
label .body.pw.log.head -anchor w
cls .body.pw.log.head h2
text .body.pw.log.text -wrap none -height 10 -font TkFixedFont
ttk::scrollbar .body.pw.log.y -orient vertical -command {.body.pw.log.text yview}
.body.pw.log.text configure -yscrollcommand {.body.pw.log.y set}
pack .body.pw.log.head -side top -fill x -padx 8 -pady 4
pack .body.pw.log.y -side right -fill y
pack .body.pw.log.text -fill both -expand 1
.body.pw add .body.pw.main -weight 3
.body.pw add .body.pw.log -weight 2

pack .body.nav -side left -fill y
pack .body.pw -fill both -expand 1
pack .bar -side top -fill x
pack .tiles -side top -fill x
pack .body -side top -fill both -expand 1

# ---- The views -----------------------------------------------------------

set ::view checks
set ::marked [dict create]

proc showView {view} {
    set ::view $view
    foreach v {checks runs tools} {
        if {$::ztk} {ztk::class .body.nav.$v [expr {$v eq $view ? "add" : "remove"}] current}
    }
    render
}

# The columns of each view: id, heading, width.
proc columns {spec} {
    set T $::T
    $T configure -columns [lmap {id h w} [lrange $spec 3 end] {set id}]
    lassign $spec - h0 w0
    $T heading #0 -text $h0 -anchor w
    $T column #0 -width $w0
    foreach {id h w} [lrange $spec 3 end] {
        $T heading $id -text $h -anchor w
        $T column $id -width $w -stretch [expr {$id eq "reason" || $id eq "what" || $id eq "help"}]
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
            $T insert $id end -id $name -text "$m$name" -tags [list $state] -values [list \
                [expr {$state eq "none" ? "" : "$::mark($state) $state"}] $time \
                [panel::trend [lmap r $past {dict get $r secs}]] $reason]
        }
        $T item $id -values [list [expr {$fails ? "$fails ✗" : ""}] "" "" "[llength $names] checks"]
        if {$fails} {$T item $id -tags fail}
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
        .tiles.last.v configure -text "$text   · [ago [dict get $r start]]"
    } else {
        .tiles.last.v configure -text "none yet"
    }
    if {[panel::running]} {
        set n [dict size $panel::live]
        set finished [llength [lmap s [dict values $panel::live] {if {$s in {ok fail skip}} {set s} else continue}]]
        set now [lmap {k s} $panel::live {if {$s eq "run"} {set k} else continue}]
        .tiles.now.v configure -text "$finished of $n   [join $now ", "]"
        pack .bar.stop -side right -padx {0 8} -pady 6 -before .bar.failed
    } else {
        .tiles.now.v configure -text "idle"
        pack forget .bar.stop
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
    set L .body.pw.log.text
    if {$::view ne "checks" || $row eq "" || [string match area:* $row]} {
        .body.pw.log.head configure -text "The log"
        $L delete 1.0 end
        $L insert end "Pick a check to see its log. The log follows a check while it runs.\n\n"
        $L insert end "a      run each check\nc      run the checks of the changed areas\n"
        $L insert end "space  mark a check\nr      run the marked checks, or the checks at the cursor\n"
        $L insert end "F      run the failed checks again\nx      stop the run\nCtrl-K run a command of ./dev\n"
        $L insert end "1 2 3  the views: checks, runs, tools\n"
        return
    }
    set text [panel::logOf $row]
    set follow [expr {[lindex [$L yview] 1] >= 0.999}]
    .body.pw.log.head configure -text "$row  [dict get [panel::checks] $row area]"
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
            .body.pw.log.head configure -text "./dev $words"
            .body.pw.log.text delete 1.0 end
            catch {exec [dev::path dev] {*}$words 2>@1} out
            .body.pw.log.text insert end $out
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
.bar.tree configure -text [dict get $tree branch]
set changed [dict get $tree changed]
.tiles.changed.v configure -text [expr {[llength $changed] == [llength [panel::areas]] ? "each area" : [llength $changed] ? [join $changed ", "] : "no area"}]
showView checks
focus $T
# Each second: a run that a terminal started shows live too.
proc refresh {} {
    if {![panel::running] && [panel::adopt]} {tick}
    after 1000 refresh
}
if {[panel::adopt]} {tick}
refresh
