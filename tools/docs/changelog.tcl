# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Reads the changelog entries of changes/ (one file for each pull request,
# changes/README.md), in the order of their issue numbers.
#
#   zig-out/bin/ztcl --allow file,channels --tclsh tools/docs/changelog.tcl
#       prints the entries
#   zig-out/bin/ztcl --allow file,channels --tclsh tools/docs/changelog.tcl --release VERSION
#       copies them into the section "## Unreleased" of CHANGELOG.md, and
#       moves their files into changes/VERSION/, the folder of the tag
#
# An entry with the line <!-- notes: no --> is about the work of the
# project and not about ztcl, such as a tool of the lander. Both forms
# leave it out, and a release moves its file with the others.
#
# The entries of a release stay in the folder of its tag, such as
# changes/1.0.0-beta.13/, so the files of each release stay together.

set root [file dirname [file dirname [file dirname [file normalize [info script]]]]]

proc readfile {path} {
    set f [open $path rb]
    fconfigure $f -encoding utf-8
    set d [read $f]
    close $f
    return $d
}

# The text of each entry file, in the order of the number at the start of
# its name, then of its name. Returns {path text own} triples: own is 1
# for an entry with the line <!-- notes: no -->.
proc entries {root} {
    set rows {}
    foreach p [glob -nocomplain -directory [file join $root changes] *.md] {
        set n [file tail $p]
        if {$n eq "README.md"} continue
        if {[regexp {^(\d+)} $n - num]} {
            scan $num %d num
        } else {
            set num [expr {1 << 30}]
        }
        lappend rows [list $num $n $p]
    }
    set out {}
    foreach r [lsort -integer -index 0 [lsort -index 1 $rows]] {
        set text [string trim [readfile [lindex $r 2]]]
        if {$text ne ""} {lappend out [list [lindex $r 2] $text [own $text]]}
    }
    return $out
}

# 1 for the TEXT of an entry that stays out of the notes of a release.
proc own {text} {
    regexp -line {^<!--\s*notes:\s*no\s*-->\s*$} $text
}

# CHANGELOG.md with the entries at the end of the list of its section
# "## Unreleased".
proc with_entries {changelog texts} {
    set head "## Unreleased\n"
    set i [string first $head $changelog]
    if {$i < 0} {
        # After a release, the section of the last release is the first
        # one: the new section goes before it.
        set i [string first "\n## " $changelog]
        set i [expr {$i < 0 ? [string length $changelog] : $i + 1}]
        set changelog "[string range $changelog 0 $i-1]$head\n[string range $changelog $i end]"
    }
    set j [string first "\n## " $changelog [expr {$i + [string length $head]}]]
    set end [expr {$j < 0 ? [string length $changelog] : $j + 1}]
    set body [string trimright [string range $changelog [expr {$i + [string length $head]}] $end-1] "\n"]
    set add [join $texts "\n"]
    if {[string trim $body] ne ""} {
        set body "$body\n$add\n\n"
    } else {
        set body "\n$add\n\n"
    }
    return [string range $changelog 0 $i-1]$head$body[string range $changelog $end end]
}

set found [entries $root]
if {[lindex $argv 0] eq "--release" && [llength $argv] == 2} {
    set version [lindex $argv 1]
    if {![regexp {^\d+\.\d+\.\d+(-[a-z]+\.\d+)?$} $version]} {
        puts stderr "changelog: \"$version\" is not a version, such as 1.0.0-beta.13"
        exit 1
    }
    set dir [file join $root changes $version]
    if {[file exists $dir]} {
        puts stderr "changelog: $dir exists: the release $version has its entries"
        exit 1
    }
    set path [file join $root CHANGELOG.md]
    set texts {}
    foreach e $found {if {![lindex $e 2]} {lappend texts [lindex $e 1]}}
    set new [with_entries [readfile $path] $texts]
    set f [open $path wb]
    fconfigure $f -encoding utf-8
    puts -nonewline $f $new
    close $f
    file mkdir $dir
    foreach e $found {file rename [lindex $e 0] [file join $dir [file tail [lindex $e 0]]]}
    puts "changelog: [llength $texts] entries in CHANGELOG.md, [expr {[llength $found] - [llength $texts]}] with notes: no, and all [llength $found] in changes/$version/"
} elseif {[llength $argv]} {
    puts stderr "usage: tools/docs/changelog.tcl ?--release VERSION?"
    exit 1
} else {
    foreach e $found {if {![lindex $e 2]} {puts [lindex $e 1]}}
}
