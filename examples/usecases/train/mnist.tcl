# Trains an MLP on MNIST and prints the test accuracy and the wall time.
# Run: ztcl --allow file,channels,clock --tclsh mnist.tcl ?hidden? ?epochs?
# Get the data first: ztcl --allow file,channels,exec --tclsh get-mnist.tcl
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
source [file join [file dirname [file normalize [info script]]] lib ai.tcl]

set dir [file join $::ai::home data mnist]
set hidden 128
set epochs 3
if {[info exists ::argv]} {
    if {[llength $::argv] > 0} {set hidden [lindex $::argv 0]}
    if {[llength $::argv] > 1} {set epochs [lindex $::argv 1]}
}

set t0 [clock milliseconds]
set train [dataset \
    x [tensor reshape [idx read $dir/train-images-idx3-ubyte -scale [expr {1 / 255.0}]] {-1 784}] \
    y [idx read $dir/train-labels-idx1-ubyte -dtype i32]]
set test [dataset \
    x [tensor reshape [idx read $dir/t10k-images-idx3-ubyte -scale [expr {1 / 255.0}]] {-1 784}] \
    y [idx read $dir/t10k-labels-idx1-ubyte -dtype i32]]
puts "loaded [rows $train] train rows and [rows $test] test rows in [expr {[clock milliseconds] - $t0}] ms"

set mlp [net mlp -seed 1 "input 784; linear $hidden; relu; linear 10; softmax"]
puts "[dict get $mlp name]: [nparams $mlp] parameters"

set t0 [clock milliseconds]
set mlp [train $mlp -data $train -epochs $epochs -batch 64 -optimizer {sgd -lr 0.1 -momentum 0.9} -seed 1 {
    on step  { if {$step % 100 == 0} { puts [format "step %5d  loss %.4f  %6.1f s" $step $loss [expr {([clock milliseconds] - $t0) / 1000.0}]] } }
    on epoch { puts [format "epoch %d  mean loss %.4f  test accuracy %.4f  %6.1f s" $epoch $loss [accuracy $net $test] [expr {([clock milliseconds] - $t0) / 1000.0}]] }
}]
puts [format "final test accuracy %.4f, train time with the accuracy checks %.1f s" [accuracy $mlp $test] [expr {([clock milliseconds] - $t0) / 1000.0}]]
