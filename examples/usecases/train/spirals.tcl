# A training run with no capability: no files, no clock, no threads. The
# data comes from the seeded generator, so the output depends only on this
# script.
# Run: ztcl --compute 200000000 --mem 268435456 --report \
#     lib/tensor.tcl lib/graph.tcl lib/train.tcl spirals.tcl
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

# Two interleaved spirals: a task that a linear model cannot solve.
proc spirals {n seed} {
    set t [tensor mul [tensor sqrt [tensor rand $n -seed $seed]] 6.5]
    set y [tensor rand $n -seed [expr {$seed + 1}] -dtype i32 -lo 0 -hi 2]
    set sign [tensor sub [tensor mul [tensor cast $y f32] 2.0] 1.0]
    set r [tensor mul $t 0.15]
    set px [tensor mul [tensor mul $r [tensor cos $t]] $sign]
    set py [tensor mul [tensor mul $r [tensor sin $t]] $sign]
    set x [tensor transpose [tensor reshape [tensor concat $px $py] [list 2 $n]]]
    dataset x [tensor add $x [tensor randn [list $n 2] -seed [expr {$seed + 2}] -std 0.02]] y $y
}

set net [net spiral -seed 7 { input 2; linear 32; tanh; linear 32; tanh; linear 2; softmax }]
set net [train $net -data [spirals 512 1] -epochs 150 -batch 64 -optimizer {adam -lr 0.02} -seed 3 {
    on epoch { if {$epoch % 30 == 0} { puts [format "epoch %3d  loss %.17g" $epoch $loss] } }
}]
puts [format "accuracy on new points: %.4f" [accuracy $net [spirals 1000 100]]]
puts "open a file: [catch {open /etc/hostname} msg] ($msg)"
puts "the clock: [catch {clock seconds} msg] ($msg)"
