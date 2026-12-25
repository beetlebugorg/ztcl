# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Checks the form of the pages of docs/why/ (ztcl#1402). Each page has
# the same sections in the same order, a proof with a link for each claim,
# an example with its output, and at most five links at the end. The page
# guis.md points to ztk only, so it has no claims and no example.
# A test that a proof names with quotes must be in the linked file.
#
#   zig-out/bin/ztcl --allow file,channels --tclsh tools/docs/why-pages.tcl ?ROOT?

set root [expr {$argc ? [lindex $argv 0] : [file dirname [file dirname [file dirname [file normalize [info script]]]]]}]
set full {{Who has this problem} {What people use today} {What ztcl gives} Example {The limits of this claim} Next}
set short {{Who has this problem} {The limits of this claim} Next}
set faults 0

proc fault {page text} {
    puts "docs/why/$page: $text"
    incr ::faults
}

proc read_file {path} {
    set f [open $path]
    fconfigure $f -encoding utf-8
    set text [read $f]
    close $f
    return $text
}

# The sections of a page: a dict of the title and the text. A `#` in a
# fenced block is no heading.
proc sections {text} {
    set out {}
    set title ""
    set fence 0
    foreach line [split $text \n] {
        if {[string match "```*" $line]} { set fence [expr {!$fence}] }
        if {!$fence && [string match "## *" $line]} {
            set title [string range $line 3 end]
            dict set out $title ""
            continue
        }
        dict append out $title $line\n
    }
    return $out
}

# The rows of the table of claims: a proof has a link, and each test that
# it names is in one of the linked files.
proc check_claims {page text folder} {
    set rows 0
    foreach line [split $text \n] {
        if {![string match "| *" $line] || [string match "| Claim |*" $line]} continue
        incr rows
        set proof [lindex [split [string trimright $line "| "] |] end]
        set files {}
        foreach {- target} [regexp -all -inline {\]\(([^)#]+)[^)]*\)} $proof] { lappend files [file join $folder $target] }
        if {![llength $files]} { fault $page "a claim with no link to its proof: $line" }
        foreach {- name} [regexp -all -inline {"([^"]+)"} [string map {` {}} $proof]] {
            set found 0
            foreach f $files {
                if {[file isfile $f] && [string first "\"$name\"" [read_file $f]] >= 0} { set found 1 }
            }
            if {!$found} { fault $page "no linked file has the test \"$name\"" }
        }
    }
    if {!$rows} { fault $page "no claims" }
}

set folder [file join $root docs why]
set index [read_file [file join $folder README.md]]
if {[string first "## When not to choose ztcl" $index] < 0} { fault README.md "no section \"When not to choose ztcl\"" }
set pages 0
foreach path [lsort [glob -directory $folder *.md]] {
    set page [file tail $path]
    set text [read_file $path]
    foreach {- target} [regexp -all -inline {\]\(([^)#]+)[^)]*\)} $text] {
        if {[string match "https:*" $target]} continue
        if {![file exists [file join $folder $target]]} { fault $page "a link to a file that is not there: $target" }
    }
    if {$page eq "README.md"} continue
    incr pages
    if {![string match "# Why ztcl: *" $text]} { fault $page "the title does not start with \"Why ztcl: \"" }
    if {[string first "($page)" $index] < 0} { fault $page "the index has no link to the page" }
    set got [sections $text]
    set want [expr {$page eq "guis.md" ? $short : $full}]
    if {[lrange [dict keys $got] 1 end] ne $want} { fault $page "the sections are [join [lrange [dict keys $got] 1 end] {, }]: they must be [join $want {, }]" }
    if {[dict exists $got Next] && [regexp -all -line {^- } [dict get $got Next]] > 5} { fault $page "more than 5 links in Next" }
    if {$page eq "guis.md"} continue
    if {[dict exists $got {What ztcl gives}]} { check_claims $page [dict get $got {What ztcl gives}] $folder }
    if {[dict exists $got Example] && ![regexp {<!-- run[^\n]*-->\n```tcl\n.*\n```text\n} [dict get $got Example]]} { fault $page "no example with its output" }
}
puts "$pages pages, $faults faults"
exit [expr {$faults > 0}]
