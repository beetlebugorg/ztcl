# Tests of the training commands of ztcl::tensor (src/tensor/grad.tcl):
# the tape, the native kernels of the gradients, and the optimizers.
# The format and the options of `test` are at the top of src/testhost.zig.
#
# `gc` is the gradient check: it compares the gradient of the tape with
# the central difference of the loss, in f64, at several elements of
# each input. `ws` makes a scalar of a tensor node: the sum of the node
# times fixed random weights, so each element of the node counts.

set setup {
    package require ztcl::tensor
    namespace path ::ztcl::tensor
    proc ws {t y {seed 99}} {
        set w [randn [shape [$t value $y]] -seed $seed -dtype f64]
        $t sum [$t mul $y [$t const $w]]
    }
    proc loss {inputs body} {
        set t [tape]
        set n [$t params $inputs]
        set y [apply [list {t n} $body] $t $n]
        set r [list $t $n $y]
    }
    proc gc {inputs body {h 1e-6} {tol 1e-6}} {
        lassign [loss $inputs $body] t n y
        $t backward $y
        set grads [$t grads $n]
        $t destroy
        set worst 0.0
        dict for {k x} $inputs {
            set fl [flat $x]
            set gl [flat [dict get $grads $k]]
            set sh [shape $x]
            set cnt [llength $fl]
            for {set i 0} {$i < $cnt} {incr i [expr {max(1, $cnt / 7)}]} {
                foreach s {1 -1} {
                    set a $fl
                    lset a $i [expr {[lindex $fl $i] + $s * $h}]
                    set in2 $inputs
                    dict set in2 $k [of $a -shape $sh -dtype f64]
                    lassign [loss $in2 $body] t2 n2 y2
                    set f($s) [item [$t2 value $y2]]
                    $t2 destroy
                }
                set num [expr {($f(1) - $f(-1)) / (2 * $h)}]
                set an [lindex $gl $i]
                set err [expr {abs($num - $an) / max(1.0, abs($num) + abs($an))}]
                if {$err > $worst} { set worst $err }
            }
        }
        expr {$worst < $tol ? "ok" : "bad $worst"}
    }
    proc r {shape seed} { randn $shape -seed $seed -dtype f64 }
    proc pos {shape seed} { rand $shape -seed $seed -dtype f64 -lo 0.5 -hi 2.0 }
}

