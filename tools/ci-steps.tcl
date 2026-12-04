# SPDX-License-Identifier: BSD-2-Clause
#
# The steps of CI against the list of docs/dev/ci-steps.tsv (ztcl#1289).
#
#   ztcl --allow file,channels --tclsh tools/ci-steps.tcl list
#   ztcl --allow file,channels --tclsh tools/ci-steps.tcl check ?LIST?
#
# `list` prints one line for each step with `run:` of the workflows of
# WORKFLOWS: the workflow, the job, and the step, with tabs between them.
# The step is its `name:`, or `run: ` and the first line of its command
# when it has no name.
#
# `check` compares the steps with the list (default docs/dev/ci-steps.tsv)
# and fails when a step has no row, or a row has no step. A row is the
# three words of `list` and a mark:
#
#   gate CHECK,...   the checks of tools/gate.tcl that run the step
#   no REASON        the gate does not run it: it needs macOS, Windows,
#                    a device, a secret, or a tool that the gate machine
#                    has not; or it only prepares the machine of CI
#
# `check` also fails when a mark `gate` names a check that tools/gate.tcl
# does not have, so the list and the gate stay together.
#
# The reader knows only the form of the workflows of this repository:
# jobs at an indent of 2, steps that start with `- ` in `steps:`, and a
# `run:` on one line or as a block after `|`.

set WORKFLOWS {ci.yml docs.yml npm.yml size.yml}

proc indentOf {line} {
    expr {[string length $line] - [string length [string trimleft $line " "]]}
}

# The steps of one workflow file: a list of {job step}.
proc steps {path} {
    set f [open $path]
    set lines [split [read $f] \n]
    close $f
    set out {}
    set inJobs 0
    set job ""
    set name ""
    set run ""
    set stepIndent -1
    set n [llength $lines]
    for {set i 0} {$i < $n} {incr i} {
        set line [lindex $lines $i]
        set t [string trimleft $line " "]
        if {$t eq "" || [string index $t 0] eq "#"} continue
        set ind [indentOf $line]
        if {$ind == 0} {
            set inJobs [expr {$t eq "jobs:"}]
            continue
        }
        if {!$inJobs} continue
        if {$ind == 2 && [regexp {^([A-Za-z0-9_-]+):\s*$} $t -> j]} {
            set job $j
            set stepIndent -1
            continue
        }
        # A new step: `- ` at the indent of the list of steps.
        if {[string match "- *" $t] && ($stepIndent < 0 || $ind == $stepIndent)} {
            if {$stepIndent < 0 && ![regexp {^- (name|uses|run|id|if|with|env|shell|timeout-minutes|working-directory|continue-on-error):} $t]} continue
            set stepIndent $ind
            set name ""
            set t [string range $t 2 end]
            incr ind 2
        }
        if {$stepIndent < 0} continue
        if {[regexp {^name:\s*(.*)$} $t -> v] && $ind == $stepIndent + 2} {
            set name [string trim $v]
            continue
        }
        if {[regexp {^run:\s*(.*)$} $t -> v] && $ind == $stepIndent + 2} {
            set v [string trim $v]
            if {$v in {| > |- >-}} {
                set first ""
                for {set k [expr {$i + 1}]} {$k < $n} {incr k} {
                    set l [lindex $lines $k]
                    set lt [string trim $l]
                    if {$lt eq ""} continue
                    if {[indentOf $l] <= $ind} break
                    if {$first eq "" && [string index $lt 0] ne "#"} { set first $lt }
                }
                set v $first
            }
            lappend out [list $job [expr {$name ne "" ? $name : "run: $v"}]]
        }
    }
    return $out
}

proc allSteps {root} {
    set out {}
    foreach w $::WORKFLOWS {
        foreach s [steps [file join $root .github workflows $w]] {
            lappend out [join [list $w {*}$s] \t]
        }
    }
    return $out
}

# The names of the checks of tools/gate.tcl, from the text of `checks`.
proc gateChecks {root} {
    set f [open [file join $root tools gate.tcl]]
    set text [read $f]
    close $f
    set out {}
    set in 0
    foreach line [split $text \n] {
        if {[string match "proc gate::checks *" $line]} { set in 1; continue }
        if {$in && [string match "\}*" $line]} break
        if {$in && [regexp {^        ([a-z0-9.-]+)\s+(\{[^\}]*\}|[a-z0-9.-]+)\s+\{} $line -> c]} { lappend out $c }
    }
    return $out
}

set root [file dirname [file dirname [file normalize [info script]]]]
set mode [lindex $argv 0]
switch -- $mode {
    list {
        foreach s [allSteps $root] { puts $s }
    }
    check {
        set path [expr {[llength $argv] > 1 ? [lindex $argv 1] : [file join $root docs dev ci-steps.tsv]}]
        set f [open $path]
        set rows {}
        foreach line [split [read $f] \n] {
            if {$line eq "" || [string index $line 0] eq "#"} continue
            set p [split $line \t]
            if {[llength $p] != 4} { puts "ci-steps: a row needs 4 fields with tabs: $line"; exit 1 }
            dict set rows [join [lrange $p 0 2] \t] [lindex $p 3]
        }
        close $f
        set checks [gateChecks $root]
        set bad 0
        set seen {}
        foreach s [allSteps $root] {
            dict set seen $s 1
            if {![dict exists $rows $s]} {
                puts "ci-steps: a step of CI has no row in $path: [string map {\t " / "} $s]"
                incr bad
                continue
            }
            set mark [dict get $rows $s]
            if {[regexp {^gate (.+)$} $mark -> names]} {
                foreach c [split $names ,] {
                    if {$c ni $checks} { puts "ci-steps: tools/gate.tcl has no check $c ([string map {\t " / "} $s])"; incr bad }
                }
            } elseif {![regexp {^no .+} $mark]} {
                puts "ci-steps: the mark is `gate CHECK,...` or `no REASON`: $mark"
                incr bad
            }
        }
        dict for {s mark} $rows {
            if {![dict exists $seen $s]} { puts "ci-steps: a row has no step in CI: [string map {\t " / "} $s]"; incr bad }
        }
        if {$bad} { puts "ci-steps: $bad problems"; exit 1 }
        puts "ci-steps: [dict size $seen] steps, each with a row"
    }
    default {
        puts stderr "usage: tools/ci-steps.tcl list | check ?LIST?"
        exit 2
    }
}
