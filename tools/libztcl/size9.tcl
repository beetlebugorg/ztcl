# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Builds libztcl at the levels 8.6, 9.0, and 9.1. At 9.0 and 9.1 it runs:
# tests/libztcl/size9.c, the Tcl_Size slots that _tkinter calls
# (ztcl#1361), tests/libztcl/new9.c, the entry points that only Tcl 9
# has (ztcl#1362), and tests/libztcl/tommath9.c, the bignum functions
# (ztcl#1363), through libtommath.dll on Windows. With TCL9_SRC, the
# folder of a Tcl 9.0 source release, it also builds a package with the
# stub libraries of Tcl 9 (tests/libztcl/stubs9ext.c) and loads it. At
# 8.6 it runs tests/libztcl/tommath86.c, the bignum functions of a
# _tkinter of 8.6 (ztcl#1968), with the headers of the kit. At each
# level it runs tests/libztcl/events.c, the event functions (ztcl#1969),
# and tests/libztcl/limits.c, the limits of an interp on itself
# (ztcl#2568).
#
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/libztcl/size9.tcl [ZIG]
#
# CC is the C compiler: cc by default, `zig cc` on Windows.
# Exit status: 0 passed, 1 failed.

source [file join [file dirname [file normalize [info script]]] levels.tcl]
levels::init [expr {[llength $argv] ? [lindex $argv 0] : "zig"}]
set src $levels::root/tests/libztcl

# Prints the result of the test WHAT: LOG has the messages of the C
# compiler. With none, runs the program. Each check of a program prints a
# line that starts with "ok".
proc report {what log program args} {
    set got ""
    if {$log eq ""} {
        lassign [levels::execute [file dirname $program] $program {*}$args] rc got
        if {$rc == 0} {
            levels::pass "$what ([levels::oks $got] checks)"
            return
        }
        set log "exit status $rc"
    }
    set bad [lsearch -all -inline -not -glob [split $got \n] ok*]
    levels::failed $what [string trim "$log\n[join $bad \n]"]
}

foreach level {8.6 9.0 9.1} {
    set out [levels::build $level]
    if {$out eq ""} continue
    set link [levels::link $level $out]
    # At 8.6, the bignum functions that a _tkinter of 8.6 imports.
    set tests [expr {$level eq "8.6" ? "tommath86 events limits" : "size9 new9 tommath9 events limits"}]
    foreach t $tests {
        set extra {}
        # tommath86 uses the headers of Tcl 8.6.16 of the kit.
        if {$t eq "tommath86"} {lappend extra -I$levels::root/packaging/libztcl/include}
        lappend extra $src/$t.c
        # tommath9 gets its mp_ functions from libtommath.dll, as a
        # _tkinter with TCL_WITH_EXTERNAL_TOMMATH does.
        if {$t eq "tommath9" && $levels::win} {lappend extra $out/lib/libtommath.lib}
        set program [levels::program $t $out]
        report "$level $t" [levels::compile -o $program {*}$extra {*}$link] $program
    }
    if {$level eq "8.6"} continue
    # A package built with the stub libraries and the headers of Tcl 9
    # (tests/libztcl/stubs9ext.c), loaded by tests/libztcl/stubhost9.c.
    set tcl [levels::env TCL9_SRC ""]
    if {$tcl eq "" || ![file isfile $tcl/generic/tclStubLib.c]} {
        puts "SKIP: $level stubs9 (set TCL9_SRC to the folder of a Tcl 9.0 source release)"
        continue
    }
    set tcl [file normalize $tcl]
    if {$levels::win} {
        set ext $out/bin/stubs9ext.dll
        set flags [list -shared -I$tcl/win]
    } else {
        set ext $levels::tmp/stubs9ext.so
        set flags [list -shared -fPIC -I$tcl/unix]
    }
    set log [levels::compile {*}$flags -o $ext -DUSE_TCL_STUBS -I$tcl/generic -I$tcl/libtommath \
        $src/stubs9ext.c $tcl/generic/tclStubLib.c $tcl/generic/tclTomMathStubLib.c]
    set program [levels::program stubhost9 $out]
    if {$log eq ""} {set log [levels::compile -o $program $src/stubhost9.c {*}$link]}
    report "$level stubs9" $log $program $ext
}
levels::done
