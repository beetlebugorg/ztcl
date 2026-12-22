# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The table of the command reference (docs/reference/*.txt), in Tcl.
#
# This file was the Tcl form of tools/reference.py (issue 848). A tool
# sources it for the entries, and as a program it writes the command
# table of the shell:
#
#   zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/docs/reference.tcl shell-table
#
# The output is src/shell/reference.txt: the synopsis, the first
# sentence, the examples of one line, the subcommands, and the options of
# each entry, for Tab, the usage line, and the help view of the shell.
# CI checks that the file is current.
#
# docs/dev/reference.md gives the format of a text file: an entry starts
# with `== NAME`, and each other line is `key: value`. A command can
# instead have its own file in the Tcl format of tools/refdoc.tcl
# (docs/reference/NAME.tcl). `reference::parse` runs `refdoc.tcl legacy`
# with the `ztcl` program of zig-out/bin, so it needs the capability exec, and
# gives each such entry in the same shape, with `format 2`, before the
# entries of the text file of its area. Build the `ztcl` program with `zig build`
# first.
#
# An entry is a dict. The keys syn, sub, opt, ex, err, names, and diff
# have a list of values, and the keys does, cap, cost, page, flags, and
# tcl have one value.

package require ztcl::json

namespace eval reference {
    variable root [file dirname [file dirname [file dirname [file normalize [info script]]]]]
    variable folder [file join $root docs reference]
    # The areas of the index, in order, with their titles.
    variable AREAS {
        strings Strings lists Lists dicts {Dicts and arrays} math Math
        variables Variables control {Control flow} procs {Procs and namespaces}
        errors Errors io {Channels and I/O} files {Files and folders}
        time {Time and events} introspection Introspection
        interps {Interpreters and packages} objects Objects threads Threads
        system {The system} ztcl {ztcl modules}
    }
    variable MULTI {syn sub opt ex err names diff}
    variable SINGLE {does cap cost page flags tcl ztcl}
    # Variables for the programs that tools/refdoc.tcl starts, each as
    # NAME=value. A program of exec gets only the variables of
    # --exec-env, and on Windows a program with no SystemRoot cannot open
    # a socket, so the examples of ztcl::tls need it there.
    variable exec_env {}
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

# The `ztcl` program of zig-out/bin.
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
    file mkdir [file dirname $out]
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

# The title of a Markdown link: the text in double quotes, with a
# backslash before each backslash and each double quote.
proc reference::md_title {text} {
    return "\"[string map [list \\ \\\\ \" \\\"] $text]\""
}

# One example as a list item of a page. A command with a backtick goes
# in two backticks. With `runnable`, the item is a Run link whose title
# is the result, and a pair of one element gives a link with no title.
proc reference::md_item {runnable pair} {
    set cmd [lindex $pair 0]
    set code [expr {[string first ` $cmd] >= 0 ? "``$cmd``" : "`$cmd`"}]
    if {!$runnable} {
        set want [lindex $pair 1]
        if {[llength $pair] > 1 && $want ne "" && [string range $want 0 6] ne "error: "} { return "- $code gives `$want`" }
        return "- $code"
    }
    if {[llength $pair] > 1} { return "- \[$code\](run: [md_title [lindex $pair 1]])" }
    return "- \[$code\](run:)"
}

# The Markdown of the page of an entry. With `check`, each example is a
# Run link, for tools/docs/doc-examples.tcl.
proc reference::markdown {e {check 0}} {
    set out [list "# [dict get $e name]" "" "```tcl" {*}[values $e syn] "```" "" [dict get $e does] ""]
    if {[llength [values $e names]]} {
        set parts {}
        foreach n [regexp -all -inline {\S+} [join [values $e names] " "]] { lappend parts "`$n`" }
        lappend out "This page also has [join $parts ", "]." ""
    }
    if {[llength [values $e opt]]} {
        lappend out "## Options" "" "| Option | What it does |" "|---|---|"
        foreach o [values $e opt] {
            lassign [split_sub $o] flag text
            lappend out "| `$flag` | $text |"
        }
        lappend out ""
    }
    if {[llength [values $e sub]]} {
        lappend out "## Subcommands" "" "| Synopsis | What it does |" "|---|---|"
        foreach s [values $e sub] {
            lassign [split_sub $s] syn text
            lappend out "| `$syn` | $text |"
        }
        lappend out ""
    }
    set ex {}
    set errs {}
    foreach pair [examples $e] {
        if {[llength $pair] > 1 && [string range [lindex $pair 1] 0 6] eq "error: "} { lappend errs $pair } else { lappend ex $pair }
    }
    set runnable [expr {$check || (![dict exists $e cap] && ![dict exists $e tcl])}]
    if {[llength $ex]} {
        lappend out "## Examples" ""
        if {$runnable} { lappend out "A click on an example runs it in the shell of the page." "" }
        foreach pair $ex {
            set line [md_item $runnable $pair]
            if {$runnable && [llength $pair] > 1 && [lindex $pair 1] ne ""} { append line ": `[lindex $pair 1]`" }
            lappend out $line
        }
        lappend out ""
    }
    if {[llength $errs]} {
        lappend out "## Errors" ""
        foreach pair $errs {
            lappend out "[md_item $runnable $pair] gives the error `[string range [lindex $pair 1] 7 end]`"
        }
        lappend out ""
    }
    set facts {}
    if {[dict exists $e cap]} {
        lappend facts "- Capability: `[dict get $e cap]`. A new interpreter does not have this command. See \[Limits and capabilities\](../../limits.md)."
    } else {
        lappend facts "- Capability: none."
    }
    set cost [expr {[dict exists $e cost] ? [dict get $e cost] : "one compute unit for the call, and more for the commands that it runs."}]
    lappend facts "- Compute cost: $cost"
    if {[dict exists $e tcl]} {
        set v [dict get $e tcl]
        lappend facts "- Release: Tcl $v only. A script has the command when ztcl follows Tcl $v, with `--tcl $v`. See \[Tcl 9.1\](../../tcl91.md)."
    }
    if {[dict exists $e page]} {
        lappend facts "- The full page: \[[dict get $e name]\](../../[dict get $e page])."
    }
    lappend out "## Facts" "" {*}$facts ""
    if {[llength [values $e diff]]} {
        lappend out "## Differences from Tcl 8.6" ""
        foreach d [values $e diff] { lappend out "- $d" }
        lappend out ""
    }
    return [join $out \n]
}

# Runs tools/refdoc.tcl with the `ztcl` program of zig-out/bin, in the root
# folder. Gives a list of its exit code and its output.
proc reference::refdoc {args} {
    variable root
    variable exec_env
    set env_flags {}
    foreach pair $exec_env { lappend env_flags --exec-env $pair }
    set here [pwd]
    cd $root
    # A run of the examples of an entry ends after 3 minutes, so a stuck
    # example is a failure with its name and does not stop the check.
    set failed [catch {exec [runner] --allow interp,file,channels,exec --exec-timeout 180000 {*}$env_flags --tclsh [file join $root tools refdoc.tcl] {*}$args 2>@1} out opts]
    cd $here
    set code 0
    if {$failed} {
        set code [lindex [dict get $opts -errorcode] 2]
        if {$code eq ""} { set code 1 }
        regsub {\n?child process exited abnormally$} $out {} out
    }
    return [list $code $out]
}

# src/shell/reference.txt: the synopsis, the first sentence, the examples
# of one line, the subcommands, and the options of each entry.
proc reference::shell_table {entries} {
    set out [list "# Made by `tools/docs/reference.tcl shell-table` from docs/reference/*.txt. Do not edit."]
    foreach e $entries {
        lappend out "== [join [names $e] " "]"
        foreach s [values $e syn] { lappend out "syn: $s" }
        # The help view of the shell: the first sentence of the entry,
        # and at most 4 examples of one line each.
        if {[dict exists $e does] && [set does [first_sentence [dict get $e does]]] ne ""} {
            lappend out "does: [string map {\n " "} $does]"
        }
        set shown 0
        foreach x [values $e ex] {
            if {$shown == 4} break
            if {[string first \n $x] >= 0 || [string length $x] > 100 || [string first " => " $x] < 0} continue
            lappend out "ex: $x"
            incr shown
        }
        foreach key {sub opt} {
            foreach line [values $e $key] {
                lassign [split_sub $line] syn text
                lappend out [expr {$text ne "" ? "$key: $syn | [first_sentence $text]" : "$key: $syn"}]
            }
        }
    }
    return "[join $out \n]\n"
}

# The program: only when this file is the script of the `ztcl` program.
if {[info exists ::argv0] && [file normalize $::argv0] eq [file normalize [info script]]} {
    if {$::argv ne "shell-table"} {
        puts stderr "usage: ztcl --allow file,channels,exec --tclsh tools/docs/reference.tcl shell-table"
        exit 2
    }
    fconfigure stdout -encoding utf-8 -translation lf
    puts -nonewline [reference::shell_table [reference::parse]]
    exit 0
}
