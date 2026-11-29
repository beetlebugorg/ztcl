# Loads the AI package: the tensor value, the graph DSL, and the training DSL.
# Use: source lib/ai.tcl. The runner needs --allow file,channels to read the
# files. With no capability, give the three files to the runner before
# the script: ztcl lib/tensor.tcl lib/graph.tcl lib/train.tcl SCRIPT.
# SPDX-License-Identifier: BSD-2-Clause

namespace eval ::ai {
    variable home [file dirname [file dirname [file normalize [info script]]]]
}
foreach f {tensor graph train idx} {
    if {[file exists [file join $::ai::home lib $f.tcl]]} {
        source [file join $::ai::home lib $f.tcl]
    }
}
unset f
