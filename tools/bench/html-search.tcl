# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Compares two ways to get the text of the pages of a site for a search
# index (ztcl#2112, step 5): the regexp passes of fm::search in Flight
# Manual (lib/search.tcl at v1.0.0-alpha.8, the procs plain and text, MIT,
# by the same author), and ztcl::html text. It prints the best time of
# each over all pages, its speed, and the words that each one finds, as
# Markdown tables.
#
#   zig-out/bin/ztcl --allow file,channels,clock,package --tclsh tools/bench/html-search.tcl ?--runs N? DIR
#
# DIR is a built site, such as the output of tools/docs/site.tcl. Each
# .html file under it is a page, and its part from <main> to </main> is
# the input of both ways, as fm::search reads the body of a page with no
# menus (the whole page when it has no main). Both ways leave out the
# text of script and style, and put a block mark between the blocks. Use
# a ReleaseFast ztcl program for the times.

if {[catch {package require ztcl::html}]} {
    puts stderr "html-search: this ztcl has no ztcl::html"
    exit 2
}
set runs 5
set dir ""
for {set i 0} {$i < [llength $argv]} {incr i} {
    set a [lindex $argv $i]
    switch -- $a {
        --runs { set runs [lindex $argv [incr i]] }
        default { set dir $a }
    }
}
if {$dir eq "" || ![file isdirectory $dir]} {
    puts stderr "usage: html-search.tcl ?--runs N? DIR"
    exit 2
}

# The .html files under a folder, in a stable order, with no recursion of
# the interpreter: a list of the folders to read.
proc pages {dir} {
    set out {}
    set todo [list $dir]
    while {[llength $todo]} {
        set d [lindex $todo end]
        set todo [lrange $todo 0 end-1]
        lappend out {*}[glob -nocomplain -types f -directory $d *.html]
        lappend todo {*}[glob -nocomplain -types d -directory $d *]
    }
    return [lsort $out]
}

# The regexp passes of fm::search::plain and fm::search::text, with a
# first pass that drops script and style, which the body of a page of
# Flight Manual does not have. No capture group: in ztcl, a capture
# over a long match slows later regexps (ztcl#1859).
proc viaRegexp {html} {
    set b [regsub -all {<script\M.*?</script>} $html ""]
    set b [regsub -all {<style\M.*?</style>} $b ""]
    set b [regsub -all {</t[dh]>\s*<t[dh][^>]*>} $b " \u2014 "]
    set b [regsub -all {</(?:p|li|tr|h[1-6]|pre|dd|dt|caption)>|<br\s*/?>} $b "& "]
    regsub -all {<a class="anchor"[^>]*>#</a>} $b "" b
    regsub -all {<[^>]*>} $b " " t
    set t [string map {&lt; < &gt; > &quot; \" &#39; ' &amp; &} $t]
    set t [string trim [regsub -all {[ \t\n\r]+} $t " "]]
    return [regsub -all {\s* [\s ]*} $t " "]
}

proc viaHtml {html} {
    return [ztcl::html text $html -skip {script style} -blocks " "]
}

# The words of a text, as fm::search::words finds them.
proc words {text} {
    set out [dict create]
    foreach w [regexp -all -inline {\w{2,32}} [string tolower $text]] {
        dict set out $w 1
    }
    return $out
}

# The part of a page from <main> to </main>, or the whole page.
proc mainOf {html} {
    if {![regexp -indices {<main\M[^>]*>} $html m]} { return $html }
    set end [string last </main> $html]
    if {$end < [lindex $m 0]} { return $html }
    return [string range $html [lindex $m 0] [expr {$end + 6}]]
}

set files [pages $dir]
if {![llength $files]} {
    puts stderr "html-search: no .html file under $dir"
    exit 2
}
set texts {}
set bytes 0
foreach f $files {
    set c [open $f r]
    fconfigure $c -encoding utf-8
    set s [read $c]
    close $c
    set s [mainOf $s]
    lappend texts $s
    incr bytes [string length [encoding convertto utf-8 $s]]
}

# The best wall time of `runs` passes over all pages, in microseconds.
proc best {cmd texts runs} {
    set best ""
    for {set r 0} {$r < $runs} {incr r} {
        set t0 [clock microseconds]
        foreach s $texts { $cmd $s }
        set us [expr {[clock microseconds] - $t0}]
        if {$best eq "" || $us < $best} { set best $us }
    }
    return $best
}

set rows {}
foreach {name cmd} {{fm::search regexp passes} viaRegexp {ztcl::html text} viaHtml} {
    set us [best $cmd $texts $runs]
    lappend rows [format "| %s | %.1f | %.1f |" $name [expr {$us / 1000.0}] [expr {$bytes / double(max($us, 1))}]]
}

# The words of each way over all pages, and those of one way only.
set wr [dict create]
set wh [dict create]
foreach s $texts {
    set wr [dict merge $wr [words [viaRegexp $s]]]
    set wh [dict merge $wh [words [viaHtml $s]]]
}
set both 0
set onlyR {}
set onlyH {}
dict for {w -} $wr { if {[dict exists $wh $w]} { incr both } else { lappend onlyR $w } }
dict for {w -} $wh { if {![dict exists $wr $w]} { lappend onlyH $w } }

puts "[llength $files] pages, [format %.1f [expr {$bytes / 1048576.0}]] MiB, best of $runs runs\n"
puts "| Way | ms | MB/s |"
puts "|---|--:|--:|"
puts [join $rows \n]
puts ""
puts "| Words | Count | Examples |"
puts "|---|--:|---|"
puts "| In both | $both | |"
puts "| Only from the regexp passes | [llength $onlyR] | [join [lrange [lsort $onlyR] 0 9] {, }] |"
puts "| Only from ztcl::html | [llength $onlyH] | [join [lrange [lsort $onlyH] 0 9] {, }] |"
