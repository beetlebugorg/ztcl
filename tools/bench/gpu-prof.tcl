# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# gpu-prof.tcl ?PRECISION|-? ?quick?: the speed of ztcl::tensor on the GPU.
# Times the ops of a small transformer one by one (matmul in TFLOPS, the
# elementwise ops, layernorm, softmax, tape causal), the cost of a tape
# node and of a launch, then one training sample of a 6.6M model (dim 256,
# 6 layers, 2 heads, 192 + 1800 positions) in sections: forward,
# backward, the sum of the gradients, and Adam. Random weights and
# tokens: no data. PRECISION is a -matmul of `ztcl::tensor gpu configure`
# (fp32, fma, bf16, fp16); quick uses small sizes, for a check of the
# script. Each time ends with `ztcl::tensor gpu sync`.
#
# The training sample needs about 8 GB of GPU memory, above the default
# limit of 2 GB: give it with --gpu-memory.
#
#   ztcl --allow gpu,clock,package --gpu-memory 8000000000 --tclsh tools/bench/gpu-prof.tcl bf16
package require ztcl::train
namespace path ::ztcl::train
lassign $argv prec quick
if {$prec eq "-"} { set prec "" }
if {$prec ne ""} { ztcl::tensor gpu configure -matmul $prec }
# The tape of one sample holds the n by n tables of each head: about
# 8 GB. Only the embedder sets the GPU memory limit (--gpu-memory).
set limit [dict get [ztcl::tensor gpu configure] -memory]
if {$quick eq "" && $limit < 8000000000} {
    puts "note: the GPU memory limit is $limit bytes; the training sample needs about 8 GB: run with --gpu-memory 8000000000"
}
proc ms {script {n 10}} {
    uplevel 1 $script; ztcl::tensor gpu sync
    set t [clock microseconds]
    for {set i 0} {$i < $n} {incr i} { uplevel 1 $script }
    ztcl::tensor gpu sync
    format %.3f [expr {([clock microseconds] - $t) / 1000.0 / $n}]
}
proc g {shape seed} { ztcl::tensor to gpu [ztcl::tensor randn $shape -seed $seed -std 0.1] }
puts "precision [dict get [ztcl::tensor gpu info] matmul]"
set n 2048
if {$quick ne ""} { set sizes {64 32 32} } else { set sizes {2048 256 256 2048 256 1024 2048 1024 256 2048 256 128 2048 3072 256 16384 256 768 16384 768 768 4096 4096 4096} }
foreach {m k nn} $sizes {
    set a [g [list $m $k] 1]; set b [g [list $k $nn] 2]
    set t [ms {ztcl::tensor matmul $a $b}]
    puts [format "matmul %dx%dx%d: %s ms, %.2f TFLOPS" $m $k $nn $t [expr {2.0*$m*$k*$nn/($t/1000.0)/1e12}]]
}
set x [g {2048 256} 3]; set gg [g 256 4]; set bb [g 256 5]
puts "add 2048x256: [ms {ztcl::tensor add $x $x}] ms"
puts "add 2048x256 + row: [ms {ztcl::tensor add $x $bb}] ms"
puts "gelu 2048x1024: [ms {ztcl::tensor gelu [g {2048 1024} 6]}] ms (with randn upload)"
set y [g {2048 1024} 6]
puts "gelu 2048x1024: [ms {ztcl::tensor gelu $y}] ms"
puts "layernorm 2048x256: [ms {ztcl::tensor layernorm $x $gg $bb 1e-5}] ms"
set s [g {2048 2048} 7]
puts "softmax 2048x2048: [ms {ztcl::tensor softmax $s}] ms"
set q [g {2048 128} 8]
puts "tape causal fwd n2048 d128: [ms {set T [ztcl::tensor tape]; $T causal [$T const $q] [$T const $q] [$T const $q]; $T destroy}] ms"
puts "tape causal fwd+bwd n2048 d128: [ms {set T [ztcl::tensor tape]; set p [$T param $q]; $T backward [$T mean [$T causal $p $p $p]]; $T destroy} 5] ms"
puts "empty tape op x100 (host): [ms {set T [ztcl::tensor tape]; set p [$T param $gg]; for {set i 0} {$i < 100} {incr i} { set p [$T add $p $p] }; $T destroy}] ms"
puts "launch: [ms {ztcl::tensor add $gg $gg} 1000] ms"
# One step of the run1 model (6.6M params, dim 256, 6 layers, 2 heads,
# 192 patches + 1800 tokens), in sections, with random weights and tokens.
set NP 192; set PD 3072
# UiLogits T P CFG PATCHES IDS: the node of the logits of the next token
# after the patches and after each token of IDS but the last: one row
# for each token of IDS (n by vocab). PATCHES is a GPU tensor.
proc UiLogits {T P cfg pt ids} {
    global NP
    set n [llength $ids]
    set x [$T add [$T matmul [$T const $pt] [dict get $P img.w]] [dict get $P img.b]]
    if {$n > 1} {
        set e [$T gather [dict get $P emb] [ztcl::tensor of [lrange $ids 0 end-1] -dtype i32]]
        set x [$T concat $x $e]
    }
    set L [expr {$NP + $n - 1}]
    set h [$T add $x [$T rows [dict get $P pos] 0 [expr {$L - 1}]]]
    set H [dict get $cfg heads]
    for {set l 0} {$l < [dict get $cfg layers]} {incr l} {
        set a [$T layernorm $h [dict get $P l$l.g1] [dict get $P l$l.b1] 1e-5]
        for {set j 0} {$j < $H} {incr j} {
            set att [$T causal [$T matmul $a [dict get $P l$l.q$j]] [$T matmul $a [dict get $P l$l.k$j]] [$T matmul $a [dict get $P l$l.v$j]]]
            set h [$T add $h [$T matmul $att [dict get $P l$l.o$j]]]
        }
        set h [$T add $h [dict get $P l$l.bo]]
        set a [$T layernorm $h [dict get $P l$l.g2] [dict get $P l$l.b2] 1e-5]
        set f [$T gelu [$T add [$T matmul $a [dict get $P l$l.w1]] [dict get $P l$l.c1]]]
        set h [$T add $h [$T add [$T matmul $f [dict get $P l$l.w2]] [dict get $P l$l.c2]]]
    }
    set h [$T layernorm $h [dict get $P gf] [dict get $P bf] 1e-5]
    $T linear [$T rows $h [expr {$NP - 1}] [expr {$L - 1}]] [dict get $P emb]
}