test tensor-grad/add {gc [dict create a [r {3 4} 1] b [r {4} 2]] {ws $t [$t add [dict get $n a] [dict get $n b]]}} ok -setup $setup -needs module:ztcl::tensor
test tensor-grad/sub {gc [dict create a [r {3 1} 1] b [r {3 4} 2]] {ws $t [$t sub [dict get $n a] [dict get $n b]]}} ok -setup $setup -needs module:ztcl::tensor
test tensor-grad/mul {gc [dict create a [r {3 4} 1] b [r {1 4} 2]] {ws $t [$t mul [dict get $n a] [dict get $n b]]}} ok -setup $setup -needs module:ztcl::tensor
test tensor-grad/div {gc [dict create a [r {3 4} 1] b [pos {3 4} 2]] {ws $t [$t div [dict get $n a] [dict get $n b]]}} ok -setup $setup -needs module:ztcl::tensor
test tensor-grad/neg {gc [dict create a [r {5} 1]] {ws $t [$t neg [dict get $n a]]}} ok -setup $setup -needs module:ztcl::tensor
test tensor-grad/const {gc [dict create a [r {2 3} 1]] {ws $t [$t mul [$t add [dict get $n a] [$t const 0.5]] [$t const 3.0]]}} ok -setup $setup -needs module:ztcl::tensor
test tensor-grad/matmul {gc [dict create a [r {3 5} 1] b [r {5 4} 2]] {ws $t [$t matmul [dict get $n a] [dict get $n b]]}} ok -setup $setup -needs module:ztcl::tensor
test tensor-grad/linear {gc [dict create x [r {3 5} 1] w [r {4 5} 2]] {ws $t [$t linear [dict get $n x] [dict get $n w]]}} ok -setup $setup -needs module:ztcl::tensor
test tensor-grad/tmatmul {gc [dict create a [r {5 3} 1] b [r {5 4} 2]] {ws $t [$t tmatmul [dict get $n a] [dict get $n b]]}} ok -setup $setup -needs module:ztcl::tensor
test tensor-grad/relu {gc [dict create a [r {4 6} 1]] {ws $t [$t relu [dict get $n a]]}} ok -setup $setup -needs module:ztcl::tensor
test tensor-grad/tanh {gc [dict create a [r {4 6} 1]] {ws $t [$t tanh [dict get $n a]]}} ok -setup $setup -needs module:ztcl::tensor
test tensor-grad/sigmoid {gc [dict create a [r {4 6} 1]] {ws $t [$t sigmoid [dict get $n a]]}} ok -setup $setup -needs module:ztcl::tensor
test tensor-grad/gelu {gc [dict create a [r {4 6} 1]] {ws $t [$t gelu [dict get $n a]]}} ok -setup $setup -needs module:ztcl::tensor
test tensor-grad/exp {gc [dict create a [r {4 6} 1]] {ws $t [$t exp [dict get $n a]]}} ok -setup $setup -needs module:ztcl::tensor
test tensor-grad/log {gc [dict create a [pos {4 6} 1]] {ws $t [$t log [dict get $n a]]}} ok -setup $setup -needs module:ztcl::tensor
test tensor-grad/sqrt {gc [dict create a [pos {4 6} 1]] {ws $t [$t sqrt [dict get $n a]]}} ok -setup $setup -needs module:ztcl::tensor
test tensor-grad/square {gc [dict create a [r {4 6} 1]] {ws $t [$t square [dict get $n a]]}} ok -setup $setup -needs module:ztcl::tensor
test tensor-grad/sum {gc [dict create a [r {3 4 5} 1]] {
    set s1 [ws $t [$t sum [dict get $n a] -axis 1]]
    set s2 [ws $t [$t sum [dict get $n a] -axis -1 -keepdims] 7]
    $t add [$t add $s1 $s2] [$t sum [dict get $n a]]
}} ok -setup $setup -needs module:ztcl::tensor
test tensor-grad/mean {gc [dict create a [r {3 4} 1]] {
    $t add [ws $t [$t mean [dict get $n a] -axis 0]] [$t mean [$t square [dict get $n a]]]
}} ok -setup $setup -needs module:ztcl::tensor
test tensor-grad/reshape {gc [dict create a [r {3 4} 1]] {ws $t [$t transpose [$t reshape [dict get $n a] {2 6}]]}} ok -setup $setup -needs module:ztcl::tensor
test tensor-grad/rows {gc [dict create a [r {6 3} 1]] {
    set x [dict get $n a]
    $t add [ws $t [$t rows $x 1 3]] [ws $t [$t rows $x 0 5] 5]
}} ok -setup $setup -needs module:ztcl::tensor
test tensor-grad/concat {gc [dict create a [r {2 3} 1] b [r {4 3} 2]] {ws $t [$t concat [dict get $n a] [dict get $n b] [dict get $n a]]}} ok -setup $setup -needs module:ztcl::tensor
test tensor-grad/window {gc [dict create x [r {7 3} 1] k [r {9 2} 2]] {ws $t [$t matmul [$t window [dict get $n x] 3] [dict get $n k]]}} ok -setup $setup -needs module:ztcl::tensor
test tensor-grad/gather {gc [dict create e [r {5 3} 1]] {ws $t [$t gather [dict get $n e] {4 1 1 0 4 4}]}} ok -setup $setup -needs module:ztcl::tensor
test tensor-grad/pick {gc [dict create a [r {4 5} 1]] {ws $t [$t pick [dict get $n a] {0 4 2 2}]}} ok -setup $setup -needs module:ztcl::tensor
test tensor-grad/softmax {gc [dict create a [r {3 5} 1]] {ws $t [$t softmax [dict get $n a]]}} ok -setup $setup -needs module:ztcl::tensor
test tensor-grad/logsoftmax {gc [dict create a [r {3 5} 1]] {ws $t [$t logsoftmax [dict get $n a]]}} ok -setup $setup -needs module:ztcl::tensor
test tensor-grad/layernorm {gc [dict create x [r {3 6} 1] w [r {6} 2] b [r {6} 3]] {
    ws $t [$t layernorm [dict get $n x] [dict get $n w] [dict get $n b] 1e-5]
}} ok -setup $setup -needs module:ztcl::tensor
test tensor-grad/l2norm {gc [dict create x [r {4 5} 1]] {ws $t [$t l2norm [dict get $n x]]}} ok -setup $setup -needs module:ztcl::tensor
test tensor-grad/cosine {gc [dict create a [r {4 5} 1] b [r {4 5} 2]] {ws $t [$t cosine [dict get $n a] [dict get $n b]]}} ok -setup $setup -needs module:ztcl::tensor
test tensor-grad/mse {gc [dict create a [r {4 5} 1] b [r {4 5} 2]] {$t mse [dict get $n a] [dict get $n b]}} ok -setup $setup -needs module:ztcl::tensor
test tensor-grad/xent {gc [dict create z [r {4 5} 1]] {$t xent [dict get $n z] {1 0 4 4}}} ok -setup $setup -needs module:ztcl::tensor
test tensor-grad/xent-weights {gc [dict create z [r {4 5} 1]] {$t xent [dict get $n z] {1 0 4 4} -weights {1 0 2 0.5}}} ok -setup $setup -needs module:ztcl::tensor
test tensor-grad/infonce {gc [dict create q [r {4 6} 1] k [r {4 6} 2]] {
    $t infonce [$t l2norm [dict get $n q]] [$t l2norm [dict get $n k]] -tau 0.5
}} ok -setup $setup -needs module:ztcl::tensor
test tensor-grad/reuse {gc [dict create a [r {3 3} 1]] {
    set x [dict get $n a]
    set h [$t tanh [$t matmul $x $x]]
    ws $t [$t add $h [$t mul $h $x]]
}} ok -setup $setup -needs module:ztcl::tensor
test tensor-grad/mlp {gc [dict create w1 [r {6 8} 1] b1 [r {8} 2] w2 [r {8 3} 3] e [r {10 6} 4]] {
    set x [$t gather [dict get $n e] {1 3 3 9 0}]
    set h [$t relu [$t add [$t matmul $x [dict get $n w1]] [dict get $n b1]]]
    $t xent [$t matmul $h [dict get $n w2]] {0 2 1 1 0}
}} ok -setup $setup -needs module:ztcl::tensor

