# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Checks the form of the pages of docs/why/ (docs/dev/pages.md).
#
#   zig-out/bin/ztcl --allow file,channels --tclsh tests/why-pages.tcl ?PAGE.md ...?
#
# With no PAGE, it checks each page of the folder: the index has a row
# for each page, and each page is in the list of the site. Then it runs
# its own test: a copy of a page with one part removed must fail.
#
# A page has its headings in the order of `form`, and the table
# `Claim | Proof`. Each row of the table has a link in the column Proof,
# or names the example. Each file that a link of the page names exists.
# A code span after a link in the column Proof, such as the name of a
# test, is a text of the linked file. The page has at least one example
# after a line `<!-- run -->`, with its output in a text block. guis.md
# has no claim and no example: it points to ztk.
#
# The exit code is 1 when a page has a fault.

set root [file dirname [file dirname [file normalize [info script]]]]
set why [file join $root docs why]

set form {
    {## Who has this problem}
    {## What people use today}
    {## What ztcl gives}
    {## Example}
    {## The numbers}
    {## The limits of this claim}
    {## Next}
}
# The headings that a page can leave out.
set optional {{## The numbers}}
# The form of guis.md.
set short {
    {## Who has this problem}
    {## The limits of this claim}
    {## Next}
}

proc readfile {path} {
    set f [open $path r]
    fconfigure $f -encoding utf-8
    set text [read $f]
    close $f
    return $text
}

# The lines of a page outside its code blocks.
proc prose {text} {
    set out {}
    set code 0
    foreach line [split $text \n] {
        if {[string match "```*" $line]} {
            set code [expr {!$code}]
        } elseif {!$code} {
            lappend out $line
        }
    }
    return $out
}

# The lines of the section with the heading HEAD.
proc section {lines head} {
    set out {}
    set in 0
    foreach line $lines {
        if {[string match "## *" $line]} {
            set in [expr {$line eq $head}]
        } elseif {$in && $line ne ""} {
            lappend out $line
        }
    }
    return $out
}

# The links to files in a text: a list of the start of each one, its end,
# and the file.
proc links {text} {
    global why
    set out {}
    foreach {all target} [regexp -all -inline -indices {\]\(([^)\s]+)\)} $text] {
        set path [regsub {#.*$} [string range $text {*}$target] ""]
        if {$path eq "" || [regexp {^[a-z]+:} $path]} continue
        lappend out [list [lindex $all 0] [lindex $all 1] [file normalize [file join $why $path]]]
    }
    return $out
}

# The faults of the column Proof of a row.
proc proof {cell} {
    set out {}
    set links [links $cell]
    if {![llength $links] && [string first "example below" $cell] < 0} {
        lappend out "a proof with no link: $cell"
    }
    set n [llength $links]
    for {set i 0} {$i < $n} {incr i} {
        lassign [lindex $links $i] - from file
        set to [expr {$i + 1 < $n ? [lindex $links [expr {$i + 1}] 0] : [string length $cell]}]
        if {![file isfile $file]} continue
        # Only the names after "LINK: " are texts of the file.
        set rest [string range $cell $from+1 $to]
        if {![string match ":*" $rest]} continue
        foreach {- span} [regexp -all -inline {`([^`]+)`(?!\])} [regsub {\[[^\[]*$} $rest ""]] {
            if {[string first $span [readfile $file]] < 0} {
                lappend out "[file tail $file] does not have the text `$span`"
            }
        }
    }
    return $out
}

# The faults of the text of a page.
proc faults {name text} {
    global form optional short
    set out {}
    set lines [prose $text]
    set guis [expr {$name eq "guis.md"}]
    if {![string match "# Why ztcl: *" [lindex $lines 0]]} {lappend out "the first line is not `# Why ztcl: CASE`"}
    if {[lindex $lines 2] eq "" || [string match "#*" [lindex $lines 2]]} {lappend out "no sentence with the reason after the title"}
    set have [lsearch -all -inline $lines "## *"]
    set want {}
    foreach h [expr {$guis ? $short : $form}] {
        if {$h ni $optional || $h in $have} {lappend want $h}
    }
    if {$have ne $want} {lappend out "the headings are [join $have {, }], not [join $want {, }]"}
    foreach l [links [join $lines \n]] {
        if {![file exists [lindex $l 2]]} {lappend out "a link to a missing file: [lindex $l 2]"}
    }
    if {[llength [lsearch -all [section $lines "## Next"] "- *"]] > 5} {lappend out "more than 5 links in Next"}
    if {$guis} {return $out}
    set rows [lsearch -all -inline [section $lines "## What ztcl gives"] "|*"]
    if {[lindex $rows 0] ne "| Claim | Proof |"} {lappend out "no table `Claim | Proof`"}
    if {[llength $rows] < 3} {lappend out "no claim"}
    foreach row [lrange $rows 2 end] {
        set cells [split [string trim $row "| "] |]
        if {[llength $cells] != 2} {lappend out "a row with [llength $cells] cells: $row"; continue}
        lappend out {*}[proof [string trim [lindex $cells 1]]]
    }
    if {![regexp {\n<!-- run(: [^>]*)? -->\n```tcl\n.*?\n```\n\n```text\n} $text]} {
        lappend out "no example `<!-- run -->` with its output"
    }
    return $out
}

set bad 0
proc report {name faults} {
    global bad
    if {![llength $faults]} {
        puts "ok: $name"
        return
    }
    incr bad
    foreach f $faults {puts "FAIL $name: $f"}
}

set pages $argv
if {![llength $pages]} {set pages [lsort [glob -directory $why *.md]]}
foreach p $pages {
    set name [file tail $p]
    # numbers.md tells how to make the tables. It is no page of a reason.
    if {$name in {README.md numbers.md}} continue
    report $name [faults $name [readfile $p]]
}

if {![llength $argv]} {
    set index [readfile $why/README.md]
    set site [readfile $root/docs/site/fm/pages.fm]
    set out {}
    foreach p $pages {
        set name [file tail $p]
        if {$name eq "numbers.md"} continue
        if {$name ne "README.md" && [string first "]($name)" $index] < 0} {lappend out "no row for $name"}
        if {[string first "docs/why/$name " $site] < 0} {lappend out "$name is not in docs/site/fm/pages.fm"}
    }
    foreach l [links $index] {
        if {![file exists [lindex $l 2]]} {lappend out "a link to a missing file: [lindex $l 2]"}
    }
    report README.md $out

    # The test of this check: each change must give a fault.
    set text [readfile $why/untrusted-code.md]
    foreach {what from to} {
        "a missing section" "## The limits of this claim\n" ""
        "a wrong name of a test" "`the optional commands are absent by default`" "`no such test`"
        "a missing file" "../../SECURITY.md" "../../NO.md"
        "an example with no run line" "<!-- run: --allow thread -->\n" ""
    } {
        set changed [string map [list $from $to] $text]
        if {$changed eq $text} {
            report "the self test" [list "untrusted-code.md has no `$from`"]
        } else {
            report "$what is a fault" [expr {[llength [faults untrusted-code.md $changed]] ? {} : {{the check found no fault}}}]
        }
    }
}
exit [expr {$bad ? 1 : 0}]
