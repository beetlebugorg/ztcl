# The vocabulary in one page: a tensor, a net, a new op, grad, and train.
# Run: ztcl --allow file,channels xor.tcl
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
source [file join [file dirname [file normalize [info script]]] lib ai.tcl]

# A tensor is a value.
set a [tensor of {{1 2 3} {4 5 6}}]
puts "a * 2 + 1 = [tensor tolist [tensor add [tensor mul $a 2] 1]]"
puts "a . aT    = [tensor tolist [tensor matmul $a [tensor transpose $a]]]"
puts "text form = [tensor text [tensor sum $a -axis 0]]"

# A new op: the forward script and the gradient rule.
op softplus {x} {
    forward { tensor log [tensor add [tensor exp $x] 1] }
    grad x  { mul $g [sigmoid $x] }
}

# A model is data.
set model [net xor -seed 3 { input 2; linear 8; softplus; linear 2; softmax }]
puts "\nthe net as a graph:\n[graph print $model]"

# grad is a transform from a graph to a graph.
set g [grad [objective $model xent]]
puts "\nthe gradient graph has [llength [dict get $g nodes]] nodes, and its results are: [dict get $g names]"
puts "the first lines of its Tcl code:\n[join [lrange [split [graph script $g] \n] 0 3] \n]"

# train is a command with a block.
set data [dataset x [tensor of {{0 0} {0 1} {1 0} {1 1}}] y [tensor of {0 1 1 0} -dtype i32]]
set model [train $model -data $data -epochs 300 -batch 4 -optimizer {adam -lr 0.05} -seed 1 {
    on epoch { if {$epoch % 100 == 0} { puts [format "epoch %3d  loss %.6f" $epoch $loss] } }
}]
puts "xor of (0 0) (0 1) (1 0) (1 1): [tensor flat [tensor argmax [forward $model [dict get $data x]] -axis 1]]"
