# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The compatibility chart of a test suite.
# ./dev suite pages calls these procs.
#
# dev::pages::chart replaces the lines between the markers
# `<!-- compat-chart:start -->` and `<!-- compat-chart:end -->` of an HTML
# page with two rows of a `table.spec`: the pass rate of the tests that
# apply, and the chart. The chart is a stacked bar of all tests, a legend
# with the count of each result, and the areas with the most open tests.
# The width of each segment of the bar is its share of all tests. The
# classes and the data-group attributes select the colors in site.css. The
# bar has an aria-label with each count, and the legend shows the same
# counts as text. docs/dev/compat-chart.md has the shape of the data.

namespace eval dev::pages {
    variable chartAreas 5
}

# The text with the characters of HTML escaped.
proc dev::pages::esc {s} {
    string map [list & &amp\; < &lt\; > &gt\; \" &quot\; ' &#x27\;] $s
}

# The rows of the chart for the data dict d.
proc dev::pages::chartRows {d} {
    variable chartAreas
    set total [dict get $d total]
    set app [dict get $d applicable]
    set passed [dict get $d pass]
    set na [expr {$total - $app}]
    set rate [expr {$app ? 100.0 * $passed / $app : 0.0}]
    set res [dict get $d results]
    set say [join [lmap r $res {string cat [dict get $r label] ": " [commas [dict get $r count]]}] "; "]
    set r1 [format %.1f $rate]
    set out [list \
        "<tr><td class=\"val\"><b>$r1 %</b><span class=\"meter\"><i style=\"width:$r1%\"></i></span></td><td class=\"what\">Pass rate of the [commas $app] tests that apply<small>[commas $passed] of all [commas $total] tests of the [esc [dict get $d suite]] suite pass. [commas $na] tests do not apply.</small></td></tr>" \
        {<tr><td colspan="2" class="cchart-cell"><div class="cchart">} \
        "<p class=\"cchart-cap\">All [commas $total] tests</p>"]
    set segs ""
    foreach r $res {
        if {[dict get $r count]} {
            append segs "<i class=\"cc-[esc [dict get $r key]]\" data-group=\"[esc [dict get $r group]]\" style=\"flex-grow:[dict get $r count]\"></i>"
        }
    }
    lappend out "<div class=\"cchart-bar\" role=\"img\" aria-label=\"All [commas $total] tests. [esc $say].\">$segs</div>"
    lappend out {<div class="cchart-keys">}
    foreach {group head count} [list apply Apply $app na "Do not apply" $na] {
        set li ""
        foreach r $res {
            if {([dict get $r group] eq "na") == ($group eq "na")} {
                append li "<li><i class=\"cc-[esc [dict get $r key]]\" data-group=\"[esc [dict get $r group]]\"></i>[esc [dict get $r label]] <b>[commas [dict get $r count]]</b></li>"
            }
        }
        lappend out "<div class=\"cchart-legend\" data-group=\"$group\"><p>$head <b>[commas $count]</b></p><ul>$li</ul></div>"
    }
    lappend out "</div>"
    set areas [lrange [lmap a [dict get $d areas] {if {![dict get $a open]} continue; set a}] 0 [expr {$chartAreas - 1}]]
    if {[llength $areas]} {
        set li ""
        foreach a $areas {append li "<li><span>[esc [dict get $a name]]</span> <b>[commas [dict get $a open]]</b></li>"}
        lappend out "<p class=\"cchart-sub\">Where the open tests are</p><ol class=\"cchart-areas\">$li</ol>"
    }
    lappend out "<p class=\"cchart-more\"><a href=\"[esc [dict get $d page]]\">Where the bugs are</a>: each area and each file</p>"
    lappend out "</div></td></tr>"
    join $out \n
}

# Writes the chart of the data d into the page.
proc dev::pages::chart {d page} {
    set start "<!-- compat-chart:start -->"
    set end "<!-- compat-chart:end -->"
    set text [dev::read $page]
    set a [string first $start $text]
    set b [string first $end $text]
    if {$a < 0 || $b < $a} {dev::fail "$page: no $start ... $end"}
    incr a [string length $start]
    dev::write $page [string range $text 0 $a-1]\n[chartRows $d]\n[string range $text $b end]
}
