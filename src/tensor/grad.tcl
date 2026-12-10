# The training commands of ztcl::tensor: the tape of reverse-mode
# autograd, the optimizers, the gradient clip, and the seeded init. The
# module script of src/tensor/cmd.zig adds this file after the native
# commands.
#
# The tape. `ztcl::tensor tape` makes a tape: a command and a namespace
# of the same name. Each op of the tape computes its value with the
# tensor commands and records a node: the value, the op, and its input
# nodes. A node is an integer. `param` and `const` make the leaf nodes.
# `backward` walks the nodes from the last to the first and calls the
# rule of each op that has a gradient. A rule adds the gradient of each
# input in the order of the inputs, so each gradient has one order of
# adds and the bits do not depend on the build. A node that two ops read
# gets the sum of the two parts in the order of the nodes, from the
# last.
#
# The optimizers. `optimizer` makes a dict with the kind, the options,
# the step, and the state of each parameter. `update` steps each tensor
# of a dict of parameters, in the order of the dict, with the native
# kernels `adam` and `sgd`.
#
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

namespace eval ::ztcl::tensor::tape {
    variable count 0
    variable free {}
    # The methods of a tape, for the message of an unknown method.
    variable methods {
        param const value grad grads params backward size destroy
        add sub mul div neg matmul linear tmatmul relu tanh sigmoid gelu
        exp log sqrt square sum mean reshape transpose rows concat gather
        window pick softmax logsoftmax layernorm l2norm cosine xent infonce mse
        causal
    }
    # The causal masks of `causal`, by size, dtype, and device: the last
    # `maskmax` of them. The layers of one pass share one size, so they
    # share a mask; a mask of each size seen would hold n*n numbers for
    # each length of a training set, gigabytes on a GPU.
    variable masks [dict create]
    variable maskmax 4
}

# tape: a new tape. Gives its command name. A destroyed tape goes to a
# free list, and a later `tape` takes it again: its namespace and its
# command stay, so a loop of many steps makes no new namespace or proc.
proc ::ztcl::tensor::tape {} {
    variable tape::free
    if {[llength $free]} {
        set T [lindex $free end]
        set free [lrange $free 0 end-1]
    } else {
        set T ::ztcl::tensor::tape::t[incr tape::count]
        namespace eval $T {
            variable n 0
            variable live 0
            variable V
            variable O
            variable A
            variable X
            variable R
            variable G
            variable S
        }
        proc $T {{method ""} args} [string map [list %T $T] {
            if {![set %T::live]} {
                return -code error -errorcode {ZTCL TENSOR} "tape: the tape %T was destroyed"
            }
            if {[info commands ::ztcl::tensor::tape::m_$method] eq ""} {
                return -code error -errorcode {ZTCL TENSOR} "tape: unknown method \"$method\": must be [join [lsort $::ztcl::tensor::tape::methods] {, }]"
            }
            tailcall ::ztcl::tensor::tape::m_$method %T {*}$args
        }]
    }
    set ${T}::live 1
    return $T
}

namespace eval ::ztcl::tensor::tape {
    namespace path ::ztcl::tensor
}

# The value of node I of tape T, with a check.
proc ::ztcl::tensor::tape::v {T i} {
    namespace upvar $T V V
    if {![info exists V($i)]} {
        return -code error -level 2 -errorcode {ZTCL TENSOR} "tape: \"$i\" is not a node of the tape"
    }
    return $V($i)
}

# A new node of tape T: the op, its value, its input nodes, and the
# extra values of its rule. Gives the node.
proc ::ztcl::tensor::tape::push {T op value ins {extra {}}} {
    namespace upvar $T n n V V O O A A X X R R
    set r 0
    foreach i $ins {
        if {![info exists R($i)]} {
            return -code error -level 2 -errorcode {ZTCL TENSOR} "tape: \"$i\" is not a node of the tape"
        }
        if {$R($i)} { set r 1; break }
    }
    set i [incr n]
    set V($i) $value
    set O($i) $op
    set A($i) $ins
    set X($i) $extra
    set R($i) $r
    return $i
}

# T on the device of the tensor X: a new tensor of a rule on the CPU goes
# to the GPU when X is on the GPU.
proc ::ztcl::tensor::tape::on {x t} {
    if {[device $x] eq "gpu" && [device $t] eq "cpu"} { return [to gpu $t] }
    return $t
}

# Adds G to the gradient of node I, when the node needs one.
proc ::ztcl::tensor::tape::acc {T i g} {
    namespace upvar $T R R G G
    if {!$R($i)} return
    if {[info exists G($i)]} { set G($i) [add $G($i) $g] } else { set G($i) $g }
}

# ---- Leaves and results ----

proc ::ztcl::tensor::tape::m_param {T value} {
    namespace upvar $T n n V V O O A A X X R R
    set i [incr n]
    set V($i) [check $value]
    set O($i) param
    set A($i) {}
    set X($i) {}
    set R($i) 1
    return $i
}

proc ::ztcl::tensor::tape::m_const {T value} {
    namespace upvar $T n n V V O O A A X X R R
    set i [incr n]
    set V($i) $value
    set O($i) const
    set A($i) {}
    set X($i) {}
    set R($i) 0
    return $i
}

proc ::ztcl::tensor::tape::m_value {T i} { v $T $i }

# The gradient of node I after `backward`: zeros of its shape when no
# path reaches it.
proc ::ztcl::tensor::tape::m_grad {T i} {
    namespace upvar $T G G
    fold $T $i
    set x [v $T $i]
    if {[info exists G($i)]} { return $G($i) }
    on $x [zeros [shape $x] [dtype $x]]
}

# params DICT: a param node for each value of a dict. grads DICT: the
# gradient of each node of a dict of nodes.
proc ::ztcl::tensor::tape::m_params {T d} {
    dict map {k x} $d { m_param $T $x }
}

proc ::ztcl::tensor::tape::m_grads {T d} {
    dict map {k i} $d { m_grad $T $i }
}

