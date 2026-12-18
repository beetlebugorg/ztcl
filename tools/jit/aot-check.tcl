# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Checks the AOT target of the code generators of tier 1
# (src/jit/aot.zig, docs/dev/aot-tasks/ task 05) on each script of
# tests/jit/:
#
# 1. With --jit-aot-check, the `ztcl` program makes the code of each function of
#    tier 1 again with the AOT target, which needs no executable memory,
#    and compares the bytes with the bytes of the JIT. It runs with tier 2
#    on and off, because tier 2 adds counters to the code of tier 1.
# 2. Two runs of the script, each in its own process with its own
#    addresses, write the code of each function with --jit-dump, tier 1
#    and tier 2, and the two folders must have the same bytes. Code with
#    an address of the process in it would differ.
#
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/jit/aot-check.tcl [runner] [script ...]

source [file join [file dirname [file dirname [file normalize [info script]]]] lib run.tcl]

# The files that differ between the folders a and b, or that only one
# has, as `diff -rq` gives them. Windows has no diff.
proc treeDiff {a b} {
    set out {}
    set names [lsort -unique [concat [treeFiles $a ""] [treeFiles $b ""]]]
    foreach n $names {
        set fa [file join $a $n]
        set fb [file join $b $n]
        if {![file exists $fa]} {
            lappend out "Only in $b: $n"
        } elseif {![file exists $fb]} {
            lappend out "Only in $a: $n"
        } elseif {[run::readBinary $fa] ne [run::readBinary $fb]} {
            lappend out "Files $fa and $fb differ"
        }
    }
    return $out
}

# The paths of the files under dir, relative to it. A file `.at` of
# --jit-dump holds the address of the code, for tools/jit/jit-hot.zig:
# it differs in each run, so the check reads only the code.
proc treeFiles {dir prefix} {
    set out {}
    foreach p [glob -nocomplain -directory $dir *] {
        set n [expr {$prefix eq "" ? [file tail $p] : "$prefix/[file tail $p]"}]
        if {[file isdirectory $p]} {
            lappend out {*}[treeFiles $p $n]
        } elseif {[file extension $p] ne ".at"} {
            lappend out $n
        }
    }
    return $out
}
set here [file dirname [file dirname [file normalize [info script]]]]
set root [file dirname $here]
set argv_ $argv
set runner [expr {[llength $argv_] ? [lindex $argv_ 0] : [file join $root zig-out bin ztcl]}]
set scripts [lrange $argv_ 1 end]
if {[file pathtype $runner] ne "absolute"} {set runner [file join [pwd] $runner]}
cd $root
if {![llength $scripts]} {set scripts [lsort [glob tests/jit/*.tcl]]}
set tmp [run::tmpdir ztcl-aot]
set bad 0
set files 0
set fns 0
set bytes 0
set ins 0
foreach f $scripts {
    # The flags of tools/jit/jit-diff.tcl: Tcl 8.6 unless the script names a
    # release.
    set flags {}
    foreach line [split [run::read $f] \n] {
        if {[string first "# jit-diff-flags: " $line] == 0} {
            set flags [run::words [string range $line 18 end]]
            break
        }
    }
    if {[string first --tcl $flags] < 0} {set flags [concat {--tcl 8.6} $flags]}
    incr files
    foreach t2 {{--jit-tier2-count 2} --no-jit-tier2} {
        set r [run::split -timeout 3600 $runner {*}$flags --compute 1000000000 --jit-threshold 0 {*}$t2 --jit-aot-check $f]
        set errLines [split [dict get $r err] \n]
        set fl [lmap l $errLines {if {![string match "aot-check: function*" $l]} continue; set l}]
        if {[llength $fl]} {
            puts "$f ($t2):"
            foreach l $fl {puts $l}
            incr bad
        }
        set n 0
        set b ""
        set i ""
        foreach l $errLines {
            if {[regexp {^aot-check: ([0-9]*) functions} $l - m]} {set n $m}
            if {[regexp {^aot-check: .* ([0-9]*) bytes, ([0-9]*) instructions$} $l - bb ii]} {set b $bb; set i $ii}
        }
        incr fns [expr {$n eq "" ? 0 : $n}]
        # The size of the code of tier 1 alone, from the run with no tier 2.
        if {$t2 eq "--no-jit-tier2"} {
            incr bytes [expr {$b eq "" ? 0 : $b}]
            incr ins [expr {$i eq "" ? 0 : $i}]
        }
    }
    file delete -force $tmp/a $tmp/b
    file mkdir $tmp/a $tmp/b
    foreach d {a b} {
        run::split -timeout 3600 $runner {*}$flags --compute 1000000000 --jit-threshold 0 --jit-tier2-count 2 --jit-dump $tmp/$d $f
    }
    set other [treeDiff $tmp/a $tmp/b]
    if {[llength $other]} {
        puts "$f: two runs gave other code:"
        puts [join [lrange $other 0 4] \n]
        incr bad
    }
}
puts "aot-check.tcl: $files scripts, $fns functions checked, $bad failures"
if {$ins > 0} {puts "aot-check.tcl: tier 1 without tier 2: $bytes bytes of code for $ins instructions, [expr {$bytes / $ins}] bytes each"}
run::cleanup
file delete -force $tmp
exit [expr {$bad != 0}]