# The tape: its errors, its grad of a node with no path, and the count.
test tensor-grad/tape-1 {set t [tape]; set a [$t param {tensor f32 2 {1 2}}]; set b [$t param {tensor f32 2 {3 4}}]; $t backward [$t sum [$t mul $a $a]]; list [$t grad $a] [$t grad $b] [$t size]} {{tensor f32 2 {2.0 4.0}} {tensor f32 2 {0.0 0.0}} 4} -setup $setup -needs module:ztcl::tensor
test tensor-grad/tape-2 {set t [tape]; $t bogus} -error {tape: unknown method "bogus": must be add, backward, causal, concat, const, cosine, destroy, div, exp, gather, gelu, grad, grads, infonce, l2norm, layernorm, linear, log, logsoftmax, matmul, mean, mse, mul, neg, param, params, pick, relu, reshape, rows, sigmoid, size, softmax, sqrt, square, sub, sum, tanh, tmatmul, transpose, value, window, xent} -setup $setup -needs module:ztcl::tensor
test tensor-grad/tape-3 {set t [tape]; $t relu 7} -error {tape: "7" is not a node of the tape} -setup $setup -needs module:ztcl::tensor
test tensor-grad/tape-4 {set t [tape]; $t backward [$t param {tensor f32 2 {1 2}}]} -error {tape backward: the node has 2 elements: give the seed of its gradient} -setup $setup -needs module:ztcl::tensor
test tensor-grad/tape-5 {set t [tape]; $t destroy; $t size} -error {tape: the tape ::ztcl::tensor::tape::t1 was destroyed} -setup $setup -needs module:ztcl::tensor
test tensor-grad/tape-6 {set t [tape]; $t const 1; $t destroy; set u [tape]; list [expr {$u eq $t}] [$u size]} {1 0} -setup $setup -needs module:ztcl::tensor

