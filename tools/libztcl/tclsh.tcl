# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Builds the tclsh of Tcl 8.6.16 (unix/tclAppInit.c) twice, against the
# libtcl8.6 of the host and against libztcl, and runs scripts on both.
# The output and the exit code of each script must be equal.
#
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/libztcl/tclsh.tcl [LIBDIR] [SCRIPT...]
#
# LIBDIR has libtcl8.6.so of `zig build libztcl` (default zig-out/lib).
# The default scripts are tests/libztcl/tclsh-*.tcl. The Tcl source comes
# from tools/fetch/fetch-tcl.tcl. TCLSH and CC are as in check.tcl.

set here [file dirname [file normalize [info script]]]
source $here/../lib/run.tcl
source $here/../lib/cext.tcl
cext::init
set root $cext::root
set cc $cext::cc
if {[llength $argv]} {
    set argv [lassign $argv lib]
} else {
    set lib $root/zig-out/lib
}
set lib [file normalize $lib]
set tcl [exec $root/zig-out/bin/ztcl --allow file,channels,exec --tclsh $root/tools/fetch/fetch-tcl.tcl core-8-6-16 2>@stderr]
set out [cext::tmpdir]
set app $tcl/unix/tclAppInit.c
cext::must {*}$cc -O1 {*}$cext::include $app -o $out/tclsh-tcl {*}$cext::libspec
cext::must {*}$cc -O1 {*}$cext::include $app -o $out/tclsh-ztcl -L$lib -ltcl8.6 -Wl,-rpath,$lib
if {![llength $argv]} {
    set argv [lsort [glob $root/tests/libztcl/tclsh-*.tcl]]
}
set fail 0
foreach s $argv {
    set name [file rootname [file tail $s]]
    foreach v {tcl ztcl} {
        cext::runIn $out ./tclsh-$v /dev/null $out/$v.out $s
    }
    set lines [regexp -all {\n} [run::read $out/tcl.out]]
    if {[cext::diffFiles $name $out/tcl.out $out/ztcl.out $out " ($lines lines)" 1 40]} {set fail 1}
}
# The commands of the standard input.
cext::write $out/in "set a 6\nputs \[expr {\$a * 7}\]\nputs \$tcl_interactive\nexit 4\n"
foreach v {tcl ztcl} {
    cext::runIn $out ./tclsh-$v $out/in $out/$v.out
}
if {[cext::diffFiles stdin $out/tcl.out $out/ztcl.out $out "" 0 0]} {set fail 1}
file delete -force $out
exit $fail
