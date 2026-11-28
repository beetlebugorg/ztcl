# SPDX-License-Identifier: BSD-2-Clause
#
# The table of the command reference (docs/reference/*.txt), in Tcl.
#
# This file is the Tcl form of tools/reference.py (issue 848). A tool
# sources it for the entries, and as a program it writes the command
# table of the shell:
#
#   zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/reference.tcl shell-table
#
# The output is src/shell/reference.txt: the synopsis, the subcommands,
# and the options of each entry, for Tab and the hint row of the shell.
# CI checks that the file is current.
#
# docs/dev/reference.md gives the format of a text file: an entry starts
# with `== NAME`, and each other line is `key: value`. A command can
# instead have its own file in the Tcl format of tools/refdoc.tcl
# (docs/reference/NAME.tcl). `reference::parse` runs `refdoc.tcl legacy`
# with the runner of zig-out/bin, so it needs the capability exec, and
# gives each such entry in the same shape, with `format 2`, before the
# entries of the text file of its area. Build the runner with `zig build`
# first.
#
# An entry is a dict. The keys syn, sub, opt, ex, err, names, and diff
# have a list of values, and the keys does, cap, cost, page, flags, and
# tcl have one value.

package require ztcl::json

namespace eval reference {
    variable root [file dirname [file dirname [file normalize [info script]]]]
    variable folder [file join $root docs reference]
    # The areas of the index, in order, with their titles.
    variable AREAS {
        strings Strings lists Lists dicts {Dicts and arrays} math Math
        variables Variables control {Control flow} procs {Procs and namespaces}
        errors Errors channels {Files and channels} events Events
        interps {Interpreters and packages} objects Objects threads Threads
        system {The system} ztcl {ztcl modules}
    }
    variable MULTI {syn sub opt ex err names diff}
    variable SINGLE {does cap cost page flags tcl}
}

# Ends the program with a message, as a tool does for bad input.
proc reference::fail {message} {
    puts stderr $message
    exit 1
}

proc reference::readfile {path} {
    set f [open $path r]
    fconfigure $f -encoding utf-8
    set text [read $f]
    close $f
    return $text
}

# The ztcl runner of zig-out/bin.
proc reference::runner {} {
    variable root
    # On Windows the folder can have both names, and only ztcl.exe runs.
    foreach name {ztcl.exe ztcl} {
        set path [file join $root zig-out bin $name]
        if {[file isfile $path]} { return $path }
    }
    fail "zig-out/bin/ztcl is missing: run `zig build` first"
}

# The entries of the .tcl files: the JSON that `refdoc.tcl legacy` writes.
proc reference::tcl_entries {} {
    variable root
    set out [file join $root .zig-cache "reference-legacy-[pid].json"]
    set cmd [list [runner] --allow interp,file,channels,exec --tclsh [file join $root tools refdoc.tcl] legacy $out]
    if {[catch {exec {*}$cmd} message]} {
        catch {file delete $out}
        fail "tools/refdoc.tcl legacy: [string trim $message]"
    }
    set entries [ztcl::json parse [readfile $out]]
    file delete $out
    return $entries
}

# The entries of each area in the order of AREAS: first the Tcl entries
# of the area, then the entries of its text file.
proc reference::parse {} {
    variable folder
    variable AREAS
    variable MULTI
    variable SINGLE
    set tcl {}
    foreach e [tcl_entries] {
        dict set e format 2
        dict set e line 1
        lappend tcl $e
    }
    set entries {}
    foreach {area title} $AREAS {
        foreach e $tcl {
            if {[dict get $e area] eq $area} { lappend entries $e }
        }
        set path [file join $folder $area.txt]
        if {![file exists $path]} continue
        set entry {}
        set n 0
        foreach line [split [string map [list \r\n \n] [readfile $path]] \n] {
            incr n
            if {[string trim $line] eq "" || [string index $line 0] eq "#"} continue
            if {[string range $line 0 2] eq "== "} {
                if {$entry ne ""} { lappend entries $entry }
                set entry [dict create name [string trim [string range $line 3 end]] area $area file docs/reference/$area.txt line $n]
                continue
            }
            set i [string first ": " $line]
            if {$i < 0 || $entry eq ""} { fail "$path:$n: a line is not `key: value`: $line" }
            set key [string range $line 0 $i-1]
            set value [string trim [string range $line $i+2 end]]
            if {$key in $MULTI} {
                dict lappend entry $key $value
            } elseif {$key in $SINGLE} {
                if {[dict exists $entry $key]} { fail "$path:$n: a second `$key`" }
                dict set entry $key $value
            } else {
                fail "$path:$n: an unknown key: $key"
            }
        }
        if {$entry ne ""} { lappend entries $entry }
    }
    set seen {}
    foreach e $entries {
        set where "[dict get $e file]:[dict get $e line]"
        if {[dict exists $seen [dict get $e name]]} { fail "$where: a second entry for [dict get $e name]" }
        dict set seen [dict get $e name] 1
        if {![dict exists $e does]} { fail "$where: [dict get $e name] has no `does`" }
    }
    return $entries
}