# The kernels of the gradients.
test tensor-grad/tmatmul-1 {tmatmul [of {{1 2} {3 4} {5 6}}] [of {{1 0 1} {0 1 1} {1 1 0}}]} {tensor f32 {2 3} {6.0 8.0 4.0 8.0 10.0 6.0}} -setup $setup -needs module:ztcl::tensor
test tensor-grad/tmatmul-2 {set a [randn {37 19} -seed 1]; set b [randn {37 45} -seed 2]; equal [tmatmul $a $b] [matmul [transpose $a] $b]} 1 -setup $setup -needs module:ztcl::tensor
test tensor-grad/tmatmul-3 {tmatmul [zeros {2 3}] [zeros {3 3}]} -error {tensor tmatmul: the shapes {2 3} and {3 3} do not match} -setup $setup -needs module:ztcl::tensor
test tensor-grad/ungather-1 {ungather [of {{1 2} {3 4} {5 6}}] {2 0 2} 4} {tensor f32 {4 2} {3.0 4.0 0.0 0.0 6.0 8.0 0.0 0.0}} -setup $setup -needs module:ztcl::tensor
test tensor-grad/ungather-2 {ungather [of {{1 2}}] {4} 4} -error {tensor ungather: row 4 is outside 0..3} -setup $setup -needs module:ztcl::tensor
test tensor-grad/ungather-3 {ungather [of {{1 2}}] {0 1} 4} -error {tensor ungather: the index has 2 rows, and the tensor 1} -setup $setup -needs module:ztcl::tensor
test tensor-grad/window-1 {window [of {{1 2} {3 4} {5 6}}] 2} {tensor f32 {2 4} {1.0 2.0 3.0 4.0 3.0 4.0 5.0 6.0}} -setup $setup -needs module:ztcl::tensor
test tensor-grad/window-2 {unwindow [of {{1 2 3 4} {5 6 7 8}}] 2} {tensor f32 {3 2} {1.0 2.0 8.0 10.0 7.0 8.0}} -setup $setup -needs module:ztcl::tensor
test tensor-grad/window-3 {window [zeros {2 2}] 3} -error {tensor window: the width 3 is outside 1..2} -setup $setup -needs module:ztcl::tensor
test tensor-grad/window-4 {unwindow [zeros {2 5}] 2} -error {tensor unwindow: the width 2 does not divide the 5 columns} -setup $setup -needs module:ztcl::tensor
test tensor-grad/scatter-1 {scatter [zeros {3 2}] {2 0 2} [of {{1 2} {3 4} {5 6}}]} {tensor f32 {3 2} {3.0 4.0 0.0 0.0 5.0 6.0}} -setup $setup -needs module:ztcl::tensor
test tensor-grad/scatter-2 {scatter [zeros {3 2}] {3} [of {{1 2}}]} -error {tensor scatter: row 3 is outside 0..2} -setup $setup -needs module:ztcl::tensor

# The optimizers: one step of each kernel against its formula in expr.
test tensor-grad/adam-1 {
    lassign [adam [of {1.0 -2.0} -dtype f64] [of {0.5 -0.25} -dtype f64] [zeros 2 f64] [zeros 2 f64] 1 -lr 0.1] p m v
    list [flat $p] [flat $m] [flat $v]
} {{0.900000002 -1.9000000039999998} {0.04999999999999999 -0.024999999999999994} {0.0002500000000000002 6.250000000000006e-5}} -setup $setup -needs module:ztcl::tensor
test tensor-grad/adam-2 {
    lassign [adam [of {1.0} -shape 1 -dtype f64] [zeros 1 f64] [zeros 1 f64] [zeros 1 f64] 1 -lr 0.1 -decay 0.5] p
    flat $p
} 0.95 -setup $setup -needs module:ztcl::tensor
test tensor-grad/adam-3 {adam [of {1}] [of {1}] [of {1}] [of {1}] 0} -error {tensor adam: the step 0 is below 1} -setup $setup -needs module:ztcl::tensor
test tensor-grad/adam-4 {adam [of {1}] [of {1 2}] [of {1}] [of {1}] 1} -error {tensor adam: the tensors differ in dtype or shape} -setup $setup -needs module:ztcl::tensor
test tensor-grad/adam-5 {adam [of {1}] [of {1}] [of {1}] [of {1}] 1 -rate 1} -error {tensor adam: unknown option "-rate"} -setup $setup -needs module:ztcl::tensor
test tensor-grad/sgd-1 {
    lassign [sgd [of {1.0 2.0} -dtype f64] [of {0.5 1.0} -dtype f64] [of {1.0 1.0} -dtype f64] -lr 0.1 -momentum 0.9] p m
    list [flat $p] [flat $m]
} {{0.86 1.81} {1.4 1.9}} -setup $setup -needs module:ztcl::tensor
test tensor-grad/sgd-2 {
    lassign [sgd [of {1.0} -shape 1 -dtype f64] [of {0.5} -shape 1 -dtype f64] [of {1.0} -shape 1 -dtype f64] -lr 0.1 -momentum 0.9 -nesterov 1 -decay 0.5] p m
    list [flat $p] [flat $m]
} {0.729 1.9} -setup $setup -needs module:ztcl::tensor
test tensor-grad/clip-1 {
    lassign [clip [dict create a [of {3.0 0.0}] b [of {4.0}]] 1.0] g n
    list $n [flat [dict get $g a]] [flat [dict get $g b]]
} {5.0 {0.6000000238418579 0.0} 0.800000011920929} -setup $setup -needs module:ztcl::tensor
test tensor-grad/clip-2 {lindex [clip [dict create a [of {0.3 0.4}]] 1.0] 0} {a {tensor f32 2 {0.3 0.4}}} -setup $setup -needs module:ztcl::tensor
test tensor-grad/optimizer-1 {optimizer rmsprop} -error {tensor optimizer: unknown kind "rmsprop": must be adam, adamw, or sgd} -setup $setup -needs module:ztcl::tensor
test tensor-grad/optimizer-2 {optimizer adam -momentum 0.9} -error {tensor optimizer: unknown option "-momentum" of adam: must be -lr, -beta1, -beta2, -eps, -decay, -clip} -setup $setup -needs module:ztcl::tensor
test tensor-grad/init-1 {list [shape [init he {4 3} -seed 1]] [equal [init glorot {4 3} -seed 2] [init glorot {4 3} -seed 2]]} {{4 3} 1} -setup $setup -needs module:ztcl::tensor
test tensor-grad/init-2 {init xavier {2 2}} -error {tensor init: unknown kind "xavier": must be glorot, he, or normal} -setup $setup -needs module:ztcl::tensor

