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
# counts as text. docs/dev/compat-chart.md has the shape of the data. Each
# suite of the key `also` of the data gets one more row with its pass rate.
# A page with the markers `<!-- compat-bars:start -->` and
# `<!-- compat-bars:end -->` gets the chart there, apart from the rates.
#
# dev::pages::rates writes the pass rates of the suites into the sentence
# of README.md, docs/faq.md, and docs/language.md that gives them, and
# into the lede of docs/site/index.html.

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
    set res [dict get $d results]
    set say [join [lmap r $res {string cat [dict get $r label] ": " [commas [dict get $r count]]}] "; "]
    set out {}
    lappend out \
        {<tr><td colspan="2" class="cchart-cell"><div class="cchart">} \
        "<p class=\"cchart-cap\">All [commas $total] tests of the [esc [dict get $d suite]] suite</p>"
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

# The rows of the pass rates of the data dict d, one for each suite.
proc dev::pages::rateRows {d} {
    join [lmap s [concat [list $d] [get $d also {}]] {rateRow $s}] \n
}

# The row of the pass rate of a suite: a dict with suite, total,
# applicable, and pass.
proc dev::pages::rateRow {s} {
    set total [dict get $s total]
    set app [dict get $s applicable]
    set passed [dict get $s pass]
    set r1 [format %.1f [expr {$app ? 100.0 * $passed / $app : 0.0}]]
    return "<tr><td class=\"val\"><b>$r1 %</b><span class=\"meter\"><i style=\"width:$r1%\"></i></span></td><td class=\"what\">Pass rate of the [commas $app] tests of the [esc [dict get $s suite]] suite that apply<small>[commas $passed] of all [commas $total] tests pass. [commas [expr {$total - $app}]] tests do not apply.</small></td></tr>"
}

# The text "P of the A tests of the SUITE suite that apply to it (R %)".
proc dev::pages::rateText {s} {
    set app [dict get $s applicable]
    set passed [dict get $s pass]
    return "[commas $passed] of the [commas $app] tests of the [dict get $s suite] suite that apply to it ([format %.1f [expr {$app ? 100.0 * $passed / $app : 0.0}]] %)"
}

# Writes the pass rates of the data d into the sentence of each page that
# gives them. A page without the sentence is an error.
proc dev::pages::rates {d} {
    set one {[\d,]+ of the [\d,]+ tests of the Tcl [\d.]+ suite that apply to it \([\d.]+ %\)}
    set rx "${one}(?:, and ${one})*"
    set text [join [lmap s [concat [list $d] [get $d also {}]] {rateText $s}] ", and "]
    foreach page {README.md docs/faq.md docs/language.md} {
        set path [dev::path {*}[file split $page]]
        set old [dev::read $path]
        if {![regsub -- $rx $old [string map {\\ \\\\ & \\&} $text] new]} {
            dev::fail "$page: no sentence with the pass rate"
        }
        if {$new ne $old} {dev::write $path $new}
    }
    # The lede of the home page gives the pass count and the pass rate of
    # each suite.
    set also [get $d also {}]
    if {[llength $also] == 1} {
        set s9 [lindex $also 0]
        set path [dev::path docs site index.html]
        set old [dev::read $path]
        set rx {[\d,]+ tests of the Tcl 8\.6\.16 suite (?:\([\d.]+ %\) )?and [\d,]+ tests of the Tcl 9\.1\.0 (?:core files|suite)(?: \([\d.]+ %\))? pass}
        set text "[commas [dict get $d pass]] tests of the [dict get $d suite] suite ([format %.1f [expr {100.0 * [dict get $d pass] / [dict get $d applicable]}]] %) and [commas [dict get $s9 pass]] tests of the [dict get $s9 suite] suite ([format %.1f [expr {100.0 * [dict get $s9 pass] / [dict get $s9 applicable]}]] %) pass"
        if {![regsub -- $rx $old $text new]} {dev::fail "docs/site/index.html: no lede with the pass counts"}
        if {$new ne $old} {dev::write $path $new}
    }
}

# Writes the chart of the data d into the page. The rates and the chart go
# between the markers compat-chart, or the chart goes between the markers
# compat-bars when the page has them.
proc dev::pages::chart {d page} {
    set text [dev::read $page]
    if {[string first "<!-- compat-bars:start -->" $text] >= 0} {
        set text [between $page $text compat-chart [rateRows $d]]
        set text [between $page $text compat-bars [chartRows $d]]
    } else {
        set text [between $page $text compat-chart [rateRows $d]\n[chartRows $d]]
    }
    dev::write $page $text
}

# The text with the lines between the markers NAME:start and NAME:end
# replaced by rows.
proc dev::pages::between {page text name rows} {
    set start "<!-- $name:start -->"
    set end "<!-- $name:end -->"
    set a [string first $start $text]
    set b [string first $end $text]
    if {$a < 0 || $b < $a} {dev::fail "$page: no $start ... $end"}
    incr a [string length $start]
    return [string range $text 0 $a-1]\n$rows\n[string range $text $b end]
}