# The values of a key of an entry, or an empty list.
proc reference::values {e key} {
    if {[dict exists $e $key]} { return [dict get $e $key] }
    return {}
}

# The page folder of a command: `::` and the characters that a URL does
# not keep become `-`.
proc reference::slug {name} {
    set s [string trim [regsub -all {[^A-Za-z0-9_-]+} [string trim $name :] -] -]
    return [expr {$s eq "" ? "op" : $s}]
}

# The two parts of `SYNOPSIS | TEXT`: the text before the first ` | `,
# and the rest.
proc reference::split_sub {text} {
    set parts {}
    while {[set i [string first " | " $text]] >= 0} {
        lappend parts [string trim [string range $text 0 $i-1]]
        set text [string range $text $i+3 end]
    }
    lappend parts [string trim $text]
    return [list [lindex $parts 0] [join [lrange $parts 1 end] " | "]]
}

# The examples of an entry: a list of pairs of a command and its result.
# A pair of one element has no check of the result, and an error has the
# result `error: MESSAGE`.
proc reference::examples {e} {
    set out {}
    foreach ex [values $e ex] {
        if {[regexp {^(.*?) =>(?: (.*))?$} $ex -> cmd want]} {
            lappend out [list [string trim $cmd] $want]
        } else {
            lappend out [list [string trim $ex]]
        }
    }
    foreach err [values $e err] {
        lassign [split_sub $err] cmd message
        lappend out [list $cmd "error: $message"]
    }
    return $out
}

# Each command name that the entry covers.
proc reference::names {e} {
    set out [list [dict get $e name]]
    foreach word [regexp -all -inline {\S+} [join [values $e names] " "]] { lappend out $word }
    return $out
}

# The names of the subcommands of an entry: the second word of each
# synopsis.
proc reference::subcommands {e} {
    set out {}
    foreach s [values $e sub] {
        set words [regexp -all -inline {\S+} [lindex [split_sub $s] 0]]
        if {[llength $words] > 1} { lappend out [lindex $words 1] }
    }
    return $out
}

# The first sentence of a description, with no backticks.
proc reference::first_sentence {text} {
    set text [string map {` {}} $text]
    if {[regexp {^(.*?[.!?])(?: |$)} $text -> first]} { return $first }
    return $text
}

# src/shell/reference.txt: the synopsis, the subcommands, and the options
# of each entry.
proc reference::shell_table {entries} {
    set out [list "# Made by `tools/reference.tcl shell-table` from docs/reference/*.txt. Do not edit."]
    foreach e $entries {
        lappend out "== [join [names $e] " "]"
        foreach s [values $e syn] { lappend out "syn: $s" }
        foreach key {sub opt} {
            foreach line [values $e $key] {
                lassign [split_sub $line] syn text
                lappend out [expr {$text ne "" ? "$key: $syn | [first_sentence $text]" : "$key: $syn"}]
            }
        }
    }
    return "[join $out \n]\n"
}

# The program: only when this file is the script of the runner.
if {[info exists ::argv0] && [file normalize $::argv0] eq [file normalize [info script]]} {
    if {$::argv ne "shell-table"} {
        puts stderr "usage: ztcl --allow file,channels,exec --tclsh tools/reference.tcl shell-table"
        exit 2
    }
    fconfigure stdout -encoding utf-8 -translation lf
    puts -nonewline [reference::shell_table [reference::parse]]
    exit 0
}