# A fit of a small model with each optimizer: the loss goes down, and two
# runs give the same bits.
set fit {
    proc fit {kind args} {
        set x [randn {32 4} -seed 1]
        set y [matmul $x [of {1 -2 0.5 3} -shape {4 1}]]
        set p [dict create w [init glorot {4 1} -seed 2] b [zeros {1}]]
        set opt [optimizer $kind {*}$args]
        for {set s 0} {$s < 60} {incr s} {
            set t [tape]
            set n [$t params $p]
            set l [$t mse [$t add [$t matmul [$t const $x] [dict get $n w]] [dict get $n b]] [$t const $y]]
            if {$s == 0} { set first [item [$t value $l]] }
            set last [item [$t value $l]]
            $t backward $l
            lassign [update $opt $p [$t grads $n]] opt p
            $t destroy
        }
        list [expr {$last < $first / 10}] [dict get $p w]
    }
}
test tensor-grad/fit-sgd {lassign [fit sgd -lr 0.05 -momentum 0.9] ok w; lassign [fit sgd -lr 0.05 -momentum 0.9] ok2 w2; list $ok [equal $w $w2]} {1 1} -setup "$setup\n$fit" -needs module:ztcl::tensor
test tensor-grad/fit-adam {lindex [fit adam -lr 0.1] 0} 1 -setup "$setup\n$fit" -needs module:ztcl::tensor
test tensor-grad/fit-adamw {lindex [fit adamw -lr 0.1 -clip 5] 0} 1 -setup "$setup\n$fit" -needs module:ztcl::tensor
# The steps of `causal` (the path of a device with no `causal` kernel)
# keep the masks of the last 4 sizes only: a mask of each length of a
# training set filled the memory of a GPU.
test tensor-grad/causal-masks {foreach n {2 3 4 5 6 7 3} {set t [tape]; set q [$t param [randn [list $n 4] -seed $n]]; ::ztcl::tensor::tape::causalSteps $t $q $q $q; $t destroy}; list [dict size $::ztcl::tensor::tape::masks] [lsort -integer [lmap k [dict keys $::ztcl::tensor::tape::masks] {lindex $k 0}]]} {4 {3 5 6 7}} -setup $setup -needs module:ztcl::tensor
# The pieces of `rows` of one node fold into its gradient: in any order,
# with gaps, and with overlaps.
test tensor-grad/rows-fold {set t [tape]; set x [$t param [zeros {5 2}]]; set y [$t concat [$t rows $x 3 3] [$t rows $x 0 1] [$t rows $x 1 2]]; $t backward [$t sum [$t mul $y [$t const [of {{1 2} {3 4} {5 6} {7 8} {9 10}}]]]]; set g [$t grad $x]; $t destroy; tolist $g} {{3.0 4.0} {12.0 14.0} {9.0 10.0} {1.0 2.0} {0.0 0.0}} -setup $setup -needs module:ztcl::tensor
# The `causal` method on the CPU is one node of `causal` with the bits of
# its steps, also with spans.
test tensor-grad/causal-native {set q [randn {7 3} -seed 1]; set k [randn {7 3} -seed 2]; set v [randn {7 2} -seed 3]; set g [randn {7 2} -seed 4]; set r {}; foreach how {native steps} {set t [tape]; set Q [$t param $q]; set K [$t param $k]; set V [$t param $v]; if {$how eq "native"} {set o [$t causal $Q $K $V -spans {3 4}]} else {set o [$t concat [::ztcl::tensor::tape::causalSteps $t [$t rows $Q 0 2] [$t rows $K 0 2] [$t rows $V 0 2]] [::ztcl::tensor::tape::causalSteps $t [$t rows $Q 3 6] [$t rows $K 3 6] [$t rows $V 3 6]]]}; $t backward $o $g; lappend r [lmap x [list [$t value $o] [$t grad $Q] [$t grad $K] [$t grad $V]] {tolist $x}]; $t destroy}; expr {[lindex $r 0] eq [lindex $r 1]}} 1 -setup $setup -needs module:ztcl::tensor
# A graph on the CPU runs its body each time: no capture.
test tensor-grad/graph-cpu {set g [graph {a b} {list [add $a $b] [mul $a 2]}]; set r [lmap x [$g run [of {1 2}] [of {3 4}]] {tolist $x}]; lappend r [lmap x [$g run [of {5 6}] [of {1 1}]] {tolist $x}] [$g captures]; $g destroy; set r} {{4.0 6.0} {2.0 4.0} {{6.0 7.0} {10.0 12.0}} 0} -setup $setup -needs module:ztcl::tensor
# adam and update take the step and the learning rate as tensors of one
# element, with the bits of the numbers.
test tensor-grad/adam-tensor-step {set p [of {1.0 -2.0}]; set g [of {0.3 0.5}]; set m [of {0.1 0.2}]; set v [of {0.01 0.02}]; set a [adam $p $g $m $v 3 -lr 0.05]; set b [adam $p $g $m $v [of {3} -dtype i32] -lr [of {0.05} -dtype f64]]; expr {[lmap x $a {tolist $x}] eq [lmap x $b {tolist $x}]}} 1 -setup $setup -needs module:ztcl::tensor
test tensor-grad/update-tensor-step {set P [dict create w [of {1.0 2.0}]]; set G [dict create w [of {0.5 -0.5}]]; set o1 [optimizer adamw -lr 0.1 -clip 1.0]; set o2 $o1; dict set o2 step [of {0} -dtype i32]; foreach i {1 2 3} {lassign [update $o1 $P $G] o1 P1; lassign [update $o2 $P $G] o2 P2}; list [equal [dict get $P1 w] [dict get $P2 w]] [tolist [dict get $o2 step]]} {1 3} -setup $setup -needs module:ztcl::tensor
# The rule of layernorm with `layernormgrad` has the bits of its steps.
test tensor-grad/layernorm-native {set out {}; foreach {sh dt} {{7 5} f32 {3 4 16} f32 {6 33} f64} {set x [cast [randn $sh -seed 1] $dt]; set w [cast [randn [lindex $sh end] -seed 2] $dt]; set b [cast [randn [lindex $sh end] -seed 3] $dt]; set g [cast [randn $sh -seed 4] $dt]; set r {}; foreach how {native steps} {set t [tape]; set X [$t param $x]; set W [$t param $w]; set B [$t param $b]; set y [$t layernorm $X $W $B 1e-5]; if {$how eq "steps"} {rename ::ztcl::tensor::layernormgrad ::lngrad_off; proc ::ztcl::tensor::layernormgrad args {return -code error -errorcode {ZTCL TENSOR NOKERNEL} none}}; $t backward $y $g; if {$how eq "steps"} {rename ::ztcl::tensor::layernormgrad {}; rename ::lngrad_off ::ztcl::tensor::layernormgrad}; lappend r [lmap n [list $X $W $B] {tolist [$t grad $n]}]; $t destroy}; lappend out [expr {[lindex $r 0] eq [lindex $r 1]}]}; set out} {1 1 1} -setup $setup -needs module:ztcl::tensor