set m [model create -vocab 8000 -ctx 2048 -dim 256 -heads 2 -layers 6 -seed 1 -device gpu]
dict set m params img.w [g [list $PD 256] 7]
dict set m params img.b [ztcl::tensor to gpu [ztcl::tensor zeros {256}]]
set cfg [dict get $m config]; set params [dict get $m params]
set ntok [expr {$quick eq "" ? 1800 : 50}]
set ids {}; for {set i 0} {$i < $ntok} {incr i} { lappend ids [expr {($i * 7919) % 8000}] }
set pt [g [list $NP $PD] 9]
for {set r 0} {$r < 3} {incr r} {
    ztcl::tensor gpu sync; set t0 [clock microseconds]
    set T [ztcl::tensor tape]; set P [$T params $params]
    set loss [$T xent [UiLogits $T $P $cfg $pt $ids] $ids]; ztcl::tensor gpu sync; set t1 [clock microseconds]
    $T backward $loss; ztcl::tensor gpu sync; set t2 [clock microseconds]
    set gr [$T grads $P]; $T destroy
    set gr [dict map {k v} $gr { ztcl::tensor add $v $v }]; ztcl::tensor gpu sync; set t3 [clock microseconds]
    dict for {k p} $params { ztcl::tensor adam $p [dict get $gr $k] $p $p 1 -lr 1e-4 }; ztcl::tensor gpu sync; set t4 [clock microseconds]
    puts [format "one sample: fwd %.1f bwd %.1f gradadd %.1f adam %.1f ms (%d params)" [expr {($t1-$t0)/1e3}] [expr {($t2-$t1)/1e3}] [expr {($t3-$t2)/1e3}] [expr {($t4-$t3)/1e3}] [dict size $params]]
}

