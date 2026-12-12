# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Builds each test package of tests/cext and runs each test script on
# tclsh and on ztcl. The two outputs of a script must be equal.
#
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/cext/check.tcl [ZTCL] [NAME...]
#
# ZTCL is a `ztcl` program built with -Dcext=true (default zig-out/bin/ztcl).
# The headers and the stub library come from the tclConfig.sh of the
# tclsh of the host. TCLSH names that tclsh (default tclsh).

set here [file dirname [file normalize [info script]]]
source $here/../lib/run.tcl
source $here/../lib/cext.tcl
cext::init
set root $cext::root
if {[llength $argv]} {
    set argv [lassign $argv ztcl]
    set ztcl [file normalize $ztcl]
} else {
    set ztcl $root/zig-out/bin/ztcl
}
set out [cext::tmpdir]
# The folder goes also when a step fails with an error (#2377).
try {
    set fail 0
    foreach n [cext::names $argv] {
        cext::native $n $out -Wall
        cext::script $n $out
        cext::runTo $out/$n.want $cext::tclsh $out/$n.tcl
        # The tclsh of the comparison is Tcl 8.6, and the `ztcl` program follows 9.1
        # by default.
        cext::runTo $out/$n.got $ztcl --tcl 8.6 --allow cext,package,channels,interp,event $out/$n.tcl
        if {[cext::compare $n $out 0]} {set fail 1}
    }
} finally {
    file delete -force $out
}
exit $fail
