# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Runs test files of tcllib 2.0 on ztcl, over the built-in modules.
#
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/suite/tcllib-tests.tcl [-r runner] name ...
#
# For example, the names are json and json_write. The script fetches
# tcllib 2.0 with a SHA-256 check to zig-out/tcllib, checks that its
# license is the BSD-style license of tcllib, and runs each file
# modules/MODULE/NAME.test with tools/suite/tcltest.tcl. The module of a name is
# the part before "_". The commands of the tcllib test harness
# (devtools/testutilities.tcl) come from tools/suite/tcllib-shim.tcl, which
# loads the package with `package require` from the built-in modules. The
# repository has no copy of tcllib.
#
# Prints one line for each file with the counts, then the names of the
# tests that fail. Exits with 1 when a file stops before its end.

source [file join [file dirname [file dirname [file normalize [info script]]]] lib fetch.tcl]
source [file join [file dirname [file dirname [file normalize [info script]]]] lib run.tcl]
set here [file dirname [file dirname [file normalize [info script]]]]
set tcl [file join $here .. zig-out bin ztcl]
if {[lindex $argv 0] eq "-r"} {
    set tcl [lindex $argv 1]
    set argv [lrange $argv 2 end]
} elseif {[string match -* [lindex $argv 0]]} {
    exit 2
}
if {[file pathtype $tcl] ne "absolute"} {set tcl [file join [pwd] $tcl]}
set dir [file join $here .. zig-out tcllib]
set url https://github.com/tcltk/tcllib/archive/refs/tags/tcllib-2-0.tar.gz
set sum c239f54cedc2fc11eb9fd5a7bbf2df1e12965937cd7fd1110e17383ec8f5e632
if {![file isdirectory [file join $dir modules]]} {
    file mkdir $dir
    set tgz [file join $dir tcllib.tar.gz]
    if {[catch {fetch::download $url $tgz}]} {exit 1}
    if {![fetch::sumok $tgz $sum]} {
        puts stderr "the SHA-256 of tcllib does not match"
        exit 1
    }
    if {[catch {exec tar xzf $tgz -C $dir --strip-components=1}]} {exit 1}
    file delete $tgz
}
# Rule 9 of the tasks: the test files run only under the license of tcllib.
if {[string first {The authors hereby grant permission to use, copy, modify, distribute} [run::read [file join $dir license.terms]]] < 0} {
    puts stderr "the license of tcllib is not the expected BSD-style license"
    exit 1
}
set rc 0
foreach name $argv {
    set mod [lindex [split $name _] 0]
    set root [run::tmpdir ztcl-tcllib]
    file mkdir $root/modules
    file copy -force [file join $dir modules $mod] $root/modules/$mod
    # The test file reads its data files from the folder of the module.
    set f [open $root/cd.tcl w]
    puts $f "cd /modules/$mod"
    close $f
    lassign [run::capture timeout 600 $tcl --tcl 8.6 --compute 2000000000 --mem 2147483648 --allow channels,file,clock \
        --root $root --scripts $root/cd.tcl [file join $here suite tcltest.tcl] [file join $here suite tcllib-shim.tcl] \
        $root/modules/$mod/$name.test [file join $here suite tcltest-end.tcl]] - out
    file delete -force $root
    set line ""
    foreach l [split $out \n] {
        if {[regexp {^pass [0-9]+ fail} $l]} {set line $l}
    }
    puts [format {%-16s %s} $name.test [expr {$line ne "" ? $line : "no result (the file stopped early)"}]]
    foreach l [split $out \n] {
        if {[string match "FAIL *" $l]} {puts "    $l"}
    }
    if {$line eq ""} {
        puts [run::tail $out 5]
        set rc 1
    }
}
exit $rc
