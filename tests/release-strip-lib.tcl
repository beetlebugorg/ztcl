# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Tests the libztcl SDK for Linux after tools/release/strip.tcl
# (ztcl#2585).
#
#   tclsh tests/release-strip-lib.tcl SDK FULL-LIBRARY DEBUG-FILE
#
# SDK is the folder of the SDK with the stripped library, FULL-LIBRARY is
# the library before the strip, and DEBUG-FILE is its debug data. The
# library has no debug data, and `nm -D` gives the same dynamic symbols as
# before. tools/libztcl/kit.tcl builds a C extension and a C program with
# the SDK and runs them on the stripped library. The debug file gives the
# source line of a function of the C API.
#
# It needs a C compiler, and nm and addr2line of binutils.

if {[llength $argv] != 3} {
    puts stderr "usage: release-strip-lib.tcl SDK FULL-LIBRARY DEBUG-FILE"
    exit 2
}
lassign $argv sdk full debug
set root [file dirname [file dirname [file normalize [info script]]]]
set self [list [info nameofexecutable]]
if {[string match ztcl* [file tail [lindex $self 0]]]} {lappend self --allow file,channels,exec,env --tclsh}
set lib [lindex [glob $sdk/lib/libtcl*.so] 0]
set bad 0

proc check {name ok {detail ""}} {
    if {$ok} {
        puts "ok   $name"
    } else {
        incr ::bad
        puts "FAIL $name: $detail"
    }
}

set sections [exec readelf -SW $lib]
check "the library has no debug data" [expr {![regexp {\.debug_|\.symtab} $sections]}] $sections
check "the library names its debug file" [string match "*.gnu_debuglink*" $sections] $sections
set before [exec nm -D $full]
set after [exec nm -D $lib]
set count [regexp -all -line { T Tcl_} $after]
check "nm -D gives the same symbols as before, $count of them functions Tcl_*" [expr {$before eq $after && $count > 500}] "[llength [split $before \n]] before, [llength [split $after \n]] after"
set code [catch {exec {*}$self $root/tools/libztcl/kit.tcl $sdk 2>@1} out]
check "a C extension and a C program run on the library" [expr {!$code}] $out
regexp -line {^([0-9a-f]+) T Tcl_CreateInterp$} $after - at
set out [exec addr2line -fe $debug 0x$at]
check "the debug file gives the line of Tcl_CreateInterp" [regexp {\.zig:\d+} $out] $out
exit [expr {$bad ? 1 : 0}]
