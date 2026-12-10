# The command `tensor` of the package: an ensemble on the module
# ztcl::tensor, with two more words.
#
# Each subcommand of ztcl::tensor is a word of `tensor`, so
# `tensor matmul A B` is `ztcl::tensor matmul A B`. The two more words:
#
# - `tensor text T` gives {tensor-text DTYPE SHAPE {v v ...}}: only
#   printable text, with the shortest decimal text of each number that
#   reads back to the same bits.
# - `tensor parse TEXT` reads that form back.
#
# The prototype of this package also had a WebAssembly backend for a ztcl
# with no ztcl::tensor. This copy has only the native module.
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

package require ztcl::tensor

namespace eval ::tensor::common {}

proc ::tensor::common::text {t} {
    tensor check $t
    list tensor-text [tensor dtype $t] [tensor shape $t] [tensor flat $t]
}

proc ::tensor::common::parse {text} {
    if {[llength $text] != 4 || [lindex $text 0] ne "tensor-text"} {error "tensor parse: not a tensor text"}
    lassign $text _ dt shape values
    tensor of $values -dtype $dt -shape $shape
}

namespace eval ::tensor {
    set map {}
    foreach cmd [info commands ::ztcl::tensor::*] {
        dict set map [namespace tail $cmd] $cmd
    }
    foreach p [info procs ::tensor::common::*] {
        dict set map [namespace tail $p] $p
    }
    namespace ensemble create -map $map
    unset map cmd p
}
