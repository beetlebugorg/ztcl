# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Checks that each page of the built site has the search field of the
# header: an element with the id site-q. The check reads each HTML file
# of the site. A redirect page (a meta refresh) is no page and has no
# header. No other page is an exception.
#
# Use: zig-out/bin/ztcl --allow file,channels --tclsh tests/site-field.tcl SITE
# Exit status: 0 pass, 1 fail.

set site [lindex $argv 0]
if {$site eq "" || ![file isfile [file join $site index.html]]} {
    puts stderr "usage: site-field.tcl SITE: SITE is a built site"
    exit 2
}

# The HTML files under DIR.
proc pages {dir} {
    set out {}
    foreach f [glob -nocomplain -directory $dir *] {
        if {[file isdirectory $f]} {
            lappend out {*}[pages $f]
        } elseif {[string match *.html $f]} {
            lappend out $f
        }
    }
    return $out
}

set count 0
set bad {}
foreach f [lsort [pages $site]] {
    set c [open $f]
    set text [read $c]
    close $c
    if {[string first {http-equiv="refresh"} $text] >= 0} continue
    incr count
    if {[string first {id="site-q"} $text] < 0} {
        lappend bad [string range $f [string length $site/] end]
    }
}
if {[llength $bad]} {
    puts "FAIL: these pages have no search field (id=\"site-q\"):"
    foreach b $bad { puts "  $b" }
    exit 1
}
puts "ok: each page has the search field ($count pages)"
