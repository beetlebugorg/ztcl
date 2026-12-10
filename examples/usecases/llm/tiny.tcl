# Writes a small random checkpoint in the format of llama2.c, for tests.
#
#   ztcl --allow file,channels --tclsh tiny.tcl OUT ?SEED? ?SHARED? ?KVHEADS?
#
# The model: dim 16, hidden_dim 40, 2 layers, 4 heads, vocab 64, seq_len
# 32. SHARED 0 writes a separate output matrix. KVHEADS below 4 gives
# grouped heads.
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
package require ztcl::tensor
lassign $argv out seed shared kvh
if {$seed eq ""} {set seed 7}
if {$shared eq ""} {set shared 1}
if {$kvh eq ""} {set kvh 4}
set dim 16; set hid 40; set L 2; set H 4; set V 64; set S 32
set hs [expr {$dim / $H}]
set kv [expr {$hs * $kvh}]
set f [open $out wb]
puts -nonewline $f [binary format i7 [list $dim $hid $L $H $kvh [expr {$shared ? $V : -$V}] $S]]
set k 0
proc w {n {std 0.3} {mean 0.0}} {
    global f seed k
    incr k
    puts -nonewline $f [ztcl::tensor bytes [ztcl::tensor randn $n -seed [expr {$seed * 100 + $k}] -std $std -mean $mean]]
}
w [expr {$V * $dim}] 1.0
w [expr {$L * $dim}] 0.1 1.0
w [expr {$L * $dim * $dim}]
w [expr {$L * $kv * $dim}]
w [expr {$L * $kv * $dim}]
w [expr {$L * $dim * $dim}]
w [expr {$L * $dim}] 0.1 1.0
w [expr {$L * $hid * $dim}]
w [expr {$L * $dim * $hid}]
w [expr {$L * $hid * $dim}]
w $dim 0.1 1.0
w [expr {$S * $hs / 2}]
w [expr {$S * $hs / 2}]
if {!$shared} {w [expr {$V * $dim}]}
close $f