proc ::ztcl::tensor::tape::m_size {T} {
    namespace upvar $T n n
    return $n
}

proc ::ztcl::tensor::tape::m_destroy {T} {
    namespace upvar $T n n live live V V O O A A X X R R G G S S
    foreach a {V O A X R G S} { array unset $a }
    set n 0
    set live 0
    lappend ::ztcl::tensor::tape::free $T
    return
}

# backward NODE ?SEED?: the gradients of each node with respect to NODE.
# NODE has one element, or SEED is the gradient of NODE.
proc ::ztcl::tensor::tape::m_backward {T y args} {
    namespace upvar $T n n O O R R G G X X A A S S
    set vy [v $T $y]
    array unset G
    array unset S
    if {[llength $args] > 1} {
        return -code error -errorcode {TCL WRONGARGS} {wrong # args: should be "tape backward node ?seed?"}
    }
    # SEED is in ARGS, so a tensor on the GPU is never compared with "".
    if {[llength $args]} {
        set seed [lindex $args 0]
    } else {
        if {[size $vy] != 1} {
            return -code error -errorcode {ZTCL TENSOR} "tape backward: the node has [size $vy] elements: give the seed of its gradient"
        }
        set seed [on $vy [ones [shape $vy] [dtype $vy]]]
    }
    if {!$R($y)} return
    set G($y) $seed
    for {set i $y} {$i > 0} {incr i -1} {
        fold $T $i
        if {![info exists G($i)]} continue
        set op $O($i)
        if {$op eq "param" || $op eq "const"} continue
        b_$op $T $i $G($i)
    }
}

# ---- Ops ----

# The binary ops broadcast, so the gradient of an operand is the sum of
# the gradient down to its shape.
apply {{} {
    foreach op {add sub mul div} {
        proc ::ztcl::tensor::tape::m_$op {T a b} [string map [list %OP $op] {
            push $T %OP [%OP [v $T $a] [v $T $b]] [list $a $b]
        }]
    }
}}

proc ::ztcl::tensor::tape::shp {T i} { shape [v $T $i] }

proc ::ztcl::tensor::tape::b_add {T i g} {
    namespace upvar $T A A R R
    lassign $A($i) a b
    if {$R($a)} { acc $T $a [sumto $g [shp $T $a]] }
    if {$R($b)} { acc $T $b [sumto $g [shp $T $b]] }
}

proc ::ztcl::tensor::tape::b_sub {T i g} {
    namespace upvar $T A A R R
    lassign $A($i) a b
    if {$R($a)} { acc $T $a [sumto $g [shp $T $a]] }
    if {$R($b)} { acc $T $b [sumto [neg $g] [shp $T $b]] }
}

proc ::ztcl::tensor::tape::b_mul {T i g} {
    namespace upvar $T A A R R
    lassign $A($i) a b
    if {$R($a)} { acc $T $a [sumto [mul $g [v $T $b]] [shp $T $a]] }
    if {$R($b)} { acc $T $b [sumto [mul $g [v $T $a]] [shp $T $b]] }
}

proc ::ztcl::tensor::tape::b_div {T i g} {
    namespace upvar $T A A R R V V
    lassign $A($i) a b
    set gb [div $g [v $T $b]]
    if {$R($a)} { acc $T $a [sumto $gb [shp $T $a]] }
    if {$R($b)} { acc $T $b [sumto [neg [mul $gb $V($i)]] [shp $T $b]] }
}

proc ::ztcl::tensor::tape::m_neg {T a} { push $T neg [neg [v $T $a]] [list $a] }
proc ::ztcl::tensor::tape::b_neg {T i g} {
    namespace upvar $T A A
    acc $T [lindex $A($i) 0] [neg $g]
}

# matmul A B: A (n by m) times B (m by k). linear X W: X times the
# transpose of W. tmatmul A B: the transpose of A times B.
# The ops of matrices take a batch (rank 3) too. FIT gives the gradient
# G of node I in its rank: the sum over the batch when I is a matrix and
# G a batch. ROWS2 gives the value of node X, or the tensor G when it is
# given, as one matrix of the rows of the batch when X is a batch and W
# a matrix, so the gradient of the matrix W is one tmatmul.
proc ::ztcl::tensor::tape::fit {T i g} {
    if {[rank $g] > [llength [shp $T $i]]} { return [sum $g -axis 0] }
    return $g
}
# G is optional, in ARGS: a test of a tensor against "" would make its
# text, and copy a tensor on the GPU to the host.
proc ::ztcl::tensor::tape::rows2 {T x w args} {
    set t [expr {[llength $args] ? [lindex $args 0] : [v $T $x]}]
    if {[rank [v $T $x]] == 3 && [llength [shp $T $w]] == 2} {
        return [reshape $t [list -1 [lindex [shape $t] end]]]
    }
    return $t
}

proc ::ztcl::tensor::tape::m_matmul {T a b} { push $T matmul [matmul [v $T $a] [v $T $b]] [list $a $b] }
proc ::ztcl::tensor::tape::b_matmul {T i g} {
    namespace upvar $T A A R R
    lassign $A($i) a b
    if {$R($a)} { acc $T $a [fit $T $a [linear $g [v $T $b]]] }
    if {$R($b)} { acc $T $b [fit $T $b [tmatmul [rows2 $T $a $b] [rows2 $T $a $b $g]]] }
}

proc ::ztcl::tensor::tape::m_linear {T x w} { push $T linear [linear [v $T $x] [v $T $w]] [list $x $w] }
proc ::ztcl::tensor::tape::b_linear {T i g} {
    namespace upvar $T A A R R
    lassign $A($i) x w
    if {$R($x)} { acc $T $x [fit $T $x [matmul $g [v $T $w]]] }
    if {$R($w)} { acc $T $w [fit $T $w [tmatmul [rows2 $T $x $w $g] [rows2 $T $x $w]]] }
}

proc ::ztcl::tensor::tape::m_tmatmul {T a b} { push $T tmatmul [tmatmul [v $T $a] [v $T $b]] [list $a $b] }
proc ::ztcl::tensor::tape::b_tmatmul {T i g} {
    namespace upvar $T A A R R
    lassign $A($i) a b
    if {$R($a)} { acc $T $a [fit $T $a [linear [v $T $b] $g]] }
    if {$R($b)} { acc $T $b [fit $T $b [matmul [v $T $a] $g]] }
}

# The functions of one element.
proc ::ztcl::tensor::tape::m_relu {T a} { push $T relu [relu [v $T $a]] [list $a] }
proc ::ztcl::tensor::tape::b_relu {T i g} {
    namespace upvar $T A A
    set a [lindex $A($i) 0]
    acc $T $a [mul $g [step [v $T $a]]]
}

proc ::ztcl::tensor::tape::m_tanh {T a} { push $T tanh [tanh [v $T $a]] [list $a] }
proc ::ztcl::tensor::tape::b_tanh {T i g} {
    namespace upvar $T A A V V
    acc $T [lindex $A($i) 0] [mul $g [sub 1 [square $V($i)]]]
}

proc ::ztcl::tensor::tape::m_sigmoid {T a} { push $T sigmoid [sigmoid [v $T $a]] [list $a] }
proc ::ztcl::tensor::tape::b_sigmoid {T i g} {
    namespace upvar $T A A V V
    acc $T [lindex $A($i) 0] [mul $g [mul $V($i) [sub 1 $V($i)]]]
}

proc ::ztcl::tensor::tape::m_exp {T a} { push $T exp [exp [v $T $a]] [list $a] }
proc ::ztcl::tensor::tape::b_exp {T i g} {
    namespace upvar $T A A V V
    acc $T [lindex $A($i) 0] [mul $g $V($i)]
}

proc ::ztcl::tensor::tape::m_log {T a} { push $T log [log [v $T $a]] [list $a] }
proc ::ztcl::tensor::tape::b_log {T i g} {
    namespace upvar $T A A
    set a [lindex $A($i) 0]
    acc $T $a [div $g [v $T $a]]
}

proc ::ztcl::tensor::tape::m_sqrt {T a} { push $T sqrt [sqrt [v $T $a]] [list $a] }
proc ::ztcl::tensor::tape::b_sqrt {T i g} {
    namespace upvar $T A A V V
    acc $T [lindex $A($i) 0] [div $g [mul $V($i) 2]]
}

proc ::ztcl::tensor::tape::m_square {T a} { push $T square [square [v $T $a]] [list $a] }
proc ::ztcl::tensor::tape::b_square {T i g} {
    namespace upvar $T A A
    set a [lindex $A($i) 0]
    acc $T $a [mul $g [mul [v $T $a] 2]]
}

# gelu: the form with tanh, 0.5 x (1 + tanh(c (x + 0.044715 x^3))) with
# c = sqrt(2 / pi).
proc ::ztcl::tensor::tape::m_gelu {T a} { push $T gelu [gelu [v $T $a]] [list $a] }
proc ::ztcl::tensor::tape::b_gelu {T i g} {
    namespace upvar $T A A
    set a [lindex $A($i) 0]
    acc $T $a [gelugrad $g [v $T $a]]
}

# sum and mean: of all elements, or over one axis.
proc ::ztcl::tensor::tape::reduceArgs {args} {
    set axis ""
    set keep 0
    for {set j 0} {$j < [llength $args]} {incr j} {
        switch -- [lindex $args $j] {
            -axis { set axis [lindex $args [incr j]] }
            -keepdims { set keep 1 }
            default {
                return -code error -level 2 -errorcode {ZTCL TENSOR} "tape: unknown option \"[lindex $args $j]\": must be -axis or -keepdims"
            }
        }
    }
    list $axis $keep
}

apply {{} {
    foreach op {sum mean} {
        proc ::ztcl::tensor::tape::m_$op {T a args} [string map [list %OP $op] {
            lassign [reduceArgs {*}$args] axis keep
            set o [list]
            if {$axis ne ""} { lappend o -axis $axis }
            if {$keep} { lappend o -keepdims }
            push $T %OP [%OP [v $T $a] {*}$o] [list $a] [list $axis $keep]
        }]
    }
}}

# The gradient of a reduction, with the shape of the input.
proc ::ztcl::tensor::tape::spreadBack {T i g mean} {
    namespace upvar $T A A X X
    set a [lindex $A($i) 0]
    lassign $X($i) axis keep
    set sh [shp $T $a]
    set n [size [v $T $a]]
    if {$axis ne ""} {
        if {$axis < 0} { set axis [expr {$axis + [llength $sh]}] }
        set n [lindex $sh $axis]
        if {!$keep} { set g [reshape $g [lreplace $sh $axis $axis 1]] }
    }
    set g [expand $g $sh]
    if {$mean && $n > 0} { set g [div $g $n] }
    acc $T $a $g
}
proc ::ztcl::tensor::tape::b_sum {T i g} { spreadBack $T $i $g 0 }
proc ::ztcl::tensor::tape::b_mean {T i g} { spreadBack $T $i $g 1 }

# The ops of shape.
proc ::ztcl::tensor::tape::m_reshape {T a sh} { push $T reshape [reshape [v $T $a] $sh] [list $a] }
proc ::ztcl::tensor::tape::b_reshape {T i g} {
    namespace upvar $T A A
    set a [lindex $A($i) 0]
    acc $T $a [reshape $g [shp $T $a]]
}

proc ::ztcl::tensor::tape::m_transpose {T a} { push $T transpose [transpose [v $T $a]] [list $a] }
proc ::ztcl::tensor::tape::b_transpose {T i g} {
    namespace upvar $T A A
    acc $T [lindex $A($i) 0] [transpose $g]
}

# rows A FIRST LAST: the rows FIRST to LAST. The gradient has zero rows
# around the rows of the result.
proc ::ztcl::tensor::tape::m_rows {T a first last} {
    push $T rows [rows [v $T $a] $first $last] [list $a] [list $first $last]
}
proc ::ztcl::tensor::tape::b_rows {T i g} {
    namespace upvar $T A A X X R R S S
    set a [lindex $A($i) 0]
    if {!$R($a)} return
    # The piece waits in S until the backward reaches node a (fold), so
    # the pieces of a node split in rows become one concat, not a sum of
    # tensors of its full size.
    lappend S($a) [list [lindex $X($i) 0] $g]
}

# Adds the pieces of rows of node I (S, from b_rows) to its gradient:
# the pieces in the order of their first row, with zeros between them,
# as one concat. A piece that overlaps the one before it is added alone.
proc ::ztcl::tensor::tape::fold {T i} {
    namespace upvar $T S S
    if {![info exists S($i)]} return
    set pieces [lsort -integer -index 0 $S($i)]
    unset S($i)
    set x [v $T $i]
    set sh [shape $x]
    set rows [lindex $sh 0]
    set parts {}; set at 0; set rest {}
    foreach p $pieces {
        lassign $p first g
        if {$first < $at} { lappend rest $p; continue }
        if {$first > $at} { lappend parts [on $x [zeros [lreplace $sh 0 0 [expr {$first - $at}]] [dtype $x]]] }
        lappend parts $g
        set at [expr {$first + [lindex [shape $g] 0]}]
    }
    if {$at < $rows} { lappend parts [on $x [zeros [lreplace $sh 0 0 [expr {$rows - $at}]] [dtype $x]]] }
    acc $T $i [expr {[llength $parts] == 1 ? [lindex $parts 0] : [concat {*}$parts]}]
    foreach p $rest {
        set S($i) [list $p]
        fold $T $i
    }
}

proc ::ztcl::tensor::tape::m_concat {T args} {
    set vs [lmap a $args { v $T $a }]
    push $T concat [concat {*}$vs] $args [lmap x $vs { lindex [shape $x] 0 }]
}
proc ::ztcl::tensor::tape::b_concat {T i g} {
    namespace upvar $T A A X X R R
    set at 0
    foreach a $A($i) n $X($i) {
        if {$R($a) && $n > 0} { acc $T $a [rows $g $at [expr {$at + $n - 1}]] }
        incr at $n
    }
}

# window X W: the rows r..r+W-1 of X side by side in row r. The gradient
# is `unwindow`.
proc ::ztcl::tensor::tape::m_window {T a w} {
    push $T window [window [v $T $a] $w] [list $a] [list $w]
}
proc ::ztcl::tensor::tape::b_window {T i g} {
    namespace upvar $T A A X X
    acc $T [lindex $A($i) 0] [unwindow $g [lindex $X($i) 0]]
}

# gather E INDEX: the rows of E. The gradient of E adds the rows of the
# gradient at their index, in the order of the index (`ungather`).
proc ::ztcl::tensor::tape::m_gather {T a idx} {
    push $T gather [gather [v $T $a] $idx] [list $a] [list $idx]
}
proc ::ztcl::tensor::tape::b_gather {T i g} {
    namespace upvar $T A A X X
    set a [lindex $A($i) 0]
    acc $T $a [ungather $g [lindex $X($i) 0] [lindex [shp $T $a] 0]]
}

proc ::ztcl::tensor::tape::m_pick {T a idx} {
    push $T pick [pick [v $T $a] $idx] [list $a] [list $idx]
}
proc ::ztcl::tensor::tape::b_pick {T i g} {
    namespace upvar $T A A X X
    set a [lindex $A($i) 0]
    acc $T $a [unpick $g [lindex $X($i) 0] [shp $T $a]]
}

# softmax and logsoftmax over the last axis.
proc ::ztcl::tensor::tape::lastAxis {x} { expr {[rank $x] - 1} }

proc ::ztcl::tensor::tape::m_softmax {T a} { push $T softmax [softmax [v $T $a]] [list $a] }
proc ::ztcl::tensor::tape::b_softmax {T i g} {
    namespace upvar $T A A V V
    set y $V($i)
    set s [sum [mul $g $y] -axis [lastAxis $y] -keepdims]
    acc $T [lindex $A($i) 0] [mul $y [sub $g $s]]
}

proc ::ztcl::tensor::tape::m_logsoftmax {T a} { push $T logsoftmax [logsoftmax [v $T $a]] [list $a] }
proc ::ztcl::tensor::tape::b_logsoftmax {T i g} {
    namespace upvar $T A A V V
    set y $V($i)
    set s [sum $g -axis [lastAxis $y] -keepdims]
    acc $T [lindex $A($i) 0] [sub $g [mul [exp $y] $s]]
}

# layernorm X W B EPS over the last axis. The rule computes the mean and
# the scale of each row again with the tensor commands.
proc ::ztcl::tensor::tape::m_layernorm {T x w b eps} {
    push $T layernorm [layernorm [v $T $x] [v $T $w] [v $T $b] $eps] [list $x $w $b] [list $eps]
}
proc ::ztcl::tensor::tape::b_layernorm {T i g} {
    namespace upvar $T A A X X R R
    lassign $A($i) xn wn bn
    set eps [lindex $X($i) 0]
    set x [v $T $xn]
    set w [v $T $wn]
    set d [lindex [shape $x] end]
    # One command gives dX and the normalized X: the bits of the steps
    # below on the CPU, a kernel on CUDA. Metal runs the steps.
    if {$R($xn) || $R($wn)} {
        if {![catch {layernormgrad $x $w $g $eps} r opts]} {
            lassign $r dx xh
            if {$R($xn)} { acc $T $xn $dx }
            if {$R($wn)} { acc $T $wn [sumto [mul $g $xh] [list $d]] }
            if {$R($bn)} { acc $T $bn [sumto $g [list $d]] }
            return
        }
        if {[dict get $opts -errorcode] ne {ZTCL TENSOR NOKERNEL}} {
            return -options $opts $r
        }
    }
    layernormSteps $T $i $g
}

# The rule of layernorm in steps of the tensor commands.
proc ::ztcl::tensor::tape::layernormSteps {T i g} {
    namespace upvar $T A A X X R R
    lassign $A($i) xn wn bn
    set eps [lindex $X($i) 0]
    set x [v $T $xn]
    set w [v $T $wn]
    set ax [lastAxis $x]
    set c [sub $x [mean $x -axis $ax -keepdims]]
    set rs [recip [sqrt [add [mean [square $c] -axis $ax -keepdims] $eps]]]
    set xh [mul $c $rs]
    set d [lindex [shape $x] end]
    if {$R($xn)} {
        set gh [mul $g $w]
        set m1 [mean $gh -axis $ax -keepdims]
        set m2 [mean [mul $gh $xh] -axis $ax -keepdims]
        acc $T $xn [mul $rs [sub [sub $gh $m1] [mul $xh $m2]]]
    }
    if {$R($wn)} { acc $T $wn [sumto [mul $g $xh] [list $d]] }
    if {$R($bn)} { acc $T $bn [sumto $g [list $d]] }
}

# l2norm X ?EPS?: each row over its norm. The gradient is
# f (g - y sum(g y)) with f = 1 / norm, and f g for a row whose norm is
# below EPS.
proc ::ztcl::tensor::tape::m_l2norm {T x {eps 1e-12}} {
    push $T l2norm [l2norm [v $T $x] $eps] [list $x] [list $eps]
}
proc ::ztcl::tensor::tape::b_l2norm {T i g} {
    namespace upvar $T A A X X V V
    set xn [lindex $A($i) 0]
    set eps [lindex $X($i) 0]
    set x [v $T $xn]
    set y $V($i)
    set ax [lastAxis $x]
    set nrm [sqrt [sum [square $x] -axis $ax -keepdims]]
    set f [recip [maximum $nrm $eps]]
    set on [gt $nrm $eps]
    set s [mul [sum [mul $g $y] -axis $ax -keepdims] $on]
    acc $T $xn [mul $f [sub $g [mul $y $s]]]
}

# cosine A B: the cosine of each pair of rows, a tensor of one less
# axis. mse A B: the mean of the squares of A - B.
proc ::ztcl::tensor::tape::m_cosine {T a b} {
    set ua [m_l2norm $T $a]
    set ub [m_l2norm $T $b]
    m_sum $T [m_mul $T $ua $ub] -axis [lastAxis [v $T $a]]
}

proc ::ztcl::tensor::tape::m_mse {T a b} {
    m_mean $T [m_square $T [m_sub $T $a $b]]
}

# xent Z LABELS ?-weights W?: the cross-entropy of the softmax of each
# row of Z (n by c) with the class of LABELS, as a scalar: the mean over
# the rows, or with W (n weights) the sum of w times the loss of each row
# over the sum of the weights. One node does the softmax, the pick, and
# the mean, so its gradient is (softmax(Z) - onehot) w / sum(w).
proc ::ztcl::tensor::tape::m_xent {T z labels args} {
    set w ""
    foreach {k val} $args {
        if {$k ne "-weights"} {
            return -code error -errorcode {ZTCL TENSOR} "tape xent: unknown option \"$k\": must be -weights"
        }
        set w $val
    }
    set zv [v $T $z]
    lassign [shape $zv] n c
    set dt [dtype $zv]
    set lsm [logsoftmax $zv]
    set l [neg [pick $lsm $labels]]
    if {$w eq ""} {
        set w [on $zv [full [list $n] 1 $dt]]
        set ws $n
    } else {
        if {[catch {check $w} wt]} { set wt [of $w -dtype $dt] }
        set w [on $zv [reshape [cast $wt $dt] [list $n]]]
        set ws [item [sum $w]]
    }
    set loss [div [sum [mul $l $w]] $ws]
    push $T xent $loss [list $z] [list $lsm $labels $w $ws]
}
proc ::ztcl::tensor::tape::b_xent {T i g} {
    namespace upvar $T A A X X
    lassign $X($i) lsm labels w ws
    lassign [shape $lsm] n c
    if {[device $lsm] eq "gpu"} {
        if {[catch {check $labels} lt]} { set lt [of $labels -dtype i32] }
        set labels [to gpu $lt]
    }
    set gz [sub [exp $lsm] [onehot $labels $c [dtype $lsm]]]
    set s [mul [reshape $w [list $n 1]] [div $g $ws]]
    acc $T [lindex $A($i) 0] [mul $gz $s]
}

# causal Q K V ?-spans LENGTHS?: the causal self-attention of one head,
# softmax(Q K^T / sqrt(d) + M) V, with Q, K, and V each n by d (V n by
# dv). M is 0 on and below the diagonal and -Inf above it, so row i reads
# only the rows 0..i of K and V. With -spans, the rows are cut into spans
# of those lengths (the examples of a batch, stacked), and row i reads
# only the rows of its own span up to i.
#
# On the CPU it is one node of the command `causal`, and its backward is
# `causalgrad`: the same bits as the steps below, with no n by n table.
# On a GPU with a kernel for the shapes (CUDA, f32, a width of 32, 64, or
# 128) it is one node too, within the bounds of the steps. Elsewhere each
# step is a node of the tape (linear, mul, add, softmax, matmul), and
# their rules give the gradients.
proc ::ztcl::tensor::tape::m_causal {T q k v args} {
    set qv [v $T $q]
    lassign [shape $qv] n d
    if {[llength [shape $qv]] != 2 || [shp $T $k] ne [shape $qv] || [lindex [shp $T $v] 0] != $n} {
        return -code error -errorcode {ZTCL TENSOR} "tape causal: Q and K need the same shape {n d}, and V needs n rows"
    }
    if {[llength $args] == 0} {
        set spans [list $n]
    } elseif {[llength $args] == 2 && [lindex $args 0] eq "-spans"} {
        set spans [lindex $args 1]
    } else {
        return -code error -errorcode {TCL WRONGARGS} {wrong # args: should be "tape causal q k v ?-spans lengths?"}
    }
    if {[device $qv] eq "cpu"} {
        return [push $T causal [causal $qv [v $T $k] [v $T $v] -spans $spans] [list $q $k $v] [list $spans]]
    }
    # A GPU with a kernel keeps the statistics of each row for the
    # backward. Without one (ZTCL TENSOR NOKERNEL), the steps run.
    if {![catch {causal $qv [v $T $k] [v $T $v] -spans $spans -stats} r opts]} {
        lassign $r o st
        return [push $T causal $o [list $q $k $v] [list $spans $st]]
    }
    if {[dict get $opts -errorcode] ne {ZTCL TENSOR NOKERNEL}} {
        return -options $opts $r
    }
    if {[llength $spans] == 1 && [lindex $spans 0] == $n} {
        return [causalSteps $T $q $k $v]
    }
    set outs {}; set at 0; set total 0
    foreach L $spans { incr total $L }
    if {$total != $n} {
        return -code error -errorcode {ZTCL TENSOR} "tape causal: the spans have $total rows, and Q has $n"
    }
    foreach L $spans {
        set e [expr {$at + $L - 1}]
        lappend outs [causalSteps $T [m_rows $T $q $at $e] [m_rows $T $k $at $e] [m_rows $T $v $at $e]]
        incr at $L
    }
    m_concat $T {*}$outs
}

# The gradients of `causal` in the order of the steps: V, then Q, then K.
proc ::ztcl::tensor::tape::b_causal {T i g} {
    namespace upvar $T A A X X R R
    lassign $A($i) q k v
    namespace upvar $T V V
    set extra {}
    if {[llength $X($i)] > 1} { set extra [list -out $V($i) -stats [lindex $X($i) 1]] }
    lassign [causalgrad [v $T $q] [v $T $k] [v $T $v] $g -spans [lindex $X($i) 0] {*}$extra] dq dk dv
    if {$R($v)} { acc $T $v $dv }
    if {$R($q)} { acc $T $q $dq }
    if {$R($k)} { acc $T $k $dk }
}

# The steps of `causal` for one span, as nodes of the tape.
proc ::ztcl::tensor::tape::causalSteps {T q k v} {
    variable masks
    variable maskmax
    set qv [v $T $q]
    lassign [shape $qv] n d
    set dt [dtype $qv]
    set key [list $n $dt [device $qv]]
    if {![dict exists $masks $key]} {
        set i [arange $n $dt]
        set up [cast [gt [reshape $i [list 1 $n]] [reshape $i [list $n 1]]] $dt]
        # The oldest mask goes first.
        if {[dict size $masks] >= $maskmax} {
            set masks [dict remove $masks [lindex [dict keys $masks] 0]]
        }
        dict set masks $key [on $qv [log [sub 1 $up]]]
    }
    set s [m_linear $T $q $k]
    set s [m_mul $T $s [m_const $T [expr {1.0 / sqrt($d)}]]]
    set s [m_add $T $s [m_const $T [dict get $masks $key]]]
    m_matmul $T [m_softmax $T $s] $v
}

# infonce Q K ?-tau T?: the contrastive loss with in-batch negatives.
# Row i of Q and row i of K are a pair, and each other row of K is a
# negative of row i of Q: the cross-entropy of the rows of Q K^T / tau
# with the labels 0..n-1.
proc ::ztcl::tensor::tape::m_infonce {T q k args} {
    set tau 0.07
    foreach {o val} $args {
        if {$o ne "-tau"} {
            return -code error -errorcode {ZTCL TENSOR} "tape infonce: unknown option \"$o\": must be -tau"
        }
        set tau $val
    }
    set s [m_linear $T $q $k]
    set s [m_mul $T $s [m_const $T [expr {1.0 / $tau}]]]
    set n [lindex [shp $T $q] 0]
    m_xent $T $s [arange $n i32]
}

# ---- Optimizers ----

# optimizer KIND ?OPTION VALUE ...?: the state of an optimizer, as a
# dict. KIND is sgd, adam, or adamw.
proc ::ztcl::tensor::optimizer {kind args} {
    switch -- $kind {
        sgd { set o {-lr 0.01 -momentum 0.0 -decay 0.0 -nesterov 0 -clip 0} }
        adam { set o {-lr 0.001 -beta1 0.9 -beta2 0.999 -eps 1e-8 -decay 0.0 -clip 0} }
        adamw { set o {-lr 0.001 -beta1 0.9 -beta2 0.999 -eps 1e-8 -decay 0.01 -clip 0} }
        default {
            return -code error -errorcode {ZTCL TENSOR} "tensor optimizer: unknown kind \"$kind\": must be adam, adamw, or sgd"
        }
    }
    if {[llength $args] % 2} {
        return -code error -errorcode {ZTCL TENSOR} "tensor optimizer: the option \"[lindex $args end]\" has no value"
    }
    foreach {k val} $args {
        if {![dict exists $o $k]} {
            return -code error -errorcode {ZTCL TENSOR} "tensor optimizer: unknown option \"$k\" of $kind: must be [join [dict keys $o] {, }]"
        }
        if {![string is double -strict $val]} {
            return -code error -errorcode {ZTCL TENSOR} "tensor optimizer: the option $k needs a number, not \"$val\""
        }
        dict set o $k $val
    }
    dict create kind $kind opts $o step 0 state {}
}

# update OPT PARAMS GRADS: one step of the optimizer on each tensor of
# the dict PARAMS, with its gradient in the dict GRADS. Gives the list
# {OPT PARAMS} with the new state and the new values. A parameter with
# no gradient stays as it is.
proc ::ztcl::tensor::update {opt params grads} {
    set o [dict get $opt opts]
    set kind [dict get $opt kind]
    # A step on the GPU, an i32 tensor of one element, counts on the GPU,
    # so that a graph of `gpu graph` gives adam the step of each launch.
    set step [dict get $opt step]
    if {[catch {device $step}]} {
        set step [expr {$step + 1}]
        set stepArg $step
    } else {
        set step [add $step 1]
        set stepArg [expr {[graph::capturing] ? $step : [item $step]}]
    }
    set st [dict get $opt state]
    if {[dict get $o -clip] > 0} {
        set grads [lindex [clip $grads [dict get $o -clip]] 0]
    }
    set out [dict create]
    dict for {name p} $params {
        if {![dict exists $grads $name]} {
            dict set out $name $p
            continue
        }
        set g [dict get $grads $name]
        if {$kind eq "sgd"} {
            set m [expr {[dict exists $st $name] ? [lindex [dict get $st $name] 0] : [tape::on $p [zeros [shape $p] [dtype $p]]]}]
            lassign [sgd $p $g $m -lr [dict get $o -lr] -momentum [dict get $o -momentum] \
                -decay [dict get $o -decay] -nesterov [dict get $o -nesterov]] p m
            dict set st $name [list $m]
        } else {
            if {[dict exists $st $name]} {
                lassign [dict get $st $name] m v
            } else {
                set m [tape::on $p [zeros [shape $p] [dtype $p]]]
                set v $m
            }
            set decay [dict get $o -decay]
            set opts [list -lr [dict get $o -lr] -beta1 [dict get $o -beta1] -beta2 [dict get $o -beta2] -eps [dict get $o -eps]]
            if {$kind eq "adamw"} { lappend opts -decay $decay } elseif {$decay != 0} { set g [add $g [mul $p $decay]] }
            lassign [adam $p $g $m $v $stepArg {*}$opts] p m v
            dict set st $name [list $m $v]
        }
        dict set out $name $p
    }
    dict set opt step $step
    dict set opt state $st
    list $opt $out
}

# clip GRADS MAXNORM: the dict GRADS times min(1, MAXNORM / norm), with
# norm the L2 norm of all its tensors: the sum of the squares of each
# tensor in order, then the sum of the tensors in the order of the dict.
# Gives the list {GRADS NORM}.
proc ::ztcl::tensor::clip {grads maxnorm} {
    if {[graph::capturing]} { return [graph::clip $grads $maxnorm] }
    # The sums of the tensors come to the host in one read: on the GPU,
    # one wait in place of one for each tensor. The sum in Tcl keeps the
    # order and the doubles of the sums.
    set parts {}
    set dts {}
    dict for {k g} $grads {
        lappend parts [reshape [sum [square $g]] {1}]
        dict set dts [dtype $g] 1
    }
    set s 0.0
    if {[dict size $dts] == 1} {
        foreach x [flat [concat {*}$parts]] { set s [expr {$s + $x}] }
    } else {
        foreach x $parts { set s [expr {$s + [item $x]}] }
    }
    set norm [expr {sqrt($s)}]
    if {$norm > $maxnorm && $norm > 0} {
        set f [expr {double($maxnorm) / $norm}]
        set grads [dict map {k g} $grads { mul $g $f }]
    }
    list $grads $norm
}

namespace eval ::ztcl::tensor::graph {
    namespace path ::ztcl::tensor
    variable count 0
}

# True while `gpu graph` captures the work of the GPU.
proc ::ztcl::tensor::graph::capturing {} {
    expr {[info commands ::ztcl::tensor::gpu] ne "" && [gpu graph capturing]}
}

# clip in a capture of `gpu graph`, with no read on the host: the same
# sums in f64 in the same order on the device, and the factor
# MAXNORM / max(NORM, MAXNORM), which is 1 when NORM is at most MAXNORM.
# Each tensor gets the factor in its dtype, as a number would. NORM is a
# tensor of one element on the GPU.
proc ::ztcl::tensor::graph::clip {grads maxnorm} {
    set parts {}
    dict for {k g} $grads { lappend parts [cast [reshape [sum [square $g]] {1}] f64] }
    if {![llength $parts]} { return [list $grads [to gpu [zeros {1} f64]]] }
    set norm [sqrt [sum [concat {*}$parts]]]
    set f [div [expr {double($maxnorm)}] [maximum $norm [expr {double($maxnorm)}]]]
    set fs [dict create]
    set grads [dict map {k g} $grads {
        set dt [dtype $g]
        if {![dict exists $fs $dt]} { dict set fs $dt [reshape [cast $f $dt] {1}] }
        mul $g [dict get $fs $dt]
    }]
    list $grads $norm
}

# init KIND SHAPE ?-seed N? ?-dtype DTYPE? ?-fanin N? ?-fanout N?: the
# start values of a weight. he: normal with std sqrt(2 / fanin). glorot:
# uniform in +-sqrt(6 / (fanin + fanout)). normal: normal with -std
# (0.02 by default). The fanin is the first axis of SHAPE and the fanout
# the last, the layout of `matmul X W`.
proc ::ztcl::tensor::init {kind shape args} {
    set o [dict create -seed 0 -dtype f32 -fanin [lindex $shape 0] -fanout [lindex $shape end] -std 0.02]
    if {[llength $args] % 2} {
        return -code error -errorcode {ZTCL TENSOR} "tensor init: the option \"[lindex $args end]\" has no value"
    }
    foreach {k val} $args {
        if {![dict exists $o $k]} {
            return -code error -errorcode {ZTCL TENSOR} "tensor init: unknown option \"$k\": must be -dtype, -fanin, -fanout, -seed, or -std"
        }
        dict set o $k $val
    }
    set seed [dict get $o -seed]
    set dt [dict get $o -dtype]
    switch -- $kind {
        he { return [randn $shape -seed $seed -dtype $dt -std [expr {sqrt(2.0 / max(1, [dict get $o -fanin]))}]] }
        glorot {
            set a [expr {sqrt(6.0 / max(1, [dict get $o -fanin] + [dict get $o -fanout]))}]
            return [rand $shape -seed $seed -dtype $dt -lo [expr {-$a}] -hi $a]
        }
        normal { return [randn $shape -seed $seed -dtype $dt -std [dict get $o -std]] }
        default {
            return -code error -errorcode {ZTCL TENSOR} "tensor init: unknown kind \"$kind\": must be glorot, he, or normal"
        }
    }
}

# graph PARAMS BODY: a command G that runs the lambda {PARAMS BODY}, as
# `G run ARG ...`, and `G destroy`. On a GPU with graphs (CUDA), the
# first run captures the work of BODY on the GPU (`gpu graph`), with a
# copy of each tensor of the GPU in the arguments in place of it. Each
# run then copies the tensors of its arguments into those copies,
# launches the graph, and gives a copy of the result of the capture,
# with each tensor of the GPU copied. So no Tcl runs for each kernel.
# A run walks each argument as a tree of lists: each tensor of the GPU is
# an input, and each other leaf is a constant of the graph. When the
# constants, the count of the tensors, or a shape differ from those of the
# capture, the run captures again (`G captures` counts the captures).
# Elsewhere (the CPU, Metal, or no tensor of the GPU in the arguments),
# each run runs BODY.

proc ::ztcl::tensor::graph {params body} {
    set G ::ztcl::tensor::graph::g[incr graph::count]
    namespace eval $G {
        variable lambda
        variable id ""
        variable slots {}
        variable fixed {}
        variable result {}
        variable eager 0
        variable nargs 0
        variable captures 0
    }
    set ${G}::lambda [list $params $body [uplevel 1 {namespace current}]]
    proc $G {{method ""} args} [string map [list %G $G] {
        switch -- $method {
            run { tailcall ::ztcl::tensor::graph::run %G $args }
            destroy { tailcall ::ztcl::tensor::graph::destroy %G }
            captures { return [set %G::captures] }
            default {
                return -code error -errorcode {ZTCL TENSOR} "graph: unknown method \"$method\": must be captures, destroy, or run"
            }
        }
    }]
    return $G
}

# The tree V with each tensor of the GPU replaced by the result of the
# command prefix ONT, depth first. Each other leaf goes to the list in
# the variable FVAR of the caller. No value is parsed as a tensor, so no
# tensor comes to the host.
proc ::ztcl::tensor::graph::walk {v onT fVar} {
    upvar 1 $fVar fs
    switch -- [gpu graph kind $v] {
        gpu { return [{*}$onT $v] }
        cpu {
            return -code error -errorcode {ZTCL TENSOR} "graph: an argument has a tensor on the CPU: put it on the GPU"
        }
    }
    if {[catch {llength $v} n]} {
        lappend fs $v
        return $v
    }
    if {$n == 1} {
        set e [lindex $v 0]
        if {[gpu graph kind $e] eq "" && ([catch {llength $e} m] || $m < 2)} {
            lappend fs $v
            return $v
        }
    } elseif {$n == 0} {
        lappend fs $v
        return $v
    }
    set out {}
    foreach e $v { lappend out [walk $e $onT fs] }
    return $out
}

proc ::ztcl::tensor::graph::collect {var t} {
    upvar #0 $var ts
    lappend ts $t
    return $t
}

# The next tensor of the list in the variable VAR, at the index in
# VAR.at (which starts at 0 when unset).
proc ::ztcl::tensor::graph::next {var t} {
    upvar #0 $var q $var.at i
    if {![info exists i]} { set i 0 }
    set s [lindex $q $i]
    incr i
    return $s
}

proc ::ztcl::tensor::graph::run {G argv} {
    upvar #0 ${G}::lambda lambda ${G}::id id ${G}::slots slots ${G}::fixed fixed \
        ${G}::result result ${G}::eager eager ${G}::nargs nargs
    if {!$eager && [info commands ::ztcl::tensor::gpu] eq ""} { set eager 1 }
    if {$eager} { return [apply $lambda {*}$argv] }
    set ${G}::ts {}
    set fs {}
    foreach a $argv { walk $a [list ::ztcl::tensor::graph::collect ${G}::ts] fs }
    set ts [set ${G}::ts]
    if {$id ne ""} {
        set same [expr {[llength $argv] == $nargs && [llength $ts] == [llength $slots] && $fs eq $fixed}]
        if {$same} {
            set ws {}
            foreach s $slots t $ts { lappend ws $s $t }
            if {[catch {gpu graph write {*}$ws}]} { set same 0 }
        }
        if {!$same} {
            gpu graph free $id
            set id ""
        }
    }
    if {$id eq ""} {
        if {![llength $ts] || ![gpu graph supported]} {
            set eager 1
            return [apply $lambda {*}$argv]
        }
        set slots [clones $ts]
        set ${G}::q $slots
        unset -nocomplain ${G}::q.at
        set sargs {}
        set f2 {}
        foreach a $argv { lappend sargs [walk $a [list ::ztcl::tensor::graph::next ${G}::q] f2] }
        set id [gpu graph begin {*}$slots]
        if {[catch {apply $lambda {*}$sargs} r opts]} {
            gpu graph abort
            set id ""
            return -options $opts $r
        }
        if {[catch {gpu graph end} e o]} {
            set id ""
            return -options $o $e
        }
        set result $r
        set fixed $fs
        set nargs [llength $argv]
        incr ${G}::captures
    }
    gpu graph launch $id
    # The tensors of the result to clones, in one batch of copies.
    set none {}
    set ${G}::ts {}
    walk $result [list ::ztcl::tensor::graph::collect ${G}::ts] none
    set ${G}::q [clones [set ${G}::ts]]
    unset -nocomplain ${G}::q.at
    return [walk $result [list ::ztcl::tensor::graph::next ${G}::q] none]
}

# Clones of the GPU tensors of the list TS, as a list.
proc ::ztcl::tensor::graph::clones {ts} {
    switch [llength $ts] {
        0 { return {} }
        1 { return [list [gpu graph clone [lindex $ts 0]]] }
        default { return [gpu graph clone {*}$ts] }
    }
}

proc ::ztcl::tensor::graph::destroy {G} {
    upvar #0 ${G}::id id
    if {$id ne ""} { gpu graph free $id }
    namespace delete $G
    rename $G {}
}
