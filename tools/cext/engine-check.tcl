# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Builds each test package of tests/cext for wasm32-wasi with the stub
# library of the WebAssembly path, and runs each test script on tclsh
# and on the native ztcl, where `load DIR/NAME.so` loads DIR/NAME.wasm
# with `ztcl::wasm package` (docs/dev/cext-tasks/04e-wasm-engine.md).
# The two outputs of a script must be equal. Build first:
#
#   zig build install cext-stubs
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/cext/engine-check.tcl [NAME...]
#
# TCLSH names that tclsh (default tclsh), ZIG names zig, and ZTCL the
# runner (default zig-out/bin/ztcl).

set here [file dirname [file normalize [info script]]]
source $here/../lib/run.tcl
source $here/../lib/cext.tcl
cext::init
set root $cext::root
set ztcl [cext::env ZTCL $root/zig-out/bin/ztcl]
set out [cext::tmpdir]
# The folder goes also when a step fails with an error (#2377).
try {
    # The same skips as wasm-check.tcl: cxbytes and cxchild need the command interp,
    # cxfile the channels of a package, and cxpanic and cxscript stop the
    # process or run threads. cxthr uses the thread and command info slots
    # of the native path.
    set skip {cxbytes cxchild cxfile cxpanic cxpass cxscript cxthr}
    set exports [cext::wasmSetup $out]
    # The rules of `load` in Tcl: a file loads once, and a missing file
    # gives the text of dlopen.
    set loadProc {proc load {file args} {
        set p [lindex $args 0]
        if {[info exists ::loaded($file)]} {
            if {$p eq "" || [string tolower $p] eq [string tolower $::loaded($file)]} return
            error "file \"$file\" is already loaded for package \"$::loaded($file)\""
        }
        set w [string map {.so .wasm} $file]
        if {![file exists $w]} {
            error "couldn't load file \"$file\": $file: cannot open shared object file: No such file or directory"
        }
        set r [uplevel 1 [list ztcl::wasm package $w {*}$args]]
        if {$p eq ""} { set p [file rootname [file tail $file]] }
        set ::loaded($file) [string totitle $p]
        return $r
    }}
    set fail 0
    foreach n [cext::names $argv] {
        if {$n in $skip && [llength $argv] == 0} continue
        cext::wasm $n $out $exports
        cext::native $n $out {}
        cext::script $n $out
        cext::runTo $out/$n.want $cext::tclsh $out/$n.tcl
        cext::darwinFix $out/$n.want
        cext::write $out/$n.ztcl "package require ztcl::wasm\n$loadProc\n[run::read $out/$n.tcl]"
        # The tclsh of the comparison is Tcl 8.6, and the `ztcl` program follows 9.1
        # by default.
        cext::runTo $out/$n.got $ztcl --tcl 8.6 --allow file,channels,event $out/$n.ztcl
        if {[cext::compare $n $out 40]} {set fail 1}
    }
} finally {
    file delete -force $out
}
exit $fail
