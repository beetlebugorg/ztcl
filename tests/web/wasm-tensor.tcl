# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The script of tests/web/wasm-tensor.mjs: it runs in each WebAssembly
# build and in the native `ztcl` program, and each run must print the
# same lines. Each line has the string form of a result, so two runs with
# the same lines have the same bits. The inputs come from the generator
# of `randn` with a seed, so the script needs no capability.

package require ztcl::tensor
set T ::ztcl::tensor
proc out {name v} { puts "$name $v" }
# The bytes of a tensor as int8, each value clamped to -128..127.
proc clamp8 {t} {
    set T ::ztcl::tensor
    binary format c* [$T flat [$T maximum [$T minimum [$T cast $t i32] 127] -128]]
}

set a [$T randn {5 7} -seed 1]
set b [$T randn {5 7} -seed 2]
set p [$T rand {5 7} -seed 3 -lo 0.1 -hi 2]
foreach op {add sub mul div pow maximum minimum gt lt ge le eq} {
    out $op [$T $op $a [expr {$op eq "pow" ? $p : $b}]]
}
out bcast [$T add $a [$T randn {1 7} -seed 4]]
foreach op {neg abs exp sqrt tanh sigmoid relu step square sign sin cos recip} {
    out $op [$T $op [expr {$op eq "sqrt" ? $p : $a}]]
}
out log [$T log $p]
foreach op {sum mean max min argmax prod} {
    out $op [$T $op $a -axis 1]
}
out sumall [$T sum $a]
out sumfast [$T sum [$T randn 1000 -seed 5] -fast]
out softmax [$T softmax $a]
out logsoftmax [$T logsoftmax $a]
out map [$T map {x y} {$x * $y + sin($x)} $a $b]
set ai [$T cast [$T mul $a 100] i32]
foreach op {add mul div sum argsort} {
    switch $op {
        sum { out i32$op [$T sum $ai -axis 0] }
        argsort { out i32$op [$T argsort [$T reshape $ai 35]] }
        default { out i32$op [$T $op $ai [$T cast [$T mul $b 10] i32]] }
    }
}
out f64 [$T matmul [$T randn {3 9} -seed 6 -dtype f64] [$T randn {9 4} -seed 7 -dtype f64]]

# A model of the search: an int8 table of 512 tokens by 64, two layers
# of 64 by 64, a query of 16 tokens, and 1,024 documents.
set bytes [clamp8 [$T mul [$T randn {512 64} -seed 8] 40]]
set emb [$T dequant $bytes {512 64} [$T rand 512 -seed 9 -lo 0.001 -hi 0.02]]
out dequant [$T rows $emb 0 2]
set w1 [$T randn {64 64} -seed 10 -std 0.125]
set w2 [$T randn {64 64} -seed 11 -std 0.125]
set ln_w [$T rand 64 -seed 12 -lo 0.5 -hi 1.5]
set ln_b [$T randn 64 -seed 13 -std 0.1]
set ids [$T perm 512 14]
set ids [$T slice $ids {0 15}]
set x [$T gather $emb $ids]
set x [$T relu [$T matmul $x $w1]]
out matmul $x
set x [$T linear $x $w2]
out linear $x
set x [$T layernorm $x $ln_w $ln_b 1e-5]
out layernorm $x
out rmsnorm [$T rmsnorm $x $ln_w 1e-5]
set v [$T l2norm [$T mean $x -axis 0 -keepdims]]
out query $v
set docs [$T l2norm [$T randn {1024 64} -seed 15]]
set scores [$T reshape [$T linear $v $docs] 1024]
out scores [$T slice $scores {0 19}]
set top [$T topk $scores 10]
out topk $top
out topk-small [$T topk $scores 10 -smallest]
out topk-argsort [$T equal $top [$T slice [$T argsort $scores -decreasing] {0 9}]]
out topk-nan [$T topk [$T of {1 NaN 3 3 -1}] 5]

# The query of the search on 4,096 documents: tests/web/wasm-tensor.mjs
# measures `query`. The embedding table is int8 with one scale for each
# row.
set emb [$T dequant [clamp8 [$T mul [$T randn {4096 64} -seed 21] 40]] {4096 64} [$T rand 4096 -seed 22 -lo 0.001 -hi 0.02]]
set docs [$T l2norm [$T randn {4096 64} -seed 23]]
set ids [$T slice [$T perm 4096 24] {0 15}]
proc query {ids} {
    global T emb w1 w2 docs
    set x [$T gather $emb $ids]
    set x [$T relu [$T linear $x $w1]]
    set x [$T linear $x $w2]
    set v [$T l2norm [$T mean $x -axis 0 -keepdims]]
    $T topk [$T reshape [$T linear $v $docs] 4096] 10
}
out query-top [query $ids]

# Training: the gradients of a tape, the kernels of the gradients, and
# the optimizers. Each line has the bits of the native build.
out tmatmul [$T tmatmul [$T randn {37 19} -seed 31] [$T randn {37 21} -seed 32]]
out ungather [$T ungather [$T randn {6 5} -seed 33] {3 0 3 1 3 0} 4]
out scatter [$T scatter [$T zeros {4 5}] {2 0 2} [$T randn {3 5} -seed 34]]
out window [$T window [$T randn {9 4} -seed 38] 3]
out unwindow [$T unwindow [$T randn {7 12} -seed 39] 3]
set t [$T tape]
set p [$t params [dict create e [$T randn {12 8} -seed 35] w [$T init he {8 6} -seed 36] b [$T zeros 6] g [$T ones 6] q [$T randn {4 6} -seed 37]]]
set x [$t gather [dict get $p e] {1 5 5 11 0 7 3 3}]
set h [$t gelu [$t add [$t matmul $x [dict get $p w]] [dict get $p b]]]
set h [$t layernorm $h [dict get $p g] [dict get $p b] 1e-5]
set h [$t tanh [$t sigmoid $h]]
set l1 [$t xent $h {0 5 2 2 1 4 3 0} -weights {1 1 0 1 1 1 1 0.5}]
set l2 [$t infonce [$t l2norm [$t rows $h 0 3]] [$t l2norm [dict get $p q]] -tau 0.1]
set l3 [$t mean [$t cosine [$t rows $h 4 7] [dict get $p q]]]
set loss [$t add [$t add $l1 $l2] [$t mul $l3 [$t const 0.5]]]
$t backward $loss
out tape-loss [$t value $loss]
foreach k {e w b g q} { out tape-grad-$k [$t grad [dict get $p $k]] }
set opt [$T optimizer adamw -lr 0.01 -clip 0.5]
set vals [dict map {k n} $p { $t value $n }]
lassign [$T update $opt $vals [$t grads $p]] opt vals
lassign [$T update $opt $vals [$t grads $p]] opt vals
foreach k {e w} { out adamw-$k [dict get $vals $k] }
set opt [$T optimizer sgd -lr 0.1 -momentum 0.9 -nesterov 1 -decay 0.01]
lassign [$T update $opt $vals [$t grads $p]] opt vals
lassign [$T update $opt $vals [$t grads $p]] opt vals
out sgd-w [dict get $vals w]
$t destroy
