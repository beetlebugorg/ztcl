# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Builds each test package of tests/cext for wasm32-wasi with the stub
# library of the WebAssembly path, and runs each test script on tclsh
# and on ztcl-host.wasm in Node.js. The two outputs of a script must be
# equal. Build the libraries first:
#
#   zig build cext-stubs wasm-host -Dcext-wasm=true
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/cext/wasm-check.tcl [NAME...]
#
# The Tcl headers come from the tclConfig.sh of the tclsh of the host.
# TCLSH names that tclsh (default tclsh), and ZIG names zig.

set here [file dirname [file normalize [info script]]]
source $here/../lib/run.tcl
source $here/../lib/cext.tcl
cext::init
set root $cext::root
set out [cext::tmpdir]
# The folder goes also when a step fails with an error (#2377).
try {
    # cxfile uses the channel commands, which the WebAssembly library does
    # not have, and cxbytes and cxchild use the command interp, which it does not
    # have. cxpanic and cxscript stop the process or run threads. cxthr
    # uses the thread and command info slots of the native path.
    set skip {cxbytes cxchild cxfile cxpanic cxpass cxscript cxthr}
    set exports [cext::wasmSetup $out]
    set fail 0
    foreach n [cext::names $argv] {
        if {$n in $skip && [llength $argv] == 0} continue
        cext::wasm $n $out $exports
        # tclsh loads the native package of the same name.
        cext::native $n $out {}
        cext::script $n $out
        cext::runTo $out/$n.want $cext::tclsh $out/$n.tcl
        cext::darwinFix $out/$n.want
        cext::runTo $out/$n.got node $root/tests/web/cext/wasm-check.mjs $root/zig-out/lib/ztcl-host.wasm $out/$n.tcl
        if {[cext::compare $n $out 0]} {set fail 1}
    }
} finally {
    file delete -force $out
}
exit $fail
