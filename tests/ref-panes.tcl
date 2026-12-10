# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Checks that each page of the command reference of the built site has
# what the pane of the search panel shows: a description (the paragraph
# ref-lead) and a section Examples. The pane takes them from the page
# (pane/N.txt of Flight Manual). A page with no such part fails, unless
# tests/ref-panes-allow.txt lists it with a reason: one line for each
# page, the name of the command, a tab, and the reason.
#
# Use: zig-out/bin/ztcl --allow file,channels --tclsh tests/ref-panes.tcl SITE
# Exit status: 0 pass, 1 fail.

set root [file dirname [file dirname [file normalize [info script]]]]
set site [lindex $argv 0]
if {$site eq "" || ![file isdirectory [file join $site reference]]} {
    puts stderr "usage: ref-panes.tcl SITE: SITE is a built site with reference/"
    exit 2
}
set allow [dict create]
set f [open [file join $root tests ref-panes-allow.txt]]
fconfigure $f -encoding utf-8
foreach line [split [read $f] \n] {
    if {[string trim $line] eq "" || [string index $line 0] eq "#"} continue
    lassign [split $line \t] name reason
    if {[string trim $reason] eq ""} {
        puts stderr "ref-panes-allow.txt: $name has no reason"
        exit 1
    }
    dict set allow $name $reason
}
close $f
set bad {}
set seen {}
set n 0
foreach page [lsort [concat [glob -nocomplain -directory [file join $site reference] */index.html] \
        [glob -nocomplain -directory [file join $site reference] */*/index.html]]] {
    set f [open $page]
    fconfigure $f -encoding utf-8
    set html [read $f]
    close $f
    if {![regexp {<h1><code>([^<]*)</code></h1>} $html -> name]} continue
    set name [string map {&lt; < &gt; > &amp; & &quot; \"} $name]
    incr n
    set miss {}
    if {![regexp {<p class="ref-lead">\s*\S} $html]} { lappend miss description }
    if {[string first {<h2 id="examples">} $html] < 0} { lappend miss example }
    if {![llength $miss]} continue
    if {[dict exists $allow $name]} { dict set seen $name 1; continue }
    lappend bad "$name: no [join $miss { and no }]"
}
set stale [lmap k [dict keys $allow] { expr {[dict exists $seen $k] ? [continue] : $k} }]
foreach line $bad { puts "FAIL $line" }
foreach k $stale { puts "FAIL ref-panes-allow.txt lists $k, which has its parts now, or is not a page: remove the line" }
puts "ref-panes: $n pages, [llength $bad] with no description or example, [dict size $allow] allowed"
exit [expr {[llength $bad] || [llength $stale]}]
