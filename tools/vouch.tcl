# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The list of trusted people of the project: .github/VOUCHED.td, in the
# format of vouch (github.com/mitchellh/vouch, MIT). Each line has one
# handle, with an optional platform ("github:NAME"). A "-" before the
# handle denounces the person, and the text after the handle is the
# reason. A line that starts with "#" is a comment. The handles stay in
# alphabetical order, and a match ignores case.
#
#   ztcl --allow file,channels,exec --tclsh tools/vouch.tcl check NAME
#   ztcl --allow file,channels,exec --tclsh tools/vouch.tcl add NAME ?REASON?
#   ztcl --allow file,channels,exec --tclsh tools/vouch.tcl denounce NAME REASON
#   ztcl --allow file,channels,exec --tclsh tools/vouch.tcl issue REPO N
#
# check prints vouched, denounced, or unknown. add and denounce write the
# file. issue looks up the author of issue N of REPO with gh: a vouched
# author gets the label "vouched", and the issue of a denounced author is
# closed. The issue of an unknown author stays open for the usual triage
# (ISSUES.md). An owner of the project adds or denounces a person; the
# change lands as a commit of the file.

set file [file join [file dirname [file dirname [file normalize [info script]]]] .github VOUCHED.td]

# The handle of NAME, as the file writes it: "github:name".
proc handle {name} {
    set name [string trimleft $name @]
    if {![string match *:* $name]} { set name github:$name }
    return [string tolower $name]
}

# The lines of the file: {comment TEXT} or {entry HANDLE DENOUNCED REASON}.
proc readList {} {
    set out {}
    if {![file exists $::file]} { return $out }
    set f [open $::file]
    set text [read $f]
    close $f
    foreach l [split [string trimright $text \n] \n] {
        set t [string trim $l]
        if {$t eq "" || [string match #* $t]} { lappend out [list comment $l]; continue }
        set bad [string match -* $t]
        set t [string trimleft $t -]
        regexp {^(\S+)\s*(.*)$} $t -> h reason
        lappend out [list entry [handle $h] $bad $reason]
    }
    return $out
}

proc writeList {lines} {
    set head {}
    set entries {}
    foreach l $lines {
        if {[lindex $l 0] eq "comment"} { lappend head [lindex $l 1] } else { lappend entries $l }
    }
    set entries [lsort -index 1 $entries]
    set f [open $::file w]
    foreach l $head { puts $f $l }
    foreach e $entries {
        lassign $e - h bad reason
        puts $f [string trimright "[expr {$bad ? "-" : ""}]$h $reason"]
    }
    close $f
}

proc status {name} {
    set h [handle $name]
    foreach l [readList] {
        if {[lindex $l 0] eq "entry" && [lindex $l 1] eq $h} {
            return [expr {[lindex $l 2] ? "denounced" : "vouched"}]
        }
    }
    return unknown
}

proc put {name bad reason} {
    set h [handle $name]
    set lines [lmap l [readList] {
        if {[lindex $l 0] eq "entry" && [lindex $l 1] eq $h} continue
        set l
    }]
    lappend lines [list entry $h $bad $reason]
    writeList $lines
}

lassign $argv cmd a b
switch -- $cmd {
    check { puts [status $a] }
    add { put $a 0 [join [lrange $argv 2 end]] }
    denounce {
        if {[llength $argv] < 3} { puts stderr "denounce needs a reason"; exit 2 }
        put $a 1 [join [lrange $argv 2 end]]
    }
    issue {
        set author [exec gh issue view $b -R $a --json author -q .author.login]
        set s [status $author]
        switch -- $s {
            vouched { exec gh issue edit $b -R $a --add-label vouched }
            denounced { exec gh issue close $b -R $a -c "The project does not take issues from this account." }
        }
        puts "$author $s"
    }
    default {
        puts stderr "use: vouch.tcl check NAME | add NAME ?REASON? | denounce NAME REASON | issue REPO N"
        exit 2
    }
}
