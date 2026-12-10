# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Runs the thread tests of tests/thread/ and prints the counts.
#
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/suite/thread-tests.tcl [-r runner] [-x flags] [-n runs] [-p prelude] [file.tcl ...]
#
#   -r  The ztcl binary. The default is zig-out/bin/ztcl.
#   -x  Extra flags for the `ztcl` program, for example "--jit-threshold 0" or "--no-jit".
#   -n  Runs each file this many times in a row. The default is 1.
#   -p  A prelude of tests/thread/ that runs after lib.tcl, for example
#       prelude/vm.tcl, which runs each thread at the level vm.
#
# Each file runs after tests/thread/lib.tcl in one interpreter with the
# capabilities thread, event, package, and clock. A line
# "# thread-tests-flags: ..." in a file adds `ztcl` flags, and the file
# then runs with a new root folder for `file` and channels. A line
# "# thread-tests-host-flags: ..." adds `ztcl` flags with no root folder:
# the file runs in host mode, in a new temporary folder. A file passes when its last
# line is "pass N fail 0" and the `ztcl` program exits with 0. Each run has a
# time limit of 120 seconds. The variable TAIL of the environment is the
# count of lines that a failure prints (the default is 20).

source [file join [file dirname [file dirname [file normalize [info script]]]] lib run.tcl]
set here [file dirname [file dirname [file normalize [info script]]]]
set dir [file join $here .. tests thread]
set tcl [file join $here .. zig-out bin ztcl]
set extra {}
set runs 1
set prelude {}
while {[string match -* [lindex $argv 0]]} {
    set argv [lassign $argv o]
    switch -- $o {
        -r {set argv [lassign $argv tcl]}
        -x {set argv [lassign $argv extra]}
        -n {set argv [lassign $argv runs]}
        -p {set argv [lassign $argv prelude]}
        default {exit 2}
    }
}
# A file with flags runs in another folder, so the `ztcl` program path is absolute.
if {[file pathtype $tcl] ne "absolute"} {set tcl [file join [pwd] $tcl]}
set files $argv
if {[llength $files] == 0} {
    foreach f [lsort [glob -directory $dir *.tcl]] {
        if {[file tail $f] ne "lib.tcl"} {lappend files $f}
    }
}
set tail [expr {[info exists ::env(TAIL)] ? $::env(TAIL) : 20}]

# The text of the lines of a file that start with a tag.
proc taggedFlags {file tag} {
    set out {}
    foreach line [split [run::read $file] \n] {
        if {[string first "# $tag: " $line] == 0} {
            lappend out [string range $line [string length "# $tag: "] end]
        }
    }
    join $out " "
}

set bad 0
foreach f $files {
    if {[string first / $f] < 0} {set f [file join $dir $f]}
    set n 0
    set ok 0
    set flags [taggedFlags $f thread-tests-flags]
    set hostflags [taggedFlags $f thread-tests-host-flags]
    set base {--tcl 8.6 --allow thread,event,package,clock}
    while {$n < $runs} {
        incr n
        set root {}
        set preludeHere {}
        if {$flags ne "" || $hostflags ne ""} {
            set root [run::tmpdir ztcl-thread]
            foreach c [list [file join $dir lib.tcl] $f {*}[expr {$prelude ne "" ? [list [file join $dir $prelude]] : {}}]] {
                file copy -force $c $root
            }
            if {$prelude ne ""} {set preludeHere [list [file tail $prelude]]}
        }
        if {$hostflags ne ""} {
            set cwd [pwd]
            cd $root
            lassign [run::capture timeout 120 $tcl {*}$base {*}[run::words $hostflags] {*}[run::words $extra] lib.tcl {*}$preludeHere [file tail $f]] rc out
            cd $cwd
        } elseif {$root ne ""} {
            set cwd [pwd]
            cd $root
            lassign [run::capture timeout 120 $tcl {*}$base {*}[run::words $flags] --root $root {*}[run::words $extra] lib.tcl {*}$preludeHere [file tail $f]] rc out
            cd $cwd
        } else {
            lassign [run::capture timeout 120 $tcl {*}$base {*}[run::words $extra] [file join $dir lib.tcl] {*}[expr {$prelude ne "" ? [list [file join $dir $prelude]] : {}}] $f] rc out
        }
        if {$root ne ""} {file delete -force $root}
        set last [lindex [split $out \n] end]
        if {[regexp {^pass .* fail 0$} $last] && $rc == 0} {incr ok}
        if {$ok != $n} {
            puts [run::tail $out $tail]
            puts "status $rc"
            break
        }
    }
    puts [format {%-20s %s, %d of %d runs} [file tail $f] $last $ok $runs]
    if {$ok != $runs} {set bad 1}
}
exit $bad
