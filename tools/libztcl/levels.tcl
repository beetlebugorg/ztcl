# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Checks libztcl at each level of the Tcl C API (ztcl#1904) under PREFIX,
# the --prefix of `zig build libztcl-all`.
#
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/libztcl/levels.tcl PREFIX
#
# For each folder tcl8.6, tcl9.0, and tcl9.1 of PREFIX: the folder has the
# library, and tests/libztcl/level.c, built with the headers and the flags
# of its tcl.pc, runs on it and prints the patch level and the size of a
# length of that level. A level with no headers prints a skip: the source
# tree has no headers of Tcl 9.0 (ztcl#1366).

set here [file dirname [file normalize [info script]]]
source $here/../lib/run.tcl
source $here/../lib/cext.tcl
cext::init -noconfig
if {[llength $argv] != 1} {
    puts stderr "usage: levels.tcl PREFIX"
    exit 2
}
set prefix [file normalize [lindex $argv 0]]
set out [cext::tmpdir]
set win [cext::isWindows]
set mac [expr {!$win && [exec uname -s] eq "Darwin"}]
set fail 0
foreach {api patch size} {8.6 8.6.16 4 9.0 9.0.4 8 9.1 9.1.0 8} {
    set dir $prefix/tcl$api
    if {$win} {
        set lib bin/tcl[string map {. {}} $api][expr {$api eq "8.6" ? "t" : ""}].dll
    } else {
        set lib lib/libtcl$api[expr {$mac ? ".dylib" : ".so"}]
    }
    if {![file isfile $dir/$lib]} {
        puts "FAIL $api: no library $dir/$lib"
        set fail 1
        continue
    }
    if {![file isfile $dir/include/tcl$api/tcl.h]} {
        # Only 9.0 has no headers. At another level, the kit is broken.
        if {$api eq "9.0"} {
            puts "skip $api: the library is built, and packaging/libztcl has no headers of Tcl 9.0 (ztcl#1366)"
        } else {
            puts "FAIL $api: no header $dir/include/tcl$api/tcl.h"
            set fail 1
        }
        continue
    }
    set exe $out/level$api[expr {$win ? ".exe" : ""}]
    set flags [cext::pkgflags $dir/lib/pkgconfig tcl]
    if {$win} {
        file copy -force $dir/$lib $out/
    } else {
        lappend flags -Wl,-rpath,$dir/lib
    }
    if {[catch {exec {*}$cext::cc -O1 -Wall -Werror $cext::root/tests/libztcl/level.c -o $exe {*}$flags 2>@1} msg]} {
        puts "FAIL $api: level.c does not build\n$msg"
        set fail 1
        continue
    }
    if {!$win && !$mac} {cext::checkLdd $exe $dir/lib libtcl$api.so}
    set want "eval 42\nheader $patch\nlibrary $patch\nsize $size count 3 last d"
    catch {exec $exe 2>@1} got
    set got [string map {\r {}} $got]
    if {$got eq $want} {
        puts "ok   $api: [file tail $lib] is Tcl $patch, and a length has $size bytes"
    } else {
        puts "FAIL $api: want\n$want\ngot\n$got"
        set fail 1
    }
}
file delete -force $out
exit $fail
