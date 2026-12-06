# Tests of the training commands of ztcl::tensor (src/tensor/grad.tcl):
# the tape and the native kernels of the gradients.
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
test tensor-grad/xent {gc [dict create z [r {4 5} 1]] {$t xent [dict get $n z] {1 0 4 4}}} ok -setup $setup -needs module:ztcl::tensor
test tensor-grad/xent-weights {gc [dict create z [r {4 5} 1]] {$t xent [dict get $n z] {1 0 4 4} -weights {1 0 2 0.5}}} ok -setup $setup -needs module:ztcl::tensor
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
test tensor-grad/tape-2 {set t [tape]; $t bogus} -error {tape: unknown method "bogus": must be add, backward, concat, const, cosine, destroy, div, exp, gather, gelu, grad, grads, l2norm, layernorm, linear, log, logsoftmax, matmul, mean, mul, neg, param, params, pick, relu, reshape, rows, sigmoid, size, softmax, sqrt, square, sub, sum, tanh, tmatmul, transpose, value, window, xent} -setup $setup -needs module:ztcl::tensor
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