# A batch of 4 examples of 900 tokens: 4 tapes, then one tape with the
# rows of the 4 stacked (UiBatchLoss), forward and backward.
proc patches {name} { global NP PD; g [list $NP $PD] [string length $name] }
# UiBatchLoss T P CFG BATCH: the loss of a batch of examples {NAME IDS}
# in one tape: the rows of all examples are stacked (each example its
# patches, then its tokens but the last), so each matmul, layernorm, and
# gelu runs once over the batch. Only the attention is split by example.
# The loss is the mean cross-entropy of all the tokens of the batch.
proc UiBatchLoss {T P cfg batch} {
    global NP
    set max [expr {[dict get $cfg ctx] - $NP + 1}]
    set pts {}; set ins {}; set labels {}; set lens {}
    foreach ex $batch {
        lassign $ex name ids
        if {[llength $ids] > $max} { set ids [lrange $ids 0 [expr {$max - 1}]] }
        lappend pts [patches $name]
        lappend ins {*}[lrange $ids 0 end-1]
        lappend labels {*}$ids
        lappend lens [llength $ids]
    }
    # The patches of all examples in one matmul, the tokens in one gather.
    set img [$T add [$T matmul [$T const [ztcl::tensor concat {*}$pts]] [dict get $P img.w]] [dict get $P img.b]]
    set emb [$T gather [dict get $P emb] [ztcl::tensor of $ins -dtype i32]]
    set parts {}; set spans {}; set r 0; set e 0; set at 0
    foreach n $lens {
        set L [expr {$NP + $n - 1}]
        set x [$T rows $img $r [expr {$r + $NP - 1}]]
        if {$n > 1} { set x [$T concat $x [$T rows $emb $e [expr {$e + $n - 2}]]] }
        lappend parts [$T add $x [$T rows [dict get $P pos] 0 [expr {$L - 1}]]]
        lappend spans [list $at [expr {$at + $L - 1}] $n]
        incr r $NP; incr e [expr {$n - 1}]; incr at $L
    }
    set h [$T concat {*}$parts]
    set H [dict get $cfg heads]
    for {set l 0} {$l < [dict get $cfg layers]} {incr l} {
        set a [$T layernorm $h [dict get $P l$l.g1] [dict get $P l$l.b1] 1e-5]
        for {set j 0} {$j < $H} {incr j} {
            set q [$T matmul $a [dict get $P l$l.q$j]]
            set k [$T matmul $a [dict get $P l$l.k$j]]
            set v [$T matmul $a [dict get $P l$l.v$j]]
            set outs {}
            foreach sp $spans {
                lassign $sp f t
                lappend outs [$T causal [$T rows $q $f $t] [$T rows $k $f $t] [$T rows $v $f $t]]
            }
            set h [$T add $h [$T matmul [$T concat {*}$outs] [dict get $P l$l.o$j]]]
        }
        set h [$T add $h [dict get $P l$l.bo]]
        set a [$T layernorm $h [dict get $P l$l.g2] [dict get $P l$l.b2] 1e-5]
        set f [$T gelu [$T add [$T matmul $a [dict get $P l$l.w1]] [dict get $P l$l.c1]]]
        set h [$T add $h [$T add [$T matmul $f [dict get $P l$l.w2]] [dict get $P l$l.c2]]]
    }
    set h [$T layernorm $h [dict get $P gf] [dict get $P bf] 1e-5]
    # The rows that predict a token: from the last patch of each example.
    set outs {}
    foreach sp $spans {
        lassign $sp f t
        lappend outs [$T rows $h [expr {$f + $NP - 1}] $t]
    }
    $T xent [$T linear [$T concat {*}$outs] [dict get $P emb]] $labels
}
set nb [expr {$quick eq "" ? 900 : 30}]
set batch {}
foreach b {1 2 3 4} {
    set ids {}; for {set i 0} {$i < $nb} {incr i} { lappend ids [expr {($i * 7919 + $b) % 8000}] }
    lappend batch [list [string repeat x $b] $ids]
}
for {set r 0} {$r < 3} {incr r} {
    ztcl::tensor gpu sync; set t0 [clock microseconds]
    foreach ex $batch {
        set T [ztcl::tensor tape]; set P [$T params $params]
        $T backward [$T xent [UiLogits $T $P $cfg [patches [lindex $ex 0]] [lindex $ex 1]] [lindex $ex 1]]
        $T grads $P; $T destroy
    }
    ztcl::tensor gpu sync; set t1 [clock microseconds]
    set T [ztcl::tensor tape]; set P [$T params $params]
    $T backward [UiBatchLoss $T $P $cfg $batch]
    $T grads $P; $T destroy
    ztcl::tensor gpu sync; set t2 [clock microseconds]
    puts [format "batch 4x%d fwd+bwd: 4 tapes %.1f ms, one tape %.1f ms" $nb [expr {($t1-$t0)/1e3}] [expr {($t2-$t1)/1e3}]]
}
